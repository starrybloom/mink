//! Answers to Roslyn's `workspace/configuration` pull requests.
//!
//! Roslyn asks for `<language>|<group>.<option>` sections (for example
//! `csharp|background_analysis.dotnet_analyzer_diagnostics_scope`). Mink pins
//! only the settings that bound background work or that its features depend
//! on. Every other section returns `null` so Roslyn keeps its own default.

use serde_json::Value;

/// Value for one configuration section, or `null` for Roslyn's default.
pub fn workspace_configuration_value(section: &str) -> Value {
    let Some((language, option)) = section.split_once('|') else {
        return Value::Null;
    };
    let value = match (language, option) {
        // Analyze open files only; solution-wide analysis keeps every
        // compilation in the Roslyn process alive.
        (
            "csharp" | "visual_basic",
            "background_analysis.dotnet_analyzer_diagnostics_scope"
            | "background_analysis.dotnet_compiler_diagnostics_scope",
        ) => "openFiles",
        // Mink resolves C# reference counts through Roslyn's native CodeLens.
        ("csharp", "code_lens.dotnet_enable_references_code_lens") => "true",
        // Mink shows no test lenses and no Visual Basic lenses.
        ("csharp", "code_lens.dotnet_enable_tests_code_lens")
        | (
            "visual_basic",
            "code_lens.dotnet_enable_references_code_lens"
            | "code_lens.dotnet_enable_tests_code_lens",
        ) => "false",
        (
            "csharp" | "visual_basic",
            "completion.dotnet_show_completion_items_from_unimported_namespaces",
        ) => "true",
        _ => return Value::Null,
    };
    Value::String(value.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_language_prefixed_sections_are_pinned() {
        assert_eq!(
            workspace_configuration_value("background_analysis.dotnet_analyzer_diagnostics_scope"),
            Value::Null
        );
        assert_eq!(
            workspace_configuration_value(
                "razor|background_analysis.dotnet_analyzer_diagnostics_scope"
            ),
            Value::Null
        );
        assert_eq!(
            workspace_configuration_value("projects.dotnet_enable_automatic_restore"),
            Value::Null
        );
    }
}
