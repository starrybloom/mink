import Foundation
import MinkDesignSystem
import SwiftUI

/// Pure grouping and adapter-capability gating helpers for Exception Settings (#121).
public enum DebugExceptionSettingsSupport {
    public static let clrCategoryName = "Common Language Runtime Exceptions"

    public struct ExceptionCategoryGroup: Identifiable, Sendable, Equatable {
        public let id: String
        public let category: String
        public let rules: [ExceptionRule]

        public var thrownCount: Int {
            rules.filter(\.breakWhenThrown).count
        }

        public var userUnhandledCount: Int {
            rules.filter(\.breakOnUserUnhandled).count
        }

        public init(category: String, rules: [ExceptionRule]) {
            self.id = category
            self.category = category
            self.rules = rules
        }
    }

    public static func groupRules(_ rules: [ExceptionRule]) -> [ExceptionCategoryGroup] {
        let grouped = Dictionary(grouping: rules, by: { $0.category.isEmpty ? clrCategoryName : $0.category })
        let sortedCategories = grouped.keys.sorted { lhs, rhs in
            if lhs == clrCategoryName { return true }
            if rhs == clrCategoryName { return false }
            return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
        }
        return sortedCategories.map { category in
            let sortedRules = (grouped[category] ?? []).sorted {
                $0.exceptionType.localizedCaseInsensitiveCompare($1.exceptionType) == .orderedAscending
            }
            return ExceptionCategoryGroup(category: category, rules: sortedRules)
        }
    }

    public static func canToggleThrown(_ capabilities: ExceptionCapabilities?) -> Bool {
        guard let capabilities, capabilities.isKnown else { return true }
        return capabilities.supportsThrown
    }

    public static func canToggleUserUnhandled(_ capabilities: ExceptionCapabilities?) -> Bool {
        guard let capabilities, capabilities.isKnown else { return true }
        return capabilities.supportsUserUnhandled
    }

    public static func canTogglePerType(_ capabilities: ExceptionCapabilities?) -> Bool {
        guard let capabilities, capabilities.isKnown else { return true }
        return capabilities.supportsPerTypeFilters
    }

    public static func canAddCustomExceptions(_ capabilities: ExceptionCapabilities?) -> Bool {
        guard let capabilities, capabilities.isKnown else { return true }
        return capabilities.supportsPerTypeFilters
    }

    public static func capabilityBannerMessage(for capabilities: ExceptionCapabilities?) -> String? {
        guard let capabilities, capabilities.isKnown else { return nil }
        guard !capabilities.supportsThrown || !capabilities.supportsUserUnhandled || !capabilities.supportsPerTypeFilters else {
            return nil
        }
        let explanation = capabilities.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explanation.isEmpty {
            return explanation
        }
        return "The active debug adapter supports a limited set of exception break granularities."
    }
}

/// Visual Studio–fidelity Exception Settings tool window (`yP6CO` / `UALDY`, #121).
@MainActor
public struct DebugExceptionSettingsView: View {
    @Bindable private var controller: DebugController
    @State private var isAddingException = false
    @State private var newExceptionType = ""
    @State private var collapsedCategories: Set<String> = []
    @State private var hoveredRuleID: String?

    public init(controller: DebugController) {
        self.controller = controller
    }

    private var capabilities: ExceptionCapabilities? {
        controller.exceptionCapabilities
    }

    private var canToggleThrown: Bool {
        DebugExceptionSettingsSupport.canToggleThrown(capabilities)
            && DebugExceptionSettingsSupport.canTogglePerType(capabilities)
    }

    private var canToggleUserUnhandled: Bool {
        DebugExceptionSettingsSupport.canToggleUserUnhandled(capabilities)
            && DebugExceptionSettingsSupport.canTogglePerType(capabilities)
    }

    private var canAddCustom: Bool {
        DebugExceptionSettingsSupport.canAddCustomExceptions(capabilities)
    }

    private var groups: [DebugExceptionSettingsSupport.ExceptionCategoryGroup] {
        DebugExceptionSettingsSupport.groupRules(controller.filteredExceptionRules)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            MinkHairlineDivider()

            if isAddingException {
                addCustomExceptionBar
                if let error = controller.exceptionAddError {
                    Text(error)
                        .font(MinkTypography.font(for: .meta))
                        .foregroundStyle(MinkPalette.fail.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                        .background(MinkPalette.rail.color)
                        .accessibilityIdentifier("debug.exceptions.addError")
                }
                MinkHairlineDivider()
            }

            if let banner = DebugExceptionSettingsSupport.capabilityBannerMessage(for: capabilities) {
                capabilityBanner(banner)
                MinkHairlineDivider()
            }

            columnHeader
            MinkHairlineDivider()

            if groups.isEmpty {
                emptyState
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(groups) { group in
                            categoryHeader(group)
                            if !collapsedCategories.contains(group.category) {
                                ForEach(group.rules) { rule in
                                    ruleRow(rule)
                                }
                            }
                        }
                    }
                }
            }
        }
        .background(MinkPalette.canvas.color)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.exceptions.view")
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button {
                isAddingException.toggle()
                if !isAddingException { newExceptionType = "" }
            } label: {
                HStack(spacing: 4) {
                    MinkIcon(
                        .plus,
                        size: 12,
                        tint: canAddCustom ? MinkPalette.ink.color : MinkPalette.checkpointDisabledText.color
                    )
                    Text("Add")
                        .font(MinkTypography.font(for: .label))
                        .foregroundStyle(canAddCustom ? MinkPalette.ink.color : MinkPalette.checkpointDisabledText.color)
                }
                .padding(.horizontal, 6)
                .frame(height: 22)
            }
            .buttonStyle(.plain)
            .disabled(!canAddCustom)
            .help(canAddCustom ? "Add custom exception type" : "Per-type exception filtering is disabled by the debug adapter")
            .accessibilityIdentifier("debug.exceptions.addButton")

            Button {
                controller.restoreDefaultExceptionRules()
            } label: {
                HStack(spacing: 4) {
                    MinkIcon(.rotateCcw, size: 12, tint: MinkPalette.ink.color)
                    Text("Restore Defaults")
                        .font(MinkTypography.font(for: .label))
                        .foregroundStyle(MinkPalette.ink.color)
                }
                .padding(.horizontal, 6)
                .frame(height: 22)
            }
            .buttonStyle(.plain)
            .help("Restore default exception settings")
            .accessibilityIdentifier("debug.exceptions.restoreDefaults")

            Rectangle()
                .fill(MinkPalette.line.color)
                .frame(width: 1, height: 14)
                .accessibilityHidden(true)

            HStack(spacing: 5) {
                MinkIcon(.search, size: 12, tint: MinkPalette.sub.color)
                TextField("Search exceptions", text: $controller.exceptionSearchQuery)
                    .textFieldStyle(.plain)
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.ink.color)
                    .accessibilityIdentifier("debug.exceptions.search")

                if !controller.exceptionSearchQuery.isEmpty {
                    Button {
                        controller.exceptionSearchQuery = ""
                    } label: {
                        MinkIcon(.x, size: 11, tint: MinkPalette.sub.color)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .frame(maxWidth: 240)
            .background(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .fill(MinkPalette.filterFieldBackground.color)
            )
            .overlay(
                RoundedRectangle(cornerRadius: MinkMetrics.searchFieldCornerRadius)
                    .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
            )

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .frame(height: MinkTypography.toolHeaderHeight + 4)
        .background(MinkPalette.bar.color)
    }

    private var addCustomExceptionBar: some View {
        HStack(spacing: 8) {
            TextField("e.g. System.InvalidOperationException", text: $newExceptionType)
                .textFieldStyle(.plain)
                .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(MinkPalette.controlFace.color)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(MinkPalette.controlBorder.color, lineWidth: 1)
                )
                .onSubmit {
                    submitCustomException()
                }
                .accessibilityIdentifier("debug.exceptions.addField")

            Button("Add Exception") {
                submitCustomException()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(newExceptionType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !canAddCustom)

            Button("Cancel") {
                isAddingException = false
                newExceptionType = ""
                controller.exceptionAddError = nil
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MinkPalette.rail.color)
    }

    private func submitCustomException() {
        let trimmed = newExceptionType.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, canAddCustom else { return }
        controller.addCustomExceptionRule(trimmed) { added in
            guard added else { return }
            newExceptionType = ""
            isAddingException = false
        }
    }

    private func capabilityBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            MinkIcon(.info, size: 13, tint: MinkPalette.warn.color)
            Text(message)
                .font(MinkTypography.font(for: .meta))
                .foregroundStyle(MinkPalette.ink.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MinkPalette.homeMissingCardFill.color)
        .accessibilityIdentifier("debug.exceptions.capabilityBanner")
    }

    // MARK: - Table

    private var columnHeader: some View {
        HStack(spacing: 0) {
            Text("Exception Type")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(MinkPalette.sub.color)
                .padding(.horizontal, 8)
                .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

            headerDivider

            Text("Break When Thrown")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(
                    DebugExceptionSettingsSupport.canToggleThrown(capabilities)
                        ? MinkPalette.sub.color
                        : MinkPalette.checkpointDisabledText.color
                )
                .padding(.horizontal, 8)
                .frame(width: 136, alignment: .center)

            headerDivider

            Text("User-Unhandled")
                .font(MinkTypography.font(for: .sectionHeader))
                .foregroundStyle(
                    DebugExceptionSettingsSupport.canToggleUserUnhandled(capabilities)
                        ? MinkPalette.sub.color
                        : MinkPalette.checkpointDisabledText.color
                )
                .padding(.horizontal, 8)
                .frame(width: 120, alignment: .center)
        }
        .frame(height: 24)
        .background(MinkPalette.bar.color)
    }

    private var headerDivider: some View {
        Rectangle()
            .fill(MinkPalette.line.color)
            .frame(width: 1, height: 14)
            .accessibilityHidden(true)
    }

    /// Only for adapters that cannot filter per type: one pair of checkboxes sets the category (#846).
    private var showsCategoryToggles: Bool {
        !DebugExceptionSettingsSupport.canTogglePerType(capabilities)
    }

    private func categoryHeader(_ group: DebugExceptionSettingsSupport.ExceptionCategoryGroup) -> some View {
        HStack(spacing: 12) {
            categoryDisclosure(group)
            if showsCategoryToggles {
                categoryToggle(group, title: "Thrown", isOn: group.rules.allSatisfy(\.breakWhenThrown),
                               enabled: DebugExceptionSettingsSupport.canToggleThrown(capabilities)) { value in
                    (value, group.rules.allSatisfy(\.breakOnUserUnhandled))
                }
                categoryToggle(group, title: "User-unhandled", isOn: group.rules.allSatisfy(\.breakOnUserUnhandled),
                               enabled: DebugExceptionSettingsSupport.canToggleUserUnhandled(capabilities)) { value in
                    (group.rules.allSatisfy(\.breakWhenThrown), value)
                }
                .padding(.trailing, 8)
            }
        }
        .background(MinkPalette.rail.color)
    }

    private func categoryToggle(
        _ group: DebugExceptionSettingsSupport.ExceptionCategoryGroup,
        title: String,
        isOn: Bool,
        enabled: Bool,
        values: @escaping (Bool) -> (thrown: Bool, userUnhandled: Bool)
    ) -> some View {
        Toggle(title, isOn: Binding(
            get: { isOn },
            set: {
                let next = values($0)
                controller.setExceptionCategory(
                    group.category, breakWhenThrown: next.thrown, breakOnUserUnhandled: next.userUnhandled)
            }
        ))
        .toggleStyle(.checkbox)
        .font(MinkTypography.font(for: .meta))
        .disabled(!enabled)
        .accessibilityLabel("\(group.category): break when \(title.lowercased())")
        .accessibilityIdentifier("debug.exceptions.group.\(group.category).\(title.lowercased())")
    }

    private func categoryDisclosure(_ group: DebugExceptionSettingsSupport.ExceptionCategoryGroup) -> some View {
        let isCollapsed = collapsedCategories.contains(group.category)
        return Button {
            if isCollapsed {
                collapsedCategories.remove(group.category)
            } else {
                collapsedCategories.insert(group.category)
            }
        } label: {
            HStack(spacing: 6) {
                MinkIcon(
                    isCollapsed ? .chevronRight : .chevronDown,
                    size: 11,
                    tint: MinkPalette.sub.color
                )
                Text(group.category)
                    .font(MinkTypography.font(for: .groupHeading))
                    .foregroundStyle(MinkPalette.ink.color)
                Text("(\(group.rules.count))")
                    .font(MinkTypography.font(for: .meta))
                    .foregroundStyle(MinkPalette.sub.color)
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 8)
            .frame(height: 25)
            .background(MinkPalette.rail.color)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("debug.exceptions.group.\(group.category)")
    }

    private func ruleRow(_ rule: ExceptionRule) -> some View {
        let isHovered = hoveredRuleID == rule.id
        return HStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(rule.exceptionType)
                    .font(MinkTypography.font(size: 12, weight: .regular, family: .monospaced))
                    .foregroundStyle(MinkPalette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if rule.isCustom {
                    Text("Custom")
                        .font(MinkTypography.font(for: .badge))
                        .foregroundStyle(MinkPalette.accent.color)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 3)
                                .fill(MinkPalette.accent.color.opacity(0.14))
                        )
                }

                Spacer(minLength: 4)

                if rule.isCustom && canAddCustom {
                    Button {
                        controller.removeCustomExceptionRule(rule.exceptionType)
                    } label: {
                        MinkIcon(.x, size: 11, tint: MinkPalette.sub.color)
                    }
                    .buttonStyle(.plain)
                    .help("Remove custom exception")
                    .accessibilityLabel("Remove \(rule.exceptionType)")
                }
            }
            .padding(.leading, 24)
            .padding(.trailing, 8)
            .frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)

            Toggle(
                isOn: Binding(
                    get: { rule.breakWhenThrown },
                    set: { newValue in
                        controller.setExceptionRule(
                            exceptionType: rule.exceptionType,
                            breakWhenThrown: newValue,
                            breakOnUserUnhandled: rule.breakOnUserUnhandled
                        )
                    }
                )
            ) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!canToggleThrown)
            .frame(width: 136, alignment: .center)
            .accessibilityLabel("Break when \(rule.exceptionType) is thrown")
            .accessibilityIdentifier("debug.exceptions.thrown.\(rule.exceptionType)")

            Toggle(
                isOn: Binding(
                    get: { rule.breakOnUserUnhandled },
                    set: { newValue in
                        controller.setExceptionRule(
                            exceptionType: rule.exceptionType,
                            breakWhenThrown: rule.breakWhenThrown,
                            breakOnUserUnhandled: newValue
                        )
                    }
                )
            ) {
                EmptyView()
            }
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!canToggleUserUnhandled)
            .frame(width: 120, alignment: .center)
            .accessibilityLabel("Break when \(rule.exceptionType) is user-unhandled")
            .accessibilityIdentifier("debug.exceptions.unhandled.\(rule.exceptionType)")
        }
        .frame(minHeight: 24)
        .background(isHovered ? MinkPalette.hoverHighlightFill.color : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering in
            hoveredRuleID = hovering ? rule.id : (hoveredRuleID == rule.id ? nil : hoveredRuleID)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("debug.exceptions.row.\(rule.exceptionType)")
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            MinkIcon(.shieldAlert, size: 20, tint: MinkPalette.muted.color)
            Text(controller.exceptionSearchQuery.isEmpty ? "No exception rules loaded" : "No matching exception types")
                .font(MinkTypography.font(for: .control))
                .foregroundStyle(MinkPalette.ink.color)
            Text(
                controller.exceptionSearchQuery.isEmpty
                    ? "Attach or launch a .NET debugger session to configure exception break rules."
                    : "Try a different search filter or clear the search box."
            )
            .font(MinkTypography.font(for: .meta))
            .foregroundStyle(MinkPalette.sub.color)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}
