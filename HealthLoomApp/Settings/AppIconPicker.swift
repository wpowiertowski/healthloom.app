// AppIconPicker.swift
//
// WP-90: the app icon, chosen in Settings. Knotted Heart (the heart tied in
// teal rope) is the default; Woven and Classic are alternates iOS switches to
// with `setAlternateIconName`. The artwork lives in
// HealthLoomApp/AppIcons (brand assets, All Rights Reserved -- not MIT).
//
// `AppIconChoice` is THE list of icons and the one place each one's iOS name
// is written; project.yml's ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES
// must declare the same names, and a test checks the built Info.plist does.
// `AppIconSetting` is the I/O seam over UIApplication's alternate-icon calls;
// the model's decisions are tested through it.

import Observation
import SwiftUI
import UIKit

/// The icons the app offers.
enum AppIconChoice: String, CaseIterable, Identifiable {
    case heart
    case woven
    case classic

    static let `default`: AppIconChoice = .heart

    var id: Self { self }

    /// The name iOS knows this icon by: nil for the primary icon, otherwise
    /// an alternate declared in project.yml.
    var alternateIconName: String? {
        switch self {
        case .heart: nil
        case .woven: "AppIcon-Woven"
        case .classic: "AppIcon-Classic"
        }
    }

    /// The choice iOS reports as current. An unknown name (an icon a later
    /// build no longer ships) reads as the default, which is what iOS
    /// falls back to.
    init(alternateIconName: String?) {
        self = Self.allCases.first { $0.alternateIconName == alternateIconName } ?? .default
    }

    var title: String {
        switch self {
        case .woven: "Woven"
        case .heart: "Knotted Heart"
        case .classic: "Classic"
        }
    }

    var detail: String {
        switch self {
        case .woven: "A loom of teal, cream and peach on woven cloth."
        case .heart: "A heart tied in teal rope."
        case .classic: "The original loom on teal."
        }
    }

    /// The picker's preview, in IconPreviews.xcassets.
    var previewImageName: String {
        switch self {
        case .woven: "IconPreview-Woven"
        case .heart: "IconPreview-Heart"
        case .classic: "IconPreview-Classic"
        }
    }
}

/// Reads and changes the app icon. UIApplication in production; tests pass
/// their own.
struct AppIconSetting {
    let isSupported: @MainActor () -> Bool
    let current: @MainActor () -> String?
    let set: @MainActor (String?) async throws -> Void

    static let live = AppIconSetting(
        isSupported: { UIApplication.shared.supportsAlternateIcons },
        current: { UIApplication.shared.alternateIconName },
        set: { name in try await UIApplication.shared.setAlternateIconName(name) }
    )
}

/// The picker's state: the icon in use, a change under way, and why the
/// last change failed.
@Observable
@MainActor
final class AppIconPickerModel {
    /// The name iOS reports, kept as is: a name this build no longer ships
    /// (an earlier build's alternate) shows as the default but still has
    /// to be cleared when the default is chosen (WP-96).
    private(set) var iconNameInUse: String?
    private(set) var isChanging = false
    private(set) var errorMessage: String?
    let isSupported: Bool

    @ObservationIgnored private let setting: AppIconSetting

    init(setting: AppIconSetting = .live) {
        self.setting = setting
        self.isSupported = setting.isSupported()
        self.iconNameInUse = setting.current()
    }

    /// The row to check: the icon in use, or the default for a name this
    /// build doesn't ship.
    var selection: AppIconChoice { AppIconChoice(alternateIconName: iconNameInUse) }

    /// Switches to `choice`. Does nothing if iOS already uses exactly its
    /// name or a change is under way. The selection moves only once iOS
    /// has made the change, so a refusal leaves the picker showing the icon
    /// in use.
    func choose(_ choice: AppIconChoice) async {
        guard choice.alternateIconName != iconNameInUse, !isChanging else { return }
        isChanging = true
        defer { isChanging = false }
        do {
            try await setting.set(choice.alternateIconName)
            iconNameInUse = choice.alternateIconName
            errorMessage = nil
        } catch {
            errorMessage = Self.failureMessage
        }
    }

    static let failureMessage = "Couldn't change the app icon. Try again."
}

/// Settings' App Icon panel: one row per icon, with its preview.
struct AppIconPickerPanel: View {
    @State private var model = AppIconPickerModel()

    var body: some View {
        if model.isSupported {
            ThemedSectionHeader(title: "App Icon")
            ThemedPanel {
                ForEach(Array(AppIconChoice.allCases.enumerated()), id: \.element) { index, choice in
                    if index > 0 { ThemedRowDivider() }
                    row(choice)
                }
                if let message = model.errorMessage {
                    ThemedErrorText(message: message, accessibilityIdentifier: "settings.appIcon.error")
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
        }
    }

    private func row(_ choice: AppIconChoice) -> some View {
        let isSelected = choice == model.selection
        return Button {
            Task { await model.choose(choice) }
        } label: {
            HStack(spacing: 14) {
                Image(choice.previewImageName)
                    .resizable()
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.border, lineWidth: 1)
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(choice.title)
                        .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Theme.ink)
                    Text(choice.detail)
                        .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                        .foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isChanging)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("settings.appIcon.\(choice.rawValue)")
    }
}
