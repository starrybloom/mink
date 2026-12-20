import Foundation

/// Snapshot of the document sent with completion and Quick Info requests.
public struct LspDocument: Sendable, Equatable {
    public let uri: String
    public let languageId: String
    public let version: Int
    public let text: String

    public init(uri: String, languageId: String, version: Int, text: String) {
        self.uri = uri
        self.languageId = languageId
        self.version = version
        self.text = text
    }
}

public extension DocumentLanguage {
    /// Language identifier understood by the language-service seam.
    var lspLanguageIdentifier: String {
        switch self {
        case .csharp: return "csharp"
        case .razor: return "razor"
        case .swift: return "swift"
        case .rust: return "rust"
        case .json: return "json"
        case .yaml: return "yaml"
        case .markdown: return "markdown"
        case .typescript: return "typescript"
        case .xml, .msbuild, .solution: return "xml"
        case .fsharp: return "fsharp"
        case .visualBasic: return "vb"
        case .git, .editorConfig, .plainText: return "plaintext"
        }
    }
}
