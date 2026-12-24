// Tests for nuget::version (#104).
use std::cmp::Ordering;

use mink_runtime::nuget::version::{
    compare_nuget_versions, is_prerelease, nuget_compare_versions, parse_nuget_version,
};

#[test]
fn parses_one_to_four_numeric_segments_with_zero_padding() {
    let one = parse_nuget_version("1").expect("one segment");
    assert_eq!(
        (one.major, one.minor, one.patch, one.revision),
        (1, 0, 0, 0)
    );

    let two = parse_nuget_version("1.2").expect("two segments");
    assert_eq!(
        (two.major, two.minor, two.patch, two.revision),
        (1, 2, 0, 0)
    );

    let three = parse_nuget_version("1.2.3").expect("three segments");
    assert_eq!(
        (three.major, three.minor, three.patch, three.revision),
        (1, 2, 3, 0)
    );

    let four = parse_nuget_version("1.2.3.4").expect("four segments");
    assert_eq!(
        (four.major, four.minor, four.patch, four.revision),
        (1, 2, 3, 4)
    );

    assert_eq!(
        compare_nuget_versions("1.0", "1.0.0"),
        Some(Ordering::Equal)
    );
    assert_eq!(
        compare_nuget_versions("1.0.0", "1.0.0.0"),
        Some(Ordering::Equal)
    );
    assert_eq!(
        compare_nuget_versions("1.0.0.1", "1.0.0"),
        Some(Ordering::Greater)
    );
    assert_eq!(
        compare_nuget_versions("2.0", "1.9.9.9"),
        Some(Ordering::Greater)
    );
    assert_eq!(
        compare_nuget_versions("1.2.3", "1.2.4"),
        Some(Ordering::Less)
    );
}

#[test]
fn orders_prerelease_labels_using_nuget_semver_rules() {
    let ordered = [
        "1.0.0-alpha",
        "1.0.0-alpha.1",
        "1.0.0-alpha.beta",
        "1.0.0-beta",
        "1.0.0-beta.2",
        "1.0.0-beta.11",
        "1.0.0-rc.1",
        "1.0.0",
    ];
    for pair in ordered.windows(2) {
        assert_eq!(
            compare_nuget_versions(pair[0], pair[1]),
            Some(Ordering::Less),
            "{} should sort before {}",
            pair[0],
            pair[1]
        );
        assert_eq!(
            compare_nuget_versions(pair[1], pair[0]),
            Some(Ordering::Greater),
            "{} should sort after {}",
            pair[1],
            pair[0]
        );
    }

    // Stable beats prerelease for the same numeric tuple.
    assert_eq!(
        compare_nuget_versions("9.0.0", "9.0.0-rc.1"),
        Some(Ordering::Greater)
    );
    // Numeric identifiers compare numerically, not lexically.
    assert_eq!(
        compare_nuget_versions("4.3.0-beta.2", "4.3.0-beta.1"),
        Some(Ordering::Greater)
    );
    assert_eq!(
        compare_nuget_versions("1.0.0-beta.10", "1.0.0-beta.2"),
        Some(Ordering::Greater)
    );
    // Numeric identifiers sort before alphanumeric identifiers.
    assert_eq!(
        compare_nuget_versions("1.0.0-1", "1.0.0-alpha"),
        Some(Ordering::Less)
    );
    // Fewer labels sort before additional labels when the prefix matches.
    assert_eq!(
        compare_nuget_versions("1.0.0-alpha", "1.0.0-alpha.1"),
        Some(Ordering::Less)
    );
}

#[test]
fn compares_prerelease_labels_ascii_case_insensitively() {
    assert_eq!(
        compare_nuget_versions("1.0.0-Alpha", "1.0.0-alpha"),
        Some(Ordering::Equal)
    );
    assert_eq!(
        compare_nuget_versions("1.0.0-ALPHA", "1.0.0-beta"),
        Some(Ordering::Less)
    );
    assert_eq!(
        compare_nuget_versions("1.0.0-beta", "1.0.0-RC.1"),
        Some(Ordering::Less)
    );
    assert_eq!(
        compare_nuget_versions("1.0.0-RC.1", "1.0.0-rc.1"),
        Some(Ordering::Equal)
    );
}

#[test]
fn ignores_build_metadata_for_ordering_and_equality() {
    assert_eq!(
        compare_nuget_versions("1.0.0+abc", "1.0.0+def"),
        Some(Ordering::Equal)
    );
    assert_eq!(
        parse_nuget_version("1.0.0+abc"),
        parse_nuget_version("1.0.0+def")
    );
    assert_eq!(
        compare_nuget_versions("1.0.0-rc.1+build.5", "1.0.0-rc.1"),
        Some(Ordering::Equal)
    );
    assert_eq!(
        compare_nuget_versions("1.0.0-rc.1+meta", "1.0.0"),
        Some(Ordering::Less)
    );
}

#[test]
fn detects_prerelease_versions() {
    assert!(is_prerelease("1.0.0-alpha"));
    assert!(is_prerelease("1.0.0-beta.2+build"));
    assert!(is_prerelease("9.0.0-rc.1"));
    assert!(!is_prerelease("1.0.0"));
    assert!(!is_prerelease("1.0.0+build.5"));
    assert!(!is_prerelease("not-a-version"));
    assert!(!is_prerelease("1.0.0-"));
}

#[test]
fn rejects_invalid_version_strings() {
    for invalid in [
        "",
        "   ",
        "abc",
        "v1.0.0",
        "1.2.3.4.5",
        "1..0",
        "1.0.",
        ".1.0",
        "1.-2",
        "1.2.x",
        "1.0.0-",
        "1.0.0-alpha..1",
        "1.0.0-alpha.",
        "1.0.0+",
        "1.0.0-alpha beta",
        "1.2.3.4.5-beta",
    ] {
        assert!(
            parse_nuget_version(invalid).is_none(),
            "{invalid:?} should be invalid"
        );
        assert_eq!(
            compare_nuget_versions(invalid, "1.0.0"),
            None,
            "comparison with invalid {invalid:?} should be None"
        );
        assert!(!is_prerelease(invalid));
    }
}

#[test]
fn uniffi_compare_versions_returns_expected_tristate() {
    assert_eq!(
        nuget_compare_versions("4.3.0-rc.1".to_string(), "4.2.0".to_string()),
        Some(1)
    );
    assert_eq!(
        nuget_compare_versions("4.2.0".to_string(), "4.2.0.0".to_string()),
        Some(0)
    );
    assert_eq!(
        nuget_compare_versions("1.0.0-alpha".to_string(), "1.0.0".to_string()),
        Some(-1)
    );
    assert_eq!(
        nuget_compare_versions("nope".to_string(), "1.0.0".to_string()),
        None
    );
}
