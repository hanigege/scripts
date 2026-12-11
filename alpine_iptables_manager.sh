#!/bin/ash
# Alpine Linux iptables firewall manager.
# Interactive IPv4/IPv6 port, blocklist, persistence, and hardening helper.

set -u

GREEN="$(printf '\033[32m')"
YELLOW="$(printf '\033[33m')"
RED="$(printf '\033[31m')"
RESET="$(printf '\033[0m')"

HAS_IPV6=false
CMDS="iptables"

if [ "$(id -u)" != "0" ]; then
    printf "%s错误：必须使用 root 权限运行。%s\n" "$RED" "$RESET"
    exit 1
fi

pause() {
    printf "按回车继续..."
    read -r dummy || return 0
}

confirm() {
    printf "%s [y/N]: " "$1"
    read -r ans || return 1
    case "$ans" in
        y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

is_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# 严格校验 IP/CIDR（拒绝 /0；IPv6 不支持内嵌 IPv4 写法）
is_ip_or_cidr() {
    target="$1"
    case "$target" in
        ''|*/*/*|*[[:space:]]*) return 1 ;;
    esac
    addr="${target%%/*}"
    prefix=""
    case "$target" in
        */*) prefix="${target#*/}" ;;
    esac
    case "$addr" in
        *:*)
            if [ -n "$prefix" ]; then
                case "$prefix" in ''|*[!0-9]*) return 1 ;; esac
                [ "$prefix" -ge 1 ] && [ "$prefix" -le 128 ] || return 1
            fi
            printf '%s' "$addr" | awk '
                {
                    if ($0 ~ /:::/) exit 1
                    n = gsub(/::/, "::")
                    if (n > 1) exit 1
                    cnt = split($0, parts, ":")
                    nonempty = 0
                    for (i = 1; i <= cnt; i++) {
                        if (parts[i] == "") continue
                        if (parts[i] !~ /^[0-9a-fA-F]{1,4}$/) exit 1
                        nonempty++
                    }
                    if (n == 1) { if (nonempty > 7) exit 1 }
                    else { if (cnt != 8 || nonempty != 8) exit 1 }
                }'
            ;;
        *)
            if [ -n "$prefix" ]; then
                case "$prefix" in ''|*[!0-9]*) return 1 ;; esac
                [ "$prefix" -ge 1 ] && [ "$prefix" -le 32 ] || return 1
            fi
            printf '%s' "$addr" | awk -F. '
                NF != 4 { exit 1 }
                { for (i = 1; i <= 4; i++) {
                      if ($i !~ /^[0-9]+$/ || length($i) > 3 || $i > 255) exit 1
                  } }'
            ;;
    esac
}

# 目标是否覆盖当前 SSH 来源 IP（$SSH_CONNECTION 第一字段）
covers_ssh_source() {
    src="$(printf '%s' "${SSH_CONNECTION:-}" | awk '{print $1}')"
    [ -n "$src" ] || return 1
    target="$1"
    addr="${target%%/*}"
    [ "$addr" = "$src" ] && return 0
    case "$target" in
        */*) ;;
        *) return 1 ;;
    esac
    prefix="${target#*/}"
    case "$addr" in
        *:*)
            # IPv6 网段覆盖判断从严：同为 v6 且前缀小于 128 时按可能覆盖处理
            case "$src" in
                *:*) [ "$prefix" -lt 128 ] && return 0 ;;
            esac
            return 1
            ;;
        *)
            case "$src" in *:*) return 1 ;; esac
            awk -v net="$addr" -v ip="$src" -v p="$prefix" '
                function toint(s,   a) { split(s, a, "."); return a[1]*16777216 + a[2]*65536 + a[3]*256 + a[4] }
                BEGIN {
                    if (p == 0) exit 0
                    block = 2 ^ (32 - p)
                    exit !(int(toint(net)/block) == int(toint(ip)/block))
                }'
            ;;
    esac
}

init_env() {
    if ! command -v iptables >/dev/null 2>&1 || ! command -v ip6tables >/dev/null 2>&1 \
        || ! command -v iptables-save >/dev/null 2>&1 || [ ! -x /etc/init.d/iptables ]; then
        printf "%s正在安装 iptables 相关组件...%s\n" "$YELLOW" "$RESET"
        if ! apk add --no-cache iptables ip6tables iptables-openrc; then
            printf "%s错误：apk 安装 iptables/ip6tables/iptables-openrc 失败。%s\n" "$RED" "$RESET"
            exit 1
        fi
    fi
    command -v iptables >/dev/null 2>&1 || { printf "%s错误：未找到 iptables。%s\n" "$RED" "$RESET"; exit 1; }
    [ -x /etc/init.d/iptables ] || { printf "%s错误：未找到 /etc/init.d/iptables（iptables-openrc 未正确安装）。%s\n" "$RED" "$RESET"; exit 1; }

    # 只要 ip6tables 存在就下发 v6 策略，不依赖当前有无全局 v6 地址
    if command -v ip6tables >/dev/null 2>&1; then
        HAS_IPV6=true
        CMDS="iptables ip6tables"
        [ -x /etc/init.d/ip6tables ] || printf "%s警告：未找到 /etc/init.d/ip6tables，IPv6 规则可能无法开机恢复。%s\n" "$YELLOW" "$RESET"
    else
        printf "%s警告：未检测到 ip6tables，IPv6 将不受保护！%s\n" "$YELLOW" "$RESET"
    fi

    rc-update add iptables default >/dev/null 2>&1 || printf "%s警告：rc-update add iptables 失败，开机自启未设置。%s\n" "$YELLOW" "$RESET"
    if [ "$HAS_IPV6" = true ]; then
        rc-update add ip6tables default >/dev/null 2>&1 || printf "%s警告：rc-update add ip6tables 失败，IPv6 开机自启未设置。%s\n" "$YELLOW" "$RESET"
    fi
}

save_rules() {
    printf "%s正在持久化规则...%s\n" "$YELLOW" "$RESET"
    mkdir -p /etc/iptables || { printf "%s错误：无法创建 /etc/iptables，规则未保存。%s\n" "$RED" "$RESET"; return 1; }
    if ! iptables-save > /etc/iptables/rules-save.tmp.$$ || ! mv /etc/iptables/rules-save.tmp.$$ /etc/iptables/rules-save; then
        rm -f /etc/iptables/rules-save.tmp.$$
        printf "%s错误：保存 IPv4 规则失败，当前内存规则重启后不保留！%s\n" "$RED" "$RESET"
        return 1
    fi
    if [ "$HAS_IPV6" = true ]; then
        if ! ip6tables-save > /etc/iptables/rules6-save.tmp.$$ || ! mv /etc/iptables/rules6-save.tmp.$$ /etc/iptables/rules6-save; then
            rm -f /etc/iptables/rules6-save.tmp.$$
            printf "%s错误：保存 IPv6 规则失败，当前内存规则重启后不保留！%s\n" "$RED" "$RESET"
            return 1
        fi
    fi
    if ! rc-service iptables save >/dev/null 2>&1; then
        printf "%s错误：rc-service iptables save 失败，请检查 iptables-openrc（手动保存文件已写入）。%s\n" "$RED" "$RESET"
        return 1
    fi
    if [ "$HAS_IPV6" = true ] && ! rc-service ip6tables save >/dev/null 2>&1; then
        printf "%s错误：rc-service ip6tables save 失败，请检查 iptables-openrc（手动保存文件已写入）。%s\n" "$RED" "$RESET"
        return 1
    fi
    printf "%s规则已保存。%s\n" "$GREEN" "$RESET"
}

# 加固/全开前全量备份并打印恢复命令，备份失败返回非 0
backup_rules() {
    ts="$(date +%Y%m%d%H%M%S)"
    mkdir -p /etc/iptables || return 1
    for cmd in $CMDS; do
        backup="/etc/iptables/backup-${cmd}-${ts}"
        if ! "${cmd}-save" > "${backup}.tmp.$$" || ! mv "${backup}.tmp.$$" "$backup"; then
            rm -f "${backup}.tmp.$$"
            printf "%s错误：备份当前 %s 规则失败，已中止操作。%s\n" "$RED" "$cmd" "$RESET"
            return 1
        fi
        printf "%s已备份 %s 规则到 %s，恢复命令：%s-restore < %s%s\n" "$YELLOW" "$cmd" "$backup" "$cmd" "$backup" "$RESET"
    done
}

# SSH 端口以实际监听为准
get_ssh_ports_listening() {
    if command -v ss >/dev/null 2>&1; then
        ss -H -ltnp 2>/dev/null | awk '/sshd/ { split($4, a, ":"); print a[length(a)] }' | awk 'NF && $0 ~ /^[0-9]+$/'
        ss -ltnp 2>/dev/null | awk '/sshd/ { split($4, a, ":"); print a[length(a)] }' | awk 'NF && $0 ~ /^[0-9]+$/'
    elif command -v netstat >/dev/null 2>&1; then
        netstat -tlnp 2>/dev/null | awk '/sshd/ { split($4, a, ":"); print a[length(a)] }' | awk 'NF && $0 ~ /^[0-9]+$/'
    fi
}

get_ssh_ports() {
    ports="$(get_ssh_ports_listening | sort -n -u)"
    if [ -z "$ports" ]; then
        # 兜底：配置文件含 Include drop-in
        for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
            [ -f "$f" ] || continue
            p="$(awk 'tolower($1) == "port" && $2 ~ /^[0-9]+$/ { print $2 }' "$f")"
            [ -n "$p" ] && ports="$ports $p"
        done
        ports="$(printf '%s\n' $ports | sort -n -u)"
    fi
    if [ -z "$ports" ]; then
        printf "%s警告：未探测到 SSH 监听端口，也未在配置文件中找到 Port，按 22 处理。%s\n" "$YELLOW" "$RESET" >&2
        ports="22"
    fi
    printf '%s' "$ports"
}

view_rules() {
    for cmd in $CMDS; do
        printf "\n%s=== %s INPUT 规则 ===%s\n" "$GREEN" "$cmd" "$RESET"
        $cmd -L INPUT -n -v --line-numbers
        printf "%s--- FORWARD 规则 ---%s\n" "$YELLOW" "$RESET"
        $cmd -L FORWARD -n -v --line-numbers
        printf "%s--- mangle/FORWARD MSS 规则 ---%s\n" "$YELLOW" "$RESET"
        $cmd -t mangle -L FORWARD -n -v --line-numbers
    done
    pause
}

allow_port() {
    printf "请输入要放行的端口号 (1-65535): "
    read -r port || return 1
    if ! is_port "$port"; then
        printf "%s错误：端口号无效。%s\n" "$RED" "$RESET"
        return 1
    fi

    echo "1. TCP"
    echo "2. UDP"
    echo "3. TCP 和 UDP"
    printf "请选择协议 [1-3]: "
    read -r proto_choice || return 1

    case "$proto_choice" in
        1) protos="tcp" ;;
        2) protos="udp" ;;
        3) protos="tcp udp" ;;
        *)
            printf "%s错误：无效选项。%s\n" "$RED" "$RESET"
            return 1
            ;;
    esac

    # 追加到链尾：黑名单 DROP 在链首，顺序上在其后；逐条复核，失败不保存
    for cmd in $CMDS; do
        for proto in $protos; do
            if $cmd -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null; then
                printf "%s%s %s/%s 已放行，跳过。%s\n" "$YELLOW" "$cmd" "$proto" "$port" "$RESET"
                continue
            fi
            if ! $cmd -A INPUT -p "$proto" --dport "$port" -j ACCEPT; then
                printf "%s错误：%s 放行 %s/%s 失败，未保存。%s\n" "$RED" "$cmd" "$proto" "$port" "$RESET"
                return 1
            fi
            if ! $cmd -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null; then
                printf "%s错误：%s 放行 %s/%s 后复核未找到规则，未保存。%s\n" "$RED" "$cmd" "$proto" "$port" "$RESET"
                return 1
            fi
        done
    done
    save_rules
}

block_ip() {
    printf "请输入要屏蔽的 IP 或 CIDR: "
    read -r target || return 1
    [ -n "$target" ] || return 1

    if ! is_ip_or_cidr "$target"; then
        printf "%s错误：IP 或 CIDR 格式无效（/0 不允许）。%s\n" "$RED" "$RESET"
        return 1
    fi
    if covers_ssh_source "$target"; then
        printf "%s错误：该地址覆盖当前 SSH 来源 IP，屏蔽会导致自己掉线，已拒绝。%s\n" "$RED" "$RESET"
        return 1
    fi

    case "$target" in
        *:*)
            if [ "$HAS_IPV6" != true ]; then
                printf "%s未检测到 ip6tables，无法添加 IPv6 规则。%s\n" "$RED" "$RESET"
                return 1
            fi
            cmd="ip6tables"
            ;;
        *)
            cmd="iptables"
            ;;
    esac
    if $cmd -C INPUT -s "$target" -j DROP 2>/dev/null; then
        printf "%s该地址已被屏蔽，跳过。%s\n" "$YELLOW" "$RESET"
        return 0
    fi
    if ! $cmd -I INPUT 1 -s "$target" -j DROP; then
        printf "%s错误：屏蔽 %s 失败，未保存。%s\n" "$RED" "$target" "$RESET"
        return 1
    fi
    if ! $cmd -C INPUT -s "$target" -j DROP 2>/dev/null; then
        printf "%s错误：屏蔽 %s 后复核未找到规则，未保存。%s\n" "$RED" "$target" "$RESET"
        return 1
    fi
    save_rules
}

delete_rule() {
    echo "1. IPv4 (iptables)"
    [ "$HAS_IPV6" = true ] && echo "2. IPv6 (ip6tables)"
    printf "选择协议: "
    read -r choice || return 1

    cmd="iptables"
    if [ "$choice" = "2" ]; then
        if [ "$HAS_IPV6" = true ]; then
            cmd="ip6tables"
        else
            printf "%s未检测到 ip6tables。%s\n" "$RED" "$RESET"
            return 1
        fi
    fi

    $cmd -L INPUT -n --line-numbers
    printf "输入要删除的 INPUT 规则编号: "
    read -r num || return 1
    case "$num" in
        ''|*[!0-9]*)
            printf "%s错误：编号无效。%s\n" "$RED" "$RESET"
            return 1
            ;;
    esac

    # 删关键规则（SSH 放行/已建立连接/回环）前警告确认
    spec="$($cmd -S INPUT 2>/dev/null | sed -n "$((num + 1))p")"
    if [ -z "$spec" ]; then
        printf "%s错误：编号 %s 不存在。%s\n" "$RED" "$num" "$RESET"
        return 1
    fi
    ssh_ports="$(get_ssh_ports)"
    critical=false
    case "$spec" in
        *ESTABLISHED*|*"-i lo"*) critical=true ;;
    esac
    for p in $ssh_ports; do
        case "$spec" in
            *"--dport $p "*) critical=true ;;
        esac
    done
    if [ "$critical" = true ]; then
        printf "%s警告：将删除关键规则：%s%s\n" "$YELLOW" "$spec" "$RESET"
        confirm "确认删除吗？可能导致 SSH 掉线" || { echo "已取消。"; return 0; }
    fi

    if ! $cmd -D INPUT "$num"; then
        printf "%s错误：删除规则 %s 失败，未保存。%s\n" "$RED" "$num" "$RESET"
        return 1
    fi
    save_rules
}

allow_known_forwarding() {
    cmd="$1"

    if $cmd -L ts-forward >/dev/null 2>&1; then
        $cmd -D FORWARD -j ts-forward 2>/dev/null || true
        $cmd -I FORWARD 1 -j ts-forward 2>/dev/null || true
    fi

    if command -v docker >/dev/null 2>&1 || command -v dockerd >/dev/null 2>&1; then
        $cmd -A FORWARD -i docker+ -j ACCEPT 2>/dev/null || true
        $cmd -A FORWARD -o docker+ -j ACCEPT 2>/dev/null || true
    fi

    if command -v tailscaled >/dev/null 2>&1; then
        $cmd -A FORWARD -i tailscale+ -j ACCEPT 2>/dev/null || true
        $cmd -A FORWARD -o tailscale+ -j ACCEPT 2>/dev/null || true
    fi

    if command -v wg >/dev/null 2>&1 || lsmod 2>/dev/null | grep -q wireguard; then
        $cmd -A FORWARD -i wg+ -j ACCEPT 2>/dev/null || true
        $cmd -A FORWARD -o wg+ -j ACCEPT 2>/dev/null || true
    fi

    if command -v openvpn >/dev/null 2>&1 || [ -c /dev/net/tun ]; then
        $cmd -A FORWARD -i tun+ -j ACCEPT 2>/dev/null || true
        $cmd -A FORWARD -o tun+ -j ACCEPT 2>/dev/null || true
    fi

    if command -v pppd >/dev/null 2>&1; then
        $cmd -A FORWARD -i ppp+ -j ACCEPT 2>/dev/null || true
        $cmd -A FORWARD -o ppp+ -j ACCEPT 2>/dev/null || true
    fi
}

harden_firewall() {
    ssh_ports="$(get_ssh_ports)"
    printf "%s即将执行防火墙加固，仅保留当前 SSH TCP 端口：%s%s\n" "$YELLOW" "$(printf '%s' "$ssh_ports" | tr '\n' ' ')" "$RESET"
    if ! confirm "确认继续吗？"; then
        echo "已取消。"
        return 0
    fi
    backup_rules || return 1

    sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
    if [ "$HAS_IPV6" = true ]; then
        sysctl -w net.ipv6.conf.all.forwarding=1 >/dev/null 2>&1 || true
    fi

    for cmd in $CMDS; do
        $cmd -P INPUT ACCEPT || { printf "%s错误：%s 设置 INPUT 策略失败，已中止，请按备份恢复。%s\n" "$RED" "$cmd" "$RESET"; return 1; }
        $cmd -P FORWARD ACCEPT || true
        $cmd -F INPUT || { printf "%s错误：%s 清空 INPUT 失败，已中止，请按备份恢复。%s\n" "$RED" "$cmd" "$RESET"; return 1; }
        $cmd -F FORWARD || true
        $cmd -t mangle -F FORWARD 2>/dev/null || true

        $cmd -A INPUT -m state --state RELATED,ESTABLISHED -j ACCEPT || { printf "%s错误：%s 添加已建立连接规则失败，已中止，请按备份恢复。%s\n" "$RED" "$cmd" "$RESET"; return 1; }
        $cmd -A INPUT -i lo -j ACCEPT || { printf "%s错误：%s 添加回环规则失败，已中止，请按备份恢复。%s\n" "$RED" "$cmd" "$RESET"; return 1; }

        if $cmd -L ts-input >/dev/null 2>&1; then
            $cmd -D INPUT -j ts-input 2>/dev/null || true
            $cmd -A INPUT -j ts-input 2>/dev/null || true
        fi

        for port in $ssh_ports; do
            $cmd -A INPUT -p tcp --dport "$port" -j ACCEPT || { printf "%s错误：%s 放行 SSH 端口 %s 失败，已中止，请按备份恢复。%s\n" "$RED" "$cmd" "$port" "$RESET"; return 1; }
        done

        if [ "$cmd" = "iptables" ]; then
            $cmd -A INPUT -p icmp --icmp-type echo-request -m limit --limit 1/s --limit-burst 5 -j ACCEPT 2>/dev/null || true
            $cmd -A INPUT -p icmp --icmp-type 3 -j ACCEPT 2>/dev/null || true
            $cmd -A INPUT -p icmp --icmp-type 11 -j ACCEPT 2>/dev/null || true
            $cmd -A INPUT -p icmp -j DROP 2>/dev/null || true
        else
            for type in 2 133 134 135 136 137; do
                $cmd -A INPUT -p ipv6-icmp --icmpv6-type "$type" -j ACCEPT 2>/dev/null || true
            done
            $cmd -A INPUT -p ipv6-icmp --icmpv6-type echo-request -m limit --limit 1/s --limit-burst 5 -j ACCEPT 2>/dev/null || true
            $cmd -A INPUT -p ipv6-icmp -j DROP 2>/dev/null || true
        fi

        allow_known_forwarding "$cmd"
        $cmd -A FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || true
        $cmd -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || true

        $cmd -P INPUT DROP || { printf "%s错误：%s 设置 INPUT DROP 失败，请按备份恢复。%s\n" "$RED" "$cmd" "$RESET"; return 1; }
        $cmd -P FORWARD DROP || { printf "%s错误：%s 设置 FORWARD DROP 失败，请按备份恢复。%s\n" "$RED" "$cmd" "$RESET"; return 1; }
    done

    save_rules || return 1
    printf "%s防火墙加固完成。%s\n" "$GREEN" "$RESET"
    sleep 2
}

open_all_ports() {
    ssh_ports="$(get_ssh_ports)"
    printf "%s即将重置为全开放模式（当前 SSH TCP 端口：%s，全开后所有端口均开放）。%s\n" "$YELLOW" "$(printf '%s' "$ssh_ports" | tr '\n' ' ')" "$RESET"
    if ! confirm "确认重置为全开放模式吗？"; then
        echo "已取消。"
        return 0
    fi
    backup_rules || return 1

    failed=false
    for cmd in iptables ip6tables; do
        command -v "$cmd" >/dev/null 2>&1 || continue
        $cmd -P INPUT ACCEPT || failed=true
        $cmd -P FORWARD ACCEPT || failed=true
        $cmd -P OUTPUT ACCEPT || failed=true
        $cmd -F || failed=true
        $cmd -t nat -F 2>/dev/null || true
        $cmd -t mangle -F 2>/dev/null || true
        $cmd -X 2>/dev/null || true
        $cmd -t nat -X 2>/dev/null || true
        $cmd -t mangle -X 2>/dev/null || true
    done
    if [ "$failed" = true ]; then
        printf "%s错误：全开放重置有命令失败，未保存，请检查并按备份恢复。%s\n" "$RED" "$RESET"
        return 1
    fi

    save_rules || return 1
    printf "%s防火墙已重置为全开放模式。%s\n" "$GREEN" "$RESET"
    sleep 2
}

init_env

while :; do
    clear
    echo "==========================================="
    echo " Alpine iptables 防火墙管理"
    if [ "$HAS_IPV6" = true ]; then
        printf " IPv6 状态：%s已启用%s\n" "$GREEN" "$RESET"
    else
        printf " IPv6 状态：%s未启用%s\n" "$YELLOW" "$RESET"
    fi
    echo "==========================================="
    echo "1. 查看规则"
    echo "2. 放行端口"
    echo "3. 屏蔽 IP/CIDR"
    echo "4. 删除 INPUT 规则"
    echo "5. 执行防火墙加固，仅保留 SSH 和常见转发环境"
    echo "6. 紧急恢复全开放"
    echo "7. 手动持久化保存"
    echo "0. 退出"
    echo "-------------------------------------------"
    printf "请选择: "
    read -r choice || exit 0

    case "$choice" in
        1) view_rules ;;
        2) allow_port ;;
        3) block_ip ;;
        4) delete_rule ;;
        5) harden_firewall ;;
        6) open_all_ports ;;
        7) save_rules; sleep 2 ;;
        0) exit 0 ;;
        *) echo "无效选项。"; sleep 1 ;;
    esac
done
