//! Workspace and launch options for one Roslyn worker.

use std::path::PathBuf;

use crate::csharp::capabilities::roslyn_log_dir;
use crate::csharp::protocol::Message;
use crate::csharp::requests::{file_uri, project_open_params, solution_open_params};

/// Workspace and launch options for one Roslyn worker.
#[derive(Debug, Clone)]
pub struct RoslynOptions {
    pub workspace_root: PathBuf,
    pub workspace_name: Option<String>,
    pub solution: Option<PathBuf>,
    pub projects: Vec<PathBuf>,
    pub auto_load_projects: bool,
    pub log_dir: PathBuf,
    /// Directory where the Roslyn language server is bundled inside the app
    /// (`Contents/Resources/roslyn-language-server`). Searched before any
    /// user-local install so a shipped app is self-contained.
    pub roslyn_dir: Option<PathBuf>,
}

impl RoslynOptions {
    pub fn new(workspace_root: impl Into<PathBuf>) -> Self {
        let workspace_root = workspace_root.into();
        let workspace_name = workspace_root
            .file_name()
            .map(|name| name.to_string_lossy().into_owned());
        Self {
            workspace_root,
            workspace_name,
            solution: None,
            projects: Vec::new(),
            auto_load_projects: false,
            log_dir: roslyn_log_dir(),
            roslyn_dir: None,
        }
    }

    pub fn with_solution(mut self, solution: impl Into<PathBuf>) -> Self {
        self.solution = Some(solution.into());
        self
    }

    pub fn with_projects(mut self, projects: impl IntoIterator<Item = impl Into<PathBuf>>) -> Self {
        self.projects = projects.into_iter().map(Into::into).collect();
        self
    }

    pub fn with_auto_load_projects(mut self, auto_load_projects: bool) -> Self {
        self.auto_load_projects = auto_load_projects;
        self
    }

    pub fn with_log_dir(mut self, log_dir: impl Into<PathBuf>) -> Self {
        self.log_dir = log_dir.into();
        self
    }

    pub fn with_roslyn_dir(mut self, roslyn_dir: impl Into<PathBuf>) -> Self {
        self.roslyn_dir = Some(roslyn_dir.into());
        self
    }

    // exposed for integration tests
    pub fn auto_load(&self) -> bool {
        self.auto_load_projects || (self.solution.is_none() && self.projects.is_empty())
    }

    /// `solution/open` / `project/open` notification sent after `initialized`.
    pub fn workspace_open_notification(&self) -> Option<Message> {
        if let Some(solution) = &self.solution {
            return Some(Message::Notification {
                method: "solution/open".to_string(),
                params: solution_open_params(&file_uri(solution)),
            });
        }
        if !self.projects.is_empty() {
            let uris: Vec<String> = self.projects.iter().map(|path| file_uri(path)).collect();
            return Some(Message::Notification {
                method: "project/open".to_string(),
                params: project_open_params(&uris),
            });
        }
        None
    }
}
