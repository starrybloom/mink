//! Plugins domain package: plugin descriptors and registry.

uniffi::setup_scaffolding!();

pub mod companion;
pub mod plugin;
pub mod provider;

pub use companion::{
    CompanionCapability, CompanionProviderState, CompanionProviderStatus,
    is_in_process_provider, resolve_companion_provider,
};
pub use plugin::normalize_language_id;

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

/// Resolves the provider status for a companion or local-only language (#90).
#[uniffi::export]
pub fn companion_provider_status(
    language: String,
    enabled: bool,
    trusted: bool,
    binary_available: bool,
) -> CompanionProviderStatus {
    companion::resolve_companion_provider(&language, enabled, trusted, binary_available)
}

/// Lists the capabilities attached to the resolved companion provider status.
#[uniffi::export]
pub fn companion_capabilities(
    language: String,
    enabled: bool,
    trusted: bool,
    binary_available: bool,
) -> Vec<CompanionCapability> {
    companion::resolve_companion_provider(&language, enabled, trusted, binary_available)
        .capabilities()
}

/// Checks whether a companion language server binary exists on `PATH` without
/// spawning it. Passive, C# and unknown languages return `false`; built-in
/// in-process providers and SQL (either binary) are handled accordingly.
#[uniffi::export]
pub fn companion_binary_available(language: String) -> bool {
    companion::binary_available_on_path(&language)
}

/// Bundled-first companion binary probe: `<tools_dir>/<tool>/<bin>`,
/// `<tools_dir>/<bin>`, `~/.mink/tools/<tool>/<bin>`, then `PATH`. Never
/// spawns a process.
#[uniffi::export]
pub fn companion_binary_available_in(language: String, tools_dir: Option<String>) -> bool {
    let tools = tools_dir
        .as_deref()
        .map(std::path::Path::new)
        .filter(|path| !path.as_os_str().is_empty());
    companion::binary_available_in_tools(&language, tools)
}
