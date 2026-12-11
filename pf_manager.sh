#!/bin/sh
# FreeBSD PF firewall manager.
# Manage TCP/UDP allowed ports and a persistent PF blacklist.

set -u

STATE_FILE="/etc/pf_ports.list"
BLACKLIST_FILE="/etc/pf_blacklist.txt"
PF_CONF="/etc/pf.conf"
PF_CONF_TMP="/etc/pf.conf.tmp.$$"
CRON_PATTERN='pfctl -t blacklist -T expire 86400'
CRON_LINE='0 3 * * * /sbin/pfctl -t blacklist -T expire 86400 >/dev/null 2>&1 && /sbin/pfctl -t blacklist -T show > /etc/pf_blacklist.txt.tmp && mv /etc/pf_blacklist.txt.tmp /etc/pf_blacklist.txt'
RED="$(printf '\033[31m')"
RESET="$(printf '\033[0m')"

if [ "$(id -u)" != "0" ]; then
    echo "错误：必须使用 root 权限运行。"
    exit 1
fi

cleanup() {
    rm -f "$PF_CONF_TMP" "${STATE_FILE}.candidate.$$"
}
trap cleanup EXIT INT TERM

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

confirm() {
    printf "%s [y/N]: " "$1"
    read -r ans || return 1
    case "$ans" in
        y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

cron_expire_installed() {
    crontab -l 2>/dev/null | grep -q "$CRON_PATTERN"
}

# SSH 端口以实际监听为准，配置文件（含 drop-in）只作兜底
get_ssh_ports() {
    ports=""
    if command -v sockstat >/dev/null 2>&1; then
        ports="$(sockstat -46 -l -P tcp 2>/dev/null \
            | awk '$1 ~ /sshd/ { split($6, a, ":"); print a[length(a)] }' \
            | awk 'NF && $0 ~ /^[0-9]+$/' \
            | sort -n -u)"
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
        echo "警告：未探测到 SSH 监听端口，也未在配置文件中找到 Port，按 22 处理。" >&2
        ports="22"
    fi
    printf '%s' "$ports"
}

ensure_base_files() {
    [ -f "$STATE_FILE" ] || : > "$STATE_FILE" || { echo "错误：无法创建 $STATE_FILE。"; exit 1; }
    [ -f "$BLACKLIST_FILE" ] || : > "$BLACKLIST_FILE" || { echo "错误：无法创建 $BLACKLIST_FILE。"; exit 1; }
    chmod 600 "$STATE_FILE" "$BLACKLIST_FILE" 2>/dev/null || true
}

# 规范化指定状态文件（临时文件+mv，失败不截断原文件）
normalize_state_file() {
    file="${1:-$STATE_FILE}"
    tmp="${file}.tmp.$$"
    if ! awk '
        $1 ~ /^(tcp|udp)$/ && $2 ~ /^[0-9]+$/ && $2 >= 1 && $2 <= 65535 {
            print $1, $2
        }
    ' "$file" | sort -u > "$tmp"; then
        rm -f "$tmp"
        echo "错误：规范化状态文件 $file 失败。"
        return 1
    fi
    if ! mv "$tmp" "$file"; then
        rm -f "$tmp"
        echo "错误：写入状态文件 $file 失败。"
        return 1
    fi
    chmod 600 "$file" 2>/dev/null || true
}

# 黑名单同步落盘：先写临时文件，成功才 mv，pfctl 失败不截断原文件
sync_blacklist() {
    tmp="${BLACKLIST_FILE}.tmp.$$"
    if ! pfctl -t blacklist -T show > "$tmp" 2>/dev/null; then
        rm -f "$tmp"
        echo "错误：读取 PF 黑名单失败，$BLACKLIST_FILE 未改动。"
        return 1
    fi
    if ! mv "$tmp" "$BLACKLIST_FILE"; then
        rm -f "$tmp"
        echo "错误：写入 $BLACKLIST_FILE 失败。"
        return 1
    fi
    chmod 600 "$BLACKLIST_FILE" 2>/dev/null || true
}

init_env() {
    if ! grep -q '^pf_enable="YES"' /etc/rc.conf 2>/dev/null; then
        sysrc pf_enable="YES" >/dev/null || echo "警告：sysrc pf_enable 设置失败，开机可能不启用 PF。"
    fi

    ensure_base_files

    if [ ! -s "$STATE_FILE" ]; then
        init_zero
    else
        # 启动自动 apply 前先备份 pf.conf（apply_rules 内完成）
        normalize_state_file "$STATE_FILE" && apply_rules "$STATE_FILE" || \
            echo "错误：启动时应用现有规则失败，请检查 $PF_CONF 与备份文件。"
    fi

    service pf onestatus >/dev/null 2>&1 || service pf start >/dev/null 2>&1 || {
        kldload pf >/dev/null 2>&1 || true
        service pf start >/dev/null 2>&1 || echo "错误：PF 服务启动失败，请手动检查 service pf start。"
    }
}

init_zero() {
    candidate="${STATE_FILE}.candidate.$$"
    active_ports="$(get_ssh_ports)"

    : > "$candidate" || { echo "错误：无法写入临时状态文件。"; return 1; }
    for port in $active_ports; do
        echo "tcp $port" >> "$candidate"
    done

    if apply_rules "$candidate"; then
        echo "已重置端口列表。当前保留 SSH TCP 端口：$(printf '%s' "$active_ports" | tr '\n' ' ')"
    else
        echo "错误：重置端口列表失败，状态文件未改动。"
        return 1
    fi
}

# $1 = 状态文件（候选或正式），SSH 端口规则不带 overload 黑名单
write_rules() {
    state_file="$1"
    ssh_ports="$(get_ssh_ports)"
    cat > "$PF_CONF_TMP" <<EOF
set skip on lo0
set block-policy drop

table <blacklist> persist file "$BLACKLIST_FILE"

scrub in all fragment reassemble

block in quick from <blacklist> to any
block in all

pass out all keep state
pass in quick inet proto icmp all icmp-type { echoreq, unreach, timex } keep state
pass in quick inet6 proto icmp6 all icmp6-type { 2, 128, 133, 134, 135, 136, 137 } keep state
EOF
    [ $? -eq 0 ] || return 1

    while read -r proto port; do
        [ -n "$proto" ] || continue
        [ -n "$port" ] || continue

        is_ssh=false
        for sp in $ssh_ports; do
            [ "$port" = "$sp" ] && [ "$proto" = "tcp" ] && is_ssh=true
        done

        case "$proto" in
            tcp)
                if [ "$is_ssh" = true ]; then
                    # SSH 端口不带 overload，避免误封自己；仅限并发连接数
                    echo "pass in quick proto tcp from any to any port $port flags S/SA keep state (max-src-conn 80)" >> "$PF_CONF_TMP" || return 1
                else
                    echo "pass in quick proto tcp from any to any port $port flags S/SA keep state (max-src-conn 80, max-src-conn-rate 30/10, overload <blacklist> flush global)" >> "$PF_CONF_TMP" || return 1
                fi
                ;;
            udp)
                echo "pass in quick proto udp from any to any port $port keep state (max-src-states 80)" >> "$PF_CONF_TMP" || return 1
                ;;
        esac
    done < "$state_file"
}

# $1 = 候选状态文件；apply 成功后才落正式状态文件
apply_rules() {
    candidate="${1:-$STATE_FILE}"
    normalize_state_file "$candidate" || return 1
    write_rules "$candidate" || { echo "错误：生成 PF 规则失败，未改动 $PF_CONF。"; return 1; }

    if ! pfctl -nf "$PF_CONF_TMP"; then
        echo "规则语法检查失败，未覆盖当前 $PF_CONF，状态文件未改动。"
        return 1
    fi

    # 覆盖 pf.conf 前备份（带时间戳）
    backup=""
    if [ -f "$PF_CONF" ]; then
        backup="${PF_CONF}.bak-$(date +%Y%m%d%H%M%S)"
        if ! cp "$PF_CONF" "$backup"; then
            echo "错误：备份 $PF_CONF 失败，已中止，未改动任何规则。"
            return 1
        fi
        echo "已备份 $PF_CONF 到 $backup，恢复命令：cp $backup $PF_CONF && pfctl -f $PF_CONF"
    fi

    if ! cp "$PF_CONF_TMP" "${PF_CONF}.tmp.$$" || ! mv "${PF_CONF}.tmp.$$" "$PF_CONF"; then
        rm -f "${PF_CONF}.tmp.$$"
        echo "错误：写入 $PF_CONF 失败，状态文件未改动。"
        return 1
    fi
    if ! pfctl -f "$PF_CONF"; then
        echo "错误：pfctl 加载新规则失败，正在恢复备份配置。"
        if [ -n "$backup" ] && cp "$backup" "$PF_CONF"; then
            pfctl -f "$PF_CONF" >/dev/null 2>&1 || echo "警告：恢复备份后 pfctl 加载仍失败，请手动检查。"
        fi
        echo "状态文件未改动。"
        return 1
    fi

    # apply 成功后才落正式状态文件
    if [ "$candidate" != "$STATE_FILE" ]; then
        if ! mv "$candidate" "$STATE_FILE"; then
            echo "错误：规则已生效，但状态文件 $STATE_FILE 写入失败，重启后可能恢复旧端口列表！"
            return 1
        fi
        chmod 600 "$STATE_FILE" 2>/dev/null || true
    fi
    echo "规则已通过语法检查并生效。"
}

view_rules() {
    echo "--- 当前 PF 规则 ---"
    pfctl -sr || echo "错误：读取 PF 规则失败（PF 可能未启用）。"
}

view_ports() {
    echo "--- 当前开放端口 ---"
    if [ -s "$STATE_FILE" ]; then
        cat "$STATE_FILE"
    else
        echo "(空)"
    fi
}

open_port() {
    printf "请输入要开放的端口号 (1-65535): "
    read -r port || return 1

    if ! is_port "$port"; then
        echo "错误：端口号无效。"
        return 1
    fi

    echo "请选择协议："
    echo "1. TCP"
    echo "2. UDP"
    echo "3. TCP 和 UDP"
    printf "输入选项 [1-3]: "
    read -r proto_opt || return 1

    candidate="${STATE_FILE}.candidate.$$"
    cp "$STATE_FILE" "$candidate" || { echo "错误：无法复制状态文件。"; return 1; }
    case "$proto_opt" in
        1) echo "tcp $port" >> "$candidate" ;;
        2) echo "udp $port" >> "$candidate" ;;
        3)
            echo "tcp $port" >> "$candidate"
            echo "udp $port" >> "$candidate"
            ;;
        *)
            rm -f "$candidate"
            echo "错误：无效选项。"
            return 1
            ;;
    esac

    apply_rules "$candidate" || { rm -f "$candidate"; return 1; }
}

delete_port() {
    printf "请输入要关闭的端口号: "
    read -r port || return 1

    if ! is_port "$port"; then
        echo "错误：端口号无效。"
        return 1
    fi

    ssh_ports="$(get_ssh_ports)"
    for sp in $ssh_ports; do
        if [ "$port" = "$sp" ]; then
            printf "%s警告：%s 是当前 SSH 端口，关闭后将无法再 SSH 登录！%s\n" "$RED" "$port" "$RESET"
            confirm "确认关闭 SSH 端口吗？" || { echo "已取消。"; return 0; }
        fi
    done

    candidate="${STATE_FILE}.candidate.$$"
    if ! awk -v port="$port" '$2 != port { print }' "$STATE_FILE" > "$candidate"; then
        rm -f "$candidate"
        echo "错误：生成新端口列表失败，状态文件未改动。"
        return 1
    fi

    apply_rules "$candidate" || { rm -f "$candidate"; return 1; }
}

view_blacklist() {
    echo "--- 当前黑名单 ---"
    sync_blacklist || return 1
    if [ -s "$BLACKLIST_FILE" ]; then
        cat "$BLACKLIST_FILE"
    else
        echo "(空)"
    fi
}

ban_ip() {
    printf "请输入要封禁的 IP 或 CIDR: "
    read -r ip || return 1

    if ! is_ip_or_cidr "$ip"; then
        echo "错误：IP 或 CIDR 格式无效（/0 不允许）。"
        return 1
    fi
    if covers_ssh_source "$ip"; then
        echo "错误：该地址覆盖当前 SSH 来源 IP，封禁会导致自己掉线，已拒绝。"
        return 1
    fi

    if ! pfctl -t blacklist -T add "$ip" >/dev/null; then
        echo "错误：封禁 $ip 失败（PF 可能未启用或地址无效），黑名单文件未改动。"
        return 1
    fi
    pfctl -k "$ip" >/dev/null 2>&1 || true
    sync_blacklist || return 1
    echo "已封禁并同步保存：$ip"
}

unban_ip() {
    printf "请输入要解封的 IP 或 CIDR: "
    read -r ip || return 1

    if ! is_ip_or_cidr "$ip"; then
        echo "错误：IP 或 CIDR 格式无效（/0 不允许）。"
        return 1
    fi

    if ! pfctl -t blacklist -T delete "$ip" >/dev/null 2>&1; then
        echo "警告：解封 $ip 未成功（可能本就不在黑名单中）。"
    fi
    sync_blacklist || return 1
    echo "已解封并同步保存：$ip"
}

expire_blacklist() {
    printf "请输入释放时间，单位秒，默认 86400: "
    read -r seconds || return 1
    [ -n "$seconds" ] || seconds="86400"

    case "$seconds" in
        ''|*[!0-9]*)
            echo "错误：时间必须是数字。"
            return 1
            ;;
    esac

    if ! pfctl -t blacklist -T expire "$seconds" >/dev/null; then
        echo "错误：释放过期黑名单失败，黑名单文件未改动。"
        return 1
    fi
    sync_blacklist || return 1
    echo "已释放 $seconds 秒内未活动的黑名单地址，并同步保存。"
}

install_cron_expire() {
    tmp="/tmp/pf-cron.$$"
    crontab -l 2>/dev/null | grep -v "$CRON_PATTERN" > "$tmp"
    echo "$CRON_LINE" >> "$tmp"
    if crontab "$tmp"; then
        rm -f "$tmp"
        echo "已安装每日 03:00 自动释放 24 小时未活动黑名单的定时任务。"
        echo "当前写入的任务是："
        echo "$CRON_LINE"
        echo "你可以运行下面的命令复查："
        echo "crontab -l | grep 'pfctl -t blacklist'"
    else
        rm -f "$tmp"
        echo "安装 crontab 失败，请手动执行 crontab -e 检查。"
        return 1
    fi
}

remove_cron_expire() {
    if ! cron_expire_installed; then
        echo "每日自动释放黑名单任务当前未安装。"
        return 0
    fi

    if ! confirm "确认移除每日自动释放黑名单任务吗？"; then
        echo "已取消。"
        return 0
    fi

    tmp="/tmp/pf-cron.$$"
    crontab -l 2>/dev/null | grep -v "$CRON_PATTERN" > "$tmp"
    if crontab "$tmp"; then
        rm -f "$tmp"
        echo "已移除每日自动释放黑名单任务。"
        echo "你可以运行下面的命令复查，正常情况下不会再输出任务："
        echo "crontab -l | grep 'pfctl -t blacklist'"
    else
        rm -f "$tmp"
        echo "移除 crontab 任务失败，请手动执行 crontab -e 检查。"
        return 1
    fi
}

init_env

while :; do
    echo ""
    echo "=== PF 防火墙管理菜单 ==="
    echo "1. 查看当前生效规则"
    echo "2. 查看已开放端口"
    echo "3. 开放新端口"
    echo "4. 删除端口"
    echo "5. 重置端口列表，仅保留当前 SSH 端口"
    echo "6. 查看黑名单"
    echo "7. 手动封禁 IP"
    echo "8. 解封 IP"
    echo "9. 释放过期黑名单"
    if cron_expire_installed; then
        printf "10. 安装每日自动释放黑名单任务 %s[已安装]%s\n" "$RED" "$RESET"
    else
        echo "10. 安装每日自动释放黑名单任务"
    fi
    echo "11. 移除每日自动释放黑名单任务"
    echo "0. 退出"
    printf "请选择操作 [0-11]: "
    read -r choice || exit 0

    case "$choice" in
        1) view_rules ;;
        2) view_ports ;;
        3) open_port ;;
        4) delete_port ;;
        5)
            ssh_ports="$(get_ssh_ports)"
            echo "将保留的 SSH TCP 端口：$(printf '%s' "$ssh_ports" | tr '\n' ' ')"
            if confirm "确认重置端口列表并仅保留当前 SSH 端口吗？"; then
                init_zero
            fi
            ;;
        6) view_blacklist ;;
        7) ban_ip ;;
        8) unban_ip ;;
        9) expire_blacklist ;;
        10) install_cron_expire ;;
        11) remove_cron_expire ;;
        0) exit 0 ;;
        *) echo "无效选项。" ;;
    esac
done
