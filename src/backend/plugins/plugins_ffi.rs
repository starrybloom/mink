use crate::plugin::PluginRegistry;

/// Returns the number of plugins bundled with the runtime.
#[unsafe(no_mangle)]
pub extern "C" fn mink_plugins_builtin_count() -> u32 {
    PluginRegistry::with_builtins().len() as u32
}
