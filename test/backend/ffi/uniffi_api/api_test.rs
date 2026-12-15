use mink_git::{git_branch_is_valid, git_commit_summary};
use mink_lsp::lsp_server_command;
use mink_plugins::builtin_plugin_count;
use mink_runtime::runtime_init;

#[test]
fn uni_ffi_api_covers_every_domain() {
    assert!(runtime_init().contains("\"status\":\"ready\""));

    assert!(git_branch_is_valid("main".to_string()));
    assert!(!git_branch_is_valid("bad branch".to_string()));

    assert_eq!(
        git_commit_summary("abc1234def".to_string(), "  Initial commit ".to_string()),
        "abc1234 Initial commit"
    );

    assert_eq!(
        lsp_server_command("typescript".to_string()).as_deref(),
        Some("typescript-language-server")
    );
    assert_eq!(lsp_server_command("cobol".to_string()), None);

    assert_eq!(builtin_plugin_count(), 2);
}
