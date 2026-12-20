import AppKit
import Foundation
import MinkDesignSystem

extension WorkbenchDiagnosticSeverity {
    /// Underline ink matching the Issues panel severity tint (`#58`).
    var markerUnderlineColor: NSColor {
        switch self {
        case .error:
            return MinkPalette.fail.dynamicNSColor
        case .warning:
            return MinkPalette.warn.dynamicNSColor
        case .info:
            return MinkPalette.link.dynamicNSColor
        }
    }
}

// #58: Inline diagnostic markers are presented through layout-manager
// temporary attributes, NSView tooltips, and accessibility annotations only.
// Text storage and the undo stack are never touched.
extension NativeDocumentTextView {
    // MARK: - Updating markers

    func updateDiagnosticMarkers(
        diagnostics: [WorkbenchDiagnostic],
        documentId: String,
        documentPath: String?,
        fileName: String
    ) {
        if diagnosticMarkerState.documentId != documentId {
            diagnosticMarkerState.reset(documentId: documentId)
            setDiagnosticMarkers([])
        }
        let markers = diagnosticMarkerState.update(
            documentId: documentId,
            diagnostics: diagnostics,
            documentPath: documentPath,
            fileName: fileName,
            textProvider: { [weak self] in
                guard let self else { return "" as NSString }
                return self.textStorage?.mutableString ?? (self.string as NSString)
            }
        )
        setDiagnosticMarkers(markers)
    }

    /// Retires all marks because the text changed since they were resolved.
    ///
    /// Text storage edits can shift temporary attributes to new character
    /// offsets, so clearing only the originally recorded ranges can leave a
    /// stale underline on newly typed text. Removing the temporary underline
    /// keys across the current text guarantees no stale mark survives; the
    /// bracket highlight is then recomputed.
    func invalidateDiagnosticTextRevision() {
        diagnosticMarkerState.invalidateText()
        guard !diagnosticMarkers.isEmpty || !appliedDiagnosticRanges.isEmpty else {
            return
        }
        diagnosticMarkers = []
        clearAllDiagnosticTemporaryAttributes()
        removeDiagnosticToolTip()
        refreshBracketHighlight()
        needsDisplay = true
    }

    private func setDiagnosticMarkers(_ markers: [WorkbenchDiagnosticMarker]) {
        let needsToolTipTag = !markers.isEmpty && diagnosticToolTipTag == nil
        guard markers != diagnosticMarkers || needsToolTipTag else { return }
        clearDiagnosticMarkerAttributes()
        diagnosticMarkers = markers
        applyDiagnosticMarkerUnderlines()
        // Clearing/applying marker ranges may have removed bracket temporary
        // attributes that overlapped; restore the bracket highlight and let it
        // reapply marker underlines on top where ranges still overlap.
        refreshBracketHighlight()
        installDiagnosticToolTipIfNeeded()
        needsDisplay = true
    }

    // MARK: - Temporary underline

    /// Re-applies marker underlines after another temporary-attribute pass
    /// (such as bracket highlighting) may have removed overlapping attributes.
    func applyDiagnosticMarkerUnderlines() {
        guard let layoutManager, !diagnosticMarkers.isEmpty else {
            appliedDiagnosticRanges = []
            return
        }
        let length = textStorage?.length ?? 0
        var ranges: [NSRange] = []
        ranges.reserveCapacity(diagnosticMarkers.count)
        for marker in diagnosticMarkers {
            let range = marker.characterRange
            guard range.length > 0, range.location >= 0, range.location < length else {
                continue
            }
            let clamped = NSRange(
                location: range.location,
                length: min(range.length, length - range.location)
            )
            layoutManager.addTemporaryAttribute(
                .underlineStyle,
                value: NSUnderlineStyle.single.rawValue,
                forCharacterRange: clamped
            )
            layoutManager.addTemporaryAttribute(
                .underlineColor,
                value: marker.severity.markerUnderlineColor,
                forCharacterRange: clamped
            )
            ranges.append(clamped)
        }
        appliedDiagnosticRanges = ranges
    }

    private func clearDiagnosticMarkerAttributes() {
        if let layoutManager {
            let length = textStorage?.length ?? 0
            for range in Self.mergedRanges(appliedDiagnosticRanges) {
                guard range.location < length else { continue }
                let clamped = NSRange(
                    location: range.location,
                    length: min(range.length, length - range.location)
                )
                layoutManager.removeTemporaryAttribute(
                    .underlineStyle,
                    forCharacterRange: clamped
                )
                layoutManager.removeTemporaryAttribute(
                    .underlineColor,
                    forCharacterRange: clamped
                )
            }
        }
        appliedDiagnosticRanges = []
    }

    /// Removes diagnostic underline temporary attributes after text storage
    /// coordinates may have shifted under an edit.
    private func clearAllDiagnosticTemporaryAttributes() {
        if let layoutManager {
            let length = textStorage?.length ?? 0
            if length > 0 {
                let range = NSRange(location: 0, length: length)
                layoutManager.removeTemporaryAttribute(
                    .underlineStyle,
                    forCharacterRange: range
                )
                layoutManager.removeTemporaryAttribute(
                    .underlineColor,
                    forCharacterRange: range
                )
            }
        }
        appliedDiagnosticRanges = []
    }

    /// Sorts and merges overlapping ranges so attribute removal touches each
    /// covered UTF-16 span once.
    static func mergedRanges(_ ranges: [NSRange]) -> [NSRange] {
        let sorted = ranges
            .filter { $0.length > 0 && $0.location != NSNotFound }
            .sorted { lhs, rhs in
                if lhs.location != rhs.location { return lhs.location < rhs.location }
                return lhs.length < rhs.length
            }
        var merged: [NSRange] = []
        merged.reserveCapacity(sorted.count)
        for range in sorted {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSUnionRange(last, range)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    // MARK: - Tooltip

    func installDiagnosticToolTipIfNeeded() {
        guard !diagnosticMarkers.isEmpty else {
            removeDiagnosticToolTip()
            return
        }
        guard diagnosticToolTipTag == nil || diagnosticToolTipBounds != bounds else {
            return
        }
        removeDiagnosticToolTip()
        // One owner queried with the pointer location keeps tooltip metadata
        // out of text storage; the hovered marker is resolved against layout.
        diagnosticToolTipTag = addToolTip(bounds, owner: self, userData: nil)
        diagnosticToolTipBounds = bounds
    }

    func removeDiagnosticToolTip() {
        if let tag = diagnosticToolTipTag {
            removeToolTip(tag)
            diagnosticToolTipTag = nil
        }
        diagnosticToolTipBounds = .zero
    }

    /// Keeps the hover region aligned after wrapping, zoom, or document resize.
    func updateDiagnosticToolTipBoundsIfNeeded() {
        guard diagnosticToolTipTag != nil, diagnosticToolTipBounds != bounds else {
            return
        }
        removeDiagnosticToolTip()
        installDiagnosticToolTipIfNeeded()
    }

    /// Returns the marker under a point in view coordinates, if any.
    func diagnosticMarker(atViewPoint point: NSPoint) -> WorkbenchDiagnosticMarker? {
        guard !diagnosticMarkers.isEmpty,
              let layoutManager, let container = textContainer,
              layoutManager.numberOfGlyphs > 0 else {
            return nil
        }
        layoutManager.ensureLayout(for: container)
        let origin = textContainerOrigin
        let containerPoint = CGPoint(
            x: point.x - origin.x,
            y: point.y - origin.y
        )
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: container,
            fractionOfDistanceThroughGlyph: nil
        )
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let glyphRect = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyphIndex, length: 1),
            in: container
        )
        let lineRect = layoutManager.lineFragmentRect(
            forGlyphAt: glyphIndex,
            effectiveRange: nil
        )
        guard containerPoint.x >= glyphRect.minX,
              containerPoint.x <= glyphRect.maxX,
              containerPoint.y >= lineRect.minY,
              containerPoint.y <= lineRect.maxY else {
            return nil
        }
        let characterIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return diagnosticMarker(containingCharacterIndex: characterIndex)
    }

    func diagnosticMarker(
        containingCharacterIndex index: Int
    ) -> WorkbenchDiagnosticMarker? {
        diagnosticMarkers.first { marker in
            marker.characterRange.location <= index
                && index < NSMaxRange(marker.characterRange)
        }
    }

    // MARK: - Accessibility

    /// The marker covering the caret or selection, used to surface its message
    /// when keyboard/VoiceOver focus is in the marked range.
    func diagnosticMarkerForAccessibilityFocus() -> WorkbenchDiagnosticMarker? {
        guard !diagnosticMarkers.isEmpty else { return nil }
        let selection = selectedRange()
        if selection.length == 0 {
            return diagnosticMarker(containingCharacterIndex: selection.location)
        }
        return diagnosticMarkers.first { marker in
            NSIntersectionRange(marker.characterRange, selection).length > 0
        }
    }

    override func accessibilityHelp() -> String? {
        if let marker = diagnosticMarkerForAccessibilityFocus() {
            return marker.accessibilityLabel
        }
        return super.accessibilityHelp()
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard !diagnosticMarkers.isEmpty else {
            return super.accessibilityAttributedString(for: range)
        }
        let length = textStorage?.length ?? 0
        let location = min(max(0, range.location), length)
        let requested = NSRange(
            location: location,
            length: min(max(0, range.length), length - location)
        )
        let base = super.accessibilityAttributedString(for: requested)
        let result: NSMutableAttributedString
        if let base, base.length == requested.length {
            result = NSMutableAttributedString(attributedString: base)
        } else {
            let substring = requested.length > 0
                ? (textStorage?.mutableString.substring(with: requested) ?? "")
                : ""
            result = NSMutableAttributedString(string: substring)
        }
        guard requested.length > 0 else { return result }
        for marker in diagnosticMarkers {
            let intersection = NSIntersectionRange(marker.characterRange, requested)
            guard intersection.length > 0 else { continue }
            let local = NSRange(
                location: intersection.location - requested.location,
                length: intersection.length
            )
            guard local.location >= 0, NSMaxRange(local) <= result.length else {
                continue
            }
            result.addAttribute(
                .toolTip,
                value: marker.tooltipText,
                range: local
            )
            result.addAttribute(
                .accessibilityAnnotationTextAttribute,
                value: [[NSAccessibility.AnnotationAttributeKey.label: marker.accessibilityLabel]],
                range: local
            )
        }
        return result
    }
}

extension NativeDocumentTextView: NSViewToolTipOwner {
    func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        diagnosticMarker(atViewPoint: point)?.tooltipText ?? ""
    }
}
