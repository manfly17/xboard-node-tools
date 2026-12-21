![Xboard-Node 管理脚本 · xbnode](../docs/images/xbnode.png)

<p align="center">
  <a href="../README.md"><strong>首页</strong></a> &nbsp;·&nbsp;
  <a href="../docs/preview.md#安装流程"><strong>安装流程</strong></a> &nbsp;·&nbsp;
  <a href="../docs/preview.md#子菜单"><strong>子菜单</strong></a> &nbsp;·&nbsp;
  <a href="#配套工具"><strong>配套工具</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/cedar2025/Xboard-Node"><strong>源码</strong></a>
</p>

## 安装前准备

用 Docker Compose 部署和管理 Xboard-Node。管理菜单用 `xbnode` 打开。通过后端原生 systemd 安装器部署的实例由 `xbctl` 管理。

- **环境**　Debian 或 Ubuntu，Bash 4.2+、Python 3.6+，Docker Engine 和 Docker Compose V2 或更高版本。
- **工具**　需要 `curl`、`git`、`openssl`、`flock`、`timeout` 等命令。服务器需能访问 GitHub 和 GHCR。
- **新服务器**　缺少 Docker、Compose 或基础工具时，先看[系统依赖安装](dependencies.md)。
- **面板**　准备 Xboard 地址、面板 Token 和节点 ID。Token 输入时明文可见，请勿分享包含凭据的截图。

## 下载并安装

> **已有配置**　先在原菜单用 `10 → 2 → 1` 备份。检测到有效配置时，按回车选择 `1` 保留配置，检查挂载并重建容器。只有需要重填节点信息时才选 `2`。

使用 `root` 登录，在 Bash 终端运行以下命令。可先[查看脚本源码](xboard-node.sh)。

```bash
(
  set -e
  src=https://raw.githubusercontent.com/manfly17/xboard-node-tools/main
  f=$(mktemp /root/.xboard-node.XXXXXX)
  trap 'rm -f -- "$f"' EXIT
  curl -fsSL "$src/xbnode/xboard-node.sh" -o "$f"
  bash -n "$f"
  bash "$f" install
)
```

安装成功后，用下面的命令打开管理菜单。

```bash
xbnode
```

**首次安装**　选择内核和 DNS，输入面板信息与节点 ID。向导会查询协议及 TLS 设置，按需进入证书配置。[查看完整安装流程](../docs/preview.md#安装流程)

## 主菜单

<p align="center">
  <img src="../docs/images/xbnode-menu.png" width="510" alt="Xboard-Node 节点管理主菜单">
</p>

[服务与配置](../docs/preview.md#服务与配置) · [切换 DNS](../docs/preview.md#切换-dns) · [全部子菜单](../docs/preview.md#子菜单)

## 高级功能

| 路径 | 选项 | 作用 |
| --- | --- | --- |
| `10→1` | 版本与升级 | 检查远端镜像是否可用，按需升级后端 |
| `10→2` | 备份与恢复 | 手动备份配置与证书，查看或恢复备份 |
| `10→3` | 检查协议、TLS 与证书状态 | 只检查，不改写配置或证书 |

[操作预览](../docs/preview.md#高级功能) · [证书设置](../docs/preview.md#证书选项) · [协议兼容性](https://github.com/manfly17/Xboard-Node/blob/dev/Xboard-%E5%8F%8C%E5%86%85%E6%A0%B8%E5%8D%8F%E8%AE%AE%E5%85%BC%E5%AE%B9%E6%80%A7%E8%AF%B4%E6%98%8E.md)

## 默认路径

| 项目 | 位置 |
| --- | --- |
| 项目目录 | `/root/xboard-node` |
| 节点配置 | `/root/xboard-node/config/config.yml` |
| 容器编排 | `/root/xboard-node/compose.yml` |
| 手动备份 | `/root/xboard-node/backup` |
| 管理命令 | `/usr/local/bin/xbnode` |

**卸载前请确认**　菜单 `11 → 1` 只停止并移除容器。`11 → 2` 还会移除管理命令，并单独询问是否删除项目目录。**按回车保留目录**。如果选择删除，目录内的配置、证书和备份会一起删除，请先将备份复制到项目目录以外。

## 配套工具

| 工具 | 适用场景 |
| --- | --- |
| [AKDNS](../tools/README.md#akdns) | 测试、切换或还原主机 DNS |
| [系统清理工具](../tools/README.md#系统清理工具) | 检查磁盘占用，清理缓存与临时文件 |
| [时间校对工具](../tools/README.md#时间校对工具) | 立即校时，管理自动校时 |
| [系统依赖安装脚本](dependencies.md) | 检查并补装 Docker 和 Compose 等组件 |

[返回首页](../README.md) · [更多安装与维护说明](../docs/guide.md) · [发布记录](../CHANGELOG.md)
