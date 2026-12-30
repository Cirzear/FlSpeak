//! Local event sound cue identifiers, limits, and decoding.

#[cfg(feature = "audio")]
mod decode;
#[cfg(feature = "audio")]
mod ogg_opus;
#[cfg(all(test, feature = "audio"))]
mod tests;

#[cfg(feature = "audio")]
pub use decode::{CUE_EDGE_TAPER_FRAMES, decode_cue_bytes};

/// Maximum accepted custom cue file size in bytes (2 MiB).
pub const MAX_CUE_FILE_BYTES: usize = 2 * 1024 * 1024;
/// Maximum accepted cue duration in seconds.
pub const MAX_CUE_DURATION_SECS: usize = 5;
/// Maximum decoded cue length in 48 kHz frames (`48_000 * 5`).
pub const MAX_CUE_FRAMES: usize = 48_000 * MAX_CUE_DURATION_SECS;
/// Peak ceiling enforced on decoded cue PCM to prevent harsh clipping when mixed.
pub const CUE_PEAK_CEILING: f32 = 0.85;

/// Mutual-exclusion group for local sound cues.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum CueGroup {
    Connection,
    SelfChannel,
    Channel,
    ChannelAdmin,
    Chat,
    Poke,
    Microphone,
    Speaker,
    System,
    ScreenShare,
}

impl CueGroup {
    pub const ALL: [Self; 10] = [
        Self::Connection,
        Self::SelfChannel,
        Self::Channel,
        Self::ChannelAdmin,
        Self::Chat,
        Self::Poke,
        Self::Microphone,
        Self::Speaker,
        Self::System,
        Self::ScreenShare,
    ];
}

/// Built-in and user-replaceable local event sound cue identifiers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SoundCueKind {
    // 1. Connection
    Connect,
    ConnectFailed,
    Disconnect,
    ConnectionLost,
    ServerEdited,
    ServerError,
    InsufficientPermissions,
    // 2. Self channel
    ChannelSwitched,
    SelfMoved,
    SelfKickedChannel,
    SelfKickedServer,
    SelfBanned,
    // 3. Channel peers
    ChannelJoin,
    ChannelLeave,
    PeerMovedIn,
    PeerMovedOut,
    PeerConnectionLost,
    PeerKickedChannel,
    PeerKickedChannelIn,
    PeerKickedServer,
    PeerBanned,
    OtherChannelJoin,
    OtherChannelLeave,
    // 4. Channel admin
    ChannelCreated,
    ChannelEdited,
    ChannelEditedOther,
    ChannelDeleted,
    ChannelMoved,
    // 5. Chat
    ChannelChatReceive,
    ChannelChatSend,
    ServerChatReceive,
    ServerChatSend,
    DmReceive,
    DmSend,
    // 6. Poke
    Poke,
    // 7. Microphone & talk
    MicUnmute,
    MicMute,
    PttStart,
    PttStop,
    TalkPowerGranted,
    TalkPowerRevoked,
    TalkPowerRequested,
    AwayOn,
    AwayOff,
    // 8. Speaker
    SpeakerUnmute,
    SpeakerMute,
    // 9. System (groups, recording & file transfer)
    GroupAssigned,
    GroupRemoved,
    ChannelGroupChanged,
    PeerRecordingStart,
    PeerRecordingStop,
    PeerRecordingInChannel,
    FileTransferComplete,
    FileTransferFailed,
    // 10. Screen share
    StreamStart,
    StreamJoin,
    StreamStop,
}

impl SoundCueKind {
    pub const ALL: [Self; 57] = [
        Self::Connect,
        Self::ConnectFailed,
        Self::Disconnect,
        Self::ConnectionLost,
        Self::ServerEdited,
        Self::ServerError,
        Self::InsufficientPermissions,
        Self::ChannelSwitched,
        Self::SelfMoved,
        Self::SelfKickedChannel,
        Self::SelfKickedServer,
        Self::SelfBanned,
        Self::ChannelJoin,
        Self::ChannelLeave,
        Self::PeerMovedIn,
        Self::PeerMovedOut,
        Self::PeerConnectionLost,
        Self::PeerKickedChannel,
        Self::PeerKickedChannelIn,
        Self::PeerKickedServer,
        Self::PeerBanned,
        Self::OtherChannelJoin,
        Self::OtherChannelLeave,
        Self::ChannelCreated,
        Self::ChannelEdited,
        Self::ChannelEditedOther,
        Self::ChannelDeleted,
        Self::ChannelMoved,
        Self::ChannelChatReceive,
        Self::ChannelChatSend,
        Self::ServerChatReceive,
        Self::ServerChatSend,
        Self::DmReceive,
        Self::DmSend,
        Self::Poke,
        Self::MicUnmute,
        Self::MicMute,
        Self::PttStart,
        Self::PttStop,
        Self::TalkPowerGranted,
        Self::TalkPowerRevoked,
        Self::TalkPowerRequested,
        Self::AwayOn,
        Self::AwayOff,
        Self::SpeakerUnmute,
        Self::SpeakerMute,
        Self::GroupAssigned,
        Self::GroupRemoved,
        Self::ChannelGroupChanged,
        Self::PeerRecordingStart,
        Self::PeerRecordingStop,
        Self::PeerRecordingInChannel,
        Self::FileTransferComplete,
        Self::FileTransferFailed,
        Self::StreamStart,
        Self::StreamJoin,
        Self::StreamStop,
    ];

    pub const fn id(self) -> &'static str {
        match self {
            Self::Connect => "connect",
            Self::ConnectFailed => "connect_failed",
            Self::Disconnect => "disconnect",
            Self::ConnectionLost => "connection_lost",
            Self::ServerEdited => "server_edited",
            Self::ServerError => "server_error",
            Self::InsufficientPermissions => "insufficient_permissions",
            Self::ChannelSwitched => "channel_switched",
            Self::SelfMoved => "self_moved",
            Self::SelfKickedChannel => "self_kicked_channel",
            Self::SelfKickedServer => "self_kicked_server",
            Self::SelfBanned => "self_banned",
            Self::ChannelJoin => "channel_join",
            Self::ChannelLeave => "channel_leave",
            Self::PeerMovedIn => "peer_moved_in",
            Self::PeerMovedOut => "peer_moved_out",
            Self::PeerConnectionLost => "peer_connection_lost",
            Self::PeerKickedChannel => "peer_kicked_channel",
            Self::PeerKickedChannelIn => "peer_kicked_channel_in",
            Self::PeerKickedServer => "peer_kicked_server",
            Self::PeerBanned => "peer_banned",
            Self::OtherChannelJoin => "other_channel_join",
            Self::OtherChannelLeave => "other_channel_leave",
            Self::ChannelCreated => "channel_created",
            Self::ChannelEdited => "channel_edited",
            Self::ChannelEditedOther => "channel_edited_other",
            Self::ChannelDeleted => "channel_deleted",
            Self::ChannelMoved => "channel_moved",
            Self::ChannelChatReceive => "channel_chat_receive",
            Self::ChannelChatSend => "channel_chat_send",
            Self::ServerChatReceive => "server_chat_receive",
            Self::ServerChatSend => "server_chat_send",
            Self::DmReceive => "dm_receive",
            Self::DmSend => "dm_send",
            Self::Poke => "poke",
            Self::MicUnmute => "mic_unmute",
            Self::MicMute => "mic_mute",
            Self::PttStart => "ptt_start",
            Self::PttStop => "ptt_stop",
            Self::TalkPowerGranted => "talk_power_granted",
            Self::TalkPowerRevoked => "talk_power_revoked",
            Self::TalkPowerRequested => "talk_power_requested",
            Self::AwayOn => "away_on",
            Self::AwayOff => "away_off",
            Self::SpeakerUnmute => "speaker_unmute",
            Self::SpeakerMute => "speaker_mute",
            Self::GroupAssigned => "group_assigned",
            Self::GroupRemoved => "group_removed",
            Self::ChannelGroupChanged => "channel_group_changed",
            Self::PeerRecordingStart => "peer_recording_start",
            Self::PeerRecordingStop => "peer_recording_stop",
            Self::PeerRecordingInChannel => "peer_recording_in_channel",
            Self::FileTransferComplete => "file_transfer_complete",
            Self::FileTransferFailed => "file_transfer_failed",
            Self::StreamStart => "stream_start",
            Self::StreamJoin => "stream_join",
            Self::StreamStop => "stream_stop",
        }
    }

    pub fn from_id(id: &str) -> Option<Self> {
        match id {
            "connect" => Some(Self::Connect),
            "connect_failed" => Some(Self::ConnectFailed),
            "disconnect" => Some(Self::Disconnect),
            "connection_lost" => Some(Self::ConnectionLost),
            "server_edited" => Some(Self::ServerEdited),
            "server_error" => Some(Self::ServerError),
            "insufficient_permissions" => Some(Self::InsufficientPermissions),
            "channel_switched" => Some(Self::ChannelSwitched),
            "self_moved" => Some(Self::SelfMoved),
            "self_kicked_channel" => Some(Self::SelfKickedChannel),
            "self_kicked_server" => Some(Self::SelfKickedServer),
            "self_banned" => Some(Self::SelfBanned),
            "channel_join" => Some(Self::ChannelJoin),
            "channel_leave" => Some(Self::ChannelLeave),
            "peer_moved_in" => Some(Self::PeerMovedIn),
            "peer_moved_out" => Some(Self::PeerMovedOut),
            "peer_connection_lost" => Some(Self::PeerConnectionLost),
            "peer_kicked_channel" => Some(Self::PeerKickedChannel),
            "peer_kicked_channel_in" => Some(Self::PeerKickedChannelIn),
            "peer_kicked_server" => Some(Self::PeerKickedServer),
            "peer_banned" => Some(Self::PeerBanned),
            "other_channel_join" => Some(Self::OtherChannelJoin),
            "other_channel_leave" => Some(Self::OtherChannelLeave),
            "channel_created" => Some(Self::ChannelCreated),
            "channel_edited" => Some(Self::ChannelEdited),
            "channel_edited_other" => Some(Self::ChannelEditedOther),
            "channel_deleted" => Some(Self::ChannelDeleted),
            "channel_moved" => Some(Self::ChannelMoved),
            "channel_chat_receive" => Some(Self::ChannelChatReceive),
            "channel_chat_send" => Some(Self::ChannelChatSend),
            "server_chat_receive" => Some(Self::ServerChatReceive),
            "server_chat_send" => Some(Self::ServerChatSend),
            "dm_receive" => Some(Self::DmReceive),
            "dm_send" => Some(Self::DmSend),
            "poke" => Some(Self::Poke),
            "mic_unmute" => Some(Self::MicUnmute),
            "mic_mute" => Some(Self::MicMute),
            "ptt_start" => Some(Self::PttStart),
            "ptt_stop" => Some(Self::PttStop),
            "talk_power_granted" => Some(Self::TalkPowerGranted),
            "talk_power_revoked" => Some(Self::TalkPowerRevoked),
            "talk_power_requested" => Some(Self::TalkPowerRequested),
            "away_on" => Some(Self::AwayOn),
            "away_off" => Some(Self::AwayOff),
            "speaker_unmute" => Some(Self::SpeakerUnmute),
            "speaker_mute" => Some(Self::SpeakerMute),
            "group_assigned" => Some(Self::GroupAssigned),
            "group_removed" => Some(Self::GroupRemoved),
            "channel_group_changed" => Some(Self::ChannelGroupChanged),
            "peer_recording_start" => Some(Self::PeerRecordingStart),
            "peer_recording_stop" => Some(Self::PeerRecordingStop),
            "peer_recording_in_channel" => Some(Self::PeerRecordingInChannel),
            "file_transfer_complete" => Some(Self::FileTransferComplete),
            "file_transfer_failed" => Some(Self::FileTransferFailed),
            "stream_start" => Some(Self::StreamStart),
            "stream_join" => Some(Self::StreamJoin),
            "stream_stop" => Some(Self::StreamStop),
            _ => None,
        }
    }

    pub const fn has_builtin(self) -> bool {
        matches!(
            self,
            Self::Connect
                | Self::Disconnect
                | Self::ChannelJoin
                | Self::ChannelLeave
                | Self::Poke
                | Self::DmReceive
                | Self::MicUnmute
                | Self::MicMute
                | Self::SpeakerUnmute
                | Self::SpeakerMute
                | Self::StreamStart
                | Self::StreamJoin
                | Self::StreamStop
        )
    }

    pub const fn group(self) -> CueGroup {
        match self {
            Self::Connect
            | Self::ConnectFailed
            | Self::Disconnect
            | Self::ConnectionLost
            | Self::ServerEdited
            | Self::ServerError
            | Self::InsufficientPermissions => CueGroup::Connection,
            Self::ChannelSwitched
            | Self::SelfMoved
            | Self::SelfKickedChannel
            | Self::SelfKickedServer
            | Self::SelfBanned => CueGroup::SelfChannel,
            Self::ChannelJoin
            | Self::ChannelLeave
            | Self::PeerMovedIn
            | Self::PeerMovedOut
            | Self::PeerConnectionLost
            | Self::PeerKickedChannel
            | Self::PeerKickedChannelIn
            | Self::PeerKickedServer
            | Self::PeerBanned
            | Self::OtherChannelJoin
            | Self::OtherChannelLeave => CueGroup::Channel,
            Self::ChannelCreated
            | Self::ChannelEdited
            | Self::ChannelEditedOther
            | Self::ChannelDeleted
            | Self::ChannelMoved => CueGroup::ChannelAdmin,
            Self::ChannelChatReceive
            | Self::ChannelChatSend
            | Self::ServerChatReceive
            | Self::ServerChatSend
            | Self::DmReceive
            | Self::DmSend => CueGroup::Chat,
            Self::Poke => CueGroup::Poke,
            Self::MicUnmute
            | Self::MicMute
            | Self::PttStart
            | Self::PttStop
            | Self::TalkPowerGranted
            | Self::TalkPowerRevoked
            | Self::TalkPowerRequested
            | Self::AwayOn
            | Self::AwayOff => CueGroup::Microphone,
            Self::SpeakerUnmute | Self::SpeakerMute => CueGroup::Speaker,
            Self::GroupAssigned
            | Self::GroupRemoved
            | Self::ChannelGroupChanged
            | Self::PeerRecordingStart
            | Self::PeerRecordingStop
            | Self::PeerRecordingInChannel
            | Self::FileTransferComplete
            | Self::FileTransferFailed => CueGroup::System,
            Self::StreamStart | Self::StreamJoin | Self::StreamStop => CueGroup::ScreenShare,
        }
    }
}

/// Errors produced when validating or decoding sound cue audio data.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum CueDecodeError {
    #[error("sound cue exceeds maximum file size ({size} > {max} bytes)")]
    TooLarge { size: usize, max: usize },

    #[error("sound cue exceeds maximum duration of {max_secs} seconds")]
    TooLong { max_secs: usize },

    #[error("unsupported or invalid sound cue format: {0}")]
    UnsupportedFormat(String),
}

#[cfg(test)]
mod pure_tests {
    use super::*;

    #[test]
    fn sound_cue_ids_round_trip_and_cover_ten_groups() {
        assert_eq!(CueGroup::ALL.len(), 10);
        assert_eq!(SoundCueKind::ALL.len(), 57);
        let mut seen = std::collections::HashSet::new();
        let mut builtins = 0usize;
        for cue in SoundCueKind::ALL {
            assert!(seen.insert(cue.id()), "duplicate cue id: {}", cue.id());
            assert_eq!(SoundCueKind::from_id(cue.id()), Some(cue));
            if cue.has_builtin() {
                builtins += 1;
            }
        }
        assert_eq!(builtins, 13);
        assert_eq!(SoundCueKind::from_id("unknown_cue"), None);
        assert_eq!(SoundCueKind::Connect.group(), CueGroup::Connection);
        assert_eq!(SoundCueKind::ChannelSwitched.group(), CueGroup::SelfChannel);
        assert_eq!(SoundCueKind::ChannelJoin.group(), CueGroup::Channel);
        assert_eq!(SoundCueKind::ChannelCreated.group(), CueGroup::ChannelAdmin);
        assert_eq!(SoundCueKind::DmReceive.group(), CueGroup::Chat);
        assert_eq!(SoundCueKind::Poke.group(), CueGroup::Poke);
        assert_eq!(SoundCueKind::PttStart.group(), CueGroup::Microphone);
        assert_eq!(SoundCueKind::SpeakerMute.group(), CueGroup::Speaker);
        assert_eq!(SoundCueKind::GroupAssigned.group(), CueGroup::System);
        assert_eq!(SoundCueKind::StreamStart.group(), CueGroup::ScreenShare);
    }
}
