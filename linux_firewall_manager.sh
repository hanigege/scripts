#!/bin/bash
# Linux 防火墙 + fail2ban 交互式管理脚本（Debian/Ubuntu/Alpine）
#
# 设计要点（与 FreeBSD 版 pf_manager.sh 同一套体验）：
# - 后端 nftables：规则放独立 table inet fw_manager，不冲 Docker/系统原有
#   规则（Docker 走 forward 链，本脚本只管 input 入站）。Alpine 同样可用。
# - 普通用户可直接运行，特权步骤内部 sudo；root 运行同样可用。
# - SSH 监听端口每次生成规则时强制放行且不可关闭，换端口不锁死自己。
# - 危险变更（首次接管、关端口、重置）带 120 秒自动回滚确认。
# - 黑名单 set 带超时自动过期；白名单 SSH 优先放行 + fail2ban ignoreip
#   同步，手动封禁/fail2ban 都不误封自己。
# - 开放端口与 SSH 只限速不自动封 IP：超额新连接丢弃、重试即通，
#   绝不把来源写进黑名单（代理/网关同出口连接突发曾被同类机制
#   误封整 IP，2026-12-21 FreeBSD 版实锤后两版同步移除）。
# - fail2ban 菜单内一键安装/启用/停用/卸载，封禁走 nftables，
#   与手动黑名单分开，名单一起看、分别解封。
#
# 状态文件：/etc/fw_ports.list（协议 端口/段 [来源]）、/etc/fw_blacklist.txt、
# /etc/fw_whitelist.txt、/etc/fw_fail2ban.conf；规则 /etc/nftables-fw-manager.conf
# 并在 /etc/nftables.conf 末尾加 include，开机由 nftables 服务加载。
#
# 验证状态：隔离干跑通过；Linux 真机待补测（2026-12-19）。

set -u

STATE_FILE="/etc/fw_ports.list"
BLACKLIST_FILE="/etc/fw_blacklist.txt"
WHITELIST_FILE="/etc/fw_whitelist.txt"
F2B_SETTINGS="/etc/fw_fail2ban.conf"
F2B_SERVICES="/etc/fw_fail2ban_services.conf"
F2B_SSHD_OFF="/etc/fw_fail2ban_sshd_off"
NFT_CONF="/etc/nftables-fw-manager.conf"
NFT_MAIN="/etc/nftables.conf"
MARK="# >>> fw_manager include >>>"
ROLLBACK_SECONDS=120
F2B_JAIL="/etc/fail2ban/jail.local"
RED="$(printf '\033[31m')"; GREEN="$(printf '\033[32m')"; RESET="$(printf '\033[0m')"

# ---------- 身份与提权 ----------
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
    command -v sudo >/dev/null 2>&1 || { echo "错误：普通用户运行需要 sudo，请先安装并把自己加入 sudo 组，或用 root 运行。"; exit 1; }
    SUDO="sudo"
    echo "普通用户运行：特权步骤将通过 sudo 提权（可能需要输入你的密码）"
    sudo -v || { echo "错误：sudo 验证失败，未做任何修改。"; exit 1; }
fi

# 发行版探测
DISTRO="unknown"
[ -f /etc/os-release ] && DISTRO="$(. /etc/os-release; echo "${ID:-unknown}")"
case "$DISTRO" in
    debian|ubuntu) PKG="apt" ;;
    alpine) PKG="apk" ;;
    *) echo "警告：未识别发行版 $DISTRO，按 Debian/Ubuntu 方式处理。"; PKG="apt" ;;
esac

pkg_install() {
    case "$PKG" in
        apt) $SUDO env DEBIAN_FRONTEND=noninteractive apt-get update -qq && $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y "$@" ;;
        apk) $SUDO apk add --no-cache "$@" ;;
    esac
}
pkg_remove() {
    case "$PKG" in
        apt) $SUDO env DEBIAN_FRONTEND=noninteractive apt-get remove -y "$@" ;;
        apk) $SUDO apk del "$@" ;;
    esac
}
svc_enable() { # $1 服务名
    if command -v systemctl >/dev/null 2>&1; then $SUDO systemctl enable "$1" >/dev/null 2>&1
    elif command -v rc-update >/dev/null 2>&1; then $SUDO rc-update add "$1" default >/dev/null 2>&1; fi
}
svc_disable() {
    if command -v systemctl >/dev/null 2>&1; then $SUDO systemctl disable "$1" >/dev/null 2>&1
    elif command -v rc-update >/dev/null 2>&1; then $SUDO rc-update del "$1" default >/dev/null 2>&1; fi
}
svc_start() {
    if command -v systemctl >/dev/null 2>&1; then $SUDO systemctl start "$1"
    else $SUDO rc-service "$1" start; fi
}
svc_stop() {
    if command -v systemctl >/dev/null 2>&1; then $SUDO systemctl stop "$1" 2>/dev/null
    else $SUDO rc-service "$1" stop 2>/dev/null; fi
}
svc_restart() {
    if command -v systemctl >/dev/null 2>&1; then $SUDO systemctl restart "$1"
    else $SUDO rc-service "$1" restart; fi
}

confirm() {
    printf "%s [y/N]: " "$1"; read -r ans || return 1
    case "$ans" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

is_port() { case "$1" in *[!0-9]*|'') return 1;; esac; [ "$1" -ge 1 ] && [ "$1" -le 65535 ]; }
is_port_spec() {
    case "$1" in
        *-*) a="${1%%-*}"; b="${1##*-}"; is_port "$a" && is_port "$b" && [ "$a" -lt "$b" ] ;;
        *) is_port "$1" ;;
    esac
}
is_ip_or_cidr() {
    case "$1" in
        */*) ip="${1%%/*}"; p="${1##*/}"; case "$p" in *[!0-9]*|'') return 1;; esac; [ "$p" -ge 1 ] && [ "$p" -le 128 ] || return 1 ;;
        *) ip="$1" ;;
    esac
    case "$ip" in
        *.*.*.*) echo "$ip" | awk -F. 'NF==4{for(i=1;i<=4;i++){if($i!~/^[0-9]+$/||$i>255)exit 1}exit 0} {exit 1}' ;;
        *:*) case "$ip" in *[!0-9a-fA-F:]*) return 1;; *) return 0;; esac ;;
        *) return 1 ;;
    esac
}

get_ssh_ports() {
    ports=""
    if command -v ss >/dev/null 2>&1; then
        ports="$($SUDO ss -tlnp 2>/dev/null | awk '/sshd/ {n=split($4,a,":"); print a[n]}' | sort -n -u)"
    fi
    if [ -z "$ports" ]; then
        for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
            [ -f "$f" ] || continue
            p="$(awk 'tolower($1)=="port" && $2~/^[0-9]+$/{print $2}' "$f")"
            [ -n "$p" ] && ports="$ports $p"
        done
        ports="$(printf '%s\n' $ports | sort -n -u)"
    fi
    [ -n "$ports" ] || { echo "警告：未探测到 SSH 端口，按 22 处理。" >&2; ports="22"; }
    printf '%s' "$ports"
}

ensure_nft() {
    command -v nft >/dev/null 2>&1 && return 0
    echo "安装 nftables..."
    pkg_install nftables || { echo "错误：nftables 安装失败。"; return 1; }
}

ensure_base_files() {
    for f in "$STATE_FILE" "$BLACKLIST_FILE" "$WHITELIST_FILE"; do
        $SUDO test -f "$f" || $SUDO sh -c ": > '$f'" || { echo "错误：无法创建 $f。"; return 1; }
    done
    $SUDO chmod 600 "$STATE_FILE" "$BLACKLIST_FILE" "$WHITELIST_FILE" 2>/dev/null || true
}

is_managed() { $SUDO test -f "$NFT_CONF" && $SUDO nft list table inet fw_manager >/dev/null 2>&1; }
ever_managed() { $SUDO test -f "$NFT_CONF"; }

# ---------- 规则生成 ----------
# 生成 nft 规则到 stdout。$1=状态文件
write_rules() {
    state_file="$1"
    ssh_ports="$(get_ssh_ports)"
    echo "# 由 linux_firewall_manager.sh 生成，请勿手改（改端口请用脚本菜单）"
    echo "table inet fw_manager {"
    echo "    set blacklist { type ipv4_addr; flags timeout; }"
    echo "    set blacklist6 { type ipv6_addr; flags timeout; }"
    echo "    set whitelist { type ipv4_addr; flags interval; }"
    echo "    set whitelist6 { type ipv6_addr; flags interval; }"
    echo "    chain input {"
    echo "        type filter hook input priority 0; policy drop;"
    echo "        iif lo accept"
    echo "        ct state established,related accept"
    echo "        ct state invalid drop"
    for sp in $ssh_ports; do
        echo "        ip saddr @whitelist tcp dport $sp accept comment \"whitelist ssh\""
        echo "        ip6 saddr @whitelist6 tcp dport $sp accept comment \"whitelist ssh6\""
    done
    echo "        ip saddr @blacklist drop"
    echo "        ip6 saddr @blacklist6 drop"
    echo "        ip protocol icmp accept"
    echo "        ip6 nexthdr icmpv6 accept"
    for sp in $ssh_ports; do
        echo "        tcp dport $sp ct state new limit rate over 30/minute burst 10 packets drop comment \"ssh rate limit\""
        echo "        tcp dport $sp accept comment \"ssh\""
    done
    while read -r r_proto r_spec r_src; do
        [ -n "${r_proto:-}" ] && [ -n "${r_spec:-}" ] || continue
        skip=false
        if [ "$r_proto" = "tcp" ]; then
            for sp in $ssh_ports; do [ "$r_spec" = "$sp" ] && skip=true; done
        fi
        [ "$skip" = true ] && continue
        dport="$(printf '%s' "$r_spec" | tr '-' '-')"
        src_rule=""
        if [ -n "${r_src:-}" ]; then
            case "$r_src" in *:*) src_rule="ip6 saddr $r_src " ;; *) src_rule="ip saddr $r_src " ;; esac
        fi
        if [ "$r_proto" = "tcp" ]; then
            echo "        ${src_rule}tcp dport $dport ct state new limit rate over 600/minute burst 100 packets drop"
            echo "        ${src_rule}tcp dport $dport accept"
        else
            echo "        ${src_rule}udp dport $dport accept"
        fi
    done < "$state_file"
    echo "    }"
    echo "}"
}

# 把白名单/黑名单文件内容灌进 set（apply 后调用）
load_sets() {
    while read -r ip; do
        [ -n "$ip" ] || continue
        case "$ip" in *:*) $SUDO nft add element inet fw_manager whitelist6 "{ $ip }" 2>/dev/null ;;
                      *) $SUDO nft add element inet fw_manager whitelist "{ $ip }" 2>/dev/null ;; esac
    done < <($SUDO cat "$WHITELIST_FILE" 2>/dev/null)
    while read -r ip; do
        [ -n "$ip" ] || continue
        case "$ip" in *:*) $SUDO nft add element inet fw_manager blacklist6 "{ $ip timeout 24h }" 2>/dev/null ;;
                      *) $SUDO nft add element inet fw_manager blacklist "{ $ip timeout 24h }" 2>/dev/null ;; esac
    done < <($SUDO cat "$BLACKLIST_FILE" 2>/dev/null)
}

sync_blacklist() {
    tmp="$(mktemp)" || return 1
    { $SUDO nft list set inet fw_manager blacklist 2>/dev/null | sed -n 's/.*elements = { \(.*\) }.*/\1/p' | tr ',' '\n' | sed 's/timeout.*//;s/[[:space:]]//g' | grep -v '^$'
      $SUDO nft list set inet fw_manager blacklist6 2>/dev/null | sed -n 's/.*elements = { \(.*\) }.*/\1/p' | tr ',' '\n' | sed 's/timeout.*//;s/[[:space:]]//g' | grep -v '^$'
    } > "$tmp"
    $SUDO install -m 600 "$tmp" "$BLACKLIST_FILE" && rm -f "$tmp"
}

backup_file() {
    f="$1"
    $SUDO test -f "$f" || { echo ""; return 0; }
    bak="${f}.bak-$(date +%Y%m%d%H%M%S)"
    $SUDO cp -a "$f" "$bak" && echo "$bak" || return 1
}

ensure_include() {
    if $SUDO test -f "$NFT_MAIN" && $SUDO grep -qF "$MARK" "$NFT_MAIN"; then return 0; fi
    bak="$(backup_file "$NFT_MAIN")"; [ -n "$bak" ] && echo "已备份 $NFT_MAIN 到 $bak"
    $SUDO sh -c "printf '%s\ninclude \"%s\"\n' '$MARK' '$NFT_CONF' >> '$NFT_MAIN'"
    svc_enable nftables
}

# apply_rules [状态文件] [yes=回滚确认]
apply_rules() {
    candidate="${1:-$STATE_FILE}"
    need_confirm="${2:-no}"
    ensure_nft || return 1
    ensure_base_files || return 1
    tmp_rules="$(mktemp)" || return 1
    # 状态文件可能只有 root 可读，拷一份出来生成
    tmp_state="$(mktemp)" || { rm -f "$tmp_rules"; return 1; }
    $SUDO cat "$candidate" > "$tmp_state" 2>/dev/null || : > "$tmp_state"
    write_rules "$tmp_state" > "$tmp_rules" || { rm -f "$tmp_rules" "$tmp_state"; echo "错误：生成规则失败。"; return 1; }
    rm -f "$tmp_state"
    if ! $SUDO nft -c -f "$tmp_rules"; then
        rm -f "$tmp_rules"; echo "规则语法检查失败，未改动任何配置。"; return 1
    fi
    first=no
    if ! ever_managed; then
        echo ""
        echo "这是首次使用：脚本将接管入站防火墙（独立 nftables table，不冲 Docker 规则）。"
        echo "默认策略变为入站全拦，只放行 SSH 和你开放的端口。Docker 转发端口不受影响，"
        echo "但宿主机上直接监听的服务需要用菜单 3 开放。"
        confirm "确认接管吗？" || { rm -f "$tmp_rules"; echo "已取消，未改动。"; return 1; }
        first=yes; need_confirm=yes
    fi
    bak="$(backup_file "$NFT_CONF")" || { rm -f "$tmp_rules"; echo "错误：备份失败，已中止。"; return 1; }
    [ -n "$bak" ] && echo "已备份 $NFT_CONF 到 $bak"
    $SUDO install -m 600 "$tmp_rules" "$NFT_CONF" && rm -f "$tmp_rules"
    ensure_include
    # 回滚守护：确认前先挂上，超时恢复旧规则文件并重载
    rollback_pid=""
    if [ "$need_confirm" = yes ]; then
        flag="/tmp/fw_manager.rollback.$$"
        rm -f "$flag"
        ( sleep "$ROLLBACK_SECONDS"
          if [ ! -f "$flag" ]; then
              if [ -n "$bak" ]; then $SUDO cp "$bak" "$NFT_CONF"; else $SUDO rm -f "$NFT_CONF"; $SUDO nft delete table inet fw_manager 2>/dev/null; fi
              [ -n "$bak" ] && $SUDO nft -f "$NFT_CONF" 2>/dev/null
          fi ) >/dev/null 2>&1 &
        rollback_pid=$!
    fi
    if ! $SUDO nft -f "$NFT_CONF"; then
        echo "错误：nft 加载新规则失败，正在恢复备份。"
        [ -n "$rollback_pid" ] && kill "$rollback_pid" 2>/dev/null
        if [ -n "$bak" ]; then $SUDO cp "$bak" "$NFT_CONF" && $SUDO nft -f "$NFT_CONF"; fi
        return 1
    fi
    load_sets
    if [ "$candidate" != "$STATE_FILE" ]; then
        $SUDO install -m 600 "$candidate" "$STATE_FILE" || echo "警告：状态文件写入失败，重启后可能恢复旧列表！"
        rm -f "$candidate"
    fi
    if [ "$need_confirm" = yes ]; then
        echo ""
        printf "%s新规则已生效。防锁死回滚已挂上：%s 秒内不确认，将自动恢复。%s\n" "$RED" "$ROLLBACK_SECONDS" "$RESET"
        echo "请另开一个 SSH 会话实测能登录，然后回来输入 yes 保留。"
        printf "确认保留请输入 yes（直接回车 = 不保留）: "
        read -r ans || ans=""
        if [ "$ans" = "yes" ]; then
            touch "$flag"; kill "$rollback_pid" 2>/dev/null; rm -f "$flag"
            printf "%s已确认保留。%s\n" "$GREEN" "$RESET"
        else
            echo "未确认，回滚将在 ${ROLLBACK_SECONDS} 秒到期时自动恢复变更前配置。"
            return 1
        fi
    else
        echo "规则已通过语法检查并生效。"
    fi
}

require_managed() {
    is_managed && return 0
    echo "防火墙尚未接管或未生效。先用菜单 3 开放一个端口（或菜单 9 重置）完成首次接管。"
    return 1
}

# ---------- 查看 ----------
view_status() {
    echo "发行版：$DISTRO  SSH 端口：$(get_ssh_ports | tr '\n' ' ')"
    if is_managed; then printf "防火墙：%s已接管生效%s\n" "$GREEN" "$RESET"; else echo "防火墙：未接管"; fi
    echo "开放列表："; $SUDO cat "$STATE_FILE" 2>/dev/null | sed 's/^/  /'
    echo "黑名单（手动/限速）："; $SUDO cat "$BLACKLIST_FILE" 2>/dev/null | sed 's/^/  /'
    echo "白名单："; $SUDO cat "$WHITELIST_FILE" 2>/dev/null | sed 's/^/  /'
    if f2b_running; then echo "fail2ban：运行中"; fail2ban-client status sshd 2>/dev/null | grep -iE 'banned|failed' | sed 's/^/  /'
    elif f2b_installed; then echo "fail2ban：已安装未运行"; else echo "fail2ban：未安装（菜单 13 一键装）"; fi
}
view_ports() {
    echo "SSH（自动保留）：$(get_ssh_ports | tr '\n' ' ')"
    echo "已开放："; $SUDO cat "$STATE_FILE" 2>/dev/null | sed 's/^/  /'
}
view_rules() { $SUDO nft list table inet fw_manager 2>/dev/null || echo "尚未接管，无规则。"; }
view_blacklist() {
    echo "手动黑名单："; $SUDO cat "$BLACKLIST_FILE" 2>/dev/null | sed 's/^/  /'
    if f2b_running; then echo "fail2ban 封禁："; fail2ban-client status sshd 2>/dev/null | grep -i 'Banned IP' | sed 's/^/  /'; fi
}
view_log() {
    echo "最近拦截/认证日志（Ctrl+C 退出查看不影响脚本时请回车返回）"
    if command -v journalctl >/dev/null 2>&1; then
        $SUDO journalctl -k -n 30 --no-pager 2>/dev/null | tail -30
        $SUDO journalctl -u ssh -u sshd -n 20 --no-pager 2>/dev/null | tail -20
    else
        $SUDO tail -n 30 /var/log/messages 2>/dev/null; $SUDO tail -n 20 /var/log/auth.log 2>/dev/null
    fi
}

# ---------- 端口 ----------
open_port() {
    echo "1. TCP"; echo "2. UDP"; printf "协议 [1]: "; read -r c || return 1
    case "${c:-1}" in 1) proto=tcp ;; 2) proto=udp ;; *) echo "无效选项。"; return 1 ;; esac
    printf "端口或端口段（如 443 或 20000-20100）: "; read -r spec || return 1
    is_port_spec "$spec" || { echo "错误：端口格式无效。"; return 1; }
    printf "限来源 IP/CIDR（回车 = 不限）: "; read -r src || return 1
    if [ -n "$src" ] && ! is_ip_or_cidr "$src"; then echo "错误：来源格式无效。"; return 1; fi
    ensure_base_files || return 1
    candidate="$(mktemp)" || return 1
    $SUDO cat "$STATE_FILE" > "$candidate" 2>/dev/null
    echo "$proto $spec $src" | sed 's/[[:space:]]*$//' >> "$candidate"
    sort -u "$candidate" > "$candidate.s" && mv "$candidate.s" "$candidate"
    apply_rules "$candidate" no && echo "已开放 $proto $spec ${src:+仅 $src}"
}
close_port() {
    view_ports
    echo "1. TCP"; echo "2. UDP"; printf "协议 [1]: "; read -r c || return 1
    case "${c:-1}" in 1) proto=tcp ;; 2) proto=udp ;; *) echo "无效选项。"; return 1 ;; esac
    printf "要关闭的端口或端口段: "; read -r spec || return 1
    for sp in $(get_ssh_ports); do
        if [ "$proto" = tcp ] && [ "$spec" = "$sp" ]; then echo "错误：$spec 是 SSH 端口，不能关闭。"; return 1; fi
    done
    ensure_base_files || return 1
    candidate="$(mktemp)" || return 1
    $SUDO cat "$STATE_FILE" 2>/dev/null | awk -v p="$proto" -v s="$spec" '!($1==p && $2==s)' > "$candidate"
    if cmp -s "$candidate" <($SUDO cat "$STATE_FILE" 2>/dev/null); then
        rm -f "$candidate"; echo "列表里没有 $proto $spec，未改动。"; return 1
    fi
    apply_rules "$candidate" yes && echo "已关闭 $proto $spec"
}
reset_ports() {
    echo "将清空开放列表，仅保留 SSH：$(get_ssh_ports | tr '\n' ' ')"
    confirm "确认重置吗？" || { echo "已取消。"; return 0; }
    ensure_base_files || return 1
    candidate="$(mktemp)" || return 1; : > "$candidate"
    apply_rules "$candidate" yes && echo "已重置，仅保留 SSH。"
}

# ---------- 黑名单 ----------
ban_ip() {
    require_managed || return 1
    printf "请输入要封禁的 IP 或 CIDR: "; read -r ip || return 1
    is_ip_or_cidr "$ip" || { echo "错误：格式无效。"; return 1; }
    if $SUDO grep -qxF "$ip" "$WHITELIST_FILE" 2>/dev/null; then
        echo "错误：$ip 在白名单里，先用菜单 13 移出再封。"; return 1
    fi
    case "$ip" in *:*) setname=blacklist6 ;; *) setname=blacklist ;; esac
    $SUDO nft add element inet fw_manager "$setname" "{ $ip timeout 24h }" || { echo "错误：封禁失败。"; return 1; }
    sync_blacklist; echo "已封禁 24 小时并保存：$ip"
}
unban_ip() {
    require_managed || return 1
    printf "请输入要解封的 IP 或 CIDR: "; read -r ip || return 1
    is_ip_or_cidr "$ip" || { echo "错误：格式无效。"; return 1; }
    case "$ip" in *:*) setname=blacklist6 ;; *) setname=blacklist ;; esac
    $SUDO nft delete element inet fw_manager "$setname" "{ $ip }" 2>/dev/null \
        && { sync_blacklist; echo "已解封：$ip"; } || echo "$ip 不在黑名单里，未改动。"
}
expire_blacklist() {
    require_managed || return 1
    sync_blacklist && echo "已同步当前黑名单（过期条目由 nft timeout 自动释放）。"
    view_blacklist
}

# ---------- fail2ban / 白名单（菜单 13） ----------
f2b_installed() { command -v fail2ban-client >/dev/null 2>&1; }
f2b_running() { f2b_installed && $SUDO fail2ban-client ping >/dev/null 2>&1; }
f2b_load_settings() {
    F2B_MAXRETRY=5; F2B_FINDTIME=600; F2B_BANTIME=3600
    $SUDO test -f "$F2B_SETTINGS" || return 0
    v="$($SUDO awk -F= '$1=="maxretry"{print $2}' "$F2B_SETTINGS")"; [ -n "$v" ] && F2B_MAXRETRY="$v"
    v="$($SUDO awk -F= '$1=="findtime"{print $2}' "$F2B_SETTINGS")"; [ -n "$v" ] && F2B_FINDTIME="$v"
    v="$($SUDO awk -F= '$1=="bantime"{print $2}' "$F2B_SETTINGS")"; [ -n "$v" ] && F2B_BANTIME="$v"
}
f2b_save_settings() {
    printf 'maxretry=%s\nfindtime=%s\nbantime=%s\n' "$F2B_MAXRETRY" "$F2B_FINDTIME" "$F2B_BANTIME" \
        | $SUDO install -m 600 /dev/stdin "$F2B_SETTINGS"
}
f2b_write_jail() {
    f2b_load_settings; ensure_base_files || return 1
    ssh_csv="$(get_ssh_ports | tr '\n' ',' | sed 's/,$//')"
    ignore="127.0.0.1/8 ::1"
    while read -r wip; do [ -n "$wip" ] && ignore="$ignore $wip"; done < <($SUDO cat "$WHITELIST_FILE" 2>/dev/null)
    if command -v systemctl >/dev/null 2>&1; then backend="systemd"; logpath=""
    else backend="polling"; logpath="/var/log/messages"; fi
    sshd_enabled=true; $SUDO test -f "$F2B_SSHD_OFF" && sshd_enabled=false
    tmp_jail="$(mktemp)" || return 1
    cat > "$tmp_jail" <<EOF
# 由 linux_firewall_manager.sh 生成，请勿手改（菜单 13 改阈值/白名单）
[DEFAULT]
ignoreip = $ignore
bantime = $F2B_BANTIME
findtime = $F2B_FINDTIME
maxretry = $F2B_MAXRETRY
backend = $backend
banaction = nftables-multiport

[sshd]
enabled = $sshd_enabled
port = $ssh_csv
filter = sshd[mode=aggressive]
EOF
    [ -n "$logpath" ] && echo "logpath = $logpath" >> "$tmp_jail"
    if $SUDO test -f "$F2B_SERVICES"; then
        while IFS='|' read -r j_name j_filter j_log j_ports; do
            [ -n "$j_name" ] || continue
            cat >> "$tmp_jail" <<EOF2

[$j_name]
enabled = true
port = $j_ports
filter = $j_filter
backend = polling
logpath = $j_log
EOF2
        done < <($SUDO cat "$F2B_SERVICES")
    fi
    $SUDO mkdir -p "$(dirname "$F2B_JAIL")"
    $SUDO install -m 644 "$tmp_jail" "$F2B_JAIL" && rm -f "$tmp_jail"
}
f2b_enable() {
    if ! ever_managed; then
        echo "防火墙尚未接管，先完成首次接管再启用 fail2ban。"
        apply_rules "$STATE_FILE" yes || return 1
    fi
    ensure_nft || return 1
    if ! f2b_installed; then
        echo "安装 fail2ban..."
        pkg_install fail2ban || { echo "错误：fail2ban 安装失败。"; return 1; }
    fi
    f2b_write_jail || { echo "错误：写 jail 配置失败。"; return 1; }
    svc_enable fail2ban
    if f2b_running; then svc_restart fail2ban; else svc_start fail2ban; fi || { echo "错误：fail2ban 启动失败。"; return 1; }
    sleep 2
    if f2b_running; then
        f2b_load_settings
        printf "%sfail2ban 已启用：SSH %s 次失败/%s 秒封 %s 秒，封禁走 nftables。%s\n" "$GREEN" "$F2B_MAXRETRY" "$F2B_FINDTIME" "$F2B_BANTIME" "$RESET"
        $SUDO fail2ban-client status sshd 2>/dev/null | sed 's/^/  /'
    else
        echo "错误：fail2ban 未正常运行，查日志：journalctl -u fail2ban 或 /var/log/fail2ban.log"; return 1
    fi
}
f2b_disable() {
    confirm "停用 fail2ban（已封禁随之释放，手动黑名单不受影响）？" || { echo "已取消。"; return 0; }
    svc_stop fail2ban; svc_disable fail2ban
    echo "fail2ban 已停用并取消开机启用，配置保留。"
}
f2b_uninstall() {
    f2b_installed || { echo "fail2ban 未安装。"; return 0; }
    confirm "卸载 fail2ban？" || { echo "已取消。"; return 0; }
    svc_stop fail2ban; svc_disable fail2ban
    pkg_remove fail2ban || { echo "错误：卸载失败。"; return 1; }
    if confirm "连配置一起删（白名单保留）？"; then
        $SUDO rm -f "$F2B_JAIL" "$F2B_SETTINGS"; echo "配置已删除。"
    else echo "配置保留，菜单 13-1 一键装回。"; fi
    echo "fail2ban 已卸载。"
}
f2b_status() {
    f2b_installed || { echo "fail2ban 未安装，菜单 13-1 一键装。"; return 0; }
    f2b_running || { echo "fail2ban 已安装未运行，菜单 13-1 启用。"; return 0; }
    f2b_load_settings
    echo "阈值：$F2B_MAXRETRY 次 / $F2B_FINDTIME 秒窗口 / 封 $F2B_BANTIME 秒"
    $SUDO fail2ban-client status sshd 2>/dev/null
    echo "手动黑名单："; $SUDO cat "$BLACKLIST_FILE" 2>/dev/null | sed 's/^/  /'
}
f2b_unban() {
    f2b_running || { echo "fail2ban 未运行。"; return 1; }
    printf "请输入要解封的 IP: "; read -r ip || return 1
    is_ip_or_cidr "$ip" || { echo "错误：格式无效。"; return 1; }
    $SUDO fail2ban-client set sshd unbanip "$ip" >/dev/null 2>&1 \
        && echo "已从 fail2ban 解封：$ip" || echo "$ip 不在 fail2ban 名单里，未改动。"
}
f2b_settings_menu() {
    f2b_load_settings
    echo "当前：maxretry=$F2B_MAXRETRY findtime=$F2B_FINDTIME bantime=$F2B_BANTIME（秒）"
    printf "失败次数 [%s]: " "$F2B_MAXRETRY"; read -r v; [ -n "$v" ] && F2B_MAXRETRY="$v"
    printf "窗口秒 [%s]: " "$F2B_FINDTIME"; read -r v; [ -n "$v" ] && F2B_FINDTIME="$v"
    printf "封禁秒 [%s]: " "$F2B_BANTIME"; read -r v; [ -n "$v" ] && F2B_BANTIME="$v"
    for n in "$F2B_MAXRETRY" "$F2B_FINDTIME" "$F2B_BANTIME"; do
        case "$n" in *[!0-9]*|'') echo "错误：必须是正整数，未保存。"; return 1;; esac
    done
    [ "$F2B_MAXRETRY" -ge 1 ] && [ "$F2B_FINDTIME" -ge 10 ] && [ "$F2B_BANTIME" -ge 10 ] \
        || { echo "错误：数值太小，未保存。"; return 1; }
    f2b_save_settings || { echo "错误：保存失败。"; return 1; }
    echo "已保存：$F2B_MAXRETRY 次 / $F2B_FINDTIME 秒 / 封 $F2B_BANTIME 秒"
    if f2b_running; then f2b_write_jail && svc_restart fail2ban && echo "fail2ban 已按新阈值重启。"; fi
}
whitelist_apply() {
    tmp_wl="$(mktemp)" || return 1
    $SUDO cat "$WHITELIST_FILE" 2>/dev/null | sort -u > "$tmp_wl"
    $SUDO install -m 600 "$tmp_wl" "$WHITELIST_FILE" && rm -f "$tmp_wl"
    if is_managed; then
        # 重新灌 set：先 flush 再按文件加载，保证移出真生效
        $SUDO nft flush set inet fw_manager whitelist 2>/dev/null
        $SUDO nft flush set inet fw_manager whitelist6 2>/dev/null
        load_sets
    fi
    if f2b_running; then f2b_write_jail && svc_restart fail2ban >/dev/null 2>&1 && echo "fail2ban ignoreip 已同步。"; fi
}
whitelist_add() {
    ensure_base_files || return 1
    printf "请输入白名单 IP 或 CIDR（常用出口）: "; read -r ip || return 1
    is_ip_or_cidr "$ip" || { echo "错误：格式无效。"; return 1; }
    $SUDO grep -qxF "$ip" "$WHITELIST_FILE" 2>/dev/null && { echo "$ip 已在白名单。"; return 0; }
    echo "$ip" | $SUDO tee -a "$WHITELIST_FILE" >/dev/null
    case "$ip" in *:*) $SUDO nft delete element inet fw_manager blacklist6 "{ $ip }" 2>/dev/null ;;
                  *) $SUDO nft delete element inet fw_manager blacklist "{ $ip }" 2>/dev/null ;; esac
    f2b_running && $SUDO fail2ban-client set sshd unbanip "$ip" >/dev/null 2>&1
    whitelist_apply
    echo "已加入白名单：$ip"
}
whitelist_remove() {
    ensure_base_files || return 1
    echo "当前白名单："; $SUDO cat "$WHITELIST_FILE" 2>/dev/null | sed 's/^/  /'
    printf "请输入要移出的 IP（回车取消）: "; read -r ip || return 1
    [ -n "$ip" ] || { echo "已取消。"; return 0; }
    $SUDO grep -qxF "$ip" "$WHITELIST_FILE" 2>/dev/null || { echo "$ip 不在白名单，未改动。"; return 1; }
    tmp_wl="$(mktemp)" || return 1
    { $SUDO grep -vxF "$ip" "$WHITELIST_FILE" || true; } > "$tmp_wl"
    $SUDO install -m 600 "$tmp_wl" "$WHITELIST_FILE" && rm -f "$tmp_wl"
    whitelist_apply
    echo "已移出白名单：$ip"
}
# 添加受保护服务：services 文件 + nft 放行端口 + 重写 jail + 重启
f2b_add_service_entry() {
    svc_name="$1"; svc_filter="$2"; svc_log="$3"; svc_ports="$4"
    case "$svc_name" in *[!a-zA-Z0-9_-]*|"") echo "错误：服务名只能用字母数字-_。"; return 1;; esac
    case "$svc_filter" in *[!a-zA-Z0-9_.-]*|"") echo "错误：过滤器名不合法。"; return 1;; esac
    case "$svc_log" in /*) ;; *) echo "错误：日志路径要写绝对路径。"; return 1;; esac
    $SUDO touch "$F2B_SERVICES" 2>/dev/null || { echo "错误：写不了 $F2B_SERVICES。"; return 1; }
    if $SUDO grep -q "^${svc_name}|" "$F2B_SERVICES"; then
        echo "服务 $svc_name 已在保护名单里，先用菜单 13-10 移除再添加。"; return 1
    fi
    if ! $SUDO test -f "$svc_log"; then
        $SUDO mkdir -p "$(dirname "$svc_log")" && $SUDO touch "$svc_log" \
            && echo "提示：日志 $svc_log 还不存在，已建空文件占位；确认服务确实往这里写日志，否则保护不生效。"
    fi
    printf '%s|%s|%s|%s\n' "$svc_name" "$svc_filter" "$svc_log" "$svc_ports" | $SUDO tee -a "$F2B_SERVICES" >/dev/null
    $SUDO chmod 600 "$F2B_SERVICES"
    ensure_base_files || return 1
    candidate="$(mktemp)"; $SUDO cat "$STATE_FILE" > "$candidate"
    oldifs="$IFS"; IFS=','
    for one_port in $svc_ports; do
        grep -qx "tcp $one_port " "$candidate" || grep -qx "tcp $one_port" "$candidate" \
            || echo "tcp $one_port " >> "$candidate"
    done
    IFS="$oldifs"
    if ! apply_rules "$candidate" no; then rm -f "$candidate"; echo "错误：放行端口失败，服务已记录，修好后菜单 12 重新应用。"; return 1; fi
    rm -f "$candidate"
    f2b_write_jail || { echo "错误：写 jail 失败。"; return 1; }
    if f2b_running; then
        svc_restart fail2ban >/dev/null 2>&1 || { echo "错误：fail2ban 重启失败（多半是过滤器名或日志路径不对）。"; return 1; }
        sleep 2
        if $SUDO fail2ban-client status "$svc_name" >/dev/null 2>&1; then
            echo "已添加受保护服务 $svc_name：端口 $svc_ports 已放行，失败登录将被封禁（阈值同 SSH）。"
        else
            echo "警告：jail $svc_name 未生效，查 fail2ban 日志。"
        fi
    else
        echo "已记录受保护服务 $svc_name 并放行端口 $svc_ports；fail2ban 未运行，菜单 13-1 启用后一并生效。"
    fi
}

# Web 登录保护：nginx/apache 文件、Caddy JSON、Docker 容器日志
f2b_write_caddy_filter() {
    fdir="$(dirname "$F2B_JAIL")/filter.d"
    $SUDO mkdir -p "$fdir" || return 1
    cat <<'EOF' | $SUDO tee "$fdir/caddy-auth.local" >/dev/null
# 由 linux_firewall_manager.sh 生成：Caddy JSON 访问日志 401/403
[Definition]
failregex = ^.*"remote_ip":"<HOST>".*"status":(?:401|403)\b
            ^.*"status":(?:401|403)\b.*"remote_ip":"<HOST>"
            ^.*"client_ip":"<HOST>".*"status":(?:401|403)\b
            ^.*"status":(?:401|403)\b.*"client_ip":"<HOST>"
ignoreregex =
EOF
}

f2b_write_docker_filter() {
    fdir="$(dirname "$F2B_JAIL")/filter.d"
    $SUDO mkdir -p "$fdir" || return 1
    cat <<'EOF' | $SUDO tee "$fdir/docker-web.local" >/dev/null
# 由 linux_firewall_manager.sh 生成：Docker json-file 日志里的 Web 401/403
# 覆盖 nginx/apache access 格式与 Caddy JSON（转义形态）
[Definition]
failregex = ^\{"log":"<HOST> - .*?\\" (?:401|403) 
            ^.*\\"remote_ip\\":\\"<HOST>\\".*\\"status\\":(?:401|403)\b
            ^.*\\"status\\":(?:401|403)\b.*\\"remote_ip\\":\\"<HOST>\\"
ignoreregex =
EOF
}

f2b_probe_log() {
    for cand in "$@"; do
        $SUDO test -f "$cand" && { echo "$cand"; return 0; }
    done
    return 1
}

f2b_add_web_docker() {
    if ! command -v docker >/dev/null 2>&1; then
        echo "没探到 docker 命令。容器日志保护需要宿主机能跑 docker，先确认 Docker 已装。"
        return 1
    fi
    echo "运行中的容器："
    $SUDO docker ps --format '  {{.Names}}  {{.Image}}' 2>/dev/null || { echo "docker ps 失败，确认 Docker 服务在跑且当前用户有权限（脚本会用 sudo）。"; return 1; }
    printf "输入提供网页服务的容器名: "
    read -r cname || return 0
    [ -n "$cname" ] || { echo "已取消。"; return 0; }
    logpath="$($SUDO docker inspect -f '{{.LogPath}}' "$cname" 2>/dev/null)"
    if [ -z "$logpath" ] || ! $SUDO test -f "$logpath"; then
        echo "没探到容器 $cname 的日志文件（LogPath=$logpath）。"
        echo "容器日志驱动不是 json-file 时 fail2ban 读不到；在 compose 里给服务加 logging: driver: json-file 后重建容器再来。"
        return 1
    fi
    echo "探到容器日志：$logpath"
    printf "对外端口（多个逗号分隔，默认 80,443）: "
    read -r wports || return 0
    [ -n "$wports" ] || wports="80,443"
    f2b_write_docker_filter || { echo "错误：写 Docker 过滤器失败。"; return 1; }
    f2b_add_service_entry "docker-$cname" docker-web "$logpath" "$wports"
}

f2b_add_web() {
    echo "Web 服务的日志来源："
    echo "1. nginx 文件日志"
    echo "2. Apache 文件日志"
    echo "3. Caddy（JSON 访问日志文件）"
    echo "4. Docker 容器日志（容器里跑的 nginx/Apache/Caddy）"
    echo "0. 取消"
    printf "请选择 [0-4]: "; read -r w || return 0
    case "$w" in
        1)
            log="$(f2b_probe_log /var/log/nginx/error.log)" || {
                echo "没探到 nginx 错误日志。先确认 nginx 已装且 error_log 已开，开好再来添加，不假装成功。"
                return 1
            }
            echo "探到日志：$log"
            f2b_add_service_entry nginx-http-auth nginx-http-auth "$log" 80,443 ;;
        2)
            log="$(f2b_probe_log /var/log/apache2/error.log /var/log/httpd/error_log)" || {
                echo "没探到 Apache 错误日志。先确认 Apache 已装且 ErrorLog 已开，开好再来添加。"
                return 1
            }
            echo "探到日志：$log"
            f2b_add_service_entry apache-auth apache-auth "$log" 80,443 ;;
        3)
            log="$(f2b_probe_log /var/log/caddy/access.log /var/log/caddy.log)" || {
                echo "没探到 Caddy 访问日志文件。Caddy 默认日志打到 stdout/journal，fail2ban 文件读法读不到。"
                echo "在 Caddyfile 站点块里加文件日志后 reload，再回来添加："
                echo "    log {"
                echo "        output file /var/log/caddy/access.log"
                echo "        format json"
                echo "    }"
                return 1
            }
            echo "探到日志：$log"
            f2b_write_caddy_filter || { echo "错误：写 Caddy 过滤器失败。"; return 1; }
            f2b_add_service_entry caddy-auth caddy-auth "$log" 80,443 ;;
        4) f2b_add_web_docker ;;
        0) return 0 ;;
        *) echo "无效选项。" ;;
    esac
}

f2b_add_service() {
    echo "选择要加 fail2ban 保护的服务（自动放行端口+写 jail）："
    echo "1. FTP（vsftpd，端口 21）"
    echo "2. FTP（pure-ftpd，端口 21）"
    echo "3. 邮件 Postfix（端口 25,587）"
    echo "4. 邮件 Dovecot（端口 143,993,110,995）"
    echo "5. Web 登录（nginx/Apache/Caddy/Docker，按日志来源选）"
    echo "6. 自定义（jail 名+过滤器+日志路径+端口）"
    echo "7. SSH（恢复默认保护，之前移除过才需要）"
    echo "0. 取消"
    printf "请选择 [0-7]: "; read -r pick || return 0
    case "$pick" in
        1) echo "提示：vsftpd 需在 vsftpd.conf 开 xferlog_enable=YES 并确认日志路径。"
           f2b_add_service_entry vsftpd vsftpd /var/log/vsftpd.log 21 ;;
        2) f2b_add_service_entry pure-ftpd pure-ftpd /var/log/pureftpd.log 21 ;;
        3) f2b_add_service_entry postfix postfix /var/log/mail.log 25,587 ;;
        4) f2b_add_service_entry dovecot dovecot /var/log/mail.log 143,993,110,995 ;;
        5) f2b_add_web ;;
        6)
            printf "jail 名（如 myftp）: "; read -r c_name || return 0
            printf "过滤器名（fail2ban 自带，如 vsftpd）: "; read -r c_filter || return 0
            printf "日志绝对路径: "; read -r c_log || return 0
            printf "端口（多个逗号分隔，如 21,2121）: "; read -r c_ports || return 0
            f2b_add_service_entry "$c_name" "$c_filter" "$c_log" "$c_ports" ;;
        7)
            if $SUDO test -f "$F2B_SSHD_OFF"; then
                $SUDO rm -f "$F2B_SSHD_OFF"; f2b_write_jail
                if f2b_running; then svc_restart fail2ban >/dev/null 2>&1; fi
                echo "SSH 默认保护已恢复。"
            else
                echo "SSH 默认保护本来就开着，不用恢复。"
            fi ;;
        0) return 0 ;;
        *) echo "无效选项。" ;;
    esac
    echo "注意：FTP 被动模式的数据端口段也要在主菜单 3 开放，fail2ban 只封登录端口。"
}

f2b_remove_service() {
    echo "当前受保护服务："
    if $SUDO test -f "$F2B_SSHD_OFF"; then
        echo " 1. sshd（默认保护，已移除）"
    else
        echo " 1. sshd（默认保护，生效中）"
    fi
    svc_count=0
    if $SUDO test -s "$F2B_SERVICES"; then
        while IFS='|' read -r l_name l_filter l_log l_ports; do
            [ -n "$l_name" ] || continue
            svc_count=$((svc_count + 1))
            echo " $((svc_count + 1)). $l_name（端口 $l_ports）"
        done < <($SUDO cat "$F2B_SERVICES")
    fi
    printf "输入要移除保护的序号（0 取消）: "; read -r idx || return 0
    case "$idx" in ''|*[!0-9]*|0) echo "已取消。"; return 0;; esac
    if [ "$idx" = "1" ]; then
        if $SUDO test -f "$F2B_SSHD_OFF"; then echo "SSH 保护已经移除了，恢复走菜单 13-9 选 7。"; return 0; fi
        echo "警告：移除后 SSH 不再有 fail2ban 防爆破保护，只剩速率限制和手动黑名单。"
        confirm "确定移除 SSH 的 fail2ban 保护？" || { echo "已取消。"; return 0; }
        printf "再确认一次，输入 yes 才执行: "; read -r sure || return 0
        [ "$sure" = "yes" ] || { echo "已取消。"; return 0; }
        $SUDO touch "$F2B_SSHD_OFF" && $SUDO chmod 600 "$F2B_SSHD_OFF"
        f2b_write_jail
        if f2b_running; then svc_restart fail2ban >/dev/null 2>&1; fi
        echo "SSH 的 fail2ban 保护已移除（SSH 端口放行保留，那是登录通道不能关；恢复走菜单 13-9 选 7）。"
        return 0
    fi
    line_no=$((idx - 1))
    svc_line="$($SUDO sed -n "${line_no}p" "$F2B_SERVICES" 2>/dev/null)"
    [ -n "$svc_line" ] || { echo "序号不对。"; return 1; }
    svc_name="$(echo "$svc_line" | cut -d'|' -f1)"
    svc_ports="$(echo "$svc_line" | cut -d'|' -f4)"
    confirm "移除 $svc_name 的 fail2ban 保护？" || { echo "已取消。"; return 0; }
    $SUDO sed -i "${line_no}d" "$F2B_SERVICES"
    f2b_write_jail
    if f2b_running; then svc_restart fail2ban >/dev/null 2>&1; fi
    echo "已移除 $svc_name 的保护。"
    if confirm "一并关闭放行的端口 $svc_ports（服务将无法从外部访问，带 120 秒回滚确认）？"; then
        ensure_base_files || return 1
        candidate="$(mktemp)"; $SUDO cat "$STATE_FILE" > "$candidate"
        oldifs="$IFS"; IFS=','
        for one_port in $svc_ports; do
            grep -vx "tcp $one_port " "$candidate" | grep -vx "tcp $one_port" > "$candidate.tmp" || true
            mv "$candidate.tmp" "$candidate"
        done
        IFS="$oldifs"
        apply_rules "$candidate" yes && echo "端口 $svc_ports 已关闭。"
        rm -f "$candidate"
    else
        echo "端口 $svc_ports 放行保留，需要关去主菜单 4。"
    fi
}


fail2ban_menu() {
    while :; do
        echo ""; echo "--- fail2ban / 白名单 ---"
        if f2b_running; then printf "状态：%s运行中%s\n" "$GREEN" "$RESET"
        elif f2b_installed; then echo "状态：已安装未运行"; else echo "状态：未安装"; fi
        echo "1. 启用 fail2ban（一键安装+配置+开机启用，保护 SSH）"
        echo "2. 停用 fail2ban"
        echo "3. 查看封禁名单"
        echo "4. 解封 IP（fail2ban）"
        echo "5. 设置阈值（失败次数/窗口/封禁时长）"
        echo "6. 白名单：添加 IP"
        echo "7. 白名单：查看/移出 IP"
        echo "8. 卸载 fail2ban"
        echo "9. 添加受保护服务（FTP/邮件/Web/自定义）"
        echo "10. 移除受保护服务"
        echo "0. 返回主菜单"
        printf "请选择 [0-10]: "; read -r sub || return 0
        case "$sub" in
            1) f2b_enable ;; 2) f2b_disable ;; 3) f2b_status ;; 4) f2b_unban ;;
            5) f2b_settings_menu ;; 6) whitelist_add ;; 7) whitelist_remove ;;
            8) f2b_uninstall ;; 9) f2b_add_service ;; 10) f2b_remove_service ;; 0) return 0 ;; *) echo "无效选项。" ;;
        esac
    done
}

# ---------- 主菜单 ----------
ever_managed || echo "提示：尚未接管防火墙，首次变更时会说明并确认（带 120 秒回滚）。"
while :; do
    echo ""; echo "--- 菜单 ---"
    echo "1. 查看状态总览"
    echo "2. 查看已开放端口"
    echo "3. 开放端口（TCP/UDP，可端口段，可限来源）"
    echo "4. 关闭端口"
    echo "5. 查看黑名单"
    echo "6. 封禁 IP"
    echo "7. 解封 IP"
    echo "8. 同步/释放过期黑名单"
    echo "9. 重置（清空开放列表，仅保留 SSH）"
    echo "10. 查看拦截/认证日志"
    echo "11. 查看当前生效规则"
    echo "12. 重新应用规则（按状态文件）"
    echo "13. fail2ban / 白名单管理"
    echo "0. 退出"
    printf "请选择操作 [0-13]: "; read -r choice || exit 0
    case "$choice" in
        1) view_status ;; 2) view_ports ;; 3) open_port ;; 4) close_port ;;
        5) view_blacklist ;; 6) ban_ip ;; 7) unban_ip ;; 8) expire_blacklist ;;
        9) reset_ports ;; 10) view_log ;; 11) view_rules ;;
        12) apply_rules "$STATE_FILE" no ;; 13) fail2ban_menu ;;
        0) exit 0 ;; *) echo "无效选项。" ;;
    esac
done
