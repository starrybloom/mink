use mink_plugins::plugin::PluginRegistry;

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
fn builtin_registry_is_populated() {
    let builtins = PluginRegistry::with_builtins();
    assert_eq!(builtins.len(), 4);
    for id in ["csharp", "razor", "markdown", "typescript"] {
        assert!(builtins.contains(id));
    }
    assert!(!builtins.contains("git"));
    assert!(!builtins.contains("lsp"));
}
