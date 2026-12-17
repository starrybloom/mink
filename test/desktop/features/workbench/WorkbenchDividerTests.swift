import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

@Suite("Workbench divider resizing (#795)")
@MainActor
struct WorkbenchDividerResizeTests {
    @Test("An adjustment blocked by the editor minimum preserves the preferred sidebar width")
    func constrainedPreference() {
        let model = SampleHarborWorkspace.makeViewModel(for: .debug)
        model.setSidebarWidth(320)
        let divider = WorkbenchPanelDivider.sidebar(model, width: 240)
        divider.applySize(250)
        #expect(model.sidebarWidth == 320)
        divider.applySize(230)
        #expect(model.sidebarWidth == 230)
    }

    @Test("Divider coordinator allows one active adjustment and interrupts the previous one")
    func coordinatorSerializesSessions() {
        let coordinator = WorkbenchDividerCoordinator()
        var cancelled: [WorkbenchDividerKind] = []

        let sidebarToken = coordinator.begin(kind: .sidebar) {
            cancelled.append(.sidebar)
        }
        #expect(coordinator.hasActiveDivider)
        #expect(coordinator.activeKind == .sidebar)

        // Starting another divider synchronously cancels the first before the
        // new session can capture its starting size.
        let inspectorToken = coordinator.begin(kind: .inspector) {
            cancelled.append(.inspector)
        }
        #expect(cancelled == [.sidebar])
        #expect(coordinator.activeKind == .inspector)

        // A stale token from the interrupted session cannot end the new one.
        coordinator.end(kind: .sidebar, token: sidebarToken)
        #expect(coordinator.hasActiveDivider)
        #expect(coordinator.activeKind == .inspector)

        coordinator.end(kind: .inspector, token: inspectorToken)
        #expect(!coordinator.hasActiveDivider)
        #expect(coordinator.activeKind == nil)

        // Ending a finished session is a harmless no-op.
        coordinator.end(kind: .inspector, token: inspectorToken)
        #expect(!coordinator.hasActiveDivider)
    }

    @Test("Cancelling the active divider invokes its restore handler once")
    func coordinatorCancelActiveRestoresOriginal() {
        let coordinator = WorkbenchDividerCoordinator()
        var cancelCount = 0

        coordinator.begin(kind: .bottomPanel) {
            cancelCount += 1
        }
        #expect(coordinator.hasActiveDivider)

        coordinator.cancelActive()
        #expect(cancelCount == 1)
        #expect(!coordinator.hasActiveDivider)

        coordinator.cancelActive()
        #expect(cancelCount == 1)
    }

    @Test("Every divider kind exposes a stable accessible identity")
    func dividerKindsExposeAccessibleIdentity() {
        #expect(WorkbenchDividerKind.sidebar.accessibilityIdentifier == "workbench.sidebar.divider")
        #expect(WorkbenchDividerKind.inspector.accessibilityIdentifier == "workbench.properties.divider")
        #expect(WorkbenchDividerKind.bottomPanel.accessibilityIdentifier == "workbench.bottomPanel.divider")

        let labels = [
            WorkbenchDividerKind.sidebar.accessibilityLabel,
            WorkbenchDividerKind.inspector.accessibilityLabel,
            WorkbenchDividerKind.bottomPanel.accessibilityLabel,
        ]
        #expect(labels.allSatisfy { $0.localizedCaseInsensitiveContains("divider") })
        #expect(Set(labels).count == 3)
        #expect(WorkbenchDividerKind.keyboardStep == 10)
    }
}

extension DesktopAppKitTestSuite {
    @Suite("Workbench divider accessibility (#795)")
    @MainActor
    struct WorkbenchDividerAccessibilityTests {
        private let dividerIdentifiers: Set<String> = [
            "workbench.sidebar.divider",
            "workbench.properties.divider",
            "workbench.bottomPanel.divider",
        ]

        @Test("Live Workbench exposes three accessible dividers and removes collapsed ones")
        func dividersExposeIdentityAndDisappearWhenCollapsed() throws {
            let vm = SampleHarborWorkspace.makeViewModel(for: .debug)
            vm.isSidebarVisible = true
            vm.isInspectorVisible = true
            vm.bottomPanelVisible = true
            vm.setSidebarWidth(264)
            vm.setInspectorWidth(264)
            vm.setBottomPanelHeight(201)

            let elements = AccessibilityAuditHelper.audit(
                WorkbenchView(viewModel: vm),
                size: MinkMetrics.workbenchWindowSize
            )
            let byIdentifier = Dictionary(
                elements.compactMap { element -> (String, AccessibleElementSnapshot)? in
                    guard let identifier = element.identifier else { return nil }
                    return (identifier, element)
                },
                uniquingKeysWith: { first, _ in first }
            )

            let sidebar = try #require(byIdentifier["workbench.sidebar.divider"])
            #expect(sidebar.label?.localizedCaseInsensitiveContains("sidebar") == true)
            #expect(sidebar.value?.contains("264") == true)

            let inspector = try #require(byIdentifier["workbench.properties.divider"])
            #expect(inspector.label?.localizedCaseInsensitiveContains("properties") == true)
            #expect(inspector.value?.contains("264") == true)

            let bottomPanel = try #require(byIdentifier["workbench.bottomPanel.divider"])
            #expect(bottomPanel.label?.localizedCaseInsensitiveContains("bottom") == true)
            #expect(bottomPanel.value?.contains("201") == true)
            AccessibilityAuditHelper.drainMainRunLoopStop()

            vm.selectedLeftRailTab = .git
            vm.selectedRightRailTab = .outline
            let otherTools = AccessibilityAuditHelper.audit(
                WorkbenchView(viewModel: vm),
                size: MinkMetrics.workbenchWindowSize
            )
            #expect(dividerIdentifiers.isSubset(of: Set(otherTools.compactMap(\.identifier))))
            AccessibilityAuditHelper.drainMainRunLoopStop()

            vm.toggleSidebar()
            vm.toggleInspector()
            vm.toggleBottomPanel()

            let collapsedElements = AccessibilityAuditHelper.audit(
                WorkbenchView(viewModel: vm),
                size: MinkMetrics.workbenchWindowSize
            )
            let collapsedIdentifiers = Set(collapsedElements.compactMap(\.identifier))
            #expect(collapsedIdentifiers.isDisjoint(with: dividerIdentifiers))
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }

        @Test("Checkpoint Output panel keeps its bottom divider adjustable and keyboard reachable")
        func checkpointOutputExposesBottomDivider() throws {
            let vm = WorkbenchCheckpointFixtures.makeViewModel()
            vm.isSidebarVisible = true
            vm.isInspectorVisible = false
            vm.bottomPanelVisible = true
            vm.bottomPanelHeight = WorkbenchViewModel.checkpointBottomPanelHeight
            vm.activeBottomPanelTab = .build

            let elements = AccessibilityAuditHelper.audit(
                WorkbenchView(
                    viewModel: vm,
                    statusStripHeight: MinkMetrics.checkpointStatusStripHeight,
                    usesCheckpointChrome: true
                ),
                size: MinkMetrics.checkpointWorkbenchWindowSize
            )

            let bottomPanel = try #require(elements.first { $0.identifier == "workbench.bottomPanel.divider" })
            #expect(bottomPanel.label?.localizedCaseInsensitiveContains("bottom") == true)
            #expect(bottomPanel.value?.contains("190") == true)
            AccessibilityAuditHelper.drainMainRunLoopStop()
        }
    }
}
