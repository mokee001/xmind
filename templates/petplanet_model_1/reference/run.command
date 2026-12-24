#!/bin/bash
# Usage: /bin/bash run.command "/path/to/album-or-zip"
set -euo pipefail
umask 077
export PATH="/usr/bin:/bin:/usr/sbin:/sbin"
if [[ $# -gt 1 ]]; then printf '只需一个参数，请提供照片目录或 ZIP 路径。\n' >&2; exit 64; fi
root="$(cd -P "$(dirname "$0")" && pwd)"
src="$root/运行材料"
album=""
if [[ $# == 1 ]]; then
    album="$1"
    case "$album" in
        /*) ;;
        *) album="$PWD/$album" ;;
    esac
fi
cd "$src"
if [[ "$(/usr/bin/uname -m)" != arm64 ]] || [[ "$(/usr/bin/sw_vers -productVersion | cut -d. -f1)" -lt 15 ]]; then
    printf '请使用 Apple 芯片的 Mac 和 macOS 15 或更高版本，并关闭 Rosetta 模式。\n' >&2
    exit 69
fi
if ! /usr/bin/xcode-select -p >/dev/null 2>&1 || ! /usr/bin/xcrun --find swiftc >/dev/null 2>&1; then
    printf '缺少 Swift 工具链，请先安装 Xcode 16 或更新的 Command Line Tools。\n' >&2
    exit 69
fi
if [[ $# == 0 ]]; then album="$(/usr/bin/xcrun swift Choose.swift)"; fi
[[ -n "$album" ]] || exit 130
start="$(date +%s)"
dest="$(mktemp -d "$root/PetPlanet-Output-$(date +%Y%m%d-%H%M%S)-XXXXXX")"
touch "$dest/.petplanet-output"
mkdir "$dest/logs"
export PETPLANET_VISION_LOG_DIR="$dest/logs"
# Scratch and output are siblings on the same volume. Never reopen another session.
temp="$(mktemp -d "$dest/.session-XXXXXXXX")"
w="$temp/work"
mkdir "$w"
printf '本次输出目录 %s\n' "$dest"
stage=初始化
function close_session {
    local rc=$?
    trap - EXIT INT TERM
    if [[ "$rc" != 0 ]]; then
        printf '停止生成。阶段为 %s，退出码 %s。具体原因见 %s/run.log\n' "$stage" "$rc" "$dest" >&2
        printf 'failed\t%s\t%s\n' "$stage" "$rc" > "$dest/status.txt"
    fi
    # Remove only the scratch directory just created by mktemp, including temporary originals.
    case "$temp" in
        "$dest"/.session-????????) /bin/rm -rf -- "$temp" ;;
    esac
    exit "$rc"
}
trap close_session EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
exec > >(/usr/bin/tee -a "$dest/run.log") 2>&1
function progress {
    stage="$1"
    printf '[%s] %s\n' "$(date +%T)" "$stage"
    printf '%s\t%s\n' "$(date +%s)" "$stage" >> "$dest/logs/timeline.tsv"
}
progress "检查环境并编译本机程序"
/usr/bin/sw_vers
/usr/bin/xcrun swiftc --version
/bin/bash Build.sh "$w"
progress "读取图库并按内容去重"
"$w/album-cli" "$album" "$w"
progress "Apple Vision 准入识别与原片评分"
"$w/scan-cli" "$w/manifest.json" "$w/scan"
progress "Apple Vision 猫狗检测与物件挖掘"
"$w/workers-cli" "$w" &
worker=$!
a=0
b=0
"$w/objects-cli" "$w" || a=$?
wait "$worker" || b=$?
if [[ $a != 0 || $b != 0 ]]; then
    printf '素材识别失败。物件进程 %d，宠物进程 %d。\n' "$a" "$b" >&2
    exit 70
fi
progress "联合选片、前景分割、版式判定、合成与复核"
"$w/engine-cli" "$w" "$temp/result" "$src/设计快照/layout.json"
progress "验证原片映射、运行素材和海报"
"$w/publish-cli" "$temp" "$dest" "$start"
progress "完成"
printf 'success\n' > "$dest/status.txt"
printf '海报与记录已保存到 %s/result\n' "$dest"
