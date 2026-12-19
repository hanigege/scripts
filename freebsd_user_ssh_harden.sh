#!/bin/sh
# FreeBSD SSH 一键加固：公钥登录 + 改端口 + 关密码
# 交互菜单三种模式：
#   1 公钥加固：选登录用户，普通用户禁 root / root 仅公钥，改端口关密码
#   2 开启 root 密码登录，保留普通用户登录（新装系统 root SSH 登不进时用）
#   3 开启 root 密码登录，关闭普通用户登录（仅 root 可登录）
# 用法：sh freebsd_user_ssh_harden.sh
#   root 运行可给任意用户配置；普通用户运行需 sudo（FreeBSD 默认无 sudo，
#   没有就先用 root 或面板 VNC 登录运行本脚本）。
# Linux 不用这个（Linux 用 linux_user_ssh_harden.sh / server_setup.sh，勿混）。

set -u

say()  { printf '\033[1;36m%s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m警告: %s\033[0m\n' "$*" >&2; }
err()  { printf '\033[1;31m错误: %s\033[0m\n' "$*" >&2; }
ask() { # ask 提示 默认值 -> REPLY
    if [ -n "${2:-}" ]; then
        printf '%s [%s]: ' "$1" "$2"
        read -r REPLY || REPLY=""
        REPLY="${REPLY:-$2}"
    else
        printf '%s: ' "$1"
        read -r REPLY || REPLY=""
    fi
}
confirm() {
    printf '%s [y/N]: ' "$1"
    read -r _ans || return 1
    case "$_ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}


# 把一组 sshd 指令写到配置顶部（首个生效值优先），删全局段同名旧指令，
# Match 块保留；校验通过才替换并重启。指令从 stdin 读，一行一条。
# 现有 Port 保留（开启 root 登录不改端口）。
apply_sshd_directives() {
    _cfg="/etc/ssh/sshd_config"
    [ -f "$_cfg" ] || { err "找不到 $_cfg"; return 1; }
    _bak="${_cfg}.bak.$(date +%Y%m%d%H%M%S)"
    $SUDO cp -a "$_cfg" "$_bak" && say "已备份 $_cfg -> $_bak"
    _orig="$(mktemp)" || return 1
    if ! $SUDO cat "$_cfg" > "$_orig" || [ ! -s "$_orig" ]; then
        err "读取 $_cfg 失败，未做任何修改"; rm -f "$_orig"; return 1
    fi
    _new="$(mktemp)" || { rm -f "$_orig"; return 1; }
    {
        printf '# 由 freebsd_user_ssh_harden.sh 生成 %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        cat
        awk '
            BEGIN { in_match=0 }
            /^[[:space:]]*[Mm]atch[[:space:]]/ { in_match=1 }
            !in_match {
                k = tolower($1)
                if (k == "permitrootlogin" || k == "allowusers" || \
                    k == "allowgroups" || k == "denyusers" || k == "denygroups" || \
                    k == "pubkeyauthentication" || k == "passwordauthentication" || \
                    k == "kbdinteractiveauthentication" || \
                    k == "challengeresponseauthentication" || \
                    k == "permitemptypasswords" || k == "maxauthtries" || \
                    k == "logingracetime" || k == "x11forwarding" || \
                    k == "allowagentforwarding") next
            }
            { print }
        ' "$_orig"
    } > "$_new"
    rm -f "$_orig"
    chmod 600 "$_new"
    if ! $SUDO /usr/sbin/sshd -t -f "$_new"; then
        err "新配置校验失败，未替换原配置（备份在 $_bak）"
        rm -f "$_new"; return 1
    fi
    $SUDO install -m 600 "$_new" "$_cfg" && rm -f "$_new"
    $SUDO sysrc sshd_enable="YES" >/dev/null 2>&1 || warn "sysrc sshd_enable 设置失败，请手动确认开机启用"
    $SUDO service sshd restart || { err "sshd 重启失败，请勿断开当前会话，检查配置与备份 $_bak"; return 1; }
}

# ---------- 身份与权限 ----------
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
    if ! command -v sudo >/dev/null 2>&1; then
        err "当前普通用户没有 sudo，无法修改 sshd 配置。"
        err "FreeBSD 默认不带 sudo：请用 root 或面板 VNC 登录后运行本脚本。"
        exit 1
    fi
    SUDO="sudo"
    say "普通用户运行：系统级步骤将通过 sudo 提权（可能需要输入你的密码）"
    sudo -v || { err "sudo 验证失败，未做任何修改"; exit 1; }
fi


# ---------- 模式选择 ----------
say "=== FreeBSD SSH 管理 ==="
echo "1. 公钥加固：导入 GitHub 公钥 + 改端口 + 关密码（选登录用户）"
echo "2. 开启 root 密码登录，保留普通用户登录"
echo "3. 开启 root 密码登录，关闭普通用户登录（仅 root）"
echo "0. 退出"
ask "请选择" "1"
case "$REPLY" in
    1) ;;
    2|3)
        warn "root 密码登录暴露在公网有被爆破风险，建议只临时开启，配好公钥后用模式 1 加固关掉。"
        if [ "$REPLY" = "2" ]; then
            confirm "确认开启 root 密码登录（普通用户登录保留）？" || { warn "已取消，未做任何修改"; exit 0; }
            apply_sshd_directives <<'EOF'
PermitRootLogin yes
PubkeyAuthentication yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
ChallengeResponseAuthentication yes
EOF
            say "已开启 root 密码登录，普通用户登录保留。端口不变，另开终端验证：ssh root@<本机IP>"
        else
            confirm "确认开启 root 密码登录并关闭普通用户登录（仅 root）？" || { warn "已取消，未做任何修改"; exit 0; }
            apply_sshd_directives <<'EOF'
PermitRootLogin yes
AllowUsers root
PubkeyAuthentication yes
PasswordAuthentication yes
KbdInteractiveAuthentication yes
ChallengeResponseAuthentication yes
EOF
            say "已开启 root 密码登录，普通用户登录已关闭。端口不变，另开终端验证：ssh root@<本机IP>"
        fi
        exit $?
        ;;
    0) exit 0 ;;
    *) err "无效选项"; exit 1 ;;
esac

default_user="${SUDO_USER:-$(id -un)}"
ask "要配置公钥登录的用户（普通用户将禁 root 登录；填 root 则 root 仅公钥登录）" "$default_user"
LOGIN_USER="$REPLY"
if ! id "$LOGIN_USER" >/dev/null 2>&1; then
    err "用户 $LOGIN_USER 不存在，未做任何修改"
    exit 1
fi
LOGIN_HOME="$(getent passwd "$LOGIN_USER" 2>/dev/null | cut -d: -f6)"
[ -n "$LOGIN_HOME" ] || { err "取不到 $LOGIN_USER 的家目录"; exit 1; }
AUTH_KEYS="$LOGIN_HOME/.ssh/authorized_keys"
if [ "$LOGIN_USER" = "root" ]; then
    say "模式：root 公钥登录（PermitRootLogin prohibit-password）"
else
    say "模式：普通用户 $LOGIN_USER 公钥登录（禁 root 登录，仅 $LOGIN_USER 可登录）"
fi

# ---------- 公钥 ----------
valid_pubkey_file() {
    _f="$1"; _ok=1
    [ -s "$_f" ] || return 1
    _tmp="$(mktemp)" || return 1
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        printf '%s\n' "$_line" > "$_tmp"
        if ssh-keygen -l -f "$_tmp" >/dev/null 2>&1; then _ok=0; break; fi
    done < "$_f"
    rm -f "$_tmp"
    return $_ok
}

show_keys() {
    _f="$1"; _n=0
    _tmp="$(mktemp)" || return 1
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        printf '%s\n' "$_line" > "$_tmp"
        if ssh-keygen -l -f "$_tmp" 2>/dev/null; then _n=$((_n+1)); fi
    done < "$_f"
    rm -f "$_tmp"
    say "共 $_n 把有效公钥"
    [ "$_n" -gt 0 ]
}

append_keys() { # append_keys 来源文件 authorized_keys，去重追加
    _src="$1"; _dst="$2"; _added=0; _skipped=0
    mkdir -p "$(dirname "$_dst")"; chmod 700 "$(dirname "$_dst")"
    touch "$_dst"; chmod 600 "$_dst"
    if [ -s "$_dst" ] && [ -n "$(tail -c 1 "$_dst")" ]; then printf '\n' >> "$_dst"; fi
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        if grep -qxF "$_line" "$_dst"; then _skipped=$((_skipped+1));
        else printf '%s\n' "$_line" >> "$_dst"; _added=$((_added+1)); fi
    done < "$_src"
    say "新增 $_added 把，已存在跳过 $_skipped 把"
}

say "=== FreeBSD SSH 加固：$LOGIN_USER 公钥登录 + 改端口 + 关密码 ==="

# 1) GitHub 公钥导入（fetch 是 FreeBSD 基础系统自带，不依赖 curl）
gh_user=""
while true; do
    ask "GitHub 用户名（必填，公钥从 github.com/<用户名>.keys 导入）"
    gh_user="$REPLY"
    if printf '%s' "$gh_user" | grep -Eq '^[A-Za-z0-9-]{1,39}$'; then break; fi
    err "GitHub 用户名不合法（只能含字母、数字、连字符，1-39 位），请重新输入"
done
tmp_keys="$(mktemp)" || exit 1
if ! fetch -q -o "$tmp_keys" "https://github.com/${gh_user}.keys" || [ ! -s "$tmp_keys" ]; then
    err "下载 https://github.com/${gh_user}.keys 失败或为空，未做任何修改"
    rm -f "$tmp_keys"; exit 1
fi
say "从 GitHub 用户 $gh_user 下载到以下公钥："
if ! show_keys "$tmp_keys"; then
    err "下载内容里没有有效公钥，未做任何修改"; rm -f "$tmp_keys"; exit 1
fi
if ! confirm "确认这些指纹是你自己的钥匙，导入到 $LOGIN_USER 的 authorized_keys？"; then
    warn "已取消，未做任何修改"; rm -f "$tmp_keys"; exit 1
fi
append_keys "$tmp_keys" "$AUTH_KEYS"
rm -f "$tmp_keys"
if [ "$(id -u)" -eq 0 ] && [ "$LOGIN_USER" != "root" ]; then
    chown -R "$LOGIN_USER" "$LOGIN_HOME/.ssh" 2>/dev/null || true
fi

# 2) 关密码前硬校验
if ! valid_pubkey_file "$AUTH_KEYS"; then
    err "$AUTH_KEYS 里没有有效公钥，中止：不会关闭密码登录"
    exit 1
fi

# 3) SSH 端口
ask "SSH 端口" "10521"; ssh_port="$REPLY"
case "$ssh_port" in *[!0-9]*|'') err "端口必须是数字"; exit 1 ;; esac
if [ "$ssh_port" -lt 1024 ] || [ "$ssh_port" -gt 65535 ]; then
    err "端口请用 1024-65535"; exit 1
fi
if sockstat -46 -l -P tcp 2>/dev/null | grep -Eq "[:.]${ssh_port}[[:space:]]" \
   && ! sockstat -46 -l -P tcp 2>/dev/null | grep -E "[:.]${ssh_port}[[:space:]]" | grep -q sshd; then
    err "端口 $ssh_port 已被其它服务占用"; exit 1
fi
warn "改端口前先确认云厂商安全组/防火墙已放行 $ssh_port，否则改完连不上"

# 4) 生成新 sshd_config：顶部前置指令，删全局段同名旧指令，Match 块保留
sshd_config="/etc/ssh/sshd_config"
[ -f "$sshd_config" ] || { err "找不到 $sshd_config"; exit 1; }
bak="${sshd_config}.bak.$(date +%Y%m%d%H%M%S)"
$SUDO cp -a "$sshd_config" "$bak" && say "已备份 $sshd_config -> $bak"
tmp_orig="$(mktemp)" || exit 1
if ! $SUDO cat "$sshd_config" > "$tmp_orig" || [ ! -s "$tmp_orig" ]; then
    err "读取 $sshd_config 失败，未做任何修改"
    rm -f "$tmp_orig"; exit 1
fi
tmp_cfg="$(mktemp)" || { rm -f "$tmp_orig"; exit 1; }
{
    printf '# 由 freebsd_user_ssh_harden.sh 生成 %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'Port %s\n' "$ssh_port"
    if [ "$LOGIN_USER" = "root" ]; then
        printf 'PermitRootLogin prohibit-password\n'
    else
        printf 'PermitRootLogin no\n'
        printf 'AllowUsers %s\n' "$LOGIN_USER"
    fi
    printf 'PubkeyAuthentication yes\n'
    printf 'PasswordAuthentication no\n'
    printf 'KbdInteractiveAuthentication no\n'
    printf 'ChallengeResponseAuthentication no\n'
    printf 'PermitEmptyPasswords no\n'
    printf 'MaxAuthTries 3\n'
    printf 'LoginGraceTime 30\n'
    printf 'X11Forwarding no\n'
    printf 'AllowAgentForwarding no\n'
    awk '
        BEGIN { in_match=0 }
        /^[[:space:]]*[Mm]atch[[:space:]]/ { in_match=1 }
        !in_match {
            k = tolower($1)
            if (k == "port" || k == "permitrootlogin" || k == "allowusers" || \
                k == "allowgroups" || k == "denyusers" || k == "denygroups" || \
                k == "pubkeyauthentication" || k == "passwordauthentication" || \
                k == "kbdinteractiveauthentication" || \
                k == "challengeresponseauthentication" || \
                k == "permitemptypasswords" || k == "maxauthtries" || \
                k == "logingracetime" || k == "x11forwarding" || \
                k == "allowagentforwarding") next
        }
        { print }
    ' "$tmp_orig"
} > "$tmp_cfg"
rm -f "$tmp_orig"
chmod 600 "$tmp_cfg"
if ! $SUDO /usr/sbin/sshd -t -f "$tmp_cfg"; then
    err "新配置校验失败，未替换原配置（备份在 $bak）"
    rm -f "$tmp_cfg"; exit 1
fi
$SUDO install -m 600 "$tmp_cfg" "$sshd_config" && rm -f "$tmp_cfg"

# 5) 确保开机启用并重启 sshd
$SUDO sysrc sshd_enable="YES" >/dev/null 2>&1 || warn "sysrc sshd_enable 设置失败，请手动确认开机启用"
$SUDO service sshd restart || { err "sshd 重启失败，请勿断开当前会话，检查配置与备份 $bak"; exit 1; }

say "SSH 加固完成：端口 $ssh_port，仅 $LOGIN_USER 公钥登录，密码已关$([ "$LOGIN_USER" != "root" ] && echo '，root 登录已禁')。"
warn "先不要断开当前会话！另开一个终端验证能登录再关： ssh -p $ssh_port $LOGIN_USER@<本机IP>"
