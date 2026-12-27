//! Account and workspace decisions shared by native browser hosts.
uniffi::setup_scaffolding!();
mod workspace;
pub use workspace::*;
mod browser;
pub use browser::*;
mod connector;
pub use connector::*;

mod layout;
mod split_tree;
pub use layout::{PaneCommand, SplitEdge};
mod chat_store;
pub use chat_store::*;
mod workspace_edit;
pub use workspace_edit::{RailDestination, WorkspaceEdit};
mod automation;
pub use automation::*;
