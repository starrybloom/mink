import MinkDesignSystem
import SwiftUI

struct SignatureHelpPopoverView: View {
    let controller: SignatureHelpController

    var body: some View {
        let signatures = controller.signatures
        let index = controller.selected
        if signatures.indices.contains(index) {
            let signature = signatures[index]
            let active = Text(verbatim: signature.parameter).bold().foregroundStyle(MinkPalette.link.color)
            HStack(spacing: 8) {
                if signatures.count > 1 {
                    Button { controller.cycle(-1) } label: {
                        Image(systemName: "chevron.up")
                    }
                    .accessibilityLabel("Previous overload")
                    Text("\(index + 1) of \(signatures.count)")
                        .font(Font(LspPopoverFonts.ui12Regular))
                        .foregroundStyle(MinkPalette.sub.color)
                        .fixedSize()
                    Button { controller.cycle(1) } label: {
                        Image(systemName: "chevron.down")
                    }
                    .accessibilityLabel("Next overload")
                }
                Text("\(signature.before)\(active)\(signature.after)")
                    .font(Font(LspPopoverFonts.mono13Medium))
                    .accessibilityValue(signature.parameter)
            }
            .buttonStyle(.plain)
            .foregroundStyle(MinkPalette.ink.color)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(MinkPalette.rail.color, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(MinkPalette.line.color) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("editor.signatureHelp.popover")
        }
    }
}
