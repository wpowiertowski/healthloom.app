// PromptEditorView.swift
//
// WP-26 (implementation-plan.md): the coach prompt editor, reached from
// Settings. Edits the base prompt (live token estimate), saves to the
// append-only version history, resets to the shipped default, restores any
// history entry, diffs the working copy against the default, and previews
// the exact effective prompt -- the working copy plus the safety suffix,
// rendered in a locked section the editor cannot touch (D10).
//
// WP-98: laid out like Settings -- a section header over each full-width
// panel, rows padded 16 pt (`ThemedPanel` adds none), the editor on the
// panel surface in the theme's type, Save and Reset as buttons in the
// editor's footer, and the safety section locked inside the preview panel.

import CoachKit
import SwiftUI

struct PromptEditorView: View {
    @State private var viewModel: PromptEditorViewModel
    /// The editor's focus: the keyboard's Done ends it, so Save and Reset
    /// (under the keyboard while typing) can be reached.
    @FocusState private var isEditing: Bool

    init(viewModel: PromptEditorViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        ThemedScreen(title: "Coach Prompt", chrome: .pushed) {
            Text("Tune how the optional AI coach speaks. A safety section is always added after your prompt.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 18)
                .accessibilityIdentifier("prompt.blurb")

            editorSection
            previewSection
            diffSection
            historySection
        }
        // Dragging the page also puts the keyboard away.
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { isEditing = false }
                    .font(Theme.font(Theme.Step.body, .semibold, relativeTo: .body))
                    .foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("prompt.keyboardDone")
            }
        }
        .onAppear { viewModel.load() }
        .accessibilityIdentifier("prompt.screen")
    }

    // MARK: - Editor

    private var editorSection: some View {
        VStack(spacing: 0) {
            ThemedSectionHeader(title: "Your prompt")
            ThemedPanel {
                TextEditor(text: $viewModel.baseText)
                    .focused($isEditing)
                    .font(Theme.font(Theme.Step.body, .regular, relativeTo: .body))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 180)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .accessibilityIdentifier("prompt.editor")
                ThemedRowDivider()
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("~\(viewModel.estimatedTokens) tokens")
                            .font(Theme.font(Theme.Step.caption, .medium, relativeTo: .caption))
                            .foregroundStyle(Theme.secondary)
                            .accessibilityIdentifier("prompt.tokens")
                        Text("Spaces at either end are trimmed on save.")
                            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption2))
                            .foregroundStyle(Theme.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    footerButton("Reset", enabled: viewModel.canReset, prominent: false) {
                        viewModel.resetToDefault()
                    }
                    .accessibilityIdentifier("prompt.reset")
                    footerButton("Save", enabled: viewModel.hasUnsavedChanges, prominent: true) {
                        _ = viewModel.save()
                    }
                    .accessibilityIdentifier("prompt.save")
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                if let errorMessage = viewModel.errorMessage {
                    ThemedRowDivider()
                    ThemedErrorText(message: errorMessage, accessibilityIdentifier: "prompt.error")
                        .padding(.horizontal, 16).padding(.vertical, 12)
                }
                if let notice = viewModel.notice {
                    ThemedRowDivider()
                    Text(notice)
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .accessibilityIdentifier("prompt.notice")
                }
            }
        }
    }

    /// Save and Reset: text buttons at a 44 pt touch height, the accent
    /// colour for Save, dimmed while there is nothing to do.
    private func footerButton(
        _ title: String,
        enabled: Bool,
        prominent: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(Theme.font(Theme.Step.body, prominent ? .semibold : .medium, relativeTo: .subheadline))
                .foregroundStyle(enabled ? (prominent ? Theme.accent : Theme.ink) : Theme.gray)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    // MARK: - Preview

    private var previewSection: some View {
        VStack(spacing: 0) {
            ThemedSectionHeader(
                title: "What the coach receives",
                note: "Your prompt, then the safety section.",
                noteAccessibilityIdentifier: "prompt.preview.note"
            )
            ThemedPanel {
                Text(viewModel.previewBase)
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                    .foregroundStyle(Theme.ink)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .accessibilityIdentifier("prompt.preview")
                ThemedRowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        SilkscreenText("Safety section · always added")
                            .font(Theme.mono(Theme.Step.micro, .semibold, relativeTo: .caption2)).tracking(0.6)
                    } icon: {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(Theme.accentDeep)
                    .accessibilityAddTraits(.isHeader)
                    Text(SafetyLayer.text)
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                        .foregroundStyle(Theme.secondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("prompt.suffix")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Theme.accentTint)
                // `.contain`: the section identifier must not override the
                // suffix text's own identifier (same collapse as
                // `chat.screen` without it).
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("prompt.locked")
            }
        }
    }

    // MARK: - Diff

    private var diffSection: some View {
        // One diff access per render (#12): the empty-state check and the
        // row list derive from the same value, not two table builds.
        let diff = viewModel.diffVsDefault
        return VStack(spacing: 0) {
            ThemedSectionHeader(title: "Changes from the default")
            ThemedPanel {
                Group {
                    if diff.allSatisfy(\.isCommon) {
                        Text("None — this is the shipped prompt.")
                            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                            .foregroundStyle(Theme.secondary)
                            .accessibilityIdentifier("prompt.diff.clean")
                    } else {
                        // `.contain`: the group identifier must not override
                        // the rows the way a bare ForEach modifier would (#3).
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(diff.enumerated()), id: \.offset) { index, line in
                                diffRow(line)
                                    .accessibilityIdentifier("prompt.diff.row.\(index)")
                            }
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("prompt.diff")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 13)
            }
        }
    }

    private func diffRow(_ line: PromptEditorViewModel.DiffLine) -> some View {
        let (prefix, text, color): (String, String, Color) = switch line {
        case .common(let t): ("  ", t, Theme.secondary)
        case .added(let t): ("+ ", t, Theme.ink)
        case .removed(let t): ("− ", t, Theme.accentDeep)
        }
        return Text("\(prefix)\(text)")
            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
            .foregroundStyle(color)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - History

    private var historySection: some View {
        VStack(spacing: 0) {
            ThemedSectionHeader(title: "Version history")
            ThemedPanel {
                if viewModel.history.isEmpty {
                    Text("No edits yet — saves and resets appear here.")
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                        .foregroundStyle(Theme.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 13)
                        .accessibilityIdentifier("prompt.history.empty")
                } else {
                    ForEach(Array(viewModel.history.enumerated()), id: \.element.id) { index, snapshot in
                        if index > 0 { ThemedRowDivider() }
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(snapshot.body)
                                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                                    .foregroundStyle(Theme.ink)
                                    .lineLimit(2)
                                Text(snapshot.createdAt, format: .dateTime.day().month().hour().minute())
                                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption2))
                                    .foregroundStyle(Theme.tertiary)
                            }
                            Spacer(minLength: 8)
                            Button("Restore") { viewModel.restore(snapshot) }
                                .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                                .foregroundStyle(Theme.accent)
                                .buttonStyle(.plain)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                                .accessibilityIdentifier("prompt.restore.\(snapshot.id)")
                        }
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("prompt.history.\(snapshot.id)")
                    }
                }
            }
        }
    }
}
