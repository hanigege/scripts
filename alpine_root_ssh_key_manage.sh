#!/bin/ash

# 强制定义路径
HOME="/root"

# 颜色定义
gl_lv='\033[32m'
gl_huang='\033[33m'
gl_hong='\033[31m'
gl_bai='\033[0m'
gl_hui='\e[37m'

# 检查权限与依赖
init_check() {
    if [ "$(id -u)" -ne 0 ]; then
        echo -e "${gl_huang}提示: ${gl_bai}该功能需要 root 用户才能运行！"
        exit 1
    fi
    # 自动安装 Alpine 缺失的常用工具
    if ! command -v curl >/dev/null 2>&1 || ! command -v nano >/dev/null 2>&1; then
        apk add --no-cache curl nano openssh-keygen openssh-client >/dev/null 2>&1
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

# 重启 SSH 服务
restart_ssh() {
    rc-service sshd restart >/dev/null 2>&1
}

# 开启密钥模式 (核心逻辑：查缺补漏，防止重复)
sshkey_on() {
    local conf="/etc/ssh/sshd_config"
    local backup filtered new_config
    local channel_timeout=""
    if ! has_valid_key "$HOME/.ssh/authorized_keys"; then
        echo -e "${gl_hong}错误：authorized_keys 中没有有效公钥，已中止，未关闭密码登录。${gl_bai}" >&2
        return 1
    fi
    make_backup "$conf" || return 1
    backup="$BACKUP_FILE"
    if sshd -T -o ChannelTimeout=session=10m >/dev/null 2>&1; then
        channel_timeout="ChannelTimeout session=10m"
    else
        echo -e "${gl_huang}提示: 当前 OpenSSH 不支持 ChannelTimeout；ClientAlive 仅会断开失联客户端，不会退出仍在线的空闲 shell。${gl_bai}" >&2
    fi
    filtered=$(mktemp "${conf}.XXXXXX") || return 1
    new_config=$(mktemp "${conf}.XXXXXX") || { rm -f "$filtered"; return 1; }

    if ! awk 'function upper(value) { return toupper(value) }
        upper($1) ~ /^(PERMITROOTLOGIN|PASSWORDAUTHENTICATION|PUBKEYAUTHENTICATION|CHALLENGERESPONSEAUTHENTICATION|KBDINTERACTIVEAUTHENTICATION|USEPAM|ALLOWTCPFORWARDING|ALLOWAGENTFORWARDING|X11FORWARDING|CLIENTALIVEINTERVAL|CLIENTALIVECOUNTMAX|CHANNELTIMEOUT)$/ { next }
        { print }' "$conf" > "$filtered"; then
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
    mv -f "$new_config" "$conf" || { rm -f "$filtered"; return 1; }
    rm -f "$filtered"

    if ! sshd -t -f "$conf"; then
        cp -p "$backup" "$conf"
        echo -e "${gl_hong}sshd 配置校验失败，已恢复备份。${gl_bai}" >&2
        return 1
    fi
    
    restart_ssh
    echo -e "${gl_lv}已启用密钥登录并关闭密码、键盘交互及 SSH 转发；支持时，session 空闲 10 分钟后断开。${gl_bai}"
    sleep 2
}

# 确保目录权限正确
ensure_ssh_dir() {
    [ ! -d "$HOME/.ssh" ] && mkdir -p "$HOME/.ssh"
    chmod 700 "$HOME/.ssh"
    [ ! -f "$HOME/.ssh/authorized_keys" ] && touch "$HOME/.ssh/authorized_keys"
    chmod 600 "$HOME/.ssh/authorized_keys"
}

# 1. 生成新密钥对
add_sshkey() {
    ensure_ssh_dir
    local key_path="$HOME/.ssh/sshkey"
    
    if [ -e "$key_path" ] || [ -e "${key_path}.pub" ]; then
        printf "${gl_huang}密钥文件已存在，覆盖生成？[y/N]: ${gl_bai}"
        read -r _ans || return 1
        case "$_ans" in
            y|Y|yes|YES) rm -f "$key_path" "${key_path}.pub" ;;
            *) echo "已取消生成。"; return 1 ;;
        esac
    fi
    if ! ssh-keygen -t ed25519 -C "admin@vps" -f "$key_path" -N ""; then
        echo -e "${gl_hong}错误：密钥生成失败，未修改登录方式。${gl_bai}" >&2
        return 1
    fi
    append_keys "${key_path}.pub" "$HOME/.ssh/authorized_keys" || return 1
    
    ip_address
    echo -e "\n${gl_lv}密钥对生成成功！${gl_bai}"
    echo -e "请保存私钥，建议文件名: ${gl_huang}${ipv4_address}_ssh.key${gl_bai}"
    echo "------------------------------------------------"
    cat "$key_path"
    echo "------------------------------------------------"
    sshkey_on
}

# 2. 手动导入公钥
import_sshkey() {
    ensure_ssh_dir
    printf "${gl_hui}请粘贴公钥内容: ${gl_bai}"
    IFS= read -r pub_content || return 1
    if [ -z "$pub_content" ]; then
        echo -e "${gl_hong}错误：输入内容为空${gl_bai}"; return 1
    fi
    local tmp
    tmp=$(mktemp) || return 1
    printf '%s\n' "$pub_content" > "$tmp"
    if confirm_and_append "$tmp" "$HOME/.ssh/authorized_keys"; then
        rm -f "$tmp"
        sshkey_on
    else
        rm -f "$tmp"
        return 1
    fi
}

# 3. 从 GitHub 导入
import_github() {
    ensure_ssh_dir
    printf "${gl_hui}请输入 GitHub 用户名: ${gl_bai}"
    read -r username || return 1
    if ! printf '%s' "$username" | grep -Eq '^[A-Za-z0-9-]{1,39}$'; then
        echo -e "${gl_hong}错误：GitHub 用户名格式无效。${gl_bai}" >&2
        return 1
    fi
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
    if confirm_and_append "$tmp" "$HOME/.ssh/authorized_keys"; then
        rm -f "$tmp"
        sshkey_on
    else
        rm -f "$tmp"
        return 1
    fi
}

# 主菜单
sshkey_panel() {
    init_check
    while true; do
        clear
        REAL_STATUS=$(grep -i "^PubkeyAuthentication" /etc/ssh/sshd_config | awk '{print $2}' | tr '[:upper:]' '[:lower:]')
        IS_KEY_ENABLED="${gl_hui}未启用${gl_bai}"
        [ "$REAL_STATUS" = "yes" ] && IS_KEY_ENABLED="${gl_lv}已启用${gl_bai}"
        
        echo -e "Alpine SSH 密钥管理面板 ${IS_KEY_ENABLED}"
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
            4) nano "$HOME/.ssh/authorized_keys" ;;
            5)
                echo -e "\n${gl_huang}--- 已授权公钥 ---${gl_bai}"
                [ -s "$HOME/.ssh/authorized_keys" ] && cat "$HOME/.ssh/authorized_keys" || echo "为空"
                echo -e "\n${gl_huang}--- 本地私钥 (如有) ---${gl_bai}"
                [ -f "$HOME/.ssh/sshkey" ] && cat "$HOME/.ssh/sshkey" || echo "未找到"
                printf "\n按回车继续..."; read -r dummy || exit 0 ;;
            0) exit 0 ;;
            *) echo "无效选择"; sleep 1 ;;
        esac
    done
}

sshkey_panel
