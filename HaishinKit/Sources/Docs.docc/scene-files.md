# Portable scene files

Save an ordered set of scenes, per-scene rights and shared media in one portable file.

## File format

New `.scene` ZIP output uses `manifest.json` with `{"format":"haishinkit.scene","version":"0.2.0"}`
and `scene.json` containing a real `{"selectedIndex":0,"scenes":[...]}` object. Each scene entry
is its camelCase ``ScreenObjectSnapshot`` directly, plus required `resources` and `rights` fields.
`rights` is that entry's ``SceneRights`` object, including `assets: []` when empty.
There is no root `rights.json` in new output. Optional `CREDITS.txt` is generated attribution.

Each scene's `resources` maps original logical filenames to shared physical files under
`media/<sha256>.<ext>`. Logical references in snapshot elements and rights remain unchanged:
`media/clock.png` means the scene-local logical name `clock.png`, not a physical ZIP filename.
Equal bytes with the same ASCII-lowercase extension share a physical file; different bytes or
extensions remain separate. Extensions use 1...16 ASCII alphanumeric characters, otherwise `bin`.
All supplied logical resources, including opaque and unreferenced ones, remain in the map.

Readers support STORE and DEFLATE/data descriptors. Legacy integer `version: 1` (0.1.0),
manifestless single-scene ZIPs and resource-free standalone snapshot JSON remain readable.
The earlier unreleased 0.2.0 single-snapshot ZIP with `rights.json` is also a read-only compatibility path.
Studio's unreleased `haishinstudio.scenes` manifest is a separate format and is not accepted.
Unknown versions, rights structures or collection metadata fail explicitly.

A collection has 1...256 scenes, nonempty UTF-8-distinct scene IDs and a required zero-based
selected index. Logical filenames are flat and unique within each scene under the conservative
NFC/lowercase/uppercase/lowercase/NFC key. Same names in different scenes are independent.
The logical media budget is 128 MiB, counted for every scene/name even when physical bytes are
shared. There are at most 256 physical media files, 8 MiB of total scene JSON, 4 MiB per snapshot,
rights object or generated credits, a 64 KiB manifest, 260 ZIP entries and a 136 MiB archive.
The shared conservative STORE-size estimate also bounds metadata and ZIP overhead before writing.
Archive metadata JSON rejects duplicate object keys (including canonically equivalent spellings)
before decoding and allows at most 256 nested objects/arrays. Strings do not add nesting.

The snapshot retains `type`, `id`, `size`, `isVisible`, `layoutMargin`, horizontal
and vertical alignment, `elements`, `children`, and optional `cornerRadius`.
Object-specific properties stay in the string-valued `elements` map. Images and
assets reference bundled media with `source: "media/<filename>"`. Inline image
data URLs remain supported. Video gravity values are `resize`, `resizeAspect`,
and `resizeAspectFill`; an omitted value means `resizeAspect`.

## Save and load

```swift
// Each root's participating objects provide bytes and asset declarations.
let first = try SceneFile.capture(firstRoot)
let second = try SceneFile.capture(secondRoot)
let collection = try SceneCollection(scenes: [first, second], selectedIndex: 1)
try collection.encoded(includeCredits: true).write(to: destination, options: .atomic)
let restored = try SceneCollection(data: Data(contentsOf: destination))
let selected = restored.scenes[restored.selectedIndex]
```

The low-level `SceneFile(snapshot:resources:rights:)` initializer and provider capture remain
single-scene entry APIs. `SceneFile.encoded()` writes the same collection format with one entry.
`SceneFile(data:)` unwraps a one-entry collection and rejects multiple entries with
``SceneFile/Error/multipleScenes`` rather than choosing a scene and losing the others.
Use ``SceneCollection`` to read or save all entries. Recapture each imported scene with its
loaded resources and rights so unsupported media survives.

Before saving, use relative media references, or supply resources named after the
local file URL's last path component; the scene file converts matching image/asset
file URLs to portable references. After loading, materialize resources in app
storage and replace known media references with those local file URLs before
passing the snapshot to ``ScreenObjectFactory``. The scene file does not open
capture devices, request permissions, or restore transport credentials.

## Unsupported objects

An unsupported type produces an invisible placeholder. Snapshot capture returns
its original type, properties, visibility intent, and subtree so another platform
can restore it later. Do not discard opaque objects or their bundled resources
when editing or exporting. A saved `isVisible: true` remains true even when the
current platform cannot draw the object. Readers without video-file support
keep `asset` objects this way.

Collection-aware application import/export and workspace persistence are application responsibilities.
Existing single-scene editors must not silently select one entry from a collection.

## Scene authorship and license

The optional ``SceneRights/scene`` field contains ``SceneAttribution`` for the scene
composition: title, creators, rightsHolders, sourceUrl, license, credit and modifications.
All fields are optional. Scene authorship can be recorded with an empty assets array.
Its license applies to the composition and never overrides the licenses of bundled assets.
Both scene and asset attribution survive saving; generated credits list the scene first.

## One portable save

``SceneCollection/encoded(includeCredits:)`` is the collection save API; the single-scene adapter writes the same format. It retains every supplied
resource, the complete snapshot and all ledger entries, including unreferenced resources,
unregistered media and assets declared denied, unknown or conditional. It never filters
by permission or codec and never creates replacement nodes. PAG files, Lottie JSON and
opaque resources are packaged exactly as supplied. Rendering or resolving external
animation dependencies remains the receiving application's responsibility.

```swift
let rights = SceneRights(assets: [SceneAssetRights(
    id: "animation-license", mediaPath: "media/overlay.pag", title: "Overlay",
    license: SceneAssetLicense(url: "https://example.org/terms"),
    permissions: ["templateRedistribution": "unknown"]
)], scene: SceneAttribution(creators: ["Scene Author"],
    license: SceneAssetLicense(spdxId: "CC-BY-4.0")))
let file = try SceneFile(snapshot: snapshot, resources: ["overlay.pag": pagData], rights: rights)
let data = try file.encoded(includeCredits: true)
let restored = try SceneFile(data: data)
let copyableCredits = restored.rights.credits
```

Asset IDs identify ledger entries and need not equal node IDs. `mediaPath` references
scene-local logical media, resolved through that entry’s resources map; retain those paths when passing the loaded ledger to a new SceneFile.
The library packages supplied bytes; it does not fetch external URLs, scan an animation
for linked images/fonts, or recover resources an application did not supply.

Rights are descriptive metadata. Saving or copying a scene is not a grant of permission;
there is no DRM, tamper prevention, signature verification or redistribution enforcement.
Shared media addresses must match their SHA-256 content. This is consistency checking for
deduplication, not author authentication: changing both media and its addresses is possible.
Author-approved tamper detection/signatures remain deferred; ZIP CRC is only corruption detection. Applications decide
how to present declarations and obtain any required confirmations. They must not infer
permission from a license name alone. Keep credentials and private evidence outside
portable archives. The save API preserves supplied metadata rather than sanitizing it.

The permission keys are `liveStreaming`, `monetizedStreaming`, `archive`,
`templateRedistribution`, and `appBundling`; values are `allowed`, `denied`, `unknown`,
or `conditional`. Missing values mean unknown; store conditions in `license.terms`.
These values do not alter saved bytes. All fields except asset `id` and root `assets`
are optional. Unknown keys/values are rejected instead of silently being dropped.
Custom license URLs/terms are preserved without an SPDX ID. Optional `CREDITS.txt`
and copyable credits derive from the same ledger and retain license links/modifications.

See the aggregate limits above. Asset IDs are unique within each scene's ledger; they may
repeat with different attribution in another scene. Credits group each scene separately and
never merge the ledgers. ZIP compression bytes and credit formatting are not canonical; compare
entry structure, decoded collection JSON and exact media bytes.

The existing sample editors do not yet retain rights ledgers and explicitly reject
imports with nonempty ledgers to prevent loss. Use the library APIs for 0.2.0 rights
workflows; this change does not integrate a rights editor.


## Application-defined ScreenObjects and resource providers

A custom ScreenObject can adopt ``SceneResourceProvider`` and return ``SceneResources``
containing its media bytes and optional asset declarations. Override the open
``ScreenObject/elements`` property to serialize its state and relative media references.
The application then calls ``SceneFile/capture(_:resources:rights:)`` on ScreenActor;
it does not switch on node types or collect each type's resources itself.

```swift
@ScreenActor
final class TimerScreenObject: ScreenObject, SceneResourceProvider {
    override class var type: String { "example.timer" }
    let clockPNG: Data
    init(clockPNG: Data) {
        self.clockPNG = clockPNG
        super.init(id: "timer")
    }
    override var elements: [String: String] {
        get { ["mode": "countdown", "clockImage": "media/clock.png"] }
        set { /* Restore this custom type's state here. */ }
    }
    func sceneResources() throws -> SceneResources {
        SceneResources(resources: ["clock.png": clockPNG], assets: [
            SceneAssetRights(id: "clock-face", mediaPath: "media/clock.png")
        ])
    }
}
let file = try SceneFile.capture(root, rights: sceneAuthorship)
let data = try file.encoded(includeCredits: true)
```

Capture walks the root and container descendants, invoking each provider once. Callbacks
are synchronous, must not mutate the hierarchy, and should return prepared bytes.
Equal filenames/bytes and equal asset IDs/declarations are deduplicated. Different bytes
under one name, conflicting declarations under one ID, invalid paths, case/Unicode
aliases, provider failures, cycles or exceeded limits abort capture without output.
Filenames are scene-local: providers choose stable nonconflicting names within one capture; capture does
not rename unknown custom references. No media type or permission filtering occurs.
Composition authorship remains in the capture argument's SceneRights.scene.

Providers are opt-in. Capture does not inspect arbitrary object fields or fetch URLs
for non-provider objects. The provider owns all required images, animations and fonts.
A reader without the custom type can retain its snapshot invisibly. When recapturing an
imported hierarchy, pass loaded resources and rights as the capture base so opaque and
unreferenced media survive; identical provider contributions may safely repeat them.

The downloadable custom-timers.scene contains countdown/countup objects that provide
the same clock PNG and asset declaration. The public-module sample is generated by
`Examples/Tests/scene_resource_provider.rb` through the common API, without an app-side
resource map. Timer fields and rendering are examples, not new built-in SDK types.
