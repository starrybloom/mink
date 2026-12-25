use super::*;

#[derive(uniffi::Record)]
pub struct TrustedWorkspace {
    pub path: String,
    pub is_project: bool,
}

#[uniffi::export]
pub fn trusted_workspaces(storage_dir: String) -> Vec<TrustedWorkspace> {
    let _sessions = lock(&SESSIONS);
    let mut entries = Vec::new();
    for is_project in [false, true] {
        let dir = grant_directory(&storage_dir, is_project);
        for path in read_trusted_paths(&trust_file(&dir)) {
            if let Ok(path) = path.into_os_string().into_string() {
                entries.push(TrustedWorkspace { path, is_project });
            }
        }
    }
    entries.sort_by(|a, b| a.path.cmp(&b.path));
    entries
}

pub(super) fn grant_directory(storage: &str, project: bool) -> PathBuf {
    let mut dir = PathBuf::from(storage);
    if project {
        dir.push("projects");
    }
    dir
}

#[uniffi::export]
pub fn revoke_workspace_trust(storage_dir: String, entry: TrustedWorkspace) -> bool {
    // Use the saved identity even if the path has since moved or become a symlink.
    let dir = grant_directory(&storage_dir, entry.is_project);
    revoke(&dir, Path::new(&entry.path)).persisted
}

pub(super) fn revoke(storage_dir: &Path, scope: &Path) -> Revocation {
    let (result, claimed, dotnet_claimed, testing_shutdowns, debug_shutdowns) = {
        let sessions = lock(&SESSIONS);
        let visits: Vec<_> = sessions
            .get(&(storage_dir.to_owned(), scope.to_owned()))
            .into_iter()
            .flatten()
            .filter_map(Weak::upgrade)
            .collect();
        let mut windows: Vec<_> = visits.iter().map(|visit| lock(visit)).collect();
        let mut interrupted = Vec::new();
        let mut claimed = Vec::new();
        let mut dotnet_claimed = Vec::new();
        let mut testing_shutdowns = Vec::new();
        let mut debug_shutdowns = Vec::new();
        for inner in &mut windows {
            inner.trusted = false;
            stop_probe(inner);
            for op in inner.ops.values() {
                if op.emission.claim() {
                    interrupted.push(op.action.clone());
                    claimed.push(Arc::clone(op));
                }
            }
            for op in inner.dotnet.operations.values() {
                if op.claim_terminal() {
                    interrupted.push(op.action_name().to_string());
                    dotnet_claimed.push(Arc::clone(op));
                }
            }
            inner.dotnet.operations.clear();
            interrupted.extend(
                inner
                    .nuget
                    .cancel_all()
                    .into_iter()
                    .map(str::to_string),
            );
            let shutdown = crate::testing::shutdown_locked(
                inner,
                " because workspace trust was revoked",
            );
            interrupted.extend(shutdown.interrupted.iter().cloned());
            testing_shutdowns.push(shutdown);
            let debug_shutdown = crate::debug::shutdown_locked(
                inner,
                " because workspace trust was revoked",
            );
            interrupted.extend(debug_shutdown.interrupted.iter().cloned());
            debug_shutdowns.push(debug_shutdown);
        }
        drop(windows);
        for op in &claimed {
            op.signal_group(SIGKILL);
        }
        let persisted = persist_decision(storage_dir, scope, false).is_ok();
        (
            Revocation {
                interrupted,
                persisted,
            },
            claimed,
            dotnet_claimed,
            testing_shutdowns,
            debug_shutdowns,
        )
    };

    for op in &claimed {
        wait_group_gone(op.pgid, GROUP_GONE_TIMEOUT);
    }
    for op in claimed {
        op.emit_cancelled(" because workspace trust was revoked");
    }
    for op in &dotnet_claimed {
        op.terminate_for_interruption();
    }
    for op in dotnet_claimed {
        op.finish_interrupted(" because workspace trust was revoked");
    }
    for shutdown in testing_shutdowns {
        crate::testing::finish_shutdown(shutdown);
    }
    for shutdown in debug_shutdowns {
        crate::debug::finish_shutdown(shutdown);
    }
    result
}
