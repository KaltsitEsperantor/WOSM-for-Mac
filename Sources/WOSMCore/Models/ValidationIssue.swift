import Foundation

public enum ValidationSeverity: String, Codable {
    case information
    case warning
    case error
}

public enum ValidationObjectType: String, Codable {
    case feature
    case node
    case way
    case relation
}

public enum ValidationFixKind: String, Codable {
    case removeTag
    case removeConsecutiveDuplicatePoints
    case closePolygon
}

public struct ValidationObjectReference: Hashable, Codable {
    public var type: ValidationObjectType
    public var id: String

    public init(type: ValidationObjectType, id: String) {
        self.type = type
        self.id = id
    }
}

public struct ValidationFixSuggestion: Hashable, Codable {
    public var kind: ValidationFixKind
    public var description: String
    public var tagKey: String?

    public init(kind: ValidationFixKind, description: String, tagKey: String? = nil) {
        self.kind = kind
        self.description = description
        self.tagKey = tagKey
    }
}

public struct ValidationIssue: Hashable, Codable {
    public var ruleId: String
    public var severity: ValidationSeverity
    public var message: String
    public var target: ValidationObjectReference
    public var suggestedFix: ValidationFixSuggestion?

    public init(
        ruleId: String,
        severity: ValidationSeverity,
        message: String,
        target: ValidationObjectReference,
        suggestedFix: ValidationFixSuggestion? = nil
    ) {
        self.ruleId = ruleId
        self.severity = severity
        self.message = message
        self.target = target
        self.suggestedFix = suggestedFix
    }
}
