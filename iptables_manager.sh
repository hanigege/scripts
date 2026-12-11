#!/bin/bash

# ==========================================================
# 脚本名称：高级防火墙管理工具 (Debian/Ubuntu 专属自适应版 V4.1)
# 核心升级：基于软件和内核模块的深度智能检测，消除冗余规则
# ==========================================================

gl_lv='\033[32m'
gl_huang='\033[33m'
gl_hong='\033[31m'
gl_bai='\033[0m'

root_use() {
    [ "$EUID" -ne 0 ] && echo -e "${gl_huang}提示: ${gl_bai}需 root 权限运行！" && exit 1
}

confirm() {
    local ans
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
    local target="$1" addr prefix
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
    local src target addr prefix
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

check_deps() {
    if ! dpkg -l 2>/dev/null | grep -qw iptables-persistent; then
        echo -e "${gl_huang}检测到未安装持久化组件，正在自动安装...${gl_bai}"
        if ! apt-get update || ! DEBIAN_FRONTEND=noninteractive apt-get install -y iptables iptables-persistent netfilter-persistent; then
            echo -e "${gl_hong}错误：依赖安装失败，请手动安装 iptables-persistent 后重试。${gl_bai}"
            exit 1
        fi
        echo -e "${gl_lv}依赖安装完成！${gl_bai}"
        sleep 1
    fi
}

root_use
check_deps

# 只要 ip6tables 存在就下发 v6 策略，不依赖当前有无全局 v6 地址
if command -v ip6tables >/dev/null 2>&1; then
    CMDS="iptables ip6tables"
    HAS_IPV6=true
else
    CMDS="iptables"
    HAS_IPV6=false
    echo -e "${gl_huang}警告：未检测到 ip6tables，IPv6 将不受保护！${gl_bai}"
fi

save_rules() {
    echo -e "${gl_huang}正在持久化规则...${gl_bai}"
    mkdir -p /etc/iptables || { echo -e "${gl_hong}错误：无法创建 /etc/iptables，规则未保存。${gl_bai}"; return 1; }
    if command -v netfilter-persistent >/dev/null 2>&1 && netfilter-persistent save >/dev/null 2>&1; then
        echo -e "${gl_lv}规则保存成功。${gl_bai}"
        return 0
    fi
    # 兜底：手动保存，临时文件+mv 防截断
    if ! iptables-save > /etc/iptables/rules.v4.tmp.$$ || ! mv /etc/iptables/rules.v4.tmp.$$ /etc/iptables/rules.v4; then
        rm -f /etc/iptables/rules.v4.tmp.$$
        echo -e "${gl_hong}错误：保存 IPv4 规则失败，当前内存规则重启后不保留！${gl_bai}"
        return 1
    fi
    if [ "$HAS_IPV6" == true ]; then
        if ! ip6tables-save > /etc/iptables/rules.v6.tmp.$$ || ! mv /etc/iptables/rules.v6.tmp.$$ /etc/iptables/rules.v6; then
            rm -f /etc/iptables/rules.v6.tmp.$$
            echo -e "${gl_hong}错误：保存 IPv6 规则失败，当前内存规则重启后不保留！${gl_bai}"
            return 1
        fi
    fi
    echo -e "${gl_lv}规则保存成功。${gl_bai}"
}

# 加固/全开前全量备份并打印恢复命令，备份失败返回非 0
backup_rules() {
    local ts cmd backup
    ts="$(date +%Y%m%d%H%M%S)"
    mkdir -p /etc/iptables || return 1
    for cmd in $CMDS; do
        backup="/etc/iptables/backup-${cmd}-${ts}"
        if ! "${cmd}-save" > "${backup}.tmp.$$" || ! mv "${backup}.tmp.$$" "$backup"; then
            rm -f "${backup}.tmp.$$"
            echo -e "${gl_hong}错误：备份当前 $cmd 规则失败，已中止操作。${gl_bai}"
            return 1
        fi
        echo -e "${gl_huang}已备份 $cmd 规则到 $backup，恢复命令：${cmd}-restore < $backup${gl_bai}"
    done
}

# SSH 端口以实际监听为准，配置文件（含 drop-in）只作兜底
get_ssh_ports() {
    local ports="" f p
    if command -v ss >/dev/null 2>&1; then
        ports="$(ss -H -ltnp 2>/dev/null | awk '/sshd/ { split($4, a, ":"); print a[length(a)] }' | awk 'NF && $0 ~ /^[0-9]+$/' | sort -n -u)"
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
    if [ -z "$ports" ]; then
        echo -e "${gl_huang}警告：未探测到 SSH 监听端口，也未在配置文件中找到 Port，按 22 处理。${gl_bai}" >&2
        ports="22"
    fi
    printf '%s' "$ports"
}

view_rules() {
    local cmd dummy
    for cmd in $CMDS; do
        echo -e "\n${gl_lv}=== $cmd filter 表状态 ===${gl_bai}"
        $cmd -L INPUT -n -v --line-numbers
        echo -e "${gl_huang}--- FORWARD 转发状态 ---${gl_bai}"
        $cmd -L FORWARD -n -v --line-numbers
        echo -e "${gl_huang}--- MSS 钳制状态 (mangle 表) ---${gl_bai}"
        $cmd -t mangle -L FORWARD -n -v --line-numbers
    done
    read -r -p "按回车继续..." dummy || true
}

allow_port_flexible() {
    local port p_choice protos cmd proto
    read -r -p "请输入要放行的端口号: " port || return 1
    [ -z "$port" ] && return 1
    if ! is_port "$port"; then
        echo -e "${gl_hong}错误：端口号无效。${gl_bai}"
        return 1
    fi
    echo -e "1. TCP  2. UDP  3. 同时放行"
    read -r -p "选择 (1-3): " p_choice || return 1
    case $p_choice in
        1) protos="tcp" ;;
        2) protos="udp" ;;
        3) protos="tcp udp" ;;
        *) echo -e "${gl_hong}错误：无效选项。${gl_bai}"; return 1 ;;
    esac

    # 追加到链尾：黑名单 DROP 在链首，顺序上在其后；逐条复核，失败不保存
    for cmd in $CMDS; do
        for proto in $protos; do
            if $cmd -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null; then
                echo -e "${gl_huang}$cmd $proto/$port 已放行，跳过。${gl_bai}"
                continue
            fi
            if ! $cmd -A INPUT -p "$proto" --dport "$port" -j ACCEPT; then
                echo -e "${gl_hong}错误：$cmd 放行 $proto/$port 失败，未保存。${gl_bai}"
                return 1
            fi
            if ! $cmd -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null; then
                echo -e "${gl_hong}错误：$cmd 放行 $proto/$port 后复核未找到规则，未保存。${gl_bai}"
                return 1
            fi
        done
    done
    save_rules
}

block_ip() {
    local tip cmd
    read -r -p "输入要屏蔽的 IP 或 CIDR: " tip || return 1
    [ -z "$tip" ] && return 1
    if ! is_ip_or_cidr "$tip"; then
        echo -e "${gl_hong}错误：IP 或 CIDR 格式无效（/0 不允许）。${gl_bai}"
        return 1
    fi
    if covers_ssh_source "$tip"; then
        echo -e "${gl_hong}错误：该地址覆盖当前 SSH 来源 IP，屏蔽会导致自己掉线，已拒绝。${gl_bai}"
        return 1
    fi
    case "$tip" in
        *:*)
            if [ "$HAS_IPV6" != true ]; then
                echo -e "${gl_hong}未检测到 ip6tables，无法添加 IPv6 规则。${gl_bai}"
                return 1
            fi
            cmd="ip6tables"
            ;;
        *)
            cmd="iptables"
            ;;
    esac
    if $cmd -C INPUT -s "$tip" -j DROP 2>/dev/null; then
        echo -e "${gl_huang}该地址已被屏蔽，跳过。${gl_bai}"
        return 0
    fi
    if ! $cmd -I INPUT 1 -s "$tip" -j DROP; then
        echo -e "${gl_hong}错误：屏蔽 $tip 失败，未保存。${gl_bai}"
        return 1
    fi
    if ! $cmd -C INPUT -s "$tip" -j DROP 2>/dev/null; then
        echo -e "${gl_hong}错误：屏蔽 $tip 后复核未找到规则，未保存。${gl_bai}"
        return 1
    fi
    save_rules
}

delete_rule() {
    local p_choice num spec ssh_ports p critical
    local cmd="iptables"
    echo -e "1. IPv4 (iptables)"
    [ "$HAS_IPV6" == true ] && echo "2. IPv6 (ip6tables)"
    read -r -p "选择协议: " p_choice || return 1
    if [ "$p_choice" == "2" ] && [ "$HAS_IPV6" == true ]; then
        cmd="ip6tables"
    elif [ "$p_choice" == "2" ]; then
        echo -e "${gl_hong}未检测到 ip6tables。${gl_bai}"
        return 1
    fi
    $cmd -L INPUT -n --line-numbers
    read -r -p "输入要删除的 filter/INPUT 规则编号: " num || return 1
    case "$num" in
        ''|*[!0-9]*)
            echo -e "${gl_hong}错误：编号无效。${gl_bai}"
            return 1
            ;;
    esac
    spec="$($cmd -S INPUT 2>/dev/null | sed -n "$((num + 1))p")"
    if [ -z "$spec" ]; then
        echo -e "${gl_hong}错误：编号 $num 不存在。${gl_bai}"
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
    if [ "$critical" == true ]; then
        echo -e "${gl_huang}警告：将删除关键规则：$spec${gl_bai}"
        confirm "确认删除吗？可能导致 SSH 掉线" || { echo "已取消。"; return 0; }
    fi
    if ! $cmd -D INPUT "$num"; then
        echo -e "${gl_hong}错误：删除规则 $num 失败，未保存。${gl_bai}"
        return 1
    fi
    save_rules
}

close_all_but_ssh() {
    local ssh_ports cmd type
    ssh_ports="$(get_ssh_ports)"
    echo -e "${gl_huang}即将执行自适应深度加固，仅保留当前 SSH TCP 端口：$(printf '%s' "$ssh_ports" | tr '\n' ' ')${gl_bai}"
    if ! confirm "确认继续吗？"; then
        echo "已取消。"
        return 0
    fi
    backup_rules || return 1
    echo -e "${gl_huang}开始执行自适应深度加固...${gl_bai}"

    sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
    [ "$HAS_IPV6" == true ] && sysctl -w net.ipv6.conf.all.forwarding=1 >/dev/null 2>&1 || true

    for cmd in $CMDS; do
        $cmd -P INPUT ACCEPT || { echo -e "${gl_hong}错误：$cmd 设置 INPUT 策略失败，已中止，请按备份恢复。${gl_bai}"; return 1; }
        $cmd -P FORWARD ACCEPT || true

        $cmd -L INPUT --line-numbers | grep -vE "ts-|DOCKER" | awk '/^[0-9]/ {print $1}' | sort -nr | xargs -r -I{} $cmd -D INPUT {} 2>/dev/null
        $cmd -F FORWARD || true

        $cmd -A INPUT -m state --state RELATED,ESTABLISHED -j ACCEPT || { echo -e "${gl_hong}错误：$cmd 添加已建立连接规则失败，已中止，请按备份恢复。${gl_bai}"; return 1; }
        $cmd -A INPUT -i lo -j ACCEPT || { echo -e "${gl_hong}错误：$cmd 添加回环规则失败，已中止，请按备份恢复。${gl_bai}"; return 1; }

        if $cmd -L ts-input >/dev/null 2>&1; then
            $cmd -D INPUT -j ts-input 2>/dev/null || true
            $cmd -A INPUT -j ts-input 2>/dev/null || true
        fi

        for p in $ssh_ports; do
            $cmd -A INPUT -p tcp --dport "$p" -j ACCEPT || { echo -e "${gl_hong}错误：$cmd 放行 SSH 端口 $p 失败，已中止，请按备份恢复。${gl_bai}"; return 1; }
        done

        # 规范 ICMP
        if [ "$cmd" == "iptables" ]; then
            $cmd -A INPUT -p icmp --icmp-type echo-request -m limit --limit 1/s --limit-burst 5 -j ACCEPT 2>/dev/null || true
            $cmd -A INPUT -p icmp --icmp-type 3 -j ACCEPT 2>/dev/null || true
            $cmd -A INPUT -p icmp --icmp-type 11 -j ACCEPT 2>/dev/null || true
            $cmd -A INPUT -p icmp -j DROP 2>/dev/null || true
        else
            for type in 2 133 134 135 136 137; do
                $cmd -A INPUT -p ipv6-icmp --icmpv6-type $type -j ACCEPT 2>/dev/null || true
            done
            $cmd -A INPUT -p ipv6-icmp --icmpv6-type echo-request -m limit --limit 1/s --limit-burst 5 -j ACCEPT 2>/dev/null || true
            $cmd -A INPUT -p ipv6-icmp -j DROP 2>/dev/null || true
        fi

        if $cmd -L ts-forward >/dev/null 2>&1; then
            $cmd -D FORWARD -j ts-forward 2>/dev/null || true
            $cmd -I FORWARD 1 -j ts-forward 2>/dev/null || true
        fi

        # 核心优化：智能环境检测 (检测软件安装状态而非网卡状态)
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

        $cmd -A FORWARD -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || true

        $cmd -P INPUT DROP || { echo -e "${gl_hong}错误：$cmd 设置 INPUT DROP 失败，请按备份恢复。${gl_bai}"; return 1; }
        $cmd -P FORWARD DROP || { echo -e "${gl_hong}错误：$cmd 设置 FORWARD DROP 失败，请按备份恢复。${gl_bai}"; return 1; }

        # 双栈 MSS 钳制
        $cmd -t mangle -F FORWARD 2>/dev/null || true
        $cmd -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu 2>/dev/null || true
    done

    save_rules || return 1
    echo -e "${gl_lv}深度加固及 MSS 网络优化完成！冗余规则已清理。${gl_bai}"
    sleep 2
}

open_all_ports() {
    local ssh_ports cmd failed=false
    ssh_ports="$(get_ssh_ports)"
    echo -e "${gl_huang}即将紧急恢复全开（当前 SSH TCP 端口：$(printf '%s' "$ssh_ports" | tr '\n' ' ')，全开后所有端口均开放）。${gl_bai}"
    if ! confirm "确认重置所有策略为全开放吗？"; then
        echo "已取消。"
        return 0
    fi
    backup_rules || return 1
    for cmd in iptables ip6tables; do
        command -v $cmd >/dev/null 2>&1 || continue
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
    if [ "$failed" == true ]; then
        echo -e "${gl_hong}错误：全开放重置有命令失败，未保存，请检查并按备份恢复。${gl_bai}"
        return 1
    fi
    save_rules || return 1
    echo -e "${gl_lv}防火墙已重置全开模式，MSS 钳制已清除。${gl_bai}"
    sleep 2
}

iptables_panel() {
    local choice
    while true; do
        clear
        echo -e "${gl_lv}===========================================${gl_bai}"
        echo -e "    高级防火墙管理 (Debian/Ubuntu 自适应版 V4.1)    "
        echo -e "    当前 IPv6 状态: \c"
        if [ "$HAS_IPV6" == true ]; then echo -e "${gl_lv}已启用${gl_bai}"; else echo -e "${gl_huang}未启用${gl_bai}"; fi
        echo -e "${gl_lv}===========================================${gl_bai}"
        echo " 1. 查看规则 (含 MSS 钳制状态)"
        echo " 2. 放行端口"
        echo " 3. 屏蔽地址"
        echo " 4. 删除规则"
        echo -e " 5. ${gl_hong}执行深度加固 (智能检测环境，拒绝冗余规则)${gl_bai}"
        echo -e " 6. ${gl_huang}紧急恢复全开 (重置所有策略)${gl_bai}"
        echo " 7. 手动持久化保存"
        echo " 0. 退出脚本"
        echo "-------------------------------------------"
        read -r -p "请选择: " choice || exit 0
        case $choice in
            1) view_rules ;;
            2) allow_port_flexible ;;
            3) block_ip ;;
            4) delete_rule ;;
            5) close_all_but_ssh ;;
            6) open_all_ports ;;
            7) save_rules; sleep 2 ;;
            0) exit 0 ;;
            *) echo "无效选择"; sleep 1 ;;
        esac
    done
}

iptables_panel
