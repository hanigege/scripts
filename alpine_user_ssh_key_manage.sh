#!/bin/ash

# 动态获取当前用户家目录。普通用户版只管理自己的 ~/.ssh，不改系统 sshd_config。
USER_HOME=$HOME

# 颜色定义
gl_lv='\033[32m'
gl_huang='\033[33m'
gl_hong='\033[31m'
gl_bai='\033[0m'
gl_hui='\e[37m'

# 检查依赖。普通用户无权使用 apk 安装，仅提示管理员补齐依赖。
init_check() {
    if [ -z "$HOME" ] || [ ! -d "$HOME" ]; then
        echo -e "${gl_hong}错误：HOME 未设置或家目录不存在，无法继续。${gl_bai}" >&2
        exit 1
    fi
    if ! command -v curl >/dev/null 2>&1 || ! command -v nano >/dev/null 2>&1; then
        echo -e "${gl_huang}警告: 系统缺失 curl 或 nano，部分功能受限，请联系管理员安装。${gl_bai}"
        sleep 2
    fi
}

# 获取 IP 地址
ip_address() {
    ipv4_address=$(curl --fail -fsS --max-time 3 https://ipinfo.io/ip 2>/dev/null)
    if ! printf '%s' "$ipv4_address" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$'; then
        ipv4_address="VPS_IP"
    fi
}

# 公钥校验与导入：逐行验证，避免把无效内容写进 authorized_keys
# （ssh-keygen -l -f 对多行文件只读第一行，必须逐行写临时文件验证）
check_one_key() {
    _line=$1
    if command -v ssh-keygen >/dev/null 2>&1; then
        _one=$(mktemp) || return 1
        printf '%s\n' "$_line" > "$_one"
        _fp=$(ssh-keygen -l -f "$_one" 2>/dev/null)
        _rc=$?
        rm -f "$_one"
        if [ "$_rc" -ne 0 ] || [ -z "$_fp" ]; then
            return 1
        fi
        printf '%s\n' "$_fp"
        return 0
    fi
    # 无 ssh-keygen 时退化为类型 + base64 格式校验
    case "$_line" in
        ssh-rsa\ *|ssh-ed25519\ *|ssh-dss\ *|ecdsa-sha2-nistp256\ *|ecdsa-sha2-nistp384\ *|ecdsa-sha2-nistp521\ *|sk-ssh-ed25519@openssh.com\ *|sk-ecdsa-sha2-nistp256@openssh.com\ *|ssh-rsa-cert-v01@openssh.com\ *|ssh-ed25519-cert-v01@openssh.com\ *|ecdsa-sha2-nistp256-cert-v01@openssh.com\ *|ecdsa-sha2-nistp384-cert-v01@openssh.com\ *|ecdsa-sha2-nistp521-cert-v01@openssh.com\ *|sk-ssh-ed25519-cert-v01@openssh.com\ *|sk-ecdsa-sha2-nistp256-cert-v01@openssh.com\ *) ;;
        *) return 1 ;;
    esac
    _b64=$(printf '%s' "$_line" | awk '{print $2}')
    printf '%s' "$_b64" | grep -Eq '^[A-Za-z0-9+/=]{40,}$' || return 1
    printf '%s\n' "$_line" | awk '{print $1, $3}'
}

# 校验临时文件里全部公钥，逐把打印指纹，数量存入 KEY_COUNT
validate_keys_file() {
    KEY_COUNT=0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        if ! _fp=$(check_one_key "$_line"); then
            printf '错误：存在无效公钥行，已中止导入：%s\n' "$_line" >&2
            return 1
        fi
        KEY_COUNT=$((KEY_COUNT + 1))
        printf '  %s. %s\n' "$KEY_COUNT" "$_fp"
    done < "$1"
    [ "$KEY_COUNT" -gt 0 ]
}

# 追加公钥：保证末尾换行，逐行去重
append_keys() {
    touch "$2" || return 1
    chmod 600 "$2"
    if [ -s "$2" ] && [ -n "$(tail -c 1 "$2")" ]; then
        printf '\n' >> "$2"
    fi
    _added=0
    _skipped=0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        if grep -qxF "$_line" "$2"; then
            _skipped=$((_skipped + 1))
        else
            printf '%s\n' "$_line" >> "$2" || return 1
            _added=$((_added + 1))
        fi
    done < "$1"
    printf '导入完成：新增 %s 把，跳过重复 %s 把。\n' "$_added" "$_skipped"
}

# 校验 + 显示数量/指纹 + 用户确认后才追加
confirm_and_append() {
    validate_keys_file "$1" || return 1
    printf '共 %s 把公钥，确认导入？[y/N]: ' "$KEY_COUNT"
    read -r _ans || return 1
    case "$_ans" in
        y|Y|yes|YES) ;;
        *) echo "已取消导入。"; return 1 ;;
    esac
    append_keys "$1" "$2"
}

# authorized_keys 里是否至少有一把有效公钥
has_valid_key() {
    [ -f "$1" ] || return 1
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        if check_one_key "$_line" >/dev/null; then
            return 0
        fi
    done < "$1"
    return 1
}

# 备份 sshd_config：不覆盖首次备份，已有 .bak 时用带时间戳的新备份
make_backup() {
    if [ -e "$1.bak" ]; then
        BACKUP_FILE="$1.bak.$(date +%Y%m%d%H%M%S)"
    else
        BACKUP_FILE="$1.bak"
    fi
    cp -p "$1" "$BACKUP_FILE"
}

# 确保目录权限正确
ensure_ssh_dir() {
    [ ! -d "$USER_HOME/.ssh" ] && mkdir -p "$USER_HOME/.ssh"
    chmod 700 "$USER_HOME/.ssh"
    [ ! -f "$USER_HOME/.ssh/authorized_keys" ] && touch "$USER_HOME/.ssh/authorized_keys"
    chmod 600 "$USER_HOME/.ssh/authorized_keys"
}

# 1. 生成新密钥对
add_sshkey() {
    ensure_ssh_dir
    local key_path="$USER_HOME/.ssh/sshkey"

    if [ -e "$key_path" ] || [ -e "${key_path}.pub" ]; then
        printf "${gl_huang}密钥文件已存在，覆盖生成？[y/N]: ${gl_bai}"
        read -r _ans || return 1
        case "$_ans" in
            y|Y|yes|YES) rm -f "$key_path" "${key_path}.pub" ;;
            *) echo "已取消生成。"; return 1 ;;
        esac
    fi
    if ! ssh-keygen -t ed25519 -C "${USER}@vps" -f "$key_path" -N ""; then
        echo -e "${gl_hong}错误：密钥生成失败。${gl_bai}" >&2
        return 1
    fi
    append_keys "${key_path}.pub" "$USER_HOME/.ssh/authorized_keys" || return 1

    ip_address
    echo -e "\n${gl_lv}密钥对生成成功！${gl_bai}"
    echo -e "请保存私钥，建议文件名: ${gl_huang}${ipv4_address}_${USER}_ssh.key${gl_bai}"
    echo "------------------------------------------------"
    cat "$key_path"
    echo "------------------------------------------------"
    printf "\n按回车继续..."
    read -r dummy || exit 0
}

# 2. 手动导入公钥
import_sshkey() {
    ensure_ssh_dir
    printf "${gl_hui}请粘贴公钥内容: ${gl_bai}"
    IFS= read -r pub_content || return 1
    if [ -z "$pub_content" ]; then
        echo -e "${gl_hong}错误：输入内容为空${gl_bai}"
        sleep 1
        return 1
    fi
    local tmp
    tmp=$(mktemp) || return 1
    printf '%s\n' "$pub_content" > "$tmp"
    confirm_and_append "$tmp" "$USER_HOME/.ssh/authorized_keys"
    local rc=$?
    rm -f "$tmp"
    sleep 1
    return $rc
}

# 3. 从 GitHub 导入
import_github() {
    ensure_ssh_dir
    printf "${gl_hui}请输入 GitHub 用户名: ${gl_bai}"
    read -r username || return 1
    if ! printf '%s' "$username" | grep -Eq '^[A-Za-z0-9-]{1,39}$'; then
        echo -e "${gl_hong}错误：GitHub 用户名格式无效。${gl_bai}" >&2
        sleep 1
        return 1
    fi
    local tmp
    tmp=$(mktemp) || return 1
    if ! curl --fail -fsSL --max-time 15 -o "$tmp" "https://github.com/${username}.keys"; then
        echo -e "${gl_hong}错误：下载 GitHub 公钥失败。${gl_bai}" >&2
        rm -f "$tmp"
        sleep 1
        return 1
    fi
    if [ ! -s "$tmp" ]; then
        echo -e "${gl_hong}错误：该 GitHub 用户没有公钥。${gl_bai}" >&2
        rm -f "$tmp"
        sleep 1
        return 1
    fi
    confirm_and_append "$tmp" "$USER_HOME/.ssh/authorized_keys"
    local rc=$?
    rm -f "$tmp"
    sleep 1
    return $rc
}

# 主菜单
sshkey_panel() {
    init_check
    while true; do
        clear
        echo -e "Alpine SSH 密钥管理面板 (当前用户: ${gl_lv}${USER}${gl_bai})"
        echo "------------------------------------------------"
        echo "1. 生成新密钥对 (ED25519)"
        echo "2. 手动输入已有公钥"
        echo "3. 从 GitHub 导入公钥"
        echo "4. 编辑公钥文件 (authorized_keys)"
        echo "5. 查看当前密钥信息"
        echo "0. 退出"
        echo "------------------------------------------------"
        printf "请输入选择: "
        read -r choice || exit 0
        case $choice in
            1) add_sshkey ;;
            2) import_sshkey ;;
            3) import_github ;;
            4) nano "$USER_HOME/.ssh/authorized_keys" ;;
            5)
                echo -e "\n${gl_huang}--- 已授权公钥 ---${gl_bai}"
                [ -s "$USER_HOME/.ssh/authorized_keys" ] && cat "$USER_HOME/.ssh/authorized_keys" || echo "为空"
                echo -e "\n${gl_huang}--- 本地私钥 (如有) ---${gl_bai}"
                [ -f "$USER_HOME/.ssh/sshkey" ] && cat "$USER_HOME/.ssh/sshkey" || echo "未找到"
                printf "\n按回车继续..."
                read -r dummy || exit 0 ;;
            0) exit 0 ;;
            *) echo "无效选择"; sleep 1 ;;
        esac
    done
}

sshkey_panel
