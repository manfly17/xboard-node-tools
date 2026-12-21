# Xboard 双内核协议兼容性说明

适用于 Xboard 普通节点接口（UniProxy v1）和以下两套 **4.0 管理脚本**。核对日期为 2026-12-20。

| 后端 | 管理命令 | 管理脚本 | 核对版本 |
|---|---|---|---|
| Xboard-Node | `xbnode` | `xboard-node-4.0.sh` | `1.13` |
| AriNode | `ari-node` | `AriNode-4.0.sh` | `20261219-4c835ce3` |

新装或重新生成配置时，向导会为节点选用哪个内核、是否需要证书。保留旧配置、手写配置、机器模式和其他版本的后端可能有不同表现。

> **快速选核**
>
> - HY1、TUIC v5、AnyTLS、Mieru 在两套脚本里都选 Sing-box。
> - HY2 在 xbnode 可选两个内核，在 AriNode 选 Sing-box。开启 HY2 混淆时优先选 Sing-box。
> - VLESS REALITY 在两套脚本里都可用，无需申请普通证书。使用 XHTTP / SplitHTTP 时选 Xray。
> - Trojan + XHTTP 选 xbnode 的 Xray。本文核对的 AriNode 版本不支持这个组合。

## 一、入站协议与内核

**✓** 表示向导允许该组合，且所列后端有相应的入站构建逻辑。**—** 表示向导不支持用该内核直接承载。表中列的是**最终运行内核**，传输方式还需符合第二节的条件。

| 入站协议 | xbnode<br>Sing-box | xbnode<br>Xray | AriNode<br>Sing-box | AriNode<br>Xray | 普通 TLS 证书 |
|---|:---:|:---:|:---:|:---:|---|
| VMess | ✓ | ✓ | ✓ | ✓ | `tls=1` 时需要 |
| VLESS | ✓ | ✓ | ✓ | ✓ | `tls=1` 时需要，REALITY 无需 |
| Trojan | ✓ | ✓ | ✓ | ✓ | 需要，建议设 `tls=1` |
| Shadowsocks 原生 | ✓ | ✓ | ✓ | ✓ | 无需 |
| Hysteria 1（HY1） | ✓ | — | ✓ | — | 需要 |
| Hysteria 2（HY2） | ✓ | ✓ | ✓ | — | 需要 |
| TUIC v5 | ✓ | — | ✓ | — | 需要 |
| AnyTLS | ✓ | — | ✓ | — | 需要 |
| Mieru | ✓ | — | ✓ | — | 无需 |
| SOCKS | ✓ | — | — | — | 无需 |
| HTTP Proxy | ✓ | — | — | — | 按 TLS 设置判断 |
| NaiveProxy | ✓ | — | — | — | 按 TLS 设置判断 |

### 传输方式与特殊组合

| 协议 | 传输方式 | xbnode | AriNode |
|---|---|---|---|
| VMess / VLESS | TCP / WS / gRPC | 按面板配置及内核能力 | 按面板配置及内核能力 |
| VMess / VLESS | XHTTP / SplitHTTP | Xray | Xray（符合自动切换条件时） |
| Trojan | TCP / WS / gRPC | 按面板配置及内核能力 | 按面板配置及内核能力 |
| Trojan | XHTTP / SplitHTTP | Xray | 不支持 |
| HY2 | UDP | Sing-box 或 Xray | Sing-box |
| TUIC v5 | UDP | Sing-box | Sing-box |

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

## 二、TLS 与证书判断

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

## 三、适用范围与核对版本

| 项目 | 核对版本 |
|---|---|
| Xboard-Node | `1.13` |
| AriNode | `20261219-4c835ce3` |
| 管理脚本 | AriNode 4.0 / xbnode 4.0 |
| 核对日期 | 2026-12-20 |

保留旧配置、手写配置、机器模式、其他后端版本或面板接口字段变化，可能产生不同结果。表格说明的是向导判断与对应后端构建逻辑，不等同于对所有客户端版本、实际握手、公网证书签发和业务流量的保证。

