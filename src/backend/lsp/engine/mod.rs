//! Shared language-server engine (#815): backend trait, stdio bridge, tool
//! resolver and the generic UniFFI session.

mod backend;
mod in_process;
mod resolver;
mod session;
mod stdio;
pub(crate) mod typescript_policy;
mod typescript_routing;

pub use backend::LanguageBackend;
pub use in_process::{InProcessCssBackend, InProcessHtmlBackend};
pub use resolver::{ResolveEnv, ToolResolver};
pub use session::{LanguageServerSession, TypeScriptDocumentSession};
pub use stdio::{
    DEFAULT_STDIO_TIMEOUT, STATE_CLOSED, StdioLaunch, StdioLspBackend, source_name,
};
pub use typescript_policy::{TypeScriptLaunchPolicy, TypeScriptRevocation, TypeScriptSelection, TypeScriptToolSource};
pub use typescript_routing::{TypeScriptWorkspaceIdentity, TypeScriptRoutingAuthority, TypeScriptDocumentPermit, TypeScriptDocumentListener, type_script_routing_authority};
