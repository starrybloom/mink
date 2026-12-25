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
    ) -> BreakpointRecord {
        BreakpointRecord(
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
        breakpoints: [BreakpointRecord] = [],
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
            _ = backend.pinDatatip(canonicalPath: tip.canonicalPath, line: tip.line, expression: tip.expression)
        }
        let controller = DebugController()
        controller.attachBackend(backend, workspaceRoot: "/workspace")
        controller.selectSession(sessionID: resolvedSession.sessionId)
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

    @Test("Formats PerfTip elapsed time for milliseconds and seconds with explanatory tooltip")
    func perfTipFormatting() {
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 0) == "<= 0 ms elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 42) == "<= 42 ms elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 999) == "<= 999 ms elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 1_000) == "<= 1.00 s elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 1_250) == "<= 1.25 s elapsed")
        #expect(DebugGutterOverlayHelpers.formatPerfTipText(elapsedMs: 12_345) == "<= 12.35 s elapsed")

        let tooltip = DebugGutterOverlayHelpers.perfTipTooltip.lowercased()
        #expect(tooltip.contains("wall-clock"))
        #expect(tooltip.contains("excludes"))
        #expect(tooltip.contains("paused"))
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
        controller.expandVariable(reference: 500, ancestors: [500])
        #expect(controller.expandedVariableChildren[500]?.first?.name == "Message")
    }

    // MARK: - 7. DataTip Popover & Compact Variable Rows (#823, #242)

    @Test("DataTip popover supports pin, watch, cycle-safe expansion, and inline editing checks")
    func dataTipPopoverActionsAndCycleSafety() {
        let (controller, backend) = makePausedController()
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

        // Cycle detection
        #expect(DebugCompactVariableTreeHelpers.isCyclic(reference: 700, ancestors: [700]))
        #expect(!DebugCompactVariableTreeHelpers.isCyclic(reference: 701, ancestors: [700]))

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
}
