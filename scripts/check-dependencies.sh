#!/bin/bash
# Fails when a package the app is built with has a known vulnerability
# (WP-180, CASA AL1): asks OSV (https://osv.dev), which carries GitHub's
# advisories for Swift packages, about every pin in Package.resolved.
#
#   scripts/check-dependencies.sh [Package.resolved]
#
# Fails as well when it can't tell: no pins, or no answer from OSV.

set -euo pipefail

resolved="${1:-$(dirname "$0")/../HealthLoom.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved}"

pins=$(jq -r '.pins[] | [(.location | sub("^https://"; "") | sub("\\.git$"; "")), (.state.version // "-"), .state.revision] | @tsv' "$resolved")
if [ -z "$pins" ]; then
    echo "error: no packages in $resolved" >&2
    exit 1
fi

found=0
while IFS=$'\t' read -r name version revision; do
    if [ "$version" = "-" ]; then
        query=$(jq -n --arg commit "$revision" '{commit: $commit}')
    else
        query=$(jq -n --arg name "$name" --arg version "$version" \
            '{version: $version, package: {ecosystem: "SwiftURL", name: $name}}')
    fi
    answer=$(curl -fsS --retry 3 --max-time 30 -d "$query" https://api.osv.dev/v1/query)
    advisories=$(jq -r '.vulns // [] | .[] | "  \(.id): \(.summary // "no summary")"' <<<"$answer")
    if [ -n "$advisories" ]; then
        echo "error: $name $version has known vulnerabilities:" >&2
        echo "$advisories" >&2
        found=1
    else
        echo "$name $version: none known"
    fi
done <<<"$pins"
exit "$found"
