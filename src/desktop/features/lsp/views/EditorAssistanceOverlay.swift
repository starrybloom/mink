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
                    let size = QuickInfoPopoverView.size(for: info)
                    let origin = EditorPopoverPlacement.place(
                        anchor: quickInfoController.anchorRect,
                        size: size,
                        in: proxy.size
                    )
                    QuickInfoPopoverView(
                        info: info,
                        onGoToDefinition: onGoToDefinition
                    )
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
                    let size = CompletionPopoverView.size(
                        itemCount: completionController.items.count
                    )
                    let origin = EditorPopoverPlacement.place(
                        anchor: completionController.anchorRect,
                        size: size,
                        in: proxy.size
                    )
                    if !hasQuickInfo, let info = completionController.selectedInfo {
                        let panel = QuickInfoPopoverView.size(for: info)
                        let right = origin.x + size.width + EditorPopoverPlacement.gap
                        let left = origin.x - panel.width - EditorPopoverPlacement.gap
                        if right + panel.width <= proxy.size.width || left >= 0 {
                            QuickInfoPopoverView(info: info)
                                .offset(x: right + panel.width <= proxy.size.width ? right : left,
                                        y: min(origin.y, max(0, proxy.size.height - panel.height)))
                        }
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
                    .offset(x: origin.x, y: origin.y)
                }
            }
        }
        .allowsHitTesting(hasQuickInfo || hasCompletion || hasSignature)
    }
}
