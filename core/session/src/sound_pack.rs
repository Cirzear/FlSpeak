//! TeamSpeak 3 sound pack (`.ts3_soundpack` / `.zip`) parser, validator, and atomic installer.

use std::collections::{BTreeMap, HashMap};
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use audio::cues::{MAX_CUE_FILE_BYTES, SoundCueKind, decode_cue_bytes};
use zip::ZipArchive;

use crate::SessionError;
use crate::settings::SoundPackMeta;
use crate::settings::secrets::write_atomic_0600;
use crate::sound_cues::{is_safe_cue_filename, sound_cues_dir};

/// Maximum accepted sound pack archive size (64 MiB).
pub const MAX_SOUND_PACK_ARCHIVE_BYTES: usize = 64 * 1024 * 1024;
/// Maximum number of ZIP entries scanned in a sound pack archive.
pub const MAX_SOUND_PACK_ENTRIES: usize = 512;
/// Subdirectory under `<store_dir>/sound_cues/` holding the active imported sound pack.
pub const ACTIVE_PACK_DIR_NAME: &str = "active_pack";

const MAX_INI_BYTES: usize = 1024 * 1024;
const MAX_SKIPPED_DETAILS: usize = 32;

/// User-facing summary returned after importing a TeamSpeak 3 sound pack.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SoundPackImportReport {
    pub pack: SoundPackMeta,
    pub imported_count: u32,
    pub skipped_tts_count: u32,
    pub skipped_invalid_count: u32,
    pub skipped_details: Vec<String>,
}

/// Result produced by the blocking import worker before the actor commits settings.
#[derive(Debug, Clone)]
pub struct SoundPackImportOutcome {
    pub pack_files: BTreeMap<String, String>,
    pub report: SoundPackImportReport,
}

/// Returns the directory holding the active imported TS3 sound pack files.
pub fn active_pack_dir(store_path: &Path) -> PathBuf {
    sound_cues_dir(store_path).join(ACTIVE_PACK_DIR_NAME)
}

/// Removes the active sound pack directory if it exists.
pub fn remove_active_pack_dir(store_path: &Path) -> Result<(), SessionError> {
    let dir = active_pack_dir(store_path);
    match std::fs::remove_dir_all(&dir) {
        Ok(()) => Ok(()),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(err) => Err(SessionError::Storage(format!(
            "failed to remove active sound pack directory: {err}"
        ))),
    }
}

/// Ordered TS3 `settings.ini` `[soundfiles]` keys for each FlSpeak cue kind.
///
/// Covers official TeamSpeak 3 Client `settings.ini` keys (`YOU_*`, `SOUND_*`, `STATUS_*`,
/// `OTHER_*`, `SPECIAL_*`, `CHAT_*`, `CLIENT_*`, `CHANNEL_*`, `SERVER_*`, `CONNECTION_*`)
/// as well as alternate/custom soundpack key aliases.
pub fn ts3_keys_for_cue(kind: SoundCueKind) -> &'static [&'static str] {
    match kind {
        SoundCueKind::Connect => &["CONNECTION_CONNECTED"],
        SoundCueKind::ConnectFailed => &["CONNECTION_FAILED_TO_CONNECT"],
        SoundCueKind::Disconnect => &["CONNECTION_DISCONNECTED"],
        SoundCueKind::ConnectionLost => &["CONNECTION_LOST_CONNECTION"],
        SoundCueKind::ServerEdited => &["SERVER_EDITED_BY_OTHER", "SERVER_EDITED_BY_YOU"],
        SoundCueKind::ServerError => &["SERVER_ERROR"],
        SoundCueKind::InsufficientPermissions => &["SERVER_INSUFFICIENT_PERMISSIONS"],
        SoundCueKind::ChannelSwitched => &["YOU_SWITCHED_CHANNEL", "CHANNEL_SWITCHED"],
        SoundCueKind::SelfMoved => &[
            "YOU_WERE_MOVED_TO_DIFFERENT_CHANNEL",
            "CLIENT_WAS_MOVED_BY_OTHER",
            "CLIENT_MOVED_BY_OTHER",
        ],
        SoundCueKind::SelfKickedChannel => &[
            "YOU_WERE_KICKED_FROM_CHANNEL",
            "CLIENT_WAS_KICKED_FROM_CHANNEL",
        ],
        SoundCueKind::SelfKickedServer => &[
            "YOU_WERE_KICKED_FROM_SERVER",
            "CLIENT_WAS_KICKED_FROM_SERVER",
        ],
        SoundCueKind::SelfBanned => &["YOU_WERE_BANNED", "CLIENT_WAS_BANNED"],
        SoundCueKind::ChannelJoin => &[
            "CLIENT_CONNECTION_CONNECTED_CURRENT_CHANNEL",
            "CLIENT_SWITCHED_TO_CURRENT_CHANNEL_APPEARS",
            "CLIENT_SWITCHED_TO_CURRENT_CHANNEL_STAYS",
            "CLIENT_MOVED_TO_CURRENT_CHANNEL",
        ],
        SoundCueKind::ChannelLeave => &[
            "CLIENT_CONNECTION_DISCONNECTED_CURRENT_CHANNEL",
            "CLIENT_SWITCHED_FROM_CURRENT_CHANNEL_DISAPPEARS",
            "CLIENT_SWITCHED_FROM_CURRENT_CHANNEL_STAYS",
        ],
        SoundCueKind::PeerMovedIn => &[
            "CLIENT_MOVED_TO_CURRENT_CHANNEL_APPEARS",
            "CLIENT_MOVED_TO_CURRENT_CHANNEL_STAYS",
            "CLIENT_MOVED_TO_CURRENT_CHANNEL",
        ],
        SoundCueKind::PeerMovedOut => &[
            "CLIENT_MOVED_FROM_CURRENT_CHANNEL_DISAPPEARS",
            "CLIENT_MOVED_FROM_CURRENT_CHANNEL_STAYS",
            "CLIENT_MOVED_FROM_CURRENT_CHANNEL",
        ],
        SoundCueKind::PeerConnectionLost => &[
            "CLIENT_CONNECTION_LOST_CONNECTION_CURRENT_CHANNEL",
            "CLIENT_CONNECTION_LOST_CONNECTION_SERVER",
        ],
        SoundCueKind::PeerKickedChannel => &[
            "CLIENT_WAS_KICKED_FROM_CHANNEL_FROM_CURRENT_CHANNEL_DISAPPEARS",
            "CLIENT_WAS_KICKED_FROM_CHANNEL_FROM_CURRENT_CHANNEL_STAYS",
        ],
        SoundCueKind::PeerKickedChannelIn => &[
            "CLIENT_WAS_KICKED_FROM_CHANNEL_TO_CURRENT_CHANNEL_APPEARS",
            "CLIENT_WAS_KICKED_FROM_CHANNEL_TO_CURRENT_CHANNEL_STAYS",
        ],
        SoundCueKind::PeerKickedServer => &[
            "CLIENT_WAS_KICKED_FROM_SERVER_CURRENT_CHANNEL",
            "CLIENT_WAS_KICKED_FROM_SERVER_FROM_CURRENT_CHANNEL_DISAPPEARS",
            "CLIENT_WAS_KICKED_FROM_SERVER_SERVER",
        ],
        SoundCueKind::PeerBanned => &[
            "CLIENT_WAS_BANNED_CURRENT_CHANNEL",
            "CLIENT_WAS_BANNED_FROM_CURRENT_CHANNEL_DISAPPEARS",
            "CLIENT_WAS_BANNED_SERVER",
        ],
        SoundCueKind::OtherChannelJoin => &[
            "CLIENT_CONNECTION_CONNECTED_SERVER",
            "CLIENT_SWITCHED_TO_OTHER_CHANNEL_APPEARS",
            "CLIENT_SWITCHED_TO_OTHER_CHANNEL_STAYS",
        ],
        SoundCueKind::OtherChannelLeave => &[
            "CLIENT_CONNECTION_DISCONNECTED_SERVER",
            "CLIENT_SWITCHED_FROM_OTHER_CHANNEL_DISAPPEARS",
            "CLIENT_SWITCHED_FROM_OTHER_CHANNEL_STAYS",
        ],
        SoundCueKind::ChannelCreated => &["CHANNEL_CREATED_BY_OTHER", "CHANNEL_CREATED_BY_YOU"],
        SoundCueKind::ChannelEdited => &[
            "CHANNEL_EDITED_CURRENT_BY_OTHER",
            "CHANNEL_EDITED_CURRENT_BY_YOU",
        ],
        SoundCueKind::ChannelEditedOther => &[
            "CHANNEL_EDITED_OTHER_BY_OTHER",
            "CHANNEL_EDITED_OTHER_BY_YOU",
            "CHANNEL_EDITED_OTHER_BY_SERVER",
        ],
        SoundCueKind::ChannelDeleted => &[
            "CHANNEL_DELETED_BY_OTHER",
            "CHANNEL_DELETED_BY_YOU",
            "CHANNEL_DELETED_BY_SERVER",
        ],
        SoundCueKind::ChannelMoved => &["CHANNEL_MOVED_BY_OTHER", "CHANNEL_MOVED_BY_YOU"],
        SoundCueKind::ChannelChatReceive => &[
            "CHAT_RECEIVED_MESSAGE_CHANNEL",
            "CHAT_MESSAGE_RECEIVED_CHANNEL",
        ],
        SoundCueKind::ChannelChatSend => {
            &["CHAT_SENT_MESSAGE_CHANNEL", "CHAT_MESSAGE_SENT_CHANNEL"]
        }
        SoundCueKind::ServerChatReceive => &[
            "CHAT_RECEIVED_MESSAGE_SERVER",
            "CHAT_MESSAGE_RECEIVED_SERVER",
        ],
        SoundCueKind::ServerChatSend => &["CHAT_SENT_MESSAGE_SERVER", "CHAT_MESSAGE_SENT_SERVER"],
        SoundCueKind::DmReceive => &[
            "CHAT_RECEIVED_MESSAGE_CLIENT",
            "CHAT_MESSAGE_RECEIVED_CURRENT",
            "CHAT_MESSAGE_RECEIVED_OTHER",
        ],
        SoundCueKind::DmSend => &["CHAT_SENT_MESSAGE_CLIENT", "CHAT_MESSAGE_SENT"],
        SoundCueKind::Poke => &["OTHER_RECEIVED_POKE", "CLIENT_POKE_RECEIVED"],
        SoundCueKind::MicUnmute => &["SOUND_CAPTURE_UNMUTED", "CAPTURE_UNMUTED"],
        SoundCueKind::MicMute => &["SOUND_CAPTURE_MUTED", "CAPTURE_MUTED"],
        SoundCueKind::PttStart => &["SPECIAL_MIC_CLICK_SELF_ON", "TALKING_START"],
        SoundCueKind::PttStop => &["SPECIAL_MIC_CLICK_SELF_OFF", "TALKING_STOP"],
        SoundCueKind::TalkPowerGranted => &["YOU_WERE_GRANTED_TALK_POWER", "TALKPOWER_GRANTED"],
        SoundCueKind::TalkPowerRevoked => &["YOU_WERE_REVOKED_TALK_POWER", "TALKPOWER_REVOKED"],
        SoundCueKind::TalkPowerRequested => &["CLIENT_REQUESTED_TALK_POWER"],
        SoundCueKind::AwayOn => &["STATUS_SET_AWAY", "AWAY_ACTIVATED"],
        SoundCueKind::AwayOff => &["STATUS_SET_PRESENT", "AWAY_DEACTIVATED"],
        SoundCueKind::SpeakerUnmute => &["SOUND_PLAYBACK_UNMUTED", "PLAYBACK_UNMUTED"],
        SoundCueKind::SpeakerMute => &["SOUND_PLAYBACK_MUTED", "PLAYBACK_MUTED"],
        SoundCueKind::GroupAssigned => &[
            "YOU_SERVERGROUP_ADDED_BY_USER",
            "YOU_SERVERGROUP_ADDED_BY_SERVER",
            "SERVERGROUP_ASSIGNED_BY_OTHER",
            "SERVERGROUP_ASSIGNED_BY_YOU",
        ],
        SoundCueKind::GroupRemoved => &[
            "YOU_SERVERGROUP_REMOVED_BY_USER",
            "YOU_SERVERGROUP_REMOVED_BY_SERVER",
            "SERVERGROUP_REVOKED_BY_OTHER",
            "SERVERGROUP_REVOKED_BY_YOU",
        ],
        SoundCueKind::ChannelGroupChanged => &[
            "YOU_CHANNELGROUP_CHANGED_BY_USER",
            "YOU_CHANNELGROUP_CHANGED_BY_SERVER",
            "CHANNELGROUP_CHANGED_BY_OTHER",
            "CHANNELGROUP_CHANGED_BY_YOU",
        ],
        SoundCueKind::PeerRecordingStart => &["CLIENT_RECORDING_START"],
        SoundCueKind::PeerRecordingStop => &["CLIENT_RECORDING_STOP"],
        SoundCueKind::PeerRecordingInChannel => &["CLIENT_RECORDING_IN_CHANNEL"],
        SoundCueKind::FileTransferComplete => {
            &["OTHER_FILETRANSFER_COMPLETE", "FILETRANSFER_COMPLETE"]
        }
        SoundCueKind::FileTransferFailed => &["OTHER_FILETRANSFER_FAILED", "FILETRANSFER_ERROR"],
        SoundCueKind::StreamStart => &["FLSPEAK_STREAM_START"],
        SoundCueKind::StreamJoin => &["FLSPEAK_STREAM_JOIN"],
        SoundCueKind::StreamStop => &["FLSPEAK_STREAM_STOP"],
    }
}

/// Canonical TS3 audio filename stems used as a fallback when a ZIP soundpack has no `settings.ini`.
fn ts3_filename_stems_for_cue(kind: SoundCueKind) -> &'static [&'static str] {
    match kind {
        SoundCueKind::Connect => &["connected"],
        SoundCueKind::ConnectFailed => &["connection_failed"],
        SoundCueKind::Disconnect => &["disconnected"],
        SoundCueKind::ConnectionLost => &["connection_lost"],
        SoundCueKind::ServerEdited => &["you_edited_server", "server_edited"],
        SoundCueKind::ServerError => &["error"],
        SoundCueKind::InsufficientPermissions => &["insufficient_permissions"],
        SoundCueKind::ChannelSwitched => &["channel_switched"],
        SoundCueKind::SelfMoved => &["you_were_moved"],
        SoundCueKind::SelfKickedChannel => &["you_kicked_channel"],
        SoundCueKind::SelfKickedServer => &["you_kicked_server"],
        SoundCueKind::SelfBanned => &["you_were_banned"],
        SoundCueKind::ChannelJoin => &[
            "neutral_connection_connected_currentchannel",
            "neutral_switched_tocurrentchannel",
        ],
        SoundCueKind::ChannelLeave => &[
            "neutral_connection_disconnected_currentchannel",
            "neutral_switched_awayfromcurrentchannel",
        ],
        SoundCueKind::PeerMovedIn => &["neutral_moved_tocurrentchannel"],
        SoundCueKind::PeerMovedOut => &["neutral_moved_awayfromcurrentchannel"],
        SoundCueKind::PeerConnectionLost => &["neutral_connection_connectionlost_currentchannel"],
        SoundCueKind::PeerKickedChannel => &["neutral_kicked_channel_awayfromcurrentchannel"],
        SoundCueKind::PeerKickedChannelIn => &["neutral_kicked_channel_tocurrentchannel"],
        SoundCueKind::PeerKickedServer => &["neutral_kicked_server_currentchannel"],
        SoundCueKind::PeerBanned => &["neutral_banned_server_currentchannel"],
        SoundCueKind::OtherChannelJoin => &[],
        SoundCueKind::OtherChannelLeave => &[],
        SoundCueKind::ChannelCreated => &["channel_created"],
        SoundCueKind::ChannelEdited => &["your_channel_was_edited", "channel_edited"],
        SoundCueKind::ChannelEditedOther => &["channel_edited"],
        SoundCueKind::ChannelDeleted => &["channel_deleted"],
        SoundCueKind::ChannelMoved => &["channel_moved"],
        SoundCueKind::ChannelChatReceive => &["chat_message_inbound"],
        SoundCueKind::ChannelChatSend => &["chat_message_outbound"],
        SoundCueKind::ServerChatReceive => &["chat_message_inbound"],
        SoundCueKind::ServerChatSend => &["chat_message_outbound"],
        SoundCueKind::DmReceive => &["chat_message_inbound"],
        SoundCueKind::DmSend => &["chat_message_outbound"],
        SoundCueKind::Poke => &["you_were_poked"],
        SoundCueKind::MicUnmute => &["mic_activated"],
        SoundCueKind::MicMute => &["mic_muted"],
        SoundCueKind::PttStart => &["mic_click_on"],
        SoundCueKind::PttStop => &["mic_click_off"],
        SoundCueKind::TalkPowerGranted => &["talkpower_granted"],
        SoundCueKind::TalkPowerRevoked => &["talkpower_revoked"],
        SoundCueKind::TalkPowerRequested => &["talkpower_requested"],
        SoundCueKind::AwayOn => &["away_activated"],
        SoundCueKind::AwayOff => &["away_deactivated"],
        SoundCueKind::SpeakerUnmute => &["sound_resumed"],
        SoundCueKind::SpeakerMute => &["sound_muted"],
        SoundCueKind::GroupAssigned => &["servergroup_assigned"],
        SoundCueKind::GroupRemoved => &["servergroup_revoked"],
        SoundCueKind::ChannelGroupChanged => &["channelgroup_changed"],
        SoundCueKind::PeerRecordingStart => &["neutral_recording_started_currentchannel"],
        SoundCueKind::PeerRecordingStop => &["neutral_recording_stopped_currentchannel"],
        SoundCueKind::PeerRecordingInChannel => &["neutral_recording_active_currentchannel"],
        SoundCueKind::FileTransferComplete => &["filetransfer_complete"],
        SoundCueKind::FileTransferFailed => &["filetransfer_failed"],
        SoundCueKind::StreamStart => &["stream_start"],
        SoundCueKind::StreamJoin => &["stream_join"],
        SoundCueKind::StreamStop => &["stream_stop"],
    }
}

/// Expands TS3 `${clientType}` template placeholders into ordered candidate relative paths.
fn expand_ts3_path_templates(raw_rel_path: &str) -> Vec<String> {
    if raw_rel_path.contains("${clientType}") || raw_rel_path.contains("${CLIENTTYPE}") {
        ["neutral", "friend", "default"]
            .into_iter()
            .map(|kind| {
                raw_rel_path
                    .replace("${clientType}", kind)
                    .replace("${CLIENTTYPE}", kind)
            })
            .collect()
    } else {
        vec![raw_rel_path.to_string()]
    }
}

/// Extracts canonical stem for stem-based fallback matching (handles both `connected.wav` and `Label [connected].mp3`).
fn extract_canonical_stem(norm_path: &str) -> Option<String> {
    let file_name = norm_path.rsplit('/').next()?;
    let stem = Path::new(file_name).file_stem()?.to_str()?.trim();
    if stem.is_empty() {
        return None;
    }
    if let Some(open) = stem.rfind('[')
        && let Some(close) = stem[open + 1..].find(']')
    {
        let inner = stem[open + 1..open + 1 + close].trim();
        if !inner.is_empty() {
            return Some(inner.to_ascii_lowercase());
        }
    }
    Some(stem.to_ascii_lowercase())
}

#[derive(Debug, Default)]
struct ParsedSettingsIni {
    name: String,
    author: String,
    version: String,
    soundfiles: HashMap<String, String>,
    skipped_tts_count: u32,
}

/// Normalizes a relative archive path (`\` -> `/`, strips leading `./`) and rejects traversal or absolute paths.
pub fn normalize_archive_rel_path(raw: &str) -> Option<String> {
    let replaced = raw.trim().replace('\\', "/");
    if replaced.is_empty() || replaced.contains('\0') {
        return None;
    }
    if replaced.starts_with('/') {
        return None;
    }
    // Reject Windows drive-letter prefixes such as "C:/..." or "C:foo".
    let bytes = replaced.as_bytes();
    if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        return None;
    }
    let mut parts = Vec::new();
    for segment in replaced.split('/') {
        if segment.is_empty() || segment == "." {
            continue;
        }
        if segment == ".." {
            return None;
        }
        parts.push(segment);
    }
    if parts.is_empty() {
        return None;
    }
    Some(parts.join("/"))
}

fn strip_quotes(value: &str) -> &str {
    let trimmed = value.trim();
    if trimmed.len() >= 2
        && ((trimmed.starts_with('"') && trimmed.ends_with('"'))
            || (trimmed.starts_with('\'') && trimmed.ends_with('\'')))
    {
        &trimmed[1..trimmed.len() - 1]
    } else {
        trimmed
    }
}

fn extract_function_arg<'a>(value: &'a str, fn_name: &str) -> Option<&'a str> {
    let trimmed = value.trim();
    if trimmed.len() <= fn_name.len() + 2 {
        return None;
    }
    let prefix = trimmed.get(..fn_name.len())?;
    if !prefix.eq_ignore_ascii_case(fn_name) {
        return None;
    }
    let after_name = trimmed[fn_name.len()..].trim_start();
    let inside = after_name.strip_prefix('(')?;
    let close = inside.rfind(')')?;
    let arg = inside[..close].trim();
    let unquoted = strip_quotes(arg).trim();
    Some(unquoted)
}

fn strip_inline_comment(value: &str) -> &str {
    let mut in_single = false;
    let mut in_double = false;
    for (idx, ch) in value.char_indices() {
        match ch {
            '\'' if !in_double => in_single = !in_single,
            '"' if !in_single => in_double = !in_double,
            ';' | '#' if !in_single && !in_double => return value[..idx].trim_end(),
            _ => {}
        }
    }
    value.trim_end()
}

fn parse_settings_ini(content: &str) -> ParsedSettingsIni {
    let mut parsed = ParsedSettingsIni::default();
    let text = content.strip_prefix('\u{FEFF}').unwrap_or(content);
    let mut section = String::new();

    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with(';') || line.starts_with('#') {
            continue;
        }
        if let Some(rest) = line.strip_prefix('[')
            && let Some(end) = rest.find(']')
        {
            section = rest[..end].trim().to_ascii_lowercase();
            continue;
        }
        let Some((raw_key, raw_val)) = line.split_once('=') else {
            continue;
        };
        let key = raw_key.trim();
        if key.is_empty() {
            continue;
        }
        let val = strip_inline_comment(raw_val.trim()).trim();

        match section.as_str() {
            "info" => {
                let clean = strip_quotes(val).trim().to_string();
                match key.to_ascii_lowercase().as_str() {
                    "name" => parsed.name = clean,
                    "author" => parsed.author = clean,
                    "version" => parsed.version = clean,
                    _ => {}
                }
            }
            "soundfiles" => {
                if val.is_empty() {
                    continue;
                }
                if extract_function_arg(val, "say").is_some() {
                    parsed.skipped_tts_count = parsed.skipped_tts_count.saturating_add(1);
                    continue;
                }
                if let Some(raw_path) = extract_function_arg(val, "play")
                    && !raw_path.is_empty()
                {
                    parsed
                        .soundfiles
                        .insert(key.to_ascii_uppercase(), raw_path.to_string());
                }
            }
            _ => {}
        }
    }

    parsed
}

fn validate_package_ini(content: &str) -> Result<(), SessionError> {
    let text = content.strip_prefix('\u{FEFF}').unwrap_or(content);
    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with(';') || line.starts_with('#') {
            continue;
        }
        if let Some((raw_key, raw_val)) = line.split_once('=')
            && raw_key.trim().eq_ignore_ascii_case("type")
        {
            let kind = strip_quotes(strip_inline_comment(raw_val.trim())).trim();
            if !kind.is_empty() && !kind.eq_ignore_ascii_case("soundpack") {
                return Err(SessionError::SoundPackInvalid(format!(
                    "package.ini Type is \"{kind}\", expected Soundpack"
                )));
            }
        }
    }
    Ok(())
}

fn read_bounded_zip_entry<R: Read>(
    entry: &mut R,
    max_bytes: usize,
) -> Result<Vec<u8>, SessionError> {
    let mut buf = Vec::new();
    let limit = (max_bytes as u64).saturating_add(1);
    entry.take(limit).read_to_end(&mut buf).map_err(|err| {
        SessionError::SoundPackInvalid(format!("failed to read archive entry: {err}"))
    })?;
    if buf.len() > max_bytes {
        return Err(SessionError::SoundCueTooLarge { max_bytes });
    }
    Ok(buf)
}

fn safe_audio_extension(path: &str) -> String {
    Path::new(path)
        .extension()
        .and_then(|ext| ext.to_str())
        .map(|ext| ext.trim().to_ascii_lowercase())
        .filter(|ext| {
            !ext.is_empty() && ext.len() <= 8 && ext.bytes().all(|b| b.is_ascii_alphanumeric())
        })
        .unwrap_or_else(|| "wav".to_string())
}

fn fallback_pack_name(archive_path: &Path) -> String {
    archive_path
        .file_stem()
        .and_then(|s| s.to_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("Sound Pack")
        .to_string()
}

fn push_skipped_detail(details: &mut Vec<String>, detail: String) {
    if details.len() < MAX_SKIPPED_DETAILS {
        details.push(detail);
    }
}

fn swap_active_pack_dir(staging_dir: &Path, active_dir: &Path) -> Result<(), SessionError> {
    let backup_dir = active_dir.with_file_name(format!("pack_old_{:x}", rand::random::<u64>()));
    let had_existing = active_dir.exists();
    if had_existing {
        std::fs::rename(active_dir, &backup_dir).map_err(|err| {
            SessionError::Storage(format!("failed to move previous active sound pack: {err}"))
        })?;
    }
    if let Err(err) = std::fs::rename(staging_dir, active_dir) {
        if had_existing {
            let _ = std::fs::rename(&backup_dir, active_dir);
        }
        return Err(SessionError::Storage(format!(
            "failed to activate staged sound pack: {err}"
        )));
    }
    if had_existing {
        let _ = std::fs::remove_dir_all(&backup_dir);
    }
    Ok(())
}

/// Validates, extracts, and atomically installs a TeamSpeak 3 sound pack archive.
pub fn import_sound_pack_blocking(
    store_path: &Path,
    archive_path: &Path,
) -> Result<SoundPackImportOutcome, SessionError> {
    let meta = std::fs::metadata(archive_path).map_err(|err| {
        SessionError::SoundPackInvalid(format!("cannot read sound pack archive: {err}"))
    })?;
    if !meta.is_file() {
        return Err(SessionError::SoundPackInvalid(
            "selected sound pack path is not a regular file".into(),
        ));
    }
    if meta.len() > MAX_SOUND_PACK_ARCHIVE_BYTES as u64 {
        return Err(SessionError::SoundPackTooLarge);
    }

    let mut file = File::open(archive_path).map_err(|err| {
        SessionError::SoundPackInvalid(format!("cannot open sound pack archive: {err}"))
    })?;
    let mut magic = [0u8; 4];
    file.read_exact(&mut magic).map_err(|_| {
        SessionError::SoundPackInvalid("archive is too small or not a ZIP file".into())
    })?;
    if magic != [b'P', b'K', 0x03, 0x04] && magic != [b'P', b'K', 0x05, 0x06] {
        return Err(SessionError::SoundPackInvalid(
            "selected file is not a valid ZIP/ts3_soundpack archive".into(),
        ));
    }

    let file = File::open(archive_path).map_err(|err| {
        SessionError::SoundPackInvalid(format!("cannot reopen sound pack archive: {err}"))
    })?;
    let mut archive = ZipArchive::new(file).map_err(|err| {
        SessionError::SoundPackInvalid(format!("invalid ZIP sound pack archive: {err}"))
    })?;

    if archive.len() > MAX_SOUND_PACK_ENTRIES {
        return Err(SessionError::SoundPackInvalid(format!(
            "archive contains too many entries ({} > {})",
            archive.len(),
            MAX_SOUND_PACK_ENTRIES
        )));
    }

    // Index all valid regular file entries and reject any Zip Slip path traversal.
    let mut exact_entries: HashMap<String, usize> = HashMap::new();
    let mut lower_entries: HashMap<String, usize> = HashMap::new();
    let mut stem_entries: HashMap<String, (usize, String)> = HashMap::new();
    let mut package_ini_index: Option<usize> = None;
    let mut settings_candidates: Vec<(String, usize)> = Vec::new();

    for idx in 0..archive.len() {
        let entry = archive.by_index(idx).map_err(|err| {
            SessionError::SoundPackInvalid(format!("failed to inspect archive entry {idx}: {err}"))
        })?;
        let raw_name = entry.name().to_string();
        if entry.is_dir() || raw_name.ends_with('/') || raw_name.ends_with('\\') {
            // Still reject directory traversal names such as "../evil/".
            if raw_name.contains("..") {
                return Err(SessionError::SoundPackInvalid(
                    "archive contains unsafe path traversal entry".into(),
                ));
            }
            continue;
        }
        let Some(norm) = normalize_archive_rel_path(&raw_name) else {
            return Err(SessionError::SoundPackInvalid(format!(
                "archive contains unsafe entry path: {raw_name}"
            )));
        };
        let lower = norm.to_ascii_lowercase();
        if lower == "package.ini" {
            package_ini_index = Some(idx);
        }
        if lower == "settings.ini" || lower.ends_with("/settings.ini") {
            settings_candidates.push((norm.clone(), idx));
        }
        if let Some(stem) = extract_canonical_stem(&norm) {
            stem_entries
                .entry(stem)
                .or_insert_with(|| (idx, norm.clone()));
        }
        exact_entries.insert(norm, idx);
        lower_entries.entry(lower).or_insert(idx);
    }

    if let Some(pkg_idx) = package_ini_index {
        let mut entry = archive.by_index(pkg_idx).map_err(|err| {
            SessionError::SoundPackInvalid(format!("failed to read package.ini: {err}"))
        })?;
        let bytes = read_bounded_zip_entry(&mut entry, MAX_INI_BYTES).map_err(|_| {
            SessionError::SoundPackInvalid("package.ini exceeds maximum allowed size".into())
        })?;
        let content = String::from_utf8_lossy(&bytes);
        validate_package_ini(&content)?;
    }

    // Prefer `sound/<pack>/settings.ini`, then root `settings.ini`, then shallowest match.
    settings_candidates.sort_by_key(|(path, _)| {
        let lower = path.to_ascii_lowercase();
        let depth = path.matches('/').count();
        let rank = if lower.starts_with("sound/") && depth == 2 {
            0usize
        } else if depth == 0 {
            1usize
        } else {
            2usize
        };
        (rank, depth, lower)
    });

    let (base_prefix, parsed, has_settings_ini) = if let Some((settings_path, settings_idx)) =
        settings_candidates.into_iter().next()
    {
        let base_prefix = settings_path
            .rsplit_once('/')
            .map(|(dir, _)| format!("{dir}/"))
            .unwrap_or_default();

        let settings_content = {
            let mut entry = archive.by_index(settings_idx).map_err(|err| {
                SessionError::SoundPackInvalid(format!("failed to read settings.ini: {err}"))
            })?;
            let bytes = read_bounded_zip_entry(&mut entry, MAX_INI_BYTES).map_err(|_| {
                SessionError::SoundPackInvalid("settings.ini exceeds maximum allowed size".into())
            })?;
            String::from_utf8_lossy(&bytes).into_owned()
        };
        (base_prefix, parse_settings_ini(&settings_content), true)
    } else {
        (String::new(), ParsedSettingsIni::default(), false)
    };

    let root_cues_dir = sound_cues_dir(store_path);
    std::fs::create_dir_all(&root_cues_dir).map_err(|err| {
        SessionError::Storage(format!("failed to create sound_cues directory: {err}"))
    })?;
    let staging_dir = root_cues_dir.join(format!("pack_staging_{:x}", rand::random::<u64>()));
    std::fs::create_dir_all(&staging_dir).map_err(|err| {
        SessionError::Storage(format!(
            "failed to create sound pack staging directory: {err}"
        ))
    })?;

    let mut pack_files = BTreeMap::new();
    let mut skipped_invalid_count = 0u32;
    let mut skipped_details = Vec::new();
    // Cache validated archive entries by ZIP index so multiple cues referencing the same file
    // do not decode it repeatedly.
    let mut decoded_valid_cache: HashMap<usize, Result<(Vec<u8>, String), String>> = HashMap::new();

    for kind in SoundCueKind::ALL {
        let mut matched_for_cue = false;
        if has_settings_ini {
            for &ts3_key in ts3_keys_for_cue(kind) {
                let Some(raw_rel_path) = parsed.soundfiles.get(ts3_key) else {
                    continue;
                };
                let candidates = expand_ts3_path_templates(raw_rel_path);
                let mut resolved_entry: Option<(usize, String)> = None;
                let mut saw_unsafe_path = false;
                for candidate in candidates {
                    let Some(norm_rel) = normalize_archive_rel_path(&candidate) else {
                        saw_unsafe_path = true;
                        continue;
                    };
                    let candidate_full = format!("{base_prefix}{norm_rel}");
                    if let Some(zip_idx) =
                        exact_entries.get(&candidate_full).copied().or_else(|| {
                            lower_entries
                                .get(&candidate_full.to_ascii_lowercase())
                                .copied()
                        })
                    {
                        resolved_entry = Some((zip_idx, norm_rel));
                        break;
                    }
                }

                let Some((zip_idx, norm_rel)) = resolved_entry else {
                    skipped_invalid_count = skipped_invalid_count.saturating_add(1);
                    let detail = if saw_unsafe_path {
                        format!("{ts3_key}: unsafe path \"{raw_rel_path}\"")
                    } else {
                        format!("{ts3_key}: missing file \"{raw_rel_path}\"")
                    };
                    push_skipped_detail(&mut skipped_details, detail);
                    continue;
                };

                let validation = if let Some(cached) = decoded_valid_cache.get(&zip_idx) {
                    cached.clone()
                } else {
                    let res = (|| -> Result<(Vec<u8>, String), String> {
                        let mut entry = archive
                            .by_index(zip_idx)
                            .map_err(|err| format!("read error: {err}"))?;
                        let bytes = read_bounded_zip_entry(&mut entry, MAX_CUE_FILE_BYTES)
                            .map_err(|err| err.to_string())?;
                        let ext = safe_audio_extension(&norm_rel);
                        decode_cue_bytes(&bytes, Some(&ext)).map_err(|err| err.to_string())?;
                        Ok((bytes, ext))
                    })();
                    decoded_valid_cache.insert(zip_idx, res.clone());
                    res
                };

                match validation {
                    Ok((bytes, ext)) => {
                        let dest_filename = format!("{}.{ext}", kind.id());
                        if !is_safe_cue_filename(&dest_filename) {
                            skipped_invalid_count = skipped_invalid_count.saturating_add(1);
                            push_skipped_detail(
                                &mut skipped_details,
                                format!("{ts3_key}: unsafe output filename"),
                            );
                            continue;
                        }
                        let dest_path = staging_dir.join(&dest_filename);
                        if let Err(err) = write_atomic_0600(&dest_path, &bytes) {
                            let _ = std::fs::remove_dir_all(&staging_dir);
                            return Err(SessionError::Storage(format!(
                                "failed to write staged sound pack cue: {err}"
                            )));
                        }
                        pack_files.insert(kind.id().to_string(), dest_filename);
                        matched_for_cue = true;
                        break;
                    }
                    Err(reason) => {
                        skipped_invalid_count = skipped_invalid_count.saturating_add(1);
                        push_skipped_detail(
                            &mut skipped_details,
                            format!("{ts3_key} ({norm_rel}): {reason}"),
                        );
                    }
                }
            }
        } else {
            // Fallback for extracted TS3 soundpacks zipped without settings.ini (e.g. `Label [connected].mp3`).
            for &stem in ts3_filename_stems_for_cue(kind) {
                let Some((zip_idx, norm_rel)) = stem_entries.get(stem).cloned() else {
                    continue;
                };
                let validation = if let Some(cached) = decoded_valid_cache.get(&zip_idx) {
                    cached.clone()
                } else {
                    let res = (|| -> Result<(Vec<u8>, String), String> {
                        let mut entry = archive
                            .by_index(zip_idx)
                            .map_err(|err| format!("read error: {err}"))?;
                        let bytes = read_bounded_zip_entry(&mut entry, MAX_CUE_FILE_BYTES)
                            .map_err(|err| err.to_string())?;
                        let ext = safe_audio_extension(&norm_rel);
                        decode_cue_bytes(&bytes, Some(&ext)).map_err(|err| err.to_string())?;
                        Ok((bytes, ext))
                    })();
                    decoded_valid_cache.insert(zip_idx, res.clone());
                    res
                };
                match validation {
                    Ok((bytes, ext)) => {
                        let dest_filename = format!("{}.{ext}", kind.id());
                        if !is_safe_cue_filename(&dest_filename) {
                            continue;
                        }
                        let dest_path = staging_dir.join(&dest_filename);
                        if let Err(err) = write_atomic_0600(&dest_path, &bytes) {
                            let _ = std::fs::remove_dir_all(&staging_dir);
                            return Err(SessionError::Storage(format!(
                                "failed to write staged sound pack cue: {err}"
                            )));
                        }
                        pack_files.insert(kind.id().to_string(), dest_filename);
                        matched_for_cue = true;
                        break;
                    }
                    Err(reason) => {
                        skipped_invalid_count = skipped_invalid_count.saturating_add(1);
                        push_skipped_detail(
                            &mut skipped_details,
                            format!("{} ({norm_rel}): {reason}", kind.id()),
                        );
                    }
                }
            }
        }
        let _ = matched_for_cue;
    }

    if pack_files.is_empty() {
        let _ = std::fs::remove_dir_all(&staging_dir);
        return Err(SessionError::SoundPackInvalid(
            "no valid sound cues matched in sound pack".into(),
        ));
    }

    let active_dir = active_pack_dir(store_path);
    if let Err(err) = swap_active_pack_dir(&staging_dir, &active_dir) {
        let _ = std::fs::remove_dir_all(&staging_dir);
        return Err(err);
    }

    let imported_count = u32::try_from(pack_files.len()).unwrap_or(u32::MAX);
    let pack_name = if parsed.name.trim().is_empty() {
        fallback_pack_name(archive_path)
    } else {
        parsed.name
    };
    let meta = SoundPackMeta {
        name: pack_name,
        author: parsed.author,
        version: parsed.version,
        matched_count: imported_count,
    };

    Ok(SoundPackImportOutcome {
        pack_files,
        report: SoundPackImportReport {
            pack: meta,
            imported_count,
            skipped_tts_count: parsed.skipped_tts_count,
            skipped_invalid_count,
            skipped_details,
        },
    })
}

#[cfg(test)]
mod tests {
    use std::io::Write;

    use zip::write::SimpleFileOptions;

    use super::*;

    fn build_wav(frames: usize, sample: i16) -> Vec<u8> {
        let data_bytes = (frames * 2) as u32;
        let mut out = Vec::with_capacity(44 + data_bytes as usize);
        out.extend_from_slice(b"RIFF");
        out.extend_from_slice(&(36 + data_bytes).to_le_bytes());
        out.extend_from_slice(b"WAVEfmt ");
        out.extend_from_slice(&16u32.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&48_000u32.to_le_bytes());
        out.extend_from_slice(&(48_000u32 * 2).to_le_bytes());
        out.extend_from_slice(&2u16.to_le_bytes());
        out.extend_from_slice(&16u16.to_le_bytes());
        out.extend_from_slice(b"data");
        out.extend_from_slice(&data_bytes.to_le_bytes());
        for _ in 0..frames {
            out.extend_from_slice(&sample.to_le_bytes());
        }
        out
    }

    fn write_zip(path: &Path, entries: &[(&str, &[u8])]) {
        let file = File::create(path).expect("create zip");
        let mut writer = zip::ZipWriter::new(file);
        let options =
            SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        for (name, data) in entries {
            writer.start_file(*name, options).expect("start zip entry");
            writer.write_all(data).expect("write zip entry");
        }
        writer.finish().expect("finish zip");
    }

    fn temp_workspace(prefix: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("{prefix}-{:x}", rand::random::<u64>()));
        std::fs::create_dir_all(&dir).expect("create temp dir");
        dir
    }

    #[test]
    fn parses_ts3_soundpack_with_bom_case_fallback_priority_tts_and_partial_invalid() {
        let dir = temp_workspace("flspeak-pack-parse");
        let store_path = dir.join("preferences.json");
        let archive_path = dir.join("sample.ts3_soundpack");

        let wav = build_wav(960, 1200);
        let settings_ini = "\u{FEFF}[info]\nname = Classic TS3 Pack\nversion = 1.2\nauthor = Tester\n\n[soundfiles]\nCONNECTION_CONNECTED = play(\"Connected.WAV\")\nCLIENT_SWITCHED_TO_CURRENT_CHANNEL_APPEARS = play('sub\\Join.wav')\nCLIENT_MOVED_TO_CURRENT_CHANNEL = play(\"fallback_join.wav\")\nCLIENT_POKE_RECEIVED = play(\"corrupt.wav\")\nCAPTURE_MUTED = say(\"Mic muted\")\nCHAT_MESSAGE_RECEIVED_CHANNEL = play(\"chat.wav\")\n";
        let package_ini = "Name = Classic TS3 Pack\nType = Soundpack\nAuthor = Tester\n";

        write_zip(
            &archive_path,
            &[
                ("package.ini", package_ini.as_bytes()),
                ("sound/classic/settings.ini", settings_ini.as_bytes()),
                ("sound/classic/connected.wav", &wav),
                ("sound/classic/sub/join.wav", &wav),
                ("sound/classic/fallback_join.wav", &wav),
                ("sound/classic/corrupt.wav", b"not a valid audio file"),
                ("sound/classic/chat.wav", &wav),
            ],
        );

        let outcome =
            import_sound_pack_blocking(&store_path, &archive_path).expect("import valid pack");
        assert_eq!(outcome.report.pack.name, "Classic TS3 Pack");
        assert_eq!(outcome.report.pack.author, "Tester");
        assert_eq!(outcome.report.pack.version, "1.2");
        assert_eq!(outcome.report.skipped_tts_count, 1);
        assert_eq!(outcome.report.skipped_invalid_count, 1);
        assert_eq!(outcome.report.skipped_details.len(), 1);

        // Connected matched case-insensitively; ChannelJoin picked APPEARS over MOVED;
        // PeerMovedIn fell back to CLIENT_MOVED_TO_CURRENT_CHANNEL; ChannelChatReceive matched.
        assert_eq!(
            outcome.pack_files.get("connect").map(String::as_str),
            Some("connect.wav")
        );
        assert_eq!(
            outcome.pack_files.get("channel_join").map(String::as_str),
            Some("channel_join.wav")
        );
        assert_eq!(
            outcome.pack_files.get("peer_moved_in").map(String::as_str),
            Some("peer_moved_in.wav")
        );
        assert_eq!(
            outcome
                .pack_files
                .get("channel_chat_receive")
                .map(String::as_str),
            Some("channel_chat_receive.wav")
        );
        assert!(!outcome.pack_files.contains_key("poke"));
        assert!(!outcome.pack_files.contains_key("mic_mute"));
        assert!(active_pack_dir(&store_path).join("connect.wav").exists());

        remove_active_pack_dir(&store_path).expect("remove active pack");
        assert!(!active_pack_dir(&store_path).exists());
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn rejects_zip_slip_non_soundpack_oversized_and_overlong_entries() {
        let dir = temp_workspace("flspeak-pack-security");
        let store_path = dir.join("preferences.json");
        let wav = build_wav(960, 800);

        // 1. Zip Slip entry rejected.
        let slip_zip = dir.join("slip.zip");
        write_zip(
            &slip_zip,
            &[
                ("../evil.wav", &wav),
                (
                    "settings.ini",
                    b"[soundfiles]\nCONNECTION_CONNECTED = play(\"a.wav\")\n",
                ),
            ],
        );
        assert!(matches!(
            import_sound_pack_blocking(&store_path, &slip_zip),
            Err(SessionError::SoundPackInvalid(_))
        ));

        // 2. Non-soundpack package.ini rejected.
        let theme_zip = dir.join("theme.ts3_soundpack");
        write_zip(
            &theme_zip,
            &[
                ("package.ini", b"Type = Iconpack\n"),
                (
                    "settings.ini",
                    b"[soundfiles]\nCONNECTION_CONNECTED = play(\"a.wav\")\n",
                ),
                ("a.wav", &wav),
            ],
        );
        assert!(matches!(
            import_sound_pack_blocking(&store_path, &theme_zip),
            Err(SessionError::SoundPackInvalid(_))
        ));

        // 3. Overlong (> 5s) and oversized (> 2 MiB) entries are skipped; 0 valid cues -> error.
        let overlong_wav = build_wav(48_000 * 6, 500);
        let huge_wav = vec![0u8; MAX_CUE_FILE_BYTES + 128];
        let invalid_only_zip = dir.join("invalid_only.zip");
        write_zip(
            &invalid_only_zip,
            &[
                (
                    "settings.ini",
                    b"[soundfiles]\nCONNECTION_CONNECTED = play(\"long.wav\")\nCONNECTION_DISCONNECTED = play(\"huge.wav\")\n",
                ),
                ("long.wav", &overlong_wav),
                ("huge.wav", &huge_wav),
            ],
        );
        assert!(matches!(
            import_sound_pack_blocking(&store_path, &invalid_only_zip),
            Err(SessionError::SoundPackInvalid(_))
        ));

        // 4. Archive exceeding 64 MiB is rejected before reading.
        let huge_archive = dir.join("huge.zip");
        {
            let f = File::create(&huge_archive).expect("create sparse file");
            f.set_len((MAX_SOUND_PACK_ARCHIVE_BYTES + 1) as u64)
                .expect("set len");
        }
        assert!(matches!(
            import_sound_pack_blocking(&store_path, &huge_archive),
            Err(SessionError::SoundPackTooLarge)
        ));

        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn every_sound_cue_kind_has_non_empty_ts3_key_mapping() {
        for kind in SoundCueKind::ALL {
            assert!(
                !ts3_keys_for_cue(kind).is_empty(),
                "missing TS3 mapping for {}",
                kind.id()
            );
        }
    }

    #[test]
    fn parses_real_ts3_client_type_templates_and_extracted_bracket_stem_fallback() {
        let dir = temp_workspace("flspeak-pack-real-ts3");
        let store_path = dir.join("preferences.json");
        let wav = build_wav(960, 1000);

        // 1. Official TS3 settings.ini with `${clientType}` templates and `YOU_*` / `SOUND_*` / `STATUS_*` / `OTHER_*` / `SPECIAL_*` / `CHAT_*`.
        let official_zip = dir.join("official_female.ts3_soundpack");
        let official_ini = "\
[info]
name = Official Female
version = 1.0
author = TeamSpeak

[soundfiles]
CONNECTION_CONNECTED = play(\"connected.wav\")
OTHER_RECEIVED_POKE = play(\"you_were_poked.wav\")
SOUND_CAPTURE_MUTED = play(\"mic_muted.wav\")
SOUND_PLAYBACK_MUTED = play(\"sound_muted.wav\")
STATUS_SET_AWAY = play(\"away_activated.wav\")
SPECIAL_MIC_CLICK_SELF_ON = play(\"mic_click_on.wav\")
YOU_SWITCHED_CHANNEL = play(\"channel_switched.wav\")
YOU_WERE_GRANTED_TALK_POWER = play(\"talkpower_granted.wav\")
YOU_CHANNELGROUP_CHANGED_BY_USER = play(\"channelgroup_changed.wav\")
CLIENT_SWITCHED_TO_CURRENT_CHANNEL_APPEARS = play(\"${clientType}_switched_tocurrentchannel.wav\")
CLIENT_WAS_KICKED_FROM_CHANNEL_TO_CURRENT_CHANNEL_APPEARS = play(\"${clientType}_kicked_channel_tocurrentchannel.wav\")
CLIENT_WAS_BANNED_CURRENT_CHANNEL = play(\"${clientType}_banned_server_currentchannel.wav\")
CLIENT_RECORDING_START = play(\"neutral_recording_started_currentchannel.wav\")
CLIENT_REQUESTED_TALK_POWER = play(\"talkpower_requested.wav\")
OTHER_FILETRANSFER_COMPLETE = play(\"filetransfer_complete.wav\")
CHAT_RECEIVED_MESSAGE_CLIENT = play(\"chat_message_inbound.wav\")
";
        write_zip(
            &official_zip,
            &[
                ("sound/female/settings.ini", official_ini.as_bytes()),
                ("sound/female/connected.wav", &wav),
                ("sound/female/you_were_poked.wav", &wav),
                ("sound/female/mic_muted.wav", &wav),
                ("sound/female/sound_muted.wav", &wav),
                ("sound/female/away_activated.wav", &wav),
                ("sound/female/mic_click_on.wav", &wav),
                ("sound/female/channel_switched.wav", &wav),
                ("sound/female/talkpower_granted.wav", &wav),
                ("sound/female/channelgroup_changed.wav", &wav),
                ("sound/female/neutral_switched_tocurrentchannel.wav", &wav),
                (
                    "sound/female/neutral_kicked_channel_tocurrentchannel.wav",
                    &wav,
                ),
                (
                    "sound/female/neutral_banned_server_currentchannel.wav",
                    &wav,
                ),
                (
                    "sound/female/neutral_recording_started_currentchannel.wav",
                    &wav,
                ),
                ("sound/female/talkpower_requested.wav", &wav),
                ("sound/female/filetransfer_complete.wav", &wav),
                ("sound/female/chat_message_inbound.wav", &wav),
            ],
        );

        let official =
            import_sound_pack_blocking(&store_path, &official_zip).expect("import official ts3");
        assert_eq!(official.report.skipped_invalid_count, 0);
        for cue in [
            "connect",
            "poke",
            "mic_mute",
            "speaker_mute",
            "away_on",
            "ptt_start",
            "channel_switched",
            "talk_power_granted",
            "channel_group_changed",
            "channel_join",
            "peer_kicked_channel_in",
            "peer_banned",
            "peer_recording_start",
            "talk_power_requested",
            "file_transfer_complete",
            "dm_receive",
        ] {
            assert!(
                official.pack_files.contains_key(cue),
                "expected official pack to match {cue}"
            );
        }

        // 2. Extracted folder zipped without settings.ini using `[stem].wav` naming.
        let extracted_zip = dir.join("extracted_pack.zip");
        write_zip(
            &extracted_zip,
            &[
                ("01_connect/Connected [connected].wav", &wav),
                ("02_mic/Mic Muted [mic_muted].wav", &wav),
                (
                    "07_rec/Recording Start [neutral_recording_started_currentchannel].wav",
                    &wav,
                ),
            ],
        );
        let extracted =
            import_sound_pack_blocking(&store_path, &extracted_zip).expect("import stem fallback");
        assert_eq!(extracted.report.imported_count, 3);
        assert!(extracted.pack_files.contains_key("connect"));
        assert!(extracted.pack_files.contains_key("mic_mute"));
        assert!(extracted.pack_files.contains_key("peer_recording_start"));

        let _ = std::fs::remove_dir_all(&dir);
    }
}
