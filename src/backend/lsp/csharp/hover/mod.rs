//! C# hover (Quick Info): request parameters and response parsing.

mod params;
mod request;
mod types;

pub use params::hover_params;
pub use request::request_hover;
pub use types::{Hover, parse_hover};
