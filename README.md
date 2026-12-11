# hanigege/scripts

常用服务器运维脚本集合，覆盖 SSH 密钥登录、Alpine/Debian/Ubuntu iptables 防火墙、FreeBSD PF 防火墙、SSL 证书申请和 Docker 配置安装等场景。

Most scripts are interactive server operation helpers for SSH key login, Alpine/Debian/Ubuntu iptables, FreeBSD PF, SSL certificate issuing, and Docker configuration.

## 使用前请注意

- 建议先在测试机或新 SSH 会话中运行，确认不会锁死当前连接。
- SSH 和防火墙脚本会修改系统配置并重启服务，执行前请确认你有备用登录方式。
- 一键命令会从 `main` 分支下载最新脚本并立即执行。需要审计时，请先打开对应源码链接阅读。
- FreeBSD 推荐使用系统自带 `fetch`；Linux 推荐使用 `curl`。

## 中文说明

### Alpine root SSH 密钥管理

文件：[`alpine_root_ssh_key_manage.sh`](./alpine_root_ssh_key_manage.sh)

适用于 Alpine Linux 的 root 账户 SSH 密钥登录管理。支持生成 ED25519 密钥、手动导入公钥、从 GitHub 导入公钥、编辑和查看 `authorized_keys`，并关闭密码及键盘交互认证、SSH 转发和 X11 转发。支持 `ChannelTimeout` 的 OpenSSH 版本会在 session 空闲 10 分钟后断开；旧版本只检测失联客户端。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/alpine_root_ssh_key_manage.sh -o /tmp/alpine_root_ssh_key_manage.sh && chmod +x /tmp/alpine_root_ssh_key_manage.sh && /tmp/alpine_root_ssh_key_manage.sh
```

### Alpine 普通用户 SSH 密钥管理

文件：[`alpine_user_ssh_key_manage.sh`](./alpine_user_ssh_key_manage.sh)

适用于 Alpine Linux 当前普通用户的 SSH 密钥登录管理。支持生成 ED25519 密钥、手动导入公钥、从 GitHub 导入公钥，只管理当前用户的 `~/.ssh/authorized_keys`，不会修改系统 SSH 配置。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/alpine_user_ssh_key_manage.sh -o /tmp/alpine_user_ssh_key_manage.sh && chmod +x /tmp/alpine_user_ssh_key_manage.sh && /tmp/alpine_user_ssh_key_manage.sh
```

### Ubuntu SSH 密钥管理

文件：[`ubuntu_ssh_key_manage.sh`](./ubuntu_ssh_key_manage.sh)

适用于 Ubuntu/Debian 系统的 root SSH 密钥登录管理。支持生成 ED25519 密钥、导入现有公钥、从 GitHub 导入公钥，并禁用密码、键盘交互、SSH 转发和 X11 转发。支持 `ChannelTimeout` 的 OpenSSH 版本会在 session 空闲 10 分钟后断开；旧版本只检测失联客户端。应用前会校验 `sshd` 配置，并保留配置备份。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/ubuntu_ssh_key_manage.sh -o /tmp/ubuntu_ssh_key_manage.sh && chmod +x /tmp/ubuntu_ssh_key_manage.sh && sudo /tmp/ubuntu_ssh_key_manage.sh
```

### FreeBSD root SSH 管理

文件：[`freebsd_ssh_key_manage.sh`](./freebsd_ssh_key_manage.sh)

适用于 FreeBSD root 账户的 SSH 登录模式管理。支持生成密钥、导入公钥、从 GitHub 导入公钥、查看/编辑 `authorized_keys`，也支持恢复到仅密码登录模式。密钥与密码模式均关闭 SSH 转发和 X11 转发。支持 `ChannelTimeout` 的 OpenSSH 版本会在 session 空闲 10 分钟后断开；旧版本只检测失联客户端。

```sh
fetch -o /tmp/freebsd_ssh_key_manage.sh https://raw.githubusercontent.com/hanigege/scripts/main/freebsd_ssh_key_manage.sh && chmod +x /tmp/freebsd_ssh_key_manage.sh && sh /tmp/freebsd_ssh_key_manage.sh
```

### FreeBSD 普通用户 SSH 管理

文件：[`freebsd_user_ssh_manager.sh`](./freebsd_user_ssh_manager.sh)

适用于 FreeBSD 普通用户的 SSH 登录管理。运行后先选择目标普通用户，再为该用户生成或导入公钥；脚本会禁用 root 登录和密码登录，并关闭 SSH 转发和 X11 转发。支持 `ChannelTimeout` 的 OpenSSH 版本会在 session 空闲 10 分钟后断开；旧版本只检测失联客户端。

```sh
fetch -o /tmp/freebsd_user_ssh_manager.sh https://raw.githubusercontent.com/hanigege/scripts/main/freebsd_user_ssh_manager.sh && chmod +x /tmp/freebsd_user_ssh_manager.sh && sh /tmp/freebsd_user_ssh_manager.sh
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

适用于 FreeBSD PF 的交互式防火墙管理工具。支持维护 TCP/UDP 开放端口、自动保留当前 SSH 端口、持久化黑名单、手动封禁/解封 IP，以及安装每日自动释放过期黑名单任务。

```sh
fetch -o /root/pf-manager.sh https://raw.githubusercontent.com/hanigege/scripts/main/pf_manager.sh && chmod 700 /root/pf-manager.sh && /root/pf-manager.sh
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

交互式菜单，一键全部或分别安装：SSH（GitHub 公钥导入、改端口、安全加固）、tmux（安装+配置）、Neovim（安装+格式化配置）。支持 Debian/Ubuntu、Alpine，SSH 模块需 root。

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/server_setup.sh -o /tmp/server_setup.sh && bash /tmp/server_setup.sh
```

### FlClash 脚本

文件：[`clash/FlClash.js`](./clash/FlClash.js)

使用方法：FlClash → 工具 → 进阶配置 → 脚本 → 添加 → 外部获取，导入下面任一链接，在订阅覆写里点选脚本，重启连接生效。

- 简单版：`https://raw.githubusercontent.com/hanigege/scripts/main/clash/FlClash.js`
- 完整版：`https://raw.githubusercontent.com/hanigege/scripts/main/clash/FlClash-full.js`

## English

### Alpine root SSH key manager

File: [`alpine_root_ssh_key_manage.sh`](./alpine_root_ssh_key_manage.sh)

Interactive SSH key manager for the Alpine Linux root account. It can generate an ED25519 key pair, import an existing public key, import keys from GitHub, edit/view `authorized_keys`, and disable password and keyboard-interactive login, forwarding, and X11. OpenSSH versions that support `ChannelTimeout` disconnect idle sessions after 10 minutes; older versions only detect unresponsive clients.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/alpine_root_ssh_key_manage.sh -o /tmp/alpine_root_ssh_key_manage.sh && chmod +x /tmp/alpine_root_ssh_key_manage.sh && /tmp/alpine_root_ssh_key_manage.sh
```

### Alpine user SSH key manager

File: [`alpine_user_ssh_key_manage.sh`](./alpine_user_ssh_key_manage.sh)

Interactive SSH key manager for the current non-root Alpine Linux user. It can generate an ED25519 key pair and import public keys manually or from GitHub. It only manages the current user's `~/.ssh/authorized_keys` and does not modify system SSH server settings.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/alpine_user_ssh_key_manage.sh -o /tmp/alpine_user_ssh_key_manage.sh && chmod +x /tmp/alpine_user_ssh_key_manage.sh && /tmp/alpine_user_ssh_key_manage.sh
```

### Ubuntu SSH key manager

File: [`ubuntu_ssh_key_manage.sh`](./ubuntu_ssh_key_manage.sh)

Interactive SSH key manager for Ubuntu/Debian servers. It can generate/import keys and harden `sshd_config` by disabling password and keyboard-interactive authentication, forwarding, and X11. OpenSSH versions that support `ChannelTimeout` disconnect idle sessions after 10 minutes; older versions only detect unresponsive clients. It validates the configuration and keeps a backup before applying changes.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/ubuntu_ssh_key_manage.sh -o /tmp/ubuntu_ssh_key_manage.sh && chmod +x /tmp/ubuntu_ssh_key_manage.sh && sudo /tmp/ubuntu_ssh_key_manage.sh
```

### FreeBSD root SSH manager

File: [`freebsd_ssh_key_manage.sh`](./freebsd_ssh_key_manage.sh)

Interactive SSH login manager for the FreeBSD root account. It can generate/import keys, import keys from GitHub, view/edit `authorized_keys`, and switch back to password-only login if needed. Both modes disable forwarding and X11. OpenSSH versions that support `ChannelTimeout` disconnect idle sessions after 10 minutes; older versions only detect unresponsive clients.

```sh
fetch -o /tmp/freebsd_ssh_key_manage.sh https://raw.githubusercontent.com/hanigege/scripts/main/freebsd_ssh_key_manage.sh && chmod +x /tmp/freebsd_ssh_key_manage.sh && sh /tmp/freebsd_ssh_key_manage.sh
```

### FreeBSD user SSH manager

File: [`freebsd_user_ssh_manager.sh`](./freebsd_user_ssh_manager.sh)

Interactive SSH manager for a selected non-root FreeBSD user. It can generate/import keys for that user and apply a stricter policy that disables root and password login, forwarding, and X11. OpenSSH versions that support `ChannelTimeout` disconnect idle sessions after 10 minutes; older versions only detect unresponsive clients.

```sh
fetch -o /tmp/freebsd_user_ssh_manager.sh https://raw.githubusercontent.com/hanigege/scripts/main/freebsd_user_ssh_manager.sh && chmod +x /tmp/freebsd_user_ssh_manager.sh && sh /tmp/freebsd_user_ssh_manager.sh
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

Interactive PF firewall manager for FreeBSD. It keeps the current SSH TCP port open, manages TCP/UDP allowed ports, maintains a persistent blacklist, bans/unbans IPs, and can install a daily blacklist expiration cron job.

```sh
fetch -o /root/pf-manager.sh https://raw.githubusercontent.com/hanigege/scripts/main/pf_manager.sh && chmod 700 /root/pf-manager.sh && /root/pf-manager.sh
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

Interactive menu to install everything at once or separately: SSH (GitHub public key import, port change, hardening), tmux (install + config), Neovim (install + formatting config). Supports Debian/Ubuntu and Alpine; the SSH module needs root.

```sh
curl -fsSL https://raw.githubusercontent.com/hanigege/scripts/main/server_setup.sh -o /tmp/server_setup.sh && bash /tmp/server_setup.sh
```

