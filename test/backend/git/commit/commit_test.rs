use mink_git::commit::summarize;

#[test]
fn formats_short_oid_and_trimmed_subject() {
    assert_eq!(
        summarize("abc1234def5678", "  Fix the build  "),
        "abc1234 Fix the build"
    );
}

#[test]
fn handles_missing_oid_or_subject() {
    assert_eq!(summarize("", "Only subject"), "Only subject");
    assert_eq!(summarize("abc1234", "   "), "abc1234");
    assert_eq!(summarize("", ""), "");
}
