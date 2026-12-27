//! A custom layout names panes, so replacing a browser never changes its geometry.
use crate::workspace::{invalid, Pane, Result};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) enum Axis {
    Horizontal,
    Vertical,
}

#[derive(Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub(crate) enum SplitTree {
    Leaf {
        pane: String,
    },
    Split {
        axis: Axis,
        ratio: f64,
        first: Box<Self>,
        second: Box<Self>,
    },
}

impl SplitTree {
    pub fn leaf(id: &str) -> Self {
        Self::Leaf { pane: id.into() }
    }
    fn branch(axis: Axis, ratio: f64, first: Self, second: Self) -> Self {
        Self::Split {
            axis,
            ratio,
            first: Box::new(first),
            second: Box::new(second),
        }
    }
    pub fn preset(panes: &[Pane], stacked: bool, columns: &[f64], rows: &[f64]) -> Self {
        fn line(axis: Axis, ids: &[&str], weights: &[f64]) -> SplitTree {
            let first = SplitTree::leaf(ids[0]);
            if ids.len() == 1 {
                return first;
            }
            let sum: f64 = weights.iter().sum();
            let ratio = if weights.len() == ids.len()
                && weights.iter().all(|x| *x > 0.0)
                && sum.is_finite()
            {
                weights[0] / sum
            } else {
                1.0 / ids.len() as f64
            };
            SplitTree::branch(
                axis,
                ratio.clamp(f64::EPSILON, 1.0 - f64::EPSILON),
                first,
                line(axis, &ids[1..], weights.get(1..).unwrap_or_default()),
            )
        }
        fn pair(weights: &[f64]) -> f64 {
            if weights.len() == 2
                && weights.iter().all(|x| *x > 0.0)
                && (weights[0] + weights[1]).is_finite()
            {
                (weights[0] / (weights[0] + weights[1])).clamp(f64::EPSILON, 1.0 - f64::EPSILON)
            } else {
                0.5
            }
        }
        let ids: Vec<_> = panes.iter().map(|p| p.id.as_str()).collect();
        if stacked && ids.len() > 1 {
            Self::branch(
                Axis::Horizontal,
                pair(columns),
                Self::leaf(ids[0]),
                line(Axis::Vertical, &ids[1..], rows),
            )
        } else if ids.len() == 4 {
            Self::branch(
                Axis::Horizontal,
                pair(columns),
                line(Axis::Vertical, &[ids[0], ids[2]], rows),
                line(Axis::Vertical, &[ids[1], ids[3]], rows),
            )
        } else {
            line(Axis::Horizontal, &ids, columns)
        }
    }
    pub fn leaves(&self, ids: &mut Vec<String>) {
        match self {
            Self::Leaf { pane } => ids.push(pane.clone()),
            Self::Split { first, second, .. } => {
                first.leaves(ids);
                second.leaves(ids);
            }
        }
    }
    pub fn valid(&self) -> bool {
        match self {
            Self::Leaf { .. } => true,
            Self::Split {
                ratio,
                first,
                second,
                ..
            } => *ratio > 0.0 && *ratio < 1.0 && first.valid() && second.valid(),
        }
    }
    pub fn retain(self, keep: &impl Fn(&str) -> bool) -> Option<Self> {
        match self {
            Self::Leaf { ref pane } => keep(pane).then_some(self),
            Self::Split {
                axis,
                ratio,
                first,
                second,
            } => match (first.retain(keep), second.retain(keep)) {
                (Some(a), Some(b)) => Some(Self::branch(axis, ratio, a, b)),
                (a, b) => a.or(b),
            },
        }
    }
    pub fn insert(&mut self, target: &str, incoming: &str, axis: Axis, before: bool) -> bool {
        match self {
            Self::Leaf { pane } if pane == target => {
                let (a, b) = if before {
                    (incoming, target)
                } else {
                    (target, incoming)
                };
                *self = Self::branch(axis, 0.5, Self::leaf(a), Self::leaf(b));
                true
            }
            Self::Leaf { .. } => false,
            Self::Split { first, second, .. } => {
                first.insert(target, incoming, axis, before)
                    || second.insert(target, incoming, axis, before)
            }
        }
    }
    pub fn restore_fork(&self, id: &str, live: &mut Self) -> bool {
        let Self::Split {
            axis,
            ratio,
            first,
            second,
        } = self
        else {
            return false;
        };
        let before = matches!(first.as_ref(), Self::Leaf {pane} if pane == id);
        if !before && !matches!(second.as_ref(), Self::Leaf {pane} if pane == id) {
            return first.restore_fork(id, live) || second.restore_fork(id, live);
        }
        let mut siblings = vec![];
        (if before { second } else { first }).leaves(&mut siblings);
        siblings.sort();
        fn graft(
            tree: &mut SplitTree,
            siblings: &[String],
            id: &str,
            axis: Axis,
            ratio: f64,
            before: bool,
        ) -> bool {
            let mut ids = vec![];
            tree.leaves(&mut ids);
            ids.sort();
            if ids == siblings {
                let (a, b) = if before {
                    (SplitTree::leaf(id), tree.clone())
                } else {
                    (tree.clone(), SplitTree::leaf(id))
                };
                *tree = SplitTree::branch(axis, ratio, a, b);
                return true;
            }
            if let SplitTree::Split { first, second, .. } = tree {
                return graft(first, siblings, id, axis, ratio, before)
                    || graft(second, siblings, id, axis, ratio, before);
            }
            false
        }
        graft(live, &siblings, id, *axis, *ratio, before)
    }
    pub fn remap(&mut self, old: &[String], new: &[Pane]) {
        match self {
            Self::Leaf { pane } => {
                if let Some(i) = old.iter().position(|p| p == pane) {
                    *pane = new[i].id.clone();
                }
            }
            Self::Split { first, second, .. } => {
                first.remap(old, new);
                second.remap(old, new);
            }
        }
    }
    pub fn resize(&mut self, path: &[u8], value: f64) -> Result<()> {
        if let Self::Split {
            ratio,
            first,
            second,
            ..
        } = self
        {
            match path.split_first() {
                None if value > 0.0 && value < 1.0 => {
                    *ratio = value;
                    return Ok(());
                }
                Some((b'0', rest)) => return first.resize(rest, value),
                Some((b'1', rest)) => return second.resize(rest, value),
                _ => {}
            }
        }
        Err(invalid("Invalid split divider"))
    }
    pub fn equalise(&mut self) -> usize {
        match self {
            Self::Leaf { .. } => 1,
            Self::Split {
                ratio,
                first,
                second,
                ..
            } => {
                let a = first.equalise();
                let b = second.equalise();
                *ratio = a as f64 / (a + b) as f64;
                a + b
            }
        }
    }
}
