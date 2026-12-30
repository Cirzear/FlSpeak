import 'dart:async';

import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Divider,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton;

import '../../core/models.dart';
import '../../core/notices.dart';
import '../../core/preferences.dart';
import '../../core/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ai_aura.dart';
import '../../widgets/monogram.dart';
import '../../widgets/prism.dart';
import '../connect/widgets/connect_auth_dialog.dart';
import '../workspace/admin/client_ban_dialog.dart';
import '../workspace/admin/client_description_dialog.dart';
import '../workspace/widgets/client_actions.dart';
import '../workspace/widgets/kick_client_dialog.dart';
import '../workspace/widgets/member_audio_dialog.dart';
import '../workspace/widgets/member_avatar.dart';
import '../workspace/widgets/member_permissions_dialog.dart';
import '../workspace/workspace_page.dart';
import 'direct_messages_state.dart';

/// 构造仅限私信状态下合法的菜单动作。
///
/// 明确排除任何依赖对方所在频道的操作（踢出频道、移动频道、频道发言权、频道组），
/// 仅保留私信互动与服务器级权限操作（戳一戳、本地音量、服务器组、编辑描述、踢出服务器、封禁）。
List<PopupMenuItem> buildDirectPeerActionItems({
  required BuildContext context,
  required DirectMessageThread thread,
  required AccessView? access,
  required bool connected,
  required bool busy,
  VoidCallback? onShowInfo,
}) {
  final l10n = AppLocalizations.of(context);
  final liveClient = thread.liveClient;
  final canOperateLive =
      liveClient != null && thread.isFromActiveServer && connected && !busy;

  return <PopupMenuItem>[
    if (onShowInfo != null)
      PopupMenuItem(
        glyph: AppGlyphs.account,
        label: l10n.dmPeerInfo,
        onPressed: onShowInfo,
      ),
    if (liveClient != null && thread.isFromActiveServer) ...[
      PopupMenuItem(
        glyph: AppGlyphs.poke,
        label: l10n.pokeAction,
        onPressed: canOperateLive
            ? () => unawaited(showPokeClientDialog(context, liveClient))
            : null,
      ),
      PopupMenuItem(
        glyph: AppGlyphs.volumeUp,
        label: l10n.memberLocalAudio,
        onPressed: canOperateLive
            ? () => unawaited(showMemberLocalAudio(context, liveClient))
            : null,
      ),
      if (access?.canManageMembers == true)
        PopupMenuItem(
          glyph: AppGlyphs.permissions,
          label: l10n.dmServerGroupsAction,
          onPressed: canOperateLive
              ? () => unawaited(
                  showMemberPermissions(
                    context,
                    liveClient,
                    serverGroupsOnly: true,
                  ),
                )
              : null,
        ),
      if (access?.canEditClientDescription == true)
        PopupMenuItem(
          glyph: AppGlyphs.edit,
          label: l10n.adminEditDescription,
          onPressed: canOperateLive
              ? () =>
                    unawaited(showClientDescriptionDialog(context, liveClient))
              : null,
        ),
      if (access?.canKickServer == true && access?.connectionEpoch != null)
        PopupMenuItem(
          glyph: AppGlyphs.personRemove,
          label: l10n.kickServer,
          danger: true,
          onPressed: canOperateLive
              ? () => unawaited(
                  showKickClient(
                    context,
                    liveClient,
                    KickTarget.server,
                    access!.connectionEpoch!,
                  ),
                )
              : null,
        ),
      if (access?.canBanClients == true)
        PopupMenuItem(
          glyph: AppGlyphs.personRemove,
          label: l10n.adminBanMember,
          danger: true,
          onPressed: canOperateLive
              ? () => unawaited(showClientBanDialog(context, liveClient))
              : null,
        ),
    ],
  ];
}

Future<void> showDirectPeerInfoSheet(
  BuildContext context,
  DirectMessageThreadKey threadKey,
) {
  return showWorkspaceDetailSheet(
    context,
    title: AppLocalizations.of(context).dmPeerInfo,
    glyph: AppGlyphs.account,
    child: DirectPeerInfoPane(threadKey: threadKey),
  );
}

/// 私信上下文中的对方资料与可用服务器级操作面板（不展示频道归属与频道级操作）。
class DirectPeerInfoPane extends ConsumerWidget {
  const DirectPeerInfoPane({required this.threadKey, super.key});

  final DirectMessageThreadKey threadKey;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final texts = context.texts;
    final compact = context.isCompact;
    final padding = EdgeInsets.all(compact ? 16.0 : 24.0);

    final thread = ref.watch(
      directMessageInboxProvider.select(
        (inbox) => inbox.threadByKey(threadKey),
      ),
    );
    if (thread == null) {
      return const SizedBox.shrink();
    }

    final access = ref.watch(
      sessionAccessProvider.select((value) => value.asData?.value),
    );
    final (:connected, :busy, :servers, :locallyMuted, :volumeOffsetPercent) =
        ref.watch(
          sessionViewProvider.select(
            (view) => (
              connected: view.connected,
              busy: view.busy,
              servers: view.servers,
              locallyMuted: view.isLocallyMuted(thread.peerUid),
              volumeOffsetPercent: view.memberVolumeOffsetFor(thread.peerUid),
            ),
          ),
        );

    final liveClient = thread.liveClient;
    final isAi = liveClient != null && isTsClawClient(liveClient);
    final canOperateLive =
        liveClient != null && thread.isFromActiveServer && connected && !busy;
    ServerProfileView? originServerProfile;
    for (final server in servers) {
      if (server.id == thread.serverId) {
        originServerProfile = server;
        break;
      }
    }

    final avatar = thread.isFromActiveServer
        ? SessionMemberAvatar(
            uid: thread.peerUid,
            nickname: thread.peerNickname,
            size: AvatarSize.large,
            aiAura: isAi,
          )
        : ClientAvatar(
            nickname: thread.peerNickname,
            size: AvatarSize.large,
            aiAura: isAi,
          );

    return SizedBox.expand(
      child: SingleChildScrollView(
        padding: padding,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SurfaceCard(
                  shape: AppShape.md,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(20),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            avatar,
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    thread.peerNickname,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: texts.headlineSmall?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      TonalChip(
                                        label: thread.isOnline
                                            ? l10n.dmPeerOnline
                                            : l10n.dmPeerOffline,
                                        color: thread.isOnline
                                            ? scheme.primaryContainer
                                            : scheme.surfaceContainerHighest,
                                        foregroundColor: thread.isOnline
                                            ? scheme.onPrimaryContainer
                                            : scheme.onSurfaceVariant,
                                      ),
                                      if (locallyMuted)
                                        TonalChip(
                                          label: l10n.memberLocallyMuted,
                                          color: scheme.errorContainer,
                                          foregroundColor:
                                              scheme.onErrorContainer,
                                        ),
                                      if (liveClient?.away == true)
                                        TonalChip(
                                          label:
                                              switch (liveClient?.awayMessage) {
                                                null || '' => l10n.memberAway,
                                                final msg =>
                                                  l10n.memberAwayWith(msg),
                                              },
                                          color: scheme.tertiaryContainer,
                                          foregroundColor:
                                              scheme.onTertiaryContainer,
                                        ),
                                      if (liveClient?.inputMuted == true)
                                        TonalChip(
                                          label: l10n.memberMicMuted,
                                          color: scheme.errorContainer,
                                          foregroundColor:
                                              scheme.onErrorContainer,
                                        ),
                                      if (liveClient?.outputMuted == true)
                                        TonalChip(
                                          label: l10n.memberSpeakerMuted,
                                          color: scheme.errorContainer,
                                          foregroundColor:
                                              scheme.onErrorContainer,
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1, thickness: 1),
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _InfoRow(
                              key: const ValueKey('dm-peer-origin-server'),
                              label: l10n.dmFromServer,
                              content: Row(
                                children: [
                                  ServerBadge(
                                    id: thread.serverId,
                                    size: 28,
                                    online: thread.isFromActiveServer,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          thread.serverName,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: texts.bodyMedium?.copyWith(
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        if (thread.serverAddress.isNotEmpty)
                                          Text(
                                            thread.serverAddress,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: texts.bodySmall?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  TonalChip(
                                    label: thread.isFromActiveServer
                                        ? l10n.dmServerConnected
                                        : l10n.dmServerNotConnected,
                                    color: thread.isFromActiveServer
                                        ? scheme.primaryContainer
                                        : scheme.surfaceContainerHighest,
                                    foregroundColor: thread.isFromActiveServer
                                        ? scheme.onPrimaryContainer
                                        : scheme.onSurfaceVariant,
                                  ),
                                ],
                              ),
                            ),
                            if (thread.peerUid.isNotEmpty)
                              _InfoRow(
                                key: const ValueKey('dm-peer-uid'),
                                label: l10n.memberUid,
                                onTap: () async {
                                  await Clipboard.setData(
                                    ClipboardData(text: thread.peerUid),
                                  );
                                  if (!context.mounted) return;
                                  ref
                                      .read(noticeCenterProvider.notifier)
                                      .show(
                                        l10n.commonCopied,
                                        tone: NoticeTone.info,
                                      );
                                },
                                content: Text(
                                  thread.peerUid,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: texts.bodyMedium?.copyWith(
                                    fontFamily: 'RobotoMono',
                                    letterSpacing: 0.2,
                                  ),
                                ),
                              ),
                            if (liveClient?.description != null &&
                                liveClient!.description!.trim().isNotEmpty)
                              _InfoRow(
                                label: l10n.dmPeerDescription,
                                content: Text(
                                  liveClient.description!.trim(),
                                  style: texts.bodyMedium,
                                ),
                              ),
                            if (liveClient != null)
                              _InfoRow(
                                label: l10n.memberLocalVolume,
                                content: Text(
                                  formatSignedPercent(volumeOffsetPercent),
                                  style: texts.bodyMedium?.copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            if (liveClient != null &&
                                (liveClient.clientType != ClientType.standard ||
                                    (liveClient.appName != null &&
                                        liveClient.appName!.isNotEmpty)))
                              _InfoRow(
                                label: l10n.memberClientSoftware,
                                content: Row(
                                  children: [
                                    if (isAi)
                                      const AiClientBadge(size: IconSizes.small)
                                    else
                                      Icon(
                                        liveClient.clientType == ClientType.bot
                                            ? Icons.smart_toy_rounded
                                            : Icons.electric_bolt_rounded,
                                        size: IconSizes.small,
                                        color:
                                            liveClient.clientType ==
                                                ClientType.bot
                                            ? scheme.tertiary
                                            : scheme.primary,
                                      ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        [
                                          liveClient.appName ??
                                              l10n.clientTypeBot,
                                          if (liveClient.appVersion != null &&
                                              liveClient.appVersion!.isNotEmpty)
                                            'v${liveClient.appVersion}',
                                        ].join(' '),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: texts.bodyMedium,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SurfaceCard(
                  shape: AppShape.md,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          l10n.dmActionsTitle,
                          style: texts.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        if (!thread.isFromActiveServer) ...[
                          Text(
                            l10n.dmActionsUnavailableOtherServer(
                              thread.serverName,
                            ),
                            style: texts.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                          if (originServerProfile != null) ...[
                            const SizedBox(height: 12),
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: OutlinedButton(
                                onPressed: busy
                                    ? null
                                    : () => unawaited(
                                        connectWithAuthPrompts(
                                          context: context,
                                          ref: ref,
                                          profile: originServerProfile!,
                                          nickname: ref
                                              .read(preferencesProvider)
                                              .nickname,
                                        ),
                                      ),
                                child: Text(l10n.dmConnectToServer),
                              ),
                            ),
                          ],
                        ] else if (liveClient == null) ...[
                          Text(
                            l10n.dmActionsUnavailableOffline,
                            style: texts.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ] else ...[
                          _ActionListTile(
                            key: const ValueKey('dm-action-poke'),
                            glyph: AppGlyphs.poke,
                            label: l10n.pokeAction,
                            onTap: canOperateLive
                                ? () => unawaited(
                                    showPokeClientDialog(context, liveClient),
                                  )
                                : null,
                          ),
                          _ActionListTile(
                            key: const ValueKey('dm-action-local-audio'),
                            glyph: AppGlyphs.volumeUp,
                            label: l10n.memberLocalAudio,
                            onTap: canOperateLive
                                ? () => unawaited(
                                    showMemberLocalAudio(context, liveClient),
                                  )
                                : null,
                          ),
                          if (access?.canManageMembers == true)
                            _ActionListTile(
                              key: const ValueKey('dm-action-server-groups'),
                              glyph: AppGlyphs.permissions,
                              label: l10n.dmServerGroupsAction,
                              onTap: canOperateLive
                                  ? () => unawaited(
                                      showMemberPermissions(
                                        context,
                                        liveClient,
                                        serverGroupsOnly: true,
                                      ),
                                    )
                                  : null,
                            ),
                          if (access?.canEditClientDescription == true)
                            _ActionListTile(
                              key: const ValueKey('dm-action-edit-description'),
                              glyph: AppGlyphs.edit,
                              label: l10n.adminEditDescription,
                              onTap: canOperateLive
                                  ? () => unawaited(
                                      showClientDescriptionDialog(
                                        context,
                                        liveClient,
                                      ),
                                    )
                                  : null,
                            ),
                          if (access?.canKickServer == true &&
                              access?.connectionEpoch != null)
                            _ActionListTile(
                              key: const ValueKey('dm-action-kick-server'),
                              glyph: AppGlyphs.personRemove,
                              label: l10n.kickServer,
                              danger: true,
                              onTap: canOperateLive
                                  ? () => unawaited(
                                      showKickClient(
                                        context,
                                        liveClient,
                                        KickTarget.server,
                                        access!.connectionEpoch!,
                                      ),
                                    )
                                  : null,
                            ),
                          if (access?.canBanClients == true)
                            _ActionListTile(
                              key: const ValueKey('dm-action-ban-server'),
                              glyph: AppGlyphs.personRemove,
                              label: l10n.adminBanMember,
                              danger: true,
                              onTap: canOperateLive
                                  ? () => unawaited(
                                      showClientBanDialog(context, liveClient),
                                    )
                                  : null,
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.label,
    required this.content,
    this.onTap,
    super.key,
  });

  final String label;
  final Widget content;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final body = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: context.texts.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          content,
        ],
      ),
    );
    if (onTap == null) {
      return body;
    }
    return AnimatedInkWell(
      customBorder: AppShape.sm,
      onTap: onTap,
      child: body,
    );
  }
}

class _ActionListTile extends StatelessWidget {
  const _ActionListTile({
    required this.glyph,
    required this.label,
    required this.onTap,
    this.danger = false,
    super.key,
  });

  final Glyph glyph;
  final String label;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final scheme = context.scheme;
    final color = danger ? scheme.error : scheme.onSurface;
    return AnimatedInkWell(
      customBorder: AppShape.sm,
      onTap: onTap,
      child: ListRow(
        leading: GlyphIcon(
          glyph,
          size: IconSizes.medium,
          color: onTap == null ? scheme.onSurfaceVariant : color,
        ),
        title: Text(
          label,
          style: context.texts.bodyMedium?.copyWith(
            color: onTap == null ? scheme.onSurfaceVariant : color,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
