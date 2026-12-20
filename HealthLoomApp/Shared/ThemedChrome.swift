// ThemedChrome.swift
//
// The shared design language (Theme.swift / architecture.md D16, which
// supersedes D12) applied to every screen that isn't Today.
//
// **Why this file exists / documented gap:** WP-33's brief is scoped to the
// *Today view* ("WP-33 · Today view — Yacht club design", implementation-plan
// .md), and it delivered exactly that. Everything else -- the Data dashboard
// (WP-10/14), Activities (WP-12b), Settings (WP-17), Backfill (WP-15) and the
// Sync Log (WP-18) -- was built as stock SwiftUI `List` screens with system
// SF type, system grouped backgrounds, blue tint, green toggles and red error
// text, so switching tabs moved between two unrelated-looking apps. No work
// package in implementation-plan.md covers restyling them; `OnboardingScaffold
// .swift` closed the same gap for onboarding, and this file closes it for the
// rest.
//
// **Ported, not invented.** Geometry and roles come from the locked mockups
// (`Design/healthloom-final-yachtclub.html`, `Design/HealthLoomTodayView-
// YachtClub.swift`) as already interpreted by `Today/TodayComponents.swift`:
// 22 pt gutters and a 12 pt top inset, `Theme.gray` hairline under the
// header, uppercase tracked section labels (`TODAY`/`COACH`), square
// `Theme.surface` panels (D16 -- WP-46 dropped the Yacht club 4 pt radius)
// stroked in `Theme.border` with hairline
// `Theme.border` row separators (`InstrumentPanel`), the 2 pt rust attention
// bar for rows needing attention (`TodayMetricRowView`'s `isPriority`), the
// rust-tint callout panel (`CoachPanel`), 6 pt status dots (`TodayHeader`).
//
// WP-40 / D16 retypes all of it: sizes come from `Theme.Step`'s 1.25 ladder,
// language is set in Archivo (`Theme.font`) and instrument readings in IBM
// Plex Mono (`Theme.mono`), both still via `relativeTo:` so Dynamic Type
// scales (D12 deviation (a)). `ThemedIconButton` is the one piece that
// crosses into D16's control layer: it is glass.
//
// **Status colors.** The palette has no green/red/orange/purple -- rust is
// its only functional color (Theme.swift) -- so the system status colors
// these screens used are re-mapped rather than kept: OK/fresh -> a rust dot
// (as `TodayHeader` already does for sync freshness), idle/never -> a
// `Theme.gray` dot, and *error* -> the 2 pt rust bar plus `Theme.accentDeep`
// text, which is how the design already marks a row that wants attention.
// Badge strings are unchanged -- `DashboardUITests` asserts on their exact
// labels ("Not in Apple Health", "Clinical · excluded from AI").
//
// **Navigation chrome.** Tab roots hide the system navigation bar entirely
// and draw their own header, matching `TodayView` (which has never had one).
// Pushed screens keep the bar -- inline, transparent background, rust tint --
// so the system back button *and* the interactive swipe-back gesture keep
// working; hiding it there would have traded real navigation behavior for a
// few points of empty canvas. See `ThemedScreen.Chrome`.

import SwiftUI

// MARK: - Screen scaffold

/// Whether a screen is the root of a tab or has been pushed onto a
/// `NavigationStack` -- see this file's header for why they differ. Declared
/// at file scope, not nested in the generic `ThemedScreen`, so callers can
/// name it (`ScreenChrome`) without having to spell out generic arguments.
enum ScreenChrome {
    case tabRoot
    case pushed
}

struct ThemedScreen<Actions: View, Content: View>: View {
    let title: String
    var chrome: ScreenChrome = .tabRoot
    /// Set when the screen owns its scrolling (e.g. a `List`-free custom
    /// layout that must not double-scroll).
    var isScrollable = true
    /// How the header's actions line up with the title (`ThemedHeader`).
    var actionsAlignment: VerticalAlignment = .center
    /// Space below the content. A screen that floats its own bar over
    /// its content (the coach's input, WP-144) passes 0, so its scroll
    /// view reaches the tab bar's safe-area edge and scrolls beneath it.
    var bottomPadding: CGFloat = 24
    let actions: Actions
    let content: Content

    init(
        title: String,
        chrome: ScreenChrome = .tabRoot,
        isScrollable: Bool = true,
        actionsAlignment: VerticalAlignment = .center,
        bottomPadding: CGFloat = 24,
        @ViewBuilder actions: () -> Actions,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.chrome = chrome
        self.isScrollable = isScrollable
        self.actionsAlignment = actionsAlignment
        self.bottomPadding = bottomPadding
        self.actions = actions()
        self.content = content()
    }

    var body: some View {
        Group {
            if isScrollable {
                ScrollView { stack }
            } else {
                stack
            }
        }
        .clearsTabBar()
        .background(Theme.canvas.ignoresSafeArea())
        .modifier(ThemedNavigationChrome(chrome: chrome))
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThemedHeader(title: title, topPadding: chrome == .tabRoot ? 12 : 4, actionsAlignment: actionsAlignment) {
                actions
            }

            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Theme.Inset.screenGutter)
        .padding(.bottom, bottomPadding)
    }
}

/// The title + actions row and its `Theme.gray` hairline, on its own so
/// screens that can't be a `ThemedScreen` still get the identical header.
/// `TodayMetricsEditor` uses it directly: that sheet's body is a `List`
/// (its `EditMode` reorder handles are the whole point of the screen), which
/// must keep its own row insets rather than sit inside `ThemedScreen`'s
/// 22 pt gutter -- so it applies the gutter to this header alone.
///
/// Callers supply their own horizontal padding; this view adds none.
struct ThemedHeader<Actions: View>: View {
    let title: String
    var topPadding: CGFloat = 12
    /// `.center` by default (see below). A text-only action (the coach's
    /// model label) passes `.firstTextBaseline`: centered, a caption floats
    /// above the large title's baseline (WP-141).
    var actionsAlignment: VerticalAlignment = .center
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Centered by default, not `.firstTextBaseline` (WP-54): a symbol image
            // has a text baseline but a busy `ProgressView` doesn't, so on
            // a baseline row the Sync spinner hung from the title's baseline
            // -- the buttons dropped and the row grew ~23 pt mid-sync.
            // Centering also keeps the buttons level with the title.
            HStack(alignment: actionsAlignment) {
                Text(title)
                    .font(Theme.font(Theme.Step.hero, .light, relativeTo: .title))
                    .foregroundStyle(Theme.ink)
                    // A screen's or sheet's title, for VoiceOver's headings
                    // rotor (the system navigation title was one).
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                HStack(spacing: 18) { actions }
            }
            .padding(.top, topPadding)

            Rectangle().fill(Theme.gray).frame(height: 1)
                .padding(.top, 14)
        }
    }
}

/// Convenience for the majority of screens, which have no header actions.
/// A defaulted `actions:` parameter on the main `init` is rejected -- Swift
/// can't use a default expression to infer `Actions` when it is also
/// inferrable from the other parameters -- so this is a separate overload.
extension ThemedScreen where Actions == EmptyView {
    init(
        title: String,
        chrome: ScreenChrome = .tabRoot,
        isScrollable: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            chrome: chrome,
            isScrollable: isScrollable,
            actions: { EmptyView() },
            content: content
        )
    }
}

// MARK: - Floating tab bar clearance

extension EnvironmentValues {
    /// Height of the floating tab bar (`HomeView`) that the screen must keep
    /// clear at its bottom edge. The shell sets it on its `NavigationStack`,
    /// so every tab root and pushed screen inherits it; outside the shell
    /// (previews, tests) it is 0.
    ///
    /// Sheets inherit it too. Today's sheets don't read it (none is a
    /// `ThemedScreen`); one that becomes one should set it back to 0, since
    /// a sheet covers the bar instead of sitting under it.
    @Entry var tabBarClearance: CGFloat = 0
}

extension View {
    /// Reserves the floating tab bar's height as bottom safe area: a scroll
    /// view keeps scrolling beneath the bar but can bring its last row above
    /// it, and a fixed layout ends above it. `ThemedScreen` applies it, so
    /// only screens that don't use `ThemedScreen` call this directly.
    func clearsTabBar() -> some View {
        modifier(TabBarClearance())
    }
}

private struct TabBarClearance: ViewModifier {
    @Environment(\.tabBarClearance) private var clearance

    func body(content: Content) -> some View {
        content.safeAreaPadding(.bottom, clearance)
    }
}

/// Split out as a `ViewModifier` because `.toolbar(.hidden,...)` and the
/// inline/transparent-bar combination can't both live in one `if` branch of a
/// `some View` body without erasing the type.
private struct ThemedNavigationChrome: ViewModifier {
    let chrome: ScreenChrome

    func body(content: Content) -> some View {
        switch chrome {
        case .tabRoot:
            content.toolbar(.hidden, for: .navigationBar)
        case .pushed:
            content
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(.hidden, for: .navigationBar)
                .tint(Theme.accent)
        }
    }
}

// MARK: - Structure

/// `TodayView`'s uppercase tracked section label (its "Today" header),
/// shown uppercase and spoken as written (`SilkscreenText`).
struct ThemedSectionHeader: View {
    let title: String
    var topPadding: CGFloat = 22
    /// A line under the title saying how to read the section (WP-80:
    /// "Your Data" values are 7-day averages).
    var note: String? = nil
    var noteAccessibilityIdentifier = "section.note"

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SilkscreenText(title)
                .font(Theme.mono(Theme.Step.micro, .medium, relativeTo: .caption2)).tracking(0.8)
                .foregroundStyle(Theme.secondary)
            if let note {
                Text(note)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(noteAccessibilityIdentifier)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, topPadding)
        .padding(.bottom, 10)
    }
}

/// `InstrumentPanel`'s surface panel: square (D16's content layer), `Theme.border` stroke,
/// hairline-separated rows. Callers lay rows out in a `VStack(spacing: 0)`
/// and put `ThemedRowDivider()` between them.
struct ThemedPanel<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Rectangle().fill(Theme.surface))
            .overlay(Rectangle().stroke(Theme.border))
    }
}

struct ThemedRowDivider: View {
    var body: some View {
        Rectangle().fill(Theme.border).frame(height: 1)
    }
}

/// `CoachPanel`'s rust-tint callout, used for the informational blurbs these
/// screens previously rendered as plain secondary footnotes.
struct ThemedCallout: View {
    let title: String
    let message: String
    var accessibilityIdentifier: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SilkscreenText(title)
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
        .accessibilityIdentifier(accessibilityIdentifier ?? "")
    }
}

// MARK: - Row furniture

/// The 6 pt status dot `TodayHeader` uses for sync freshness, generalised.
/// There is deliberately no red/green here -- see this file's header.
struct ThemedStatusDot: View {
    enum Kind { case active, idle }

    let kind: Kind

    var body: some View {
        Circle()
            .fill(kind == .active ? Theme.accent : Theme.gray)
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }
}

/// Hairline-stroked pill. `.neutral` reads as quiet metadata; `.accent`
/// borrows `CoachPanel`'s rust tint for the clinical marker.
struct ThemedBadge: View {
    enum Style { case neutral, accent }

    let text: String
    var style: Style = .neutral
    var accessibilityIdentifier: String?

    var body: some View {
        // WP-46: the locked mockup's `.badge` -- an instrument reading, so
        // mono silkscreen (uppercase, tracked, micro step) in a square
        // hairline box; D16's content layer has no rounded corners.
        // `SilkscreenText` keeps the spoken label as written ("Not in Apple
        // Health"), which `DashboardUITests` asserts.
        SilkscreenText(text)
            .font(Theme.mono(Theme.Step.micro, .medium, relativeTo: .caption2))
            .tracking(0.9)
            .foregroundStyle(style == .accent ? Theme.accentDeep : Theme.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Rectangle().fill(style == .accent ? Theme.accentTint : Color.clear))
            .overlay(Rectangle().stroke(style == .accent ? Theme.accent : Theme.border))
            .accessibilityIdentifier(accessibilityIdentifier ?? "")
    }
}

/// Mono silkscreen text (D16.3's instrument labels): shown uppercase,
/// spoken as written. Not `.textCase(.uppercase)`, which also rewrites the
/// accessibility label -- WP-46 shipped that way first, and VoiceOver and
/// `DashboardUITests` got "NOT IN APPLE HEALTH" even with an explicit
/// label beside it. Uppercasing the display string ourselves keeps the
/// label untouched, and follows the view's locale (Turkish dotted i).
struct SilkscreenText: View {
    let text: String
    @Environment(\.locale) private var locale

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text.uppercased(with: locale))
            .accessibilityLabel(text)
    }
}

/// Error text in `Theme.accentDeep`. Rows that use this should also show the
/// 2 pt rust bar (`ThemedAttentionBar`) so the state is not carried by color
/// alone -- an accessibility requirement the previous red text didn't meet
/// either, and one WP-37's audit should confirm.
struct ThemedErrorText: View {
    let message: String
    var accessibilityIdentifier: String

    var body: some View {
        Text(message)
            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
            .foregroundStyle(Theme.accentDeep)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// `TodayMetricRowView`'s `isPriority` bar, as a reusable leading marker.
struct ThemedAttentionBar: View {
    var body: some View {
        Rectangle().fill(Theme.accent).frame(width: 2).frame(maxHeight: .infinity)
            .accessibilityHidden(true)
    }
}

/// Toolbar-style icon button for the themed headers (the design's tab bar
/// uses `.light`-weight symbols in ink; these match).
struct ThemedIconButton: View {
    let systemImage: String
    var accessibilityLabel: String
    var accessibilityIdentifier: String
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isBusy {
                    ProgressView().tint(Theme.ink)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(Theme.ink)
                }
            }
            // D16 control layer: header buttons are glass, so they lift off
            // the matte content instead of sitting in it. The glass circle
            // is 36pt; the 44pt frame around it is the WP-37 touch target,
            // which stays larger than the visible control on purpose.
            .frame(width: 36, height: 36)
            .glassEffect(.regular, in: .circle)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Panel row that pushes a destination: ink label, tertiary chevron.
struct ThemedNavRow<Destination: View>: View {
    let title: String
    var accessibilityIdentifier: String
    @ViewBuilder var destination: Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack {
                Text(title)
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .light))
                    .foregroundStyle(Theme.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// A row that opens a web page (WP-92), styled like `ThemedNavRow` with an
/// outbound arrow instead of a chevron, so it reads as leaving the app.
struct ThemedLinkRow: View {
    let title: String
    let destination: URL
    var accessibilityIdentifier: String

    var body: some View {
        Link(destination: destination) {
            HStack {
                Text(title)
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Theme.ink)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 12, weight: .light))
                    .foregroundStyle(Theme.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens in Safari")
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Toggle row on a panel. `.tint(Theme.accent)` replaces the system green.
struct ThemedToggleRow: View {
    let title: String
    var isBusy = false
    var accessibilityIdentifier: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 8) {
                Text(title)
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                    .foregroundStyle(Theme.ink)
                if isBusy {
                    ProgressView().controlSize(.mini).tint(Theme.accent)
                }
            }
        }
        .tint(Theme.accent)
        .padding(.horizontal, 16).padding(.vertical, 11)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Two-or-more option segmented control in the app's palette (WP-60). The
/// system segmented picker is UIKit-backed: it ignores the theme and the
/// snapshot renderer draws it as a placeholder. Selected segment: accent
/// tint with accent-deep text, the palette's verified pair for labels on
/// tint; the rest secondary on the panel. Each segment is a 44 pt button
/// that VoiceOver reads with the selected trait.
struct ThemedSegmentedControl<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var accessibilityIdentifier: String

    var body: some View {
        // Side by side when the segments fit; at the largest text sizes
        // they stack, full width, instead of running off the screen (WP-66:
        // "Apple Health | Keep both" outgrew a phone at AXXXL).
        ViewThatFits(in: .horizontal) {
            segments(in: AnyLayout(HStackLayout(spacing: 0)), fillWidth: false)
                .fixedSize()
            segments(in: AnyLayout(VStackLayout(alignment: .leading, spacing: 0)), fillWidth: true)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private func segments(in layout: AnyLayout, fillWidth: Bool) -> some View {
        layout {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    selection = option.value
                } label: {
                    Text(option.title)
                        .font(Theme.font(Theme.Step.caption, isSelected ? .semibold : .medium, relativeTo: .subheadline))
                        .foregroundStyle(isSelected ? Theme.accentDeep : Theme.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: fillWidth ? .infinity : nil, minHeight: 44, alignment: fillWidth ? .leading : .center)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? Theme.accentTint : Color.clear)
                                .padding(3)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

/// A settings row choosing one of a few options (WP-66): its title beside a
/// `ThemedSegmentedControl`, side by side when they fit and stacked at large
/// text sizes. The one shape for every either/or setting (Sleep source,
/// Workout source), so they can't drift apart.
struct ThemedSegmentedRow<Value: Hashable>: View {
    let title: String
    let options: [(value: Value, title: String)]
    @Binding var selection: Value
    var accessibilityIdentifier: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label
                Spacer(minLength: 8)
                control
            }
            // Leading, full width: stacked rows line up with the panel's
            // other rows instead of centring.
            VStack(alignment: .leading, spacing: 8) {
                label
                control
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
    }

    private var label: some View {
        Text(title)
            .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
            .foregroundStyle(Theme.ink)
    }

    private var control: some View {
        ThemedSegmentedControl(options: options, selection: $selection, accessibilityIdentifier: accessibilityIdentifier)
            .accessibilityLabel(title)
    }
}
