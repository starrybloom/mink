import Foundation

/// Structured symbol documentation for the Quick Info popover.
public struct QuickInfo: Identifiable, Sendable, Equatable {
    public struct Parameter: Sendable, Equatable, Hashable {
        public let name: String
        public let documentation: String?

        public init(name: String, documentation: String? = nil) {
            self.name = name
            self.documentation = documentation
        }
    }

    public struct ExceptionInfo: Sendable, Equatable, Hashable {
        public let type: String
        public let condition: String?

        public init(type: String, condition: String? = nil) {
            self.type = type
            self.condition = condition
        }
    }

    public struct SourceLocation: Sendable, Equatable, Hashable {
        public let namespace: String
        public let fileName: String
        public let line: Int

        /// Source link shown in the footer, e.g. `Order.cs:19`.
        public var fileLabel: String {
            "\(fileName):\(line)"
        }

        /// Accessible footer text joining namespace and source link.
        public var footerText: String {
            namespace.isEmpty ? fileLabel : "\(namespace) · \(fileLabel)"
        }

        public init(namespace: String, fileName: String, line: Int) {
            self.namespace = namespace
            self.fileName = fileName
            self.line = line
        }
    }

    public enum SymbolKind: String, Sendable, Equatable, Hashable {
        case method
        case property
        case field
        case type
        case other
    }

    public let kind: SymbolKind
    public let signature: String
    public let documentation: String?
    public let parameters: [Parameter]
    public let returns: String?
    public let exceptions: [ExceptionInfo]
    public let sourceLocation: SourceLocation?

    public var id: String {
        "\(kind.rawValue)|\(signature)|\(sourceLocation?.footerText ?? "")"
    }

    public var hasMethodSections: Bool {
        !parameters.isEmpty || returns != nil || !exceptions.isEmpty
    }

    public var sourceFooterText: String? {
        sourceLocation?.footerText
    }

    public init(
        signature: String,
        documentation: String? = nil,
        parameters: [Parameter] = [],
        returns: String? = nil,
        exceptions: [ExceptionInfo] = [],
        sourceLocation: SourceLocation? = nil,
        kind: SymbolKind = .method
    ) {
        self.kind = kind
        self.signature = signature
        self.documentation = documentation
        self.parameters = parameters
        self.returns = returns
        self.exceptions = exceptions
        self.sourceLocation = sourceLocation
    }
}
