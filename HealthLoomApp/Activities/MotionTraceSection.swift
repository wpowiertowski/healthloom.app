// MotionTraceSection.swift
//
// `motion-recording` branch only: on the detail screen of a workout with a
// motion recording, share the file or delete it.

import SwiftUI

/// Nothing without a recording.
struct MotionTraceSection: View {
    let workoutStart: Date
    var store = MotionTraceStore()

    /// Counts deletions, so the folder is read again after one.
    @State private var deletions = 0

    var body: some View {
        // Read here, not in `onAppear`: a view that shows nothing yet never
        // appears.
        let parts = store.parts(forWorkoutStarting: workoutStart)
        if !parts.isEmpty {
            MotionTracePanel(parts: parts, size: Self.size(of: parts)) {
                try? store.delete(forWorkoutStarting: workoutStart)
                deletions += 1
            }
            .id(deletions)
        }
    }

    private static func size(of parts: [URL]) -> String {
        let bytes = parts.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return bytes.formatted(.byteCount(style: .file))
    }
}

struct MotionTracePanel: View {
    let parts: [URL]
    let size: String
    let delete: () -> Void

    @State private var asks = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ThemedSectionHeader(title: "Motion recording")
            ThemedPanel {
                ShareLink(items: parts) {
                    // The count too: a part still on its way is missed there.
                    Text("Share (\(parts.count == 1 ? "1 part" : "\(parts.count) parts"), \(size))")
                        .font(Theme.font(Theme.Step.body, .medium, relativeTo: .subheadline))
                        .foregroundStyle(Theme.accentDeep)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("activity.detail.motion.share")
                ThemedRowDivider()
                ThemedActionRow(title: "Delete recording", accessibilityIdentifier: "activity.detail.motion.delete") { asks = true }
            }
            Text("The watch's raw motion, air pressure and location during this workout. It's only on this iPhone unless you share it. Also in the Files app, under HealthLoom.")
                .font(Theme.font(Theme.Step.caption, .regular, relativeTo: .caption))
                .foregroundStyle(Theme.tertiary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 10)
        }
        .confirmationDialog("Delete the motion recording?", isPresented: $asks, titleVisibility: .visible) {
            Button("Delete", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The workout stays. The recording can't be brought back.")
        }
    }
}
