import Foundation
import MinkDesignSystem
import SwiftUI

/// Actionable diagnostic card/banner shown when `netcoredbg` is missing or
/// incompatible (#116, matching Pencil `QPI5Y`/`dyBgr`). Proves normal
/// Run Without Debugger (#99) remains available alongside recovery steps.
@MainActor
public struct DebugUnavailableDiagnosticView: View {
    @FocusState private var focusedAction: String?
    @Bindable private var controller: DebugController
    public let onRetryCheck: (() -> Void)?
    public let onRunWithoutDebugger: (() -> Void)?
    public let onOpenDebuggerSettings: (() -> Void)?

    public init(
        controller: DebugController,
        onRetryCheck: (() -> Void)? = nil,
        onRunWithoutDebugger: (() -> Void)? = nil,
        onOpenDebuggerSettings: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onRetryCheck = onRetryCheck
        self.onRunWithoutDebugger = onRunWithoutDebugger
        self.onOpenDebuggerSettings = onOpenDebuggerSettings
    }

    private var resolution: DebugAdapterResolution {
        controller.adapterResolution ?? DebugAdapterResolution(
            available: false,
            programPath: nil,
            source: "none",
            version: nil,
            hotReloadDir: nil,
            state: "missing",
            message: "The managed .NET debugger adapter (netcoredbg) has not been located."
        )
    }

    private var isIncompatible: Bool {
        resolution.state.localizedCaseInsensitiveContains("incompatible")
            || resolution.state.localizedCaseInsensitiveContains("arch")
    }

    private var statusBadgeTitle: String { DebugAdapterRecovery.status(resolution) }

    private var headline: String {
        if resolution.available {
            return "Managed .NET debugger is ready"
        }
        if isIncompatible {
            return "Incompatible managed debugger adapter"
        }
        return "Managed debugger is unavailable"
    }

    private var diagnosticMessage: String {
        let trimmed = resolution.message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if isIncompatible {
            return "The located netcoredbg binary does not match this Mac's architecture or runtime requirements."
        }
        return "Mink could not locate a runnable netcoredbg executable in bundled resources or PATH."
    }

    private var recoverySteps: [String] {
        [DebugAdapterRecovery.guidance(), DebugAdapterRecovery.retryHelp,
         "Use Run Without Debugger to build and run your project without attaching the debugger."]
    }

    public func performRetryCheck() async {
        await controller.retryAdapterCheck()
        onRetryCheck?()
    }

    public func performRunWithoutDebugger() {
        onRunWithoutDebugger?()
    }

    public var body: some View {
        let statusTint = resolution.available ? MinkPalette.pass.color : MinkPalette.fail.color

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(
                    resolution.available ? .shieldCheck : .circleX,
                    size: 18,
                    appliesBakedRotation: false,
                    tint: statusTint
                )
                .padding(.top, 1)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(headline)
                            .font(MinkTypography.font(size: 14.5, weight: .semibold, family: .ui))
                            .foregroundStyle(MinkPalette.ink.color)
                            .accessibilityAddTraits(.isHeader)

                        HStack(spacing: 4) {
                            MinkIcon(
                                resolution.available ? .circleCheck : .triangleAlert,
                                size: 10.5,
                                appliesBakedRotation: false,
                                tint: statusTint
                            )
                            .accessibilityHidden(true)
                            Text(statusBadgeTitle)
                                .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                                .foregroundStyle(statusTint)
                        }
                        .padding(.horizontal, 7)
                        .frame(height: 19)
                        .background(
                            Capsule(style: .continuous)
                                .fill(statusTint.opacity(0.16))
                        )
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Adapter state: \(statusBadgeTitle)")
                        .accessibilityIdentifier("debug.unavailable.status")
                    }

                    Text(DebugAdapterRecovery.isIntelMac ? "Intel Mac (x64)" : "Apple silicon Mac (arm64)")
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)

                    Text(diagnosticMessage)
                        .font(MinkTypography.font(size: 12.5, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("debug.unavailable.message")
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button {
                    controller.dismissUnavailableDiagnostic()
                } label: {
                    MinkIcon(.x, size: 14, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close debugger diagnostic")
                .accessibilityIdentifier("debug.unavailable.close")
                .focused($focusedAction, equals: "close")
                .minkFocusRing(isFocused: focusedAction == "close")
            }

            if resolution.programPath != nil || resolution.version != nil || !resolution.source.isEmpty {
                HStack(spacing: 16) {
                    metadataItem(label: "Source", value: resolution.source)
                    if let version = resolution.version, !version.isEmpty {
                        metadataItem(label: "Version", value: version)
                    }
                    if let path = resolution.programPath, !path.isEmpty {
                        metadataItem(label: "Path", value: path, monospaced: true)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(MinkPalette.canvas.color.opacity(0.7))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                )
            }

            if !resolution.available {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Recovery steps")
                        .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)

                    ForEach(Array(recoverySteps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .top, spacing: 6) {
                            Text("\(index + 1).")
                                .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                                .foregroundStyle(MinkPalette.sub.color)
                                .monospacedDigit()
                            Text(step)
                                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                                .foregroundStyle(MinkPalette.sub.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .accessibilityIdentifier("debug.unavailable.recoverySteps")
            }

            HStack(spacing: 8) {
                Button {
                    performRunWithoutDebugger()
                } label: {
                    HStack(spacing: 5) {
                        MinkIcon(.play, size: 12, appliesBakedRotation: false, tint: MinkPalette.ink.color)
                            .accessibilityHidden(true)
                        Text("Run Without Debugger")
                            .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui))
                            .foregroundStyle(MinkPalette.ink.color)
                    }
                    .padding(.horizontal, 13)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.dialogButtonFill.color)
                    )
                }
                .buttonStyle(.plain)
                .help("Run the startup project normally without attaching the debugger (⌃F5)")
                .accessibilityLabel("Run Without Debugger")
                .accessibilityIdentifier("debug.unavailable.runWithoutDebugger")
                .focused($focusedAction, equals: "runWithoutDebugger")
                .minkFocusRing(isFocused: focusedAction == "runWithoutDebugger")

                Button {
                    Task { await performRetryCheck() }
                } label: {
                    HStack(spacing: 5) {
                        MinkIcon(.refreshCw, size: 12, appliesBakedRotation: false, tint: MinkPalette.onPrimary.color)
                            .accessibilityHidden(true)
                        Text(controller.isCheckingAdapter ? "Checking…" : "Retry Check")
                            .font(MinkTypography.font(size: 12.5, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.onPrimary.color)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(MinkPalette.dialogPrimaryButtonFill.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(controller.isCheckingAdapter)
                .help(DebugAdapterRecovery.retryHelp)
                .accessibilityLabel("Retry Check")
                .accessibilityValue(controller.isCheckingAdapter ? "Checking" : statusBadgeTitle)
                .accessibilityIdentifier("debug.unavailable.retry")
                .focused($focusedAction, equals: "retry")
                .minkFocusRing(isFocused: focusedAction == "retry")

                if let onOpenDebuggerSettings {
                    Spacer(minLength: 4)
                    Button {
                        onOpenDebuggerSettings()
                    } label: {
                        Text("Debugger Settings…")
                            .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                            .foregroundStyle(MinkPalette.link.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Debugger Settings")
                    .accessibilityIdentifier("debug.unavailable.openSettings")
                .focused($focusedAction, equals: "openSettings")
                .minkFocusRing(isFocused: focusedAction == "openSettings")
                } else {
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(MinkPalette.dialogSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Debugger diagnostic: \(headline)")
        .accessibilityIdentifier("debug.unavailable.card")
    }

    private func metadataItem(label: String, value: String, monospaced: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
            Text(value)
                .font(MinkTypography.font(size: 11.5, weight: .regular, family: monospaced ? .monospaced : .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(value)
                .textSelection(.enabled)
        }
    }
}
