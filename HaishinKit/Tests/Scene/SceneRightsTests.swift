import Foundation
import Testing
@testable import HaishinKit

@Suite struct SceneRightsTests {
    private func sample(_ permission: String? = nil) throws -> SceneFile {
        let png = try Data(contentsOf: #require(Bundle.module.url(forResource: "scene-rights", withExtension: "png")))
        let unknownPNG = try Data(contentsOf: #require(Bundle.module.url(forResource: "scene-rights-private", withExtension: "png")))
        let nodes: [ScreenObjectSnapshot] = [
            .init(type: "image", id: "background", size: .init(width: 640, height: 360), layoutMargin: .init(top: 4, left: 8), elements: ["source": "media/background.png"]),
            .init(type: "image", id: "unknown", size: .init(width: 80, height: 80), elements: ["source": "media/unknown.png"]),
            .init(type: "pag", id: "pag-node", size: .init(width: 100, height: 100), elements: ["source": "media/overlay.pag"]),
            .init(type: "asset", id: "lottie-node", size: .init(width: 100, height: 100), elements: ["source": "media/animation.json", "format": "lottie"])
        ]
        // Opaque PAG transport bytes only: this fixture does not claim PAG decoding support.
        let pag = Data([80, 65, 71, 0, 1, 2, 255])
        let lottie = Data(#"{"v":"5.7.4","fr":30,"ip":0,"op":1,"w":1,"h":1,"layers":[]}"#.utf8)
        let rights = SceneRights(assets: [
            .init(id: "background-license", mediaPath: "media/background.png", title: "背景 🎥", creators: ["HaishinKit"],
                sourceUrl: "https://example.org/background", license: .init(url: "https://example.org/terms", terms: "Original test image"),
                modifications: "1×1 test pattern", permissions: permission.map { ["templateRedistribution": $0] }),
            .init(id: "pag-license", mediaPath: "media/overlay.pag", title: "PAG", permissions: ["templateRedistribution": "denied"]),
            .init(id: "lottie-license", mediaPath: "media/animation.json", title: "Lottie", license: .init(terms: "Unresolved condition"), permissions: ["templateRedistribution": "conditional"]),
            .init(id: "unused-license", mediaPath: "media/unused.bin", permissions: ["templateRedistribution": "unknown"])
        ], scene: .init(title: "Portable scene / 配置", creators: ["Scene Author"], rightsHolders: ["Scene Owner"],
            sourceUrl: "https://example.org/scene", license: .init(spdxId: "CC-BY-4.0", url: "https://creativecommons.org/licenses/by/4.0/", terms: "Composition only"),
            credit: "Scene by Scene Author", modifications: "Rearranged layers"))
        return try SceneFile(snapshot: .init(type: "container", id: "scene", size: .init(width: 640, height: 360), children: nodes),
            resources: ["background.png": png, "unknown.png": unknownPNG, "overlay.pag": pag, "animation.json": lottie, "unused.bin": Data([0, 7, 255])], rights: rights)
    }

    private func expectPreserved(_ original: SceneFile, _ restored: SceneFile) throws {
        #expect(restored.resources == original.resources)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(try encoder.encode(restored.snapshot) == encoder.encode(original.snapshot))
        #expect(try encoder.encode(restored.rights) == encoder.encode(original.rights))
    }

    @Test func preservesAllMediaNodesAndRights() throws {
        let original = try sample()
        let restored = try SceneFile(data: original.encoded(includeCredits: true))
        try expectPreserved(original, restored)
        #expect(restored.rights.scene?.creators == ["Scene Author"])
        #expect(restored.rights.credits.contains("Scene by Scene Author"))
        #expect(restored.rights.credits.contains("Composition only"))
        #expect(restored.resources.count == 5)
        #expect(restored.rights.assets.count == 4)
        #expect(restored.snapshot.children[2].type == "pag")
        #expect(restored.snapshot.children[3].elements["format"] == "lottie")
        #expect(restored.rights.credits.contains("https://example.org/terms"))
        #expect(restored.rights.credits.contains("1×1 test pattern"))
    }

    @Test func permissionsNeverFilterSavedMedia() throws {
        for permission: String? in [nil, "allowed", "unknown", "denied", "conditional"] {
            let original = try sample(permission)
            try expectPreserved(original, SceneFile(data: original.encoded()))
        }
    }

    @Test func strictRightsAndDuplicateIDs() throws {
        for json in [#"{"assets":[],"scene":{"future":true}}"#, #"{"assets":[],"scene":{"license":{"future":true}}}"#, "{}", "{\"assets\":[],\"future\":true}", "{\"assets\":[{\"id\":\"a\",\"privateEvidence\":\"secret\"}]}",
                     "{\"assets\":[{\"id\":\"a\",\"permissions\":{\"templateRedistribution\":\"future\"}}]}",
                     "{\"assets\":[{\"id\":\"a\",\"license\":{\"future\":true}}]}"] {
            #expect(throws: (any Error).self) { try SceneRights(data: Data(json.utf8)) }
        }
        #expect(throws: (any Error).self) {
            try SceneFile(snapshot: sample().snapshot, rights: .init(assets: [.init(id: "a"), .init(id: "a")]))
        }
    }

    @Test func preservesInlineAndUnknownNodes() throws {
        let inline = ScreenObjectSnapshot(type: "image", id: "inline", size: .init(width: 2, height: 2),
            elements: ["source": "data:image/png;base64,c2VjcmV0"])
        let opaque = ScreenObjectSnapshot(type: "future", id: "opaque", size: .init(width: 2, height: 2), elements: ["custom": "retained"], children: [inline])
        let file = try SceneFile(snapshot: opaque)
        try expectPreserved(file, SceneFile(data: file.encoded()))
    }

    @Test func metadataIsPreservedWithoutFiltering() throws {
        let original = try sample()
        let rights = SceneRights(assets: [.init(id: "metadata", sourceUrl: "https://example.org/source?edition=1", credit: "User-supplied attribution", permissions: ["archive": "denied"])])
        let file = try SceneFile(snapshot: original.snapshot, resources: original.resources, rights: rights)
        try expectPreserved(file, SceneFile(data: file.encoded()))
    }

    @Test func readsKotlinAndReturnsArchive() throws {
        let input = try Data(contentsOf: #require(Bundle.module.url(forResource: "kotlin-rights", withExtension: "scene")))
        let restored = try SceneFile(data: input)
        try expectPreserved(sample(), restored)
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/scene-interop")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let returned = try restored.encoded(includeCredits: true)
        try returned.write(to: directory.appendingPathComponent("kotlin-via-swift.scene"))
        try expectPreserved(restored, SceneFile(data: returned))
    }

    @Test func readsSwiftKotlinSwiftRoundTrip() throws {
        let url = try #require(Bundle.module.url(forResource: "swift-via-kotlin", withExtension: "scene"))
        try expectPreserved(sample(), SceneFile(data: Data(contentsOf: url)))
    }

    @Test func rejectsUnsupportedOrLossyArchivesThroughPublicReader() throws {
        for name in ["scene-missing-rights", "scene-unsupported-version", "scene-unknown-rights"] {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "scene"))
            let data = try Data(contentsOf: url)
            #expect(throws: (any Error).self) { try SceneFile(data: data) }
        }
        #expect(throws: (any Error).self) { try SceneRights(data: Data([0xff])) }
    }

    @Test func sceneOnlyAttributionRoundTrips() throws {
        let file = try SceneFile(snapshot: .init(type: "container", id: "empty", size: .init(width: 1, height: 1)),
            rights: .init(scene: .init(creators: ["Author"], license: .init(spdxId: "CC0-1.0"))))
        try expectPreserved(file, SceneFile(data: file.encoded(includeCredits: true)))
        #expect(file.rights.credits.contains("Author"))
        #expect(file.rights.credits.contains("CC0-1.0"))
    }

    @Test func customTimersRetainImageAndSettings() throws {
        let input = try Data(contentsOf: #require(Bundle.module.url(forResource: "custom-timers", withExtension: "scene")))
        let original = try SceneFile(data: input)
        #expect(original.snapshot.children.map(\.type) == ["example.timer", "example.timer"])
        #expect(original.snapshot.children.map { $0.elements["mode"] } == ["countdown", "countup"])
        #expect(original.snapshot.children.allSatisfy { $0.elements["clockImage"] == "media/clock.png" })
        #expect(original.rights.assets[0].mediaPath == "media/clock.png")
        let png = try Data(contentsOf: #require(Bundle.module.url(forResource: "clock", withExtension: "png")))
        #expect(original.resources == ["clock.png": png])
        try expectPreserved(original, SceneFile(data: original.encoded(includeCredits: true)))
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/scene-interop")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try original.encoded(includeCredits: true).write(to: directory.appendingPathComponent("custom-timers-via-swift.scene"))
    }

    @ScreenActor @Test func unknownTimerRendererKeepsOriginalSnapshot() throws {
        let input = try Data(contentsOf: #require(Bundle.module.url(forResource: "custom-timers", withExtension: "scene")))
        let file = try SceneFile(data: input)
        let original = file.snapshot.children[0]
        let object = try #require(ScreenObjectFactory().make(original))
        #expect(!object.isVisible)
        let recaptured = ScreenObjectSnapshotFactory().make(object)
        let preserved = try SceneFile(snapshot: recaptured, resources: file.resources, rights: file.rights)
        try expectPreserved(SceneFile(snapshot: original, resources: file.resources, rights: file.rights), SceneFile(data: preserved.encoded()))
    }

    @Test func rejectsOversizedFormattedRightsBeforeSaving() throws {
        let rights = SceneRights(assets: [.init(id: "a", title: String(repeating: "x", count: 4_194_250))])
        let file = try SceneFile(snapshot: .init(type: "container", id: "empty", size: .init(width: 1, height: 1)), rights: rights)
        #expect(try SceneFile(data: file.encoded()).rights.assets[0].title == rights.assets[0].title)
        let oversized = try SceneFile(snapshot: file.snapshot, rights: .init(assets: [.init(id: "a", title: String(repeating: "x", count: 4_194_304))]))
        #expect(throws: SceneFile.Error.sizeLimitExceeded) { try oversized.encoded() }
    }

    @Test func resourceReferencesRequireExactUnicodeSpelling() throws {
        let resources = ["é.png": Data([1])]
        #expect(throws: (any Error).self) {
            try SceneFile(snapshot: .init(type: "container", id: "empty", size: .init(width: 1, height: 1)),
                resources: resources, rights: .init(assets: [.init(id: "a", mediaPath: "media/e\u{301}.png")]))
        }
    }

    @Test func assetIDsUseExactUTF8Spelling() throws {
        let file = try SceneFile(snapshot: .init(type: "container", id: "empty", size: .init(width: 1, height: 1)),
            rights: .init(assets: [.init(id: "é"), .init(id: "e\u{301}")]))
        let restored = try SceneFile(data: file.encoded())
        #expect(restored.rights.assets.map { Data($0.id.utf8) } == file.rights.assets.map { Data($0.id.utf8) })
    }

    @Test func combiningMarkResourceNamesRoundTrip() throws {
        let name = "\u{301}accent.png"
        let file = try SceneFile(snapshot: .init(type: "image", id: "image", size: .init(width: 1, height: 1),
            elements: ["source": "media/" + name]), resources: [name: Data([1])],
            rights: .init(assets: [.init(id: "accent", mediaPath: "media/" + name)]))
        let restored = try SceneFile(data: file.encoded())
        #expect(restored.resources[name] == Data([1]))
        #expect(restored.rights.assets[0].mediaPath == "media/" + name)
    }

    @Test func slashHeavyLedgerAndGenericDecodingPreserveDeclarations() throws {
        let terms = String(repeating: "/", count: 2_100_000)
        let data = Data(("{\"assets\":[{\"id\":\"a\",\"license\":{\"terms\":\"" + terms + "\"}}]}").utf8)
        let rights = try SceneRights(data: data)
        let file = try SceneFile(snapshot: .init(type: "container", id: "empty", size: .init(width: 1, height: 1)), rights: rights)
        #expect(try SceneFile(data: file.encoded()).rights.assets[0].license?.terms == terms)
        for json in [#"{"assets":[],"future":true}"#, #"{}"#,
            #"{"assets":[],"scene":{"future":true}}"#,
            #"{"assets":[{"id":"a","license":{"future":true}}]}"#,
            #"{"assets":[{"id":"a","permissions":{"future":"allowed"}}]}"#] {
            #expect(throws: (any Error).self) { try JSONDecoder().decode(SceneRights.self, from: Data(json.utf8)) }
        }
    }

    @Test func writesInteropFixture() throws {





        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/scene-interop")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try sample().encoded(includeCredits: true).write(to: directory.appendingPathComponent("swift-rights.scene"))
    }
}
