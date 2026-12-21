use mink_lsp::csharp::completion::CompletionReason;
use mink_lsp::csharp::listener::{LanguageDiagnostic, LanguageListener};
use mink_lsp::csharp::requests::position;
use mink_lsp::csharp::service::CSharpSession;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex};
use std::task::{Context, Poll, Waker};
use std::time::{Duration, Instant};

#[derive(Debug, Clone, PartialEq, Eq)]
struct Status {
    state: String,
    detail: String,
    attempt: u32,
    delay: u32,
}

#[derive(Default)]
struct Recorder {
    statuses: Mutex<Vec<Status>>,
    diagnostics: Mutex<Vec<(String, i64, Vec<LanguageDiagnostic>)>>,
    changed: Condvar,
    diagnostics_changed: Condvar,
}

impl Recorder {
    fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }

    fn wait_for_terminal(&self, timeout: Duration) -> Vec<Status> {
        let deadline = Instant::now() + timeout;
        let mut statuses = self.statuses.lock().unwrap();
        while !statuses
            .iter()
            .any(|status| status.state == "ready" || status.state == "loadFailed")
        {
            let now = Instant::now();
            if now >= deadline {
                break;
            }
            let (guard, _) = self
                .changed
                .wait_timeout(statuses, deadline.saturating_duration_since(now))
                .unwrap();
            statuses = guard;
        }
        statuses.clone()
    }
}

impl Recorder {
    fn wait_for_diagnostic(&self, timeout: Duration) -> Option<LanguageDiagnostic> {
        let deadline = Instant::now() + timeout;
        let mut diagnostics = self.diagnostics.lock().unwrap();
        loop {
            if let Some(found) = diagnostics
                .iter()
                .flat_map(|(_, _, items)| items)
                .find(|item| item.code == "CS0103")
            {
                return Some(found.clone());
            }
            let now = Instant::now();
            if now >= deadline {
                return None;
            }
            let (guard, _) = self
                .diagnostics_changed
                .wait_timeout(diagnostics, deadline.saturating_duration_since(now))
                .unwrap();
            diagnostics = guard;
        }
    }
}

impl LanguageListener for Recorder {
    fn status(&self, state: String, detail: String, attempt: u32, delay_seconds: u32) {
        self.statuses.lock().unwrap().push(Status {
            state,
            detail,
            attempt,
            delay: delay_seconds,
        });
        self.changed.notify_all();
    }

    fn diagnostics(&self, path: String, version: i64, items: Vec<LanguageDiagnostic>) {
        self.diagnostics
            .lock()
            .unwrap()
            .push((path, version, items));
        self.changed.notify_all();
        self.diagnostics_changed.notify_all();
    }
}

fn block_on<F: Future>(future: F) -> F::Output {
    let mut future = std::pin::pin!(future);
    struct WakeThread(std::thread::Thread);
    impl std::task::Wake for WakeThread {
        fn wake(self: Arc<Self>) {
            self.0.unpark();
        }
    }
    let waker = Waker::from(Arc::new(WakeThread(std::thread::current())));
    let mut context = Context::from_waker(&waker);
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
        std::thread::park();
    }
}

fn bundled_roslyn_dir() -> Option<PathBuf> {
    let manifest = Path::new(env!("CARGO_MANIFEST_DIR"));
    let dir = manifest.join("../../desktop/features/Resources/roslyn-language-server");
    (dir.join("Microsoft.CodeAnalysis.LanguageServer").is_file()
        || dir.join("roslyn-language-server").is_file())
    .then_some(dir)
}

fn dotnet_available() -> bool {
    std::process::Command::new("dotnet")
        .arg("--version")
        .output()
        .is_ok_and(|output| output.status.success())
}

fn write(path: &Path, text: &str) {
    if let Some(parent) = path.parent() {
        std::fs::create_dir_all(parent).unwrap();
    }
    std::fs::write(path, text).unwrap();
}

fn restore(project: &Path) {
    let status = std::process::Command::new("dotnet")
        .args([
            "restore",
            &project.to_string_lossy(),
            "--nologo",
            "-v",
            "q",
            "--ignore-failed-sources",
        ])
        .env("DOTNET_CLI_TELEMETRY_OPTOUT", "1")
        .env("DOTNET_NOLOGO", "1")
        .status()
        .expect("dotnet restore");
    assert!(
        status.success(),
        "dotnet restore failed for {}",
        project.display()
    );
}

fn temp_workspace(label: &str) -> PathBuf {
    use std::sync::atomic::{AtomicU64, Ordering};
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let unique = COUNTER.fetch_add(1, Ordering::Relaxed);
    let dir = std::env::temp_dir().join(format!(
        "mink-lsp-live-{label}-{}-{unique}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).unwrap();
    dir
}

#[test]
fn selected_project_beside_unrelated_solution_resolves_project_references() {
    let Some(roslyn_dir) = bundled_roslyn_dir().filter(|_| dotnet_available()) else {
        eprintln!("skipping live Roslyn test: bundled language server or dotnet is unavailable");
        return;
    };
    let root = temp_workspace("selected-beside-solution");
    write(
        &root.join("Lib/Lib.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
    <Nullable>enable</Nullable>
  </PropertyGroup>
</Project>
"#,
    );
    write(
        &root.join("Lib/Greeter.cs"),
        r#"namespace Lib;

public class Greeter
{
    public string Message => "hello";
}
"#,
    );
    write(
        &root.join("App.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <EnableDefaultCompileItems>false</EnableDefaultCompileItems>
    <TargetFramework>net10.0</TargetFramework>
    <Nullable>enable</Nullable>
  </PropertyGroup>
  <ItemGroup>
    <Compile Include="Program.cs" />
    <ProjectReference Include="Lib/Lib.csproj" />
  </ItemGroup>
</Project>
"#,
    );
    let app_source = r#"using Lib;

namespace App;

public class Program
{
    public static void Main()
    {
        var greeter = new Greeter();
        System.Console.WriteLine(greeter.Message);
        System.Console.WriteLine("{0}", System.Math.Max(1, 2));
    }
}
"#;
    let app_path = root.join("Program.cs");
    write(&app_path, app_source);

    write(
        &root.join("Other/Other.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net10.0</TargetFramework>
  </PropertyGroup>
</Project>
"#,
    );
    write(
        &root.join("Other/Other.cs"),
        "namespace Other;\n\npublic class Unrelated { }\n",
    );
    write(
        &root.join("Unrelated.sln"),
        r#"Microsoft Visual Studio Solution File, Format Version 12.00
# Visual Studio Version 17
VisualStudioVersion = 17.0.31903.59
MinimumVisualStudioVersion = 10.0.40219.1
Project("{FAE04EC0-301F-11D3-BF4B-00C04F79EFBC}") = "Other", "Other\Other.csproj", "{11111111-1111-1111-1111-111111111111}"
EndProject
Global
EndGlobal
"#,
    );
    restore(&root.join("App.csproj"));
    restore(&root.join("Other/Other.csproj"));

    let recorder = Recorder::new();
    let listener: Arc<dyn LanguageListener> = recorder.clone();
    let session = CSharpSession::open_project(
        root.to_string_lossy().into_owned(),
        Some(roslyn_dir.to_string_lossy().into_owned()),
        Some("App.csproj".into()),
        listener,
    )
    .expect("session starts");
    session
        .sync_document(
            app_path.to_string_lossy().into_owned(),
            app_source.into(),
            1,
        )
        .unwrap();

    let statuses = recorder.wait_for_terminal(Duration::from_secs(90));
    assert!(
        statuses.iter().any(|status| status.state == "ready"),
        "selected project never became ready: {statuses:#?}"
    );

    // A hover warms Roslyn's semantic model, so completion must come first.
    let caret = position(app_source, app_source.find("Message").unwrap());
    let completion = block_on(session.completion(
        app_path.to_string_lossy().into_owned(),
        caret.line,
        caret.character,
        CompletionReason::Automatic,
    ))
    .unwrap();
    assert!(
        completion.items.iter().any(|item| item.label == "Message"),
        "first completion should include the referenced property"
    );

    let path = app_path.to_string_lossy().into_owned();
    block_on(session.prepare_rename(path.clone(), caret.line, caret.character)).unwrap();
    let proposal = block_on(session.rename(
        path.clone(), caret.line, caret.character, "Greeting".into(),
    )).unwrap();
    assert_eq!(proposal.documents.len(), 2);
    assert!(proposal.documents.iter().all(|doc| doc.after.contains("Greeting")));
    session.revalidate_proposal(&proposal).unwrap();

    // Synchronous exported wrappers return typed review changes.
    let placeholder = session
        .rename_placeholder(path.clone(), caret.line, caret.character)
        .unwrap();
    assert_eq!(placeholder, "Message");
    let changes = session
        .review_rename(path.clone(), caret.line, caret.character, "Greeting".into())
        .unwrap();
    assert_eq!(changes.len(), 2);
    assert!(changes.iter().all(|change| change.after.contains("Greeting")));
    session.validate_review(changes).unwrap();

    let list = block_on(session.code_actions(path, caret.line, caret.character, &[])).unwrap();
    assert_eq!(
        list.key.diagnostics_fingerprint,
        mink_lsp::csharp::code_actions::diagnostics_fingerprint(&[])
    );

    let hover = |needle: &str| {
        let offset = app_source.find(needle).unwrap();
        let position = position(app_source, offset);
        block_on(session.hover(
            app_path.to_string_lossy().into_owned(),
            position.line,
            position.character,
        ))
    };

    for (needle, expected) in [("Message", "Greeter.Message"), ("Greeter", "Greeter")] {
        let result = hover(needle).expect("hover should complete");
        assert!(
            result.contents.contains(expected),
            "hover did not resolve {expected} in the referenced project: {result:#?}"
        );
    }

    let call = position(app_source, app_source.find("greeter.Message").unwrap());
    let help = block_on(session.signature_help(
        app_path.to_string_lossy().into_owned(),
        call.line,
        call.character,
    ))
    .unwrap()
    .expect("WriteLine overloads");
    assert!(help.signatures.len() > 1);
    assert!(
        help.signatures
            .iter()
            .any(|s| s.before.contains("WriteLine") && !s.parameter.is_empty())
    );

    for (needle, method) in [("2));", "Max"), (");\n    }", "WriteLine")] {
        let caret = position(app_source, app_source.find(needle).unwrap());
        let help = block_on(session.signature_help(
            app_path.to_string_lossy().into_owned(),
            caret.line,
            caret.character,
        ))
        .unwrap()
        .unwrap();
        let signature = &help.signatures[help.selected as usize];
        assert!(
            signature.before.contains(method)
                && signature.before.contains(',')
                && !signature.parameter.is_empty(),
            "{signature:?}"
        );
    }
    let source = app_source.replace("new Greeter()", "new StringB");
    let caret = position(&source, source.find("StringB").unwrap() + 7);
    session
        .sync_document(app_path.to_string_lossy().into_owned(), source, 2)
        .unwrap();
    // The unimported type index builds in the background on the first request.
    let deadline = Instant::now() + Duration::from_secs(12);
    let item = loop {
        let results = block_on(session.completion(
            app_path.to_string_lossy().into_owned(),
            caret.line,
            caret.character,
            CompletionReason::Automatic,
        ))
        .unwrap();
        if let Some(item) = results
            .items
            .into_iter()
            .find(|i| i.label == "StringBuilder")
        {
            break item;
        }
        assert!(
            Instant::now() < deadline,
            "missing unimported StringBuilder"
        );
        std::thread::sleep(Duration::from_millis(250));
    };
    assert_eq!(item.detail.as_deref(), Some("System.Text"));
    let resolved = block_on(session.resolve_completion(
        app_path.to_string_lossy().into_owned(),
        item.resolve_data.unwrap(),
    ))
    .unwrap();
    assert!(
        resolved
            .additional_text_edits
            .iter()
            .any(|e| e.new_text.contains("System.Text"))
    );
    let source = app_source.replace("System.Console.WriteLine(greeter.Message);", "C");
    let caret = position(&source, source.find("C\n").unwrap() + 1);
    session
        .sync_document(app_path.to_string_lossy().into_owned(), source, 3)
        .unwrap();
    let results = block_on(session.completion(
        app_path.to_string_lossy().into_owned(),
        caret.line,
        caret.character,
        CompletionReason::Automatic,
    ))
    .unwrap();
    assert!(results.items.iter().any(|item| item.label == "Console"));
    for (index, (context, code, target)) in [
        ("assignment", "string result = |;", "name"),
        ("argument", "Take(|);", "name"),
        ("return", "return |;", "name"),
        ("new", "Customer result = new |;", "Customer"),
        ("override", "override |", "ToString"),
        ("using", "using |;", "System"),
        ("await", "await |;", "Fetch"),
        ("static", "Console.|", "WriteLine"),
        ("instance", "customer.|", "Name"),
        ("conditional", "customer?.|", "Name"),
        ("call", "GetCustomer().|", "Name"),
        ("index", "customers[0].|", "Name"),
        ("comment", "// customer.|", "Name"),
        ("literal", "var s = \"customer.|\";", "Name"),
        ("interpolation", "var s = $\"{customer.|}\";", "Name"),
    ]
    .into_iter()
    .enumerate()
    {
        let snippet = if context == "using" {
            code.to_string()
        } else if context == "override" {
            format!("class Program {{ {code} }}")
        } else {
            format!(
                r#"using System;
using System.Threading.Tasks;
class Customer {{ public string Name {{ get; set; }} }}
class Program {{
    Customer GetCustomer() => new Customer();
    Task<string> Fetch() => Task.FromResult("");
    void Take(string name) {{}}
    async Task<string> Run(string name, Customer customer, Customer[] customers) {{
        {code}
    }}
}}"#
            )
        };
        let caret = position(&snippet, snippet.find('|').unwrap());
        session
            .sync_document(
                app_path.to_string_lossy().into_owned(),
                snippet.replace('|', ""),
                4 + index as i64,
            )
            .unwrap();
        let results = block_on(session.completion(
            app_path.to_string_lossy().into_owned(),
            caret.line,
            caret.character,
            if code.contains(".|") {
                CompletionReason::MemberAccess
            } else {
                CompletionReason::Automatic
            },
        ))
        .unwrap();
        let found = results
            .items
            .iter()
            .any(|item| item.label.starts_with(target));
        match context {
            "comment" | "literal" => assert!(results.items.is_empty(), "{context}"),
            // The bundled provider can return an ordinary keyword list here.
            "override" => assert!(!results.items.is_empty()),
            _ => assert!(found, "missing {target} in {context}"),
        }
        eprintln!(
            "{context} count={} incomplete={} target={:?} first={:?}",
            results.items.len(),
            results.is_incomplete,
            results
                .items
                .iter()
                .position(|i| i.label.starts_with(target)),
            results
                .items
                .iter()
                .take(3)
                .map(|i| (&i.label, &i.sort_text))
                .collect::<Vec<_>>()
        );
    }
    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}


#[test]
fn live_nested_quick_actions_resolve_into_review_changes() {
    let Some(roslyn_dir) = bundled_roslyn_dir().filter(|_| dotnet_available()) else {
        eprintln!("skipping live Roslyn test: bundled language server or dotnet is unavailable");
        return;
    };
    let root = temp_workspace("nested-actions");
    write(
        &root.join("App.csproj"),
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <OutputType>Exe</OutputType>
    <TargetFramework>net10.0</TargetFramework>
    <Nullable>enable</Nullable>
  </PropertyGroup>
</Project>
"#,
    );
    let source = "using System;\n\nclass Program\n{\n    static void Main()\n    {\n        Console.WriteLine(UndefinedName);\n    }\n}\n";
    let program = root.join("Program.cs");
    write(&program, source);
    restore(&root.join("App.csproj"));

    let recorder = Recorder::new();
    let listener: Arc<dyn LanguageListener> = recorder.clone();
    let session = CSharpSession::open_project(
        root.to_string_lossy().into_owned(),
        Some(roslyn_dir.to_string_lossy().into_owned()),
        Some("App.csproj".into()),
        listener,
    )
    .expect("session starts");
    let path = program.to_string_lossy().into_owned();
    session
        .sync_document(path.clone(), source.to_string(), 1)
        .unwrap();
    let statuses = recorder.wait_for_terminal(Duration::from_secs(90));
    assert!(
        statuses.iter().any(|status| status.state == "ready"),
        "project never became ready: {statuses:#?}"
    );
    let diagnostic = recorder
        .wait_for_diagnostic(Duration::from_secs(30))
        .expect("Roslyn reports CS0103 for the undefined name");

    let actions = session
        .quick_actions(path.clone(), 6, 30, vec![diagnostic])
        .unwrap();
    assert!(!actions.is_empty(), "expected quick actions");
    // Unsupported Roslyn commands never reach the Swift menu.
    assert!(
        actions.iter().all(|action| !action.title.contains("Fix All")),
        "{actions:#?}"
    );
    assert!(
        actions.iter().all(|action| action.description == "quickfix" || action.description == "refactor"),
        "{actions:#?}"
    );
    // The nested "Generate variable" container is flattened into actionable
    // children, each with its own resolvable payload.
    let property = actions
        .iter()
        .find(|action| action.title.ends_with("Generate property 'UndefinedName'"))
        .unwrap_or_else(|| panic!("missing generate property action: {actions:#?}"));
    assert!(
        !property.payload.contains("roslyn.client.nestedCodeAction"),
        "{}",
        property.payload
    );
    let changes = session
        .review_action(path.clone(), property.payload.clone())
        .unwrap();
    assert_eq!(changes.len(), 1, "{changes:#?}");
    assert_eq!(changes[0].version, 1);
    assert_eq!(changes[0].before, source);
    assert!(changes[0].after.contains("public static bool UndefinedName"));
    session.validate_review(changes.clone()).unwrap();

    // Once the buffer moves to another revision the review is stale.
    session
        .sync_document(
            path.clone(),
            "using System;\n\nclass Program\n{\n    static void Main()\n    {\n        Console.WriteLine(UndefinedName);\n    }\n}\n// edited\n".into(),
            2,
        )
        .unwrap();
    assert!(session.validate_review(changes).is_err());

    let source = "class Program { /* 😀 */ int x=1; int y=2; }";
    session
        .sync_document(path.clone(), source.into(), 3)
        .unwrap();
    let start = source.find("int x").unwrap();
    let range = mink_lsp::csharp::requests::Range::new(
        position(source, start),
        position(source, start + "int x=1;".len()),
    );
    let formatted = session.review_format_selection(path.clone(), range).unwrap();
    assert_eq!(formatted.len(), 1);
    assert_eq!(
        formatted[0].after,
        "class Program { /* 😀 */ int x = 1; int y=2; }"
    );
    session.validate_review(formatted).unwrap();

    let source = "class Program\n{\nint x=1;\nint y=2;\n}\n";
    session.sync_document(path.clone(), source.into(), 4).unwrap();
    let range = mink_lsp::csharp::requests::Range::new(
        position(source, source.find("int x").unwrap()),
        position(source, source.find("int y").unwrap()),
    );
    let formatted = session.review_format_selection(path, range).unwrap();
    assert_eq!(formatted[0].after, "class Program\n{\n    int x = 1;\nint y=2;\n}\n");

    drop(session);
    std::fs::remove_dir_all(root).unwrap();
}
