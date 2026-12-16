import Foundation
import MinkDesignSystem
import SwiftUI
import Testing

private final class ActionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    func increment() {
        lock.withLock { storage += 1 }
    }

    var count: Int {
        lock.withLock { storage }
    }
}

@Suite("Mink control states and icon catalog")
struct ControlStateTests {
    @Test func interactionStatesAreAllPresentAndDistinct() {
        let expected: [MinkInteractionState] = [
            .ordinary,
            .hovered,
            .pressed,
            .selected,
            .selectedUnfocused,
            .focused,
            .selectedAndFocused,
            .inactiveWindow,
            .disabled,
        ]
        #expect(MinkInteractionState.allCases.count == expected.count)
        #expect(Set(MinkInteractionState.allCases) == Set(expected))

        let appearances = expected.map(\.appearance)
        #expect(Set(appearances).count == expected.count, "Every state must have a distinct appearance")

        let signatures = Set(expected.map { state in
            [
                state.appearance.fill?.lightHex ?? "-",
                state.appearance.fill?.darkHex ?? "-",
                state.appearance.border?.lightHex ?? "-",
                state.appearance.border?.darkHex ?? "-",
                String(state.appearance.fillOpacity),
                String(state.appearance.contentOpacity),
                String(state.appearance.showsFocusRing),
                String(state.appearance.allowsHover),
                String(state.appearance.allowsActivation),
                String(state.appearance.isEnabled),
            ].joined(separator: "|")
        })
        #expect(signatures.count == expected.count)
    }

    @Test func interactionStateSemanticsAndVisualRoles() {
        #expect(MinkInteractionState.ordinary.isEnabled)
        #expect(!MinkInteractionState.ordinary.isSelected)
        #expect(!MinkInteractionState.ordinary.isFocused)
        #expect(!MinkInteractionState.ordinary.isPressed)
        #expect(!MinkInteractionState.ordinary.isHovered)
        #expect(!MinkInteractionState.ordinary.isInactiveWindow)
        #expect(!MinkInteractionState.ordinary.showsFocusRing)
        #expect(MinkInteractionState.ordinary.appearance.fill == nil)
        #expect(MinkInteractionState.ordinary.appearance.contentOpacity == 1)

        #expect(MinkInteractionState.hovered.isHovered)
        #expect(MinkInteractionState.hovered.appearance.fill == MinkPalette.hoverHighlightFill)
        #expect(MinkInteractionState.hovered.appearance.allowsHover)

        #expect(MinkInteractionState.pressed.isPressed)
        #expect(MinkInteractionState.pressed.appearance.contentOpacity < MinkInteractionState.hovered.appearance.contentOpacity)

        #expect(MinkInteractionState.selected.isSelected)
        #expect(!MinkInteractionState.selected.isFocused)
        #expect(MinkInteractionState.selected.appearance.fill == MinkPalette.selection)
        #expect(MinkInteractionState.selected.appearance.fillOpacity == 1)
        #expect(!MinkInteractionState.selected.showsFocusRing)

        #expect(MinkInteractionState.selectedUnfocused.isSelected)
        #expect(!MinkInteractionState.selectedUnfocused.isFocused)
        #expect(
            MinkInteractionState.selectedUnfocused.appearance.fillOpacity
                < MinkInteractionState.selected.appearance.fillOpacity
        )
        #expect(
            MinkInteractionState.selectedUnfocused.appearance
                != MinkInteractionState.selected.appearance
        )

        #expect(MinkInteractionState.focused.isFocused)
        #expect(!MinkInteractionState.focused.isSelected)
        #expect(MinkInteractionState.focused.showsFocusRing)
        #expect(MinkInteractionState.focused.appearance.border == MinkPalette.focusRing)

        #expect(MinkInteractionState.selectedAndFocused.isSelected)
        #expect(MinkInteractionState.selectedAndFocused.isFocused)
        #expect(MinkInteractionState.selectedAndFocused.showsFocusRing)
        #expect(MinkInteractionState.selectedAndFocused.appearance.fill == MinkPalette.selection)
        #expect(MinkInteractionState.selectedAndFocused.appearance.border == MinkPalette.focusRing)

        #expect(MinkInteractionState.inactiveWindow.isInactiveWindow)
        #expect(MinkInteractionState.inactiveWindow.isEnabled)
        #expect(!MinkInteractionState.inactiveWindow.allowsHover)
        #expect(MinkInteractionState.inactiveWindow.appearance.contentOpacity < 1)

        #expect(!MinkInteractionState.disabled.isEnabled)
        #expect(!MinkInteractionState.disabled.allowsActivation)
        #expect(!MinkInteractionState.disabled.allowsHover)
        #expect(!MinkInteractionState.disabled.showsFocusRing)
        #expect(
            MinkInteractionState.disabled.appearance.contentOpacity
                < MinkInteractionState.inactiveWindow.appearance.contentOpacity
        )
        for state in MinkInteractionState.allCases where state != .disabled {
            #expect(state.isEnabled)
            #expect(state.allowsActivation)
        }
    }

    @Test @MainActor func controlActionInvokesOnceWhenEnabledAndIgnoresDisabled() {
        let counter = ActionCounter()
        let enabled = MinkControlAction(isEnabled: true) {
            counter.increment()
        }
        #expect(enabled.perform() == true)
        #expect(counter.count == 1)

        let disabled = MinkControlAction(isEnabled: false) {
            counter.increment()
        }
        #expect(disabled.perform() == false)
        #expect(disabled.perform() == false)
        #expect(counter.count == 1)

        let disabledByState = MinkControlAction(state: .disabled) {
            counter.increment()
        }
        #expect(disabledByState.perform() == false)
        #expect(counter.count == 1)

        let enabledByState = MinkControlAction(state: .ordinary) {
            counter.increment()
        }
        #expect(enabledByState.perform() == true)
        #expect(counter.count == 2)

        let focusedByState = MinkControlAction(state: .focused) {
            counter.increment()
        }
        #expect(focusedByState.perform() == true)
        #expect(counter.count == 3)
    }

    @Test func iconCatalogResolvesAllPencilIconsWithoutMissingSymbols() throws {
        let raw = try SpecFixture.loadIconPaths()
        let icons = try #require(raw["icons"] as? [String: [String: Any]])
        let customPaths = try #require(raw["customPaths"] as? [String: [String: Any]])

        #expect(icons.count == 113)
        #expect(customPaths.count == 7)
        #expect(MinkIconName.allCatalogIcons.count == 113)
        #expect(MinkIconName.allCustomPathIcons.count == 7)

        for (key, value) in icons {
            let name = try #require(MinkIconName(catalogKey: key), "Unmapped catalog key \(key)")
            #expect(name.catalogKey == key)
            let definition = MinkIcon.definition(for: name)
            #expect(definition.paths.count == 1)
            let pathSource = try #require(definition.paths.first)
            #expect(!pathSource.isEmpty)

            let expectedWidth = SpecFixture.number(value["width"])
            let expectedHeight = SpecFixture.number(value["height"])
            #expect(abs(definition.width - expectedWidth) < 0.001)
            #expect(abs(definition.height - expectedHeight) < 0.001)
            #expect(definition.kind == .fill)

            let parsed = MinkSVGPathParser.path(from: pathSource)
            let box = parsed.cgPath.boundingBoxOfPath
            #expect(box.width > 0 || box.height > 0, "Empty geometry for \(key)")
            #expect(!parsed.cgPath.isEmpty, "Empty path for \(key)")

            let rendered = try #require(
                definition.path(in: CGRect(x: 0, y: 0, width: 18, height: 18)),
                "Nil rendered path for \(key)"
            )
            #expect(!rendered.cgPath.isEmpty, "Empty rendered geometry for \(key)")

            if let rotation = (value["bakedPencilRotation"] as? NSNumber)?.intValue {
                #expect(definition.bakedPencilRotation == rotation, "Rotation metadata for \(key)")
            } else {
                #expect(definition.bakedPencilRotation == nil, "Unexpected rotation for \(key)")
            }
        }

        for (name, value) in customPaths {
            let icon = try #require(MinkIconName(customPathName: name), "Unmapped custom path \(name)")
            #expect(icon.customPathName == name)
            let definition = MinkIcon.definition(for: icon)
            let geometry = try #require(value["geometry"] as? String)
            let viewBox = try #require(value["viewBox"] as? [NSNumber])
            #expect(viewBox.count == 4)
            #expect(definition.viewBox == CGRect(
                x: viewBox[0].doubleValue,
                y: viewBox[1].doubleValue,
                width: viewBox[2].doubleValue,
                height: viewBox[3].doubleValue
            ))
            let parsed = MinkSVGPathParser.path(from: geometry)
            #expect(!parsed.cgPath.isEmpty, "Empty custom path for \(name)")
            let box = parsed.cgPath.boundingBoxOfPath
            #expect(box.width > 0 || box.height > 0, "Degenerate custom geometry for \(name)")
        }

        let csharp = MinkIcon.definition(for: .csharp)
        #expect(csharp.kind == .glyph("C#"))
        #expect(csharp.accessibilityLabel == "C#")

        let rotatedCount = MinkIconName.allCases.filter { name in
            MinkIcon.definition(for: name).bakedPencilRotation != nil
        }.count
        #expect(rotatedCount == 10)
        #expect(MinkIcon.definition(for: .files).bakedPencilRotation == 90)
        #expect(MinkIcon.definition(for: .bookmark).bakedPencilRotation == -90)
    }

    @Test func svgPathParserHandlesEveryCommandRelativeAndAbsolute() {
        let commands = """
        M10 10 L20 10 H30 V20 C40 20 45 25 45 30 S50 40 55 40 \
        Q60 45 65 40 T75 40 A5 5 0 0 1 80 45 a5 5 0 0 0 5 5 Z \
        m-5 -5 l2 2 h2 v2 c1 1 2 2 3 3 s1 1 2 2 q1 1 2 2 t2 2 a2 2 0 0 1 2 2 z
        """
        let path = MinkSVGPathParser.path(from: commands)
        #expect(!path.cgPath.isEmpty)
        let box = path.cgPath.boundingBoxOfPath
        #expect(box.width > 0)
        #expect(box.height > 0)

        let compact = MinkSVGPathParser.path(from: "M1 2h2v14h-2z m5 0l11 7-11 7z")
        #expect(!compact.cgPath.isEmpty)
        let compactBox = compact.cgPath.boundingBoxOfPath
        #expect(compactBox.width > 0)
        #expect(compactBox.height > 0)
    }

    @Test @MainActor func iconViewExposesAccessibilityLabelAndDecorativeHiding() {
        let labeled = MinkIcon(.plus, accessibilityLabel: "Add")
        #expect(labeled.accessibilityLabel == "Add")
        #expect(!labeled.isDecorative)

        let decorative = MinkIcon(.plus)
        #expect(decorative.accessibilityLabel == nil)
        #expect(decorative.isDecorative)

        let rotatedOverride = MinkIcon(.files, appliesBakedRotation: false)
        #expect(rotatedOverride.name == .files)
        #expect(!rotatedOverride.appliesBakedRotation)

        let rotatedDefault = MinkIcon(.files)
        #expect(rotatedDefault.appliesBakedRotation)
    }
}
