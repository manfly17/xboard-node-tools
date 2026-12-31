#!/usr/bin/env bash
# shellcheck shell=bash
#
# Linux VPS 系统清理工具
# Version: 4.6-r4
# Base version: 4.6
# Revision: 4
#
# Debian / Ubuntu / CentOS Linux / CentOS Stream
# 按系统标识、包管理器和本地命令判断能力，不限制发行版本号。
# Debian / Ubuntu     amd64 / arm64 / armhf / ppc64el / s390x
# CentOS              x86_64 / aarch64 / ppc64le / s390x
# 以上为常见架构。其他架构沿用本机包管理器报告的名称。
# 需要 Bash 4+。逐项扫描需要 Python 3.6+ 和可读取的 /proc。
# 仅 systemd 定时器管理要求运行中的 systemd，Docker 清理限本机默认服务。
#
# --check 只检查环境。--preview 预览深度清理，不删除系统文件。
# 深度清理沿用 4.4 范围，包括指定活动日志及登录记录。清理前请备份。
# 安全清理沿用 4.5 策略。预览、锁、复核及 Docker 数据卷保护保持不变。
# 定时任务不卸载软件。手动卸载依赖或可选插件需要单独确认。
#
if [ -z "${BASH_VERSION:-}" ]; then
    printf '%s\n' '请使用 bash 运行此脚本。' >&2
    exit 1
fi
if (( BASH_VERSINFO[0] < 4 )); then
    printf '%s\n' '需要 Bash 4 或更高版本。' >&2
    exit 1
fi

set -Eeuo pipefail
readonly SCRIPT_VERSION="4.6-r4"
readonly SCRIPT_NAME="Linux VPS 系统清理工具"
export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin
export SYSTEMD_PAGER=cat SYSTEMD_COLORS=0
unset CDPATH BASH_ENV ENV PYTHONPATH PYTHONHOME APT_CONFIG GLOBIGNORE
umask 027

CLEANUP_LOCK_HELD=0
SYSCLEAN_WORK=""
SYSCLEAN_SCAN_LIMITATION=0
readonly SAFE_DAYS=7 DEEP_DAYS=0 LOG_DAYS=7
RUNTIME_DIR=/run
if [[ ! -d "$RUNTIME_DIR" && -d /var/run && ! -L /var/run ]]; then RUNTIME_DIR=/var/run; fi
readonly RUNTIME_DIR
readonly CLEANUP_LOCK_FILE="$RUNTIME_DIR/sys-clean.lock"
readonly SCHEDULE_LOCK_FILE="$RUNTIME_DIR/sys-clean-units.lock"
readonly UNIT_DIR=/etc/systemd/system
readonly SCHEDULE_UNIT_PREFIX=sys-clean-sched
readonly SCHEDULE_LOG_DIR=/var/log/sys-clean

# ── 终端显示 ────────────────────────────────────────────

# 统一界面规范：标题/选项使用青色，提示使用蓝色，成功使用绿色，
# 警告使用黄色，错误使用红色；非交互输出自动禁用颜色。
UI_WIDTH=66
UI_C_TITLE='1;36' UI_C_SECTION='1' UI_C_MENU='1;36'
UI_C_INFO=36 UI_C_SUCCESS='1;32' UI_C_WARNING='1;33' UI_C_ERROR='1;31'
UI_PICK='' UI_ASK='' UI_END=''
MENU_BACK=0

ui_init() {
    local cols="${COLUMNS:-}"
    if [[ -t 1 && ! "$cols" =~ ^[1-9][0-9]{1,3}$ ]]; then
        cols="$(tput cols 2>/dev/null)" || cols=""
    fi
    if [[ "$cols" =~ ^[1-9][0-9]{1,3}$ ]] && (( cols < UI_WIDTH )); then
        UI_WIDTH="$cols"
        if (( UI_WIDTH < 24 )); then UI_WIDTH=24; fi
    fi
    if [[ -t 2 && -n "${TERM:-}" && "$TERM" != dumb && ! ${NO_COLOR+x} ]]; then
        UI_PICK=$'\033['"${UI_C_TITLE}"'m'
        UI_ASK=$'\033['"${UI_C_WARNING}"'m'
        UI_END=$'\033[0m'
    fi
}

ui_color_enabled() {
    [[ -t 1 && -n "${TERM:-}" && "$TERM" != dumb && ! ${NO_COLOR+x} ]]
}

ui_clear() {
    if [[ -t 0 ]] && ui_color_enabled; then clear 2>/dev/null || :; fi
}

# 标签只使用汉字和 ASCII，按终端显示列数补空格。
ui_pad() {
    local LC_ALL=C wide
    wide="${1//[[:print:]]/}"
    printf -v padded '%-*s' "$(($2 + ${#wide} / 3))" "$1"
}

# 只对窄屏终端折行，避免分割 UTF-8 字符。文件和管道保留整行。
ui_wrap() {
    local LC_ALL=C msg="$1" pad="$2" width=$((UI_WIDTH - $2))
    if [[ ! -t 1 ]] || (( ${#msg} <= width )) || ! command -v awk >/dev/null; then
        printf '%s\n' "$msg"
        return
    fi
    LC_ALL=C awk -v width="$width" -v pad="$pad" '
        function newline() {printf "\n%*s",pad,""; used=0}
        function flush( i) {
            if (!size) return
            if (used && used+size>width) newline()
            for (i=1;i<=size;i++) {
                if (used>=width) newline()
                printf "%s",substr(buf,i,1)
                used++
            }
            buf=""; size=0
        }
        {
            for(i=1;i<=length($0);i+=n) {
                c=substr($0,i,1)
                n=(c<"\200" ? 1 : (c<"\340" ? 2 : (c<"\360" ? 3 : 4)))
                if (n==1 && c!=" ") {buf=buf c; size++; continue}
                flush()
                if (c==" " && used>=width) continue
                w=(n>=3 ? 2 : 1)
                # 避免让句末标点单独落到下一行。
                after=substr($0,i+n,3)
                pair=(after=="，" || after=="。" || after=="、" || after=="）" || after=="？")
                if (used+w>width || (pair && used && used+w+2>width)) newline()
                printf "%s",substr($0,i,n)
                used+=w
            }
            flush(); print ""; used=0
        }
    ' <<< "$msg"
}

ui_paint() {
    if [[ -n "$1" ]] && ui_color_enabled; then
        printf '\033[%sm%s\033[0m' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}

ui_line() {
    local LC_ALL=C label="$2" tail="${3:-}" prefix="${4:-}" wide width
    wide="${label//[[:print:]]/}${prefix//[[:print:]]/}"
    width=$((2 + ${#label} + ${#prefix} - ${#wide} / 3))
    printf '  '
    if [[ -t 1 ]] && (( width > UI_WIDTH )); then
        ui_wrap "$prefix$label$tail" 2
        return
    fi
    printf '%s' "$prefix"
    ui_paint "$1" "$label"
    if [[ -z "$tail" ]]; then
        printf '\n'
    elif (( width > UI_WIDTH - 10 )) && [[ -t 1 ]]; then
        printf '\n    '
        ui_wrap "${tail#"${tail%%[! ]*}"}" 4
    elif [[ "$tail" == '  '* ]]; then
        printf '  '
        ui_wrap "${tail:2}" "$((width+2))"
    else
        ui_wrap "$tail" "$width"
    fi
}

ui_rule() {
    local rule
    printf -v rule '%*s' "$((UI_WIDTH-2))" ''
    ui_line 2 "${rule// /-}"
}

ui_title()   { printf '\n'; ui_line "$UI_C_TITLE" "$1" "${2:+  $2}"; ui_rule; }
ui_section() { ui_line "$UI_C_SECTION" "$1" "${2:+  $2}"; }
info()       { ui_line "$UI_C_INFO" '[提示]' "  $*"; }
log()        { ui_line "$UI_C_SUCCESS" '[完成]' "  $*"; }
warn()       { ui_line "$UI_C_WARNING" '[注意]' "  $*" >&2; }
err()        { ui_line "$UI_C_ERROR" '[错误]' "  $*" >&2; }
fail()       { ui_line "$UI_C_ERROR" '[失败]' "  $*" >&2; }
cancelled()  { ui_line "$UI_C_INFO" '[取消]' "  $*" >&2; }
ui_note()    { printf '  '; ui_wrap "$*" 2; }

ui_field() {
    local LC_ALL=C padded wide cols="${field_width:-12}"
    wide="${1//[[:print:]]/}"
    if (( ${#1} - ${#wide}/3 >= cols )); then
        cols=$(( ${#1} - ${#wide}/3 + 2 ))
    fi
    ui_pad "$1" "$cols"
    wide="${2//[[:print:]]/}"
    if [[ -t 1 ]] && (( 2 + cols + ${#2} - ${#wide}/3 > UI_WIDTH )); then
        if (( UI_WIDTH < 36 || cols > UI_WIDTH - 14 )); then
            printf '  %s\n    ' "$1"
            ui_wrap "$2" 4
        else
            printf '  %s' "$padded"
            ui_wrap "$2" "$((2+cols))"
        fi
    else
        printf '  %s' "$padded"
        ui_paint "${3:-}" "$2"
        printf '\n'
    fi
}

ui_status() {
    local text="${2:-未知}" color=''
    case "$text" in
        active) text=运行中; color=32 ;;
        inactive) text=未运行; color=33 ;;
        failed) text=运行失败; color='1;31' ;;
        activating) text=启动中 ;;
        deactivating) text=停止中 ;;
        已启用|可用) color=32 ;;
        已停用|已屏蔽|未安装|不可用) color=33 ;;
    esac
    ui_field "$1" "$text" "$color"
}

ui_item() {
    local padded color="$UI_C_MENU"
    if [[ "$1" == 0 ]]; then color='1'; fi
    if [[ -z "${3:-}" ]]; then
        ui_line "$color" "[$1]" "  $2"
    elif (( UI_WIDTH < 56 )); then
        ui_line "$color" "[$1]" "  $2"
        printf '       '
        ui_wrap "$3" 7
    else
        ui_pad "$2" 16
        printf '  '
        ui_paint "$color" "[$1]"
        printf '  %s' "$padded"
        ui_wrap "$3" 23
    fi
}

pause() {
    if (( MENU_BACK )); then MENU_BACK=0; return 0; fi
    printf '\n'
    read -r -p "  ${UI_PICK}按回车返回${UI_END}  " _ || :
}

confirm() {
    local answer
    if ! read -r -p "  ${UI_ASK}${1:-确认执行？} [y/N]${UI_END} > " answer; then
        return 1
    fi
    case "${answer,,}" in y|yes) return 0 ;; *) return 1 ;; esac
}

format_size() {
    [[ "${1:-}" =~ ^[0-9]+$ ]] || { echo "0B"; return 0; }
    if command -v numfmt >/dev/null 2>&1; then
        numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "${1}B"
    else
        echo "${1}B"
    fi
}

# 两把锁分别串行化清理与任务管理。固定描述符兼容早期 Bash 4。
private_directory() {
    local mode
    [[ -d "$1" && ! -L "$1" && -O "$1" ]] || return 1
    mode="$(stat -c %a -- "$1")" || return 1
    [[ "$mode" =~ ^[0-7]{3,4}$ ]] || return 1
    (( (8#$mode & 0022) == 0 ))
}

acquire_lock() {
    local file="$1" wait="$2" fd
    private_directory "$RUNTIME_DIR" || { err "运行目录权限异常，已停止操作。"; return 1; }
    if [[ -L "$file" || ( -e "$file" && ( ! -f "$file" || ! -O "$file" ) ) ]] ||
       { [[ -e "$file" ]] && [[ "$(stat -c %h -- "$file")" != 1 ]]; }; then
        err "锁文件不安全，已停止操作。"
        return 1
    fi
    command -v flock >/dev/null || { err "缺少 flock，无法安全加锁。"; return 1; }
    case "$file" in
        "$CLEANUP_LOCK_FILE") fd=8; exec 8>>"$file" || return 1 ;;
        "$SCHEDULE_LOCK_FILE") fd=9; exec 9>>"$file" || return 1 ;;
        *) return 1 ;;
    esac
    flock -w "$wait" "$fd" || { warn "其他任务正在运行或无法加锁，本次操作已跳过。"; return 1; }
}

clear_work() {
    if [[ "$SYSCLEAN_WORK" == "$RUNTIME_DIR"/sys-clean.???????? && -d "$SYSCLEAN_WORK" && ! -L "$SYSCLEAN_WORK" ]]; then
        rm -rf --one-file-system -- "$SYSCLEAN_WORK" || warn "临时清单未能清理。"
    fi
}

run_with_cleanup_lock() (
    # 定时任务已在打开日志之前持锁，组合模式不能再次申请同一把锁。
    if (( !CLEANUP_LOCK_HELD )); then
        acquire_lock "$CLEANUP_LOCK_FILE" 30 || exit 1
        CLEANUP_LOCK_HELD=1
    fi
    SYSCLEAN_WORK="$(mktemp -d "$RUNTIME_DIR/sys-clean.XXXXXXXX")" || exit 1
    trap 'clear_work' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    local rc=0
    "$@" || rc=$?
    exit "$rc"
)

# ==================================================
# 基础环境检查
# ==================================================

check_root() {
    if [[ "$EUID" -ne 0 ]]; then
        err "请使用 root 权限运行脚本。"
        exit 1
    fi
}

# 只读取发行版字段，不执行发行版文件中的任何代码。
read_release() {
    local key value
    while IFS='=' read -r key value || [[ -n "$key" ]]; do
        value="${value%$'\r'}"
        case "$value" in
            \"*\") value="${value:1:${#value}-2}" ;;
            \'*\') value="${value:1:${#value}-2}" ;;
        esac
        [[ "$value" != *[[:cntrl:]]* ]] || continue
        case "$key" in
            ID|DISTRIB_ID) ID="${value,,}" ;;
            VERSION_ID|DISTRIB_RELEASE) VERSION_ID="$value" ;;
            PRETTY_NAME|DISTRIB_DESCRIPTION) PRETTY_NAME="$value" ;;
            NAME) RELEASE_NAME="$value" ;;
        esac
    done <"$1"
}

check_system() {
    local file release
    ID="" VERSION_ID="" PRETTY_NAME="" RELEASE_NAME=""
    for file in /etc/os-release /usr/lib/os-release /etc/lsb-release; do
        [[ -r "$file" && -f "$file" ]] || continue
        read_release "$file" || return 1
        [[ -z "$ID" ]] || break
        VERSION_ID="" PRETTY_NAME="" RELEASE_NAME=""
    done
    if [[ -z "$ID" ]]; then
        for file in /etc/centos-release /etc/redhat-release; do
            [[ -r "$file" ]] || continue
            release="$(head -n 1 "$file")" || return 1
            if [[ "$release" =~ ^CentOS[[:space:]] && "$release" =~ ([0-9]+([.][0-9]+)*) ]]; then
                ID=centos VERSION_ID="${BASH_REMATCH[1]}" PRETTY_NAME="$release"
                break
            fi
            ID=unknown
        done
    fi
    if [[ -z "$ID" && -r /etc/debian_version ]]; then
        ID=debian
        VERSION_ID="$(head -n 1 /etc/debian_version)" || return 1
    fi
    configure_system
}

configure_system() {
    local major="${VERSION_ID%%.*}" dnf_path dnf5_path family
    RPM_CACHE_DIR=""
    case "$ID" in
        debian|ubuntu)
            if [[ "$ID" == debian ]]; then family=Debian; else family=Ubuntu; fi
            PKG_MANAGER=apt
            ;;
        centos|centos-stream|centos_stream)
            family=CentOS
            if [[ "$ID" != centos ]]; then family="CentOS Stream"; fi
            dnf_path="$(type -P dnf || :)"
            dnf5_path="$(type -P dnf5 || :)"
            if [[ "$major" =~ ^[1-7]$ ]] && command -v yum >/dev/null; then
                PKG_MANAGER=yum
            elif [[ -n "$dnf5_path" && ( -z "$dnf_path" || "$dnf_path" -ef "$dnf5_path" ) ]]; then
                PKG_MANAGER=dnf5
            elif command -v dnf >/dev/null; then
                PKG_MANAGER=dnf
            elif command -v yum >/dev/null || [[ "$major" =~ ^[1-7]$ ]]; then
                PKG_MANAGER=yum
            else
                PKG_MANAGER=dnf
            fi
            case "$PKG_MANAGER" in
                dnf5) RPM_CACHE_DIR=/var/cache/libdnf5 ;;
                yum) if [[ "$major" =~ ^[1-7]$ ]]; then RPM_CACHE_DIR=/var/cache/yum
                     else RPM_CACHE_DIR=/var/cache/dnf; fi ;;
                *) RPM_CACHE_DIR=/var/cache/dnf ;;
            esac
            ;;
        *) err "无法确认发行版，仅支持 Debian、Ubuntu 和 CentOS 系列。"; return 1 ;;
    esac
    OS_NAME="${PRETTY_NAME:-${RELEASE_NAME:-$family}${VERSION_ID:+ $VERSION_ID}}"
}

check_arch() {
    local arch
    arch="$(uname -m)" || return 1
    if [[ "$PKG_MANAGER" == apt ]]; then
        arch="$(dpkg --print-architecture 2>/dev/null)" || arch="$(uname -m)" || return 1
        case "$arch" in
            x86_64) arch=amd64 ;; aarch64) arch=arm64 ;;
            armv7l) arch=armhf ;; ppc64le) arch=ppc64el ;;
        esac
    else
        case "$arch" in
            amd64) arch=x86_64 ;; arm64) arch=aarch64 ;; ppc64el) arch=ppc64le ;;
        esac
    fi
    [[ "$arch" =~ ^[[:alnum:]_.+-]+$ ]] || { err "无法读取处理器架构。"; return 1; }
    ARCH="$arch"
}

has_systemd() {
    [[ -d /run/systemd/system ]] && command -v systemctl >/dev/null
}

environment_check() {
    # select_python 通过 Bash 动态作用域写入此局部 SCAN_PYTHON，避免污染全局扫描状态。
    local cmd="$PKG_MANAGER" SCAN_PYTHON="" missing="" helper
    ui_title "环境检查" "v$SCRIPT_VERSION"
    ui_field "操作系统" "$OS_NAME"
    ui_field "系统架构" "$ARCH"
    ui_field "Bash" "$BASH_VERSION"
    if [[ "$cmd" == apt ]]; then cmd=apt-get; fi
    if command -v "$cmd" >/dev/null; then ui_field "包管理器" "$cmd" 32
    else ui_field "包管理器" "未找到 $cmd，无法清理软件缓存" 33; fi
    for helper in flock timeout stat mktemp awk; do
        command -v "$helper" >/dev/null || missing+=" $helper"
    done
    if [[ -n "$missing" ]]; then ui_field "基础命令" "缺少$missing" 33
    else ui_status "基础命令" 可用; fi
    if select_python; then
        if [[ -r /proc/self/fdinfo/0 && -d /proc/1 ]]; then
            ui_field "文件扫描" "$SCAN_PYTHON" 32
        else
            ui_field "文件扫描" "无法读取 /proc，已限制扫描" 33
        fi
    else ui_field "文件扫描" "缺少 Python 3.6+，保留待检查文件" 33; fi
    if ! has_systemd; then ui_field "定时任务" "未检测到运行中的 systemd" 33
    elif ! command -v systemd-analyze >/dev/null; then ui_field "定时任务" "缺少 systemd-analyze，无法新建" 33
    else ui_status "定时任务" 可用; fi
    if command -v docker >/dev/null; then ui_field "Docker" "已找到客户端，清理前检查本机服务"
    else ui_status "Docker" 未安装; fi
    ui_rule
    ui_note "本次只检查环境，未执行清理。"
    [[ -z "$missing" ]]
}

# 清理脚本仅管理本机 Docker。拒绝远端环境，后续调用固定同一本地 socket。
docker_cli() {
    local limit=35 socket=/var/run/docker.sock
    case " $* " in
        *" prune "*|*" rm "*|*" system df "*) limit=300 ;;
    esac
    # 显式指定受支持的本机 socket 时保持一致；未指定时按实际存在的 socket 选择。
    case "${DOCKER_HOST:-}" in
        unix:///var/run/docker.sock) socket=/var/run/docker.sock ;;
        unix:///run/docker.sock) socket=/run/docker.sock ;;
        *) if [[ ! -S "$socket" && -S /run/docker.sock ]]; then socket=/run/docker.sock; fi ;;
    esac
    timeout -k 5 "$limit" env -u DOCKER_CONTEXT -u DOCKER_TLS -u BUILDKIT_HOST -u DOCKER_TLS_VERIFY -u DOCKER_CERT_PATH \
        DOCKER_HOST="unix://$socket" docker "$@"
}

# 新建计划只提示缺少的命令；执行时仍要校验本机 context 和守护进程。
docker_missing_commands() {
    local missing=""
    command -v docker >/dev/null 2>&1 || missing=docker
    command -v timeout >/dev/null 2>&1 || missing="${missing:+$missing 和 }timeout"
    printf '%s' "$missing"
}

docker_check_error() {
    DOCKER_CHECK_REASON="$1"
    err "$DOCKER_CHECK_REASON。"
}

check_docker() {
    local context listing missing identity
    DOCKER_CHECK_REASON=""
    missing="$(docker_missing_commands)"
    [[ -z "$missing" ]] || { docker_check_error "未找到 $missing 命令"; return 1; }

    identity="$(docker_cli --version 2>/dev/null)" || { docker_check_error "无法读取 Docker 版本"; return 1; }
    [[ "$identity" == "Docker version "* && "${identity,,}" != *podman* ]] ||
        { docker_check_error "仅支持 Docker 客户端"; return 1; }
    [[ -z "${BUILDKIT_HOST:-}" ]] || { docker_check_error "请先取消自定义 BuildKit 端点"; return 1; }
    case "${DOCKER_HOST:-}" in
        ""|unix:///var/run/docker.sock|unix:///run/docker.sock) ;;
        *) docker_check_error "Docker 指向其他地址"; return 1 ;;
    esac
    [[ -z "${DOCKER_CONTEXT:-}" || "$DOCKER_CONTEXT" == default ]] ||
        { docker_check_error "指定了其他 Docker context"; return 1; }
    if ! context="$(timeout -k 2 10 docker context show 2>/dev/null)"; then
        # 旧版 CLI 没有 context show，仍须从 context ls 确认唯一活动项。
        listing="$(timeout -k 2 10 docker context ls --format '{{.Name}} {{.Current}}' 2>/dev/null)" ||
            { docker_check_error "无法核实当前 Docker context"; return 1; }
        context="$(awk '$2=="true" || $2=="*" {print $1}' <<< "$listing")" ||
            { docker_check_error "无法解析当前 Docker context"; return 1; }
    fi
    [[ "$context" == default ]] || { docker_check_error "当前 context 非 default"; return 1; }
    docker_cli info >/dev/null 2>&1 || { docker_check_error "无法连接本机 Docker"; return 1; }
}

builder_select() {
    local result name endpoint listing
    BUILDER_NAME=""
    if ! result="$(LC_ALL=C docker_cli buildx version 2>&1)"; then
        [[ -z "${BUILDX_BUILDER:-}" ]] || { err "无法核实指定的构建器。"; return 1; }
        case "$result" in
            *"is not a docker command"*|*"unknown command: docker buildx"*|*"unknown command: \"docker buildx\""*) return 0 ;;
            *) warn "无法确认 Buildx 状态，已保留构建缓存。"; return 1 ;;
        esac
    fi
    if ! result="$(docker_cli buildx inspect --format '{{.Name}} {{range .Nodes}}{{.Endpoint}} {{end}}' 2>/dev/null)"; then
        # 部分旧版 Buildx 不支持 --format。只接受一个节点、一个本机端点。
        listing="$(LC_ALL=C docker_cli buildx inspect)" ||
            { err "无法核实当前构建器，已保留缓存。"; return 1; }
        result="$(awk '
            $1=="Name:" && name=="" {if(NF!=2) bad=1; name=$2}
            $1=="Endpoint:" {count++; endpoint=$2; if(NF!=2) bad=1}
            END {if(name=="" || count!=1 || bad) exit 1; print name, endpoint}
        ' <<< "$listing")" || { err "无法确认单节点构建器，已保留缓存。"; return 1; }
    fi
    [[ "$result" != *$'\n'* ]] || return 1
    read -r name endpoint <<< "$result" || return 1
    [[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || return 1
    case "$endpoint" in
        default|unix:///var/run/docker.sock|unix:///run/docker.sock) BUILDER_NAME="$name" ;;
        *) err "仅支持已确认的单节点本机构建器，保留其他构建缓存。"; return 1 ;;
    esac
}

builder_usage() {
    builder_select || return 1
    if [[ -n "$BUILDER_NAME" ]]; then
        if docker_cli buildx du --builder "$BUILDER_NAME"; then return 0; fi
        [[ "$BUILDER_NAME" == default ]] || return 1
        info "以下为 Docker 空间明细，包含默认构建缓存。"
        docker_cli system df -v
    else
        info "未检测到 Buildx，以下为 Docker 空间明细，含默认构建缓存。"
        docker_cli system df -v
    fi
}

builder_cleanup() {
    local previous="${BUILDER_NAME-}"
    builder_select || return 1
    [[ "$BUILDER_NAME" == "$previous" ]] || { warn "构建器已变化，保留缓存。"; return 1; }
    if [[ -n "$BUILDER_NAME" ]]; then
        docker_cli buildx prune --builder "$BUILDER_NAME" -a -f
    else
        docker_cli builder prune -a -f
    fi
}

image_state() {
    local images containers
    images="$(docker_cli image ls -a --no-trunc --format '{{.ID}} {{.Repository}} {{.Tag}}')" || return 1
    containers="$(docker_cli ps -a --no-trunc --format '{{.ID}} {{.Image}} {{.State}}')" || return 1
    # 两次枚举可能只改变行序；保留每一行及重复项，仍严格比较对象和状态。
    images="$(LC_ALL=C sort <<< "$images")" || return 1
    containers="$(LC_ALL=C sort <<< "$containers")" || return 1
    printf '%s\n---\n%s\n' "$images" "$containers"
}

remember_images() {
    REVIEWED_IMAGES="$(image_state)" || { warn "无法保存镜像预览状态。"; return 1; }
}

check_images_unchanged() {
    local state
    if ! state="$(image_state)" || [[ "$state" != "$REVIEWED_IMAGES" ]]; then
        warn "容器或镜像状态已变化，请重新预览。"
        return 1
    fi
}

# ==================================================
# 系统磁盘信息
# ==================================================

disk_usage() {
    local row
    row="$(LC_ALL=C df -P -h / | awk 'NR==2 {print $3 " / " $2 "（" $5 "）  可用 " $4}')" || row=""
    ui_field "根分区" "${row:-无法读取}"
}

get_disk_used() {
    LC_ALL=C df -P -B1 / | awk 'NR==2 && $3~/^[0-9]+$/ {print $3; ok=1} END {exit !ok}'
}

# 获取路径占用字节数；路径不存在时返回 0，读取失败时单独报告。
get_path_size_bytes() {
    local path="$1" size
    [[ -e "$path" ]] || { echo 0; return 0; }
    if size="$(timeout -k 2 60 du -sx -B1 -- "$path" 2>/dev/null)"; then
        size="${size%%$'\t'*}"
        if [[ "$size" =~ ^[0-9]+$ ]]; then printf '%s\n' "$size"; return 0; fi
    fi
    warn "无法估算 $path 的占用量。"
    return 1
}

# 直接读 /proc 的 NUL 分隔参数，避免为每个进程启动一次 tr。
application_manager_running() {
    # 仅识别本工具已支持的 AriNode / XBoard 默认进程名；自定义改名进程不在既有识别范围内。
    local group="$1" file arg
    [[ -r /proc/self/cmdline ]] || return 0
    for file in /proc/[0-9]*/cmdline; do
        [[ -r "$file" ]] || continue
        while IFS= read -r -d '' arg; do
            case "$group:${arg##*/}" in
                ari:AriNode.sh|ari:AriNode-*.sh|ari:ari-node|ari:anctl) return 0 ;;
                xb:xbnode|xb:xbnode.sh|xb:xboard-node.sh|xb:xboard-node-*.sh|xb:Xboard-Node*.sh) return 0 ;;
            esac
        done 2>/dev/null <"$file" || :
    done
    return 1
}

# 精简版 CentOS 8 可能仅有系统解释器。只用标准库，无法运行时保留待检查文件。
select_python() {
    local candidate
    SCAN_PYTHON=""
    for candidate in "$(type -P python3 || :)" /usr/libexec/platform-python; do
        if [[ "$candidate" == /usr/libexec/platform-python && "$PKG_MANAGER" == apt ]]; then continue; fi
        [[ -x "$candidate" && -f "$candidate" ]] || continue
        if "$candidate" -I -S -c 'import sys; sys.exit(sys.version_info < (3, 6))' 2>/dev/null; then
            SCAN_PYTHON="$candidate"
            return 0
        fi
    done
    return 1
}

# 安全模式只扫描过期安装残留，普通临时文件交给系统规则。深度模式合并两类统计。
scan_candidates() {
    local category="$1" days="$2" action="$3" label state part stats
    local count=0 busy=0 size=0 reported=0 failed=0 part_failed suffix=""
    local -a parts=("$category")
    case "$category" in
        logs)  label="轮转日志" ;;
        temp)
            label="临时文件"
            if [[ "$days" != "$SAFE_DAYS" ]]; then parts=(temp ari xb)
            else label="安装残留"; parts=(ari xb); fi
            ;;
        crash) label="崩溃报告" ;;
        *) return 1 ;;
    esac
    if [[ -z "${SCAN_PYTHON:-}" ]]; then
        warn "Python 3.6 及以上版本不可用，已保留需要逐项检查的文件。"
        if [[ "$action" == preview ]]; then retained_categories+=" ${parts[*]}"; fi
        return 1
    fi

    for part in "${parts[@]}"; do
        # 一类预览失败不会影响另一类，执行时只跳过未通过该类预览的内容。
        if [[ "$action" == apply && " ${retained_categories:-} " == *" $part "* ]]; then
            continue
        fi
        if [[ "$part" == ari || "$part" == xb ]] && application_manager_running "$part"; then
            if [[ "$action" == preview ]]; then retained_categories+=" $part"; fi
            suffix="有管理程序正在运行，已保留相关的临时文件。"
            continue
        fi
        part_failed=0
        stats="$(scan_category "$part" "$days" "$action" "$label")" || part_failed=1
        # 部分删除失败时仍计入已完成的项目。诊断信息始终走标准错误。
        if [[ "$stats" =~ ^([0-9]+)[[:space:]]([0-9]+)[[:space:]]([0-9]+)$ ]]; then
            count=$((count + BASH_REMATCH[1]))
            busy=$((busy + BASH_REMATCH[2]))
            size=$((size + BASH_REMATCH[3]))
            reported=1
        elif (( !part_failed )); then
            warn "未能核实清理统计数据。"
            part_failed=1
        fi
        if (( part_failed )); then
            if [[ "$action" == preview ]]; then retained_categories+=" $part"; fi
            failed=1
        fi
    done

    if (( reported )); then
        if [[ "$action" == preview ]]; then state="待清理"; else state="已清理"; fi
        if (( failed )); then suffix="部分项目未完成。"; fi
        local detail retention="超过 $days 天"
        if [[ "$days" == 0 ]]; then retention="不限天数"; fi
        detail="$retention  $state $count 项  约 $(format_size "$size")"
        if (( busy )); then detail+="  占用或变化 $busy 项"; fi
        ui_field "$label" "$detail" || return 1
    fi
    if [[ -n "$suffix" ]]; then ui_note "$suffix"; fi
    return "$failed"
}

# 预览和清理使用同一分类器。所有路径来自固定根目录，以目录描述符逐级打开。
# 扫描与占用检查全部完成后才删除，拒绝跨挂载、跟随符号链接及删除刚被替换的文件。
scan_category() {
    timeout -k 5 300 "$SCAN_PYTHON" -I -S - "$1" "$2" "$3" "$4" "$PKG_MANAGER" \
        "$SYSCLEAN_WORK" "${require_preview:-0}" <<'PYSCAN'
import hashlib
import os
import re
import stat
import sys
import time
from contextlib import contextmanager
import io

if sys.stderr.encoding.lower() not in ("utf-8", "utf8"):
    sys.stderr = io.TextIOWrapper(sys.stderr.buffer, encoding="utf-8", errors="backslashreplace", line_buffering=True)

category, days, action, label, manager, work, reviewed = sys.argv[1:]
# 只匹配默认安装位置的临时名称，不解析项目配置，也不遍历整个应用目录。
# 字典的键是固定父目录，值是 (临时文件类型, 名称模式) 的列表。
scratch = {
    "ari": {
        "/var/tmp": [
            ("release", r"arinode-release\.[A-Za-z0-9]{6}"),
            ("upgrade_log", r"arinode-upgrade-manager\.[A-Za-z0-9]{6}"),
        ],
        "/tmp": [
            ("tree", r"arinode-setup-[0-9]{1,10}"),
            ("tree", r"arinode-panel-cert-check-[a-z0-9_]{8}"),
        ],
        "/usr/local/bin": [
            ("file", r"\.arinode-download-[0-9]{1,10}"),
            ("unpack", r"\.arinode-upgrade-[0-9]{1,10}"),
            ("file", r"(?:arinode|anctl|ari-node)\.new\.[A-Za-z0-9]{8}"),
        ],
        "/etc/systemd/system": [("file", r"arinode\.service\.new\.[A-Za-z0-9]{8}")],
        "/etc/arinode": [
            ("file", r"config\.json\.edit\.[A-Za-z0-9]{8}"),
            ("file", r"\.(?:ari-install-|arinode-config-)[a-z0-9_]{8}"),
        ],
        "/root/arinode-backups": [("file", r"\.partial\.[A-Za-z0-9]{8}")],
    },
    "xb": {
        "/var/tmp": [("tree", r"xboard-apt\.(?:[A-Za-z0-9]{6}|[A-Za-z0-9]{8}|[A-Za-z0-9]{10})")],
        "/usr/local/bin": [("file", r"xbnode\.new\.[A-Za-z0-9]{8}")],
        "/root": [("tree", r"\.xb-clone\.[A-Za-z0-9]{8}")],
        "/root/xboard-node": [
            ("file", r"\.(?:compose|edit)\.[A-Za-z0-9_]{8}"),
            ("empty", r"\.rollback\.[A-Za-z0-9]{8}"),
        ],
        "/root/xboard-node/config": [
            ("file", r"\.resolver\.[A-Za-z0-9]{8}"),
            ("file", r"config\.yml\.[a-z0-9_]{8}\.tmp"),
        ],
        "/root/xboard-node/backup": [("file", r"\.partial\.[A-Za-z0-9]{8}")],
    },
}
roots = {"logs": ["/var/log"], "temp": ["/tmp", "/var/tmp"], "crash": ["/var/crash"]}
roots.update({key: list(paths) for key, paths in scratch.items()})
if category not in roots or days not in ("0", "7") or action not in ("preview", "apply"):
    sys.exit("清理范围参数错误")
now_ns = time.time_ns() if hasattr(time, "time_ns") else int(time.time()*10**9)
cutoff = now_ns - int(days)*86400*10**9
flags = os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC | os.O_NOFOLLOW
if not hasattr(os, "O_PATH") or not os.path.isfile("/proc/self/fdinfo/0"):
    sys.exit("  [注意]  缺少文件描述符检查能力，已保留文件。")
probe = os.O_PATH | os.O_CLOEXEC | os.O_NOFOLLOW
rotated = re.compile(r"(?:.+\.log|syslog|messages|wtmp|btmp|faillog)\.(?:old|[0-9]+)(?:\.(?:gz|xz|bz2|zst|lz4))?\Z")
# CentOS logrotate 默认日期后缀。仅补充 /var/log 直属系统日志，不扩大业务目录匹配范围。
rpm_rotated = re.compile(r"(?:messages|cron|maillog|yum\.log|dnf(?:\.rpm|\.librepo)?\.log)-[0-9]{8}(?:\.(?:gz|xz|bz2|zst|lz4))?\Z")
skip_names = {".X11-unix", ".XIM-unix", ".ICE-unix", ".font-unix", ".X0-lock", ".Test-unix"}
skip_prefix = ("systemd-private-", "sess_", "ssh-", "gpg-", "tmux-",
               "arinode-release.", "arinode-upgrade-manager.", "xboard-apt.",
               "arinode-setup-", "arinode-panel-cert-check-")
dirs, plans, candidates, busy = {}, [], {}, set()
rejected, failed, removed, size = 0, False, 0, 0

def warn(message, path):
    print("  [注意]  %s %s" % (message, ascii(path)), file=sys.stderr)

def scan_entries(fd):
    # Python 3.6 的 scandir 不接受 fd。通过本进程的已打开描述符读取同一目录。
    return os.scandir(fd if os.scandir in os.supports_fd else "/proc/self/fd/%d" % fd)

def identity(st):
    return st.st_dev, st.st_ino

def signature(st):
    return identity(st) + (st.st_mode, st.st_nlink, st.st_size, st.st_mtime_ns, st.st_ctime_ns)

def mount(fd):
    with open("/proc/self/fdinfo/%d" % fd, encoding="ascii") as data:
        for line in data:
            if line.startswith("mnt_id:"):
                return int(line.split()[1])
    raise OSError("找不到挂载 ID")

@contextmanager
def opened(name, mode, parent=None):
    fd = os.open(name, mode, dir_fd=parent)
    try:
        yield fd
    finally:
        os.close(fd)

def remember(path, fd):
    s = os.fstat(fd)
    info = (identity(s), mount(fd))
    if dirs.setdefault(path, info) != info:
        raise OSError("目录已被替换")
    return info[1]

@contextmanager
def parent_for(path):
    # 不把绝对父路径直接交给 open。中间任一组件被替换为软链接时立即停止。
    fd = os.open("/", flags)
    current = ""
    try:
        for component in os.path.dirname(path).split("/"):
            if not component:
                continue
            current += "/" + component
            nxt = os.open(component, flags, dir_fd=fd)
            os.close(fd)
            fd = nxt
            remember(current, fd)
        yield fd
    finally:
        os.close(fd)

def child_info(fd, name, mnt):
    with opened(name, probe, fd) as child:
        if mount(child) != mnt:
            return None
        return os.fstat(child)

def whole_tree(fd, path, mnt, initial):
    # 保存一次完整的后序清单，执行时不递归枚举任何新出现的内容。
    nodes = []
    def walk(current, base, before):
        if before.st_uid != 0 or before.st_mode & 0o022 or before.st_mtime_ns >= cutoff:
            return False
        if remember(base, current) != mnt or signature(os.fstat(current)) != signature(before):
            return False
        with scan_entries(current) as entries:
            for entry in entries:
                child = os.path.join(base, entry.name)
                st = child_info(current, entry.name, mnt)
                if st is None or (days != "0" and st.st_uid != 0) or st.st_mtime_ns >= cutoff:
                    return False
                if stat.S_ISDIR(st.st_mode):
                    with opened(entry.name, flags, current) as sub:
                        if not walk(sub, child, st):
                            return False
                elif stat.S_ISREG(st.st_mode) and st.st_nlink == 1:
                    nodes.append((child, st))
                else:
                    return False
                if len(nodes) > 100000:
                    raise OSError("候选数量过多")
        nodes.append((base, before))
        return True
    if not walk(fd, path, initial):
        return []
    if days == "0":
        # 旧版按整组崩溃报告目录识别。成员、占用或挂载发生变化时整组跳过。
        if category == "crash" and not any(
            stat.S_ISREG(st.st_mode) and re.fullmatch(r"(?:vmcore|kdump|dmesg|dump|core)(?:[._-].*)?|.+\.crash", os.path.basename(p))
            for p, st in nodes):
            return []
    elif category == "crash":
        # 混有其他资料或子目录时整组保留。
        if len(nodes) < 2 or not all(
                stat.S_ISREG(st.st_mode) and re.fullmatch(
                    r"(?:vmcore(?:-dmesg\.txt)?|kdump(?:\.log)?|dmesg(?:\.txt)?|dump|core(?:\.[0-9]+)?|.+\.crash)",
                    os.path.basename(p)) for p, st in nodes[:-1]):
            return []
    return nodes

def add(nodes):
    if not nodes:
        return
    plans.append(nodes)
    for path, st in nodes:
        candidates[identity(st)] = path
    if len(candidates) > 100000:
        raise OSError("单项候选超过 100000，已停止以限制内存占用")

def disposable_tree(kind, nodes):
    # 整组保留安装中断后留下的恢复材料。普通下载目录可按整棵树处理。
    if not nodes:
        return False
    if kind == "tree":
        return True
    if kind == "empty":
        return len(nodes) == 1
    base = nodes[-1][0] + "/"
    names = {path[len(base):] for path, _ in nodes[:-1]}
    if kind == "upgrade_log":
        # 升级中断可能留下旧程序、快照和状态标记，仅处理空目录或单独的日志。
        return names <= {"upgrade.log"}
    if kind == "unpack":
        # 官方升级器将原程序移入 backup/，失败回滚时还会生成 failed-*。
        return names <= {"arinode", "anctl"}
    if kind == "release":
        if "committed" in names:
            return True
        return not any(
            name in ("cert-created", "new-unit", "guarded", "backup")
            or name.startswith("previous-") or name.endswith(".writing")
            or (name.startswith("before/") and not name.endswith(".absent"))
            for name in names
        )
    return False

def require_scan_root(fd):
    top = os.fstat(fd)
    if top.st_uid != 0 or (top.st_mode & 0o022 and not top.st_mode & stat.S_ISVTX):
        raise OSError("清理根目录权限不安全")

def visit_scratch(fd, base, mnt):
    # 通用系统目录内没有匹配项时不参与本类清理。
    rules = [(kind, re.compile(pattern)) for kind, pattern in scratch[category][base]]
    with scan_entries(fd) as entries:
        for entry in entries:
            kind = next((k for k, pattern in rules if pattern.fullmatch(entry.name)), None)
            if not kind:
                continue
            require_scan_root(fd)
            path = os.path.join(base, entry.name)
            try:
                st = child_info(fd, entry.name, mnt)
                if st is None or st.st_uid != 0 or st.st_mtime_ns >= cutoff:
                    continue
                if kind == "file":
                    if stat.S_ISREG(st.st_mode) and st.st_nlink == 1:
                        add([(path, st)])
                elif stat.S_ISDIR(st.st_mode):
                    with opened(entry.name, flags, fd) as sub:
                        if kind == "empty":
                            with scan_entries(sub) as children:
                                if next(children, None) is not None:
                                    continue
                        nodes = whole_tree(sub, path, mnt, st)
                        if disposable_tree(kind, nodes):
                            add(nodes)
            except FileNotFoundError:
                continue

def visit(fd, base, mnt):
    with scan_entries(fd) as entries:
        for entry in entries:
            name = entry.name
            path = os.path.join(base, name)
            if category == "temp" and (name in skip_names or name.startswith(skip_prefix)):
                continue
            try:
                st = child_info(fd, name, mnt)
                if st is None or stat.S_ISLNK(st.st_mode):
                    continue
                if stat.S_ISDIR(st.st_mode):
                    if category == "crash":
                        if st.st_mtime_ns < cutoff and st.st_uid == 0:
                            with opened(name, flags, fd) as sub:
                                add(whole_tree(sub, path, mnt, st))
                        continue
                    # 不进入普通用户可任意替换子路径的目录。
                    if st.st_uid != 0 or st.st_mode & 0o022:
                        continue
                    with opened(name, flags, fd) as sub:
                        if remember(path, sub) != mnt or signature(os.fstat(sub)) != signature(st):
                            raise OSError("扫描时目录发生变化")
                        if category == "temp" and st.st_mtime_ns < cutoff:
                            with scan_entries(sub) as contents:
                                if next(contents, None) is None:
                                    add([(path, st)])
                                    continue
                        visit(sub, path, mnt)
                elif stat.S_ISREG(st.st_mode) and st.st_nlink == 1 and st.st_mtime_ns < cutoff:
                    if (category == "temp"
                            or (category == "logs" and (rotated.fullmatch(name) or
                                (manager != "apt" and base == "/var/log" and rpm_rotated.fullmatch(name))))
                            or (category == "crash" and (days == "0" or st.st_uid == 0) and name.endswith((".crash", ".upload", ".uploaded")))):
                        add([(path, st)])
            except FileNotFoundError:
                # 扫描时消失的对象从未被授权删除。
                continue

def check_usage():
    # 每类只扫描一次进程表，按设备号与 inode 匹配，避免路径别名和特殊字符误判。
    if not candidates:
        return
    if not os.path.isdir("/proc/self/fd") or not os.path.isdir("/proc/1"):
        raise OSError("无法读取系统进程表")

    def mark(key):
        if key in candidates:
            busy.add(candidates[key])

    def check_link(link):
        try:
            mark(identity(os.stat(link)))
        except (FileNotFoundError, ProcessLookupError):
            # 已关闭的描述符、已退出的进程或没有 exe 的内核线程。
            pass

    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        base = "/proc/" + pid
        try:
            for entry in ("cwd", "root", "exe"):
                check_link(base + "/" + entry)
            for fd in os.listdir(base + "/fd"):
                check_link(base + "/fd/" + fd)
            # 文件关闭后可能仍被 mmap 使用。只读取映射头，不解析路径。
            with open(base + "/maps", "rb") as maps:
                for line in maps:
                    fields = line.split(None, 5)
                    if len(fields) < 5:
                        raise OSError("进程映射信息不完整")
                    if fields[4] == b"0":
                        continue
                    major, minor = fields[3].split(b":")
                    mark((os.makedev(int(major, 16), int(minor, 16)), int(fields[4])))
        except ProcessLookupError:
            continue
        except FileNotFoundError:
            # 权限不足或读失败时由上层保留该类别，仅忽略已退出的进程。
            if os.path.exists(base):
                raise OSError("无法完整核对进程 " + pid)
            continue

def verify(path, old, delete=False, tree=False):
    with parent_for(path) as fd:
        name = os.path.basename(path)
        now = child_info(fd, name, mount(fd))
        if now is None:
            raise OSError("文件跨越挂载点")
        is_dir = stat.S_ISDIR(old.st_mode)
        # 先前移除子项会更新父目录时间，此时仍只允许 rmdir 删除原来的空目录。
        if delete and tree and is_dir:
            if identity(old) != identity(now) or not stat.S_ISDIR(now.st_mode):
                raise OSError("目录已变化")
        elif signature(now) != signature(old) or now.st_mtime_ns >= cutoff:
            raise OSError("对象、时间或链接数已变化")
        if delete:
            if is_dir:
                os.rmdir(name, dir_fd=fd)
            else:
                os.unlink(name, dir_fd=fd)

try:
    for root in roots[category]:
        try:
            info = os.lstat(root)
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(info.st_mode):
            warn("入口是符号链接，已跳过。", root)
            continue
        with parent_for(root+"/.") as directory:
            if category in scratch:
                visit_scratch(directory, root, mount(directory))
            else:
                require_scan_root(directory)
                visit(directory, root, mount(directory))
    check_usage()
except (OSError, ValueError, OverflowError, RecursionError) as exc:
    sys.exit("  [注意]  %s的扫描或占用检查未完成，已跳过。%s" % (label.strip(), repr(str(exc))))

# 每个整组计划绑定所有成员及父目录身份。先验证清单，再逐项重新打开并核对。
def fingerprint(plan):
    digest = hashlib.sha256()
    for path, st in sorted(plan, key=lambda item: item[0]):
        record = (path, signature(st), dirs[os.path.dirname(path)])
        digest.update(ascii(record).encode("ascii") + b"\n")
    return digest.hexdigest()

approved, visible = set(), set()
planfile = os.path.join(work, category + ".plan")
if action == "apply" and reviewed == "1":
    try:
        with open(planfile, encoding="ascii") as source:
            for line in source:
                key = line.strip()
                if not re.fullmatch("[a-f0-9]{64}", key):
                    raise ValueError()
                approved.add(key)
    except (OSError, ValueError):
        sys.exit("  [注意]  预览清单不可用，已跳过该类文件。")

for plan in plans:
    if any(p in busy for p, _ in plan):
        rejected += 1
        continue
    try:
        key = fingerprint(plan)
        if action == "apply" and reviewed == "1" and key not in approved:
            rejected += 1
            continue
        for p, st in plan:
            verify(p, st)
        if action == "apply":
            for p, st in plan:
                verify(p, st, True, len(plan) > 1)
        visible.add(key)
        size += sum(st.st_blocks*512 for p, st in plan if stat.S_ISREG(st.st_mode))
        removed += 1
    except OSError:
        failed = True
        warn("文件复核或删除失败，已停止处理此项。部分子项可能已删除。", plan[-1][0])
if action == "preview":
    try:
        with open(planfile, "x", encoding="ascii") as out:
            for key in sorted(visible):
                out.write(key + "\n")
    except OSError:
        sys.exit("  [注意]  无法保存预览清单，已跳过该类文件。")
elif reviewed == "1" and approved - visible:
    print("  [提示]  %s中有 %d 项已变化、被占用或无法处理。" %
          (label, len(approved - visible)), file=sys.stderr)
print(removed, rejected, size)
sys.exit(int(failed))
PYSCAN
}
# 只读显示目录中的大文件，不执行删除。
show_top_files() {
    local dir="$1" count="${2:-5}" rows
    [[ -d "$dir" && ! -L "$dir" ]] || return 0
    rows="$(list_large_files "$dir" "$count")"
    if [[ -n "$rows" ]]; then
        printf '\n'
        ui_section "$dir" "文件占用前 $count 名"
        printf '%s\n' "$rows"
    fi
}

list_large_files() {
    local dir="$1" count="$2" n row
    local SCAN_PYTHON
    if ! select_python; then
        # 无 Python 的精简系统沿用 find，只读输出并保留文件名边界。
        if ! timeout -k 3 90 find "$dir" -xdev -type f -size +0c -printf '%s\t%P\0' |
            LC_ALL=C sort -zrn | (
                n=0
                while IFS= read -r -d '' row; do
                    if (( n < count )); then
                        printf '  %13s  %q\n' "$(format_size "${row%%$'\t'*}")" "${row#*$'\t'}"
                        n=$((n+1))
                    fi
                done
            ); then
            warn "$dir 扫描超时或不完整。"
        fi
        return 0
    fi
    if ! timeout -k 3 90 "$SCAN_PYTHON" -I -S - "$dir" "$count" <<'PYTOP'
import heapq, os, stat, sys
import io

if sys.stderr.encoding.lower() not in ("utf-8", "utf8"):
    sys.stderr = io.TextIOWrapper(sys.stderr.buffer, encoding="utf-8", errors="backslashreplace", line_buffering=True)
if sys.stdout.encoding.lower() not in ("utf-8", "utf8"):
    sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8", errors="backslashreplace", line_buffering=True)
root = sys.argv[1]
device = os.stat(root).st_dev

def onerror(exc):
    raise exc

def files():
    for base, dirs, names in os.walk(root, onerror=onerror):
        dirs[:] = [d for d in dirs if os.lstat(os.path.join(base, d)).st_dev == device]
        for name in names:
            path = os.path.join(base, name)
            try:
                st = os.lstat(path)
            except FileNotFoundError:
                continue
            if stat.S_ISREG(st.st_mode) and st.st_dev == device and st.st_size:
                yield st.st_size, os.path.relpath(path, root)
try:
    largest = heapq.nlargest(int(sys.argv[2]), files())
    for amount, path in largest:
        value = amount
        for unit in ("B", "KiB", "MiB", "GiB", "TiB", "PiB"):
            if value < 1024 or unit == "PiB":
                break
            value /= 1024
        print(f"  {value:9.1f} {unit:3}  {path!r}")
except (OSError, RecursionError):
    sys.exit(1)
PYTOP
    then
        warn "$dir 扫描超时或不完整。"
    fi
}

# ==================================================
# 系统垃圾清理
# ==================================================

# 将已审核的动作交给 APT。模拟后依赖仍可能变化，因此在调用 dpkg 前再次核对实际计划。
# 使用发行版提供的 awk 读取协议 v3，不执行 /run 下的文件（兼容 noexec）。
prepare_apt_guard() {
    local operation="$1" simulation="$2" dir="$3" native awk_bin
    native="$(dpkg --print-architecture)" || return 1
    awk_bin="$(type -P awk 2>/dev/null)" || return 1
    [[ "$awk_bin" == /* && -x "$awk_bin" && "$awk_bin" =~ ^/[A-Za-z0-9._/+:-]+$ ]] || return 1
    [[ "$native" =~ ^[a-z0-9-]+$ ]] || return 1
    [[ "$operation" == remove ]] || return 1
    LC_ALL=C awk -v native="$native" '
        $1 ~ /^(Inst|Conf|Remv|Purg)$/ {
            if ($1 !~ /^(Remv|Purg)$/ || $3 !~ /^\[.+\]$/) exit 1
            if (split($2, parts, ":") > 2 || parts[1] !~ /^[a-z0-9][a-z0-9+.-]*$/) exit 1
            if (parts[1] ~ /^docker-buildx(-plugin)?$/) exit 1
            arch = (parts[2] ? parts[2] : native)
            version = substr($3,2,length($3)-2)
            if (arch !~ /^[a-z0-9-]+$/ || version !~ /^[0-9A-Za-z.+:~-]+$/) exit 1
            if (seen[parts[1],arch]++) exit 1
            print parts[1], arch, version
            count++
        }
        END { if (!count) exit 1 }
    ' <<< "$simulation" >"$dir/plan" || return 1
    cat >"$dir/guard.awk" <<'GUARD' || return 1
function reject() {
    print "APT action changed or cannot be verified. Aborting before dpkg." > "/dev/stderr"
    bad = 1
    exit 1
}
BEGIN {
    while ((status=getline < plan) > 0) {
        if (NF!=3 || (($1,$2,$3) in approved)) reject()
        approved[$1,$2,$3] = ++expected
        if ($2 == native) approved[$1,"all",$3] = expected
    }
    if (status < 0 || !expected) reject()
    close(plan)
}
NR == 1 { if ($0 != "VERSION 3") reject(); next }
!actions { if (!NF) actions=1; next }
{
    if (NF!=9 || $5!=">" || $6!="-" || $7!="-" || $9!="**REMOVE**") reject()
    key = approved[$1,$3,$2]
    if (!key || used[key]++) reject()
    seen++
}
END { if (!actions || bad || seen != expected) exit 1 }
GUARD
    APT_GUARD_OPTIONS=(
        -o "DPkg::Pre-Install-Pkgs::=$awk_bin -v plan=$dir/plan -v native=$native -f $dir/guard.awk"
        -o "DPkg::Tools::options::$awk_bin::Version=3"
        -o "DPkg::Tools::options::$awk_bin::InfoFD=0"
    )
}

apt_is_busy() {
    local path meta dev inode key keys=""
    # 按设备号和 inode 匹配内核锁表。锁文件即使空闲也可能长期存在。
    for path in /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock /var/cache/apt/archives/lock; do
        [[ ! -L "$path" && ( ! -e "$path" || -f "$path" ) ]] || return 0
        [[ -f "$path" ]] || continue
        meta="$(stat -c '%d %i' -- "$path")" || return 0
        read -r dev inode <<< "$meta" || return 0
        [[ "$dev" =~ ^[0-9]+$ && "$inode" =~ ^[0-9]+$ ]] || return 0
        # 兼容尚不支持 stat %Hd / %Ld 的系统。
        printf -v key '%02x:%02x:%s' "$(( (dev >> 8) & 4095 ))" \
            "$(( (dev & 255) | ((dev >> 12) & 0xffffff00) ))" "$inode" || return 0
        keys+=" $key"
    done
    [[ -n "$keys" ]] || return 1
    [[ -r /proc/locks ]] || return 0
    # 只有成功读取且未命中才判断为空闲。最终由 apt-get 自行加锁，绝不删除锁文件。
    local result
    result="$(LC_ALL=C awk -v keys="$keys" '
        BEGIN {n=split(keys, a, " "); for(i=1;i<=n;i++) target[a[i]]=1}
        {for(i=1;i<=NF;i++) if(tolower($i) in target) {busy=1; exit}}
        END {print busy ? "busy" : "free"}
    ' /proc/locks)" || return 0
    [[ "$result" != free ]]
}

# 只接受删除动作。可选插件不得连带删除其他包，autoremove 不得触及明确保留的组件。
review_removals() {
    local simulation="$1" target="${2:-}" running
    # 单独卸载仅允许 Model Runner。自动移除仍按下方规则保护全部 Docker 包。
    [[ -z "$target" || "$target" == docker-model-plugin ]] || return 1
    running="$(uname -r)" || return 1
    LC_ALL=C awk -v target="$target" -v running="$running" '
        $1=="Inst" || $1=="Conf" { bad=1 }
        $1=="Remv" || $1=="Purg" {
            name=$2; sub(/:.*/, "", name)
            if (target!="") { if(name!=target || count>0) bad=1 }
            else if (name ~ /^(docker($|[.-])|containerd($|\.)|runc$|podman|moby-|openssh-|ssh$|linux-headers|gcc|g\+\+|make$|dkms|systemd|apt$|dpkg$|grub|initramfs|python3($|[.-])|psmisc$|util-linux$|bash$|coreutils$)/ ||
                     (index(name,"linux-")==1 && index(name,running)>0)) bad=1
            count++
        }
        END {exit (bad || !count)}
    ' <<< "$simulation"
}

execute_reviewed_removal() {
    local plan="$1"
    shift
    local -a APT_GUARD_OPTIONS=()
    [[ -n "$SYSCLEAN_WORK" ]] || return 1
    prepare_apt_guard remove "$plan" "$SYSCLEAN_WORK" || { err "删除计划不可验证，已取消。"; return 1; }
    LC_ALL=C DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=10 \
        "${APT_GUARD_OPTIONS[@]}" -y "$@" </dev/null
}

clean_apt() {
    local lists="$SYSCLEAN_WORK/apt-clean-lists"
    ui_section "APT 下载缓存"

    if apt_is_busy; then
        warn "APT 或 dpkg 正忙或锁状态不明，已保留下载缓存。"
        return 1
    fi

    # apt-get clean 也会清空 lists/partial。仅本次命令使用空索引目录，
    # 真实索引下载残留只在深度清理时由 apt_indexes 按预览清单处理。
    if [[ ! -d "$SYSCLEAN_WORK" ]] || ! mkdir -m 0700 -- "$lists" || ! mkdir -m 0700 -- "$lists/partial"; then
        fail "无法创建临时索引目录，已保留 APT 下载缓存。"
        return 1
    fi
    if DEBIAN_FRONTEND=noninteractive apt-get -o "Dir::State::lists=$lists/" \
            -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= clean </dev/null; then
        log "已清理 APT 下载缓存。"
    else
        fail "APT 下载缓存清理失败。"
        return 1
    fi
}

clean_apt_autoremove_review() {
    local simulation current
    printf '\n'
    ui_section "多余依赖" "先预览卸载计划，再单独确认"
    if apt_is_busy; then warn "APT 锁忙或状态不明，本轮跳过。"; return 1; fi
    if ! simulation="$(LC_ALL=C apt-get -s autoremove 2>&1)"; then
        warn "APT 无法模拟卸载，已保留现有依赖。"
        printf '%s\n' "$simulation" >&2
        return 1
    fi
    if ! grep -Eq '^(Remv|Purg) ' <<< "$simulation"; then
        info "没有可卸载的多余依赖。"
        return 0
    fi
    printf '%s\n' "$simulation"
    if ! review_removals "$simulation"; then
        warn "计划涉及受保护的软件包或其他操作，已取消自动移除。"
        return 0
    fi
    confirm "确认按以上计划卸载依赖？" || { info "已跳过依赖清理。"; return 0; }
    if apt_is_busy || ! current="$(LC_ALL=C apt-get -s autoremove 2>&1)" || [[ "$current" != "$simulation" ]]; then
        warn "APT 正忙、无法模拟或卸载计划已变化，已取消卸载。"
        return 1
    fi
    execute_reviewed_removal "$current" autoremove || { warn "依赖清理未完成。"; return 1; }
    log "已卸载选定的依赖。"
}

# 4.4 的完整索引范围。持有 APT 锁后复核预览清单，保留锁与工作目录，跳过异常路径。
apt_indexes() {
    local action="$1" count
    if [[ -z "${SCAN_PYTHON:-}" ]]; then
        warn "缺少 Python 3.6+，已保留 APT 索引。"
        return 1
    fi
    if ! count="$(timeout -k 5 90 "$SCAN_PYTHON" -I -S - "$action" "$SYSCLEAN_WORK" <<'PYAPT'
import errno
import fcntl
import io
import json
import os
import pwd
import stat
import sys

if sys.stderr.encoding.lower() not in ("utf-8", "utf8"):
    sys.stderr = io.TextIOWrapper(sys.stderr.buffer, encoding="utf-8", errors="backslashreplace", line_buffering=True)

action, work = sys.argv[1:]
if action not in ("preview", "apply"):
    sys.exit(1)

flags = os.O_DIRECTORY | os.O_NOFOLLOW | os.O_RDONLY
plan = os.path.join(work, "apt.json")
reserved = ("partial", "auxfiles")
try:
    apt_uid = pwd.getpwnam("_apt").pw_uid
except KeyError:
    apt_uid = 0

def snapshot(st):
    return [st.st_dev, st.st_ino, st.st_mode, st.st_nlink,
            st.st_size, st.st_mtime_ns, st.st_ctime_ns]

def mount_id(fd):
    with open("/proc/self/fdinfo/%d" % fd, encoding="ascii") as info:
        for line in info:
            if line.startswith("mnt_id:"):
                return int(line.split()[1])
    raise OSError("无法核对索引目录的挂载点")

def eligible(st):
    return st.st_uid in (0, apt_uid) and not st.st_mode & 0o022

def scan(fd, base, mnt, entries, skipped, depth=0):
    if depth > 40:
        raise OSError("索引目录层级异常")
    for name in sorted(os.listdir(fd)):
        if not base and name == "lock":
            continue
        rel = os.path.join(base, name)
        st = os.stat(name, dir_fd=fd, follow_symlinks=False)
        if len(entries) + len(skipped) >= 100000:
            raise OSError("索引项目过多")
        if not base and name in reserved and not stat.S_ISDIR(st.st_mode):
            raise OSError("APT 工作目录异常")
        if not eligible(st) or not (stat.S_ISDIR(st.st_mode) or
                                   (stat.S_ISREG(st.st_mode) and st.st_nlink == 1)):
            skipped.add(rel)
            continue
        obj = os.open(name, flags if stat.S_ISDIR(st.st_mode)
                      else os.O_PATH | os.O_NOFOLLOW, dir_fd=fd)
        try:
            if snapshot(os.fstat(obj)) != snapshot(st):
                raise OSError("扫描时索引发生变化")
            if mount_id(obj) != mnt:
                skipped.add(rel)
                continue
            if stat.S_ISDIR(st.st_mode):
                before = len(skipped)
                scan(obj, rel, mnt, entries, skipped, depth + 1)
                if len(skipped) != before:
                    skipped.add(rel)
            entries[rel] = snapshot(st)
        finally:
            os.close(obj)

def has_skipped_ancestor(path, skipped):
    parent = os.path.dirname(path)
    while parent:
        if parent in skipped:
            return True
        parent = os.path.dirname(parent)
    return False

def approved_paths_for_cleanup(entries, skipped):
    # 预览和执行都保留异常目录的全部子项，避免高估可清理数量。
    return [path for path in entries
            if path not in reserved and path not in skipped
            and not has_skipped_ancestor(path, skipped)]

def open_parent(root, rel, approved, mnt):
    parts = rel.split("/")
    fd = os.dup(root)
    parent = ""
    try:
        for part in parts[:-1]:
            parent = os.path.join(parent, part)
            child = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = child
            expected = approved.get(parent)
            if expected is None:
                raise OSError("父目录不在预览清单中")
            now = os.fstat(fd)
            # 目录内容变化会改变 mtime/ctime；只固定目录身份、类型和挂载点。
            if ([now.st_dev, now.st_ino, now.st_mode] != expected[:3]
                    or not eligible(now)):
                raise OSError("索引父目录身份或权限发生变化")
            if mount_id(fd) != mnt:
                raise OSError("索引父目录挂载点发生变化")
        return fd, parts[-1]
    except Exception:
        os.close(fd)
        raise

def remove_approved(root, rel, approved, current, mnt):
    expected = approved[rel]
    fd, name = open_parent(root, rel, approved, mnt)
    try:
        now = os.stat(name, dir_fd=fd, follow_symlinks=False)
        if not eligible(now):
            return "changed"
        if stat.S_ISDIR(expected[2]):
            # 目录允许因新增/删除子项而改变时间戳；身份不变且最终为空才删除。
            if not stat.S_ISDIR(now.st_mode) or [now.st_dev, now.st_ino, now.st_mode] != expected[:3]:
                return "changed"
            try:
                os.rmdir(name, dir_fd=fd)
                return "removed"
            except OSError as exc:
                if exc.errno in (errno.ENOTEMPTY, errno.EEXIST, errno.EBUSY, errno.ENOENT):
                    return "changed"
                raise
        # 文件必须与预览时完全一致；新文件、替换文件、正在变化的文件一律保留。
        if not stat.S_ISREG(now.st_mode) or snapshot(now) != expected:
            return "changed"
        obj = os.open(name, os.O_PATH | os.O_NOFOLLOW, dir_fd=fd)
        try:
            if snapshot(os.fstat(obj)) != expected or mount_id(obj) != mnt:
                return "changed"
        finally:
            os.close(obj)
        os.unlink(name, dir_fd=fd)
        return "removed"
    finally:
        os.close(fd)

def main():
    if not hasattr(os, "O_PATH"):
        raise OSError("无法检查索引路径")
    fd = os.open("/", flags)
    try:
        for part in ("var", "lib", "apt", "lists"):
            nxt = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = nxt
            parent = os.fstat(fd)
            if parent.st_uid != 0 or parent.st_mode & 0o022:
                raise OSError("索引目录权限异常")
    except FileNotFoundError:
        if action == "preview":
            with open(plan, "x") as out:
                json.dump(None, out)
        return 0

    root_stat = os.fstat(fd)
    mnt = mount_id(fd)
    if action == "apply":
        # 先锁定当前 lists 目录，再读取审核计划；避免读取计划期间与 APT 更新并发。
        lock = os.open("lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK,
                       0o640, dir_fd=fd)
        st = os.fstat(lock)
        if (not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or
                st.st_uid != 0 or mount_id(lock) != mnt):
            raise OSError("APT 索引锁异常")
        fcntl.lockf(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        locked_root = os.fstat(fd)
        if ([locked_root.st_dev, locked_root.st_ino, locked_root.st_mode] !=
                [root_stat.st_dev, root_stat.st_ino, root_stat.st_mode] or mount_id(fd) != mnt):
            raise OSError("APT 索引根目录在加锁后发生变化")
        # 再从当前路径打开一次，确认持锁的目录仍是 /var/lib/apt/lists 当前指向的目录。
        path_fd = os.open("/", flags)
        try:
            for part in ("var", "lib", "apt", "lists"):
                nxt = os.open(part, flags, dir_fd=path_fd)
                os.close(path_fd)
                path_fd = nxt
            current_root = os.fstat(path_fd)
            if ([current_root.st_dev, current_root.st_ino, current_root.st_mode] !=
                    [root_stat.st_dev, root_stat.st_ino, root_stat.st_mode] or
                    mount_id(path_fd) != mnt):
                raise OSError("APT 索引目录路径在加锁后已被替换")
        finally:
            os.close(path_fd)
        current_lock = os.stat("lock", dir_fd=fd, follow_symlinks=False)
        if [current_lock.st_dev, current_lock.st_ino] != [st.st_dev, st.st_ino]:
            raise OSError("APT 索引锁文件在加锁后被替换")
        with open(plan, encoding="ascii") as source:
            approved_record = json.load(source)
        if approved_record is None:
            raise OSError("索引目录在预览后才创建")
        approved_root, approved_mnt, approved, approved_skipped = approved_record
        if [root_stat.st_dev, root_stat.st_ino, root_stat.st_mode] != approved_root:
            raise OSError("APT 索引根目录身份发生变化")
        if mnt != approved_mnt:
            raise OSError("APT 索引根目录挂载点发生变化")
    else:
        approved = approved_skipped = None

    entries, skipped = {}, set()
    scan(fd, "", mnt, entries, skipped)

    if action == "preview":
        record = [[root_stat.st_dev, root_stat.st_ino, root_stat.st_mode],
                  mnt, entries, sorted(skipped)]
        with open(plan, "x", encoding="ascii") as out:
            json.dump(record, out)
        if skipped:
            print("  [注意]  已跳过链接、独立挂载点或权限异常的索引项目。",
                  file=sys.stderr)
        return len(approved_paths_for_cleanup(entries, skipped))

    # 增量复核：只处理预览时批准且当前仍保持身份/属性的对象。
    # 新增项目不加入本次清理；已消失或变化的项目单独跳过。
    removed = changed = vanished = added = 0
    approved_paths = set(approved)
    current_paths = set(entries)
    added = len(current_paths - approved_paths)
    vanished = len(approved_paths - current_paths)
    skipped_now = set(skipped) | set(approved_skipped)
    candidates = approved_paths_for_cleanup(approved, skipped_now)
    # 先删除文件，再从最深层向上尝试 rmdir；绝不递归删除目录。
    files = [p for p in candidates if not stat.S_ISDIR(approved[p][2])]
    dirs = [p for p in candidates if stat.S_ISDIR(approved[p][2])]
    for rel in files + sorted(dirs, key=lambda p: p.count("/"), reverse=True):
        if rel not in current_paths:
            continue
        result = remove_approved(fd, rel, approved, entries, mnt)
        if result == "removed":
            removed += 1
        elif result == "changed":
            changed += 1
    if added or changed or vanished or skipped_now:
        print("  [提示] APT 索引逐项复核：已清理 %d 项，新增 %d 项、变化/占用 %d 项、已消失 %d 项；异常路径已保留。" %
              (removed, added, changed, vanished), file=sys.stderr)
    # 仅在根目录、锁或安全边界无法确认时返回失败；普通动态变化不阻断其他清理。
    return removed

try:
    print(main())
except (OSError, ValueError, KeyError, AttributeError) as exc:
    sys.exit("  [注意]  APT 索引处理已停止。%s" % ascii(str(exc)))
PYAPT
    )"; then
        warn "APT 软件索引未能完整处理。"
        return 1
    fi
    if [[ "$action" == preview ]]; then
        ui_field "软件索引" "待清理 $count 项，含发行信息和下载残留"
    else
        ui_field "软件索引" "已清理 $count 项索引缓存"
        if (( count )); then info "下次安装或升级软件前，请运行 apt-get update。"; fi
    fi
}
clean_apt_lists_review() {
    if (( !can_scan )); then info "索引检查不可用，已保留索引。"; return 0; fi
    if (( !indexes_ready )); then warn "索引未通过预览，已保留。"; return 1; fi
    if apt_is_busy; then warn "APT 或 dpkg 正忙，已保留软件索引。"; return 1; fi
    apt_indexes apply
}

clean_apt_binary_cache() {
    local file
    if apt_is_busy; then warn "APT 或 dpkg 正忙，已保留二进制缓存。"; return 1; fi
    if [[ ! -d /var/cache/apt ]]; then return 0; fi
    private_directory /var && private_directory /var/cache && private_directory /var/cache/apt || return 1
    for file in /var/cache/apt/pkgcache.bin /var/cache/apt/srcpkgcache.bin; do
        [[ -e "$file" || -L "$file" ]] || continue
        if [[ ! -f "$file" || -L "$file" || ! -O "$file" || "$(stat -c %h -- "$file")" != 1 ]]; then
            warn "缓存文件身份异常，已跳过 $file。"
            return 1
        fi
        rm -f -- "$file" || { warn "无法清理 $file"; return 1; }
    done
    log "已处理 APT 二进制缓存。"
}

review_model_plugin() {
    local pkg=docker-model-plugin pkg_state rc simulation current_simulation
    if pkg_state="$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null)"; then
        [[ "$pkg_state" == installed ]] || return 0
    else
        rc=$?
        (( rc == 1 )) && return 0
        warn "无法查询 $pkg 的状态。"
        return 1
    fi

    ui_title "Docker 可选插件" "Model Runner"
    printf '  %s\n' "如需使用 Docker 在本机运行 AI 模型，请保留 $pkg。" \
                  "保留 Docker 引擎、Buildx 和 Compose。"
    printf '\n'
    if apt_is_busy; then
        warn "APT 或 dpkg 正忙或锁状态不明，已跳过 $pkg。"
        return 1
    fi
    if ! confirm "查看 $pkg 的卸载计划？"; then
        info "保留 $pkg。"
        return 0
    fi
    if ! simulation="$(LC_ALL=C apt-get -s purge "$pkg" 2>&1)"; then
        warn "$pkg 卸载模拟失败，已跳过。"
        printf '%s\n' "$simulation"
        return 1
    fi
    printf '%s\n' "$simulation"
    if ! review_removals "$simulation" "$pkg"; then
        warn "未能确认计划只卸载 $pkg，已取消卸载。"
        return 1
    fi
    if ! confirm "卸载 $pkg 并清除其配置？"; then
        info "保留 $pkg。"
        return 0
    fi
    if apt_is_busy; then
        warn "APT 或 dpkg 正忙或锁状态不明，已取消卸载 $pkg。"
        return 1
    fi
    # 再次模拟并核对删除清单，避免按过期预览执行 purge。
    if ! current_simulation="$(LC_ALL=C apt-get -s purge "$pkg" 2>&1)"; then
        warn "$pkg 执行前重新模拟失败，已取消卸载。"
        printf '%s\n' "$current_simulation"
        return 1
    fi
    if [[ "$current_simulation" != "$simulation" ]]; then
        warn "$pkg 确认后 APT 删除计划已变化，已取消卸载。"
        printf '%s\n' "$current_simulation"
        return 1
    fi
    if ! execute_reviewed_removal "$current_simulation" purge "$pkg"; then
        fail "$pkg 卸载失败，请检查 APT 输出。"
        return 1
    fi
    log "$pkg 已卸载。"
}

review_optional_packages() {
    local failed=0
    review_model_plugin || failed=1
    echo
    ui_section "开发组件" "仅供查看，不自动卸载"
    dpkg-query -W -f='${binary:Package}\t${Version}\n' \
        'gcc*' 'g++*' 'make' 'linux-headers*' 2>/dev/null |
        awk -F '\t' 'NF>=2 && $2!="" {printf "  %-36s  %s\n", $1, $2}' || true
    info "编译驱动或使用 DKMS 时可能需要 GCC、G++ 和内核头文件。"
    return "$failed"
}

# 只检查正在运行的事务，不删除锁文件。实际清理由包管理器自行加锁执行。
rpm_cache_busy() {
    local file pid
    for file in "$RUNTIME_DIR/yum.pid" "$RUNTIME_DIR/dnf.pid" "$RPM_CACHE_DIR"/{metadata,download,rpmdb}_lock.pid; do
        [[ ! -L "$file" ]] || return 0
        [[ -e "$file" ]] || continue
        [[ -f "$file" && -r "$file" ]] || return 0
        pid="$(cat -- "$file" 2>/dev/null)" || return 0
        [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 0
        [[ -d "/proc/$pid" ]] && return 0
    done
    return 1
}

clean_rpm_cache() {
    local target label name="${PKG_MANAGER^^}"
    case "$1" in
        safe) target=packages; label="下载缓存" ;;
        deep) target=all; label="下载缓存和仓库元数据" ;;
        *) return 1 ;;
    esac
    ui_section "$name $label"
    if ! command -v "$PKG_MANAGER" >/dev/null 2>&1; then
        warn "未找到可用的 DNF、DNF5 或 YUM，已保留软件缓存。"
        return 1
    fi
    if rpm_cache_busy; then
        warn "$name 正忙或锁状态不明，已保留软件缓存。"
        return 1
    fi
    if timeout -k 5 180 "$PKG_MANAGER" clean "$target" </dev/null; then
        log "已清理 $name $label。"
    else
        fail "$name 缓存清理失败。"
        return 1
    fi
}

clean_package_cache() {
    local failed=0
    if [[ "$PKG_MANAGER" != apt ]]; then
        clean_rpm_cache "$1"
        return $?
    fi
    if ! command -v apt-get >/dev/null; then warn "未找到 apt-get，已保留 APT 缓存。"; return 1; fi
    clean_apt || return 1
    if [[ "$1" == deep ]]; then
        clean_apt_lists_review || failed=1
        clean_apt_binary_cache || failed=1
    fi
    return "$failed"
}

clean_active_logs() {
    local action="$1" file failed=0 identity count=0
    [[ "$action" == preview || "$action" == apply ]] || return 1
    if [[ "$action" == apply ]]; then
        printf '\n'
        ui_section "系统日志与登录记录" "清空内容，保留文件"
    fi
    # 保持原清理范围，CentOS 不访问 APT、dpkg 的日志路径。
    local -a files=(/var/log/messages /var/log/btmp /var/log/wtmp)
    if [[ "$PKG_MANAGER" == apt ]]; then
        files+=(/var/log/syslog /var/log/auth.log /var/log/kern.log
                /var/log/daemon.log /var/log/user.log /var/log/debug
                /var/log/dpkg.log /var/log/alternatives.log
                /var/log/apt/history.log /var/log/apt/term.log)
    fi
    for file in "${files[@]}"; do
        [[ -f "$file" ]] || continue
        if [[ -L /var || -L /var/log || -L "$file" || -L "${file%/*}" ]] ||
           ! identity="$(stat -c '%d:%i:%h' -- "$file")" || [[ "$identity" != *:1 ]]; then
            warn "日志路径或链接数异常，已保留 $file"
            failed=1
            continue
        fi
        if [[ "$action" == preview ]]; then
            reviewed_logs["$file"]="$identity"
            count=$((count + 1))
            continue
        fi
        if [[ "${reviewed_logs[$file]:-}" != "$identity" ]]; then
            warn "该文件为新增或已替换，已保留 $file"
            continue
        fi
        # 只读文件系统/挂载或权限异常时，清空失败计入本轮失败；不尝试 remount 或绕过挂载属性。
        if : > "$file"; then
            log "已清空 $file"
        else
            fail "无法清空 $file"
            failed=1
        fi
    done
    if [[ "$action" == preview ]]; then
        ui_field "活动日志" "共 $count 个现有文件，含匹配的登录记录"
        for file in "${files[@]}"; do
            if [[ -n "${reviewed_logs[$file]:-}" ]]; then ui_note "  $file"; fi
        done
    fi
    return "$failed"
}

clean_deep_journal() {
    local help_text option
    local -a args
    echo
    if ! command -v journalctl >/dev/null 2>&1; then
        warn "未检测到 journalctl，跳过。"
        return 1
    fi
    help_text="$(LC_ALL=C timeout -k 2 15 journalctl --help 2>/dev/null)" || { warn "无法确认 journalctl 功能。"; return 1; }
    ui_section "systemd 日志" "清理归档，不限天数"
    option="--vacuum-size=1"
    if [[ "$help_text" != *"${option%%=*}"* ]]; then
        warn "当前 journalctl 不支持 ${option%%=*}，已保留日志。"
        return 1
    fi
    # 部分 CentOS 7 版本提供 vacuum 但无 --rotate，只清理已有归档。
    args=("$option")
    if [[ "$help_text" == *--rotate* ]]; then
        args=(--rotate "$option")
    else
        info "当前 journalctl 不支持轮转，仅清理已有归档。"
    fi
    if timeout -k 5 240 journalctl "${args[@]}"; then
        log "已清理 systemd 归档日志。"
    else
        fail "systemd 日志未完全清理。"
        return 1
    fi
}

clean_journal() {
    local options
    if ! has_systemd || ! command -v journalctl >/dev/null; then
        info "未检测到本机 systemd 日志服务，已跳过归档日志。"
        return 0
    fi
    if [[ "${1:-safe}" == deep ]]; then
        clean_deep_journal
        return $?
    fi
    options="$(timeout -k 2 15 journalctl --help 2>/dev/null)" || return 1
    if [[ "$options" != *--vacuum-time* ]]; then
        info "当前 journalctl 不支持按天清理，已保留归档日志。"
        return 0
    fi
    if timeout -k 5 120 journalctl --vacuum-time="${LOG_DAYS}d" --quiet; then
        log "已处理超过 $LOG_DAYS 天的 systemd 归档日志。"
    else
        warn "归档日志清理未完成。"
        return 1
    fi
}

tmpfiles_build_excludes() {
    local dir
    if [[ "${1:-safe}" == deep ]]; then
        # 深度模式采用本机配置的清理规则，同时保护预览清单和本工具任务日志。
        TMPFILES_EXCLUDE_ARGS=("--exclude-prefix=$SCHEDULE_LOG_DIR" "--exclude-prefix=$SYSCLEAN_WORK")
        if [[ " ${retained_categories:-} " == *" logs "* ]]; then TMPFILES_EXCLUDE_ARGS+=(--exclude-prefix=/var/log); fi
        if [[ " ${retained_categories:-} " == *" crash "* ]]; then TMPFILES_EXCLUDE_ARGS+=(--exclude-prefix=/var/crash); fi
    else
        TMPFILES_EXCLUDE_ARGS=(--prefix=/tmp --prefix=/var/tmp)
    fi
    # 暂存目录由分类扫描统一处理，避免系统规则先清掉快照或未满 7 天的文件。
    for dir in /var/tmp/{arinode-release.,arinode-upgrade-manager.,xboard-apt.}* \
               /tmp/{arinode-setup-,arinode-panel-cert-check-}* \
               /tmp/install-deps[.-]* /var/tmp/install-deps[.-]* /tmp/systemd-private-* /var/tmp/systemd-private-*; do
        [[ -d "$dir" ]] || continue
        TMPFILES_EXCLUDE_ARGS+=("--exclude-prefix=$dir")
    done
}

# 旧版 systemd 没有 --replace。按 /etc、/run、/usr/lib 优先级选取同名规则，
# 再按文件名排序；额外排除规则仅存于持锁期间的私有工作目录。
legacy_tmpfiles_clean() {
    local dir path name
    local -A selected=()
    local -a configs
    [[ -n "$SYSCLEAN_WORK" && -d "$SYSCLEAN_WORK" ]] || return 1
    cat > "$SYSCLEAN_WORK/keep.conf" || return 1
    [[ -s "$SYSCLEAN_WORK/keep.conf" ]] || {
        err "临时文件保护规则为空，已跳过 tmpfiles 清理。"
        return 1
    }
    configs=("$SYSCLEAN_WORK/keep.conf")
    : > "$SYSCLEAN_WORK/names" || return 1
    for dir in /usr/lib/tmpfiles.d /run/tmpfiles.d /etc/tmpfiles.d; do
        for path in "$dir"/*.conf; do
            [[ -e "$path" || -L "$path" ]] || continue
            name="${path##*/}"
            selected["$name"]="$path"
            printf '%s\0' "$name" >> "$SYSCLEAN_WORK/names" || return 1
        done
    done
    LC_ALL=C sort -zu "$SYSCLEAN_WORK/names" > "$SYSCLEAN_WORK/sorted" || return 1
    while IFS= read -r -d '' name; do
        path="${selected[$name]}"
        [[ "$path" -ef /dev/null ]] && continue
        [[ -f "$path" && -r "$path" ]] || return 1
        configs+=("$path")
    done < "$SYSCLEAN_WORK/sorted"
    timeout -k 5 300 systemd-tmpfiles --clean "${TMPFILES_EXCLUDE_ARGS[@]}" "${configs[@]}"
}

run_tmpfiles_rules() {
    local options
    options="$(LC_ALL=C systemd-tmpfiles --help 2>/dev/null)" || return 1
    if [[ "$options" != *--prefix=* || "$options" != *--exclude-prefix=* ]]; then
        info "本机临时文件工具无法限制清理目录，已跳过。"
        tmpfiles_skipped=1
        return 0
    fi
    if [[ "$options" == *--replace=* ]]; then
        timeout -k 5 300 systemd-tmpfiles --clean "${TMPFILES_EXCLUDE_ARGS[@]}" \
            --replace="/run/tmpfiles.d/sys-clean-${BASHPID}.conf" -
    else
        legacy_tmpfiles_clean
    fi
}

clean_temp() {
    local tmpfiles_skipped=0
    if ! has_systemd || ! command -v systemd-tmpfiles >/dev/null; then
        info "系统临时文件规则不可用，已跳过此步骤。"
        return 0
    fi
    tmpfiles_build_excludes "${1:-safe}"
    printf '\n'
    ui_section "系统临时文件" "按本机 systemd-tmpfiles 规则清理"
    # --exclude-prefix 过滤规则本身，父目录的清理规则仍可能清掉子目录。
    # 通过标准输入给本次调用补充 x 规则，不在系统中写入或修改 tmpfiles 配置。
    if run_tmpfiles_rules <<'TMPFILES_KEEP'
x /var/tmp/arinode-release.* - - - - -
x /var/tmp/arinode-upgrade-manager.* - - - - -
x /var/tmp/xboard-apt.* - - - - -
x /tmp/arinode-setup-* - - - - -
x /tmp/arinode-panel-cert-check-* - - - - -
x /tmp/install-deps[.-]* - - - - -
x /var/tmp/install-deps[.-]* - - - - -
x /tmp/systemd-private-* - - - - -
x /var/tmp/systemd-private-* - - - - -
TMPFILES_KEEP
    then
        if (( !tmpfiles_skipped )); then log "已执行系统临时文件清理规则。"; fi
    else
        fail "systemd-tmpfiles 执行失败。"
        return 1
    fi
}

preview_size() {
    local bytes
    if bytes="$(get_path_size_bytes "$2")"; then
        ui_field "$1" "$(format_size "$bytes")"
    else
        ui_field "$1" "无法估算" 33
    fi
}

deep_cleanup_preview() {
    warn "将清空指定活动日志和登录记录；逐项扫描不按固定天数筛选。系统临时文件仍按本机规则处理，请先备份。"
    printf '\n'
    ui_section "文件清单" "逐项复核，跳过新增、变动和使用中的项目"
    if (( can_scan )); then
        scan_candidates logs "$DEEP_DAYS" preview || preview_failed=1
        scan_candidates temp "$DEEP_DAYS" preview || preview_failed=1
        scan_candidates crash "$DEEP_DAYS" preview || preview_failed=1
    else
        warn "逐项检查不可用，已保留轮转日志、临时文件和崩溃报告。"
        preview_failed=1
        ui_field "跳过项目" "轮转日志、临时文件、崩溃报告；逐项核对不可用"
    fi
    ui_field "崩溃目录" "符合条件的报告目录按整组处理，包含其中的其他文件"
    if (( can_scan )) && [[ " $retained_categories " != *" temp "* ]] &&
       has_systemd && command -v systemd-tmpfiles >/dev/null; then
        ui_field "系统规则" "另执行本机 tmpfiles 清理规则，范围由系统配置决定"
    else
        ui_field "系统规则" "本次跳过 tmpfiles"
    fi
    printf '\n'
    ui_section "日志与登录记录" "清空内容，保留原文件"
    clean_active_logs preview || preview_failed=1
    if has_systemd && command -v journalctl >/dev/null; then
        ui_field "归档日志" "清理 systemd 归档，支持轮转时先轮转"
    else
        ui_field "归档日志" "本机服务不可用，跳过此项"
    fi
    printf '\n'
    ui_section "软件缓存" "目录总占用，实际清理量以执行结果为准"
    if [[ "$PKG_MANAGER" == apt ]]; then
        preview_size "下载缓存" /var/cache/apt/archives
        preview_size "索引目录" /var/lib/apt/lists
        ui_field "二进制缓存" "pkgcache.bin、srcpkgcache.bin"
        if (( can_scan )); then
            if apt_indexes preview; then indexes_ready=1; else preview_failed=1; fi
        else
            ui_field "软件索引" "无法逐项检查，保留现有索引" 33
        fi
        if apt_is_busy; then warn "APT 或 dpkg 正忙，执行时会重新检查。"; fi
        if (( indexes_ready )); then
            warn "清理索引后，安装或升级软件前需运行 apt-get update。"
        fi
    else
        preview_size "默认缓存" "$RPM_CACHE_DIR"
        ui_field "清理方式" "$PKG_MANAGER clean all"
        warn "清理仓库元数据后需要重新下载，请先确认软件源可用。"
    fi
    if [[ "$PKG_MANAGER" == apt && "$scheduled" == 0 ]]; then
        ui_field "另行确认" "卸载多余依赖或 Docker Model Runner 插件"
    else
        ui_field "已装软件" "全部保留"
    fi
    if (( preview_failed )); then warn "部分预览未完成，已排除对应项目。"; fi
}

# 以下状态由 system_cleanup 在函数动态作用域内提供给锁包装、预览和执行子函数。
# 子函数有意读取这些局部变量；重构调用链时应显式传参或同步调整本注释与声明。
system_cleanup() {
    local mode="$1" scheduled="${2:-0}" preview_only="${3:-0}"
    local days="$SAFE_DAYS" retained_categories="" preview_failed=0 can_scan=1
    # select_python 及预览/执行子函数通过 Bash 动态作用域共享本次清理的扫描器与状态。
    local SCAN_PYTHON="" require_preview=0 indexes_ready=0
    local -A reviewed_logs=()
    case "$mode" in
        safe) ;;
        deep) days="$DEEP_DAYS"; require_preview=1 ;;
        *) err "清理模式无效。"; return 1 ;;
    esac
    if ! command -v timeout >/dev/null; then err "缺少 timeout，已停止清理。"; return 1; fi
    SYSCLEAN_SCAN_LIMITATION=0
    if ! select_python; then
        can_scan=0
        SYSCLEAN_SCAN_LIMITATION=1
    fi
    run_with_cleanup_lock system_cleanup_locked
}

system_cleanup_locked() {
    if [[ "$mode" == deep ]]; then
        ui_title "深度清理预览" "尚未删除文件"
        deep_cleanup_preview || return 1
        if (( preview_only )); then
            ui_rule
            info "预览结束，未执行清理。"
            if (( preview_failed || !can_scan )); then return 1; fi
            return 0
        fi
    else
        ui_title "安全清理" "保留软件索引和已安装的软件"
        ui_field "软件缓存" "清理已下载的软件包"
        ui_field "归档日志" "保留最近 $LOG_DAYS 天，跳过活动和普通轮转日志"
        ui_field "临时文件" "按本机规则处理 /tmp 和 /var/tmp"
        ui_field "安装残留" "仅处理超过 $days 天的已知临时项目"
        ui_field "崩溃报告" "仅处理超过 $days 天的报告"
    fi
    if (( !scheduled )); then
        printf '\n'
        local question="开始安全清理？"
        if [[ "$mode" == deep ]]; then question="按预览执行深度清理？"; fi
        if ! confirm "$question"; then
            cancelled "未执行清理。"
            return 0
        fi
    fi
    system_cleanup_execute
}

system_cleanup_execute() {
    local before after failed="$preview_failed"
    before="$(get_disk_used)" || before=""
    # 先完成独立确认的软件操作，再处理索引。定时任务从不卸载软件。
    if [[ "$mode" == deep && "$PKG_MANAGER" == apt && "$scheduled" == 0 ]] &&
            command -v apt-get >/dev/null && command -v dpkg-query >/dev/null; then
        clean_apt_autoremove_review || failed=1
        review_optional_packages || failed=1
    fi
    ui_title "正在清理"
    clean_package_cache "$mode" || failed=1
    if [[ "$mode" == deep ]]; then clean_active_logs apply || failed=1; fi
    clean_journal "$mode" || failed=1
    if [[ "$mode" == safe || ( "$can_scan" == 1 && " $retained_categories " != *" temp "* ) ]]; then
        clean_temp "$mode" || failed=1
    fi
    if (( can_scan )); then
        if [[ "$mode" == deep ]]; then scan_candidates logs "$DEEP_DAYS" apply || failed=1; fi
        scan_candidates temp "$days" apply || failed=1
        scan_candidates crash "$days" apply || failed=1
    else
        warn "缺少 Python 3.6+，已保留需要逐项核对的文件。"
    fi
    after="$(get_disk_used)" || after=""

    ui_title "系统清理结果"

    if [[ "$before" =~ ^[0-9]+$ && "$after" =~ ^[0-9]+$ ]]; then
        if (( before > after )); then
            ui_field "净释放空间" "$(format_size "$((before-after))")" '1;32'
        elif (( before < after )); then
            ui_field "占用增加" "$(format_size "$((after-before))")" '1;33' >&2
        else
            info "根分区占用无变化。" >&2
        fi
    else
        info "无法统计根分区占用变化。"
    fi

    disk_usage || warn "无法读取根分区用量。"

    if has_systemd; then
        ui_section "服务状态" "只读检查"
        local unit_files
        unit_files="$(timeout -k 5 60 systemctl list-unit-files 2>/dev/null || true)"

        if grep -q '^ssh\.service' <<< "$unit_files"; then
            ui_status "SSH" "$(timeout -k 5 60 systemctl is-active ssh 2>/dev/null || true)"
        elif grep -q '^sshd\.service' <<< "$unit_files"; then
            ui_status "SSH" "$(timeout -k 5 60 systemctl is-active sshd 2>/dev/null || true)"
        else
            info "未找到 SSH 服务单元。"
        fi

        if grep -q '^docker\.service' <<< "$unit_files"; then
            ui_status "Docker" "$(timeout -k 5 60 systemctl is-active docker 2>/dev/null || true)"
        else
            info "未找到 Docker 服务单元。"
        fi
    fi
    printf '\n'
    if (( failed )); then
        warn "部分清理项目未完成，原因见上方提示。"
        return 1
    fi
    if (( can_scan )); then
        log "系统清理完成。"
    else
        log "已完成可执行的清理项目，未扫描的文件已保留。"
    fi
}

# ==================================================
# Docker 自定义网络
# ==================================================

# Docker 的不同版本分别暴露 Id 和 ID。两次检查必须使用同一套约束。
network_snapshot() {
    local id="$1" row full name driver scope used ingress config
    local fmt='{{.Name}} {{.Driver}} {{.Scope}} {{with .Containers}}{{len .}}{{else}}0{{end}} {{.Ingress}} {{.ConfigOnly}}'
    [[ "$id" =~ ^[a-zA-Z0-9]{12,64}$ ]] || return 1
    if ! row="$(docker_cli network inspect --format "{{.Id}} $fmt" "$id" 2>/dev/null)" ||
            [[ "$row" != "$id "* ]]; then
        row="$(docker_cli network inspect --format "{{.ID}} $fmt" "$id")" || return 1
    fi
    read -r full name driver scope used ingress config <<< "$row" || return 1
    [[ "$full" == "$id" && "$row" != *$'\n'* && "$name" =~ ^[a-zA-Z0-9_.-]+$ &&
       -n "$driver" && -n "$scope" && "$used" =~ ^[0-9]+$ &&
       "$ingress" =~ ^(true|false)$ && "$config" =~ ^(true|false)$ ]] || return 1
    case "$name" in bridge|none|host|ingress|docker_gwbridge) return 0 ;; esac
    if [[ "$scope" == local && "$used" == 0 && "$ingress" == false && "$config" == false ]]; then
        printf '%s\n' "$row"
    fi
}

# 已停止的容器可能没有活动端点，但保留了网络名称和网络 ID。
container_networks() {
    local output id
    # 尚未启动的容器可能只在 HostConfig 中指定网络，尚无活动端点。
    local fmt='{{with .HostConfig}}{{println .NetworkMode}}{{end}}{{range $k,$v := .NetworkSettings.Networks}}{{println $k}}{{println $v.NetworkID}}{{end}}'
    local -a batch=()
    output="$(docker_cli ps -aq --no-trunc)" || return 1
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        [[ "$id" =~ ^[a-fA-F0-9]{64}$ ]] || return 1
        batch+=("$id")
        if (( ${#batch[@]} == 64 )); then
            docker_cli container inspect --format "$fmt" "${batch[@]}" || return 1
            batch=()
        fi
    done <<< "$output"
    if (( ${#batch[@]} )); then
        docker_cli container inspect --format "$fmt" "${batch[@]}" || return 1
    fi
}

network_in_use() {
    local ref full
    [[ $'\n'"$1"$'\n' == *$'\n'"$2"$'\n'* || $'\n'"$1"$'\n' == *$'\n'"$3"$'\n'* ]] && return 0
    # NetworkMode 可为短 ID，也可能是恰好形似短 ID 的网络名。只核实匹配的前缀。
    while IFS= read -r ref; do
        [[ "$ref" =~ ^[a-f0-9]{1,63}$ && "$2" == "$ref"* ]] || continue
        if ! full="$(docker_cli network inspect --format '{{.Id}}' "$ref" 2>/dev/null)" ||
           [[ ! "$full" =~ ^[a-zA-Z0-9]{12,64}$ ]]; then
            full="$(docker_cli network inspect --format '{{.ID}}' "$ref" 2>/dev/null)" || return 0
        fi
        [[ ! "$full" =~ ^[a-zA-Z0-9]{12,64}$ || "$full" == "$2" ]] && return 0
    done <<< "$1"
    return 1
}

docker_network_list() {
    local ids id row name driver refs
    REVIEWED_NETWORKS=()
    info "保留内置网络、集群网络和容器仍引用的网络。"
    ids="$(docker_cli network ls -q --no-trunc --filter type=custom)" || return 1
    [[ -n "$ids" ]] || return 0
    refs="$(container_networks)" || return 1
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        row="$(network_snapshot "$id")" || return 1
        [[ -n "$row" ]] || continue
        read -r _ name driver _ <<< "$row" || return 1
        if network_in_use "$refs" "$id" "$name"; then continue; fi
        ui_field "网络名称" "$name    $driver"
        ui_field "网络 ID" "$id"
        REVIEWED_NETWORKS+=("$row")
    done <<< "$ids"
}

remove_reviewed_networks() {
    local id row current name refs
    (( ${#REVIEWED_NETWORKS[@]} )) || return 0
    refs="$(container_networks)" || return 1
    for row in "${REVIEWED_NETWORKS[@]}"; do
        read -r id name _ <<< "$row" || return 1
        if ! current="$(network_snapshot "$id")" || [[ "$current" != "$row" ]] ||
                network_in_use "$refs" "$id" "$name"; then
            warn "网络 $name 已变化或仍被引用，已停止删除。"
            return 1
        fi
        docker_cli network rm "$id" || return 1
    done
}

# ==================================================
# Docker 综合清理预览
# ==================================================

docker_comprehensive_preview() {
    local dangling_output preview_failed=0

    ui_section "[1/3]  悬空镜像" "仅清理无标签且未被容器引用的镜像"
    if dangling_output="$(docker_cli image ls -f dangling=true --format 'table {{.ID}}\t{{.Repository}}\t{{.Tag}}\t{{.Size}}' 2>/dev/null)"; then
        # Docker 表格为空时只返回表头。
        if [[ -z "$dangling_output" || ( "$dangling_output" == "IMAGE ID"* && "$dangling_output" != *$'\n'* ) ]]; then
            info "没有悬空镜像。"
        else
            printf '%s\n' "$dangling_output"
        fi
    else
        warn "无法读取悬空镜像列表。"
        preview_failed=1
    fi

    echo
    ui_section "[2/3]  构建缓存" "仅清理当前构建器未使用的缓存"
    if ! builder_usage; then
        warn "无法读取当前构建器的缓存。"
        preview_failed=1
    fi

    echo
    ui_section "[3/3]  自定义网络" "仅清理没有容器连接的本机网络"
    if ! docker_network_list; then
        warn "无法读取未使用网络列表。"
        preview_failed=1
    else
        ui_field "可清理网络" "${#REVIEWED_NETWORKS[@]} 个"
    fi
    return "$preview_failed"
}

# ==================================================
# Docker 综合清理
# ==================================================

docker_comprehensive_cleanup_execute() {
    local failed=0

    ui_title "Docker 清理进度"
    ui_section "[1/3]  悬空镜像"
    if docker_cli image prune -f; then
        log "悬空镜像清理完成。"
    else
        fail "悬空镜像清理失败。"
        failed=1
    fi

    echo
    ui_section "[2/3]  未使用的构建缓存"
    if builder_cleanup; then
        log "已清理当前构建器未使用的缓存。"
    else
        fail "当前构建器的缓存清理失败。"
        failed=1
    fi

    echo
    ui_section "[3/3]  空闲自定义网络"
    if remove_reviewed_networks; then
        log "已清理空闲的自定义网络。"
    else
        fail "未使用网络清理失败。"
        failed=1
    fi

    echo
    ui_title "Docker 清理结果" "当前空间占用"
    docker_cli system df || failed=1

    if (( failed == 0 )); then
        log "Docker 清理完成。"
        return 0
    fi
    warn "部分 Docker 清理或统计步骤未完成，原因见上方提示。"
    return 1
}

docker_comprehensive_cleanup_locked() {
    remember_images || return 1
    ui_title "Docker 清理预览" "确认后执行"

    if ! docker_comprehensive_preview; then
        warn "预览不完整，综合清理已取消。"
        return 1
    fi

    printf '\n'
    ui_section "保留内容"
    ui_note "保留所有容器、带标签的镜像、数据卷和宿主机项目文件。"
    printf '\n'
    if ! confirm "按预览执行 Docker 清理？"; then
        cancelled "未执行本次清理。"
        return 0
    fi

    check_images_unchanged || return 1
    docker_comprehensive_cleanup_execute
}

docker_comprehensive_cleanup() {
    run_with_cleanup_lock docker_comprehensive_cleanup_locked
}

# ==================================================
# 定时 Docker 清理（保留容器及数据卷）
# ==================================================

docker_scheduled_cleanup_execute() {
    local failed=0
    docker_cli image prune -f || { fail "悬空镜像清理失败。"; failed=1; }
    if ! builder_select || ! builder_cleanup; then fail "构建缓存清理失败。"; failed=1; fi
    if ! docker_network_list || ! remove_reviewed_networks; then fail "空闲网络清理失败。"; failed=1; fi

    echo
    ui_section "Docker 清理后" "当前空间占用"
    docker_cli system df || failed=1
    if (( failed == 0 )); then
        log "Docker 定时清理完成。"
        return 0
    fi
    warn "部分 Docker 清理或统计步骤未完成，原因见上方日志。"
    return 1
}

docker_scheduled_cleanup() {
    ui_title "Docker 定时清理"
    ui_field "清理范围" "悬空镜像、当前构建器的未使用缓存、空闲自定义网络"
    ui_field "保留范围" "所有容器（含已停止的容器）、带标签的镜像和数据卷"
    printf '\n'

    if ! check_docker; then
        warn "本次 Docker 清理未执行。"
        return 1
    fi

    run_with_cleanup_lock docker_scheduled_cleanup_execute
}

# ==================================================
# 系统信息
# ==================================================

# 只读页面不连接仍在监听的 docker.socket，以免唤醒已停止的服务。
check_docker_readonly() {
    local socket_rc=0
    if has_systemd; then
        timeout -k 2 10 systemctl is-active --quiet docker.socket >/dev/null 2>&1 || socket_rc=$?
        # 只有明确未运行或不存在才可跳过服务检查。超时和查询错误不代表套接字已关闭。
        if (( socket_rc != 3 && socket_rc != 4 )) &&
           ! timeout -k 2 10 systemctl is-active --quiet docker.service >/dev/null 2>&1; then
            ui_field "Docker" "服务未确认运行，跳过只读查询" 33
            return 1
        fi
    fi
    check_docker
}

# 概览只读取常用目录，按 D 后才扫描根分区和大文件。
ui_resource_usage() {
    local disk total used available pct color=32 memory swap amounts
    disk="$(LC_ALL=C df -P -h / 2>/dev/null | awk 'NR==2 {print $2,$3,$4,$5}')" || disk=''
    if [[ -n "$disk" ]]; then
        read -r total used available pct <<< "$disk"
        case "$pct" in
            8[0-9]%) color='1;33' ;;
            9[0-9]%|[0-9][0-9][0-9]%) color='1;31' ;;
        esac
        ui_field "根分区" "$used / $total（$pct）  可用 $available" "$color"
    else
        ui_field "根分区" "暂时无法读取" 33
    fi
    local memunit=""
    if ! memory="$(LC_ALL=C free -h 2>/dev/null)"; then
        memunit=" MiB"
        memory="$(LC_ALL=C free -m 2>/dev/null)" || memory=""
    fi
    if [[ -n "$memory" ]]; then
        total="" used="" available=""
        read -r total used available < <(awk '$1=="Mem:" {print $2,$3, (NF>=7 ? $7 : "")}' <<< "$memory") || :
        amounts="${used:-未知} / ${total:-未知}$memunit"
        ui_field "内存" "$amounts${available:+  可用 $available$memunit}"
        swap="$(awk '$1=="Swap:" {print ($2 ~ /^0(B|\.0+)?$/ ? "未启用" : "已用 " $3 " / " $2)}' <<< "$memory")"
        if [[ -n "$memunit" && "$swap" == 已用* ]]; then swap+="$memunit"; fi
        ui_field "交换空间" "${swap:-未知}"
    else
        ui_field "内存" "暂时无法读取" 33
    fi
}

ui_directory_usage() {
    local size path journal
    local -A sizes=()
    local -a cache_paths
    if [[ "$PKG_MANAGER" == apt ]]; then
        cache_paths=(/var/cache/apt/archives /var/lib/apt/lists)
    else
        cache_paths=("$RPM_CACHE_DIR")
    fi
    while read -r size path; do
        [[ "$size" != 0 ]] || size=0B
        [[ -n "$path" ]] && sizes["$path"]="$size"
    done < <(LC_ALL=C timeout -k 3 60 du -shx "${cache_paths[@]}" \
        /var/log /tmp /var/tmp 2>/dev/null)
    journal="$(LC_ALL=C timeout -k 2 30 journalctl --disk-usage 2>/dev/null |
        awk '/take up / {sub(/^.*take up /,""); print $1; exit}')" || journal=''
    ui_line "$UI_C_TITLE" "常用目录占用"
    ui_field "日志" "/var/log ${sizes[/var/log]:-未知}${journal:+    systemd 日志 $journal}"
    ui_field "临时文件" "/tmp ${sizes[/tmp]:-未知}    /var/tmp ${sizes[/var/tmp]:-未知}"
    if [[ "$PKG_MANAGER" == apt ]]; then
        ui_field "APT" "下载缓存 ${sizes[/var/cache/apt/archives]:-未知}    软件索引 ${sizes[/var/lib/apt/lists]:-未知}"
    else
        ui_field "${PKG_MANAGER^^}" "默认缓存目录 $RPM_CACHE_DIR    ${sizes[$RPM_CACHE_DIR]:-无数据}"
    fi
}

ui_docker_usage() {
    local version usage
    version="$(docker_cli version --format '{{.Server.Version}}' 2>/dev/null)" || version=''
    ui_line "$UI_C_TITLE" "Docker 占用" "${version:+    v$version}"
    if ! usage="$(LC_ALL=C docker_cli system df 2>/dev/null)"; then
        warn "暂时无法读取 Docker 占用。"
        return 0
    fi
    # 只展示有内容的类别。使用 Docker 报告的总大小，避免累加共享镜像层。
    awk '
        function item(label, count, size) {
            seen++
            if (count=="0" && size ~ /^0([.]0+)?B$/) return
            printf "  %s%s 个    %s\n", label, count, size
            shown++
        }
        $1=="Images"                  {item("镜像        ", $2, $4)}
        $1=="Containers"              {item("容器        ", $2, $4)}
        $1=="Local" && $2=="Volumes"  {item("数据卷      ", $3, $5)}
        $1=="Build" && $2=="Cache"    {item("构建缓存    ", $3, $5)}
        END {
            if (!seen) print "  暂时无法读取 Docker 占用。"
            else if (!shown) print "  暂无镜像、容器、数据卷或构建缓存。"
        }' <<< "$usage"
}

ui_docker_list() {
    local label="$1" rows
    shift
    if ! rows="$(docker_cli "$@" 2>/dev/null)"; then
        warn "无法读取 Docker ${label}。"
    elif [[ -n "$rows" ]]; then
        printf '\n'
        ui_section "Docker $label"
        printf '%s\n' "$rows"
    fi
}

show_usage_details() {
    local model row path size total n=0
    ui_clear
    ui_title "系统与磁盘明细" "只读"
    ui_field "主机名称" "$(hostname)"
    ui_field "内核版本" "$(uname -r)"
    model="$(LC_ALL=C lscpu 2>/dev/null | awk -F: '/^Model name:/ {sub(/^[ \t]+/,"",$2); print $2}')" || model=''
    [[ -z "$model" ]] || ui_field "CPU 型号" "$model"

    printf '\n'
    ui_section "磁盘分区" "不含临时文件系统"
    LC_ALL=C df -hPT -x tmpfs -x devtmpfs 2>/dev/null | awk '
        NR>1 {
            target=$7
            for(i=8;i<=NF;i++) target=target " " $i
            printf "  %-10s  %s  %s    已用 %s / %s    可用 %s    %s\n", target,$1,$2,$4,$3,$5,$6
        }' || warn "分区信息不完整。"

    printf '\n'
    ui_section "根分区目录" "占用前 5 名"
    info "正在统计目录大小，请稍候。"
    LC_ALL=C timeout -k 5 120 du -xhd1 -0 / 2>/dev/null | LC_ALL=C sort -zhr |
        {
            while IFS= read -r -d '' row; do
                path="${row#*$'\t'}"
                size="${row%%$'\t'*}"
                if [[ "$path" != / && "$size" != 0 ]] && (( n < 5 )); then
                    printf '  %9s  %q\n' "$size" "$path"
                    n=$((n+1))
                fi
            done
            if (( n == 0 )); then ui_line '' '暂无目录占用数据。'; fi
        } || warn "根目录统计超时或不完整。"
    show_top_files /var/log 5
    show_top_files /var/tmp 5

    if [[ "$1" == 1 ]] && check_docker_readonly; then
        ui_docker_list "镜像" image ls --format '  {{.Repository}}:{{.Tag}}    {{.Size}}'
        ui_docker_list "容器" ps -a --size --format '  {{.Names}}    {{.Status}}    {{.Size}}'
        ui_docker_list "数据卷" volume ls --format '  {{.Name}}    {{.Driver}}'
        if builder_select && [[ -n "$BUILDER_NAME" ]]; then
            # 构建器可能返回成百上千个缓存 ID，明细页只保留总量。
            if total="$(LC_ALL=C docker_cli buildx du --builder "$BUILDER_NAME" 2>/dev/null |
                awk '$1=="Total:" {print $2}')"; then
                if [[ -n "$total" && "$total" != 0B ]]; then
                    printf '\n'
                    ui_field "构建缓存" "$total    构建器 $BUILDER_NAME"
                fi
            else
                warn "无法读取构建缓存占用。"
            fi
        fi
    fi
    ui_rule
}

show_system_info() {
    local cores runtime choice docker_ready=0
    ui_clear
    ui_title "系统与磁盘概览" "只读"
    ui_resource_usage
    printf '\n'
    cores="$(nproc 2>/dev/null)" || cores=''
    runtime="$(awk '{
        s=int($1)
        if (s>=86400) printf "%d 天 ",s/86400
        if (s>=3600) printf "%d 小时 ",s%86400/3600
        printf "%d 分钟",s%3600/60
    }' /proc/uptime 2>/dev/null)" || runtime=''
    ui_field "操作系统" "$OS_NAME  $ARCH${cores:+  $cores 核}"
    ui_field "运行时间" "${runtime:-未知}"
    printf '\n'
    ui_directory_usage
    printf '\n'
    if ! command -v docker >/dev/null 2>&1; then
        ui_field "Docker" "未安装"
    elif check_docker_readonly; then
        docker_ready=1
        ui_docker_usage
    fi
    ui_rule
    read -r -p "  ${UI_PICK}[D]${UI_END} 明细  ${UI_PICK}[0/回车]${UI_END} 返回 > " choice || return 0
    case "$choice" in
        d|D) show_usage_details "$docker_ready"; pause ;;
    esac
}

# ==================================================
# 定时清理管理（systemd timer）
# ==================================================

ensure_schedule_log_dir() {
    local owner
    [[ -d /var/log && ! -L /var/log && ! -L /var ]] || { err "/var/log 路径异常。"; return 1; }
    if [[ -L "$SCHEDULE_LOG_DIR" ]]; then
        err "日志目录为符号链接，已停止访问 $SCHEDULE_LOG_DIR"
        return 1
    fi
    if [[ -e "$SCHEDULE_LOG_DIR" && ! -d "$SCHEDULE_LOG_DIR" ]]; then
        err "日志路径 $SCHEDULE_LOG_DIR 必须是普通目录。"
        return 1
    fi
    if [[ "${1:-write}" == read && ! -d "$SCHEDULE_LOG_DIR" ]]; then return 1; fi
    if [[ ! -d "$SCHEDULE_LOG_DIR" ]] && ! mkdir -m 0750 -- "$SCHEDULE_LOG_DIR"; then
        err "无法创建日志目录 $SCHEDULE_LOG_DIR。"
        return 1
    fi
    if [[ -L "$SCHEDULE_LOG_DIR" || ! -d "$SCHEDULE_LOG_DIR" ]]; then
        err "日志目录 $SCHEDULE_LOG_DIR 状态异常。"
        return 1
    fi
    owner="$(stat -c '%u' -- "$SCHEDULE_LOG_DIR" 2>/dev/null)" || {
        err "无法确认日志目录 $SCHEDULE_LOG_DIR 的所有者。"
        return 1
    }
    if [[ "$owner" != "0" ]]; then
        err "日志目录须归 root 所有。当前 UID 为 ${owner}，目录为 $SCHEDULE_LOG_DIR"
        return 1
    fi
    local mode
    mode="$(stat -c %a -- "$SCHEDULE_LOG_DIR")" || return 1
    if [[ ! "$mode" =~ ^[0-7]{3,4}$ ]] || (( (8#$mode & 0022) != 0 )); then
        err "日志目录可由其他用户修改，已停止访问。"
        return 1
    fi
    if [[ "${1:-write}" == read ]]; then return 0; fi
    # 不扩大已有私有目录的权限。
    if (( (8#$mode & 0007) != 0 )); then chmod o-rwx -- "$SCHEDULE_LOG_DIR" || return 1; fi
}

validate_schedule_log_file() {
    local file="$1"
    if [[ -L "$file" || ( -e "$file" && ! -f "$file" ) ]]; then
        err "日志为符号链接或非常规文件，已停止访问 $file"
        return 1
    fi
    if [[ -e "$file" ]]; then
        local mode
        if ! mode="$(stat -c %a -- "$file")" ||
           [[ ! -O "$file" || "$(stat -c %h -- "$file")" != 1 || ! "$mode" =~ ^[0-7]{3,4}$ ]] ||
           (( (8#$mode & 0022) != 0 )); then
            err "日志所有者、权限或硬链接数量异常，已停止访问 $file"
            return 1
        fi
    fi
}

schedule_script_path() {
    readlink -f -- "$0"
}

schedule_unit_exists() {
    local id="$1"
    local timer_file="$UNIT_DIR/${SCHEDULE_UNIT_PREFIX}-${id}.timer"
    local service_file="$UNIT_DIR/${SCHEDULE_UNIT_PREFIX}-${id}.service"
    [[ -e "$timer_file" || -L "$timer_file" || -e "$service_file" || -L "$service_file" ]]
}

schedule_profile_label() {
    case "$1" in
        safe) echo "安全清理" ;;
        deep) echo "深度清理（定时模式，不卸载软件）" ;;
        docker) echo "Docker 定时清理（悬空镜像、构建缓存及未使用网络）" ;;
        safe-docker) echo "安全清理 + Docker 定时清理（悬空镜像、构建缓存及未使用网络）" ;;
        deep-docker) echo "深度清理 + Docker 定时清理（悬空镜像、构建缓存及未使用网络）" ;;
        *) echo "未知任务类型" ;;
    esac
}

# systemd ExecStart 使用自己的引号规则；转义路径中的反斜杠、双引号和 % specifier。
systemd_quote_arg() {
    local value="$1"
    value="${value//\\/\\\\}"
    value="${value//\"/\\\"}"
    value="${value//%/%%}"
    printf '"%s"' "$value"
}

valid_script_path() {
    local file="$1" part="$1" mode
    local allowed='^/[a-zA-Z0-9/._+() -]+$'
    [[ "$file" =~ $allowed && -f "$file" && ! -L "$file" ]] || return 1
    while [[ "$part" != / ]]; do
        [[ ! -L "$part" && -O "$part" ]] || return 1
        mode="$(stat -c %a -- "$part")" || return 1
        [[ "$mode" =~ ^[0-7]{3,4}$ ]] || return 1
        (( (8#$mode & 0022) == 0 )) || return 1
        part="${part%/*}"
        [[ -n "$part" ]] || break
    done
}

# systemd 219 没有统一的 --value 支持。只接受完整的 ActiveState 属性。
unit_active_state() {
    local result line
    result="$(timeout -k 5 60 systemctl show -p ActiveState "$1")" || return 1
    while IFS= read -r line; do
        if [[ "$line" =~ ^ActiveState=([a-z-]+)$ ]]; then
            printf '%s\n' "${BASH_REMATCH[1]}"
            return 0
        fi
    done <<< "$result"
    return 1
}

# 新建与删除共用单元锁。只回收本次写入的文件，删除时尽量恢复原启用/运行状态。
finish_unit_transaction() {
    local rc=$? failed=0 ext path
    trap - EXIT
    trap '' HUP TERM INT
    if (( !done_ok )); then
        if [[ "$operation" == create ]]; then
            if (( enabling )); then
                timeout -k 5 60 systemctl stop "$unit.timer" >/dev/null 2>&1 || failed=1
                timeout -k 5 60 systemctl disable "$unit.timer" >/dev/null 2>&1 || failed=1
            fi
            for ext in timer service; do
                path="$unit_dir/$unit.$ext"
                if [[ -f "$stage/$unit.$ext" && "$path" -ef "$stage/$unit.$ext" && ! -L "$path" ]]; then
                    rm -f -- "$path" || failed=1
                fi
            done
        else
            for ext in service timer; do
                path="$unit_dir/$unit.$ext"
                if [[ -f "$stage/$unit.$ext" ]]; then
                    if [[ ! -e "$path" && ! -L "$path" ]]; then
                        ln -T -- "$stage/$unit.$ext" "$path" || failed=1
                    elif [[ ! "$path" -ef "$stage/$unit.$ext" || -L "$path" ]]; then
                        failed=1
                    fi
                fi
            done
        fi
        if (( changed )); then
            timeout -k 5 60 systemctl daemon-reload || failed=1
            if [[ "$operation" == delete ]]; then
                if (( was_enabled )); then timeout -k 5 60 systemctl enable "$unit.timer" || failed=1; fi
                if (( was_active )); then timeout -k 5 60 systemctl start "$unit.timer" || failed=1; fi
            fi
        fi
        (( rc != 0 )) || rc=1
    fi
    if (( failed )); then
        err "定时任务恢复未完成。请检查暂存目录 $stage。"
        rc=1
    else
        if ! rm -f -- "$stage/$unit.service" "$stage/$unit.timer" || ! rmdir -- "$stage"; then
            warn "无法清理定时任务暂存目录 $stage"
        fi
    fi
    exit "$rc"
}

# 仅在定时器停用、单元移除且 daemon-reload 成功后调用。先核对两份日志再删除。
remove_task_logs() {
    local id="$1" summary="$SCHEDULE_LOG_DIR/$1.log" detail="$SCHEDULE_LOG_DIR/$1.detail.log" failed=0
    [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || return 1
    if [[ ! -e "$SCHEDULE_LOG_DIR" && ! -L "$SCHEDULE_LOG_DIR" ]]; then
        info "该任务没有执行日志。"
        return 0
    fi
    ensure_schedule_log_dir || return 1
    validate_schedule_log_file "$summary" || return 1
    validate_schedule_log_file "$detail" || return 1
    if [[ ! -e "$summary" && ! -e "$detail" ]]; then
        info "该任务没有执行日志。"
        return 0
    fi
    if [[ -e "$summary" ]]; then
        if rm -f -- "$summary" && [[ ! -e "$summary" && ! -L "$summary" ]]; then
            info "已删除摘要日志。"
        else
            warn "摘要日志仍未删除：$summary"
            failed=1
        fi
    fi
    if [[ -e "$detail" ]]; then
        if rm -f -- "$detail" && [[ ! -e "$detail" && ! -L "$detail" ]]; then
            info "已删除详细日志。"
        else
            warn "详细日志仍未删除：$detail"
            failed=1
        fi
    fi
    if (( failed )); then
        warn "任务本身已删除，但部分执行日志仍有残留。"
        return 1
    fi
    info "已删除该任务的全部执行日志。"
}

manage_unit() (
    # 第三个参数在创建时为计时方式，在删除时为日志处理方式。
    local operation="$1" id="$2" mode="${3:-}" schedule_value="${4:-}" profile="${5:-}" persistent="${6:-}"
    local unit_dir="$UNIT_DIR" unit="$SCHEDULE_UNIT_PREFIX-$id" stage script_path timer_schedule ext path state
    local changed=0 done_ok=0 enabling=0 was_enabled=0 was_active=0
    local analyze_help verify_units=0 epoch now
    [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || return 1
    acquire_lock "$SCHEDULE_LOCK_FILE" 10 || return 1
    has_systemd || { err "systemd 未运行，无法修改定时任务。"; return 1; }
    private_directory "$unit_dir" || { err "systemd 目录权限异常。"; return 1; }
    if [[ "$operation" == create ]]; then
        if schedule_unit_exists "$id"; then err "编号已被占用，请重新创建。"; return 1; fi
        if ! script_path="$(schedule_script_path)" || ! valid_script_path "$script_path"; then
            err "脚本及上级目录须归 root 所有，其他用户不可写。"
            info "脚本路径支持空格和括号；请确保脚本及上级目录归 root 所有且不可被其他用户写入。" >&2
            return 1
        fi
        [[ "$profile" =~ ^(safe|deep|docker|safe-docker|deep-docker)$ ]] || return 1
        analyze_help="$(LC_ALL=C systemd-analyze --help 2>/dev/null)" || return 1
        if [[ "$mode" == interval ]]; then
            [[ "$schedule_value" =~ ^[1-9][0-9]{0,5}(min|h|d)$ && "$persistent" == false ]] || return 1
            if grep -Eq '^[[:space:]]*timespan[[:space:]]' <<< "$analyze_help"; then
                systemd-analyze timespan "$schedule_value" >/dev/null || return 1
            else
                verify_units=1
            fi
            printf -v timer_schedule 'OnActiveSec=%s\nOnUnitActiveSec=%s' "$schedule_value" "$schedule_value"
        else
            [[ "$schedule_value" =~ ^[A-Za-z0-9*:\ -]+$ && "$persistent" == true ]] || return 1
            if grep -Eq '^[[:space:]]*calendar[[:space:]]' <<< "$analyze_help"; then
                env -u TZ systemd-analyze calendar "$schedule_value" >/dev/null || return 1
            else
                verify_units=1
            fi
            if [[ "$schedule_value" =~ ^[0-9]{4}- ]]; then
                if ! epoch="$(env -u TZ date -d "$schedule_value" +%s 2>/dev/null)" || ! now="$(date +%s)" || (( epoch <= now )); then
                    warn "日期无效或指定时间已过，已取消。"
                    return 1
                fi
            fi
            timer_schedule="OnCalendar=$schedule_value"
        fi
        ensure_schedule_log_dir || return 1
        validate_schedule_log_file "$SCHEDULE_LOG_DIR/$id.log" || return 1
        validate_schedule_log_file "$SCHEDULE_LOG_DIR/$id.detail.log" || return 1
        if [[ -e "$SCHEDULE_LOG_DIR/$id.log" || -e "$SCHEDULE_LOG_DIR/$id.detail.log" ]]; then
            err "任务编号已有历史记录，请重新创建。"
            return 1
        fi
    elif [[ "$operation" == delete ]]; then
        case "$mode" in
            keep|remove) ;;
            *) err "未指定日志处理方式。"; return 1 ;;
        esac
        for ext in timer service; do
            path="$unit_dir/$unit.$ext"
            [[ -f "$path" && ! -L "$path" && -O "$path" ]] ||
                { err "单元文件不完整或路径异常，已保留 $path。"; return 1; }
        done
        if ! grep -Fxq "Environment=SYSCLEAN_TASK_ID=$id" "$unit_dir/$unit.service" ||
           ! grep -Fxq "Unit=$unit.service" "$unit_dir/$unit.timer"; then
            err "无法确认任务由本工具创建，已保留原文件。"
            return 1
        fi
        if schedule_log_task_is_active "$id"; then warn "服务运行中或状态不明，取消删除。"; return 1; fi
        # 与定时写入和菜单清理共用日志锁。子 shell 退出时同时释放两把锁。
        if [[ "$mode" == remove ]]; then
            acquire_lock "$CLEANUP_LOCK_FILE" 10 || return 1
        fi
        state="$(timeout -k 5 60 systemctl is-enabled "$unit.timer" 2>/dev/null)" || :
        case "$state" in enabled) was_enabled=1 ;; disabled) ;; *) err "无法确认定时器启用状态。"; return 1 ;; esac
        state="$(unit_active_state "$unit.timer")" || return 1
        case "$state" in active) was_active=1 ;; inactive|failed) ;; *) warn "定时器状态不稳定。"; return 1 ;; esac
    else
        return 1
    fi

    stage="$(mktemp -d "$unit_dir/.sys-clean.XXXXXXXX")" || return 1
    trap 'finish_unit_transaction' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    if [[ "$operation" == create ]]; then
        local quoted_script
        quoted_script="$(systemd_quote_arg "$script_path")" || return 1
        cat >"$stage/$unit.service" <<EOF || return 1
[Unit]
Description=Linux VPS 系统清理定时任务 $id
After=local-fs.target

[Service]
Type=oneshot
Environment=SYSCLEAN_TASK_ID=$id
ExecStart=/bin/bash $quoted_script --scheduled $profile
StandardOutput=journal
StandardError=journal
EOF
        cat >"$stage/$unit.timer" <<EOF || return 1
[Unit]
Description=Linux VPS 系统清理计划 $id

[Timer]
$timer_schedule
Persistent=$persistent
AccuracySec=1s
Unit=$unit.service

[Install]
WantedBy=timers.target
EOF
        chmod 0644 "$stage/$unit.service" "$stage/$unit.timer" || return 1
        # 旧版缺少 timespan 或 calendar 时，在发布前直接验证整组单元文件。
        if (( verify_units )); then
            timeout -k 5 60 systemd-analyze verify "$stage/$unit.service" "$stage/$unit.timer" || return 1
        fi
        changed=1
        for ext in service timer; do
            ln -T -- "$stage/$unit.$ext" "$unit_dir/$unit.$ext" || return 1
        done
        timeout -k 5 60 systemctl daemon-reload || return 1
        enabling=1
        timeout -k 5 60 systemctl enable "$unit.timer" || return 1
        timeout -k 5 60 systemctl start "$unit.timer" || return 1
        timeout -k 5 60 systemctl is-active --quiet "$unit.timer" || return 1
        done_ok=1
        log "已创建并启用定时任务 $id。"
        ui_field "摘要日志" "$SCHEDULE_LOG_DIR/$id.log"
        ui_field "详细日志" "$SCHEDULE_LOG_DIR/$id.detail.log"
    else
        for ext in service timer; do
            ln -T -- "$unit_dir/$unit.$ext" "$stage/$unit.$ext" || return 1
        done
        changed=1
        if ! timeout -k 5 60 systemctl stop "$unit.timer" ||
           ! timeout -k 5 60 systemctl disable "$unit.timer"; then
            err "未能停用定时器。"
            return 1
        fi
        if schedule_log_task_is_active "$id"; then warn "服务已启动，取消删除。"; return 1; fi
        for ext in timer service; do
            path="$unit_dir/$unit.$ext"
            [[ "$path" -ef "$stage/$unit.$ext" && ! -L "$path" ]] || return 1
            rm -- "$path" || return 1
        done
        timeout -k 5 60 systemctl daemon-reload || return 1
        done_ok=1
        log "已删除定时任务 $id。"
        if [[ "$mode" == remove ]]; then
            remove_task_logs "$id" || return 2
        else
            info "已保留该任务的执行日志。"
        fi
    fi
    return 0
)

# 仅转换屏幕上的任务说明。写入日志和 systemd 的原始值保持不变。
ui_profile() {
    local label
    label="$(schedule_profile_label "$1")"
    label="${label%%（*}"
    ui_field "清理类型" "${label/Docker 定时清理/Docker 清理}"
}

ui_schedule() {
    local plan="$1"
    # 将本工具生成的日历表达式显示为中文，原始时间仍按系统时区执行。
    plan="${plan/Mon \*-\*-\* /每周一 }"
    plan="${plan/Tue \*-\*-\* /每周二 }"
    plan="${plan/Wed \*-\*-\* /每周三 }"
    plan="${plan/Thu \*-\*-\* /每周四 }"
    plan="${plan/Fri \*-\*-\* /每周五 }"
    plan="${plan/Sat \*-\*-\* /每周六 }"
    plan="${plan/Sun \*-\*-\* /每周日 }"
    plan="${plan/#\*-\*-\* /每天 }"
    case "$plan" in
        \*-\*-*) plan="${plan#\*-\*-}"; plan="每月 ${plan%% *} 日 ${plan#* }" ;;
        每隔*) plan="${plan/min / 分钟}"; plan="${plan/h / 小时}"; plan="${plan/d / 天}" ;;
    esac
    ui_field "执行计划" "$plan"
}

# SCHEDULE_PROFILE 是菜单间共享的选择结果，故意保持为全局状态。
schedule_choose_profile() {
    local choice
    ui_title "新建定时任务" "1/3  选择清理类型"
    ui_item 1 "安全清理" "下载缓存、过期残留和归档日志"
    ui_item 2 "深度清理" "含活动日志和登录记录；逐项扫描不按固定天数筛选"
    ui_item 3 "Docker 清理" "悬空镜像、闲置构建缓存和空闲网络"
    ui_item 4 "安全清理 + Docker 清理"
    ui_item 5 "深度清理 + Docker 清理"
    printf '\n'
    info "定时任务不卸载软件。容器、带标签的镜像和数据卷均保留。"
    info "构建缓存只清理当前构建器未使用的部分。"
    ui_rule
    ui_item 0 "返回定时清理管理"
    printf '\n'
    if ! read -r -p "  ${UI_PICK}请选择 [0-5]${UI_END} > " choice; then return 1; fi
    case "$choice" in
        0) MENU_BACK=1; return 1 ;;
        1) SCHEDULE_PROFILE="safe" ;;
        2) SCHEDULE_PROFILE="deep" ;;
        3) SCHEDULE_PROFILE="docker" ;;
        4) SCHEDULE_PROFILE="safe-docker" ;;
        5) SCHEDULE_PROFILE="deep-docker" ;;
        *) warn "请输入 0 至 5 之间的编号。"; return 1 ;;
    esac
}

schedule_create() {
    local kind value calendar="" persistent="true" id now target_epoch
    local schedule_mode="calendar" interval_seconds interval_number interval_unit
    if ! has_systemd || ! command -v systemd-analyze >/dev/null || ! command -v timeout >/dev/null; then
        err "创建任务需要运行中的 systemd、systemd-analyze 和 timeout。"
        return 1
    fi
    if ! command -v flock >/dev/null 2>&1; then
        err "未检测到 flock（util-linux），无法防止多个定时任务同时执行。"
        return 1
    fi
    schedule_choose_profile || return 0
    ui_title "新建定时任务" "2/3  设置执行时间"
    ui_item 1 "仅一次" "指定未来的日期和时间"
    ui_item 2 "每天" "指定每天的执行时间"
    ui_item 3 "每周" "指定星期和时间"
    ui_item 4 "每月" "指定每月几号和时间"
    ui_item 5 "固定间隔" "按分钟、小时或天重复执行"
    ui_rule
    ui_item 0 "返回定时清理管理"
    printf '\n'
    if ! read -r -p "  ${UI_PICK}请选择 [0-5]${UI_END} > " kind; then return 0; fi
    [[ "$kind" == "0" ]] && { MENU_BACK=1; return 0; }

    case "$kind" in
        1)
            info "请使用 24 小时制，输入未来的日期和时间。输入 0 返回。"
            if ! read -r -p "  ${UI_PICK}执行时间 [YYYY-MM-DD HH:MM]${UI_END} > " value; then return 0; fi
            [[ "$value" == "0" ]] && { MENU_BACK=1; return 0; }
            if [[ ! "$value" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]][0-9]{2}:[0-9]{2}$ ]]; then
                warn "请按 YYYY-MM-DD HH:MM 格式输入。"
                return 0
            fi
            # 与 systemd 的 OnCalendar 一致，按系统时区校验，不继承终端的 TZ。
            if ! target_epoch="$(env -u TZ date -d "$value" +%s 2>/dev/null)"; then
                warn "无法识别该日期，请检查年月日时分。"
                return 0
            fi
            if [[ "$(env -u TZ date -d "@$target_epoch" '+%Y-%m-%d %H:%M' 2>/dev/null)" != "$value" ]]; then
                warn "日期或时间无效，请检查年月日时分。"
                return 0
            fi
            now="$(date +%s)"
            if (( target_epoch <= now )); then
                warn "指定时间必须晚于当前系统时间。"
                return 0
            fi
            calendar="${value}:00"
            ;;
        2)
            info "使用 24 小时制，例如 04:30。输入 0 返回。"
            if ! read -r -p "  ${UI_PICK}每天执行时间 [HH:MM]${UI_END} > " value; then return 0; fi
            [[ "$value" == "0" ]] && { MENU_BACK=1; return 0; }
            [[ "$value" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { warn "时间格式应为 00:00 至 23:59（24 小时制）。"; return 0; }
            calendar="*-*-* ${value}:00"
            ;;
        3)
            local weekday
            ui_note "1 周一   2 周二   3 周三   4 周四"
            ui_note "5 周五   6 周六   7 周日   0 返回"
            if ! read -r -p "  ${UI_PICK}选择星期 [1-7]${UI_END} > " weekday; then return 0; fi
            [[ "$weekday" == "0" ]] && { MENU_BACK=1; return 0; }
            case "$weekday" in
                1) weekday="Mon" ;; 2) weekday="Tue" ;; 3) weekday="Wed" ;;
                4) weekday="Thu" ;; 5) weekday="Fri" ;; 6) weekday="Sat" ;;
                7) weekday="Sun" ;; *) warn "星期选项无效。"; return 0 ;;
            esac
            info "使用 24 小时制，例如 04:30。输入 0 返回。"
            if ! read -r -p "  ${UI_PICK}每周执行时间 [HH:MM]${UI_END} > " value; then return 0; fi
            [[ "$value" == "0" ]] && { MENU_BACK=1; return 0; }
            [[ "$value" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { warn "时间格式应为 00:00 至 23:59（24 小时制）。"; return 0; }
            calendar="${weekday} *-*-* ${value}:00"
            ;;
        4)
            local day
            if ! read -r -p "  ${UI_PICK}日期 [1-31，0 返回]${UI_END} > " day; then return 0; fi
            [[ "$day" == "0" ]] && { MENU_BACK=1; return 0; }
            [[ "$day" =~ ^([1-9]|[12][0-9]|3[01])$ ]] || { warn "日期应为 1-31。"; return 0; }
            info "使用 24 小时制，例如 04:30。输入 0 返回。"
            if ! read -r -p "  ${UI_PICK}每月执行时间 [HH:MM]${UI_END} > " value; then return 0; fi
            [[ "$value" == "0" ]] && { MENU_BACK=1; return 0; }
            [[ "$value" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { warn "时间格式应为 00:00 至 23:59（24 小时制）。"; return 0; }
            calendar="*-*-${day} ${value}:00"
            if (( day > 28 )); then
                warn "遇到没有 ${day} 日的月份，任务会自动跳过。"
            fi
            ;;
        5)
            info "例如 30m 表示 30 分钟，6h 表示 6 小时，1d 表示 1 天。"
            info "最短 5 分钟，建议至少 1 小时。输入 0 返回。"
            if ! read -r -p "  ${UI_PICK}执行间隔${UI_END} > " value; then return 0; fi
            [[ "$value" == "0" ]] && { MENU_BACK=1; return 0; }
            if [[ ! "$value" =~ ^([1-9][0-9]{0,5})(m|h|d)$ ]]; then
                warn "间隔格式不正确，请使用整数加 m、h 或 d，例如 30m、6h、1d。"
                return 0
            fi
            interval_number="${BASH_REMATCH[1]}"
            interval_unit="${BASH_REMATCH[2]}"
            case "$interval_unit" in
                m)
                    interval_seconds=$((interval_number * 60))
                    value="${interval_number}min"
                    ;;
                h)
                    interval_seconds=$((interval_number * 3600))
                    value="${interval_number}h"
                    ;;
                d)
                    interval_seconds=$((interval_number * 86400))
                    value="${interval_number}d"
                    ;;
            esac
            if (( interval_seconds < 300 )); then
                warn "执行间隔不能少于 5 分钟。"
                return 0
            fi
            schedule_mode="interval"
            persistent="false"
            ;;
        *) warn "请输入 0 至 5 之间的编号。"; return 0 ;;
    esac

    id="$(date +%Y%m%d%H%M%S)"
    while schedule_unit_exists "$id" || [[ -e "$SCHEDULE_LOG_DIR/$id.log" || -e "$SCHEDULE_LOG_DIR/$id.detail.log" ]]; do
        (( ${#id} < 46 )) || { err "任务编号冲突过多。"; return 1; }
        id="${id}x"
    done
    ui_title "新建定时任务" "3/3  核对计划"
    if [[ "$schedule_mode" == "interval" ]]; then
        ui_schedule "每隔 ${value} 执行一次"
        ui_field "首次执行" "创建后经过一个完整间隔"
    else
        ui_schedule "$calendar"
    fi
    ui_profile "$SCHEDULE_PROFILE"
    local zone
    zone="$(timeout -k 2 10 timedatectl show -p Timezone 2>/dev/null | sed -n 's/^Timezone=//p')" || zone=""
    ui_field "系统时区" "${zone:-$(env -u TZ date +%Z)}"
    if [[ "$SCHEDULE_PROFILE" == deep || "$SCHEDULE_PROFILE" == deep-docker ]]; then
        warn "每次执行都会清空指定活动日志和登录记录。"
        warn "逐项扫描的轮转日志、归档、临时文件和崩溃报告不按固定天数筛选；系统临时文件仍按本机规则处理。"
        info "定时任务不卸载软件。请先备份需要保留的数据。"
        if [[ "$PKG_MANAGER" == apt ]]; then
            warn "清理软件索引后，安装或升级前需运行 apt-get update。"
        else
            warn "定时深度清理将删除 ${PKG_MANAGER^^} 仓库元数据，请先确认软件源可用。"
        fi
    fi
    if [[ "$SCHEDULE_PROFILE" == docker || "$SCHEDULE_PROFILE" == *-docker ]]; then
        info "Docker 将清理悬空镜像、当前构建器的未使用缓存和空闲网络。" >&2
        ui_note "保留容器、带标签的镜像和数据卷。"
        local missing
        missing="$(docker_missing_commands)"
        if [[ -n "$missing" ]]; then
            warn "当前未找到 $missing 命令，暂时无法执行 Docker 清理。"
        fi
    fi
    if [[ "$schedule_mode" == "interval" ]]; then
        info "重启后重新计时，停机期间错过的任务不会补跑。" >&2
    fi
    echo
    if confirm "创建并启用此任务？"; then
        if [[ "$schedule_mode" == interval ]]; then calendar="$value"; fi
        manage_unit create "$id" "$schedule_mode" "$calendar" "$SCHEDULE_PROFILE" "$persistent" ||
            { err "创建定时任务失败，请检查上方错误。"; return 1; }
    else
        info "已取消创建定时任务。"
    fi
}

# 使用同一份 systemctl 输出，为每个任务匹配完整的单元名。
# 保留系统时区和 systemd 的相对时间，不再按列宽切割或重新换算时间。
ui_timer_times() {
    local unit="$1" next last
    if ! IFS='|' read -r next last < <(LC_ALL=C awk -v unit="$unit" '
        function relative(s, suffix) {
            gsub(/^[ ]+|[ ]+$/, "", s)
            if (s=="now") return "    现在"
            if (s !~ /[0-9]/) return ""
            suffix=(s ~ / ago$/ || (slot==2 && s !~ / left$/) ? "前" : "后")
            sub(/ (left|ago)$/, "", s)
            gsub(/ *years?/, " 年", s); gsub(/ *months?/, " 个月", s)
            gsub(/ *weeks?/, " 周", s); gsub(/ *days?/, " 天", s)
            gsub(/h/, " 小时", s); gsub(/min/, " 分钟", s)
            gsub(/ms/, " 毫秒", s); gsub(/s/, " 秒", s)
            return (s ~ /[a-zA-Z]/ ? "" : "    约 " s suffix)
        }
        {
            for (end=1; end<=NF && $end!=unit; end++) {}
            if (end>NF) next
            # 没有下次或上次时间时，systemd 按版本显示 - 或 n/a。
            for (i=1; i<end; i++) {
                if ($i !~ /^[0-9]+-[0-9]+-[0-9]+$/ || $(i+1) !~ /^[0-9]+:/) continue
                slot=(i<=2 ? 1 : 2)
                stamp=$i " " $(i+1)
                i+=2
                if ($i ~ /^([A-Z]+|[+-][0-9:]+)$/) {stamp=stamp " " $i; i++}
                rel=""
                while (i<end && $i !~ /^(Mon|Tue|Wed|Thu|Fri|Sat|Sun|-|n\/a)$/) {
                    rel=rel " " $i
                    i++
                }
                value[slot]=stamp relative(rel)
            }
            print value[1] "|" value[2]
            exit
        }' <<< "$2"); then
        ui_field "执行时间" "暂时无法读取" 33
        return 0
    fi
    if [[ -n "$next" ]]; then
        ui_field "下次执行" "$next" 36
    else
        ui_field "下次执行" "暂无安排"
    fi
    ui_field "上次执行" "${last:-暂无记录}"
}

# 两处使用相同的输入行，单独提示回车的实际作用。
ui_read_task_id() {
    printf '\n'
    ui_line "$UI_C_INFO" '[回车]' "  $2"
    read -r -p "  ${UI_PICK}请输入任务编号${UI_END} [0 返回] > " "$1"
}

schedule_list() {
    local file id service calendar profile interval_value found=0 nullglob_was_set=0 status status_label timers
    ui_clear
    ui_title "${1:-定时任务列表}"
    shopt -q nullglob && nullglob_was_set=1
    shopt -s nullglob
    for file in "$UNIT_DIR/$SCHEDULE_UNIT_PREFIX"-*.timer; do
        [[ -f "$file" && ! -L "$file" ]] || continue
        id="${file##*/}"
        id="${id#"$SCHEDULE_UNIT_PREFIX-"}"
        id="${id%.timer}"
        [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || continue
        service="$UNIT_DIR/${SCHEDULE_UNIT_PREFIX}-${id}.service"
        calendar="$(awk -F= '$1 == "OnCalendar" { sub(/^[^=]*=/, ""); print; exit }' "$file" 2>/dev/null || true)"
        if [[ -z "$calendar" ]]; then
            interval_value="$(awk -F= '$1 == "OnUnitActiveSec" { sub(/^[^=]*=/, ""); print; exit }' "$file" 2>/dev/null || true)"
            calendar="每隔 ${interval_value:-未知} 执行一次"
        fi
        profile=""
        if [[ -f "$service" && ! -L "$service" ]]; then
            profile="$(sed -nE 's/.*--scheduled[[:space:]]+(safe-docker|deep-docker|safe|deep|docker)([[:space:]]|$).*/\1/p' "$service" 2>/dev/null | head -n1 || true)"
        fi
        status="$(timeout -k 5 60 systemctl is-enabled "${SCHEDULE_UNIT_PREFIX}-${id}.timer" 2>/dev/null || true)"
        case "$status" in
            enabled|enabled-runtime) status_label="已启用" ;;
            disabled) status_label="已停用" ;;
            masked|masked-runtime) status_label="已屏蔽" ;;
            static) status_label="静态单元" ;;
            *) status_label="${status:-状态未知}" ;;
        esac
        if (( found == 0 )); then
            timers="$(LC_ALL=C SYSTEMD_COLORS=0 timeout -k 5 60 systemctl list-timers --all \
                --no-legend --no-pager --full "${SCHEDULE_UNIT_PREFIX}-*.timer" 2>/dev/null)" || timers=''
        else
            printf '\n'
        fi
        local color=33
        if [[ "$status_label" == 已启用 ]]; then color=32; fi
        ui_field "任务编号" "$id    $status_label" "$color"
        ui_schedule "${calendar:-未知}"
        if [[ -n "$profile" ]]; then
            ui_profile "$profile"
        else
            ui_field "清理类型" "未知，请检查服务文件"
        fi
        ui_timer_times "${SCHEDULE_UNIT_PREFIX}-${id}.timer" "$timers"
        found=1
    done
    if (( nullglob_was_set == 0 )); then
        shopt -u nullglob
    fi
    if (( found == 0 )); then
        info "尚未创建定时清理任务。"
        return 1
    fi
}

schedule_delete() {
    local id answer action rc=0 all_rc=0 count=0
    local -a task_ids=()
    if ! has_systemd; then warn "systemd 未运行，暂时无法删除任务。"; pause; return 0; fi
    schedule_list "删除定时任务" || { pause; return 0; }
    printf '\n'
    ui_line "$UI_C_INFO" "[ALL]" "  删除全部定时任务"
    ui_read_task_id id "取消删除" || return 0
    [[ -n "$id" && "$id" != 0 ]] || return 0

    if [[ "${id,,}" == all ]]; then
        local file task_id
        for file in "$UNIT_DIR/$SCHEDULE_UNIT_PREFIX"-*.timer; do
            [[ -f "$file" && ! -L "$file" ]] || continue
            task_id="${file##*/}"
            task_id="${task_id#"$SCHEDULE_UNIT_PREFIX-"}"
            task_id="${task_id%.timer}"
            [[ "$task_id" =~ ^[0-9]{14}x{0,32}$ ]] || continue
            task_ids+=("$task_id")
        done
        count=${#task_ids[@]}
        (( count > 0 )) || { info "没有可删除的定时任务。"; pause; return 0; }
        ui_rule
        warn "即将删除全部 ${count} 个定时任务。"
        if ! confirm "确认删除全部定时任务？"; then
            info "已取消删除。"
            pause
            return 0
        fi
    else
        [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || { warn "任务编号格式不正确。"; pause; return 0; }
        if ! schedule_unit_exists "$id"; then
            warn "没有找到该定时任务。"
            pause
            return 0
        fi
        task_ids+=("$id")
        count=1
    fi

    ui_rule
    if (( count > 1 )); then
        ui_field "删除范围" "全部 ${count} 个定时任务"
    else
        ui_field "选中任务" "${task_ids[0]}"
    fi
    ui_item 1 "仅删除任务" "保留摘要和详细日志"
    ui_item 2 "删除任务和日志" "删除后无法恢复"
    ui_item 0 "取消删除" "直接回车也可取消"
    while true; do
        if ! read -r -p "  ${UI_ASK}请选择 [0-2]${UI_END} > " answer; then return 0; fi
        case "$answer" in
            1) action=keep; break ;;
            2) action=remove; break ;;
            0|"") return 0 ;;
            *) warn "请选择 1 或 2，输入 0 取消。" ;;
        esac
    done

    for id in "${task_ids[@]}"; do
        printf '\n'
        info "正在删除定时任务 $id ..."
        rc=0
        manage_unit delete "$id" "$action" || rc=$?
        case "$rc" in
            0) ;;
            2)
                warn "任务 $id 已删除，但执行日志未能全部删除。"
                all_rc=2
                ;;
            *)
                err "任务 $id 删除失败，已继续处理其他任务。"
                all_rc=1
                ;;
        esac
    done
    if (( count > 1 )); then
        if (( all_rc == 0 )); then info "全部任务处理完成。"
        else warn "批量删除已结束，部分任务或日志处理失败，请检查上方结果。"; fi
    fi
    pause
    return "$all_rc"
}

# 摘要和详细日志共用任务选择逻辑：单任务直接查看，多任务先选择编号。
schedule_choose_log_task() {
    local kind="$1" file base id stamp display_time status timer_file service plan profile interval_value
    local -a ids=()
    local -A dates=() statuses=() plans=() profiles=()
    local choice
    [[ "$kind" == summary || "$kind" == detail ]] || return 1
    if [[ -e "$SCHEDULE_LOG_DIR" || -L "$SCHEDULE_LOG_DIR" ]]; then
        ensure_schedule_log_dir read || return 1
    fi

    # 先以当前存在的定时任务为准，确保选择界面能展示执行计划和清理类型。
    for timer_file in "$UNIT_DIR/$SCHEDULE_UNIT_PREFIX"-*.timer; do
        [[ -f "$timer_file" && ! -L "$timer_file" ]] || continue
        id="${timer_file##*/}"
        id="${id#"$SCHEDULE_UNIT_PREFIX-"}"
        id="${id%.timer}"
        [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || continue
        ids+=("$id")
        status="$(timeout -k 5 10 systemctl is-enabled "${SCHEDULE_UNIT_PREFIX}-${id}.timer" 2>/dev/null || true)"
        case "$status" in
            enabled|enabled-runtime) status="已启用" ;;
            disabled) status="已停用" ;;
            masked|masked-runtime) status="已屏蔽" ;;
            *) status="状态未知" ;;
        esac
        statuses["$id"]="$status"
        plan="$(awk -F= '$1 == "OnCalendar" {sub(/^[^=]*=/, ""); print; exit}' "$timer_file" 2>/dev/null || true)"
        if [[ -z "$plan" ]]; then
            interval_value="$(awk -F= '$1 == "OnUnitActiveSec" {sub(/^[^=]*=/, ""); print; exit}' "$timer_file" 2>/dev/null || true)"
            interval_value="$(sed -E 's/min/ 分钟/g; s/h/ 小时/g; s/d/ 天/g' <<< "$interval_value")"
            plan="每隔 ${interval_value:-未知} 执行一次"
        else
            plan="$(sed -E 's/^Mon \*-\*-\* /每周一 /; s/^Tue \*-\*-\* /每周二 /; s/^Wed \*-\*-\* /每周三 /; s/^Thu \*-\*-\* /每周四 /; s/^Fri \*-\*-\* /每周五 /; s/^Sat \*-\*-\* /每周六 /; s/^Sun \*-\*-\* /每周日 /; s/^\*-\*-\* /每天 /; s/^\*-\*-([0-9]+) /每月 \1 日 /' <<< "$plan")"
        fi
        plans["$id"]="$plan"
        service="$UNIT_DIR/$SCHEDULE_UNIT_PREFIX-$id.service"
        profile=""
        if [[ -f "$service" && ! -L "$service" ]]; then
            profile="$(sed -nE 's/.*--scheduled[[:space:]]+(safe-docker|deep-docker|safe|deep|docker)([[:space:]]|$).*/\1/p' "$service" 2>/dev/null | head -n1 || true)"
        fi
        if [[ -n "$profile" ]]; then
            profile="$(schedule_profile_label "$profile")"
            profile="${profile%%（*}"
            profile="${profile/Docker 定时清理/Docker 清理}"
        else profile="未知，请检查服务文件"; fi
        profiles["$id"]="$profile"

        if [[ "$kind" == summary ]]; then file="$SCHEDULE_LOG_DIR/$id.log"
        else file="$SCHEDULE_LOG_DIR/$id.detail.log"; fi
        if [[ -f "$file" ]] && validate_schedule_log_file "$file"; then
            stamp="$(stat -c %Y -- "$file" 2>/dev/null || echo 0)"
            [[ "$stamp" =~ ^[0-9]+$ ]] || stamp=0
            display_time="$(date -d "@$stamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 未知)"
        else display_time="暂无记录"; fi
        dates["$id"]="$display_time"
    done

    # 兼容保留日志的已删除任务及手动执行记录；无法恢复的计划和类型明确标注。
    if [[ -d "$SCHEDULE_LOG_DIR" ]]; then
        if [[ "$kind" == summary ]]; then
            for file in "$SCHEDULE_LOG_DIR"/*.log; do
                [[ -f "$file" && "$file" != *.detail.log ]] || continue
                base="${file##*/}"; id="${base%.log}"
                [[ "$id" =~ ^(manual|[0-9]{14}x{0,32})$ ]] || continue
                validate_schedule_log_file "$file" || continue
                grep -q '^定时清理执行记录$' "$file" 2>/dev/null || continue
                [[ -n "${statuses[$id]:-}" ]] && continue
                ids+=("$id"); statuses["$id"]="$([[ "$id" == manual ]] && echo 手动记录 || echo 任务已删除)"
                plans["$id"]="不可用（任务已删除或手动执行）"; profiles["$id"]="日志中记录"
                stamp="$(stat -c %Y -- "$file" 2>/dev/null || echo 0)"
                dates["$id"]="$(date -d "@$stamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 未知)"
            done
        else
            for file in "$SCHEDULE_LOG_DIR"/*.detail.log; do
                [[ -f "$file" ]] || continue
                base="${file##*/}"; id="${base%.detail.log}"
                [[ "$id" =~ ^(manual|[0-9]{14}x{0,32})$ ]] || continue
                validate_schedule_log_file "$file" || continue
                [[ -n "${statuses[$id]:-}" ]] && continue
                ids+=("$id"); statuses["$id"]="$([[ "$id" == manual ]] && echo 手动记录 || echo 任务已删除)"
                plans["$id"]="不可用（任务已删除或手动执行）"; profiles["$id"]="日志中记录"
                stamp="$(stat -c %Y -- "$file" 2>/dev/null || echo 0)"
                dates["$id"]="$(date -d "@$stamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 未知)"
            done
        fi
    fi

    if (( ${#ids[@]} == 0 )); then REPLY=""; return 1; fi
    if (( ${#ids[@]} == 1 )); then REPLY="${ids[0]}"; return 0; fi

    ui_clear
    if [[ "$kind" == summary ]]; then ui_title "选择执行摘要任务"
    else ui_title "选择详细日志任务"; fi
    for id in "${ids[@]}"; do
        printf '\n'
        ui_field "任务编号" "$id    ${statuses[$id]}"
        ui_field "执行计划" "${plans[$id]}"
        ui_field "清理类型" "${profiles[$id]}"
        ui_field "日志更新时间" "${dates[$id]}"
    done
    ui_read_task_id choice "取消查看" || return 1
    [[ -n "$choice" && "$choice" != 0 ]] || return 1
    for id in "${ids[@]}"; do
        if [[ "$choice" == "$id" ]]; then REPLY="$id"; return 0; fi
    done
    warn "没有找到该任务的日志编号。"
    return 1
}

schedule_view_logs() {
    local id logfile
    if ! schedule_choose_log_task summary; then
        info "暂无可选择的执行摘要记录，或已取消查看。"
        return 0
    fi
    id="$REPLY"
    ui_title "定时任务执行摘要" "所选任务的执行历史"
    logfile="${SCHEDULE_LOG_DIR}/${id}.log"
    validate_schedule_log_file "$logfile" || return 1
    [[ -f "$logfile" ]] || { info "暂无该任务的执行摘要记录。"; return 0; }

    ui_field "任务编号" "$id"
    ui_field "执行历史" "全部已保存的记录，按时间从新到旧排列"
    printf '\n'

    # 按记录解析不同版本的摘要，不回写历史文件，也不套用最新详情。
    local green='' yellow='' red='' reset=''
    if ui_color_enabled; then
        green=$'\033['"${UI_C_SUCCESS}"$'m'
        yellow=$'\033['"${UI_C_WARNING}"$'m'
        red=$'\033['"${UI_C_ERROR}"$'m'
        reset=$'\033[0m'
    fi
    LC_ALL=C awk -v width="$UI_WIDTH" -v green="$green" -v yellow="$yellow" -v red="$red" -v reset="$reset" '
        # 这里的时间是 ASCII，清理类型及状态由中文和 ASCII 组成。
        function pad(s, width,    copy, extra) {
            copy=s
            extra=int(gsub(/[^ -~]/, "", copy)/3)
            return sprintf("%-*s", width+extra, s)
        }
        function row(t, type, status, space, note,    color, detail, failed) {
            failed=(status ~ /失败|异常|中断|未正常完成|未完成/)
            if (status=="已完成" || status=="成功") color=green
            else if (status=="部分完成") color=yellow
            else if (failed) color=red
            if (status ~ /（.*）$/ || length(status)>12) {
                detail=status
                status=failed ? "未完成" : "见下行"
            }
            if (width<56) {
                printf "  %s\n  %s\n  %s%s%s  %s\n",t,type,color,status,(color!="" ? reset : ""),space
            } else {
                printf "  %s  %s%s%s  %s\n    %s\n",pad(t,24),color,pad(status,8),(color!="" ? reset : ""),space,type
            }
            if (detail!="") printf "    %s\n", detail
            if (note!="") printf "    %s\n", note
            print ""
        }
        function emit(    type) {
            if (!seen) return
            type=clean_type
            sub(/（.*$|\(.+$/, "", type)
            sub(/Docker 定时清理$/, "Docker 清理", type)
            count++
            times[count]=time ? time : "未知"
            types[count]=type ? type : "未知"
            states[count]=state ? state : "未知"
            releases[count]=space ? space : "未知"
            notes[count]=note
        }
        {gsub(/[[:cntrl:]]/, "")}
        /^定时清理执行记录$/ {
            emit()
            seen=1; time=""; clean_type=""; state=""; space=""; note=""
            next
        }
        seen && /^执行时间：/ { sub(/^执行时间：/, ""); time=$0; next }
        seen && /^清理类型：/ { sub(/^清理类型：/, ""); clean_type=$0; next }
        seen && /^执行状态：/ { sub(/^执行状态：/, ""); state=$0; next }
        seen && /^执行说明：/ { sub(/^执行说明：/, ""); note=$0; next }
        seen && /^(根分区净释放空间|实际净释放空间)：/ {
            sub(/^(根分区净释放空间|实际净释放空间)：[[:space:]]*/, "")
            if ($0 ~ /^0 *B/) space="无变化"
            else if ($0 ~ /^[0-9]/) space="释放 " $0
            else space=$0
            next
        }
        seen && /^磁盘占用增加：/ { sub(/^磁盘占用增加：/, ""); space="增加 " $0; next }
        seen && /^根分区净变化：/ { sub(/^根分区净变化：/, ""); space=$0; next }
        END {
            emit()
            if (count == 0) print "  暂无可显示的执行记录。"
            else {
                for (i=count; i>=1; i--)
                    row(times[i], types[i], states[i], releases[i], notes[i])
                printf "  共保留 %d 条执行记录。\n", count
            }
        }
    ' "$logfile"
}

schedule_view_detail_logs() {
    local choice file
    if ! schedule_choose_log_task detail; then
        info "暂无可选择的详细日志，或已取消查看。"
        pause
        return 0
    fi
    choice="$REPLY"
    file="${SCHEDULE_LOG_DIR}/${choice}.detail.log"
    validate_schedule_log_file "$file" || { pause; return 1; }
    if [[ ! -f "$file" ]]; then
        warn "没有找到该任务的详细日志。"
        pause
        return 0
    fi
    ui_title "执行详情" "任务 $choice"
    LC_ALL=C sed 's/[\x00-\x08\x0b-\x1f\x7f]//g' -- "$file"
    pause
}

schedule_log_task_is_active() {
    local task_id="$1" state
    [[ "$task_id" != manual ]] || return 1
    # Type=oneshot 执行过程中通常显示 activating。状态不明时保留日志。
    state="$(unit_active_state "$SCHEDULE_UNIT_PREFIX-$task_id.service" 2>/dev/null)" ||
        return 0
    case "$state" in inactive|failed) return 1 ;; *) return 0 ;; esac
}

schedule_log_cleanup_locked() {
    local mode="$1" file base task_id limit age now stamp size count=0 bytes=0 failed=0
    ensure_schedule_log_dir || return 1
    now="$(date +%s)" || return 1
    case "$mode" in summary) limit=90 ;; detail) limit=30 ;; all) limit=0 ;; *) return 1 ;; esac
    for file in "$SCHEDULE_LOG_DIR"/*.log; do
        [[ -f "$file" ]] || continue
        base="${file##*/}"
        [[ "$base" =~ ^(manual|[0-9]{14}x{0,32})\.(detail\.)?log$ ]] || continue
        task_id="${BASH_REMATCH[1]}"
        [[ "$mode" == summary && "$base" == *.detail.log ]] && continue
        [[ "$mode" == detail && "$base" != *.detail.log ]] && continue
        validate_schedule_log_file "$file" || { failed=1; continue; }
        stamp="$(stat -c '%Y %s %d %i %y %z' -- "$file")" || { failed=1; continue; }
        read -r age size _ <<< "$stamp"
        if (( limit && now-age <= limit*86400 )); then continue; fi
        if schedule_log_task_is_active "$task_id"; then info "任务运行中或状态未知，保留 $base"; continue; fi
        if [[ "$(stat -c '%Y %s %d %i %y %z' -- "$file")" == "$stamp" ]] && rm -- "$file"; then
            count=$((count+1))
            bytes=$((bytes+size))
        else
            warn "无法删除日志 $base。"
            failed=1
        fi
    done
    info "已删除 $count 个日志文件，共 $(format_size "$bytes")。"
    return "$failed"
}

schedule_log_cleanup() {
    run_with_cleanup_lock schedule_log_cleanup_locked "$1" || { warn "历史日志未完全清理。"; return 1; }
}

schedule_log_cleanup_menu() {
    local choice
    while true; do
        ui_title "清理历史日志" "仅处理本工具的日志文件"
        ui_item 1 "清理摘要日志" "删除超过 90 天未更新的文件"
        ui_item 2 "清理详细日志" "删除超过 30 天未更新的文件"
        ui_item 3 "清理全部日志" "删除摘要和详细日志，不限天数"
        printf '\n'
        info "按最后修改时间整份删除文件，保留运行中的定时任务日志。"
        ui_rule
        ui_item 0 "返回定时清理管理"
        printf '\n'
        if ! read -r -p "  ${UI_PICK}请选择 [0-3]${UI_END} > " choice; then return; fi
        case "$choice" in
            1)
                if confirm "删除超过 90 天未更新的摘要日志文件？"; then schedule_log_cleanup summary; fi
                pause
                ;;
            2)
                if confirm "删除超过 30 天未更新的详细日志文件？"; then schedule_log_cleanup detail; fi
                pause
                ;;
            3)
                ui_line "$UI_C_WARNING" "[注意]" "  删除后无法恢复，最近的执行记录也会清除。"
                printf '          %s\n' "运行中或状态未知的定时任务仍保留日志。"
                if confirm "删除本工具的全部历史日志？"; then schedule_log_cleanup all; fi
                pause
                ;;
            0) return ;;
            *) warn "请输入 0 至 3 之间的编号。"; sleep 1 ;;
        esac
    done
}

schedule_menu() {
    local choice
    while true; do
        ui_clear
        ui_title "定时清理管理"
        if ! has_systemd; then warn "systemd 未运行，暂时无法新建或删除任务。"; fi
        ui_section "任务管理"
        ui_item 1 "新建任务" "设置清理类型和执行时间"
        ui_item 2 "查看任务" "查看清理计划、状态和执行时间"
        ui_item 3 "删除任务" "选择是否保留执行日志"
        printf '\n'
        ui_section "执行记录"
        ui_item 4 "查看执行摘要" "最近任务的执行结果和空间变化"
        ui_item 5 "查看详细日志" "按任务编号查看最近一次执行详情"
        ui_item 6 "清理历史日志" "按最后修改时间清理，或全部清除"
        ui_rule
        ui_item 0 "返回主菜单"
        printf '\n'
        if ! read -r -p "  ${UI_PICK}请选择 [0-6]${UI_END} > " choice; then return; fi
        case "$choice" in
            1) schedule_create; pause ;;
            2) schedule_list || true; pause ;;
            3) schedule_delete ;;
            4) schedule_view_logs; pause ;;
            5) schedule_view_detail_logs ;;
            6) schedule_log_cleanup_menu ;;
            0) return ;;
            *) warn "请输入 0 至 6 之间的编号。"; sleep 1 ;;
        esac
    done
}

# ==================================================
# 主菜单
# ==================================================

main_menu() {
    local choice
    while true; do
        ui_clear

        ui_title "$SCRIPT_NAME" "v${SCRIPT_VERSION}"
        ui_field "系统版本" "$OS_NAME"
        ui_field "系统架构" "$ARCH"
        ui_field "内核版本" "$(uname -r)"
        disk_usage || warn "无法读取磁盘用量。"

        printf '\n'
        ui_section "清理空间"
        ui_item 1 "安全清理" "下载缓存、过期残留和归档日志"
        ui_item 2 "深度清理" "先预览，含活动日志和登录记录"
        ui_item 3 "Docker 清理" "悬空镜像、闲置构建缓存和空闲网络"
        printf '\n'
        ui_section "查看与管理"
        ui_item 4 "系统概览" "查看磁盘和内存，按 D 展开明细"
        ui_item 5 "定时清理" "管理任务、查看执行记录"
        ui_rule
        ui_item 0 "退出"
        printf '\n'

        if ! read -r -p "  ${UI_PICK}请选择 [0-5]${UI_END} > " choice; then
            echo
            info "输入已结束，已退出。"
            exit 0
        fi

        case "$choice" in
            1)
                system_cleanup safe || true
                pause
                ;;
            2)
                system_cleanup deep || true
                pause
                ;;
            3)
                if check_docker; then docker_comprehensive_cleanup || true; fi
                pause
                ;;
            4)
                show_system_info || true
                ;;
            5)
                schedule_menu || true
                ;;
            0)
                info "已退出。"
                exit 0
                ;;
            *)
                warn "请输入 0 至 5 之间的编号。"
                sleep 1
                ;;
        esac
    done
}

# ==================================================
# 定时任务摘要日志
# ==================================================

get_disk_used_percent() {
    df -P / | awk 'NR==2 {print $5}'
}

SYSCLEAN_SCHEDULED_SUMMARY_WRITTEN=0
SYSCLEAN_DETAIL_DRAFT=""

scheduled_preflight_exit_summary() {
    local rc="${1:-1}" task_id="${SYSCLEAN_TASK_ID:-manual}" profile="${SYSCLEAN_SCHEDULED_PROFILE:-unknown}"
    local started="${SYSCLEAN_SCHEDULED_STARTED:-}" now logfile label reason detail_log
    [[ -z "$SYSCLEAN_DETAIL_DRAFT" ]] || rm -f -- "$SYSCLEAN_DETAIL_DRAFT" || :
    (( SYSCLEAN_SCHEDULED_SUMMARY_WRITTEN == 0 )) || return 0
    # 早期失败时若日志目录不可用，保持静默退出，避免退出处理再次制造错误或递归失败。
    ensure_schedule_log_dir >/dev/null 2>&1 || return 0
    logfile="${SCHEDULE_LOG_DIR}/${task_id}.log"
    validate_schedule_log_file "$logfile" || return 0
    now="$(date '+%Y-%m-%d %H:%M:%S %Z')"
    [[ -n "$started" ]] || started="$now"
    label="$(schedule_profile_label "$profile" 2>/dev/null || echo "$profile")"
    reason="${SYSCLEAN_SCHEDULED_FAILURE_REASON:-定时任务未正常完成}"
    detail_log="${SCHEDULE_LOG_DIR}/${task_id}.detail.log"
    {
        echo "=================================================="
        echo "定时清理执行记录"
        echo "任务编号：$task_id"
        echo "执行时间：$started"
        echo "完成时间：$now"
        echo "清理类型：$label"
        echo "脚本版本：$SCRIPT_VERSION"
        echo "执行状态：${reason}（退出码 $rc）"
        echo "根分区净释放空间：无法统计"
        if [[ -s "$detail_log" ]]; then
            echo "此前保存的详细日志（可能为上次记录）：$detail_log"
        else
            echo "详细日志：无详细执行内容（日志为空或尚未生成）"
        fi
        echo
    } >> "$logfile" || return 1
    SYSCLEAN_SCHEDULED_SUMMARY_WRITTEN=1
}

run_scheduled_profile() {
    local profile="${1:-}" task_id="${SYSCLEAN_TASK_ID:-manual}"
    local summary_log detail_log started finished before after delta status=0
    local before_pct after_pct profile_label
    local result="已完成" note="" completed=0 DOCKER_CHECK_REASON=""

    SYSCLEAN_SCHEDULED_FAILURE_REASON="运行期间异常中断"
    ensure_schedule_log_dir || return 1
    summary_log="${SCHEDULE_LOG_DIR}/${task_id}.log"
    detail_log="${SCHEDULE_LOG_DIR}/${task_id}.detail.log"
    validate_schedule_log_file "$summary_log" || return 1
    validate_schedule_log_file "$detail_log" || return 1
    started="$(date '+%Y-%m-%d %H:%M:%S %Z')"
    before="$(get_disk_used)" || before=""
    before_pct="$(get_disk_used_percent)" || before_pct=""
    profile_label="$(schedule_profile_label "$profile")"

    # 先在同目录写入新日志。中断时保留原详情，正常返回后再发布本次详情。
    SYSCLEAN_DETAIL_DRAFT="$(mktemp "$SCHEDULE_LOG_DIR/.detail.XXXXXXXX")" || return 1
    {
        echo "执行时间：$started"
        echo "任务编号：$task_id"
        echo "清理类型：$profile_label"
        echo "脚本版本：$SCRIPT_VERSION"
        echo "=================================================="
        # 组合任务各步骤独立执行。记录成功的步骤，保留最后一个非零退出码。
        case "$profile" in
            safe|deep|safe-docker|deep-docker)
                if system_cleanup "${profile%-docker}" 1; then
                    completed=1
                    note="系统清理已完成"
                else
                    status=$?
                    note="系统清理未完成"
                fi
                if (( SYSCLEAN_SCAN_LIMITATION )); then
                    if [[ "$profile" == safe* ]]; then
                        if (( status == 0 )); then
                            result="部分完成"
                            note="系统清理部分完成"
                        fi
                        note+="，缺少 Python 3.6+，已跳过安装残留和崩溃报告扫描"
                    else
                        note="系统清理未完成：逐项扫描不可用，轮转日志、临时文件和崩溃报告已保留"
                    fi
                fi
                ;;
            docker) ;;
            *) status=2; note="无效的清理类型"; err "$note：$profile" ;;
        esac
        case "$profile" in
            docker|safe-docker|deep-docker)
                if docker_scheduled_cleanup; then
                    completed=1
                    note="${note:+$note，}Docker 清理已完成"
                else
                    status=$?
                    if [[ -n "$DOCKER_CHECK_REASON" ]]; then
                        note="${note:+$note，}Docker 清理未执行（$DOCKER_CHECK_REASON）"
                    else
                        note="${note:+$note，}Docker 清理或统计未完成"
                    fi
                fi
                ;;
        esac
        printf '\n'
        if (( status != 0 )); then
            if (( completed )); then result="部分完成"; else result="未完成"; fi
        fi
        if [[ "$result" != 已完成 ]]; then
            printf '执行结果：%s\n执行说明：%s\n' "$result" "$note"
        fi
        printf '任务退出码 %s\n' "$status"
    } >"$SYSCLEAN_DETAIL_DRAFT" 2>&1 || { err "无法写入执行详情。"; return 1; }
    if ! validate_schedule_log_file "$detail_log" ||
       ! mv -fT -- "$SYSCLEAN_DETAIL_DRAFT" "$detail_log"; then
        err "无法保存执行详情。"
        return 1
    fi
    SYSCLEAN_DETAIL_DRAFT=""

    finished="$(date '+%Y-%m-%d %H:%M:%S %Z')"
    after="$(get_disk_used)" || after=""
    after_pct="$(get_disk_used_percent)" || after_pct=""
    if [[ "$before" =~ ^[0-9]+$ && "$after" =~ ^[0-9]+$ ]]; then
        delta=$((before-after))
    else
        delta=""
    fi

    {
        echo "=================================================="
        echo "定时清理执行记录"
        echo "任务编号：$task_id"
        echo "执行时间：$started"
        echo "完成时间：$finished"
        echo "脚本版本：$SCRIPT_VERSION"
        echo "清理类型：$profile_label"
        echo "执行状态：$result"
        if (( status != 0 )); then
            echo "执行说明：$note  退出码 $status"
        elif [[ "$result" != 已完成 ]]; then
            echo "执行说明：$note"
        fi
        echo "根分区使用率：${before_pct:-未知} -> ${after_pct:-未知}"
        if [[ -z "$delta" ]]; then
            echo "根分区净变化：无法统计"
        elif (( delta > 0 )); then
            echo "根分区净释放空间：$(format_size "$delta")"
        elif (( delta < 0 )); then
            echo "磁盘占用增加：$(format_size "$((-delta))")"
        else
            echo "根分区净释放空间：0 B（或变化小于统计精度）"
        fi
        echo "详细日志：$detail_log"
        echo
    } >>"$summary_log" || { err "无法保存执行摘要。"; return 1; }
    SYSCLEAN_SCHEDULED_SUMMARY_WRITTEN=1
    SYSCLEAN_SCHEDULED_FAILURE_REASON=""

    return "$status"
}

# ==================================================
# 主程序
# ==================================================

usage() {
    local field_width=16
    ui_title "$SCRIPT_NAME" "v$SCRIPT_VERSION"
    ui_note "用法  bash ${0##*/} [选项]"
    printf '\n'
    ui_section "查看信息" "无需 root 权限"
    ui_field "--check" "检查发行版、架构和本机命令"
    ui_field "-h, --help" "查看帮助"
    ui_field "-V, --version" "查看版本"
    printf '\n'
    ui_section "系统清理" "需要 root 权限"
    ui_field "无参数" "打开主菜单，可管理 Docker 和定时任务"
    ui_field "--preview" "预览深度清理范围，结束后丢弃临时清单"
    ui_field "--safe" "确认后按系统规则清理，保留软件索引"
    ui_field "--deep" "先预览再确认，卸载依赖或插件需另行确认"
    ui_field "--scheduled" "按任务类型直接执行，无需确认，保留软件"
    ui_note "任务类型  safe、deep、docker、safe-docker、deep-docker"
    ui_rule
    ui_note "支持 Debian、Ubuntu、CentOS Linux 和 CentOS Stream，不限制版本号。"
    ui_note "安全清理会清理超过 7 天的归档日志、安装残留和崩溃报告。"
    ui_note "深度清理不按固定天数筛选逐项扫描的文件；系统临时文件仍按本机规则处理。"
    warn "手动和定时深度清理都会清空指定活动日志与登录记录。请先备份。"
    ui_note "删除定时任务时，1 保留任务日志，2 同时删除任务日志，0 或回车取消。"
}

main() {
    ui_init
    case "${1:-}" in
        --version|-V|--help|-h|--check|--safe|--deep|--preview)
            if (( $# != 1 )); then err "此选项不接受额外参数。"; return 2; fi
            case "$1" in
                --version|-V) printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"; return 0 ;;
                --help|-h) usage; return 0 ;;
                --check) check_system || return 1; check_arch || return 1; environment_check; return $? ;;
            esac
            ;;
        --scheduled) ;;
        "") (( $# == 0 )) || { err "不能传入空参数。"; return 2; } ;;
        *) err "无法识别此选项，请使用 --help 查看用法。"; return 2 ;;
    esac

    if [[ "${1:-}" == "--scheduled" ]]; then
        # 先验证参数；非法 profile/参数数量不应创建 manual.log 或任务摘要。
        if (( $# != 2 )); then
            err "--scheduled 参数数量不正确。"
            exit 1
        fi
        case "$2" in
            safe|deep|docker|safe-docker|deep-docker) ;;
            *)
                err "定时任务类型无效，请使用 --help 查看可选类型。"
                exit 1
                ;;
        esac
        if [[ ! "${SYSCLEAN_TASK_ID:-manual}" =~ ^(manual|[0-9]{14}x{0,32})$ ]]; then
            err "定时任务编号格式无效，拒绝将日志写入非预期路径。"
            exit 1
        fi

        SYSCLEAN_SCHEDULED_PROFILE="$2"
        SYSCLEAN_SCHEDULED_STARTED="$(date '+%Y-%m-%d %H:%M:%S %Z')"
        check_root
        SYSCLEAN_SCHEDULED_FAILURE_REASON="获取清理锁失败，本次未执行"
        trap 'scheduled_preflight_exit_summary "$?"' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
        acquire_lock "$CLEANUP_LOCK_FILE" 30 || exit 1
        CLEANUP_LOCK_HELD=1
        SYSCLEAN_SCHEDULED_FAILURE_REASON="环境检查失败"
        check_system || return 1
        check_arch || return 1
        SYSCLEAN_SCHEDULED_FAILURE_REASON="运行期间异常中断"
        run_scheduled_profile "$2"
        return $?
    fi

    check_root
    check_system || return 1
    check_arch || return 1

    case "${1:-}" in
        --preview) system_cleanup deep 0 1 ;;
        --safe)
            system_cleanup safe
            ;;
        --deep)
            system_cleanup deep
            ;;
        "")
            main_menu
            ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
