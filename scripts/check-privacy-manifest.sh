#!/bin/sh
# WP-92: fails if first-party code uses an Apple "required reason" API
# category that its app's PrivacyInfo.xcprivacy doesn't declare. App Store
# Connect rejects uploads that use these APIs undeclared (ITMS-91053), and
# nothing else would notice a new use until then. Each app has its own
# manifest, checked against the code that ships in it: the iPhone app's, and
# the watch app's (WP-155).
#
# Also fails if a manifest isn't well-formed XML (WP-171): plutil and Xcode
# accept two hyphens in a comment, App Store Connect likely doesn't
# (ITMS-91056). Neither app tracks, so neither may list tracking domains
# (Apple's TN3181).
#
# Each category lists the symbols that use it. The patterns are specific on
# purpose: CloudKit's `CKRecord.modificationDate` is not a file-timestamp
# API, so a bare `modificationDate` is not matched. When the manifest gains a
# category, give it the matching reason code there.
#
# Usage: scripts/check-privacy-manifest.sh   (from the repo root)
set -eu
command -v python3 >/dev/null || { echo "error: python3 is needed to parse the manifests" >&2; exit 1; }
missing=0
# check <manifest> <category> <pattern> <scope dir or file>...
check() {
	manifest="$1"; category="$2"; pattern="$3"; shift 3
	# grep rc: 0 = used, 1 = unused, 2+ = error.
	rc=0
	hits=$(grep -rlE "$pattern" --include='*.swift' "$@") || rc=$?
	[ "$rc" -le 1 ] || { echo "error: grep failed for $category (rc=$rc)" >&2; exit 1; }
	if [ -n "$hits" ] && ! grep -q "<string>$category</string>" "$manifest"; then
		echo "error: $category is used but not declared in $manifest:" >&2
		printf '  %s\n' $hits >&2
		missing=1
	fi
}
# check_app <manifest> <scope dir or file>...
check_app() {
	app_manifest="$1"; shift
	[ -s "$app_manifest" ] || { echo "error: $app_manifest is missing" >&2; exit 1; }
	python3 -I -c 'import sys, xml.parsers.expat as x; x.ParserCreate().Parse(open(sys.argv[1], "rb").read(), True)' "$app_manifest" ||
		{ echo "error: $app_manifest is not well-formed XML" >&2; exit 1; }
	grep -q '<key>NSPrivacyTracking</key>' "$app_manifest" || { echo "error: $app_manifest has no NSPrivacyTracking" >&2; exit 1; }
	! grep -q '<key>NSPrivacyTrackingDomains</key>' "$app_manifest" || { echo "error: $app_manifest lists tracking domains without tracking" >&2; exit 1; }
	for path in "$@"; do
		[ -e "$path" ] || { echo "error: scope path missing: $path" >&2; exit 1; }
	done
	check "$app_manifest" NSPrivacyAccessedAPICategoryUserDefaults 'UserDefaults|NSUserDefaults|AppStorage' "$@"
	check "$app_manifest" NSPrivacyAccessedAPICategoryFileTimestamp 'attributesOfItem|NSFileCreationDate|NSFileModificationDate|creationDateKey|contentModificationDateKey|contentAccessDateKey|getattrlist|fstatat|lstat\(|[^A-Za-z_.]stat\(' "$@"
	check "$app_manifest" NSPrivacyAccessedAPICategorySystemBootTime 'systemUptime|mach_absolute_time' "$@"
	check "$app_manifest" NSPrivacyAccessedAPICategoryDiskSpace 'volumeAvailableCapacity|NSFileSystemFreeSize|NSFileSystemSize|systemFreeSize|statfs|statvfs' "$@"
	check "$app_manifest" NSPrivacyAccessedAPICategoryActiveKeyboards 'activeInputModes' "$@"
}
check_app HealthLoomApp/PrivacyInfo.xcprivacy HealthLoomApp Packages/CoreModel/Sources Packages/Secrets/Sources Packages/GoogleHealthClient/Sources Packages/SyncKit/Sources Packages/CoachKit/Sources
# The watch app also compiles these two files of the iPhone app's (project.yml).
check_app HealthLoomWatch/PrivacyInfo.xcprivacy HealthLoomWatch Packages/WorkoutCore/Sources Packages/CoreModel/Sources HealthLoomApp/Today/Theme.swift HealthLoomApp/Shared/SilkscreenText.swift
[ "$missing" -eq 0 ] || exit 1
echo "==> every required-reason API category in use is declared in each app's well-formed privacy manifest"
