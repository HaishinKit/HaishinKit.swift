import AVFoundation
import CryptoKit
import Foundation
import HaishinKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let haishinKitScene = UTType(exportedAs: "com.haishinkit.scene", conformingTo: .zip)
}

struct SceneFileError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The package contains an ordinary ScreenObjectSnapshot JSON and its local resources.
struct SceneFileDocument: FileDocument, Sendable {
    static var readableContentTypes: [UTType] { [.haishinKitScene, .json] }
    static var writableContentTypes: [UTType] { [.haishinKitScene] }
    let snapshot: ScreenObjectSnapshot
    let resources: [String: Data]

    init(snapshot: ScreenObjectSnapshot, resources: [String: Data]) throws {
        try Self.validate(snapshot, resources: resources)
        self.snapshot = snapshot
        self.resources = resources
    }

    init(configuration: ReadConfiguration) throws {
        try self.init(wrapper: configuration.file)
    }

    init(wrapper: FileWrapper) throws {
        guard wrapper.isRegularFile, let data = wrapper.regularFileContents else {
            throw SceneFileError(message: String(localized: "Open a portable .scene ZIP or snapshot JSON."))
        }
        let archive = try SceneFile(data: data)
        guard archive.rights.assets.isEmpty, archive.rights.scene == nil else {
            throw SceneFileError(message: "This editor cannot yet retain rights ledgers. Use the SceneFile library API to preserve this file.")
        }
        try self.init(snapshot: archive.snapshot, resources: archive.resources)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { try wrapper() }

    func wrapper() throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try SceneFile(snapshot: snapshot, resources: resources).encoded())
    }

    static func read(_ url: URL) throws -> Self { try Self(wrapper: FileWrapper(url: url, options: .immediate)) }

    static func safeFilename(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(47) && !name.utf8.contains(92) && !name.utf8.contains(58)
            && name.unicodeScalars.allSatisfy { $0.value != 0 }
    }

    static func mediaName(_ source: String) throws -> String {
        guard source.utf8.starts(with: "media/".utf8), safeFilename(String(decoding: source.utf8.dropFirst(6), as: UTF8.self)) else {
            throw SceneFileError(message: String(localized: "Media references must point to files inside this scene's media folder."))
        }
        return String(decoding: source.utf8.dropFirst(6), as: UTF8.self)
    }

    static func validate(_ root: ScreenObjectSnapshot, resources: [String: Data], allowMissingResources: Bool = false) throws {
        guard Set(resources.keys.map { $0.precomposedStringWithCanonicalMapping.lowercased().uppercased().lowercased().precomposedStringWithCanonicalMapping }).count == resources.count,
            resources.keys.allSatisfy(safeFilename), resources.count <= 256,
            resources.values.reduce(0, { $0 + $1.count }) <= SceneFile.maximumResourceBytes
        else {
            throw SceneFileError(message: String(localized: "Scene resources are invalid or exceed 128 MB."))
        }
        guard ["screen", "container"].contains(root.type), !root.id.isEmpty,
            (1...8192).contains(root.size.width), (1...8192).contains(root.size.height)
        else {
            throw SceneFileError(message: String(localized: "Use a screen or container with a canvas between 1 and 8192 pixels."))
        }
        var ids = Set<String>()
        var count = 0
        var webPixels = 0
        func visit(_ node: ScreenObjectSnapshot, depth: Int, parentWidth: Int, parentHeight: Int) throws {
            count += 1
            guard depth <= 16, count <= 256, !node.id.isEmpty, ids.insert(node.id).inserted,
                !node.type.isEmpty,
                (node.cornerRadius ?? 0).isFinite, (0...8192).contains(node.cornerRadius ?? 0),
                (0...8192).contains(node.size.width), (0...8192).contains(node.size.height),
                (0...2).contains(node.horizontalAlignment), (0...2).contains(node.verticalAlignment),
                [node.layoutMargin.top, node.layoutMargin.left, node.layoutMargin.bottom, node.layoutMargin.right].allSatisfy({
                    (-8192...8192).contains($0)
                })
            else {
                throw SceneFileError(message: String(localized: "The snapshot contains unsupported nodes, duplicate identifiers, or invalid layout values."))
            }
            let width = node.size.width == 0 ? max(0, parentWidth - node.layoutMargin.left - node.layoutMargin.right) : node.size.width
            let height = node.size.height == 0 ? max(0, parentHeight - node.layoutMargin.top - node.layoutMargin.bottom) : node.size.height
            if node.type == "webView" {
                let w = node.size.width == 0 && node.size.height == 0 ? 1280 : width
                let h = node.size.width == 0 && node.size.height == 0 ? 720 : height
                webPixels += w * h
                guard w <= 4096, h <= 4096, webPixels <= 8_388_608 else {
                    throw SceneFileError(message: String(localized: "Web page layers exceed the scene viewport limits."))
                }
            }
            if node.type == "text" {
                guard let size = Double(node.elements["fontSize"] ?? "32"), size.isFinite, (1...1024).contains(size) else {
                    throw SceneFileError(message: String(localized: "A text object's font size is invalid."))
                }
            }
            if node.type == "video", UInt8(node.elements["track"] ?? "0") == nil {
                throw SceneFileError(message: String(localized: "A capture input track is invalid."))
            }
            if node.type == "image" || node.type == "asset" {
                let source = node.elements["source"] ?? ""
                if !(node.type == "image" && source.hasPrefix("data:")) {
                    let name = try mediaName(source)
                    guard allowMissingResources || resources[name] != nil else {
                        throw SceneFileError(message: String(localized: "Missing scene media: \(name)"))
                    }
                }
            }
            let isCat = node.type == "lottie" && node.elements["sample"] == "cat"
            if (["video", "text", "image", "asset", "testSignal", "webView"].contains(node.type) || isCat), !node.children.isEmpty {
                throw SceneFileError(message: String(localized: "Only containers can contain child objects."))
            }
            for child in node.children { try visit(child, depth: depth + 1, parentWidth: width, parentHeight: height) }
        }
        try visit(root, depth: 0, parentWidth: root.size.width, parentHeight: root.size.height)
    }
}

/// Converts the editor's transient inspector state to the library's file format.
enum SceneSnapshotCodec {
    static func encode(_ snapshot: ScreenObjectSnapshot) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(snapshot)
    }

    static func node(_ layer: StudioLayer) throws -> ScreenObjectSnapshot {
        let basis = try layer.snapshotData.map { try JSONDecoder().decode(ScreenObjectSnapshot.self, from: $0) }
        let type: String
        switch layer.kind {
        case .input: type = "video"
        case .text: type = "text"
        case .image: type = "image"
        case .video: type = "asset"
        case .testSignal: type = TestSignalScreenObject.typeIdentifier
        case .webView: type = "webView"
        case .cat: type = "lottie"
        case .group: type = "container"
        case .unsupported: type = basis?.type ?? "unsupported"
        }
        if layer.kind == .unsupported, let basis { return basis }
        guard [layer.width, layer.height].allSatisfy({ $0.isFinite && (0...8192).contains($0) }),
            layer.absoluteLayout == false || [layer.x, layer.y].allSatisfy({ $0.isFinite && (-8192...8192).contains($0) }) else {
            throw SceneFileError(message: String(localized: "Object geometry is outside the scene file limits."))
        }
        var elements = basis?.elements ?? [:]
        elements["name"] = layer.name
        switch layer.kind {
        case .input:
            elements["track"] = String(layer.captureTrack)
            if basis == nil, elements["videoGravity"] == nil { elements["videoGravity"] = "resizeAspectFill" }
        case .text: elements.merge(["value": layer.text, "fontSize": String(layer.fontSize), "color": layer.color]) { _, value in value }
        case .image, .video:
            if let media = layer.media { elements["source"] = "media/" + media }
            if layer.kind == .image, let locked = layer.imageAspectRatioLocked { elements["preservesAspectRatio"] = String(locked) }
            if layer.kind == .video, basis == nil {
                elements["looping"] = "true"
                elements["videoGravity"] = "resizeAspectFill"
            }
        case .cat: elements["sample"] = "cat"
        case .webView:
            let settings = layer.webPageSettings
            elements.merge(["url": settings.url, "html": settings.html, "frameRate": String(settings.frameRate)]) { _, value in value }
        case .testSignal, .group, .unsupported: break
        }
        func pixelDimension(_ value: Double) -> Int {
            guard layer.keepsImageAspectRatio else { return Int(value) }
            // Preserve the enclosing fit box, without rounding floating-point noise up a pixel.
            return Int((value - 8 * value.ulp).rounded(.up))
        }
        return ScreenObjectSnapshot(
            type: type, id: layer.id, size: .init(width: pixelDimension(layer.width), height: pixelDimension(layer.height)), isVisible: layer.visible,
            layoutMargin: layer.absoluteLayout == false ? (basis?.layoutMargin ?? .init()) : .init(top: Int(layer.y), left: Int(layer.x)),
            horizontalAlignment: layer.absoluteLayout == false ? (basis?.horizontalAlignment ?? 0) : 0,
            verticalAlignment: layer.absoluteLayout == false ? (basis?.verticalAlignment ?? 0) : 0,
            elements: elements, children: basis?.children ?? [], cornerRadius: basis?.cornerRadius)
    }

    static func snapshot(_ scene: StudioScene) throws -> ScreenObjectSnapshot {
        let basis = try scene.snapshotData.map { try JSONDecoder().decode(ScreenObjectSnapshot.self, from: $0) }
        var elements = basis?.elements ?? [:]
        elements["name"] = scene.name
        return ScreenObjectSnapshot(
            type: basis?.type ?? "container", id: scene.id,
            size: .init(width: scene.canvasWidth ?? 1280, height: scene.canvasHeight ?? 720),
            isVisible: scene.rootVisible ?? basis?.isVisible ?? true, layoutMargin: basis?.layoutMargin ?? .init(),
            horizontalAlignment: basis?.horizontalAlignment ?? 0, verticalAlignment: basis?.verticalAlignment ?? 0,
            elements: elements, children: try scene.layers.map(node), cornerRadius: basis?.cornerRadius)
    }

    static func scene(_ snapshot: ScreenObjectSnapshot) throws -> StudioScene {
        let layers = try snapshot.children.map { node -> StudioLayer in
            let kind: StudioLayer.Kind
            switch node.type {
            case "video": kind = .input
            case "text": kind = .text
            case "image": kind = .image
            case "asset": kind = .video
            case TestSignalScreenObject.typeIdentifier: kind = .testSignal
            case "webView": kind = .webView
            case "lottie" where node.elements["sample"] == "cat": kind = .cat
            case "screen", "container": kind = .group
            default: kind = .unsupported
            }
            return StudioLayer(
                id: node.id, kind: kind, name: node.elements["name"] ?? (kind == .unsupported ? String(localized: "Unsupported (\(node.type))") : kind.title),
                x: Double(node.layoutMargin.left), y: Double(node.layoutMargin.top), width: Double(node.size.width),
                height: Double(node.size.height),
                visible: node.isVisible, text: node.elements["value"] ?? "", fontSize: Double(node.elements["fontSize"] ?? "32") ?? 32,
                color: node.elements["color"] ?? "#FFFFFFFF",
                media: [.image, .video].contains(kind) && (node.elements["source"] ?? "").hasPrefix("media/")
                    ? try SceneFileDocument.mediaName(node.elements["source"] ?? "") : nil,
                snapshotData: try encode(node), absoluteLayout: false,
                imageAspectRatioLocked: node.elements["preservesAspectRatio"].map { $0 != "false" })
        }
        return StudioScene(
            id: snapshot.id, name: snapshot.elements["name"] ?? String(localized: "Scene"), layers: layers,
            canvasWidth: snapshot.size.width, canvasHeight: snapshot.size.height, snapshotData: try encode(snapshot),
            rootVisible: snapshot.isVisible)
    }

    static func map(_ node: ScreenObjectSnapshot, transform: (ScreenObjectSnapshot) throws -> [String: String]) rethrows
        -> ScreenObjectSnapshot
    {
        try ScreenObjectSnapshot(
            type: node.type, id: node.id, size: node.size, isVisible: node.isVisible, layoutMargin: node.layoutMargin,
            horizontalAlignment: node.horizontalAlignment, verticalAlignment: node.verticalAlignment,
            elements: transform(node), children: node.children.map { try map($0, transform: transform) }, cornerRadius: node.cornerRadius)
    }

    static func sources(_ node: ScreenObjectSnapshot) -> Set<String> {
        var result = Set<String>()
        if ["image", "asset"].contains(node.type), let source = node.elements["source"], source.utf8.starts(with: "media/".utf8) {
            result.insert(String(decoding: source.utf8.dropFirst(6), as: UTF8.self))
        }
        for child in node.children { result.formUnion(sources(child)) }
        return result
    }

    static func containsUnsupported(_ node: ScreenObjectSnapshot) -> Bool {
        let supported = ["screen", "container", "video", "text", "image", "asset", "testSignal", "webView"].contains(node.type)
            || (node.type == "lottie" && node.elements["sample"] == "cat")
        return !supported
            || node.children.contains(where: containsUnsupported)
    }

    static func duplicate(_ layer: StudioLayer) throws -> StudioLayer {
        func copy(_ node: ScreenObjectSnapshot) -> ScreenObjectSnapshot {
            ScreenObjectSnapshot(
                type: node.type, id: "example-overlay-" + UUID().uuidString, size: node.size,
                isVisible: node.isVisible, layoutMargin: node.layoutMargin, horizontalAlignment: node.horizontalAlignment,
                verticalAlignment: node.verticalAlignment, elements: node.elements, children: node.children.map(copy),
                cornerRadius: node.cornerRadius)
        }
        let cloned = copy(try node(layer))
        var layer = layer
        layer.id = cloned.id
        layer.snapshotData = try encode(cloned)
        return layer
    }
}

/// Files, rather than UserDefaults-encoded editor models, are the persisted scene data.
enum SceneFileRepository {
    private static let mediaLock = NSLock()
    static func key(_ id: String) -> String { SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined() }
    static func url(id: String, directory: URL) -> URL { directory.appendingPathComponent(key(id)).appendingPathExtension("json") }
    static func mediaURL(id: String, root: URL) -> URL { root.appendingPathComponent(key(id), isDirectory: true) }

    static func resources(id: String, mediaDirectory: URL, names: Set<String>? = nil) throws -> [String: Data] {
        let directory = mediaURL(id: id, root: mediaDirectory)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [:] }
        var files: [String: Data] = [:]
        for url in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
            if let names, !names.contains(url.lastPathComponent) { continue }
            guard SceneFileDocument.safeFilename(url.lastPathComponent) else { throw SceneFileError(message: String(localized: "Invalid scene media name.")) }
            files[url.lastPathComponent] = try Data(contentsOf: url, options: .mappedIfSafe)
        }
        return files
    }

    static func document(_ scene: StudioScene, mediaDirectory: URL) throws -> SceneFileDocument {
        let snapshot = try SceneSnapshotCodec.snapshot(scene)
        return try SceneFileDocument(
            snapshot: snapshot,
            resources: resources(
                id: scene.id, mediaDirectory: mediaDirectory,
                names: SceneSnapshotCodec.containsUnsupported(snapshot) ? nil : SceneSnapshotCodec.sources(snapshot)))
    }

    static func materialize(_ document: SceneFileDocument, mediaDirectory: URL, id: String? = nil, sceneDirectory: URL? = nil) throws -> StudioScene {
        mediaLock.lock()
        defer { mediaLock.unlock() }
        var scene = try SceneSnapshotCodec.scene(document.snapshot)
        if let id { scene.id = id }
        while FileManager.default.fileExists(atPath: mediaURL(id: scene.id, root: mediaDirectory).path)
            || sceneDirectory.map({ FileManager.default.fileExists(atPath: url(id: scene.id, directory: $0).path) }) == true {
            scene.id = UUID().uuidString
        }
        let directory = mediaURL(id: scene.id, root: mediaDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            for (name, data) in document.resources { try data.write(to: directory.appendingPathComponent(name), options: .atomic) }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return scene
    }

    static func copyMedia(from sourceID: String, to destinationID: String, root: URL) throws {
        let source = mediaURL(id: sourceID, root: root)
        let destination = mediaURL(id: destinationID, root: root)
        if FileManager.default.fileExists(atPath: source.path) { try FileManager.default.copyItem(at: source, to: destination) }
    }
}

/// Serializes in-process writers and rejects stale edits instead of overwriting another window.
final class SceneSaveSession: @unchecked Sendable {
    private static let lock = NSLock()
    private var diskVersions: [String: Data] = [:]
    private var snapshots: [String: Data] = [:]

    func read(_ url: URL, mediaDirectory: URL) throws -> StudioScene {
        try Self.lock.withLock {
            let key = url.standardizedFileURL.path
            let data = try Data(contentsOf: url)
            let snapshot = try JSONDecoder().decode(ScreenObjectSnapshot.self, from: data)
            try SceneFileDocument.validate(snapshot, resources: [:], allowMissingResources: true)
            let scene = try SceneSnapshotCodec.scene(snapshot)
            diskVersions[key] = data
            snapshots[key] = try SceneSnapshotCodec.encode(SceneSnapshotCodec.snapshot(scene))
            return scene
        }
    }

    func save(_ scenes: [StudioScene], directory: URL) throws {
        try Self.lock.withLock {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for scene in scenes {
                let url = SceneFileRepository.url(id: scene.id, directory: directory)
                let key = url.standardizedFileURL.path
                let snapshot = try SceneSnapshotCodec.snapshot(scene)
                try SceneFileDocument.validate(snapshot, resources: [:], allowMissingResources: true)
                let data = try SceneSnapshotCodec.encode(snapshot)
                guard snapshots[key] != data else { continue }
                guard (try? Data(contentsOf: url)) == diskVersions[key] else {
                    throw SceneFileError(message: String(localized: "This scene was changed or deleted in another window. Reopen Publish before editing it."))
                }
                try data.write(to: url, options: .atomic)
                diskVersions[key] = data
                snapshots[key] = data
            }
        }
    }

    func delete(id: String, directory: URL, mediaDirectory: URL) throws {
        try Self.lock.withLock {
            let url = SceneFileRepository.url(id: id, directory: directory)
            let key = url.standardizedFileURL.path
            guard (try? Data(contentsOf: url)) == diskVersions[key] else {
                throw SceneFileError(message: String(localized: "This scene was changed in another window. Reopen Publish before deleting it."))
            }
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            let media = SceneFileRepository.mediaURL(id: id, root: mediaDirectory)
            if FileManager.default.fileExists(atPath: media.path) { try FileManager.default.removeItem(at: media) }
            diskVersions[key] = nil
            snapshots[key] = nil
        }
    }
}
