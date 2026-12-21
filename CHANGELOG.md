# 发布记录

[返回首页](README.md) · [预览图集](docs/preview.md)

## 管理脚本 4.0

| 脚本 | 日常命令 | 运行方式 |
| --- | --- | --- |
| [AriNode](arinode/AriNode.sh) | `ari-node` | systemd |
| [Xboard-Node](xbnode/xboard-node.sh) | `xbnode` | Docker Compose |

- 统一安装向导、主菜单和操作反馈的文字与配色。
- 自定义 DNS 启用时显示绿色，使用系统 DNS 时显示青色。
- 两套脚本各自保留原有安装、升级、证书和卸载逻辑。

## 配套工具版本

| 工具 | 收录版本 | 本次收录来源 |
| --- | --- | --- |
| [AKDNS](tools/akdns.sh) | 3.0.0 | [manfly17/aktools](https://github.com/manfly17/aktools/blob/main/akdns.sh) |
| [系统清理](tools/sys-clean.sh) | 4.4 | [sys-clean-4.4.sh](https://github.com/manfly17/Xboard-Node/blob/dev/sys-clean-4.4.sh) |
| [时间校对](tools/fix-time.sh) | 3.0.0 | [fix-time.sh](https://github.com/manfly17/Xboard-Node/blob/dev/fix-time.sh) |
| [xbnode 系统依赖](xbnode/install-deps.sh) | 2.3 | [install-deps-2.3.sh](https://github.com/manfly17/Xboard-Node/blob/dev/install-deps-2.3.sh) |

管理脚本、配套工具和上游后端各自维护版本。工具名称链接到本仓库收录的副本，来源链接用于追溯原项目。
