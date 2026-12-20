import MinkFeatures

/// Compatibility aliases for the shared language plugin settings now owned by
/// `MinkFeatures` so the shell, workbench and background loaders use one store
/// (`#60`).
public typealias LanguagePluginID = MinkFeatures.LanguagePluginID
public typealias LanguagePluginAvailability = MinkFeatures.LanguagePluginAvailability
public typealias LanguagePluginPreferencesStore = MinkFeatures.LanguagePluginPreferencesStore
public typealias LanguagePluginState = MinkFeatures.LanguagePluginState
