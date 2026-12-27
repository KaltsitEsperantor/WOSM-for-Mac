import Foundation

/// Basic geometric and tagging checks over a document's features.
public enum ValidationService {
    public static let untaggedRuleId = "untagged"
    public static let invalidCoordinateRuleId = "invalid-coordinate"
    public static let duplicatePointsRuleId = "duplicate-points"
    public static let unclosedPolygonRuleId = "unclosed-polygon"
    public static let degeneratePolygonRuleId = "degenerate-polygon"
    public static let emptyGeometryRuleId = "empty-geometry"
    public static let unsupportedRelationRuleId = "incomplete-relation"

    public static func validate(document: MapDocument) -> [ValidationIssue] {
        var issues: [ValidationIssue] = []
        for layer in document.dataLayers where layer.isVisible {
            for feature in layer.features where !feature.isHidden {
                let target = ValidationObjectReference(type: .feature, id: feature.id)
                let points = feature.points
                if points.isEmpty {
                    issues.append(ValidationIssue(ruleId: emptyGeometryRuleId, severity: .error, message: "Feature has no geometry.", target: target))
                    continue
                }
                if points.contains(where: { !$0.isValid }) {
                    issues.append(ValidationIssue(ruleId: invalidCoordinateRuleId, severity: .error, message: "Feature contains coordinates outside the valid longitude/latitude range.", target: target))
                }
                var hasDuplicate = false
                for part in feature.parts {
                    for i in 1..<max(1, part.count) where i < part.count && part[i] == part[i - 1] {
                        hasDuplicate = true
                        break
                    }
                    if hasDuplicate { break }
                }
                if hasDuplicate {
                    issues.append(ValidationIssue(
                        ruleId: duplicatePointsRuleId, severity: .warning,
                        message: "Feature has consecutive duplicate points.",
                        target: target,
                        suggestedFix: ValidationFixSuggestion(kind: .removeConsecutiveDuplicatePoints, description: "Remove consecutive duplicate points")))
                }
                switch feature.geometryType {
                case .polygon:
                    for part in feature.parts where part.count >= 2 {
                        if part.first != part.last {
                            issues.append(ValidationIssue(
                                ruleId: unclosedPolygonRuleId, severity: .warning,
                                message: "Area is not closed.",
                                target: target,
                                suggestedFix: ValidationFixSuggestion(kind: .closePolygon, description: "Close the area ring")))
                            break
                        }
                    }
                    if let outer = feature.parts.first {
                        let distinct = Set(outer.count > 1 && outer.first == outer.last ? Array(outer.dropLast()) : outer)
                        if distinct.count < 3 {
                            issues.append(ValidationIssue(ruleId: degeneratePolygonRuleId, severity: .error, message: "Area needs at least three distinct points.", target: target))
                        }
                    }
                case .point, .lineString:
                    break
                }
                if feature.attributes.isEmpty {
                    issues.append(ValidationIssue(ruleId: untaggedRuleId, severity: .warning, message: "Feature has no tags.", target: target))
                }
            }
        }
        return issues
    }
}
