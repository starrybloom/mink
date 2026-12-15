/// Returns the canonical stash ref for a zero-based stash index.
pub fn stash_ref(index: usize) -> String {
    format!("stash@{{{index}}}")
}

/// Parses a canonical stash ref (`stash@{n}`) back into its zero-based index.
pub fn parse_stash_ref(value: &str) -> Option<usize> {
    let inner = value.strip_prefix("stash@{")?.strip_suffix('}')?;
    inner.parse().ok()
}
