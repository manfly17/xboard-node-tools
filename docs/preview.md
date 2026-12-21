# 界面预览

[返回首页](../README.md) · [AriNode 使用说明](../arinode/README.md) · [xbnode 使用说明](../xbnode/README.md)

以下为管理脚本 4.0 的终端模拟预览。并排展示时左侧为 AriNode，右侧为 Xboard-Node。示例数据仅用于说明操作，实际版本、地址和日志以本机为准。

| 安装与菜单 | 日常管理 | 进阶操作 |
| --- | --- | --- |
| [主菜单](#主菜单) | [子菜单](#子菜单) | [高级功能](#高级功能) |
| [安装流程](#安装流程) | [切换 DNS](#切换-dns) | [证书选项](#证书选项) |
| [安装向导](#安装向导) | [服务与配置](#服务与配置) | [诊断与卸载](#诊断与卸载) |

## 主菜单

启动、停止、重启成功时用绿色提示。失败时标题为红色，下方显示具体原因。　[查看原图](images/main.png) · [返回目录](#界面预览)

![主菜单与操作反馈](images/main.png)

## 安装流程

首次安装、沿用配置、重新生成配置及多节点录入。　[查看原图](images/flow.png) · [返回目录](#界面预览)

![安装向导流程图](images/flow.png)

## 安装向导

以节点 1 为例，选择 Sing-box、自定义 DNS、HY2 和 HTTP-01。　[查看原图](images/wizard.png) · [返回目录](#界面预览)

![安装向导界面](images/wizard.png)

## 子菜单

包含自定义 DNS、高级功能、版本与升级、备份与恢复，以及各自的卸载选项。　[查看原图](images/menus.png) · [返回目录](#界面预览)

![全部子菜单](images/menus.png)

## 切换 DNS

绿色表示已启用自定义 DNS，青色表示使用系统 DNS。　[查看原图](images/dns.png) · [返回目录](#界面预览)

![自定义 DNS 与系统 DNS](images/dns.png)

## 服务与配置

主菜单 2–8 的操作示例，包括成功与失败反馈、状态、日志和配置编辑。　[查看原图](images/service.png) · [返回目录](#界面预览)

![服务与配置操作](images/service.png)

## 高级功能

AriNode 可管理证书，xbnode 只检查协议、TLS 和证书状态。　[查看原图](images/advanced.png) · [返回目录](#界面预览)

![升级、备份与证书检查](images/advanced.png)

## 证书选项

覆盖跳过证书、手动补填域名、DNS-01、自签名和已有文件。HTTP-01 见安装向导。　[查看原图](images/certificates.png) · [返回目录](#界面预览)

![证书设置分支](images/certificates.png)

## 诊断与卸载

对照 AriNode 的 DSOM 诊断和卸载确认，以及 xbnode 的容器与项目目录处理选项。　[查看原图](images/uninstall.png) · [返回目录](#界面预览)

![诊断与卸载选项](images/uninstall.png)
