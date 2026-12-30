//! Channel CRUD and move operations with diff-only edit submission.

use tracing::{info, warn};
use tsclient_rs::{ChannelCreateProperties, ChannelEditProperties, ChannelInfo, Client};

use super::{
    ChannelCodecKind, ChannelCreateInput, ChannelDetailsView, ChannelEditInput, ChannelPersistence,
    PasswordPatch, admin_protocol_error,
};
use crate::SessionError;

fn persistence_from_info(info: &ChannelInfo) -> ChannelPersistence {
    if info.is_permanent == Some(true) {
        ChannelPersistence::Permanent
    } else if info.is_semi_permanent == Some(true) {
        ChannelPersistence::SemiPermanent
    } else {
        ChannelPersistence::Temporary
    }
}

pub(crate) fn details_from_channel_info(info: &ChannelInfo) -> ChannelDetailsView {
    let unlimited = info
        .is_max_clients_unlimited
        .unwrap_or_else(|| info.max_clients.is_none_or(|v| v < 0));
    let max_clients = if unlimited {
        -1
    } else {
        info.max_clients.unwrap_or(-1)
    };
    ChannelDetailsView {
        id: info.id,
        parent_id: info.parent_id,
        order: info.order,
        name: info.name.clone(),
        topic: info.topic.clone().unwrap_or_default(),
        description: info.description.clone().unwrap_or_default(),
        has_password: info.password_protected.unwrap_or(false),
        persistence: persistence_from_info(info),
        is_default: info.is_default.unwrap_or(false),
        max_clients,
        max_clients_unlimited: unlimited,
        needed_talk_power: info.needed_talk_power.unwrap_or(0),
        codec: ChannelCodecKind::from_ts_code(info.codec),
        codec_quality: info.codec_quality.unwrap_or(6).clamp(0, 10),
        is_unencrypted: info.is_unencrypted.unwrap_or(false),
    }
}

pub(crate) fn build_channel_create_props(
    input: &ChannelCreateInput,
) -> Result<ChannelCreateProperties, SessionError> {
    let name = input.name.trim();
    if name.is_empty() {
        return Err(SessionError::InvalidParameterSize);
    }
    let mut props = ChannelCreateProperties::new(name);
    if input.parent_id != 0 {
        props.parent_id = Some(input.parent_id);
    }
    if let Some(order) = input.order {
        props.order = Some(order);
    }
    if !input.topic.is_empty() {
        props.topic = Some(input.topic.clone());
    }
    if !input.description.is_empty() {
        props.description = Some(input.description.clone());
    }
    if let Some(ref password) = input.password
        && !password.is_empty()
    {
        props.password = Some(password.clone());
        props.has_password = Some(true);
    }
    match input.persistence {
        ChannelPersistence::Permanent => {
            props.is_permanent = Some(true);
        }
        ChannelPersistence::SemiPermanent => {
            props.is_semi_permanent = Some(true);
        }
        ChannelPersistence::Temporary => {}
    }
    if input.is_default {
        props.is_default = Some(true);
        props.is_permanent = Some(true);
    }
    match input.max_clients {
        Some(limit) if limit >= 0 => {
            props.is_max_clients_unlimited = Some(false);
            props.max_clients = Some(limit);
        }
        _ => {
            props.is_max_clients_unlimited = Some(true);
            props.max_clients = Some(-1);
        }
    }
    if input.needed_talk_power > 0 {
        props.needed_talk_power = Some(input.needed_talk_power);
    }
    props.codec = Some(input.codec.to_ts_codec());
    props.codec_quality = Some(input.codec_quality.clamp(0, 10));
    if input.is_unencrypted {
        props.is_unencrypted = Some(true);
    }
    Ok(props)
}

/// Computes a minimal `ChannelEditProperties` diff against `current`, so fields
/// the user did not touch are omitted (preventing `2568` errors when the caller
/// only holds a subset of `b_channel_modify_*` permissions).
///
/// Returns `(edit_props, has_edit_fields, needs_move)`.
pub(crate) fn build_channel_edit_diff(
    current: &ChannelInfo,
    input: &ChannelEditInput,
) -> Result<(ChannelEditProperties, bool, bool), SessionError> {
    let name = input.name.trim();
    if name.is_empty() {
        return Err(SessionError::InvalidParameterSize);
    }
    let mut props = ChannelEditProperties::default();
    let mut has_edit = false;

    if name != current.name {
        props.name = Some(name.to_string());
        has_edit = true;
    }

    let current_topic = current.topic.as_deref().unwrap_or("");
    if input.topic != current_topic {
        props.topic = Some(input.topic.clone());
        has_edit = true;
    }

    let current_description = current.description.as_deref().unwrap_or("");
    if input.description != current_description {
        props.description = Some(input.description.clone());
        has_edit = true;
    }

    match &input.password {
        PasswordPatch::Keep => {}
        PasswordPatch::Clear => {
            props.password = Some(String::new());
            props.has_password = Some(false);
            has_edit = true;
        }
        PasswordPatch::Set(pw) => {
            props.password = Some(pw.clone());
            props.has_password = Some(!pw.is_empty());
            has_edit = true;
        }
    }

    let current_persistence = persistence_from_info(current);
    if input.persistence != current_persistence {
        match input.persistence {
            ChannelPersistence::Permanent => {
                props.is_permanent = Some(true);
                props.is_semi_permanent = Some(false);
            }
            ChannelPersistence::SemiPermanent => {
                props.is_permanent = Some(false);
                props.is_semi_permanent = Some(true);
            }
            ChannelPersistence::Temporary => {
                props.is_permanent = Some(false);
                props.is_semi_permanent = Some(false);
            }
        }
        has_edit = true;
    }

    let current_default = current.is_default.unwrap_or(false);
    if input.is_default != current_default {
        props.is_default = Some(input.is_default);
        if input.is_default {
            props.is_permanent = Some(true);
        }
        has_edit = true;
    }

    let current_unlimited = current
        .is_max_clients_unlimited
        .unwrap_or_else(|| current.max_clients.is_none_or(|v| v < 0));
    let current_max = if current_unlimited {
        None
    } else {
        current.max_clients.filter(|&v| v >= 0)
    };
    let desired_max = input.max_clients.filter(|&v| v >= 0);
    if desired_max != current_max {
        match desired_max {
            Some(limit) => {
                props.is_max_clients_unlimited = Some(false);
                props.max_clients = Some(limit);
            }
            None => {
                props.is_max_clients_unlimited = Some(true);
                props.max_clients = Some(-1);
            }
        }
        has_edit = true;
    }

    let current_talk_power = current.needed_talk_power.unwrap_or(0);
    if input.needed_talk_power != current_talk_power {
        props.needed_talk_power = Some(input.needed_talk_power);
        has_edit = true;
    }

    let current_codec = ChannelCodecKind::from_ts_code(current.codec);
    if input.codec != current_codec {
        props.codec = Some(input.codec.to_ts_codec());
        has_edit = true;
    }

    let clamped_quality = input.codec_quality.clamp(0, 10);
    let current_quality = current.codec_quality.unwrap_or(6).clamp(0, 10);
    if clamped_quality != current_quality {
        props.codec_quality = Some(clamped_quality);
        has_edit = true;
    }

    let current_unencrypted = current.is_unencrypted.unwrap_or(false);
    if input.is_unencrypted != current_unencrypted {
        props.is_unencrypted = Some(input.is_unencrypted);
        has_edit = true;
    }

    let parent_changed = input.parent_id != current.parent_id;
    let order_changed = input.order != current.order;
    if !parent_changed && order_changed {
        props.order = Some(input.order);
        has_edit = true;
    }

    Ok((props, has_edit, parent_changed))
}

pub(crate) async fn get_channel_details(
    client: &Client,
    channel_id: u64,
) -> Result<ChannelDetailsView, SessionError> {
    let info = tsclient_rs::get_channel_info(client, channel_id)
        .await
        .map_err(admin_protocol_error)?;
    Ok(details_from_channel_info(&info))
}

pub(crate) async fn create_channel(
    client: &Client,
    input: &ChannelCreateInput,
) -> Result<u64, SessionError> {
    let props = build_channel_create_props(input)?;
    let result = tsclient_rs::create_channel(client, &props)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(cid) => {
            info!(target: "session", channel_id = *cid, parent_id = input.parent_id, "channel created");
        }
        Err(error) => {
            warn!(target: "session", operation = "create_channel", parent_id = input.parent_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn edit_channel(
    client: &Client,
    input: &ChannelEditInput,
) -> Result<(), SessionError> {
    let current = tsclient_rs::get_channel_info(client, input.channel_id)
        .await
        .map_err(admin_protocol_error)?;
    let (props, has_edit, needs_move) = build_channel_edit_diff(&current, input)?;

    if has_edit
        && let Err(error) = tsclient_rs::edit_channel(client, input.channel_id, &props)
            .await
            .map_err(admin_protocol_error)
    {
        warn!(target: "session", operation = "edit_channel", channel_id = input.channel_id, error = %error, "operation failed");
        return Err(error);
    }
    if needs_move
        && let Err(error) =
            tsclient_rs::move_channel(client, input.channel_id, input.parent_id, Some(input.order))
                .await
                .map_err(admin_protocol_error)
    {
        warn!(target: "session", operation = "edit_channel.move", channel_id = input.channel_id, parent_id = input.parent_id, error = %error, "operation failed");
        return Err(error);
    }
    info!(target: "session", channel_id = input.channel_id, has_edit, needs_move, "channel edited");
    Ok(())
}

pub(crate) async fn move_channel(
    client: &Client,
    channel_id: u64,
    parent_id: u64,
    order: Option<u64>,
) -> Result<(), SessionError> {
    if channel_id == parent_id {
        return Err(SessionError::Protocol(
            "cannot move channel under itself".into(),
        ));
    }
    let result = tsclient_rs::move_channel(client, channel_id, parent_id, order)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", channel_id, parent_id, order = ?order, "channel moved");
        }
        Err(error) => {
            warn!(target: "session", operation = "move_channel", channel_id, parent_id, error = %error, "operation failed");
        }
    }
    result
}

pub(crate) async fn delete_channel(
    client: &Client,
    channel_id: u64,
    force: bool,
) -> Result<(), SessionError> {
    let result = tsclient_rs::delete_channel(client, channel_id, force)
        .await
        .map_err(admin_protocol_error);
    match &result {
        Ok(()) => {
            info!(target: "session", channel_id, force, "channel deleted");
        }
        Err(error) => {
            warn!(target: "session", operation = "delete_channel", channel_id, force, error = %error, "operation failed");
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_channel() -> ChannelInfo {
        ChannelInfo {
            id: 42,
            parent_id: 1,
            order: 10,
            name: "Lobby".into(),
            topic: Some("Welcome".into()),
            description: Some("Main room".into()),
            password_protected: Some(true),
            is_default: Some(false),
            is_permanent: Some(true),
            is_semi_permanent: Some(false),
            codec: Some(tsclient_rs::Codec::OpusVoice as i32),
            codec_quality: Some(6),
            max_clients: Some(20),
            is_max_clients_unlimited: Some(false),
            needed_talk_power: Some(25),
            is_unencrypted: Some(false),
            ..ChannelInfo::default()
        }
    }

    fn unchanged_edit_input() -> ChannelEditInput {
        ChannelEditInput {
            channel_id: 42,
            name: "Lobby".into(),
            parent_id: 1,
            order: 10,
            topic: "Welcome".into(),
            description: "Main room".into(),
            password: PasswordPatch::Keep,
            persistence: ChannelPersistence::Permanent,
            is_default: false,
            max_clients: Some(20),
            needed_talk_power: 25,
            codec: ChannelCodecKind::OpusVoice,
            codec_quality: 6,
            is_unencrypted: false,
        }
    }

    #[test]
    fn edit_diff_emits_nothing_when_all_fields_unchanged() {
        let current = sample_channel();
        let input = unchanged_edit_input();
        let (props, has_edit, needs_move) = build_channel_edit_diff(&current, &input).unwrap();
        assert_eq!(props, ChannelEditProperties::default());
        assert!(!has_edit);
        assert!(!needs_move);
    }

    #[test]
    fn edit_diff_only_includes_modified_fields() {
        let current = sample_channel();
        let mut input = unchanged_edit_input();
        input.topic = "Updated topic".into();
        input.codec = ChannelCodecKind::OpusMusic;
        input.codec_quality = 10;

        let (props, has_edit, needs_move) = build_channel_edit_diff(&current, &input).unwrap();
        assert!(has_edit);
        assert!(!needs_move);
        assert_eq!(props.name, None);
        assert_eq!(props.description, None);
        assert_eq!(props.password, None);
        assert_eq!(props.is_permanent, None);
        assert_eq!(props.max_clients, None);
        assert_eq!(props.needed_talk_power, None);
        assert_eq!(props.topic.as_deref(), Some("Updated topic"));
        assert_eq!(props.codec, Some(tsclient_rs::Codec::OpusMusic));
        assert_eq!(props.codec_quality, Some(10));
    }

    #[test]
    fn edit_diff_handles_password_clear_and_parent_move() {
        let current = sample_channel();
        let mut input = unchanged_edit_input();
        input.password = PasswordPatch::Clear;
        input.parent_id = 9;
        input.order = 0;

        let (props, has_edit, needs_move) = build_channel_edit_diff(&current, &input).unwrap();
        assert!(has_edit);
        assert!(needs_move);
        assert_eq!(props.password.as_deref(), Some(""));
        assert_eq!(props.has_password, Some(false));
        assert_eq!(props.order, None);
    }
}
