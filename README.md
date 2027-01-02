![Xboard Node Tools · AriNode 与 Xboard-Node 节点管理脚本](docs/images/cover.png)

<p align="center">
  <strong>Xboard 节点管理脚本与配套 Linux 工具</strong><br>
  面向 AriNode 与 Xboard-Node 的节点管理工具集，提供节点部署、双内核管理、DNS 配置、TLS 证书管理、备份恢复及 Linux 系统维护等功能。
</p>

---

## 快速安装

### AriNode

适用于使用 systemd 运行 AriNode 的 Linux 主机。

```bash
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/AriNode.sh \
  -o /root/AriNode.sh && \
chmod +x /root/AriNode.sh && \
ln -sfn /root/AriNode.sh /usr/local/bin/ari-node && \
/root/AriNode.sh install
```

安装后运行：

```bash
ari-node
```

### Xboard-Node

适用于使用 Docker Compose 部署 Xboard-Node 的 Linux 主机。首次部署前，请确认 Docker Engine 与 Docker Compose V2 已安装；也可先运行下方的系统依赖安装脚本。

```bash
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/xboard-node.sh \
  -o /root/xboard-node.sh && \
chmod +x /root/xboard-node.sh && \
ln -sfn /root/xboard-node.sh /usr/local/bin/xbnode && \
/root/xboard-node.sh install
```

安装后运行：

```bash
xbnode
```

## 协议与证书兼容性

进阶技术说明整理了节点协议支持范围、Sing-box / Xray 内核选择规则、TLS 与 REALITY 参数、证书配置及域名判断、DNS 配置关系和端口冲突检查。

[**查看：双后端协议与内核对照表**](双后端协议与内核对照表.md)

[**查看：双内核协议兼容性进阶说明**](双内核协议兼容性进阶说明.md)

## 界面预览

[![两套脚本主菜单预览](docs/images/main.png)](docs/preview.md)

[浏览全部界面预览](docs/preview.md) · [安装与维护指南](docs/guide.md)

## 配套工具

除节点管理脚本外，项目还提供一组独立的 Linux 配套工具，涵盖 DNS 管理、系统清理、时间校对、Docker 环境部署及 TCP 网络优化等功能。

### AKDNS

```bash
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/akdns.sh \
  -o /root/akdns.sh && \
chmod +x /root/akdns.sh && \
bash /root/akdns.sh
```

### 系统清理工具

```bash
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/sys-clean.sh \
  -o /root/sys-clean.sh && \
chmod +x /root/sys-clean.sh && \
bash /root/sys-clean.sh
```

### 时间校对工具

```bash
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/fix-time.sh \
  -o /root/fix-time.sh && \
sed -i '1s/^\xEF\xBB\xBF//;s/\r$//' /root/fix-time.sh && \
chmod 700 /root/fix-time.sh && \
bash -n /root/fix-time.sh && \
bash /root/fix-time.sh
```

<details>
<summary><strong>查看常用命令</strong></summary>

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

</details>

### Docker 环境与基础依赖安装（仅 Xboard-Node 需要）

安装内容包括 Docker CE、Docker CLI、containerd、Docker Buildx、Docker Compose V2，以及 ca-certificates、curl、git、python3。脚本会优先保留已有 Docker 组件和依赖，不主动升级或替换。

```bash
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/install-deps.sh \
  -o /root/install-deps.sh && \
chmod +x /root/install-deps.sh && \
bash /root/install-deps.sh
```

### LotSpeed 编译环境部署

```bash
curl -fsSL https://raw.githubusercontent.com/manfly17/xboard-node-tools/main/lotkit.sh \
  -o /root/lotkit.sh && \
chmod 700 /root/lotkit.sh && \
bash -n /root/lotkit.sh && \
bash /root/lotkit.sh
```

<details>
<summary><strong>查看常用命令</strong></summary>

按上方命令安装后，请先执行 `cd /root`，再使用下表中的命令。

| 命令 | 功能 |
|---|---|
| `bash lotkit.sh` | 自动部署编译环境 |
| `bash lotkit.sh check` | 只读环境预检 |
| `bash lotkit.sh verify` | 检查运行状态 |
| `bash lotkit.sh after-reboot` | 重启后复查 |
| `bash lotkit.sh remove` | 移除编译环境，保留 iperf3 |
| `bash lotkit.sh --help` | 查看帮助 |

</details>

### TCP 网络加速管理

```bash
curl -fsSL https://raw.githubusercontent.com/ylx2016/Linux-NetSpeed/master/tcpx.sh \
  -o /root/tcpx.sh && \
chmod 700 /root/tcpx.sh && \
bash -n /root/tcpx.sh && \
bash /root/tcpx.sh
```

安装后运行：

```bash
tcpx
```

 <details>
<summary><strong>查看 LotSpeed 激进配置与常用命令</strong></summary>

```bash
# 1. 初始化配置文件
/usr/local/bin/lotspeed save

# 2. 设置全局速率上限：10 Gbps（1250000000 Bytes/s）
sed -i 's/lotserver_rate=.*/lotserver_rate=1250000000/g' /etc/lotspeed/config.conf

# 3. 设置最大拥塞窗口：30000 packets
sed -i 's/lotserver_max_cwnd=.*/lotserver_max_cwnd=30000/g' /etc/lotspeed/config.conf

# 4. 设置 FAST Alpha：45
sed -i 's/lotserver_fast_alpha=.*/lotserver_fast_alpha=45/g' /etc/lotspeed/config.conf

# 5. 设置 Brave Push：18%
sed -i 's/lotserver_brave_push_pct=.*/lotserver_brave_push_pct=18/g' /etc/lotspeed/config.conf

# 6. 开启 Turbo Mode
sed -i 's/lotserver_turbo=.*/lotserver_turbo=Y/g' /etc/lotspeed/config.conf

# 7. 关闭 Safe Mode
sed -i 's/lotserver_safe_mode=.*/lotserver_safe_mode=N/g' /etc/lotspeed/config.conf

# 8. 重新加载配置
/usr/local/bin/lotspeed load

# 9. 保存配置
/usr/local/bin/lotspeed save

# 10. 查看运行状态
/usr/local/bin/lotspeed status
```

</details>

## 更新与维护

- **更新后端程序：** 打开对应节点管理菜单 `10 → 1`，进入“版本与升级”，按提示检查并升级 AriNode 或 Xboard-Node 后端程序。
- **注意：** 此操作更新的是后端程序，不是 AriNode / xbnode 节点管理脚本。管理脚本与后端程序分别维护，升级后端不会自动替换管理脚本。

## 上游项目

- [Xboard 前端](https://github.com/cedar2025/Xboard)
- [AriNode 后端](https://github.com/Foxtea267/AriNode)
- [Xboard-Node 后端](https://github.com/cedar2025/Xboard-Node)

---

<p align="center">
  <strong>Xboard Node Tools</strong><br>
  统一维护 · 独立更新
</p>
