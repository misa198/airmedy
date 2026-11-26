// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NativeLua",
    platforms: [.macOS(.v13)],
    products: [.library(name: "NativeLua", type: .static, targets: ["NativeLua"])],
    targets: [.target(name: "NativeLua", publicHeadersPath: "include")]
)
