#!/usr/bin/env bash
# shellcheck shell=bash
#
# Linux VPS 系统清理工具
# Version: 4.4
#
# Supported OS:
# Debian 11 / 12 / 13
# Ubuntu 20.04 / 22.04 / 24.04 / 26.04
# CentOS Linux 7 / 8
# CentOS Stream 8 / 9 / 10
#
# Supported architectures:
# amd64 / arm64 / armhf / ppc64el / s390x
# CentOS: x86_64 / aarch64 / armv7l / ppc64le / s390x
#
# Docker cleanup preserves containers, tagged images and volumes.
# Disk usage and Docker details are available under System information.
# Deep cleanup also clears selected active logs and login records.
# Installer and upgrade leftovers use the same temporary-file summary in both modes.
#

set -Eeuo pipefail

readonly SCRIPT_VERSION="4.4"
readonly SCRIPT_NAME="Linux VPS 系统清理工具"
export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin
export SYSTEMD_PAGER=cat
unset CDPATH BASH_ENV ENV PYTHONPATH PYTHONHOME APT_CONFIG GLOBIGNORE
umask 027
# 始终在受保护的位置持锁，防止 /run/lock 可写时出现路径替换。
CLEANUP_LOCK_HELD=0
SYSCLEAN_WORK=""

# 仅在当前输出为终端时着色，重定向和定时任务日志保持纯文本。
ui_color_enabled() {
    [[ -t 1 && "${TERM:-}" != dumb && -z "${NO_COLOR:-}" ]]
}

ui_line() {
    local start='' reset=''
    if [[ -n "$1" ]] && ui_color_enabled; then
        start=$'\033['"$1"'m'
        reset=$'\033[0m'
    fi
    printf '  %s%s%s%s%s\n' "${4-}" "$start" "$2" "$reset" "${3-}"
}

ui_rule()    { ui_line 2 '----------------------------------------------------------------'; }
ui_title()   { printf '\n'; ui_line '1;36' "$1" "${2:+  $2}"; ui_rule; }
ui_section() { ui_line 1 "$1" "${2:+    $2}"; }
info()       { ui_line 36 '[提示]' "  $*"; }
log()        { ui_line '1;32' '[成功]' "  $*"; }
warn()       { ui_line '1;33' '[注意]' "  $*" >&2; }
err()        { ui_line '1;31' '[错误]' "  $*" >&2; }
fail()       { ui_line '1;31' '[失败]' "  $*" >&2; }
cancelled()  { ui_line 36 '[取消]' "  $*" >&2; }

# 只对脚本内的固定标签补空格。UTF-8 汉字占 3 字节、2 列，ASCII 占 1 列。
# 按字节补齐列宽，结果写入调用方的局部变量 padded。
ui_pad() {
    local LC_ALL=C
    local wide="${1//[[:print:]]/}"
    printf -v padded '%-*s' "$(($2 + ${#wide} / 3))" "$1"
}

ui_field() {
    local padded
    ui_pad "$1" 12
    ui_line "${3-}" "$2" '' "$padded"
}

# 只翻译查询结果，不再次请求服务状态。
ui_status() {
    local text="${2:-未知}" color=''
    case "$text" in
        active)       text="运行中 (active)"; color=32 ;;
        inactive)     text="未运行 (inactive)"; color=33 ;;
        failed)       text="启动或运行失败 (failed)"; color='1;31' ;;
        activating)   text="启动中 (activating)" ;;
        deactivating) text="停止中 (deactivating)" ;;
        已启用)       color=32 ;;
        已停用|已屏蔽) color=33 ;;
    esac
    ui_field "$1" "$text" "$color"
}

ui_item() {
    local padded="$2"
    if [[ -n "${3-}" ]]; then ui_pad "$2" 16; fi
    ui_line '1;36' "[$1]" "  $padded${3-}"
}

# read -p 向标准错误输出。颜色只用于终端中的输入提示。
UI_PICK='' UI_ASK='' UI_END=''
if [[ -t 2 && "${TERM:-}" != dumb && -z "${NO_COLOR:-}" ]]; then
    UI_PICK=$'\033[1;36m'
    UI_ASK=$'\033[1;33m'
    UI_END=$'\033[0m'
fi

pause() {
    echo
    read -r -p "  ${UI_PICK}按回车返回${UI_END}  " _ || true
}

confirm() {
    local answer
    # EOF（非交互管道）时按"取消"处理，避免 set -e 直接终止脚本。
    if ! read -r -p "  ${UI_ASK}${1:-确认执行？} [y/N]${UI_END} > " answer; then
        warn "未收到输入，按取消处理。"
        return 1
    fi
    case "${answer,,}" in
        y|yes) return 0 ;;
        *) return 1 ;;
    esac
}

format_size() {
    if command -v numfmt >/dev/null 2>&1; then
        numfmt --to=iec --suffix=B "$1" 2>/dev/null || echo "${1}B"
    else
        echo "${1}B"
    fi
}

# 所有会删除系统/Docker 数据的操作共用一把锁。
# Docker 清理在预览、确认及执行期间持锁；日志清理也使用同一把锁。
readonly CLEANUP_LOCK_FILE="/run/sys-clean.lock"
readonly SCHEDULE_LOCK_FILE="/run/sys-clean-units.lock"

acquire_lock() {
    local file="$1" wait="$2" mode
    mode="$(stat -c %a /run)" || return 1
    [[ -O /run && "$mode" =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 0022) == 0 )) ||
        { err "/run 权限异常。"; return 1; }
    if [[ -f "$file" ]]; then
        [[ -O "$file" && "$(stat -c %h -- "$file")" == 1 ]] || { err "锁文件身份异常。"; return 1; }
    fi
    [[ -d /run && ! -L /run && ! -L "$file" && ( ! -e "$file" || -f "$file" ) ]] ||
        { err "锁路径异常：$file"; return 1; }
    command -v flock >/dev/null || { err "缺少 flock，无法安全加锁。"; return 1; }
    exec {LOCK_FD}>>"$file" || { err "打开锁失败：$file"; return 1; }
    flock -w "$wait" "$LOCK_FD" || { warn "其他任务正在运行或无法加锁，本次操作已跳过。"; return 1; }
}

clear_work() {
    if [[ -n "$SYSCLEAN_WORK" ]]; then
        rm -rf --one-file-system -- "$SYSCLEAN_WORK" || warn "临时清单未能清理。"
    fi
}

run_with_cleanup_lock() (
    # 定时任务已在打开日志之前持锁，组合模式不能再次申请同一把锁。
    if (( !CLEANUP_LOCK_HELD )); then
        acquire_lock "$CLEANUP_LOCK_FILE" 30 || exit 1
        CLEANUP_LOCK_HELD=1
    fi
    SYSCLEAN_WORK="$(mktemp -d /run/sys-clean.XXXXXXXX)" || exit 1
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

check_system() {
    if [[ ! -r /etc/os-release ]]; then
        err "无法读取系统信息。"
        exit 1
    fi

    unset ID VERSION_ID PRETTY_NAME
    # shellcheck disable=SC1091
    source /etc/os-release
    configure_system
}

configure_system() {
    PKG_MANAGER=apt
    RPM_CACHE_DIR=""
    case "${ID:-}" in
        debian)
            case "${VERSION_ID:-}" in
                11|12|13) ;;
                *)
                    err "不支持的 Debian 版本：${VERSION_ID:-unknown}"
                    exit 1
                    ;;
            esac
            ;;
        ubuntu)
            case "${VERSION_ID:-}" in
                20.04|22.04|24.04|26.04) ;;
                *)
                    err "不支持的 Ubuntu 版本：${VERSION_ID:-unknown}"
                    exit 1
                    ;;
            esac
            ;;
        centos|centos-stream)
            # Linux 与 Stream 通常都使用 ID=centos，按主版本选择本机包管理器。
            if [[ ! "${VERSION_ID:-}" =~ ^(7|8|9|10)([.][0-9]+)*$ ]]; then
                err "不支持的 CentOS 版本：${VERSION_ID:-unknown}"
                exit 1
            fi
            if [[ "${VERSION_ID%%.*}" == 7 ]]; then
                PKG_MANAGER=yum
                RPM_CACHE_DIR=/var/cache/yum
                if ! command -v yum >/dev/null 2>&1 && command -v dnf >/dev/null 2>&1; then
                    PKG_MANAGER=dnf
                    RPM_CACHE_DIR=/var/cache/dnf
                fi
            else
                # 8 及以上的 yum 通常是 DNF 的兼容入口，共用 DNF 缓存。
                PKG_MANAGER=dnf
                RPM_CACHE_DIR=/var/cache/dnf
                if ! command -v dnf >/dev/null 2>&1 && command -v yum >/dev/null 2>&1; then
                    PKG_MANAGER=yum
                fi
            fi
            ;;
        *)
            err "不支持的系统：${ID:-unknown}"
            exit 1
            ;;
    esac

    OS_NAME="${PRETTY_NAME:-$ID}"
}

check_arch() {
    local arch

    if [[ "$PKG_MANAGER" == apt ]]; then
        arch="$(dpkg --print-architecture 2>/dev/null || uname -m)"
    else
        arch="$(uname -m)"
    fi

    case "$arch" in
        amd64|arm64|armhf|ppc64el|s390x)
            ARCH="$arch"
            ;;
        x86_64)
            ARCH="amd64"
            ;;
        aarch64)
            ARCH="arm64"
            ;;
        armv7l)
            ARCH="armhf"
            ;;
        ppc64le)
            ARCH="ppc64el"
            ;;
        *)
            err "不支持的 CPU 架构：$arch"
            exit 1
            ;;
    esac
    if [[ "$PKG_MANAGER" != apt ]]; then ARCH="$arch"; fi
}

# 清理脚本仅管理本机 Docker。拒绝远端环境，后续调用固定同一本地 socket。
docker_cli() {
    local limit=35
    case " $* " in
        *" prune "*|*" rm "*|*" system df "*) limit=300 ;;
    esac
    timeout -k 5 "$limit" env -u DOCKER_CONTEXT -u DOCKER_TLS_VERIFY -u DOCKER_CERT_PATH \
        DOCKER_HOST=unix:///var/run/docker.sock docker "$@"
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
    local context listing missing
    DOCKER_CHECK_REASON=""
    missing="$(docker_missing_commands)"
    [[ -z "$missing" ]] || { docker_check_error "未找到 $missing 命令"; return 1; }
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
    if ! docker_cli buildx version >/dev/null 2>&1; then
        [[ -z "${BUILDX_BUILDER:-}" ]] || { err "无法核实指定的 Builder。"; return 1; }
        return 0
    fi
    if ! result="$(docker_cli buildx inspect --format '{{.Name}} {{range .Nodes}}{{.Endpoint}} {{end}}' 2>/dev/null)"; then
        # 部分旧版 Buildx 不支持 --format。只接受一个节点、一个本机端点。
        listing="$(LC_ALL=C docker_cli buildx inspect)" ||
            { err "无法核实当前 Builder，已保留缓存。"; return 1; }
        result="$(awk '
            $1=="Name:" && name=="" {if(NF!=2) bad=1; name=$2}
            $1=="Endpoint:" {count++; endpoint=$2; if(NF!=2) bad=1}
            END {if(name=="" || count!=1 || bad) exit 1; print name, endpoint}
        ' <<< "$listing")" || { err "无法确认单节点 Builder，已保留缓存。"; return 1; }
    fi
    [[ "$result" != *$'\n'* ]] || return 1
    read -r name endpoint <<< "$result" || return 1
    [[ "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || return 1
    case "$endpoint" in
        default|unix:///var/run/docker.sock|unix:///run/docker.sock) BUILDER_NAME="$name" ;;
        *) err "仅支持已确认的单节点本机 Builder，保留其他构建缓存。"; return 1 ;;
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
    [[ "$BUILDER_NAME" == "$previous" ]] || { warn "Builder 已变化，保留缓存。"; return 1; }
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
    state="$(image_state)" && [[ "$state" == "$REVIEWED_IMAGES" ]] ||
        { warn "容器或镜像状态变化，停止清理，请重新预览。"; return 1; }
}

# ==================================================
# 系统磁盘信息
# ==================================================

disk_usage() {
    df -P -h / | awk '
    NR==2 {
        printf "  根分区      已用 %s / %s    可用 %s    使用率 %s\n", $3, $2, $4, $5
    }'
}

get_disk_used() {
    df -P -B1 / | awk 'NR==2 {print $3}'
}

get_journal_size() {
    if command -v journalctl >/dev/null 2>&1; then
        timeout -k 2 30 journalctl --disk-usage 2>/dev/null || warn "无法读取日志用量。"
    else
        info "未找到 journalctl，无法读取日志占用。"
    fi
}

# 获取路径占用字节数；路径不存在或无法读取时返回 0。
get_path_size_bytes() {
    local path="$1" size
    [[ -e "$path" ]] || { echo 0; return 0; }
    if size="$(timeout -k 2 60 du -sx -B1 -- "$path" 2>/dev/null)"; then
        size="${size%%$'\t'*}"
        if [[ "$size" =~ ^[0-9]+$ ]]; then printf '%s\n' "$size"; return 0; fi
    fi
    warn "无法估算该路径的占用量：$path"
    printf '0\n'
}

# 直接读 /proc 的 NUL 分隔参数，避免为每个进程启动一次 tr。
application_manager_running() {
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
            label="临时文件及目录"
            if [[ "$days" == 0 ]]; then parts=(temp ari xb); else parts=(ari xb); fi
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
        local retention_label="超过 $days 天" padded
        [[ "$days" == 0 ]] && retention_label="不限天数"
        ui_pad "$label" 16
        printf '  %s%s  %s %4s 项  使用中 %3s 项  约 %s\n' \
            "$padded" "$retention_label" "$state" "$count" "$busy" "$(format_size "$size")" || {
            if [[ "$action" == preview ]]; then retained_categories+=" ${parts[*]}"; fi
            return 1
        }
    fi
    if [[ -n "$suffix" ]]; then printf '    %s\n' "$suffix"; fi
    return "$failed"
}

# 预览和清理使用同一分类器。所有路径来自固定根目录，以目录描述符逐级打开。
# 扫描与占用检查全部完成后才删除，拒绝跨挂载、跟随符号链接及删除刚被替换的文件。
scan_category() {
    "$SCAN_PYTHON" -I -S - "$1" "$2" "$3" "$4" "$PKG_MANAGER" <<'PYSCAN'
import os
import re
import stat
import sys
import time
from contextlib import contextmanager

category, days, action, label, manager = sys.argv[1:]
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
if category not in roots or days not in ("0", "1", "3", "7") or action not in ("preview", "apply"):
    sys.exit("清理范围参数错误")
now_ns = time.time_ns() if hasattr(time, "time_ns") else int(time.time()*10**9)
cutoff = now_ns - int(days)*86400*10**9
flags = os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC | os.O_NOFOLLOW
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
                if st is None or st.st_mtime_ns >= cutoff:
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
    if category == "crash" and not any(
        stat.S_ISREG(st.st_mode) and re.fullmatch(r"(?:vmcore|kdump|dmesg|dump|core)(?:[._-].*)?|.+\.crash", os.path.basename(p))
        for p, st in nodes):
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
                            or (category == "crash" and name.endswith((".crash", ".upload", ".uploaded")))):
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
        if not os.path.lexists(root):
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

for plan in plans:
    if any(p in busy for p, _ in plan):
        rejected += 1
        continue
    try:
        for p, st in plan:
            verify(p, st)
        if action == "apply":
            for p, st in plan:
                verify(p, st, True, len(plan)>1)
        size += sum(st.st_blocks*512 for p, st in plan if stat.S_ISREG(st.st_mode))
        removed += 1
    except OSError as exc:
        failed = True
        warn("复核或删除失败，已停止处理此项。部分子项可能已删除。", plan[-1][0])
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
    local operation="$1" simulation="$2" dir="$3" native
    native="$(dpkg --print-architecture)" || return 1
    [[ "$native" =~ ^[a-z0-9-]+$ ]] || return 1
    LC_ALL=C awk -v operation="$operation" -v native="$native" '
        $1 ~ /^(Inst|Conf|Remv|Purg)$/ {
            if (operation == "install" && $1 == "Conf") next
            split($2, parts, ":")
            if (parts[1] !~ /^[a-z0-9][a-z0-9+.-]*$/ || length(parts[3])) exit 1
            arch = (parts[2] ? parts[2] : native)
            if (arch !~ /^[a-z0-9-]+$/) exit 1
            if (operation == "install") {
                if ($1 != "Inst" || $3 !~ /^\(.+/) exit 1
                version = substr($3,2)
                sub(/\)$/, "", version)
            } else {
                if ($1 !~ /^(Remv|Purg)$/ || $3 !~ /^\[.+\]$/) exit 1
                # 再次拦截两种 Buildx 包名，包括带架构后缀的包。
                if (parts[1] ~ /^docker-buildx(-plugin)?$/) exit 1
                version = substr($3,2,length($3)-2)
            }
            if (version !~ /^[0-9A-Za-z.+:~-]+$/) exit 1
            print parts[1], arch, version
            seen++
        }
        END { if (!seen) exit 1 }
    ' <<< "$simulation" >"$dir/plan" || return 1
    cat >"$dir/guard.awk" <<'GUARD' || return 1
function reject() {
    print "APT action changed or cannot be verified. Aborting before dpkg." > "/dev/stderr"
    bad = 1
    exit 1
}
BEGIN {
    while ((getline < plan) > 0) {
        approved[$1, $2, $3] = 1
        if ($2 == native) approved[$1, "all", $3] = 1
    }
    close(plan)
}
NR == 1 { if ($0 != "VERSION 3") reject(); next }
!actions { if (!NF) actions=1; next }
{
    if (NF < 9) reject()
    if (operation == "install") {
        if ($2 != "-" || $5 != "<" || $9 == "**REMOVE**" || !(($1,$7,$6) in approved)) reject()
    } else {
        if ($9 != "**REMOVE**" || $6 != "-" || !(($1,$3,$2) in approved)) reject()
    }
    seen++
}
END { if (!seen || bad) exit 1 }
GUARD
    APT_GUARD_OPTIONS=(
        -o "DPkg::Pre-Install-Pkgs::=/usr/bin/awk -v plan=$dir/plan -v native=$native -v operation=$operation -f $dir/guard.awk"
        -o 'DPkg::Tools::options::/usr/bin/awk::Version=3'
        -o 'DPkg::Tools::options::/usr/bin/awk::InfoFD=0'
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
    ui_section "APT 下载缓存"

    if apt_is_busy; then
        warn "APT 或 dpkg 正忙或锁状态不明，已保留下载缓存。"
        return 1
    fi

    if DEBIAN_FRONTEND=noninteractive apt-get -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= clean </dev/null; then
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

clean_apt_lists_review() {
    local dir=/var/lib/apt/lists size
    printf '\n'
    ui_section "APT 软件索引"
    [[ -d "$dir" ]] || { info "APT 索引目录不存在，跳过。"; return 0; }
    if apt_is_busy; then
        warn "APT 或 dpkg 正忙，暂时保留软件索引。"
        return 1
    fi
    size="$(get_path_size_bytes "$dir")"
    ui_field "当前占用" "$(format_size "$size")"
    if find "$dir" -mindepth 1 -maxdepth 1 ! -name lock -exec rm -rf --one-file-system -- {} + &&
       install -d -o _apt -g root -m 0700 "$dir/partial" &&
       install -d -o root -g root -m 0755 "$dir/auxfiles"; then
        log "已清理 APT 软件索引。"
    else
        warn "APT 软件索引未完全清理。"
        return 1
    fi
}

clean_apt_binary_cache() {
    local file
    printf '\n'
    ui_section "APT 二进制缓存" "pkgcache.bin 和 srcpkgcache.bin"
    if apt_is_busy; then
        warn "APT 或 dpkg 正忙，暂时保留二进制缓存。"
        return 1
    fi
    for file in /var/cache/apt/pkgcache.bin /var/cache/apt/srcpkgcache.bin; do
        [[ -e "$file" ]] || continue
        rm -f -- "$file" || { warn "无法清理 $file"; return 1; }
    done
    log "已清理 APT 二进制缓存。"
}

report_apt_index_policy() {
    printf '\n'
    if find /var/lib/apt/lists -type f ! -name lock -print -quit 2>/dev/null | grep -q .; then
        info "APT 软件索引仍有内容。安装或升级软件前请确认索引已更新。"
    else
        info "APT 软件索引为空。下次安装或升级前请运行 apt-get update。"
    fi
}

review_model_plugin() {
    local pkg=docker-model-plugin pkg_state rc simulation current_simulation
    if pkg_state="$(dpkg-query -W -f='${db:Status-Status}' "$pkg" 2>/dev/null)"; then
        [[ "$pkg_state" == installed ]] || return 0
    else
        rc=$?
        (( rc == 1 )) && return 0
        warn "无法查询插件状态：$pkg"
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
    for file in /run/yum.pid /run/dnf.pid "$RPM_CACHE_DIR"/{metadata,download,rpmdb}_lock.pid; do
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
        warn "未找到 DNF 或 YUM，已保留软件缓存。"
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
    clean_apt || failed=1
    if [[ "$1" == deep ]]; then
        clean_apt_lists_review || failed=1
        clean_apt_binary_cache || failed=1
    fi
    return "$failed"
}

clean_journal() {
    local days="$1" help_text option
    local -a args
    echo
    if ! command -v journalctl >/dev/null 2>&1; then
        warn "未检测到 journalctl，跳过。"
        return 1
    fi
    help_text="$(LC_ALL=C journalctl --help 2>/dev/null)" || { warn "无法确认 journalctl 功能。"; return 1; }
    if [[ "$days" == 0 ]]; then
        ui_section "systemd 日志" "清理归档，保留活动日志"
        option="--vacuum-size=1"
    else
        ui_section "systemd 日志" "保留最近 $days 天"
        option="--vacuum-time=${days}d"
    fi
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
        if [[ "$days" == 0 ]]; then
            log "已清理 systemd 归档日志。"
        else
            log "已清理超过 ${days} 天的 systemd 归档日志。"
        fi
    else
        fail "systemd 日志未完全清理。"
        return 1
    fi
}

clean_active_logs() {
    local file failed=0
    echo
    ui_section "系统日志与登录记录" "清空内容，保留文件"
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
        if [[ -L "$file" || -L "${file%/*}" || "$(stat -c %h -- "$file")" != 1 ]]; then
            warn "日志路径或链接数异常，已保留 $file"
            failed=1
            continue
        fi
        if : > "$file"; then
            log "已清空 $file"
        else
            fail "无法清空 $file"
            failed=1
        fi
    done
    return "$failed"
}

tmpfiles_build_excludes() {
    local dir
    # 同时保护本工具日志，并避免 CentOS 7 的 Bash 4.2 在 set -u 下展开空数组。
    TMPFILES_EXCLUDE_ARGS=("--exclude-prefix=$SCHEDULE_LOG_DIR")
    # 暂存目录由分类扫描统一处理，避免系统规则先清掉快照或未满 7 天的文件。
    for dir in /var/tmp/{arinode-release.,arinode-upgrade-manager.,xboard-apt.}* \
               /tmp/{arinode-setup-,arinode-panel-cert-check-}* \
               /tmp/systemd-private-* /var/tmp/systemd-private-*; do
        [[ -d "$dir" ]] || continue
        TMPFILES_EXCLUDE_ARGS+=("--exclude-prefix=$dir")
    done
    # 不能让本机 tmpfiles 规则间接删除未通过预览的文件。
    if [[ " ${retained_categories:-} " == *" logs "* ]]; then TMPFILES_EXCLUDE_ARGS+=(--exclude-prefix=/var/log); fi
    if [[ " ${retained_categories:-} " == *" crash "* || "${can_scan:-1}" == 0 ]]; then
        TMPFILES_EXCLUDE_ARGS+=(--exclude-prefix=/var/crash)
    fi
}

# 旧版 systemd 没有 --replace。按 /etc、/run、/usr/lib 优先级选取同名规则，
# 再按文件名排序；额外排除规则仅存于持锁期间的私有工作目录。
legacy_tmpfiles_clean() {
    local dir path name
    local -A selected=()
    local -a configs
    [[ -n "$SYSCLEAN_WORK" && -d "$SYSCLEAN_WORK" ]] || return 1
    cat > "$SYSCLEAN_WORK/keep.conf" || return 1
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
    if [[ "$options" == *--replace=* ]]; then
        timeout -k 5 300 systemd-tmpfiles --clean "${TMPFILES_EXCLUDE_ARGS[@]}" \
            --replace="/run/tmpfiles.d/sys-clean-${BASHPID}.conf" -
    else
        legacy_tmpfiles_clean
    fi
}

clean_temp() {
    command -v systemd-tmpfiles >/dev/null || { warn "缺少 systemd-tmpfiles。"; return 1; }
    tmpfiles_build_excludes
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
TMPFILES_KEEP
    then
        log "已执行系统临时文件清理规则。"
    else
        fail "systemd-tmpfiles 执行失败。"
        return 1
    fi
}

deep_cleanup_preview() {
    ui_title "清理预览" "当前估算，尚未删除文件"
    ui_section "文件扫描" "临时文件含安装和升级残留，使用中的项目会跳过"
    local category
    if [[ "${can_scan:-1}" == 0 || -z "${SCAN_PYTHON:-}" ]]; then
        retained_categories=" logs temp ari xb crash"
        warn "Python 3.6 及以上版本不可用，将跳过轮转日志、临时文件和崩溃报告的扫描。"
    else
        for category in logs temp crash; do
            scan_candidates "$category" 0 preview || preview_failed=1
        done
        if [[ "${preview_failed:-0}" == 1 ]]; then
            warn "部分项目预览失败，将保留对应文件。"
            info "临时文件扫描失败时，也会跳过 systemd-tmpfiles 清理。"
        fi
    fi

    echo
    if [[ " ${retained_categories:-} " == *" temp "* ]]; then
        ui_field "系统规则" "临时文件未通过预览，本次跳过 systemd-tmpfiles"
    elif command -v systemd-tmpfiles >/dev/null 2>&1; then
        ui_field "系统规则" "按本机规则先清理，可能处理部分预览项目"
    else
        warn "未找到 systemd-tmpfiles，无法执行系统临时文件清理规则。"
    fi

    printf '\n'
    if [[ "$PKG_MANAGER" == apt ]]; then
        ui_section "APT 缓存与索引" "确认后清空"
        printf '  下载缓存        约 %s\n' "$(format_size "$(get_path_size_bytes /var/cache/apt/archives)")"
        printf '  软件索引        约 %s\n' "$(format_size "$(get_path_size_bytes /var/lib/apt/lists)")"
        printf '  二进制缓存      约 %s\n' "$(format_size "$(( $(get_path_size_bytes /var/cache/apt/pkgcache.bin) + $(get_path_size_bytes /var/cache/apt/srcpkgcache.bin) ))")"
        info "清理后，下次安装或升级软件前请运行 apt-get update。"
    else
        ui_section "${PKG_MANAGER^^} 缓存" "下载包和仓库元数据"
        ui_field "默认目录" "$RPM_CACHE_DIR    约 $(format_size "$(get_path_size_bytes "$RPM_CACHE_DIR")")"
        info "以上为默认目录总占用，实际清理范围由 $PKG_MANAGER clean all 决定。"
        warn "重新获取元数据需要可用的软件源。若软件源已失效，请取消并改用安全清理。"
    fi

    printf '\n'
    ui_section "系统日志与登录记录" "以下为 systemd 日志总占用"
    get_journal_size
    if [[ -f /var/log/btmp ]]; then
        printf '  btmp 登录失败记录    约 %s\n' "$(format_size "$(stat -c %s -- /var/log/btmp 2>/dev/null || echo 0)")"
    fi
    printf '\n'
    ui_line '1;33' '[注意]' '  将清空指定日志和 btmp、wtmp 登录记录。临时文件不限天数。'
    if [[ "$PKG_MANAGER" == apt ]]; then
        info "本次确认包含 APT 索引。卸载依赖或插件时会另行询问。"
    else
        info "本次确认包含仓库元数据，不卸载软件或插件。"
    fi
}

system_cleanup_execute() {
    local mode="$1" scheduled="${2:-0}" days="$3"
    local before after failed=0
    before="$(get_disk_used)" || before=""

    ui_title "系统清理进度"

    clean_package_cache "$mode" || failed=1
    if [[ "$mode" == deep ]]; then
        clean_active_logs || failed=1
    fi
    clean_journal "$days" || failed=1
    if [[ "$mode" != deep || ( "$can_scan" == 1 && " $retained_categories " != *" temp "* ) ]]; then
        clean_temp || failed=1
    fi
    if (( can_scan )); then
        printf '\n'
        ui_section "文件清理统计" "不含系统规则已处理的文件"
        if [[ "$mode" == deep ]]; then
            scan_candidates logs 0 apply || failed=1
        fi
        scan_candidates temp "$days" apply || failed=1
        scan_candidates crash "$days" apply || failed=1
    elif [[ "$mode" == safe || "$scheduled" == 1 ]]; then
        warn "Python 3.6 及以上版本不可用，已保留需要逐项检查的文件。"
    fi
    if (( preview_failed )); then failed=1; fi
    if [[ "$mode" == deep ]]; then
        if [[ "$PKG_MANAGER" == apt ]]; then
            if [[ "$scheduled" == 1 ]]; then
                info "定时任务不会卸载依赖或 Docker 插件。"
            else
                clean_apt_autoremove_review || failed=1
                review_optional_packages || failed=1
            fi
            report_apt_index_policy
        else
            info "CentOS 保留已安装的软件及 Docker 插件。下次使用软件仓库时可能需要重新下载元数据。"
        fi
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

    echo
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

system_cleanup() {
    local mode="$1"
    local scheduled="${2:-0}"
    # 预览和执行共用本轮保留列表，返回菜单后自动清空。
    local days retained_categories="" preview_failed=0 can_scan=1
    local SCAN_PYTHON
    select_python || can_scan=0

    if [[ "$mode" == "safe" ]]; then
        days=7

        ui_title "安全清理" "系统文件"
        if [[ "$PKG_MANAGER" == apt ]]; then
            ui_field "下载缓存" "清空 APT 下载缓存，保留软件索引和二进制缓存"
        else
            ui_field "下载缓存" "清理 ${PKG_MANAGER^^} 已下载的软件包，保留仓库元数据"
        fi
        ui_field "系统日志" "systemd 日志保留 7 天，不主动清理普通轮转日志"
        ui_field "崩溃报告" "清理超过 7 天的报告"
        ui_field "临时文件" "按本机规则清理，安装和升级残留保留 7 天"
        printf '\n'
        ui_section "保留内容"
        printf '  %s\n' "当前内核、已安装的软件、Docker 容器、镜像和数据卷。" \
                      "保留正式备份和回滚材料。长期数据请存放在临时目录之外。"
    else
        days=0

        ui_title "深度清理" "系统文件"
        if [[ "$PKG_MANAGER" == apt ]]; then
            ui_field "APT 缓存" "清空下载缓存、软件索引和二进制缓存"
        else
            ui_field "${PKG_MANAGER^^} 缓存" "清理下载缓存和仓库元数据"
        fi
        ui_field "系统日志" "清理 systemd 归档和轮转日志，清空指定的活动日志"
        ui_field "登录记录" "清空 btmp 和 wtmp 的内容，保留文件"
        ui_field "临时文件" "清理符合条件的文件、空目录和安装升级残留"
        ui_field "崩溃报告" "清理符合条件的报告，不限保留天数"
        if (( can_scan )); then
            ui_field "系统规则" "另按本机规则清理 /tmp 和 /var/tmp 等目录"
        else
            ui_field "系统规则" "无法扫描临时文件，本次跳过 systemd-tmpfiles"
        fi
        if [[ "$PKG_MANAGER" != apt ]]; then
            ui_field "软件卸载" "CentOS 保留所有已安装的软件和插件"
        elif [[ "$scheduled" == "1" ]]; then
            ui_field "软件卸载" "定时任务不会卸载软件或插件"
        else
            ui_field "另行确认" "卸载多余依赖或 Docker Model Runner 插件"
        fi
        printf '\n'
        ui_section "保留内容"
        printf '  %s\n' "当前内核、必要软件、SSH 密钥、账户和网络配置。" \
                      "不会自动卸载 GCC、G++、内核头文件或 Docker 核心组件。" \
                      "保留正式备份和回滚材料，不清理 Docker 容器、镜像或数据卷。"
        ui_line '1;33' '[注意]' '  临时文件不设保留天数。请先移走需要保留的数据。'
    fi

    if [[ "$PKG_MANAGER" != apt ]]; then
        if ! command -v "$PKG_MANAGER" >/dev/null 2>&1; then
            warn "未找到 DNF 或 YUM，无法清理软件缓存。"
        elif rpm_cache_busy; then
            warn "${PKG_MANAGER^^} 正忙或锁状态不明，清理缓存前会再次检查。"
        fi
    elif apt_is_busy; then
        warn "APT 或 dpkg 正忙，或无法确认锁状态。"
        info "处理缓存或卸载软件前会再次检查。其他项目照常执行。" >&2
    fi

    if [[ "$scheduled" == "1" ]]; then
        info "按定时计划执行，无需确认。"
    elif [[ "$mode" == "deep" ]]; then
        deep_cleanup_preview || return 1
        echo
        if ! confirm "按预览执行深度清理？"; then
            cancelled "未执行本次清理。"
            return 0
        fi
    else
        printf '\n'
        if ! confirm "开始安全清理？"; then
            cancelled "未执行本次清理。"
            return 0
        fi
    fi

    run_with_cleanup_lock system_cleanup_execute "$mode" "$scheduled" "$days"
}

# ==================================================
# Docker 自定义网络
# ==================================================

docker_network_list() {
    local ids id row full name driver scope used ingress config
    local details='{{.Name}} {{.Driver}} {{.Scope}} {{with .Containers}}{{len .}}{{else}}0{{end}} {{.Ingress}} {{.ConfigOnly}}'
    REVIEWED_NETWORKS=()
    info "保留内置网络、集群网络和纯配置网络。"
    ids="$(docker_cli network ls -q --no-trunc --filter type=custom)" || return 1
    while IFS= read -r id; do
        [[ -n "$id" ]] || continue
        [[ "$id" =~ ^[a-zA-Z0-9]{12,64}$ ]] || return 1
        # 兼容网络检查模板中的 Id / ID 两种拼写。必须与预览中的完整 ID 相同。
        if ! row="$(docker_cli network inspect --format "{{.Id}} $details" "$id" 2>/dev/null)" ||
                [[ "$row" != "$id "* ]]; then
            row="$(docker_cli network inspect --format "{{.ID}} $details" "$id")" || return 1
        fi
        read -r full name driver scope used ingress config <<< "$row" || return 1
        [[ "$full" == "$id" && "$used" =~ ^[0-9]+$ && "$ingress" =~ ^(true|false)$ &&
           "$config" =~ ^(true|false)$ && "$row" != *$'\n'* ]] || return 1
        case "$name" in bridge|none|host|ingress|docker_gwbridge) continue ;; esac
        if [[ "$scope" == local && "$used" == 0 && "$ingress" == false && "$config" == false ]]; then
            printf '  网络  %s    驱动  %s\n  ID    %s\n' "$name" "$driver" "$id"
            REVIEWED_NETWORKS+=("$id")
        fi
    done <<< "$ids"
}

remove_reviewed_networks() {
    local id row full name driver scope used ingress config
    local details='{{.Name}} {{.Driver}} {{.Scope}} {{with .Containers}}{{len .}}{{else}}0{{end}} {{.Ingress}} {{.ConfigOnly}}'
    # Bash 4.2 在 set -u 下不可直接展开空数组。
    (( ${#REVIEWED_NETWORKS[@]} )) || return 0
    for id in "${REVIEWED_NETWORKS[@]}"; do
        # 预览后再次核实网络仍为空闲、属于本机自定义网络，防止并发部署时误删。
        row="$(docker_cli network inspect --format "{{.Id}} $details" "$id" 2>/dev/null)" || return 1
        read -r full name driver scope used ingress config <<< "$row" || return 1
        [[ "$full" == "$id" && "$scope" == local && "$used" == 0 &&
           "$ingress" == false && "$config" == false ]] || {
            warn "网络状态已变化或无法核实，停止删除：$id"
            return 1
        }
        case "$name" in bridge|none|host|ingress|docker_gwbridge) return 1 ;; esac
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
        warn "无法读取当前 Builder 的构建缓存。"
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
        fail "当前 Builder 的构建缓存清理失败。"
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
    printf '  %s\n' "所有容器（含已停止的容器）、带标签的镜像和所有数据卷。" \
                  "Docker 引擎、containerd、宿主机业务目录和项目文件。"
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
    builder_select && builder_cleanup || { fail "当前 Builder 的构建缓存清理失败。"; failed=1; }
    docker_network_list && remove_reviewed_networks || { fail "未使用网络清理失败。"; failed=1; }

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
        printf -v amounts '%-13s' "$used / $total"
        ui_line "$color" "$pct" '' "根分区      已用 $amounts    可用 $available    使用率 "
    else
        ui_field "根分区" "暂时无法读取" 33
    fi
    if memory="$(LC_ALL=C free -h 2>/dev/null)"; then
        read -r total used available < <(awk '$1=="Mem:" {print $2,$3,$7}' <<< "$memory") || true
        printf -v amounts '%-13s' "${used:-未知} / ${total:-未知}"
        ui_field "内存" "已用 $amounts    可用 ${available:-未知}"
        swap="$(awk '$1=="Swap:" {print ($2 ~ /^0(B|\.0+)?$/ ? "未启用" : "已用 " $3 " / " $2)}' <<< "$memory")"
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
    ui_line '1;36' "常用目录占用"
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
    ui_line '1;36' "Docker 占用" "${version:+    v$version}"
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
    [[ -t 1 ]] && clear 2>/dev/null || true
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

    if [[ "$1" == 1 ]] && check_docker; then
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
    [[ -t 1 ]] && clear 2>/dev/null || true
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
    ui_field "操作系统" "$OS_NAME  ·  $ARCH${cores:+  ·  $cores 核}"
    ui_field "运行时间" "${runtime:-未知}"
    printf '\n'
    ui_directory_usage
    printf '\n'
    if ! command -v docker >/dev/null 2>&1; then
        ui_field "Docker" "未安装"
    elif check_docker; then
        docker_ready=1
        ui_docker_usage
    fi
    ui_rule
    read -r -p "  ${UI_PICK}[D]${UI_END} 查看占用明细    ${UI_PICK}[回车]${UI_END} 返回主菜单 > " choice || return 0
    case "$choice" in
        d|D) show_usage_details "$docker_ready"; pause ;;
    esac
}

# ==================================================
# 定时清理管理（systemd timer）
# ==================================================

SCHEDULE_UNIT_PREFIX="sys-clean-sched"
SCHEDULE_LOG_DIR="/var/log/sys-clean"

ensure_schedule_log_dir() {
    local owner
    [[ -d /var/log && ! -L /var/log && ! -L /var ]] || { err "/var/log 路径异常。"; return 1; }
    if [[ -L "$SCHEDULE_LOG_DIR" ]]; then
        err "日志目录为符号链接，已停止访问 $SCHEDULE_LOG_DIR"
        return 1
    fi
    if [[ -e "$SCHEDULE_LOG_DIR" && ! -d "$SCHEDULE_LOG_DIR" ]]; then
        err "定时任务日志路径存在但不是普通目录：$SCHEDULE_LOG_DIR"
        return 1
    fi
    if ! mkdir -p -- "$SCHEDULE_LOG_DIR"; then
        err "无法创建定时任务日志目录：$SCHEDULE_LOG_DIR"
        return 1
    fi
    if [[ -L "$SCHEDULE_LOG_DIR" || ! -d "$SCHEDULE_LOG_DIR" ]]; then
        err "定时任务日志目录状态异常：$SCHEDULE_LOG_DIR"
        return 1
    fi
    owner="$(stat -c '%u' -- "$SCHEDULE_LOG_DIR" 2>/dev/null)" || {
        err "无法确认定时任务日志目录所有者：$SCHEDULE_LOG_DIR"
        return 1
    }
    if [[ "$owner" != "0" ]]; then
        err "日志目录须归 root 所有。当前 UID 为 ${owner}，目录为 $SCHEDULE_LOG_DIR"
        return 1
    fi
    local mode
    mode="$(stat -c %a -- "$SCHEDULE_LOG_DIR")" || return 1
    [[ "$mode" =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 0022) == 0 )) ||
        { err "日志目录可由其他用户修改，已停止写入。"; return 1; }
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
        mode="$(stat -c %a -- "$file")" &&
            [[ -O "$file" && "$(stat -c %h -- "$file")" == 1 && "$mode" =~ ^[0-7]{3,4}$ ]] &&
            (( (8#$mode & 0022) == 0 )) || { err "日志所有者、权限或硬链接数量异常：$file"; return 1; }
    fi
}

schedule_script_path() {
    readlink -f -- "$0"
}

schedule_unit_exists() {
    local id="$1"
    local timer_file="/etc/systemd/system/${SCHEDULE_UNIT_PREFIX}-${id}.timer"
    local service_file="/etc/systemd/system/${SCHEDULE_UNIT_PREFIX}-${id}.service"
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

valid_script_path() {
    local file="$1" part="$1" mode
    [[ "$file" =~ ^/[a-zA-Z0-9/._+-]+$ && -f "$file" && ! -L "$file" ]] || return 1
    while [[ "$part" != / ]]; do
        [[ ! -L "$part" && -O "$part" ]] || return 1
        mode="$(stat -c %a -- "$part")" || return 1
        [[ "$mode" =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 0022) == 0 )) || return 1
        part="${part%/*}"
        [[ -n "$part" ]] || break
    done
}

# systemd 219 没有统一的 --value 支持。只接受完整的 ActiveState 属性。
unit_active_state() {
    local result
    result="$(timeout -k 5 60 systemctl show -p ActiveState "$1")" || return 1
    [[ "$result" =~ ^ActiveState=([a-z-]+)$ ]] || return 1
    printf '%s\n' "${BASH_REMATCH[1]}"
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
        err "定时任务恢复未完成，保留临时文件供核查：$stage"
        rc=1
    else
        rm -f -- "$stage/$unit.service" "$stage/$unit.timer" && rmdir -- "$stage" ||
            warn "未能完全清理单元临时目录：$stage"
    fi
    exit "$rc"
}

# 仅在定时器停用、单元移除且 daemon-reload 成功后调用。先核对两份日志再删除。
remove_task_logs() {
    local id="$1" summary="$SCHEDULE_LOG_DIR/$1.log" detail="$SCHEDULE_LOG_DIR/$1.detail.log"
    [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || return 1
    if [[ ! -e "$SCHEDULE_LOG_DIR" && ! -L "$SCHEDULE_LOG_DIR" ]]; then
        info "该任务没有执行日志。"
        return 0
    fi
    ensure_schedule_log_dir || return 1
    validate_schedule_log_file "$summary" && validate_schedule_log_file "$detail" || return 1
    if [[ ! -e "$summary" && ! -e "$detail" ]]; then
        info "该任务没有执行日志。"
        return 0
    fi
    rm -f -- "$summary" "$detail" || return 1
    info "已删除该任务的执行日志。"
}

manage_unit() (
    # 第三个参数在创建时为计时方式，在删除时为日志处理方式。
    local operation="$1" id="$2" mode="${3:-}" schedule_value="${4:-}" profile="${5:-}" persistent="${6:-}"
    local unit_dir=/etc/systemd/system unit="$SCHEDULE_UNIT_PREFIX-$id" stage script_path timer_schedule ext path state
    local changed=0 done_ok=0 enabling=0 was_enabled=0 was_active=0
    local analyze_help verify_units=0
    [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || return 1
    acquire_lock "$SCHEDULE_LOCK_FILE" 10 || return 1
    [[ -d "$unit_dir" && ! -L "$unit_dir" && -O "$unit_dir" ]] || { err "systemd 目录异常。"; return 1; }
    if [[ "$operation" == create ]]; then
        if schedule_unit_exists "$id"; then err "编号已被占用，请重新创建。"; return 1; fi
        script_path="$(schedule_script_path)" && valid_script_path "$script_path" ||
            { err "脚本及上级目录须归 root 所有，且其他用户不可写。"
              info "建议使用 /root/sys-clean.sh。" >&2; return 1; }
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
                systemd-analyze calendar "$schedule_value" >/dev/null || return 1
            else
                verify_units=1
            fi
            if [[ "$schedule_value" =~ ^[0-9]{4}- ]]; then
                local epoch now
                epoch="$(date -d "$schedule_value" +%s)" && now="$(date +%s)" && (( epoch > now )) ||
                    { warn "确认期间指定时间已过，已取消。"; return 1; }
            fi
            timer_schedule="OnCalendar=$schedule_value"
        fi
        ensure_schedule_log_dir || return 1
        validate_schedule_log_file "$SCHEDULE_LOG_DIR/$id.log" && validate_schedule_log_file "$SCHEDULE_LOG_DIR/$id.detail.log" || return 1
    elif [[ "$operation" == delete ]]; then
        case "$mode" in
            keep|remove) ;;
            *) err "未指定日志处理方式。"; return 1 ;;
        esac
        for ext in timer service; do
            path="$unit_dir/$unit.$ext"
            [[ -f "$path" && ! -L "$path" && -O "$path" ]] ||
                { err "单元文件不完整或路径异常，拒绝删除：$path"; return 1; }
        done
        grep -Fxq "Environment=SYSCLEAN_TASK_ID=$id" "$unit_dir/$unit.service" &&
            grep -Fxq "Unit=$unit.service" "$unit_dir/$unit.timer" ||
            { err "单元内容不符合本脚本生成格式，保留原文件。"; return 1; }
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
        cat >"$stage/$unit.service" <<EOF || return 1
[Unit]
Description=Linux VPS 系统清理定时任务 $id
After=local-fs.target

[Service]
Type=oneshot
Environment=SYSCLEAN_TASK_ID=$id
ExecStart=/bin/bash $script_path --scheduled $profile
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
        timeout -k 5 60 systemctl stop "$unit.timer" &&
            timeout -k 5 60 systemctl disable "$unit.timer" || { err "未能停用定时器。"; return 1; }
        if schedule_log_task_is_active "$id"; then warn "服务已启动，取消删除。"; return 1; fi
        for ext in timer service; do
            path="$unit_dir/$unit.$ext"
            [[ "$path" -ef "$stage/$unit.$ext" && ! -L "$path" ]] && rm -- "$path" || return 1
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
        每隔*)  plan="${plan/min / 分钟}"; plan="${plan/h / 小时}"; plan="${plan/d / 天}" ;;
    esac
    ui_field "执行计划" "$plan"
}

schedule_choose_profile() {
    local choice
    ui_title "新建定时任务" "1/3  选择清理类型"
    ui_item 1 "安全清理" "systemd 日志和安装残留保留 7 天"
    ui_item 2 "深度清理" "清理缓存，清空指定日志和登录记录"
    ui_item 3 "Docker 清理" "清理悬空镜像、闲置构建缓存和空闲网络"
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
        0) return 1 ;;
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
    if ! command -v systemd-analyze >/dev/null 2>&1 || ! command -v systemctl >/dev/null 2>&1; then
        err "当前系统未检测到 systemd，无法创建定时任务。"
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
    [[ "$kind" == "0" ]] && return 0

    case "$kind" in
        1)
            info "请使用 24 小时制，输入未来的日期和时间。输入 0 返回。"
            if ! read -r -p "  ${UI_PICK}执行时间 [YYYY-MM-DD HH:MM]${UI_END} > " value; then return 0; fi
            [[ "$value" == "0" ]] && return 0
            if [[ ! "$value" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}[[:space:]][0-9]{2}:[0-9]{2}$ ]]; then
                warn "请按 YYYY-MM-DD HH:MM 格式输入。"
                return 0
            fi
            if ! target_epoch="$(date -d "$value" +%s 2>/dev/null)"; then
                warn "无法识别该日期，请检查年月日时分。"
                return 0
            fi
            if [[ "$(date -d "@$target_epoch" '+%Y-%m-%d %H:%M' 2>/dev/null)" != "$value" ]]; then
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
            [[ "$value" == "0" ]] && return 0
            [[ "$value" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { warn "时间格式应为 00:00 至 23:59（24 小时制）。"; return 0; }
            calendar="*-*-* ${value}:00"
            ;;
        3)
            local weekday
            printf '  %s\n' '1 周一   2 周二   3 周三   4 周四   5 周五   6 周六   7 周日' '输入 0 返回。'
            if ! read -r -p "  ${UI_PICK}选择星期 [1-7]${UI_END} > " weekday; then return 0; fi
            [[ "$weekday" == "0" ]] && return 0
            case "$weekday" in
                1) weekday="Mon" ;; 2) weekday="Tue" ;; 3) weekday="Wed" ;;
                4) weekday="Thu" ;; 5) weekday="Fri" ;; 6) weekday="Sat" ;;
                7) weekday="Sun" ;; *) warn "星期选项无效。"; return 0 ;;
            esac
            info "使用 24 小时制，例如 04:30。输入 0 返回。"
            if ! read -r -p "  ${UI_PICK}每周执行时间 [HH:MM]${UI_END} > " value; then return 0; fi
            [[ "$value" == "0" ]] && return 0
            [[ "$value" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { warn "时间格式应为 00:00 至 23:59（24 小时制）。"; return 0; }
            calendar="${weekday} *-*-* ${value}:00"
            ;;
        4)
            local day
            if ! read -r -p "  ${UI_PICK}每月执行日期 [1-31，输入 0 返回]${UI_END} > " day; then return 0; fi
            [[ "$day" == "0" ]] && return 0
            [[ "$day" =~ ^([1-9]|[12][0-9]|3[01])$ ]] || { warn "日期应为 1-31。"; return 0; }
            info "使用 24 小时制，例如 04:30。输入 0 返回。"
            if ! read -r -p "  ${UI_PICK}每月执行时间 [HH:MM]${UI_END} > " value; then return 0; fi
            [[ "$value" == "0" ]] && return 0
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
            [[ "$value" == "0" ]] && return 0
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
    while schedule_unit_exists "$id"; do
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
    ui_field "系统时区" "$(timedatectl show -p Timezone 2>/dev/null | sed -n 's/^Timezone=//p' || date +%Z)"
    if [[ "$SCHEDULE_PROFILE" == deep || "$SCHEDULE_PROFILE" == deep-docker ]]; then
        warn "将清空指定系统日志和登录记录，保留软件及插件。"
        if [[ "$PKG_MANAGER" != apt ]]; then
            warn "定时深度清理将删除 ${PKG_MANAGER^^} 仓库元数据，请先确认软件源可用。"
        fi
    fi
    if [[ "$SCHEDULE_PROFILE" == docker || "$SCHEDULE_PROFILE" == *-docker ]]; then
        info "Docker 将清理悬空镜像、当前构建器的未使用缓存和空闲网络。" >&2
        printf '          %s\n' '保留所有容器、带标签的镜像和数据卷。' >&2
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
    ui_line 36 '[回车]' "  $2"
    read -r -p "  ${UI_PICK}请输入任务编号${UI_END} [0 返回] > " "$1"
}

schedule_list() {
    local file id service calendar profile interval_value found=0 nullglob_was_set=0 status status_label timers
    [[ -t 1 ]] && clear 2>/dev/null || true
    ui_title "${1:-定时任务列表}"
    shopt -q nullglob && nullglob_was_set=1
    shopt -s nullglob
    for file in /etc/systemd/system/${SCHEDULE_UNIT_PREFIX}-*.timer; do
        [[ -f "$file" && ! -L "$file" ]] || continue
        id="${file##*/}"
        id="${id#${SCHEDULE_UNIT_PREFIX}-}"
        id="${id%.timer}"
        [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || continue
        service="/etc/systemd/system/${SCHEDULE_UNIT_PREFIX}-${id}.service"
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
        ui_status "任务编号    $id    " "$status_label"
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
    local id answer action rc=0
    schedule_list "删除定时任务" || { pause; return 0; }
    ui_read_task_id id "取消删除" || return 0
    [[ -n "$id" && "$id" != 0 ]] || return 0
    [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || { warn "任务编号格式不正确。"; pause; return 0; }

    if ! schedule_unit_exists "$id"; then
        warn "没有找到该定时任务。"
        pause
        return 0
    fi
    printf '\n'
    ui_line 33 '[回车]' '  同时删除摘要和详细日志    [0]  取消删除'
    while true; do
        if ! IFS= read -r -p "  ${UI_ASK}删除任务 $id 时，是否一并删除日志？ [Y/n]${UI_END} > " answer; then
            cancelled "未收到选择，任务和日志均未删除。"
            return 0
        fi
        case "${answer,,}" in
            ''|y|yes) action=remove; break ;;
            n|no) action=keep; break ;;
            0) return 0 ;;
            *) warn "输入 y 或回车删除日志，n 保留日志，0 取消删除。" ;;
        esac
    done
    manage_unit delete "$id" "$action" || rc=$?
    case "$rc" in
        0) ;;
        2) warn "任务已删除，执行日志未能全部删除，请检查 $SCHEDULE_LOG_DIR。" ;;
        *) err "删除定时任务失败，未删除日志。请检查上方错误。" ;;
    esac
    pause
    return "$rc"
}

schedule_view_logs() {
    local id logfile latest_id="" latest_time=0 file stamp
    if [[ -e "$SCHEDULE_LOG_DIR" || -L "$SCHEDULE_LOG_DIR" ]]; then
        ensure_schedule_log_dir || return 1
    fi

    # 选择最近一次实际写入摘要的任务；删除任务后保留的摘要也可查看。
    if [[ -d "$SCHEDULE_LOG_DIR" ]]; then
        for file in "$SCHEDULE_LOG_DIR"/*.log; do
            [[ -f "$file" && "$file" != *.detail.log ]] || continue
            grep -q '^定时清理执行记录$' "$file" 2>/dev/null || continue
            id="${file##*/}"
            id="${id%.log}"
            [[ "$id" =~ ^[0-9]{14}x{0,32}$ ]] || continue
            stamp="$(stat -c %Y -- "$file" 2>/dev/null || echo 0)"
            [[ "$stamp" =~ ^[0-9]+$ ]] || continue
            if (( stamp > latest_time )); then
                latest_time="$stamp"
                latest_id="$id"
            fi
        done
    fi

    ui_title "定时任务执行摘要" "最近执行的任务"
    if [[ -z "$latest_id" ]]; then
        info "暂无定时任务执行记录。"
        return 0
    fi

    logfile="${SCHEDULE_LOG_DIR}/${latest_id}.log"
    validate_schedule_log_file "$logfile" || return 1
    [[ -f "$logfile" ]] || { info "暂无定时任务执行记录。"; return 0; }

    ui_field "任务编号" "$latest_id"
    ui_field "执行历史" "全部已保存的记录，按时间从新到旧排列"
    printf '\n'

    # 按记录解析不同版本的摘要，不回写历史文件，也不套用最新详情。
    local green='' yellow='' red='' reset=''
    if ui_color_enabled; then
        green=$'\033[1;32m'
        yellow=$'\033[1;33m'
        red=$'\033[1;31m'
        reset=$'\033[0m'
    fi
    LC_ALL=C awk -v green="$green" -v yellow="$yellow" -v red="$red" -v reset="$reset" '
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
            printf "  %s  %s  %s%s%s  %s\n", pad(t,25), pad(type,22), color, pad(status,8), (color!="" ? reset : ""), space
            if (detail!="") printf "    %s\n", detail
            if (note!="") printf "    %s\n", note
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
                row("执行时间", "清理类型", "执行结果", "根分区变化")
                print "  -------------------------  ----------------------  --------  --------------"
                for (i=count; i>=1; i--)
                    row(times[i], types[i], states[i], releases[i], notes[i])
                printf "\n  共保留 %d 条执行记录。\n", count
            }
        }
    ' "$logfile"
}

schedule_view_detail_logs() {
    local file base id choice selected="" latest=0 stamp display_time
    local -a ids=()
    local -A dates=()
    [[ -t 1 ]] && clear 2>/dev/null || true
    if [[ -e "$SCHEDULE_LOG_DIR" || -L "$SCHEDULE_LOG_DIR" ]]; then
        ensure_schedule_log_dir || { pause; return 1; }
    fi

    ui_title "定时任务详细日志" "每个任务仅保留最新一份"
    if [[ ! -d "$SCHEDULE_LOG_DIR" ]]; then
        info "暂无详细执行日志。"
        pause
        return 0
    fi

    shopt -s nullglob
    local detail_files=("$SCHEDULE_LOG_DIR"/*.detail.log)
    shopt -u nullglob
    if (( ${#detail_files[@]} == 0 )); then
        info "暂无详细执行日志。"
        pause
        return 0
    fi

    for file in "${detail_files[@]}"; do
        [[ -f "$file" ]] || continue
        base="${file##*/}"
        id="${base%.detail.log}"
        [[ "$id" =~ ^(manual|[0-9]{14}x{0,32})$ ]] || continue
        validate_schedule_log_file "$file" || continue
        stamp="$(stat -c %Y -- "$file" 2>/dev/null || echo 0)"
        [[ "$stamp" =~ ^[0-9]+$ ]] || stamp=0
        display_time="$(date -d "@$stamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 未知)"
        ids+=("$id")
        dates["$id"]="$display_time"
        if (( stamp > latest )); then latest="$stamp"; selected="$id"; fi
    done
    if [[ -z "$selected" ]]; then
        info "没有可读取的详细日志。"
        pause
        return 0
    fi

    ui_section "任务编号            日志更新时间"
    for id in "${ids[@]}"; do
        printf -v display_time '%-18s  %s' "$id" "${dates[$id]}"
        if [[ "$id" == "$selected" ]]; then
            ui_line 36 "$display_time" "    最新"
        else
            ui_line '' "$display_time"
        fi
    done

    ui_read_task_id choice "查看最新日志" || return 0
    [[ "$choice" == 0 ]] && return 0
    [[ -n "$choice" ]] || choice="$selected"
    [[ "$choice" =~ ^(manual|[0-9]{14}x{0,32})$ ]] || { warn "任务编号格式不正确。"; pause; return 0; }

    file="${SCHEDULE_LOG_DIR}/${choice}.detail.log"
    validate_schedule_log_file "$file" || { pause; return 1; }
    if [[ ! -f "$file" ]]; then
        warn "没有找到该任务的详细日志。"
        pause
        return 0
    fi
    ui_title "执行详情" "任务 $choice"
    cat -- "$file"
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
        stamp="$(stat -c '%Y %s' -- "$file")" || { failed=1; continue; }
        read -r age size <<< "$stamp"
        if (( limit && now-age <= limit*86400 )); then continue; fi
        if schedule_log_task_is_active "$task_id"; then info "任务运行中或状态未知，保留 $base"; continue; fi
        if [[ "$(stat -c '%Y %s' -- "$file")" == "$stamp" ]] && rm -- "$file"; then
            count=$((count+1))
            bytes=$((bytes+size))
        else
            warn "未能删除日志：$base"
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
                ui_line '1;33' "[注意]" "  删除后无法恢复，最近的执行记录也会清除。"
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
        [[ -t 1 ]] && clear 2>/dev/null || true
        ui_title "定时清理管理"
        ui_section "任务管理"
        ui_item 1 "新建任务" "设置清理类型和执行时间"
        ui_item 2 "查看任务" "查看清理计划、状态和执行时间"
        ui_item 3 "删除任务" "默认一并删除执行日志，可选择保留"
        printf '\n'
        ui_section "执行记录"
        ui_item 4 "查看执行摘要" "最近执行任务的全部历史摘要"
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
        [[ -t 1 ]] && clear 2>/dev/null || true

        ui_title "$SCRIPT_NAME" "v${SCRIPT_VERSION}"
        ui_field "系统版本" "$OS_NAME"
        ui_field "系统架构" "$ARCH"
        ui_field "内核版本" "$(uname -r)"
        disk_usage || warn "无法读取磁盘用量。"

        printf '\n'
        ui_section "清理空间"
        ui_item 1 "安全清理" "清理下载缓存，保留近 7 天的日志和安装残留"
        ui_item 2 "深度清理" "先预览，再清理缓存、系统日志和登录记录"
        ui_item 3 "Docker 清理" "清理悬空镜像、闲置构建缓存和空闲网络"
        printf '\n'
        ui_section "查看与管理"
        ui_item 4 "系统与磁盘概览" "查看资源占用，按 D 展开明细"
        ui_item 5 "定时清理管理" "设置清理计划，查看或清理执行日志"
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
    } >> "$logfile"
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
            printf '执行结果：%s\n执行说明：%s\n' "$result" "$note"
        fi
        printf '任务退出码 %s\n' "$status"
    } >"$SYSCLEAN_DETAIL_DRAFT" 2>&1 || { err "无法写入执行详情。"; return 1; }
    validate_schedule_log_file "$detail_log" &&
        mv -fT -- "$SYSCLEAN_DETAIL_DRAFT" "$detail_log" || { err "无法保存执行详情。"; return 1; }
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
        if (( status != 0 )); then echo "执行说明：$note  退出码 $status"; fi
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
    } >>"$summary_log"
    SYSCLEAN_SCHEDULED_SUMMARY_WRITTEN=1
    SYSCLEAN_SCHEDULED_FAILURE_REASON=""

    return "$status"
}

# ==================================================
# 主程序
# ==================================================

usage() {
    ui_title "$SCRIPT_NAME" "v${SCRIPT_VERSION}"
    printf '  bash %s [选项]\n' "${0##*/}"
    printf '  不带参数时打开主菜单。\n\n'
    ui_section "命令行选项"
    cat <<'EOF'
    -h, --help            显示帮助
    -V, --version         显示版本
    --safe                安全清理，确认后执行
    --deep                深度清理，预览并确认后执行
    --scheduled PROFILE   供 systemd 调用，直接执行，无需交互确认

EOF
    ui_section "定时任务类型" "PROFILE"
    cat <<'EOF'
    safe          安全清理
    deep          深度清理
    docker        Docker 清理
    safe-docker   安全清理 + Docker 清理
    deep-docker   深度清理 + Docker 清理

EOF
    ui_section "操作说明"
    cat <<'EOF'
    主菜单 [3] 预览 Docker 清理，[4] 查看空间占用，[5] 管理定时任务。
    普通确认输入 y 或 yes 继续，直接回车取消。定时任务不卸载软件。
    删除任务时输入编号即确认。日志默认一并删除，输入 y 保留，0 取消操作。
    安全清理保留最近 7 天的 systemd 日志、崩溃报告和安装升级残留。
    普通临时文件按本机 systemd-tmpfiles 规则清理。
    深度清理不限天数，会清空指定的活动日志及登录记录。
    安装和升级残留按默认路径匹配，计入临时文件，保留正式备份和回滚材料。
    Debian / Ubuntu 深度清理包含 APT 索引，安装或升级前请运行 apt-get update。
    仅 Debian / Ubuntu 手动深度清理可另行确认卸载多余依赖或 Model Runner 插件。
    CentOS Linux 7 / 8 及 CentOS Stream 8 / 9 / 10 使用 YUM 或 DNF，不卸载软件。
    CentOS 安全清理保留仓库元数据，深度清理会清除元数据，请先确认软件源可用。
    Docker 清理仅处理悬空镜像、当前构建器的未使用缓存和空闲自定义网络。
    保留所有容器、带标签的镜像和数据卷。仅操作本机默认 Docker 服务。

    深度清理保留 Buildx 和 Compose。各类清理共用一把锁。
    通过 /proc 检查文件占用。Python 3.6 及以上版本不可用时，保留需逐项检查的文件。
EOF
}

main() {
    # 帮助与参数校验无需 root，优先处理。
    case "${1:-}" in
        --version|-V)
            (( $# == 1 )) || exit 1
            printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"
            exit 0
            ;;
        --help|-h)
            (( $# == 1 )) || exit 1
            usage
            exit 0
            ;;
        --safe)
            if (( $# != 1 )); then
                err "--safe 不接受额外参数。"
                usage
                exit 1
            fi
            ;;
        --deep)
            if (( $# != 1 )); then
                err "--deep 不接受额外参数。"
                usage
                exit 1
            fi
            ;;
        --scheduled) ;;
        "") (( $# == 0 )) || { err "不能传入空参数。"; exit 1; } ;;
        *)
            err "未知参数：$1"
            usage
            exit 1
            ;;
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
                err "定时任务清理类型无效：$2"
                exit 1
                ;;
        esac
        if [[ ! "${SYSCLEAN_TASK_ID:-manual}" =~ ^(manual|[0-9]{14}x{0,32})$ ]]; then
            err "定时任务编号格式无效，拒绝将日志写入非预期路径。"
            exit 1
        fi

        SYSCLEAN_SCHEDULED_PROFILE="$2"
        SYSCLEAN_SCHEDULED_STARTED="$(date '+%Y-%m-%d %H:%M:%S %Z')"
        SYSCLEAN_SCHEDULED_FAILURE_REASON="环境检查失败"
        check_root
        acquire_lock "$CLEANUP_LOCK_FILE" 30 || exit 1
        CLEANUP_LOCK_HELD=1
        trap 'scheduled_preflight_exit_summary "$?"' EXIT
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
        check_system
        check_arch
        SYSCLEAN_SCHEDULED_FAILURE_REASON="运行期间异常中断"
        run_scheduled_profile "$2"
        return $?
    fi

    check_root
    check_system
    check_arch

    case "${1:-}" in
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
