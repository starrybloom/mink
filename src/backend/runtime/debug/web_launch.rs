//! ASP.NET Core browser launch readiness and HTTPS development-certificate
//! diagnostics (#825).
//!
//! Readiness is driven entirely by session stdout/stderr chunks (no polling),
//! bounded per session, and resolves validated HTTP(S) URLs against the
//! listening Kestrel endpoint. HTTPS profiles check the local dev certificate
//! in a bounded background thread and never modify trust settings.

use std::collections::BTreeMap;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Arc, Mutex, MutexGuard};
use std::thread;
use std::time::{Duration, Instant};

use crate::debug::model::{
    DebugLaunchRequest, DebugWebLaunchPhase, DebugWebLaunchSnapshot,
};

pub(crate) const HTTPS_TRUST_RECOVERY_COMMAND: &str = "dotnet dev-certs https --trust";
const MAX_WEB_SESSION_STATES: usize = 128;
const MAX_WEB_LINE_BYTES: usize = 16 * 1024;
const MAX_WEB_CHUNK_CHARS: usize = 64 * 1024;
const MAX_WEB_LINES_PER_CHUNK: usize = 1_024;
const MAX_WEB_ENDPOINTS: usize = 16;
const HTTPS_CERT_CHECK_TIMEOUT: Duration = Duration::from_secs(5);
const HTTPS_CERT_CHECK_POLL: Duration = Duration::from_millis(10);

fn lock<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum DevCertStatus {
    Trusted,
    Missing,
    Untrusted,
    Failed(&'static str),
}

/// Side-effecting operations kept behind a small host seam so tests can
/// exercise browser opening and certificate status without launching a
/// browser or changing machine trust settings.
pub(crate) trait WebLaunchHost: Send + Sync {
    fn open_browser(&self, url: &str) -> Result<(), String>;
    fn check_https_cert(&self, workspace: &Path) -> DevCertStatus;
}

pub(crate) struct NativeWebLaunchHost;

impl WebLaunchHost for NativeWebLaunchHost {
    fn open_browser(&self, url: &str) -> Result<(), String> {
        if !(url.starts_with("http://") || url.starts_with("https://")) {
            return Err("Only HTTP(S) URLs can be opened.".to_string());
        }
        #[cfg(target_os = "macos")]
        let mut command = {
            let mut command = Command::new("open");
            command.arg(url);
            command
        };
        #[cfg(not(target_os = "macos"))]
        let mut command = {
            let mut command = Command::new("xdg-open");
            command.arg(url);
            command
        };
        let status = command
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .map_err(|error| format!("Could not launch the default browser: {error}"))?;
        if status.success() {
            Ok(())
        } else {
            Err(format!(
                "The default browser launcher exited with status {status}."
            ))
        }
    }

    fn check_https_cert(&self, workspace: &Path) -> DevCertStatus {
        run_dev_cert_check_with(
            |args| {
                let mut command = crate::capability::dotnet(workspace);
                command.args(args);
                command
            },
            HTTPS_CERT_CHECK_TIMEOUT,
        )
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CommandResult {
    Success,
    Exit,
    TimedOut,
    SpawnFailed,
}

fn run_bounded_command(mut command: Command, timeout: Duration) -> (CommandResult, String) {
    command
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    let mut child = match command.spawn() {
        Ok(child) => child,
        Err(error) => return (CommandResult::SpawnFailed, error.to_string()),
    };
    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                return (
                    if status.success() {
                        CommandResult::Success
                    } else {
                        CommandResult::Exit
                    },
                    status.to_string(),
                );
            }
            Ok(None) => {
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    return (CommandResult::TimedOut, "timed out".to_string());
                }
                thread::sleep(HTTPS_CERT_CHECK_POLL);
            }
            Err(error) => {
                let _ = child.kill();
                let _ = child.wait();
                return (CommandResult::SpawnFailed, error.to_string());
            }
        }
    }
}

fn run_dev_cert_check_with(
    mut make_command: impl FnMut(&[&str]) -> Command,
    timeout: Duration,
) -> DevCertStatus {
    let (check_result, _) =
        run_bounded_command(make_command(&["dev-certs", "https", "--check"]), timeout);
    match check_result {
        CommandResult::Success => {}
        CommandResult::Exit => return DevCertStatus::Missing,
        CommandResult::TimedOut => {
            return DevCertStatus::Failed(
                "Timed out checking for the ASP.NET Core HTTPS development certificate. Retry the check.",
            );
        }
        CommandResult::SpawnFailed => {
            return DevCertStatus::Failed(
                "Could not run dotnet dev-certs https --check. Verify the .NET SDK is installed and retry.",
            );
        }
    }
    let (trust_result, _) = run_bounded_command(
        make_command(&["dev-certs", "https", "--check", "--trust"]),
        timeout,
    );
    match trust_result {
        CommandResult::Success => DevCertStatus::Trusted,
        CommandResult::Exit => DevCertStatus::Untrusted,
        CommandResult::TimedOut => DevCertStatus::Failed(
            "Timed out checking whether the HTTPS development certificate is trusted. Retry the check.",
        ),
        CommandResult::SpawnFailed => DevCertStatus::Failed(
            "Could not run dotnet dev-certs https --check --trust. Verify the .NET SDK is installed and retry.",
        ),
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct HttpUrl {
    scheme: String,
    host: String,
    port: u16,
    port_explicit: bool,
    path: String,
}

impl HttpUrl {
    fn is_https(&self) -> bool {
        self.scheme == "https"
    }
}

fn default_port(scheme: &str) -> u16 {
    if scheme == "https" { 443 } else { 80 }
}

fn is_wildcard_host(host: &str) -> bool {
    matches!(host, "+" | "*" | "0.0.0.0" | "[::]" | "::")
}

fn is_loopback_alias(host: &str) -> bool {
    matches!(host, "localhost" | "127.0.0.1" | "[::1]" | "::1")
}

fn valid_host(host: &str) -> bool {
    if host.is_empty() {
        return false;
    }
    if matches!(host, "+" | "*") {
        return true;
    }
    if host.starts_with('[') {
        if !host.ends_with(']') || host.len() <= 2 {
            return false;
        }
        let inner = &host[1..host.len() - 1];
        return inner
            .chars()
            .all(|character| character.is_ascii_hexdigit() || character == ':' || character == '.');
    }
    host.chars()
        .all(|character| character.is_ascii_alphanumeric() || matches!(character, '.' | '-' | '_'))
}

fn parse_http_url(raw: &str, allow_zero_port: bool) -> Result<HttpUrl, String> {
    let raw = raw.trim();
    if raw.is_empty() {
        return Err("URL is empty.".to_string());
    }
    if raw
        .chars()
        .any(|character| character.is_whitespace() || character.is_control())
    {
        return Err("URL contains whitespace or control characters.".to_string());
    }
    let Some((scheme_raw, rest)) = raw.split_once("://") else {
        return Err("Expected an absolute http:// or https:// URL.".to_string());
    };
    let scheme = scheme_raw.to_ascii_lowercase();
    if scheme != "http" && scheme != "https" {
        return Err("Only http:// and https:// URLs are supported.".to_string());
    }
    if rest.is_empty() {
        return Err("URL is missing a host.".to_string());
    }
    let authority_end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..authority_end];
    let path = &rest[authority_end..];
    if authority.is_empty() {
        return Err("URL is missing a host.".to_string());
    }
    if authority.contains('@') {
        return Err("URL credentials are not supported.".to_string());
    }
    let (host_raw, port_raw) = if authority.starts_with('[') {
        let Some(close) = authority.find(']') else {
            return Err("IPv6 host is missing its closing bracket.".to_string());
        };
        let host = &authority[..=close];
        let remainder = &authority[close + 1..];
        if remainder.is_empty() {
            (host, None)
        } else if let Some(port) = remainder.strip_prefix(':') {
            (host, Some(port))
        } else {
            return Err("Unexpected characters after the IPv6 host.".to_string());
        }
    } else {
        let colon_count = authority.matches(':').count();
        if colon_count > 1 {
            return Err("IPv6 hosts must be enclosed in brackets.".to_string());
        }
        if let Some((host, port)) = authority.rsplit_once(':') {
            (host, Some(port))
        } else {
            (authority, None)
        }
    };
    let host = host_raw.to_ascii_lowercase();
    if !valid_host(&host) {
        return Err("URL host is invalid.".to_string());
    }
    let (port, port_explicit) = match port_raw {
        Some(value) => {
            if value.is_empty() {
                return Err("URL port is missing after ':'.".to_string());
            }
            let port = value
                .parse::<u16>()
                .map_err(|_| "URL port must be between 0 and 65535.".to_string())?;
            if port == 0 && !allow_zero_port {
                return Err("URL port must be between 1 and 65535.".to_string());
            }
            (port, true)
        }
        None => (default_port(&scheme), false),
    };
    Ok(HttpUrl {
        scheme,
        host,
        port,
        port_explicit,
        path: path.to_string(),
    })
}

fn host_matches(configured: &str, listening: &str) -> bool {
    if configured == listening || is_wildcard_host(configured) {
        return true;
    }
    is_loopback_alias(configured) && is_loopback_alias(listening)
}

fn endpoint_matches(configured: &HttpUrl, listening: &HttpUrl) -> bool {
    configured.scheme == listening.scheme
        && (configured.port == 0 || configured.port == listening.port)
        && host_matches(&configured.host, &listening.host)
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum LaunchUrl {
    Relative(String),
    Absolute(HttpUrl),
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct WebConfig {
    endpoints: Vec<HttpUrl>,
    launch_url: Option<LaunchUrl>,
}

fn parse_launch_url(raw: &str) -> Result<LaunchUrl, String> {
    let raw = raw.trim();
    if raw.is_empty() {
        return Err("Launch URL is empty.".to_string());
    }
    if raw
        .chars()
        .any(|character| character.is_whitespace() || character.is_control())
    {
        return Err("launchUrl contains whitespace or control characters.".to_string());
    }
    if raw.starts_with("//") {
        return Err("Scheme-relative launchUrl values are not supported.".to_string());
    }
    let first_segment = raw.split(['/', '?', '#']).next().unwrap_or("");
    if raw.contains("://") || first_segment.contains(':') {
        let parsed = parse_http_url(raw, false)
            .map_err(|error| format!("Invalid launchUrl ‘{raw}’: {error}"))?;
        return Ok(LaunchUrl::Absolute(parsed));
    }
    Ok(LaunchUrl::Relative(raw.to_string()))
}

fn parse_web_config(request: &DebugLaunchRequest) -> Result<WebConfig, String> {
    let raw_application_url = request
        .application_url
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .ok_or_else(|| {
            "Launch profile does not define an applicationUrl for browser launch.".to_string()
        })?;
    let mut endpoints = Vec::new();
    for part in raw_application_url.split(';') {
        let part = part.trim();
        if part.is_empty() {
            continue;
        }
        if endpoints.len() >= MAX_WEB_ENDPOINTS {
            return Err("Launch profile defines too many applicationUrl endpoints.".to_string());
        }
        endpoints.push(
            parse_http_url(part, true)
                .map_err(|error| format!("Invalid applicationUrl ‘{part}’: {error}"))?,
        );
    }
    if endpoints.is_empty() {
        return Err("Launch profile does not define a usable applicationUrl.".to_string());
    }
    let launch_url = match request
        .launch_url
        .as_deref()
        .map(str::trim)
        .filter(|value| !value.is_empty())
    {
        Some(raw) => Some(parse_launch_url(raw)?),
        None => None,
    };
    Ok(WebConfig {
        endpoints,
        launch_url,
    })
}

fn join_relative_path(base_path: &str, relative: &str) -> String {
    if relative.starts_with('/') {
        return relative.to_string();
    }
    let base_without_query = base_path.split(['?', '#']).next().unwrap_or("");
    if relative.starts_with('?') || relative.starts_with('#') {
        if base_without_query.is_empty() {
            return format!("/{relative}");
        }
        return format!("{base_without_query}{relative}");
    }
    let base_directory = if base_without_query.is_empty() || base_without_query == "/" {
        "/".to_string()
    } else if base_without_query.ends_with('/') {
        base_without_query.to_string()
    } else {
        format!("{base_without_query}/")
    };
    format!("{base_directory}{relative}")
}

fn render_origin(scheme: &str, host: &str, port: u16, port_explicit: bool) -> String {
    let mut origin = format!("{scheme}://{host}");
    if port_explicit || port != default_port(scheme) {
        origin.push_str(&format!(":{port}"));
    }
    origin
}

fn resolve_target(
    configured: &HttpUrl,
    listening: &HttpUrl,
    launch_url: &Option<LaunchUrl>,
) -> Result<(String, HttpUrl), String> {
    let target_host = if !is_wildcard_host(&configured.host) {
        configured.host.clone()
    } else if !is_wildcard_host(&listening.host) {
        listening.host.clone()
    } else {
        "localhost".to_string()
    };
    let origin = render_origin(
        &listening.scheme,
        &target_host,
        listening.port,
        listening.port_explicit || configured.port_explicit,
    );
    let raw_target = match launch_url {
        None => format!("{origin}{}", configured.path),
        Some(LaunchUrl::Relative(relative)) => {
            format!("{origin}{}", join_relative_path(&configured.path, relative))
        }
        Some(LaunchUrl::Absolute(absolute)) => {
            let host = if is_wildcard_host(&absolute.host) {
                "localhost".to_string()
            } else {
                absolute.host.clone()
            };
            format!(
                "{}{}",
                render_origin(
                    &absolute.scheme,
                    &host,
                    absolute.port,
                    absolute.port_explicit
                ),
                absolute.path
            )
        }
    };
    let parsed = parse_http_url(&raw_target, false)
        .map_err(|error| format!("Resolved URL is invalid: {error}"))?;
    Ok((raw_target, parsed))
}

fn strip_ansi_codes(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut chars = input.chars().peekable();
    while let Some(character) = chars.next() {
        if character == '\x1b' {
            match chars.peek().copied() {
                Some('[') => {
                    chars.next();
                    for next in chars.by_ref() {
                        if ('@'..='~').contains(&next) {
                            break;
                        }
                    }
                }
                Some(']') => {
                    chars.next();
                    while let Some(next) = chars.next() {
                        if next == '\x07' {
                            break;
                        }
                        if next == '\x1b' && chars.peek() == Some(&'\\') {
                            chars.next();
                            break;
                        }
                    }
                }
                Some(_) => {
                    chars.next();
                }
                None => {}
            }
        } else {
            out.push(character);
        }
    }
    out
}

fn parse_listening_line(line: &str) -> Option<HttpUrl> {
    let clean = strip_ansi_codes(line);
    let lower = clean.to_ascii_lowercase();
    const MARKER: &str = "now listening on:";
    let index = lower.find(MARKER)?;
    let rest = clean[index + MARKER.len()..].trim();
    let candidate = rest.split_whitespace().next()?;
    let url = parse_http_url(candidate, false).ok()?;
    if url.port == 0 {
        return None;
    }
    Some(url)
}

struct LineBuffer {
    pending: String,
}

impl LineBuffer {
    fn new() -> Self {
        Self {
            pending: String::new(),
        }
    }

    fn push(&mut self, chunk: &str) -> Vec<String> {
        let mut lines = Vec::new();
        for character in chunk.chars().take(MAX_WEB_CHUNK_CHARS) {
            match character {
                '\n' => {
                    let mut line = std::mem::take(&mut self.pending);
                    if line.ends_with('\r') {
                        line.pop();
                    }
                    if lines.len() < MAX_WEB_LINES_PER_CHUNK {
                        lines.push(line);
                    }
                }
                '\r' => {
                    let line = std::mem::take(&mut self.pending);
                    if lines.len() < MAX_WEB_LINES_PER_CHUNK {
                        lines.push(line);
                    }
                }
                other => {
                    if self.pending.len() + other.len_utf8() > MAX_WEB_LINE_BYTES {
                        self.pending.clear();
                    }
                    self.pending.push(other);
                }
            }
        }
        lines
    }
}

struct LineBuffers {
    stdout: LineBuffer,
    stderr: LineBuffer,
}

impl LineBuffers {
    fn new() -> Self {
        Self {
            stdout: LineBuffer::new(),
            stderr: LineBuffer::new(),
        }
    }

    fn push(&mut self, is_stderr: bool, chunk: &str) -> Vec<String> {
        if is_stderr {
            self.stderr.push(chunk)
        } else {
            self.stdout.push(chunk)
        }
    }
}

struct WebSession {
    phase: DebugWebLaunchPhase,
    url: Option<String>,
    message: String,
    recovery_command: Option<String>,
    config: Option<WebConfig>,
    lines: LineBuffers,
    matched: Option<(usize, HttpUrl)>,
    target_url: Option<String>,
    target_is_https: bool,
    check_generation: u64,
    check_in_flight: bool,
    cert_verified: bool,
    browser_open_attempted: bool,
    finished: bool,
}

impl WebSession {
    fn snapshot(&self, session_id: u64) -> DebugWebLaunchSnapshot {
        DebugWebLaunchSnapshot {
            session_id,
            phase: self.phase,
            url: self.url.clone(),
            message: self.message.clone(),
            recovery_command: self.recovery_command.clone(),
        }
    }

    fn disabled() -> Self {
        Self {
            phase: DebugWebLaunchPhase::Disabled,
            url: None,
            message: "Browser launch is disabled for this launch profile.".to_string(),
            recovery_command: None,
            config: None,
            lines: LineBuffers::new(),
            matched: None,
            target_url: None,
            target_is_https: false,
            check_generation: 0,
            check_in_flight: false,
            cert_verified: false,
            browser_open_attempted: false,
            finished: false,
        }
    }

    fn failed(message: impl Into<String>) -> Self {
        Self {
            phase: DebugWebLaunchPhase::Failed,
            url: None,
            message: message.into(),
            recovery_command: None,
            config: None,
            lines: LineBuffers::new(),
            matched: None,
            target_url: None,
            target_is_https: false,
            check_generation: 0,
            check_in_flight: false,
            cert_verified: false,
            browser_open_attempted: false,
            finished: false,
        }
    }

    fn waiting(config: WebConfig) -> Self {
        Self {
            phase: DebugWebLaunchPhase::Waiting,
            url: None,
            message: "Waiting for the web server to listen before opening the browser.".to_string(),
            recovery_command: None,
            config: Some(config),
            lines: LineBuffers::new(),
            matched: None,
            target_url: None,
            target_is_https: false,
            check_generation: 0,
            check_in_flight: false,
            cert_verified: false,
            browser_open_attempted: false,
            finished: false,
        }
    }
}

fn initial_target_is_https(config: &WebConfig) -> bool {
    match &config.launch_url {
        Some(LaunchUrl::Absolute(url)) => url.is_https(),
        _ => config.endpoints.first().is_some_and(HttpUrl::is_https),
    }
}

pub(crate) struct WebLaunchManager {
    workspace: PathBuf,
    host: Arc<dyn WebLaunchHost>,
    sessions: Mutex<BTreeMap<u64, WebSession>>,
}

enum NextAction {
    None,
    StartCertificateCheck { generation: u64 },
    OpenBrowser { url: String },
    Dispatch(DebugWebLaunchSnapshot),
}

impl WebLaunchManager {
    pub(crate) fn new(workspace: PathBuf, host: Arc<dyn WebLaunchHost>) -> Self {
        Self {
            workspace,
            host,
            sessions: Mutex::new(BTreeMap::new()),
        }
    }

    pub(crate) fn new_native(workspace: PathBuf) -> Self {
        Self::new(workspace, Arc::new(NativeWebLaunchHost))
    }

    pub(crate) fn begin(self: &Arc<Self>, session_id: u64, request: &DebugLaunchRequest) {
        let application_url = request
            .application_url
            .as_deref()
            .map(str::trim)
            .filter(|value| !value.is_empty());
        if !request.launch_browser && application_url.is_none() {
            return;
        }
        let mut initial_check_generation = None;
        let session = if !request.launch_browser {
            WebSession::disabled()
        } else {
            match parse_web_config(request) {
                Ok(config) => {
                    let mut session = WebSession::waiting(config);
                    if initial_target_is_https(
                        session.config.as_ref().expect("waiting session has config"),
                    ) {
                        session.target_is_https = true;
                        session.check_generation = 1;
                        session.check_in_flight = true;
                        session.message =
                            "Checking the local HTTPS development certificate...".to_string();
                        initial_check_generation = Some(1);
                    }
                    session
                }
                Err(message) => WebSession::failed(message),
            }
        };
        let snapshot = session.snapshot(session_id);
        {
            let mut sessions = lock(&self.sessions);
            while sessions.len() >= MAX_WEB_SESSION_STATES {
                let Some(oldest) = sessions.keys().next().copied() else {
                    break;
                };
                sessions.remove(&oldest);
            }
            sessions.insert(session_id, session);
        }
        crate::events::dispatch(snapshot);
        if let Some(generation) = initial_check_generation {
            self.spawn_certificate_check(session_id, generation);
        }
    }

    pub(crate) fn snapshot(&self, session_id: u64) -> Option<DebugWebLaunchSnapshot> {
        let sessions = lock(&self.sessions);
        sessions
            .get(&session_id)
            .map(|session| session.snapshot(session_id))
    }

    pub(crate) fn feed_output(
        self: &Arc<Self>,
        session_id: u64,
        is_stderr: bool,
        chunk: &str,
    ) {
        if chunk.is_empty() {
            return;
        }
        let (action, snapshot) = {
            let mut sessions = lock(&self.sessions);
            let Some(session) = sessions.get_mut(&session_id) else {
                return;
            };
            if session.finished
                || session.target_url.is_some()
                || session.browser_open_attempted
                || session.config.is_none()
                || !matches!(
                    session.phase,
                    DebugWebLaunchPhase::Waiting
                        | DebugWebLaunchPhase::MissingCertificate
                        | DebugWebLaunchPhase::UntrustedCertificate
                        | DebugWebLaunchPhase::Failed
                )
            {
                return;
            }
            let lines = session.lines.push(is_stderr, chunk);
            if lines.is_empty() {
                return;
            }
            let Some(config) = session.config.as_ref() else {
                return;
            };
            let mut matched = session.matched.clone();
            for line in lines {
                if let Some(listening) = parse_listening_line(&line)
                    && let Some(index) = config
                        .endpoints
                        .iter()
                        .position(|configured| endpoint_matches(configured, &listening))
                    && matched
                        .as_ref()
                        .is_none_or(|(current_index, _)| index < *current_index)
                {
                    matched = Some((index, listening));
                }
            }
            session.matched = matched.clone();
            let Some((index, listening)) = matched else {
                return;
            };
            let resolved = resolve_target(
                &config.endpoints[index],
                &listening,
                &config.launch_url,
            );
            match resolved {
                Err(message) => {
                    session.phase = DebugWebLaunchPhase::Failed;
                    session.message = message;
                    session.recovery_command = None;
                    (
                        NextAction::None,
                        Some(session.snapshot(session_id)),
                    )
                }
                Ok((target_url, parsed)) => {
                    session.target_url = Some(target_url.clone());
                    session.url = Some(target_url.clone());
                    let target_is_https = parsed.is_https();
                    if !target_is_https && session.target_is_https {
                        // The selected endpoint is HTTP; discard any early
                        // HTTPS certificate check for the other endpoint.
                        session.check_generation =
                            session.check_generation.wrapping_add(1);
                        session.check_in_flight = false;
                        session.cert_verified = false;
                    }
                    session.target_is_https = target_is_https;
                    if !target_is_https {
                        if !matches!(session.phase, DebugWebLaunchPhase::Waiting) {
                            session.phase = DebugWebLaunchPhase::Waiting;
                            session.recovery_command = None;
                        }
                        (
                            NextAction::OpenBrowser {
                                url: target_url,
                            },
                            None,
                        )
                    } else if session.cert_verified {
                        (
                            NextAction::OpenBrowser {
                                url: target_url,
                            },
                            None,
                        )
                    } else if session.check_in_flight {
                        (NextAction::None, None)
                    } else if matches!(session.phase, DebugWebLaunchPhase::Waiting) {
                        session.check_generation = session.check_generation.wrapping_add(1);
                        session.check_in_flight = true;
                        session.message =
                            "Checking the local HTTPS development certificate...".to_string();
                        let generation = session.check_generation;
                        (
                            NextAction::StartCertificateCheck { generation },
                            Some(session.snapshot(session_id)),
                        )
                    } else {
                        // Early certificate result was missing/untrusted/failed;
                        // record the resolved URL for the recovery screen without
                        // opening the browser.
                        (
                            NextAction::None,
                            Some(session.snapshot(session_id)),
                        )
                    }
                }
            }
        };
        if let Some(snapshot) = snapshot {
            crate::events::dispatch(snapshot);
        }
        match action {
            NextAction::None => {}
            NextAction::StartCertificateCheck { generation } => {
                self.spawn_certificate_check(session_id, generation);
            }
            NextAction::OpenBrowser { url } => {
                self.open_browser_once(session_id, None, &url);
            }
            NextAction::Dispatch(snapshot) => {
                crate::events::dispatch(snapshot);
            }
        }
    }

    fn spawn_certificate_check(self: &Arc<Self>, session_id: u64, generation: u64) {
        let manager = Arc::clone(self);
        let host = Arc::clone(&self.host);
        let workspace = self.workspace.clone();
        let spawn = thread::Builder::new()
            .name(format!("mink-web-cert-{session_id}"))
            .spawn(move || {
                let status = catch_unwind(AssertUnwindSafe(|| host.check_https_cert(&workspace)))
                    .unwrap_or(DevCertStatus::Failed(
                        "The HTTPS development certificate check failed unexpectedly.",
                    ));
                manager.complete_certificate_check(session_id, generation, status);
            });
        if spawn.is_err() {
            self.complete_certificate_check(
                session_id,
                generation,
                DevCertStatus::Failed(
                    "Could not start the HTTPS development certificate check.",
                ),
            );
        }
    }

    fn complete_certificate_check(
        self: &Arc<Self>,
        session_id: u64,
        generation: u64,
        status: DevCertStatus,
    ) {
        let next = {
            let mut sessions = lock(&self.sessions);
            let Some(session) = sessions.get_mut(&session_id) else {
                return;
            };
            if session.phase != DebugWebLaunchPhase::Waiting
                || !session.check_in_flight
                || session.check_generation != generation
            {
                return;
            }
            session.check_in_flight = false;
            let target_url = session.target_url.clone();
            match status {
                DevCertStatus::Trusted => {
                    session.cert_verified = true;
                    if let Some(target_url) = target_url {
                        NextAction::OpenBrowser { url: target_url }
                    } else {
                        session.phase = DebugWebLaunchPhase::Waiting;
                        session.message =
                            "Waiting for the web server to listen before opening the browser."
                                .to_string();
                        session.recovery_command = None;
                        NextAction::Dispatch(session.snapshot(session_id))
                    }
                }
                DevCertStatus::Missing => {
                    session.cert_verified = false;
                    session.phase = DebugWebLaunchPhase::MissingCertificate;
                    session.url = target_url.clone();
                    session.message = "The ASP.NET Core HTTPS development certificate is missing. Run the command below in Terminal to create and trust it, then choose Check Again.".to_string();
                    session.recovery_command =
                        Some(HTTPS_TRUST_RECOVERY_COMMAND.to_string());
                    NextAction::Dispatch(session.snapshot(session_id))
                }
                DevCertStatus::Untrusted => {
                    session.cert_verified = false;
                    session.phase = DebugWebLaunchPhase::UntrustedCertificate;
                    session.url = target_url.clone();
                    session.message = "The ASP.NET Core HTTPS development certificate is not trusted on this Mac. Run the command below in Terminal and confirm the macOS keychain prompt, then choose Check Again.".to_string();
                    session.recovery_command =
                        Some(HTTPS_TRUST_RECOVERY_COMMAND.to_string());
                    NextAction::Dispatch(session.snapshot(session_id))
                }
                DevCertStatus::Failed(message) => {
                    session.cert_verified = false;
                    session.phase = DebugWebLaunchPhase::Failed;
                    session.url = target_url;
                    session.message = message.to_string();
                    session.recovery_command = None;
                    NextAction::Dispatch(session.snapshot(session_id))
                }
            }
        };
        match next {
            NextAction::OpenBrowser { url } => {
                self.open_browser_once(session_id, Some(generation), &url);
            }
            NextAction::Dispatch(snapshot) => {
                crate::events::dispatch(snapshot);
            }
            NextAction::None => {}
            NextAction::StartCertificateCheck { .. } => {}
        }
    }

    fn open_browser_once(
        self: &Arc<Self>,
        session_id: u64,
        expected_generation: Option<u64>,
        url: &str,
    ) {
        let host = {
            let mut sessions = lock(&self.sessions);
            let Some(session) = sessions.get_mut(&session_id) else {
                return;
            };
            if session.phase != DebugWebLaunchPhase::Waiting
                || session.browser_open_attempted
                || session.target_url.as_deref() != Some(url)
            {
                return;
            }
            if expected_generation.is_some_and(|generation| {
                session.check_generation != generation || session.check_in_flight
            }) {
                return;
            }
            session.browser_open_attempted = true;
            Arc::clone(&self.host)
        };
        let opened = host.open_browser(url);
        let snapshot = {
            let mut sessions = lock(&self.sessions);
            let Some(session) = sessions.get_mut(&session_id) else {
                return;
            };
            if session.phase != DebugWebLaunchPhase::Waiting
                || session.target_url.as_deref() != Some(url)
            {
                return;
            }
            session.url = Some(url.to_string());
            match opened {
                Ok(()) => {
                    session.phase = DebugWebLaunchPhase::Opened;
                    session.message = format!("Opened {url} in the default browser.");
                    session.recovery_command = None;
                }
                Err(error) => {
                    session.phase = DebugWebLaunchPhase::Failed;
                    session.message = format!(
                        "The web server is listening at {url}, but the default browser could not be opened: {error}"
                    );
                    session.recovery_command = None;
                }
            }
            session.snapshot(session_id)
        };
        crate::events::dispatch(snapshot);
    }

    pub(crate) fn finish_session(&self, session_id: u64) {
        let snapshot = {
            let mut sessions = lock(&self.sessions);
            let Some(session) = sessions.get_mut(&session_id) else {
                return;
            };
            session.finished = true;
            if session.phase != DebugWebLaunchPhase::Waiting {
                return;
            }
            let checking_certificate = session.check_in_flight;
            session.phase = DebugWebLaunchPhase::Failed;
            session.check_in_flight = false;
            session.check_generation = session.check_generation.wrapping_add(1);
            session.recovery_command = None;
            session.message = if checking_certificate {
                "The debug session ended before the HTTPS development certificate check finished."
                    .to_string()
            } else {
                "The debug session ended before the web server started listening.".to_string()
            };
            session.snapshot(session_id)
        };
        crate::events::dispatch(snapshot);
    }

    pub(crate) fn evict_session(&self, session_id: u64) {
        lock(&self.sessions).remove(&session_id);
    }

    pub(crate) fn recheck_certificate(
        self: &Arc<Self>,
        session_id: u64,
    ) -> Option<DebugWebLaunchSnapshot> {
        let (snapshot, generation) = {
            let mut sessions = lock(&self.sessions);
            let session = sessions.get_mut(&session_id)?;
            if session.finished {
                return Some(session.snapshot(session_id));
            }
            let eligible = matches!(
                session.phase,
                DebugWebLaunchPhase::MissingCertificate
                    | DebugWebLaunchPhase::UntrustedCertificate
            ) || (session.phase == DebugWebLaunchPhase::Failed
                && session.target_is_https
                && !session.browser_open_attempted);
            if !eligible || session.check_in_flight || !session.target_is_https {
                return Some(session.snapshot(session_id));
            }
            session.phase = DebugWebLaunchPhase::Waiting;
            session.message = "Checking the local HTTPS development certificate...".to_string();
            session.recovery_command = None;
            session.cert_verified = false;
            session.check_in_flight = true;
            session.check_generation = session.check_generation.wrapping_add(1);
            let generation = session.check_generation;
            (session.snapshot(session_id), generation)
        };
        crate::events::dispatch(snapshot.clone());
        self.spawn_certificate_check(session_id, generation);
        Some(snapshot)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Condvar;

    struct CheckGate {
        released: Mutex<bool>,
        cv: Condvar,
    }

    struct FakeHost {
        cert_statuses: Mutex<Vec<DevCertStatus>>,
        default_cert_status: DevCertStatus,
        open_error: Mutex<Option<String>>,
        opened: Mutex<Vec<String>>,
        cert_checks: AtomicUsize,
        block_check: Mutex<Option<Arc<CheckGate>>>,
        check_started: Mutex<Option<Arc<AtomicUsize>>>,
    }

    impl FakeHost {
        fn new(default_cert_status: DevCertStatus) -> Arc<Self> {
            Arc::new(Self {
                cert_statuses: Mutex::new(Vec::new()),
                default_cert_status,
                open_error: Mutex::new(None),
                opened: Mutex::new(Vec::new()),
                cert_checks: AtomicUsize::new(0),
                block_check: Mutex::new(None),
                check_started: Mutex::new(None),
            })
        }

        fn push_cert_status(&self, status: DevCertStatus) {
            lock(&self.cert_statuses).push(status);
        }

        fn opened_urls(&self) -> Vec<String> {
            lock(&self.opened).clone()
        }
    }

    impl WebLaunchHost for FakeHost {
        fn open_browser(&self, url: &str) -> Result<(), String> {
            lock(&self.opened).push(url.to_string());
            if let Some(error) = lock(&self.open_error).clone() {
                return Err(error);
            }
            Ok(())
        }

        fn check_https_cert(&self, _workspace: &Path) -> DevCertStatus {
            self.cert_checks.fetch_add(1, Ordering::SeqCst);
            if let Some(started) = lock(&self.check_started).clone() {
                started.store(1, Ordering::SeqCst);
            }
            if let Some(block) = lock(&self.block_check).clone() {
                let mut released = lock(&block.released);
                while !*released {
                    released = block
                        .cv
                        .wait(released)
                        .unwrap_or_else(|poisoned| poisoned.into_inner());
                }
            }
            lock(&self.cert_statuses)
                .pop()
                .unwrap_or(self.default_cert_status)
        }
    }

    fn web_request(application_url: Option<&str>, launch_browser: bool, launch_url: Option<&str>) -> DebugLaunchRequest {
        DebugLaunchRequest {
            project_path: "/tmp/Web.csproj".to_string(),
            target_path: "/tmp/Web.csproj".to_string(),
            program_path: "/tmp/Web.dll".to_string(),
            working_dir: "/tmp".to_string(),
            args: Vec::new(),
            env: Vec::new(),
            configuration: "Debug".to_string(),
            framework: None,
            profile_name: None,
            stop_at_entry: false,
            just_my_code: true,
            step_over_properties_and_operators: true,
            hot_reload_enabled: false,
            diagnostic_tools_enabled: false,
            bundled_debugger_dir: None,
            bundled_hot_reload_dir: None,
            application_url: application_url.map(str::to_string),
            application_input: false,
            launch_browser,
            launch_url: launch_url.map(str::to_string),
        }
    }

    fn wait_until(mut predicate: impl FnMut() -> bool) {
        let deadline = Instant::now() + Duration::from_secs(3);
        while Instant::now() < deadline {
            if predicate() {
                return;
            }
            thread::sleep(Duration::from_millis(5));
        }
        assert!(predicate(), "timed out waiting for web launch condition");
    }

    #[test]
    fn parses_and_validates_http_urls() {
        let url = parse_http_url("HTTP://LocalHost:5080/base?x=1", true).unwrap();
        assert_eq!(url.scheme, "http");
        assert_eq!(url.host, "localhost");
        assert_eq!(url.port, 5080);
        assert_eq!(url.path, "/base?x=1");
        let dynamic = parse_http_url("http://localhost:0", true).unwrap();
        assert_eq!(dynamic.port, 0);
        assert!(parse_http_url("http://localhost:0", false).is_err());
        assert!(parse_http_url("https://[::1]:7443", false).is_ok());
        assert!(parse_http_url("https://0.0.0.0:7443", false).is_ok());
        assert!(parse_http_url("ftp://localhost:21", false).is_err());
        assert!(parse_http_url("javascript:alert(1)", false).is_err());
        assert!(parse_http_url("http://localhost:abc", false).is_err());
        assert!(parse_http_url("http://user:pass@localhost:80", false).is_err());
        assert_eq!(parse_launch_url("swagger/index.html").unwrap(), LaunchUrl::Relative("swagger/index.html".to_string()));
        assert_eq!(parse_launch_url("/api?x=1").unwrap(), LaunchUrl::Relative("/api?x=1".to_string()));
        assert!(matches!(parse_launch_url("https://localhost:7080/app").unwrap(), LaunchUrl::Absolute(_)));
        assert!(parse_launch_url("javascript:alert(1)").is_err());
        assert!(parse_launch_url("//evil.example").is_err());
    }

    #[test]
    fn resolves_relative_missing_dynamic_and_multiple_endpoints() {
        let listening = parse_http_url("http://127.0.0.1:51234", false).unwrap();
        let configured = parse_http_url("http://localhost:0", true).unwrap();
        let (target, _) = resolve_target(&configured, &listening, &None).unwrap();
        assert_eq!(target, "http://localhost:51234");
        let relative = Some(parse_launch_url("swagger/index.html").unwrap());
        let (target, _) = resolve_target(&configured, &listening, &relative).unwrap();
        assert_eq!(target, "http://localhost:51234/swagger/index.html");
        let leading = Some(parse_launch_url("/health").unwrap());
        let (target, _) = resolve_target(&configured, &listening, &leading).unwrap();
        assert_eq!(target, "http://localhost:51234/health");
        let wildcard = parse_http_url("http://0.0.0.0:51234", true).unwrap();
        let wildcard_listening = parse_http_url("http://0.0.0.0:51234", false).unwrap();
        let (target, _) = resolve_target(&wildcard, &wildcard_listening, &None).unwrap();
        assert_eq!(target, "http://localhost:51234");
        assert!(endpoint_matches(
            &parse_http_url("https://localhost:7080", true).unwrap(),
            &parse_http_url("https://localhost:7080", false).unwrap()
        ));
        assert!(!endpoint_matches(
            &parse_http_url("https://localhost:7080", true).unwrap(),
            &parse_http_url("http://localhost:7080", false).unwrap()
        ));
    }

    #[test]
    fn disabled_and_invalid_configurations_are_explicit_without_opening() {
        let host = FakeHost::new(DevCertStatus::Trusted);
        let manager = Arc::new(WebLaunchManager::new(PathBuf::from("/tmp"), host.clone()));
        manager.begin(
            1,
            &web_request(Some("http://localhost:5080"), false, None),
        );
        let disabled = manager.snapshot(1).unwrap();
        assert_eq!(disabled.phase, DebugWebLaunchPhase::Disabled);
        manager.feed_output(1, false, "Now listening on: http://localhost:5080\n");
        assert!(host.opened_urls().is_empty());
        assert!(host.cert_checks.load(Ordering::SeqCst) == 0);

        manager.begin(2, &web_request(None, false, None));
        assert!(manager.snapshot(2).is_none());

        manager.begin(3, &web_request(None, true, None));
        assert_eq!(manager.snapshot(3).unwrap().phase, DebugWebLaunchPhase::Failed);
        manager.begin(
            4,
            &web_request(Some("http://localhost:5080"), true, Some("javascript:alert(1)")),
        );
        let failed = manager.snapshot(4).unwrap();
        assert_eq!(failed.phase, DebugWebLaunchPhase::Failed);
        assert!(failed.message.contains("http"));
        manager.begin(
            5,
            &web_request(Some("ftp://localhost:21"), true, None),
        );
        let invalid_url = manager.snapshot(5).unwrap();
        assert_eq!(invalid_url.phase, DebugWebLaunchPhase::Failed);
        assert!(invalid_url.message.contains("applicationUrl"));
        assert!(host.opened_urls().is_empty());

        // Missing launchUrl opens the validated applicationUrl itself.
        manager.begin(6, &web_request(Some("http://localhost:5080"), true, None));
        manager.feed_output(6, false, "Now listening on: http://localhost:5080\n");
        wait_until(|| manager.snapshot(6).unwrap().phase == DebugWebLaunchPhase::Opened);
        assert_eq!(host.opened_urls(), vec!["http://localhost:5080"]);
    }

    #[test]
    fn parses_chunked_listening_output_and_opens_once_for_http() {
        let host = FakeHost::new(DevCertStatus::Trusted);
        let manager = Arc::new(WebLaunchManager::new(PathBuf::from("/tmp"), host.clone()));
        manager.begin(
            1,
            &web_request(Some("http://localhost:5080"), true, Some("swagger")),
        );
        assert_eq!(manager.snapshot(1).unwrap().phase, DebugWebLaunchPhase::Waiting);
        manager.feed_output(1, false, "info: Microsoft.Hosting.Lifetime[14]\n      Now lis");
        assert!(host.opened_urls().is_empty());
        manager.feed_output(1, false, "tening on: \x1b[32mhttp://localhost:5080\x1b[0m\n");
        wait_until(|| manager.snapshot(1).unwrap().phase == DebugWebLaunchPhase::Opened);
        assert_eq!(host.opened_urls(), vec!["http://localhost:5080/swagger"]);
        // Repeated output and duplicate readiness lines must not open twice.
        manager.feed_output(1, false, "Now listening on: http://localhost:5080\n");
        thread::sleep(Duration::from_millis(30));
        assert_eq!(host.opened_urls().len(), 1);
        assert_eq!(host.cert_checks.load(Ordering::SeqCst), 0);
        let snapshot = manager.snapshot(1).unwrap();
        assert_eq!(snapshot.url.as_deref(), Some("http://localhost:5080/swagger"));
        assert!(snapshot.recovery_command.is_none());

        // Stderr chunks are reassembled independently and trigger readiness too.
        let stderr_host = FakeHost::new(DevCertStatus::Trusted);
        let stderr_manager = Arc::new(WebLaunchManager::new(
            PathBuf::from("/tmp"),
            stderr_host.clone(),
        ));
        stderr_manager.begin(2, &web_request(Some("http://localhost:5080"), true, None));
        stderr_manager.feed_output(2, true, "Now list");
        stderr_manager.feed_output(2, true, "ening on: http://localhost:5080\n");
        wait_until(|| stderr_manager.snapshot(2).unwrap().phase == DebugWebLaunchPhase::Opened);
        assert_eq!(stderr_host.opened_urls(), vec!["http://localhost:5080"]);
    }

    #[test]
    fn multiple_endpoints_and_dynamic_ports_select_the_listening_endpoint() {
        let host = FakeHost::new(DevCertStatus::Trusted);
        let manager = Arc::new(WebLaunchManager::new(PathBuf::from("/tmp"), host.clone()));
        manager.begin(
            1,
            &web_request(
                Some("https://localhost:7080;http://localhost:5080"),
                true,
                Some("/status"),
            ),
        );
        // Both lines arrive in one chunk; first configured endpoint wins.
        manager.feed_output(
            1,
            false,
            "Now listening on: http://localhost:5080\nNow listening on: https://localhost:7080\n",
        );
        wait_until(|| manager.snapshot(1).unwrap().phase == DebugWebLaunchPhase::Opened);
        assert_eq!(host.opened_urls(), vec!["https://localhost:7080/status"]);
        assert_eq!(host.cert_checks.load(Ordering::SeqCst), 1);

        let host_dynamic = FakeHost::new(DevCertStatus::Trusted);
        let manager_dynamic = Arc::new(WebLaunchManager::new(
            PathBuf::from("/tmp"),
            host_dynamic.clone(),
        ));
        manager_dynamic.begin(
            2,
            &web_request(Some("http://localhost:0"), true, Some("api/values")),
        );
        manager_dynamic.feed_output(2, false, "Now listening on: http://localhost:54321\n");
        wait_until(|| manager_dynamic.snapshot(2).unwrap().phase == DebugWebLaunchPhase::Opened);
        assert_eq!(
            host_dynamic.opened_urls(),
            vec!["http://localhost:54321/api/values"]
        );
        assert_eq!(host_dynamic.cert_checks.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn https_checks_distinguish_missing_untrusted_trusted_and_recheck_opens_once() {
        let host = FakeHost::new(DevCertStatus::Untrusted);
        let manager = Arc::new(WebLaunchManager::new(PathBuf::from("/tmp"), host.clone()));
        manager.begin(
            1,
            &web_request(Some("https://localhost:7080"), true, Some("/swagger")),
        );
        manager.feed_output(1, false, "Now listening on: https://localhost:7080\n");
        wait_until(|| {
            manager.snapshot(1).unwrap().phase == DebugWebLaunchPhase::UntrustedCertificate
        });
        let untrusted = manager.snapshot(1).unwrap();
        assert_eq!(
            untrusted.recovery_command.as_deref(),
            Some(HTTPS_TRUST_RECOVERY_COMMAND)
        );
        assert!(untrusted.message.contains("not trusted"));
        assert!(host.opened_urls().is_empty());

        host.push_cert_status(DevCertStatus::Missing);
        let waiting = manager.recheck_certificate(1).unwrap();
        assert_eq!(waiting.phase, DebugWebLaunchPhase::Waiting);
        wait_until(|| {
            manager.snapshot(1).unwrap().phase == DebugWebLaunchPhase::MissingCertificate
        });
        let missing = manager.snapshot(1).unwrap();
        assert_eq!(
            missing.recovery_command.as_deref(),
            Some(HTTPS_TRUST_RECOVERY_COMMAND)
        );
        assert!(missing.message.contains("missing"));
        assert!(host.opened_urls().is_empty());

        host.push_cert_status(DevCertStatus::Trusted);
        let waiting = manager.recheck_certificate(1).unwrap();
        assert_eq!(waiting.phase, DebugWebLaunchPhase::Waiting);
        wait_until(|| manager.snapshot(1).unwrap().phase == DebugWebLaunchPhase::Opened);
        assert_eq!(host.opened_urls(), vec!["https://localhost:7080/swagger"]);
        // A later recheck is a no-op and does not open again.
        let opened = manager.recheck_certificate(1).unwrap();
        assert_eq!(opened.phase, DebugWebLaunchPhase::Opened);
        assert_eq!(host.opened_urls().len(), 1);
    }

    #[test]
    fn early_https_check_surfaces_status_before_listening_and_opens_after_trusted_recheck() {
        let host = FakeHost::new(DevCertStatus::Untrusted);
        let manager = Arc::new(WebLaunchManager::new(PathBuf::from("/tmp"), host.clone()));
        manager.begin(
            1,
            &web_request(Some("https://localhost:7080"), true, Some("/swagger")),
        );
        wait_until(|| {
            manager
                .snapshot(1)
                .is_some_and(|snapshot| snapshot.phase == DebugWebLaunchPhase::UntrustedCertificate)
        });
        assert_eq!(manager.snapshot(1).unwrap().url, None);
        assert!(host.opened_urls().is_empty());

        host.push_cert_status(DevCertStatus::Trusted);
        manager.recheck_certificate(1);
        wait_until(|| {
            manager.snapshot(1).is_some_and(|snapshot| {
                snapshot.phase == DebugWebLaunchPhase::Waiting && snapshot.url.is_none()
            })
        });
        assert!(host.opened_urls().is_empty());
        manager.feed_output(1, false, "Now listening on: https://localhost:7080\n");
        wait_until(|| manager.snapshot(1).unwrap().phase == DebugWebLaunchPhase::Opened);
        assert_eq!(host.opened_urls(), vec!["https://localhost:7080/swagger"]);
        assert_eq!(host.cert_checks.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn browser_failure_is_reported_once_and_stop_before_readiness_ignores_late_output_and_checks() {
        let host = FakeHost::new(DevCertStatus::Trusted);
        *lock(&host.open_error) = Some("open failed".to_string());
        let manager = Arc::new(WebLaunchManager::new(PathBuf::from("/tmp"), host.clone()));
        manager.begin(
            1,
            &web_request(Some("http://localhost:5080"), true, None),
        );
        manager.feed_output(1, false, "Now listening on: http://localhost:5080\n");
        wait_until(|| manager.snapshot(1).unwrap().phase == DebugWebLaunchPhase::Failed);
        assert_eq!(host.opened_urls().len(), 1);
        let failed = manager.snapshot(1).unwrap();
        assert!(failed.message.contains("could not be opened"));
        manager.feed_output(1, false, "Now listening on: http://localhost:5080\n");
        assert_eq!(host.opened_urls().len(), 1);

        // Block the certificate check, stop the session before readiness, then
        // release the background check; it must not open the browser or update
        // the failed state.
        let blocking_host = FakeHost::new(DevCertStatus::Trusted);
        let release = Arc::new(CheckGate {
            released: Mutex::new(false),
            cv: Condvar::new(),
        });
        *lock(&blocking_host.block_check) = Some(Arc::clone(&release));
        let started = Arc::new(AtomicUsize::new(0));
        *lock(&blocking_host.check_started) = Some(Arc::clone(&started));
        let manager = Arc::new(WebLaunchManager::new(
            PathBuf::from("/tmp"),
            blocking_host.clone(),
        ));
        manager.begin(
            2,
            &web_request(Some("https://localhost:7080"), true, None),
        );
        manager.feed_output(2, false, "Now listening on: https://localhost:7080\n");
        wait_until(|| started.load(Ordering::SeqCst) == 1);
        manager.finish_session(2);
        let stopped = manager.snapshot(2).unwrap();
        assert_eq!(stopped.phase, DebugWebLaunchPhase::Failed);
        assert!(stopped.message.contains("ended before"));
        {
            *lock(&release.released) = true;
            release.cv.notify_all();
        }
        thread::sleep(Duration::from_millis(60));
        assert_eq!(manager.snapshot(2).unwrap().phase, DebugWebLaunchPhase::Failed);
        assert!(blocking_host.opened_urls().is_empty());
        manager.feed_output(2, false, "Now listening on: https://localhost:7080\n");
        assert!(blocking_host.opened_urls().is_empty());
    }

    fn write_executable(path: &Path, content: &str) {
        use std::os::unix::fs::PermissionsExt;
        std::fs::write(path, content).unwrap();
        let mut permissions = std::fs::metadata(path).unwrap().permissions();
        permissions.set_mode(0o755);
        std::fs::set_permissions(path, permissions).unwrap();
    }

    #[test]
    fn dev_cert_check_classifies_missing_untrusted_trusted_and_timeout_with_bounded_commands() {
        use std::sync::atomic::AtomicU64;
        static NEXT_TEST: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir().join(format!(
            "mink-web-cert-test-{}-{}",
            std::process::id(),
            NEXT_TEST.fetch_add(1, Ordering::Relaxed)
        ));
        std::fs::create_dir_all(&root).unwrap();
        let script = root.join("fake-dotnet.sh");
        let log = root.join("args.log");
        write_executable(
            &script,
            &format!(
                r#"#!/bin/sh
echo "$@" >> "{}"
if [ "$4" = "--trust" ]; then
  exit "$(cat "{}/trust_exit")"
fi
if [ "$3" = "--sleep" ]; then
  sleep 5
  exit 0
fi
exit "$(cat "{}/check_exit")"
"#,
                log.display(),
                root.display(),
                root.display()
            ),
        );
        let set_exit = |name: &str, value: i32| {
            std::fs::write(root.join(name), value.to_string()).unwrap();
        };
        let make = |args: &[&str]| {
            let mut command = Command::new(&script);
            command.args(args);
            command
        };

        set_exit("check_exit", 1);
        set_exit("trust_exit", 0);
        assert_eq!(
            run_dev_cert_check_with(&make, Duration::from_secs(2)),
            DevCertStatus::Missing
        );

        set_exit("check_exit", 0);
        set_exit("trust_exit", 1);
        assert_eq!(
            run_dev_cert_check_with(&make, Duration::from_secs(2)),
            DevCertStatus::Untrusted
        );

        set_exit("check_exit", 0);
        set_exit("trust_exit", 0);
        assert_eq!(
            run_dev_cert_check_with(&make, Duration::from_secs(2)),
            DevCertStatus::Trusted
        );
        let logged = std::fs::read_to_string(&log).unwrap();
        assert!(logged.contains("dev-certs https --check"));
        assert!(logged.contains("dev-certs https --check --trust"));

        let sleep_script = root.join("sleep.sh");
        write_executable(&sleep_script, "#!/bin/sh\nsleep 5\n");
        let timed_out = run_dev_cert_check_with(
            |_| Command::new(&sleep_script),
            Duration::from_millis(40),
        );
        assert!(matches!(timed_out, DevCertStatus::Failed(_)));

        let _ = std::fs::remove_dir_all(&root);
    }
}
