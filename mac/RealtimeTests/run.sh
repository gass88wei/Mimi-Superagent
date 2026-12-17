#!/bin/bash
# Offline only. Run on Apple Silicon macOS 14+ with the Swift SDK.
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
failed=0
run_suite() {
    local name=$1
    shift
    echo "Testing $name"
    swiftc -swift-version 5 -target arm64-apple-macosx12.0 \
        -module-cache-path "$tmp/cache" -D MIMI_REALTIME -D MIMI_FRAME_TESTS \
        "$@" "${name}Tests.swift" -o "$tmp/$name" && "$tmp/$name" || failed=1
}
src=../Realtime
run_suite ToolCalls "$src"/{Intent,ToolCalls}.swift
run_suite Frame "$src"/{Intent,ToolCalls,Surface}.swift
run_suite Model "$src"/{Intent,ToolCalls,Surface,Ingress,Model}.swift
run_suite Runtime "$src/Intent.swift" "$src/TaskContext.swift" "$src/Runtime.swift" "$src/HighLoop.swift" ConcurrencyCases.swift PersistentCases.swift
run_suite Pipeline "$src"/{Intent,ToolCalls,Surface,Ingress,Model,Runtime,HighLoop,TaskContext,VisualBinding,RegionBinding,SpatialSolver}.swift
run_suite Voice "$src/Voice.swift"
run_suite KeyLease "$src/KeyLease.swift"
run_suite Ingress "$src"/{Intent,ToolCalls,Surface,Ingress}.swift
# Manual only: compile as shown in KeyLeaseTests.swift, then run "$d/test" --keychain-test.
# ControlsTests checks macOS 14 availability before initializing offscreen AppKit.
if (( $(sw_vers -productVersion | cut -d. -f1) >= 14 )); then
    run_suite Controls "$src"/*.swift
else
    echo "Skipping Controls (requires macOS 14+)"
fi
exit "$failed"
