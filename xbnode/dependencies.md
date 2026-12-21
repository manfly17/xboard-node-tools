# 系统依赖安装脚本

[返回 xbnode](README.md) · [查看脚本](install-deps.sh) · [其他配套工具](../tools/README.md)

用于准备 Xboard-Node 的 Docker Compose 运行环境。若依赖已齐全，可直接[安装 xbnode](README.md#下载并安装)。

## 先检查现有环境

```bash
docker --version
docker compose version
```

脚本适用于受支持的 Debian 和 Ubuntu 版本，会检查并补装 CA 证书、curl、Git、Python 3、Docker CE、Docker Compose V2 或更高版本。已有容器业务时，请先核对当前 Docker 安装来源。

## 下载并运行

请以 `root` 身份在 Bash 下运行。下载本身需要 `curl` 和可用的 CA 证书。若尚未安装，可先从系统软件源安装，或把本目录的 `install-deps.sh` 上传到服务器再执行。

```bash
(
  set -e
  src=https://raw.githubusercontent.com/manfly17/xboard-node-tools/main
  f=$(mktemp /root/.install-deps.XXXXXX)
  trap 'rm -f -- "$f"' EXIT
  curl -fsSL "$src/xbnode/install-deps.sh" -o "$f"
  bash -n "$f"
  chmod 700 "$f"
  mv -fT -- "$f" /root/install-deps.sh
  bash /root/install-deps.sh
)
```

安装完成后再次检查 Docker 与 Compose 的版本，然后[进入 xbnode 安装向导](README.md#下载并安装)。
