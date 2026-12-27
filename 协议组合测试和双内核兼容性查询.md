# 双后端协议与内核对照表 · 4.1

**Xboard-Node / AriNode · 128 项配置 · 4 种内核选项判断**

> 本 README 按原始 `node-protocols-4.1.html` 的八页内容整理，保留各页配置表、说明、测试边界与来源信息。交互式筛选功能属于 HTML 版本，Markdown 版本以静态表格呈现。

## 目录

1. [双后端协议与内核对照表](#第1页)
2. [VLESS · 常规组合](#第2页)
3. [VLESS · 已启用 Encryption](#第3页)
4. [VMess 与 Trojan](#第4页)
5. [Shadowsocks 与其他入站](#第5页)
6. [特殊参数与常见拒绝条件](#第6页)
7. [VMess 与 Trojan · 其他安全模式](#第7页)
8. [核对范围与来源](#第8页)

## 状态标识

- `Sing-box` / `Xray`：脚本放行该内核选项。
- `→ Xray`：默认选项会自动切换到 Xray。
- `拒绝`：脚本拦截该组合。
- `×`：已知不兼容。
- `?`：仍需核对，不能视为真实可用。
- `普通证书：需要/无需`：是否需要常规 TLS 证书，不代表 REALITY 证书要求。

## 第1页：双后端协议与内核对照表

两份脚本新建普通节点时，直接回车选 1（Sing-box），手选 2 使用 Xray。先看下表常用组合，再按协议查详细条件。

| 面板节点配置 | Xboard-Node 默认选 1（Sing-box） | Xboard-Node 手选 2（Xray） | AriNode 默认选 1（Sing-box） | AriNode 手选 2（Xray） | 普通证书 | 使用提示 |
| --- | --- | --- | --- | --- | --- | --- |
| VLESS + TCP | Sing-box | Xray | Sing-box | Xray | 无需 | 未启用普通 TLS。 |
| VLESS + WS + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 两端 WS 路径保持一致。 |
| VLESS + TCP + REALITY | Sing-box | Xray | Sing-box | Xray | 无需 | 核对 REALITY 参数与客户端。 |
| VLESS + XHTTP | → Xray | Xray | → Xray | Xray | 无需 | 默认选项会自动转到 Xray。 |
| VLESS + TCP + Encryption | Sing-box × | Xray | Sing-box ? | Xray ? | 无需 | Xboard-Node 请手选 Xray。 |
| VMess + XHTTP + TLS | → Xray | Xray | → Xray | Xray | 需要 | 默认选项会自动转到 Xray。 |
| Trojan + XHTTP + TLS | → Xray | Xray | 拒绝 | 拒绝 | 需要 | 只有 Xboard-Node 放行。 |
| 2022-blake3-aes-128-gcm | Sing-box | Xray | Sing-box | Xray | 无需 | 需面板提供 server_key。 |
| 2022-blake3-chacha20-poly1305 | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 面板未给 server_key，四列都拒绝。 |
| Hysteria v1 · UDP | Sing-box | 拒绝 | Sing-box | 拒绝 | 需要 | 明确 v1，上传和下载带宽均为正数。 |
| Hysteria v2 · UDP | Sing-box | Xray | Sing-box | 拒绝 | 需要 | AriNode 请用默认 Sing-box。 |
| TUIC v5 · UDP | Sing-box | 拒绝 | Sing-box | 拒绝 | 需要 | 请用 TUIC v5。 |
| AnyTLS + TCP | Sing-box | 拒绝 | Sing-box | 拒绝 | 需要 | 使用原生 TCP 和 TLS。 |
| Mieru + UDP | Sing-box ? | 拒绝 | Sing-box ? | 拒绝 | 无需 | 核对客户端是否收到 Mieru 订阅。 |
| HTTP + TLS 开启 | Sing-box | 拒绝 | 拒绝 | 拒绝 | 需要 | 此处指独立 HTTP 代理入站。 |

**本页状态说明：** 内核名 脚本放行 → Xray 自动切换 拒绝 脚本拦截 × 已知不兼容 ? 仍需核对

- **选择内核**：仅启用 VLESS Encryption 不会触发自动切换。Xboard-Node 的普通 TCP 加密节点应手选 Xray。AriNode 的加密字段传递还需按版本核实。
- **查找搭配**：第 2 页查 VLESS，第 3 页查 Encryption，第 4 页查 VMess 和 Trojan，第 5 页查 SS 等 8 类协议。第 6、7 页列出特殊参数和拒绝条件，第 8 页说明依据。
- **如何看结果**：“普通证书”指入站是否需要常规 TLS 证书，可由面板或本机提供。脚本放行仅表示通过所测判断，客户端订阅、证书签发和真实连通性需另行验证。

> 普通节点 · 模拟面板测试，未验证真实节点流量 2026.12.27 / 01

## 第2页：VLESS · 常规组合

本页均关闭 VLESS Encryption，未设置 flow。只写传输名的行表示 tls=0。选 1 默认 Sing-box，选 2 为 Xray。

| 面板节点配置 | Xboard-Node 默认选 1（Sing-box） | Xboard-Node 手选 2（Xray） | AriNode 默认选 1（Sing-box） | AriNode 手选 2（Xray） | 普通证书 | 使用提示 |
| --- | --- | --- | --- | --- | --- | --- |
| TCP | Sing-box | Xray | Sing-box | Xray | 无需 | 未启用普通 TLS。 |
| TCP + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 准备与域名匹配的 TLS 证书。 |
| TCP + REALITY | Sing-box | Xray | Sing-box | Xray | 无需 | 核对 REALITY 参数与客户端。 |
| WS | Sing-box | Xray | Sing-box | Xray | 无需 | 两端 WS 路径保持一致。 |
| WS + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 两端 WS 路径保持一致。 |
| WS + REALITY | Sing-box ? | Xray ? | Sing-box ? | Xray ? | 无需 | 建议 TCP，核对内核与客户端。 |
| gRPC | Sing-box | Xray | Sing-box | Xray | 无需 | 两端 serviceName 保持一致。 |
| gRPC + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 两端 serviceName 保持一致。 |
| gRPC + REALITY | Sing-box | Xray | Sing-box | Xray | 无需 | 核对 REALITY 参数与客户端。 |
| HTTPUpgrade | Sing-box | Xray | Sing-box | Xray | 无需 | 客户端需支持 HTTPUpgrade。 |
| HTTPUpgrade + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 客户端需支持 HTTPUpgrade。 |
| HTTPUpgrade + REALITY | Sing-box ? | Xray ? | Sing-box ? | Xray ? | 无需 | 建议 TCP，核对内核与客户端。 |
| H2 | Sing-box | Xray ? | Sing-box | 拒绝 | 无需 | 优先 Sing-box。旧 H2 有版本限制。 |
| H2 + TLS | Sing-box | Xray ? | Sing-box | 拒绝 | 需要 | 优先 Sing-box。旧 H2 有版本限制。 |
| H2 + REALITY | Sing-box ? | Xray ? | Sing-box ? | 拒绝 | 无需 | REALITY 建议改用 TCP。 |
| HTTP | Sing-box ? | Xray ? | Sing-box ? | 拒绝 | 无需 | 选 Sing-box，核对订阅传输名。 |
| HTTP + TLS | Sing-box ? | Xray ? | Sing-box ? | 拒绝 | 需要 | 选 Sing-box，核对订阅传输名。 |
| HTTP + REALITY | Sing-box ? | Xray ? | Sing-box ? | 拒绝 | 无需 | REALITY 建议改用 TCP。 |
| XHTTP | → Xray | Xray | → Xray | Xray | 无需 | 默认选项会自动转到 Xray。 |
| XHTTP + TLS | → Xray | Xray | → Xray | Xray | 需要 | 默认选项会自动转到 Xray。 |
| XHTTP + REALITY | → Xray | Xray | → Xray | Xray | 无需 | 默认选项会自动转到 Xray。 |
| SplitHTTP | → Xray ? | Xray ? | → Xray ? | Xray ? | 无需 | 建议面板使用小写 xhttp。 |
| SplitHTTP + TLS | → Xray ? | Xray ? | → Xray ? | Xray ? | 需要 | 建议面板使用小写 xhttp。 |
| SplitHTTP + REALITY | → Xray ? | Xray ? | → Xray ? | Xray ? | 无需 | 建议面板使用小写 xhttp。 |

**本页状态说明：** 内核名 脚本放行 → Xray 自动切换 拒绝 脚本拦截 × 已知不兼容 ? 仍需核对

- **REALITY**：使用本表的 TCP 示例时无需普通证书。测试中使用了格式有效的密钥字段、域名、443 端口和非空 short_id。空值差异见第 6 页。
- **传输限制**：Xray 上游对 REALITY 的传输有限制。WS、HTTPUpgrade、旧 HTTP / H2 即使脚本放行也需核对具体版本。

> 普通节点 · 模拟面板测试，未验证真实节点流量 2026.12.27 / 02

## 第3页：VLESS · 已启用 Encryption

以下 24 行全部启用 VLESS Encryption。表中 TLS、REALITY 是额外的传输层选项，未设置 flow。

| 面板节点配置 | Xboard-Node 默认选 1（Sing-box） | Xboard-Node 手选 2（Xray） | AriNode 默认选 1（Sing-box） | AriNode 手选 2（Xray） | 普通证书 | 使用提示 |
| --- | --- | --- | --- | --- | --- | --- |
| TCP | Sing-box × | Xray | Sing-box ? | Xray ? | 无需 | Xboard-Node 请手选 Xray。 |
| TCP + TLS | Sing-box × | Xray | Sing-box ? | Xray ? | 需要 | Xboard-Node 请手选 Xray。 |
| TCP + REALITY | Sing-box × | Xray | Sing-box ? | Xray ? | 无需 | Xboard-Node 请手选 Xray。 |
| WS | Sing-box × | Xray | Sing-box ? | Xray ? | 无需 | 优先核对 Xboard-Node 的 Xray。 |
| WS + TLS | Sing-box × | Xray | Sing-box ? | Xray ? | 需要 | 优先核对 Xboard-Node 的 Xray。 |
| WS + REALITY | Sing-box × | Xray ? | Sing-box ? | Xray ? | 无需 | 上游 Xray 对此 REALITY 传输有限制。 |
| gRPC | Sing-box × | Xray | Sing-box ? | Xray ? | 无需 | 优先核对 Xboard-Node 的 Xray。 |
| gRPC + TLS | Sing-box × | Xray | Sing-box ? | Xray ? | 需要 | 优先核对 Xboard-Node 的 Xray。 |
| gRPC + REALITY | Sing-box × | Xray | Sing-box ? | Xray ? | 无需 | 优先核对 Xboard-Node 的 Xray。 |
| HTTPUpgrade | Sing-box × | Xray | Sing-box ? | Xray ? | 无需 | 优先核对 Xboard-Node 的 Xray。 |
| HTTPUpgrade + TLS | Sing-box × | Xray | Sing-box ? | Xray ? | 需要 | 优先核对 Xboard-Node 的 Xray。 |
| HTTPUpgrade + REALITY | Sing-box × | Xray ? | Sing-box ? | Xray ? | 无需 | 上游 Xray 对此 REALITY 传输有限制。 |
| H2 | Sing-box × | Xray ? | Sing-box ? | 拒绝 | 无需 | 旧 HTTP 传输有版本限制，建议换 TCP。 |
| H2 + TLS | Sing-box × | Xray ? | Sing-box ? | 拒绝 | 需要 | 旧 HTTP 传输有版本限制，建议换 TCP。 |
| H2 + REALITY | Sing-box × | Xray ? | Sing-box ? | 拒绝 | 无需 | 旧 HTTP 传输有版本限制，建议换 TCP。 |
| HTTP | Sing-box × | Xray ? | Sing-box ? | 拒绝 | 无需 | 旧 HTTP 传输有版本限制，建议换 TCP。 |
| HTTP + TLS | Sing-box × | Xray ? | Sing-box ? | 拒绝 | 需要 | 旧 HTTP 传输有版本限制，建议换 TCP。 |
| HTTP + REALITY | Sing-box × | Xray ? | Sing-box ? | 拒绝 | 无需 | 旧 HTTP 传输有版本限制，建议换 TCP。 |
| XHTTP | → Xray | Xray | → Xray ? | Xray ? | 无需 | 因 XHTTP 切换。AriNode 需核对。 |
| XHTTP + TLS | → Xray | Xray | → Xray ? | Xray ? | 需要 | 因 XHTTP 切换。AriNode 需核对。 |
| XHTTP + REALITY | → Xray | Xray | → Xray ? | Xray ? | 无需 | 因 XHTTP 切换。AriNode 需核对。 |
| SplitHTTP | → Xray ? | Xray ? | → Xray ? | Xray ? | 无需 | 核对订阅别名与服务端解密字段。 |
| SplitHTTP + TLS | → Xray ? | Xray ? | → Xray ? | Xray ? | 需要 | 核对订阅别名与服务端解密字段。 |
| SplitHTTP + REALITY | → Xray ? | Xray ? | → Xray ? | Xray ? | 无需 | 核对订阅别名与服务端解密字段。 |

**本页状态说明：** 内核名 脚本放行 → Xray 自动切换 拒绝 脚本拦截 × 已知不兼容 ? 仍需核对

- **Xboard-Node**：Sing-box 明确不支持该加密方式。Xray 会读取 decryption。XHTTP 自动切换来自传输类型，Encryption 开关本身不改变内核。
- **AriNode**：脚本会放行部分组合。尚未核实实际后端是否将 decryption 传给内核，选 Xray 也不能据此确认能用。测试只判断选核，未执行加密握手。

> 普通节点 · 模拟面板测试，未验证真实节点流量 2026.12.27 / 03

## 第4页：VMess 与 Trojan

VMess 逐项列出未开 TLS 和开启 TLS 两种搭配。Trojan 本页统一开启标准 TLS。其他安全模式见第 7 页。

| 面板节点配置 | Xboard-Node 默认选 1（Sing-box） | Xboard-Node 手选 2（Xray） | AriNode 默认选 1（Sing-box） | AriNode 手选 2（Xray） | 普通证书 | 使用提示 |
| --- | --- | --- | --- | --- | --- | --- |
| VMess + TCP | Sing-box | Xray | Sing-box | Xray | 无需 | 未启用普通 TLS。 |
| VMess + TCP + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 准备与域名匹配的 TLS 证书。 |
| VMess + WS | Sing-box | Xray | Sing-box | Xray | 无需 | 两端 WS 路径保持一致。 |
| VMess + WS + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 两端 WS 路径保持一致。 |
| VMess + gRPC | Sing-box | Xray | Sing-box | Xray | 无需 | 两端 serviceName 保持一致。 |
| VMess + gRPC + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 两端 serviceName 保持一致。 |
| VMess + HTTPUpgrade | Sing-box | Xray | Sing-box | Xray | 无需 | 客户端需支持 HTTPUpgrade。 |
| VMess + HTTPUpgrade + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 客户端需支持 HTTPUpgrade。 |
| VMess + H2 | Sing-box | Xray ? | Sing-box | 拒绝 | 无需 | 优先 Sing-box。旧 H2 有版本限制。 |
| VMess + H2 + TLS | Sing-box | Xray ? | Sing-box | 拒绝 | 需要 | 优先 Sing-box。旧 H2 有版本限制。 |
| VMess + HTTP | Sing-box ? | Xray ? | Sing-box ? | 拒绝 | 无需 | 选 Sing-box，核对订阅传输名。 |
| VMess + HTTP + TLS | Sing-box ? | Xray ? | Sing-box ? | 拒绝 | 需要 | 选 Sing-box，核对订阅传输名。 |
| VMess + XHTTP | → Xray | Xray | → Xray | Xray | 无需 | 默认选项会自动转到 Xray。 |
| VMess + XHTTP + TLS | → Xray | Xray | → Xray | Xray | 需要 | 默认选项会自动转到 Xray。 |
| VMess + SplitHTTP | → Xray ? | Xray ? | → Xray ? | Xray ? | 无需 | 建议面板使用小写 xhttp。 |
| VMess + SplitHTTP + TLS | → Xray ? | Xray ? | → Xray ? | Xray ? | 需要 | 建议面板使用小写 xhttp。 |
| Trojan + TCP + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 准备与域名匹配的 TLS 证书。 |
| Trojan + WS + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 两端 WS 路径保持一致。 |
| Trojan + gRPC + TLS | Sing-box | Xray | Sing-box | Xray | 需要 | 两端 serviceName 保持一致。 |
| Trojan + HTTPUpgrade + TLS | Sing-box | Xray | Sing-box | 拒绝 | 需要 | AriNode 需选 Sing-box。 |
| Trojan + H2 + TLS | Sing-box | Xray ? | Sing-box | 拒绝 | 需要 | 优先 Sing-box。旧 H2 有版本限制。 |
| Trojan + HTTP + TLS | Sing-box ? | Xray ? | Sing-box ? | 拒绝 | 需要 | 选 Sing-box，核对订阅传输名。 |
| Trojan + XHTTP + TLS | → Xray | Xray | 拒绝 | 拒绝 | 需要 | 只有 Xboard-Node 放行。 |
| Trojan + SplitHTTP + TLS | → Xray ? | Xray ? | 拒绝 | 拒绝 | 需要 | 建议面板使用小写 xhttp。 |

**本页状态说明：** 内核名 脚本放行 → Xray 自动切换 拒绝 脚本拦截 × 已知不兼容 ? 仍需核对

- **Trojan**：AriNode 的 Xray 只放行 TCP、WS、gRPC。HTTPUpgrade、H2 和 HTTP 选 Sing-box。AriNode 两个选项都拒绝 Trojan + XHTTP。
- **别名**：xhttp 与 splithttp 在这两个脚本中触发相同的选核判断。Xboard 的通用订阅代码显式处理 xhttp，订阅端对别名的支持要另行核对。

> 普通节点 · 模拟面板测试，未验证真实节点流量 2026.12.27 / 04

## 第5页：Shadowsocks 与其他入站

前六行均为原生 Shadowsocks，使用 TCP / UDP，无插件。HTTP 代理入站与前面几页的 HTTP 传输分开列出。

| 面板节点配置 | Xboard-Node 默认选 1（Sing-box） | Xboard-Node 手选 2（Xray） | AriNode 默认选 1（Sing-box） | AriNode 手选 2（Xray） | 普通证书 | 使用提示 |
| --- | --- | --- | --- | --- | --- | --- |
| aes-128-gcm | Sing-box | Xray | Sing-box | Xray | 无需 | 原生 SS，未启用插件。 |
| aes-256-gcm | Sing-box | Xray | Sing-box | Xray | 无需 | 原生 SS，未启用插件。 |
| chacha20-ietf-poly1305 | Sing-box | Xray | Sing-box | Xray | 无需 | 具体算法由后端识别。 |
| 2022-blake3-aes-128-gcm | Sing-box | Xray | Sing-box | Xray | 无需 | 需面板提供 server_key。 |
| 2022-blake3-aes-256-gcm | Sing-box | Xray | Sing-box | Xray | 无需 | 需面板提供 server_key。 |
| 2022-blake3-chacha20-poly1305 | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 面板未给 server_key，四列都拒绝。 |
| Hysteria v1 · UDP | Sing-box | 拒绝 | Sing-box | 拒绝 | 需要 | 明确 v1，上传和下载带宽均为正数。 |
| Hysteria v2 · UDP | Sing-box | Xray | Sing-box | 拒绝 | 需要 | AriNode 请用默认 Sing-box。 |
| TUIC v5 · UDP | Sing-box | 拒绝 | Sing-box | 拒绝 | 需要 | 请用 TUIC v5。 |
| AnyTLS + TCP | Sing-box | 拒绝 | Sing-box | 拒绝 | 需要 | 使用原生 TCP 和 TLS。 |
| Mieru + TCP | Sing-box ? | 拒绝 | Sing-box ? | 拒绝 | 无需 | 核对客户端是否收到 Mieru 订阅。 |
| Mieru + UDP | Sing-box ? | 拒绝 | Sing-box ? | 拒绝 | 无需 | 核对客户端是否收到 Mieru 订阅。 |
| SOCKS + TLS 关闭 | Sing-box | 拒绝 | 拒绝 | 拒绝 | 无需 | 仅 Xboard-Node 的 Sing-box。 |
| SOCKS + TLS 开启 | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本均未放行此组合。 |
| Naïve + TLS 关闭 | Sing-box ? | 拒绝 | 拒绝 | 拒绝 | 无需 | 还需核对订阅及客户端 TLS 要求。 |
| Naïve + TLS 开启 | Sing-box ? | 拒绝 | 拒绝 | 拒绝 | 需要 | 核对客户端是否收到 Naïve 订阅。 |
| HTTP + TLS 关闭 | Sing-box | 拒绝 | 拒绝 | 拒绝 | 无需 | 此处指独立 HTTP 代理入站。 |
| HTTP + TLS 开启 | Sing-box | 拒绝 | 拒绝 | 拒绝 | 需要 | 此处指独立 HTTP 代理入站。 |

**本页状态说明：** 内核名 脚本放行 → Xray 自动切换 拒绝 脚本拦截 × 已知不兼容 ? 仍需核对

- **SS2022**：当前核对的 Xboard 面板只为两种 AES 2022 方式生成 server_key。ChaCha20 2022 这一行按面板返回空值测试，两个脚本都会在选核前拒绝。
- **HY 与 TUIC**：Hysteria 在面板中用 version=1 或 2 表示。AriNode 的 Xray 对两者都拒绝。Xboard-Node 的 Xray 只放行 HY2。选择 Xray 不会自动退回 Sing-box。
- **客户端订阅**：Xboard 的 General 通用订阅分派中未找到 Naïve 和 Mieru。其他订阅格式可能不同。若节点列表看不到该协议，先对照实际客户端订阅。

> 普通节点 · 模拟面板测试，未验证真实节点流量 2026.12.27 / 05

## 第6页：特殊参数与常见拒绝条件

这页单独测试会影响配置结果的字段。除另有说明，VLESS 采用 TCP，SS 采用原生入站。

| 面板节点配置 | Xboard-Node 默认选 1（Sing-box） | Xboard-Node 手选 2（Xray） | AriNode 默认选 1（Sing-box） | AriNode 手选 2（Xray） | 普通证书 | 使用提示 |
| --- | --- | --- | --- | --- | --- | --- |
| VLESS + TCP + TLS + Vision | Sing-box ? | Xray ? | Sing-box ? | Xray ? | 需要 | 需客户端与服务端的 flow 一致。 |
| VLESS + TCP + REALITY + Vision | Sing-box ? | Xray ? | Sing-box ? | Xray ? | 无需 | Vision 与 Encryption 是两个选项。 |
| VLESS + REALITY · short_id 为空串 | Sing-box ? | Xray ? | Sing-box ? | Xray ? | 无需 | 允许空字符串，仍要与客户端一致。 |
| VLESS + REALITY · short_id 为 null | 拒绝 | 拒绝 | Sing-box ? | Xray ? | 无需 | 仅 AriNode 按空串处理。 |
| SS + AES 2022 缺 server_key | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两种 AES 2022 均需此字段。 |
| SS + 启用插件 | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本都不启动 SS 插件。 |
| SS + 原生入站 + TLS | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 原生 SS 不叠加普通 TLS。 |
| Hysteria + v1 · 上下行均为 0 | Sing-box ? | 拒绝 | 拒绝 | 拒绝 | 需要 | AriNode 要求上、下行都填正数。 |
| Hysteria + 未指定版本 | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 明确指定版本 1 或 2。 |
| TUIC + v4 | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 请使用 v5。 |
| Mieru + TCP + TLS | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | Mieru 使用原生 TCP 或 UDP。 |
| VMess + network = kcp | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 不在脚本传输列表内。 |
| VLESS + network = kcp | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 不在脚本传输列表内。 |
| Trojan + network = kcp | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 不在脚本传输列表内。 |

**本页状态说明：** 内核名 脚本放行 → Xray 自动切换 拒绝 脚本拦截 × 已知不兼容 ? 仍需核对

- **空值含义**：空字符串写作 ""，null 表示字段存在但没有字符串值。Xboard-Node 对这两者处理不同。AriNode 会把 null 当空字符串处理。两端仍需使用一致的 short_id。
- **Vision**：Vision 是 flow 选项，Encryption 是独立的加密选项。本页 Vision 两行没有开启 Encryption。两份脚本的放行结果不能证明客户端已启用相同的 flow。
- **带宽与版本**：HY1 上、下行均为 0 时，Xboard-Node 的检查会放行，但仍要确认内核启动条件。AriNode 两项均要求正整数。TUIC 建议面板明确指定 v5。
- **测试边界**：KCP 三行使用小写 network=kcp 并开启普通 TLS。SS 插件行使用非空 plugin 和 plugin_opts。测试没有修改面板、脚本或生产服务器。

> 普通节点 · 模拟面板测试，未验证真实节点流量 2026.12.27 / 06

## 第7页：VMess 与 Trojan · 其他安全模式

逐一测试 8 种传输。tls=0 表示面板显式关闭 TLS，REALITY 对应 tls=2。这里的拒绝结果仅适用于两份 4.1 脚本。

| 面板节点配置 | Xboard-Node 默认选 1（Sing-box） | Xboard-Node 手选 2（Xray） | AriNode 默认选 1（Sing-box） | AriNode 手选 2（Xray） | 普通证书 | 使用提示 |
| --- | --- | --- | --- | --- | --- | --- |
| VMess + TCP + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| VMess + WS + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| VMess + gRPC + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| VMess + HTTPUpgrade + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| VMess + H2 + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| VMess + HTTP + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| VMess + XHTTP + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| VMess + SplitHTTP + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| Trojan + TCP + tls=0 | Sing-box ? | Xray ? | 拒绝 | 拒绝 | 需要 | 仍按 TLS 处理，不能当明文。 |
| Trojan + TCP + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| Trojan + WS + tls=0 | Sing-box ? | Xray ? | 拒绝 | 拒绝 | 需要 | 仍按 TLS 处理，不能当明文。 |
| Trojan + WS + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| Trojan + gRPC + tls=0 | Sing-box ? | Xray ? | 拒绝 | 拒绝 | 需要 | 仍按 TLS 处理，不能当明文。 |
| Trojan + gRPC + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| Trojan + HTTPUpgrade + tls=0 | Sing-box ? | Xray ? | 拒绝 | 拒绝 | 需要 | 仍按 TLS 处理，不能当明文。 |
| Trojan + HTTPUpgrade + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| Trojan + H2 + tls=0 | Sing-box ? | Xray ? | 拒绝 | 拒绝 | 需要 | 仍按 TLS 处理，不能当明文。 |
| Trojan + H2 + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| Trojan + HTTP + tls=0 | Sing-box ? | Xray ? | 拒绝 | 拒绝 | 需要 | 仍按 TLS 处理，不能当明文。 |
| Trojan + HTTP + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| Trojan + XHTTP + tls=0 | → Xray ? | Xray ? | 拒绝 | 拒绝 | 需要 | 仍按 TLS 处理，不能当明文。 |
| Trojan + XHTTP + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |
| Trojan + SplitHTTP + tls=0 | → Xray ? | Xray ? | 拒绝 | 拒绝 | 需要 | 仍按 TLS 处理，不能当明文。 |
| Trojan + SplitHTTP + REALITY | 拒绝 | 拒绝 | 拒绝 | 拒绝 | — | 两份脚本只放行 VLESS 的 REALITY。 |

**本页状态说明：** 内核名 脚本放行 → Xray 自动切换 拒绝 脚本拦截 × 已知不兼容 ? 仍需核对

- **Trojan 关闭 TLS**：Xboard-Node 仍要求证书，其后端也有启用 TLS 的处理。AriNode 脚本直接拒绝。若要部署通常的 Trojan 节点，请按第 4 页使用标准 TLS。
- **REALITY**：Xboard 可为 Trojan 生成 REALITY 相关字段，但这两份脚本对 Trojan 和 VMess 的此项配置均拒绝。请勿将脚本结果推广到全部客户端或其他后端。

> 普通节点 · 模拟面板测试，未验证真实节点流量 2026.12.27 / 07

## 第8页：核对范围与来源

适用于这次修复后的两份 4.1 管理脚本。4.1 是脚本版本，实际服务器安装的后端版本和内核分支可能不同。

- **核对范围**：11 类面板入站协议，128 份模拟配置，每份按两种后端、两个菜单选项分别判断，共 512 次。首页仅摘录常用组合。传输层测试使用单节点、有效端口和示例域名。
- **测试方法**：本地模拟 Xboard 的 UniProxy 响应，调用脚本原有的配置读取、选核、证书判断与监听检查函数。未运行 anctl init、实际后端、证书签发或客户端握手。加密字段只作非空示例。
- **适用范围**：以普通节点重新生成配置为准，不含机器发现、外置插件、任意自定义入站、全部密码算法或客户端版本。AriNode 显式指定 CoreName 绑定 Sing-box 时，VMess / VLESS 的 XHTTP 不会自动切换。
- **传输写法**：标准写法为 tcp、ws、grpc、httpupgrade、h2、http、xhttp、splithttp。传输名按面板字段测试，不代表面板界面一定提供全部选项。这里的 HTTP 与 XHTTP 不可互换。

### 本次核对的脚本

xboard-node-4.1.sh 第 1764–1775、2002–2022、2121–2140、2323–2420 行 SHA-256 前 12 位 9035bc5637a1 AriNode-4.1.sh 第 662–682、823–980、1324–1339、2494–2504、2608–2639 行 SHA-256 前 12 位 0bb138a8d4c8

### 上游资料与核对内容

- [Xboard · 面板节点类型 ↗ app/Models/Server.php](https://github.com/cedar2025/Xboard/blob/master/app/Models/Server.php) — 11 种协议、TLS 模式及版本字段。
- [Xboard · 后端配置 ↗ ServerService.php](https://github.com/cedar2025/Xboard/blob/master/app/Services/ServerService.php) — 2022 系列的 server_key、VLESS 的 decryption 与节点传输信息。
- [Xboard · 通用订阅 ↗ General.php](https://github.com/cedar2025/Xboard/blob/master/app/Protocols/General.php) — 客户端获得的传输参数、Encryption 和 Trojan 订阅字段。
- [Xboard-Node · Sing-box ↗ singbox/config.go](https://github.com/cedar2025/Xboard-Node/blob/dev/internal/kernel/singbox/config.go) — 核对入站构建、VLESS 加密警告、传输名称和证书处理。
- [Xboard-Node · Xray ↗ xray/config.go](https://raw.githubusercontent.com/cedar2025/Xboard-Node/dev/internal/kernel/xray/config.go) — 核对 VLESS、Trojan、XHTTP、SS2022 及 HY2 的配置生成。
- [AriNode · 支持范围 ↗ README.zh-CN.md](https://github.com/Foxtea267/AriNode/blob/main/README.zh-CN.md) — 区分项目自身支持的内核和 4.1 脚本提供的两个内核选项。
- [内核依赖 · Xboard-Node ↗ go.mod](https://github.com/cedar2025/Xboard-Node/blob/dev/go.mod) — 项目使用替换模块，不能直接套用主线全部行为。
- [内核依赖 · AriNode ↗ go.mod](https://github.com/Foxtea267/AriNode/blob/main/go.mod) — AriNode 引用的内核分支与 Xboard-Node 不同。
- [Xray-core · 主线传输条件 ↗ transport_internet.go](https://github.com/XTLS/Xray-core/blob/main/infra/conf/transport_internet.go) — 旧 HTTP / H2 与 REALITY 传输限制仅作为待核对提示。

> 普通节点 · 模拟面板测试，未验证真实节点流量 2026.12.27 / 08

核对范围 11 类面板入站协议，128 份模拟配置，每份按两种后端、两个菜单选项分别判断，共 512 次。首页仅摘录常用组合。传输层测试使用单节点、有效端口和示例域名。 测试方法 本地模拟 Xboard 的 UniProxy 响应，调用脚本原有的配置读取、选核、证书判断与监听检查函数。未运行 anctl init、实际后端、证书签发或客户端握手。加密字段只作非空示例。 适用范围 以普通节点重新生成配置为准，不含机器发现、外置插件、任意自定义入站、全部密码算法或客户端版本。AriNode 显式指定 CoreName 绑定 Sing-box 时，VMess / VLESS 的 XHTTP 不会自动切换。 传输写法 标准写法为 tcp、ws、grpc、httpupgrade、h2、http、xhttp、splithttp。传输名按面板字段测试，不代表面板界面一定提供全部选项。这里的 HTTP 与 XHTTP 不可互换。

资料取自 Xboard 的 master、Xboard-Node 的 dev、AriNode 的 main 和 Xray-core 的 main 分支。链接指向动态分支。脚本判断以本次核对的文件为准。

---

**版本：** 4.1  
**整理日期：** 2026.12.27  
**适用范围：** 本次修复后的 Xboard-Node 与 AriNode 两份 4.1 管理脚本。实际后端版本、内核分支、客户端和面板版本可能不同。

**测试声明：** 本文记录模拟面板配置下的脚本判断结果，不代表实际后端启动、证书签发、客户端握手或真实流量验证。生产部署前请在测试环境完成端到端验证。
