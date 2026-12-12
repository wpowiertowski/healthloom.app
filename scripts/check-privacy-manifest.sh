#!/bin/sh
# WP-92: fails if first-party code uses an Apple "required reason" API
# category that HealthLoomApp/PrivacyInfo.xcprivacy doesn't declare. App
# Store Connect rejects uploads that use these APIs undeclared (ITMS-91053),
# and nothing else would notice a new use until then.
#
# Each category lists the symbols that use it. The patterns are specific on
# purpose: CloudKit's `CKRecord.modificationDate` is not a file-timestamp
# API, so a bare `modificationDate` is not matched. When the manifest gains a
# category, give it the matching reason code there.
#
# Usage: scripts/check-privacy-manifest.sh   (from the repo root)
set -eu
manifest="HealthLoomApp/PrivacyInfo.xcprivacy"
[ -s "$manifest" ] || { echo "error: $manifest is missing" >&2; exit 1; }
grep -q '<key>NSPrivacyTracking</key>' "$manifest" || { echo "error: $manifest has no NSPrivacyTracking" >&2; exit 1; }

scope="HealthLoomApp Packages/CoreModel/Sources Packages/Secrets/Sources Packages/GoogleHealthClient/Sources Packages/SyncKit/Sources Packages/CoachKit/Sources"
for dir in $scope; do
	[ -d "$dir" ] || { echo "error: scope dir missing: $dir" >&2; exit 1; }
done

missing=0
check() {
	category="$1"; pattern="$2"
	# grep rc: 0 = used, 1 = unused, 2+ = error.
	rc=0
	hits=$(grep -rlE "$pattern" --include='*.swift' $scope) || rc=$?
	[ "$rc" -le 1 ] || { echo "error: grep failed for $category (rc=$rc)" >&2; exit 1; }
	if [ -n "$hits" ] && ! grep -q "<string>$category</string>" "$manifest"; then
		echo "error: $category is used but not declared in $manifest:" >&2
		printf '  %s\n' $hits >&2
		missing=1
	fi
}
check NSPrivacyAccessedAPICategoryUserDefaults 'UserDefaults|NSUserDefaults'
check NSPrivacyAccessedAPICategoryFileTimestamp 'attributesOfItem|NSFileCreationDate|NSFileModificationDate|creationDateKey|contentModificationDateKey|contentAccessDateKey|getattrlist|fstatat|lstat\(|[^A-Za-z_.]stat\('
check NSPrivacyAccessedAPICategorySystemBootTime 'systemUptime|mach_absolute_time'
check NSPrivacyAccessedAPICategoryDiskSpace 'volumeAvailableCapacity|NSFileSystemFreeSize|NSFileSystemSize|systemFreeSize|statfs|statvfs'
check NSPrivacyAccessedAPICategoryActiveKeyboards 'activeInputModes'
[ "$missing" -eq 0 ] || exit 1
echo "==> every required-reason API category in use is declared in $manifest"
