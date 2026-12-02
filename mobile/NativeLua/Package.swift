// swift-tools-version: 6.0
import PackageDescription

// The mobile apps' sandboxed Lua bridge for lyrics plugins (Android compiles it with CMake).
let package = Package(
    name: "NativeLua",
    platforms: [.iOS(.v18)],
    products: [.library(name: "NativeLua", type: .static, targets: ["NativeLua"])],
    targets: [.target(name: "NativeLua", publicHeadersPath: "include")]
)
