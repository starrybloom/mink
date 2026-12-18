use mink_plugins::plugin::{
    FileStore, InMemoryStore, PluginAvailability, PluginDescriptor, PluginRegistry, Preferences,
    Store, StoreError, decode_preferences, encode_preferences,
};
use std::path::{Path, PathBuf};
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
