//! Rust-owned executable approvals for the bundled TypeScript trust exception.

use std::collections::HashMap;
use std::fs::{self, File, Metadata};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Child;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};
use std::time::{Duration, Instant};

use crate::csharp::listener::{LanguageDiagnostic, LanguageListener};
use crate::csharp::service::LspError;

use super::resolver::ResolveEnv;
use super::session::LanguageServerSession;
use super::stdio::{StdioInner, StdioLspBackend};
use super::typescript_routing::TypeScriptDocumentPermit;

#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum TypeScriptToolSource {
    Bundled,
    Home,
    Path,
}

pub(crate) fn is_typescript(language: &str) -> bool {
    matches!(
        crate::companion::normalize_companion_language(language).as_str(),
        "typescript" | "tsx" | "javascript" | "jsx"
    )
}

fn unavailable() -> LspError {
    LspError::Unavailable {
        message: "No current approved TypeScript executable; resolve eligibility again".to_owned(),
    }
}

#[derive(Debug, PartialEq, Eq)]
struct ExecutableIdentity {
    len: u64,
    modified: std::time::SystemTime,
    #[cfg(unix)]
    unix: (u64, u64, i64, i64, u32),
}

impl ExecutableIdentity {
    fn read(path: &Path) -> Option<Self> {
        let file = File::open(path).ok()?;
        let metadata = file.metadata().ok()?;
        if !metadata.is_file() || !executable(&metadata) {
            return None;
        }
        let mut magic = [0; 4];
        (&file).read_exact(&mut magic).ok()?;
        // tsgo is native. Scripts and Node/npm wrappers never qualify.
        if !matches!(
            magic,
            [0x7f, b'E', b'L', b'F']
                | [0xcf, 0xfa, 0xed, 0xfe]
                | [0xfe, 0xed, 0xfa, 0xcf]
                | [0xca, 0xfe, 0xba, 0xbe]
                | [0xbe, 0xba, 0xfe, 0xca]
                | [b'M', b'Z', _, _]
        ) {
            return None;
        }
        Some(Self {
            len: metadata.len(),
            modified: metadata.modified().ok()?,
            #[cfg(unix)]
            unix: {
                use std::os::unix::fs::MetadataExt;
                (
                    metadata.dev(),
                    metadata.ino(),
                    metadata.ctime(),
                    metadata.ctime_nsec(),
                    metadata.mode(),
                )
            },
        })
    }
}

fn executable(metadata: &Metadata) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        metadata.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    {
        true
    }
}

fn app_tools(executable: &Path) -> Option<PathBuf> {
    let executable = executable.canonicalize().ok()?;
    let macos = executable.parent()?;
    let contents = macos.parent()?;
    let app = contents.parent()?;
    if executable.file_name()? != "Mink"
        || macos.file_name()? != "MacOS"
        || contents.file_name()? != "Contents"
        || app.extension()? != "app"
    {
        return None;
    }
    let plist_path = contents.join("Info.plist").canonicalize().ok()?;
    if !plist_path.starts_with(app) {
        return None;
    }
    let plist = fs::read_to_string(plist_path).ok()?;
    let document = roxmltree::Document::parse_with_options(
        &plist,
        roxmltree::ParsingOptions {
            allow_dtd: true,
            ..Default::default()
        },
    )
    .ok()?;
    let dict = document
        .root_element()
        .children()
        .find(|node| node.has_tag_name("dict"))?;
    for (key, expected) in [
        ("CFBundleIdentifier", "dev.mink.desktop"),
        ("CFBundleExecutable", "Mink"),
        ("CFBundlePackageType", "APPL"),
    ] {
        let keys: Vec<_> = dict
            .children()
            .filter(|node| node.has_tag_name("key") && node.text() == Some(key))
            .collect();
        if keys.len() != 1 {
            return None;
        }
        let value = keys[0].next_sibling_element()?;
        if !value.has_tag_name("string") || value.text() != Some(expected) {
            return None;
        }
    }
    let tools = contents
        .join("Resources/companion-tools")
        .canonicalize()
        .ok()?;
    tools.starts_with(app).then_some(tools)
}

struct PolicyState {
    trusted: bool,
    generation: u64,
    trust_intent: bool,
    launches: Vec<Arc<LaunchApproval>>,
    pending: Option<Arc<TypeScriptRevocation>>,
}

struct PolicyScope {
    state: Mutex<PolicyState>,
}

fn workspace_scope(root: &Path) -> Arc<PolicyScope> {
    static SCOPES: OnceLock<Mutex<HashMap<PathBuf, Weak<PolicyScope>>>> = OnceLock::new();
    let mut scopes = SCOPES
        .get_or_init(|| Mutex::new(HashMap::new()))
        .lock()
        .unwrap_or_else(|error| error.into_inner());
    scopes.retain(|_, scope| scope.strong_count() > 0);
    if let Some(scope) = scopes.get(root).and_then(Weak::upgrade) {
        return scope;
    }
    let scope = Arc::new(PolicyScope {
        state: Mutex::new(PolicyState {
            trusted: false,
            trust_intent: false,
            generation: 0,
            launches: Vec::new(),
            pending: None,
        }),
    });
    scopes.insert(root.to_owned(), Arc::downgrade(&scope));
    scope
}

/// Cleanup acknowledgement; it is never permission to launch or restore trust.
#[derive(uniffi::Object)]
pub struct TypeScriptRevocation {
    scope: Weak<PolicyScope>,
    root: PathBuf,
    owner: u64,
    generation: u64,
    covered: Vec<Arc<LaunchApproval>>,
}

impl TypeScriptRevocation {
    fn for_owner(self: &Arc<Self>, owner: u64) -> Arc<Self> {
        if self.owner == owner {
            return Arc::clone(self);
        }
        Arc::new(Self {
            scope: self.scope.clone(),
            root: self.root.clone(),
            owner,
            generation: self.generation,
            covered: self.covered.clone(),
        })
    }
}

#[uniffi::export]
impl TypeScriptRevocation {
    pub fn workspace_root(&self) -> String {
        self.root.to_string_lossy().into_owned()
    }
    pub fn generation(&self) -> u64 {
        self.generation
    }

    pub async fn wait_for_completion(self: Arc<Self>) -> Result<(), LspError> {
        self.wait(Duration::from_secs(5)).await
    }
}

impl TypeScriptRevocation {
    async fn wait(self: Arc<Self>, timeout: Duration) -> Result<(), LspError> {
        for launch in &self.covered {
            launch.schedule_cleanup();
        }
        type Completion = (Option<Result<(), LspError>>, Option<std::task::Waker>);
        let completion: Arc<Mutex<Completion>> = Arc::new(Mutex::new((None, None)));
        let worker_completion = Arc::clone(&completion);
        let receipt = Arc::clone(&self);
        std::thread::Builder::new().name("mink-tsgo-drain-wait".to_owned()).spawn(move || {
            let deadline = Instant::now() + timeout;
            let result = loop {
                if receipt.covered.iter().all(|launch| launch.settled()) { break Ok(()); }
                if Instant::now() >= deadline {
                    let details: Vec<_> = receipt.covered.iter().filter(|launch| !launch.settled())
                        .map(|launch| launch.error.lock().unwrap_or_else(|error| error.into_inner()).clone()).collect();
                    break Err(LspError::Unavailable { message: format!(
                        "Incomplete TypeScript cleanup; external access remains denied. Retry waiting on the same receipt: {}", details.join("; ")) });
                }
                std::thread::sleep(Duration::from_millis(5));
            };
            let wake = {
                let mut state = worker_completion.lock().unwrap_or_else(|error| error.into_inner());
                state.0 = Some(result); state.1.take()
            };
            if let Some(wake) = wake { wake.wake(); }
        }).map_err(|error| LspError::Unavailable { message: format!("Incomplete TypeScript cleanup: {error}; retry waiting on this receipt") })?;
        std::future::poll_fn(move |cx| {
            let mut state = completion.lock().unwrap_or_else(|error| error.into_inner());
            if let Some(result) = state.0.take() {
                std::task::Poll::Ready(result)
            } else {
                state.1 = Some(cx.waker().clone());
                std::task::Poll::Pending
            }
        })
        .await?;
        if let Some(scope) = self.scope.upgrade() {
            let mut state = scope
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            if state.generation == self.generation
                && state
                    .pending
                    .as_ref()
                    .is_some_and(|pending| Arc::ptr_eq(pending, &self))
            {
                state.pending = None;
            }
        }
        Ok(())
    }
}

/// One workspace trust lifetime. Standalone callers must pass `trusted=false`.
#[derive(uniffi::Object)]
pub struct TypeScriptLaunchPolicy {
    workspace_root: PathBuf,
    scope: Arc<PolicyScope>,
    identity: u64,
    #[cfg(test)]
    spawn_hooks: Arc<SpawnHooks>,
    #[cfg(test)]
    fixture: Option<(PathBuf, ResolveEnv)>,
}

#[uniffi::export]
impl TypeScriptLaunchPolicy {
    #[uniffi::constructor]
    pub fn new(workspace_root: String, trusted: bool) -> Arc<Self> {
        let root = PathBuf::from(workspace_root);
        let root = root.canonicalize().unwrap_or_else(|_| {
            if root.is_absolute() {
                root
            } else {
                std::env::current_dir().unwrap_or_default().join(root)
            }
        });
        let scope = workspace_scope(&root);
        static NEXT_POLICY: AtomicU64 = AtomicU64::new(1);
        let policy = Arc::new(Self {
            workspace_root: root,
            scope,
            identity: NEXT_POLICY.fetch_add(1, Ordering::Relaxed),
            #[cfg(test)]
            spawn_hooks: Arc::new(SpawnHooks::default()),
            #[cfg(test)]
            fixture: None,
        });
        let _ = policy.set_trusted(trusted);
        policy
    }

    /// Deny immediately. Await any returned receipt before explicitly regranting.
    pub fn set_trusted(&self, trusted: bool) -> Option<Arc<TypeScriptRevocation>> {
        self.invalidate_launches(Some(trusted))
    }

    /// Deny all prior launches while preserving the desired trust state.
    pub fn invalidate(&self) -> Arc<TypeScriptRevocation> {
        // Invalidation always creates a receipt, including an already drained scope.
        self.make_revocation(None)
    }

    /// Probe permitted sources without executing a process or emitting lifecycle events.
    pub fn resolve(
        self: Arc<Self>,
        document: Arc<TypeScriptDocumentPermit>,
    ) -> Option<Arc<TypeScriptSelection>> {
        if !document.current()
            || self.workspace_root.canonicalize().ok().as_ref() != Some(&document.root)
        {
            return None;
        }
        let (generation, trusted) = self.snapshot();
        if self
            .scope
            .state
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .pending
            .is_some()
        {
            return None;
        }
        let tools = self.tools();
        let env = self.env();
        let name = env.exe("tsgo");
        let mut candidates = Vec::new();
        if let Some(tools) = &tools {
            candidates.push((
                tools.join("tsgo").join(&name),
                TypeScriptToolSource::Bundled,
            ));
        }
        if trusted {
            if let Some(home) = env.home.filter(|home| home.is_absolute()) {
                candidates.push((
                    home.join(".mink/tools/tsgo").join(&name),
                    TypeScriptToolSource::Home,
                ));
            }
            candidates.extend(
                env.path_dirs
                    .into_iter()
                    .filter(|dir| dir.is_absolute())
                    .map(|dir| (dir.join(&name), TypeScriptToolSource::Path)),
            );
        }
        for (candidate, source) in candidates {
            let Ok(path) = candidate.canonicalize() else {
                continue;
            };
            if path.file_name() != Some(std::ffi::OsStr::new(&name)) {
                continue;
            }
            if source == TypeScriptToolSource::Bundled
                && !tools.as_ref().is_some_and(|tools| path.starts_with(tools))
            {
                continue;
            }
            let Some(identity) = ExecutableIdentity::read(&path) else {
                continue;
            };
            if self.snapshot() != (generation, trusted) {
                return None;
            }
            return Some(Arc::new(TypeScriptSelection {
                document,
                policy: Arc::clone(&self),
                generation,
                candidate,
                path,
                source,
                identity,
                used: AtomicBool::new(false),
                tools: if source == TypeScriptToolSource::Bundled {
                    tools
                } else {
                    None
                },
            }));
        }
        None
    }
}

impl TypeScriptLaunchPolicy {
    pub(super) fn authorize_document(&self, generation: u64, source: TypeScriptToolSource) -> bool {
        let state = self
            .scope
            .state
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        state.generation == generation
            && state.pending.is_none()
            && (state.trusted || source == TypeScriptToolSource::Bundled)
    }

    pub(super) fn document_generation(&self) -> u64 {
        self.snapshot().0
    }
    fn invalidate_launches(&self, trust: Option<bool>) -> Option<Arc<TypeScriptRevocation>> {
        {
            let mut state = self
                .scope
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            if let Some(trusted) = trust {
                state.trust_intent = trusted;
            }
            if let Some(pending) = state.pending.clone() {
                if trust == Some(true) || trust == Some(false) && !state.trusted {
                    let receipt = pending.for_owner(self.identity);
                    state.pending = Some(Arc::clone(&receipt));
                    return Some(receipt);
                }
            }
            if trust == Some(true) {
                if !state.trusted {
                    state.generation += 1;
                }
                state.trusted = state.trust_intent;
                return None;
            }
            if trust == Some(false) && !state.trusted {
                return None;
            }
        }
        let receipt = self.make_revocation(trust);
        if receipt.covered.is_empty() {
            let mut state = self
                .scope
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            if state
                .pending
                .as_ref()
                .is_some_and(|pending| Arc::ptr_eq(pending, &receipt))
            {
                state.pending = None;
            }
            None
        } else {
            Some(receipt)
        }
    }

    fn make_revocation(&self, trust: Option<bool>) -> Arc<TypeScriptRevocation> {
        let receipt = {
            let mut state = self
                .scope
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            if let Some(trusted) = trust {
                state.trust_intent = trusted;
            }
            state.trusted = false;
            state.generation += 1;
            let mut covered = Vec::new();
            for launch in &state.launches {
                if launch.cancelled.load(Ordering::Acquire)
                    || trust.is_none()
                    || !launch.ready.load(Ordering::Acquire)
                    || launch.source != TypeScriptToolSource::Bundled
                {
                    launch.cancelled.store(true, Ordering::Release);
                    covered.push(Arc::clone(launch));
                }
            }
            let receipt = Arc::new(TypeScriptRevocation {
                scope: Arc::downgrade(&self.scope),
                root: self.workspace_root.clone(),
                owner: self.identity,
                generation: state.generation,
                covered,
            });
            state.pending = Some(Arc::clone(&receipt));
            receipt
        };
        for launch in &receipt.covered {
            launch.schedule_cleanup();
        }
        receipt
    }

    fn snapshot(&self) -> (u64, bool) {
        let state = self
            .scope
            .state
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        (state.generation, state.trusted && state.pending.is_none())
    }

    fn tools(&self) -> Option<PathBuf> {
        #[cfg(test)]
        if let Some((executable, _)) = &self.fixture {
            return app_tools(executable);
        }
        app_tools(&std::env::current_exe().ok()?)
    }

    fn env(&self) -> ResolveEnv {
        #[cfg(test)]
        if let Some((_, env)) = &self.fixture {
            return env.clone();
        }
        ResolveEnv::from_process()
    }
}

/// Opaque approval for one executable identity and one trust generation.
#[derive(uniffi::Object)]
pub struct TypeScriptSelection {
    document: Arc<TypeScriptDocumentPermit>,
    used: AtomicBool,
    policy: Arc<TypeScriptLaunchPolicy>,
    generation: u64,
    candidate: PathBuf,
    path: PathBuf,
    source: TypeScriptToolSource,
    identity: ExecutableIdentity,
    tools: Option<PathBuf>,
}

#[uniffi::export]
impl TypeScriptSelection {
    pub fn executable_path(&self) -> String {
        self.path.to_string_lossy().into_owned()
    }

    pub fn source(&self) -> TypeScriptToolSource {
        self.source
    }

    /// Blocking startup; callers must open sessions off the UI thread.
    pub fn open(
        &self,
        language: String,
        listener: Arc<dyn LanguageListener>,
    ) -> Result<Arc<LanguageServerSession>, LspError> {
        if !is_typescript(&language) || !self.valid() || self.used.swap(true, Ordering::AcqRel) {
            return Err(unavailable());
        }
        let approval = Arc::new(LaunchApproval {
            document: Arc::clone(&self.document),
            source: self.source,
            scope: Arc::clone(&self.policy.scope),
            generation: self.generation,
            #[cfg(test)]
            spawn_hooks: Arc::clone(&self.policy.spawn_hooks),
            opening: AtomicBool::new(true),
            child_created: AtomicBool::new(false),
            reaped: AtomicBool::new(false),
            cleanup_running: AtomicBool::new(false),
            orphan: Mutex::new(None),
            error: Mutex::new(String::new()),
            cancelled: AtomicBool::new(false),
            ready: AtomicBool::new(false),
            inner: Mutex::new(None),
            listener,
        });
        let _attempt = OpenAttempt(Arc::clone(&approval));
        let backend = StdioLspBackend::open_approved(
            &language,
            &self.policy.workspace_root,
            self.path.clone(),
            Arc::clone(&approval),
            || self.valid(),
        )?;
        if !self.valid() {
            approval.cancelled.store(true, Ordering::Release);
            drop(backend);
            return Err(unavailable());
        }
        #[cfg(test)]
        SpawnHooks::run(&approval.spawn_hooks.before_publication);
        let publish = self.document.admit_launch(|| {
            let state = self
                .policy
                .scope
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            if state.generation != self.generation
                || state.pending.is_some()
                || approval.cancelled.load(Ordering::Acquire)
            {
                return false;
            }
            approval.ready.store(true, Ordering::Release);
            true
        });
        if publish {
            backend.publish_ready();
            return Ok(LanguageServerSession::from_typescript_backend(
                backend,
                self.document.root.clone(),
                Arc::clone(&self.policy),
                self.document.owner.clone(),
                self.source,
            ));
        }
        approval.cancelled.store(true, Ordering::Release);
        drop(backend);
        Err(unavailable())
    }
}

impl TypeScriptSelection {
    fn valid(&self) -> bool {
        let (generation, trusted) = self.policy.snapshot();
        self.document.current()
            && generation == self.generation
            && (trusted || self.source == TypeScriptToolSource::Bundled)
            && self.candidate.canonicalize().ok().as_ref() == Some(&self.path)
            && ExecutableIdentity::read(&self.path).as_ref() == Some(&self.identity)
            && (self.source != TypeScriptToolSource::Bundled
                || (self.policy.tools() == self.tools
                    && self
                        .tools
                        .as_ref()
                        .is_some_and(|tools| self.path.starts_with(tools))))
    }
}

pub(super) struct LaunchApproval {
    document: Arc<TypeScriptDocumentPermit>,
    source: TypeScriptToolSource,
    scope: Arc<PolicyScope>,
    generation: u64,
    #[cfg(test)]
    pub(super) spawn_hooks: Arc<SpawnHooks>,
    pub(super) cancelled: AtomicBool,
    ready: AtomicBool,
    opening: AtomicBool,
    pub(super) child_created: AtomicBool,
    reaped: AtomicBool,
    cleanup_running: AtomicBool,
    orphan: Mutex<Option<Child>>,
    error: Mutex<String>,
    inner: Mutex<Option<Arc<StdioInner>>>,
    listener: Arc<dyn LanguageListener>,
}

struct OpenAttempt(Arc<LaunchApproval>);
impl Drop for OpenAttempt {
    fn drop(&mut self) {
        self.0.opening.store(false, Ordering::Release);
        self.0.release_if_settled();
    }
}

impl LaunchApproval {
    pub(super) fn current(&self) -> bool {
        if !self.document.current() {
            return false;
        }
        let state = self
            .scope
            .state
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        !self.cancelled.load(Ordering::Acquire)
            && state.generation == self.generation
            && state.pending.is_none()
            && (state.trusted || self.source == TypeScriptToolSource::Bundled)
    }

    // Registration and final policy authorization linearize under the revocation gate.
    pub(super) fn authorize_spawn(self: &Arc<Self>) -> bool {
        self.document.admit_launch(|| {
            let mut state = self
                .scope
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner());
            if self.cancelled.load(Ordering::Acquire)
                || state.generation != self.generation
                || state.pending.is_some()
                || (!state.trusted && self.source != TypeScriptToolSource::Bundled)
            {
                return false;
            }
            state.launches.push(Arc::clone(self));
            self.document.track_launch(self);
            true
        })
    }

    pub(super) fn revoke_pending(self: &Arc<Self>) {
        if !self.ready.load(Ordering::Acquire) {
            self.cancelled.store(true, Ordering::Release);
            self.schedule_cleanup();
        }
    }

    pub(super) fn attach(&self, inner: &Arc<StdioInner>) -> bool {
        *self.inner.lock().unwrap_or_else(|error| error.into_inner()) = Some(Arc::clone(inner));
        self.current()
    }

    fn settled(&self) -> bool {
        !self.opening.load(Ordering::Acquire)
            && (!self.child_created.load(Ordering::Acquire) || self.reaped.load(Ordering::Acquire))
    }

    fn release_if_settled(&self) {
        if self.settled() {
            self.scope
                .state
                .lock()
                .unwrap_or_else(|error| error.into_inner())
                .launches
                .retain(|launch| !std::ptr::eq(launch.as_ref(), self));
        }
    }

    pub(super) fn record_error(&self, detail: String) {
        *self.error.lock().unwrap_or_else(|error| error.into_inner()) = detail;
    }

    pub(super) fn mark_reaped(&self) {
        self.reaped.store(true, Ordering::Release);
        self.inner
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .take();
        self.release_if_settled();
    }

    pub(super) fn retain_orphan(self: &Arc<Self>, child: Child) {
        *self
            .orphan
            .lock()
            .unwrap_or_else(|error| error.into_inner()) = Some(child);
        self.cancelled.store(true, Ordering::Release);
        self.schedule_cleanup();
    }

    pub(super) fn schedule_cleanup(self: &Arc<Self>) {
        if self.cleanup_running.swap(true, Ordering::AcqRel) {
            return;
        }
        let launch = Arc::clone(self);
        if let Err(error) = std::thread::Builder::new()
            .name("mink-tsgo-drain".to_owned())
            .spawn(move || {
                while !launch.settled() {
                    let inner = launch
                        .inner
                        .lock()
                        .unwrap_or_else(|error| error.into_inner())
                        .clone();
                    if let Some(inner) = inner {
                        inner.abort();
                    }
                    let orphan = launch
                        .orphan
                        .lock()
                        .unwrap_or_else(|error| error.into_inner())
                        .take();
                    if let Some(mut child) = orphan {
                        match super::stdio::reap_revoked_child(&mut child) {
                            Ok(()) => launch.mark_reaped(),
                            Err(error) => {
                                launch.record_error(error);
                                *launch
                                    .orphan
                                    .lock()
                                    .unwrap_or_else(|error| error.into_inner()) = Some(child);
                            }
                        }
                    }
                    if !launch.settled() {
                        std::thread::sleep(Duration::from_millis(10));
                    }
                }
                launch.release_if_settled();
                launch.cleanup_running.store(false, Ordering::Release);
            })
        {
            self.cleanup_running.store(false, Ordering::Release);
            self.record_error(format!("cleanup worker unavailable: {error}"));
        }
    }
}

impl LanguageListener for LaunchApproval {
    fn status(&self, state: String, detail: String, attempt: u32, delay_seconds: u32) {
        if !self.cancelled.load(Ordering::Acquire) && self.document.current() {
            self.listener.status(state, detail, attempt, delay_seconds);
        }
    }
    fn diagnostics(&self, path: String, version: i64, items: Vec<LanguageDiagnostic>) {
        if !self.cancelled.load(Ordering::Acquire) && self.document.current() {
            self.listener.diagnostics(path, version, items);
        }
    }
}

#[cfg(test)]
#[derive(Default)]
pub(super) struct SpawnHooks {
    pub(super) spawn_cwd: Mutex<Option<PathBuf>>,
    pub(super) before_authorize: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    pub(super) after_authorize: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    pub(super) after_spawn: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    pub(super) before_publication: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    pub(super) before_reap: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    pub(super) fail_reap: AtomicBool,
    pub(super) attempts: std::sync::atomic::AtomicUsize,
    pub(super) children: std::sync::atomic::AtomicUsize,
}

#[cfg(test)]
impl SpawnHooks {
    pub(super) fn run(hook: &Mutex<Option<Box<dyn FnOnce() + Send>>>) {
        let callback = hook.lock().unwrap().take();
        if let Some(callback) = callback {
            callback();
        }
    }
}

#[cfg(test)]
#[path = "../../../../test/backend/lsp/engine/typescript_policy_test.rs"]
mod tests;
