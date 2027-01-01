// Tests for nuget::client (#102 search & #104 update check).
use std::collections::HashMap;
use std::fs;
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc;
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use mink_runtime::events::{
    Event, NugetSearchOutcome, NugetUpdateCheckState, NugetUpdateStatus,
};
use mink_runtime::nuget::client::{perform_search, perform_update_check};
use mink_runtime::tools::WorkspaceTools;

static NEXT_ID: AtomicU64 = AtomicU64::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let id = NEXT_ID.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!(
        "mink_nuget_client_{label}_{}_{}",
        std::process::id(),
        id
    ));
    fs::create_dir_all(&path).expect("create temp dir");
    path
}

fn write(path: &Path, contents: impl AsRef<[u8]>) {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).expect("create parent");
    }
    fs::write(path, contents).expect("write file");
}

fn canonical(path: &Path) -> String {
    fs::canonicalize(path)
        .unwrap()
        .to_string_lossy()
        .into_owned()
}

#[derive(Clone, Debug)]
struct RequestLog {
    method: String,
    path: String,
    headers: HashMap<String, String>,
}

struct MockResponse {
    status: u16,
    body: String,
}

impl MockResponse {
    fn json(body: impl Into<String>) -> Self {
        Self {
            status: 200,
            body: body.into(),
        }
    }

    fn status(status: u16, body: impl Into<String>) -> Self {
        Self {
            status,
            body: body.into(),
        }
    }
}

struct MockServer {
    addr: std::net::SocketAddr,
    requests: Arc<Mutex<Vec<RequestLog>>>,
    stop: Arc<AtomicBool>,
    handle: Option<JoinHandle<()>>,
}

impl MockServer {
    fn start(
        handler: impl Fn(&RequestLog) -> MockResponse + Send + Sync + 'static,
    ) -> Self {
        let listener = TcpListener::bind("127.0.0.1:0").expect("bind mock server");
        listener.set_nonblocking(true).expect("nonblocking listener");
        let addr = listener.local_addr().expect("local addr");
        let requests = Arc::new(Mutex::new(Vec::new()));
        let stop = Arc::new(AtomicBool::new(false));
        let thread_requests = Arc::clone(&requests);
        let thread_stop = Arc::clone(&stop);
        let handler = Arc::new(handler);
        let handle = thread::spawn(move || {
            while !thread_stop.load(Ordering::SeqCst) {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        stream.set_nonblocking(false).expect("blocking accepted mock socket");
                        let Some(log) = read_request(&mut stream) else {
                            continue;
                        };
                        thread_requests
                            .lock()
                            .unwrap_or_else(|p| p.into_inner())
                            .push(log.clone());
                        let response = handler(&log);
                        let reason = match response.status {
                            200 => "OK",
                            401 => "Unauthorized",
                            403 => "Forbidden",
                            404 => "Not Found",
                            500 => "Internal Server Error",
                            _ => "Status",
                        };
                        let message = format!(
                            "HTTP/1.1 {} {}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            response.status,
                            reason,
                            response.body.len(),
                            response.body
                        );
                        let _ = stream.write_all(message.as_bytes());
                        let _ = stream.flush();
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                        thread::sleep(Duration::from_millis(2));
                    }
                    Err(_) => break,
                }
            }
        });
        Self {
            addr,
            requests,
            stop,
            handle: Some(handle),
        }
    }

    fn base_url(&self) -> String {
        format!("http://{}", self.addr)
    }

    fn requests(&self) -> Vec<RequestLog> {
        self.requests
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .clone()
    }

    fn request_count(&self) -> usize {
        self.requests
            .lock()
            .unwrap_or_else(|p| p.into_inner())
            .len()
    }
}

impl Drop for MockServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(handle) = self.handle.take() {
            let _ = handle.join();
        }
    }
}

fn read_request(stream: &mut TcpStream) -> Option<RequestLog> {
    stream
        .set_read_timeout(Some(Duration::from_secs(2)))
        .ok()?;
    let mut buffer = Vec::new();
    let mut chunk = [0u8; 1024];
    loop {
        match stream.read(&mut chunk) {
            Ok(0) => break,
            Ok(n) => {
                buffer.extend_from_slice(&chunk[..n]);
                if buffer.windows(4).any(|window| window == b"\r\n\r\n") {
                    break;
                }
            }
            Err(_) => break,
        }
    }
    let text = String::from_utf8_lossy(&buffer);
    let mut lines = text.split("\r\n");
    let first = lines.next()?;
    let mut parts = first.split_whitespace();
    let method = parts.next()?.to_string();
    let path = parts.next()?.to_string();
    let mut headers = HashMap::new();
    for line in lines {
        if line.is_empty() {
            break;
        }
        if let Some((name, value)) = line.split_once(':') {
            headers.insert(name.trim().to_ascii_lowercase(), value.trim().to_string());
        }
    }
    Some(RequestLog {
        method,
        path,
        headers,
    })
}

fn v3_index(req: &RequestLog) -> MockResponse {
    let path = req.path.split('?').next().unwrap_or(&req.path);
    let host = req.headers.get("host").cloned().unwrap_or_default();
    match path {
        "/v3/index.json" => MockResponse::json(format!(
            r#"{{"version":"3.0.0","resources":[{{"@id":"http://{host}/search","@type":"SearchQueryService"}},{{"@id":"http://{host}/flat/","@type":"PackageBaseAddress/3.0.0"}}]}}"#
        )),
        _ => MockResponse::status(404, "{}"),
    }
}

fn write_config(workspace: &Path, sources: &[(&str, String)], disabled: &[&str], creds: &[(&str, &str, &str)]) {
    let mut xml = String::from("<configuration>\n  <packageSources>\n    <clear />\n");
    for (key, value) in sources {
        xml.push_str(&format!(
            "    <add key=\"{key}\" value=\"{}\" />\n",
            value.replace('&', "&amp;")
        ));
    }
    xml.push_str("  </packageSources>\n");
    if !disabled.is_empty() {
        xml.push_str("  <disabledPackageSources>\n");
        for key in disabled {
            xml.push_str(&format!(
                "    <add key=\"{key}\" value=\"true\" />\n"
            ));
        }
        xml.push_str("  </disabledPackageSources>\n");
    }
    if !creds.is_empty() {
        xml.push_str("  <packageSourceCredentials>\n");
        for (key, username, password) in creds {
            xml.push_str(&format!(
                "    <{key}>\n      <add key=\"Username\" value=\"{username}\" />\n      <add key=\"ClearTextPassword\" value=\"{password}\" />\n    </{key}>\n"
            ));
        }
        xml.push_str("  </packageSourceCredentials>\n");
    }
    xml.push_str("</configuration>\n");
    write(&workspace.join("NuGet.Config"), xml);
}

fn subscribe_channel() -> (mpsc::Receiver<Event>, u64) {
    let (sender, receiver) = mpsc::channel();
    let id = mink_runtime::events::subscribe(move |event| {
        let _ = sender.send(event.clone());
    });
    (receiver, id)
}

fn wait_event(
    receiver: &mpsc::Receiver<Event>,
    timeout: Duration,
    mut predicate: impl FnMut(&Event) -> bool,
) -> Event {
    let deadline = Instant::now() + timeout;
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        match receiver.recv_timeout(remaining) {
            Ok(event) if predicate(&event) => return event,
            Ok(_) => {}
            Err(_) => panic!("timed out waiting for expected event"),
        }
    }
}

#[test]
fn search_results_bind_to_selected_source_without_contacting_other_sources() {
    let server_a = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        match path {
            "/v3/index.json" => v3_index(req),
            "/search" => MockResponse::json(
                r#"{
                  "totalHits": 42,
                  "data": [
                    {
                      "id": "Alpha",
                      "authors": "Ada Lovelace",
                      "description": "Alpha package",
                      "version": "2.0.0",
                      "versions": [
                        {"version": "1.0.0"},
                        {"version": "2.0.0"},
                        {"version": "3.0.0-beta.1"},
                        {"version": "1.5.0"}
                      ],
                      "projectUrl": "https://user:pass@example.test/alpha?token=hidden",
                      "licenseExpression": "MIT",
                      "repositoryUrl": "https://github.com/example/alpha",
                      "totalDownloads": 123456
                    }
                  ]
                }"#,
            ),
            _ => MockResponse::status(404, "{}"),
        }
    });
    let server_b = MockServer::start(|_| MockResponse::status(500, "unexpected request"));

    let workspace = temp_dir("isolation");
    write_config(
        &workspace,
        &[
            ("source-a", format!("{}/v3/index.json", server_a.base_url())),
            ("source-b", format!("{}/v3/index.json", server_b.base_url())),
        ],
        &[],
        &[],
    );

    let cancel = AtomicBool::new(false);
    let event = perform_search(&workspace, "source-a", "foo bar", false, 7, &cancel);
    assert_eq!(event.workspace_path, canonical(&workspace));
    assert_eq!(event.request_id, 7);
    assert_eq!(event.source_key, "source-a");
    assert_eq!(event.query, "foo bar");
    assert_eq!(event.outcome, NugetSearchOutcome::Results);
    assert_eq!(event.total_hits, 42);
    assert_eq!(event.packages.len(), 1);
    let package = &event.packages[0];
    assert_eq!(package.package_id, "Alpha");
    assert_eq!(package.authors, "Ada Lovelace");
    assert_eq!(package.description, "Alpha package");
    assert_eq!(package.latest_version, "2.0.0");
    assert_eq!(package.available_versions, vec!["2.0.0", "1.5.0", "1.0.0"]);
    assert_eq!(package.source_key, "source-a");
    assert_eq!(package.license_expression.as_deref(), Some("MIT"));
    assert_eq!(package.total_downloads, Some(123456));
    let project_url = package.project_url.as_deref().unwrap();
    assert!(!project_url.contains("user:pass"));
    assert!(!project_url.contains("token"));
    assert!(project_url.starts_with("https://example.test/alpha"));
    assert_eq!(
        package.repository_url.as_deref(),
        Some("https://github.com/example/alpha")
    );

    assert!(
        server_b.requests().is_empty(),
        "single-source search must never contact other sources"
    );
    let requests_a = server_a.requests();
    assert!(requests_a.len() >= 2);
    assert_eq!(requests_a[0].method, "GET");
    let search_request = requests_a
        .iter()
        .find(|request| request.path.starts_with("/search?"))
        .expect("search request recorded");
    assert!(search_request.path.contains("q=foo%20bar"));
    assert!(search_request.path.contains("prerelease=false"));
    assert!(search_request.path.contains("semVerLevel=2.0.0"));
    assert!(search_request.path.contains("take=25"));

    // Prerelease flag includes prereleases and sorts them using NuGet SemVer.
    let event = perform_search(&workspace, "source-a", "foo bar", true, 8, &cancel);
    assert_eq!(event.outcome, NugetSearchOutcome::Results);
    let package = &event.packages[0];
    assert_eq!(
        package.available_versions,
        vec!["3.0.0-beta.1", "2.0.0", "1.5.0", "1.0.0"]
    );
    assert_eq!(package.latest_version, "3.0.0-beta.1");
    let search_requests: Vec<RequestLog> = server_a
        .requests()
        .into_iter()
        .filter(|request| request.path.starts_with("/search?"))
        .collect();
    assert!(search_requests[1].path.contains("prerelease=true"));
    assert!(server_b.requests().is_empty());
}

#[test]
fn search_accepts_direct_search_endpoint_configuration() {
    let server = MockServer::start(|req| {
        if req.path.starts_with("/search?") {
            MockResponse::json(
                r#"{"totalHits":1,"data":[{"id":"Direct","version":"1.0.0","versions":[{"version":"1.0.0"}]}]}"#,
            )
        } else {
            MockResponse::status(404, "{}")
        }
    });
    let workspace = temp_dir("direct-endpoint");
    write_config(
        &workspace,
        &[("direct", format!("{}/search", server.base_url()))],
        &[],
        &[],
    );
    let cancel = AtomicBool::new(false);
    let event = perform_search(&workspace, "direct", "direct", false, 1, &cancel);
    assert_eq!(event.outcome, NugetSearchOutcome::Results);
    assert_eq!(event.packages[0].package_id, "Direct");
    assert!(event.packages[0].source_key == "direct");
    let requests = server.requests();
    assert_eq!(requests.len(), 1);
    assert!(requests[0].path.starts_with("/search?q=direct"));
}

#[test]
fn search_auth_failure_emits_sanitized_url_and_credentials_only_go_to_matching_source() {
    let server_a = MockServer::start(|req| {
        if req.path.starts_with("/v3/index.json") {
            MockResponse::status(
                401,
                "Unauthorized Password=supersecret Authorization: Bearer leakedtoken",
            )
        } else {
            MockResponse::status(401, "Unauthorized")
        }
    });
    let server_b = MockServer::start(|req| match req.path.split('?').next().unwrap_or(&req.path) {
        "/v3/index.json" => {
            let host = req.headers.get("host").cloned().unwrap_or_default();
            MockResponse::json(format!(
                r#"{{"resources":[{{"@id":"http://{host}/search","@type":"SearchQueryService"}}]}}"#
            ))
        }
        "/search" => MockResponse::json(r#"{"totalHits":0,"data":[]}"#),
        _ => MockResponse::status(404, "{}"),
    });

    let workspace = temp_dir("auth");
    write_config(
        &workspace,
        &[
            ("source-a", format!("{}/v3/index.json", server_a.base_url())),
            ("source-b", format!("{}/v3/index.json", server_b.base_url())),
        ],
        &[],
        &[("source-a", "alice", "supersecret")],
    );

    let cancel = AtomicBool::new(false);
    let event = perform_search(&workspace, "source-a", "anything", false, 1, &cancel);
    assert_eq!(event.outcome, NugetSearchOutcome::AuthFailed);
    assert_eq!(
        event.sanitized_url.as_deref(),
        Some(format!("{}/v3/index.json", server_a.base_url()).as_str())
    );
    let message = event.message.unwrap_or_default();
    assert!(!message.contains("supersecret"));
    assert!(!message.contains("leakedtoken"));
    assert!(message.to_lowercase().contains("authentication") || message.to_lowercase().contains("401"));
    assert!(event.packages.is_empty());

    let request_a = &server_a.requests()[0];
    assert_eq!(
        request_a.headers.get("authorization").map(String::as_str),
        Some("Basic YWxpY2U6c3VwZXJzZWNyZXQ=")
    );
    assert!(server_b.requests().is_empty());

    // Searching another source must not send source-a's credentials.
    let event_b = perform_search(&workspace, "source-b", "anything", false, 2, &cancel);
    assert_eq!(event_b.outcome, NugetSearchOutcome::Empty);
    let request_b = server_b
        .requests()
        .into_iter()
        .find(|request| request.path.starts_with("/search"))
        .expect("source-b search request");
    assert!(request_b.headers.get("authorization").is_none());
    assert_eq!(
        server_a.requests().len(),
        1,
        "source-a must not be contacted when searching source-b"
    );
}

#[test]
fn search_disabled_and_unknown_sources_fail_without_network_requests() {
    let server = MockServer::start(|_| MockResponse::json(r#"{"data":[],"totalHits":0}"#));
    let workspace = temp_dir("disabled");
    write_config(
        &workspace,
        &[("disabled-source", format!("{}/v3/index.json", server.base_url()))],
        &["disabled-source"],
        &[],
    );
    let cancel = AtomicBool::new(false);
    let disabled = perform_search(&workspace, "disabled-source", "alpha", false, 1, &cancel);
    assert_eq!(disabled.outcome, NugetSearchOutcome::SourceUnavailable);
    assert!(disabled
        .message
        .unwrap_or_default()
        .to_lowercase()
        .contains("disabled"));
    assert!(server.requests().is_empty());

    let unknown = perform_search(&workspace, "missing-source", "alpha", false, 2, &cancel);
    assert_eq!(unknown.outcome, NugetSearchOutcome::SourceUnavailable);
    assert!(unknown
        .message
        .unwrap_or_default()
        .to_lowercase()
        .contains("unknown"));
    assert!(server.requests().is_empty());
}

#[test]
fn search_empty_results_emit_empty_outcome() {
    let server = MockServer::start(|req| match req.path.split('?').next().unwrap_or(&req.path) {
        "/v3/index.json" => v3_index(req),
        "/search" => MockResponse::json(r#"{"totalHits":0,"data":[]}"#),
        _ => MockResponse::status(404, "{}"),
    });
    let workspace = temp_dir("empty");
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );
    let cancel = AtomicBool::new(false);
    let event = perform_search(&workspace, "source-a", "nothing", false, 1, &cancel);
    assert_eq!(event.outcome, NugetSearchOutcome::Empty);
    assert_eq!(event.total_hits, 0);
    assert!(event.packages.is_empty());
}

#[test]
fn search_local_folder_feed_groups_flat_container_and_filters_prerelease() {
    let root = temp_dir("local-feed");
    let workspace = root.join("workspace");
    let feed = root.join("packages");
    write(&feed.join("Alpha.1.0.0.nupkg"), b"pkg");
    write(&feed.join("Alpha.2.0.0.nupkg"), b"pkg");
    write(&feed.join("Alpha.2.1.0-beta.1.nupkg"), b"pkg");
    write(&feed.join("Beta.1.0.0.nupkg"), b"pkg");
    write(&feed.join("Gamma/3.0.0/Gamma.3.0.0.nupkg"), b"pkg");
    fs::create_dir_all(&workspace).unwrap();
    write_config(
        &workspace,
        &[("local", format!("file://{}", feed.display()))],
        &[],
        &[],
    );

    let cancel = AtomicBool::new(false);
    let alpha = perform_search(&workspace, "local", "alp", false, 1, &cancel);
    assert_eq!(alpha.outcome, NugetSearchOutcome::Results);
    assert_eq!(alpha.source_key, "local");
    assert_eq!(alpha.packages.len(), 1);
    let package = &alpha.packages[0];
    assert_eq!(package.package_id, "Alpha");
    assert_eq!(package.source_key, "local");
    assert_eq!(package.latest_version, "2.0.0");
    assert_eq!(package.available_versions, vec!["2.0.0", "1.0.0"]);

    let alpha_pre = perform_search(&workspace, "local", "alp", true, 2, &cancel);
    assert_eq!(alpha_pre.outcome, NugetSearchOutcome::Results);
    assert_eq!(
        alpha_pre.packages[0].available_versions,
        vec!["2.1.0-beta.1", "2.0.0", "1.0.0"]
    );
    assert_eq!(alpha_pre.packages[0].latest_version, "2.1.0-beta.1");

    let all = perform_search(&workspace, "local", "a", false, 3, &cancel);
    assert_eq!(all.outcome, NugetSearchOutcome::Results);
    let mut ids: Vec<&str> = all
        .packages
        .iter()
        .map(|package| package.package_id.as_str())
        .collect();
    ids.sort();
    assert_eq!(ids, vec!["Alpha", "Beta", "Gamma"]);

    let gamma = perform_search(&workspace, "local", "gamma", false, 4, &cancel);
    assert_eq!(gamma.packages.len(), 1);
    assert_eq!(gamma.packages[0].latest_version, "3.0.0");
    assert_eq!(gamma.packages[0].available_versions, vec!["3.0.0"]);

    let none = perform_search(&workspace, "local", "zzz", false, 5, &cancel);
    assert_eq!(none.outcome, NugetSearchOutcome::Empty);
}

#[test]
fn search_cancellation_discards_late_results_and_close_cancels_active_search() {
    let server = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        if path == "/v3/index.json" {
            v3_index(req)
        } else {
            thread::sleep(Duration::from_millis(250));
            MockResponse::json(
                r#"{"totalHits":1,"data":[{"id":"Late","version":"1.0.0","versions":[{"version":"1.0.0"}]}]}"#,
            )
        }
    });
    let workspace = temp_dir("cancel");
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );

    // Direct perform_search cancellation while the request is in flight.
    {
        let cancel = Arc::new(AtomicBool::new(false));
        let thread_cancel = Arc::clone(&cancel);
        let thread_workspace = workspace.clone();
        let handle = thread::spawn(move || {
            perform_search(
                &thread_workspace,
                "source-a",
                "late",
                false,
                9,
                &thread_cancel,
            )
        });
        let deadline = Instant::now() + Duration::from_secs(3);
        while server.request_count() < 2 {
            assert!(Instant::now() < deadline, "search request never arrived");
            thread::sleep(Duration::from_millis(5));
        }
        cancel.store(true, Ordering::SeqCst);
        let event = handle.join().expect("search thread");
        assert_eq!(event.outcome, NugetSearchOutcome::Cancelled);
        assert!(event.packages.is_empty());
    }

    // WorkspaceTools.close cancels an active background search.
    let storage = temp_dir("cancel-storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let (receiver, subscription) = subscribe_channel();
    let workspace_string = canonical(&workspace);
    let requests_before = server.request_count();
    let request_id = tools.nuget_start_search("source-a".to_string(), "late".to_string(), false);
    let searching = wait_event(&receiver, Duration::from_secs(3), |event| {
        matches!(
            event,
            Event::NugetSearchUpdated(update)
                if update.workspace_path == workspace_string
                    && update.request_id == request_id
                    && update.outcome == NugetSearchOutcome::Searching
        )
    });
    assert!(matches!(
        searching,
        Event::NugetSearchUpdated(ref update) if update.outcome == NugetSearchOutcome::Searching
    ));
    let deadline = Instant::now() + Duration::from_secs(3);
    while server.request_count() <= requests_before {
        assert!(Instant::now() < deadline, "background search never hit server");
        thread::sleep(Duration::from_millis(5));
    }
    tools.close();
    let terminal = wait_event(&receiver, Duration::from_secs(3), |event| {
        matches!(
            event,
            Event::NugetSearchUpdated(update)
                if update.workspace_path == workspace_string
                    && update.request_id == request_id
                    && update.outcome != NugetSearchOutcome::Searching
        )
    });
    let Event::NugetSearchUpdated(update) = terminal else {
        unreachable!()
    };
    assert_eq!(update.outcome, NugetSearchOutcome::Cancelled);
    assert!(update.packages.is_empty());
    assert!(mink_runtime::events::unsubscribe(subscription));
}

#[test]
fn update_check_distinguishes_update_available_up_to_date_and_unknown() {
    let server = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        match path {
            "/v3/index.json" => v3_index(req),
            "/flat/alpha/index.json" => MockResponse::json(
                r#"{"versions":["1.0.0","2.0.0","3.0.0-beta.1"]}"#,
            ),
            "/flat/beta/index.json" => MockResponse::json(r#"{"versions":["1.0.0","2.0.0"]}"#),
            "/flat/gamma/index.json" => {
                MockResponse::json(r#"{"versions":["1.0.0","4.0.0-beta.1"]}"#)
            }
            "/flat/noversion/index.json" => MockResponse::json(r#"{"versions":["1.0.0"]}"#),
            _ => MockResponse::status(404, "{}"),
        }
    });
    let root = temp_dir("update-check");
    let workspace = root.join("workspace");
    let project = workspace.join("src/App/App.csproj");
    let project_xml = r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Alpha" Version="1.0.0" />
    <PackageReference Include="Beta" Version="2.0.0" />
    <PackageReference Include="Gamma" Version="1.0.0" />
    <PackageReference Include="NoVersion" />
  </ItemGroup>
</Project>
"#;
    write(&project, project_xml);
    write_config(
        &workspace,
        &[("feed-healthy", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );
    let before_bytes = fs::read(&project).unwrap();
    let before_modified = fs::metadata(&project).unwrap().modified().unwrap();
    let config_before = fs::read(workspace.join("NuGet.Config")).unwrap();

    let cancel = AtomicBool::new(false);
    let event = perform_update_check(&workspace, &project, false, None, 21, &cancel);
    assert_eq!(event.workspace_path, canonical(&workspace));
    assert_eq!(event.request_id, 21);
    assert_eq!(event.project_path, canonical(&project));
    assert_eq!(event.state, NugetUpdateCheckState::Completed);
    assert_eq!(event.checked_feed_count, 1);
    assert_eq!(event.confirmed_feed_names, vec!["feed-healthy"]);
    assert!(event.failed_feeds.is_empty());

    let item = |id: &str| {
        event
            .items
            .iter()
            .find(|item| item.package_id == id)
            .unwrap_or_else(|| panic!("missing update item {id}"))
    };
    let alpha = item("Alpha");
    assert_eq!(alpha.status, NugetUpdateStatus::UpdateAvailable);
    assert_eq!(alpha.installed_version.as_deref(), Some("1.0.0"));
    assert_eq!(alpha.latest_version.as_deref(), Some("2.0.0"));
    assert_eq!(alpha.project_path, canonical(&project));
    assert_eq!(alpha.project_name, "App");
    assert_eq!(alpha.source_key.as_deref(), Some("feed-healthy"));
    assert!(!alpha.is_prerelease);

    let beta = item("Beta");
    assert_eq!(beta.status, NugetUpdateStatus::UpToDate);
    assert_eq!(beta.latest_version.as_deref(), Some("2.0.0"));

    let gamma = item("Gamma");
    assert_eq!(gamma.status, NugetUpdateStatus::UpToDate);
    assert_eq!(gamma.latest_version.as_deref(), Some("1.0.0"));

    let unresolved = item("NoVersion");
    assert_eq!(unresolved.status, NugetUpdateStatus::Unknown);
    assert_eq!(unresolved.installed_version, None);
    assert_eq!(unresolved.latest_version, None);
    assert!(unresolved.status_detail.to_lowercase().contains("not declared"));

    // include_prerelease = true picks the highest SemVer including prereleases.
    let event_pre = perform_update_check(&workspace, &project, true, None, 22, &cancel);
    assert_eq!(event_pre.state, NugetUpdateCheckState::Completed);
    let alpha_pre = event_pre
        .items
        .iter()
        .find(|item| item.package_id == "Alpha")
        .unwrap();
    assert_eq!(alpha_pre.status, NugetUpdateStatus::UpdateAvailable);
    assert_eq!(alpha_pre.latest_version.as_deref(), Some("3.0.0-beta.1"));
    assert!(alpha_pre.is_prerelease);
    let gamma_pre = event_pre
        .items
        .iter()
        .find(|item| item.package_id == "Gamma")
        .unwrap();
    assert_eq!(gamma_pre.status, NugetUpdateStatus::UpdateAvailable);
    assert_eq!(gamma_pre.latest_version.as_deref(), Some("4.0.0-beta.1"));
    assert!(gamma_pre.is_prerelease);

    // Update check must never write project or config files.
    assert_eq!(fs::read(&project).unwrap(), before_bytes);
    assert_eq!(fs::metadata(&project).unwrap().modified().unwrap(), before_modified);
    assert_eq!(fs::read(workspace.join("NuGet.Config")).unwrap(), config_before);
    let flat_requests: Vec<String> = server
        .requests()
        .into_iter()
        .map(|request| request.path)
        .filter(|path| path.starts_with("/flat/"))
        .collect();
    assert!(flat_requests.contains(&"/flat/alpha/index.json".to_string()));
    assert!(flat_requests.iter().all(|path| !path.contains("NoVersion")));
}

#[test]
fn update_check_partial_feed_failure_marks_unconfirmed_packages_unknown_and_supports_recheck() {
    let healthy = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        match path {
            "/v3/index.json" => v3_index(req),
            "/flat/alpha/index.json" => MockResponse::json(r#"{"versions":["1.0.0","2.0.0"]}"#),
            "/flat/beta/index.json" => MockResponse::json(r#"{"versions":["1.0.0","2.0.0"]}"#),
            _ => MockResponse::status(404, "{}"),
        }
    });
    let broken = MockServer::start(|_| {
        MockResponse::status(
            500,
            "server error https://feed.test/v3?token=supersecret Password=supersecret",
        )
    });
    let root = temp_dir("partial-failure");
    let workspace = root.join("workspace");
    let project = workspace.join("src/App/App.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup>
    <TargetFramework>net9.0</TargetFramework>
  </PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Alpha" Version="2.0.0" />
    <PackageReference Include="Beta" Version="1.0.0" />
  </ItemGroup>
</Project>
"#,
    );
    write_config(
        &workspace,
        &[
            ("healthy", format!("{}/v3/index.json", healthy.base_url())),
            ("broken", format!("{}/v3/index.json", broken.base_url())),
        ],
        &[],
        &[("broken", "bob", "supersecret")],
    );

    let cancel = AtomicBool::new(false);
    let event = perform_update_check(&workspace, &project, false, None, 31, &cancel);
    assert_eq!(event.state, NugetUpdateCheckState::Incomplete);
    assert_eq!(event.checked_feed_count, 2);
    assert_eq!(event.confirmed_feed_names, vec!["healthy"]);
    assert_eq!(event.failed_feeds.len(), 1);
    let failure = &event.failed_feeds[0];
    assert_eq!(failure.source_key, "broken");
    assert_eq!(
        failure.sanitized_url,
        format!("{}/v3/index.json", broken.base_url())
    );
    assert!(!failure.message.contains("supersecret"));
    assert!(!failure.sanitized_url.contains("supersecret"));

    let alpha = event
        .items
        .iter()
        .find(|item| item.package_id == "Alpha")
        .unwrap();
    assert_eq!(alpha.status, NugetUpdateStatus::Unknown);
    assert!(
        alpha.status_detail.to_lowercase().contains("failed")
            || alpha.status_detail.to_lowercase().contains("unconfirmed")
            || alpha.status_detail.to_lowercase().contains("incomplete"),
        "unexpected status detail: {}",
        alpha.status_detail
    );

    let beta = event
        .items
        .iter()
        .find(|item| item.package_id == "Beta")
        .unwrap();
    assert_eq!(beta.status, NugetUpdateStatus::UpdateAvailable);
    assert_eq!(beta.latest_version.as_deref(), Some("2.0.0"));

    // Single-feed recheck: only the healthy source confirms packages again.
    let healthy_requests_before = healthy.request_count();
    let broken_requests_before = broken.request_count();
    let recheck = perform_update_check(&workspace, &project, false, Some("healthy"), 32, &cancel);
    assert_eq!(recheck.state, NugetUpdateCheckState::Completed);
    assert_eq!(recheck.checked_feed_count, 1);
    assert_eq!(recheck.confirmed_feed_names, vec!["healthy"]);
    assert!(recheck.failed_feeds.is_empty());
    let alpha_recheck = recheck
        .items
        .iter()
        .find(|item| item.package_id == "Alpha")
        .unwrap();
    assert_eq!(alpha_recheck.status, NugetUpdateStatus::UpToDate);
    assert_eq!(alpha_recheck.latest_version.as_deref(), Some("2.0.0"));
    assert_eq!(broken.request_count(), broken_requests_before);
    assert!(healthy.request_count() > healthy_requests_before);

    // Rechecking only the broken feed never contacts the healthy feed.
    let healthy_requests_before = healthy.request_count();
    let broken_only = perform_update_check(&workspace, &project, false, Some("broken"), 33, &cancel);
    assert_eq!(broken_only.state, NugetUpdateCheckState::Incomplete);
    assert_eq!(broken_only.failed_feeds.len(), 1);
    assert_eq!(broken_only.confirmed_feed_names, Vec::<String>::new());
    assert_eq!(healthy.request_count(), healthy_requests_before);
}

#[test]
fn update_check_local_feed_and_cancellation() {
    let root = temp_dir("update-local");
    let workspace = root.join("workspace");
    let feed = root.join("feed");
    write(&feed.join("Alpha.1.0.0.nupkg"), b"pkg");
    write(&feed.join("Alpha.2.0.0.nupkg"), b"pkg");
    write(&feed.join("Alpha.3.0.0-beta.1.nupkg"), b"pkg");
    let project = workspace.join("App/App.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Alpha" Version="1.5.0" />
  </ItemGroup>
</Project>
"#,
    );
    fs::create_dir_all(&workspace).unwrap();
    write_config(
        &workspace,
        &[("local", feed.display().to_string())],
        &[],
        &[],
    );

    let cancel = AtomicBool::new(false);
    let event = perform_update_check(&workspace, &project, false, None, 41, &cancel);
    assert_eq!(event.state, NugetUpdateCheckState::Completed);
    assert_eq!(event.items.len(), 1);
    assert_eq!(event.items[0].status, NugetUpdateStatus::UpdateAvailable);
    assert_eq!(event.items[0].latest_version.as_deref(), Some("2.0.0"));
    assert_eq!(event.items[0].source_key.as_deref(), Some("local"));

    // Already-cancelled flag returns Cancelled without touching feeds.
    let cancelled = AtomicBool::new(true);
    let event = perform_update_check(&workspace, &project, false, None, 42, &cancelled);
    assert_eq!(event.state, NugetUpdateCheckState::Cancelled);
}

#[test]
fn untrusted_workspace_rejects_search_and_update_check_without_network() {
    let server = MockServer::start(|req| match req.path.split('?').next().unwrap_or(&req.path) {
        "/v3/index.json" => v3_index(req),
        "/search" => MockResponse::json(r#"{"totalHits":0,"data":[]}"#),
        _ => MockResponse::status(404, "{}"),
    });
    let workspace = temp_dir("untrusted");
    let project = workspace.join("App/App.csproj");
    write(
        &project,
        r#"<Project Sdk="Microsoft.NET.Sdk"><ItemGroup><PackageReference Include="Alpha" Version="1.0.0" /></ItemGroup></Project>"#,
    );
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );
    let storage = temp_dir("untrusted-storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(!tools.is_trusted());
    let workspace_string = canonical(&workspace);
    let (receiver, subscription) = subscribe_channel();

    let search_id = tools.nuget_start_search("source-a".into(), "alpha".into(), false);
    let search_event = wait_event(&receiver, Duration::from_secs(2), |event| {
        matches!(
            event,
            Event::NugetSearchUpdated(update)
                if update.workspace_path == workspace_string && update.request_id == search_id
        )
    });
    let Event::NugetSearchUpdated(search) = search_event else {
        unreachable!()
    };
    assert_eq!(search.outcome, NugetSearchOutcome::Error);
    assert!(search
        .message
        .unwrap_or_default()
        .to_lowercase()
        .contains("trust"));

    let check_id =
        tools.nuget_start_check_updates(project.to_string_lossy().into_owned(), false, None);
    let check_event = wait_event(&receiver, Duration::from_secs(2), |event| {
        matches!(
            event,
            Event::NugetUpdateCheckUpdated(update)
                if update.workspace_path == workspace_string && update.request_id == check_id
        )
    });
    let Event::NugetUpdateCheckUpdated(check) = check_event else {
        unreachable!()
    };
    assert_eq!(check.state, NugetUpdateCheckState::Failed);
    assert!(check
        .message
        .unwrap_or_default()
        .to_lowercase()
        .contains("trust"));
    assert!(server.requests().is_empty());
    assert!(mink_runtime::events::unsubscribe(subscription));
}

#[test]
fn revoke_trust_cancels_active_search() {
    let server = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        if path == "/v3/index.json" {
            v3_index(req)
        } else {
            thread::sleep(Duration::from_millis(200));
            MockResponse::json(
                r#"{"totalHits":1,"data":[{"id":"Late","version":"1.0.0","versions":[{"version":"1.0.0"}]}]}"#,
            )
        }
    });
    let workspace = temp_dir("revoke");
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );
    let storage = temp_dir("revoke-storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    assert!(tools.grant());
    let workspace_string = canonical(&workspace);
    let (receiver, subscription) = subscribe_channel();
    let request_id = tools.nuget_start_search("source-a".into(), "late".into(), false);
    let deadline = Instant::now() + Duration::from_secs(3);
    while server.request_count() < 2 {
        assert!(Instant::now() < deadline, "search never hit server");
        thread::sleep(Duration::from_millis(5));
    }
    tools.revoke();
    let terminal = wait_event(&receiver, Duration::from_secs(3), |event| {
        matches!(
            event,
            Event::NugetSearchUpdated(update)
                if update.workspace_path == workspace_string
                    && update.request_id == request_id
                    && update.outcome != NugetSearchOutcome::Searching
        )
    });
    let Event::NugetSearchUpdated(update) = terminal else {
        unreachable!()
    };
    assert_eq!(update.outcome, NugetSearchOutcome::Cancelled);
    assert!(mink_runtime::events::unsubscribe(subscription));
}

#[test]
fn update_check_for_workspace_directory_checks_all_projects_and_deduplicates_queries() {
    let server = MockServer::start(|req| match req.path.split('?').next().unwrap_or(&req.path) {
        "/v3/index.json" => v3_index(req),
        "/flat/serilog/index.json" => MockResponse::json(r#"{"versions":["4.2.0","4.3.0"]}"#),
        "/flat/dapper/index.json" => MockResponse::json(r#"{"versions":["2.1.66"]}"#),
        _ => MockResponse::status(404, "{}"),
    });
    let root = temp_dir("all-projects-updates");
    let workspace = root.join("workspace");
    let api = workspace.join("src/Api/Api.csproj");
    let data = workspace.join("src/Data/Data.csproj");
    write(
        &api,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" Version="4.2.0" />
  </ItemGroup>
</Project>
"#,
    );
    write(
        &data,
        r#"<Project Sdk="Microsoft.NET.Sdk">
  <PropertyGroup><TargetFramework>net9.0</TargetFramework></PropertyGroup>
  <ItemGroup>
    <PackageReference Include="Serilog" Version="4.3.0" />
    <PackageReference Include="Dapper" Version="2.1.66" />
  </ItemGroup>
</Project>
"#,
    );
    write_config(
        &workspace,
        &[("healthy", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );

    let cancel = AtomicBool::new(false);
    let event = perform_update_check(&workspace, &workspace, false, None, 51, &cancel);
    assert_eq!(event.state, NugetUpdateCheckState::Completed);
    assert_eq!(event.project_path, canonical(&workspace));
    assert_eq!(event.items.len(), 3);

    let api_serilog = event
        .items
        .iter()
        .find(|item| item.project_name == "Api" && item.package_id == "Serilog")
        .unwrap();
    assert_eq!(api_serilog.status, NugetUpdateStatus::UpdateAvailable);
    assert_eq!(api_serilog.latest_version.as_deref(), Some("4.3.0"));

    let data_serilog = event
        .items
        .iter()
        .find(|item| item.project_name == "Data" && item.package_id == "Serilog")
        .unwrap();
    assert_eq!(data_serilog.status, NugetUpdateStatus::UpToDate);

    // Serilog is referenced by both projects but should only be queried once per feed.
    let serilog_queries = server
        .requests()
        .into_iter()
        .filter(|req| req.path == "/flat/serilog/index.json")
        .count();
    assert_eq!(serilog_queries, 1);
}

// MARK: - Rich search metadata & on-demand package details (#100–#106)

use std::ffi::OsString;

use mink_runtime::nuget::client::perform_fetch_package_details;

static NUGET_PACKAGES_DETAILS_LOCK: Mutex<()> = Mutex::new(());

struct NugetPackagesEnvGuard {
    previous: Option<OsString>,
}

impl NugetPackagesEnvGuard {
    fn set(path: &Path) -> Self {
        let previous = std::env::var_os("NUGET_PACKAGES");
        unsafe {
            std::env::set_var("NUGET_PACKAGES", path);
        }
        Self { previous }
    }
}

impl Drop for NugetPackagesEnvGuard {
    fn drop(&mut self) {
        unsafe {
            match &self.previous {
                Some(value) => std::env::set_var("NUGET_PACKAGES", value),
                None => std::env::remove_var("NUGET_PACKAGES"),
            }
        }
    }
}

fn acme_nuspec() -> &'static str {
    r#"<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd">
  <metadata>
    <id>Acme.Widgets</id>
    <version>2.5.0</version>
    <authors>Acme Team</authors>
    <owners>Acme Inc</owners>
    <description>Widgets for Acme</description>
    <projectUrl>https://example.test/acme</projectUrl>
    <license type="expression">MIT</license>
    <licenseUrl>https://example.test/license</licenseUrl>
    <readme>README.md</readme>
    <repository type="git" url="https://example.test/repo" />
    <tags>widgets, acme</tags>
    <dependencies>
      <group targetFramework="net9.0">
        <dependency id="System.Text.Json" version="8.0.0" />
      </group>
      <group targetFramework="netstandard2.0">
        <dependency id="System.Buffers" version="4.5.1" />
      </group>
    </dependencies>
  </metadata>
</package>"#
}

fn requested_paths(server: &MockServer) -> Vec<String> {
    server
        .requests()
        .into_iter()
        .map(|request| {
            request
                .path
                .split('?')
                .next()
                .unwrap_or(&request.path)
                .to_string()
        })
        .collect()
}

#[test]
fn search_enriches_owners_icon_license_tags_and_verified_without_extra_requests() {
    let server = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        match path {
            "/v3/index.json" => v3_index(req),
            "/search" => MockResponse::json(
                r#"{
                  "totalHits": 2,
                  "data": [
                    {
                      "id": "Alpha",
                      "authors": "Ada Lovelace",
                      "description": "Alpha package",
                      "version": "2.0.0",
                      "versions": [{"version": "2.0.0"}],
                      "owners": ["Alice", "Bob"],
                      "iconUrl": "https://user:pass@example.test/icon.png?token=secret&v=1",
                      "licenseUrl": "https://example.test/license?token=secret&lang=en",
                      "tags": ["json", "serializer"],
                      "verified": true
                    },
                    {
                      "id": "Beta",
                      "authors": "Grace Hopper",
                      "description": "Beta package",
                      "version": "1.0.0",
                      "owners": "Carol",
                      "iconUrl": "   ",
                      "licenseUrl": null,
                      "tags": "web api, http",
                      "verified": false
                    }
                  ]
                }"#,
            ),
            _ => MockResponse::status(404, "{}"),
        }
    });
    let workspace = temp_dir("search-rich-metadata");
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );
    let cancel = AtomicBool::new(false);
    let event = perform_search(&workspace, "source-a", "alpha", false, 3, &cancel);
    assert_eq!(event.outcome, NugetSearchOutcome::Results);
    assert_eq!(event.packages.len(), 2);

    let alpha = &event.packages[0];
    assert_eq!(alpha.owners, "Alice, Bob");
    assert_eq!(
        alpha.icon_url.as_deref(),
        Some("https://example.test/icon.png?v=1")
    );
    assert_eq!(
        alpha.license_url.as_deref(),
        Some("https://example.test/license?lang=en")
    );
    assert_eq!(alpha.tags, vec!["json", "serializer"]);
    assert!(alpha.verified);

    let beta = &event.packages[1];
    assert_eq!(beta.owners, "Carol");
    assert_eq!(beta.icon_url, None);
    assert_eq!(beta.license_url, None);
    assert_eq!(beta.tags, vec!["web", "api", "http"]);
    assert!(!beta.verified);

    // Search enrichment comes from the existing search response only.
    let paths = requested_paths(&server);
    assert_eq!(paths.len(), 2);
    assert_eq!(paths[0], "/v3/index.json");
    assert_eq!(paths[1], "/search");
}

#[test]
fn fetch_package_details_parses_nuspec_and_readme_from_http_feed() {
    let _lock = NUGET_PACKAGES_DETAILS_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let root = temp_dir("details-http");
    let global = root.join("empty-global");
    fs::create_dir_all(&global).unwrap();
    let _env = NugetPackagesEnvGuard::set(&global);

    let server = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        match path {
            "/v3/index.json" => v3_index(req),
            "/flat/acme.widgets/2.5.0/acme.widgets.nuspec" => MockResponse::json(acme_nuspec()),
            "/flat/acme.widgets/2.5.0/readme" => {
                MockResponse::json("# Acme Widgets\nHello from HTTP")
            }
            _ => MockResponse::status(404, "{}"),
        }
    });
    let workspace = root.join("workspace");
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );
    let cancel = AtomicBool::new(false);
    let event = perform_fetch_package_details(
        &workspace,
        "source-a",
        "Acme.Widgets",
        "2.5.0",
        42,
        &cancel,
    );
    assert_eq!(event.workspace_path, canonical(&workspace));
    assert_eq!(event.request_id, 42);
    assert_eq!(event.source_key, "source-a");
    assert_eq!(event.package_id, "Acme.Widgets");
    assert_eq!(event.version, "2.5.0");
    assert_eq!(event.error, None);
    let metadata = event.metadata.expect("metadata");
    assert_eq!(metadata.authors.as_deref(), Some("Acme Team"));
    assert_eq!(metadata.owners.as_deref(), Some("Acme Inc"));
    assert_eq!(metadata.description.as_deref(), Some("Widgets for Acme"));
    assert_eq!(metadata.license_expression.as_deref(), Some("MIT"));
    assert_eq!(
        metadata.license_url.as_deref(),
        Some("https://example.test/license")
    );
    assert_eq!(
        metadata.project_url.as_deref(),
        Some("https://example.test/acme")
    );
    assert_eq!(
        metadata.repository_url.as_deref(),
        Some("https://example.test/repo")
    );
    assert_eq!(metadata.tags, vec!["widgets", "acme"]);
    assert_eq!(metadata.published, None);
    assert_eq!(metadata.icon_path, None);
    assert_eq!(
        metadata.readme_content.as_deref(),
        Some("# Acme Widgets\nHello from HTTP")
    );
    assert_eq!(metadata.dependency_groups.len(), 2);
    assert_eq!(metadata.dependency_groups[0].target_framework, "net9.0");
    assert_eq!(
        metadata.dependency_groups[0].dependencies[0].package_id,
        "System.Text.Json"
    );
    assert_eq!(
        metadata.dependency_groups[0].dependencies[0].version_range,
        "8.0.0"
    );
    assert_eq!(
        metadata.dependency_groups[1].target_framework,
        "netstandard2.0"
    );

    let paths = requested_paths(&server);
    assert!(paths.contains(&"/v3/index.json".to_string()));
    assert!(paths.contains(&"/flat/acme.widgets/2.5.0/acme.widgets.nuspec".to_string()));
    assert!(paths.contains(&"/flat/acme.widgets/2.5.0/readme".to_string()));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn fetch_package_details_handles_missing_readme_and_missing_nuspec() {
    let _lock = NUGET_PACKAGES_DETAILS_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let root = temp_dir("details-missing");
    let global = root.join("empty-global");
    fs::create_dir_all(&global).unwrap();
    let _env = NugetPackagesEnvGuard::set(&global);

    let server = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        match path {
            "/v3/index.json" => v3_index(req),
            "/flat/acme.widgets/2.5.0/acme.widgets.nuspec" => MockResponse::json(acme_nuspec()),
            _ => MockResponse::status(404, "{}"),
        }
    });
    let workspace = root.join("workspace");
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );
    let cancel = AtomicBool::new(false);

    let event = perform_fetch_package_details(
        &workspace,
        "source-a",
        "Acme.Widgets",
        "2.5.0",
        7,
        &cancel,
    );
    assert_eq!(event.error, None);
    let metadata = event.metadata.expect("metadata despite missing readme");
    assert_eq!(metadata.authors.as_deref(), Some("Acme Team"));
    assert_eq!(metadata.readme_content, None);

    let missing = perform_fetch_package_details(
        &workspace,
        "source-a",
        "Missing.Pkg",
        "1.0.0",
        8,
        &cancel,
    );
    assert_eq!(missing.request_id, 8);
    assert_eq!(missing.metadata, None);
    let error = missing.error.expect("missing nuspec error");
    assert!(error.to_lowercase().contains("404") || error.to_lowercase().contains("not found"));

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn fetch_package_details_prefers_complete_local_cache_and_fetches_missing_readme_over_http() {
    let _lock = NUGET_PACKAGES_DETAILS_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let root = temp_dir("details-local-cache");
    let global = root.join("global-packages");
    let _env = NugetPackagesEnvGuard::set(&global);
    let package_dir = global.join("acme.widgets").join("2.5.0");
    write(
        &package_dir.join("acme.widgets.nuspec"),
        r#"<package><metadata>
  <id>Acme.Widgets</id><version>2.5.0</version>
  <authors>Local Author</authors>
  <owners>Local Owner</owners>
  <description>Local description</description>
  <icon>icon.png</icon>
  <readme>README.md</readme>
  <tags>local cached</tags>
</metadata></package>"#,
    );
    write(&package_dir.join("icon.png"), b"local-icon");

    let server = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path);
        match path {
            "/v3/index.json" => v3_index(req),
            "/flat/acme.widgets/2.5.0/acme.widgets.nuspec" => MockResponse::json(acme_nuspec()),
            "/flat/acme.widgets/2.5.0/readme" => MockResponse::json("HTTP readme"),
            _ => MockResponse::status(404, "{}"),
        }
    });
    let workspace = root.join("workspace");
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );
    let cancel = AtomicBool::new(false);

    // Local nuspec exists but the declared README is missing, so the HTTP feed fills it.
    let partial = perform_fetch_package_details(
        &workspace,
        "source-a",
        "Acme.Widgets",
        "2.5.0",
        11,
        &cancel,
    );
    assert_eq!(partial.error, None);
    let metadata = partial.metadata.expect("merged metadata");
    assert_eq!(metadata.readme_content.as_deref(), Some("HTTP readme"));
    assert_eq!(
        metadata.icon_path.as_deref(),
        Some(fs::canonicalize(package_dir.join("icon.png")).unwrap().to_string_lossy().as_ref())
    );
    let requests_after_fetch = server.request_count();
    assert!(requests_after_fetch >= 3);

    // Now the local cache is complete; no further HTTP requests are made.
    write(&package_dir.join("README.md"), "Local readme");
    let cached = perform_fetch_package_details(
        &workspace,
        "source-a",
        "Acme.Widgets",
        "2.5.0",
        12,
        &cancel,
    );
    assert_eq!(cached.error, None);
    let metadata = cached.metadata.expect("local metadata");
    assert_eq!(metadata.authors.as_deref(), Some("Local Author"));
    assert_eq!(metadata.owners.as_deref(), Some("Local Owner"));
    assert_eq!(metadata.description.as_deref(), Some("Local description"));
    assert_eq!(metadata.tags, vec!["local", "cached"]);
    assert_eq!(metadata.readme_content.as_deref(), Some("Local readme"));
    assert_eq!(
        metadata.icon_path.as_deref(),
        Some(fs::canonicalize(package_dir.join("icon.png")).unwrap().to_string_lossy().as_ref())
    );
    assert_eq!(server.request_count(), requests_after_fetch);

    // Local folder feeds return complete local metadata immediately and reject missing cache entries.
    let feed = root.join("feed");
    fs::create_dir_all(&feed).unwrap();
    write_config(
        &workspace,
        &[("local-feed", format!("file://{}", feed.display()))],
        &[],
        &[],
    );
    let local = perform_fetch_package_details(
        &workspace,
        "local-feed",
        "Acme.Widgets",
        "2.5.0",
        13,
        &cancel,
    );
    assert_eq!(local.error, None);
    assert_eq!(
        local.metadata.expect("local feed metadata").authors.as_deref(),
        Some("Local Author")
    );
    let local_missing = perform_fetch_package_details(
        &workspace,
        "local-feed",
        "Other.Pkg",
        "1.0.0",
        14,
        &cancel,
    );
    assert_eq!(local_missing.metadata, None);
    assert!(local_missing.error.is_some());
    assert_eq!(server.request_count(), requests_after_fetch);

    let unknown = perform_fetch_package_details(
        &workspace,
        "missing-source",
        "Acme.Widgets",
        "2.5.0",
        15,
        &cancel,
    );
    assert_eq!(unknown.metadata, None);
    assert!(unknown.error.unwrap_or_default().to_lowercase().contains("unknown"));
    assert_eq!(server.request_count(), requests_after_fetch);

    let _ = fs::remove_dir_all(&root);
}

#[test]
fn fetch_package_details_cancellation_and_workspace_tools_trust_gate() {
    let _lock = NUGET_PACKAGES_DETAILS_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let root = temp_dir("details-tools");
    let global = root.join("empty-global");
    fs::create_dir_all(&global).unwrap();
    let _env = NugetPackagesEnvGuard::set(&global);

    let server = MockServer::start(|req| {
        let path = req.path.split('?').next().unwrap_or(&req.path).to_string();
        match path.as_str() {
            "/v3/index.json" => v3_index(req),
            "/flat/acme.widgets/2.5.0/acme.widgets.nuspec" => {
                thread::sleep(Duration::from_millis(250));
                MockResponse::json(acme_nuspec())
            }
            "/flat/acme.widgets/2.5.0/readme" => {
                thread::sleep(Duration::from_millis(250));
                MockResponse::json("HTTP readme")
            }
            _ => MockResponse::status(404, "{}"),
        }
    });
    let workspace = root.join("workspace");
    write_config(
        &workspace,
        &[("source-a", format!("{}/v3/index.json", server.base_url()))],
        &[],
        &[],
    );

    // Direct perform cancellation while the nuspec request is in flight.
    {
        let cancel = Arc::new(AtomicBool::new(false));
        let thread_cancel = Arc::clone(&cancel);
        let thread_workspace = workspace.clone();
        let handle = thread::spawn(move || {
            perform_fetch_package_details(
                &thread_workspace,
                "source-a",
                "Acme.Widgets",
                "2.5.0",
                21,
                &thread_cancel,
            )
        });
        let deadline = Instant::now() + Duration::from_secs(5);
        while !requested_paths(&server)
            .iter()
            .any(|path| path == "/flat/acme.widgets/2.5.0/acme.widgets.nuspec")
        {
            assert!(Instant::now() < deadline, "nuspec request never arrived");
            thread::sleep(Duration::from_millis(5));
        }
        cancel.store(true, Ordering::SeqCst);
        let event = handle.join().expect("details thread");
        assert_eq!(event.request_id, 21);
        assert_eq!(event.metadata, None);
        assert_eq!(event.error, None);
    }

    let storage = temp_dir("details-storage");
    let tools = WorkspaceTools::new(
        workspace.to_string_lossy().into_owned(),
        storage.to_string_lossy().into_owned(),
    );
    let (receiver, subscription) = subscribe_channel();
    let workspace_string = canonical(&workspace);
    let requests_before = server.request_count();

    // Untrusted workspaces are rejected without any network request.
    let rejected_id =
        tools.nuget_fetch_package_details("source-a".into(), "Acme.Widgets".into(), "2.5.0".into());
    let rejected = wait_event(&receiver, Duration::from_secs(3), |event| {
        matches!(
            event,
            Event::NugetPackageDetailsLoaded(payload)
                if payload.workspace_path == workspace_string && payload.request_id == rejected_id
        )
    });
    let Event::NugetPackageDetailsLoaded(rejected) = rejected else {
        unreachable!()
    };
    assert_eq!(rejected.metadata, None);
    assert!(rejected.error.unwrap_or_default().to_lowercase().contains("restricted"));
    assert_eq!(server.request_count(), requests_before);

    assert!(tools.grant());

    // Explicit cancellation emits a cancelled details event (no metadata, no error).
    let cancelled_id =
        tools.nuget_fetch_package_details("source-a".into(), "Acme.Widgets".into(), "2.5.0".into());
    let deadline = Instant::now() + Duration::from_secs(5);
    while server.request_count() <= requests_before {
        assert!(Instant::now() < deadline, "details request never arrived");
        thread::sleep(Duration::from_millis(5));
    }
    tools.nuget_cancel_package_details(cancelled_id);
    let cancelled = wait_event(&receiver, Duration::from_secs(5), |event| {
        matches!(
            event,
            Event::NugetPackageDetailsLoaded(payload)
                if payload.request_id == cancelled_id
        )
    });
    let Event::NugetPackageDetailsLoaded(cancelled) = cancelled else {
        unreachable!()
    };
    assert_eq!(cancelled.metadata, None);
    assert_eq!(cancelled.error, None);

    // Revoking trust cancels active package details work and names the operation.
    let revoke_base = server.request_count();
    let revoke_id =
        tools.nuget_fetch_package_details("source-a".into(), "Acme.Widgets".into(), "2.5.0".into());
    let deadline = Instant::now() + Duration::from_secs(5);
    while server.request_count() <= revoke_base {
        assert!(Instant::now() < deadline, "details request never arrived");
        thread::sleep(Duration::from_millis(5));
    }
    let revocation = tools.revoke();
    assert!(revocation.interrupted.contains(&"nuget package details".to_string()));
    let revoked = wait_event(&receiver, Duration::from_secs(5), |event| {
        matches!(
            event,
            Event::NugetPackageDetailsLoaded(payload) if payload.request_id == revoke_id
        )
    });
    let Event::NugetPackageDetailsLoaded(revoked) = revoked else {
        unreachable!()
    };
    assert_eq!(revoked.metadata, None);
    assert_eq!(revoked.error, None);

    // Closing the workspace cancels active package details work too.
    assert!(tools.grant());
    let close_base = server.request_count();
    let close_id =
        tools.nuget_fetch_package_details("source-a".into(), "Acme.Widgets".into(), "2.5.0".into());
    let deadline = Instant::now() + Duration::from_secs(5);
    while server.request_count() <= close_base {
        assert!(Instant::now() < deadline, "details request never arrived");
        thread::sleep(Duration::from_millis(5));
    }
    tools.close();
    let closed = wait_event(&receiver, Duration::from_secs(5), |event| {
        matches!(
            event,
            Event::NugetPackageDetailsLoaded(payload) if payload.request_id == close_id
        )
    });
    let Event::NugetPackageDetailsLoaded(closed) = closed else {
        unreachable!()
    };
    assert_eq!(closed.metadata, None);
    assert_eq!(closed.error, None);

    assert!(mink_runtime::events::unsubscribe(subscription));
    let _ = fs::remove_dir_all(&root);
}

#[test]
fn mock_server_waits_for_delayed_request_headers() {
    let server = MockServer::start(|_| MockResponse::json("{}"));
    let mut stream = TcpStream::connect(server.addr).expect("connect mock client");
    stream
        .set_read_timeout(Some(Duration::from_secs(2)))
        .expect("client read timeout");
    // Give the server time to accept before the client sends request bytes.
    thread::sleep(Duration::from_millis(50));
    stream
        .write_all(b"GET /probe HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        .expect("write delayed request");
    let mut response = String::new();
    stream.read_to_string(&mut response).expect("read response");
    assert!(response.starts_with("HTTP/1.1 200 OK\r\n"), "unexpected response: {response:?}");
    assert_eq!(server.request_count(), 1);
}
