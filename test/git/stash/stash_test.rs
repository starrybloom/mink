use mink_git::stash::{parse_stash_ref, stash_ref};

#[test]
fn formats_canonical_stash_refs() {
    assert_eq!(stash_ref(0), "stash@{0}");
    assert_eq!(stash_ref(12), "stash@{12}");
}

#[test]
fn parses_canonical_stash_refs_round_trip() {
    for index in [0, 1, 7, 42] {
        assert_eq!(parse_stash_ref(&stash_ref(index)), Some(index));
    }
}

#[test]
fn rejects_malformed_stash_refs() {
    for value in ["", "stash@0", "stash@{}", "stash@{abc}", "stash@{1}extra"] {
        assert_eq!(parse_stash_ref(value), None, "expected {value:?} to fail");
    }
}
