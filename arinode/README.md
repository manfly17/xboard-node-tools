![AriNode 管理脚本 · ari-node](../docs/images/arinode.png)

<p align="center">
  <a href="../README.md"><strong>首页</strong></a> &nbsp;·&nbsp;
  <a href="../docs/preview.md#安装流程"><strong>安装流程</strong></a> &nbsp;·&nbsp;
  <a href="../docs/preview.md#子菜单"><strong>子菜单</strong></a> &nbsp;·&nbsp;
  <a href="#配套工具"><strong>配套工具</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/Foxtea267/AriNode"><strong>源码</strong></a>
</p>

## 安装前准备

在 Linux 上安装和管理 AriNode 的 systemd 服务。管理菜单用 `ari-node` 打开，后端程序名为 `arinode`，官方管理工具为 `anctl`。

- **环境**　Linux amd64 / arm64，systemd 可用，Bash 4.2+、Python 3.6+。
- **工具**　需要 `curl`、`tar`、`sha256sum`、`awk`、`flock`、`timeout` 等常用命令，服务器需能访问 GitHub Releases。
- **面板**　准备 Xboard 地址、面板 Token 和节点 ID。Token 输入时明文可见，请勿分享包含凭据的截图。

## 下载并安装

> **已有配置**　先在原菜单用 `10 → 2 → 1` 备份。检测到有效配置时，按回车选择 `1` 保留配置并安装或更新 AriNode。只有需要重填节点信息时才选 `2`。

使用 `root` 登录，在 Bash 终端运行以下命令。可先[查看脚本源码](AriNode.sh)。

```bash
(
  set -e
  src=https://raw.githubusercontent.com/manfly17/xboard-node-tools/main
  f=$(mktemp /root/.AriNode.XXXXXX)
  trap 'rm -f -- "$f"' EXIT
  curl -fsSL "$src/arinode/AriNode.sh" -o "$f"
  bash -n "$f"
  bash "$f" install
)
```

安装成功后，用下面的命令打开管理菜单。

```bash
ari-node
```

**首次安装**　选择内核和 DNS，输入面板信息与节点 ID。向导会查询协议及 TLS 设置，按需进入证书配置。[查看完整安装流程](../docs/preview.md#安装流程)

## 主菜单

<p align="center">
  <img src="../docs/images/arinode-menu.png" width="510" alt="AriNode 节点管理主菜单">
</p>

[服务与配置](../docs/preview.md#服务与配置) · [切换 DNS](../docs/preview.md#切换-dns) · [全部子菜单](../docs/preview.md#子菜单)

## 高级功能

| 路径 | 选项 | 作用 |
| --- | --- | --- |
| `10→1` | 版本与升级 | 检查官方最新版本，按需升级后端 |
| `10→2` | 备份与恢复 | 手动备份配置与证书，查看或恢复备份 |
| `10→3` | 检查协议与 TLS，管理证书 | 核对节点要求，按需重新配置证书 |
| `10→4` | DSOM 动态 SOCKS5 诊断 | 查看 DSOM 状态或检测指定网关 |

[操作预览](../docs/preview.md#高级功能) · [证书设置](../docs/preview.md#证书选项) · [协议兼容性](https://github.com/manfly17/Xboard-Node/blob/dev/Xboard-%E5%8F%8C%E5%86%85%E6%A0%B8%E5%8D%8F%E8%AE%AE%E5%85%BC%E5%AE%B9%E6%80%A7%E8%AF%B4%E6%98%8E.md)

## 默认路径

| 项目 | 位置 |
| --- | --- |
| 运行方式 | `arinode.service` |
| 节点配置 | `/etc/arinode/config.json` |
| 证书目录 | `/etc/arinode/certs` |
| 手动备份 | `/root/arinode-backups` |
| 管理命令 | `/usr/local/bin/ari-node` |

**卸载前请确认**　菜单 `11` 需要输入大写 `YES`。卸载将停止并禁用服务，移除程序、服务文件和管理命令。`/etc/arinode` 下的配置与证书、`/root/arinode-backups` 下的备份会保留。

## 配套工具

| 工具 | 适用场景 |
| --- | --- |
| [AKDNS](../tools/README.md#akdns) | 测试、切换或还原主机 DNS |
| [系统清理工具](../tools/README.md#系统清理工具) | 检查磁盘占用，清理缓存与临时文件 |
| [时间校对工具](../tools/README.md#时间校对工具) | 立即校时，管理自动校时 |

[返回首页](../README.md) · [更多安装与维护说明](../docs/guide.md) · [发布记录](../CHANGELOG.md)
