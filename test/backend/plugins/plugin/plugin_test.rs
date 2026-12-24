use mink_plugins::plugin::{
    FileStore, InMemoryStore, PluginAvailability, PluginDescriptor, PluginRegistry, Preferences,
    Store, StoreError, decode_preferences, encode_preferences, normalize_language_id,
};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicUsize, Ordering};

static NEXT_TEMP_ID: AtomicUsize = AtomicUsize::new(0);

fn temp_dir(label: &str) -> PathBuf {
    let id = NEXT_TEMP_ID.fetch_add(1, Ordering::Relaxed);
    std::env::temp_dir().join(format!("mink-plugins-{label}-{}-{id}", std::process::id()))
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
    assert_eq!(
        unavailable.availability.unavailable_reason(),
        Some("dotnet not found")
    );
}

#[test]
fn builtin_language_plugins_are_enabled_by_default() {
    let registry = PluginRegistry::with_builtins_and_store(InMemoryStore::new());
    assert_eq!(registry.len(), 4);
    assert!(!registry.contains("git"));
    assert!(!registry.contains("lsp"));

    for id in ["csharp", "razor", "markdown"] {
        let plugin = registry
            .descriptor(id)
            .unwrap_or_else(|| panic!("{id} descriptor"));
        assert!(plugin.supports_language(id), "{id} supports its language");
        assert!(plugin.default_enabled, "{id} enabled by default");
        assert!(plugin.is_enabled(), "{id} enabled");
    }

    // TypeScript ships but is opt-in.
    let typescript = registry
        .descriptor("typescript")
        .expect("typescript descriptor");
    assert!(typescript.supports_language("typescript"));
    assert!(!typescript.default_enabled);
    assert!(!typescript.is_enabled());

    let csharp = registry.descriptor("csharp").expect("csharp descriptor");
    assert!(!csharp.supports_language("typescript"));
    let markdown = registry
        .descriptor("markdown")
        .expect("markdown descriptor");
    assert!(!markdown.supports_language("csharp"));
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

    assert_eq!(registry.is_enabled("csharp"), Some(true));
    assert_eq!(registry.is_enabled("markdown"), Some(true));

    assert!(registry.disable("markdown"));
    assert_eq!(registry.is_enabled("markdown"), Some(false));
    // Idempotent: still disabled and still succeeds.
    assert!(registry.disable("markdown"));
    assert_eq!(registry.is_enabled("markdown"), Some(false));
    // Other plugins are untouched.
    assert_eq!(registry.is_enabled("csharp"), Some(true));

    // Toggling back restores the saved preference.
    assert!(registry.enable("markdown"));
    assert_eq!(registry.is_enabled("markdown"), Some(true));
    assert!(!registry.enable("unknown"));
    assert!(!registry.disable("unknown"));
}

#[test]
fn enable_disable_round_trip_persists_through_in_memory_store() {
    let store = InMemoryStore::new();
    {
        let mut registry = PluginRegistry::with_builtins_and_store(store.clone());
        assert!(registry.disable("markdown"));
        assert_eq!(store.snapshot().get("markdown"), Some(&false));
    }

    let mut reloaded = PluginRegistry::with_builtins_and_store(store.clone());
    assert_eq!(reloaded.is_enabled("markdown"), Some(false));
    assert_eq!(reloaded.is_enabled("csharp"), Some(true));

    assert!(reloaded.enable("markdown"));
    let second_reload = PluginRegistry::with_builtins_and_store(store);
    assert_eq!(second_reload.is_enabled("markdown"), Some(true));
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
        let mut registry = PluginRegistry::with_builtins_and_store(FileStore::new(path.clone()));
        assert!(registry.disable("markdown"));
        assert!(path.exists());
    }

    let mut reloaded = PluginRegistry::with_builtins_and_store(FileStore::new(path.clone()));
    assert_eq!(reloaded.is_enabled("markdown"), Some(false));
    assert_eq!(reloaded.is_enabled("csharp"), Some(true));

    assert!(reloaded.enable("markdown"));
    let final_reload = PluginRegistry::with_builtins_and_store(FileStore::new(path));
    assert_eq!(final_reload.is_enabled("markdown"), Some(true));

    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn corrupt_or_missing_file_falls_back_to_defaults() {
    let dir = temp_dir("corrupt");
    std::fs::create_dir_all(&dir).expect("create temp dir");
    let path = dir.join("plugins.json");
    std::fs::write(&path, "{ definitely not json").expect("write corrupt file");

    let mut registry = PluginRegistry::with_builtins_and_store(FileStore::new(path));
    assert_eq!(registry.is_enabled("csharp"), Some(true));
    assert_eq!(registry.is_enabled("markdown"), Some(true));
    // Toggling still works even though the previous file was corrupt.
    assert!(registry.disable("markdown"));
    assert_eq!(registry.is_enabled("markdown"), Some(false));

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
    assert!(registry.disable("markdown"));
    let markdown = registry.descriptor("markdown").expect("markdown");
    assert!(!markdown.is_enabled());
    assert!(markdown.is_available());
    assert!(!markdown.is_active());

    // Enabled by preference, but unavailable in practice.
    assert!(registry.enable("markdown"));
    assert!(registry.mark_unavailable("markdown", "marksman is not installed"));
    let markdown = registry.descriptor("markdown").expect("markdown");
    assert!(markdown.is_enabled());
    assert!(!markdown.is_available());
    assert!(!markdown.is_active());
    assert_eq!(
        markdown.availability.unavailable_reason(),
        Some("marksman is not installed")
    );
    // The saved preference is still "enabled".
    assert_eq!(store.snapshot().get("markdown"), Some(&true));
    assert_eq!(registry.is_enabled("markdown"), Some(true));
    assert_eq!(registry.is_active("markdown"), Some(false));

    // Availability can be restored without touching the preference.
    assert!(registry.mark_available("markdown"));
    assert_eq!(registry.is_active("markdown"), Some(true));
    assert_eq!(registry.is_enabled("markdown"), Some(true));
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
    assert!(registry.disable("markdown"));
    assert_eq!(registry.is_enabled("markdown"), Some(false));
    assert!(registry.enable("markdown"));
    assert_eq!(registry.is_enabled("markdown"), Some(true));
}

#[test]
fn normalizes_milestone_15_companion_languages_and_aliases() {
    for (input, expected) in [
        ("csharp", "csharp"),
        ("C#", "csharp"),
        ("cs", "csharp"),
        ("typescript", "typescript"),
        ("ts", "typescript"),
        ("TSX", "tsx"),
        ("typescriptreact", "tsx"),
        ("javascript", "javascript"),
        ("js", "javascript"),
        ("mjs", "javascript"),
        ("jsx", "jsx"),
        ("javascriptreact", "jsx"),
        ("xml", "xml"),
        ("xaml", "xaml"),
        ("msbuild", "msbuild"),
        ("csproj", "msbuild"),
        ("razor", "razor"),
        ("cshtml", "razor"),
        ("json", "json"),
        ("jsonc", "jsonc"),
        ("yaml", "yaml"),
        ("yml", "yaml"),
        ("toml", "toml"),
        ("html", "html"),
        ("htm", "html"),
        ("css", "css"),
        ("scss", "scss"),
        ("less", "less"),
        ("markdown", "markdown"),
        ("md", "markdown"),
        ("mdx", "mdx"),
        ("sql", "sql"),
        ("graphql", "graphql"),
        ("gql", "graphql"),
        ("protobuf", "protobuf"),
        ("proto", "protobuf"),
        ("shell", "shell"),
        ("sh", "shell"),
        ("bash", "shell"),
        ("dockerfile", "dockerfile"),
        ("docker", "dockerfile"),
        ("patch", "patch"),
        ("diff", "patch"),
        ("plaintext", "plaintext"),
        ("plain-text", "plaintext"),
        ("txt", "plaintext"),
        ("  YAML  ", "yaml"),
        ("", ""),
    ] {
        assert_eq!(
            normalize_language_id(input),
            expected,
            "normalization of {input:?}"
        );
    }
}
