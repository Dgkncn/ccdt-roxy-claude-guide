#!/usr/bin/env bash
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi
# ==============================================================================
# 第三步 (macOS 端)：交互填写 Roxy API 密钥与代理，自动创建同环境指纹窗口并打开 4 站自检
# 仓库主页: https://github.com/Dgkncn/ccdt-roxy-claude-guide
# 联系推特: https://x.com/zixunclub (@zixunclub) | AI 商店: https://51xueai.org
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNNER="${SCRIPT_DIR}/../shared/roxy-api-runner.mjs"

NODE_BIN=""
if command -v node >/dev/null 2>&1; then
  NODE_BIN="$(command -v node)"
elif [ -x "$HOME/.local/share/ccdt/node" ]; then
  NODE_BIN="$HOME/.local/share/ccdt/node"
elif [ -x "$HOME/.local/share/ccdt/bin/node" ]; then
  NODE_BIN="$HOME/.local/share/ccdt/bin/node"
else
  echo "❌ 未检测到 Node.js！请先运行第二步 02-install-client.sh 安装 ccdt (自带运行时)，或执行 brew install node。"
  exit 1
fi

exec "$NODE_BIN" "$RUNNER" "$@"
