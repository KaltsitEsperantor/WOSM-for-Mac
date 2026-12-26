import Foundation

public enum FeatureFilterEffect: String, Codable {
    case hide
    case dim
}

public struct FeatureFilterDefinition: Codable, Equatable {
    public var id: String
    public var query: String
    public var isEnabled: Bool
    public var isInverse: Bool
    public var effect: FeatureFilterEffect

    public init(
        id: String = MapFeature.newId(),
        query: String = "",
        isEnabled: Bool = true,
        isInverse: Bool = false,
        effect: FeatureFilterEffect = .hide
    ) {
        self.id = id
        self.query = query
        self.isEnabled = isEnabled
        self.isInverse = isInverse
        self.effect = effect
    }

    private enum CodingKeys: String, CodingKey {
        case id, query, isEnabled, isInverse, effect
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? MapFeature.newId()
        query = try container.decodeIfPresent(String.self, forKey: .query) ?? ""
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        isInverse = try container.decodeIfPresent(Bool.self, forKey: .isInverse) ?? false
        effect = try container.decodeIfPresent(FeatureFilterEffect.self, forKey: .effect) ?? .hide
    }
}

public struct FeatureFilterResult: Equatable {
    public var isHidden: Bool
    public var isDimmed: Bool
    public var matchingFilterIds: [String]

    public init(isHidden: Bool, isDimmed: Bool, matchingFilterIds: [String]) {
        self.isHidden = isHidden
        self.isDimmed = isDimmed
        self.matchingFilterIds = matchingFilterIds
    }

    public static let visible = FeatureFilterResult(isHidden: false, isDimmed: false, matchingFilterIds: [])
}
