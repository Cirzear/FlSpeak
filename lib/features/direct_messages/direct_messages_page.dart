import 'dart:async';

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
import '../../core/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ai_aura.dart';
import '../../widgets/app_navigation_sidebar.dart';
import '../../widgets/common.dart';
import '../../widgets/compact_navigation_shell.dart';
import '../../widgets/monogram.dart';
import '../../widgets/prism.dart';
import '../../widgets/scaffold/scaffold.dart' as app_scaffold;
import '../connect/widgets/relative_time.dart';
import '../workspace/widgets/member_avatar.dart';
import 'direct_message_thread_page.dart';
import 'direct_messages_state.dart';
import 'direct_peer_actions.dart';

/// 底部导航「私信」根页：展示收到的私信列表、来源服务器、对方资料入口与私信可用权限操作。
class DirectMessagesPage extends ConsumerWidget {
  const DirectMessagesPage({super.key});

  void _openThread(
    BuildContext context,
    WidgetRef ref,
    DirectMessageThread thread, {
    required bool compact,
  }) {
    ref.read(directMessageInboxProvider.notifier).selectThread(thread.key);
    if (compact) {
      unawaited(
        Navigator.of(context).push(
          CardPageRoute<void>(
            builder: (_) => DirectMessageThreadPage(threadKey: thread.key),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final compact = context.isCompact;
    final inbox = ref.watch(directMessageInboxProvider);
    final tabScope = CompactRootTabScope.maybeOf(context);
    final isActiveTab = tabScope == null || tabScope.activeTabIndex == 2;

    Widget buildList(BuildContext bodyContext) {
      final safePadding = MediaQuery.paddingOf(bodyContext);
      final bottomInset =
          CompactBottomInsetScope.of(bodyContext) + safePadding.bottom + 16.0;
      if (inbox.threads.isEmpty) {
        return Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: EmptyState(
            icon: Icons.chat_bubble_outline_rounded,
            title: l10n.dmEmptyTitle,
            body: l10n.dmEmptyHint,
          ),
        );
      }
      return PrismListView(
        padding: EdgeInsets.fromLTRB(12, 8, 12, bottomInset),
        gap: 8,
        itemCount: inbox.threads.length,
        itemBuilder: (context, index) {
          final thread = inbox.threads[index];
          final selected = !compact && inbox.selectedKey == thread.key;
          return _DirectThreadCard(
            key: ValueKey('dm-thread-${thread.serverId}-${thread.peerUid}'),
            thread: thread,
            selected: selected,
            onTap: () => _openThread(context, ref, thread, compact: compact),
            onShowInfo: () =>
                unawaited(showDirectPeerInfoSheet(context, thread.key)),
          );
        },
      );
    }

    final listScaffold = app_scaffold.Scaffold(
      title: l10n.dmTitle,
      body: Builder(
        builder: (bodyContext) => AppBarClearance(
          child: buildList(bodyContext),
        ),
      ),
    );

    if (compact) {
      return PopScope(
        canPop: !isActiveTab || tabScope?.onExitToHome == null,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || !isActiveTab) return;
          tabScope?.onExitToHome?.call();
        },
        child: listScaffold,
      );
    }

    final activeKey =
        inbox.selectedKey ??
        (inbox.threads.isNotEmpty ? inbox.threads.first.key : null);

    return Material(
      color: context.pageColor,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppNavigationSidebar(
            selectedDestination: AppNavDestination.directMessages,
          ),
          Expanded(
            child: SidebarContentInset(
              hasSidebar: true,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 340,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: BorderDirectional(
                          end: BorderSide(
                            color: dividerColorOf(context),
                            width: 1,
                          ),
                        ),
                      ),
                      child: listScaffold,
                    ),
                  ),
                  Expanded(
                    child: activeKey != null
                        ? DirectMessageThreadPage(
                            threadKey: activeKey,
                            embedded: true,
                          )
                        : EmptyState(
                            icon: Icons.chat_bubble_outline_rounded,
                            title: l10n.dmEmptyTitle,
                            body: l10n.dmEmptyHint,
                          ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DirectThreadCard extends ConsumerWidget {
  const _DirectThreadCard({
    required this.thread,
    required this.selected,
    required this.onTap,
    required this.onShowInfo,
    super.key,
  });

  final DirectMessageThread thread;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onShowInfo;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final texts = context.texts;
    final access = ref.watch(
      sessionAccessProvider.select((value) => value.asData?.value),
    );
    final (:connected, :busy) = ref.watch(
      sessionViewProvider.select(
        (view) => (connected: view.connected, busy: view.busy),
      ),
    );

    final isAi =
        thread.liveClient != null && isTsClawClient(thread.liveClient!);
    final preview = thread.isTyping
        ? l10n.dmTyping
        : (parsePokeMessageNote(thread.lastMessage.text) != null
              ? formatPokeRecordText(
                  l10n: l10n,
                  message: thread.lastMessage,
                  peerNickname: thread.peerNickname,
                )
              : (thread.lastMessage.fromSelf
                    ? l10n.dmYouPrefix(thread.lastMessage.text)
                    : thread.lastMessage.text));
    final timeLabel = lastConnectedLabel(context, thread.lastMessage.at);
    final menuItems = buildDirectPeerActionItems(
      context: context,
      thread: thread,
      access: access,
      connected: connected,
      busy: busy,
      onShowInfo: onShowInfo,
    );

    return SurfaceCard(
      shape: AppShape.md,
      color: selected ? scheme.primaryContainer : context.cardColor,
      child: AnimatedInkWell(
        customBorder: AppShape.md,
        selected: selected,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  if (thread.isFromActiveServer)
                    SessionMemberAvatar(
                      uid: thread.peerUid,
                      nickname: thread.peerNickname,
                      size: 42,
                      aiAura: isAi,
                    )
                  else
                    ClientAvatar(
                      nickname: thread.peerNickname,
                      size: 42,
                      aiAura: isAi,
                    ),
                  if (thread.isOnline)
                    Positioned(
                      right: -1,
                      bottom: -1,
                      child: StatusDot(
                        color: context.status.live,
                        ringColor: selected
                            ? scheme.primaryContainer
                            : context.cardColor,
                        size: 11,
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            thread.peerNickname,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: texts.titleSmall?.copyWith(
                              fontWeight: thread.hasUnread
                                  ? FontWeight.w700
                                  : FontWeight.w600,
                              color: selected
                                  ? scheme.onPrimaryContainer
                                  : scheme.onSurface,
                            ),
                          ),
                        ),
                        if (isAi) ...[
                          const SizedBox(width: 4),
                          const AiClientBadge(size: IconSizes.state),
                        ],
                        const SizedBox(width: 8),
                        Text(
                          timeLabel,
                          style: texts.labelSmall?.copyWith(
                            color: selected
                                ? scheme.onPrimaryContainer.withValues(
                                    alpha: 0.78,
                                  )
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        ServerBadge(
                          id: thread.serverId,
                          size: 16,
                          online: thread.isFromActiveServer,
                        ),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            l10n.dmFromServerShort(thread.serverName),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: texts.labelSmall?.copyWith(
                              color: selected
                                  ? scheme.onPrimaryContainer.withValues(
                                      alpha: 0.85,
                                    )
                                  : scheme.primary,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: texts.bodySmall?.copyWith(
                              color: thread.isTyping
                                  ? scheme.primary
                                  : (selected
                                        ? scheme.onPrimaryContainer.withValues(
                                            alpha: 0.85,
                                          )
                                        : scheme.onSurfaceVariant),
                              fontWeight: thread.hasUnread
                                  ? FontWeight.w600
                                  : null,
                            ),
                          ),
                        ),
                        if (thread.hasUnread) ...[
                          const SizedBox(width: 8),
                          UnreadDot(
                            size: 8,
                            color: selected
                                ? scheme.onPrimaryContainer
                                : scheme.primary,
                            semanticLabel: l10n.chatUnread,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              PopupAnchor(
                bare: true,
                placement: PopupPlacement.overAnchorEnd,
                targetBuilder: (open) => IconButton(
                  key: ValueKey('dm-row-more-${thread.peerUid}'),
                  onPressed: open,
                  icon: Icon(
                    Icons.more_vert_rounded,
                    size: IconSizes.medium,
                    color: selected
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                  semanticLabel: l10n.memberActions(thread.peerNickname),
                ),
                popupBuilder: (_) => PopupMenu(items: menuItems),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
