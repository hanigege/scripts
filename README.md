# hanigege/scripts

常用服务器运维脚本集合，覆盖 SSH 密钥登录、Alpine/Debian/Ubuntu iptables 防火墙、FreeBSD PF 防火墙、SSL 证书申请和 Docker 配置安装等场景。

Most scripts are interactive server operation helpers for SSH key login, Alpine/Debian/Ubuntu iptables, FreeBSD PF, SSL certificate issuing, and Docker configuration.

## 使用前请注意

- 建议先在测试机或新 SSH 会话中运行，确认不会锁死当前连接。
- SSH 和防火墙脚本会修改系统配置并重启服务，执行前请确认你有备用登录方式。
- 一键命令会从 `main` 分支下载最新脚本并立即执行。需要审计时，请先打开对应源码链接阅读。
- FreeBSD 推荐使用系统自带 `fetch`；Linux 推荐使用 `curl`。

## 中文说明

### Linux 普通用户 SSH 一键加固

文件：[`linux_user_ssh_harden.sh`](./linux_user_ssh_harden.sh)

适用于 Debian/Ubuntu、Alpine 的普通用户 SSH 加固。新系统不许 root 登录、只有普通用户（云厂商默认 ubuntu/debian 等账号）时用这个：交互式输入 GitHub 用户名导入公钥（先列指纹确认）、改 SSH 端口（默认 `10521`，可改）、关密码登录、禁 root 登录、仅该普通用户可登录。普通用户直接运行，特权步骤内部 `sudo` 提权（该用户需有 sudo 权限）；关密码前硬校验公钥防锁死，新配置过 `sshd -t` 校验才替换。root 直接运行会拒绝并指路 `server_setup.sh`。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/linux_user_ssh_harden.sh -o /tmp/linux_user_ssh_harden.sh && bash /tmp/linux_user_ssh_harden.sh
```

### FreeBSD SSH 一键加固

文件：[`freebsd_user_ssh_harden.sh`](./freebsd_user_ssh_harden.sh)

适用于 FreeBSD 的 SSH 管理，交互菜单三模式：1 公钥加固（选登录用户，普通用户禁 root / root 仅公钥，导入 GitHub 公钥、改端口默认 `10521`、关密码）；2 开启 root 密码登录并保留普通用户登录（新装系统 root SSH 登不进时用）；3 开启 root 密码登录并关闭普通用户登录；4 安装 tmux + Neovim 并写入配置（与 Linux 版同一份）。用系统自带 `fetch` 下载；root 运行可给任意用户配置，普通用户运行需 `sudo`（FreeBSD 默认无 sudo，没有就用 root 或面板 VNC 登录运行）。

```sh
fetch -o /tmp/freebsd_user_ssh_harden.sh https://raw.githubusercontent.com/hanigege/scripts/main/freebsd_user_ssh_harden.sh && sh /tmp/freebsd_user_ssh_harden.sh
```






### Debian/Ubuntu iptables 防火墙管理

文件：[`iptables_manager.sh`](./iptables_manager.sh)

适用于 Debian/Ubuntu 的交互式 iptables 管理工具。支持查看规则、放行端口、屏蔽 IP、删除规则、持久化保存、深度加固和紧急恢复全开。会自动安装 `iptables-persistent` 等依赖。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/iptables_manager.sh -o /tmp/iptables_manager.sh && chmod +x /tmp/iptables_manager.sh && sudo /tmp/iptables_manager.sh
```

### Alpine iptables 防火墙管理

文件：[`alpine_iptables_manager.sh`](./alpine_iptables_manager.sh)

适用于 Alpine Linux 的交互式 iptables 管理工具。支持查看规则、放行端口、屏蔽 IP/CIDR、删除规则、持久化保存、仅保留 SSH 的防火墙加固，以及紧急恢复全开放。脚本会使用 Alpine 的 OpenRC `iptables`/`ip6tables` 服务保存规则。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/alpine_iptables_manager.sh -o /tmp/alpine_iptables_manager.sh && chmod +x /tmp/alpine_iptables_manager.sh && /tmp/alpine_iptables_manager.sh
```

### Alpine IPv4 防火墙加固备份脚本

文件：[`Alpine_firewall.sh`](./Alpine_firewall.sh)

适用于 Alpine Linux 的 IPv4 防火墙加固备份脚本。会安装 `iptables` 与 OpenRC 服务组件，重置规则后放行 SSH、HTTP、HTTPS、`8000`、`10521` 等 TCP 端口，以及 UDP `443`。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/Alpine_firewall.sh -o /tmp/Alpine_firewall.sh && chmod +x /tmp/Alpine_firewall.sh && /tmp/Alpine_firewall.sh
```

### FreeBSD PF 防火墙管理

文件：[`pf_manager.sh`](./pf_manager.sh)

适用于 FreeBSD PF 的交互式防火墙管理工具（已在 FreeBSD 15 真机全菜单实测）。规则放在独立 anchor 里，不冲掉原有 NAT/rdr 等规则；支持维护 TCP/UDP 开放端口（可限来源）、自动保留当前 SSH 端口且不可误关、持久化黑名单与手动封禁/解封、过期释放、pflog 拦截日志，以及每 10 分钟自动过期+落盘的 cron。菜单 13 集成 fail2ban（保护 SSH，封禁走 PF anchor 与手动黑名单分开，阈值可调）与白名单（常用出口 IP 不误封，同步 fail2ban ignoreip）。首次接管、关端口、重置等危险变更带 120 秒自动回滚防锁死：新规则先真正生效，120 秒内必须在本会话输入 yes 确认保留，超时或直接回车就自动恢复变更前配置。确认前建议另开一个终端实测 SSH 能登录，再回来确认——就算新规则把自己关在门外，2 分钟后也会自动恢复，不用进 VNC 救。

```sh
fetch -o /root/pf-manager.sh https://raw.githubusercontent.com/hanigege/scripts/main/pf_manager.sh && chmod 700 /root/pf-manager.sh && /root/pf-manager.sh
```

### Linux 防火墙 + fail2ban 管理

文件：[`linux_firewall_manager.sh`](./linux_firewall_manager.sh)

适用于 Debian/Ubuntu/Alpine 的交互式防火墙管理，nftables 后端（独立 table，不冲 Docker 规则，只管入站）。菜单与 FreeBSD 版 pf_manager 对齐：开放/关闭端口（TCP/UDP/端口段/限来源）、黑名单封解与过期、重置仅保留 SSH、日志查看；菜单 13 是 fail2ban 一键安装/启用/停用/卸载、阈值设置、封禁名单与解封，外加白名单防误封（同步 fail2ban ignoreip）。普通用户可直接运行（内部 sudo），SSH 端口自动探测保活，危险变更带 120 秒自动回滚防锁死：新规则先生效，120 秒内输入 yes 才保留，超时自动恢复变更前配置；确认前另开终端实测 SSH 登录。隔离干跑通过，Linux 真机待补测。

```sh
curl -fsSL -o linux_firewall_manager.sh https://raw.githubusercontent.com/hanigege/scripts/main/linux_firewall_manager.sh && bash linux_firewall_manager.sh
```

### Debian/Ubuntu SSL 证书申请

文件：[`ssl.sh`](./ssl.sh)

适用于 Debian/Ubuntu/CentOS/RHEL 的 Let's Encrypt 证书申请脚本。使用 `acme.sh` 的 standalone 模式申请证书，证书默认安装到 `/etc/ssl/<domain>/`，并配置自动续期。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/ssl.sh -o /tmp/ssl.sh && chmod +x /tmp/ssl.sh && sudo /tmp/ssl.sh
```

### Alpine SSL 证书申请备份脚本

文件：[`ssl_alpine.sh`](./ssl_alpine.sh)

适用于 Alpine Linux 的 Let's Encrypt 证书申请备份脚本。使用 `acme.sh` standalone 模式申请证书，证书默认安装到 `/etc/ssl/<domain>/`，并通过 OpenRC 处理 `nginx` 停止、启动和重载。

```sh
apk add --no-cache bash curl && curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/ssl_alpine.sh -o /tmp/ssl_alpine.sh && chmod +x /tmp/ssl_alpine.sh && bash /tmp/ssl_alpine.sh
```

### Docker 配置安装包

文件：[`docker.sh`](./docker.sh)

这是一个 Makeself 自解压安装包，包内文件以明文放在 [`docker/`](./docker/) 目录（`install.sh`、`lib.sh`、`daemon.json`，以及官方 Docker 安装脚本快照 `get-docker.sh`），可先审阅源码再运行。可先用 `--info`、`--list`、`--check` 查看和校验，再以 root 执行安装。`docker.sh` 的 SHA256：`41277a4ac9e7293e44021e85a3fae884f51772c30cd23afbc09e7b27008fc7a1`，下载后可用 `sha256sum docker.sh` 核对。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/docker.sh -o /tmp/docker.sh && chmod +x /tmp/docker.sh && /tmp/docker.sh --check && sudo /tmp/docker.sh
```


### 新机器初始化

文件：[`server_setup.sh`](./server_setup.sh)

交互式菜单，一键全部或分别安装：系统基础（时区改 Asia/Shanghai、释放 53 端口）、SSH（GitHub 公钥导入、改端口默认 10521 可改、安全加固）、tmux（安装+配置）、Neovim（安装+格式化配置）、中文语言环境。支持 Debian/Ubuntu、Alpine。root 与普通用户均可运行：普通用户特权步骤内部 `sudo` 提权，SSH 公钥装该用户并禁 root 登录，tmux/Neovim 配置写该用户家目录；root 运行则公钥装 root。Alpine 新机先 `apk add bash curl`。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/server_setup.sh -o /tmp/server_setup.sh && bash /tmp/server_setup.sh
```

### FlClash 脚本

文件：[`clash/FlClash.js`](./clash/FlClash.js)

使用方法：FlClash → 工具 → 进阶配置 → 脚本 → 添加 → 外部获取，导入下面任一链接，在订阅覆写里点选脚本，重启连接生效。

- 简单版：`https://raw.githubusercontent.com/hanigege/scripts/main/clash/FlClash.js`
- 完整版：`https://raw.githubusercontent.com/hanigege/scripts/main/clash/FlClash-full.js`

## English

### Linux non-root SSH hardening

File: [`linux_user_ssh_harden.sh`](./linux_user_ssh_harden.sh)

One-shot SSH hardening for a non-root Linux user (Debian/Ubuntu, Alpine), for systems where root login is disabled and only a regular account (e.g. the cloud default `ubuntu`/`debian`) is available. Interactively imports GitHub public keys (with fingerprint confirmation), changes the SSH port (default `10521`), disables password login, disables root login, and allows only that user. Run it as the regular user; privileged steps use `sudo` internally. It refuses to run as root and points to `server_setup.sh` instead.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/linux_user_ssh_harden.sh -o /tmp/linux_user_ssh_harden.sh && bash /tmp/linux_user_ssh_harden.sh
```

### FreeBSD SSH hardening

File: [`freebsd_user_ssh_harden.sh`](./freebsd_user_ssh_harden.sh)

Interactive FreeBSD SSH manager with three modes: 1) key hardening (pick the login user; regular user disables root, root gets key-only login; imports GitHub keys, changes port, disables passwords), 2) enable root password login while keeping regular users, 3) enable root password login and disable regular users, 4) install tmux + Neovim with config. Download with the built-in `fetch`; run as root to configure any user, or as a regular user with `sudo`.

```sh
fetch -o /tmp/freebsd_user_ssh_harden.sh https://raw.githubusercontent.com/hanigege/scripts/main/freebsd_user_ssh_harden.sh && sh /tmp/freebsd_user_ssh_harden.sh
```






### Debian/Ubuntu iptables manager

File: [`iptables_manager.sh`](./iptables_manager.sh)

Interactive iptables manager for Debian/Ubuntu. It can view rules, open ports, block IP addresses, delete rules, persist rules, apply a hardened baseline, and reset the firewall to an open emergency mode.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/iptables_manager.sh -o /tmp/iptables_manager.sh && chmod +x /tmp/iptables_manager.sh && sudo /tmp/iptables_manager.sh
```

### Alpine iptables manager

File: [`alpine_iptables_manager.sh`](./alpine_iptables_manager.sh)

Interactive iptables manager for Alpine Linux. It can view rules, open ports, block IP/CIDR ranges, delete rules, persist rules, apply an SSH-preserving hardened baseline, and reset the firewall to an open emergency mode. Rules are saved through Alpine's OpenRC `iptables`/`ip6tables` services.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/alpine_iptables_manager.sh -o /tmp/alpine_iptables_manager.sh && chmod +x /tmp/alpine_iptables_manager.sh && /tmp/alpine_iptables_manager.sh
```

### Alpine IPv4 firewall hardening backup

File: [`Alpine_firewall.sh`](./Alpine_firewall.sh)

Alpine Linux IPv4 firewall hardening backup script. It installs `iptables` and OpenRC service support, resets rules, then allows SSH, HTTP, HTTPS, TCP `8000`, TCP `10521`, and UDP `443`.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/Alpine_firewall.sh -o /tmp/Alpine_firewall.sh && chmod +x /tmp/Alpine_firewall.sh && /tmp/Alpine_firewall.sh
```

### FreeBSD PF firewall manager

File: [`pf_manager.sh`](./pf_manager.sh)

Interactive PF firewall manager for FreeBSD (verified on a real FreeBSD 15 host). Rules live in a dedicated anchor without clobbering existing NAT/rdr rules; manages TCP/UDP allowed ports, always keeps the current SSH port open, maintains a persistent blacklist with ban/unban and expiry, pflog logging, a 10-minute blacklist sync cron, plus menu 13 fail2ban integration (SSH protection, PF-anchor bans separate from the manual blacklist, tunable thresholds) and a whitelist synced to fail2ban ignoreip. Risky changes (first takeover, closing ports, reset) arm a 120-second auto-rollback: new rules take effect first, you must type yes within 120 seconds to keep them, otherwise the previous config is restored automatically. Test SSH login in a second terminal before confirming.

```sh
fetch -o /root/pf-manager.sh https://raw.githubusercontent.com/hanigege/scripts/main/pf_manager.sh && chmod 700 /root/pf-manager.sh && /root/pf-manager.sh
```

### Linux firewall + fail2ban manager

File: [`linux_firewall_manager.sh`](./linux_firewall_manager.sh)

Interactive nftables firewall manager for Debian/Ubuntu/Alpine (dedicated table, Docker-safe, inbound only), menu aligned with the FreeBSD pf_manager: ports, blacklist, reset, logs, plus menu 13 fail2ban one-click install/enable/disable/uninstall, thresholds, ban list, and a whitelist synced to ignoreip. Runs as a regular user via sudo; SSH port auto-kept; risky changes arm a 120-second auto-rollback (type yes to keep, timeout restores the previous config; test SSH in a second terminal first). Dry-run verified; real-machine test pending.

```sh
curl -fsSL -o linux_firewall_manager.sh https://raw.githubusercontent.com/hanigege/scripts/main/linux_firewall_manager.sh && bash linux_firewall_manager.sh
```

### Debian/Ubuntu SSL certificate issuer

File: [`ssl.sh`](./ssl.sh)

Let's Encrypt certificate helper for Debian/Ubuntu/CentOS/RHEL. It uses `acme.sh` standalone mode, installs certificates under `/etc/ssl/<domain>/`, and configures automatic renewal.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/ssl.sh -o /tmp/ssl.sh && chmod +x /tmp/ssl.sh && sudo /tmp/ssl.sh
```

### Alpine SSL certificate issuer backup

File: [`ssl_alpine.sh`](./ssl_alpine.sh)

Alpine Linux Let's Encrypt certificate helper backup script. It uses `acme.sh` standalone mode, installs certificates under `/etc/ssl/<domain>/`, and uses OpenRC hooks for stopping, starting, and reloading `nginx`.

```sh
apk add --no-cache bash curl && curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/ssl_alpine.sh -o /tmp/ssl_alpine.sh && chmod +x /tmp/ssl_alpine.sh && bash /tmp/ssl_alpine.sh
```

### Docker configuration installer

File: [`docker.sh`](./docker.sh)

A Makeself self-extracting installer; its contents are available in plain text under [`docker/`](./docker/) (`install.sh`, `lib.sh`, `daemon.json`, and a snapshot of the official Docker install script as `get-docker.sh`) for review before running. Inspect it with `--info`, list bundled files with `--list`, and verify it with `--check`, then run it as root. SHA256 of `docker.sh`: `41277a4ac9e7293e44021e85a3fae884f51772c30cd23afbc09e7b27008fc7a1`.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/docker.sh -o /tmp/docker.sh && chmod +x /tmp/docker.sh && /tmp/docker.sh --check && sudo /tmp/docker.sh
```

### New server setup

File: [`server_setup.sh`](./server_setup.sh)

Interactive menu to install everything at once or separately: system basics (Asia/Shanghai timezone, freeing port 53), SSH (GitHub public key import, port change, hardening), tmux, Neovim, and Chinese locale. Supports Debian/Ubuntu and Alpine. Runs as root or as a regular user (privileged steps use `sudo`; SSH keys go to that user with root login disabled, tmux/Neovim config goes to that user's home).

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/server_setup.sh -o /tmp/server_setup.sh && bash /tmp/server_setup.sh
```

