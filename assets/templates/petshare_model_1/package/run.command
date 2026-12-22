#!/bin/sh
set -eu
PACKAGE_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ "$(uname -s)" != "Darwin" ]; then
  printf '需要 macOS 14+、Apple Silicon 和 Xcode 命令行工具。\n' >&2
  exit 2
fi
if ! command -v python3 >/dev/null 2>&1; then
  printf '未找到 Python 3.9+。请先安装 Python 3 与 Xcode 命令行工具。\n' >&2
  exit 2
fi
if [ "$#" -eq 0 ]; then
  GALLERY_DIR=$(/usr/bin/osascript -e 'POSIX path of (choose folder with prompt "请选择要用于宠物盯的图库文件夹")') || exit 2
  set -- "$GALLERY_DIR"
fi
exec python3 -u "$PACKAGE_DIR/src/pipeline.py" "$@"
