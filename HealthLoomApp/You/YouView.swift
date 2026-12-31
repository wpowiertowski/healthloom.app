// YouView.swift
//
// WP-30 (implementation-plan.md): the You tab — knowledge transparency.
// Three sections over the persisted `KnowledgeProfile`, below WP-61's
// "About you" (goals, injuries and limits, activity preferences in the
// user's words; `AboutYouSection`):
//
//   - Profile: every field (display text, source, as-of) with its AI-context
//     toggle. Clinical fields carry a "Clinical" badge and start excluded
//     (D8); correction-pinned fields carry a "Your correction" badge.
//     WP-41: one row per fact (`ProfileFactsPanel`), not two halves. The per-row
//     "Use for AI replies" label is gone -- it was identical on every
//     row, so it carried no per-row information while reading as loud
//     as the fact itself; it is stated once under the section header and
//     survives for VoiceOver as the toggle's accessibility label.
//   - Correct: per-field Edit opens the correction sheet — the saved text
//     pins a user correction that beats re-derivation (see `KnowledgeStore`
//     `pinCorrection`), keeping the field's sharing posture.
//   - Forget: per-field exclusion IS the toggle above; this section holds
//     the two global actions — derived-insight reset and chat-history wipe
//     (both confirmed, both keep source data for re-derivation; the
//     full-data wipe is WP-35's flow).
//
// Accessibility contract the UI tests drive: `you.screen`, per-field
// `you.ai.<key>` toggles, `you.edit.<key>` buttons, `you.correct.*` sheet
// elements, `you.forget.*` buttons. (Field keys contain dots, e.g.
// `steps.dailyAverage` — matched verbatim, exactly as seeded.)

import CoachKit
import CoreModel
import SwiftUI

struct YouView: View {
    // Non-optional `@State` (the `CoachChatView` precedent): the parent
    // builds the VM from `AppEnvironment` (`HomeView` → `youViewModel()`)
    // — `State(initialValue:)` keeps the first instance across re-renders,
    // and a fresh tab visit builds a fresh view (no stale correction state).
    @State private var viewModel: YouViewModel
    /// Field key under correction (nil = no sheet). A key, not a Bool, so
    /// the sheet knows which field it edits.
    @State private var editingKey: String?
    @State private var correctionDraft = ""
    @State private var confirmReset = false
    @State private var confirmWipe = false
    /// About-you text being edited (WP-61); seeded from the saved entries.
    @State private var aboutYouDrafts: [AboutYouField: String] = [:]

    init(viewModel: YouViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    static let aiOffNote =
        "AI is off, so none of this is used. You can still erase your chats and insights below. Turn AI on in Settings, under AI Models."

    var body: some View {
        ThemedScreen(title: "You") {
            if !viewModel.isAIOn {
                Text(Self.aiOffNote)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                    .foregroundStyle(Theme.secondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 18)
                    .accessibilityIdentifier("you.aiOff")
            }
            AboutYouSection(drafts: $aboutYouDrafts, saved: viewModel.aboutYou) {
                viewModel.saveAboutYou(aboutYouDrafts)
                // Keep what was typed if the save failed.
                if viewModel.errorMessage == nil {
                    aboutYouDrafts = viewModel.aboutYou
                }
            }
            profileSection
            forgetSection
            if let notice = viewModel.notice {
                Text(notice)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 16)
                    .accessibilityIdentifier("you.notice")
            }
            if let error = viewModel.errorMessage {
                ThemedErrorText(message: error, accessibilityIdentifier: "you.error")
                    .padding(.horizontal, 16)
            }
        }
        .accessibilityIdentifier("you.screen")
        .task {
            viewModel.load()
            aboutYouDrafts = viewModel.aboutYou
        }
        .sheet(isPresented: Binding(
            get: { editingKey != nil },
            set: { if !$0 { editingKey = nil } }
        )) {
            correctionSheet
        }
        .confirmationDialog(
            "Reset derived insights?",
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button("Reset insights", role: .destructive) { viewModel.resetInsights() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Past insights are deleted. Your profile and chats stay.")
        }
        .confirmationDialog(
            "Erase chat history?",
            isPresented: $confirmWipe,
            titleVisibility: .visible
        ) {
            Button("Erase history", role: .destructive) { viewModel.wipeChatHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every message and its shared-context snapshot is deleted. Your profile and insights stay.")
        }
    }

    // MARK: - Profile

    @ViewBuilder
    private var profileSection: some View {
        ThemedSectionHeader(title: "What the coach knows")
        // Said once, instead of six times. This also says what the toggle
        // *does*, which the repeated control label never did.
        // Flush with the section header above it. `ThemedScreen` already
        // owns the 22pt gutter, so any extra horizontal padding here reads
        // as a stray indent against every header on the screen.
        Text("Switch a fact off to stop the coach using it in replies.")
            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
            .foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 10)
        if viewModel.fields.isEmpty, viewModel.keptWithoutData.isEmpty {
            ThemedPanel {
                Text(viewModel.isAIOn ? "Nothing here yet. Chat with the coach and your profile will appear." : "Nothing here.")
                    .font(Theme.font(Theme.Step.body, .regular, relativeTo: .body))
                    .foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .accessibilityIdentifier("you.empty")
            }
        } else {
            ProfileFactsPanel(
                fields: viewModel.fields, keptWithoutData: viewModel.keptWithoutData, setExcluded: viewModel.setExcluded
            ) { field in
                correctionDraft = field.displayText
                editingKey = field.key
            }
        }
    }

    // MARK: - Forget

    @ViewBuilder
    private var forgetSection: some View {
        ThemedSectionHeader(title: "Forget")
        ThemedPanel {
            VStack(alignment: .leading, spacing: 0) {
                ThemedActionRow(title: "Reset derived insights", accessibilityIdentifier: "you.forget.insights") {
                    confirmReset = true
                }
                ThemedRowDivider()
                // The only `.red` left in the app was here. The palette has
                // no red -- rust is its one functional colour (Theme.swift),
                // and ThemedChrome maps attention/error onto `accentDeep`.
                // The destructive signal is not lost: the confirmation
                // dialog's `role: .destructive` still renders system-red at
                // the moment the choice actually matters.
                ThemedActionRow(title: "Erase chat history", accessibilityIdentifier: "you.forget.chat") {
                    confirmWipe = true
                }
            }
        }
        Text("Excluding a field above stops future use immediately; past replies already sent can't be recalled.")
            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
            .foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
    }

    // MARK: - Correction sheet

    private var correctionSheet: some View {
        ThemedSheet(title: "Correct field", accessibilityIdentifier: "you.correct.sheet") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Your text replaces what the coach learned for this field. It wins over future re-derivation.")
                    .font(Theme.font(Theme.Step.body, .regular, relativeTo: .body))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Corrected text", text: $correctionDraft)
                    .themedField()
                    .accessibilityIdentifier("you.correct.field")
                if let error = viewModel.errorMessage {
                    ThemedErrorText(message: error, accessibilityIdentifier: "you.correct.error")
                }
            }
        } actions: {
            ThemedPrimaryButton(title: "Save correction", accessibilityIdentifier: "you.correct.save") {
                if let key = editingKey {
                    viewModel.pinCorrection(correctionDraft, forKey: key)
                    if viewModel.errorMessage == nil {
                        editingKey = nil
                    }
                }
            }
            ThemedSecondaryButton(title: "Cancel", accessibilityIdentifier: "you.correct.cancel") {
                editingKey = nil
            }
        }
    }
}

