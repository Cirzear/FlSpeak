part of 'chat_pane.dart';

mixin _ChatComposerMixin on _ChatPaneStateBase {
  Widget _buildTypingIndicator(BuildContext context, AppLocalizations l10n) {
    final typingName = _activeTypingDisplayName();
    final horizontal = context.isCompact ? 20.0 : 40.0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    final Widget child = typingName == null
        ? const SizedBox.shrink(key: ValueKey('typing-none'))
        : Padding(
            key: ValueKey('typing-$typingName'),
            padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 6),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    l10n.chatTyping(typingName),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodySmall?.copyWith(
                      color: context.scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          );
    if (reduceMotion) {
      return child;
    }
    return AnimatedSwitcher(
      duration: Motion.effectsFast,
      switchInCurve: Motion.effectsFastCurve,
      switchOutCurve: Motion.effectsFastCurve.flipped,
      child: child,
    );
  }

  Widget _buildSelectionBar(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    final texts = context.texts;
    final horizontal = context.isCompact
        ? infoSectionSpacing
        : infoSectionSpacing * 2;
    final safeBottom = MediaQuery.paddingOf(context).bottom;
    final bottom = context.isCompact
        ? math.max(infoSectionSpacing, safeBottom)
        : infoSectionContentGap;
    final count = _selectedMessages.length;

    return Padding(
      padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, bottom),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
          child: _buildFloatingContainer(
            context,
            glassStyle: glassPillStyleOf(context),
            fallbackColor: scheme.surfaceContainerHigh,
            shadows: dockShadowsOf(context),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  IconButton(
                    key: const ValueKey('chat-selection-cancel'),
                    onPressed: _exitSelectionMode,
                    icon: Icon(
                      Icons.close_rounded,
                      size: IconSizes.toolbar,
                      semanticLabel: l10n.commonCancel,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.chatSelectedCount(count),
                      key: const ValueKey('chat-selected-count'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: texts.titleSmall,
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    key: const ValueKey('chat-selected-copy'),
                    onPressed: count == 0
                        ? null
                        : () => unawaited(_copySelectedMessages()),
                    child: Text(l10n.commonCopy),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingContainer(
    BuildContext context, {
    required LiquidGlassStyle glassStyle,
    required Color fallbackColor,
    required List<BoxShadow> shadows,
    BorderRadius borderRadius = AppRadius.xl,
    bool clip = false,
    bool omitOutline = false,
    required Widget child,
  }) {
    final scheme = context.scheme;
    final resolvedShape = AppShape.of(borderRadius);
    final content = clip
        ? ClipRSuperellipse(borderRadius: borderRadius, child: child)
        : child;
    if (LiquidGlassScope.of(context)) {
      return LiquidGlass(
        style: glassStyle,
        borderRadius: borderRadius,
        shadows: shadows,
        child: content,
      );
    }
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fallbackColor,
        shape: omitOutline
            ? resolvedShape
            : resolvedShape.copyWith(side: BorderSide(color: scheme.outline)),
        shadows: shadows,
      ),
      child: content,
    );
  }

  Widget _buildImagePreview(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    final horizontal = context.isCompact ? 16.0 : 32.0;
    return Padding(
      padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 0),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
          child: TextFieldTapRegion(
            child: _buildFloatingContainer(
              context,
              glassStyle: glassPillStyleOf(context),
              fallbackColor: scheme.surfaceContainerHigh,
              shadows: dockShadowsOf(context),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  children: [
                    ClipRSuperellipse(
                      borderRadius: AppRadius.md,
                      child: Image.memory(
                        _image!.bytes,
                        width: 64,
                        height: 64,
                        fit: BoxFit.cover,
                        cacheWidth:
                            (64 * MediaQuery.devicePixelRatioOf(context))
                                .round()
                                .clamp(1, 256),
                        errorBuilder: (context, error, stack) =>
                            const SizedBox.square(
                              dimension: 64,
                              child: Icon(Icons.broken_image_rounded),
                            ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _image!.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      onPressed: _sending
                          ? null
                          : () {
                              setState(() {
                                _image = null;
                                _uploadedImageUrl = null;
                              });
                              _syncComposerAuraMode();
                            },
                      icon: Icon(
                        Icons.close_rounded,
                        semanticLabel: l10n.chatRemoveImage,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  static const double _autocompleteRowHeight = 44.0;
  static const int _autocompleteMaxVisibleItems = 5;
  static const double _autocompleteInset = infoSectionContentGap;
  static const double _autocompleteRowHorizontalPadding = 12.0;

  Widget _buildAutocompletePanel(BuildContext context, TextEditingValue value) {
    final ac = _currentAutocomplete(value);
    if (ac == null || ac.items.isEmpty) {
      return const SizedBox.shrink();
    }

    final scheme = context.scheme;
    final prismScheme = context.prismScheme;
    final floatingLevel = floatingSurfaceLevelFor(prismScheme);
    final horizontal = context.isCompact ? 16.0 : 32.0;
    const maxVisibleHeight =
        _autocompleteMaxVisibleItems * _autocompleteRowHeight +
        _autocompleteInset * 2;
    final maxHeight = math.min(
      maxVisibleHeight,
      ac.items.length * _autocompleteRowHeight + _autocompleteInset * 2,
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: horizontal),
      child: Center(
        child: TextFieldTapRegion(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: _contentMaxWidth,
              maxHeight: maxHeight + 8.0,
            ),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _buildFloatingContainer(
                context,
                glassStyle: glassMenuStyleOf(context),
                fallbackColor: surfaceColorFor(floatingLevel, prismScheme),
                shadows: menuShadowsOf(context),
                clip: true,
                omitOutline: true,
                child: SurfaceScope(
                  level: floatingLevel,
                  child: PrismListView(
                    controller: _autocompleteScroll,
                    // 24 (AppCorner.xl) - 8 (infoSectionContentGap) = 16 (AppCorner.md)，
                    // 与外层玻璃浮层保持严格同心。
                    padding: const EdgeInsets.all(_autocompleteInset),
                    itemExtent: _autocompleteRowHeight,
                    itemCount: ac.items.length,
                    itemBuilder: (context, index) {
                      final item = ac.items[index];
                      return ValueListenableBuilder<int>(
                        valueListenable: _autocompleteSelectedIndex,
                        builder: (context, selectedIndex, _) {
                          final active =
                              index ==
                              selectedIndex.clamp(0, ac.items.length - 1);
                          final labelColor = active
                              ? scheme.onPrimaryContainer
                              : scheme.primary;
                          final secondaryColor = active
                              ? scheme.onPrimaryContainer
                              : scheme.onSurfaceVariant;
                          return DecoratedBox(
                            decoration: ShapeDecoration(
                              color: active
                                  ? scheme.primaryContainer
                                  : Colors.transparent,
                              shape: AppShape.md,
                            ),
                            child: AnimatedInkWell(
                              customBorder: AppShape.md,
                              selected: active,
                              onTap: () =>
                                  _applyAutocompleteSelection(ac, index),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: _autocompleteRowHorizontalPadding,
                                ),
                                child: Row(
                                  children: [
                                    if (item.isAi) ...[
                                      const AiClientBadge(size: 14),
                                      const SizedBox(width: 6),
                                    ],
                                    Text(
                                      item.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: context.texts.labelLarge?.copyWith(
                                        color: labelColor,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (item.args.isNotEmpty) ...[
                                      const SizedBox(width: 6),
                                      Text(
                                        item.args,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: context.texts.bodySmall
                                            ?.copyWith(
                                              color: active
                                                  ? scheme.onPrimaryContainer
                                                  : scheme.tertiary,
                                            ),
                                      ),
                                    ],
                                    if (item.description.isNotEmpty) ...[
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Text(
                                          item.description,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: context.texts.bodySmall
                                              ?.copyWith(color: secondaryColor),
                                        ),
                                      ),
                                    ] else
                                      const Spacer(),
                                    if (ac.kind ==
                                            ChatAutocompleteKind.command &&
                                        widget.scope == ChatScope.channel &&
                                        item.secondaryLabel.isNotEmpty) ...[
                                      const SizedBox(width: 8),
                                      Text(
                                        item.secondaryLabel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: context.texts.labelSmall
                                            ?.copyWith(color: secondaryColor),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _composerHintText(BuildContext context, AppLocalizations l10n) {
    final target = switch (widget.scope) {
      ChatScope.server => l10n.chatScopeServer,
      ChatScope.channel => widget.channelName,
      ChatScope.direct =>
        _selectedRecipient?.nickname ?? l10n.chatRecipientUnavailable,
    };
    return l10n.chatComposerHintTo(target);
  }

  static const double _composerActionSize = 36.0;
  static const int _composerMaxLines = 6;
  static const TextHeightBehavior _composerTextHeightBehavior =
      TextHeightBehavior(leadingDistribution: TextLeadingDistribution.even);

  Widget _buildComposer(BuildContext context, AppLocalizations l10n) {
    final scheme = context.scheme;
    final texts = context.texts;
    final horizontal = context.isCompact
        ? infoSectionSpacing
        : infoSectionSpacing * 2;
    final bottom = context.isCompact
        ? infoSectionSpacing
        : infoSectionContentGap;
    final scope = widget.scope;
    final inputStyle = texts.bodyMedium?.copyWith(
      color: scheme.onSurface,
      leadingDistribution: TextLeadingDistribution.even,
    );
    final lineHeight =
        (inputStyle?.fontSize ?? 14.0) * (inputStyle?.height ?? 1.5);
    final fieldVerticalPadding = math.max(
      0.0,
      (_composerActionSize - lineHeight) / 2,
    );

    final useGlass = LiquidGlassScope.of(context);
    final composerSurface = _buildFloatingContainer(
      context,
      glassStyle: glassPillStyleOf(context),
      // 暗色主面板本身就是 surfaceContainer，输入条往上一级
      // （Highest）才浮得出来；亮色维持原状。
      fallbackColor: scheme.surfaceContainerHigh,
      shadows: dockShadowsOf(context),
      omitOutline: true,
      child: Padding(
        // 24 (AppCorner.xl) - 6 (listHeaderGap) = 18 = 36 / 2，与左右圆形按钮严格同心。
        padding: const EdgeInsets.all(listHeaderGap),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (widget.onPickImage != null)
              IconButton(
                key: const ValueKey('chat-composer-attach-image'),
                onPressed: !_sending && !widget.busy
                    ? () => _selectImage(widget.onPickImage!)
                    : null,
                style: ButtonStyle.from(
                  minimumSize: const Size.square(_composerActionSize),
                  maximumSize: const Size.square(_composerActionSize),
                  padding: EdgeInsets.zero,
                  tapTargetSize: TapTargetSize.shrinkWrap,
                ),
                icon: Icon(
                  Icons.add_photo_alternate_outlined,
                  size: IconSizes.toolbar,
                  semanticLabel: l10n.chatAttachImage,
                ),
              ),
            Expanded(
              child: WidthBuilder(
                builder: (context, width) {
                  final hintStyle = inputStyle?.copyWith(
                    color: scheme.onSurfaceVariant,
                  );
                  var hintText = _composerHintText(context, l10n);
                  if (scope == ChatScope.channel) {
                    final textWidth = math.max(
                      0.0,
                      width - infoSectionContentGap * 2,
                    );
                    final painter = TextPainter(
                      text: TextSpan(text: hintText, style: hintStyle),
                      maxLines: 1,
                      textDirection: Directionality.of(context),
                      textScaler: MediaQuery.textScalerOf(context),
                    )..layout(maxWidth: textWidth);
                    final overflows = painter.didExceedMaxLines;
                    painter.dispose();
                    if (overflows) {
                      hintText = l10n.chatComposerHintTo(l10n.chatScopeChannel);
                    }
                  }
                  return Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: _handleKeyEvent,
                    child: Semantics(
                      label: hintText,
                      child: DefaultTextHeightBehavior(
                        textHeightBehavior: _composerTextHeightBehavior,
                        child: TextField(
                          key: const ValueKey('chat-composer-field'),
                          controller: _input,
                          focusNode: _focus,
                          enabled: _canSend,
                          minLines: 1,
                          maxLines: _composerMaxLines,
                          textAlignVertical: TextAlignVertical.center,
                          keyboardType: TextInputType.multiline,
                          // 触屏没有 Tab 键：点输入框外收起键盘。
                          onTapOutside: (_) =>
                              FocusManager.instance.primaryFocus?.unfocus(),
                          style: inputStyle,
                          decoration: InputDecoration(
                            hintText: hintText,
                            hintMaxLines: 1,
                            isCollapsed: true,
                            filled: false,
                            hoverColor: Colors.transparent,
                            border: const NoInputBorder(),
                            enabledBorder: const NoInputBorder(),
                            focusedBorder: const NoInputBorder(),
                            disabledBorder: const NoInputBorder(),
                            errorBorder: const NoInputBorder(),
                            focusedErrorBorder: const NoInputBorder(),
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: infoSectionContentGap,
                              vertical: fieldVerticalPadding,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _input,
              builder: (context, value, child) {
                final sendButton = IconButton(
                  onPressed:
                      !widget.busy &&
                          !_sending &&
                          _canSend &&
                          (value.text.trim().isNotEmpty || _image != null)
                      ? _send
                      : null,
                  style: ButtonStyle.from(
                    foregroundColor: scheme.primary,
                    minimumSize: const Size.square(_composerActionSize),
                    maximumSize: const Size.square(_composerActionSize),
                    padding: EdgeInsets.zero,
                    tapTargetSize: TapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    Icons.send_rounded,
                    size: IconSizes.toolbar,
                    semanticLabel: l10n.chatSend,
                  ),
                );
                return _uploadingImage
                    ? ProgressRing(
                        progress: _uploadProgress,
                        size: _composerActionSize,
                        strokeWidth: 2.5,
                        color: scheme.primary,
                        child: sendButton,
                      )
                    : sendButton;
              },
            ),
          ],
        ),
      ),
    );

    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontal,
        infoSectionContentGap,
        horizontal,
        bottom,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _contentMaxWidth),
          child: TextFieldTapRegion(
            child: ValueListenableBuilder<AiComposerAuraMode>(
              valueListenable: _composerAuraMode,
              child: composerSurface,
              builder: (context, auraMode, child) => AiComposerAura(
                key: const ValueKey('chat-composer-ai-aura'),
                mode: auraMode,
                borderRadius: AppRadius.xl,
                restingBorderColor: useGlass ? null : scheme.outline,
                child: child!,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

typedef _DraftTarget = ({
  ChatScope scope,
  String? uid,
  int? clientId,
  int? channelId,
  String channelFallback,
});

class _ComposerDraft {
  const _ComposerDraft({
    this.value = TextEditingValue.empty,
    this.image,
    this.uploadedUrl,
  });
  final TextEditingValue value;
  final PickedChatImage? image;
  final String? uploadedUrl;
}

class _ScopeButton extends StatelessWidget {
  const _ScopeButton({
    required this.scope,
    required this.onChanged,
    required this.recipients,
    required this.onRecipientChanged,
    required this.enabled,
    required this.unreadScopes,
    required this.unreadPeers,
    this.ringColor,
    this.selectedRecipient,
    this.onRecipientSelected,
    this.peerAvatarBuilder,
  });

  final ChatScope scope;
  final ValueChanged<ChatScope> onChanged;
  final List<ClientView> recipients;
  final ValueChanged<String> onRecipientChanged;
  final ValueChanged<ClientView>? onRecipientSelected;
  final ClientView? selectedRecipient;
  final bool enabled;
  final Set<ChatScope> unreadScopes;
  final Set<String> unreadPeers;
  final Color? ringColor;
  final Widget Function(ClientView peer)? peerAvatarBuilder;

  bool get _hasUnread => unreadScopes.isNotEmpty || unreadPeers.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = context.scheme;
    final prismScheme = context.prismScheme;
    return IconButton(
      style: ButtonStyle.from(
        minimumSize: const Size.square(40),
        maximumSize: const Size.square(40),
        padding: EdgeInsets.zero,
        tapTargetSize: TapTargetSize.shrinkWrap,
      ),
      onPressed: !enabled
          ? null
          : () {
              unawaited(
                showModalBottomSheet<void>(
                  context: context,
                  useRootNavigator: true,
                  isScrollControlled: true,
                  backgroundColor: surfaceColorFor(
                    SurfaceLevel.page,
                    prismScheme,
                  ),
                  barrierColor: scheme.scrim.withValues(alpha: 0.32),
                  shape: AppShape.top(AppCorner.xxl),
                  clipBehavior: Clip.antiAlias,
                  builder: (sheetContext) => SurfaceScope(
                    level: SurfaceLevel.page,
                    child: SafeArea(
                      top: false,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight:
                              MediaQuery.sizeOf(sheetContext).height * 0.7,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SheetDragHandle(),
                            const SizedBox(height: listHeaderGap),
                            Flexible(
                              child: ChatScopeList(
                                scope: scope,
                                recipients: recipients,
                                selectedRecipientUid: selectedRecipient?.uid,
                                selectedRecipientId: selectedRecipient?.id,
                                unreadScopes: unreadScopes,
                                unreadPeers: unreadPeers,
                                peerAvatarBuilder: peerAvatarBuilder,
                                padding: const EdgeInsets.fromLTRB(
                                  infoSectionContentGap,
                                  0,
                                  infoSectionContentGap,
                                  infoSectionContentGap,
                                ),
                                onScopeSelected: (next) {
                                  Navigator.pop(sheetContext);
                                  onChanged(next);
                                },
                                onRecipientSelected: (peer) {
                                  Navigator.pop(sheetContext);
                                  if (onRecipientSelected != null) {
                                    onRecipientSelected!(peer);
                                  } else {
                                    onRecipientChanged(peer.uid);
                                  }
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
      icon: UnreadDotBadge(
        visible: _hasUnread,
        ringColor: ringColor ?? context.raisedSurfaceColor,
        child: Icon(
          switch (scope) {
            ChatScope.server => Icons.public_rounded,
            ChatScope.channel => Icons.chat_bubble_rounded,
            ChatScope.direct => Icons.person_rounded,
          },
          size: IconSizes.toolbar,
          semanticLabel: _hasUnread
              ? l10n.chatScopeUnread
              : l10n.chatScopeTitle,
        ),
      ),
    );
  }
}
