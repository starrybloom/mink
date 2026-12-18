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

                if hasCompletion, let completionController {
                    let size = CompletionPopoverView.size(
                        itemCount: completionController.items.count
                    )
                    let origin = EditorPopoverPlacement.place(
                        anchor: completionController.anchorRect,
                        size: size,
                        in: proxy.size
                    )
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
        .allowsHitTesting(hasQuickInfo || hasCompletion)
    }
}
