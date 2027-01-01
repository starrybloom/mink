import Foundation
import MinkDesignSystem
import SwiftUI

/// Modal sheet for attaching the .NET debugger to a running local process
/// (#117, matching Pencil `p21zgV`/`TKFXZ` and `GXaTP`/`efIqy`).
@MainActor
public struct DebugAttachProcessSheetView: View {
    public enum SortColumn: String, CaseIterable, Identifiable, Sendable {
        case name
        case pid
        case commandLine
        case architecture
        case runtime

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .name: return "Process Name"
            case .pid: return "PID"
            case .commandLine: return "Command Line / Arguments"
            case .architecture: return "Architecture"
            case .runtime: return "Runtime"
            }
        }
    }

    @Bindable private var controller: DebugController
    public let onDismiss: (() -> Void)?
    @State private var selectedPID: UInt32?
    @State private var sortColumn: SortColumn = .name
    @State private var sortAscending: Bool = true

    public init(
        controller: DebugController,
        initialSelectedPID: UInt32? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.controller = controller
        self.onDismiss = onDismiss
        self._selectedPID = State(initialValue: initialSelectedPID)
    }

    public static func sortProcesses(
        _ processes: [LocalProcessInfo],
        by column: SortColumn,
        ascending: Bool
    ) -> [LocalProcessInfo] {
        processes.sorted { lhs, rhs in
            let comparison: ComparisonResult
            switch column {
            case .name:
                comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            case .pid:
                comparison = lhs.pid == rhs.pid ? .orderedSame : (lhs.pid < rhs.pid ? .orderedAscending : .orderedDescending)
            case .commandLine:
                comparison = lhs.commandLine.localizedCaseInsensitiveCompare(rhs.commandLine)
            case .architecture:
                comparison = lhs.architecture.localizedCaseInsensitiveCompare(rhs.architecture)
            case .runtime:
                if lhs.isDotnet == rhs.isDotnet {
                    comparison = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                } else {
                    comparison = lhs.isDotnet ? .orderedDescending : .orderedAscending
                }
            }
            if comparison == .orderedSame {
                return lhs.pid < rhs.pid
            }
            return ascending ? (comparison == .orderedAscending) : (comparison == .orderedDescending)
        }
    }

    private var sortedProcesses: [LocalProcessInfo] {
        Self.sortProcesses(controller.filteredProcesses, by: sortColumn, ascending: sortAscending)
    }

    private var selectedProcess: LocalProcessInfo? {
        guard let selectedPID else { return nil }
        return sortedProcesses.first { $0.pid == selectedPID }
            ?? controller.processList.first { $0.pid == selectedPID }
    }

    private var canAttach: Bool {
        selectedProcess != nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            filterBar
            if let errorMessage = controller.attachErrorMessage, !errorMessage.isEmpty {
                attachErrorBanner(errorMessage)
            }
            processTable
            footer
        }
        .padding(18)
        .frame(minWidth: 700, idealWidth: 760, maxWidth: 860, minHeight: 460, idealHeight: 520)
        .background(
            RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                .fill(MinkPalette.dialogSurface.color)
        )
        .overlay(
            RoundedRectangle(cornerRadius: MinkMetrics.dialogCornerRadius, style: .continuous)
                .strokeBorder(MinkPalette.dialogBorder.color, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.24), radius: 22, x: 0, y: 10)
        .onExitCommand {
            dismiss()
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Attach to Process")
        .accessibilityIdentifier("debug.attach.sheet")
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            MinkIcon(.link, size: 19, appliesBakedRotation: false, tint: MinkPalette.link.color)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Attach to Process")
                    .font(MinkTypography.font(size: 16, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("debug.attach.title")

                Text("Select a local process to debug. Same-named processes are distinguished by PID and command line arguments.")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Button {
                dismiss()
            } label: {
                MinkIcon(.x, size: 14, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close (Esc)")
            .accessibilityLabel("Close Attach to Process")
            .accessibilityIdentifier("debug.attach.close")
        }
    }

    // MARK: - Filter Bar

    private var filterBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                MinkIcon(.search, size: 13.5, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                    .accessibilityHidden(true)

                TextField(
                    "",
                    text: $controller.processSearchQuery,
                    prompt: Text("Filter by process name, PID, arguments, or architecture")
                        .font(MinkTypography.font(size: 12.5, weight: .regular, family: .ui))
                        .foregroundStyle(MinkPalette.sub.color)
                )
                .textFieldStyle(.plain)
                .font(MinkTypography.font(size: 12.5, weight: .regular, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
                .accessibilityLabel("Filter processes")
                .accessibilityIdentifier("debug.attach.search")

                if !controller.processSearchQuery.isEmpty {
                    Button {
                        controller.processSearchQuery = ""
                    } label: {
                        MinkIcon(.x, size: 12, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Clear process filter")
                    .accessibilityLabel("Clear process filter")
                    .accessibilityIdentifier("debug.attach.search.clear")
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(MinkPalette.canvas.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(MinkPalette.line.color, lineWidth: 1)
            )

            Toggle(isOn: $controller.processFilterDotNetOnly) {
                Text(".NET processes only")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
            }
            .toggleStyle(.checkbox)
            .onChange(of: controller.processFilterDotNetOnly) { _, _ in
                controller.refreshProcesses()
            }
            .help("Show only .NET runtime processes, or turn off to show all local processes")
            .accessibilityLabel(".NET processes only")
            .accessibilityValue(controller.processFilterDotNetOnly ? "On" : "Off")
            .accessibilityIdentifier("debug.attach.dotnetOnly")

            Button {
                controller.refreshProcesses()
            } label: {
                HStack(spacing: 5) {
                    MinkIcon(.refreshCw, size: 12, appliesBakedRotation: false, tint: MinkPalette.ink.color)
                        .accessibilityHidden(true)
                    Text("Refresh")
                        .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                        .foregroundStyle(MinkPalette.ink.color)
                }
                .padding(.horizontal, 10)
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
            .help("Refresh running process list")
            .accessibilityLabel("Refresh processes")
            .accessibilityIdentifier("debug.attach.refresh")
        }
    }

    // MARK: - Inline Error Banner

    private func attachErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            MinkIcon(.triangleAlert, size: 16, appliesBakedRotation: false, tint: MinkPalette.fail.color)
                .padding(.top, 1)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("Attach failed")
                    .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                Text(message)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.fail.color.opacity(0.13))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.fail.color.opacity(0.35), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Attach failed: \(message)")
        .accessibilityIdentifier("debug.attach.errorBanner")
    }

    // MARK: - Sortable Process Table

    private var processTable: some View {
        VStack(spacing: 0) {
            tableHeader
            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(height: 1)
                .accessibilityHidden(true)

            if sortedProcesses.isEmpty {
                emptyTableState
            } else {
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(sortedProcesses.enumerated()), id: \.element.pid) { index, process in
                            if index > 0 {
                                Rectangle()
                                    .fill(MinkPalette.hairline.color)
                                    .frame(height: 1)
                                    .accessibilityHidden(true)
                            }
                            processRow(process)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 240, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(MinkPalette.canvas.color)
        )
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(MinkPalette.line.color, lineWidth: 1)
        )
    }

    private var tableHeader: some View {
        HStack(spacing: 8) {
            sortHeaderButton(.name, width: 132)
            sortHeaderButton(.pid, width: 64)
            sortHeaderButton(.commandLine, width: nil)
            sortHeaderButton(.architecture, width: 84)
            sortHeaderButton(.runtime, width: 78)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(MinkPalette.bar.color)
    }

    private func sortHeaderButton(_ column: SortColumn, width: CGFloat?) -> some View {
        let isSorted = sortColumn == column
        return Button {
            if sortColumn == column {
                sortAscending.toggle()
            } else {
                sortColumn = column
                sortAscending = true
            }
        } label: {
            HStack(spacing: 4) {
                Text(column.title)
                    .font(MinkTypography.font(size: 11, weight: .semibold, family: .ui))
                    .foregroundStyle(isSorted ? MinkPalette.ink.color : MinkPalette.sub.color)
                    .lineLimit(1)
                if isSorted {
                    MinkIcon(
                        sortAscending ? .chevronUp : .chevronDown,
                        size: 10,
                        appliesBakedRotation: false,
                        tint: MinkPalette.link.color
                    )
                    .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            .frame(width: width, alignment: .leading)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort by \(column.title)")
        .accessibilityValue(isSorted ? (sortAscending ? "Ascending" : "Descending") : "Not sorted")
        .accessibilityIdentifier("debug.attach.sort.\(column.rawValue)")
    }

    private func processRow(_ process: LocalProcessInfo) -> some View {
        let isSelected = selectedPID == process.pid
        let primaryColor = isSelected ? MinkPalette.onSelected.color : MinkPalette.ink.color
        let secondaryColor = isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color

        return Button {
            selectedPID = process.pid
        } label: {
            HStack(spacing: 8) {
                Text(process.name)
                    .font(MinkTypography.font(size: 12, weight: .semibold, family: .ui))
                    .foregroundStyle(primaryColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 132, alignment: .leading)

                Text(verbatim: String(process.pid))
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(secondaryColor)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(width: 64, alignment: .leading)

                Text(process.commandLine.isEmpty ? "—" : process.commandLine)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .monospaced))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text(process.architecture.isEmpty ? "—" : process.architecture)
                    .font(MinkTypography.font(size: 11.5, weight: .regular, family: .ui))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                    .frame(width: 84, alignment: .leading)

                runtimeBadge(isDotnet: process.isDotnet, isSelected: isSelected)
                    .frame(width: 78, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isSelected ? MinkPalette.selection.color : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                selectedPID = process.pid
                attachSelectedProcess()
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(verbatim: "\(process.name), PID \(String(process.pid)), \(process.isDotnet ? ".NET" : "Native"), \(process.architecture), \(process.commandLine)")
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("debug.attach.row.\(process.pid)")
    }

    private func runtimeBadge(isDotnet: Bool, isSelected: Bool) -> some View {
        let tint: Color = isDotnet
            ? MinkPalette.pass.color
            : (isSelected ? MinkPalette.onSelectedSecondary.color : MinkPalette.sub.color)
        return HStack(spacing: 3) {
            MinkIcon(
                isDotnet ? .circleCheck : .circleMinus,
                size: 10,
                appliesBakedRotation: false,
                tint: tint
            )
            .accessibilityHidden(true)
            Text(isDotnet ? ".NET" : "Other")
                .font(MinkTypography.font(size: 10.5, weight: .semibold, family: .ui))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 6)
        .frame(height: 18)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(tint.opacity(0.14))
        )
    }

    private var emptyTableState: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 16)
            MinkIcon(.search, size: 22, appliesBakedRotation: false, tint: MinkPalette.sub.color)
                .accessibilityHidden(true)
            Text(controller.processFilterDotNetOnly ? "No matching .NET processes found" : "No matching processes found")
                .font(MinkTypography.font(size: 13, weight: .semibold, family: .ui))
                .foregroundStyle(MinkPalette.ink.color)
            if controller.processFilterDotNetOnly {
                Button("Show all processes") {
                    controller.processFilterDotNetOnly = false
                    controller.refreshProcesses()
                }
                .buttonStyle(.plain)
                .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                .foregroundStyle(MinkPalette.link.color)
                .accessibilityIdentifier("debug.attach.showAll")
            }
            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.attach.emptyState")
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if let process = selectedProcess {
                Text(verbatim: "Selected: \(process.name) (PID \(String(process.pid)))")
                    .font(MinkTypography.font(size: 12, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("debug.attach.selectionSummary")
            } else {
                Text("\(sortedProcesses.count) \(sortedProcesses.count == 1 ? "process" : "processes") listed")
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .ui))
                    .foregroundStyle(MinkPalette.sub.color)
                    .accessibilityIdentifier("debug.attach.selectionSummary")
            }

            Spacer(minLength: 8)

            Button {
                dismiss()
            } label: {
                Text("Cancel")
                    .font(MinkTypography.font(size: 12.5, weight: .medium, family: .ui))
                    .foregroundStyle(MinkPalette.ink.color)
                    .padding(.horizontal, 14)
                    .frame(height: MinkMetrics.dialogButtonHeight)
                    .background(
                        RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                            .fill(MinkPalette.dialogButtonFill.color)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                            .strokeBorder(MinkPalette.controlBorder.color, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Cancel")
            .accessibilityIdentifier("debug.attach.cancel")

            Button {
                attachSelectedProcess()
            } label: {
                Text("Attach")
                    .font(MinkTypography.font(size: 12.5, weight: .semibold, family: .ui))
                    .foregroundStyle(MinkPalette.onPrimary.color)
                    .padding(.horizontal, 16)
                    .frame(height: MinkMetrics.dialogButtonHeight)
                    .background(
                        RoundedRectangle(cornerRadius: MinkMetrics.dialogButtonCornerRadius, style: .continuous)
                            .fill(MinkPalette.dialogPrimaryButtonFill.color)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canAttach)
            .opacity(canAttach ? 1 : 0.45)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel("Attach to selected process")
            .accessibilityIdentifier("debug.attach.confirm")
        }
    }

    private func attachSelectedProcess() {
        guard let process = selectedProcess else { return }
        controller.attachToProcess(pid: process.pid, processName: process.name)
    }

    private func dismiss() {
        controller.dismissAttachProcessDialog()
        onDismiss?()
    }
}
