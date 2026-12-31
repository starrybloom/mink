import Foundation

public enum DebugAdapterRecovery {
    public static let guidance = "On this Apple silicon Mac, restore Mink’s bundled netcoredbg or set NETCOREDBG_PATH to a compatible executable or directory, or make it available on PATH, then choose Retry Check."

    public static let retryHelp = "Retry Check checks the debugger again, including a replaced executable. If you change NETCOREDBG_PATH or PATH in Mink’s inherited environment, relaunch Mink to use those changes. No tool is installed automatically."

    public static func status(_ resolution: DebugAdapterResolution?) -> String {
        guard let resolution else { return "Not checked" }
        if resolution.available { return "Available" }
        switch resolution.state {
        case "missing": return "Missing"
        case "incompatible": return "Incompatible"
        case "failed": return "Check failed"
        default: return "Unavailable"
        }
    }
}
