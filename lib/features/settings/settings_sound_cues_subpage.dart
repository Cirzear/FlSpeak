part of 'settings_page.dart';

Future<String?> _pickSoundCueFile() async {
  const group = XTypeGroup(
    label: 'Audio',
    extensions: <String>['ogg', 'opus', 'wav', 'mp3', 'flac'],
  );
  final file = await openFile(acceptedTypeGroups: const <XTypeGroup>[group]);
  return file?.path;
}

Future<String?> _pickSoundPackFile() async {
  final isMobile =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  if (isMobile) {
    // Some mobile file pickers do not recognize the custom `.ts3_soundpack`
    // extension, so allow selecting any file and let Rust verify ZIP magic.
    const anyGroup = XTypeGroup(label: 'Sound pack');
    final file = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[anyGroup],
    );
    return file?.path;
  }
  const group = XTypeGroup(
    label: 'TS3 Sound Pack',
    extensions: <String>['ts3_soundpack', 'zip'],
  );
  final file = await openFile(acceptedTypeGroups: const <XTypeGroup>[group]);
  return file?.path;
}

final soundCueFilePickerProvider = Provider<Future<String?> Function()>(
  (ref) => _pickSoundCueFile,
);

final soundPackFilePickerProvider = Provider<Future<String?> Function()>(
  (ref) => _pickSoundPackFile,
);

mixin _SettingsSoundCuesSubpageMixin on _SettingsPageStateBase {
  bool _importingSoundPack = false;

  Widget _buildSoundCuesSubpageContent(AppLocalizations l10n) => Consumer(
    builder: (context, ref, _) {
      final soundCues = ref.watch(
        sessionViewProvider.select((view) => view.soundCues),
      );
      final customCueIds = <String>{
        for (final entry in soundCues.customFiles) entry.cueId,
      };
      final packCueIds = <String>{
        for (final entry in soundCues.packFiles) entry.cueId,
      };
      return SectionColumn(
        children: [
          generateSection(
            title: l10n.settingsSoundCues,
            items: [
              SettingsTile(
                key: const ValueKey('settings-sound-cues-enabled'),
                icon: Icons.notifications_active_outlined,
                title: l10n.settingsSoundCuesEnabled,
                trailing: Switch(
                  semanticLabel: l10n.settingsSoundCuesEnabled,
                  value: soundCues.enabled,
                  onChanged: (enabled) =>
                      _updateSoundCuesEnabled(ref, soundCues, enabled: enabled),
                ),
                onTap: () => _updateSoundCuesEnabled(
                  ref,
                  soundCues,
                  enabled: !soundCues.enabled,
                ),
              ),
              const _SoundCueVolumeTile(),
            ],
          ),
          generateSection(
            title: l10n.settingsSoundPack,
            items: [_buildSoundPackTile(l10n, ref, soundCues)],
          ),
          generateSection(
            title: l10n.settingsSoundCuesEvents,
            items: [
              for (final group in SoundCueGroup.values)
                _buildSoundCueGroupTile(
                  l10n,
                  ref,
                  soundCues: soundCues,
                  group: group,
                  hasCustom: cuesForGroup(group)
                      .any((cue) => customCueIds.contains(cue.id)),
                  hasPack: cuesForGroup(group)
                      .any((cue) => packCueIds.contains(cue.id)),
                ),
            ],
          ),
        ],
      );
    },
  );

  Widget _buildSoundPackTile(
    AppLocalizations l10n,
    WidgetRef ref,
    CoreSoundCuesSettings soundCues,
  ) {
    final activePack = soundCues.activePack;
    final title = activePack != null && activePack.name.trim().isNotEmpty
        ? activePack.name
        : l10n.settingsSoundPackBuiltin;
    String? subtitle;
    if (activePack != null) {
      final author = activePack.author.trim();
      final count = activePack.matchedCount;
      subtitle = author.isNotEmpty
          ? l10n.settingsSoundPackMetaWithAuthor(author, count)
          : l10n.settingsSoundPackMetaSummary(count);
    }

    return SettingsTile(
      key: const ValueKey('settings-sound-pack'),
      icon: Icons.library_music_outlined,
      title: title,
      subtitle: subtitle,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          TonalButton(
            key: const ValueKey('settings-sound-pack-import'),
            size: TonalButtonSize.compact,
            label: l10n.settingsSoundPackImport,
            onPressed: _importingSoundPack
                ? null
                : () => unawaited(_handleImportSoundPack(l10n, ref)),
          ),
          if (activePack != null)
            IconButton(
              key: const ValueKey('settings-sound-pack-clear'),
              semanticLabel: l10n.settingsSoundPackClear,
              onPressed: _importingSoundPack
                  ? null
                  : () => unawaited(_confirmClearSoundPack(l10n, ref)),
              icon: const GlyphIcon(AppGlyphs.reset),
            ),
        ],
      ),
    );
  }

  Future<void> _handleImportSoundPack(
    AppLocalizations l10n,
    WidgetRef ref,
  ) async {
    final picker = ref.read(soundPackFilePickerProvider);
    final path = await picker();
    if (!mounted || path == null || path.isEmpty) return;

    setState(() => _importingSoundPack = true);
    try {
      final report = await ref
          .read(sessionViewProvider.notifier)
          .importSoundPack(path);
      if (!mounted || report == null) return;
      final skippedTotal = report.skippedTtsCount + report.skippedInvalidCount;
      final noticeMessage = skippedTotal > 0
          ? l10n.settingsSoundPackImportedWithSkipped(
              report.pack.name,
              report.importedCount,
              skippedTotal,
            )
          : l10n.settingsSoundPackImported(
              report.pack.name,
              report.importedCount,
            );
      ref
          .read(noticeCenterProvider.notifier)
          .show(noticeMessage, tone: NoticeTone.info);
      if (report.skippedDetails.isNotEmpty) {
        await showAppModal<void>(
          context,
          title: l10n.settingsSoundPackSkippedTitle,
          builder: (modalContext) => _SoundPackSkippedDetailsModal(
            details: report.skippedDetails,
            closeLabel: l10n.commonClose,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _importingSoundPack = false);
      }
    }
  }

  Future<void> _confirmClearSoundPack(
    AppLocalizations l10n,
    WidgetRef ref,
  ) async {
    final confirmed = await showAppModal<bool>(
      context,
      title: l10n.settingsSoundPackClearTitle,
      builder: (modalContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.settingsSoundPackClearMessage,
            style: AppTextStyle.subheadline
                .of(modalContext)
                .copyWith(color: modalContext.scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          ModalActionBar(
            actions: [
              ModalAction(
                key: const ValueKey('settings-sound-pack-clear-cancel'),
                label: l10n.commonCancel,
                tone: ModalActionTone.secondary,
                onPressed: () => Navigator.of(modalContext).pop(false),
              ),
              ModalAction(
                key: const ValueKey('settings-sound-pack-clear-confirm'),
                label: l10n.settingsSoundPackClear,
                tone: ModalActionTone.destructive,
                onPressed: () => Navigator.of(modalContext).pop(true),
              ),
            ],
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final ok = await ref.read(sessionViewProvider.notifier).clearSoundPack();
    if (!mounted || !ok) return;
    ref
        .read(noticeCenterProvider.notifier)
        .show(l10n.settingsSoundPackCleared, tone: NoticeTone.info);
  }

  void _updateSoundCuesEnabled(
    WidgetRef ref,
    CoreSoundCuesSettings current, {
    required bool enabled,
  }) {
    unawaited(
      ref
          .read(sessionViewProvider.notifier)
          .setSoundCuesConfig(
            CoreSoundCuesSettings(
              enabled: enabled,
              volumePercent: current.volumePercent,
              events: current.events,
              activePack: current.activePack,
              packFiles: current.packFiles,
              customFiles: current.customFiles,
            ),
            persist: true,
          ),
    );
  }

  Widget _buildSoundCueGroupTile(
    AppLocalizations l10n,
    WidgetRef ref, {
    required CoreSoundCuesSettings soundCues,
    required SoundCueGroup group,
    required bool hasCustom,
    required bool hasPack,
  }) {
    final enabled = _isGroupEnabled(soundCues.events, group);
    final label = _soundCueGroupLabel(l10n, group);
    final subtitle = hasCustom
        ? l10n.settingsSoundCueCustom
        : (hasPack ? l10n.settingsSoundPackSourcePack : null);
    return SettingsTile(
      key: ValueKey('settings-sound-cue-group-${group.name}'),
      icon: _soundCueGroupIcon(group),
      title: label,
      subtitle: subtitle,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          IconButton(
            key: ValueKey('settings-sound-cue-group-${group.name}-open'),
            semanticLabel: label,
            onPressed: () => unawaited(
              showAppModal<void>(
                context,
                title: label,
                builder: (_) => _SoundCueGroupModal(group: group),
              ),
            ),
            icon: const Icon(Icons.tune_rounded, size: IconSizes.medium),
          ),
          Switch(
            semanticLabel: label,
            value: enabled,
            onChanged: (next) =>
                _toggleSoundCueGroup(ref, soundCues, group, next),
          ),
        ],
      ),
    );
  }

  void _toggleSoundCueGroup(
    WidgetRef ref,
    CoreSoundCuesSettings current,
    SoundCueGroup group,
    bool enabled,
  ) {
    final nextEvents = _withGroupEnabled(current.events, group, enabled);
    unawaited(
      ref
          .read(sessionViewProvider.notifier)
          .setSoundCuesConfig(
            CoreSoundCuesSettings(
              enabled: current.enabled,
              volumePercent: current.volumePercent,
              events: nextEvents,
              activePack: current.activePack,
              packFiles: current.packFiles,
              customFiles: current.customFiles,
            ),
            persist: true,
          ),
    );
  }
}

bool _isGroupEnabled(CoreSoundCueEventToggles toggles, SoundCueGroup group) =>
    switch (group) {
      SoundCueGroup.connection => toggles.connection,
      SoundCueGroup.selfChannel => toggles.selfChannel,
      SoundCueGroup.channel => toggles.channel,
      SoundCueGroup.channelAdmin => toggles.channelAdmin,
      SoundCueGroup.chat => toggles.chat,
      SoundCueGroup.poke => toggles.poke,
      SoundCueGroup.microphone => toggles.microphone,
      SoundCueGroup.speaker => toggles.speaker,
      SoundCueGroup.system => toggles.system,
      SoundCueGroup.screenShare => toggles.screenShare,
    };

CoreSoundCueEventToggles _withGroupEnabled(
  CoreSoundCueEventToggles toggles,
  SoundCueGroup group,
  bool enabled,
) => CoreSoundCueEventToggles(
  connection: group == SoundCueGroup.connection ? enabled : toggles.connection,
  selfChannel: group == SoundCueGroup.selfChannel
      ? enabled
      : toggles.selfChannel,
  channel: group == SoundCueGroup.channel ? enabled : toggles.channel,
  channelAdmin: group == SoundCueGroup.channelAdmin
      ? enabled
      : toggles.channelAdmin,
  chat: group == SoundCueGroup.chat ? enabled : toggles.chat,
  poke: group == SoundCueGroup.poke ? enabled : toggles.poke,
  microphone: group == SoundCueGroup.microphone ? enabled : toggles.microphone,
  speaker: group == SoundCueGroup.speaker ? enabled : toggles.speaker,
  system: group == SoundCueGroup.system ? enabled : toggles.system,
  screenShare: group == SoundCueGroup.screenShare
      ? enabled
      : toggles.screenShare,
);

IconData _soundCueGroupIcon(SoundCueGroup group) => switch (group) {
  SoundCueGroup.connection => Icons.link_rounded,
  SoundCueGroup.selfChannel => Icons.swap_horiz_rounded,
  SoundCueGroup.channel => Icons.meeting_room_outlined,
  SoundCueGroup.channelAdmin => Icons.folder_outlined,
  SoundCueGroup.chat => Icons.chat_bubble_outline_rounded,
  SoundCueGroup.poke => Icons.touch_app_outlined,
  SoundCueGroup.microphone => Icons.mic_none_rounded,
  SoundCueGroup.speaker => Icons.volume_up_outlined,
  SoundCueGroup.system => Icons.admin_panel_settings_outlined,
  SoundCueGroup.screenShare => Icons.screen_share_outlined,
};

String _soundCueGroupLabel(AppLocalizations l10n, SoundCueGroup group) =>
    switch (group) {
      SoundCueGroup.connection => l10n.settingsSoundCueGroupConnection,
      SoundCueGroup.selfChannel => l10n.settingsSoundCueGroupSelfChannel,
      SoundCueGroup.channel => l10n.settingsSoundCueGroupChannel,
      SoundCueGroup.channelAdmin => l10n.settingsSoundCueGroupChannelAdmin,
      SoundCueGroup.chat => l10n.settingsSoundCueGroupChat,
      SoundCueGroup.poke => l10n.settingsSoundCueGroupPoke,
      SoundCueGroup.microphone => l10n.settingsSoundCueGroupMicrophone,
      SoundCueGroup.speaker => l10n.settingsSoundCueGroupSpeaker,
      SoundCueGroup.system => l10n.settingsSoundCueGroupSystem,
      SoundCueGroup.screenShare => l10n.settingsSoundCueGroupScreenShare,
    };

String _soundCueLabel(AppLocalizations l10n, SoundCueKind cue) => switch (cue) {
  SoundCueKind.connect => l10n.settingsSoundCueConnect,
  SoundCueKind.connectFailed => l10n.settingsSoundCueConnectFailed,
  SoundCueKind.disconnect => l10n.settingsSoundCueDisconnect,
  SoundCueKind.connectionLost => l10n.settingsSoundCueConnectionLost,
  SoundCueKind.serverEdited => l10n.settingsSoundCueServerEdited,
  SoundCueKind.serverError => l10n.settingsSoundCueServerError,
  SoundCueKind.insufficientPermissions =>
    l10n.settingsSoundCueInsufficientPermissions,
  SoundCueKind.channelSwitched => l10n.settingsSoundCueChannelSwitched,
  SoundCueKind.selfMoved => l10n.settingsSoundCueSelfMoved,
  SoundCueKind.selfKickedChannel => l10n.settingsSoundCueSelfKickedChannel,
  SoundCueKind.selfKickedServer => l10n.settingsSoundCueSelfKickedServer,
  SoundCueKind.selfBanned => l10n.settingsSoundCueSelfBanned,
  SoundCueKind.channelJoin => l10n.settingsSoundCueChannelJoin,
  SoundCueKind.channelLeave => l10n.settingsSoundCueChannelLeave,
  SoundCueKind.peerMovedIn => l10n.settingsSoundCuePeerMovedIn,
  SoundCueKind.peerMovedOut => l10n.settingsSoundCuePeerMovedOut,
  SoundCueKind.peerConnectionLost => l10n.settingsSoundCuePeerConnectionLost,
  SoundCueKind.peerKickedChannel => l10n.settingsSoundCuePeerKickedChannel,
  SoundCueKind.peerKickedChannelIn => l10n.settingsSoundCuePeerKickedChannelIn,
  SoundCueKind.peerKickedServer => l10n.settingsSoundCuePeerKickedServer,
  SoundCueKind.peerBanned => l10n.settingsSoundCuePeerBanned,
  SoundCueKind.otherChannelJoin => l10n.settingsSoundCueOtherChannelJoin,
  SoundCueKind.otherChannelLeave => l10n.settingsSoundCueOtherChannelLeave,
  SoundCueKind.channelCreated => l10n.settingsSoundCueChannelCreated,
  SoundCueKind.channelEdited => l10n.settingsSoundCueChannelEdited,
  SoundCueKind.channelEditedOther => l10n.settingsSoundCueChannelEditedOther,
  SoundCueKind.channelDeleted => l10n.settingsSoundCueChannelDeleted,
  SoundCueKind.channelMoved => l10n.settingsSoundCueChannelMoved,
  SoundCueKind.channelChatReceive => l10n.settingsSoundCueChannelChatReceive,
  SoundCueKind.channelChatSend => l10n.settingsSoundCueChannelChatSend,
  SoundCueKind.serverChatReceive => l10n.settingsSoundCueServerChatReceive,
  SoundCueKind.serverChatSend => l10n.settingsSoundCueServerChatSend,
  SoundCueKind.dmReceive => l10n.settingsSoundCueDmReceive,
  SoundCueKind.dmSend => l10n.settingsSoundCueDmSend,
  SoundCueKind.poke => l10n.settingsSoundCuePoke,
  SoundCueKind.micUnmute => l10n.settingsSoundCueMicUnmute,
  SoundCueKind.micMute => l10n.settingsSoundCueMicMute,
  SoundCueKind.pttStart => l10n.settingsSoundCuePttStart,
  SoundCueKind.pttStop => l10n.settingsSoundCuePttStop,
  SoundCueKind.talkPowerGranted => l10n.settingsSoundCueTalkPowerGranted,
  SoundCueKind.talkPowerRevoked => l10n.settingsSoundCueTalkPowerRevoked,
  SoundCueKind.talkPowerRequested => l10n.settingsSoundCueTalkPowerRequested,
  SoundCueKind.awayOn => l10n.settingsSoundCueAwayOn,
  SoundCueKind.awayOff => l10n.settingsSoundCueAwayOff,
  SoundCueKind.speakerUnmute => l10n.settingsSoundCueSpeakerUnmute,
  SoundCueKind.speakerMute => l10n.settingsSoundCueSpeakerMute,
  SoundCueKind.groupAssigned => l10n.settingsSoundCueGroupAssigned,
  SoundCueKind.groupRemoved => l10n.settingsSoundCueGroupRemoved,
  SoundCueKind.channelGroupChanged => l10n.settingsSoundCueChannelGroupChanged,
  SoundCueKind.peerRecordingStart => l10n.settingsSoundCuePeerRecordingStart,
  SoundCueKind.peerRecordingStop => l10n.settingsSoundCuePeerRecordingStop,
  SoundCueKind.peerRecordingInChannel =>
    l10n.settingsSoundCuePeerRecordingInChannel,
  SoundCueKind.fileTransferComplete =>
    l10n.settingsSoundCueFileTransferComplete,
  SoundCueKind.fileTransferFailed => l10n.settingsSoundCueFileTransferFailed,
  SoundCueKind.streamStart => l10n.settingsSoundCueStreamStart,
  SoundCueKind.streamJoin => l10n.settingsSoundCueStreamJoin,
  SoundCueKind.streamStop => l10n.settingsSoundCueStreamStop,
};

class _SoundPackSkippedDetailsModal extends StatelessWidget {
  const _SoundPackSkippedDetailsModal({
    required this.details,
    required this.closeLabel,
  });

  final List<String> details;
  final String closeLabel;

  @override
  Widget build(BuildContext context) {
    final maxHeight = (MediaQuery.sizeOf(context).height * 0.45).clamp(
      180.0,
      400.0,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final line in details)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      line,
                      style: AppTextStyle.footnote
                          .of(context)
                          .copyWith(color: context.scheme.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        ModalActionBar(
          actions: [
            ModalAction(
              key: const ValueKey('settings-sound-pack-skipped-close'),
              label: closeLabel,
              tone: ModalActionTone.primary,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ],
    );
  }
}

class _SoundCueVolumeTile extends ConsumerStatefulWidget {
  const _SoundCueVolumeTile();

  @override
  ConsumerState<_SoundCueVolumeTile> createState() =>
      _SoundCueVolumeTileState();
}

class _SoundCueVolumeTileState extends ConsumerState<_SoundCueVolumeTile> {
  static const int _minVolume = 0;
  static const int _maxVolume = 100;

  int? _draggingVolume;
  SessionController? _controller;
  CoreSoundCuesSettings? _lastSettings;

  @override
  void initState() {
    super.initState();
    _controller = ref.read(sessionViewProvider.notifier);
  }

  @override
  void dispose() {
    if (_draggingVolume case final pending?) {
      final controller = _controller;
      final current = _lastSettings;
      if (controller != null && current != null) {
        unawaited(
          controller.setSoundCuesConfig(
            CoreSoundCuesSettings(
              enabled: current.enabled,
              volumePercent: pending,
              events: current.events,
              activePack: current.activePack,
              packFiles: current.packFiles,
              customFiles: current.customFiles,
            ),
            persist: true,
          ),
        );
      }
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final soundCues = ref.watch(
      sessionViewProvider.select((view) => view.soundCues),
    );
    _lastSettings = soundCues;
    final effectiveVolume = (_draggingVolume ?? soundCues.volumePercent).clamp(
      _minVolume,
      _maxVolume,
    );
    final formatted = '$effectiveVolume%';

    return DecorationListItem(
      key: const ValueKey('settings-sound-cues-volume'),
      leading: Icon(
        Icons.volume_up_rounded,
        size: IconSizes.standard,
        color: scheme.onSurfaceVariant,
      ),
      contentPadding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.settingsSoundCuesVolume,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.subheadline
                      .of(context)
                      .copyWith(color: scheme.onSurface),
                ),
              ),
              Text(
                formatted,
                key: const ValueKey('settings-sound-cues-volume-value'),
                style: AppTextStyle.subheadline
                    .of(context, emphasized: effectiveVolume != 100)
                    .copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
              ),
            ],
          ),
          MergeSemantics(
            child: Semantics(
              label: l10n.settingsSoundCuesVolume,
              child: Slider(
                key: const ValueKey('settings-sound-cues-volume-slider'),
                min: _minVolume.toDouble(),
                max: _maxVolume.toDouble(),
                divisions: _maxVolume,
                value: effectiveVolume.toDouble(),
                label: formatted,
                onChanged: (value) {
                  final next = value.round().clamp(_minVolume, _maxVolume);
                  final current = ref.read(sessionViewProvider).soundCues;
                  setState(() => _draggingVolume = next);
                  unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .setSoundCuesConfig(
                          CoreSoundCuesSettings(
                            enabled: current.enabled,
                            volumePercent: next,
                            events: current.events,
                            activePack: current.activePack,
                            packFiles: current.packFiles,
                            customFiles: current.customFiles,
                          ),
                          persist: false,
                        ),
                  );
                },
                onChangeEnd: (value) {
                  final next = value.round().clamp(_minVolume, _maxVolume);
                  final current = ref.read(sessionViewProvider).soundCues;
                  setState(() => _draggingVolume = null);
                  unawaited(
                    ref
                        .read(sessionViewProvider.notifier)
                        .setSoundCuesConfig(
                          CoreSoundCuesSettings(
                            enabled: current.enabled,
                            volumePercent: next,
                            events: current.events,
                            activePack: current.activePack,
                            packFiles: current.packFiles,
                            customFiles: current.customFiles,
                          ),
                          persist: true,
                        ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SoundCueGroupModal extends ConsumerWidget {
  const _SoundCueGroupModal({required this.group});

  final SoundCueGroup group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final soundCues = ref.watch(
      sessionViewProvider.select((view) => view.soundCues),
    );
    final customByCueId = <String, String>{
      for (final entry in soundCues.customFiles) entry.cueId: entry.filename,
    };
    final packByCueId = <String, String>{
      for (final entry in soundCues.packFiles) entry.cueId: entry.filename,
    };
    final cues = cuesForGroup(group);
    final maxHeight = (MediaQuery.sizeOf(context).height * 0.58).clamp(
      240.0,
      520.0,
    );

    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final cue in cues)
              Builder(
                builder: (context) {
                  final customName = customByCueId[cue.id];
                  final packName = packByCueId[cue.id];
                  final hasSource =
                      customName != null || packName != null || cue.hasBuiltin;
                  final statusLabel =
                      customName ??
                      (packName != null
                          ? l10n.settingsSoundPackSourcePack
                          : cue.hasBuiltin
                          ? l10n.settingsSoundCueDefault
                          : l10n.settingsSoundCueSilent);
                  return Padding(
                    key: ValueKey('sound-cue-${cue.id}'),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                _soundCueLabel(l10n, cue),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.subheadline
                                    .of(context)
                                    .copyWith(color: scheme.onSurface),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                statusLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: AppTextStyle.footnote
                                    .of(context)
                                    .copyWith(color: scheme.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton(
                          key: ValueKey('sound-cue-${cue.id}-preview'),
                          onPressed: hasSource
                              ? () => unawaited(
                                  ref
                                      .read(sessionViewProvider.notifier)
                                      .previewSoundCue(cue.id),
                                )
                              : null,
                          icon: Semantics(
                            label: l10n.settingsSoundCuePreview,
                            child: const Icon(Icons.play_arrow_rounded),
                          ),
                        ),
                        const SizedBox(width: 4),
                        TonalButton(
                          key: ValueKey('sound-cue-${cue.id}-replace'),
                          size: TonalButtonSize.compact,
                          label: l10n.settingsSoundCueReplace,
                          onPressed: () => unawaited(() async {
                            final picker = ref.read(soundCueFilePickerProvider);
                            final path = await picker();
                            if (!context.mounted ||
                                path == null ||
                                path.isEmpty) {
                              return;
                            }
                            await ref
                                .read(sessionViewProvider.notifier)
                                .setCustomSoundCue(cue.id, path);
                          }()),
                        ),
                        if (customName != null) ...[
                          const SizedBox(width: 4),
                          IconButton(
                            key: ValueKey('sound-cue-${cue.id}-reset'),
                            onPressed: () => unawaited(
                              ref
                                  .read(sessionViewProvider.notifier)
                                  .clearCustomSoundCue(cue.id),
                            ),
                            icon: Semantics(
                              label: l10n.settingsSoundCueReset,
                              child: const GlyphIcon(AppGlyphs.reset),
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
