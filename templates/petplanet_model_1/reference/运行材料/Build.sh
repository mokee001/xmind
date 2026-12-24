#!/bin/bash
set -eu
# Run in the package source directory. Only a new per-run build tree is used.
bin=$1
compiler=$(/usr/bin/xcrun --sdk macosx --find swiftc)
export SDKROOT=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)
export MACOSX_DEPLOYMENT_TARGET=15.0
export CLANG_MODULE_CACHE_PATH="$bin/modules"
mkdir -p "$bin/modules"
build_tool() {
    local name="$1"
    shift
    "$compiler" -swift-version 5 -module-cache-path "$bin/modules" -O -whole-module-optimization "$@" -o "$bin/$name-cli"
}
# Build and load common system modules before independent targets run in parallel.
build_tool album WalkAlbum.swift
(
    build_tool scan ImageKit.swift WalkScan.swift VisionAudit.swift
    build_tool objects ImageKit.swift StoryObjects.swift VisionAudit.swift
    build_tool items StoryItems.swift VisionAudit.swift
    build_tool publish Publish.swift
) &
one=$!
(
    build_tool workers WalkWorkers.swift
    build_tool discover -D DEEP_PETS -D WALK_DISCOVER WalkPets.swift VisionAudit.swift
    build_tool pets -D DEEP_PETS WalkPets.swift VisionAudit.swift
    build_tool refine -D DEEP_PETS -D REFINE_HELD WalkPets.swift VisionAudit.swift
) &
two=$!
(
    build_tool render -D STORY_LAYOUT ImageKit.swift StoryLook.swift WalkFallback.swift WalkRender.swift VisionAudit.swift
    build_tool engine -D STORY_LAYOUT -D WALK_ENGINE ImageKit.swift StoryLook.swift LocalLayout.swift LocalScenes.swift StoryLayout.swift WalkFallback.swift WalkSelect.swift WalkRun.swift WalkCompose.swift WalkTrace.swift VisionAudit.swift
) &
three=$!
failed=0
for pid in "$one" "$two" "$three"; do
    wait "$pid" || failed=1
done
exit "$failed"
