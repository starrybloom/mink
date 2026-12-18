import Foundation
import MinkFeatures
import MinkShell
import Testing

@Suite("Solution membership (#9, #10, #11)")
struct SolutionMembershipTests {
    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkSolutionMembership-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func write(_ contents: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try contents.write(to: url, atomically: true, encoding: .utf8)
    }

    private func touch(_ url: URL) throws {
        try write("", to: url)
    }

    private func flatten(_ nodes: [WorkspaceTreeNode]) -> [WorkspaceTreeNode] {
        nodes.flatMap { [$0] + flatten($0.children) }
    }

    private func signature(_ node: WorkspaceTreeNode) -> String {
        let children = node.children.map(signature).joined(separator: ",")
        return [
            node.id,
            node.name,
            node.iconKind.rawValue,
            node.badge ?? "",
            "\(node.depth)",
            node.documentId ?? "",
            "[\(children)]",
        ].joined(separator: "|")
    }

    private func expectMalformed(
        _ url: URL,
        containing text: String? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            _ = try SolutionMembership.children(of: url)
            Issue.record("Expected malformed solution at \(url.lastPathComponent)", sourceLocation: sourceLocation)
        } catch let error as SolutionMembershipError {
            let description = error.localizedDescription
            #expect(description.contains(url.lastPathComponent), sourceLocation: sourceLocation)
            if let text {
                #expect(description.contains(text), sourceLocation: sourceLocation)
            }
        } catch {
            Issue.record("Unexpected error: \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test("Classic solution lists mixed-language Windows paths once and marks missing projects unavailable")
    func classicMixedLanguageAndUnavailable() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let solution = directory.appendingPathComponent("Harbor.sln")
        let appProject = directory
            .appendingPathComponent("src")
            .appendingPathComponent("Harbor App")
            .appendingPathComponent("Harbor App.csproj")
        try touch(appProject)
        try write(
            #"""
            Microsoft Visual Studio Solution File, Format Version 12.00
            # Visual Studio Version 17
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor App", "src\Harbor App\Harbor App.csproj", "{11111111-1111-1111-1111-111111111111}"
            EndProject
            Project("{F2A71F9B-5D33-465A-A702-920D77279786}") = "Harbor Service", "src\Harbor Service\Harbor.Service.fsproj", "{22222222-2222-2222-2222-222222222222}"
            EndProject
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Harbor App", "src\Harbor App\Harbor App.csproj", "{33333333-3333-3333-3333-333333333333}"
            EndProject
            Global
            EndGlobal
            """#,
            to: solution
        )

        let children = try SolutionMembership.children(of: solution)
        #expect(children.count == 2)
        #expect(children.map(\.depth) == [1, 1])
        #expect(children.map(\.name) == ["Harbor App", "Harbor Service"])

        let app = children[0]
        #expect(app.iconKind == .project)
        #expect(app.badge == nil)
        #expect(app.id == appProject.standardizedFileURL.path)

        let service = children[1]
        #expect(service.iconKind == .project)
        #expect(service.badge == SolutionMembership.unavailableBadge)
        let expectedService = directory
            .appendingPathComponent("src")
            .appendingPathComponent("Harbor Service")
            .appendingPathComponent("Harbor.Service.fsproj")
            .standardizedFileURL.path
        #expect(service.id == expectedService)
    }

    @Test("Classic logical folders keep same-named groups distinct and attach shared items")
    func classicLogicalFoldersAndSharedItems() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let solution = directory.appendingPathComponent("Grouped.sln")
        let appProject = directory.appendingPathComponent("src/Web/Web.csproj")
        let testProject = directory.appendingPathComponent("tests/Web/Web.Tests.csproj")
        let webDoc = directory.appendingPathComponent("docs/web.md")
        let testDoc = directory.appendingPathComponent("docs/test.md")
        try touch(appProject)
        try touch(testProject)
        try touch(webDoc)
        try touch(testDoc)
        try write(
            #"""
            Microsoft Visual Studio Solution File, Format Version 12.00
            Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "src", "src", "{AAAAAAAA-0000-0000-0000-000000000001}"
            EndProject
            Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "tests", "tests", "{AAAAAAAA-0000-0000-0000-000000000002}"
            EndProject
            Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "Web", "src\Web", "{BBBBBBBB-0000-0000-0000-000000000001}"
                ProjectSection(SolutionItems) = preProject
                    docs\web.md = docs\web.md
                EndProjectSection
            EndProject
            Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "Web", "tests\Web", "{BBBBBBBB-0000-0000-0000-000000000002}"
                ProjectSection(SolutionItems) = preProject
                    docs\test.md = docs\test.md
                EndProjectSection
            EndProject
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Web App", "src\Web\Web.csproj", "{CCCCCCCC-0000-0000-0000-000000000001}"
            EndProject
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Web Tests", "tests\Web\Web.Tests.csproj", "{CCCCCCCC-0000-0000-0000-000000000002}"
            EndProject
            Global
                GlobalSection(NestedProjects) = preSolution
                    {BBBBBBBB-0000-0000-0000-000000000001} = {AAAAAAAA-0000-0000-0000-000000000001}
                    {BBBBBBBB-0000-0000-0000-000000000002} = {AAAAAAAA-0000-0000-0000-000000000002}
                    {CCCCCCCC-0000-0000-0000-000000000001} = {BBBBBBBB-0000-0000-0000-000000000001}
                    {CCCCCCCC-0000-0000-0000-000000000002} = {BBBBBBBB-0000-0000-0000-000000000002}
                EndGlobalSection
            EndGlobal
            """#,
            to: solution
        )

        let children = try SolutionMembership.children(of: solution)
        #expect(children.map(\.name) == ["src", "tests"])
        #expect(children.map(\.depth) == [1, 1])

        let srcGroup = children[0]
        let testGroup = children[1]
        #expect(srcGroup.children.map(\.name) == ["Web"])
        #expect(testGroup.children.map(\.name) == ["Web"])
        let srcWeb = try #require(srcGroup.children.first)
        let testWeb = try #require(testGroup.children.first)
        #expect(srcWeb.depth == 2)
        #expect(testWeb.depth == 2)
        #expect(srcWeb.id != testWeb.id)

        #expect(srcWeb.children.map(\.name) == ["web.md", "Web App"])
        #expect(testWeb.children.map(\.name) == ["test.md", "Web Tests"])
        #expect(flatten(srcWeb.children).map(\.id).contains(appProject.standardizedFileURL.path))
        #expect(!flatten(srcWeb.children).map(\.id).contains(testProject.standardizedFileURL.path))
        #expect(flatten(testWeb.children).map(\.id).contains(testProject.standardizedFileURL.path))

        let webFile = try #require(srcWeb.children.first { $0.name == "web.md" })
        #expect(webFile.depth == 3)
        #expect(webFile.id == webDoc.standardizedFileURL.path)
        #expect(webFile.documentId == webDoc.standardizedFileURL.path)

        let allIDs = flatten(children).map(\.id)
        #expect(Set(allIDs).count == allIDs.count)
    }

    @Test("Equivalent classic and XML solutions produce the same hierarchy")
    func classicAndXMLEquivalence() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let project = directory.appendingPathComponent("src/Web/Web.csproj")
        let readme = directory.appendingPathComponent("README.md")
        try touch(project)
        try touch(readme)

        let classic = directory.appendingPathComponent("Sample.sln")
        try write(
            #"""
            Microsoft Visual Studio Solution File, Format Version 12.00
            Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "src", "src", "{AAAAAAAA-0000-0000-0000-000000000001}"
            EndProject
            Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "Web", "Web", "{BBBBBBBB-0000-0000-0000-000000000001}"
                ProjectSection(SolutionItems) = preProject
                    README.md = README.md
                EndProjectSection
            EndProject
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Web", "src\Web\Web.csproj", "{CCCCCCCC-0000-0000-0000-000000000001}"
            EndProject
            Global
                GlobalSection(NestedProjects) = preSolution
                    {BBBBBBBB-0000-0000-0000-000000000001} = {AAAAAAAA-0000-0000-0000-000000000001}
                    {CCCCCCCC-0000-0000-0000-000000000001} = {BBBBBBBB-0000-0000-0000-000000000001}
                EndGlobalSection
            EndGlobal
            """#,
            to: classic
        )

        let xml = directory.appendingPathComponent("Sample.slnx")
        try write(
            #"""
            <Solution>
              <Folder Name="/src/">
                <Folder Name="/src/Web/">
                  <File Path="README.md" />
                  <Project Path="src\Web\Web.csproj" Name="Web" />
                </Folder>
              </Folder>
            </Solution>
            """#,
            to: xml
        )

        let classicChildren = try SolutionMembership.children(of: classic)
        let xmlChildren = try SolutionMembership.children(of: xml)
        #expect(classicChildren.map { signature($0) } == xmlChildren.map { signature($0) })
        let classicFolder = try #require(classicChildren.first)
        let xmlFolder = try #require(xmlChildren.first)
        #expect(classicFolder.id == xmlFolder.id)
    }

    @Test("XML solution resolves nested escaped entries and accepts empty solutions")
    func xmlNestedEscapedAndEmpty() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let solution = directory.appendingPathComponent("Escaped.slnx")
        let project = directory.appendingPathComponent("apps/My App/My App.csproj")
        try touch(project)
        try write(
            #"""
            <Solution>
              <Folder Name="/Docs &amp; Guides/">
                <Project Path="apps/My App/My App.csproj" Name="My &amp; App" />
              </Folder>
            </Solution>
            """#,
            to: solution
        )

        let children = try SolutionMembership.children(of: solution)
        #expect(children.count == 1)
        let folder = try #require(children.first)
        #expect(folder.name == "Docs & Guides")
        #expect(folder.depth == 1)
        #expect(folder.iconKind == .folder)
        let app = try #require(folder.children.first)
        #expect(app.name == "My & App")
        #expect(app.depth == 2)
        #expect(app.id == project.standardizedFileURL.path)
        #expect(app.badge == nil)

        let emptyXML = directory.appendingPathComponent("Empty.slnx")
        try write("<Solution />", to: emptyXML)
        let emptyXMLChildren = try SolutionMembership.children(of: emptyXML)
        #expect(emptyXMLChildren.isEmpty)
        try write("<Solution></Solution>", to: emptyXML)
        let closedEmptyXMLChildren = try SolutionMembership.children(of: emptyXML)
        #expect(closedEmptyXMLChildren.isEmpty)

        let emptyClassic = directory.appendingPathComponent("Empty.sln")
        try write("Microsoft Visual Studio Solution File, Format Version 12.00\n", to: emptyClassic)
        let emptyClassicChildren = try SolutionMembership.children(of: emptyClassic)
        #expect(emptyClassicChildren.isEmpty)
    }

    @Test("Malformed XML identifies the document and a fresh attempt succeeds after repair")
    func malformedXMLAndRetry() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let solution = directory.appendingPathComponent("Broken.slnx")
        try write(
            #"<Solution><Folder Name="/src/"><Project Path="a.csproj"></Solution>"#,
            to: solution
        )
        expectMalformed(solution, containing: "Broken.slnx")

        try write(
            #"<Solution><Project Path="a.csproj" /></Solution>"#,
            to: solution
        )
        let repaired = try SolutionMembership.children(of: solution)
        #expect(repaired.map(\.name) == ["a"])
        #expect(repaired.first?.badge == SolutionMembership.unavailableBadge)

        let wrongRoot = directory.appendingPathComponent("WrongRoot.xml")
        try write("<Project Path=\"a.csproj\" />", to: wrongRoot)
        expectMalformed(wrongRoot, containing: "WrongRoot.xml")

        let dtd = directory.appendingPathComponent("Doctype.slnx")
        try write(
            #"<!DOCTYPE Solution [<!ENTITY xxe SYSTEM "file:///etc/passwd">]><Solution><Project Path="&xxe;.csproj" /></Solution>"#,
            to: dtd
        )
        expectMalformed(dtd, containing: "Doctype.slnx")
    }

    @Test("Malformed classic solutions identify the document")
    func malformedClassic() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let empty = directory.appendingPathComponent("Empty.sln")
        try write("   \n", to: empty)
        expectMalformed(empty, containing: "Empty.sln")

        let unclosed = directory.appendingPathComponent("Unclosed.sln")
        try write(
            #"""
            Microsoft Visual Studio Solution File, Format Version 12.00
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "App", "App.csproj", "{11111111-1111-1111-1111-111111111111}"
            """#,
            to: unclosed
        )
        expectMalformed(unclosed, containing: "Unclosed.sln")

        let declaration = directory.appendingPathComponent("Declaration.sln")
        try write(
            #"""
            Microsoft Visual Studio Solution File, Format Version 12.00
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "App", "App.csproj"
            EndProject
            """#,
            to: declaration
        )
        expectMalformed(declaration, containing: "Declaration.sln")

        let relationships = directory.appendingPathComponent("Relationships.sln")
        try write(
            #"""
            Microsoft Visual Studio Solution File, Format Version 12.00
            Global
                GlobalSection(NestedProjects) = preSolution
                    not-a-guid = {FFFFFFFF-0000-0000-0000-000000000000}
                EndGlobalSection
            EndGlobal
            """#,
            to: relationships
        )
        expectMalformed(relationships, containing: "Relationships.sln")
    }

    @Test("Parent cycles and unknown parents do not hang exploration")
    func parentCycles() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let solution = directory.appendingPathComponent("Cycle.sln")
        let projectA = directory.appendingPathComponent("A.csproj")
        let projectB = directory.appendingPathComponent("B.csproj")
        try touch(projectA)
        try touch(projectB)
        try write(
            #"""
            Microsoft Visual Studio Solution File, Format Version 12.00
            Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "Folder A", "Folder A", "{AAAAAAAA-0000-0000-0000-000000000001}"
            EndProject
            Project("{2150E333-8FDC-42A3-9474-1A3956D46DE8}") = "Folder B", "Folder B", "{BBBBBBBB-0000-0000-0000-000000000001}"
            EndProject
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "A", "A.csproj", "{CCCCCCCC-0000-0000-0000-000000000001}"
            EndProject
            Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "B", "B.csproj", "{CCCCCCCC-0000-0000-0000-000000000002}"
            EndProject
            Global
                GlobalSection(NestedProjects) = preSolution
                    {AAAAAAAA-0000-0000-0000-000000000001} = {BBBBBBBB-0000-0000-0000-000000000001}
                    {BBBBBBBB-0000-0000-0000-000000000001} = {AAAAAAAA-0000-0000-0000-000000000001}
                    {CCCCCCCC-0000-0000-0000-000000000001} = {AAAAAAAA-0000-0000-0000-000000000001}
                    {CCCCCCCC-0000-0000-0000-000000000002} = {FFFFFFFF-0000-0000-0000-000000000000}
                EndGlobalSection
            EndGlobal
            """#,
            to: solution
        )

        let children = try SolutionMembership.children(of: solution)
        let all = flatten(children)
        #expect(all.count == 4)
        #expect(Set(all.map(\.id)).count == 4)
        #expect(all.map(\.depth).allSatisfy { $0 >= 1 && $0 <= 4 })
        #expect(all.contains { $0.id == projectA.standardizedFileURL.path })
        #expect(all.contains { $0.id == projectB.standardizedFileURL.path })
    }
}
