#!/bin/bash
# Runs the app's and the spike's unit tests at the same time. Needs only the Command Line Tools.
#
# With the Command Line Tools alone, `swift test` sometimes leaves out the path of the Swift
# Testing macro plugin and fails with "plugin for module 'TestingMacros' not found", so the
# path is passed here. With Xcode the folder below doesn't exist and nothing is added.
set -uo pipefail
cd "$(dirname "$0")/.."

plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
flags=()
[ -d "$plugins" ] && flags=(-Xswiftc -plugin-path -Xswiftc "$plugins")

logs="$(mktemp -d)"
trap 'rm -rf "$logs"' EXIT
run() { swift test --package-path "$1" ${flags[@]+"${flags[@]}"} >"$logs/$1.log" 2>&1; }

run app & app=$!
run spike & spike=$!
status=0
for pair in "app $app" "spike $spike"; do
    set -- $pair
    if wait "$2"; then
        echo "$1: $(grep -E 'Test run with' "$logs/$1.log" | tail -1)"
    else
        status=1
        echo "$1: FAILED"
        grep -E 'error:|✘|recorded an issue' "$logs/$1.log" | head -30
    fi
done
exit $status
