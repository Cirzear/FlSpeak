//! Member moderation & administration operations: move, ban, description edit, talker flag.

use tracing::{info, warn};
use tsclient_rs::{BanClientOptions, Client, ClientEditProperties, ClientsMoveOptions};

use super::admin_protocol_error;
use crate::SessionError;

fn verify_online_target(
    client: &Client,
    uid: &str,
    client_id: i32,
    allow_self: bool,
) -> Result<tsclient_rs::ClientInfo, SessionError> {
    if client.status() != tsclient_rs::ClientStatus::Connected {
        return Err(SessionError::NotConnected);
    }
    if !allow_self && client_id == client.client_id() {
        return Err(SessionError::Protocol(
            "cannot perform this moderation action on yourself".into(),
        ));
    }
    let found = client.client(client_id);
    found
        .into_iter()
        .find(|peer| {
            client_id > 0
                && !uid.is_empty()
                && peer.id == client_id
                && peer.uid.as_deref() == Some(uid)
        })
        .ok_or_else(|| SessionError::Protocol("member is offline or identity changed".into()))
}

pub(crate) async fn move_client(
    client: &Client,
    uid: &str,
    client_id: i32,
    target_channel_id: u64,
    password: Option<String>,
) -> Result<(), SessionError> {
    let peer = verify_online_target(client, uid, client_id, false)?;
    if target_channel_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let options = ClientsMoveOptions {
        password: password.filter(|pw| !pw.is_empty()),
        continue_on_error: false,
    };
    let result = tsclient_rs::move_clients(client, &[peer.id], target_channel_id, &options)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", target_clid = client_id, target_channel_id, "client moved to channel");
        }
        Err(error) => {
            warn!(target: "session", operation = "move_client", target_clid = client_id, target_channel_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn ban_client(
    client: &Client,
    uid: &str,
    client_id: i32,
    duration_seconds: u64,
    reason: &str,
) -> Result<(), SessionError> {
    if reason.contains('\0') {
        return Err(SessionError::Protocol("invalid ban reason".into()));
    }
    let peer = verify_online_target(client, uid, client_id, false)?;
    let trimmed = reason.trim();
    let options = BanClientOptions {
        duration_ms: (duration_seconds > 0).then(|| duration_seconds.saturating_mul(1000)),
        reason: (!trimmed.is_empty()).then(|| trimmed.to_string()),
    };
    let result = tsclient_rs::ban_client(client, peer.id, &options)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(_) => {
            info!(target: "session", target_clid = client_id, duration_seconds, reason_len = trimmed.len(), "client banned");
        }
        Err(error) => {
            warn!(target: "session", operation = "ban_client", target_clid = client_id, duration_seconds, reason_len = trimmed.len(), error = %error, "operation failed");
        }
    }
    result.map(|_| ())
}

pub(crate) async fn edit_client_description(
    client: &Client,
    uid: &str,
    client_id: i32,
    description: &str,
) -> Result<(), SessionError> {
    if description.contains('\0') {
        return Err(SessionError::Protocol("invalid client description".into()));
    }
    let peer = verify_online_target(client, uid, client_id, true)?;
    let props = ClientEditProperties {
        description: Some(description.to_string()),
        is_talker: None,
    };
    let result = tsclient_rs::edit_client(client, peer.id, &props)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", target_clid = client_id, "client description updated");
        }
        Err(error) => {
            warn!(target: "session", operation = "edit_client_description", target_clid = client_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn set_client_talker(
    client: &Client,
    uid: &str,
    client_id: i32,
    is_talker: bool,
) -> Result<(), SessionError> {
    let peer = verify_online_target(client, uid, client_id, true)?;
    let props = ClientEditProperties {
        description: None,
        is_talker: Some(is_talker),
    };
    let result = tsclient_rs::edit_client(client, peer.id, &props)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", target_clid = client_id, is_talker, "client talker flag updated");
        }
        Err(error) => {
            warn!(target: "session", operation = "set_client_talker", target_clid = client_id, is_talker, error = %error, "operation failed");
        }
    }
    result
}
