import Foundation
import MinkLsp

/// Normalizes language identifiers used for routing and family lookup.
enum LspLanguageRouting {
    static func normalize(_ identifier: String) -> String {
        switch identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "c#", "cs": return "csharp"
        case "ts", "typescript": return "typescript"
        case "tsx", "typescriptreact", "typescript-react": return "tsx"
        case "js", "javascript", "mjs", "cjs": return "javascript"
        case "jsx", "javascriptreact", "javascript-react": return "jsx"
        case "html", "htm", "xhtml": return "html"
        case "css": return "css"
        case "scss", "sass": return "scss"
        case "less": return "less"
        case "sql", "pgsql", "psql": return "sql"
        default: return identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    /// Equivalent normalized identifiers that share one language service.
    static func aliases(for normalized: String) -> [String] {
        switch normalized {
        case "csharp": return ["csharp"]
        case "typescript", "tsx", "javascript", "jsx":
            return ["typescript", "tsx", "javascript", "jsx"]
        case "html": return ["html"]
        case "css", "scss", "less": return ["css", "scss", "less"]
        case "sql": return ["sql"]
        default: return [normalized]
        }
    }
}

/// A companion language family backed by one `LanguageServerSession`.
public enum CompanionLanguageFamily: String, CaseIterable, Sendable {
    case typescript
    case html
    case css
    case sql

    public var sourceName: String {
        switch self {
        case .typescript: return "TypeScript"
        case .html: return "HTML"
        case .css: return "CSS"
        case .sql: return "SQL"
        }
    }

    public var displayLanguage: DocumentLanguage {
        switch self {
        case .typescript: return .typescript
        case .html: return .html
        case .css: return .css
        case .sql: return .sql
        }
    }

    var languagePlugin: LanguagePluginID? {
        self == .typescript ? .typescript : nil
    }

    /// Built-in providers run in-process and need no external binary.
    var isInProcess: Bool {
        self == .html || self == .css
    }

    /// External servers that execute workspace config/code (SQL) require
    /// workspace trust; built-in HTML/CSS and bundled native Go `tsgo` do not.
    var requiresWorkspaceTrust: Bool {
        self == .sql
    }

    /// Normalized language identifiers routed to this family.
    var acceptedLanguageIDs: Set<String> {
        switch self {
        case .typescript: return ["typescript", "tsx", "javascript", "jsx"]
        case .html: return ["html"]
        case .css: return ["css", "scss", "less"]
        case .sql: return ["sql"]
        }
    }

    func accepts(_ languageIdentifier: String) -> Bool {
        acceptedLanguageIDs.contains(LspLanguageRouting.normalize(languageIdentifier))
    }

    static func family(for language: DocumentLanguage) -> CompanionLanguageFamily? {
        switch language {
        case .typescript, .tsx, .javascript, .jsx: return .typescript
        case .html: return .html
        case .css: return .css
        case .sql: return .sql
        default: return nil
        }
    }

    static func family(forLanguageIdentifier identifier: String) -> CompanionLanguageFamily? {
        let normalized = LspLanguageRouting.normalize(identifier)
        return allCases.first { $0.acceptedLanguageIDs.contains(normalized) }
    }

    /// Language identifier passed to `LanguageServerSession.open` for the
    /// first document in the family.
    func sessionLanguage(for document: WorkbenchDocument) -> String {
        switch self {
        case .typescript:
            return document.documentLanguage.lspLanguageIdentifier
        case .html:
            return "html"
        case .css:
            return "css"
        case .sql:
            return "sql"
        }
    }
}

/// Common session surface shared by `MinkLsp.CSharpSession` and
/// `MinkLsp.LanguageServerSession`, so source actions and reference search
/// operate uniformly across Roslyn and companion languages.
public protocol ManagedLanguageSession: AnyObject, Sendable {
    func syncDocument(path: String, text: String, version: Int64) throws
    func closeDocument(path: String) throws
    func completion(
        path: String,
        line: UInt32,
        character: UInt32,
        reason: CompletionReason
    ) async throws -> CompletionResult
    func resolveCompletion(path: String, data: String) async throws -> MinkLsp.CompletionItem
    func signatureHelp(path: String, line: UInt32, character: UInt32) async throws -> SignatureHelp?
    func hover(path: String, line: UInt32, character: UInt32) async throws -> HoverResult
    func findDefinition(path: String, line: UInt32, character: UInt32) async throws -> NavigationResult
    func findImplementations(path: String, line: UInt32, character: UInt32) async throws -> NavigationResult
    func findTypeDefinition(path: String, line: UInt32, character: UInt32) async throws -> NavigationResult
    func peekDefinition(
        path: String,
        line: UInt32,
        character: UInt32,
        contextLines: UInt32
    ) async throws -> PeekResult
    func startReferenceSearch(
        path: String,
        line: UInt32,
        character: UInt32,
        includeDeclaration: Bool,
        pageSize: UInt32
    ) async throws -> ReferenceSearchPage
    func streamReferenceSearch(
        path: String,
        line: UInt32,
        character: UInt32,
        includeDeclaration: Bool,
        pageSize: UInt32,
        listener: ReferenceListener?
    ) async throws -> ReferenceSearchPage
    func referenceSearchPage(searchId: String, offset: UInt32, pageSize: UInt32) throws -> ReferenceSearchPage
    func cancelReferenceSearch(searchId: String) -> Bool
    func validateReferenceSearch(searchId: String) throws -> ReferenceSearchValidation
    func quickActions(
        path: String,
        line: UInt32,
        character: UInt32,
        diagnostics: [LanguageDiagnostic]
    ) throws -> [QuickAction]
    func reviewAction(path: String, payload: String) throws -> [ReviewChange]
    func renamePlaceholder(path: String, line: UInt32, character: UInt32) throws -> String
    func reviewRename(
        path: String,
        line: UInt32,
        character: UInt32,
        newName: String
    ) throws -> [ReviewChange]
    func reviewFormat(path: String) throws -> [ReviewChange]
    func reviewFormatSelection(path: String, range: MinkLsp.LspRange) throws -> [ReviewChange]
    func validateReview(changes: [ReviewChange]) throws
}

extension MinkLsp.CSharpSession: ManagedLanguageSession {}
extension MinkLsp.LanguageServerSession: ManagedLanguageSession {}
extension MinkLsp.TypeScriptDocumentSession: ManagedLanguageSession {}

/// Live `LspService` backed by a generic UniFFI `MinkLsp.LanguageServerSession`
/// (in-process HTML/CSS or stdio `tsgo`/SQL).
public struct CompanionLspService: LspService {
    private let session: any ManagedLanguageSession
    private let languageIDs: Set<String>
    private let workspaceManaged: Bool
    var documentAccess: CompanionDocumentAccess?
    private var boundVersion: Int?

    public init(
        session: MinkLsp.LanguageServerSession,
        languageIDs: Set<String>,
        workspaceManaged: Bool = false
    ) {
        self.session = session
        self.workspaceManaged = workspaceManaged
        self.languageIDs = Set(languageIDs.map(LspLanguageRouting.normalize))
    }

    public init(
        session: MinkLsp.LanguageServerSession,
        family: CompanionLanguageFamily,
        workspaceManaged: Bool = false
    ) {
        self.init(
            session: session,
            languageIDs: family.acceptedLanguageIDs,
            workspaceManaged: workspaceManaged
        )
    }

    init(documentSession: TypeScriptDocumentSession, version: Int) {
        boundVersion = version
        session = documentSession
        languageIDs = CompanionLanguageFamily.typescript.acceptedLanguageIDs
        workspaceManaged = true
    }

    /// Directory where companion tools (`tsgo`, SQL servers) are bundled
    /// inside the app (`Mink.app/Contents/Resources/companion-tools` first,
    /// then the SwiftPM module bundle for `swift run` / `swift test`).
    /// Returns `nil` when the directory is missing or holds only `.gitkeep`.
    public static var bundledCompanionToolsDirectory: String? {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("companion-tools", isDirectory: true),
            Bundle.minkFeatures.resourceURL?.appendingPathComponent("companion-tools", isDirectory: true),
        ]
        for case let directory? in candidates {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
                  entries.contains(where: { $0 != ".gitkeep" && $0 != ".DS_Store" }) else {
                continue
            }
            return directory.path
        }
        return nil
    }

    public static var isTypeScriptAvailable: Bool {
        MinkLsp.companionToolAvailable(
            language: "typescript",
            workspaceRoot: nil,
            toolsDir: bundledCompanionToolsDirectory
        )
    }

    /// Display name of the provider that serves `family`.
    public static func providerName(
        for family: CompanionLanguageFamily,
        workspaceRoot: String? = nil,
        filePath: String? = nil,
        toolsDirectory: String? = bundledCompanionToolsDirectory
    ) -> String {
        switch family {
        case .html: return "Built-in"
        case .css: return "Biome"
        case .typescript: return "tsgo"
        case .sql:
            return sqlProviderName(
                workspaceRoot: workspaceRoot,
                filePath: filePath,
                toolsDirectory: toolsDirectory
            )
        }
    }

    private static func sqlProviderName(
        workspaceRoot: String?,
        filePath: String?,
        toolsDirectory: String?
    ) -> String {
        let hasPostgres = executableExists("postgres-language-server", toolsDirectory: toolsDirectory)
        let hasSqls = executableExists("sqls", toolsDirectory: toolsDirectory)
        let manager = FileManager.default

        let ext = filePath.map { ($0 as NSString).pathExtension.lowercased() }
        let isPostgresFile = ext == "pgsql" || ext == "psql"
        let hasPostgresConfig = workspaceRoot.map { root in
            ["postgres-language-server.jsonc", "postgrestools.jsonc"].contains { file in
                manager.fileExists(atPath: (root as NSString).appendingPathComponent(file))
            }
        } ?? false
        let isPostgresProject = isPostgresFile || hasPostgresConfig

        let hasWorkspaceSqlsConfig = workspaceRoot.map { root in
            manager.fileExists(atPath: (root as NSString).appendingPathComponent("sqls.yml"))
        } ?? false
        let hasUserSqlsConfig = ProcessInfo.processInfo.environment["HOME"].map { home in
            let path = ((home as NSString).appendingPathComponent(".config/sqls/config.yml"))
            return manager.fileExists(atPath: path)
        } ?? false
        let hasSqlsConfig = hasWorkspaceSqlsConfig || hasUserSqlsConfig

        if isPostgresProject {
            return hasPostgres ? "PostgreSQL" : (hasSqls ? "sqls" : "SQL")
        } else if hasSqlsConfig {
            return hasSqls ? "sqls" : (hasPostgres ? "PostgreSQL" : "SQL")
        } else {
            return hasPostgres ? "PostgreSQL" : (hasSqls ? "sqls" : "SQL")
        }
    }

    private static func executableExists(_ command: String, toolsDirectory: String?) -> Bool {
        let manager = FileManager.default
        var directories: [String] = []
        if let toolsDirectory {
            directories.append((toolsDirectory as NSString).appendingPathComponent(command))
            directories.append(toolsDirectory)
        }
        if let home = ProcessInfo.processInfo.environment["HOME"] {
            directories.append(
                ((home as NSString).appendingPathComponent(".mink/tools") as NSString)
                    .appendingPathComponent(command)
            )
        }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            directories.append(contentsOf: path.split(separator: ":").map(String.init))
        }
        return directories.contains { directory in
            let candidate = (directory as NSString).appendingPathComponent(command)
            return manager.isExecutableFile(atPath: candidate)
        }
    }

    private func supports(_ document: LspDocument) -> Bool {
        guard languageIDs.contains(LspLanguageRouting.normalize(document.languageId)),
              boundVersion == nil || boundVersion == document.version else { return false }
        guard let documentAccess else { return true }
        guard let path = RoslynLspService.path(for: document.uri) else { return false }
        return documentAccess.allows(path: path, version: document.version)
    }

    // MARK: - Completion and Quick Info

    public func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        guard supports(document), let path = RoslynLspService.path(for: document.uri) else {
            return CompletionPage([])
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.completion(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character),
            reason: reason
        )
        return CompletionPage(
            result.items.map(RoslynCompletionMapper.domainItem),
            isIncomplete: result.isIncomplete
        )
    }

    public func resolve(_ item: CompletionItem, in document: LspDocument) async throws -> CompletionItem {
        guard supports(document), let data = item.resolveData, let path = RoslynLspService.path(for: document.uri) else {
            return item
        }
        let resolved = try await session.resolveCompletion(path: path, data: data)
        return RoslynCompletionMapper.domainItem(resolved)
    }

    public func signatureHelp(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SignatureHelp? {
        guard supports(document), let path = RoslynLspService.path(for: document.uri) else { return nil }
        if !workspaceManaged { try sync(document, path: path) }
        return try await session.signatureHelp(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character)
        )
    }

    public func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo? {
        guard supports(document), let path = RoslynLspService.path(for: document.uri) else { return nil }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.hover(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character)
        )
        guard !result.contents.isEmpty else { return nil }
        return Self.quickInfo(
            contents: result.contents,
            documentURI: document.uri,
            rangeStartLine: result.range.map { Int($0.start.line) }
        )
    }

    /// Reuses the Roslyn hover parser for fenced markdown and falls back to a
    /// compact signature for the plain markdown emitted by in-process servers.
    static func quickInfo(
        contents: String,
        documentURI: String,
        rangeStartLine: Int?
    ) -> QuickInfo? {
        if let parsed = RoslynHoverParser.parse(
            contents: contents,
            documentURI: documentURI,
            rangeStartLine: rangeStartLine
        ) {
            return parsed
        }
        let lines = contents.components(separatedBy: .newlines)
        guard let first = lines.first(where: {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) else { return nil }
        let signature = first
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !signature.isEmpty else { return nil }
        let remainder = lines.drop { $0 != first }
            .dropFirst()
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let source = rangeStartLine.flatMap { line -> QuickInfo.SourceLocation? in
            guard line >= 0,
                  let fileName = URL(string: documentURI)?.lastPathComponent,
                  !fileName.isEmpty else { return nil }
            return QuickInfo.SourceLocation(namespace: "", fileName: fileName, line: line + 1)
        }
        return QuickInfo(
            signature: signature,
            documentation: remainder.isEmpty ? nil : remainder,
            sourceLocation: source,
            kind: .other
        )
    }

    // MARK: - Symbol navigation

    public func definition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard supports(document), let path = RoslynLspService.path(for: document.uri) else {
            return .unsupported()
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.findDefinition(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character)
        )
        return RoslynNavigationMapper.domainResult(result, kind: .definition)
    }

    public func implementations(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard supports(document), let path = RoslynLspService.path(for: document.uri) else {
            return .unsupported()
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.findImplementations(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character)
        )
        return RoslynNavigationMapper.domainResult(result, kind: .implementation)
    }

    public func typeDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard supports(document), let path = RoslynLspService.path(for: document.uri) else {
            return .unsupported()
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.findTypeDefinition(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character)
        )
        return RoslynNavigationMapper.domainResult(result, kind: .typeDefinition)
    }

    public func peekDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument,
        contextLines: Int
    ) async throws -> SymbolPeekResult {
        guard supports(document), let path = RoslynLspService.path(for: document.uri) else {
            return .unsupported()
        }
        if !workspaceManaged { try sync(document, path: path) }
        let result = try await session.peekDefinition(
            path: path,
            line: UInt32(clamping: line),
            character: UInt32(clamping: character),
            contextLines: UInt32(clamping: max(0, contextLines))
        )
        return RoslynNavigationMapper.domainPeek(result)
    }

    private func sync(_ document: LspDocument, path: String) throws {
        try session.syncDocument(path: path, text: document.text, version: Int64(document.version))
    }
}

/// Routes every `LspService` request by normalized document language ID.
public struct MultiLanguageLspService: LspService {
    private let services: [String: any LspService]
    private var documentServices: [String: any LspService] = [:]

    public init(services: [String: any LspService]) {
        var normalized: [String: any LspService] = [:]
        for (key, service) in services {
            normalized[LspLanguageRouting.normalize(key)] = service
        }
        for (key, service) in Array(normalized) {
            for alias in LspLanguageRouting.aliases(for: key) where normalized[alias] == nil {
                normalized[alias] = service
            }
        }
        self.services = normalized
    }

    init(services: [String: any LspService], documents: [String: any LspService]) {
        self.init(services: services)
        documentServices = documents
    }

    private func service(for document: LspDocument) -> (any LspService)? {
        guard RoslynLspService.path(for: document.uri) != nil else { return nil }
        let language = LspLanguageRouting.normalize(document.languageId)
        if CompanionLanguageFamily.typescript.accepts(language), !documentServices.isEmpty {
            return documentServices[document.uri]
        }
        return services[language]
    }

    public func completion(
        at line: Int,
        character: Int,
        in document: LspDocument,
        reason: CompletionReason
    ) async throws -> CompletionPage {
        guard let service = service(for: document) else { return CompletionPage([]) }
        return try await service.completion(
            at: line,
            character: character,
            in: document,
            reason: reason
        )
    }

    public func resolve(_ item: CompletionItem, in document: LspDocument) async throws -> CompletionItem {
        guard let service = service(for: document) else { return item }
        return try await service.resolve(item, in: document)
    }

    public func signatureHelp(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SignatureHelp? {
        guard let service = service(for: document) else { return nil }
        return try await service.signatureHelp(at: line, character: character, in: document)
    }

    public func hover(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> QuickInfo? {
        guard let service = service(for: document) else { return nil }
        return try await service.hover(at: line, character: character, in: document)
    }

    public func definition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard let service = service(for: document) else { return .unsupported() }
        return try await service.definition(at: line, character: character, in: document)
    }

    public func implementations(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard let service = service(for: document) else { return .unsupported() }
        return try await service.implementations(at: line, character: character, in: document)
    }

    public func typeDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument
    ) async throws -> SymbolNavigationResult {
        guard let service = service(for: document) else { return .unsupported() }
        return try await service.typeDefinition(at: line, character: character, in: document)
    }

    public func peekDefinition(
        at line: Int,
        character: Int,
        in document: LspDocument,
        contextLines: Int
    ) async throws -> SymbolPeekResult {
        guard let service = service(for: document) else { return .unsupported() }
        return try await service.peekDefinition(
            at: line,
            character: character,
            in: document,
            contextLines: contextLines
        )
    }
}

/// Companion listener hop: worker-thread callbacks hop to the main actor and
/// retain the exact family so sources never cross-talk with Roslyn or each
/// other.
final class CompanionLanguageEvents: LanguageListener, Sendable {
    @MainActor private weak var workspace: LanguageWorkspace?
    private let family: CompanionLanguageFamily

    @MainActor init(workspace: LanguageWorkspace, family: CompanionLanguageFamily) {
        self.workspace = workspace
        self.family = family
    }

    func status(state: String, detail: String, attempt: UInt32, delaySeconds: UInt32) {
        DispatchQueue.main.async { [self] in
            workspace?.receiveCompanion(
                self,
                family: family,
                state: state,
                detail: detail,
                attempt: attempt,
                delay: delaySeconds
            )
        }
    }

    func diagnostics(path: String, version: Int64, items: [LanguageDiagnostic]) {
        DispatchQueue.main.async { [self] in
            workspace?.receiveCompanion(
                self,
                family: family,
                path: path,
                version: version,
                items: items
            )
        }
    }
}


final class BoundTypeScriptEvents: TypeScriptDocumentListener, Sendable {
    @MainActor private weak var workspace: LanguageWorkspace?
    private let documentID: String
    private let bindingID: String
    private let revision: Int
    private let processID: ObjectIdentifier
    private let documentPath: String
    private let canonicalPath: String

    @MainActor init(workspace: LanguageWorkspace, documentID: String, bindingID: String, revision: Int, processID: ObjectIdentifier,
        documentPath: String, canonicalPath: String) {
        self.workspace = workspace
        self.documentID = documentID
        self.bindingID = bindingID
        self.revision = revision
        self.processID = processID
        self.documentPath = documentPath
        self.canonicalPath = canonicalPath
    }

    func status(bindingId: String, state: String, detail: String, attempt: UInt32, delaySeconds: UInt32) {
        guard bindingId == bindingID else { return }
        DispatchQueue.main.async { [self] in
            workspace?.receiveTypeScript(documentID: documentID, bindingID: bindingID,
                revision: revision, processID: processID, state: state, detail: detail)
        }
    }

    func diagnostics(bindingId: String, path: String, version: Int64, items: [LanguageDiagnostic]) {
        guard bindingId == bindingID, path == canonicalPath || path == documentPath else { return }
        DispatchQueue.main.async { [self] in
            workspace?.receiveTypeScript(documentID: documentID, bindingID: bindingID,
                revision: revision, processID: processID, path: documentPath, version: version, items: items)
        }
    }
}
