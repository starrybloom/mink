import CoreGraphics
import Foundation
import MinkDesignSystem

/// Deterministic fixtures for the Application Shell checkpoint reference
/// states (Pencil boards 10–12: navigator/editor/inspector/output, long title,
/// status detail, compact shells, full screen, run unavailable, and zoom).
public enum WorkbenchCheckpointFixtures {
    public static let workspaceTitle = SampleHarborWorkspace.workspaceTitle
    public static let longWorkspaceTitle =
        "Harbor Enterprise Fulfillment Services · North America"
    public static let statusDetailText =
        "UTF-8 without byte order mark · Unix line endings (LF)"
    public static let runUnavailableExplanation =
        "Select an executable project to build and run this target."

    public static let modelsOrderDocumentID = "Models/Order.cs"
    public static let contractsOrderDocumentID = "Contracts/Order.cs"

    public static let outputLines: [String] = [
        "Building Harbor.Api (Debug, net9.0)",
        "  Harbor.Core → bin/Debug/net9.0/Harbor.Core.dll",
        "  Harbor.Api  → bin/Debug/net9.0/Harbor.Api.dll",
        "Build succeeded.  0 warnings, 0 errors.",
        "Elapsed  00:00:02.14",
    ]

    // MARK: - Documents

    private static func orderCodeLines(namespaceFolder: String) -> [CodeLine] {
        [
            CodeLine(number: 1, tokens: [
                SyntaxToken("using", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("System", .plain),
                SyntaxToken(";", .plain),
            ]),
            CodeLine(number: 2, tokens: []),
            CodeLine(number: 3, tokens: [
                SyntaxToken("namespace", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("Harbor", .plain),
                SyntaxToken(".", .plain),
                SyntaxToken(namespaceFolder, .plain),
                SyntaxToken(".", .plain),
                SyntaxToken("Models", .plain),
                SyntaxToken(";", .plain),
            ]),
            CodeLine(number: 4, tokens: []),
            CodeLine(number: 5, tokens: [
                SyntaxToken("/// <summary>", .comment),
            ]),
            CodeLine(number: 6, tokens: [
                SyntaxToken("/// An order submitted by a customer.", .comment),
            ]),
            CodeLine(number: 7, tokens: [
                SyntaxToken("/// </summary>", .comment),
            ]),
            CodeLine(number: 8, tokens: [
                SyntaxToken("public", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("sealed", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("record", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("Order", .type),
                SyntaxToken("(", .plain),
            ], isFoldable: true),
            CodeLine(number: 9, tokens: [
                SyntaxToken("    ", .plain),
                SyntaxToken("Guid", .type),
                SyntaxToken(" ", .plain),
                SyntaxToken("Id", .plain),
                SyntaxToken(",", .plain),
            ]),
            CodeLine(number: 10, tokens: [
                SyntaxToken("    ", .plain),
                SyntaxToken("Guid", .type),
                SyntaxToken(" ", .plain),
                SyntaxToken("CustomerId", .plain),
                SyntaxToken(",", .plain),
            ]),
            CodeLine(number: 11, tokens: [
                SyntaxToken("    ", .plain),
                SyntaxToken("decimal", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("Subtotal", .plain),
                SyntaxToken(",", .plain),
            ]),
            CodeLine(number: 12, tokens: [
                SyntaxToken("    ", .plain),
                SyntaxToken("DateTimeOffset", .type),
                SyntaxToken(" ", .plain),
                SyntaxToken("CreatedAt", .plain),
                SyntaxToken(")", .plain),
            ]),
            CodeLine(number: 13, tokens: [
                SyntaxToken("{", .plain),
            ]),
            CodeLine(number: 14, tokens: [
                SyntaxToken("    ", .plain),
                SyntaxToken("public", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("decimal", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("Total", .method),
                SyntaxToken("(", .plain),
                SyntaxToken("decimal", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("discount", .symbol),
                SyntaxToken(")", .plain),
            ], isFoldable: true),
            CodeLine(number: 15, tokens: [
                SyntaxToken("    {", .plain),
            ]),
            CodeLine(number: 16, tokens: [
                SyntaxToken("        ", .plain),
                SyntaxToken("if", .flow),
                SyntaxToken(" (", .plain),
                SyntaxToken("discount", .symbol),
                SyntaxToken(" < 0 || ", .plain),
                SyntaxToken("discount", .symbol),
                SyntaxToken(" > ", .plain),
                SyntaxToken("Subtotal", .plain),
                SyntaxToken(")", .plain),
            ]),
            CodeLine(number: 17, tokens: [
                SyntaxToken("            ", .plain),
                SyntaxToken("throw", .flow),
                SyntaxToken(" ", .plain),
                SyntaxToken("new", .keyword),
                SyntaxToken(" ", .plain),
                SyntaxToken("ArgumentOutOfRangeException", .type),
                SyntaxToken("(", .plain),
            ]),
            CodeLine(number: 18, tokens: [
                SyntaxToken("                ", .plain),
                SyntaxToken("nameof", .keyword),
                SyntaxToken("(", .plain),
                SyntaxToken("discount", .symbol),
                SyntaxToken("));", .plain),
            ]),
            CodeLine(number: 19, tokens: []),
            CodeLine(number: 20, tokens: [
                SyntaxToken("        ", .plain),
                SyntaxToken("return", .flow),
                SyntaxToken(" ", .plain),
                SyntaxToken("Subtotal", .plain),
                SyntaxToken(" - ", .plain),
                SyntaxToken("discount", .symbol),
                SyntaxToken(";", .plain),
            ]),
            CodeLine(number: 21, tokens: [
                SyntaxToken("    }", .plain),
            ]),
            CodeLine(number: 22, tokens: [
                SyntaxToken("}", .plain),
            ]),
        ]
    }

    private static func orderDocument(
        id: String,
        namespaceFolder: String,
        language: String = "C#"
    ) -> WorkbenchDocument {
        WorkbenchDocument(
            id: id,
            fileName: "Order.cs",
            iconKind: .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "\(id)-project", icon: .project, title: "Harbor.Api"),
                BreadcrumbSegment(id: "\(id)-folder", icon: .folder, title: "Models"),
                BreadcrumbSegment(id: "\(id)-file", icon: .fileCode, title: "Order.cs"),
                BreadcrumbSegment(id: "\(id)-symbol", icon: .symbol, title: "Order", isCurrent: true),
            ],
            codeLines: orderCodeLines(namespaceFolder: namespaceFolder),
            codeLensLines: [
                CodeLensLine(
                    id: "\(id)-lens",
                    anchorAfterLine: 7,
                    leadingText: "12 references",
                    testsPassedText: "4 tests passed"
                ),
            ],
            cursorLine: 8,
            cursorColumn: 1,
            encoding: "UTF-8",
            lineEnding: "LF",
            language: language,
            sdkLabel: ".NET 9.0"
        )
    }

    /// Full-size Application Shell Order.cs specimen (`NXTAm`).
    public static func fullOrderDocument() -> WorkbenchDocument {
        orderDocument(id: modelsOrderDocumentID, namespaceFolder: "Api")
    }

    /// Compact Order.cs specimen (`D09uU`, Harbor.Core.Models). The compact
    /// 380pt source component displays the first 17 lines.
    public static func compactOrderDocument() -> WorkbenchDocument {
        var document = orderDocument(id: modelsOrderDocumentID, namespaceFolder: "Core")
        document.codeLines = Array(document.codeLines.prefix(17))
        return document
    }

    public static func contractsOrderDocument() -> WorkbenchDocument {
        WorkbenchDocument(
            id: contractsOrderDocumentID,
            fileName: "Order.cs",
            iconKind: .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "contracts-project", icon: .project, title: "Harbor.Api"),
                BreadcrumbSegment(id: "contracts-folder", icon: .folder, title: "Contracts"),
                BreadcrumbSegment(id: "contracts-file", icon: .fileCode, title: "Order.cs"),
                BreadcrumbSegment(id: "contracts-symbol", icon: .symbol, title: "Order", isCurrent: true),
            ],
            cursorLine: 1,
            cursorColumn: 1,
            encoding: "UTF-8",
            lineEnding: "LF",
            language: "C#",
            sdkLabel: ".NET 9.0"
        )
    }

    public static func programDocument() -> WorkbenchDocument {
        WorkbenchDocument(
            id: "Program.cs",
            fileName: "Program.cs",
            iconKind: .csharp,
            cursorLine: 1,
            cursorColumn: 1,
            encoding: "UTF-8",
            lineEnding: "LF",
            language: "C#",
            sdkLabel: ".NET 9.0"
        )
    }

    // MARK: - View models

    @MainActor
    private static func baseViewModel(workspaceTitle: String) -> WorkbenchViewModel {
        let vm = WorkbenchViewModel()
        vm.workspaceTitle = workspaceTitle
        vm.branchName = SampleHarborWorkspace.branchName
        vm.targetName = SampleHarborWorkspace.targetName
        vm.destinationName = SampleHarborWorkspace.destinationName
        vm.runState = .ready
        vm.buildConfiguration = .debug
        vm.explorerMode = .solutionView
        vm.isSidebarVisible = true
        vm.preferredSidebarWidth = MinkMetrics.navigatorWidth
        vm.bottomPanelVisible = false
        vm.bottomPanelHeight = WorkbenchViewModel.checkpointBottomPanelHeight
        vm.activeBottomPanelTab = .build
        vm.outputLines = outputLines
        vm.hoveredRightRailTab = nil
        vm.isRunAvailable = true
        vm.runUnavailableReason = nil
        vm.isRunUnavailablePopoverOpen = false
        return vm
    }

    private static func configuredDocumentMap(compact: Bool) -> [String: WorkbenchDocument] {
        var map = SampleHarborWorkspace.sampleDocumentMap
        let order = compact ? compactOrderDocument() : fullOrderDocument()
        map[modelsOrderDocumentID] = order
        map[contractsOrderDocumentID] = contractsOrderDocument()
        map["Program.cs"] = programDocument()
        return map
    }

    /// Navigator/editor/inspector/output/status/full-screen base state with the
    /// three Document strip tabs (`Program.cs`, `Order.cs` Models, `Order.cs` Contracts).
    @MainActor
    public static func makeViewModel(
        workspaceTitle: String = WorkbenchCheckpointFixtures.workspaceTitle
    ) -> WorkbenchViewModel {
        let vm = baseViewModel(workspaceTitle: workspaceTitle)
        vm.configureWorkspace(
            solutionTree: SampleHarborWorkspace.solutionTree,
            fileTree: SampleHarborWorkspace.fileTree,
            documents: configuredDocumentMap(compact: false)
        )
        vm.applyDocumentState(
            documents: vm.documents,
            openDocumentIds: ["Program.cs", modelsOrderDocumentID, contractsOrderDocumentID],
            activeDocumentId: modelsOrderDocumentID,
            solutionSelection: "solution.Models.Order.cs",
            fileSelection: nil
        )
        return vm
    }

    /// No document selected state (`t5LnC` / `c5cAp`): the tree keeps its
    /// selection, while tabs, breadcrumb, editor content, and document metrics
    /// are cleared.
    @MainActor
    public static func makeNoDocumentViewModel() -> WorkbenchViewModel {
        let vm = baseViewModel(workspaceTitle: workspaceTitle)
        vm.configureWorkspace(
            solutionTree: SampleHarborWorkspace.solutionTree,
            fileTree: SampleHarborWorkspace.fileTree,
            documents: configuredDocumentMap(compact: false)
        )
        vm.applyDocumentState(
            documents: vm.documents,
            openDocumentIds: [],
            activeDocumentId: nil,
            solutionSelection: "solution.Models.Order.cs",
            fileSelection: nil
        )
        return vm
    }

    /// 720x480 compact shell state with the compact `Order.cs` specimen
    /// (`D09uU`, Harbor.Core.Models) and two open tabs.
    @MainActor
    public static func makeCompactViewModel() -> WorkbenchViewModel {
        let vm = baseViewModel(workspaceTitle: workspaceTitle)
        vm.configureWorkspace(
            solutionTree: SampleHarborWorkspace.solutionTree,
            fileTree: SampleHarborWorkspace.fileTree,
            documents: configuredDocumentMap(compact: true)
        )
        vm.applyDocumentState(
            documents: vm.documents,
            openDocumentIds: [modelsOrderDocumentID, "Program.cs"],
            activeDocumentId: modelsOrderDocumentID,
            solutionSelection: "solution.Models.Order.cs",
            fileSelection: nil
        )
        return vm
    }
}
