import CoreGraphics
import Foundation

/// Harbor sample fixtures used by tests, previews, and the explicit
/// `--demo-harbor` launch option. Never injected into a real empty workspace.
public enum SampleHarborWorkspace {
    public enum State: String, Sendable, CaseIterable {
        case noFile
        case debug
        case fileView
    }

    // MARK: - Workspace metadata

    public static let workspaceTitle = "Harbor"
    public static let branchName = "main"
    public static let targetName = "Harbor.Api"
    public static let destinationName = "My Mac"

    // MARK: - Stable node IDs

    public static let orderServiceSolutionNodeID = "solution.Services.OrderService.cs"
    public static let orderServiceFileNodeID = "file.src.Harbor.Api.Services.OrderService.cs"
    public static let fileHarborApiNodeID = "file.src.Harbor.Api"
    public static let fileProgramNodeID = "file.src.Harbor.Api.Program.cs"
    public static let solutionControllersNodeID = "solution.Controllers"

    // MARK: - Solution tree

    public static let solutionTree: [WorkspaceTreeNode] = [
        WorkspaceTreeNode(
            id: "solution.Harbor",
            name: "Harbor",
            iconKind: .solution,
            tint: .solution,
            depth: 0,
            isExpanded: true,
            isBold: true,
            children: [
                WorkspaceTreeNode(
                    id: "solution.Harbor.Api",
                    name: "Harbor.Api",
                    iconKind: .project,
                    tint: .project,
                    depth: 1,
                    isExpanded: true,
                    isBold: true,
                    children: [
                        WorkspaceTreeNode(
                            id: "solution.Dependencies",
                            name: "Dependencies",
                            iconKind: .dependencies,
                            tint: .project,
                            depth: 2
                        ),
                        WorkspaceTreeNode(
                            id: "solution.Properties",
                            name: "Properties",
                            iconKind: .folder,
                            tint: .project,
                            depth: 2
                        ),
                        WorkspaceTreeNode(
                            id: "solution.Controllers",
                            name: "Controllers",
                            iconKind: .folder,
                            tint: .project,
                            depth: 2,
                            isExpanded: true,
                            children: csharpFiles(
                                prefix: "solution.Controllers",
                                depth: 3,
                                names: ["OrdersController.cs", "UsersController.cs"]
                            )
                        ),
                        WorkspaceTreeNode(
                            id: "solution.Models",
                            name: "Models",
                            iconKind: .folder,
                            tint: .project,
                            depth: 2,
                            isExpanded: true,
                            children: csharpFiles(
                                prefix: "solution.Models",
                                depth: 3,
                                names: ["Order.cs", "OrderItem.cs", "User.cs"]
                            )
                        ),
                        WorkspaceTreeNode(
                            id: "solution.Services",
                            name: "Services",
                            iconKind: .folder,
                            tint: .project,
                            depth: 2,
                            isExpanded: true,
                            children: [
                                csharpFile(
                                    id: "solution.Services.IOrderService.cs",
                                    name: "IOrderService.cs",
                                    depth: 3
                                ),
                                csharpFile(
                                    id: "solution.Services.OrderService.cs",
                                    name: "OrderService.cs",
                                    depth: 3,
                                    badge: "M"
                                ),
                                csharpFile(
                                    id: "solution.Services.UserService.cs",
                                    name: "UserService.cs",
                                    depth: 3
                                ),
                            ]
                        ),
                        WorkspaceTreeNode(
                            id: "solution.appsettings.json",
                            name: "appsettings.json",
                            iconKind: .braces,
                            tint: .json,
                            depth: 2,
                            documentId: "appsettings.json"
                        ),
                        csharpFile(
                            id: "solution.Program.cs",
                            name: "Program.cs",
                            depth: 2,
                            badge: "M"
                        ),
                    ]
                ),
                WorkspaceTreeNode(
                    id: "solution.Harbor.Core",
                    name: "Harbor.Core",
                    iconKind: .project,
                    tint: .project,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "solution.Harbor.Data",
                    name: "Harbor.Data",
                    iconKind: .project,
                    tint: .project,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "solution.Harbor.Tests",
                    name: "Harbor.Tests",
                    iconKind: .project,
                    tint: .project,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "solution..gitignore",
                    name: ".gitignore",
                    iconKind: .gitBranch,
                    tint: .project,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "solution.README.md",
                    name: "README.md",
                    iconKind: .fileText,
                    tint: .project,
                    depth: 1,
                    documentId: "README.md"
                ),
            ]
        ),
    ]

    // MARK: - Repository file tree

    public static let fileTree: [WorkspaceTreeNode] = [
        WorkspaceTreeNode(
            id: "file.Harbor",
            name: "Harbor",
            iconKind: .folderOpen,
            tint: .project,
            depth: 0,
            isExpanded: true,
            isBold: true,
            children: [
                WorkspaceTreeNode(
                    id: "file..github",
                    name: ".github",
                    iconKind: .github,
                    tint: .config,
                    depth: 1,
                    isExpanded: true,
                    children: [
                        WorkspaceTreeNode(
                            id: "file.workflows",
                            name: "workflows",
                            iconKind: .workflow,
                            tint: .solutionAccent,
                            depth: 2,
                            isExpanded: true,
                            children: [
                                WorkspaceTreeNode(
                                    id: "file.build.yml",
                                    name: "build.yml",
                                    iconKind: .fileCode,
                                    tint: .git,
                                    depth: 3
                                ),
                                WorkspaceTreeNode(
                                    id: "file.test.yml",
                                    name: "test.yml",
                                    iconKind: .fileCode,
                                    tint: .git,
                                    depth: 3
                                ),
                            ]
                        ),
                        WorkspaceTreeNode(
                            id: "file.dependabot.yml",
                            name: "dependabot.yml",
                            iconKind: .fileCode,
                            tint: .git,
                            depth: 2
                        ),
                    ]
                ),
                WorkspaceTreeNode(
                    id: "file.docs",
                    name: "docs",
                    iconKind: .folder,
                    tint: .json,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file.src",
                    name: "src",
                    iconKind: .folderCode,
                    tint: .readme,
                    depth: 1,
                    isExpanded: true,
                    children: [
                        WorkspaceTreeNode(
                            id: "file.src.Harbor.Api",
                            name: "Harbor.Api",
                            iconKind: .folderOpen,
                            tint: .project,
                            depth: 2,
                            isExpanded: true,
                            children: [
                                WorkspaceTreeNode(
                                    id: "file.src.Harbor.Api.Controllers",
                                    name: "Controllers",
                                    iconKind: .folder,
                                    tint: .project,
                                    depth: 3
                                ),
                                WorkspaceTreeNode(
                                    id: "file.src.Harbor.Api.Models",
                                    name: "Models",
                                    iconKind: .folder,
                                    tint: .project,
                                    depth: 3
                                ),
                                WorkspaceTreeNode(
                                    id: "file.src.Harbor.Api.Properties",
                                    name: "Properties",
                                    iconKind: .folderCog,
                                    tint: .readme,
                                    depth: 3
                                ),
                                WorkspaceTreeNode(
                                    id: "file.src.Harbor.Api.Services",
                                    name: "Services",
                                    iconKind: .folderOpen,
                                    tint: .project,
                                    depth: 3,
                                    isExpanded: true,
                                    children: [
                                        csharpFile(
                                            id: "file.src.Harbor.Api.Services.IOrderService.cs",
                                            name: "IOrderService.cs",
                                            depth: 4
                                        ),
                                        csharpFile(
                                            id: "file.src.Harbor.Api.Services.OrderService.cs",
                                            name: "OrderService.cs",
                                            depth: 4,
                                            badge: "M"
                                        ),
                                        csharpFile(
                                            id: "file.src.Harbor.Api.Services.UserService.cs",
                                            name: "UserService.cs",
                                            depth: 4
                                        ),
                                    ]
                                ),
                                WorkspaceTreeNode(
                                    id: "file.src.Harbor.Api.appsettings.json",
                                    name: "appsettings.json",
                                    iconKind: .braces,
                                    tint: .json,
                                    depth: 3
                                ),
                                WorkspaceTreeNode(
                                    id: "file.src.Harbor.Api.csproj",
                                    name: "Harbor.Api.csproj",
                                    iconKind: .project,
                                    tint: .solutionAccent,
                                    depth: 3
                                ),
                                csharpFile(
                                    id: "file.src.Harbor.Api.Program.cs",
                                    name: "Program.cs",
                                    depth: 3,
                                    badge: "M"
                                ),
                            ]
                        ),
                        WorkspaceTreeNode(
                            id: "file.src.Harbor.Core",
                            name: "Harbor.Core",
                            iconKind: .folder,
                            tint: .project,
                            depth: 2
                        ),
                        WorkspaceTreeNode(
                            id: "file.src.Harbor.Data",
                            name: "Harbor.Data",
                            iconKind: .folder,
                            tint: .project,
                            depth: 2
                        ),
                    ]
                ),
                WorkspaceTreeNode(
                    id: "file.tests",
                    name: "tests",
                    iconKind: .flask,
                    tint: .tests,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file..editorconfig",
                    name: ".editorconfig",
                    iconKind: .sliders,
                    tint: .config,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file..gitattributes",
                    name: ".gitattributes",
                    iconKind: .gitBranch,
                    tint: .git,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file..gitignore",
                    name: ".gitignore",
                    iconKind: .gitBranch,
                    tint: .git,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file.Directory.Build.props",
                    name: "Directory.Build.props",
                    iconKind: .fileCog,
                    tint: .solutionAccent,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file.Directory.Packages.props",
                    name: "Directory.Packages.props",
                    iconKind: .fileCog,
                    tint: .solutionAccent,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file.global.json",
                    name: "global.json",
                    iconKind: .braces,
                    tint: .json,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file.Harbor.sln",
                    name: "Harbor.sln",
                    iconKind: .solution,
                    tint: .solutionAccent,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file.LICENSE",
                    name: "LICENSE",
                    iconKind: .scale,
                    tint: .json,
                    depth: 1
                ),
                WorkspaceTreeNode(
                    id: "file.README.md",
                    name: "README.md",
                    iconKind: .bookOpen,
                    tint: .readme,
                    depth: 1,
                    documentId: "README.md"
                ),
            ]
        ),
    ]

    // MARK: - Debug Console

    public static let consoleLogs: [ConsoleLogEntry] = [
        ConsoleLogEntry(
            id: "log-0",
            timestamp: "10:42:06",
            category: .build,
            message: "Build succeeded.  0 warnings, 0 errors  (1.42 s)"
        ),
        ConsoleLogEntry(
            id: "log-1",
            timestamp: "10:42:06",
            category: .debug,
            message: "Loaded Harbor.Api.dll  •  .NET 9.0.4  •  arm64"
        ),
        ConsoleLogEntry(
            id: "log-2",
            timestamp: "10:42:07",
            category: .info,
            message: "Listening on https://localhost:7142"
        ),
        ConsoleLogEntry(
            id: "log-3",
            timestamp: "10:42:13",
            category: .info,
            message: "POST /api/orders  application/json"
        ),
        ConsoleLogEntry(
            id: "log-4",
            timestamp: "10:42:13",
            category: .pause,
            message: "Breakpoint 1 hit in OrderService.CreateAsync()  at OrderService.cs:25",
            isEmphasized: true
        ),
    ]

    // MARK: - Documents

    public static let orderServiceDocument: WorkbenchDocument = {
        let lines: [CodeLine] = [
            line(3, [com("/// <summary>")]),
            line(4, [com("/// Creates and persists customer orders.")]),
            line(5, [com("/// </summary>")]),
            line(6, [
                com("/// <param name=\""),
                sy("db"),
                com("\">Database context for order storage.</param>"),
            ]),
            line(7, [
                pl("["),
                ty("System.ComponentModel.DisplayName"),
                pl("("),
                str("\"Order service\""),
                pl(")]"),
            ]),
            line(8, [
                kw("public"), pl(" "), kw("sealed"), pl(" "), kw("class"), pl(" "),
                ty("OrderService"), pl("("), ty("AppDbContext"), pl(" "), sy("db"),
                pl(") : "), iface("IOrderService"),
            ], foldable: true),
            line(9, [pl("{")]),
            line(10, [sp(4), com("/// <summary>")]),
            line(11, [sp(4), com("/// Calculates the order total and saves a pending order.")]),
            line(12, [sp(4), com("/// </summary>")]),
            line(13, [
                sp(4), com("/// <param name=\""), sy("request"),
                com("\">Customer details and order items.</param>"),
            ]),
            line(14, [
                sp(4), com("/// <param name=\""), sy("ct"),
                com("\">Token used to cancel the save operation.</param>"),
            ]),
            line(15, [
                sp(4), com("/// <returns>The saved <see cref=\""), ty("Order"),
                com("\"/> with its generated ID.</returns>"),
            ]),
            line(16, [
                sp(4), com("/// <exception cref=\""), ty("ArgumentException"),
                com("\">The order has no items.</exception>"),
            ]),
            line(17, [
                sp(4), pl("["), pl("System.ComponentModel."), ty("Description"), pl("("),
                str("\"Creates a pending order\""), pl(")]"),
            ]),
            line(18, [
                sp(4), kw("public"), pl(" "), kw("async"), pl(" "), ty("Task"), pl("<"),
                ty("Order"), pl("> "), me("CreateAsync"), pl("("), ty("CreateOrderRequest"),
                pl(" "), sy("request"), pl(", "), iface("CancellationToken"), pl(" "),
                sy("ct"), pl(")"),
            ], foldable: true),
            line(19, [sp(4), pl("{")]),
            line(20, [
                sp(8), kw("var"), pl(" "), sy("items"), pl(" = "), sy("request"),
                pl("."), pl("Items"), pl(";"),
            ]),
            line(21, [
                sp(8), fl("if"), pl(" ("), sy("items"), pl("."), pl("Count"),
                pl(" == "), num("0"), pl(")"),
            ]),
            line(22, [
                sp(12), fl("throw"), pl(" "), kw("new"), pl(" "), ty("ArgumentException"),
                pl("("), str("\"An order must contain at least one item.\""), pl(");"),
            ]),
            line(23, []),
            line(24, [
                sp(8), kw("var"), pl(" "), sy("total"), pl(" = "), sy("items"), pl("."),
                me("Sum"), pl("("), sy("item"), pl(" => "), sy("item"), pl("."),
                pl("Price"), pl(" * "), sy("item"), pl("."), pl("Quantity"), pl(");"),
            ]),
            line(25, [
                sp(8), activeKw("var"), pl(" "), sy("order"), pl(" = "), activeKw("new"),
                pl(" "), ty("Order"),
            ], foldable: true),
            line(26, [sp(8), pl("{")]),
            line(27, [
                sp(12), pl("CustomerId"), pl(" = "), sy("request"), pl("."),
                pl("CustomerId"), pl(","),
            ]),
            line(28, [
                sp(12), pl("Items"), pl(" = "), sy("items"), pl(","),
            ]),
            line(29, [
                sp(12), pl("Total"), pl(" = "), sy("total"), pl(","),
            ]),
            line(30, [
                sp(12), pl("Status"), pl(" = "), ty("OrderStatus"), pl("."), pl("Pending"),
            ]),
            line(31, [sp(8), pl("}"), pl(";")]),
            line(32, []),
            line(33, [
                sp(8), sy("db"), pl("."), pl("Orders"), pl("."), me("Add"), pl("("),
                sy("order"), pl(");"),
            ]),
            line(34, [
                sp(8), fl("await"), pl(" "), sy("db"), pl("."), me("SaveChangesAsync"),
                pl("("), sy("ct"), pl(");"),
            ]),
            line(35, [sp(8), fl("return"), pl(" "), sy("order"), pl(";")]),
            line(36, [sp(4), pl("}")]),
            line(37, [pl("}")]),
        ]

        return WorkbenchDocument(
            id: "OrderService.cs",
            fileName: "OrderService.cs",
            iconKind: .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "bc-project", icon: .project, title: "Harbor.Api"),
                BreadcrumbSegment(id: "bc-folder", icon: .folder, title: "Services"),
                BreadcrumbSegment(id: "bc-file", icon: .fileCode, title: "OrderService.cs"),
                BreadcrumbSegment(id: "bc-symbol", icon: .symbol, title: "OrderService"),
                BreadcrumbSegment(id: "bc-method", icon: .braces, title: "CreateAsync", isCurrent: true),
            ],
            codeLines: lines,
            codeLensLines: [
                CodeLensLine(
                    id: "lens-7",
                    anchorAfterLine: 7,
                    leadingText: "6 references   |   Last changed by Nina Chen",
                    indentColumns: 0
                ),
                CodeLensLine(
                    id: "lens-17",
                    anchorAfterLine: 17,
                    leadingText: "3 references    |",
                    testsPassedText: "4/4 tests passed",
                    actionsText: "|    Run Tests    ·    Debug Tests",
                    indentColumns: 4
                ),
            ],
            breakpointLine: 25,
            pausedLine: 25,
            inlineDebugHints: [
                InlineDebugHint(id: "hint-items", lineNumber: 20, text: "items: Count = 3", xOffset: 396),
                InlineDebugHint(id: "hint-total", lineNumber: 24, text: "total: 149.90m", xOffset: 712),
            ],
            editorGuides: [
                EditorGuide(id: "guide-scope", kind: .scope, x: 112, y: 410, height: 310),
                EditorGuide(id: "guide-init", kind: .initializer, x: 148, y: 546, height: 82),
            ],
            cursorLine: 25,
            cursorColumn: 9
        )
    }()

    public static let sampleDocuments: [WorkbenchDocument] = [
        placeholderDocument(id: "Program.cs", fileName: "Program.cs"),
        orderServiceDocument,
        placeholderDocument(id: "Order.cs", fileName: "Order.cs"),
        placeholderDocument(id: "OrdersController.cs", fileName: "OrdersController.cs"),
        placeholderDocument(id: "UsersController.cs", fileName: "UsersController.cs"),
        placeholderDocument(id: "OrderItem.cs", fileName: "OrderItem.cs"),
        placeholderDocument(id: "User.cs", fileName: "User.cs"),
        placeholderDocument(id: "IOrderService.cs", fileName: "IOrderService.cs"),
        placeholderDocument(id: "UserService.cs", fileName: "UserService.cs"),
        placeholderDocument(id: "appsettings.json", fileName: "appsettings.json", language: "JSON"),
        placeholderDocument(id: "README.md", fileName: "README.md", language: "Markdown"),
    ]

    public static var sampleDocumentMap: [String: WorkbenchDocument] {
        Dictionary(uniqueKeysWithValues: sampleDocuments.map { ($0.id, $0) })
    }

    public static func document(named id: String) -> WorkbenchDocument? {
        sampleDocumentMap[id]
    }

    // MARK: - View model factories

    @MainActor
    public static func makeViewModel(for state: State) -> WorkbenchViewModel {
        let vm = WorkbenchViewModel()
        vm.workspaceTitle = workspaceTitle
        vm.branchName = branchName
        vm.targetName = targetName
        vm.destinationName = destinationName
        vm.configureWorkspace(
            solutionTree: solutionTree,
            fileTree: fileTree,
            documents: sampleDocumentMap
        )

        switch state {
        case .noFile:
            vm.runState = .ready
            vm.buildConfiguration = .debug
            vm.explorerMode = .solutionView
            vm.isSidebarVisible = true
            vm.preferredSidebarWidth = 264
            vm.bottomPanelVisible = false
            vm.bottomPanelHeight = 201
            vm.activeBottomPanelTab = .debugConsole
            vm.hoveredRightRailTab = nil
            vm.clearDocumentState()
        case .debug:
            configureDocumentState(on: vm, explorerMode: .solutionView)
        case .fileView:
            configureDocumentState(on: vm, explorerMode: .fileView)
        }
        return vm
    }

    @MainActor
    public static func makeToolbarViewModel(
        runState: ToolbarRunState,
        buildConfiguration: BuildConfiguration = .debug
    ) -> WorkbenchViewModel {
        let vm = WorkbenchViewModel()
        vm.workspaceTitle = workspaceTitle
        vm.branchName = branchName
        vm.targetName = targetName
        vm.destinationName = destinationName
        vm.runState = runState
        vm.buildConfiguration = buildConfiguration
        return vm
    }

    @MainActor
    private static func configureDocumentState(
        on vm: WorkbenchViewModel,
        explorerMode: WorkspaceExplorerMode
    ) {
        vm.runState = .paused
        vm.buildConfiguration = .debug
        vm.explorerMode = explorerMode
        vm.isSidebarVisible = true
        vm.preferredSidebarWidth = 264
        vm.bottomPanelVisible = true
        vm.bottomPanelHeight = 201
        vm.activeBottomPanelTab = .debugConsole
        vm.consoleLogs = consoleLogs
        vm.hoveredRightRailTab = .properties
        vm.focusedRegion = .editor
        vm.applyDocumentState(
            documents: sampleDocumentMap,
            openDocumentIds: ["Program.cs", "OrderService.cs", "Order.cs", "OrdersController.cs"],
            activeDocumentId: "OrderService.cs",
            solutionSelection: orderServiceSolutionNodeID,
            fileSelection: orderServiceFileNodeID
        )
    }

    // MARK: - Tree helpers

    private static func csharpFiles(
        prefix: String,
        depth: Int,
        names: [String]
    ) -> [WorkspaceTreeNode] {
        names.map { name in
            csharpFile(id: "\(prefix).\(name)", name: name, depth: depth)
        }
    }

    private static func csharpFile(
        id: String,
        name: String,
        depth: Int,
        badge: String? = nil
    ) -> WorkspaceTreeNode {
        WorkspaceTreeNode(
            id: id,
            name: name,
            iconKind: .csharp,
            tint: .csharp,
            badge: badge,
            depth: depth,
            documentId: name
        )
    }

    private static func placeholderDocument(
        id: String,
        fileName: String,
        language: String = "C#"
    ) -> WorkbenchDocument {
        WorkbenchDocument(
            id: id,
            fileName: fileName,
            iconKind: fileName.hasSuffix(".json") ? .braces : .csharp,
            breadcrumbs: [
                BreadcrumbSegment(id: "\(id)-project", icon: .project, title: targetName),
                BreadcrumbSegment(id: "\(id)-file", icon: .fileCode, title: fileName, isCurrent: true),
            ],
            cursorLine: 1,
            cursorColumn: 1,
            language: language
        )
    }

    // MARK: - Line token helpers

    private static func line(
        _ number: Int,
        _ tokens: [SyntaxToken],
        foldable: Bool = false
    ) -> CodeLine {
        CodeLine(number: number, tokens: tokens, isFoldable: foldable)
    }

    private static func pl(_ text: String) -> SyntaxToken { SyntaxToken(text, .plain) }
    private static func kw(_ text: String) -> SyntaxToken { SyntaxToken(text, .keyword) }
    private static func activeKw(_ text: String) -> SyntaxToken { SyntaxToken(text, .activeKeyword) }
    private static func ty(_ text: String) -> SyntaxToken { SyntaxToken(text, .type) }
    private static func sy(_ text: String) -> SyntaxToken { SyntaxToken(text, .symbol) }
    private static func iface(_ text: String) -> SyntaxToken { SyntaxToken(text, .interface) }
    private static func me(_ text: String) -> SyntaxToken { SyntaxToken(text, .method) }
    private static func fl(_ text: String) -> SyntaxToken { SyntaxToken(text, .flow) }
    private static func num(_ text: String) -> SyntaxToken { SyntaxToken(text, .number) }
    private static func str(_ text: String) -> SyntaxToken { SyntaxToken(text, .string) }
    private static func com(_ text: String) -> SyntaxToken { SyntaxToken(text, .comment) }
    private static func sp(_ count: Int) -> SyntaxToken {
        SyntaxToken(String(repeating: " ", count: count), .plain)
    }
}
