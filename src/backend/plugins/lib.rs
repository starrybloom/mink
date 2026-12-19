//! Plugins domain package: plugin descriptors and registry.

uniffi::setup_scaffolding!();

pub mod plugin;
pub mod provider;

/// Returns the number of plugins bundled with the runtime.
#[uniffi::export]
pub fn builtin_plugin_count() -> u32 {
    plugin::PluginRegistry::with_builtins().len() as u32
}

/// Resolve a built-in using the desktop's saved preference, if present.
#[uniffi::export]
pub fn builtin_provider(language: String, enabled: Option<bool>, trusted: bool) -> Option<String> {
    let mut plugins = plugin::builtin_descriptors();
    if let Some(enabled) = enabled {
        for plugin in plugins
            .iter_mut()
            .filter(|p| p.supports_language(&language))
        {
            plugin.enabled = enabled;
        }
    }
    provider::resolve_provider(&language, &plugins, trusted, None)
        .provider_id()
        .map(str::to_owned)
}
