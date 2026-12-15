use std::os::raw::c_char;

use crate::ffi_util::{c_string_from_str, free_c_string};
use crate::info::runtime_info;

/// Returns runtime metadata as a JSON string.
///
/// The caller owns the returned string and must free it with
/// `mink_string_free`.
#[unsafe(no_mangle)]
pub extern "C" fn mink_runtime_init() -> *mut c_char {
    c_string_from_str(&runtime_info())
}

/// Frees any string returned by the `mink_*` C API. Null is a no-op.
///
/// # Safety
/// `ptr` must be null or a pointer returned by this library that has not
/// already been freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mink_string_free(ptr: *mut c_char) {
    unsafe { free_c_string(ptr) };
}
