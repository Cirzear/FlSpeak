part of '../providers.dart';

mixin _SessionAdminMixin on _SessionControllerBase {
  CoreSession get _adminCore => ref.read(coreSessionProvider);
  AppLocalizations get _adminL10n => ref.read(appLocalizationsProvider);

  Future<T?> _runAdminQuery<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on CoreError catch (err) {
      _notifyCoreError(err);
      return null;
    } catch (_) {
      if (ref.mounted) {
        _notify(_adminL10n.errorInternal);
      }
      return null;
    }
  }

  Future<bool> _runAdminMutation(
    Future<void> Function() action, {
    String? successMessage,
  }) async {
    try {
      await action();
      if (ref.mounted && successMessage != null && successMessage.isNotEmpty) {
        _notify(successMessage, tone: NoticeTone.info);
      }
      return true;
    } on CoreError catch (err) {
      _notifyCoreError(err);
      return false;
    } catch (_) {
      if (ref.mounted) {
        _notify(_adminL10n.errorInternal);
      }
      return false;
    }
  }

  Future<CoreChannelDetails?> getChannelDetails(int channelId) =>
      _runAdminQuery(() => _adminCore.getChannelDetails(channelId: channelId));

  Future<int?> createChannel(CoreChannelCreateInput input) async {
    final epoch = state.connectionEpoch;
    final l10n = _adminL10n;
    try {
      final cid = await _adminCore.createChannel(
        input: input,
        connectionEpoch: epoch,
      );
      if (ref.mounted) {
        _notify(l10n.adminChannelCreated, tone: NoticeTone.info);
      }
      return cid;
    } on CoreError catch (err) {
      _notifyCoreError(err);
      return null;
    } catch (_) {
      if (ref.mounted) {
        _notify(l10n.errorInternal);
      }
      return null;
    }
  }

  Future<bool> editChannel(CoreChannelEditInput input) => _runAdminMutation(
    () => _adminCore.editChannel(
      input: input,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminChannelUpdated,
  );

  Future<bool> moveChannel({
    required int channelId,
    required int parentId,
    int? order,
  }) => _runAdminMutation(
    () => _adminCore.moveChannel(
      channelId: channelId,
      parentId: parentId,
      order: order,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminChannelMoved,
  );

  Future<bool> deleteChannel({required int channelId, bool force = false}) =>
      _runAdminMutation(
        () => _adminCore.deleteChannel(
          channelId: channelId,
          force: force,
          connectionEpoch: state.connectionEpoch,
        ),
        successMessage: _adminL10n.adminChannelDeleted,
      );

  Future<CoreServerDetails?> getServerDetails() =>
      _runAdminQuery(_adminCore.getServerDetails);

  Future<bool> editServer(CoreServerEditInput input) => _runAdminMutation(
    () => _adminCore.editServer(
      input: input,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminServerUpdated,
  );

  Future<bool> moveClientAdmin(
    ClientView client,
    int targetChannelId, {
    String? password,
  }) => _runAdminMutation(
    () => _adminCore.moveClientAdmin(
      uid: client.uid,
      clientId: client.id,
      targetChannelId: targetChannelId,
      password: password,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminMemberMoved(client.nickname),
  );

  Future<bool> banClient(
    ClientView client, {
    required int durationSeconds,
    required String reason,
  }) => _runAdminMutation(
    () => _adminCore.banClient(
      uid: client.uid,
      clientId: client.id,
      durationSeconds: durationSeconds,
      reason: reason,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminMemberBanned(client.nickname),
  );

  Future<bool> editClientDescription(ClientView client, String description) =>
      _runAdminMutation(
        () => _adminCore.editClientDescription(
          uid: client.uid,
          clientId: client.id,
          description: description,
          connectionEpoch: state.connectionEpoch,
        ),
        successMessage: _adminL10n.adminDescriptionUpdated,
      );

  Future<bool> setClientTalker(ClientView client, {required bool isTalker}) =>
      _runAdminMutation(
        () => _adminCore.setClientTalker(
          uid: client.uid,
          clientId: client.id,
          isTalker: isTalker,
          connectionEpoch: state.connectionEpoch,
        ),
        successMessage: isTalker
            ? _adminL10n.adminTalkPowerGranted(client.nickname)
            : _adminL10n.adminTalkPowerRevoked(client.nickname),
      );

  Future<List<CoreBanEntry>?> listBans() => _runAdminQuery(_adminCore.listBans);

  Future<bool> addBan(CoreBanAddInput input) => _runAdminMutation(
    () =>
        _adminCore.addBan(input: input, connectionEpoch: state.connectionEpoch),
    successMessage: _adminL10n.adminBanRuleAdded,
  );

  Future<bool> deleteBan(int banId) => _runAdminMutation(
    () => _adminCore.deleteBan(
      banId: banId,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminBanRuleDeleted,
  );

  Future<bool> deleteAllBans() => _runAdminMutation(
    () => _adminCore.deleteAllBans(connectionEpoch: state.connectionEpoch),
    successMessage: _adminL10n.adminBanAllCleared,
  );

  Future<List<CorePrivilegeKey>?> listPrivilegeKeys() =>
      _runAdminQuery(_adminCore.listPrivilegeKeys);

  Future<String?> createPrivilegeKey(CorePrivilegeKeyCreateInput input) =>
      _runAdminQuery(
        () => _adminCore.createPrivilegeKey(
          input: input,
          connectionEpoch: state.connectionEpoch,
        ),
      );

  Future<bool> deletePrivilegeKey(String token) => _runAdminMutation(
    () => _adminCore.deletePrivilegeKey(
      token: token,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminPrivilegeKeyDeleted,
  );

  Future<CoreAdminGroups?> listAdminGroups() =>
      _runAdminQuery(_adminCore.listAdminGroups);

  Future<int?> createServerGroup({required String name, int? sourceGroupId}) =>
      _runAdminQuery(() async {
        final l10n = _adminL10n;
        final id = await _adminCore.createServerGroup(
          name: name,
          sourceGroupId: sourceGroupId,
          connectionEpoch: state.connectionEpoch,
        );
        if (ref.mounted) {
          _notify(l10n.adminGroupCreated, tone: NoticeTone.info);
        }
        return id;
      });

  Future<bool> renameServerGroup({
    required int groupId,
    required String name,
  }) => _runAdminMutation(
    () => _adminCore.renameServerGroup(
      groupId: groupId,
      name: name,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminGroupRenamed,
  );

  Future<bool> deleteServerGroup({required int groupId, bool force = false}) =>
      _runAdminMutation(
        () => _adminCore.deleteServerGroup(
          groupId: groupId,
          force: force,
          connectionEpoch: state.connectionEpoch,
        ),
        successMessage: _adminL10n.adminGroupDeleted,
      );

  Future<List<CoreGroupMember>?> listServerGroupMembers(int groupId) =>
      _runAdminQuery(() => _adminCore.listServerGroupMembers(groupId: groupId));

  Future<bool> addServerGroupMember({
    required int groupId,
    int? clientDbId,
    String? uid,
  }) => _runAdminMutation(
    () => _adminCore.addServerGroupMember(
      groupId: groupId,
      clientDbId: clientDbId,
      uid: uid,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminGroupMemberAdded,
  );

  Future<bool> removeServerGroupMember({
    required int groupId,
    required int clientDbId,
  }) => _runAdminMutation(
    () => _adminCore.removeServerGroupMember(
      groupId: groupId,
      clientDbId: clientDbId,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminGroupMemberRemoved,
  );

  Future<int?> createChannelGroup({required String name, int? sourceGroupId}) =>
      _runAdminQuery(() async {
        final l10n = _adminL10n;
        final id = await _adminCore.createChannelGroup(
          name: name,
          sourceGroupId: sourceGroupId,
          connectionEpoch: state.connectionEpoch,
        );
        if (ref.mounted) {
          _notify(l10n.adminGroupCreated, tone: NoticeTone.info);
        }
        return id;
      });

  Future<bool> renameChannelGroup({
    required int groupId,
    required String name,
  }) => _runAdminMutation(
    () => _adminCore.renameChannelGroup(
      groupId: groupId,
      name: name,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminGroupRenamed,
  );

  Future<bool> deleteChannelGroup({required int groupId, bool force = false}) =>
      _runAdminMutation(
        () => _adminCore.deleteChannelGroup(
          groupId: groupId,
          force: force,
          connectionEpoch: state.connectionEpoch,
        ),
        successMessage: _adminL10n.adminGroupDeleted,
      );

  Future<List<CoreGroupMember>?> listChannelGroupMembers(
    int groupId, {
    int? channelId,
  }) => _runAdminQuery(
    () => _adminCore.listChannelGroupMembers(
      groupId: groupId,
      channelId: channelId,
    ),
  );

  Future<bool> removeChannelGroupMember({
    required int channelId,
    required int clientDbId,
  }) => _runAdminMutation(
    () => _adminCore.removeChannelGroupMember(
      channelId: channelId,
      clientDbId: clientDbId,
      connectionEpoch: state.connectionEpoch,
    ),
    successMessage: _adminL10n.adminGroupMemberRemoved,
  );
}
