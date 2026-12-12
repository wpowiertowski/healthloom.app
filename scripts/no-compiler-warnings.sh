#!/bin/sh
# Fails if a build log holds any compiler or linker warning (AGENTS.md §1.2:
# a green suite with a warning in the log is red). Shared by `make test` and
# every CI build job, so the check is defined once.
#
# Why a log check on top of -warnings-as-errors: the flag does not promote
# every diagnostic. CI run 227 (main, 2fd618c, Xcode 27.0 27A266a) passed
# `-warnings-as-errors` to the HealthLoomUITests compile and still finished
# green with 24 Swift concurrency warnings ([#ActorIsolatedCall], XCTest's
# MainActor APIs called from nonisolated helpers). This catches whatever
# the flag lets through.
#
# Matches the compiler's `path:line:col: warning:` form and `ld: warning:`.
# Tool chatter such as appintentsmetadataprocessor's "Metadata extraction
# skipped" carries no source location and is not a compiler warning.
#
# The one exception is an exact dependency warning the owner waived for a
# pinned version (scripts/dependency-warning-waivers.txt, AGENTS.md §1.3):
# it is reported as waived, not failed, and a waiver whose package is no
# longer pinned at that version in project.yml fails the check as stale.
#
# Usage: scripts/no-compiler-warnings.sh <build-log>
set -eu
log="$1"
if [ ! -s "$log" ]; then
	echo "error: build log '$log' is missing or empty -- nothing to check." >&2
	exit 1
fi
root=$(cd "$(dirname "$0")/.." && pwd)
waivers="$root/scripts/dependency-warning-waivers.txt"
warnings=$(grep -E '^[^ ]+:[0-9]+:[0-9]+: warning:|^ld: warning:' "$log" | sort -u || true)
if [ -f "$waivers" ]; then
	while IFS='|' read -r pkg ver loc; do
		case "$pkg" in '' | '#'*) continue ;; esac
		# Valid only while project.yml pins `pkg` at exactly `ver`.
		if ! awk -v pkg="$pkg" -v ver="$ver" '
			$0 == "  " pkg ":" { inpkg = 1; next }
			inpkg && /^  [^ ]/ { inpkg = 0 }
			inpkg && $1 == "exactVersion:" && $2 == ver { found = 1 }
			END { exit !found }' "$root/project.yml"; then
			echo "error: stale waiver in scripts/dependency-warning-waivers.txt: $pkg is no longer pinned at $ver in project.yml. Re-check its warnings and update or remove the waiver." >&2
			exit 1
		fi
		# Drop the exact warning: a line ending in /<pkg>/<loc>.
		suffix="/$pkg/$loc"
		kept=$(printf '%s\n' "$warnings" | awk -v s="$suffix" '
			length($0) >= length(s) && substr($0, length($0) - length(s) + 1) == s { next }
			{ print }')
		if [ "$kept" != "$warnings" ]; then
			echo "note: waived dependency warning ($pkg $ver): $loc"
		fi
		warnings=$kept
	done <"$waivers"
fi
if [ -n "$warnings" ]; then
	count=$(printf '%s\n' "$warnings" | wc -l | tr -d ' ')
	echo "error: $count compiler warning(s) in the build log (AGENTS.md §1.2 -- warnings are errors):" >&2
	printf '%s\n' "$warnings" >&2
	exit 1
fi
echo "==> no compiler warnings in $log"
