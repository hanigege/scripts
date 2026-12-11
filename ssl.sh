#!/bin/bash
#
# 一键申请 SSL 证书脚本 (默认使用 Let's Encrypt)
#

# --- 脚本设置与错误处理 ---
set -eEuo pipefail
umask 077
trap 'echo -e "\033[31m❌ 脚本在 [\033[1m$BASH_SOURCE:$LINENO\033[0m\033[31m] 行发生错误\033[0m" >&2; exit 1' ERR

# --- ANSI 颜色代码 ---
RED='\033[31m'
GREEN='\033[32m'
YELLOW='\033[33m'
BOLD='\033[1m'
RESET='\033[0m'

# --- 全局变量 ---
DOMAIN=""
EMAIL=""
CA_SERVER="letsencrypt"
OS_TYPE=""
PKG_MANAGER=""
CRON_SERVICE=""
WEB_SERVICE=""
ACME_INSTALL_PATH="$HOME/.acme.sh"
ACME_CMD="$ACME_INSTALL_PATH/acme.sh"
CERT_KEY_DIR=""

# 运行命令并捕获输出：成功不刷屏，失败打印日志尾部，绝不吞错误
run_logged() {
    local desc="$1"; shift
    local log
    log=$(mktemp)
    if "$@" >"$log" 2>&1; then
        rm -f "$log"
        return 0
    fi
    echo -e "${RED}❌ 错误：${desc}失败，日志尾部如下：${RESET}" >&2
    tail -n 50 "$log" >&2
    rm -f "$log"
    return 1
}

check_root() {
    if [ "$EUID" -ne 0 ]; then
        echo -e "${RED}❌ 错误：请使用 root 权限运行此脚本。${RESET}" >&2
        exit 1
    fi
    echo -e "${GREEN}✅ Root 权限检查通过。${RESET}"
}

# 域名逐 label 严格校验：转小写，防 .. 路径穿越与 - 开头选项注入
validate_domain() {
    DOMAIN="${DOMAIN,,}"
    if [ "${#DOMAIN}" -gt 253 ] || [[ "$DOMAIN" == -* ]] || [[ "$DOMAIN" == .* ]] || [[ "$DOMAIN" == *. ]] || [[ "$DOMAIN" == *..* ]]; then
        echo -e "${RED}❌ 错误：域名格式不正确！${RESET}" >&2; exit 1
    fi
    local IFS='.'
    # shellcheck disable=SC2206
    local labels=($DOMAIN)
    unset IFS
    if [ "${#labels[@]}" -lt 2 ]; then
        echo -e "${RED}❌ 错误：域名格式不正确（至少包含一个点）！${RESET}" >&2; exit 1
    fi
    local label
    for label in "${labels[@]}"; do
        if [ -z "$label" ] || [ "${#label}" -gt 63 ] || ! [[ "$label" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]]; then
            echo -e "${RED}❌ 错误：域名格式不正确！${RESET}" >&2; exit 1
        fi
    done
    local tld="${labels[$((${#labels[@]} - 1))]}"
    if ! [[ "$tld" =~ ^([a-z]{2,}|xn--[a-z0-9-]+)$ ]]; then
        echo -e "${RED}❌ 错误：域名格式不正确！${RESET}" >&2; exit 1
    fi
}

get_user_input() {
    read -r -p "请输入域名: " DOMAIN
    validate_domain

    read -r -p "请输入电子邮件地址: " EMAIL
    if ! [[ "$EMAIL" =~ ^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$ ]]; then
        echo -e "${RED}❌ 错误：电子邮件格式不正确！${RESET}" >&2; exit 1
    fi

    echo -e "${GREEN}✅ 用户信息收集完成 (默认使用 Let's Encrypt)。${RESET}"
}

detect_os() {
    local os_id=""
    if [ -r /etc/os-release ]; then
        os_id=$(sed -n 's/^ID=//p' /etc/os-release | head -n 1 | tr -d '"')
    fi
    case "$os_id" in
        ubuntu|debian)
            OS_TYPE="$os_id"; PKG_MANAGER="apt"; CRON_SERVICE="cron" ;;
        centos|rhel)
            OS_TYPE="$os_id"; PKG_MANAGER="yum"; CRON_SERVICE="crond" ;;
        *)
            echo -e "${RED}❌ 错误：不支持的操作系统（ID=${os_id:-未知}），仅支持 Ubuntu/Debian/CentOS/RHEL。${RESET}" >&2; exit 1 ;;
    esac
    echo -e "${GREEN}✅ 检测到操作系统: $OS_TYPE ($PKG_MANAGER)。${RESET}"
}

install_dependencies() {
    local dependencies=()
    if [[ "$PKG_MANAGER" == "apt" ]]; then
        dependencies=("curl" "socat" "cron" "openssl" "ca-certificates")
        run_logged "apt update" apt-get update || exit 1
        local pkg
        for pkg in "${dependencies[@]}"; do
            if ! dpkg -s "$pkg" &>/dev/null; then
                echo -e "${YELLOW}安装依赖: $pkg...${RESET}"
                run_logged "安装 $pkg" apt-get install -y "$pkg" || exit 1
            fi
        done
    else
        dependencies=("curl" "socat" "cronie" "openssl" "ca-certificates")
        local pkg
        for pkg in "${dependencies[@]}"; do
            if ! rpm -q "$pkg" &>/dev/null; then
                echo -e "${YELLOW}安装依赖: $pkg...${RESET}"
                run_logged "安装 $pkg" yum install -y "$pkg" || exit 1
            fi
        done
    fi

    # 确保 cron 服务开机自启且正在运行，自动续期依赖它
    run_logged "启用 $CRON_SERVICE 服务" systemctl enable --now "$CRON_SERVICE" || exit 1
    if ! systemctl is-active --quiet "$CRON_SERVICE"; then
        echo -e "${RED}❌ 错误：$CRON_SERVICE 服务未处于运行状态，自动续期将无法工作。${RESET}" >&2
        systemctl status "$CRON_SERVICE" --no-pager >&2 || true
        exit 1
    fi
    echo -e "${GREEN}✅ 依赖安装完成，$CRON_SERVICE 服务运行中。${RESET}"
}

# 校验 acme.sh 可执行文件可用（直接用安装路径，不再靠 PATH 查找）
verify_acme() {
    [ -x "$ACME_CMD" ] && "$ACME_CMD" --version >/dev/null 2>&1
}

# 下载安装 acme.sh
# 注意：get.acme.sh 为上游滚动发布地址，无法在此钉死版本与 SHA256
# （编造哈希比没有更危险）；如需供应链校验，请自行从 acme.sh 官方
# GitHub Release 下载固定版本 tarball 并核对官方公布的校验和后手动安装。
download_acme() {
    if [ -d "$ACME_INSTALL_PATH" ]; then
        if verify_acme; then
            echo -e "${GREEN}✅ acme.sh 已安装且可用。${RESET}"
            return 0
        fi
        # 半成品安装：备份后重装，绝不直接删除
        local backup="${ACME_INSTALL_PATH}.bak.$(date +%Y%m%d%H%M%S)"
        echo -e "${YELLOW}警告：现有 acme.sh 不可用，备份到 $backup 后重装...${RESET}" >&2
        mv "$ACME_INSTALL_PATH" "$backup" || { echo -e "${RED}❌ 错误：备份旧 acme.sh 目录失败${RESET}" >&2; exit 1; }
    fi

    local installer
    installer=$(mktemp)
    if ! run_logged "下载 acme.sh 安装器" curl -fsSL https://get.acme.sh -o "$installer"; then
        rm -f "$installer"; exit 1
    fi
    if ! run_logged "安装 acme.sh" sh "$installer" email="$EMAIL" home="$ACME_INSTALL_PATH"; then
        rm -f "$installer"; exit 1
    fi
    rm -f "$installer"

    if ! verify_acme; then
        echo -e "${RED}❌ 错误：acme.sh 安装后校验失败（$ACME_CMD 不可执行或 --version 异常）。${RESET}" >&2
        exit 1
    fi
    echo -e "${GREEN}✅ acme.sh 下载安装完成。${RESET}"
}

# 注册/更新账户邮箱，并关闭 acme.sh 自动升级（避免无人值守时自升级出意外）
configure_acme_account() {
    if ! run_logged "注册 acme.sh 账户" "$ACME_CMD" --register-account -m "$EMAIL" --server "$CA_SERVER"; then
        # 账户可能已存在，尝试更新邮箱；仍失败只警告（证书申请时会再暴露真问题）
        run_logged "更新 acme.sh 账户邮箱" "$ACME_CMD" --update-account -m "$EMAIL" --server "$CA_SERVER" \
            || echo -e "${YELLOW}警告：账户邮箱注册/更新未成功，请留意后续申请结果。${RESET}" >&2
    fi

    local conf="$ACME_INSTALL_PATH/account.conf"
    if [ -f "$conf" ]; then
        if grep -q '^AUTO_UPGRADE=' "$conf"; then
            sed -i "s/^AUTO_UPGRADE=.*/AUTO_UPGRADE='0'/" "$conf"
        else
            echo "AUTO_UPGRADE='0'" >> "$conf"
        fi
    fi
    echo -e "${GREEN}✅ acme.sh 账户配置完成（自动升级已关闭）。${RESET}"
}

# 探测实际运行的 Web 服务，只停/启/reload 那一个
detect_web_service() {
    local svc
    for svc in nginx apache2 httpd; do
        if systemctl is-active --quiet "$svc" 2>/dev/null; then
            WEB_SERVICE="$svc"
            echo -e "${GREEN}✅ 检测到正在运行的 Web 服务: $WEB_SERVICE。${RESET}"
            return 0
        fi
    done
    WEB_SERVICE=""
    echo -e "${YELLOW}提示：未检测到正在运行的 nginx/apache2，standalone 验证将直接占用 80 端口。${RESET}"
}

issue_cert() {
    local args=(--issue --standalone -d "$DOMAIN" --server "$CA_SERVER")
    if [ -n "$WEB_SERVICE" ]; then
        args+=(--pre-hook "systemctl stop $WEB_SERVICE"
               --post-hook "systemctl start $WEB_SERVICE")
    fi
    # 不加 --force：已有证书未到期时 acme.sh 会跳过，避免无谓重签撞速率限制
    if ! run_logged "证书申请" "$ACME_CMD" "${args[@]}"; then
        echo -e "${RED}❌ 错误：证书申请失败。已有证书（如有）未做任何撤销/删除，原样保留。${RESET}" >&2
        exit 1
    fi
    echo -e "${GREEN}✅ 证书申请成功（或已有证书未到期，无需重签）！${RESET}"
}

install_cert() {
    CERT_KEY_DIR="/etc/ssl/$DOMAIN"
    mkdir -p "$CERT_KEY_DIR" || { echo -e "${RED}❌ 错误：创建证书目录失败${RESET}" >&2; exit 1; }
    chmod 750 "$CERT_KEY_DIR" || { echo -e "${RED}❌ 错误：设置证书目录权限失败${RESET}" >&2; exit 1; }

    local args=(--installcert -d "$DOMAIN"
        --key-file       "${CERT_KEY_DIR}/${DOMAIN}.key"
        --fullchain-file "${CERT_KEY_DIR}/${DOMAIN}.crt")
    if [ -n "$WEB_SERVICE" ]; then
        args+=(--reloadcmd "systemctl reload $WEB_SERVICE")
    fi
    if ! run_logged "证书安装" "$ACME_CMD" "${args[@]}"; then
        echo -e "${RED}❌ 错误：证书安装失败！${RESET}" >&2
        exit 1
    fi

    chown root:root "${CERT_KEY_DIR}/${DOMAIN}.key" "${CERT_KEY_DIR}/${DOMAIN}.crt" \
        || { echo -e "${RED}❌ 错误：设置证书文件所有者失败${RESET}" >&2; exit 1; }
    chmod 600 "${CERT_KEY_DIR}/${DOMAIN}.key" \
        || { echo -e "${RED}❌ 错误：设置私钥文件权限失败${RESET}" >&2; exit 1; }
    chmod 644 "${CERT_KEY_DIR}/${DOMAIN}.crt" \
        || { echo -e "${RED}❌ 错误：设置证书文件权限失败${RESET}" >&2; exit 1; }
    echo -e "${GREEN}✅ 证书安装完成。${RESET}"
}

# --- 主体逻辑 ---

check_root
get_user_input
detect_os

echo "➡️ 依赖安装中..." >&2
install_dependencies

download_acme
configure_acme_account
detect_web_service

echo "➡️ 证书申请中..." >&2
issue_cert
install_cert

echo "➡️ 配置自动续期..." >&2
if ! run_logged "配置 acme.sh 自动续期任务" "$ACME_CMD" --install-cronjob; then
    echo -e "${RED}❌ 错误：自动续期任务配置失败，证书已安装但不会自动续期，请手动运行 '$ACME_CMD --install-cronjob'。${RESET}" >&2
    exit 1
fi
echo -e "${GREEN}✅ 自动续期已通过 acme.sh 内置功能配置。${RESET}" >&2

echo "==============================================="
echo -e "${GREEN}✅ 脚本执行完毕。${RESET}"
echo "==============================================="
echo -e "${GREEN}证书文件: ${BOLD}${CERT_KEY_DIR}/${DOMAIN}.crt${RESET}"
echo -e "${GREEN}私钥文件: ${BOLD}${CERT_KEY_DIR}/${DOMAIN}.key${RESET}"
echo -e "${GREEN}自动续期已通过 acme.sh 内置功能配置完成。${RESET}"
echo -e "${YELLOW}提示: 您可以通过 'crontab -l' 来检查任务是否成功设置。${RESET}" >&2
echo -e "${YELLOW}重要提示: 请确保服务器的 80 端口（用于 Let's Encrypt 验证）以及您自己的服务端口是开放的。${RESET}" >&2
echo "==============================================="

exit 0
