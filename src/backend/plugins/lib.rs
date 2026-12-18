//! Plugins domain package: plugin descriptors and registry.

uniffi::setup_scaffolding!();

pub mod plugin;
pub mod provider;

/// Returns the number of plugins bundled with the runtime.
#[uniffi::export]
pub fn builtin_plugin_count() -> u32 {
    plugin::PluginRegistry::with_builtins().len() as u32
}
