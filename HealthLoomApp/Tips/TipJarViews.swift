// TipJarViews.swift
//
// WP-124: the Tip Jar's look, after LumiVault's support screen -- an
// introduction with a cup, then one row per tier with its own symbol, a line
// of thanks, and the price in an accent capsule -- in HealthLoom's theme.
// The rows take plain values, not a StoreKit `Product`, so snapshots render
// them without a StoreKit session (only one can mint a `Product`).

import SwiftUI

/// The panel's first row: what a tip is for.
struct TipJarIntro: View {
    /// Scales with Dynamic Type, so the cup stays the section's largest
    /// symbol at accessibility sizes (review F3).
    @ScaledMetric(relativeTo: .title) private var cupSize: CGFloat = 30

    static let title = "Support HealthLoom"
    static let message = "HealthLoom is built with care as an independent app. If it helps you keep your health data in one place, consider leaving a tip to support ongoing development."

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: cupSize))
                .foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text(Self.title)
                .font(Theme.font(Theme.Step.body, .semibold, relativeTo: .headline))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text(Self.message)
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .footnote))
                .foregroundStyle(Theme.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.vertical, 16)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.tips.intro")
    }
}

/// One tier: its symbol, name and line of thanks, and a capsule with the
/// price that buys it. The whole row is the button. At accessibility text
/// sizes the price moves under the words, so neither breaks mid-word.
struct TipTierRow: View {
    let tier: TipProductID
    /// The product's name from the App Store (`Product.displayName`).
    let title: String
    /// The localized price (`Product.displayPrice`).
    let price: String
    var isPurchasing = false
    let purchase: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    /// One width for every tier's symbol, scaled with the text, so the
    /// names line up whatever the symbol's shape.
    @ScaledMetric(relativeTo: .title2) private var symbolWidth: CGFloat = 32

    var body: some View {
        Button(action: purchase) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            symbol
                            name
                        }
                        thanks
                        priceCapsule
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 12) {
                        symbol
                        VStack(alignment: .leading, spacing: 2) {
                            name
                            thanks
                        }
                        Spacer(minLength: 8)
                        priceCapsule
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isPurchasing)
        .accessibilityIdentifier("settings.tips.\(tier.shortName)")
    }

    private var symbol: some View {
        Image(systemName: tier.symbol)
            .font(.title2)
            .foregroundStyle(Theme.accent)
            .frame(width: symbolWidth)
            .accessibilityHidden(true)
    }

    private var name: some View {
        Text(title)
            .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
            .foregroundStyle(Theme.ink)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var thanks: some View {
        Text(tier.thanks)
            .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
            .foregroundStyle(Theme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var priceCapsule: some View {
        Text(price)
            .font(Theme.font(Theme.Step.caption, .semibold, relativeTo: .subheadline))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.accentDeep)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(Capsule().fill(Theme.accentTint))
    }
}
