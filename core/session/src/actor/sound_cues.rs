//! Actor-side member local audio override resolution and local sound cue orchestration.

use audio::cues::{MAX_CUE_FILE_BYTES, SoundCueKind};
use audio::member_audio::MemberAudioParams;

use crate::sound_cues;
use crate::{
    AudioSettings, ClientView, SessionError, SessionEvent, SettingsManager, SoundCuesSettings,
};

use super::*;

/// Suppresses `ChannelGroupChanged` cues emitted as a side effect of switching or being moved
/// between channels (some servers forward the mover's `invoker_id` into the accompanying
/// `notifyclientchannelgroupchanged`).
const CHANNEL_SWITCH_GROUP_CUE_SUPPRESS_WINDOW: Duration = Duration::from_secs(2);

impl Actor {
    /// Resolves persisted UID-keyed local volume/mute overrides onto every active remote
    /// `client_id` (covering reconnects and multi-client sessions sharing a UID).
    pub(in crate::actor) fn sync_member_audio_overrides(&mut self) {
        let mut next: Vec<(i32, MemberAudioParams)> = if !self.member_audio.is_empty() {
            let (_, clients) = self.directory.snapshot_slices();
            clients
                .iter()
                .filter(|client| Some(client.id) != self.self_client_id && !client.uid.is_empty())
                .filter_map(|client| {
                    let params =
                        AudioSettings::lookup_member_audio(&self.member_audio, &client.uid);
                    (!params.is_default()).then_some((client.id, params))
                })
                .collect()
        } else {
            Vec::new()
        };
        next.sort_by_key(|(client_id, _)| *client_id);
        if next != self.last_member_audio_map {
            self.last_member_audio_map = next.clone();
            let _ = self.voice.set_member_audio(next);
        }
    }

    pub(in crate::actor) fn set_member_audio(
        &mut self,
        uid: String,
        volume_offset_percent: i32,
        muted: bool,
        persist: bool,
    ) -> Result<(), SessionError> {
        let trimmed = uid.trim();
        if trimmed.is_empty() {
            return Ok(());
        }
        let prev = self.member_audio.clone();
        let prev_dirty = self.member_audio_dirty;

        AudioSettings::upsert_member_audio(
            &mut self.member_audio,
            trimmed,
            volume_offset_percent,
            muted,
        );
        if persist {
            if !self.store_path.as_os_str().is_empty()
                && let Err(err) = SettingsManager::update_member_audio(self.member_audio.clone())
                    .map_err(SessionError::Storage)
            {
                self.member_audio = prev;
                self.member_audio_dirty = prev_dirty;
                return Err(err);
            }
            self.member_audio_dirty = false;
        } else {
            self.member_audio_dirty = true;
        }

        self.sync_member_audio_overrides();
        if self.member_audio != prev || persist {
            self.emit(SessionEvent::MemberAudioChanged(self.member_audio.clone()));
        }
        Ok(())
    }

    pub(in crate::actor) fn register_builtin_sound_cues(&mut self, assets: Vec<(String, Vec<u8>)>) {
        for (cue_id, bytes) in assets {
            let Some(kind) = SoundCueKind::from_id(&cue_id) else {
                tracing::warn!(target: "session", cue_id = %cue_id, "ignoring unknown built-in sound cue id");
                continue;
            };
            if bytes.is_empty() || bytes.len() > MAX_CUE_FILE_BYTES {
                tracing::warn!(
                    target: "session",
                    cue_id = %cue_id,
                    bytes = bytes.len(),
                    "ignoring invalid built-in sound cue payload"
                );
                continue;
            }
            self.sound_cue_store
                .set_builtin_bytes(kind, Arc::from(bytes));
        }
    }

    pub(in crate::actor) fn handle_sound_cue_decoded(
        &mut self,
        kind: SoundCueKind,
        source_generation: u64,
        samples: Arc<[f32]>,
        gain: f32,
        bypass_deafen: bool,
    ) {
        if source_generation != self.sound_cue_store.source_generation(kind) {
            return;
        }
        if !self.power.is_deep_sleep() && self.sound_cues.enabled {
            self.sound_cue_store.put_cached(kind, Arc::clone(&samples));
        }
        if self.audio_enabled {
            let _ = self
                .voice
                .play_cue(kind.group(), samples, gain, bypass_deafen);
        }
    }

    pub(in crate::actor) fn set_sound_cues_config(
        &mut self,
        mut config: SoundCuesSettings,
        persist: bool,
    ) -> Result<(), SessionError> {
        let prev = self.sound_cues.clone();
        let prev_dirty = self.sound_cues_dirty;

        config.volume_percent = config.volume_percent.min(100);
        // Custom file and sound pack mappings are mutated exclusively by their dedicated commands.
        config.active_pack = self.sound_cues.active_pack.clone();
        config.pack_files = self.sound_cues.pack_files.clone();
        config.custom_files = self.sound_cues.custom_files.clone();
        self.sound_cues = config;

        if persist {
            if !self.store_path.as_os_str().is_empty()
                && let Err(err) = SettingsManager::update_sound_cues(self.sound_cues.clone())
                    .map_err(SessionError::Storage)
            {
                self.sound_cues = prev;
                self.sound_cues_dirty = prev_dirty;
                return Err(err);
            }
            self.sound_cues_dirty = false;
        } else {
            self.sound_cues_dirty = true;
        }

        if !self.sound_cues.enabled {
            self.sound_cue_store.clear_decoded_cache();
        }
        if self.sound_cues != prev || persist {
            self.emit(SessionEvent::SoundCuesChanged(self.sound_cues.clone()));
        }
        Ok(())
    }

    pub(in crate::actor) fn spawn_set_custom_sound_cue(
        &self,
        cue_id: String,
        source_path: String,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        let Some(kind) = SoundCueKind::from_id(&cue_id) else {
            let _ = reply.send(Err(SessionError::SoundCueUnsupportedFormat(
                "unknown sound cue id".into(),
            )));
            return;
        };
        if self.store_path.as_os_str().is_empty() {
            let _ = reply.send(Err(SessionError::Storage(
                "settings store path is unavailable".into(),
            )));
            return;
        }
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            let _ = reply.send(Err(SessionError::Closed));
            return;
        };
        let store_path = self.store_path.clone();
        let signals = self.signals.clone();
        handle.spawn_blocking(move || {
            let result = sound_cues::import_custom_cue_blocking(
                &store_path,
                kind,
                std::path::Path::new(&source_path),
            );
            let _ = signals.send(SessionSignal::CustomSoundCueImported {
                cue_id,
                result,
                reply,
            });
        });
    }

    pub(in crate::actor) fn handle_custom_sound_cue_imported(
        &mut self,
        cue_id: String,
        result: Result<(String, Arc<[f32]>), SessionError>,
        reply: oneshot::Sender<Result<(), SessionError>>,
    ) {
        let outcome = match result {
            Ok((filename, samples)) => {
                let Some(kind) = SoundCueKind::from_id(&cue_id) else {
                    let _ = reply.send(Err(SessionError::SoundCueUnsupportedFormat(
                        "unknown sound cue id".into(),
                    )));
                    return;
                };
                let prev = self.sound_cues.clone();
                self.sound_cues.custom_files.insert(cue_id, filename);
                if !self.store_path.as_os_str().is_empty()
                    && let Err(err) = SettingsManager::update_sound_cues(self.sound_cues.clone())
                        .map_err(SessionError::Storage)
                {
                    self.sound_cues = prev;
                    let _ = reply.send(Err(err));
                    return;
                }
                self.sound_cue_store.invalidate_source(kind);
                if !self.power.is_deep_sleep() && self.sound_cues.enabled {
                    self.sound_cue_store.put_cached(kind, samples);
                }
                self.emit(SessionEvent::SoundCuesChanged(self.sound_cues.clone()));
                Ok(())
            }
            Err(err) => Err(err),
        };
        let _ = reply.send(outcome);
    }

    pub(in crate::actor) fn clear_custom_sound_cue(
        &mut self,
        cue_id: String,
    ) -> Result<(), SessionError> {
        let Some(kind) = SoundCueKind::from_id(&cue_id) else {
            return Err(SessionError::SoundCueUnsupportedFormat(
                "unknown sound cue id".into(),
            ));
        };
        let removed = self.sound_cues.custom_files.remove(&cue_id);
        if let Some(ref filename) = removed {
            if !self.store_path.as_os_str().is_empty() {
                if let Err(err) = SettingsManager::update_sound_cues(self.sound_cues.clone())
                    .map_err(SessionError::Storage)
                {
                    self.sound_cues
                        .custom_files
                        .insert(cue_id, filename.clone());
                    return Err(err);
                }
                if let Err(err) = sound_cues::remove_custom_cue_file(&self.store_path, filename) {
                    tracing::warn!(
                        target: "session",
                        cue_id = %cue_id,
                        error = %err,
                        "failed to remove cleared custom sound cue file"
                    );
                }
            }
            self.sound_cue_store.invalidate_source(kind);
            self.emit(SessionEvent::SoundCuesChanged(self.sound_cues.clone()));
        }
        Ok(())
    }

    pub(in crate::actor) fn spawn_import_sound_pack(
        &self,
        archive_path: String,
        reply: oneshot::Sender<Result<crate::SoundPackImportReport, SessionError>>,
    ) {
        if self.store_path.as_os_str().is_empty() {
            let _ = reply.send(Err(SessionError::Storage(
                "settings store path is unavailable".into(),
            )));
            return;
        }
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            let _ = reply.send(Err(SessionError::Closed));
            return;
        };
        let store_path = self.store_path.clone();
        let signals = self.signals.clone();
        handle.spawn_blocking(move || {
            let result = crate::sound_pack::import_sound_pack_blocking(
                &store_path,
                std::path::Path::new(&archive_path),
            );
            let _ = signals.send(SessionSignal::SoundPackImported { result, reply });
        });
    }

    pub(in crate::actor) fn handle_sound_pack_imported(
        &mut self,
        result: Result<crate::sound_pack::SoundPackImportOutcome, SessionError>,
        reply: oneshot::Sender<Result<crate::SoundPackImportReport, SessionError>>,
    ) {
        let outcome = match result {
            Ok(imported) => {
                let prev = self.sound_cues.clone();
                self.sound_cues.active_pack = Some(imported.report.pack.clone());
                self.sound_cues.pack_files = imported.pack_files;
                if !self.store_path.as_os_str().is_empty()
                    && let Err(err) = SettingsManager::update_sound_cues(self.sound_cues.clone())
                        .map_err(SessionError::Storage)
                {
                    self.sound_cues = prev;
                    let _ = reply.send(Err(err));
                    return;
                }
                self.sound_cue_store.invalidate_all_sources();
                self.emit(SessionEvent::SoundCuesChanged(self.sound_cues.clone()));
                tracing::info!(
                    target: "session",
                    pack_name = %imported.report.pack.name,
                    imported = imported.report.imported_count,
                    skipped_tts = imported.report.skipped_tts_count,
                    skipped_invalid = imported.report.skipped_invalid_count,
                    "sound pack imported"
                );
                Ok(imported.report)
            }
            Err(err) => {
                tracing::warn!(target: "session", error = %err, "sound pack import failed");
                Err(err)
            }
        };
        let _ = reply.send(outcome);
    }

    pub(in crate::actor) fn clear_sound_pack(&mut self) -> Result<(), SessionError> {
        let had_pack =
            self.sound_cues.active_pack.is_some() || !self.sound_cues.pack_files.is_empty();
        if !had_pack {
            return Ok(());
        }
        let prev = self.sound_cues.clone();
        self.sound_cues.active_pack = None;
        self.sound_cues.pack_files.clear();
        if !self.store_path.as_os_str().is_empty() {
            if let Err(err) = SettingsManager::update_sound_cues(self.sound_cues.clone())
                .map_err(SessionError::Storage)
            {
                self.sound_cues = prev;
                return Err(err);
            }
            if let Err(err) = crate::sound_pack::remove_active_pack_dir(&self.store_path) {
                tracing::warn!(
                    target: "session",
                    error = %err,
                    "failed to remove cleared active sound pack directory"
                );
            }
        }
        self.sound_cue_store.invalidate_all_sources();
        self.emit(SessionEvent::SoundCuesChanged(self.sound_cues.clone()));
        tracing::info!(target: "session", "sound pack cleared");
        Ok(())
    }

    pub(in crate::actor) fn preview_sound_cue(
        &mut self,
        cue_id: String,
    ) -> Result<(), SessionError> {
        let Some(kind) = SoundCueKind::from_id(&cue_id) else {
            return Err(SessionError::SoundCueUnsupportedFormat(
                "unknown sound cue id".into(),
            ));
        };
        self.play_cue(kind, true, true);
        Ok(())
    }

    pub(in crate::actor) fn play_cue(
        &mut self,
        kind: SoundCueKind,
        bypass_deafen: bool,
        ignore_enabled: bool,
    ) {
        if !ignore_enabled
            && (!self.sound_cues.enabled || !self.sound_cues.events.is_enabled(kind.group()))
        {
            return;
        }
        let gain = (self.sound_cues.volume_percent.min(100) as f32) / 100.0;
        if gain <= 0.0 {
            return;
        }
        #[cfg(test)]
        self.played_cues.push((kind, bypass_deafen));
        if !self.audio_enabled {
            return;
        }
        if let Some(samples) = self.sound_cue_store.get_cached(kind) {
            let _ = self
                .voice
                .play_cue(kind.group(), samples, gain, bypass_deafen);
            return;
        }
        let custom_filename = (!self.store_path.as_os_str().is_empty())
            .then(|| self.sound_cues.custom_files.get(kind.id()).cloned())
            .flatten();
        let pack_filename = (!self.store_path.as_os_str().is_empty())
            .then(|| self.sound_cues.pack_files.get(kind.id()).cloned())
            .flatten();
        let builtin_bytes = self.sound_cue_store.builtin_bytes(kind);
        if custom_filename.is_none() && pack_filename.is_none() && builtin_bytes.is_none() {
            return;
        }
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let source_generation = self.sound_cue_store.source_generation(kind);
        let store_path = self.store_path.clone();
        let signals = self.signals.clone();
        handle.spawn_blocking(move || {
            if let Some(samples) = sound_cues::decode_cue_for_play_blocking(
                &store_path,
                kind,
                custom_filename.as_deref(),
                pack_filename.as_deref(),
                builtin_bytes.as_deref(),
            ) {
                let _ = signals.send(SessionSignal::SoundCueDecoded {
                    kind,
                    source_generation,
                    samples,
                    gain,
                    bypass_deafen,
                });
            }
        });
    }

    /// Plays `ChannelSwitched` or `SelfMoved` once per effective self channel transition.
    ///
    /// Deduplicates `SessionCommand::Move` (which updates `self_channel_id` via `refresh_snapshot`
    /// before the queued `SessionSignal::ClientMoved` is processed) against `ClientMoved`, and also
    /// survives `ViewUpdated` mutating `self_channel_id` ahead of an admin-initiated `ClientMoved`.
    pub(in crate::actor) fn maybe_play_self_channel_move_cue(
        &mut self,
        prev_self_channel: u64,
        channel_id: u64,
        invoker_id: i32,
        reason_id: i32,
    ) {
        let prev_channel = if self.last_cue_self_channel_id != 0 {
            self.last_cue_self_channel_id
        } else {
            prev_self_channel
        };
        if channel_id != 0 {
            self.last_cue_self_channel_id = channel_id;
            if prev_channel != channel_id {
                self.last_self_channel_change_at = Some(Instant::now());
            }
        }
        if prev_channel != 0 && prev_channel != channel_id && reason_id != 4 {
            let cue = if invoker_id > 0 && Some(invoker_id) != self.self_client_id {
                SoundCueKind::SelfMoved
            } else {
                SoundCueKind::ChannelSwitched
            };
            self.play_cue(cue, false, false);
        }
    }

    /// Returns `true` only when another user modifies our channel group while we stay in the
    /// current channel (never during a channel switch, admin move, or server-auto update).
    pub(in crate::actor) fn should_play_channel_group_changed_cue(
        &self,
        channel_id: u64,
        invoker_id: i32,
        now: Instant,
    ) -> bool {
        if invoker_id <= 0 || Some(invoker_id) == self.self_client_id {
            return false;
        }
        if self.self_channel_id == 0 || (channel_id != 0 && channel_id != self.self_channel_id) {
            return false;
        }
        if let Some(changed_at) = self.last_self_channel_change_at
            && now.saturating_duration_since(changed_at) < CHANNEL_SWITCH_GROUP_CUE_SUPPRESS_WINDOW
        {
            return false;
        }
        true
    }

    /// Plays `InsufficientPermissions` or `ServerError` cue when a user-initiated command fails on the server.
    pub(in crate::actor) fn play_command_error_cue(&mut self, error: &SessionError) {
        match error {
            SessionError::PrivilegeKeyPermissionDenied
            | SessionError::FilePermissionDenied
            | SessionError::AvatarPermissionDenied
            | SessionError::AdminPermissionDenied => {
                self.play_cue(SoundCueKind::InsufficientPermissions, false, false);
            }
            SessionError::Protocol(msg) if msg.contains("(id=2568)") => {
                self.play_cue(SoundCueKind::InsufficientPermissions, false, false);
            }
            SessionError::Protocol(_)
            | SessionError::PrivilegeKeyInvalid
            | SessionError::InvalidParameterSize
            | SessionError::ChannelNameInUse
            | SessionError::ChannelNotEmpty
            | SessionError::ChannelCannotDeleteDefault
            | SessionError::ChannelNotFound
            | SessionError::GroupNotEmpty
            | SessionError::DuplicateEntry => {
                self.play_cue(SoundCueKind::ServerError, false, false);
            }
            _ => {}
        }
    }

    /// Updates the peer roster for the current channel from a snapshot.
    /// Absorbs the initial post-connect roster and post-self-move roster silently to avoid cue floods.
    pub(in crate::actor) fn sync_channel_peers_from_snapshot(&mut self, clients: &[ClientView]) {
        if self.self_channel_id == 0 {
            self.channel_peers_snapshot.clear();
            self.channel_roster_channel_id = 0;
            return;
        }
        let next_peers: std::collections::HashSet<i32> = clients
            .iter()
            .filter(|client| {
                client.channel_id == self.self_channel_id && Some(client.id) != self.self_client_id
            })
            .map(|client| client.id)
            .collect();
        if self.channel_roster_channel_id != self.self_channel_id {
            let has_recording_peer = clients.iter().any(|client| {
                client.channel_id == self.self_channel_id
                    && Some(client.id) != self.self_client_id
                    && client.is_recording == Some(true)
            });
            self.channel_peers_snapshot = next_peers;
            self.channel_roster_channel_id = self.self_channel_id;
            if has_recording_peer {
                self.play_cue(SoundCueKind::PeerRecordingInChannel, false, false);
            }
            return;
        }
        let joined = next_peers
            .difference(&self.channel_peers_snapshot)
            .next()
            .is_some();
        let left = self
            .channel_peers_snapshot
            .difference(&next_peers)
            .next()
            .is_some();
        self.channel_peers_snapshot = next_peers;
        if joined {
            self.play_cue(SoundCueKind::ChannelJoin, false, false);
        } else if left {
            self.play_cue(SoundCueKind::ChannelLeave, false, false);
        }
    }

    pub(in crate::actor) fn rebuild_channel_peers_silently(&mut self, channel_id: u64) {
        self.channel_peers_snapshot.clear();
        if channel_id == 0 || !self.directory.subscribed_all_channels() {
            // Defer roster lock-in until the follow-up snapshot finishes loading occupants.
            self.channel_roster_channel_id = 0;
            return;
        }
        let (_, clients) = self.directory.snapshot_slices();
        for client in clients {
            if client.channel_id == channel_id && Some(client.id) != self.self_client_id {
                self.channel_peers_snapshot.insert(client.id);
            }
        }
        self.channel_roster_channel_id = channel_id;
    }

    pub(in crate::actor) fn on_peer_joined_channel(&mut self, client_id: i32, channel_id: u64) {
        if Some(client_id) == self.self_client_id
            || self.self_channel_id == 0
            || self.channel_roster_channel_id != self.self_channel_id
        {
            return;
        }
        if channel_id == self.self_channel_id {
            if self.channel_peers_snapshot.insert(client_id) {
                self.play_cue(SoundCueKind::ChannelJoin, false, false);
            }
        } else if channel_id != 0 {
            self.play_cue(SoundCueKind::OtherChannelJoin, false, false);
        }
    }

    pub(in crate::actor) fn on_peer_moved_channel(
        &mut self,
        client_id: i32,
        channel_id: u64,
        invoker_id: i32,
        reason_id: i32,
    ) {
        if Some(client_id) == self.self_client_id
            || self.self_channel_id == 0
            || self.channel_roster_channel_id != self.self_channel_id
        {
            return;
        }
        let moved_by_other = invoker_id > 0 && invoker_id != client_id;
        if channel_id == self.self_channel_id {
            if self.channel_peers_snapshot.insert(client_id) {
                let cue = if reason_id == 4 {
                    SoundCueKind::PeerKickedChannelIn
                } else if moved_by_other {
                    SoundCueKind::PeerMovedIn
                } else {
                    SoundCueKind::ChannelJoin
                };
                self.play_cue(cue, false, false);
            }
        } else if self.channel_peers_snapshot.remove(&client_id) {
            let cue = if reason_id == 4 {
                SoundCueKind::PeerKickedChannel
            } else if moved_by_other {
                SoundCueKind::PeerMovedOut
            } else {
                SoundCueKind::ChannelLeave
            };
            self.play_cue(cue, false, false);
        }
    }

    pub(in crate::actor) fn on_peer_left_channel(
        &mut self,
        client_id: i32,
        reason_id: i32,
        was_in_other_channel: bool,
    ) {
        if Some(client_id) == self.self_client_id
            || self.self_channel_id == 0
            || self.channel_roster_channel_id != self.self_channel_id
        {
            return;
        }
        if self.channel_peers_snapshot.remove(&client_id) {
            let cue = match reason_id {
                3 => SoundCueKind::PeerConnectionLost,
                4 => SoundCueKind::PeerKickedChannel,
                5 => SoundCueKind::PeerKickedServer,
                6 => SoundCueKind::PeerBanned,
                _ => SoundCueKind::ChannelLeave,
            };
            self.play_cue(cue, false, false);
        } else if was_in_other_channel {
            let cue = match reason_id {
                3 => SoundCueKind::PeerConnectionLost,
                5 => SoundCueKind::PeerKickedServer,
                6 => SoundCueKind::PeerBanned,
                _ => SoundCueKind::OtherChannelLeave,
            };
            self.play_cue(cue, false, false);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::actor::test_support::audio_actor;
    use crate::{ChannelView, SoundCueEventToggles};

    fn peer_row(id: i32, uid: &str, channel_id: u64) -> ClientView {
        ClientView {
            id,
            uid: uid.into(),
            nickname: format!("peer-{id}"),
            channel_id,
            ..ClientView::default()
        }
    }

    #[tokio::test]
    async fn member_audio_syncs_across_reconnect_client_id_and_multi_client_same_uid() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;
        actor
            .set_member_audio("alice-uid".into(), 40, false, false)
            .unwrap();

        let ch = vec![ChannelView {
            icon_id: None,
            id: 5,
            parent_id: 0,
            order: Some(0),
            name: "Main".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        }];
        // Two active clients share alice-uid; both receive the override.
        actor.commit_snapshot(
            ch.clone(),
            vec![
                peer_row(1, "self-uid", 5),
                peer_row(7, "alice-uid", 5),
                peer_row(19, "alice-uid", 5),
                peer_row(8, "bob-uid", 5),
            ],
            true,
        );
        assert_eq!(actor.last_member_audio_map.len(), 2);
        assert_eq!(actor.last_member_audio_map[0].0, 7);
        assert_eq!(actor.last_member_audio_map[0].1.volume_offset_percent, 40);
        assert_eq!(actor.last_member_audio_map[1].0, 19);
        assert_eq!(actor.last_member_audio_map[1].1.volume_offset_percent, 40);

        // Alice reconnects with a new client_id (42) replacing 7.
        actor
            .handle_signal(SessionSignal::ClientLeft {
                epoch: 0,
                id: 7,
                reason_id: 8,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 0,
                client: peer_row(42, "alice-uid", 5),
                avatar_hash: None,
            })
            .await;
        assert_eq!(actor.last_member_audio_map.len(), 2);
        assert_eq!(actor.last_member_audio_map[0].0, 19);
        assert_eq!(actor.last_member_audio_map[1].0, 42);

        // Resetting back to default evicts both client overrides.
        actor
            .set_member_audio("alice-uid".into(), 0, false, false)
            .unwrap();
        assert!(actor.last_member_audio_map.is_empty());
    }

    #[tokio::test]
    async fn cue_triggers_suppress_initial_and_self_move_flood_and_cover_events() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;

        let ch5 = ChannelView {
            icon_id: None,
            id: 5,
            parent_id: 0,
            order: Some(0),
            name: "Main".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        };
        let ch9 = ChannelView {
            id: 9,
            name: "Side".into(),
            ..ch5.clone()
        };

        // 1. Initial connect snapshot emits NO channel_join flood.
        actor.commit_snapshot(
            vec![ch5.clone(), ch9.clone()],
            vec![
                peer_row(1, "self-uid", 5),
                peer_row(2, "u2", 5),
                peer_row(3, "u3", 5),
                peer_row(4, "u4", 9),
            ],
            true,
        );
        assert!(actor.played_cues.is_empty());

        // 2. Peer joining another channel triggers OtherChannelJoin (silent unless configured).
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 0,
                client: peer_row(10, "u10", 9),
                avatar_hash: None,
            })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![(SoundCueKind::OtherChannelJoin, false)]
        );
        actor.played_cues.clear();

        // 3. Peer entering / leaving current channel plays exact cues.
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 0,
                client: peer_row(11, "u11", 5),
                avatar_hash: None,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 11,
                channel_id: 9,
                invoker_id: 0,
                reason_id: 0,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 4,
                channel_id: 5,
                invoker_id: 0,
                reason_id: 0,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientLeft {
                epoch: 0,
                id: 4,
                reason_id: 8,
            })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::ChannelJoin, false),
                (SoundCueKind::ChannelLeave, false),
                (SoundCueKind::ChannelJoin, false),
                (SoundCueKind::ChannelLeave, false),
            ]
        );
        actor.played_cues.clear();

        // 4. Self move absorbs target channel occupants silently (no flood).
        actor.self_channel_id = 9;
        actor.rebuild_channel_peers_silently(9);
        actor.commit_snapshot(
            vec![ch5, ch9],
            vec![
                peer_row(1, "self-uid", 9),
                peer_row(10, "u10", 9),
                peer_row(11, "u11", 9),
            ],
            true,
        );
        assert!(actor.played_cues.is_empty());

        // 5. Poke & remote DM trigger cues; self DM echo & channel message do not.
        actor
            .handle_signal(SessionSignal::Poked {
                epoch: 0,
                from: "Alice".into(),
                from_uid: "alice".into(),
                from_id: 2,
                message: "hey".into(),
            })
            .await;
        actor
            .handle_signal(SessionSignal::TextMessage {
                epoch: 0,
                message: crate::TextMessageView {
                    seq: 0,
                    history_cursor: 0,
                    from: "Alice".into(),
                    from_uid: "alice".into(),
                    from_id: 2,
                    message: "hi".into(),
                    target_mode: 1,
                    target_id: 1,
                    peer_uid: "alice".into(),
                    from_self: false,
                    at: 1,
                },
            })
            .await;
        actor
            .handle_signal(SessionSignal::TextMessage {
                epoch: 0,
                message: crate::TextMessageView {
                    seq: 0,
                    history_cursor: 0,
                    from: "Self".into(),
                    from_uid: "self-uid".into(),
                    from_id: 1,
                    message: "echo".into(),
                    target_mode: 1,
                    target_id: 2,
                    peer_uid: "alice".into(),
                    from_self: true,
                    at: 2,
                },
            })
            .await;
        actor
            .handle_signal(SessionSignal::TextMessage {
                epoch: 0,
                message: crate::TextMessageView {
                    seq: 0,
                    history_cursor: 0,
                    from: "Alice".into(),
                    from_uid: "alice".into(),
                    from_id: 2,
                    message: "channel msg".into(),
                    target_mode: 2,
                    target_id: 9,
                    peer_uid: String::new(),
                    from_self: false,
                    at: 3,
                },
            })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::Poke, false),
                (SoundCueKind::DmReceive, false),
                (SoundCueKind::ChannelChatReceive, false),
            ]
        );
        actor.played_cues.clear();

        // 6. Mic / speaker toggles emit only on change; speaker_mute sets bypass_deafen=true.
        actor.apply_muted(true).unwrap();
        actor.apply_muted(true).unwrap();
        actor.apply_muted(false).unwrap();
        actor.apply_deafened(true).unwrap();
        actor.apply_deafened(true).unwrap();
        actor.apply_deafened(false).unwrap();
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::MicMute, false),
                (SoundCueKind::MicUnmute, false),
                (SoundCueKind::SpeakerMute, true),
                (SoundCueKind::SpeakerUnmute, false),
            ]
        );
        actor.played_cues.clear();

        // 7. Disabled master / group toggle suppresses normal cues while preview bypasses both.
        actor
            .set_sound_cues_config(
                SoundCuesSettings {
                    enabled: false,
                    volume_percent: 60,
                    events: SoundCueEventToggles {
                        poke: false,
                        ..Default::default()
                    },
                    ..SoundCuesSettings::default()
                },
                false,
            )
            .unwrap();
        actor
            .handle_signal(SessionSignal::Poked {
                epoch: 0,
                from: "Bob".into(),
                from_uid: "bob".into(),
                from_id: 3,
                message: "muted".into(),
            })
            .await;
        assert!(actor.played_cues.is_empty());
        actor.preview_sound_cue("poke".into()).unwrap();
        assert_eq!(actor.played_cues, vec![(SoundCueKind::Poke, true)]);

        // 8. Disconnected call / connection loss without active client does not emit Disconnect.
        actor.played_cues.clear();
        actor
            .set_sound_cues_config(SoundCuesSettings::default(), false)
            .unwrap();
        actor.disconnect().await.unwrap();
        actor.on_connection_lost("lost", "err".into(), true).await;
        assert!(actor.played_cues.is_empty());

        // 9. Active connection fires Disconnect once on loss/removal, and headless toggles reuse cues.
        let fake_client = Arc::new(tsclient_rs::Client::new(
            tsclient_rs::generateIdentity(0),
            "127.0.0.1:9987".into(),
            "Self".into(),
            tsclient_rs::ClientOptions::default(),
        ));
        actor.client = Some(fake_client);
        actor.state = SessionState::Connected {
            client_id: 1,
            channel_id: 9,
            screen_share_supported: false,
        };
        actor
            .handle_headless_hotkey(crate::HeadlessHotkeyAction::ToggleMic, true)
            .await;
        actor
            .handle_headless_tray_action(crate::HeadlessTrayAction::ToggleSpeaker)
            .await;
        actor.on_connection_lost("lost", "err".into(), false).await;
        actor.on_connection_lost("lost", "err".into(), false).await;
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::MicMute, false),
                (SoundCueKind::SpeakerMute, true),
                (SoundCueKind::Disconnect, false),
            ]
        );
    }

    #[test]
    fn sound_cue_decoded_cache_is_lazy_evicted_on_deep_sleep_and_not_populated_while_sleeping() {
        let mut actor = audio_actor();
        let poke_ogg = std::fs::read(
            std::path::PathBuf::from(env!("CARGO_MANIFEST_DIR"))
                .join("..")
                .join("..")
                .join("assets")
                .join("sounds")
                .join("poke.ogg"),
        )
        .expect("read poke.ogg");

        // Registering built-in cues stores compact compressed bytes without eager PCM decoding.
        actor.register_builtin_sound_cues(vec![("poke".into(), poke_ogg)]);
        assert_eq!(actor.sound_cue_store.builtin_bytes_len(), 1);
        assert_eq!(actor.sound_cue_store.decoded_cache_len(), 0);

        let generation = actor.sound_cue_store.source_generation(SoundCueKind::Poke);
        let samples: Arc<[f32]> = Arc::from(vec![0.1f32; 192]);

        // Foreground caches decoded PCM for low-latency repeat plays.
        actor.handle_sound_cue_decoded(
            SoundCueKind::Poke,
            generation,
            Arc::clone(&samples),
            0.8,
            false,
        );
        assert_eq!(actor.sound_cue_store.decoded_cache_len(), 1);

        // Entering DeepSleep evicts decoded PCM while keeping compressed built-ins.
        actor.set_power_mode(PowerMode::DeepSleep);
        assert_eq!(actor.sound_cue_store.decoded_cache_len(), 0);
        assert_eq!(actor.sound_cue_store.builtin_bytes_len(), 1);

        // Playing a cue during DeepSleep decodes transiently without retaining PCM in cache.
        actor.handle_sound_cue_decoded(
            SoundCueKind::Poke,
            generation,
            Arc::clone(&samples),
            0.8,
            false,
        );
        assert_eq!(actor.sound_cue_store.decoded_cache_len(), 0);

        // Returning to Foreground and disabling cues also evicts cached PCM.
        actor.set_power_mode(PowerMode::Foreground);
        actor.handle_sound_cue_decoded(
            SoundCueKind::Poke,
            generation,
            Arc::clone(&samples),
            0.8,
            false,
        );
        assert_eq!(actor.sound_cue_store.decoded_cache_len(), 1);
        actor
            .set_sound_cues_config(
                SoundCuesSettings {
                    enabled: false,
                    ..SoundCuesSettings::default()
                },
                false,
            )
            .unwrap();
        assert_eq!(actor.sound_cue_store.decoded_cache_len(), 0);

        // Stale source_generation decodes never repopulate the cache.
        actor
            .set_sound_cues_config(SoundCuesSettings::default(), false)
            .unwrap();
        actor.sound_cue_store.invalidate_source(SoundCueKind::Poke);
        actor.handle_sound_cue_decoded(SoundCueKind::Poke, generation, samples, 0.8, false);
        assert_eq!(actor.sound_cue_store.decoded_cache_len(), 0);
    }

    #[tokio::test]
    async fn extended_ts3_sound_cue_events_trigger_expected_kinds() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.self_channel_id = 5;

        let ch5 = ChannelView {
            icon_id: None,
            id: 5,
            parent_id: 0,
            order: Some(0),
            name: "Main".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        };
        let ch9 = ChannelView {
            id: 9,
            name: "Side".into(),
            ..ch5.clone()
        };
        actor.commit_snapshot(
            vec![ch5.clone(), ch9.clone()],
            vec![
                peer_row(1, "self-uid", 5),
                peer_row(2, "u2", 5),
                peer_row(3, "u3", 9),
            ],
            true,
        );
        assert!(actor.played_cues.is_empty());

        // Peer moved in / out by invoker, kicked in, connection lost, banned.
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 3,
                channel_id: 5,
                invoker_id: 99,
                reason_id: 1,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 3,
                channel_id: 9,
                invoker_id: 99,
                reason_id: 1,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 3,
                channel_id: 5,
                invoker_id: 99,
                reason_id: 4,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientLeft {
                epoch: 0,
                id: 3,
                reason_id: 3,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientLeft {
                epoch: 0,
                id: 2,
                reason_id: 6,
            })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::PeerMovedIn, false),
                (SoundCueKind::PeerMovedOut, false),
                (SoundCueKind::PeerKickedChannelIn, false),
                (SoundCueKind::PeerConnectionLost, false),
                (SoundCueKind::PeerBanned, false),
            ]
        );
        actor.played_cues.clear();

        // Server edited, groups, file transfer, PTT, away, permission/server errors.
        actor
            .handle_signal(SessionSignal::ServerEdited { epoch: 0 })
            .await;
        actor
            .handle_signal(SessionSignal::ClientServerGroupAdded {
                epoch: 0,
                client_id: 1,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientServerGroupRemoved {
                epoch: 0,
                client_id: 1,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientChannelGroupChanged {
                epoch: 0,
                client_id: 1,
                channel_id: 5,
                invoker_id: 20,
            })
            .await;
        actor
            .handle_signal(SessionSignal::FileTransferOutcome {
                epoch: 0,
                succeeded: true,
            })
            .await;
        actor
            .handle_signal(SessionSignal::FileTransferOutcome {
                epoch: 0,
                succeeded: false,
            })
            .await;
        actor.set_ptt_mode(true).unwrap();
        actor.set_ptt_active(true).unwrap();
        actor.set_ptt_active(false).unwrap();
        actor.apply_away(true);
        actor.apply_away(false);
        actor.play_command_error_cue(&SessionError::Protocol("err (id=2568)".into()));
        actor.play_command_error_cue(&SessionError::Protocol("other server error".into()));
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::ServerEdited, false),
                (SoundCueKind::GroupAssigned, false),
                (SoundCueKind::GroupRemoved, false),
                (SoundCueKind::ChannelGroupChanged, false),
                (SoundCueKind::FileTransferComplete, false),
                (SoundCueKind::FileTransferFailed, false),
                (SoundCueKind::PttStart, false),
                (SoundCueKind::PttStop, false),
                (SoundCueKind::AwayOn, false),
                (SoundCueKind::AwayOff, false),
                (SoundCueKind::InsufficientPermissions, false),
                (SoundCueKind::ServerError, false),
            ]
        );
        actor.played_cues.clear();

        // Talk power granted/revoked on self & peer recording/talk-request in current channel.
        actor
            .handle_signal(SessionSignal::ClientJoined {
                epoch: 0,
                client: peer_row(20, "u20", 5),
                avatar_hash: None,
            })
            .await;
        actor.played_cues.clear();
        actor
            .handle_signal(SessionSignal::ClientUpdated {
                epoch: 0,
                event: Box::new(tsclient_rs::ClientUpdatedEvent {
                    id: 1,
                    changes: tsclient_rs::ClientChanges {
                        is_talker: tsclient_rs::Patch::Set(true),
                        ..Default::default()
                    },
                    invoker_id: 20,
                    invoker_name: "Admin".into(),
                    invoker_uid: "u20".into(),
                    current: None,
                }),
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientUpdated {
                epoch: 0,
                event: Box::new(tsclient_rs::ClientUpdatedEvent {
                    id: 1,
                    changes: tsclient_rs::ClientChanges {
                        is_talker: tsclient_rs::Patch::Set(false),
                        ..Default::default()
                    },
                    invoker_id: 20,
                    invoker_name: "Admin".into(),
                    invoker_uid: "u20".into(),
                    current: None,
                }),
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientUpdated {
                epoch: 0,
                event: Box::new(tsclient_rs::ClientUpdatedEvent {
                    id: 20,
                    changes: tsclient_rs::ClientChanges {
                        is_recording: tsclient_rs::Patch::Set(true),
                        is_requesting_talk: tsclient_rs::Patch::Set(true),
                        ..Default::default()
                    },
                    invoker_id: 0,
                    invoker_name: String::new(),
                    invoker_uid: String::new(),
                    current: None,
                }),
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientUpdated {
                epoch: 0,
                event: Box::new(tsclient_rs::ClientUpdatedEvent {
                    id: 20,
                    changes: tsclient_rs::ClientChanges {
                        is_recording: tsclient_rs::Patch::Set(false),
                        ..Default::default()
                    },
                    invoker_id: 0,
                    invoker_name: String::new(),
                    invoker_uid: String::new(),
                    current: None,
                }),
            })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![
                (SoundCueKind::TalkPowerGranted, false),
                (SoundCueKind::TalkPowerRevoked, false),
                (SoundCueKind::PeerRecordingStart, false),
                (SoundCueKind::TalkPowerRequested, false),
                (SoundCueKind::PeerRecordingStop, false),
            ]
        );
    }

    #[tokio::test]
    async fn self_channel_switch_plays_channel_switched_once_and_ignores_server_auto_channel_group_change()
     {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        actor.apply_self_channel(5, None, None);

        let ch5 = ChannelView {
            icon_id: None,
            id: 5,
            parent_id: 0,
            order: Some(0),
            name: "Main".into(),
            description: String::new(),
            max_clients: None,
            max_clients_limited: None,
            password_protected: None,
        };
        let ch9 = ChannelView {
            id: 9,
            name: "Side".into(),
            ..ch5.clone()
        };
        actor.commit_snapshot(
            vec![ch5.clone(), ch9.clone()],
            vec![peer_row(1, "self-uid", 5)],
            true,
        );
        assert!(actor.played_cues.is_empty());

        // 1. Manual channel switch: Move plays ChannelSwitched, refresh_snapshot updates
        // self_channel_id, queued ClientMoved does not duplicate, and accompanying
        // ClientChannelGroupChanged (whether invoker_id is 0, self, or another id) is suppressed.
        let prev = actor.self_channel_id;
        actor.maybe_play_self_channel_move_cue(prev, 9, 0, 0);
        actor.apply_self_channel(9, None, None);
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 1,
                channel_id: 9,
                invoker_id: 0,
                reason_id: 0,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientChannelGroupChanged {
                epoch: 0,
                client_id: 1,
                channel_id: 9,
                invoker_id: 0,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientChannelGroupChanged {
                epoch: 0,
                client_id: 1,
                channel_id: 9,
                invoker_id: 1,
            })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![(SoundCueKind::ChannelSwitched, false)]
        );
        actor.played_cues.clear();

        // 2. Being moved by another user (admin=42): even if the server forwards invoker_id=42
        // in ClientChannelGroupChanged (before OR after ClientMoved), ONLY SelfMoved plays.
        actor.last_self_channel_change_at = None;
        // Pre-move burst: ClientChannelGroupChanged for destination channel 5 arrives first.
        actor
            .handle_signal(SessionSignal::ClientChannelGroupChanged {
                epoch: 0,
                client_id: 1,
                channel_id: 5,
                invoker_id: 42,
            })
            .await;
        // ViewUpdated + ClientMoved + post-move ClientChannelGroupChanged for channel 5.
        actor.apply_self_channel(5, None, None);
        actor
            .handle_signal(SessionSignal::ClientMoved {
                epoch: 0,
                id: 1,
                channel_id: 5,
                invoker_id: 42,
                reason_id: 1,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientChannelGroupChanged {
                epoch: 0,
                client_id: 1,
                channel_id: 5,
                invoker_id: 42,
            })
            .await;
        assert_eq!(actor.played_cues, vec![(SoundCueKind::SelfMoved, false)]);
        actor.played_cues.clear();

        // 3. Staying in the same channel (past the move suppression window):
        // self/server updates stay silent, while another user modifying our channel group plays.
        actor.last_self_channel_change_at = None;
        actor
            .handle_signal(SessionSignal::ClientChannelGroupChanged {
                epoch: 0,
                client_id: 1,
                channel_id: 5,
                invoker_id: 1,
            })
            .await;
        actor
            .handle_signal(SessionSignal::ClientChannelGroupChanged {
                epoch: 0,
                client_id: 1,
                channel_id: 5,
                invoker_id: 0,
            })
            .await;
        assert!(actor.played_cues.is_empty());

        actor
            .handle_signal(SessionSignal::ClientChannelGroupChanged {
                epoch: 0,
                client_id: 1,
                channel_id: 5,
                invoker_id: 42,
            })
            .await;
        assert_eq!(
            actor.played_cues,
            vec![(SoundCueKind::ChannelGroupChanged, false)]
        );
        actor.played_cues.clear();

        // 4. Initial client_is_talker=false notification does not falsely play TalkPowerRevoked.
        actor
            .handle_signal(SessionSignal::ClientUpdated {
                epoch: 0,
                event: Box::new(tsclient_rs::ClientUpdatedEvent {
                    id: 1,
                    changes: tsclient_rs::ClientChanges {
                        is_talker: tsclient_rs::Patch::Set(false),
                        ..Default::default()
                    },
                    invoker_id: 0,
                    invoker_name: String::new(),
                    invoker_uid: String::new(),
                    current: None,
                }),
            })
            .await;
        assert!(actor.played_cues.is_empty());
    }

    #[tokio::test]
    async fn incoming_poke_records_direct_message_without_playing_dm_receive_cue() {
        let mut actor = audio_actor();
        actor.self_client_id = Some(1);
        let mut rx = actor.events.subscribe();

        actor
            .handle_signal(SessionSignal::Poked {
                epoch: 0,
                from: "Alice".into(),
                from_uid: "alice-uid".into(),
                from_id: 7,
                message: "wake up".into(),
            })
            .await;

        assert_eq!(actor.played_cues, vec![(SoundCueKind::Poke, false)]);
        let first = rx.try_recv().expect("poked event");
        assert!(matches!(
            first,
            SessionEvent::Poked { ref from, ref message }
                if from == "Alice" && message == "wake up"
        ));
        let second = rx.try_recv().expect("poke recorded as direct message");
        assert!(matches!(
            second,
            SessionEvent::TextMessage(ref msg)
                if msg.target_mode == 1
                    && msg.peer_uid == "alice-uid"
                    && !msg.from_self
                    && msg.message == "[[flspeak:poke]]wake up"
        ));
    }
}
