// ThemedButtons.swift
//
// The app's buttons and its sheet frame, in one place (WP-143). Before
// this, a call to action came in three looks: onboarding's solid rust bar,
// Wipe's and the Data tab's copies of it (white label, other paddings),
// and the system's rust capsule (`.borderedProminent`) with a bare text
// "Cancel" in every sheet. Each kind now has one definition:
//
// - `ThemedPrimaryButton`: the one action a screen or sheet is for. Solid
//   rust, full width, the canvas colour for its label.
// - `ThemedSecondaryButton`: the way out beside it (Not now, Cancel, Skip).
//   The panel's surface and hairline, ink label, the same size.
// - `ThemedActionRow`: an action that is a row of a panel (Reset, Erase,
//   Retry, Check). `accentDeep` label, the panel's row insets.
// - `ThemedSheet`: a sheet in the app's own chrome -- the themed header,
//   scrolling content, and its buttons kept at the bottom.
//
// Both bars have the panels' corners (`FittedCorners.box`, WP-163, owner;
// square before that). Glass stays on the control layer: the tab bar, the
// header buttons and the coach's input.
//
// The primary label's colour pairing was derived for onboarding: rust is
// "the one functional color" (Theme.swift), so the fill is `Theme.accent`
// and the label `Theme.canvas`, near-white (#F2F0EF) on deep rust
// (#733E24) in light and near-black (#201D1A) on lightened rust (#C98A63)
// in dark, so neither palette needs a special case. White on the dark
// palette's lightened rust (Wipe's old label) was not one of the audited
// pairs.
//
// Buttons are `.buttonStyle(.plain)` with their own label views; the two
// bars pin their accessibility traits (see `ThemedPrimaryButton`), and
// `ThemedActionRow`'s plain label keeps the button's own. Identifiers
// are passed in and applied to the button itself, never to a wrapper (the
// override gotcha documented in WelcomeView.swift and SyncTypeRow.swift).

import SwiftUI

// MARK: - Bars

/// The vertical padding inside both bars, so a primary and a secondary
/// stacked together are the same height.
private let barVerticalPadding: CGFloat = 15

/// Stacked bars, wherever they stand together.
enum ThemedButtonStack {
    /// The gap between a primary and a secondary (WP-118: onboarding's
    /// touched; WP-143: the sheets use the same gap).
    static let spacing: CGFloat = 12
}

/// Solid-rust primary action, full width. While `isLoading` it shows a
/// spinner and disables itself, so a caller can't leave a second request
/// one tap away; VoiceOver hears "In progress".
struct ThemedPrimaryButton: View {
    let title: String
    var isLoading = false
    var accessibilityIdentifier: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    /// Enabled by the caller and not mid-request.
    private var isActive: Bool { isEnabled && !isLoading }

    var body: some View {
        Button(action: action) {
            ZStack {
                // The label stays in place (hidden) behind the spinner so the
                // button never changes height mid-request -- the previous
                // screens swapped `Text` for `ProgressView` and visibly
                // resized.
                Text(title)
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .callout))
                    .multilineTextAlignment(.center)
                    .opacity(isLoading ? 0 : 1)
                if isLoading {
                    // Tinted `ink`, not `canvas`: while a request is in
                    // flight the button is also `.disabled`, so it is filled
                    // `Theme.gray` -- a canvas-colored spinner on that fill
                    // was very nearly invisible.
                    ProgressView()
                        .tint(Theme.ink)
                }
            }
            .foregroundStyle(isActive ? Theme.canvas : Theme.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, barVerticalPadding)
            .background(isActive ? Theme.accent : Theme.gray, in: FittedCorners.box)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        // `.isButton` is explicit, not decorative. `OnboardingUITests` finds
        // this control with a *typed* `app.buttons[...]` query, and swapping
        // `.borderedProminent` for `.plain` with a custom `ZStack` label was
        // enough for the iOS 27 accessibility bridge to stop reporting it as
        // a button element -- the test failed with "Welcome screen never
        // appeared" until these traits were pinned down. Collapsing the label
        // into one element also keeps the hidden `Text` behind the spinner
        // from being surfaced separately.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(isLoading ? Text("In progress") : Text(""))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

/// Quiet secondary action: the panel's surface and hairline, ink label,
/// the primary's size.
struct ThemedSecondaryButton: View {
    let title: String
    var accessibilityIdentifier: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .callout))
                .multilineTextAlignment(.center)
                .foregroundStyle(isEnabled ? Theme.ink : Theme.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, barVerticalPadding)
                .themedBox(fill: Theme.surface)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Same explicit traits as `ThemedPrimaryButton` -- see its note.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

// MARK: - Panel rows

/// An action on a row of a `ThemedPanel`: `accentDeep` label at the
/// panel's row insets, with a spinner on the trailing edge while busy.
/// Navigation rows stay `ThemedNavRow` (ink label, chevron), so the two
/// read apart.
struct ThemedActionRow: View {
    let title: String
    var isBusy = false
    var accessibilityIdentifier: String
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                    .foregroundStyle(isEnabled ? Theme.accentDeep : Theme.secondary)
                Spacer(minLength: 8)
                if isBusy {
                    ProgressView().controlSize(.mini).tint(Theme.accent)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 13)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }
}

// MARK: - Sheets

/// A sheet in the app's chrome: the themed header (the title wraps rather
/// than truncating, which an inline navigation title did), content that
/// scrolls, and the actions -- a `ThemedPrimaryButton` over a
/// `ThemedSecondaryButton`.
///
/// The actions are kept at the bottom on the canvas (`.pinned`) unless the
/// text is an accessibility size: there pinned bars would take a large
/// part of the screen from the content, so they follow it in the scroll,
/// as onboarding's always do (third-party F1). A sheet whose action must
/// come after the text it agrees to passes `.afterContent` (the Google
/// disclosure, as on onboarding's Connect Google step).
struct ThemedSheet<Content: View, Actions: View>: View {
    enum ActionsPlacement {
        case pinned
        case afterContent
    }

    let title: String
    /// The sheet's container identifier; its children keep their own.
    var accessibilityIdentifier: String
    var actionsPlacement: ActionsPlacement = .pinned
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var pinsActions: Bool {
        actionsPlacement == .pinned && !dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        // The buttons stand below the scroll view, not over it, so its edge
        // is where a panel is cut off and can close (WP-163).
        VStack(spacing: 0) {
            scrollingContent
            if pinsActions {
                actionStack
                    .padding(.horizontal, Theme.Inset.screenGutter)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
            }
        }
        .background(Theme.canvas.ignoresSafeArea())
        .presentationBackground(Theme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityIdentifier)
    }

    private var scrollingContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ThemedHeader(title: title, topPadding: 24) { EmptyView() }
                content
                    .padding(.top, 20)
                if !pinsActions {
                    actionStack
                        .padding(.top, 24)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.Inset.screenGutter)
            .padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .environment(\.closesPanelsAtScrollEdge, pinsActions)
    }

    private var actionStack: some View {
        VStack(spacing: ThemedButtonStack.spacing) { actions }
    }
}

/// One fact on a consent or disclosure panel: a tracked uppercase label
/// (the section headers' type) over the text.
struct ThemedFactRow<Value: View>: View {
    let label: String
    @ViewBuilder var value: Value

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SilkscreenText(label)
                .font(Theme.mono(Theme.Step.micro, .medium, relativeTo: .caption2)).tracking(0.8)
                .foregroundStyle(Theme.secondary)
            value
                .font(Theme.font(Theme.Step.body, .regular, relativeTo: .callout))
                .foregroundStyle(Theme.ink)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 13)
    }
}

extension ThemedFactRow where Value == Text {
    init(label: String, text: String) {
        self.label = label
        self.value = Text(text)
    }
}

/// A text field on the panel's surface and hairline, for the sheets' one
/// field (an API key, a correction). The whole box focuses the field: the
/// text view is only the inner, unpadded part, and a tap in the padding
/// would otherwise do nothing (the coach input's WP-141 F5 again; the You
/// tab's correction test taps the field's trailing edge).
struct ThemedFieldBackground: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .focused($isFocused)
            .font(Theme.font(Theme.Step.body, .regular, relativeTo: .body))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            // Behind the field, so a tap on its text view stays the text
            // view's (a background is hit-tested after the foreground).
            .background {
                FittedCorners.box.fill(Theme.surface)
                    .contentShape(Rectangle())
                    .onTapGesture { isFocused = true }
            }
            .overlay(FittedCorners.box.stroke(Theme.border).allowsHitTesting(false))
    }
}

extension View {
    func themedField() -> some View { modifier(ThemedFieldBackground()) }
}
