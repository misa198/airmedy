// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NativeAnalysis",
    platforms: [.macOS(.v13)],
    products: [.library(name: "NativeAnalysis", type: .static, targets: ["NativeAnalysis"])],
    targets: [.target(name: "NativeAnalysis", publicHeadersPath: "include",
                      cSettings: [.headerSearchPath("vendor/include")])]
)
