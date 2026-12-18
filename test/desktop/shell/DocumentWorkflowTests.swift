import Foundation
import MinkFeatures
@testable import MinkShell
import Testing

@MainActor
@Suite("Live document lifecycle")
struct DocumentWorkflowTests {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.resolvingSymlinksInPath()
    }

    @Test("An alias reuses its tab, equal names stay distinct, and binary opens preserve edits")
    func identity() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("A/Name.txt")
        let second = root.appendingPathComponent("B/Name.txt")
        for url in [first, second] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let alias = root.appendingPathComponent("Alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: first)
        let shell = DesktopShellState(openingMode: .asynchronous)
        let model = shell.workbenchViewModel
        #expect(await shell.openStandaloneDocumentAsync(at: first))
        let id = try #require(model.activeDocumentId)
        #expect(model.activeDocument?.editableText == "")
        model.editDocument(id, text: "👩‍💻")
        #expect(await shell.openStandaloneDocumentAsync(at: second))
        #expect(await shell.openStandaloneDocumentAsync(at: alias))
        #expect(model.activeDocumentId == id)
        #expect(model.openDocuments.count == 2)
        #expect(Set(model.documentChooserState.items.map(\.contextLabel)).count == 2)
        let bad = root.appendingPathComponent("Binary")
        try Data([0,1,2]).write(to: bad)
        #expect(await !shell.openStandaloneDocumentAsync(at: bad))
        #expect(model.activeDocument?.editableText == "👩‍💻")
        #expect(model.activeDocument?.isDirty == true)
        #expect(model.openDocuments.count == 2)
        #expect(shell.workspaceOpenFailure != nil)
    }

    @Test("Save As binds only the chosen untitled tab after success and subsequent writes leave the original intact")
    func saveAs() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("File.swift")
        let second = root.appendingPathComponent("Copy.cs")
        let shell = DesktopShellState(openingMode: .asynchronous)
        let model = shell.workbenchViewModel
        shell.newFile()
        let other = try #require(model.activeDocumentId)
        model.editDocument(other, text: "one")
        shell.newFile()
        let id = try #require(model.activeDocumentId)
        model.editDocument(id, text: "two")
        shell.chooseDestination = { _, _ in nil }
        #expect(shell.saveActiveDocument())
        await shell.savingTask?.value
        #expect(model.activeDocument?.fileURL == nil)
        #expect(model.activeDocument?.isDirty == true)
        shell.chooseDestination = { _, _ in first }
        #expect(shell.saveActiveDocument())
        await shell.savingTask?.value
        #expect(model.activeDocument?.fileURL == first)
        #expect(model.activeDocument?.language == "Swift")
        #expect(model.documents[other]?.fileURL == nil)
        #expect(model.documents[other]?.editableText == "one")
        shell.chooseDestination = { _, _ in second }
        #expect(shell.saveActiveDocumentAs())
        await shell.savingTask?.value
        #expect(model.activeDocument?.language == "C#")
        model.editDocument(id, text: "three")
        #expect(shell.saveActiveDocument())
        model.editDocument(id, text: "four")
        await shell.savingTask?.value
        #expect(try Data(contentsOf: first) == Data("two".utf8))
        #expect(try Data(contentsOf: second) == Data("three".utf8))
        #expect(model.activeDocument?.isDirty == true)
        #expect(model.activeDocument?.editableText == "four")
        model.editDocument(id, text: "three")
        #expect(model.activeDocument?.isDirty == false)
    }

    @Test("Clean reload, comparison cancellation, stale overwrite and explicit recreation")
    func conflicts() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sample.txt")
        try Data("base".utf8).write(to: file)
        let shell = DesktopShellState(openingMode: .asynchronous)
        let model = shell.workbenchViewModel
        #expect(await shell.openStandaloneDocumentAsync(at: file))
        let original = try #require(model.activeDocument)
        try Data("changed".utf8).write(to: file)
        #expect(try await shell.persist(original, to: file, checkOnly: true))
        #expect(model.activeDocument?.editableText == "changed")
        #expect(model.activeDocument?.isDirty == false)
        model.editDocument(original.id, text: "mine")
        try Data("theirs".utf8).write(to: file)
        let dirty = try #require(model.activeDocument)
        shell.resolveConflict = { _, base, local, disk in
            #expect(base == "changed" && local == "mine" && disk == "theirs")
            return .cancel
        }
        #expect(try await !shell.persist(dirty, to: file))
        #expect(try Data(contentsOf: file) == Data("theirs".utf8))
        shell.resolveConflict = { url, _, _, _ in
            try? Data("newer".utf8).write(to: url)
            return .overwrite
        }
        do {
            _ = try await shell.persist(dirty, to: file)
            Issue.record("Stale confirmation accepted")
        } catch DocumentFileError.changed {}
        #expect(try Data(contentsOf: file) == Data("newer".utf8))
        #expect(model.activeDocument?.isDirty == true)
        try FileManager.default.removeItem(at: file)
        shell.resolveConflict = { _, _, _, disk in
            #expect(disk == nil)
            return .cancel
        }
        #expect(try await !shell.persist(dirty, to: file))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        shell.resolveConflict = { _, _, _, _ in .overwrite }
        #expect(try await shell.persist(dirty, to: file))
        #expect(try Data(contentsOf: file) == Data("mine".utf8))
    }

    @Test("Review saves one draft and preserves the rest on failure, cancellation and switch cancellation")
    func review() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let shell = DesktopShellState(openingMode: .asynchronous)
        let model = shell.workbenchViewModel
        for word in ["one", "two", "three"] {
            shell.newFile()
            model.editDocument(try #require(model.activeDocumentId), text: word)
        }
        let ids = model.openDocumentIds
        var quit = false
        shell.onQuitConfirmed = { quit = true }
        shell.chooseDestination = { name, _ in root.appendingPathComponent(name) }
        #expect(!shell.requestQuit())
        shell.confirmReviewSave()
        await shell.savingTask?.value
        #expect(model.documents[ids[2]]?.isDirty == false)
        shell.writeBytes = { _, _, _ in throw DocumentFileError.writeFailed }
        shell.confirmReviewSave()
        await shell.savingTask?.value
        #expect(shell.saveFailure != nil)
        #expect(model.documents[ids[0]]?.isDirty == true)
        shell.chooseDestination = { _, _ in nil }
        shell.confirmReviewSave()
        await shell.savingTask?.value
        #expect(!quit && !shell.isReviewActive)
        #expect(!shell.requestSwitchWorkspace(to: root.path))
        shell.confirmReviewDontSave()
        shell.cancelReview()
        #expect(model.openDocumentIds == ids)
        #expect(model.documents[ids[0]]?.isDirty == true)
        #expect(model.documents[ids[1]]?.isDirty == true)
        model.requestCloseTab(ids[0])
        shell.cancelDirtyTabClose()
        #expect(model.openDocumentIds == ids)
        model.requestCloseTab(ids[0])
        shell.discardDirtyTabAndClose()
        #expect(!model.openDocumentIds.contains(ids[0]))
        model.requestCloseTab(ids[2])
        #expect(model.openDocumentIds == [ids[1]])
    }

    @Test("An explicit legacy encoding survives a rejected character and a successful close")
    func legacyClose() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("quotes.txt")
        let bytes = Data([0x93, 65, 0x94, 13, 10])
        try bytes.write(to: url)
        let shell = DesktopShellState(openingMode: .asynchronous)
        shell.chooseEncoding = { $0 == url }
        #expect(await shell.openStandaloneDocumentAsync(at: url))
        let model = shell.workbenchViewModel
        let id = try #require(model.activeDocumentId)
        #expect(model.activeDocument?.editableText == "“A”\r\n")
        model.editDocument(id, text: "😀")
        model.requestCloseTab(id)
        shell.confirmCloseDirtyTab()
        await shell.savingTask?.value
        #expect(shell.saveFailure != nil)
        #expect(model.activeDocument?.isDirty == true)
        #expect(try Data(contentsOf: url) == bytes)
        shell.dismissSaveFailure()
        shell.cancelDirtyTabClose()
        model.editDocument(id, text: "“B”\r\n")
        model.requestCloseTab(id)
        shell.confirmCloseDirtyTab()
        await shell.savingTask?.value
        #expect(model.openDocuments.isEmpty)
        #expect(try Data(contentsOf: url) == Data([0x93, 66, 0x94, 13, 10]))
    }
}
