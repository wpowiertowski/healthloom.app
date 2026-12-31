// AIModelsView.swift
//
// WP-29 (implementation-plan.md): Settings → AI Models. One section per
// `ModelTier` (all four rows render always -- non-live rows render their
// "Ships in a later update." status, so the screen documents the ladder,
// not just today's rung): display name, status line from
// `catalog.availability(for:)`, the row toggle, and per-tier extras --
// consent state + withdraw for consented off-device tiers, SecureField key
// entry + delete for key-gated tiers, quota line for PCC, model picker for
// keyed tiers.
//
// One `.sheet(item:)` on a single `AIModelsSheet` enum (never sibling
// same-typed sheets -- they conflict and neither presents). Sheets carry
// the WP-29 accessibility contract the UI tests drive:
// `aimodels.consent.*` (accept/decline), `aimodels.key.*` (field/save/
// cancel/error). The consent sheet renders `TierConsentCopy` verbatim
// (destination, data-leaves, privacy, forget-forward).
//
// Accessibility grouping (the `chat.screen` precedent): every element
// carrying an identifier that also parents identified children gets
// `.accessibilityElement(children: .contain)` FIRST -- without it the
// parent's identifier collapses the children's (every control in a row
// reported the row's identifier, and the sheets hid their copy/buttons).

import CoachKit
import SwiftUI

struct AIModelsView: View {
    // Non-optional `@State` (the `CoachChatView` precedent): the sheet
    // binding must observe the view model's mutations, and the factory
    // needs `AppEnvironment`, so the parent builds it --
    // `State(initialValue:)` keeps the first instance across re-renders,
    // and a fresh push builds a fresh view (no stale key drafts).
    @State private var viewModel: AIModelsViewModel

    init(viewModel: AIModelsViewModel) {
        _viewModel = State(initialValue: viewModel)
    }

    var body: some View {
        ThemedScreen(title: "AI Models", chrome: .pushed) {
            mainSwitch
            if viewModel.isAIOn { rows(viewModel: viewModel) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aimodels.screen")
        .task {
            await viewModel.refresh()
        }
        .sheet(item: Binding(
            get: { viewModel.sheet },
            set: {
                if $0 == nil {
                    viewModel.dismissSheet()
                } else {
                    viewModel.sheet = $0
                }
            }
        )) { sheet in
            switch sheet {
            case .consent(let tier): consentSheet(for: tier)
            case .keyEntry(let tier): keySheet(for: tier)
            }
        }
    }

    static let onNote = "The coach, morning insights, and the profile the coach builds from your health data."
    static let offNote = "AI is off: nothing runs on your iPhone or in the cloud. Your conversations, keys and choices are kept."

    @ViewBuilder
    private var mainSwitch: some View {
        ThemedPanel {
            ThemedToggleRow(
                title: "Use AI", accessibilityIdentifier: "aimodels.main",
                isOn: Binding(get: { viewModel.isAIOn }, set: { viewModel.setAIOn($0) })
            )
        }
        .padding(.top, 20)
        Text(viewModel.isAIOn ? Self.onNote : Self.offNote)
            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
            .foregroundStyle(Theme.secondary)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .accessibilityIdentifier("aimodels.main.note")
    }

    // MARK: - Rows

    @ViewBuilder
    private func rows(viewModel: AIModelsViewModel) -> some View {
        ForEach(viewModel.visibleRows()) { row in
            ThemedSectionHeader(title: row.tier.displayName)
            ThemedPanel {
                if row.tier == .onDevice {
                    // No switch of its own: "Use AI" above is it.
                    Text(row.tier.displayName)
                        .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Theme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.top, 15).padding(.bottom, 8)
                } else {
                    ThemedToggleRow(
                        title: row.tier.displayName,
                        isBusy: viewModel.isValidating && viewModel.sheet == .keyEntry(row.tier),
                        accessibilityIdentifier: "aimodels.toggle.\(row.tier.rawValue)",
                        isOn: Binding(
                            get: { row.isTurnedOn },
                            set: { viewModel.setTurnedOn($0, for: row.tier) }
                        )
                    )
                    // Non-live rows keep their "Ships in a later update."
                    // status with the toggle disabled, so production never
                    // walks the consent sheet for a tier that can't serve.
                    // (Key entry is closed separately: `beginKeyEntry`
                    // guards liveness and the extras section hides the dead
                    // Enter-key button — WP-29 F9.)
                    .disabled(!row.isLive)
                }
                statusLine(for: row)
                extras(for: row, viewModel: viewModel)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("aimodels.row.\(row.tier.rawValue)")
        }
        if let banner = viewModel.bannerMessage {
            ThemedErrorText(message: banner, accessibilityIdentifier: "aimodels.banner")
                .padding(.horizontal, 16)
        }
    }

    /// Status line: "On" when effectively serving, otherwise the catalog's
    /// blocker reason verbatim (consent/key/not-live/model-unavailable).
    private func statusLine(for row: AIModelsViewModel.TierRow) -> some View {
        let text: String
        if row.effectivelyOn {
            text = "On"
        } else if case .unavailable(let reason) = row.availability {
            text = row.isTurnedOn ? reason : "Off -- \(reason)"
        } else {
            text = "Off"
        }
        return Text(text)
            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
            .foregroundStyle(Theme.secondary)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .accessibilityIdentifier("aimodels.status.\(row.tier.rawValue)")
    }

    @ViewBuilder
    private func extras(for row: AIModelsViewModel.TierRow, viewModel: AIModelsViewModel) -> some View {
        // WP-109: a tier just turned on offers itself to the coach.
        if viewModel.coachSwitchOffer == row.tier {
            ThemedRowDivider()
            HStack {
                Text("Use \(row.tier.displayName) for the coach?")
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Button("Not now") { viewModel.dismissCoachSwitchOffer() }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Not now, keep the coach's current model")
                    .accessibilityIdentifier("aimodels.coachOffer.dismiss.\(row.tier.rawValue)")
                Button("Use") { viewModel.useOfferedTierForCoach() }
                    .fontWeight(.semibold)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Use \(row.tier.displayName) for the coach")
                    .accessibilityIdentifier("aimodels.coachOffer.use.\(row.tier.rawValue)")
            }
            .padding(.horizontal, 16)
        }
        // PCC quota line (WP-29: "shows quota state and its availability").
        if row.tier == .privateCloudCompute, let quota = row.quota {
            ThemedRowDivider()
            Text(quotaLine(for: quota))
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.secondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .accessibilityIdentifier("aimodels.quota.pcc")
        }
        // Consent state + withdraw for consented off-device tiers.
        if row.tier.requiresConsent, let date = row.consentDate {
            ThemedRowDivider()
            HStack {
                Text("Consented \(date.formatted(date: .abbreviated, time: .omitted))")
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Button("Withdraw") { viewModel.withdrawConsent(for: row.tier) }
                    .accessibilityIdentifier("aimodels.consent.withdraw.\(row.tier.rawValue)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        // Key management for key-gated tiers. WP-29 F9: non-live rows hide
        // the Enter-key button (a dead control that would walk live-network
        // validation + Keychain storage for a tier that cannot serve); a
        // stored key on a non-live row still offers Delete so an inert
        // secret can be removed, otherwise the section stays hidden.
        if row.tier.requiresAPIKey, row.isLive || row.hasKey {
            ThemedRowDivider()
            HStack {
                Text(row.hasKey ? "Key stored" : "No key stored")
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                if row.hasKey {
                    Button("Delete key") {
                        Task { await viewModel.deleteKey(for: row.tier) }
                    }
                    .accessibilityIdentifier("aimodels.key.delete.\(row.tier.rawValue)")
                } else if row.isLive {
                    Button("Enter key") { viewModel.beginKeyEntry(for: row.tier) }
                        .accessibilityIdentifier("aimodels.key.enter.\(row.tier.rawValue)")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
        // Model picker where applicable (keyed tiers only). Hidden for
        // non-live rows: preference-only (no network, no secret at rest),
        // but a dead control on a documentation row — F9 consistency call.
        if !row.modelOptions.isEmpty, let selected = row.modelID, row.isLive {
            ThemedRowDivider()
            HStack {
                Text("Model")
                    .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                    .foregroundStyle(Theme.secondary)
                Spacer()
                Picker("Model", selection: Binding(
                    get: { selected },
                    set: { viewModel.setModel($0, for: row.tier) }
                )) {
                    ForEach(row.modelOptions, id: \.self) { option in
                        Text(shortModelName(option)).tag(option)
                    }
                }
                .accessibilityIdentifier("aimodels.model.\(row.tier.rawValue)")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
        }
    }

    private func quotaLine(for quota: PCCQuota) -> String {
        switch quota {
        case .ok:
            "Apple cloud -- included; daily limit tied to your iCloud account."
        case .nearLimit(let resetDate):
            if let resetDate {
                "Apple cloud -- near the daily limit tied to your iCloud account (resets \(resetDate.formatted(date: .abbreviated, time: .omitted)))."
            } else {
                "Apple cloud -- near the daily limit tied to your iCloud account."
            }
        case .exhausted(let resetDate):
            if let resetDate {
                "Apple cloud -- daily limit reached; resets \(resetDate.formatted(date: .abbreviated, time: .omitted))."
            } else {
                "Apple cloud -- daily limit reached."
            }
        }
    }

    /// Picker labels show the short family name (the full ID is the stored
    /// value, used verbatim by validation/dispatch).
    /// WP-29 F6: locale-insensitive matching — `lowercased().contains`
    /// breaks under tr/az locales (`I` folds to dotless `ı`).
    private func shortModelName(_ modelID: String) -> String {
        if modelID.range(of: "haiku", options: .caseInsensitive) != nil { return "Haiku" }
        if modelID.range(of: "sonnet", options: .caseInsensitive) != nil { return "Sonnet" }
        if modelID.range(of: "opus", options: .caseInsensitive) != nil { return "Opus" }
        if modelID.range(of: "pro", options: .caseInsensitive) != nil { return "Pro" }
        if modelID.range(of: "flash", options: .caseInsensitive) != nil { return "Flash" }
        return modelID
    }

    // MARK: - Consent sheet

    private func consentSheet(for tier: ModelTier) -> some View {
        TierConsentSheet(
            tier: tier,
            onAccept: { viewModel.acceptConsent() },
            onDecline: { viewModel.dismissSheet() }
        )
    }

    // MARK: - Key sheet

    private func keySheet(for tier: ModelTier) -> some View {
        ThemedSheet(title: KeyCheckCopy.title(for: tier), accessibilityIdentifier: "aimodels.key.sheet") {
            VStack(alignment: .leading, spacing: 14) {
                Text(KeyCheckCopy.intro(for: tier))
                    .font(Theme.font(Theme.Step.body, .regular, relativeTo: .body))
                    .foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                SecureField("API key", text: Binding(
                    get: { viewModel.keyDraft },
                    set: { viewModel.keyDraft = $0 }
                ))
                .themedField()
                .accessibilityIdentifier("aimodels.key.field")
                if let error = viewModel.keyError {
                    ThemedErrorText(message: error, accessibilityIdentifier: "aimodels.key.error")
                }
            }
        } actions: {
            ThemedPrimaryButton(
                title: "Save key",
                isLoading: viewModel.isValidating,
                accessibilityIdentifier: "aimodels.key.save"
            ) {
                Task { await viewModel.saveKey() }
            }
            .disabled(viewModel.isValidating)
            ThemedSecondaryButton(title: "Cancel", accessibilityIdentifier: "aimodels.key.cancel") {
                viewModel.dismissSheet()
            }
        }
    }
}

/// An AI tier's consent (WP-143): each fact a labelled row on one panel,
/// the privacy policy a link row, in a `ThemedSheet`, whose header wraps a
/// long title ("Enable Apple cloud (PCC)?") instead of cutting it, as the
/// large navigation title did (WP-138). Its own view so the snapshots can
/// host it without a view model.
struct TierConsentSheet: View {
    let tier: ModelTier
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        ThemedSheet(title: "Enable \(tier.displayName)?", accessibilityIdentifier: "aimodels.consent.sheet") {
            if let copy = TierConsentCopy.forTier(tier) {
                ThemedPanel {
                    ThemedFactRow(label: "Destination", text: copy.destination)
                    ThemedRowDivider()
                    ThemedFactRow(label: "What leaves your device", text: copy.dataLeaves)
                    ThemedRowDivider()
                    ThemedFactRow(label: "Privacy", text: copy.privacy)
                    ThemedRowDivider()
                    ThemedFactRow(label: "If you change your mind", text: copy.forgetNote)
                    ThemedRowDivider()
                    // WP-92: the full policy, before anything is sent.
                    ThemedLinkRow(
                        title: AppLinks.privacyPolicyTitle,
                        destination: AppLinks.privacyPolicy,
                        accessibilityIdentifier: "aimodels.consent.privacyPolicy"
                    )
                }
            }
        } actions: {
            ThemedPrimaryButton(title: "Accept and continue", accessibilityIdentifier: "aimodels.consent.accept", action: onAccept)
            ThemedSecondaryButton(title: "Not now", accessibilityIdentifier: "aimodels.consent.decline", action: onDecline)
        }
    }
}
