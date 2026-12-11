#!/bin/sh

# 颜色定义
gl_lv='\033[32m'
gl_huang='\033[33m'
gl_hong='\033[31m'
gl_bai='\033[0m'

# 检查 root 权限
root_use() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "该功能需要 root 用户才能运行！"
        exit 1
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
    sshd -t || return 1
    service sshd restart
}

# 在 sshd_config 顶部设置首个生效值，保留其他配置与 Include 文件。
modify_sshd() {
    _param=$1
    _value=$2
    _conf="/etc/ssh/sshd_config"
    _filtered=$(mktemp "${_conf}.XXXXXX") || return 1
    _new="${_filtered}.new"
    if ! awk -v key="$_param" 'toupper($1) == toupper(key) { next } { print }' "$_conf" > "$_filtered"; then
        rm -f "$_filtered"
        return 1
    fi
    {
        printf '%s %s\n' "$_param" "$_value"
        cat "$_filtered"
    } > "$_new" || { rm -f "$_filtered" "$_new"; return 1; }
    chmod 600 "$_new" && chown root:wheel "$_new" || { rm -f "$_filtered" "$_new"; return 1; }
    mv -f "$_new" "$_conf" || { rm -f "$_filtered"; return 1; }
    rm -f "$_filtered"
}

set_session_timeout() {
    if sshd -T -o ChannelTimeout=session=10m >/dev/null 2>&1; then
        modify_sshd "ChannelTimeout" "session=10m"
    else
        printf "提示: 当前 OpenSSH 不支持 ChannelTimeout；ClientAlive 仅会断开失联客户端，不会退出仍在线的空闲 shell。\n" >&2
    fi
}

# 开启密钥登录模式 (仅限普通用户，彻底关闭密码和 root 登录)
sshkey_on() {
    if ! has_valid_key "$user_home/.ssh/authorized_keys"; then
        printf "${gl_hong}错误：authorized_keys 中没有有效公钥，已中止，未关闭密码登录。${gl_bai}\n" >&2
        return 1
    fi
    make_backup /etc/ssh/sshd_config || return 1
    
    modify_sshd "UsePAM" "no"
    modify_sshd "PermitRootLogin" "no"  # 核心：禁止 root 登录
    modify_sshd "PasswordAuthentication" "no"
    modify_sshd "PubkeyAuthentication" "yes"
    modify_sshd "ChallengeResponseAuthentication" "no"
    modify_sshd "KbdInteractiveAuthentication" "no"
    modify_sshd "AllowTcpForwarding" "no"
    modify_sshd "AllowAgentForwarding" "no"
    modify_sshd "X11Forwarding" "no"
    modify_sshd "ClientAliveInterval" "300"
    modify_sshd "ClientAliveCountMax" "2"
    set_session_timeout
    
    if ! restart_ssh; then
        cp -p "$BACKUP_FILE" /etc/ssh/sshd_config
        restart_ssh
        printf "${gl_hong}错误：sshd 重启失败，已恢复备份。${gl_bai}\n" >&2
        return 1
    fi
    printf "${gl_lv}已切换至：仅限普通用户密钥登录 (Root 及密码功能已关闭)${gl_bai}\n"
}

# 恢复密码登录模式 (仅限普通用户密码，禁用证书和 root)
ssh_password_on() {
    PW_USER="$target_user"
    _pw_field=$(pw usershow "$PW_USER" 2>/dev/null | cut -d: -f2)
    case "$_pw_field" in
        ''|'*'|'!'|'*LOCKED*')
            printf "${gl_hong}错误：用户 %s 没有可用密码（密码字段为 */! 或为空），已拒绝切换到仅密码模式，请先用 passwd 设置密码。${gl_bai}\n" "$PW_USER" >&2
            return 1
            ;;
    esac
    make_backup /etc/ssh/sshd_config || return 1
    modify_sshd "UsePAM" "yes"
    modify_sshd "PermitRootLogin" "no"  # 核心：密码模式下也禁止 root
    modify_sshd "PasswordAuthentication" "yes"
    modify_sshd "PubkeyAuthentication" "no"
    modify_sshd "ChallengeResponseAuthentication" "yes"
    modify_sshd "KbdInteractiveAuthentication" "yes"
    modify_sshd "AllowTcpForwarding" "no"
    modify_sshd "AllowAgentForwarding" "no"
    modify_sshd "X11Forwarding" "no"
    modify_sshd "ClientAliveInterval" "300"
    modify_sshd "ClientAliveCountMax" "2"
    set_session_timeout
    
    if ! restart_ssh; then
        cp -p "$BACKUP_FILE" /etc/ssh/sshd_config
        restart_ssh
        printf "${gl_hong}错误：sshd 重启失败，已恢复备份。${gl_bai}\n" >&2
        return 1
    fi
    printf "${gl_huang}已切换至：仅限普通用户密码登录 (Root 及证书登录已禁用)${gl_bai}\n"
}

# 生成新密钥对
add_sshkey() {
    mkdir -p "$user_home/.ssh" && chmod 700 "$user_home/.ssh"
    _key_path="$user_home/.ssh/sshkey"
    if [ -e "$_key_path" ] || [ -e "${_key_path}.pub" ]; then
        printf "${gl_huang}密钥文件已存在，覆盖生成？[y/N]: ${gl_bai}"
        read -r _ans || return 1
        case "$_ans" in
            y|Y|yes|YES) rm -f "$_key_path" "${_key_path}.pub" ;;
            *) echo "已取消生成。"; return 1 ;;
        esac
    fi
    if ! ssh-keygen -t ed25519 -C "${target_user}@vps" -f "$_key_path" -N ""; then
        printf "${gl_hong}错误：密钥生成失败，未修改登录方式。${gl_bai}\n" >&2
        return 1
    fi
    append_keys "${_key_path}.pub" "$user_home/.ssh/authorized_keys" || return 1
    fix_ssh_perms
    printf "\n私钥已生成，务必复制保存:\n"
    cat "$_key_path"
    sshkey_on
}

# 手动导入公钥
import_sshkey() {
    printf "输入公钥内容: "
    IFS= read -r _pk || return 1
    if [ -z "$_pk" ]; then
        printf "${gl_hong}错误：输入内容为空${gl_bai}\n" >&2
        return 1
    fi
    mkdir -p "$user_home/.ssh" && chmod 700 "$user_home/.ssh"
    _tmp=$(mktemp) || return 1
    printf '%s\n' "$_pk" > "$_tmp"
    if confirm_and_append "$_tmp" "$user_home/.ssh/authorized_keys"; then
        rm -f "$_tmp"
    fix_ssh_perms
        sshkey_on
    else
        rm -f "$_tmp"
        return 1
    fi
}

# 从 GitHub 导入公钥
import_github() {
    printf "GitHub 用户名: "
    read -r _un || return 1
    if ! printf '%s' "$_un" | grep -Eq '^[A-Za-z0-9-]{1,39}$'; then
        printf "${gl_hong}错误：GitHub 用户名格式无效。${gl_bai}\n" >&2
        return 1
    fi
    mkdir -p "$user_home/.ssh" && chmod 700 "$user_home/.ssh"
    _tmp=$(mktemp) || return 1
    if ! fetch -T 15 -o "$_tmp" "https://github.com/${_un}.keys"; then
        printf "${gl_hong}错误：下载 GitHub 公钥失败，未修改登录方式。${gl_bai}\n" >&2
        rm -f "$_tmp"
        return 1
    fi
    if [ ! -s "$_tmp" ]; then
        printf "${gl_hong}错误：该 GitHub 用户没有公钥，未修改登录方式。${gl_bai}\n" >&2
        rm -f "$_tmp"
        return 1
    fi
    if confirm_and_append "$_tmp" "$user_home/.ssh/authorized_keys"; then
        rm -f "$_tmp"
    fix_ssh_perms
        sshkey_on
    else
        rm -f "$_tmp"
        return 1
    fi
}

# 初始化获取目标普通用户
init_target_user() {
    while true; do
        printf "${gl_huang}请输入要配置公钥登录的普通用户名 (不可用 root): ${gl_bai}"
        read -r target_user || exit 0
        if id "$target_user" >/dev/null 2>&1; then
            if [ "$target_user" = "root" ]; then
                echo "错误：目标用户不能是 root！请重新输入。"
                continue
            fi
            # 获取该用户的家目录和所属主组
            user_home=$(pw usershow "$target_user" | cut -d: -f9)
            user_group=$(id -gn "$target_user")
            break
        else
            echo "错误：系统不存在用户 $target_user，请先使用 adduser 创建！"
        fi
    done
}

# 修复家目录 .ssh 权限的通用函数
fix_ssh_perms() {
    chown -R "$target_user:$user_group" "$user_home/.ssh"
    chmod 700 "$user_home/.ssh"
    [ -f "$user_home/.ssh/authorized_keys" ] && chmod 600 "$user_home/.ssh/authorized_keys"
}

# 主菜单
sshkey_panel() {
    root_use
    init_target_user

    while true; do
        clear
        _p_stat=$(grep -i "^PasswordAuthentication" /etc/ssh/sshd_config | tail -n 1 | awk '{print $2}' | tr '[:upper:]' '[:lower:]')
        _k_stat=$(grep -i "^PubkeyAuthentication" /etc/ssh/sshd_config | tail -n 1 | awk '{print $2}' | tr '[:upper:]' '[:lower:]')
        _r_stat=$(grep -i "^PermitRootLogin" /etc/ssh/sshd_config | tail -n 1 | awk '{print $2}' | tr '[:upper:]' '[:lower:]')
        
        if [ "$_p_stat" = "no" ] && [ "$_r_stat" = "no" ]; then
            _show_stat="${gl_hong}纯净密钥模式 (禁密码, 禁Root)${gl_bai}"
        elif [ "$_k_stat" = "no" ] && [ "$_r_stat" = "no" ]; then
            _show_stat="${gl_lv}普通密码模式 (禁用公钥认证, 禁Root)${gl_bai}"
        else
            _show_stat="${gl_huang}未锁定状态 (Root可能开启)${gl_bai}"
        fi

        _key_count=$(grep -c "^ssh-" "$user_home/.ssh/authorized_keys" 2>/dev/null || echo 0)

        printf "${gl_lv}FreeBSD 15 SSH 管理助手${gl_bai} [${_show_stat}]\n"
        echo "操作目标用户: ${gl_huang}${target_user}${gl_bai} (家目录: ${user_home})"
        echo "------------------------------------------------"
        echo "1. 为 ${target_user} 生成新密钥对 (ED25519)"
        echo "2. 为 ${target_user} 手动输入已有公钥"
        echo "3. 为 ${target_user} 从 GitHub 导入公钥"
        echo "4. 查看已存公钥内容 (authorized_keys)"
        echo "5. 编辑公钥文件 (vi)"
        echo "6. 恢复密码登录 (仅限密码，禁用公钥认证)"
        echo "0. 退出"
        echo "------------------------------------------------"
        echo "当前已存公钥数量: ${_key_count}"
        printf "${gl_huang}请选择: ${gl_bai}"
        read -r choice || exit 0
        
        case "$choice" in
            1)
                add_sshkey
                printf "
按回车继续..."; read -r _tmp || exit 0 ;;
            2)
                import_sshkey
                printf "按回车继续..."; read -r _tmp || exit 0 ;;
            3)
                import_github
                printf "按回车继续..."; read -r _tmp || exit 0 ;;
            4)
                echo "--- 当前 authorized_keys 内容 ---"
                [ -f "$user_home/.ssh/authorized_keys" ] && cat "$user_home/.ssh/authorized_keys" || echo "文件不存在"
                echo "--------------------------------"
                printf "按回车继续..."; read -r _tmp || exit 0 ;;
            5) vi "$user_home/.ssh/authorized_keys" ;;
            6)
                ssh_password_on
                printf "按回车继续..."; read -r _tmp || exit 0 ;;
            0) exit 0 ;;
        esac
    done
}

sshkey_panel
