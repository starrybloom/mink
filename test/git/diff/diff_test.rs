use mink_git::diff::{DiffStats, is_binary_patch, stats_from_unified_diff};

#[test]
fn counts_added_and_removed_lines_ignoring_headers() {
    let diff = "\
--- a/src/main.rs
+++ b/src/main.rs
@@ -1,2 +1,3 @@
 fn main() {
-    old();
+    new();
+    extra();
 }
";
    let stats = stats_from_unified_diff(diff);
    assert_eq!(stats, DiffStats { added: 2, removed: 1 });
    assert_eq!(stats.total(), 3);
}

#[test]
fn detects_binary_patches() {
    assert!(is_binary_patch("Binary files a/logo.png and b/logo.png differ"));
    assert!(is_binary_patch("GIT binary patch\nliteral 12"));
    assert!(!is_binary_patch("--- a/a.txt\n+++ b/a.txt\n+hello"));
}
