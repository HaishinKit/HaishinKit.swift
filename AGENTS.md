# Platform support

- watchOS is currently unsupported, including audio-only streaming. Before proposing watchOS support or changing platform declarations, read [Platform Support](HaishinKit/Sources/Docs.docc/platform-support.md) for the implementation constraints and conditions for reconsideration. Dependency watchOS build targets alone do not establish runtime networking support.

# GitHub Actions conventions

- Use Ruby and its standard library for helper scripts in GitHub Actions and Fastlane. Do not introduce Python for workflow helpers.
- Use shell for simple command execution. Prefer existing Fastlane lanes for shared build and release logic.
- Failure-reporting helpers must work even when dependency installation or `ruby/setup-ruby` fails: use runner-provided Ruby without Bundler or additional gems.
- If Ruby cannot reasonably satisfy a requirement, explain the constraint before introducing another scripting language.

# Pull request merges

- When asked to merge a PR, use squash by default (`gh pr merge <number> --squash`, or the equivalent GitHub option). If squash is unavailable, report the blocker instead of falling back to another method. Use another method only when explicitly requested.

# Streaming interoperability before minor releases

- Before releasing a new minor version, use the shared `haishinkit-stream-interop` skill to verify the releasing Swift implementation against localhost MediaMTX and the configured Cloudflare Stream RTMPS, SRT, and WHIP endpoints. Do not expand the local server matrix without a request.
- Use the Swift-generated test signal as the common source across Swift/Kotlin checks. Verify publishing and receiving, decoded video and non-silent audio, startup time, receiver latency, freezes, and A/V synchronization where measurable. Record the measurement boundary and clock uncertainty; report unavailable metrics explicitly.
- Update the English DocC article at `HaishinKit/Sources/Docs.docc/streaming-compatibility.md` and its Japanese companion at `HaishinKit/Sources/Docs.docc/streaming-compatibility-ja.md` with the release version, measured code revision, environment, protocol/codec settings, results, evidence, and limitations before tagging. Keep MediaMTX and Cloudflare Stream in separate sections. Curate the English article in the DocC Topics list. Missing credentials, unsupported test conditions, skipped tests, and failures are not successful verification; resolve them or obtain an explicit release exception.
- Keep these source paths and the generated latest-report URL stable and update them for each minor release; lead each edition with the exact release version, tag, and test date, and keep the measured commit hash as supplemental reproducibility information. Do not label development-run evidence as release verification. Git history preserves earlier editions. Write concise reports: keep results, conditions, retries, and untested items; put detailed reproducibility data in a supplement and maintenance instructions here. English is primary, Japanese is the maintainer's companion translation, and each repository reports its own SDK results for sponsors and adopters. Retain the actual measurement date and revision when carrying evidence forward; do not present old observations as a new test. Patch releases still require affected-case checks rather than an automatic full matrix.
- Rerun affected cases after executable code changes. Documentation-only result commits must identify the original measured revision and do not require repeating identical measurements. Keep credentials out of source, logs, and published results.

# Example applications

- Do not add or reintroduce VoiceOver-specific actions for adding, selecting, or editing ScreenObjects in the example apps. Keep accessibility labels on standard controls.

# README conventions

- Write README files for people: keep them concise, easy to scan, and focused on the library overview, installation, API documentation links, and examples.
- Use an emoji in the README title and section headings. Keep wording short and preserve the document's language.
- Place relevant, accurate build, package-distribution, platform, and license badges near the README title.
- Describe only library capabilities under Features. Introduce sample applications, their UI, screenshots, and sample-specific requirements in a separate Examples section.
- Include a minimal, usable installation example for the actual distribution channel, such as SwiftPM, JitPack, or pub.dev. Clearly distinguish development references from published release tags.
- Keep detailed API usage, lifecycle, authentication, and integration guides in the generated reference: DocC for Swift, Dokka for Kotlin/Android, and dartdoc for Dart/Flutter. Link to those references from README instead of duplicating long guides.
- Check existing README statements against the current implementation and build configuration. Update or remove obsolete version assumptions, unsupported claims, and stale instructions when editing the document.
- Prefer representative screenshots of actual example applications, labeled accurately. Keep sample UI details out of the library feature list.
- Apply this same policy across KaiwaKit and the HaishinKit Swift, Kotlin, and Dart repositories.

# Local and CI toolchain

- `.xcode-version` is the shared Xcode version for local validation, review CI, and release jobs. Run local checks through `ruby scripts/with_xcode.rb COMMAND`, for example `ruby scripts/with_xcode.rb bundle exec fastlane review`. The helper selects the pinned Xcode without changing the system-wide selection and stops when it is unavailable.
- Keep the review lane as the shared test entry point. Match CI environment flags (`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1` and `SWIFT_BACKTRACE=interactive=no`) when reproducing CI. Record any deliberate exclusions, such as camera/microphone tests; a partial local run is not an equivalent full CI result.
- When changing `.xcode-version`, confirm that the selected GitHub runner image includes that version. The `xcode-27` runner is currently GitHub’s preview image; OS and runner image revisions can still differ from a local Mac.

# Public API documentation

- Every public API must have DocC documentation, including types, initializers, properties, methods, enum cases, and public protocol requirements.
- Document parameters, return values, errors, units, valid ranges, availability, ownership, concurrency, and lifecycle constraints where applicable. Keep codec-layer capabilities distinct from transport support and runtime guarantees.
- When adding or changing public APIs, check documentation coverage and generate the affected DocC references. Update existing descriptions when the implementation or supported behavior changes.
