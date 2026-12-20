//! C# identifier validation for rename targets.

use super::error::RenameError;

const RESERVED_KEYWORDS: [&str; 77] = [
    "abstract",
    "as",
    "base",
    "bool",
    "break",
    "byte",
    "case",
    "catch",
    "char",
    "checked",
    "class",
    "const",
    "continue",
    "decimal",
    "default",
    "delegate",
    "do",
    "double",
    "else",
    "enum",
    "event",
    "explicit",
    "extern",
    "false",
    "finally",
    "fixed",
    "float",
    "for",
    "foreach",
    "goto",
    "if",
    "implicit",
    "in",
    "int",
    "interface",
    "internal",
    "is",
    "lock",
    "long",
    "namespace",
    "new",
    "null",
    "object",
    "operator",
    "out",
    "override",
    "params",
    "private",
    "protected",
    "public",
    "readonly",
    "ref",
    "return",
    "sbyte",
    "sealed",
    "short",
    "sizeof",
    "stackalloc",
    "static",
    "string",
    "struct",
    "switch",
    "this",
    "throw",
    "true",
    "try",
    "typeof",
    "uint",
    "ulong",
    "unchecked",
    "unsafe",
    "ushort",
    "using",
    "virtual",
    "void",
    "volatile",
    "while",
];

fn is_identifier_start(ch: char) -> bool {
    ch == '_' || ch.is_alphabetic()
}

fn is_identifier_part(ch: char) -> bool {
    ch == '_' || ch.is_alphanumeric()
}

fn invalid(name: &str, reason: impl Into<String>) -> RenameError {
    RenameError::InvalidIdentifier {
        name: name.to_string(),
        reason: reason.into(),
    }
}

/// Validate a rename target as a C# identifier. Invalid characters and
/// reserved keywords are rejected with typed errors before any request or
/// application can proceed. A leading `@` denotes a verbatim identifier.
pub fn validate_new_name(name: &str) -> Result<(), RenameError> {
    if name.is_empty() {
        return Err(invalid(name, "name must not be empty"));
    }
    let (verbatim, identifier) = match name.strip_prefix('@') {
        Some(rest) => (true, rest),
        None => (false, name),
    };
    if identifier.is_empty() {
        return Err(invalid(name, "verbatim identifier is missing a name"));
    }
    let mut chars = identifier.chars();
    let first = chars.next().expect("identifier is non-empty");
    if !is_identifier_start(first) {
        return Err(invalid(
            name,
            format!("identifier must start with a letter or '_', found '{first}'"),
        ));
    }
    for ch in chars {
        if !is_identifier_part(ch) {
            return Err(invalid(
                name,
                format!("invalid character '{ch}' in identifier"),
            ));
        }
    }
    if !verbatim && RESERVED_KEYWORDS.contains(&identifier) {
        return Err(RenameError::ReservedKeyword {
            name: identifier.to_string(),
        });
    }
    Ok(())
}
