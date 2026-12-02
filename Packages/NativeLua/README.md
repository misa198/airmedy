# NativeLua

Pinned upstream Lua 5.4.7 from https://www.lua.org/ftp/lua-5.4.7.tar.gz for lyrics and artist artwork
provider plugins. Archive SHA-256: 9fbf5e28ef86c69858f6d3d34eccc32e911c1a28b4120ff3e84aaa70cfbf1e30.

Run `./scripts/fetch-lua.sh macos` from the repository root before opening Xcode or building. The
script downloads and verifies the pinned archive and copies the unmodified upstream `src/`
files into `Sources/NativeLua/lua/`, without the standalone interpreter/compiler (`lua.c`,
`luac.c`) and the libraries the sandbox never opens (`linit.c`, `liolib.c`, `loslib.c`,
`loadlib.c`, `ldblib.c`, `lcorolib.c`, `lutf8lib.c`). That directory is generated and ignored by
Git; rerunning the script replaces it only after download and verification succeed. To update
Lua, change the pinned version and checksum in the script.

Only the package manifest, the C bridge (`Sources/NativeLua/NativeLua.c`, public header
`include/NativeLua.h`) and attribution are maintained here. The bridge is the only code that
touches the Lua C API. The [Swift runtime](../../Airmedy/Infrastructure/Plugins/LuaPluginRuntime.swift) sees plain values and
callbacks; every Lua call that can raise an error runs inside a protected call in C, so no
`longjmp` crosses Swift frames.

The sandbox opens `base`, `table`, `string` and `math`; removes `dofile`, `loadfile`, `load`,
`require`, `collectgarbage` and `string.dump`; makes `print` a no-op; aliases `unpack` to
`table.unpack` for Lua 5.1 plugins, accepts text chunks only, caps memory per state, and polls
the host every 1,000 instructions for cancellation or deadline. It rejects garbage-collection
finalizers because Lua disables instruction hooks while running them. Cancellation continues
to interrupt execution through protected calls.

Lua is MIT licensed; see [LICENSE-Lua.txt](LICENSE-Lua.txt).
