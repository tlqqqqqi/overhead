/// Every module, in pill order. Shared core: a module never edits this file; it replaces the
/// contents of its own folder and keeps its class name and id.
@MainActor
enum ModuleRegistry {
    static func all() -> [any NotchModule] {
        [
            MusicModule(),
            SystemModule(),
            VPNModule(),
            CalendarModule(),
            ShelfModule(),
            TimerModule(),
            WeatherModule(),
            BluetoothModule(),
            AgentsModule(),   // last in the pill
            FocusModule(),    // no section: peeks only
            LevelModule(),    // no section: the volume and brightness strip only
        ]
    }
}
