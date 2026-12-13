// AppIconPickerTests.swift
//
// WP-90: the app icon picker. `AppIconSetting` stands in for UIApplication's
// alternate-icon calls; the Info.plist and asset checks read the real app
// bundle the tests are hosted in.

import Foundation
import Testing
import UIKit
@testable import HealthLoom

@MainActor
@Suite struct AppIconPickerTests {
    /// Records the names asked for; `fail` plays iOS refusing.
    @MainActor
    final class FakeIcons {
        var current: String?
        var requested: [String?] = []
        var fail = false

        var setting: AppIconSetting {
            AppIconSetting(
                isSupported: { true },
                current: { self.current },
                set: { name in
                    self.requested.append(name)
                    if self.fail { throw CocoaError(.featureUnsupported) }
                    self.current = name
                }
            )
        }
    }

    // catches: Knotted Heart not being the primary icon, two choices claiming one
    // iOS name, or a name that doesn't map back to its own choice.
    @Test func eachChoiceMapsToItsOwnIconName() {
        #expect(AppIconChoice.default == .heart)
        #expect(AppIconChoice.default.alternateIconName == nil)
        let names = AppIconChoice.allCases.map(\.alternateIconName)
        #expect(Set(names).count == names.count)
        for choice in AppIconChoice.allCases {
            #expect(AppIconChoice(alternateIconName: choice.alternateIconName) == choice)
        }
        #expect(AppIconChoice(alternateIconName: "AppIcon-Retired") == .default)
    }

    // catches: project.yml's ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES
    // and the picker drifting apart -- a choice iOS has no icon for (the
    // switch fails), or a shipped icon nothing can select -- and the primary
    // icon not being AppIcon.
    @Test func theBuiltAppDeclaresExactlyThePickersIcons() throws {
        let icons = try #require(Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any])
        let primary = try #require(icons["CFBundlePrimaryIcon"] as? [String: Any])
        #expect(primary["CFBundleIconName"] as? String == "AppIcon")
        let alternates = try #require(icons["CFBundleAlternateIcons"] as? [String: Any])
        #expect(Set(alternates.keys) == Set(AppIconChoice.allCases.compactMap(\.alternateIconName)))
    }

    // catches: a picker row with a blank preview (an imageset renamed or
    // left out of the build).
    @Test func everyChoiceHasAPreview() {
        for choice in AppIconChoice.allCases {
            #expect(UIImage(named: choice.previewImageName) != nil, "\(choice)")
        }
    }

    // catches: the picker opening on the wrong row -- not reading the icon
    // iOS has in use.
    @Test func thePickerOpensOnTheIconInUse() {
        let icons = FakeIcons()
        icons.current = AppIconChoice.classic.alternateIconName
        #expect(AppIconPickerModel(setting: icons.setting).selection == .classic)
        icons.current = nil
        #expect(AppIconPickerModel(setting: icons.setting).selection == .heart)
    }

    // catches: a choice asking iOS for the wrong name (or none), choosing
    // the default not clearing the alternate, and re-choosing the icon in
    // use triggering iOS's change alert again.
    @Test func choosingAnIconAsksIOSForItsName() async {
        let icons = FakeIcons()
        let model = AppIconPickerModel(setting: icons.setting)

        await model.choose(.woven)
        await model.choose(.woven)
        await model.choose(.heart)

        #expect(icons.requested == [AppIconChoice.woven.alternateIconName, nil])
        #expect(model.selection == .heart)
        #expect(model.errorMessage == nil)
    }

    // catches (WP-96): an icon name this build no longer ships (Knotted
    // Heart was the alternate "AppIcon-Heart" before it became the primary)
    // showing as the default but never cleared -- choosing the default did
    // nothing, since it already looked selected.
    @Test func choosingTheDefaultClearsANameThisBuildDoesNotShip() async {
        let icons = FakeIcons()
        icons.current = "AppIcon-Heart"
        let model = AppIconPickerModel(setting: icons.setting)
        #expect(model.selection == .heart)

        await model.choose(.heart)

        #expect(icons.requested == [nil])
        #expect(icons.current == nil)
        #expect(model.selection == .heart)
    }

    // catches: a refused change moving the checkmark to an icon that isn't
    // in use, or failing silently.
    @Test func aRefusedChangeKeepsTheIconInUse() async {
        let icons = FakeIcons()
        icons.fail = true
        let model = AppIconPickerModel(setting: icons.setting)

        await model.choose(.classic)

        #expect(model.selection == .heart)
        #expect(model.errorMessage == AppIconPickerModel.failureMessage)
        #expect(!model.isChanging)

        icons.fail = false
        await model.choose(.classic)
        #expect(model.selection == .classic)
        #expect(model.errorMessage == nil)
    }
}
