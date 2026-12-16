.PHONY: xcode test stress clean prune-branches check-xcodegen

# Pinned generator (third-party F1): a bare `xcodegen generate` resolves
# whatever is on PATH (Homebrew's can move ahead of the pin), but the
# committed project and CI's drift job are pinned to XCODEGEN_VERSION — a
# version skew here produces bytes the drift gate rejects. Source of truth
# stays the ci.yml env block (single pin, no duplication). Every target
# that regenerates the project depends on this check, `test` included: the
# pre-commit hook runs `make test`, so an unchecked regeneration there
# would hand the commit a project the drift gate rejects after the next
# `brew upgrade`.
check-xcodegen:
	@pinned=$$(grep '^  XCODEGEN_VERSION:' .github/workflows/ci.yml | awk -F'"' '{print $$2}'); \
	actual=$$(xcodegen --version | awk '{print $$NF}'); \
	if [ "$$actual" != "$$pinned" ]; then \
		echo "error: xcodegen $$actual on PATH, pinned is $$pinned — install it (see ci.yml project-drift job)." >&2; \
		exit 1; \
	fi

xcode: check-xcodegen
	xcodegen generate
	open HealthLoom.xcodeproj

# /Applications/Xcode.app is Xcode 27.2, the version CI pins
# (XCODE_VERSION in .github/workflows/ci.yml).
# (Variable keeps its name so CI/local scripts referencing it survive.)
XCODE_BETA := /Applications/Xcode.app/Contents/Developer

# Build logs `make test` checks for warnings (scripts/no-compiler-warnings.sh).
TEST_LOGS := build/test-logs

test: check-xcodegen
	@test -d "$(XCODE_BETA)" || { \
		echo "error: $(XCODE_BETA) not found -- the app target needs the iOS 27 SDK from Xcode 27. Install Xcode 27." >&2; \
		exit 1; \
	}
	@mkdir -p "$(TEST_LOGS)"
	@DEVELOPER_DIR="$(XCODE_BETA)" scripts/swift-test-packages.sh "$(TEST_LOGS)"
	xcodegen generate
	@set -o pipefail; pinned=$$(DEVELOPER_DIR="$(XCODE_BETA)" scripts/pinned-simulator-udid.sh) || exit 1; \
	since=$$(date '+%Y-%m-%d %H:%M:%S'); \
	udid=$$(DEVELOPER_DIR="$(XCODE_BETA)" scripts/test-simulator.sh create "$$pinned" $$$$) || exit 1; \
	trap 'DEVELOPER_DIR="$(XCODE_BETA)" scripts/test-simulator.sh crashes "$$udid" "$$since"; DEVELOPER_DIR="$(XCODE_BETA)" scripts/test-simulator.sh delete "$$udid"' EXIT; \
	echo "==> xcodebuild build test (destination iOS Simulator $$udid)"; \
	DEVELOPER_DIR="$(XCODE_BETA)" xcodebuild build test \
		-project HealthLoom.xcodeproj \
		-scheme HealthLoom \
		-destination "platform=iOS Simulator,id=$$udid" \
		SWIFT_TREAT_WARNINGS_AS_ERRORS=YES \
		GCC_TREAT_WARNINGS_AS_ERRORS=YES \
		SWIFT_SUPPRESS_WARNINGS=NO \
		2>&1 | tee "$(TEST_LOGS)/xcodebuild.log" || exit 1; \
	scripts/no-compiler-warnings.sh "$(TEST_LOGS)/xcodebuild.log"
	# WP-116: each run gets a fresh, booted simulator of the pinned model
	# (scripts/test-simulator.sh), deleted on exit or interrupt -- a killed
	# run's (kill -9) is deleted by the next run's `create` -- and the run
	# ends by listing any crash reports that simulator logged.
	# NOTE (owner directive: strict warnings-as-errors everywhere, no
	# carve-outs): the flags above apply command-line-wide — first-party
	# targets, local packages in the xcodebuild graph, and any SPM target.
	# Per-target project.yml settings additionally cover Xcode-GUI builds
	# (no command line), and per-package `swift test -Xswiftc
	# -warnings-as-errors` covers the macOS host. The flags don't promote
	# every diagnostic (WP-83: 24 UI-test concurrency warnings passed CI with
	# them set), so each build's log goes through
	# scripts/no-compiler-warnings.sh, as in CI. An incremental build only
	# re-reports warnings for files it recompiles; CI's clean build sees all.
	# The one remote package (ClaudeForFoundationModels, WP-85) is held to
	# the same bar: Xcode's SwiftPM integration builds remote packages with
	# `-suppress-warnings`, which would hide their warnings and conflicts
	# with `-warnings-as-errors`; `SWIFT_SUPPRESS_WARNINGS=NO` overrides it,
	# so upstream warnings surface, promote and fail like ours (AGENTS.md
	# §1.3: fixed at the source, never suppressed) -- save the exact ones
	# the owner waived for a pinned version with no fixed release
	# (scripts/dependency-warning-waivers.txt). Any other remote package
	# must build warning-free under this SDK before it lands (WP-33 kept
	# swift-snapshot-testing out for exactly this).

# WP-69: the sync stress UI test (SyncStressUITests) -- on demand only, it
# skips in `make test` and CI. Reproduces a sync's load while switching tabs
# and fails if Today stops responding. Same pinned model as `test`, on a
# fresh simulator of its own (WP-116).
stress: check-xcodegen
	@pinned=$$(DEVELOPER_DIR="$(XCODE_BETA)" scripts/pinned-simulator-udid.sh) || exit 1; \
	since=$$(date '+%Y-%m-%d %H:%M:%S'); \
	udid=$$(DEVELOPER_DIR="$(XCODE_BETA)" scripts/test-simulator.sh create "$$pinned" $$$$) || exit 1; \
	trap 'DEVELOPER_DIR="$(XCODE_BETA)" scripts/test-simulator.sh crashes "$$udid" "$$since"; DEVELOPER_DIR="$(XCODE_BETA)" scripts/test-simulator.sh delete "$$udid"' EXIT; \
	TEST_RUNNER_HL_RUN_STRESS=1 DEVELOPER_DIR="$(XCODE_BETA)" xcodebuild build test \
		-project HealthLoom.xcodeproj \
		-scheme HealthLoom \
		-destination "platform=iOS Simulator,id=$$udid" \
		-only-testing:HealthLoomUITests/SyncStressUITests \
		SWIFT_TREAT_WARNINGS_AS_ERRORS=YES \
		GCC_TREAT_WARNINGS_AS_ERRORS=YES \
		SWIFT_SUPPRESS_WARNINGS=NO

# NOTE: clean must NOT delete HealthLoom.xcodeproj — it is tracked since
# the Xcode Cloud repo-prep (cloud builds compile the committed project).
# Regenerating is `make xcode` (pinned xcodegen via project-drift CI).
clean:
	rm -rf ~/Library/Developer/Xcode/DerivedData/HealthLoom-*
	rm -rf "$(TEST_LOGS)"
	@for pkg in $$(scripts/swift-test-packages.sh --list); do \
		(cd Packages/$$pkg && swift package clean); \
	done
	# Your own booted dev simulator: test runs (WP-116) use throwaway
	# devices that their run deletes.
	xcrun simctl uninstall booted app.healthloom 2>/dev/null || true

prune-branches:
	@git fetch --prune origin
	@current=$$(git branch --show-current); \
	merged=$$(gh pr list --state merged --limit 200 --json headRefName --jq '.[].headRefName' | sort -u); \
	deleted=0; \
	for branch in $$(git for-each-ref --format='%(refname:short)' refs/heads/); do \
		case "$$branch" in main|master) continue ;; esac; \
		if [ "$$branch" = "$$current" ]; then continue; fi; \
		if printf '%s\n' "$$merged" | grep -qx "$$branch"; then \
			git branch -D "$$branch"; \
			deleted=$$((deleted + 1)); \
		fi; \
	done; \
	echo "Pruned $$deleted merged branch(es)."
