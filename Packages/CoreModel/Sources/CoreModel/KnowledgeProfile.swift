// KnowledgeProfile.swift
// CoreModel
//
// The compact, human-readable profile CoachKit's KnowledgeStore derives (WP-19) and
// ContextAssembler reads from exclusively (architecture.md D7). See
// implementation-plan.md WP-02 step 2.

import Foundation
import SwiftData

@Model
public final class KnowledgeProfile {
    /// Derived facts + user goals/corrections, each independently excludable/clinical.
    public var sections: [ProfileField]

    /// What the user chose about AI use, by field key: true keeps it from
    /// the coach (WP-176). Apart from `sections`, because a derived field
    /// goes away whenever its data can't be read or there is none, and the
    /// choice must not go with it.
    public var keptFromAI: [String: Bool] = [:]

    public var updatedAt: Date

    public init(sections: [ProfileField] = [], updatedAt: Date = .now) {
        self.sections = sections
        self.updatedAt = updatedAt
    }
}
