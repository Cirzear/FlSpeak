//! High-frequency TeamSpeak 3 / 6 administration operations.
//!
//! All calls are executed serially inside the session actor with unified
//! `connection_epoch` validation and structured TS3 error code mapping.

pub mod channels;
pub mod clients;
pub mod groups;
pub mod server;

use crate::{GroupKind, SessionError};

/// 3-state password update semantics for channel and virtual server editing.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub enum PasswordPatch {
    #[default]
    Keep,
    Clear,
    Set(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ChannelPersistence {
    #[default]
    Temporary,
    SemiPermanent,
    Permanent,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ChannelCodecKind {
    SpeexNarrowband,
    SpeexWideband,
    SpeexUltraWideband,
    CeltMono,
    #[default]
    OpusVoice,
    OpusMusic,
}

impl ChannelCodecKind {
    pub(crate) fn from_ts_code(code: Option<i32>) -> Self {
        match code.and_then(tsclient_rs::Codec::from_code) {
            Some(tsclient_rs::Codec::SpeexNarrowband) => Self::SpeexNarrowband,
            Some(tsclient_rs::Codec::SpeexWideband) => Self::SpeexWideband,
            Some(tsclient_rs::Codec::SpeexUltraWideband) => Self::SpeexUltraWideband,
            Some(tsclient_rs::Codec::CeltMono) => Self::CeltMono,
            Some(tsclient_rs::Codec::OpusMusic) => Self::OpusMusic,
            Some(tsclient_rs::Codec::OpusVoice) | None => Self::OpusVoice,
        }
    }

    pub(crate) fn to_ts_codec(self) -> tsclient_rs::Codec {
        match self {
            Self::SpeexNarrowband => tsclient_rs::Codec::SpeexNarrowband,
            Self::SpeexWideband => tsclient_rs::Codec::SpeexWideband,
            Self::SpeexUltraWideband => tsclient_rs::Codec::SpeexUltraWideband,
            Self::CeltMono => tsclient_rs::Codec::CeltMono,
            Self::OpusVoice => tsclient_rs::Codec::OpusVoice,
            Self::OpusMusic => tsclient_rs::Codec::OpusMusic,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChannelDetailsView {
    pub id: u64,
    pub parent_id: u64,
    pub order: u64,
    pub name: String,
    pub topic: String,
    pub description: String,
    pub has_password: bool,
    pub persistence: ChannelPersistence,
    pub is_default: bool,
    pub max_clients: i32,
    pub max_clients_unlimited: bool,
    pub needed_talk_power: i32,
    pub codec: ChannelCodecKind,
    pub codec_quality: i32,
    pub is_unencrypted: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChannelCreateInput {
    pub name: String,
    pub parent_id: u64,
    pub order: Option<u64>,
    pub topic: String,
    pub description: String,
    pub password: Option<String>,
    pub persistence: ChannelPersistence,
    pub is_default: bool,
    /// `None` means unlimited.
    pub max_clients: Option<i32>,
    pub needed_talk_power: i32,
    pub codec: ChannelCodecKind,
    pub codec_quality: i32,
    pub is_unencrypted: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChannelEditInput {
    pub channel_id: u64,
    pub name: String,
    pub parent_id: u64,
    pub order: u64,
    pub topic: String,
    pub description: String,
    pub password: PasswordPatch,
    pub persistence: ChannelPersistence,
    pub is_default: bool,
    /// `None` means unlimited.
    pub max_clients: Option<i32>,
    pub needed_talk_power: i32,
    pub codec: ChannelCodecKind,
    pub codec_quality: i32,
    pub is_unencrypted: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ServerHostMessageMode {
    #[default]
    None,
    Log,
    Modal,
    ModalQuit,
}

impl ServerHostMessageMode {
    pub(crate) fn from_ts_code(code: Option<i32>) -> Self {
        match code.and_then(tsclient_rs::HostMessageMode::from_code) {
            Some(tsclient_rs::HostMessageMode::Log) => Self::Log,
            Some(tsclient_rs::HostMessageMode::Modal) => Self::Modal,
            Some(tsclient_rs::HostMessageMode::ModalQuit) => Self::ModalQuit,
            Some(tsclient_rs::HostMessageMode::None) | None => Self::None,
        }
    }

    pub(crate) fn to_ts_mode(self) -> tsclient_rs::HostMessageMode {
        match self {
            Self::None => tsclient_rs::HostMessageMode::None,
            Self::Log => tsclient_rs::HostMessageMode::Log,
            Self::Modal => tsclient_rs::HostMessageMode::Modal,
            Self::ModalQuit => tsclient_rs::HostMessageMode::ModalQuit,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerDetailsView {
    pub name: String,
    pub welcome_message: String,
    pub max_clients: u32,
    pub has_password: bool,
    pub host_message: String,
    pub host_message_mode: ServerHostMessageMode,
    pub host_banner_url: String,
    pub host_banner_gfx_url: String,
    pub host_button_tooltip: String,
    pub needed_identity_security_level: u32,
    pub default_server_group: Option<u64>,
    pub default_channel_group: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServerEditInput {
    pub name: String,
    pub welcome_message: String,
    pub max_clients: u32,
    pub password: PasswordPatch,
    pub host_message: String,
    pub host_message_mode: ServerHostMessageMode,
    pub host_banner_url: String,
    pub host_banner_gfx_url: String,
    pub host_button_tooltip: String,
    pub needed_identity_security_level: u32,
    pub default_server_group: Option<u64>,
    pub default_channel_group: Option<u64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BanEntryView {
    pub id: u64,
    pub ip: String,
    pub name: String,
    pub uid: String,
    pub last_nickname: String,
    pub created_at_ms: Option<i64>,
    /// Duration in milliseconds; 0 means permanent.
    pub duration_ms: u64,
    pub invoker_name: String,
    pub invoker_uid: String,
    pub reason: String,
    pub enforcements: u64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BanAddInput {
    pub ip: Option<String>,
    pub name: Option<String>,
    pub uid: Option<String>,
    /// Duration in seconds; 0 means permanent.
    pub duration_seconds: u64,
    pub reason: String,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PrivilegeKeyKind {
    ServerGroup,
    ChannelGroup,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrivilegeKeyView {
    pub token: String,
    pub kind: PrivilegeKeyKind,
    pub group_id: u64,
    pub channel_id: Option<u64>,
    pub description: String,
    pub created_at_ms: Option<i64>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PrivilegeKeyCreateInput {
    pub kind: PrivilegeKeyKind,
    pub group_id: u64,
    pub channel_id: Option<u64>,
    pub description: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AdminGroupView {
    pub id: u64,
    pub name: String,
    pub kind: GroupKind,
    pub icon_id: Option<u32>,
    pub sort_id: i32,
    pub save_db: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct AdminGroupsView {
    pub server_groups: Vec<AdminGroupView>,
    pub channel_groups: Vec<AdminGroupView>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GroupMemberView {
    pub database_id: u64,
    pub nickname: String,
    pub uid: String,
    pub channel_id: Option<u64>,
}

/// Validates that a mutation command targets the active connection epoch.
pub(crate) fn check_epoch(
    command_epoch: u64,
    current_epoch: u64,
    operation: &'static str,
) -> Result<(), SessionError> {
    if command_epoch != current_epoch {
        tracing::warn!(
            target: "session",
            op = operation,
            code = "stale_epoch",
            command_epoch,
            current_epoch,
            "admin command rejected: connection epoch mismatch"
        );
        return Err(SessionError::ConnectionChanged);
    }
    Ok(())
}

/// Maps TeamSpeak server error codes from admin commands to structured `SessionError` variants.
pub(crate) fn admin_protocol_error(error: tsclient_rs::Error) -> SessionError {
    use tsclient_rs::ErrorCode;

    if let tsclient_rs::Error::ServerError { ref id, .. } = error {
        match id.as_str() {
            "2568" | "2569" | "2570" | "2572" => return SessionError::AdminPermissionDenied,
            "770" | "771" => return SessionError::ChannelNameInUse,
            "772" | "777" => return SessionError::ChannelNotEmpty,
            "773" => return SessionError::ChannelCannotDeleteDefault,
            "768" => return SessionError::ChannelNotFound,
            "2567" => return SessionError::GroupNotEmpty,
            "1282" => return SessionError::DuplicateEntry,
            _ => {}
        }
    }

    if error.is_server_error_code(ErrorCode::PermissionsClientInsufficient)
        || error.is_server_error_code(ErrorCode::PermissionsInsufficientGroupPower)
        || error.is_server_error_code(ErrorCode::PermissionsInsufficientPermissionPower)
        || error.is_server_error_code(ErrorCode::Permissions)
    {
        SessionError::AdminPermissionDenied
    } else if error.is_server_error_code(ErrorCode::ChannelNameInUse)
        || error.is_server_error_code(ErrorCode::ChannelAlreadyIn)
    {
        SessionError::ChannelNameInUse
    } else if error.is_server_error_code(ErrorCode::ChannelNotEmpty) {
        SessionError::ChannelNotEmpty
    } else if error.is_server_error_code(ErrorCode::ChannelCanNotDeleteDefault) {
        SessionError::ChannelCannotDeleteDefault
    } else if error.is_server_error_code(ErrorCode::ChannelInvalidID) {
        SessionError::ChannelNotFound
    } else if error.is_server_error_code(ErrorCode::PermissionsGroupNotEmpty) {
        SessionError::GroupNotEmpty
    } else if error.is_server_error_code(ErrorCode::DatabaseDuplicateEntry) {
        SessionError::DuplicateEntry
    } else {
        crate::channel_tools::protocol_error(error)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn server_err(code: &str, msg: &str) -> tsclient_rs::Error {
        tsclient_rs::Error::ServerError {
            id: code.to_string(),
            server_message: msg.to_string(),
            extra_message: None,
            failed_permission_id: None,
            failed_permission: None,
        }
    }

    #[test]
    fn check_epoch_rejects_mismatched_connection_epoch() {
        assert!(check_epoch(5, 5, "test_op").is_ok());
        assert!(matches!(
            check_epoch(4, 5, "test_op"),
            Err(SessionError::ConnectionChanged)
        ));
    }

    #[test]
    fn admin_protocol_error_maps_ts3_admin_codes() {
        assert!(matches!(
            admin_protocol_error(server_err("2568", "insufficient client permissions")),
            SessionError::AdminPermissionDenied
        ));
        assert!(matches!(
            admin_protocol_error(server_err("770", "already in channel")),
            SessionError::ChannelNameInUse
        ));
        assert!(matches!(
            admin_protocol_error(server_err("771", "channel name is already in use")),
            SessionError::ChannelNameInUse
        ));
        assert!(matches!(
            admin_protocol_error(server_err("772", "channel not empty")),
            SessionError::ChannelNotEmpty
        ));
        assert!(matches!(
            admin_protocol_error(server_err("777", "channel not empty")),
            SessionError::ChannelNotEmpty
        ));
        assert!(matches!(
            admin_protocol_error(server_err("773", "cannot delete default channel")),
            SessionError::ChannelCannotDeleteDefault
        ));
        assert!(matches!(
            admin_protocol_error(server_err("768", "invalid channelID")),
            SessionError::ChannelNotFound
        ));
        assert!(matches!(
            admin_protocol_error(server_err("2567", "group is not empty")),
            SessionError::GroupNotEmpty
        ));
        assert!(matches!(
            admin_protocol_error(server_err("1282", "duplicate entry")),
            SessionError::DuplicateEntry
        ));
    }
}
