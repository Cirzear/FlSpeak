import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';

/// 唯一标识一条私信会话：按 `(服务器 ID, 对方 UID)` 隔离，避免跨服务器撞号。
typedef DirectMessageThreadKey = ({String serverId, String peerUid});

/// 单条私信会话摘要与消息视图，显式携带来源服务器信息，不包含频道上下文。
class DirectMessageThread {
  const DirectMessageThread({
    required this.serverId,
    required this.serverName,
    required this.serverAddress,
    required this.peerUid,
    required this.peerNickname,
    required this.peerClientId,
    required this.liveClient,
    required this.messages,
    required this.lastMessage,
    required this.hasUnread,
    required this.isFromActiveServer,
    required this.isTyping,
  });

  final String serverId;
  final String serverName;
  final String serverAddress;
  final String peerUid;
  final String peerNickname;
  final int peerClientId;
  final ClientView? liveClient;
  final List<ChatMessage> messages;
  final ChatMessage lastMessage;
  final bool hasUnread;
  final bool isFromActiveServer;
  final bool isTyping;

  DirectMessageThreadKey get key => (serverId: serverId, peerUid: peerUid);

  bool get isOnline => isFromActiveServer && liveClient != null;
}

class DirectMessageInboxState {
  const DirectMessageInboxState({
    this.threads = const <DirectMessageThread>[],
    this.selectedKey,
  });

  final List<DirectMessageThread> threads;
  final DirectMessageThreadKey? selectedKey;

  bool get hasUnread => threads.any((thread) => thread.hasUnread);

  DirectMessageThread? threadByKey(DirectMessageThreadKey key) {
    for (final thread in threads) {
      if (thread.key == key) {
        return thread;
      }
    }
    return null;
  }

  DirectMessageInboxState copyWith({
    List<DirectMessageThread>? threads,
    DirectMessageThreadKey? selectedKey,
    bool clearSelectedKey = false,
  }) => DirectMessageInboxState(
    threads: threads ?? this.threads,
    selectedKey: clearSelectedKey ? null : (selectedKey ?? this.selectedKey),
  );
}

class _CachedDirectThread {
  const _CachedDirectThread({
    required this.serverId,
    required this.serverName,
    required this.serverAddress,
    required this.peerUid,
    required this.peerNickname,
    required this.peerClientId,
    required this.messages,
  });

  final String serverId;
  final String serverName;
  final String serverAddress;
  final String peerUid;
  final String peerNickname;
  final int peerClientId;
  final List<ChatMessage> messages;
}

String _resolveDirectPeerUid(ChatMessage message) {
  if (message.peerUid.isNotEmpty) {
    return message.peerUid;
  }
  if (!message.fromSelf && message.fromUid.isNotEmpty) {
    return message.fromUid;
  }
  return '';
}

String _formatServerAddress(ServerProfileView? server) {
  if (server == null) return '';
  final host = server.host.trim();
  if (host.isEmpty) return '';
  return host.contains(':') ? '[$host]:${server.port}' : '$host:${server.port}';
}

ServerProfileView? _findServerById(
  List<ServerProfileView> servers,
  String serverId,
) {
  for (final server in servers) {
    if (server.id == serverId) {
      return server;
    }
  }
  return null;
}

ClientView? _findLivePeer(
  SessionView view,
  String peerUid,
  int preferredClientId,
) {
  if (!view.connected || peerUid.isEmpty) {
    return null;
  }
  ClientView? fallback;
  for (final client in view.clients) {
    if (client.uid == peerUid && client.id != view.selfClientId) {
      if (preferredClientId > 0 && client.id == preferredClientId) {
        return client;
      }
      fallback ??= client;
    }
  }
  return fallback;
}

List<ChatMessage> _mergeDirectMessages(
  List<ChatMessage> older,
  List<ChatMessage> live,
) {
  if (older.isEmpty) return List<ChatMessage>.unmodifiable(live);
  if (live.isEmpty) return List<ChatMessage>.unmodifiable(older);
  final seenCursors = <int>{};
  final merged = <ChatMessage>[];
  for (final msg in older) {
    if (msg.historyCursor > 0 && !seenCursors.add(msg.historyCursor)) {
      continue;
    }
    merged.add(msg);
  }
  for (final msg in live) {
    if (msg.historyCursor > 0 && !seenCursors.add(msg.historyCursor)) {
      continue;
    }
    merged.add(msg);
  }
  return List<ChatMessage>.unmodifiable(merged);
}

/// 聚合当前连接与本会话内收到的私信会话，保留来源服务器元信息与未读状态。
class DirectMessageInboxNotifier extends Notifier<DirectMessageInboxState> {
  final Map<String, Map<String, _CachedDirectThread>> _cachedByServer =
      <String, Map<String, _CachedDirectThread>>{};
  final Set<DirectMessageThreadKey> _archivedUnread =
      <DirectMessageThreadKey>{};
  String? _lastActiveServerId;
  bool _hadDirectOnActiveServer = false;
  DirectMessageThreadKey? _selectedKey;

  @override
  DirectMessageInboxState build() {
    final view = ref.watch(sessionViewProvider);
    final activeServerId = view.activeServerId;

    // 收集当前服务器上的全部私信（实时热窗口 + 已向上分页的历史）。
    final activeByPeer = <String, List<ChatMessage>>{};
    if (activeServerId != null && activeServerId.isNotEmpty) {
      for (final msg in view.messages) {
        if (msg.scope != ChatScope.direct) continue;
        final peerUid = _resolveDirectPeerUid(msg);
        if (peerUid.isEmpty) continue;
        (activeByPeer[peerUid] ??= <ChatMessage>[]).add(msg);
      }
      for (final entry in view.conversationHistory.entries) {
        if (entry.key.scope != ChatScope.direct || entry.key.peerUid.isEmpty) {
          continue;
        }
        final peerUid = entry.key.peerUid;
        final live = activeByPeer[peerUid] ?? const <ChatMessage>[];
        activeByPeer[peerUid] = _mergeDirectMessages(
          entry.value.olderMessages,
          live,
        );
      }

      // 检测同一连接内清空聊天历史：清除当前会话内存缓存。
      if (view.connected &&
          _lastActiveServerId == activeServerId &&
          _hadDirectOnActiveServer &&
          activeByPeer.isEmpty &&
          view.messages.isEmpty &&
          !view.hasMoreServerHistory) {
        _cachedByServer.clear();
        _archivedUnread.clear();
      }
      _lastActiveServerId = activeServerId;
      _hadDirectOnActiveServer = activeByPeer.isNotEmpty;

      // 更新当前服务器的私信缓存。
      if (activeByPeer.isNotEmpty) {
        final server = _findServerById(view.servers, activeServerId);
        final serverName = server != null
            ? serverDisplayName(server)
            : activeServerId;
        final serverAddress = _formatServerAddress(server);
        final serverBucket =
            _cachedByServer[activeServerId] ?? <String, _CachedDirectThread>{};

        for (final entry in activeByPeer.entries) {
          final peerUid = entry.key;
          final messages = entry.value;
          final existing = serverBucket[peerUid];
          var nickname = existing?.peerNickname ?? '';
          var clientId = existing?.peerClientId ?? 0;
          for (final msg in messages) {
            if (!msg.fromSelf) {
              if (msg.from.isNotEmpty) nickname = msg.from;
              if (msg.fromId > 0) clientId = msg.fromId;
            }
          }
          final liveClient = _findLivePeer(view, peerUid, clientId);
          if (liveClient != null) {
            nickname = liveClient.nickname;
            clientId = liveClient.id;
          }
          if (nickname.isEmpty) {
            nickname = peerUid;
          }
          serverBucket[peerUid] = _CachedDirectThread(
            serverId: activeServerId,
            serverName: serverName,
            serverAddress: serverAddress,
            peerUid: peerUid,
            peerNickname: nickname,
            peerClientId: clientId,
            messages: List<ChatMessage>.unmodifiable(messages),
          );

          final key = (serverId: activeServerId, peerUid: peerUid);
          if (view.unreadPeers.contains(peerUid)) {
            _archivedUnread.add(key);
          } else {
            _archivedUnread.remove(key);
          }
        }
        _cachedByServer[activeServerId] = serverBucket;
      }
    }

    // 汇总全部已记录服务器的私信会话，并实时刷新服务器名与在线状态。
    final threads = <DirectMessageThread>[];
    for (final serverEntry in _cachedByServer.entries) {
      final serverId = serverEntry.key;
      final isActiveServer = view.connected && view.activeServerId == serverId;
      final serverProfile = _findServerById(view.servers, serverId);
      for (final cached in serverEntry.value.values) {
        if (cached.messages.isEmpty) continue;
        final liveClient = isActiveServer
            ? _findLivePeer(view, cached.peerUid, cached.peerClientId)
            : null;
        final serverName = serverProfile != null
            ? serverDisplayName(serverProfile)
            : cached.serverName;
        final serverAddress = serverProfile != null
            ? _formatServerAddress(serverProfile)
            : cached.serverAddress;
        final key = (serverId: serverId, peerUid: cached.peerUid);
        final hasUnread = isActiveServer
            ? view.unreadPeers.contains(cached.peerUid)
            : _archivedUnread.contains(key);
        final isTyping =
            isActiveServer &&
            view.typingPeers.any(
              (peer) =>
                  peer.uid == cached.peerUid ||
                  (liveClient != null && peer.clientId == liveClient.id),
            );
        threads.add(
          DirectMessageThread(
            serverId: serverId,
            serverName: serverName,
            serverAddress: serverAddress,
            peerUid: cached.peerUid,
            peerNickname: liveClient?.nickname ?? cached.peerNickname,
            peerClientId: liveClient?.id ?? cached.peerClientId,
            liveClient: liveClient,
            messages: cached.messages,
            lastMessage: cached.messages.last,
            hasUnread: hasUnread,
            isFromActiveServer: isActiveServer,
            isTyping: isTyping,
          ),
        );
      }
    }

    threads.sort((a, b) {
      final byTime = b.lastMessage.at.compareTo(a.lastMessage.at);
      if (byTime != 0) return byTime;
      return a.peerNickname.toLowerCase().compareTo(
        b.peerNickname.toLowerCase(),
      );
    });

    final validSelected =
        _selectedKey != null &&
            threads.any((thread) => thread.key == _selectedKey)
        ? _selectedKey
        : null;
    _selectedKey = validSelected;

    return DirectMessageInboxState(
      threads: List<DirectMessageThread>.unmodifiable(threads),
      selectedKey: validSelected,
    );
  }

  void selectThread(DirectMessageThreadKey? key) {
    _selectedKey = key;
    if (key != null) {
      markThreadRead(key);
    } else {
      state = state.copyWith(clearSelectedKey: true);
    }
  }

  void markThreadRead(DirectMessageThreadKey key) {
    _archivedUnread.remove(key);
    final thread = state.threadByKey(key);
    final view = ref.read(sessionViewProvider);
    if (view.connected && view.activeServerId == key.serverId) {
      ref
          .read(sessionViewProvider.notifier)
          .selectDirectRecipient(
            key.peerUid,
            clientId: thread?.liveClient?.id,
          );
    }
    state = state.copyWith(
      selectedKey: _selectedKey,
      threads: List<DirectMessageThread>.unmodifiable([
        for (final item in state.threads)
          if (item.key == key && item.hasUnread)
            DirectMessageThread(
              serverId: item.serverId,
              serverName: item.serverName,
              serverAddress: item.serverAddress,
              peerUid: item.peerUid,
              peerNickname: item.peerNickname,
              peerClientId: item.peerClientId,
              liveClient: item.liveClient,
              messages: item.messages,
              lastMessage: item.lastMessage,
              hasUnread: false,
              isFromActiveServer: item.isFromActiveServer,
              isTyping: item.isTyping,
            )
          else
            item,
      ]),
    );
  }
}

final directMessageInboxProvider =
    NotifierProvider<DirectMessageInboxNotifier, DirectMessageInboxState>(
      DirectMessageInboxNotifier.new,
    );
