//! Runtime domain: process bootstrap and version metadata.

uniffi::setup_scaffolding!();

pub mod info;

/// Returns runtime metadata as a JSON string.
#[uniffi::export]
pub fn runtime_init() -> String {
    info::runtime_info()
}
