import MinkFeatures

/// Compatibility alias for the shared tokenizer now owned by `MinkFeatures`
/// so the shell and the native editor use one implementation (`#47`, `#48`).
public typealias SourceSyntaxTokenizer = MinkFeatures.SourceSyntaxTokenizer
