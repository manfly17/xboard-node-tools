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

[查看 AriNode 使用说明](arinode/README.md) · [查看安装向导](docs/preview.md#安装向导)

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

[查看 xbnode 使用说明](xbnode/README.md) · [系统依赖安装说明](xbnode/dependencies.md)

## 节点协议与内核支持

以下为两套 **4.0 管理脚本**在新装或重新生成配置时的协议/内核判断摘要。表格中的 ✓ 表示该脚本向导允许该内核承载该入站协议；“—”表示不支持该组合。实际可用性还取决于传输方式、面板返回字段及对应后端构建版本。

| 入站协议 | xbnode · Sing-box | xbnode · Xray | AriNode · Sing-box | AriNode · Xray |
|---|:---:|:---:|:---:|:---:|
| VMess | ✓ | ✓ | ✓ | ✓ |
| VLESS（普通） | ✓ | ✓ | ✓ | ✓ |
| VLESS REALITY | ✓ | ✓ | ✓ | ✓ |
| Trojan | ✓ | ✓ | ✓ | ✓ |
| Shadowsocks 原生 | ✓ | ✓ | ✓ | ✓ |
| Hysteria 1（HY1） | ✓ | — | ✓ | — |
| Hysteria 2（HY2） | ✓ | ✓ | ✓ | — |
| TUIC v5 | ✓ | — | ✓ | — |
| AnyTLS | ✓ | — | ✓ | — |
| Mieru | ✓ | — | ✓ | — |
| SOCKS 入站 | ✓ | — | — | — |
| HTTP Proxy 入站 | ✓ | — | — | — |
| NaiveProxy 入站 | ✓ | — | — | — |

### 快速选核

- **HY1、TUIC v5、AnyTLS、Mieru：** 两套管理脚本均使用 Sing-box。
- **HY2：** xbnode 可使用 Sing-box 或 Xray；AriNode 使用 Sing-box。启用 HY2 混淆时优先选择 Sing-box。
- **VLESS REALITY：** 两套脚本均支持。普通证书不适用于 REALITY；使用 XHTTP / SplitHTTP 时应使用 Xray。
- **Trojan + XHTTP / SplitHTTP：** 本次核对的 xbnode 版本使用 Xray；本次核对的 AriNode 版本不支持该组合。
- **XHTTP / SplitHTTP：** xbnode 的 VMess、VLESS、Trojan 会切换到 Xray；AriNode 的 VMess、VLESS 在未被固定到 Sing-box 时会自动切换到 Xray。AriNode Trojan 不接受这两种传输方式。
- **同一服务器混合节点：** AriNode 可在符合条件时为不同节点使用不同 Core；不要假定先选择的全局内核会自动适配所有协议。

### 协议字段注意事项

- HY1 与 HY2 都使用 `protocol=hysteria`，通过整数 `version=1` 或 `version=2` 区分。
- TUIC 建议由面板明确下发整数 `version=5`；不支持 TUIC v4。
- Shadowsocks 使用原生模式时，应关闭插件并清空 `plugin_opts`。
- SS2022 在两套脚本中都要求非空 `server_key`。本次核对的 Xboard 普通节点接口仅对 `2022-blake3-aes-128-gcm` 和 `2022-blake3-aes-256-gcm` 生成该字段；`2022-blake3-chacha20-poly1305` 的标准响应中 `server_key` 为 `null`，会被向导拒绝。
- HY2 的 Xray 入站构建不包含 Sing-box 分支使用的混淆参数；启用混淆时使用 Sing-box，并用实际客户端订阅验证。
- VLESS 扩展加密字段在两个后端的处理方式不同，不能只凭面板显示或单一字段判断两种内核均支持。

## TLS 与证书判断

管理脚本会先识别节点协议和 TLS 模式，再判断是否需要普通 TLS 证书。**仅填写 SNI、域名或嵌套 TLS 字段，不等于启用了顶层 TLS 开关。**

### 各协议证书要求

| 协议 / 模式 | 普通 TLS 证书要求 |
|---|---|
| VMess | 顶层整数 `tls=1` 时需要；`tls=0` 时不需要 |
| VLESS 普通 TLS | `tls=1` 时需要；`tls=0` 时不需要 |
| VLESS REALITY | `tls=2`，无需普通 TLS 证书 |
| Trojan | 需要证书，建议面板设置 `tls=1`；`tls=0` 时 xbnode 仍要求证书，AriNode 会拒绝该配置 |
| Shadowsocks 原生 | 不需要 |
| Hysteria 1 / Hysteria 2 | 协议自身依赖 TLS，需要证书 |
| TUIC v5 | 需要证书 |
| AnyTLS | 需要证书 |
| Mieru | 不需要普通 TLS 证书 |
| SOCKS | 仅接受关闭 TLS |
| HTTP Proxy / NaiveProxy | 顶层 `tls=1` 时需要 |

对于 VMess、VLESS、Trojan，两套向导均拒绝 `tls=2`；`tls=2` 仅用于 VLESS REALITY。

### 证书域名如何自动获取？

需要在本机配置证书时，向导按以下顺序寻找默认域名：

1. 当前节点的 SNI，例如 `tls_settings.server_name` 或 `server_name`。
2. 若没有明确 SNI，再尝试当前节点的 `domain`、`host` 等域名字段。
3. 重新生成配置时，若仍未取得域名，再尝试原配置中唯一匹配的证书域名。
4. 如果提示框已显示正确域名，例如 `[hk.example.com]`，直接按回车即可；显示 `[必填]` 时才需要手动输入。

传输层的 `networkSettings.host` 不作为证书域名来源。HY2 通常可从标准响应的 `host` 获取域名；TUIC 应重点检查 `server_name` 和 `tls_settings`。

> 证书域名必须与客户端实际校验的 SNI 相匹配。直接回车只是接受脚本显示的默认域名，不会自动修改面板 SNI。若要更换 SNI，应同步修改面板节点域名、证书和客户端订阅。

### 证书配置来源与申请方式

向导会先检查面板是否下发有效的 `cert_config`。如果面板已有可用证书配置，通常优先使用面板配置；没有可用配置时，再根据脚本逻辑进入本地证书配置流程。

| 方式 | 条件与注意事项 |
|---|---|
| HTTP-01 自动申请 | 域名应解析到本机公网入口，公网 TCP 80 必须能够到达验证服务；不适用于 IP 或通配符域名。 |
| DNS-01 自动申请 | 需要 DNS 服务商 API 凭据，无需开放 TCP 80；可用于通配符证书。 |
| 自签名证书 | 客户端严格校验时，必须预先信任该证书。两套向导均不为 VMess 新建自签名证书。 |
| 使用已有证书 | 提供匹配的证书与私钥绝对路径；更新外部证书后，也要同步更新节点实际使用的文件。 |

### 自定义 DNS 与证书不是一回事

主菜单 `9` 的自定义 DNS 用于节点域名解析，不会修改 TLS SNI，也不能替代 DNS-01 的服务商 API 凭据。

- 自定义 DNS：控制节点运行时使用的 DNS 解析地址。
- TLS 证书：用于满足协议及客户端的 TLS 身份验证。
- DNS-01：通过 DNS 服务商 API 完成 ACME 域名所有权验证。

## 协议与证书说明的适用范围

以上摘要对应以下核对版本：

| 项目 | 核对版本 |
|---|---|
| Xboard-Node | `1.13` |
| AriNode | `20261219-4c835ce3` |
| 管理脚本 | AriNode 4.0 / xbnode 4.0 |
| 兼容性说明核对日期 | 2026-12-20 |

保留旧配置、手写配置、机器模式、其他后端版本或面板接口字段变化，可能产生不同结果。表格说明的是向导判断与对应后端构建逻辑，不等同于对所有客户端版本、实际握手、公网证书签发和业务流量的保证。

完整字段说明、传输层矩阵、REALITY 参数、面板证书配置差异、端口冲突示例及源码定位，放在对应的进阶维护文档中，不在项目首页展开。

## 界面预览

完整安装流程、主菜单、全部子菜单、DNS 切换状态和证书选项：

- [安装流程](docs/preview.md#安装流程)
- [全部子菜单](docs/preview.md#子菜单)
- [DNS 切换](docs/preview.md#切换-dns)
- [高级功能](docs/preview.md#高级功能)
- [证书选项](docs/preview.md#证书选项)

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
- **查看版本记录：** [CHANGELOG](CHANGELOG.md)。
- **查看安装与维护步骤：** [维护指南](docs/guide.md)。

## 上游项目

- [Xboard 前端](https://github.com/cedar2025/Xboard)
- [AriNode 后端](https://github.com/Foxtea267/AriNode)
- [Xboard-Node 后端](https://github.com/cedar2025/Xboard-Node)

---

<p align="center">
  <strong>Xboard Node Tools</strong><br>
  统一维护 · 独立更新
</p>
