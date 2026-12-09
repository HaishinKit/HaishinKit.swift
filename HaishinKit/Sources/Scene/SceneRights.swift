import Foundation

/// Public attribution data, not private evidence or a legal compliance guarantee.
public struct SceneRights: Codable, Sendable {
    /// The public asset ledger. An empty ledger grants no permissions.
    public let assets: [SceneAssetRights]
    /// Creates public declarations. Validate by constructing a SceneFile before saving.
    /// - Parameters:
    ///   - assets: The public asset ledger. An empty ledger grants no permissions.
    public init(assets: [SceneAssetRights] = []) {
        self.assets = assets
    }
}

/// Public asset declarations. Never store credentials, private evidence or local paths.
public struct SceneAssetRights: Codable, Sendable {
    /// Stable unique asset identifier, also used by placeholders.
    public let id: String
    /// Relative packaged media path; absent for replacement slots.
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
    ///   - id: Stable unique asset identifier, also used by placeholders.
    ///   - mediaPath: Relative packaged media path; absent for replacement slots.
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
public struct SceneAssetLicense: Codable, Sendable {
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
        let root = try keys(JSONSerialization.jsonObject(with: data), ["assets"])
        guard let assets = root["assets"] as? [Any] else { throw SceneFile.Error.invalidResource }
        for asset in assets {
            let object = try keys(asset, ["id", "mediaPath", "title", "creators", "rightsHolders", "sourceUrl", "license", "credit", "modifications", "permissions"])
            if let license = object["license"], !(license is NSNull) { _ = try keys(license, ["spdxId", "url", "terms"]) }
            if let permissions = object["permissions"], !(permissions is NSNull) {
                let entries = try keys(permissions, ["liveStreaming", "monetizedStreaming", "archive", "templateRedistribution", "appBundling"])
                guard entries.values.allSatisfy({ ["allowed", "denied", "unknown", "conditional"].contains($0 as? String ?? "") }) else { throw SceneFile.Error.invalidResource }
            }
        }
        self = try JSONDecoder().decode(Self.self, from: data)
        guard self.assets.count <= 256, Set(self.assets.map(\.id)).count == self.assets.count, self.assets.allSatisfy({ !$0.id.isEmpty })
        else { throw SceneFile.Error.invalidResource }
    }

    func validate(resources: [String: Data]) throws {
        // Use the same strict decoder for programmatically supplied declarations.
        _ = try SceneRights(data: JSONEncoder().encode(self))
        guard assets.count <= 256, Set(assets.map(\.id)).count == assets.count,
            assets.allSatisfy({ !$0.id.isEmpty }) else { throw SceneFile.Error.invalidResource }
        for asset in assets {
            if let path = asset.mediaPath {
                guard path.hasPrefix("media/"), resources[String(path.dropFirst(6))] != nil else { throw SceneFile.Error.invalidResource }
            }
        }
    }

    /// Generates public copyable credits from this ledger, retaining license links and modifications.
    public var credits: String {
        assets.map { asset in
            [asset.title ?? asset.id, asset.creators?.joined(separator: ", "), asset.rightsHolders?.joined(separator: ", "),
             asset.credit, asset.sourceUrl, asset.license?.spdxId, asset.license?.url, asset.license?.terms,
             asset.modifications].compactMap { $0 }.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
}

extension SceneFile {
    /// Exports PNG templates using the caller's confirmed redistribution declarations.
    /// Only packaged PNGs with matching node IDs and media paths and explicit `allowed` are included.
    /// Other images become replacement slots. Unsupported payloads fail closed; this does not certify legal compliance.
    /// - Returns: A 0.2.0 ZIP with sanitized snapshot, public ledger, allowed PNGs and generated credits.
    /// - Throws: `invalidResource` for ambiguous references, unsupported node payloads or unsafe public URLs.
    ///   Serialization and archive size errors also propagate.
    public func sharedEncoded() throws -> Data {
        var included: [String: Data] = [:]
        var ledger: [SceneAssetRights] = []
        var visited = Set<String>()
        func publicURL(_ value: String?) throws {
            guard let value else { return }
            guard let url = URLComponents(string: value), url.scheme == "https", url.host != nil,
                url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { throw Error.invalidResource }
        }
        func publicText(_ value: String) throws {
            let range = NSRange(value.startIndex..., in: value)
            let paths = try NSRegularExpression(pattern: #"(^|[\s\"'(])(/|[A-Za-z]:[\\/]|\\\\)"#)
            guard paths.firstMatch(in: value, range: range) == nil else { throw Error.invalidResource }
            let urls = try NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9+.-]*://[^\s]+"#)
            for match in urls.matches(in: value, range: range) {
                if let range = Range(match.range, in: value) { try publicURL(String(value[range])) }
            }
        }
        // Attribution is explicitly public. Reject local paths and credential-bearing URLs even there.
        for asset in rights.assets {
            try publicURL(asset.sourceUrl)
            try publicURL(asset.license?.url)
            let strings = [asset.id, asset.title, asset.credit, asset.modifications, asset.license?.terms,
                           asset.license?.spdxId] + (asset.creators ?? []).map(Optional.some) + (asset.rightsHolders ?? []).map(Optional.some)
            for value in strings.compactMap({ $0 }) { try publicText(value) }
        }
        func transform(_ node: ScreenObjectSnapshot) throws -> ScreenObjectSnapshot {
            try publicText(node.id)
            guard !node.id.contains("/"), !node.id.contains("\\"), visited.insert(node.id).inserted else { throw Error.invalidResource }
            let children = try node.children.map(transform)
            var type = node.type
            var elements = node.elements
            if node.type == "image" || node.type == "asset" {
                guard node.children.isEmpty else { throw Error.invalidResource }
                let asset = rights.assets.first { $0.id == node.id }
                let source = node.elements["source"]
                if node.type == "image", node.elements.keys.allSatisfy({ $0 == "source" }),
                    let asset, asset.permissions?["templateRedistribution"] == "allowed",
                    let path = asset.mediaPath, path == source,
                    let bytes = resources[String(path.dropFirst(6))], bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
                    included[String(path.dropFirst(6))] = bytes
                    ledger.append(asset)
                } else {
                    type = "haishinkit.asset-placeholder"
                    elements = ["assetId": node.id]
                    if let asset {
                        ledger.append(.init(id: asset.id, title: asset.title, creators: asset.creators,
                            rightsHolders: asset.rightsHolders, sourceUrl: asset.sourceUrl, license: asset.license,
                            credit: asset.credit, modifications: asset.modifications, permissions: asset.permissions))
                    } else { ledger.append(.init(id: node.id)) }
                }
            } else if node.type == "haishinkit.asset-placeholder" {
                guard elements == ["assetId": node.id] else { throw Error.invalidResource }
                if let asset = rights.assets.first(where: { $0.id == node.id }) {
                    ledger.append(.init(id: asset.id, title: asset.title, creators: asset.creators,
                        rightsHolders: asset.rightsHolders, sourceUrl: asset.sourceUrl, license: asset.license,
                        credit: asset.credit, modifications: asset.modifications, permissions: asset.permissions))
                } else { ledger.append(.init(id: node.id)) }
            } else {
                // Unknown nodes may hide inline bytes, private URLs or references to excluded media.
                guard ["screen", "container"].contains(node.type), elements.isEmpty else { throw Error.invalidResource }
            }
            return .init(type: type, id: node.id, size: node.size, isVisible: node.isVisible,
                layoutMargin: node.layoutMargin, horizontalAlignment: node.horizontalAlignment,
                verticalAlignment: node.verticalAlignment, elements: elements, children: children, cornerRadius: node.cornerRadius)
        }
        let shared = try SceneFile(snapshot: transform(snapshot), resources: included, rights: .init(assets: ledger))
        return try shared.encoded(includeCredits: true)
    }
}
