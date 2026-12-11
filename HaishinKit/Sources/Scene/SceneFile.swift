import Foundation
import CoreFoundation
import zlib

/// One scene entry, with a single-scene adapter for the portable collection archive.
/// Use SceneCollection for ordered multi-scene files. Logical references use ScreenObjectSnapshot.
public struct SceneFile: Sendable {
    /// Validation failures when reading or saving a scene.
    public enum Error: Swift.Error {
        /// Corrupt ZIP, missing required entry or malformed archive structure.
        case invalidFile
        /// The manifest format or version is not supported; the input must not be overwritten.
        case unsupportedVersion
        /// Invalid resource, unknown rights declaration or unsupported rights data.
        case invalidResource
        /// A JSON, archive or resource byte limit was exceeded.
        case sizeLimitExceeded
        /// A single-scene API was used to read a collection containing more than one scene.
        case multipleScenes
    }
    /// Maximum combined uncompressed media size, in bytes (128 MiB).
    public static let maximumResourceBytes = 128 * 1024 * 1024
    /// Portable scene hierarchy, with matching local media URLs converted to relative paths.
    public let snapshot: ScreenObjectSnapshot
    /// Scene-local media bytes keyed by logical flat filename, without the media/ prefix.
    public let resources: [String: Data]
    /// Public attribution ledger. Missing permissions are unknown, never permission to share.
    public let rights: SceneRights

    /// Creates a validated portable scene; missing declarations remain unknown.
    /// - Parameters:
    ///   - snapshot: Scene hierarchy; no renderer or device is required.
    ///   - resources: At most 256 flat filenames, totaling at most 128 MiB.
    ///   - rights: Public declarations; asset IDs must be unique and media paths must exist.
    /// - Throws: Validation, size or JSON encoding errors. No legal permission is inferred.
    public init(snapshot: ScreenObjectSnapshot, resources: [String: Data] = [:], rights: SceneRights) throws {
        try rights.validate(resources: resources)
        guard Set(resources.keys.map { $0.precomposedStringWithCanonicalMapping.lowercased().uppercased().lowercased().precomposedStringWithCanonicalMapping }).count == resources.count else { throw Error.invalidResource }
        guard resources.count <= 256, resources.keys.allSatisfy(Self.isResourceName) else { throw Error.invalidResource }
        guard resources.values.reduce(0, { $0 + $1.count }) <= Self.maximumResourceBytes else { throw Error.sizeLimitExceeded }
        func portable(_ node: ScreenObjectSnapshot) -> ScreenObjectSnapshot {
            var elements = node.elements
            if node.type == "image" || node.type == "asset", let source = elements["source"], let url = URL(string: source), url.isFileURL,
               let name = resources.keys.first(where: { $0 == url.lastPathComponent }) {
                elements["source"] = "media/" + name
            }
            return ScreenObjectSnapshot(type: node.type, id: node.id, size: node.size, isVisible: node.isVisible,
                layoutMargin: node.layoutMargin, horizontalAlignment: node.horizontalAlignment, verticalAlignment: node.verticalAlignment,
                elements: elements, children: node.children.map(portable), cornerRadius: node.cornerRadius)
        }
        let snapshot = portable(snapshot)
        func validate(_ node: ScreenObjectSnapshot) throws {
            if node.type == "image" || node.type == "asset" {
                let source = node.elements["source"] ?? ""
                if !(node.type == "image" && source.hasPrefix("data:")) {
                    guard source.utf8.starts(with: "media/".utf8), Self.isResourceName(String(decoding: source.utf8.dropFirst(6), as: UTF8.self)),
                        resources[String(decoding: source.utf8.dropFirst(6), as: UTF8.self)] != nil
                    else { throw Error.invalidResource }
                }
            }
            for child in node.children { try validate(child) }
        }
        try validate(snapshot)
        self.snapshot = snapshot
        self.resources = resources
        self.rights = rights
    }

    /// Creates a portable scene with an empty rights ledger, preserving the original initializer signature.
    /// - Parameters:
    ///   - snapshot: Scene hierarchy to retain.
    ///   - resources: Named media bytes, without the media/ prefix.
    /// - Throws: Invalid media, references or size limits.
    public init(snapshot: ScreenObjectSnapshot, resources: [String: Data] = [:]) throws {
        try self.init(snapshot: snapshot, resources: resources, rights: .init())
    }

    /// Reads a one-entry 0.2.0 collection, legacy single-scene ZIP or standalone snapshot JSON.
    /// Multi-entry archives fail with multipleScenes; use SceneCollection to retain them.

    /// - Parameter data: ZIP or UTF-8 JSON bytes. Legacy permissions default to unknown.
    /// - Throws: Unsupported versions, unknown rights, corrupt archives, invalid media or size errors.
    /// Decoding errors also propagate. Preserve rejected input rather than overwriting it.
    public init(data: Data) throws {
        if data.prefix(2) != Data([0x50, 0x4b]) {
            guard data.count <= 4 * 1024 * 1024 else { throw Error.sizeLimitExceeded }
            try Self.validateSnapshotJSON(data)
            try self.init(snapshot: JSONDecoder().decode(ScreenObjectSnapshot.self, from: data))
            return
        }
        let files = try SceneZIP.read(data)
        if try SceneCollection.isCollection(files) {
            let collection = try SceneCollection(files: files)
            guard collection.scenes.count == 1 else { throw Error.multipleScenes }
            self = collection.scenes[0]
            return
        }
        guard let json = files["scene.json"], json.count <= 4 * 1024 * 1024 else { throw Error.invalidFile }
        try Self.validateSnapshotJSON(json)
        var modern = false
        if let manifest = files["manifest.json"] {
            try SceneCollection.validateJSON(manifest)
            guard manifest.count <= 65_536, String(data: manifest, encoding: .utf8) != nil, !manifest.contains(0),
                let header = try JSONSerialization.jsonObject(with: manifest) as? [String: Any],
                header["format"] as? String == "haishinkit.scene" else { throw Error.unsupportedVersion }
            if let version = header["version"] as? String {
                guard version == "0.2.0" else { throw Error.unsupportedVersion }
                modern = true
            } else {
                guard let version = header["version"] as? NSNumber,
                    CFGetTypeID(version) != CFBooleanGetTypeID(), version.stringValue == "1",
                    !["d", "f"].contains(String(cString: version.objCType))
                else { throw Error.unsupportedVersion }
            }
        }
        if modern {
            guard files["rights.json"] != nil, String(data: json, encoding: .utf8) != nil, !json.contains(0)
            else { throw Error.invalidFile }
        }
        if let credits = files["CREDITS.txt"], credits.count > 4 * 1024 * 1024 { throw Error.sizeLimitExceeded }
        let rights = try files["rights.json"].map { try SceneRights(data: $0) } ?? SceneRights()
        var resources: [String: Data] = [:]
        for (path, contents) in files where path != "scene.json" && path != "manifest.json" && path != "rights.json" && path != "CREDITS.txt" {
            guard path.utf8.starts(with: "media/".utf8), Self.isResourceName(String(decoding: path.utf8.dropFirst(6), as: UTF8.self)) else { throw Error.invalidResource }
            resources[String(decoding: path.utf8.dropFirst(6), as: UTF8.self)] = contents
        }
        try self.init(snapshot: JSONDecoder().decode(ScreenObjectSnapshot.self, from: json), resources: resources, rights: rights)
    }

    private static func validateSnapshotJSON(_ data: Data) throws {
        try SceneCollection.validateJSON(data)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Error.invalidFile }
        try SceneCollection.validateSnapshotKeys(object)
    }

    /// Saves a portable 0.2.0 scene, preserving all supplied media, nodes and rights.
    /// Permission declarations never filter resources or replace nodes. PAG, Lottie and
    /// unsupported media are retained as bytes; playback support is a separate concern.
    /// - Parameter includeCredits: Generate UTF-8 public credits from the ledger.
    /// - Returns: A one-entry SceneCollection ZIP with embedded rights and shared physical media.
    /// - Throws: A validation or size limit error.
    public func encoded(includeCredits: Bool) throws -> Data {
        try SceneCollection(scenes: [self]).encoded(includeCredits: includeCredits)
    }

    /// Saves all supplied media and rights without generating credits, preserving the original method signature.
    /// - Returns: Portable 0.2.0 ZIP bytes.
    /// - Throws: A validation or size limit error.
    public func encoded() throws -> Data { try encoded(includeCredits: false) }

    private static func isResourceName(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.utf8.contains(47) && !value.utf8.contains(92) && !value.utf8.contains(58)
            && !value.utf8.contains(0)
    }
}

/// Store output keeps already-compressed images/video cheap; input also supports Java ZIP's DEFLATE/data descriptors.
enum SceneZIP {
    private static let maximumBytes = SceneFile.maximumResourceBytes + 8 * 1024 * 1024

    static func validateForWriting(_ files: [String: Data]) throws {
        guard files.count <= 260 else { throw SceneFile.Error.sizeLimitExceeded }
        var total = 22
        for (name, bytes) in files {
            let length = name.utf8.count
            guard length <= Int(UInt16.max), bytes.count <= maximumBytes else { throw SceneFile.Error.sizeLimitExceeded }
            let cost = 76 + 2 * length + bytes.count
            guard cost <= maximumBytes - total else { throw SceneFile.Error.sizeLimitExceeded }
            total += cost
        }
    }

    static func write(_ files: [String: Data]) throws -> Data {
        try validateForWriting(files)
        var output = Data()
        var central = Data()
        for name in files.keys.sorted() {
            let bytes = files[name]!
            let filename = Data(name.utf8)
            guard filename.count <= Int(UInt16.max), output.count <= maximumBytes else { throw SceneFile.Error.sizeLimitExceeded }
            let offset = UInt32(output.count)
            let crc = checksum(bytes)
            output.put32(0x0403_4b50)
            output.put16(20)
            output.put16(0x0800)
            output.put16(0)
            output.put16(0)
            output.put16(0)
            output.put32(crc)
            output.put32(UInt32(bytes.count))
            output.put32(UInt32(bytes.count))
            output.put16(UInt16(filename.count))
            output.put16(0)
            output.append(filename)
            output.append(bytes)
            central.put32(0x0201_4b50)
            central.put16(20)
            central.put16(20)
            central.put16(0x0800)
            central.put16(0)
            central.put16(0)
            central.put16(0)
            central.put32(crc)
            central.put32(UInt32(bytes.count))
            central.put32(UInt32(bytes.count))
            central.put16(UInt16(filename.count))
            central.put16(0)
            central.put16(0)
            central.put16(0)
            central.put16(0)
            central.put32(0)
            central.put32(offset)
            central.append(filename)
        }
        let offset = UInt32(output.count)
        output.append(central)
        output.put32(0x0605_4b50)
        output.put16(0)
        output.put16(0)
        output.put16(UInt16(files.count))
        output.put16(UInt16(files.count))
        output.put32(UInt32(central.count))
        output.put32(offset)
        output.put16(0)
        guard output.count <= maximumBytes else { throw SceneFile.Error.sizeLimitExceeded }
        return output
    }

    static func read(_ data: Data) throws -> [String: Data] {
        guard data.count >= 22, data.count <= maximumBytes else { throw SceneFile.Error.sizeLimitExceeded }
        var end: Int?
        for position in stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1) {
            if data.get32(position) == 0x0605_4b50, position + 22 + Int(data.get16(position + 20)) == data.count {
                end = position
                break
            }
        }
        guard let end, data.get16(end + 4) == 0, data.get16(end + 6) == 0,
            data.get16(end + 8) == data.get16(end + 10)
        else { throw SceneFile.Error.invalidFile }
        let count = Int(data.get16(end + 10))
        let centralSize = Int(data.get32(end + 12))
        let centralStart = Int(data.get32(end + 16))
        guard count <= 260, centralStart + centralSize == end else { throw SceneFile.Error.invalidFile }
        var cursor = centralStart
        var files: [String: Data] = [:]
        var names = Set<Data>()
        var mediaBytes = 0
        var total = 0
        for _ in 0..<count {
            guard cursor + 46 <= end, data.get32(cursor) == 0x0201_4b50 else { throw SceneFile.Error.invalidFile }
            let flags = data.get16(cursor + 8)
            let method = data.get16(cursor + 10)
            let crc = data.get32(cursor + 16)
            let packed = Int(data.get32(cursor + 20))
            let size = Int(data.get32(cursor + 24))
            let nameSize = Int(data.get16(cursor + 28))
            let extra = Int(data.get16(cursor + 30))
            let comment = Int(data.get16(cursor + 32))
            let local = Int(data.get32(cursor + 42))
            let next = cursor + 46 + nameSize + extra + comment
            total += size
            guard flags & 1 == 0, method == 0 || method == 8, next <= end, total <= maximumBytes,
                data.get16(cursor + 34) == 0, data.get32(cursor + 38) >> 16 & 0xf000 != 0xa000,
                let name = String(data: data.segment(cursor + 46, nameSize), encoding: .utf8),
                !name.utf8.starts(with: [47]), !name.utf8.contains(92), !name.utf8.contains(0),
                !name.utf8.split(separator: 47).contains(where: { Array($0) == [46, 46] }), names.insert(Data(name.utf8)).inserted, files[name] == nil,
                local + 30 <= centralStart, data.get32(local) == 0x0403_4b50, data.get16(local + 6) & 1 == 0,
                data.get16(local + 8) == method
            else { throw SceneFile.Error.invalidFile }
            let localName = Int(data.get16(local + 26))
            let localExtra = Int(data.get16(local + 28))
            let payload = local + 30 + localName + localExtra
            guard payload + packed <= centralStart, localName == nameSize,
                data.segment(local + 30, localName) == Data(name.utf8)
            else { throw SceneFile.Error.invalidFile }
            let limit: Int
            switch name {
            case "scene.json": limit = 8 * 1024 * 1024
            case "manifest.json": limit = 65_536
            case "rights.json", "CREDITS.txt": limit = 4 * 1024 * 1024
            case "media/": limit = 0
            default:
                guard name.utf8.starts(with: "media/".utf8) else { throw SceneFile.Error.invalidFile }
                limit = SceneFile.maximumResourceBytes - mediaBytes
                mediaBytes += size
            }
            guard size <= limit else { throw SceneFile.Error.sizeLimitExceeded }
            let compressed = data.segment(payload, packed)
            let bytes: Data
            if method == 0 {
                guard size == packed else { throw SceneFile.Error.invalidFile }
                bytes = compressed
            } else {
                bytes = try inflate(compressed, size: size)
            }
            guard checksum(bytes) == crc else { throw SceneFile.Error.invalidFile }
            if name.hasSuffix("/") {
                guard name == "media/", size == 0 else { throw SceneFile.Error.invalidFile }
            } else {
                files[name] = bytes
            }
            cursor = next
        }
        guard cursor == end else { throw SceneFile.Error.invalidFile }
        return files
    }

    private static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(data.count))) }
    }

    private static func inflate(_ data: Data, size: Int) throws -> Data {
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw SceneFile.Error.invalidFile
        }
        defer { inflateEnd(&stream) }
        var output = Data(count: max(1, size))
        let status = data.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(data.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(destination.count)
                return zlib.inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_out == size, stream.total_in == data.count else {
            throw SceneFile.Error.invalidFile
        }
        return Data(output.prefix(size))
    }
}

extension Data {
    fileprivate mutating func put16(_ value: UInt16) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
    fileprivate mutating func put32(_ value: UInt32) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
    fileprivate func get16(_ offset: Int) -> UInt16 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self).littleEndian }
    }
    fileprivate func get32(_ offset: Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self).littleEndian }
    }
    fileprivate func segment(_ offset: Int, _ count: Int) -> Data { Data(dropFirst(offset).prefix(count)) }
}
