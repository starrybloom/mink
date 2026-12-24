import AppKit
import Foundation
import MinkDesignSystem
@testable import MinkFeatures
import SwiftUI
import Testing

extension DesktopAppKitTestSuite {
    @Suite("Companion languages UI (#84–#91)")
    @MainActor
    struct CompanionUITests {
        private func audit<V: View>(
            _ view: V,
            size: CGSize,
            appearance: NSAppearance.Name = .darkAqua
        ) -> [AccessibleElementSnapshot] {
            AccessibilityAuditHelper.audit(
                view,
                size: size,
                appearance: appearance
            )
        }

        private func allText(in elements: [AccessibleElementSnapshot]) -> String {
            (elements.compactMap(\.label) + elements.compactMap(\.title) + elements.compactMap(\.value))
                .joined(separator: "\n")
        }

        private func makeDocument(
            id: String,
            fileName: String,
            source: String,
            iconKind: WorkspaceTreeIconKind = .fileText
        ) throws -> WorkbenchDocument {
            var document = WorkbenchDocument(
                id: id,
                fileName: fileName,
                iconKind: iconKind,
                cursorLine: 1,
                cursorColumn: 1
            )
            document.baseline = try DocumentFile(data: Data(source.utf8))
            document.editableText = source
            return document
        }

        // MARK: - 1. MinkPalette VSC Modern + Spelling Tokens

        @Test("MinkPalette companion VSC Modern and spelling tokens match Pencil Dark & Light hexes")
        func vscModernAndSpellingTokensMatchPencil() {
            let expected: [(String, MinkColorToken, String, String)] = [
                ("vscForeground", MinkPalette.vscForeground, "#000000", "#D4D4D4"),
                ("vscKeyword", MinkPalette.vscKeyword, "#0000FF", "#569CD6"),
                ("vscControl", MinkPalette.vscControl, "#AF00DB", "#C586C0"),
                ("vscType", MinkPalette.vscType, "#267F99", "#4EC9B0"),
                ("vscFunction", MinkPalette.vscFunction, "#795E26", "#DCDCAA"),
                ("vscVariable", MinkPalette.vscVariable, "#001080", "#9CDCFE"),
                ("vscConstant", MinkPalette.vscConstant, "#0070C1", "#4FC1FF"),
                ("vscNumber", MinkPalette.vscNumber, "#098658", "#B5CEA8"),
                ("vscString", MinkPalette.vscString, "#A31515", "#CE9178"),
                ("vscComment", MinkPalette.vscComment, "#008000", "#6A9955"),
                ("vscTag", MinkPalette.vscTag, "#800000", "#569CD6"),
                ("vscAttribute", MinkPalette.vscAttribute, "#E50000", "#9CDCFE"),
                ("vscPunct", MinkPalette.vscPunct, "#800000", "#808080"),
                ("vscAdded", MinkPalette.vscAdded, "#098658", "#2EA043"),
                ("vscRemoved", MinkPalette.vscRemoved, "#CD3131", "#F85149"),
                ("vscDiffAddBg", MinkPalette.vscDiffAddBg, "#0986581F", "#2EA04326"),
                ("vscDiffDelBg", MinkPalette.vscDiffDelBg, "#CD31311F", "#F8514926"),
                ("spellingUnderline", MinkPalette.spellingUnderline, "#267F99", "#4EC9B0"),
            ]

            for (name, token, lightHex, darkHex) in expected {
                #expect(token.lightHex == lightHex, "\(name) lightHex")
                #expect(token.darkHex == darkHex, "\(name) darkHex")
                #expect(token.dynamicNSColor.resolvedHex(for: .aqua) == lightHex, "\(name) .aqua")
                #expect(token.dynamicNSColor.resolvedHex(for: .darkAqua) == darkHex, "\(name) .darkAqua")
            }
        }

        // MARK: - 2. Companion Syntax & Patch Diff Highlighting

        @Test("NativeEditorSyntaxHighlighter uses VSC Modern colors for companion files and preserves C# colors")
        func syntaxHighlighterCompanionVsCSharp() throws {
            #expect(!NativeEditorSyntaxHighlighter.usesCompanionPalette(for: .csharp))
            for language: DocumentLanguage in [
                .xml, .msbuild, .razor, .json, .jsonc, .yaml, .toml,
                .html, .css, .javascript, .jsx, .typescript, .tsx,
                .markdown, .sql, .graphql, .protobuf, .shell, .dockerfile, .patch,
            ] {
                #expect(
                    NativeEditorSyntaxHighlighter.usesCompanionPalette(for: language),
                    "\(language.displayName) should use VSC Modern companion palette"
                )
            }

            // C# keeps its existing Mink palette tokens.
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .keyword, language: .csharp).resolvedHex(for: .aqua)
                    == MinkPalette.keyword.lightHex
            )
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .comment, language: .csharp).resolvedHex(for: .darkAqua)
                    == MinkPalette.comment.darkHex
            )

            // Companion languages use VSC Modern tokens.
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .keyword, language: .typescript).resolvedHex(for: .aqua)
                    == MinkPalette.vscKeyword.lightHex
            )
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .tag, language: .html).resolvedHex(for: .aqua)
                    == MinkPalette.vscTag.lightHex
            )
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .attribute, language: .html).resolvedHex(for: .aqua)
                    == MinkPalette.vscAttribute.lightHex
            )
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .punctuation, language: .html).resolvedHex(for: .darkAqua)
                    == MinkPalette.vscPunct.darkHex
            )
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .constant, language: .typescript).resolvedHex(for: .darkAqua)
                    == MinkPalette.vscConstant.darkHex
            )
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .diffAdded, language: .patch).resolvedHex(for: .darkAqua)
                    == MinkPalette.vscAdded.darkHex
            )
            #expect(
                NativeEditorSyntaxHighlighter.color(for: .diffRemoved, language: .patch).resolvedHex(for: .darkAqua)
                    == MinkPalette.vscRemoved.darkHex
            )

            // End-to-end AppKit patch diff line highlight washes do not mutate text storage.
            let session = DocumentEditorSession()
            let patchText = """
            --- a/Order.cs
            +++ b/Order.cs
            @@ -1,2 +1,2 @@
            -var oldValue = 1;
            +var newValue = 2;
            """
            session.loadIfNeeded(
                documentId: "changes.patch",
                text: patchText,
                lineEnding: "LF",
                initialLine: 1,
                initialColumn: 1,
                initialScrollOffset: 0,
                isEditable: true,
                zoomPercent: 100,
                language: .patch
            )
            let layoutManager = try #require(session.textView.layoutManager as? DocumentEditorLayoutManager)
            #expect(session.textView.string == patchText)
            #expect(!session.undoManager.canUndo)
            #expect(layoutManager.diffLineHighlights.values.contains(.diffRemoved))
            #expect(layoutManager.diffLineHighlights.values.contains(.diffAdded))
        }

        // MARK: - 3. Teal Dotted Spelling Underlines Coexisting with Compiler Squiggles

        @Test("Spelling diagnostics apply teal dotted underline alongside compiler squiggles on the same line")
        func spellingDottedUnderlineCoexistsWithCompilerSquiggle() throws {
            let line = "    const amount: number = label; // Recieve total"
            let session = DocumentEditorSession()
            session.loadIfNeeded(
                documentId: "InvoiceForm.tsx",
                text: line,
                lineEnding: "LF",
                initialLine: 1,
                initialColumn: 1,
                initialScrollOffset: 0,
                isEditable: true,
                zoomPercent: 100,
                language: .tsx
            )
            let textView = session.textView
            let layoutManager = try #require(textView.layoutManager as? DocumentEditorLayoutManager)

            let labelRange = (line as NSString).range(of: "label")
            let typoRange = (line as NSString).range(of: "Recieve")
            #expect(labelRange.location != NSNotFound)
            #expect(typoRange.location != NSNotFound)

            let compilerDiagnostic = WorkbenchDiagnostic(
                id: "ts-2322",
                code: "TS2322",
                message: "Type 'string' is not assignable to type 'number'.",
                fileName: "InvoiceForm.tsx",
                line: 1,
                severity: .error,
                source: "TypeScript",
                column: labelRange.location + 1,
                endLine: 1,
                endColumn: NSMaxRange(labelRange) + 1
            )
            let spellingDiagnostic = WorkbenchDiagnostic(
                id: "spell-1",
                code: "SPELL",
                message: "Unknown word ‘Recieve’. Did you mean ‘Receive’?",
                fileName: "InvoiceForm.tsx",
                line: 1,
                severity: .info,
                source: "Spelling",
                column: typoRange.location + 1,
                endLine: 1,
                endColumn: NSMaxRange(typoRange) + 1
            )

            #expect(spellingDiagnostic.isSpellingDiagnostic)
            #expect(!compilerDiagnostic.isSpellingDiagnostic)

            textView.applyDiagnosticMarkers([
                WorkbenchDiagnosticMarker(diagnostic: compilerDiagnostic, characterRange: labelRange),
                WorkbenchDiagnosticMarker(diagnostic: spellingDiagnostic, characterRange: typoRange),
            ])

            let compilerStyle = layoutManager.temporaryAttribute(
                .underlineStyle,
                atCharacterIndex: labelRange.location,
                effectiveRange: nil
            ) as? Int
            let compilerColor = layoutManager.temporaryAttribute(
                .underlineColor,
                atCharacterIndex: labelRange.location,
                effectiveRange: nil
            ) as? NSColor
            #expect(compilerStyle == NSUnderlineStyle.single.rawValue)
            #expect(compilerColor?.resolvedHex(for: .darkAqua) == MinkPalette.fail.darkHex)

            let spellingStyle = layoutManager.temporaryAttribute(
                .underlineStyle,
                atCharacterIndex: typoRange.location,
                effectiveRange: nil
            ) as? Int
            let spellingColor = layoutManager.temporaryAttribute(
                .underlineColor,
                atCharacterIndex: typoRange.location,
                effectiveRange: nil
            ) as? NSColor
            #expect(spellingStyle == NSUnderlineStyle([.single, .patternDot]).rawValue)
            #expect(spellingColor?.resolvedHex(for: .darkAqua) == MinkPalette.spellingUnderline.darkHex)
            #expect(spellingColor?.resolvedHex(for: .aqua) == MinkPalette.spellingUnderline.lightHex)

            // Verify spelling dotted geometry builds a non-empty rounded dashed path.
            let dottedPath = DiagnosticSpellingUnderlineGeometry.path(
                minX: 10,
                maxX: 73,
                centerY: 20,
                scale: 1
            )
            #expect(dottedPath.elementCount >= 2)
            #expect(dottedPath.lineCapStyle == .round)
            #expect(abs(dottedPath.lineWidth - DiagnosticSpellingUnderlineGeometry.strokeWidth) < 0.001)
            #expect(!session.undoManager.canUndo)
        }

        // MARK: - 4. Markdown Document Outline (`CiGOr`, `m7B7V`/`XXpyV`, `REu0s`/`t1EQBt`)

        @Test("Markdown outline renders file summary, heading count, heading range, and nested headings in Dark & Light")
        func markdownOutlinePanelRendersPencilDetails() throws {
            let markdown = """
            # Harbor

            ## Getting started

            ### Run locally

            ### Configuration

            ## Architecture
            """
            let doc = try makeDocument(id: "README.md", fileName: "README.md", source: markdown)
            let vm = WorkbenchViewModel()
            vm.configureWorkspace(solutionTree: [], fileTree: [], documents: [doc.id: doc])
            vm.openDocument(doc.id)
            vm.activateDocument(doc.id)

            let outline = vm.outline(for: doc.id)
            let root = try #require(outline.entries.first)
            let gettingStarted = try #require(root.children.first)
            let runLocally = try #require(gettingStarted.children.first)

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let expandedElements = audit(
                    WorkbenchOutlinePanelView(viewModel: vm, style: .checkpoint, rowHeight: 26),
                    size: CGSize(width: 336, height: 600),
                    appearance: appearance
                )
                let ids = Set(expandedElements.compactMap(\.identifier))
                let text = allText(in: expandedElements)
                #expect(ids.contains("workbench.outline.markdown.fileSummary"))
                #expect(ids.contains("workbench.outline.markdown.headingCount"))
                #expect(ids.contains("workbench.outline.markdown.headingRange"))
                #expect(text.contains("README.md"))
                #expect(text.contains("5 headings"))
                #expect(text.contains("H1–H3"))
                #expect(text.contains("Filter headings in README.md"))
                #expect(ids.contains("workbench.outline.row.\(root.id)"))
                #expect(ids.contains("workbench.outline.row.\(gettingStarted.id)"))
                #expect(ids.contains("workbench.outline.row.\(runLocally.id)"))

                // Collapsed state hides descendants of collapsed heading.
                let collapsedElements = audit(
                    WorkbenchOutlinePanelView(
                        viewModel: vm,
                        style: .checkpoint,
                        rowHeight: 26,
                        collapsedIDs: [gettingStarted.id]
                    ),
                    size: CGSize(width: 336, height: 600),
                    appearance: appearance
                )
                let collapsedIDs = Set(collapsedElements.compactMap(\.identifier))
                #expect(collapsedIDs.contains("workbench.outline.row.\(gettingStarted.id)"))
                #expect(!collapsedIDs.contains("workbench.outline.row.\(runLocally.id)"))
            }
        }

        // MARK: - 5. Companion Provider Unavailable Popover (`HWwz2`/`HBbQJ`)

        @Test("CompanionProviderUnavailablePopoverView renders exact Pencil copy and actions in Dark & Light")
        func companionProviderUnavailablePopover() throws {
            var openedExtensions = false
            var keptLocal = false
            var dismissed = false

            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let view = CompanionProviderUnavailablePopoverView(
                    languageName: "TypeScript",
                    fileName: "InvoiceForm.tsx",
                    projectName: "Harbor.Api",
                    onOpenExtensions: { openedExtensions = true },
                    onKeepLocalMode: { keptLocal = true },
                    onDismiss: { dismissed = true }
                )
                let elements = audit(
                    view,
                    size: CGSize(width: 410, height: 230),
                    appearance: appearance
                )
                let ids = Set(elements.compactMap(\.identifier))
                let text = allText(in: elements)

                #expect(ids.contains("workbench.languageService.companionUnavailable.popover"))
                #expect(ids.contains("workbench.languageService.companionUnavailable.title"))
                #expect(ids.contains("workbench.languageService.companionUnavailable.context"))
                #expect(ids.contains("workbench.languageService.companionUnavailable.dismiss"))
                #expect(ids.contains("workbench.languageService.companionUnavailable.openExtensions"))
                #expect(ids.contains("workbench.languageService.companionUnavailable.keepLocalMode"))

                #expect(text.contains("TypeScript provider unavailable"))
                #expect(text.contains("InvoiceForm.tsx  ·  Harbor.Api"))
                #expect(text.contains("Local highlighting and bracket matching stay active."))
                #expect(text.contains("Install a TypeScript provider to unlock semantic features."))
                #expect(text.contains("Local syntax highlighting"))
                #expect(text.contains("Active"))
                #expect(text.contains("Completion and diagnostics"))
                #expect(text.contains("Go to Definition and Find All References"))
                #expect(text.contains("Unavailable"))
                #expect(text.contains("Open Extensions"))
                #expect(text.contains("Keep local mode"))
            }

            // Avoid unused warnings while verifying callbacks are wired.
            _ = (openedExtensions, keptLocal, dismissed)
        }

        // MARK: - 6. Status Strip Language Switch Indicator

        @Test("Status strip exposes keyboard-accessible language mode indicator for companion files")
        func statusStripLanguageModeIndicator() throws {
            let doc = try makeDocument(
                id: "InvoiceForm.tsx",
                fileName: "InvoiceForm.tsx",
                source: "export const x = 1;\n",
                iconKind: .fileCode
            )
            let vm = WorkbenchViewModel()
            vm.configureWorkspace(solutionTree: [], fileTree: [], documents: [doc.id: doc])
            vm.openDocument(doc.id)
            vm.activateDocument(doc.id)

            let elements = audit(
                WorkbenchStatusStripView(
                    viewModel: vm,
                    style: .checkpoint,
                    height: MinkMetrics.checkpointStatusStripHeight,
                    onSelectLanguage: { _ in }
                ),
                size: CGSize(width: 960, height: MinkMetrics.checkpointStatusStripHeight)
            )
            let ids = Set(elements.compactMap(\.identifier))
            #expect(ids.contains("workbench.status.metrics"))
            #expect(ids.contains("workbench.status.details"))
            #expect(ids.contains("workbench.status.languageMode"))
            let mode = try #require(elements.first { $0.identifier == "workbench.status.languageMode" })
            #expect((mode.label ?? mode.title ?? "").contains("TSX"))
        }

        // MARK: - 7. Issues Panel Companion Sources & Spelling Summary (`KLmme`, `yGZmv`)

        @Test("WorkbenchIssuesBySourceSummary formats companion diagnostics and spelling counts cleanly")
        func issuesSummaryCompanionAndSpelling() {
            // Backwards-compatible C# summary unchanged.
            let csharpOnly = [
                WorkbenchDiagnostic(code: "CS0103", message: "Missing", fileName: "Order.cs", line: 1, severity: .error, source: "Roslyn"),
                WorkbenchDiagnostic(code: "CS8602", message: "Null", fileName: "Order.cs", line: 2, severity: .warning, source: "Build"),
            ]
            #expect(!WorkbenchIssuesBySourceSummary.hasCompanionOrSpellingSources(in: csharpOnly))
            #expect(WorkbenchIssuesBySourceSummary.text(for: csharpOnly) == "1 from Roslyn   ·   1 from Build")

            // Companion diagnostics (KLmme): 2 errors, 1 warning, 1 info.
            let companionDiagnostics = [
                WorkbenchDiagnostic(code: "CS0103", message: "Err", fileName: "Order.cs", line: 6, severity: .error, source: "Roslyn"),
                WorkbenchDiagnostic(code: "TS2322", message: "Err", fileName: "InvoiceForm.tsx", line: 19, severity: .error, source: "TypeScript"),
                WorkbenchDiagnostic(code: "YAML001", message: "Warn", fileName: "pipeline.yaml", line: 12, severity: .warning, source: "YAML"),
                WorkbenchDiagnostic(code: "MSB3277", message: "Info", fileName: "Harbor.Api.csproj", line: 0, severity: .info, source: "Build"),
            ]
            #expect(WorkbenchIssuesBySourceSummary.hasCompanionOrSpellingSources(in: companionDiagnostics))
            #expect(
                WorkbenchIssuesBySourceSummary.spellingAwareSummaryText(for: companionDiagnostics)
                    == "4 diagnostics   ·   2 errors   ·   1 warning   ·   1 info"
            )

            // Spelling diagnostics (yGZmv): 1 error, 1 warning, 2 spelling.
            let spellingDiagnostics = [
                WorkbenchDiagnostic(code: "TS2322", message: "Err", fileName: "InvoiceForm.tsx", line: 19, severity: .error, source: "TypeScript"),
                WorkbenchDiagnostic(code: "TS2454", message: "Warn", fileName: "InvoiceForm.tsx", line: 20, severity: .warning, source: "TypeScript"),
                WorkbenchDiagnostic(code: "SPELL", message: "Typo 1", fileName: "InvoiceForm.tsx", line: 19, severity: .info, source: "Spelling"),
                WorkbenchDiagnostic(code: "SPELL", message: "Typo 2", fileName: "InvoiceForm.tsx", line: 20, severity: .info, source: "Spelling"),
            ]
            #expect(WorkbenchIssuesBySourceSummary.hasCompanionOrSpellingSources(in: spellingDiagnostics))
            #expect(
                WorkbenchIssuesBySourceSummary.spellingAwareSummaryText(for: spellingDiagnostics)
                    == "4 diagnostics   ·   1 error   ·   1 warning   ·   2 spelling"
            )
        }

        @Test("WorkbenchIssuesBySourceSummary recognizes SQL as a companion source, orders it cleanly, and formats counts")
        func issuesSummaryIncludesSQLCompanionSource() {
            #expect(WorkbenchIssuesBySourceSummary.companionSources.contains("SQL"))

            let sqlOnly = [
                WorkbenchDiagnostic(
                    code: "SQL001",
                    message: "Syntax error near FROM.",
                    fileName: "schema.sql",
                    line: 14,
                    severity: .error,
                    source: "SQL"
                ),
                WorkbenchDiagnostic(
                    code: "SQL002",
                    message: "Unindexed filter column.",
                    fileName: "schema.sql",
                    line: 22,
                    severity: .info,
                    source: "SQL"
                ),
            ]
            #expect(WorkbenchIssuesBySourceSummary.hasCompanionOrSpellingSources(in: sqlOnly))
            #expect(
                WorkbenchIssuesBySourceSummary.spellingAwareSummaryText(for: sqlOnly)
                    == "2 diagnostics   ·   1 error   ·   1 info"
            )

            let mixed = [
                WorkbenchDiagnostic(code: "SPELL", message: "Typo", fileName: "schema.sql", line: 1, severity: .info, source: "Spelling"),
                WorkbenchDiagnostic(code: "EXT01", message: "Custom", fileName: "schema.sql", line: 2, severity: .warning, source: "CustomLinter"),
                WorkbenchDiagnostic(code: "SQL001", message: "Syntax error", fileName: "schema.sql", line: 3, severity: .error, source: "SQL"),
                WorkbenchDiagnostic(code: "CSS001", message: "Unknown property", fileName: "styles.css", line: 4, severity: .warning, source: "CSS"),
                WorkbenchDiagnostic(code: "CS0103", message: "Missing symbol", fileName: "Order.cs", line: 5, severity: .error, source: "Roslyn"),
            ]
            #expect(WorkbenchIssuesBySourceSummary.hasCompanionOrSpellingSources(in: mixed))
            #expect(
                WorkbenchIssuesBySourceSummary.visibleText(for: mixed)
                    == "1 from Roslyn   ·   1 from CSS   ·   1 from SQL   ·   1 from Spelling   ·   1 from CustomLinter"
            )
            #expect(
                WorkbenchIssuesBySourceSummary.spellingAwareSummaryText(for: mixed)
                    == "5 diagnostics   ·   2 errors   ·   2 warnings   ·   1 spelling"
            )
        }

        // MARK: - 8. WorkbenchView Companion Provider Unavailable Wiring (`HWwz2`/`HBbQJ`)

        @Test("WorkbenchView renders CompanionProviderUnavailablePopoverView when companion provider is unavailable")
        func workbenchViewShowsCompanionUnavailablePopover() throws {
            let doc = try makeDocument(
                id: "InvoiceForm.tsx",
                fileName: "InvoiceForm.tsx",
                source: "export function InvoiceForm() { return null; }\n",
                iconKind: .fileCode
            )
            let vm = WorkbenchViewModel()
            vm.configureWorkspace(solutionTree: [], fileTree: [], documents: [doc.id: doc])
            vm.openDocument(doc.id)
            vm.activateDocument(doc.id)
            vm.languageStatus = LanguageStatus(
                state: "local",
                detail: "TypeScript language server is not installed.",
                project: "Harbor.Api",
                language: "TypeScript",
                providerName: "TypeScript Language Server",
                activeCapabilities: ["Local syntax highlighting"],
                unavailableCapabilities: [
                    "Completion and diagnostics",
                    "Go to Definition and Find All References",
                ],
                isCompanionUnavailable: true
            )

            let elements = audit(
                WorkbenchView(
                    viewModel: vm,
                    usesCheckpointChrome: true,
                    initialLanguageServicePopoverOpen: true
                ),
                size: CGSize(width: 1440, height: 1110),
                appearance: .darkAqua
            )
            let ids = Set(elements.compactMap(\.identifier))
            let text = allText(in: elements)
            #expect(ids.contains("workbench.languageService.companionUnavailable.title"))
            #expect(ids.contains("workbench.languageService.companionUnavailable.openExtensions"))
            #expect(ids.contains("workbench.languageService.companionUnavailable.keepLocalMode"))
            #expect(text.contains("TypeScript provider unavailable"))
            #expect(text.contains("Local syntax highlighting"))
            #expect(text.contains("Completion and diagnostics"))
        }
    }
}
