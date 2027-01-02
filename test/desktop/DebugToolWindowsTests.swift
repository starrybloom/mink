import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

@Suite("Debug Tool Windows & Diagnostic Tools Views")
@MainActor
struct DebugToolWindowsTests {

    // MARK: - Helpers

    private func makePausedSession(
        sessionID: UInt64 = 1,
        stopGeneration: UInt64 = 1,
        activeThreadID: Int64 = 10,
        activeFrameID: Int64 = 100
    ) -> DebugSessionSnapshot {
        DebugSessionSnapshot(
            workspacePath: "/work",
            sessionId: sessionID,
            projectName: "ShopApp",
            processName: "ShopApp",
            pid: 4242,
            ownership: .launched,
            stage: .paused,
            stopGeneration: stopGeneration,
            stopReason: .breakpoint,
            activeThreadId: activeThreadID,
            activeFrameId: activeFrameID,
            currentFile: "/work/OrderService.cs",
            currentLine: 42,
            currentColumn: 5,
            elapsedSinceResumeMs: 18,
            inFlightCommand: nil,
            hotReloadSupported: true,
            functionBreakpointsSupported: true,
            exceptionFiltersSupported: true,
            setVariableSupported: true,
            summaryMessage: "Paused at OrderService.cs:42",
            errorMessage: nil,
            hasUnseenBackgroundStop: false
        )
    }

    private func makeRunningSession(sessionID: UInt64 = 1) -> DebugSessionSnapshot {
        var session = makePausedSession(sessionID: sessionID)
        session.stage = .running
        session.stopReason = nil
        return session
    }

    private func attachPausedController(
        sessionID: UInt64 = 1,
        frames: [DebugStackFrame] = [],
        threads: [DebugThreadInfo] = [],
        locals: [DebugVariableNode] = [],
        autos: [DebugVariableNode] = []
    ) -> (DebugController, MockDebugBackend) {
        let backend = MockDebugBackend()
        let session = makePausedSession(sessionID: sessionID)
        backend.setSession(session)
        backend.setThreads(threads)
        backend.setCallStack(frames, forThread: session.activeThreadId ?? 10)
        backend.setVariables(
            DebugVariablesSnapshot(
                sessionID: sessionID,
                stopGeneration: session.stopGeneration,
                frameID: session.activeFrameId ?? 100,
                locals: locals,
                autos: autos
            ),
            forFrame: session.activeFrameId ?? 100
        )
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        controller.selectSession(sessionID: sessionID)
        return (controller, backend)
    }

    // MARK: - 1. DebugVariablesTreeView & Support (#124, #125)

    @Test("Search respects depth, follows only matching paths, and wraps in both directions")
    func debuggerDepthAndNavigation() async {
        let root = DebugVariableNode(id: "r", name: "order", value: "{Order}", variablesReference: 7, hasChildren: true)
        let child = DebugVariableNode(id: "c", name: "items", value: "Count = 2", variablesReference: 8, hasChildren: true)
        let unrelated = DebugVariableNode(id: "u", name: "other", value: "{Other}", variablesReference: 9, hasChildren: true)
        let (controller, backend) = attachPausedController(locals: [root])
        backend.setExpandResult([child, unrelated], forReference: 7)
        backend.setExpandResult([root, DebugVariableNode(id: "a", name: "[0]", value: "abc"),
                                 DebugVariableNode(id: "b", name: "[1]", value: "ABC")], forReference: 8)
        let nav = DebugVariableNavigation()
        nav.query = "abc"
        nav.depth = 1
        await nav.find(roots: [root], controller: controller, backwards: false)
        #expect(backend.expandCalls.isEmpty)
        nav.depth = 2
        await nav.find(roots: [root], controller: controller, backwards: false)
        #expect(backend.expandCalls.map(\.reference) == [7])
        #expect(controller.expandedVariableChildren.isEmpty)
        nav.depth = 3
        await nav.find(roots: [root], controller: controller, backwards: false)
        #expect(nav.matches.count == 2)
        #expect(nav.selected == nav.matches.first)
        #expect(controller.expandedVariableChildren[9] == nil)
        #expect(backend.expandCalls.first { $0.reference == 8 }?.ancestors == [7])
        nav.advance(backwards: true)
        #expect(nav.selected == nav.matches.last)
        nav.advance(backwards: false)
        #expect(nav.selected == nav.matches.first)
        let expanded = controller.expandedVariableChildren
        controller.collapseVariable(reference: 8)
        nav.expansionsChanged(from: expanded, to: controller.expandedVariableChildren)
        #expect(!nav.completed && nav.matches.isEmpty)
        await nav.find(roots: [root], controller: controller, backwards: true)
        #expect(nav.matches.count == 2 && nav.selected == nav.matches.last)
        #expect(backend.expandCalls.filter { $0.reference == 7 }.count == 2)
        nav.query = ""
        #expect(nav.matches.isEmpty)
    }

    @Test("Cancelling inspection search never opens an unfinished branch")
    func cancelledVariableSearch() async {
        let root = DebugVariableNode(id: "r", name: "order", value: "", variablesReference: 7, hasChildren: true)
        let (controller, backend) = attachPausedController(locals: [root])
        backend.setExpandResult([DebugVariableNode(id: "c", name: "item", value: "abc")], forReference: 7)
        let nav = DebugVariableNavigation()
        nav.query = "abc"
        nav.submit(roots: [root], controller: controller)
        nav.query = ""
        await Task.yield()
        #expect(controller.expandedVariableChildren.isEmpty)
        #expect(!nav.searching && nav.matches.isEmpty)
    }

    @Test("Nested variable search enforces expansion and node budgets and skips unexpanded metadata groups (#866)")
    func nestedSearchBudgetsAndGroups() async {
        let root = DebugVariableNode(id: "root", name: "root", value: "", variablesReference: 1, hasChildren: true)
        let (controller, backend) = attachPausedController(locals: [root])
        let children = (0..<210).map { i in
            DebugVariableNode(id: "c\(i)", name: "child\(i)", value: "", variablesReference: UInt64(100 + i), hasChildren: true)
        }
        backend.setExpandResult(children, forReference: 1)
        for i in 0..<210 {
            backend.setExpandResult([DebugVariableNode(id: "leaf\(i)", name: "leaf\(i)", value: "x")], forReference: UInt64(100 + i))
        }
        let expansionNav = DebugVariableNavigation()
        expansionNav.query = "nomatch"
        expansionNav.depth = 3
        await expansionNav.find(roots: [root], controller: controller, backwards: false)
        #expect(backend.expandCalls.count == DebugController.variableSearchExpandBudget)
        #expect(expansionNav.limitMessage?.contains("200") == true)

        let bigRoot = DebugVariableNode(id: "big", name: "big", value: "", variablesReference: 1, hasChildren: true)
        let (nodeController, nodeBackend) = attachPausedController(locals: [bigRoot])
        let many = (0..<100).map { i in
            DebugVariableNode(id: "b\(i)", name: "b\(i)", value: "", variablesReference: UInt64(200 + i), hasChildren: true)
        }
        nodeBackend.setExpandResult(many, forReference: 1)
        for i in 0..<100 {
            nodeBackend.setExpandResult(
                (0..<100).map { j in DebugVariableNode(id: "n\(i)-\(j)", name: "n", value: "x") },
                forReference: UInt64(200 + i)
            )
        }
        let nodeNav = DebugVariableNavigation()
        nodeNav.query = "none"
        nodeNav.depth = 3
        await nodeNav.find(roots: [bigRoot], controller: nodeController, backwards: false)
        #expect(nodeNav.limitMessage?.contains("2,000") == true)
        #expect(nodeBackend.expandCalls.count < DebugController.variableSearchExpandBudget)

        let groupRoot = DebugVariableNode(id: "groupRoot", name: "groupRoot", value: "", variablesReference: 1, hasChildren: true)
        let privateGroup = DebugVariableNode(id: "np", name: "Non-Public members", value: "", variablesReference: 2, hasChildren: true)
        let (groupController, groupBackend) = attachPausedController(locals: [groupRoot])
        groupBackend.setExpandResult([privateGroup], forReference: 1)
        groupBackend.setExpandResult([DebugVariableNode(id: "secret", name: "secret", value: "x")], forReference: 2)
        let groupNav = DebugVariableNavigation()
        groupNav.query = "secret"
        groupNav.depth = 3
        await groupNav.find(roots: [groupRoot], controller: groupController, backwards: false)
        #expect(groupBackend.expandCalls.map(\.reference) == [1])
        #expect(groupNav.matches.isEmpty)

        groupController.expandVariable(reference: 2, ancestors: [1])
        for _ in 0..<8 { await Task.yield() }
        #expect(groupController.expandedVariableChildren[2]?.count == 1)
        let expandCallsBeforeExpandedSearch = groupBackend.expandCalls.count
        await groupNav.find(roots: [groupRoot], controller: groupController, backwards: false)
        #expect(groupNav.matches.count == 1)
        #expect(groupBackend.expandCalls.dropFirst(expandCallsBeforeExpandedSearch).map(\.reference) == [1])
    }

    @Test("Cancelling nested search drops late results within one adapter call (#866)")
    func cancelNestedSearchDropsLateResult() async {
        let root = DebugVariableNode(id: "root", name: "root", value: "", variablesReference: 1, hasChildren: true)
        let (controller, backend) = attachPausedController(locals: [root])
        backend.useQueuedCallExecutor()
        let release = DispatchSemaphore(value: 0)
        backend.setExpandHandler { _, _, _, _ in
            _ = release.wait(timeout: .now() + 2)
            return [DebugVariableNode(id: "hit", name: "secret", value: "x")]
        }
        let nav = DebugVariableNavigation()
        nav.query = "secret"
        nav.depth = 3
        nav.submit(roots: [root], controller: controller)
        for _ in 0..<200 {
            if !backend.expandCalls.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(!backend.expandCalls.isEmpty)
        #expect(nav.searching)
        nav.cancelSearch()
        release.signal()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(!nav.searching)
        #expect(!nav.completed)
        #expect(nav.matches.isEmpty)
        #expect(nav.limitMessage == nil)
        #expect(controller.expandedVariableChildren.isEmpty)
    }

    @Test("Search finds expanded children, formatted numbers and errors without following cycles")
    func searchVisibleVariables() {
        let list = DebugVariableNode(id: "list", name: "dinosaurs", value: "Count = 1", variablesReference: 7, hasChildren: true)
        let child = DebugVariableNode(id: "child", name: "[0]", value: "Tyrannosaurus")
        let children: [UInt64: [DebugVariableNode]] = [7: [list, child]]
        let watch = DebugWatchEntry(id: "w", expression: "dinosaurs", variablesReference: 7, hasChildren: true, isStale: false)
        #expect(DebugAutosLocalsSupport.filterNodes([list], query: " tyranno ", expanded: children) == [list])
        #expect(DebugWatchSupport.filterEntries([watch], query: "TYRANNO", expanded: children) == [watch])
        #expect(DebugWatchSupport.filterEntries([watch], query: "tyranno").isEmpty)
        #expect(DebugAutosLocalsSupport.filterNodes([list], query: "missing", expanded: children).isEmpty)
        let number = DebugVariableNode(id: "n", name: "n", value: "255", typeName: "int")
        #expect(DebugAutosLocalsSupport.filterNodes([number], query: "00ff", hexadecimal: true) == [number])
        let error = DebugWatchEntry(id: "e", expression: "missing", errorMessage: "CS0103")
        #expect(DebugWatchSupport.filterEntries([error], query: "cs0103") == [error])
    }

    @Test("Debugger column dividers stay ordered after resizing a narrow dock")
    func debugColumnWidths() {
        for width in [CGFloat(260), 420, 700, 1500] {
            let columns = DebugVariableColumns(width: width, nameEnd: 0.99, valueEnd: 0.01)
            #expect(columns.name > 0 && columns.value > 0)
            #expect(columns.name + columns.value < width)
            #expect(columns.type == width - columns.name - columns.value)
        }
    }

    @Test("Variable tree flattens nested children lazily with cycle protection")
    func variableTreeFlatteningAndCycleGuard() {
        let rootA = DebugVariableNode(
            id: "a",
            name: "order",
            value: "Order { Id = 7 }",
            typeName: "ShopApp.Order",
            evaluateName: "order",
            variablesReference: 10,
            hasChildren: true,
            changed: false,
            canSetValue: false
        )
        let childItems = DebugVariableNode(
            id: "items",
            name: "Items",
            value: "Count = 2",
            typeName: "List<OrderItem>",
            evaluateName: "order.Items",
            variablesReference: 20,
            hasChildren: true,
            changed: true,
            canSetValue: false
        )
        let cyclicBackRef = DebugVariableNode(
            id: "parent",
            name: "Parent",
            value: "Order { Id = 7 }",
            typeName: "ShopApp.Order",
            evaluateName: "order.Items.Parent",
            variablesReference: 10,
            hasChildren: true,
            changed: false,
            canSetValue: false
        )
        let leafCount = DebugVariableNode(
            id: "count",
            name: "Count",
            value: "2",
            typeName: "int",
            evaluateName: "order.Items.Count",
            variablesReference: 0,
            hasChildren: false,
            changed: true,
            canSetValue: true
        )

        let rows = DebugVariableTreeSupport.flattenTree(
            roots: [rootA],
            expandedChildren: [
                10: [childItems],
                20: [cyclicBackRef, leafCount],
            ],
            expandingRefs: [],
            expansionErrors: [:]
        )

        #expect(rows.count == 4)
        #expect(rows[0].depth == 0)
        #expect(rows[0].isExpanded == true)
        #expect(rows[0].ancestors == [])
        #expect(rows[1].depth == 1)
        #expect(rows[1].parentReference == 10)
        #expect(rows[1].ancestors == [10])
        #expect(rows[2].depth == 2)
        #expect(rows[2].node.name == "Parent")
        // Cycle guard stops cyclicBackRef (ref 10 already in ancestors [10, 20]) from re-expanding.
        #expect(rows[2].isExpanded == false)
        #expect(rows[3].depth == 2)
        #expect(rows[3].node.name == "Count")
        #expect(rows[3].parentReference == 20)
    }

    @Test("Variable tree row expansion error preserves sibling rows")
    func variableTreeRowScopedExpansionError() {
        let first = DebugVariableNode(
            id: "bad",
            name: "brokenProp",
            value: "{...}",
            typeName: "MyType",
            variablesReference: 55,
            hasChildren: true
        )
        let sibling = DebugVariableNode(
            id: "good",
            name: "total",
            value: "42.50m",
            typeName: "decimal",
            variablesReference: 0,
            hasChildren: false
        )

        let rows = DebugVariableTreeSupport.flattenTree(
            roots: [first, sibling],
            expandedChildren: [:],
            expandingRefs: [],
            expansionErrors: [55: "Evaluation timed out"]
        )

        #expect(rows.count == 2)
        #expect(rows[0].expansionError == "Evaluation timed out")
        #expect(rows[1].node.name == "total")
        #expect(rows[1].expansionError == nil)
    }

    @Test("Variable copyable expression and non-color accessibility description")
    func variableTreeCopyAndAccessibility() {
        let nodeWithEval = DebugVariableNode(
            id: "1",
            name: "[0]",
            value: "\"SKU-1\"",
            typeName: "string",
            evaluateName: "items[0]",
            changed: true
        )
        let nodeWithoutEval = DebugVariableNode(
            id: "2",
            name: "total",
            value: "10",
            typeName: "int",
            evaluateName: nil,
            changed: false
        )

        #expect(DebugVariableTreeSupport.copyableExpression(for: nodeWithEval) == "items[0]")
        #expect(DebugVariableTreeSupport.copyableExpression(for: nodeWithoutEval) == "total")

        let changedDesc = DebugVariableTreeSupport.accessibilityValueDescription(for: nodeWithEval)
        #expect(changedDesc.contains("Changed"))
        #expect(changedDesc.contains("string"))
        #expect(changedDesc.contains("\"SKU-1\""))

        let normalDesc = DebugVariableTreeSupport.accessibilityValueDescription(for: nodeWithoutEval)
        #expect(!normalDesc.contains("Changed"))
    }

    // MARK: - 2. DebugBreakpointsWindowView & Support (#821, #118-#120)

    @Test("Breakpoint formatting covers source, bound shift, function, conditions, and glyphs")
    func breakpointFormattingAndGlyphs() {
        let sourceCond = SessionBreakpoint(
            id: "bp-1",
            kind: .source,
            canonicalPath: "/work/src/OrderService.cs",
            requestedLine: 40,
            boundLine: 42,
            functionName: nil,
            enabled: true,
            condition: "order.Total > 100",
            hitCountOperator: .greaterOrEqual,
            hitCountValue: 3,
            verificationState: .verified,
            verificationMessage: "Bound at line 42",
            sessionId: 1
        )
        let disabledBp = SessionBreakpoint(
            id: "bp-2",
            kind: .source,
            canonicalPath: "/work/src/Program.cs",
            requestedLine: 12,
            boundLine: 12,
            functionName: nil,
            enabled: false,
            condition: nil,
            hitCountOperator: nil,
            hitCountValue: nil,
            verificationState: .verified,
            verificationMessage: nil,
            sessionId: 1
        )
        let funcWarning = SessionBreakpoint(
            id: "bp-3",
            kind: .function,
            canonicalPath: nil,
            requestedLine: nil,
            boundLine: nil,
            functionName: "ShopApp.OrderService.Submit",
            enabled: true,
            condition: nil,
            hitCountOperator: .equal,
            hitCountValue: 5,
            verificationState: .warning,
            verificationMessage: "No symbols loaded for module",
            sessionId: 1
        )

        #expect(DebugBreakpointsWindowSupport.glyphState(for: sourceCond) == .verified)
        #expect(DebugBreakpointsWindowSupport.hasConditionOrHitCount(sourceCond) == true)
        #expect(DebugBreakpointsWindowSupport.locationDisplay(for: sourceCond) == "OrderService.cs, line 42")
        let summary = DebugBreakpointsWindowSupport.conditionSummary(for: sourceCond)
        #expect(summary?.contains("order.Total > 100") == true)
        #expect(summary?.contains(">= 3") == true)

        #expect(DebugBreakpointsWindowSupport.glyphState(for: disabledBp) == .disabled)
        #expect(DebugBreakpointsWindowSupport.hasConditionOrHitCount(disabledBp) == false)
        #expect(DebugBreakpointsWindowSupport.conditionSummary(for: disabledBp) == nil)

        #expect(DebugBreakpointsWindowSupport.glyphState(for: funcWarning) == .warning)
        #expect(DebugBreakpointsWindowSupport.locationDisplay(for: funcWarning) == "ShopApp.OrderService.Submit")
        #expect(DebugBreakpointsWindowSupport.conditionSummary(for: funcWarning)?.contains("= 5") == true)
        #expect(DebugBreakpointsWindowSupport.tooltipText(for: funcWarning).contains("No symbols loaded"))

        #expect(DebugBreakpointsWindowSupport.areAllEnabled([sourceCond, funcWarning]) == true)
        #expect(DebugBreakpointsWindowSupport.areAllEnabled([sourceCond, disabledBp]) == false)
        #expect(DebugBreakpointsWindowSupport.areAllEnabled([]) == false)
        #expect(DebugBreakpointsWindowSupport.canEnableAll([sourceCond, disabledBp]))
        #expect(!DebugBreakpointsWindowSupport.canEnableAll([sourceCond, funcWarning]))
        #expect(DebugBreakpointsWindowSupport.canDisableAll([sourceCond, disabledBp]))
        #expect(!DebugBreakpointsWindowSupport.canDisableAll([disabledBp]))
        #expect(!DebugBreakpointsWindowSupport.canEnableAll([]))
        #expect(!DebugBreakpointsWindowSupport.canDisableAll([]))
    }

    @Test("Breakpoint search matches row text, and accepted function breakpoints are not unresolved (#1099, #1100)")
    func breakpointRowSearchAndFunctionState() {
        let (controller, backend) = attachPausedController()
        let source = SessionBreakpoint(
            id: "bp-line", kind: .source, canonicalPath: "/work/Program.cs",
            requestedLine: 13, boundLine: 13, functionName: nil, enabled: true,
            condition: "x > 0", hitCountOperator: nil, hitCountValue: nil,
            verificationState: .verified, verificationMessage: nil, sessionId: nil
        )
        let function = SessionBreakpoint(
            id: "bp-fn", kind: .function, canonicalPath: nil,
            requestedLine: nil, boundLine: nil, functionName: "Greeter.Greet", enabled: true,
            condition: nil, hitCountOperator: nil, hitCountValue: nil,
            verificationState: .pending, verificationMessage: nil, sessionId: 1
        )
        backend.setBreakpoints([source, function])
        controller.applyBreakpointUpdate(makeBreakpointEvent(
            workspacePath: "/work", sessionId: 1, breakpoints: [source, function], warningMessage: nil
        ))

        for query in ["line 13", "Program.cs, line 13", "Condition: x"] {
            controller.breakpointsSearchQuery = query
            #expect(controller.filteredBreakpoints.map(\.id) == ["bp-line"], "\(query)")
        }
        #expect(DebugBreakpointsWindowSupport.resolvedLocationDisplay(for: function) == "Pending")
        #expect(DebugBreakpointsWindowSupport.resolvedLocationDisplay(for: function, isSessionActive: false) == "Not resolved")
    }

    @Test("Breakpoints window exposes separate Enable All and Disable All commands in mixed state (#867)")
    func breakpointsEnableDisableAllCommands() {
        let (controller, backend) = attachPausedController()
        let enabled = SessionBreakpoint(
            id: "bp-enabled", kind: .source, canonicalPath: "/work/A.cs",
            requestedLine: 1, boundLine: 1, functionName: nil, enabled: true,
            condition: "x > 0", hitCountOperator: nil, hitCountValue: nil,
            verificationState: .verified, verificationMessage: nil, sessionId: nil
        )
        let disabled = SessionBreakpoint(
            id: "bp-disabled", kind: .source, canonicalPath: "/work/A.cs",
            requestedLine: 2, boundLine: nil, functionName: nil, enabled: false,
            condition: nil, hitCountOperator: nil, hitCountValue: nil,
            verificationState: .disabled, verificationMessage: nil, sessionId: nil
        )
        backend.setBreakpoints([enabled, disabled])
        controller.applyBreakpointUpdate(makeBreakpointEvent(
            workspacePath: "/work", sessionId: nil, breakpoints: [enabled, disabled], warningMessage: nil
        ))
        #expect(controller.breakpoints.count == 2)
        #expect(DebugBreakpointsWindowSupport.glyphState(for: disabled, isSessionActive: true) == .disabled)
        #expect(DebugBreakpointsWindowSupport.canEnableAll(controller.breakpoints))
        #expect(DebugBreakpointsWindowSupport.canDisableAll(controller.breakpoints))

        let elements = AccessibilityAuditHelper.audit(
            DebugBreakpointsWindowView(controller: controller),
            size: CGSize(width: 680, height: 360),
            appearance: .darkAqua
        )
        #expect(elements.first { $0.identifier == "debug.breakpoints.enableAll" }?.isEnabled == true)
        #expect(elements.first { $0.identifier == "debug.breakpoints.disableAll" }?.isEnabled == true)
        #expect(DebugBreakpointGlyphView(kind: .warning, isConditional: true, isSessionActive: true).kind == .warning)
    }

    @Test("Breakpoints controller search, toggle all, navigation, and conditions peek")
    func breakpointsControllerBindings() {
        let backend = MockDebugBackend()
        let bp1 = SessionBreakpoint(
            id: "bp-1",
            kind: .source,
            canonicalPath: "/work/OrderService.cs",
            requestedLine: 42,
            boundLine: 42,
            functionName: nil,
            enabled: true,
            condition: "x > 0",
            hitCountOperator: nil,
            hitCountValue: nil,
            verificationState: .verified,
            verificationMessage: nil,
            sessionId: nil
        )
        let bp2 = SessionBreakpoint(
            id: "bp-2",
            kind: .function,
            canonicalPath: nil,
            requestedLine: nil,
            boundLine: nil,
            functionName: "Checkout.Pay",
            enabled: true,
            condition: nil,
            hitCountOperator: nil,
            hitCountValue: nil,
            verificationState: .pending,
            verificationMessage: nil,
            sessionId: nil
        )
        backend.setBreakpoints([bp1, bp2])

        let controller = DebugController()
        var opened: (String, UInt32)?
        controller.onOpenLocation = { path, line, _ in opened = (path, line) }
        controller.attachBackend(backend, workspaceRoot: "/work")

        controller.breakpointsSearchQuery = "Checkout"
        #expect(controller.filteredBreakpoints.map(\.id) == ["bp-2"])
        controller.breakpointsSearchQuery = ""
        #expect(controller.filteredBreakpoints.count == 2)

        controller.navigateToBreakpoint(bp1)
        #expect(opened?.0 == "/work/OrderService.cs")
        #expect(opened?.1 == 42)

        controller.openBreakpointSettingsPeek(breakpointID: "bp-1")
        #expect(controller.editingBreakpointID == "bp-1")
        #expect(controller.editingCondition == "x > 0")

        controller.setAllBreakpointsEnabled(false)
        #expect(controller.breakpoints.allSatisfy { !$0.enabled })
    }

    // MARK: - 3. DebugExceptionSettingsView & Support (#121)

    @Test("Exception rules group under CLR first and sort alphabetically")
    func exceptionSettingsGroupingAndCapabilities() {
        let rules = [
            ExceptionRule(exceptionType: "System.NullReferenceException", category: "Common Language Runtime Exceptions", breakWhenThrown: true, breakOnUserUnhandled: true),
            ExceptionRule(exceptionType: "System.ArgumentException", category: "Common Language Runtime Exceptions", breakWhenThrown: false, breakOnUserUnhandled: true),
            ExceptionRule(exceptionType: "MyApp.DomainException", category: "Custom Exceptions", breakWhenThrown: true, breakOnUserUnhandled: false, isCustom: true),
        ]

        let groups = DebugExceptionSettingsSupport.groupRules(rules)
        #expect(groups.count == 2)
        #expect(groups[0].category == "Common Language Runtime Exceptions")
        #expect(groups[0].rules.map(\.exceptionType) == [
            "System.ArgumentException",
            "System.NullReferenceException",
        ])
        #expect(groups[0].thrownCount == 1)
        #expect(groups[0].userUnhandledCount == 2)
        #expect(groups[1].category == "Custom Exceptions")

        let limitedCaps = ExceptionCapabilities(
            supportsThrown: true,
            supportsUserUnhandled: false,
            supportsPerTypeFilters: false,
            explanation: "netcoredbg supports all-thrown and user-unhandled categories without per-type filtering."
        )
        #expect(DebugExceptionSettingsSupport.canToggleThrown(limitedCaps) == true)
        #expect(DebugExceptionSettingsSupport.canToggleUserUnhandled(limitedCaps) == false)
        #expect(DebugExceptionSettingsSupport.canAddCustomExceptions(limitedCaps) == false)
        #expect(DebugExceptionSettingsSupport.capabilityBannerMessage(for: limitedCaps)?.contains("per-type filtering") == true)

        let fullCaps = ExceptionCapabilities(
            supportsThrown: true,
            supportsUserUnhandled: true,
            supportsPerTypeFilters: true,
            explanation: "All supported"
        )
        #expect(DebugExceptionSettingsSupport.capabilityBannerMessage(for: fullCaps) == nil)
    }

    // MARK: - 4. DebugCallStackThreadsView & Support (#123, #822)

    @Test("Call stack collapses external frames, highlights active and caller frames, formats source")
    func callStackDisplayItemsAndIndicators() {
        let topFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 100,
            moduleName: "ShopApp.dll",
            methodSignature: "OrderService.Submit(Order order)",
            sourceFile: "/work/OrderService.cs",
            sourceLine: 42,
            isExternalCode: false,
            hasSource: true
        )
        let ext1 = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 101,
            moduleName: "System.Private.CoreLib.dll",
            methodSignature: "System.Threading.Tasks.Task.Execute()",
            isExternalCode: true,
            hasSource: false
        )
        let ext2 = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 102,
            moduleName: "Microsoft.AspNetCore.dll",
            methodSignature: "Middleware.InvokeAsync()",
            isExternalCode: true,
            hasSource: false
        )
        let callerFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 103,
            moduleName: "ShopApp.dll",
            methodSignature: "CheckoutController.Post()",
            sourceFile: "/work/CheckoutController.cs",
            sourceLine: 19,
            isExternalCode: false,
            hasSource: true
        )
        let allFrames = [topFrame, ext1, ext2, callerFrame]

        let collapsed = DebugCallStackSupport.buildDisplayItems(
            frames: allFrames,
            activeFrame: topFrame,
            selectedCallerFrame: callerFrame,
            showExternalCode: false
        )
        #expect(collapsed.count == 3)
        if case .frame(let f0, let ind0) = collapsed[0] {
            #expect(f0.frameID == 100)
            #expect(ind0 == .activeExecution)
        } else {
            Issue.record("Expected top frame at index 0")
        }
        if case .collapsedExternal(_, let count, let firstID) = collapsed[1] {
            #expect(count == 2)
            #expect(firstID == 101)
        } else {
            Issue.record("Expected collapsed external code row at index 1")
        }
        if case .frame(let f2, let ind2) = collapsed[2] {
            #expect(f2.frameID == 103)
            #expect(ind2 == .selectedCaller)
        } else {
            Issue.record("Expected caller frame at index 2")
        }

        let expanded = DebugCallStackSupport.buildDisplayItems(
            frames: allFrames,
            activeFrame: topFrame,
            selectedCallerFrame: callerFrame,
            showExternalCode: true
        )
        #expect(expanded.count == 4)

        #expect(DebugCallStackSupport.sourceLocationLabel(for: topFrame) == "OrderService.cs:42")
        #expect(DebugCallStackSupport.sourceLocationLabel(for: ext1) == "Source not available")
        #expect(DebugCallStackSupport.formattedCopyLine(for: topFrame) == "ShopApp.dll!OrderService.Submit(Order order) (OrderService.cs:42)")
    }

    @Test("A partial inclusive size reads as a lower bound and fits its column (#873)")
    func partialInclusiveSize() {
        let bytes: UInt64 = 13_002_342
        #expect(DiagnosticFormatting.formatInclusiveSize(bytes, isPartial: false) == "12.4 MB")
        #expect(DiagnosticFormatting.formatInclusiveSize(bytes, isPartial: true) == "≥ 12.4 MB")
        #expect(DiagnosticFormatting.inclusiveSizeTooltip(bytes)
            == "At least 12.4 MB. Mink reached its traversal limit before counting everything.")
        #expect(DiagnosticFormatting.partialInclusiveSizeAccessibilityLabel(bytes)
            == "Inclusive size, at least 12.4 megabytes, partial")
        // 82 pt column less 6 pt padding on each side.
        let font = MinkTypography.nsFont(size: 11.5, weight: .regular, family: .monospaced)
        #expect(MinkTypography.measuredTextWidth("≥ 999.9 MB", font: font) <= 70)
    }

    @Test("Call Stack keyboard moves focus without selecting, and Return never selects an external row (#875)")
    func callStackKeyboardFocusAndActivation() {
        let frames = [(100, false), (101, true), (102, true), (103, false)].map { id, external in
            DebugStackFrame(
                stopGeneration: 1, threadID: 10, frameID: Int64(id), moduleName: "ShopApp.dll",
                methodSignature: "Frame\(id)()", isExternalCode: external, hasSource: false
            )
        }
        let (controller, _) = attachPausedController(frames: frames)
        func items() -> [DebugCallStackSupport.CallStackDisplayItem] {
            DebugCallStackSupport.buildDisplayItems(
                frames: controller.callStack,
                activeFrame: controller.activeExecutionFrame,
                selectedCallerFrame: controller.selectedCallerFrame,
                showExternalCode: controller.showExternalCode
            )
        }
        let rows = items().map(\.id)
        let selected = controller.selectedFrameID
        let start = DebugCallStackSupport.focusedRowID(explicit: nil, selected: rows.first, rows: rows)
        let external = DebugCallStackSupport.movedRowID(from: start, by: 1, rows: rows)

        #expect(external == rows[1])
        #expect(DebugCallStackSupport.movedRowID(from: rows.first, by: -1, rows: rows) == rows.first)
        #expect(DebugCallStackSupport.movedRowID(from: rows.last, by: 1, rows: rows) == rows.last)
        #expect(controller.selectedFrameID == selected)
        #expect(DebugCallStackSupport.focusedRowID(explicit: "gone", selected: rows[1], rows: rows) == rows[1])
        #expect(DebugCallStackSupport.copyText(for: items()[1]) == "[External Code]")

        DebugCallStackSupport.activate(items()[1], controller: controller)
        #expect(controller.showExternalCode)
        #expect(controller.selectedFrameID == selected)

        DebugCallStackSupport.activate(items()[3], controller: controller)
        #expect(controller.selectedFrameID == 103)
    }

    @Test("Call Stack list takes arrow keys and Return from a real window (#875)")
    func callStackListKeyEvents() async throws {
        let frames = [100, 101].map { id in
            DebugStackFrame(
                stopGeneration: 1, threadID: 10, frameID: Int64(id), moduleName: "ShopApp.dll",
                methodSignature: "Frame\(id)()", hasSource: false
            )
        }
        let (controller, _) = attachPausedController(frames: frames)
        controller.selectFrame(100, navigateToSource: false)
        let hosting = NSHostingView(rootView: DebugCallStackView(controller: controller))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 300),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func press(_ characters: String, keyCode: UInt16) async throws {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
            ))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(100))
        }
        // Click the first row to put keyboard focus in the list.
        try await Task.sleep(for: .milliseconds(200))
        let point = hosting.convert(NSPoint(x: 100, y: 75), to: nil)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
            window.sendEvent(click)
        }
        try await Task.sleep(for: .milliseconds(200))
        let before = controller.selectedFrameID

        try await press("\u{F701}", keyCode: 125)
        #expect(controller.selectedFrameID == before)
        try await press("\r", keyCode: 36)
        #expect(controller.selectedFrameID == 101)
    }

    @Test("Call Stack header counts folded external frames from every source (#880)")
    func callStackHiddenCounts() {
        func frame(_ id: Int64, external: Bool = false, folded: UInt32 = 0) -> DebugStackFrame {
            DebugStackFrame(
                stopGeneration: 1, threadID: 10, frameID: id, moduleName: "", methodSignature: "F\(id)()",
                isExternalCode: external, collapsedFrameCount: folded
            )
        }
        func summary(_ frames: [DebugStackFrame], showExternalCode: Bool = false) -> String {
            DebugCallStackSupport.frameCountSummary(DebugCallStackSupport.buildDisplayItems(
                frames: frames, activeFrame: nil, selectedCallerFrame: nil, showExternalCode: showExternalCode
            ))
        }
        let folded = [frame(1), frame(-1, external: true, folded: 14), frame(2), frame(-2, external: true, folded: 6)]
        #expect(summary(folded) == "2 frames · 20 external hidden")
        #expect(summary([frame(-1, external: true, folded: 9)]) == "0 frames · 9 external hidden")
        let real = [frame(1), frame(2, external: true), frame(3, external: true)]
        #expect(summary(real) == "1 frame · 2 external hidden")
        #expect(summary(real, showExternalCode: true) == "3 frames")
        #expect(summary([frame(1), frame(2)]) == "2 frames")
    }

    @Test("Selecting caller frame and thread updates DebugController inspection")
    func callStackAndThreadSelectionBindings() {
        let topFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 100,
            moduleName: "ShopApp.dll",
            methodSignature: "OrderService.Submit()",
            sourceFile: "/work/OrderService.cs",
            sourceLine: 42,
            hasSource: true
        )
        let callerFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 101,
            moduleName: "ShopApp.dll",
            methodSignature: "Program.Main()",
            sourceFile: "/work/Program.cs",
            sourceLine: 10,
            hasSource: true
        )
        let threads = [
            DebugThreadInfo(id: 10, name: "Main Thread", topFrameLocation: "OrderService.Submit()", isActive: true),
            DebugThreadInfo(id: 20, name: "Worker Pool", topFrameLocation: "BackgroundQueue.Run()", isActive: false),
        ]

        let (controller, backend) = attachPausedController(frames: [topFrame, callerFrame], threads: threads)
        var openedPath: String?
        controller.onOpenLocation = { path, _, _ in openedPath = path }

        controller.selectFrame(101, navigateToSource: true)
        #expect(controller.selectedCallerFrame?.frameID == 101)
        #expect(openedPath == "/work/Program.cs")

        let workerFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 20,
            frameID: 200,
            moduleName: "ShopApp.dll",
            methodSignature: "BackgroundQueue.Run()",
            hasSource: false
        )
        backend.setCallStack([workerFrame], forThread: 20)
        controller.selectThread(20)
        #expect(controller.selectedThreadID == 20)
        #expect(controller.callStack.first?.frameID == 200)
    }

    @Test("Copy All Frames formats displayed order across collapsed/expanded external frames, recursion, source-less frames, and empty stacks")
    func callStackCopyAllFramesFormatting() {
        let topFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 100,
            moduleName: "ShopApp.dll",
            methodSignature: "OrderService.Submit(Order order)",
            sourceFile: "/work/OrderService.cs",
            sourceLine: 42,
            isExternalCode: false,
            hasSource: true
        )
        let ext1 = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 101,
            moduleName: "System.Private.CoreLib.dll",
            methodSignature: "System.Threading.Tasks.Task.Execute()",
            isExternalCode: true,
            hasSource: false
        )
        let ext2 = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 102,
            moduleName: "Microsoft.AspNetCore.dll",
            methodSignature: "Middleware.InvokeAsync()",
            isExternalCode: true,
            hasSource: false
        )
        let recursive1 = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 103,
            moduleName: "ShopApp.dll",
            methodSignature: "OrderService.Calculate(int)",
            sourceFile: "/work/OrderService.cs",
            sourceLine: 17,
            isExternalCode: false,
            hasSource: true
        )
        let recursive2 = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 104,
            moduleName: "ShopApp.dll",
            methodSignature: "OrderService.Calculate(int)",
            sourceFile: "/work/OrderService.cs",
            sourceLine: 23,
            isExternalCode: false,
            hasSource: true
        )
        let sourceLess = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 105,
            moduleName: "Harbor.Core.dll",
            methodSignature: "PipelineRunner.ExecuteAsync(context)",
            isExternalCode: false,
            hasSource: false
        )
        let callerFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 106,
            moduleName: "ShopApp.dll",
            methodSignature: "CheckoutController.Post()",
            sourceFile: "/work/CheckoutController.cs",
            sourceLine: 19,
            isExternalCode: false,
            hasSource: true
        )
        let frames = [topFrame, ext1, ext2, recursive1, recursive2, sourceLess, callerFrame]

        let collapsed = DebugCallStackSupport.formattedCopyAllFrames(
            frames: frames,
            activeFrame: topFrame,
            selectedCallerFrame: callerFrame,
            showExternalCode: false
        )
        #expect(collapsed == [
            "ShopApp.dll!OrderService.Submit(Order order) (OrderService.cs:42)",
            "[External Code]",
            "ShopApp.dll!OrderService.Calculate(int) (OrderService.cs:17)",
            "ShopApp.dll!OrderService.Calculate(int) (OrderService.cs:23)",
            "Harbor.Core.dll!PipelineRunner.ExecuteAsync(context) (Source not available)",
            "ShopApp.dll!CheckoutController.Post() (CheckoutController.cs:19)",
        ].joined(separator: "\n"))

        let collapsedLines = collapsed.components(separatedBy: "\n")
        #expect(collapsedLines.count == 6)
        #expect(collapsedLines[2] == "ShopApp.dll!OrderService.Calculate(int) (OrderService.cs:17)")
        #expect(collapsedLines[3] == "ShopApp.dll!OrderService.Calculate(int) (OrderService.cs:23)")

        let expanded = DebugCallStackSupport.formattedCopyAllFrames(
            frames: frames,
            activeFrame: topFrame,
            selectedCallerFrame: callerFrame,
            showExternalCode: true
        )
        let expandedLines = expanded.components(separatedBy: "\n")
        #expect(expandedLines == [
            "ShopApp.dll!OrderService.Submit(Order order) (OrderService.cs:42)",
            "System.Private.CoreLib.dll!System.Threading.Tasks.Task.Execute() (Source not available)",
            "Microsoft.AspNetCore.dll!Middleware.InvokeAsync() (Source not available)",
            "ShopApp.dll!OrderService.Calculate(int) (OrderService.cs:17)",
            "ShopApp.dll!OrderService.Calculate(int) (OrderService.cs:23)",
            "Harbor.Core.dll!PipelineRunner.ExecuteAsync(context) (Source not available)",
            "ShopApp.dll!CheckoutController.Post() (CheckoutController.cs:19)",
        ])
        #expect(expandedLines.count == 7)
        #expect(!expandedLines.contains("[External Code]"))

        #expect(DebugCallStackSupport.formattedCopyAllFrames(
            frames: [],
            activeFrame: nil,
            selectedCallerFrame: nil,
            showExternalCode: false
        ) == "")
    }

    @Test("Copy All Frames retains selected external frames, preserves selection and caller markers, and performs no backend fetch")
    func callStackCopyAllFramesSelectedExternalAndSelection() {
        let topFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 100,
            moduleName: "ShopApp.dll",
            methodSignature: "OrderService.Submit(Order order)",
            sourceFile: "/work/OrderService.cs",
            sourceLine: 42,
            isExternalCode: false,
            hasSource: true
        )
        let ext1 = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 101,
            moduleName: "System.Private.CoreLib.dll",
            methodSignature: "System.Threading.Tasks.Task.Execute()",
            isExternalCode: true,
            hasSource: false
        )
        let selectedExternal = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 102,
            moduleName: "Microsoft.AspNetCore.dll",
            methodSignature: "Middleware.InvokeAsync()",
            isExternalCode: true,
            hasSource: false
        )
        let ext3 = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 103,
            moduleName: "Microsoft.AspNetCore.Server.Kestrel.dll",
            methodSignature: "KestrelServerImpl.AcceptAsync()",
            isExternalCode: true,
            hasSource: false
        )
        let callerFrame = DebugStackFrame(
            stopGeneration: 1,
            threadID: 10,
            frameID: 104,
            moduleName: "ShopApp.dll",
            methodSignature: "CheckoutController.Post()",
            sourceFile: "/work/CheckoutController.cs",
            sourceLine: 19,
            isExternalCode: false,
            hasSource: true
        )
        let threads = [
            DebugThreadInfo(id: 10, name: "Main Thread", topFrameLocation: "OrderService.cs:42", isActive: true),
        ]
        let (controller, backend) = attachPausedController(
            frames: [topFrame, ext1, selectedExternal, ext3, callerFrame],
            threads: threads
        )
        controller.selectFrame(102, navigateToSource: false)

        #expect(controller.selectedThreadID == 10)
        #expect(controller.selectedFrameID == 102)
        #expect(controller.activeExecutionFrame?.frameID == 100)
        #expect(controller.selectedCallerFrame?.frameID == 102)
        #expect(!controller.showExternalCode)

        let items = DebugCallStackSupport.buildDisplayItems(
            frames: controller.callStack,
            activeFrame: controller.activeExecutionFrame,
            selectedCallerFrame: controller.selectedCallerFrame,
            showExternalCode: controller.showExternalCode
        )
        #expect(items.count == 5)
        if case .collapsedExternal(_, let count, _) = items[1] {
            #expect(count == 1)
        } else {
            Issue.record("Expected collapsed external row before selected external frame")
        }
        if case .frame(let frame, let indicator) = items[2] {
            #expect(frame.frameID == 102)
            #expect(indicator == .selectedCaller)
        } else {
            Issue.record("Expected selected external frame to remain visible")
        }
        if case .collapsedExternal(_, let count, _) = items[3] {
            #expect(count == 1)
        } else {
            Issue.record("Expected collapsed external row after selected external frame")
        }

        let callsBefore = backend.getCallStackCalls.count
        let copied = DebugCallStackSupport.formattedCopyAllFrames(
            frames: controller.callStack,
            activeFrame: controller.activeExecutionFrame,
            selectedCallerFrame: controller.selectedCallerFrame,
            showExternalCode: controller.showExternalCode
        )
        #expect(copied == [
            "ShopApp.dll!OrderService.Submit(Order order) (OrderService.cs:42)",
            "[External Code]",
            "Microsoft.AspNetCore.dll!Middleware.InvokeAsync() (Source not available)",
            "[External Code]",
            "ShopApp.dll!CheckoutController.Post() (CheckoutController.cs:19)",
        ].joined(separator: "\n"))
        #expect(backend.getCallStackCalls.count == callsBefore)
        #expect(controller.selectedThreadID == 10)
        #expect(controller.selectedFrameID == 102)
        #expect(controller.activeExecutionFrame?.frameID == 100)
        #expect(controller.selectedCallerFrame?.frameID == 102)
        #expect(!controller.showExternalCode)
    }

    @Test("Copy All Frames stays empty after resume when a late call-stack response arrives and does not fetch")
    func callStackCopyAllFramesIgnoresLateResponseAfterResume() async {
        let backend = MockDebugBackend()
        backend.useQueuedCallExecutor()
        let gate = DispatchSemaphore(value: 0)
        let lateFrame = DebugStackFrame(
            stopGeneration: 3,
            threadID: 10,
            frameID: 100,
            moduleName: "ShopApp.dll",
            methodSignature: "OrderService.Submit(Order order)",
            sourceFile: "/work/OrderService.cs",
            sourceLine: 42,
            isExternalCode: false,
            hasSource: true
        )
        backend.setGetCallStackHandler { _, _, _, _, _ in
            gate.wait()
            return [lateFrame]
        }
        let paused = makePausedSession(sessionID: 1, stopGeneration: 3, activeThreadID: 10, activeFrameID: 100)
        backend.setSession(paused)
        backend.setThreads([
            DebugThreadInfo(id: 10, name: "Main Thread", topFrameLocation: "OrderService.cs:42", isActive: true),
        ])
        backend.setCallStack([lateFrame], forThread: 10)
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/work")
        backend.emit(.sessionUpdated(paused))

        for _ in 0..<200 {
            if controller.activeSession?.stage == .paused, backend.getCallStackCalls.count == 1 {
                break
            }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(controller.activeSession?.stage == .paused)
        #expect(backend.getCallStackCalls.count == 1)
        #expect(controller.callStack.isEmpty)

        var running = paused
        running.stage = .running
        running.stopReason = nil
        running.activeThreadId = nil
        running.activeFrameId = nil
        running.currentFile = nil
        running.currentLine = nil
        backend.emit(.sessionUpdated(running))

        for _ in 0..<100 {
            if controller.activeSession?.stage == .running {
                break
            }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(controller.activeSession?.stage == .running)
        #expect(controller.callStack.isEmpty)

        gate.signal()
        for _ in 0..<50 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(2))
        }

        #expect(controller.callStack.isEmpty)
        #expect(controller.selectedFrameID == nil)
        #expect(controller.selectedThreadID == nil)
        let callsBefore = backend.getCallStackCalls.count
        let copied = DebugCallStackSupport.formattedCopyAllFrames(
            frames: controller.callStack,
            activeFrame: controller.activeExecutionFrame,
            selectedCallerFrame: controller.selectedCallerFrame,
            showExternalCode: controller.showExternalCode
        )
        #expect(copied.isEmpty)
        #expect(backend.getCallStackCalls.count == callsBefore)
    }

    // MARK: - 5. DebugAutosLocalsView & Support (#124)

    @Test("Autos and Locals empty states distinguish idle, running, paused, and historical")
    func autosLocalsEmptyStates() {
        let idle = DebugAutosLocalsSupport.emptyState(kind: "Locals", stage: nil, isHistorical: false)
        #expect(idle.title.contains("No active"))

        let running = DebugAutosLocalsSupport.emptyState(kind: "Autos", stage: .running, isHistorical: false)
        #expect(running.title.contains("running") || running.detail.contains("Pause"))

        let paused = DebugAutosLocalsSupport.emptyState(kind: "Locals", stage: .paused, isHistorical: false)
        #expect(paused.title.contains("No locals"))

        let historical = DebugAutosLocalsSupport.emptyState(kind: "Autos", stage: .paused, isHistorical: true)
        #expect(historical.detail.contains("snapshot"))

        #expect(DebugAutosLocalsSupport.headerCountLabel(0) == "0")
        #expect(DebugAutosLocalsSupport.headerCountLabel(12) == "12")
    }

    // MARK: - 6. DebugWatchQuickWatchView & Support (#125)

    @Test("A failed Watch row shows the adapter's reason, not the request error (#1088)",
          arguments: [
            ("Debug adapter request 'evaluate' failed: error: The name 'orders' does not exist in the current context",
             "The name 'orders' does not exist in the current context"),
            ("Debug adapter request 'evaluate' failed: error CS1733: Expected expression\n", "Expected expression"),
            ("Identifier not found", "Identifier not found"),
          ])
    func failedWatchReason(message: String, reason: String) {
        let entry = DebugWatchEntry(id: "w", expression: "orders", errorMessage: message)
        #expect(DebugWatchSupport.displayValue(for: entry) == reason)
    }

    @Test("Watch and QuickWatch helpers handle stale values, isolated errors, and promotion")
    func watchAndQuickWatchHelpersAndBindings() {
        let staleEmpty = DebugWatchEntry(id: "w1", expression: "order.Id", value: "", typeName: "", isStale: true)
        let errored = DebugWatchEntry(id: "w2", expression: "badExpr()", value: "", typeName: "", isStale: false, errorMessage: "Identifier not found")
        let valid = DebugWatchEntry(id: "w3", expression: "count", value: "7", typeName: "int", changed: true, isStale: false)

        #expect(DebugWatchSupport.displayValue(for: staleEmpty) == "<unavailable>")
        #expect(DebugWatchSupport.staleStatusLabel(for: staleEmpty) == "Stale")
        #expect(DebugWatchSupport.displayValue(for: errored) == "Identifier not found")
        #expect(DebugWatchSupport.displayValue(for: valid) == "7")
        #expect(DebugWatchSupport.staleStatusLabel(for: valid) == nil)
        #expect(DebugWatchSupport.normalizedWatchExpression("  order.Total  ") == "order.Total")
        #expect(DebugWatchSupport.normalizedWatchExpression("   ") == nil)

        let evalResult = DebugEvaluateResult(
            sessionID: 1,
            stopGeneration: 1,
            frameID: 100,
            expression: "order.Items",
            value: "Count = 3",
            typeName: "List<Item>",
            variablesReference: 77,
            hasChildren: true
        )
        let rootNode = DebugWatchSupport.rootNode(from: evalResult)
        #expect(rootNode.name == "order.Items")
        #expect(rootNode.variablesReference == 77)
        #expect(rootNode.hasChildren == true)

        let (controller, _) = attachPausedController()
        controller.openQuickWatch(expression: "order.Total")
        #expect(controller.isQuickWatchOpen == true)
        #expect(controller.quickWatchResult?.expression == "order.Total")
        controller.promoteQuickWatchToWatch()
        #expect(controller.isQuickWatchOpen == false)
        #expect(controller.watches.contains { $0.expression == "order.Total" })
    }

    @Test("QuickWatch keeps values read-only while child Add Watch and row quick watch are available (#866)")
    func quickWatchChildAddWatchAndGridTarget() {
        let child = DebugVariableNode(
            id: "child",
            name: "count",
            value: "7",
            typeName: "int",
            evaluateName: "order.Count",
            canSetValue: true
        )
        let quickWatchTree = DebugVariablesTreeView(
            nodes: [child], expandedChildren: [:], expandingRefs: [], expansionErrors: [:],
            isReadOnly: true, allowsAddWatch: true, accessibilityPrefix: "debug.quickWatch",
            onExpand: { _, _ in }, onCollapse: { _ in }, onAddWatch: { _ in }
        )
        #expect(quickWatchTree.isReadOnly)
        #expect(quickWatchTree.allowsAddWatch)
        let readOnlyTree = DebugVariablesTreeView(
            nodes: [child], expandedChildren: [:], expandingRefs: [], expansionErrors: [:],
            isReadOnly: true, accessibilityPrefix: "debug.locals",
            onExpand: { _, _ in }, onCollapse: { _ in }, onAddWatch: { _ in }
        )
        #expect(!readOnlyTree.allowsAddWatch)

        let (controller, _) = attachPausedController()
        controller.setVariableGridQuickWatchExpression("  order.Total  ")
        #expect(controller.variableGridQuickWatchExpression == "order.Total")
        controller.openQuickWatch(expression: "order.Total")
        #expect(controller.isQuickWatchOpen)
        controller.dismissQuickWatch()
        #expect(controller.variableGridQuickWatchExpression == nil)
    }

    // MARK: - 7. DebugConsoleImmediateView & Support (#824)

    @Test("Console timestamp, category list, expandable replOutput, and prompt history/error retention")
    func consoleFormattingHistoryAndErrorRetention() {
        #expect(DebugConsoleSupport.formatTimestamp(milliseconds: 3_723_045) == "01:02:03.045")
        #expect(DebugConsoleSupport.allCategories.count == 10)
        #expect(DebugConsoleSupport.promptDisabledAnnotation(stage: .paused, isHistorical: false) == nil)
        #expect(DebugConsoleSupport.promptDisabledAnnotation(stage: .running, isHistorical: false) == "Pause execution to evaluate expressions")
        #expect(DebugConsoleSupport.promptDisabledAnnotation(stage: nil, isHistorical: false) == "Pause execution to evaluate expressions")
        #expect(DebugConsoleSupport.promptDisabledAnnotation(stage: .paused, isHistorical: true)?.contains("read-only") == true)

        let expandableResult = DebugConsoleEntry(
            sessionId: 1,
            seq: 1,
            timestampMs: 100,
            category: .replOutput,
            message: "Order { Id = 7 }",
            variablesReference: 44,
            hasChildren: true,
            typeName: "ShopApp.Order"
        )
        let plainStdout = DebugConsoleEntry(
            sessionId: 1,
            seq: 2,
            timestampMs: 101,
            category: .stdout,
            message: "Listening on :5000",
            variablesReference: 0,
            hasChildren: false,
            typeName: nil
        )
        #expect(DebugConsoleSupport.canExpandConsoleEntry(expandableResult) == true)
        #expect(DebugConsoleSupport.canExpandConsoleEntry(plainStdout) == false)

        let (controller, backend) = attachPausedController()
        backend.setImmediateHandler { sessionID, _, _, expr in
            if expr.contains("invalid") {
                return DebugConsoleEntry(
                    sessionId: sessionID,
                    seq: 99,
                    timestampMs: 500,
                    category: .replError,
                    message: "CS0103: The name 'invalid' does not exist",
                    variablesReference: 0,
                    hasChildren: false,
                    typeName: nil
                )
            }
            return DebugConsoleEntry(
                sessionId: sessionID,
                seq: 100,
                timestampMs: 501,
                category: .replOutput,
                message: "42",
                variablesReference: 0,
                hasChildren: false,
                typeName: "int"
            )
        }

        controller.immediateInput = "? order.Total"
        controller.submitImmediateExpression()
        #expect(controller.immediateInput.isEmpty)
        #expect(controller.immediatePromptError == nil)

        controller.immediateInput = "invalid()"
        controller.submitImmediateExpression()
        // Failed expression remains editable without clearing.
        #expect(controller.immediateInput == "invalid()")
        #expect(controller.immediatePromptError?.contains("CS0103") == true)

        // Command history includes the failed command and recalls Up / Down.
        controller.recallPreviousImmediateCommand()
        #expect(controller.immediateInput == "invalid()")
        controller.recallPreviousImmediateCommand()
        #expect(controller.immediateInput == "? order.Total")
        controller.recallNextImmediateCommand()
        #expect(controller.immediateInput == "invalid()")
        controller.recallNextImmediateCommand()
        #expect(controller.immediateInput == "")
    }

    @Test("The console follows new output until the reader scrolls up (#986)")
    func consoleFollowsNewestEntry() async throws {
        let (controller, backend) = attachPausedController()
        var next: UInt64 = 1
        func append(_ count: UInt64) {
            backend.emit(.consoleBatchAppended(sessionID: 1, entries: (next..<(next + count)).map { seq in
                DebugConsoleEntry(
                    sessionId: 1, seq: seq, timestampMs: seq, category: .stdout, message: "line \(seq)",
                    variablesReference: 0, hasChildren: false, typeName: nil
                )
            }, evictedCount: 0))
            next += count
        }
        let hosting = NSHostingView(rootView: DebugConsoleImmediateView(controller: controller))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 420),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }

        func follower(in view: NSView) -> ConsoleTailFollowingView? {
            if let found = view as? ConsoleTailFollowingView { return found }
            return view.subviews.lazy.compactMap { follower(in: $0) }.first
        }
        func settle(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(60)
            while !condition(), ContinuousClock.now < deadline {
                hosting.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        /// Distance left below the viewport.
        func hidden() -> CGFloat {
            guard let scroll = follower(in: hosting)?.enclosingScrollView,
                  let content = scroll.documentView else { return .infinity }
            return content.frame.maxY - scroll.contentView.bounds.maxY
        }

        append(200)
        try await settle { hidden() <= 1 }
        #expect(hidden() <= 1)
        append(20)
        try await settle { controller.consoleEntries.count == 220 }
        try await Task.sleep(for: .milliseconds(200))
        try await settle { hidden() <= 1 }
        #expect(hidden() <= 1)

        let scroll = try #require(follower(in: hosting)?.enclosingScrollView)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
        append(20)
        try await settle { controller.consoleEntries.count == 240 }
        try await Task.sleep(for: .milliseconds(200))
        #expect(scroll.contentView.bounds.minY <= 1)
        #expect(hidden() > 100)
    }

    @Test("A ten-digit thread ID and its marker fit the ID column (#966)")
    func threadIDColumnFitsLongIDs() {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
        let width = ("9999999999" as NSString).size(withAttributes: [.font: font]).width
        // 14 pt marker, 6 pt spacing and 8 pt padding on each side.
        #expect(width + 36 <= DebugThreadsView.threadIDColumnWidth)
    }

    @Test("Console timestamps fit one 88 pt line and child expansion errors render inline (#863)")
    func consoleTimestampAndChildErrorLayout() async throws {
        let (controller, backend) = attachPausedController()
        let entry = DebugConsoleEntry(
            sessionId: 1,
            seq: 1,
            timestampMs: 3_723_045,
            category: .replOutput,
            message: "Order { Id = 7 }",
            variablesReference: 44,
            hasChildren: true,
            typeName: "Order"
        )
        backend.emit(.consoleBatchAppended(sessionID: 1, entries: [entry], evictedCount: 0))
        for _ in 0..<8 { await Task.yield() }
        #expect(controller.consoleEntries.map(\.seq) == [1])
        backend.setExpandResult([
            DebugVariableNode(id: "id", name: "Id", value: "7", typeName: "int"),
            DebugVariableNode(id: "items", name: "Items", value: "", typeName: "List", variablesReference: 45, hasChildren: true),
        ], forReference: 44)
        backend.setExpandResult([
            DebugVariableNode(id: "err", name: "Items", value: "", errorMessage: "Unable to expand: target unavailable")
        ], forReference: 45)
        controller.expandVariable(reference: 44, ancestors: [])
        for _ in 0..<8 { await Task.yield() }
        controller.expandVariable(reference: 45, ancestors: [44])
        for _ in 0..<8 { await Task.yield() }
        #expect(controller.expandedVariableChildren[44]?.count == 2)
        #expect(controller.variableExpansionErrors[45] != nil)

        let elements = AccessibilityAuditHelper.audit(
            DebugConsoleImmediateView(controller: controller),
            size: CGSize(width: 900, height: 500),
            appearance: .darkAqua
        )
        let timestamp = try #require(elements.first { $0.identifier == "debug.console.entry.1.timestamp" })
        #expect(DebugConsoleSupport.timestampColumnWidth >= 88)
        #expect((timestamp.label ?? timestamp.value) == "01:02:03.045")
        let text = (elements.compactMap(\.label) + elements.compactMap(\.value)).joined(separator: "\n")
        #expect(text.contains("Unable to expand: target unavailable"))
    }

    // MARK: - 8. DebugDiagnosticToolsView & Support (#248, #250, #251, #252)

    @Test("segmentTelemetryRuns splits samples cleanly at gap markers without dropping to zero")
    func telemetryGapPathSegmentation() {
        func sample(_ ms: UInt64, memMB: UInt64 = 50, cpu: UInt32 = 1200, isGap: Bool = false) -> DiagnosticTelemetrySample {
            DiagnosticTelemetrySample(
                sessionId: 1,
                timestampMs: ms,
                relativeMs: ms,
                processMemoryBytes: memMB * 1_048_576,
                gcHeapBytes: (memMB / 2) * 1_048_576,
                cpuPercentHundredths: cpu,
                isGap: isGap,
                gcGeneration: nil
            )
        }

        #expect(segmentTelemetryRuns([]).isEmpty)
        #expect(segmentTelemetryRuns([sample(100, isGap: true), sample(200, isGap: true)]).isEmpty)

        let mixed = [
            sample(0, isGap: true),
            sample(100),
            sample(200),
            sample(300, isGap: true),
            sample(400, isGap: true),
            sample(500),
            sample(600),
            sample(700),
            sample(800, isGap: true),
        ]

        let runs = segmentTelemetryRuns(mixed)
        #expect(runs.count == 2)
        #expect(runs[0].map(\.relativeMs) == [100, 200])
        #expect(runs[1].map(\.relativeMs) == [500, 600, 700])

        let gaps = telemetryGapIntervals(mixed)
        #expect(gaps.count == 3)
        #expect(gaps[1] == DiagnosticGapInterval(startMs: 300, endMs: 400))
    }

    @Test("Selected interval band stays visible and inside the plot, and round-trips with the drag (#878)")
    func intervalBandGeometry() {
        let domain: ClosedRange<UInt64> = 0...18_000
        let short = DiagnosticFormatting.intervalBand(8_378...8_420, domain: domain, width: 810)
        #expect(short.width == 2)
        let centre = DiagnosticFormatting.timelineX(for: 8_399, domain: domain, width: 810)
        #expect(abs(short.x + 1 - centre) < 0.01)

        let first = DiagnosticFormatting.intervalBand(0...1, domain: domain, width: 810)
        let last = DiagnosticFormatting.intervalBand(17_999...18_000, domain: domain, width: 810)
        #expect(first.x >= 0)
        #expect(last.x + last.width <= 810)
        #expect(DiagnosticFormatting.timelineX(for: 18_000, domain: domain, width: 810) == 805)

        let start = DiagnosticFormatting.timelineX(for: 4_500, domain: domain, width: 810)
        let end = DiagnosticFormatting.timelineX(for: 13_500, domain: domain, width: 810)
        #expect(DiagnosticFormatting.timeRangeForBrush(startX: start, endX: end, width: 810, domain: domain) == 4_500...13_500)
    }

    @Test("Diagnostic brush range, eviction banner, CPU call tree flattening, and Memory diff formatting")
    func diagnosticHelpersFormattingAndCallTree() {
        let domain: ClosedRange<UInt64> = 0...10_000
        // 5 pt inset on each side, so a 410 pt track has a 400 pt plot.
        let forward = DiagnosticFormatting.timeRangeForBrush(startX: 105, endX: 305, width: 410, domain: domain)
        #expect(forward == 2_500...7_500)

        let reverse = DiagnosticFormatting.timeRangeForBrush(startX: 305, endX: 105, width: 410, domain: domain)
        #expect(reverse == 2_500...7_500)

        let tiny = DiagnosticFormatting.timeRangeForBrush(startX: 100, endX: 101, width: 400, domain: domain)
        #expect(tiny == nil)

        func notice(_ output: UInt64, _ other: UInt64) -> String? {
            DiagnosticFormatting.retentionNotice(
                outputRemoved: output, outputFromMs: 4_200, otherRemoved: other, otherFromMs: 900
            )
        }
        #expect(notice(0, 0) == nil)
        #expect(notice(15, 0) == "Showing output from 00:04.200 (15 older removed)")
        #expect(notice(0, 3) == "Showing other events from 00:00.900 (3 older removed)")
        #expect(
            notice(15, 3)
                == "Showing output from 00:04.200 (15 older removed) · other events from 00:00.900 (3 older removed)"
        )

        let leaf = CpuProfileNode(
            id: "leaf",
            functionName: "HashSet.Add",
            moduleName: "System.Collections.dll",
            totalCpuMs: 25,
            totalCpuPercent: 12.5,
            selfCpuMs: 25,
            selfCpuPercent: 12.5,
            isExternalCode: true,
            isUnresolved: false
        )
        let unresolved = CpuProfileNode(
            id: "unres",
            functionName: "[Native Frame 0x7ff]",
            moduleName: "<unknown>",
            totalCpuMs: 10,
            totalCpuPercent: 5.0,
            selfCpuMs: 10,
            selfCpuPercent: 5.0,
            isExternalCode: true,
            isUnresolved: true
        )
        let root = CpuProfileNode(
            id: "root",
            functionName: "OrderService.ProcessBatch",
            moduleName: "ShopApp.dll",
            totalCpuMs: 200,
            totalCpuPercent: 100.0,
            selfCpuMs: 165,
            selfCpuPercent: 82.5,
            sourceFile: "/work/OrderService.cs",
            sourceLine: 88,
            children: [leaf, unresolved]
        )

        let collapsed = flattenCpuCallTree([root], expandedIDs: [])
        #expect(collapsed.count == 1)
        #expect(collapsed[0].hasChildren == true)
        #expect(collapsed[0].isExpanded == false)

        let expanded = flattenCpuCallTree([root], expandedIDs: ["root"])
        #expect(expanded.count == 3)
        #expect(expanded[1].depth == 1)
        #expect(expanded[1].node.id == "leaf")
        #expect(expanded[2].node.isUnresolved == true)

        #expect(DiagnosticFormatting.formatBytes(512) == "512 B")
        #expect(DiagnosticFormatting.formatBytes(2_048) == "2.0 KB")
        #expect(DiagnosticFormatting.formatBytes(3 * 1_048_576) == "3.0 MB")
        #expect(DiagnosticFormatting.formatSignedBytesDiff(1_048_576) == "+1.0 MB")
        #expect(DiagnosticFormatting.formatSignedBytesDiff(-2_048) == "-2.0 KB")
        #expect(DiagnosticFormatting.formatSignedBytesDiff(0) == "0 B")
        #expect(DiagnosticFormatting.formatSignedCountDiff(14) == "+14")
        #expect(DiagnosticFormatting.formatSignedCountDiff(-3) == "-3")
        #expect(DiagnosticFormatting.formatSignedCountDiff(0) == "0")
        #expect(DiagnosticFormatting.formatMilliseconds(250) == "250 ms")
        #expect(DiagnosticFormatting.formatMilliseconds(1_500) == "1.50 s")
        #expect(DiagnosticFormatting.formatTimelineTime(8_378) == "00:08.378")
        #expect(DiagnosticFormatting.formatTimelineTime(8_420) == "00:08.420")
        #expect(
            DiagnosticFormatting.scopedIntervalLabel(for: 8_378...8_420)
                == "Events · CPU · Memory scoped to 42 ms interval"
        )
        #expect(
            DiagnosticFormatting.memorySnapshotOutsideIntervalNotice(
                snapshotID: 3,
                relativeMs: 9_000,
                range: 8_378...8_420
            ).contains("Snapshot #3")
        )

        let emptyStates: [DiagnosticEmptyState] = [.notCollecting, .nothingCollectedYet, .nothingInInterval]
        for tab in DebugController.DiagnosticToolsTab.allCases {
            let copies = emptyStates.map { DiagnosticFormatting.emptyStateCopy(tab: tab, state: $0) }
            #expect(Set(copies.map(\.title)).count == 3)
            #expect(copies.allSatisfy { !$0.title.isEmpty && !$0.detail.isEmpty })
            #expect(DiagnosticFormatting.emptyStateCopy(tab: tab, state: .nothingInInterval).title.contains("in this interval"))
        }
        #expect(DiagnosticFormatting.emptyStateCopy(tab: .cpuUsage, state: .notCollecting).title == "CPU Profiling is off")

        let failedSnap = MemorySnapshotSummary(
            snapshotID: 2,
            sessionID: 1,
            status: "failed",
            errorMessage: "Target runtime does not expose GC heap dump socket."
        )
        #expect(DiagnosticFormatting.snapshotErrorBanner(snapshot: failedSnap, comparison: nil)?.contains("GC heap dump") == true)
    }

    @Test("Diagnostic timeline selection navigates without mutating live execution state")
    func diagnosticTimelineSelectionNonMutating() {
        let (controller, backend) = attachPausedController()
        let event = DiagnosticTimelineEvent(
            id: 7,
            sessionId: 1,
            timestampMs: 1_500,
            relativeMs: 1_500,
            elapsedMs: 42,
            category: .breakpoint,
            title: "Breakpoint hit",
            detail: "OrderService.cs:42",
            sourceFile: "/work/OrderService.cs",
            sourceLine: 42,
            snapshotId: 1
        )
        backend.setTimelineEvents(
            [event],
            eviction: DebugTimelineEvictionInfo(evictedCount: 4, retainedFromMs: 1_000),
            for: 1
        )
        controller.refreshTimeline()

        #expect(controller.timelineEvictedCount == 4)
        #expect(controller.timelineRetainedFromMs == 1_000)

        controller.selectTimelineEvent(id: 7)
        #expect(controller.selectedTimelineEventID == 7)
        #expect(controller.activeSession?.stage == .paused)
        #expect(controller.isHistoricalMode == false)

        controller.setSelectedTimeRange(1_000...2_000)
        #expect(controller.selectedTimeRangeMs == 1_000...2_000)
        controller.setSelectedTimeRange(nil)
        #expect(controller.selectedTimeRangeMs == nil)
    }

    // MARK: - 9. SwiftUI View Instantiation Smoke Tests (Dark & Light)

    @Test("All debug tool window views instantiate cleanly for both Dark and Light appearances")
    func allDebugToolWindowViewsInstantiateCleanly() {
        let (controller, _) = attachPausedController()

        let variablesView = DebugVariablesTreeView(
            nodes: [],
            expandedChildren: [:],
            expandingRefs: [],
            expansionErrors: [:],
            setVariableError: nil,
            isReadOnly: false,
            accessibilityPrefix: "debug.locals",
            onExpand: { _, _ in },
            onCollapse: { _ in }
        )
        let breakpointsView = DebugBreakpointsWindowView(controller: controller)
        let exceptionsView = DebugExceptionSettingsView(controller: controller)
        let callStackView = DebugCallStackView(controller: controller)
        let threadsView = DebugThreadsView(controller: controller)
        let autosView = DebugAutosView(controller: controller)
        let localsView = DebugLocalsView(controller: controller)
        let watchView = DebugWatchView(controller: controller)
        let quickWatchView = DebugQuickWatchDialogView(controller: controller)
        let consoleView = DebugConsoleImmediateView(controller: controller)
        let diagnosticsView = DebugDiagnosticToolsView(controller: controller)

        for scheme in [ColorScheme.light, ColorScheme.dark] {
            let container = VStack {
                variablesView
                breakpointsView
                exceptionsView
                callStackView
                threadsView
                autosView
                localsView
                watchView
                quickWatchView
                consoleView
                diagnosticsView
            }
            .environment(\.colorScheme, scheme)

            let hosting = NSHostingView(rootView: container)
            hosting.frame = NSRect(x: 0, y: 0, width: 900, height: 1200)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.bounds.width == 900)
        }
    }

    @Test("Autos, Locals, and Watch support inline search filtering and hexadecimal display")
    func autosLocalsAndWatchFilterAndHexDisplay() {
        let nodes = [
            DebugVariableNode(id: "v1", name: "count", value: "255", typeName: "int"),
            DebugVariableNode(id: "v2", name: "greeting", value: "\"hello\"", typeName: "string"),
            DebugVariableNode(id: "v3", name: "developers", value: "Count = 4", typeName: "List<Developer>", variablesReference: 10, hasChildren: true),
        ]
        #expect(DebugAutosLocalsSupport.filterNodes(nodes, query: "").count == 3)
        #expect(DebugAutosLocalsSupport.filterNodes(nodes, query: "  COUN ").map(\.name) == ["count", "developers"])
        #expect(DebugAutosLocalsSupport.filterNodes(nodes, query: "  COUNT ").map(\.name) == ["count", "developers"])
        #expect(DebugAutosLocalsSupport.filterNodes(nodes, query: "list<").map(\.name) == ["developers"])
        #expect(DebugAutosLocalsSupport.filterNodes(nodes, query: "hello").map(\.name) == ["greeting"])

        let watches = [
            DebugWatchEntry(id: "w1", expression: "count", value: "255", typeName: "int", changed: false, isStale: false),
            DebugWatchEntry(id: "w2", expression: "bad()", value: "", typeName: "", isStale: false, errorMessage: "CS0103"),
        ]
        #expect(DebugWatchSupport.filterEntries(watches, query: "bad").map(\.id) == ["w2"])
        #expect(DebugWatchSupport.displayValue(for: watches[0], hexadecimal: false) == "255")
        #expect(DebugWatchSupport.displayValue(for: watches[0], hexadecimal: true) == "0x000000ff")
        #expect(DebugWatchSupport.displayValue(for: watches[1], hexadecimal: true) == "CS0103")

        let (controller, _) = attachPausedController()
        controller.hexadecimalDisplay = true
        let hosting = NSHostingView(
            rootView: VStack {
                DebugAutosView(controller: controller)
                DebugLocalsView(controller: controller)
                DebugWatchView(controller: controller)
            }
        )
        hosting.frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.bounds.width == 720)
    }
}
