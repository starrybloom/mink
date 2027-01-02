import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Pure Presentation Helpers (#142)

public enum DebugAIContextPresentation {
    /// Classifies where the AI debugging context preview originated.
    public static func sourceOriginLabel(
        for preview: DebugAIContextPreview,
        items: [DebugAIContextItem]
    ) -> String {
        if preview.includedSources.contains(.exception)
            || items.contains(where: { $0.source == .exception })
            || preview.title.hasPrefix("Exception:") {
            return "Exception Helper"
        }
        if preview.includedSources.contains(.callStack)
            || preview.title.hasPrefix("Frame:") {
            return "Call Stack"
        }
        return "Paused Editor"
    }

    /// Primary context sections automatically staged for review (exception,
    /// active frame, source snippet, call stack, console, timeline).
    public static func primaryItems(from items: [DebugAIContextItem]) -> [DebugAIContextItem] {
        items.filter { !isOptionalOptInItem($0) }
    }

    /// Opt-in variable items (Locals, Autos, Watch) that require explicit user
    /// selection before handoff.
    public static func optionalItems(from items: [DebugAIContextItem]) -> [DebugAIContextItem] {
        items.filter { isOptionalOptInItem($0) }
    }

    public static func isOptionalOptInItem(_ item: DebugAIContextItem) -> Bool {
        item.id.hasPrefix("locals:")
            || item.id.hasPrefix("autos:")
            || item.id.hasPrefix("watch:")
    }

    /// The whole notice until there is a provider to set up (#1083).
    public nonisolated static let notAvailableYet = "AI debugging assistance is not available yet."

    /// Non-blocking explanation shown when AI debugging assistance is
    /// unconfigured, disabled, offline, or unavailable.
    public static func unconfiguredExplanation(
        status: DebugAIProviderStatus,
        reason: String?
    ) -> String {
        if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            return reason
        }
        switch status {
        case .available:
            return "AI debugging assistance is ready."
        case .notConfigured:
            return notAvailableYet
        case .disabled:
            return "AI debugging assistance is currently disabled in Settings. Manual debugging remains unaffected."
        case .offline:
            return "The configured AI provider is offline. Manual debugging remains unaffected."
        case .unavailable:
            return "The configured AI provider is temporarily unavailable. Manual debugging remains unaffected."
        }
    }
}

// MARK: - AI Debugging Context Preview (`eB6xy` / `enfbV`, #142)

/// Bounded, reviewable preview card/sheet displayed before handing debugging
/// context off to the Agent panel. Supports opt-in locals/watches, stale
/// preview invalidation, and non-blocking unconfigured/disabled AI messaging.
@MainActor
public struct DebugAIContextPreviewView: View {
    @Bindable private var controller: DebugController
    public let preview: DebugAIContextPreview
    public let presentsBackdrop: Bool

    @State private var expandedItemIDs: Set<String> = ["exception", "activeFrame", "sourceCode", "exceptionSource"]

    public init(
        controller: DebugController,
        preview: DebugAIContextPreview,
        presentsBackdrop: Bool = true
    ) {
        self.controller = controller
        self.preview = preview
        self.presentsBackdrop = presentsBackdrop
    }

    private var originLabel: String {
        DebugAIContextPresentation.sourceOriginLabel(for: preview, items: controller.aiContextItems)
    }

    private var primaryItems: [DebugAIContextItem] {
        DebugAIContextPresentation.primaryItems(from: controller.aiContextItems)
    }

    private var optionalItems: [DebugAIContextItem] {
        DebugAIContextPresentation.optionalItems(from: controller.aiContextItems)
    }

    private var enabledOptionalCount: Int {
        optionalItems.filter(\.isEnabled).count
    }

    public var body: some View {
        Group {
            if presentsBackdrop {
                ZStack {
                    Rectangle()
                        .fill(MinkPalette.dialogScrim.color)
                        .ignoresSafeArea()
                        .onTapGesture {
                            controller.dismissAIContextPreview()
                        }
                        .accessibilityHidden(true)

                    previewCard
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                previewCard
            }
        }
        .onExitCommand {
            controller.dismissAIContextPreview()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("AI Debugging Context Preview, \(preview.title)")
        .accessibilityIdentifier("debug.aiContext.preview")
    }

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider().overlay(MinkPalette.popoverSeparator.color)

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    if controller.isAIContextPreviewStale {
                        stalePreviewBanner
                    }

                    if !controller.aiProviderStatus.isAvailable {
                        providerUnavailableBanner
                    }

                    if let error = controller.aiContextErrorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !error.isEmpty {
                        errorBanner(error)
                    }

                    // Primary reviewed context sections
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Included Context")
                                .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                                .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                            Spacer(minLength: 0)
                            if preview.isTruncated {
                                Text("Bounded / truncated for size")
                                    .font(MinkTypography.font(size: 10.5, weight: .medium, family: .ui))
                                    .foregroundStyle(MinkPalette.warn.color)
                                    .accessibilityIdentifier("debug.aiContext.truncatedBadge")
                            }
                        }

                        if primaryItems.isEmpty {
                            Text(preview.summary.isEmpty ? "No context sections staged." : preview.summary)
                                .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                                .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(MinkPalette.console.color)
                                )
                        } else {
                            ForEach(primaryItems) { item in
                                primaryItemCard(item)
                            }
                        }
                    }

                    // Opt-in locals / autos / watches
                    if !optionalItems.isEmpty {
                        optionalItemsSection
                    }
                }
                .padding(14)
            }
            .frame(maxHeight: 420)

            Divider().overlay(MinkPalette.popoverSeparator.color)
            footerBar
        }
        .frame(width: 560)
        .background(MinkPalette.dialogSurface.color)
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .shadow(color: .black.opacity(0.30), radius: 18, y: 10)
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            MinkIcon(.wandSparkles, size: 15, tint: MinkPalette.link.color)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("AI Debugging Context")
                        .font(MinkTypography.font(size: 13.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)

                    Text(originLabel)
                        .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.link.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(MinkPalette.link.color.opacity(0.14))
                        )
                        .accessibilityIdentifier("debug.aiContext.origin")
                }

                Text(preview.title)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if let tokens = preview.estimatedTokens {
                Text("~\(tokens) tokens")
                    .font(MinkTypography.font(size: 11, weight: .medium, family: .monospaced))
                    .foregroundStyle(MinkPalette.sub.color)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(MinkPalette.popoverControlSurface.color)
                    )
                    .accessibilityIdentifier("debug.aiContext.tokens")
            }

            Button {
                controller.dismissAIContextPreview()
            } label: {
                MinkIcon(.x, size: 14, tint: MinkPalette.sub.color)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close preview (Esc)")
            .accessibilityLabel("Close AI Context Preview")
            .accessibilityIdentifier("debug.aiContext.close")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MinkPalette.bar.color)
    }

    // MARK: - Banners

    private var stalePreviewBanner: some View {
        HStack(alignment: .center, spacing: 10) {
            MinkIcon(.triangleAlert, size: 14, tint: MinkPalette.warn.color)

            VStack(alignment: .leading, spacing: 2) {
                Text("Preview is out of date")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.warn.color)
                Text("Execution state changed since this preview was captured. Refresh to review the latest state before sending.")
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            Button {
                refreshPreview()
            } label: {
                Text("Refresh")
                    .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.dialogButtonFill.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Refresh AI Context Preview")
            .accessibilityIdentifier("debug.aiContext.refresh")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.warn.color.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.warn.color.opacity(0.38), lineWidth: 1)
        )
        .accessibilityIdentifier("debug.aiContext.staleBanner")
    }

    private var providerUnavailableBanner: some View {
        HStack(alignment: .top, spacing: 9) {
            MinkIcon(.info, size: 14, tint: MinkPalette.link.color)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                // "Not configured" would point to a setting that does not exist.
                if controller.aiProviderStatus != .notConfigured {
                    Text("AI Provider: \(controller.aiProviderStatus.displayName)")
                        .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                }
                Text(
                    DebugAIContextPresentation.unconfiguredExplanation(
                        status: controller.aiProviderStatus,
                        reason: controller.aiProviderStatusReason
                    )
                )
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.popoverControlSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
        )
        .accessibilityIdentifier("debug.aiContext.providerBanner")
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            MinkIcon(.triangleAlert, size: 13, tint: MinkPalette.fail.color)
                .padding(.top, 1)
            Text(message)
                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.fail.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.fail.color.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.fail.color.opacity(0.35), lineWidth: 1)
        )
        .accessibilityIdentifier("debug.aiContext.error")
    }

    // MARK: - Primary Context Item Card

    private func primaryItemCard(_ item: DebugAIContextItem) -> some View {
        let isExpanded = expandedItemIDs.contains(item.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isExpanded {
                    expandedItemIDs.remove(item.id)
                } else {
                    expandedItemIDs.insert(item.id)
                }
            } label: {
                HStack(spacing: 6) {
                    MinkIcon(
                        isExpanded ? .chevronDown : .chevronRight,
                        size: 11,
                        tint: MinkPalette.sub.color
                    )
                    Text(item.title)
                        .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)

                    Text(item.source.displayTitle)
                        .font(MinkTypography.font(size: 10.5, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)

                    Spacer(minLength: 4)

                    if item.isTruncated {
                        Text("Truncated")
                            .font(MinkTypography.font(size: 10, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.warn.color)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded && !item.detail.isEmpty {
                Divider().overlay(MinkPalette.popoverSeparator.color)
                Text(item.detail)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(MinkPalette.console.color)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityIdentifier("debug.aiContext.primary.\(item.id)")
    }

    // MARK: - Opt-In Locals & Watches

    private var optionalItemsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Optional Locals, Autos & Watch Values")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Spacer(minLength: 4)
                Text("\(enabledOptionalCount) of \(optionalItems.count) selected")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
            }

            Text("Values are excluded by default so you control what variable data is shared.")
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)

            VStack(alignment: .leading, spacing: 3) {
                ForEach(optionalItems) { item in
                    Button {
                        controller.toggleAIContextOptionalItem(id: item.id)
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: item.isEnabled ? "checkmark.square.fill" : "square")
                                .font(.system(size: 12.5))
                                .foregroundStyle(item.isEnabled ? MinkPalette.link.color : MinkPalette.sub.color)
                                .padding(.top, 1)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(MinkTypography.font(size: 11.5, weight: .medium, family: .ui))
                                    .foregroundStyle(MinkPalette.ink.color)
                                if !item.detail.isEmpty {
                                    Text(item.detail)
                                        .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                                        .foregroundStyle(MinkPalette.sub.color)
                                        .lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(item.isEnabled ? MinkPalette.selection.color.opacity(0.35) : MinkPalette.popoverSurface.color)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(item.title)
                    .accessibilityValue(item.isEnabled ? "Selected" : "Not selected")
                    .accessibilityIdentifier("debug.aiContext.item.\(item.id)")
                }
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.rail.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.aiContext.optionalSection")
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            Text("Nothing is sent until you confirm.")
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)

            Spacer(minLength: 8)

            Button {
                controller.dismissAIContextPreview()
            } label: {
                Text("Cancel")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.dialogButtonFill.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("debug.aiContext.cancel")

            Button {
                _ = controller.sendReviewedAIContextToAgent()
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(.wandSparkles, size: 12, tint: MinkPalette.onPrimary.color)
                    Text("Send to Agent")
                        .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.onPrimary.color)
                }
                .padding(.horizontal, 14)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.dialogPrimaryButtonFill.color.opacity(controller.canSendAIContextPreview ? 1.0 : 0.45))
                )
            }
            .buttonStyle(.plain)
            .disabled(!controller.canSendAIContextPreview)
            .accessibilityLabel("Send to Agent")
            .accessibilityIdentifier("debug.aiContext.send")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MinkPalette.rail.color)
    }

    private func refreshPreview() {
        if controller.activeExceptionHelper != nil,
           originLabel == "Exception Helper" {
            controller.prepareAIContextFromException()
        } else {
            controller.prepareAIContextForFrame()
        }
    }
}

// MARK: - Right-Rail Agent Panel Companion Card (#142)

/// Clean companion card rendered at the top of the right-rail `.agent` panel
/// when a reviewed debugging context has been handed off, or displaying a
/// non-blocking status notice when AI assistance is unconfigured/disabled.
@MainActor
public struct DebugAgentContextHostView: View {
    @Bindable private var controller: DebugController
    public let onDismiss: (() -> Void)?

    @State private var isSummaryExpanded = false

    public init(
        controller: DebugController,
        onDismiss: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            MinkPalette.line.color.frame(height: 1).accessibilityHidden(true)
            Group {
                if let context = controller.handedOffAgentContext {
                    handedOffCard(context)
                } else if !controller.aiProviderStatus.isAvailable {
                    unconfiguredCard
                } else {
                    emptyCard
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Kept out of the title bar safe area, where it would cover the toolbar (#852).
        .background(MinkPalette.bar.color, ignoresSafeAreaEdges: [])
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.aiContext.agentHost")
    }

    private var headerBar: some View {
        HStack(spacing: 4) {
            Text("Agent")
                .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("debug.aiContext.agentHost.title")

            Spacer(minLength: 4)

            Button {
                controller.dismissHandedOffAgentContext()
                onDismiss?()
            } label: {
                MinkIcon(.x, size: 15, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Clear debug context")
            .accessibilityLabel("Clear debug context")
            .accessibilityIdentifier("debug.aiContext.agentHost.dismiss")
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 38)
    }

    private var emptyCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No debug context attached")
                .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
            Text("Pause in a debug session and choose Ask AI about Frame to review and attach context here.")
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.aiContext.agentHost.empty")
    }

    private func handedOffCard(_ context: DebugAIContextPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                MinkIcon(.wandSparkles, size: 13, tint: MinkPalette.link.color)

                Text("Debug Context Attached")
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)

                Spacer(minLength: 4)

                if let tokens = context.estimatedTokens {
                    Text("~\(tokens) tok")
                        .font(MinkTypography.font(size: 10.5, weight: .medium, family: .monospaced))
                        .foregroundStyle(MinkPalette.sub.color)
                }
            }

            Text(context.title)
                .font(MinkTypography.font(size: 11.5, weight: .medium, family: .monospaced))
                .foregroundStyle(MinkPalette.popoverTextPrimary.color)
                .lineLimit(2)

            if !context.includedSources.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(context.includedSources) { source in
                            Text(source.displayTitle)
                                .font(MinkTypography.font(size: 10, weight: .medium, family: .ui))
                                .foregroundStyle(MinkPalette.sub.color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(MinkPalette.popoverControlSurface.color)
                                )
                        }
                    }
                }
            }

            if !context.summary.isEmpty {
                Button {
                    isSummaryExpanded.toggle()
                } label: {
                    HStack(spacing: 4) {
                        MinkIcon(
                            isSummaryExpanded ? .chevronDown : .chevronRight,
                            size: 10,
                            tint: MinkPalette.link.color
                        )
                        Text(isSummaryExpanded ? "Hide context snapshot" : "Show context snapshot")
                            .font(MinkTypography.font(size: 11, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.link.color)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("debug.aiContext.agentHost.toggleSummary")

                if isSummaryExpanded {
                    ScrollView(.vertical) {
                        Text(context.summary)
                            .font(MinkTypography.font(size: 11, weight: .regular, family: .monospaced))
                            .foregroundStyle(MinkPalette.popoverTextSecondary.color)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                    .frame(maxHeight: 160)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(MinkPalette.console.color)
                    )
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.popoverSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.link.color.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.aiContext.agentHost.card")
    }

    private var unconfiguredCard: some View {
        HStack(alignment: .top, spacing: 8) {
            MinkIcon(.info, size: 13, tint: MinkPalette.sub.color)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                // "Not configured" would point to a setting that does not exist.
                if controller.aiProviderStatus != .notConfigured {
                    Text("AI Debugging Assistance: \(controller.aiProviderStatus.displayName)")
                        .font(MinkTypography.font(size: 11.5, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                }
                Text(
                    DebugAIContextPresentation.unconfiguredExplanation(
                        status: controller.aiProviderStatus,
                        reason: controller.aiProviderStatusReason
                    )
                )
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.popoverBorder.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.aiContext.agentHost.unconfigured")
    }
}
