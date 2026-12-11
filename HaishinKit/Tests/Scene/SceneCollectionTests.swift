import Foundation
import Testing
@testable import HaishinKit

@Suite struct SceneCollectionTests {
    private func scene(_ id: String, bytes: Data = Data([1, 2]), title: String = "作者 🕒", permission: String = "unknown") throws -> SceneFile {
        try SceneFile(snapshot: .init(type: "future.timer", id: id, size: .init(width: 40, height: 30),
            elements: ["clockImage": "media/背景.png", "opaque": "unchanged"]),
            resources: ["背景.png": bytes, "alias.PNG": bytes, "same.bin": bytes],
            rights: .init(assets: [.init(id: "clock", mediaPath: "media/背景.png", title: title,
                license: .init(url: "https://example.org/terms", terms: "Keep per-scene terms"), modifications: id,
                permissions: ["templateRedistribution": permission])], scene: .init(creators: [id])))
    }
    private func content(_ files: [String: Data]) throws -> [String: Any] {
        let data = try #require(files["scene.json"])
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    private func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) }

    @Test func sharedMediaRetainsDistinctSceneRightsAndOpaqueReferences() throws {
        let a = try scene("a", permission: "denied")
        let b = try scene("b", bytes: Data([3, 4]), title: "別の作者", permission: "conditional")
        let collection = try SceneCollection(scenes: [a, b], selectedIndex: 1)
        let encoded = try collection.encoded(includeCredits: true)
        let files = try SceneZIP.read(encoded)
        let root = try content(files)
        let entries = try #require(root["scenes"] as? [[String: Any]])
        #expect(root["selectedIndex"] as? Int == 1)
        #expect(entries.count == 2 && entries[0]["snapshot"] == nil)
        #expect(files["rights.json"] == nil)
        let mapA = try #require(entries[0]["resources"] as? [String: String])
        let mapB = try #require(entries[1]["resources"] as? [String: String])
        #expect(mapA["背景.png"] == mapA["alias.PNG"])
        #expect(mapA["背景.png"] != mapA["same.bin"])
        #expect(mapA["背景.png"] != mapB["背景.png"])
        #expect(files.keys.filter { $0.hasPrefix("media/") }.count == 4)
        let restored = try SceneCollection(data: encoded)
        #expect(restored.selectedIndex == 1)
        #expect(restored.scenes.map(\.snapshot.id) == ["a", "b"])
        #expect(restored.scenes[0].snapshot.elements == a.snapshot.elements)
        #expect(restored.scenes[1].resources == b.resources)
        #expect(restored.scenes[0].rights.assets[0].permissions?["templateRedistribution"] == "denied")
        #expect(restored.scenes[1].rights.assets[0].permissions?["templateRedistribution"] == "conditional")
        let creditsData = try #require(files["CREDITS.txt"])
        let credits = try #require(String(data: creditsData, encoding: .utf8))
        #expect(credits.contains("Scene 1 [a]") && credits.contains("Scene 2 [b]") && credits.contains("別の作者"))
    }

    @Test func canonicallyEquivalentResourceKeysAreRejected() throws {
        let file = try SceneFile(snapshot: .init(type: "custom", id: "unicode", size: .init(width: 1, height: 1)), resources: ["e\u{301}\u{327}.png": Data([1])])
        var files = try SceneZIP.read(file.encoded())
        let root = try content(files)
        let entries = try #require(root["scenes"] as? [[String: Any]])
        let map = try #require(entries[0]["resources"] as? [String: String])
        let path = try #require(map.values.first)
        let sceneData = try #require(files["scene.json"])
        let text = try #require(String(data: sceneData, encoding: .utf8))
        let duplicate = #""resources":{"e\u0327\u0301.png":""# + path + #"","#
        files["scene.json"] = Data(text.replacingOccurrences(of: #""resources":{"#, with: duplicate).utf8)
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(files)) }
    }

    @Test func canonicallyEquivalentLegacyZIPNamesAreRejected() throws {
        let file = try scene("legacy")
        let files = ["scene.json": try JSONEncoder().encode(file.snapshot), "media/xxxxx.png": Data([1]), "media/yyyyy.png": Data([2])]
        var archive = try SceneZIP.write(files)
        for (old, replacement) in [("media/xxxxx.png", "media/e\u{301}\u{327}.png"), ("media/yyyyy.png", "media/e\u{327}\u{301}.png")] {
            let needle = Data(old.utf8)
            while let range = archive.range(of: needle) { archive.replaceSubrange(range, with: Data(replacement.utf8)) }
        }
        #expect(throws: (any Error).self) { try SceneFile(data: archive) }
    }

    @Test func duplicateKeysAndExcessiveJSONDepthAreRejected() throws {
        let original = try SceneZIP.read(scene("a").encoded())
        let data = try #require(original["scene.json"])
        let text = try #require(String(data: data, encoding: .utf8))
        let invalid = [
            text.replacingOccurrences(of: #""selectedIndex":0"#, with: #""selectedIndex":0,"selectedIndex":0"#),
            text.replacingOccurrences(of: #""templateRedistribution":"unknown""#, with: #""templateRedistribution":"denied","templateRedistribution":"allowed""#),
            text.replacingOccurrences(of: #""selectedIndex":0"#, with: #""selectedIndex":"# + String(repeating: "[", count: 10_000) + "0" + String(repeating: "]", count: 10_000)),
            text.replacingOccurrences(of: #""selectedIndex":0"#, with: #""selectedIndex":1e0"#),
            text.replacingOccurrences(of: #""selectedIndex":0"#, with: #""selectedIndex":01"#)
        ]
        for value in invalid {
            var files = original; files["scene.json"] = Data(value.utf8)
            let bytes = try SceneZIP.write(files)
            #expect(throws: (any Error).self) { try SceneCollection(data: bytes) }
            #expect(throws: (any Error).self) { try SceneFile(data: bytes) }
        }
        // Braces and escaped quotes inside opaque strings do not increase nesting.
        let escaped = String(repeating: "[{}]\\\"", count: 300)
        let file = try SceneFile(snapshot: .init(type: "custom", id: "escaped", size: .init(width: 1, height: 1), elements: ["opaque": escaped]))
        #expect(try SceneCollection(data: file.encoded()).scenes[0].snapshot.elements["opaque"] == escaped)
    }

    @Test func legacyAndStandaloneInputsUseTheSameJSONChecks() throws {
        let original = try scene("legacy")
        let legacy = ["scene.json": try JSONEncoder().encode(original.snapshot),
            "manifest.json": Data(#"{"format":"haishinkit.scene","version":"0.2.0"}"#.utf8),
            "rights.json": try JSONEncoder().encode(SceneRights())]
        let deep = Data((String(repeating: "[", count: 10_000) + "0" + String(repeating: "]", count: 10_000)).utf8)
        for name in ["manifest.json", "rights.json", "scene.json"] {
            var files = legacy; files[name] = deep
            let bytes = try SceneZIP.write(files)
            #expect(throws: (any Error).self) { try SceneCollection(data: bytes) }
            #expect(throws: (any Error).self) { try SceneFile(data: bytes) }
        }
        #expect(throws: (any Error).self) { try SceneFile(data: deep) }
        #expect(throws: (any Error).self) { try SceneCollection(data: deep) }
        let duplicate = Data(#"{"assets":[{"id":"a","permissions":{"templateRedistribution":"denied","templateRedistribution":"allowed"}}]}"#.utf8)
        #expect(throws: (any Error).self) { try SceneRights(data: duplicate) }
        var files = legacy; files["rights.json"] = duplicate
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(files)) }
        #expect(throws: (any Error).self) { try SceneFile(data: SceneZIP.write(files)) }
    }

    @Test func unknownNestedSnapshotMetadataIsNeverSilentlyDropped() throws {
        let snapshot = ScreenObjectSnapshot(type: "container", id: "root", size: .init(width: 1, height: 1), children: [
            .init(type: "future.timer", id: "child", size: .init(width: 1, height: 1), elements: ["futureData": "preserved"])
        ])
        let original = try SceneZIP.read(SceneFile(snapshot: snapshot).encoded())
        for field in ["futureData", "rights", "size", "layoutMargin"] {
            var root = try content(original)
            var entries = try #require(root["scenes"] as? [[String: Any]])
            var children = try #require(entries[0]["children"] as? [[String: Any]])
            if field == "size" || field == "layoutMargin" {
                var value = try #require(children[0][field] as? [String: Any])
                value["futureData"] = "must not disappear"
                children[0][field] = value
            } else {
                children[0][field] = field == "rights" ? ["assets": [["id": "must-keep"]]] : "must not disappear"
            }
            entries[0]["children"] = children; root["scenes"] = entries
            var files = original; files["scene.json"] = try json(root)
            #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(files)) }
        }
        #expect(try SceneCollection(data: SceneZIP.write(original)).scenes[0].snapshot.children[0].elements["futureData"] == "preserved")
    }

    @Test func bareCollectionEntriesCannotLoseTheirRightsThroughLegacyReaders() throws {
        let original = try SceneZIP.read(scene("entry").encoded())
        let root = try content(original)
        let entries = try #require(root["scenes"] as? [[String: Any]])
        let entry = try json(entries[0])
        #expect(throws: (any Error).self) { try SceneFile(data: entry) }
        #expect(throws: (any Error).self) { try SceneCollection(data: entry) }
        var files = original
        files.removeValue(forKey: "manifest.json")
        files["scene.json"] = entry
        let archive = try SceneZIP.write(files)
        #expect(throws: (any Error).self) { try SceneFile(data: archive) }
        #expect(throws: (any Error).self) { try SceneCollection(data: archive) }
    }

    @Test func selectionSceneCountAndIDsAreValidated()
 throws {
        let a = try scene("a")
        #expect(throws: (any Error).self) { try SceneCollection(scenes: []) }
        #expect(throws: (any Error).self) { try SceneCollection(scenes: [a], selectedIndex: 1) }
        #expect(throws: (any Error).self) { try SceneCollection(scenes: [a], selectedIndex: -1) }
        #expect(throws: (any Error).self) { try SceneCollection(scenes: [a, a]) }
        let values = try (0..<256).map { try SceneFile(snapshot: .init(type: "container", id: "s\($0)", size: .init(width: 1, height: 1))) }
        #expect(try SceneCollection(data: SceneCollection(scenes: values, selectedIndex: 255).encoded()).scenes.count == 256)
        #expect(throws: (any Error).self) { try SceneCollection(scenes: values + [a]) }
        #expect(try SceneCollection(scenes: [scene("é"), scene("e\u{301}")]).scenes.count == 2)
    }

    @Test func singleSceneAPIsNeverDiscardOtherScenes() throws {
        let single = try scene("one")
        let encoded = try single.encoded()
        #expect(try SceneCollection(data: encoded).scenes.count == 1)
        #expect(try SceneFile(data: encoded).resources == single.resources)
        #expect(throws: SceneFile.Error.multipleScenes) {
            try SceneFile(data: SceneCollection(scenes: [single, scene("two")]).encoded())
        }
        let old = try Data(contentsOf: #require(Bundle.module.url(forResource: "kotlin-rights", withExtension: "scene")))
        #expect(try SceneCollection(data: old).scenes.count == 1)
        let snapshot = try JSONEncoder().encode(single.snapshot)
        // An unknown node has no built-in external-media requirement; standalone JSON remains readable.
        #expect(try SceneCollection(data: snapshot).scenes[0].snapshot.id == "one")
    }

    @Test func unicodeAndFallbackExtensionsArePreserved() throws {
        let name = "\u{301}時計.PNG"
        let entry = try SceneFile(snapshot: .init(type: "custom", id: "unicode", size: .init(width: 1, height: 1), elements: ["ref": "media/" + name]),
            resources: [name: Data([1]), "no-extension": Data([1]), "odd.a-b": Data([1])],
            rights: .init(assets: [.init(id: "asset", mediaPath: "media/" + name)]))
        let encoded = try SceneCollection(scenes: [entry]).encoded()
        let files = try SceneZIP.read(encoded)
        #expect(files.keys.filter { $0.hasPrefix("media/") }.count == 2)
        let restored = try SceneCollection(data: encoded).scenes[0]
        #expect(restored.resources == entry.resources)
        #expect(restored.rights.assets[0].mediaPath?.utf8.elementsEqual(("media/" + name).utf8) == true)
    }

    @Test func malformedCollectionsFailInsteadOfLosingData() throws {
        let original = try SceneZIP.read(SceneCollection(scenes: [scene("a")]).encoded())
        for field in ["resources", "rights"] {
            var files = original; var root = try content(files)
            var entries = try #require(root["scenes"] as? [[String: Any]])
            entries[0].removeValue(forKey: field); root["scenes"] = entries
            files["scene.json"] = try json(root)
            #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(files)) }
        }
        for selected: Any in ["0", true, 0.5, -1, 9] {
            var files = original; var root = try content(files); root["selectedIndex"] = selected
            files["scene.json"] = try json(root)
            #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(files)) }
        }
        var future = original; var root = try content(future); root["future"] = true; future["scene.json"] = try json(root)
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(future)) }
        var rights = original; root = try content(rights)
        var entries = try #require(root["scenes"] as? [[String: Any]])
        entries[0]["rights"] = ["assets": [], "future": true]; root["scenes"] = entries; rights["scene.json"] = try json(root)
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(rights)) }
        var wrongExtension = original; root = try content(wrongExtension)
        entries = try #require(root["scenes"] as? [[String: Any]])
        var map = try #require(entries[0]["resources"] as? [String: String])
        map["alias.PNG"] = map["same.bin"]
        entries[0]["resources"] = map; root["scenes"] = entries; wrongExtension["scene.json"] = try json(root)
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(wrongExtension)) }
        var wrongFormat = original; wrongFormat["manifest.json"] = Data(#"{"format":"haishinstudio.scenes","version":1}"#.utf8)
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(wrongFormat)) }
    }

    @Test func missingChangedOrUnmappedPhysicalMediaFail() throws {
        let original = try SceneZIP.read(SceneCollection(scenes: [scene("a")]).encoded())
        let path = try #require(original.keys.first { $0.hasPrefix("media/") })
        var missing = original; missing.removeValue(forKey: path)
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(missing)) }
        var changed = original; changed[path] = Data([255])
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(changed)) }
        var orphan = original; orphan["media/" + String(repeating: "0", count: 64) + ".bin"] = Data([1])
        #expect(throws: (any Error).self) { try SceneCollection(data: SceneZIP.write(orphan)) }
    }

    @Test func deduplicationDoesNotBypassLogicalMediaBudget() throws {
        let bytes = Data(repeating: 0, count: 65 * 1024 * 1024)
        let a = try SceneFile(snapshot: .init(type: "custom", id: "a", size: .init(width: 1, height: 1)), resources: ["large.bin": bytes])
        let b = try SceneFile(snapshot: .init(type: "custom", id: "b", size: .init(width: 1, height: 1)), resources: ["large.bin": bytes])
        #expect(throws: SceneFile.Error.sizeLimitExceeded) { try SceneCollection(scenes: [a, b]) }
    }

    @Test func readsKotlinCollectionFixture() throws {
        let data = try Data(contentsOf: #require(Bundle.module.url(forResource: "kotlin-collection", withExtension: "scene")))
        let collection = try SceneCollection(data: data)
        #expect(collection.scenes.count == 2 && collection.selectedIndex == 1)
        let png = try Data(contentsOf: #require(Bundle.module.url(forResource: "scene-rights", withExtension: "png")))
        #expect(collection.scenes[0].resources["背景.png"] == png)
        #expect(collection.scenes[0].rights.assets[0].id == collection.scenes[1].rights.assets[0].id)
    }

    @Test func symbolicLinkZIPEntriesAreRejected() throws {
        var data = try SceneCollection(scenes: [scene("a")]).encoded()
        let range = try #require(data.range(of: Data([0x50, 0x4b, 0x01, 0x02])))
        data[range.lowerBound + 40] = 0xff
        data[range.lowerBound + 41] = 0xa1
        #expect(throws: (any Error).self) { try SceneCollection(data: data) }
    }

    @Test func physicalMediaAndAggregateJSONLimitsAreEnforced() throws {
        func entry(_ id: String, range: Range<Int>) throws -> SceneFile {
            let resources = Dictionary(uniqueKeysWithValues: range.map { ("r-\($0).bin", Data([UInt8($0 & 255), UInt8($0 >> 8)])) })
            return try SceneFile(snapshot: .init(type: "custom", id: id, size: .init(width: 1, height: 1)), resources: resources)
        }
        #expect(throws: SceneFile.Error.sizeLimitExceeded) { try SceneCollection(scenes: [entry("a", range: 0..<129), entry("b", range: 129..<257)]) }
        let rights = SceneRights(scene: .init(credit: String(repeating: "x", count: 3 * 1024 * 1024)))
        let scenes = try (0..<3).map { try SceneFile(snapshot: .init(type: "custom", id: "json\($0)", size: .init(width: 1, height: 1)), rights: rights) }
        #expect(throws: SceneFile.Error.sizeLimitExceeded) { try SceneCollection(scenes: scenes) }
    }

    @Test func writesInteropFixture() throws {
        let firstPNG = try Data(contentsOf: #require(Bundle.module.url(forResource: "scene-rights", withExtension: "png")))
        let secondPNG = try Data(contentsOf: #require(Bundle.module.url(forResource: "scene-rights-private", withExtension: "png")))
        func container(_ file: SceneFile) throws -> SceneFile {
            let child = ScreenObjectSnapshot(type: file.snapshot.type, id: file.snapshot.id + "-timer", size: file.snapshot.size, elements: file.snapshot.elements)
            let root = ScreenObjectSnapshot(type: "container", id: file.snapshot.id, size: .init(width: 640, height: 360), children: [child])
            return try SceneFile(snapshot: root, resources: file.resources, rights: file.rights)
        }
        let collection = try SceneCollection(scenes: [container(scene("first", bytes: firstPNG, permission: "denied")), container(scene("second", bytes: secondPNG, title: "別の作者", permission: "conditional"))], selectedIndex: 1)
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/scene-collection")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try collection.encoded(includeCredits: true).write(to: directory.appendingPathComponent("swift-collection.scene"))
    }
}
