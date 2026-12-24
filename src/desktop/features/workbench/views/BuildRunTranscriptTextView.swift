import AppKit
import MinkDesignSystem
import SwiftUI

/// Filesystem classification returned for candidate local links in a build/run transcript.
public enum BuildRunTranscriptPathStatus: Equatable, Sendable {
    case missing
    case file
    case directory
}

/// Destination parsed from a clickable span in the build/run output transcript.
public enum BuildRunTranscriptLinkTarget: Equatable, Sendable {
    case webURL(URL)
    case localFile(path: String, line: Int?, column: Int?)
    case localDirectory(path: String)
}

/// A detected clickable link span measured in UTF-16 offsets inside a transcript line body.
public struct BuildRunTranscriptLink: Equatable, Sendable {
    public let range: NSRange
    public let target: BuildRunTranscriptLinkTarget

    public init(range: NSRange, target: BuildRunTranscriptLinkTarget) {
        self.range = range
        self.target = target
    }
}

/// Pure formatting, link detection, and clipboard cleaning helpers for the
/// interactive Build & Run output transcript (#93, #99).
public enum BuildRunTranscriptFormatting {
    private static let gutterLength = 4 // UTF-16 length of "out\t" / "err\t"

    private static let sourceExtensions = [
        "editorconfig", "gitignore",
        "csproj", "fsproj", "vbproj", "targets", "config", "cshtml",
        "props", "razor", "swift", "jsonl",
        "json", "yaml", "xaml", "html", "http", "slnx", "toml",
        "csx", "fsx", "sln", "xml", "yml", "sql", "tsx", "jsx", "css",
        "cs", "fs", "vb", "md", "txt", "js", "ts", "rs",
    ]

    private static let webURLRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: #"https?://[^\s<>"'\x00-\x1F]+"#)
    }()

    private static let semicolonSplitRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: #";(?=https?://)"#)
    }()

    private static let localFileRegex: NSRegularExpression = {
        let extPattern = sourceExtensions.joined(separator: "|")
        let pattern = #"(?<![A-Za-z0-9_./:-])(?:/[^\s:"'<>|*?()]+|(?:[A-Za-z0-9._-]+/)*[A-Za-z0-9._-]+)\.(?:"# +
            extPattern +
            #")(?![A-Za-z0-9_.-])(?:\((\d+)(?:,(\d+)(?:,\d+,\d+)?)?\)|:(\d+)(?::(\d+))?)?"#
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    private static let localDirectoryRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: #"(?<![A-Za-z0-9_./:-])/(?:[A-Za-z0-9._@+-]+/)+[A-Za-z0-9._@+-]+"#)
    }()

    private static let alwaysTrimTrailingScalars: Set<Unicode.Scalar> = [
        ".", ",", ";", ":", "!", "?", "'", "\"", "`",
    ]

    private static let directoryTrimTrailingScalars: Set<Unicode.Scalar> = [
        ".", ",", ";", ":", "!", "?",
    ]

    private static let closingToOpeningBracket: [Unicode.Scalar: Unicode.Scalar] = [
        ")": "(",
        "]": "[",
        "}": "{",
    ]

    /// Detects clickable web URLs, existing local source/project files, and
    /// existing local absolute directories within a single transcript line.
    public static func detectLinks(
        in text: String,
        workspacePath: String,
        fileStatus: (String) -> BuildRunTranscriptPathStatus
    ) -> [BuildRunTranscriptLink] {
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        guard fullRange.length > 0 else { return [] }

        var links: [BuildRunTranscriptLink] = []
        var occupied: [NSRange] = []

        // 1. Web URLs (http / https), including semicolon-delimited URL lists.
        for match in webURLRegex.matches(in: text, range: fullRange) {
            let tokenRange = match.range
            let token = nsText.substring(with: tokenRange)
            let tokenNS = token as NSString
            let splits = semicolonSplitRegex.matches(
                in: token,
                range: NSRange(location: 0, length: tokenNS.length)
            )
            var sliceStart = 0
            var subRanges: [NSRange] = []
            for split in splits {
                subRanges.append(NSRange(location: sliceStart, length: split.range.location - sliceStart))
                sliceStart = split.range.location + split.range.length
            }
            subRanges.append(NSRange(location: sliceStart, length: tokenNS.length - sliceStart))

            for subRange in subRanges where subRange.length > 0 {
                let rawCandidate = tokenNS.substring(with: subRange)
                let trimmedLength = trimmedWebURLLength(rawCandidate)
                guard trimmedLength > 0 else { continue }
                let candidate = (rawCandidate as NSString).substring(to: trimmedLength)
                guard let url = URL(string: candidate),
                      let scheme = url.scheme?.lowercased(),
                      scheme == "http" || scheme == "https",
                      let host = url.host,
                      !host.isEmpty
                else {
                    continue
                }
                let finalRange = NSRange(
                    location: tokenRange.location + subRange.location,
                    length: trimmedLength
                )
                links.append(BuildRunTranscriptLink(range: finalRange, target: .webURL(url)))
                occupied.append(finalRange)
            }
        }

        // 2. Local source/project files with optional (line,col) or :line:col location.
        for match in localFileRegex.matches(in: text, range: fullRange) {
            let matchRange = match.range
            guard !overlapsAny(matchRange, occupied: occupied) else { continue }

            let rawMatch = nsText.substring(with: matchRange)
            let line = intGroup(match, index: 1, in: nsText) ?? intGroup(match, index: 3, in: nsText)
            let column = intGroup(match, index: 2, in: nsText) ?? intGroup(match, index: 4, in: nsText)
            let rawPath = stripLocationSuffix(from: rawMatch)
            guard let resolvedPath = resolvePath(rawPath, workspacePath: workspacePath),
                  fileStatus(resolvedPath) == .file
            else {
                continue
            }
            links.append(
                BuildRunTranscriptLink(
                    range: matchRange,
                    target: .localFile(path: resolvedPath, line: line, column: column)
                )
            )
            occupied.append(matchRange)
        }

        // 3. Existing local absolute directories (at least two path segments).
        for match in localDirectoryRegex.matches(in: text, range: fullRange) {
            let matchRange = match.range
            guard !overlapsAny(matchRange, occupied: occupied) else { continue }

            let raw = nsText.substring(with: matchRange)
            let trimmedLength = trimmedSuffixLength(raw, stripping: directoryTrimTrailingScalars)
            guard trimmedLength > 1 else { continue }
            let finalRange = NSRange(location: matchRange.location, length: trimmedLength)
            guard !overlapsAny(finalRange, occupied: occupied) else { continue }

            let rawPath = (raw as NSString).substring(to: trimmedLength)
            guard let resolvedPath = resolvePath(rawPath, workspacePath: workspacePath),
                  fileStatus(resolvedPath) == .directory
            else {
                continue
            }
            links.append(
                BuildRunTranscriptLink(
                    range: finalRange,
                    target: .localDirectory(path: resolvedPath)
                )
            )
            occupied.append(finalRange)
        }

        return links.sorted { $0.range.location < $1.range.location }
    }

    /// Encodes a parsed link target into a `URL` suitable for `NSAttributedString.Key.link`.
    public static func linkURL(for target: BuildRunTranscriptLinkTarget) -> URL? {
        switch target {
        case .webURL(let url):
            return url
        case .localFile(let path, let line, let column):
            var components = URLComponents(
                url: URL(fileURLWithPath: path, isDirectory: false),
                resolvingAgainstBaseURL: false
            )
            if let line {
                if let column {
                    components?.fragment = "L\(line),\(column)"
                } else {
                    components?.fragment = "L\(line)"
                }
            }
            return components?.url
        case .localDirectory(let path):
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    /// Decodes an `NSAttributedString.Key.link` payload back into a typed target.
    public static func linkTarget(from link: Any) -> BuildRunTranscriptLinkTarget? {
        let url: URL?
        if let direct = link as? URL {
            url = direct
        } else if let string = link as? String {
            url = URL(string: string)
        } else {
            url = nil
        }
        guard let url else { return nil }
        if let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return .webURL(url)
        }
        guard url.isFileURL else { return nil }
        if url.hasDirectoryPath {
            return .localDirectory(path: url.path)
        }
        let (line, column) = parseLineColumnFragment(url.fragment)
        return .localFile(path: url.path, line: line, column: column)
    }

    /// Removes synthetic leading `"out\t"` / `"err\t"` gutter prefixes from
    /// copied selections while preserving partial in-line selections and payload text.
    public static func cleanedSelection(in fullText: String, ranges: [NSRange]) -> String {
        let nsText = fullText as NSString
        let totalLength = nsText.length
        guard totalLength > 0 else { return "" }

        var pieces: [String] = []
        for rawRange in ranges {
            guard rawRange.location != NSNotFound, rawRange.length > 0 else { continue }
            let start = max(0, min(rawRange.location, totalLength))
            let end = max(start, min(rawRange.location + rawRange.length, totalLength))
            guard end > start else { continue }

            let piece = NSMutableString()
            var cursor = start
            while cursor < end {
                let lineRange = nsText.lineRange(for: NSRange(location: cursor, length: 0))
                let lineStart = lineRange.location
                let lineEnd = lineRange.location + lineRange.length
                let sliceEnd = min(end, lineEnd)

                var sliceStart = cursor
                if hasStreamGutter(in: nsText, at: lineStart) {
                    let afterGutter = lineStart + gutterLength
                    if sliceStart < afterGutter {
                        sliceStart = min(afterGutter, sliceEnd)
                    }
                }
                if sliceEnd > sliceStart {
                    piece.append(nsText.substring(with: NSRange(location: sliceStart, length: sliceEnd - sliceStart)))
                }
                if lineEnd <= cursor { break }
                cursor = sliceEnd
            }
            pieces.append(piece as String)
        }
        return pieces.joined(separator: "\n")
    }

    /// Builds a styled `NSAttributedString` for one transcript line with hanging
    /// indent for the `out`/`err` gutter and clickable link styling.
    @MainActor
    static func attributedLine(
        _ line: BuildRunTranscriptLine,
        isRunning: Bool,
        scale: CGFloat,
        appearance: NSAppearance.Name,
        workspacePath: String,
        fileStatus: (String) -> BuildRunTranscriptPathStatus
    ) -> NSAttributedString {
        let s = max(0.5, scale)
        let kind = BuildRunOutputPanelView.lineKind(
            for: line.text,
            stream: line.stream,
            isRunning: isRunning
        )
        let bodyToken: MinkColorToken
        switch kind {
        case .pass: bodyToken = MinkPalette.pass
        case .fail: bodyToken = MinkPalette.fail
        case .warn: bodyToken = MinkPalette.warn
        case .progress: bodyToken = MinkPalette.link
        case .normal: bodyToken = MinkPalette.code
        }
        let streamTag = line.stream == .stderr ? "err" : "out"
        let streamToken: MinkColorToken
        if line.stream == .stderr {
            streamToken = kind == .warn ? MinkPalette.warn : MinkPalette.fail
        } else {
            streamToken = MinkPalette.sub
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = [NSTextTab(textAlignment: .left, location: 36 * s)]
        paragraph.defaultTabInterval = 36 * s
        paragraph.firstLineHeadIndent = 0
        paragraph.headIndent = 36 * s
        paragraph.lineSpacing = 1 * s
        paragraph.paragraphSpacing = 2 * s
        paragraph.lineBreakMode = .byWordWrapping

        let gutterFont = MinkTypography.nsFont(size: 11 * s, weight: .regular, family: .monospaced)
        let bodyFont = MinkTypography.nsFont(size: 12 * s, weight: .regular, family: .monospaced)
        let linkColor = MinkPalette.link.nsColor(for: appearance)

        let result = NSMutableAttributedString(
            string: "\(streamTag)\t",
            attributes: [
                .font: gutterFont,
                .foregroundColor: streamToken.nsColor(for: appearance),
                .paragraphStyle: paragraph,
            ]
        )
        result.append(
            NSAttributedString(
                string: line.text,
                attributes: [
                    .font: bodyFont,
                    .foregroundColor: bodyToken.nsColor(for: appearance),
                    .paragraphStyle: paragraph,
                ]
            )
        )

        let links = detectLinks(
            in: line.text,
            workspacePath: workspacePath,
            fileStatus: fileStatus
        )
        for link in links {
            guard let url = linkURL(for: link.target) else { continue }
            let shifted = NSRange(location: link.range.location + gutterLength, length: link.range.length)
            result.addAttributes(
                [
                    .link: url,
                    .foregroundColor: linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .toolTip: toolTip(for: link.target),
                ],
                range: shifted
            )
        }
        return result
    }

    // MARK: - Helpers

    private static func hasStreamGutter(in nsText: NSString, at lineStart: Int) -> Bool {
        guard lineStart + gutterLength <= nsText.length else { return false }
        let prefix = nsText.substring(with: NSRange(location: lineStart, length: gutterLength))
        return prefix == "out\t" || prefix == "err\t"
    }

    private static func trimmedWebURLLength(_ raw: String) -> Int {
        var scalars = Array(raw.unicodeScalars)
        while let last = scalars.last {
            if alwaysTrimTrailingScalars.contains(last) {
                scalars.removeLast()
                continue
            }
            if let opener = closingToOpeningBracket[last] {
                let openCount = scalars.filter { $0 == opener }.count
                let closeCount = scalars.filter { $0 == last }.count
                if closeCount > openCount {
                    scalars.removeLast()
                    continue
                }
            }
            break
        }
        let trimmed = String(String.UnicodeScalarView(scalars))
        return (trimmed as NSString).length
    }

    private static func trimmedSuffixLength(_ raw: String, stripping: Set<Unicode.Scalar>) -> Int {
        var scalars = Array(raw.unicodeScalars)
        while let last = scalars.last, stripping.contains(last) {
            scalars.removeLast()
        }
        let trimmed = String(String.UnicodeScalarView(scalars))
        return (trimmed as NSString).length
    }

    private static func overlapsAny(_ range: NSRange, occupied: [NSRange]) -> Bool {
        occupied.contains { existing in
            NSIntersectionRange(range, existing).length > 0
        }
    }

    private static func intGroup(_ match: NSTextCheckingResult, index: Int, in nsText: NSString) -> Int? {
        guard index < match.numberOfRanges else { return nil }
        let range = match.range(at: index)
        guard range.location != NSNotFound else { return nil }
        return Int(nsText.substring(with: range))
    }

    private static func stripLocationSuffix(from raw: String) -> String {
        if let parenIndex = raw.lastIndex(of: "("), raw.hasSuffix(")") {
            let inside = raw[raw.index(after: parenIndex)..<raw.index(before: raw.endIndex)]
            if inside.allSatisfy({ $0.isNumber || $0 == "," }) {
                return String(raw[..<parenIndex])
            }
        }
        var parts = raw.split(separator: ":", omittingEmptySubsequences: false)
        var numericTailCount = 0
        while numericTailCount < 2, let last = parts.last, !last.isEmpty, last.allSatisfy(\.isNumber) {
            parts.removeLast()
            numericTailCount += 1
        }
        if numericTailCount > 0 {
            return parts.joined(separator: ":")
        }
        return raw
    }

    private static func resolvePath(_ rawPath: String, workspacePath: String) -> String? {
        let expanded = (rawPath as NSString).expandingTildeInPath
        if (expanded as NSString).isAbsolutePath {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        guard !workspacePath.isEmpty else { return nil }
        return URL(fileURLWithPath: workspacePath)
            .appendingPathComponent(expanded)
            .standardizedFileURL
            .path
    }

    private static func parseLineColumnFragment(_ fragment: String?) -> (Int?, Int?) {
        guard let fragment, fragment.hasPrefix("L") else { return (nil, nil) }
        let body = fragment.dropFirst()
        let parts = body.split(separator: ",", maxSplits: 1)
        let line = parts.first.flatMap { Int($0) }
        let column = parts.count > 1 ? Int(parts[1]) : nil
        return (line, column)
    }

    private static func toolTip(for target: BuildRunTranscriptLinkTarget) -> String {
        switch target {
        case .webURL(let url):
            return "Open \(url.absoluteString)"
        case .localFile(let path, let line, let column):
            if let line, let column {
                return "Open \(path):\(line):\(column)"
            }
            if let line {
                return "Open \(path):\(line)"
            }
            return "Open \(path)"
        case .localDirectory(let path):
            return "Reveal \(path)"
        }
    }
}

/// Read-only selectable `NSTextView` subclass that strips synthetic `"out\t"`
/// / `"err\t"` gutter tags when copying to the clipboard.
public final class BuildRunTranscriptNSTextView: NSTextView {
    override public var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.string]
    }

    override public func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if type == .string {
            let cleaned = BuildRunTranscriptFormatting.cleanedSelection(
                in: string,
                ranges: selectedRanges.map(\.rangeValue)
            )
            return pboard.setString(cleaned, forType: .string)
        }
        return super.writeSelection(to: pboard, type: type)
    }

    override public func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        if types.contains(.string) {
            pboard.declareTypes([.string], owner: nil)
            return writeSelection(to: pboard, type: .string)
        }
        return super.writeSelection(to: pboard, types: types)
    }
}

final class BuildRunTranscriptScrollView: NSScrollView {
    override func layout() {
        super.layout()
        guard contentSize.width > 0, let textView = documentView as? BuildRunTranscriptNSTextView else {
            return
        }
        let targetWidth = contentSize.width
        if abs(textView.frame.size.width - targetWidth) > 0.5 {
            textView.frame.size.width = targetWidth
        }
        let containerWidth = max(1, targetWidth - textView.textContainerInset.width * 2)
        if let container = textView.textContainer,
           abs(container.containerSize.width - containerWidth) > 0.5 {
            container.containerSize = NSSize(width: containerWidth, height: .greatestFiniteMagnitude)
        }
    }
}

/// Native read-only transcript viewer backed by `NSScrollView` + `NSTextView`
/// for smooth cross-line selection, clean clipboard copying, find bar support
/// (`Cmd+F`), and clickable URL/file/directory links.
@MainActor
struct BuildRunTranscriptTextView: NSViewRepresentable {
    let operationID: UInt64
    let lines: [BuildRunTranscriptLine]
    let isRunning: Bool
    let scale: CGFloat
    let viewportWidth: CGFloat
    let colorScheme: ColorScheme
    let workspacePath: String
    let onOpenURL: (URL) -> Void
    let onOpenFile: (String, Int?, Int?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOpenURL: onOpenURL, onOpenFile: onOpenFile)
    }

    func makeNSView(context: Context) -> BuildRunTranscriptScrollView {
        let initialWidth = max(1, viewportWidth)
        let scrollView = BuildRunTranscriptScrollView(frame: NSRect(x: 0, y: 0, width: initialWidth, height: 100))
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = true

        let textContainer = NSTextContainer(
            size: NSSize(width: max(1, initialWidth - 36 * max(0.5, scale)), height: .greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        textContainer.lineFragmentPadding = 0

        let layoutManager = NSLayoutManager()
        layoutManager.addTextContainer(textContainer)

        let textStorage = NSTextStorage()
        textStorage.addLayoutManager(layoutManager)

        let textView = BuildRunTranscriptNSTextView(
            frame: NSRect(x: 0, y: 0, width: initialWidth, height: 100),
            textContainer: textContainer
        )
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.displaysLinkToolTips = true
        textView.drawsBackground = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.minSize = NSSize(width: 0, height: 0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.autoresizingMask = [.width]
        textView.delegate = context.coordinator
        textView.setAccessibilityIdentifier("buildRun.output.transcript.text")

        scrollView.documentView = textView

        context.coordinator.update(
            scrollView: scrollView,
            textView: textView,
            operationID: operationID,
            lines: lines,
            isRunning: isRunning,
            scale: scale,
            viewportWidth: viewportWidth,
            colorScheme: colorScheme,
            workspacePath: workspacePath
        )
        return scrollView
    }

    func updateNSView(_ scrollView: BuildRunTranscriptScrollView, context: Context) {
        context.coordinator.onOpenURL = onOpenURL
        context.coordinator.onOpenFile = onOpenFile
        guard let textView = scrollView.documentView as? BuildRunTranscriptNSTextView else { return }
        context.coordinator.update(
            scrollView: scrollView,
            textView: textView,
            operationID: operationID,
            lines: lines,
            isRunning: isRunning,
            scale: scale,
            viewportWidth: viewportWidth,
            colorScheme: colorScheme,
            workspacePath: workspacePath
        )
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var onOpenURL: (URL) -> Void
        var onOpenFile: (String, Int?, Int?) -> Void

        private var lastOperationID: UInt64?
        private var lastFirstSeq: UInt64?
        private var lastRenderedCount = 0
        private var lastScale: CGFloat?
        private var lastColorScheme: ColorScheme?
        private var lastIsRunning: Bool?
        private var lastWorkspacePath: String?
        private var pathStatusCache: [String: BuildRunTranscriptPathStatus] = [:]

        init(
            onOpenURL: @escaping (URL) -> Void,
            onOpenFile: @escaping (String, Int?, Int?) -> Void
        ) {
            self.onOpenURL = onOpenURL
            self.onOpenFile = onOpenFile
        }

        func update(
            scrollView: BuildRunTranscriptScrollView,
            textView: BuildRunTranscriptNSTextView,
            operationID: UInt64,
            lines: [BuildRunTranscriptLine],
            isRunning: Bool,
            scale: CGFloat,
            viewportWidth: CGFloat,
            colorScheme: ColorScheme,
            workspacePath: String
        ) {
            let s = max(0.5, scale)
            let appearance: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
            if lastWorkspacePath != workspacePath || pathStatusCache.count > 512 {
                pathStatusCache.removeAll(keepingCapacity: true)
            }

            let backgroundColor = MinkPalette.console.nsColor(for: appearance)
            if let nsAppearance = NSAppearance(named: appearance),
               scrollView.appearance?.name != nsAppearance.name {
                scrollView.appearance = nsAppearance
                textView.appearance = nsAppearance
            }
            scrollView.backgroundColor = backgroundColor
            scrollView.contentView.backgroundColor = backgroundColor
            textView.backgroundColor = backgroundColor
            textView.textContainerInset = NSSize(width: 18 * s, height: 8 * s)
            textView.selectedTextAttributes = [
                .backgroundColor: MinkPalette.selection.nsColor(for: appearance),
            ]
            textView.linkTextAttributes = [
                .foregroundColor: MinkPalette.link.nsColor(for: appearance),
                .underlineStyle: NSUnderlineStyle.single.rawValue,
                .cursor: NSCursor.pointingHand,
            ]

            let effectiveWidth = max(1, scrollView.contentSize.width > 0 ? scrollView.contentSize.width : viewportWidth)
            if abs(textView.frame.size.width - effectiveWidth) > 0.5 {
                textView.frame.size.width = effectiveWidth
            }
            let containerWidth = max(1, effectiveWidth - textView.textContainerInset.width * 2)
            if let container = textView.textContainer,
               abs(container.containerSize.width - containerWidth) > 0.5 {
                container.containerSize = NSSize(width: containerWidth, height: .greatestFiniteMagnitude)
            }

            let canIncrementallyAppend =
                lastOperationID == operationID &&
                lastScale == s &&
                lastColorScheme == colorScheme &&
                lastIsRunning == isRunning &&
                lastWorkspacePath == workspacePath &&
                (lastRenderedCount == 0 || lines.first?.seq == lastFirstSeq) &&
                lines.count >= lastRenderedCount

            let wasAtBottom = isScrolledToBottom(scrollView: scrollView, textView: textView)
            let statusLookup: (String) -> BuildRunTranscriptPathStatus = { [weak self] path in
                self?.cachedFileStatus(for: path) ?? .missing
            }

            guard let storage = textView.textStorage else { return }

            if canIncrementallyAppend {
                if lines.count == lastRenderedCount {
                    return
                }
                let savedRanges = textView.selectedRanges
                let hasSelection = savedRanges.contains { $0.rangeValue.length > 0 }

                let chunk = NSMutableAttributedString()
                for index in lastRenderedCount..<lines.count {
                    if index > 0 {
                        chunk.append(NSAttributedString(string: "\n"))
                    }
                    chunk.append(
                        BuildRunTranscriptFormatting.attributedLine(
                            lines[index],
                            isRunning: isRunning,
                            scale: s,
                            appearance: appearance,
                            workspacePath: workspacePath,
                            fileStatus: statusLookup
                        )
                    )
                }

                storage.beginEditing()
                storage.append(chunk)
                storage.endEditing()

                if hasSelection {
                    textView.setSelectedRanges(savedRanges, affinity: .downstream, stillSelecting: false)
                } else if wasAtBottom {
                    scrollToBottom(textView: textView)
                }
                ensureLayout(textView: textView)
            } else {
                let isSameOperation = lastOperationID == operationID
                let savedRanges = isSameOperation ? textView.selectedRanges : []
                let savedOrigin = scrollView.contentView.bounds.origin
                let hasSelection = savedRanges.contains { $0.rangeValue.length > 0 }

                let combined = NSMutableAttributedString()
                for (index, line) in lines.enumerated() {
                    if index > 0 {
                        combined.append(NSAttributedString(string: "\n"))
                    }
                    combined.append(
                        BuildRunTranscriptFormatting.attributedLine(
                            line,
                            isRunning: isRunning,
                            scale: s,
                            appearance: appearance,
                            workspacePath: workspacePath,
                            fileStatus: statusLookup
                        )
                    )
                }

                storage.beginEditing()
                storage.setAttributedString(combined)
                storage.endEditing()

                ensureLayout(textView: textView)

                let maxLength = storage.length
                if isSameOperation {
                    if hasSelection {
                        let clamped = savedRanges.compactMap { value -> NSValue? in
                            let range = value.rangeValue
                            let loc = min(max(0, range.location), maxLength)
                            let len = min(max(0, range.length), maxLength - loc)
                            return NSValue(range: NSRange(location: loc, length: len))
                        }
                        if !clamped.isEmpty {
                            textView.setSelectedRanges(clamped, affinity: .downstream, stillSelecting: false)
                        }
                        scrollView.contentView.scroll(to: savedOrigin)
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                    } else if wasAtBottom {
                        scrollToBottom(textView: textView)
                    } else {
                        scrollView.contentView.scroll(to: savedOrigin)
                        scrollView.reflectScrolledClipView(scrollView.contentView)
                    }
                } else if isRunning {
                    scrollToBottom(textView: textView)
                } else {
                    scrollView.contentView.scroll(to: .zero)
                    scrollView.reflectScrolledClipView(scrollView.contentView)
                }
            }

            lastOperationID = operationID
            lastFirstSeq = lines.first?.seq
            lastRenderedCount = lines.count
            lastScale = s
            lastColorScheme = colorScheme
            lastIsRunning = isRunning
            lastWorkspacePath = workspacePath
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let target = BuildRunTranscriptFormatting.linkTarget(from: link) else {
                return false
            }
            switch target {
            case .webURL(let url):
                onOpenURL(url)
                return true
            case .localFile(let path, let line, let column):
                onOpenFile(path, line, column)
                return true
            case .localDirectory(let path):
                onOpenURL(URL(fileURLWithPath: path, isDirectory: true))
                return true
            }
        }

        private func cachedFileStatus(for path: String) -> BuildRunTranscriptPathStatus {
            if let cached = pathStatusCache[path] {
                return cached
            }
            var isDirectory: ObjCBool = false
            let status: BuildRunTranscriptPathStatus
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
                status = isDirectory.boolValue ? .directory : .file
            } else {
                status = .missing
            }
            pathStatusCache[path] = status
            return status
        }

        private func isScrolledToBottom(
            scrollView: BuildRunTranscriptScrollView,
            textView: BuildRunTranscriptNSTextView
        ) -> Bool {
            let clipBounds = scrollView.contentView.bounds
            let docHeight = textView.bounds.height
            if docHeight <= clipBounds.height + 24 {
                return true
            }
            return clipBounds.maxY >= docHeight - 24
        }

        private func scrollToBottom(textView: BuildRunTranscriptNSTextView) {
            let length = textView.textStorage?.length ?? 0
            textView.scrollRangeToVisible(NSRange(location: length, length: 0))
        }

        private func ensureLayout(textView: BuildRunTranscriptNSTextView) {
            guard let container = textView.textContainer,
                  let layoutManager = textView.layoutManager
            else {
                return
            }
            if (textView.textStorage?.length ?? 0) > 0 {
                layoutManager.ensureLayout(for: container)
            }
        }
    }
}
