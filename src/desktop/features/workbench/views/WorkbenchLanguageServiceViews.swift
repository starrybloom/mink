import AppKit
import CoreGraphics
import Foundation
import MinkDesignSystem
import SwiftUI

// MARK: - Snapshot and presentation

extension LanguageStatus {
    public var isActive: Bool {
        state != "idle"
    }

    public var languageDisplayName: String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "C#" : trimmed
    }

    /// Builds the status tooltip and language service popover.
    public func presentation(at now: Date = Date(), fileName: String = "") -> LanguageServicePresentation {
        guard isActive else { return .hidden }

        let languageName = languageDisplayName
        let trimmedProvider = providerName.trimmingCharacters(in: .whitespacesAndNewlines)
        let serviceName = (trimmedProvider.isEmpty || trimmedProvider == "Roslyn") ? "Roslyn" : trimmedProvider
        let rawProject = project.trimmingCharacters(in: .whitespacesAndNewlines)
        let projectBase = Self.baseProjectName(rawProject)
        let projectDisplay = rawProject.isEmpty ? "project" : rawProject
        let trimmedDetail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFile = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let documentName = trimmedFile.isEmpty ? "this document" : trimmedFile

        // The Rust status detail carries a project/solution location for the
        // ready and loading states; treat it as data, not popover prose.
        let detailIsPath = !trimmedDetail.isEmpty && Self.isPathLike(trimmedDetail)

        switch state {
        case "ready":
            let target = projectBase.isEmpty ? "this workspace" : projectBase
            let defaultBody = "\(serviceName) provides completion, navigation and diagnostics for \(documentName) in \(target)."
            let body = (trimmedDetail.isEmpty || detailIsPath) ? defaultBody : trimmedDetail
            return LanguageServicePresentation(
                isVisible: true,
                statusText: "\(languageName)  ·  \(serviceName)",
                icon: .circleCheck,
                tint: .pass,
                popoverTitle: "\(serviceName) is ready",
                popoverBody: body,
                contextText: "\(languageName) language service",
                action: WorkbenchLanguageServiceAction(
                    title: "Open Extensions",
                    kind: .openExtensions,
                    icon: .settings
                )
            )
        case "loading":
            let loadingSuffix = projectBase.isEmpty ? "" : " \(projectBase)"
            let loadingTarget: String
            if detailIsPath {
                loadingTarget = (trimmedDetail as NSString).lastPathComponent
            } else if !rawProject.isEmpty {
                loadingTarget = projectDisplay
            } else {
                loadingTarget = ""
            }
            let targetIsSolution = Self.solutionExtensions.contains(
                (loadingTarget as NSString).pathExtension.lowercased()
            )
            let defaultBody: String
            if loadingTarget.isEmpty {
                defaultBody = "\(serviceName) is loading the project. You can keep typing while it loads."
            } else if targetIsSolution {
                defaultBody = "\(serviceName) is loading the project in \(loadingTarget). You can keep typing while it loads."
            } else {
                defaultBody = "\(serviceName) is loading \(loadingTarget). You can keep typing while it loads."
            }
            let body = (trimmedDetail.isEmpty || detailIsPath) ? defaultBody : trimmedDetail
            return LanguageServicePresentation(
                isVisible: true,
                statusText: "\(languageName)  ·  Loading\(loadingSuffix)…",
                icon: .loaderCircle,
                tint: .link,
                popoverTitle: rawProject.isEmpty ? "Loading project…" : "Loading \(projectDisplay)…",
                popoverBody: body,
                contextText: "Local highlighting available",
                action: nil
            )
        case "restarting":
            let currentAttempt = min(3, max(1, attempt))
            let countdown: String
            if let retryAt {
                let remaining = max(0, Int(ceil(retryAt.timeIntervalSince(now))))
                if remaining > 0 {
                    countdown = "starts in \(remaining) \(remaining == 1 ? "second" : "seconds")"
                } else {
                    countdown = "starts now"
                }
            } else {
                countdown = "is pending"
            }
            return LanguageServicePresentation(
                isVisible: true,
                statusText: "\(languageName)  ·  Restarting \(serviceName)",
                icon: .refreshCw,
                tint: .warn,
                popoverTitle: "\(serviceName) stopped unexpectedly",
                popoverBody: "Restart \(currentAttempt) of 3 \(countdown). Closing this workspace cancels pending restarts.",
                contextText: "Local highlighting only",
                action: WorkbenchLanguageServiceAction(
                    title: "Retry now",
                    kind: .retry,
                    icon: .rotateCw
                )
            )
        case "failed":
            let defaultBody = "All 3 automatic restarts in the last minute failed. You can keep editing and retry manually."
            return LanguageServicePresentation(
                isVisible: true,
                statusText: "\(languageName)  ·  \(serviceName) stopped",
                icon: .triangleAlert,
                tint: .fail,
                popoverTitle: "\(serviceName) couldn’t restart",
                popoverBody: defaultBody,
                contextText: "Local highlighting only",
                action: WorkbenchLanguageServiceAction(
                    title: "Retry",
                    kind: .retry,
                    icon: .rotateCw
                )
            )
        case "loadFailed":
            let defaultBody: String
            if rawProject.isEmpty {
                defaultBody = "\(serviceName) couldn’t load the project. Retry after fixing the issue. Your edits will be kept."
            } else {
                defaultBody = "\(serviceName) couldn’t load \(projectDisplay). Retry after fixing the issue. Your edits will be kept."
            }
            return LanguageServicePresentation(
                isVisible: true,
                statusText: "\(languageName)  ·  Project load failed",
                icon: .triangleAlert,
                tint: .warn,
                popoverTitle: rawProject.isEmpty ? "Couldn’t load project" : "Couldn’t load \(projectDisplay)",
                popoverBody: trimmedDetail.isEmpty ? defaultBody : trimmedDetail,
                contextText: "Local highlighting only",
                action: WorkbenchLanguageServiceAction(
                    title: "Retry",
                    kind: .retry,
                    icon: .rotateCw
                )
            )
        default:
            let defaultBody = "The \(languageName) extension is off. Enable it in Extensions for completion, navigation and diagnostics."
            if requiresWorkspaceTrust {
                return LanguageServicePresentation(
                    isVisible: true,
                    statusText: "\(languageName)  ·  Local highlighting only",
                    icon: .code,
                    tint: .neutral,
                    popoverTitle: "Local highlighting only",
                    popoverBody: trimmedDetail.isEmpty ? defaultBody : trimmedDetail,
                    contextText: "Restricted workspace",
                    action: WorkbenchLanguageServiceAction(
                        title: "Trust Workspace…",
                        kind: .trustWorkspace,
                        icon: .lockKeyhole
                    )
                )
            }
            return LanguageServicePresentation(
                isVisible: true,
                statusText: "\(languageName)  ·  Local highlighting only",
                icon: .code,
                tint: .neutral,
                popoverTitle: "Local highlighting only",
                popoverBody: trimmedDetail.isEmpty ? defaultBody : trimmedDetail,
                contextText: "No active provider",
                action: WorkbenchLanguageServiceAction(
                    title: "Open Extensions",
                    kind: .openExtensions,
                    icon: .settings
                )
            )
        }
    }

    private static let projectExtensions: Set<String> = [
        "csproj", "fsproj", "vbproj", "sln", "slnx", "slnf", "proj", "props", "targets",
    ]

    private static let solutionExtensions: Set<String> = [
        "sln", "slnx", "slnf",
    ]

    private static func baseProjectName(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let ext = (raw as NSString).pathExtension.lowercased()
        if projectExtensions.contains(ext) {
            return (raw as NSString).deletingPathExtension
        }
        return raw
    }

    private static func isPathLike(_ value: String) -> Bool {
        if value.contains("/") || value.contains("\\") {
            return true
        }
        let ext = (value as NSString).pathExtension.lowercased()
        return projectExtensions.contains(ext)
    }
}

public enum WorkbenchLanguageServiceIcon: Equatable, Sendable {
    case code
    case circleCheck
    case loaderCircle
    case refreshCw
    case rotateCw
    case triangleAlert
    case settings
    case lockKeyhole
}

public enum WorkbenchLanguageServiceTint: Equatable, Sendable {
    case neutral
    case pass
    case link
    case warn
    case fail
}

public enum WorkbenchLanguageServiceActionKind: Equatable, Sendable {
    case openExtensions
    case retry
    case trustWorkspace
}

public struct WorkbenchLanguageServiceAction: Equatable, Sendable {
    public let title: String
    public let kind: WorkbenchLanguageServiceActionKind
    public let icon: WorkbenchLanguageServiceIcon

    public init(title: String, kind: WorkbenchLanguageServiceActionKind, icon: WorkbenchLanguageServiceIcon) {
        self.title = title
        self.kind = kind
        self.icon = icon
    }
}

public struct LanguageServicePresentation: Equatable, Sendable {
    public let isVisible: Bool
    public let statusText: String
    public let icon: WorkbenchLanguageServiceIcon
    public let tint: WorkbenchLanguageServiceTint
    public let popoverTitle: String
    public let popoverBody: String
    public let contextText: String
    public let action: WorkbenchLanguageServiceAction?

    public init(
        isVisible: Bool,
        statusText: String,
        icon: WorkbenchLanguageServiceIcon,
        tint: WorkbenchLanguageServiceTint,
        popoverTitle: String,
        popoverBody: String,
        contextText: String,
        action: WorkbenchLanguageServiceAction?
    ) {
        self.isVisible = isVisible
        self.statusText = statusText
        self.icon = icon
        self.tint = tint
        self.popoverTitle = popoverTitle
        self.popoverBody = popoverBody
        self.contextText = contextText
        self.action = action
    }

    public static let hidden = LanguageServicePresentation(
        isVisible: false,
        statusText: "",
        icon: .code,
        tint: .neutral,
        popoverTitle: "",
        popoverBody: "",
        contextText: "",
        action: nil
    )
}

// MARK: - Actions

/// Commands issued by the language-service popover. Settings is opened via the
/// notification posted in `MinkShell`; Retry is wired to
/// `WorkbenchViewModel.retryLanguageService()`.
public enum WorkbenchLanguageServiceActions {
    public static let showExtensionsNotification = Notification.Name("MinkShowExtensions")

    public static func postShowExtensions() {
        NotificationCenter.default.post(name: showExtensionsNotification, object: nil)
    }

    public static func perform(
        _ kind: WorkbenchLanguageServiceActionKind,
        retry: @escaping () -> Void,
        trustWorkspace: @escaping () -> Void = {}
    ) {
        switch kind {
        case .openExtensions:
            postShowExtensions()
        case .retry:
            retry()
        case .trustWorkspace:
            trustWorkspace()
        }
    }
}

// MARK: - Layout

/// `Editor / Language service details` (`f18oFB`).
@MainActor
public enum WorkbenchLanguageServiceLayout {
    public static let popoverWidth: CGFloat = 396
    public static let popoverCornerRadius: CGFloat = 10
    public static let popoverGap: CGFloat = 8

    public static let headerHeight: CGFloat = 44
    public static let detailsPadding: CGFloat = 16
    public static let detailsSpacing: CGFloat = 9
    public static let stateRowHeight: CGFloat = 17
    public static let controlsVerticalPadding: CGFloat = 10
    public static let controlsHorizontalPadding: CGFloat = 16

    public static let bodyFont = MinkTypography.nsFont(size: 13, weight: .regular, family: .ui)
    public static let titleFont = MinkTypography.nsFont(size: 14, weight: .semibold, family: .ui)
    public static let contextFont = MinkTypography.nsFont(size: 12, weight: .medium, family: .ui)
    public static let actionFont = MinkTypography.nsFont(size: 12, weight: .semibold, family: .ui)

    /// Pencil's 1.45 line-height on the 13pt explanation text.
    public static let targetBodyLineHeight: CGFloat = 13 * 1.45
    public static let naturalBodyLineHeight: CGFloat = MinkCrispText(
        "Ag",
        font: bodyFont,
        color: .primary,
        lineLimit: 1
    ).measuredSize(maxWidth: 100).height
    public static let bodyLineSpacing: CGFloat = max(0, targetBodyLineHeight - naturalBodyLineHeight)
    public static let bodyHalfLeading: CGFloat = bodyLineSpacing / 2

    public static func bodyHeight(for presentation: LanguageServicePresentation) -> CGFloat {
        let measured = MinkCrispText(
            presentation.popoverBody,
            font: bodyFont,
            color: .primary,
            lineLimit: nil,
            lineSpacing: bodyLineSpacing
        ).measuredSize(maxWidth: popoverWidth - 2 * detailsPadding)
        return max(
            ceil(measured.height + 2 * bodyHalfLeading),
            targetBodyLineHeight
        )
    }

    public static func actionHeight() -> CGFloat {
        12 + max(14, MinkTypography.lineHeight(for: actionFont))
    }

    public static func contextHeight() -> CGFloat {
        MinkTypography.lineHeight(for: contextFont)
    }

    public static func popoverHeight(for presentation: LanguageServicePresentation) -> CGFloat {
        let controlsInner = presentation.action == nil ? contextHeight() : actionHeight()
        let controls = controlsVerticalPadding * 2 + controlsInner
        let raw = headerHeight
            + detailsPadding
            + stateRowHeight
            + detailsSpacing
            + bodyHeight(for: presentation)
            + detailsPadding
            + controls
        return ceil(raw)
    }

    public static func popoverSize(for presentation: LanguageServicePresentation) -> CGSize {
        CGSize(width: popoverWidth, height: popoverHeight(for: presentation))
    }
}

// MARK: - Glyphs

private struct WorkbenchLanguageStrokeIcon: View {
    let paths: [String]
    let size: CGFloat
    let tint: Color

    var body: some View {
        Canvas { context, canvasSize in
            let scale = min(canvasSize.width, canvasSize.height) / 24
            guard scale > 0 else { return }
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            let style = StrokeStyle(lineWidth: 2 * scale, lineCap: .round, lineJoin: .round)
            for source in paths {
                let path = MinkSVGPathParser.path(from: source).applying(transform)
                context.stroke(path, with: .color(tint), style: style)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Renders a language-service glyph; `code` and `rotate-cw` are drawn locally
/// because the shared catalog does not include those two Lucide outlines.
@MainActor
struct WorkbenchLanguageServiceGlyph: View {
    let icon: WorkbenchLanguageServiceIcon
    let size: CGFloat
    let tint: Color

    var body: some View {
        switch icon {
        case .code:
            WorkbenchLanguageStrokeIcon(
                paths: ["M16 18L22 12L16 6", "M8 6L2 12L8 18"],
                size: size,
                tint: tint
            )
        case .rotateCw:
            WorkbenchLanguageStrokeIcon(
                paths: [
                    "M21 12a9 9 0 1 1-9-9c2.52 0 4.93 1 6.74 2.74L21 8",
                    "M21 3v5h-5",
                ],
                size: size,
                tint: tint
            )
        case .circleCheck:
            catalogIcon(.circleCheck, tint: tint)
        case .loaderCircle:
            catalogIcon(.loaderCircle, tint: tint)
        case .refreshCw:
            catalogIcon(.refreshCw, tint: tint)
        case .triangleAlert:
            catalogIcon(.triangleAlert, tint: tint)
        case .settings:
            catalogIcon(.settings, tint: tint)
        case .lockKeyhole:
            catalogIcon(.lockKeyhole, tint: tint)
        }
    }

    private func catalogIcon(_ name: MinkIconName, tint: Color) -> some View {
        MinkIcon(name, size: size, appliesBakedRotation: false, tint: tint)
            .accessibilityHidden(true)
    }
}

private extension WorkbenchLanguageServiceTint {
    @MainActor
    var color: Color {
        switch self {
        case .neutral:
            return MinkPalette.sub.color
        case .pass:
            return MinkPalette.pass.color
        case .link:
            return MinkPalette.link.color
        case .warn:
            return MinkPalette.warn.color
        case .fail:
            return MinkPalette.fail.color
        }
    }
}

// MARK: - Service details popover (`f18oFB`)

@MainActor
public struct WorkbenchLanguageServicePopoverView: View {
    public let snapshot: LanguageStatus
    public let fileName: String
    public let now: Date?
    public let onRetry: () -> Void
    public let onDismiss: () -> Void
    public let onOpenExtensions: () -> Void
    public let onTrustWorkspace: () -> Void

    public init(
        snapshot: LanguageStatus,
        fileName: String,
        language: String? = nil,
        now: Date? = nil,
        onRetry: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {},
        onOpenExtensions: @escaping () -> Void = {
            WorkbenchLanguageServiceActions.postShowExtensions()
        },
        onTrustWorkspace: @escaping () -> Void = {}
    ) {
        var resolved = snapshot
        if let language, !language.isEmpty {
            resolved.language = language
        }
        self.snapshot = resolved
        self.fileName = fileName
        self.now = now
        self.onRetry = onRetry
        self.onDismiss = onDismiss
        self.onOpenExtensions = onOpenExtensions
        self.onTrustWorkspace = onTrustWorkspace
    }

    public var body: some View {
        if now != nil || snapshot.state != "restarting" {
            content(at: now ?? .now)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                content(at: context.date)
            }
        }
    }

    @ViewBuilder
    private func content(at date: Date) -> some View {
        let presentation = snapshot.presentation(at: date, fileName: fileName)
        let size = WorkbenchLanguageServiceLayout.popoverSize(for: presentation)
        let width = WorkbenchLanguageServiceLayout.popoverWidth
        let layout = LayoutMetrics(presentation: presentation, size: size)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(
                cornerRadius: WorkbenchLanguageServiceLayout.popoverCornerRadius,
                style: .continuous
            )
            .fill(MinkPalette.popoverSurface.color)
            .frame(width: width, height: size.height)

            headerView(presentation: presentation, width: width)
                .offset(x: 0, y: 0)

            detailsView(presentation: presentation, layout: layout, width: width)
                .offset(x: 0, y: 0)

            controlsView(presentation: presentation, layout: layout, width: width)

            RoundedRectangle(
                cornerRadius: WorkbenchLanguageServiceLayout.popoverCornerRadius,
                style: .continuous
            )
            .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            .frame(width: width, height: size.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .frame(width: width, height: size.height, alignment: .topLeading)
        .background {
            WorkbenchPopoverSoftShadow(
                shapeSize: size,
                cornerRadius: WorkbenchLanguageServiceLayout.popoverCornerRadius,
                color: Color.black.opacity(Double(0x26) / 255.0),
                blurRadius: 18,
                offsetY: 5,
                padding: 56
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Language service details")
        .accessibilityIdentifier("workbench.languageService.popover")
    }

    private struct LayoutMetrics {
        let bodyHeight: CGFloat
        let bodyY: CGFloat
        let controlsTop: CGFloat
        let controlsHeight: CGFloat
        let controlsInnerHeight: CGFloat
        let contextLineHeight: CGFloat
        let contextY: CGFloat
        let actionHeight: CGFloat
        let actionY: CGFloat

        @MainActor
        init(presentation: LanguageServicePresentation, size: CGSize) {
            let pad = WorkbenchLanguageServiceLayout.detailsPadding
            let bodyHeight = WorkbenchLanguageServiceLayout.bodyHeight(for: presentation)
            let bodyY = WorkbenchLanguageServiceLayout.headerHeight
                + pad
                + WorkbenchLanguageServiceLayout.stateRowHeight
                + WorkbenchLanguageServiceLayout.detailsSpacing
            let controlsTop = bodyY + bodyHeight + pad
            let computedControlsHeight = size.height - controlsTop
            let actionHeight = WorkbenchLanguageServiceLayout.actionHeight()
            let contextLineHeight = WorkbenchLanguageServiceLayout.contextHeight()
            let inner = presentation.action == nil ? contextLineHeight : actionHeight
            let contextY = controlsTop
                + WorkbenchLanguageServiceLayout.controlsVerticalPadding
                + max(0, (inner - contextLineHeight) / 2)
            let actionY = controlsTop + WorkbenchLanguageServiceLayout.controlsVerticalPadding

            self.bodyHeight = bodyHeight
            self.bodyY = bodyY
            self.controlsTop = controlsTop
            self.controlsHeight = computedControlsHeight
            self.controlsInnerHeight = inner
            self.contextLineHeight = contextLineHeight
            self.contextY = contextY
            self.actionHeight = actionHeight
            self.actionY = actionY
        }
    }

    private struct HeaderMetrics {
        let displayFileName: String
        let language: String
        let fileWidth: CGFloat
        let languageX: CGFloat
        let languageWidth: CGFloat
        let fileY: CGFloat
        let languageY: CGFloat
        let dismissX: CGFloat

        @MainActor
        init(fileName: String, language: String, width: CGFloat) {
            let height = WorkbenchLanguageServiceLayout.headerHeight
            let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = trimmed.isEmpty ? "Document" : trimmed
            let fileFont = WorkbenchNSFonts.ui13Semibold
            let languageFont = WorkbenchNSFonts.ui12Medium
            let measured = ceil(MinkTypography.measuredTextWidth(display, font: fileFont))
            let maximumFileWidth = max(0, width - 2 * 16 - 16 - 14 - 24 - 40)
            let resolvedFileWidth = min(measured, maximumFileWidth)
            let resolvedLanguageX = 40 + resolvedFileWidth + 8
            let resolvedDismissX = width - 16 - 14
            let resolvedLanguageWidth = max(0, resolvedDismissX - 8 - resolvedLanguageX)

            self.displayFileName = display
            self.language = language
            self.fileWidth = resolvedFileWidth
            self.languageX = resolvedLanguageX
            self.languageWidth = resolvedLanguageWidth
            self.fileY = round((height - MinkTypography.lineHeight(for: fileFont)) / 2)
            self.languageY = round((height - MinkTypography.lineHeight(for: languageFont)) / 2)
            self.dismissX = resolvedDismissX
        }
    }

    @ViewBuilder
    private func headerView(
        presentation: LanguageServicePresentation,
        width: CGFloat
    ) -> some View {
        let height = WorkbenchLanguageServiceLayout.headerHeight
        let metrics = HeaderMetrics(
            fileName: fileName,
            language: snapshot.languageDisplayName,
            width: width
        )

        ZStack(alignment: .topLeading) {
            WorkbenchIcon(
                .fileCode,
                x: 16,
                y: round((height - 16) / 2),
                width: 16,
                height: 16,
                tint: MinkPalette.pass.color
            )

            headerDocumentLabel(metrics: metrics)
            headerLanguageLabel(metrics: metrics)

            WorkbenchIcon(
                .x,
                x: metrics.dismissX,
                y: round((height - 14) / 2),
                width: 14,
                height: 14,
                tint: MinkPalette.sub.color
            )

            dismissButton(metrics: metrics, height: height)

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: 1)
                .offset(x: 0, y: height - 1)
                .accessibilityHidden(true)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Active document language service")
        .accessibilityIdentifier("workbench.languageService.header")
    }

    @ViewBuilder
    private func headerDocumentLabel(metrics: HeaderMetrics) -> some View {
        WorkbenchLabel(
            text: metrics.displayFileName,
            x: 40,
            y: metrics.fileY,
            font: WorkbenchNSFonts.ui13Semibold,
            color: MinkPalette.ink.color,
            width: metrics.fileWidth,
            truncationMode: .tail,
            accessibilityHidden: true
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metrics.displayFileName)
        .accessibilityIdentifier("workbench.languageService.document")
    }

    @ViewBuilder
    private func headerLanguageLabel(metrics: HeaderMetrics) -> some View {
        WorkbenchLabel(
            text: metrics.language,
            x: metrics.languageX,
            y: metrics.languageY,
            font: WorkbenchNSFonts.ui12Medium,
            color: MinkPalette.sub.color,
            width: metrics.languageWidth,
            truncationMode: .tail,
            accessibilityHidden: true
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(metrics.language)
        .accessibilityIdentifier("workbench.languageService.language")
    }

    @ViewBuilder
    private func dismissButton(metrics: HeaderMetrics, height: CGFloat) -> some View {
        Button {
            onDismiss()
        } label: {
            Color.clear
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: metrics.dismissX - 4, y: round((height - 22) / 2))
        .accessibilityLabel("Dismiss language service details")
        .help("Dismiss language service details")
        .accessibilityIdentifier("workbench.languageService.dismiss")
    }

    @ViewBuilder
    private func detailsView(
        presentation: LanguageServicePresentation,
        layout: LayoutMetrics,
        width: CGFloat
    ) -> some View {
        let pad = WorkbenchLanguageServiceLayout.detailsPadding
        let stateTop = WorkbenchLanguageServiceLayout.headerHeight + pad
        let titleX = pad + WorkbenchLanguageServiceLayout.stateRowHeight + 8
        let titleWidth = max(0, width - pad - titleX)
        let titleY = stateTop + round(
            (WorkbenchLanguageServiceLayout.stateRowHeight - MinkTypography.lineHeight(for: WorkbenchLanguageServiceLayout.titleFont)) / 2
        )
        let bodyWidth = width - 2 * pad

        ZStack(alignment: .topLeading) {
            WorkbenchLanguageServiceGlyph(
                icon: presentation.icon,
                size: WorkbenchLanguageServiceLayout.stateRowHeight,
                tint: presentation.tint.color
            )
            .offset(x: pad, y: stateTop)

            WorkbenchLabel(
                text: presentation.popoverTitle,
                x: titleX,
                y: titleY,
                font: WorkbenchLanguageServiceLayout.titleFont,
                color: MinkPalette.ink.color,
                width: titleWidth,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(presentation.popoverTitle)
            .accessibilityIdentifier("workbench.languageService.title")

            MinkCrispText(
                presentation.popoverBody,
                font: WorkbenchLanguageServiceLayout.bodyFont,
                color: MinkPalette.sub.color,
                horizontalAlignment: .leading,
                verticalAlignment: .top,
                lineLimit: nil,
                lineSpacing: WorkbenchLanguageServiceLayout.bodyLineSpacing,
                accessibilityHidden: true
            )
            .frame(
                width: bodyWidth,
                height: max(0, layout.bodyHeight - 2 * WorkbenchLanguageServiceLayout.bodyHalfLeading),
                alignment: .topLeading
            )
            .offset(x: pad, y: layout.bodyY + WorkbenchLanguageServiceLayout.bodyHalfLeading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(presentation.popoverBody)
            .accessibilityIdentifier("workbench.languageService.body")
        }
        .frame(width: width, height: layout.controlsTop, alignment: .topLeading)
    }

    @ViewBuilder
    private func controlsView(
        presentation: LanguageServicePresentation,
        layout: LayoutMetrics,
        width: CGFloat
    ) -> some View {
        let pad = WorkbenchLanguageServiceLayout.controlsHorizontalPadding
        let actionFont = WorkbenchLanguageServiceLayout.actionFont
        let contextFont = WorkbenchLanguageServiceLayout.contextFont
        let action: WorkbenchLanguageServiceAction? = presentation.action

        let actionTextWidth: CGFloat = action.map {
            ceil(MinkTypography.measuredTextWidth($0.title, font: actionFont))
        } ?? 0
        let actionWidth = action == nil ? 0 : 11 * 2 + 14 + 6 + actionTextWidth
        let actionX = width - pad - actionWidth
        let contextWidth = action == nil
            ? max(0, width - 2 * pad)
            : max(0, actionX - 10 - pad)
        let contextYOffset = layout.contextY - layout.controlsTop
        let actionYOffset = layout.actionY - layout.controlsTop

        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: width, height: 1)
                .offset(x: 0, y: 0)
                .accessibilityHidden(true)

            WorkbenchLabel(
                text: presentation.contextText,
                x: pad,
                y: contextYOffset,
                font: contextFont,
                color: MinkPalette.sub.color,
                width: contextWidth,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(presentation.contextText)
            .accessibilityIdentifier("workbench.languageService.context")

            if let action {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.selection.color)
                    .frame(width: actionWidth, height: layout.actionHeight)
                    .offset(x: actionX, y: actionYOffset)

                WorkbenchLanguageServiceGlyph(
                    icon: action.icon,
                    size: 14,
                    tint: MinkPalette.link.color
                )
                .offset(
                    x: actionX + 11,
                    y: actionYOffset + round((layout.actionHeight - 14) / 2)
                )

                WorkbenchLabel(
                    text: action.title,
                    x: actionX + 11 + 14 + 6,
                    y: actionYOffset + round(
                        (layout.actionHeight - MinkTypography.lineHeight(for: actionFont)) / 2
                    ),
                    font: actionFont,
                    color: MinkPalette.link.color,
                    accessibilityHidden: true
                )

                Button {
                    switch action.kind {
                    case .openExtensions:
                        onOpenExtensions()
                    case .retry:
                        onRetry()
                    case .trustWorkspace:
                        onTrustWorkspace()
                    }
                } label: {
                    Color.clear
                        .frame(width: actionWidth, height: layout.actionHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: actionX, y: actionYOffset)
                .accessibilityLabel(action.title)
                .help(action.title)
                .accessibilityIdentifier("workbench.languageService.action")
            }
        }
        .frame(width: width, height: layout.controlsHeight, alignment: .topLeading)
        .offset(x: 0, y: layout.controlsTop)
    }
}

// MARK: - Companion provider unavailable popover (`HWwz2` / `HBbQJ`)

/// One capability row shown in `CompanionProviderUnavailablePopoverView`.
public struct CompanionCapabilityItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let isAvailable: Bool
    public let statusText: String

    public init(
        id: String,
        title: String,
        isAvailable: Bool,
        statusText: String? = nil
    ) {
        self.id = id
        self.title = title
        self.isAvailable = isAvailable
        self.statusText = statusText ?? (isAvailable ? "Active" : "Unavailable")
    }

    public static let defaultItems: [CompanionCapabilityItem] = [
        CompanionCapabilityItem(
            id: "localSyntaxHighlighting",
            title: "Local syntax highlighting",
            isAvailable: true,
            statusText: "Active"
        ),
        CompanionCapabilityItem(
            id: "completionAndDiagnostics",
            title: "Completion and diagnostics",
            isAvailable: false,
            statusText: "Unavailable"
        ),
        CompanionCapabilityItem(
            id: "navigation",
            title: "Go to Definition and Find All References",
            isAvailable: false,
            statusText: "Unavailable"
        ),
    ]
}

/// Companion provider unavailable popover matching Pencil `HWwz2` (Dark) and
/// `HBbQJ` (Light): 410×230 pt card with local-mode fallback notice, three
/// capability status rows, and `Open Extensions` / `Keep local mode` actions.
@MainActor
public struct CompanionProviderUnavailablePopoverView: View {
    public static let cardSize = CGSize(width: 410, height: 230)
    public static let cornerRadius: CGFloat = 7

    public let languageName: String
    public let fileName: String
    public let projectName: String
    public let capabilities: [CompanionCapabilityItem]
    public let onOpenExtensions: () -> Void
    public let onKeepLocalMode: () -> Void
    public let onDismiss: () -> Void

    public init(
        languageName: String,
        fileName: String,
        projectName: String,
        capabilities: [CompanionCapabilityItem] = CompanionCapabilityItem.defaultItems,
        onOpenExtensions: @escaping () -> Void = {
            WorkbenchLanguageServiceActions.postShowExtensions()
        },
        onKeepLocalMode: @escaping () -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.languageName = languageName
        self.fileName = fileName
        self.projectName = projectName
        self.capabilities = capabilities
        self.onOpenExtensions = onOpenExtensions
        self.onKeepLocalMode = onKeepLocalMode
        self.onDismiss = onDismiss
    }

    private var titleText: String {
        "\(languageName) provider unavailable"
    }

    private var contextText: String {
        let trimmedFile = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProject = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedProject.isEmpty {
            return trimmedFile
        }
        return "\(trimmedFile)  ·  \(trimmedProject)"
    }

    private var providerNoteText: String {
        "Install a \(languageName) provider to unlock semantic features."
    }

    public var body: some View {
        let size = Self.cardSize
        let width = size.width
        let height = size.height

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .fill(MinkPalette.rail.color)
                .frame(width: width, height: height)

            // Header
            WorkbenchIcon(
                .triangleAlert,
                x: 14,
                y: 14,
                width: 16,
                height: 16,
                tint: MinkPalette.warn.color
            )

            WorkbenchLabel(
                text: titleText,
                x: 38,
                y: 12,
                font: MinkTypography.nsFont(size: 14, weight: .semibold, family: .ui),
                color: MinkPalette.ink.color,
                width: 332,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(titleText)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("workbench.languageService.companionUnavailable.title")

            WorkbenchLabel(
                text: contextText,
                x: 38,
                y: 33,
                font: MinkTypography.nsFont(size: 12, weight: .regular, family: .ui),
                color: MinkPalette.sub.color,
                width: 332,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(contextText)
            .accessibilityIdentifier("workbench.languageService.companionUnavailable.context")

            WorkbenchIcon(
                .x,
                x: 379,
                y: 13,
                width: 14,
                height: 14,
                tint: MinkPalette.sub.color
            )

            Button {
                onDismiss()
            } label: {
                Color.clear
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 374, y: 8)
            .accessibilityLabel("Dismiss \(languageName) provider notice")
            .help("Dismiss")
            .accessibilityIdentifier("workbench.languageService.companionUnavailable.dismiss")

            divider(y: 58, width: width)

            // Body copy
            WorkbenchLabel(
                text: "Local highlighting and bracket matching stay active.",
                x: 14,
                y: 70,
                font: MinkTypography.nsFont(size: 13, weight: .regular, family: .ui),
                color: MinkPalette.ink.color,
                width: width - 28,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Local highlighting and bracket matching stay active.")
            .accessibilityIdentifier("workbench.languageService.companionUnavailable.localNote")

            WorkbenchLabel(
                text: providerNoteText,
                x: 14,
                y: 92,
                font: MinkTypography.nsFont(size: 12, weight: .regular, family: .ui),
                color: MinkPalette.sub.color,
                width: width - 28,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(providerNoteText)
            .accessibilityIdentifier("workbench.languageService.companionUnavailable.providerNote")

            divider(y: 118, width: width)

            // Capabilities
            ForEach(Array(capabilities.prefix(3).enumerated()), id: \.element.id) { index, item in
                let rowY = CGFloat(128 + index * 22)
                capabilityRow(item, y: rowY)
            }

            divider(y: 196, width: width)

            // Footer actions
            Button {
                onOpenExtensions()
            } label: {
                WorkbenchLabel(
                    text: "Open Extensions",
                    x: 0,
                    y: 0,
                    font: MinkTypography.nsFont(size: 12, weight: .regular, family: .ui),
                    color: MinkPalette.link.color,
                    accessibilityHidden: true
                )
                .frame(width: 110, height: 22, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 14, y: 207)
            .accessibilityLabel("Open Extensions")
            .accessibilityIdentifier("workbench.languageService.companionUnavailable.openExtensions")

            Button {
                onKeepLocalMode()
            } label: {
                WorkbenchLabel(
                    text: "Keep local mode",
                    x: 0,
                    y: 0,
                    font: MinkTypography.nsFont(size: 12, weight: .regular, family: .ui),
                    color: MinkPalette.sub.color,
                    accessibilityHidden: true
                )
                .frame(width: 112, height: 22, alignment: .topLeading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .offset(x: 284, y: 207)
            .accessibilityLabel("Keep local mode")
            .accessibilityIdentifier("workbench.languageService.companionUnavailable.keepLocalMode")

            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                .frame(width: width, height: height)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background {
            WorkbenchPopoverSoftShadow(
                shapeSize: size,
                cornerRadius: Self.cornerRadius,
                color: Color.black.opacity(Double(0x26) / 255.0),
                blurRadius: 18,
                offsetY: 5,
                padding: 40
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(titleText)
        .accessibilityIdentifier("workbench.languageService.companionUnavailable.popover")
    }

    private func divider(y: CGFloat, width: CGFloat) -> some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(width: width - 2, height: 1)
            .offset(x: 1, y: y)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func capabilityRow(_ item: CompanionCapabilityItem, y: CGFloat) -> some View {
        let iconName: MinkIconName = item.isAvailable ? .circleCheck : .circleX
        let statusTint: Color = item.isAvailable ? MinkPalette.pass.color : MinkPalette.sub.color
        let font = MinkTypography.nsFont(size: 12, weight: .regular, family: .ui)

        ZStack(alignment: .topLeading) {
            WorkbenchIcon(
                iconName,
                x: 14,
                y: 1,
                width: 14,
                height: 14,
                tint: statusTint
            )
            WorkbenchLabel(
                text: item.title,
                x: 36,
                y: 0,
                font: font,
                color: MinkPalette.ink.color,
                width: 278,
                truncationMode: .tail,
                accessibilityHidden: true
            )
            WorkbenchLabel(
                text: item.statusText,
                x: 320,
                y: 0,
                font: font,
                color: statusTint,
                width: 78,
                truncationMode: .tail,
                accessibilityHidden: true
            )
        }
        .frame(width: Self.cardSize.width, height: 18, alignment: .topLeading)
        .offset(x: 0, y: y)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(item.title): \(item.statusText)")
        .accessibilityIdentifier("workbench.languageService.companionUnavailable.capability.\(item.id)")
    }
}
