![Xboard Node Tools · AriNode 与 Xboard-Node 节点管理脚本](docs/images/cover.png)

<p align="center">
  <a href="#arinode"><strong>安装 AriNode</strong></a> &nbsp;·&nbsp;
  <a href="#xbnode"><strong>安装 xbnode</strong></a> &nbsp;·&nbsp;
  <a href="docs/preview.md"><strong>预览</strong></a> &nbsp;·&nbsp;
  <a href="#配套工具"><strong>工具</strong></a>
</p>

## 选择管理脚本

两套脚本都从 [Xboard](https://github.com/cedar2025/Xboard) 读取节点配置，支持 Sing-box 和 Xray。按部署方式选一套，点击后端名称查看使用说明。

| 后端 | [AriNode](arinode/README.md) | [Xboard-Node](xbnode/README.md) |
| :--- | :---: | :---: |
| 部署 | systemd | Docker Compose |
| 命令 | `ari-node` | `xbnode` |

使用 `root` 登录服务器，在 Bash 中运行对应命令。准备好面板地址、Token 和节点 ID。**Token 输入时明文可见。**

> **已有节点**　先用 `10 → 2 → 1` 备份。检测到有效配置时，回车保留配置。更新可能短暂中断服务。[更新说明](docs/guide.md#更新已有节点)

### AriNode

适用于运行 systemd 的 Linux 主机（amd64 / arm64）。安装向导会下载官方正式版并校验 SHA-256。

``` bash
curl -fsSL https://raw.githubusercontent.com/manfly17/AriNode/refs/heads/main/AriNode-4.0.sh \
  -o /root/AriNode.sh && \
chmod +x /root/AriNode.sh && \
ln -sfn /root/AriNode.sh /usr/local/bin/ari-node && \
/root/AriNode.sh install
```

安装后输入 `ari-node` 打开菜单。 &nbsp; [查看脚本](arinode/AriNode.sh) · [安装向导](docs/preview.md#安装向导)

### xbnode

用 Docker Compose 在 Debian 或 Ubuntu 上部署 Xboard-Node。缺少 Docker 或 Compose 时，请先运行[系统依赖安装脚本](xbnode/dependencies.md)。

```bash
curl -fsSL https://raw.githubusercontent.com/manfly17/Xboard-Node/refs/heads/dev/xboard-node-4.0.sh \
  -o /root/xboard-node.sh && \
chmod +x /root/xboard-node.sh && \
ln -sfn /root/xboard-node.sh /usr/local/bin/xbnode && \
/root/xboard-node.sh install
```

安装后输入 `xbnode` 打开菜单。 &nbsp; [查看脚本](xbnode/xboard-node.sh) · [安装向导](docs/preview.md#安装向导)

## 界面预览

[安装流程](docs/preview.md#安装流程) · [全部子菜单](docs/preview.md#子菜单) · [DNS 切换](docs/preview.md#切换-dns) · [高级功能](docs/preview.md#高级功能) · [证书选项](docs/preview.md#证书选项)

[![两套脚本的主菜单与重启反馈，左侧为 AriNode，右侧为 Xboard-Node](docs/images/main.png)](docs/preview.md)

[浏览全部 9 组预览](docs/preview.md) &nbsp; · &nbsp; [安装与维护指南](docs/guide.md)

## 配套工具

AKDNS、系统清理和时间校对均可配合两套脚本使用。只改节点 DNS 时，直接使用主菜单 `9`。

| 工具 | 用途 |
| --- | --- |
| [AKDNS](tools/README.md#akdns) | 测速、切换或还原服务器的系统 DNS |
| [系统清理工具](tools/README.md#系统清理工具) | 检查空间占用，清理缓存和临时文件 |
| [时间校对工具](tools/README.md#时间校对工具) | 查看校时状态、立即校时或启用自动校时 |
| [系统依赖安装脚本](xbnode/dependencies.md) | 仅供 xbnode 使用，检查并补装 Docker、Compose 等依赖 |

## 更新与参考

- **升级后端**　打开菜单 `10 → 1`。这个操作只更新后端程序或镜像。
- **更新管理脚本**　先备份，再运行本页对应的安装命令，检测到有效配置时选择 `1`。[查看更新说明](docs/guide.md#更新已有节点)
- **查看版本**　[发布记录](CHANGELOG.md) · [双内核协议兼容性说明](https://github.com/manfly17/Xboard-Node/blob/dev/Xboard-%E5%8F%8C%E5%86%85%E6%A0%B8%E5%8D%8F%E8%AE%AE%E5%85%BC%E5%AE%B9%E6%80%A7%E8%AF%B4%E6%98%8E.md)

面板与后端项目 &nbsp; [Xboard](https://github.com/cedar2025/Xboard) · [AriNode](https://github.com/Foxtea267/AriNode) · [Xboard-Node](https://github.com/cedar2025/Xboard-Node)
