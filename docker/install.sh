#!/usr/bin/env sh

set -e

. ./lib.sh

if [ "$(id -u)" -ne 0 ]; then
    err "请以 root 运行本脚本"
    exit 1
fi

case "$_system_type" in
    debian|redhat|alpine) ;;
    *)
        err "不支持的系统类型: $_system_type，已中止，未做任何修改"
        exit 1
        ;;
esac

setup_docker() {
    step "Install docker..."
    case "$_system_type" in
        debian|redhat)
            sh get-docker.sh
            systemctl enable docker
            ;;
        alpine)
            apk add docker docker-cli-compose
            rc-update add docker default
            ;;
    esac
}

setup_config() {
    step "Update docker daemon config..."
    mkdir -p /etc/docker
    if [ -f /etc/docker/daemon.json ]; then
        _bak="/etc/docker/daemon.json.bak.$(date +%Y%m%d%H%M%S)"
        cp -a /etc/docker/daemon.json "$_bak"
        step "原 daemon.json 已备份到 $_bak"
    fi
    step "注意: daemon.json 将 data-root 设为 /data/docker，原有容器/镜像在其它目录时重启后将看不到，请确认已迁移或备份"
    cp -f daemon.json /etc/docker/daemon.json

    case "$_system_type" in
        debian|redhat)
            systemctl restart docker
            ;;
        alpine)
            rc-service docker restart || rc-service docker start
            ;;
    esac
}

setup_package_pin() {
    step "Pin docker packages..."
    case "$_system_type" in
        debian)
            apt-mark hold 'docker-*' containerd.io
            ;;
        redhat)
            yum install -y -q yum-plugin-versionlock
            yum versionlock add 'docker-*' containerd.io
            ;;
        alpine)
            ;;
    esac
}

fbi
setup_docker
setup_config
setup_package_pin
