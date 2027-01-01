//! Visual Studio format specifiers (#826). netcoredbg rejects the suffixes and
//! ignores DAP `format.hex`, so Mink strips them and formats the values itself.

const SPECIFIERS: &str = ",nq ,h ,d ,raw ,ac";

/// Why Make Object ID is not offered: netcoredbg answers `createObjectId` with
/// "not implemented" and cannot evaluate `$1`.
pub const OBJECT_ID_UNSUPPORTED: &str = "Object IDs ($1, $2, ...) are not supported by the bundled debugger (netcoredbg), so Make Object ID and Delete Object ID are unavailable.";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Radix {
    Hex,
    Decimal,
}

/// Display options of one row and its expansion.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct ValueFormat {
    no_quotes: bool,
    radix: Option<Radix>,
    /// Show the object's own members instead of Mink's collection views.
    pub raw: bool,
}

impl ValueFormat {
    /// Splits `expression` into what the debugger evaluates and how to show it.
    /// `,ac` needs no option: every evaluation here is already a fresh one.
    pub fn parse(expression: &str) -> Result<(&str, Self), String> {
        let mut base = expression.trim();
        let mut format = Self::default();
        while let Some(comma) = last_top_level_comma(base) {
            let specifier = base[comma + 1..].trim();
            // A comma that is not followed by a bare word belongs to C#.
            if specifier.is_empty() || !specifier.bytes().all(|b| b.is_ascii_alphanumeric()) {
                break;
            }
            match specifier {
                "nq" => format.no_quotes = true,
                "h" => {
                    format.radix.get_or_insert(Radix::Hex);
                }
                "d" => {
                    format.radix.get_or_insert(Radix::Decimal);
                }
                "raw" => format.raw = true,
                "ac" => {}
                _ => {
                    return Err(format!(
                        "Unknown format specifier ',{specifier}'. Supported: {SPECIFIERS}."
                    ));
                }
            }
            base = base[..comma].trim_end();
        }
        if base.is_empty() {
            return Err("Enter an expression before the format specifier.".to_string());
        }
        if uses_object_id(base) {
            return Err(OBJECT_ID_UNSUPPORTED.to_string());
        }
        Ok((base, format))
    }

    /// The value as this format shows it; unchanged where it does not apply.
    pub fn apply(self, value: String, type_name: &str) -> String {
        if self.no_quotes
            && let Some(inner) = value.strip_prefix('"').and_then(|v| v.strip_suffix('"'))
        {
            return inner.to_string();
        }
        self.radix
            .and_then(|radix| reformat_integer(&value, type_name, radix))
            .unwrap_or(value)
    }
}

fn reformat_integer(value: &str, type_name: &str, radix: Radix) -> Option<String> {
    let (bits, signed) = match type_name.trim().trim_end_matches('?') {
        "sbyte" => (8, true),
        "byte" => (8, false),
        "short" => (16, true),
        "ushort" => (16, false),
        "int" => (32, true),
        "uint" => (32, false),
        "long" | "nint" => (64, true),
        "ulong" | "nuint" => (64, false),
        _ => return None,
    };
    let value = value.trim();
    let mask = u64::MAX >> (64 - bits);
    let pattern = match value.strip_prefix("0x") {
        Some(hex) => u64::from_str_radix(hex, 16).ok()?,
        None => value.parse::<i128>().ok()? as u64,
    } & mask;
    Some(match radix {
        Radix::Hex => format!("0x{pattern:0width$x}", width = bits / 4),
        Radix::Decimal if signed => {
            let shift = 64 - bits;
            (((pattern << shift) as i64) >> shift).to_string()
        }
        Radix::Decimal => pattern.to_string(),
    })
}

/// Byte offsets and characters of `code` that are outside C# string and
/// character literals.
fn code_chars(code: &str) -> impl Iterator<Item = (usize, char)> + '_ {
    let mut chars = code.char_indices().peekable();
    let mut previous = ' ';
    std::iter::from_fn(move || {
        loop {
            let (index, current) = chars.next()?;
            if current != '"' && current != '\'' {
                previous = current;
                return Some((index, current));
            }
            let verbatim = current == '"'
                && (previous == '@' || code[..index].ends_with("@$"));
            while let Some((_, inner)) = chars.next() {
                if inner == '\\' && !verbatim {
                    chars.next();
                } else if inner == current {
                    // A doubled quote stays inside a verbatim string.
                    if verbatim && chars.next_if(|(_, next)| *next == current).is_some() {
                        continue;
                    }
                    break;
                }
            }
            previous = current;
        }
    })
}

fn last_top_level_comma(code: &str) -> Option<usize> {
    let mut depth = 0i32;
    let mut comma = None;
    for (index, current) in code_chars(code) {
        match current {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth -= 1,
            ',' if depth == 0 => comma = Some(index),
            _ => {}
        }
    }
    comma
}

fn uses_object_id(code: &str) -> bool {
    let mut dollar = None;
    code_chars(code).any(|(index, current)| {
        let found = current.is_ascii_digit() && dollar == Some(index);
        dollar = (current == '$').then_some(index + 1);
        found
    })
}
