import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Divider,
        FilledButton,
        IconButton,
        InputBorder,
        InputDecoration,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton,
        TextField;

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../l10n/app_localizations.dart';
import '../../theme/app_theme.dart';
import '../../widgets/ai_aura.dart';
import '../../widgets/monogram.dart';
import '../../widgets/prism.dart';
import '../../widgets/scaffold/scaffold.dart' as app_scaffold;
import '../workspace/widgets/member_avatar.dart';
import '../workspace/widgets/message_content.dart';
import 'direct_messages_state.dart';
import 'direct_peer_actions.dart';

/// 单条私信对话详情页：展示私信记录、来源服务器、对方资料入口与仅限私信状态的服务器级操作。
class DirectMessageThreadPage extends ConsumerStatefulWidget {
  const DirectMessageThreadPage({
    required this.threadKey,
    this.embedded = false,
    super.key,
  });

  final DirectMessageThreadKey threadKey;
  final bool embedded;

  @override
  ConsumerState<DirectMessageThreadPage> createState() =>
      _DirectMessageThreadPageState();
}

class _DirectMessageThreadPageState
    extends ConsumerState<DirectMessageThreadPage> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _focus = FocusNode();
  final ScrollController _scroll = ScrollController();
  bool _sending = false;
  int _lastMessageCount = 0;
  DateTime? _lastComposingSentAt;

  static const Duration _typingThrottle = Duration(seconds: 4);

  @override
  void initState() {
    super.initState();
    _input.addListener(_onInputChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(directMessageInboxProvider.notifier).markThreadRead(
        widget.threadKey,
      );
      _scrollToEnd();
    });
  }

  @override
  void didUpdateWidget(covariant DirectMessageThreadPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.threadKey != widget.threadKey) {
      _input.clear();
      _lastMessageCount = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        ref.read(directMessageInboxProvider.notifier).markThreadRead(
          widget.threadKey,
        );
        _scrollToEnd();
      });
    }
  }

  @override
  void dispose() {
    _input.removeListener(_onInputChanged);
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    if (_input.text.trim().isEmpty) return;
    final thread = ref
        .read(directMessageInboxProvider)
        .threadByKey(widget.threadKey);
    final liveClient = thread?.liveClient;
    if (thread == null || !thread.isFromActiveServer || liveClient == null) {
      return;
    }
    final now = DateTime.now();
    if (_lastComposingSentAt != null &&
        now.difference(_lastComposingSentAt!) < _typingThrottle) {
      return;
    }
    _lastComposingSentAt = now;
    ref.read(sessionViewProvider.notifier).sendChatComposing(liveClient.id);
  }

  void _scrollToEnd() {
    if (!_scroll.hasClients) return;
    _scroll.jumpTo(_scroll.position.maxScrollExtent);
  }

  Future<void> _send(DirectMessageThread thread) async {
    final text = _input.text.trim();
    final liveClient = thread.liveClient;
    if (text.isEmpty ||
        _sending ||
        !thread.isFromActiveServer ||
        liveClient == null) {
      return;
    }
    setState(() => _sending = true);
    try {
      final controller = ref.read(sessionViewProvider.notifier);
      controller.selectDirectRecipient(thread.peerUid, clientId: liveClient.id);
      final ok = await controller.sendMessage(text);
      if (mounted && ok) {
        _input.clear();
        WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToEnd());
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  String _formatTime(DateTime at) {
    final hh = at.hour.toString().padLeft(2, '0');
    final mm = at.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final texts = context.texts;

    final thread = ref.watch(
      directMessageInboxProvider.select(
        (inbox) => inbox.threadByKey(widget.threadKey),
      ),
    );
    if (thread == null) {
      return Surface(
        color: context.pageColor,
        child: Center(
          child: Text(
            l10n.dmEmptyTitle,
            style: texts.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      );
    }

    if (thread.messages.length != _lastMessageCount) {
      _lastMessageCount = thread.messages.length;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          if (thread.hasUnread) {
            ref
                .read(directMessageInboxProvider.notifier)
                .markThreadRead(widget.threadKey);
          }
          _scrollToEnd();
        }
      });
    }

    final access = ref.watch(
      sessionAccessProvider.select((value) => value.asData?.value),
    );
    final (:connected, :busy) = ref.watch(
      sessionViewProvider.select(
        (view) => (connected: view.connected, busy: view.busy),
      ),
    );

    final actionItems = buildDirectPeerActionItems(
      context: context,
      thread: thread,
      access: access,
      connected: connected,
      busy: busy,
    );

    final statusLabel = !thread.isFromActiveServer
        ? l10n.dmServerNotConnected
        : (thread.isOnline ? l10n.dmPeerOnline : l10n.dmPeerOffline);

    final titleWidget = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          thread.peerNickname,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          '${l10n.dmFromServerShort(thread.serverName)} · $statusLabel',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: texts.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ],
    );

    final headerActions = <Widget>[
      IconButton(
        key: const ValueKey('dm-thread-info-btn'),
        onPressed: () =>
            unawaited(showDirectPeerInfoSheet(context, widget.threadKey)),
        icon: GlyphIcon(
          AppGlyphs.info,
          size: IconSizes.toolbar,
          color: scheme.onSurface,
        ),
        semanticLabel: l10n.dmPeerInfo,
      ),
      if (actionItems.isNotEmpty)
        PopupAnchor(
          bare: true,
          placement: PopupPlacement.overAnchorEnd,
          targetBuilder: (open) => IconButton(
            key: const ValueKey('dm-thread-actions-btn'),
            onPressed: open,
            icon: Icon(
              Icons.more_vert_rounded,
              size: IconSizes.toolbar,
              color: scheme.onSurface,
            ),
            semanticLabel: l10n.memberActions(thread.peerNickname),
          ),
          popupBuilder: (_) => PopupMenu(items: actionItems),
        ),
    ];

    final messageBody = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!thread.isFromActiveServer)
          Surface(
            color: scheme.surfaceContainerHigh,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  ServerBadge(id: thread.serverId, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.dmReadOnlyOtherServer(thread.serverName),
                      style: texts.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            itemCount: thread.messages.length,
            itemBuilder: (context, index) {
              final msg = thread.messages[index];
              if (parsePokeMessageNote(msg.text) != null) {
                final label = formatPokeRecordText(
                  l10n: l10n,
                  message: msg,
                  peerNickname: thread.peerNickname,
                );
                return Padding(
                  key: ValueKey('dm-poke-pill-${msg.seq}'),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Center(
                    child: Surface(
                      color: scheme.surfaceContainerHigh,
                      shape: AppShape.full,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            GlyphIcon(
                              AppGlyphs.poke,
                              size: 14,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                label,
                                style: texts.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              _formatTime(msg.at),
                              style: texts.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant.withValues(
                                  alpha: 0.72,
                                ),
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }
              final isAi =
                  !msg.fromSelf &&
                  thread.liveClient != null &&
                  isTsClawClient(thread.liveClient!);
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (thread.isFromActiveServer && msg.fromUid.isNotEmpty)
                      SessionMemberAvatar(
                        uid: msg.fromUid,
                        nickname: msg.from,
                        size: 32,
                        aiAura: isAi,
                      )
                    else
                      ClientAvatar(
                        nickname: msg.from,
                        size: 32,
                        aiAura: isAi,
                      ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  msg.from,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: texts.labelLarge?.copyWith(
                                    fontWeight: FontWeight.w600,
                                    color: msg.fromSelf
                                        ? scheme.primary
                                        : scheme.onSurface,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                _formatTime(msg.at),
                                style: texts.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          MessageContent(
                            text: msg.text,
                            style:
                                texts.bodyMedium?.copyWith(
                                  color: scheme.onSurface,
                                ) ??
                                TextStyle(color: scheme.onSurface),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        if (thread.isTyping)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Text(
              l10n.dmTyping,
              style: texts.labelSmall?.copyWith(color: scheme.primary),
            ),
          ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: thread.isOnline
                ? Surface(
                    color: context.raisedSurfaceColor,
                    shape: AppShape.xl,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('dm-composer-field'),
                              controller: _input,
                              focusNode: _focus,
                              enabled: !_sending && !busy,
                              minLines: 1,
                              maxLines: 4,
                              textInputAction: TextInputAction.send,
                              onSubmitted: (_) => unawaited(_send(thread)),
                              decoration: InputDecoration(
                                hintText: l10n.dmComposerHint(
                                  thread.peerNickname,
                                ),
                                border: const NoInputBorder(),
                                enabledBorder: const NoInputBorder(),
                                focusedBorder: const NoInputBorder(),
                                filled: false,
                              ),
                            ),
                          ),
                          ValueListenableBuilder<TextEditingValue>(
                            valueListenable: _input,
                            builder: (context, value, _) {
                              final canSend =
                                  value.text.trim().isNotEmpty &&
                                  !_sending &&
                                  !busy;
                              return IconButton(
                                key: const ValueKey('dm-composer-send'),
                                onPressed: canSend
                                    ? () => unawaited(_send(thread))
                                    : null,
                                icon: Icon(
                                  Icons.send_rounded,
                                  size: IconSizes.toolbar,
                                  color: canSend
                                      ? scheme.primary
                                      : scheme.onSurfaceVariant,
                                ),
                                semanticLabel: l10n.chatSend,
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  )
                : Surface(
                    color: scheme.surfaceContainerHigh,
                    shape: AppShape.md,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: Text(
                        thread.isFromActiveServer
                            ? l10n.dmComposerOffline
                            : l10n.dmReadOnlyOtherServer(thread.serverName),
                        textAlign: TextAlign.center,
                        style: texts.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
          ),
        ),
      ],
    );

    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Surface(
            color: context.pageColor,
            shape: Border(
              bottom: BorderSide(color: dividerColorOf(context), width: 1),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  Expanded(child: titleWidget),
                  ...headerActions,
                ],
              ),
            ),
          ),
          Expanded(child: messageBody),
        ],
      );
    }

    return app_scaffold.Scaffold(
      titleWidget: titleWidget,
      actions: headerActions,
      body: AppBarClearance(child: messageBody),
    );
  }
}
