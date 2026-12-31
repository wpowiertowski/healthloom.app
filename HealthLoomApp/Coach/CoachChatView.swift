// CoachChatView.swift
//
// WP-25 (implementation-plan.md): the Coach tab -- message list over the
// view model's turns, token streaming into a draft bubble, input disabled
// while responding, prewarm on appear, stop button, a typing indicator
// naming what the coach is doing (WP-78), and error/unavailable
// states from `AvailabilityGate`. Each assistant message with a linked
// snapshot carries a "What did the coach see?" expander (summary list here;
// full UI in WP-30). The trailing toolbar slot is WP-32's tier switcher
// (enabled tiers only; selection re-validated at dispatch).
//
// Render scoping (WP-25 review #5/#11): only the draft bubble reads
// `viewModel.draft`, only the list reads `viewModel.turns` -- a streamed
// token re-renders the bubble, not every row. Snapshot resolution happens
// in row expansion tasks, never during render.

import CoachKit
import CoreModel
import SwiftUI

struct CoachChatView: View {
    @State private var viewModel: CoachChatViewModel
    @FocusState private var inputFocused: Bool

    init(viewModel: CoachChatViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        // Tab-root scaffold shared with Dashboard/Settings (round-2
        // #12): the app header + tier slot come from the theme, and
        // `isScrollable: false` leaves scrolling to the transcript's
        // own ScrollView (a chat column must not double-scroll).
        // WP-141: the model label sits on the title's baseline (centered,
        // the caption floated above it). WP-144: no bottom padding -- the
        // transcript runs to the tab bar's safe-area edge and scrolls on
        // beneath it, as every other tab's content does; the input bar
        // floats over it (the `.safeAreaInset` on `CoachTurnList`).
        ThemedScreen(
            title: "Coach",
            isScrollable: false,
            actionsAlignment: .firstTextBaseline,
            bottomPadding: 0
        ) {
            // WP-32 tier switcher, WP-109 label: the slot names the
            // selected tier (the one a send goes to) and opens the menu;
            // the menu offers enabled tiers only — a tier that
            // cannot serve never appears, and `selectTier` re-validates
            // stale picks (blocked at dispatch, not just at the menu).
            Menu {
                if viewModel.enabledTiers.isEmpty {
                    Text("No tiers available")
                } else {
                    ForEach(viewModel.enabledTiers) { tier in
                        Button {
                            viewModel.selectTier(tier)
                        } label: {
                            if viewModel.selectedTier == tier {
                                Label(tier.displayName, systemImage: "checkmark")
                            } else {
                                Text(tier.displayName)
                            }
                        }
                        .accessibilityIdentifier("chat.tier.\(tier.rawValue)")
                    }
                }
            } label: {
                // WP-109: the tier that will answer, with a chevron when
                // there's another to pick.
                HStack(spacing: 4) {
                    Text(viewModel.tierSlotName)
                    if viewModel.enabledTiers.count > 1 {
                        Image(systemName: "chevron.down")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                }
                .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .caption))
                .foregroundStyle(Theme.secondary)
                // WP-37: 44pt target for the menu label (audit-small).
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Coach model: \(viewModel.tierSlotName)")
            .accessibilityValue(viewModel.enabledTiers.count > 1 ? "Available: \(viewModel.enabledTierNames)" : "")
            // Identifier on the Menu (not the label Text): labeling
            // both reports the id twice and every lookup goes
            // ambiguous. Its accessibility label names the selected
            // tier and its value lists the enabled ones (WP-109).
            .accessibilityIdentifier("chat.tierSlot")
        } content: {
            VStack(spacing: 0) {
                if viewModel.isBlockedByOnDeviceAvailability {
                    ThemedCallout(
                        title: "Coach unavailable",
                        message: [viewModel.availability.userMessage, viewModel.availability.fallbackSuggestion]
                            .filter { !$0.isEmpty }
                            .joined(separator: " "),
                        accessibilityIdentifier: "chat.unavailable"
                    )
                    .padding(.vertical)
                }
                if !viewModel.runGoalsText.isEmpty {
                    RunGoalsPanel(goals: viewModel.runGoalsText) { viewModel.clearRunGoals() }
                        .padding(.top, 12)
                        .padding(.bottom, 8)
                }
                if let suggestion = viewModel.runGoalsSuggestion {
                    RunGoalsSuggestionPanel(goals: suggestion) { viewModel.answerRunGoalsSuggestion(accepted: $0) }
                        .padding(.top, viewModel.runGoalsText.isEmpty ? 12 : 0)
                        .padding(.bottom, 8)
                }
                CoachTurnList(viewModel: viewModel)
                    // WP-144: the input bar floats over the transcript, as
                    // the tab bar does: a safe-area inset, so the
                    // transcript scrolls on beneath the glass and its last
                    // message still scrolls clear of it.
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        inputBar
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // `.contain` (not the default): the screen identifier must
            // NOT override the children's own identifiers (`chat.input`,
            // `chat.send`, ...) the UI tests query -- without this the
            // container collapses them all to `chat.screen`.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("chat.screen")
            .onAppear { viewModel.onAppear() }
            .onDisappear { viewModel.onDisappear() }
        }
    }

    /// The space between the input bar and the tab bar below it.
    private static let inputBarGap: CGFloat = 8
    /// The space above the input bar where a reply's scroll leaves the
    /// transcript's last row (WP-144); scrolled to the end by hand there is
    /// more (the list's padding and the draft slot's spacing on top). The
    /// conversation always ends clear of the floating bars, never under
    /// their edge. Part of the inset, so the scroll view's content insets
    /// include it. `CoachUITests.testLastMessageClearsFloatingBars` pins it.
    private static let transcriptClearance: CGFloat = 16
    /// Half the bar's 46 pt height at the default text size: a capsule
    /// there, a rounded rectangle at larger sizes.
    private static let inputBarCorner: CGFloat = 23

    /// WP-141: one glass field, the tab bar's width (its edges on the tab
    /// bar's, past the screen gutter), with the send or stop control as a
    /// round button inside it. One line: 44 pt plus 1 pt each side makes
    /// it a 46 pt capsule (23 pt corner), the circle 8 pt from every edge.
    private var inputBar: some View {
        HStack(spacing: 4) {
            TextField(
                viewModel.isBlockedByOnDeviceAvailability ? "Coach unavailable" : "Message the coach…",
                text: $viewModel.inputText
            )
            .textFieldStyle(.plain)
            .font(Theme.font(Theme.Step.body, .regular, relativeTo: .body))
            .foregroundStyle(Theme.ink)
            .tint(Theme.accent)
            // One line, centered on the 44 pt button beside it. Not
            // `axis: .vertical`: its text view stays one text line tall
            // whatever frame it is given, and fails the WP-37 hit-region
            // audit (`testUnavailableStateRenders`); the single-line field
            // passes.
            .frame(minHeight: 44)
            .focused($inputFocused)
            .disabled(!canSend)
            .accessibilityIdentifier("chat.input")
            if viewModel.isResponding {
                CoachInputButton(systemImage: "stop.fill", label: "Stop", isProminent: false) {
                    viewModel.stop()
                }
                .accessibilityIdentifier("chat.stop")
            } else {
                CoachInputButton(systemImage: "arrow.up", label: "Send", isProminent: true) {
                    // `send` reports whether the turn was queued; a `false`
                    // (failed save, became unavailable) keeps the typed text
                    // for resubmission (review #4).
                    if viewModel.send(viewModel.inputText) {
                        viewModel.inputText = ""
                    }
                }
                .disabled(!canSend || viewModel.inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("chat.send")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 1)
        .padding(.vertical, 1)
        // The glass around the field focuses it too (review F5): the 18 pt
        // leading inset and the edges are bar, not dead space. Behind the
        // field and the button, so their own taps come first.
        .background {
            Color.clear
                .contentShape(.rect(cornerRadius: Self.inputBarCorner))
                .onTapGesture {
                    // Not while the field is disabled (review R1): a
                    // focus kept from then would raise the keyboard on its
                    // own once the reply ends.
                    if canSend { inputFocused = true }
                }
        }
        // D16's control layer, as the tab bar: the real material, over the
        // transcript.
        .glassEffect(.regular, in: .rect(cornerRadius: Self.inputBarCorner))
        .padding(.horizontal, Theme.Inset.floatingBar - Theme.Inset.screenGutter)
        .padding(.top, Self.transcriptClearance)
        .padding(.bottom, Self.inputBarGap)
    }

    private var canSend: Bool {
        !viewModel.isBlockedByOnDeviceAvailability && !viewModel.isResponding
    }
}

/// The input bar's send or stop control (WP-141): a 30 pt circle inside
/// the bar, in a 44 pt touch target (WP-37). Send is the accent circle,
/// grayed while there's nothing to send; stop is quieter, in the ink color.
private struct CoachInputButton: View {
    let systemImage: String
    let label: String
    let isProminent: Bool
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    /// 30 pt: in the 44 pt tap target the circle sits 7 pt inside it, 8 pt
    /// from the field's edge, so it follows the field's 23 pt corner
    /// (23 - 8 = 15, the circle's radius).
    private static let diameter: CGFloat = 30

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.canvas)
                .frame(width: Self.diameter, height: Self.diameter)
                .background(Circle().fill(fill))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var fill: Color {
        guard isEnabled else { return Theme.gray }
        return isProminent ? Theme.accent : Theme.ink
    }
}

/// The scrollable transcript. Reads only `turns`, so streamed tokens never
/// re-evaluate it (review #11); the draft bubble, the footer and its
/// follower are siblings that read only what they show.
private struct CoachTurnList: View {
    let viewModel: CoachChatViewModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(viewModel.turns) { turn in
                        CoachTurnRow(turn: turn, viewModel: viewModel)
                            .id(turn.id)
                    }
                    CoachDraftSection(viewModel: viewModel, proxy: proxy)
                    CoachTranscriptFooter(viewModel: viewModel)
                }
                .padding()
            }
            // Outside the lazy stack, so it is built whether or not the
            // footer is (WP-144 review F2).
            .background { CoachFooterFollower(viewModel: viewModel, proxy: proxy) }
            .onChange(of: viewModel.turns.count) {
                if let last = viewModel.turns.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }
}

/// The error and the "Start fresh" offer, at the end of the transcript
/// (WP-144: no longer stacked over the floating input bar, where they'd sit
/// on bare transcript). Its own view, so the list above never observes
/// either (review #11). Nothing at all while both are absent: an empty
/// stack would still take the list's 12 pt spacing (review F4).
private struct CoachTranscriptFooter: View {
    let viewModel: CoachChatViewModel

    /// What `CoachFooterFollower` scrolls to.
    static let scrollID = "footer"

    var body: some View {
        if viewModel.errorMessage != nil || viewModel.startFreshTier != nil {
            VStack(alignment: .leading, spacing: 12) {
                rows
            }
            .id(Self.scrollID)
        }
    }

    @ViewBuilder
    private var rows: some View {
        if let errorMessage = viewModel.errorMessage {
            ThemedErrorText(message: errorMessage, accessibilityIdentifier: "chat.error")
        }
        // WP-86: offered when the conversation outgrew the serving
        // tier's window; the copy above (or the offer row) says
        // what it does.
        if let tier = viewModel.startFreshTier {
            Button {
                viewModel.startFresh()
            } label: {
                // Frame and shape inside the label: outside it, only
                // the text is hit-testable, not the full-width row.
                Text("Start fresh")
                    .font(Theme.font(Theme.Step.body, .medium, relativeTo: .body))
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(Theme.accent)
            .accessibilityHint("\(tier.displayName) forgets the earlier messages in this conversation.")
            .accessibilityIdentifier("chat.startFresh")
        }
    }
}

/// Brings the footer into view when an error or the "Start fresh" offer
/// appears, and when the tab reopens with one pending: before WP-144 both
/// sat above the input bar, always in view. Built outside the lazy stack
/// (an unbuilt footer would never see the change, review F2). The scroll
/// waits a main-actor turn: the turn they arrive with is appended in the
/// same update, and the list's own scroll to that turn would otherwise
/// leave them under the bar (review F1).
private struct CoachFooterFollower: View {
    let viewModel: CoachChatViewModel
    let proxy: ScrollViewProxy

    var body: some View {
        Color.clear
            .onChange(of: viewModel.errorMessage, initial: true) {
                if viewModel.errorMessage != nil { follow() }
            }
            .onChange(of: viewModel.startFreshTier, initial: true) {
                if viewModel.startFreshTier != nil { follow() }
            }
    }

    private func follow() {
        Task { @MainActor in
            proxy.scrollTo(CoachTranscriptFooter.scrollID, anchor: .bottom)
        }
    }
}

private struct CoachTurnRow: View {
    let turn: ChatTurn
    let viewModel: CoachChatViewModel

    var body: some View {
        let isUser = turn.role == "user"
        let alignment: HorizontalAlignment = isUser ? .trailing : .leading
        let frameAlignment: Alignment = isUser ? .trailing : .leading
        return VStack(alignment: alignment, spacing: 4) {
            Text(turn.content)
                .padding(10)
                .background(isUser ? Theme.accent : Theme.accentTint)
                .foregroundStyle(isUser ? .white : Theme.ink)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier(isUser ? "chat.message.user" : "chat.message.assistant")
            // WP-87: which tier (and model) answered, without opening the
            // expander -- WP-30's trace badge, moved out of it.
            if let caption = CoachChatViewModel.servedByCaption(for: turn) {
                Text(caption)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("chat.context.tier")
            }
            if !isUser, turn.contextSnapshotID != nil || turn.toolCalls?.isEmpty == false {
                CoachContextExpander(turn: turn, viewModel: viewModel)
                    // Identifier-carrying parent: `.contain` FIRST keeps the
                    // row identifier from collapsing its children's — the
                    // same framework corner `AIModelsView`'s header documents.
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("chat.context.\(turn.id)")
            }
        }
        .frame(maxWidth: .infinity, alignment: frameAlignment)
    }
}

/// The in-flight reply: the streaming text, and the typing indicator for
/// as long as the coach is responding (WP-78) -- named ("Thinking…",
/// "Reading workout 2…") until text arrives or while a tool runs, bare
/// dots under the text otherwise. Reads only the draft and activity
/// (review #11) and owns its own scroll-following, so the transcript
/// above never observes tokens.
private struct CoachDraftSection: View {
    let viewModel: CoachChatViewModel
    let proxy: ScrollViewProxy

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !viewModel.draft.isEmpty {
                Text(viewModel.draft)
                    .padding(10)
                    .background(Theme.accentTint)
                    .foregroundStyle(Theme.ink)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityIdentifier("chat.message.streaming")
            }
            if viewModel.isResponding {
                let named = viewModel.draft.isEmpty || !viewModel.toolActivity.isEmpty
                CoachActivityIndicator(label: named ? viewModel.activityLabel : nil)
            }
        }
        .id("draft")
        .onChange(of: viewModel.draft) {
            if !viewModel.draft.isEmpty {
                proxy.scrollTo("draft", anchor: .bottom)
            }
        }
        .onChange(of: viewModel.isResponding) {
            if viewModel.isResponding {
                proxy.scrollTo("draft", anchor: .bottom)
            }
        }
    }
}

/// Three dots pulsing in turn, with what the coach is doing beside them in
/// a reply bubble; bare dots when `label` is nil (the reply is already
/// streaming). Still under Reduce Motion.
struct CoachActivityIndicator: View {
    let label: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            CoachActivityBubble(label: label, lit: nil)
        } else {
            TimelineView(.periodic(from: .now, by: 0.4)) { context in
                CoachActivityBubble(label: label, lit: Int(context.date.timeIntervalSinceReferenceDate / 0.4) % 3)
            }
        }
    }
}

/// One frame of the indicator: `lit` is the dot at full strength (nil:
/// all even). VoiceOver reads the label, not the dots.
struct CoachActivityBubble: View {
    let label: String?
    let lit: Int?

    var body: some View {
        // Dots beside the label's first line, however it wraps.
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            CoachTypingDots(lit: lit)
            if let label {
                Text(label)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
            }
        }
        .padding(.horizontal, label == nil ? 4 : 10)
        .padding(.vertical, label == nil ? 2 : 10)
        .background(label == nil ? Color.clear : Theme.accentTint)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label ?? "The coach is still replying")
        .accessibilityIdentifier("chat.activity")
    }
}

/// The indicator's dots; `lit` is the one at full strength (nil: all even).
private struct CoachTypingDots: View {
    let lit: Int?
    @ScaledMetric(relativeTo: .caption) private var size: CGFloat = 6

    var body: some View {
        // Read here: the alignment closure is Sendable and can't touch the
        // view's main-actor state. Lifts the dots to the text's middle.
        let lift = size * 0.15
        HStack(spacing: size * 0.6) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Theme.secondary)
                    .frame(width: size, height: size)
                    .opacity(lit == nil || lit == index ? 1 : 0.35)
                    .animation(.easeInOut(duration: 0.3), value: lit)
            }
        }
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] + lift }
    }
}

/// Per-message "What did the coach see?" expander. Shown for a linked
/// context snapshot or saved tool calls (WP-107); the snapshot fetch + decode runs
/// in the expansion task, never during render (review #5). A linked
/// snapshot that no longer resolves (pruned) reports itself as such.
private struct CoachContextExpander: View {
    let turn: ChatTurn
    let viewModel: CoachChatViewModel

    @State private var isExpanded = false
    @State private var shared: [String]?

    var body: some View {
        DisclosureGroup("What did the coach see?", isExpanded: $isExpanded) {
            // WP-30's trace badge (D15.b — "…and where did it run?") lives
            // under the reply now, always visible (WP-87).
            VStack(alignment: .leading, spacing: 8) {
                if let shared {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(shared.count) fields shared")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        ForEach(shared, id: \.self) { field in
                            Text("• \(field)")
                                .font(.footnote)
                        }
                    }
                } else if turn.contextSnapshotID != nil {
                    Text("Context no longer stored.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                // WP-107: what the coach looked up while answering.
                if let toolCalls = turn.toolCalls, !toolCalls.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(CoachChatViewModel.toolCallsHeading(count: toolCalls.count))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        ForEach(Array(toolCalls.enumerated()), id: \.offset) { _, call in
                            Text("• \(call)")
                                .font(.footnote)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("chat.context.toolCalls")
                }
            }
        }
        .font(.footnote)
        .task(id: isExpanded) {
            if isExpanded {
                shared = viewModel.resolveSharedContext(for: turn)
            }
        }
    }
}
