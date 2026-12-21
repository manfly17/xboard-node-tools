# 配套工具

[返回首页](../README.md) · [AKDNS](#akdns) · [系统清理](#系统清理工具) · [时间校对](#时间校对工具)

AriNode 和 xbnode 都可以搭配以下工具。按需选择，在服务器上使用 `root` 和 Bash 运行。下载命令需要 `curl`，会在语法检查通过后替换 `/root` 下的同名工具脚本。若修改过旧文件，请先自行留存。

## AKDNS

测试 DNS 响应速度，切换或还原服务器的系统 DNS。系统 DNS 会影响主机上的其他服务。如果只想修改节点解析，请使用管理菜单 `9`。

```bash
(
  set -e
  src=https://raw.githubusercontent.com/manfly17/xboard-node-tools/main
  f=$(mktemp /root/.akdns.XXXXXX)
  trap 'rm -f -- "$f"' EXIT
  curl -fsSL "$src/tools/akdns.sh" -o "$f"
  bash -n "$f"
  chmod 700 "$f"
  mv -fT -- "$f" /root/akdns.sh
  bash /root/akdns.sh
)
```

再次打开 `bash /root/akdns.sh`　·　[查看源码](akdns.sh)

## 系统清理工具

查看磁盘占用，清理软件缓存和临时文件，按需配置定时任务。适用于受支持的 Debian、Ubuntu 主机。

> **深度清理会清除部分日志和登录记录。** 需要审计或排查故障时，请先保留相关记录。

```bash
(
  set -e
  src=https://raw.githubusercontent.com/manfly17/xboard-node-tools/main
  f=$(mktemp /root/.sys-clean.XXXXXX)
  trap 'rm -f -- "$f"' EXIT
  curl -fsSL "$src/tools/sys-clean.sh" -o "$f"
  bash -n "$f"
  chmod 700 "$f"
  mv -fT -- "$f" /root/sys-clean.sh
  bash /root/sys-clean.sh
)
```

再次打开 `bash /root/sys-clean.sh`　·　[查看源码](sys-clean.sh)

## 时间校对工具

检查系统时间，立即校时或启用自动校时。默认时区为 `Asia/Shanghai`。需要 Python 3.6+、curl 和 systemd。

```bash
(
  set -e
  src=https://raw.githubusercontent.com/manfly17/xboard-node-tools/main
  f=$(mktemp /root/.fix-time.XXXXXX)
  trap 'rm -f -- "$f"' EXIT
  curl -fsSL "$src/tools/fix-time.sh" -o "$f"
  bash -n "$f"
  chmod 700 "$f"
  mv -fT -- "$f" /root/fix-time.sh
  bash /root/fix-time.sh
)
```

再次打开 `bash /root/fix-time.sh`　·　[查看源码](fix-time.sh)

<details>
<summary><strong>展开 11 条常用校时命令</strong></summary>

| 功能 | 命令 |
| :--- | :--- |
| 打开菜单 | `bash /root/fix-time.sh` |
| 启用自动校时 | `bash /root/fix-time.sh --install` |
| 取消自动校时 | `bash /root/fix-time.sh --remove` |
| 免确认取消 | `bash /root/fix-time.sh --remove --yes` |
| 立即校准一次 | `bash /root/fix-time.sh --once` |
| 查看校时状态 | `bash /root/fix-time.sh --status` |
| 检查系统环境 | `bash /root/fix-time.sh --check` |
| 测试 HTTPS 时间来源 | `bash /root/fix-time.sh --test-https` |
| 查看版本号 | `bash /root/fix-time.sh --version` |
| 查看帮助 | `bash /root/fix-time.sh --help` |
| 以指定时区打开菜单 | `bash /root/fix-time.sh Asia/Shanghai` |

</details>

[返回首页](../README.md) · [AriNode 管理](../arinode/README.md) · [xbnode 管理](../xbnode/README.md)
