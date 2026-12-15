//! Git domain package: branch, commit, diff, and stash features.

uniffi::setup_scaffolding!();

pub mod branch;
pub mod commit;
pub mod diff;
pub mod stash;

/// Returns `true` when `name` is a valid git branch name.
#[uniffi::export]
pub fn git_branch_is_valid(name: String) -> bool {
    branch::is_valid_branch_name(&name)
}

/// Returns a compact `<short-oid> <subject>` commit summary.
#[uniffi::export]
pub fn git_commit_summary(oid: String, subject: String) -> String {
    commit::summarize(&oid, &subject)
}

#[uniffi::export]
pub fn greeting(name: String) -> String {
    commit::greeting(&name)
}