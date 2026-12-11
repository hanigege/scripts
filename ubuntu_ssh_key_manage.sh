#!/bin/bash

# root 家目录以 passwd 数据库为准，不信任调用环境的 $HOME
ROOT_HOME=$(getent passwd root | cut -d: -f6)
[ -n "$ROOT_HOME" ] || ROOT_HOME="/root"

# 颜色定义
gl_lv='\033[32m'
gl_huang='\033[33m'
gl_hong='\033[31m'
gl_bai='\033[0m'
gl_hui='\e[37m'

# 检查 root 权限
root_use() {
    if [ "$EUID" -ne 0 ]; then
        echo -e "${gl_huang}提示: ${gl_bai}该功能需要 root 用户才能运行！"
        exit 1
    fi
}

# 获取 IP 地址 (仅用于生成提示信息)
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

# 重启 SSH 服务
restart_ssh() {
    if command -v systemctl &>/dev/null; then
        systemctl restart sshd || systemctl restart ssh
    else
        service sshd restart || service ssh restart
    fi
}

# 开启密钥登录模式并关闭密码登录
sshkey_on() {
    local sshd_config="/etc/ssh/sshd_config"
    local backup
    local filtered new_config
    local channel_timeout=""
    if sshd -T -o ChannelTimeout=session=10m >/dev/null 2>&1; then
        channel_timeout="ChannelTimeout session=10m"
    else
        echo -e "${gl_huang}提示: 当前 OpenSSH 不支持 ChannelTimeout；ClientAlive 仅会断开失联客户端，不会退出仍在线的空闲 shell。${gl_bai}" >&2
    fi
    if ! has_valid_key "${ROOT_HOME}/.ssh/authorized_keys"; then
        echo -e "${gl_hong}错误：authorized_keys 中没有有效公钥，已中止，未关闭密码登录。${gl_bai}" >&2
        return 1
    fi
    make_backup "$sshd_config" || return 1
    backup="$BACKUP_FILE"
    filtered=$(mktemp "${sshd_config}.XXXXXX") || return 1
    new_config=$(mktemp "${sshd_config}.XXXXXX") || { rm -f "$filtered"; return 1; }

    if ! awk 'BEGIN { IGNORECASE = 1 }
        toupper($1) ~ /^(PERMITROOTLOGIN|PASSWORDAUTHENTICATION|PUBKEYAUTHENTICATION|CHALLENGERESPONSEAUTHENTICATION|KBDINTERACTIVEAUTHENTICATION|USEPAM|ALLOWTCPFORWARDING|ALLOWAGENTFORWARDING|X11FORWARDING|CLIENTALIVEINTERVAL|CLIENTALIVECOUNTMAX|CHANNELTIMEOUT)$/ { next }
        { print }' "$sshd_config" > "$filtered"; then
        rm -f "$filtered" "$new_config"
        return 1
    fi

    {
        cat <<'EOF'
PermitRootLogin prohibit-password
PasswordAuthentication no
PubkeyAuthentication yes
ChallengeResponseAuthentication no
KbdInteractiveAuthentication no
UsePAM no
AllowTcpForwarding no
AllowAgentForwarding no
X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
EOF
    } > "$new_config" || { rm -f "$filtered" "$new_config"; return 1; }
    [ -z "$channel_timeout" ] || printf '%s\n' "$channel_timeout" >> "$new_config"
    cat "$filtered" >> "$new_config" || { rm -f "$filtered" "$new_config"; return 1; }
    chmod 600 "$new_config"
    chown root:root "$new_config"
    mv -f "$new_config" "$sshd_config" || { rm -f "$filtered"; return 1; }
    rm -f "$filtered"

    if ! sshd -t -f "$sshd_config"; then
        cp -p "$backup" "$sshd_config"
        echo -e "${gl_hong}sshd 配置校验失败，已恢复备份。${gl_bai}" >&2
        return 1
    fi
    restart_ssh
    echo -e "${gl_lv}已启用密钥登录并关闭密码、键盘交互及 SSH 转发；支持时，session 空闲 10 分钟后断开。${gl_bai}"
}

# 生成新密钥对
add_sshkey() {
    mkdir -p "${ROOT_HOME}/.ssh"
    chmod 700 "${ROOT_HOME}/.ssh"
    touch "${ROOT_HOME}/.ssh/authorized_keys"
    chmod 600 "${ROOT_HOME}/.ssh/authorized_keys"

    if [ -e "${ROOT_HOME}/.ssh/sshkey" ] || [ -e "${ROOT_HOME}/.ssh/sshkey.pub" ]; then
        printf "${gl_huang}密钥文件已存在，覆盖生成？[y/N]: ${gl_bai}"
        read -r _ans || return 1
        case "$_ans" in
            y|Y|yes|YES) rm -f "${ROOT_HOME}/.ssh/sshkey" "${ROOT_HOME}/.ssh/sshkey.pub" ;;
            *) echo "已取消生成。"; return 1 ;;
        esac
    fi
    # 使用 ED25519 算法生成密钥
    if ! ssh-keygen -t ed25519 -C "admin@vps" -f "${ROOT_HOME}/.ssh/sshkey" -N ""; then
        echo -e "${gl_hong}错误：密钥生成失败，未修改登录方式。${gl_bai}" >&2
        return 1
    fi
    append_keys "${ROOT_HOME}/.ssh/sshkey.pub" "${ROOT_HOME}/.ssh/authorized_keys" || return 1

    ip_address
    echo -e "私钥信息已生成，务必复制保存，可保存成 ${gl_huang}${ipv4_address}_ssh.key${gl_bai} 文件"
    echo "--------------------------------"
    cat "${ROOT_HOME}/.ssh/sshkey"
    echo "--------------------------------"
    sshkey_on
}

# 导入已有公钥
import_sshkey() {
    printf "请输入您的SSH公钥内容: "
    IFS= read -r public_key || return 1
    if [ -z "$public_key" ]; then
        echo -e "${gl_hong}错误：输入内容为空${gl_bai}"
        return 1
    fi
    mkdir -p "${ROOT_HOME}/.ssh"
    chmod 700 "${ROOT_HOME}/.ssh"
    local tmp
    tmp=$(mktemp) || return 1
    printf '%s\n' "$public_key" > "$tmp"
    if confirm_and_append "$tmp" "${ROOT_HOME}/.ssh/authorized_keys"; then
        rm -f "$tmp"
        sshkey_on
    else
        rm -f "$tmp"
        return 1
    fi
}

# 从 GitHub 导入公钥
import_github() {
    printf "请输入 GitHub 用户名: "
    read -r username || return 1
    if ! printf '%s' "$username" | grep -Eq '^[A-Za-z0-9-]{1,39}$'; then
        echo -e "${gl_hong}错误：GitHub 用户名格式无效。${gl_bai}" >&2
        return 1
    fi
    mkdir -p "${ROOT_HOME}/.ssh"
    chmod 700 "${ROOT_HOME}/.ssh"
    local tmp
    tmp=$(mktemp) || return 1
    if ! curl --fail -fsSL --max-time 15 -o "$tmp" "https://github.com/${username}.keys"; then
        echo -e "${gl_hong}错误：下载 GitHub 公钥失败，未修改登录方式。${gl_bai}" >&2
        rm -f "$tmp"
        return 1
    fi
    if [ ! -s "$tmp" ]; then
        echo -e "${gl_hong}错误：该 GitHub 用户没有公钥，未修改登录方式。${gl_bai}" >&2
        rm -f "$tmp"
        return 1
    fi
    if confirm_and_append "$tmp" "${ROOT_HOME}/.ssh/authorized_keys"; then
        rm -f "$tmp"
        sshkey_on
    else
        rm -f "$tmp"
        return 1
    fi
}

# 主菜单
sshkey_panel() {
    root_use
    while true; do
        clear
        # 获取当前实际状态用于显示
        local REAL_STATUS=$(grep -i "^PubkeyAuthentication" /etc/ssh/sshd_config | awk '{print $2}' | tr '[:upper:]' '[:lower:]')
        IS_KEY_ENABLED="${gl_hui}未启用${gl_bai}"
        [[ "$REAL_STATUS" == "yes" ]] && IS_KEY_ENABLED="${gl_lv}已启用${gl_bai}"
        
        echo -e "用户密钥登录模式管理 ${IS_KEY_ENABLED}"
        echo "------------------------------------------------"
        echo "1. 生成新密钥对 (ED25519)"
        echo "2. 手动输入已有公钥"
        echo "3. 从 GitHub 导入公钥"
        echo "4. 编辑公钥文件 (authorized_keys)"
        echo "5. 查看本机密钥信息"
        echo "0. 退出"
        echo "------------------------------------------------"
        read -r -e -p "请输入你的选择: " choice || exit 0
        case $choice in
            1) add_sshkey ;;
            2) import_sshkey ;;
            3) import_github ;;
            4) nano "${ROOT_HOME}/.ssh/authorized_keys" ;;
            5)
                echo "--- 公钥 (authorized_keys) ---"
                cat "${ROOT_HOME}/.ssh/authorized_keys"
                echo "--- 本机生成的私钥 (如有) ---"
                [ -f "${ROOT_HOME}/.ssh/sshkey" ] && cat "${ROOT_HOME}/.ssh/sshkey" || echo "未找到私钥文件"
                read -r -p "按回车继续..." || exit 0 ;;
            0) exit 0 ;;
            *) echo "无效选择"; sleep 1 ;;
        esac
    done
}

sshkey_panel
