import AppKit
import MinkDesignSystem
import MinkFeatures
import SwiftUI

/// Presents the debugger-unavailable diagnostic as a window sheet (#911, #912),
/// so AppKit keeps Tab inside it and the zoomed workbench canvas cannot widen it.
@MainActor
final class DebuggerDiagnosticSheetPresenter {
    static let cardWidth: CGFloat = 520
    static let margin: CGFloat = 16

    private(set) var sheet: NSWindow?
    var restoreFallback: (@MainActor () -> Void)?

    private weak var hostWindow: NSWindow?
    private var invoker: WorkbenchTransitionInvoker?
    private var content: (() -> DebugUnavailableDiagnosticView)?
    private var onEscape: (() -> Void)?
    private var zoom: CGFloat = 1
    private var naturalHeight: CGFloat = 0
    private var resizeObserver: NSObjectProtocol?

    func attach(to window: NSWindow?) {
        let eligible = window.flatMap { $0.styleMask.contains(.titled) ? $0 : nil }
        guard eligible !== hostWindow else { return }
        dismiss()
        hostWindow = eligible
        present()
    }

    func sync(
        isOpen: Bool,
        zoomPercent: Int,
        content: @escaping () -> DebugUnavailableDiagnosticView,
        onEscape: @escaping () -> Void
    ) {
        self.content = isOpen ? content : nil
        self.onEscape = onEscape
        let newZoom = CGFloat(zoomPercent) / 100
        let zoomChanged = newZoom != zoom
        zoom = newZoom
        if !isOpen {
            dismiss()
        } else if sheet == nil {
            present()
        } else if zoomChanged {
            layout()
        }
    }

    private func present() {
        guard sheet == nil, content != nil, let window = hostWindow else { return }
        invoker = WorkbenchTransitionInvoker(responder: window.firstResponder, window: window)
        let sheet = WorkbenchTransitionSheetWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.cardWidth, height: 320),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        sheet.isOpaque = false
        sheet.backgroundColor = .clear
        sheet.hasShadow = true
        sheet.isReleasedWhenClosed = false
        sheet.onEscape = { [weak self] in self?.onEscape?() }
        self.sheet = sheet
        layout()
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.layout() }
        }
        window.beginSheet(sheet)
    }

    /// Lays the card out at the real window width divided by zoom, then scales it.
    private func layout() {
        guard let sheet, let window = hostWindow, let content else { return }
        let available = window.contentLayoutRect.size
        let width = max(1, min(Self.cardWidth * zoom, available.width - Self.margin * 2))
        let layoutWidth = width / zoom
        if naturalHeight <= 0 {
            naturalHeight = NSHostingView(rootView: content().frame(width: layoutWidth)).fittingSize.height
        }
        let height = max(1, min(ceil(naturalHeight * zoom), available.height - Self.margin * 2))
        let root = DebuggerDiagnosticSheetRoot(
            card: content(), layoutWidth: layoutWidth, zoom: zoom, height: height,
            onNaturalHeightChange: { [weak self] value in
                guard let self, abs(value - self.naturalHeight) > 0.5 else { return }
                self.naturalHeight = value
                Task { @MainActor [weak self] in self?.layout() }
            }
        )
        if let hosting = sheet.contentView as? NSHostingView<DebuggerDiagnosticSheetRoot> {
            hosting.rootView = root
        } else {
            sheet.contentView = NSHostingView(rootView: root)
        }
        sheet.setContentSize(NSSize(width: width, height: height))
    }

    private func dismiss() {
        guard let sheet = sheet as? WorkbenchTransitionSheetWindow else { return }
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        sheet.onEscape = nil
        sheet.sheetParent?.endSheet(sheet)
        sheet.orderOut(nil)
        sheet.closeProgrammatically()
        self.sheet = nil
        naturalHeight = 0
        if invoker?.restore() != true { restoreFallback?() }
        invoker = nil
    }
}

private struct DebuggerDiagnosticSheetRoot: View {
    let card: DebugUnavailableDiagnosticView
    let layoutWidth: CGFloat
    let zoom: CGFloat
    let height: CGFloat
    let onNaturalHeightChange: (CGFloat) -> Void
    @State private var naturalHeight: CGFloat = 0

    var body: some View {
        ScrollView(.vertical) {
            card
                .frame(width: layoutWidth)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { value in
                    naturalHeight = value
                    onNaturalHeightChange(value)
                }
                .scaleEffect(zoom, anchor: .topLeading)
                .frame(
                    width: layoutWidth * zoom,
                    height: naturalHeight > 0 ? naturalHeight * zoom : nil,
                    alignment: .topLeading
                )
        }
        .frame(width: layoutWidth * zoom, height: height)
    }
}

/// Zero-hit-test bridge that finds the owning window for the presenter.
@MainActor
struct DebuggerDiagnosticSheetHost: NSViewRepresentable {
    let viewModel: WorkbenchViewModel
    let isOpen: Bool
    let zoomPercent: Int

    func makeCoordinator() -> DebuggerDiagnosticSheetPresenter { DebuggerDiagnosticSheetPresenter() }

    func makeNSView(context: Context) -> WorkbenchTransitionSheetTrackerView {
        let view = WorkbenchTransitionSheetTrackerView()
        view.onWindowChange = { [weak presenter = context.coordinator] window in
            presenter?.attach(to: window)
        }
        sync(context.coordinator)
        return view
    }

    func updateNSView(_ nsView: WorkbenchTransitionSheetTrackerView, context: Context) {
        sync(context.coordinator)
    }

    private func sync(_ presenter: DebuggerDiagnosticSheetPresenter) {
        let viewModel = viewModel
        let controller = viewModel.debugController
        presenter.restoreFallback = { viewModel.returnFocusToEditor() }
        presenter.sync(
            isOpen: isOpen,
            zoomPercent: zoomPercent,
            content: {
                DebugUnavailableDiagnosticView(
                    controller: controller,
                    onRunWithoutDebugger: {
                        controller.dismissUnavailableDiagnostic()
                        viewModel.run()
                    },
                    onOpenDebuggerSettings: {
                        controller.dismissUnavailableDiagnostic()
                        NotificationCenter.default.post(
                            name: Notification.Name("MinkShowDebuggerSettings"), object: nil
                        )
                    }
                )
            },
            onEscape: { controller.dismissUnavailableDiagnostic() }
        )
    }
}
