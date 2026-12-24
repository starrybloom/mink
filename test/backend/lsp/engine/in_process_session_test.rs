use std::sync::{Arc, Mutex};

use mink_lsp::csharp::completion::CompletionReason;
use mink_lsp::csharp::requests::{Position, Range};
use mink_lsp::csharp::NavigationStatus;
use mink_lsp::{LanguageDiagnostic, LanguageListener, LanguageServerSession};

#[derive(Default)]
struct RecordingListener {
    states: Mutex<Vec<String>>,
    diagnostics: Mutex<Vec<(String, i64, Vec<LanguageDiagnostic>)>>,
}

impl RecordingListener {
    fn states(&self) -> Vec<String> {
        self.states.lock().unwrap().clone()
    }

    fn last_diagnostics_for(&self, path: &str) -> Option<(i64, Vec<LanguageDiagnostic>)> {
        self.diagnostics
            .lock()
            .unwrap()
            .iter()
            .rev()
            .find(|(p, _, _)| p == path)
            .map(|(_, version, items)| (*version, items.clone()))
    }
}

impl LanguageListener for RecordingListener {
    fn status(&self, state: String, _detail: String, _attempt: u32, _delay_seconds: u32) {
        self.states.lock().unwrap().push(state);
    }

    fn diagnostics(&self, path: String, version: i64, items: Vec<LanguageDiagnostic>) {
        self.diagnostics.lock().unwrap().push((path, version, items));
    }
}

fn block_on<F: std::future::Future>(future: F) -> F::Output {
    use std::task::{Context, Poll, Wake, Waker};
    struct ThreadWaker(std::thread::Thread);
    impl Wake for ThreadWaker {
        fn wake(self: Arc<Self>) {
            self.0.unpark();
        }
    }
    let mut future = std::pin::pin!(future);
    let waker = Waker::from(Arc::new(ThreadWaker(std::thread::current())));
    let mut context = Context::from_waker(&waker);
    loop {
        if let Poll::Ready(output) = future.as_mut().poll(&mut context) {
            return output;
        }
        std::thread::park();
    }
}

#[test]
fn html_session_supports_diagnostics_completion_hover_format_rename_and_definition() {
    let listener = Arc::new(RecordingListener::default());
    let session = LanguageServerSession::open(
        "html".into(),
        "/tmp/mink-html-session".into(),
        None,
        None,
        listener.clone(),
    )
    .expect("in-process HTML session opens");
    assert_eq!(listener.states(), vec!["ready"]);

    let path = "/tmp/mink-html-session/index.html".to_string();
    let html = "<div id=\"hero\"><a href=\"#hero\">go</a><p>open</div>\n".to_string();
    session.sync_document(path.clone(), html.clone(), 1).unwrap();
    let (version, diagnostics) = listener
        .last_diagnostics_for(&path)
        .expect("diagnostics delivered on sync");
    assert_eq!(version, 1);
    assert!(!diagnostics.is_empty(), "expected unclosed/mismatched tag diagnostic");

    let valid = "<div><section id=\"hero\"><span>hi</span></section><a href=\"#hero\">go</a></div>".to_string();
    session.sync_document(path.clone(), valid.clone(), 2).unwrap();
    let (version, diagnostics) = listener.last_diagnostics_for(&path).unwrap();
    assert_eq!(version, 2);
    assert!(diagnostics.is_empty(), "valid HTML should have no diagnostics: {diagnostics:?}");

    let completions = block_on(session.completion(path.clone(), 0, 1, CompletionReason::Explicit))
        .expect("completion succeeds");
    assert!(!completions.items.is_empty());

    let hover = block_on(session.hover(path.clone(), 0, 2)).expect("hover succeeds");
    assert!(!hover.contents.is_empty());

    let format_changes = session.review_format(path.clone()).expect("format succeeds");
    assert!(!format_changes.is_empty());
    assert!(format_changes[0].after.contains('\n'));
    session.validate_review(format_changes).expect("review validates");

    let placeholder = session.rename_placeholder(path.clone(), 0, 2).expect("rename placeholder");
    assert_eq!(placeholder, "div");
    let rename_changes = session
        .review_rename(path.clone(), 0, 2, "main".into())
        .expect("rename succeeds");
    assert_eq!(rename_changes.len(), 1);
    assert!(rename_changes[0].after.starts_with("<main>"));
    assert!(rename_changes[0].after.ends_with("</main>"));

    let href_col = valid.find("#hero").unwrap() as u32 + 1;
    let def = block_on(session.find_definition(path.clone(), 0, href_col)).expect("definition succeeds");
    assert_eq!(def.status, NavigationStatus::Found);
    assert_eq!(def.targets.len(), 1);

    let peek = block_on(session.peek_definition(path.clone(), 0, href_col, 1)).expect("peek succeeds");
    assert_eq!(peek.previews.len(), 1);

    let refs = block_on(session.start_reference_search(path.clone(), 0, 2, true, 10))
        .expect("references succeed");
    assert!(refs.total_rows >= 2);
    let validation = session
        .validate_reference_search(refs.search_id.clone())
        .expect("validate refs");
    assert!(!validation.stale);
    assert!(session.cancel_reference_search(refs.search_id));

    let unsupported = block_on(session.find_implementations(path.clone(), 0, 2)).unwrap();
    assert_eq!(unsupported.status, NavigationStatus::Unsupported);

    session.close_document(path.clone()).unwrap();
    let (closed_version, closed_items) = listener.last_diagnostics_for(&path).unwrap();
    assert_eq!(closed_version, 0);
    assert!(closed_items.is_empty());
}

#[test]
fn css_scss_and_less_session_handles_diagnostics_actions_and_custom_properties() {
    let listener = Arc::new(RecordingListener::default());
    let session = LanguageServerSession::open(
        "css".into(),
        "/tmp/mink-css-session".into(),
        None,
        None,
        listener.clone(),
    )
    .expect("in-process CSS session opens");
    assert_eq!(listener.states(), vec!["ready"]);

    let tokens_path = "/tmp/mink-css-session/tokens.css".to_string();
    let app_path = "/tmp/mink-css-session/app.css".to_string();
    let less_path = "/tmp/mink-css-session/theme.less".to_string();

    session
        .sync_document(tokens_path.clone(), ":root { --brand: #112233; }\n".into(), 1)
        .unwrap();
    session
        .sync_document(
            app_path.clone(),
            ".btn{color:var(--brand);padding:0px;}\n".into(),
            1,
        )
        .unwrap();

    // Less syntax must not trigger Biome CSS parse errors.
    session
        .sync_document(
            less_path.clone(),
            "@brand: #336699;\n.mixin(@x) { color: @x; }\n.card { .mixin(@brand); }\n".into(),
            1,
        )
        .unwrap();
    let (_, less_diagnostics) = listener.last_diagnostics_for(&less_path).unwrap();
    assert!(less_diagnostics.is_empty(), "Less must not emit false errors: {less_diagnostics:?}");

    let completions = block_on(session.completion(app_path.clone(), 0, 17, CompletionReason::Explicit))
        .expect("css completion");
    assert!(completions.items.iter().any(|item| item.label.contains("--brand")));

    let less_hover = block_on(session.hover(less_path.clone(), 1, 15)).expect("less hover");
    assert!(!less_hover.contents.is_empty());

    let hover = block_on(session.hover(app_path.clone(), 0, 7)).expect("css hover");
    assert!(hover.contents.to_lowercase().contains("color"));

    let def = block_on(session.find_definition(app_path.clone(), 0, 18)).expect("css def");
    assert_eq!(def.status, NavigationStatus::Found);
    assert_eq!(def.targets[0].path, tokens_path);

    let refs = block_on(session.start_reference_search(tokens_path.clone(), 0, 10, true, 10))
        .expect("css refs");
    assert!(refs.total_rows >= 2);

    let placeholder = session.rename_placeholder(app_path.clone(), 0, 18).expect("placeholder");
    assert_eq!(placeholder, "--brand");
    let rename = session
        .review_rename(app_path.clone(), 0, 18, "--accent".into())
        .expect("rename");
    assert_eq!(rename.len(), 2);
    session.validate_review(rename).expect("validate multi-file css rename");

    let format = session.review_format(app_path.clone()).expect("format");
    assert!(!format.is_empty());
    let range_format = session
        .review_format_selection(
            app_path.clone(),
            Range::new(Position::new(0, 0), Position::new(0, 24)),
        )
        .expect("range format");
    assert!(range_format.len() <= 1);

    let actions = session
        .quick_actions(app_path.clone(), 0, 32, Vec::new())
        .expect("quick actions");
    if let Some(action) = actions.first() {
        let reviewed = session
            .review_action(app_path.clone(), action.payload.clone())
            .expect("review action");
        assert!(!reviewed.is_empty());
    }

    // SCSS parses variables and nesting without false parse errors.
    let scss_path = "/tmp/mink-css-session/main.scss".to_string();
    session
        .sync_document(
            scss_path.clone(),
            "$fg: #222;\n.nav { a { color: $fg; } }\n".into(),
            1,
        )
        .unwrap();
    let (_, scss_diagnostics) = listener.last_diagnostics_for(&scss_path).unwrap();
    assert!(scss_diagnostics.is_empty(), "valid SCSS should have no errors: {scss_diagnostics:?}");

    session.close_document(app_path.clone()).unwrap();
    let (_, cleared) = listener.last_diagnostics_for(&app_path).unwrap();
    assert!(cleared.is_empty());

    // Extensionless buffer on a Less session must inherit the Less dialect.
    let less_listener = Arc::new(RecordingListener::default());
    let less_session = LanguageServerSession::open(
        "less".into(),
        "/tmp/mink-less-session".into(),
        None,
        None,
        less_listener.clone(),
    )
    .expect("in-process Less session opens");
    let untitled_less = "/tmp/mink-less-session/theme".to_string();
    less_session
        .sync_document(
            untitled_less.clone(),
            "@brand: #336699;\n.mixin(@x) { color: @x; }\n.card { .mixin(@brand); }\n".into(),
            1,
        )
        .unwrap();
    let (_, untitled_diagnostics) = less_listener.last_diagnostics_for(&untitled_less).unwrap();
    assert!(
        untitled_diagnostics.is_empty(),
        "extensionless Less buffer must not emit false errors: {untitled_diagnostics:?}"
    );
}
