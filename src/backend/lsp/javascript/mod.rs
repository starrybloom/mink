use crate::ServerSpec;

/// JavaScript, JSX and TSX reuse the TypeScript language server over stdio.
pub const SPEC: ServerSpec = crate::typescript::SPEC;
