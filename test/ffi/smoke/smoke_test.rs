use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::ptr;

use mink_backend::{
    mink_git_branch_is_valid, mink_git_commit_summary, mink_lsp_server_command,
    mink_plugins_builtin_count, mink_runtime_init, mink_string_free,
};

fn read_and_free(ptr: *mut c_char) -> String {
    assert!(!ptr.is_null(), "expected a non-null C string");
    let value = unsafe { CStr::from_ptr(ptr) }
        .to_str()
        .expect("backend strings are UTF-8")
        .to_owned();
    unsafe { mink_string_free(ptr) };
    value
}

fn c_string(value: &str) -> CString {
    CString::new(value).expect("test input has no interior NUL")
}

#[test]
fn c_abi_smoke_covers_every_domain() {
    let runtime = read_and_free(mink_runtime_init());
    assert!(runtime.contains("\"status\":\"ready\""));

    let main = c_string("main");
    let bad = c_string("bad branch");
    assert_eq!(unsafe { mink_git_branch_is_valid(main.as_ptr()) }, 1);
    assert_eq!(unsafe { mink_git_branch_is_valid(bad.as_ptr()) }, 0);
    assert_eq!(unsafe { mink_git_branch_is_valid(ptr::null()) }, 0);

    let oid = c_string("abc1234def");
    let subject = c_string("  Initial commit ");
    let summary = unsafe { mink_git_commit_summary(oid.as_ptr(), subject.as_ptr()) };
    assert_eq!(read_and_free(summary), "abc1234 Initial commit");
    assert!(unsafe { mink_git_commit_summary(ptr::null(), subject.as_ptr()) }.is_null());

    let language = c_string("typescript");
    let command = unsafe { mink_lsp_server_command(language.as_ptr()) };
    assert_eq!(read_and_free(command), "typescript-language-server");
    let unknown = c_string("cobol");
    assert!(unsafe { mink_lsp_server_command(unknown.as_ptr()) }.is_null());

    assert_eq!(mink_plugins_builtin_count(), 2);
}

#[test]
fn freeing_null_is_a_noop() {
    unsafe { mink_string_free(ptr::null_mut()) };
}
