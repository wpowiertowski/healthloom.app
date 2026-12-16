#!/bin/sh
# A fresh simulator for each local test run (WP-116), so state can't build up
# between runs. The pinned device kept everything earlier runs and tools left
# behind, and a simulator left booted crash-looped its PosterBoard for a day
# (2026-12-14), putting a crash dialog on the owner's screen each time.
#
#   scripts/test-simulator.sh create <pinned-udid> <owner-pid>
#       Prints the UDID of a new, booted simulator of the same model and
#       runtime as <pinned-udid> (scripts/pinned-simulator-udid.sh, so
#       snapshots still compare against the model they were recorded on), named
#       "HealthLoom test <owner-pid>" -- the run's own shell, which deletes it
#       when it exits. It first deletes leftovers whose owner no longer exists
#       (a killed run never reaches its cleanup); a live run's is left alone.
#   scripts/test-simulator.sh delete <udid>
#       Shuts the simulator down and deletes it.
#   scripts/test-simulator.sh crashes <udid> <since>
#       Lists crash reports from that simulator written after <since> (local
#       time, "YYYY-MM-DD HH:MM:SS"). A note only: it never fails the run.
#       The owner asked to keep an eye on simulator crashes after choosing
#       local runs over a test VM.
#
# `make test` and `make stress` use it. CI doesn't: each CI job runs in a
# throwaway VM already.
set -eu

prefix="HealthLoom test"

delete_device() {
	xcrun simctl shutdown "$1" </dev/null >/dev/null 2>&1 || true
	xcrun simctl delete "$1" </dev/null >/dev/null
}

case "${1:-}" in
create)
	pinned="${2:?usage: $0 create <pinned-udid> <owner-pid>}"
	owner="${3:?usage: $0 create <pinned-udid> <owner-pid>}"
	# Leftovers: "HealthLoom test <pid>" whose run is gone.
	xcrun simctl list devices | sed -n "s/^ *$prefix \([0-9][0-9]*\) (\([0-9A-F-]\{36\}\)).*/\1 \2/p" |
		while read -r pid udid; do
			if ! kill -0 "$pid" 2>/dev/null; then
				echo "==> deleting a leftover test simulator ($udid, run $pid)" >&2
				delete_device "$udid" || true
			fi
		done
	ids=$(xcrun simctl list devices -j | /usr/bin/python3 -c '
import json, sys
pinned = sys.argv[1]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    for device in devices:
        if device["udid"] == pinned:
            print(device["deviceTypeIdentifier"], runtime)
' "$pinned")
	if [ -z "$ids" ]; then
		echo "error: simulator $pinned not found" >&2
		exit 1
	fi
	set -- $ids
	udid=$(xcrun simctl create "$prefix $owner" "$1" "$2")
	# Until the run has the UDID (and its own EXIT trap), an interrupt here
	# would leave a booted simulator nobody owns -- the shape of the
	# 2026-12-14 crash loop. Delete it on the way out (WP-116 review F1).
	# PIPE too: if only the run's shell was killed (a SIGTERM to make alone
	# reaches the recipe shell, not this script), handing over the UDID
	# writes into a dead pipe (review F7).
	trap 'delete_device "$udid" || true; exit 1' INT TERM HUP PIPE
	echo "==> fresh test simulator: $udid ($1, $2); booting" >&2
	# Boot it and wait until it has finished booting, as CI's app job does.
	# A never-booted device is still setting itself up on its first boot,
	# and xcodebuild launching the test runner into that failed with
	# "Simulator device failed to launch app.healthloom" (SBMainWorkspace:
	# NotFound) before any test ran.
	if ! xcrun simctl bootstatus "$udid" -b >/dev/null; then
		echo "error: test simulator $udid didn't finish booting" >&2
		delete_device "$udid" || true
		exit 1
	fi
	# The run that asked is gone: nobody would delete this one.
	if ! kill -0 "$owner" 2>/dev/null; then
		delete_device "$udid" || true
		exit 1
	fi
	echo "$udid"
	trap - INT TERM HUP PIPE
	;;
delete)
	delete_device "${2:?usage: $0 delete <udid>}"
	;;
crashes)
	udid="${2:?usage: $0 crashes <udid> <since>}"
	since="${3:?usage: $0 crashes <udid> <since>}"
	reports=$(find "$HOME/Library/Logs/DiagnosticReports" -maxdepth 1 -name '*.ips' -newermt "$since" \
		-exec grep -l "com.apple.CoreSimulator.SimDevice.$udid" {} + 2>/dev/null || true)
	if [ -n "$reports" ]; then
		count=$(printf '%s\n' "$reports" | wc -l | tr -d ' ')
		echo "==> NOTE: the test simulator logged $count crash report(s) during this run:" >&2
		printf '%s\n' "$reports" | sed 's|.*/|  |' >&2
	fi
	;;
*)
	echo "usage: $0 create <pinned-udid> <owner-pid> | delete <udid> | crashes <udid> <since>" >&2
	exit 2
	;;
esac
