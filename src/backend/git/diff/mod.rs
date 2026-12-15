/// Line change counts parsed from a unified diff payload.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DiffStats {
    pub added: usize,
    pub removed: usize,
}

impl DiffStats {
    pub fn total(self) -> usize {
        self.added + self.removed
    }
}

/// Counts added and removed lines in a unified diff, ignoring file headers.
pub fn stats_from_unified_diff(diff: &str) -> DiffStats {
    let mut stats = DiffStats::default();
    for line in diff.lines() {
        if line.starts_with("+++") || line.starts_with("---") {
            continue;
        }
        if line.starts_with('+') {
            stats.added += 1;
        } else if line.starts_with('-') {
            stats.removed += 1;
        }
    }
    stats
}

/// Returns `true` when the diff describes a binary change.
pub fn is_binary_patch(diff: &str) -> bool {
    diff.contains("GIT binary patch") || diff.contains("Binary files ")
}
