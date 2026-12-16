#!/usr/bin/env bash
# 启动入口：读 VLM key → 起 rbnx boot。
#
# 用法：
#   bash scripts/start.sh [manifest]   # 默认 robonix_manifest.local.yaml，
#                                      # 没有就用 robonix_manifest.yaml
#
# 这台机器没有 ROS 2 图（上层服务通过 Atlas 注册的 gRPC / MCP 调原语，power_*
# 仅走 MCP；原语在进程内用 TCP 直连 PLC），所以
# 不 source setup.bash、也不起 rmw_zenohd —— 唯一「外部进程」就是 PLC 自己。
set -euo pipefail

DEPLOY_DIR="$(cd "$(dirname "$0")/.." && pwd)"

# 构建期的 .venv 同时管两件事：
#   1. codegen 的解释器。protobuf 是构建时 pin 的 6.33.6，用系统 python3
#      （可能更旧或更新的 protoc）生成 *_pb2，原语 import 期就会报
#      "Runtime version cannot be older than the linked gencode version"。
#      rbnx boot 里如果内联触发构建，child 会继承这个变量。
#   2. 运行时 import 期要的 mcp / fastmcp / uvicorn（见包 README：MCP 声明
#      之后 `_ensure_mcp_app` 在 import 时就去找它们）。系统 python3 里未必
#      有，所以把 .venv/bin 放 PATH 最前面：子进程里的裸 `python3` 就会用
#      venv 那份；venv 是 --system-site-packages 建的，系统里其余包仍可见。
# 没有 .venv 时不报错——只跑不带 MCP 的离线调试仍然可以，缺包会在启动日志
# 里明确报 ImportError。先跑一次 scripts/build.sh 即可。
if [[ -x "$DEPLOY_DIR/.venv/bin/python" ]]; then
  export RBNX_CODEGEN_PYTHON="${RBNX_CODEGEN_PYTHON:-$DEPLOY_DIR/.venv/bin/python}"
  export PATH="$DEPLOY_DIR/.venv/bin:$PATH"
else
  echo "[start] 没有 $DEPLOY_DIR/.venv —— 先跑 bash scripts/build.sh" >&2
  echo "        运行时缺 mcp / fastmcp 的话，栈会在原语 import 期失败。" >&2
fi

# 本地优先：如果存在 gitignore 掉的 robonix_manifest.local.yaml（临时把某个
# 包指到隔壁 checkout），就用它；否则用提交进仓库的清单。
DEFAULT_MANIFEST="$DEPLOY_DIR/robonix_manifest.local.yaml"
[[ -f "$DEFAULT_MANIFEST" ]] || DEFAULT_MANIFEST="$DEPLOY_DIR/robonix_manifest.yaml"
MANIFEST="${1:-$DEFAULT_MANIFEST}"
if [[ ! -f "$MANIFEST" ]]; then
  echo "[start] 清单不存在：$MANIFEST" >&2
  exit 1
fi

# pilot 的三个 ${VLM_*} 由 boot 进程的环境变量展开。放一份 gitignore 掉的
# .vlmkey（内容就是 export VLM_BASE_URL=... 等三行）比在历史里留 key 好。
if [[ -f "$DEPLOY_DIR/.vlmkey" ]]; then
  # shellcheck disable=SC1091
  source "$DEPLOY_DIR/.vlmkey"
fi
missing=()
[[ -n "${VLM_BASE_URL:-}" ]] || missing+=("VLM_BASE_URL")
[[ -n "${VLM_API_KEY:-}"  ]] || missing+=("VLM_API_KEY")
[[ -n "${VLM_MODEL:-}"    ]] || missing+=("VLM_MODEL")
if (( ${#missing[@]} > 0 )); then
  echo "[start] 未设置 ${missing[*]}；pilot 会起不来。" >&2
  echo "        模板在 $DEPLOY_DIR/.vlmkey.example：" >&2
  echo "          cp .vlmkey.example .vlmkey && chmod 600 .vlmkey" >&2
  echo "        然后改掉里面的三个值（.vlmkey 已被 gitignore）。" >&2
  echo "        只想跑离线链路时按模板末尾的说明用 fake VLM。" >&2
fi

cd "$DEPLOY_DIR"
mkdir -p rbnx-boot/logs

# --no-update-check：跳过 boot 前对 url: 包的 git fetch（唯一的原语
# primitive-hdu-cass-plc 用 url: 引用），不让现场卡在拉取上；
# 要刷新远端内容请显式跑 `rbnx update`。
rbnx boot -v --no-update-check -f "$MANIFEST"
