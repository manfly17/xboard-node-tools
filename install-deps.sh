#!/usr/bin/env bash
# install-deps-2.5.sh  v2.5
# 检查或补装 ca-certificates、curl、git、python3、Docker Engine 和 Compose ≥ 2。
# Buildx 为推荐项。运行 bash <脚本文件名> --help 查看用法。
#
# 识别范围（按系统实际版本和架构探测，无固定版本白名单）
#   Debian / Ubuntu    amd64 / arm64 / armhf / ppc64el / s390x
#   CentOS / Stream    x86_64 / aarch64 / ppc64le / s390x
# 包源须提供对应版本和架构的签名包。老系统能检查，不保证有可安装的包。
# 全新安装 Docker 需要 systemd。CentOS 采用 YUM 3 或 DNF 4 原生事务。
#
# 只补装缺失项，允许同一发行版内经强依赖关系验证的必要升级。
# APT 与 DNF 对可选的依赖分支只采信唯一且必要的选择。
# 拒绝删除、降级、重装、改动锁定包或升级受保护的核心组件和容器运行时。
# 不做全系统升级，不替换现有 Docker，不修复历史异常。
# 普通备用源仅在本次运行中临时使用。Debian 11 Security 迁移例外：仅修复对应源条目，原内容暂存于内存，失败时尝试恢复；不创建备份文件。
# Docker CE 安装成功后持久化其官方仓库与已验证密钥；不覆盖用户已有配置。
# 不关闭签名检查、防火墙或 SELinux。
# 不删除容器、镜像或卷。新装 Docker 会启用开机启动，已有服务只在需要时启动。
# 退出码  0 必需项通过  /  1 执行失败  /  2 仅检查时有必需项未通过

if [ -z "${BASH_VERSION:-}" ]; then
    printf '%s\n' '请使用 bash 运行此脚本。' >&2
    exit 1
fi
if (( BASH_VERSINFO[0] < 4 )); then
    printf '%s\n' '需要 Bash 4 或更高版本。' >&2
    exit 1
fi
set -Eeuo pipefail

export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin
export LC_ALL=C
export SYSTEMD_PAGER=cat

unset CDPATH BASH_ENV ENV APT_CONFIG
unset PYTHONPATH PYTHONHOME GLOBIGNORE PYTHONSTARTUP PYTHONINSPECT
export PYTHONNOUSERSITE=1

unset DOCKER_CONTEXT DOCKER_TLS DOCKER_TLS_VERIFY
unset DOCKER_CERT_PATH DOCKER_API_VERSION

export DOCKER_HOST=unix:///var/run/docker.sock

umask 022

readonly SCRIPT_VERSION="2.5"
readonly SCRIPT_NAME="install-deps-2.5.sh"
LOCK_FILE=""

readonly DOCKER_APT_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
readonly DOCKER_RPM_FPR="060A61C51B558A7F742B77AAC52FEB6B621E9F35"

readonly DOCKER_RPM_BASE="https://download.docker.com/linux/centos"

# ── 全局状态 ──────────────────────────────────

CHECK_ONLY=0
ARCHIVE=0
UI_COLS=64
UI_COLOR=0
UI_HELP_MODE=0
RESULT_SHOWN=0
OPTIONAL=0
IN_TRANSACTION=0
BASE_ERRORS=0
BASE_UNKNOWN=0
DOCKER_SOURCE=""
APT_VERSION=""
BASE_PACKAGES=(ca-certificates curl git python3)
VERBOSE="${INSTALL_DEPS_VERBOSE:-0}"

OS_ID=""
OS_VERSION=""
OS_MAJOR=""
OS_VARIANT=""
OS_CODENAME=""
OS_PRETTY=""
OS_FAMILY=""
ARCH=""
PKG_MANAGER=""

WORK_DIR=""
LOG_FILE=""

INSTALL_COUNT=0
UPGRADE_COUNT=0
ERROR_COUNT=0
WARNING_COUNT=0

SOURCE_MODE="未使用"

APT_READY=0
APT_UPDATED=0
APT_DEBIAN11_ARCHIVE_PENDING=0
APT_DEBIAN11_ARCHIVE_TARGETS=""
APT_DOCKER_READY=0
APT_DOCKER_LIST=""
APT_DOCKER_SOURCE_WARNING=""
APT_TEMP_DIR=""
APT_GUARD_DIR=""

RPM_READY=0
RPM_DOCKER_READY=0
RPM_USE_VAULT=0
RPM_PYTHON=""
RPM_HELPER=""
RPM_REPO_DIR=""
RPM_CACHE_DIR=""
RPM_AUDIT_STATUS="未检查"
RPM_AUDIT_COUNT=0
RPM_AUDIT_AVAILABLE=0

DOCKER_FRESH=0
DOCKER_STARTED=0
DOCKER_AVAILABLE=0
DOCKER_RUNNING=0
DOCKER_SOCKET_IDLE=0
DOCKER_CLIENT_VERSION=""
DOCKER_SERVER_VERSION=""

COMPOSE_VERSION=""
COMPOSE_STATE="unchecked"

BUILDX_VERSION=""
BUILDX_STATE="unchecked"
BUILDX_DETAIL=""
BUILDX_WARNED=0

VERIFIED_VERSION=""

MISSING_PACKAGES=()
DOCKER_PACKAGES=()

APT_BASE_OPTIONS=(
    -o "Acquire::Retries=3"
    -o "Acquire::http::Timeout=30"
    -o "Acquire::https::Timeout=30"
    -o "Dpkg::Use-Pty=0"
    -o "DPkg::Lock::Timeout=120"
    -o "APT::Color=0"
    -o "APT::Get::Assume-Yes=false"
    -o "Acquire::AllowWeakRepositories=false"
    -o "Acquire::https::Verify-Peer=true"
    -o "Acquire::https::Verify-Host=true"
    -o "APT::Get::AllowUnauthenticated=false"
    -o "APT::Ignore-Hold=false"
    -o "APT::Get::AutomaticRemove=false"
    # APT 3 默认可能连带升级同一源码包生成的其他二进制包。
    # 模拟与执行保持一致，只让求解器为满足依赖选取必要的升级。
    -o "APT::Get::Upgrade-By-Source-Package=false"
    -o "APT::Install-Suggests=false"
    -o "APT::Get::allow-downgrades=false"
    -o "APT::Get::allow-change-held-packages=false"
    -o "APT::Get::allow-remove-essential=false"
    -o "Acquire::AllowInsecureRepositories=false"
    -o "Acquire::AllowDowngradeToInsecureRepositories=false"
)

APT_OPTIONS=("${APT_BASE_OPTIONS[@]}")

# ── 终端输出与日志 ──────────────────────────────────

init_ui() {
    local cols="${COLUMNS:-}"
    if [[ -t 1 && ! "$cols" =~ ^[1-9][0-9]{1,3}$ ]]; then
        cols="$(tput cols 2>/dev/null)" || cols=""
    fi
    if [[ "$cols" =~ ^[1-9][0-9]{1,3}$ ]] && (( cols < 66 )); then
        UI_COLS=$((cols - 2))
        if (( UI_COLS < 20 )); then UI_COLS=20; fi
    fi
    if [[ -n "${TERM:-}" && "$TERM" != dumb && ! ${NO_COLOR+x} ]]; then
        UI_COLOR=1
    fi
}

# LC_ALL=C 用于稳定解析包管理器输出。按 UTF-8 字节分组，避免切断中文字符。
# 仅终端在窄屏时折行，重定向和日志保留完整一行。
ui_text() {
    local msg="$1" indent="$2" width=$((UI_COLS + 2 - $2))
    if [[ ! -t 1 ]] || (( ${#msg} <= width )); then
        printf '%s\n' "$msg"
        return
    fi
    awk -v width="$width" -v pad="$indent" '
        function flush(  i) {
            if (buf == "") return
            if (used && used+size>width) {printf "\n%*s",pad,""; used=0}
            for (i=1; i<=length(buf); i++) {
                if (used>=width) {printf "\n%*s",pad,""; used=0}
                printf "%s",substr(buf,i,1)
                used++
            }
            buf=""; size=0
        }
        {
            for(i=1;i<=length($0);i+=n) {
                c=substr($0,i,1)
                n=(c<"\200"?1:(c<"\340"?2:(c<"\360"?3:4)))
                if (n==1 && c!=" ") {buf=buf c; size++; continue}
                flush()
                if (c==" " && (!used || used>=width)) continue
                w=(n>=3?2:1)
                if (used+w>width) {printf "\n%*s",pad,""; used=0}
                printf "%s",substr($0,i,n)
                used+=w
            }
            flush(); print ""; used=0
        }
    ' <<< "$msg"
}

ui_paint() {
    if (( UI_COLOR )) && [[ -t 1 ]]; then
        printf '\033[%sm%s\033[0m' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}

ui_rule() {
    local rule
    printf -v rule '%*s' "$UI_COLS" ''
    printf '  '
    ui_paint '2' "${rule// /-}"
    printf '\n'
}

# 帮助菜单分区标题保持原有层级与样式。
ui_section() {
    printf '\n  '
    ui_paint '1' "$1"
    printf '\n'
}

ui_title() {
    if (( UI_HELP_MODE )); then
        printf '\n  '
        ui_paint '1;36' "$1"
        if [[ -n "${2:-}" ]]; then printf '  %s' "$2"; fi
        printf '\n'
        ui_rule
        return
    fi
    printf '\n  '
    ui_paint '1;36' "$1"
    if [[ -n "${2:-}" ]]; then
        printf '  '
        ui_paint '2' "$2"
    fi
    printf '\n'
    ui_rule
}

# 帮助菜单保持原有样式；执行过程使用统一的步骤标题。
ui_step() {
    if [[ -n "$LOG_FILE" ]]; then log_message "[$1/5] $2"; fi
    printf '\n  '
    ui_paint '1;36' "[$1/5]"
    printf '  '
    ui_paint '1' "$2"
    printf '\n'
}

# 第一列固定对齐；执行输出的标签使用次要色，状态值按语义着色。
ui_field() {
    local label="$1" value="$2" color="${3:-0}" ascii gap
    if (( UI_HELP_MODE )); then
        ascii="${label//[![:ascii:]]/}"
        gap=$((16 - ${#ascii} - (${#label} - ${#ascii}) * 2 / 3))
        if (( gap < 1 )); then gap=1; fi
        if (( UI_COLS < 36 && ${#value} > UI_COLS - 16 )); then
            printf '  %s\n    ' "$label"
            ui_text "$value" 4
            return 0
        fi
        printf '  %s%*s' "$label" "$gap" ''
        if [[ "$color" != 0 ]] && (( ${#value} <= UI_COLS - 16 )); then
            ui_paint "$color" "$value"
            printf '\n'
        else
            ui_text "$value" 18
        fi
        return 0
    fi
    ascii="${label//[![:ascii:]]/}"
    gap=$((20 - ${#ascii} - (${#label} - ${#ascii}) * 2 / 3))
    (( gap >= 2 )) || gap=2
    printf '  '
    printf '%s%*s' "$label" "$gap" ''
    if [[ "$color" != 0 ]] && (( ${#value} <= UI_COLS - 20 )); then
        ui_paint "$color" "$value"
        printf '\n'
    else
        ui_text "$value" 22
    fi
}

ui_line() {
    if [[ -n "$LOG_FILE" ]]; then
        printf '[%s] %s\n' "$2" "$3" >> "$LOG_FILE" || :
    fi
    printf '  '
    ui_paint "$1" "[$2]"
    printf '  '
    ui_text "$3" 10
}

# 执行输出状态词与颜色一一对应，避免同义状态混用。
info()      { ui_line 36 信息 "$*"; }
# Buildx 在子进程中运行，升级计划也要在写入前显示。
plan_notice() {
    if (( OPTIONAL )); then info "$@" >&4; else info "$@"; fi
}
ok()        { ui_line '1;32' 成功 "$*"; }
installed() { ui_line '32' 就绪 "$*"; }
missing()   { ui_line 33 缺少 "$*"; }
err()       { ui_line '1;31' 错误 "$*" >&2; }
warn() {
    WARNING_COUNT=$((WARNING_COUNT + 1))
    ui_line '1;33' 警告 "$*" >&2
}
# 补装 Buildx 时由主进程显示并统计写回软件源的警告，避免详细模式重复输出。
warn_repo_write() {
    if (( OPTIONAL )); then
        printf '%s\n' "$*" >> "$WORK_DIR/buildx-repo-warnings" ||
            die "无法记录 Buildx 软件源警告。"
    else
        warn "$@"
    fi
}
die() {
    err "$*"
    exit 1
}
record_failure() {
    ERROR_COUNT=$((ERROR_COUNT + 1))
    err "$*"
}
# shellcheck disable=SC2329  # ERR 信号处理函数
on_error() {
    err "执行异常（状态码 $1，第 $2 行，函数 $3）。"
    exit 1
}

log_message() {
    [[ -n "$LOG_FILE" ]] || return 0
    printf '[%s] %s\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" \
        "$*" >> "$LOG_FILE"
}

# 保留原始输出供包管理器诊断逻辑使用，只在向终端显示时过滤凭据。
redact_log() {
    sed -E 's#([a-z][a-z0-9+.-]*://)[^/[:space:]]+@#\1***@#gI
            s#(https?://[^?[:space:]]*)\?[^[:space:]]+#\1?[hidden]#gI
            s#((proxy-)?authorization:[[:space:]]*).*#\1[hidden]#I
            s#((password|passwd|token|api[_-]?key|secret)[[:space:]]*[:=][[:space:]]*)[^[:space:]]+#\1[hidden]#gI'
}

show_error_log() {
    local file="$1"
    [[ -s "$file" ]] || return 0
    printf '\n' >&2
    tail -n 25 "$file" | redact_log |
        sed 's/^/          /' >&2
    printf '\n' >&2
}

run_logged() {
    local description="$1"
    shift
    local output
    local rc=0
    output="$(mktemp "$WORK_DIR/output.XXXXXXXX")" ||
        die "无法创建命令输出文件。"
    log_message "$description"
    "$@" > "$output" 2>&1 || rc=$?
    cat "$output" >> "$LOG_FILE" ||
        die "无法写入详细运行日志。"
    if (( VERBOSE )); then
        redact_log < "$output"
    elif (( rc != 0 )); then
        show_error_log "$output"
    fi
    rm -f -- "$output"
    return "$rc"
}

# ── 基础函数 ──────────────────────────────────

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

is_systemd() {
    [[ -d /run/systemd/system ]] &&
        command_exists systemctl
}

validate_root_dir() {
    local dir="$1"
    local owner mode
    [[ -d "$dir" && ! -L "$dir" ]] ||
        die "目录不存在或为符号链接（$dir）"
    owner="$(stat -c '%u' -- "$dir")" ||
        die "无法检查目录所有者（$dir）"
    mode="$(stat -c '%a' -- "$dir")" ||
        die "无法检查目录权限（$dir）"
    [[ "$owner" == "0" &&
       "$mode" =~ ^[0-7]{3,4}$ ]] ||
        die "目录权限或所有者异常（$dir）"
    (( (8#$mode & 0022) == 0 )) ||
        die "目录允许非 root 用户写入（$dir）"
}

validate_root_file() {
    local file="$1"
    local owner mode
    [[ -f "$file" && ! -L "$file" ]] ||
        die "文件不是普通文件（$file）"
    owner="$(stat -c '%u' -- "$file")" ||
        die "无法检查文件所有者（$file）"
    mode="$(stat -c '%a' -- "$file")" ||
        die "无法检查文件权限（$file）"
    [[ "$owner" == "0" &&
       "$mode" =~ ^[0-7]{3,4}$ ]] ||
        die "文件权限或所有者异常（$file）"
    (( (8#$mode & 0022) == 0 )) ||
        die "文件允许非 root 用户写入（$file）"
}

# shellcheck disable=SC2329  # EXIT 信号处理函数
cleanup() {
    local rc=$?
    local tmp choice
    trap - ERR EXIT
    trap '' INT TERM HUP
    set +e

    # 失败时允许用户在退出前查看完整日志；成功时不询问，直接删除。
    if (( rc != 0 && rc < 128 )) && [[ -n "$LOG_FILE" && -f "$LOG_FILE" && -t 0 && -t 1 ]]; then
        printf '\n'
        if (( !RESULT_SHOWN )); then
            ui_rule
            ui_title "执行未完成"
            ui_line '1;31' 错误 "本次执行未成功完成。"
            printf '\n'
        fi
        while :; do
            printf '  '
            ui_paint '1;36' '[1]'
            printf '  查看详细日志\n  '
            ui_paint '1;36' '[0]'
            printf '  退出并清理临时文件\n\n  请选择 [1] > '
            if ! IFS= read -r choice; then
                choice=0
            fi
            # 默认选项为 1：直接回车查看详细日志。
            [[ -n "$choice" ]] || choice=1
            case "$choice" in
                1)
                    printf '\n'
                    ui_title "详细执行日志"
                    if [[ -s "$LOG_FILE" ]]; then
                        redact_log < "$LOG_FILE" | sed 's/^/  /'
                    else
                        ui_line 33 信息 "详细日志为空。"
                    fi
                    printf '\n'
                    ui_line 36 信息 "日志查看完毕，退出时将自动删除。"
                    break
                    ;;
                0)
                    break
                    ;;
                *)
                    ui_line '1;33' 警告 "输入无效，请输入 1 或 0。"
                    printf '\n'
                    ;;
            esac
        done
    fi

    for tmp in "$APT_GUARD_DIR" "$APT_TEMP_DIR" "$WORK_DIR"; do
        if [[ -n "$tmp" && -d "$tmp" && ! -L "$tmp" ]]; then
            rm -rf --one-file-system -- "$tmp" || {
                printf '错误：临时目录清理失败（%s）\n' "$tmp" >&2
                if (( rc < 128 )); then rc=1; fi
            }
        fi
    done
    exit "$rc"
}

show_help() {
    local filename="${0##*/}"
    UI_HELP_MODE=1
    ui_title "系统依赖检查与安装" "v$SCRIPT_VERSION"
    ui_section "用法"
    ui_field '仅检查' "bash $filename --check"
    ui_field '检查并补装' "sudo bash $filename [选项]"
    ui_section "选项"
    ui_field '-c, --check' '仅检查，不安装软件或启动服务'
    ui_field '-v, --verbose' '显示命令及底层执行输出（退出时仍自动删除日志）'
    ui_field '    --archive' '本次运行临时使用 Debian / Ubuntu 官方归档备用源'
    ui_field '-h, --help' '显示帮助'
    ui_field '-V, --version' '显示版本'
    ui_section "系统与架构"
    ui_field 'Debian / Ubuntu' 'amd64 / arm64 / armhf / ppc64el / s390x'
    ui_field 'CentOS / Stream' 'x86_64 / aarch64 / ppc64le / s390x'
    ui_section "依赖与安装条件"
    ui_field '基础依赖' 'ca-certificates、curl、git、python3'
    ui_field '依赖升级' '只允许补装所必需的同发行版依赖升级，执行前列出版本变化'
    ui_field '保护措施' '拒绝删除、降级、替换、改动锁定包及升级现有容器和系统核心组件'
    ui_field '风险提示' '依赖更新可能触发服务重启。安装失败时不会自动回滚。'
    ui_field '容器环境' 'Docker Engine、Compose 2 及以上版本'
    ui_field '推荐插件' 'Buildx'
    ui_field '新装引擎' '需要 systemd 和对应版本、架构的签名包'
    ui_field '服务管理' '按需启动 Docker，仅新装时启用开机启动'
    ui_field 'CentOS 7 / 8' '临时使用 Vault 源，归档包可能缺少安全更新'
    ui_field '版本限制' '按版本和架构查包，缺少签名包时停止自动安装'
    ui_section "环境变量"
    ui_field 'NO_COLOR' '设置后关闭颜色'
    ui_field '详细日志' 'INSTALL_DEPS_VERBOSE=1'
    ui_field 'Debian 11 归档' '兼容 DEBIAN11_ARCHIVE=1'
    ui_section "退出码"
    ui_field '0 / 1 / 2' '必需项通过 / 执行失败 / 仅检查时未通过'
    printf '\n'
}

parse_args() {
    while (( $# )); do
        case "$1" in
            -c|--check) CHECK_ONLY=1 ;;
            -v|--verbose) VERBOSE=1 ;;
            --archive) ARCHIVE=1 ;;
            -h|--help) show_help; exit 0 ;;
            -V|--version) printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"; exit 0 ;;
            *) die "未知参数 $1，请用 --help 查看用法。" ;;
        esac
        shift
    done
    [[ "$VERBOSE" == 0 || "$VERBOSE" == 1 ]] ||
        die "INSTALL_DEPS_VERBOSE 只能设置为 0 或 1。"
    [[ "${DEBIAN11_ARCHIVE:-0}" == 0 || "${DEBIAN11_ARCHIVE:-0}" == 1 ]] ||
        die "DEBIAN11_ARCHIVE 只能设置为 0 或 1。"
}

acquire_lock() {
    local runtime=/run
    if [[ ! -d "$runtime" ]]; then runtime=/var/run; fi
    validate_root_dir "$runtime"
    LOCK_FILE="$runtime/install-deps.lock"
    if [[ -L "$LOCK_FILE" || ( -e "$LOCK_FILE" && ! -f "$LOCK_FILE" ) ]]; then
        die "安装锁路径异常 $LOCK_FILE"
    fi
    if [[ -f "$LOCK_FILE" ]]; then
        validate_root_file "$LOCK_FILE"
        [[ "$(stat -c '%h' -- "$LOCK_FILE")" == 1 ]] ||
            die "安装锁存在异常硬链接。"
    fi
    if ! { exec 9>>"$LOCK_FILE"; } 2>/dev/null; then
        die "无法创建安装锁。"
    fi
    flock -w 120 9 || die "等待安装锁超时，请确认其他安装任务是否已结束。"
}

init_environment() {
    local required
    for required in awk grep sed chmod mktemp timeout cat mkdir rm tail date; do
        command_exists "$required" || die "缺少命令 $required。"
    done
    if (( !CHECK_ONLY )); then
        for required in stat flock cp basename sleep; do
            command_exists "$required" || die "缺少安装命令 $required。"
        done
        acquire_lock
    fi
    WORK_DIR="$(mktemp -d /var/tmp/install-deps.XXXXXXXX 2>/dev/null)" ||
        WORK_DIR="$(mktemp -d /tmp/install-deps.XXXXXXXX)" ||
        die "无法在 /var/tmp 或 /tmp 创建临时工作目录，请检查权限和剩余空间。"
    LOG_FILE="$(mktemp "$WORK_DIR/run.XXXXXXXX.log")" ||
        die "无法创建运行日志。"
    chmod 0700 "$WORK_DIR"
    chmod 0600 "$LOG_FILE"
    log_message "$SCRIPT_NAME v$SCRIPT_VERSION"
}

# ── 系统与架构识别 ──────────────────────────────────

# 只取识别所需字段，不把发行版文件当成脚本执行。
read_os_fields() {
    local file="$1" key value
    while IFS='=' read -r key value || [[ -n "$key" ]]; do
        value="${value%$'\r'}"
        case "$value" in
            \"*\") value="${value:1:${#value}-2}" ;;
            \'*\') value="${value:1:${#value}-2}" ;;
        esac
        case "$key" in
            ID|DISTRIB_ID) OS_ID="${value,,}" ;;
            VERSION_ID|DISTRIB_RELEASE) OS_VERSION="$value" ;;
            VERSION_CODENAME|DISTRIB_CODENAME) OS_CODENAME="$value" ;;
            UBUNTU_CODENAME) ubuntu_code="$value" ;;
            NAME) os_name="$value" ;;
            VARIANT_ID) variant_id="$value" ;;
            PRETTY_NAME|DISTRIB_DESCRIPTION) OS_PRETTY="$value" ;;
        esac
    done < "$file"
}

# 仅用来补齐旧镜像缺失的代号，并核对已知版本，不限制新版本。
release_codename() {
    local key="$OS_VERSION"
    if [[ "$OS_ID" == debian ]]; then
        key="$OS_MAJOR"
    elif [[ "$key" =~ ^([0-9]+\.[0-9]+)\. ]]; then
        key="${BASH_REMATCH[1]}"
    fi
    case "$OS_ID:$key" in
        debian:5) echo lenny ;;       debian:6) echo squeeze ;;
        debian:7) echo wheezy ;;      debian:8) echo jessie ;;
        debian:9) echo stretch ;;     debian:10) echo buster ;;
        debian:11) echo bullseye ;;   debian:12) echo bookworm ;;
        debian:13) echo trixie ;;     debian:14) echo forky ;;
        ubuntu:10.04) echo lucid ;;   ubuntu:10.10) echo maverick ;;
        ubuntu:11.04) echo natty ;;   ubuntu:11.10) echo oneiric ;;
        ubuntu:12.04) echo precise ;; ubuntu:12.10) echo quantal ;;
        ubuntu:13.04) echo raring ;;  ubuntu:13.10) echo saucy ;;
        ubuntu:14.04) echo trusty ;;  ubuntu:14.10) echo utopic ;;
        ubuntu:15.04) echo vivid ;;   ubuntu:15.10) echo wily ;;
        ubuntu:16.04) echo xenial ;;  ubuntu:16.10) echo yakkety ;;
        ubuntu:17.04) echo zesty ;;   ubuntu:17.10) echo artful ;;
        ubuntu:18.04) echo bionic ;;  ubuntu:18.10) echo cosmic ;;
        ubuntu:19.04) echo disco ;;   ubuntu:19.10) echo eoan ;;
        ubuntu:20.04) echo focal ;;   ubuntu:20.10) echo groovy ;;
        ubuntu:21.04) echo hirsute ;; ubuntu:21.10) echo impish ;;
        ubuntu:22.04) echo jammy ;;   ubuntu:22.10) echo kinetic ;;
        ubuntu:23.04) echo lunar ;;   ubuntu:23.10) echo mantic ;;
        ubuntu:24.04) echo noble ;;   ubuntu:24.10) echo oracular ;;
        ubuntu:25.04) echo plucky ;;  ubuntu:25.10) echo questing ;;
        ubuntu:26.04) echo resolute ;; ubuntu:26.10) echo stonking ;;
        *)
            if [[ -n "$key" && -r "/usr/share/distro-info/$OS_ID.csv" ]]; then
                awk -F, -v key="$key" '
                    NR > 1 {sub(/ LTS$/, "", $1)}
                    $1==key && $3 ~ /^[a-z][a-z0-9-]*$/ {print $3; exit}
                ' "/usr/share/distro-info/$OS_ID.csv"
            fi
            ;;
    esac
}

detect_os() {
    local required known release_text="" file ubuntu_code="" os_name="" variant_id=""
    OS_ID="" OS_VERSION="" OS_CODENAME="" OS_PRETTY="" RPM_USE_VAULT=0
    for file in /etc/os-release /usr/lib/os-release /etc/lsb-release; do
        [[ -r "$file" ]] || continue
        read_os_fields "$file"
        [[ -z "$OS_ID" ]] || break
    done
    for file in /etc/centos-release /etc/redhat-release; do
        if [[ -r "$file" ]]; then
            release_text="$(<"$file")"
            break
        fi
    done
    if [[ -z "$OS_ID" && "$release_text" == CentOS* ]]; then
        OS_ID=centos
    elif [[ -z "$OS_ID" && -r /etc/debian_version && -z "$release_text" ]]; then
        OS_ID=debian
    fi
    if [[ "$OS_ID" == debian && -z "$OS_VERSION" && -r /etc/debian_version ]]; then
        file="$(</etc/debian_version)"
        if [[ "$file" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
            OS_VERSION="$file"
        elif [[ -z "$OS_CODENAME" && "$file" =~ ^([a-z]+)\/sid$ ]]; then
            OS_CODENAME="${BASH_REMATCH[1]}"
        fi
    elif [[ "$OS_ID" == ubuntu ]]; then
        OS_CODENAME="${OS_CODENAME:-$ubuntu_code}"
    elif [[ "$OS_ID" == centos && "$release_text" == CentOS* ]]; then
        OS_PRETTY="${OS_PRETTY:-$release_text}"
        if [[ -z "$OS_VERSION" && "$release_text" =~ release[[:space:]]+([0-9.]+) ]]; then
            OS_VERSION="${BASH_REMATCH[1]}"
        fi
    fi
    OS_MAJOR="${OS_VERSION%%.*}"
    OS_PRETTY="${OS_PRETTY:-${os_name:-${OS_ID:-未知系统}} ${OS_VERSION:-$OS_CODENAME}}"
    [[ "$OS_PRETTY" != *[[:cntrl:]]* ]] || die "系统名称含有异常字符。"
    [[ -z "$OS_VERSION" || "$OS_VERSION" =~ ^[1-9][0-9]*(\.[0-9]+)*$ ]] ||
        die "无法确认系统版本号，请检查 os-release。"
    case "$OS_ID" in
        debian|ubuntu)
            OS_FAMILY=deb
            OS_VARIANT="$OS_ID"
            PKG_MANAGER=APT
            known="$(release_codename)"
            OS_CODENAME="${OS_CODENAME:-$known}"
            if [[ -n "$known" && "$known" != "$OS_CODENAME" ]]; then
                die "系统版本 $OS_VERSION 与代号 $OS_CODENAME 不匹配，应为 $known。"
            fi
            [[ -z "$OS_CODENAME" || "$OS_CODENAME" =~ ^[a-z][a-z0-9-]*$ ]] ||
                die "发行代号格式异常，请检查 os-release。"
            if [[ "$OS_ID:$OS_MAJOR" == debian:11 && "${DEBIAN11_ARCHIVE:-0}" == 1 ]]; then
                ARCHIVE=1
            fi
            for required in dpkg dpkg-query apt-get; do
                command_exists "$required" || die "缺少包管理命令 $required。"
            done
            ARCH="$(dpkg --print-architecture)" || die "无法识别 dpkg 架构。"
            case "$ARCH" in
                amd64|arm64|armhf|ppc64el|s390x) ;;
                *) die "Debian / Ubuntu 暂不支持架构 $ARCH。" ;;
            esac
            ;;
        centos)
            OS_FAMILY=rpm
            [[ -n "$OS_MAJOR" ]] || die "无法确认 CentOS 主版本。"
            if [[ "$os_name $OS_PRETTY $release_text" == *Stream* || "$variant_id" == stream ]]; then
                OS_VARIANT=centos-stream
            else
                OS_VARIANT=centos-linux
            fi
            if (( OS_MAJOR <= 7 )); then PKG_MANAGER=YUM; else PKG_MANAGER=DNF; fi
            if [[ "$OS_MAJOR" == 7 || "$OS_MAJOR" == 8 ]]; then RPM_USE_VAULT=1; fi
            command_exists rpm || die "缺少 rpm 命令。"
            command_exists sort || die "缺少 sort 命令。"
            ARCH="$(rpm --eval '%{_arch}')" || die "无法识别 RPM 架构。"
            case "$ARCH" in
                x86_64|aarch64|ppc64le|s390x) ;;
                *) die "CentOS 暂不支持架构 $ARCH。" ;;
            esac
            if (( ARCHIVE && !CHECK_ONLY )); then
                die "--archive 用于 Debian 和 Ubuntu，CentOS 会自动选择软件源。"
            fi
            ;;
        *) die "无法识别为 Debian、Ubuntu 或 CentOS（$OS_PRETTY）。" ;;
    esac
}

# ── 软件包状态与依赖检查 ──────────────────────────────────

deb_pkg_installed() {
    local package="$1"
    local status rc
    if status="$(
        dpkg-query -W \
            -f='${Status} ${Architecture}\n' \
            "$package" 2>/dev/null
    )"; then
        [[ -n "$status" ]] ||
            die "无法确认 $package 的安装状态。"
        # 检查基础依赖时只接受本机架构或 all。排查已有运行时冲突时保留所有架构。
        awk -v native="${2:-}" '
            ($1=="hold" || $1=="install") && $2=="ok" && $3=="installed" &&
            (native=="" || $4==native || $4=="all") {found=1}
            END {exit !found}
        ' <<< "$status"
    else
        rc=$?
        (( rc == 1 )) ||
            die "dpkg-query 无法查询 $package。"
        return 1
    fi
}

rpm_pkg_installed() {
    local package="$1"
    local result rc
    if result="$(
        rpm -q --qf '%{NAME} %{ARCH}\n' "$package" 2>&1
    )"; then
        local name arch found=0
        while read -r name arch; do
            [[ "$name" == "$package" && -n "$arch" ]] || continue
            found=1
            if [[ -z "${2:-}" || "$arch" == "$2" || "$arch" == noarch ]]; then return 0; fi
        done <<< "$result"
        (( found )) || die "RPM 返回的 $package 状态异常。"
        return 1
    else
        rc=$?
        if (( rc == 1 )) &&
            [[ "$result" == "package $package is not installed" ]]; then
            return 1
        fi
        log_message "$result"
        die "RPM 无法查询 $package。"
    fi
}

pkg_installed() {
    if [[ "$OS_FAMILY" == "deb" ]]; then
        deb_pkg_installed "$@"
    else
        rpm_pkg_installed "$@"
    fi
}

base_pkg_installed() {
    local package="$1"
    local path owner
    if pkg_installed "$package" "$ARCH"; then
        return 0
    fi
    if [[ "$OS_FAMILY" != "rpm" ]]; then
        return 1
    fi
    case "$package" in
        curl)
            if pkg_installed curl-minimal "$ARCH" &&
                command_exists curl; then
                return 0
            fi
            ;;
        git)
            if pkg_installed git-core "$ARCH" &&
                command_exists git; then
                return 0
            fi
            ;;
        python3)
            if [[ "$OS_MAJOR" == 8 ]] && pkg_installed python36 "$ARCH" && command_exists python3; then
                return 0
            fi
            if command_exists python3; then
                path="$(command -v python3)"
                if owner="$(
                    rpm -qf --qf '%{NAME} %{ARCH}\n' "$path" 2>/dev/null
                )"; then
                    if grep -Eq "^python3([.0-9-][^ ]*)? ($ARCH|noarch)$" <<< "$owner"; then
                        return 0
                    fi
                fi
            fi
            ;;
    esac
    return 1
}

base_command_valid() {
    local package="$1"
    case "$package" in
        ca-certificates)
            if [[ "$OS_FAMILY" == deb ]]; then
                [[ -r /etc/ssl/certs/ca-certificates.crt && -s /etc/ssl/certs/ca-certificates.crt ]]
            else
                [[ -r /etc/pki/tls/certs/ca-bundle.crt && -s /etc/pki/tls/certs/ca-bundle.crt ]]
            fi
            ;;
        curl)
            timeout -k 2 10 curl -q --version >/dev/null 2>&1
            ;;
        git)
            timeout -k 2 10 git --version >/dev/null 2>&1
            ;;
        python3)
            timeout -k 2 10 python3 -Es -c \
                'import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)' \
                >/dev/null 2>&1
            ;;
        *)
            return 1
            ;;
    esac
}

# ── APT 数据库检查 ──────────────────────────────────

apt_get() {
    DEBIAN_FRONTEND=noninteractive \
    NEEDRESTART_MODE=l \
    APT_LISTCHANGES_FRONTEND=none \
        apt-get "${APT_OPTIONS[@]}" "$@"
}

apt_cache() {
    apt-cache "${APT_OPTIONS[@]}" "$@"
}

# 老版 mawk 不识别 POSIX 空白字符类，AWK 解析行内字段时显式列出空格、制表符和回车。
check_dpkg_state() {
    local output
    if ! output="$(dpkg --audit 2>&1)"; then
        log_message "$output"
        return 1
    fi
    if [[ -n "$output" ]]; then
        printf '%s\n' "$output" >> "$LOG_FILE"
        if awk '
            /^[ \t\r]*$/ { next }
            /^dpkg: warning: parsing file .*status[^/]*([, ]|$)/ {
                warning=1
                in_warning=1
                next
            }
            in_warning && /^[ \t\r]+/ {
                next
            }
            {
                unknown=1
            }
            END {
                exit !(warning && !unknown)
            }
        ' <<< "$output"; then
            warn "dpkg 报告数据库解析警告，请适时检查。"
        else
            if (( VERBOSE )); then
                printf '%s\n' "$output" >&2
            fi
            return 1
        fi
    fi
    # 仅核查已安装包。无效或过期的第三方源不应阻止本地检查。
    # APT 1.0 会将连续的空配置值误读为操作名。指定私有缓存文件，避免写系统缓存。
    local opts=(-o "Dir::Etc::sourcelist=$WORK_DIR/empty.list"
        -o Dir::Etc::sourceparts=- -o "Dir::Cache::pkgcache=$WORK_DIR/check-pkg.bin"
        -o "Dir::Cache::srcpkgcache=$WORK_DIR/check-src.bin")
    : > "$WORK_DIR/empty.list" || return 1
    if (( CHECK_ONLY )); then opts+=(-o Debug::NoLocking=true); fi
    run_logged "APT 依赖关系检查" apt_get "${opts[@]}" check </dev/null
}

check_rpm_database() {
    local errors="$WORK_DIR/rpm-query.err" rc=0
    rpm -qa --qf '%{NAME}\n' > "$WORK_DIR/rpm-packages" 2> "$errors" || rc=$?
    cat "$errors" >> "$LOG_FILE" || return 1
    # 某些 RPM 会跳过损坏的头部，仍输出其余包并正常返回。普通 warning 不拦截。
    if (( rc != 0 )) || grep -Eiq '^[[:space:]]*(rpm:[[:space:]]*)?error:' "$errors"; then
        show_error_log "$errors"
        return 1
    fi
    [[ -s "$WORK_DIR/rpm-packages" ]]
}

rpm_audit_snapshot() (
    local destination="$1"
    local raw="" normalized=""
    local rc=0
    trap 'rm -f -- "${raw:-}" "${normalized:-}"' EXIT
    raw="$(mktemp "$WORK_DIR/rpm-audit.XXXXXXXX")" ||
        return 1
    normalized="$(mktemp "$WORK_DIR/rpm-normalized.XXXXXXXX")" || {
        rm -f -- "$raw"
        return 1
    }
    local cache_opt=("--setopt=cachedir=$WORK_DIR/rpm-audit-cache" --setopt=exit_on_lock=1)
    if [[ "$PKG_MANAGER" == "YUM" ]]; then
        yum \
            -q \
            --setopt="logfile=$WORK_DIR/yum.log" \
            "${cache_opt[@]}" --noplugins \
            --disablerepo='*' \
            check > "$raw" 2>&1 || rc=$?
    else
        dnf \
            -q \
            --setopt="logdir=$WORK_DIR" \
            "${cache_opt[@]}" --noplugins \
            --disablerepo='*' \
            check > "$raw" 2>&1 || rc=$?
    fi
    cat "$raw" >> "$LOG_FILE" || return 1
    if (( VERBOSE )); then
        redact_log < "$raw"
    fi
    # 保留诊断记录，不针对特定 VPS 或内核过滤异常。
    # 正常汇总、表头及空行不参与安装前后的对比。
    awk '
        /^[ \t\r]*$/ {
            next
        }
        /^\*\* Found [0-9]+ pre-existing rpmdb problem/ {
            next
        }
        /^Error: Check discovered [0-9]+ problem/ {
            next
        }
        /^Check discovered [0-9]+ problem/ {
            next
        }
        /^Error: check / {
            next
        }
        /^Error: check$/ {
            next
        }
        /^Loaded plugins:/ {
            next
        }
        {
            sub(/^[ \t\r]+/, "")
            sub(/[ \t\r]+$/, "")
            print
        }
    ' "$raw" > "$normalized" || return 1
    # 明确的数据库、程序、驱动或配置错误不能当作历史警告。
    if grep -Eiq \
        'Traceback|rpmdb.*failed|database disk image is malformed|cannot open Packages|cannot open.*database|failed to load|no such option|unknown argument|command not found|segmentation fault|permission denied|input/output error' \
        "$raw"; then
        if (( !VERBOSE )); then
            show_error_log "$raw"
        fi
        return 1
    fi
    if (( rc != 0 )); then
        (( rc == 1 )) || return 1
        [[ -s "$normalized" ]] || return 1
        # 在检查失败时，只认可已识别的软件包一致性诊断。
        # 遇到未知程序错误拒绝继续自动安装。
        awk '
            tolower($0) !~ /duplicate|missing requires|missing requirement|installed conflicts?|conflicts with|obsoletes|is obsoleted by|nothing provides|requires .*but none|missing provides|provides .* but it cannot be found/ {
                exit 1
            }
        ' "$normalized" || return 1
    fi
    sort -u "$normalized" > "$destination" ||
        return 1
    return 0
)

initial_rpm_audit() {
    local snapshot="$WORK_DIR/rpm-audit.initial"
    if rpm_audit_snapshot "$snapshot"; then
        RPM_AUDIT_AVAILABLE=1
        RPM_AUDIT_COUNT="$(
            awk 'END {print NR+0}' "$snapshot"
        )"
        if (( RPM_AUDIT_COUNT > 0 )); then
            RPM_AUDIT_STATUS="已有 $RPM_AUDIT_COUNT 条诊断记录"
            warn "系统存在 $RPM_AUDIT_COUNT 条已有的软件包诊断记录，本次不做修复。"
        else
            RPM_AUDIT_STATUS="未发现异常"
        fi
    else
        RPM_AUDIT_AVAILABLE=0
        RPM_AUDIT_STATUS="无法完整检查"
        warn "未能核实 RPM 依赖关系，无法安全补装软件。"
    fi
}

compare_rpm_audit() {
    local before="$1"
    local after="$2"
    local added="$WORK_DIR/rpm-audit.added"
    comm -13 "$before" "$after" > "$added" ||
        die "无法对比 RPM 安装前后的依赖状态。"
    if [[ -s "$added" ]]; then
        cat "$added" >> "$LOG_FILE"
        show_error_log "$added"
        die "安装后检测到新增的软件包诊断记录，已停止后续操作。"
    fi
}

# ── APT 临时软件源 ──────────────────────────────────

write_apt_archive() {
    local base suite security keyring opts
    suite="$OS_CODENAME"
    [[ -n "$suite" ]] || die "缺少可靠的发行代号，无法选择归档源。"
    keyring="/usr/share/keyrings/${OS_ID}-archive-keyring.gpg"
    if [[ ! -s "$keyring" && -s "${keyring%.gpg}.pgp" ]]; then keyring="${keyring%.gpg}.pgp"; fi
    [[ -s "$keyring" ]] || die "缺少 $OS_ID 的官方归档密钥环。"
    opts="arch=$ARCH signed-by=$keyring check-valid-until=no"
    if [[ "$OS_ID" == debian ]]; then
        [[ -n "$OS_MAJOR" ]] || die "无法确定 Debian 归档版本。"
        base=http://archive.debian.org
        if (( OS_MAJOR >= 11 )); then security="$suite-security"; else security="$suite/updates"; fi
        printf 'deb [%s] %s/debian %s main\ndeb [%s] %s/debian-security %s main\n' \
            "$opts" "$base" "$suite" "$opts" "$base" "$security" > "$APT_TEMP_DIR/sources.list"
        SOURCE_MODE="Debian 官方归档"
    else
        base=http://old-releases.ubuntu.com/ubuntu
        for security in "$suite" "$suite-updates" "$suite-security"; do
            printf 'deb [%s] %s %s main universe\n' "$opts" "$base" "$security"
        done > "$APT_TEMP_DIR/sources.list"
        SOURCE_MODE="Ubuntu 官方归档"
    fi
    warn "本次使用 $SOURCE_MODE，保留签名校验，仅归档条目忽略索引有效期。"
}

check_apt_sources() {
    local file
    for file in "$APT_TEMP_DIR/sources.list" "$APT_TEMP_DIR/sources.list.d/"*.list \
        "$APT_TEMP_DIR/sources.list.d/"*.sources; do
        [[ -f "$file" ]] || continue
        if ! awk -v format="${file##*.}" '
            function flush() {
                if (unsafe && !disabled) bad=1
                unsafe=disabled=0
                field=""
            }
            format=="sources" && /^[ \t\r]*$/ {flush(); next}
            {
                sub(/#.*/, "")
                line=tolower($0)
                if (format=="sources") {
                    if (line ~ /^[^ \t\r]/) {
                        field=line
                        sub(/:.*/,":",field)
                    } else if (line ~ /^[ \t\r]+/) line=field line
                    if (line ~ /^enabled:[ \t\r]*(no|false|off|0)[ \t\r]*$/) disabled=1
                } else if (line !~ /^[ \t\r]*deb(-src)?[ \t\r]+\[/) next
                if (line ~ /(^|[ \t\r\[])(trusted|allow-insecure|allow-weak|allow-downgrade-to-insecure)[ \t\r]*[:=][ \t\r]*(1|yes|true|on|enable|with)([ \t\r\]]|$)/)
                    unsafe=1
            }
            END {flush(); exit (bad ? 1 : 0)}
        ' "$file"; then
            die "请检查 ${file##*/} 是否可读，或含有绕过签名验证的设置。"
        fi
    done
}

prepare_apt() {
    local file name
    (( !APT_READY )) || return 0
    (( !CHECK_ONLY )) || die "仅检查模式不启用安装仓库。"
    for name in apt-cache id chown; do
        command_exists "$name" || die "缺少 APT 所需的命令 $name。"
    done
    APT_VERSION="$(dpkg-query -W -f='${Version}' "apt:$ARCH" 2>>"$LOG_FILE")" ||
        die "无法读取 APT 版本。"
    dpkg --compare-versions "$APT_VERSION" ge 1.1 ||
        die "APT $APT_VERSION 缺少所需的仓库签名隔离功能，可使用 --check 检查现有依赖。"
    APT_TEMP_DIR="$(mktemp -d "${WORK_DIR%/*}/install-deps-apt.XXXXXXXX")" ||
        die "无法创建 APT 临时目录。"
    mkdir -p "$APT_TEMP_DIR/lists/partial" "$APT_TEMP_DIR/archives/partial" \
        "$APT_TEMP_DIR/sources.list.d" "$APT_TEMP_DIR/keyrings"
    chmod 0755 "$APT_TEMP_DIR" "$APT_TEMP_DIR/lists" "$APT_TEMP_DIR/archives" \
        "$APT_TEMP_DIR/sources.list.d" "$APT_TEMP_DIR/keyrings"
    id _apt >/dev/null 2>&1 || die "系统缺少 APT 沙箱用户 _apt。"
    chown _apt:root "$APT_TEMP_DIR/lists/partial" "$APT_TEMP_DIR/archives/partial"
    chmod 0700 "$APT_TEMP_DIR/lists/partial" "$APT_TEMP_DIR/archives/partial"
    (umask 077; : > "$APT_TEMP_DIR/sources.list")
    if (( ARCHIVE )); then
        write_apt_archive
    else
        if [[ -e /etc/apt/sources.list ]]; then
            validate_root_file /etc/apt/sources.list
            cp -- /etc/apt/sources.list "$APT_TEMP_DIR/sources.list"
        fi
        if [[ -d /etc/apt/sources.list.d ]]; then
            validate_root_dir /etc/apt/sources.list.d
            for file in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
                [[ -e "$file" ]] || continue
                validate_root_file "$file"
                name="${file##*/}"
                (umask 077; cp -- "$file" "$APT_TEMP_DIR/sources.list.d/$name") ||
                    die "无法读取软件源文件 $file。"
            done
        fi
        SOURCE_MODE="系统 APT 源"
    fi
    chmod 0600 "$APT_TEMP_DIR/sources.list"

    APT_OPTIONS=(
        "${APT_BASE_OPTIONS[@]}"
        -o "Dir::Etc::sourcelist=$APT_TEMP_DIR/sources.list"
        -o "Dir::Etc::sourceparts=$APT_TEMP_DIR/sources.list.d"
        -o "Dir::State::lists=$APT_TEMP_DIR/lists"
        -o "Dir::Cache::archives=$APT_TEMP_DIR/archives"
        -o "Dir::Cache::pkgcache=$APT_TEMP_DIR/pkgcache.bin"
        -o "Dir::Cache::srcpkgcache=$APT_TEMP_DIR/srcpkgcache.bin"
    )
    remove_temporary_docker_entries
    check_apt_sources
    APT_READY=1
}

apt_update() {
    local output rc attempt saved
    prepare_apt
    (( !APT_UPDATED )) || return 0

    for attempt in 1 2; do
        output="$(mktemp "$WORK_DIR/apt-update.XXXXXXXX")" ||
            die "无法创建 APT 输出文件。"
        info "正在刷新本次运行的临时软件包索引…"
        rc=0
        apt_get \
            -o APT::Update::Error-Mode=any \
            update > "$output" 2>&1 || rc=$?
        cat "$output" >> "$LOG_FILE"
        if (( VERBOSE )); then redact_log < "$output"; fi
        # 子进程被信号终止时保留退出码，不能依据中断前的 404 继续换源。
        if (( rc >= 128 )); then exit "$rc"; fi

        if (( rc == 0 )) &&
            ! grep -Eq '^(Err:|E:|Error:|(W|Warning):[[:space:]]+(Failed to fetch|Some index files failed))' "$output"; then
            rm -f -- "$output"
            APT_UPDATED=1
            ok "临时索引已更新，系统 APT 索引保持不变。"
            if (( APT_DEBIAN11_ARCHIVE_PENDING )); then
                APT_DEBIAN11_ARCHIVE_PENDING=0
                persist_debian11_archive_sources || :
                APT_DEBIAN11_ARCHIVE_TARGETS=""
            fi
            return 0
        fi

        if (( attempt == 1 )) &&
            apt_404_urls "$output" >/dev/null; then
            saved="$WORK_DIR/apt-update.last"
            cp -- "$output" "$saved" ||
                die "无法保存 APT 索引 404 诊断信息。"
            rm -f -- "$output"
            warn "APT 索引更新遇到 HTTP 404，正在尝试官方备用源或重新刷新元数据。"
            apt_recover_404 "$saved"
            continue
        fi

        if (( !VERBOSE )); then show_error_log "$output"; fi
        if (( !ARCHIVE )) && apt_404_urls "$output" >/dev/null; then
            warn "若当前发行版已迁入官方归档，可用 --archive 重试。"
        fi
        apt_failure_hint "$output"
        die "软件包索引更新失败，请检查网络、软件源及签名。"
    done
}

# ── APT 安装计划与执行前核对 ──────────────────────────────────

# 统一解析模拟结果。每行依次为包名、架构、旧版本（新增为 -）、目标版本。
write_apt_plan() {
    awk -v native="$ARCH" '
        $1=="Remv" || $1=="Purg" {exit 1}
        $1=="Inst" {
            old="-"
            target=$3
            if ($3 ~ /^\[[0-9A-Za-z.+:~-]+\]$/) {
                old=substr($3,2,length($3)-2)
                if (old=="-") exit 1
                target=$4
            }
            if (target !~ /^\(.+/ || $0 !~ /\)([ \t\r]|$)/ || split($2,p,":")>2 ||
                p[1] !~ /^[a-z0-9][a-z0-9+.-]*$/ || names[p[1]]++) exit 1
            arch=(p[2] ? p[2] : native)
            if (arch!=native && arch!="all") exit 1
            if (match($0,/\[[a-z0-9-]+\]\)/)) {
                arch=substr($0,RSTART+1,RLENGTH-3)
                if (arch!=native && arch!="all") exit 1
                if (p[2] && p[2]!=arch) exit 1
            }
            version=substr(target,2)
            sub(/\)$/, "", version)
            if (version=="-" || version !~ /^[0-9A-Za-z.+:~-]+$/) exit 1
            print p[1],arch,old,version
            seen++
        }
        END {if (!seen) exit 1}
    ' <<< "$1"
}

# 保护已有应用、系统基础组件、远程管理、网络、引导和容器运行时。
# 这里只判断升级，首次安装 Docker、Compose 等仍走原安装渠道。
apt_protected_package() {
    case "$1" in
        docker*|moby-*|containerd*|runc|podman*|cri-o*|buildah*|lxc*|lxd*|kube*|\
        linux-*|kernel*|grub*|shim*|initramfs*|dracut*|u-boot*|efibootmgr|firmware-*|\
        systemd*|libsystemd*|init|sysvinit*|udev|libudev*|dbus*|libdbus*|\
        apt|apt-*|libapt-*|dpkg*|base-files|base-passwd|debian-archive-keyring|ubuntu-keyring|\
        libc6*|libc-bin|libc-dev-bin|libgcc*|libstdc++*|libcrypt1|libpam*|libnss*|\
        openssh*|ssh|sudo*|login|passwd|bash|dash|coreutils|util-linux*|mount|\
        network-manager*|netplan*|ifupdown*|iproute2|iptables*|nftables*|ufw|firewalld*|\
        ca-certificates|curl|git|git-core|python3) return 0 ;;
    esac
    return 1
}

# 只检查本次选中的包和版本。用签名索引的 Origin、Codename 和架构
# 识别发行版，兼容 VPS 镜像源。已安装的依赖不从 backports 升级。
check_apt_plan_sources() {
    local dir="$1"
    shift
    [[ -n "$OS_CODENAME" ]] || die "无法确认当前发行代号，已停止安装。"
    apt_cache policy > "$dir/releases" 2>>"$LOG_FILE" || return 1
    apt_cache policy "$@" > "$dir/policy" 2>>"$LOG_FILE" || return 1
    cat "$dir/releases" "$dir/policy" >> "$LOG_FILE" || return 1
    candidate_origin_ok "$dir/plan" "$dir/releases" "$dir/policy" plan
}

# 预选发行版 Docker 包也按已验证索引的发行信息判断，兼容镜像站和 stable 等别名。
candidate_origin_ok() {
    awk -v plan="$1" -v releases="$2" -v suite="$OS_CODENAME" -v mode="$4" \
        -v os="$OS_ID" -v arch="$ARCH" '
        function key() {return $2 " " $3 " " $4}
        function approved(   docker,url) {
            docker=(pkg ~ /^(docker-ce|docker-ce-cli|docker-ce-rootless-extras|docker-compose-plugin|docker-buildx-plugin|docker-model-plugin|docker-scan-plugin|containerd\.io)$/)
            if ($4!=arch && $4!="all") return 0
            if (docker) {
                url=$2
                sub(/\/$/, "", url)
                return mode!="distro" && !upgrade[pkg] && url=="https://download.docker.com/linux/" os && $3==suite "/stable"
            }
            if (mode=="docker" || (mode=="distro" && $3 !~ /\/(main|universe)$/)) return 0
            return (key() in sources) && !badsource[key()] && (!upgrade[pkg] || !backport[key()])
        }
        BEGIN {
            while ((rc=getline < plan)>0) {
                target[$1]="v" $4
                upgrade[$1]=($3!="-")
                count++
            }
            close(plan)
            if (rc<0 || !count) failed=1
        }
        FILENAME==releases {
            if ($1 ~ /^-?[0-9]+$/) idx=($5=="Packages" ? key() : "")
            if ($1=="release" && idx!="") {
                split("",tags)
                n=split($2,fields,",")
                for (i=1;i<=n;i++) {
                    split(fields[i],kv,"=")
                    tags[kv[1]]=kv[2]
                }
                code=tags["n"]
                if (tags["o"]!=(os=="debian" ? "Debian" : "Ubuntu") ||
                    (code!=suite && code!=suite "-updates" && code!=suite "-security" &&
                     code!=suite "-backports") ||
                    tags["a"] ~ /-proposed$/) badsource[idx]=1
                if (code ~ /-backports$/ || tags["a"] ~ /-backports$/) backport[idx]=1
                sources[idx]=1
                idx=""
            }
            next
        }
        /^[^ \t\r]+:[ \t\r]*$/ {
            pkg=$1
            sub(/:$/, "", pkg)
            sub(/:.*/, "", pkg)
            active=0
            next
        }
        $1=="Candidate:" {candidate[pkg]="v" $2; next}
        {
            sub(/^[ \t\r]*\*\*\*[ \t\r]+/, "")
            if (NF>=2 && $2 ~ /^-?[0-9]+$/) {
                active=("v" $1==target[pkg])
                next
            }
            if (!active || !NF) next
            if (mode!="plan" && NF==2 && $1 ~ /^[0-9]+$/ && $2=="/var/lib/dpkg/status") next
            if ($1 !~ /^-?[0-9]+$/ || $5!="Packages" || !approved()) bad[pkg]=1
            else found[pkg]=1
        }
        END {
            for (p in target)
                if (!found[p] || bad[p] || (upgrade[p] && candidate[p]!=target[p])) {
                    print "APT: 请核查 " p " 的候选版本、仓库和发行代号。" > "/dev/stderr"
                    failed=1
                }
            exit (failed ? 1 : 0)
        }
    ' "$2" "$3"
}

# 每组强依赖只产生一条边。旧版本或已安装的另一分支能满足时，
# 该组无法证明升级是必需的。多个目标同时满足时也不猜测 APT 的选择。
apt_required_choice() {
    local parent="$1" dep op bound before after rc choice=""
    shift
    while (( $# )); do
        dep="$1" op="$2" bound="$3" before="$4" after="$5"
        shift 5
        if [[ "$before" != - ]]; then
            [[ "$op" != - ]] || return 0
            rc=0
            dpkg --compare-versions "$before" "$op" "$bound" || rc=$?
            (( rc == 1 )) || return 0
        fi
        [[ "$after" != - ]] || continue
        if [[ "$op" != - ]]; then
            rc=0
            dpkg --compare-versions "$after" "$op" "$bound" || rc=$?
            (( rc != 1 )) || continue
            (( rc == 0 )) || return 0
        fi
        [[ -z "$choice" || "$choice" == "$dep" ]] || return 0
        choice="$dep"
    done
    if [[ -n "$choice" ]]; then printf '%s %s\n' "$parent" "$choice"; fi
}

# 只沿 Depends / Pre-Depends 追溯。虚拟依赖必须能唯一对应实际提供者。
check_apt_requirements() {
    local dir="$1" name arch old target parent dep progress
    shift
    local -a specs=() group=()
    local -A current=() planned=() reached=()
    for name in "$@"; do reached["${name%%=*}"]=1; done
    while read -r name arch old target; do
        specs+=("$name=$target")
        current[$name]="$old"
        planned[$name]="$target"
    done < "$dir/plan"
    apt_cache show "${specs[@]}" > "$dir/metadata" 2>>"$LOG_FILE" ||
        die "无法读取安装计划中软件包的依赖信息。"
    # 即使没有 A | B，也可能有已装包通过 Provides 满足依赖。仅在有升级时读取一次。
    dpkg-query -W -f='${db:Status-Status}\t${Package}\t${Version}\t${Provides}\t${Architecture}\t${Multi-Arch}\n' \
        > "$dir/installed" 2>>"$LOG_FILE" || die "无法核对已安装的依赖和虚拟包提供者。"
    awk -v plan="$dir/plan" -v native="$ARCH" -v inventory="$dir/installed" '
        # 分开记录实际包与 Provides 的版本，不能用提供者自身的版本替代虚拟版本。
        function providers(pkg,ver,list,arch,ma,phase,    n,a,i,d,v,entry) {
            entry=pkg " " arch " " (ma ? ma : "no") " " phase " "
            offers[pkg,++total[pkg]]=entry ver
            n=split(list,a,/,/)
            for (i=1;i<=n;i++) {
                gsub(/[ \t\r]/, "", a[i])
                d=a[i]
                sub(/[:(].*$/, "", d)
                if (d=="") continue
                v="-"
                if (a[i] ~ /^[a-z0-9][a-z0-9+.-]*\(=[0-9A-Za-z.+:~-]+\)$/) v=substr(a[i],length(d)+3,length(a[i])-length(d)-3)
                else if (a[i]!=d) {uncertain[d]=1; continue}
                offers[d,++total[d]]=entry v
            }
        }
        # 一行是一组，依次写出父包及各分支的包名、比较符、版本界限、现版、目标版。
        function emit(parent,term,    a,n,i,t,d,op,v,row,relevant,qual,j,f,ver) {
            n=split(term,a,/[|]/)
            row=parent
            for (i=1;i<=n;i++) {
                t=a[i]
                gsub(/^[ \t\r]+|[ \t\r]+$/, "", t)
                # 兼容 pkg:any(>=2) 和 pkg:any (>= 2)，保留版本中的 epoch。
                op=v="-"
                if (match(t,/\([ \t\r]*(=|>=|>>|<=|<<)[ \t\r]*[0-9A-Za-z.+:~-]+[ \t\r]*\)$/)) {
                    v=substr(t,RSTART+1,RLENGTH-2)
                    t=substr(t,1,RSTART-1)
                    gsub(/[ \t\r]/, "", v)
                    op=substr(v,1,(substr(v,1,1)=="=" ? 1 : 2))
                    v=substr(v,length(op)+1)
                }
                sub(/[ \t\r]+$/, "", t)
                d=t
                sub(/:(any|native)$/, "", d)
                sub(":" native "$", "", d)
                qual=substr(t,length(d)+1)
                if (d !~ /^[a-z0-9][a-z0-9+.-]*$/ || uncertain[d]) return
                for (j=1;j<=total[d];j++) {
                    split(offers[d,j],f," ")
                    if (qual==":any") {
                        if (f[3]!="allowed") continue
                    } else if (f[2]!=native && f[2]!="all" && (qual!="" || f[3]!="foreign")) continue
                    if (f[5]=="-" && op!="-") continue
                    ver=(f[5]=="-" ? "0" : f[5])
                    row=row " " f[1] " " op " " v " "
                    if (f[4]=="new") {row=row "- " ver; relevant=1}
                    else row=row ver " -"
                }
            }
            if (relevant) print row
        }
        BEGIN {
            while ((getline < plan)>0) {
                versions[$1]="v" $4
                arches[$1]=$2
                old[$1]=$3
            }
            close(plan)
            while ((rc=getline line < inventory)>0) {
                split(line,f,"\t")
                if (f[1]!="installed") continue
                providers(f[2],f[3],f[4],f[5],f[6],"old")
                if (f[2] in old && f[5]==arches[f[2]] && "v" f[3]=="v" old[f[2]]) confirmed[f[2]]=1
            }
            close(inventory)
            if (rc<0) exit 1
            for (p in old) if (old[p]!="-" && !confirmed[p]) exit 1
            RS=""
            FS="\n"
        }
        {
            # Deb822 字段可以折行，先合并续行再拆解依赖。
            gsub(/\n[ \t]+/, " ")
            name=version=arch=relations=provides=ma=""
            critical=essential=0
            for (i=1;i<=NF;i++) {
                line=$i
                if (line ~ /^Package: /) name=substr(line,10)
                if (line ~ /^Version: /) version=substr(line,10)
                if (line ~ /^Architecture: /) arch=substr(line,15)
                if (line=="Protected: yes") critical=1
                if (line=="Essential: yes") essential=1
                if (sub(/^Multi-Arch:[ \t\r]*/, "", line)) {ma=line; continue}
                if (sub(/^Provides:[ \t\r]*/, "", line)) {provides=line; continue}
                if (sub(/^(Pre-)?Depends:[ \t\r]*/, "", line))
                    relations=relations "," line
            }
            if (!(name in versions) || versions[name]!="v" version || arches[name]!=arch) {
                print "APT: " name " 的版本或架构与模拟计划不符。" > "/dev/stderr"
                exit 1
            }
            if (old[name]!="-" && (critical || (essential && name!="perl-base"))) {
                print "APT: " name " 的目标版本标记为系统保护包。" > "/dev/stderr"
                exit 1
            }
            providers(name,version,provides,arch,ma,"new")
            deps[name]=relations
            seen[name]=1
        }
        END {
            for (p in versions) if (!seen[p]) exit 1
            for (p in deps) {
                n=split(deps[p],terms,",")
                for (i=1;i<=n;i++) if (terms[i]!="") emit(p,terms[i])
            }
        }
    ' "$dir/metadata" > "$dir/edges" || die "依赖元数据不完整，或计划会升级受保护的系统包。"

    # 先验证版本约束，再从所有缺失的目标包出发查找可达的依赖。
    while read -r -a group; do
        apt_required_choice "${group[@]}"
    done < "$dir/edges" > "$dir/required"
    progress=1
    while (( progress )); do
        progress=0
        while read -r parent dep; do
            if [[ -n "${reached[$parent]:-}" && -z "${reached[$dep]:-}" ]]; then
                reached[$dep]=1
                progress=1
                log_message "$parent 需要 $dep ${planned[$dep]}"
            fi
        done < "$dir/required"
    done
    for name in "${!current[@]}"; do
        if [[ "${current[$name]}" != - && -z "${reached[$name]:-}" ]]; then
            die "补装 $* 时无法证明必须升级 $name（${current[$name]} → ${planned[$name]}）。请核对强依赖和替代包的版本要求，本次计划未执行。"
        fi
    done
}

verify_apt_plan() {
    local dir="$1" name arch old target requested state essential protected
    shift
    local -a names=()
    local -A added=()
    while read -r name arch old target; do
        names+=("$name")
        if [[ "$old" == - ]]; then
            added[$name]="$target"
            continue
        fi
        if apt_protected_package "$name"; then
            die "拒绝自动升级受保护的软件包 $name（$old → $target）。"
        fi
        dpkg --compare-versions "$old" lt "$target" ||
            die "拒绝降级或重装 $name（$old → $target）。"
        state="$(dpkg-query -W -f='${Status} ${Version} ${Architecture}|${Essential}|${Protected}\n' "$name:$arch" 2>>"$LOG_FILE")" ||
            die "无法核对已安装的 $name。"
        if [[ "$state" == "hold "* ]]; then
            die "$name:$arch 已锁定，取消升级（$old → $target）。"
        fi
        [[ "$state" == "install ok installed $old $arch|"* && "$state" != *$'\n'* ]] ||
            die "$name:$arch 的安装状态与计划不符，预期已安装版本为 $old。"
        IFS='|' read -r essential protected <<< "${state#*|}"
        # Debian 将 perl-base 标为 Essential。仅保留同一上游版本的必要修订。
        if [[ "$protected" == yes || ( "$essential" == yes && "$name" != perl-base ) ||
              ( "$name" == perl-base && "${old%-*}" != "${target%-*}" ) ]]; then
            die "拒绝自动变更系统基础包 $name（$old → $target）。"
        fi
    done < "$dir/plan"
    for requested in "$@"; do
        name="${requested%%=*}"
        [[ -n "${added[$name]:-}" && ( "$requested" == "$name" || "$requested" == "$name=${added[$name]}" ) ]] ||
            die "补装目标 $requested 不在新增计划内，已停止安装。"
    done
    check_apt_plan_sources "$dir" "${names[@]}" ||
        die "无法确认所有候选包均来自当前发行版或对应的 Docker 仓库。"
    if (( ${#names[@]} > ${#added[@]} )); then
        check_apt_requirements "$dir" "$@"
    fi
}


prepare_apt_guard() {
    local dir="$1"
    # APT v3 对同一个包可同时给出解包和配置两行，按解包记录核对完整性。
    cat > "$dir/guard.awk" <<'GUARD' || return 1
function reject() {
    print "APT transaction differs from the approved plan." > "/dev/stderr"
    bad=1
    exit 1
}
BEGIN {
    while ((getline < plan)>0) {
        if (NF!=4 || $1 in versions) reject()
        previous[$1]="v" $3
        oldarches[$1]=($3=="-" ? "-" : $2)
        versions[$1]="v" $4
        arches[$1]=$2
        count++
    }
    close(plan)
}
NR==1 {
    if ($0!="VERSION 3") reject()
    next
}
!actions {
    if (!NF) actions=1
    next
}
{
    if (NF!=9 || $5!="<" || !($1 in versions) ||
        "v" $2!=previous[$1] || $3!=oldarches[$1] ||
        "v" $6!=versions[$1] || $7!=arches[$1]) reject()
    if ($9=="**CONFIGURE**") next
    if ($9 !~ /^\/.*\.deb$/ || unpacked[$1]++) reject()
    seen++
}
END {
    if (bad || !count || !actions || seen!=count) exit 1
    # 通过事务核对后不再自动重试，即使后续日志中出现其他下载错误。
    marker=plan ".started"
    print "approved" > marker
    if (close(marker)!=0) exit 1
}
GUARD
    [[ -s "$dir/guard.awk" ]] || return 1
    APT_GUARD_OPTIONS=(
        -o "DPkg::Pre-Install-Pkgs::=/usr/bin/awk -v plan=$dir/plan -f $dir/guard.awk"
        -o "DPkg::Tools::options::/usr/bin/awk::Version=3"
        -o "DPkg::Tools::options::/usr/bin/awk::InfoFD=0"
    )
}

# 只在 Debian 11 Security 的发行元数据确实迁移并验证新索引后，
# 将已验证的修复写回对应源文件；原内容仅在内存中暂存，失败时尝试回滚，不创建备份文件。
persist_debian11_archive_sources() {
    local result count
    [[ "$OS_ID" == debian && "$OS_MAJOR" == 11 ]] || return 0
    result="$(
        python3 -Es - "$APT_DEBIAN11_ARCHIVE_TARGETS" <<'PYAPTARCHIVE'
import json, os, re, stat, sys, tempfile
apt_root = "/etc/apt"
parts = os.path.join(apt_root, "sources.list.d")

def safe_dir(path):
    st = os.lstat(path)
    if not stat.S_ISDIR(st.st_mode) or st.st_uid != 0 or (st.st_mode & 0o022):
        raise RuntimeError("unsafe directory: " + path)
safe_dir(apt_root)
if os.path.isdir(parts): safe_dir(parts)
# 仅写回本次临时回退实际修改过的文件和原地址。
targets = json.loads(sys.argv[1])

def set_option(options):
    body = options.strip()
    if body.startswith("[") and body.endswith("]"):
        body = body[1:-1].strip()
    if re.search(r"(^|\s)check-valid-until\s*=", body, re.I):
        body = re.sub(r"(?i)(?<!\S)check-valid-until\s*=\s*[^\s]+", "check-valid-until=no", body)
    else:
        body = (body + " check-valid-until=no").strip()
    return "[" + body + "] "

def rewrite_list(data):
    text = data.decode("utf-8")
    out=[]; changed=False
    for line in text.splitlines(keepends=True):
        ending = "\r\n" if line.endswith("\r\n") else ("\n" if line.endswith("\n") else "")
        body = line[:-len(ending)] if ending else line
        m = re.match(r"^(\s*deb(?:-src)?\s+)(\[[^]]*\]\s+)?(\S+)(\s+)(\S+)(.*)$", body)
        if not m or m.group(5).split() != ["bullseye-security"] or m.group(3).rstrip("/") not in replacements:
            out.append(line); continue
        opts=set_option(m.group(2) or "")
        out.append(m.group(1)+opts+"https://archive.debian.org/debian-security"+m.group(4)+m.group(5)+m.group(6)+ending)
        changed=True
    return "".join(out).encode(), changed

def fields(lines):
    result={}; spans={}; i=0
    while i<len(lines):
        m=re.match(r"^([A-Za-z0-9-]+):\s*(.*)$", lines[i])
        if not m: i+=1; continue
        key=m.group(1).lower(); start=i; vals=[m.group(2)]; i+=1
        while i<len(lines) and lines[i][:1] in (" ", "\t"):
            vals.append(lines[i].strip()); i+=1
        result[key]=" ".join(vals).split(); spans[key]=(start,i)
    return result,spans

def rewrite_sources(data):
    text=data.decode("utf-8"); lines=text.splitlines(); changed=False
    # Preserve stanza boundaries and comments; rewrite only matching Bullseye Security stanzas.
    out=[]; stanza=[]
    def flush(block):
        nonlocal changed
        if not block: return []
        vals,spans=fields(block)
        if " ".join(vals.get("enabled", [])).lower() in ("no", "false", "0", "off"): return block
        if "bullseye-security" not in vals.get("suites", []) or not any(u.rstrip("/") in replacements for u in vals.get("uris", [])):
            return block
        remaining=[s for s in vals["suites"] if s!="bullseye-security"]
        untouched=[]
        if remaining:
            ss,se=spans["suites"]
            untouched=[""]+block[:ss]+["Suites: "+" ".join(remaining)]+block[se:]
            block[ss:se]=["Suites: bullseye-security"]
            vals,spans=fields(block)
        us,ue=spans.get("uris",(-1,-1)); cs,ce=spans.get("check-valid-until",(-1,-1))
        other=[u for u in vals["uris"] if u.rstrip("/") not in replacements]
        result=[]
        for idx,line in enumerate(block):
            if idx==us:
                m=re.match(r"^(\s*URIs\s*:\s*)",line,re.I)
                result.append(((m.group(1).rstrip() + " ") if m else "URIs: ")+"https://archive.debian.org/debian-security")
                continue
            if us>=0 and us<idx<ue: continue
            if cs>=0 and idx==cs:
                result.append("Check-Valid-Until: no"); continue
            if cs>=0 and cs<idx<ce: continue
            result.append(line)
        if cs<0: result.append("Check-Valid-Until: no")
        if other:
            result+=[""]+block[:us]+["URIs: "+" ".join(other)]+block[ue:]
        changed=True
        return result+untouched
    for line in lines:
        if not line.strip():
            out.extend(flush(stanza)); stanza=[]; out.append(line)
        else: stanza.append(line)
    out.extend(flush(stanza))
    ending="\r\n" if "\r\n" in text else "\n"
    return (ending.join(out)+(ending if text.endswith(("\n","\r")) else "")).encode(),changed

paths=[os.path.join(apt_root,"sources.list")]
if os.path.isdir(parts): paths += [os.path.join(parts,n) for n in sorted(os.listdir(parts)) if n.endswith((".list",".sources"))]
updates=[]
for path in paths:
    replacements=targets.get(os.path.relpath(path,apt_root), [])
    if not replacements: continue
    if not os.path.lexists(path) or os.path.islink(path) or not os.path.isfile(path): continue
    st=os.stat(path,follow_symlinks=False)
    if st.st_uid!=0 or st.st_mode & 0o022: raise RuntimeError("unsafe source file: "+path)
    with open(path,"rb") as f: old=f.read()
    new,changed = rewrite_sources(old) if path.endswith(".sources") else rewrite_list(old)
    if changed and new!=old: updates.append((path,old,new,st))
if not updates:
    print("0"); raise SystemExit(0)
staged=[]; applied=[]
try:
    for path,old,new,st in updates:
        fd,tmp=tempfile.mkstemp(prefix=".install-deps-apt-",dir=os.path.dirname(path))
        staged.append((path,tmp,old,st))
        with os.fdopen(fd,"wb") as f: f.write(new); f.flush(); os.fsync(f.fileno())
        os.chmod(tmp,stat.S_IMODE(st.st_mode)); os.chown(tmp,st.st_uid,st.st_gid)
    for path,tmp,old,st in staged:
        current=os.lstat(path)
        if not os.path.samestat(st,current) or st.st_ctime_ns!=current.st_ctime_ns:
            raise RuntimeError("source file changed during update")
        os.replace(tmp,path); applied.append((path,old,st))
    for directory in {os.path.dirname(x[0]) for x in staged}:
        fd=os.open(directory,os.O_RDONLY)
        try: os.fsync(fd)
        finally: os.close(fd)
except Exception:
    rollback_error=None
    for path,old,st in reversed(applied):
        tmp=None
        try:
            fd,tmp=tempfile.mkstemp(prefix=".install-deps-rollback-",dir=os.path.dirname(path))
            with os.fdopen(fd,"wb") as f: f.write(old); f.flush(); os.fsync(f.fileno())
            os.chmod(tmp,stat.S_IMODE(st.st_mode)); os.chown(tmp,st.st_uid,st.st_gid); os.replace(tmp,path)
        except Exception as exc:
            rollback_error=str(exc)
            if tmp:
                try: os.unlink(tmp)
                except OSError: pass
    for path,tmp,old,st in staged:
        try:
            if os.path.exists(tmp): os.unlink(tmp)
        except OSError: pass
    raise RuntimeError("source persistence failed; rollback="+("failed: "+rollback_error if rollback_error else "completed"))
print(len(updates))
PYAPTARCHIVE
    )" || {
        warn_repo_write "Bullseye Security 归档源已用于本次安装，但系统源持久修复失败。"
        return 1
    }
    read -r count <<< "$result"
    [[ "$count" =~ ^[0-9]+$ ]] || { warn_repo_write "无法确认 Debian 11 软件源持久修复结果。"; return 1; }
    if (( count > 0 )); then
        SOURCE_MODE="Debian Security 官方归档（仅修复 Security 条目）"
        ok "已将 Bullseye Security 官方归档地址写回对应软件源，其他源条目保持不变。"
    fi
    return 0
}

apt_failure_hint() {
    local hint
    hint="$(awk '
        /NO_PUBKEY|BADSIG|EXPKEYSIG|not signed|signatures? (were|could not|couldn.t)|signature verification/ {sig=1}
        /Certificate verification failed|certificate is NOT trusted|TLS|SSL certificate/ {tls=1}
        /Temporary failure resolving|Could not resolve/ {dns=1}
        /Could not get lock|Unable to acquire.*lock/ {lock=1}
        /No space left on device/ {space=1}
        /Connection timed out|Could not connect|Network is unreachable/ {network=1}
        END {
            if (sig) print "签名验证异常，请核对源、密钥和系统时间。"
            else if (tls) print "TLS 或证书验证失败，请检查系统时间、CA 证书和代理。"
            else if (dns) print "域名解析失败，请检查 DNS 和网络连接。"
            else if (lock) print "软件包管理器锁被占用，请等待其他任务结束后重试。"
            else if (space) print "空间不足，请检查磁盘和 inode 余量。"
            else if (network) print "连接超时或网络不可达，请检查到软件源的连接。"
        }
    ' "$1")"
    if [[ -n "$hint" ]]; then info "$hint" >&2; fi
}

# 只读取 APT 错误的 HTTP 状态字段。普通 URL、版本号或 IP 中的 404 不代表请求失败。
# 返回值决定是否重试，输出仅包含允许切换的官方源。
apt_404_urls() {
    awk -v os="$OS_ID" '
        function record(url, suite, item,    host) {
            found=1
            host=tolower(url)
            if (os=="debian" && host !~ /^https?:\/\/(deb|security)\.debian\.org\//) return
            if (os=="ubuntu" && host !~ /^https?:\/\/([a-z0-9-]+\.)*ubuntu\.com\//) return
            if (os!="debian" && os!="ubuntu") return
            sub(/\/$/, "", url)
            sub(/\/.*/, "", suite)
            if (suite ~ /^[a-z][a-z0-9-]*$/ && item ~ /^(InRelease|Release)$/)
                url=url "/dists/" suite "/" item
            if (!seen[url]++) print url
        }
        function is404(msg) {
            return msg ~ /^[ \t\r]*(HTTP\/[0-9.]+[ \t\r]+)?404([ \t\r]|$)/
        }
        {
            line=$0
            sub(/^[ \t\r]+/, "", line)
            if (line ~ /NO_PUBKEY|BADSIG|EXPKEYSIG|not signed|[Cc]ertificate verification failed|TLS handshake|Hash Sum mismatch|[Ii]nvalid signature/) unsafe=1
            if (pending!="" && is404(line)) record(pending, suite, item)
            pending=""
            if (line ~ /^Err:[0-9]+[ \t\r]+https?:\/\//) {
                pending=$2
                suite=$3
                item=$4
            } else if (sub(/^((E|W|Error|Warning):[ \t\r]*)?Failed to fetch[ \t\r]+/, "", line)) {
                url=line
                sub(/[ \t\r].*/, "", url)
                if (url ~ /^https?:\/\// && is404(substr(line,length(url)+1))) record(url, "", "")
            }
        }
        END {exit (!found || unsafe)}
    ' "$1"
}

# 索引刷新或软件包下载遇到 HTTP 404 时先切换临时源，索引刷新成功后再写回。
apt_recover_404() {
    local output="$1" changed=0 archive_changed=0 failed_urls="" targets='{}'
    APT_UPDATED=0
    if ! command_exists python3; then
        info "缺少 Python 3，无法核对 404 对应的仓库地址；不自动改写软件源，仅刷新原仓库元数据。"
        return 0
    fi
    failed_urls="$(apt_404_urls "$output")" || failed_urls=""
    if [[ -z "$failed_urls" ]]; then
        info "未确认是受支持的官方仓库地址 404，不自动改写软件源；仅刷新当前索引。"
        return 0
    fi
    if (( APT_DEBIAN11_ARCHIVE_PENDING )); then targets="$APT_DEBIAN11_ARCHIVE_TARGETS"; fi
    changed="$(python3 -Es - "$APT_TEMP_DIR" "$OS_ID" "$OS_MAJOR" "$failed_urls" "$targets" <<'PYAPT404'
import json,os,re,sys
root,os_id,os_major,raw_failed=sys.argv[1:5]
targets=json.loads(sys.argv[5])
failed=[x.strip().rstrip("/") for x in raw_failed.splitlines() if x.strip()]
changed=archive_changed=0

def affected(uri,suites):
    u=uri.rstrip("/")
    for f in failed:
        if f==u: return True
        if not f.startswith(u+"/"): continue
        if not f.startswith(u+"/dists/") or any(f.startswith(u+"/dists/"+s+"/") for s in suites):
            return True
    return False

def rewrite_uri(uri,suites,path):
    if not affected(uri,suites): return uri,False
    clean=uri.rstrip("/")
    if os_id=="debian":
        if os_major=="11" and clean in ("http://deb.debian.org/debian-security","https://deb.debian.org/debian-security","http://security.debian.org/debian-security","https://security.debian.org/debian-security"):
            if "bullseye-security" not in suites: return uri,False
            # 单个包或组件缺失不表示仓库迁移。先刷新原索引，只有发行元数据
            # 本身返回 404 时才允许切换并在成功后写回系统源。
            if not any(clean+"/dists/bullseye-security/"+name in failed for name in ("InRelease","Release")):
                return uri,False
            urls=targets.setdefault(os.path.relpath(path,root),[])
            if clean not in urls: urls.append(clean)
            return "https://archive.debian.org/debian-security",True
        mapping={
          "http://deb.debian.org/debian":"https://cloudfront.debian.net/debian",
          "https://deb.debian.org/debian":"https://cloudfront.debian.net/debian",
          "http://deb.debian.org/debian-security":"https://cloudfront.debian.net/debian-security",
          "https://deb.debian.org/debian-security":"https://cloudfront.debian.net/debian-security",
          "http://security.debian.org/debian-security":"https://cloudfront.debian.net/debian-security",
          "https://security.debian.org/debian-security":"https://cloudfront.debian.net/debian-security"}
        return mapping.get(clean,uri),False
    if os_id=="ubuntu":
        if clean in ("http://security.ubuntu.com/ubuntu","https://security.ubuntu.com/ubuntu") or re.match(r"^https?://[a-z]{2}\.archive\.ubuntu\.com/ubuntu$",clean):
            return "https://archive.ubuntu.com/ubuntu",False
        if clean=="http://archive.ubuntu.com/ubuntu": return "https://archive.ubuntu.com/ubuntu",False
    return uri,False

def set_validity(options):
    body=options.strip()
    if body.startswith("[") and body.endswith("]"): body=body[1:-1].strip()
    if re.search(r"(?i)(?<!\S)check-valid-until\s*=",body):
        body=re.sub(r"(?i)(?<!\S)check-valid-until\s*=\s*[^\s]+","check-valid-until=no",body)
    else: body=(body+" check-valid-until=no").strip()
    return "["+body+"] "

def rewrite_list(path):
    global changed,archive_changed
    try: lines=open(path,"r",encoding="utf-8").readlines()
    except (OSError,UnicodeError): return
    out=[]; local=arch=0
    for line in lines:
        ending="\r\n" if line.endswith("\r\n") else ("\n" if line.endswith("\n") else "")
        body=line[:-len(ending)] if ending else line
        m=re.match(r"^(\s*deb(?:-src)?\s+)(\[[^]]*\]\s+)?(\S+)(\s+)(\S+)(.*)$",body)
        if not m: out.append(line); continue
        new_uri,is_arch=rewrite_uri(m.group(3),[m.group(5)],path)
        if new_uri==m.group(3): out.append(line); continue
        opts=(m.group(2) or "").strip()
        if is_arch: opts=set_validity(opts)
        elif opts: opts+=" "
        out.append(m.group(1)+opts+new_uri+m.group(4)+m.group(5)+m.group(6)+ending)
        local+=1; arch+=int(is_arch)
    if local:
        with open(path,"w",encoding="utf-8",newline="") as f: f.writelines(out)
        changed+=local; archive_changed+=arch

def parse_fields(lines):
    vals={}; spans={}; i=0
    while i<len(lines):
        m=re.match(r"^([A-Za-z0-9-]+):\s*(.*)$",lines[i])
        if not m: i+=1; continue
        key=m.group(1).lower(); a=i; value=[m.group(2)]; i+=1
        while i<len(lines) and lines[i][:1] in (" ","\t"):
            value.append(lines[i].strip()); i+=1
        vals[key]=" ".join(value).split(); spans[key]=(a,i)
    return vals,spans

def rewrite_sources(path):
    global changed,archive_changed
    try: content=open(path,"r",encoding="utf-8").read()
    except (OSError,UnicodeError): return
    blocks=re.split(r"(\n[ \t]*\n)",content); local=arch=0
    for bi in range(0,len(blocks),2):
        lines=blocks[bi].splitlines(); vals,spans=parse_fields(lines)
        if not vals.get("uris"): continue
        if " ".join(vals.get("enabled", [])).lower() in ("no", "false", "0", "off"): continue
        new_uris=[]; other=[]; stanza_changed=False; stanza_arch=0
        for uri in vals["uris"]:
            new,is_arch=rewrite_uri(uri,vals.get("suites",[]),path); new_uris.append(new)
            if not is_arch: other.append(new)
            if new!=uri: stanza_changed=True; stanza_arch+=int(is_arch)
        if not stanza_changed: continue
        untouched=[]
        if stanza_arch:
            new_uris=["https://archive.debian.org/debian-security"]
            remaining=[s for s in vals["suites"] if s!="bullseye-security"]
            if remaining:
                ss,se=spans["suites"]
                untouched=[""]+lines[:ss]+["Suites: "+" ".join(remaining)]+lines[se:]
                lines[ss:se]=["Suites: bullseye-security"]
                vals,spans=parse_fields(lines)
        us,ue=spans.get("uris",(-1,-1)); cs,ce=spans.get("check-valid-until",(-1,-1))
        out=[]
        for idx,line in enumerate(lines):
            if idx==us:
                m=re.match(r"^(\s*URIs\s*:\s*)",line,re.I)
                out.append(((m.group(1).rstrip() + " ") if m else "URIs: ")+" ".join(new_uris)); continue
            if us>=0 and us<idx<ue: continue
            if stanza_arch and cs>=0 and idx==cs:
                out.append("Check-Valid-Until: no"); continue
            if stanza_arch and cs>=0 and cs<idx<ce: continue
            out.append(line)
        if stanza_arch and cs<0: out.append("Check-Valid-Until: no")
        if stanza_arch and other:
            out+=[""]+lines[:us]+["URIs: "+" ".join(other)]+lines[ue:]
        blocks[bi]="\n".join(out+untouched); local+=1; arch+=stanza_arch
    if local:
        with open(path,"w",encoding="utf-8",newline="") as f: f.write("".join(blocks))
        changed+=local; archive_changed+=arch

for name in ["sources.list"]:
    p=os.path.join(root,name)
    if os.path.isfile(p) and not os.path.islink(p): rewrite_list(p)
parts=os.path.join(root,"sources.list.d")
if os.path.isdir(parts) and not os.path.islink(parts):
    for name in sorted(os.listdir(parts)):
        p=os.path.join(parts,name)
        if os.path.islink(p) or not os.path.isfile(p): continue
        if name.endswith(".list"): rewrite_list(p)
        elif name.endswith(".sources"): rewrite_sources(p)
print(changed,archive_changed,json.dumps(targets,separators=(",",":")))
PYAPT404
    )" || die "无法处理 APT 官方备用源配置。"
    read -r changed archive_changed targets <<< "$changed"
    [[ "$changed" =~ ^[0-9]+$ && "$archive_changed" =~ ^[0-9]+$ ]] || die "无法确认 APT 备用源变更结果。"
    if (( changed > 0 )); then
        find "$APT_TEMP_DIR/lists" -mindepth 1 -maxdepth 1 ! -name partial -exec rm -rf -- {} + || die "无法清理切换源前的临时 APT 索引。"
        rm -f -- "$APT_TEMP_DIR/pkgcache.bin" "$APT_TEMP_DIR/srcpkgcache.bin"
        case "$OS_ID:$OS_MAJOR" in
            debian:*) SOURCE_MODE="Debian 官方备用镜像（404 自动回退）" ;;
            ubuntu:*) SOURCE_MODE="Ubuntu 官方备用入口（404 自动回退）" ;;
        esac
        if [[ "$OS_ID:$OS_MAJOR" == debian:11 ]] && (( archive_changed > 0 )) && (( !ARCHIVE )); then
            SOURCE_MODE="Debian 官方归档（404 自动回退）"
            APT_DEBIAN11_ARCHIVE_TARGETS="$targets"
            APT_DEBIAN11_ARCHIVE_PENDING=1
        else
            warn "检测到软件包下载 404，已在临时 APT 配置中仅切换对应的官方源；系统原软件源未修改。"
        fi
    else
        info "404 对应的官方源未能与临时源条目精确匹配，未改写其他源；将刷新原仓库元数据后重试。"
    fi
    return 0
}

# Bullseye Security 有时仍提供签名索引，但二进制包已迁往官方归档。
# 仅为本次复核过的原版本补齐缓存，不更换索引、写回系统源或依赖 Python。
cache_bullseye_archives() {
    local dir="$1" failures="$2" package arch old target path hash file
    local helper=/usr/lib/apt/apt-helper count=0
    local -a specs=()
    [[ -x "$helper" ]] || return 0
    while read -r package arch old target; do
        specs+=("$package=$target")
    done < "$dir/plan"
    apt_cache show "${specs[@]}" > "$dir/bullseye.meta" 2>>"$LOG_FILE" || return 0
    # 从签名索引提取路径和 SHA256，404 输出仅用于交叉核对，不能指定下载地址。
    awk -v plan="$dir/plan" -v failed="$failures" '
        BEGIN {
            while ((getline < plan)>0) allowed[$1,$2,$4]=1
            close(plan)
            while ((getline line < failed)>0) {
                if (!sub(/^https?:\/\/(deb|security)\.debian\.org\/debian-security\//, "", line)) continue
                gsub(/%2[bB]/, "+", line)
                gsub(/%7[eE]/, "~", line)
                missing[line]=1
            }
            close(failed)
            RS=""; FS="\n"
        }
        {
            p=a=v=f=h=""
            for (i=1;i<=NF;i++) {
                if ($i ~ /^Package: /) p=substr($i,10)
                if ($i ~ /^Architecture: /) a=substr($i,15)
                if ($i ~ /^Version: /) v=substr($i,10)
                if ($i ~ /^Filename: /) f=substr($i,11)
                if ($i ~ /^SHA256: /) h=substr($i,9)
            }
            if (!((p,a,v) in allowed) || !(f in missing) || length(h)!=64 || h !~ /^[a-fA-F0-9]+$/) next
            if (f !~ /^pool\/updates\/main\/[a-z0-9]+\/[a-z0-9][a-z0-9+.-]*\/[a-z0-9][A-Za-z0-9_.+~-]*\.deb$/) next
            gsub(/:/,"%3a",v)
            print f,h,p "_" v "_" a ".deb"
        }
    ' "$dir/bullseye.meta" > "$dir/bullseye.files" || return 0
    while read -r path hash file; do
        [[ ! -e "$APT_TEMP_DIR/archives/$file" ]] || continue
        if "$helper" "${APT_OPTIONS[@]}" download-file \
            "https://archive.debian.org/debian-security/$path" \
            "$APT_TEMP_DIR/archives/partial/$file" "SHA256:$hash" >>"$LOG_FILE" 2>&1 &&
            mv -- "$APT_TEMP_DIR/archives/partial/$file" "$APT_TEMP_DIR/archives/$file"; then
            count=$((count+1))
        else
            warn "归档下载或校验失败（$file），交由 APT 按原计划重试。"
        fi
    done < "$dir/bullseye.files"
    if (( count )); then info "已从 Debian 官方归档核验并缓存 $count 个原版本软件包。"; fi
}

apt_install_safe() {
    local packages=("$@")
    local simulation count package output rc attempt
    local arch old target upgrades state
    local -a APT_GUARD_OPTIONS=()
    (( $# > 0 )) || return 0
    (( !CHECK_ONLY )) ||
        die "仅检查模式禁止安装软件包。"

    for attempt in 1 2; do
        apt_update
        info "正在核对安装计划…"
        # --no-upgrade 限定显式请求的包。传递依赖还要按模拟结果逐个核对。
        rc=0
        simulation="$(
            apt_get \
                -s \
                --no-upgrade \
                --no-install-recommends \
                --no-remove \
                install "${packages[@]}" 2>&1
        )" || rc=$?
        if (( rc >= 128 )); then exit "$rc"; fi
        if (( rc )); then
            printf '%s\n' "$simulation" >> "$LOG_FILE"
            printf '%s\n' "$simulation" | tail -n 20 | redact_log >&2
            die "APT 无法生成安全的安装计划。"
        fi
        printf '%s\n' "$simulation" >> "$LOG_FILE"
        if (( VERBOSE )); then redact_log <<< "$simulation"; fi
        if grep -Eq '^(Remv|Purg) ' <<< "$simulation"; then
            grep -E '^(Remv|Purg) ' <<< "$simulation" >&2
            die "安装计划需要删除已有软件包，已取消安装。"
        fi
        if [[ -z "$APT_GUARD_DIR" ]]; then
            APT_GUARD_DIR="$(mktemp -d "$WORK_DIR/plan.XXXXXXXX")" ||
                die "无法创建 APT 事务检查目录。"
        fi
        write_apt_plan "$simulation" > "$APT_GUARD_DIR/plan" ||
            die "无法安全解析 APT 安装计划。"
        verify_apt_plan "$APT_GUARD_DIR" "${packages[@]}"
        rm -f -- "$APT_GUARD_DIR/plan.started" || die "无法重置 APT 事务标记。"
        prepare_apt_guard "$APT_GUARD_DIR" ||
            die "无法生成 APT 事务保护规则。"
        if [[ "$OS_ID:$OS_MAJOR:$attempt" == debian:11:2 ]]; then
            apt_404_urls "$WORK_DIR/apt-install.last" > "$APT_GUARD_DIR/failed-urls" || :
            cache_bullseye_archives "$APT_GUARD_DIR" "$APT_GUARD_DIR/failed-urls"
        fi
        count=0
        upgrades=0
        while read -r package arch old target; do
            if [[ "$old" == - ]]; then
                count=$((count + 1))
            else
                upgrades=$((upgrades + 1))
                plan_notice "必要依赖升级  $package  $old → $target"
            fi
        done < "$APT_GUARD_DIR/plan"
        (( count > 0 )) || die "没有可验证的新增安装计划。"
        plan_notice "计划新增 $count 个软件包，升级 $upgrades 个必要依赖。"

        output="$(mktemp "$WORK_DIR/apt-install.XXXXXXXX")" ||
            die "无法创建 APT 安装输出文件。"
        info "正在下载并安装软件包…"
        rc=0
        IN_TRANSACTION=1
        apt_get \
            "${APT_GUARD_OPTIONS[@]}" \
            --no-upgrade \
            --no-install-recommends \
            --no-remove \
            install -y "${packages[@]}" </dev/null > "$output" 2>&1 || rc=$?
        cat "$output" >> "$LOG_FILE" ||
            die "无法写入 APT 安装日志。"
        if (( VERBOSE )); then redact_log < "$output"; fi
        if (( rc >= 128 )); then exit "$rc"; fi

        if (( rc == 0 )); then
            [[ -s "$APT_GUARD_DIR/plan.started" ]] ||
                die "未确认 APT 安装前核对已执行，请复核软件包实际状态。"
            rm -f -- "$output"
            break
        fi

        # 仅对 APT 明确报告的归档文件 404 重试；不把签名、TLS、DNS、
        # 依赖冲突、dpkg 配置失败等错误降级为换源重试。
        if [[ ! -e "$APT_GUARD_DIR/plan.started" ]] &&
            grep -Eiq 'Unable to fetch some archives|Failed to fetch' "$output" &&
            ! grep -Eiq '(^|[[:space:]])dpkg:|Preparing to unpack |Setting up |Unpacking ' "$output"; then
            IN_TRANSACTION=0
        fi
        if (( attempt == 1 && !IN_TRANSACTION )) &&
            apt_404_urls "$output" >/dev/null; then
            cp -- "$output" "$WORK_DIR/apt-install.last" ||
                die "无法保存 APT 404 诊断信息。"
            rm -f -- "$output"
            warn "APT 下载阶段遇到 HTTP 404，启动一次受限的软件源恢复。"
            apt_recover_404 "$WORK_DIR/apt-install.last"
            apt_update

            # 重新按原渠道核对已固定版本的候选包，再用新版本进行第二次模拟和安装。
            # 局部队列只供本次重试使用，普通基础依赖仍按包名安装。
            local -a DOCKER_PACKAGES=()
            for package in "${packages[@]}"; do
                case "$package" in
                    docker-compose=*|docker-compose-v2=*)
                        queue_distro_compose ;;
                    docker.io=*|docker-cli=*|docker-buildx=*)
                        queue_dist "${package%%=*}" || die "刷新后找不到 ${package%%=*} 的发行版候选包。" ;;
                    docker-ce=*|docker-ce-cli=*|containerd.io=*|docker-compose-plugin=*|docker-buildx-plugin=*)
                        queue_ce "${package%%=*}" || die "刷新后找不到 ${package%%=*} 的 Docker CE 候选包。" ;;
                    *) DOCKER_PACKAGES+=("$package") ;;
                esac
            done
            (( ${#DOCKER_PACKAGES[@]} > 0 )) || die "刷新后没有可验证的新增安装计划。"
            packages=("${DOCKER_PACKAGES[@]}")
            continue
        fi

        if (( !VERBOSE )); then show_error_log "$output"; fi
        apt_failure_hint "$output"
        if (( !IN_TRANSACTION )); then
            die "APT 下载失败（${packages[*]}），本次未进入安装事务。"
        fi
        die "APT 安装失败（${packages[*]}），已完成的安装不会自动回滚。"
    done

    while read -r package arch old target; do
        state="$(dpkg-query -W -f='${Status} ${Version} ${Architecture}\n' "$package:$arch" 2>>"$LOG_FILE")" ||
            die "安装后无法查询 $package。"
        [[ "$state" == "install ok installed $target $arch" ]] ||
            die "安装后 $package 的状态、版本或架构与计划不符，已停止后续安装。"
    done < "$APT_GUARD_DIR/plan"
    check_dpkg_state ||
        die "安装完成，但 APT 软件包状态检查未通过。"
    IN_TRANSACTION=0
    INSTALL_COUNT=$((INSTALL_COUNT + count))
    UPGRADE_COUNT=$((UPGRADE_COUNT + upgrades))
    ok "已新增 $count 个软件包，升级 $upgrades 个必要依赖。"
}

# ── CentOS 临时软件源 ──────────────────────────────────

find_rpm_python() {
    local candidate
    if [[ "$PKG_MANAGER" == "YUM" ]]; then
        for candidate in \
            /usr/bin/python2 \
            /usr/bin/python2.7 \
            /usr/bin/python; do
            if [[ -x "$candidate" ]] &&
                "$candidate" -Es -c 'import yum, rpm' \
                    >/dev/null 2>&1; then
                RPM_PYTHON="$candidate"
                return 0
            fi
        done
        die "缺少 YUM 原生 Python 模块，无法验证安装事务。"
    fi
    for candidate in \
        /usr/libexec/platform-python \
        /usr/bin/python3 \
        /usr/bin/python3.12 \
        /usr/bin/python3.11 \
        /usr/bin/python3.9; do
        if [[ -x "$candidate" ]] &&
            "$candidate" -Es -c \
                'import dnf, dnf.transaction, rpm' \
                >/dev/null 2>&1; then
            RPM_PYTHON="$candidate"
            return 0
        fi
    done
    die "缺少 DNF 4 原生 Python 模块，无法验证安装事务。"
}

find_centos_key() {
    local key
    if [[ "$OS_MAJOR" == "7" ]]; then
        for key in \
            "/etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-7-$ARCH" \
            /etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-7; do
            if [[ -f "$key" && ! -L "$key" ]]; then
                printf '%s\n' "$key"
                return 0
            fi
        done
    else
        for key in \
            /etc/pki/rpm-gpg/RPM-GPG-KEY-centosofficial \
            /etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-Official \
            /etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-8; do
            if [[ -f "$key" && ! -L "$key" ]]; then
                printf '%s\n' "$key"
                return 0
            fi
        done
    fi
    return 1
}

write_vault_repo() {
    local id="$1"
    local name="$2"
    local url="$3"
    local key="$4"
    cat >> "$RPM_REPO_DIR/centos-vault.repo" <<EOF

[$id]
name=$name
baseurl=$url
enabled=1
gpgcheck=1
gpgkey=file://$key
sslverify=1
skip_if_unavailable=0
metadata_expire=3600
EOF
}

setup_centos_vault() {
    local key vault
    key="$(find_centos_key)" ||
        die "未找到 CentOS 官方 RPM 公钥。"
    validate_root_file "$key"
    : > "$RPM_REPO_DIR/centos-vault.repo"
    case "$OS_VARIANT:$OS_MAJOR" in
        centos-linux:7)
            if [[ "$ARCH" == "x86_64" ]]; then
                vault="https://vault.centos.org/7.9.2009"
            else
                vault="https://vault.centos.org/altarch/7.9.2009"
            fi
            write_vault_repo \
                "deps-base" \
                "CentOS 7 - Base" \
                "$vault/os/$ARCH/" \
                "$key"
            write_vault_repo \
                "deps-updates" \
                "CentOS 7 - Updates" \
                "$vault/updates/$ARCH/" \
                "$key"
            write_vault_repo \
                "deps-extras" \
                "CentOS 7 - Extras" \
                "$vault/extras/$ARCH/" \
                "$key"
            ;;
        centos-linux:8)
            vault="https://vault.centos.org/8.5.2111"
            write_vault_repo \
                "deps-baseos" \
                "CentOS 8 - BaseOS" \
                "$vault/BaseOS/$ARCH/os/" \
                "$key"
            write_vault_repo \
                "deps-appstream" \
                "CentOS 8 - AppStream" \
                "$vault/AppStream/$ARCH/os/" \
                "$key"
            write_vault_repo \
                "deps-extras" \
                "CentOS 8 - Extras" \
                "$vault/extras/$ARCH/os/" \
                "$key"
            ;;
        centos-stream:8)
            vault="https://vault.centos.org/8-stream"
            write_vault_repo \
                "deps-baseos" \
                "CentOS Stream 8 - BaseOS" \
                "$vault/BaseOS/$ARCH/os/" \
                "$key"
            write_vault_repo \
                "deps-appstream" \
                "CentOS Stream 8 - AppStream" \
                "$vault/AppStream/$ARCH/os/" \
                "$key"
            write_vault_repo \
                "deps-extras" \
                "CentOS Stream 8 - Extras" \
                "$vault/extras/$ARCH/os/" \
                "$key"
            ;;
        *)
            die "当前系统不适用 CentOS Vault 软件源。"
            ;;
    esac
    chmod 0644 "$RPM_REPO_DIR/centos-vault.repo"
    SOURCE_MODE="CentOS Vault（临时）"
    info "正在使用 CentOS Vault 官方归档源。"
}

setup_centos_current_repos() {
    local file count=0
    validate_root_dir /etc/yum.repos.d
    for file in /etc/yum.repos.d/*.repo; do
        [[ -f "$file" ]] || continue
        if grep -Eiq \
            '^[[:space:]]*\[(baseos|appstream|extras-common|extras|crb)\][[:space:]]*$' \
            "$file"; then
            validate_root_file "$file"
            cp -- "$file" \
                "$RPM_REPO_DIR/$(basename "$file")" ||
                die "无法读取 CentOS 软件源配置（$file）"
            count=$((count + 1))
        fi
    done
    (( count > 0 )) ||
        die "未找到 CentOS Stream 的系统软件源。"
    SOURCE_MODE="CentOS Stream 系统源"
}

# ── YUM 与 DNF 原生事务检查 ──────────────────────────────────

create_rpm_helper() {
    cat > "$RPM_HELPER" <<'PYTHON'
# -*- coding: utf-8 -*-

from __future__ import print_function

import os
import sys
import traceback
import collections
import re
from fnmatch import fnmatchcase

import rpm

MANAGER = os.environ["DEPS_MANAGER"]
REPOSDIR = os.environ["DEPS_REPOSDIR"]
CACHEDIR = os.environ["DEPS_CACHEDIR"]
RELEASEVER = os.environ["DEPS_RELEASEVER"]
ARCH = os.environ["DEPS_ARCH"]
VAULT = os.environ["DEPS_VAULT"] == "1"
PLAN_FILE = os.environ["DEPS_PLAN_FILE"]
VERBOSE = os.environ.get("DEPS_VERBOSE", "0") == "1"

MODE = sys.argv[1]
REQUESTED = sys.argv[2:]

DOCKER_REPO = "deps-docker-ce-stable"

DOCKER_NAMES = {
    "docker-ce",
    "docker-ce-cli",
    "containerd.io",
    "docker-compose-plugin",
    "docker-buildx-plugin",
    "docker-ce-rootless-extras",
    "docker-scan-plugin",
    "docker-model-plugin"
}


def fail(message):
    raise RuntimeError(message)


def snapshot():
    transaction = rpm.TransactionSet()
    records = collections.Counter()
    for header in transaction.dbMatch():
        name = str(header["name"])
        # Importing repository public keys adds gpg-pubkey
        # records, not application packages.
        if name == "gpg-pubkey":
            continue
        key = (
            name,
            str(header["epoch"] or 0),
            str(header["version"]),
            str(header["release"]),
            str(header["arch"])
        )
        records[key] += 1
    if not records:
        fail("RPM database returned no package records.")
    return records


def package_key(package):
    return (
        str(package.name),
        str(package.epoch or 0),
        str(package.version),
        str(package.release),
        str(package.arch)
    )


def package_source(package):
    if MANAGER == "YUM":
        return str(package.repoid)
    return str(package.reponame)


def fingerprint(packages):
    return sorted(
        (package_key(package), package_source(package))
        for package in packages
    )


# 只允许新装，以及同名、同架构、严格升版的一对更新动作。
# Python 2.7 (YUM 3) 和 Python 3 (DNF 4) 共用计划与结果检查。
PROTECTED = (
    "kernel*", "linux-firmware*", "grub*", "shim*", "dracut*", "efibootmgr",
    "systemd*", "libsystemd*", "initscripts*", "dbus*", "udev*", "kmod*",
    "centos*release*", "centos*repos*", "centos*gpg-keys*", "redhat-release*",
    "glibc*", "libgcc*", "libstdc++*", "rpm*", "yum*", "dnf*", "libdnf*",
    "python*-rpm*", "python*-dnf*", "platform-python*", "python", "python-libs",
    "python2*", "python3", "python3-libs", "python36", "ca-certificates",
    "git", "git-core", "curl", "curl-minimal", "openssh*", "sudo*", "pam*",
    "bash", "coreutils*", "util-linux*", "filesystem", "shadow-utils*",
    "NetworkManager*", "network-scripts*", "iproute*", "iptables*", "nftables*",
    "firewalld*", "selinux-policy*", "libselinux*", "policycoreutils*",
    "docker*", "moby*", "containerd*", "runc*", "podman*", "cri-o*",
    "buildah*", "containers-common*", "kube*"
)


def version_locks(base):
    # 不依赖插件是否已加载。也读取 versionlock.conf 指定的自定义列表。
    try:
        from configparser import RawConfigParser
    except ImportError:
        from ConfigParser import RawConfigParser
    paths = set(("/etc/dnf/plugins", "/etc/yum/pluginconf.d", "/etc/dnf/pluginconf.d"))
    extra = getattr(base.conf, "pluginconfpath", [])
    if isinstance(extra, (str, type(u""))):
        extra = extra.split(",")
    paths.update(extra or [])
    files = set()
    for directory in paths:
        filename = os.path.join(directory, "versionlock.conf")
        files.add(os.path.join(directory, "versionlock.list"))
        if not os.path.lexists(filename):
            continue
        config = RawConfigParser()
        if not config.read(filename):
            fail("Cannot read versionlock config: " + filename)
        if config.has_option("main", "locklist"):
            path = config.get("main", "locklist").strip()
            if not os.path.isabs(path) or "$" in path or not os.path.isfile(path):
                fail("Cannot verify versionlock list: " + path)
            files.add(path)
    locks = set()
    for path in files:
        if not os.path.lexists(path):
            continue
        with open(path) as handle:
            for line in handle:
                entry = line.split("#", 1)[0].strip().lstrip("!")
                if entry:
                    locks.add(re.sub(r"^[0-9]+:", "", entry))
    return locks


def is_locked(name, locks):
    for pattern in locks:
        # YUM 的前置 epoch 已在读表时去除。完整条目从右拆分，
        # 不能把 git-core-doc 的锁按字符串前缀套用到 git 或 git-core。
        if fnmatchcase(name, pattern):
            return True
        # name.arch 也可能带多个短横线；架构后缀本身不能证明前两段是版本号。
        pattern = re.sub(r"\.(?:x86_64|aarch64|ppc64le|s390x|i686|noarch|\*)$", "", pattern)
        if fnmatchcase(name, pattern):
            return True
        pieces = pattern.rsplit("-", 2)
        if len(pieces) == 3 and (
                re.match(r"^(?:[0-9*?]|\[)", pieces[1])
                or re.search(r"\.el[0-9]", pieces[2])):
            if fnmatchcase(name, pieces[0]):
                return True
            continue
        # 兼容 name-2.*、name-*。裸包名中的短横线属于包名。
        if "-" in pattern:
            stem, suffix = pattern.rsplit("-", 1)
            if fnmatchcase(name, stem) and re.match(r"^(?:[0-9*?]|\[)", suffix):
                return True
    return False


def yum_actions(base):
    import yum.constants as c
    groups = ([], [], [])
    for member in base.tsInfo.getMembers():
        state = member.output_state
        if state in (c.TS_INSTALL, c.TS_TRUEINSTALL):
            groups[0].append(member.po)
        elif state == c.TS_UPDATE:
            groups[1].append(member.po)
        elif state == c.TS_UPDATED:
            groups[2].append(member.po)
        else:
            fail("Forbidden YUM action: %s / %s" % (member.po, state))
    return groups


def dnf_actions(base):
    import dnf.transaction as c
    groups = ([], [], [])
    for item in base.transaction:
        if item.action == c.PKG_INSTALL:
            groups[0].append(item.pkg)
        elif item.action == c.PKG_UPGRADE:
            groups[1].append(item.pkg)
        elif item.action == c.PKG_UPGRADED:
            groups[2].append(item.pkg)
        else:
            fail("Forbidden DNF action: %s / %s" % (item.pkg, item.action))
    # remove_set 中只能出现已配对升级的旧版本。
    if (fingerprint(groups[0] + groups[1]) != fingerprint(base.transaction.install_set)
            or fingerprint(groups[2]) != fingerprint(base.transaction.remove_set)):
        fail("DNF action sets are inconsistent.")
    return groups


def action_fingerprint(groups):
    return tuple(fingerprint(group) for group in groups)


def yum_provides(package, req):
    # CentOS 7 的 git 等包会直接依赖 /usr/bin/perl，文件不一定列在 Provides。
    if req[0].startswith("/") and hasattr(package, "provides_for"):
        return package.provides_for(req)
    return package.checkPrco("provides", req)


def dnf_provider_groups(sack, req):
    # 仅展开无嵌套的 and / or。每一项的版本、epoch 和能力匹配交给 libdnf。
    # 条件依赖、嵌套和混合表达式仍不能单独作为必要升级的依据。
    text = str(req)
    if not text.startswith("("):
        groups = [[req]]
    else:
        if not text.endswith(")"):
            return
        body = " ".join(text[1:-1].split())
        op = " or " if " or " in body else " and "
        parts = body.split(op)
        if len(parts) < 2 or not all(re.match(
                r"^[A-Za-z0-9_./+:~-]+(?:\([A-Za-z0-9_./+:~-]*\))*"
                r"(?: (?:<=|>=|=|<|>) [A-Za-z0-9_+.:~^-]+)?$",
                part) for part in parts):
            return
        groups = [parts] if op == " or " else [[part] for part in parts]
    for group in groups:
        keys = set()
        for dep in group:
            keys.update(package_key(p) for p in sack.query().filter(provides=dep))
        yield keys


def required_changes(base, packages, before):
    # 从用户要补装的包出发，跟踪 RPM 的强依赖（包括带版本的能力）。
    # 已有提供者能满足需求，或者本次有多个可选提供者时，不能据此放行升级。
    incoming = dict((package_key(p), p) for p in packages)
    reached = set(REQUESTED)
    queue = [p for p in packages if p.name in reached]
    while queue:
        parent = queue.pop()
        for req in parent.requires:
            if MANAGER == "YUM":
                if base.rpmdb.getProvides(*req):
                    continue
                groups = [set(package_key(p) for p in packages if yum_provides(p, req))]
            else:
                groups = dnf_provider_groups(base.sack, req)
            for providers in groups:
                if any(key in before for key in providers):
                    continue
                choices = [incoming[key] for key in providers if key in incoming]
                if len(choices) == 1 and choices[0].name not in reached:
                    reached.add(choices[0].name)
                    queue.append(choices[0])
                    if VERBOSE:
                        print("  %s -> %s (%s)" % (parent.name, choices[0].name, req))
    return reached


def plan_notice(text):
    # fd 3 用于在 RPM 写入前向终端显示计划，详细日志另行保存。
    os.write(3, (u"  [信息]  " + text + u"\n").encode("utf-8"))


def check_plan(base, actions, before):
    added, updates, retired = actions
    packages = added + updates
    old_names = collections.Counter()
    old_arches = collections.Counter()
    for key, count in before.items():
        old_names[key[0]] += count
        old_arches[(key[0], key[4])] += count
    if not added or not set(REQUESTED).issubset(set(p.name for p in added)):
        fail("Requested packages must all be new installations.")
    previous = dict((p.name, package_key(p)) for p in retired)
    if (len(previous) != len(retired) or len(retired) != len(updates)
            or set(previous) != set(p.name for p in updates)):
        fail("Unpaired RPM update or removal.")
    locks = version_locks(base)
    protected = getattr(base.conf, "protected_packages", []) or []
    if isinstance(protected, (str, type(u""))):
        protected = re.split(r"[,\s]+", protected)
    protected = PROTECTED + tuple(protected)
    names = set()
    expected = before.copy()
    for package in packages:
        key = package_key(package)
        name, epoch, version, release, arch = key
        source = package_source(package)
        if name in names or arch not in (ARCH, "noarch"):
            fail("Duplicate name or unexpected architecture: " + name)
        names.add(name)
        if (name in DOCKER_NAMES) != (source == DOCKER_REPO):
            fail("Unexpected package source: %s / %s" % (name, source))
        if is_locked(name, locks):
            fail("Blocked by versionlock: " + name)
        tags = re.findall(r"(?:^|[._+~])el([0-9]+)", release)
        if any(tag != RELEASEVER for tag in tags):
            fail("Cross-release package: " + str(package))
        if name in previous:
            old = previous[name]
            # 非本机架构的同名记录原样保留，仍逐项核对安装前后的 RPM 数据库。
            if old_arches[(name, arch)] != 1 or before[old] != 1 or old[4] != arch:
                fail("Installed RPM or architecture mismatch: " + name)
            if any(fnmatchcase(name, pat) for pat in protected):
                fail("Protected package: " + name)
            oldtags = re.findall(r"(?:^|[._+~])el([0-9]+)", old[3])
            if not tags or not oldtags or any(t != RELEASEVER for t in oldtags):
                fail("Cannot verify current CentOS release: " + name)
            if rpm.labelCompare(old[1:4], key[1:4]) >= 0:
                fail("Downgrade or reinstall: " + name)
            del expected[old]
        elif name in old_names:
            fail("Unexpected replacement or parallel install: " + name)
        expected[key] += 1
    if updates:
        unproven = set(previous) - required_changes(base, packages, before)
        if unproven:
            details = ["%s (%s:%s-%s -> %s:%s-%s)" %
                       ((p.name,) + previous[p.name][1:4] + package_key(p)[1:4])
                       for p in updates if p.name in unproven]
            fail("No mandatory dependency for: %s. Requested: %s" %
                 (", ".join(sorted(details)), ", ".join(REQUESTED)))
    with open(PLAN_FILE, "w") as output:
        for package in packages:
            name = package.name
            action = "upgrade" if name in previous else "install"
            output.write("%s\t%s\t%s\t%s\n" % (
                action, name, str(package), package_source(package)))
            print("  %s %s [%s]" % (action, package, package_source(package)))
            if action == "upgrade":
                old = previous[name]
                new = package_key(package)
                change = "%s  %s:%s-%s -> %s:%s-%s" % (
                    name, old[1], old[2], old[3], new[1], new[2], new[3])
                print("  " + change)
                plan_notice(u"必要依赖升级  " + change)
    plan_notice(u"计划新增 %d 个软件包，升级 %d 个必要依赖。" %
                (len(added), len(updates)))
    sys.stdout.flush()
    return expected, locks


def check_result(expected):
    after = snapshot()
    if after != expected:
        fail("RPM result differs from approved transaction. Missing: %s; unexpected: %s" %
             (list((expected - after).keys())[:10], list((after - expected).keys())[:10]))


def recheck(base, before, approved, current, locks):
    if snapshot() != before:
        fail("RPM database changed after transaction approval.")
    if action_fingerprint(current) != approved or version_locks(base) != locks:
        fail("RPM transaction or package locks changed before execution.")



def key_callback(*args, **kwargs):
    # Only root-controlled repository configurations are used.
    # The Docker repository public key is fingerprint-checked
    # before the repository is configured.
    return True


def mark_committing():
    # The optional plugin may be skipped only before a transaction has started.
    with open(PLAN_FILE + ".commit", "w") as marker:
        marker.write("commit\n")


def yum_run():
    import yum
    import yum.constants

    # YUM 3 的 processTransaction 不转交底层 RPM 事务的结果。
    class InstallBase(yum.YumBase):
        def runTransaction(self, *args, **kwargs):
            result = yum.YumBase.runTransaction(self, *args, **kwargs)
            if getattr(result, "return_code", 0) != 0:
                fail("YUM transaction returned an error.")
            return result

    base = InstallBase()
    locked = False
    try:
        base.preconf.init_plugins = False
        base.preconf.debuglevel = 2 if VERBOSE else 0
        base.preconf.errorlevel = 2
        conf = base.conf
        conf.reposdir = [REPOSDIR]
        conf.cachedir = CACHEDIR
        conf.assumeyes = True
        conf.gpgcheck = True
        conf.obsoletes = False
        conf.skip_broken = False
        conf.exactarch = True
        conf.keepcache = False
        if hasattr(conf, "retries"):
            conf.retries = 3
        base.doLock()
        locked = True
        allowed_repos = {
            "deps-base",
            "deps-updates",
            "deps-extras",
            DOCKER_REPO
        }
        enabled = base.repos.listEnabled()
        if not enabled:
            fail("No enabled YUM repository.")
        for repo in enabled:
            if repo.id not in allowed_repos:
                fail("Unexpected YUM repository: " + repo.id)
            if not repo.gpgcheck:
                fail("GPG check is disabled: " + repo.id)
            repo.skip_if_unavailable = False
        base.doRepoSetup()
        base.doSackSetup()
        base.doRpmDBSetup()
        before = snapshot()
        old_names = set(item[0] for item in before)
        for name in REQUESTED:
            if name in old_names:
                fail("Package already installed: " + name)
            candidates = [
                package
                for package in base.pkgSack.searchNevra(name=name)
                if package.arch in (ARCH, "noarch")
            ]
            if name in DOCKER_NAMES:
                candidates = [
                    package for package in candidates
                    if package.repoid == DOCKER_REPO
                ]
            else:
                candidates = [
                    package for package in candidates
                    if package.repoid != DOCKER_REPO
                ]
            if not candidates:
                fail("No suitable package candidate: " + name)
            selected = base.bestPackagesFromList(candidates)
            if not selected:
                fail("Cannot select package candidate: " + name)
            base.install(po=selected[0])
        result, messages = base.buildTransaction()
        if result != 2:
            fail("YUM dependency resolution failed: " +
                 "; ".join(str(item) for item in messages))
        actions = yum_actions(base)
        packages = actions[0] + actions[1]
        expected, locks = check_plan(base, actions, before)
        approved = action_fingerprint(actions)
        errors = base.downloadPkgs(packages)
        if errors:
            fail("RPM download failed: " + str(errors))
        for package in packages:
            result, message = base.sigCheckPkg(package)
            if result == 1:
                # CentOS 7 的 YUM 3 用第二个位置参数接收 askcb。
                base.getKeyForPackage(package, key_callback)
                result, message = base.sigCheckPkg(package)
            if result != 0:
                fail("RPM signature verification failed: %s / %s" %
                     (package, message))
        recheck(base, before, approved, yum_actions(base), locks)
        mark_committing()
        result = base.processTransaction()
        if hasattr(result, "return_code"):
            if result.return_code != 0:
                fail("YUM transaction returned an error.")
        check_result(expected)
        return 0
    finally:
        try:
            base.closeRpmDB()
        except Exception:
            pass
        if locked:
            try:
                base.doUnlock()
            except Exception:
                pass


def dnf_run():
    import dnf
    import dnf.transaction
    import libdnf.transaction
    base = dnf.Base()
    try:
        conf = base.conf
        conf.read()
        conf.reposdir = [REPOSDIR]
        conf.cachedir = CACHEDIR
        # Keep DNF's normal persistdir, RPM database and history.
        conf.substitutions["releasever"] = RELEASEVER
        conf.substitutions["basearch"] = ARCH
        conf.substitutions["arch"] = ARCH
        if not VAULT:
            conf.substitutions["stream"] = RELEASEVER + "-stream"
        conf.assumeyes = True
        conf.gpgcheck = True
        conf.install_weak_deps = False
        conf.obsoletes = False
        conf.best = True
        # 计划复核后若已有其他事务占锁，立即停止，避免无限等待后执行过时的计划。
        conf.exit_on_lock = True
        conf.retries = 3
        conf.timeout = 30
        base.read_all_repos()
        if VAULT:
            allowed_repos = {
                "deps-baseos",
                "deps-appstream",
                "deps-extras",
                DOCKER_REPO
            }
        else:
            allowed_repos = {
                "baseos",
                "appstream",
                "extras-common",
                "extras",
                "crb",
                DOCKER_REPO
            }
        enabled = []
        for repo in list(base.repos.values()):
            if repo.id not in allowed_repos:
                repo.disable()
                continue
            if not repo.enabled:
                continue
            if not repo.gpgcheck:
                fail("GPG check is disabled: " + repo.id)
            repo.skip_if_unavailable = False
            repo.sslverify = True
            enabled.append(repo.id)
        if not enabled:
            fail("No enabled DNF repository.")
        if not VAULT:
            if "baseos" not in enabled:
                fail("BaseOS is not enabled.")
            if "appstream" not in enabled:
                fail("AppStream is not enabled.")
        base.fill_sack(
            load_system_repo=True,
            load_available_repos=True
        )
        before = snapshot()
        old_names = set(item[0] for item in before)
        for name in REQUESTED:
            if name in old_names:
                fail("Package already installed: " + name)
            query = (
                base.sack.query()
                .available()
                .filter(name=name, arch=[ARCH, "noarch"])
            )
            if name in DOCKER_NAMES:
                query = query.filter(reponame=DOCKER_REPO)
            else:
                query = query.filter(
                    reponame__neq=DOCKER_REPO
                )
            candidates = list(query.latest())
            if not candidates:
                fail("No suitable package candidate: " + name)
            native = [
                package for package in candidates
                if package.arch == ARCH
            ]
            selected = max(native or candidates)
            base.package_install(selected, strict=True)
        base.resolve(allow_erasing=False)
        actions = dnf_actions(base)
        packages = actions[0] + actions[1]
        expected, locks = check_plan(base, actions, before)
        approved = action_fingerprint(actions)
        base.download_packages(packages)
        for package in packages:
            result, message = base.package_signature_check(
                package
            )
            if result == 1:
                # DNF 的 assumeyes 会自动接受待导入的公钥。仅在缺少密钥时检查其来源。
                repo = base.repos[package.reponame]
                if any(not url.lower().startswith(("file://", "https://")) for url in repo.gpgkey):
                    fail("Unsafe DNF GPG key URL in repository: " + repo.id)
                base.package_import_key(
                    package,
                    key_callback
                )
                result, message = base.package_signature_check(
                    package
                )
            if result != 0:
                fail("RPM signature verification failed: %s / %s" %
                     (package, message))
        recheck(base, before, approved, dnf_actions(base), locks)
        # DNF performs the RPM transaction using its native lock.
        # Do not create a second independent RPM database.
        mark_committing()
        base.do_transaction()
        # DNF 4 可能正常返回历史记录 ID，但单个 RPM 项已标为失败。
        for item in base.transaction:
            if item.state == libdnf.transaction.TransactionItemState_ERROR:
                fail("DNF transaction failed: " + str(item))
        check_result(expected)
        return 0
    finally:
        base.close()


def main():
    if MODE != "install":
        fail("Unsupported operation.")
    if not REQUESTED:
        fail("No requested package.")
    if MANAGER == "YUM":
        return yum_run()
    if MANAGER == "DNF":
        return dnf_run()
    fail("Unsupported package manager.")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(
            "RPM transaction rejected: %s" % str(exc),
            file=sys.stderr
        )
        if VERBOSE:
            traceback.print_exc()
        sys.exit(1)
PYTHON
    chmod 0600 "$RPM_HELPER"
}

prepare_rpm() {
    (( !RPM_READY )) || return 0
    (( !CHECK_ONLY )) ||
        die "仅检查模式禁止初始化安装仓库。"
    (( RPM_AUDIT_AVAILABLE )) ||
        die "无法验证 RPM 依赖状态，不执行软件包安装。"
    (( OS_MAJOR >= 7 )) || die "CentOS $OS_MAJOR 缺少兼容的自动安装环境，请用 --check 检查现有依赖。"
    command_exists comm || die "缺少 RPM 校验命令 comm。"
    find_rpm_python
    RPM_REPO_DIR="$WORK_DIR/repos"
    RPM_CACHE_DIR="$WORK_DIR/rpm-cache"
    RPM_HELPER="$WORK_DIR/rpm-transaction.py"
    mkdir -p "$RPM_REPO_DIR" "$RPM_CACHE_DIR"
    chmod 0700 "$RPM_REPO_DIR" "$RPM_CACHE_DIR"
    if (( RPM_USE_VAULT )); then
        setup_centos_vault
    else
        setup_centos_current_repos
    fi
    create_rpm_helper
    RPM_READY=1
}

rpm_helper() {
    DEPS_MANAGER="$PKG_MANAGER" \
    DEPS_REPOSDIR="$RPM_REPO_DIR" \
    DEPS_CACHEDIR="$RPM_CACHE_DIR" \
    DEPS_RELEASEVER="$OS_MAJOR" \
    DEPS_ARCH="$ARCH" \
    DEPS_VAULT="$RPM_USE_VAULT" \
    DEPS_PLAN_FILE="$WORK_DIR/rpm-plan" \
    DEPS_VERBOSE="$VERBOSE" \
        "$RPM_PYTHON" -Es "$RPM_HELPER" "$@"
}

rpm_refresh_metadata_after_404() {
    if [[ "$PKG_MANAGER" == "YUM" ]]; then
        yum -q --noplugins --setopt=exit_on_lock=1 \
            --setopt="cachedir=$RPM_CACHE_DIR" \
            --setopt="reposdir=$RPM_REPO_DIR" \
            clean metadata >> "$LOG_FILE" 2>&1
    else
        dnf -q --noplugins --setopt=exit_on_lock=1 \
            --setopt="cachedir=$RPM_CACHE_DIR" \
            --setopt="reposdir=$RPM_REPO_DIR" \
            clean metadata >> "$LOG_FILE" 2>&1
    fi
}

rpm_install_safe() {
    local packages=("$@")
    local output before after
    local count upgrades package attempt summary
    local rc=0
    (( $# > 0 )) || return 0
    (( !CHECK_ONLY )) ||
        die "仅检查模式禁止安装软件包。"
    prepare_rpm
    before="$WORK_DIR/rpm-audit.before"
    after="$WORK_DIR/rpm-audit.after"
    rpm_audit_snapshot "$before" ||
        die "无法确认安装前的 RPM 依赖状态。"
    output="$(mktemp "$WORK_DIR/rpm-output.XXXXXXXX")" ||
        die "无法创建 RPM 安装日志。"
    info "正在核对 $PKG_MANAGER 安装计划并安装缺失的软件包…"
    for attempt in 1 2; do
        rc=0
        rm -f -- "$WORK_DIR/rpm-plan" "$WORK_DIR/rpm-plan.commit"
        if (( OPTIONAL )); then
            rpm_helper install "${packages[@]}" 3>&4 > "$output" 2>&1 || rc=$?
        else
            rpm_helper install "${packages[@]}" 3>&1 > "$output" 2>&1 || rc=$?
        fi
        cat "$output" >> "$LOG_FILE"
        if (( VERBOSE )); then redact_log < "$output"; fi
        if (( rc == 0 )); then break; fi
        if (( rc >= 128 )); then exit "$rc"; fi

        # RPM helper 在下载完成并通过签名校验后才创建 commit 标记。
        # 只有尚未进入 RPM 写事务、且明确是 HTTP 404 时才刷新元数据重试。
        if (( attempt == 1 )) &&
            [[ ! -e "$WORK_DIR/rpm-plan.commit" ]] &&
            grep -Eiq '(HTTP Error|Status code:|returned error:|HTTP/[0-9.]+)[[:space:]]+404([^0-9]|$)|(^|[[:space:]]|\[)404[[:space:]]+Not Found' "$output"; then
            warn "$PKG_MANAGER 下载阶段遇到 HTTP 404，正在清理临时仓库元数据并重试；若仓库使用 mirrorlist/metalink，将重新选择镜像。"
            rpm_refresh_metadata_after_404 ||
                die "$PKG_MANAGER 元数据刷新失败，已停止重试。"
            continue
        fi

        if (( !VERBOSE )); then show_error_log "$output"; fi
        if grep -Fq 'No suitable package candidate:' "$output"; then
            die "$OS_PRETTY / $ARCH 对应的软件源缺少所需软件包。"
        elif grep -Fq 'Blocked by versionlock:' "$output"; then
            die "安装计划涉及版本锁定的软件包，请核对上方包名和 versionlock 列表。"
        elif grep -Fq 'Unsafe DNF GPG key URL' "$output"; then
            die "DNF 仓库公钥来源不安全，请核实仓库配置并使用本地可信密钥或 HTTPS 地址。"
        elif grep -Eiq 'already locked by [0-9]+|another copy is running as pid [0-9]+' "$output"; then
            die "$PKG_MANAGER 正被其他进程占用，请等待其结束后重试。"
        elif grep -Fq 'No mandatory dependency for:' "$output"; then
            die "无法证明上方升级是补装 ${packages[*]} 所必需的，本次计划未执行。"
        fi
        if [[ -e "$WORK_DIR/rpm-plan.commit" ]]; then
            die "$PKG_MANAGER 事务执行或复核失败，系统可能已有部分变更，请检查软件包状态。"
        fi
        die "$PKG_MANAGER 安装失败或事务未通过安全检查。"
    done
    [[ -s "$WORK_DIR/rpm-plan" ]] ||
        die "未获得可验证的 RPM 安装计划。"
    summary="$(awk -F '\t' '
        NF!=4 || seen[$2]++ {exit 1}
        $1=="install" {added++; next}
        $1=="upgrade" {updated++; next}
        {exit 1}
        END {print added+0, updated+0}
    ' "$WORK_DIR/rpm-plan")" || die "RPM 安装计划记录不完整。"
    read -r count upgrades <<< "$summary"
    (( count > 0 )) || die "RPM 安装事务为空。"
    IN_TRANSACTION=1
    for package in "${packages[@]}"; do
        pkg_installed "$package" ||
            die "安装后无法验证 $package。"
    done
    check_rpm_database ||
        die "安装后 RPM 数据库读取失败。"
    rpm_audit_snapshot "$after" ||
        die "安装后无法检查 RPM 依赖状态。"
    compare_rpm_audit "$before" "$after"
    RPM_AUDIT_COUNT="$(
        awk 'END {print NR+0}' "$after"
    )"
    if (( RPM_AUDIT_COUNT > 0 )); then
        RPM_AUDIT_STATUS="已有 $RPM_AUDIT_COUNT 条诊断记录"
    else
        RPM_AUDIT_STATUS="未发现异常"
    fi
    rm -f -- "$WORK_DIR/rpm-plan.commit"
    IN_TRANSACTION=0
    INSTALL_COUNT=$((INSTALL_COUNT + count))
    UPGRADE_COUNT=$((UPGRADE_COUNT + upgrades))
    rm -f -- "$output"
    ok "已新增 $count 个软件包，升级 $upgrades 个必要依赖，未发现新增依赖问题。"
}

# ── 统一安装入口 ──────────────────────────────────

install_packages() {
    (( $# > 0 )) || return 0
    if [[ "$OS_FAMILY" == "deb" ]]; then
        apt_install_safe "$@"
    else
        rpm_install_safe "$@"
    fi
}

# ── 仓库密钥与 Docker 软件源 ──────────────────────────────────

download_https_file() {
    local url="$1"
    local destination="$2"
    run_logged "下载官方仓库公钥" \
        curl -q \
            -fsSL \
            --retry 3 \
            --retry-delay 2 \
            --connect-timeout 10 \
            --max-time 90 \
            --proto '=https' \
            --proto-redir '=https' \
            --tlsv1.2 \
            "$url" \
            -o "$destination" ||
        die "下载官方仓库公钥失败。"
    [[ -s "$destination" ]] ||
        die "下载的公钥文件为空。"
}

find_gpg() {
    if command_exists gpg; then
        printf '%s\n' "gpg"
    elif command_exists gpg2; then
        printf '%s\n' "gpg2"
    else
        return 1
    fi
}

validate_gpg_key() {
    local file="$1" expected="$2" exported="$3"
    local gpg home details
    local -a args
    [[ -s "$file" && -f "$file" && ! -L "$file" ]] || return 1
    # 已保存的 .gpg 可能是二进制密钥环，同样只接受唯一且指纹匹配的主密钥。
    if [[ "$file" != *.gpg ]]; then
        grep -qx -- '-----BEGIN PGP PUBLIC KEY BLOCK-----' "$file" || return 1
        grep -qx -- '-----END PGP PUBLIC KEY BLOCK-----' "$file" || return 1
    fi
    gpg="$(find_gpg)" || return 1
    home="$(mktemp -d "$WORK_DIR/gpg.XXXXXXXX")" || return 1
    chmod 0700 "$home" || return 1
    # 直接读取临时公钥环，避免导入用户密钥环或依赖 gpg-agent。
    args=(timeout -k 2 20 "$gpg" --no-options --batch --no-tty --homedir "$home")
    "${args[@]}" --dearmor --output "$home/download.gpg" "$file" >> "$LOG_FILE" 2>&1 ||
        return 1
    args+=(--no-default-keyring --keyring "$home/download.gpg")
    details="$("${args[@]}" --with-colons --fingerprint --list-keys 2>> "$LOG_FILE")" ||
        return 1
    awk -F: -v expected="$expected" '
        $1=="pub" { pubs++; primary=1; next }
        $1=="sub" { primary=0 }
        $1=="fpr" && primary {
            if (toupper($10)==expected) valid++
            primary=0
        }
        END { exit !(pubs==1 && valid==1) }
    ' <<< "$details" || return 1
    if [[ "$exported" == *.asc ]]; then args+=(--armor); fi
    "${args[@]}" --export "$expected" > "$exported" 2>> "$LOG_FILE" || return 1
    [[ -s "$exported" ]]
}

prepare_docker_key() {
    local url="$1" expected="$2" destination="$3" file
    shift 3
    for file in "$@"; do
        if validate_gpg_key "$file" "$expected" "$destination"; then
            info "复用已核对指纹的 Docker 官方公钥。"
            return 0
        fi
    done
    download_https_file "$url" "$WORK_DIR/docker-download.asc"
    validate_gpg_key "$WORK_DIR/docker-download.asc" "$expected" "$destination" ||
        die "Docker 官方公钥指纹验证失败。"
}

remove_temporary_docker_entries() {
    local file tmp
    # 只修改临时复制的 APT 配置。
    # 系统原有 sources.list 和 sources.list.d 保持原样。
    for file in \
        "$APT_TEMP_DIR/sources.list" \
        "$APT_TEMP_DIR/sources.list.d/"*.list \
        "$APT_TEMP_DIR/sources.list.d/"*.sources; do
        [[ -f "$file" ]] || continue
        tmp="$(mktemp "$WORK_DIR/source-filter.XXXXXXXX")" ||
            die "无法创建软件源过滤文件。"
        case "$file" in
            *.sources)
                # Deb822 只处理 URIs 字段及其续行，混合段保留其他地址。
                awk '
                    function flush(   i) {
                        if (removed) {
                            if (!length(keep)) { n=0; return }
                            lines[first]="URIs: " keep
                        }
                        for (i=1; i<=n; i++)
                            if (!removed || !continuation[i]) print lines[i]
                        if (n) print ""
                        n=0
                    }
                    /^[ \t\r]*$/ {flush(); in_uri=removed=0; keep=""; next}
                    {
                        lines[++n]=$0
                        continuation[n]=0
                        if ($0 ~ /^[ \t\r]*#/) next
                        text=$0
                        if (tolower(text) ~ /^uris[ \t\r]*:/) {
                            in_uri=1; first=n
                            sub(/^[^:]*:/, "", text)
                        } else if (in_uri && text ~ /^[ \t\r]/) {
                            continuation[n]=1
                        } else { in_uri=0; next }
                        sub(/#.*/, "", text)
                        total=split(text, urls, /[ \t\r]+/)
                        for (i=1; i<=total; i++) {
                            if (!length(urls[i])) continue
                            if (tolower(urls[i]) ~ /^https?:\/\/download\.docker\.com\/linux\//)
                                removed=1
                            else keep=keep (keep=="" ? "" : " ") urls[i]
                        }
                    }
                    END {flush()}
                ' "$file" > "$tmp" ||
                    die "无法处理临时 Docker 软件源。"
                ;;
            *)
                # 传统格式只匹配可选方括号之后的源地址，不检查行尾注释。
                awk '
                    tolower($0) ~ /^[ \t\r]*deb(-src)?[ \t\r]+(\[[^]]*\][ \t\r]+)?https?:\/\/download\.docker\.com\/linux\// { next }
                    { print }
                ' "$file" > "$tmp" ||
                    die "无法处理临时 Docker 软件源。"
                ;;
        esac
        cat "$tmp" > "$file" ||
            die "无法写入临时 Docker 软件源。"
        rm -f -- "$tmp"
    done
}

# HTTP 404 / 410 才表示对应路径不存在。网络、TLS、签名错误均不得触发换源。
repo_resource_exists() {
    local url="$1" code rc=0
    code="$(curl -q -sSL --retry 2 --connect-timeout 10 --max-time 45 \
        --proto '=https' --proto-redir '=https' --tlsv1.2 \
        -o /dev/null -w '%{http_code}' "$url" 2>> "$LOG_FILE")" || rc=$?
    case "$rc" in
        0) ;;
        5|6) die "Docker 仓库或代理的 DNS 解析失败。" ;;
        28) die "访问 Docker 仓库超时。" ;;
        35|51|60|77) die "Docker 仓库 TLS 握手或证书校验失败。" ;;
        129|130|143) exit "$rc" ;;
        *) die "无法访问 Docker 仓库（curl 状态码 $rc）。" ;;
    esac
    log_message "HTTP $code $url"
    case "$code" in
        200) return 0 ;;
        404|410) return 1 ;;
        *) die "Docker 仓库返回 HTTP $code，已停止安装。" ;;
    esac
}

configure_apt_docker_repo() {
    local base key signed_by file
    (( !APT_DOCKER_READY )) || return 0
    [[ -n "$OS_CODENAME" ]] || die "缺少发行代号，无法选择对应的 Docker 仓库。"
    prepare_apt
    if [[ ! -x /usr/lib/apt/methods/https ]]; then
        (( !OPTIONAL )) || die "当前 APT 缺少 HTTPS 支持。"
        apt_install_safe apt-transport-https
        [[ -x /usr/lib/apt/methods/https ]] || die "APT 的 HTTPS 传输模块仍不可用。"
    fi
    info "正在验证 Docker 官方软件源…"
    base="https://download.docker.com/linux/$OS_ID"
    if ! find_gpg >/dev/null && dpkg --compare-versions "$APT_VERSION" lt 2.0; then
        (( !OPTIONAL )) || die "当前 APT 需要 GPG 验证公钥。"
        apt_install_safe gnupg
    fi
    if find_gpg >/dev/null; then
        signed_by="$APT_TEMP_DIR/keyrings/docker.gpg"
        prepare_docker_key "$base/gpg" "$DOCKER_APT_FPR" "$signed_by" \
            /etc/apt/keyrings/install-deps-docker-ce.{gpg,asc} \
            /etc/apt/keyrings/docker.{gpg,asc} /usr/share/keyrings/docker-archive-keyring.gpg
        chmod 0644 "$signed_by"
    else
        # 现代 APT 能同时限定密钥文件和主密钥指纹。仅有 ASCII 文件头不能作为验证依据。
        dpkg --compare-versions "$APT_VERSION" ge 2.0 || die "缺少 GPG，无法核对公钥。"
        key="$APT_TEMP_DIR/keyrings/docker.asc"
        for file in /etc/apt/keyrings/install-deps-docker-ce.asc /etc/apt/keyrings/docker.asc; do
            [[ -s "$file" && -f "$file" && ! -L "$file" ]] || continue
            grep -qx -- '-----BEGIN PGP PUBLIC KEY BLOCK-----' "$file" || continue
            cp -- "$file" "$key" || die "无法读取 Docker 公钥。"
            break
        done
        [[ -s "$key" ]] || download_https_file "$base/gpg" "$key"
        chmod 0644 "$key"
        signed_by="$key,$DOCKER_APT_FPR"
    fi
    # 用户的同名源文件中可能还有其他仓库。只创建、移除自己的临时条目。
    APT_DOCKER_LIST="$(mktemp "$APT_TEMP_DIR/sources.list.d/install-deps-docker-XXXXXXXX.list")" ||
        die "无法创建 Docker 临时软件源。"
    printf 'deb [arch=%s signed-by=%s] %s %s stable\n' \
        "$ARCH" "$signed_by" "$base" "$OS_CODENAME" > "$APT_DOCKER_LIST"
    chmod 0644 "$APT_DOCKER_LIST"
    APT_UPDATED=0
    apt_update
    APT_DOCKER_READY=1
    ok "Docker 官方仓库签名已验证。"
}

configure_rpm_docker_repo() {
    local key source
    (( !RPM_DOCKER_READY )) || return 0
    if [[ "$ARCH" == s390x ]]; then
        if ! repo_resource_exists "$DOCKER_RPM_BASE/$OS_MAJOR/$ARCH/stable/repodata/repomd.xml"; then
            die "Docker CentOS $OS_MAJOR 仓库没有 $ARCH 索引，请使用已验证的本机 Docker 安装。"
        fi
    fi
    prepare_rpm
    info "正在配置 Docker 官方软件源…"
    if ! find_gpg >/dev/null; then
        if pkg_installed gnupg2 ||
            pkg_installed gnupg2-minimal; then
            die "GPG 已登记安装，但公钥检查命令不可用。"
        fi
        (( !OPTIONAL )) || die "缺少公钥验证工具，跳过 Buildx。"
        info "正在补装公钥验证工具…"
        rpm_install_safe gnupg2
    fi
    key="$WORK_DIR/docker-rpm.asc"
    source="$RPM_REPO_DIR/install-deps-docker.repo"
    prepare_docker_key "$DOCKER_RPM_BASE/gpg" "$DOCKER_RPM_FPR" "$key" \
        /etc/pki/rpm-gpg/RPM-GPG-KEY-install-deps-docker-ce /etc/pki/rpm-gpg/RPM-GPG-KEY-docker
    chmod 0644 "$key"
    [[ ! -e "$source" ]] ||
        die "临时 Docker 软件源文件名称冲突。"
    cat > "$source" <<EOF
[deps-docker-ce-stable]
name=Docker CE Stable - $ARCH
baseurl=$DOCKER_RPM_BASE/$OS_MAJOR/$ARCH/stable
enabled=1
gpgcheck=1
gpgkey=file://$key
sslverify=1
skip_if_unavailable=0
metadata_expire=3600
EOF
    chmod 0644 "$source"
    RPM_DOCKER_READY=1
    ok "Docker 官方公钥指纹验证通过。"
}

configure_docker_repo() {
    (( !CHECK_ONLY )) ||
        die "仅检查模式禁止配置 Docker 软件源。"
    if [[ "$OS_FAMILY" == "deb" ]]; then
        configure_apt_docker_repo
    else
        configure_rpm_docker_repo
    fi
}

# 以不覆盖现有文件的方式持久化已验证的仓库文件。
persist_root_file() {
    local source="$1" destination="$2" mode="${3:-0644}"
    local directory="${destination%/*}" temporary
    [[ -f "$source" && ! -L "$source" && -s "$source" ]] ||
        die "持久化源文件无效：$source"
    [[ ! -L "$directory" ]] ||
        die "仓库配置目录是符号链接：$directory"
    if [[ ! -d "$directory" ]]; then
        mkdir -p -- "$directory" ||
            die "无法创建仓库配置目录：$directory"
        chown root:root "$directory" ||
            die "无法设置仓库配置目录所有者：$directory"
        chmod 0755 "$directory" ||
            die "无法设置仓库配置目录权限：$directory"
    fi
    validate_root_dir "$directory"

    if [[ -e "$destination" || -L "$destination" ]]; then
        validate_root_file "$destination"
        cmp -s -- "$source" "$destination" ||
            die "持久化目标已存在且内容不同，拒绝覆盖：$destination"
        return 0
    fi

    temporary="$(mktemp "$directory/.${destination##*/}.XXXXXXXX")" ||
        die "无法创建仓库配置临时文件：$destination"
    cp -- "$source" "$temporary" ||
        { rm -f -- "$temporary"; die "无法复制仓库配置：$destination"; }
    chown root:root "$temporary" ||
        { rm -f -- "$temporary"; die "无法设置仓库文件所有者：$destination"; }
    chmod "$mode" "$temporary" ||
        { rm -f -- "$temporary"; die "无法设置仓库文件权限：$destination"; }
    if ! ln -- "$temporary" "$destination"; then
        rm -f -- "$temporary"
        if [[ -f "$destination" && ! -L "$destination" ]] &&
            cmp -s -- "$source" "$destination"; then
            return 0
        fi
        die "无法安全创建持久化仓库文件：$destination"
    fi
    rm -f -- "$temporary"
    validate_root_file "$destination"
}

persist_apt_docker_repo() {
    local base key_source key_destination source_destination signed_by
    local targets target wanted parts file
    [[ -s "$APT_DOCKER_LIST" && -f "$APT_DOCKER_LIST" && ! -L "$APT_DOCKER_LIST" ]] || return 0

    base="https://download.docker.com/linux/$OS_ID"
    # 直接查询系统 APT 启用的二进制源，不使用本次安装的临时源。
    # shellcheck disable=SC2016  # $(URI) 由 apt-get 展开。
    if ! targets="$(apt-get indextargets --no-release-info --format '$(URI)' \
        'Identifier: Packages' 2>>"$LOG_FILE")"; then
        if (( OPTIONAL )); then
            die "已补装 Buildx，但无法读取系统 APT 源，未写入 Docker 仓库配置。"
        fi
        warn "无法读取系统 APT 源，未写入 Docker 仓库配置。"
        return 0
    fi
    # 二进制索引须同时匹配发行版、代号、stable 渠道和本机架构。
    wanted="${base#https://}/dists/$OS_CODENAME/stable/binary-$ARCH/Packages"
    while IFS= read -r target; do
        if [[ "$target" == "https://$wanted" || "$target" == "http://$wanted" ]]; then
            info "检测到系统已有 Docker 官方 APT 源，保留原配置。"
            return 0
        fi
    done <<< "$targets"

    if [[ -s "$APT_TEMP_DIR/keyrings/docker.gpg" ]]; then
        key_source="$APT_TEMP_DIR/keyrings/docker.gpg"
        key_destination="/etc/apt/keyrings/install-deps-docker-ce.gpg"
        signed_by="$key_destination"
    elif [[ -s "$APT_TEMP_DIR/keyrings/docker.asc" ]]; then
        key_source="$APT_TEMP_DIR/keyrings/docker.asc"
        key_destination="/etc/apt/keyrings/install-deps-docker-ce.asc"
        signed_by="$key_destination,$DOCKER_APT_FPR"
    else
        die "未找到已验证的 Docker APT 公钥，不能持久化仓库。"
    fi

    source_destination="/etc/apt/sources.list.d/install-deps-docker-ce.list"
    printf 'deb [arch=%s signed-by=%s] %s %s stable\n' \
        "$ARCH" "$signed_by" "$base" "$OS_CODENAME" \
        > "$WORK_DIR/docker-persist.list" ||
        die "无法生成 Docker 持久化 APT 源配置。"

    # 旧版本的源可能仍占用原文件名。另存当前版本，不修改原文件。
    if [[ -f "$source_destination" ]] && ! cmp -s -- "$WORK_DIR/docker-persist.list" "$source_destination"; then
        source_destination="/etc/apt/sources.list.d/install-deps-docker-ce-$OS_CODENAME-$ARCH.list"
    fi

    # 同一仓库的其他架构或渠道可能指定了不同的 Signed-By。先让本机 APT 合并解析。
    parts="$(mktemp -d "$WORK_DIR/apt-parts.XXXXXXXX")" || die "无法创建临时软件源目录。"
    for file in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
        [[ -f "$file" ]] || continue
        ln -s -- "$file" "$parts/${file##*/}" || die "无法读取现有 APT 源配置。"
    done
    if [[ ! -e "$source_destination" && ! -L "$source_destination" ]]; then
        cp -- "$WORK_DIR/docker-persist.list" "$parts/${source_destination##*/}" ||
            die "无法准备 Docker APT 源。"
        if ! apt-get indextargets --no-release-info -o "Dir::Etc::sourceparts=$parts" \
            'Identifier: Packages' >/dev/null 2>>"$LOG_FILE"; then
            if [[ -z "$APT_DOCKER_SOURCE_WARNING" ]]; then
                APT_DOCKER_SOURCE_WARNING="Docker APT 源与现有配置冲突，未写入新源，请核对 $OS_CODENAME / $ARCH 的仓库设置。"
                warn_repo_write "$APT_DOCKER_SOURCE_WARNING"
            fi
            return 0
        fi
    fi

    # 先检查两个目标，避免只写入一半配置。
    if [[ -e "$key_destination" || -L "$key_destination" ]]; then
        validate_root_file "$key_destination"
        cmp -s -- "$key_source" "$key_destination" ||
            die "Docker APT 密钥目标已存在且内容不同，拒绝覆盖。"
    fi
    if [[ -e "$source_destination" || -L "$source_destination" ]]; then
        validate_root_file "$source_destination"
        cmp -s -- "$WORK_DIR/docker-persist.list" "$source_destination" ||
            die "Docker APT 源目标已存在且内容不同，拒绝覆盖。"
    fi

    persist_root_file "$key_source" "$key_destination" 0644
    persist_root_file "$WORK_DIR/docker-persist.list" "$source_destination" 0644
    ok "Docker CE 官方 APT 仓库和已验证公钥已持久化。"
}

rpm_docker_repo_enabled() {
    local file
    for file in /etc/yum.repos.d/*.repo; do
        [[ -f "$file" ]] || continue
        # 按仓库段匹配启用状态和 baseurl，忽略注释及 gpgkey 等其他字段。
        if awk -v base="$DOCKER_RPM_BASE/" -v ver="$OS_MAJOR" -v arch="$ARCH" '
            /^[ \t\r]*[#;]/ { next }
            /^[ \t\r]*\[[^]]+\]/ {
                if (enabled && docker) found=1
                section=1; enabled=1; docker=0; next
            }
            section {
                sub(/^[ \t\r]+/, "")
                sub(/[ \t\r]+$/, "")
                if (tolower($0) ~ /^enabled[ \t\r]*=/) {
                    sub(/^[^=]*=[ \t\r]*/, "")
                    enabled=(tolower($1) ~ /^(1|yes|true|on)$/)
                } else if (tolower($0) ~ /^baseurl[ \t\r]*=/) {
                    sub(/^[^=]*=[ \t\r]*/, "")
                    # 兼容官方仓库的变量写法和已展开的固定路径。
                    docker=0
                    for (i=1; i<=NF && $i !~ /^[#;]/; i++) {
                        url=$i
                        gsub(/\$(\{releasever\}|releasever)/,ver,url)
                        gsub(/\$(\{basearch\}|basearch|\{arch\}|arch)/,arch,url)
                        sub(/\/+$/, "", url)
                        if (url==base ver "/" arch "/stable") docker=1
                    }
                }
            }
            END { exit !(found || (enabled && docker)) }
        ' "$file"; then return 0; fi
    done
    return 1
}

persist_rpm_docker_repo() {
    local key_source="$WORK_DIR/docker-rpm.asc"
    local key_destination="/etc/pki/rpm-gpg/RPM-GPG-KEY-install-deps-docker-ce"
    local source_destination="/etc/yum.repos.d/install-deps-docker-ce.repo"

    [[ -s "$key_source" && -s "$RPM_REPO_DIR/install-deps-docker.repo" ]] || return 0
    if rpm_docker_repo_enabled; then
        info "检测到系统已有 Docker 官方 RPM 源，保留原配置。"
        return 0
    fi

    local repo_id=deps-docker-ce-stable
    if [[ -f "$source_destination" ]]; then
        source_destination="/etc/yum.repos.d/install-deps-docker-ce-$OS_MAJOR-$ARCH.repo"
        repo_id="deps-docker-ce-stable-$OS_MAJOR-$ARCH"
    fi
    cat > "$WORK_DIR/docker-persist.repo" <<EOF
[$repo_id]
name=Docker CE Stable - $ARCH
baseurl=$DOCKER_RPM_BASE/$OS_MAJOR/$ARCH/stable
enabled=1
gpgcheck=1
gpgkey=file://$key_destination
sslverify=1
skip_if_unavailable=0
metadata_expire=3600
EOF
    chmod 0600 "$WORK_DIR/docker-persist.repo"

    if [[ -e "$key_destination" || -L "$key_destination" ]]; then
        validate_root_file "$key_destination"
        cmp -s -- "$key_source" "$key_destination" ||
            die "Docker RPM 密钥目标已存在且内容不同，拒绝覆盖。"
    fi
    if [[ -e "$source_destination" || -L "$source_destination" ]]; then
        validate_root_file "$source_destination"
        cmp -s -- "$WORK_DIR/docker-persist.repo" "$source_destination" ||
            die "Docker RPM 源目标已存在且内容不同，拒绝覆盖。"
    fi

    persist_root_file "$key_source" "$key_destination" 0644
    persist_root_file "$WORK_DIR/docker-persist.repo" "$source_destination" 0644
    if command_exists restorecon; then
        restorecon -F "$key_destination" "$source_destination" >/dev/null 2>&1 ||
            warn_repo_write "Docker 仓库文件已写入，但 SELinux 文件上下文未能自动刷新。"
    fi
    ok "Docker CE 官方 RPM 仓库和已验证公钥已持久化。"
}

persist_docker_repo() {
    (( !CHECK_ONLY )) || return 0
    [[ "$DOCKER_SOURCE" == ce ]] || return 0
    if [[ "$OS_FAMILY" == deb ]]; then
        persist_apt_docker_repo
    else
        persist_rpm_docker_repo
    fi
}

# ── Docker 候选来源与版本 ──────────────────────────────────

verify_apt_candidate() {
    local package="$1"
    local mode="$2"
    local policy candidate releases=/dev/null
    VERIFIED_VERSION=""
    # 重复源等警告不属于版本表，保留在日志中，避免误作候选来源。
    policy="$(apt_cache policy "$package" 2>>"$LOG_FILE")" ||
        die "无法查询 $package 的候选版本。"
    printf '%s\n' "$policy" >> "$LOG_FILE"
    candidate="$(
        awk '$1=="Candidate:" {print $2; exit}' <<< "$policy"
    )"
    if [[ -z "$candidate" || "$candidate" == "(none)" ]]; then
        if [[ -z "$policy" ||
              "$policy" == "N: Unable to locate package $package" ]]; then
            return 1
        fi
        if [[ "$candidate" == "(none)" &&
              ! "$policy" =~ (^|[[:space:]])[EW]: ]]; then
            return 1
        fi
        die "无法可靠判断 $package 的候选状态。"
    fi
    [[ "$candidate" =~ ^[0-9A-Za-z.+:~-]+$ ]] ||
        die "$package 的候选版本格式异常。"
    if [[ "$mode" == distro ]]; then
        releases="$WORK_DIR/apt-candidate-releases"
        apt_cache policy > "$releases" 2>>"$LOG_FILE" || die "无法读取 APT 仓库发行信息。"
    fi
    printf '%s %s - %s\n' "$package" "$ARCH" "$candidate" > "$WORK_DIR/apt-candidate" ||
        die "无法保存 $package 的候选版本。"
    candidate_origin_ok "$WORK_DIR/apt-candidate" "$releases" - "$mode" <<< "$policy" ||
        die "$package 的来源、发行代号或架构不符合要求。"
    VERIFIED_VERSION="$candidate"
    return 0
}

# ── Docker 安装渠道与服务 ──────────────────────────────────

require_suite() {
    [[ -n "$OS_CODENAME" ]] ||
        die "系统未提供可靠的发行代号，无法选择 Docker 软件包。"
}

# 返回 1 只表示候选缺失。来源不明、索引异常或签名不符直接报错。
queue_ce() {
    local package="$1"
    if pkg_installed "$package"; then
        installed "$package"
        return 0
    fi
    if [[ "$OS_FAMILY" == deb ]]; then
        verify_apt_candidate "$package" docker || return 1
        DOCKER_PACKAGES+=("$package=$VERIFIED_VERSION")
    else
        # YUM / DNF 在同一事务中检查所有候选包，避免反复载入元数据。
        DOCKER_PACKAGES+=("$package")
    fi
}

queue_dist() {
    local package="$1"
    verify_apt_candidate "$package" distro || return 1
    DOCKER_PACKAGES+=("$package=$VERIFIED_VERSION")
}

queue_distro_compose() {
    local package
    for package in docker-compose-v2 docker-compose; do
        verify_apt_candidate "$package" distro || continue
        dpkg --compare-versions "${VERIFIED_VERSION#*:}" ge 2 || continue
        if pkg_installed "$package"; then
            die "$package 已安装，但 docker compose 不可用，请先检查原有插件。"
        fi
        DOCKER_PACKAGES+=("$package=$VERIFIED_VERSION")
        return 0
    done
    die "$OS_CODENAME / $ARCH 的发行版源没有可验证的 Compose 2 或更高版本。"
}

queue_distro_engine() {
    DOCKER_PACKAGES=()
    if (( APT_DOCKER_READY )); then
        rm -f -- "$APT_DOCKER_LIST" || die "无法撤下本次 Docker CE 临时源。"
        APT_DOCKER_LIST=""
        APT_DOCKER_READY=0
        APT_UPDATED=0
    fi
    info "正在检查 $OS_CODENAME / $ARCH 的发行版 Docker 套件…"
    apt_update
    queue_dist docker.io || die "当前发行版和架构没有可用的 docker.io。"
    # Debian 的新版本将客户端从 docker.io 分包。
    if verify_apt_candidate docker-cli distro; then
        DOCKER_PACKAGES+=("docker-cli=$VERIFIED_VERSION")
    fi
    queue_distro_compose
    DOCKER_SOURCE=distro
}

queue_engine() {
    local package
    DOCKER_PACKAGES=()
    if [[ "$OS_FAMILY" == deb ]]; then
        require_suite
        if ! repo_resource_exists "https://download.docker.com/linux/$OS_ID/dists/$OS_CODENAME/Release"; then
            warn "Docker CE 未提供 $OS_CODENAME 仓库，将核对同版本的发行版软件源。"
            queue_distro_engine
            return 0
        fi
    fi
    configure_docker_repo
    for package in docker-ce docker-ce-cli containerd.io docker-compose-plugin; do
        if ! queue_ce "$package"; then
            warn "Docker CE 缺少 $package，将核对同版本的发行版软件源。"
            queue_distro_engine
            return 0
        fi
    done
    DOCKER_SOURCE=ce
}

detect_docker_source() {
    if pkg_installed docker-ce-cli; then
        DOCKER_SOURCE=ce
    elif [[ "$OS_FAMILY" == deb ]] && { pkg_installed docker.io || pkg_installed docker-cli; }; then
        DOCKER_SOURCE=distro
    else
        DOCKER_SOURCE=unknown
    fi
}

docker_ready() {
    timeout -k 2 10 docker info >/dev/null 2>>"$LOG_FILE"
}

wait_for_docker() {
    local attempt
    for ((attempt=1; attempt<=20; attempt++)); do
        if timeout -k 1 3 docker info >/dev/null 2>>"$LOG_FILE"; then
            return 0
        fi
        if (( attempt < 20 )); then
            sleep 1
        fi
    done
    return 1
}

ensure_docker_service() {
    # 在仅检查模式下，连接仍由 systemd 监听的套接字会唤醒已停止的服务。
    if (( CHECK_ONLY )) && is_systemd; then
        local socket_rc=0
        timeout -k 2 10 systemctl is-active --quiet docker.socket >/dev/null 2>&1 || socket_rc=$?
        # 3/4 为未活动或单元不存在。超时或总线错误时，仍需确认服务正在运行。
        if (( socket_rc != 3 && socket_rc != 4 )) &&
            ! timeout -k 2 10 systemctl is-active --quiet docker.service >/dev/null 2>&1; then
            DOCKER_SOCKET_IDLE=1
            return 1
        fi
    fi
    if docker_ready; then
        DOCKER_RUNNING=1
        return 0
    fi
    if (( CHECK_ONLY )); then
        return 1
    fi
    is_systemd ||
        die "当前系统未使用 systemd，无法自动启动 Docker。"
    # 正在启动或 API 暂时不可用时，不再次请求启动已运行的服务。
    if timeout -k 2 10 systemctl is-active --quiet docker.service >/dev/null 2>&1; then
        wait_for_docker || die "Docker 服务已运行，但本机 API 不可用，请检查套接字权限及客户端版本。"
        DOCKER_RUNNING=1
        return 0
    fi
    timeout -k 5 30 systemctl cat docker.service \
        >/dev/null 2>&1 ||
        die "未找到 Docker 服务单元。"
    info "正在启动 Docker 服务…"
    run_logged "启动 Docker 服务" \
        timeout -k 5 100 systemctl start docker ||
        die "Docker 启动失败，请检查 systemctl status docker。"
    wait_for_docker ||
        die "Docker 未按时就绪，请检查 journalctl -u docker。"
    DOCKER_STARTED=1
    DOCKER_RUNNING=1
    return 0
}

read_docker_versions() {
    local versions client server
    versions="$(
        timeout -k 2 15 docker version \
            --format '{{.Client.Version}}|{{.Server.Version}}|{{.Server}}' \
            2>> "$LOG_FILE"
    )" || return 1
    [[ "$versions" == *"|"* ]] || return 1
    # 真正的 Docker CLI 也能连接 Podman 兼容 API。只检查明确的服务端标识，
    # 不要求旧版服务端提供 Platform 或 Components 字段。
    if [[ "${versions,,}" == *"podman engine"* ]]; then
        DOCKER_RUNNING=0
        return 2
    fi
    client="${versions%%|*}"
    server="${versions#*|}"
    server="${server%%|*}"
    [[ "$client" =~ ^[0-9]+\.[0-9]+[0-9A-Za-z.+:~_-]*$ ]] || return 1
    [[ "$server" =~ ^[0-9]+\.[0-9]+[0-9A-Za-z.+:~_-]*$ ]] || return 1
    DOCKER_CLIENT_VERSION="$client"
    DOCKER_SERVER_VERSION="$server"
    return 0
}

check_existing_docker() {
    local identity
    DOCKER_AVAILABLE=0
    if pkg_installed podman-docker || [[ /var/run/docker.sock -ef /run/podman/podman.sock ]]; then
        if (( CHECK_ONLY )); then
            record_failure "检测到 Podman 的 Docker 兼容层。"
            return 0
        fi
        die "检测到 Podman 的 Docker 兼容层，拒绝替换现有运行时。"
    fi
    if ! command_exists docker; then
        if (( CHECK_ONLY )); then
            missing "Docker Engine"
            ERROR_COUNT=$((ERROR_COUNT + 1))
        fi
        return 0
    fi
    if ! identity="$(
        timeout -k 2 10 docker --version 2>> "$LOG_FILE"
    )"; then
        if (( CHECK_ONLY )); then
            record_failure "docker 命令存在，但无法执行。"
            return 0
        fi
        die "docker 命令存在，但无法执行。"
    fi
    if [[ "${identity,,}" == *"podman"* ]]; then
        if (( CHECK_ONLY )); then
            record_failure "当前 docker 命令指向 Podman。"
            return 0
        fi
        die "当前 docker 命令指向 Podman，拒绝自动替换。"
    fi
    [[ "$identity" =~ ^Docker[[:space:]]+version[[:space:]]+[0-9]+\. ]] || {
        if (( CHECK_ONLY )); then
            record_failure "无法识别当前 docker 命令。"
            return 0
        fi
        die "无法确认现有 Docker CLI 的身份。"
    }
    DOCKER_AVAILABLE=1
    if [[ "$identity" =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
        DOCKER_CLIENT_VERSION="${BASH_REMATCH[1]}"
    fi
}

install_docker_engine() {
    local package units
    local conflicts=(docker-ce docker-ce-cli)
    (( !CHECK_ONLY )) || die "仅检查模式不安装 Docker。"
    is_systemd || die "新装 Docker 需要运行中的 systemd。"
    if [[ "$OS_FAMILY" == deb ]]; then
        conflicts+=(docker.io docker-cli)
    else
        conflicts+=(docker docker-client docker-common docker-engine docker-latest docker-client-latest)
    fi
    for package in "${conflicts[@]}"; do
        if pkg_installed "$package"; then
            die "已安装 $package，但 docker 命令不可用。请先检查现有安装。"
        fi
    done
    if command_exists dockerd || [[ -S /var/run/docker.sock ]]; then
        die "检测到已有 Docker 服务或套接字，已停止自动安装。"
    fi
    # 自定义服务可能使用绝对路径启动 dockerd，或尚未创建套接字。
    units="$(timeout -k 2 15 systemctl list-unit-files --no-legend --no-pager 2>>"$LOG_FILE")" ||
        die "无法读取 systemd 服务列表，不能确认是否已有 Docker 服务。"
    if grep -Eq '^[[:space:]]*docker\.(service|socket)[[:space:]]' <<< "$units"; then
        die "已有 Docker 服务或套接字单元，但客户端不可用，请先检查原安装。"
    fi
    if ! pkg_installed containerd.io; then
        for package in containerd runc; do
            if command_exists "$package" && ! pkg_installed "$package"; then
                die "检测到来源不明的 $package，已停止安装以免覆盖原有运行时。"
            fi
        done
    fi
    info "正在查找适用于 $OS_PRETTY / $ARCH 的 Docker 软件包…"
    queue_engine
    (( ${#DOCKER_PACKAGES[@]} > 0 )) || die "没有可验证的 Docker 安装计划。"
    install_packages "${DOCKER_PACKAGES[@]}"
    persist_docker_repo
    hash -r
    check_existing_docker
    (( DOCKER_AVAILABLE )) || die "安装后找不到可用的 Docker 客户端。"
    DOCKER_FRESH=1
    run_logged "设置 Docker 开机启动" timeout -k 5 100 systemctl enable docker ||
        die "Docker 已安装，设置开机启动失败。"
    ok "Docker 已安装并启用开机启动。"
}

check_engine() {
    local rc=0 reason="无法读取 Docker 客户端或服务端版本。"
    check_existing_docker
    if (( !DOCKER_AVAILABLE )); then
        (( !CHECK_ONLY )) || return 0
        install_docker_engine
    fi
    if ! ensure_docker_service; then
        if (( EUID != 0 )) && [[ -S /var/run/docker.sock && ! -w /var/run/docker.sock ]]; then
            record_failure "当前用户无权访问 Docker 套接字，可用 sudo 重新检查。"
        else
            record_failure "Docker 服务未运行或本机套接字不可用。"
        fi
        return 0
    fi
    read_docker_versions || rc=$?
    if (( rc != 0 )); then
        if (( rc == 2 )); then reason="本机 Docker 套接字连接到 Podman 兼容服务。"; fi
        if (( CHECK_ONLY )); then
            record_failure "$reason"
            return 0
        fi
        die "$reason"
    fi
    if [[ "$DOCKER_CLIENT_VERSION" != "$DOCKER_SERVER_VERSION" ]]; then
        ui_field "客户端版本" "$DOCKER_CLIENT_VERSION"
        ui_field "服务端版本" "$DOCKER_SERVER_VERSION"
        warn "Docker 版本不一致，保留现有安装。"
    else
        installed "Docker Engine $DOCKER_SERVER_VERSION"
    fi
    ok "本机 Docker 服务可用"
}

# ── Compose 与 Buildx 版本识别 ──────────────────────────────────

unknown_plugin() {
    local text="${1,,}" name="$2"
    case "$text" in
        *"$name"*"not a docker command"*|*"unknown command"*"$name"*|\
        *"unknown subcommand"*"$name"*|*"$name"*"is not a valid docker command"*) return 0 ;;
        *) return 1 ;;
    esac
}

probe_compose() {
    local output rc line major
    local version_re='^[[:space:]]*([Dd]ocker[[:space:]]+[Cc]ompose[[:space:]]+([Vv]ersion[[:space:]]+)?)?v?(([0-9]+)\.[0-9]+(\.[0-9]+)?([+~._-][0-9A-Za-z.+~_-]+)?)([[:space:]]|$)'
    COMPOSE_STATE=unavailable
    COMPOSE_VERSION=""
    if output="$(timeout -k 2 10 docker compose version 2>&1)"; then
        while IFS= read -r line; do
            if [[ "$line" =~ $version_re ]]; then
                COMPOSE_VERSION="${BASH_REMATCH[3]}"
                major="${BASH_REMATCH[4]}"
                if [[ "$major" =~ ^([2-9]|[1-9][0-9]+)$ ]]; then
                    COMPOSE_STATE=ready
                else
                    COMPOSE_STATE=too-old
                fi
                return 0
            fi
        done <<< "$output"
    else
        rc=$?
        if (( rc < 124 )) && unknown_plugin "$output" compose &&
            ! pkg_installed docker-compose-plugin && ! pkg_installed docker-compose-v2; then
            COMPOSE_STATE=missing
        fi
    fi
    log_message "Compose $COMPOSE_STATE  $output"
}

probe_buildx() {
    local output rc line
    local version_re='^[[:space:]]*((github\.com/docker/buildx|[Dd]ocker [Bb]uildx|[Bb]uildx)[[:space:]]+)?(version[[:space:]]+)?v?([0-9]+\.[0-9]+[0-9A-Za-z.+:~_-]*)([[:space:]]|$)'
    BUILDX_STATE=unavailable
    BUILDX_VERSION=""
    if output="$(timeout -k 2 10 docker buildx version 2>&1)"; then
        while IFS= read -r line; do
            if [[ "$line" =~ $version_re ]]; then
                BUILDX_VERSION="${BASH_REMATCH[4]}"
                BUILDX_STATE=ready
                BUILDX_DETAIL=""
                return 0
            fi
        done <<< "$output"
        BUILDX_DETAIL="版本无法识别"
    else
        rc=$?
        if (( rc >= 124 )); then
            BUILDX_DETAIL="检查超时或命令不可用"
        elif pkg_installed docker-buildx-plugin || pkg_installed docker-buildx; then
            BUILDX_DETAIL="已安装但无法调用"
        elif unknown_plugin "$output" buildx; then
            BUILDX_STATE=missing
            BUILDX_DETAIL="未安装"
        else
            BUILDX_DETAIL="状态未知"
        fi
    fi
    log_message "Buildx $BUILDX_STATE  $output"
}

install_compose() {
    DOCKER_PACKAGES=()
    detect_docker_source
    case "$DOCKER_SOURCE" in
        ce)
            configure_docker_repo
            queue_ce docker-compose-plugin || die "当前 Docker CE 仓库没有 Compose 插件。"
            ;;
        distro)
            require_suite
            apt_update
            queue_distro_compose
            ;;
        *) die "无法确认 Docker 来源，请按原安装渠道补装 Compose 2 或更高版本。" ;;
    esac
    install_packages "${DOCKER_PACKAGES[@]}"
    persist_docker_repo
    probe_compose
    [[ "$COMPOSE_STATE" == ready ]] || die "安装后仍无法调用 docker compose，请检查插件路径。"
    installed "Docker Compose $COMPOSE_VERSION"
}

check_plugins() {
    if (( DOCKER_SOCKET_IDLE )); then
        ui_line '33' 跳过 "Docker 服务未运行，已跳过插件检查以免触发启动。"
        return 0
    fi
    if (( !DOCKER_AVAILABLE )); then
        ui_line '33' 跳过 "Docker 客户端不可用，未检查插件。"
        return 0
    fi
    probe_compose
    case "$COMPOSE_STATE" in
        ready) installed "Docker Compose $COMPOSE_VERSION" ;;
        missing)
            missing "Docker Compose（必需）"
            if (( CHECK_ONLY )); then
                ERROR_COUNT=$((ERROR_COUNT + 1))
            else
                install_compose
            fi
            ;;
        too-old)
            if (( CHECK_ONLY )); then
                record_failure "Compose $COMPOSE_VERSION 版本过低，至少需要版本 2。"
            else
                die "Compose $COMPOSE_VERSION 版本过低，请按原安装渠道更新。"
            fi
            ;;
        *)
            if (( CHECK_ONLY )); then
                record_failure "无法验证 docker compose version 的输出。"
            else
                die "无法确认 Compose 状态，已保留现有插件。"
            fi
            ;;
    esac
    probe_buildx
    if [[ "$BUILDX_STATE" == missing ]] && (( !CHECK_ONLY )); then
        try_buildx
        probe_buildx
    fi
    if [[ "$BUILDX_STATE" == ready ]]; then
        installed "Docker Buildx $BUILDX_VERSION"
    else
        warn "Buildx $BUILDX_DETAIL，部分镜像构建功能可能受限。"
        BUILDX_WARNED=1
    fi
}

# ── Buildx 独立安装 ──────────────────────────────────

# Buildx 与必需项分开处理。仓库无包或计划冲突只给出提示。
# 一旦进入实际写入阶段，任何失败都会停止，避免误报安装成功。
# shellcheck disable=SC2329  # 子进程的 EXIT 处理函数
finish_optional() {
    local rc="$1"
    trap - EXIT ERR
    set +e
    if [[ -n "$APT_TEMP_DIR" && "$APT_TEMP_DIR" != "$previous_apt_dir" ]]; then
        rm -rf --one-file-system -- "$APT_TEMP_DIR" || exit 1
    fi
    # 安装结束后，写入仓库或保存结果失败也必须传回主进程。
    if (( rc == 129 || rc == 130 || rc == 143 )); then
        printf '%s\n' "$rc" > "$WORK_DIR/buildx-status" || exit 1
    elif (( rc >= 128 || IN_TRANSACTION || (rc != 0 && INSTALL_COUNT > previous_install_count) )) ||
        [[ -e "$WORK_DIR/rpm-plan.commit" ]]; then
        printf 'failed\n' > "$WORK_DIR/buildx-status" || exit 1
    elif (( rc != 0 )); then
        printf 'skipped\n' > "$WORK_DIR/buildx-status" || exit 1
    else
        printf 'done\n' > "$WORK_DIR/buildx-status" || exit 1
    fi
    exit 0
}

try_buildx() {
    local previous_apt_dir="$APT_TEMP_DIR" count source status rpm_count source_warning repo_warning
    local previous_install_count="$INSTALL_COUNT" upgrades
    detect_docker_source
    if [[ "$DOCKER_SOURCE" == unknown ]]; then
        info "Docker 安装渠道未知，已跳过 Buildx 自动安装。"
        return 0
    fi
    info "正在检查可选的 Buildx 安装计划…"
    : > "$WORK_DIR/buildx-repo-warnings"
    (
        trap - ERR
        trap 'finish_optional "$?"' EXIT
        OPTIONAL=1
        DOCKER_PACKAGES=()
        if [[ "$DOCKER_SOURCE" == ce ]]; then
            configure_docker_repo
            queue_ce docker-buildx-plugin || die "Docker CE 仓库未提供 Buildx。"
        else
            require_suite
            apt_update
            queue_dist docker-buildx || die "发行版仓库未提供 Buildx。"
        fi
        install_packages "${DOCKER_PACKAGES[@]}"
        persist_docker_repo
        if [[ "$DOCKER_SOURCE" == ce ]]; then SOURCE_MODE="$SOURCE_MODE + Docker CE"; fi
        printf '%s\n' "$INSTALL_COUNT" "$UPGRADE_COUNT" "$SOURCE_MODE" "$RPM_AUDIT_COUNT" "$APT_DOCKER_SOURCE_WARNING" > "$WORK_DIR/buildx-result"
    ) 4>&1 > "$WORK_DIR/buildx-output" 2>&1
    cat "$WORK_DIR/buildx-output" >> "$LOG_FILE"
    if (( VERBOSE )); then redact_log < "$WORK_DIR/buildx-output"; fi
    # 归档源写回发生在选包之前，即使随后跳过补装也要提示。
    while IFS= read -r repo_warning; do
        warn "$repo_warning"
    done < "$WORK_DIR/buildx-repo-warnings"
    if [[ ! -f "$WORK_DIR/buildx-status" ||
          -L "$WORK_DIR/buildx-status" ||
          ! -r "$WORK_DIR/buildx-status" ]]; then
        die "Buildx 状态文件缺失或不可读取。"
    fi
    status="$(<"$WORK_DIR/buildx-status")" ||
        die "无法读取 Buildx 安装状态。"
    case "$status" in
        done|skipped|failed) ;;
        129|130|143) exit "$status" ;;
        *) die "Buildx 状态文件内容异常，已停止后续处理。" ;;
    esac
    case "$status" in
        done)
            { read -r count && read -r upgrades && read -r source && read -r rpm_count && IFS= read -r source_warning; } < "$WORK_DIR/buildx-result" ||
                die "无法读取 Buildx 安装结果。"
            [[ "$count" =~ ^[0-9]+$ && "$upgrades" =~ ^[0-9]+$ && -n "$source" && "$rpm_count" =~ ^[0-9]+$ ]] ||
                die "无法确认 Buildx 安装结果。"
            INSTALL_COUNT="$count"
            UPGRADE_COUNT="$upgrades"
            SOURCE_MODE="$source"
            RPM_AUDIT_COUNT="$rpm_count"
            APT_DOCKER_SOURCE_WARNING="$source_warning"
            if (( RPM_AUDIT_COUNT )); then
                RPM_AUDIT_STATUS="已有 $RPM_AUDIT_COUNT 条诊断记录"
            fi
            ;;
        skipped) info "已跳过 Buildx 补装，可用 --verbose 查看原因。" ;;
        *)
            if (( !VERBOSE )); then show_error_log "$WORK_DIR/buildx-output"; fi
            die "Buildx 安装中断，请先核实软件包状态。"
            ;;
    esac
}

# ── 执行流程 ──────────────────────────────────

check_system() {
    local mode="检查并补装"
    if (( CHECK_ONLY )); then mode="仅检查"; fi
    ui_title "系统依赖" "v$SCRIPT_VERSION"
    ui_step 1 "系统环境识别"
    ui_field "运行模式" "$mode"
    ui_field "操作系统" "$OS_PRETTY"
    ui_field "系统架构" "$ARCH"
    ui_field "包管理器" "$PKG_MANAGER"
    log_message "OS=$OS_ID VERSION=$OS_VERSION SUITE=$OS_CODENAME ARCH=$ARCH MODE=$mode"
    if [[ "$OS_FAMILY" == deb ]]; then
        if ! deb_pkg_installed dpkg "$ARCH"; then
            if (( CHECK_ONLY )); then
                record_failure "dpkg 数据库中找不到 dpkg 本身，无法确认包状态。"
                BASE_UNKNOWN=1
            else
                die "无法确认 dpkg 数据库完整性，已停止安装。"
            fi
        elif check_dpkg_state; then
            ok "软件包状态正常"
        elif (( CHECK_ONLY )); then
            record_failure "APT 或 dpkg 状态异常，请查看详细日志。"
        else
            die "APT 或 dpkg 状态异常，请先检查 dpkg --audit 和 apt-get check。"
        fi
        if [[ -z "$OS_CODENAME" ]]; then
            warn "缺少发行代号，无法自动选择 Docker 仓库。"
        fi
    else
        check_rpm_database || die "无法读取 RPM 数据库。"
        initial_rpm_audit
        if (( !RPM_AUDIT_AVAILABLE && CHECK_ONLY )); then
            record_failure "未完成 RPM 依赖检查，请查看详细日志。"
        fi
        if (( RPM_AUDIT_AVAILABLE && !RPM_AUDIT_COUNT )); then
            ok "软件包状态正常"
        fi
        if (( RPM_USE_VAULT )); then
            warn "此版本已停止维护，补装时使用 CentOS Vault 归档源。"
        elif (( OS_MAJOR < 7 )); then
            warn "此版本仅可检查现有依赖，自动安装需要兼容的 YUM 或 DNF。"
        fi
        if [[ "$ARCH" == s390x ]]; then
            warn "CentOS 的 Docker CE 仓库可能缺少 s390x 软件包。"
        fi
    fi
}

check_base() {
    local package reason desc
    local -a packages=()
    if (( BASE_UNKNOWN )); then
        ui_line '33' 跳过 "包数据库不可用，未判断基础依赖。"
        return 0
    fi
    for package in "${BASE_PACKAGES[@]}"; do
        if ! base_pkg_installed "$package"; then
            missing "$package"
            MISSING_PACKAGES+=("$package")
            if (( CHECK_ONLY )); then
                ERROR_COUNT=$((ERROR_COUNT + 1))
            elif [[ "$OS_ID:$OS_MAJOR:$package" == centos:8:python3 ]]; then
                packages+=(python36)
            else
                packages+=("$package")
            fi
            continue
        fi
        if ! base_command_valid "$package"; then
            reason="$package 已安装，但命令不可用"
            if [[ "$package" == ca-certificates ]]; then
                reason="CA 证书文件缺失、为空或不可读"
            fi
            if (( CHECK_ONLY )); then
                record_failure "$reason"
                BASE_ERRORS=$((BASE_ERRORS + 1))
                continue
            fi
            die "$reason，请先修复。"
        fi
        desc="$package"
        if [[ "$OS_FAMILY" == rpm ]]; then
            case "$package" in
                curl) pkg_installed curl "$ARCH" || desc="curl（curl-minimal）" ;;
                git) pkg_installed git "$ARCH" || desc="git（git-core）" ;;
            esac
        fi
        installed "$desc"
    done
    if (( !CHECK_ONLY && ${#packages[@]} )); then
        info "正在补装 ${#packages[@]} 项基础依赖…"
        install_packages "${packages[@]}"
        hash -r
        for package in "${MISSING_PACKAGES[@]}"; do
            if ! base_pkg_installed "$package" || ! base_command_valid "$package"; then
                die "补装后 $package 仍不可用。"
            fi
        done
        MISSING_PACKAGES=()
    fi
}

final_check() {
    local package
    if (( !CHECK_ONLY )); then
        for package in "${BASE_PACKAGES[@]}"; do
            if ! base_pkg_installed "$package" || ! base_command_valid "$package"; then
                die "最终检查失败，$package 不可用。"
            fi
        done
        if ! docker_ready || ! read_docker_versions; then
            die "最终检查失败，本机 Docker 服务不可用。"
        fi
        probe_compose
        [[ "$COMPOSE_STATE" == ready ]] || die "最终检查失败，Compose 2 或更高版本不可用。"
        probe_buildx
        if [[ "$BUILDX_STATE" != ready ]] && (( !BUILDX_WARNED )); then
            warn "Buildx $BUILDX_DETAIL，部分镜像构建功能可能受限。"
        fi
    fi
}

show_result() {
    local n=$((${#MISSING_PACKAGES[@]} + BASE_ERRORS)) service
    local display_source="$SOURCE_MODE"
    RESULT_SHOWN=1
    ui_step 5 "执行结果汇总"
    ui_rule
    if (( BASE_UNKNOWN )); then
        ui_field "基础依赖" "无法确认" 33
    elif (( n )); then
        ui_field "基础依赖" "$n 项未通过" 31
    else
        ui_field "基础依赖" "4 项就绪" 32
    fi
    if (( DOCKER_RUNNING )) && [[ -n "$DOCKER_SERVER_VERSION" ]]; then
        service="运行中  $DOCKER_SERVER_VERSION"
        ui_field "Docker 服务" "$service" 32
    elif (( DOCKER_RUNNING )); then
        ui_field "Docker 服务" "已连接，版本未知" 31
    elif (( DOCKER_AVAILABLE )); then
        ui_field "Docker 服务" "无法连接" 31
    else
        ui_field "Docker 服务" "客户端不可用" 31
    fi
    case "$COMPOSE_STATE" in
        ready) ui_field "Compose" "$COMPOSE_VERSION" 32 ;;
        too-old) ui_field "Compose" "$COMPOSE_VERSION（版本过低）" 31 ;;
        missing) ui_field "Compose" "未安装" 31 ;;
        unchecked) ui_field "Compose" "未检查" 33 ;;
        *) ui_field "Compose" "不可用" 31 ;;
    esac
    case "$BUILDX_STATE" in
        ready) ui_field "Buildx" "$BUILDX_VERSION" 32 ;;
        unchecked) ui_field "Buildx" "未检查" 33 ;;
        *) ui_field "Buildx" "$BUILDX_DETAIL（推荐项）" 33 ;;
    esac
    if (( !CHECK_ONLY )); then
        ui_field "新增软件包" "$INSTALL_COUNT 个"
        if (( UPGRADE_COUNT )); then
            ui_field "升级软件包" "$UPGRADE_COUNT 个（必要依赖）"
        fi
        if (( DOCKER_FRESH )); then
            ui_field "开机启动" "已启用"
        elif (( DOCKER_STARTED )); then
            ui_field "本次操作" "已启动原有 Docker 服务"
        fi
        if [[ "$display_source" != 未使用 ]]; then
            if (( APT_DOCKER_READY || RPM_DOCKER_READY )) && [[ "$display_source" != *" + Docker CE" ]]; then
                display_source="$display_source + Docker CE"
            fi
            ui_field "安装软件源" "$display_source"
        fi
    fi
    if [[ "$OS_FAMILY" == rpm ]] && (( RPM_AUDIT_COUNT || !RPM_AUDIT_AVAILABLE )); then
        ui_field "RPM 诊断" "$RPM_AUDIT_STATUS" 33
    fi
    if (( WARNING_COUNT )); then ui_field "警告事项" "$WARNING_COUNT 条" 33; fi
    ui_rule
    if (( ERROR_COUNT )); then
        err "$ERROR_COUNT 项检查未通过，请查看上方提示。"
        printf '\n'
        exit 2
    elif (( CHECK_ONLY )); then
        ok "必需项均已通过，未执行安装。"
    elif (( INSTALL_COUNT )); then
        ok "安装完成，必需项均已就绪。"
    else
        ok "必需项均已就绪，无需补装。"
    fi
    printf '\n'
}

main() {
    init_ui
    parse_args "$@"
    trap 'on_error "$?" "$LINENO" "${FUNCNAME[0]:-main}"' ERR
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    if (( !CHECK_ONLY && EUID != 0 )); then
        die "安装需要 root 权限。仅检查请使用 --check。"
    fi
    detect_os
    init_environment
    check_system
    ui_step 2 "基础依赖检查"
    check_base
    ui_step 3 "Docker Engine 检查与安装"
    check_engine
    ui_step 4 "Compose / Buildx 检查"
    check_plugins
    final_check
    show_result
}

main "$@"
