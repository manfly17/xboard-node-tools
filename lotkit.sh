#!/usr/bin/env bash
# LotSpeed 编译环境安装脚本。仅接管 /opt/lotspeed 的默认 GNU make 目标。
# uk0/lotspeed ml-tcp 3df7cb1e3526526496191edb00e2e4e92e7da761
# 启动检查和日志故障不能依赖 Bash 界面或日志函数。
lotkit_error_line() {
    if [ -t 2 ] && [ -n "${TERM:-}" ] && [ "$TERM" != dumb ] && [ "$TERM" != unknown ] && [ -z "${NO_COLOR+x}" ]; then
        printf '  \033[31m[错误] %s\033[0m\n' "$1" >&2
    else
        printf '  [错误] %s\n' "$1" >&2
    fi
}
if [ -z "${BASH_VERSION:-}" ] || [ "${BASH_VERSION%%.*}" -lt 4 ]; then
    lotkit_error_line '需要 Bash 4.0 或更高版本。'
    exit 2
fi
if [[ ${BASH_SOURCE[0]:-} != "$0" ]]; then
    lotkit_error_line '请保存文件并运行 bash lotkit.sh。'
    unset -f lotkit_error_line
    return 2
fi
set -Eeuo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin LC_ALL=C
unset BASH_ENV ENV CDPATH GLOBIGNORE TAR_OPTIONS XZ_DEFAULTS XZ_OPT GZIP BZIP2 \
    LD_PRELOAD LD_AUDIT LD_LIBRARY_PATH GCC_EXEC_PREFIX COMPILER_PATH LIBRARY_PATH \
    MAKEFLAGS MFLAGS GNUMAKEFLAGS MAKEFILES MAKELEVEL MAKEOVERRIDES \
    MODPROBE_OPTIONS APT_CONFIG DPKG_ROOT DPKG_ADMINDIR DEBCONF_DB_OVERRIDE \
    PYTHONPATH PYTHONHOME PERL5OPT PERL5LIB GREP_OPTIONS
readonly BASE=/opt/lotspeed
readonly ENTRY=$BASE/GNUmakefile
readonly UPSTREAM=https://raw.githubusercontent.com/uk0/lotspeed/ml-tcp
readonly CSHA=0c8a7833c9d65b5af902e0681e2ed408a2b6df405d0a67232c75279c1ea30085
readonly MSHA=f02e6066a8e78b5b2b6e02d814e2574583a83d795ba3467f14acbfba702a56ba
readonly ISHA=85b7839d905bd3bd7dcb6831a5e8e71f2375d0334fe65bfccb61fde7a84e72b6
readonly SERVICE=lotspeed-boot.service
KREL='' MODDIR='' flavor=deb os='' osver='' suite='' stream=0
stage='' state='' work='' active='' pkgdir='' ip_stage=''
run_log='' logdir='' ask_log=0 verbose=0 prepared=0
cyan='' green='' amber='' red='' reset='' pad='    ' rule=''
if [[ ${LS_VERBOSE:-0} == 1 ]]; then verbose=1; fi

ui_start() {
    local fd=2 cols=${COLUMNS:-80} size=''
    if [[ $1 == help ]]; then fd=1; fi
    if [[ -t $fd ]]; then
        size=$(stty size <&"$fd" 2>/dev/null || true)
        if [[ ${size##* } =~ ^[1-9][0-9]*$ ]]; then cols=${size##* }; fi
        if [[ -n ${TERM:-} && $TERM != dumb && $TERM != unknown && -z ${NO_COLOR+x} ]]; then
            cyan=$'\033[36m' green=$'\033[32m' amber=$'\033[33m' red=$'\033[31m' reset=$'\033[0m'
        fi
    fi
    [[ $cols =~ ^[1-9][0-9]{0,3}$ ]] || cols=80
    if (( cols < 56 )); then pad='  '; fi
    if (( cols > 56 )); then cols=56; fi
    if (( cols > 6 )); then
        printf -v rule '%*s' "$((cols-4))" ''
        rule=${rule// /-}
    fi
}
heading() { printf '\n  %s%s%s\n  %s\n' "$cyan" "$1" "$reset" "$rule"; }
ui_print() {
    local msg=$1 color=${2:-} fd=2
    # 只在终端渲染颜色，正文和日志不写入转义序列。
    if [[ -n $run_log ]]; then fd=8; fi
    printf '%s%s%s\n' "$color" "$msg" "${color:+$reset}" >&"$fd"
    if [[ -n $run_log ]]; then
        printf '%s\n' "$msg" >>"$run_log" || log_error
    fi
}
step() { ui_print "  [$1/3] $2" "$cyan"; }
progress() { ui_print "$pad$1" "$cyan"; }
info() { ui_print "$pad$*"; }
field() { info "$1  $2"; }
success() { ui_print "$pad$1" "$green"; }
warn() { ui_print "  [警告] $1" "$amber"; }
error() { ui_print "  [错误] $1" "$red"; }
die() {
    error "$1"
    if [[ -n ${2:-} ]]; then info "$2"; fi
    exit 1
}
detail() {
    if (( verbose )); then info "$@"
    elif [[ -n $run_log ]]; then printf '%s\n' "$*" >>"$run_log" || log_error; fi
}
usage() {
    heading 'LotSpeed 编译环境安装脚本'
    cat <<HELP
  bash lotkit.sh
    安装编译依赖和 iperf3，试编译 LotSpeed 5.6。
    不加载模块，不修改网络参数或默认编译器。

  支持 Debian、Ubuntu 和 CentOS，需 root 权限。
  ${cyan}BBRplus 内核（x86_64）$reset
    Debian / Ubuntu   6.0.19、6.2.16、6.3.13
                      6.4.16、6.5.13、6.7.9
    EL7 / EL8         6.7.9

  ${cyan}其他操作$reset
    bash lotkit.sh verify
      检查已加载的模块、网络设置和自启配置
    bash lotkit.sh after-reboot
      复查重启后的模块和服务状态
    bash lotkit.sh remove
      移除编译入口和私有构建文件
      保留模块、网络设置、系统包和 iperf3

  ${cyan}显示选项$reset
    LS_VERBOSE=1 bash lotkit.sh
      输出详细日志，分享前请检查敏感信息
    NO_COLOR=1 bash lotkit.sh
      关闭颜色

  失败时可在交互终端查看日志，退出后清理。
HELP
}

start_log() {
    if [[ $1 == prepare && -t 0 && -t 1 && -t 2 ]]; then ask_log=1; fi
    logdir=$(mktemp -d /tmp/lotkit.XXXXXXXXXX) || die '无法创建临时目录，请检查 /tmp 权限和空间。'
    exec 8>&2
    run_log=$logdir/run.log
    exec >>"$run_log" 2>&1
    printf 'LotKit | %s | %s\n' "$1" "$(date '+%Y-%m-%d %H:%M:%S %z')" || log_error
}
log_error() {
    lotkit_error_line '无法写入临时日志，请检查 /tmp 空间和权限。' 2>&8
    exit 1
}
redact_log() {
    sed -E $'s/\\x1B\\[[0-9;]*m//g' | tr -d '\000-\010\013-\037\177' |
    sed -E 's#((proxy-)?authorization:|cookie:).*#\1 [hidden]#I
        s#(bearer[[:space:]]+)[^[:space:]]+#\1[hidden]#gI
        s#((password|passwd|token|api[_-]?key|secret)[[:space:]]*[:=][[:space:]]*).*#\1[hidden]#I
        s#([a-z][a-z0-9+.-]*://)[^/[:space:]]+@#\1***@#gI
        s#(https?://[^?[:space:]]*)\?[^[:space:]]+#\1?[hidden]#gI
        s#tcpx([.]sh)?#external#gI'
}
# 此函数也会在 if 中调用，不能依赖 errexit 捕获重定向失败。
logged() {
    local rc=0
    {
        printf '\n+' && printf ' %s' "$@" && printf '\n' || log_error
        "$@" </dev/null || rc=$?
        printf '\n[退出码 %s]\n' "$rc" || log_error
    } >"$logdir/tool.log" 2>&1 || log_error
    cat "$logdir/tool.log" >>"$run_log" || log_error
    if (( verbose )); then redact_log <"$logdir/tool.log" >&8 || log_error; fi
    return "$rc"
}
show_failure_log() {
    local choice
    (( verbose == 0 )) || return 0
    if (( !ask_log )); then
        printf '  详细日志可通过 LS_VERBOSE=1 启用。\n'
        return 0
    fi
    printf '\n  [1] 查看本次日志（默认）\n  [0] 退出并清理日志\n'
    while :; do
        printf '  请选择 [1] > '
        if ! IFS= read -r choice; then printf '\n'; return 0; fi
        case $choice in
            1|'') break ;;
            0) return 0 ;;
            *) printf '  %s[警告] 请输入 1 或 0。%s\n' "$amber" "$reset" ;;
        esac
    done
    heading '执行日志'
    redact_log <"$run_log" | sed 's/^/  /'
}
# 只接收本次 mktemp 返回的路径，或经入口比对确认的历史目录。
discard() {
    local dir=$1
    [[ -n $dir && $dir != / && ! -L $dir ]] || return 1
    if [[ $dir == "$BASE"/.* ]] &&
        ! awk -v d="$dir" '$5==d || index($5,d"/")==1 {found=1} END {exit found}' /proc/self/mountinfo; then
        lotkit_error_line '无法排除目录内有挂载点，已保留原目录。'
        return 1
    fi
    rm -rf --one-file-system -- "$dir" || {
        lotkit_error_line '目录清理失败，请检查磁盘和文件权限。'
        return 1
    }
}
cleanup() {
    local rc=$? dir
    trap - ERR EXIT
    trap '' INT TERM HUP
    set +e
    if [[ -n $run_log ]]; then exec 2>&8; fi
    for dir in "$pkgdir" "$work"; do
        if [[ -n $dir ]]; then discard "$dir" || rc=1; fi
    done
    # rename 完成与清空 stage 变量之间也可能收到信号。无法判定时保留新目录。
    if [[ -n $stage ]]; then
        if [[ ! -f $stage/GNUmakefile || -e $stage/new-entry || ! -f $ENTRY ]]; then
            discard "$stage" || rc=1
        elif ! cmp -s "$stage/GNUmakefile" "$ENTRY"; then
            printf '  %s[警告] 请核对未发布的目录 %s%s\n' "$amber" "$stage" "$reset" >&2
        fi
    fi
    if [[ -n $ip_stage && ! /usr/local/bin/iperf3 -ef $ip_stage/run ]]; then
        discard "$ip_stage" || rc=1
    fi
    exec 9<&-
    if (( rc != 0 && rc < 128 )) && [[ -s $run_log ]]; then
        trap 'discard "$logdir"; exit 130' INT
        trap 'discard "$logdir"; exit 143' TERM
        trap 'discard "$logdir"; exit 129' HUP
        show_failure_log >&2
    fi
    if [[ -n $logdir ]]; then discard "$logdir" || rc=1; fi
    if (( rc == 0 && prepared )); then
        printf '%s%s%s\n' "$green" 'LotSpeed 编译环境已就绪，试编译已通过。' "$reset" >&2 || rc=1
    fi
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
trap 'error "第 $LINENO 行执行失败（退出码 $?）。"' ERR

digest() { sha256sum -- "$1" | cut -d' ' -f1; }
matches() {
    local actual
    [[ -f $1 && -s $1 && ! -L $1 && $2 =~ ^[a-f0-9]{64}$ ]] &&
        actual=$(digest "$1") && [[ $actual == "$2" ]]
}
safe_path() {
    local f=$1 mode
    [[ $f == /* ]] || return 1
    while [[ -n $f ]]; do
        [[ ! -L $f && $(stat -c %u -- "$f") == 0 ]] || return 1
        mode=$(stat -c %a -- "$f") || return 1
        [[ $mode =~ ^[0-7]{1,4}$ ]] && (( (8#$mode & 0022) == 0 )) || return 1
        f=${f%/*}
    done
}
# 系统版本和内核构建版本分别检测。CentOS Stream 9 等也可能运行 el8 版内核。
os_value() {
    local file=/etc/os-release
    if [[ ! -r $file ]]; then file=/usr/lib/os-release; fi
    if [[ -r $file ]]; then
        awk -F= -v key="$1" '$1==key {gsub(/["\047]/,"",$2); print $2; exit}' "$file"
    fi
}
detect_os() {
    local release='' major
    os=$(os_value ID)
    osver=$(os_value VERSION_ID)
    suite=$(os_value VERSION_CODENAME)
    stream=0
    if [[ -r /etc/centos-release ]]; then
        release=$(cat /etc/centos-release)
        os=${os:-centos}
        if [[ -z $osver && $release =~ ([0-9]+) ]]; then osver=${BASH_REMATCH[1]}; fi
    elif [[ -z $os && -r /etc/lsb-release ]] && grep -qi '^DISTRIB_ID=Ubuntu' /etc/lsb-release; then
        os=ubuntu
        osver=$(awk -F= '$1=="DISTRIB_RELEASE"{print $2;exit}' /etc/lsb-release)
        suite=$(awk -F= '$1=="DISTRIB_CODENAME"{print $2;exit}' /etc/lsb-release)
    elif [[ -z $os && -r /etc/debian_version ]]; then
        os=debian
        osver=$(cat /etc/debian_version)
    fi
    suite=${suite//\"/}
    osver=${osver//\"/}
    major=${osver%%.*}
    case $os in
        debian) if [[ -z $suite ]]; then
            case $major in
                6) suite=squeeze ;; 7) suite=wheezy ;; 8) suite=jessie ;;
                9) suite=stretch ;; 10) suite=buster ;; 11) suite=bullseye ;;
                12) suite=bookworm ;; 13) suite=trixie ;; 14) suite=forky ;;
            esac
        fi ;;
        ubuntu)
            suite=${suite:-$(os_value UBUNTU_CODENAME)}
            if [[ -z $suite && -r /etc/lsb-release ]]; then
                suite=$(awk -F= '$1=="DISTRIB_CODENAME"{print $2;exit}' /etc/lsb-release)
            fi
            if [[ -z $suite ]]; then
                case "$osver" in
                    12.04) suite=precise ;; 14.04) suite=trusty ;; 16.04) suite=xenial ;;
                    18.04) suite=bionic ;; 20.04) suite=focal ;; 22.04) suite=jammy ;;
                    24.04) suite=noble ;; 26.04) suite=resolute ;;
                esac
            fi ;;
        centos)
            if [[ "$release $(os_value NAME)" == *Stream* || $(os_value VARIANT_ID) == stream ]]; then stream=1; fi ;;
        *) die "仅支持 Debian、Ubuntu 和 CentOS。检测结果为 ${os:-未知}。" ;;
    esac
}

# 每个版本独立锁定上游包、解包后的树、配置和符号表。
check_target() {
    local arch distro revision base
    arch=$(uname -m)
    [[ $arch == x86_64 ]] || die "当前架构为 $arch，仅支持 x86_64。"
    detect_os
    KREL=$(uname -r)
    MODDIR=/lib/modules/$KREL
    case $os in
        ubuntu) distro=Ubuntu ;;
        debian) distro=Debian ;;
        centos) distro=CentOS; if (( stream )); then distro='CentOS Stream'; fi ;;
    esac
    field '操作系统' "$distro${osver:+ $osver} ($arch)"
    field '运行内核' "$KREL"
    flavor=deb
    base=$KREL
    case $KREL in
        6.7.9-bbrplus.el[78].x86_64)
            base=6.7.9-bbrplus
            flavor=${KREL#6.7.9-bbrplus.}
            flavor=${flavor%%.*} ;;
    esac
    case $base in
        6.0.19-bbrplus)
            revision=6.0.19-bbrplus
            HEADSHA=f28c6c704afacdec04e00b8ab4751ccfb59502b40f958851bb8862509392d427
            TREESHA=3909f37ef8e292fac8f2cd1976fc4a0d0002930df40b840b134ece85611852a4
            CFGSHA=f8a810bf288b34a8fe866a5512259e8a37e9d4b80041bcaedb217ea180a5d43b
            AUTOSHA=e739cb4d61a9ff3f470a779029b603619934875319b3cd3a39748f59e163cb69
            CONFIGSHA=708f7a41fa5f204bc6928ab35f480df6a605da91d7b2dffeb46389ea1a042ed5
            SYMSHA=45f5beb1af581466e99298b34450e23cdb319af745108f2233e177af10a37218 ;;
        6.2.16-bbrplus)
            revision=6.2.16-bbrplus
            HEADSHA=95a9554866ba4ef89920d0e52c5c0073845011aa73253b9c4b87769d5e06ea16
            TREESHA=0d66b79ed2660c71ffd589d9951292e0d6827a6014e7321debd8763aa7253629
            CFGSHA=ee0d1ad534bd535a1f10b407777a32f0ca19c52f3bc03da20198f8d4e5cca3d9
            AUTOSHA=7a0dece15251d6270e7cf564983089d9ce5a069d77a387cc25d8ef4eeb0cc2cd
            CONFIGSHA=aea87fd14b8061810449b02cb1634e61573b76e10e7f09130160a415230a6ac3
            SYMSHA=eae74078ae6df82f4c85f880a03da14b083dd83d204733dfd57e0a7c4843ce88 ;;
        6.3.13-bbrplus)
            revision=6.3.13
            HEADSHA=342ed84301ad9c34dc1aac2c73745cc6713d50d2d8d4ba88bd77ea745766d416
            TREESHA=02db84a7630fa318f01024c7c94a915f644f95db9433d1f9355972171aab7744
            CFGSHA=4dfe8c16dd664db022fd095901628a1ba53e26d428974cf9d98e581bb7016234
            AUTOSHA=b7aa134671855488db2247e7d7427a1c3856235f1413a26149ae8763f1ffd8cf
            CONFIGSHA=ee9f382fe623fa4676026250105597c6ef5911c95393951351eeeb6ca1b6ea23
            SYMSHA=169b0bb064d76400a7a75581b1600032a8ef7c3b0ff1e2cb73ebfe4b5a548fab ;;
        6.4.16-bbrplus)
            revision=6.4.16
            HEADSHA=658e02c0f2f909521d681592595d7ef80e5f32067cbced0006492885d20ebf3e
            TREESHA=e15fbb28d0c31e0f1945daf399199b2883caa614e58ca2955ff56816b16ee25d
            CFGSHA=fe426ba94c957d1d9e3b0d57e097937a76f7428997e79ab8aef48eebff1924c2
            AUTOSHA=50b9272afd0ae787c94ed8206e4ea20692d99c1d53d0c259010a787028dbbc2e
            CONFIGSHA=c21e184aa8f6c7567310ad8620df75a498a2bbd3e56a4c999d4312e9479e90ff
            SYMSHA=d9199a8091203fda1301e216882a30f8191affc8ef48fa721fb89e1fc9e615bd ;;
        6.5.13-bbrplus)
            revision=6.5.13-bbrplus
            HEADSHA=cc8f9bda2ec3abe4532f31bda07a2201ec13e2467fb9ecaf5a01dad13ce3b957
            TREESHA=fa4b3d44df0991533eb65a4f5118f4abd517d1b3d30546fcea0a74f4b48c6f85
            CFGSHA=6748789a382d251c0bc4be77f317f02757b472797b68b00ea793875e0976ad59
            AUTOSHA=348164449934aa7feb30767db1eef0dfbbda7f87f0c4c2276af3054cf59c854f
            CONFIGSHA=8873111d91a6222e887f4670099b86f5dda1404e405202014b9182d1576e8709
            SYMSHA=df7b5385a48d7aaf6dad571003a39366cb551f364698413c7e235f42b513de6d ;;
        6.7.9-bbrplus)
            revision=6.7.9-bbrplus
            HEADSHA=38d951e0ecfc4aaaa977902cb90ab031f17482c5d30299ef0a4b64e3c78a0126
            TREESHA=5254e2fd970887bc104841aa0793533bd9048d46ba18e494838999eb305f2787
            CFGSHA=2cf07f54ce105a53128dbf763d76e4f287efc9894cfef41ae771917a5a15faf2
            AUTOSHA=b9cbf2ccc061c6851b23b59c21b01287c48ee6070013ed15728bfa9297dfb6ed
            CONFIGSHA=6b0798d39d9656606be05ebd863a4dfad0e8d3e51c507d2bb02781904bb00f0d
            SYMSHA=d14c41b4e30256834886b55aa50f6e1a615c68e90ebc3b5ede7f0d1fad3e182b ;;
        *) die '未收录当前内核的完整构建资料。' '请用 uname -r 核对版本，支持范围见 bash lotkit.sh --help。' ;;
    esac
    HEADURL="https://github.com/UJX6N/bbrplus-6.x_stable/releases/download/$base/Debian-Ubuntu_Optional_linux-headers-${base}_${revision}-1_amd64.deb"
    header_src=/usr/src/linux-headers-$base
    if [[ $flavor != deb ]]; then
        SYMSHA=78b9985a5db7dfecd9e5a98cc7b01b6777fd41ae20cd857c2d95b150aa65cf1f
        if [[ $flavor == el7 ]]; then
            AUTOSHA=944852638a6795d59285d8810cb9463f3cccb2ffbb4b457941a4e1e889fcbfed
            CONFIGSHA=ae37e3556aae1655f217a1b773eec18d6796c29a941c01ad6dbdb52b2f5ced11
            CFGSHA=70eedaca70f1c3d82eb2f13150603af23a80b03a86b6d1db7958e5f1d7c25f26
        else
            AUTOSHA=58cbc1fdcc6b9d04ff22ee4b4830d2f7ca279772324ed70858120904ee779542
            CONFIGSHA=640723359c7d6444486879254c50132380312b0c57c250b0a305d7d403a9c95c
            CFGSHA=b008e797e8d21812db28cdd726b1968b9ab19551db341decfee0057b31c1951c
        fi
    fi
}
check_load_policy() {
    local caps reason=''
    caps=$(awk '$1=="CapEff:"{print $2}' /proc/self/status 2>/dev/null || true)
    if [[ ! -r /proc/sys/kernel/modules_disabled || $(cat /proc/sys/kernel/modules_disabled) != 0 ]]; then
        reason='内核禁止加载模块或无法读取加载策略。'
    elif [[ ! $caps =~ ^[[:xdigit:]]+$ ]] || (( (16#$caps & 65536) == 0 )); then
        reason='当前进程缺少 CAP_SYS_MODULE 权限。'
    elif grep -qsE '\[(integrity|confidentiality)\]' /sys/kernel/security/lockdown ||
         grep -qsE '^(1|Y)$' /sys/module/module/parameters/sig_enforce; then
        reason='内核处于锁定状态或要求模块签名。'
    fi
    if [[ -n $reason ]]; then
        if [[ $1 == build ]]; then die "$reason" '请核对主机的模块加载策略。'; fi
        warn "${reason}本次仅验证编译能力。"
    fi
}
disk_space() {
    local avail
    avail=$(df -Pk "$1" | awk 'END{print $4}') || die "无法检查 $1 的可用空间。"
    if [[ ! $avail =~ ^[0-9]+$ ]] || (( avail < $2 * 1024 )); then
        die "$1 所在分区需要至少 $2 MiB 可用空间。"
    fi
}
space() {
    local mem
    disk_space "$BASE" "$1"
    mem=$(awk '/^MemAvailable:/{print $2}' /proc/meminfo)
    if [[ ! $mem =~ ^[0-9]+$ ]] || (( mem < 160 * 1024 )); then
        die '可用内存不足 160 MiB 或无法读取内存信息。请检查 /proc/meminfo。'
    fi
}

# 只在缺少依赖时尝试备用仓库，系统的 sources.list、.sources、.repo 均保持原样。
apt_sources() {
    local mode=$1 ring=$2 opts="arch=amd64 signed-by=$2" base security name
    local archive="$opts check-valid-until=no"
    [[ $suite =~ ^[a-z][a-z0-9-]*$ && -s $ring ]] || return 1
    if [[ $os == debian ]]; then
        base=https://deb.debian.org/debian
        security=https://deb.debian.org/debian-security
        name=$suite-security
        if [[ ${osver%%.*} =~ ^([0-9]|10)$ ]]; then name=$suite/updates; fi
        if [[ $mode == archive || $mode == archive-base ]]; then base=https://archive.debian.org/debian; opts=$archive; fi
        printf 'deb [%s] %s %s main\n' "$opts" "$base" "$suite"
        if [[ $mode == *-base ]]; then return 0; fi
        if [[ $mode != live ]]; then security=https://archive.debian.org/debian-security; opts=$archive; fi
        printf 'deb [%s] %s %s main\n' "$opts" "$security" "$name"
    else
        base=https://archive.ubuntu.com/ubuntu
        security=https://security.ubuntu.com/ubuntu
        if [[ $mode == archive* ]]; then
            base=https://old-releases.ubuntu.com/ubuntu
            security=$base
            opts=$archive
        fi
        printf 'deb [%s] %s %s main universe\n' "$opts" "$base" "$suite"
        if [[ $mode == *-base ]]; then return 0; fi
        printf 'deb [%s] %s %s-updates main universe\n' "$opts" "$base" "$suite"
        printf 'deb [%s] %s %s-security main universe\n' "$opts" "$security" "$suite"
    fi
}
# 软件源问题可以换源，本机事务、锁和冲突必须留给管理员处理。
pkg_failure() {
    local log=$logdir/tool.log
    if grep -Eqi 'could not get lock|unable to acquire|unable to lock|held by process|another app is currently holding|existing lock|waiting for process|lock.*(busy|held)' "$log"; then
        die '包管理器正忙，请等待其他安装任务结束后重试。'
    elif grep -Eqi 'dpkg was interrupted|dpkg: error|rpmdb:|transaction (test )?error|scriptlet failed|no space left|read-only file system|unmet dependencies|held broken packages|conflicting requests|would be removed|^Error: Package:' "$log"; then
        die '软件包事务异常或依赖冲突。' '请核对磁盘空间、包管理器状态和已锁定的版本。'
    fi
}
# apt-get install 仅在预检和下载都成功后执行一次。禁止自动删除软件包。
apt_attempt() {
    local -a flags=("$@")
    if ! logged apt-get "${flags[@]}" -s "${install_args[@]}"; then pkg_failure; return 1; fi
    if grep -Eq '^Remv |^Inst (libc6|systemd|systemd-sysv|base-files|dpkg|apt|bash|linux-image[^ :]*)(:[^ ]+)? \[' "$logdir/tool.log"; then
        die '依赖解析要求移除软件包或升级系统核心组件，已停止。' '请先检查本机软件源和依赖版本。'
    fi
    if ! logged apt-get "${flags[@]}" --download-only "${install_args[@]}"; then pkg_failure; return 1; fi
    logged apt-get "${flags[@]}" --no-download "${install_args[@]}" || {
        pkg_failure
        die 'dpkg 安装失败，请检查软件包状态和详细日志。'
    }
}
apt_deps() {
    local ring=/usr/share/keyrings/$os-archive-keyring.gpg mode dir label
    local -a modes=(live archive live-base archive-base) opts
    local -a common=(-o Acquire::Retries=2 -o Acquire::Languages=none -o Acquire::https::Timeout=20
        -o Acquire::http::Timeout=20 -o DPkg::Lock::Timeout=20 -o Acquire::AllowInsecureRepositories=false
        -o Acquire::AllowWeakRepositories=false -o APT::Get::AllowUnauthenticated=false
        -o Acquire::https::Verify-Peer=true -o Acquire::https::Verify-Host=true)
    local -a install_args=(-y --no-remove --no-install-recommends install "$@")
    local -x DEBIAN_FRONTEND=noninteractive
    if [[ $1 == iperf3 ]]; then
        printf 'Name: iperf3/start_daemon\nTemplate: iperf3/start_daemon\nValue: false\nOwners: iperf3\n\n' \
            >"$logdir/debconf" || log_error
        local -x DEBCONF_DB_OVERRIDE="File{$logdir/debconf accept_name:^iperf3/start_daemon$}"
    fi
    if apt_attempt "${common[@]}"; then return 0; fi
    [[ -s $ring ]] || ring=${ring%.gpg}.pgp
    if [[ $os == debian ]]; then modes=(live archived-security archive live-base archive-base); fi
    pkgdir=$(mktemp -d /var/tmp/lotkit-apt.XXXXXXXX) || die '无法创建 APT 临时目录。'
    chmod 711 "$pkgdir" || die '无法设置 APT 临时目录权限。'
    for mode in current "${modes[@]}"; do
        dir=$pkgdir/$mode
        if ! mkdir -p "$dir"/{lists,archives}/partial || ! chmod 755 "$dir" "$dir/lists" "$dir/archives"; then
            die '无法创建 APT 临时缓存。'
        fi
        opts=("${common[@]}" -o "Dir::State::lists=$dir/lists" -o "Dir::Cache::archives=$dir/archives"
            -o Dir::Cache::pkgcache= -o Dir::Cache::srcpkgcache= -o APT::Update::Error-Mode=any)
        if [[ $mode != current ]]; then
            [[ -s $ring && $suite =~ ^[a-z][a-z0-9-]*$ ]] || break
            if ! apt_sources "$mode" "$ring" > "$dir/sources.list" || ! chmod 644 "$dir/sources.list"; then
                die '无法生成临时软件源。'
            fi
            opts+=(-o "Dir::Etc::sourcelist=$dir/sources.list" -o Dir::Etc::sourceparts=-)
        fi
        case $mode in
            current) label='当前软件源' ;;
            live) label='官方主源及安全源' ;;
            archived-security) label='官方主源及归档安全源' ;;
            archive) label='官方归档源' ;;
            live-base) label='官方主源' ;;
            archive-base) label='归档主源' ;;
        esac
        progress "正在检查$label（${suite:-$os}）。"
        if logged apt-get "${opts[@]}" update; then
            if apt_attempt "${opts[@]}"; then
                discard "$pkgdir" || die '清理 APT 缓存失败。'
                pkgdir=''
                return 0
            fi
        else
            pkg_failure
        fi
        discard "$dir" || die '清理 APT 缓存失败。'
    done
    discard "$pkgdir" || die '清理 APT 缓存失败。'
    pkgdir=''
    return 1
}
rpm_sources() {
    local major=${osver%%.*} url path key=$1
    local -a paths=(BaseOS/x86_64/os AppStream/x86_64/os)
    case "$major:$stream" in
        6:0) url=https://vault.centos.org/6.10; paths=(os/x86_64 updates/x86_64 extras/x86_64) ;;
        7:0) url=https://vault.centos.org/7.9.2009; paths=(os/x86_64 updates/x86_64 extras/x86_64) ;;
        8:0) url=https://vault.centos.org/8.5.2111 ;;
        8:1) url=https://vault.centos.org/8-stream ;;
        *:1) [[ $major =~ ^[0-9]+$ ]] || return 1
             url=https://mirror.stream.centos.org/$major-stream ;;
        *) return 1 ;;
    esac
    for path in "${paths[@]}"; do
        cat <<REPO
[ls-${path%%/*}]
name=LotSpeed temporary ${path%%/*}
baseurl=$url/$path/
enabled=1
sslverify=1
gpgcheck=1
gpgkey=file://$key
skip_if_unavailable=0
REPO
    done
}
rpm_deps() {
    local manager=yum key='' f major=${osver%%.*}
    local -a opts=(--setopt=retries=2 --setopt=timeout=20 --setopt=gpgcheck=1 --setopt=sslverify=1
        --setopt=exit_on_lock=True --setopt=obsoletes=0 '--setopt=*.gpgcheck=1' '--setopt=*.sslverify=1')
    if type -P dnf >/dev/null; then manager=dnf; fi
    type -P "$manager" >/dev/null || return 1
    if logged "$manager" "${opts[@]}" -y install "$@"; then
        # 有些 YUM 版本在没有候选包时仍以成功状态结束。
        if ! grep -Eqi '^No package .+ available|^No match for argument:' "$logdir/tool.log"; then return 0; fi
    fi
    pkg_failure
    if ! grep -Eqi 'no match|no package|unable to find a match|cannot find a valid baseurl|could not resolve|failed to download|cannot download|cannot retrieve|repomd.xml|mirrorlist|failure: repodata|no enabled repos|all mirrors were tried|no more mirrors|failed to synchronize cache' "$logdir/tool.log"; then
        die 'RPM 安装失败，无法确认事务状态。请先检查包管理器日志。'
    fi
    for f in /etc/pki/rpm-gpg/RPM-GPG-KEY-"CentOS-$major" /etc/pki/rpm-gpg/RPM-GPG-KEY-{centosofficial,CentOS-Official,CentOS-SIG-Core}; do
        [[ -s $f ]] || continue
        if [[ $major == 6 || $major == 7 ]]; then [[ $f == *-"$major" ]] || continue; fi
        key=$f; break
    done
    [[ -s $key ]] || return 1
    pkgdir=$(mktemp -d /var/tmp/lotkit-rpm.XXXXXXXX) || die '无法创建 RPM 临时目录。'
    if ! rpm_sources "$key" > "$pkgdir/lotspeed.repo"; then
        discard "$pkgdir" || die '清理 RPM 缓存失败。'
        pkgdir=''
        return 1
    fi
    progress "正在检查 CentOS $osver 官方备用源。"
    if ! logged "$manager" "${opts[@]}" --setopt="reposdir=$pkgdir" --setopt="cachedir=$pkgdir/cache" \
        --disablerepo='*' --enablerepo='ls-*' -y install "$@" ||
        grep -Eqi '^No package .+ available|^No match for argument:' "$logdir/tool.log"; then
        pkg_failure
        grep -Eqi 'no match|no package|unable to find a match|cannot find a valid baseurl|could not resolve|failed to download|cannot download|repomd.xml|mirrorlist|no more mirrors' "$logdir/tool.log" ||
            die 'RPM 备用源安装失败，请检查详细日志。'
        discard "$pkgdir" || die '清理 RPM 缓存失败。'
        pkgdir=''
        return 1
    fi
    discard "$pkgdir" || die '清理 RPM 缓存失败。'
    pkgdir=''
}
install_packages() {
    disk_space /var 96
    disk_space /usr 64
    if [[ $os == centos ]]; then rpm_deps "$@"; else apt_deps "$@"; fi
}
ensure_tools() {
    local tool pkg seen=' ' ca=/etc/ssl/certs/ca-certificates.crt
    local -a missing=() need=(make curl wget modinfo modprobe depmod insmod lsmod rmmod
        readelf objcopy objdump nm as ld ar flock sysctl bc tar gzip xz base64 cmp find xargs)
    if [[ $os == centos ]]; then ca=/etc/pki/tls/certs/ca-bundle.crt; fi
    if [[ ! -s $ca ]]; then missing+=(ca-certificates); fi
    for tool in "${need[@]}"; do
        type -P "$tool" >/dev/null && continue
        case $tool in
            modinfo|modprobe|depmod|insmod|lsmod|rmmod) pkg=kmod ;;
            readelf|objcopy|objdump|nm|as|ld|ar) pkg=binutils ;;
            cmp) pkg=diffutils ;;
            find|xargs) pkg=findutils ;;
            flock) pkg=util-linux ;;
            sysctl) pkg=procps; if [[ $os == centos ]]; then pkg=procps-ng; fi
                    if [[ $os == centos && ${osver%%.*} == 6 ]]; then pkg=procps; fi ;;
            base64) pkg=coreutils ;;
            xz) pkg=xz; if [[ $os != centos ]]; then pkg=xz-utils; fi ;;
            *) pkg=$tool ;;
        esac
        if [[ $seen != *" $pkg "* ]]; then missing+=("$pkg"); seen+="$pkg "; fi
    done
    if (( ${#missing[@]} )); then
        progress "正在安装依赖  ${missing[*]}"
        install_packages "${missing[@]}" || die '无法获取所需软件包。' '请检查网络、系统时间、HTTPS 支持、发行版密钥及软件源。'
        hash -r
    fi
    for tool in "${need[@]}"; do type -P "$tool" >/dev/null || die "仍然缺少 $tool，请核对软件源。"; done
    [[ -s $ca ]] || die '缺少 CA 证书，请检查 ca-certificates。'
    make --version | grep 'GNU Make' >/dev/null || die '需要 GNU make，请检查 make 软件包。'
}

# 全部下载都限定 HTTPS。旧 curl 也用文件大小限制约束无 Content-Length 的响应。
fetch() {
    local file=$1 sha=$2 url limit=32768 bad=0
    shift 2
    case $file in
        */install.sh|*/Makefile|*/lotspeed.c) limit=1024 ;;
    esac
    for url in "$@"; do
        if logged download_https "$file.part" "$url" "$limit"; then
            if matches "$file.part" "$sha"; then
                mv -fT -- "$file.part" "$file"
                return 0
            fi
            bad=1
            detail "摘要不符  ${url##*/}"
        fi
        rm -f -- "$file.part"
    done
    if (( bad )); then die "${file##*/} 的 SHA-256 不匹配。" '请核对上游版本或文件完整性。'; fi
    die "下载 ${file##*/} 失败。" '请检查 DNS、网络、系统时间、CA 证书和磁盘空间。'
}
download_https() (
    ulimit -f "$3" || exit 1
    exec curl -q -fsSL --proto '=https' --proto-redir '=https' --connect-timeout 12 \
        --max-time 150 --retry 2 --retry-delay 2 --max-redirs 6 -o "$1" "$2"
)
extract_deb() {
    # 仅处理已比对整包 SHA-256 的 xz 制品，不调用软件包安装脚本。
    mkdir -p -- "$2"
    if type -P dpkg-deb >/dev/null && dpkg-deb --version | grep -E 'version (1\.(1[7-9]|[2-9][0-9])|[2-9])\.' >/dev/null; then
        logged dpkg-deb -x "$1" "$2" || die '解包失败，请检查 dpkg-deb 和目标分区空间。'
    else
        ar p "$1" data.tar.xz | xz -dc | tar -xf - -C "$2" --no-same-owner ||
            die '解包失败，请检查 ar、tar、xz 和目标分区空间。'
    fi
}
unpack_packages() {
    local dest=$1 list=$2 sha id path count=0 total
    total=$(wc -l < "$list")
    while read -r sha id path; do
        count=$((count+1))
        detail "[$count/$total] 校验并解包 ${path##*/}"
        fetch "$work/tool.deb" "$sha" "https://deb.debian.org/debian/pool/main/$path" \
            "https://snapshot.debian.org/file/$id"
        extract_deb "$work/tool.deb" "$dest"
    done < "$list"
    (( count == total && count > 0 )) || die '组件清单不完整。'
    rm -f -- "$work/tool.deb"
}

# Debian 13 签名索引。仅用于原生仓库没有可用包的 x86_64 主机。
iperf_packages() {
    cat <<'IPERF'
0e7a5240d63aa18c2eaea35b86be2d1e81b5c4a63d778cd009c0773ad2719c4f 9ccb4c53fc121e941d858a44739c2f6c2225f908 i/iperf3/iperf3_3.18-2+deb13u2_amd64.deb
b59b0625cd1a791375d40dab23a4d5d3d0641e3d0a773501becdc3725b7f99cf 2814165ecd61dee3d64ca4dedfbe47fc9da5e3d1 g/glibc/libc6_2.41-12+deb13u5_amd64.deb
0c0e857844e346508bde0c6c28d0bb90c4aabca6ba4b37b7aec897957cdb2aad 821bea895ca4a250ec85495211eaa72d8f5ea1a0 i/iperf3/libiperf0_3.18-2+deb13u2_amd64.deb
0a21ab1b6bcb8277ae62b20f41dc29bbbf87e8cd5899c93d29ebfa1f17a0e811 85ac5895dc9f611e6c410c0659e04d134b3705f9 l/lksctp-tools/libsctp1_1.0.21+dfsg-1_amd64.deb
ffefb9af363e0e4592251b2533eb06453c8e470f7772e40263c4b2129251a6d5 774ae73b31deffbc5c60605819dd72fff63499a3 o/openssl/libssl3t64_3.5.9-1~deb13u1_amd64.deb
2f6a2aeacfc925eba8b00ac9139bc4bfccf8cacb09eb93de067074b26948eef9 96dbb7ea8dced3367f661f31964693f4919c0f9a libz/libzstd/libzstd1_1.5.7+dfsg-1_amd64.deb
8c27c342230503b73dfde629642c3b352e87b554e06d60cf58772f236a305ceb d2eca18b98f94b9179c90e09da4760a27ad1e107 z/zlib/zlib1g_1.3.dfsg+really1.3.1-1+deb13u1_amd64.deb
IPERF
}
iperf_version() {
    local output real
    real=$(readlink -e -- "$1") || return 1
    if [[ ! -f $real || ! -x $real ]] || ! safe_path "$real"; then return 1; fi
    output=$("$real" --version 2>&1) || return 1
    [[ $output =~ ^iperf3?[[:space:]]+3[.][0-9]+([.][0-9]+)*([[:space:]]|$) ]] || return 1
    printf '%s\n' "${BASH_REMATCH[0]%[[:space:]]}"
}
private_iperf3() {
    local root=$work/iperf lib bin=/usr/local/bin/iperf3 f
    [[ ! -e $bin && ! -L $bin ]] || die "已存在 $bin，拒绝覆盖。"
    if [[ ! -d /usr/local/bin ]]; then
        safe_path /usr/local || die '无法安全创建 /usr/local/bin。'
        install -d -m755 /usr/local/bin
    fi
    safe_path /usr/local/bin || die '请核对 /usr/local/bin 的所有者和写权限。'
    disk_space /opt 48
    warn '原生仓库未提供可用包，正在准备独立版 iperf3。'
    iperf_packages > "$work/iperf.list"
    unpack_packages "$root" "$work/iperf.list"
    ip_stage=$(mktemp -d /opt/lotkit-iperf3.XXXXXXXXXX)
    lib=$root/usr/lib/x86_64-linux-gnu
    for f in libiperf.so.0 libc.so.6 libm.so.6 libcrypto.so.3 libsctp.so.1 libz.so.1 libzstd.so.1; do
        install -m644 "$lib/$f" "$ip_stage/$f"
    done
    install -m755 "$root/usr/bin/iperf3" "$lib/ld-linux-x86-64.so.2" "$ip_stage/"
    printf '#!/bin/sh\nexec "%s/ld-linux-x86-64.so.2" --inhibit-cache --library-path "%s" "%s/iperf3" "$@"\n' \
        "$ip_stage" "$ip_stage" "$ip_stage" > "$ip_stage/run"
    chmod 755 "$ip_stage/run" "$ip_stage"
    iperf_version "$ip_stage/run" >/dev/null || die '独立版 iperf3 运行失败，请检查 /opt 的执行权限。'
    ln -sT -- "$ip_stage/run" "$bin" || die "无法创建 $bin，请检查目录权限。"
    ip_stage=''
}
ensure_iperf3() {
    local bin version
    if ! bin=$(type -P iperf3); then
        progress '正在安装 iperf3。'
        if ! install_packages iperf3; then
            private_iperf3
        fi
        hash -r
        bin=$(type -P iperf3) || die '未找到 iperf3，请检查软件包安装状态。'
    fi
    safe_path "${bin%/*}" || die 'iperf3 所在目录可被其他用户写入，请检查权限。'
    version=$(iperf_version "$bin") || die 'iperf3 版本检查失败。' '请检查 iperf3 --version 的输出和共享库依赖。'
    success "iperf3  ${version##* }"
}
# GNU make 优先读取 GNUmakefile。原安装器只下载 Makefile 和 lotspeed.c。
# clean 无需删除旧 .ko，每次构建都在独立的空目录完成。
entry_text() {
    local tag=lotkit-v1 file=lotkit.sh
    # 兼容已安装的旧入口，核对完整内容后才允许替换或移除。
    if [[ ${1##*/} == .tcpx-ls.* ]]; then tag=lotspeed-patch-v1; file=patch.sh; fi
    cat <<EOF
# $tag $1
.PHONY: all clean
all:
	@/bin/bash $1/$file --build
clean:
	@:
EOF
}
get_active() {
    local line file=lotkit.sh
    active=''
    if [[ ! -e $ENTRY && ! -L $ENTRY ]]; then return; fi
    if [[ ! -f $ENTRY ]] || ! safe_path "$ENTRY"; then die "$ENTRY 不可信。"; fi
    IFS= read -r line < "$ENTRY" || die "无法识别 $ENTRY。"
    if [[ $line =~ ^'# lotspeed-patch-v1 '(/opt/lotspeed/\.tcpx-ls\.[a-zA-Z0-9]{10})$ ]]; then
        file=patch.sh
    elif [[ ! $line =~ ^'# lotkit-v1 '(/opt/lotspeed/\.lotkit\.[a-zA-Z0-9]{10})$ ]]; then
        die "发现其他程序的 $ENTRY，已保留原文件。"
    fi
    active=${BASH_REMATCH[1]}
    if ! entry_text "$active" | cmp -s "$ENTRY" - || [[ ! -f $active/$file ]] || ! safe_path "$active/$file"; then
        die '编译入口或私有目录已被改动，拒绝覆盖或删除。'
    fi
}
# 仅清理带有编译环境特征的私有目录，保留目录中的未知用户文件。
check_removal() {
    local path
    [[ -d $active/headers && ! -L $active/headers && -f $active/compiler && ! -L $active/compiler ]] ||
        die '旧编译目录不完整，请先检查原文件。'
    for path in "$active"/* "$active"/.[!.]* "$active"/..?*; do
        [[ -e $path || -L $path ]] || continue
        case ${path##*/} in
            headers|bin|runtime|compiler|lotkit.sh|patch.sh|GNUmakefile|build.sha256|preflight.ko|preflight.sha256|boot_id|sha256|record) ;;
            tmp.????????) [[ -d $path && ! -L $path ]] || die '旧编译目录中存在异常临时文件。' ;;
            *) die '旧编译目录中有未识别的文件，已保留原目录。' ;;
        esac
    done
}
lock_base() {
    if [[ ! -d $BASE ]] || ! safe_path "$BASE"; then
        die "$BASE 必须为 root 所有且组和其他用户不可写的真实目录。"
    fi
    exec 9<"$BASE"
    flock -n 9 || die '已有安装或编译任务，或文件系统不支持 flock。'
    get_active
}
check_inputs() {
    local file resolved mode
    for file in "$BASE"/{Makefile,lotspeed.c,lotspeed.ko} "$MODDIR/kernel/net/ipv4/lotspeed.ko" /usr/local/bin/lotspeed; do
        [[ ! -L $file ]] || die "拒绝跟随符号链接 $file。"
        if [[ -e $file ]]; then
            resolved=$(readlink -e -- "$file") || die "无法解析 $file。"
            mode=$(stat -c %a -- "$file") || die "无法检查 $file 的权限。"
            if [[ ! -f $file || $(stat -c '%u:%h' "$file") != 0:1 || ! $mode =~ ^[0-7]{1,4}$ ]] ||
               (( (8#$mode & 0022) != 0 )); then
                die "$file 必须是 root 独占且其他用户不可写的普通文件。"
            fi
            if [[ $file != /usr/local/bin/lotspeed ]]; then
                safe_path "$resolved" || die "请核对 $file 的父目录权限。"
            fi
        fi
    done
}
check_config() {
    local f actual found=0
    for f in "/boot/config-$KREL" "$MODDIR/config"; do
        [[ -e $f ]] || continue
        if ! actual=$(readlink -e -- "$f") || ! matches "$actual" "$CFGSHA"; then
            die "$f 与目标内核配置不一致。" '请确认正在运行的内核及其发布来源。'
        fi
        found=1
    done
    if (( found )); then return 0; fi
    if [[ $flavor != deb ]]; then die "未找到 $KREL 对应的内核配置。"; fi
    warn '未找到本机内核配置，将依据发布包核验构建树。'
}
# CentOS 没有对应 kernel-devel。下面的数据仅包含 Linux 6.7.9 + UJX6N 补丁、
# 两份原始 RPM 配置经 modules_prepare 生成的头和 kernel.release，不含二进制模块。
# 公共源码由同一版本的 Headers 归档提供。决不复用其中的 Debian 符号表和配置。
rpm_generated() {
    base64 -d <<'GENERATED'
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
UksttdRSy48k/wXLTiP/AFAAAA==
GENERATED
}
read_symvers() {
    local target=$1 f path
    for f in "/boot/symvers-$KREL.gz" "$MODDIR/symvers.gz" "$MODDIR/build/Module.symvers"; do
        [[ -f $f ]] || continue
        path=$(readlink -e -- "$f") || continue
        safe_path "$path" || continue
        if [[ $f == *.gz ]]; then
            (ulimit -f 16384 && gzip -dc -- "$path") >"$target" || continue
        else
            matches "$path" "$SYMSHA" || continue
            cp -- "$path" "$target" || die '无法复制内核符号表。'
        fi
        if matches "$target" "$SYMSHA"; then return 0; fi
    done
    die "未找到与 $KREL 匹配的符号表。" '请检查 /boot 和运行内核的模块目录。'
}
rpm_headers() {
    local k=$state/headers f
    for f in "/boot/config-$KREL" "$MODDIR/config"; do
        if [[ -f $f ]] && matches "$(readlink -e "$f")" "$CFGSHA"; then
            cp -L -- "$f" "$k/.config"
            break
        fi
    done
    matches "$k/.config" "$CFGSHA" || die '无法核实 RPM 内核配置。'
    read_symvers "$k/Module.symvers"
    rpm_generated > "$work/rpm.tar.gz"
    matches "$work/rpm.tar.gz" c9c1ec401941e034d803346ddf3bace42cc19fb22933bc184fd71546203409a8 || die '内嵌的构建文件校验失败。'
    tar -xmzf "$work/rpm.tar.gz" -C "$work" --no-same-owner
    cp "$work"/rpm-common/*.h "$work/$flavor/utsrelease.h" "$k/include/generated/"
    cp "$work/$flavor/kernel.release" "$k/include/config/"
    # 仅处理上述两份固定摘要的配置，生成结果再次与预期摘要比对。
    awk -v conf="$k/include/config/auto.conf" -v autoh="$k/include/generated/autoconf.h" '
/^CONFIG_[[:alnum:]_]+=/ {
    i=index($0,"="); key=substr($0,1,i-1); val=substr($0,i+1)
    makeval=val
    if (val=="m") {key2=key "_MODULE"; v=1}
    else {key2=key; v=(val=="y"?1:val)}
    if (val ~ /^".*"$/) makeval=substr(val,2,length(val)-2)
    print key "=" makeval >conf
    print "#define " key2 " " v >autoh
}
    ' "$k/.config"
    success "已匹配 $flavor 的内核配置和符号表。"
}
# 用有序文件摘要和链接目标核验整棵树。保留发行包中指向未附带 DTS 目录的相对链接。
tree_hash() (
    cd -- "$1" || exit 1
    { find . -type f -print0 | sort -z | xargs -0 -r sha256sum &&
      find . -type l -printf '%p -> %l\0' | sort -z
    } | sha256sum | cut -d' ' -f1
)
clean_tree() {
    local bad
    safe_path "$1" || return 1
    bad=$(find "$1" \( ! -uid 0 -o \( ! -type l -perm /022 \) -o \( -type f -links +1 \) \
        -o \( ! -type f ! -type d ! -type l \) \) -print -quit) || return 1
    [[ -z $bad ]]
}
valid_tree() {
    local k=$1 f
    for f in Makefile include/config/{kernel.release,auto.conf} include/generated/{utsrelease.h,autoconf.h} \
        scripts/{Makefile.build,module.lds} Module.symvers; do
        [[ -f $k/$f && -s $k/$f && ! -L $k/$f ]] || { detail "文件异常  $k/$f"; return 1; }
    done
    for f in scripts/{mod/modpost,basic/fixdep,genksyms/genksyms} tools/objtool/objtool; do
        [[ -f $k/$f && -x $k/$f && ! -L $k/$f ]] || { detail "工具不可执行  $k/$f"; return 1; }
    done
    if [[ $flavor != deb ]]; then
        matches "$k/include/generated/asm-offsets.h" f213aea05eb6f9b8ed68bac313a2b77de2b87db30f35071199b0b87fc8b8c8a3 &&
            matches "$k/include/generated/bounds.h" e36c4cb9477313b56df48d19d9bc3b739a76d0846b772c51b71a914dcb14a8f6 &&
            matches "$k/include/generated/timeconst.h" da0ba6765f2969482bf8eaf21249552557fe4d6831749d9cfe4c25f4661f8726 || return 1
    fi
    if [[ $KREL == 6.7.9-bbrplus* ]]; then
        matches "$k/include/net/tcp.h" b030ae218f4d37d856e0d53f2b44a668aa9af19f6c6d36a2ae50b5d1da2e45e7 &&
            matches "$k/include/net/inet_connection_sock.h" bdb2e3c7dc9a5c969f8c94a0ef8dcba519f7d0938f6c68ff48e43742fb09e8c6 || return 1
    fi
    grep -Fxq "#define UTS_RELEASE \"$KREL\"" "$k/include/generated/utsrelease.h" &&
        [[ $(cat "$k/include/config/kernel.release") == "$KREL" ]] &&
        matches "$k/.config" "$CFGSHA" && matches "$k/include/generated/autoconf.h" "$AUTOSHA" &&
        matches "$k/include/config/auto.conf" "$CONFIGSHA" && matches "$k/Module.symvers" "$SYMSHA"
}
prepare_headers() {
    local k=$state/headers sum
    if [[ $flavor == deb && -d $header_src ]] && clean_tree "$header_src"; then
        progress '正在核对本机内核头文件。'
        if cp -a -- "$header_src" "$k" && clean_tree "$k" && sum=$(tree_hash "$k") &&
           [[ $sum == "$TREESHA" ]] && valid_tree "$k"; then return 0; fi
        discard "$k"
        warn '本机头文件不完整或与发布包不同，改用独立副本。'
    fi
    progress '正在下载并校验配套的内核头文件。'
    fetch "$work/headers.deb" "$HEADSHA" "$HEADURL"
    extract_deb "$work/headers.deb" "$work/header-root"
    mv -T -- "$work/header-root$header_src" "$k"
    if ! clean_tree "$k" || ! sum=$(tree_hash "$k") || [[ $sum != "$TREESHA" ]]; then
        die '解包后的构建树与发布包不一致。'
    fi
    if [[ $flavor != deb ]]; then rpm_headers; fi
    valid_tree "$k" || die '构建树版本、配置、工具或符号表不匹配。'
}

# Debian 12.15 签名软件包索引中的 SHA256。第二列仅用于定位镜像归档。
# 只解包至私有目录，不执行软件包脚本，不改宿主 APT、ld.so 或 gcc。
packages() {
    cat <<'PACKAGES'
b46f33cc2ec245e435e043807038cecf4b201ef004800e9dfc1455240360e49d 3a24f2d115debff16d52d24b4d7b4acf0df048a5 g/gcc-12/gcc-12_12.2.0-14+deb12u1_amd64.deb
fedbb98e877adde83c983c6071537ea25ac52b277ac6e4637d85025949ca1454 8d8e80a71baacb020b1764a5f3fda1310ee31448 g/gcc-12/cpp-12_12.2.0-14+deb12u1_amd64.deb
ba4f88f73dbc3ae9055f3c20f4523bfdbaf1ad13ff95e258924f77d20b4fbedf c534c6c7f912b61ca26b7cf4082235a0343b8751 g/glibc/libc6_2.36-9+deb12u14_amd64.deb
187aedef2ed763f425c1e523753b9719677633c7eede660401739e9c893482bd 58624c62e76d2df27df02a8d2e52b6dec463ae53 g/gmp/libgmp10_6.2.1+dfsg1-1.1_amd64.deb
ebff0b2f8b220c74224197523019366e97ee4770d464bebc48e4865114e4da0e ee2aa213a5294f5a93a41022c481678e3a5665fc i/isl/libisl23_0.25-1.1_amd64.deb
d7f79544790e44f9b0c8cb9034a18c58d37f8702a15f32539050718679e52f80 8c40f6c05c73cf2b775fad06e0275117b83aad9d m/mpclib3/libmpc3_1.3.1-1_amd64.deb
37b7a2b4e78890b6a074777f27b96c84f58e81558ba08410c2b6c0ca4a4ad77b 819830456635f4c4eca4c484cce9901287203cdd m/mpfr4/libmpfr6_4.2.0-1_amd64.deb
6315b5ac38b724a710fb96bf1042019398cb656718b1522279a5185ed39318fa cc10116127c30c15520a048f9e49d62a5c32e7e9 libz/libzstd/libzstd1_1.5.4+dfsg2-5_amd64.deb
d7dd1d1411fedf27f5e27650a6eff20ef294077b568f4c8c5e51466dc7c08ce4 ddbc4d809f9dd8332328b4200f2f40aaf36412cb z/zlib/zlib1g_1.2.13.dfsg-1_amd64.deb
619add379c606b3ac6c1a175853b918e6939598a83d8ebadf3bdfd50d10b3c8c 2b472dcc19523688c765d771b40d24c67586e362 e/elfutils/libelf1_0.188-2.1_amd64.deb
2d7ea8a570d768224d7f2424abbe6f373d2154865a1fa7f56c80d43ecf492521 81ffeb0ac431b936e0f5f9b3c65bbd99c389a98f b/binutils/binutils-x86-64-linux-gnu_2.40-2_amd64.deb
fcf55b99e5f8a78f3c8ce9b6957f1024f394cf20c196b100d308a57e43547710 4cae3b261e810e3d633a8742e2ae5e5673b6e5d6 b/binutils/libbinutils_2.40-2_amd64.deb
ef1dfcf22de41ea90ebd3d505447ccccd999e96b85aa777a1d7d981dc3b347aa c3edf0759d479e1007a684b826a23df1b68bff6d b/binutils/libctf-nobfd0_2.40-2_amd64.deb
3fb7b6f326be3fae4a87a3d33b9269bd06c1e4346a24bd737f265067e3b7427f bfb59ef28486054865b6aef8255b432c5431f3b9 b/binutils/libctf0_2.40-2_amd64.deb
3fc9742f9f1a37bcb9931df6074b4d1483419ef832ad5349f47323e75fc27864 732253912bf8e689e129c339a1d96d0e891b11cf j/jansson/libjansson4_2.14-2_amd64.deb
a1a83af8cbd854af887b72ad196b1f4af58387815e21ced1000253a116a46e2a 3178850c82672525244b750776815e2ff4551fc2 m/make-dfsg/make_4.3-4.1_amd64.deb
PACKAGES
}
wrap_tool() {
    local lib=$state/runtime/lib/x86_64-linux-gnu
    printf '#!/bin/sh\nexec "%s/ld-linux-x86-64.so.2" --library-path "%s:%s/runtime/usr/lib/x86_64-linux-gnu" "%s" %s "$@"\n' \
        "$lib" "$lib" "$state" "$2" "${3:-}" > "$1"
    chmod 700 "$1"
}
private_gcc() {
    local tool
    progress '正在准备私有 GCC 12、GNU make 和运行库。'
    space 190
    mkdir -p "$state/bin/include" "$state/runtime"
    packages > "$work/packages"
    unpack_packages "$state/runtime" "$work/packages"
    if [[ -x $state/runtime/usr/bin/make ]]; then
        for tool in as ld nm objcopy objdump readelf; do
            wrap_tool "$state/bin/$tool" "$state/runtime/usr/bin/x86_64-linux-gnu-$tool"
        done
        wrap_tool "$state/bin/make" "$state/runtime/usr/bin/make"
    fi
    wrap_tool "$state/bin/cc1" "$state/runtime/usr/lib/gcc/x86_64-linux-gnu/12/cc1"
    wrap_tool "$state/bin/gcc" "$state/runtime/usr/bin/gcc-12" "-B$state/bin/"
    # 这些预编译工具依赖 GLIBC_2.34。仅修改私有副本，在 Debian 11 上也能运行。
    for tool in scripts/basic/fixdep scripts/mod/modpost scripts/genksyms/genksyms tools/objtool/objtool; do
        [[ -f $state/headers/$tool && ! -L $state/headers/$tool ]] || die "缺少 $tool"
        mv "$state/headers/$tool" "$state/headers/$tool.real"
        wrap_tool "$state/headers/$tool" "$state/headers/$tool.real"
    done
}

# 原始模块只能来自本次空目录，或经同版本试编译保存的独立副本。
verify_ko() {
    local ko=$1 table=$2 magic elf versions imports
    [[ -f $ko && -s $ko && ! -L $ko ]] || die "未生成完整的模块 $ko。"
    elf=$(readelf -h "$ko") || die '无法读取模块 ELF 文件头。'
    [[ $elf =~ Class:[[:space:]]+ELF64 && $elf =~ Type:[[:space:]]+REL && $elf == *X86-64* ]] ||
        die '模块必须是 x86_64 的 ELF64 可重定位文件。'
    [[ $(modinfo -F name "$ko") == lotspeed && $(modinfo -F version "$ko") == 5.6 ]] ||
        die '模块名或版本与 LotSpeed 5.6 不符。'
    magic=$(modinfo -F vermagic "$ko") || die '无法读取模块的 vermagic。'
    [[ ${magic% } == "$KREL SMP preempt mod_unload modversions" ]] || die "模块 vermagic 与 $KREL 不匹配。"
    matches "$table" "$SYMSHA" || die 'Module.symvers 与运行内核不匹配。'
    versions=$(modprobe --show-modversions "$ko" 2>/dev/null) ||
        versions=$(modprobe --dump-modversions "$ko") || die '无法读取符号版本，请检查 kmod。'
    imports=$(nm -u "$ko") || die '无法读取模块导入符号，请检查 binutils。'
    # 对照强未定义符号，避免版本表被截断而通过部分比较。
    awk -v used="$imports" '
        NR==FNR {crc[$2]=tolower($1); next}
        NF!=2 || !($2 in crc) || tolower($1)!=crc[$2] || seen[$2]++ {bad=1}
        END {
            n=split(used, lines, "\n")
            for(i=1;i<=n;i++){
                sub(/^[[:space:]]+/, "", lines[i])
                split(lines[i], f, /[[:space:]]+/)
                if(f[1]=="U" && !seen[f[2]]) bad=1
            }
            exit (bad || !seen["module_layout"] || !seen["tcp_register_congestion_control"] ||
                  !seen["tcp_unregister_congestion_control"])
        }
    ' "$table" - <<<"$versions" || die '模块导入符号或版本校验失败，已停止发布。'
    detail '已核对架构、模块版本、vermagic 和全部强导入符号。'
}
check_sources() {
    if ! matches "$1/lotspeed.c" "$CSHA" || ! matches "$1/Makefile" "$MSHA"; then
        die '源码或 Makefile 与验证版本不同，已保留原模块。' '请检查文件是否完整以及上游版本是否改变。'
    fi
}
build_once() {
    local cc=$1 src=$2 k=$state/headers out make_bin
    out=$(mktemp -d "$work/build.XXXXXXXX") || die '无法创建编译目录，请检查可用空间。'
    cp -- "$src/lotspeed.c" "$src/Makefile" "$out/" || die '无法复制构建输入。'
    check_sources "$out"
    if [[ $cc == "$state/bin/gcc" ]]; then
        field '编译工具' '私有 GCC 12'
        make_bin=$state/bin/make
    else
        field '编译工具' "${cc##*/}"
        make_bin=$(type -P make) || return 1
    fi
    detail "编译器路径  $cc"
    logged env -i PATH="$state/bin:$PATH" LC_ALL=C HOME="$work" TMPDIR="$out" \
        "$make_bin" -j1 MAKE="$make_bin" -C "$k" M="$out" KERNEL_RELEASE="$KREL" \
        CC="$cc" HOSTCC="$cc" modules || return 1
    verify_ko "$out/lotspeed.ko" "$k/Module.symvers"
    mv -T -- "$out/lotspeed.ko" "$work/lotspeed.ko" || die '无法保存编译结果。'
}
choose_cc() {
    local cc path seen=' ' major
    local -a flags=(-x c -c /dev/null -o "$work/flags.o")
    major=$(awk -F= '/^CONFIG_GCC_VERSION=/{print int($2/10000)}' "$state/headers/include/config/auto.conf")
    if grep -qx CONFIG_SLS=y "$state/headers/include/config/auto.conf"; then flags+=(-mharden-sls=all); fi
    if grep -qx CONFIG_INIT_STACK_ALL_ZERO=y "$state/headers/include/config/auto.conf"; then flags+=(-ftrivial-auto-var-init=zero); fi
    for cc in "/usr/bin/gcc-$major" /usr/bin/gcc /usr/bin/gcc-13 /usr/bin/gcc-12 /usr/bin/gcc-[0-9]*; do
        [[ -x $cc && $cc =~ ^/usr/bin/gcc(-[0-9]+)?$ ]] || continue
        path=$(readlink -e "$cc") || continue
        [[ $seen == *" $path "* ]] && continue
        seen+="$path "
        if ! logged env -i PATH="$PATH" LC_ALL=C TMPDIR="$work" "$cc" "${flags[@]}"; then
            warn "${cc##*/} 未通过编译参数检查，正在尝试其他工具链。"
            continue
        fi
        if build_once "$cc" "$work"; then
            printf '%s\n' "$cc" > "$state/compiler"
            return 0
        fi
        warn "${cc##*/} 编译失败，正在尝试其他工具链。"
    done
    private_gcc
    cc=$state/bin/gcc
    build_once "$cc" "$work" || die '私有工具链试编译失败。' '请检查内存、磁盘、执行权限和详细日志。'
    printf '%s\n' "$cc" > "$state/compiler"
}
# 包装器使用绝对路径，发布时保留目录名。记录覆盖实际执行的工具和头文件。
build_hash() {
    {
        tree_hash "$state/headers" &&
        digest "$state/compiler" &&
        digest "$state/lotkit.sh" &&
        if [[ -d $state/bin || -d $state/runtime ]]; then
            tree_hash "$state/bin" && tree_hash "$state/runtime"
        fi
    } | sha256sum | cut -d' ' -f1
}
read_record() {
    local dir=$1 extra=''
    record_sha='' record_boot='' record_kernel=''
    if [[ -f $dir/record && ! -L $dir/record ]]; then
        read -r record_sha record_boot record_kernel extra < "$dir/record" || return 1
        [[ $record_kernel == "$KREL" && -z $extra ]] || return 1
    elif [[ -f $dir/sha256 && -f $dir/boot_id && $(cat "$dir/headers/include/config/kernel.release") == "$KREL" ]] &&
         matches "$dir/headers/Module.symvers" "$SYMSHA"; then
        record_sha=$(cat "$dir/sha256") && record_boot=$(cat "$dir/boot_id") || return 1
    else
        return 1
    fi
    [[ $record_boot =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] &&
        matches "$BASE/lotspeed.ko" "$record_sha"
}
prepare_patch() {
    local self original sum old
    self=$(readlink -e -- "${BASH_SOURCE[0]}") || die '请将脚本保存为文件后再运行。'
    [[ -f $self && -r $self ]] || die '请将脚本保存为文件后再运行。'
    if [[ -f /proc/$$/fd/255 ]]; then
        [[ /proc/$$/fd/255 -ef $self ]] || die '脚本文件已被替换，请检查来源。'
        self=/proc/$$/fd/255
    fi
    original=$(digest "$self")
    check_load_policy prepare
    [[ -d $MODDIR/kernel/net/ipv4 ]] || die '缺少运行内核的模块目录。' "请检查 $MODDIR/kernel/net/ipv4。"
    check_config
    disk_space /tmp 8
    [[ -e /opt || -L /opt ]] || install -d -m755 /opt
    safe_path /opt || die '/opt 必须由 root 控制。'
    [[ -e $BASE || -L $BASE ]] || mkdir -m755 -- "$BASE" || [[ -d $BASE ]] || die "无法创建 $BASE。"
    if ! type -P flock >/dev/null; then
        install_packages util-linux || die '请先安装提供 flock 的 util-linux。'
    fi
    lock_base
    old=$active
    if [[ -n $active ]]; then check_removal; fi
    space 135
    stage=$(mktemp -d "$BASE/.lotkit.XXXXXXXXXX")
    state=$stage
    work=$(mktemp -d "$stage/tmp.XXXXXXXX")
    install -m700 -- "$self" "$state/lotkit.sh"
    if ! matches "$state/lotkit.sh" "$original" || ! /bin/bash -n "$state/lotkit.sh"; then
        die '脚本副本校验失败。'
    fi
    printf '#!/bin/sh\nexit 0\n' > "$work/test-exec"
    chmod 700 "$work/test-exec"
    "$work/test-exec" || die "$BASE 不允许执行文件，请检查挂载选项和安全策略。"
    ensure_tools
    check_inputs
    if [[ -d /sys/module/lotspeed ]]; then info '保留正在运行的模块，重新验证编译环境。'; fi
    step 2 '核对构建文件并检查 iperf3'
    fetch "$work/install.sh" "$ISHA" "$UPSTREAM/install.sh"
    fetch "$work/lotspeed.c" "$CSHA" "$UPSTREAM/lotspeed.c"
    fetch "$work/Makefile" "$MSHA" "$UPSTREAM/Makefile"
    prepare_headers
    ensure_iperf3
    space 8
    step 3 '试编译并核验 LotSpeed 5.6'
    choose_cc
    # 从全新进程复现 clean 和默认目标，验证落盘脚本及其持久化工具链。
    entry_text "$state" > "$state/new-entry"
    cp "$state/new-entry" "$state/GNUmakefile"
    build_hash > "$state/build.sha256"
    mkdir "$state/probe"
    cp "$state/GNUmakefile" "$work/lotspeed.c" "$work/Makefile" "$state/probe/"
    progress '正在验证独立编译入口。'
    if ! logged make -C "$state/probe" clean || ! logged make -C "$state/probe"; then
        die '持久化入口复测失败，已保留原编译环境。' '请检查 GNU make 和详细日志。'
    fi
    verify_ko "$state/probe/lotspeed.ko" "$state/headers/Module.symvers"
    mv "$state/probe/lotspeed.ko" "$state/preflight.ko"
    digest "$state/preflight.ko" > "$state/preflight.sha256"
    discard "$state/probe"
    get_active
    [[ $active == "$old" ]] || die '编译入口在安装期间发生变化，已停止发布。'
    if [[ -n $active ]]; then check_removal; fi
    check_inputs
    sum=$(build_hash)
    if ! matches "$state/lotkit.sh" "$original" || [[ $sum != "$(cat "$state/build.sha256")" ]]; then
        die '试编译后构建文件发生变化，已停止发布。'
    fi
    if [[ -n $active ]] && read_record "$active"; then
        printf '%s %s %s\n' "$record_sha" "$record_boot" "$KREL" >"$state/record"
    fi
    discard "$work"
    work=''
    mv -fT -- "$state/new-entry" "$ENTRY"
    stage=''
    if [[ -n $active ]]; then discard "$active" || die '新环境已启用，但旧目录清理失败。'; fi
    prepared=1
}
# 只由受控目录中的 GNU make 调用。探针不写正式模块、构建记录或启动标识。
menu_build() {
    local cc sum boot sha trial=0
    state=${BASH_SOURCE[0]%/*}
    if [[ $PWD == "$state/probe" && $state =~ ^/opt/lotspeed/\.lotkit\.[a-zA-Z0-9]{10}$ ]] &&
        [[ /proc/$$/fd/9 -ef $BASE ]] && safe_path "$state/probe" &&
        entry_text "$state" | cmp -s "$PWD/GNUmakefile" -; then
        trial=1
    else
        lock_base
        [[ -n $active && ${BASH_SOURCE[0]} == "$active/lotkit.sh" && $PWD == "$BASE" ]] ||
            die '此操作仅供 GNU make 调用。'
        check_load_policy build
        [[ -d $MODDIR/kernel/net/ipv4 ]] || die '运行内核的模块目录已变化，请检查内核安装状态。'
    fi
    check_config
    check_inputs
    valid_tree "$state/headers" || die '内核头文件或配置已变化，请重新安装编译环境。'
    sum=$(build_hash)
    [[ $sum == "$(cat "$state/build.sha256")" ]] || die '构建文件摘要变化，请重新安装编译环境。'
    check_sources "$PWD"
    space 8
    work=$(mktemp -d "$state/tmp.XXXXXXXX")
    cc=$(cat "$state/compiler")
    [[ $cc == "$state/bin/gcc" || $cc =~ ^/usr/bin/gcc(-[0-9]+)?$ ]] || die '编译器记录无效。'
    if [[ ! -x $cc ]] || ! build_once "$cc" "$PWD"; then
        (( !trial )) || die '独立入口未能重复完成编译。'
        warn '本次编译失败，正在核验上次试编译的本机产物。'
        matches "$state/preflight.ko" "$(cat "$state/preflight.sha256")" || die '试编译缓存校验失败，保留已有模块。'
        cp "$state/preflight.ko" "$work/lotspeed.ko"
        verify_ko "$work/lotspeed.ko" "$state/headers/Module.symvers"
        success '采用同内核、同源码且已复核的本机产物。'
    fi
    check_sources "$PWD"
    if (( trial )); then
        mv -T -- "$work/lotspeed.ko" "$PWD/lotspeed.ko"
        return 0
    fi
    sha=$(digest "$work/lotspeed.ko")
    boot=$(cat /proc/sys/kernel/random/boot_id)
    [[ $boot =~ ^[0-9a-f-]{36}$ ]] || die '无法读取有效的系统启动标识。'
    printf '%s %s %s\n' "$sha" "$boot" "$KREL" > "$work/record"
    chmod 644 "$work/lotspeed.ko"
    mv -fT -- "$work/lotspeed.ko" "$BASE/lotspeed.ko"
    mv -fT -- "$work/record" "$state/record"
}

# 按文件名顺序读取管理员设置。sysctl --system 最后读取 /etc/sysctl.conf。
saved_settings() {
    local file
    local -a files=()
    for file in /etc/sysctl.d/*.conf /etc/sysctl.conf; do
        if [[ -f $file ]]; then files+=("$file"); fi
    done
    (( ${#files[@]} )) || return 1
    awk '
        {
            sub(/[;#].*/, "")
            gsub(/[[:space:]]/, "")
            sub(/^-/, "")
            gsub(/\//, ".")
            split($0,a,"=")
            if (a[1]=="net.ipv4.tcp_congestion_control") cc=a[2]
            if (a[1]=="net.core.default_qdisc") q=a[2]
        }
        END {if (cc!="lotspeed") exit 1; print q}
    ' "${files[@]}"
}
verify_running() {
    local ko=$BASE/lotspeed.ko installed table algo fq note enabled svcfile saved boot
    [[ -d /sys/module/lotspeed ]] || die '尚未加载 LotSpeed 模块。' '请查看当前内核日志，确认模块加载情况。'
    lock_base
    check_inputs
    table=$MODDIR/build/Module.symvers
    if [[ -n $active ]]; then
        table=$active/headers/Module.symvers
        read_record "$active" || die '缺少匹配当前内核和模块的正式构建记录。'
    elif [[ $flavor != deb ]]; then
        work=$(mktemp -d "$BASE/.check.XXXXXXXX")
        table=$work/Module.symvers
        read_symvers "$table"
    fi
    if [[ -L $table ]]; then table=$(readlink -e "$table"); fi
    verify_ko "$ko" "$table"
    installed=$(modinfo -k "$KREL" -n lotspeed) || die '模块索引中没有 LotSpeed，请检查模块安装路径及 depmod 状态。'
    [[ $installed -ef $MODDIR/kernel/net/ipv4/lotspeed.ko ]] || die '模块索引指向其他副本。'
    cmp -s "$ko" "$installed" || die '模块目录中的副本与正式构建结果不同。'
    note=/sys/module/lotspeed/notes/.note.gnu.build-id
    if [[ -r $note ]]; then
        if [[ -z $work ]]; then work=$(mktemp -d "$BASE/.check.XXXXXXXX"); fi
        objcopy -O binary -j .note.gnu.build-id "$ko" "$work/id"
        cmp -s "$note" "$work/id" || die '运行模块的构建标识与磁盘副本不同。'
    else
        warn '无法读取运行模块的构建标识，只能核对版本和磁盘副本。'
    fi
    [[ $(cat /sys/module/lotspeed/version) == 5.6 ]] || die '运行模块的版本不是 5.6。'
    grep -qw lotspeed /proc/sys/net/ipv4/tcp_available_congestion_control || die '内核尚未注册 lotspeed 算法。'
    success '内核模块  LotSpeed 5.6 已加载'
    step 2 '检查网络设置'
    algo=$(sysctl -n net.ipv4.tcp_congestion_control)
    fq=$(sysctl -n net.core.default_qdisc)
    field '拥塞算法' "$algo"
    field '默认队列' "$fq"
    [[ $algo == lotspeed ]] || die '当前默认拥塞算法不是 lotspeed。请检查 sysctl 配置。'
    saved=$(saved_settings) || die '未在管理员配置中确认默认拥塞算法为 lotspeed。请检查 sysctl 设置顺序。'
    if [[ -n $saved && $saved != "$fq" ]]; then warn '保存的默认队列与当前值不同。'; fi
    if [[ $fq != fq ]]; then detail '默认队列不是 fq，已保留现有配置。'; fi
    step 3 '检查开机自启'
    [[ -x /usr/local/bin/lotspeed ]] || die '缺少可执行的 LotSpeed 管理程序。'
    grep -qsE '^[[:space:]]*lotspeed([[:space:]]*([#;].*)?)?$' /etc/modules-load.d/lotspeed.conf ||
        die '请检查 /etc/modules-load.d/lotspeed.conf 中的模块加载配置。'
    svcfile=/etc/systemd/system/$SERVICE
    grep -Fxsq 'ExecStart=/usr/local/bin/lotspeed start' "$svcfile" || die "请检查 $svcfile 中的启动命令。"
    enabled=$(systemctl is-enabled "$SERVICE" 2>/dev/null || true)
    [[ $enabled == enabled ]] || die "未确认 $SERVICE 已启用，请检查 systemd 服务状态。"
    if [[ $1 == after-reboot ]]; then
        [[ -n $active && -n ${record_boot:-} ]] || die '没有正式构建时的启动标识，无法确认重启。'
        boot=$(cat /proc/sys/kernel/random/boot_id)
        [[ $boot =~ ^[0-9a-f-]{36}$ && $boot != "$record_boot" ]] || die '无法确认正式构建后系统已经重启。'
        systemctl is-active --quiet "$SERVICE" || die "本次启动后服务未运行，请检查 $SERVICE 的日志。"
        [[ $(systemctl show -p Result "$SERVICE") == Result=success ]] || die '服务启动结果异常。'
        success '已确认重启，LotSpeed 和自启服务运行正常。'
    else
        success 'LotSpeed 已生效，自启服务已启用。'
    fi
}
remove_patch() {
    if [[ ! -e $BASE && ! -L $BASE ]]; then info '未检测到编译环境。'; return 0; fi
    lock_base
    if [[ -z $active ]]; then info '未检测到编译入口。'; return 0; fi
    check_removal
    rm -- "$ENTRY"
    discard "$active" || die '已移除入口，但私有目录清理失败。'
    success '已移除编译环境，保留模块、系统软件包和 iperf3。'
}
main() {
    local action=${1-prepare}
    action=${action#--}
    if [[ $action == -h ]]; then action=help; fi
    if (( $# > 1 )); then lotkit_error_line '一次只能指定一个操作。'; exit 2; fi
    ui_start "$action"
    case $action in
        help) usage; return 0 ;;
        prepare) heading 'LotSpeed 编译环境安装脚本' >&2 ;;
        verify) heading '检查 LotSpeed 运行状态' >&2 ;;
        after-reboot) heading '复查 LotSpeed 重启状态' >&2 ;;
        remove) heading '移除 LotSpeed 编译环境' >&2 ;;
        build) ;;
        *) error '未知操作，请运行 bash lotkit.sh --help。'; exit 2 ;;
    esac
    (( EUID == 0 )) || die '需要 root 权限，请以 root 身份运行。'
    if [[ $action == remove ]]; then remove_patch; return 0; fi
    if [[ $action == prepare || $action == build ]]; then start_log "$action"; fi
    if [[ $action == prepare ]]; then step 1 '检查系统和编译依赖'
    elif [[ $action != build ]]; then step 1 '核对内核和模块'; fi
    type -P awk >/dev/null || die '缺少系统基础工具 awk，请安装 gawk 或 mawk。'
    check_target
    case $action in
        prepare) prepare_patch ;;
        build) menu_build ;;
        verify|after-reboot) verify_running "$action" ;;
    esac
}
main "$@"
