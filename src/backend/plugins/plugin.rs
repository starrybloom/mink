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
        "md" | "markdown" => "markdown".to_owned(),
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
fn encode_preferences(preferences: &Preferences) -> String {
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
fn decode_preferences(input: &str) -> Option<Preferences> {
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
        self.plugins.iter().map(|plugin| plugin.id.as_str()).collect()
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

/// Descriptors for the plugins bundled with Mink.
pub fn builtin_descriptors() -> Vec<PluginDescriptor> {
    vec![
        PluginDescriptor::new("git", "Git"),
        PluginDescriptor::new("csharp", "C#")
            .with_languages(["csharp"])
            .with_default_enabled(true),
        PluginDescriptor::new("lsp", "Language Server Protocol")
            .with_languages(["razor", "typescript", "markdown"]),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    static NEXT_TEMP_ID: AtomicUsize = AtomicUsize::new(0);

    fn temp_dir(label: &str) -> PathBuf {
        let id = NEXT_TEMP_ID.fetch_add(1, Ordering::Relaxed);
        std::env::temp_dir().join(format!(
            "mink-plugins-{label}-{}-{id}",
            std::process::id()
        ))
    }

    fn csharp_roslyn() -> PluginDescriptor {
        PluginDescriptor::new("roslyn", "Roslyn")
            .with_languages(["csharp"])
            .with_default_enabled(true)
    }

    #[test]
    fn descriptor_defaults_are_sane() {
        let descriptor = PluginDescriptor::new("git", "Git");
        assert_eq!(descriptor.id, "git");
        assert_eq!(descriptor.name, "Git");
        assert!(descriptor.supported_languages.is_empty());
        assert!(descriptor.default_enabled);
        assert!(descriptor.enabled);
        assert_eq!(descriptor.availability, PluginAvailability::Available);
        assert!(descriptor.is_enabled());
        assert!(descriptor.is_available());
        assert!(descriptor.is_active());
        assert!(!descriptor.supports_language("csharp"));
    }

    #[test]
    fn descriptor_builders_configure_defaults_and_availability() {
        let descriptor = PluginDescriptor::new("roslyn", "Roslyn")
            .with_languages(["csharp", "C#"])
            .with_default_enabled(false);
        assert!(!descriptor.default_enabled);
        assert!(!descriptor.enabled);
        assert!(!descriptor.is_active());
        assert!(descriptor.supports_language("csharp"));
        assert!(descriptor.supports_language("cs"));

        let unavailable = csharp_roslyn().unavailable("dotnet not found");
        assert!(unavailable.enabled);
        assert!(!unavailable.is_available());
        assert!(!unavailable.is_active());
        assert_eq!(unavailable.availability.unavailable_reason(), Some("dotnet not found"));
    }

    #[test]
    fn builtins_include_csharp_enabled_by_default() {
        let registry = PluginRegistry::with_builtins_and_store(InMemoryStore::new());
        assert_eq!(registry.len(), 3);
        assert!(registry.contains("git"));
        assert!(registry.contains("lsp"));

        let csharp = registry.descriptor("csharp").expect("csharp descriptor");
        assert!(csharp.supports_language("csharp"));
        assert!(csharp.default_enabled);
        assert!(csharp.is_enabled());
        assert!(!csharp.supports_language("typescript"));

        let lsp = registry.descriptor("lsp").expect("lsp descriptor");
        assert!(!lsp.supports_language("csharp"));
        assert!(lsp.supports_language("typescript"));
        assert!(lsp.default_enabled);
    }

    #[test]
    fn register_rejects_empty_and_duplicate_ids() {
        let mut registry = PluginRegistry::in_memory();
        assert!(registry.register_descriptor(csharp_roslyn()));
        assert!(!registry.register_descriptor(csharp_roslyn()));
        assert!(!registry.register("", "Empty"));
        assert_eq!(registry.len(), 1);
    }

    #[test]
    fn enable_disable_is_idempotent_and_scoped() {
        let store = InMemoryStore::new();
        let mut registry = PluginRegistry::with_builtins_and_store(store.clone());

        assert_eq!(registry.is_enabled("git"), Some(true));
        assert_eq!(registry.is_enabled("lsp"), Some(true));

        assert!(registry.disable("lsp"));
        assert_eq!(registry.is_enabled("lsp"), Some(false));
        // Idempotent: still disabled and still succeeds.
        assert!(registry.disable("lsp"));
        assert_eq!(registry.is_enabled("lsp"), Some(false));
        // Other plugins are untouched.
        assert_eq!(registry.is_enabled("git"), Some(true));

        // Toggling back restores the saved preference.
        assert!(registry.enable("lsp"));
        assert_eq!(registry.is_enabled("lsp"), Some(true));
        assert!(!registry.enable("unknown"));
        assert!(!registry.disable("unknown"));
    }

    #[test]
    fn enable_disable_round_trip_persists_through_in_memory_store() {
        let store = InMemoryStore::new();
        {
            let mut registry = PluginRegistry::with_builtins_and_store(store.clone());
            assert!(registry.disable("lsp"));
            assert_eq!(store.snapshot().get("lsp"), Some(&false));
        }

        let mut reloaded = PluginRegistry::with_builtins_and_store(store.clone());
        assert_eq!(reloaded.is_enabled("lsp"), Some(false));
        assert_eq!(reloaded.is_enabled("git"), Some(true));

        assert!(reloaded.enable("lsp"));
        let second_reload = PluginRegistry::with_builtins_and_store(store);
        assert_eq!(second_reload.is_enabled("lsp"), Some(true));
    }

    #[test]
    fn default_enabled_false_is_respected_but_saved_preference_wins() {
        let store = InMemoryStore::new();
        let mut registry = PluginRegistry::with_store(store.clone());
        registry.register_descriptor(
            PluginDescriptor::new("roslyn", "Roslyn")
                .with_languages(["csharp"])
                .with_default_enabled(false),
        );
        assert_eq!(registry.is_enabled("roslyn"), Some(false));
        assert!(registry.enable("roslyn"));

        let mut reloaded = PluginRegistry::with_store(store);
        reloaded.register_descriptor(
            PluginDescriptor::new("roslyn", "Roslyn")
                .with_languages(["csharp"])
                .with_default_enabled(false),
        );
        assert_eq!(reloaded.is_enabled("roslyn"), Some(true));
    }

    #[test]
    fn preferences_survive_file_store_reload() {
        let dir = temp_dir("persist");
        let path = dir.join("nested").join("plugins.json");
        assert!(!dir.exists(), "file store must create files lazily");

        {
            let mut registry =
                PluginRegistry::with_builtins_and_store(FileStore::new(path.clone()));
            assert!(registry.disable("lsp"));
            assert!(path.exists());
        }

        let mut reloaded = PluginRegistry::with_builtins_and_store(FileStore::new(path.clone()));
        assert_eq!(reloaded.is_enabled("lsp"), Some(false));
        assert_eq!(reloaded.is_enabled("git"), Some(true));

        assert!(reloaded.enable("lsp"));
        let final_reload = PluginRegistry::with_builtins_and_store(FileStore::new(path));
        assert_eq!(final_reload.is_enabled("lsp"), Some(true));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn corrupt_or_missing_file_falls_back_to_defaults() {
        let dir = temp_dir("corrupt");
        std::fs::create_dir_all(&dir).expect("create temp dir");
        let path = dir.join("plugins.json");
        std::fs::write(&path, "{ definitely not json").expect("write corrupt file");

        let mut registry = PluginRegistry::with_builtins_and_store(FileStore::new(path));
        assert_eq!(registry.is_enabled("git"), Some(true));
        assert_eq!(registry.is_enabled("lsp"), Some(true));
        // Toggling still works even though the previous file was corrupt.
        assert!(registry.disable("lsp"));
        assert_eq!(registry.is_enabled("lsp"), Some(false));

        let missing = dir.join("missing").join("plugins.json");
        let missing_registry = PluginRegistry::with_store(FileStore::new(missing));
        assert!(missing_registry.preferences().is_empty());

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn json_round_trips_preferences_and_escapes_keys() {
        let mut preferences = Preferences::new();
        preferences.insert("git".to_owned(), true);
        preferences.insert("lsp".to_owned(), false);
        preferences.insert("weird\"key".to_owned(), true);
        let encoded = encode_preferences(&preferences);
        assert_eq!(decode_preferences(&encoded), Some(preferences));
        assert_eq!(decode_preferences("[]"), None);
        assert_eq!(decode_preferences("{\"a\": 1}"), None);
        assert_eq!(decode_preferences("{\"a\": true} trailing"), None);
        assert_eq!(decode_preferences("{}"), Some(Preferences::new()));
    }

    #[test]
    fn unavailable_is_distinct_from_disabled() {
        let store = InMemoryStore::new();
        let mut registry = PluginRegistry::with_builtins_and_store(store.clone());

        // Disabled but available.
        assert!(registry.disable("lsp"));
        let lsp = registry.descriptor("lsp").expect("lsp");
        assert!(!lsp.is_enabled());
        assert!(lsp.is_available());
        assert!(!lsp.is_active());

        // Enabled by preference, but unavailable in practice.
        assert!(registry.enable("lsp"));
        assert!(registry.mark_unavailable("lsp", "omnisharp is not installed"));
        let lsp = registry.descriptor("lsp").expect("lsp");
        assert!(lsp.is_enabled());
        assert!(!lsp.is_available());
        assert!(!lsp.is_active());
        assert_eq!(
            lsp.availability.unavailable_reason(),
            Some("omnisharp is not installed")
        );
        // The saved preference is still "enabled".
        assert_eq!(store.snapshot().get("lsp"), Some(&true));
        assert_eq!(registry.is_enabled("lsp"), Some(true));
        assert_eq!(registry.is_active("lsp"), Some(false));

        // Availability can be restored without touching the preference.
        assert!(registry.mark_available("lsp"));
        assert_eq!(registry.is_active("lsp"), Some(true));
        assert_eq!(registry.is_enabled("lsp"), Some(true));
    }

    #[test]
    fn default_path_points_to_per_user_mink_directory() {
        let path = FileStore::default_path();
        assert_eq!(path.file_name(), Some(std::ffi::OsStr::new("plugins.json")));
        assert!(path.ends_with(Path::new(".mink").join("plugins.json")));
    }

    struct FailingStore;

    impl Store for FailingStore {
        fn load(&self) -> Preferences {
            Preferences::new()
        }

        fn save(&self, _preferences: &Preferences) -> Result<(), StoreError> {
            Err(StoreError::new("disk full"))
        }
    }

    #[test]
    fn save_errors_do_not_block_in_memory_toggles() {
        let mut registry = PluginRegistry::with_builtins_and_store(FailingStore);
        assert!(registry.disable("lsp"));
        assert_eq!(registry.is_enabled("lsp"), Some(false));
        assert!(registry.enable("lsp"));
        assert_eq!(registry.is_enabled("lsp"), Some(true));
    }
}
