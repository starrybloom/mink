//! Complete owner snapshots and immutable per-view TypeScript authorizations.
use super::typescript_policy::{TypeScriptLaunchPolicy, TypeScriptToolSource};
use crate::csharp::listener::LanguageDiagnostic;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock, Weak};

#[uniffi::export(with_foreign)]
pub trait TypeScriptDocumentListener: Send + Sync {
    fn status(
        &self,
        binding_id: String,
        state: String,
        detail: String,
        attempt: u32,
        delay_seconds: u32,
    );
    fn diagnostics(
        &self,
        binding_id: String,
        path: String,
        version: i64,
        items: Vec<LanguageDiagnostic>,
    );
}

pub struct DocumentAuthorization {
    pub(super) permit: Arc<TypeScriptDocumentPermit>,
    pub(super) policy: Arc<TypeScriptLaunchPolicy>,
    pub(super) generation: u64,
    pub(super) source: TypeScriptToolSource,
    pub(super) listener: Arc<dyn TypeScriptDocumentListener>,
}

impl DocumentAuthorization {
    pub(super) fn current(&self) -> bool {
        self.permit.current() && self.policy.authorize_document(self.generation, self.source)
    }

    pub(super) fn admit(&self) -> bool {
        #[cfg(test)]
        {
            let callback = self.permit.before_wire.lock().unwrap().take();
            if let Some(callback) = callback {
                callback();
            }
        }
        if !self.permit.roots_current() {
            self.permit.revoke();
            return false;
        }
        if self.permit.requested_path.canonicalize().ok().as_ref() != Some(&self.permit.canonical) {
            self.permit.revoke();
            return false;
        }
        let state = self
            .permit
            .authority
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        self.permit.current_locked(&state)
            && self.policy.authorize_document(self.generation, self.source)
    }

    pub(super) fn destination_matches(&self, path: &std::path::Path, version: i64) -> bool {
        if !self.current() { return false; }
        let Ok(canonical) = path.canonicalize() else { return false; };
        let state = self.permit.authority.lock().unwrap_or_else(|error| error.into_inner());
        state.views.values().filter_map(|view| view.permit.as_ref()).any(|permit|
            permit.canonical == canonical && permit.owner == self.permit.owner
                && permit.root == self.permit.root && permit.content_revision == version
                && permit.current_locked(&state))
    }

    pub(super) fn path_matches(&self, path: &std::path::Path) -> bool {
        path.canonicalize().ok().as_ref() == Some(&self.permit.canonical) && self.current()
    }
}

#[derive(Clone, uniffi::Record)]
pub struct TypeScriptWorkspaceIdentity {
    pub incarnation: String,
    pub root: Option<String>,
}

struct Claim {
    path: PathBuf,
    owner: Option<String>,
}

struct View {
    claim: Option<Claim>,
    incarnation: String,
    revision: u64,
    permit: Option<Arc<TypeScriptDocumentPermit>>,
}

struct RoutingState {
    epoch: u64,
    next_revision: u64,
    complete: bool,
    roster_published: bool,
    roots: Vec<(String, Option<PathBuf>, Option<PathBuf>)>,
    views: HashMap<String, View>,
}

#[derive(uniffi::Object)]
pub struct TypeScriptRoutingAuthority {
    state: Arc<Mutex<RoutingState>>,
}

#[uniffi::export]
pub fn type_script_routing_authority() -> Arc<TypeScriptRoutingAuthority> {
    static AUTHORITY: OnceLock<Arc<TypeScriptRoutingAuthority>> = OnceLock::new();
    Arc::clone(AUTHORITY.get_or_init(|| {
        Arc::new(TypeScriptRoutingAuthority {
            state: Arc::new(Mutex::new(RoutingState {
                epoch: 0,
                next_revision: 0,
                complete: false,
                roster_published: false,
                roots: Vec::new(),
                views: HashMap::new(),
            })),
        })
    }))
}

#[uniffi::export]
impl TypeScriptRoutingAuthority {
    pub fn begin_roster_change(&self) -> u64 {
        let mut state = self.state.lock().unwrap_or_else(|error| error.into_inner());
        for view in state.views.values() {
            if let Some(permit) = &view.permit {
                permit.revoke();
            }
        }
        state.epoch += 1;
        state.complete = false;
        state.roster_published = false;
        state.epoch
    }

    /// Call off-main: canonicalization precedes atomic compare-and-publication.
    pub fn publish_workspaces(
        &self,
        expected_epoch: u64,
        workspaces: Vec<TypeScriptWorkspaceIdentity>,
        complete: bool,
    ) -> bool {
        let mut roots = Vec::new();
        let mut valid = complete;
        for workspace in workspaces {
            if workspace.incarnation.is_empty() {
                valid = false;
            }
            let requested = workspace.root.map(PathBuf::from);
            let root = match &requested {
                None => None,
                Some(root) => match root.canonicalize() {
                    Ok(root) if root.is_dir() => Some(root),
                    _ => {
                        valid = false;
                        None
                    }
                },
            };
            if let Some((_, existing, _)) =
                roots.iter().find(|(id, _, _)| id == &workspace.incarnation)
            {
                if existing != &root {
                    valid = false;
                }
            }
            roots.push((workspace.incarnation, root, requested));
        }
        let mut state = self.state.lock().unwrap_or_else(|error| error.into_inner());
        if state.epoch != expected_epoch || state.roster_published {
            return false;
        }
        state.roster_published = true;
        state.roots = roots;
        state.complete = valid;
        true
    }

    pub fn begin_document_change(&self, view_id: String, document_incarnation: String) -> u64 {
        let mut state = self.state.lock().unwrap_or_else(|error| error.into_inner());
        if let Some(view) = state.views.get(&view_id) {
            if let Some(permit) = &view.permit {
                permit.revoke();
            }
        }
        state.next_revision += 1;
        let revision = state.next_revision;
        state.views.insert(
            view_id,
            View {
                claim: None,
                incarnation: document_incarnation,
                revision,
                permit: None,
            },
        );
        revision
    }

    pub fn retire_document(&self, view_id: String, document_incarnation: String) {
        let mut state = self.state.lock().unwrap_or_else(|error| error.into_inner());
        if state
            .views
            .get(&view_id)
            .is_some_and(|view| view.incarnation == document_incarnation)
        {
            if let Some(permit) = state
                .views
                .get(&view_id)
                .and_then(|view| view.permit.as_ref())
            {
                permit.revoke();
            }
            state.views.remove(&view_id);
        }
    }

    /// Untitled, noneditable and disabled documents return before any filesystem probe.
    pub fn publish_document(
        &self,
        expected_roster_epoch: u64,
        expected_document_revision: u64,
        view_id: String,
        document_incarnation: String,
        workspace_incarnation: Option<String>,
        path: Option<String>,
        language: String,
        editable: bool,
        plugin_enabled: bool,
        content_revision: i64,
    ) -> Option<Arc<TypeScriptDocumentPermit>> {
        if content_revision <= 0
            || !editable
            || !plugin_enabled
            || !super::typescript_policy::is_typescript(&language)
        {
            return None;
        }
        let requested_path = PathBuf::from(path?);
        let canonical = requested_path.canonicalize().ok()?;
        if !canonical.is_file() {
            return None;
        }
        let owner = workspace_incarnation;
        let mut state = self.state.lock().unwrap_or_else(|error| error.into_inner());
        if !state.complete || state.epoch != expected_roster_epoch {
            return None;
        }
        let view = state.views.get(&view_id)?;
        if view.incarnation != document_incarnation
            || view.revision != expected_document_revision
            || view.permit.is_some()
        {
            return None;
        }
        state.views.get_mut(&view_id)?.claim = Some(Claim {
            path: canonical.clone(),
            owner: owner.clone(),
        });
        let conflicting = state
            .views
            .values()
            .filter_map(|view| view.claim.as_ref())
            .filter(|claim| claim.path == canonical)
            .any(|claim| claim.owner != owner);
        if conflicting {
            for permit in state
                .views
                .values()
                .filter_map(|view| view.permit.as_ref())
                .filter(|permit| permit.canonical == canonical)
            {
                permit.revoke();
            }
            return None;
        }
        let owner = owner?;
        let root = unique_owner(&state, &canonical, &owner)?;
        let permit = Arc::new(TypeScriptDocumentPermit {
            launches: Mutex::new(Vec::new()),
            revoked: AtomicBool::new(false),
            #[cfg(test)]
            before_wire: Mutex::new(None),
            authority: Arc::clone(&self.state),
            epoch: expected_roster_epoch,
            revision: expected_document_revision,
            view_id: view_id.clone(),
            document_incarnation,
            owner,
            requested_path,
            canonical,
            root,
            content_revision,
        });
        state.views.get_mut(&view_id)?.permit = Some(Arc::clone(&permit));
        Some(permit)
    }
}

fn unique_owner(state: &RoutingState, path: &std::path::Path, expected: &str) -> Option<PathBuf> {
    let mut matches = Vec::new();
    for (id, root, _) in &state.roots {
        if let Some(root) = root.as_ref().filter(|root| path.starts_with(root)) {
            if !matches
                .iter()
                .any(|(existing_id, existing_root)| existing_id == &id && existing_root == &root)
            {
                matches.push((id, root));
            }
        }
    }
    if matches.len() != 1 || matches[0].0 != expected {
        return None;
    }
    Some(matches[0].1.clone())
}

#[derive(uniffi::Object)]
pub struct TypeScriptDocumentPermit {
    launches: Mutex<Vec<Weak<super::typescript_policy::LaunchApproval>>>,
    revoked: AtomicBool,
    #[cfg(test)]
    pub(super) before_wire: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    authority: Arc<Mutex<RoutingState>>,
    epoch: u64,
    pub(super) revision: u64,
    view_id: String,
    document_incarnation: String,
    pub(super) owner: String,
    requested_path: PathBuf,
    pub(super) canonical: PathBuf,
    pub(super) root: PathBuf,
    pub(super) content_revision: i64,
}

#[uniffi::export]
impl TypeScriptDocumentPermit {
    pub fn binding_id(&self) -> String {
        format!(
            "{}:{}:{}",
            self.view_id, self.document_incarnation, self.revision
        )
    }
}

impl TypeScriptDocumentPermit {
    fn revoke(&self) {
        self.revoked.store(true, Ordering::Release);
        let launches: Vec<_> = self
            .launches
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .iter()
            .filter_map(Weak::upgrade)
            .collect();
        for launch in launches {
            launch.revoke_pending();
        }
    }

    pub(super) fn admit_launch(&self, authorize: impl FnOnce() -> bool) -> bool {
        let state = self
            .authority
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        self.current_locked(&state) && authorize()
    }

    pub(super) fn track_launch(&self, launch: &Arc<super::typescript_policy::LaunchApproval>) {
        self.launches
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .push(Arc::downgrade(launch));
    }

    fn roots_current(&self) -> bool {
        let roots = self
            .authority
            .lock()
            .unwrap_or_else(|error| error.into_inner())
            .roots
            .clone();
        roots
            .iter()
            .all(|(_, canonical, requested)| match (canonical, requested) {
                (None, None) => true,
                (Some(canonical), Some(requested)) => {
                    requested.canonicalize().ok().as_ref() == Some(canonical)
                }
                _ => false,
            })
    }

    pub(super) fn was_bound_path(&self, path: &std::path::Path) -> bool {
        path == self.requested_path || path == self.canonical
    }

    pub(super) fn current(&self) -> bool {
        if !self.roots_current() {
            self.revoked.store(true, Ordering::Release);
            return false;
        }
        if self.requested_path.canonicalize().ok().as_ref() != Some(&self.canonical)
            || !self.canonical.is_file()
        {
            self.revoked.store(true, Ordering::Release);
            return false;
        }
        let state = self
            .authority
            .lock()
            .unwrap_or_else(|error| error.into_inner());
        self.current_locked(&state)
    }

    fn current_locked(&self, state: &RoutingState) -> bool {
        !self.revoked.load(Ordering::Acquire)
            && state.complete
            && state.epoch == self.epoch
            && unique_owner(state, &self.canonical, &self.owner).as_ref() == Some(&self.root)
            && state.views.get(&self.view_id).is_some_and(|view| {
                view.incarnation == self.document_incarnation
                    && view.revision == self.revision
                    && view
                        .permit
                        .as_ref()
                        .is_some_and(|permit| std::ptr::eq(permit.as_ref(), self))
            })
            && state
                .views
                .values()
                .filter_map(|view| view.claim.as_ref())
                .filter(|claim| claim.path == self.canonical)
                .all(|claim| claim.owner.as_ref() == Some(&self.owner))
            && state
                .views
                .values()
                .filter_map(|view| view.permit.as_ref())
                .filter(|permit| permit.canonical == self.canonical)
                .all(|permit| permit.owner == self.owner && permit.root == self.root)
    }
}

impl TypeScriptRoutingAuthority {
    #[cfg(test)]
    pub(super) fn isolated() -> Arc<Self> {
        Arc::new(Self {
            state: Arc::new(Mutex::new(RoutingState {
                epoch: 0,
                next_revision: 0,
                complete: false,
                roster_published: false,
                roots: Vec::new(),
                views: HashMap::new(),
            })),
        })
    }
}
