import Testing
import MinkGit
import MinkLsp
import MinkPlugins
import MinkRuntime

@Suite("MinkBackend UniFFI bindings")
struct FFIBridgeTests {
    @Test func runtimeInitReturnsReadyJSON() {
        let info = runtimeInit()
        #expect(info.contains("\"status\":\"ready\""))
        #expect(info.contains("mink-runtime"))
    }

    @Test func gitBranchValidation() {
        #expect(gitBranchIsValid(name: "main"))
        #expect(gitBranchIsValid(name: "feature/git"))
        #expect(!gitBranchIsValid(name: "bad branch"))
        #expect(!gitBranchIsValid(name: "a..b"))
    }

    @Test func commitSummary() {
        let summary = gitCommitSummary(oid: "abc1234def", subject: " Initial commit ")
        #expect(summary == "abc1234 Initial commit")
    }

    @Test func greetingReturnsHello() {
        let result = greeting(name: "Islam")
        #expect(result == "hello, Islam")
    }

    @Test func languageServerLookup() throws {
        let command = try #require(lspServerCommand(language: "typescript"))
        #expect(command == "typescript-language-server")
        #expect(lspServerCommand(language: "cobol") == nil)
    }

    @Test func builtinPluginCountReturnsTwo() {
        let count = builtinPluginCount()
        #expect(count == 2)
    }
}
