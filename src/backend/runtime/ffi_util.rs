use std::ffi::{CStr, CString};
use std::os::raw::c_char;

/// Allocates a NUL-terminated UTF-8 string for a C caller.
///
/// The caller owns the returned pointer and must release it with
/// `mink_string_free`. Returns null if `value` contains an interior NUL byte.
pub fn c_string_from_str(value: &str) -> *mut c_char {
    match CString::new(value) {
        Ok(c_string) => c_string.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Borrows a C string as `&str`, returning `None` for null or invalid UTF-8.
///
/// # Safety
/// `ptr` must be null or point to a valid NUL-terminated C string that stays
/// alive for the returned lifetime.
pub unsafe fn str_from_c<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    let value = unsafe { CStr::from_ptr(ptr) };
    value.to_str().ok()
}

/// Releases a string previously returned by an FFI function.
///
/// # Safety
/// `ptr` must be null or a pointer returned by [`c_string_from_str`] that has
/// not already been freed.
pub unsafe fn free_c_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(unsafe { CString::from_raw(ptr) });
    }
}
