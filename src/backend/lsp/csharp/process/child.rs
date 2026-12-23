//! Spawned child process guard and runtime environment resolution.

use std::io;
use std::path::Path;
use std::process::{Child, Command, Stdio};

use crate::csharp::resolver::RoslynCommand;

pub(super) struct ChildGuard {
    pub(super) child: Child,
}

impl ChildGuard {
    pub(super) fn spawn(command: &RoslynCommand, cwd: &Path) -> io::Result<Self> {
        let mut child = Command::new(&command.program);
        child
            .args(&command.args)
            .current_dir(cwd)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        // Compact fragmented large objects without imposing a hard heap ceiling.
        for (key, default) in [
            ("gcServer", "0"),
            ("TieredPGO", "0"),
            ("GCConserveMemory", "5"),
        ] {
            let name = format!("DOTNET_{key}");
            if std::env::var_os(&name).is_none()
                && std::env::var_os(format!("COMPlus_{key}")).is_none()
            {
                child.env(name, default);
            }
        }
        for (name, value) in runtime_env(&command.program) {
            child.env(name, value);
        }
        Ok(Self {
            child: child.spawn()?,
        })
    }
}

impl Drop for ChildGuard {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// If the resolved apphost sits next to a private `.NET` runtime directory,
/// point the child at it (matching the POC's provisioned tool layout).
fn runtime_env(program: &Path) -> Vec<(String, String)> {
    let Some(parent) = program.parent() else {
        return Vec::new();
    };
    let runtime = parent.join("dotnet");
    let dotnet = runtime.join(format!("dotnet{}", std::env::consts::EXE_SUFFIX));
    if !dotnet.is_file() {
        return Vec::new();
    }
    let root = runtime.to_string_lossy().into_owned();
    let arch = if cfg!(target_arch = "aarch64") {
        "ARM64"
    } else {
        "X64"
    };
    vec![
        ("DOTNET_ROOT".to_string(), root.clone()),
        (format!("DOTNET_ROOT_{arch}"), root),
    ]
}
