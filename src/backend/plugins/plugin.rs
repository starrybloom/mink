//! Built-in plugin descriptors, preference persistence and registry state (#60).
//!
//! A plugin has two independent axes of state:
//! * the *saved preference* (`enabled`), which is persisted through a [`Store`]
//!   so enabling/disabling survives relaunch; and
//! * *availability*, which describes whether the plugin's tools can actually
//!   run in the current environment (for example, a missing language server).
//!
//! A plugin can therefore be enabled by preference while being unavailable in
//! practice. Only an [`PluginDescriptor::is_active`] plugin can be used.

use std::collections::BTreeMap;
use std::fmt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

/// Map of plugin id to its saved enabled preference.
pub type Preferences = BTreeMap<String, bool>;

/// Whether a plugin's tools are currently usable.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub enum PluginAvailability {
    #[default]
    Available,
    Unavailable {
        reason: String,
    },
}

impl PluginAvailability {
    pub fn is_available(&self) -> bool {
        matches!(self, Self::Available)
    }

    pub fn unavailable_reason(&self) -> Option<&str> {
        match self {
            Self::Available => None,
            Self::Unavailable { reason } => Some(reason.as_str()),
        }
    }
}

/// Descriptor for a registered plugin.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PluginDescriptor {
    pub id: String,
    pub name: String,
    /// Language ids serviced by this plugin. Empty for non-language plugins.
    pub supported_languages: Vec<String>,
    /// Preference used when no saved preference exists for this plugin.
    pub default_enabled: bool,
    /// Whether the plugin's tools are available in the current environment.
    pub availability: PluginAvailability,
    /// Saved enabled preference (mutable runtime state).
    pub enabled: bool,
}

/// Backwards-compatible name for a plugin descriptor.
pub type Plugin = PluginDescriptor;

impl PluginDescriptor {
    /// Creates an available plugin that is enabled by default and supports no
    /// languages.
    pub fn new(id: impl Into<String>, name: impl Into<String>) -> Self {
        Self {
            id: id.into(),
            name: name.into(),
            supported_languages: Vec::new(),
            default_enabled: true,
            availability: PluginAvailability::Available,
            enabled: true,
        }
    }

    pub fn with_languages<I, S>(mut self, languages: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: Into<String>,
    {
        self.supported_languages = languages.into_iter().map(Into::into).collect();
        self
    }

    /// Sets the default preference and initializes `enabled` to match it.
    pub fn with_default_enabled(mut self, default_enabled: bool) -> Self {
        self.default_enabled = default_enabled;
        self.enabled = default_enabled;
        self
    }

    pub fn with_availability(mut self, availability: PluginAvailability) -> Self {
        self.availability = availability;
        self
    }

    pub fn unavailable(mut self, reason: impl Into<String>) -> Self {
        self.availability = PluginAvailability::Unavailable {
            reason: reason.into(),
        };
        self
    }

    /// True when the saved preference says the plugin is enabled.
    pub fn is_enabled(&self) -> bool {
        self.enabled
    }

    pub fn is_available(&self) -> bool {
        self.availability.is_available()
    }

    /// True only when the plugin is both enabled by preference and available.
    pub fn is_active(&self) -> bool {
        self.enabled && self.is_available()
    }

    pub fn supports_language(&self, language: &str) -> bool {
        let wanted = normalize_language_id(language);
        !wanted.is_empty()
            && self
                .supported_languages
                .iter()
                .any(|candidate| normalize_language_id(candidate) == wanted)
    }
}

/// Normalizes a language identifier (trimmed, lowercase, common aliases).
pub fn normalize_language_id(language: &str) -> String {
    match language.trim().to_ascii_lowercase().as_str() {
        "" => String::new(),
        "c#" | "cs" | "csharp" => "csharp".to_owned(),
        "ts" | "typescript" => "typescript".to_owned(),
        "tsx" | "typescriptreact" | "typescript-react" => "tsx".to_owned(),
        "js" | "javascript" | "mjs" | "cjs" => "javascript".to_owned(),
        "jsx" | "javascriptreact" | "javascript-react" => "jsx".to_owned(),
        "md" | "markdown" => "markdown".to_owned(),
        "mdx" => "mdx".to_owned(),
        "json" => "json".to_owned(),
        "jsonc" | "json5" => "jsonc".to_owned(),
        "yaml" | "yml" => "yaml".to_owned(),
        "html" | "htm" | "xhtml" => "html".to_owned(),
        "css" => "css".to_owned(),
        "scss" => "scss".to_owned(),
        "less" => "less".to_owned(),
        "xml" => "xml".to_owned(),
        "xaml" => "xaml".to_owned(),
        "msbuild" | "csproj" | "vbproj" | "fsproj" | "props" | "targets" => "msbuild".to_owned(),
        "razor" | "cshtml" => "razor".to_owned(),
        "toml" => "toml".to_owned(),
        "sql" => "sql".to_owned(),
        "graphql" | "gql" => "graphql".to_owned(),
        "protobuf" | "proto" => "protobuf".to_owned(),
        "shell" | "sh" | "bash" | "zsh" | "shellscript" | "console" => "shell".to_owned(),
        "dockerfile" | "docker" => "dockerfile".to_owned(),
        "patch" | "diff" => "patch".to_owned(),
        "plain" | "plain-text" | "plaintext" | "text" | "txt" => "plaintext".to_owned(),
        other => other.to_owned(),
    }
}

/// Error returned when persisting plugin preferences fails.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoreError {
    message: String,
}

impl StoreError {
    pub fn new(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
        }
    }
}

impl fmt::Display for StoreError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for StoreError {}

/// Persistence backend for plugin enable/disable preferences.
///
/// Implementations must be infallible on `load`: unreadable or corrupt data
/// yields an empty map so the registry falls back to descriptor defaults.
pub trait Store: Send + Sync {
    fn load(&self) -> Preferences;
    fn save(&self, preferences: &Preferences) -> Result<(), StoreError>;
}

/// In-memory store intended for tests and transient registries.
#[derive(Debug, Clone, Default)]
pub struct InMemoryStore {
    preferences: Arc<Mutex<Preferences>>,
}

impl InMemoryStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn with_preferences(preferences: Preferences) -> Self {
        Self {
            preferences: Arc::new(Mutex::new(preferences)),
        }
    }

    /// Returns a copy of the currently stored preferences.
    pub fn snapshot(&self) -> Preferences {
        self.lock().clone()
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Preferences> {
        self.preferences
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

impl Store for InMemoryStore {
    fn load(&self) -> Preferences {
        self.snapshot()
    }

    fn save(&self, preferences: &Preferences) -> Result<(), StoreError> {
        *self.lock() = preferences.clone();
        Ok(())
    }
}

/// JSON file-backed store. The file is created lazily on the first save and
/// defaults to `~/.mink/plugins.json`.
#[derive(Debug, Clone)]
pub struct FileStore {
    path: PathBuf,
}

impl FileStore {
    pub fn new(path: impl Into<PathBuf>) -> Self {
        Self { path: path.into() }
    }

    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Resolves the per-user preferences file under the home directory.
    pub fn default_path() -> PathBuf {
        let home = std::env::var_os("HOME")
            .filter(|value| !value.is_empty())
            .or_else(|| std::env::var_os("USERPROFILE").filter(|value| !value.is_empty()));
        match home {
            Some(home) => PathBuf::from(home).join(".mink").join("plugins.json"),
            None => PathBuf::from(".mink").join("plugins.json"),
        }
    }
}

impl Default for FileStore {
    fn default() -> Self {
        Self::new(Self::default_path())
    }
}

impl Store for FileStore {
    fn load(&self) -> Preferences {
        std::fs::read_to_string(&self.path)
            .ok()
            .and_then(|contents| decode_preferences(&contents))
            .unwrap_or_default()
    }

    fn save(&self, preferences: &Preferences) -> Result<(), StoreError> {
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent).map_err(|error| {
                StoreError::new(format!(
                    "failed to create plugin preferences directory {}: {error}",
                    parent.display()
                ))
            })?;
        }
        let contents = encode_preferences(preferences);
        let temp_path = self.path.with_extension("json.tmp");
        match std::fs::write(&temp_path, &contents)
            .and_then(|()| std::fs::rename(&temp_path, &self.path))
        {
            Ok(()) => Ok(()),
            Err(_) => std::fs::write(&self.path, contents).map_err(|error| {
                StoreError::new(format!(
                    "failed to write plugin preferences {}: {error}",
                    self.path.display()
                ))
            }),
        }
    }
}

/// Serializes preferences as a flat JSON object of `id -> enabled`.
// exposed for integration tests
pub fn encode_preferences(preferences: &Preferences) -> String {
    let mut output = String::from("{\n");
    let len = preferences.len();
    for (index, (id, enabled)) in preferences.iter().enumerate() {
        output.push_str("  ");
        encode_json_string(&mut output, id);
        output.push_str(": ");
        output.push_str(if *enabled { "true" } else { "false" });
        if index + 1 < len {
            output.push(',');
        }
        output.push('\n');
    }
    output.push_str("}\n");
    output
}

fn encode_json_string(output: &mut String, value: &str) {
    output.push('"');
    for ch in value.chars() {
        match ch {
            '"' => output.push_str("\\\""),
            '\\' => output.push_str("\\\\"),
            '\n' => output.push_str("\\n"),
            '\r' => output.push_str("\\r"),
            '\t' => output.push_str("\\t"),
            c if (c as u32) < 0x20 => {
                output.push_str(&format!("\\u{:04x}", c as u32));
            }
            c => output.push(c),
        }
    }
    output.push('"');
}

/// Parses the flat JSON object produced by [`encode_preferences`]. Any
/// malformed input returns `None` so callers fall back to defaults.
// exposed for integration tests
pub fn decode_preferences(input: &str) -> Option<Preferences> {
    let mut parser = JsonParser::new(input);
    parser.skip_whitespace();
    parser.expect('{')?;
    let mut preferences = Preferences::new();
    parser.skip_whitespace();
    if parser.peek() == Some('}') {
        parser.bump();
    } else {
        loop {
            parser.skip_whitespace();
            let id = parser.parse_string()?;
            parser.skip_whitespace();
            parser.expect(':')?;
            parser.skip_whitespace();
            let enabled = parser.parse_bool()?;
            preferences.insert(id, enabled);
            parser.skip_whitespace();
            match parser.bump()? {
                ',' => continue,
                '}' => break,
                _ => return None,
            }
        }
    }
    parser.skip_whitespace();
    if parser.peek().is_some() {
        return None;
    }
    Some(preferences)
}

struct JsonParser {
    chars: Vec<char>,
    pos: usize,
}

impl JsonParser {
    fn new(input: &str) -> Self {
        Self {
            chars: input.chars().collect(),
            pos: 0,
        }
    }

    fn peek(&self) -> Option<char> {
        self.chars.get(self.pos).copied()
    }

    fn bump(&mut self) -> Option<char> {
        let ch = self.peek()?;
        self.pos += 1;
        Some(ch)
    }

    fn skip_whitespace(&mut self) {
        while matches!(self.peek(), Some(' ' | '\n' | '\r' | '\t')) {
            self.pos += 1;
        }
    }

    fn expect(&mut self, expected: char) -> Option<()> {
        if self.bump() == Some(expected) {
            Some(())
        } else {
            None
        }
    }

    fn parse_bool(&mut self) -> Option<bool> {
        if self.chars[self.pos..].starts_with(&['t', 'r', 'u', 'e']) {
            self.pos += 4;
            Some(true)
        } else if self.chars[self.pos..].starts_with(&['f', 'a', 'l', 's', 'e']) {
            self.pos += 5;
            Some(false)
        } else {
            None
        }
    }

    fn parse_string(&mut self) -> Option<String> {
        self.expect('"')?;
        let mut output = String::new();
        loop {
            match self.bump()? {
                '"' => return Some(output),
                '\\' => match self.bump()? {
                    '"' => output.push('"'),
                    '\\' => output.push('\\'),
                    '/' => output.push('/'),
                    'n' => output.push('\n'),
                    'r' => output.push('\r'),
                    't' => output.push('\t'),
                    'b' => output.push('\u{0008}'),
                    'f' => output.push('\u{000c}'),
                    'u' => {
                        let mut code = 0u32;
                        for _ in 0..4 {
                            let ch = self.bump()?;
                            code = code * 16 + ch.to_digit(16)?;
                        }
                        output.push(char::from_u32(code)?);
                    }
                    _ => return None,
                },
                ch if (ch as u32) < 0x20 => return None,
                ch => output.push(ch),
            }
        }
    }
}

/// In-memory registry of plugins keyed by unique id.
#[derive(Clone)]
pub struct PluginRegistry {
    plugins: Vec<PluginDescriptor>,
    store: Arc<dyn Store>,
    preferences: Preferences,
}

impl fmt::Debug for PluginRegistry {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PluginRegistry")
            .field("plugins", &self.plugins)
            .field("preferences", &self.preferences)
            .finish_non_exhaustive()
    }
}

impl Default for PluginRegistry {
    fn default() -> Self {
        Self::new()
    }
}

impl PluginRegistry {
    /// Creates an empty registry backed by the default file store
    /// (`~/.mink/plugins.json`), loading any saved preferences.
    pub fn new() -> Self {
        Self::with_store(FileStore::default())
    }

    /// Creates an empty registry whose preferences live only in memory.
    pub fn in_memory() -> Self {
        Self::with_store(InMemoryStore::new())
    }

    /// Creates an empty registry using the provided store and loads saved
    /// preferences from it.
    pub fn with_store(store: impl Store + 'static) -> Self {
        let store: Arc<dyn Store> = Arc::new(store);
        let preferences = store.load();
        Self {
            plugins: Vec::new(),
            store,
            preferences,
        }
    }

    /// Creates a registry using a custom store and `FileStore`-independent
    /// defaults; useful for tests while exercising builtins.
    pub fn with_builtins_and_store(store: impl Store + 'static) -> Self {
        let mut registry = Self::with_store(store);
        for descriptor in builtin_descriptors() {
            registry.register_descriptor(descriptor);
        }
        registry
    }

    /// Registers a plugin with minimal metadata, returning `false` when the id
    /// is empty or duplicated.
    pub fn register(&mut self, id: impl Into<String>, name: impl Into<String>) -> bool {
        self.register_descriptor(PluginDescriptor::new(id, name))
    }

    /// Registers a descriptor. Saved preferences override its default state.
    /// Returns `false` when the id is empty or duplicated.
    pub fn register_descriptor(&mut self, mut descriptor: PluginDescriptor) -> bool {
        if descriptor.id.is_empty() || self.contains(&descriptor.id) {
            return false;
        }
        descriptor.enabled = self
            .preferences
            .get(&descriptor.id)
            .copied()
            .unwrap_or(descriptor.default_enabled);
        self.plugins.push(descriptor);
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
        self.plugins
            .iter()
            .map(|plugin| plugin.id.as_str())
            .collect()
    }

    pub fn plugins(&self) -> &[PluginDescriptor] {
        &self.plugins
    }

    pub fn descriptor(&self, id: &str) -> Option<&PluginDescriptor> {
        self.plugins.iter().find(|plugin| plugin.id == id)
    }

    pub fn descriptor_mut(&mut self, id: &str) -> Option<&mut PluginDescriptor> {
        self.plugins.iter_mut().find(|plugin| plugin.id == id)
    }

    /// Returns the saved preference for a plugin, if registered.
    pub fn is_enabled(&self, id: &str) -> Option<bool> {
        self.descriptor(id).map(PluginDescriptor::is_enabled)
    }

    pub fn is_available(&self, id: &str) -> Option<bool> {
        self.descriptor(id).map(PluginDescriptor::is_available)
    }

    /// True only when the plugin is registered, enabled and available.
    pub fn is_active(&self, id: &str) -> Option<bool> {
        self.descriptor(id).map(PluginDescriptor::is_active)
    }

    pub fn preferences(&self) -> &Preferences {
        &self.preferences
    }

    /// Enables a plugin. Idempotent; returns `false` for unknown ids.
    pub fn enable(&mut self, id: &str) -> bool {
        self.set_enabled(id, true)
    }

    /// Disables a plugin without affecting any other plugin. Idempotent;
    /// returns `false` for unknown ids.
    pub fn disable(&mut self, id: &str) -> bool {
        self.set_enabled(id, false)
    }

    /// Sets the enabled preference for a single plugin and persists it.
    /// Only the targeted plugin changes; returns `false` for unknown ids.
    pub fn set_enabled(&mut self, id: &str, enabled: bool) -> bool {
        let Some(index) = self.plugins.iter().position(|plugin| plugin.id == id) else {
            return false;
        };
        let unchanged = self.plugins[index].enabled == enabled;
        self.plugins[index].enabled = enabled;
        if unchanged && self.preferences.get(id) == Some(&enabled) {
            return true;
        }
        let snapshot: Preferences = self
            .plugins
            .iter()
            .map(|plugin| (plugin.id.clone(), plugin.enabled))
            .collect();
        self.preferences = snapshot;
        // Persistence errors must never prevent toggling in memory; the
        // registry simply falls back to its current state on next launch.
        let _ = self.store.save(&self.preferences);
        true
    }

    /// Updates whether a plugin's tools are available at runtime.
    pub fn set_availability(&mut self, id: &str, availability: PluginAvailability) -> bool {
        match self.descriptor_mut(id) {
            Some(descriptor) => {
                descriptor.availability = availability;
                true
            }
            None => false,
        }
    }

    pub fn mark_available(&mut self, id: &str) -> bool {
        self.set_availability(id, PluginAvailability::Available)
    }

    pub fn mark_unavailable(&mut self, id: &str, reason: impl Into<String>) -> bool {
        self.set_availability(
            id,
            PluginAvailability::Unavailable {
                reason: reason.into(),
            },
        )
    }

    /// Registry pre-populated with the plugins bundled with Mink, backed by the
    /// default file store so preferences survive relaunch.
    pub fn with_builtins() -> Self {
        Self::with_builtins_and_store(FileStore::default())
    }
}

/// Descriptors for the language plugins bundled with Mink. Each is enabled by
/// default; Git and other essential features are not plugins and so are absent.
pub fn builtin_descriptors() -> Vec<PluginDescriptor> {
    vec![
        PluginDescriptor::new("csharp", "C#")
            .with_languages(["csharp"])
            .with_default_enabled(true),
        PluginDescriptor::new("razor", "Razor")
            .with_languages(["razor"])
            .with_default_enabled(true),
        PluginDescriptor::new("markdown", "Markdown")
            .with_languages(["markdown"])
            .with_default_enabled(true),
        PluginDescriptor::new("typescript", "TypeScript")
            .with_languages(["typescript"])
            .with_default_enabled(false),
    ]
}
