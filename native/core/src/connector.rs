//! Port of the v1 connector authorization boundary. The host resolves live state at both checkpoints.
use serde_json::Value;
use std::sync::Arc;

#[derive(Clone, PartialEq, uniffi::Record)]
pub struct Capability {
    pub id: String,
    pub version: i64,
}
#[derive(Clone, uniffi::Record)]
pub struct ConnectorRequest {
    pub protocol_version: u32,
    pub request_id: String,
    pub account_id: String,
    pub capability: Capability,
    pub deadline_ms: i64,
    pub input_json: String,
}
#[derive(uniffi::Record)]
pub struct ConnectorGrant {
    pub account_ids: Vec<String>,
    pub capabilities: Vec<Capability>,
}
#[derive(Clone, uniffi::Record)]
pub struct AccountBinding {
    pub account_id: String,
    pub provider: String,
    pub adapter_id: String,
    pub executor_id: String,
    pub target: String,
    pub available: bool,
    pub generation: u64,
    pub capabilities: Vec<Capability>,
}
#[derive(uniffi::Record)]
pub struct ConnectorManifest {
    pub id: String,
    pub provider: String,
    pub protocol_version: u32,
    pub targets: Vec<String>,
    pub capabilities: Vec<Capability>,
}
#[derive(uniffi::Record)]
pub struct DispatchContext {
    pub now_ms: i64,
    pub cancelled: bool,
    pub grant: ConnectorGrant,
    pub binding: Option<AccountBinding>,
    pub manifest: Option<ConnectorManifest>,
}
#[derive(thiserror::Error, uniffi::Error, Debug)]
pub enum ConnectorError {
    #[error("invalid-request")]
    InvalidRequest,
    #[error("unsupported")]
    Unsupported,
    #[error("cancelled")]
    Cancelled,
    #[error("expired")]
    Expired,
    #[error("outside-scope")]
    OutsideScope,
    #[error("unavailable")]
    Unavailable,
    #[error("invalid-response")]
    InvalidResponse,
}

fn identifier(s: &str) -> bool {
    !s.is_empty() && s.encode_utf16().count() <= 200
}
fn valid_json(raw: &str) -> bool {
    fn visit(value: &Value, depth: u8, nodes: &mut usize, chars: &mut usize) -> bool {
        *nodes += 1;
        if *nodes > 30_000 || depth > 20 {
            return false;
        }
        match value {
            Value::String(s) => {
                *chars += s.encode_utf16().count();
                *chars <= 2_000_000
            }
            Value::Array(a) => {
                a.len() <= 5000 && a.iter().all(|v| visit(v, depth + 1, nodes, chars))
            }
            Value::Object(o) => {
                o.len() <= 500
                    && o.iter().all(|(k, v)| {
                        *chars += k.encode_utf16().count();
                        *nodes += 1;
                        *chars <= 2_000_000 && visit(v, depth + 1, nodes, chars)
                    })
            }
            _ => true,
        }
    }
    serde_json::from_str::<Value>(raw).is_ok_and(|v| visit(&v, 0, &mut 0, &mut 0))
}
fn check(req: &ConnectorRequest, ctx: DispatchContext) -> Result<AccountBinding, ConnectorError> {
    use ConnectorError::*;
    if ctx.cancelled {
        return Err(Cancelled);
    }
    if ctx.now_ms >= req.deadline_ms {
        return Err(Expired);
    }
    if !ctx.grant.account_ids.contains(&req.account_id)
        || !ctx.grant.capabilities.contains(&req.capability)
    {
        return Err(OutsideScope);
    }
    let binding = ctx
        .binding
        .filter(|b| b.available && b.account_id == req.account_id)
        .ok_or(Unavailable)?;
    let adapter = ctx
        .manifest
        .filter(|a| a.id == binding.adapter_id)
        .ok_or(Unavailable)?;
    let mut capabilities = std::collections::HashSet::new();
    if adapter.protocol_version != 1
        || !identifier(&adapter.id)
        || !identifier(&adapter.provider)
        || adapter
            .capabilities
            .iter()
            .any(|c| !identifier(&c.id) || c.version < 1 || !capabilities.insert(&c.id))
        || adapter.provider != binding.provider
        || !adapter.targets.contains(&binding.target)
        || !binding.capabilities.contains(&req.capability)
        || !adapter.capabilities.contains(&req.capability)
    {
        return Err(Unsupported);
    }
    Ok(binding)
}
#[derive(uniffi::Object)]
pub struct ConnectorRead {
    req: ConnectorRequest,
    binding: AccountBinding,
}

#[uniffi::export]
impl ConnectorRead {
    #[uniffi::constructor]
    pub fn begin(
        request: ConnectorRequest,
        context: DispatchContext,
    ) -> Result<Arc<Self>, ConnectorError> {
        if request.protocol_version != 1
            || !identifier(&request.request_id)
            || !identifier(&request.account_id)
            || !identifier(&request.capability.id)
            || !valid_json(&request.input_json)
        {
            return Err(ConnectorError::InvalidRequest);
        }
        let binding = check(&request, context)?;
        Ok(Arc::new(Self {
            req: request,
            binding,
        }))
    }
    pub fn destination(&self) -> AccountBinding {
        self.binding.clone()
    }
    pub fn release(
        &self,
        context: DispatchContext,
        response_json: String,
    ) -> Result<String, ConnectorError> {
        let latest = check(&self.req, context)?;
        if latest.generation != self.binding.generation
            || latest.provider != self.binding.provider
            || latest.target != self.binding.target
            || latest.executor_id != self.binding.executor_id
            || latest.adapter_id != self.binding.adapter_id
        {
            return Err(ConnectorError::Unavailable);
        }
        if !valid_json(&response_json) {
            return Err(ConnectorError::InvalidResponse);
        }
        Ok(response_json)
    }
}
