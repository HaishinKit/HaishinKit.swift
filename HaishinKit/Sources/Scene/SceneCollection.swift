import CoreFoundation
import CryptoKit
import Foundation

/// One portable `.scene` archive containing ordered scenes and a selected index.
/// Each scene owns its logical resource names and rights. Equal bytes and extensions
/// share physical media without rewriting snapshots or merging attribution.
public struct SceneCollection: Sendable {
    /// Ordered scene entries. Asset identifiers are scoped to each entry's ledger.
    public let scenes: [SceneFile]
    /// Zero-based selected scene index, always within `scenes.indices`.
    public let selectedIndex: Int

    /// Creates a collection and validates its complete archive plan.
    /// - Parameters:
    ///   - scenes: 1...256 scenes with nonempty, UTF-8-distinct scene IDs.
    ///   - selectedIndex: Zero-based selected scene index. Defaults to the first scene.
    /// - Throws: Invalid selection, duplicate IDs, resources, metadata or archive limits.
    /// Logical media is counted for every scene/name, even when physical bytes are shared.
    public init(scenes: [SceneFile], selectedIndex: Int = 0) throws {
        guard (1...256).contains(scenes.count), scenes.indices.contains(selectedIndex),
            scenes.allSatisfy({ !$0.snapshot.id.isEmpty }),
            Set(scenes.map { Data($0.snapshot.id.utf8) }).count == scenes.count else { throw SceneFile.Error.invalidFile }
        self.scenes = scenes
        self.selectedIndex = selectedIndex
        _ = try archiveFiles(includeCredits: false)
    }

    /// Reads a collection, or wraps a supported legacy single-scene input.
    /// - Parameter data: ZIP bytes, or a legacy standalone snapshot JSON.
    /// - Throws: Unknown formats/metadata, invalid references/digests, corruption or limits.
    /// The unreleased Studio-specific collection manifest is not a standard SDK format.
    public init(data: Data) throws {
        if data.prefix(2) == Data([0x50, 0x4b]) {
            let files = try SceneZIP.read(data)
            if try Self.isCollection(files) { try self.init(files: files); return }
        }
        try self.init(scenes: [SceneFile(data: data)])
    }

    /// Saves all scenes with shared physical media using format `haishinkit.scene` 0.2.0.
    /// - Parameter includeCredits: Generate optional UTF-8 credits, grouped by scene order.
    /// - Returns: ZIP bytes with a real `scenes` array, logical maps and per-scene rights.
    /// - Throws: Invalid declarations, conflicts, encoding failures or archive limits.
    /// No permission declaration filters media. Hashes address bytes for deduplication;
    /// they do not authenticate an author or provide signatures/DRM.
    public func encoded(includeCredits: Bool = false) throws -> Data {
        try SceneZIP.write(archiveFiles(includeCredits: includeCredits))
    }

    static func isCollection(_ files: [String: Data]) throws -> Bool {
        guard let data = files["scene.json"], data.count <= 8 * 1024 * 1024 else { throw SceneFile.Error.sizeLimitExceeded }
        try validateJSON(data)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw SceneFile.Error.invalidFile }
        return object["scenes"] != nil || object["selectedIndex"] != nil
    }

    init(files: [String: Data]) throws {
        if let manifest = files["manifest.json"] { try Self.validateJSON(manifest) }
        guard let manifest = files["manifest.json"], manifest.count <= 65_536,
            String(data: manifest, encoding: .utf8) != nil, !manifest.contains(0),
            let header = try JSONSerialization.jsonObject(with: manifest) as? [String: Any],
            Set(header.keys) == ["format", "version"], header["format"] as? String == "haishinkit.scene",
            header["version"] as? String == "0.2.0" else { throw SceneFile.Error.unsupportedVersion }
        guard let data = files["scene.json"], data.count <= 8 * 1024 * 1024,
            String(data: data, encoding: .utf8) != nil, !data.contains(0) else { throw SceneFile.Error.invalidFile }
        if let credits = files["CREDITS.txt"] {
            guard credits.count <= 4 * 1024 * 1024, String(data: credits, encoding: .utf8) != nil else { throw SceneFile.Error.invalidFile }
        }
        try Self.validateJSON(data)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let index = object["selectedIndex"] as? NSNumber, CFGetTypeID(index) != CFBooleanGetTypeID(),
            !["d", "f"].contains(String(cString: index.objCType)) else { throw SceneFile.Error.invalidFile }
        if let entries = object["scenes"] as? [[String: Any]] {
            for entry in entries { try Self.validateSnapshotKeys(entry, entry: true) }
        }
        let content = try JSONDecoder().decode(Content.self, from: data)
        guard (1...256).contains(content.scenes.count) else { throw SceneFile.Error.invalidFile }
        var used: Set<String> = ["manifest.json", "scene.json"]
        if files["CREDITS.txt"] != nil { used.insert("CREDITS.txt") }
        var verified = Set<String>()
        var logicalBytes = 0
        var scenes: [SceneFile] = []
        for entry in content.scenes {
            var resources: [String: Data] = [:]
            for (name, path) in entry.resources {
                guard let bytes = files[path], path == Self.mediaPath(name: name, bytes: bytes),
                    bytes.count <= SceneFile.maximumResourceBytes - logicalBytes else { throw SceneFile.Error.invalidResource }
                logicalBytes += bytes.count
                resources[name] = bytes
                used.insert(path)
                verified.insert(path)
            }
            scenes.append(try SceneFile(snapshot: entry.snapshot, resources: resources, rights: entry.rights))
        }
        guard verified.count <= 256, used == Set(files.keys) else { throw SceneFile.Error.invalidResource }
        try self.init(scenes: scenes, selectedIndex: content.selectedIndex)
    }

    private func archiveFiles(includeCredits: Bool) throws -> [String: Data] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var files: [String: Data] = [:]
        var entries: [Entry] = []
        var logicalBytes = 0
        var metadataBytes = 0
        for scene in scenes {
            let validated = try SceneFile(snapshot: scene.snapshot, resources: scene.resources, rights: scene.rights)
            guard try encoder.encode(validated.snapshot).count <= 4 * 1024 * 1024,
                try encoder.encode(validated.rights).count <= 4 * 1024 * 1024 else { throw SceneFile.Error.sizeLimitExceeded }
            var map: [String: String] = [:]
            for (name, bytes) in validated.resources {
                guard bytes.count <= SceneFile.maximumResourceBytes - logicalBytes else { throw SceneFile.Error.sizeLimitExceeded }
                logicalBytes += bytes.count
                let path = Self.mediaPath(name: name, bytes: bytes)
                if let existing = files[path], existing != bytes { throw SceneFile.Error.invalidResource }
                files[path] = bytes
                guard files.count <= 256 else { throw SceneFile.Error.sizeLimitExceeded }
                map[name] = path
            }
            let entry = Entry(snapshot: validated.snapshot, resources: map, rights: validated.rights)
            metadataBytes += try encoder.encode(entry).count + 1
            guard metadataBytes <= 8 * 1024 * 1024 else { throw SceneFile.Error.sizeLimitExceeded }
            entries.append(entry)
        }
        let content = try encoder.encode(Content(selectedIndex: selectedIndex, scenes: entries))
        guard content.count <= 8 * 1024 * 1024 else { throw SceneFile.Error.sizeLimitExceeded }
        try Self.validateJSON(content)
        files["scene.json"] = content
        files["manifest.json"] = Data(#"{"format":"haishinkit.scene","version":"0.2.0"}"#.utf8)
        if includeCredits {
            let text = scenes.enumerated().map { "Scene \($0.offset + 1) [\($0.element.snapshot.id)]\n" + $0.element.rights.credits }.joined(separator: "\n\n")
            let credits = Data(text.utf8)
            guard credits.count <= 4 * 1024 * 1024 else { throw SceneFile.Error.sizeLimitExceeded }
            files["CREDITS.txt"] = credits
        }
        try SceneZIP.validateForWriting(files)
        return files
    }

    private static func mediaPath(name: String, bytes: Data) -> String {
        let suffix = name.utf8.split(separator: 46, omittingEmptySubsequences: false).last ?? []
        let lowered = suffix.map { (65...90).contains($0) ? $0 + 32 : $0 }
        let valid = name.utf8.contains(46) && (1...16).contains(lowered.count)
            && lowered.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
        let ext = valid ? String(decoding: lowered, as: UTF8.self) : "bin"
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return "media/" + digest + "." + ext
    }

    // Validate before a platform parser can collapse duplicate keys or recurse deeply.
    // String equality also rejects canonically equivalent keys without rewriting them.
    static func validateJSON(_ data: Data) throws {
        let bytes = Array(data)
        var stack: [(opener: UInt8, keys: Set<String>)] = []
        var cursor = 0
        while cursor < bytes.count {
            let byte = bytes[cursor]
            if byte == 34 {
                let start = cursor
                cursor += 1
                var closed = false
                while cursor < bytes.count {
                    if bytes[cursor] == 92 { cursor += 2; continue }
                    if bytes[cursor] == 34 { cursor += 1; closed = true; break }
                    cursor += 1
                }
                guard closed else { throw SceneFile.Error.invalidFile }
                var next = cursor
                while next < bytes.count, [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
                if next < bytes.count, bytes[next] == 58 {
                    guard !stack.isEmpty, stack[stack.count - 1].opener == 123 else { throw SceneFile.Error.invalidFile }
                    let key = try JSONDecoder().decode(String.self, from: Data(bytes[start..<cursor]))
                    guard stack[stack.count - 1].keys.insert(key).inserted else { throw SceneFile.Error.invalidFile }
                }
                continue
            }
            if byte == 123 || byte == 91 {
                guard stack.count < 256 else { throw SceneFile.Error.invalidFile }
                stack.append((byte, []))
            } else if byte == 125 || byte == 93 {
                guard let frame = stack.popLast(), frame.opener == (byte == 125 ? 123 : 91) else { throw SceneFile.Error.invalidFile }
            }
            cursor += 1
        }
        guard stack.isEmpty else { throw SceneFile.Error.invalidFile }
    }

    private static func validateSnapshotKeys(_ object: [String: Any], entry: Bool = false) throws {
        var allowed: Set<String> = ["type", "id", "size", "isVisible", "layoutMargin", "horizontalAlignment", "verticalAlignment", "elements", "children", "cornerRadius"]
        if entry { allowed.formUnion(["resources", "rights"]) }
        guard Set(object.keys).isSubset(of: allowed) else { throw SceneFile.Error.invalidFile }
        for (field, keys) in [("size", Set(["width", "height"])), ("layoutMargin", Set(["top", "left", "bottom", "right"]))] {
            if let value = object[field] as? [String: Any] {
                guard Set(value.keys).isSubset(of: keys) else { throw SceneFile.Error.invalidFile }
            }
        }
        if let children = object["children"] as? [[String: Any]] {
            for child in children { try validateSnapshotKeys(child) }
        }
    }

    private struct Content: Codable {
        let selectedIndex: Int
        let scenes: [Entry]
        private enum CodingKeys: String, CodingKey { case selectedIndex, scenes }
        init(selectedIndex: Int, scenes: [Entry]) { self.selectedIndex = selectedIndex; self.scenes = scenes }
        init(from decoder: any Decoder) throws {
            try checkKeys(decoder, ["selectedIndex", "scenes"])
            let values = try decoder.container(keyedBy: CodingKeys.self)
            selectedIndex = try values.decode(Int.self, forKey: .selectedIndex)
            scenes = try values.decode([Entry].self, forKey: .scenes)
        }
    }

    private struct Entry: Codable {
        let snapshot: ScreenObjectSnapshot
        let resources: [String: String]
        let rights: SceneRights
        private enum CodingKeys: String, CodingKey { case resources, rights }
        init(snapshot: ScreenObjectSnapshot, resources: [String: String], rights: SceneRights) {
            self.snapshot = snapshot; self.resources = resources; self.rights = rights
        }
        init(from decoder: any Decoder) throws {
            try checkKeys(decoder, ["type", "id", "size", "isVisible", "layoutMargin", "horizontalAlignment", "verticalAlignment", "elements", "children", "cornerRadius", "resources", "rights"])
            snapshot = try ScreenObjectSnapshot(from: decoder)
            let values = try decoder.container(keyedBy: CodingKeys.self)
            resources = try values.decode([String: String].self, forKey: .resources)
            rights = try values.decode(SceneRights.self, forKey: .rights)
        }
        func encode(to encoder: any Encoder) throws {
            try snapshot.encode(to: encoder)
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(resources, forKey: .resources)
            try values.encode(rights, forKey: .rights)
        }
    }

    private struct Key: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    private static func checkKeys(_ decoder: any Decoder, _ allowed: Set<String>) throws {
        guard Set(try decoder.container(keyedBy: Key.self).allKeys.map(\.stringValue)).isSubset(of: allowed) else { throw SceneFile.Error.invalidFile }
    }
}
