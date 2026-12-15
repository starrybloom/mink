use mink_git::branch::is_valid_branch_name;

#[test]
fn accepts_regular_branch_names() {
    for name in ["main", "feature/git-domain", "release-1.0", "fix_123"] {
        assert!(is_valid_branch_name(name), "expected {name:?} to be valid");
    }
}

#[test]
fn rejects_names_git_forbids() {
    for name in [
        "",
        "@",
        "-leading-dash",
        "/leading-slash",
        "trailing/",
        "trailing.",
        "trailing.lock",
        "a..b",
        "a//b",
        "a@{b",
        "contains space",
        "bad~name",
        "bad^name",
        "bad:name",
        "bad?name",
        "bad*name",
        "bad[name",
        "bad\\name",
    ] {
        assert!(!is_valid_branch_name(name), "expected {name:?} to be rejected");
    }
}
