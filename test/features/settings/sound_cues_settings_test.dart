import 'package:flspeak_ffi/flspeak_ffi.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart'
    hide
        ButtonStyle,
        FilledButton,
        IconButton,
        OutlinedButton,
        PopupMenuItem,
        Slider,
        Switch,
        TextButton;

import 'package:flspeak/core/models.dart';
import 'package:flspeak/core/preferences.dart';
import 'package:flspeak/core/providers.dart';
import 'package:flspeak/features/settings/settings_page.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/theme/app_theme.dart';
import 'package:flspeak/widgets/prism.dart';

typedef _SoundCuesConfigCall = ({CoreSoundCuesSettings config, bool persist});

class _SoundCuesCore extends Fake implements CoreSession {
  @override
  Future<AudioDevicesView> listAudioDevices() async =>
      const AudioDevicesView(inputs: [], outputs: []);
}

class _Controller extends SessionController {
  final configCalls = <_SoundCuesConfigCall>[];
  final previews = <String>[];
  final imports = <({String cueId, String sourcePath})>[];
  final clears = <String>[];
  final packImports = <String>[];
  int packClearCount = 0;

  CoreSoundPackImportReport? nextPackReport;

  @override
  SessionView build() => const SessionView(
    state: CoreSessionState.connected(clientId: 1, channelId: 1),
    soundCues: defaultSoundCuesSettings,
  );

  @override
  Future<void> setSoundCuesConfig(
    CoreSoundCuesSettings config, {
    required bool persist,
  }) async {
    configCalls.add((config: config, persist: persist));
    state = state.copyWith(
      soundCues: CoreSoundCuesSettings(
        enabled: config.enabled,
        volumePercent: config.volumePercent,
        events: config.events,
        activePack: state.soundCues.activePack,
        packFiles: state.soundCues.packFiles,
        customFiles: state.soundCues.customFiles,
      ),
    );
  }

  @override
  Future<void> previewSoundCue(String cueId) async {
    previews.add(cueId);
  }

  @override
  Future<bool> setCustomSoundCue(String cueId, String sourcePath) async {
    imports.add((cueId: cueId, sourcePath: sourcePath));
    final next = [
      for (final entry in state.soundCues.customFiles)
        if (entry.cueId != cueId) entry,
      CoreSoundCueCustomFile(cueId: cueId, filename: '$cueId.wav'),
    ];
    state = state.copyWith(
      soundCues: CoreSoundCuesSettings(
        enabled: state.soundCues.enabled,
        volumePercent: state.soundCues.volumePercent,
        events: state.soundCues.events,
        activePack: state.soundCues.activePack,
        packFiles: state.soundCues.packFiles,
        customFiles: next,
      ),
    );
    return true;
  }

  @override
  Future<bool> clearCustomSoundCue(String cueId) async {
    clears.add(cueId);
    final next = [
      for (final entry in state.soundCues.customFiles)
        if (entry.cueId != cueId) entry,
    ];
    state = state.copyWith(
      soundCues: CoreSoundCuesSettings(
        enabled: state.soundCues.enabled,
        volumePercent: state.soundCues.volumePercent,
        events: state.soundCues.events,
        activePack: state.soundCues.activePack,
        packFiles: state.soundCues.packFiles,
        customFiles: next,
      ),
    );
    return true;
  }

  @override
  Future<CoreSoundPackImportReport?> importSoundPack(String archivePath) async {
    packImports.add(archivePath);
    final report =
        nextPackReport ??
        const CoreSoundPackImportReport(
          pack: CoreSoundPackMeta(
            name: 'Chinese Female',
            author: 'Tester',
            version: '1.0',
            matchedCount: 2,
          ),
          importedCount: 2,
          skippedTtsCount: 1,
          skippedInvalidCount: 1,
          skippedDetails: <String>['CLIENT_POKE_RECEIVED: corrupt audio'],
        );
    state = state.copyWith(
      soundCues: CoreSoundCuesSettings(
        enabled: state.soundCues.enabled,
        volumePercent: state.soundCues.volumePercent,
        events: state.soundCues.events,
        activePack: report.pack,
        packFiles: const <CoreSoundCueCustomFile>[
          CoreSoundCueCustomFile(cueId: 'connect', filename: 'connect.wav'),
          CoreSoundCueCustomFile(
            cueId: 'channel_switched',
            filename: 'channel_switched.wav',
          ),
        ],
        customFiles: state.soundCues.customFiles,
      ),
    );
    return report;
  }

  @override
  Future<bool> clearSoundPack() async {
    packClearCount++;
    state = state.copyWith(
      soundCues: CoreSoundCuesSettings(
        enabled: state.soundCues.enabled,
        volumePercent: state.soundCues.volumePercent,
        events: state.soundCues.events,
        activePack: null,
        packFiles: const <CoreSoundCueCustomFile>[],
        customFiles: state.soundCues.customFiles,
      ),
    );
    return true;
  }
}

void main() {
  testWidgets(
    'Level 2 Sound Cues exposes sound pack import/clear, 10 group toggles, disabled silent preview, and modal controls',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late _Controller controller;
      final container = ProviderContainer(
        overrides: [
          coreSessionProvider.overrideWithValue(_SoundCuesCore()),
          sessionViewProvider.overrideWith(() => controller = _Controller()),
          preferencesStoreProvider.overrideWithValue(
            PreferencesStore.inMemory(
              preferences: const SessionPreferences(
                nickname: 'Alpha',
                locale: 'zh',
              ),
            ),
          ),
          startupUpdateCheckEnabledProvider.overrideWithValue(false),
          soundCueFilePickerProvider.overrideWithValue(
            () async => '/tmp/custom-poke.wav',
          ),
          soundPackFilePickerProvider.overrideWithValue(
            () async => '/tmp/female.ts3_soundpack',
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildAppTheme(Brightness.light),
            locale: const Locale('zh'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (context, child) =>
                PrismRootScope(brightness: Brightness.light, child: child!),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final zh = lookupAppLocalizations(const Locale('zh'));
      // Overview (grouped with ListHeader) -> Sound Cues (3 sections: Sound cues, Sound pack, Events).
      expect(find.byType(ListHeader), findsNWidgets(4));
      final soundCuesTile = find.byKey(const ValueKey('settings-sound-cues'));
      expect(soundCuesTile, findsOneWidget);

      await tester.ensureVisible(soundCuesTile);
      await tester.tap(soundCuesTile);
      await tester.pumpAndSettle();
      expect(find.byType(ListHeader), findsNWidgets(3));
      expect(find.byType(Tooltip), findsNothing);

      // Verify all 10 event groups exist.
      for (final group in SoundCueGroup.values) {
        final groupFinder = find.byKey(
          ValueKey('settings-sound-cue-group-${group.name}'),
        );
        await tester.ensureVisible(groupFinder);
        expect(groupFinder, findsOneWidget);
      }

      // Scroll back to top for Sound pack & master switch checks.
      final packImportBtn = find.byKey(
        const ValueKey('settings-sound-pack-import'),
      );
      await tester.ensureVisible(packImportBtn);
      expect(find.text(zh.settingsSoundPackBuiltin), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-sound-pack-clear')),
        findsNothing,
      );

      // Before pack import, non-builtin cue preview button is disabled.
      final selfChannelOpen = find.byKey(
        const ValueKey('settings-sound-cue-group-selfChannel-open'),
      );
      await tester.ensureVisible(selfChannelOpen);
      await tester.tap(selfChannelOpen);
      await tester.pumpAndSettle();
      final switchedPreview = tester.widget<IconButton>(
        find.byKey(const ValueKey('sound-cue-channel_switched-preview')),
      );
      expect(switchedPreview.onPressed, isNull);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Import sound pack: shows skipped details modal and updates active pack tile.
      await tester.ensureVisible(packImportBtn);
      await tester.tap(packImportBtn);
      await tester.pumpAndSettle();
      expect(controller.packImports, ['/tmp/female.ts3_soundpack']);
      expect(find.text('CLIENT_POKE_RECEIVED: corrupt audio'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('settings-sound-pack-skipped-close')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Chinese Female'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings-sound-pack-clear')),
        findsOneWidget,
      );

      // After pack import, channel_switched now has a pack source and preview is enabled.
      await tester.ensureVisible(selfChannelOpen);
      await tester.tap(selfChannelOpen);
      await tester.pumpAndSettle();
      final switchedPreviewAfter = tester.widget<IconButton>(
        find.byKey(const ValueKey('sound-cue-channel_switched-preview')),
      );
      expect(switchedPreviewAfter.onPressed, isNotNull);
      await tester.tap(
        find.byKey(const ValueKey('sound-cue-channel_switched-preview')),
      );
      await tester.pump();
      expect(controller.previews, ['channel_switched']);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Clear sound pack goes through confirmation modal.
      final packClearBtn = find.byKey(
        const ValueKey('settings-sound-pack-clear'),
      );
      await tester.ensureVisible(packClearBtn);
      await tester.tap(packClearBtn);
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const ValueKey('settings-sound-pack-clear-confirm')),
      );
      await tester.pumpAndSettle();
      expect(controller.packClearCount, 1);
      expect(find.text(zh.settingsSoundPackBuiltin), findsOneWidget);

      // Master switch toggles and persists.
      final masterSwitch = find.byKey(
        const ValueKey('settings-sound-cues-enabled'),
      );
      await tester.ensureVisible(masterSwitch);
      await tester.tap(masterSwitch);
      await tester.pumpAndSettle();
      expect(controller.configCalls.last.config.enabled, isFalse);
      expect(controller.configCalls.last.persist, isTrue);

      // Volume slider drags without persisting and commits on end.
      final slider = tester.widget<Slider>(
        find.byKey(const ValueKey('settings-sound-cues-volume-slider')),
      );
      slider.onChanged!(42);
      await tester.pump();
      expect(find.text('42%'), findsOneWidget);
      expect(controller.configCalls.last.persist, isFalse);
      expect(controller.configCalls.last.config.volumePercent, 42);

      slider.onChangeEnd!(42);
      await tester.pump();
      expect(controller.configCalls.last.persist, isTrue);
      expect(controller.configCalls.last.config.volumePercent, 42);

      // Group modal supports preview, replace, and reset.
      final pokeOpen = find.byKey(
        const ValueKey('settings-sound-cue-group-poke-open'),
      );
      await tester.ensureVisible(pokeOpen);
      await tester.tap(pokeOpen);
      await tester.pumpAndSettle();
      expect(find.text(zh.settingsSoundCuePoke), findsOneWidget);
      expect(find.text(zh.settingsSoundCueDefault), findsOneWidget);
      expect(find.byKey(const ValueKey('sound-cue-poke-reset')), findsNothing);
      expect(find.byType(Tooltip), findsNothing);

      await tester.tap(find.byKey(const ValueKey('sound-cue-poke-preview')));
      await tester.pump();
      expect(controller.previews, ['channel_switched', 'poke']);

      await tester.tap(find.byKey(const ValueKey('sound-cue-poke-replace')));
      await tester.pumpAndSettle();
      expect(controller.imports, [
        (cueId: 'poke', sourcePath: '/tmp/custom-poke.wav'),
      ]);
      expect(find.text('poke.wav'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('sound-cue-poke-reset')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('sound-cue-poke-reset')));
      await tester.pumpAndSettle();
      expect(controller.clears, ['poke']);
      expect(find.text(zh.settingsSoundCueDefault), findsOneWidget);
    },
  );
}
