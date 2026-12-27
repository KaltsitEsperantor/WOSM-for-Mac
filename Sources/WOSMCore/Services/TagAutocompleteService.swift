import Foundation

/// Suggests tag keys and values from the preset catalog and from tags already used in the document.
/// Prefix matches rank before substring matches, and document usage ranks before preset-only entries.
public final class TagAutocompleteService {
    private let presetValuesByKey: [String: Set<String>]
    private let presetKeys: [String]

    public init(presets: [TagPreset]) {
        var valuesByKey: [String: Set<String>] = [:]
        func ensureKey(_ key: String) -> Set<String> {
            if let existing = valuesByKey[key] { return existing }
            valuesByKey[key] = []
            return []
        }
        for preset in presets {
            for (key, value) in preset.tags {
                if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    var values = ensureKey(key)
                    values.insert(value)
                    valuesByKey[key] = values
                }
            }
            for field in preset.fields {
                var values = ensureKey(field.key)
                for choice in field.choices ?? [] { values.insert(choice.value) }
                if field.kind == .checkbox {
                    values.insert("yes")
                    values.insert("no")
                }
                valuesByKey[field.key] = values
            }
        }
        presetValuesByKey = valuesByKey
        presetKeys = valuesByKey.keys.sorted()
    }

    public func suggestKeys(prefix: String?, documentFeatures: [MapFeature], limit: Int = 12) -> [String] {
        var documentKeys = Set<String>()
        for feature in documentFeatures {
            for key in feature.attributes.keys { documentKeys.insert(key) }
        }
        return rank(document: documentKeys, preset: presetKeys, prefix: prefix, limit: limit)
    }

    public func suggestValues(key: String, prefix: String?, documentFeatures: [MapFeature], limit: Int = 12) -> [String] {
        if key.isEmpty { return [] }
        var documentValues = Set<String>()
        for feature in documentFeatures {
            if let value = feature.attributes[key] { documentValues.insert(value) }
        }
        let presetValues = presetValuesByKey[key] ?? []
        return rank(document: documentValues, preset: presetValues, prefix: prefix, limit: limit)
    }

    private struct Candidate {
        let text: String
        let tier: Int
        let inDocument: Bool
    }

    private func rank(document: Set<String>, preset: some Sequence<String>, prefix: String?, limit: Int) -> [String] {
        if limit <= 0 { return [] }
        let query = prefix ?? ""
        let loweredQuery = query.lowercased()
        var matches: [Candidate] = []
        func add(_ candidate: String, inDocument: Bool) {
            if candidate.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
            let lowered = candidate.lowercased()
            if lowered.hasPrefix(loweredQuery) {
                matches.append(Candidate(text: candidate, tier: 0, inDocument: inDocument))
            } else if lowered.contains(loweredQuery) {
                matches.append(Candidate(text: candidate, tier: 1, inDocument: inDocument))
            }
        }
        for candidate in document { add(candidate, inDocument: true) }
        for candidate in preset where !document.contains(candidate) { add(candidate, inDocument: false) }
        matches.sort { left, right in
            if left.tier != right.tier { return left.tier < right.tier }
            if left.inDocument != right.inDocument { return left.inDocument }
            let leftLower = left.text.lowercased()
            let rightLower = right.text.lowercased()
            if leftLower != rightLower { return leftLower < rightLower }
            return left.text < right.text
        }
        return Array(matches.prefix(limit).map { $0.text })
    }
}
