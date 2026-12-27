import Foundation

/// Turns the preset's fixed tags plus the apply dialog's field values into a tag patch.
public enum TagPresetApplicationService {
    /// Starts with a copy of the preset's fixed tags, then each field (in preset order) with a non-null,
    /// non-blank trimmed value overrides the patch entry. Blank/`nil` values are skipped, so fixed tags
    /// are never cleared and existing feature tags for blank fields stay untouched.
    public static func buildTagPatch(_ preset: TagPreset, _ fieldValues: [String: String?]) -> [String: String?] {
        var patch: [String: String?] = [:]
        for (key, value) in preset.tags { patch[key] = value }
        for field in preset.fields {
            guard let raw = fieldValues[field.key], let value = raw else { continue }
            let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalized.isEmpty { patch[field.key] = normalized }
        }
        return patch
    }

    /// Convenience wrapper that returns the patch as a plain string dictionary (dropping `nil` entries).
    public static func buildTagPatchValues(_ preset: TagPreset, _ fieldValues: [String: String?]) -> [String: String?] {
        return buildTagPatch(preset, fieldValues)
    }
}
