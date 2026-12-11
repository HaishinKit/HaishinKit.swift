import Foundation
import Testing
@testable import HaishinKit

@ScreenActor
@Suite struct SceneResourceProviderTests {
    private enum Failure: Swift.Error { case missingBytes }
    private final class Timer: ScreenObject, SceneResourceProvider {
        override class var type: String { "example.timer" }
        var contribution: SceneResources
        var calls = 0
        var fails = false
        private var state: [String: String]
        override var elements: [String: String] {
            get { state }
            set { state = newValue }
        }
        init(_ id: String, contribution: SceneResources) {
            self.contribution = contribution
            state = ["mode": "countdown", "clockImage": "media/clock.png"]
            super.init(id: id)
            size = .init(width: 100, height: 80)
        }
        func sceneResources() throws -> SceneResources {
            calls += 1
            if fails { throw Failure.missingBytes }
            return contribution
        }
    }
    private func clock() throws -> Data {
        try Data(contentsOf: #require(Bundle.module.url(forResource: "clock", withExtension: "png")))
    }
    private func contribution(_ bytes: Data, title: String = "Clock") -> SceneResources {
        .init(resources: ["clock.png": bytes], assets: [.init(id: "clock-face", mediaPath: "media/clock.png", title: title,
            permissions: ["templateRedistribution": "unknown"])])
    }
    @Test func rejectsUnicodeAliasesAndScalarPathSeparators() throws {
        let root = Timer("root", contribution: .init(resources: ["e\u{301}.png": Data([1])]))
        #expect(throws: (any Error).self) { try SceneFile.capture(root, resources: ["é.png": Data([1])]) }
        root.contribution = .init(resources: ["../\u{301}escaped": Data([1])])
        #expect(throws: (any Error).self) { try SceneFile.capture(root) }
    }

    @Test func rejectsDifferentUnicodeSpellingsInDuplicateDeclarations() throws {
        let root = Timer("root", contribution: .init(assets: [.init(id: "a", mediaPath: "media/e\u{301}.png")]))
        #expect(throws: (any Error).self) {
            try SceneFile.capture(root, resources: ["é.png": Data([1])],
                rights: .init(assets: [.init(id: "a", mediaPath: "media/é.png")]))
        }
    }

    @Test func capturesMultipleRootsWithoutMergingTheirDeclarations() throws {
        let first = Timer("first", contribution: contribution(try clock(), title: "First"))
        let second = Timer("second", contribution: contribution(try clock(), title: "Second"))
        let collection = try SceneCollection(scenes: [SceneFile.capture(first), SceneFile.capture(second)], selectedIndex: 1)
        let data = try collection.encoded()
        let restored = try SceneCollection(data: data)
        #expect(restored.scenes.map { $0.rights.assets[0].title } == ["First", "Second"])
        #expect(restored.scenes.map { $0.rights.assets[0].id } == ["clock-face", "clock-face"])
        #expect(try SceneZIP.read(data).keys.filter { $0.hasPrefix("media/") }.count == 1)
    }

    @Test func collectsNestedProvidersAndPreservesBaseContent() throws {



        let packet = contribution(try clock())
        let first = Timer("first", contribution: packet)
        let second = Timer("second", contribution: packet)
        let group = ScreenObjectContainer(id: "group")
        try group.addChild(first)
        try group.addChild(second)
        let root = ScreenObjectContainer(id: "root")
        try root.addChild(group)
        let base = SceneRights(assets: [.init(id: "opaque", mediaPath: "media/opaque.bin")], scene: .init(creators: ["Author"]))
        let captured = try SceneFile.capture(root, resources: ["opaque.bin": Data([9])], rights: base)
        #expect(first.calls == 1 && second.calls == 1)
        #expect(captured.resources == ["clock.png": try clock(), "opaque.bin": Data([9])])
        #expect(captured.rights.assets.map(\.id) == ["opaque", "clock-face"])
        #expect(captured.rights.scene?.creators == ["Author"])
        #expect(captured.snapshot.children[0].children.map(\.type) == ["example.timer", "example.timer"])
        let restored = try SceneFile(data: captured.encoded())
        #expect(restored.resources == captured.resources)
        #expect(restored.rights.assets == captured.rights.assets)
    }
    @Test func rootProviderAndIdenticalBaseDeclarationAreCollected() throws {
        let packet = contribution(try clock())
        let root = Timer("root", contribution: packet)
        let captured = try SceneFile.capture(root, resources: packet.resources, rights: .init(assets: packet.assets))
        #expect(root.calls == 1)
        #expect(captured.resources.count == 1 && captured.rights.assets.count == 1)
        #expect(captured.snapshot.elements["clockImage"] == "media/clock.png")
    }
    @Test func rejectsConflictingMediaAndDeclarations() throws {
        let root = ScreenObjectContainer(id: "root")
        try root.addChild(Timer("first", contribution: contribution(Data([1]))))
        try root.addChild(Timer("second", contribution: contribution(Data([2]))))
        #expect(throws: SceneFile.Error.invalidResource) { try SceneFile.capture(root) }
        let timer = Timer("root", contribution: contribution(Data([1])))
        #expect(throws: SceneFile.Error.invalidResource) {
            try SceneFile.capture(timer, rights: .init(assets: contribution(Data([1]), title: "Different terms").assets))
        }
    }
    @Test func providerErrorsAbortCapture() throws {
        let timer = Timer("root", contribution: .init())
        timer.fails = true
        #expect(throws: Failure.self) { try SceneFile.capture(timer) }
        #expect(timer.calls == 1)
    }
    @Test func validatesMergedPathsAliasesCountsAndRights() throws {
        let packets: [SceneResources] = [
            .init(resources: ["../escape": Data()]),
            .init(resources: ["Clock.png": Data(), "clock.png": Data()]),
            .init(resources: Dictionary(uniqueKeysWithValues: (0..<257).map { ("\($0).bin", Data()) })),
            .init(assets: [.init(id: "missing", mediaPath: "media/missing.png")]),
            .init(assets: [.init(id: "future", permissions: ["futureUse": "allowed"])])
        ]
        for packet in packets {
            #expect(throws: (any Swift.Error).self) { try SceneFile.capture(Timer("root", contribution: packet)) }
        }
    }
    @Test func importedUnknownTimersRetainLoadedMediaAndRights() throws {
        let data = try Data(contentsOf: #require(Bundle.module.url(forResource: "custom-timers", withExtension: "scene")))
        let loaded = try SceneFile(data: data)
        let root = try #require(ScreenObjectFactory().make(loaded.snapshot))
        let captured = try SceneFile.capture(root, resources: loaded.resources, rights: loaded.rights)
        #expect(captured.resources == loaded.resources)
        #expect(captured.rights.assets == loaded.rights.assets)
        #expect(captured.snapshot.children[0].elements == loaded.snapshot.children[0].elements)
        #expect(captured.snapshot.children[0].isVisible)
    }
    @Test func rejectsCyclicHierarchyBeforeSnapshotRecursion() throws {
        let root = ScreenObjectContainer(id: "root")
        let group = ScreenObjectContainer(id: "group")
        try root.addChild(group)
        try group.addChild(root)
        defer { group.removeChild(root); root.removeChild(group) }
        #expect(throws: SceneFile.Error.invalidResource) { try SceneFile.capture(root) }
    }
}
