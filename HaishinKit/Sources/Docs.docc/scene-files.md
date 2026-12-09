# Portable scene files

Save a ScreenObjectSnapshot and its media in one portable file.

## File format

A `.scene` file is a regular ZIP containing:

- `scene.json`: a camelCase ``ScreenObjectSnapshot`` object, without an envelope.
- `manifest.json`: `{"format":"haishinkit.scene","version":"0.2.0"}`.
- `rights.json`: the public ``SceneRights`` ledger, required even when `assets` is empty.
- Optional `CREDITS.txt`: generated from the ledger, never the rights source of truth.
- `media/<filename>`: bundled images, video, or resources for future object types.

Readers accept ZIP STORE and DEFLATE entries, including streamed ZIP data descriptors.
They also accept standalone snapshot JSON when no external media is needed.
Legacy integer `version: 1` is read as 0.1.0; writers always emit 0.2.0. Unsupported
versions and unknown rights fields fail explicitly. Legacy scenes have unknown permissions.
Resource names are flat filenames, unique under the shared conservative case key
(NFC, lowercase, uppercase, lowercase, NFC; Unicode default/ROOT casing); absolute paths and traversal are rejected.
The limits are 128 MiB of resources, 256 resources, and 4 MiB of snapshot JSON.

The snapshot retains `type`, `id`, `size`, `isVisible`, `layoutMargin`, horizontal
and vertical alignment, `elements`, `children`, and optional `cornerRadius`.
Object-specific properties stay in the string-valued `elements` map. Images and
assets reference bundled media with `source: "media/<filename>"`. Inline image
data URLs remain supported. Video gravity values are `resize`, `resizeAspect`,
and `resizeAspectFill`; an omitted value means `resizeAspect`.

## Save and load

```swift
// Participating objects provide their own bytes and asset declarations.
let sceneFile = try SceneFile.capture(screenObject)
try sceneFile.encoded().write(to: destination, options: .atomic)
let restored = try SceneFile(data: Data(contentsOf: destination))
```

The low-level `SceneFile(snapshot:resources:rights:)` initializer remains available
for callers that already have serialized data. When recapturing an imported tree,
pass the loaded resources and rights to capture so unsupported media is retained.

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

The macOS example uses this format for Open/Export and keeps lightweight snapshot
JSON plus scene-specific media caches for automatic local saves.

## Scene authorship and license

The optional ``SceneRights/scene`` field contains ``SceneAttribution`` for the scene
composition: title, creators, rightsHolders, sourceUrl, license, credit and modifications.
All fields are optional. Scene authorship can be recorded with an empty assets array.
Its license applies to the composition and never overrides the licenses of bundled assets.
Both scene and asset attribution survive saving; generated credits list the scene first.

## One portable save

``SceneFile/encoded(includeCredits:)`` is the single save API. It retains every supplied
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
packaged media; retain those paths when passing the loaded ledger to a new SceneFile.
The library packages supplied bytes; it does not fetch external URLs, scan an animation
for linked images/fonts, or recover resources an application did not supply.

Rights are descriptive metadata. Saving or copying a scene is not a grant of permission;
there is no DRM, tamper prevention, signature verification or redistribution enforcement.
Detection of extracted/repacked media changes is deferred to a future version; ZIP CRC
checks detect corrupt entries and do not establish an author-approved original. Applications decide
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

Snapshot JSON, rights JSON and generated credits each have a 4 MiB limit; the manifest
has a 64 KiB limit. There are at most 256 assets, 256 media files and 260 ZIP entries.
The ZIP limit is 136 MiB, including metadata. ZIP bytes need not match across SDKs;
compare expanded entry names, decoded JSON and exact media bytes.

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
Filenames are archive-wide: providers choose stable nonconflicting names; capture does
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
