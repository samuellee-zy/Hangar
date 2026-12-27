//! Pane transitions shared by the native window, menus and local automation.
use super::workspace::{invalid, Pane, Result};
use crate::split_tree::{Axis, SplitTree};
use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use uuid::Uuid;

#[derive(Clone, PartialEq, Serialize, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct Layout {
    pub panes: Vec<Pane>,
    pub focused_pane_id: Option<String>,
    pub shape: Option<String>,
    pub weights: Vec<f64>,
    pub row_weights: Vec<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub split_tree: Option<SplitTree>,
}

#[derive(Clone, Default)]
pub(crate) struct LayoutSession {
    pub maximised: bool,
    closed: Vec<Closed>,
}

#[derive(Clone)]
enum Closed {
    Pane {
        index: usize,
        before: Layout,
    },
    Group {
        before: Layout,
        after: Layout,
        maximised: bool,
    },
}

impl LayoutSession {
    fn push(&mut self, entry: Closed) {
        self.closed.push(entry);
        if self.closed.len() > 10 {
            self.closed.remove(0);
        }
    }

    pub fn can_restore_layout(&self) -> bool {
        matches!(self.closed.last(), Some(Closed::Group { .. }))
    }

    pub fn reconcile(&mut self, current: &Layout, members: &HashSet<&str>) {
        let Some(Closed::Group { before, after, .. }) = self.closed.last() else {
            return;
        };
        if current == after
            && before
                .panes
                .iter()
                .all(|p| members.contains(p.service_id.as_str()))
        {
            return;
        }
        // Once edited, even returning to the same arrangement must not resurrect the group.
        let Some(Closed::Group { before, after, .. }) = self.closed.pop() else {
            return;
        };
        for (i, pane) in before.panes.iter().enumerate().rev() {
            if pane.id != after.panes[0].id && members.contains(pane.service_id.as_str()) {
                self.push(Closed::Pane {
                    index: i,
                    before: before.clone(),
                });
            }
        }
    }
}

#[derive(uniffi::Enum)]
pub enum SplitEdge {
    Left,
    Right,
    Top,
    Bottom,
}

#[derive(uniffi::Enum)]
pub enum PaneCommand {
    Open {
        service: String,
        beside: Option<String>,
        before: bool,
    },
    Split {
        pane: String,
        service: String,
        edge: SplitEdge,
    },
    ResizeSplit {
        path: String,
        ratio: f64,
    },
    Replace {
        pane: String,
        service: String,
    },
    Focus {
        pane: String,
    },
    Cycle {
        delta: i32,
    },
    Close {
        pane: String,
    },
    KeepOnly {
        pane: String,
    },
    Reopen,
    Move {
        pane: String,
        to_index: u32,
    },
    Maximise,
    MaximisePane {
        pane: String,
    },
    ToggleShape,
    Resize {
        rows: bool,
        weights: Vec<f64>,
    },
    ResetSizes,
}

impl Layout {
    pub fn prune_tree(&mut self) {
        self.split_tree = self
            .split_tree
            .take()
            .and_then(|tree| tree.retain(&|id| self.panes.iter().any(|p| p.id == id)));
    }
    pub fn validate_tree(&self) -> Result<()> {
        if let Some(tree) = &self.split_tree {
            let mut actual = Vec::new();
            tree.leaves(&mut actual);
            let mut expected: Vec<_> = self.panes.iter().map(|p| p.id.clone()).collect();
            actual.sort();
            expected.sort();
            if actual != expected || !tree.valid() {
                return Err(invalid("Invalid split tree"));
            }
        }
        Ok(())
    }
    fn index(&self, id: &str) -> Result<usize> {
        self.panes
            .iter()
            .position(|p| p.id == id)
            .ok_or_else(|| invalid("Unknown pane"))
    }
    fn preset(&self) -> SplitTree {
        SplitTree::preset(
            &self.panes,
            self.shape.as_deref() == Some("main-stack"),
            &self.weights,
            &self.row_weights,
        )
    }
    fn reset_sizes(&mut self) {
        self.weights.clear();
        self.row_weights.clear();
    }
    pub fn select(&mut self, service: String) {
        let existing = self.panes.iter().position(|p| p.service_id == service);
        let focus = self
            .focused_pane_id
            .as_deref()
            .and_then(|id| self.index(id).ok());
        let index = if let Some(i) = existing {
            i
        } else if self.panes.is_empty() {
            self.panes.push(Pane {
                id: Uuid::new_v4().to_string(),
                service_id: service,
            });
            0
        } else {
            let i = focus.unwrap_or(0);
            self.panes[i].service_id = service;
            i
        };
        self.focused_pane_id = Some(self.panes[index].id.clone());
    }

    pub fn apply(
        &mut self,
        cmd: PaneCommand,
        session: &mut LayoutSession,
        members: &[String],
    ) -> Result<()> {
        let n = self.panes.len();
        match cmd {
            PaneCommand::Open {
                service,
                beside,
                before,
            } => {
                if self.panes.iter().any(|p| p.service_id == service) || n == 4 {
                    self.select(service);
                } else {
                    let index = beside
                        .as_deref()
                        .map(|id| self.index(id))
                        .transpose()?
                        .map_or(n, |i| i + usize::from(!before));
                    let id = Uuid::new_v4().to_string();
                    if let Some(tree) = &mut self.split_tree {
                        let target = beside.as_deref().unwrap_or(&self.panes[n - 1].id);
                        tree.insert(target, &id, Axis::Horizontal, before);
                    }
                    self.panes.insert(
                        index,
                        Pane {
                            id: id.clone(),
                            service_id: service,
                        },
                    );
                    self.focused_pane_id = Some(id);
                    self.reset_sizes();
                    session.maximised = false;
                }
            }
            PaneCommand::Split {
                pane,
                service,
                edge,
            } => {
                self.index(&pane)?;
                let open = self.panes.iter().position(|p| p.service_id == service);
                if open.is_none() && n >= 4 {
                    return Err(invalid("Four panes are already open"));
                }
                if open.is_some_and(|i| self.panes[i].id == pane) {
                    return Err(invalid("Choose another pane"));
                }
                let mut tree = self.split_tree.take().unwrap_or_else(|| self.preset());
                let incoming = if let Some(i) = open {
                    let moving = self.panes.remove(i);
                    tree = tree
                        .retain(&|id| id != moving.id)
                        .ok_or_else(|| invalid("Missing target pane"))?;
                    moving
                } else {
                    Pane {
                        id: Uuid::new_v4().to_string(),
                        service_id: service,
                    }
                };
                let before = matches!(edge, SplitEdge::Left | SplitEdge::Top);
                let axis = if matches!(edge, SplitEdge::Top | SplitEdge::Bottom) {
                    Axis::Vertical
                } else {
                    Axis::Horizontal
                };
                tree.insert(&pane, &incoming.id, axis, before);
                let target = self.index(&pane)?;
                self.focused_pane_id = Some(incoming.id.clone());
                self.panes.insert(target + usize::from(!before), incoming);
                self.split_tree = Some(tree);
                session.maximised = false;
            }
            PaneCommand::ResizeSplit { path, ratio } => {
                self.split_tree
                    .as_mut()
                    .ok_or_else(|| invalid("No custom dividers"))?
                    .resize(path.as_bytes(), ratio)?;
            }
            PaneCommand::Replace { pane, service } => {
                let i = self.index(&pane)?;
                if let Some(other) = self.panes.iter().position(|p| p.service_id == service) {
                    self.panes[other].service_id = self.panes[i].service_id.clone();
                }
                self.panes[i].service_id = service;
                self.focused_pane_id = Some(pane);
            }
            PaneCommand::Focus { pane } => {
                self.index(&pane)?;
                self.focused_pane_id = Some(pane);
            }
            PaneCommand::Cycle { delta } if n > 0 => {
                let i = self
                    .focused_pane_id
                    .as_deref()
                    .and_then(|id| self.index(id).ok())
                    .unwrap_or(0);
                self.focused_pane_id = Some(
                    self.panes[(i as i64 + delta as i64).rem_euclid(n as i64) as usize]
                        .id
                        .clone(),
                );
            }
            PaneCommand::Close { pane } if n > 1 => {
                let i = self.index(&pane)?;
                session.push(Closed::Pane {
                    index: i,
                    before: self.clone(),
                });
                // Collapsing a leaf also preserves the surviving branches of an imported grid.
                if self.split_tree.is_none() {
                    self.split_tree = Some(self.preset());
                }
                self.panes.remove(i);
                self.prune_tree();
                if self.focused_pane_id.as_deref() == Some(&pane) {
                    self.focused_pane_id = Some(self.panes[i.min(n - 2)].id.clone());
                    session.maximised = false;
                }
                if n == 2 {
                    session.maximised = false;
                }
                self.reset_sizes();
            }
            PaneCommand::KeepOnly { pane } if n > 1 => {
                let kept = self.panes[self.index(&pane)?].clone();
                let after = Layout {
                    panes: vec![kept],
                    focused_pane_id: Some(pane),
                    ..Layout::default()
                };
                let before = std::mem::replace(self, after.clone());
                session.push(Closed::Group {
                    before,
                    after,
                    maximised: session.maximised,
                });
                session.maximised = false;
            }
            PaneCommand::Reopen if n < 4 => {
                while let Some(entry) = session.closed.pop() {
                    let (i, before) = match entry {
                        Closed::Pane { index, before } => (index, before),
                        Closed::Group {
                            before, maximised, ..
                        } => {
                            *self = before;
                            session.maximised = maximised;
                            break;
                        }
                    };
                    let pane = &before.panes[i];
                    if members.contains(&pane.service_id)
                        && !self.panes.iter().any(|p| p.service_id == pane.service_id)
                    {
                        self.focused_pane_id = Some(pane.id.clone());
                        let target = self
                            .panes
                            .get(i.min(n.saturating_sub(1)))
                            .map(|p| p.id.clone());
                        self.panes.insert(i.min(n), pane.clone());
                        self.reset_sizes();
                        // Graft only the missing fork. Keep divider edits made since the close.
                        if let Some(tree) = &mut self.split_tree {
                            let old = before.split_tree.clone().unwrap_or_else(|| before.preset());
                            if !old.restore_fork(&pane.id, tree) {
                                if let Some(id) = target {
                                    tree.insert(&id, &pane.id, Axis::Horizontal, i < n);
                                }
                            }
                            if before.split_tree.is_none()
                                && *tree == old
                                && self.panes == before.panes
                            {
                                self.weights = before.weights;
                                self.row_weights = before.row_weights;
                                self.shape = before.shape;
                                self.split_tree = None;
                            }
                        }
                        session.maximised = false;
                        break;
                    }
                }
            }
            PaneCommand::Move { pane, to_index } => {
                let i = self.index(&pane)?;
                if to_index as usize >= n {
                    return Err(invalid("Invalid pane position"));
                }
                let old = self.panes.iter().map(|p| p.id.clone()).collect::<Vec<_>>();
                let moving = self.panes.remove(i);
                self.panes.insert(to_index as usize, moving);
                if let Some(tree) = &mut self.split_tree {
                    tree.remap(&old, &self.panes);
                }
                self.focused_pane_id = Some(pane);
            }
            PaneCommand::MaximisePane { pane } if n > 1 => {
                self.index(&pane)?;
                self.focused_pane_id = Some(pane);
                session.maximised = !session.maximised;
            }
            PaneCommand::Maximise => session.maximised = n > 1 && !session.maximised,
            PaneCommand::ToggleShape => {
                self.split_tree = None;
                self.shape = Some(
                    if self.shape.as_deref() == Some("main-stack") {
                        "columns"
                    } else {
                        "main-stack"
                    }
                    .into(),
                );
                self.reset_sizes();
            }
            PaneCommand::Resize { rows, weights } => {
                if self.split_tree.is_some() {
                    return Err(invalid("Choose a split divider"));
                }
                let stacked = self.shape.as_deref() == Some("main-stack") && n > 1;
                let count = match (rows, stacked, n) {
                    (true, true, _) => n - 1,
                    (true, false, 4) => 2,
                    (true, _, _) => 1,
                    (false, true, _) | (false, _, 4) => 2,
                    _ => n,
                };
                if count < 2
                    || weights.len() != count
                    || weights.iter().any(|v| !v.is_finite() || *v <= 0.0)
                    || !weights.iter().sum::<f64>().is_finite()
                {
                    return Err(invalid("Invalid pane proportions"));
                }
                if rows {
                    self.row_weights = weights;
                } else {
                    self.weights = weights;
                }
            }
            PaneCommand::ResetSizes => {
                self.reset_sizes();
                if let Some(tree) = &mut self.split_tree {
                    tree.equalise();
                }
            }
            _ => {}
        }
        Ok(())
    }
}
