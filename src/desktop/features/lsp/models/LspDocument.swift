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
        case .jsonc: return "jsonc"
        case .yaml: return "yaml"
        case .toml: return "toml"
        case .markdown: return "markdown"
        case .typescript: return "typescript"
        case .tsx: return "typescriptreact"
        case .javascript: return "javascript"
        case .jsx: return "javascriptreact"
        case .xml, .msbuild, .solution: return "xml"
        case .html: return "html"
        case .css: return "css"
        case .sql: return "sql"
        case .graphql: return "graphql"
        case .protobuf: return "protobuf"
        case .shell: return "shellscript"
        case .dockerfile: return "dockerfile"
        case .patch: return "diff"
        case .fsharp: return "fsharp"
        case .visualBasic: return "vb"
        case .git, .editorConfig, .plainText: return "plaintext"
        }
    }
}
