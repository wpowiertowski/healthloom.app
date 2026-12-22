// SilkscreenText.swift
//
// Uppercase display text (D16.3). In its own file because the watch app
// (`HealthLoomWatch`, D19) compiles it too.

import SwiftUI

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
