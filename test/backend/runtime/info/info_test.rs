use mink_runtime::info::{VERSION, runtime_info};

#[test]
fn runtime_info_reports_ready_status_and_version() {
    let info = runtime_info();
    assert!(info.contains("\"status\":\"ready\""));
    assert!(info.contains(VERSION));
}
