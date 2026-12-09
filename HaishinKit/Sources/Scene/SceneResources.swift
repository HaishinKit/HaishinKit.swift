import Foundation

/// Resources and asset declarations owned by one scene object, independent of its type.
/// The provider serializes references in its elements as media/<filename>.
public struct SceneResources: Sendable {
    /// Original media bytes keyed by flat filename, without the media/ prefix.
    public let resources: [String: Data]
    /// Optional asset declarations. Composition authorship belongs to SceneRights.scene.
    public let assets: [SceneAssetRights]

    /// Creates an object's contribution; capture validates the complete merged result.
    /// - Parameters:
    ///   - resources: Named bytes for images, animations, fonts or other dependencies.
    ///   - assets: Stable IDs and public attribution; mediaPath references merged resources.
    public init(resources: [String: Data] = [:], assets: [SceneAssetRights] = []) {
        self.resources = resources
        self.assets = assets
    }
}

/// Opt-in resource export for ScreenObject subclasses, including application-defined types.
/// Capture invokes providers on ScreenActor for the root and every container descendant.
/// Prepare bytes ahead of capture; this synchronous callback must not mutate the hierarchy.
@ScreenActor
public protocol SceneResourceProvider: AnyObject {
    /// Supplies this object's media and declarations without an app-side type switch.
    /// Custom elements must use ZIP-relative references to the returned filenames.
    /// - Returns: All required dependencies, without media type or permission filtering.
    /// - Throws: Any failure to obtain required bytes. Capture propagates it without output.
    func sceneResources() throws -> SceneResources
}

extension SceneFile {
    /// Captures a live hierarchy and collects each SceneResourceProvider contribution.
    /// Equal filenames/bytes and asset IDs/declarations are deduplicated; conflicts fail.
    /// - Parameters:
    ///   - screenObject: Root to capture on ScreenActor. Providers must not mutate the tree.
    ///   - resources: Loaded/additional bytes to retain, including opaque resources.
    ///   - rights: Composition authorship and loaded/additional asset declarations to retain.
    /// - Returns: A portable scene for encoded(includeCredits:), without per-type resource collection.
    /// - Throws: Provider errors, conflicts, cycles, invalid resources/rights or size limits.
    /// Capture does not inspect arbitrary fields or fetch URLs. When recapturing imported
    /// unsupported nodes, pass the loaded resources and rights through.
    @ScreenActor
    public static func capture(
        _ screenObject: ScreenObject, resources: [String: Data] = [:], rights: SceneRights = .init()
    ) throws -> SceneFile {
        var media: [String: Data] = [:]
        var assets: [SceneAssetRights] = []
        var byID: [Data: SceneAssetRights] = [:]
        var visited = Set<ObjectIdentifier>()
        var total = 0
        let declarationEncoder = JSONEncoder()
        declarationEncoder.outputFormatting = [.sortedKeys]
        func mergeMedia(_ contribution: [String: Data]) throws {
            for (name, bytes) in contribution {
                if let existing = media[name] {
                    guard media.keys.contains(where: { $0.utf8.elementsEqual(name.utf8) }), existing == bytes else { throw Error.invalidResource }
                    continue
                }
                guard media.count < 256 else { throw Error.invalidResource }
                guard bytes.count <= maximumResourceBytes - total else { throw Error.sizeLimitExceeded }
                total += bytes.count
                media[name] = bytes
            }
        }
        for asset in rights.assets {
            guard byID[Data(asset.id.utf8)] == nil else { throw Error.invalidResource }
            byID[Data(asset.id.utf8)] = asset
            assets.append(asset)
        }
        try mergeMedia(resources)
        func visit(_ object: ScreenObject) throws {
            guard visited.insert(ObjectIdentifier(object)).inserted else { throw Error.invalidResource }
            if let provider = object as? any SceneResourceProvider {
                let contribution = try provider.sceneResources()
                try mergeMedia(contribution.resources)
                for asset in contribution.assets {
                    if let existing = byID[Data(asset.id.utf8)] {
                        guard try declarationEncoder.encode(existing) == declarationEncoder.encode(asset) else { throw Error.invalidResource }
                    } else {
                        byID[Data(asset.id.utf8)] = asset
                        assets.append(asset)
                    }
                }
            }
            if let container = object as? ScreenObjectContainer {
                for child in container.children { try visit(child) }
            }
        }
        try visit(screenObject)
        return try SceneFile(snapshot: ScreenObjectSnapshotFactory().make(screenObject), resources: media,
            rights: .init(assets: assets, scene: rights.scene))
    }
}
