use mink_plugins::plugin::PluginRegistry;
use mink_plugins::plugins_ffi::mink_plugins_builtin_count;

#[test]
fn registers_unique_non_empty_plugins() {
    let mut registry = PluginRegistry::new();
    assert!(registry.is_empty());
    assert!(registry.register("git", "Git"));
    assert!(!registry.register("git", "Duplicate"));
    assert!(!registry.register("", "Empty id"));
    assert_eq!(registry.len(), 1);
    assert!(registry.contains("git"));
    assert_eq!(registry.ids(), vec!["git"]);
}

#[test]
fn builtin_registry_exposes_ffi_count() {
    let builtins = PluginRegistry::with_builtins();
    assert!(!builtins.is_empty());
    assert_eq!(mink_plugins_builtin_count(), builtins.len() as u32);
}
