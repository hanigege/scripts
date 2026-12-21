#!/bin/sh
# FreeBSD PF 防火墙交互式管理脚本（日常使用版）
#
# 设计要点：
# - 查看类操作只读，不改任何规则；只有变更类操作才 apply。
# - 规则放在 anchor "pf_manager" 里（/etc/pf_manager.conf），主 /etc/pf.conf
#   只插入一小段带标记的 anchor 引用，不冲掉机器上原有的 NAT/rdr、
#   fail2ban anchor、jail 等规则。注意：主 pf.conf 里排在 anchor 引用之前
#   且带 quick 的 pass 规则仍可能绕过黑名单，接管时脚本会提醒检查顺序。
# - 可能锁死自己的变更（首次接管、关闭端口、重置）带定时自动回滚：
#   apply 后 120 秒内必须在本会话确认保留，否则自动恢复变更前配置。
#   开放端口、封/解封 IP 不会锁死自己，不走回滚确认，日常用不啰嗦。
# - SSH 监听端口每次生成规则时强制并入放行（不带 overload），
#   sshd 换端口也不会把自己关在门外；SSH 端口不能用本脚本关闭。
# - 开放端口只限速不自动封 IP：超额新连接直接丢弃、稍后重试即通，
#   绝不把来源 IP 写进黑名单。代理/网关类服务同出口 IP 连接突发
#   （测速、重启重连）曾被 overload 误封整 IP 24 小时（2026-12-21
#   实锤），故 overload 封禁整段移除；黑名单只装手动封禁。
#
# 状态文件 /etc/pf_ports.list，每行：协议 端口或端口段 [来源IP/CIDR]
#   例：tcp 443
#       udp 20000-20100
#       tcp 8443 203.0.113.0/24
# 黑名单文件 /etc/pf_blacklist.txt（anchor 内 table <blacklist> 的持久化副本）
# 白名单文件 /etc/pf_whitelist.txt：表内 IP 的 SSH 流量在黑名单之前放行，
# 同时写入 fail2ban ignoreip，手动封禁/fail2ban 都不会误封。
# fail2ban（菜单 13）：保护 SSH，封禁走 pf anchor f2b/*（与手动黑名单分开，
# 互不打架）；阈值存 /etc/pf_fail2ban.conf，生成 jail.local。
#
# 已在 FreeBSD 15.0/15.1 真机全菜单实测（2026-12-19，232 主机，含 fail2ban）。

set -u

STATE_FILE="/etc/pf_ports.list"
BLACKLIST_FILE="/etc/pf_blacklist.txt"
WHITELIST_FILE="/etc/pf_whitelist.txt"
F2B_SETTINGS="/etc/pf_fail2ban.conf"
F2B_SERVICES="/etc/pf_fail2ban_services.conf"
F2B_SSHD_OFF="/etc/pf_fail2ban_sshd_off"
F2B_JAIL="/usr/local/etc/fail2ban/jail.local"
F2B_MARK_BEGIN="# >>> pf_manager fail2ban anchor >>>"
F2B_MARK_END="# <<< pf_manager fail2ban anchor <<<"
PF_CONF="/etc/pf.conf"
ANCHOR_NAME="pf_manager"
ANCHOR_FILE="/etc/pf_manager.conf"
ANCHOR_TMP="/etc/pf_manager.conf.tmp.$$"
MARK_BEGIN="# >>> pf_manager managed anchor >>>"
MARK_END="# <<< pf_manager managed anchor <<<"
ROLLBACK_SECONDS=120
ROLLBACK_PID_FILE="/var/run/pf_manager.rollback.pid"
ROLLBACK_FLAG="/var/run/pf_manager.rollback.done"
CRON_PATTERN='pf_manager-blacklist-sync'
# cron 只做黑名单落盘同步，不再自动过期：黑名单已是手动专用，
# 手动封禁不该 24 小时后被悄悄释放（释放走菜单 7/8）。
CRON_LINE="*/10 * * * * /sbin/pfctl -a $ANCHOR_NAME -t blacklist -T show > /etc/pf_blacklist.txt.tmp && mv /etc/pf_blacklist.txt.tmp /etc/pf_blacklist.txt # pf_manager-blacklist-sync"
RED="$(printf '\033[31m')"
GREEN="$(printf '\033[32m')"
RESET="$(printf '\033[0m')"

if [ "$(id -u)" != "0" ]; then
    echo "错误：必须使用 root 权限运行。"
    exit 1
fi

cleanup() {
    rm -f "$ANCHOR_TMP" "${STATE_FILE}.candidate.$$"
}
trap cleanup EXIT INT TERM

# ---------- 基础校验 ----------

is_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# 端口或端口段，如 443 或 8000-8010
is_port_spec() {
    case "$1" in
        *-*)
            lo="${1%%-*}"
            hi="${1#*-}"
            is_port "$lo" && is_port "$hi" && [ "$lo" -lt "$hi" ]
            ;;
        *)
            is_port "$1"
            ;;
    esac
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

# 目标是否覆盖当前 SSH 来源 IP（IPv6 先展开成 8 组再比，压缩/展开写法都认）
covers_ssh_source() {
    src="$(printf '%s' "${SSH_CONNECTION:-}" | awk '{print $1}')"
    [ -n "$src" ] || return 1
    target="$1"
    addr="${target%%/*}"
    prefix=""
    case "$target" in
        */*) prefix="${target#*/}" ;;
    esac
    case "$addr" in
        *:*)
            case "$src" in *:*) ;; *) return 1 ;; esac
            [ -n "$prefix" ] || prefix=128
            # 手工十六进制转换+移位比较，不依赖 gawk 的 strtonum/and 扩展
            awk -v net="$addr" -v ip="$src" -v p="$prefix" '
                function hexval(s,   v, i, c) {
                    v = 0
                    for (i = 1; i <= length(s); i++) {
                        c = substr(s, i, 1)
                        v = v * 16 + (index("0123456789abcdef", tolower(c)) - 1)
                    }
                    return v
                }
                function expand(s, out,   n, parts, i, zeros, idx) {
                    n = split(s, parts, ":")
                    zeros = 8
                    for (i = 1; i <= n; i++) if (parts[i] != "") zeros--
                    idx = 1
                    for (i = 1; i <= n; i++) {
                        if (parts[i] == "") {
                            while (zeros-- > 0) out[idx++] = 0
                        } else {
                            out[idx++] = hexval(parts[i])
                        }
                    }
                    return idx - 1
                }
                BEGIN {
                    if (expand(net, a) != 8 || expand(ip, b) != 8) exit 1
                    full = int(p / 16); rem = p % 16
                    for (i = 1; i <= full; i++) if (a[i] != b[i]) exit 1
                    if (rem > 0) {
                        shift = 2 ^ (16 - rem)
                        if (int(a[full + 1] / shift) != int(b[full + 1] / shift)) exit 1
                    }
                    exit 0
                }'
            ;;
        *)
            case "$src" in *:*) return 1 ;; esac
            [ -n "$prefix" ] || prefix=32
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

# ---------- 环境探测（只读） ----------

# SSH 端口以实际监听为准，配置文件（含 drop-in）只作兜底
get_ssh_ports() {
    ports=""
    if command -v sockstat >/dev/null 2>&1; then
        ports="$(sockstat -46 -l -P tcp 2>/dev/null \
            | awk '$2 ~ /sshd/ { split($6, a, ":"); print a[length(a)] }' \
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

# 新装 FreeBSD 上 pf 内核模块默认未加载，pfctl 连语法检查都会报
# "Failed to open netlink"；变更前先确保模块在位
ensure_pf_module() {
    [ -e /dev/pf ] && return 0
    kldload pf 2>/dev/null && [ -e /dev/pf ] && return 0
    echo "错误：pf 内核模块未加载且 kldload pf 失败，请手动检查。"
    return 1
}

pf_is_enabled() {
    pfctl -si 2>/dev/null | head -n 1 | grep -qi 'Status: Enabled'
}

is_managed() {
    [ -f "$PF_CONF" ] && grep -qF "$MARK_BEGIN" "$PF_CONF"
}

cron_installed() {
    crontab -l 2>/dev/null | grep -q "$CRON_PATTERN"
}

ensure_base_files() {
    [ -f "$STATE_FILE" ] || : > "$STATE_FILE" || { echo "错误：无法创建 $STATE_FILE。"; return 1; }
    [ -f "$BLACKLIST_FILE" ] || : > "$BLACKLIST_FILE" || { echo "错误：无法创建 $BLACKLIST_FILE。"; return 1; }
    [ -f "$WHITELIST_FILE" ] || : > "$WHITELIST_FILE" || { echo "错误：无法创建 $WHITELIST_FILE。"; return 1; }
    chmod 600 "$STATE_FILE" "$BLACKLIST_FILE" "$WHITELIST_FILE" 2>/dev/null || true
}

# ---------- 状态文件 ----------

# 规范化状态文件：协议 端口/段 [来源]，临时文件+mv，失败不截断原文件
normalize_state_file() {
    file="${1:-$STATE_FILE}"
    tmp="${file}.tmp.$$"
    if ! awk '
        $1 ~ /^(tcp|udp)$/ && NF <= 3 {
            spec = $2
            if (spec ~ /^[0-9]+$/) {
                if (spec < 1 || spec > 65535) next
            } else if (spec ~ /^[0-9]+-[0-9]+$/) {
                split(spec, r, "-")
                if (r[1] < 1 || r[2] > 65535 || r[1] >= r[2]) next
            } else next
            print $1, spec, $3
        }
    ' "$file" | sed 's/[[:space:]]*$//' | sort -u > "$tmp"; then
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

# 黑名单内核表同步落盘（变更后调用；查看时不写文件）
sync_blacklist() {
    tmp="${BLACKLIST_FILE}.tmp.$$"
    if ! pfctl -a "$ANCHOR_NAME" -t blacklist -T show > "$tmp" 2>/dev/null; then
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

# ---------- 规则生成与 apply ----------

# 生成 anchor 规则到 $ANCHOR_TMP。$1 = 状态文件
# SSH 监听端口强制并入（不带 overload）；状态文件里与 SSH 同端口的 tcp 行去重
write_anchor_rules() {
    state_file="$1"
    ssh_ports="$(get_ssh_ports)"
    {
        echo "# 由 pf_manager.sh 生成，请勿手改（改端口请用脚本菜单）"
        echo "table <blacklist> persist file \"$BLACKLIST_FILE\""
        echo "table <whitelist> persist file \"$WHITELIST_FILE\""
        echo "pass in quick on lo0 all"
        for sp in $ssh_ports; do
            echo "# 白名单 SSH 在黑名单之前放行，防误封自己"
            echo "pass in quick proto tcp from <whitelist> to any port $sp flags S/SA keep state"
        done
        echo "block in log quick from <blacklist> to any"
        echo "block in log all"
        echo "pass out all keep state"
        echo "pass in quick inet proto icmp all icmp-type { echoreq, unreach, timex } keep state"
        echo "pass in quick inet6 proto icmp6 all icmp6-type { 1, 2, 3, 4, 128, 133, 134, 135, 136, 137 } keep state"
        for sp in $ssh_ports; do
            echo "# SSH 端口（自动保留，不带 overload 防误封自己）"
            echo "pass in quick proto tcp from any to any port $sp flags S/SA keep state (max-src-conn 80)"
        done
    } > "$ANCHOR_TMP" || return 1

    while read -r r_proto r_spec r_src; do
        [ -n "$r_proto" ] || continue
        [ -n "$r_spec" ] || continue
        # 与 SSH 同端口的 tcp 行已由上面强制并入，跳过避免重复
        skip=false
        if [ "$r_proto" = "tcp" ]; then
            for sp in $ssh_ports; do
                [ "$r_spec" = "$sp" ] && skip=true
            done
        fi
        [ "$skip" = true ] && continue

        pf_port="$(printf '%s' "$r_spec" | tr '-' ':')"
        from="any"
        [ -n "${r_src:-}" ] && from="$r_src"
        case "$r_proto" in
            tcp)
                # 只限速不封 IP：100/10 秒（网关 mux 常态 1 条连接，测速/重启
                # 突发也就每秒数条，30/10 曾误伤）；超额新连接丢弃重试即通
                echo "pass in quick proto tcp from $from to any port $pf_port flags S/SA keep state (max-src-conn 80, max-src-conn-rate 100/10)" >> "$ANCHOR_TMP" || return 1
                ;;
            udp)
                echo "pass in quick proto udp from $from to any port $pf_port keep state (max-src-states 80)" >> "$ANCHOR_TMP" || return 1
                ;;
        esac
    done < "$state_file"
}

# 备份文件只留最近 10 份
prune_backups() {
    ls -t "${PF_CONF}".bak-* "${ANCHOR_FILE}".bak-* 2>/dev/null | tail -n +11 | while read -r f; do
        rm -f "$f"
    done
}

backup_file() {
    # $1 = 文件；输出备份路径（文件不存在则输出空）
    [ -f "$1" ] || { printf ''; return 0; }
    bak="$1.bak-$(date +%Y%m%d%H%M%S)"
    cp "$1" "$bak" || return 1
    printf '%s' "$bak"
}

# 首次接管：往 /etc/pf.conf 插入 anchor 引用（不动原有规则），设开机启用
takeover() {
    ensure_base_files || return 1
    # 主配置引用了 anchor 文件，先建占位文件，否则 pfctl 验主配置会因
    # anchor 文件不存在而失败（真实规则随后由 apply 写入覆盖）
    [ -f "$ANCHOR_FILE" ] || : > "$ANCHOR_FILE" || return 1
    if ! grep -q '^pf_enable="YES"' /etc/rc.conf 2>/dev/null; then
        sysrc pf_enable="YES" >/dev/null || echo "警告：sysrc pf_enable 设置失败，开机可能不启用 PF。"
    fi
    if [ ! -f "$PF_CONF" ]; then
        cat > "$PF_CONF" <<EOF
set skip on lo0
set block-policy drop
scrub in all fragment reassemble
$MARK_BEGIN
anchor "$ANCHOR_NAME"
load anchor "$ANCHOR_NAME" from "$ANCHOR_FILE"
$MARK_END
EOF
        echo "已创建 $PF_CONF（默认入站全拦 + 本脚本 anchor）。"
    else
        bak="$(backup_file "$PF_CONF")" || { echo "错误：备份 $PF_CONF 失败，已中止。"; return 1; }
        echo "已备份 $PF_CONF 到 $bak"
        cat >> "$PF_CONF" <<EOF
$MARK_BEGIN
anchor "$ANCHOR_NAME"
load anchor "$ANCHOR_NAME" from "$ANCHOR_FILE"
$MARK_END
EOF
        echo "已在 $PF_CONF 末尾插入 anchor 引用，原有规则未改动。"
        echo "提醒：若原有规则里有排在 anchor 之前、带 quick 的 pass，"
        echo "      它可能绕过本脚本的黑名单和默认拦截，请检查 $PF_CONF 顺序。"
    fi
    prune_backups
}

# 定时自动回滚：$1 = pf.conf 备份（可空），$2 = anchor 备份（可空）
# 后台睡 ROLLBACK_SECONDS 秒后恢复备份并重载；确认保留时杀掉它
arm_rollback() {
    rm -f "$ROLLBACK_FLAG"
    (
        sleep "$ROLLBACK_SECONDS"
        [ -n "$1" ] && cp "$1" "$PF_CONF"
        if [ -n "$2" ]; then
            cp "$2" "$ANCHOR_FILE"
        else
            rm -f "$ANCHOR_FILE"
        fi
        pfctl -f "$PF_CONF" >/dev/null 2>&1
        touch "$ROLLBACK_FLAG"
    ) >/dev/null 2>&1 &
    echo $! > "$ROLLBACK_PID_FILE"
}

disarm_rollback() {
    if [ -f "$ROLLBACK_PID_FILE" ]; then
        kill "$(cat "$ROLLBACK_PID_FILE")" 2>/dev/null
        rm -f "$ROLLBACK_PID_FILE"
    fi
}

# apply 候选状态文件。$1 = 候选文件，$2 = 是否需要回滚确认（yes/no）
apply_rules() {
    candidate="${1:-$STATE_FILE}"
    need_confirm="${2:-no}"
    ensure_pf_module || return 1
    ensure_base_files || return 1
    normalize_state_file "$candidate" || return 1
    write_anchor_rules "$candidate" || { echo "错误：生成 PF 规则失败，未改动任何配置。"; return 1; }

    # 先语法检查 anchor 规则（-a 指定 anchor 上下文，-n 只检查不加载）
    if ! pfctl -a "$ANCHOR_NAME" -nf "$ANCHOR_TMP"; then
        echo "规则语法检查失败，未改动任何配置，状态文件未改动。"
        return 1
    fi

    first_takeover=no
    if ! is_managed; then
        echo ""
        echo "这是首次使用：脚本将接管 PF（规则放进 anchor，不冲掉原有规则）。"
        echo "默认策略变为入站全拦，只放行 SSH 和你开放的端口。"
        confirm "确认接管吗？" || { echo "已取消，未改动任何配置。"; return 1; }
        first_takeover=yes
        need_confirm=yes
    fi

    pf_bak="$(backup_file "$PF_CONF")" || { echo "错误：备份 $PF_CONF 失败，已中止。"; return 1; }
    anchor_bak="$(backup_file "$ANCHOR_FILE")" || { echo "错误：备份 $ANCHOR_FILE 失败，已中止。"; return 1; }
    [ -n "$pf_bak" ] && echo "已备份 $PF_CONF 到 $pf_bak"
    [ -n "$anchor_bak" ] && echo "已备份 $ANCHOR_FILE 到 $anchor_bak"

    if [ "$first_takeover" = yes ]; then
        takeover || return 1
        # 接管后主配置语法也要过检，不过检就恢复
        if ! pfctl -nf "$PF_CONF"; then
            echo "错误：接管后 $PF_CONF 语法检查失败，正在恢复备份。"
            if [ -n "$pf_bak" ]; then cp "$pf_bak" "$PF_CONF"; else rm -f "$PF_CONF"; fi
            return 1
        fi
    fi

    if ! mv "$ANCHOR_TMP" "$ANCHOR_FILE"; then
        echo "错误：写入 $ANCHOR_FILE 失败，状态文件未改动。"
        return 1
    fi

    # 需要回滚确认的变更：先挂回滚再加载，确认保留才拆掉
    if [ "$need_confirm" = yes ]; then
        arm_rollback "$pf_bak" "$anchor_bak"
    fi

    if ! pfctl -f "$PF_CONF"; then
        echo "错误：pfctl 加载新规则失败，正在恢复备份配置。"
        disarm_rollback
        if [ -n "$pf_bak" ]; then cp "$pf_bak" "$PF_CONF"; else rm -f "$PF_CONF"; fi
        if [ -n "$anchor_bak" ]; then cp "$anchor_bak" "$ANCHOR_FILE"; else rm -f "$ANCHOR_FILE"; fi
        pfctl -f "$PF_CONF" >/dev/null 2>&1 || echo "警告：恢复备份后 pfctl 加载仍失败，请手动检查。"
        echo "状态文件未改动。"
        return 1
    fi
    if ! pf_is_enabled; then
        pfctl -e >/dev/null 2>&1 || echo "警告：PF 规则已加载但启用失败，请手动执行 pfctl -e 检查。"
    fi

    # apply 成功后才落正式状态文件
    if [ "$candidate" != "$STATE_FILE" ]; then
        if ! mv "$candidate" "$STATE_FILE"; then
            echo "错误：规则已生效，但状态文件 $STATE_FILE 写入失败，重启后可能恢复旧端口列表！"
            disarm_rollback
            return 1
        fi
        chmod 600 "$STATE_FILE" 2>/dev/null || true
    fi
    prune_backups

    if [ "$need_confirm" = yes ]; then
        echo ""
        printf "%s新规则已生效。防锁死回滚已挂上：%s 秒内不确认，将自动恢复变更前配置。%s\n" "$RED" "$ROLLBACK_SECONDS" "$RESET"
        echo "请另开一个 SSH 会话实测能登录，然后回来输入 yes 保留新规则。"
        printf "确认保留请输入 yes（直接回车 = 不保留，等回滚自动恢复）: "
        read -r ans || ans=""
        if [ "$ans" = "yes" ] && [ ! -f "$ROLLBACK_FLAG" ]; then
            disarm_rollback
            printf "%s已确认保留，新规则持久化完成。%s\n" "$GREEN" "$RESET"
        elif [ -f "$ROLLBACK_FLAG" ]; then
            echo "回滚已经触发，配置已恢复到变更前。本次变更未保留。"
            echo "注意：状态文件已更新为新列表，如需与恢复后的规则一致，请重新执行本操作并及时确认。"
            rm -f "$ROLLBACK_FLAG" "$ROLLBACK_PID_FILE"
            return 1
        else
            echo "未确认。回滚将在 ${ROLLBACK_SECONDS} 秒到期时自动恢复变更前配置；"
            echo "状态文件已更新为新列表，如需与恢复后的规则一致，请重新执行本操作并及时确认。"
            return 1
        fi
    else
        echo "规则已通过语法检查并生效。"
    fi
}

# ---------- 查看（只读） ----------

view_status() {
    echo "--- 状态总览 ---"
    if pf_is_enabled; then
        echo "PF 状态：已启用"
    else
        echo "PF 状态：未启用（规则不生效）"
    fi
    if is_managed; then
        echo "接管状态：已接管（anchor $ANCHOR_NAME，规则文件 $ANCHOR_FILE）"
    else
        echo "接管状态：尚未接管（查看可用，首次变更时会先确认接管）"
    fi
    if grep -q '^pf_enable="YES"' /etc/rc.conf 2>/dev/null; then
        echo "开机启用：是（pf_enable=YES）"
    else
        echo "开机启用：否"
    fi
    echo "SSH 监听端口（自动保留放行）：$(get_ssh_ports | tr '\n' ' ')"
    if [ -f "$STATE_FILE" ]; then
        echo "已开放端口条目：$(awk 'END { print NR }' "$STATE_FILE" 2>/dev/null) 条"
    else
        echo "已开放端口条目：0 条（状态文件不存在）"
    fi
    if pf_is_enabled && is_managed; then
        echo "黑名单地址数：$(pfctl -a "$ANCHOR_NAME" -t blacklist -T show 2>/dev/null | awk 'END { print NR }')"
    elif [ -f "$BLACKLIST_FILE" ]; then
        echo "黑名单地址数：$(awk 'END { print NR }' "$BLACKLIST_FILE" 2>/dev/null)（文件记录，PF 未启用）"
    else
        echo "黑名单地址数：0"
    fi
    if cron_installed; then
        echo "黑名单落盘同步：已安装（每 10 分钟）"
    else
        echo "黑名单落盘同步：未安装（菜单 10 安装）"
    fi
    if ifconfig pflog0 >/dev/null 2>&1; then
        echo "拦截日志 pflog0：已启用（tcpdump -i pflog0 查看）"
    else
        echo "拦截日志 pflog0：未启用（菜单 11 启用）"
    fi
}

view_ports() {
    echo "--- 已开放端口 ---"
    echo "SSH（自动保留）：tcp $(get_ssh_ports | tr '\n' ' ')"
    if [ -s "$STATE_FILE" ]; then
        cat "$STATE_FILE"
    else
        echo "(除 SSH 外无其他开放端口)"
    fi
}

view_rules() {
    echo "--- 当前生效规则（anchor $ANCHOR_NAME） ---"
    if ! is_managed; then
        echo "尚未接管，没有本脚本的规则。主配置 $PF_CONF 现有规则："
        pfctl -sr 2>/dev/null || echo "（PF 未启用或无规则）"
        return 0
    fi
    if ! pf_is_enabled; then
        echo "（PF 未启用，规则未生效；文件中的规则见 $ANCHOR_FILE）"
        cat "$ANCHOR_FILE" 2>/dev/null
        return 0
    fi
    pfctl -a "$ANCHOR_NAME" -sr || echo "错误：读取规则失败。"
}

view_blacklist() {
    echo "--- 当前黑名单 ---"
    if pf_is_enabled && is_managed; then
        list="$(pfctl -a "$ANCHOR_NAME" -t blacklist -T show 2>/dev/null)"
    elif [ -f "$BLACKLIST_FILE" ]; then
        list="$(cat "$BLACKLIST_FILE")"
        echo "（PF 未启用，以下为文件记录）"
    else
        list=""
    fi
    if [ -n "$list" ]; then
        printf '%s\n' "$list"
    else
        echo "(空)"
    fi
}

# ---------- 变更操作 ----------

open_port() {
    printf "请输入要开放的端口或端口段（如 443 或 8000-8010）: "
    read -r spec || return 1
    if ! is_port_spec "$spec"; then
        echo "错误：端口无效（1-65535，端口段起止都要合法且前小后大）。"
        return 1
    fi

    echo "请选择协议："
    echo "1. TCP"
    echo "2. UDP"
    echo "3. TCP 和 UDP"
    printf "输入选项 [1-3]: "
    read -r proto_opt || return 1
    case "$proto_opt" in
        1|2|3) ;;
        *) echo "错误：无效选项。"; return 1 ;;
    esac

    printf "限制来源 IP/CIDR（直接回车 = 对所有来源开放）: "
    read -r src || return 1
    if [ -n "$src" ] && ! is_ip_or_cidr "$src"; then
        echo "错误：来源 IP/CIDR 格式无效（/0 不允许）。"
        return 1
    fi

    ensure_base_files || return 1
    candidate="${STATE_FILE}.candidate.$$"
    cp "$STATE_FILE" "$candidate" || { echo "错误：无法复制状态文件。"; return 1; }
    case "$proto_opt" in
        1) echo "tcp $spec $src" >> "$candidate" ;;
        2) echo "udp $spec $src" >> "$candidate" ;;
        3)
            echo "tcp $spec $src" >> "$candidate"
            echo "udp $spec $src" >> "$candidate"
            ;;
    esac
    # 开放端口不会锁死自己，不走回滚确认（首次接管除外，apply 内自动升级）
    apply_rules "$candidate" no || { rm -f "$candidate"; return 1; }
    echo "已开放：$spec（协议选项 $proto_opt${src:+，来源 $src}）"
}

close_port() {
    view_ports
    printf "请输入要关闭的端口或端口段（须与列表中写法一致）: "
    read -r spec || return 1
    if ! is_port_spec "$spec"; then
        echo "错误：端口无效。"
        return 1
    fi

    ssh_ports="$(get_ssh_ports)"
    for sp in $ssh_ports; do
        if [ "$spec" = "$sp" ]; then
            printf "%s%s 是当前 SSH 端口，脚本强制保留放行，不能关闭。%s\n" "$RED" "$spec" "$RESET"
            echo "真要关 SSH，请先改 sshd 监听端口并确认新端口能登录，再回来操作。"
            return 1
        fi
    done

    echo "请选择要关闭的协议："
    echo "1. TCP"
    echo "2. UDP"
    echo "3. TCP 和 UDP"
    printf "输入选项 [1-3]: "
    read -r proto_opt || return 1
    case "$proto_opt" in
        1) protos="tcp" ;;
        2) protos="udp" ;;
        3) protos="tcp udp" ;;
        *) echo "错误：无效选项。"; return 1 ;;
    esac

    ensure_base_files || return 1
    candidate="${STATE_FILE}.candidate.$$"
    cp "$STATE_FILE" "$candidate" || { echo "错误：无法复制状态文件。"; return 1; }
    for p in $protos; do
        tmp="${candidate}.tmp"
        awk -v p="$p" -v s="$spec" '!($1 == p && $2 == s) { print }' "$candidate" > "$tmp" \
            && mv "$tmp" "$candidate" || { rm -f "$candidate" "$tmp"; echo "错误：生成新端口列表失败。"; return 1; }
    done
    if cmp -s "$STATE_FILE" "$candidate"; then
        rm -f "$candidate"
        echo "列表里没有这条（注意端口段内的单个端口要按整段关闭），未改动。"
        return 1
    fi
    confirm "确认关闭 $spec（$protos）吗？" || { rm -f "$candidate"; echo "已取消。"; return 0; }
    # 关闭端口走回滚确认，防误关关键服务把自己锁在外面
    apply_rules "$candidate" yes || { rm -f "$candidate"; return 1; }
    echo "已关闭：$spec（$protos）"
}

reset_ports() {
    ssh_ports="$(get_ssh_ports)"
    echo "将清空开放列表，仅保留 SSH TCP 端口：$(printf '%s' "$ssh_ports" | tr '\n' ' ')"
    confirm "确认重置吗？" || { echo "已取消。"; return 0; }
    ensure_base_files || return 1
    candidate="${STATE_FILE}.candidate.$$"
    : > "$candidate" || { echo "错误：无法写入临时状态文件。"; return 1; }
    apply_rules "$candidate" yes || { rm -f "$candidate"; return 1; }
    echo "已重置，仅保留 SSH 端口。"
}

require_managed() {
    if ! is_managed || ! pf_is_enabled; then
        echo "PF 尚未接管或未启用，黑名单操作无从下手。"
        echo "先用菜单 3 开放一个端口（或菜单 9 重置）完成首次接管，再回来操作黑名单。"
        return 1
    fi
}

ban_ip() {
    require_managed || return 1
    printf "请输入要封禁的 IP 或 CIDR: "
    read -r ip || return 1
    if ! is_ip_or_cidr "$ip"; then
        echo "错误：IP 或 CIDR 格式无效（/0 不允许）。"
        return 1
    fi
    if [ -f "$WHITELIST_FILE" ] && grep -qxF "$ip" "$WHITELIST_FILE"; then
        echo "错误：$ip 在白名单里，先用菜单 13 移出白名单再封禁。"
        return 1
    fi
    if covers_ssh_source "$ip"; then
        echo "错误：该地址覆盖当前 SSH 来源 IP，封禁会导致自己掉线，已拒绝。"
        return 1
    fi
    if ! pfctl -a "$ANCHOR_NAME" -t blacklist -T add "$ip" >/dev/null; then
        echo "错误：封禁 $ip 失败，黑名单文件未改动。"
        return 1
    fi
    pfctl -k "$ip" >/dev/null 2>&1 || true
    sync_blacklist || return 1
    echo "已封禁并同步保存：$ip"
}

unban_ip() {
    require_managed || return 1
    printf "请输入要解封的 IP 或 CIDR: "
    read -r ip || return 1
    if ! is_ip_or_cidr "$ip"; then
        echo "错误：IP 或 CIDR 格式无效（/0 不允许）。"
        return 1
    fi
    if ! pfctl -a "$ANCHOR_NAME" -t blacklist -T test "$ip" >/dev/null 2>&1; then
        echo "$ip 不在黑名单里，无需解封，未改动。"
        return 1
    fi
    if ! pfctl -a "$ANCHOR_NAME" -t blacklist -T delete "$ip" >/dev/null 2>&1; then
        echo "错误：解封 $ip 失败，黑名单文件未改动。"
        return 1
    fi
    sync_blacklist || return 1
    echo "已解封并同步保存：$ip"
}

expire_blacklist() {
    require_managed || return 1
    printf "释放多久未活动的黑名单地址，单位秒，默认 86400: "
    read -r seconds || return 1
    [ -n "$seconds" ] || seconds="86400"
    case "$seconds" in
        ''|*[!0-9]*)
            echo "错误：时间必须是正整数秒。"
            return 1
            ;;
    esac
    if [ "$seconds" -le 0 ]; then
        echo "错误：时间必须大于 0 秒（填 0 会把黑名单全清掉，已拒绝）。"
        return 1
    fi
    if ! pfctl -a "$ANCHOR_NAME" -t blacklist -T expire "$seconds" >/dev/null; then
        echo "错误：释放过期黑名单失败，黑名单文件未改动。"
        return 1
    fi
    sync_blacklist || return 1
    echo "已释放 $seconds 秒未活动的黑名单地址，并同步保存。"
}

toggle_cron() {
    if cron_installed; then
        confirm "黑名单落盘同步已安装，确认移除吗？" || { echo "已取消。"; return 0; }
        tmp="/tmp/pf-cron.$$"
        crontab -l 2>/dev/null | grep -v "$CRON_PATTERN" > "$tmp"
        if crontab "$tmp"; then
            rm -f "$tmp"
            echo "已移除。手动封/解封仍会即时落盘，cron 只是兜底同步。"
        else
            rm -f "$tmp"
            echo "移除 crontab 任务失败，请手动执行 crontab -e 检查。"
            return 1
        fi
    else
        tmp="/tmp/pf-cron.$$"
        crontab -l 2>/dev/null | grep -v "$CRON_PATTERN" > "$tmp"
        echo "$CRON_LINE" >> "$tmp"
        if crontab "$tmp"; then
            rm -f "$tmp"
            echo "已安装：每 10 分钟把黑名单落盘保存（手动封禁重启不丢，不自动过期）。"
            echo "复查命令：crontab -l | grep pf_manager"
        else
            rm -f "$tmp"
            echo "安装 crontab 失败，请手动执行 crontab -e 检查。"
            return 1
        fi
    fi
}

enable_pflog() {
    if ifconfig pflog0 >/dev/null 2>&1; then
        echo "pflog0 已启用。查看拦截日志：tcpdump -n -e -ttt -i pflog0"
        return 0
    fi
    confirm "启用 pflog 拦截日志吗（开机自动启用）？" || { echo "已取消。"; return 0; }
    sysrc pflog_enable="YES" >/dev/null || echo "警告：sysrc pflog_enable 设置失败。"
    if service pflog start >/dev/null 2>&1 && ifconfig pflog0 >/dev/null 2>&1; then
        echo "pflog0 已启用。查看拦截日志：tcpdump -n -e -ttt -i pflog0"
    else
        echo "错误：pflog 启动失败，请手动检查 service pflog start。"
        return 1
    fi
}

# ---------- 主菜单（启动不 apply、不接管，只读探测） ----------

echo "=== FreeBSD PF 防火墙管理 ==="

# ---------- fail2ban（菜单 13） ----------

f2b_installed() { command -v fail2ban-client >/dev/null 2>&1; }
f2b_running() { f2b_installed && fail2ban-client ping >/dev/null 2>&1; }

# 读阈值设置，缺失用默认：5 次失败 / 10 分钟窗口 / 封 1 小时
f2b_load_settings() {
    F2B_MAXRETRY=5; F2B_FINDTIME=600; F2B_BANTIME=3600
    [ -f "$F2B_SETTINGS" ] || return 0
    v="$(awk -F= '$1=="maxretry"{print $2}' "$F2B_SETTINGS")"; [ -n "$v" ] && F2B_MAXRETRY="$v"
    v="$(awk -F= '$1=="findtime"{print $2}' "$F2B_SETTINGS")"; [ -n "$v" ] && F2B_FINDTIME="$v"
    v="$(awk -F= '$1=="bantime"{print $2}' "$F2B_SETTINGS")"; [ -n "$v" ] && F2B_BANTIME="$v"
}

f2b_save_settings() {
    printf 'maxretry=%s\nfindtime=%s\nbantime=%s\n' "$F2B_MAXRETRY" "$F2B_FINDTIME" "$F2B_BANTIME" > "$F2B_SETTINGS" \
        && chmod 600 "$F2B_SETTINGS"
}

# 生成 jail.local：只保护 SSH，封禁走 pf，ignoreip 带白名单
f2b_write_jail() {
    f2b_load_settings
    ensure_base_files || return 1
    ssh_csv="$(get_ssh_ports | tr '\n' ',' | sed 's/,$//')"
    ignore="127.0.0.1/8 ::1"
    while read -r wip; do
        [ -n "$wip" ] && ignore="$ignore $wip"
    done < "$WHITELIST_FILE"
    sshd_enabled=true; [ -f "$F2B_SSHD_OFF" ] && sshd_enabled=false
    mkdir -p "$(dirname "$F2B_JAIL")" || return 1
    cat > "$F2B_JAIL" <<EOF
# 由 pf_manager.sh 生成，请勿手改（改阈值/白名单请用脚本菜单 13）
[DEFAULT]
ignoreip = $ignore
bantime = $F2B_BANTIME
findtime = $F2B_FINDTIME
maxretry = $F2B_MAXRETRY
backend = polling

[sshd]
enabled = $sshd_enabled
port = $ssh_csv
filter = sshd[mode=aggressive]
logpath = /var/log/auth.log
action = pf[port="$ssh_csv"]
EOF
    # 附加受保护服务（菜单 13-9 添加）：name|filter|logpath|ports
    if [ -f "$F2B_SERVICES" ]; then
        while IFS='|' read -r j_name j_filter j_log j_ports; do
            [ -n "$j_name" ] || continue
            cat >> "$F2B_JAIL" <<EOF2

[$j_name]
enabled = true
port = $j_ports
filter = $j_filter
logpath = $j_log
action = pf[port="$j_ports"]
EOF2
        done < "$F2B_SERVICES"
    fi
    # 上游 pf action 用 pfctl -f- 且表/规则分两次加载，FreeBSD 15 的 pfctl
    # 报语法错误，封禁只进表不生成拦截规则。pf.local 覆盖为一次加载修正版。
    cat > "$(dirname "$F2B_JAIL")/action.d/pf.local" <<'EOF'
# 由 pf_manager.sh 生成：修正上游 pfctl -f- 语法问题
[Definition]
actionstart = port="<port>"; if [ "$port" != "" ] && case "$port" in \{*) false;; esac; then port="{$port}"; fi
              protocol="<protocol>"; if [ "$protocol" != "all" ]; then protocol="proto $protocol"; else protocol=all; fi
              printf "table <<tablename>-<name>> persist counters\n<block> $protocol from <<tablename>-<name>> to <actiontype>\n" | <pfctl> -f -
actionstop = <pfctl> -sr 2>/dev/null | grep -v <tablename>-<name> | <pfctl> -f -
EOF
}

# pf.conf 里在 pf_manager anchor 之前插入 f2b anchor 引用（封禁规则先于放行评估）
f2b_ensure_anchor() {
    grep -qF "$F2B_MARK_BEGIN" "$PF_CONF" 2>/dev/null && return 0
    tmp="${PF_CONF}.tmp.$$"
    awk -v mb="$F2B_MARK_BEGIN" -v me="$F2B_MARK_END" -v pm="$MARK_BEGIN" '
        $0 == pm && !done { print mb; print "anchor \"f2b/*\""; print me; done=1 }
        { print }
        END { if (!done) { print mb; print "anchor \"f2b/*\""; print me } }
    ' "$PF_CONF" > "$tmp" || { rm -f "$tmp"; return 1; }
    if ! pfctl -nf "$tmp"; then
        echo "错误：加入 fail2ban anchor 后 pf.conf 语法检查失败，未改动。"
        rm -f "$tmp"; return 1
    fi
    bak="$(backup_file "$PF_CONF")"; [ -n "$bak" ] && echo "已备份 $PF_CONF 到 $bak"
    mv "$tmp" "$PF_CONF" && pfctl -f "$PF_CONF"
}

f2b_enable() {
    if ! is_managed; then
        echo "PF 尚未接管，先完成首次接管（默认仅放行 SSH）再启用 fail2ban。"
        apply_rules "$STATE_FILE" yes || return 1
    fi
    if ! f2b_installed; then
        echo "安装 fail2ban（pkg）..."
        # 包名带 python 版本前缀（py312-fail2ban 之类），先找再装
        pkgname="$(pkg search -q fail2ban 2>/dev/null | grep -E 'fail2ban' | head -n 1)"
        [ -n "$pkgname" ] || pkgname="fail2ban"
        env ASSUME_ALWAYS_YES=yes IGNORE_OSVERSION=yes pkg install -y "$pkgname" \
            || { echo "错误：pkg 安装 $pkgname 失败。"; return 1; }
    fi
    f2b_write_jail || { echo "错误：写 $F2B_JAIL 失败。"; return 1; }
    f2b_ensure_anchor || return 1
    sysrc fail2ban_enable="YES" >/dev/null || echo "警告：sysrc fail2ban_enable 设置失败，请手动确认开机启用。"
    if f2b_running; then
        service fail2ban restart || { echo "错误：fail2ban 重启失败，看 /var/log/fail2ban.log。"; return 1; }
    else
        service fail2ban start || { echo "错误：fail2ban 启动失败，看 /var/log/fail2ban.log。"; return 1; }
    fi
    sleep 2
    if f2b_running; then
        f2b_load_settings
        printf "%sfail2ban 已启用：SSH %s 次失败/%s 秒内触发封禁 %s 秒，封禁走 PF。%s\n" \
            "$GREEN" "$F2B_MAXRETRY" "$F2B_FINDTIME" "$F2B_BANTIME" "$RESET"
        fail2ban-client status sshd 2>/dev/null | sed 's/^/  /'
    else
        echo "错误：fail2ban 未能正常运行，看 /var/log/fail2ban.log。"
        return 1
    fi
}

f2b_disable() {
    confirm "停用 fail2ban（已封禁的 IP 会随之释放，手动黑名单不受影响）？" || { echo "已取消。"; return 0; }
    service fail2ban stop 2>/dev/null || true
    sysrc fail2ban_enable="NO" >/dev/null 2>&1 || true
    echo "fail2ban 已停用并取消开机启用。配置保留，重新启用选菜单 13-1。"
}

f2b_status() {
    if ! f2b_installed; then echo "fail2ban 未安装，选菜单 13-1 启用。"; return 0; fi
    if ! f2b_running; then echo "fail2ban 已安装但未运行，选菜单 13-1 启用。"; return 0; fi
    f2b_load_settings
    echo "阈值：$F2B_MAXRETRY 次失败 / $F2B_FINDTIME 秒窗口 / 封禁 $F2B_BANTIME 秒"
    fail2ban-client status sshd 2>/dev/null
    echo "PF 中 fail2ban 封禁表："
    pfctl -a 'f2b/sshd' -t f2b-sshd -T show 2>/dev/null | sed 's/^/  /' || echo "  （空）"
    echo "手动黑名单（与 fail2ban 分开）："
    pfctl -a "$ANCHOR_NAME" -t blacklist -T show 2>/dev/null | sed 's/^/  /' || echo "  （空）"
}

f2b_unban() {
    f2b_running || { echo "fail2ban 未运行。"; return 1; }
    printf "请输入要解封的 IP: "
    read -r ip || return 1
    is_ip_or_cidr "$ip" || { echo "错误：IP 格式无效。"; return 1; }
    if fail2ban-client set sshd unbanip "$ip" >/dev/null 2>&1; then
        echo "已从 fail2ban 解封：$ip（手动黑名单如有需另用菜单 7）"
    else
        echo "$ip 不在 fail2ban 封禁名单里，未改动。"
    fi
}

f2b_settings_menu() {
    f2b_load_settings
    echo "当前：maxretry=$F2B_MAXRETRY findtime=$F2B_FINDTIME 秒 bantime=$F2B_BANTIME 秒"
    printf "失败次数阈值 maxretry [%s]: " "$F2B_MAXRETRY"; read -r v || return 1
    [ -n "$v" ] && F2B_MAXRETRY="$v"
    printf "统计窗口 findtime 秒 [%s]: " "$F2B_FINDTIME"; read -r v || return 1
    [ -n "$v" ] && F2B_FINDTIME="$v"
    printf "封禁时长 bantime 秒 [%s]: " "$F2B_BANTIME"; read -r v || return 1
    [ -n "$v" ] && F2B_BANTIME="$v"
    case "$F2B_MAXRETRY" in *[!0-9]*|'') echo "错误：maxretry 必须是正整数，未保存。"; return 1;; esac
    case "$F2B_FINDTIME" in *[!0-9]*|'') echo "错误：findtime 必须是正整数，未保存。"; return 1;; esac
    case "$F2B_BANTIME" in *[!0-9]*|'') echo "错误：bantime 必须是正整数，未保存。"; return 1;; esac
    [ "$F2B_MAXRETRY" -ge 1 ] && [ "$F2B_FINDTIME" -ge 10 ] && [ "$F2B_BANTIME" -ge 10 ] \
        || { echo "错误：数值太小（maxretry>=1，findtime/bantime>=10），未保存。"; return 1; }
    f2b_save_settings || { echo "错误：保存设置失败。"; return 1; }
    echo "已保存：$F2B_MAXRETRY 次 / $F2B_FINDTIME 秒窗口 / 封 $F2B_BANTIME 秒"
    if f2b_running; then
        f2b_write_jail && service fail2ban restart >/dev/null 2>&1 \
            && echo "fail2ban 已按新阈值重启。" || echo "警告：fail2ban 重启失败，看 /var/log/fail2ban.log。"
    fi
}

# 白名单变更后：重载 PF anchor 表 + 同步 fail2ban ignoreip
whitelist_apply() {
    sort -u "$WHITELIST_FILE" > "${WHITELIST_FILE}.tmp.$$" && mv "${WHITELIST_FILE}.tmp.$$" "$WHITELIST_FILE"
    chmod 600 "$WHITELIST_FILE" 2>/dev/null || true
    # persist 表在 pfctl 加载时会把内核表内容写回文件，移出的 IP 会复活；
    # 先记住期望内容，apply 后恢复文件并强制 replace 内核表
    desired="$(cat "$WHITELIST_FILE")"
    if is_managed && pf_is_enabled; then
        apply_rules "$STATE_FILE" no || return 1
        if [ -n "$desired" ]; then printf '%s\n' "$desired" > "$WHITELIST_FILE"; else : > "$WHITELIST_FILE"; fi
        chmod 600 "$WHITELIST_FILE" 2>/dev/null || true
        pfctl -a "$ANCHOR_NAME" -t whitelist -T replace -f "$WHITELIST_FILE" >/dev/null 2>&1 || true
    fi
    if f2b_running; then
        f2b_write_jail && service fail2ban restart >/dev/null 2>&1 \
            && echo "fail2ban ignoreip 已同步。" || echo "警告：fail2ban 同步重启失败，看 /var/log/fail2ban.log。"
    fi
}

whitelist_add() {
    ensure_base_files || return 1
    printf "请输入要加入白名单的 IP 或 CIDR（你的常用出口）: "
    read -r ip || return 1
    is_ip_or_cidr "$ip" || { echo "错误：IP 或 CIDR 格式无效（/0 不允许）。"; return 1; }
    if grep -qxF "$ip" "$WHITELIST_FILE"; then echo "$ip 已在白名单里。"; return 0; fi
    echo "$ip" >> "$WHITELIST_FILE" || { echo "错误：写入白名单失败。"; return 1; }
    # 若正被封着，顺手解掉两边
    pfctl -a "$ANCHOR_NAME" -t blacklist -T delete "$ip" >/dev/null 2>&1 && sync_blacklist
    f2b_running && fail2ban-client set sshd unbanip "$ip" >/dev/null 2>&1
    whitelist_apply || return 1
    echo "已加入白名单：$ip（SSH 不会被手动封禁/fail2ban 误封）"
}

whitelist_remove() {
    ensure_base_files || return 1
    echo "当前白名单："
    if [ -s "$WHITELIST_FILE" ]; then sed 's/^/  /' "$WHITELIST_FILE"; else echo "  （空）"; return 0; fi
    printf "请输入要移出的 IP 或 CIDR（回车取消）: "
    read -r ip || return 1
    [ -n "$ip" ] || { echo "已取消。"; return 0; }
    grep -qxF "$ip" "$WHITELIST_FILE" || { echo "$ip 不在白名单里，未改动。"; return 1; }
    { grep -vxF "$ip" "$WHITELIST_FILE" || true; } > "${WHITELIST_FILE}.tmp.$$" \
        && mv "${WHITELIST_FILE}.tmp.$$" "$WHITELIST_FILE"
    whitelist_apply || return 1
    echo "已移出白名单：$ip"
}


f2b_uninstall() {
    f2b_installed || { echo "fail2ban 未安装，无需卸载。"; return 0; }
    confirm "卸载 fail2ban（封禁随之释放，手动黑名单/白名单不受影响）？" || { echo "已取消。"; return 0; }
    service fail2ban stop 2>/dev/null || true
    sysrc fail2ban_enable="NO" >/dev/null 2>&1 || true
    pkgname="$(pkg query '%n' 2>/dev/null | grep -E 'fail2ban' | head -n 1)"
    [ -n "$pkgname" ] || pkgname="$(pkg info 2>/dev/null | awk '/fail2ban/{print $1; exit}' | sed 's/-[0-9][0-9.]*.*//')"
    if [ -n "$pkgname" ]; then
        env ASSUME_ALWAYS_YES=yes pkg delete -y "$pkgname" || { echo "错误：pkg 卸载 $pkgname 失败。"; return 1; }
    fi
    if confirm "连配置一起删（jail.local/阈值设置；白名单文件保留）？"; then
        rm -f "$F2B_JAIL" "$F2B_SETTINGS" "$(dirname "$F2B_JAIL")/action.d/pf.local"
        echo "配置已删除。"
    else
        echo "配置保留，重新启用选菜单 13-1 一键装回。"
    fi
    echo "fail2ban 已卸载。pf.conf 里的 f2b anchor 引用保留无害，重装即用。"
}

# 添加受保护服务：写 services 文件 + pf 放行端口 + 重写 jail + 重启 fail2ban
f2b_add_service_entry() {
    svc_name="$1"; svc_filter="$2"; svc_log="$3"; svc_ports="$4"
    case "$svc_name" in *[!a-zA-Z0-9_-]*|"") echo "错误：服务名只能用字母数字-_。"; return 1;; esac
    case "$svc_filter" in *[!a-zA-Z0-9_.-]*|"") echo "错误：过滤器名不合法。"; return 1;; esac
    case "$svc_log" in /*) ;; *) echo "错误：日志路径要写绝对路径。"; return 1;; esac
    touch "$F2B_SERVICES" 2>/dev/null || { echo "错误：写不了 $F2B_SERVICES（需要 root）。"; return 1; }
    if grep -q "^${svc_name}|" "$F2B_SERVICES"; then
        echo "服务 $svc_name 已在保护名单里，先用菜单 13-10 移除再添加。"; return 1
    fi
    if [ ! -f "$svc_log" ]; then
        mkdir -p "$(dirname "$svc_log")" && touch "$svc_log" \
            && echo "提示：日志 $svc_log 还不存在，已建空文件占位；确认服务确实往这里写日志，否则保护不生效。"
    fi
    printf '%s|%s|%s|%s\n' "$svc_name" "$svc_filter" "$svc_log" "$svc_ports" >> "$F2B_SERVICES"
    chmod 600 "$F2B_SERVICES"
    ensure_base_files || return 1
    candidate="${STATE_FILE}.candidate.$$"
    cp "$STATE_FILE" "$candidate"
    oldifs="$IFS"; IFS=','
    for one_port in $svc_ports; do
        grep -qx "tcp $one_port " "$candidate" || grep -qx "tcp $one_port" "$candidate" \
            || echo "tcp $one_port " >> "$candidate"
    done
    IFS="$oldifs"
    if ! apply_rules "$candidate" no; then rm -f "$candidate"; echo "错误：pf 放行端口失败，服务已记录，修好后菜单 12 重新应用。"; return 1; fi
    f2b_write_jail || { echo "错误：写 jail 失败。"; return 1; }
    if f2b_running; then
        service fail2ban restart >/dev/null 2>&1 || { echo "错误：fail2ban 重启失败，看 /var/log/fail2ban.log（多半是过滤器名或日志路径不对）。"; return 1; }
        sleep 2
        if fail2ban-client status "$svc_name" >/dev/null 2>&1; then
            echo "已添加受保护服务 $svc_name：端口 $svc_ports 已放行，失败登录将被封禁（阈值同 SSH）。"
            fail2ban-client status "$svc_name" | sed 's/^/  /'
        else
            echo "警告：jail $svc_name 未生效，看 /var/log/fail2ban.log。"
        fi
    else
        echo "已记录受保护服务 $svc_name 并放行端口 $svc_ports；fail2ban 未运行，菜单 13-1 启用后一并生效。"
    fi
}

# Web 登录保护：按日志来源选（nginx/apache 文件、Caddy JSON 文件）
f2b_write_caddy_filter() {
    fdir="$(dirname "$F2B_JAIL")/filter.d"
    mkdir -p "$fdir" || return 1
    cat > "$fdir/caddy-auth.local" <<'EOF'
# 由 pf_manager.sh 生成：Caddy JSON 访问日志 401/403
[Definition]
failregex = ^.*"remote_ip":"<HOST>".*"status":(?:401|403)\b
            ^.*"status":(?:401|403)\b.*"remote_ip":"<HOST>"
            ^.*"client_ip":"<HOST>".*"status":(?:401|403)\b
            ^.*"status":(?:401|403)\b.*"client_ip":"<HOST>"
ignoreregex =
EOF
}

f2b_probe_log() {
    for cand in "$@"; do
        [ -f "$cand" ] && { echo "$cand"; return 0; }
    done
    return 1
}

f2b_add_web() {
    echo "Web 服务的日志来源："
    echo "1. nginx 文件日志"
    echo "2. Apache 文件日志"
    echo "3. Caddy（JSON 访问日志文件）"
    echo "0. 取消"
    printf "请选择 [0-3]: "
    read -r w || return 0
    case "$w" in
        1)
            log="$(f2b_probe_log /var/log/nginx/error.log /usr/local/var/log/nginx/error.log)" || {
                echo "没探到 nginx 错误日志。先确认 nginx 已装且 error_log 已开（nginx.conf 里 error_log /var/log/nginx/error.log;），开好再来添加，不假装成功。"
                return 1
            }
            echo "探到日志：$log"
            f2b_add_service_entry nginx-http-auth nginx-http-auth "$log" 80,443 ;;
        2)
            log="$(f2b_probe_log /var/log/httpd-error.log /var/log/apache24/error.log /usr/local/var/log/apache24/error.log)" || {
                echo "没探到 Apache 错误日志。先确认 Apache 已装且 ErrorLog 已开，开好再来添加。"
                return 1
            }
            echo "探到日志：$log"
            f2b_add_service_entry apache-auth apache-auth "$log" 80,443 ;;
        3)
            log="$(f2b_probe_log /var/log/caddy/access.log /usr/local/var/log/caddy/access.log /var/log/caddy.log)" || {
                echo "没探到 Caddy 访问日志文件。Caddy 默认把日志打到 stdout，fail2ban 读不到。"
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
    echo "5. Web 登录（nginx/Apache/Caddy，按日志来源选）"
    echo "6. 自定义（jail 名+过滤器+日志路径+端口）"
    echo "7. SSH（恢复默认保护，之前移除过才需要）"
    echo "0. 取消"
    printf "请选择 [0-7]: "
    read -r pick || return 0
    case "$pick" in
        1) echo "提示：vsftpd 需在 vsftpd.conf 开 xferlog_enable=YES 并确认日志路径。"
           f2b_add_service_entry vsftpd vsftpd /var/log/vsftpd.log 21 ;;
        2) f2b_add_service_entry pure-ftpd pure-ftpd /var/log/pureftpd.log 21 ;;
        3) f2b_add_service_entry postfix postfix /var/log/maillog 25,587 ;;
        4) f2b_add_service_entry dovecot dovecot /var/log/maillog 143,993,110,995 ;;
        5) f2b_add_web ;;
        6)
            printf "jail 名（如 myftp）: "; read -r c_name || return 0
            printf "过滤器名（fail2ban 自带，如 vsftpd）: "; read -r c_filter || return 0
            printf "日志绝对路径: "; read -r c_log || return 0
            printf "端口（多个逗号分隔，如 21,2121）: "; read -r c_ports || return 0
            f2b_add_service_entry "$c_name" "$c_filter" "$c_log" "$c_ports" ;;
        7)
            if [ -f "$F2B_SSHD_OFF" ]; then
                rm -f "$F2B_SSHD_OFF"; f2b_write_jail
                if f2b_running; then service fail2ban restart >/dev/null 2>&1; fi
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
    if [ -f "$F2B_SSHD_OFF" ]; then
        echo " 1. sshd（默认保护，已移除）"
    else
        echo " 1. sshd（默认保护，生效中）"
    fi
    svc_count=0
    if [ -f "$F2B_SERVICES" ] && [ -s "$F2B_SERVICES" ]; then
        while IFS='|' read -r l_name l_filter l_log l_ports; do
            [ -n "$l_name" ] || continue
            svc_count=$((svc_count + 1))
            echo " $((svc_count + 1)). $l_name（端口 $l_ports）"
        done < "$F2B_SERVICES"
    fi
    printf "输入要移除保护的序号（0 取消）: "
    read -r idx || return 0
    case "$idx" in ''|*[!0-9]*|0) echo "已取消。"; return 0;; esac
    if [ "$idx" = "1" ]; then
        [ -f "$F2B_SSHD_OFF" ] && { echo "SSH 保护已经移除了，恢复走菜单 13-9 选 7。"; return 0; }
        echo "警告：移除后 SSH 不再有 fail2ban 防爆破保护，只剩 pf 速率限制和手动黑名单。"
        confirm "确定移除 SSH 的 fail2ban 保护？" || { echo "已取消。"; return 0; }
        printf "再确认一次，输入 yes 才执行: "
        read -r sure || return 0
        [ "$sure" = "yes" ] || { echo "已取消。"; return 0; }
        touch "$F2B_SSHD_OFF" && chmod 600 "$F2B_SSHD_OFF"
        f2b_write_jail
        if f2b_running; then service fail2ban restart >/dev/null 2>&1; fi
        echo "SSH 的 fail2ban 保护已移除（SSH 端口放行保留，那是登录通道不能关；恢复走菜单 13-9 选 7）。"
        return 0
    fi
    line_no=$((idx - 1))
    svc_line="$(sed -n "${line_no}p" "$F2B_SERVICES" 2>/dev/null)"
    [ -n "$svc_line" ] || { echo "序号不对。"; return 1; }
    svc_name="$(echo "$svc_line" | cut -d'|' -f1)"
    svc_ports="$(echo "$svc_line" | cut -d'|' -f4)"
    confirm "移除 $svc_name 的 fail2ban 保护？" || { echo "已取消。"; return 0; }
    sed -i '' "${line_no}d" "$F2B_SERVICES"
    f2b_write_jail
    if f2b_running; then service fail2ban restart >/dev/null 2>&1; fi
    echo "已移除 $svc_name 的保护。"
    if confirm "一并关闭 pf 放行的端口 $svc_ports（服务将无法从外部访问，带 120 秒回滚确认）？"; then
        ensure_base_files || return 1
        candidate="${STATE_FILE}.candidate.$$"
        cp "$STATE_FILE" "$candidate"
        oldifs="$IFS"; IFS=','
        for one_port in $svc_ports; do
            grep -vx "tcp $one_port " "$candidate" | grep -vx "tcp $one_port" > "$candidate.tmp" || true
            mv "$candidate.tmp" "$candidate"
        done
        IFS="$oldifs"
        apply_rules "$candidate" yes && echo "端口 $svc_ports 已关闭。" || rm -f "$candidate"
    else
        echo "端口 $svc_ports 放行保留，需要关去主菜单 4。"
    fi
}


fail2ban_menu() {
    while :; do
        echo ""
        echo "--- fail2ban / 白名单 ---"
        if f2b_running; then
            printf "状态：%s运行中%s\n" "$GREEN" "$RESET"
        elif f2b_installed; then
            echo "状态：已安装未运行"
        else
            echo "状态：未安装"
        fi
        echo "1. 启用 fail2ban（装包+配置+开机启用，保护 SSH）"
        echo "2. 停用 fail2ban"
        echo "3. 查看封禁名单（fail2ban + 手动黑名单）"
        echo "4. 解封 IP（fail2ban）"
        echo "5. 设置阈值（失败次数/窗口/封禁时长）"
        echo "6. 白名单：添加 IP"
        echo "7. 白名单：查看/移出 IP"
        echo "8. 卸载 fail2ban"
        echo "9. 添加受保护服务（FTP/邮件/Web/自定义）"
        echo "10. 移除受保护服务"
        echo "0. 返回主菜单"
        printf "请选择 [0-10]: "
        read -r sub || return 0
        case "$sub" in
            1) f2b_enable ;;
            2) f2b_disable ;;
            3) f2b_status ;;
            4) f2b_unban ;;
            5) f2b_settings_menu ;;
            6) whitelist_add ;;
            7) whitelist_remove ;;
            8) f2b_uninstall ;;
            9) f2b_add_service ;;
            10) f2b_remove_service ;;
            0) return 0 ;;
            *) echo "无效选项。" ;;
        esac
    done
}

if ! is_managed; then
    echo "提示：尚未接管 PF。查看类操作可直接用；首次变更时会先说明并确认接管。"
elif ! pf_is_enabled; then
    printf "%s提示：已接管但 PF 当前未启用，规则不生效；下一次变更 apply 时会自动启用。%s\n" "$RED" "$RESET"
fi

while :; do
    echo ""
    echo "--- 菜单 ---"
    echo "1. 查看状态总览"
    echo "2. 查看已开放端口"
    echo "3. 开放端口（TCP/UDP，可端口段，可限来源）"
    echo "4. 关闭端口"
    echo "5. 查看黑名单"
    echo "6. 封禁 IP"
    echo "7. 解封 IP"
    echo "8. 释放过期黑名单"
    echo "9. 重置（清空开放列表，仅保留 SSH）"
    if cron_installed; then
        printf "10. 黑名单落盘同步 %s[已安装，选此移除]%s\n" "$GREEN" "$RESET"
    else
        echo "10. 安装黑名单落盘同步（每 10 分钟）"
    fi
    echo "11. 启用/查看拦截日志 pflog"
    echo "12. 查看当前生效规则"
    echo "13. fail2ban / 白名单管理"
    echo "0. 退出"
    printf "请选择操作 [0-13]: "
    read -r choice || exit 0

    case "$choice" in
        1) view_status ;;
        2) view_ports ;;
        3) open_port ;;
        4) close_port ;;
        5) view_blacklist ;;
        6) ban_ip ;;
        7) unban_ip ;;
        8) expire_blacklist ;;
        9) reset_ports ;;
        10) toggle_cron ;;
        11) enable_pflog ;;
        12) view_rules ;;
        13) fail2ban_menu ;;
        0) exit 0 ;;
        *) echo "无效选项。" ;;
    esac
done
