#!/bin/zsh
set -eu
TASK_ROOT="$(cd -- "$(dirname -- "$0")" && pwd)"
TASK_PYTHON="${ECHOO_PYTHON:-python3}"
if [ -z "${ECHOO_PYTHON:-}" ] && ! "$TASK_PYTHON" -c 'import PIL,numpy; assert (11,3) <= tuple(map(int,PIL.__version__.split(".")[:2])) < (14,0); assert 2 <= int(numpy.__version__.split(".")[0]) < 3' >/dev/null 2>&1; then
  if /usr/bin/python3 -c 'import sys,PIL,numpy; assert sys.version_info >= (3,9); assert (11,3) <= tuple(map(int,PIL.__version__.split(".")[:2])) < (14,0); assert 2 <= int(numpy.__version__.split(".")[0]) < 3' >/dev/null 2>&1; then
    TASK_PYTHON=/usr/bin/python3
  fi
fi
if ! command -v "$TASK_PYTHON" >/dev/null 2>&1; then
  echo '未找到Python 3.9或更高版本。请先安装Python并加入PATH。' >&2
  exit 2
fi
if ! "$TASK_PYTHON" -c 'import sys; assert sys.version_info >= (3,9)' >/dev/null 2>&1; then
  echo '需要Python 3.9或更高版本。' >&2
  exit 2
fi
if ! "$TASK_PYTHON" -c 'import PIL,numpy; assert (11,3) <= tuple(map(int,PIL.__version__.split(".")[:2])) < (14,0); assert 2 <= int(numpy.__version__.split(".")[0]) < 3' >/dev/null 2>&1; then
  if [ ! -x "$TASK_ROOT/.runtime/bin/python" ]; then
    "$TASK_PYTHON" -m venv "$TASK_ROOT/.runtime"
  fi
  "$TASK_ROOT/.runtime/bin/python" -m pip install -r "$TASK_ROOT/requirements.txt"
  TASK_PYTHON="$TASK_ROOT/.runtime/bin/python"
fi
exec "$TASK_PYTHON" -B "$TASK_ROOT/run.py" "$@"
