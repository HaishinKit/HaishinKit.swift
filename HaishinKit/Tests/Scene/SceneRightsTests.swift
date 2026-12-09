import Foundation
import Testing
@testable import HaishinKit

@Suite struct SceneRightsTests {
    private func sample(_ permission: String = "allowed") throws -> SceneFile {
        let png = try Data(contentsOf: #require(Bundle.module.url(forResource: "scene-rights", withExtension: "png")))
        let unknownPNG = try Data(contentsOf: #require(Bundle.module.url(forResource: "scene-rights-private", withExtension: "png")))
        let known = ScreenObjectSnapshot(type: "image", id: "background", size: .init(width: 640, height: 360),
            layoutMargin: .init(top: 4, left: 8), elements: ["source": "media/background.png"])
        let unknown = ScreenObjectSnapshot(type: "image", id: "unknown", size: .init(width: 80, height: 80),
            elements: ["source": "media/unknown.png"])
        return try SceneFile(snapshot: .init(type: "container", id: "scene", size: .init(width: 640, height: 360), children: [known, unknown]),
            resources: ["background.png": png, "unknown.png": unknownPNG], rights: .init(assets: [
                .init(id: "background", mediaPath: "media/background.png", title: "背景 🎥", creators: ["HaishinKit"],
                    sourceUrl: "https://example.org/background", license: .init(url: "https://example.org/terms", terms: "Original test image"),
                    modifications: "1×1 test pattern", permissions: ["templateRedistribution": permission])]))
    }

    @Test func workingAndSharedRoundTrips() throws {
        let original = try sample()
        let working = try SceneFile(data: original.encoded())
        #expect(working.resources.count == 2)
        #expect(working.rights.assets[0].title == "背景 🎥")
        let shared = try SceneFile(data: original.sharedEncoded())
        #expect(Set(shared.resources.keys) == ["background.png"])
        #expect(!shared.resources.values.contains(try #require(original.resources["unknown.png"])))
        #expect(shared.snapshot.children[0].elements["source"] == "media/background.png")
        #expect(shared.snapshot.children[1].type == "haishinkit.asset-placeholder")
        #expect(shared.snapshot.children[1].id == "unknown")
        #expect(shared.snapshot.children[1].elements == ["assetId": "unknown"])
        #expect(shared.rights.assets.first(where: { $0.id == "unknown" })?.mediaPath == nil)
        #expect(shared.rights.credits.contains("https://example.org/terms"))
        #expect(shared.rights.credits.contains("1×1 test pattern"))
        #expect(try SceneFile(data: shared.sharedEncoded()).resources.count == 1)
    }

    @Test func unconfirmedDeclarationsNeverIncludeBytes() throws {
        for permission in ["unknown", "denied", "conditional"] {
            let shared = try SceneFile(data: sample(permission).sharedEncoded())
            #expect(shared.resources.isEmpty)
            #expect(shared.snapshot.children.allSatisfy { $0.type == "haishinkit.asset-placeholder" })
            #expect(shared.rights.assets.allSatisfy { $0.mediaPath == nil })
        }
    }

    @Test func strictRightsAndDuplicateIDs() throws {
        for json in ["{}", "{\"assets\":[],\"future\":true}", "{\"assets\":[{\"id\":\"a\",\"privateEvidence\":\"secret\"}]}",
                     "{\"assets\":[{\"id\":\"a\",\"permissions\":{\"templateRedistribution\":\"future\"}}]}",
                     "{\"assets\":[{\"id\":\"a\",\"license\":{\"future\":true}}]}"] {
            #expect(throws: (any Error).self) { try SceneRights(data: Data(json.utf8)) }
        }
        #expect(throws: (any Error).self) {
            try SceneFile(snapshot: sample().snapshot, rights: .init(assets: [.init(id: "a"), .init(id: "a")]))
        }
    }

    @Test func inlineAndUnknownNodesFailSafely() throws {
        let inline = ScreenObjectSnapshot(type: "image", id: "private", size: .init(width: 2, height: 2),
            elements: ["source": "data:image/png;base64,c2VjcmV0", "private": "file:///Users/private"])
        let shared = try SceneFile(data: SceneFile(snapshot: inline).sharedEncoded())
        #expect(shared.snapshot.elements == ["assetId": "private"])
        let opaque = ScreenObjectSnapshot(type: "future", id: "opaque", size: .init(width: 2, height: 2), elements: ["payload": "secret"])
        let working = try SceneFile(snapshot: opaque)
        #expect(try SceneFile(data: working.encoded()).snapshot.elements == opaque.elements)
        #expect(throws: (any Error).self) { try working.sharedEncoded() }
    }

    @Test func readsKotlinAndReturnsArchives() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/scene-interop")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for kind in ["working", "shared"] {
            let input = try Data(contentsOf: #require(Bundle.module.url(forResource: "kotlin-rights-" + kind, withExtension: "scene")))
            let restored = try SceneFile(data: input)
            #expect(restored.rights.assets.first?.title == "背景 🎥")
            #expect(restored.resources.count == (kind == "working" ? 2 : 1))
            #expect(restored.snapshot.children[0].layoutMargin.left == 8)
            let returned = try restored.encoded(includeCredits: true)
            try returned.write(to: directory.appendingPathComponent("kotlin-via-swift-" + kind + ".scene"))
            #expect(try SceneFile(data: returned).resources == restored.resources)
        }
    }

    @Test func readsSwiftKotlinSwiftRoundTrip() throws {
        for kind in ["working", "shared"] {
            let url = try #require(Bundle.module.url(forResource: "swift-via-kotlin-" + kind, withExtension: "scene"))
            let returned = try SceneFile(data: Data(contentsOf: url))
            let original = try kind == "working" ? sample() : SceneFile(data: sample().sharedEncoded())
            #expect(returned.resources == original.resources)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            #expect(try encoder.encode(returned.snapshot) == encoder.encode(original.snapshot))
            #expect(returned.rights.credits == original.rights.credits)
        }
    }

    @Test func rejectsPrivatePublicDeclarations() throws {
        let original = try sample()
        for url in ["file:///private/evidence", "https://example.org/image?token=secret", "https://user:secret@example.org/image"] {
            let file = try SceneFile(snapshot: original.snapshot, resources: original.resources,
                rights: .init(assets: [.init(id: "background", sourceUrl: url)]))
            #expect(throws: (any Error).self) { try file.sharedEncoded() }
        }
        for text in ["/private/evidence", "C:\\private\\evidence", "https://example.org/?token=secret"] {
            let file = try SceneFile(snapshot: original.snapshot, resources: original.resources,
                rights: .init(assets: [.init(id: "background", credit: text)]))
            #expect(throws: (any Error).self) { try file.sharedEncoded() }
        }
    }

    @Test func rejectsUnsupportedOrLossyArchivesThroughPublicReader() throws {
        for name in ["scene-missing-rights", "scene-unsupported-version", "scene-unknown-rights"] {
            let url = try #require(Bundle.module.url(forResource: name, withExtension: "scene"))
            let data = try Data(contentsOf: url)
            #expect(throws: (any Error).self) { try SceneFile(data: data) }
        }
        #expect(throws: (any Error).self) { try SceneRights(data: Data([0xff])) }
    }

    @Test func writesInteropFixture() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/scene-interop")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try sample().encoded(includeCredits: true).write(to: directory.appendingPathComponent("swift-rights-working.scene"))
        try sample().sharedEncoded().write(to: directory.appendingPathComponent("swift-rights-shared.scene"))
    }
}
