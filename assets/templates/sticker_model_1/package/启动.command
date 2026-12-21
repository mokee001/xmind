#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
if [ "$#" -eq 0 ]; then printf "请输入图库完整路径: "; IFS= read -r GALLERY; else GALLERY=$1; shift; fi
exec python3 "$ROOT/run.py" "${GALLERY:-$1}" "$@"
