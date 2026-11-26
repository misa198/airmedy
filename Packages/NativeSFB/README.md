# Native SFBAudioEngine

This package links the macOS SFBAudioEngine 0.14.0 build used by the desktop app.
The frameworks are generated inputs and are not committed.

From the repository root, after building the desktop framework for both macOS
architectures, run:

```sh
rtk proxy bash scripts/setup-sfb.sh /path/to/airmedy/internal/infra/audio/sfb_libs
```

Run this before opening `Airmedy.xcodeproj`. If Xcode still shows “Missing package
product 'NativeSFB'” after setup, refresh the local package graph with
`rtk proxy xcodebuild -resolvePackageDependencies -project Airmedy.xcodeproj -scheme Airmedy`
and reopen the project.

The setup script copies the seven required frameworks into `vendor/` and combines
the separate SFBAudioEngine macOS slices into a valid universal XCFramework. Each
framework's bundled license must remain with the binary. The script removes
SFBAudioEngine's prebuilt binary Swift module, which only loads in the compiler
that built it; Swift code imports the framework's Objective-C API through its
module map. The script ad-hoc signs and verifies the local framework copies so
XCTest can load them from the build-products directory. If an existing checkout
reports `CODESIGNING: Invalid Page` in one of these frameworks, rerun the setup
command above and rebuild the tests. Do not copy or modify the desktop database
when preparing these inputs.
