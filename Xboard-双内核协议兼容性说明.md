# Xboard 双内核协议兼容性说明

适用于 Xboard 普通节点接口（UniProxy v1）和以下两套 **4.0 管理脚本**。核对日期为 2026-12-20。

| 后端 | 管理命令 | 管理脚本 | 核对版本 |
| --- | --- | --- | --- |
| Xboard-Node | `xbnode` | `xboard-node-4.0.sh` | `1.13` |
| AriNode | `ari-node` | `AriNode-4.0.sh` | `20261219-4c835ce3` |

本文说明的是新装或重新生成配置时，向导对节点内核及证书需求的判断。保留旧配置、手写配置、机器模式和其他版本的后端可能有不同表现。

> [!TIP]
> **快速选核**
>
> | 协议或组合 | xbnode | AriNode |
> | --- | --- | --- |
> | Hysteria 1（HY1） | Sing-box | Sing-box |
> | Hysteria 2（HY2） | Sing-box / Xray | Sing-box |
> | TUIC v5 | Sing-box | Sing-box |
> | AnyTLS | Sing-box | Sing-box |
> | Mieru | Sing-box | Sing-box |
> | VLESS REALITY | Sing-box / Xray | Sing-box / Xray |
> | Trojan + XHTTP | Xray | 不支持 |
>
> - HY2 开启混淆时优先选 Sing-box。
> - VLESS REALITY 无需申请普通 TLS 证书。
> - 本表仅作快速索引；传输方式、参数要求及自动切换条件以正文为准。

## 一、入站协议与内核

**✓** 表示向导允许该组合，且所列后端有相应的入站构建逻辑；**—** 表示向导不支持用该内核直接承载。表中列出的是**最终运行内核**，并不代表任意传输方式均可使用，仍需符合第二节的条件。

| 入站协议 | xbnode<br>Sing-box | xbnode<br>Xray | AriNode<br>Sing-box | AriNode<br>Xray | 普通 TLS 证书 |
| --- | :---: | :---: | :---: | :---: | --- |
| VMess | ✓ | ✓ | ✓ | ✓ | `tls=1` 时需要 |
| VLESS | ✓ | ✓ | ✓ | ✓ | `tls=1` 时需要，REALITY 无需 |
| Trojan | ✓ | ✓ | ✓ | ✓ | 需要，建议设 `tls=1` |
| Shadowsocks 原生 | ✓ | ✓ | ✓ | ✓ | 无需 |
| Hysteria 1（HY1） | ✓ | — | ✓ | — | 需要 |
| Hysteria 2（HY2） | ✓ | ✓ | ✓ | — | 需要 |
| TUIC v5 | ✓ | — | ✓ | — | 需要 |
| AnyTLS | ✓ | — | ✓ | — | 需要 |
| Mieru | ✓ | — | ✓ | — | 无需 |
| SOCKS | ✓ | — | — | — | 仅接受关闭 TLS |
| HTTP Proxy | ✓ | — | — | — | `tls=1` 时需要 |
| NaiveProxy | ✓ | — | — | — | `tls=1` 时需要 |

### 面板字段与协议差异

以下差异主要影响面板字段映射、向导判断和最终配置生成。遇到异常时，应优先检查节点接口的实际响应，而不是仅凭面板显示名称判断。

- **协议名称**建议用面板返回的标准小写值，如 `shadowsocks`、`hysteria`、`naive`。xbnode 按注册名判断。AriNode 能识别 `ss`、`hy2`、`hysteria2`、`v2ray` 等别名，仍需提供对应的版本字段。
- **HY1 和 HY2** 都用 `protocol=hysteria`，用整数 `version=1` 或 `version=2` 区分。HY1 在 AriNode 中要求 `up_mbps` 和 `down_mbps` 均为正整数。xbnode 没有相同的正值要求。
- **HY2 混淆**在 Xboard-Node 1.13 的两个内核上有差异。Xray 的 HY2 入站构建代码没有写入 Sing-box 分支使用的 `obfs` 参数。启用混淆时请用 Sing-box，并用实际订阅验证连接。
- **TUIC** 建议明确下发整数 `version=5`。两个向导也接受未提供版本或版本为 `0`，均不接受 v4。
- **Shadowsocks** 使用原生入站，关闭插件并清空 `plugin_opts`。
- **SS2022** 在两套脚本中都要求非空的 `server_key`。本次核对的 Xboard 普通节点接口仅为 `2022-blake3-aes-128-gcm` 和 `2022-blake3-aes-256-gcm` 生成该字段。选择 `2022-blake3-chacha20-poly1305` 时，标准响应中的 `server_key` 为 `null`，即使只有一个用户也会在向导中被拒绝。
- **VLESS 扩展加密**需另外核对。Xboard 返回的 `decryption` 在 Xboard-Node 1.13 中由 Xray 处理，Sing-box 会提示不支持。AriNode 此版本的 Xray 分支读取 `encryption` 和 `encryption_settings`。仅下发 `decryption` 时，不能据此认定扩展加密已启用。普通 VLESS 和 REALITY 仍按表中规则选核。
- **Mieru** 通过 `transport` 指定 TCP 或 UDP。
- **SOCKS** 一行只指入站。AriNode 高级功能中的 DSOM 用于查看动态 SOCKS5 出站状态和测试网关连通性。

## 二、传输方式与自动选核

### 2.1 直接支持的传输方式

以下三种协议使用顶层 `network`，建议用小写。未指定时按 `tcp` 处理。表内的 `http`、`h2` 是传输方式，第一节的 HTTP Proxy 是独立入站协议。

| 脚本与协议 | Sing-box | Xray |
| --- | --- | --- |
| xbnode · VMess、VLESS、Trojan | `tcp`、`ws`、`grpc`、`httpupgrade`、`http`、`h2` | `tcp`、`ws`、`grpc`、`httpupgrade`、`http`、`h2`、`xhttp`、`splithttp` |
| AriNode · VMess、VLESS | `tcp`、`ws`、`grpc`、`httpupgrade`、`http`、`h2` | `tcp`、`ws`、`grpc`、`httpupgrade`、`xhttp`、`splithttp` |
| AriNode · Trojan | `tcp`、`ws`、`grpc`、`httpupgrade`、`http`、`h2` | `tcp`、`ws`、`grpc` |

Xboard-Node 1.13 的 Xray 配置生成器将 `http` 和 `h2` 都写成 `h2`。表格说明向导和配置生成器的处理范围，实际握手还取决于内核与客户端版本。

### 2.2 XHTTP / SplitHTTP 会切换内核吗？

| 当 `network=xhttp` 或 `network=splithttp` 时 | 向导行为 |
| --- | --- |
| xbnode 的 VMess、VLESS 或 Trojan | 自动使用 Xray。同批节点需要不同内核时，按节点生成独立实例。 |
| AriNode 的 VMess 或 VLESS，选择 Sing-box 且未指定 `CoreName` | 自动改用 Xray。 |
| AriNode 的 VMess 或 VLESS，`CoreName` 指定了 Sing-box | 停止配置。应改选 Xray，或让 `CoreName` 指向已有的 Xray 内核。 |
| AriNode 的 VMess 或 VLESS，已选择 Xray | 直接使用 Xray。 |
| AriNode 的 Trojan | 两个内核均不接受 XHTTP 和 SplitHTTP。 |

例如，同一台服务器要部署 **VLESS + XHTTP 和 TUIC v5**，新建配置时可先选 Sing-box，AriNode 不指定 `CoreName`。向导会将 VLESS 交给 Xray，TUIC 留在 Sing-box。反过来先选 Xray，添加 TUIC 时不会自动切回 Sing-box。

## 三、TLS、REALITY 与证书

### 3.1 哪些节点需要证书？

> [!WARNING]
> VMess、VLESS 和 Trojan 的普通 TLS 证书判断取决于顶层整数 `tls`。仅填写 SNI、`security` 或嵌套的域名字段，不能代替这个开关。

VMess、VLESS 和 Trojan 看顶层整数 `tls`。

| 协议 | `tls=0` | `tls=1` | `tls=2` |
| --- | --- | --- | --- |
| VMess | 无需证书 | 需要证书 | 两套向导均拒绝 |
| VLESS | 无需证书 | 需要证书 | REALITY，无需普通证书 |
| Trojan | **xbnode 仍要求证书；AriNode 拒绝** | 需要证书 | 两套向导均拒绝 |

HY1、HY2、TUIC 和 AnyTLS 自身依赖 TLS，即使响应中没有单独的 `tls=1`，也要有可用证书。面板已提供可用证书配置时，通常无需再次手动申请。

### 3.2 VLESS REALITY 的参数差异

使用 `tls=2` 时，面板应在 `tls_settings` 中提供有效的 `server_name` 和 `private_key`。两个向导对目标端口和短 ID 的处理有所不同。

| 参数 | xbnode | AriNode |
| --- | --- | --- |
| `tls_settings.server_port` | 省略时按 443 处理。使用 Xray 且目标端口为非 443 时，还需提供带端口的 `tls_settings.dest`，如 `target.example.com:9443`。 | 必须明确填写有效的目标端口。 |
| `tls_settings.short_id` | 可用一个字符串或非空的字符串列表。 | 使用单个字符串。 |

短 ID 可用空字符串。非空时，每个短 ID 都应为偶数长度的十六进制字符串，最多 16 个字符。

顶层 `server_port` 指本机监听端口，`tls_settings.server_port` 指 REALITY 握手目标端口。两者可以不同，例如本机监听 8443，目标使用 443。

### 3.3 证书由面板管理还是在本机配置？

向导先判断协议是否需要普通证书，再看面板返回的 `cert_config`。本次核对的 Xboard 会把证书配置中的 `mode` 规范为 `cert_mode`，并在模式为 `none` 时省略整个 `cert_config`。

| 接口实际返回的内容 | xbnode | AriNode |
| --- | --- | --- |
| 需要证书，提供了有效的面板证书配置 | 优先用面板配置，跳过本地申请 | 使用面板配置，保留本地设置 |
| 需要证书，未返回 `cert_config` | 进入本地证书流程。若接口额外提供 `auto_tls=true` 和合适的 `domain`，可直接生成 HTTP-01 配置。 | 检查本地 `CertConfig`，按需配置 |
| 需要证书，接口显式返回 `cert_mode=auto` 或 `cert_mode=none` | 该组合无法通过向导 | 继续检查本地 `CertConfig` |
| 无需普通证书，却下发了启用的证书配置 | 提示移除冲突的配置并停止 | 提示后忽略该证书配置 |

上表的 `cert_mode` 均指 `cert_config` 内部字段。排查时应查看节点接口的实际响应，尤其要区分**没有返回该对象**和**对象中明确带有模式值**。

### 3.4 什么时候可以直接回车？

在本地配置证书时，向导按以下顺序寻找默认域名。

1. 先取当前节点的 SNI，例如 `tls_settings.server_name` 或 `server_name`。
2. 没有明确的 SNI 时，尝试同一节点的 `domain`、`host` 等域名字段。不会用传输层的 `networkSettings.host` 作为证书域名。
3. 重新生成配置时，若仍无可用域名，尝试取原配置中唯一匹配的证书域名。两套脚本均核对面板地址和节点 ID，AriNode 还会核对协议。
4. 提示中已有正确域名，直接按回车即可。显示 `[必填]` 时需手动填写。

例如，客户端校验 `hk.example.com`，提示框也显示 `[hk.example.com]`，直接回车即可。改填 `hk1.example.com` 不会改变客户端的 SNI。若要更换 SNI，应在面板更新该节点的名称，为新名称配置证书，并同步客户端订阅。

- HY2 的标准响应带有 `host`。TUIC 主要依靠 `server_name` 和 `tls_settings`。若只有 TUIC 没有默认值，先检查该节点的 TLS 服务器名称。
- 若面板明确将 SNI 设为 IP，使用本地自动申请前应改为合适的域名，或改用覆盖对应 IP 的已有证书。

### 3.5 本地证书方式

| 方式 | 适用条件与注意事项 |
| --- | --- |
| HTTP-01 | 域名应解析到验证服务所在的公网入口。公网 TCP 80 必须能到达验证服务。修改本地监听端口时需相应转发。向导不接受 IP 或通配符。 |
| DNS-01 | 需要 DNS 服务商的 API 凭据，可申请通配符证书，无需开放 TCP 80。xbnode 的本地向导提供 Cloudflare 和 AliDNS 两个预设。AriNode 另有“其他服务商”选项，可手动填写后端支持的服务商名称及环境变量。 |
| 自签名证书 | 客户端严格校验时须预先信任证书。两套向导均不为 VMess 新建自签名证书。 |
| 已有证书和私钥 | 填写配套文件的绝对路径。向导会复制文件。外部工具只更新原文件时，还需将新证书和私钥同步到节点使用的位置。 |

**菜单 9 的自定义 DNS** 用于节点解析域名。全新安装时默认启用，初始地址为 `1.1.1.1`，也可输入 `n` 选择系统 DNS。更换解析地址不会修改 SNI，也不能代替 DNS-01 的 API 凭据。DNS-01 的预设菜单只反映脚本交互选项，后端可接受的服务商范围可能更广。

**高级功能 → 3** 可重新查询节点协议与 TLS 需求。xbnode 只读检查，AriNode 还能按需修改本地证书配置。VLESS REALITY 显示“无需配置”属于正常结果。

## 四、同一台服务器可以复用端口吗？

向导在本轮生成配置时比较监听地址、传输层协议和顶层 `server_port`。以下示例假设监听地址相同。

| 同批节点 | 预检 | 原因 |
| --- | --- | --- |
| VLESS TCP 8443 + TUIC 8443 | 通过 | 分别使用 TCP 和 UDP |
| 原生 Shadowsocks 8443 + TUIC 8443 | 冲突 | Shadowsocks 同时占用 TCP 和 UDP，与 TUIC 共用 UDP 8443 |
| HY2 8443 + TUIC 8443 | 冲突 | 两者都占用 UDP 8443 |
| Trojan TCP 8443 + VLESS TCP 8443 | 冲突 | 两者都占用 TCP 8443 |

发生冲突时，建议在 Xboard 修改其中一个节点的服务端口，并同步检查端口映射、防火墙和客户端订阅。保留原配置时不会强制重新查询全部节点。本轮预检无法覆盖其他进程已占用的端口、端口跳跃范围、临时证书验证监听或面板后续变更。

## 五、核对依据与验证范围

### 5.1 管理脚本内的定位点

| 核对内容 | xbnode | AriNode |
| --- | --- | --- |
| 协议、传输与内核 | `KERNEL_PROTOCOLS`、`select_kernel()` | `_resolve_node_core()`、`tls_info()` |
| TLS 与 REALITY | `decide_certificate()` | `tls_info()` |
| 面板与本地证书 | `requires_local_cert()`、`_active_panel_cert()`、`make_cert()` | `panel_cert_status()`、`configure_one()` |
| 域名与旧配置 | `panel_names()`、`previous_cert_domain()`、`effective_cert()` | `panel_names()`、`previous_cert_domain()` |
| 端口冲突 | `reserve_listener()` | `reserve_listener()` |

### 5.2 源码

- **Xboard** 普通节点接口的 [ServerService::buildNodeConfig()](https://github.com/cedar2025/Xboard/blob/master/app/Services/ServerService.php) 决定协议字段、SS2022 的 `server_key` 和面板证书配置如何下发。
- **Xboard-Node 1.13** 的 [Sing-box 入站](https://github.com/cedar2025/Xboard-Node/blob/0a29338e1f102a462363ce3527417029f89bab28/internal/kernel/singbox/config.go)、[Xray 入站](https://github.com/cedar2025/Xboard-Node/blob/0a29338e1f102a462363ce3527417029f89bab28/internal/kernel/xray/config.go)及[节点服务与 TLS 处理](https://github.com/cedar2025/Xboard-Node/blob/0a29338e1f102a462363ce3527417029f89bab28/internal/service/service.go)。
- **AriNode 20261219-4c835ce3** 的[面板字段](https://github.com/Foxtea267/AriNode/blob/4c835ce38448533cf78768c9c6abcff668530ada/api/panel/node.go)、[内核选择](https://github.com/Foxtea267/AriNode/blob/4c835ce38448533cf78768c9c6abcff668530ada/core/selector.go)、[Sing-box 入站](https://github.com/Foxtea267/AriNode/tree/4c835ce38448533cf78768c9c6abcff668530ada/core/sing)及 [Xray 入站](https://github.com/Foxtea267/AriNode/blob/4c835ce38448533cf78768c9c6abcff668530ada/core/xray/inbound.go)。

### 5.3 验证范围

两套 4.0 修复版脚本合计运行 **274 项本地向导判断用例**；调整配色后的脚本版本重复运行同一组用例，结果一致。用例覆盖 48 项协议与内核组合、96 项传输与选核、36 项 TLS 模式，其余 94 项检查 REALITY 参数、协议版本、命名内核、端口、域名与证书配置等条件。预期拒绝的组合也计入用例。

> [!WARNING]
> 以上测试使用模拟面板响应，未验证公网证书签发与续期、真实服务监听、客户端握手或实际业务流量。测试结果不能替代部署环境中的端到端验证。

xbnode 默认使用 `latest` 镜像，AriNode 安装时可获取更新的正式版。后端版本变化后，请按实际部署版本重新核对所用协议组合。
