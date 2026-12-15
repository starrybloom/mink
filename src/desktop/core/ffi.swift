import CMinkFFI
import Foundation

/// Swift-friendly wrapper around the Rust backend C ABI.
/// All heap strings returned by Rust are released with `mink_string_free`.
public enum MinkFFI {
    public static func runtimeInit() -> String? {
        consume(mink_runtime_init())
    }

    public static func gitBranchIsValid(_ name: String) -> Bool {
        name.withCString { mink_git_branch_is_valid($0) != 0 }
    }

    public static func gitCommitSummary(oid: String, subject: String) -> String? {
        oid.withCString { oidPointer in
            subject.withCString { subjectPointer in
                consume(mink_git_commit_summary(oidPointer, subjectPointer))
            }
        }
    }

    public static func lspServerCommand(language: String) -> String? {
        language.withCString { consume(mink_lsp_server_command($0)) }
    }

    public static func builtinPluginCount() -> UInt32 {
        mink_plugins_builtin_count()
    }

    private static func consume(_ pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { mink_string_free(pointer) }
        return String(cString: pointer)
    }
}
