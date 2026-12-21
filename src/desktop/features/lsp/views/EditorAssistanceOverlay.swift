import SwiftUI

/// Shared overlay that positions the completion and Quick Info popovers inside
/// an editor viewport using each controller's anchor rect.
@MainActor
public struct EditorAssistanceOverlay: View {
    private let completionController: CompletionController?
    private let quickInfoController: QuickInfoController?
    private let onAcceptCompletion: ((Int) -> Void)?
    private let onGoToDefinition: (() -> Void)?

    public init(
        completionController: CompletionController?,
        quickInfoController: QuickInfoController?,
        onAcceptCompletion: ((Int) -> Void)? = nil,
        onGoToDefinition: (() -> Void)? = nil
    ) {
        self.completionController = completionController
        self.quickInfoController = quickInfoController
        self.onAcceptCompletion = onAcceptCompletion
        self.onGoToDefinition = onGoToDefinition
    }

    public var body: some View {
        let hasQuickInfo = quickInfoController?.isPresented == true
        let hasCompletion = completionController?.isPresented == true
        let hasSignature = completionController?.signatureHelp.signatures.isEmpty == false
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                if hasQuickInfo,
                   let quickInfoController,
                   let info = quickInfoController.info {
                    let layout = QuickInfoPopoverLayout.layout(
                        for: info,
                        availableWidth: proxy.size.width,
                        showsGoToDefinitionHint: onGoToDefinition != nil
                    )
                    let size = CGSize(width: layout.width, height: min(layout.height, proxy.size.height))
                    let origin = EditorPopoverPlacement.place(
                        anchor: quickInfoController.anchorRect,
                        size: size,
                        in: proxy.size
                    )
                    documentation(info, layout: layout, height: size.height)
                    .offset(x: origin.x, y: origin.y)
                }

                if hasSignature, !hasCompletion, !hasQuickInfo, let completionController {
                    let anchor = completionController.anchorRect
                    let width = min(QuickInfoPopoverLayout.maximumWidth, proxy.size.width)
                    let above = anchor.minY > 90
                    SignatureHelpPopoverView(controller: completionController.signatureHelp)
                        .frame(maxWidth: width, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(height: 0, alignment: above ? .bottomLeading : .topLeading)
                        .offset(
                            x: max(0, min(anchor.minX, proxy.size.width - width)),
                            y: above ? anchor.minY - EditorPopoverPlacement.gap : anchor.maxY + EditorPopoverPlacement.gap
                        )
                }

                if hasCompletion, let completionController {
                    let metrics = CompletionPopoverView.Metrics(
                        receiver: completionController.receiver, items: completionController.items,
                        maxRows: CompletionPopoverLayout.maxVisibleRows, viewport: proxy.size
                    )
                    let size = metrics.size
                    let origin = EditorPopoverPlacement.place(
                        anchor: completionController.anchorRect, size: size, in: proxy.size
                    )
                    let right = origin.x + size.width + EditorPopoverPlacement.gap
                    let leftRoom = origin.x - EditorPopoverPlacement.gap
                    let rightRoom = proxy.size.width - right
                    let useLeft = rightRoom < QuickInfoPopoverLayout.methodBaseWidth && leftRoom > rightRoom
                    let room = useLeft ? leftRoom : rightRoom
                    if !hasQuickInfo, room >= 200, let info = completionController.selectedInfo {
                        let panel = QuickInfoPopoverLayout.layout(for: info, availableWidth: room)
                        let height = min(panel.height, proxy.size.height)
                        documentation(info, layout: panel, height: height)
                            .offset(x: useLeft ? origin.x - panel.width - EditorPopoverPlacement.gap : right,
                                    y: min(origin.y, proxy.size.height - height))
                    }
                    CompletionPopoverView(
                        controller: completionController,
                        onSelect: { index in
                            completionController.select(index: index)
                        },
                        onAccept: { index in
                            completionController.select(index: index)
                            if let onAcceptCompletion {
                                onAcceptCompletion(index)
                            } else {
                                _ = completionController.accept()
                            }
                        }
                    )
                    .measured(metrics)
                    .offset(x: origin.x, y: origin.y)
                }
            }
        }
        .allowsHitTesting(hasQuickInfo || hasCompletion || hasSignature)
    }

    @ViewBuilder
    private func documentation(_ info: QuickInfo, layout: QuickInfoPopoverLayout, height: CGFloat) -> some View {
        let view = QuickInfoPopoverView(info: info, layout: layout, onGoToDefinition: onGoToDefinition)
        if layout.height > height {
            ScrollView { view }.frame(width: layout.width, height: height)
        } else {
            view
        }
    }
}
