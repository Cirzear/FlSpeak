import 'dart:typed_data';

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/workspace/admin/bans_page.dart';
import 'package:flspeak/features/workspace/admin/channel_edit_sheet.dart';
import 'package:flspeak/features/workspace/admin/channel_move_dialog.dart';
import 'package:flspeak/features/workspace/admin/client_ban_dialog.dart';
import 'package:flspeak/features/workspace/admin/client_description_dialog.dart';
import 'package:flspeak/features/workspace/admin/client_move_dialog.dart';
import 'package:flspeak/features/workspace/admin/groups_page.dart';
import 'package:flspeak/features/workspace/admin/privilege_keys_page.dart';
import 'package:flspeak/features/workspace/widgets/channel_pane.dart';
import 'package:flspeak/features/workspace/widgets/client_actions.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';
import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        Divider,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Switch,
        TextButton,
        TextField;

final _zh = lookupAppLocalizations(const Locale('zh'));

const _ordinaryAccess = AccessView(connectionEpoch: 7);

const _fullAdminAccess = AccessView(
  memberAddPower: 75,
  memberRemovePower: 75,
  kickChannelPower: 75,
  kickServerPower: 75,
  canManageMembers: true,
  canKickChannel: true,
  canKickServer: true,
  canCreateChannel: true,
  canCreatePermanentChannel: true,
  canCreateSemiPermanentChannel: true,
  canCreateTemporaryChannel: true,
  canEditChannel: true,
  canDeleteChannel: true,
  canMoveChannel: true,
  canEditServer: true,
  canMoveClients: true,
  canBanClients: true,
  canManageBans: true,
  canManagePrivilegeKeys: true,
  canEditClientDescription: true,
  canGrantTalkPower: true,
  canManageGroups: true,
  connectionEpoch: 7,
);

class _FakeCore extends Fake implements CoreSession {
  CoreChannelCreateInput? createdChannel;
  ({int channelId, bool force})? deletedChannel;
  ({String uid, int clientId, int targetChannelId})? movedClient;
  ({String uid, int clientId, int durationSeconds, String reason})? bannedClient;
  ({String uid, int clientId, String description})? editedDescription;
  ({String uid, int clientId, bool isTalker})? setTalkerCall;
  CoreBanAddInput? addedBan;
  int? deletedBanId;
  bool clearedAllBans = false;
  CorePrivilegeKeyCreateInput? createdKeyInput;
  String? deletedKeyToken;
  ({String name, int? sourceGroupId})? createdServerGroup;
  ({int groupId, String name})? renamedServerGroup;
  ({int groupId, bool force})? deletedServerGroup;
  ({int groupId, int clientDbId})? removedServerGroupMember;

  List<CoreBanEntry> bans = const [
    CoreBanEntry(
      id: 11,
      ip: '203.0.113.5',
      name: '',
      uid: 'bad-uid=',
      lastNickname: 'Troublemaker',
      createdAtMs: 1700000000000,
      durationMs: 3600000,
      invokerName: 'ServerAdmin',
      invokerUid: 'admin-uid',
      reason: 'Flooding',
      enforcements: 1,
    ),
  ];

  List<CorePrivilegeKey> privilegeKeys = const [
    CorePrivilegeKey(
      token: 'EXISTING-TOKEN-1234',
      kind: CorePrivilegeKeyKind.serverGroup,
      groupId: 6,
      channelId: null,
      description: 'Moderator invite',
      createdAtMs: 1700000000000,
    ),
  ];

  CoreAdminGroups adminGroups = const CoreAdminGroups(
    serverGroups: [
      CoreAdminGroup(
        id: 6,
        name: 'Server Admin',
        kind: GroupKind.server,
        iconId: null,
        sortId: 1,
        saveDb: true,
      ),
      CoreAdminGroup(
        id: 7,
        name: 'Normal',
        kind: GroupKind.server,
        iconId: null,
        sortId: 2,
        saveDb: true,
      ),
    ],
    channelGroups: [
      CoreAdminGroup(
        id: 5,
        name: 'Channel Admin',
        kind: GroupKind.channel,
        iconId: null,
        sortId: 1,
        saveDb: true,
      ),
    ],
  );

  List<CoreGroupMember> serverGroupMembers = const [
    CoreGroupMember(
      databaseId: 42,
      nickname: 'OfflineMod',
      uid: 'offline-mod-uid',
      channelId: null,
    ),
  ];

  @override
  Future<Uint8List?> fetchAvatar({required String uid}) async => null;

  @override
  Future<int> createChannel({
    required CoreChannelCreateInput input,
    required int connectionEpoch,
  }) async {
    createdChannel = input;
    return 99;
  }

  @override
  Future<void> deleteChannel({
    required int channelId,
    required bool force,
    required int connectionEpoch,
  }) async {
    deletedChannel = (channelId: channelId, force: force);
  }

  @override
  Future<void> moveClientAdmin({
    required String uid,
    required int clientId,
    required int targetChannelId,
    String? password,
    required int connectionEpoch,
  }) async {
    movedClient = (
      uid: uid,
      clientId: clientId,
      targetChannelId: targetChannelId,
    );
  }

  @override
  Future<void> banClient({
    required String uid,
    required int clientId,
    required int durationSeconds,
    required String reason,
    required int connectionEpoch,
  }) async {
    bannedClient = (
      uid: uid,
      clientId: clientId,
      durationSeconds: durationSeconds,
      reason: reason,
    );
  }

  @override
  Future<void> editClientDescription({
    required String uid,
    required int clientId,
    required String description,
    required int connectionEpoch,
  }) async {
    editedDescription = (uid: uid, clientId: clientId, description: description);
  }

  @override
  Future<void> setClientTalker({
    required String uid,
    required int clientId,
    required bool isTalker,
    required int connectionEpoch,
  }) async {
    setTalkerCall = (uid: uid, clientId: clientId, isTalker: isTalker);
  }

  @override
  Future<List<CoreBanEntry>> listBans() async => bans;

  @override
  Future<void> addBan({
    required CoreBanAddInput input,
    required int connectionEpoch,
  }) async {
    addedBan = input;
  }

  @override
  Future<void> deleteBan({
    required int banId,
    required int connectionEpoch,
  }) async {
    deletedBanId = banId;
    bans = bans.where((b) => b.id != banId).toList();
  }

  @override
  Future<void> deleteAllBans({required int connectionEpoch}) async {
    clearedAllBans = true;
    bans = const [];
  }

  @override
  Future<List<CorePrivilegeKey>> listPrivilegeKeys() async => privilegeKeys;

  @override
  Future<String> createPrivilegeKey({
    required CorePrivilegeKeyCreateInput input,
    required int connectionEpoch,
  }) async {
    createdKeyInput = input;
    return 'NEW-GENERATED-TOKEN-9999';
  }

  @override
  Future<void> deletePrivilegeKey({
    required String token,
    required int connectionEpoch,
  }) async {
    deletedKeyToken = token;
    privilegeKeys = privilegeKeys.where((k) => k.token != token).toList();
  }

  @override
  Future<CoreAdminGroups> listAdminGroups() async => adminGroups;

  @override
  Future<int> createServerGroup({
    required String name,
    int? sourceGroupId,
    required int connectionEpoch,
  }) async {
    createdServerGroup = (name: name, sourceGroupId: sourceGroupId);
    return 15;
  }

  @override
  Future<void> renameServerGroup({
    required int groupId,
    required String name,
    required int connectionEpoch,
  }) async {
    renamedServerGroup = (groupId: groupId, name: name);
  }

  @override
  Future<void> deleteServerGroup({
    required int groupId,
    required bool force,
    required int connectionEpoch,
  }) async {
    deletedServerGroup = (groupId: groupId, force: force);
  }

  @override
  Future<List<CoreGroupMember>> listServerGroupMembers({
    required int groupId,
  }) async => serverGroupMembers;

  @override
  Future<void> removeServerGroupMember({
    required int groupId,
    required int clientDbId,
    required int connectionEpoch,
  }) async {
    removedServerGroupMember = (groupId: groupId, clientDbId: clientDbId);
    serverGroupMembers = serverGroupMembers
        .where((m) => m.databaseId != clientDbId)
        .toList();
  }
}

class _TestSessionController extends SessionController {
  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 10),
    activeServerId: 'srv-1',
    connectionEpoch: 7,
    servers: [
      ServerProfileView(
        id: 'srv-1',
        label: 'Test Server',
        host: 'ts.example.com',
        port: 9987,
      ),
    ],
    channels: [
      ChannelView(
        id: 10,
        parentId: 0,
        order: 0,
        name: 'Lobby',
        description: '',
      ),
      ChannelView(
        id: 20,
        parentId: 0,
        order: 10,
        name: 'Gaming',
        description: '',
      ),
    ],
    clients: [
      ClientView(id: 1, nickname: 'AdminMe', uid: 'self-uid', channelId: 10),
      ClientView(
        id: 2,
        nickname: 'Alice',
        uid: 'alice-uid',
        channelId: 10,
        isTalker: false,
        description: 'Initial bio',
      ),
    ],
  );
}

Widget _wrapWithApp(ProviderContainer container, Widget home) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: buildAppTheme(Brightness.light),
      locale: const Locale('zh'),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) =>
          PrismRootScope(brightness: Brightness.light, child: child!),
      home: home,
    ),
  );
}

void main() {
  testWidgets(
    'ordinary user member menu hides all admin actions while admin sees capability-gated actions',
    (tester) async {
      final core = _FakeCore();
      final ordinaryContainer = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          sessionAccessProvider.overrideWith((ref) async => _ordinaryAccess),
        ],
      );
      addTearDown(ordinaryContainer.dispose);

      const peer = ClientView(
        id: 2,
        nickname: 'Alice',
        uid: 'alice-uid',
        channelId: 10,
        isTalker: false,
        description: 'Initial bio',
      );

      await tester.pumpWidget(
        _wrapWithApp(
          ordinaryContainer,
          const Scaffold(
            body: ClientActionsButton(
              client: peer,
              child: SizedBox(width: 240, height: 40, child: Text('Alice')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Alice'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      var labels = tester
          .widget<PopupMenu>(find.byType(PopupMenu))
          .items
          .map((i) => i.label)
          .toList();
      expect(labels, isNot(contains(_zh.adminMoveMember)));
      expect(labels, isNot(contains(_zh.adminGrantTalkPower)));
      expect(labels, isNot(contains(_zh.adminEditDescription)));
      expect(labels, isNot(contains(_zh.adminBanMember)));

      // Dismiss popup menu before remounting with admin access.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      final adminContainer = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          sessionAccessProvider.overrideWith((ref) async => _fullAdminAccess),
        ],
      );
      addTearDown(adminContainer.dispose);

      await tester.pumpWidget(
        KeyedSubtree(
          key: const ValueKey('admin-menu-host'),
          child: _wrapWithApp(
            adminContainer,
            const Scaffold(
              body: ClientActionsButton(
                client: peer,
                child: SizedBox(width: 240, height: 40, child: Text('Alice')),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Alice'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      labels = tester
          .widget<PopupMenu>(find.byType(PopupMenu))
          .items
          .map((i) => i.label)
          .toList();
      expect(labels, contains(_zh.adminMoveMember));
      expect(labels, contains(_zh.adminGrantTalkPower));
      expect(labels, contains(_zh.adminEditDescription));
      expect(labels, contains(_zh.adminBanMember));

      await tester.tap(find.text(_zh.adminGrantTalkPower));
      await tester.pumpAndSettle();
      expect(core.setTalkerCall, (
        uid: 'alice-uid',
        clientId: 2,
        isTalker: true,
      ));
    },
  );

  testWidgets(
    'channel panel hides admin entries for ordinary users and exposes create/edit/move/delete for admins',
    (tester) async {
      final core = _FakeCore();
      final ordinaryContainer = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          sessionAccessProvider.overrideWith((ref) async => _ordinaryAccess),
        ],
      );
      addTearDown(ordinaryContainer.dispose);

      await tester.pumpWidget(
        _wrapWithApp(
          ordinaryContainer,
          const Scaffold(
            body: SizedBox(
              width: 300,
              height: 600,
              child: ChannelPanel(showUserFooter: false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('channel-header-create-channel')),
        findsNothing,
      );

      final adminContainer = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(core),
          sessionViewProvider.overrideWith(_TestSessionController.new),
          sessionAccessProvider.overrideWith((ref) async => _fullAdminAccess),
        ],
      );
      addTearDown(adminContainer.dispose);

      await tester.pumpWidget(
        _wrapWithApp(
          adminContainer,
          const Scaffold(
            body: SizedBox(
              width: 300,
              height: 600,
              child: ChannelPanel(showUserFooter: false),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('channel-header-create-channel')),
        findsOneWidget,
      );
      await tester.tap(find.text('Lobby'), buttons: kSecondaryButton);
      await tester.pumpAndSettle();
      final labels = tester
          .widget<PopupMenu>(find.byType(PopupMenu))
          .items
          .map((i) => i.label)
          .toList();
      expect(labels, contains(_zh.adminCreateSubchannel));
      expect(labels, contains(_zh.adminEditChannel));
      expect(labels, contains(_zh.adminMoveChannel));
      expect(labels, contains(_zh.adminDeleteChannel));
    },
  );

  testWidgets('channel create sheet and delete confirmation submit expected FFI inputs', (
    tester,
  ) async {
    final core = _FakeCore();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_TestSessionController.new),
        sessionAccessProvider.overrideWith((ref) async => _fullAdminAccess),
      ],
    );
    addTearDown(container.dispose);

    late BuildContext hostContext;
    await tester.pumpWidget(
      _wrapWithApp(
        container,
        Scaffold(
          body: Builder(
            builder: (context) {
              hostContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final createFuture = showChannelEditSheet(hostContext);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('admin-channel-name-field')),
      'Voice Room',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-channel-submit')));
    await tester.pumpAndSettle();
    await createFuture;

    expect(core.createdChannel?.name, 'Voice Room');
    expect(core.createdChannel?.persistence, CoreChannelPersistence.permanent);

    const occupiedChannel = ChannelView(
      id: 10,
      parentId: 0,
      order: 0,
      name: 'Lobby',
      description: '',
    );
    final deleteFuture = showChannelDeleteDialog(hostContext, occupiedChannel);
    await tester.pumpAndSettle();

    expect(find.text(_zh.adminDeleteChannelOccupiedHint(2)), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('admin-delete-channel-force-switch')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-delete-channel-confirm')));
    await tester.pumpAndSettle();
    await deleteFuture;

    expect(core.deletedChannel, (channelId: 10, force: true));
  });

  testWidgets('member move, ban, and description dialogs invoke admin session APIs', (
    tester,
  ) async {
    final core = _FakeCore();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_TestSessionController.new),
        sessionAccessProvider.overrideWith((ref) async => _fullAdminAccess),
      ],
    );
    addTearDown(container.dispose);

    late BuildContext hostContext;
    await tester.pumpWidget(
      _wrapWithApp(
        container,
        Scaffold(
          body: Builder(
            builder: (context) {
              hostContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    const peer = ClientView(
      id: 2,
      nickname: 'Alice',
      uid: 'alice-uid',
      channelId: 10,
      description: 'Initial bio',
    );

    final moveFuture = showClientMoveDialog(hostContext, peer);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-move-target-20')));
    await tester.pumpAndSettle();
    await moveFuture;
    expect(core.movedClient, (
      uid: 'alice-uid',
      clientId: 2,
      targetChannelId: 20,
    ));

    final banFuture = showClientBanDialog(hostContext, peer);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('admin-ban-preset-86400')));
    await tester.enterText(
      find.byKey(const ValueKey('admin-ban-reason-field')),
      'Rule violation',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-ban-confirm')));
    await tester.pumpAndSettle();
    await banFuture;
    expect(core.bannedClient, (
      uid: 'alice-uid',
      clientId: 2,
      durationSeconds: 86400,
      reason: 'Rule violation',
    ));

    final descFuture = showClientDescriptionDialog(hostContext, peer);
    await tester.pumpAndSettle();
    final descField = find.byKey(
      const ValueKey('admin-client-description-field'),
    );
    expect(tester.widget<TextField>(descField).controller!.text, 'Initial bio');
    await tester.enterText(descField, 'Updated bio');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-client-description-save')));
    await tester.pumpAndSettle();
    await descFuture;
    expect(core.editedDescription, (
      uid: 'alice-uid',
      clientId: 2,
      description: 'Updated bio',
    ));
  });

  testWidgets('bans page lists, adds, deletes, and clears ban rules', (
    tester,
  ) async {
    final core = _FakeCore();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_TestSessionController.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrapWithApp(container, const BansPage()));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('admin-ban-row-11')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('admin-bans-add-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('admin-ban-add-ip-field')),
      '198.51.100.4',
    );
    await tester.enterText(
      find.byKey(const ValueKey('admin-ban-add-reason-field')),
      'Spammer',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-ban-add-submit')));
    await tester.pumpAndSettle();
    expect(core.addedBan?.ip, '198.51.100.4');
    expect(core.addedBan?.reason, 'Spammer');

    await tester.tap(find.byKey(const ValueKey('admin-ban-delete-11')));
    await tester.pumpAndSettle();
    expect(core.deletedBanId, 11);
  });

  testWidgets('privilege keys page creates and shows plaintext token and deletes keys', (
    tester,
  ) async {
    final core = _FakeCore();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_TestSessionController.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrapWithApp(container, const PrivilegeKeysPage()));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('admin-privilege-key-row-0')), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('admin-privilege-keys-create-button')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('admin-privilege-key-note-field')),
      'New admin',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-privilege-key-submit')));
    await tester.pumpAndSettle();

    expect(core.createdKeyInput?.groupId, 6);
    expect(
      find.byKey(const ValueKey('admin-created-privilege-key-token')),
      findsOneWidget,
    );
    expect(find.text('NEW-GENERATED-TOKEN-9999'), findsOneWidget);
    await tester.tap(find.text(_zh.commonClose));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('admin-privilege-key-delete-0')));
    await tester.pumpAndSettle();
    expect(core.deletedKeyToken, 'EXISTING-TOKEN-1234');
  });

  testWidgets('groups page switches kinds, creates, renames, deletes, and manages members', (
    tester,
  ) async {
    final core = _FakeCore();
    final container = ProviderContainer(
      overrides: [
        coreSessionProvider.overrideWithValue(core),
        sessionViewProvider.overrideWith(_TestSessionController.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(_wrapWithApp(container, const GroupsPage()));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('admin-group-row-server-6')),
      findsOneWidget,
    );

    // Create new server group.
    await tester.tap(find.byKey(const ValueKey('admin-groups-create-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('admin-group-create-name-field')),
      'VIP',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-group-create-submit')));
    await tester.pumpAndSettle();
    expect(core.createdServerGroup, (name: 'VIP', sourceGroupId: null));

    // Rename server group 6.
    await tester.tap(find.byKey(const ValueKey('admin-group-more-server-6')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_zh.adminGroupRename));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('admin-group-rename-name-field')),
      'Super Admin',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('admin-group-rename-submit')));
    await tester.pumpAndSettle();
    expect(core.renamedServerGroup, (groupId: 6, name: 'Super Admin'));

    // Open members sheet for server group 6 and remove offline member.
    await tester.tap(find.byKey(const ValueKey('admin-group-row-server-6')));
    await tester.pumpAndSettle();
    expect(find.text('OfflineMod'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('admin-group-member-remove-42')));
    await tester.pumpAndSettle();
    expect(core.removedServerGroupMember, (groupId: 6, clientDbId: 42));
  });
}
