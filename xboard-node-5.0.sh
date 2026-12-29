#!/usr/bin/env bash
# Xboard-Node 5.0 安装与管理脚本
# 安装后使用：xbnode
# 适用：Debian、Ubuntu
# 依赖：Docker Engine、Docker Compose V2、Bash 4.2+、Python 3.6+
set -Eeuo pipefail
umask 077
# Python 使用隔离模式。避免环境变量意外影响解析及归档。
unset CDPATH TAR_OPTIONS PYTHONPATH PYTHONHOME
# Python 3.6 隔离模式按系统语言环境读写中文。仅在当前编码为 ASCII 时选用本机已有的 UTF-8 环境。
case "$(locale charmap 2>/dev/null || :)" in
    ANSI_X3.4-1968|ASCII|US-ASCII)
        for utf8_locale in C.UTF-8 en_US.UTF-8; do
            if [[ "$(LC_ALL="$utf8_locale" locale charmap 2>/dev/null)" == UTF-8 ]]; then
                export LC_ALL="$utf8_locale"
                break
            fi
        done
        unset utf8_locale
        ;;
esac
readonly SCRIPT_VERSION="5.0"
# DNS 函数通过变量返回开关状态，避免命令替换吞掉交互提示。
CUSTOM_DNS_ENABLED="no"
REPO_URL="https://github.com/cedar2025/xboard-node.git"
REPO_BRANCH="compose"
IMAGE="ghcr.io/cedar2025/xboard-node:latest"
SERVICE="xboard-node"
CONTAINER="xboard-node"
DEFAULT_DIR="/root/xboard-node"
MANAGER_BIN="/usr/local/bin/xbnode"
MANAGER_CONFIG="/etc/xboard-node-manager.conf"
PROJECT_DIR="$DEFAULT_DIR"
SELF_PATH="$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || realpath "${BASH_SOURCE[0]}")"
# -------------------- 基础函数 --------------------
# 仅用于终端显示，输入提示不插入颜色控制符。
ui_tty() { [[ -t 1 && ${TERM:-} != dumb && -z ${NO_COLOR:-} ]]; }
ui_text() {
    if [[ -n "$1" ]] && ui_tty; then
        printf '\033[%sm%s\033[0m' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}
green()  { ui_text 32 "$*"; printf '\n'; }
yellow() { ui_text 33 "$*"; printf '\n'; }
red()    { { ui_text 31 "$*"; printf '\n'; } >&2; }
blue()   { ui_text 36 "$*"; printf '\n'; }

ui_heading() {
    ui_text "1;${2:-36}" "  $1"
    printf '\n'
    ui_text "${2:-36}" '  ────────────────────────────────────'
    printf '\n'
}
ui_field() {
    printf '  %s  ' "$1"
    ui_text "${3:-}" "$2"
    printf '\n'
}
ui_item() {
    local number
    printf -v number '  %2s. ' "$1"
    ui_text "${3:-1;36}" "$number"
    printf '%s\n' "$2"
}
# 两个汉字或四个英文字符的标签，续行与正文对齐。
ui_note() {
    local tone="$1" line
    ui_text "1;$tone" "  $2"
    ui_text "$tone" "  $3"
    printf '\n'
    shift 3
    for line in "$@"; do
        ui_text "$tone" "        $line"
        printf '\n'
    done
}
ui_main_items() {
    echo
    ui_item 1 "安装 / 初始化节点"
    ui_item 2 "启动节点"
    ui_item 3 "停止节点"
    ui_item 4 "重启节点"
    ui_item 5 "查看运行状态"
    ui_item 6 "查看实时日志"
    ui_item 7 "查看节点配置"
    ui_item 8 "编辑节点配置"
    ui_item 9 "自定义 DNS 解锁 IP"
    ui_item 10 "高级功能"
    ui_item 11 "卸载 $1" "1;31"
    ui_item 0 "退出"
    echo
}
pause() {
    echo
    read -r -p "  按回车键继续…" _ || true
}

require_root() {
    if [[ "$EUID" -ne 0 ]]; then
        red "请使用 root 用户运行。"
        exit 1
    fi
}

require_docker() {
    require_tools timeout || return 1
    command -v docker >/dev/null 2>&1 || {
        red "未检测到 Docker。"
        return 1
    }
    timeout --kill-after=5s 15s docker compose version >/dev/null 2>&1 || {
        red "未检测到 Docker Compose V2。"
        return 1
    }
    timeout --kill-after=5s 20s docker info >/dev/null 2>&1 || { red "Docker 服务不可用。请检查服务状态和连接权限。"; return 1; }
}

# -------------------- 统一依赖检查 --------------------
require_tools() {
    local missing=()
    local cmd
    for cmd in "$@"; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if ((${#missing[@]})); then
        red "缺少依赖：${missing[*]}"
        echo "请先安装上述工具，再重试。" >&2
        return 1
    fi
    return 0
}

check_dependencies() {
    require_tools python3 openssl flock mktemp timeout || return 1
    require_docker || return 1
    green "  依赖检查通过。"
    return 0
}

# 记录路径本身，区分原本不存在、被替换和原地修改。不要跟随管理入口的符号链接。
managed_paths_stamp() {
    local path
    for path in "$@"; do
        if [[ -e "$path" || -L "$path" ]]; then
            stat -c '%d:%i:%f:%s:%y:%z' -- "$path" || return 1
        else
            printf '%s\n' absent
        fi
    done
}
paths_unchanged() {
    local baseline="$1" current
    shift
    current="$(managed_paths_stamp "$@")" || return 1
    [[ "$current" == "$baseline" ]] || { red "操作期间受管文件发生变化，已停止写入或删除：$*"; return 1; }
}

check_manager_config_file() {
    local file="$1" owner mode
    [[ -e "$file" || -L "$file" ]] || return 0
    if [[ -L "$file" || ! -f "$file" ]]; then
        red "管理器配置不是普通文件或为符号链接：$file"
        return 1
    fi
    owner="$(stat -c '%u' -- "$file" 2>/dev/null)" || return 1
    mode="$(stat -c '%a' -- "$file" 2>/dev/null)" || return 1
    if [[ "$owner" != 0 || ! "$mode" =~ ^[0-7]{3,4}$ || "$(stat -c '%h' -- "$file")" != 1 ]] || (( (8#$mode & 07177) != 0 )); then
        red "管理器配置须归 root 所有，权限不得宽于 600，且不能有其他硬链接。"$'\n'"  文件      $file"
        return 1
    fi
}

load_manager_config() {
    if [[ -e "$MANAGER_CONFIG" || -L "$MANAGER_CONFIG" ]]; then
        check_manager_config_file "$MANAGER_CONFIG" || return 1
        require_tools python3 || return 1
        PROJECT_DIR="$(python3 -I - "$MANAGER_CONFIG" <<'PY_MANAGER'
import pathlib, shlex, sys
try:
    values = shlex.split(pathlib.Path(sys.argv[1]).read_text(), comments=True, posix=True)
    if len(values) != 1 or not values[0].startswith("PROJECT_DIR="):
        raise ValueError("仅允许 PROJECT_DIR 配置")
    path=values[0].split("=", 1)[1]
    if not path or any(ord(c)<32 or ord(c)==127 for c in path):
        raise ValueError("项目路径为空或含控制字符")
    print(path)
except Exception as exc:
    sys.exit("管理器配置无效：" + str(exc))
PY_MANAGER
)" || return 1
    fi
    validate_project_path
}

save_manager_config() {
    local dir tmp
    dir="$(dirname "$MANAGER_CONFIG")"
    mkdir -p "$dir" || return 1
    [[ ! -L "$dir" && ! -L "$MANAGER_CONFIG" ]] || { red "管理器配置或其目录是符号链接，已停止写入。"; return 1; }
    tmp="$(mktemp "$dir/.xboard-node-manager.XXXXXXXX")" || return 1
    if ! python3 -I -c 'import shlex,sys; print("PROJECT_DIR="+shlex.quote(sys.argv[1]))' "$PROJECT_DIR" > "$tmp" || ! chmod 600 "$tmp" ||
       ! paths_unchanged "$1" "$MANAGER_CONFIG" || ! mv -fT -- "$tmp" "$MANAGER_CONFIG"; then
        rm -f -- "$tmp"
        red "保存管理器配置失败。"
        return 1
    fi
}

require_interactive_tty() {
    if [[ ! -t 0 ]] || ! ( : </dev/tty >/dev/tty ) 2>/dev/null; then
        red "此操作需要交互式终端（/dev/tty）。"$'\n'"    请直接在 SSH 或本机终端运行，避免无终端管道、CI 或 nohup。"
        return 1
    fi
}

compose() {
    (
        cd "$PROJECT_DIR" || exit 1
        if [[ "$1" == logs ]]; then
            docker compose -f compose.yml "$@"
        else
            timeout --kill-after=10s 180s docker compose -f compose.yml "$@"
        fi
    )
}

# 拒绝链接、管道、设备及其他用户可写的受管文件。
safe_regular() {
    local owner mode links
    [[ -f "$1" && ! -L "$1" ]] || return 1
    read -r owner mode links < <(stat -c '%u %a %h' -- "$1") || return 1
    [[ "$owner" == 0 && "$links" == 1 && "$mode" =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 0022) == 0 ))
}

validate_project_path() {
    [[ "$PROJECT_DIR" == /* && "$PROJECT_DIR" != / && "$PROJECT_DIR" != *[[:cntrl:]]* ]] || {
        red "项目目录必须使用绝对路径，不能是 /，也不能包含控制字符。"; return 1;
    }
    local canonical
    canonical="$(readlink -m -- "$PROJECT_DIR")" || return 1
    [[ "$canonical" == "$PROJECT_DIR" ]] || { red "项目路径包含符号链接或非规范路径：$PROJECT_DIR"; return 1; }
    # 不能把通用系统目录当成项目目录。
    case "$PROJECT_DIR" in /root|/etc|/usr|/var|/home|/opt|/tmp|/run|/bin|/sbin|/lib|/lib64|/dev|/proc|/sys) red "不能将系统目录用作节点项目目录。"; return 1;; esac
    local parent="$PROJECT_DIR" owner mode
    while [[ "$parent" != / ]]; do
        if [[ -e "$parent" ]]; then
            [[ -d "$parent" ]] || return 1
            read -r owner mode < <(stat -c '%u %a' -- "$parent") || return 1
            if [[ "$owner" != 0 || ! "$mode" =~ ^[0-7]{3,4}$ ]] || (( (8#$mode & 0022) != 0 )); then
                red "项目目录或上级路径非 root 所有或可被其他用户写入：$parent"
                return 1
            fi
        fi
        parent="$(dirname -- "$parent")" || return 1
    done
}

# Refuse nested mounts before recursively copying/removing content.
check_no_submounts() {
    python3 -I - "$1" <<'PY_NO_MOUNTS'
import pathlib,re,sys
root=pathlib.Path(sys.argv[1])
try:
    for line in pathlib.Path("/proc/self/mountinfo").read_text().splitlines():
        path=pathlib.Path(re.sub(r"\\([0-7]{3})",lambda m:chr(int(m[1],8)),line.split()[4]))
        if root == path or root in path.parents:
            raise SystemExit("拒绝操作独立挂载点："+str(path))
except OSError as exc: raise SystemExit(str(exc))
PY_NO_MOUNTS
}

# Docker name is not proof of ownership. Use immutable ID and Compose labels.
managed_container_id() {
    local id info
    id="$(timeout --kill-after=3s 15s docker inspect --type container -f '{{.Id}}' "$CONTAINER" 2>/dev/null)" || {
        local names
        names="$(timeout --kill-after=3s 15s docker ps -a --format '{{.Names}}')" || return 1
        if [[ $'\n'"$names"$'\n' == *$'\n'"$CONTAINER"$'\n'* ]]; then return 1; fi
        return 0
    }
    [[ "$id" =~ ^[a-f0-9]{64}$ ]] || return 1
    info="$(timeout --kill-after=3s 15s docker inspect -f '{{index .Config.Labels "com.docker.compose.project.working_dir"}}|{{index .Config.Labels "com.docker.compose.service"}}' "$id")" || return 1
    [[ "$info" == "$PROJECT_DIR|$SERVICE" ]] || { red "同名容器不属于本项目，拒绝操作。"; return 1; }
    printf '%s\n' "$id"
}

check_service_definition() {
    compose config --format json | python3 -I -c 'import json,sys
try:
    s=json.load(sys.stdin)["services"][sys.argv[1]]
    if s.get("container_name")!=sys.argv[2] or s.get("image")!=sys.argv[3]:
        raise ValueError("非本脚本管理的容器名或镜像")
    if s.get("privileged") or s.get("volumes_from") or s.get("entrypoint") is not None or s.get("build") or s.get("devices") or s.get("depends_on"):
        raise ValueError("存在非预期的权限、设备、服务依赖或启动入口")
    if s.get("command") not in (None,["-c","/etc/xboard-node/config.yml"]):
        raise ValueError("服务未按预期加载受管配置")
    mounts=s.get("volumes") or []
    targets=[v.get("target") for v in mounts]
    if len(targets)!=len(set(targets)): raise ValueError("重复挂载目标")
    if targets.count("/etc/xboard-node")!=1: raise ValueError("缺少唯一的节点配置目录挂载")
    import pathlib
    root=pathlib.Path(sys.argv[4])
    allowed={"/etc/xboard-node":{str(root/"config")},"/etc/resolv.conf":{"/etc/resolv.conf",str(root/"config/unlock-resolv.conf")},"/etc/xboard-node/sing_origin.json":{str(root/"sing_origin.json")}}
    for m in mounts:
        target=m.get("target")
        if target not in allowed and (not target or target in ("/","/etc") or target.startswith("/etc/xboard-node/") or m.get("source") in ("/","/var/run/docker.sock","/run/docker.sock")):
            raise ValueError("存在冲突或不安全的额外挂载")
        if target in allowed and (m.get("type")!="bind" or m.get("source") not in allowed[target] or (target!="/etc/xboard-node" and m.get("read_only") is not True)):
            raise ValueError("非预期的管理挂载："+str(target))
except Exception as exc: sys.exit("Compose 服务检查失败："+str(exc))' "$SERVICE" "$CONTAINER" "$IMAGE" "$PROJECT_DIR"
}

check_managed_paths() {
    validate_project_path || return 1
    local item
    for item in "$@"; do
        local path="$PROJECT_DIR/$item" owner mode
        if [[ -L "$path" ]]; then
            red "拒绝符号链接：$path"; return 1
        fi
        [[ -e "$path" ]] || continue
        case "$item" in
            config|backup)
                [[ -d "$path" ]] || { red "目录类型异常：$path"; return 1; }
                read -r owner mode < <(stat -c '%u %a' -- "$path") || return 1
                [[ "$owner" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 0022)==0 )) || { red "目录归属或权限异常：$path"; return 1; } ;;
            *) safe_regular "$path" || { red "文件类型、归属、链接或权限异常：$path"; return 1; } ;;
        esac
    done
    return 0
}

check_project() {
    check_managed_paths config compose.yml config/config.yml config/sing_origin.json config/xray_origin.json config/unlock-resolv.conf || return 1
    [[ -d "$PROJECT_DIR" ]] || {
        red "项目目录不存在：$PROJECT_DIR"
        return 1
    }
    [[ -f "$PROJECT_DIR/compose.yml" ]] || {
        red "没有找到 compose.yml。"
        return 1
    }
    [[ -d "$PROJECT_DIR/config" ]] || {
        red "没有找到 config 目录。"
        return 1
    }
    if [[ "${1:-}" == configured ]]; then
        config_state || { red "config.yml 未配置或结构异常，请先检查配置。"; return 1; }
    fi
}

xb_locked() (
    require_tools flock || return 1
    local lock=/run/xboard-node-manager.lock
    [[ ! -e "$lock" ]] || safe_regular "$lock" || { red "管理锁文件不安全。"; return 1; }
    [[ ! -L "$lock" && ( ! -e "$lock" || -f "$lock" ) ]] || { red "管理锁路径异常"; return 1; }
    exec 8>>"$lock" || return 1
    flock -n 8 || { red "其他管理操作正在运行"; return 1; }
    "$@"
)

tx_patch() {
    python3 -I - "$PROJECT_DIR" "$work" "$@" <<'PY_TX_PATCH'
import os,sys,pathlib,stat,hashlib,json,tempfile,shutil
root,work=map(pathlib.Path,sys.argv[1:3])
mode=sys.argv[3]; journal=work/'changes.json'; old=work/'old'
def safe(p):
    for q in [p,*p.parents]:
        if q==root.parent: break
        if q.is_symlink(): raise ValueError('链接路径：'+str(q))
def stamp(p):
    safe(p)
    try: st=p.stat()
    except FileNotFoundError:return None
    if not stat.S_ISREG(st.st_mode) or st.st_nlink!=1: raise ValueError('非独立普通文件：'+str(p))
    h=hashlib.sha256()
    with p.open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''):h.update(b)
    return [h.hexdigest(),stat.S_IMODE(st.st_mode),st.st_uid,st.st_gid]
def listing(base,names):
    out=set()
    def scan_failed(exc):
        raise exc
    for name in names:
        p=base/name
        safe(p)
        try: attr=p.lstat()
        except FileNotFoundError: continue
        if stat.S_ISDIR(attr.st_mode):
            for folder,dirs,files in os.walk(p,onerror=scan_failed,followlinks=False):
                parent=pathlib.Path(folder)
                for child in dirs:
                    q=parent/child
                    if not stat.S_ISDIR(q.lstat().st_mode): raise ValueError('异常目录：'+str(q))
                for child in files:
                    q=parent/child
                    if not stat.S_ISREG(q.lstat().st_mode): raise ValueError('异常路径：'+str(q))
                    out.add(str(q.relative_to(base)))
        elif stat.S_ISREG(attr.st_mode): out.add(name)
        else: raise ValueError('异常路径：'+str(p))
    return out
def replace(src,dst,expected,wanted):
    safe(dst)
    if src is None:
        if stamp(dst)!=expected:raise ValueError('删除前发现外部修改：'+str(dst))
        try: dst.unlink()
        except FileNotFoundError: pass
        return
    dst.parent.mkdir(parents=True,exist_ok=True)
    fd,tmp=tempfile.mkstemp(prefix='.'+dst.name+'.txn.',dir=dst.parent);os.close(fd)
    try:
        shutil.copy2(src,tmp); st=src.stat();os.chown(tmp,st.st_uid,st.st_gid)
        if stamp(pathlib.Path(tmp))!=wanted:raise ValueError('写入副本与事务记录不符：'+str(dst))
        if stamp(dst)!=expected:raise ValueError('替换前发现外部修改：'+str(dst))
        os.replace(tmp,dst)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
def record(data,dest=journal):
    fd,tmp=tempfile.mkstemp(dir=work)
    with os.fdopen(fd,'w') as f:json.dump(data,f);f.flush();os.fsync(f.fileno())
    os.replace(tmp,dest)
try:
    if mode in ('precheck','plan','commit'):
        stage=pathlib.Path(sys.argv[4]); names=sys.argv[5:]
        if journal.exists():raise ValueError('事务已开始')
        changes=[]
        paths=listing(old,names)|listing(root,names)
        if mode!='precheck':paths.update(listing(stage,names))
        for rel in sorted(paths):
            before=stamp(old/rel)
            if stamp(root/rel)!=before:raise ValueError('外部配置已修改，未提交：'+rel)
            if mode=='precheck':continue
            after=stamp(stage/rel)
            if before!=after:changes.append([rel,before,after])
        if mode=='precheck':sys.exit(0)
        if mode=='plan':
            print('changed' if changes else 'unchanged')
            sys.exit(0)
        if changes:record(changes)
        for index,(rel,before,after) in enumerate(changes,1):
            if stamp(root/rel)!=before:raise ValueError('提交时发现外部修改：'+rel)
            record(index,work/'applied')
            replace(stage/rel if after is not None else None,root/rel,before,after)
    elif mode in ('rollback','verify-rollback'):
        if not journal.exists():sys.exit(0)
        changes=json.loads(journal.read_text())
        mark=work/'applied'
        depth=json.loads(mark.read_text()) if mark.exists() else 0
        if type(depth) is not int or not 0<=depth<=len(changes):raise ValueError('变更记录不完整')
        changes=changes[:depth]
        for rel,before,after in changes:
            if stamp(root/rel) not in (before,after):raise ValueError('拒绝覆盖外部修改：'+rel)
        if mode=='verify-rollback':sys.exit(0)
        for rel,before,after in reversed(changes):
            current=stamp(root/rel)
            if current==before:continue
            if current!=after:raise ValueError('回滚期间发生外部修改：'+rel)
            replace(old/rel if before is not None else None,root/rel,after,before)
    else:raise ValueError('无效事务阶段')
except Exception as e:sys.exit('配置事务失败：'+str(e))
PY_TX_PATCH
}
# 2.1 挂载项目根目录的 DNS 文件，后续版本改由配置目录提供。
xb_root_mount() {
    [[ -f "$1/compose.yml" && ! -L "$1/compose.yml" ]] &&
        grep -Eq "^[[:space:]]*-[[:space:]]+['\"]?\\./sing_origin\\.json:/etc/xboard-node/sing_origin\\.json:ro['\"]?[[:space:]]*(#.*)?$" "$1/compose.yml"
}

# 在事务的临时副本内迁移。只接管脚本的默认路径、标签和 DNS 挂载。
xb_prepare_import() (
    local mounted=no result target converting_root=no file="$PROJECT_DIR/compose.yml"
    [[ -n "${work:-}" && "$PROJECT_DIR" == "$work/"* && "$PROJECT_DIR" != "$work/old" ]] || return 1
    if xb_root_mount "$PROJECT_DIR"; then mounted=yes; converting_root=yes; fi
    result="$(python3 -I - "$PROJECT_DIR" "$mounted" <<'PY_XB_IMPORT'
import sys,json,pathlib,ipaddress,os
root=pathlib.Path(sys.argv[1])
mounted=sys.argv[2]=='yes'
base=root/'config'
cfg=base/'config.yml'
src=root/'sing_origin.json'
dst=base/'sing_origin.json'
def fields(pairs):
    d=dict(pairs)
    if len(d)!=len(pairs): raise ValueError("JSON 字段重复")
    return d
def read(p):
    if p.is_symlink(): raise ValueError('存在链接 '+p.name)
    return json.loads(p.read_text(encoding='utf-8-sig'),object_pairs_hook=fields)
def run():
    if not mounted and src.exists():
        # 2.1 手动归档也可能包含已停用的地址。绝不自动启用它。
        if not dst.exists():
            dst.write_bytes(src.read_bytes())
            os.chmod(dst,0o600)
        elif dst.read_bytes()!=src.read_bytes():
            raise ValueError('备份含两份不同的 DNS 文件，请先确认需要保留的设置')
    if not mounted and not dst.is_file(): return
    if not mounted and not dst.stat().st_size: return
    data=read(src if mounted else dst)
    dns=data.get('dns',{})
    servers=dns.get('servers',[])
    match=[v for v in servers if isinstance(v,dict) and v.get('tag')=='unlock-dns']
    if not mounted and (len(match)!=1 or 'address' not in match[0]): return
    if len(match)!=1: raise ValueError('无法唯一确定 unlock-dns')
    item=match[0]
    if (item.get('type','udp')!='udp' or item.get('server_port',53)!=53 or
        set(item)-{'type','server','address','tag','server_port'} or ('address'in item and 'server'in item)):
        raise ValueError('DNS 上游含独立设置')
    raw=item.get('address',item.get('server'))
    if not isinstance(raw,str) or '%' in raw: raise ValueError('DNS 地址无效')
    ip=str(ipaddress.ip_address(raw))
    if mounted and dst.exists() and dst.stat().st_size and read(dst)!=data:
        raise ValueError('两份 sing_origin.json 内容不同，均已保留')
    if mounted:
        doc=read(cfg)
        k=doc.get('kernel') or {}
        if k.get('type')=='xray' and not doc.get('instances'):
            if (k.get('custom_config') not in (None,'','/etc/xboard-node/sing_origin.json') or
                data!={'dns':{'servers':[{'tag':'unlock-dns','address':raw}],'strategy':'ipv4_only'}} or
                (base/'xray_origin.json').exists() or (base/'unlock-resolv.conf').exists()):
                raise ValueError('Xray 已设置独立 DNS，无法自动合并')
            if dst.is_file() and dst.stat().st_size==0: dst.unlink()
            print(ip)
            return
        if k.get('custom_config')!='/etc/xboard-node/sing_origin.json' and not doc.get('instances'):
            raise ValueError('节点配置与 DNS 挂载不一致')
    route=data.setdefault('route',{})
    if dns.get('final','unlock-dns')!='unlock-dns' or route.get('default_domain_resolver','unlock-dns')!='unlock-dns':
        raise ValueError('已有独立的默认解析器')
    item.pop('address',None)
    item.update(type='udp',server=ip)
    dns['final']=route['default_domain_resolver']='unlock-dns'
    dst.write_text(json.dumps(data,ensure_ascii=False,indent=2,allow_nan=False)+'\n',encoding='utf-8')
    os.chmod(dst,0o600)
try: run()
except (ValueError,OSError,TypeError,AttributeError,KeyError) as e:sys.exit("DNS 配置检查失败："+str(e))
PY_XB_IMPORT
)" || return 1
    if [[ -n "$result" ]]; then
        local DNS_IP="$result" CUSTOM_DNS_ENABLED=yes
        sync_dns
        return $?
    fi
    if [[ ! -s "$file" ]]; then repair_compose; return $?; fi
    target="$(dns_value repair)" || return 1
    if [[ "$target" == system ]]; then
        if [[ "$mounted" == yes ]]; then red "节点未引用已挂载的 DNS，未修改文件。"; return 1; fi
        if ! grep -Fq '/etc/resolv.conf:/etc/resolv.conf:ro' "$file"; then update_dns_mount no || return 1; fi
    else
        if [[ ! -e "$PROJECT_DIR/config/unlock-resolv.conf" ]]; then
            printf 'nameserver %s\n' "$target" > "$PROJECT_DIR/config/unlock-resolv.conf" || return 1
        fi
        if [[ "$mounted" == yes ]] || ! grep -Fq './config/unlock-resolv.conf:/etc/resolv.conf:ro' "$file"; then
            update_dns_mount yes || return 1
        fi
    fi
)
tx_stage() {
    mkdir "$1" && cp -a "$work/old/." "$1/" && mkdir -p "$1/config"
}
verify_original_container() {
    local current_id state
    if current_id="$(managed_container_id)" && [[ "$current_id" == "$original_id" ]]; then
        [[ -n "$current_id" ]] || return 0
        if state="$(timeout --kill-after=3s 15s docker inspect -f '{{.State.Status}}' "$current_id")"; then
            if [[ "$runtime_dirty" == no && "$state" == "$original" ]]; then return 0; fi
            if [[ "$runtime_dirty" == yes && "$state" == exited ]]; then return 0; fi
        fi
    fi
    if [[ "$runtime_dirty" == yes ]]; then instance_conflict=yes; fi
    red "容器实例或运行状态已变化或无法确认，取消操作。"
    return 1
}
tx_stop_original() {
    if [[ "$original" == running && "$runtime_dirty" == no ]]; then
        verify_original_container || return 1
        tracked_id="$original_id"
        runtime_dirty=yes
        timeout --kill-after=10s 90s docker stop "$original_id" || return 1
        # 停止命令返回时实例可能已经更新或被重新启动。确认后才允许提交配置。
        verify_original_container || return 1
        stopped_original=yes
    fi
}

# 快照仅在本次变更期间存在。恢复失败时保护唯一可用副本。
transaction() (
    local change_action="$1" work rc=0 item old_image="" original_image="" original=absent runtime_dirty=no
    local instance_conflict=no tracked_id="" original_id="" rollback_id="" original_tag="" upgraded=no expected_tag="" tag_touched=no current_tag=""
    require_tools flock mktemp cp find python3 || return 1
    # 序列化管理脚本对同一项目的写入。
    validate_project_path || return 1
    exec 9<"$PROJECT_DIR" || return 1
    flock -n 9 || { red "其他管理操作正在运行"; return 1; }
    local -a files=(compose.yml config)
    check_managed_paths config config/sing_origin.json config/xray_origin.json config/unlock-resolv.conf || return 1
    check_managed_paths "${files[@]}" config/config.yml || return 1
    if xb_root_mount "$PROJECT_DIR"; then
        safe_regular "$PROJECT_DIR/sing_origin.json" || { red "挂载的 sing_origin.json 缺失或文件权限异常。"; return 1; }
        files+=(sing_origin.json)
    fi
    [[ ! -e "$PROJECT_DIR/compose.yml" || -f "$PROJECT_DIR/compose.yml" ]] || return 1
    if [[ -d "$PROJECT_DIR/config" ]]; then
        check_no_submounts "$PROJECT_DIR/config" || return 1
        local unsafe
        unsafe="$(find "$PROJECT_DIR/config" \( -type l -o \( ! -type f ! -type d \) -o -type f -links +1 \) -print -quit)" || return 1
        [[ -z "$unsafe" ]] || { red "配置目录存在链接或特殊文件：$unsafe"; return 1; }
    elif [[ "$1" != restore_files || -e "$PROJECT_DIR/config" ]]; then
        return 1
    fi
    require_docker || return 1
    original_id="$(managed_container_id)" || return 1
    if [[ -f "$PROJECT_DIR/compose.yml" && ( "${fresh_clone:-no}" != yes || -n "$original_id" ) ]]; then check_service_definition || return 1; fi
    if [[ -n "$original_id" ]]; then
        original="$(timeout --kill-after=3s 15s docker inspect -f '{{.State.Status}}' "$original_id")" || return 1
        original_image="$(timeout --kill-after=3s 15s docker inspect -f '{{.Image}}' "$original_id")" || return 1
        case "$original" in running|exited|created) ;; *) red "容器状态不稳定：$original"; return 1;; esac
        [[ -f "$PROJECT_DIR/compose.yml" ]] || { red "已有容器，但缺少 compose.yml，无法可靠回滚。"$'\n'"  请先恢复原 compose.yml。"; return 1; }
    fi
    original_tag="$(timeout --kill-after=3s 15s docker image ls --no-trunc --format '{{.ID}}' "$IMAGE")" || return 1
    [[ -z "$original_tag" || "$original_tag" =~ ^sha256:[0-9a-f]{64}$ ]] || return 1
    expected_tag="$original_tag"
    local rollback_tag="$original_tag" stopped_original=no
    work="$(mktemp -d "$PROJECT_DIR/.rollback.XXXXXXXX")" || return 1
    finish_change() {
        local status=$? state="" require_stopped=no original_only=no inactive_only=no
        trap - EXIT
        trap '' INT TERM HUP
        if ((status != 0)) && [[ -f "$work/changes.json" || "$runtime_dirty" == yes || "$upgraded" == yes ]]; then
            if [[ "$instance_conflict" == yes ]]; then
                red "容器实例已变化或无法确认，未操作新容器。"$'\n'"  恢复材料  $work"
                exit 1
            fi
            # 重启使用 --pull never。启动时读到的标签仅用于核对当前容器，回滚仍以重启前的快照为准。
            if [[ "$change_action" == restart_runtime ]]; then
                expected_tag="$original_tag"
                tag_touched=no
            fi
            red "操作失败，正在回滚。"
            current_tag="$(timeout --kill-after=3s 15s docker image ls --no-trunc --format '{{.ID}}' "$IMAGE")" || { red "无法查询镜像状态，回滚中止。"$'\n'"  恢复材料  $work"; exit 1; }
            if [[ "$current_tag" != "$expected_tag" ]]; then
                # 补拉后创建失败也可能留下新标签。只恢复本次停下的原实例，不认领或修改标签。
                if [[ "$stopped_original" == yes && "$runtime_dirty" == yes && "$original" == running &&
                      -n "$original_id" && -z "$original_tag" && -z "$expected_tag" &&
                      "$upgraded" == no && "$tag_touched" == no && "$current_tag" =~ ^sha256:[0-9a-f]{64}$ ]]; then
                    original_only=yes
                elif [[ "$runtime_dirty" == yes && "$upgraded" == no && "$tag_touched" == no &&
                        -z "$original_tag" && -z "$expected_tag" && -z "$tracked_id" &&
                        "$current_tag" =~ ^sha256:[0-9a-f]{64}$ && -f "$work/changes.json" &&
                        ( "$change_action" == configure_install || "$change_action" == restore_files ) &&
                        ( "$original" == exited || "$original" == created || "$original" == absent ) ]]; then
                    # 原来未运行，不认领标签。只在实例、镜像与状态不变时恢复这次提交的文件。
                    inactive_only=yes
                else
                    red "镜像标签发生外部变更，无法确认来源，已中止回滚。"$'\n'"  恢复材料  $work"; exit 1
                fi
            fi
            tx_patch verify-rollback || { red "配置已变更或无法核实，本次回滚未停止容器。"$'\n'"  恢复材料  $work"; exit 1; }
            if [[ "$runtime_dirty" == yes ]]; then
                rollback_id="$(managed_container_id)" || { red "无法确认容器归属，回滚中止。"$'\n'"  恢复材料  $work/old"; exit 1; }
                # Compose 失败时可能尚未登记新实例。此时不能凭同名接管另一容器。
                if [[ -n "$rollback_id" && "$rollback_id" != "${tracked_id:-$original_id}" ]]; then
                    red "容器实例已变化，未操作新容器。"$'\n'"  恢复材料  $work"; exit 1
                fi
                if [[ "$inactive_only" == yes ]]; then
                    if [[ "$rollback_id" != "$original_id" ]] ||
                       { [[ -n "$rollback_id" ]] && { [[ -z "$original_image" ]] ||
                         [[ "$(timeout --kill-after=3s 15s docker inspect -f '{{.Image}}' "$rollback_id")" != "$original_image" ]]; }; }; then
                        red "原容器或镜像已变化，未修改镜像标签。"$'\n'"  恢复材料  $work"; exit 1
                    fi
                    if [[ -n "$rollback_id" ]]; then require_stopped=yes; fi
                elif [[ "$original_only" == yes ]]; then
                    # 此路径仅允许 docker start 原 ID，不能进入重建或重新标记镜像的分支。
                    if [[ "$rollback_id" != "$original_id" ]] || ! verify_original_container ||
                       [[ "$(timeout --kill-after=3s 15s docker inspect -f '{{.Image}}' "$original_id")" != "$original_image" ]]; then
                        red "无法确认原容器或镜像，未修改镜像标签。"$'\n'"  恢复材料  $work"; exit 1
                    fi
                    require_stopped=yes
                elif [[ -n "$rollback_id" ]]; then
                    state="$(timeout --kill-after=3s 15s docker inspect -f '{{.State.Status}}' "$rollback_id")" || { red "无法核实容器状态，回滚中止。"$'\n'"  恢复材料  $work"; exit 1; }
                    if [[ "$state" == restarting || ( "$state" == running && ( "$rollback_id" != "$original_id" || "$original" != running || -f "$work/changes.json" ) ) ]]; then
                        timeout --kill-after=10s 90s docker stop "$rollback_id" || { red "无法停止容器，回滚中止。"$'\n'"  恢复材料  $work/old"; exit 1; }
                        require_stopped=yes
                    elif [[ "$state" == exited || "$state" == created ]]; then
                        require_stopped=yes
                    elif [[ "$state" != running ]]; then
                        red "容器状态不稳定，回滚中止。"$'\n'"  恢复材料  $work"; exit 1
                    fi
                fi
            fi
            if [[ "$runtime_dirty" == yes ]]; then
                local confirmed_id
                if ! confirmed_id="$(managed_container_id)" || [[ "$confirmed_id" != "$rollback_id" ]]; then
                    red "回滚期间容器实例已变化或无法确认。"$'\n'"  恢复材料  $work"; exit 1
                fi
                if [[ "$require_stopped" == yes ]]; then
                    if ! state="$(timeout --kill-after=3s 15s docker inspect -f '{{.State.Status}}' "$rollback_id")" ||
                       [[ "$inactive_only" == yes && "$state" != "$original" ]] ||
                       [[ "$state" != exited && ( "$original_only" == yes || "$state" != created ) ]]; then
                        red "无法确认容器已停止，回滚中止。"$'\n'"  恢复材料  $work"; exit 1
                    fi
                fi
            fi
            tx_patch rollback || { red "配置文件回滚失败，请核对上方的冲突或文件错误。"$'\n'"  恢复材料  $work"; exit 1; }
            if [[ "$inactive_only" == yes ]]; then
                # 原实例从未启动或替换。只核对最初的状态，不执行任何容器或标签写操作。
                runtime_dirty=no
                verify_original_container || { red "文件已回滚，但无法确认容器状态。"$'\n'"  恢复材料  $work"; exit 1; }
                yellow "  原配置已恢复，新出现的镜像标签已保留。"
            fi
            # Restore the exact previous runtime image; never re-pull during rollback.
            if [[ "$runtime_dirty" == yes && -n "$original_image" && "$rollback_id" != "$original_id" ]]; then
                current_tag="$(timeout --kill-after=3s 15s docker image ls --no-trunc --format '{{.ID}}' "$IMAGE")" || { red "无法核实镜像标签，回滚中止。"$'\n'"  恢复材料  $work"; exit 1; }
                [[ "$current_tag" == "$expected_tag" ]] || { red "回滚期间镜像标签已变化，未覆盖。"$'\n'"  恢复材料  $work"; exit 1; }
                timeout --kill-after=5s 30s docker image tag "$original_image" "$IMAGE" || rc=1
                expected_tag="$original_image"
                tag_touched=yes
            fi
            if ((rc)); then red "文件或镜像回滚失败，请妥善保留唯一的恢复副本。"$'\n'"  恢复材料  $work/old"; exit 1; fi
            if [[ "$runtime_dirty" == yes ]]; then
                case "$original" in
                    running)
                        if [[ "$rollback_id" == "$original_id" ]]; then
                            timeout --kill-after=10s 90s docker start "$original_id" && wait_container_stable "$original_image" || rc=1
                        else
                            compose up -d --no-deps --force-recreate --pull never "$SERVICE" && wait_container_stable "$original_image" || rc=1
                            yellow "  原容器已被替换，已尝试按现有配置和原镜像恢复。"$'\n'"  容器状态可能有变化，请重新核对。"
                        fi ;;
                    exited|created)
                        if [[ "$rollback_id" != "$original_id" ]]; then
                            compose create --force-recreate --pull never "$SERVICE" || rc=1
                            yellow "已尝试恢复容器的停止状态，容器 ID 可能已改变。"
                        fi ;;
                    absent)
                        # 始终按已核实的 ID 删除，不能按名称重新选取另一实例。
                        if [[ -n "$rollback_id" ]]; then timeout --kill-after=5s 90s docker rm -f "$rollback_id" || rc=1; fi
                        confirmed_id="$(managed_container_id)" && [[ -z "$confirmed_id" ]] || rc=1 ;;
                esac
                if [[ -n "$original_image" && "$original" != absent ]]; then
                    rollback_id="$(managed_container_id)" || rc=1
                    # 直接沿用原实例时须核对原 ID。仅实际重建容器时允许 ID 改变。
                    if [[ "$confirmed_id" == "$original_id" && "$rollback_id" != "$original_id" ]]; then rc=1; fi
                    [[ -n "$rollback_id" && "$(timeout --kill-after=3s 15s docker inspect -f '{{.Image}}' "$rollback_id")" == "$original_image" ]] || rc=1
                    if [[ "$original" == exited || "$original" == created ]]; then
                        if [[ -z "$rollback_id" ]] ||
                           ! state="$(timeout --kill-after=3s 15s docker inspect -f '{{.State.Status}}' "$rollback_id")" ||
                           [[ "$state" != exited && "$state" != created ]]; then
                            red "无法确认容器已恢复到原来的停止状态。"$'\n'"  恢复材料  $work"; rc=1
                        fi
                    fi
                fi
            fi
            if [[ "$upgraded" == yes || "$tag_touched" == yes ]]; then
                current_tag="$(timeout --kill-after=3s 15s docker image ls --no-trunc --format '{{.ID}}' "$IMAGE")" || rc=1
                if ((rc==0)) && [[ "$current_tag" != "$rollback_tag" ]]; then
                    [[ "$current_tag" == "$expected_tag" ]] || { red "恢复期间镜像标签已变化，未覆盖。"$'\n'"  恢复材料  $work"; exit 1; }
                    if [[ -n "$rollback_tag" ]]; then timeout --kill-after=5s 30s docker image tag "$rollback_tag" "$IMAGE" || rc=1
                    elif [[ -n "$current_tag" ]]; then timeout --kill-after=5s 30s docker image rm "$IMAGE" || rc=1; fi
                fi
            fi
            if [[ "$original_only" == yes && "$rc" == 0 ]]; then
                yellow "  原配置和原容器已恢复，新出现的镜像标签已保留。"
            fi
            if ((rc)); then
                red "如有配置变更，文件已回滚。容器或镜像标签未能恢复。"$'\n'"  请检查 Docker，核对快照后手动恢复。"$'\n'"  恢复材料  $work/old"
                exit 1
            fi
        fi
        rm -rf -- "$work"
        exit "$status"
    }
    trap finish_change EXIT
    trap 'exit 130' INT TERM HUP
    mkdir "$work/old" || exit 1
    case "$1" in
        configure_install|restore_files|change_dns)
            for item in "${files[@]}"; do
                if [[ -e "$PROJECT_DIR/$item" ]]; then cp -a "$PROJECT_DIR/$item" "$work/old/" || exit 1; fi
            done ;;
    esac
    "$@" || exit 1
    exit 0
)

# 创建成功后先登记受管实例，再按 ID 启动。创建本身失败时仍不接管未知实例。
prepare_and_start() {
    local recreate="$1" pull_policy="${2:-}" id actual result=0
    local -a args=(up --no-start --no-deps)
    if [[ "$recreate" == yes ]]; then args+=(--force-recreate); fi
    if [[ -n "$expected_tag" || "$pull_policy" == never ]]; then args+=(--pull never); fi
    compose "${args[@]}" "$SERVICE" || result=$?
    # 创建失败时保留原快照，不能把其间出现的同名标签记为本次拉取。
    ((result==0)) || return "$result"
    local observed="$expected_tag"
    if [[ -z "$observed" ]]; then
        observed="$(timeout --kill-after=3s 15s docker image ls --no-trunc --format '{{.ID}}' "$IMAGE")" || return 1
    fi
    id="$(managed_container_id)" && [[ -n "$id" ]] || return 1
    if [[ "$recreate" == yes && "$id" == "$original_id" ]]; then
        red "容器未重新创建，无法确认配置已应用。"; return 1
    fi
    if [[ -n "$observed" ]]; then
        actual="$(timeout --kill-after=2s 8s docker inspect -f '{{.Image}}' "$id")" || return 1
        [[ "$actual" == "$observed" ]] || { red "运行容器与预期镜像 ID 不符。"; return 1; }
        if [[ -z "$expected_tag" ]]; then
            # 镜像匹配只能证明容器使用了该镜像。若回滚需临时改标签，结束时还原观察值。
            expected_tag="$observed"
            rollback_tag="$observed"
        fi
    fi
    tracked_id="$id"
    timeout --kill-after=10s 180s docker start "$tracked_id"
}

apply_container() {
    check_compose_mounts || return 1
    verify_original_container || return 1
    tracked_id=""
    runtime_dirty=yes
    prepare_and_start yes || return 1
    wait_container_stable || return 1
    [[ -z "$original_id" || "$tracked_id" != "$original_id" ]] || { red "容器未重新创建，无法确认配置已应用。"; return 1; }
}

wait_container_stable() {
    # 允许启动时短暂重启，要求连续四次观测正常且重启次数不再增长。
    local state previous="" stable=0 attempt id deadline=$((SECONDS+120))
    id="$(managed_container_id)" || return 1
    [[ -n "$id" ]] || return 1
    # 无参数时校验本次应用的容器。回滚传入原镜像，允许按原参数重建。
    if (($#==0)); then
        if [[ -n "$tracked_id" && "$tracked_id" != "$id" ]]; then
            instance_conflict=yes
            red "容器实例在核验期间发生变化"; return 1
        fi
        tracked_id="$id"
    fi
    local wanted="${1:-${expected_tag:-}}" actual
    if [[ -n "$wanted" ]]; then
        actual="$(timeout --kill-after=2s 8s docker inspect -f '{{.Image}}' "$id")" || return 1
        [[ "$actual" == "$wanted" ]] || { red "运行容器与预期镜像 ID 不符。"; return 1; }
    fi
    for ((attempt=0; attempt<45 && SECONDS<deadline; attempt++)); do
        state="$(timeout --kill-after=2s 8s docker inspect -f '{{.State.Status}}:{{.RestartCount}}:{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id" 2>/dev/null)" || state=""
        if [[ "$state" =~ ^running:[0-9]+:(none|healthy)$ ]]; then
            if [[ "$state" == "$previous" ]]; then stable=$((stable+1)); else stable=1; fi
            if ((stable>=4)); then
                local confirmed_id
                confirmed_id="$(managed_container_id)" || { red "无法核实容器归属"; return 1; }
                if [[ "$confirmed_id" != "$id" ]]; then
                    instance_conflict=yes
                    red "容器实例在核验期间发生变化"; return 1
                fi
                [[ "$state" != *:none ]] || yellow "  容器进程已稳定。未配置 Healthcheck，尚未验证节点流量。"
                return 0
            fi
        else
            stable=0
        fi
        previous="$state"
        sleep 1
    done
    red "容器未稳定运行，最后状态为 ${state:-无法读取}"$'\n'"  未配置 Healthcheck 时，仅检查容器进程状态。"
    return 1
}

# 只认脚本开头的解释器和标题，不在无关程序的正文中查找标记。
is_manager_script() {
    local first line file="$1" parent owner mode
    # 用户用 ln -sfn 安装的管理入口只做身份核验。卸载始终只移除入口。
    if [[ "$file" == "$MANAGER_BIN" && -L "$file" ]]; then
        [[ "$(stat -c '%u' -- "$file")" == 0 ]] || return 1
        file="$(readlink -e -- "$file")" || return 1
        parent="${file%/*}"
        while [[ -n "$parent" ]]; do
            read -r owner mode < <(stat -c '%u %a' -- "$parent") || return 1
            [[ "$owner" == 0 && "$mode" =~ ^[0-7]{3,4}$ ]] && (( (8#$mode & 0022) == 0 )) || return 1
            parent="${parent%/*}"
        done
    fi
    safe_regular "$file" || return 1
    {
        IFS= read -r first || return 1
        if [[ -z "$first" ]]; then IFS= read -r first || return 1; fi
        IFS= read -r line || return 1
    } < "$file" || return 1
    [[ "$first" == '#!/usr/bin/env bash' || "$first" == '#!/bin/bash' ]] || return 1
    case "$line" in
        '# Xboard-Node 5.0 安装与管理脚本'|'# Xboard-Node 4.5 安装与管理脚本'|'# Xboard-Node 4.4 安装与管理脚本'|'# Xboard-Node 4.3 安装与管理脚本'|'# Xboard-Node 4.2 安装与管理脚本'|'# Xboard-Node 4.1 安装与管理脚本'|'# Xboard-Node 4.0 安装与管理脚本'|'# Xboard-Node 3.0.1 安装与管理脚本'|\
        '# Xboard-Node 3.0 安装与管理脚本'|'# Xboard-Node 2.1 安装与管理脚本'|'# Xboard-Node 安装与管理脚本')
            grep -Fqx 'MANAGER_BIN="/usr/local/bin/xbnode"' "$file" ;;
        *) return 1 ;;
    esac
}

install_manager_command() {
    local command_before config_before installed_command
    command_before="$(managed_paths_stamp "$MANAGER_BIN")" || return 1
    config_before="$(managed_paths_stamp "$MANAGER_CONFIG")" || return 1
    check_manager_config_file "$MANAGER_CONFIG" || return 1
    if [[ -e "$MANAGER_BIN" || -L "$MANAGER_BIN" ]]; then
        is_manager_script "$MANAGER_BIN" || { red "管理命令路径存在无法识别的文件，已保留。"; return 1; }
    fi
    if [[ ! "$SELF_PATH" -ef "$MANAGER_BIN" ]]; then
        [[ -f "$SELF_PATH" ]] || {
            red "无法定位当前脚本文件：$SELF_PATH"
            return 1
        }
        local draft
        draft="$(mktemp "${MANAGER_BIN}.new.XXXXXXXX")" || return 1
        if ! install -m 755 "$SELF_PATH" "$draft" || ! bash -n "$draft"; then rm -f -- "$draft"; return 1; fi
        local previous
        previous="$(mktemp -d /run/xb-manager.XXXXXXXX)" || { rm -f -- "$draft"; return 1; }
        if [[ -f "$MANAGER_BIN" ]]; then cp -a -- "$MANAGER_BIN" "$previous/old" || { rm -rf -- "$previous"; rm -f -- "$draft"; return 1; }; fi
        if ! paths_unchanged "$command_before" "$MANAGER_BIN" ||
           ! mv -fT -- "$draft" "$MANAGER_BIN"; then rm -rf -- "$previous"; rm -f -- "$draft"; return 1; fi
        installed_command="$(managed_paths_stamp "$MANAGER_BIN")" || { red "无法确认管理命令是否安装成功。"$'\n'"  恢复材料  $previous"; return 1; }
        if ! save_manager_config "$config_before"; then
            if ! paths_unchanged "$installed_command" "$MANAGER_BIN" || ! safe_regular "$MANAGER_BIN" ||
               ! cmp -s -- "$SELF_PATH" "$MANAGER_BIN"; then
                red "无法核实刚安装的管理命令。"$'\n'"  恢复材料  $previous"; return 1
            fi
            if [[ -f "$previous/old" || -L "$previous/old" ]]; then
                if ! cp -a -- "$previous/old" "$draft" || ! paths_unchanged "$installed_command" "$MANAGER_BIN" ||
                   ! mv -fT -- "$draft" "$MANAGER_BIN"; then
                    rm -f -- "$draft"; red "原管理命令恢复失败。"$'\n'"  恢复材料  $previous"; return 1
                fi
            else rm -f -- "$MANAGER_BIN" || { red "新安装的管理命令清理失败。"$'\n'"  恢复材料  $previous"; return 1; }; fi
            rm -rf -- "$previous"; return 1
        fi
        rm -rf -- "$previous"
    else
        [[ -x "$SELF_PATH" ]] || chmod u+x "$SELF_PATH" || return 1
        save_manager_config "$config_before" || return 1
    fi
    green "  管理命令安装成功。"
    ui_field "打开菜单" "xbnode" "1;36"
}

# -------------------- 生成 Compose 文件 --------------------
write_compose_file() (
    local use_custom_dns="${1:-no}"
    local tmp
    tmp="$(mktemp "$PROJECT_DIR/.compose.XXXXXXXX")" || return 1
    trap 'rm -f -- "$tmp"' EXIT
    {
        cat <<'YAML' || return 1
services:
  xboard-node:
    image: ghcr.io/cedar2025/xboard-node:latest
    container_name: xboard-node
    network_mode: host
    restart: unless-stopped
    volumes:
      - ./config:/etc/xboard-node
YAML
        if [[ "$use_custom_dns" == "yes" ]]; then
            echo '      - ./config/unlock-resolv.conf:/etc/resolv.conf:ro' || return 1
        else
            echo '      - /etc/resolv.conf:/etc/resolv.conf:ro' || return 1
        fi
        cat <<'YAML' || return 1
    command: ["-c", "/etc/xboard-node/config.yml"]
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
YAML
    } > "$tmp" || return 1
    chmod 644 "$tmp" || return 1
    mv -fT -- "$tmp" "$PROJECT_DIR/compose.yml" || return 1
    case "$use_custom_dns" in
        yes) green "  已生成 compose.yml，配置为使用自定义 DNS。" ;;
        no) green "  已生成 compose.yml，配置为使用宿主机的 /etc/resolv.conf。" ;;
    esac
)

# 只有包含有效内核与至少一个节点的配置才视为已初始化。
# 空文件、空对象、空实例及仓库模板均视为尚未配置；非空但结构损坏则单独报错。
config_state() {
    local config_result=0
    python3 -I - "${1:-$PROJECT_DIR/config/config.yml}" <<'PY_CONFIG_STATE' || config_result=$?
import json, pathlib, sys, urllib.parse
def unique_pairs(pairs):
    result={}
    for key,value in pairs:
        if key in result: raise ValueError("重复配置字段："+key)
        result[key]=value
    return result
def finite_float(value):
    import math
    n=float(value)
    if not math.isfinite(n): raise ValueError("非有限 JSON 数值")
    return n
def invalid_constant(value):
    raise ValueError("无效数值："+value)
p=pathlib.Path(sys.argv[1])
if p.is_symlink() or (p.exists() and not p.is_file()):
    print("配置路径不是普通文件。", file=sys.stderr)
    raise SystemExit(2)
if not p.exists() or p.stat().st_size == 0:
    raise SystemExit(10)
try:
    raw=p.read_text(encoding="utf-8")
except Exception as exc:
    print("无法读取 config.yml："+str(exc), file=sys.stderr)
    raise SystemExit(2)
try:
    data=json.loads(raw,object_pairs_hook=unique_pairs,parse_constant=invalid_constant,parse_float=finite_float)
except json.JSONDecodeError:
    # 无 YAML 库时也能识别 compose 分支的默认文件。逐行严格匹配，
    # 仅跳过空行和整行注释，不忽略缩进、额外字段或修改过的凭据。
    lines=[s.rstrip(" \t") for s in raw.split("\n") if s.strip(" \t") and not s.lstrip(" \t").startswith("#")]
    if not lines or lines == [
        'panel:', '  url: "https://panel.example.com"', '  token: "your-server-token"', '  node_id: 1',
        'kernel:', '  type: "singbox"', '  config_dir: "/etc/xboard-node"', '  log_level: "warn"',
        'cert:', '  cert_mode: "none"', 'log:', '  level: "info"', '  output: "stdout"',
    ]:
        raise SystemExit(10)
    try:
        import yaml
        class UniqueLoader(yaml.SafeLoader): pass
        def mapping(loader,node,deep=False):
            loader.flatten_mapping(node)
            result={}
            for key_node,value_node in node.value:
                key=loader.construct_object(key_node,deep=deep)
                if key in result: raise ValueError("重复 YAML 字段："+str(key))
                result[key]=loader.construct_object(value_node,deep=deep)
            return result
        UniqueLoader.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG,mapping)
        data=yaml.load(raw,Loader=UniqueLoader)
    except ImportError:
        try:
            from ruamel.yaml import YAML
            data=YAML(typ="safe").load(raw)
        except ImportError:
            print("无法识别现有 YAML：请安装 python3-yaml 或 python3-ruamel.yaml。", file=sys.stderr)
            raise SystemExit(2)
        except Exception as exc:
            print("YAML 配置解析失败："+type(exc).__name__, file=sys.stderr)
            raise SystemExit(2)
    except Exception as exc:
        print("配置文件解析失败："+type(exc).__name__, file=sys.stderr)
        raise SystemExit(2)
except ValueError as exc:
    print("配置格式错误："+str(exc),file=sys.stderr); raise SystemExit(2)

# 官方 compose 分支的 config/config.yml 模板会填入看似有效的 node_id=1、
# kernel.type=singbox，但 panel URL/token 仍是占位值，不能据此认定已初始化。
try: json.dumps(data,allow_nan=False)
except (TypeError,ValueError,RecursionError):
    print("配置中含非有限数值、循环引用或无效 YAML 类型。",file=sys.stderr)
    raise SystemExit(2)
if data is None or data == {}:
    raise SystemExit(10)
if not isinstance(data, dict):
    print("config.yml 顶层结构不是对象。", file=sys.stderr)
    raise SystemExit(2)

PLACEHOLDER_TOKENS={
    "token", "your-token", "your-api-key", "your-server-token",
    "replace-with-token", "replace_with_token", "replace-with-api-key",
    "replace_with_api_key", "api-key-1", "machine-token-2", "changeme",
    "change-me", "your_xboard_server_token", "your-xboard-server-token",
}
PLACEHOLDER_HOSTS={"example.com", "example.net", "example.org", "example.invalid"}

def is_placeholder_host(host):
    host=(host or "").lower().rstrip(".")
    return host in PLACEHOLDER_HOSTS or any(host.endswith("."+d) for d in PLACEHOLDER_HOSTS)

def classify_panel(panel):
    if panel is None: return 1
    if not isinstance(panel, dict): return 2
    if any(v is not None and not isinstance(v,str) for v in (panel.get("url"),panel.get("token"))): return 2
    url=(panel.get("url") or "").strip()
    if panel.get("url") and url!=panel["url"]: return 2
    token=(panel.get("token") or "").strip()
    env=panel.get("token_env") if panel.get("token_env") is not None else ""
    if not isinstance(env,str): return 2
    if not token and panel.get("token"): return 2
    if not token and env: token=env.strip()
    # 未填写凭据，或仍使用官方示例域名/Token：尚未初始化。
    if not url and not token:
        return 1
    if not url or not token:
        return 2
    try:
        parsed=urllib.parse.urlsplit(url)
        host=parsed.hostname or ""
        valid_url=parsed.scheme.lower() in ("http", "https") and bool(host) and not parsed.netloc.endswith(":") and chr(92) not in url and not (parsed.username is not None or parsed.password is not None or "?" in url or "#" in url or any(c.isspace() or ord(c)<32 or ord(c)==127 for c in url)) and (parsed.port is None or 1<=parsed.port<=65535)
    except Exception:
        valid_url=False
        host=""
    token_norm=token.strip().lower()
    token_placeholder=(token_norm in PLACEHOLDER_TOKENS or
        token_norm.startswith(("replace_with_", "replace-with-", "your_", "your-")) or
        token_norm in {"<token>", "<your-token>", "xxxxxxxx", "xxxx"})
    if not valid_url: return 2
    if is_placeholder_host(host) and token_placeholder: return 1
    if is_placeholder_host(host) or token_placeholder: return 2
    return 0

def positive_id(value):
    return type(value) is int and 0 < value <= 9223372036854775807

# Go 将秒转换成有符号 64 位纳秒。0 继续交由后端继承或采用默认值。
MAX_TIMER_SECONDS=(2**63-1)//1_000_000_000
def classify_instance(obj, parent=None):
    if not isinstance(obj, dict): return 2
    parent=parent or {}
    for layer in (obj,parent):
        for group,strings,numbers in (
            ("log",("level","output"),()),
            ("runtime",("gomemlimit",),("gogc",)),
            ("ws",(),("status_interval","handshake_timeout","backoff_initial","backoff_max","discovery_interval")),
            ("node",(),("track_interval","device_report_interval")),
        ):
            values=layer.get(group)
            if values is None: continue
            if not isinstance(values,dict): return 2
            if any(values.get(f) is not None and not isinstance(values[f],str) for f in strings): return 2
            for f in numbers:
                v=values.get(f)
                if v is not None and (type(v) is not int or not -(2**63)<=v<2**63): return 2
                if f in ("track_interval","device_report_interval","status_interval","discovery_interval"):
                    if v is not None and not 0<=v<=MAX_TIMER_SECONDS: return 2
        if layer.get("health_port") is not None and (type(layer["health_port"]) is not int or not 0<=layer["health_port"]<=65535): return 2
        intervals=layer.get("node")
        if intervals is not None:
            if not isinstance(intervals,dict): return 2
            for key in ("push_interval","pull_interval"):
                if key in intervals and (type(intervals[key]) is not int or not 0<=intervals[key]<=MAX_TIMER_SECONDS): return 2
    root_kernel=parent.get("kernel") if parent.get("kernel") is not None else {}
    kernel=obj.get("kernel")
    if kernel is None: kernel={}
    if not isinstance(kernel,dict) or not isinstance(root_kernel,dict): return 2
    for k in (kernel,root_kernel):
        for field in ("type","config_dir","geo_data_dir","log_level","custom_config"):
            if field in k and k[field] is not None and not isinstance(k[field],str): return 2
        for field in ("custom_outbound","custom_route"):
            if field in k and k[field] is not None and (not isinstance(k[field],list) or any(not isinstance(v,dict) for v in k[field])): return 2
    kind=kernel.get("type") or root_kernel.get("type") or "singbox"
    if kind not in ("singbox","xray"): return 2
    parent_panel=parent.get("panel") if parent.get("panel") is not None else {}
    panel=obj.get("panel")
    if panel is None: panel={}
    if not isinstance(panel,dict) or not isinstance(parent_panel,dict): return 2
    # 后端不会继承顶层 panel。
    if any(k in panel and panel[k] is not None and not isinstance(panel[k],str) for k in ("url","token","token_env")): return 2
    if "node_id" in panel and (type(panel["node_id"]) is not int or not 0<=panel["node_id"]<=9223372036854775807): return 2
    if "node_type" in panel and not isinstance(panel["node_type"],str): return 2
    def cert_ok(c):
        if c is None: return True
        if not isinstance(c,dict): return False
        for f in ("domain","email","cert_file","key_file","cert_dir","cert_mode","dns_provider","cert_content","key_content"):
            if f in c and c[f] is not None and not isinstance(c[f],str): return False
        if "auto_tls" in c and type(c["auto_tls"]) is not bool: return False
        if "http_port" in c and (type(c["http_port"]) is not int or not 0<=c["http_port"]<=65535): return False
        if "dns_env" in c and c["dns_env"] is not None and (not isinstance(c["dns_env"],dict) or any(not isinstance(v,str) for v in c["dns_env"].values())): return False
        if c.get("cert_mode") and c["cert_mode"].strip().lower() not in {"none","self","dns","file","content","http"}: return False
        if c.get("mode") and not c.get("cert_mode"): return False
        if c.get("auto_tls") and not c.get("domain") and not (isinstance(parent.get("cert"),dict) and parent["cert"].get("domain")): return False
        return True
    if not cert_ok(obj.get("cert")) or not cert_ok(parent.get("cert")): return 2
    state=classify_panel(panel)
    nodes=obj.get("nodes")
    machine=obj.get("machine")
    standalone=obj.get("standalone")
    if standalone is not None:
        # 本脚本不负责创建 standalone 配置，但不能覆盖已有后端配置。
        return 2
    if nodes is not None and not isinstance(nodes,list): return 2
    if machine is not None:
        if not isinstance(machine,dict) or not positive_id(machine.get("machine_id")) or nodes: return 2
        state=classify_panel({"url":panel.get("url"),"token":machine.get("token"),"token_env":machine.get("token_env")})
        return 0 if state==0 else 2
    if nodes:
        if any(not isinstance(n,dict) or not positive_id(n.get("node_id")) for n in nodes): return 2
        for n in nodes:
            if "node_type" in n and not isinstance(n["node_type"],str): return 2
            override=n.get("kernel")
            if override is not None and (not isinstance(override,dict) or any(v is not None and not isinstance(v,str) for key,v in override.items() if key in ("config_dir","geo_data_dir","custom_config","log_level"))): return 2
            if not cert_ok(n.get("cert")): return 2
        ids=[n["node_id"] for n in nodes]
        if len(set(ids))!=len(ids): return 2
    if state==0:
        return 0 if nodes or positive_id(panel.get("node_id")) else 2
    if state==2: return 2
    # 示例凭据本身不足以证明整份文件可替换。只放行已知的默认字段和值。
    if set(obj)-{"panel","kernel","cert","log","nodes","instances"}: return 2
    if nodes or obj.get("instances"): return 2
    if set(panel)-{"url","token","node_id"}: return 2
    if panel.get("node_id") not in (None,0,1): return 2
    if panel.get("url") or panel.get("token"):
        if (panel.get("url") or "").rstrip("/")!="https://panel.example.com": return 2
        if (panel.get("token") or "").lower() not in PLACEHOLDER_TOKENS: return 2
    elif panel.get("node_id"): return 2
    defaults={"type":"singbox","config_dir":"/etc/xboard-node","log_level":"warn"}
    if any(k not in defaults or v!=defaults[k] for k,v in kernel.items()): return 2
    if obj.get("cert",{}) not in ({},{"cert_mode":"none"}): return 2
    log=obj.get("log",{})
    if not isinstance(log,dict) or any({"level":"info","output":"stdout"}.get(k)!=v or k not in ("level","output") for k,v in log.items()): return 2
    return 1

instances=data.get("instances")
if instances is not None and not isinstance(instances,list): raise SystemExit(2)
if instances:
    states=[classify_instance(item,data) for item in instances]
    if all(state==0 for state in states):
        import posixpath
        bindings=set()
        ports=set()
        folders=set()
        for inst in instances:
            parsed=urllib.parse.urlsplit(inst["panel"]["url"])
            machine=inst.get("machine")
            targets=[machine["machine_id"]] if machine else [n["node_id"] for n in inst.get("nodes") or []] or [inst["panel"]["node_id"]]
            for target in targets:
                key=(parsed.scheme,parsed.netloc.lower(),parsed.path.rstrip("/"),bool(machine),target)
                if key in bindings:
                    print("存在重复的面板与节点绑定。",file=sys.stderr)
                    raise SystemExit(2)
                bindings.add(key)
            port=inst.get("health_port")
            directory=(inst.get("kernel") or {}).get("config_dir")
            if port:
                if port in ports:
                    print("多个实例共用 health_port。",file=sys.stderr)
                    raise SystemExit(2)
                ports.add(port)
            if directory:
                folder=posixpath.normpath(posixpath.join("/etc/xboard-node",directory))
                if folder in folders:
                    print("多个实例共用 config_dir。",file=sys.stderr)
                    raise SystemExit(2)
                folders.add(folder)
        raise SystemExit(0)
    # 非空实例列表可能包含用户的其他设置，不能自动覆盖。
    print("instances 中存在未完成或异常的配置项。",file=sys.stderr)
    raise SystemExit(2)
if not any(k in data for k in ("panel","kernel","nodes")):
    raise SystemExit(10 if set(data)=={"instances"} and instances==[] else 2)
state=classify_instance(data)
raise SystemExit(10 if state==1 else state)
PY_CONFIG_STATE
    case "$config_result" in
        0) return 0 ;;
        10) return 1 ;;
        *) return 2 ;;
    esac
}

# -------------------- 安装项目 --------------------
clone_project_checked() (
    require_tools git || return 1
    local draft original_dir=absent current_dir
    if [[ -d "$PROJECT_DIR" ]]; then original_dir="$(stat -c '%d:%i' -- "$PROJECT_DIR")" || return 1; fi
    draft="$(mktemp -d "$(dirname -- "$PROJECT_DIR")/.xb-clone.XXXXXXXX")" || return 1
    trap 'rm -rf -- "$draft"' EXIT
    timeout --kill-after=15s 300s git clone -b "$REPO_BRANCH" --depth 1 "$REPO_URL" "$draft" || return 1
    [[ ! -L "$draft/config" && -d "$draft/config" && ! -L "$draft/compose.yml" ]] || { red "下载的项目含异常目录或链接。"; return 1; }
    [[ ! -L "$draft/config/config.yml" && ! -L "$draft/config/config.yml.example" ]] || return 1
    [[ -f "$draft/config/config.yml.example" || -f "$draft/config/config.yml" ]] || return 1
    validate_project_path || return 1
    if [[ "$original_dir" == absent ]]; then
        mv -nT -- "$draft" "$PROJECT_DIR" && [[ ! -d "$draft" ]] || return 1
    else
        current_dir="$(stat -c '%d:%i' -- "$PROJECT_DIR")" || return 1
        [[ "$current_dir" == "$original_dir" ]] || { red "下载期间项目目录已变化。"; return 1; }
        # 同一父目录内原子替换空目录。操作失败仍保留原目录。
        mv -T -- "$draft" "$PROJECT_DIR"
    fi
)

install_project() {
    check_dependencies || return 1
    validate_project_path || return 1
    echo
    ui_heading "Xboard-Node 安装 / 初始化"
    ui_field "项目目录" "$PROJECT_DIR"
    [[ ! -L "$PROJECT_DIR/.git" ]] || { red "项目的 .git 是符号链接，无法核实仓库来源。"; return 1; }
    check_managed_paths config compose.yml config/config.yml config/config.yml.example || return 1
    if [[ -d "$PROJECT_DIR/.git" ]]; then
        require_tools git || return 1
        local origin
        origin="$(cd "$PROJECT_DIR" && git config --get remote.origin.url)" || origin="$(git -C "$PROJECT_DIR" remote get-url origin)" || return 1
        origin="${origin,,}"
        [[ "${origin%.git}" == "${REPO_URL%.git}" ]] || { red "当前 Git 仓库的 origin 与预期的 Xboard-Node 仓库不符。"; return 1; }
        blue "  保留现有 Git 仓库，不自动拉取更新。"
    elif [[ -d "$PROJECT_DIR" ]]; then
        local first_entry
        first_entry="$(find "$PROJECT_DIR" -mindepth 1 -maxdepth 1 -print -quit)" || return 1
        if [[ -z "$first_entry" ]]; then
            clone_project_checked || return 1
            fresh_clone=yes
        elif [[ -f "$PROJECT_DIR/config/config.yml" ]] && config_state "$PROJECT_DIR/config/config.yml"; then
            blue "  检测到已有节点配置，保留当前项目目录。"
        elif [[ -d "$PROJECT_DIR/backup" && ! -L "$PROJECT_DIR/backup" ]] &&
             first_entry="$(find "$PROJECT_DIR" -mindepth 1 -maxdepth 1 ! -name backup ! \( -name config -type d -empty \) -print -quit)" &&
             [[ -z "$first_entry" ]]; then
            # 取消初始化后可能只留下空的 config 目录。
            blue "  已保留手动备份目录。"
        else
            red "现有目录无法识别为节点项目，已保留所有文件。"; return 1
        fi
    else
        mkdir -p "$(dirname "$PROJECT_DIR")" || return 1
        clone_project_checked || return 1
        fresh_clone=yes
    fi
    # 既有仓库已核验来源。配置和示例均丢失时由原向导重建。
    # 首次克隆仍在 clone_project_checked 中验证仓库结构。
    mkdir -p "$PROJECT_DIR/config" || return 1
}

install_flow() { xb_locked _install_flow "$@"; }
_install_flow() {
    local fresh_clone=no
    install_project || return 1
    transaction configure_install "$1"
}

configure_install() {
    local regen=no config_choice
    local config_rc=0
    config_state "$work/old/config/config.yml" || config_rc=$?
    case "$config_rc" in
        0)
            echo
            ui_heading "检测到有效的节点配置"
            ui_item 1 "保留现有配置，检查挂载并重建容器"
            ui_item 2 "重新生成节点配置并重建容器"
            echo
            read -r -p "  请选择配置处理方式 [1]： " config_choice || return 1
            config_choice="${config_choice:-1}"
            case "$config_choice" in
                1) regen=no ;;
                2) regen=yes ;;
                *) red "无效选择，请输入 1 或 2。"; return 1 ;;
            esac
            ;;
        1)
            blue "  节点尚未初始化，将进入配置向导。"
            regen=yes
            ;;
        *)
            red "config.yml 不完整或格式异常，初始化已停止，原配置保留。"
            red "请先检查 config.yml。如需重新初始化，请先备份并移走原文件。"
            return 1
            ;;
    esac

    local stage="$work/staged" plan
    tx_stage "$stage" || return 1
    if ((config_rc==0)); then
        ( PROJECT_DIR="$stage"; xb_prepare_import ) || return 1
    fi
    if [[ "$regen" == no ]]; then
        ( PROJECT_DIR="$stage"; check_compose_mounts ) || return 1
        blue "  保留现有节点配置。"
    else
        ( PROJECT_DIR="$stage"; generate_config "$config_rc" ) || return 1
    fi
    local -a items=(compose.yml config)
    if xb_root_mount "$work/old"; then items+=(sing_origin.json); fi
    plan="$(tx_patch plan "$stage" "${items[@]}")" || return 1
    case "$plan" in
        changed)
            tx_stop_original || return 1
            tx_patch commit "$stage" "${items[@]}" || return 1 ;;
        unchanged) ;;
        *) return 1 ;;
    esac

    echo
    ui_heading "配置已就绪，正在重建并启动容器"
    ui_field "配置文件" "$PROJECT_DIR/config/config.yml"
    ui_field "运行方式" "Docker Compose"
    # 初始化成功即应用配置并启动容器，不再二次询问；失败时由外层事务回滚。
    apply_container || return 1
    green "  Xboard-Node 已启动，容器运行状态检查通过。"

    install_manager_command || return 1
}
dns_value() {
    check_managed_paths config compose.yml config/config.yml config/sing_origin.json config/xray_origin.json config/unlock-resolv.conf || return 1
    if [[ "$1" != repair ]] && xb_root_mount "$PROJECT_DIR"; then
        safe_regular "$PROJECT_DIR/sing_origin.json" || return 1
        python3 -I - "$PROJECT_DIR/sing_origin.json" <<'PY_XB_OLD_IP'
import json,ipaddress,sys
try:
    with open(sys.argv[1],encoding='utf-8-sig') as source: entries=json.load(source)["dns"]["servers"]
    item,=[s for s in entries if isinstance(s,dict) and s.get("tag")=="unlock-dns"]
    print(ipaddress.ip_address(item.get("server",item.get("address"))))
except (ValueError,TypeError,KeyError,OSError): sys.exit("无法识别现有 DNS 地址。")
PY_XB_OLD_IP
        return $?
    fi
    python3 -I - "$PROJECT_DIR" "$1" <<'DNSREAD'
import ipaddress,json,pathlib,sys
def unique_dns_fields(pairs):
    fields=dict(pairs)
    if len(fields)!=len(pairs): raise SystemExit("DNS 相关 JSON 存在重复字段，请先核对文件。")
    return fields
def read_config(path):
    raw=path.read_text()
    try: return json.loads(raw,object_pairs_hook=unique_dns_fields)
    except ValueError:
        try:
            import yaml
            return yaml.safe_load(raw)
        except ImportError:
            try:
                from ruamel.yaml import YAML
                return YAML(typ="safe").load(raw)
            except ImportError: sys.exit("手写 YAML 请安装 python3-yaml 或 python3-ruamel.yaml。脚本生成的 JSON 无需此依赖。")
            except Exception: sys.exit("YAML 解析失败，原文件未改动。")
        except Exception: sys.exit("配置格式错误，请检查 JSON 或 YAML。")
root=pathlib.Path(sys.argv[1])
base=root/"config"
repair=sys.argv[2]=="repair"
def parse(value):
    if not isinstance(value,str) or "%" in value: raise ValueError
    return str(ipaddress.ip_address(value.strip()))
def read_native(path):
    data=json.loads(path.read_text(),object_pairs_hook=unique_dns_fields)
    servers=data["dns"]["servers"]
    if not isinstance(servers,list) or not servers: raise ValueError
    if path.name=="sing_origin.json":
        matches=[s for s in servers if isinstance(s,dict) and s.get("tag")=="unlock-dns"]
        if len(matches)!=1 or data["dns"].get("final","unlock-dns")!="unlock-dns": raise ValueError
        item=matches[0]
        if item.get("type","udp")!="udp" or item.get("server_port",53)!=53: raise ValueError
        return parse(item.get("server",item.get("address")))
    if len(servers)!=1: raise ValueError
    return parse(servers[0])
errors=(OSError,KeyError,IndexError,ValueError,TypeError,AttributeError)
names={"singbox":"sing_origin.json","xray":"xray_origin.json"}
refs=[]
labels=[]
def conflict(reason):
    detail="\n  ".join(labels)
    print(reason+("\n  "+detail if detail else ""),file=sys.stderr)
    if repair: sys.exit("未重建挂载，请先检查上述 DNS 配置。")
    sys.exit(2)
if not (base/"config.yml").exists() and not repair:
    print("unconfigured")
    sys.exit()
try:
    cfg=read_config(base/"config.yml")
    if not isinstance(cfg,dict):
        conflict("config.yml 顶层必须是配置对象。")
    instances=cfg.get("instances")
    if instances is not None and not isinstance(instances,list):
        conflict("instances 必须是实例列表。")
    if not instances:
        if not isinstance(cfg.get("kernel",{}),dict):
            conflict("顶层 kernel 无效。")
        instances=[cfg]
    for index,inst in enumerate(instances,1):
        if not isinstance(inst,dict) or not isinstance(inst.get("kernel",{}),dict):
            conflict(f"实例 {index} 缺少有效的 kernel 配置。")
        k={**(cfg.get("kernel") or {}), **{key:value for key,value in inst.get("kernel",{}).items() if value not in ("",None)}}
        k["type"]=k.get("type") or "singbox"
        if k.get("type") not in ("singbox","xray"):
            conflict(f"实例 {index} 的 kernel.type 缺失或不受支持。")
        kind=k["type"]
        name=names[kind]
        ref=k.get("custom_config")
        labels.append(f"实例 {index} ({kind}) "+(name if ref else "系统 DNS"))
        for n in inst.get("nodes") or []:
            if (n.get("kernel") or {}).get("custom_config"):
                conflict(f"实例 {index} 的节点 {n.get('node_id','?')} 存在独立 DNS 配置")
        if ref and ref!="/etc/xboard-node/"+name:
            conflict(f"实例 {index} 使用外部 custom_config")
        refs.append(name if ref else None)
except errors:
    conflict("现有配置无法安全识别")
if any(refs) and not all(refs):
    conflict("系统 DNS 和自定义 DNS 混用")
if not any(refs):
    print("system")
    sys.exit()
resolver=base/"unlock-resolv.conf"
address=None
try:
    values=[parse(line.split()[1]) for line in resolver.read_text().splitlines()
            if line.split()[:1]==["nameserver"]]
    if len(values)!=1: raise ValueError
    address=values[0]
except errors:
    if not repair or resolver.exists(): conflict("unlock-resolv.conf 缺少唯一有效的 nameserver，未覆盖现有文件。")
    print("警告：缺少 unlock-resolv.conf。\n  确认各内核的 DNS 地址一致后将重建。",file=sys.stderr)
ips=set()
for i,name in enumerate(refs):
    try:
        path=base/name
        ip=read_native(path)
        labels[i]+="="+ip
        ips.add(ip)
    except errors:
        reason="文件不存在" if not path.is_file() else "无法读取唯一有效的 DNS IP"
        conflict(f"实例 {i+1} 的 {path} {reason}")
if not ips:
    conflict("没有可用的内核 DNS 地址")
if len(ips)>1:
    conflict("各实例的内核 DNS 地址不一致")
ip=ips.pop()
if address and address!=ip:
    reason=f"unlock-resolv.conf ({address}) 与内核 DNS ({ip}) 不一致"
    conflict(reason+"，未覆盖现有文件。")
print(ip)
DNSREAD
}

normalize_dns_ip() {
    python3 -I - "$1" <<'PY_DNS_VALIDATE'
import ipaddress, sys
try:
    if "%" in sys.argv[1]:
        raise ValueError("scope")
    print(ipaddress.ip_address(sys.argv[1]))
except ValueError:
    raise SystemExit(1)
PY_DNS_VALIDATE
}

choose_install_dns() {
    local answer current
    ui_heading $'\n  自定义 DNS 解锁 IP'
    ui_note 36 "提示" "回车后填写 DNS 解锁 IP，可用 IPv4 或 IPv6。" "输入 n 使用宿主机的系统 DNS。"
    echo
    read -r -p "  是否启用自定义 DNS？[Y/n]： " answer || return 1
    answer="${answer:-y}"
    case "$answer" in
        [Yy]|[Yy][Ee][Ss])
            local cfg_rc=0
            config_state || cfg_rc=$?
            if ((cfg_rc==1)); then current="1.1.1.1"; else
                current="$(dns_value prompt)" || current=""
            fi
            if [[ -z "$current" ]]; then
                read -r -p "  无法确认当前 DNS，请输入新 IP（必填）： " DNS_IP || return 1
                [[ -n "$DNS_IP" ]] || return 1
            else
                [[ "$current" =~ ^[0-9a-fA-F:.]+$ ]] || current="1.1.1.1"
                read -r -p "  请输入 DNS 解锁 IP [${current}]： " DNS_IP || return 1
                DNS_IP="${DNS_IP:-$current}"
            fi
            DNS_IP="$(normalize_dns_ip "$DNS_IP")" || {
                red "DNS IP 无效，请输入有效的 IPv4 或 IPv6 地址。"
                return 1
            }
            CUSTOM_DNS_ENABLED=yes
            ui_field "所选地址" "$DNS_IP" 36
            ;;
        [Nn]|[Nn][Oo])
            DNS_IP=""
            CUSTOM_DNS_ENABLED=no
            ui_field "所选方式" "使用宿主机的系统 DNS" 36
            ;;
        *)
            red "请输入 y 或 n，直接回车默认启用自定义 DNS。"
            return 1
            ;;
    esac
}

repair_compose() (
    local target tmp
    target="$(dns_value repair)" || return 1
    case "$target" in
        system) write_compose_file no ;;
        *)
            if [[ ! -e "$PROJECT_DIR/config/unlock-resolv.conf" ]]; then
                tmp="$(mktemp "$PROJECT_DIR/config/.resolver.XXXXXXXX")" || return 1
                trap 'rm -f -- "$tmp"' EXIT
                printf 'nameserver %s\n' "$target" > "$tmp" && mv -fT -- "$tmp" "$PROJECT_DIR/config/unlock-resolv.conf" || return 1
            fi
            write_compose_file yes ;;
    esac
)

update_dns_mount() {
    local mode=$1 file="$PROJECT_DIR/compose.yml"
    [[ ! -L "$file" ]] || { red "拒绝修改符号链接 compose.yml"; return 1; }
    if [[ ! -s "$file" || "${fresh_clone:-no}" == yes ]]; then write_compose_file "$mode"; return; fi
    python3 -I - "$file" "$mode" "${converting_root:-no}" <<'MOUNT'
import os,sys,pathlib,tempfile,stat
p=pathlib.Path(sys.argv[1])
lines=p.read_text().splitlines(keepends=True)
system='/etc/resolv.conf:/etc/resolv.conf:ro'
custom='./config/unlock-resolv.conf:/etc/resolv.conf:ro'
def clean(line):return line.split('#',1)[0].rstrip()
def indent(line):return len(line)-len(line.lstrip())
def block(parent,key):
    found=[i for i in parent if clean(lines[i])]
    if not found: sys.exit('Compose 结构不完整，已停止修改。')
    level=min(indent(lines[i]) for i in found)
    heads=[i for i in found if indent(lines[i])==level and clean(lines[i]).strip()==key+':']
    if len(heads)!=1:sys.exit('无法唯一定位 Compose '+key+'，原文件不变。')
    start=heads[0]
    end=next((i for i in found if i>start and indent(lines[i])<=level),parent.stop)
    return range(start+1,end)
rows=block(block(block(range(len(lines)),'services'),'xboard-node'),'volumes')
anchors=[]; managed=[]
for i in rows:
    line=clean(lines[i]).strip()
    if not line: continue
    if not line.startswith('- '):sys.exit('发现长格式或多行挂载，未修改 Compose。')
    value=line[2:].strip().strip('"').strip("'")
    if value=='./config:/etc/xboard-node':anchors.append(i)
    elif value in (system,custom):managed.append(i)
    elif sys.argv[2] in ('yes','no') and sys.argv[3]=='yes' and value=='./sing_origin.json:/etc/xboard-node/sing_origin.json:ro':
        managed.append(i)
    elif '/etc/resolv.conf' in value or ':/etc/xboard-node/' in value:
        sys.exit('已有其他 DNS 挂载，停止修改。')
if len(anchors)!=1 or len(managed)>1:sys.exit('配置目录挂载不唯一或 DNS 挂载冲突。')
target=custom if sys.argv[2]=='yes' else system
if managed:
    i=managed[0]
    old=clean(lines[i]).strip()[2:].strip().strip('"').strip("'")
    lines[i]=lines[i].replace(old,target,1)
else:
    i=anchors[0]
    lines[i]=lines[i].rstrip('\n')+'\n'+' '*indent(lines[i])+'- '+target+'\n'
fd,tmp=tempfile.mkstemp(dir=p.parent,prefix='.compose.')
try:
    with os.fdopen(fd,'w') as stream:
        stream.writelines(lines)
        os.fchmod(stream.fileno(),stat.S_IMODE(p.stat().st_mode))
        stream.flush();os.fsync(stream.fileno())
    os.replace(tmp,p)
finally:
    if os.path.exists(tmp):os.unlink(tmp)
MOUNT
}

sync_dns() {
    local previous="${1:-}"
    python3 -I - "$PROJECT_DIR/config" "$DNS_IP" "$previous" <<'DNSPY' || return 1
import sys, pathlib, json, os, tempfile
def unique_dns_fields(pairs):
    fields=dict(pairs)
    if len(fields)!=len(pairs): raise SystemExit("DNS 相关 JSON 存在重复字段，请先核对文件。")
    return fields
base=pathlib.Path(sys.argv[1])
ip=sys.argv[2]
cfg=base/"config.yml"
yaml_codec=None
try:
    data=json.loads(cfg.read_text(),object_pairs_hook=unique_dns_fields)
except OSError: sys.exit("无法读取 config.yml。")
except ValueError:
    try:
        from ruamel.yaml import YAML
        yaml_codec=YAML(typ="rt")
        yaml_codec.preserve_quotes=True
        data=yaml_codec.load(cfg.read_text())
    except ImportError: sys.exit("为保留手写 YAML 和注释，修改其 DNS 需要 python3-ruamel.yaml。原配置未修改。")
    except Exception: sys.exit("YAML 解析失败，原配置未修改。")
if not isinstance(data,dict):
    sys.exit("config.yml 顶层必须是配置对象。")
instances=data.get("instances")
if instances is not None and not isinstance(instances,list):
    sys.exit("instances 必须是实例列表。")
# 与后端 NormalizeInstances 一致，空列表仅在有顶层内核配置时回退。
if not instances:
    if not isinstance(data.get("kernel",{}),dict):
        sys.exit("顶层 kernel 无效。")
    instances=[data]

def write(path,text):
    fd,tmp=tempfile.mkstemp(dir=base)
    try:
        with os.fdopen(fd,"w") as f:
            f.write(text+"\n")
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp): os.unlink(tmp)
names={"singbox":"sing_origin.json","xray":"xray_origin.json"}
prefix="/etc/xboard-node/"
used=set()
referenced=set()
parent_kernel=data.get("kernel") or {}
if not isinstance(parent_kernel,dict): sys.exit("顶层 kernel 无效")
parent_ref=parent_kernel.get("custom_config")
if parent_ref and parent_ref not in [prefix+n for n in names.values()]: sys.exit("顶层存在外部 custom_config")
for index,inst in enumerate(instances,1):
    if not isinstance(inst,dict) or not isinstance(inst.get("kernel",{}),dict):
        sys.exit(f"实例 {index} 缺少有效的 kernel 配置。")
    k=inst.setdefault("kernel",{})
    kind=k.get("type") or parent_kernel.get("type") or "singbox"
    if not isinstance(kind,str) or kind not in names:
        sys.exit(f"实例 {index} 的 kernel.type 缺失或不受支持。")
    nodes=inst.get("nodes")
    if nodes is not None and not isinstance(nodes,list):
        sys.exit(f"实例 {index} 的 nodes 必须为列表。")
    for node in nodes or []:
        if not isinstance(node,dict):
            sys.exit(f"实例 {index} 的节点配置格式错误。")
        override=node.get("kernel")
        if override is not None and (not isinstance(override,dict) or override.get("custom_config")):
            sys.exit("节点 %s 的独立 kernel 配置与统一 DNS 冲突，已保留原配置。" % node.get("node_id","?"))
    if k.get("custom_config") and k["custom_config"] not in [prefix+n for n in names.values()]:
        sys.exit("检测到外部 custom_config，已停止以避免覆盖")
    original_ref=k.get("custom_config") or parent_ref
    if original_ref in [prefix+n for n in names.values()]: referenced.add(pathlib.Path(original_ref).name)
    # 只对明确引用的脚本路径进行变更。
    k.pop("custom_config",None)
    if ip:
        used.add(kind)
        k["custom_config"]=prefix+names[kind]
if instances and instances[0] is not data: parent_kernel.pop("custom_config",None)
# 重新生成时，沿用迁移后的受管 DNS 引用。
if len(sys.argv)>3 and sys.argv[3] and pathlib.Path(sys.argv[3]).is_file():
    old_text=pathlib.Path(sys.argv[3]).read_text()
    try: old_cfg=json.loads(old_text,object_pairs_hook=unique_dns_fields)
    except ValueError:
        try:
            from ruamel.yaml import YAML
            old_cfg=YAML(typ="safe").load(old_text)
        except ImportError:
            import yaml
            old_cfg=yaml.safe_load(old_text)
    if isinstance(old_cfg,dict):
        for old in old_cfg.get("instances") or [old_cfg]:
            if not isinstance(old,dict): continue
            old_k=old.get("kernel") or {}; root_k=old_cfg.get("kernel") or {}
            ref=old_k.get("custom_config") or root_k.get("custom_config")
            if ref in [prefix+n for n in names.values()]: referenced.add(pathlib.Path(ref).name)
def native_dns(kind,address):
    if kind=="singbox":
        return {"dns":{"servers":[{"type":"udp","tag":"unlock-dns","server":address}],"final":"unlock-dns"},
                "route":{"default_domain_resolver":"unlock-dns"}}
    return {"dns":{"servers":[address],"disableFallback":True}}
# 写入或删除前先检查两个内核文件，避免丢失手工添加的分流、缓存或上游规则。
updated={}
for kind,name in names.items():
    path=base/name
    if path.is_symlink():
        sys.exit(f"DNS 文件为符号链接，未覆盖：{path}")
    if not path.exists():
        continue
    if name not in referenced and kind not in used: continue
    try:
        import ipaddress
        previous=json.loads(path.read_text(),object_pairs_hook=unique_dns_fields)
        dns=previous["dns"]
        servers=dns["servers"]
        if not isinstance(servers,list) or not servers: raise ValueError
        if kind=="singbox":
            matches=[s for s in servers if isinstance(s,dict) and s.get("tag")=="unlock-dns"]
            if len(matches)!=1: raise ValueError
            item=matches[0]
            if (item.get("type","udp")!="udp" or item.get("server_port",53)!=53 or
                ("server" in item and "address" in item) or dns.get("final","unlock-dns")!="unlock-dns" or
                previous.get("route",{}).get("default_domain_resolver","unlock-dns")!="unlock-dns"):
                raise ValueError
            actual=item.get("server",item.get("address"))
        else:
            if len(servers)!=1 or dns.get("disableFallback") is not True: raise ValueError
            actual=servers[0]
        if not isinstance(actual,str) or "%" in actual: raise ValueError
        ipaddress.ip_address(actual)
        simple=previous==native_dns(kind,actual)
        if kind=="singbox":
            route=previous.get("route",{})
            # 空规则数组、显式 53 端口和 2.1 的默认策略不代表额外的分流规则。
            if not isinstance(route.get("rules",[]),list) or not isinstance(dns.get("rules",[]),list):
                raise ValueError
            tags={s.get("tag") for s in servers if isinstance(s,dict)}
            if any(isinstance(r,dict) and r.get("server") and r["server"] not in tags for r in dns.get("rules",[])):
                raise ValueError
            simple=(not set(previous)-{"dns","route"} and not set(dns)-{"servers","strategy","rules","final"} and
                    dns.get("strategy","ipv4_only")=="ipv4_only" and dns.get("rules",[])==[] and
                    not set(route)-{"default_domain_resolver","rules"} and route.get("rules",[])==[] and
                    len(servers)==1 and not set(item)-{"tag","type","address","server","server_port"})
        if name not in referenced:
            if (kind!="singbox" or not simple or "rules" in dns or "rules" in route):
                raise ValueError
            referenced.add(name)
        if kind not in used:
            if not simple: sys.exit(f"{name} 含额外规则，未删除该文件。")
            continue
        if kind=="singbox":
            item.pop("address",None)
            item.update(type="udp",server=ip)
            dns["final"]=previous.setdefault("route",{})["default_domain_resolver"]="unlock-dns"
        else: servers[0]=ip
        updated[kind]=previous
    except (OSError,ValueError,TypeError,KeyError,AttributeError):
        sys.exit(f"{name} 的 DNS 上游不明确，已保留原文件。")
if (base/"unlock-resolv.conf").is_symlink(): sys.exit("unlock-resolv.conf 是符号链接，已停止写入。")
if (base/"unlock-resolv.conf").exists() and referenced:
    import ipaddress
    rows=(base/"unlock-resolv.conf").read_text().split()
    try:
        if len(rows)!=2 or rows[0]!="nameserver": raise ValueError
        ipaddress.ip_address(rows[1])
    except ValueError: sys.exit("DNS 解析文件含自定义内容或格式异常，未覆盖。")
if (base/"unlock-resolv.conf").exists() and not referenced and ip:
    sys.exit("节点未引用 DNS 解析文件，未覆盖该文件。")
if ip:
    write(base/"unlock-resolv.conf","nameserver "+ip)
else:
    if not pathlib.Path("/etc/resolv.conf").is_file(): sys.exit("缺少系统 resolv.conf")
    if referenced and (base/"unlock-resolv.conf").exists(): (base/"unlock-resolv.conf").unlink()
for kind,name in names.items():
    path=base/name
    if kind in used:
        write(path,json.dumps(updated.get(kind,native_dns(kind,ip)),indent=2))
    elif path.is_file() and name in referenced: path.unlink()
if yaml_codec:
    import io
    buf=io.StringIO()
    yaml_codec.dump(data,buf)
    write(cfg,buf.getvalue())
else: write(cfg,json.dumps(data,ensure_ascii=False,indent=2,allow_nan=False))
DNSPY
    update_dns_mount "$CUSTOM_DNS_ENABLED" || return 1
    check_compose_mounts >/dev/null || return 1
}

generate_config() {
    [[ -d "$PROJECT_DIR/config" ]] || { red "找不到 config 目录"; return 1; }

    echo
    ui_heading "选择运行内核"
    ui_item 1 "Sing-box"
    ui_item 2 "Xray"
    local kernel_choice kernel
    echo
    read -r -p "  请选择运行内核 [1]： " kernel_choice || return 1
    kernel_choice="${kernel_choice:-1}"
    case "$kernel_choice" in
        1) kernel="singbox" ;;
        2) kernel="xray" ;;
        *) red "无效选择，请输入 1 或 2。"; return 1 ;;
    esac
    choose_install_dns || return 1
    echo
    ui_heading "Xboard 面板及节点配置"
    local previous=""
    if [[ "${1:-0}" == 0 ]]; then
        # 2.1 的旧挂载可能已从 Sing-box 迁到 Xray，保留迁移后的引用，原快照仍供回滚。
        previous="$work/before-generation.yml"
        cp -- "$PROJECT_DIR/config/config.yml" "$previous" || return 1
    fi
    if ! node_config_python "$kernel"; then
        red "未生成新配置，原节点配置未被覆盖。"
        return 1
    fi
    sync_dns "$previous" || return 1
    python3 -I -m json.tool "$PROJECT_DIR/config/config.yml" >/dev/null || return 1
    green "  节点配置已生成，JSON 格式检查通过。"
}

node_config_python() {
    python3 -I - "$PROJECT_DIR" "$1" <<'PY'
import os, sys, json, shutil, pathlib, subprocess, tempfile, hashlib, ipaddress
import urllib.parse, urllib.request, urllib.error

def ui_tint(text, code):
    if code and sys.stdout.isatty() and os.environ.get("TERM") != "dumb" and not os.environ.get("NO_COLOR"):
        return f"\033[{code}m{text}\033[0m"
    return str(text)

def ui_item(number, label):
    print("  " + ui_tint(f"{number:>2}.", "1;36") + " " + label)

def ui_heading(label):
    print(ui_tint("  " + label, "1;36"))
    print(ui_tint("  ────────────────────────────────────", "36"))
# Python 脚本由 heredoc 提供，交互输入改为从终端读取
try:
    if sys.argv[2]!="check": sys.stdin = open("/dev/tty", "r")
except OSError:
    print("  无法访问 /dev/tty，请在交互式终端中配置节点。", file=sys.stderr)
    sys.exit(1)
project = pathlib.Path(sys.argv[1])
kernel = sys.argv[2]
config_dir = project / "config"
cert_dir = config_dir / "certs"
if cert_dir.is_symlink(): sys.exit("证书目录不能是符号链接")
if kernel!="check": cert_dir.mkdir(parents=True, exist_ok=True)

def ask_secret(prompt):
    import getpass, warnings
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error",getpass.GetPassWarning)
            return getpass.getpass(prompt).strip()
    except (getpass.GetPassWarning,EOFError,OSError):
        raise SystemExit("无法安全读取凭据，已取消配置。") from None


def ask(prompt, default=None):
    try:
        value = input(prompt).strip()
    except EOFError:
        raise SystemExit("终端输入已结束，已取消配置生成。")
    return value if value else default

# 证书名优先从当前节点的 TLS / 协议字段和节点地址提取。
# 不搜索 HTTP Host、插件、路由、面板地址及 REALITY 的伪装目标。
SNI_KEYS = ("server_name", "serverName", "sni", "SNI", "servername",
            "server_name_indication", "serverNameIndication", "ServerName", "tls_server_name", "tlsServerName")
TLS_KEYS = ("tls_settings", "tlsSettings", "tls")


# 两个后端读取顶层字段。内置 TLS 协议可省略 tls=1，名称提示不替代可选 TLS 的开关。
BUILTIN_TLS = frozenset(("hysteria","tuic","anytls","trojan"))
def implicit_tls(protocol, payload, field, value):
    return (field=="tls" and protocol in BUILTIN_TLS and payload.get("tls") is None
            and type(value) is int and value==1)
def name_metadata(key, value):
    # 嵌套名称只是证书提示，不能代替顶层 tls 开关或 REALITY 参数。
    if key not in TLS_KEYS or not isinstance(value, dict):
        return False
    for k, v in value.items():
        if (k in SNI_KEYS or k in ("domain","cert_domain","certDomain","server_domain","serverDomain")) and (v is None or isinstance(v, str)):
            continue
        if k in ("allow_insecure", "allowInsecure") and type(v) is bool:
            continue  # 嵌套的宽松验证标志不改变后端的顶层校验策略。
        if k == "alpn" and (isinstance(v, str) or (isinstance(v, list) and all(isinstance(x, str) for x in v))):
            continue
        return False
    return True


def nested_tls(data):
    return any(isinstance(data.get(key), dict) and any(data[key].get(k) for k in TLS_KEYS)
               for key in ("protocol_settings", "protocolSettings"))


def node_hostname(value):
    import re
    if not isinstance(value, str) or not value or len(value) > 320:
        return ""
    name = value.strip().lower()
    if not name or any(ord(ch)>127 for ch in name) or any(ord(c) < 33 or ord(c) == 127 for c in name):
        return ""
    if any(c in name for c in "/\\?#@%"):
        return ""
    try:
        return str(ipaddress.ip_address(name))
    except ValueError:
        pass
    if ":" in name:
        try:
            addr = urllib.parse.urlsplit("//" + name)
            if not addr.hostname or name.endswith(":") or addr.port == 0:
                return ""
            name = addr.hostname
        except ValueError:
            return ""
    if name.endswith("."):
        name = name[:-1]
    try:
        return str(ipaddress.ip_address(name))
    except ValueError:
        pass
    if len(name) > 253 or "." not in name or name.rsplit(".", 1)[-1].isdigit():
        return ""
    if all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", x) for x in name.split(".")):
        return name
    return ""


def is_ip_name(name):
    try:
        ipaddress.ip_address(name)
        return True
    except ValueError:
        return False


def certificate_hint(root):
    # 只查证书相关的命名字段，不能把网络层 Host 头、转发目的地当成证书域名。
    blocks=[root.get(k) for k in TLS_KEYS]
    blocks.extend(root.get(k) for k in ("cert_config", "certConfig"))
    for block in blocks:
        if not isinstance(block,dict):
            continue
        for k in ("domain","cert_domain","certDomain","CertDomain","server_name","serverName","sni","SNI","server_domain","serverDomain"):
            name=node_hostname(block.get(k))
            if name and not is_ip_name(name):
                return name
    for k in ("node_host","nodeHost","server_host","serverHost","server_domain","serverDomain"):
        name=node_hostname(root.get(k))
        if name and not is_ip_name(name):
            return name
    return ""


def panel_names(data):
    proto = str(data.get("protocol") or data.get("node_type") or "").lower()
    keys = ("protocol_settings", "protocolSettings", proto + "_settings", proto + "Settings")
    roots = [data] + [data[k] for k in keys if isinstance(data.get(k), dict)]

    def sni_names(obj, depth=0):
        if not isinstance(obj,dict) or depth>4: return
        for key in SNI_KEYS:
            name=node_hostname(obj.get(key))
            if name: yield name
        for key in TLS_KEYS:
            yield from sni_names(obj.get(key),depth+1)

    # SNI 优先。只从同一节点的 TLS 或协议设置取名，不使用传输伪装 Host。
    first_ip=""
    for root in roots:
        for block in [root.get(k) for k in TLS_KEYS]+[root]:
            for name in sni_names(block):
                if not is_ip_name(name): return name,name
                first_ip=first_ip or name
    if first_ip: return first_ip, first_ip
    address=""
    for root in roots:
        for key in ("cert_domain","certDomain","CertDomain","domain","host","address","server"):
            name=node_hostname(root.get(key))
            if name and not is_ip_name(name): return "",name
            address=address or name
        name=certificate_hint(root)
        if name: return "",name
    return "",address


def same_endpoint(primary, extra):
    return (primary.get("protocol") and all(primary.get(k) == extra.get(k)
            for k in ("protocol", "server_port", "version", "tls", "network")))


def reserve_listener(used, node_id, protocol, data, listen="::"):
    """只比较同批节点的入站监听，不比较转发目标、跳跃端口或 ACME 验证端口。"""
    port = data["server_port"]
    if protocol == "shadowsocks":
        nets = ("TCP", "UDP")
    elif protocol in ("hysteria", "hysteria2", "hy2", "tuic"):
        nets = ("UDP",)
    elif protocol == "mieru":
        nets = (str(data.get("transport") or "tcp").strip().upper(),)
    else:
        nets = ("TCP",)
    try:
        bind = ipaddress.ip_address(str(listen or "::").strip("[]"))
    except ValueError:
        raise ValueError(f"节点 {node_id} 的监听地址不是有效的 IP 地址。") from None
    bind = getattr(bind, "ipv4_mapped", None) or bind
    label = {"shadowsocks": "Shadowsocks", "tuic": "TUIC", "hysteria": "Hysteria"}.get(protocol, protocol)
    for old_port, old_nets, old_ip, old_id, old_label in used:
        if port != old_port:
            continue
        other = ipaddress.ip_address(old_ip)
        if bind != other and not (bind.is_unspecified or other.is_unspecified):
            continue
        if bind.version != other.version and "::" not in (str(bind), str(other)):
            continue
        shared = [n for n in nets if n in old_nets]
        if shared:
            raise ValueError(f"端口冲突。\n  节点 {old_id}（{old_label}，{old_ip}）与节点 {node_id}（{label}，{bind}）"
                             f"同时监听 {'/'.join(shared)} {port}。\n  请在 Xboard 修改其中一个节点的端口"
                             "（server_port）后重试。\n  正式配置未修改。")
    used.append([port, nets, str(bind), node_id, label])


def check_payload(obj,nid):
    if obj.get("node_id") is not None and (type(obj["node_id"]) is not int or obj["node_id"]!=int(nid)):
        raise ValueError("面板响应节点 ID 不匹配或类型错误")
    port=obj.get("server_port")
    if type(port) is not int or not 1<=port<=65535:
        raise ValueError("面板 server_port 必须为 1–65535 的整数")
    for k in ("tls","version","up_mbps","down_mbps"):
        if obj.get(k) is not None and type(obj[k]) is not int:
            raise ValueError("面板 "+k+" 必须为 JSON 整数")
    for k in ("protocol","network","server_name","host","cipher","server_key","transport"):
        if obj.get(k) is not None and not isinstance(obj[k],str):
            raise ValueError("面板 "+k+" 必须为字符串")
    if obj.get("network") and (obj["network"]!=obj["network"].strip() or not obj["network"].strip()):
        raise ValueError("面板 network 包含额外空格")
    if obj.get("tls") not in (None,0,1,2):
        raise ValueError("面板 tls 只能是 0、1 或 2")
    if obj.get("protocol") in ("shadowsocks","ss"):
        cipher=(obj.get("cipher") or "").strip()
        if not cipher: raise ValueError("Shadowsocks 缺少 cipher")
        if cipher.startswith("2022-") and not (obj.get("server_key") or "").strip():
            raise ValueError("Shadowsocks 2022 缺少 server_key")
    cert=obj.get("cert_config")
    if cert is None: return
    if not isinstance(cert,dict): raise ValueError("cert_config 必须是对象")
    for key in ("cert_mode","mode","domain","cert_file","key_file","cert_content","key_content","dns_provider","email"):
        if cert.get(key) is not None and not isinstance(cert[key],str):
            raise ValueError("cert_config."+key+" 必须为字符串")
    env=cert.get("dns_env")
    if env is not None and (not isinstance(env,dict) or any(not isinstance(v,str) or "\x00" in v or not k or "=" in k or "\x00" in k for k,v in env.items())):
        raise ValueError("cert_config.dns_env 必须为有效的字符串映射")

def validate_panel_url(panel_url):
    try:
        parsed=urllib.parse.urlsplit(panel_url)
        if (parsed.scheme not in ("http","https") or not parsed.hostname or parsed.netloc.endswith(":")
            or parsed.username is not None or parsed.password is not None or "?" in panel_url
            or "#" in panel_url or chr(92) in panel_url or any(c.isspace() or ord(c)<32 or ord(c)==127 for c in panel_url)
            or (parsed.port is not None and not 1<=parsed.port<=65535)):
            raise ValueError
    except ValueError:
        raise ValueError("面板地址无效，请检查域名、端口和路径。") from None

def get_node_config(panel_url, token, node_id, node_type=None, *, timeout=20):
    """从 Xboard 获取节点真实配置，不在错误时猜测。"""
    validate_panel_url(panel_url)
    url = panel_url.rstrip("/") + "/api/v1/server/UniProxy/config"
    params = urllib.parse.urlencode({
        "node_id": str(node_id),
        "token": token
    })
    if not url.startswith(("http://","https://")) or not urllib.parse.urlsplit(url).hostname:
        raise ValueError("面板地址无效")
    if node_type: params += "&"+urllib.parse.urlencode({"node_type":node_type})
    request = urllib.request.Request(
        url + "?" + params,
        headers={"Accept": "application/json"}
    )
    import signal
    def expire(*_): raise TimeoutError("面板查询超时")
    previous=signal.signal(signal.SIGALRM,expire)
    signal.setitimer(signal.ITIMER_REAL,min(35, 2 * timeout))
    try:
        class SafeRedirect(urllib.request.HTTPRedirectHandler):
            def redirect_request(self,req,fp,code,msg,headers,newurl):
                a,b=urllib.parse.urlsplit(req.full_url),urllib.parse.urlsplit(newurl)
                if (a.scheme,a.hostname,a.port)!=(b.scheme,b.hostname,b.port):
                    raise ValueError("面板跳转到不同来源，拒绝请求")
                return super().redirect_request(req,fp,code,msg,headers,newurl)
        with urllib.request.build_opener(SafeRedirect()).open(request, timeout=timeout) as response:
            raw=response.read(4*1024*1024+1)
            if response.length and len(raw)<=4*1024*1024: raise ValueError("HTTP 响应提前结束")
            if len(raw)>4*1024*1024: raise ValueError("面板响应超过 4 MiB")
            result = json.loads(raw.decode("utf-8"))
    except urllib.error.HTTPError as e:
        raise ValueError(f"节点 {node_id} 的面板请求失败（HTTP {e.code}）")
    except urllib.error.URLError:
        raise ValueError(f"节点 {node_id} 无法连接面板，请检查面板地址和网络。") from None
    except Exception as e:
        raise ValueError(f"节点 {node_id} 的面板响应异常或超时（{type(e).__name__}）") from None
    finally:
        signal.setitimer(signal.ITIMER_REAL,0)
        signal.signal(signal.SIGALRM,previous)
    if not isinstance(result, dict):
        raise ValueError(f"节点 {node_id} API 返回格式错误")
    if str(result.get("status","")).lower() == "fail":
        raise ValueError(
            f"节点 {node_id} 查询被面板拒绝"
        )
    check_payload(result,node_id)
    for field in ("networkSettings","tls_settings","base_config"):
        if result.get(field) is not None and not isinstance(result[field],dict):
            raise ValueError(field+" 必须为对象")
    for field in ("plugin","plugin_opts"):
        if result.get(field) is not None and not isinstance(result[field],str):
            raise ValueError(field+" 必须为字符串")
    if result.get("auto_tls") is not None and type(result["auto_tls"]) is not bool:
        raise ValueError("auto_tls 须为 JSON 布尔类型")
    for wrong,right in (("tlsSettings","tls_settings"),("certConfig","cert_config"),("network_settings","networkSettings")):
        if wrong == "tlsSettings" and result.get("tls") != 2 and not result.get(right) and name_metadata(wrong, result.get(wrong)):
            continue
        if result.get(wrong) and result.get(wrong)!=result.get(right):
            raise ValueError("后端需要顶层 "+right+"，请核对 "+wrong)
    if result.get("cert_config") is not None:
        port=result["cert_config"].get("http_port")
        if port is not None and (type(port) is not int or not 0<=port<=65535):
            raise ValueError("面板 http_port 必须是 0–65535 的整数")
    protocol = (result.get("protocol") or "").strip().lower()
    if not protocol:
        raise ValueError(f"节点 {node_id} 未返回 protocol 字段")
    if node_type and node_type!="v2node":
        aliases={"v2ray":"vmess","hysteria2":"hysteria"}
        expected=node_type.lower()
        if aliases.get(expected,expected)!=aliases.get(protocol,protocol):
            raise ValueError(f"节点 {node_id} 返回的协议与请求不一致")
    return result

def _get_sni(config):
    return panel_names(config)[1]

def select_kernel(cfg, preferred):
    net=str(cfg.get("network") or "")
    if net.lower().strip() in ("xhttp","splithttp"):
        if net not in ("xhttp","splithttp") or cfg["protocol"] not in ("vmess","vless","trojan"):
            raise ValueError("请使用小写 network=xhttp/splithttp，搭配 VMess、VLESS 或 Trojan")
        print("  内核选择  XHTTP 传输需使用 Xray，已自动选择。")
        return "xray"
    return preferred

# 注意：Xray 虽有 SOCKS/HTTP 构建函数，但没有在 Protocols() 注册；
# Sing-box 虽注册 hysteria2 字符串，但 buildInbound 实际只处理 protocol=hysteria。
KERNEL_PROTOCOLS = {
    "singbox": {
        "vmess", "vless", "trojan", "shadowsocks", "hysteria",
        "tuic", "naive", "socks", "http", "anytls", "mieru",
    },
    "xray": {
        "vmess", "vless", "trojan", "shadowsocks", "hysteria",
    },
}

# Xboard-Node 1.13 internal/cert/dnsproviders 的注册名称及兼容别名。
PANEL_DNS_PROVIDERS = {
    "alidns", "aliyun", "azure", "bunny", "cloudflare", "cf", "desec",
    "digitalocean", "do", "duckdns", "gandi", "godaddy",
    "googleclouddns", "gcp", "gcloud", "hetzner", "huaweicloud", "huawei",
    "linode", "namecheap", "namesilo", "netlify", "ovh", "porkbun",
    "route53", "aws", "tencentcloud", "tencent", "vultr",
}

def _domain_covers_sni(cert_domain, sni):
    """检查单域名或一级通配符域名是否覆盖节点 SNI。"""
    domain = str(cert_domain or "").strip().lower().rstrip(".")
    server_name = str(sni or "").strip().lower().rstrip(".")
    if not domain or not server_name:
        return not server_name
    if domain == server_name:
        return True
    if domain.startswith("*."):
        suffix = domain[1:]  # .example.com
        if server_name.endswith(suffix):
            prefix = server_name[:-len(suffix)]
            return bool(prefix) and "." not in prefix
    return False

def _panel_cert_mode(cert, *, local=False):
    if not isinstance(cert,dict):
        raise ValueError("证书配置必须为对象")
    value=cert.get("cert_mode")
    if not local and value in (None,""):
        value=cert.get("mode")
    if value is not None and not isinstance(value,str):
        raise ValueError("证书模式必须为字符串")
    mode=(value or "").strip().lower()
    if mode: return mode
    if local and cert.get("auto_tls") is True: return "http"
    if cert.get("cert_content") and cert.get("key_content"): return "content"
    if cert.get("cert_file") and cert.get("key_file"): return "file"
    return ""

def check_domain(domain,mode):
    import re
    if not isinstance(domain,str) or not domain or domain!=domain.strip():
        raise ValueError("证书域名为空或包含多余空格")
    name=domain.rstrip(".")
    wildcard=name.startswith("*.")
    if wildcard:
        if mode=="http": raise ValueError("HTTP-01 不支持通配符")
        name=name[2:]
    try: ipaddress.ip_address(name)
    except ValueError:
        if (len(name)>253 or (mode in ("http","dns") and "." not in name)
            or not all(re.fullmatch(r"[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?",label) for label in name.split("."))):
            raise ValueError("证书域名格式无效")
    else:
        if wildcard or mode!="self": raise ValueError("当前自动申请方式需要域名，请核对 IP 或 SNI")

def check_provider(provider,env):
    if not isinstance(env,dict) or any(not k.strip() or not isinstance(v,str) or not v.strip() for k,v in env.items()):
        raise ValueError("DNS 凭据格式无效")
    if provider in ("cf","cloudflare") and not any(env.get(k) for k in ("CLOUDFLARE_DNS_API_TOKEN","CF_API_TOKEN","CLOUDFLARE_API_TOKEN")):
        raise ValueError("Cloudflare 缺少有效 API Token")
    if provider in ("alidns","aliyun"):
        for suffix in ("ACCESS_KEY_ID","ACCESS_KEY_SECRET"):
            if not any(env.get(prefix+suffix) for prefix in ("ALICLOUD_","ALI_","ALIYUN_")):
                raise ValueError("AliDNS 缺少 AccessKey ID 或 Secret")

def _active_panel_cert(config, sni="",*,local=False):
    """
    检查 Xboard 是否下发了后端 1.13 可识别且字段完整的 cert_config。
    面板证书优先于本地证书；若面板配置无效，必须停止，不能假装本地证书会覆盖它。
    """
    if "cert_config" not in config or config.get("cert_config") is None:
        return False, ""
    cert = config.get("cert_config")
    mode = _panel_cert_mode(cert,local=local)
    if not mode:
        raise ValueError("此入站需要 TLS 证书，请填写有效的 cert_config.cert_mode。\n  如需在本地配置证书，请先移除 cert_config。")
    if mode=="none":
        raise ValueError("此入站需要 TLS 证书，不能使用 cert_mode=none。\n  请配置有效证书，或移除 cert_config 后在本地配置。")
    domain = str(cert.get("domain") or "").strip()
    if mode in ("http","dns","self"): check_domain(cert.get("domain"),mode)
    if mode == "self":
        if not domain:
            raise ValueError("面板 cert_config 使用 self，但没有填写 domain；后端会默认生成 localhost 证书")
        if sni and not _domain_covers_sni(domain, sni):
            raise ValueError(
                f"面板自签证书域名 {domain} 不覆盖节点 SNI {sni}，请先修正 Xboard 节点证书配置"
            )
        return True, mode
    if mode == "http":
        if not domain:
            raise ValueError("面板 cert_config 使用 http，但缺少 domain")
        if sni and not _domain_covers_sni(domain, sni):
            raise ValueError(
                f"面板 HTTP-01 证书域名 {domain} 不覆盖节点 SNI {sni}，请先修正 Xboard 节点证书配置"
            )
        return True, mode
    if mode == "dns":
        provider = str(cert.get("dns_provider") or "").strip().lower()
        if not domain or not provider:
            raise ValueError("面板 cert_config 使用 dns，但缺少 domain 或 dns_provider")
        if provider not in PANEL_DNS_PROVIDERS:
            raise ValueError(
                f"面板 cert_config 的 DNS 服务商 {provider!r} 不在 Xboard-Node 1.13 支持列表中"
            )
        check_provider(provider,cert.get("dns_env") or {})
        if sni and not _domain_covers_sni(domain, sni):
            raise ValueError(
                f"面板 DNS-01 证书域名 {domain} 不覆盖节点 SNI {sni}，请先修正 Xboard 节点证书配置"
            )
        return True, mode
    if mode == "file":
        if not str(cert.get("cert_file") or "").strip() or not str(cert.get("key_file") or "").strip():
            raise ValueError("面板 cert_config 使用 file，但 cert_file/key_file 不完整")
        return True, mode
    if mode == "content":
        if not str(cert.get("cert_content") or "").strip() or not str(cert.get("key_content") or "").strip():
            raise ValueError("面板 cert_config 使用 content，但 cert_content/key_content 不完整")
        return True, mode
    raise ValueError(
        f"面板 cert_config 的模式 {mode!r} 不被 Xboard-Node 1.13 识别；"
        "支持 none/http/dns/self/file/content。请先修正面板配置"
    )

def validate_pair(crt,key,sni,min_seconds=0):
    if not all(p.is_file() and not p.is_symlink() for p in (crt,key)) or crt.samefile(key):
        raise ValueError("证书和私钥必须为两个独立的普通文件")
    def run(*args):
        p=subprocess.run(["openssl",*map(str,args)],stdin=subprocess.DEVNULL,
                         stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=10,
                         env=dict(os.environ,LC_ALL="C"))
        if p.returncode: raise ValueError("证书或私钥不可读、已过期或临近过期")
        return p.stdout.strip()
    if run("x509","-in",crt,"-pubkey","-noout") != run("pkey","-in",key,"-passin","pass:","-pubout"):
        raise ValueError("证书与私钥不匹配")
    run("x509","-in",crt,"-noout","-checkend",min_seconds)
    import ssl,time
    start=run("x509","-in",crt,"-noout","-startdate").decode().split("=",1)[1]
    if ssl.cert_time_to_seconds(start)>time.time(): raise ValueError("证书尚未生效")
    if not sni:
        print("  未提供 SNI，本次仅校验证书与私钥是否匹配及证书有效期。")
        return
    try:
        ipaddress.ip_address(sni)
        flag="-checkip"
    except ValueError:
        flag="-checkhost"
    # OpenSSL 的 -checkhost 在不匹配时也可能返回 0。
    try:
        entries=ssl._ssl._test_decode_cert(str(crt)).get("subjectAltName",())
    except (AttributeError, OSError, ValueError, ssl.SSLError) as exc:
        raise ValueError("无法解析证书的结构化 SAN") from exc
    entries=[(kind,value) for kind,value in entries if kind in ("DNS","IP Address") and "\x00" not in value]
    if flag=="-checkip":
        match=False
        for kind,value in entries:
            if kind=="IP Address":
                try: match=match or ipaddress.ip_address(value)==ipaddress.ip_address(sni)
                except ValueError: pass
    else:
        match=any(kind=="DNS" and _domain_covers_sni(value,sni) for kind,value in entries)
    if not match: raise ValueError("证书 SAN 不覆盖当前域名或 IP："+sni)

def check_panel_pair(c,mode,sni):
    if mode=="content":
        with tempfile.TemporaryDirectory() as tmp:
            paths=[pathlib.Path(tmp)/n for n in ("cert","key")]
            for p,k in zip(paths,("cert_content","key_content")): p.write_text(c[k])
            validate_pair(*paths,sni)
    elif mode=="file":
        paths=[]
        for k in ("cert_file","key_file"):
            rel=pathlib.Path(c[k])
            if rel.is_absolute(): rel=rel.relative_to("/etc/xboard-node")
            if ".." in rel.parts: raise ValueError("证书路径越出配置目录")
            path=config_dir/rel
            path.resolve().relative_to(config_dir.resolve())
            if path.resolve()!=path.absolute(): raise ValueError("拒绝证书符号链接")
            paths.append(path)
        validate_pair(*paths,sni)

def decide_certificate(config, kernel):
    """
    按 Xboard-Node 1.13 实际协议注册表、入站构建逻辑和 TLS 校验规则决策。
    NEED_CERT：需要普通 TLS 证书。
    NO_CERT：不需要本地普通 TLS 证书。
    UNKNOWN：字段不足、内核不支持或无法安全判断。
    """
    if not isinstance(config, dict):
        return "UNKNOWN", "节点 API 配置不是 JSON 对象"
    kernel = str(kernel or "").strip().lower()
    if kernel not in KERNEL_PROTOCOLS:
        return "UNKNOWN", f"未知内核：{kernel!r}"
    protocol = str(config.get("protocol") or "").strip().lower()
    if not protocol:
        return "UNKNOWN", "API 缺少 protocol 字段"
    if protocol not in KERNEL_PROTOCOLS[kernel]:
        supported = ", ".join(sorted(KERNEL_PROTOCOLS[kernel]))
        return (
            "UNKNOWN",
            f"{kernel} 内核不支持协议 {protocol!r}。\n  "
            f"Xboard-Node 1.13 中该内核支持的协议如下。\n    {supported}"
        )
    if config.get("protocol") != protocol:
        return "UNKNOWN","protocol 必须与后端注册名一致"
    for key in ("protocol_settings","protocolSettings"):
        nested=config.get(key)
        if isinstance(nested,dict):
            for field in ("tls","tls_settings","version","network","cert_config","plugin","plugin_opts"):
                if implicit_tls(protocol,config,field,nested.get(field)): continue
                if name_metadata(field, nested.get(field)):
                    continue
                if field in nested and nested[field] is not None and nested[field]!=config.get(field):
                    return "UNKNOWN",f"请核对顶层 {field} 与 {key}，后端直接读取顶层字段"
    network=config.get("network") or "tcp"
    if protocol in ("vmess","vless","trojan") and (not isinstance(network,str) or network not in (("tcp","ws","grpc","httpupgrade","http","h2","xhttp","splithttp") if kernel=="xray" else ("tcp","ws","grpc","httpupgrade","http","h2"))):
        return "UNKNOWN","该内核不支持当前传输方式"
    tls=config.get("tls")
    if tls is None: tls=1 if protocol in BUILTIN_TLS else 0
    if type(tls) is not int or tls not in (0,1,2): return "UNKNOWN","tls 必须为整数 0/1/2"
    if tls==2:
        if protocol != "vless":
            return "UNKNOWN","按当前 Xboard 订阅兼容规则，仅 VLESS 支持此 REALITY 配置"
        t=config.get("tls_settings")
        if not isinstance(t,dict): return "UNKNOWN","REALITY tls_settings 必须是对象"
        ok=lambda key: isinstance(t.get(key),str) and bool(t[key]) and t[key]==t[key].strip()
        if not ok("private_key") or not ok("server_name"):
            return "UNKNOWN","REALITY 缺少有效 private_key 或 server_name"
        import re
        try: check_domain(t["server_name"],"http")
        except ValueError: return "UNKNOWN","REALITY server_name 无效"
        port=str(t.get("server_port",443))
        if not re.fullmatch(r"[0-9]{1,5}",port) or not 1<=int(port)<=65535:
            return "UNKNOWN","REALITY server_port 无效"
        if "dest" in t:
            if not ok("dest") or any(ch.isspace() for ch in t["dest"]): return "UNKNOWN","REALITY dest 无效"
            dest=t["dest"]
            if ":" in dest:
                host,_,dp=dest.rpartition(":")
                if not host or not re.fullmatch(r"[0-9]{1,5}",dp) or not 1<=int(dp)<=65535 or (kernel=="singbox" and ":" in host):
                    return "UNKNOWN","REALITY dest 端口或主机格式无效"
            elif kernel=="xray": return "UNKNOWN","Xray 的 dest 需要包含端口"
        elif kernel=="xray" and int(port)!=443:
            return "UNKNOWN","Xray 未指定 dest 时固定使用 443，请在面板核对目标端口"
        import base64,re
        try:
            pk=t["private_key"].strip()
            if not re.fullmatch(r"[A-Za-z0-9_-]{43}",pk) or len(base64.urlsafe_b64decode(pk.rstrip("=")+"="))!=32: raise ValueError
            short=t.get("short_id","")
            ids=short if isinstance(short,list) else [short]
            if not ids or any(not isinstance(v,str) or not re.fullmatch(r"(?:[0-9a-fA-F]{2}){0,8}",v) for v in ids): raise ValueError
        except (ValueError,TypeError): return "UNKNOWN","REALITY private_key 或 short_id 格式无效"
        return "NO_CERT","REALITY 不需要普通 TLS 证书"
    if protocol=="shadowsocks":
        if tls: return "UNKNOWN","Shadowsocks 原生入站不支持普通 TLS"
        plugin=str(config.get("plugin") or "").strip().lower()
        options=str(config.get("plugin_opts") or "").strip()
        if plugin not in ("","none","null","false","0","off") or options not in ("","{}","[]"):
            return "UNKNOWN","双内核不启动 Shadowsocks 插件，请先核对面板插件及外部服务"
        return "NO_CERT","Shadowsocks 原生入站无需证书"
    if protocol in ("socks","mieru"):
        if tls: return "UNKNOWN",protocol+" 入站不支持 TLS，不能按明文静默部署"
        return "NO_CERT",protocol+" 原生入站无需证书"
    if protocol=="hysteria":
        v=config.get("version")
        if type(v) is not int or v not in (1,2) or (kernel=="xray" and v!=2):
            return "UNKNOWN","请核对 Hysteria version，Xray 仅实现 v2"
        return "NEED_CERT",f"Hysteria v{v} 需要 TLS"
    if protocol=="tuic" and config.get("version") not in (None,0,5):
        return "UNKNOWN","请核对 TUIC 版本，当前内核使用 v5"
    if protocol in ("tuic","anytls","trojan"):
        return "NEED_CERT",protocol+" 需要 TLS"
    if protocol in ("vmess","vless","naive","http"):
        if config.get("tls") is None and (config.get("cert_config") or config.get("auto_tls") or config.get("tls_settings") or config.get("tlsSettings") or nested_tls(config)):
            return "UNKNOWN","返回了证书或 TLS 参数但缺少 tls 开关"
        return ("NEED_CERT" if tls else "NO_CERT"),f"{protocol} tls={tls}"
    return "UNKNOWN","不支持的组合"

def requires_local_cert(config, kernel):
    result, detail = decide_certificate(config, kernel)
    print("  TLS 证书  " + ui_tint({"NEED_CERT":"需要","NO_CERT":"无需普通证书","UNKNOWN":"无法判断"}.get(result,result), "33" if result=="UNKNOWN" else "36"))
    if result == "NO_CERT": print("  说明      " + str(detail))
    if result == "UNKNOWN":
        raise ValueError("无法安全判断证书需求：" + detail)
    sni = _get_sni(config)
    if result == "NO_CERT":
        c=config.get("cert_config")
        try:
            mode=_panel_cert_mode(c) if c is not None else ""
        except ValueError as exc:
            raise ValueError(f'该入站无需证书，但面板配置无效：{exc}。请移除 cert_config，或将其设为 {{"cert_mode":"none"}}。') from exc
        if mode not in ("","none") or (not mode and c and (c.get("cert_file") or c.get("cert_content"))):
            raise ValueError("该入站无需证书，但面板下发了启用的 cert_config，请先移除以防后端额外申请")
        if c is not None and "cert_mode" in c and not mode:
            print('  cert_config.cert_mode 为空。此节点无需证书，将继续配置。\n  建议移除 cert_config 或将 cert_mode 设为 "none"。', file=sys.stderr)
        return False,sni
    # 面板 cert_config 优先于本地 cert 配置，必须确认字段完整且域名匹配。
    panel_cert, panel_mode = _active_panel_cert(config, sni)
    if panel_cert:
        c=config["cert_config"]
        if config.get("protocol")=="vmess" and panel_mode=="self": raise ValueError("VMess 不使用自签证书")
        check_panel_pair(c,panel_mode,sni or c.get("domain",""))
        print(ui_tint(f"  面板证书配置已核对（{panel_mode}），跳过本地申请。","32"))
        print("  请在启动后确认实际签发或加载结果。")
        return False, sni
    return True, sni

def _ask_cert_domain(default_domain, mode, previous_domain=""):
    expected_name=default_domain
    if not default_domain and previous_domain:
        default_domain=previous_domain
        print(ui_tint("  面板未提供可用域名。按回车沿用原证书域名，或输入新域名。","33"))
    if not default_domain:
        print(ui_tint("  未识别到可用域名。请手动输入，或在面板设置 SNI。","33"))
    while True:
        domain = ask(f"  证书域名 [{default_domain or '必填'}]： ", default_domain)
        if not domain:
            print("  证书域名不能为空，请重新输入。按 Ctrl+C 可取消。")
            continue
        try:
            check_domain(domain, mode)
        except ValueError as exc:
            print(f"  {exc}，请重新输入。")
            continue
        if expected_name and not _domain_covers_sni(domain, expected_name):
            print(
                f"  证书域名  {domain}\n  节点 SNI  {default_domain}\n"
                "  域名不匹配。请填写与 SNI 一致的域名。\n  支持通配符时，也可填写能覆盖该 SNI 的一级通配符域名。"
            )
            continue
        return domain

def make_cert(node_id, default_domain="",protocol="",explicit_sni="",previous_domain=""):
    # 只提示已有证书，须由用户明确选择后才使用。
    existing_dir = cert_dir / str(node_id)
    existing_cert = existing_dir / "fullchain.pem"
    existing_key = existing_dir / "privkey.pem"
    if default_domain and existing_cert.is_file() and existing_key.is_file():
        try:
            validate_pair(existing_cert,existing_key,default_domain,86400)
        except (ValueError, OSError, subprocess.SubprocessError):
            print("  现有证书未通过校验，请重新配置。\n  请核对私钥、证书有效期（至少还需 24 小时）和 SNI。")
        else:
            print(f"  节点 {node_id} 已有符合 SNI 的证书，不会自动复用。\n  如需使用，请选择 4 并指定文件。")
    print()
    ui_heading(f"节点 {node_id} 的证书设置")
    if default_domain:
        print(("  面板 SNI  " if explicit_sni else "  节点地址  ")+ui_tint(default_domain,"1"))
        print()
    ui_item(1, "HTTP-01 自动申请")
    print("      域名须指向本机。公网 TCP 80 须直达\n      或转发至本机验证端口。")
    ui_item(2, "DNS-01 自动申请")
    print("      需要 DNS 服务商的 API 凭据，无需开放 80 端口。")
    ui_item(3, "自签名证书")
    print("      VMess 不能使用自签名证书，请选 1、2 或 4。" if protocol=="vmess" else
          "      严格校验时，客户端需提前信任此证书。")
    ui_item(4, "使用已有证书和私钥")
    print("      请填写宿主机上的证书和私钥绝对路径。")
    while True:
        mode = ask("\n  请选择证书方式 [1]： ", "1")
        if mode in {"1", "2"} and is_ip_name(default_domain):
            if explicit_sni:
                print("  面板 SNI 为 IP，无法用所选方式申请。\n  请选 4 使用已有 IP 证书，或将 SNI 改为域名后再申请。")
                continue
            print("  面板只返回了 IP，请确认客户端使用所填域名作为 SNI。")
            default_domain = ""
        if mode in {"1", "2", "3", "4"}:
            break
        print("  无效选项，请输入 1–4。")
    if mode == "1":
        domain = _ask_cert_domain(default_domain, "http", previous_domain)
        port = ask("  HTTP-01 本机监听端口 [80]： ", "80")
        if any(ord(ch)>127 for ch in port) or not port.isdecimal() or len(port)>5 or not (1 <= int(port) <= 65535):
            raise ValueError("HTTP-01 验证端口无效，请输入 1–65535 的整数。")
        email = ask("  ACME 通知邮箱（可留空）： ", "")
        cert = {
            "cert_mode": "http",
            "auto_tls": True,
            "domain": domain,
            "http_port": int(port)
        }
        if email:
            cert["email"] = email
        return cert
    if mode == "2":
        domain = _ask_cert_domain(default_domain, "dns", previous_domain)
        email = ask("  ACME 通知邮箱（可留空）： ", "")
        ui_heading("DNS 服务商")
        ui_item(1, "Cloudflare")
        ui_item(2, "AliDNS")
        provider = ask("\n  请选择 DNS 服务商 [1]： ", "1")
        if provider == "1":
            provider_name = "cloudflare"
            env = {
                "CLOUDFLARE_DNS_API_TOKEN": ask_secret("  Cloudflare API Token（输入时不显示）： ")
            }
        elif provider == "2":
            provider_name = "alidns"
            env = {
                "ALICLOUD_ACCESS_KEY_ID": ask_secret("  AliDNS AccessKey ID（输入时不显示）： "),
                "ALICLOUD_ACCESS_KEY_SECRET": ask_secret("  AliDNS AccessKey Secret（输入时不显示）： ")
            }
        else:
            raise ValueError("无效的 DNS 服务商编号，请输入 1 或 2。")
        if not domain or any(not v for v in env.values()):
            raise ValueError("DNS-01 的域名和 API 凭据不能为空")
        cert = {
            "cert_mode": "dns",
            "auto_tls": True,
            "domain": domain,
            "dns_provider": provider_name,
            "dns_env": env
        }
        if email:
            cert["email"] = email
        return cert
    if mode == "3":
        if protocol=="vmess": raise ValueError("VMess 订阅采用严格证书校验，请选择受信任证书。")
        domain = _ask_cert_domain(default_domain, "self", previous_domain)
        return {
            "cert_mode": "self",
            "domain": domain
        }
    if mode == "4":
        source_cert = ask("  宿主机证书文件绝对路径： ")
        source_key = ask("  宿主机私钥文件绝对路径： ")
        if not source_cert or not source_key:
            raise ValueError("证书和私钥路径不能为空")
        cert_src = pathlib.Path(source_cert)
        key_src = pathlib.Path(source_key)
        if not cert_src.is_absolute() or not key_src.is_absolute():
            raise ValueError("证书和私钥均须使用宿主机绝对路径（以 / 开头）")
        if not cert_src.is_file() or not key_src.is_file():
            raise ValueError("证书或私钥文件不存在")
        validate_pair(cert_src,key_src,default_domain)
        target = cert_dir / str(node_id)
        target.mkdir(parents=True, exist_ok=True)
        cert_target = target / "fullchain.pem"
        key_target = target / "privkey.pem"
        for source,dest in ((cert_src,cert_target),(key_src,key_target)):
            if source.resolve()!=dest.resolve():
                shutil.copyfile(source,dest)
        cert_target.chmod(0o644)
        key_target.chmod(0o600)
        validate_pair(cert_target,key_target,default_domain)
        print("  已校验证书和私钥副本。原证书续期后，请重新导入。")
        return {
            "cert_mode": "file",
            "cert_file": f"/etc/xboard-node/certs/{node_id}/fullchain.pem",
            "key_file": f"/etc/xboard-node/certs/{node_id}/privkey.pem"
        }
    raise ValueError("无效的证书方式")
def read_config(path):
    raw=path.read_text()
    try: return json.loads(raw)
    except ValueError:
        try:
            import yaml
            return yaml.safe_load(raw)
        except ImportError:
            try:
                from ruamel.yaml import YAML
                return YAML(typ="safe").load(raw)
            except ImportError: sys.exit("手写 YAML 请安装 python3-yaml 或 python3-ruamel.yaml。脚本生成的 JSON 无需此依赖。")
            except Exception: sys.exit("YAML 解析失败，原文件未改动。")
        except Exception: sys.exit("配置格式错误，请检查 JSON 或 YAML。")
def effective_cert(cfg,inst,node):
    if node.get("cert") is not None: return dict(node["cert"])
    local=dict(inst.get("cert") or {})
    if inst is cfg: return local
    explicit=any(local.get(k) for k in ("cert_mode","cert_file","cert_content"))
    for k,v in (cfg.get("cert") or {}).items():
        if k=="cert_dir" or (k=="auto_tls" and explicit): continue
        if not local.get(k): local[k]=v
    return local
def previous_cert_domain(path, base, node_id):
    # Xboard-Node 的配置以面板地址和节点 ID 标识节点，不从其他实例借用名称。
    if path.is_symlink() or not path.is_file():
        return ""
    try:
        old=read_config(path)
        matches=[]
        for inst in old.get("instances") or [old]:
            panel=inst.get("panel") or {}
            if inst.get("machine") or str(panel.get("url") or "").rstrip("/")!=base.rstrip("/"):
                continue
            for n in inst.get("nodes") or [{}]:
                nid=n.get("node_id",panel.get("node_id"))
                if type(nid) is int and nid==node_id:
                    cert=effective_cert(old,inst,n)
                    matches.append(node_hostname((cert or {}).get("domain")))
        if len(matches)==1 and matches[0] and not is_ip_name(matches[0]):
            return matches[0]
    except (OSError,ValueError,TypeError,AttributeError,SystemExit):
        pass
    return ""


def status_check():
    cfg=read_config(config_dir/"config.yml")
    if not isinstance(cfg,dict): raise ValueError("config.yml 顶层必须是对象")
    groups=cfg.get("instances")
    if groups is not None and not isinstance(groups,list): raise ValueError("instances 必须是实例列表。")
    failed=0
    has_machine=False
    listeners = []
    for idx,inst in enumerate(groups or [cfg],1):
        if not isinstance(inst,dict) or not isinstance(inst.get("kernel",{}),dict): raise ValueError(f"实例 {idx} kernel 无效")
        kind=(inst.get("kernel") or {}).get("type") or (cfg.get("kernel") or {}).get("type") or "singbox"
        panel=inst.get("panel") or {}
        if not isinstance(panel,dict): raise ValueError("panel 应为对象")
        machine=inst.get("machine") is not None
        has_machine=has_machine or machine
        nodes=inst.get("nodes")
        if nodes is not None and not isinstance(nodes,list): raise ValueError("nodes 应为列表")
        for n in nodes or [{}]:
            if not isinstance(n,dict): raise ValueError("无效节点")
            # 机器模式由后端发现节点，遗留的普通节点 ID 和 Token 不代表当前绑定。
            nid=None if machine else n.get("node_id",panel.get("node_id"))
            subject="机器模式" if machine else f"节点 {nid}"
            cert=effective_cert(cfg,inst,n)
            try:
                local_mode=_panel_cert_mode(cert,local=True)
                print()
                ui_heading(f"实例 {idx}  {subject}")
                print(f"  运行内核  {kind}\n  本地证书  {local_mode or '未指定'}")
                if local_mode in ("file","content"): check_panel_pair(cert,local_mode,cert.get("domain",""))
                if machine:
                    print("  检查范围  仅完成本地检查\n  远端状态  机器模式无法通过普通节点接口核实。")
                    failed+=1
                    continue
                if not nid or not panel.get("url") or not panel.get("token"):
                    print("  检查范围  仅完成本地检查\n  远端状态  缺少面板凭据或节点 ID，无法核实。")
                    failed+=1
                    continue
                remote=get_node_config(panel["url"],panel["token"],nid,n.get("node_type") if nodes else panel.get("node_type"))
                actual=select_kernel(remote,kind)
                if actual!=kind: raise ValueError("XHTTP 需要切换到 Xray")
                print("  面板协议 ",remote.get("protocol"),"\n  面板 TLS ",remote.get("tls","默认"))
                need,sni=requires_local_cert(remote,actual)
                reserve_listener(listeners, nid, remote["protocol"], remote,
                                 remote.get("listen_ip") if actual == "xray" else "::")
                pc=remote.get("cert_config") or {}
                if decide_certificate(remote,actual)[0]=="NO_CERT":
                    if local_mode not in ("","none"): raise ValueError("无需普通证书，但本地仍启用了证书")
                    continue
                active=cert if need else pc
                mode=_panel_cert_mode(active,local=need)
                if need:
                    # 向导在只有节点 IP、没有显式 SNI 时允许手填签发域名。
                    if mode in ("http","dns") and is_ip_name(sni) and not panel_names(remote)[0]:
                        sni=cert.get("domain") or sni
                    _active_panel_cert({"cert_config":cert},sni,local=True)
                    check_panel_pair(cert,mode,sni or cert.get("domain",""))
                print("  证书来源 ", "本地" if need else "面板",mode,"\n  校验名称 ",sni or active.get("domain") or "未指定")
                if mode in ("self","http","dns"):
                    cache=cert.get("cert_dir")
                    if not cache:
                        base=(inst.get("kernel") or {}).get("config_dir")
                        if not base and groups and len(groups)>1: raise ValueError("未显式指定多实例缓存目录，不能安全推断路径")
                        base=pathlib.Path(base or "/etc/xboard-node")
                        if n.get("cert") is not None and n.get("kernel") is None: base=base/f"node-{nid}"
                        cache=str(pathlib.Path((n.get("kernel") or {}).get("config_dir") or base)/"certs")
                    sub=pathlib.Path(cache)
                    if sub.is_absolute(): sub=sub.relative_to("/etc/xboard-node")
                    folder=(config_dir/sub).resolve()
                    folder.relative_to(config_dir.resolve())
                    pair=[folder/"cert.pem",folder/"key.pem"]
                    if any(p.exists() for p in pair):
                        validate_pair(*pair,sni or active.get("domain",""))
                        print("  缓存证书  校验通过，已核对私钥、有效期及提供的名称。")
                    else:
                        print("  缓存证书  暂无可核对的证书，请在节点启动后确认签发结果。")
                        failed+=1
            except Exception as exc:
                failed+=1
                print(f"  {subject} 检查未通过。\n  原因      {exc}",file=sys.stderr)
    if failed and has_machine: raise ValueError(f"\n  {failed} 项需要核对，未修改配置。")
    if failed: raise ValueError(f"\n  {failed} 个节点需要核对，未修改配置。")

if kernel=="check":
    try: status_check()
    except Exception as e: sys.exit(str(e))
    sys.exit(0)

try:
    kernels=[]
    # 每次重新生成配置时，面板地址和 Token 均由用户重新输入。
    panel_url = ask("  面板地址（http:// 或 https://）： ")
    if not panel_url or not panel_url.startswith(("http://", "https://")):
        raise ValueError("面板地址必须以 http:// 或 https:// 开头")
    validate_panel_url(panel_url)
    panel_token = ask("  请输入面板 Token：")
    if not panel_token:
        raise ValueError("Token 不能为空")
    # 节点数量默认 1。
    count_text = ask("  请输入节点数量（1–30）[1]： ", "1")
    if any(ord(ch)>127 for ch in count_text) or not count_text.isdecimal() or len(count_text)>2 or not (1 <= int(count_text) <= 30):
        raise ValueError("节点数量必须为 1–30")
    count = int(count_text)
    node_ids = []
    nodes = []
    listeners = []
    for i in range(count):
        while True:
            node_text = ask(f"  请输入第 {i+1} 个节点 ID： ")
            if not node_text or any(ord(ch)>127 for ch in node_text) or not node_text.isdecimal() or len(node_text)>19 or not 0 < int(node_text) <= 2**63-1:
                print("  节点 ID 须为正整数，最大为 9223372036854775807。")
                continue
            node_id = int(node_text)
            if node_id in node_ids:
                print("  此节点 ID 已填写，请输入其他 ID。")
                continue
            break
        node_ids.append(node_id)
        node = {"node_id": node_id}
        print(ui_tint(f"\n  正在从 Xboard 查询节点 {node_id} 的配置…","36"))
        node_config = get_node_config(panel_url, panel_token, node_id)
        chosen=select_kernel(node_config,kernel)
        protocol=node_config["protocol"]
        label={"hysteria":"Hysteria 2（HY2）" if node_config.get("version")==2 else "Hysteria 1",
               "tuic":"TUIC","anytls":"AnyTLS","vmess":"VMess","trojan":"Trojan","shadowsocks":"Shadowsocks"}.get(protocol,protocol.upper())
        if protocol=="vless" and node_config.get("tls")==2: label="VLESS REALITY"
        print("  节点协议  "+ui_tint(label,"1"))
        kernels.append(chosen)
        need_cert, default_sni = requires_local_cert(node_config, chosen)
        reserve_listener(listeners, node_id, node_config["protocol"], node_config,
                         node_config.get("listen_ip") if chosen == "xray" else "::")
        explicit_sni = panel_names(node_config)[0]
        if need_cert and not explicit_sni and (not default_sni or is_ip_name(default_sni)):
            # 部分面板在带 node_type 的同节点响应内才包含 SNI，补查一次，只读取名称。
            try:
                hint = get_node_config(panel_url, panel_token, node_id, node_config["protocol"], timeout=4)
            except ValueError:
                hint = {}
            if same_endpoint(node_config, hint):
                name, fallback = panel_names(hint)
                if fallback and not is_ip_name(fallback):
                    explicit_sni, default_sni = name, fallback
        panel_cert=node_config.get("cert_config") or {}
        if need_cert and node_config.get("auto_tls") is True and node_config.get("domain"):
            domain=node_config["domain"]
            check_domain(domain,"http")
            if not _domain_covers_sni(domain,default_sni) or domain.startswith("*."):
                raise ValueError("auto_tls 域名与 SNI 不符或为通配符")
            cert={"cert_mode":"http","domain":domain}
        else:
            previous_domain=""
            if need_cert and not explicit_sni and (not default_sni or is_ip_name(default_sni)):
                previous_domain=previous_cert_domain(config_dir/"config.yml",panel_url,node_id)
            cert=make_cert(node_id,default_sni,node_config.get("protocol"),explicit_sni,previous_domain) if need_cert else {}
        # 后端 applyNodeCert 从本地继承 cert_dir。只隔离缓存，不复制面板凭据或指定本地签发方式。
        identity=cert if need_cert else panel_cert
        mode=_panel_cert_mode(identity)
        if need_cert or mode in {"self","http","dns","file","content"}:
            fields=[panel_url.rstrip("/"),node_id,default_sni,identity.get("domain"),
                    mode,identity.get("cert_file")]
            digest=hashlib.sha256(json.dumps(fields).encode()).hexdigest()[:20]
            cert=dict(cert,cert_dir=f"/etc/xboard-node/certs/runtime/{node_id}/{digest}")
            if mode in ("self","http","dns"):
                cache=config_dir/"certs"/"runtime"/str(node_id)/digest
                if any(q.is_symlink() for q in (cert_dir,cert_dir/"runtime",cache.parent,cache,cache/"cert.pem",cache/"key.pem")):
                    raise ValueError("拒绝使用符号链接证书缓存")
                if (cache/"cert.pem").exists() or (cache/"key.pem").exists():
                    try:
                        check_name=default_sni or identity["domain"]
                        if need_cert and mode in ("http","dns") and not explicit_sni and is_ip_name(default_sni):
                            check_name=identity["domain"]
                        validate_pair(cache/"cert.pem",cache/"key.pem",check_name,86400 if mode=="self" else 0)
                    except (ValueError,subprocess.SubprocessError):
                        print("  缓存证书与私钥、有效期或域名校验未通过。\n  正在清理该节点的证书缓存（cert.pem、key.pem）。")
                        for name in ("cert.pem","key.pem"):
                            if (cache/name).is_file(): (cache/name).unlink()
            node["cert"]=cert
        nodes.append(node)

    def instance(kind,items):
        obj={"panel":{"url":panel_url.rstrip("/"),"token":panel_token},
             "kernel":{"type":kind,"config_dir":"/etc/xboard-node","log_level":"warn"}}
        if len(items)==1:
            n=items[0]
            obj["panel"]["node_id"]=n["node_id"]
            if n.get("cert"): obj["cert"]=n["cert"]
            # 混合内核拆分为独立实例，按节点隔离 config_dir。
            if count>1: obj["kernel"]["config_dir"]+=f"/node-{n['node_id']}"
        else:
            obj["nodes"]=items
        return obj
    if len(set(kernels))==1:
        data=instance(kernels[0],nodes)
    else:
        data={"instances":[instance(k,[n]) for k,n in zip(kernels,nodes)]}

    output = config_dir / "config.yml"
    # JSON 是 YAML 语法的合法子集；先写临时文件，完整成功后原子替换。
    fd, tmp_name = tempfile.mkstemp(prefix="config.yml.", suffix=".tmp", dir=str(config_dir))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, indent=2, allow_nan=False)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp_name, 0o600)
        os.replace(tmp_name, output)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
except Exception as e:
    print(f"\n  配置生成失败。\n  原因      {e}", file=sys.stderr)
    sys.exit(1)
PY
}

# -------------------- 备份功能 --------------------
backup_all() { xb_locked _backup_all; }
_backup_all() (
    require_tools tar date flock mktemp ln python3 timeout cmp find stat sort sha256sum || return 1
    exec 9<"$PROJECT_DIR" || return 1
    flock -n 9 || { red "项目正在变更，请稍后再备份。"; return 1; }
    check_project || return 1
    local initial_files current_files
    initial_files="$(restore_target_state)" || return 1
    config_state || { red "配置无效，拒绝生成不可恢复的备份。"; return 1; }
    check_local_cert_refs "$PROJECT_DIR/config/config.yml" || yellow "  本地证书检查未通过。"$'\n'"  备份可用于手动修复，恢复后不一定能直接运行。"
    local unsafe_entry
    unsafe_entry="$(find "$PROJECT_DIR/config" \( -type l -o \( ! -type f ! -type d \) -o -type f -links +1 \) -print -quit)" || return 1
    [[ -z "$unsafe_entry" ]] || { red "配置目录存在符号链接、硬链接或特殊文件，请先处理后再备份。"$'\n'"  路径  $unsafe_entry"; return 1; }
    local stamp archive draft
    stamp="$(date +%Y%m%d-%H%M%S-%N)" || return 1
    archive="$PROJECT_DIR/backup/xboard-node-backup-${stamp}.tar.gz"
    check_managed_paths backup || return 1
    mkdir -p "$PROJECT_DIR/backup" && chmod 700 "$PROJECT_DIR/backup" || return 1
    local -a backup_items=(compose.yml config)
    if xb_root_mount "$PROJECT_DIR"; then
        safe_regular "$PROJECT_DIR/sing_origin.json" || return 1
        backup_items+=(sing_origin.json)
    fi
    draft="$(mktemp "$PROJECT_DIR/backup/.partial.XXXXXXXX")" || return 1
    trap 'rm -f -- "$draft"' EXIT
    trap 'exit 130' INT TERM HUP
    timeout --kill-after=10s 600s tar -czf "$draft" -C "$PROJECT_DIR" "${backup_items[@]}" &&
        validate_backup_archive "$draft" create >/dev/null &&
        timeout --kill-after=5s 120s tar -xOzf "$draft" compose.yml | cmp -s - "$PROJECT_DIR/compose.yml" &&
        timeout --kill-after=5s 120s tar -xOzf "$draft" config/config.yml | cmp -s - "$PROJECT_DIR/config/config.yml" && chmod 600 "$draft" || {
            red "备份写入或校验失败，未生成正式备份包。"; return 1;
        }
    current_files="$(restore_target_state)" || return 1
    [[ "$current_files" == "$initial_files" ]] || { red "备份期间配置目录发生变化，未发布备份包。"; return 1; }
    # 同目录创建硬链接，归档完整后才对恢复菜单可见，同名文件不会被覆盖。
    ln -T -- "$draft" "$archive" || { red "无法保存备份，请检查文件系统及同名文件。"; return 1; }
    green "  备份完成，校验通过。"
    echo "  $archive"
    echo
    ui_heading "备份内容"
    echo "  compose.yml（容器配置）"
    echo "  config/（节点配置、证书和 DNS 文件）"$'\n'"  旧版项目若挂载了根目录的 sing_origin.json，也会一并备份。"$'\n'"  备份可能含 Token 和私钥，请妥善保管。"
)

# -------------------- DNS 管理 --------------------
dns_status() {
    local current
    current="$(dns_value current)" || { red "无法读取当前 DNS 配置。"; return 1; }
    if [[ "$current" != unconfigured ]] && ! xb_root_mount "$PROJECT_DIR" && ! check_compose_mounts >/dev/null; then
        red "  DNS 配置或 Compose 挂载检查未通过，请核对上方原因。"; return 1
    fi
    if [[ "$current" == unconfigured ]]; then
        ui_field "DNS 配置" "尚未配置" 33
    elif [[ "$current" == system ]]; then
        ui_field "DNS 配置" "使用宿主机的系统 DNS" 36
    else
        ui_field "DNS 配置" "已启用自定义 DNS" 32
        ui_field "当前地址" "$current" 1
    fi
}

set_custom_dns() { xb_locked _set_custom_dns; }
_set_custom_dns() {
    local current
    if ! current="$(dns_value prompt)"; then
        yellow "  无法确认当前 DNS 配置，请输入新 IP。此处没有默认值。"
        read -r -p "  请输入 DNS 解锁 IP： " DNS_IP || return 1
        [[ -n "$DNS_IP" ]] || return 1
    else
        [[ "$current" =~ ^[0-9a-fA-F:.]+$ ]] || current="1.1.1.1"
        read -r -p "  请输入 DNS 解锁 IP [${current}]： " DNS_IP || return 1
        DNS_IP="${DNS_IP:-$current}"
    fi
    DNS_IP="$(normalize_dns_ip "$DNS_IP")" || {
        red "DNS IP 无效，请输入有效的 IPv4 或 IPv6 地址。"
        return 1
    }
    CUSTOM_DNS_ENABLED=yes
    transaction change_dns
}

disable_custom_dns() { xb_locked _disable_custom_dns; }
_disable_custom_dns() {
    local answer
    read -r -p "  改用宿主机的系统 DNS。配置变化时会重建运行中的容器。"$'\n'"  停用自定义 DNS（回车取消）？ [y/N]： " answer || return 0
    [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]] || return 0
    DNS_IP=""
    CUSTOM_DNS_ENABLED=no
    transaction change_dns
}

manage_custom_dns() {
    local choice
    check_project configured || return 1
    require_tools python3 cmp || return 1
    require_docker || return 1
    while true; do
        echo
        ui_heading "自定义 DNS 解锁 IP"
        dns_status || true
        echo
        ui_item 1 "设置或修改 DNS 解锁 IP"
        ui_item 2 "切换到系统 DNS"
        ui_item 0 "返回主菜单"
        echo
        read -r -p "  请选择 [0-2]： " choice || return 1
        case "$choice" in
            1) set_custom_dns || red "未能应用自定义 DNS，请核对输入的 IP 和配置检查结果。"; pause ;;
            2) disable_custom_dns || red "未能切换到系统 DNS，请核对宿主机解析文件和容器挂载。"; pause ;;
            0) return 0 ;;
            *) red "无效选项，请输入 0–2。"; pause ;;
        esac
    done
}

verify_dns_container() {
    local id state
    if [[ -n "$tracked_id" ]] && id="$(managed_container_id)" && [[ "$id" == "$tracked_id" ]] &&
       state="$(timeout --kill-after=3s 15s docker inspect -f '{{.State.Status}}' "$id")" &&
       [[ "$state" == running ]]; then
        return 0
    fi
    if [[ -z "$tracked_id" || "${id:-}" != "$tracked_id" ]]; then instance_conflict=yes; fi
    red "DNS 核验未通过。容器实例或运行状态已变化，无法确认结果。"
    return 1
}

change_dns() {
    local expected=/etc/resolv.conf
    if ! xb_root_mount "$PROJECT_DIR" && ! check_compose_mounts >/dev/null; then
        yellow "  原挂载检查未通过，将尝试重新生成。"$'\n'"  如本次操作失败，回滚后仍需检查原挂载。"
    fi
    local stage="$work/staged" plan
    tx_stage "$stage" || return 1
    ( PROJECT_DIR="$stage"
      if xb_root_mount "$stage"; then xb_prepare_import || exit 1; fi
      sync_dns
    ) || return 1
    local -a items=(compose.yml config/config.yml config/sing_origin.json config/xray_origin.json config/unlock-resolv.conf)
    if xb_root_mount "$work/old"; then items+=(sing_origin.json); fi
    # 使用和提交相同的比较逻辑，在停容器之前排除重复保存及外部修改。
    plan="$(tx_patch plan "$stage" "${items[@]}")" || return 1
    case "$plan" in
        unchanged) blue "  DNS 配置未变，未重建容器。"; return 0 ;;
        changed) ;;
        *) red "无法确认 DNS 配置变化，操作已取消。"; return 1 ;;
    esac
    if [[ "$original" == running ]]; then
        blue "  正在重建 Xboard-Node 容器，随后将核验 DNS 配置…"
        tx_stop_original || return 1
    else
        verify_original_container || return 1
    fi
    tx_patch commit "$stage" "${items[@]}" || return 1
    if [[ "$original" == running ]]; then
        apply_container || return 1
        if [[ "$CUSTOM_DNS_ENABLED" == yes ]]; then expected="$PROJECT_DIR/config/unlock-resolv.conf"; fi
        cp -- "$expected" "$work/resolv.expected" || return 1
        verify_dns_container || return 1
        timeout --kill-after=3s 15s docker exec "$tracked_id" cat /etc/resolv.conf > "$work/resolv.actual" || return 1
        verify_dns_container || return 1
        if ! python3 -I - "$work/resolv.expected" "$work/resolv.actual" <<'PY_RESOLV_COMPARE'
import ipaddress,sys,pathlib
def parse(p):
    rows=[]
    for line in pathlib.Path(p).read_text().splitlines():
        row=line.split('#',1)[0].split(';',1)[0].split()
        if not row:continue
        if row[0]=='nameserver':
            if len(row)!=2:raise ValueError('无效 nameserver')
            row[1]=str(ipaddress.ip_address(row[1]))
        rows.append(row)
    return rows
sys.exit(0 if parse(sys.argv[1])==parse(sys.argv[2]) else 1)
PY_RESOLV_COMPARE
        then
            if [[ "$CUSTOM_DNS_ENABLED" == no ]] && ! cmp -s "$expected" "$work/resolv.expected"; then
                yellow "  核验期间宿主机的 resolv.conf 已变化，当前结果无法确认。"$'\n'"  请重新核对容器内的 DNS 配置。"
                return 0
            fi
            red "DNS 核验未通过。容器内的 resolv.conf 与目标配置不一致。"; return 1
        fi
        green "  容器已重建，容器内的 resolv.conf 与目标配置一致。"
        ui_note 36 "说明" "实际使用的上游 DNS 仍需通过节点流量验证。"
    else
        green "  DNS 配置已保存。节点未运行，将在下次启动时生效。"
    fi
}

# -------------------- 高级功能 --------------------
show_version() {
    ui_field "脚本版本" "Xboard-Node ${SCRIPT_VERSION}"
    if command -v docker >/dev/null 2>&1; then
        local image_name image_id
        image_name="$(timeout --kill-after=2s 5s docker inspect --type container --format '{{.Config.Image}}' "$CONTAINER" 2>/dev/null || true)"
        ui_field "容器镜像" "${image_name:-未查到镜像信息}"
        if image_id="$(timeout --kill-after=2s 5s docker inspect --type container --format '{{.Image}}' "$CONTAINER" 2>/dev/null)" && [[ -n "$image_id" ]]; then
            printf '  容器使用的镜像 ID\n    %s\n' "$image_id"
        fi
        if image_id="$(timeout --kill-after=2s 5s docker image inspect "$IMAGE" --format '{{.Id}}' 2>/dev/null)" && [[ -n "$image_id" ]]; then
            printf '  本地标签镜像 ID\n    %s\n' "$image_id"
        fi
    fi
}

# 查看和恢复共用同一顺序。按实际修改时间倒序，修改时间相同则按文件名倒序。
backup_rows() {
    LC_ALL=C find "$1" -maxdepth 1 -type f \( -name '*.tar.gz' -o -name '*.tgz' \) \
        ! -name '.*' ! -name '*[[:cntrl:]]*' -printf '%T@\t%f\t%TY-%Tm-%Td %TH:%TM  %s bytes\n' |
        LC_ALL=C sort -nr
}

list_backups() {
    local backup_dir="$PROJECT_DIR/backup"
    check_managed_paths backup || return 1
    ui_field "备份目录" "$backup_dir"
    if [[ ! -d "$backup_dir" ]]; then
        yellow "  暂无备份目录。可选 1 创建首份备份。"
        return 0
    fi
    local listing stamp name summary
    listing="$(backup_rows "$backup_dir")" || return 1
    if [[ -z "$listing" ]]; then yellow "  该目录下没有备份包。"; return 0; fi
    while IFS=$'\t' read -r stamp name summary; do
        printf '  %s\n    %s\n' "$summary" "$name"
    done <<< "$listing"
}

validate_backup_archive() {
    timeout --kill-after=10s 600s python3 -I - "$@" <<'PY_BACKUP_VALIDATE'
import pathlib,sys,tarfile,shutil
from pathlib import PurePosixPath
path=sys.argv[1]
creating=len(sys.argv)>2 and sys.argv[2]=="create"
allowed=lambda n: n in ('compose.yml','config','sing_origin.json') or n.startswith('config/')
seen=set(); required={'compose.yml','config/config.yml'}
try:
    with tarfile.open(path,'r:gz') as tf:
        members=[]; total=0; free=shutil.disk_usage(pathlib.Path(path).parent).free
        for member in tf:
            total+=member.size
            if len(members)>=100000 or (not creating and total>free): raise ValueError('归档数量或解压空间超限')
            members.append(member)
        if not members: raise ValueError('备份包为空')
        for m in members:
            q=PurePosixPath(m.name)
            if m.size<0 or any(ord(c)<32 or ord(c)==127 for c in m.name): raise ValueError("无效归档条目")
            if q.is_absolute() or '..' in q.parts: raise ValueError('不安全路径：'+m.name)
            name=str(q)
            if name in ('','.'):
                if not m.isdir() or name in seen: raise ValueError('无效或重复归档根路径')
                seen.add(name)
                continue
            if not allowed(name): raise ValueError('备份包含非管理文件：'+m.name)
            if name in seen: raise ValueError('备份包含重复路径：'+m.name)
            seen.add(name)
            if name=="config" and not m.isdir(): raise ValueError('config 必须是目录')
            if name=="sing_origin.json" and not m.isfile(): raise ValueError("DNS 文件格式异常")
            if not (m.isfile() or m.isdir()): raise ValueError('备份包含链接或特殊文件：'+m.name)
        regular={str(PurePosixPath(m.name)) for m in members if m.isfile()}
        if any(any(str(parent) in regular for parent in PurePosixPath(name).parents) for name in seen): raise ValueError("归档文件与目录路径冲突")
        if not required.issubset(seen): raise ValueError('备份缺少 compose.yml 或 config/config.yml')
        for name in required:
            item=next((m for m in members if str(PurePosixPath(m.name))==name),None)
            if item is None or not item.isfile(): raise ValueError('必需文件不是普通文件：'+name)
        if "sing_origin.json" in regular:
            import json
            entry=next(m for m in members if str(PurePosixPath(m.name))=="sing_origin.json")
            if entry.size>16777216: raise ValueError("根目录 DNS 文件异常大")
            with tf.extractfile(entry) as dns_stream:
                document=json.load(dns_stream)
            servers=document["dns"]["servers"]
            if not isinstance(servers,list) or sum(isinstance(v,dict) and v.get("tag")=="unlock-dns" for v in servers)!=1:
                raise ValueError("根目录 DNS 文件没有唯一的 unlock-dns 标签")
    print('  备份包内的路径和文件类型检查通过。')
except Exception as exc:
    print('备份包校验失败：'+str(exc),file=sys.stderr)
    sys.exit(1)
PY_BACKUP_VALIDATE
}

# 备份和恢复时记录实际覆盖范围。工作目录和备份目录本身不参与比较。
restore_target_state() {
    check_managed_paths config compose.yml || return 1
    local item
    local -a targets=()
    stat -c '%d:%i' -- "$PROJECT_DIR" || return 1
    if [[ -d "$PROJECT_DIR/config" ]]; then check_no_submounts "$PROJECT_DIR/config" || return 1; fi
    for item in compose.yml config sing_origin.json; do
        if [[ -e "$PROJECT_DIR/$item" ]]; then targets+=("$PROJECT_DIR/$item"); fi
    done
    if ((${#targets[@]})); then
        find "${targets[@]}" -xdev -printf '%D:%i:%y:%s:%T@:%C@:%p\0' | LC_ALL=C sort -z | sha256sum
    fi
}

restore_backup() { xb_locked _restore_backup; }
_restore_backup() {
    local choice confirm f; local -a archives=()
    validate_project_path || return 1
    [[ -d "$PROJECT_DIR" ]] || return 1
    check_managed_paths config compose.yml || return 1
    require_tools tar python3 find timeout sort sha256sum || return 1
    local backup_dir="$PROJECT_DIR/backup"
    check_managed_paths backup || return 1
    [[ -d "$backup_dir" ]] || { yellow "  尚无备份目录，请先创建备份。"; return 1; }
    local file base
    local listing
    for file in "$backup_dir"/*.tar.gz "$backup_dir"/*.tgz; do
        [[ -f "$file" && ! -L "$file" ]] || continue
        base="${file##*/}"
        [[ "$base" != *[[:cntrl:]]* ]] || { red "备份文件名含控制字符，停止恢复。"; return 1; }
    done
    listing="$(backup_rows "$backup_dir")" || return 1
    [[ -n "$listing" ]] || { yellow "没有找到可用的备份。"; return 1; }
    local stamp backup_name summary
    while IFS=$'\t' read -r stamp backup_name summary; do
        archives+=("$backup_name")
    done <<< "$listing"
    ui_heading "可用备份（按修改时间从新到旧）"
    local i=1
    for f in "${archives[@]}"; do ui_item "$i" "$f"; ((i+=1)); done
    read -r -p $'\n  请输入备份编号（必填，输入 0 取消）： ' choice || return 1
    [[ "$choice" =~ ^[0-9]{1,9}$ ]] || { red "请输入 1 至 9 位数字，输入 0 可取消恢复。"; return 1; }
    choice=$((10#$choice))
    # 返回 2 表示用户主动取消；上层菜单不应再额外 pause。
    if ((choice==0)); then return 2; fi
    ((choice<=${#archives[@]})) || { red "备份编号超出范围。"; return 1; }
    local archive="$backup_dir/${archives[$((choice-1))]}"
    safe_regular "$archive" || { red "备份文件类型、归属、链接或权限异常。"; return 1; }
    local selected_stamp
    selected_stamp="$(stat -c '%d:%i:%s:%y:%z' -- "$archive")" || return 1
    local initial_target
    initial_target="$(restore_target_state)" || return 1
    validate_backup_archive "$archive" || return 1
    read -r -p "  所选备份"$'\n'"    ${archive##*/}"$'\n'"  将覆盖 compose.yml 和 config/（配置、证书及 DNS）。"$'\n'"  config/ 中未包含在备份内的文件也将被移除。"$'\n'"  backup/ 下的备份包会保留。"$'\n'"  确认恢复？[y/N]： " confirm || return 1
    [[ "$confirm" == RESTORE || "$confirm" =~ ^[Yy]([Ee][Ss])?$ ]] || return 2
    require_docker || return 1
    transaction restore_files "$archive" "$selected_stamp" "$initial_target"
}

# 仅恢复并启动时保留归档中公开证书缓存原有的权限，避免后端重写使回滚指纹变化。
# 只处理与已核实的公开证书内容一致的 PEM 缓存，不调整私钥、源文件或其他文件。
prepare_restore_cert_cache() {
    python3 -I - "$1" "$2" "$3" <<'PY_CACHE_MODE'
import hashlib,json,pathlib,re,sys,tarfile
root,archive,manifest=map(pathlib.Path,sys.argv[1:])
pairs=json.loads(manifest.read_text(encoding='utf-8'))
if not pairs: sys.exit(0)
with tarfile.open(str(archive),'r:gz') as tf:
    modes={str(pathlib.PurePosixPath(m.name)):m.mode for m in tf if m.isfile() and m.name.endswith('/cert.pem')}
for source,relative in pairs:
    path=root/relative
    if modes.get(relative)!=0o644: continue
    # 原缓存与备份均为公开证书时才保留原权限，不扩大已有文件的访问范围。
    prior=archive.parent/'old'/relative
    if not prior.is_file() or (prior.stat().st_mode & 0o7777)!=0o644: continue
    data=path.read_bytes()
    if isinstance(source,dict):
        if hashlib.sha256(data).hexdigest()!=source['sha256']: continue
    elif path==root/source or data!=(root/source).read_bytes(): continue
    if not re.fullmatch(rb'(?:\s*-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\r\n]+-----END CERTIFICATE-----\s*)+',data): continue
    path.chmod(modes[relative])
PY_CACHE_MODE
}

restore_files() {
    local tmp="$work/extracted" answer current_target
    current_target="$(restore_target_state)" && [[ "$current_target" == "$3" ]] || {
        red "等待恢复确认期间项目或配置已变化，未覆盖文件。"; return 1
    }
    mkdir "$tmp" || return 1
    if ! safe_regular "$1" || [[ "$(stat -c '%d:%i:%s:%y:%z' -- "$1")" != "$2" ]] ||
       ! timeout --kill-after=10s 600s cp --no-dereference -- "$1" "$work/restore.tar.gz" ||
       ! safe_regular "$work/restore.tar.gz" ||
       [[ "$(stat -c '%d:%i:%s:%y:%z' -- "$1")" != "$2" ]]; then
        red "所选备份已变化或复制失败，取消恢复。"
        return 1
    fi
    validate_backup_archive "$work/restore.tar.gz" || return 1
    timeout --kill-after=10s 600s tar --extract --gzip --file="$work/restore.tar.gz" --directory="$tmp" --no-same-owner --no-same-permissions || return 1
    [[ -f "$tmp/compose.yml" && -f "$tmp/config/config.yml" ]] || return 1
    local unsafe_entry
    unsafe_entry="$(find "$tmp" \( -type l -o \( ! -type f ! -type d \) -o -type f -links +1 \) -print -quit)" || return 1
    [[ -z "$unsafe_entry" ]] || return 1
    ( PROJECT_DIR="$tmp"; xb_prepare_import ) || return 1
    validate_config_file "$tmp/config/config.yml" >/dev/null && check_local_cert_refs "$tmp/config/config.yml" "" "$work/cache-pairs.json" || return 1
    ( PROJECT_DIR="$tmp"; check_compose_mounts ) || return 1
    local prompt="节点未运行。回车或输入 n 仅恢复文件。"$'\n'"  是否同时重建并启动容器？"
    if [[ "$original" == running ]]; then
        prompt="节点正在运行，恢复需要重建容器。回车或输入 n 将取消恢复。"$'\n'"  确认恢复并重建容器？"
    fi
    read -r -p "  $prompt [y/N]： " answer || { red "输入中断，未恢复备份。"; return 1; }
    case "$answer" in
        ""|[Yy]|[Yy][Ee][Ss]|[Nn]|[Nn][Oo]) ;;
        *) red "输入无效，未恢复备份。"; return 1 ;;
    esac
    if [[ "$original" == running ]]; then
        if [[ ! "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then
            yellow "已取消恢复，文件和运行中的容器均未更改。"
            return 0
        fi
    fi
    current_target="$(restore_target_state)" && [[ "$current_target" == "$3" ]] || {
        red "恢复准备期间项目或配置已变化，未覆盖文件。"; return 1
    }
    if [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then
        prepare_restore_cert_cache "$tmp" "$work/restore.tar.gz" "$work/cache-pairs.json" || return 1
    fi
    local -a items=(compose.yml config)
    if [[ "$original" == running ]]; then
        tx_patch precheck "$tmp" "${items[@]}" || return 1
        tx_stop_original || return 1
    else
        verify_original_container || return 1
    fi
    tx_patch commit "$tmp" "${items[@]}" || return 1
    compose config -q || return 1
    if [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then apply_container || return 1; fi
    if [[ "$answer" =~ ^[Yy]([Ee][Ss])?$ ]]; then green "  备份已恢复，容器已启动并通过运行状态检查。"
    else yellow "  已恢复备份文件，尚未启动容器验证。"; fi
}

certificate_status_check() {
    check_project configured || return 1
    require_tools python3 openssl || return 1
    local cfg="$PROJECT_DIR/config/config.yml"
    [[ -f "$cfg" ]] || { yellow "尚未生成配置。"; return 1; }
    node_config_python check || {
        yellow "  请核对上方未确认或未通过的项目。"$'\n'"  只有需要重新生成配置时，才使用主菜单 1。"
        return 1
    }

}

check_image_update() {
    require_docker || return 1
    ui_field "镜像标签" "$IMAGE"
    if timeout --kill-after=5s 60s docker manifest inspect "$IMAGE" >/dev/null 2>&1; then
        green "  远端镜像清单可访问。"
        ui_note 36 "提示" "这里只检查远端清单是否可用，未比较镜像版本。" "选 2 拉取最新镜像。节点未运行时，下次启动生效。"
        return 0
    fi
    if timeout --kill-after=5s 60s docker buildx imagetools inspect "$IMAGE" >/dev/null 2>&1; then
        green "  远端镜像清单可访问。"
        ui_note 36 "提示" "这里只检查远端清单是否可用，未比较镜像版本。" "选 2 拉取最新镜像。节点未运行时，下次启动生效。"
        return 0
    fi
    red "无法读取远端镜像清单，请检查网络、镜像仓库访问权限或镜像标签。"
    return 1
}

version_upgrade_menu() {
    local choice
    while true; do
        echo
        ui_heading "版本与升级"
        show_version
        echo
        ui_item 1 "检查远端镜像是否可用"
        ui_item 2 "升级节点后端"
        ui_item 0 "返回高级功能"
        echo
        read -r -p "  请选择 [0-2]： " choice || return 1
        case "$choice" in
            1) check_image_update || red "未能确认远端镜像清单是否可用。"; pause ;;
            2) update_image || red "后端升级未完成，请核对镜像和容器状态。"; pause ;;
            0) return 0 ;;
            *) red "无效选项，请输入 0–2。"; pause ;;
        esac
    done
}

backup_menu() {
    local rc sub
    while true; do
        echo
        ui_heading "备份与恢复"
        ui_item 1 "备份配置与证书"
        ui_item 2 "查看备份列表"
        ui_item 3 "从备份恢复配置与证书"
        ui_item 0 "返回高级功能"
        echo
        read -r -p "  请选择 [0-3]： " sub || return 1
        case "$sub" in
            1) backup_all || red "未能创建备份，请检查配置和备份目录。"; pause ;;
            2) list_backups || red "备份列表读取失败。"; pause ;;
            3)
                if restore_backup; then
                    pause
                else
                    rc=$?
                    if ((rc != 2)); then
                        red "备份恢复未完成，请核对上方校验结果和容器状态。"
                        pause
                    fi
                fi
                ;;
            0) return 0 ;;
            *) red "无效选项，请输入 0–3。"; pause ;;
        esac
    done
}

advanced_menu() {
    local choice
    while true; do
        echo
        ui_heading "高级功能"
        ui_item 1 "版本与升级"
        ui_item 2 "备份与恢复"
        ui_item 3 "检查协议、TLS 与证书状态"
        ui_item 0 "返回主菜单"
        echo
        read -r -p "  请选择 [0-3]： " choice || return 1
        case "$choice" in
            1) version_upgrade_menu || return $? ;;
            2) backup_menu || return $? ;;
            3) certificate_status_check || red "协议、TLS 与证书检查未全部通过。"; pause ;;
            0) return 0 ;;
            *) red "无效选项，请输入 0–3。"; pause ;;
        esac
    done
}

# -------------------- Docker 管理功能 --------------------
node_preflight() {
    require_tools python3 timeout || return 1
    check_project || return 1
    [[ -f "$PROJECT_DIR/config/config.yml" ]] || { red "节点配置文件不存在"; return 1; }
    config_state || {
        if (($?==1)); then red "节点配置尚未初始化"; else red "节点配置参数无效"; fi
        return 1
    }
    require_docker || return 1
    check_compose_mounts >/dev/null
}
start_node() { xb_locked _start_node "$@"; }
_start_node() {
    node_preflight || return 1
    transaction start_runtime
}

stop_node() { xb_locked _stop_node "$@"; }
_stop_node() {
    validate_project_path || return 1
    require_tools timeout || return 1
    require_docker || return 1
    local id current state rc=0
    id="$(managed_container_id)" || { red "无法核实容器归属"; return 1; }
    [[ -n "$id" ]] || { red "未找到项目容器"; return 1; }
    timeout --kill-after=10s 90s docker stop "$id" || rc=$?
    if ((rc)); then
        if ((rc==124)); then red "停止命令超时"; else red "Docker 停止命令执行失败"; fi
        return 1
    fi
    current="$(managed_container_id)" || { red "无法核实容器归属"; return 1; }
    [[ "$current" == "$id" ]] || { red "停止后容器实例发生变化"; return 1; }
    state="$(timeout --kill-after=2s 8s docker inspect -f '{{.State.Status}}' "$id")" ||
        { red "无法确认停止结果"; return 1; }
    [[ "$state" == exited || "$state" == created ]] || { red "容器未进入停止状态"; return 1; }
}

restart_node() { xb_locked _restart_node "$@"; }
_restart_node() {
    node_preflight || return 1
    transaction restart_runtime
}

# 仅供失败诊断使用。Bash 4 没有内置的微秒时间戳。
operation_timestamp() {
    local now="${EPOCHREALTIME:-}"
    if [[ "$now" =~ ^[0-9]+[.][0-9]+$ ]]; then printf '%s\n' "$now"
    else LC_ALL=C date +%s.%6N 2>/dev/null || :; fi
}

# 只在本次容器启动检查未通过时读取近期日志，提取固定类别后立即丢弃原文。
# 此时尚未回滚，不能等原容器恢复后再从同名容器读取错误。
node_start_diagnostic() {
    local id="$1" since="$2" line reason=""
    if [[ "$(timeout -k 2s 8s docker inspect -f '{{.State.OOMKilled}}' "$id" 2>/dev/null)" == true ]]; then
        red "容器因内存不足被终止"
        return
    fi
    [[ "$since" =~ ^[0-9]+[.][0-9]+$ ]] || return 0
    while IFS= read -r line; do
        case "$line" in
            *'failed to load config'*|*'failed to normalize'*|*'startup layout validation failed'*|\
            *'failed to start health check listener'*|*'node service exited with error'*|\
            *'machine instance exited with error'*|*'failed to start kernel'*|*'level=error'*|*'level=ERROR'*) ;;
            *) continue ;;
        esac
        case "$line" in
            *'address already in use'*) reason='监听端口已被占用' ;;
            *'permission denied'*) reason='服务运行权限不足' ;;
            *'no such host'*) reason='域名解析失败' ;;
            *'network is unreachable'*) reason='目标网络不可达' ;;
            *[Cc]'onnection refused'*) reason='目标服务拒绝连接' ;;
            *'failed to load config'*) reason='节点配置加载失败' ;;
            *'failed to normalize'*|*'startup layout validation failed'*) reason='节点实例配置异常' ;;
            *'failed to start health check listener'*) reason='健康检查接口启动失败' ;;
        esac
    done < <(timeout -k 1s 4s docker logs --since "$since" --tail 60 "$id" 2>&1)
    if [[ -n "$reason" ]]; then red "$reason"; fi
}

node_verify_runtime() {
    local action="$1" since="$2" id
    id="$(managed_container_id)" || { red "无法核实容器归属"; return 1; }
    [[ -n "$id" ]] || { red "未找到项目容器"; return 1; }
    if [[ -n "$tracked_id" && "$tracked_id" != "$id" ]]; then
        instance_conflict=yes
        red "容器实例在核验期间发生变化"; return 1
    fi
    tracked_id="$id"
    if [[ "$action" == restart && "$id" == "$original_id" ]]; then
        red "重启后容器未重新创建"
        return 1
    fi
    if ! wait_container_stable; then
        node_start_diagnostic "$id" "$since"
        return 1
    fi
}

start_runtime() {
    verify_original_container || return 1
    runtime_dirty=yes
    local result=0 since
    since="$(operation_timestamp)"
    prepare_and_start no || result=$?
    if ((result)); then
        if ((result==124)); then red "启动命令超时"; else red "Compose 启动命令执行失败"; fi
        return 1
    fi
    node_verify_runtime start "$since"
}
restart_runtime() {
    verify_original_container || return 1
    runtime_dirty=yes
    local result=0 since
    since="$(operation_timestamp)"
    prepare_and_start yes never || result=$?
    if ((result)); then
        if ((result==124)); then red "重启命令超时"; else red "Compose 重启命令执行失败"; fi
        return 1
    fi
    node_verify_runtime restart "$since"
}

status_node() {
    require_docker || return 1
    local id
    id="$(managed_container_id)" || return 1
    if [[ -z "$id" ]]; then yellow "未找到当前项目管理的节点容器。"; return 1; fi
    echo
    ui_heading "节点容器状态（Docker）"
    timeout --kill-after=3s 15s docker ps -a --filter "id=$id"
}

logs_node() {
    require_docker || return 1
    ui_heading "节点实时日志"
    local id rc=0 interrupted=0
    id="$(managed_container_id)" || return 1
    [[ -n "$id" ]] || { red "未找到当前项目管理的节点容器。"; return 1; }
    ui_note 36 "提示" "先显示最近 200 行，再跟随新日志。" "按 Ctrl+C 退出日志查看。"
    # interrupted 每次调用都初始化为 0，由 SIGINT 设置。Compose 对 Ctrl+C
    # 可能返回非 130，因此同时检查信号标志和退出码，其余错误原样返回。
    trap 'interrupted=1' INT
    docker logs -f --tail=200 "$id" || rc=$?
    trap - INT
    if ((interrupted || rc==130)); then
        printf '\n  已退出日志查看。\n'
        return 0
    fi
    return "$rc"
}

update_image() { xb_locked _update_image; }
_update_image() {
    check_project || return 1
    require_docker || return 1
    echo
    ui_note 33 "升级" "确认后将拉取最新镜像。" "$IMAGE" "镜像有更新时，运行中的节点将重建容器并检查运行状态。" "节点未运行时，仅更新镜像，下次启动时生效。"
    config_state || return 1
    read -r -p "  确认升级节点后端？[y/N]： " confirm || return 1
    [[ "$confirm" =~ ^[Yy]([Ee][Ss])?$ ]] || return 0
    transaction upgrade_image
}

upgrade_image() {
    old_image="$original_tag"
    [[ -n "$old_image" ]] || old_image="$original_image"
    [[ -n "$old_image" ]] || {
        red "未找到可回滚的本地镜像，已停止升级。"$'\n'"  请先通过主菜单 2 启动节点，并确认当前镜像存在。"
        return 1
    }
    check_compose_mounts || return 1
    local initial_files
    initial_files="$(stat -c '%d:%i:%s:%y:%z' -- "$PROJECT_DIR/compose.yml" "$PROJECT_DIR/config/config.yml")" || return 1
    printf 'original_image=%s\noriginal_tag=%s\n' "$original_image" "$original_tag" > "$work/images.txt" || return 1
    upgraded=yes
    local result=0
    ( cd "$PROJECT_DIR" && timeout --kill-after=15s 600s docker compose -f compose.yml pull "$SERVICE" ) || result=$?
    expected_tag="$(timeout --kill-after=3s 15s docker image ls --no-trunc --format '{{.ID}}' "$IMAGE")" || return 1
    # A failed pull cannot establish ownership of a changed tag.
    if ((result)); then
        if [[ "$expected_tag" != "$original_tag" ]]; then expected_tag="$original_tag"; fi
        return 1
    fi
    [[ -n "$expected_tag" ]] || return 1
    if [[ "$(stat -c '%d:%i:%s:%y:%z' -- "$PROJECT_DIR/compose.yml" "$PROJECT_DIR/config/config.yml")" != "$initial_files" ]]; then
        red "镜像拉取期间配置发生变化，取消应用并保留外部修改。"
        return 1
    fi
    verify_original_container || return 1
    if [[ "$original" == running && "$expected_tag" == "$original_image" ]]; then
        green "  当前容器已在使用本次拉取的镜像，无需升级。"
        return 0
    fi
    if [[ "$original" != running ]]; then
        green "  镜像已就绪。节点未运行，将在下次启动时生效。"
        return 0
    fi
    runtime_dirty=yes
    prepare_and_start yes || return 1
    wait_container_stable || return 1
    green "  Xboard-Node 后端升级完成，容器运行状态检查通过。"
}

# Recreating the container is handled by the existing restart operation.

validate_config_file() {
    config_state "$1" || { red "配置结构不完整或异常。"; return 1; }
}
# Validate local file-mode references without contacting a panel.
check_local_cert_refs() {
    python3 -I - "$1" "${2:-}" "${3:-}" <<'PY_CERT_REFS'
import hashlib,json,pathlib,re,ssl,sys,time
def effective_cert(cfg,inst,node):
    if node.get("cert") is not None: return dict(node["cert"])
    local=dict(inst.get("cert") or {})
    if inst is cfg: return local
    explicit=any(local.get(k) for k in ("cert_mode","cert_file","cert_content"))
    for k,v in (cfg.get("cert") or {}).items():
        if k=="cert_dir" or (k=="auto_tls" and explicit): continue
        if not local.get(k): local[k]=v
    return local
p=pathlib.Path(sys.argv[1]); root=pathlib.Path(sys.argv[2]) if sys.argv[2] else p.parent
manifest=sys.argv[3] if len(sys.argv)>3 else ''
cache_pairs=[]
def check_san(decoded,name):
    if not name: return
    import ipaddress
    host=name.strip().strip('[]').lower().rstrip('.')
    try: ip=ipaddress.ip_address(host)
    except ValueError: ip=None
    for typ,value in decoded.get("subjectAltName",()):
        if not value or '\x00' in value: continue
        if ip is not None:
            if typ=="IP Address" and ipaddress.ip_address(value)==ip: return
        elif typ=="DNS":
            pattern=value.lower().rstrip('.')
            if pattern==host or (pattern.startswith('*.') and host.endswith(pattern[1:]) and host.count('.')==pattern.count('.')): return
    raise ValueError("文件证书 SAN 不覆盖配置的域名或 IP")
def validate_local_pair(crt,key,name):
    context=ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(str(crt),str(key),password="")
    d=ssl._ssl._test_decode_cert(str(crt))
    if not ssl.cert_time_to_seconds(d['notBefore'])<=time.time()<ssl.cert_time_to_seconds(d['notAfter']):
        raise ValueError('证书不在有效期内')
    check_san(d,name)
try:
 try:cfg=json.loads(p.read_text())
 except ValueError:
  try:import yaml;cfg=yaml.safe_load(p.read_text())
  except ImportError:
   from ruamel.yaml import YAML
   cfg=YAML(typ='safe').load(p.read_text())
 def readpath(v):
  if not isinstance(v,str) or not v: raise ValueError('证书路径缺失')
  q=pathlib.Path(v)
  if q.is_absolute():q=q.relative_to('/etc/xboard-node')
  if '..' in q.parts:raise ValueError('不安全证书路径')
  r=root/q
  if r.resolve()!=r.absolute(): raise ValueError('证书或私钥路径含符号链接')
  r.resolve().relative_to(root.resolve())
  if not r.is_file():raise ValueError('证书/私钥引用文件缺失：'+str(q))
  return r
 for inst in cfg.get('instances') or [cfg]:
  for node in inst.get('nodes') or [{}]:
   cert=effective_cert(cfg,inst,node)
   mode=str(cert.get('cert_mode') or '').strip().lower()
   if not mode:
    if cert.get('auto_tls'): mode='http'
    elif cert.get('cert_content') and cert.get('key_content'): mode='content'
    elif cert.get('cert_file') or cert.get('key_file'): mode='file'
    elif cert.get('cert_content') or cert.get('key_content'): raise ValueError('内联证书不完整')
   if mode=='content':
    import tempfile
    with tempfile.TemporaryDirectory() as folder:
     crt,key=[pathlib.Path(folder)/item for item in ('crt','key')]
     crt.write_text(cert.get('cert_content') or '')
     key.write_text(cert.get('key_content') or '')
     validate_local_pair(crt,key,cert.get('domain'))
   elif mode=='file':
    source=readpath(cert.get('cert_file'))
    validate_local_pair(source,readpath(cert.get('key_file')),cert.get('domain'))
   if manifest and mode in ('file','content','') and cert.get('cert_dir'):
    folder=pathlib.Path(cert['cert_dir'])
    if folder.is_absolute():
     try: folder=folder.relative_to('/etc/xboard-node')
     except ValueError: continue
    if '..' in folder.parts: continue
    cached=folder/'cert.pem'
    if not (root/cached).is_file(): continue
    if mode=='file':
     reference=str(source.relative_to(root.parent))
    elif mode=='content':
     reference={'sha256':hashlib.sha256(cert['cert_content'].encode('utf-8')).hexdigest()}
    else:
     # 面板管理时向导仅保存缓存目录。缺失或无效的缓存仍按原流程处理。
     if not re.fullmatch(r'certs/runtime/[0-9]+/[0-9a-f]{20}',folder.as_posix()): continue
     try:
      crt=readpath(str(cached))
      key=readpath(str(folder/'key.pem'))
      validate_local_pair(crt,key,cert.get('domain'))
      reference={'sha256':hashlib.sha256(crt.read_bytes()).hexdigest()}
     except (OSError,ValueError,TypeError,KeyError,OverflowError):
      continue
    cache_pairs.append([reference,str(pathlib.Path('config')/cached)])
 if manifest: pathlib.Path(manifest).write_text(json.dumps(cache_pairs),encoding='utf-8')
except Exception as e:sys.exit('本地证书检查失败：'+str(e))
PY_CERT_REFS
}

edit_config() { xb_locked _edit_config; }
_edit_config() {
    check_project || return 1
    require_tools python3 mktemp sha256sum cmp || return 1
    [[ -f "$PROJECT_DIR/config/config.yml" ]] || {
        red "配置文件不存在，请先生成配置。"
        return 1
    }
    ( exec 9<"$PROJECT_DIR" || exit 1
      flock -n 9 || { red "其他管理操作正在运行"; exit 1; }
      edit_checked
    )
}

edit_checked() (
    local draft before current original_stamp compare_rc
    original_stamp="$(managed_paths_stamp "$PROJECT_DIR/config/config.yml")" || return 1
    before="$(sha256sum "$PROJECT_DIR/config/config.yml")" || return 1
    draft="$(mktemp "$PROJECT_DIR/.edit.XXXXXXXX")" || return 1
    trap 'rm -f -- "$draft"' EXIT
    cp "$PROJECT_DIR/config/config.yml" "$draft" || return 1
    local -a editor
    local parsed
    parsed="$(python3 -I -c 'import shlex,sys
try: args=shlex.split(sys.argv[1])
except ValueError: sys.exit("EDITOR 引号不匹配")
if any(any(c in s for c in "\n\r\0") for s in args): sys.exit("EDITOR 参数包含控制字符")
print("\n".join(args))' "${EDITOR:-nano}")" || return 1
    mapfile -t editor <<< "$parsed"
    if ! command -v "${editor[0]:-}" >/dev/null 2>&1; then editor=(vi); fi
    require_tools "${editor[0]}" || return 1
    yellow "  正在编辑 config/config.yml 的副本。"$'\n'"  保存后，运行中的 Xboard-Node 可能立即重载配置，"$'\n'"  并重启该进程管理的全部节点。本次不保留自动备份。"
    "${editor[@]}" "$draft" || return 1
    if ! safe_regular "$draft" || ! validate_config_file "$draft" >/dev/null; then
        red "配置副本的文件安全检查或格式校验未通过，原配置未修改。"
        return 1
    fi
    check_local_cert_refs "$draft" "$PROJECT_DIR/config" || return 1
    safe_regular "$PROJECT_DIR/config/config.yml" || { red "原配置类型或归属已变化。"; return 1; }
    current="$(sha256sum "$PROJECT_DIR/config/config.yml")" || return 1
    [[ "$current" == "$before" ]] || { red "编辑期间原配置已变化，未覆盖。"; return 1; }
    if cmp -s -- "$draft" "$PROJECT_DIR/config/config.yml"; then
        green "配置未变化。"; return 0
    else
        compare_rc=$?
        if ((compare_rc != 1)); then red "无法比较配置，未保存。"; return 1; fi
    fi
    chmod 600 "$draft" && paths_unchanged "$original_stamp" "$PROJECT_DIR/config/config.yml" &&
        mv -fT -- "$draft" "$PROJECT_DIR/config/config.yml" || return 1
    green "  配置格式检查通过，文件已保存。"
    yellow "  后端可能已自动重载，尚未验证运行状态。"
    yellow "  如需重建容器，请使用主菜单 4。本次不保留自动备份。"
)

show_config() {
    check_project || return 1
    [[ -f "$PROJECT_DIR/config/config.yml" ]] || return 1
    check_managed_paths config/sing_origin.json config/xray_origin.json || return 1
    ui_note 33 "注意" "配置可能含 Token 和密钥，请勿外传。"
    cat "$PROJECT_DIR/config/config.yml" || return 1
    local file
    for file in "$PROJECT_DIR/config/sing_origin.json" "$PROJECT_DIR/config/xray_origin.json"; do
        if [[ -f "$file" ]]; then
            ui_heading "$(basename "$file")"
            cat "$file" || return 1
        fi
    done
}

check_compose_mounts() {
    check_project configured || return 1
    require_tools python3 || return 1
    check_service_definition || return 1
    python3 -I - "$PROJECT_DIR" <<'CHECK' || return 1
import json,sys,pathlib
def read_config(path):
    raw=path.read_text()
    try: return json.loads(raw)
    except ValueError:
        try:
            import yaml
            return yaml.safe_load(raw)
        except ImportError:
            try:
                from ruamel.yaml import YAML
                return YAML(typ="safe").load(raw)
            except ImportError: sys.exit("手写 YAML 请安装 python3-yaml 或 python3-ruamel.yaml。脚本生成的 JSON 无需此依赖。")
            except Exception: sys.exit("YAML 解析失败，原文件未改动。")
        except Exception: sys.exit("配置格式错误，请检查 JSON 或 YAML。")
p=pathlib.Path(sys.argv[1])
try:
    d=read_config(p/"config/config.yml")
except (OSError,ValueError):
    sys.exit("无法读取配置，请检查 config.yml 及 JSON 格式。")
if not isinstance(d,dict):
    sys.exit("config.yml 顶层必须是配置对象。")
instances=d.get("instances")
if instances is not None and not isinstance(instances,list):
    sys.exit("instances 必须是实例列表。")
if not instances:
    if not isinstance(d.get("kernel",{}),dict):
        sys.exit("顶层 kernel 无效。")
    instances=[d]
lines=(p/"compose.yml").read_text().splitlines()
def clean(line): return line.split("#",1)[0].rstrip()
def indent(line): return len(line)-len(line.lstrip())
def block(parent,key):
    found=[i for i in parent if clean(lines[i])]
    if not found: sys.exit("Compose 结构不完整")
    level=min(indent(lines[i]) for i in found)
    heads=[i for i in found if indent(lines[i])==level and clean(lines[i]).strip()==key+":"]
    if len(heads)!=1: sys.exit("无法唯一定位 Compose "+key)
    start=heads[0]
    end=next((i for i in found if i>start and indent(lines[i])<=level),parent.stop)
    return range(start+1,end)
vols=block(block(block(range(len(lines)),"services"),"xboard-node"),"volumes")
mounts=[]
for i in vols:
    line=clean(lines[i]).strip()
    if not line: continue
    if not line.startswith("- "): sys.exit("无法核对长格式挂载")
    mounts.append(line[2:].strip().strip(chr(34)+chr(39)))
if len(mounts)!=len(set(mounts)): sys.exit("Compose 存在重复挂载")
if "./config:/etc/xboard-node" not in mounts:
    sys.exit("缺少 config 目录挂载")
if any(":/etc/xboard-node/" in m or (":/etc/resolv.conf" in m and m not in
        ("./config/unlock-resolv.conf:/etc/resolv.conf:ro","/etc/resolv.conf:/etc/resolv.conf:ro")) for m in mounts):
    sys.exit("存在冲突的配置或 DNS 挂载，未修改文件。")
custom="./config/unlock-resolv.conf:/etc/resolv.conf:ro" in mounts
system="/etc/resolv.conf:/etc/resolv.conf:ro" in mounts
if sum((custom,system))!=1:
    enabled=[name for flag,name in ((custom,"自定义 DNS"),(system,"系统 DNS")) if flag]
    sys.exit("DNS 挂载必须且只能启用一种，当前检测到："+("、".join(enabled) or "无"))
for index,inst in enumerate(instances,1):
    if not isinstance(inst,dict) or not isinstance(inst.get("kernel",{}),dict):
        sys.exit(f"实例 {index} 缺少有效的 kernel 配置。")
    k={**(d.get("kernel") or {}),**{key:value for key,value in inst.get("kernel",{}).items() if value not in ("",None)}}
    k["type"]=k.get("type") or "singbox"
    if k.get("type") not in ("singbox","xray"):
        sys.exit(f"实例 {index} 的 kernel.type 缺失或不受支持。")
    f=k.get("custom_config")
    if f is not None and not isinstance(f,str):
        sys.exit(f"实例 {index} 的 custom_config 应为路径字符串。")
    if f:
        if f != "/etc/xboard-node/"+({"singbox":"sing_origin.json","xray":"xray_origin.json"}[k["type"]]): sys.exit("内核与 DNS 文件路径不一致")
        if not (p/"config"/pathlib.Path(f).name).is_file() or not custom or not (p/"config/unlock-resolv.conf").is_file():
            sys.exit("DNS 文件或挂载不匹配，请通过菜单 9 重新设置")
    elif not system:
        sys.exit("请通过菜单 9 同步系统 DNS")
    print(k["type"],f or "系统 DNS")
CHECK
    check_local_cert_refs "$PROJECT_DIR/config/config.yml" || return 1
    dns_value current >/dev/null || return 1
    green "  Compose 配置及挂载检查通过。"
    echo
    return 0
}

# -------------------- 卸载功能 --------------------
remove_managed_container() {
    local id
    id="$(managed_container_id)" || return 1
    [[ "$id" == "${1-$id}" ]] || { red "等待确认期间容器实例已变化，取消移除。"; return 1; }
    if [[ -n "$id" ]]; then timeout --kill-after=10s 90s docker rm -f "$id" || return 1; fi
    id="$(managed_container_id)" || return 1
    [[ -z "$id" ]] || { red "本项目容器仍存在。"; return 1; }
}

remove_container_only() { xb_locked _remove_container_only; }
_remove_container_only() {
    local selected_id confirm
    require_docker || return 1
    selected_id="$(managed_container_id)" || return 1
    echo
    yellow "  仅移除节点容器。项目文件、证书、备份和管理命令均保留。"
    read -r -p "  确认停止并移除容器？[y/N]： " confirm || return 1
    [[ "$confirm" =~ ^[Yy]([Ee][Ss])?$ ]] || return 0
    remove_managed_container "$selected_id" || { red "无法确认容器已移除"; return 1; }
    green "  节点容器已移除，项目文件和管理命令已保留。"
}

check_uninstall_files() {
    check_manager_config_file "$MANAGER_CONFIG" || return 1
    if [[ -e "$MANAGER_BIN" || -L "$MANAGER_BIN" ]]; then
        is_manager_script "$MANAGER_BIN" || { red "管理命令身份不匹配，拒绝卸载。"; return 1; }
    fi
}

full_uninstall() { xb_locked _full_uninstall; }
# 卸载确认和 Docker 操作之间，项目路径可能被重命名或替换。
uninstall_project_id() {
    validate_project_path || return 1
    if [[ -d "$PROJECT_DIR" ]]; then
        stat -c '%d:%i' -- "$PROJECT_DIR"
    else
        printf '%s\n' absent
    fi
}
_full_uninstall() {
    local offline delete_confirm selected_id files_before
    files_before="$(managed_paths_stamp "$MANAGER_BIN" "$MANAGER_CONFIG")" || return 1
    check_uninstall_files || return 1
    echo
    ui_heading "卸载 Xboard-Node" 31 >&2
    ui_note 33 "移除" "将移除节点容器、xbnode 管理命令和管理器配置。" \
                     "项目目录另行确认，Docker 镜像将保留。"
    if ! require_docker; then
        yellow "  无法确认容器状态，将保留项目目录、节点配置、证书和备份。"
        read -r -p "  仅删除 xbnode 管理命令和管理配置？[y/N]： " offline || return 1
        [[ "$offline" =~ ^[Yy]([Ee][Ss])?$ ]] || return 2
        paths_unchanged "$files_before" "$MANAGER_BIN" "$MANAGER_CONFIG" && check_uninstall_files || return 1
        rm -f -- "$MANAGER_BIN" "$MANAGER_CONFIG" || return 1
        green "已移除管理命令和管理配置，未处理容器。"
        return 0
    fi
    echo
    selected_id="$(managed_container_id)" || return 1
    local project_id current_project
    project_id="$(uninstall_project_id)" || return 1
    ui_note 33 "注意" "回车或输入 n 会保留项目目录。" "仍会移除容器、管理命令和管理器配置。" "输入 y 还会删除整个目录，包括配置、证书和备份。" "请先把需要保留的文件复制到目录外。"
    read -r -p "  项目目录  $PROJECT_DIR"$'\n'"  是否删除整个项目目录？[y/N]： " delete_confirm || return 1
    case "$delete_confirm" in
        ""|[Nn]|[Nn][Oo]|[Yy]|[Yy][Ee][Ss]) ;;
        *) yellow "输入无效，已取消卸载。"; return 2 ;;
    esac
    if [[ "$delete_confirm" =~ ^[Yy]([Ee][Ss])?$ ]]; then
        current_project="$(uninstall_project_id)" || return 1
        [[ "$current_project" == "$project_id" ]] || { red "卸载期间项目目录发生变化，已停止删除。"; return 1; }
        validate_project_path && check_no_submounts "$PROJECT_DIR" || return 1
        if [[ -d "$PROJECT_DIR" ]]; then
            local origin=""
            [[ ! -L "$PROJECT_DIR/.git" ]] || { red "拒绝通过符号链接确认项目归属。"; return 1; }
            if [[ -d "$PROJECT_DIR/.git" ]]; then origin="$(git -C "$PROJECT_DIR" remote get-url origin 2>/dev/null || true)"; fi
            if [[ "$origin" != "$REPO_URL" && "$origin" != "${REPO_URL%.git}" ]]; then
                safe_regular "$PROJECT_DIR/compose.yml" && check_service_definition || { red "无法确认项目目录归属，停止卸载。"; return 1; }
            fi
        fi
    fi
    paths_unchanged "$files_before" "$MANAGER_BIN" "$MANAGER_CONFIG" && check_uninstall_files || return 1
    remove_managed_container "$selected_id" || { red "容器移除未能确认，已保留项目目录、管理命令和管理器配置。"; return 1; }
    paths_unchanged "$files_before" "$MANAGER_BIN" "$MANAGER_CONFIG" || return 1
    if [[ "$delete_confirm" =~ ^[Yy]([Ee][Ss])?$ ]]; then
        current_project="$(uninstall_project_id)" || return 1
        [[ "$current_project" == "$project_id" ]] || { red "卸载期间项目目录发生变化，已停止删除。"; return 1; }
        validate_project_path && check_no_submounts "$PROJECT_DIR" || return 1
        case "$PROJECT_DIR" in
            /root/xboard-node|/opt/xboard-node|/home/*/xboard-node)
                if [[ "$PROJECT_DIR" =~ ^(/root|/opt|/home/[^/]+)/xboard-node$ && -d "$PROJECT_DIR" && ! -L "$PROJECT_DIR" ]]; then
                    rm -rf --one-file-system -- "$PROJECT_DIR" || return 1
                    green "  项目目录已删除，目录内的配置、证书和备份已一并移除。"
                else
                    yellow "项目目录不存在或是符号链接，未执行目录删除。"
                fi
                ;;
            *) red "项目目录不在允许自动删除的路径范围内，已保留：$PROJECT_DIR" ;;
        esac
    else
        yellow "  已保留项目目录及其中的配置、证书和备份。"$'\n'"  项目目录  $PROJECT_DIR"
    fi
    paths_unchanged "$files_before" "$MANAGER_BIN" "$MANAGER_CONFIG" && check_uninstall_files || return 1
    rm -f -- "$MANAGER_BIN" "$MANAGER_CONFIG" || return 1
    green "  已卸载 xbnode 管理命令并移除管理器配置。"
    echo "  节点容器已移除。"
    echo
    yellow "  Docker 镜像已保留。"
    echo "  如需清理镜像，请先确认没有其他容器依赖它，再执行"$'\n'"    docker image rm $IMAGE"
}

uninstall_menu() {
    local choice
    while true; do
        echo
        ui_heading "卸载 Xboard-Node" 31
        ui_note 36 "保留" "选 1 保留管理命令、项目目录、配置、证书和备份。"
        ui_note 33 "注意" "选 2 将移除管理命令和管理器配置。" "项目目录单独确认，删除目录也会删除其中的备份。"
        echo
        ui_item 1 "仅停止并移除节点容器"
        ui_item 2 "卸载管理命令并移除节点容器" "1;31"
        ui_item 0 "返回主菜单"
        echo
        read -r -p "  请选择 [0-2]： " choice || return 1
        case "$choice" in
            1) remove_container_only || red "节点容器移除未完成。"; pause ;;
            2) if full_uninstall; then return 2; else
                    local un_rc=$?
                    if ((un_rc!=2)); then red "卸载未完成，请核对容器、项目目录和管理命令的状态。"; pause; fi
               fi ;;
            0) return 0 ;;
            *) red "无效选项，请输入 0–2。"; pause ;;
        esac
    done
}

# -------------------- 管理菜单 --------------------
# Docker 和 Compose 的进度、容器 ID 与校验输出留在内部。只用本次失败的证据分类，
# 回滚阶段的输出不参与主因判断，避免把恢复成功当成用户请求的操作成功。
node_failure_reason() {
    local label="$1" detail="$2" rc="$3" cause reason recovery
    cause="${detail%%操作失败，正在回滚。*}"
    case "$cause" in
        *其他管理操作正在运行*) reason="其他节点管理操作正在运行" ;;
        *管理锁*|*xboard-node-manager.lock:*) reason="无法安全获取管理锁" ;;
        *缺少依赖：*) reason="缺少运行依赖" ;;
        *未检测到\ Docker\ Compose*) reason="未检测到 Docker Compose V2" ;;
        *未检测到\ Docker*) reason="未检测到 Docker" ;;
        *Docker\ 服务不可用*|*'Cannot connect to the Docker daemon'*) reason="Docker 服务不可用" ;;
        *项目目录不存在*) reason="项目目录不存在" ;;
        *没有找到\ compose.yml*) reason="找不到 compose.yml" ;;
        *没有找到\ config\ 目录*|*节点配置文件不存在*) reason="配置文件不存在" ;;
        *节点配置尚未初始化*) reason="节点配置为空或尚未初始化" ;;
        *无法识别现有\ YAML*|*请安装\ python3-yaml*) reason="缺少 Python YAML 解析库" ;;
        *配置文件解析失败*|*配置格式错误*|*配置解析失败*) reason="配置文件格式错误" ;;
        *无法读取\ config.yml*) reason="无法读取配置文件" ;;
        *多个实例共用\ health_port*) reason="多个节点实例使用了相同的健康检查端口" ;;
        *多个实例共用\ config_dir*) reason="多个节点实例使用了相同的配置目录" ;;
        *节点配置参数无效*|*config.yml\ 未配置*) reason="节点配置结构或参数无效" ;;
        *符号链接*|*权限异常*|*链接或特殊文件*|*独立挂载点*|*目录类型异常*|*非\ root\ 所有*) reason="项目路径、文件归属或权限异常" ;;
        *同名容器不属于本项目*) reason="同名容器不属于本项目" ;;
        *未找到项目容器*) reason="未找到本项目的节点容器" ;;
        *无法核实容器归属*) reason="无法确认节点容器归属" ;;
        *重启后容器未重新创建*) reason="重启后容器未重新创建" ;;
        *容器实例*变化*) reason="节点容器或运行状态发生变化" ;;
        *容器状态不稳定：*) reason="容器当前状态不稳定" ;;
        *容器与预期镜像*不符*) reason="容器使用的镜像与预期不符" ;;
        *停止命令超时*|*启动命令超时*|*重启命令超时*) reason="服务${label}超时" ;;
        *容器未进入停止状态*) reason="容器未进入停止状态" ;;
        *无法确认停止结果*) reason="无法确认容器是否已停止" ;;
        *证书不在有效期内*) reason="证书不在有效期内" ;;
        *证书/私钥引用文件缺失*) reason="证书或私钥文件不存在" ;;
        *证书\ SAN\ 不覆盖*) reason="证书与配置的域名或 IP 不匹配" ;;
        *本地证书检查失败*) reason="本地证书或私钥校验失败" ;;
        *非本脚本管理的容器名或镜像*) reason="Compose 中的容器名或镜像不匹配" ;;
        *Compose\ 服务检查失败*) reason="Compose 服务定义校验失败" ;;
        *DNS\ 文件或挂载不匹配*|*DNS\ 挂载*|*内核\ DNS*|*同步系统\ DNS*|*unlock-resolv.conf*) reason="DNS 配置或挂载不匹配" ;;
        *重复挂载*|*长格式挂载*|*缺少\ config\ 目录挂载*|*Compose\ 结构不完整*|*无法唯一定位\ Compose*) reason="Compose 文件结构或挂载异常" ;;
        *容器因内存不足被终止*) reason="容器因内存不足被终止" ;;
        *监听端口已被占用*|*'port is already allocated'*|*'address already in use'*) reason="监听端口已被占用" ;;
        *服务运行权限不足*|*'permission denied'*|*'Permission denied'*) reason="服务运行权限不足" ;;
        *'no space left on device'*) reason="磁盘空间或可用文件节点不足" ;;
        *'No such image'*|*'no such image'*) reason="未找到本地节点镜像" ;;
        *'pull access denied'*|*'manifest unknown'*) reason="无法从仓库获取节点镜像" ;;
        *域名解析失败*|*'no such host'*) reason="域名解析失败" ;;
        *目标网络不可达*|*'network is unreachable'*) reason="目标网络不可达" ;;
        *目标服务拒绝连接*|*'connection refused'*) reason="目标服务拒绝连接" ;;
        *节点配置加载失败*) reason="节点配置加载失败" ;;
        *节点实例配置异常*) reason="节点实例配置异常" ;;
        *健康检查接口启动失败*) reason="健康检查接口启动失败" ;;
        *最后状态为\ restarting:*) reason="容器正在反复重启" ;;
        *最后状态为\ exited:*) reason="节点容器已退出" ;;
        *最后状态为\ dead:*) reason="容器处于异常终止状态" ;;
        *最后状态为\ 无法读取*) reason="无法读取容器运行状态" ;;
        *最后状态为\ running:*:unhealthy*) reason="容器健康检查未通过" ;;
        *最后状态为\ running:*:starting*) reason="容器健康检查超时" ;;
        *容器未稳定运行*) reason="等待容器稳定运行超时" ;;
        *Docker\ 停止命令执行失败*) reason="Docker 停止命令执行失败" ;;
        *Compose\ 启动命令执行失败*|*Compose\ 重启命令执行失败*) reason="Docker Compose ${label}命令执行失败" ;;
        *)
            case "$rc" in
                124) reason="服务${label}超时" ;;
                130) reason="操作已中断" ;;
                *) reason="未能确认服务${label}结果（返回码 $rc）" ;;
            esac ;;
    esac
    # 恢复失败时只显示经核实的本项目快照目录，不输出原始报错或密钥。
    if [[ "$detail" == *"$PROJECT_DIR/.rollback."* ]]; then
        recovery="${detail##*"$PROJECT_DIR/.rollback."}"
        if [[ "$recovery" =~ ^([[:alnum:]]{8})(/|$) ]]; then
            recovery="$PROJECT_DIR/.rollback.${BASH_REMATCH[1]}"
            if [[ -d "$recovery" && ! -L "$recovery" ]]; then reason+="，回滚未完成（恢复目录 $recovery）"; fi
        fi
    fi
    printf '%s\n' "$reason"
}

menu_service_action() {
    local label="$1" detail reason rc
    echo
    if detail="$("$2" 2>&1)"; then
        green "  节点已${label}。"
    else
        rc=$?
        reason="$(node_failure_reason "$label" "$detail" "$rc")"
        red "  节点${label}失败。"
        { printf '\n'; ui_text 33 "  失败原因  "; printf '%s\n' "$reason"; } >&2
    fi
    pause
}

show_menu() {
    if [[ -t 1 && ${TERM:-} != dumb ]]; then clear 2>/dev/null || true; fi
    blue '================================================='
    ui_text '1;36' "          Xboard-Node 节点管理面板 ${SCRIPT_VERSION}"
    printf '\n'
    blue '================================================='
    ui_field "项目目录" "$PROJECT_DIR"
    ui_field "配置文件" "$PROJECT_DIR/config/config.yml"
    ui_field "备份目录" "$PROJECT_DIR/backup"
    local cmd
    local -a missing=()
    for cmd in python3 openssl flock cmp tar git docker; do
        command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
    done
    if ((${#missing[@]})); then ui_field "缺少工具" "${missing[*]}（部分操作不可用）" 33; fi
    local cfg_rc=0
    config_state >/dev/null 2>&1 || cfg_rc=$?
    if ((cfg_rc==0)); then ui_field "配置状态" "已配置" 32
    elif ((cfg_rc==1)); then ui_field "配置状态" "待初始化" 33
    else ui_field "配置状态" "异常，请检查 config.yml" 31 >&2; fi
    local overview
    if overview="$(timeout --kill-after=1s 3s docker container inspect -f '{{.State.Status}}|{{index .Config.Labels "com.docker.compose.project.working_dir"}}|{{index .Config.Labels "com.docker.compose.service"}}' "$CONTAINER" 2>/dev/null)"; then
        if [[ "$overview" != *"|$PROJECT_DIR|$SERVICE" ]]; then ui_field "服务状态" "同名容器不属于此项目" 31
        elif [[ "$overview" == running\|* ]]; then ui_field "服务状态" "运行中" 32
        else ui_field "服务状态" "${overview%%|*}" 33; fi
    elif overview="$(timeout --kill-after=1s 3s docker ps -a --format '{{.Names}}' 2>/dev/null)" && [[ $'\n'"$overview"$'\n' != *$'\n'"$CONTAINER"$'\n'* ]]; then
        ui_field "服务状态" "未找到容器" 33
    else
        ui_field "服务状态" "无法查询 Docker" 33
    fi
    ui_main_items "Xboard-Node"
}

main_menu() {
    local choice
    load_manager_config || exit 1
    while true; do
        show_menu
        read -e -r -p "  请输入操作编号 [0-11]： " choice || exit 0
        case "$choice" in
            1)
                install_flow menu || red "初始化未完成，请先解决上方提示的问题，再重试。"
                pause ;;
            2) menu_service_action 启动 start_node ;;
            3) menu_service_action 停止 stop_node ;;
            4) menu_service_action 重启 restart_node ;;
            5) status_node || red "未能查询节点容器状态，请检查 Docker 服务和容器归属。"; pause ;;
            6) logs_node || red "无法查看节点日志，请检查 Docker 和节点容器状态。"; pause ;;
            7) show_config || red "无法查看配置，请检查 config/config.yml 及其读取权限。"; pause ;;
            8) edit_config || red "配置编辑或校验未完成，请检查编辑器、配置格式和证书引用。"; pause ;;
            # DNS 管理菜单内部已对实际操作和错误输入 pause；返回主菜单时不再重复暂停。
            9) manage_custom_dns || { red "无法打开 DNS 管理菜单，请检查节点配置和 Docker 服务。"; pause; } ;;
            10) advanced_menu || red "高级功能菜单已中断，请检查终端输入。" ;;
            11)
                if uninstall_menu; then :; else
                    local un_rc=$?
                    if ((un_rc==2)); then exit 0; else red "卸载菜单已中断，请核对容器、项目目录和管理命令的状态。"; fi
                fi ;;
            0) exit 0 ;;
            *) red "无效选项，请输入 0–11。"; pause ;;
        esac
    done
}

# -------------------- 入口 --------------------
require_root

case "${1:-menu}" in
    install|menu) require_interactive_tty || exit 1 ;;
esac

case "${1:-menu}" in
    install)
        load_manager_config || exit 1
        install_flow install || exit 1
        ;;
    menu)
        main_menu
        ;;
    *)
        echo "用法："
        echo "  bash ${0##*/}          打开管理菜单"
        echo "  bash ${0##*/} install  安装 / 初始化项目"
        exit 1
        ;;
esac
