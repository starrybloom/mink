use std::os::raw::c_char;

use mink_runtime::ffi_util::{c_string_from_str, str_from_c};

use crate::branch::is_valid_branch_name;
use crate::commit::summarize;

/// Returns 1 when the C string is a valid git branch name, otherwise 0
/// (including null or invalid UTF-8 pointers).
///
/// # Safety
/// `name` must be null or point to a valid NUL-terminated C string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mink_git_branch_is_valid(name: *const c_char) -> i32 {
    let Some(name) = (unsafe { str_from_c(name) }) else {
        return 0;
    };
    i32::from(is_valid_branch_name(name))
}

/// Returns `<short-oid> <subject>` as a newly allocated string, or null when
/// either argument is null or invalid UTF-8.
///
/// The caller must free the result with `mink_string_free`.
///
/// # Safety
/// `oid` and `subject` must each be null or point to a valid NUL-terminated C
/// string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn mink_git_commit_summary(
    oid: *const c_char,
    subject: *const c_char,
) -> *mut c_char {
    let (Some(oid), Some(subject)) = (unsafe { str_from_c(oid) }, unsafe { str_from_c(subject) })
    else {
        return std::ptr::null_mut();
    };
    c_string_from_str(&summarize(oid, subject))
}
