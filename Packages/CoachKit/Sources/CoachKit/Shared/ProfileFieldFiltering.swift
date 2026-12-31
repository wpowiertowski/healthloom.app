// ProfileFieldFiltering.swift
// CoachKit
//
// Single definition of the exclusion rule's read side (D7/D8): every place
// that derives "which keys/fields are excluded" from a `[ProfileField]`
// goes through here, so a future second exclusion condition needs exactly
// one edit -- not the three lockstep sites this replaces
// (`KnowledgeStore` cache populate + gate cold path, `ContextAssembler`
// assembly filter; see `ContextAssembler`'s doc on the single-rule
// invariant).

import CoreModel
import Foundation

public extension Array where Element == ProfileField {
    /// Keys currently excluded from AI.
    var excludedKeys: Set<String> {
        Set(filter(\.excludedFromAI).map(\.key))
    }

    /// Fields the coach may see. Never a clinical one (WP-182): HealthLoom
    /// stopped asking Google for ECG and irregular rhythm data, the consent
    /// text no longer names them, and one an earlier build stored could
    /// still be turned on.
    func includedInAI() -> [ProfileField] {
        filter { !$0.excludedFromAI && !$0.isClinicalFact }
    }
}

extension ProfileField {
    /// By its key too: a correction typed after the fact itself was gone
    /// has only that.
    var isClinicalFact: Bool {
        isClinical || key.hasPrefix(KnowledgeDerivation.clinicalKeyPrefix)
    }
}

extension KnowledgeProfile {
    /// Keys the coach may not use: the excluded fields, and what the user
    /// turned off that has no field right now.
    var excludedKeys: Set<String> {
        sections.excludedKeys.union(keptFromAI.filter(\.value).keys)
    }
}
