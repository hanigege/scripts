#!/bin/sh
# ============================================================
# Alpine Linux 防火墙脚本 (IPv4 + IPv6)
# 针对 sing-box 性能优化 & 安全加固
# ============================================================

set -u

info='\033[32m[INFO]\033[0m'
warn='\033[33m[WARN]\033[0m'
err='\033[31m[ERROR]\033[0m'

if [ "$(id -u)" != "0" ]; then
    printf "%b 错误：必须使用 root 权限运行。\n" "$err"
    exit 1
fi

die() {
    printf "%b %s\n" "$err" "$1"
    exit 1
}

# SSH 端口以实际监听为准，配置文件（含 drop-in）只作兜底
detect_ssh_ports() {
    ports=""
    if command -v ss >/dev/null 2>&1; then
        ports="$(ss -H -ltnp 2>/dev/null | awk '/sshd/ { split($4, a, ":"); print a[length(a)] }' | awk 'NF && $0 ~ /^[0-9]+$/' | sort -n -u)"
        [ -n "$ports" ] || ports="$(ss -ltnp 2>/dev/null | awk '/sshd/ { split($4, a, ":"); print a[length(a)] }' | awk 'NF && $0 ~ /^[0-9]+$/' | sort -n -u)"
    fi
    if [ -z "$ports" ] && command -v netstat >/dev/null 2>&1; then
        ports="$(netstat -tlnp 2>/dev/null | awk '/sshd/ { split($4, a, ":"); print a[length(a)] }' | awk 'NF && $0 ~ /^[0-9]+$/' | sort -n -u)"
    fi
    if [ -z "$ports" ]; then
        for f in /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf; do
            [ -f "$f" ] || continue
            p="$(awk 'tolower($1) == "port" && $2 ~ /^[0-9]+$/ { print $2 }' "$f")"
            [ -n "$p" ] && ports="$ports $p"
        done
        ports="$(printf '%s\n' $ports | sort -n -u)"
    fi
    printf '%s' "$ports"
}

printf "%b 安装 iptables 及其服务组件...\n" "$info"
apk add --no-cache iptables ip6tables iptables-openrc || die "apk 安装 iptables/ip6tables/iptables-openrc 失败，未改动任何规则。"
command -v iptables >/dev/null 2>&1 || die "未找到 iptables，未改动任何规则。"
[ -x /etc/init.d/iptables ] || die "未找到 /etc/init.d/iptables（iptables-openrc 未正确安装），未改动任何规则。"

HAS_IPV6=false
if command -v ip6tables >/dev/null 2>&1 && [ -x /etc/init.d/ip6tables ]; then
    HAS_IPV6=true
else
    printf "%b 警告：未检测到 ip6tables 或其 OpenRC 服务，IPv6 将不受本脚本保护！\n" "$warn"
fi
CMDS="iptables"
[ "$HAS_IPV6" = true ] && CMDS="iptables ip6tables"

SSH_PORTS="$(detect_ssh_ports)"
if [ -z "$SSH_PORTS" ]; then
    SSH_PORTS="22"
    printf "%b 警告：未探测到 SSH 监听端口，也未在配置文件中找到 Port，按 22 放行，请确认无误。\n" "$warn"
fi
printf "%b 将保留的 SSH TCP 端口：%s\n" "$info" "$(printf '%s' "$SSH_PORTS" | tr '\n' ' ')"
printf "%b 即将重置防火墙规则并加固，确认继续？[y/N]: " "$warn"
if [ -r /dev/tty ]; then
    read -r ans < /dev/tty || die "未收到确认，已取消，未改动任何规则。"
else
    read -r ans || die "未收到确认，已取消，未改动任何规则。"
fi
case "$ans" in
    y|Y|yes|YES) ;;
    *) echo "已取消，未改动任何规则。"; exit 0 ;;
esac

# 改规则前全量备份
ts="$(date +%Y%m%d%H%M%S)"
mkdir -p /etc/iptables || die "无法创建 /etc/iptables，未改动任何规则。"
for cmd in $CMDS; do
    save_cmd="${cmd}-save"
    backup="/etc/iptables/backup-${cmd}-${ts}"
    if ! "$save_cmd" > "${backup}.tmp" || ! mv "${backup}.tmp" "$backup"; then
        rm -f "${backup}.tmp"
        die "备份当前 $cmd 规则失败，未改动任何规则。"
    fi
    printf "%b 已备份 %s 规则到 %s，恢复命令：%s-restore < %s\n" "$info" "$cmd" "$backup" "$cmd" "$backup"
done

printf "%b 清空旧规则并预设安全策略...\n" "$info"
for cmd in $CMDS; do
    # 先设 ACCEPT 防清理瞬间 SSH 掉线；-X 失败不留全开（|| true 继续往下设 DROP）
    $cmd -P INPUT ACCEPT || die "$cmd 设置 INPUT 策略失败，请按上面备份恢复。"
    $cmd -P FORWARD ACCEPT || true
    $cmd -F || die "$cmd 清空规则失败，请按上面备份恢复。"
    $cmd -t nat -F 2>/dev/null || true
    $cmd -t mangle -F 2>/dev/null || true
    $cmd -X 2>/dev/null || true
    $cmd -t nat -X 2>/dev/null || true
    $cmd -t mangle -X 2>/dev/null || true
    $cmd -P INPUT DROP || die "$cmd 设置 INPUT DROP 失败，请按上面备份恢复。"
    $cmd -P FORWARD DROP || die "$cmd 设置 FORWARD DROP 失败，请按上面备份恢复。"
    $cmd -P OUTPUT ACCEPT || die "$cmd 设置 OUTPUT 策略失败，请按上面备份恢复。"
done

printf "%b 注入规则...\n" "$info"
# TCP 业务端口（SSH 端口动态探测，其余固定业务口，去重）
TCP_PORTS="$(printf '%s\n' $SSH_PORTS 80 443 8000 10521 | sort -n -u)"
for cmd in $CMDS; do
    $cmd -A INPUT -m state --state RELATED,ESTABLISHED -j ACCEPT || die "$cmd 添加已建立连接规则失败，请按上面备份恢复。"
    $cmd -A INPUT -i lo -j ACCEPT || die "$cmd 添加回环规则失败，请按上面备份恢复。"
    for port in $TCP_PORTS; do
        $cmd -A INPUT -p tcp --dport "$port" -j ACCEPT || die "$cmd 放行 TCP $port 失败，请按上面备份恢复。"
    done
    $cmd -A INPUT -p udp --dport 443 -j ACCEPT || die "$cmd 放行 UDP 443 失败，请按上面备份恢复。"
    if [ "$cmd" = "iptables" ]; then
        $cmd -A INPUT -p icmp --icmp-type echo-request -m limit --limit 1/s --limit-burst 5 -j ACCEPT || true
        $cmd -A INPUT -p icmp --icmp-type 3 -j ACCEPT || true
        $cmd -A INPUT -p icmp --icmp-type 11 -j ACCEPT || true
        $cmd -A INPUT -p icmp -j DROP || true
    else
        for type in 2 133 134 135 136 137; do
            $cmd -A INPUT -p ipv6-icmp --icmpv6-type "$type" -j ACCEPT || true
        done
        $cmd -A INPUT -p ipv6-icmp --icmpv6-type echo-request -m limit --limit 1/s --limit-burst 5 -j ACCEPT || true
        $cmd -A INPUT -p ipv6-icmp -j DROP || true
    fi
done

printf "%b 正在持久化并启动服务...\n" "$info"
# 先手动保存（临时文件+mv 防截断），再用 OpenRC 保存并验证
if ! iptables-save > /etc/iptables/rules-save.tmp || ! mv /etc/iptables/rules-save.tmp /etc/iptables/rules-save; then
    rm -f /etc/iptables/rules-save.tmp
    die "保存 IPv4 规则到 /etc/iptables/rules-save 失败，当前内存规则已生效但重启后不保留！"
fi
if [ "$HAS_IPV6" = true ]; then
    if ! ip6tables-save > /etc/iptables/rules6-save.tmp || ! mv /etc/iptables/rules6-save.tmp /etc/iptables/rules6-save; then
        rm -f /etc/iptables/rules6-save.tmp
        die "保存 IPv6 规则到 /etc/iptables/rules6-save 失败，当前内存规则已生效但重启后不保留！"
    fi
fi
rc-update add iptables default >/dev/null || die "rc-update add iptables 失败，规则已保存但开机自启未设置！"
[ "$HAS_IPV6" = true ] && { rc-update add ip6tables default >/dev/null || die "rc-update add ip6tables 失败，规则已保存但 IPv6 开机自启未设置！"; }
rc-service iptables save >/dev/null || die "rc-service iptables save 失败，请检查 iptables-openrc！"
[ "$HAS_IPV6" = true ] && { rc-service ip6tables save >/dev/null || die "rc-service ip6tables save 失败，请检查 iptables-openrc！"; }
rc-service iptables restart >/dev/null || die "rc-service iptables restart 失败，请按上面备份恢复并检查！"
[ "$HAS_IPV6" = true ] && { rc-service ip6tables restart >/dev/null || die "rc-service ip6tables restart 失败，请按上面备份恢复并检查！"; }

printf "\n\033[32m✅ 防火墙加固完成！\033[0m\n"
echo "-------------------------------------------"
iptables -L INPUT -n -v
[ "$HAS_IPV6" = true ] && ip6tables -L INPUT -n -v
echo "-------------------------------------------"
