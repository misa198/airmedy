// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NativeSFB",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NativeSFB", targets: ["SFBAudioEngine", "FLAC", "mpg123", "ogg", "opus", "vorbis", "wavpack"])],
    targets: [
        .binaryTarget(name: "SFBAudioEngine", path: "vendor/SFBAudioEngine.xcframework"),
        .binaryTarget(name: "FLAC", path: "vendor/FLAC.xcframework"),
        .binaryTarget(name: "mpg123", path: "vendor/mpg123.xcframework"),
        .binaryTarget(name: "ogg", path: "vendor/ogg.xcframework"),
        .binaryTarget(name: "opus", path: "vendor/opus.xcframework"),
        .binaryTarget(name: "vorbis", path: "vendor/vorbis.xcframework"),
        .binaryTarget(name: "wavpack", path: "vendor/wavpack.xcframework")
    ]
)
