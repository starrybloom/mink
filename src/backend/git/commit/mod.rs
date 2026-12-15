/// Formats a compact one-line commit summary: 7-char oid + trimmed subject.
pub fn summarize(oid: &str, subject: &str) -> String {
    let short_oid: String = oid.chars().take(7).collect();
    let subject = subject.trim();
    match (short_oid.is_empty(), subject.is_empty()) {
        (true, true) => String::new(),
        (true, false) => subject.to_string(),
        (false, true) => short_oid,
        (false, false) => format!("{short_oid} {subject}"),
    }
}


pub fn greeting(name: &str) -> String {
    format!("hello, {0}", name)
}