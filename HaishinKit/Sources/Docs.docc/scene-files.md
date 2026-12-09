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
let snapshot = ScreenObjectSnapshotFactory().make(screenObject)
let sceneFile = try SceneFile(snapshot: snapshot, resources: ["overlay.png": imageData])
try sceneFile.encoded().write(to: destination, options: .atomic)
let restored = try SceneFile(data: Data(contentsOf: destination))
```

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

## Working saves and shared templates

``SceneFile/encoded(includeCredits:)`` saves a working file, retaining every resource,
including unregistered media. It does not imply redistribution permission. Keep private
proof and credentials outside the public ledger.

For the initial PNG template profile, give the image node and its ledger asset the
same stable ID, and use exactly the same relative `mediaPath` and `elements.source`.
Create declarations only after the exporting user has confirmed the intended use:

```swift
let rights = SceneRights(assets: [SceneAssetRights(
    id: "background", mediaPath: "media/background.png", title: "Background",
    creators: ["Author"], license: SceneAssetLicense(url: "https://example.org/terms"),
    modifications: "Cropped", permissions: ["templateRedistribution": "allowed"]
)])
let file = try SceneFile(snapshot: snapshot, resources: ["background.png": png], rights: rights)
let template = try file.sharedEncoded()
let copyableCredits = file.rights.credits
```

``SceneFile/sharedEncoded()`` includes only packaged PNG image nodes with matching
IDs/paths and explicit `templateRedistribution: allowed`. Unknown, missing, denied,
conditional, inline, and non-PNG image/asset sources become
`haishinkit.asset-placeholder` nodes with only `elements.assetId`. Geometry, node ID,
visibility, and child order are retained. The matching ledger entry loses `mediaPath`.
Unreferenced resources and ledger entries are omitted. License names alone never
grant permission; `appBundling` remains a separate declaration.

The first shared profile accepts empty `screen`/`container` elements and leaf image
or placeholder nodes. Other node types/payloads fail explicitly: their opaque fields
might contain excluded media, private URLs or inline bytes. Working saves continue
to retain unsupported objects. Shared public URLs must be HTTPS without credentials,
query strings or fragments; local paths and credential-bearing URLs in public text
are rejected. These checks are conservative and do not classify private evidence in
arbitrary prose: callers must supply public attribution only. Neither export mode
certifies legal compliance.

The permission keys are `liveStreaming`, `monetizedStreaming`, `archive`,
`templateRedistribution`, and `appBundling`; values are `allowed`, `denied`, `unknown`,
or `conditional`. Store unresolved conditions in `license.terms`. All fields except
asset `id` and root `assets` are optional. Unknown keys/values are rejected instead of
silently being dropped. Custom license URLs/terms are preserved without an SPDX ID.

Snapshot JSON, rights JSON and generated credits each have a 4 MiB limit; the manifest
has a 64 KiB limit. There are at most 256 assets, 256 media files and 260 ZIP entries.
The ZIP limit is 136 MiB, including metadata. ZIP bytes need not match across SDKs;
compare expanded entry names, decoded JSON and exact media bytes.

The existing sample editors do not yet retain rights ledgers and explicitly reject
imports with nonempty ledgers to prevent loss. Use the library APIs for 0.2.0 rights
workflows; this change does not integrate a rights editor or shared-export UI.
