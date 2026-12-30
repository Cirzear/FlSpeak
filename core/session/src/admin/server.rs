//! Virtual server editing, ban list management, and privilege key management.

use tracing::{info, warn};
use tsclient_rs::{
    BanAddOptions, BanEntry, BanListOptions, Client, PrivilegeKey, PrivilegeKeyOptions,
    PrivilegeKeyType, ServerEditProperties, ServerInfo,
};

use super::{
    BanAddInput, BanEntryView, PasswordPatch, PrivilegeKeyCreateInput, PrivilegeKeyKind,
    PrivilegeKeyView, ServerDetailsView, ServerEditInput, ServerHostMessageMode,
    admin_protocol_error,
};
use crate::SessionError;

pub(crate) fn details_from_server_info(info: &ServerInfo) -> ServerDetailsView {
    let needed_identity_security_level = info
        .get_raw("virtualserver_needed_identity_security_level")
        .and_then(|v| v.parse::<u32>().ok())
        .unwrap_or(8);
    let has_password = info
        .get_raw("virtualserver_flag_password")
        .is_some_and(|v| v == "1");
    ServerDetailsView {
        name: info.name.clone(),
        welcome_message: info.welcome_message.clone(),
        max_clients: info.max_clients.unwrap_or(32),
        has_password,
        host_message: info.host_message.clone(),
        host_message_mode: ServerHostMessageMode::from_ts_code(info.host_message_mode),
        host_banner_url: info.banner_url.clone().unwrap_or_default(),
        host_banner_gfx_url: info.banner_image_url.clone().unwrap_or_default(),
        host_button_tooltip: info.host_button_tooltip.clone(),
        needed_identity_security_level,
        default_server_group: info.default_server_group.filter(|&id| id > 0),
        default_channel_group: info.default_channel_group.filter(|&id| id > 0),
    }
}

/// Computes a minimal `ServerEditProperties` diff against `current`.
pub(crate) fn build_server_edit_diff(
    current: &ServerInfo,
    input: &ServerEditInput,
) -> Result<(ServerEditProperties, bool), SessionError> {
    let name = input.name.trim();
    if name.is_empty() {
        return Err(SessionError::InvalidParameterSize);
    }
    let current_details = details_from_server_info(current);
    let mut props = ServerEditProperties::default();
    let mut changed = false;

    if name != current_details.name {
        props.name = Some(name.to_string());
        changed = true;
    }
    if input.welcome_message != current_details.welcome_message {
        props.welcome_message = Some(input.welcome_message.clone());
        changed = true;
    }
    if input.max_clients != current_details.max_clients {
        props.max_clients = Some(input.max_clients);
        changed = true;
    }
    match &input.password {
        PasswordPatch::Keep => {}
        PasswordPatch::Clear => {
            props.password = Some(String::new());
            changed = true;
        }
        PasswordPatch::Set(pw) => {
            props.password = Some(pw.clone());
            changed = true;
        }
    }
    if input.host_message != current_details.host_message {
        props.host_message = Some(input.host_message.clone());
        changed = true;
    }
    if input.host_message_mode != current_details.host_message_mode {
        props.host_message_mode = Some(input.host_message_mode.to_ts_mode());
        changed = true;
    }
    if input.host_banner_url != current_details.host_banner_url {
        props.host_banner_url = Some(input.host_banner_url.clone());
        changed = true;
    }
    if input.host_banner_gfx_url != current_details.host_banner_gfx_url {
        props.host_banner_gfx_url = Some(input.host_banner_gfx_url.clone());
        changed = true;
    }
    if input.host_button_tooltip != current_details.host_button_tooltip {
        props.host_button_tooltip = Some(input.host_button_tooltip.clone());
        changed = true;
    }
    if input.needed_identity_security_level != current_details.needed_identity_security_level {
        props.needed_identity_security_level = Some(input.needed_identity_security_level);
        changed = true;
    }
    if input.default_server_group != current_details.default_server_group
        && let Some(sgid) = input.default_server_group.filter(|&id| id > 0)
    {
        props.default_server_group = Some(sgid);
        changed = true;
    }
    if input.default_channel_group != current_details.default_channel_group
        && let Some(cgid) = input.default_channel_group.filter(|&id| id > 0)
    {
        props.default_channel_group = Some(cgid);
        changed = true;
    }

    Ok((props, changed))
}

async fn fetch_server_info(client: &Client) -> Result<ServerInfo, SessionError> {
    match tsclient_rs::get_server_info(client).await {
        Ok(info) => Ok(info),
        Err(err) => match tsclient_rs::get_server_variables(client).await {
            Ok(info) => Ok(info),
            Err(_) => Err(admin_protocol_error(err)),
        },
    }
}

pub(crate) async fn get_server_details(client: &Client) -> Result<ServerDetailsView, SessionError> {
    let info = fetch_server_info(client).await?;
    Ok(details_from_server_info(&info))
}

pub(crate) async fn edit_server(
    client: &Client,
    input: &ServerEditInput,
) -> Result<(), SessionError> {
    let current = fetch_server_info(client).await?;
    let (props, changed) = build_server_edit_diff(&current, input)?;
    if !changed {
        return Ok(());
    }
    let result = tsclient_rs::edit_server(client, &props)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", "virtual server edited");
        }
        Err(error) => {
            warn!(target: "session", operation = "edit_server", error = %error, "operation failed");
        }
    }
    result
}

fn ban_entry_view(entry: BanEntry) -> BanEntryView {
    BanEntryView {
        id: entry.id,
        ip: entry.ip,
        name: entry.name,
        uid: entry.uid,
        last_nickname: entry.last_nickname,
        created_at_ms: entry.created_at_ms,
        duration_ms: entry.duration_ms,
        invoker_name: entry.invoker_name,
        invoker_uid: entry.invoker_uid,
        reason: entry.reason,
        enforcements: entry.enforcements,
    }
}

pub(crate) async fn list_bans(client: &Client) -> Result<Vec<BanEntryView>, SessionError> {
    let entries = tsclient_rs::list_bans(client, BanListOptions::default())
        .await
        .map_err(admin_protocol_error)?;
    Ok(entries.into_iter().map(ban_entry_view).collect())
}

pub(crate) async fn add_ban(client: &Client, input: &BanAddInput) -> Result<(), SessionError> {
    let ip = input
        .ip
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let name = input
        .name
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let uid = input
        .uid
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    if ip.is_none() && name.is_none() && uid.is_none() {
        return Err(SessionError::InvalidParameterSize);
    }
    let reason_trimmed = input.reason.trim();
    if reason_trimmed.contains('\0') {
        return Err(SessionError::Protocol("invalid ban reason".into()));
    }
    let options = BanAddOptions {
        ip,
        name,
        uid,
        mytsid: None,
        last_nickname: None,
        reason: (!reason_trimmed.is_empty()).then(|| reason_trimmed.to_string()),
        duration_ms: (input.duration_seconds > 0)
            .then(|| input.duration_seconds.saturating_mul(1000)),
    };
    let result = tsclient_rs::add_ban(client, &options)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(id) => {
            info!(target: "session", ban_id = ?id, duration_seconds = input.duration_seconds, "ban rule added");
        }
        Err(error) => {
            warn!(target: "session", operation = "add_ban", error = %error, "operation failed");
        }
    }
    result.map(|_| ())
}

pub(crate) async fn delete_ban(client: &Client, ban_id: u64) -> Result<(), SessionError> {
    let result = tsclient_rs::delete_ban(client, ban_id)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", ban_id, "ban rule deleted");
        }
        Err(error) => {
            warn!(target: "session", operation = "delete_ban", ban_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn delete_all_bans(client: &Client) -> Result<(), SessionError> {
    let result = tsclient_rs::delete_all_bans(client)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", "all ban rules deleted");
        }
        Err(error) => {
            warn!(target: "session", operation = "delete_all_bans", error = %error, "operation failed");
        }
    }
    result
}

fn privilege_key_view(key: PrivilegeKey) -> Option<PrivilegeKeyView> {
    match PrivilegeKeyType::from_code(key.key_type)? {
        PrivilegeKeyType::ServerGroup => Some(PrivilegeKeyView {
            token: key.token,
            kind: PrivilegeKeyKind::ServerGroup,
            group_id: key.server_group_id?,
            channel_id: None,
            description: key.description,
            created_at_ms: key.created_at_ms,
        }),
        PrivilegeKeyType::ChannelGroup => Some(PrivilegeKeyView {
            token: key.token,
            kind: PrivilegeKeyKind::ChannelGroup,
            group_id: key.channel_group_id?,
            channel_id: key.channel_id,
            description: key.description,
            created_at_ms: key.created_at_ms,
        }),
    }
}

pub(crate) async fn list_privilege_keys(
    client: &Client,
) -> Result<Vec<PrivilegeKeyView>, SessionError> {
    let keys = tsclient_rs::list_privilege_keys(client)
        .await
        .map_err(admin_protocol_error)?;
    Ok(keys.into_iter().filter_map(privilege_key_view).collect())
}

pub(crate) async fn add_privilege_key(
    client: &Client,
    input: &PrivilegeKeyCreateInput,
) -> Result<String, SessionError> {
    let mut opts = match input.kind {
        PrivilegeKeyKind::ServerGroup => {
            if input.group_id == 0 {
                return Err(SessionError::InvalidParameterSize);
            }
            PrivilegeKeyOptions::server_group(input.group_id)
        }
        PrivilegeKeyKind::ChannelGroup => {
            let cid = input
                .channel_id
                .filter(|&id| id > 0)
                .ok_or(SessionError::InvalidParameterSize)?;
            if input.group_id == 0 {
                return Err(SessionError::InvalidParameterSize);
            }
            PrivilegeKeyOptions::channel_group(input.group_id, cid)
        }
    };
    let desc = input.description.trim();
    if !desc.is_empty() {
        opts = opts.with_description(desc);
    }
    let result = tsclient_rs::add_privilege_key(client, &opts)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(_) => {
            info!(target: "session", kind = ?input.kind, group_id = input.group_id, "privilege key created");
        }
        Err(error) => {
            warn!(target: "session", operation = "add_privilege_key", kind = ?input.kind, group_id = input.group_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn delete_privilege_key(client: &Client, token: &str) -> Result<(), SessionError> {
    let trimmed = token.trim();
    if trimmed.is_empty() {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = tsclient_rs::delete_privilege_key(client, trimmed)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", "privilege key deleted");
        }
        Err(error) => {
            warn!(target: "session", operation = "delete_privilege_key", error = %error, "operation failed");
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;

    use super::*;

    fn sample_server() -> ServerInfo {
        let mut raw = HashMap::new();
        raw.insert(
            "virtualserver_needed_identity_security_level".into(),
            "10".into(),
        );
        raw.insert("virtualserver_flag_password".into(), "1".into());
        ServerInfo {
            name: "FlSpeak HQ".into(),
            phonetic_name: String::new(),
            unique_identifier: "srv-uid".into(),
            welcome_message: "Hello".into(),
            icon_id: None,
            banner_url: Some("https://example.com".into()),
            banner_image_url: Some("https://example.com/banner.png".into()),
            banner_mode: Some(0),
            banner_interval_ms: None,
            max_clients: Some(64),
            reserved_slots: Some(0),
            codec_encryption_mode: Some(0),
            host_message: "Rules".into(),
            host_message_mode: Some(1),
            host_button_tooltip: "Website".into(),
            host_button_url: None,
            host_button_image_url: None,
            default_server_group: Some(8),
            default_channel_group: Some(5),
            default_channel_admin_group: Some(1),
            platform: "Linux".into(),
            version: "3.13.7".into(),
            extensions: Vec::new(),
            raw,
        }
    }

    fn unchanged_server_input() -> ServerEditInput {
        ServerEditInput {
            name: "FlSpeak HQ".into(),
            welcome_message: "Hello".into(),
            max_clients: 64,
            password: PasswordPatch::Keep,
            host_message: "Rules".into(),
            host_message_mode: ServerHostMessageMode::Log,
            host_banner_url: "https://example.com".into(),
            host_banner_gfx_url: "https://example.com/banner.png".into(),
            host_button_tooltip: "Website".into(),
            needed_identity_security_level: 10,
            default_server_group: Some(8),
            default_channel_group: Some(5),
        }
    }

    #[test]
    fn server_edit_diff_skips_unchanged_fields() {
        let current = sample_server();
        let input = unchanged_server_input();
        let (props, changed) = build_server_edit_diff(&current, &input).unwrap();
        assert!(!changed);
        assert_eq!(props, ServerEditProperties::default());
    }

    #[test]
    fn server_edit_diff_only_sends_changed_fields() {
        let current = sample_server();
        let mut input = unchanged_server_input();
        input.welcome_message = "Welcome aboard".into();
        input.host_message_mode = ServerHostMessageMode::Modal;
        input.password = PasswordPatch::Clear;

        let (props, changed) = build_server_edit_diff(&current, &input).unwrap();
        assert!(changed);
        assert_eq!(props.name, None);
        assert_eq!(props.max_clients, None);
        assert_eq!(props.host_message, None);
        assert_eq!(props.needed_identity_security_level, None);
        assert_eq!(props.default_server_group, None);
        assert_eq!(props.default_channel_group, None);
        assert_eq!(props.welcome_message.as_deref(), Some("Welcome aboard"));
        assert_eq!(
            props.host_message_mode,
            Some(tsclient_rs::HostMessageMode::Modal)
        );
        assert_eq!(props.password.as_deref(), Some(""));
    }
}
