#!/usr/bin/env bash
# Linux 普通用户 SSH 一键加固：公钥登录 + 改端口 + 关密码 + 禁 root
# 适用：Debian/Ubuntu、Alpine（RHEL 系尽力）。新系统不许 root 登录、
# 只有普通用户（云厂商默认 ubuntu/debian 等账号）时用这个。
# 用法：bash linux_user_ssh_harden.sh   （普通用户直接跑，特权步骤内部 sudo）
# FreeBSD 不用这个（FreeBSD 用 pf_manager.sh 及 FreeBSD 专用脚本，勿混）。
# Alpine 新机没有 bash/curl，先执行：apk add bash curl sudo

set -u

say()  { printf '\033[1;36m%s\033[0m\n' "$*"; }
warn() { printf '\033[1;33m警告: %s\033[0m\n' "$*" >&2; }
err()  { printf '\033[1;31m错误: %s\033[0m\n' "$*" >&2; }
ask()  { # ask 提示 默认值 -> REPLY
    local prompt="$1" def="${2:-}"
    if [ -n "$def" ]; then
        read -r -p "$prompt [$def]: " REPLY || REPLY=""
        REPLY="${REPLY:-$def}"
    else
        read -r -p "$prompt: " REPLY || REPLY=""
    fi
}
confirm() {
    local ans
    read -r -p "$1 [y/N]: " ans || return 1
    case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

# ---------- 身份与权限 ----------
# 登录用户 = 目标用户：sudo 运行时取 SUDO_USER，直接运行取当前用户。
# root 直接运行则拒绝：本脚本是普通用户口径（禁 root），root 场景用 server_setup.sh。
LOGIN_USER="${SUDO_USER:-$(id -un)}"
if [ "$LOGIN_USER" = "root" ]; then
    err "当前是 root 且无 SUDO_USER：本脚本专为普通用户加固（会禁 root 登录）。"
    err "root 公钥登录场景请用 server_setup.sh 的 SSH 模块。"
    exit 1
fi
LOGIN_HOME="$(getent passwd "$LOGIN_USER" 2>/dev/null | cut -d: -f6)"
[ -n "$LOGIN_HOME" ] || LOGIN_HOME="$HOME"
AUTH_KEYS="$LOGIN_HOME/.ssh/authorized_keys"

SUDO=""
if [ "$(id -u)" -ne 0 ]; then
    if ! command -v sudo >/dev/null 2>&1; then
        err "当前普通用户没有 sudo，无法修改 sshd 配置；请先给 $LOGIN_USER 开 sudo 权限"
        exit 1
    fi
    SUDO="sudo"
    say "普通用户 $LOGIN_USER 运行：系统级步骤将通过 sudo 提权（可能需要输入你的密码）"
    sudo -v || { err "sudo 验证失败，未做任何修改"; exit 1; }
fi

# ---------- 系统与依赖 ----------
OS_ID="unknown"; OS_LIKE=""
if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    OS_ID="${ID:-unknown}"; OS_LIKE="${ID_LIKE:-}"
fi
case "$OS_ID $OS_LIKE" in
    *alpine*) PKG="apk" ;;
    *debian*|*ubuntu*) PKG="apt" ;;
    *rhel*|*centos*|*fedora*|*rocky*|*alma*) PKG="dnf" ;;
    *) PKG="unknown" ;;
esac

pkg_install() {
    case "$PKG" in
        apt) $SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq && $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" ;;
        apk) $SUDO apk add --no-cache "$@" ;;
        dnf) $SUDO dnf install -y -q "$@" ;;
        *) err "不支持的系统（$OS_ID），请手动安装: $*"; return 1 ;;
    esac
}

command -v ssh-keygen >/dev/null || pkg_install openssh-client 2>/dev/null || pkg_install openssh-keygen || exit 1
command -v curl >/dev/null || pkg_install curl || exit 1

# ---------- 公钥 ----------
valid_pubkey_file() { # 文件里至少一把 ssh-keygen 能验过的公钥
    local f="$1" line tmp ok=1
    [ -s "$f" ] || return 1
    tmp="$(mktemp)" || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        printf '%s\n' "$line" > "$tmp"
        if ssh-keygen -l -f "$tmp" >/dev/null 2>&1; then ok=0; break; fi
    done < "$f"
    rm -f "$tmp"
    return $ok
}

show_keys() {
    local f="$1" line tmp n=0
    tmp="$(mktemp)" || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        printf '%s\n' "$line" > "$tmp"
        if ssh-keygen -l -f "$tmp" 2>/dev/null; then n=$((n+1)); fi
    done < "$f"
    rm -f "$tmp"
    say "共 $n 把有效公钥"
    [ "$n" -gt 0 ]
}

append_keys() { # append_keys 来源文件 authorized_keys，去重追加
    local src="$1" dst="$2" line added=0 skipped=0
    mkdir -p "$(dirname "$dst")"; chmod 700 "$(dirname "$dst")"
    touch "$dst"; chmod 600 "$dst"
    if [ -s "$dst" ] && [ -n "$(tail -c 1 "$dst")" ]; then printf '\n' >> "$dst"; fi
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        if grep -qxF "$line" "$dst"; then skipped=$((skipped+1));
        else printf '%s\n' "$line" >> "$dst"; added=$((added+1)); fi
    done < "$src"
    say "新增 $added 把，已存在跳过 $skipped 把"
}

say "=== Linux 普通用户 SSH 加固：$LOGIN_USER 公钥登录 + 改端口 + 关密码 + 禁 root ==="

# 1) GitHub 公钥导入（校验+指纹确认，防打错用户名给陌生人开门）
gh_user=""
while true; do
    ask "GitHub 用户名（必填，公钥从 github.com/<用户名>.keys 导入）"
    gh_user="$REPLY"
    if printf '%s' "$gh_user" | grep -Eq '^[A-Za-z0-9-]{1,39}$'; then break; fi
    err "GitHub 用户名不合法（只能含字母、数字、连字符，1-39 位），请重新输入"
done
tmp_keys="$(mktemp)" || exit 1
if ! curl -fsSL --max-time 15 -o "$tmp_keys" "https://github.com/${gh_user}.keys" || [ ! -s "$tmp_keys" ]; then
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
# sudo 运行时文件属主可能是 root，修回登录用户（sshd 对属主/权限严格）
if [ "$(id -u)" -eq 0 ]; then
    chown -R "$LOGIN_USER" "$LOGIN_HOME/.ssh" 2>/dev/null || true
fi

# 2) 关密码前硬校验：没有有效公钥绝不关密码，防锁死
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
if command -v ss >/dev/null && ss -tln 2>/dev/null | grep -Eq "[:.]${ssh_port}[[:space:]]" \
   && ! ss -tlnp 2>/dev/null | grep -E "[:.]${ssh_port}[[:space:]]" | grep -q sshd; then
    err "端口 $ssh_port 已被其它服务占用"; exit 1
fi
warn "改端口前先确认云厂商安全组/防火墙已放行 $ssh_port，否则改完连不上"

# 4) 生成新 sshd_config：顶部前置指令（首个生效值优先，压过 Include），
#    删除全局段同名旧指令，Match 块原样保留
sshd_config="/etc/ssh/sshd_config"
[ -f "$sshd_config" ] || { err "找不到 $sshd_config"; exit 1; }
bak="${sshd_config}.bak.$(date +%Y%m%d%H%M%S)"
$SUDO cp -a "$sshd_config" "$bak" && say "已备份 $sshd_config -> $bak"
# 原配置可能 600 权限普通用户读不了，经 sudo 读出；读不到就中止
tmp_orig="$(mktemp)" || exit 1
if ! $SUDO cat "$sshd_config" > "$tmp_orig" || [ ! -s "$tmp_orig" ]; then
    err "读取 $sshd_config 失败，未做任何修改"
    rm -f "$tmp_orig"; exit 1
fi
tmp_cfg="$(mktemp)" || { rm -f "$tmp_orig"; exit 1; }
{
    printf '# 由 linux_user_ssh_harden.sh 生成 %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'Port %s\n' "$ssh_port"
    printf 'PermitRootLogin no\n'
    printf 'AllowUsers %s\n' "$LOGIN_USER"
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
        BEGIN { IGNORECASE=1; in_match=0 }
        /^[[:space:]]*Match[[:space:]]/ { in_match=1 }
        !in_match && /^[[:space:]]*(Port|PermitRootLogin|AllowUsers|AllowGroups|DenyUsers|DenyGroups|PubkeyAuthentication|PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PermitEmptyPasswords|MaxAuthTries|LoginGraceTime|X11Forwarding|AllowAgentForwarding)[[:space:]]/ { next }
        { print }
    ' "$tmp_orig"
} > "$tmp_cfg"
rm -f "$tmp_orig"
chmod 600 "$tmp_cfg"
if ! $SUDO sshd -t -f "$tmp_cfg"; then
    err "新配置校验失败，未替换原配置（备份在 $bak）"
    rm -f "$tmp_cfg"; exit 1
fi
$SUDO install -m 600 "$tmp_cfg" "$sshd_config" && rm -f "$tmp_cfg"

# SELinux 强制模式下给新端口打标签
if command -v getenforce >/dev/null && [ "$(getenforce)" = "Enforcing" ] && command -v semanage >/dev/null; then
    $SUDO semanage port -a -t ssh_port_t -p tcp "$ssh_port" 2>/dev/null \
        || $SUDO semanage port -m -t ssh_port_t -p tcp "$ssh_port" 2>/dev/null \
        || warn "SELinux 端口标签设置失败，sshd 可能起不来"
fi

# 5) 重启 SSH（含 Ubuntu ssh.socket 激活的情况）
if command -v systemctl >/dev/null; then
    if systemctl cat ssh.socket >/dev/null 2>&1; then
        $SUDO mkdir -p /etc/systemd/system/ssh.socket.d
        printf '[Socket]\nListenStream=\nListenStream=%s\n' "$ssh_port" \
            | $SUDO tee /etc/systemd/system/ssh.socket.d/override.conf >/dev/null
        $SUDO systemctl daemon-reload
        $SUDO systemctl restart ssh.socket 2>/dev/null || true
    fi
    $SUDO systemctl restart ssh 2>/dev/null || $SUDO systemctl restart sshd 2>/dev/null \
        || { err "SSH 服务重启失败，请勿断开当前会话，检查配置与备份 $bak"; exit 1; }
elif command -v rc-service >/dev/null; then
    $SUDO rc-service sshd restart || { err "SSH 服务重启失败，请勿断开当前会话"; exit 1; }
else
    warn "未识别服务管理器，请手动重启 sshd"
fi

say "SSH 加固完成：端口 $ssh_port，仅 $LOGIN_USER 公钥登录，密码与 root 登录已关。"
warn "先不要断开当前会话！另开一个终端验证能登录再关： ssh -p $ssh_port $LOGIN_USER@<本机IP>"
