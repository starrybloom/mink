//! Workspace and launch options for one Roslyn worker.

use std::path::PathBuf;
use std::time::Duration;

use super::references::expand_project_references;
use crate::csharp::capabilities::{PROJECT_LOAD_TIMEOUT, roslyn_log_dir};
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
    /// Why the explicitly chosen project/solution could not be classified
    /// (for example an unsupported extension). Reported as `loadFailed`.
    pub project_error: Option<String>,
    /// Post-initialization bound on waiting for project readiness.
    pub load_timeout: Duration,
    pub(super) usage: super::usage::UsageIndex,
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
            project_error: None,
            load_timeout: PROJECT_LOAD_TIMEOUT,
            usage: Default::default(),
        }
    }

    /// Choose the project or solution the user opened. Relative paths resolve
    /// against `workspace_root`; `.sln`/`.slnx` open as a solution and
    /// `.csproj` as a single project. Unknown extensions are retained as a
    /// load error so the worker can report `loadFailed` without spawning.
    pub fn select_project(mut self, project: &str) -> Self {
        let trimmed = project.trim();
        if trimmed.is_empty() {
            return self;
        }
        let path = PathBuf::from(trimmed);
        let path = if path.is_absolute() {
            path
        } else {
            self.workspace_root.join(path)
        };
        let extension = path
            .extension()
            .and_then(|extension| extension.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        match extension.as_str() {
            "sln" | "slnx" => {
                self.solution = Some(path);
                self.projects.clear();
                self.auto_load_projects = false;
                self.project_error = None;
            }
            "csproj" => {
                self.projects = vec![path];
                self.solution = None;
                self.auto_load_projects = false;
                self.project_error = None;
            }
            _ => {
                self.project_error = Some(format!(
                    "Unsupported project or solution: {}",
                    path.display()
                ));
            }
        }
        self
    }

    /// Validate the chosen workspace/project before spawning Roslyn. Errors
    /// are user-facing `loadFailed` details.
    pub fn validate_selection(&self) -> Result<(), String> {
        if let Some(error) = &self.project_error {
            return Err(error.clone());
        }
        if !self.workspace_root.is_dir() {
            return Err(format!(
                "Workspace folder not found: {}",
                self.workspace_root.display()
            ));
        }
        if let Some(solution) = &self.solution {
            if !solution.is_file() {
                return Err(format!("Solution not found: {}", solution.display()));
            }
        } else {
            for project in &self.projects {
                if !project.is_file() {
                    return Err(format!("Project not found: {}", project.display()));
                }
            }
        }
        Ok(())
    }

    /// Human-readable target for `loading`/`ready` status details.
    pub fn load_detail(&self) -> String {
        if let Some(solution) = &self.solution {
            return solution.display().to_string();
        }
        if let Some(project) = self.projects.first() {
            return project.display().to_string();
        }
        self.workspace_root.display().to_string()
    }

    pub fn with_solution(mut self, solution: impl Into<PathBuf>) -> Self {
        self.solution = Some(solution.into());
        self.project_error = None;
        self
    }

    pub fn with_projects(mut self, projects: impl IntoIterator<Item = impl Into<PathBuf>>) -> Self {
        self.projects = projects.into_iter().map(Into::into).collect();
        self.project_error = None;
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

    pub fn with_load_timeout(mut self, load_timeout: Duration) -> Self {
        self.load_timeout = load_timeout;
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
            let projects = expand_project_references(&self.projects);
            let uris: Vec<String> = projects.iter().map(|path| file_uri(path)).collect();
            return Some(Message::Notification {
                method: "project/open".to_string(),
                params: project_open_params(&uris),
            });
        }
        None
    }
}
