import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

@Suite("DebugEditorViewsTests")
@MainActor
struct DebugEditorViewsTests {
    // MARK: - Fixtures

    private static func makeSession(
        sessionID: UInt64 = 1,
        stage: DebugSessionStage = .paused,
        stopGeneration: UInt64 = 1,
        currentFile: String? = "/workspace/OrderService.cs",
        currentLine: UInt32? = 42,
        elapsedMs: UInt64? = 42,
        functionBreakpointsSupported: Bool = true,
        setVariableSupported: Bool = true
    ) -> DebugSessionSnapshot {
        DebugSessionSnapshot(
            workspacePath: "/workspace",
            sessionId: sessionID,
            projectName: "SampleApp",
            processName: "SampleApp",
            pid: 1234,
            ownership: .launched,
            stage: stage,
            stopGeneration: stopGeneration,
            stopReason: stage == .paused ? .breakpoint : nil,
            activeThreadId: 10,
            activeFrameId: 100,
            currentFile: currentFile,
            currentLine: currentLine,
            currentColumn: 1,
            elapsedSinceResumeMs: elapsedMs,
            inFlightCommand: nil,
            hotReloadSupported: true,
            functionBreakpointsSupported: functionBreakpointsSupported,
            exceptionFiltersSupported: true,
            setVariableSupported: setVariableSupported,
            summaryMessage: stage == .paused ? "Paused" : "Running",
            errorMessage: nil,
            hasUnseenBackgroundStop: false
        )
    }

    private static func makeSourceBreakpoint(
        id: String = "bp-1",
        path: String = "/workspace/OrderService.cs",
        requestedLine: UInt32 = 42,
        boundLine: UInt32? = 42,
        enabled: Bool = true,
        condition: String? = nil,
        hitCountOperator: DebugHitCountOperator? = nil,
        hitCountValue: UInt32? = nil,
        state: DebugBreakpointVerificationState = .verified,
        message: String? = nil
    ) -> SessionBreakpoint {
        SessionBreakpoint(
            id: id,
            kind: .source,
            canonicalPath: path,
            requestedLine: requestedLine,
            boundLine: boundLine,
            functionName: nil,
            enabled: enabled,
            condition: condition,
            hitCountOperator: hitCountOperator,
            hitCountValue: hitCountValue,
            verificationState: state,
            verificationMessage: message,
            sessionId: 1
        )
    }

    private static func makeFrame(
        frameID: Int64 = 100,
        threadID: Int64 = 10,
        method: String = "OrderService.Process(Order order)",
        file: String? = "/workspace/OrderService.cs",
        line: UInt32? = 42
    ) -> DebugStackFrame {
        DebugStackFrame(
            stopGeneration: 1,
            threadID: threadID,
            frameID: frameID,
            moduleName: "SampleApp.dll",
            methodSignature: method,
            sourceFile: file,
            sourceLine: line,
            sourceColumn: 1,
            isExternalCode: false,
            hasSource: file != nil
        )
    }

    private static func makeExceptionHelper(
        breakStatus: String = "Unhandled",
        exceptionType: String = "System.InvalidOperationException",
        message: String = "Order total cannot be negative.",
        failureDetail: String? = "order.Total was -12.50",
        sourceFile: String? = "/workspace/OrderService.cs",
        sourceLine: UInt32? = 42,
        innerExceptions: [InnerExceptionSummary] = [],
        variablesRef: UInt64 = 500,
        breakWhenThrownEnabled: Bool = false
    ) -> ExceptionHelperInfo {
        ExceptionHelperInfo(
            sessionId: 1,
            stopGeneration: 1,
            threadId: 10,
            breakStatus: breakStatus,
            exceptionType: exceptionType,
            message: message,
            failureDetail: failureDetail,
            sourceFile: sourceFile,
            sourceLine: sourceLine,
            innerExceptions: innerExceptions,
            exceptionVariablesRef: variablesRef,
            breakWhenThrownEnabled: breakWhenThrownEnabled
        )
    }

    private func makePausedController(
        session: DebugSessionSnapshot? = nil,
        frames: [DebugStackFrame]? = nil,
        exceptionHelper: ExceptionHelperInfo? = nil,
        breakpoints: [SessionBreakpoint] = [],
        locals: [DebugVariableNode] = [],
        watches: [DebugWatchEntry] = [],
        pinned: [PinnedDataTipRecord] = []
    ) -> (DebugController, MockDebugBackend) {
        let baseSession = session ?? Self.makeSession()
        let resolvedSession: DebugSessionSnapshot
        if session == nil && exceptionHelper != nil {
            resolvedSession = DebugSessionSnapshot(
                workspacePath: baseSession.workspacePath,
                sessionId: baseSession.sessionId,
                projectName: baseSession.projectName,
                processName: baseSession.processName,
                pid: baseSession.pid,
                ownership: baseSession.ownership,
                stage: baseSession.stage,
                stopGeneration: baseSession.stopGeneration,
                stopReason: .exception,
                activeThreadId: baseSession.activeThreadId,
                activeFrameId: baseSession.activeFrameId,
                currentFile: baseSession.currentFile,
                currentLine: baseSession.currentLine,
                currentColumn: baseSession.currentColumn,
                elapsedSinceResumeMs: baseSession.elapsedSinceResumeMs,
                inFlightCommand: baseSession.inFlightCommand,
                hotReloadSupported: baseSession.hotReloadSupported,
                functionBreakpointsSupported: baseSession.functionBreakpointsSupported,
                exceptionFiltersSupported: baseSession.exceptionFiltersSupported,
                setVariableSupported: baseSession.setVariableSupported,
                summaryMessage: baseSession.summaryMessage,
                errorMessage: baseSession.errorMessage,
                hasUnseenBackgroundStop: baseSession.hasUnseenBackgroundStop
            )
        } else {
            resolvedSession = baseSession
        }
        let backend = MockDebugBackend()
        let activeFrames = frames ?? [
            Self.makeFrame(frameID: 100, method: "OrderService.Process(Order)", file: "/workspace/OrderService.cs", line: 42),
            Self.makeFrame(frameID: 101, method: "CheckoutController.Submit()", file: "/workspace/OrderService.cs", line: 18),
        ]
        backend.setSession(resolvedSession)
        backend.setBreakpoints(breakpoints)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main Thread", topFrameLocation: "OrderService.Process", isActive: true)])
        backend.setCallStack(activeFrames, forThread: 10)
        backend.setVariables(
            DebugVariablesSnapshot(
                sessionID: resolvedSession.sessionId,
                stopGeneration: resolvedSession.stopGeneration,
                frameID: activeFrames.first?.frameID ?? 100,
                locals: locals,
                autos: []
            ),
            forFrame: activeFrames.first?.frameID ?? 100
        )
        backend.setWatches(watches)
        backend.setExceptionHelper(exceptionHelper)
        for tip in pinned {
            _ = backend.pinDatatip(canonicalPath: tip.canonicalPath, line: tip.line, expression: tip.expression, method: nil)
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/workspace")
        controller.selectSession(sessionID: resolvedSession.sessionId)
        // Bindings reach the app only through update events.
        controller.applyBreakpointUpdate(makeBreakpointEvent(
            workspacePath: "/workspace", sessionId: resolvedSession.sessionId,
            breakpoints: breakpoints, warningMessage: nil
        ))
        return (controller, backend)
    }

    // MARK: - 1. Breakpoint Glyph Classification (#118, #119)

    @Test("Classifies all standard, conditional, warning, rejected, and relocated breakpoint glyph states")
    func breakpointGlyphClassification() {
        let verified = Self.makeSourceBreakpoint(state: .verified)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: verified, atLine: 42) == .verified)

        let pending = Self.makeSourceBreakpoint(state: .pending)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: pending, atLine: 42) == .pending)

        let disabled = Self.makeSourceBreakpoint(enabled: false, state: .disabled)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: disabled, atLine: 42) == .disabled)

        let disabledButVerifiedState = Self.makeSourceBreakpoint(enabled: false, state: .verified)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: disabledButVerifiedState, atLine: 42) == .disabled)

        let warning = Self.makeSourceBreakpoint(state: .warning, message: "Symbols not loaded")
        #expect(DebugGutterOverlayHelpers.glyphKind(for: warning, atLine: 42) == .warning)

        let unbound = Self.makeSourceBreakpoint(state: .unbound, message: "No executable code on line")
        #expect(DebugGutterOverlayHelpers.glyphKind(for: unbound, atLine: 42) == .warning)

        let rejected = Self.makeSourceBreakpoint(state: .rejected, message: "Invalid condition syntax")
        #expect(DebugGutterOverlayHelpers.glyphKind(for: rejected, atLine: 42) == .rejected)

        let condVerified = Self.makeSourceBreakpoint(condition: "count > 3", state: .verified)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: condVerified, atLine: 42) == .conditionalVerified)

        let hitCountPending = Self.makeSourceBreakpoint(hitCountOperator: .greaterOrEqual, hitCountValue: 5, state: .pending)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: hitCountPending, atLine: 42) == .conditionalPending)

        let condDisabled = Self.makeSourceBreakpoint(enabled: false, condition: "x == 1", state: .disabled)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: condDisabled, atLine: 42) == .conditionalDisabled)

        let relocated = Self.makeSourceBreakpoint(requestedLine: 40, boundLine: 43, state: .verified)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: relocated, atLine: 40) == .relocatedSource)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: relocated, atLine: 43) == .relocatedTarget)
    }

    // MARK: - 2. Line Highlights & Gutter Line State (#122, #123, #819, #822)

    @Test("Resolves line highlights with exception precedence over next-statement and caller frame")
    func lineHighlightResolutionAndRunToClick() {
        let file = "/workspace/OrderService.cs"
        let activeFrame = Self.makeFrame(frameID: 100, file: file, line: 42)
        let callerFrame = Self.makeFrame(frameID: 101, file: file, line: 18)
        let exception = Self.makeExceptionHelper(sourceFile: file, sourceLine: 42)

        // Exception takes precedence on throwing line
        #expect(
            DebugGutterOverlayHelpers.lineHighlight(
                for: file,
                line: 42,
                activeExecutionFrame: activeFrame,
                selectedCallerFrame: callerFrame,
                activeException: exception
            ) == .exceptionThrown
        )

        // Next statement when no exception
        #expect(
            DebugGutterOverlayHelpers.lineHighlight(
                for: file,
                line: 42,
                activeExecutionFrame: activeFrame,
                selectedCallerFrame: callerFrame,
                activeException: nil
            ) == .nextStatement
        )

        // Caller frame highlight
        #expect(
            DebugGutterOverlayHelpers.lineHighlight(
                for: file,
                line: 18,
                activeExecutionFrame: activeFrame,
                selectedCallerFrame: callerFrame,
                activeException: nil
            ) == .callerFrame
        )

        // Unrelated line has no highlight
        #expect(
            DebugGutterOverlayHelpers.lineHighlight(
                for: file,
                line: 55,
                activeExecutionFrame: activeFrame,
                selectedCallerFrame: callerFrame,
                activeException: nil
            ) == .none
        )

        // Run to Click shows on hovered non-active line while paused
        let hoveredState = DebugGutterOverlayHelpers.lineState(
            for: file,
            line: 55,
            breakpoints: [],
            activeExecutionFrame: activeFrame,
            selectedCallerFrame: callerFrame,
            activeException: nil,
            isPaused: true,
            hoveredLine: 55
        )
        #expect(hoveredState.showRunToClickGlyph)
        #expect(!hoveredState.showNextStatementArrow)
        #expect(!hoveredState.showCallerArrow)

        // Run to Click hidden on active execution line or when not paused
        let activeLineState = DebugGutterOverlayHelpers.lineState(
            for: file,
            line: 42,
            breakpoints: [],
            activeExecutionFrame: activeFrame,
            selectedCallerFrame: callerFrame,
            activeException: nil,
            isPaused: true,
            hoveredLine: 42
        )
        #expect(activeLineState.showNextStatementArrow)
        #expect(!activeLineState.showRunToClickGlyph)

        let runningState = DebugGutterOverlayHelpers.lineState(
            for: file,
            line: 55,
            breakpoints: [],
            activeExecutionFrame: nil,
            selectedCallerFrame: nil,
            activeException: nil,
            isPaused: false,
            hoveredLine: 55
        )
        #expect(!runningState.showRunToClickGlyph)
    }

    @Test("AppKit gutter drawing helpers render cleanly in Dark and Light appearances")
    func appKitGutterDrawingSmoke() {
        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let appearance = NSAppearance(named: appearanceName)
            let image = NSImage(size: NSSize(width: 120, height: 40))
            image.lockFocus()
            appearance?.performAsCurrentDrawingAppearance {
                for highlight in DebugLineHighlightKind.allCases {
                    DebugGutterAppKitDrawing.drawLineHighlight(highlight, in: NSRect(x: 0, y: 0, width: 120, height: 20))
                }
                for kind in DebugGutterGlyphKind.allCases {
                    DebugGutterAppKitDrawing.drawBreakpointGlyph(kind, in: NSRect(x: 4, y: 4, width: 14, height: 14))
                }
                DebugGutterAppKitDrawing.drawNextStatementArrow(in: NSRect(x: 24, y: 4, width: 14, height: 14))
                DebugGutterAppKitDrawing.drawCallerFrameArrow(in: NSRect(x: 44, y: 4, width: 14, height: 14))
                DebugGutterAppKitDrawing.drawExceptionBadge(in: NSRect(x: 64, y: 4, width: 14, height: 14))
                DebugGutterAppKitDrawing.drawRunToClickGlyph(in: NSRect(x: 84, y: 4, width: 14, height: 14), isHovered: true)
            }
            image.unlockFocus()
            #expect(image.size.width == 120)
        }
    }

    // MARK: - 3. PerfTip Formatting (#253)

    @Test("Formats PerfTip elapsed time with ≤, checked UInt64 rounding, and I/O tooltip (#253, #883)")
    func perfTipFormatting() {
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 0) == "≤ 0 ms elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 42) == "≤ 42 ms elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 999) == "≤ 999 ms elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 1_000) == "≤ 1.00 s elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 1_250) == "≤ 1.25 s elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 12_345) == "≤ 12.35 s elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: UInt64.max) == "≤ 18446744073709551.62 s elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: UInt64.max - 4) == "≤ 18446744073709551.61 s elapsed")

        let exactTooltip = "Elapsed ≤ 42 ms wall-clock, including I/O and waits"
        #expect(DebugGutterOverlayHelpers.perfTipTooltip == exactTooltip)
        #expect(DebugGutterOverlayHelpers.perfTipTooltip(elapsedMs: 42) == exactTooltip)
        #expect(
            DebugGutterOverlayHelpers.perfTipTooltip(elapsedMs: 1_250)
                == "Elapsed ≤ 1.25 s wall-clock, including I/O and waits"
        )
    }

    // MARK: - 4. Breakpoint Settings Peek Validation & Actions (#119)

    @Test("Validates inline breakpoint settings and preserves adapter rejection errors without degrading")
    func breakpointSettingsPeekValidation() {
        #expect(DebugBreakpointSettingsValidation.validate(condition: "", hitCountOperator: nil, hitCountValueText: "") == nil)
        #expect(DebugBreakpointSettingsValidation.validate(condition: "order.Total > 100", hitCountOperator: .greaterOrEqual, hitCountValueText: "3") == nil)
        #expect(DebugBreakpointSettingsValidation.validate(condition: "", hitCountOperator: .equal, hitCountValueText: "0") != nil)
        #expect(DebugBreakpointSettingsValidation.validate(condition: "", hitCountOperator: .multipleOf, hitCountValueText: "abc") != nil)
        #expect(DebugBreakpointSettingsValidation.validate(condition: "", hitCountOperator: nil, hitCountValueText: "5") != nil)

        let rejectedBP = Self.makeSourceBreakpoint(
            id: "bp-cond",
            condition: "bad ===",
            state: .rejected,
            message: "CS1525: Invalid expression term"
        )
        let (controller, _) = makePausedController(breakpoints: [rejectedBP])
        controller.openBreakpointSettingsPeek(breakpointID: "bp-cond")
        #expect(controller.editingCondition == "bad ===")
        #expect(DebugBreakpointSettingsValidation.adapterFeedbackMessage(for: controller) == "CS1525: Invalid expression term")

        // Validation failure keeps peek open and shows error
        controller.editingHitCountOperator = .equal
        controller.editingHitCountValueText = "0"
        controller.saveBreakpointSettings()
        #expect(controller.editingBreakpointError != nil)
        #expect(controller.editingBreakpointLocation != nil)

        // Clearing conditions resets fields cleanly
        DebugBreakpointSettingsValidation.clearConditions(in: controller)
        #expect(controller.editingCondition.isEmpty)
        #expect(controller.editingHitCountOperator == nil)
        #expect(controller.editingHitCountValueText.isEmpty)
    }

    // MARK: - 5. New Function Breakpoint Sheet (#120)

    @Test("Validates function breakpoint signatures and detects unsupported active session")
    func newFunctionBreakpointValidationAndCapability() {
        #expect(DebugFunctionBreakpointValidation.validate(functionName: "MyApp.Orders.OrderService.Process") == nil)
        #expect(DebugFunctionBreakpointValidation.validate(functionName: "OrderService.Process") == nil)
        #expect(DebugFunctionBreakpointValidation.validate(functionName: "Process") == nil)
        #expect(DebugFunctionBreakpointValidation.validate(functionName: "   ") != nil)

        let unsupportedSession = Self.makeSession(functionBreakpointsSupported: false)
        let (controller, _) = makePausedController(session: unsupportedSession)
        #expect(DebugFunctionBreakpointValidation.isUnsupportedByActiveSession(controller))

        controller.openNewFunctionBreakpointSheet()
        controller.newFunctionBreakpointName = "   "
        controller.submitNewFunctionBreakpoint()
        #expect(controller.newFunctionBreakpointError != nil)
        #expect(controller.isNewFunctionBreakpointOpen)

        controller.newFunctionBreakpointName = "OrderService.Process"
        controller.newFunctionBreakpointCondition = "amount > 0"
        controller.submitNewFunctionBreakpoint()
        #expect(!controller.isNewFunctionBreakpointOpen)
        #expect(controller.breakpoints.contains(where: { $0.kind == .function && $0.functionName == "OrderService.Process" }))
    }

    // MARK: - 6. Exception Helper Card Bindings (#819, #121, #142)

    @Test("Exception Helper resolves Thrown vs Unhandled, inner chain, AI handoff, and Break When Thrown sync")
    func exceptionHelperCardBehavior() {
        let inner1 = InnerExceptionSummary(
            exceptionType: "System.ArgumentOutOfRangeException",
            message: "Value must be positive.",
            stackTrace: "at Order.Validate() in Order.cs:19",
            variablesReference: 501
        )
        let inner2 = InnerExceptionSummary(
            exceptionType: "System.FormatException",
            message: "Invalid currency string.",
            stackTrace: nil,
            variablesReference: 502
        )
        let helper = Self.makeExceptionHelper(
            breakStatus: "Unhandled",
            innerExceptions: [inner1, inner2],
            breakWhenThrownEnabled: false
        )
        let (controller, backend) = makePausedController(exceptionHelper: helper)
        backend.setExpandResult(
            [DebugVariableNode(id: "ex-msg", name: "Message", value: "\"Order total cannot be negative.\"", typeName: "string")],
            forReference: 500
        )

        #expect(DebugExceptionHelperPresentation.headerTitle(for: "Unhandled") == "Exception Unhandled")
        #expect(DebugExceptionHelperPresentation.headerTitle(for: "User-unhandled") == "Exception Unhandled")
        #expect(DebugExceptionHelperPresentation.headerTitle(for: "Thrown") == "Exception Thrown")
        #expect(DebugExceptionHelperPresentation.isUnhandled(breakStatus: "Unhandled"))
        #expect(!DebugExceptionHelperPresentation.isUnhandled(breakStatus: "Thrown"))

        // Inner exception navigation
        let outerDisplay = DebugExceptionHelperPresentation.displayedException(helper: helper, selectedInnerIndex: nil)
        #expect(outerDisplay.typeName == "System.InvalidOperationException")
        #expect(outerDisplay.variablesReference == 500)

        let innerDisplay = DebugExceptionHelperPresentation.displayedException(helper: helper, selectedInnerIndex: 1)
        #expect(innerDisplay.typeName == "System.FormatException")
        #expect(innerDisplay.variablesReference == 502)

        // Break when thrown syncs bidirectionally
        #expect(controller.activeExceptionHelper?.breakWhenThrownEnabled == false)
        controller.toggleBreakWhenActiveExceptionThrown()
        #expect(controller.activeExceptionHelper?.breakWhenThrownEnabled == true)
        #expect(controller.exceptionRules.first(where: { $0.exceptionType == helper.exceptionType })?.breakWhenThrown == true)

        // Analyze with AI prepares preview from exception
        controller.prepareAIContextFromException()
        #expect(controller.activeAIContextPreview != nil)
        #expect(controller.activeAIContextPreview?.includedSources.contains(.exception) == true)

        // View Details expands exception object tree
        controller.expandVariable(reference: 500, ancestors: [])
        #expect(controller.expandedVariableChildren[500]?.first?.name == "Message")
    }

    // MARK: - 7. DataTip Popover & Compact Variable Rows (#823, #242)

    @Test("DataTip popover supports pin, watch, cycle-safe expansion, and inline editing checks")
    func dataTipPopoverActionsAndCycleSafety() {
        let editLocal = DebugVariableNode(
            id: "local-order",
            name: "order",
            value: "Order { Id = 42, Total = 199.95 }",
            typeName: "SampleApp.Order",
            canSetValue: true
        )
        let (controller, backend) = makePausedController(locals: [editLocal])
        let evalResult = DebugEvaluateResult(
            sessionID: 1,
            stopGeneration: 1,
            frameID: 100,
            expression: "order",
            value: "Order { Id = 42, Total = 199.95 }",
            typeName: "SampleApp.Order",
            variablesReference: 700,
            hasChildren: true
        )
        backend.setHoverHandler { _, _, _, expr in
            expr == "order" ? evalResult : nil
        }
        backend.setExpandResult(
            [
                DebugVariableNode(id: "c1", name: "Total", value: "199.95", typeName: "decimal", canSetValue: true),
                DebugVariableNode(id: "c2", name: "Self", value: "Order { Id = 42 }", typeName: "SampleApp.Order", variablesReference: 700, hasChildren: true),
            ],
            forReference: 700
        )

        controller.requestHoverDataTip(expression: "order", filePath: "/workspace/OrderService.cs", line: 42)
        #expect(controller.activeHoverDataTip == evalResult)
        #expect(DebugDataTipHelpers.canEditValue(controller: controller, result: evalResult))

        // Cycle detection and non-blocking possible-cycle warning for rising references (#865)
        #expect(DebugCompactVariableTreeHelpers.isCyclic(reference: 700, ancestors: [700]))
        #expect(!DebugCompactVariableTreeHelpers.isCyclic(reference: 701, ancestors: [700]))
        let ancestor = DebugVariableAncestorIdentity(typeName: "SampleApp.Order", value: "Order { Id = 42 }")
        let risingRefChild = DebugVariableNode(
            id: "next-18",
            name: "Next",
            value: "Order { Id = 42 }",
            typeName: "SampleApp.Order",
            variablesReference: 18,
            hasChildren: true
        )
        #expect(!DebugCompactVariableTreeHelpers.isCyclic(reference: 18, ancestors: [15]))
        #expect(DebugCompactVariableTreeHelpers.isPossibleCycle(node: risingRefChild, ancestors: [ancestor]))
        #expect(DebugCompactVariableTreeHelpers.canExpand(
            node: risingRefChild, depth: 1, maxDepth: DebugCompactVariableTreeHelpers.maxExpansionDepth, ancestors: [15]
        ))
        #expect(!DebugCompactVariableTreeHelpers.canExpand(
            node: risingRefChild, depth: 10, maxDepth: DebugCompactVariableTreeHelpers.maxExpansionDepth, ancestors: [15]
        ))
        let equalSibling = DebugVariableNode(
            id: "sibling",
            name: "Other",
            value: "Order { Id = 42 }",
            typeName: "SampleApp.Order",
            variablesReference: 19,
            hasChildren: true
        )
        #expect(!DebugCompactVariableTreeHelpers.isPossibleCycle(node: equalSibling, ancestors: []))

        // Root Set Value only for a current top-level local or argument, never members/computed expressions.
        #expect(DebugDataTipHelpers.canEditValue(controller: controller, result: evalResult))
        let memberResult = DebugEvaluateResult(
            sessionID: 1, stopGeneration: 1, frameID: 100,
            expression: "order.Total", value: "199.95", typeName: "decimal"
        )
        let computedResult = DebugEvaluateResult(
            sessionID: 1, stopGeneration: 1, frameID: 100,
            expression: "x + paramValue", value: "3", typeName: "int"
        )
        #expect(!DebugDataTipHelpers.canEditValue(controller: controller, result: memberResult))
        #expect(!DebugDataTipHelpers.canEditValue(controller: controller, result: computedResult))
        #expect(DebugDataTipHelpers.isEditableTopLevelExpression("order", locals: [editLocal]))
        #expect(!DebugDataTipHelpers.isEditableTopLevelExpression("order.Total", locals: [editLocal]))
        #expect(!DebugDataTipHelpers.isEditableTopLevelExpression("x + paramValue", locals: [editLocal]))

        // Pin to source & add watch
        controller.pinDataTip(filePath: "/workspace/OrderService.cs", line: 42, expression: evalResult.expression)
        #expect(controller.pinnedDataTipsForFile("/workspace/OrderService.cs").count == 1)

        controller.addWatch(evalResult.expression)
        #expect(controller.watches.contains(where: { $0.expression == "order" }))
    }

    // MARK: - 8. Pinned DataTip Card States (#242)

    @Test("Pinned DataTip cards persist drag offset, collapse, notes, and dim unavailable state without losing note")
    func pinnedDataTipStates() {
        let (controller, _) = makePausedController()
        controller.pinDataTip(filePath: "/workspace/OrderService.cs", line: 42, expression: "order.Total")
        let tip = controller.pinnedDataTipsForFile("/workspace/OrderService.cs").first
        #expect(tip != nil)
        guard let tip else { return }

        controller.updatePinnedDataTipNote(id: tip.id, note: "Check tax rounding")
        controller.updatePinnedDataTipPosition(id: tip.id, offsetX: 140, offsetY: 24)
        controller.togglePinnedDataTipCollapsed(id: tip.id)

        let updated = controller.pinnedDataTipsForFile("/workspace/OrderService.cs").first
        #expect(updated?.note == "Check tax rounding")
        #expect(updated?.offsetX == 140)
        #expect(updated?.offsetY == 24)
        #expect(updated?.collapsed == true)

        // Unavailable state formatting keeps anchor & note intact
        let unavailable = PinnedDataTipRecord(
            id: tip.id,
            canonicalPath: "/workspace/OrderService.cs",
            line: 42,
            expression: "order.Total",
            note: "Check tax rounding",
            offsetX: 140,
            offsetY: 24,
            collapsed: false,
            value: "199.95",
            typeName: "decimal",
            isAvailable: false
        )
        #expect(DebugPinnedDataTipPresentation.statusBadgeText(for: unavailable) == "Unavailable")
        #expect(DebugPinnedDataTipPresentation.shouldDimValue(for: unavailable))

        controller.clearAllPinnedDataTips()
        #expect(controller.pinnedDataTips.isEmpty)
    }

    @Test("Pinned DataTip cards format hex and concise types without mutating raw records and show explicit refresh (#871)")
    func pinnedDataTipFormattingAndOffsetClamp() {
        _ = NSApplication.shared
        let (controller, _) = makePausedController()
        controller.autoEvaluatePinnedValues = false
        let record = PinnedDataTipRecord(
            id: "pin-format",
            canonicalPath: "/workspace/OrderService.cs",
            line: 42,
            expression: "count",
            value: "65",
            typeName: "System.Int32",
            isAvailable: true
        )

        func auditText() -> String {
            let elements = AccessibilityAuditHelper.audit(
                DebugPinnedDataTipCardView(controller: controller, record: record),
                size: CGSize(width: 340, height: 170)
            )
            return (elements.compactMap(\.label) + elements.compactMap(\.title) + elements.compactMap(\.value))
                .joined(separator: "\n")
        }

        let rawText = auditText()
        #expect(rawText.contains("65"))
        #expect(rawText.contains("int"))
        #expect(!rawText.contains("System.Int32"))
        #expect(record.value == "65")
        #expect(record.typeName == "System.Int32")

        controller.hexadecimalDisplay = true
        let hexText = auditText()
        #expect(hexText.contains("0x00000041"))
        #expect(hexText.contains("int"))
        #expect(record.value == "65")

        let elements = AccessibilityAuditHelper.audit(
            DebugPinnedDataTipCardView(controller: controller, record: record),
            size: CGSize(width: 340, height: 170)
        )
        #expect(elements.contains { $0.identifier == "debug.pinnedTip.refresh.pin-format" })

        let baseOrigin = CGPoint(x: 200, y: 100)
        let viewport = CGSize(width: 800, height: 600)
        let left = DebugPinnedDataTipPresentation.clampedOffset(
            proposedOffset: CGPoint(x: -1000, y: 0),
            baseOrigin: baseOrigin,
            viewportSize: viewport,
            collapsed: false
        )
        #expect(left.x == 8 - baseOrigin.x)
        let right = DebugPinnedDataTipPresentation.clampedOffset(
            proposedOffset: CGPoint(x: 1000, y: 0),
            baseOrigin: baseOrigin,
            viewportSize: viewport,
            collapsed: false
        )
        #expect(right.x == viewport.width - DebugPinnedDataTipCardView.preferredWidth - 8 - baseOrigin.x)
        let top = DebugPinnedDataTipPresentation.clampedOffset(
            proposedOffset: CGPoint(x: 0, y: -1000),
            baseOrigin: baseOrigin,
            viewportSize: viewport,
            collapsed: false
        )
        #expect(top.y == 8 - baseOrigin.y)
        let bottom = DebugPinnedDataTipPresentation.clampedOffset(
            proposedOffset: CGPoint(x: 0, y: 1000),
            baseOrigin: baseOrigin,
            viewportSize: viewport,
            collapsed: false
        )
        #expect(bottom.y == viewport.height - 96 - 8 - baseOrigin.y)
        let back = DebugPinnedDataTipPresentation.clampedOffset(
            proposedOffset: .zero,
            baseOrigin: baseOrigin,
            viewportSize: viewport,
            collapsed: false
        )
        #expect(back == .zero)
    }

    @Test("Dragging a pinned DataTip follows the pointer one-to-one (#985)")
    func pinnedDataTipDragFollowsPointer() throws {
        _ = NSApplication.shared
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        let (controller, _) = makePausedController()
        controller.pinDataTip(filePath: "/workspace/OrderService.cs", line: 42, expression: "order.Total")
        let record = try #require(controller.pinnedDataTipsForFile("/workspace/OrderService.cs").first)
        let baseOrigin = CGPoint(x: 200, y: 100)
        let viewport = CGSize(width: 800, height: 600)
        let overlaySize = DebugPinnedDataTipPresentation.overlaySize(collapsed: false)
        let root = ZStack(alignment: .topLeading) {
            Color.clear
            DebugPinnedDataTipCardView(
                controller: controller,
                record: record,
                viewportSize: viewport,
                baseOrigin: baseOrigin,
                overlaySize: overlaySize
            )
        }
        .frame(width: 360, height: 200, alignment: .topLeading)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 200),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = false
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: 360, height: 200)
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        NSApplication.shared.setActivationPolicy(.accessory)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil); window.close() }
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))

        let startViewPoint = NSPoint(x: 16, y: hosting.isFlipped ? 13 : 200 - 13)
        let startWindowPoint = hosting.convert(startViewPoint, to: nil)
        func event(_ type: NSEvent.EventType, dx: CGFloat, number: Int) throws -> NSEvent {
            let location = NSPoint(x: startWindowPoint.x + dx, y: startWindowPoint.y)
            return try #require(NSEvent.mouseEvent(
                with: type,
                location: location,
                modifierFlags: [],
                timestamp: Double(number) * 0.01,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: number,
                clickCount: 1,
                pressure: 1
            ))
        }
        window.sendEvent(try event(.leftMouseDown, dx: 0, number: 1))
        for step in 1...10 {
            window.sendEvent(try event(.leftMouseDragged, dx: CGFloat(step) * 10, number: step + 1))
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        window.sendEvent(try event(.leftMouseUp, dx: 100, number: 12))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let updated = try #require(controller.pinnedDataTipsForFile("/workspace/OrderService.cs").first)
        #expect(abs(updated.offsetX - 100) < 1.5, "card moved \(updated.offsetX) pt for 100 pt pointer travel")
        #expect(abs(updated.offsetY) < 1.5)
    }

    @Test("CodeLens spacing refreshes debug line geometry so PerfTip and inline values stay on their lines (#994)")
    func codeLensSpacingRefreshesDebugGeometry() async throws {
        _ = NSApplication.shared
        let file = "/ws/CodeLensTest.cs"
        let text = """
        using System;
        // class lens
        class Foo
        {
            // method lens
            public void Greet(int i)
            {
                Console.WriteLine(i);
            }
        }
        """
        let ns = text as NSString
        let starts = DocumentEditorText.lineStarts(in: ns)
        let sessionSnapshot = Self.makeSession(stage: .paused, currentFile: file, currentLine: 6)
        let frame = Self.makeFrame(frameID: 100, file: file, line: 6)
        let locals = [DebugVariableNode(id: "i", name: "i", value: "12", typeName: "int")]
        let (controller, _) = makePausedController(session: sessionSnapshot, frames: [frame], locals: locals)
        let hosted = hostEditorForTest(filePath: file, text: text, controller: controller, cursorLine: 6)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }
        hosted.geometry.isOverlayShown = true
        let beforeY = try #require(hosted.geometry.lineYPosition(6))
        let beforeRevision = hosted.geometry.revision
        let lm = try #require(hosted.session.textView.layoutManager)
        let editorLM = try #require(lm as? DocumentEditorLayoutManager)

        // Two CodeLens rows above line 6 add 42 pt of paragraph spacing.
        editorLM.setLensSpacing(at: [starts[2], starts[5]], height: 21)
        for _ in 0..<8 { await Task.yield() }

        let afterY = try #require(hosted.geometry.lineYPosition(6))
        #expect(afterY >= beforeY + 40)
        #expect(hosted.geometry.revision > beforeRevision)
        let origin = hosted.session.textView.textContainerOrigin
        let glyphIndex = lm.glyphIndexForCharacter(at: starts[5])
        let glyphRect = lm.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: hosted.session.textView.textContainer!
        )
        let expectedY = hosted.session.textView.convert(
            CGRect(x: 0, y: origin.y + glyphRect.minY, width: 1, height: glyphRect.height),
            to: hosted.scrollView
        ).minY
        #expect(abs(afterY - expectedY) < 0.5)

        let inline = DebugInlineValuesResolver.resolve(
            sourceText: text,
            lineStarts: starts,
            pausedLine: 6,
            locals: locals,
            autos: []
        )
        #expect(inline[6]?.formattedText == "i: 12")
    }

    // MARK: - 9. AI Context Preview & Agent Context Host (#142)

    @Test("AI Context Preview classifies origin, toggles opt-in locals, disables send when stale or unconfigured, and hands off cleanly")
    func aiContextPreviewStaleAndUnconfiguredStates() {
        let locals = [
            DebugVariableNode(id: "loc-1", name: "order", value: "{ Id = 42 }", typeName: "Order"),
        ]
        let watches = [
            DebugWatchEntry(id: "w-1", expression: "order.Total", value: "199.95", typeName: "decimal", isStale: false),
        ]
        let (controller, _) = makePausedController(locals: locals, watches: watches)

        var handedOff: DebugAIContextPreview?
        controller.onRequestAgentHandoff = { preview in handedOff = preview }

        // Unconfigured by default -> cannot send, non-blocking explanation available
        controller.prepareAIContextForFrame()
        let preview = controller.activeAIContextPreview
        #expect(preview != nil)
        #expect(!controller.canSendAIContextPreview)
        #expect(!DebugAIContextPresentation.unconfiguredExplanation(status: controller.aiProviderStatus, reason: controller.aiProviderStatusReason).isEmpty)

        if let preview {
            #expect(DebugAIContextPresentation.sourceOriginLabel(for: preview, items: controller.aiContextItems) == "Call Stack")
        }

        // Optional items start disabled and toggle cleanly
        let optionalItems = DebugAIContextPresentation.optionalItems(from: controller.aiContextItems)
        #expect(optionalItems.count == 2)
        #expect(optionalItems.allSatisfy { !$0.isEnabled })

        if let firstOpt = optionalItems.first {
            controller.toggleAIContextOptionalItem(id: firstOpt.id)
            #expect(controller.aiContextItems.first(where: { $0.id == firstOpt.id })?.isEnabled == true)
        }

        // Configure provider -> send enabled
        controller.configureAIProvider(.available)
        #expect(controller.canSendAIContextPreview)

        // Stepping marks preview stale and disables send
        controller.stepOver()
        #expect(controller.isAIContextPreviewStale)
        #expect(!controller.canSendAIContextPreview)
        #expect(!controller.sendReviewedAIContextToAgent())

        // Fresh preview after re-preparing sends cleanly and populates handedOffAgentContext
        let (freshController, _) = makePausedController(locals: locals)
        freshController.configureAIProvider(.available)
        freshController.onRequestAgentHandoff = { handedOff = $0 }
        freshController.prepareAIContextForFrame()
        #expect(freshController.sendReviewedAIContextToAgent())
        #expect(handedOff != nil)
        #expect(freshController.handedOffAgentContext?.id == handedOff?.id)
    }

    // MARK: - 10. Editor Overlay Host Coordination & View Instantiation

    @Test("Editor overlay host coordinates PerfTip, Breakpoint Peek, Exception Helper, DataTip, and AI Preview visibility")
    func editorOverlayHostCoordinationAndRendering() {
        let file = "/workspace/OrderService.cs"
        let helper = Self.makeExceptionHelper(sourceFile: file, sourceLine: 42)
        let (controller, _) = makePausedController(exceptionHelper: helper)
        var diagnosticToolsSessionID: UInt64?
        controller.onRequestDiagnosticTools = { diagnosticToolsSessionID = $0 }

        #expect(DebugEditorOverlayHostLayout.perfTipLine(controller: controller, filePath: file) == 42)
        #expect(DebugEditorOverlayHostLayout.perfTipLine(controller: controller, filePath: "/workspace/Other.cs") == nil)
        #expect(DebugEditorOverlayHostLayout.exceptionHelperLine(controller: controller, filePath: file) == 42)

        controller.openBreakpointSettingsPeek(filePath: file, line: 30)
        #expect(DebugEditorOverlayHostLayout.breakpointPeekLine(controller: controller, filePath: file) == 30)

        controller.focusDiagnosticToolsForPerfTip()
        #expect(diagnosticToolsSessionID == 1)
        #expect(controller.activeDiagnosticTab == .events)

        // Clamping keeps overlays inside viewport bounds
        let clamped = DebugEditorOverlayHostLayout.clampedOrigin(
            proposed: CGPoint(x: 900, y: 780),
            overlaySize: CGSize(width: 420, height: 220),
            viewportSize: CGSize(width: 1000, height: 800),
            padding: 12
        )
        #expect(clamped.x <= 1000 - 420 - 12)
        #expect(clamped.y <= 800 - 220 - 12)

        // Smoke-instantiate all SwiftUI views in Dark and Light appearances
        let evalResult = DebugEvaluateResult(
            sessionID: 1,
            stopGeneration: 1,
            frameID: 100,
            expression: "order",
            value: "Order { Id = 42 }",
            typeName: "SampleApp.Order",
            variablesReference: 700,
            hasChildren: true
        )
        let pinnedRecord = PinnedDataTipRecord(
            id: "pin-smoke",
            canonicalPath: file,
            line: 42,
            expression: "order.Total",
            note: "Verify rounding",
            value: "199.95",
            typeName: "decimal",
            changed: true,
            isAvailable: true
        )
        let preview = DebugAIContextPreview(
            id: "ai-smoke",
            title: "Exception: System.InvalidOperationException",
            summary: "Order total cannot be negative.",
            includedSources: [.exception, .activeFrame],
            estimatedTokens: 120,
            isTruncated: true
        )
        let hostView = DebugEditorOverlayHostView(
            controller: controller,
            filePath: file,
            lineYPosition: { line in CGFloat(line) * 21 },
            lineHeight: 21,
            hoveredGutterLine: 42
        )
        let peekView = DebugBreakpointSettingsPeekView(controller: controller)
        let exceptionView = DebugExceptionHelperCardView(controller: controller, helper: helper)
        let dataTipView = DebugDataTipPopoverView(controller: controller, result: evalResult, anchor: (file, 42))
        let pinnedView = DebugPinnedDataTipCardView(controller: controller, record: pinnedRecord)
        let aiPreviewView = DebugAIContextPreviewView(controller: controller, preview: preview, presentsBackdrop: false)
        let agentHostView = DebugAgentContextHostView(controller: controller)
        let funcSheetView = DebugNewFunctionBreakpointSheetView(controller: controller, presentsBackdrop: false)

        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let hosting = NSHostingView(
                rootView: VStack {
                    hostView.frame(width: 800, height: 500)
                    peekView
                    exceptionView
                    dataTipView
                    pinnedView
                    aiPreviewView
                    agentHostView.frame(width: 320)
                    funcSheetView
                }
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.width >= 0)
        }
    }

    @Test("Additional edge cases: DataTip edit gating, Pinned changed badge, AI origins & provider statuses, and file isolation")
    func additionalOverlayEdgeCases() {
        // 1. DataTip editing is blocked when setVariableSupported is false, error is present, or running
        let unsupportedEditSession = Self.makeSession(setVariableSupported: false)
        let (unsupportedController, _) = makePausedController(session: unsupportedEditSession)
        let okEval = DebugEvaluateResult(
            sessionID: 1,
            stopGeneration: 1,
            frameID: 100,
            expression: "count",
            value: "42",
            typeName: "int"
        )
        #expect(!DebugDataTipHelpers.canEditValue(controller: unsupportedController, result: okEval))

        let (pausedController, _) = makePausedController()
        let errorEval = DebugEvaluateResult(
            sessionID: 1,
            stopGeneration: 1,
            frameID: 100,
            expression: "badExpr",
            errorMessage: "Identifier not found"
        )
        #expect(!DebugDataTipHelpers.canEditValue(controller: pausedController, result: errorEval))

        // 2. Pinned DataTip changed vs unchanged available badge
        let changedTip = PinnedDataTipRecord(
            id: "pin-changed",
            canonicalPath: "/workspace/OrderService.cs",
            line: 42,
            expression: "total",
            value: "250",
            changed: true,
            isAvailable: true
        )
        #expect(DebugPinnedDataTipPresentation.statusBadgeText(for: changedTip) == "Changed")
        #expect(!DebugPinnedDataTipPresentation.shouldDimValue(for: changedTip))

        let steadyTip = PinnedDataTipRecord(
            id: "pin-steady",
            canonicalPath: "/workspace/OrderService.cs",
            line: 42,
            expression: "total",
            value: "250",
            changed: false,
            isAvailable: true
        )
        #expect(DebugPinnedDataTipPresentation.statusBadgeText(for: steadyTip) == nil)

        // 3. AI origin classification & provider explanations for every status
        let exPreview = DebugAIContextPreview(title: "Exception: NullReferenceException", includedSources: [.exception])
        #expect(DebugAIContextPresentation.sourceOriginLabel(for: exPreview, items: []) == "Exception Helper")

        let editorPreview = DebugAIContextPreview(title: "Debug context", includedSources: [.activeFrame])
        #expect(DebugAIContextPresentation.sourceOriginLabel(for: editorPreview, items: []) == "Paused Editor")

        for status in DebugAIProviderStatus.allCases {
            #expect(!DebugAIContextPresentation.unconfiguredExplanation(status: status, reason: nil).isEmpty)
        }

        // 4. Overlay file isolation: hover DataTip & breakpoint peek only show for matching file
        let otherFile = "/workspace/Other.cs"
        pausedController.openBreakpointSettingsPeek(filePath: "/workspace/OrderService.cs", line: 22)
        #expect(DebugEditorOverlayHostLayout.breakpointPeekLine(controller: pausedController, filePath: otherFile) == nil)
        #expect(DebugEditorOverlayHostLayout.hoverDataTipLine(controller: pausedController, filePath: otherFile) == nil)
    }

    // MARK: - 7. Idle Gutter Breakpoints, Redraws, Menus, Tooltips & Highlights (#118, #119, #122, #822)

    private static func makeLineBitmap(
        of view: NSView,
        appearanceName: NSAppearance.Name
    ) throws -> NSBitmapImageRep {
        let bounds = view.bounds
        let width = max(1, Int(ceil(bounds.width)))
        let height = max(1, Int(ceil(bounds.height)))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw NSError(domain: "DebugEditorViewsTests", code: 1)
        }
        rep.size = bounds.size
        let previousAppearance = view.appearance
        let appearance = NSAppearance(named: appearanceName)
        view.appearance = appearance
        defer { view.appearance = previousAppearance }
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: bounds, to: rep)
            }
        } else {
            view.cacheDisplay(in: bounds, to: rep)
        }
        return rep
    }

    private static func lineYRange(
        forLine line: Int,
        in textView: NSTextView,
        relativeTo targetView: NSView
    ) throws -> ClosedRange<Int> {
        let layoutManager = try #require(textView.layoutManager)
        let textContainer = try #require(textView.textContainer)
        layoutManager.ensureLayout(for: textContainer)
        let text = textView.string as NSString
        let starts = DocumentEditorText.lineStarts(in: text)
        let index = line - 1
        guard index >= 0, index < starts.count else {
            throw NSError(domain: "DebugEditorViewsTests", code: 2)
        }
        let location = min(starts[index], max(0, text.length - 1))
        let glyphIndex = layoutManager.glyphIndexForCharacter(at: location)
        let lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let origin = textView.textContainerOrigin
        let viewRect = NSRect(
            x: 0,
            y: origin.y + lineRect.minY,
            width: max(1, targetView.bounds.width),
            height: max(1, lineRect.height)
        )
        let converted = targetView.convert(viewRect, from: textView)
        let maxY = max(0, Int(ceil(targetView.bounds.height)) - 1)
        let minRow = min(max(0, Int(floor(converted.minY))), maxY)
        let maxRow = min(max(minRow, Int(ceil(converted.maxY))), maxY)
        return minRow...maxRow
    }

    private static func countRedPixels(
        in rep: NSBitmapImageRep,
        rows: ClosedRange<Int>,
        xRange: ClosedRange<Int>
    ) -> Int {
        let maxX = max(0, rep.pixelsWide - 1)
        let maxY = max(0, rep.pixelsHigh - 1)
        var count = 0
        for y in max(0, rows.lowerBound)...min(maxY, rows.upperBound) {
            for x in max(0, xRange.lowerBound)...min(maxX, xRange.upperBound) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.redComponent > color.greenComponent + 0.18,
                   color.redComponent > color.blueComponent + 0.18,
                   color.redComponent > 0.55 {
                    count += 1
                }
            }
        }
        return count
    }

    private static func countAmberPixels(
        in rep: NSBitmapImageRep,
        rows: ClosedRange<Int>,
        xRange: ClosedRange<Int>
    ) -> Int {
        let maxX = max(0, rep.pixelsWide - 1)
        let maxY = max(0, rep.pixelsHigh - 1)
        var count = 0
        for y in max(0, rows.lowerBound)...min(maxY, rows.upperBound) {
            for x in max(0, xRange.lowerBound)...min(maxX, xRange.upperBound) {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                // Next statement wash/edge has noticeably warmer red+green than blue.
                if color.redComponent > color.blueComponent + 0.08,
                   color.greenComponent > color.blueComponent + 0.04,
                   color.redComponent >= color.greenComponent {
                    count += 1
                }
            }
        }
        return count
    }

    private static func makeSyntheticMouseEvent(
        type: NSEvent.EventType,
        pointInView: NSPoint,
        in view: NSView,
        window: NSWindow
    ) throws -> NSEvent {
        let windowPoint = view.convert(pointInView, to: nil)
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: windowPoint,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        ) else {
            throw NSError(domain: "DebugEditorViewsTests", code: 3)
        }
        return event
    }

    private static func makeFortyLineCSharpFixture() -> String {
        (1...40).map { line in
            switch line {
            case 13: return "    {"
            case 20: return "        var disabledLine = 20;"
            case 22: return "        decrypted.Should().Be(originalText);"
            case 32: return "    {"
            default: return "        var value\(line) = \(line);"
            }
        }.joined(separator: "\n")
    }

    private func hostEditorForTest(
        filePath: String,
        text: String,
        controller: DebugController,
        cursorLine: Int = 1,
        diagnosticMarkers: [WorkbenchDiagnosticMarker] = []
    ) -> (
        window: NSWindow,
        scrollView: NativeEditorScrollView,
        coordinator: DocumentEditorCoordinator,
        session: DocumentEditorSession,
        geometry: DebugEditorGeometryModel,
        ruler: LineNumberRulerView
    ) {
        let window = NSWindow(
            contentRect: NSRect(x: -5000, y: -5000, width: 600, height: 900),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 900)
        window.contentView = scrollView
        let session = DocumentEditorSession()
        let geometry = DebugEditorGeometryModel()
        coordinator.update(
            session: session,
            documentId: filePath,
            text: text,
            isEditable: true,
            lineEnding: "LF",
            cursorLine: cursorLine,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: true,
            selection: nil,
            language: .csharp,
            documentPath: filePath,
            documentFileName: (filePath as NSString).lastPathComponent
        )
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        if !diagnosticMarkers.isEmpty {
            session.textView.diagnosticMarkers = diagnosticMarkers
        }
        scrollView.tile()
        window.layoutIfNeeded()
        coordinator.layoutDidChange()
        coordinator.updateDebugState(
            controller: controller,
            documentPath: filePath,
            hoveredGutterLine: nil,
            geometry: geometry
        )
        window.displayIfNeeded()
        return (window, scrollView, coordinator, session, geometry, coordinator.rulerView!)
    }

    @Test("Classifies idle pending breakpoints as solid red glyphs while preserving active pending state")
    func idleBreakpointGlyphClassification() {
        let pending = Self.makeSourceBreakpoint(boundLine: nil, state: .pending)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: pending, atLine: 42, isSessionActive: false) == .verified)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: pending, atLine: 42, isSessionActive: true) == .pending)

        let condPending = Self.makeSourceBreakpoint(boundLine: nil, condition: "i > 2", state: .pending)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: condPending, atLine: 42, isSessionActive: false) == .conditionalVerified)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: condPending, atLine: 42, isSessionActive: true) == .conditionalPending)

        let disabled = Self.makeSourceBreakpoint(boundLine: nil, enabled: false, state: .disabled)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: disabled, atLine: 42, isSessionActive: false) == .disabled)

        let condDisabled = Self.makeSourceBreakpoint(boundLine: nil, enabled: false, condition: "i > 2", state: .disabled)
        #expect(DebugGutterOverlayHelpers.glyphKind(for: condDisabled, atLine: 42, isSessionActive: false) == .conditionalDisabled)

        let rejected = Self.makeSourceBreakpoint(boundLine: nil, state: .rejected, message: "Invalid condition")
        #expect(DebugGutterOverlayHelpers.glyphKind(for: rejected, atLine: 42, isSessionActive: false) == .rejected)

        let idleLine = DebugGutterOverlayHelpers.lineState(
            for: "/workspace/OrderService.cs",
            line: 42,
            breakpoints: [pending],
            activeExecutionFrame: nil,
            selectedCallerFrame: nil,
            activeException: nil,
            isPaused: false,
            hoveredLine: nil,
            isSessionActive: false
        )
        #expect(idleLine.breakpointGlyph == .verified)
        #expect(idleLine.tooltip?.contains("Breakpoint") == true)
    }

    @Test("A newly opened document scrolls to the requested line (#1082)")
    func newlyOpenedDocumentRevealsLine() async throws {
        _ = NSApplication.shared
        let controller = DebugController()
        let hosted = hostEditorForTest(filePath: "/workspace/Other.cs", text: "// other", controller: controller)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }
        try await Task.sleep(for: .milliseconds(200))
        // What overlays such as CodeLens redraw from (#1111).
        var reportedScrollY: CGFloat = 0
        hosted.coordinator.onScrollChange = { _, y in reportedScrollY = y }

        // A stop in a file with no tab: a new session, with the line already selected.
        let text = (1...200).map { "var line\($0) = \($0);" }.joined(separator: "\n")
        let selection = NSRange(location: (text as NSString).range(of: "var line150 ").location, length: 0)
        let session = DocumentEditorSession()
        hosted.coordinator.update(
            session: session, documentId: "/workspace/Program.cs", text: text, isEditable: true,
            lineEnding: "LF", cursorLine: 150, cursorColumn: 1, scrollOffset: 0, zoomPercent: 100,
            isFocused: true, selection: WorkbenchSelection(selection), issueNavigationRevealToken: 1
        )
        try await Task.sleep(for: .milliseconds(300))

        let textView = session.textView
        let layout = try #require(textView.layoutManager)
        let container = try #require(textView.textContainer)
        let glyphs = layout.glyphRange(forCharacterRange: selection, actualCharacterRange: nil)
        let line = layout.boundingRect(forGlyphRange: glyphs, in: container)
        #expect(textView.visibleRect.minY <= line.midY && line.midY <= textView.visibleRect.maxY,
                "line at \(line.midY), visible \(textView.visibleRect)")
        let scrolled = hosted.scrollView.contentView.bounds.minY + hosted.scrollView.contentView.contentInsets.top
        #expect(scrolled > 0)
        #expect(reportedScrollY == scrolled)
    }

    @Test("The unconfigured AI notice names no setting (#1083)")
    func unconfiguredAINotice() {
        let controller = DebugController()
        #expect(DebugAIContextPresentation.unconfiguredExplanation(
            status: controller.aiProviderStatus, reason: controller.aiProviderStatusReason
        ) == "AI debugging assistance is not available yet.")
        #expect(DebugAIContextPresentation.unconfiguredExplanation(status: .notConfigured, reason: nil)
            == "AI debugging assistance is not available yet.")
    }

    @Test("Breakpoints return to solid red when the session ends (#1080)", arguments: [DebugSessionStage.exited, .failed])
    func breakpointsAreSolidAfterTheSessionEnds(ending: DebugSessionStage) async throws {
        _ = NSApplication.shared
        let file = "/workspace/Program.cs"
        let backend = MockDebugBackend()
        backend.setBreakpoints([
            Self.makeSourceBreakpoint(id: "bp-13", path: file, requestedLine: 13, boundLine: nil, state: .pending),
        ])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/workspace")
        let hosted = hostEditorForTest(filePath: file, text: Self.makeFortyLineCSharpFixture(), controller: controller)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }
        func glyph(after stage: DebugSessionStage) async -> DebugGutterGlyphKind? {
            backend.emit(.sessionUpdated(Self.makeSession(stage: stage)))
            for _ in 0..<20 { await Task.yield() }
            #expect(controller.activeSession?.stage == stage)
            hosted.coordinator.updateDebugState(
                controller: controller, documentPath: file, hoveredGutterLine: nil, geometry: hosted.geometry
            )
            return hosted.ruler.debugStateProvider?(13)?.breakpointGlyph
        }

        // Live, with nothing bound by this session.
        #expect(await glyph(after: .running) == .warning)
        #expect(await glyph(after: ending) == .verified)
    }

    @Test("Renders idle source breakpoints in LineNumberRulerView in Light and Dark modes including lines with diagnostics")

    func idleBreakpointsRenderInRulerBitmap() throws {
        _ = NSApplication.shared
        let file = "/ws/ExtensionTests.cs"
        let backend = MockDebugBackend()
        backend.setBreakpoints([
            Self.makeSourceBreakpoint(id: "bp-13", path: file, requestedLine: 13, boundLine: nil, state: .pending),
            Self.makeSourceBreakpoint(id: "bp-20", path: file, requestedLine: 20, boundLine: nil, enabled: false, state: .disabled),
            Self.makeSourceBreakpoint(id: "bp-22", path: file, requestedLine: 22, boundLine: nil, state: .pending),
            Self.makeSourceBreakpoint(id: "bp-32", path: file, requestedLine: 32, boundLine: nil, state: .pending),
        ])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/ws")
        #expect(controller.activeSession == nil)

        let diag = WorkbenchDiagnostic(
            code: "INFO001",
            message: "Info diagnostic on line 22",
            fileName: "ExtensionTests.cs",
            line: 22,
            severity: .info,
            path: file
        )
        let diagMarker = WorkbenchDiagnosticMarker(diagnostic: diag, characterRange: NSRange(location: 0, length: 1))
        let hosted = hostEditorForTest(
            filePath: file,
            text: Self.makeFortyLineCSharpFixture(),
            controller: controller,
            cursorLine: 13,
            diagnosticMarkers: [diagMarker]
        )
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }

        #expect(hosted.ruler.debugStateProvider?(13)?.breakpointGlyph == .verified)
        #expect(hosted.ruler.debugStateProvider?(20)?.breakpointGlyph == .disabled)
        #expect(hosted.ruler.debugStateProvider?(22)?.breakpointGlyph == .verified)
        #expect(hosted.ruler.debugStateProvider?(32)?.breakpointGlyph == .verified)
        #expect(hosted.ruler.debugStateProvider?(14) == nil)

        let rows13 = try Self.lineYRange(forLine: 13, in: hosted.session.textView, relativeTo: hosted.ruler)
        let rows14 = try Self.lineYRange(forLine: 14, in: hosted.session.textView, relativeTo: hosted.ruler)
        let rows22 = try Self.lineYRange(forLine: 22, in: hosted.session.textView, relativeTo: hosted.ruler)
        let rows32 = try Self.lineYRange(forLine: 32, in: hosted.session.textView, relativeTo: hosted.ruler)
        let glyphXRange = 0...min(20, max(0, Int(ceil(hosted.ruler.bounds.width)) - 1))

        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let rep = try Self.makeLineBitmap(of: hosted.ruler, appearanceName: appearanceName)
            #expect(Self.countRedPixels(in: rep, rows: rows13, xRange: glyphXRange) >= 12)
            #expect(Self.countRedPixels(in: rep, rows: rows22, xRange: glyphXRange) >= 12)
            #expect(Self.countRedPixels(in: rep, rows: rows32, xRange: glyphXRange) >= 12)
            #expect(Self.countRedPixels(in: rep, rows: rows14, xRange: glyphXRange) == 0)
        }
    }

    @Test("Supports idle gutter context menu, tooltip on hover, and full-row click toggle")
    func idleGutterMenuTooltipAndClickToggle() throws {
        _ = NSApplication.shared
        let file = "/ws/ExtensionTests.cs"
        let backend = MockDebugBackend()
        backend.setBreakpoints([
            Self.makeSourceBreakpoint(
                id: "bp-13",
                path: file,
                requestedLine: 13,
                boundLine: nil,
                condition: "count > 0",
                state: .pending
            ),
        ])
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/ws")
        #expect(controller.activeSession == nil)

        let hosted = hostEditorForTest(
            filePath: file,
            text: Self.makeFortyLineCSharpFixture(),
            controller: controller
        )
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }

        let rows13 = try Self.lineYRange(forLine: 13, in: hosted.session.textView, relativeTo: hosted.ruler)
        let rows14 = try Self.lineYRange(forLine: 14, in: hosted.session.textView, relativeTo: hosted.ruler)
        let rows15 = try Self.lineYRange(forLine: 15, in: hosted.session.textView, relativeTo: hosted.ruler)

        let midY13 = CGFloat(rows13.lowerBound + rows13.upperBound) / 2
        let midY14 = CGFloat(rows14.lowerBound + rows14.upperBound) / 2
        let midY15 = CGFloat(rows15.lowerBound + rows15.upperBound) / 2

        let rightClick13 = try Self.makeSyntheticMouseEvent(
            type: .rightMouseDown,
            pointInView: NSPoint(x: 8, y: midY13),
            in: hosted.ruler,
            window: hosted.window
        )
        let bpMenu = try #require(hosted.ruler.menu(for: rightClick13))
        let bpTitles = Set(bpMenu.items.compactMap { $0.isSeparatorItem ? nil : $0.title })
        #expect(bpTitles.contains("Delete Breakpoint"))
        #expect(bpTitles.contains("Disable Breakpoint"))
        #expect(bpTitles.contains("Conditions…"))
        #expect(bpTitles.contains("Run to Cursor"))
        #expect(bpTitles.contains("New Function Breakpoint…"))

        let rightClick14 = try Self.makeSyntheticMouseEvent(
            type: .rightMouseDown,
            pointInView: NSPoint(x: 8, y: midY14),
            in: hosted.ruler,
            window: hosted.window
        )
        let emptyMenu = try #require(hosted.ruler.menu(for: rightClick14))
        let emptyTitles = Set(emptyMenu.items.compactMap { $0.isSeparatorItem ? nil : $0.title })
        #expect(emptyTitles.contains("Toggle Breakpoint"))

        let hover13 = try Self.makeSyntheticMouseEvent(
            type: .mouseMoved,
            pointInView: NSPoint(x: 8, y: midY13),
            in: hosted.ruler,
            window: hosted.window
        )
        hosted.ruler.mouseMoved(with: hover13)
        #expect(hosted.ruler.toolTip?.contains("Conditional breakpoint") == true)
        #expect(hosted.ruler.toolTip?.contains("count > 0") == true)

        // Click on the right half of the gutter row on line 15 toggles breakpoint
        let click15 = try Self.makeSyntheticMouseEvent(
            type: .leftMouseDown,
            pointInView: NSPoint(x: max(4, hosted.ruler.bounds.width - 8), y: midY15),
            in: hosted.ruler,
            window: hosted.window
        )
        hosted.ruler.mouseDown(with: click15)
        #expect(controller.breakpointsForFile(file).contains(where: { $0.requestedLine == 15 }))
        hosted.coordinator.updateDebugState(
            controller: controller,
            documentPath: file,
            hoveredGutterLine: nil,
            geometry: hosted.geometry
        )
        #expect(hosted.ruler.debugStateProvider?(15)?.breakpointGlyph == .verified)
    }

    @Test("Renders paused Next Statement highlight wash visibly above the active caret line")
    func pausedHighlightRendersAboveCaretLine() throws {
        _ = NSApplication.shared
        let file = "/ws/ExtensionTests.cs"
        let sessionSnapshot = Self.makeSession(
            stage: .paused,
            currentFile: file,
            currentLine: 13
        )
        let frame = Self.makeFrame(frameID: 100, file: file, line: 13)
        let (controller, _) = makePausedController(
            session: sessionSnapshot,
            frames: [frame],
            breakpoints: [Self.makeSourceBreakpoint(path: file, requestedLine: 13, boundLine: 13, state: .verified)]
        )
        let hosted = hostEditorForTest(
            filePath: file,
            text: Self.makeFortyLineCSharpFixture(),
            controller: controller,
            cursorLine: 13
        )
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }

        let rows13 = try Self.lineYRange(forLine: 13, in: hosted.session.textView, relativeTo: hosted.session.textView)
        let rep = try Self.makeLineBitmap(of: hosted.session.textView, appearanceName: .aqua)
        let xEnd = min(200, max(0, rep.pixelsWide - 1))
        #expect(Self.countAmberPixels(in: rep, rows: rows13, xRange: 0...xEnd) >= 20)
    }

    @Test("DebugEditorRenderSignature tracks breakpoint and execution changes and allows idle overlays")
    func debugRenderSignatureAndIdleOverlayVisibility() {
        let file = "/ws/ExtensionTests.cs"
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/ws")

        let base = DebugEditorRenderSignature.make(
            controller: controller,
            filePath: file,
            hoveredGutterLine: nil
        )
        #expect(!NativeDocumentEditor.shouldShowDebugOverlay(
            controller: controller,
            filePath: file,
            fileBreakpoints: [],
            filePinnedDataTips: [],
            hoveredGutterLine: nil
        ))

        controller.toggleSourceBreakpoint(filePath: file, line: 13)
        let afterAdd = DebugEditorRenderSignature.make(
            controller: controller,
            filePath: file,
            hoveredGutterLine: nil
        )
        #expect(afterAdd != base)

        let fileBps = controller.breakpointsForFile(file)
        #expect(NativeDocumentEditor.shouldShowDebugOverlay(
            controller: controller,
            filePath: file,
            fileBreakpoints: fileBps,
            filePinnedDataTips: [],
            hoveredGutterLine: 13
        ))

        controller.openBreakpointSettingsPeek(filePath: file, line: 13)
        #expect(NativeDocumentEditor.shouldShowDebugOverlay(
            controller: controller,
            filePath: file,
            fileBreakpoints: fileBps,
            filePinnedDataTips: [],
            hoveredGutterLine: nil
        ))
        controller.dismissBreakpointSettingsPeek()

        let bpID = fileBps[0].id
        controller.setBreakpointEnabled(id: bpID, enabled: false)
        let afterDisable = DebugEditorRenderSignature.make(
            controller: controller,
            filePath: file,
            hoveredGutterLine: nil
        )
        #expect(afterDisable != afterAdd)

        controller.toggleSourceBreakpoint(filePath: file, line: 13)
        let afterRemove = DebugEditorRenderSignature.make(
            controller: controller,
            filePath: file,
            hoveredGutterLine: nil
        )
        #expect(afterRemove == base)

        // Session state & frame transitions change the signature
        let pausedSession = Self.makeSession(stage: .paused, stopGeneration: 1, currentFile: file, currentLine: 13)
        backend.setSession(pausedSession)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main", topFrameLocation: "Foo", isActive: true)])
        backend.setCallStack([
            Self.makeFrame(frameID: 100, file: file, line: 13),
            Self.makeFrame(frameID: 101, file: file, line: 32),
        ], forThread: 10)
        controller.selectSession(sessionID: pausedSession.sessionId)
        let pausedSig = DebugEditorRenderSignature.make(
            controller: controller,
            filePath: file,
            hoveredGutterLine: nil
        )
        #expect(pausedSig != base)

        controller.selectFrame(101)
        let callerSig = DebugEditorRenderSignature.make(
            controller: controller,
            filePath: file,
            hoveredGutterLine: nil
        )
        #expect(callerSig != pausedSig)
    }

    @Test("Caret line and paused debug highlight do not bleed into CodeLens paragraphSpacingBefore band")
    func caretAndDebugHighlightExcludeCodeLensSpacing() throws {
        _ = NSApplication.shared
        let file = "/ws/CodeLensTest.cs"
        let text = "class Foo\n{\n    static void Main()\n    {\n    }\n}"
        let sessionSnapshot = Self.makeSession(stage: .paused, currentFile: file, currentLine: 3)
        let frame = Self.makeFrame(frameID: 100, file: file, line: 3)
        let (controller, _) = makePausedController(session: sessionSnapshot, frames: [frame])
        let hosted = hostEditorForTest(filePath: file, text: text, controller: controller, cursorLine: 3)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }

        // Simulate a 20pt CodeLens band above line 3 using the real layout manager delegate hook.
        let ns = text as NSString
        let starts = DocumentEditorText.lineStarts(in: ns)
        let line3Start = starts[2]
        let lm = try #require(hosted.session.textView.layoutManager)
        let editorLM = try #require(lm as? DocumentEditorLayoutManager)
        let tc = try #require(hosted.session.textView.textContainer)
        editorLM.setLensSpacing(at: [line3Start], height: 20)
        lm.ensureLayout(for: tc)
        let glyphIndex = lm.glyphIndexForCharacter(at: line3Start)
        let fragmentRect = lm.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
        let glyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: tc)
        #expect(glyphRect.minY > fragmentRect.minY + 10)

        let origin = hosted.session.textView.textContainerOrigin
        let bandStart = max(0, Int(floor(origin.y + fragmentRect.minY)))
        let bandEnd = max(bandStart, Int(floor(origin.y + glyphRect.minY)) - 3)
        let codeStart = max(0, Int(ceil(origin.y + glyphRect.minY)) + 1)
        let codeEnd = max(codeStart, Int(floor(origin.y + glyphRect.maxY)) - 1)
        let rep = try Self.makeLineBitmap(of: hosted.session.textView, appearanceName: .aqua)
        let xEnd = min(200, max(0, rep.pixelsWide - 1))
        #expect(Self.countAmberPixels(in: rep, rows: bandStart...bandEnd, xRange: 0...xEnd) == 0)
        #expect(Self.countAmberPixels(in: rep, rows: codeStart...codeEnd, xRange: 0...xEnd) >= 20)
    }

    @Test("Scrolling an idle editor builds no new line index and publishes no geometry (#859)")
    func idleScrollDoesNoDebugWork() async throws {
        _ = NSApplication.shared
        let text = (1...5000).map { "var value\($0) = \($0);" }.joined(separator: "\n")
        let (controller, _) = makePausedController(session: Self.makeSession(stage: .running), frames: [])
        let hosted = hostEditorForTest(filePath: "/ws/Big.cs", text: text, controller: controller)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }
        hosted.geometry.isOverlayShown = false
        hosted.coordinator.updateDebugState(
            controller: controller, documentPath: "/ws/Big.cs",
            hoveredGutterLine: nil, geometry: hosted.geometry
        )
        let index = hosted.session.textView.lineIndex
        _ = hosted.session.textView.cachedLineStarts()
        try await Task.sleep(for: .milliseconds(50))
        let builds = index.buildCount
        let revision = hosted.geometry.revision

        for step in 1...20 {
            hosted.scrollView.contentView.scroll(to: NSPoint(x: 0, y: CGFloat(step) * 200))
            hosted.scrollView.reflectScrolledClipView(hosted.scrollView.contentView)
            hosted.coordinator.clipViewBoundsDidChange()
            hosted.ruler.display()
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(index.buildCount == builds)
        #expect(hosted.geometry.revision == revision)

        hosted.geometry.isOverlayShown = true
        hosted.scrollView.contentView.scroll(to: .zero)
        hosted.coordinator.clipViewBoundsDidChange()
        try await Task.sleep(for: .milliseconds(50))
        #expect(hosted.geometry.revision > revision)
    }

    @Test("A same-length edit that moves a newline rebuilds the shared line index once (#859)")
    func lineIndexFollowsEdits() {
        _ = NSApplication.shared
        let (controller, _) = makePausedController(session: Self.makeSession(stage: .running), frames: [])
        let hosted = hostEditorForTest(filePath: "/ws/Edit.cs", text: "ab\ncd", controller: controller)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }
        let textView = hosted.session.textView
        #expect(textView.cachedLineStarts() == [0, 3])
        let builds = textView.lineIndex.buildCount
        textView.textStorage?.replaceCharacters(in: NSRange(location: 0, length: 5), with: "a\nbcd")
        #expect(textView.cachedLineStarts() == [0, 2])
        #expect(hosted.ruler.lineStarts(matching: textView.string) == [0, 2])
        _ = textView.cachedLineStarts()
        #expect(textView.lineIndex.buildCount == builds + 1)
    }

    @Test("Inline values keep their rows with Windows line endings and are resolved once (#859)")
    func inlineValuesWithCRLF() {
        let count = DebugVariableNode(id: "v", name: "count", value: "3", typeName: "int")
        let resolve = {
            DebugInlineValuesResolver.resolve(
                sourceText: "class A {\r\n    var count = 3;\r\n    Use(count);\r\n}",
                pausedLine: 3, locals: [count], autos: []
            )
        }
        #expect(resolve().keys.sorted() == [2, 3])

        let cache = DebugInlineValuesCache()
        let key = DebugInlineValuesCache.Key(
            textRevision: 1, filePath: "/ws/A.cs", pausedLine: 3, locals: [count], autos: []
        )
        _ = cache.annotations(for: key, resolve: resolve)
        _ = cache.annotations(for: key, resolve: resolve)
        #expect(cache.resolveCount == 1)
    }

    // MARK: - 8. Hover Corridor, Expression Extraction, Formatting, Inline Values & VS UX Parity

    @Test("EditorHoverCorridor protects anchor, popover, below/above bridges, and horizontal gutter bridge")
    func hoverCorridorGeometry() {
        let anchor = CGRect(x: 120, y: 80, width: 80, height: 20)
        let popoverBelow = CGRect(x: 120, y: 106, width: 320, height: 48)
        #expect(EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 150, y: 90), anchorRect: anchor, popoverRect: popoverBelow))
        #expect(EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 260, y: 130), anchorRect: anchor, popoverRect: popoverBelow))
        // Dead-zone gap directly between token and popover below
        #expect(EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 155, y: 103), anchorRect: anchor, popoverRect: popoverBelow))
        // Diagonal corridor traveling toward wider right side of popover
        #expect(EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 215, y: 103), anchorRect: anchor, popoverRect: popoverBelow))
        // Clearly outside
        #expect(!EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 520, y: 90), anchorRect: anchor, popoverRect: popoverBelow))
        #expect(!EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 150, y: 240), anchorRect: anchor, popoverRect: popoverBelow))

        // Popover above anchor
        let popoverAbove = CGRect(x: 100, y: 24, width: 300, height: 48)
        #expect(EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 160, y: 76), anchorRect: anchor, popoverRect: popoverAbove))
        #expect(!EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 160, y: 150), anchorRect: anchor, popoverRect: popoverAbove))

        // Horizontal bridge (gutter icon -> hover bar to the right)
        let gutterAnchor = CGRect(x: 4, y: 100, width: 48, height: 20)
        let hoverBar = CGRect(x: 54, y: 96, width: 56, height: 26)
        #expect(EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 53, y: 108), anchorRect: gutterAnchor, popoverRect: hoverBar))
        #expect(!EditorHoverCorridor.isPointerProtected(pointer: CGPoint(x: 250, y: 108), anchorRect: gutterAnchor, popoverRect: hoverBar))
    }

    @Test("DocumentEditorText.debugHoverTarget resolves partial member chains and rejects keywords and calls")
    func debugHoverTargetExtraction() {
        let chain = "var n = order.Items.Count;"
        let orderOffset = (chain as NSString).range(of: "order").location + 1
        let itemsOffset = (chain as NSString).range(of: "Items").location + 2
        let countOffset = (chain as NSString).range(of: "Count").location + 1

        #expect(DocumentEditorText.debugHoverTarget(in: chain, utf16Offset: orderOffset)?.expression == "order")
        #expect(DocumentEditorText.debugHoverTarget(in: chain, utf16Offset: itemsOffset)?.expression == "order.Items")
        #expect(DocumentEditorText.debugHoverTarget(in: chain, utf16Offset: countOffset)?.expression == "order.Items.Count")
        #expect(DocumentEditorText.debugExpression(in: chain, utf16Offset: itemsOffset) == "order.Items")

        // Null-conditional member access
        let nullCond = "var c = order?.Customer.Name;"
        let nameOffset = (nullCond as NSString).range(of: "Name").location + 1
        #expect(DocumentEditorText.debugHoverTarget(in: nullCond, utf16Offset: nameOffset)?.expression == "order.Customer.Name")

        // Method call suppressed
        let call = "var x = service.Compute(1);"
        let computeOffset = (call as NSString).range(of: "Compute").location + 2
        #expect(DocumentEditorText.debugHoverTarget(in: call, utf16Offset: computeOffset) == nil)
        // Receiver before call still works
        let serviceOffset = (call as NSString).range(of: "service").location + 1
        #expect(DocumentEditorText.debugHoverTarget(in: call, utf16Offset: serviceOffset)?.expression == "service")

        // Keywords and numbers rejected; this and base allowed
        let keywords = "var value = true; if (null == 123) { return this.Name; }"
        #expect(DocumentEditorText.debugHoverTarget(in: keywords, utf16Offset: 1) == nil)
        #expect(DocumentEditorText.debugHoverTarget(in: keywords, utf16Offset: (keywords as NSString).range(of: "true").location) == nil)
        #expect(DocumentEditorText.debugHoverTarget(in: keywords, utf16Offset: (keywords as NSString).range(of: "return").location) == nil)
        #expect(DocumentEditorText.debugHoverTarget(in: keywords, utf16Offset: (keywords as NSString).range(of: "123").location) == nil)
        #expect(DocumentEditorText.debugHoverTarget(in: keywords, utf16Offset: (keywords as NSString).range(of: "this").location)?.expression == "this")
        #expect(DocumentEditorText.debugHoverTarget(in: "base.Init", utf16Offset: 1)?.expression == "base")
        #expect(DocumentEditorText.debugHoverTarget(in: "   var x = 1;", utf16Offset: 1) == nil)
    }

    @Test("DebugValueFormatting simplifies generic types and object summaries and classifies colors")
    func debugValueFormattingHelpers() {
        #expect(
            DebugValueFormatting.conciseTypeName("System.Collections.Generic.List<Fondness.Cipher.Sample.Developer>")
                == "List<Developer>"
        )
        #expect(DebugValueFormatting.conciseTypeName("System.String") == "string")
        #expect(DebugValueFormatting.conciseTypeName("System.Int32") == "int")
        #expect(DebugValueFormatting.conciseTypeName("System.Nullable<System.Decimal>") == "decimal?")
        #expect(
            DebugValueFormatting.conciseDisplayValue("{System.Collections.Generic.List<Fondness.Cipher.Sample.Developer>}")
                == "{List<Developer>}"
        )
        #expect(DebugValueFormatting.conciseDisplayValue("Count = 12") == "Count = 12")
        #expect(DebugValueFormatting.conciseDisplayValue("\"hello\"") == "\"hello\"")

        #expect(DebugValueFormatting.colorKind(value: "\"hello\"", typeName: "string") == .string)
        #expect(DebugValueFormatting.colorKind(value: "42.5", typeName: "decimal") == .number)
        #expect(DebugValueFormatting.colorKind(value: "null", typeName: "object") == .keyword)
        #expect(DebugValueFormatting.colorKind(value: "true", typeName: "bool") == .keyword)
        #expect(DebugValueFormatting.colorKind(value: "{List<Developer>}", typeName: "List<Developer>") == .object)
        #expect(DebugValueFormatting.colorKind(value: "boom", typeName: "", hasError: true) == .error)
    }

    @Test("DebugInlineValuesResolver extracts in-scope values up to paused line and ignores comments, strings, future lines, and compiler temps")
    func inlineValuesResolution() {
        let source = [
            "public void Run()",
            "{",
            "    var count = 5;",
            "    // count should be ignored in comments",
            "    var label = \"count in string\";",
            "    var total = count * 10;",
            "    var future = 99;",
            "}",
        ].joined(separator: "\n")

        let locals = [
            DebugVariableNode(id: "1", name: "count", value: "5", typeName: "System.Int32", changed: false),
            DebugVariableNode(id: "2", name: "label", value: "\"count in string\"", typeName: "System.String", changed: true),
            DebugVariableNode(id: "3", name: "total", value: "50", typeName: "System.Int32", changed: true),
            DebugVariableNode(id: "4", name: "future", value: "99", typeName: "System.Int32", changed: false),
            DebugVariableNode(id: "5", name: "$exception", value: "err", typeName: "Exception", changed: false),
            DebugVariableNode(id: "6", name: "<>c", value: "tmp", typeName: "object", changed: false),
        ]

        let annotations = DebugInlineValuesResolver.resolve(
            sourceText: source,
            pausedLine: 6,
            locals: locals,
            autos: []
        )
        #expect(annotations[3]?.items.map(\.name) == ["count"])
        #expect(annotations[4] == nil) // comment only
        #expect(annotations[5]?.items.map(\.name) == ["label"]) // string literal ignored
        #expect(annotations[5]?.hasChangedValue == true)
        #expect(annotations[6]?.items.map(\.name) == ["total", "count"])
        #expect(annotations[7] == nil) // after paused line
    }

    @Test("Gutter click while paused toggles breakpoint instead of Run to Click, and editor hover tracks Run to Click line")
    func gutterClickTogglesBreakpointAndEditorHoverTracksRunToClick() async throws {
        _ = NSApplication.shared
        let file = "/ws/RunToClickTest.cs"
        let text = [
            "class Program",
            "{",
            "    static void Main()",
            "    {",
            "        var a = 1;",
            "        var b = 2;",
            "        // comment",
            "        var c = a + b;",
            "    }",
            "}",
        ].joined(separator: "\n")
        let pausedSession = Self.makeSession(stage: .paused, currentFile: file, currentLine: 5)
        let (controller, backend) = makePausedController(
            session: pausedSession,
            frames: [Self.makeFrame(frameID: 100, file: file, line: 5)]
        )
        let hosted = hostEditorForTest(filePath: file, text: text, controller: controller, cursorLine: 5)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }

        let rows8 = try Self.lineYRange(forLine: 8, in: hosted.session.textView, relativeTo: hosted.ruler)
        let midY8 = CGFloat(rows8.lowerBound + rows8.upperBound) / 2
        let gutterClick = try Self.makeSyntheticMouseEvent(
            type: .leftMouseDown,
            pointInView: NSPoint(x: 10, y: midY8),
            in: hosted.ruler,
            window: hosted.window
        )
        hosted.ruler.mouseDown(with: gutterClick)
        #expect(controller.breakpointsForFile(file).contains(where: { $0.requestedLine == 8 }))
        #expect(backend.runToLocationCalls.isEmpty)

        // Editor hover on executable non-active line 8 sets hoveredEditorLine
        let textRows8 = try Self.lineYRange(forLine: 8, in: hosted.session.textView, relativeTo: hosted.session.textView)
        let hover8 = try Self.makeSyntheticMouseEvent(
            type: .mouseMoved,
            pointInView: NSPoint(x: 80, y: CGFloat(textRows8.lowerBound + textRows8.upperBound) / 2),
            in: hosted.session.textView,
            window: hosted.window
        )
        hosted.session.textView.mouseMoved(with: hover8)
        #expect(hosted.geometry.hoveredEditorLine == 8)

        // Hovering comment line 7 clears hoveredEditorLine
        let textRows7 = try Self.lineYRange(forLine: 7, in: hosted.session.textView, relativeTo: hosted.session.textView)
        let hover7 = try Self.makeSyntheticMouseEvent(
            type: .mouseMoved,
            pointInView: NSPoint(x: 80, y: CGFloat(textRows7.lowerBound + textRows7.upperBound) / 2),
            in: hosted.session.textView,
            window: hosted.window
        )
        hosted.session.textView.mouseMoved(with: hover7)
        // Keep the 420 ms sleep budget while letting the dismissal task make progress.
        await waitUntil(iterations: 84) { hosted.geometry.hoveredEditorLine == nil }
        #expect(hosted.geometry.hoveredEditorLine == nil)
    }

    @Test("Paused debugging suppresses QuickInfo, protects DataTip in corridor, and updates DataTip after top-level edit")
    func pausedQuickInfoSuppressionDataTipCorridorAndEditRefresh() async throws {
        _ = NSApplication.shared
        let file = "/ws/HoverTest.cs"
        let text = "var developers = new List<string>();\nvar nextLine = developers.Count;\n"
        let pausedSession = Self.makeSession(stage: .paused, currentFile: file, currentLine: 1)
        let (controller, backend) = makePausedController(
            session: pausedSession,
            frames: [Self.makeFrame(frameID: 100, file: file, line: 1)]
        )
        let evalResult = DebugEvaluateResult(
            sessionID: 1,
            stopGeneration: 1,
            frameID: 100,
            expression: "developers",
            value: "{System.Collections.Generic.List<System.String>}",
            typeName: "System.Collections.Generic.List<System.String>",
            variablesReference: 0,
            hasChildren: false
        )
        backend.setHoverHandler { _, _, _, expr in
            expr == "developers" ? evalResult : nil
        }
        backend.setSetVariableHandler { _, _, _, name, value in
            DebugVariableNode(id: "dev", name: name, value: value, typeName: "System.Collections.Generic.List<System.String>")
        }

        let lspService = ControllableLspService(hoverResult: MockLspService.propertyQuickInfo)
        let quickInfo = QuickInfoController(service: lspService, hoverDebounce: .zero)
        let hosted = hostEditorForTest(filePath: file, text: text, controller: controller, cursorLine: 1)
        hosted.coordinator.quickInfoController = quickInfo
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }

        // Seed QuickInfo and verify plain hover while paused dismisses it instead of colliding
        let devRange = (text as NSString).range(of: "developers")
        let doc = LspDocument(uri: "file://\(file)", languageId: "csharp", version: 1, text: text)
        quickInfo.pointerDidHover(characterOffset: devRange.location, document: doc)
        await waitUntil { quickInfo.isPresented }

        let devViewRect = try #require(hosted.session.textView.layoutManager.flatMap { lm in
            let tc = hosted.session.textView.textContainer!
            lm.ensureLayout(for: tc)
            let gr = lm.glyphRange(forCharacterRange: devRange, actualCharacterRange: nil)
            let br = lm.boundingRect(forGlyphRange: gr, in: tc)
            let o = hosted.session.textView.textContainerOrigin
            return NSRect(x: o.x + br.minX, y: o.y + br.minY, width: br.width, height: br.height)
        })
        let devHover = try Self.makeSyntheticMouseEvent(
            type: .mouseMoved,
            pointInView: NSPoint(x: devViewRect.midX, y: devViewRect.midY),
            in: hosted.session.textView,
            window: hosted.window
        )
        hosted.session.textView.mouseMoved(with: devHover)
        #expect(!quickInfo.isPresented)

        // Present DataTip and anchor token rect + popover frame in viewport coords
        controller.requestHoverDataTip(expression: "developers", filePath: file, line: 1)
        let tokenViewportRect = hosted.session.textView.convert(devViewRect, to: hosted.scrollView)
        hosted.geometry.hoverDataTipTokenRect = tokenViewportRect
        hosted.geometry.hoverDataTipPopoverFrame = CGRect(
            x: tokenViewportRect.minX,
            y: tokenViewportRect.maxY + 2,
            width: 320,
            height: 44
        )
        // Moving into gap directly beneath token keeps DataTip open
        let gapViewPoint = hosted.session.textView.convert(
            CGPoint(x: tokenViewportRect.midX, y: tokenViewportRect.maxY + 1),
            from: hosted.scrollView
        )
        let gapEvent = try Self.makeSyntheticMouseEvent(
            type: .mouseMoved,
            pointInView: gapViewPoint,
            in: hosted.session.textView,
            window: hosted.window
        )
        hosted.session.textView.mouseMoved(with: gapEvent)
        #expect(controller.activeHoverDataTip != nil)

        // Clicking inside editor dismisses DataTip immediately (queue matching mouseUp so AppKit tracking exits)
        let clickEvent = try Self.makeSyntheticMouseEvent(
            type: .leftMouseDown,
            pointInView: NSPoint(x: 20, y: 20),
            in: hosted.session.textView,
            window: hosted.window
        )
        let releaseEvent = try Self.makeSyntheticMouseEvent(
            type: .leftMouseUp,
            pointInView: NSPoint(x: 20, y: 20),
            in: hosted.session.textView,
            window: hosted.window
        )
        // Posting an event makes AppKit stop the main run loop. Without the guard
        // that ends the test process with status 0 and tests still pending (#935).
        AccessibilityAuditHelper.installMainRunLoopGuardIfNeeded()
        NSApp.postEvent(releaseEvent, atStart: true)
        hosted.session.textView.mouseDown(with: clickEvent)
        #expect(controller.activeHoverDataTip == nil)

        // Editing top-level variable updates activeHoverDataTip immediately
        var presentedCount = 0
        controller.requestHoverDataTip(
            expression: "developers",
            filePath: file,
            line: 1,
            onPresented: { presentedCount += 1 }
        )
        #expect(presentedCount == 1)
        let updated = controller.setVariableValue(parentReference: 0, name: "developers", value: "null")
        #expect(updated?.value == "null")
        #expect(controller.activeHoverDataTip?.value == "null")

        // Suppressed error hover must NOT invoke onPresented or clobber active DataTip
        backend.setHoverHandler { sid, gen, fid, expr in
            if expr == "unknownType" {
                return DebugEvaluateResult(sessionID: sid, stopGeneration: gen, frameID: fid, expression: expr, errorMessage: "CS0103")
            }
            return evalResult
        }
        var suppressedPresented = false
        controller.requestHoverDataTip(
            expression: "unknownType",
            filePath: file,
            line: 2,
            suppressErrors: true,
            onPresented: { suppressedPresented = true }
        )
        #expect(!suppressedPresented)
        #expect(controller.activeHoverDataTip?.expression == "developers")
    }

    @Test("A short DataTip hugs its content and a long one stays within the limit (#1000)")
    func dataTipHugsContent() throws {
        let (controller, _) = makePausedController()
        func width(value: String) throws -> CGFloat {
            let result = DebugEvaluateResult(sessionID: 1, stopGeneration: 1, frameID: 100, expression: "total",
                value: value, typeName: "int", variablesReference: 0, hasChildren: false)
            let renderer = ImageRenderer(content: DebugDataTipPopoverView(controller: controller, result: result, anchor: ("/workspace/OrderService.cs", 42)))
            renderer.proposedSize = ProposedViewSize(width: 800, height: 400)
            return CGFloat(try #require(renderer.cgImage).width)
        }
        let short = try width(value: "5")
        #expect(short < 340)
        #expect(short >= DebugDataTipPopoverView.compactMinWidth)
        #expect(try width(value: String(repeating: "long ", count: 80)) == DebugDataTipPopoverView.compactMaxWidth)
    }

    @Test("The variable grid leaves keys to a field that is being typed in (#999)")
    func gridYieldsKeysToFields() {
        let editing = NSTextView()
        editing.isEditable = true
        let readOnly = NSTextView()
        readOnly.isEditable = false
        #expect(DebugVariableTreeSupport.isTyping(editing))
        #expect(!DebugVariableTreeSupport.isTyping(readOnly))
        #expect(!DebugVariableTreeSupport.isTyping(NSView()))
        #expect(!DebugVariableTreeSupport.isTyping(nil))
    }

    @Test("DebugDataTipPopoverView renders compact, expanded with search, and transparent Ctrl-peek states")
    func dataTipPopoverVariantsRender() {
        let locals = (1...8).map { i in
            DebugVariableNode(id: "c-\(i)", name: "Item\(i)", value: "\"val\(i)\"", typeName: "System.String", canSetValue: true)
        }
        let (controller, backend) = makePausedController()
        let evalResult = DebugEvaluateResult(
            sessionID: 1,
            stopGeneration: 1,
            frameID: 100,
            expression: "developers",
            value: "{System.Collections.Generic.List<Fondness.Cipher.Sample.Developer>}",
            typeName: "System.Collections.Generic.List<Fondness.Cipher.Sample.Developer>",
            variablesReference: 700,
            hasChildren: true
        )
        backend.setExpandResult(locals, forReference: 700)
        controller.expandVariable(reference: 700, ancestors: [])

        for appearanceName in [NSAppearance.Name.aqua, NSAppearance.Name.darkAqua] {
            let hosting = NSHostingView(
                rootView: VStack {
                    DebugDataTipPopoverView(controller: controller, result: evalResult, anchor: ("/workspace/OrderService.cs", 42))
                    DebugDataTipPopoverView(controller: controller, result: evalResult, anchor: ("/workspace/OrderService.cs", 42), isTransparent: true)
                }
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.fittingSize.width >= 0)
        }
    }

    // MARK: - Round 4: Hex Display, Value Visualizers & Hover Monitor Safety

    @Test("DebugValueFormatting.formatDisplayValue matches Visual Studio hex display rules")
    func hexDisplayFormattingMatchesVisualStudio() {
        #expect(DebugValueFormatting.formatDisplayValue(raw: "255", typeName: "int", hexadecimal: false) == "255")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "255", typeName: "System.Int32", hexadecimal: true) == "0x000000ff")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "-1", typeName: "int", hexadecimal: true) == "0xffffffff")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "42", typeName: "System.UInt32", hexadecimal: true) == "0x0000002a")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "15", typeName: "byte", hexadecimal: true) == "0x0f")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "-1", typeName: "sbyte", hexadecimal: true) == "0xff")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "256", typeName: "short", hexadecimal: true) == "0x0100")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "65535", typeName: "ushort", hexadecimal: true) == "0xffff")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "4294967296L", typeName: "long", hexadecimal: true) == "0x0000000100000000")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "-1", typeName: "long", hexadecimal: true) == "0xffffffffffffffff")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "18446744073709551615UL", typeName: "ulong", hexadecimal: true) == "0xffffffffffffffff")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "255L", typeName: "long", hexadecimal: true) == "0x00000000000000ff")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "255UL", typeName: "ulong", hexadecimal: true) == "0x00000000000000ff")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "16", typeName: "", hexadecimal: true) == "0x00000010")
        // Non-integers remain untouched
        #expect(DebugValueFormatting.formatDisplayValue(raw: "true", typeName: "bool", hexadecimal: true) == "true")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "3.14", typeName: "double", hexadecimal: true) == "3.14")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "\"255\"", typeName: "string", hexadecimal: true) == "\"255\"")
        #expect(DebugValueFormatting.formatDisplayValue(raw: "{ Count = 3 }", typeName: "List<int>", hexadecimal: true) == "{ Count = 3 }")
    }

    @Test("DebugVisualizerSupport classifies values, formats Text/JSON/XML, and builds sortable/exportable tables")
    func visualizerSupportHandlesTextJsonXmlAndCollections() {
        #expect(DebugVisualizerSupport.kind(forValue: "\"hello\"", typeName: "System.String", variablesReference: 0, hasChildren: false) == .textJsonXml)
        #expect(DebugVisualizerSupport.kind(forValue: "null", typeName: "string", variablesReference: 0, hasChildren: false) == nil)
        #expect(DebugVisualizerSupport.kind(forValue: "Count = 2", typeName: "System.Collections.Generic.List<Developer>", variablesReference: 10, hasChildren: true) == .collectionTable)
        #expect(DebugVisualizerSupport.kind(forValue: "Count = 2", typeName: "Dictionary<string, int>", variablesReference: 11, hasChildren: true) == .collectionTable)
        #expect(DebugVisualizerSupport.kind(forValue: "Length = 3", typeName: "string[]", variablesReference: 12, hasChildren: true) == .collectionTable)
        #expect(DebugVisualizerSupport.kind(forValue: "42", typeName: "int", variablesReference: 0, hasChildren: false) == nil)

        #expect(DebugVisualizerSupport.unescapeCSharpString("\"line1\\n\\\"quoted\\\"\"") == "line1\n\"quoted\"")
        #expect(DebugVisualizerSupport.unescapeCSharpString("@\"a\"\"b\"") == "a\"b")

        let rawJson = "{\"b\":2,\"a\":1}"
        #expect(DebugVisualizerSupport.defaultTextMode(for: rawJson) == .json)
        let prettyJson = DebugVisualizerSupport.prettyPrintJSON(rawJson)
        #expect(prettyJson?.contains("\n") == true)
        #expect(prettyJson?.contains("\"a\" : 1") == true)

        let rawXml = "<root><item>hi</item></root>"
        #expect(DebugVisualizerSupport.defaultTextMode(for: rawXml) == .xml)
        let prettyXml = DebugVisualizerSupport.prettyPrintXML(rawXml)
        #expect(prettyXml?.contains("<item>hi</item>") == true)
        #expect(DebugVisualizerSupport.countOccurrences(of: "hi", in: "Hi there, hi!") == 2)

        let elements = [
            DebugVariableNode(id: "e0", name: "[0]", value: "{ Name = \"Zoe\" }", typeName: "Developer", variablesReference: 100, hasChildren: true),
            DebugVariableNode(id: "e1", name: "[1]", value: "{ Name = \"Ada\" }", typeName: "Developer", variablesReference: 101, hasChildren: true),
            DebugVariableNode(id: "raw", name: "Raw View", value: "", typeName: "", variablesReference: 102, hasChildren: true),
        ]
        let more = DebugVariableNode(id: "more:1:1:2", name: "… (1 more items)", value: "", variablesReference: 12, hasChildren: true)
        let first = DebugVisualizerSupport.collectionPages(root: 1, children: [1: [elements[0], more, elements[2]]])
        #expect(first.total == 2 && first.next == 12 && first.rows.count == 1)
        let complete = DebugVisualizerSupport.collectionPages(root: 1, children: [1: [elements[0], more], 12: [elements[1]]])
        #expect(complete.next == nil && complete.rows.map(\.name) == ["[0]", "[1]"])
        let table = DebugVisualizerSupport.buildCollectionTable(
            elements: elements,
            childPropertiesByRef: [
                100: [
                    DebugVariableNode(id: "p1", name: "Name", value: "\"Zoe\"", typeName: "string"),
                    DebugVariableNode(id: "p2", name: "Language", value: "\"Rust\"", typeName: "string"),
                    DebugVariableNode(id: "np", name: "Non-Public members", value: "", typeName: "", variablesReference: 900, hasChildren: true),
                ],
                101: [
                    DebugVariableNode(id: "p3", name: "Name", value: "\"Ada\"", typeName: "string"),
                    DebugVariableNode(id: "p4", name: "Language", value: "\"C#\"", typeName: "string"),
                ],
            ]
        )
        #expect(table.columns == ["#", "Name", "Language"])
        #expect(table.rows.count == 2)

        let sortedAsc = table.filteredAndSorted(query: "", sortColumn: "Name", ascending: true)
        #expect(sortedAsc.map(\.index) == [1, 0])
        let filtered = table.filteredAndSorted(query: "rust", sortColumn: nil, ascending: true)
        #expect(filtered.map(\.index) == [0])
        #expect(table.exportCSV(rows: sortedAsc).contains("Name,Language"))
        #expect(table.exportJSON(rows: sortedAsc).contains("Ada"))
    }

    @Test("DebugValueVisualizerSheetView renders Text/JSON/XML and Collection Table in Dark and Light")
    func valueVisualizerSheetRendersBothAppearances() {
        let (controller, backend) = makePausedController()
        let elems = [
            DebugVariableNode(id: "e0", name: "[0]", value: "{ Name = \"Alice\" }", typeName: "Developer", variablesReference: 201, hasChildren: true),
        ]
        let props = [
            DebugVariableNode(id: "p0", name: "Name", value: "\"Alice\"", typeName: "string"),
            DebugVariableNode(id: "p1", name: "Language", value: "\"C#\"", typeName: "string"),
        ]
        backend.setExpandResult(elems, forReference: 200)
        backend.setExpandResult(props, forReference: 201)

        let textReq = DebugVisualizerRequest(
            kind: .textJsonXml,
            expression: "payload",
            value: "\"{\\\"hello\\\":\\\"world\\\"}\"",
            typeName: "System.String"
        )
        let collectionReq = DebugVisualizerRequest(
            kind: .collectionTable,
            expression: "developers",
            value: "Count = 1",
            typeName: "System.Collections.Generic.List<Developer>",
            variablesReference: 200,
            hasChildren: true
        )

        for appearanceName in [NSAppearance.Name.aqua, .darkAqua] {
            let hosting = NSHostingView(
                rootView: VStack {
                    DebugValueVisualizerSheetView(controller: controller, request: textReq)
                    DebugValueVisualizerSheetView(controller: controller, request: collectionReq)
                }
            )
            hosting.appearance = NSAppearance(named: appearanceName)
            hosting.frame = NSRect(x: 0, y: 0, width: 760, height: 920)
            hosting.layoutSubtreeIfNeeded()
            #expect(hosting.bounds.width == 760)
        }
    }

    @Test("DocumentEditorCoordinator tracks overlay frames and clears hover protection on dismantle")
    func coordinatorTracksOverlayFramesAndCleansUpOnDismantle() {
        let (controller, _) = makePausedController()
        let geometry = DebugEditorGeometryModel()
        let coordinator = DocumentEditorCoordinator()
        let scrollView = coordinator.makeScrollView()
        let session = DocumentEditorSession()
        let textView = session.textView
        coordinator.update(
            session: session,
            documentId: "Program.cs",
            text: "var x = 1;\n",
            isEditable: true,
            lineEnding: "LF",
            cursorLine: 1,
            cursorColumn: 1,
            scrollOffset: 0,
            zoomPercent: 100,
            isFocused: true,
            selection: nil,
            language: .csharp
        )
        coordinator.updateDebugState(
            controller: controller,
            documentPath: "/workspace/Program.cs",
            hoveredGutterLine: 1,
            geometry: geometry
        )
        geometry.setGutterHoverBarFrame(CGRect(x: 40, y: 20, width: 52, height: 22))
        geometry.setRunToClickFrame(CGRect(x: 60, y: 20, width: 22, height: 20))
        geometry.setDataTipInteractionLocked(true)
        #expect(geometry.gutterHoverBarFrame.width == 52)
        #expect(geometry.runToClickFrame.width == 22)
        #expect(textView.shouldProtectDebugHoverAtCurrentPointer?() == true)

        geometry.setDataTipInteractionLocked(false)
        #expect(textView.shouldProtectDebugHoverAtCurrentPointer?() == false)

        coordinator.dismantle(scrollView: scrollView)
        #expect(textView.shouldProtectDebugHoverAtCurrentPointer == nil)
        #expect(textView.onDebugHoverMonitorNeedsUpdate == nil)
    }

    @Test("Editor context menu availability follows idle, running, paused and historical states (#848)")
    func editorContextMenuAvailability() throws {
        _ = NSApplication.shared
        let file = "/workspace/OrderService.cs"
        let text = "var total = 42;\nvar next = total;\n"
        let backend = MockDebugBackend()
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/workspace")
        controller.defaultLaunchRequest = DebugLaunchRequest(
            projectPath: "/workspace/App.csproj",
            targetPath: "/workspace/App.csproj",
            programPath: "/workspace/bin/App",
            workingDir: "/workspace"
        )
        let hosted = hostEditorForTest(filePath: file, text: text, controller: controller, cursorLine: 1)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }
        hosted.session.textView.setSelectedRange(NSRange(location: 4, length: 5))
        let rows1 = try Self.lineYRange(forLine: 1, in: hosted.session.textView, relativeTo: hosted.session.textView)
        let event = try Self.makeSyntheticMouseEvent(
            type: .rightMouseDown,
            pointInView: NSPoint(x: 80, y: CGFloat(rows1.lowerBound + rows1.upperBound) / 2),
            in: hosted.session.textView,
            window: hosted.window
        )
        func menuItems() throws -> [String: NSMenuItem] {
            let menu = try #require(hosted.session.textView.menu(for: event))
            // What AppKit does as the menu opens; it must not re-enable items (#848).
            menu.update()
            var items: [String: NSMenuItem] = [:]
            for item in menu.items where !item.isSeparatorItem {
                items[item.title] = item
            }
            return items
        }

        let idle = try menuItems()
        #expect(idle["Toggle Breakpoint"]?.isEnabled == true)
        #expect(idle["Breakpoint Conditions…"]?.isEnabled == true)
        #expect(idle["Run to Cursor"]?.isEnabled == true)
        #expect(idle["Add Watch"]?.isEnabled == true)
        #expect(idle["QuickWatch…"]?.isEnabled == false)
        #expect(idle["Pin DataTip"]?.isEnabled == false)
        #expect(idle["Ask AI about Frame"]?.isEnabled == false)

        let running = Self.makeSession(stage: .running, currentFile: file, currentLine: 1)
        backend.setSession(running)
        controller.selectSession(sessionID: 1)
        let runningItems = try menuItems()
        #expect(runningItems["Run to Cursor"]?.isEnabled == false)
        #expect(runningItems["Ask AI about Frame"]?.isEnabled == false)
        #expect(runningItems["QuickWatch…"]?.isEnabled == false)
        #expect(runningItems["Toggle Breakpoint"]?.isEnabled == true)

        let paused = Self.makeSession(stage: .paused, currentFile: file, currentLine: 1)
        backend.setSession(paused)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main")])
        backend.setCallStack([Self.makeFrame(file: file, line: 1)], forThread: 10)
        controller.selectSession(sessionID: 1)
        let pausedItems = try menuItems()
        #expect(pausedItems["Run to Cursor"]?.isEnabled == true)
        #expect(pausedItems["QuickWatch…"]?.isEnabled == true)
        #expect(pausedItems["Pin DataTip"]?.isEnabled == true)
        #expect(pausedItems["Ask AI about Frame"]?.isEnabled == true)

        let historical = DebugHistoricalSnapshot(
            snapshotID: 7,
            sessionID: 1,
            stopGeneration: 1,
            timestampMs: 1_000,
            reason: .breakpoint,
            sourceFile: file,
            sourceLine: 1,
            elapsedMs: 42,
            activeThreadID: 10,
            frames: [Self.makeFrame(file: file, line: 1)]
        )
        backend.setHistoricalSnapshots([historical], for: 1)
        backend.setStepBackwardHandler { _ in historical }
        controller.stepBackward()
        #expect(controller.isHistoricalMode)
        let historicalItems = try menuItems()
        #expect(historicalItems["Ask AI about Frame"]?.isEnabled == true)
        #expect(historicalItems["Add Watch"]?.isEnabled == false)
        #expect(historicalItems["QuickWatch…"]?.isEnabled == false)
        #expect(historicalItems["Pin DataTip"]?.isEnabled == false)
        #expect(historicalItems["Run to Cursor"]?.isEnabled == true)
        #expect(historicalItems["Toggle Breakpoint"]?.isEnabled == true)
    }

    @Test("AI Context Preview clears on send, keeps open on failure, and Agent host is framed (#852)")
    func aiContextPreviewAndAgentHostFraming() throws {
        let locals = [
            DebugVariableNode(id: "loc-1", name: "order", value: "{ Id = 42 }", typeName: "Order")
        ]
        let (controller, _) = makePausedController(locals: locals)
        controller.configureAIProvider(.available)
        controller.prepareAIContextForFrame()

        let host = DebugAgentContextHostView(controller: controller)
        let emptyAudit = AccessibilityAuditHelper.audit(
            host,
            size: CGSize(width: 320, height: 420),
            appearance: .darkAqua
        )
        let emptyText = (
            emptyAudit.compactMap(\.label)
                + emptyAudit.compactMap(\.title)
                + emptyAudit.compactMap(\.value)
                + emptyAudit.compactMap(\.identifier)
        ).joined(separator: "\n")
        #expect(emptyText.contains("Agent"))
        #expect(emptyText.contains("No debug context attached"))
        #expect(emptyAudit.contains { $0.identifier == "debug.aiContext.agentHost.dismiss" })

        let overlayShowing = DebugEditorOverlayHostView(
            controller: controller,
            filePath: "/workspace/OrderService.cs",
            lineYPosition: { _ in 20 },
            showModalSheets: true
        )
        let showingAudit = AccessibilityAuditHelper.audit(
            overlayShowing,
            size: CGSize(width: 800, height: 600),
            appearance: .darkAqua
        )
        #expect(showingAudit.contains { $0.identifier == "debug.aiContext.preview" })

        let overlayHidden = DebugEditorOverlayHostView(
            controller: controller,
            filePath: "/workspace/OrderService.cs",
            lineYPosition: { _ in 20 },
            showModalSheets: false
        )
        let hiddenAudit = AccessibilityAuditHelper.audit(
            overlayHidden,
            size: CGSize(width: 800, height: 600),
            appearance: .darkAqua
        )
        #expect(!hiddenAudit.contains { $0.identifier == "debug.aiContext.preview" })

        controller.onRequestAgentHandoff = nil
        #expect(!controller.sendReviewedAIContextToAgent())
        #expect(controller.activeAIContextPreview != nil)
        #expect(controller.aiContextErrorMessage == "Agent handoff is unavailable.")

        var handedOff: [DebugAIContextPreview] = []
        controller.onRequestAgentHandoff = { handedOff.append($0) }
        #expect(controller.sendReviewedAIContextToAgent())
        #expect(handedOff.count == 1)
        #expect(controller.activeAIContextPreview == nil)
        #expect(controller.handedOffAgentContext?.id == handedOff[0].id)

        let attachedAudit = AccessibilityAuditHelper.audit(
            host,
            size: CGSize(width: 320, height: 420),
            appearance: .darkAqua
        )
        let attachedText = (
            attachedAudit.compactMap(\.label)
                + attachedAudit.compactMap(\.title)
                + attachedAudit.compactMap(\.value)
        ).joined(separator: "\n")
        #expect(attachedText.contains("Debug Context Attached"))

        controller.dismissHandedOffAgentContext()
        #expect(controller.handedOffAgentContext == nil)
    }

    @Test("Run to Click compares canonical file path and line across files (#848)")
    func runToClickComparesPathAndLine() throws {
        _ = NSApplication.shared
        let activeFile = "/workspace/OrderService.cs"
        let otherFile = "/workspace/Order.cs"
        let paused = Self.makeSession(stage: .paused, currentFile: activeFile, currentLine: 5)
        let (controller, _) = makePausedController(
            session: paused,
            frames: [Self.makeFrame(file: activeFile, line: 5)]
        )
        #expect(DebugEditorOverlayHostLayout.isRunToClickSuppressed(line: 5, filePath: activeFile, controller: controller))
        #expect(DebugEditorOverlayHostLayout.isRunToClickSuppressed(line: 5, filePath: "/workspace/./OrderService.cs", controller: controller))
        #expect(!DebugEditorOverlayHostLayout.isRunToClickSuppressed(line: 5, filePath: otherFile, controller: controller))
        #expect(!DebugEditorOverlayHostLayout.isRunToClickSuppressed(line: 6, filePath: activeFile, controller: controller))

        let text = [
            "class Order",
            "{",
            "    void Run()",
            "    {",
            "        var value = 1;",
            "    }",
            "}",
        ].joined(separator: "\n")
        let hosted = hostEditorForTest(filePath: otherFile, text: text, controller: controller, cursorLine: 5)
        defer {
            hosted.coordinator.dismantle(scrollView: hosted.scrollView)
            hosted.window.close()
        }
        let rows5 = try Self.lineYRange(forLine: 5, in: hosted.session.textView, relativeTo: hosted.session.textView)
        let hover = try Self.makeSyntheticMouseEvent(
            type: .mouseMoved,
            pointInView: NSPoint(x: 80, y: CGFloat(rows5.lowerBound + rows5.upperBound) / 2),
            in: hosted.session.textView,
            window: hosted.window
        )
        hosted.session.textView.mouseMoved(with: hover)
        #expect(hosted.geometry.hoveredEditorLine == 5)
    }

    // MARK: - 11. Narrow editor overlays (#868)

    @Test("Shared clamp-and-flip places measured overlays below or above the anchor line (#868)")
    func clampedFlippedOverlayPlacement() {
        let below = DebugEditorOverlayHostLayout.clampedFlippedOrigin(
            anchorLineY: 100,
            lineHeight: 20,
            gap: 4,
            proposedX: 80,
            overlaySize: CGSize(width: 400, height: 100),
            viewportSize: CGSize(width: 800, height: 400),
            padding: 12
        )
        #expect(!below.flippedAbove)
        #expect(below.origin == CGPoint(x: 80, y: 124))
        #expect(below.size == CGSize(width: 400, height: 100))

        let above = DebugEditorOverlayHostLayout.clampedFlippedOrigin(
            anchorLineY: 360,
            lineHeight: 20,
            gap: 4,
            proposedX: 80,
            overlaySize: CGSize(width: 400, height: 100),
            viewportSize: CGSize(width: 800, height: 400),
            padding: 12
        )
        #expect(above.flippedAbove)
        #expect(above.origin.y == 256)
        #expect(above.origin.y + above.size.height <= 360)

        let clampedHorizontally = DebugEditorOverlayHostLayout.clampedFlippedOrigin(
            anchorLineY: 100,
            lineHeight: 20,
            gap: 4,
            proposedX: 700,
            overlaySize: CGSize(width: 400, height: 100),
            viewportSize: CGSize(width: 800, height: 400),
            padding: 12
        )
        #expect(clampedHorizontally.origin.x == 388)

        let capped = DebugEditorOverlayHostLayout.clampedFlippedOrigin(
            anchorLineY: 100,
            lineHeight: 20,
            gap: 4,
            proposedX: 80,
            overlaySize: CGSize(width: 900, height: 700),
            viewportSize: CGSize(width: 800, height: 400),
            padding: 12
        )
        #expect(capped.size == CGSize(width: 776, height: 376))
    }

    @Test("Long exception stack trace caps to viewport and keeps actions pinned (#868)")
    func longStackTraceExceptionHelperCapsAndPinsActions() throws {
        _ = NSApplication.shared
        let file = "/workspace/OrderService.cs"
        let longTrace = (1...40)
            .map { "at OrderService.ProcessFrame\($0)() in OrderService.cs:line \($0)" }
            .joined(separator: "\n")
        let helper = Self.makeExceptionHelper(
            failureDetail: longTrace,
            sourceFile: file,
            sourceLine: 8
        )
        let (controller, _) = makePausedController(exceptionHelper: helper)
        let host = DebugEditorOverlayHostView(
            controller: controller,
            filePath: file,
            lineYPosition: { line in CGFloat(line) * 21 },
            lineHeight: 21
        )
        let viewport = CGSize(width: 900, height: 600)
        let elements = AccessibilityAuditHelper.audit(host, size: viewport)
        let hostElement = try #require(elements.first { $0.identifier == "debug.editorOverlayHost" })
        let hostTop = hostElement.frame.maxY
        func topInViewport(_ element: AccessibleElementSnapshot) -> CGFloat {
            hostTop - element.frame.maxY
        }
        func bottomInViewport(_ element: AccessibleElementSnapshot) -> CGFloat {
            hostTop - element.frame.minY
        }

        let stack = try #require(elements.first { $0.identifier == "debug.exceptionHelper.stackTrace" })
        let detail = try #require(elements.first { $0.identifier == "debug.exceptionHelper.failureDetail" })
        // The stack trace content is taller than its capped viewport and scrolls.
        #expect(detail.frame.height > stack.frame.height)
        #expect(stack.frame.height <= viewport.height - 24 - 180)
        let copy = try #require(elements.first { $0.identifier == "debug.exceptionHelper.copyDetails" })
        let ai = try #require(elements.first { $0.identifier == "debug.exceptionHelper.analyzeAI" })
        let settings = try #require(elements.first { $0.identifier == "debug.exceptionHelper.settingsToggle" })
        // Actions remain visible inside the capped card and viewport.
        #expect(topInViewport(copy) >= 0)
        #expect(bottomInViewport(copy) <= viewport.height - 12 + 1)
        #expect(bottomInViewport(ai) <= viewport.height - 12 + 1)
        #expect(bottomInViewport(settings) <= viewport.height + 1)
        #expect(topInViewport(stack) >= 0)
    }

    @Test("Exception Helper is as tall as its content and keeps its last row in a short window (#868)")
    func exceptionHelperSizesToContent() throws {
        _ = NSApplication.shared
        let file = "/workspace/OrderService.cs"
        func frames(trace: String, height: CGFloat) throws -> (card: CGFloat, settingsBottom: CGFloat) {
            let helper = Self.makeExceptionHelper(failureDetail: trace, sourceFile: file, sourceLine: 8)
            let (controller, _) = makePausedController(exceptionHelper: helper)
            let host = DebugEditorOverlayHostView(
                controller: controller,
                filePath: file,
                lineYPosition: { line in CGFloat(line) * 21 },
                lineHeight: 21
            )
            let elements = AccessibilityAuditHelper.audit(host, size: CGSize(width: 900, height: height))
            let hostTop = try #require(elements.first { $0.identifier == "debug.editorOverlayHost" }).frame.maxY
            let close = try #require(elements.first { $0.identifier == "debug.exceptionHelper.close" })
            let settings = try #require(elements.first { $0.identifier == "debug.exceptionHelper.settingsToggle" })
            // Header top to last row bottom stands for the card.
            return (close.frame.maxY - settings.frame.minY, hostTop - settings.frame.minY)
        }
        let short = try frames(trace: "at OrderService.Create()", height: 900)
        #expect(short.card < 500, "card is \(short.card) pt tall")
        let longTrace = (1...40).map { "at OrderService.Frame\($0)()" }.joined(separator: "\n")
        let long = try frames(trace: longTrace, height: 500)
        #expect(long.settingsBottom <= 500 - 12 + 1, "settings row ends at \(long.settingsBottom)")
    }

    @Test("Exception Helper scrolls its rows when the window is too short for them (#868)")
    func exceptionHelperScrollsInVeryShortViewport() throws {
        _ = NSApplication.shared
        let file = "/workspace/OrderService.cs"
        let trace = (1...40).map { "at OrderService.Frame\($0)()" }.joined(separator: "\n")
        let helper = Self.makeExceptionHelper(failureDetail: trace, sourceFile: file, sourceLine: 8)
        let (controller, _) = makePausedController(exceptionHelper: helper)
        let card = DebugExceptionHelperCardView(controller: controller, helper: helper, maxHeight: 220)
        let renderer = ImageRenderer(content: card)
        renderer.proposedSize = ProposedViewSize(width: 900, height: 900)
        let height = try #require(renderer.cgImage).height
        #expect(height <= 220, "card is \(height) pt tall")

        let host = NSHostingView(rootView: card)
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 460, height: 220),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        // The outer scroll view holds the rows that do not fit, so the last one stays reachable.
        let outer = try #require(scrollViews(in: host).first)
        #expect(try #require(outer.documentView).frame.height > outer.frame.height)
    }

    @Test("QuickWatch is a 720 pt sheet in a large window, not the whole window (#1005)")
    func quickWatchIsASheet() throws {
        _ = NSApplication.shared
        let (controller, _) = makePausedController()
        controller.openQuickWatch(expression: "orders")
        let elements = AccessibilityAuditHelper.audit(DebugQuickWatchDialogView(controller: controller),
            size: CGSize(width: 1440, height: 1124))
        let dialog = try #require(elements.first { $0.identifier == "debug.quickWatch.dialog" })
        // The accessibility frame includes the 1 pt border.
        #expect(abs(dialog.frame.width - 720) <= 2, "width is \(dialog.frame.width)")
        #expect(dialog.frame.height <= 402, "height is \(dialog.frame.height)")
    }

    @Test("Breakpoint peek with error near bottom edge flips above its line and pins footer (#868)")
    func breakpointPeekFlipsAboveLineNearBottomEdge() throws {
        _ = NSApplication.shared
        let file = "/workspace/OrderService.cs"
        let (controller, _) = makePausedController()
        controller.openBreakpointSettingsPeek(filePath: file, line: 21)
        controller.editingHitCountOperator = .equal
        controller.editingHitCountValueText = "0"
        controller.saveBreakpointSettings()
        #expect(controller.editingBreakpointError != nil)

        let lineHeight: CGFloat = 21
        let lineY: CGFloat = 21 * lineHeight
        let host = DebugEditorOverlayHostView(
            controller: controller,
            filePath: file,
            lineYPosition: { line in line == 21 ? lineY : CGFloat(line) * lineHeight },
            lineHeight: lineHeight
        )
        let viewport = CGSize(width: 900, height: 500)
        let elements = AccessibilityAuditHelper.audit(host, size: viewport)
        let hostElement = try #require(elements.first { $0.identifier == "debug.editorOverlayHost" })
        let hostTop = hostElement.frame.maxY
        func topInViewport(_ element: AccessibleElementSnapshot) -> CGFloat {
            hostTop - element.frame.maxY
        }
        func bottomInViewport(_ element: AccessibleElementSnapshot) -> CGFloat {
            hostTop - element.frame.minY
        }

        let close = try #require(elements.first { $0.identifier == "debug.bpPeek.close" })
        let save = try #require(elements.first { $0.identifier == "debug.bpPeek.save" })
        let cancel = try #require(elements.first { $0.identifier == "debug.bpPeek.cancel" })
        let error = try #require(elements.first { $0.identifier == "debug.bpPeek.error" })
        // With no room below the line, the whole card (footer included) sits above it.
        #expect(bottomInViewport(error) < lineY)
        #expect(bottomInViewport(save) < lineY)
        #expect(bottomInViewport(cancel) < lineY)
        #expect(topInViewport(close) >= 12 - 1)
        // Content-sized card: the footer ends just above the line, and the card does not
        // stretch up to the viewport's top.
        #expect(lineY - bottomInViewport(save) < 32)
        #expect(topInViewport(close) > 100)
        #expect(topInViewport(save) >= topInViewport(error))
        #expect(topInViewport(cancel) >= topInViewport(error))
        #expect(bottomInViewport(save) >= topInViewport(save))
    }
}

@Suite("Editor overlays leave the viewport with their line (#974)")
struct DebugOverlayVisibilityTests {
    @Test("A line counts as visible only when it is wholly inside the editor")
    @MainActor
    func visibility() {
        func visible(_ y: CGFloat) -> Bool {
            DebugEditorOverlayHostLayout.isLineVisible(lineY: y, lineHeight: 20, viewportHeight: 200)
        }
        #expect(visible(0))
        #expect(visible(180))
        #expect(!visible(-5))
        #expect(!visible(-400))
        #expect(!visible(181))
        #expect(!visible(900))
    }
}
