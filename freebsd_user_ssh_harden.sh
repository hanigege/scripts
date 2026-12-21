#!/bin/sh
# FreeBSD SSH 一键加固：公钥登录 + 改端口 + 关密码
# 交互菜单三种模式：
#   1 公钥加固：选登录用户，普通用户禁 root / root 仅公钥，改端口关密码
#   2 开启 root 密码登录，保留普通用户登录（新装系统 root SSH 登不进时用）
#   3 开启 root 密码登录，关闭普通用户登录（仅 root 可登录）
#   4 安装 tmux + Neovim 并写入配置（与 Linux 版同一份配置）
#   5 swap 虚拟内存：自检推荐 + 添加/改大小/删除
#   6 系统优化：关多余 TTY/pkg 清理/tmpfs 缓存/禁 Sendmail/减少 swap 换出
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



# ---------- tmux + Neovim ----------
setup_tmux_nvim() {
    default_user="${SUDO_USER:-$(id -un)}"
    ask "给哪个用户装 tmux/Neovim 配置" "$default_user"
    _user="$REPLY"
    id "$_user" >/dev/null 2>&1 || { err "用户 $_user 不存在"; return 1; }
    _home="$(getent passwd "$_user" 2>/dev/null | cut -d: -f6)"
    [ -n "$_home" ] || { err "取不到 $_user 的家目录"; return 1; }

    say "安装 tmux / Neovim 及格式化依赖（pkg）..."
    $SUDO env ASSUME_ALWAYS_YES=yes IGNORE_OSVERSION=yes pkg install -y tmux neovim git node npm jq || { err "pkg 安装失败"; return 1; }
    command -v prettier >/dev/null 2>&1 || $SUDO npm install -g prettier || warn "prettier 安装失败，可稍后手动 npm install -g prettier"
    command -v stylua >/dev/null 2>&1 || $SUDO env ASSUME_ALWAYS_YES=yes IGNORE_OSVERSION=yes pkg install -y stylua 2>/dev/null || warn "stylua 未装上（仓库可能没有），Lua 格式化暂不可用"

    # tmux 配置（与 Linux 版 server_setup.sh 同一份）
    _conf="$_home/.tmux.conf"
    [ -e "$_conf" ] && cp -a "$_conf" "$_conf.bak.$(date +%Y%m%d%H%M%S)" && say "已备份 $_conf"
    _term="xterm-256color"
    infocmp tmux-256color >/dev/null 2>&1 && _term="tmux-256color"
    cat > "$_conf" <<TMUXEOF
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
set -g default-terminal "$_term"
set-option -ga terminal-overrides ",xterm-256color:Tc"

# Ctrl+a 后按 r 重读配置
bind r source-file ~/.tmux.conf \; display-message "Config reloaded!"

# --- 快捷键优化：前缀键 Ctrl+b 改 Ctrl+a ---
unbind C-b
set -g prefix C-a
bind C-a send-prefix
bind C-l send-keys C-l \; clear-history \; display-message "Screen and scrollback buffer cleared!"
TMUXEOF
    if tmux -V >/dev/null 2>&1; then tmux -V; else
        warn "tmux 装上了但跑不起来（多半是 pkg 包比系统新，如 15.0 系统装到 15.1 的包），请先 freebsd-update 升级系统再用"
    fi
    say "tmux 配置已写入 $_conf（前缀键 Ctrl+a）"

    # Neovim 配置（与 Linux 版同一份 init.lua）
    _cfg_dir="$_home/.config/nvim"
    mkdir -p "$_cfg_dir"
    [ -e "$_cfg_dir/init.lua" ] && cp -a "$_cfg_dir/init.lua" "$_cfg_dir/init.lua.bak.$(date +%Y%m%d%H%M%S)" && say "已备份 init.lua"
    cat > "$_cfg_dir/init.lua" <<'LUAEOF'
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
    if [ "$(id -u)" -eq 0 ] && [ "$_user" != "root" ]; then
        chown "$_user" "$_conf" 2>/dev/null || true
        chown -R "$_user" "$_home/.config" 2>/dev/null || true
    fi
    nvim --version 2>/dev/null | head -1 || warn "nvim 跑不起来（多半是 pkg 包比系统新），请先 freebsd-update 升级系统"
    say "同步 Neovim 插件（首次需要联网拉 GitHub）..."
    if [ "$(id -u)" -eq 0 ] && [ "$_user" != "root" ]; then
        su - "$_user" -c 'nvim --headless "+Lazy! sync" +qa' || warn "插件同步未完成，首次打开 nvim 时会自动继续，或手动 :Lazy sync"
    else
        nvim --headless "+Lazy! sync" +qa || warn "插件同步未完成，首次打开 nvim 时会自动继续，或手动 :Lazy sync"
    fi
    say "tmux/Neovim 完成：tmux 前缀 Ctrl+a；nvim ;t 文件树、;f/F3 格式化、;w 保存、;q 退出"
}

# ---------- swap 虚拟内存：自检推荐 + 增删改查 ----------
# FreeBSD 机制：/usr/swap0 文件 + rc.conf swapfile=（开机 mdconfig 挂载）
SWAP_FILE="/usr/swap0"

swap_mem_mb() { echo $(( $(sysctl -n hw.physmem 2>/dev/null || echo 0) / 1048576 )); }
swap_disk_avail_mb() { df -m /usr | awk 'NR==2{print $4}'; }
swap_recommend_mb() {
    if [ "$1" -le 1024 ]; then echo 2048
    elif [ "$1" -le 2048 ]; then echo 2048
    elif [ "$1" -le 4096 ]; then echo 4096
    else echo 4096; fi
}
swap_managed_mb() {
    [ -f "$SWAP_FILE" ] || { echo 0; return; }
    _bytes="$($SUDO stat -f %z "$SWAP_FILE" 2>/dev/null || echo 0)"
    echo $((_bytes / 1048576))
}
swap_status() {
    _mem="$(swap_mem_mb)"; _avail="$(swap_disk_avail_mb)"
    _rec="$(swap_recommend_mb "$_mem")"; _managed="$(swap_managed_mb)"
    say "物理内存：${_mem}MB；磁盘可用：${_avail}MB"
    say "现有 swap："
    swapinfo -h 2>/dev/null | tail -n +2 | while read -r _dev _size _used _av _cap; do
        say "  - $_dev（$_size）"
    done
    swapinfo -h 2>/dev/null | tail -n +2 | grep -q . || say "  无"
    [ "$_managed" -gt 0 ] && say "本脚本管理的 $SWAP_FILE：${_managed}MB"
    say "推荐大小：${_rec}MB（口径：≤1G 内存给 2G，2G 给 2G，4G 给 4G，≥8G 封顶 4G；不含休眠用途）"
    if [ "$_avail" -lt $((_rec + 1024)) ]; then
        warn "磁盘可用空间不足以放推荐大小并留 1G 余量，请选更小的档或先清理磁盘"
    fi
}
swap_stop_managed() {
    # 停用本脚本 swapfile 对应的 md 设备
    for _dev in $(swapinfo 2>/dev/null | awk 'NR>1{print $1}'); do
        case "$_dev" in /dev/md*)
            _unit="$(echo "$_dev" | sed 's|/dev/md||')"
            _backing="$($SUDO mdconfig -l -u "$_unit" 2>/dev/null)"
            case "$_backing" in *"$SWAP_FILE"*)
                $SUDO swapoff "$_dev" || return 1
                $SUDO mdconfig -d -u "$_unit" || return 1
                ;;
            esac
            ;;
        esac
    done
    return 0
}
swap_create() {
    _size_mb="$1"; _avail="$(swap_disk_avail_mb)"
    if [ "$_avail" -lt $((_size_mb + 1024)) ]; then
        err "磁盘可用 ${_avail}MB，不够放 ${_size_mb}MB swap 并留 1G 余量，已拦截，未做修改"
        return 1
    fi
    swap_stop_managed || { err "停用现有 swapfile 失败（内存太紧），未做修改"; return 1; }
    $SUDO rm -f "$SWAP_FILE"
    $SUDO dd if=/dev/zero of="$SWAP_FILE" bs=1m count="$_size_mb" status=none \
        || { err "创建 swap 文件失败"; return 1; }
    $SUDO chmod 600 "$SWAP_FILE"
    $SUDO sysrc swapfile="$SWAP_FILE" >/dev/null || { err "写 rc.conf swapfile 失败"; return 1; }
    _unit="$($SUDO mdconfig -a -t vnode -f "$SWAP_FILE")" \
        || { err "mdconfig 挂载失败"; return 1; }
    $SUDO swapon "/dev/$_unit" || { err "swapon 失败"; $SUDO mdconfig -d -u "$_unit"; return 1; }
    if swapinfo 2>/dev/null | grep -q "/dev/$_unit"; then
        say "swap 已启用：$SWAP_FILE ${_size_mb}MB（/dev/$_unit），重启自动挂载"
        swap_status
    else
        err "swapon 后 swapinfo 未看到 /dev/$_unit，请检查"
        return 1
    fi
}
swap_add() {
    _mem="$(swap_mem_mb)"; _rec="$(swap_recommend_mb "$_mem")"
    _managed="$(swap_managed_mb)"
    if grep -q "file=$SWAP_FILE" /etc/fstab 2>/dev/null; then
        err "检测到 /etc/fstab 里已有旧式 swapfile 记录（md99 那种写法），与本脚本 rc.conf 法会双挂同一文件。"
        err "先手动删掉 fstab 里那行 swap 记录（或保留旧法不用本菜单），再回来添加。未做修改。"
        return 1
    fi
    swap_status
    if [ "$_managed" -gt 0 ]; then
        say "已有本脚本管理的 swap（${_managed}MB），继续将按新大小重建（改大小）。"
    elif swapinfo 2>/dev/null | tail -n +2 | grep -q .; then
        warn "已有系统 swap（分区等），再加文件 swap 会叠加；不需要就选 0 跳过。"
    fi
    echo "选择 swap 大小："
    echo "  1) 推荐 ${_rec}MB"
    echo "  2) 1G"
    echo "  3) 2G"
    echo "  4) 4G"
    echo "  5) 8G"
    echo "  6) 自定义（输入 MB 数）"
    echo "  0) 跳过/取消"
    ask "输入选项" "1"
    case "$REPLY" in
        1) _size_mb="$_rec" ;;
        2) _size_mb=1024 ;;
        3) _size_mb=2048 ;;
        4) _size_mb=4096 ;;
        5) _size_mb=8192 ;;
        6)
            ask "输入大小（MB，如 1536）"
            case "$REPLY" in ''|*[!0-9]*) err "大小必须是数字（MB）"; return 1 ;; esac
            _size_mb="$REPLY" ;;
        0) say "已跳过，未做修改。"; return 0 ;;
        *) warn "无效选项"; return 1 ;;
    esac
    if [ "$_size_mb" -lt 128 ]; then err "swap 太小没意义（至少 128MB）"; return 1; fi
    swap_create "$_size_mb"
}
swap_delete() {
    _managed="$(swap_managed_mb)"
    if [ "$_managed" -eq 0 ]; then
        say "没有本脚本管理的 $SWAP_FILE，无可删除（系统 swap 分区不在本脚本管理范围）。"
        return 0
    fi
    confirm "删除 $SWAP_FILE（${_managed}MB）并移除 rc.conf 记录？" || { say "已取消。"; return 0; }
    swap_stop_managed || { err "停用 swapfile 失败（内存太紧），未删除"; return 1; }
    $SUDO sysrc -x swapfile >/dev/null 2>&1 || true
    $SUDO rm -f "$SWAP_FILE"
    say "已删除 $SWAP_FILE 及 rc.conf 记录。"
    swap_status
}
setup_swap() {
    while true; do
        echo ""
        echo "swap 虚拟内存："
        echo "  1) 添加 / 改大小（自检内存磁盘，给推荐档）"
        echo "  2) 查看现状"
        echo "  3) 删除本脚本的 swap"
        echo "  0) 返回"
        ask "输入选项" "1"
        case "$REPLY" in
            1) swap_add ;;
            2) swap_status ;;
            3) swap_delete ;;
            0) return 0 ;;
            *) warn "无效选项" ;;
        esac
    done
}

# ---------- 系统优化（源自《FreeBSD 15 最小化系统调优》提炼） ----------
REBOOT_NEEDED=""
mark_reboot() { REBOOT_NEEDED="$REBOOT_NEEDED
  - $1"; }
print_reboot_notice() {
    if [ -n "$REBOOT_NEEDED" ]; then
        warn "以下改动需要重启机器才能完全生效（脚本不会自动重启，方便时手动 reboot）：$REBOOT_NEEDED"
    fi
}
tune_status() {
    say "优化现状："
    _tty_on="$(grep -cE '^ttyv[1-7].*[[:space:]](on|onifexists)[[:space:]]' /etc/ttys 2>/dev/null || echo 0)"
    say "  多余 TTY（ttyv1-7 开启数）：$_tty_on（0 为已优化，ttyv0 救援保留）"
    if grep -q '^AUTOCLEAN: true' /usr/local/etc/pkg.conf 2>/dev/null; then
        say "  pkg AUTOCLEAN：已开"
    else
        say "  pkg AUTOCLEAN：未开"
    fi
    if mount | grep -q 'on /var/cache/pkg (tmpfs'; then
        say "  /var/cache/pkg tmpfs：已挂载"
    else
        say "  /var/cache/pkg tmpfs：未挂载"
    fi
    _sm="$(sysrc -n sendmail_enable 2>/dev/null || echo 未设置)"
    say "  Sendmail：sendmail_enable=$_sm（NONE 为已禁用）"
    _defer="$(sysctl -n vm.disable_swapspace_pageouts 2>/dev/null || echo ?)"
    say "  vm.disable_swapspace_pageouts：$_defer（1 为减少 swap 换出）"
    say "  崩溃转储 dumpdev：$(sysrc -n dumpdev 2>/dev/null || echo 未设置)（NO 为已关）"
    say "  NTP 时间同步：$(sysrc -n ntpd_enable 2>/dev/null || echo 未设置)（YES 为已开）"
    say "  时区：$(readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||' || echo 未知)"
    say "  moused/mixer：$(sysrc -n moused_enable 2>/dev/null || echo 未设置)/$(sysrc -n mixer_enable 2>/dev/null || echo 未设置)（NO 或未设置为已关）"
}
tune_tty() {
    if ! grep -qE '^ttyv[1-7].*[[:space:]](on|onifexists)[[:space:]]' /etc/ttys; then
        say "多余 TTY 已关闭，无需重复。"; return 0
    fi
    $SUDO cp -a /etc/ttys "/etc/ttys.bak.$(date +%Y%m%d%H%M%S)" || return 1
    $SUDO sed -i '' '/^ttyv[1-7]/s/[[:space:]]onifexists[[:space:]]/ off /; /^ttyv[1-7]/s/[[:space:]]on[[:space:]]/ off /' /etc/ttys
    if grep -qE '^ttyv[1-7].*[[:space:]](on|onifexists)[[:space:]]' /etc/ttys; then
        err "/etc/ttys 修改后回读仍有 ttyv1-7 开启，未生效，请手动检查。"
        return 1
    fi
    $SUDO kill -HUP 1
    sleep 1
    # init 重读后现存多余 getty 不一定自己退，逐个杀掉（ttyv0 保留）
    for _n in 1 2 3 4 5 6 7; do
        _pid="$(pgrep -f "getty Pc ttyv$_n" 2>/dev/null)"
        [ -n "$_pid" ] && $SUDO kill $_pid 2>/dev/null
    done
    sleep 1
    _left="$(pgrep -f 'getty Pc ttyv[1-7]' 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$_left" = "0" ]; then
        say "已关闭 ttyv1-7 并即时生效，保留 ttyv0 救援控制台（SSH 不受影响）。"
    else
        warn "配置已关，但还有 $_left 个多余 getty 进程没退。"
        mark_reboot "关多余 TTY（现存 getty 未退）"
        return 1
    fi
}
tune_pkg_autoclean() {
    if grep -q '^AUTOCLEAN: true' /usr/local/etc/pkg.conf 2>/dev/null; then
        say "pkg AUTOCLEAN 已开。"; return 0
    fi
    $SUDO mkdir -p /usr/local/etc
    $SUDO touch /usr/local/etc/pkg.conf
    echo "AUTOCLEAN: true" | $SUDO tee -a /usr/local/etc/pkg.conf >/dev/null
    if pkg -vv 2>/dev/null | grep -q 'AUTOCLEAN.*true'; then
        say "已开 pkg AUTOCLEAN（装/升级后自动清理旧缓存包）。"
    else
        warn "AUTOCLEAN 已写入 pkg.conf，但 pkg -vv 没读到，检查 pkg.conf 格式。"
        return 1
    fi
}
tune_tmpfs_pkg() {
    if mount | grep -q 'on /var/cache/pkg (tmpfs'; then
        say "/var/cache/pkg 已是 tmpfs。"; return 0
    fi
    $SUDO sysrc tmpfs_enable="YES" >/dev/null
    if ! grep -q '/var/cache/pkg' /etc/fstab; then
        $SUDO cp -a /etc/fstab "/etc/fstab.bak.$(date +%Y%m%d%H%M%S)"
        echo 'tmpfs /var/cache/pkg tmpfs rw,mode=1777,size=200M 0 0' | $SUDO tee -a /etc/fstab >/dev/null
    fi
    $SUDO mkdir -p /var/cache/pkg
    if ! $SUDO mount /var/cache/pkg 2>/dev/null; then
        $SUDO kldload tmpfs 2>/dev/null || true
        $SUDO mount /var/cache/pkg || { err "tmpfs 挂载失败，fstab 已写入。"; mark_reboot "tmpfs 挂载 /var/cache/pkg"; return 1; }
    fi
    say "已挂载 tmpfs 到 /var/cache/pkg（上限 200M，重启自动挂，内容重启消失对缓存无碍）。"
    df -h /var/cache/pkg | tail -1
}
tune_sendmail() {
    if [ "$(sysrc -n sendmail_enable 2>/dev/null)" = "NONE" ]; then
        say "Sendmail 已禁用。"; return 0
    fi
    $SUDO sysrc sendmail_enable="NONE" >/dev/null
    $SUDO sysrc sendmail_submit_enable="NO" >/dev/null
    $SUDO sysrc sendmail_outbound_enable="NO" >/dev/null
    $SUDO sysrc sendmail_msp_queue_enable="NO" >/dev/null
    $SUDO service sendmail stop >/dev/null 2>&1 || true
    say "已禁用 Sendmail（不需要本地邮件服务时）。"
}
tune_defer_swap() {
    if [ "$(sysctl -n vm.disable_swapspace_pageouts 2>/dev/null)" = "1" ]; then
        say "vm.disable_swapspace_pageouts 已为 1。"; return 0
    fi
    $SUDO sysctl vm.disable_swapspace_pageouts=1 >/dev/null
    grep -q '^vm.disable_swapspace_pageouts' /etc/sysctl.conf 2>/dev/null \
        || echo "vm.disable_swapspace_pageouts=1" | $SUDO tee -a /etc/sysctl.conf >/dev/null
    say "已设 vm.disable_swapspace_pageouts=1（低负载时减少 swap 换出；高负载不确定可不设）。"
}
tune_dumpdev() {
    if [ "$(sysrc -n dumpdev 2>/dev/null)" = "NO" ]; then
        say "崩溃转储已关（dumpdev=NO）。"; return 0
    fi
    $SUDO sysrc dumpdev="NO" >/dev/null
    if [ "$(sysrc -n dumpdev 2>/dev/null)" = "NO" ]; then
        say "已关崩溃转储（dumpdev=NO，小磁盘不被 core dump 占满）。"
        mark_reboot "关崩溃转储 dumpdev=NO"
    else
        err "dumpdev 写入后回读不是 NO，检查 /etc/rc.conf。"
        return 1
    fi
}
tune_ntpd() {
    if [ "$(sysrc -n ntpd_enable 2>/dev/null)" = "YES" ]; then
        say "NTP 时间同步已开。"; return 0
    fi
    if [ ! -x /usr/sbin/ntpd ]; then
        err "系统里没有 ntpd（/usr/sbin/ntpd 不存在），这是系统自带组件，缺失说明安装不完整，请先补装系统组件。未做修改。"
        return 1
    fi
    $SUDO sysrc ntpd_enable="YES" >/dev/null
    $SUDO service ntpd start >/dev/null 2>&1 || $SUDO service ntpd restart >/dev/null 2>&1 || true
    sleep 1
    if service ntpd status >/dev/null 2>&1; then
        say "已开 NTP 时间同步（时间不准会影响证书、日志和封禁判断）。"
    else
        warn "ntpd_enable 已写 YES，但 ntpd 没跑起来，看 /var/log/messages 排查。"
        mark_reboot "NTP 时间同步（本次未启动成功）"
        return 1
    fi
}
tune_timezone() {
    _cur="$(readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||')"
    if [ "$_cur" = "Asia/Shanghai" ]; then
        say "时区已是 Asia/Shanghai。"; return 0
    fi
    if [ -f /usr/share/zoneinfo/Asia/Shanghai ]; then
        $SUDO cp /usr/share/zoneinfo/Asia/Shanghai /etc/localtime
        say "时区已设为 Asia/Shanghai（当前时间：$(date '+%Y-%m-%d %H:%M:%S %Z')）。"
    else
        warn "找不到 /usr/share/zoneinfo/Asia/Shanghai，时区未改。"
        return 1
    fi
}
tune_desktop_residue() {
    _changed=0
    for _svc in moused mixer; do
        if [ "$(sysrc -n ${_svc}_enable 2>/dev/null)" = "YES" ]; then
            $SUDO sysrc ${_svc}_enable="NO" >/dev/null
            $SUDO service $_svc stop >/dev/null 2>&1 || true
            _changed=1
        fi
    done
    if [ "$_changed" = "1" ]; then
        say "已关 moused/mixer（VPS 用不上鼠标和声卡）。"
    else
        say "moused/mixer 本来就没开。"
    fi
}
setup_tuning() {
    while true; do
        echo ""
        echo "系统优化（最小化调优提炼，cron/syslogd 按文章建议保留不关）："
        echo "  1) 一键全部推荐（下面 2-10）"
        echo "  2) 关闭多余 TTY（保留 ttyv0 救援）"
        echo "  3) pkg 自动清理缓存（AUTOCLEAN）"
        echo "  4) tmpfs 加速 /var/cache/pkg（200M）"
        echo "  5) 禁用 Sendmail"
        echo "  6) 减少 swap 换出（disable_swapspace_pageouts）"
        echo "  7) 关崩溃转储（dumpdev=NO）"
        echo "  8) 开 NTP 时间同步"
        echo "  9) 时区设为 Asia/Shanghai"
        echo "  10) 关 moused/mixer（桌面残留）"
        echo "  11) 查看现状"
        echo "  0) 返回"
        ask "输入选项" "1"
        case "$REPLY" in
            1) tune_tty; tune_pkg_autoclean; tune_tmpfs_pkg; tune_sendmail; tune_defer_swap; tune_dumpdev; tune_ntpd; tune_timezone; tune_desktop_residue; tune_status ;;
            2) tune_tty ;;
            3) tune_pkg_autoclean ;;
            4) tune_tmpfs_pkg ;;
            5) tune_sendmail ;;
            6) tune_defer_swap ;;
            7) tune_dumpdev ;;
            8) tune_ntpd ;;
            9) tune_timezone ;;
            10) tune_desktop_residue ;;
            11) tune_status ;;
            0) print_reboot_notice; return 0 ;;
            *) warn "无效选项" ;;
        esac
    done
}

# ---------- 模式选择 ----------
say "=== FreeBSD SSH 管理 ==="
echo "1. 公钥加固：导入 GitHub 公钥 + 改端口 + 关密码（选登录用户）"
echo "2. 开启 root 密码登录，保留普通用户登录"
echo "3. 开启 root 密码登录，关闭普通用户登录（仅 root）"
echo "4. 安装 tmux + Neovim 并写入配置"
echo "5. swap 虚拟内存：自检推荐 + 添加/改大小/删除"
echo "6. 系统优化：关多余 TTY/pkg 清理/tmpfs 缓存/禁 Sendmail/减少 swap 换出"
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
    4) setup_tmux_nvim; exit $? ;;
    5) setup_swap; exit $? ;;
    6) setup_tuning; exit $? ;;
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
