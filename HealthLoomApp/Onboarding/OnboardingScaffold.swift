// OnboardingScaffold.swift
//
// The Yacht club design language (Theme.swift / architecture.md D12),
// applied to onboarding.
//
// **Why this file exists / documented gap:** WP-33's brief is scoped to the
// *Today view* ("WP-33 · Today view — Yacht club design"), and it delivered
// exactly that -- `Theme`, `TickScale`, and `TodayComponents` are used by
// `Today/` and nowhere else. Onboarding was built in WP-10 as deliberately
// plain SwiftUI ("Yacht club design lands in WP-33", WelcomeView.swift's own
// note), on the assumption WP-33 would reach it. It didn't, and no other
// work package in implementation-plan.md covers it, so the first thing a new
// user saw (system SF, `.largeTitle.bold()`, centered text, a stock blue
// `.borderedProminent` button) shared no vocabulary at all with the app
// behind it. This scaffold closes that gap for the onboarding flow; the
// Data/Activities/Settings tabs remain plain and are still uncovered.
//
// **Everything here is derived from the locked mockups, not invented.** The
// geometry and roles are lifted from `Design/healthloom-final-yachtclub.html`
// + `Design/HealthLoomTodayView-YachtClub.swift` as ported in
// `Today/TodayComponents.swift`: 22 pt horizontal gutters and a 12 pt top
// inset (`TodayView`), the rust-square + "healthloom" brand mark
// (`TodayHeader`), `Theme.gray` hairline rules under the header, uppercase
// 11 pt tracked section labels (`TODAY`/`COACH`), square `Theme.surface`
// panels (D16; WP-46 dropped the 4 pt radius) stroked in `Theme.border`
// (`InstrumentPanel`/`CoachPanel`), the
// 2 pt rust attention bar (`TodayMetricRowView`'s `isPriority`), and
// Helvetica via `Theme.font(_:_:relativeTo:)` so Dynamic Type still scales
// (D12 deviation (a)). Left alignment throughout matches the mockup, which
// is left-aligned everywhere and never centers body copy.
//
// **The one genuine extension:** the mockup is a dashboard and contains no
// primary call-to-action button. Onboarding derived one from the palette's
// own rules, and since WP-143 it is the app's: `ThemedPrimaryButton` and
// `ThemedSecondaryButton` (Shared/ThemedButtons.swift, which carries the
// derivation and the colour pairing). Identifiers are passed *in* and
// applied directly to the `Button`/content rather than to any wrapper, per
// the override gotcha documented in WelcomeView.swift and SyncTypeRow.swift.

import SwiftUI

// MARK: - Scaffold

/// The shared frame every onboarding screen sits in: brand mark, hairline
/// rule, optional step label, title, body copy, caller-supplied content, and
/// a bottom action area.
struct OnboardingScaffold<Content: View, Actions: View>: View {
    let step: OnboardingStepIndex?
    let symbol: String?
    let title: String
    let message: String
    /// Small print rendered under `message` (WP-38: the non-medical
    /// disclaimer on the welcome step). Optional so the other steps —
    /// consent sheets with their own legal copy — stay untouched.
    let footnote: String?
    /// Identifier applied to the footnote text (third-party F11): a
    /// parameter, not a literal, per this file's convention of taking
    /// identifiers from the call site (`ThemedPrimaryButton` does the
    /// same for its button).
    let footnoteAccessibilityIdentifier: String
    // Plain stored properties -- `@ViewBuilder` belongs on the `init`
    // parameters below (which build these), not on the storage itself.
    let content: Content
    let actions: Actions
    /// The gap between stacked action buttons (WP-118). Computed: a generic
    /// type can't hold a static stored property.
    static var actionSpacing: CGFloat { 12 }

    init(
        step: OnboardingStepIndex? = nil,
        symbol: String? = nil,
        title: String,
        message: String,
        footnote: String? = nil,
        footnoteAccessibilityIdentifier: String = "onboarding.footnote",
        @ViewBuilder content: () -> Content = { EmptyView() },
        @ViewBuilder actions: () -> Actions = { EmptyView() }
    ) {
        self.step = step
        self.symbol = symbol
        self.title = title
        self.message = message
        self.footnote = footnote
        self.footnoteAccessibilityIdentifier = footnoteAccessibilityIdentifier
        self.content = content()
        self.actions = actions()
    }

    var body: some View {
        // Third-party F1: a ScrollView, not a bare VStack. At AX3–AX5
        // with unbounded custom-font scaling, title + message + footnote
        // can exceed the screen and the old VStack (with its bottoming
        // Spacer) pushed the actions off-screen with no way to reach
        // them. Scrolling keeps every action reachable; type scaling
        // stays uncapped deliberately (a cap would trade a layout bug
        // for an accessibility one).
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
            OnboardingBrandMark()
                .padding(.top, 12)

            Rectangle().fill(Theme.gray).frame(height: 1)
                .padding(.top, 16)

            // Fixed gap, not a `Spacer`: the mockup reads strictly top-down
            // from the header rule (`TodayView` stacks greeting → rule →
            // hero → panels with fixed offsets and never vertically centers).
            // A flexible spacer here instead floated the whole block into the
            // middle of the screen, which is the one thing that still looked
            // un-Yacht-club after the palette and type were right.
            Color.clear.frame(height: 44)

            if let symbol {
                // Light-weight symbol in the single accent color -- matches
                // `HomeTabBar`'s `.system(size:weight:.light)` icon treatment
                // rather than the multicolor `.red`/`.green`/`.orange`
                // SF Symbols these screens used before, which belonged to no
                // palette in the app.
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(Theme.accent)
                    .padding(.bottom, 18)
                    .accessibilityHidden(true) // decorative; the title carries the meaning
            }

            if let step {
                Text(step.label)
                    .font(Theme.mono(Theme.Step.micro, .medium, relativeTo: .caption2)).tracking(0.8)
                    .foregroundStyle(Theme.secondary)
                    .padding(.bottom, 8)
                    .accessibilityLabel(step.accessibilityLabel)
            }

            Text(title)
                .font(Theme.font(Theme.Step.hero, .light, relativeTo: .largeTitle))
                .foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)

            Text(message)
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)

            if let footnote {
                Text(footnote)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 10)
                    .accessibilityIdentifier(footnoteAccessibilityIdentifier)
            }

            content

            Spacer(minLength: 20)

            // WP-118 (owner): a gap between stacked buttons -- the outer
            // stack is spacing 0, so a primary and a secondary button
            // (Welcome's Get Started / Privacy Policy, Connect Google's
            // Agree / Continue without Google) used to touch.
            VStack(spacing: Self.actionSpacing) {
                actions
            }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Inset.screenGutter)
        .padding(.bottom, 24)
        .background(Theme.canvas.ignoresSafeArea())
    }
}

/// `TodayHeader`'s brand mark, reused verbatim so the first screen of the app
/// and the Today view carry the identical mark.
struct OnboardingBrandMark: View {
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Theme.accent).frame(width: 6, height: 6)
            Text("healthloom")
                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .callout))
                .foregroundStyle(Theme.ink)
        }
        .accessibilityHidden(true) // decorative brand mark, as in TodayHeader
    }
}

/// Position in the linear welcome → HealthKit → Google → first-sync flow
/// (`OnboardingFlowView`). The two dead-end branches (HK-unavailable,
/// Workspace-unsupported) deliberately carry no step label -- they are not
/// steps on the path.
enum OnboardingStepIndex: Int {
    case welcome = 1
    case healthKit = 2
    case google = 3
    case firstSync = 4

    private static let total = 4

    var label: String { "STEP \(rawValue) OF \(Self.total)" }
    /// Spelled out so VoiceOver doesn't read the tracked uppercase form.
    var accessibilityLabel: String { "Step \(rawValue) of \(Self.total)" }
}

// MARK: - Panels

/// Error surface, in-palette. The Yacht club palette has no red -- rust is
/// its only functional color (Theme.swift) -- so errors reuse `CoachPanel`'s
/// exact accent-tint panel form with an uppercase label, rather than
/// importing a system `.red` that appears nowhere else in the design.
struct OnboardingErrorPanel: View {
    let message: String
    var accessibilityIdentifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SilkscreenText("Couldn't continue")
                .font(Theme.mono(Theme.Step.micro, .semibold, relativeTo: .caption2)).tracking(0.6)
                .foregroundStyle(Theme.accentDeep)
            Text(message)
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.ink)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Rectangle().fill(Theme.accentTint))
        .overlay(Rectangle().stroke(Theme.border))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}
