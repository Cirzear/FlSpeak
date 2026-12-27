import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:material_ui/material_ui.dart' hide Divider;

import '../../../core/models.dart';
import '../../../l10n/app_localizations.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/ai_aura.dart';
import '../../../widgets/monogram.dart';
import '../../../widgets/prism.dart';

/// 桌面端顶栏 Popover 与窄屏底部弹层共用的单层拍平范围选择列表。
class ChatScopeList extends StatelessWidget {
  const ChatScopeList({
    super.key,
    required this.scope,
    required this.recipients,
    required this.unreadScopes,
    required this.unreadPeers,
    required this.onScopeSelected,
    required this.onRecipientSelected,
    this.selectedRecipientUid,
    this.selectedRecipientId,
    this.peerAvatarBuilder,
    this.padding = EdgeInsets.zero,
    this.controller,
  });

  static const double avatarSize = 24.0;
  static const double _rowVerticalPadding = 8.0;
  static const double _rowHorizontalPadding = 12.0;

  final ChatScope scope;
  final List<ClientView> recipients;
  final Set<ChatScope> unreadScopes;
  final Set<String> unreadPeers;
  final String? selectedRecipientUid;
  final int? selectedRecipientId;
  final ValueChanged<ChatScope> onScopeSelected;
  final ValueChanged<ClientView> onRecipientSelected;
  final Widget Function(ClientView peer)? peerAvatarBuilder;
  final EdgeInsetsGeometry padding;
  final ScrollController? controller;

  bool _isPeerSelected(ClientView peer) {
    if (scope != ChatScope.direct) {
      return false;
    }
    if (selectedRecipientId != null) {
      return peer.id == selectedRecipientId && peer.uid == selectedRecipientUid;
    }
    return peer.uid == selectedRecipientUid;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    return SingleChildScrollView(
      controller: controller,
      padding: padding,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ScopePickerRow(
            key: const ValueKey('chat-scope-option-channel'),
            leading: GlyphIcon(
              AppGlyphs.chat,
              size: IconSizes.toolbar,
              color: scope == ChatScope.channel
                  ? scheme.onPrimaryContainer
                  : scheme.onSurfaceVariant,
            ),
            title: l10n.chatScopeChannel,
            unread: unreadScopes.contains(ChatScope.channel),
            selected: scope == ChatScope.channel,
            onTap: () => onScopeSelected(ChatScope.channel),
          ),
          _ScopePickerRow(
            key: const ValueKey('chat-scope-option-server'),
            leading: GlyphIcon(
              AppGlyphs.globe,
              size: IconSizes.toolbar,
              color: scope == ChatScope.server
                  ? scheme.onPrimaryContainer
                  : scheme.onSurfaceVariant,
            ),
            title: l10n.chatScopeServer,
            unread: unreadScopes.contains(ChatScope.server),
            selected: scope == ChatScope.server,
            onTap: () => onScopeSelected(ChatScope.server),
          ),
          if (recipients.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: _rowHorizontalPadding),
              child: Divider(height: infoSectionContentGap * 2, thickness: 1),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                _rowHorizontalPadding,
                2,
                _rowHorizontalPadding,
                4,
              ),
              child: Semantics(
                header: true,
                child: Text(
                  l10n.chatScopeDirect,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            for (final peer in recipients)
              _ScopePickerRow(
                key: ValueKey('chat-scope-peer-${peer.id}'),
                leading:
                    peerAvatarBuilder?.call(peer) ??
                    ClientAvatar(
                      nickname: peer.nickname,
                      size: avatarSize,
                      aiAura: isTsClawClient(peer),
                    ),
                title: peer.nickname,
                isAi: isTsClawClient(peer),
                unread: unreadPeers.contains(peer.uid),
                selected: _isPeerSelected(peer),
                onTap: () => onRecipientSelected(peer),
              ),
          ],
        ],
      ),
    );
  }
}

class _ScopePickerRow extends StatelessWidget {
  const _ScopePickerRow({
    super.key,
    required this.leading,
    required this.title,
    required this.unread,
    required this.selected,
    required this.onTap,
    this.isAi = false,
  });

  final Widget leading;
  final String title;
  final bool unread;
  final bool selected;
  final bool isAi;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final foreground = selected ? scheme.onPrimaryContainer : scheme.onSurface;
    final semanticLabel = [title, if (unread) l10n.chatUnread].join(', ');
    final row = DecoratedBox(
      decoration: ShapeDecoration(
        color: selected ? scheme.primaryContainer : Colors.transparent,
        shape: AppShape.md,
      ),
      child: AnimatedInkWell(
        customBorder: AppShape.md,
        selected: selected,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: ChatScopeList._rowHorizontalPadding,
            vertical: ChatScopeList._rowVerticalPadding,
          ),
          child: Row(
            children: [
              SizedBox(
                width: ChatScopeList.avatarSize,
                height: ChatScopeList.avatarSize,
                child: Center(child: leading),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.bodyMedium?.copyWith(
                          color: foreground,
                          fontWeight: selected ? FontWeight.w600 : null,
                        ),
                      ),
                    ),
                    if (isAi) ...[
                      const SizedBox(width: 4),
                      const AiClientBadge(size: IconSizes.state),
                    ],
                  ],
                ),
              ),
              if (unread) ...[
                const SizedBox(width: 8),
                UnreadDot(
                  size: 7,
                  color: selected ? scheme.onPrimaryContainer : scheme.primary,
                  semanticLabel: l10n.chatUnread,
                ),
              ],
              if (selected) ...[
                const SizedBox(width: 8),
                GlyphIcon(
                  Glyphs.check,
                  size: IconSizes.small,
                  color: scheme.onPrimaryContainer,
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      selected: selected,
      enabled: true,
      label: semanticLabel,
      onTap: onTap,
      child: ExcludeSemantics(child: row),
    );
  }
}
