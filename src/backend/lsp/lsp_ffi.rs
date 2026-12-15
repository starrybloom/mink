use std::os::raw::c_char;

use mink_runtime::ffi_util::{c_string_from_str, str_from_c};

use crate::server_spec;

/// Returns the language server command for `language`, or null when the
/// language is unsupported or the pointer is null / invalid UTF-8.
///
/// The caller must free the result with `mink_string_free`.
///
/// # Safety
/// `language` must be null or point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mink_lsp_server_command(language: *const c_char) -> *mut c_char {
    let Some(language) = (unsafe { str_from_c(language) }) else {
        return std::ptr::null_mut();
    };
    match server_spec(language) {
        Some(spec) => c_string_from_str(spec.command),
        None => std::ptr::null_mut(),
    }
}
