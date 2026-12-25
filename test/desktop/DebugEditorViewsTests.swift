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
        session: DebugSessionSnapshot = makeSession(),
        frames: [DebugStackFrame]? = nil,
        exceptionHelper: ExceptionHelperInfo? = nil,
        breakpoints: [BreakpointRecord] = [],
        locals: [DebugVariableNode] = [],
        watches: [DebugWatchEntry] = [],
        pinned: [PinnedDataTipRecord] = []
    ) -> (DebugController, MockDebugBackend) {
        let backend = MockDebugBackend()
        let activeFrames = frames ?? [
            Self.makeFrame(frameID: 100, method: "OrderService.Process(Order)", file: "/workspace/OrderService.cs", line: 42),
            Self.makeFrame(frameID: 101, method: "CheckoutController.Submit()", file: "/workspace/OrderService.cs", line: 18),
        ]
        backend.setSession(session)
        backend.setBreakpoints(breakpoints)
        backend.setThreads([DebugThreadInfo(id: 10, name: "Main Thread", topFrameLocation: "OrderService.Process", isActive: true)])
        backend.setCallStack(activeFrames, forThread: 10)
        backend.setVariables(
            DebugVariablesSnapshot(
                sessionID: session.sessionId,
                stopGeneration: session.stopGeneration,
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
        controller.selectSession(sessionID: session.sessionId)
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
}
