#!/bin/bash
# swift-test-packages.sh <log dir>   -- `swift test` every local package
# swift-test-packages.sh --list      -- print the package names
#
# The one list of local packages and the one way they are tested, shared by
# `make test`, `make clean` and CI (WP-111). Each package builds with
# warnings promoted (-warnings-as-errors), and its log goes through
# no-compiler-warnings.sh, because the flag doesn't promote every
# diagnostic (WP-83).
#
# Every package runs even after one fails, so a run reports them all; the
# script exits 1 if any failed. DEVELOPER_DIR, when set, picks the
# toolchain (make test passes Xcode 27's).

set -uo pipefail

PACKAGES=(CoreModel Secrets GoogleHealthClient SyncKit CoachKit WorkoutCore)

if [ "${1:-}" = --list ]; then
    printf '%s\n' "${PACKAGES[@]}"
    exit 0
fi
logs=${1:?usage: swift-test-packages.sh <log dir> | --list}
root=$(cd "$(dirname "$0")/.." && pwd)
mkdir -p "$logs"

failed=""
for pkg in "${PACKAGES[@]}"; do
    log="$logs/swift-test-$pkg.log"
    [ -n "${GITHUB_ACTIONS:-}" ] && echo "::group::swift test ($pkg)"
    echo "==> swift test ($pkg)"
    if (cd "$root/Packages/$pkg" && swift test -Xswiftc -warnings-as-errors) 2>&1 | tee "$log" \
       && "$root/scripts/no-compiler-warnings.sh" "$log"; then
        result="ok"
    else
        result="FAILED"
        failed="$failed $pkg"
    fi
    [ -n "${GITHUB_ACTIONS:-}" ] && echo "::endgroup::"
    echo "==> $result: $pkg"
    if [ "$result" = FAILED ] && [ -n "${GITHUB_ACTIONS:-}" ]; then
        echo "::error::swift test failed for $pkg (log: swift-test-$pkg.log)"
    fi
done

if [ -n "$failed" ]; then
    echo "==> swift test failed for:$failed"
    exit 1
fi
echo "==> swift test: all ${#PACKAGES[@]} packages passed"
