#!/bin/zsh
set -eu
ROOT="${0:A:h}"
if ! /usr/bin/xcrun --find swiftc >/dev/null 2>&1; then
  print '需要 Xcode Command Line Tools。请先在终端执行 xcode-select --install。'
  exit 2
fi
if ! /usr/bin/python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3,9) else 2)' >/dev/null 2>&1; then
  print '需要 Python 3.9 或更新版本；请先安装或更新 Xcode Command Line Tools。'
  exit 2
fi
/usr/bin/python3 "$ROOT/runtime/check_integrity.py" "$ROOT"
mkdir -p "$ROOT/.build/module-cache"
if [[ ! -x "$ROOT/.build/native" || "$ROOT/runtime/native.swift" -nt "$ROOT/.build/native" ]]; then
  print '首次启动：编译包内 Apple 原生加工程序……'
  /usr/bin/xcrun swiftc -O -module-cache-path "$ROOT/.build/module-cache" "$ROOT/runtime/native.swift" -o "$ROOT/.build/native"
fi
if (( $# == 0 )); then
  GALLERY=$(/usr/bin/osascript -e 'POSIX path of (choose folder with prompt "选择照片图库文件夹")') || exit 2
  /usr/bin/python3 "$ROOT/runtime/run.py" "$GALLERY"
else
  /usr/bin/python3 "$ROOT/runtime/run.py" "$@"
fi
