#!/usr/bin/env bash
#
# ============================================================
# install-deps.sh
# Version: 2.3
# ============================================================
#
# 通用 Linux 系统依赖安装与检查
#
# 支持系统：
#   Debian 11 / 12 / 13
#   Ubuntu 20.04 / 22.04 / 24.04 / 26.04
#   CentOS Linux 7 / 8
#   CentOS Stream 8 / 9 / 10
#
# 支持架构：
#   Debian / Ubuntu:
#     amd64 / arm64 / armhf / ppc64el / s390x
#
#   CentOS:
#     x86_64 / aarch64 / ppc64le / s390x
#
# 基础依赖：
#   ca-certificates
#   curl
#   git
#   python3
#
# Docker：
#   Docker Engine
#   Docker Compose V2 或更高版本（必需）
#   Docker Buildx（推荐）
#
# 安全原则：
#   1. 已安装依赖不重复安装
#   2. 不执行系统整体升级
#   3. 不主动升级、降级、删除或替换已有软件包
#   4. 安装前检查软件包事务
#   5. 不主动修复系统历史软件包异常
#   6. 不主动替换已有 Docker
#   7. 不删除容器、镜像、卷及数据
#   8. 不关闭 GPG 签名检查
#   9. 不关闭 SELinux 或防火墙
#  10. 不覆盖发行版自带软件源
#  11. 依赖齐全时不初始化安装仓库
#  12. 使用脚本级执行锁
#  13. 仅检查模式不安装软件、不启动服务
#
# 使用：
#   bash install-deps.sh
#   bash install-deps.sh --check
#   bash install-deps.sh --verbose
#   bash install-deps.sh --help
#   bash install-deps.sh --version
#
# 退出码：
#   0   必需依赖全部满足
#   1   执行失败或安装失败
#   2   仅检查模式下必需依赖未满足
#
# ============================================================

set -Eeuo pipefail

export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin
export LC_ALL=C
export SYSTEMD_PAGER=cat

unset CDPATH BASH_ENV ENV APT_CONFIG
unset PYTHONPATH PYTHONHOME GLOBIGNORE

unset DOCKER_CONTEXT DOCKER_TLS_VERIFY
unset DOCKER_CERT_PATH DOCKER_API_VERSION

export DOCKER_HOST=unix:///var/run/docker.sock

umask 022

readonly SCRIPT_VERSION="2.3"
readonly SCRIPT_NAME="install-deps.sh"
readonly LOCK_FILE="/run/install-deps.lock"

readonly DOCKER_APT_FPR="9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
readonly DOCKER_RPM_FPR="060A61C51B558A7F742B77AAC52FEB6B621E9F35"

readonly DOCKER_RPM_BASE="https://download.docker.com/linux/centos"

# ============================================================
# 1. 全局状态
# ============================================================

CHECK_ONLY=0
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
ERROR_COUNT=0
WARNING_COUNT=0

SOURCE_MODE="未使用"

APT_READY=0
APT_UPDATED=0
APT_DOCKER_READY=0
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
    -o "APT::Get::AllowUnauthenticated=false"
    -o "APT::Get::allow-downgrades=false"
    -o "APT::Get::allow-change-held-packages=false"
    -o "Acquire::AllowInsecureRepositories=false"
    -o "Acquire::AllowDowngradeToInsecureRepositories=false"
)

APT_OPTIONS=("${APT_BASE_OPTIONS[@]}")

# ============================================================
# 2. 输出界面
# ============================================================

ui_line() {
    local color="$1"
    local label="$2"
    local message="${3:-}"
    local start=""
    local reset=""

    if [[ -t 1 &&
          "${TERM:-}" != "dumb" &&
          -z "${NO_COLOR:-}" ]]; then

        start=$'\033['"${color}"'m'
        reset=$'\033[0m'

    fi

    printf '  %s%s%s%s\n' \
        "$start" "$label" "$reset" "$message"
}

ui_rule() {
    ui_line 2 '------------------------------------------------------------'
}

ui_title() {
    printf '\n'
    ui_line '1;36' "$1" "${2:+    $2}"
    ui_rule
}

ui_step() {
    printf '\n'
    ui_line '1;36' "[$1/5]" "  $2"
}

ui_field() {
    printf '  %s  %s\n' "$1" "$2"
}

info() {
    ui_line 36 '[提示]' "  $*"
}

ok() {
    ui_line '1;32' '[成功]' "  $*"
}

installed() {
    ui_line 32 '[已有]' "  $*"
}

missing() {
    ui_line 33 '[缺少]' "  $*"
}

warn() {
    WARNING_COUNT=$((WARNING_COUNT + 1))
    ui_line '1;33' '[注意]' "  $*" >&2
}

err() {
    ui_line '1;31' '[错误]' "  $*" >&2
}

die() {
    err "$*"
    exit 1
}

record_failure() {
    ERROR_COUNT=$((ERROR_COUNT + 1))
    err "$*"
}

on_error() {
    local rc="$1"
    local line="$2"
    local func="$3"

    printf '\n' >&2

    err "脚本异常退出，状态码：$rc"
    ui_field "出错位置：" "第 $line 行，函数 $func" >&2
}

trap 'rc=$?; on_error "$rc" "$LINENO" "${FUNCNAME[0]:-main}"; exit "$rc"' ERR

# ============================================================
# 3. 日志管理
# ============================================================

log_message() {
    [[ -n "$LOG_FILE" ]] || return 0

    printf '[%s] %s\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" \
        "$*" >> "$LOG_FILE"
}

show_error_log() {
    local file="$1"

    [[ -s "$file" ]] || return 0

    printf '\n' >&2

    tail -n 25 "$file" |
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

        cat "$output"

    elif (( rc != 0 )); then

        show_error_log "$output"

    fi

    rm -f -- "$output"

    return "$rc"
}

# ============================================================
# 4. 基础函数
# ============================================================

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
        die "目录不存在或为符号链接：$dir"

    owner="$(stat -c '%u' -- "$dir")" ||
        die "无法检查目录所有者：$dir"

    mode="$(stat -c '%a' -- "$dir")" ||
        die "无法检查目录权限：$dir"

    [[ "$owner" == "0" &&
       "$mode" =~ ^[0-7]{3,4}$ ]] ||
        die "目录权限或所有者异常：$dir"

    (( (8#$mode & 0022) == 0 )) ||
        die "目录允许非 root 用户写入：$dir"
}

validate_root_file() {
    local file="$1"
    local owner mode

    [[ -f "$file" && ! -L "$file" ]] ||
        die "文件不是普通文件：$file"

    owner="$(stat -c '%u' -- "$file")" ||
        die "无法检查文件所有者：$file"

    mode="$(stat -c '%a' -- "$file")" ||
        die "无法检查文件权限：$file"

    [[ "$owner" == "0" &&
       "$mode" =~ ^[0-7]{3,4}$ ]] ||
        die "文件权限或所有者异常：$file"

    (( (8#$mode & 0022) == 0 )) ||
        die "文件允许非 root 用户写入：$file"
}

# ============================================================
# 5. 清理
# ============================================================

cleanup() {
    local rc=$?
    local tmp

    trap - ERR EXIT
    trap '' INT TERM HUP

    set +e

    for tmp in "$APT_GUARD_DIR" "$APT_TEMP_DIR" "$WORK_DIR"; do

        if [[ -n "$tmp" && -d "$tmp" && ! -L "$tmp" ]]; then

            rm -rf --one-file-system -- "$tmp" ||
                warn "临时目录清理失败：$tmp"

        fi

    done

    if [[ -n "$LOG_FILE" && -f "$LOG_FILE" ]]; then

        if (( rc != 0 || VERBOSE )); then

            printf '\n' >&2
            ui_field "详细日志：" "$LOG_FILE" >&2

        else

            rm -f -- "$LOG_FILE"

        fi

    fi

    exit "$rc"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# ============================================================
# 6. 参数处理
# ============================================================

show_help() {

    ui_title "系统依赖安装与检查" "v${SCRIPT_VERSION}"

    cat <<EOF

  用法：

    bash ${0##*/} [选项]

  支持系统：

    Debian        11 / 12 / 13
    Ubuntu        20.04 / 22.04 / 24.04 / 26.04
    CentOS Linux  7 / 8
    CentOS Stream 8 / 9 / 10

  检查内容：

    ca-certificates、curl、git、python3
    Docker Engine
    Docker Compose V2 或更高版本
    Docker Buildx（推荐）

  选项：

    -c, --check       只检查，不安装软件或启动服务
    -v, --verbose     显示详细安装日志
    -h, --help        显示帮助
    -V, --version     显示版本

  环境变量：

    INSTALL_DEPS_VERBOSE=1    显示详细日志
    DEBIAN11_ARCHIVE=1        使用 Debian 11 官方归档源
    NO_COLOR=1                禁用彩色输出

  示例：

    bash ${0##*/}
    bash ${0##*/} --check
    bash ${0##*/} --verbose
    bash ${0##*/} --check --verbose

  退出码：

    0    必需依赖已满足
    1    执行或安装失败
    2    仅检查模式下必需依赖未满足

EOF
}

while (( $# > 0 )); do

    case "$1" in

        -c|--check)
            CHECK_ONLY=1
            ;;

        -v|--verbose)
            VERBOSE=1
            ;;

        -h|--help)
            show_help
            exit 0
            ;;

        -V|--version)
            printf '%s %s\n' "$SCRIPT_NAME" "$SCRIPT_VERSION"
            exit 0
            ;;

        *)
            die "未知参数：$1，请使用 --help 查看用法。"
            ;;

    esac

    shift

done

[[ "$VERBOSE" == "0" || "$VERBOSE" == "1" ]] ||
    die "INSTALL_DEPS_VERBOSE 只能设置为 0 或 1。"

[[ "${DEBIAN11_ARCHIVE:-0}" == "0" ||
   "${DEBIAN11_ARCHIVE:-0}" == "1" ]] ||
    die "DEBIAN11_ARCHIVE 只能设置为 0 或 1。"

# ============================================================
# 7. 执行环境及互斥锁
# ============================================================

(( EUID == 0 )) ||
    die "请以 root 身份运行脚本。"

for required in \
    awk grep sed stat chmod mktemp timeout \
    flock install cp mv ln cat mkdir rm \
    sort comm tail date basename; do

    command_exists "$required" ||
        die "系统缺少必要命令：$required"

done

validate_root_dir /run

if [[ -L "$LOCK_FILE" ||
      ( -e "$LOCK_FILE" && ! -f "$LOCK_FILE" ) ]]; then

    die "安装锁路径异常：$LOCK_FILE"

fi

if [[ -f "$LOCK_FILE" ]]; then

    validate_root_file "$LOCK_FILE"

    [[ "$(stat -c '%h' -- "$LOCK_FILE")" == "1" ]] ||
        die "安装锁存在异常硬链接。"

fi

if ! { exec 9>>"$LOCK_FILE"; } 2>/dev/null; then

    die "无法创建安装锁。"

fi

flock -w 120 9 ||
    die "等待安装锁超时，请确认是否有其他安装任务正在运行。"

WORK_DIR="$(mktemp -d /var/tmp/install-deps.XXXXXXXX)" ||
    die "无法创建临时工作目录。"

chmod 0700 "$WORK_DIR"

LOG_FILE="$(mktemp /var/tmp/install-deps.XXXXXXXX.log)" ||
    die "无法创建运行日志。"

chmod 0600 "$LOG_FILE"

log_message "install-deps.sh v$SCRIPT_VERSION"

# ============================================================
# 8. 系统与架构识别
# ============================================================

detect_os() {
    local release_text=""
    local required

    [[ -f /etc/os-release ]] ||
        die "无法读取 /etc/os-release。"

    unset ID NAME VERSION_ID VERSION_CODENAME
    unset UBUNTU_CODENAME PRETTY_NAME VARIANT_ID

    # shellcheck disable=SC1091
    source /etc/os-release

    OS_ID="${ID:-}"
    OS_VERSION="${VERSION_ID:-}"
    OS_MAJOR="${OS_VERSION%%.*}"
    OS_PRETTY="${PRETTY_NAME:-Unknown}"
    OS_CODENAME="${VERSION_CODENAME:-${UBUNTU_CODENAME:-}}"

    case "$OS_ID" in

        debian)

            OS_FAMILY="deb"
            OS_VARIANT="debian"
            PKG_MANAGER="APT"

            case "$OS_VERSION:$OS_CODENAME" in

                11:bullseye|12:bookworm|13:trixie)
                    ;;

                *)
                    die "不支持的 Debian 版本或发行代号：$OS_PRETTY"
                    ;;

            esac
            ;;

        ubuntu)

            OS_FAMILY="deb"
            OS_VARIANT="ubuntu"
            PKG_MANAGER="APT"

            case "$OS_VERSION:$OS_CODENAME" in

                20.04:focal|22.04:jammy|\
                24.04:noble|26.04:resolute)
                    ;;

                *)
                    die "不支持的 Ubuntu 版本或发行代号：$OS_PRETTY"
                    ;;

            esac
            ;;

        centos)

            OS_FAMILY="rpm"

            [[ "$OS_MAJOR" =~ ^[0-9]+$ ]] ||
                die "无法识别 CentOS 主版本。"

            if [[ -r /etc/centos-release ]]; then
                release_text="$(cat /etc/centos-release)"
            fi

            if [[ "${NAME:-}" == *"Stream"* ||
                  "$OS_PRETTY" == *"Stream"* ||
                  "$release_text" == *"Stream"* ||
                  "${VARIANT_ID:-}" == "stream" ]]; then

                OS_VARIANT="centos-stream"

                case "$OS_MAJOR" in
                    8|9|10)
                        ;;
                    *)
                        die "暂不支持 CentOS Stream $OS_MAJOR。"
                        ;;
                esac

            else

                OS_VARIANT="centos-linux"

                case "$OS_MAJOR" in
                    7|8)
                        ;;
                    *)
                        die "暂不支持 CentOS Linux $OS_MAJOR。"
                        ;;
                esac

            fi

            case "$OS_MAJOR" in

                7)
                    PKG_MANAGER="YUM"
                    RPM_USE_VAULT=1
                    ;;

                8)
                    PKG_MANAGER="DNF"
                    RPM_USE_VAULT=1
                    ;;

                9|10)
                    PKG_MANAGER="DNF"
                    RPM_USE_VAULT=0
                    ;;

            esac
            ;;

        *)

            die "暂不支持当前操作系统：$OS_PRETTY"
            ;;

    esac

    if [[ "$OS_FAMILY" == "deb" ]]; then

        for required in dpkg dpkg-query apt-get apt-cache; do

            command_exists "$required" ||
                die "缺少必要的包管理命令：$required"

        done

        ARCH="$(dpkg --print-architecture)" ||
            die "无法识别 CPU 架构。"

        case "$ARCH" in

            amd64|arm64|armhf|ppc64el|s390x)
                ;;

            *)
                die "暂不支持当前 CPU 架构：$ARCH"
                ;;

        esac

    else

        command_exists rpm ||
            die "缺少 RPM 包管理工具。"

        command_exists "${PKG_MANAGER,,}" ||
            die "缺少 $PKG_MANAGER 包管理工具。"

        ARCH="$(rpm --eval '%{_arch}')" ||
            die "无法识别 RPM 架构。"

        case "$ARCH" in

            x86_64|aarch64|ppc64le|s390x)
                ;;

            *)
                die "暂不支持当前 CPU 架构：$ARCH"
                ;;

        esac

    fi
}

# ============================================================
# 9. 软件包状态检查
# ============================================================

deb_pkg_installed() {
    local package="$1"
    local status rc

    if status="$(
        dpkg-query -W \
            -f='${db:Status-Status}\n' \
            "$package" 2>/dev/null
    )"; then

        [[ -n "$status" ]] ||
            die "无法确认软件包状态：$package"

        grep -qx 'installed' <<< "$status"

    else

        rc=$?

        (( rc == 1 )) ||
            die "dpkg-query 查询失败：$package"

        return 1

    fi
}

rpm_pkg_installed() {
    local package="$1"
    local result rc

    if result="$(
        rpm -q --qf '%{NAME}\n' "$package" 2>&1
    )"; then

        grep -Fxq -- "$package" <<< "$result" ||
            die "RPM 返回异常的软件包状态：$package"

        return 0

    else

        rc=$?

        if (( rc == 1 )) &&
            [[ "$result" == "package $package is not installed" ]]; then

            return 1

        fi

        log_message "$result"

        die "RPM 软件包查询失败：$package"

    fi
}

pkg_installed() {

    if [[ "$OS_FAMILY" == "deb" ]]; then
        deb_pkg_installed "$1"
    else
        rpm_pkg_installed "$1"
    fi
}

base_pkg_installed() {
    local package="$1"
    local path owner

    if pkg_installed "$package"; then
        return 0
    fi

    if [[ "$OS_FAMILY" != "rpm" ]]; then
        return 1
    fi

    case "$package" in

        curl)

            if pkg_installed curl-minimal &&
                command_exists curl; then

                return 0

            fi
            ;;

        git)

            if pkg_installed git-core &&
                command_exists git; then

                return 0

            fi
            ;;

        python3)

            if command_exists python3; then

                path="$(command -v python3)"

                if owner="$(
                    rpm -qf --qf '%{NAME}' "$path" 2>/dev/null
                )"; then

                    if [[ "$owner" =~ ^python3([.0-9-].*)?$ ]]; then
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

            return 0
            ;;

        curl)

            timeout -k 2 10 curl --version >/dev/null 2>&1
            ;;

        git)

            timeout -k 2 10 git --version >/dev/null 2>&1
            ;;

        python3)

            timeout -k 2 10 python3 -c \
                'import sys; sys.exit(0 if sys.version_info[0] == 3 else 1)' \
                >/dev/null 2>&1
            ;;

        *)

            return 1
            ;;

    esac
}

# ============================================================
# 10. APT 数据库检查
# ============================================================

apt_get() {

    DEBIAN_FRONTEND=noninteractive \
    APT_LISTCHANGES_FRONTEND=none \
        apt-get "${APT_OPTIONS[@]}" "$@"
}

apt_cache() {
    apt-cache "${APT_OPTIONS[@]}" "$@"
}

check_dpkg_state() {
    local output

    if ! output="$(dpkg --audit 2>&1)"; then

        log_message "$output"

        return 1

    fi

    if [[ -n "$output" ]]; then

        printf '%s\n' "$output" >> "$LOG_FILE"

        if awk '

            /^[[:space:]]*$/ { next }

            /^dpkg: warning: parsing file .*status[^/]*([, ]|$)/ {
                warning=1
                in_warning=1
                next
            }

            in_warning && /^[[:space:]]+/ {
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

    run_logged "APT 依赖关系检查" \
        apt_get check </dev/null ||
        return 1

    return 0
}

# ============================================================
# 11. RPM 数据库与依赖检查
# ============================================================

check_rpm_database() {

    if ! rpm -qa --qf '%{NAME}\n' \
        > "$WORK_DIR/rpm-packages" \
        2>> "$LOG_FILE"; then

        return 1

    fi

    [[ -s "$WORK_DIR/rpm-packages" ]]
}

rpm_audit_snapshot() {
    local destination="$1"
    local raw normalized
    local rc=0

    raw="$(mktemp "$WORK_DIR/rpm-audit.XXXXXXXX")" ||
        return 1

    normalized="$(mktemp "$WORK_DIR/rpm-normalized.XXXXXXXX")" ||
        return 1

    if [[ "$PKG_MANAGER" == "YUM" ]]; then

        yum \
            -q \
            --noplugins \
            --disablerepo='*' \
            check > "$raw" 2>&1 || rc=$?

    else

        dnf \
            -q \
            --noplugins \
            --disablerepo='*' \
            check > "$raw" 2>&1 || rc=$?

    fi

    cat "$raw" >> "$LOG_FILE" || return 1

    if (( VERBOSE )); then
        cat "$raw"
    fi

    # 保留诊断记录，不针对特定 VPS 或内核过滤异常。
    # 正常汇总、表头及空行不参与安装前后的对比。

    awk '

        /^[[:space:]]*$/ {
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
            sub(/^[[:space:]]+/, "")
            sub(/[[:space:]]+$/, "")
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

        [[ -s "$normalized" ]] || return 1

        # 在检查失败时，只认可已识别的软件包一致性诊断。
        # 遇到未知程序错误拒绝继续自动安装。

        if ! grep -Eiq \
            'duplicate|missing requires|missing requirement|installed conflicts|conflicts with|obsoletes|nothing provides|requires .*but none|missing provides' \
            "$normalized"; then

            return 1

        fi

    fi

    sort -u "$normalized" > "$destination" ||
        return 1

    rm -f -- "$raw" "$normalized"

    return 0
}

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

        warn "无法完整检查 RPM 依赖关系，自动安装功能将被禁用。"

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

# ============================================================
# 12. 第一阶段：系统环境
# ============================================================

ui_title "系统依赖安装与检查" "v${SCRIPT_VERSION}"

if (( CHECK_ONLY )); then

    printf '  %s\n' \
        '仅检查现有依赖，不安装软件或启动服务。'

else

    printf '  %s\n' \
        '仅补装缺失的依赖，保留现有软件和 Docker 数据。'

fi

ui_step 1 "系统环境"

detect_os

ui_field "操作系统      " "$OS_PRETTY"
ui_field "系统架构      " "$ARCH"
ui_field "包管理器      " "$PKG_MANAGER"

if (( CHECK_ONLY )); then

    ui_field "运行模式      " "仅检查"

else

    ui_field "运行模式      " "检查并补装"

fi

printf '\n'

log_message "OS=$OS_ID VERSION=$OS_VERSION ARCH=$ARCH"

if [[ "$OS_FAMILY" == "deb" ]]; then

    if check_dpkg_state; then

        ok "软件包状态检查通过。"

    elif (( CHECK_ONLY )); then

        record_failure "系统存在 APT 或 dpkg 状态异常。"

    else

        die "系统存在 APT 或 dpkg 状态异常，请先处理。"

    fi

else

    check_rpm_database ||
        die "RPM 软件包数据库读取失败。"

    ok "RPM 数据库读取正常。"

    initial_rpm_audit

    if (( RPM_USE_VAULT )); then

        warn "当前系统已停止维护，建议迁移至受支持的版本。"

    fi

fi

# ============================================================
# 13. APT 独立软件源环境
# ============================================================

prepare_apt() {
    local file name

    (( !APT_READY )) || return 0

    (( !CHECK_ONLY )) ||
        die "仅检查模式禁止初始化安装仓库。"

    APT_TEMP_DIR="$(
        mktemp -d /var/tmp/install-deps-apt.XXXXXXXX
    )" || die "无法创建 APT 临时目录。"

    mkdir -p \
        "$APT_TEMP_DIR/lists/partial" \
        "$APT_TEMP_DIR/archives/partial" \
        "$APT_TEMP_DIR/sources.list.d" \
        "$APT_TEMP_DIR/keyrings"

    chmod 0755 \
        "$APT_TEMP_DIR" \
        "$APT_TEMP_DIR/lists" \
        "$APT_TEMP_DIR/archives" \
        "$APT_TEMP_DIR/sources.list.d" \
        "$APT_TEMP_DIR/keyrings"

    id _apt >/dev/null 2>&1 ||
        die "系统缺少 APT 沙箱用户 _apt。"

    chown _apt:root \
        "$APT_TEMP_DIR/lists/partial" \
        "$APT_TEMP_DIR/archives/partial"

    chmod 0700 \
        "$APT_TEMP_DIR/lists/partial" \
        "$APT_TEMP_DIR/archives/partial"

    : > "$APT_TEMP_DIR/sources.list"

    if [[ "$OS_ID" == "debian" &&
          "$OS_VERSION" == "11" &&
          "${DEBIAN11_ARCHIVE:-0}" == "1" ]]; then

        cat > "$APT_TEMP_DIR/sources.list" <<'EOF'
deb [check-valid-until=no] http://archive.debian.org/debian bullseye main contrib non-free
deb [check-valid-until=no] http://archive.debian.org/debian-security bullseye-security main contrib non-free
EOF

        SOURCE_MODE="Debian Archive（临时）"

        info "正在使用 Debian 官方归档源。"

    else

        if [[ -e /etc/apt/sources.list ]]; then

            validate_root_file /etc/apt/sources.list

            cp -- /etc/apt/sources.list \
                "$APT_TEMP_DIR/sources.list"

        fi

        if [[ -d /etc/apt/sources.list.d ]]; then

            validate_root_dir /etc/apt/sources.list.d

            for file in \
                /etc/apt/sources.list.d/*.list \
                /etc/apt/sources.list.d/*.sources; do

                [[ -e "$file" ]] || continue

                validate_root_file "$file"

                name="$(basename "$file")"

                cp -- "$file" \
                    "$APT_TEMP_DIR/sources.list.d/$name" ||
                    die "无法复制软件源配置：$file"

                chmod 0600 "$APT_TEMP_DIR/sources.list.d/$name"

            done

        fi

        SOURCE_MODE="系统 APT 软件源"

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

    APT_READY=1
}

apt_update() {
    local output
    local rc=0

    prepare_apt

    (( !APT_UPDATED )) || return 0

    output="$(mktemp "$WORK_DIR/apt-update.XXXXXXXX")" ||
        die "无法创建 APT 输出文件。"

    info "正在更新软件包索引…"

    apt_get \
        -o APT::Update::Error-Mode=any \
        update > "$output" 2>&1 || rc=$?

    cat "$output" >> "$LOG_FILE"

    if (( VERBOSE )); then
        cat "$output"
    fi

    if (( rc != 0 )) ||
        grep -Eq \
            '^(Err:|E:|W: (Failed to fetch|Some index files failed))' \
            "$output"; then

        if (( !VERBOSE )); then
            show_error_log "$output"
        fi

        if [[ "$OS_ID" == "debian" &&
              "$OS_VERSION" == "11" &&
              "${DEBIAN11_ARCHIVE:-0}" != "1" ]]; then

            warn "如发行版已迁移至归档源，可使用 DEBIAN11_ARCHIVE=1 后重试。"

        fi

        die "软件包索引更新失败，请检查网络、软件源及签名。"

    fi

    rm -f -- "$output"

    APT_UPDATED=1

    ok "软件包索引更新完成。"
}

# ============================================================
# 14. APT 安装事务保护
# ============================================================

prepare_apt_guard() {
    local simulation="$1"
    local dir="$2"

    awk -v native="$ARCH" '

        $1 ~ /^(Inst|Remv|Purg)$/ {

            if ($1!="Inst")
                exit 1

            if ($3 !~ /^\(.+/)
                exit 1

            split($2, parts, ":")

            if (parts[1] !~ /^[a-z0-9][a-z0-9+.-]*$/)
                exit 1

            if (length(parts[3]))
                exit 1

            arch=(parts[2] ? parts[2] : native)

            if (arch !~ /^[a-z0-9-]+$/)
                exit 1

            version=substr($3,2)

            sub(/\)$/, "", version)

            if (version !~ /^[0-9A-Za-z.+:~-]+$/)
                exit 1

            print parts[1],arch,version

            seen++
        }

        END {
            if (!seen)
                exit 1
        }

    ' <<< "$simulation" > "$dir/plan" || return 1

    cat > "$dir/guard.awk" <<'GUARD'
function reject() {
    print "APT transaction differs from approved install-only plan." > "/dev/stderr"
    bad=1
    exit 1
}

BEGIN {

    while ((getline < plan)>0) {

        approved[$1,$2,$3]=1

        if ($2==native)
            approved[$1,"all",$3]=1
    }

    close(plan)
}

NR==1 {

    if ($0!="VERSION 3")
        reject()

    next
}

!actions {

    if (!NF)
        actions=1

    next
}

{

    if (NF<9)
        reject()

    if ($2!="-")
        reject()

    if ($5!="<")
        reject()

    if ($9=="**REMOVE**")
        reject()

    if (!(($1,$7,$6) in approved))
        reject()

    seen++
}

END {

    if (!seen || bad)
        exit 1
}
GUARD

    APT_GUARD_OPTIONS=(
        -o "DPkg::Pre-Install-Pkgs::=/usr/bin/awk -v plan=$dir/plan -v native=$ARCH -f $dir/guard.awk"
        -o "DPkg::Tools::options::/usr/bin/awk::Version=3"
        -o "DPkg::Tools::options::/usr/bin/awk::InfoFD=0"
    )
}

apt_install_safe() {
    local packages=("$@")
    local simulation count package
    local -a APT_GUARD_OPTIONS=()

    (( $# > 0 )) || return 0

    (( !CHECK_ONLY )) ||
        die "仅检查模式禁止安装软件包。"

    apt_update

    info "正在核对安装计划…"

    if ! simulation="$(
        apt_get \
            -s \
            --no-upgrade \
            --no-install-recommends \
            --no-remove \
            install "${packages[@]}" 2>&1
    )"; then

        printf '%s\n' "$simulation" >> "$LOG_FILE"

        printf '%s\n' "$simulation" |
            tail -n 20 >&2

        die "APT 无法生成安全的安装计划。"

    fi

    printf '%s\n' "$simulation" >> "$LOG_FILE"

    if (( VERBOSE )); then
        printf '%s\n' "$simulation"
    fi

    if grep -Eq '^(Remv|Purg) ' <<< "$simulation"; then

        grep -E '^(Remv|Purg) ' <<< "$simulation" >&2

        die "安装计划需要删除已有软件包，已取消安装。"

    fi

    if grep -Eq '^Inst [^ ]+ \[[^]]+\]' <<< "$simulation"; then

        grep -E '^Inst [^ ]+ \[[^]]+\]' <<< "$simulation" >&2

        die "安装计划需要升级、降级或替换已有软件包，已取消安装。"

    fi

    count="$(
        awk '$1=="Inst" {n++} END {print n+0}' <<< "$simulation"
    )"

    (( count > 0 )) ||
        die "没有可验证的新增安装计划。"

    info "安装计划：新增 $count 个，升级 0 个，删除 0 个。"

    if [[ -z "$APT_GUARD_DIR" ]]; then

        APT_GUARD_DIR="$(
            mktemp -d /run/install-deps-plan.XXXXXXXX
        )" || die "无法创建 APT 事务检查目录。"

    fi

    prepare_apt_guard "$simulation" "$APT_GUARD_DIR" ||
        die "无法生成 APT 事务保护规则。"

    info "正在下载并安装软件包…"

    run_logged "APT 安装事务" \
        apt_get \
            "${APT_GUARD_OPTIONS[@]}" \
            --no-upgrade \
            --no-install-recommends \
            --no-remove \
            install -y "${packages[@]}" </dev/null ||
        die "APT 安装失败，已完成的安装不会自动回滚。"

    for package in "${packages[@]}"; do

        pkg_installed "${package%%=*}" ||
            die "安装后软件包验证失败：${package%%=*}"

    done

    check_dpkg_state ||
        die "安装完成，但 APT 软件包状态检查未通过。"

    INSTALL_COUNT=$((INSTALL_COUNT + count))

    ok "已安装 $count 个软件包。"
}

# ============================================================
# 15. CentOS 软件源适配
# ============================================================

find_rpm_python() {
    local candidate

    if [[ "$PKG_MANAGER" == "YUM" ]]; then

        for candidate in \
            /usr/bin/python2 \
            /usr/bin/python2.7 \
            /usr/bin/python; do

            if [[ -x "$candidate" ]] &&
                "$candidate" -c 'import yum, rpm' \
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
            "$candidate" -c \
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
            '^[[:space:]]*\[(baseos|appstream|extras-common|crb)\][[:space:]]*$' \
            "$file"; then

            validate_root_file "$file"

            cp -- "$file" \
                "$RPM_REPO_DIR/$(basename "$file")" ||
                die "无法读取 CentOS 软件源配置：$file"

            count=$((count + 1))

        fi

    done

    (( count > 0 )) ||
        die "未找到 CentOS Stream 的系统软件源。"

    SOURCE_MODE="CentOS Stream 系统源"
}

# ============================================================
# 16. YUM / DNF 原生事务保护模块
# ============================================================

create_rpm_helper() {

    cat > "$RPM_HELPER" <<'PYTHON'
# -*- coding: utf-8 -*-

from __future__ import print_function

import os
import sys
import traceback
import collections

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


def check_plan(packages, before):

    if not packages:
        fail("Empty package transaction.")

    old_names = set(item[0] for item in before)
    new_names = set()

    for package in packages:

        name = str(package.name)
        source = package_source(package)

        if name in old_names:
            fail("Existing package would be changed: " + name)

        if name in new_names:
            fail("Multiple package versions selected: " + name)

        new_names.add(name)

        if str(package.arch) not in (ARCH, "noarch"):
            fail("Unexpected architecture: " + str(package))

        if name in DOCKER_NAMES and source != DOCKER_REPO:

            fail("Unexpected Docker package source: %s / %s" %
                 (name, source))

        if source == DOCKER_REPO and name not in DOCKER_NAMES:

            fail("Unexpected Docker repository package: " + name)

    for name in REQUESTED:

        if name not in new_names:
            fail("Requested package not present in plan: " + name)

    with open(PLAN_FILE, "w") as output:

        for package in packages:

            output.write(
                "%s\t%s\t%s\n" % (
                    package.name,
                    str(package),
                    package_source(package)
                )
            )

    print("Approved install-only transaction: %d package(s)." %
          len(packages))

    for package in packages:

        print("  + %s [%s]" % (
            package,
            package_source(package)
        ))

    sys.stdout.flush()


def check_result(before, packages):

    after = snapshot()
    expected = before.copy()

    for package in packages:
        expected[package_key(package)] += 1

    removed = before - after

    if removed:

        fail("Existing RPM records changed or disappeared: " +
             str(list(removed.keys())[:10]))

    missing = expected - after

    if missing:

        fail("Planned packages were not installed: " +
             str(list(missing.keys())[:10]))

    unexpected = after - expected

    if unexpected:

        fail("Unexpected package changes detected: " +
             str(list(unexpected.keys())[:10]))


def check_database_unchanged(before):

    if snapshot() != before:
        fail("RPM database changed after transaction approval.")


def key_callback(*args, **kwargs):

    # Only root-controlled repository configurations are used.
    # The Docker repository public key is fingerprint-checked
    # before the repository is configured.

    return True


def yum_run():

    import yum
    import yum.constants

    base = yum.YumBase()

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

        base.doRepoSetup()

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

        base.doSackSetup()
        base.doRpmDBSetup()

        if MODE == "available":

            name = REQUESTED[0]

            matches = [
                package
                for package in base.pkgSack.searchNevra(name=name)
                if package.repoid == DOCKER_REPO
                and package.arch in (ARCH, "noarch")
            ]

            if not matches:
                return 20

            selected = base.bestPackagesFromList(matches)[0]

            print("Available: %s" % selected)

            return 0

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

        allowed_actions = {
            yum.constants.TS_INSTALL,
            yum.constants.TS_TRUEINSTALL
        }

        packages = []

        for member in base.tsInfo.getMembers():

            if member.output_state not in allowed_actions:

                fail("Forbidden YUM transaction action: %s / %s" %
                     (member.po, member.output_state))

            packages.append(member.po)

        check_plan(packages, before)

        approved = fingerprint(packages)

        errors = base.downloadPkgs(packages)

        if errors:
            fail("RPM download failed: " + str(errors))

        for package in packages:

            result, message = base.sigCheckPkg(package)

            if result == 1:

                base.getKeyForPackage(
                    package,
                    callback=key_callback
                )

                result, message = base.sigCheckPkg(package)

            if result != 0:

                fail("RPM signature verification failed: %s / %s" %
                     (package, message))

        check_database_unchanged(before)

        current = []

        for member in base.tsInfo.getMembers():

            if member.output_state not in allowed_actions:

                fail("YUM action changed before execution.")

            current.append(member.po)

        if fingerprint(current) != approved:

            fail("YUM transaction changed before execution.")

        result = base.processTransaction()

        if hasattr(result, "return_code"):

            if result.return_code != 0:
                fail("YUM transaction returned an error.")

        check_result(before, packages)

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

        if MODE == "available":

            name = REQUESTED[0]

            matches = list(
                base.sack.query()
                .available()
                .filter(
                    name=name,
                    reponame=DOCKER_REPO,
                    arch=[ARCH, "noarch"]
                )
                .latest()
            )

            if not matches:
                return 20

            print("Available: %s" % max(matches))

            return 0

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

        items = list(base.transaction)

        if not items:
            fail("Empty DNF transaction.")

        install_action = getattr(
            dnf.transaction,
            "PKG_INSTALL",
            None
        )

        if install_action is None:

            fail("Unsupported DNF transaction API.")

        for item in items:

            if item.action != install_action:

                fail("Forbidden DNF transaction action: %s / %s" %
                     (item.pkg, item.action))

        if list(base.transaction.remove_set):

            fail("DNF transaction contains package removals.")

        packages = list(base.transaction.install_set)

        check_plan(packages, before)

        approved = fingerprint(packages)

        base.download_packages(packages)

        for package in packages:

            result, message = base.package_signature_check(
                package
            )

            if result == 1:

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

        check_database_unchanged(before)

        for item in base.transaction:

            if item.action != install_action:

                fail("DNF transaction changed before execution.")

        if list(base.transaction.remove_set):

            fail("DNF removal detected before execution.")

        current = list(base.transaction.install_set)

        if fingerprint(current) != approved:

            fail("DNF package selection changed before execution.")

        # DNF performs the RPM transaction using its native lock.
        # Do not create a second independent RPM database.

        base.do_transaction()

        check_result(before, packages)

        return 0

    finally:

        base.close()


def main():

    if MODE not in ("install", "available"):
        fail("Unsupported operation.")

    if not REQUESTED:
        fail("No requested package.")

    if MODE == "available" and len(REQUESTED) != 1:
        fail("Expected exactly one package.")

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
        "$RPM_PYTHON" "$RPM_HELPER" "$@"
}

rpm_available() {
    local package="$1"
    local output rc=0

    output="$(mktemp "$WORK_DIR/rpm-query.XXXXXXXX")" ||
        die "无法创建软件包查询文件。"

    rpm_helper available "$package" \
        > "$output" 2>&1 || rc=$?

    cat "$output" >> "$LOG_FILE"

    if (( VERBOSE )); then
        cat "$output"
    fi

    case "$rc" in

        0)

            rm -f -- "$output"

            return 0
            ;;

        20)

            rm -f -- "$output"

            return 1
            ;;

        *)

            if (( !VERBOSE )); then
                show_error_log "$output"
            fi

            die "查询 $package 失败，请检查仓库、网络及签名。"
            ;;

    esac
}

rpm_install_safe() {
    local packages=("$@")
    local output before after
    local count package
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

    rm -f -- "$WORK_DIR/rpm-plan"

    info "正在核对 $PKG_MANAGER 安装计划并安装缺失的软件包…"

    rpm_helper install "${packages[@]}" \
        > "$output" 2>&1 || rc=$?

    cat "$output" >> "$LOG_FILE"

    if (( VERBOSE )); then
        cat "$output"
    fi

    if (( rc != 0 )); then

        if (( !VERBOSE )); then
            show_error_log "$output"
        fi

        die "$PKG_MANAGER 安装失败或事务未通过安全检查。"

    fi

    [[ -s "$WORK_DIR/rpm-plan" ]] ||
        die "未获得可验证的 RPM 安装计划。"

    count="$(
        awk 'END {print NR+0}' "$WORK_DIR/rpm-plan"
    )"

    (( count > 0 )) ||
        die "RPM 安装事务为空。"

    info "安装结果：新增 $count 个，升级 0 个，删除 0 个。"

    if (( !VERBOSE )); then

        awk -F '\t' -v total="$count" '

            NR<=12 {
                printf "          [%d/%d] %s\n", NR,total,$1
            }

            END {

                if (NR>12)
                    printf "          ... and %d more packages\n", NR-12
            }

        ' "$WORK_DIR/rpm-plan"

    fi

    for package in "${packages[@]}"; do

        pkg_installed "$package" ||
            die "软件包安装后验证失败：$package"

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

    INSTALL_COUNT=$((INSTALL_COUNT + count))

    rm -f -- "$output"

    ok "软件包安装完成，未发现新增的依赖诊断记录。"
}

# ============================================================
# 17. 统一安装入口
# ============================================================

install_packages() {

    (( $# > 0 )) || return 0

    if [[ "$OS_FAMILY" == "deb" ]]; then

        apt_install_safe "$@"

    else

        rpm_install_safe "$@"

    fi
}

# ============================================================
# 18. 第二阶段：基础依赖
# ============================================================

ui_step 2 "基础依赖"

for package in ca-certificates curl git python3; do

    if base_pkg_installed "$package"; then

        if ! base_command_valid "$package"; then

            if (( CHECK_ONLY )); then

                record_failure "$package 已安装，但对应命令不可用。"

                continue

            fi

            die "$package 已登记安装，但对应命令不可用，请先修复。"

        fi

        if [[ "$OS_FAMILY" == "rpm" &&
              "$package" == "curl" ]] &&
            ! pkg_installed curl; then

            installed "curl（由 curl-minimal 提供）"

        elif [[ "$OS_FAMILY" == "rpm" &&
                "$package" == "git" ]] &&
            ! pkg_installed git; then

            installed "git（由 git-core 提供）"

        else

            installed "$package"

        fi

    else

        missing "$package"

        MISSING_PACKAGES+=("$package")

        if (( CHECK_ONLY )); then
            ERROR_COUNT=$((ERROR_COUNT + 1))
        fi

    fi

done

printf '\n'

if (( ${#MISSING_PACKAGES[@]} > 0 )); then

    if (( CHECK_ONLY )); then

        info "缺少 ${#MISSING_PACKAGES[@]} 项基础依赖。"

    else

        info "需要补装 ${#MISSING_PACKAGES[@]} 项基础依赖。"

        install_packages "${MISSING_PACKAGES[@]}"

    fi

else

    if (( ERROR_COUNT == 0 )); then
        ok "基础依赖齐全，无需安装。"
    fi

fi

# ============================================================
# 19. HTTPS 下载及 GPG 公钥验证
# ============================================================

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
    local file="$1"
    local expected="$2"
    local gpg home details

    [[ -s "$file" && -f "$file" && ! -L "$file" ]] ||
        return 1

    grep -qx -- \
        '-----BEGIN PGP PUBLIC KEY BLOCK-----' "$file" ||
        return 1

    grep -qx -- \
        '-----END PGP PUBLIC KEY BLOCK-----' "$file" ||
        return 1

    gpg="$(find_gpg)" || return 1

    home="$(mktemp -d "$WORK_DIR/gpg.XXXXXXXX")" ||
        return 1

    chmod 0700 "$home"

    timeout -k 2 20 "$gpg" \
        --no-options \
        --batch \
        --no-tty \
        --homedir "$home" \
        --import "$file" >> "$LOG_FILE" 2>&1 ||
        return 1

    details="$(
        timeout -k 2 20 "$gpg" \
            --no-options \
            --batch \
            --no-tty \
            --homedir "$home" \
            --with-colons \
            --fingerprint \
            --list-keys 2>> "$LOG_FILE"
    )" || return 1

    awk -F: -v expected="$expected" '

        $1=="pub" {
            pubs++
            primary=1
            next
        }

        $1=="sub" {
            primary=0
        }

        $1=="fpr" && primary {

            if (toupper($10)==expected)
                valid++

            primary=0
        }

        END {
            exit !(pubs==1 && valid==1)
        }

    ' <<< "$details"
}

# ============================================================
# 20. Docker 官方 APT 软件源
# ============================================================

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

                awk '

                    BEGIN {
                        RS=""
                        ORS="\n\n"
                    }

                    {
                        if ($0 ~ /https?:\/\/download\.docker\.com\/linux\//)
                            next

                        print
                    }

                ' "$file" > "$tmp" ||
                    die "无法处理临时 Docker 软件源。"
                ;;

            *)

                awk '

                    /^[[:space:]]*deb(-src)?[[:space:]]+/ &&
                    /https?:\/\/download\.docker\.com\/linux\// {
                        next
                    }

                    {
                        print
                    }

                ' "$file" > "$tmp" ||
                    die "无法处理临时 Docker 软件源。"
                ;;

        esac

        cat "$tmp" > "$file" ||
            die "无法写入临时 Docker 软件源。"

        rm -f -- "$tmp"

    done
}

configure_apt_docker_repo() {
    local base key source

    (( !APT_DOCKER_READY )) || return 0

    prepare_apt

    info "正在配置 Docker 官方软件源…"

    base="https://download.docker.com/linux/$OS_ID"

    key="$APT_TEMP_DIR/keyrings/docker.asc"
    source="$APT_TEMP_DIR/sources.list.d/install-deps-docker.list"

    remove_temporary_docker_entries

    if [[ -e "$source" ]]; then
        die "临时软件源名称冲突，拒绝覆盖已有配置。"
    fi

    download_https_file "$base/gpg" "$key"

    if find_gpg >/dev/null; then

        validate_gpg_key "$key" "$DOCKER_APT_FPR" ||
            die "Docker 官方公钥指纹验证失败。"

    else

        grep -qx -- \
            '-----BEGIN PGP PUBLIC KEY BLOCK-----' "$key" ||
            die "Docker 公钥格式异常。"

        grep -qx -- \
            '-----END PGP PUBLIC KEY BLOCK-----' "$key" ||
            die "Docker 公钥格式异常。"

        info "将由 APT 验证指定的 Docker 公钥及仓库签名。"

    fi

    chmod 0644 "$key"

    printf 'deb [arch=%s signed-by=%s,%s] %s %s stable\n' \
        "$ARCH" \
        "$key" \
        "$DOCKER_APT_FPR" \
        "$base" \
        "$OS_CODENAME" > "$source"

    chmod 0644 "$source"

    APT_UPDATED=0

    apt_update

    APT_DOCKER_READY=1

    ok "Docker 官方软件源及签名验证通过。"
}

# ============================================================
# 21. Docker 官方 RPM 软件源
# ============================================================

configure_rpm_docker_repo() {
    local key source

    (( !RPM_DOCKER_READY )) || return 0

    prepare_rpm

    info "正在配置 Docker 官方软件源…"

    if ! find_gpg >/dev/null; then

        if pkg_installed gnupg2 ||
            pkg_installed gnupg2-minimal; then

            die "GPG 已登记安装，但公钥检查命令不可用。"

        fi

        info "正在补装公钥验证工具…"

        rpm_install_safe gnupg2

    fi

    key="$WORK_DIR/docker-rpm.asc"
    source="$RPM_REPO_DIR/install-deps-docker.repo"

    download_https_file "$DOCKER_RPM_BASE/gpg" "$key"

    validate_gpg_key "$key" "$DOCKER_RPM_FPR" ||
        die "Docker RPM 公钥指纹验证失败。"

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

# ============================================================
# 22. APT 候选版本及来源检查
# ============================================================

candidate_origin_ok() {
    local mode="$1"
    local version="$2"
    local policy="$3"

    awk \
        -v candidate="$version" \
        -v mode="$mode" \
        -v os="$OS_ID" \
        -v suite="$OS_CODENAME" \
        -v arch="$ARCH" '

        function valid(   url,host,release,component,parts) {

            if (NF<4 || ($4!=arch && $4!="all"))
                return 0

            url=$2

            sub(/\/$/, "", url)

            if (mode=="docker")
                return url=="https://download.docker.com/linux/" os &&
                       $3==suite "/stable"

            if (url !~ /^https?:\/\//)
                return 0

            sub(/^https?:\/\//, "", url)

            host=url

            sub(/\/.*/, "", host)
            sub(/:(80|443)$/, "", host)

            if (host !~ /^[a-z0-9.-]+$/)
                return 0

            if (os=="debian" && host !~ /(^|\.)debian\.org$/)
                return 0

            if (os=="ubuntu" && host !~ /(^|\.)ubuntu\.com$/)
                return 0

            if (split($3,parts,"/")!=2)
                return 0

            release=parts[1]
            component=parts[2]

            return (release==suite ||
                    release==suite "-updates" ||
                    release==suite "-security" ||
                    release==suite "-backports") &&
                    component ~ /^(main|universe)$/
        }

        /^[[:space:]]*Version table:/ {

            table=1

            next
        }

        table && NF {

            sub(/^[[:space:]]*\*\*\*[[:space:]]+/, "")

            if (NF>=2 && $2 ~ /^-?[0-9]+$/) {

                active=("v" $1=="v" candidate)

                next
            }

            if (!active)
                next

            if (NF==2 &&
                $1 ~ /^[0-9]+$/ &&
                $2=="/var/lib/dpkg/status")
                next

            if ($1 !~ /^-?[0-9]+$/ || !valid())
                bad=1
            else
                found=1
        }

        END {
            exit !(found && !bad)
        }

    ' <<< "$policy"
}

verify_apt_candidate() {
    local package="$1"
    local mode="$2"
    local policy candidate

    VERIFIED_VERSION=""

    policy="$(apt_cache policy "$package" 2>&1)" ||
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
        die "候选软件包版本格式异常：$package"

    candidate_origin_ok "$mode" "$candidate" "$policy" ||
        die "$package 的来源、发行代号或架构不符合要求。"

    VERIFIED_VERSION="$candidate"

    return 0
}

# ============================================================
# 23. Docker 安装队列
# ============================================================

queue_docker_package() {
    local package="$1"
    local requirement="${2:-required}"

    if pkg_installed "$package"; then

        installed "$package"

        return 0

    fi

    if [[ "$OS_FAMILY" == "deb" ]]; then

        if verify_apt_candidate "$package" docker; then

            DOCKER_PACKAGES+=("$package=$VERIFIED_VERSION")

            return 0

        fi

    else

        if rpm_available "$package"; then

            DOCKER_PACKAGES+=("$package")

            return 0

        fi

    fi

    if [[ "$requirement" == "recommended" ]]; then

        BUILDX_DETAIL="当前软件源未提供可用的 Buildx"

        warn "$BUILDX_DETAIL，跳过推荐插件。"

        BUILDX_WARNED=1

        return 0

    fi

    die "Docker 官方仓库没有可用的 $package。"
}

queue_distro_compose() {
    local package

    for package in docker-compose-v2 docker-compose; do

        verify_apt_candidate "$package" distro ||
            continue

        dpkg --compare-versions "${VERIFIED_VERSION#*:}" ge 2 ||
            continue

        if pkg_installed "$package"; then

            die "$package 已安装，但 docker compose 不可用。"

        fi

        DOCKER_PACKAGES+=("$package=$VERIFIED_VERSION")

        return 0

    done

    die "发行版没有来源可验证的 Compose V2 或更高版本。"
}

queue_distro_buildx() {

    if verify_apt_candidate docker-buildx distro; then

        DOCKER_PACKAGES+=("docker-buildx=$VERIFIED_VERSION")

    else

        BUILDX_DETAIL="发行版软件源未提供 Buildx"

        warn "$BUILDX_DETAIL，跳过推荐插件。"

        BUILDX_WARNED=1

    fi
}

# ============================================================
# 24. Docker 服务
# ============================================================

docker_ready() {

    timeout -k 2 10 docker info >/dev/null 2>&1
}

wait_for_docker() {
    local attempt

    for ((attempt=1; attempt<=20; attempt++)); do

        if timeout -k 1 3 docker info >/dev/null 2>&1; then

            return 0

        fi

        if (( attempt < 20 )); then
            sleep 1
        fi

    done

    return 1
}

ensure_docker_service() {

    if docker_ready; then

        DOCKER_RUNNING=1

        return 0

    fi

    if (( CHECK_ONLY )); then

        return 1

    fi

    is_systemd ||
        die "当前系统未使用 systemd，无法自动启动 Docker。"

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
            --format '{{.Client.Version}}|{{.Server.Version}}' \
            2>> "$LOG_FILE"
    )" || return 1

    [[ "$versions" == *"|"* ]] || return 1

    client="${versions%%|*}"
    server="${versions#*|}"

    [[ "$client" =~ ^[0-9]+\.[0-9]+ ]] || return 1

    [[ "$server" =~ ^[0-9]+\.[0-9]+ ]] || return 1

    DOCKER_CLIENT_VERSION="$client"
    DOCKER_SERVER_VERSION="$server"

    return 0
}

check_existing_docker() {
    local identity

    if pkg_installed podman-docker; then

        if (( CHECK_ONLY )); then

            record_failure "检测到 Podman 的 Docker 兼容层。"

            return 0

        fi

        die "检测到 Podman 的 Docker 兼容层，拒绝替换现有运行时。"

    fi

    if ! command_exists docker; then
        return 0
    fi

    if ! identity="$(
        timeout -k 2 10 docker --version 2>&1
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

    [[ "${identity,,}" == *"docker"* ]] || {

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
    local package

    (( !CHECK_ONLY )) ||
        die "仅检查模式禁止安装 Docker。"

    is_systemd ||
        die "当前环境未使用 systemd，无法安全安装 Docker。"

    for package in docker-ce docker-ce-cli; do

        if pkg_installed "$package"; then

            die "$package 已安装，但 docker 命令不可用。"

        fi

    done

    if [[ "$OS_FAMILY" == "deb" ]]; then

        if pkg_installed docker.io ||
            pkg_installed docker-cli; then

            die "检测到已有 Docker 软件包，拒绝自动替换。"

        fi

    else

        for package in \
            docker \
            docker-client \
            docker-common \
            docker-engine \
            docker-latest \
            docker-client-latest; do

            if pkg_installed "$package"; then

                die "检测到已有 Docker 软件包 $package，拒绝自动替换。"

            fi

        done

    fi

    if command_exists dockerd ||
        [[ -S /var/run/docker.sock ]]; then

        die "检测到已有 Docker 服务或套接字，拒绝覆盖现有安装。"

    fi

    info "准备安装 Docker CE。"

    configure_docker_repo

    DOCKER_PACKAGES=()

    for package in \
        docker-ce \
        docker-ce-cli \
        containerd.io \
        docker-compose-plugin; do

        queue_docker_package "$package"

    done

    if ! pkg_installed docker-buildx-plugin &&
        ! pkg_installed docker-buildx; then

        queue_docker_package docker-buildx-plugin recommended

    fi

    (( ${#DOCKER_PACKAGES[@]} > 0 )) ||
        die "没有可用的 Docker 安装计划。"

    install_packages "${DOCKER_PACKAGES[@]}"

    command_exists docker ||
        die "Docker 安装后未找到 docker 命令。"

    DOCKER_FRESH=1
    DOCKER_AVAILABLE=1

    run_logged "设置 Docker 开机启动" \
        timeout -k 5 100 systemctl enable docker ||
        die "无法设置 Docker 开机启动。"

    ok "Docker 安装完成，已设置开机启动。"
}

# ============================================================
# 25. 第三阶段：Docker 引擎
# ============================================================

ui_step 3 "Docker 引擎"

check_existing_docker

if (( !DOCKER_AVAILABLE )); then

    if (( CHECK_ONLY )); then

        if ! command_exists docker; then

            missing "Docker Engine"

            ERROR_COUNT=$((ERROR_COUNT + 1))

        fi

    else

        install_docker_engine

    fi

fi

if (( DOCKER_AVAILABLE )); then

    if ensure_docker_service; then

        if read_docker_versions; then

            if [[ "$DOCKER_CLIENT_VERSION" == "$DOCKER_SERVER_VERSION" ]]; then

                installed "Docker Engine $DOCKER_SERVER_VERSION"

            else

                ui_field "客户端版本    " "$DOCKER_CLIENT_VERSION"
                ui_field "服务端版本    " "$DOCKER_SERVER_VERSION"

                warn "Docker 客户端与服务端版本不同，保留现有安装。"

            fi

            ok "Docker 服务运行正常。"

        elif (( CHECK_ONLY )); then

            record_failure "无法获取 Docker 客户端或服务端版本。"

        else

            die "无法获取 Docker 客户端或服务端版本。"

        fi

    else

        record_failure "Docker 服务未运行或本机套接字不可用。"

    fi

fi

# ============================================================
# 26. Docker Compose 检查
# ============================================================

probe_compose() {
    local output rc
    local version major

    COMPOSE_STATE="unavailable"
    COMPOSE_VERSION=""

    if output="$(
        timeout -k 2 10 docker compose version 2>&1
    )"; then

        if [[ "$output" =~ (^|[[:space:]])v?([0-9]+)\.([0-9]+)(\.[0-9]+)?[0-9A-Za-z.+_-]* ]]; then

            major="${BASH_REMATCH[2]}"
            version="${BASH_REMATCH[0]}"

            version="${version#"${version%%[![:space:]]*}"}"

            COMPOSE_VERSION="${version#v}"

            if [[ "$major" =~ ^([2-9]|[1-9][0-9]+)$ ]]; then

                COMPOSE_STATE="ready"

            else

                COMPOSE_STATE="too-old"

            fi

        fi

        return 0

    else

        rc=$?

    fi

    log_message "$output"

    if (( rc >= 124 )); then
        return 0
    fi

    if pkg_installed docker-compose-plugin ||
        pkg_installed docker-compose-v2; then

        return 0

    fi

    case "${output,,}" in

        *"compose"*"not a docker command"*|\
        *"unknown command"*"compose"*|\
        *"unknown subcommand"*"compose"*)

            COMPOSE_STATE="missing"
            ;;

    esac

    return 0
}

# ============================================================
# 27. Docker Buildx 检查
# ============================================================

probe_buildx() {
    local output rc line
    local version_re

    version_re='^((github\.com/docker/buildx|[Dd]ocker [Bb]uildx|[Bb]uildx)[[:space:]]+)?(version[[:space:]]+)?(v?[0-9]+\.[0-9]+[0-9A-Za-z.+:~_-]*)([[:space:]]|$)'

    BUILDX_STATE="unavailable"
    BUILDX_VERSION=""

    if output="$(
        timeout -k 2 10 docker buildx version 2>&1
    )"; then

        while IFS= read -r line; do

            if [[ "$line" =~ $version_re ]]; then

                BUILDX_VERSION="${BASH_REMATCH[4]#v}"
                BUILDX_STATE="ready"
                BUILDX_DETAIL=""

                return 0

            fi

        done <<< "$output"

        BUILDX_DETAIL="无法识别 Buildx 版本"

        return 0

    else

        rc=$?

    fi

    log_message "$output"

    if (( rc >= 124 )); then

        BUILDX_DETAIL="Buildx 检查超时或无法执行"

    elif pkg_installed docker-buildx-plugin ||
         pkg_installed docker-buildx; then

        BUILDX_DETAIL="Buildx 已安装但无法调用"

    else

        case "${output,,}" in

            *"buildx"*"not a docker command"*|\
            *"unknown command"*"buildx"*|\
            *"unknown subcommand"*"buildx"*)

                BUILDX_STATE="missing"

                if [[ -z "$BUILDX_DETAIL" ]]; then
                    BUILDX_DETAIL="未安装"
                fi
                ;;

            *)

                BUILDX_DETAIL="无法确认 Buildx 状态"
                ;;

        esac

    fi

    return 0
}

# ============================================================
# 28. 第四阶段：Docker 插件
# ============================================================

ui_step 4 "Docker 插件"

NEED_COMPOSE=0
NEED_BUILDX=0

DOCKER_PACKAGES=()

if (( DOCKER_AVAILABLE )); then

    probe_compose

    case "$COMPOSE_STATE" in

        ready)

            installed "Docker Compose $COMPOSE_VERSION"
            ;;

        missing)

            missing "Docker Compose（必需）"

            if (( CHECK_ONLY )); then

                ERROR_COUNT=$((ERROR_COUNT + 1))

            else

                NEED_COMPOSE=1

            fi
            ;;

        too-old)

            if (( CHECK_ONLY )); then

                record_failure "Docker Compose 版本低于 V2。"

            else

                die "当前 Compose 版本低于 V2，拒绝自动替换。"

            fi
            ;;

        *)

            if (( CHECK_ONLY )); then

                record_failure "Docker Compose 无法正常调用。"

            else

                die "无法确认 Compose 状态，拒绝覆盖现有插件。"

            fi
            ;;

    esac

    probe_buildx

    case "$BUILDX_STATE" in

        ready)

            installed "Docker Buildx $BUILDX_VERSION"
            ;;

        missing)

            if (( CHECK_ONLY )); then

                warn "未安装 Docker Buildx，本机镜像构建可能受影响。"

                BUILDX_WARNED=1

            elif (( !DOCKER_FRESH )); then

                missing "Docker Buildx（推荐）"

                NEED_BUILDX=1

            fi
            ;;

        unavailable)

            warn "$BUILDX_DETAIL，本次不自动替换。"

            BUILDX_WARNED=1
            ;;

    esac

else

    COMPOSE_STATE="unchecked"
    BUILDX_STATE="unchecked"

    info "Docker CLI 不可用，跳过插件调用检查。"

fi

if (( !CHECK_ONLY && (NEED_COMPOSE || NEED_BUILDX) )); then

    if pkg_installed docker-ce-cli; then

        configure_docker_repo

        if (( NEED_COMPOSE )); then

            queue_docker_package docker-compose-plugin

        fi

        if (( NEED_BUILDX )); then

            queue_docker_package docker-buildx-plugin recommended

        fi

    elif [[ "$OS_FAMILY" == "deb" ]] &&
        { pkg_installed docker.io ||
          pkg_installed docker-cli; }; then

        info "当前 Docker CLI 由发行版提供，将使用发行版插件。"

        apt_update

        if (( NEED_COMPOSE )); then

            queue_distro_compose

        fi

        if (( NEED_BUILDX )); then

            queue_distro_buildx

        fi

    else

        if (( NEED_COMPOSE )); then

            die "无法确认 Docker CLI 安装渠道，请按原渠道补装 Compose V2。"

        fi

        BUILDX_DETAIL="无法确认 Docker CLI 安装渠道"

        warn "$BUILDX_DETAIL，跳过 Buildx 自动安装。"

        BUILDX_WARNED=1

    fi

    if (( ${#DOCKER_PACKAGES[@]} > 0 )); then

        install_packages "${DOCKER_PACKAGES[@]}"

    fi

fi

# ============================================================
# 29. 第五阶段：最终验证
# ============================================================

ui_step 5 "最终验证"

if (( !CHECK_ONLY )); then

    for package in ca-certificates curl git python3; do

        base_pkg_installed "$package" ||
            die "最终检查失败：缺少 $package。"

        base_command_valid "$package" ||
            die "最终检查失败：$package 无法正常使用。"

    done

    docker_ready ||
        die "最终检查失败：Docker 服务不可用。"

    read_docker_versions ||
        die "最终检查失败：无法获取 Docker 版本。"

    probe_compose

    [[ "$COMPOSE_STATE" == "ready" ]] ||
        die "最终检查失败：Docker Compose V2 或更高版本不可用。"

    if [[ "$BUILDX_STATE" != "unavailable" ]]; then

        probe_buildx

    fi

fi

if (( ERROR_COUNT == 0 )); then

    if [[ "$BUILDX_STATE" == "ready" ]]; then

        ok "基础依赖、Docker 服务及插件验证通过。"

    else

        ok "必需依赖验证通过。"

        if (( !BUILDX_WARNED )); then

            warn "Docker Buildx 不可用，本机镜像构建可能受影响。"

        fi

    fi

else

    err "有 $ERROR_COUNT 项必需检查未通过。"

fi

# ============================================================
# 30. 结果汇总
# ============================================================

ui_title "检查结果"

ui_field "操作系统      " "$OS_PRETTY"
ui_field "系统架构      " "$ARCH"
ui_field "包管理器      " "$PKG_MANAGER"

if (( !CHECK_ONLY || ${#MISSING_PACKAGES[@]} == 0 )); then

    BASE_READY=1

    for package in ca-certificates curl git python3; do

        if ! base_pkg_installed "$package" ||
            ! base_command_valid "$package"; then

            BASE_READY=0

        fi

    done

    if (( BASE_READY )); then

        ui_field "基础依赖      " "全部就绪"

    else

        ui_field "基础依赖      " "存在异常"

    fi

else

    ui_field "基础依赖      " "缺少 ${#MISSING_PACKAGES[@]} 项"

fi

printf '\n'

ui_field "Docker 客户端 " "${DOCKER_CLIENT_VERSION:-不可用}"
ui_field "Docker 服务端 " "${DOCKER_SERVER_VERSION:-不可用}"

case "$COMPOSE_STATE" in

    ready)

        ui_field "Docker Compose" "$COMPOSE_VERSION"
        ;;

    too-old)

        ui_field "Docker Compose" "$COMPOSE_VERSION（版本过低）"
        ;;

    missing)

        ui_field "Docker Compose" "未安装"
        ;;

    unchecked)

        ui_field "Docker Compose" "未检查"
        ;;

    *)

        ui_field "Docker Compose" "不可用"
        ;;

esac

case "$BUILDX_STATE" in

    ready)

        ui_field "Docker Buildx " "$BUILDX_VERSION"
        ;;

    unchecked)

        ui_field "Docker Buildx " "未检查"
        ;;

    *)

        ui_field "Docker Buildx " "${BUILDX_DETAIL:-未安装}"
        ;;

esac

if (( DOCKER_RUNNING )); then

    ui_field "服务状态      " "运行正常"

else

    ui_field "服务状态      " "不可用"

fi

printf '\n'

if (( CHECK_ONLY )); then

    ui_field "执行模式      " "仅检查，未执行安装"

else

    ui_field "新增软件包    " "$INSTALL_COUNT 个"

    if (( DOCKER_FRESH )); then

        ui_field "Docker 引擎   " "全新安装"
        ui_field "开机启动      " "已启用"

    elif (( DOCKER_STARTED )); then

        ui_field "Docker 引擎   " "沿用现有安装，已启动服务"

    else

        ui_field "Docker 引擎   " "沿用现有安装"

    fi

fi

if [[ "$SOURCE_MODE" != "未使用" ]]; then

    ui_field "安装软件源    " "$SOURCE_MODE"

fi

if [[ "$OS_FAMILY" == "rpm" ]]; then

    if (( RPM_AUDIT_COUNT > 0 || !RPM_AUDIT_AVAILABLE )); then

        ui_field "RPM 依赖状态  " "$RPM_AUDIT_STATUS"

    fi

fi

ui_rule

if (( ERROR_COUNT > 0 )); then

    err "检查未通过，请处理上方列出的必需依赖问题。"

    printf '\n'

    exit 2

fi

if (( CHECK_ONLY )); then

    ok "必需依赖检查通过。"

elif (( INSTALL_COUNT > 0 )); then

    ok "依赖安装完成，所需环境均已就绪。"

elif (( DOCKER_STARTED )); then

    ok "所需依赖均已就绪，Docker 服务已启动。"

else

    ok "所需依赖均已就绪，无需补装。"

fi

printf '\n'

exit 0
