#!/usr/bin/env sh

_timestamp=$(date "+%Y%m%d%H%M%S")

_step_counter=${_step_counter:-0}
_indent_level=${_indent_level:-0}

step() {
    indent=""
    i=0
    while [ $i -lt $_indent_level ]; do
        indent="$indent    "
        i=$((i + 1))
    done

    if [ $_indent_level -eq 0 ]; then
        _step_counter=$(( _step_counter + 1 ))
        printf '\033[1;36m%s%d) %s\033[0m\n' "$indent" $_step_counter "$@" >&2
    else
        printf '\033[1;36m%s+ %s\033[0m\n' "$indent" "$@" >&2
    fi
}

sub_step() {
    _indent_level=$(( _indent_level + 1 ))
    step "$@"
    _indent_level=$(( _indent_level - 1 ))
}

sub_step_run() {
    _indent_level=$(( _indent_level + 1 ))
    export _indent_level
    sh "$@"
    _indent_level=$(( _indent_level - 1 ))
}

err() {
    printf '\033[1;35mERROR: %s\033[0m\n' "$@" >&2
}

system_type() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release

        case "$ID" in
            ubuntu|debian|raspbian) echo -n "debian";;
            rhel|centos|fedora) echo -n "redhat";;
            alpine) echo -n "alpine";;
            *) echo -n "unknown";;
        esac
        return
    fi
    echo -n "unknown"
}
_system_type="$(system_type)"

fbi() {
    countdown=5

    clear
    printf "\n\n"
    printf "    ███████╗██████╗ ██╗    ██╗    ██╗ █████╗ ██████╗ ███╗   ██╗██╗███╗   ██╗ ██████╗     \n"
    printf "    ██╔════╝██╔══██╗██║    ██║    ██║██╔══██╗██╔══██╗████╗  ██║██║████╗  ██║██╔════╝     \n"
    printf "    █████╗  ██████╔╝██║    ██║ █╗ ██║███████║██████╔╝██╔██╗ ██║██║██╔██╗ ██║██║  ███╗    \n"
    printf "    ██╔══╝  ██╔══██╗██║    ██║███╗██║██╔══██║██╔══██╗██║╚██╗██║██║██║╚██╗██║██║   ██║    \n"
    printf "    ██║     ██████╔╝██║    ╚███╔███╔╝██║  ██║██║  ██║██║ ╚████║██║██║ ╚████║╚██████╔╝    \n"
    printf "    ╚═╝     ╚═════╝ ╚═╝     ╚══╝╚══╝ ╚═╝  ╚═╝╚═╝  ╚═╝╚═╝  ╚═══╝╚═╝╚═╝  ╚═══╝ ╚═════╝     \n"
    printf "\n\n"
    printf "                请确认您已备份相关数据文件, 本脚本将会在 ${countdown}s 后执行...         \n"
    printf "\n\n"

    while [ $countdown -gt 0 ]; do
        printf "确认倒计时: ${countdown}s...\033[0K\r"
        sleep 1
        countdown=$(($countdown - 1))
    done
}
