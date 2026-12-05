// swift-tools-version:6.0
import Foundation
import PackageDescription

let localConfiguration = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(".pag-binary-package-path")
let configuredPath = try? String(contentsOf: localConfiguration, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
let binaryPackage = ProcessInfo.processInfo.environment["PAG_XCFRAMEWORK_PACKAGE_DIR"] ?? configuredPath ?? "../../libpag-xcframework"
let package = Package(
    name: "PAGHaishinKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "PAGHaishinKit", targets: ["PAGHaishinKit"])],
    dependencies: [
        .package(name: "HaishinKit", path: ".."),
        .package(name: "libpag-xcframework", path: binaryPackage)
    ],
    targets: [
        .testTarget(name: "PAGHaishinKitTests", dependencies: ["PAGHaishinKit", .product(name: "libpag", package: "libpag-xcframework")], path: "Tests"),
        .executableTarget(name: "PAGProbe", dependencies: ["PAGHaishinKit"], path: "Probe"),
        .target(name: "PAGHaishinKit", dependencies: [
            .product(name: "HaishinKit", package: "HaishinKit"),
            .product(name: "libpag", package: "libpag-xcframework")
        ], path: "Sources")
    ]
)
