#!/usr/bin/env bash
# 新机器初始化：系统基础（上海时区+释放53端口）/ SSH 公钥+端口+加固 / tmux / Neovim / 中文语言环境
# 交互菜单：一键全部，或分别安装。支持 Debian/Ubuntu、Alpine（RHEL 系尽力），x86_64 与 arm64 均可
# （Neovim/stylua 官方包按 uname -m 自动选架构；2026-12-22 在 ARM Debian 13 真机核查通过）。
# 用法：bash server_setup.sh    （root 或普通用户均可：普通用户运行时特权步骤内部 sudo 提权，
# SSH 公钥装到目标用户、加固为禁 root+仅该用户公钥登录；root 运行时公钥装 root）
# Alpine 新机没有 bash/curl，先执行：apk add bash curl

set -u

# ---------- 基础 ----------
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
confirm() { # confirm 提示 -> 0/1，默认否
    local ans
    read -r -p "$1 [y/N]: " ans || return 1
    case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

detect_os() {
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
}

pkg_install() {
    case "$PKG" in
        apt) $SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq && $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$@" ;;
        apk) $SUDO apk add --no-cache "$@" ;;
        dnf) $SUDO dnf install -y -q "$@" ;;
        *) err "不支持的系统（$OS_ID），请手动安装: $*"; return 1 ;;
    esac
}

# 目标用户：root 运行时取 SUDO_USER，否则当前用户；配置写其家目录
TARGET_USER="${SUDO_USER:-$(id -un)}"
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6)"
[ -n "$TARGET_HOME" ] || TARGET_HOME="$HOME"

# 特权前缀：root 运行为空；普通用户运行走 sudo（改系统配置/装包/重启服务时用）
SUDO=""
if [ "$(id -u)" -ne 0 ] && command -v sudo >/dev/null 2>&1; then SUDO="sudo"; fi

ensure_privilege() { # 系统级模块入口校验：root 或可用 sudo
    if [ "$(id -u)" -eq 0 ]; then return 0; fi
    if [ -z "$SUDO" ]; then
        err "当前是普通用户且没有 sudo，无法修改系统配置；请用有 sudo 权限的账号或 root 运行"
        return 1
    fi
    say "普通用户运行：系统级步骤将通过 sudo 提权（可能需要输入你的密码）"
    sudo -v || { err "sudo 验证失败，未做任何修改"; return 1; }
}

backup_file() { # 存在则带时间戳备份
    [ -e "$1" ] || return 0
    local bak="$1.bak.$(date +%Y%m%d%H%M%S)"
    $SUDO cp -a "$1" "$bak" && say "已备份 $1 -> $bak"
}

# ---------- 系统基础：上海时区 + 释放 53 端口 ----------
setup_timezone() {
    local tz="Asia/Shanghai" cur=""
    if command -v timedatectl >/dev/null 2>&1; then
        cur="$(timedatectl show -p Timezone --value 2>/dev/null)"
    fi
    if [ -z "$cur" ] && [ -L /etc/localtime ]; then
        cur="$(readlink /etc/localtime | sed 's|.*/zoneinfo/||')"
    fi
    if [ -z "$cur" ] && [ -r /etc/timezone ]; then
        cur="$(cat /etc/timezone)"
    fi
    if [ "$cur" = "$tz" ]; then
        say "时区已是 $tz，跳过（当前时间 $(date '+%Y-%m-%d %H:%M:%S %Z')）"
        return 0
    fi
    if command -v timedatectl >/dev/null 2>&1; then
        say "时区：${cur:-未知} -> $tz（如需回滚：timedatectl set-timezone ${cur:-UTC}）"
    else
        say "时区：${cur:-未知} -> $tz（如需回滚：ln -sf /usr/share/zoneinfo/${cur:-UTC} /etc/localtime）"
    fi
    # 有 systemd 优先 timedatectl；容器等环境失败则回退软链
    if command -v timedatectl >/dev/null 2>&1 && $SUDO timedatectl set-timezone "$tz" 2>/dev/null; then
        :
    else
        if [ ! -e "/usr/share/zoneinfo/$tz" ]; then
            pkg_install tzdata || { err "tzdata 安装失败，时区未改"; return 1; }
        fi
        $SUDO ln -sf "/usr/share/zoneinfo/$tz" /etc/localtime || { err "时区软链设置失败"; return 1; }
        printf '%s\n' "$tz" | $SUDO tee /etc/timezone >/dev/null 2>&1 || true
    fi
    say "时区完成：$(date '+%Y-%m-%d %H:%M:%S %Z')"
}

# 释放 53 端口：安全折中法——不关不停用 systemd-resolved，
# 只关它的本地 stub 监听（127.0.0.53:53），resolved 继续跑、系统 DNS 不断。
setup_release53() {
    if ! command -v systemctl >/dev/null 2>&1 \
       || ! systemctl cat systemd-resolved.service >/dev/null 2>&1; then
        say "未检测到 systemd-resolved，53 端口未被系统 stub 占用，跳过"
        return 0
    fi
    if ! systemctl is-active --quiet systemd-resolved; then
        say "systemd-resolved 未运行，53 端口未被其占用，跳过"
        return 0
    fi
    local stub_listen=""
    if command -v ss >/dev/null 2>&1; then
        stub_listen="$(ss -tuln 2>/dev/null | grep -E '127\.0\.0\.5[34]:53[[:space:]]' || true)"
    fi
    if [ -z "$stub_listen" ]; then
        say "systemd-resolved 未监听 127.0.0.53:53（53 已释放或 stub 本就关着），跳过"
        return 0
    fi
    # 53 上若还有别的服务在听，只警告不动它
    if command -v ss >/dev/null 2>&1; then
        local others
        others="$(ss -tulnp 2>/dev/null | grep -E '[:.]53[[:space:]]' | grep -v 'systemd-resolve' || true)"
        [ -n "$others" ] && warn "53 端口另有服务在监听（本脚本不会动它）：$others"
    fi

    # 改动前先测一次 DNS，改后对照：改前就不通则不拿改后结果判失败
    local dns_before=1
    if timeout 10 getent hosts github.com >/dev/null 2>&1; then dns_before=0; fi

    # drop-in 写 DNSStubListener=no（语义同改主配置；回滚=删此文件）
    local dropin_dir="/etc/systemd/resolved.conf.d"
    local dropin="$dropin_dir/99-server-setup-no-stub.conf"
    local dropin_existed=0
    $SUDO mkdir -p "$dropin_dir" || { err "无法创建 $dropin_dir"; return 1; }
    if [ -e "$dropin" ]; then dropin_existed=1; backup_file "$dropin"; fi
    printf '# 由 server_setup.sh 生成：关闭 resolved 本地 stub 监听，释放 53 端口\n[Resolve]\nDNSStubListener=no\n' | $SUDO tee "$dropin" >/dev/null \
        || { err "写入 $dropin 失败，未做其它修改"; return 1; }

    # resolv.conf 保护：stub 关掉后若还指着 127.0.0.53，解析会断。
    # 软链到 stub 版（Ubuntu 默认）-> 改指上游名单版；普通文件且只有
    # 127.0.0.53 一个 nameserver -> 备份后换成上游名单内容。
    local resolv_old_link="" resolv_backup=""
    if [ -L /etc/resolv.conf ]; then
        resolv_old_link="$(readlink /etc/resolv.conf)"
        case "$resolv_old_link" in
            *stub-resolv.conf)
                if [ -e /run/systemd/resolve/resolv.conf ]; then
                    $SUDO ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf
                    say "resolv.conf 已改指上游名单版（原指 stub，stub 关闭后会断解析）"
                else
                    warn "/run/systemd/resolve/resolv.conf 不存在，resolv.conf 未改，stub 关闭后请手动确认 DNS"
                    resolv_old_link=""
                fi
                ;;
            *) resolv_old_link="" ;;
        esac
    elif [ -f /etc/resolv.conf ] \
         && grep -Eq '^[[:space:]]*nameserver[[:space:]]+127\.0\.0\.53[[:space:]]*$' /etc/resolv.conf \
         && ! grep -E '^[[:space:]]*nameserver[[:space:]]+' /etc/resolv.conf | grep -qv '127\.0\.0\.53'; then
        if [ -s /run/systemd/resolve/resolv.conf ]; then
            backup_file /etc/resolv.conf
            resolv_backup="$(ls -t /etc/resolv.conf.bak.* 2>/dev/null | head -1)"
            $SUDO cp /run/systemd/resolve/resolv.conf /etc/resolv.conf
            say "resolv.conf 原只有 stub 地址，已备份并换成上游服务器名单"
        else
            warn "resolv.conf 只有 stub 地址且拿不到上游名单，未改它，stub 关闭后请手动确认 DNS"
        fi
    fi

    $SUDO systemctl reload-or-restart systemd-resolved 2>/dev/null \
        || $SUDO systemctl restart systemd-resolved 2>/dev/null

    # 验收：stub 不再监听 53，且改前能解析则改后也必须能
    local ok=0
    if command -v ss >/dev/null 2>&1 \
       && ss -tuln 2>/dev/null | grep -Eq '127\.0\.0\.5[34]:53[[:space:]]'; then
        ok=1
    fi
    if [ "$ok" -eq 0 ] && [ "$dns_before" -eq 0 ]; then
        timeout 10 getent hosts github.com >/dev/null 2>&1 || ok=1
    fi
    if [ "$ok" -ne 0 ]; then
        err "释放 53 后验收未通过（stub 仍在监听或 DNS 解析中断），正在自动回滚"
        if [ "$dropin_existed" -eq 0 ]; then $SUDO rm -f "$dropin"; fi
        if [ -n "$resolv_old_link" ]; then $SUDO ln -sf "$resolv_old_link" /etc/resolv.conf; fi
        if [ -n "$resolv_backup" ]; then $SUDO cp -a "$resolv_backup" /etc/resolv.conf; fi
        $SUDO systemctl reload-or-restart systemd-resolved 2>/dev/null \
            || $SUDO systemctl restart systemd-resolved 2>/dev/null
        err "已回滚到改动前状态，请检查 systemd-resolved 状态后重试"
        return 1
    fi
    say "53 端口已释放：systemd-resolved 继续运行，仅关闭本地 stub 监听"
    say "回滚方法：删除 $dropin 并 systemctl restart systemd-resolved（resolv.conf 如需恢复指回 stub 版）"
}

setup_system() {
    say "=== 系统基础：上海时区 + 释放 53 端口 ==="
    ensure_privilege || return 1
    local rc=0
    setup_timezone || rc=1
    setup_release53 || rc=1
    return $rc
}

# ---------- SSH ----------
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

show_keys() { # 显示数量与指纹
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
    # 保证末尾有换行，避免新钥匙和最后一行粘连
    if [ -s "$dst" ] && [ -n "$(tail -c 1 "$dst")" ]; then printf '\n' >> "$dst"; fi
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|'#'*) continue ;; esac
        if grep -qxF "$line" "$dst"; then skipped=$((skipped+1));
        else printf '%s\n' "$line" >> "$dst"; added=$((added+1)); fi
    done < "$src"
    say "新增 $added 把，已存在跳过 $skipped 把"
}

setup_ssh() {
    say "=== SSH：GitHub 公钥 + 改端口 + 加固 ==="
    ensure_privilege || return 1
    command -v ssh-keygen >/dev/null || pkg_install openssh-client 2>/dev/null || pkg_install openssh-keygen || return 1
    command -v curl >/dev/null || pkg_install curl || return 1

    # 登录用户 = 目标用户：root 运行（无 SUDO_USER）装 root 并保留 root 公钥登录；
    # 普通用户运行或 sudo 运行时装该用户，加固为禁 root、仅该用户可登录
    local login_user="$TARGET_USER" login_home="$TARGET_HOME" auth_keys
    auth_keys="$login_home/.ssh/authorized_keys"
    if [ "$login_user" = "root" ]; then
        say "模式：root 公钥登录（PermitRootLogin prohibit-password）"
    else
        say "模式：普通用户 $login_user 公钥登录（禁 root 登录，仅 $login_user 可登录）"
    fi

    # 1) GitHub 公钥导入（校验+指纹确认，防打错用户名给陌生人开门）
    local gh_user=""
    while true; do
        ask "GitHub 用户名（必填，公钥从 github.com/<用户名>.keys 导入）"
        gh_user="$REPLY"
        if printf '%s' "$gh_user" | grep -Eq '^[A-Za-z0-9-]{1,39}$'; then break; fi
        err "GitHub 用户名不合法（只能含字母、数字、连字符，1-39 位），请重新输入"
    done
    local tmp_keys; tmp_keys="$(mktemp)" || return 1
    if ! curl -fsSL --max-time 15 -o "$tmp_keys" "https://github.com/${gh_user}.keys" || [ ! -s "$tmp_keys" ]; then
        err "下载 https://github.com/${gh_user}.keys 失败或为空，未做任何修改"
        rm -f "$tmp_keys"; return 1
    fi
    say "从 GitHub 用户 $gh_user 下载到以下公钥："
    if ! show_keys "$tmp_keys"; then
        err "下载内容里没有有效公钥，未做任何修改"; rm -f "$tmp_keys"; return 1
    fi
    if ! confirm "确认这些指纹是你自己的钥匙，导入到 $login_user 的 authorized_keys？"; then
        warn "已取消，未做任何修改"; rm -f "$tmp_keys"; return 1
    fi
    append_keys "$tmp_keys" "$auth_keys"
    rm -f "$tmp_keys"
    # sudo 运行时文件属主可能是 root，修回登录用户（sshd 对属主/权限严格）
    if [ "$(id -u)" -eq 0 ] && [ "$login_user" != "root" ]; then
        chown -R "$login_user" "$login_home/.ssh" 2>/dev/null || true
    fi

    # 2) 关密码前硬校验
    if ! valid_pubkey_file "$auth_keys"; then
        err "$auth_keys 里没有有效公钥，中止：不会关闭密码登录"
        return 1
    fi

    # 3) SSH 端口
    ask "SSH 端口" "10521"; local ssh_port="$REPLY"
    case "$ssh_port" in *[!0-9]*|'') err "端口必须是数字"; return 1 ;; esac
    if [ "$ssh_port" -lt 1024 ] || [ "$ssh_port" -gt 65535 ]; then
        err "端口请用 1024-65535"; return 1
    fi
    if command -v ss >/dev/null && ss -tln 2>/dev/null | grep -Eq "[:.]${ssh_port}[[:space:]]" \
       && ! ss -tlnp 2>/dev/null | grep -E "[:.]${ssh_port}[[:space:]]" | grep -q sshd; then
        err "端口 $ssh_port 已被其它服务占用"; return 1
    fi
    warn "改端口前先确认云厂商安全组/防火墙已放行 $ssh_port，否则改完连不上"

    # 4) 生成新 sshd_config：顶部前置指令（首个生效值优先，压过 Include），
    #    删除全局段同名旧指令，Match 块原样保留
    local sshd_config="/etc/ssh/sshd_config" tmp_cfg
    [ -f "$sshd_config" ] || { err "找不到 $sshd_config"; return 1; }
    backup_file "$sshd_config"
    # 原配置可能 600 权限普通用户读不了，经 sudo 读出；读不到就中止，
    # 不能静默生成丢了原有 Match 块等内容的残缺配置
    local tmp_orig; tmp_orig="$(mktemp)" || return 1
    if ! $SUDO cat "$sshd_config" > "$tmp_orig" || [ ! -s "$tmp_orig" ]; then
        err "读取 $sshd_config 失败，未做任何修改"
        rm -f "$tmp_orig"; return 1
    fi
    tmp_cfg="$(mktemp)" || { rm -f "$tmp_orig"; return 1; }
    {
        printf '# 由 server_setup.sh 生成 %s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
        printf 'Port %s\n' "$ssh_port"
        if [ "$login_user" = "root" ]; then
            printf 'PermitRootLogin prohibit-password\n'
        else
            printf 'PermitRootLogin no\n'
            printf 'AllowUsers %s\n' "$login_user"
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
            BEGIN { IGNORECASE=1; in_match=0 }
            /^[[:space:]]*Match[[:space:]]/ { in_match=1 }
            !in_match && /^[[:space:]]*(Port|PermitRootLogin|AllowUsers|AllowGroups|DenyUsers|DenyGroups|PubkeyAuthentication|PasswordAuthentication|KbdInteractiveAuthentication|ChallengeResponseAuthentication|PermitEmptyPasswords|MaxAuthTries|LoginGraceTime|X11Forwarding|AllowAgentForwarding)[[:space:]]/ { next }
            { print }
        ' "$tmp_orig"
    } > "$tmp_cfg"
    rm -f "$tmp_orig"
    chmod 600 "$tmp_cfg"
    if ! $SUDO sshd -t -f "$tmp_cfg"; then
        err "新配置校验失败，未替换原配置（备份在 ${sshd_config}.bak.*）"
        rm -f "$tmp_cfg"; return 1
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
            || { err "SSH 服务重启失败，请勿断开当前会话，检查配置与备份"; return 1; }
    elif command -v rc-service >/dev/null; then
        $SUDO rc-service sshd restart || { err "SSH 服务重启失败，请勿断开当前会话"; return 1; }
    else
        warn "未识别服务管理器，请手动重启 sshd"
    fi

    say "SSH 已改到端口 $ssh_port，仅公钥登录。"
    warn "先不要断开当前会话！另开一个终端验证能登录再关： ssh -p $ssh_port $login_user@<本机IP>"
}

# ---------- tmux ----------
setup_tmux() {
    say "=== tmux 安装与配置 ==="
    command -v tmux >/dev/null || pkg_install tmux || return 1
    local conf="$TARGET_HOME/.tmux.conf"
    backup_file "$conf"
    # 配置出自 https://purodn.eu.org/posts/linux/tmux-basic-config/
    # 审计修正：default-terminal 用 tmux-256color（terminfo 有才用），
    # 补 escape-time/focus-events/history-limit（nvim 延迟与回滚）
    local term="xterm-256color"
    infocmp tmux-256color >/dev/null 2>&1 && term="tmux-256color"
    cat > "$conf" <<EOF
# --- 基础设置 ---
set -g mouse off
set -g base-index 1
set -g pane-base-index 1
set -g renumber-windows on
set -g history-limit 50000
set -sg escape-time 10
set -g focus-events on

# --- 状态栏美化（通用无乱码版） ---
set -g status-style "bg=#282c34,fg=#abb2bf"
set -g status-left-length 30
set -g status-left "#[bg=#61afef,fg=#282c34,bold] #S #[bg=default,fg=#61afef] "

# vi 风格复制模式，y 复制并同步到系统剪贴板（OSC 52）
setw -g mode-keys vi
bind-key -T copy-mode-vi y send-keys -X copy-selection-and-cancel
set -s set-clipboard on

# 颜色与转义支持
set -g default-terminal "$term"
set-option -ga terminal-overrides ",xterm-256color:Tc"

# Ctrl+a 后按 r 重读配置
bind r source-file ~/.tmux.conf \; display-message "Config reloaded!"

# --- 快捷键优化：前缀键 Ctrl+b 改 Ctrl+a ---
unbind C-b
set -g prefix C-a
bind C-a send-prefix
bind C-l send-keys C-l \; clear-history \; display-message "Screen and scrollback buffer cleared!"
EOF
    chown "$TARGET_USER" "$conf" 2>/dev/null || true
    tmux -V
    say "tmux 配置已写入 $conf（前缀键 Ctrl+a）"
}

# ---------- Neovim ----------
nvim_version_ok() {
    command -v nvim >/dev/null || return 1
    local v major minor
    v="$(nvim --version 2>/dev/null | head -1 | sed -n 's/^NVIM v\([0-9]*\)\.\([0-9]*\).*/\1 \2/p')"
    major="${v%% *}"; minor="${v##* }"
    [ -n "$major" ] || return 1
    [ "$major" -gt 0 ] || [ "$minor" -ge 10 ]
}

install_nvim_tarball() {
    # 官方 tar.gz，下载后用官方 sha256sum.txt 校验
    local arch file url tmpdir
    case "$(uname -m)" in
        x86_64|amd64) arch="x86_64" ;;
        aarch64|arm64) arch="arm64" ;;
        *) err "不支持的架构 $(uname -m)"; return 1 ;;
    esac
    file="nvim-linux-${arch}.tar.gz"
    url="https://github.com/neovim/neovim/releases/latest/download/${file}"
    tmpdir="$(mktemp -d)" || return 1
    say "下载官方 Neovim tar.gz（$arch）..."
    curl -fsSL -o "$tmpdir/$file" "$url" || { err "下载失败"; rm -rf "$tmpdir"; return 1; }
    if curl -fsSL -o "$tmpdir/sha256sum.txt" \
        "https://github.com/neovim/neovim/releases/latest/download/sha256sum.txt" 2>/dev/null; then
        (cd "$tmpdir" && grep " ${file}\$" sha256sum.txt | sha256sum -c -) \
            || { err "SHA256 校验失败，已中止"; rm -rf "$tmpdir"; return 1; }
    else
        warn "拿不到官方 sha256sum.txt，跳过校验"
    fi
    $SUDO rm -rf "/opt/nvim-linux-${arch}"
    $SUDO tar xzf "$tmpdir/$file" -C /opt || { rm -rf "$tmpdir"; return 1; }
    $SUDO ln -sf "/opt/nvim-linux-${arch}/bin/nvim" /usr/local/bin/nvim
    rm -rf "$tmpdir"
}

setup_nvim() {
    say "=== Neovim 安装与配置 ==="
    case "$PKG" in
        apt) pkg_install neovim git curl nodejs npm jq || return 1 ;;
        apk) pkg_install neovim git curl nodejs npm jq || return 1 ;;
        dnf) pkg_install neovim git curl nodejs npm jq || return 1 ;;
        *) err "不支持的系统（$OS_ID）"; return 1 ;;
    esac
    if ! nvim_version_ok; then
        warn "仓库 Neovim 版本低于 0.10，改用官方 tar.gz"
        install_nvim_tarball || return 1
    fi
    nvim --version | head -1

    # prettier（格式化依赖）；失败不阻断，提示手动装
    if ! command -v prettier >/dev/null; then
        $SUDO npm install -g prettier || warn "prettier 安装失败，可稍后手动 npm install -g prettier（国内慢可换 npmmirror 源）"
    fi
    # stylua（配置里 lua 格式化要用，原文漏装，这里补上）
    # 官方 zip 是 glibc 版：Debian/Ubuntu 直接用；Alpine（musl）先装 apk
    # 仓库版（原生最稳），仓库没有/装不上再走 glibc 版+gcompat 兼容层兜底。
    # 判断装没装好以能实际运行为准，不能只看文件存在。
    if ! stylua --version >/dev/null 2>&1; then
        local stylua_ok=0
        if [ "$PKG" = "apk" ]; then
            # 旧版脚本装的 glibc 死包在 /usr/local/bin 会遮挡 apk 版，先清掉
            if [ -e /usr/local/bin/stylua ] && ! /usr/local/bin/stylua --version >/dev/null 2>&1; then
                $SUDO rm -f /usr/local/bin/stylua && say "已删除跑不了的旧 stylua（/usr/local/bin，glibc 版）"
            fi
            if pkg_install stylua && stylua --version >/dev/null 2>&1; then
                say "stylua 已安装（apk 仓库版）"
                stylua_ok=1
            else
                warn "apk 仓库版 stylua 不可用，改走官方 glibc 版兜底"
            fi
        fi
        if [ "$stylua_ok" -eq 0 ]; then
            # Alpine 上跑 glibc 二进制需要 gcompat 兼容层
            if [ "$PKG" = "apk" ]; then pkg_install gcompat || true; fi
            local sarch
            case "$(uname -m)" in
                x86_64|amd64) sarch="x86_64" ;;
                aarch64|arm64) sarch="aarch64" ;;
                *) sarch="" ;;
            esac
            if [ -n "$sarch" ]; then
                local stmp; stmp="$(mktemp -d)"
                if curl -fsSL -o "$stmp/stylua.zip" \
                    "https://github.com/JohnnyMorganz/StyLua/releases/latest/download/stylua-linux-${sarch}.zip" \
                    && (command -v unzip >/dev/null || pkg_install unzip) \
                    && unzip -oq "$stmp/stylua.zip" -d "$stmp" \
                    && { $SUDO install -m 755 "$stmp/stylua" /usr/local/bin/stylua 2>/dev/null \
                         || { mkdir -p "$TARGET_HOME/.local/bin" && install -m 755 "$stmp/stylua" "$TARGET_HOME/.local/bin/stylua"; }; } \
                    && { stylua --version >/dev/null 2>&1 || "$TARGET_HOME/.local/bin/stylua" --version >/dev/null 2>&1; }; then
                    say "stylua 已安装（官方 glibc 版）"
                    stylua_ok=1
                fi
                rm -rf "$stmp"
            fi
        fi
        [ "$stylua_ok" -eq 1 ] || warn "stylua 安装失败或装上跑不了，lua 文件格式化将不可用，其余不受影响"
    fi

    # 配置：备份旧配置（不像原文直接 rm -rf）
    local cfg_dir="$TARGET_HOME/.config/nvim"
    if [ -e "$cfg_dir" ]; then
        local bak="${cfg_dir}.bak.$(date +%Y%m%d%H%M%S)"
        mv "$cfg_dir" "$bak" && say "旧 nvim 配置已备份到 $bak"
    fi
    mkdir -p "$cfg_dir"
    # init.lua 出自 https://purodn.eu.org/posts/linux/nvim-format-toolkit-cross-platform-2026/
    cat > "$cfg_dir/init.lua" <<'LUAEOF'
-- Basic settings
vim.g.mapleader = ";"
local opt = vim.opt
opt.number = true
opt.relativenumber = true
opt.cursorline = true
opt.termguicolors = true
opt.encoding = "utf-8"
opt.mouse = "a"
opt.timeoutlen = 800
opt.splitright = true
opt.splitbelow = true

-- Install lazy.nvim
local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not (vim.uv or vim.loop).fs_stat(lazypath) then
  vim.fn.system({
    "git",
    "clone",
    "--filter=blob:none",
    "https://github.com/folke/lazy.nvim.git",
    "--branch=stable",
    lazypath,
  })
end
vim.opt.rtp:prepend(lazypath)

-- Plugins
require("lazy").setup({
  spec = {
    -- 1. Theme
    {
      "navarasu/onedark.nvim",
      lazy = false,
      priority = 1000,
      config = function()
        require("onedark").setup({ style = "dark" })
        require("onedark").load()
        local hl = vim.api.nvim_set_hl
        hl(0, "Normal", { bg = "#1e2127", fg = "#abb2bf" })
        hl(0, "NonText", { bg = "#1e2127", fg = "#3b4048" })
        hl(0, "CursorLine", { bg = "#2c313a" })
        hl(0, "Visual", { bg = "#3e4452" })
        hl(0, "Search", { bg = "#61afef", fg = "#1e2127" })
        hl(0, "IncSearch", { bg = "#98c379", fg = "#1e2127" })
      end,
    },
    -- 2. File tree
    {
      "nvim-tree/nvim-tree.lua",
      dependencies = { "nvim-tree/nvim-web-devicons" },
      config = function()
        require("nvim-tree").setup({
          view = { width = 30, side = "left" },
          renderer = { indent_markers = { enable = true } },
        })
      end,
    },
    -- 3. Remote clipboard (OSC 52)
    {
      "ojroques/nvim-osc52",
      config = function()
        require("osc52").setup()
        vim.api.nvim_create_autocmd("TextYankPost", {
          callback = function()
            if vim.v.event.operator == "y" and vim.v.event.regname == "" then
              require("osc52").copy_register("")
            end
          end,
        })
      end,
    },
    -- 4. Formatting
    {
      "stevearc/conform.nvim",
      lazy = false,
      config = function()
        require("conform").setup({
          formatters_by_ft = {
            lua = { "stylua" },
            json = { "jq" },
            yaml = { "prettier" },
            html = { "prettier" },
            css = { "prettier" },
            javascript = { "prettier" },
            typescript = { "prettier" },
            markdown = { "prettier" },
          },
          formatters = {
            jq = {
              command = "jq",
              args = { "--indent", "2", "." },
              stdin = true,
            },
          },
          format_on_save = {
            timeout_ms = 3000,
            lsp_format = "fallback",
          },
          notify_on_error = true,
        })
      end,
    },
  },
})

-- Keymaps
local map = vim.keymap.set
map("n", "<leader>w", ":w<CR>", { silent = true })
map("n", "<leader>q", ":q<CR>", { silent = true })
map("n", "<CR>", ":noh<CR><CR>", { silent = true })

-- Toggle or focus file tree: ;t
map("n", "<leader>t", function()
  local view = require("nvim-tree.view")
  if view.is_visible() then
    if vim.api.nvim_get_current_win() == view.get_winnr() then
      vim.cmd("wincmd p")
    else
      vim.cmd("NvimTreeFocus")
    end
  else
    vim.cmd("NvimTreeToggle")
  end
end, { silent = true })

-- Format manually: ;f / F3
local function format_buffer()
  require("conform").format({
    async = false,
    timeout_ms = 3000,
    lsp_format = "fallback",
  }, function(err)
    if err then
      vim.notify("Format failed: " .. err, vim.log.levels.ERROR)
    else
      vim.notify("Format done", vim.log.levels.INFO)
    end
  end)
end
map({ "n", "v" }, "<leader>f", format_buffer, { silent = true })
map({ "n", "v" }, "<F3>", format_buffer, { silent = true })

-- Window navigation
map("n", "<C-h>", "<C-w>h")
map("n", "<C-l>", "<C-w>l")
map("n", "<C-j>", "<C-w>j")
map("n", "<C-k>", "<C-w>k")
LUAEOF
    chown -R "$TARGET_USER" "$TARGET_HOME/.config" 2>/dev/null || true

    # 首次同步插件（以目标用户身份，避免文件属主错乱）
    say "同步 Neovim 插件（首次需要联网拉 GitHub）..."
    if [ "$(id -u)" -eq 0 ] && [ "$TARGET_USER" != "root" ]; then
        su - "$TARGET_USER" -c 'nvim --headless "+Lazy! sync" +qa' \
            || warn "插件同步未完成，首次打开 nvim 时会自动继续，或手动 :Lazy sync"
    else
        nvim --headless "+Lazy! sync" +qa \
            || warn "插件同步未完成，首次打开 nvim 时会自动继续，或手动 :Lazy sync"
    fi
    say "Neovim 配置完成：;t 文件树，;f/F3 格式化，;w 保存，;q 退出"
}

# ---------- 中文语言环境 ----------
# 终端带 zh_CN.UTF-8 登录时，若系统没生成该 locale，中文文件名会显示成八进制乱码。
setup_locale() {
    say "配置中文语言环境（zh_CN.UTF-8）..."
    case "$PKG" in
        apt)
            pkg_install locales || { warn "locales 安装失败，跳过语言环境配置"; return 1; }
            # 启用 zh_CN.UTF-8 与 en_US.UTF-8（已启用的 sed 无副作用）
            $SUDO sed -i 's/^# *\(zh_CN.UTF-8 UTF-8\)/\1/; s/^# *\(en_US.UTF-8 UTF-8\)/\1/' /etc/locale.gen
            $SUDO locale-gen zh_CN.UTF-8 en_US.UTF-8 >/dev/null 2>&1 || $SUDO locale-gen >/dev/null 2>&1
            if command -v update-locale >/dev/null 2>&1; then
                $SUDO update-locale LANG=zh_CN.UTF-8
            else
                printf 'LANG=zh_CN.UTF-8\n' | $SUDO tee /etc/default/locale >/dev/null
            fi
            ;;
        dnf)
            pkg_install glibc-langpack-zh || { warn "中文语言包安装失败，跳过"; return 1; }
            if command -v localectl >/dev/null 2>&1; then
                $SUDO localectl set-locale LANG=zh_CN.UTF-8 2>/dev/null \
                    || printf 'LANG=zh_CN.UTF-8\n' | $SUDO tee /etc/locale.conf >/dev/null
            else
                printf 'LANG=zh_CN.UTF-8\n' | $SUDO tee /etc/locale.conf >/dev/null
            fi
            ;;
        apk)
            # Alpine 是 musl，默认 UTF-8 且无 locale-gen，中文文件名可直接显示
            say "Alpine（musl）默认 UTF-8，无需生成 locale"
            return 0
            ;;
        *)
            warn "不支持的系统（$OS_ID），请手动配置 zh_CN.UTF-8"
            return 1
            ;;
    esac
    # 当前会话立即生效（新登录由系统默认语言环境接管）
    export LANG=zh_CN.UTF-8
    say "中文语言环境完成：系统默认 LANG=zh_CN.UTF-8"
    mark_reboot "中文语言环境（重新登录即可，不必重启整机）"
}

# ---------- swap 虚拟内存：自检推荐 + 增删改查 ----------
SWAP_FILE="/swapfile"
SWAP_SYSCTL="/etc/sysctl.d/99-server-setup-swap.conf"

swap_mem_mb() { awk '/^MemTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null; }
swap_total_mb() { awk '/^SwapTotal:/{printf "%d", $2/1024}' /proc/meminfo 2>/dev/null; }
swap_disk_avail_mb() { df -Pm / 2>/dev/null | awk 'NR==2{print $4}'; }
swap_recommend_mb() {
    # 口径：小内存多给（防 OOM），大内存封顶 4G（不做休眠用途）
    # ≤1G 内存→2G；2G→2G；4G→4G；≥8G→4G
    local mem="$1"
    if [ "$mem" -le 1024 ]; then echo 2048
    elif [ "$mem" -le 2048 ]; then echo 2048
    elif [ "$mem" -le 4096 ]; then echo 4096
    else echo 4096; fi
}
swap_managed_mb() {
    [ -f "$SWAP_FILE" ] || { echo 0; return; }
    local bytes
    bytes="$($SUDO stat -c %s "$SWAP_FILE" 2>/dev/null || stat -c %s "$SWAP_FILE" 2>/dev/null || echo 0)"
    echo $((bytes / 1048576))
}
swap_status() {
    local mem total avail rec managed
    mem="$(swap_mem_mb)"; total="$(swap_total_mb)"; avail="$(swap_disk_avail_mb)"
    rec="$(swap_recommend_mb "$mem")"; managed="$(swap_managed_mb)"
    say "物理内存：${mem}MB；磁盘可用：${avail}MB"
    if [ "$total" -gt 0 ]; then
        say "现有 swap：共 ${total}MB"
        cat /proc/swaps 2>/dev/null | tail -n +2 | while read -r f _t s _u _p; do
            say "  - $f（$((s / 1024))MB）"
        done
    else
        say "现有 swap：无"
    fi
    [ "$managed" -gt 0 ] && say "本脚本管理的 $SWAP_FILE：${managed}MB"
    say "推荐大小：${rec}MB（口径：≤1G 内存给 2G，2G 给 2G，4G 给 4G，≥8G 封顶 4G；不含休眠用途）"
    if [ "$avail" -lt $((rec + 1024)) ]; then
        warn "磁盘可用空间不足以放推荐大小并留 1G 余量，请选更小的档或先清理磁盘"
    fi
}

swap_apply_swappiness() {
    # swappiness=10：优先用物理内存，swap 只作防 OOM 兜底
    if [ -d /etc/sysctl.d ]; then
        echo "vm.swappiness=10" | $SUDO tee "$SWAP_SYSCTL" >/dev/null
    else
        $SUDO grep -q "server-setup swap" /etc/sysctl.conf 2>/dev/null \
            || echo "vm.swappiness=10 # server-setup swap" | $SUDO tee -a /etc/sysctl.conf >/dev/null
    fi
    $SUDO sysctl -w vm.swappiness=10 >/dev/null 2>&1 || true
}

swap_create() { # $1=size_mb
    local size_mb="$1" avail fstype
    avail="$(swap_disk_avail_mb)"
    if [ "$avail" -lt $((size_mb + 1024)) ]; then
        err "磁盘可用 ${avail}MB，不够放 ${size_mb}MB swap 并留 1G 余量，已拦截，未做修改"
        return 1
    fi
    # 已有本脚本 swapfile 且在用：先停用再重建（改大小）
    if grep -q "^$SWAP_FILE " /proc/swaps 2>/dev/null; then
        say "停用现有 $SWAP_FILE 以重建…"
        $SUDO swapoff "$SWAP_FILE" || { err "swapoff 失败（内存太紧换不回来），未做修改"; return 1; }
    fi
    $SUDO rm -f "$SWAP_FILE"
    fstype="$(df -PT / 2>/dev/null | awk 'NR==2{print $2}')"
    if [ "$fstype" = "btrfs" ]; then
        # btrfs 上 swapfile 需关 COW
        $SUDO touch "$SWAP_FILE" && $SUDO chattr +C "$SWAP_FILE" 2>/dev/null || true
        $SUDO dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$size_mb" status=none || { err "创建 swap 文件失败"; return 1; }
    elif command -v fallocate >/dev/null 2>&1; then
        $SUDO fallocate -l "${size_mb}M" "$SWAP_FILE" 2>/dev/null \
            || $SUDO dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$size_mb" status=none \
            || { err "创建 swap 文件失败"; return 1; }
    else
        $SUDO dd if=/dev/zero of="$SWAP_FILE" bs=1M count="$size_mb" status=none || { err "创建 swap 文件失败"; return 1; }
    fi
    $SUDO chmod 600 "$SWAP_FILE"
    $SUDO mkswap "$SWAP_FILE" >/dev/null || { err "mkswap 失败"; $SUDO rm -f "$SWAP_FILE"; return 1; }
    $SUDO swapon "$SWAP_FILE" || { err "swapon 失败（文件系统可能不支持 swapfile）"; return 1; }
    # fstab 持久化（去重后写入）
    backup_file /etc/fstab
    $SUDO sed -i "\|^$SWAP_FILE |d" /etc/fstab
    echo "$SWAP_FILE none swap sw 0 0" | $SUDO tee -a /etc/fstab >/dev/null
    swap_apply_swappiness
    if grep -q "^$SWAP_FILE " /proc/swaps; then
        say "swap 已启用：$SWAP_FILE ${size_mb}MB，重启自动挂载，swappiness=10"
        swap_status
    else
        err "swapon 后未在 /proc/swaps 看到 $SWAP_FILE，请检查"
        return 1
    fi
}

swap_add() {
    local mem rec managed total choice size_mb
    mem="$(swap_mem_mb)"; rec="$(swap_recommend_mb "$mem")"
    managed="$(swap_managed_mb)"; total="$(swap_total_mb)"
    swap_status
    if [ "$managed" -gt 0 ]; then
        say "已有本脚本管理的 swap（${managed}MB），继续将按新大小重建（改大小）。"
    elif [ "$total" -gt 0 ]; then
        warn "已有非本脚本的 swap（分区或其它文件），再加文件 swap 会叠加；不需要就选 0 跳过。"
    fi
    cat <<EOF
选择 swap 大小：
  1) 推荐 ${rec}MB
  2) 1G
  3) 2G
  4) 4G
  5) 8G
  6) 自定义（输入 MB 数）
  0) 跳过/取消
EOF
    read -r -p "输入选项: " choice || return 0
    case "$choice" in
        1) size_mb="$rec" ;;
        2) size_mb=1024 ;;
        3) size_mb=2048 ;;
        4) size_mb=4096 ;;
        5) size_mb=8192 ;;
        6)
            read -r -p "输入大小（MB，如 1536）: " size_mb || return 0
            case "$size_mb" in ''|*[!0-9]*) err "大小必须是数字（MB）"; return 1 ;; esac
            ;;
        0) say "已跳过，未做修改。"; return 0 ;;
        *) warn "无效选项"; return 1 ;;
    esac
    if [ "$size_mb" -lt 128 ]; then err "swap 太小没意义（至少 128MB）"; return 1; fi
    swap_create "$size_mb"
}

swap_delete() {
    local managed
    managed="$(swap_managed_mb)"
    if [ "$managed" -eq 0 ]; then
        say "没有本脚本管理的 $SWAP_FILE，无可删除（系统自带 swap 分区不在本脚本管理范围）。"
        return 0
    fi
    read -r -p "删除 $SWAP_FILE（${managed}MB）并移除 fstab 记录？[y/N] " ans || return 0
    case "$ans" in y|Y) ;; *) say "已取消。"; return 0 ;; esac
    if grep -q "^$SWAP_FILE " /proc/swaps 2>/dev/null; then
        $SUDO swapoff "$SWAP_FILE" || { err "swapoff 失败（内存太紧），未删除"; return 1; }
    fi
    backup_file /etc/fstab
    $SUDO sed -i "\|^$SWAP_FILE |d" /etc/fstab
    $SUDO rm -f "$SWAP_FILE"
    $SUDO rm -f "$SWAP_SYSCTL"
    say "已删除 $SWAP_FILE 及 fstab 记录（swappiness 运行时值保持到重启）。"
    swap_status
}

setup_swap() {
    ensure_privilege || return 1
    while true; do
        cat <<'MENU'

swap 虚拟内存：
  1) 添加 / 改大小（自检内存磁盘，给推荐档）
  2) 查看现状
  3) 删除本脚本的 swap
  0) 返回主菜单
MENU
        read -r -p "输入选项: " sub || return 0
        case "$sub" in
            1) swap_add ;;
            2) swap_status ;;
            3) swap_delete ;;
            0) return 0 ;;
            *) warn "无效选项" ;;
        esac
    done
}

REBOOT_NEEDED=""
mark_reboot() { REBOOT_NEEDED="$REBOOT_NEEDED
  - $1"; }
print_reboot_notice() {
    if [ -n "$REBOOT_NEEDED" ]; then
        warn "以下改动需要重启机器（或重新登录）才能完全生效，脚本不会自动重启：$REBOOT_NEEDED"
    fi
}

# ---------- 系统优化（节省资源，对标 FreeBSD 版菜单 6） ----------
tune_is_systemd() { [ -d /run/systemd/system ]; }
tune_getty() {
    if ! tune_is_systemd; then say "非 systemd 系统（Alpine），无 getty@ 服务，跳过。"; return 0; fi
    ensure_privilege || return 1
    local n masked=0
    for n in 2 3 4 5 6; do
        if systemctl is-enabled "getty@tty$n.service" >/dev/null 2>&1 || systemctl is-active "getty@tty$n.service" >/dev/null 2>&1; then
            $SUDO systemctl mask "getty@tty$n.service" >/dev/null 2>&1
            $SUDO systemctl stop "getty@tty$n.service" >/dev/null 2>&1 || true
            masked=$((masked+1))
        fi
    done
    local left
    left="$(systemctl list-units 'getty@tty*.service' --state=running --no-legend 2>/dev/null | grep -vc 'tty1' || true)"
    if [ "$left" = "0" ]; then
        say "已关闭多余 TTY（tty2-6），保留 tty1 控制台救援（SSH 不受影响）。"
    else
        warn "还有 $left 个多余 getty 在跑。"
        mark_reboot "关多余 TTY（现存 getty 未退）"
        return 1
    fi
}
tune_journald() {
    if ! tune_is_systemd; then say "非 systemd 系统，无 journald，跳过。"; return 0; fi
    ensure_privilege || return 1
    $SUDO mkdir -p /etc/systemd/journald.conf.d
    printf '[Journal]\nSystemMaxUse=100M\n' | $SUDO tee /etc/systemd/journald.conf.d/99-server-setup.conf >/dev/null
    $SUDO systemctl restart systemd-journald >/dev/null 2>&1 || true
    $SUDO journalctl --vacuum-size=100M >/dev/null 2>&1 || true
    if grep -q 'SystemMaxUse=100M' /etc/systemd/journald.conf.d/99-server-setup.conf; then
        say "已限制 journald 日志上限 100M 并清理超额旧日志。"
    else
        err "journald 配置写入后回读失败。"; return 1
    fi
}
tune_disable_services() {
    ensure_privilege || return 1
    local svc done_any=0
    if tune_is_systemd; then
        for svc in snapd.service snapd.socket ModemManager.service bluetooth.service cups.service apport.service whoopsie.service kdump-tools.service; do
            if systemctl list-unit-files "$svc" --no-legend 2>/dev/null | grep -q "$svc"; then
                if systemctl is-enabled "$svc" >/dev/null 2>&1 || systemctl is-active "$svc" >/dev/null 2>&1; then
                    $SUDO systemctl disable --now "$svc" >/dev/null 2>&1
                    if systemctl is-active "$svc" >/dev/null 2>&1; then
                        warn "$svc 停用后仍在运行。"
                    else
                        say "已停用无用服务 $svc。"
                        done_any=1
                    fi
                fi
            fi
        done
    else
        for svc in bluetooth cups; do
            if $SUDO rc-service "$svc" status >/dev/null 2>&1; then
                $SUDO rc-service "$svc" stop >/dev/null 2>&1 || true
                $SUDO rc-update del "$svc" default >/dev/null 2>&1 || true
                say "已停用无用服务 $svc。"
                done_any=1
            fi
        done
    fi
    [ "$done_any" = "0" ] && say "没有发现可关的无用服务（snapd/ModemManager/蓝牙/打印/崩溃上报等均未装或未启用）。"
    return 0
}
tune_apt_cache() {
    ensure_privilege || return 1
    if command -v apt-get >/dev/null 2>&1; then
        printf 'APT::Periodic::AutocleanInterval "7";\n' | $SUDO tee /etc/apt/apt.conf.d/99-server-setup-autoclean >/dev/null
        $SUDO apt-get autoclean >/dev/null 2>&1 || true
        if grep -q AutocleanInterval /etc/apt/apt.conf.d/99-server-setup-autoclean; then
            say "已开 apt 缓存每周自动清理，并清了一次旧缓存。"
        else
            err "apt 自动清理配置回读失败。"; return 1
        fi
    elif command -v apk >/dev/null 2>&1; then
        $SUDO rm -rf /var/cache/apk/* 2>/dev/null || true
        say "已清理 apk 缓存（Alpine 无自动清理配置，定期手动 apk cache clean）。"
    else
        say "未识别包管理器，跳过缓存清理。"
    fi
}
tune_ntp() {
    ensure_privilege || return 1
    if tune_is_systemd; then
        if systemctl list-unit-files systemd-timesyncd.service --no-legend 2>/dev/null | grep -q timesyncd; then
            $SUDO systemctl enable --now systemd-timesyncd >/dev/null 2>&1
            if systemctl is-active systemd-timesyncd >/dev/null 2>&1; then
                say "NTP 时间同步已开（systemd-timesyncd）。"
            else
                warn "systemd-timesyncd 启动失败，检查日志。"
                mark_reboot "NTP 时间同步（本次未启动成功）"
                return 1
            fi
        elif command -v chronyd >/dev/null 2>&1; then
            $SUDO systemctl enable --now chrony >/dev/null 2>&1 || $SUDO systemctl enable --now chronyd >/dev/null 2>&1
            say "NTP 时间同步已开（chrony）。"
        else
            warn "没有找到 NTP 服务（timesyncd/chrony 都没有），请安装 chrony。"
            return 1
        fi
    else
        if $SUDO rc-service ntpd status >/dev/null 2>&1; then
            say "NTP 时间同步已开（ntpd）。"
        elif [ -x /etc/init.d/ntpd ]; then
            $SUDO rc-update add ntpd default >/dev/null 2>&1 || true
            $SUDO rc-service ntpd start >/dev/null 2>&1 || true
            say "已开 NTP 时间同步（ntpd）。"
        else
            warn "没有 ntpd 服务，请 apk add chrony 后再开。"
            return 1
        fi
    fi
}
tune_status() {
    say "系统优化现状："
    free -m 2>/dev/null | sed -n '2p' | awk '{printf "  内存：已用 %sMB / 共 %sMB\n", $3, $2}'
    if tune_is_systemd; then
        echo "  多余 getty 运行数：$(systemctl list-units 'getty@tty*.service' --state=running --no-legend 2>/dev/null | grep -vc 'tty1' || echo 0)（0 为已优化）"
        echo "  journald 上限：$(grep -h SystemMaxUse /etc/systemd/journald.conf.d/99-server-setup.conf 2>/dev/null || echo 未限制)；当前占用 $(journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMG]' | head -1)"
        echo "  NTP：$(systemctl is-active systemd-timesyncd 2>/dev/null || systemctl is-active chrony 2>/dev/null || echo 未开)"
    fi
    echo "  时区：$(timedatectl 2>/dev/null | awk -F': ' '/Time zone/{print $2}' || readlink /etc/localtime)"
    echo "  swappiness：$(cat /proc/sys/vm/swappiness 2>/dev/null)"
}
setup_tune() {
    while true; do
        cat <<'MENU'

系统优化（节省资源）：
  1) 一键全部推荐（下面 2-6）
  2) 关闭多余 TTY（保留 tty1 救援）
  3) 限制 journald 日志大小（上限 100M）
  4) 关无用服务（snapd/ModemManager/蓝牙/打印/崩溃上报，有才关）
  5) 包缓存自动清理
  6) 开 NTP 时间同步
  7) 查看现状
  0) 返回
MENU
        read -r -p "输入选项 [1]: " sub || return 0
        sub="${sub:-1}"
        case "$sub" in
            1) tune_getty; tune_journald; tune_disable_services; tune_apt_cache; tune_ntp; tune_status ;;
            2) tune_getty ;;
            3) tune_journald ;;
            4) tune_disable_services ;;
            5) tune_apt_cache ;;
            6) tune_ntp ;;
            7) tune_status ;;
            0) print_reboot_notice; REBOOT_NEEDED=""; return 0 ;;
            *) warn "无效选项" ;;
        esac
    done
}

# ---------- 菜单 ----------
detect_os
say "新机器初始化（系统: $OS_ID，目标用户: $TARGET_USER）"
while true; do
    cat <<'MENU'

请选择：
  1) 一键全部（系统基础 + SSH + tmux + Neovim + 中文语言环境）
  2) SSH：GitHub 公钥导入 + 改端口 + 安全加固
  3) tmux 安装与配置
  4) Neovim 安装与配置
  5) 中文语言环境（zh_CN.UTF-8，防中文文件名乱码）
  6) 系统基础：上海时区 + 释放 53 端口（关 resolved stub 监听）
  7) swap 虚拟内存：自检推荐 + 添加/改大小/删除
  8) 系统优化：关多余 TTY/限日志/关无用服务/清缓存/NTP
  0) 退出
MENU
    read -r -p "输入选项: " choice || break
    case "$choice" in
        1) setup_system; setup_ssh; setup_tmux; setup_nvim; setup_locale ;;
        2) setup_ssh ;;
        3) setup_tmux ;;
        4) setup_nvim ;;
        5) setup_locale ;;
        6) setup_system ;;
        7) setup_swap ;;
        8) setup_tune ;;
        0) break ;;
        *) warn "无效选项" ;;
    esac
done
print_reboot_notice
say "完成。"
