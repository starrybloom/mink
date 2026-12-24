//! Offline NuGet SemVer parsing and ordering (#104).

use std::cmp::Ordering;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct NugetVersion {
    pub major: u64,
    pub minor: u64,
    pub patch: u64,
    pub revision: u64,
    pub prerelease: Vec<String>,
}

impl Ord for NugetVersion {
    fn cmp(&self, other: &Self) -> Ordering {
        compare_parsed(self, other)
    }
}

impl PartialOrd for NugetVersion {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

pub fn parse_nuget_version(raw: &str) -> Option<NugetVersion> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }

    let (without_metadata, metadata) = match trimmed.split_once('+') {
        Some((version, metadata)) => (version, Some(metadata)),
        None => (trimmed, None),
    };
    if let Some(metadata) = metadata {
        if !is_valid_identifier_list(metadata) {
            return None;
        }
    }

    let (numeric_core, prerelease_raw) = match without_metadata.split_once('-') {
        Some((core, prerelease)) => (core, Some(prerelease)),
        None => (without_metadata, None),
    };

    if numeric_core.is_empty() {
        return None;
    }
    let parts: Vec<&str> = numeric_core.split('.').collect();
    if parts.is_empty() || parts.len() > 4 {
        return None;
    }
    let mut numbers = [0u64; 4];
    for (index, part) in parts.iter().enumerate() {
        if part.is_empty() || !part.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        numbers[index] = part.parse::<u64>().ok()?;
    }

    let prerelease = match prerelease_raw {
        Some(prerelease) => {
            if prerelease.is_empty() || !is_valid_identifier_list(prerelease) {
                return None;
            }
            prerelease.split('.').map(str::to_string).collect()
        }
        None => Vec::new(),
    };

    Some(NugetVersion {
        major: numbers[0],
        minor: numbers[1],
        patch: numbers[2],
        revision: numbers[3],
        prerelease,
    })
}

fn is_valid_identifier_list(raw: &str) -> bool {
    if raw.is_empty() {
        return false;
    }
    raw.split('.').all(|segment| {
        !segment.is_empty()
            && segment
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-')
    })
}

pub fn compare_nuget_versions(a: &str, b: &str) -> Option<Ordering> {
    let left = parse_nuget_version(a)?;
    let right = parse_nuget_version(b)?;
    Some(compare_parsed(&left, &right))
}

fn compare_parsed(left: &NugetVersion, right: &NugetVersion) -> Ordering {
    left.major
        .cmp(&right.major)
        .then_with(|| left.minor.cmp(&right.minor))
        .then_with(|| left.patch.cmp(&right.patch))
        .then_with(|| left.revision.cmp(&right.revision))
        .then_with(|| compare_prerelease(&left.prerelease, &right.prerelease))
}

fn compare_prerelease(left: &[String], right: &[String]) -> Ordering {
    match (left.is_empty(), right.is_empty()) {
        (true, true) => return Ordering::Equal,
        (true, false) => return Ordering::Greater,
        (false, true) => return Ordering::Less,
        (false, false) => {}
    }

    for (left_segment, right_segment) in left.iter().zip(right.iter()) {
        let left_numeric = is_numeric_segment(left_segment);
        let right_numeric = is_numeric_segment(right_segment);
        let ordering = match (left_numeric, right_numeric) {
            (true, true) => compare_numeric_segments(left_segment, right_segment),
            (true, false) => Ordering::Less,
            (false, true) => Ordering::Greater,
            (false, false) => compare_ascii_case_insensitive(left_segment, right_segment),
        };
        if ordering != Ordering::Equal {
            return ordering;
        }
    }

    left.len().cmp(&right.len())
}

fn is_numeric_segment(segment: &str) -> bool {
    !segment.is_empty() && segment.bytes().all(|b| b.is_ascii_digit())
}

fn compare_numeric_segments(left: &str, right: &str) -> Ordering {
    let left = left.trim_start_matches('0');
    let right = right.trim_start_matches('0');
    left.len().cmp(&right.len()).then_with(|| left.cmp(right))
}

fn compare_ascii_case_insensitive(left: &str, right: &str) -> Ordering {
    left.bytes()
        .map(|b| b.to_ascii_lowercase())
        .cmp(right.bytes().map(|b| b.to_ascii_lowercase()))
}

pub fn is_prerelease(raw: &str) -> bool {
    parse_nuget_version(raw).is_some_and(|version| !version.prerelease.is_empty())
}

#[uniffi::export]
pub fn nuget_compare_versions(lhs: String, rhs: String) -> Option<i32> {
    compare_nuget_versions(&lhs, &rhs).map(|ordering| match ordering {
        Ordering::Less => -1,
        Ordering::Equal => 0,
        Ordering::Greater => 1,
    })
}
