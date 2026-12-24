import MinkDesignSystem
import SwiftUI

/// Target, configuration & framework picker popover (`wzErn`, #92) and the
/// framework reset notice banner (`i0friy`, #92).
@MainActor
public struct BuildRunTargetPickerView: View {
    @Bindable private var buildRun: BuildRunController
    public let maxHeight: CGFloat

    public init(buildRun: BuildRunController, maxHeight: CGFloat = 440) {
        self.buildRun = buildRun
        self.maxHeight = maxHeight
    }

    private var configuration: BuildConfiguration {
        buildRun.selection?.configuration ?? .debug
    }

    private var selectedTarget: BuildRunTarget? {
        buildRun.selectedTarget
    }

    private var selectedTargetKey: String? {
        selectedTarget?.id ?? buildRun.selection?.targetID
    }

    private func isSelected(_ target: BuildRunTarget) -> Bool {
        selectedTargetKey == target.id || selectedTargetKey == target.path
    }

    private var solutions: [BuildRunTarget] {
        buildRun.targets.filter { $0.kind == .solution }
    }

    private var runnableProjects: [BuildRunTarget] {
        buildRun.targets.filter { $0.kind == .project && $0.isRunnable }
    }

    private var libraries: [BuildRunTarget] {
        buildRun.targets.filter { $0.kind == .project && !$0.isRunnable }
    }

    private var restoreLabel: String {
        if let target = selectedTarget {
            return "Restore \(target.name)"
        }
        return "Restore Dependencies"
    }

    private var summaryText: String {
        guard let target = selectedTarget else { return "Select a target" }
        let framework = buildRun.selection?.framework
        switch target.kind {
        case .solution:
            return "Build \(target.name) · \(configuration.title)"
        case .project:
            let verb = target.isRunnable ? "Run" : "Build"
            if let framework, !framework.isEmpty {
                return "\(verb) \(target.name) · \(framework) · \(configuration.title)"
            }
            return "\(verb) \(target.name) · \(configuration.title)"
        }
    }

    public var body: some View {
        let listMaxHeight = max(100, maxHeight - 82)
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .vertical) {
                targetListContent
                ScrollView(.vertical) {
                    targetListContent
                }
                .frame(height: listMaxHeight)
            }
            .frame(maxHeight: listMaxHeight)
            divider
            restoreRow
            summaryRow
        }
        .padding(.vertical, 6)
        .frame(width: 320, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(MinkPalette.rail.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 14, x: 0, y: 6)
        .onExitCommand {
            buildRun.dismissTargetPicker()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("buildRun.targetPicker")
    }

    private var targetListContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(solutions) { target in
                targetRow(target, detail: "Solution · Build all", isRunnableRow: false)
            }
            ForEach(runnableProjects) { target in
                runnableRow(target)
                if isSelected(target) {
                    frameworkRows(for: target)
                }
            }
            if (!solutions.isEmpty || !runnableProjects.isEmpty) && !libraries.isEmpty {
                divider
            }
            ForEach(libraries) { target in
                libraryRow(target)
                if isSelected(target) {
                    frameworkRows(for: target)
                }
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(height: 1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .accessibilityHidden(true)
    }

    private func targetRow(_ target: BuildRunTarget, detail: String, isRunnableRow: Bool) -> some View {
        let selected = isSelected(target)
        return Button {
            buildRun.selectTarget(id: target.id)
        } label: {
            HStack(spacing: 8) {
                MinkIcon(
                    .layers,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)
                MinkCrispText(
                    target.name,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 8)
                MinkCrispText(
                    detail,
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .accessibilityLabel("\(target.name), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("buildRun.targetPicker.target.\(target.name)")
    }

    private func runnableRow(_ target: BuildRunTarget) -> some View {
        let selected = isSelected(target)
        return Button {
            buildRun.selectTarget(id: target.id)
        } label: {
            HStack(spacing: 8) {
                MinkIcon(
                    selected ? .circleCheck : .box,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: selected ? MinkPalette.link.color : MinkPalette.sub.color
                )
                .accessibilityHidden(true)
                MinkCrispText(
                    target.name,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 8)
                MinkIcon(
                    .play,
                    size: 11,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.pass.color
                )
                .accessibilityHidden(true)
                MinkCrispText(
                    "Runnable",
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.pass.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .accessibilityLabel("\(target.name), Runnable")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("buildRun.targetPicker.target.\(target.name)")
    }

    private func libraryRow(_ target: BuildRunTarget) -> some View {
        let selected = isSelected(target)
        let detail = target.unavailableReason ?? "Library · not runnable"
        return Button {
            buildRun.selectTarget(id: target.id)
        } label: {
            HStack(spacing: 8) {
                MinkIcon(
                    .box,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.sub.color
                )
                .accessibilityHidden(true)
                MinkCrispText(
                    target.name,
                    size: 12,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 8)
                MinkCrispText(
                    detail,
                    size: 10,
                    weight: .regular,
                    color: MinkPalette.sub.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .accessibilityLabel("\(target.name), \(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("buildRun.targetPicker.target.\(target.name)")
    }

    private func rowBackground(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(selected ? MinkPalette.selection.color : Color.clear)
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(selected ? MinkPalette.link.color : Color.clear, lineWidth: 1)
            )
    }

    private func frameworkRows(for target: BuildRunTarget) -> some View {
        let selectedFramework = buildRun.selection?.framework
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(target.frameworks, id: \.self) { framework in
                let isCurrent = selectedFramework == framework
                Button {
                    buildRun.selectFramework(framework)
                } label: {
                    HStack(spacing: 7) {
                        MinkIcon(
                            .check,
                            size: 11,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.link.color
                        )
                        .opacity(isCurrent ? 1 : 0)
                        .accessibilityHidden(true)
                        MinkCrispText(
                            framework,
                            size: 11,
                            weight: .regular,
                            family: .monospaced,
                            color: MinkPalette.ink.color,
                            lineLimit: 1,
                            accessibilityHidden: true
                        )
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 24)
                    .padding(.trailing, 8)
                    .frame(height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(framework)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .accessibilityIdentifier("buildRun.targetPicker.framework.\(framework)")
            }
        }
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private var restoreRow: some View {
        Button {
            buildRun.requestRestore()
            buildRun.dismissTargetPicker()
        } label: {
            HStack(spacing: 8) {
                MinkIcon(
                    .refreshCw,
                    size: 13,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.link.color
                )
                .accessibilityHidden(true)
                MinkCrispText(
                    restoreLabel,
                    size: 12,
                    weight: .medium,
                    color: MinkPalette.ink.color,
                    lineLimit: 1,
                    accessibilityHidden: true
                )
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .accessibilityLabel(restoreLabel)
        .accessibilityIdentifier("buildRun.targetPicker.restore")
    }

    private var summaryRow: some View {
        let isRunnable = selectedTarget?.kind == .project && selectedTarget?.isRunnable == true
        return HStack(spacing: 7) {
            MinkIcon(
                isRunnable ? .play : .hammer,
                size: 11,
                accessibilityLabel: nil,
                appliesBakedRotation: false,
                tint: MinkPalette.sub.color
            )
            .accessibilityHidden(true)
            MinkCrispText(
                summaryText,
                size: 11,
                weight: .medium,
                color: MinkPalette.ink.color,
                horizontalAlignment: .leading,
                lineLimit: 1,
                accessibilityHidden: true
            )
            Spacer(minLength: 6)
            if selectedTarget != nil {
                MinkIcon(
                    .check,
                    size: 12,
                    accessibilityLabel: nil,
                    appliesBakedRotation: false,
                    tint: MinkPalette.pass.color
                )
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summaryText)
        .accessibilityIdentifier("buildRun.targetPicker.summary")
    }
}

/// Framework reset notice banner (`i0friy`, #92).
@MainActor
public struct FrameworkResetNoticeBanner: View {
    @Bindable private var buildRun: BuildRunController
    public let maxHeight: CGFloat

    public init(buildRun: BuildRunController, maxHeight: CGFloat = 440) {
        self.buildRun = buildRun
        self.maxHeight = maxHeight
    }

    public var body: some View {
        if let notice = buildRun.frameworkResetNotice {
            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(MinkPalette.rail.color)

                HStack(spacing: 8) {
                    MinkIcon(
                        .info,
                        size: 15,
                        accessibilityLabel: nil,
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                    .accessibilityHidden(true)

                    MinkCrispText(
                        notice,
                        size: 13,
                        weight: .regular,
                        color: MinkPalette.ink.color,
                        horizontalAlignment: .leading,
                        lineLimit: 1,
                        truncationMode: .tail
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        buildRun.dismissFrameworkResetNotice()
                    } label: {
                        MinkIcon(
                            .x,
                            size: 13,
                            accessibilityLabel: nil,
                            appliesBakedRotation: false,
                            tint: MinkPalette.sub.color
                        )
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss framework reset notice")
                    .accessibilityIdentifier("buildRun.frameworkResetBanner.dismiss")
                }
                .padding(.leading, 17)
                .padding(.trailing, 7)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 31)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(MinkPalette.line.color)
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("buildRun.frameworkResetBanner")
        }
    }
}
