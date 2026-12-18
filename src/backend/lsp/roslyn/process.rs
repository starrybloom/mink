//! Roslyn LSP process lifecycle: launch command resolution, stdio reader/writer
//! loops, initialize handshake, restart budget and crash recovery.
//!
//! TODO(milestone-11): spawn `Microsoft.CodeAnalysis.LanguageServer` over stdio,
//! run the transport loops, and bound restarts (#63).
