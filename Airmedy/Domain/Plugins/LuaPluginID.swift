nonisolated enum LuaPluginID {
    static func isValid(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-z0-9][a-z0-9_-]{0,63}/#) != nil
    }
}
