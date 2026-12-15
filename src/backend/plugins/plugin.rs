/// Descriptor for a registered plugin.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plugin {
    pub id: String,
    pub name: String,
}

/// In-memory registry of plugins keyed by unique id.
#[derive(Debug, Default, Clone)]
pub struct PluginRegistry {
    plugins: Vec<Plugin>,
}

impl PluginRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    /// Registers a plugin. Returns `false` when the id is empty or duplicated.
    pub fn register(&mut self, id: impl Into<String>, name: impl Into<String>) -> bool {
        let id = id.into();
        if id.is_empty() || self.contains(&id) {
            return false;
        }
        self.plugins.push(Plugin {
            id,
            name: name.into(),
        });
        true
    }

    pub fn contains(&self, id: &str) -> bool {
        self.plugins.iter().any(|plugin| plugin.id == id)
    }

    pub fn len(&self) -> usize {
        self.plugins.len()
    }

    pub fn is_empty(&self) -> bool {
        self.plugins.is_empty()
    }

    pub fn ids(&self) -> Vec<&str> {
        self.plugins.iter().map(|plugin| plugin.id.as_str()).collect()
    }

    /// Registry pre-populated with the plugins bundled with Mink.
    pub fn with_builtins() -> Self {
        let mut registry = Self::new();
        registry.register("git", "Git");
        registry.register("lsp", "Language Server Protocol");
        registry
    }
}
