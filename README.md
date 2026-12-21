![Xboard Node Tools · AriNode 与 Xboard-Node 节点管理脚本](docs/images/cover.png)

<p align="center">
  <strong>Xboard 节点管理脚本与配套 Linux 工具</strong><br>
  统一管理 AriNode / Xboard-Node，提供节点部署、双内核选择、DNS、TLS 证书、备份恢复及系统维护工具。
</p>

<p align="center">
  <a href="#快速安装">快速安装</a> ·
  <a href="#节点协议与内核支持">协议支持</a> ·
  <a href="#tls-与证书判断">证书判断</a> ·
  <a href="docs/preview.md">界面预览</a> ·
  <a href="#配套工具">配套工具</a>
</p>

---

## 选择管理脚本

两套管理脚本均从 Xboard 普通节点接口（UniProxy v1）读取节点配置，但分别配套不同后端。请按服务器实际部署的后端选择，不要在同一套后端上混用管理脚本。

| 项目 | AriNode | Xboard-Node |
|---|---|---|
| 上游后端 | [Foxtea267/AriNode](https://github.com/Foxtea267/AriNode) | [cedar2025/Xboard-Node](https://github.com/cedar2025/Xboard-Node) |
| 管理脚本 | `arinode/AriNode.sh` | `xbnode/xboard-node.sh` |
| 管理命令 | `ari-node` | `xbnode` |
| 部署方式 | Linux / systemd | Docker Compose |
| 运行内核 | Sing-box / Xray（按协议及传输条件选择） | Sing-box / Xray（按协议及传输条件选择） |
| 使用说明 | [AriNode 指南](arinode/README.md) | [xbnode 指南](xbnode/README.md) |

> **已有服务器升级：** 建议先从管理菜单执行手动备份。安装向导检测到有效配置时，按提示选择保留现有配置。管理脚本更新与后端程序升级是两项独立操作；更新过程中可能出现短暂服务中断。

## 快速安装

请使用 `root` 用户，在 Bash 终端执行对应命令。命令从本仓库 `main` 分支下载管理脚本，并建立管理命令。

### AriNode

适用于使用 systemd 运行 AriNode 的 Linux 主机。

```bash
rm -f /root/AriNode.sh && \
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/arinode/AriNode.sh \
  -o /root/AriNode.sh && \
chmod +x /root/AriNode.sh && \
ln -sfn /root/AriNode.sh /usr/local/bin/ari-node && \
/root/AriNode.sh install
```

安装后运行：

```bash
ari-node
```

### Xboard-Node（xbnode）

适用于使用 Docker Compose 部署 Xboard-Node 的 Linux 主机。首次部署前，请确认 Docker Engine 与 Docker Compose V2 已安装；也可先运行下方的系统依赖安装脚本。

```bash
rm -f /root/xboard-node.sh && \
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/xbnode/xboard-node.sh \
  -o /root/xboard-node.sh && \
chmod +x /root/xboard-node.sh && \
ln -sfn /root/xboard-node.sh /usr/local/bin/xbnode && \
/root/xboard-node.sh install
```

安装后运行：

```bash
xbnode
```

## 技术文档

协议与内核兼容矩阵、TLS 证书判断、证书域名自动获取规则及 DNS 说明，单独整理在二级技术文档中：

[**Xboard 双内核协议兼容性说明**](Xboard-双内核协议兼容性说明.md)

## 进阶技术说明

[双内核协议兼容性与 TLS 证书判断](Xboard-双内核协议兼容性说明.md)

## 界面预览

完整安装流程、主菜单、子菜单、DNS 切换状态和证书选项统一收录在[界面预览图集](docs/preview.md)。

[![两套脚本主菜单预览](docs/images/main.png)](docs/preview.md)

[浏览全部界面预览](docs/preview.md) · [安装与维护指南](docs/guide.md)

## 配套工具

AKDNS、系统清理和时间校对可配合两套节点管理脚本使用。只调整节点自身 DNS 时，优先使用管理菜单 `9`。

### AKDNS

```bash
rm -f /root/akdns.sh && \
curl -fsSL https://raw.githubusercontent.com/manfly17/aktools/refs/heads/main/akdns.sh \
  -o /root/akdns.sh && \
chmod +x /root/akdns.sh && \
bash /root/akdns.sh
```

### 系统清理工具

```bash
rm -f /root/sys-clean.sh && \
curl -fsSL https://raw.githubusercontent.com/manfly17/Xboard-Node/refs/heads/dev/sys-clean-4.4.sh \
  -o /root/sys-clean.sh && \
chmod +x /root/sys-clean.sh && \
bash /root/sys-clean.sh
```

### 时间校对工具

```bash
rm -f /root/fix-time.sh && \
curl -fsSL https://raw.githubusercontent.com/manfly17/Xboard-Node/refs/heads/dev/fix-time.sh \
  -o /root/fix-time.sh && \
sed -i '1s/^\xEF\xBB\xBF//;s/\r$//' /root/fix-time.sh && \
chmod 700 /root/fix-time.sh && \
bash -n /root/fix-time.sh && \
bash /root/fix-time.sh
```

| 功能 | 命令 |
|---|---|
| 打开菜单 | `bash /root/fix-time.sh` |
| 永久自动校时 | `bash /root/fix-time.sh --install` |
| 取消自动校时 | `bash /root/fix-time.sh --remove` |
| 免确认取消 | `bash /root/fix-time.sh --remove --yes` |
| 立即校准一次 | `bash /root/fix-time.sh --once` |
| 查看校时状态 | `bash /root/fix-time.sh --status` |
| 检查系统环境 | `bash /root/fix-time.sh --check` |
| 测试 HTTPS 时间来源 | `bash /root/fix-time.sh --test-https` |
| 查看版本号 | `bash /root/fix-time.sh --version` |
| 查看帮助 | `bash /root/fix-time.sh --help` |
| 指定上海时区 | `bash /root/fix-time.sh Asia/Shanghai` |

### 系统依赖安装脚本（仅 xbnode）

用于检查和安装 xbnode 运行环境所需依赖。建议在首次部署前执行。

```bash
rm -f /root/install-deps.sh && \
curl -fsSL https://raw.githubusercontent.com/manfly17/Xboard-Node/refs/heads/dev/install-deps-2.3.sh \
  -o /root/install-deps.sh && \
chmod +x /root/install-deps.sh && \
bash /root/install-deps.sh
```

## 更新与维护

- **更新管理脚本：** 重新执行本页对应的下载命令。更新前建议先手动备份；安装向导检测到有效配置时，按提示选择保留配置。
- **升级后端：** 打开管理菜单 `10 → 1`，使用“版本与升级”功能。后端程序/镜像升级与管理脚本更新相互独立。

## 上游项目

- [Xboard 前端](https://github.com/cedar2025/Xboard)
- [AriNode 后端](https://github.com/Foxtea267/AriNode)
- [Xboard-Node 后端](https://github.com/cedar2025/Xboard-Node)

---

<p align="center">
  <strong>Xboard Node Tools</strong><br>
  统一维护 · 独立更新
</p>
