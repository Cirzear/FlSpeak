//! Server group and channel group CRUD and membership management.

use std::collections::HashMap;

use tracing::{debug, info, warn};
use tsclient_rs::{ChannelGroupClientListOptions, Client, GroupType};

use super::{AdminGroupView, AdminGroupsView, GroupMemberView, admin_protocol_error};
use crate::{GroupKind, SessionError};

fn regular_server_group(group: &tsclient_rs::ServerGroup) -> Option<AdminGroupView> {
    if group.group_type != GroupType::Regular as i32 {
        return None;
    }
    Some(AdminGroupView {
        id: group.id,
        name: group.name.clone(),
        kind: GroupKind::Server,
        icon_id: group.icon_id,
        sort_id: group.sort_id,
        save_db: group.save_db,
    })
}

fn regular_channel_group(group: &tsclient_rs::ChannelGroup) -> Option<AdminGroupView> {
    if group.group_type != GroupType::Regular as i32 {
        return None;
    }
    Some(AdminGroupView {
        id: group.id,
        name: group.name.clone(),
        kind: GroupKind::Channel,
        icon_id: group.icon_id,
        sort_id: group.sort_id,
        save_db: group.save_db,
    })
}

pub(crate) async fn list_admin_groups(client: &Client) -> Result<AdminGroupsView, SessionError> {
    let raw_server = match tsclient_rs::list_server_groups(client).await {
        Ok(groups) => groups,
        Err(err)
            if err.is_server_error_code(tsclient_rs::ErrorCode::PermissionsClientInsufficient) =>
        {
            debug!(target: "session", op = "list_admin_groups.server", "insufficient permission");
            client.server_groups()
        }
        Err(err) => return Err(admin_protocol_error(err)),
    };
    let raw_channel = match tsclient_rs::list_channel_groups(client).await {
        Ok(groups) => groups,
        Err(err)
            if err.is_server_error_code(tsclient_rs::ErrorCode::PermissionsClientInsufficient) =>
        {
            debug!(target: "session", op = "list_admin_groups.channel", "insufficient permission");
            client.channel_groups()
        }
        Err(err) => return Err(admin_protocol_error(err)),
    };

    let mut server_groups: Vec<AdminGroupView> =
        raw_server.iter().filter_map(regular_server_group).collect();
    server_groups.sort_by(|a, b| a.sort_id.cmp(&b.sort_id).then_with(|| a.id.cmp(&b.id)));

    let mut channel_groups: Vec<AdminGroupView> = raw_channel
        .iter()
        .filter_map(regular_channel_group)
        .collect();
    channel_groups.sort_by(|a, b| a.sort_id.cmp(&b.sort_id).then_with(|| a.id.cmp(&b.id)));

    Ok(AdminGroupsView {
        server_groups,
        channel_groups,
    })
}

pub(crate) async fn create_server_group(
    client: &Client,
    name: &str,
    source_group_id: Option<u64>,
) -> Result<u64, SessionError> {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = match source_group_id.filter(|&id| id > 0) {
        Some(source_id) => {
            tsclient_rs::copy_server_group(client, source_id, 0, trimmed, GroupType::Regular).await
        }
        None => tsclient_rs::create_server_group(client, trimmed, GroupType::Regular).await,
    }
    .map_err(admin_protocol_error);
    match &result {
        Ok(id) => {
            info!(target: "session", group_id = *id, source_group_id = ?source_group_id, "server group created");
        }
        Err(error) => {
            warn!(target: "session", operation = "create_server_group", error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn rename_server_group(
    client: &Client,
    group_id: u64,
    name: &str,
) -> Result<(), SessionError> {
    let trimmed = name.trim();
    if trimmed.is_empty() || group_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = tsclient_rs::rename_server_group(client, group_id, trimmed)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => info!(target: "session", group_id, "server group renamed"),
        Err(error) => {
            warn!(target: "session", operation = "rename_server_group", group_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn delete_server_group(
    client: &Client,
    group_id: u64,
    force: bool,
) -> Result<(), SessionError> {
    if group_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = tsclient_rs::delete_server_group(client, group_id, force)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => info!(target: "session", group_id, force, "server group deleted"),
        Err(error) => {
            warn!(target: "session", operation = "delete_server_group", group_id, force, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn list_server_group_members(
    client: &Client,
    group_id: u64,
) -> Result<Vec<GroupMemberView>, SessionError> {
    let members = tsclient_rs::list_server_group_clients(client, group_id, true)
        .await
        .map_err(admin_protocol_error)?;
    let mut rows: Vec<GroupMemberView> = members
        .into_iter()
        .map(|m| GroupMemberView {
            database_id: m.database_id,
            nickname: m.nickname,
            uid: m.uid,
            channel_id: None,
        })
        .collect();
    rows.sort_by(|a, b| {
        a.nickname
            .to_lowercase()
            .cmp(&b.nickname.to_lowercase())
            .then_with(|| a.database_id.cmp(&b.database_id))
    });
    Ok(rows)
}

pub(crate) async fn add_server_group_member(
    client: &Client,
    group_id: u64,
    client_db_id: Option<u64>,
    uid: Option<&str>,
) -> Result<(), SessionError> {
    if group_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let resolved_dbid = match client_db_id.filter(|&id| id > 0) {
        Some(id) => id,
        None => {
            let uid = uid
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or(SessionError::InvalidParameterSize)?;
            if let Some(online) = client
                .clients()
                .into_iter()
                .find(|c| c.uid.as_deref() == Some(uid) && c.database_id > 0)
            {
                online.database_id
            } else {
                tsclient_rs::get_client_dbid_by_uid(client, uid)
                    .await
                    .map_err(admin_protocol_error)?
            }
        }
    };
    let result = tsclient_rs::add_client_to_server_group(client, group_id, resolved_dbid)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", group_id, dbid = resolved_dbid, "server group member added");
        }
        Err(error) => {
            warn!(target: "session", operation = "add_server_group_member", group_id, dbid = resolved_dbid, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn remove_server_group_member(
    client: &Client,
    group_id: u64,
    client_db_id: u64,
) -> Result<(), SessionError> {
    if group_id == 0 || client_db_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = tsclient_rs::remove_client_from_server_group(client, group_id, client_db_id)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", group_id, dbid = client_db_id, "server group member removed");
        }
        Err(error) => {
            warn!(target: "session", operation = "remove_server_group_member", group_id, dbid = client_db_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn create_channel_group(
    client: &Client,
    name: &str,
    source_group_id: Option<u64>,
) -> Result<u64, SessionError> {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = match source_group_id.filter(|&id| id > 0) {
        Some(source_id) => {
            tsclient_rs::copy_channel_group(client, source_id, 0, trimmed, GroupType::Regular).await
        }
        None => tsclient_rs::create_channel_group(client, trimmed, GroupType::Regular).await,
    }
    .map_err(admin_protocol_error);
    match &result {
        Ok(id) => {
            info!(target: "session", group_id = *id, source_group_id = ?source_group_id, "channel group created");
        }
        Err(error) => {
            warn!(target: "session", operation = "create_channel_group", error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn rename_channel_group(
    client: &Client,
    group_id: u64,
    name: &str,
) -> Result<(), SessionError> {
    let trimmed = name.trim();
    if trimmed.is_empty() || group_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = tsclient_rs::rename_channel_group(client, group_id, trimmed)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => info!(target: "session", group_id, "channel group renamed"),
        Err(error) => {
            warn!(target: "session", operation = "rename_channel_group", group_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn delete_channel_group(
    client: &Client,
    group_id: u64,
    force: bool,
) -> Result<(), SessionError> {
    if group_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = tsclient_rs::delete_channel_group(client, group_id, force)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => info!(target: "session", group_id, force, "channel group deleted"),
        Err(error) => {
            warn!(target: "session", operation = "delete_channel_group", group_id, force, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn list_channel_group_members(
    client: &Client,
    group_id: u64,
    channel_id: Option<u64>,
) -> Result<Vec<GroupMemberView>, SessionError> {
    let memberships = tsclient_rs::list_channel_group_clients(
        client,
        ChannelGroupClientListOptions {
            channel_id: channel_id.filter(|&id| id > 0),
            database_id: None,
            group_id: Some(group_id),
        },
    )
    .await
    .map_err(admin_protocol_error)?;

    let mut known_by_dbid: HashMap<u64, (String, String)> = client
        .clients()
        .into_iter()
        .filter(|c| c.database_id > 0)
        .map(|c| (c.database_id, (c.nickname, c.uid.unwrap_or_default())))
        .collect();

    let mut resolved_lookups = 0usize;
    let mut rows = Vec::with_capacity(memberships.len());
    for entry in memberships {
        let (nickname, uid) = if let Some(cached) = known_by_dbid.get(&entry.database_id) {
            cached.clone()
        } else if resolved_lookups < 50 {
            resolved_lookups += 1;
            match tsclient_rs::get_client_name_by_dbid(client, entry.database_id).await {
                Ok(record) => {
                    let pair = (record.name, record.uid);
                    known_by_dbid.insert(entry.database_id, pair.clone());
                    pair
                }
                Err(_) => (format!("#{}", entry.database_id), String::new()),
            }
        } else {
            (format!("#{}", entry.database_id), String::new())
        };
        rows.push(GroupMemberView {
            database_id: entry.database_id,
            nickname,
            uid,
            channel_id: Some(entry.channel_id),
        });
    }
    rows.sort_by(|a, b| {
        a.channel_id
            .cmp(&b.channel_id)
            .then_with(|| a.nickname.to_lowercase().cmp(&b.nickname.to_lowercase()))
            .then_with(|| a.database_id.cmp(&b.database_id))
    });
    Ok(rows)
}

pub(crate) async fn set_channel_group_member(
    client: &Client,
    group_id: u64,
    channel_id: u64,
    client_db_id: u64,
) -> Result<(), SessionError> {
    if group_id == 0 || channel_id == 0 || client_db_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let result = tsclient_rs::set_client_channel_group(client, group_id, channel_id, client_db_id)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", group_id, channel_id, dbid = client_db_id, "channel group member updated");
        }
        Err(error) => {
            warn!(target: "session", operation = "set_channel_group_member", group_id, channel_id, dbid = client_db_id, error = %error, "operation failed");
        }
    }
    result
}

/// Removes a member from their current channel group in `channel_id` by reassigning
/// them to the virtual server's default channel group.
pub(crate) async fn remove_channel_group_member(
    client: &Client,
    channel_id: u64,
    client_db_id: u64,
) -> Result<(), SessionError> {
    if channel_id == 0 || client_db_id == 0 {
        return Err(SessionError::InvalidParameterSize);
    }
    let default_group = client
        .server_info()
        .and_then(|info| info.default_channel_group)
        .filter(|&id| id > 0);
    let default_group = match default_group {
        Some(id) => id,
        None => super::server::get_server_details(client)
            .await?
            .default_channel_group
            .ok_or_else(|| SessionError::Protocol("default channel group is unavailable".into()))?,
    };
    set_channel_group_member(client, default_group, channel_id, client_db_id).await
}
