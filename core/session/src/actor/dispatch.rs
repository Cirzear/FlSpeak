//! Actor 命令分发入口。

use super::*;

impl Actor {
    pub(super) async fn handle(&mut self, command: SessionCommand) -> bool {
        match command {
            SessionCommand::Shutdown => return false,
            SessionCommand::RegisterServer {
                label,
                address,
                options,
                reply,
            } => {
                let _ = reply.send(self.register(label, address, options).await);
            }
            SessionCommand::RemoveServer { id, reply } => {
                let _ = reply.send(self.remove(id).await);
            }
            SessionCommand::UpdateServer {
                id,
                label,
                address,
                options,
                reply,
            } => {
                let _ = reply.send(self.update_server(id, label, address, options));
            }
            SessionCommand::ResetSecretStore { reply } => {
                let _ = reply.send(self.reset_secret_store());
            }
            SessionCommand::ListServers { reply } => {
                let _ = reply.send(self.registry.profiles().to_vec());
            }
            SessionCommand::ListServerIcons { reply } => {
                let _ = reply.send(self.media.list_server_icons());
            }
            SessionCommand::LoadSelfAvatarSnapshot { reply } => {
                let (tx, rx) = oneshot::channel();
                self.media
                    .load_self_avatar_snapshot(self.store_path.clone(), move |bytes| {
                        let _ = tx.send(bytes);
                    });
                tokio::task::spawn_local(async move {
                    match rx.await {
                        Ok(bytes) => {
                            let _ = reply.send(Ok(bytes));
                        }
                        Err(_) => {
                            let _ = reply.send(Err(SessionError::Closed));
                        }
                    }
                });
            }
            SessionCommand::State { reply } => {
                let _ = reply.send(self.state.clone());
            }
            SessionCommand::Connect {
                id,
                nickname,
                options,
                abort_generation,
                reply,
            } => {
                if self.client.is_none() {
                    self.reconnect.begin_manual_connect(&id);
                }
                let _ = reply.send(
                    self.connect(&id, &nickname, options, false, abort_generation)
                        .await,
                );
            }
            SessionCommand::UsePrivilegeKey { token, reply } => {
                let result = self.use_privilege_key(token).await;
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::RetryConnect {
                generation,
                abort_generation,
            } => {
                if self.client.is_none()
                    && let Some(target) = self.reconnect.retry_target_for_generation(generation)
                {
                    let auth = target.to_reconnect_auth();
                    let _ = self
                        .connect(&target.id, &target.nickname, auth, true, abort_generation)
                        .await;
                }
            }
            SessionCommand::Disconnect { reply } => {
                let _ = reply.send(self.disconnect().await);
            }
            SessionCommand::SendText {
                target_mode,
                target_id,
                message,
                reply,
            } => {
                let result = self.send_text(target_mode, target_id, message).await;
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::SendChatComposing { client_id } => {
                let _ = self.send_chat_composing(client_id).await;
            }
            SessionCommand::ClosePrivateChat { client_id } => {
                let _ = self.close_private_chat(client_id).await;
            }
            SessionCommand::Poke {
                client_id,
                message,
                reply,
            } => {
                let result = self.poke_client(client_id, &message).await;
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::Move {
                client_id,
                channel_id,
                password,
                reply,
            } => {
                let supplied_password = password.clone();
                let is_self = self.self_client_id == Some(client_id);
                let prev_self_channel = self.self_channel_id;
                let result = self.move_to_channel(client_id, channel_id, password).await;
                if result.is_ok() {
                    if is_self {
                        self.media
                            .record_channel_password(channel_id, supplied_password.as_deref());
                        if prev_self_channel != channel_id {
                            self.directory.reset_on_channel_change();
                        }
                        if channel_id != 0 {
                            self.maybe_play_self_channel_move_cue(
                                prev_self_channel,
                                channel_id,
                                0,
                                0,
                            );
                            self.ensure_channel_subscribed(channel_id).await;
                        }
                    } else if channel_id != 0 {
                        self.on_peer_moved_channel(
                            client_id,
                            channel_id,
                            self.self_client_id.unwrap_or(0),
                            1,
                        );
                    }
                    let _ = self.refresh_snapshot(true).await;
                    if is_self && channel_id != 0 {
                        self.open_protocol_self_moved(channel_id);
                    }
                } else if is_self && matches!(result, Err(SessionError::ChannelPasswordRequired)) {
                    self.media.clear_channel_password(channel_id);
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListChannels { reply } => {
                reply_logged("list_channels", reply, self.list_channels().await);
            }
            SessionCommand::ChannelDescription { channel_id, reply } => {
                if self.client.is_some() {
                    self.ensure_channel_subscribed(channel_id).await;
                }
                let _ = reply.send(self.channel_description(channel_id).await);
            }
            SessionCommand::SubscribeChannel { channel_id, reply } => {
                let result = match self.connected() {
                    Ok(_) => {
                        self.ensure_channel_subscribed(channel_id).await;
                        Ok(())
                    }
                    Err(err) => Err(err),
                };
                reply_logged("subscribe_channel", reply, result);
            }
            SessionCommand::ListClients { reply } => {
                reply_logged("list_clients", reply, self.list_clients().await);
            }
            SessionCommand::RequestSnapshot { reply } => {
                self.directory.reset_permissions();
                reply_logged("request_snapshot", reply, self.refresh_snapshot(true).await);
            }
            SessionCommand::SampleNetwork { reply } => {
                let _ = reply.send(self.sample_network().await);
            }
            SessionCommand::Access { reply } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::access(&client, self.directory.channel_tools_mut())
                            .await
                            .map(|mut access| {
                                access.connection_epoch = Some(self.connection_epoch);
                                access
                            })
                    }
                    Err(error) => {
                        log_command_rejected("access", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::Kick {
                uid,
                client_id,
                channel_id,
                target,
                reason,
                connection_epoch,
                reply,
            } => {
                let result = if connection_epoch != self.connection_epoch {
                    // 只记目标与理由长度，绝不记录踢出理由原文。
                    tracing::warn!(
                        target: "session",
                        op = "kick",
                        code = "stale_epoch",
                        target_clid = client_id,
                        channel_id,
                        reason_len = reason.len(),
                        command_epoch = connection_epoch,
                        current_epoch = self.connection_epoch,
                        "session command rejected: connection changed"
                    );
                    Err(SessionError::Protocol("connection changed".into()))
                } else {
                    match self.connected() {
                        Ok(client) => {
                            crate::channel_tools::kick(
                                &client,
                                self.directory.channel_tools_mut(),
                                &uid,
                                client_id,
                                channel_id,
                                target,
                                &reason,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("kick", &error);
                            Err(error)
                        }
                    }
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::MemberGroups {
                uid,
                client_id,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::member_groups(
                            &client,
                            &uid,
                            client_id,
                            self.directory.channel_tools_mut(),
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("member_groups", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::SetMemberGroup {
                uid,
                client_id,
                group_id,
                channel_id,
                kind,
                enabled,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::set_member_group(
                            &client,
                            (&uid, client_id),
                            group_id,
                            channel_id,
                            kind,
                            enabled,
                            self.directory.channel_tools_mut(),
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("set_member_group", &error);
                        Err(error)
                    }
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListFiles {
                channel_id,
                path,
                password,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        self.ensure_channel_subscribed(channel_id).await;
                        let effective_password = self.media.resolved_channel_password(
                            channel_id,
                            (!password.is_empty()).then_some(password),
                        );
                        let listed = crate::channel_tools::files(
                            &client,
                            channel_id,
                            &path,
                            effective_password.as_deref().unwrap_or(""),
                        )
                        .await;
                        match &listed {
                            Ok(_) => self
                                .media
                                .record_channel_password(channel_id, effective_password.as_deref()),
                            Err(SessionError::ChannelPasswordRequired) => {
                                self.media.clear_channel_password(channel_id);
                            }
                            Err(_) => {}
                        }
                        listed
                    }
                    Err(error) => {
                        log_command_rejected("list_files", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::SetMuted { muted, reply } => {
                let res = self.apply_muted(muted);
                let ok = res.is_ok();
                reply_logged("set_muted", reply, res);
                if ok {
                    self.request_state_update().await;
                }
            }
            SessionCommand::SetDeafened { deafened, reply } => {
                let res = self.apply_deafened(deafened);
                let ok = res.is_ok();
                reply_logged("set_deafened", reply, res);
                if ok {
                    self.request_state_update().await;
                }
            }
            SessionCommand::SetAway { away, reply } => {
                self.apply_away(away);
                let _ = reply.send(Ok(()));
                self.request_state_update().await;
            }
            SessionCommand::SetMicTest {
                enabled,
                away_message,
                reply,
            } => match self.set_mic_test(enabled, away_message) {
                Ok(report) => {
                    let _ = reply.send(Ok(()));
                    if report {
                        self.request_state_update().await;
                    }
                }
                Err(err) => reply_logged("set_mic_test", reply, Err(err)),
            },
            SessionCommand::SetPttMode { enabled, reply } => {
                reply_logged("set_ptt_mode", reply, self.set_ptt_mode(enabled));
            }
            SessionCommand::SetPttActive { active, reply } => {
                reply_logged("set_ptt_active", reply, self.set_ptt_active(active));
            }
            SessionCommand::CancelIdentityUpgrade { reply } => {
                self.reconnect.cancel_identity_upgrade();
                self.hydration.update(|snap| {
                    snap.identity_upgrade_target = None;
                });
                if matches!(self.state, SessionState::Reconnecting { .. }) {
                    self.reconnect.disable_auto_reconnect();
                    self.active_server_id = None;
                    self.clear_recent_messages();
                    self.set_state(SessionState::Disconnected);
                }
                let _ = reply.send(Ok(()));
            }
            SessionCommand::IdentityUpgradeFinished {
                generation,
                level,
                error,
            } => match self
                .reconnect
                .finish_identity_upgrade(generation, level.is_some())
            {
                IdentityUpgradeFinish::StaleGeneration => return true,
                IdentityUpgradeFinish::Cancelled => {
                    self.hydration.update(|snap| {
                        snap.identity_upgrade_target = None;
                    });
                    tracing::info!(target: "session", generation, "identity upgrade cancelled");
                    if matches!(self.state, SessionState::Reconnecting { .. }) {
                        self.reconnect.disable_auto_reconnect();
                        self.active_server_id = None;
                        self.clear_recent_messages();
                        self.set_state(SessionState::Disconnected);
                    }
                }
                IdentityUpgradeFinish::Succeeded => {
                    self.hydration.update(|snap| {
                        snap.identity_upgrade_target = None;
                    });
                    if let Some(level) = level {
                        self.emit(SessionEvent::IdentityUpgraded { level });
                    }
                    self.schedule_reconnect();
                }
                IdentityUpgradeFinish::Failed { retry } => {
                    self.hydration.update(|snap| {
                        snap.identity_upgrade_target = None;
                    });
                    let detail = error.unwrap_or_else(|| "identity upgrade failed".into());
                    crate::log_warn!(error = detail; "identity upgrade failed");
                    self.emit(SessionEvent::Failed {
                        message: crate::notices::SESSION_IDENTITY_UPGRADE_FAILED.into(),
                    });
                    if retry {
                        self.schedule_reconnect();
                    } else if matches!(self.state, SessionState::Reconnecting { .. }) {
                        self.abandon_reconnect_to_disconnected();
                    }
                }
            },
            SessionCommand::SetAutoReconnect { enabled, reply } => {
                self.reconnect.set_auto_reconnect(enabled);
                let _ = reply.send(Ok(()));
            }
            SessionCommand::ListAudioDevices { reply } => {
                self.spawn_list_audio_devices(reply);
            }
            SessionCommand::SetAudioDevices {
                input,
                output,
                reply,
            } => {
                reply_logged(
                    "set_audio_devices",
                    reply,
                    self.set_audio_devices(input, output),
                );
            }
            SessionCommand::SetMicGain {
                gain_db,
                persist,
                reply,
            } => {
                reply_logged("set_mic_gain", reply, self.set_mic_gain(gain_db, persist));
            }
            SessionCommand::SetMemberAudio {
                uid,
                volume_offset_percent,
                muted,
                persist,
                reply,
            } => {
                reply_logged(
                    "set_member_audio",
                    reply,
                    self.set_member_audio(uid, volume_offset_percent, muted, persist),
                );
            }
            SessionCommand::RegisterBuiltinSoundCues { assets, reply } => {
                self.register_builtin_sound_cues(assets);
                let _ = reply.send(Ok(()));
            }
            SessionCommand::SetSoundCuesConfig {
                config,
                persist,
                reply,
            } => {
                reply_logged(
                    "set_sound_cues_config",
                    reply,
                    self.set_sound_cues_config(config, persist),
                );
            }
            SessionCommand::SetCustomSoundCue {
                cue_id,
                source_path,
                reply,
            } => {
                self.spawn_set_custom_sound_cue(cue_id, source_path, reply);
            }
            SessionCommand::ClearCustomSoundCue { cue_id, reply } => {
                reply_logged(
                    "clear_custom_sound_cue",
                    reply,
                    self.clear_custom_sound_cue(cue_id),
                );
            }
            SessionCommand::ImportSoundPack {
                archive_path,
                reply,
            } => {
                self.spawn_import_sound_pack(archive_path, reply);
            }
            SessionCommand::ClearSoundPack { reply } => {
                reply_logged("clear_sound_pack", reply, self.clear_sound_pack());
            }
            SessionCommand::PreviewSoundCue { cue_id, reply } => {
                reply_logged("preview_sound_cue", reply, self.preview_sound_cue(cue_id));
            }
            SessionCommand::SetMicPermitted { granted, reply } => {
                let changed = self.mic_permitted != granted;
                let res = self.set_mic_permitted(granted);
                let ok = res.is_ok();
                reply_logged("set_mic_permitted", reply, res);
                if ok && changed && self.client.is_some() {
                    self.request_state_update().await;
                }
            }
            SessionCommand::UploadFile {
                local_path,
                remote_path,
                channel_id,
                password,
                overwrite,
                reply,
            } => {
                let _ = reply.send(
                    self.upload_file(local_path, remote_path, channel_id, password, overwrite)
                        .await,
                );
            }
            SessionCommand::UploadAvatar { bytes, reply } => {
                let _ = reply.send(self.upload_avatar(bytes).await);
            }
            SessionCommand::DeleteAvatar { reply } => {
                let _ = reply.send(self.delete_avatar().await);
            }
            SessionCommand::FetchIcon { icon_id, reply } => {
                self.fetch_channel_icon(icon_id, reply);
            }
            SessionCommand::FetchAvatar { uid, reply } => {
                self.fetch_avatar(uid, reply);
            }
            SessionCommand::DownloadFile {
                remote_path,
                local_path,
                channel_id,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.download_file(remote_path, local_path, channel_id, password)
                        .await,
                );
            }
            SessionCommand::CancelTransfer { id, reply } => {
                let _ = reply.send(self.cancel_transfer(id).await);
            }
            SessionCommand::ChannelFileAccess { channel_id, reply } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::channel_tools::channel_file_access(
                            &client,
                            self.directory.channel_tools_mut(),
                            channel_id,
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("channel_file_access", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::CreateDirectory {
                channel_id,
                path,
                password,
                reply,
            } => {
                let _ = reply.send(self.create_directory(channel_id, path, password).await);
            }
            SessionCommand::InspectDirectory {
                channel_id,
                path,
                password,
                reply,
            } => {
                let _ = reply.send(self.inspect_directory(channel_id, path, password).await);
            }
            SessionCommand::RenameFile {
                channel_id,
                old_path,
                new_path,
                is_directory,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.rename_file(channel_id, old_path, new_path, is_directory, password)
                        .await,
                );
            }
            SessionCommand::DeleteFile {
                channel_id,
                path,
                is_directory,
                password,
                reply,
            } => {
                let _ = reply.send(
                    self.delete_file(channel_id, path, is_directory, password)
                        .await,
                );
            }
            SessionCommand::UploadChannelImage {
                channel_id,
                bytes,
                password,
                on_progress,
                reply,
            } => {
                let _ = reply.send(
                    self.upload_channel_image(channel_id, bytes, password, on_progress)
                        .await,
                );
            }
            SessionCommand::FetchChannelImage {
                channel_id,
                remote_path,
                on_progress,
                reply,
            } => {
                self.fetch_channel_image(channel_id, remote_path, on_progress, reply);
            }
            SessionCommand::JoinStream {
                stream_id,
                source_clid,
                reply,
            } => {
                let _ = reply.send(self.join_stream(stream_id, source_clid));
            }
            SessionCommand::LeaveStream { stream_id, reply } => {
                self.leave_stream(stream_id, reply);
            }
            SessionCommand::SendStreamAnswer {
                stream_id,
                target_clid,
                sdp,
                reply,
            } => {
                self.send_stream_answer(stream_id, target_clid, sdp, reply);
            }
            SessionCommand::SendStreamIceCandidate {
                stream_id,
                target_clid,
                sdp,
                mid,
                m_line,
                reply,
            } => {
                self.send_stream_ice_candidate(stream_id, target_clid, sdp, mid, m_line, reply);
            }
            SessionCommand::StartScreenShare {
                name,
                audio,
                bitrate,
                viewer_limit,
                reply,
            } => {
                self.start_screen_share(name, audio, bitrate, viewer_limit, reply);
            }
            SessionCommand::StopScreenShare { reply } => {
                self.stop_screen_share(reply);
            }
            SessionCommand::RespondStreamJoinRequest {
                viewer_clid,
                accept,
                offer_sdp,
                reply,
            } => {
                self.respond_stream_join_request(viewer_clid, accept, offer_sdp, reply);
            }
            SessionCommand::SendPublisherIceCandidate {
                viewer_clid,
                sdp,
                mid,
                m_line,
                reply,
            } => {
                self.send_publisher_ice_candidate(viewer_clid, sdp, mid, m_line, reply);
            }
            SessionCommand::KickStreamViewer { viewer_clid, reply } => {
                self.kick_stream_viewer(viewer_clid, reply);
            }
            SessionCommand::QueryPeerIdentity { target_clid, reply } => {
                let _ = reply.send(self.query_peer_identity(target_clid));
            }
            SessionCommand::FetchBotCommands {
                target_clid,
                target_uid,
                reply,
            } => {
                let _ = reply.send(self.fetch_bot_commands(target_clid, &target_uid));
            }
            SessionCommand::SetPowerMode { mode, reply } => {
                self.set_power_mode(mode);
                let _ = reply.send(Ok(()));
            }
            SessionCommand::SyncAudioSettings(mut audio) => {
                if !self.store_path.as_os_str().is_empty()
                    && let Ok((input, output, mic_gains, member_audio, sound_cues)) =
                        SettingsManager::with(|s| {
                            (
                                s.audio.input_device_id.clone(),
                                s.audio.output_device_id.clone(),
                                s.audio.mic_gains.clone(),
                                s.audio.member_audio.clone(),
                                s.audio.sound_cues.clone(),
                            )
                        })
                {
                    audio.input_device_id = input;
                    audio.output_device_id = output;
                    audio.mic_gains = mic_gains;
                    audio.member_audio = member_audio;
                    audio.sound_cues = sound_cues;
                }
                self.apply_audio_settings(&audio);
            }
            SessionCommand::Hydrate { reply } => {
                let _ = reply.send(self.build_hydration_snapshot());
            }
            SessionCommand::HandleHeadlessHotkey { action, pressed } => {
                self.handle_headless_hotkey(action, pressed).await;
            }
            SessionCommand::HandleHeadlessTrayAction { action } => {
                self.handle_headless_tray_action(action).await;
            }
            SessionCommand::LoadHistoryPage {
                target_mode,
                target_id,
                peer_uid,
                before_cursor,
                limit,
                reply,
            } => {
                let _ = reply.send(
                    self.load_history_page(target_mode, target_id, peer_uid, before_cursor, limit)
                        .await,
                );
            }
            SessionCommand::ClearHistory { reply } => {
                let _ = reply.send(self.clear_history().await);
            }
            SessionCommand::ClearMediaCache { reply } => {
                let result = self
                    .media
                    .clear_media_cache(&self.store_path)
                    .await
                    .map_err(|err| {
                        tracing::warn!(
                            target: "session",
                            error = %err,
                            "failed to clear media cache"
                        );
                        SessionError::Storage(err)
                    });
                if result.is_ok() {
                    tracing::info!(target: "session", "media cache cleared");
                }
                let _ = reply.send(result);
            }
            SessionCommand::UpdateNickname { nickname, reply } => {
                reply_logged(
                    "update_nickname",
                    reply,
                    self.update_nickname(nickname).await,
                );
            }
            SessionCommand::GetChannelDetails { channel_id, reply } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::admin::channels::get_channel_details(&client, channel_id).await
                    }
                    Err(error) => {
                        log_command_rejected("get_channel_details", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::CreateChannel {
                input,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "create_channel",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => crate::admin::channels::create_channel(&client, &input).await,
                        Err(error) => {
                            log_command_rejected("create_channel", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    let _ = self.refresh_snapshot(true).await;
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::EditChannel {
                input,
                connection_epoch,
                reply,
            } => {
                let channel_id = input.channel_id;
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "edit_channel",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => crate::admin::channels::edit_channel(&client, &input).await,
                        Err(error) => {
                            log_command_rejected("edit_channel", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    self.emit(SessionEvent::ChannelDescriptionsInvalidated {
                        channel_ids: vec![channel_id],
                    });
                    let _ = self.refresh_snapshot(true).await;
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::MoveChannel {
                channel_id,
                parent_id,
                order,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "move_channel",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::channels::move_channel(
                                &client, channel_id, parent_id, order,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("move_channel", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    let _ = self.refresh_snapshot(true).await;
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::DeleteChannel {
                channel_id,
                force,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "delete_channel",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::channels::delete_channel(&client, channel_id, force).await
                        }
                        Err(error) => {
                            log_command_rejected("delete_channel", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    let _ = self.refresh_snapshot(true).await;
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::GetServerDetails { reply } => {
                let result = match self.connected() {
                    Ok(client) => crate::admin::server::get_server_details(&client).await,
                    Err(error) => {
                        log_command_rejected("get_server_details", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::EditServer {
                input,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "edit_server",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => crate::admin::server::edit_server(&client, &input).await,
                        Err(error) => {
                            log_command_rejected("edit_server", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::MoveClientAdmin {
                uid,
                client_id,
                target_channel_id,
                password,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "move_client_admin",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::clients::move_client(
                                &client,
                                &uid,
                                client_id,
                                target_channel_id,
                                password,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("move_client_admin", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    let _ = self.refresh_snapshot(true).await;
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::BanClient {
                uid,
                client_id,
                duration_seconds,
                reason,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "ban_client",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::clients::ban_client(
                                &client,
                                &uid,
                                client_id,
                                duration_seconds,
                                &reason,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("ban_client", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::EditClientDescription {
                uid,
                client_id,
                description,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "edit_client_description",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::clients::edit_client_description(
                                &client,
                                &uid,
                                client_id,
                                &description,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("edit_client_description", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::SetClientTalker {
                uid,
                client_id,
                is_talker,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "set_client_talker",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::clients::set_client_talker(
                                &client, &uid, client_id, is_talker,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("set_client_talker", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListBans { reply } => {
                let result = match self.connected() {
                    Ok(client) => crate::admin::server::list_bans(&client).await,
                    Err(error) => {
                        log_command_rejected("list_bans", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::AddBan {
                input,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "add_ban",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => crate::admin::server::add_ban(&client, &input).await,
                        Err(error) => {
                            log_command_rejected("add_ban", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::DeleteBan {
                ban_id,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "delete_ban",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => crate::admin::server::delete_ban(&client, ban_id).await,
                        Err(error) => {
                            log_command_rejected("delete_ban", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::DeleteAllBans {
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "delete_all_bans",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => crate::admin::server::delete_all_bans(&client).await,
                        Err(error) => {
                            log_command_rejected("delete_all_bans", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListPrivilegeKeys { reply } => {
                let result = match self.connected() {
                    Ok(client) => crate::admin::server::list_privilege_keys(&client).await,
                    Err(error) => {
                        log_command_rejected("list_privilege_keys", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::CreatePrivilegeKey {
                input,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "create_privilege_key",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::server::add_privilege_key(&client, &input).await
                        }
                        Err(error) => {
                            log_command_rejected("create_privilege_key", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::DeletePrivilegeKey {
                token,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "delete_privilege_key",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::server::delete_privilege_key(&client, &token).await
                        }
                        Err(error) => {
                            log_command_rejected("delete_privilege_key", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListAdminGroups { reply } => {
                let result = match self.connected() {
                    Ok(client) => crate::admin::groups::list_admin_groups(&client).await,
                    Err(error) => {
                        log_command_rejected("list_admin_groups", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::CreateServerGroup {
                name,
                source_group_id,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "create_server_group",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::create_server_group(
                                &client,
                                &name,
                                source_group_id,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("create_server_group", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    self.directory.reset_permissions();
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::RenameServerGroup {
                group_id,
                name,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "rename_server_group",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::rename_server_group(&client, group_id, &name)
                                .await
                        }
                        Err(error) => {
                            log_command_rejected("rename_server_group", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    self.directory.reset_permissions();
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::DeleteServerGroup {
                group_id,
                force,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "delete_server_group",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::delete_server_group(&client, group_id, force)
                                .await
                        }
                        Err(error) => {
                            log_command_rejected("delete_server_group", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    self.directory.reset_permissions();
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListServerGroupMembers { group_id, reply } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::admin::groups::list_server_group_members(&client, group_id).await
                    }
                    Err(error) => {
                        log_command_rejected("list_server_group_members", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::AddServerGroupMember {
                group_id,
                client_db_id,
                uid,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "add_server_group_member",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::add_server_group_member(
                                &client,
                                group_id,
                                client_db_id,
                                uid.as_deref(),
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("add_server_group_member", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::RemoveServerGroupMember {
                group_id,
                client_db_id,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "remove_server_group_member",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::remove_server_group_member(
                                &client,
                                group_id,
                                client_db_id,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("remove_server_group_member", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::CreateChannelGroup {
                name,
                source_group_id,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "create_channel_group",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::create_channel_group(
                                &client,
                                &name,
                                source_group_id,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("create_channel_group", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    self.directory.reset_permissions();
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::RenameChannelGroup {
                group_id,
                name,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "rename_channel_group",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::rename_channel_group(&client, group_id, &name)
                                .await
                        }
                        Err(error) => {
                            log_command_rejected("rename_channel_group", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    self.directory.reset_permissions();
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::DeleteChannelGroup {
                group_id,
                force,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "delete_channel_group",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::delete_channel_group(&client, group_id, force)
                                .await
                        }
                        Err(error) => {
                            log_command_rejected("delete_channel_group", &error);
                            Err(error)
                        }
                    },
                };
                if result.is_ok() {
                    self.directory.reset_permissions();
                } else if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::ListChannelGroupMembers {
                group_id,
                channel_id,
                reply,
            } => {
                let result = match self.connected() {
                    Ok(client) => {
                        crate::admin::groups::list_channel_group_members(
                            &client, group_id, channel_id,
                        )
                        .await
                    }
                    Err(error) => {
                        log_command_rejected("list_channel_group_members", &error);
                        Err(error)
                    }
                };
                let _ = reply.send(result);
            }
            SessionCommand::SetChannelGroupMember {
                group_id,
                channel_id,
                client_db_id,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "set_channel_group_member",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::set_channel_group_member(
                                &client,
                                group_id,
                                channel_id,
                                client_db_id,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("set_channel_group_member", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
            SessionCommand::RemoveChannelGroupMember {
                channel_id,
                client_db_id,
                connection_epoch,
                reply,
            } => {
                let result = match crate::admin::check_epoch(
                    connection_epoch,
                    self.connection_epoch,
                    "remove_channel_group_member",
                ) {
                    Err(error) => Err(error),
                    Ok(()) => match self.connected() {
                        Ok(client) => {
                            crate::admin::groups::remove_channel_group_member(
                                &client,
                                channel_id,
                                client_db_id,
                            )
                            .await
                        }
                        Err(error) => {
                            log_command_rejected("remove_channel_group_member", &error);
                            Err(error)
                        }
                    },
                };
                if let Err(ref err) = result {
                    self.play_command_error_cue(err);
                }
                let _ = reply.send(result);
            }
        }
        true
    }
}
