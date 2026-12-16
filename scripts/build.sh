#!/usr/bin/env bash
# 部署构建入口：先准备一个部署内的 venv（codegen 要的 grpcio / grpcio-tools，
# 以及 robonix_api 在 import 期要的 mcp / fastmcp / pyyaml），再按清单构建
# 清单里声明的软件包（url: 克隆到 rbnx-boot/cache/，或本地 path:）。
#
# 为什么单独开一个 venv
# --------------------
# 构建期的 protobuf 是 6.x，系统 python3 里可能装着别的版本（现场机器、
# JetPack 之类的镜像常把 protobuf 钉在 5 以下）。装进 .venv、并加
# --system-site-packages，效果是：
#   * venv 里这份 pin 排在 sys.path 前面，codegen 一定用它；
#   * 系统里其余包（这台机器没有 ROS 2，但别的工具可能有）仍然可见。
# 系统 python3 本身一行没改，原语运行时（scripts/start.sh）照旧用 python3。
#
# 注意：.venv 只在**构建**时生效（下面 export 的 PATH / RBNX_CODEGEN_PYTHON
# 不会跨 shell 保留）。如果运行时也缺 mcp / fastmcp，启动前得自己在同一个
# shell 里 `export PATH="$PWD/.venv/bin:$PATH"`，或者把 start.sh 的解释器
# 改成 .venv/bin/python —— 见仓库 README「Build」一节。
set -euo pipefail

DEPLOY_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VENV="$DEPLOY_DIR/.venv"

if ! command -v rbnx >/dev/null 2>&1; then
  echo "[build] 找不到 rbnx（PATH=$PATH）" >&2
  echo "  先按 Robonix 的安装说明装好命令行工具，再重跑本脚本。" >&2
  exit 1
fi

if [[ ! -x "$VENV/bin/python" ]]; then
  echo "[build] 创建构建环境 $VENV"
  if ! python3 -m venv --system-site-packages "$VENV"; then
    echo "[build] venv 创建失败。" >&2
    echo "  Debian/Ubuntu 上多半是缺 python3-venv：apt install python3-venv" >&2
    exit 1
  fi
fi

# 版本与 robonix codegen 对齐：grpcio-tools 生成 stub，protobuf 是运行期
# 序列化库，两者必须能与 robonix_api 一起 import。每次构建都装一遍，
# 保证 .venv 里的 pin 与脚本一致（pip 已装则不动作，很快）。
"$VENV/bin/pip" install -q \
  grpcio==1.80.0 protobuf==6.33.6 "mcp>=1.27,<2" "fastmcp>=3,<5" "pyyaml>=6" \
  grpcio-tools==1.76.0 \
  "typing_extensions>=4.0"

# 包里 scripts/build.sh 调的是裸 `python3`（语法自检）和 rbnx codegen
# （后者认 RBNX_CODEGEN_PYTHON），所以两样都指到 venv 上。
export RBNX_CODEGEN_PYTHON="$VENV/bin/python"
export PATH="$VENV/bin:$PATH"

# 本地优先：如果有 gitignore 掉的 <repo>/robonix_manifest.local.yaml
# （比如临时把某个包指到隔壁 checkout），就用它；否则用提交进仓库的清单。
# 本仓库现在没有 local 清单 —— 唯一的原语用 url: 指向
# syswonder/primitive-hdu-cass-plc，首次构建会克隆到 rbnx-boot/cache/。
MANIFEST="$DEPLOY_DIR/robonix_manifest.local.yaml"
[[ -f "$MANIFEST" ]] || MANIFEST="$DEPLOY_DIR/robonix_manifest.yaml"
if [[ ! -f "$MANIFEST" ]]; then
  echo "[build] 找不到清单：$DEPLOY_DIR/robonix_manifest{,.local}.yaml" >&2
  exit 1
fi

# --no-update-check：跳过 url: 包的更新检查（要刷新远端内容请显式跑 `rbnx update`）。
rbnx build --no-update-check -f "$MANIFEST"
