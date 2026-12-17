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
run_suite ToolCalls "$src/ToolCalls.swift"
run_suite Frame "$src"/{ToolCalls,Surface}.swift
run_suite Model "$src"/{ToolCalls,Surface,Ingress,Model}.swift
swiftc -swift-version 5 -target arm64-apple-macosx12.0 \
    -module-cache-path "$tmp/cache" -D MIMI_REALTIME -D MIMI_FRAME_TESTS \
    "$src"/{ToolCalls,Surface,Ingress,Model}.swift VisionBridge.swift -o "$tmp/bridge" || failed=1
run_suite Runtime "$src/TaskContext.swift" "$src/Runtime.swift" "$src/HighLoop.swift" ConcurrencyCases.swift PersistentCases.swift
run_suite Pipeline "$src"/{ToolCalls,Surface,Ingress,Model,Runtime,HighLoop,TaskContext}.swift
run_suite Voice "$src/Voice.swift"
run_suite KeyLease "$src/KeyLease.swift"
run_suite Ingress "$src"/{ToolCalls,Surface,Ingress}.swift
# Manual only: compile as shown in KeyLeaseTests.swift, then run "$d/test" --keychain-test.
# ControlsTests checks macOS 14 availability before initializing offscreen AppKit.
if (( $(sw_vers -productVersion | cut -d. -f1) >= 14 )); then
    run_suite Controls "$src"/*.swift
else
    echo "Skipping Controls (requires macOS 14+)"
fi
if [[ -n "${MIMI_DUAL_FIXTURES:-}" ]]; then
    swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 \
        -module-cache-path "$tmp/cache" -D MIMI_REALTIME -D MIMI_FRAME_TESTS \
        "$src"/{ToolCalls,Surface,Ingress,Model,Runtime,HighLoop,TaskContext,SpatialSolver,DualTarget}.swift \
        DualTargetTests.swift -o "$tmp/dual" && "$tmp/dual" "$MIMI_DUAL_FIXTURES" || failed=1
fi
exit "$failed"
