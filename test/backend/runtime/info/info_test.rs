use mink_runtime::info::{VERSION, runtime_info};
use mink_runtime::runtime_ffi::mink_runtime_init;

#[test]
fn runtime_info_reports_ready_status_and_version() {
    let info = runtime_info();
    assert!(info.contains("\"status\":\"ready\""));
    assert!(info.contains(VERSION));
}

#[test]
fn runtime_ffi_returns_allocated_json_string() {
    let ptr = mink_runtime_init();
    assert!(!ptr.is_null());
    let value = unsafe { std::ffi::CStr::from_ptr(ptr) }
        .to_str()
        .expect("runtime info is valid UTF-8")
        .to_owned();
    unsafe { mink_runtime::runtime_ffi::mink_string_free(ptr) };
    assert!(value.contains("\"name\":\"mink-runtime\""));
}
