import Foundation
import MinkFeatures
import MinkShell
import Testing

@Suite("Offline project declaration (#8, #14)")
struct ProjectDeclarationTests {
    private func makeProject(
        named name: String,
        contents: String
    ) throws -> (root: URL, project: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkProjectDeclaration-\(UUID().uuidString)", isDirectory: true)
        let directory = root.appendingPathComponent("App", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let project = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: project)
        return (root, project)
    }

    private func node(_ nodes: [WorkspaceTreeNode], id: String) -> WorkspaceTreeNode? {
        nodes.first { $0.id == id }
    }

    @Test("Target frameworks keep declaration order with declared output type")
    func multiTargetFrameworks() throws {
        let fixture = try makeProject(
            named: "Library.csproj",
            contents: """
            <Project Sdk="Microsoft.NET.Sdk">
              <PropertyGroup>
                <TargetFrameworks>net8.0;netstandard2.0</TargetFrameworks>
                <OutputType>Library</OutputType>
              </PropertyGroup>
              <ItemGroup>
                <Compile Include="Program.cs" />
                <Compile Include="..\\Shared\\Util.cs" />
                <Compile Include="Generated\\**\\*.cs" />
                <Compile Include="$(GeneratedFile)" />
              </ItemGroup>
            </Project>
            """
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let children = ProjectDeclaration.children(of: fixture.project, depth: 1)

        let language = try #require(node(children, id: "project.language"))
        #expect(language.name == "Language: C#")
        #expect(language.depth == 1)
        #expect(language.badge == nil)

        let frameworks = try #require(node(children, id: "project.frameworks"))
        #expect(frameworks.name == "Target frameworks: net8.0, netstandard2.0")
        #expect(frameworks.badge == nil)
        #expect(frameworks.depth == 1)

        let output = try #require(node(children, id: "project.output"))
        #expect(output.name == "Output: Library")
        #expect(output.badge == nil)

        let uncertainty = try #require(node(children, id: "project.uncertainty"))
        #expect(uncertainty.name == "Uncertainty: None")
        #expect(uncertainty.badge == nil)

        let expectedShared = fixture.root
            .appendingPathComponent("Shared/Util.cs")
            .standardizedFileURL.path
        let expectedProgram = fixture.project
            .deletingLastPathComponent()
            .appendingPathComponent("Program.cs")
            .standardizedFileURL.path
        let itemIDs = children.compactMap(\.documentId)
        #expect(itemIDs == [expectedProgram, expectedShared])
        for item in children where item.documentId != nil {
            #expect(item.depth == 1)
            #expect(item.documentId?.hasPrefix("/") == true)
        }
        #expect(!children.contains { $0.name.contains("*") || $0.name.contains("$(") })
    }

    @Test("Conditional, unresolved and imported values are marked uncertain without evaluation")
    func uncertainValues() throws {
        let fixture = try makeProject(
            named: "Tool.csproj",
            contents: """
            <Project>
              <PropertyGroup Condition="'$(Configuration)' == 'Debug'">
                <TargetFramework>net8.0</TargetFramework>
                <OutputType>Exe</OutputType>
              </PropertyGroup>
              <Import Project="Directory.Build.props" />
            </Project>
            """
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let children = ProjectDeclaration.children(of: fixture.project, depth: 2)
        for id in ["project.language", "project.frameworks", "project.output", "project.uncertainty"] {
            #expect(node(children, id: id)?.depth == 2)
        }
        let frameworks = try #require(node(children, id: "project.frameworks"))
        #expect(frameworks.name == "Target frameworks: net8.0")
        #expect(frameworks.badge == "Uncertain")
        let output = try #require(node(children, id: "project.output"))
        #expect(output.name == "Output: Exe")
        #expect(output.badge == "Uncertain")
        let uncertainty = try #require(node(children, id: "project.uncertainty"))
        #expect(uncertainty.badge == "Uncertain")
        #expect(uncertainty.name.contains("condition"))
        #expect(uncertainty.name.contains("Imports are not evaluated"))
    }

    @Test("Unresolved expressions and missing declarations stay visible and uncertain")
    func unresolvedExpressions() throws {
        let fixture = try makeProject(
            named: "Expanded.csproj",
            contents: """
            <Project Sdk="Microsoft.NET.Sdk">
              <PropertyGroup>
                <TargetFrameworks>$(ProjectFrameworks)</TargetFrameworks>
                <OutputType>$(OutputKind)</OutputType>
              </PropertyGroup>
            </Project>
            """
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let children = ProjectDeclaration.children(of: fixture.project, depth: 1)
        let frameworks = try #require(node(children, id: "project.frameworks"))
        #expect(frameworks.name == "Target frameworks: $(ProjectFrameworks)")
        #expect(frameworks.badge == "Uncertain")
        let output = try #require(node(children, id: "project.output"))
        #expect(output.name == "Output: $(OutputKind)")
        #expect(output.badge == "Uncertain")
        #expect(children.filter { $0.documentId != nil }.isEmpty)
    }

    @Test("F# and Visual Basic projects identify their language and never follow imports")
    func languagesAndImports() throws {
        let fixture = try makeProject(
            named: "Imported.fsproj",
            contents: """
            <Project Sdk="Microsoft.NET.Sdk">
              <Import Project="Common.props" />
              <ItemGroup>
                <Compile Include="Program.fs" />
              </ItemGroup>
            </Project>
            """
        )
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // The imported file declares frameworks; it must never be read.
        try """
        <Project><PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup></Project>
        """.write(
            to: fixture.root.appendingPathComponent("App/Common.props"),
            atomically: true,
            encoding: .utf8
        )

        let fsChildren = ProjectDeclaration.children(of: fixture.project, depth: 1)
        #expect(node(fsChildren, id: "project.language")?.name == "Language: F#")
        let frameworks = try #require(node(fsChildren, id: "project.frameworks"))
        #expect(frameworks.name == "Target frameworks: Not declared")
        #expect(frameworks.badge == "Uncertain")
        let program = fsChildren.first { $0.documentId != nil }
        #expect(program?.name == "Program.fs")
        #expect(program?.documentId == fixture.root.appendingPathComponent("App/Program.fs").standardizedFileURL.path)

        let vbFixture = try makeProject(
            named: "VisualBasic.vbproj",
            contents: """
            <Project Sdk="Microsoft.NET.Sdk">
              <PropertyGroup>
                <TargetFramework>net8.0-windows</TargetFramework>
                <OutputType>WinExe</OutputType>
              </PropertyGroup>
              <ItemGroup>
                <Compile Include="Module1.vb" />
              </ItemGroup>
            </Project>
            """
        )
        defer { try? FileManager.default.removeItem(at: vbFixture.root) }
        let vbChildren = ProjectDeclaration.children(of: vbFixture.project, depth: 1)
        #expect(node(vbChildren, id: "project.language")?.name == "Language: Visual Basic")
        #expect(node(vbChildren, id: "project.frameworks")?.name == "Target frameworks: net8.0-windows")
        #expect(node(vbChildren, id: "project.output")?.name == "Output: WinExe")
        #expect(vbChildren.first { $0.documentId != nil }?.name == "Module1.vb")
    }

    @Test("Malformed or unreadable projects still show their language and uncertainty")
    func malformedProject() throws {
        let fixture = try makeProject(named: "Broken.csproj", contents: "<Project><PropertyGroup>")
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let children = ProjectDeclaration.children(of: fixture.project, depth: 1)
        #expect(node(children, id: "project.language")?.name == "Language: C#")
        #expect(node(children, id: "project.frameworks")?.badge == "Uncertain")
        #expect(node(children, id: "project.output")?.badge == "Uncertain")
        let uncertainty = try #require(node(children, id: "project.uncertainty"))
        #expect(uncertainty.badge == "Uncertain")
        #expect(uncertainty.name.contains("could not be parsed"))
        #expect(children.filter { $0.documentId != nil }.isEmpty)

        let missing = fixture.root.appendingPathComponent("Missing.csproj")
        let missingChildren = ProjectDeclaration.children(of: missing, depth: 1)
        #expect(node(missingChildren, id: "project.language")?.name == "Language: C#")
        #expect(node(missingChildren, id: "project.uncertainty")?.name.contains("could not be read") == true)
    }

    @Test("Project, solution and project-reference extensions route consistently")
    func extensionRouting() throws {
        for extensionName in ["sln", "slnx"] {
            #expect(RecentWorkspace.Kind(fileExtension: extensionName) == .solution)
            let url = URL(fileURLWithPath: "/tmp/My.\(extensionName)")
            #expect(WorkspacePickerValidator.isAllowed(url: url, for: .projectOrSolution))
            #expect(WorkspacePickerValidator.isAllowed(url: url, for: .locate(expectedKind: .solution)))
            #expect(!WorkspacePickerValidator.isAllowed(url: url, for: .locate(expectedKind: .project)))
            #expect(WorkspacePickerValidator.resolvedKind(for: url) == .solution)
        }
        for extensionName in ["csproj", "fsproj", "vbproj"] {
            #expect(RecentWorkspace.Kind(fileExtension: extensionName) == .project)
            let url = URL(fileURLWithPath: "/tmp/My.\(extensionName)")
            #expect(WorkspacePickerValidator.isAllowed(url: url, for: .projectOrSolution))
            #expect(WorkspacePickerValidator.isAllowed(url: url, for: .locate(expectedKind: .project)))
            #expect(!WorkspacePickerValidator.isAllowed(url: url, for: .locate(expectedKind: .solution)))
            #expect(WorkspacePickerValidator.resolvedKind(for: url) == .project)
        }
        #expect(RecentWorkspace.Kind.solution.fileExtensions == ["sln", "slnx"])
        #expect(RecentWorkspace.Kind.project.fileExtensions == ["csproj", "fsproj", "vbproj"])

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MinkLaunchRouting-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["App.slnx", "App.fsproj", "App.vbproj"] {
            let file = root.appendingPathComponent(name)
            try Data("<Project />".utf8).write(to: file)
            #expect(LaunchRequest.parse(arguments: ["Mink", file.path]) == .workspace(path: file.path))
        }
        let note = root.appendingPathComponent("Note.txt")
        try Data("note".utf8).write(to: note)
        #expect(LaunchRequest.parse(arguments: ["Mink", note.path]) == .standaloneFile(path: note.path))
    }
}
