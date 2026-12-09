import Foundation

/// Public attribution data, not private evidence or a legal compliance guarantee.
public struct SceneRights: Codable, Sendable {
    /// The public asset ledger. An empty ledger grants no permissions.
    public let assets: [SceneAssetRights]
    /// Attribution for the scene composition, independent of bundled asset licenses.
    public let scene: SceneAttribution?
    /// Creates public declarations. Validate by constructing a SceneFile before saving.
    /// - Parameters:
    ///   - scene: Optional authorship and license of the scene composition.
    ///   - assets: The public asset ledger. An empty ledger grants no permissions.
    public init(assets: [SceneAssetRights] = [], scene: SceneAttribution? = nil) {
        self.assets = assets
        self.scene = scene
    }
}

/// Authorship and license of the scene composition, distinct from its individual assets.
public struct SceneAttribution: Codable, Sendable {
    /// Scene title.
    public let title: String?
    /// Authors of the scene composition.
    public let creators: [String]?
    /// Rights holders of the scene composition.
    public let rightsHolders: [String]?
    /// Public provenance URL of the scene.
    public let sourceUrl: String?
    /// License for the composition; never overrides individual asset licenses.
    public let license: SceneAssetLicense?
    /// Public credit for the scene composition.
    public let credit: String?
    /// Description of changes to the scene composition.
    public let modifications: String?
    /// Creates optional public scene attribution.
    /// - Parameters:
    ///   - title: Scene title.
    ///   - creators: Authors of the scene composition.
    ///   - rightsHolders: Rights holders of the scene composition.
    ///   - sourceUrl: Public provenance URL of the scene.
    ///   - license: License for the composition; never overrides individual asset licenses.
    ///   - credit: Public credit for the scene composition.
    ///   - modifications: Description of changes to the scene composition.
    public init(title: String? = nil, creators: [String]? = nil, rightsHolders: [String]? = nil, sourceUrl: String? = nil, license: SceneAssetLicense? = nil, credit: String? = nil, modifications: String? = nil) {
        self.title = title
        self.creators = creators
        self.rightsHolders = rightsHolders
        self.sourceUrl = sourceUrl
        self.license = license
        self.credit = credit
        self.modifications = modifications
    }
}

/// Public asset declarations. Never store credentials, private evidence or local paths.
public struct SceneAssetRights: Codable, Sendable, Equatable {
    /// Stable unique asset identifier.
    public let id: String
    /// Relative packaged media path; optional for declarations without bundled media.
    public let mediaPath: String?
    /// Public asset title.
    public let title: String?
    /// Public creator names.
    public let creators: [String]?
    /// Public rights holder names.
    public let rightsHolders: [String]?
    /// Public provenance URL.
    public let sourceUrl: String?
    /// Declared license; no automatic permission is inferred.
    public let license: SceneAssetLicense?
    /// Public attribution text.
    public let credit: String?
    /// Public description of modifications.
    public let modifications: String?
    /// User-confirmed use declarations: allowed, denied, unknown or conditional. Missing values mean unknown.
    public let permissions: [String: String]?
    /// Creates public declarations. Validate by constructing a SceneFile before saving.
    /// - Parameters:
    ///   - id: Stable unique asset identifier.
    ///   - mediaPath: Relative packaged media path; optional for declarations without bundled media.
    ///   - title: Public asset title.
    ///   - creators: Public creator names.
    ///   - rightsHolders: Public rights holder names.
    ///   - sourceUrl: Public provenance URL.
    ///   - license: Declared license; no automatic permission is inferred.
    ///   - credit: Public attribution text.
    ///   - modifications: Public description of modifications.
    ///   - permissions: User-confirmed use declarations: allowed, denied, unknown or conditional. Missing values mean unknown.
    public init(id: String, mediaPath: String? = nil, title: String? = nil, creators: [String]? = nil, rightsHolders: [String]? = nil, sourceUrl: String? = nil, license: SceneAssetLicense? = nil, credit: String? = nil, modifications: String? = nil, permissions: [String: String]? = nil) {
        self.id = id
        self.mediaPath = mediaPath
        self.title = title
        self.creators = creators
        self.rightsHolders = rightsHolders
        self.sourceUrl = sourceUrl
        self.license = license
        self.credit = credit
        self.modifications = modifications
        self.permissions = permissions
    }
}

/// Public asset declarations. Never store credentials, private evidence or local paths.
public struct SceneAssetLicense: Codable, Sendable, Equatable {
    /// Optional SPDX identifier.
    public let spdxId: String?
    /// Public license or custom terms URL.
    public let url: String?
    /// License text and unresolved conditions.
    public let terms: String?
    /// Creates public declarations. Validate by constructing a SceneFile before saving.
    /// - Parameters:
    ///   - spdxId: Optional SPDX identifier.
    ///   - url: Public license or custom terms URL.
    ///   - terms: License text and unresolved conditions.
    public init(spdxId: String? = nil, url: String? = nil, terms: String? = nil) {
        self.spdxId = spdxId
        self.url = url
        self.terms = terms
    }
}

extension SceneRights {
    /// Decodes UTF-8 rights JSON. Unknown fields and permission values fail rather than being lost on save.
    /// - Parameter data: JSON bytes with required assets array; maximum 4 MiB and 256 unique assets.
    /// - Throws: Decoding or validation errors for missing IDs, unknown fields or permission values.
    public init(data: Data) throws {
        guard data.count <= 4 * 1024 * 1024 else { throw SceneFile.Error.sizeLimitExceeded }
        guard String(data: data, encoding: .utf8) != nil, !data.contains(0) else { throw SceneFile.Error.invalidResource }
        func keys(_ value: Any, _ allowed: Set<String>) throws -> [String: Any] {
            guard let object = value as? [String: Any], Set(object.keys).isSubset(of: allowed) else { throw SceneFile.Error.invalidResource }
            return object
        }
        let root = try keys(JSONSerialization.jsonObject(with: data), ["assets", "scene"])
        guard let assets = root["assets"] as? [Any] else { throw SceneFile.Error.invalidResource }
        if let scene = root["scene"], !(scene is NSNull) {
            let object = try keys(scene, ["title", "creators", "rightsHolders", "sourceUrl", "license", "credit", "modifications"])
            if let license = object["license"], !(license is NSNull) { _ = try keys(license, ["spdxId", "url", "terms"]) }
        }
        for asset in assets {
            let object = try keys(asset, ["id", "mediaPath", "title", "creators", "rightsHolders", "sourceUrl", "license", "credit", "modifications", "permissions"])
            if let license = object["license"], !(license is NSNull) { _ = try keys(license, ["spdxId", "url", "terms"]) }
            if let permissions = object["permissions"], !(permissions is NSNull) {
                let entries = try keys(permissions, ["liveStreaming", "monetizedStreaming", "archive", "templateRedistribution", "appBundling"])
                guard entries.values.allSatisfy({ ["allowed", "denied", "unknown", "conditional"].contains($0 as? String ?? "") }) else { throw SceneFile.Error.invalidResource }
            }
        }
        self = try JSONDecoder().decode(Self.self, from: data)
        guard self.assets.count <= 256, Set(self.assets.map { Data($0.id.utf8) }).count == self.assets.count, self.assets.allSatisfy({ !$0.id.isEmpty })
        else { throw SceneFile.Error.invalidResource }
    }

    func validate(resources: [String: Data]) throws {
        // Use the same strict decoder for programmatically supplied declarations.
        _ = try SceneRights(data: JSONEncoder().encode(self))
        guard assets.count <= 256, Set(assets.map { Data($0.id.utf8) }).count == assets.count,
            assets.allSatisfy({ !$0.id.isEmpty }) else { throw SceneFile.Error.invalidResource }
        for asset in assets {
            if let path = asset.mediaPath {
                guard path.utf8.starts(with: "media/".utf8), resources.keys.contains(where: { $0.utf8.elementsEqual(path.utf8.dropFirst(6)) }) else { throw SceneFile.Error.invalidResource }
            }
        }
    }

    /// Generates public copyable credits from this ledger, retaining license links and modifications.
    public var credits: String {
        let sceneCredit = scene.map { value in
            [value.title ?? "Scene", value.creators?.joined(separator: ", "), value.rightsHolders?.joined(separator: ", "),
             value.credit, value.sourceUrl, value.license?.spdxId, value.license?.url, value.license?.terms,
             value.modifications].compactMap { $0 }.joined(separator: "\n")
        }
        let assetCredits = assets.map { asset in
            [asset.title ?? asset.id, asset.creators?.joined(separator: ", "), asset.rightsHolders?.joined(separator: ", "),
             asset.credit, asset.sourceUrl, asset.license?.spdxId, asset.license?.url, asset.license?.terms,
             asset.modifications].compactMap { $0 }.joined(separator: "\n")
        }
        return ([sceneCredit].compactMap { $0 } + assetCredits).joined(separator: "\n\n")
    }
}
