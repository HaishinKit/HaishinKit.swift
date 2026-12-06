# 🛠️ Local validation

Use the repository's `.xcode-version` through `ruby scripts/with_xcode.rb`.
The default binary is libpag-xcframework v4.5.106 from SwiftPM. An optional local
binary package must contain its built XCFramework and notice collection.
Each slice uses a static `libpag.a` and a namespaced
`Headers/libpag/module.modulemap`, matching libsrt/libdatachannel's header layout.

## 📦 Sample builds

```sh
ruby Examples/scripts/prepare-pag-example.rb
ruby scripts/with_xcode.rb xcodebuild \
  -workspace Examples/Examples-PAG.xcworkspace -scheme 'Example macOS' \
  -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build
ruby scripts/with_xcode.rb xcodebuild \
  -workspace Examples/Examples-PAG.xcworkspace -scheme 'Example iOS' \
  -destination 'generic/platform=iOS Simulator' ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
```

For the standard sample, build `Examples/Examples.xcworkspace` instead. Neither that
project nor the root Swift package depends on PAG. The generated project and its local
binary path are ignored by Git; regenerate after updating the standard sample project.
Do not select tvOS or visionOS in the generated project: the PAG binary covers iOS/macOS only.
To use a self-built binary, set `PAG_XCFRAMEWORK_PACKAGE_DIR=/absolute/path/to/libpag-xcframework`
before generation. Without it, the generator removes the saved local override and
resolves the published binary, using that artifact's checksum-verified license notices.
The variable is only a generator input. Package resolution/builds read the saved
configuration, so an exported variable from a failed attempt cannot change the binary.
The local path stays in an ignored file. Switching binaries also updates a path-free
configuration comment in the module manifest to invalidate SwiftPM/Xcode caches.
Regenerate without the variable to restore the released configuration before committing.
If resolution or generation fails, the previous dependency selection, notices and
generated workspace are restored together. A failed first generation leaves no partial
workspace, notices or local override; SwiftPM's download/build caches may remain for retry.
Overlapping generator calls in the same checkout are serialized through an ignored,
checkout-local lock held until generation or restoration completes.

## 🧪 Decoder and output checks

```sh
PAG_TEST_FIXTURE=/path/to/alpha.pag \
  ruby scripts/with_xcode.rb swift test --package-path PAGHaishinKit --no-parallel
ruby scripts/with_xcode.rb swift run --package-path PAGHaishinKit PAGProbe \
  /path/to/alpha.pag /path/to/RootLayerBitmap.pag /tmp/pag-output
```

The opt-in regression shortens a source above 12 fps to one source frame and checks
that the preview decoder still returns drawable pixels. It runs native work away from
the main thread, matching the module. Without a fixture it is skipped, not verified.
The probe uses one running MediaMixer, replaces the first document with the second,
and writes two 640×360 output frames per document. Compare those images for timing
changes and transparency; encoded-frame hashes alone do not establish correct blending.
No third-party PAG assets are committed. Fetch actual files, not Git LFS pointer text.

For UI checks, choose PAG through the publishing screen, drag and resize it, replace
it with the second file, try an invalid document, and use the existing preview delete
button. Invalid replacement must retain the previous layer. On macOS, exporting with
a PAG must show the unsupported-persistence message. Successful scene replacement
and leaving publishing remove the transient PAG; same-scene edits preserve it.

These checks do not establish real-server publishing, A/V synchronization, HDR,
performance, a complete dependency/license audit, or iOS hardware behavior.

The standard review lane also runs the project-generator regression without native
PAG dependencies. To exercise the actual macOS scene models with PAG enabled:

```sh
HAISHINKIT_PAG_MODEL_TESTS=1 PAG_TEST_FIXTURE=/path/to/alpha.pag \
  LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 SWIFT_BACKTRACE=interactive=no \
  ruby scripts/with_xcode.rb ruby Examples/Tests/macos_mcp_models.rb
```

This keeps the real scene implementation and suspends only native cleanup in the test
copy, verifying overlay order, deletion, hidden replacements and scene commit before decoder release.
The optional harness also compiles the actual iOS PAG preview controller with the macOS
backend to check replacement/deletion and inactive-scene races deterministically. Only
the platform guard and suspension seams change in that test copy; this is not an iOS UI test.

The module's lifecycle tests simulate inactive/active transitions on macOS and inspect
actual MediaMixer pixels: frames stay fixed while inactive and advance again on return
without reloading the layer. They do not constitute iOS hardware/background verification.
The associated native package includes a deterministic process-exit test for the
VideoToolbox shared context holders. Assertions followed by an abnormal test-process
exit are failures, not successful runs.
