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

# 开启密钥登录模式 (关闭密码登录)
sshkey_on() {
    cp -p /etc/ssh/sshd_config /etc/ssh/sshd_config.bak || return 1
    
    modify_sshd "UsePAM" "no"
    modify_sshd "PermitRootLogin" "prohibit-password"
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
    
    restart_ssh
    printf "${gl_lv}已切换至：仅限密钥登录 (密码功能已关闭)${gl_bai}\n"
}

# 恢复密码登录模式 (暴力清理并还原，同时彻底关闭证书登录)
ssh_password_on() {
    cp -p /etc/ssh/sshd_config /etc/ssh/sshd_config.bak || return 1
    # 恢复密码模式必须开启 UsePAM
    modify_sshd "UsePAM" "yes"
    modify_sshd "PermitRootLogin" "yes"
    modify_sshd "PasswordAuthentication" "yes"
    # 核心修改：关闭证书登录功能
    modify_sshd "PubkeyAuthentication" "no"
    modify_sshd "ChallengeResponseAuthentication" "yes"
    modify_sshd "KbdInteractiveAuthentication" "yes"
    modify_sshd "AllowTcpForwarding" "no"
    modify_sshd "AllowAgentForwarding" "no"
    modify_sshd "X11Forwarding" "no"
    modify_sshd "ClientAliveInterval" "300"
    modify_sshd "ClientAliveCountMax" "2"
    set_session_timeout
    
    restart_ssh
    printf "${gl_huang}已切换至：仅限密码登录 (证书登录已完全禁用)${gl_bai}\n"
}

# 主菜单
sshkey_panel() {
    root_use
    while true; do
        clear
        # 获取当前状态 (取最后一行生效的配置)
        _p_stat=$(grep -i "^PasswordAuthentication" /etc/ssh/sshd_config | tail -n 1 | awk '{print $2}' | tr '[:upper:]' '[:lower:]')
        _k_stat=$(grep -i "^PubkeyAuthentication" /etc/ssh/sshd_config | tail -n 1 | awk '{print $2}' | tr '[:upper:]' '[:lower:]')
        
        # 逻辑判断当前模式
        if [ "$_p_stat" = "no" ]; then
            _show_stat="${gl_hong}密钥模式 (禁密码)${gl_bai}"
        elif [ "$_k_stat" = "no" ]; then
            _show_stat="${gl_lv}密码模式 (禁用公钥认证)${gl_bai}"
        else
            _show_stat="${gl_huang}混合模式${gl_bai}"
        fi

        _key_count=$(grep -c "^ssh-" /root/.ssh/authorized_keys 2>/dev/null || echo 0)

        printf "${gl_lv}FreeBSD 15 SSH 管理助手${gl_bai} [${_show_stat}]\n"
        echo "------------------------------------------------"
        echo "1. 生成新密钥对 (ED25519)"
        echo "2. 手动输入已有公钥"
        echo "3. 从 GitHub 导入公钥"
        echo "4. 查看已存公钥内容 (authorized_keys)"
        echo "5. 编辑公钥文件 (vi)"
        echo "6. 恢复密码登录 (仅限密码，禁用公钥认证)"
        echo "0. 退出"
        echo "------------------------------------------------"
        echo "当前已存公钥数量: ${_key_count}"
        printf "${gl_huang}请选择: ${gl_bai}"
        read choice
        
        case "$choice" in
            1) 
                mkdir -p /root/.ssh && chmod 700 /root/.ssh
                ssh-keygen -t ed25519 -C "admin@vps" -f "/root/.ssh/sshkey" -N ""
                cat "/root/.ssh/sshkey.pub" >> /root/.ssh/authorized_keys
                printf "\n私钥已生成，务必复制保存:\n"
                cat "/root/.ssh/sshkey"
                sshkey_on
                printf "\n按回车继续..."; read _tmp ;;
            2) 
                printf "输入公钥内容: "; read _pk
                if [ -n "$_pk" ]; then
                    mkdir -p /root/.ssh && chmod 700 /root/.ssh
                    echo "$_pk" >> /root/.ssh/authorized_keys
                    chmod 600 /root/.ssh/authorized_keys
                    sshkey_on
                fi
                printf "按回车继续..."; read _tmp ;;
            3)
                printf "GitHub 用户名: "; read _un
                if [ -n "$_un" ]; then
                    mkdir -p /root/.ssh && chmod 700 /root/.ssh
                    fetch -o - "https://github.com/${_un}.keys" >> /root/.ssh/authorized_keys
                    chmod 600 /root/.ssh/authorized_keys
                    sshkey_on
                fi
                printf "按回车继续..."; read _tmp ;;
            4)
                echo "--- 当前 authorized_keys 内容 ---"
                [ -f /root/.ssh/authorized_keys ] && cat /root/.ssh/authorized_keys || echo "文件不存在"
                echo "--------------------------------"
                printf "按回车继续..."; read _tmp ;;
            5) vi /root/.ssh/authorized_keys ;;
            6)
                ssh_password_on
                printf "按回车继续..."; read _tmp ;;
            0) exit 0 ;;
        esac
    done
}

sshkey_panel
