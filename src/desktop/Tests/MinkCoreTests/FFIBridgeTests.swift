import Testing
import MinkCore

@Suite("Rust FFI bridge")
struct FFIBridgeTests {
    @Test func runtimeInitReturnsReadyJSON() throws {
        let info = try #require(MinkFFI.runtimeInit())
        #expect(info.contains("\"status\":\"ready\""))
        #expect(info.contains("mink-runtime"))
    }

    @Test func gitBranchValidation() {
        #expect(MinkFFI.gitBranchIsValid("main"))
        #expect(MinkFFI.gitBranchIsValid("feature/git"))
        #expect(!MinkFFI.gitBranchIsValid("bad branch"))
        #expect(!MinkFFI.gitBranchIsValid("a..b"))
    }

    @Test func commitSummary() throws {
        let summary = try #require(MinkFFI.gitCommitSummary(oid: "abc1234def", subject: " Initial commit "))
        #expect(summary == "abc1234 Initial commit")
    }

    @Test func languageServerLookup() throws {
        let command = try #require(MinkFFI.lspServerCommand(language: "typescript"))
        #expect(command == "typescript-language-server")
        #expect(MinkFFI.lspServerCommand(language: "cobol") == nil)
    }

    @Test func builtinPluginCount() {
        #expect(MinkFFI.builtinPluginCount() == 2)
    }
}
