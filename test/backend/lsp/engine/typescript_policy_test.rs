use super::*;
use std::sync::OnceLock;
use std::sync::atomic::AtomicUsize;
use std::time::{Duration, Instant};

static NEXT: AtomicUsize = AtomicUsize::new(0);

#[test]
fn post_authorization_identity_replacement_denies_spawn_and_rechecks_restart() {
    for source in 0..3 {
        for mutation in 0..3 {
            let f = Fixture::new(source != 0);
            let path = match source {
                0 => &f.bundle,
                1 => &f.home,
                _ => &f.path,
            };
            f.install(path);
            let selection = f.resolve().unwrap();
            let hooks = Arc::clone(&f.policy.spawn_hooks);
            let (reached, wait_reached) = std::sync::mpsc::sync_channel(0);
            let (release, wait_release) = std::sync::mpsc::sync_channel(0);
            *hooks.after_authorize.lock().unwrap() = Some(Box::new(move || {
                reached.send(()).unwrap();
                wait_release.recv_timeout(Duration::from_secs(10)).unwrap();
            }));
            let opening = std::thread::spawn(move || {
                selection.open("typescript".to_owned(), Arc::new(Recorder::default()))
            });
            wait_reached.recv_timeout(Duration::from_secs(10)).unwrap();
            match mutation {
                0 => {
                    let replacement = path.with_extension("replacement");
                    f.install(&replacement);
                    fs::rename(replacement, path).unwrap();
                }
                1 => fs::remove_file(path).unwrap(),
                _ => fs::write(path, "#!/bin/sh\nexit 0\n").unwrap(),
            }
            release.send(()).unwrap();
            assert!(opening.join().unwrap().is_err());
            assert_eq!(hooks.attempts.load(Ordering::Acquire), 0);
            assert_eq!(hooks.children.load(Ordering::Acquire), 0);
            assert_eq!(spawns(path), 0);
            assert!(f.policy.scope.state.lock().unwrap().launches.is_empty());
            drain(f.policy.invalidate());
            if source != 0 {
                assert!(f.policy.set_trusted(true).is_none());
            }
            f.install(path);
            let valid = f.open();
            valid.shutdown();
            assert_eq!(hooks.attempts.load(Ordering::Acquire), 1);
            assert_eq!(hooks.children.load(Ordering::Acquire), 1);
            let restart = f.resolve().unwrap();
            let target = path.clone();
            let replacement = path.with_extension("restart");
            f.install(&replacement);
            *hooks.after_authorize.lock().unwrap() =
                Some(Box::new(move || fs::rename(replacement, target).unwrap()));
            assert!(
                restart
                    .open("typescript".to_owned(), Arc::new(Recorder::default()))
                    .is_err()
            );
            assert_eq!(hooks.attempts.load(Ordering::Acquire), 1);
            assert_eq!(hooks.children.load(Ordering::Acquire), 1);
            drain(f.policy.invalidate());
            assert!(f.policy.scope.state.lock().unwrap().launches.is_empty());
        }
    }
}

#[test]
fn post_authorization_bundle_provenance_change_denies_spawn() {
    let f = Fixture::new(false);
    f.install(&f.bundle);
    let plist = f.app.join("Contents/Info.plist");
    let original = fs::read(&plist).unwrap();
    *f.policy.spawn_hooks.after_authorize.lock().unwrap() = Some(Box::new(move || {
        fs::write(plist, "<plist><dict/></plist>").unwrap();
    }));
    assert!(
        f.resolve()
            .unwrap()
            .open("typescript".to_owned(), Arc::new(Recorder::default()))
            .is_err()
    );
    assert_eq!(f.policy.spawn_hooks.attempts.load(Ordering::Acquire), 0);
    assert_eq!(f.policy.spawn_hooks.children.load(Ordering::Acquire), 0);
    drain(f.policy.invalidate());
    assert!(f.policy.scope.state.lock().unwrap().launches.is_empty());
    fs::write(f.app.join("Contents/Info.plist"), original).unwrap();
    let fresh = f.open();
    fresh.shutdown();
    assert_eq!(f.policy.spawn_hooks.attempts.load(Ordering::Acquire), 1);
}

struct Tree(PathBuf);
impl Tree {
    fn new() -> Self {
        let path = std::env::temp_dir().join(format!(
            "mink-tsgo-policy-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir_all(&path).unwrap();
        Self(path)
    }
}
impl Drop for Tree {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn native_fixture() -> &'static Path {
    static NATIVE: OnceLock<(Tree, PathBuf)> = OnceLock::new();
    &NATIVE
        .get_or_init(|| {
            let tree = Tree::new();
            let path = tree.0.join("native-policy-lsp");
            let source = Path::new(env!("CARGO_MANIFEST_DIR"))
                .join("../../../test/backend/lsp/engine/fixtures/native_policy_lsp.rs");
            assert!(
                std::process::Command::new("rustc")
                    .arg("--edition=2024")
                    .arg(source)
                    .arg("-o")
                    .arg(&path)
                    .status()
                    .unwrap()
                    .success()
            );
            (tree, path)
        })
        .1
}

struct Fixture {
    tree: Tree,
    app: PathBuf,
    bundle: PathBuf,
    home: PathBuf,
    path: PathBuf,
    policy: Arc<TypeScriptLaunchPolicy>,
    document: Arc<super::super::typescript_routing::TypeScriptDocumentPermit>,
    authority: Arc<super::super::typescript_routing::TypeScriptRoutingAuthority>,
    epoch: u64,
}
impl Fixture {
    fn new(trusted: bool) -> Self {
        let tree = Tree::new();
        let app = tree.0.join("Mink.app");
        let executable = app.join("Contents/MacOS/Mink");
        let bundle = app.join("Contents/Resources/companion-tools/tsgo/tsgo");
        let home_root = tree.0.join("home");
        let bin = tree.0.join("bin");
        fs::create_dir_all(executable.parent().unwrap()).unwrap();
        fs::create_dir_all(bundle.parent().unwrap()).unwrap();
        fs::create_dir_all(&bin).unwrap();
        fs::write(&executable, b"app anchor").unwrap();
        fs::write(
            app.join("Contents/Info.plist"),
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n\
            <!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist><dict>\
            <key>CFBundleIdentifier</key><string>dev.mink.desktop</string>\
            <key>CFBundleExecutable</key><string>Mink</string>\
            <key>CFBundlePackageType</key><string>APPL</string></dict></plist>",
        )
        .unwrap();
        let home = home_root.join(".mink/tools/tsgo/tsgo");
        let path = bin.join("tsgo");
        let policy = Arc::new(TypeScriptLaunchPolicy {
            workspace_root: tree.0.clone(),
            identity: NEXT.fetch_add(1, Ordering::Relaxed) as u64 + 100,
            spawn_hooks: Arc::new(SpawnHooks::default()),
            scope: workspace_scope(&tree.0.canonicalize().unwrap()),
            fixture: Some((executable, ResolveEnv::new(vec![bin], Some(home_root), ""))),
        });
        let _ = policy.set_trusted(trusted);
        let authority = super::super::typescript_routing::TypeScriptRoutingAuthority::isolated();
        let epoch = authority.begin_roster_change();
        authority.publish_workspaces(
            epoch,
            vec![
                super::super::typescript_routing::TypeScriptWorkspaceIdentity {
                    incarnation: "fixture-owner".to_owned(),
                    root: Some(tree.0.to_string_lossy().into_owned()),
                },
            ],
            true,
        );
        let main = tree.0.join("main.ts");
        fs::write(&main, "let x = 1;").unwrap();
        let revision =
            authority.begin_document_change("fixture-view".to_owned(), "fixture-visit".to_owned());
        let document = authority
            .publish_document(
                epoch,
                revision,
                "fixture-view".to_owned(),
                "fixture-visit".to_owned(),
                Some("fixture-owner".to_owned()),
                Some(main.to_string_lossy().into_owned()),
                "typescript".to_owned(),
                true,
                true,
                1,
            )
            .unwrap();
        Self {
            tree,
            app,
            bundle,
            home,
            path,
            policy,
            document,
            authority,
            epoch,
        }
    }

    fn install(&self, path: &Path) {
        fs::create_dir_all(path.parent().unwrap()).unwrap();
        fs::copy(native_fixture(), path).unwrap();
    }

    fn resolve(&self) -> Option<Arc<TypeScriptSelection>> {
        Arc::clone(&self.policy).resolve(Arc::clone(&self.document))
    }

    fn open(&self) -> Arc<LanguageServerSession> {
        self.resolve()
            .unwrap()
            .open("typescript".to_owned(), Arc::new(Recorder::default()))
            .unwrap()
    }
}

#[derive(Default)]
struct Recorder {
    states: Mutex<Vec<String>>,
}
impl LanguageListener for Recorder {
    fn status(&self, state: String, _: String, _: u32, _: u32) {
        self.states.lock().unwrap().push(state);
    }
    fn diagnostics(&self, _: String, _: i64, _: Vec<LanguageDiagnostic>) {}
}

fn log(path: &Path) -> String {
    fs::read_to_string(path.with_extension("log")).unwrap_or_default()
}
fn spawns(path: &Path) -> usize {
    log(path)
        .lines()
        .filter(|line| line.starts_with("spawn "))
        .count()
}
fn wait_until(predicate: impl Fn() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(10);
    while !predicate() {
        assert!(
            Instant::now() < deadline,
            "timed out waiting for native fixture"
        );
        std::thread::sleep(Duration::from_millis(5));
    }
}

#[cfg(unix)]
fn stopped(path: &Path) -> bool {
    let text = log(path);
    let Some(line) = text.lines().find(|line| line.starts_with("spawn ")) else {
        return false;
    };
    // Fixture paths contain no spaces and record the actual OS process identity.
    let pid: i32 = line.split_whitespace().nth(2).unwrap().parse().unwrap();
    unsafe {
        libc::kill(pid, 0) == -1
            && std::io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH)
    }
}

#[test]
fn restricted_absence_never_uses_home_or_path_or_reports_loading() {
    let f = Fixture::new(false);
    f.install(&f.home);
    f.install(&f.path);
    assert!(f.resolve().is_none());
    assert_eq!((spawns(&f.home), spawns(&f.path)), (0, 0));
    let listener = Arc::new(Recorder::default());
    assert!(
        LanguageServerSession::open_stdio(
            "typescript".to_owned(),
            f.tree.0.to_string_lossy().into_owned(),
            Some(f.home.parent().unwrap().to_string_lossy().into_owned()),
            listener.clone()
        )
        .is_err()
    );
    assert!(listener.states.lock().unwrap().is_empty());
}

#[test]
fn verified_bundle_and_trusted_fallbacks_spawn_exact_paths_in_order() {
    let f = Fixture::new(true);
    for path in [&f.bundle, &f.home, &f.path] {
        f.install(path);
    }
    for (path, source) in [
        (&f.bundle, TypeScriptToolSource::Bundled),
        (&f.home, TypeScriptToolSource::Home),
        (&f.path, TypeScriptToolSource::Path),
    ] {
        let selection = f.resolve().unwrap();
        assert_eq!(selection.source(), source);
        assert_eq!(
            Path::new(&selection.executable_path()),
            path.canonicalize().unwrap()
        );
        let session = selection
            .open("tsx".to_owned(), Arc::new(Recorder::default()))
            .unwrap();
        session.shutdown();
        session.shutdown();
        assert!(
            selection
                .open("tsx".to_owned(), Arc::new(Recorder::default()))
                .is_err()
        );
        assert_eq!(spawns(path), 1);
        let text = log(path);
        assert!(
            text.contains(&format!(
                "spawn {} ",
                path.canonicalize().unwrap().display()
            )),
            "{text}"
        );
        assert!(text.contains("--lsp") && text.contains("--stdio"), "{text}");
        fs::remove_file(path).unwrap();
    }
}

#[test]
fn app_identity_and_unpacked_callers_fail_closed() {
    let f = Fixture::new(false);
    f.install(&f.bundle);
    assert!(f.resolve().is_some());
    fs::write(f.app.join("Contents/Info.plist"), "<plist><dict/></plist>").unwrap();
    assert!(f.resolve().is_none());
    assert!(app_tools(native_fixture()).is_none());
}

#[cfg(unix)]
#[test]
fn escaping_executable_and_tools_directory_are_rejected() {
    use std::os::unix::fs::symlink;
    let f = Fixture::new(false);
    f.install(&f.home);
    symlink(&f.home, &f.bundle).unwrap();
    assert!(f.resolve().is_none());
    fs::remove_file(&f.bundle).unwrap();
    let tools = f.app.join("Contents/Resources/companion-tools");
    fs::remove_dir_all(&tools).unwrap();
    symlink(f.home.parent().unwrap(), &tools).unwrap();
    assert!(f.resolve().is_none());
    assert_eq!(spawns(&f.home), 0);
}

#[test]
fn same_path_executable_replacement_and_wrappers_are_rejected() {
    let f = Fixture::new(false);
    f.install(&f.bundle);
    let selection = f.resolve().unwrap();
    let replacement = f.bundle.with_extension("replacement");
    f.install(&replacement);
    fs::rename(replacement, &f.bundle).unwrap();
    assert!(
        selection
            .open("javascript".to_owned(), Arc::new(Recorder::default()))
            .is_err()
    );
    assert_eq!(spawns(&f.bundle), 0);
    fs::write(&f.bundle, "#!/bin/sh\nexec node tsgo.js\n").unwrap();
    assert!(f.resolve().is_none());
}

#[test]
fn unchanged_trust_preserves_permit_but_invalidation_fences_old_permits_and_aliases() {
    let f = Fixture::new(false);
    f.install(&f.bundle);
    let selection = f.resolve().unwrap();
    let _ = f.policy.set_trusted(false);
    assert!(selection.valid());
    for language in [
        "typescript",
        "ts",
        "tsx",
        "typescriptreact",
        "javascript",
        "js",
        "jsx",
        "javascriptreact",
    ] {
        assert!(is_typescript(language));
    }
    assert!(
        selection
            .open("html".to_owned(), Arc::new(Recorder::default()))
            .is_err()
    );
    let _old_receipt = f.policy.invalidate();
    drain(f.policy.invalidate());
    assert!(!selection.valid());
    assert!(
        selection
            .open("typescript".to_owned(), Arc::new(Recorder::default()))
            .is_err()
    );
    assert!(f.resolve().unwrap().valid());
    assert_eq!(spawns(&f.bundle), 0);
}

#[cfg(unix)]
#[test]
fn running_external_trust_revocation_kills_with_retained_handle_and_blocks_retry() {
    let f = Fixture::new(true);
    f.install(&f.home);
    let selection = f.resolve().unwrap();
    let session = f.open();
    let receipt = f.policy.set_trusted(false).unwrap();
    drain(receipt);
    wait_until(|| stopped(&f.home));
    assert!(
        selection
            .open("typescript".to_owned(), Arc::new(Recorder::default()))
            .is_err()
    );
    assert!(f.resolve().is_none());
    session.shutdown();
    assert_eq!(spawns(&f.home), 1);
    f.install(&f.bundle);
    let bundled = f.open();
    bundled.shutdown();
    assert_eq!(spawns(&f.bundle), 1);
    assert_eq!(spawns(&f.home), 1);
}

#[test]
fn invalidation_before_spawn_cancels_bundled_and_external_pending_starts() {
    struct InvalidateAtLoading(Arc<TypeScriptLaunchPolicy>);
    impl LanguageListener for InvalidateAtLoading {
        fn status(&self, state: String, _: String, _: u32, _: u32) {
            if state == "loading" {
                let _ = self.0.invalidate();
            }
        }
        fn diagnostics(&self, _: String, _: i64, _: Vec<LanguageDiagnostic>) {}
    }
    for external in [false, true] {
        let f = Fixture::new(external);
        let path = if external { &f.home } else { &f.bundle };
        f.install(path);
        let listener = Arc::new(InvalidateAtLoading(Arc::clone(&f.policy)));
        assert!(
            f.resolve()
                .unwrap()
                .open("typescript".to_owned(), listener)
                .is_err()
        );
        assert_eq!(spawns(path), 0);
    }
}

#[cfg(unix)]
#[test]
fn restricted_running_bundle_is_retained_on_same_trust_and_stopped_by_invalidate() {
    let f = Fixture::new(false);
    f.install(&f.bundle);
    let session = f.open();
    let _ = f.policy.set_trusted(false);
    assert!(!stopped(&f.bundle));
    let _old_receipt = f.policy.invalidate();
    drain(f.policy.invalidate());
    wait_until(|| stopped(&f.bundle));
    session.shutdown();
    assert_eq!(spawns(&f.bundle), 1);
    let fresh = f.open();
    fresh.shutdown();
    assert_eq!(spawns(&f.bundle), 2);
}

#[cfg(unix)]
#[test]
fn trust_withdrawal_retains_a_verified_running_bundle_but_fences_prior_selections() {
    let f = Fixture::new(true);
    f.install(&f.bundle);
    let old = f.resolve().unwrap();
    let session = f.open();
    let _ = f.policy.set_trusted(false);
    assert!(!old.valid());
    assert!(!stopped(&f.bundle));
    assert_eq!(f.resolve().unwrap().source(), TypeScriptToolSource::Bundled);
    session.shutdown();
    assert_eq!(spawns(&f.bundle), 1);
}

#[cfg(unix)]
#[test]
fn pending_external_revocation_and_restricted_bundle_invalidation_fence_late_results() {
    for external in [true, false] {
        let f = Fixture::new(external);
        let path = if external { &f.home } else { &f.bundle };
        f.install(path);
        fs::write(path.with_extension("pause"), "pause initialize").unwrap();
        let selection = f.resolve().unwrap();
        let listener = Arc::new(Recorder::default());
        let opening = {
            let selection = Arc::clone(&selection);
            let listener = listener.clone();
            std::thread::spawn(move || selection.open("jsx".to_owned(), listener))
        };
        wait_until(|| log(path).contains("\"initialize\""));
        let receipt = if external {
            f.policy.set_trusted(false).unwrap()
        } else {
            f.policy.invalidate()
        };
        assert!(!selection.valid());
        assert!(opening.join().unwrap().is_err());
        drain(receipt);
        wait_until(|| stopped(path));
        assert!(
            !listener
                .states
                .lock()
                .unwrap()
                .iter()
                .any(|state| state == "ready")
        );
        assert_eq!(spawns(path), 1);
        assert!(selection.open("jsx".to_owned(), listener).is_err());
        assert_eq!(spawns(path), 1);
        fs::remove_file(path.with_extension("pause")).unwrap();
        if external {
            assert!(f.resolve().is_none());
        } else {
            let fresh = f.open();
            fresh.shutdown();
            assert_eq!(spawns(path), 2);
        }
    }
}

#[cfg(unix)]
#[test]
fn revocation_and_native_spawn_boundary_are_deterministic() {
    for external in [false, true] {
        // 0: revoke before authorization; 1: revoke after authorization but
        // before OS entry; 2: OS spawn returned a child before revoke.
        for boundary in 0..3 {
            let f = Fixture::new(external);
            let path = if external { &f.home } else { &f.bundle };
            f.install(path);
            let hooks = Arc::clone(&f.policy.spawn_hooks);
            let (reached, wait_reached) = std::sync::mpsc::sync_channel(0);
            let (release, wait_release) = std::sync::mpsc::sync_channel(0);
            let hook = match boundary {
                0 => &hooks.before_authorize,
                1 => &hooks.after_authorize,
                _ => &hooks.after_spawn,
            };
            *hook.lock().unwrap() = Some(Box::new(move || {
                reached.send(()).unwrap();
                wait_release.recv_timeout(Duration::from_secs(10)).unwrap();
            }));
            let selection = f.resolve().unwrap();
            let listener = Arc::new(Recorder::default());
            let opening = {
                let selection = Arc::clone(&selection);
                let listener = Arc::clone(&listener);
                std::thread::spawn(move || selection.open("typescript".to_owned(), listener))
            };
            wait_reached.recv_timeout(Duration::from_secs(10)).unwrap();
            if boundary == 2 {
                wait_until(|| spawns(path) == 1);
            }
            let receipt = if external {
                f.policy.set_trusted(false)
            } else {
                Some(f.policy.invalidate())
            };
            assert!(!selection.valid());
            release.send(()).unwrap();
            assert!(opening.join().unwrap().is_err());
            if let Some(receipt) = receipt {
                drain(receipt);
            }
            let expected = usize::from(boundary == 2);
            assert_eq!(hooks.attempts.load(Ordering::Acquire), expected);
            assert_eq!(hooks.children.load(Ordering::Acquire), expected);
            assert_eq!(spawns(path), expected);
            if boundary == 2 {
                wait_until(|| stopped(path));
            }
            assert!(
                !listener
                    .states
                    .lock()
                    .unwrap()
                    .iter()
                    .any(|state| state == "ready")
            );
            assert!(selection.open("typescript".to_owned(), listener).is_err());
            assert_eq!(hooks.attempts.load(Ordering::Acquire), expected);
            if external {
                assert!(f.resolve().is_none());
            } else {
                assert!(f.resolve().unwrap().valid());
            }
        }
    }
}

fn block_on<F: std::future::Future>(future: F) -> F::Output {
    let mut future = std::pin::pin!(future);
    let mut context = std::task::Context::from_waker(std::task::Waker::noop());
    loop {
        if let std::task::Poll::Ready(result) = future.as_mut().poll(&mut context) {
            return result;
        }
        std::thread::sleep(Duration::from_millis(2));
    }
}
fn drain(receipt: Arc<TypeScriptRevocation>) {
    block_on(receipt.wait_for_completion()).unwrap();
}

#[cfg(unix)]
#[test]
fn failed_reap_keeps_tracking_across_policy_replacement_and_requires_matching_ack() {
    let f = Fixture::new(true);
    f.install(&f.home);
    let session = f.open();
    f.policy
        .spawn_hooks
        .fail_reap
        .store(true, Ordering::Release);
    let first = f.policy.set_trusted(false).unwrap();
    assert_eq!(first.workspace_root(), f.tree.0.to_string_lossy());
    let repeated = f.policy.set_trusted(false).unwrap();
    assert!(Arc::ptr_eq(&first, &repeated));
    assert!(f.policy.set_trusted(true).is_some());
    assert!(!f.policy.snapshot().1);
    assert!(block_on(Arc::clone(&first).wait(Duration::from_millis(50))).is_err());
    assert!(!stopped(&f.home));
    let replacement = TypeScriptLaunchPolicy::new(f.tree.0.to_string_lossy().into_owned(), true);
    assert!(Arc::ptr_eq(&replacement.scope, &f.policy.scope));
    assert!(!replacement.snapshot().1);
    let latest = replacement.set_trusted(true).unwrap();
    assert_ne!(latest.owner, first.owner);
    f.policy
        .spawn_hooks
        .fail_reap
        .store(false, Ordering::Release);
    drain(Arc::clone(&first));
    assert!(replacement.scope.state.lock().unwrap().pending.is_some());
    drain(latest);
    assert!(!replacement.snapshot().1);
    assert!(replacement.set_trusted(true).is_none());
    assert!(replacement.snapshot().1);
    wait_until(|| stopped(&f.home));
    session.shutdown();
    assert_eq!(spawns(&f.home), 1);
}

#[cfg(unix)]
#[test]
fn pending_publication_prevents_ack_and_invalidate_covers_earlier_drain() {
    let f = Fixture::new(false);
    f.install(&f.bundle);
    let (reached, wait_reached) = std::sync::mpsc::sync_channel(0);
    let (release, wait_release) = std::sync::mpsc::sync_channel(0);
    *f.policy.spawn_hooks.before_publication.lock().unwrap() = Some(Box::new(move || {
        reached.send(()).unwrap();
        wait_release.recv_timeout(Duration::from_secs(10)).unwrap();
    }));
    let selection = f.resolve().unwrap();
    let listener = Arc::new(Recorder::default());
    let opening = {
        let listener = Arc::clone(&listener);
        std::thread::spawn(move || selection.open("typescript".to_owned(), listener))
    };
    wait_reached.recv_timeout(Duration::from_secs(10)).unwrap();
    let old = f.policy.invalidate();
    let latest = f.policy.invalidate();
    assert!(latest.generation() > old.generation());
    assert!(block_on(Arc::clone(&latest).wait(Duration::from_millis(50))).is_err());
    assert!(f.resolve().is_none());
    release.send(()).unwrap();
    assert!(opening.join().unwrap().is_err());
    drain(old);
    assert!(f.resolve().is_none());
    drain(latest);
    assert!(f.resolve().is_some());
    assert!(
        !listener
            .states
            .lock()
            .unwrap()
            .iter()
            .any(|state| state == "ready")
    );
    wait_until(|| stopped(&f.bundle));
}

#[test]
fn failed_os_spawn_settles_without_creating_a_child() {
    let f = Fixture::new(true);
    f.install(&f.home);
    // Private spawn seam uses a missing cwd without changing approved document ownership.
    *f.policy.spawn_hooks.spawn_cwd.lock().unwrap() = Some(f.tree.0.join("missing-workspace"));
    assert!(
        f.resolve()
            .unwrap()
            .open("typescript".to_owned(), Arc::new(Recorder::default()))
            .is_err()
    );
    assert_eq!(f.policy.spawn_hooks.attempts.load(Ordering::Acquire), 1);
    assert_eq!(f.policy.spawn_hooks.children.load(Ordering::Acquire), 0);
    drain(f.policy.invalidate());
    assert!(f.policy.scope.state.lock().unwrap().launches.is_empty());
}

#[cfg(unix)]
#[test]
fn delayed_reap_never_acknowledges_early_or_implicitly_regrants() {
    let f = Fixture::new(true);
    f.install(&f.home);
    let retained = f.open();
    let (reached, wait_reached) = std::sync::mpsc::sync_channel(0);
    let (release, wait_release) = std::sync::mpsc::sync_channel(0);
    *f.policy.spawn_hooks.before_reap.lock().unwrap() = Some(Box::new(move || {
        reached.send(()).unwrap();
        wait_release.recv_timeout(Duration::from_secs(10)).unwrap();
    }));
    let receipt = f.policy.set_trusted(false).unwrap();
    wait_reached.recv_timeout(Duration::from_secs(10)).unwrap();
    assert!(f.policy.set_trusted(true).is_some());
    assert!(block_on(Arc::clone(&receipt).wait(Duration::from_millis(50))).is_err());
    assert!(!f.policy.snapshot().1);
    assert!(!stopped(&f.home));
    release.send(()).unwrap();
    drain(receipt);
    wait_until(|| stopped(&f.home));
    assert!(!f.policy.snapshot().1);
    assert!(f.policy.set_trusted(true).is_none());
    assert!(f.resolve().is_some());
    retained.shutdown();
    assert_eq!(spawns(&f.home), 1);
}

#[derive(Default)]
struct BoundRecorder {
    diagnostics: Mutex<Vec<(String, i64)>>,
}
impl super::super::typescript_routing::TypeScriptDocumentListener for BoundRecorder {
    fn status(&self, _: String, _: String, _: String, _: u32, _: u32) {}
    fn diagnostics(&self, binding: String, _: String, version: i64, _: Vec<LanguageDiagnostic>) {
        self.diagnostics.lock().unwrap().push((binding, version));
    }
}

fn document_for(
    f: &Fixture,
    view: &str,
    incarnation: &str,
    path: &Path,
) -> Arc<super::super::typescript_routing::TypeScriptDocumentPermit> {
    let revision = f
        .authority
        .begin_document_change(view.to_owned(), incarnation.to_owned());
    f.authority
        .publish_document(
            f.epoch,
            revision,
            view.to_owned(),
            incarnation.to_owned(),
            Some("fixture-owner".to_owned()),
            Some(path.to_string_lossy().into_owned()),
            "typescript".to_owned(),
            true,
            true,
            1,
        )
        .unwrap()
}

fn sync_packets(path: &Path) -> usize {
    log(path)
        .lines()
        .filter(|line| {
            line.contains("textDocument/didOpen") || line.contains("textDocument/didChange")
        })
        .count()
}

#[test]
fn immutable_enqueue_and_final_wire_admission_reject_same_path_away_and_back() {
    for before_wire in [false, true] {
        let f = Fixture::new(true);
        f.install(&f.home);
        let process = f.open();
        let old = process
            .bind_document(Arc::clone(&f.document), Arc::new(BoundRecorder::default()))
            .unwrap();
        assert!(
            process
                .sync_document(
                    f.tree.0.join("main.ts").to_string_lossy().into_owned(),
                    "wrong".to_owned(),
                    1
                )
                .is_err()
        );
        let (reached, wait_reached) = std::sync::mpsc::sync_channel(0);
        let (release, wait_release) = std::sync::mpsc::sync_channel(0);
        let hook = Box::new(move || {
            reached.send(()).unwrap();
            wait_release.recv_timeout(Duration::from_secs(10)).unwrap();
        });
        let mut enqueue_hook: Option<Box<dyn FnOnce() + Send>> = Some(hook);
        if before_wire {
            *f.document.before_wire.lock().unwrap() = enqueue_hook.take();
        }
        let main = f.tree.0.join("main.ts");
        let old_work = {
            let path = main.to_string_lossy().into_owned();
            std::thread::spawn(move || {
                if let Some(hook) = enqueue_hook {
                    hook();
                }
                old.sync_document(path, "let old = 1;".to_owned(), 1)
            })
        };
        wait_reached.recv_timeout(Duration::from_secs(10)).unwrap();
        let moved = f.tree.0.join("moved.ts");
        fs::write(&moved, "moved").unwrap();
        let _away = document_for(&f, "fixture-view", "fixture-visit", &moved);
        let back = document_for(&f, "fixture-view", "fixture-visit", &main);
        let fresh = process
            .bind_document(back, Arc::new(BoundRecorder::default()))
            .unwrap();
        release.send(()).unwrap();
        assert!(old_work.join().unwrap().is_err());
        assert_eq!(sync_packets(&f.home), 0);
        fresh
            .sync_document(
                main.to_string_lossy().into_owned(),
                "let fresh = 1;".to_owned(),
                1,
            )
            .unwrap();
        let sibling_path = f.tree.0.join("sibling.ts");
        fs::write(&sibling_path, "sibling").unwrap();
        let sibling = process
            .bind_document(
                document_for(
                    &f,
                    "other-window-repeated-document-id",
                    "other-visit",
                    &sibling_path,
                ),
                Arc::new(BoundRecorder::default()),
            )
            .unwrap();
        sibling
            .sync_document(
                sibling_path.to_string_lossy().into_owned(),
                "sibling".to_owned(),
                1,
            )
            .unwrap();
        wait_until(|| sync_packets(&f.home) == 2);
        assert_eq!(sync_packets(&f.home), 2);
        process.shutdown();
    }
}

#[test]
fn stale_admitted_reply_is_discarded_after_rebind_and_fresh_call_still_works() {
    let f = Fixture::new(true);
    f.install(&f.home);
    let process = f.open();
    let main = f.tree.0.join("main.ts");
    let old = process
        .bind_document(Arc::clone(&f.document), Arc::new(BoundRecorder::default()))
        .unwrap();
    old.sync_document(
        main.to_string_lossy().into_owned(),
        "let x = 1;".to_owned(),
        1,
    )
    .unwrap();
    fs::write(f.home.with_extension("pause"), "pause reply").unwrap();
    let call = {
        let path = main.to_string_lossy().into_owned();
        std::thread::spawn(move || block_on(old.hover(path, 0, 0)))
    };
    wait_until(|| log(&f.home).contains("textDocument/hover"));
    let fresh = process
        .bind_document(
            document_for(&f, "fixture-view", "reopened-visit", &main),
            Arc::new(BoundRecorder::default()),
        )
        .unwrap();
    fs::remove_file(f.home.with_extension("pause")).unwrap();
    assert!(call.join().unwrap().is_err());
    fresh
        .sync_document(
            main.to_string_lossy().into_owned(),
            "let x = 1;".to_owned(),
            1,
        )
        .unwrap();
    assert!(block_on(fresh.hover(main.to_string_lossy().into_owned(), 0, 0)).is_ok());
    process.shutdown();
}

fn publish_at(
    f: &Fixture,
    epoch: u64,
    revision: u64,
    view: &str,
    incarnation: &str,
    owner: Option<&str>,
    path: Option<&Path>,
    editable: bool,
    enabled: bool,
) -> Option<Arc<super::super::typescript_routing::TypeScriptDocumentPermit>> {
    f.authority.publish_document(
        epoch,
        revision,
        view.to_owned(),
        incarnation.to_owned(),
        owner.map(str::to_owned),
        path.map(|path| path.to_string_lossy().into_owned()),
        "typescript".to_owned(),
        editable,
        enabled,
        1,
    )
}

#[test]
fn incomplete_nested_and_reopened_owners_deny_retained_handles_with_bundle_present() {
    use super::super::typescript_routing::TypeScriptWorkspaceIdentity as Owner;
    let f = Fixture::new(false);
    f.install(&f.bundle);
    let process = f.open();
    let old = process
        .bind_document(Arc::clone(&f.document), Arc::new(BoundRecorder::default()))
        .unwrap();
    let main = f.tree.0.join("main.ts");
    let nested = f.tree.0.join("nested");
    fs::create_dir_all(&nested).unwrap();
    let nested_file = nested.join("main.ts");
    fs::write(&nested_file, "nested").unwrap();
    let stale_epoch = f.authority.begin_roster_change();
    assert!(
        Arc::clone(&f.policy)
            .resolve(Arc::clone(&f.document))
            .is_none()
    );
    assert!(
        old.sync_document(main.to_string_lossy().into_owned(), "old".to_owned(), 1)
            .is_err()
    );
    let epoch = f.authority.begin_roster_change();
    assert!(f.authority.publish_workspaces(
        epoch,
        vec![
            Owner {
                incarnation: "fixture-owner".to_owned(),
                root: Some(f.tree.0.to_string_lossy().into_owned())
            },
            Owner {
                incarnation: "nested-without-server".to_owned(),
                root: Some(nested.to_string_lossy().into_owned())
            },
        ],
        true
    ));
    assert!(!f.authority.publish_workspaces(stale_epoch, vec![], true));
    let revision = f
        .authority
        .begin_document_change("nested-view".to_owned(), "nested-visit".to_owned());
    assert!(
        publish_at(
            &f,
            epoch,
            revision,
            "nested-view",
            "nested-visit",
            Some("nested-without-server"),
            Some(&nested_file),
            true,
            true
        )
        .is_none()
    );
    let revision = f
        .authority
        .begin_document_change("fixture-view".to_owned(), "fresh-visit".to_owned());
    let valid = publish_at(
        &f,
        epoch,
        revision,
        "fixture-view",
        "fresh-visit",
        Some("fixture-owner"),
        Some(&main),
        true,
        true,
    )
    .unwrap();
    let valid = process
        .bind_document(valid, Arc::new(BoundRecorder::default()))
        .unwrap();
    valid
        .sync_document(main.to_string_lossy().into_owned(), "fresh".to_owned(), 1)
        .unwrap();
    wait_until(|| sync_packets(&f.bundle) == 1);
    assert_eq!(sync_packets(&f.bundle), 1);
    let reopened_epoch = f.authority.begin_roster_change();
    f.authority.publish_workspaces(
        reopened_epoch,
        vec![Owner {
            incarnation: "identical-root-new-visit".to_owned(),
            root: Some(f.tree.0.to_string_lossy().into_owned()),
        }],
        true,
    );
    let revision = f
        .authority
        .begin_document_change("fixture-view".to_owned(), "reopened-document".to_owned());
    let reopened = publish_at(
        &f,
        reopened_epoch,
        revision,
        "fixture-view",
        "reopened-document",
        Some("identical-root-new-visit"),
        Some(&main),
        true,
        true,
    )
    .unwrap();
    assert!(
        process
            .bind_document(Arc::clone(&reopened), Arc::new(BoundRecorder::default()))
            .is_err()
    );
    assert!(
        valid
            .sync_document(main.to_string_lossy().into_owned(), "stale".to_owned(), 1)
            .is_err()
    );
    let next = Arc::clone(&f.policy)
        .resolve(reopened)
        .unwrap()
        .open("typescript".to_owned(), Arc::new(Recorder::default()))
        .unwrap();
    next.shutdown();
    process.shutdown();
    wait_until(|| sync_packets(&f.bundle) == 1);
    assert_eq!(sync_packets(&f.bundle), 1);
}

#[test]
fn stale_publication_untitled_disabled_uneditable_and_unowned_are_local() {
    let f = Fixture::new(true);
    f.install(&f.bundle);
    let main = f.tree.0.join("main.ts");
    for (path, editable, enabled, owner) in [
        (None, true, true, Some("fixture-owner")),
        (Some(main.as_path()), false, true, Some("fixture-owner")),
        (Some(main.as_path()), true, false, Some("fixture-owner")),
        (Some(main.as_path()), true, true, None),
    ] {
        let revision = f
            .authority
            .begin_document_change("new-view".to_owned(), "visit".to_owned());
        assert!(
            publish_at(
                &f, f.epoch, revision, "new-view", "visit", owner, path, editable, enabled
            )
            .is_none()
        );
    }
    f.authority
        .retire_document("new-view".to_owned(), "visit".to_owned());
    let old = f
        .authority
        .begin_document_change("same-id".to_owned(), "old-incarnation".to_owned());
    let new = f
        .authority
        .begin_document_change("same-id".to_owned(), "new-incarnation".to_owned());
    let fresh = publish_at(
        &f,
        f.epoch,
        new,
        "same-id",
        "new-incarnation",
        Some("fixture-owner"),
        Some(&main),
        true,
        true,
    )
    .unwrap();
    assert!(
        publish_at(
            &f,
            f.epoch,
            old,
            "same-id",
            "old-incarnation",
            Some("fixture-owner"),
            Some(&main),
            true,
            true
        )
        .is_none()
    );
    f.authority
        .retire_document("same-id".to_owned(), "old-incarnation".to_owned());
    assert!(fresh.current());
    assert_eq!(spawns(&f.bundle), 0);
}

#[test]
fn agreeing_views_retire_independently_and_conflicts_do_not_revive_old_permits() {
    let f = Fixture::new(true);
    f.install(&f.home);
    let process = f.open();
    let main = f.tree.0.join("main.ts");
    let first = process
        .bind_document(Arc::clone(&f.document), Arc::new(BoundRecorder::default()))
        .unwrap();
    let second_permit = document_for(&f, "other-window-repeated-id", "other-visit", &main);
    let second = process
        .bind_document(second_permit, Arc::new(BoundRecorder::default()))
        .unwrap();
    first
        .sync_document(main.to_string_lossy().into_owned(), "same".to_owned(), 1)
        .unwrap();
    second
        .sync_document(main.to_string_lossy().into_owned(), "same".to_owned(), 1)
        .unwrap();
    f.authority
        .retire_document("fixture-view".to_owned(), "fixture-visit".to_owned());
    assert!(
        first
            .sync_document(main.to_string_lossy().into_owned(), "stale".to_owned(), 1)
            .is_err()
    );
    assert!(block_on(second.hover(main.to_string_lossy().into_owned(), 0, 0)).is_ok());
    let revision = f
        .authority
        .begin_document_change("conflict".to_owned(), "visit".to_owned());
    assert!(
        publish_at(
            &f,
            f.epoch,
            revision,
            "conflict",
            "visit",
            Some("different-policy-owner"),
            Some(&main),
            true,
            true
        )
        .is_none()
    );
    let count = sync_packets(&f.home);
    assert!(
        second
            .sync_document(main.to_string_lossy().into_owned(), "wrong".to_owned(), 1)
            .is_err()
    );
    f.authority
        .retire_document("conflict".to_owned(), "visit".to_owned());
    assert!(
        second
            .sync_document(main.to_string_lossy().into_owned(), "revived".to_owned(), 1)
            .is_err()
    );
    assert_eq!(sync_packets(&f.home), count);
    process.shutdown();
}

#[cfg(unix)]
#[test]
fn symlink_escape_and_atomic_save_require_a_fresh_binding() {
    use std::os::unix::fs::symlink;
    let f = Fixture::new(true);
    f.install(&f.home);
    let process = f.open();
    let main = f.tree.0.join("main.ts");
    let alias = f.tree.0.join("alias.ts");
    symlink(&main, &alias).unwrap();
    let permit = document_for(&f, "alias-view", "visit", &alias);
    let old = process
        .bind_document(permit, Arc::new(BoundRecorder::default()))
        .unwrap();
    let outside = Tree::new();
    let external = outside.0.join("external.ts");
    fs::write(&external, "outside").unwrap();
    fs::remove_file(&alias).unwrap();
    symlink(&external, &alias).unwrap();
    assert!(
        old.sync_document(alias.to_string_lossy().into_owned(), "escape".to_owned(), 1)
            .is_err()
    );
    fs::remove_file(&alias).unwrap();
    symlink(&main, &alias).unwrap();
    assert!(
        old.sync_document(
            alias.to_string_lossy().into_owned(),
            "revived".to_owned(),
            1
        )
        .is_err()
    );
    let revision = f
        .authority
        .begin_document_change("alias-view".to_owned(), "visit".to_owned());
    let replacement = f.tree.0.join("atomic-save");
    fs::write(&replacement, "saved").unwrap();
    fs::rename(replacement, &main).unwrap();
    let fresh = publish_at(
        &f,
        f.epoch,
        revision,
        "alias-view",
        "visit",
        Some("fixture-owner"),
        Some(&alias),
        true,
        true,
    )
    .unwrap();
    let fresh = process
        .bind_document(fresh, Arc::new(BoundRecorder::default()))
        .unwrap();
    fresh
        .sync_document(alias.to_string_lossy().into_owned(), "saved".to_owned(), 1)
        .unwrap();
    wait_until(|| sync_packets(&f.home) == 1);
    assert_eq!(sync_packets(&f.home), 1);
    process.shutdown();
}

#[test]
fn delayed_diagnostics_and_stale_teardown_cannot_touch_a_new_binding() {
    let f = Fixture::new(true);
    f.install(&f.home);
    let process = f.open();
    let main = f.tree.0.join("main.ts");
    let original_events = Arc::new(BoundRecorder::default());
    let old = process
        .bind_document(Arc::clone(&f.document), original_events.clone())
        .unwrap();
    fs::write(
        f.home.with_extension("diagnostic_pause"),
        "pause diagnostics",
    )
    .unwrap();
    old.sync_document(main.to_string_lossy().into_owned(), "same".to_owned(), 1)
        .unwrap();
    wait_until(|| sync_packets(&f.home) == 1);
    let new_events = Arc::new(BoundRecorder::default());
    let fresh = process
        .bind_document(
            document_for(&f, "fixture-view", "new-incarnation", &main),
            new_events.clone(),
        )
        .unwrap();
    fs::remove_file(f.home.with_extension("diagnostic_pause")).unwrap();
    fresh
        .sync_document(main.to_string_lossy().into_owned(), "same".to_owned(), 1)
        .unwrap();
    assert!(block_on(fresh.hover(main.to_string_lossy().into_owned(), 0, 0)).is_ok());
    assert!(original_events.diagnostics.lock().unwrap().is_empty());
    assert!(
        new_events
            .diagnostics
            .lock()
            .unwrap()
            .iter()
            .all(|(binding, _)| binding == &fresh.binding_id())
    );
    assert!(!new_events.diagnostics.lock().unwrap().is_empty());
    let closes = log(&f.home).matches("textDocument/didClose").count();
    old.close_document(main.to_string_lossy().into_owned())
        .unwrap();
    assert!(block_on(fresh.hover(main.to_string_lossy().into_owned(), 0, 0)).is_ok());
    assert_eq!(
        log(&f.home).matches("textDocument/didClose").count(),
        closes
    );
    process.shutdown();
}

#[cfg(unix)]
#[test]
fn failed_switch_reconfirms_prior_owner_and_only_proven_aliases_deduplicate() {
    use super::super::typescript_routing::TypeScriptWorkspaceIdentity as Owner;
    use std::os::unix::fs::symlink;
    let f = Fixture::new(false);
    f.install(&f.bundle);
    let process = f.open();
    let main = f.tree.0.join("main.ts");
    let old = process
        .bind_document(Arc::clone(&f.document), Arc::new(BoundRecorder::default()))
        .unwrap();
    let alias = f.tree.0.with_extension("workspace-alias");
    symlink(&f.tree.0, &alias).unwrap();
    let pending = f.authority.begin_roster_change();
    let restored = f.authority.begin_roster_change();
    assert!(!f.authority.publish_workspaces(pending, vec![], true));
    assert!(f.authority.publish_workspaces(
        restored,
        vec![
            Owner {
                incarnation: "fixture-owner".to_owned(),
                root: Some(f.tree.0.to_string_lossy().into_owned())
            },
            Owner {
                incarnation: "fixture-owner".to_owned(),
                root: Some(alias.to_string_lossy().into_owned())
            },
            Owner {
                incarnation: "accounted-home-scene".to_owned(),
                root: None
            },
        ],
        true
    ));
    let revision = f
        .authority
        .begin_document_change("fixture-view".to_owned(), "restored-visit".to_owned());
    let restored = publish_at(
        &f,
        restored,
        revision,
        "fixture-view",
        "restored-visit",
        Some("fixture-owner"),
        Some(&main),
        true,
        true,
    )
    .unwrap();
    let restored = process
        .bind_document(restored, Arc::new(BoundRecorder::default()))
        .unwrap();
    assert!(
        old.sync_document(main.to_string_lossy().into_owned(), "stale".to_owned(), 1)
            .is_err()
    );
    restored
        .sync_document(
            main.to_string_lossy().into_owned(),
            "restored".to_owned(),
            1,
        )
        .unwrap();
    wait_until(|| sync_packets(&f.bundle) == 1);
    let outside = Tree::new();
    fs::remove_file(&alias).unwrap();
    symlink(&outside.0, &alias).unwrap();
    assert!(
        restored
            .sync_document(
                main.to_string_lossy().into_owned(),
                "redirected".to_owned(),
                1
            )
            .is_err()
    );
    process.shutdown();
    fs::remove_file(alias).unwrap();
    assert_eq!(sync_packets(&f.bundle), 1);
}
