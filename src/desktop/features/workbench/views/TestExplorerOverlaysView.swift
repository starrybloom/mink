import MinkDesignSystem
import SwiftUI

/// Modal overlays hosted above the workbench for Test Explorer:
/// 1. Ambiguous parameterized selection confirmation (`SmQ4r` / `iBiq0`, `#110`)
/// 2. Open Declaration disambiguation chooser (`IiCRN` / `Te6zF`, `#114`)
@MainActor
public struct TestExplorerOverlaysView: View {
    @Bindable private var viewModel: WorkbenchViewModel

    public init(viewModel: WorkbenchViewModel) {
        self.viewModel = viewModel
    }

    private var controller: TestExplorerController {
        viewModel.testExplorerController
    }

    public var hasActiveOverlay: Bool {
        controller.pendingAmbiguity != nil || controller.pendingDeclarationChooser != nil
    }

    public var body: some View {
        if hasActiveOverlay {
            ZStack {
                Rectangle()
                    .fill(MinkPalette.dialogScrim.color)
                    .ignoresSafeArea()
                    .onTapGesture { dismissActiveOverlay() }
                    .accessibilityHidden(true)

                if let chooser = controller.pendingDeclarationChooser {
                    TestDeclarationChooserOverlay(
                        chooser: chooser,
                        onSelect: { candidate in
                            Task {
                                await controller.selectDeclarationCandidate(candidate, in: viewModel)
                            }
                        },
                        onDismiss: {
                            controller.dismissDeclarationChooser()
                        }
                    )
                } else if let ambiguity = controller.pendingAmbiguity {
                    TestAmbiguityModalOverlay(
                        ambiguity: ambiguity,
                        onCancel: {
                            controller.dismissAmbiguity()
                        },
                        onConfirmBroadenedRun: {
                            controller.confirmBroadenedParameterizedRun()
                        }
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onExitCommand { dismissActiveOverlay() }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityIdentifier("workbench.tests.overlays")
        }
    }

    private func dismissActiveOverlay() {
        if controller.pendingDeclarationChooser != nil {
            controller.dismissDeclarationChooser()
        } else if controller.pendingAmbiguity != nil {
            controller.dismissAmbiguity()
        }
    }
}

// MARK: - Ambiguous Parameterized Selection Modal (`SmQ4r`, #110)

@MainActor
private struct TestAmbiguityModalOverlay: View {
    let ambiguity: TestRunAmbiguity
    let onCancel: () -> Void
    let onConfirmBroadenedRun: () -> Void

    private var caseCount: Int {
        max(2, ambiguity.matchingTestIDs.count)
    }

    private var explanationText: String {
        let trimmed = ambiguity.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return "\(ambiguity.runner.displayName) applies runner filters to the test method. Running one [InlineData] case would execute all \(caseCount) cases in \(ambiguity.methodName)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                MinkIcon(.triangleAlert, size: 18, tint: MinkPalette.warn.color)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 5) {
                    Text("Can't run a single data row")
                        .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .accessibilityIdentifier("workbench.tests.ambiguity.title")

                    Text(explanationText)
                        .font(MinkTypography.font(size: 13, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Selected test case")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)

                Text(ambiguity.selectedDisplayName)
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .monospaced))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(2)

                Text("Available runner filter: method only · no per-row filter")
                    .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.canvas.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )

            HStack(spacing: 8) {
                Button(action: onCancel) {
                    Text("Cancel")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.canvas.color)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.link.color)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Cancel")
                .accessibilityIdentifier("workbench.tests.ambiguity.cancel")

                Button(action: onConfirmBroadenedRun) {
                    Text("Run all \(caseCount) cases")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                        .padding(.horizontal, 14)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(MinkPalette.canvas.color)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Run all \(caseCount) cases")
                .accessibilityIdentifier("workbench.tests.ambiguity.confirm")

                Spacer(minLength: 0)
            }

            Text("Nothing runs unless you explicitly choose Run all \(caseCount) cases.")
                .font(MinkTypography.font(size: 11, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
        }
        .padding(18)
        .frame(width: 420)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(MinkPalette.dialogSurface.color)
                .shadow(color: .black.opacity(0.26), radius: 14, y: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workbench.tests.ambiguity.modal")
    }
}

// MARK: - Open Declaration Disambiguation Chooser (`IiCRN` / `gESmV`, #114)

@MainActor
private struct TestDeclarationChooserOverlay: View {
    let chooser: TestDeclarationChooserState
    let onSelect: (TestDeclarationCandidate) -> Void
    let onDismiss: () -> Void

    @State private var selectedIndex = 0
    @State private var hoveredIndex: Int?
    @FocusState private var isFocused: Bool

    private var safeIndex: Int {
        guard !chooser.candidates.isEmpty else { return 0 }
        return min(max(0, selectedIndex), chooser.candidates.count - 1)
    }

    private var selectedCandidate: TestDeclarationCandidate? {
        guard chooser.candidates.indices.contains(safeIndex) else { return nil }
        return chooser.candidates[safeIndex]
    }

    private var matchCountLabel: String {
        let count = chooser.candidates.count
        return "\(count) \(count == 1 ? "match" : "matches")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(chooser.title)
                    .font(MinkTypography.font(size: 14, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("workbench.tests.declarationChooser.title")

                Spacer(minLength: 6)

                Text(matchCountLabel)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .accessibilityIdentifier("workbench.tests.declarationChooser.count")
            }
            .padding(.horizontal, 12)
            .frame(height: 34)

            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    VStack(spacing: 2) {
                        ForEach(Array(chooser.candidates.enumerated()), id: \.offset) { index, candidate in
                            candidateRow(candidate, index: index)
                                .id(index)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
                }
                .frame(maxHeight: min(CGFloat(max(1, chooser.candidates.count)) * 40 + 6, 240))
                .onChange(of: safeIndex) { _, newValue in
                    reader.scrollTo(newValue)
                }
            }

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)

            previewPane

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)

            Text("↑↓  Navigate       Return  Open       Escape  Cancel")
                .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.sub.color)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 26, alignment: .leading)
        }
        .frame(width: 460)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.rail.color)
                .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .onAppear {
            selectedIndex = 0
            isFocused = true
        }
        .onKeyPress(.downArrow) {
            moveSelection(1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(-1)
            return .handled
        }
        .onKeyPress(.return) {
            if let candidate = selectedCandidate {
                onSelect(candidate)
            }
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(chooser.title), \(matchCountLabel)")
        .accessibilityIdentifier("workbench.tests.declarationChooser")
    }

    private func moveSelection(_ delta: Int) {
        guard !chooser.candidates.isEmpty else { return }
        let count = chooser.candidates.count
        selectedIndex = (safeIndex + delta + count) % count
    }

    private func candidateRow(_ candidate: TestDeclarationCandidate, index: Int) -> some View {
        let isSelected = index == safeIndex
        let isHovered = hoveredIndex == index && !isSelected

        return Button {
            selectedIndex = index
            onSelect(candidate)
        } label: {
            HStack(spacing: 8) {
                MinkIcon(.squareFunction, size: 14, tint: MinkPalette.type.color)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1) {
                    Text(candidate.signature)
                        .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                        .foregroundStyle(MinkPalette.ink.color)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text(candidate.displayLocation)
                        .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 38, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(
                        isSelected
                            ? MinkPalette.selection.color
                            : (isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isSelected ? MinkPalette.link.color : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredIndex = index
            } else if hoveredIndex == index {
                hoveredIndex = nil
            }
        }
        .accessibilityLabel("\(candidate.signature), \(candidate.displayLocation)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("workbench.tests.declarationChooser.row.\(index)")
    }

    @ViewBuilder
    private var previewPane: some View {
        if let candidate = selectedCandidate {
            let lines = candidate.previewLines.isEmpty
                ? [candidate.signature]
                : Array(candidate.previewLines.prefix(3))
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(lines.enumerated()), id: \.offset) { offset, line in
                    let lineNum = candidate.line + offset
                    HStack(spacing: 10) {
                        Text("\(lineNum)")
                            .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                            .foregroundStyle(MinkPalette.sub.color)
                            .frame(minWidth: 26, alignment: .trailing)
                        Text(line)
                            .font(MinkTypography.font(size: 13, weight: .regular, family: .monospaced))
                            .foregroundStyle(offset == 0 ? MinkPalette.method.color : MinkPalette.code.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(MinkPalette.console.color)
            .accessibilityIdentifier("workbench.tests.declarationChooser.preview")
        }
    }
}
