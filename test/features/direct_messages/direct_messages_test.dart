import 'package:flspeak/app.dart';
import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/core/update_check.dart';
import 'package:flspeak/features/direct_messages/direct_message_thread_page.dart';
import 'package:flspeak/features/direct_messages/direct_messages_page.dart';
import 'package:flspeak/features/direct_messages/direct_peer_actions.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        NavigationBar,
        NavigationDestination,
        OutlinedButton,
        Switch,
        TextButton,
        TextField;

final _zh = lookupAppLocalizations(const Locale('zh'));

class _FakeCore extends Fake implements CoreSession {
  @override
  Future<List<MemberGroupView>> memberGroups({
    required String uid,
    required int clientId,
  }) async => const <MemberGroupView>[
    MemberGroupView(
      id: 6,
      name: 'Server Admin',
      kind: GroupKind.server,
      channelId: 0,
      member: false,
      canAdd: true,
      canRemove: true,
    ),
    MemberGroupView(
      id: 5,
      name: 'Channel Admin',
      kind: GroupKind.channel,
      channelId: 2,
      member: false,
      canAdd: true,
      canRemove: true,
    ),
  ];
}

class _TestSession extends SessionController {
  _TestSession(this._initial);
  final SessionView _initial;
  final List<String> sentMessages = <String>[];

  @override
  SessionView build() => _initial;

  void setView(SessionView next) => state = next;

  @override
  Future<bool> sendMessage(String text) async {
    sentMessages.add(text);
    final recipient = state.directRecipient;
    if (recipient == null) return false;
    state = state.copyWith(
      messages: [
        ...state.messages,
        ChatMessage(
          seq: state.messages.length + 100,
          from: 'Tester',
          fromUid: 'self-uid',
          fromId: state.selfClientId ?? 1,
          text: text,
          at: DateTime(2026, 12, 30, 21, 30),
          scope: ChatScope.direct,
          targetId: recipient.id,
          peerUid: recipient.uid,
          fromSelf: true,
        ),
      ],
    );
    return true;
  }
}

class _NoUpdate extends UpdateController {
  @override
  UpdateStateView build() => const UpdateStateView(available: false);
}

Future<(ProviderContainer, _TestSession)> _mountCompactApp(
  WidgetTester tester, {
  required SessionView sessionView,
  AccessView access = const AccessView(),
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final session = _TestSession(sessionView);
  final container = ProviderContainer(
    overrides: [
      coreSessionProvider.overrideWithValue(_FakeCore()),
      sessionViewProvider.overrideWith(() => session),
      sessionAccessProvider.overrideWith((ref) async => access),
      updateProvider.overrideWith(_NoUpdate.new),
      appVersionProvider.overrideWithValue('0.2.15'),
      storePathProvider.overrideWithValue('/tmp/flspeak-dm-test/prefs.json'),
      preferencesStoreProvider.overrideWithValue(
        PreferencesStore.inMemory(
          preferences: const SessionPreferences(
            nickname: 'Tester',
            locale: 'zh',
            floatingNavigationBar: true,
          ),
        ),
      ),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(container: container, child: const TsClientApp()),
  );
  await tester.pumpAndSettle();
  return (container, session);
}

void main() {
  const serverA = ServerProfileView(
    id: 'srv-a',
    label: '一号语音服',
    host: 'ts.alpha.example',
    port: 9987,
  );
  const serverB = ServerProfileView(
    id: 'srv-b',
    label: '二号语音服',
    host: 'ts.beta.example',
    port: 9988,
  );
  const alice = ClientView(
    id: 7,
    nickname: 'Alice',
    uid: 'alice-uid',
    channelId: 2,
    description: 'Night shift admin',
  );
  const selfClient = ClientView(
    id: 1,
    nickname: 'Tester',
    uid: 'self-uid',
    channelId: 1,
  );
  const fullAdminAccess = AccessView(
    canManageMembers: true,
    canKickChannel: true,
    canKickServer: true,
    canMoveClients: true,
    canGrantTalkPower: true,
    canEditClientDescription: true,
    canBanClients: true,
    connectionEpoch: 3,
  );

  testWidgets(
    'bottom tab bar includes Direct Messages tab, displays received DM with origin server, and restricts actions to DM-safe server operations only',
    (tester) async {
      final (container, session) = await _mountCompactApp(
        tester,
        access: fullAdminAccess,
        sessionView: SessionView(
          state: const CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-a',
          connectionEpoch: 3,
          servers: const [serverA, serverB],
          channels: const [
            ChannelView(id: 1, parentId: 0, name: 'Lobby', description: ''),
            ChannelView(id: 2, parentId: 0, name: 'Secret Room', description: ''),
          ],
          clients: const [selfClient, alice],
          unreadPeers: const {'alice-uid'},
          messages: [
            ChatMessage(
              seq: 1,
              from: 'Alice',
              fromUid: 'alice-uid',
              fromId: 7,
              text: '你好，找你确认服务器权限',
              at: DateTime(2026, 12, 30, 21, 20),
              scope: ChatScope.direct,
              targetId: 1,
              peerUid: 'alice-uid',
              fromSelf: false,
            ),
          ],
        ),
      );

      // 1. 底部导航栏包含「私信」标签页并可点击切入。
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationDock),
          matching: find.text(_zh.navDirectMessages),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(DirectMessagesPage), findsOneWidget);
      expect(find.text('Alice'), findsOneWidget);
      expect(find.text(_zh.dmFromServerShort('一号语音服')), findsOneWidget);
      expect(find.text('你好，找你确认服务器权限'), findsOneWidget);

      // 2. 点击会话进入私信详情页，不展示对方所在频道，支持回复。
      await tester.tap(find.byKey(const ValueKey('dm-thread-srv-a-alice-uid')));
      await tester.pumpAndSettle();
      expect(find.byType(DirectMessageThreadPage), findsOneWidget);
      expect(find.text('Secret Room'), findsNothing);

      await tester.enterText(
        find.byKey(const ValueKey('dm-composer-field')),
        '收到，马上看',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('dm-composer-send')));
      await tester.pumpAndSettle();
      expect(session.sentMessages, ['收到，马上看']);

      // 3. 打开对方信息面板：显示来源服务器地址与描述，不显示频道；仅提供私信状态合法的服务器级操作。
      await tester.tap(find.byKey(const ValueKey('dm-thread-info-btn')));
      await tester.pumpAndSettle();
      expect(find.byType(DirectPeerInfoPane), findsOneWidget);
      expect(find.text('一号语音服'), findsWidgets);
      expect(find.text('ts.alpha.example:9987'), findsOneWidget);
      expect(find.text('Night shift admin'), findsOneWidget);
      expect(find.text('Secret Room'), findsNothing);

      // 允许的私信/服务器级操作均出现：
      expect(find.byKey(const ValueKey('dm-action-poke')), findsOneWidget);
      expect(find.byKey(const ValueKey('dm-action-local-audio')), findsOneWidget);
      expect(find.byKey(const ValueKey('dm-action-server-groups')), findsOneWidget);
      expect(find.byKey(const ValueKey('dm-action-edit-description')), findsOneWidget);
      expect(find.byKey(const ValueKey('dm-action-kick-server')), findsOneWidget);
      expect(find.byKey(const ValueKey('dm-action-ban-server')), findsOneWidget);

      // 严格排除频道级操作（踢出频道、移动频道、频道发言权）：
      expect(find.text(_zh.kickChannel), findsNothing);
      expect(find.text(_zh.adminMoveMember), findsNothing);
      expect(find.text(_zh.adminGrantTalkPower), findsNothing);
      expect(find.text(_zh.adminRevokeTalkPower), findsNothing);

      // 4. 点开「修改服务器组」弹窗时只展示服务器组，不展示频道组。
      await tester.ensureVisible(
        find.byKey(const ValueKey('dm-action-server-groups')),
      );
      await tester.tap(find.byKey(const ValueKey('dm-action-server-groups')));
      await tester.pumpAndSettle();
      expect(find.text('Server Admin'), findsOneWidget);
      expect(find.text('Channel Admin'), findsNothing);
      expect(find.text(_zh.channelGroups), findsNothing);

      // 清理打开的弹窗。
      await tester.tap(find.text(_zh.commonClose));
      await tester.pumpAndSettle();
      expect(container.read(sessionViewProvider).unreadPeers, isEmpty);
    },
  );

  testWidgets(
    'received DM remains visible with origin server after switching servers and disables live actions',
    (tester) async {
      final (_, session) = await _mountCompactApp(
        tester,
        access: fullAdminAccess,
        sessionView: SessionView(
          state: const CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-a',
          connectionEpoch: 3,
          servers: const [serverA, serverB],
          clients: const [selfClient, alice],
          messages: [
            ChatMessage(
              seq: 1,
              from: 'Alice',
              fromUid: 'alice-uid',
              fromId: 7,
              text: '一号服来的私信',
              at: DateTime(2026, 12, 30, 21, 20),
              scope: ChatScope.direct,
              targetId: 1,
              peerUid: 'alice-uid',
              fromSelf: false,
            ),
          ],
        ),
      );

      await tester.tap(
        find.descendant(
          of: find.byType(NavigationDock),
          matching: find.text(_zh.navDirectMessages),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Alice'), findsOneWidget);

      // 切换到二号服务器：来自一号服的私信仍保留，并标明来源「一号语音服」。
      session.setView(
        const SessionView(
          state: CoreSessionState.connected(clientId: 10, channelId: 1),
          activeServerId: 'srv-b',
          connectionEpoch: 4,
          servers: [serverA, serverB],
          clients: [
            ClientView(id: 10, nickname: 'Tester', uid: 'self-uid', channelId: 1),
          ],
          messages: [],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Alice'), findsOneWidget);
      expect(find.text(_zh.dmFromServerShort('一号语音服')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('dm-thread-srv-a-alice-uid')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('dm-composer-field')), findsNothing);
      expect(find.text(_zh.dmReadOnlyOtherServer('一号语音服')), findsWidgets);

      // 打开对方信息面板时，非当前服务器禁用实时操作，不显示任何管理按钮。
      await tester.tap(find.byKey(const ValueKey('dm-thread-info-btn')));
      await tester.pumpAndSettle();
      expect(find.text(_zh.dmServerNotConnected), findsOneWidget);
      expect(find.byKey(const ValueKey('dm-action-server-groups')), findsNothing);
      expect(find.byKey(const ValueKey('dm-action-kick-server')), findsNothing);
      expect(find.text(_zh.dmConnectToServer), findsOneWidget);
    },
  );

  testWidgets(
    'SheetDragHandle stays centered and constrained to 28px inside stretched columns',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 390,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [SheetDragHandle()],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final pill = find.descendant(
        of: find.byType(SheetDragHandle),
        matching: find.byType(Container),
      );
      expect(pill, findsOneWidget);
      expect(tester.getSize(pill).width, closeTo(28.0, 0.5));
      expect(tester.getSize(pill).height, closeTo(4.0, 0.5));
    },
  );

  testWidgets(
    'received and sent poke records render as WeChat-style centered nudge pills in Direct Messages',
    (tester) async {
      await _mountCompactApp(
        tester,
        sessionView: SessionView(
          state: const CoreSessionState.connected(clientId: 1, channelId: 1),
          activeServerId: 'srv-a',
          servers: const [serverA],
          clients: const [selfClient, alice],
          messages: [
            ChatMessage(
              seq: 11,
              from: 'Alice',
              fromUid: 'alice-uid',
              fromId: 7,
              text: '$pokeMessagePrefix快上麦',
              at: DateTime(2026, 12, 30, 21, 45),
              scope: ChatScope.direct,
              targetId: 1,
              peerUid: 'alice-uid',
              fromSelf: false,
            ),
            ChatMessage(
              seq: 12,
              from: 'Tester',
              fromUid: 'self-uid',
              fromId: 1,
              text: pokeMessagePrefix,
              at: DateTime(2026, 12, 30, 21, 46),
              scope: ChatScope.direct,
              targetId: 7,
              peerUid: 'alice-uid',
              fromSelf: true,
            ),
          ],
        ),
      );

      await tester.tap(
        find.descendant(
          of: find.byType(NavigationDock),
          matching: find.text(_zh.navDirectMessages),
        ),
      );
      await tester.pumpAndSettle();

      // 收件箱预览不暴露原始标记，直接格式化为「你戳了戳 Alice」。
      expect(find.text(_zh.dmPokeSent('Alice')), findsOneWidget);
      expect(find.textContaining(pokeMessagePrefix), findsNothing);

      await tester.tap(find.byKey(const ValueKey('dm-thread-srv-a-alice-uid')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('dm-poke-pill-11')), findsOneWidget);
      expect(find.byKey(const ValueKey('dm-poke-pill-12')), findsOneWidget);
      expect(
        find.text(_zh.dmPokeReceivedWithMessage('Alice', '快上麦')),
        findsOneWidget,
      );
      expect(find.text(_zh.dmPokeSent('Alice')), findsOneWidget);
    },
  );
}
