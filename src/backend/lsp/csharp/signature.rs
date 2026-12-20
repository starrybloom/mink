//! Roslyn selects the innermost call and its active argument.
use super::requests::{byte_to_utf16, utf16_to_byte};
use serde_json::Value;

#[derive(Debug, uniffi::Record)]
pub struct CallSignature {
    pub before: String,
    pub parameter: String,
    pub after: String,
}

#[derive(Debug, uniffi::Record)]
pub struct SignatureHelp {
    pub signatures: Vec<CallSignature>,
    pub selected: u32,
}

fn span(label: &str, parameter: &Value) -> Option<(usize, usize)> {
    if let Some(name) = parameter.as_str() {
        let start = label.find('(')? + 1;
        let offset = start + label[start..].find(name)?;
        return Some((offset, offset + name.len()));
    }
    let offset = |value: &Value| {
        let units = usize::try_from(value.as_u64()?).ok()?;
        let byte = utf16_to_byte(label, units);
        (byte_to_utf16(label, byte) == units).then_some(byte)
    };
    let start = offset(parameter.get(0)?)?;
    let end = offset(parameter.get(1)?)?;
    (start <= end).then_some((start, end))
}

pub fn parse_signature_help(value: &Value) -> Option<SignatureHelp> {
    let mut signatures = Vec::new();
    let mut selected = 0;
    for (index, item) in value["signatures"].as_array()?.iter().enumerate() {
        let Some(label) = item["label"].as_str().filter(|s| !s.is_empty()) else {
            continue;
        };
        if value["activeSignature"].as_u64() == Some(index as u64) {
            selected = signatures.len() as u32;
        }
        let active = item["activeParameter"]
            .as_u64()
            .or_else(|| value["activeParameter"].as_u64())
            .unwrap_or(0);
        let (start, end) = span(label, &item["parameters"][active as usize]["label"])
            .unwrap_or((label.len(), label.len()));
        signatures.push(CallSignature {
            before: label[..start].into(),
            parameter: label[start..end].into(),
            after: label[end..].into(),
        });
    }
    (!signatures.is_empty()).then_some(SignatureHelp {
        signatures,
        selected,
    })
}
