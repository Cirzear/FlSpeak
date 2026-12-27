import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flspeak/core/platform/desktop_window.dart';
import 'package:flspeak/l10n/app_localizations.dart';
import 'package:flspeak/localization.dart';
import 'package:flspeak/widgets/caption_icon.dart';
import 'package:flspeak/widgets/window_header.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final List<MethodCall> calls = [];

  setUp(() {
    calls.clear();
    WindowChrome.attach();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flspeak/window'), (
          call,
        ) async {
          calls.add(call);
          if (call.method == 'isAlwaysOnTop') {
            return WindowChrome.isPinned.value;
          }
          if (call.method == 'isMaximized') {
            return WindowChrome.isMaximized.value;
          }
          if (call.method == 'isFullScreen') {
            return WindowChrome.fullScreen.value;
          }
          return null;
        });
    WindowChrome.isPinned.value = false;
    WindowChrome.isMaximized.value = false;
    WindowChrome.fullScreen.value = false;
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('flspeak/window'), null);
  });

  group('showsWindowHeader', () {
    test('Windows always draws its own header at wide and narrow widths', () {
      expect(
        showsWindowHeader(isMacOS: false, isWindows: true, isMobileView: false),
        isTrue,
      );
      expect(
        showsWindowHeader(isMacOS: false, isWindows: true, isMobileView: true),
        isTrue,
      );
    });

    test('macOS only draws header when in mobile view', () {
      expect(
        showsWindowHeader(isMacOS: true, isWindows: false, isMobileView: false),
        isFalse,
      );
      expect(
        showsWindowHeader(isMacOS: true, isWindows: false, isMobileView: true),
        isTrue,
      );
    });
  });

  group('desktop minimum window size', () {
    test('uses 380x600 and identifies desktop platforms only', () {
      expect(desktopMinWindowSize, const Size(380, 600));
      for (final desktop in [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        expect(isDesktopWindowPlatform(desktop), isTrue);
      }
      for (final mobile in [
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.fuchsia,
      ]) {
        expect(isDesktopWindowPlatform(mobile), isFalse);
      }
    });

    test('setMinimumSize invokes native channel only on desktop', () async {
      for (final desktop in [
        TargetPlatform.macOS,
        TargetPlatform.windows,
        TargetPlatform.linux,
      ]) {
        calls.clear();
        await WindowChrome.setMinimumSize(
          desktopMinWindowSize,
          platform: desktop,
        );
        expect(calls, hasLength(1));
        expect(calls.single.method, 'setMinimumSize');
        expect(calls.single.arguments, <String, double>{
          'width': 380.0,
          'height': 600.0,
        });
      }

      for (final mobile in [TargetPlatform.iOS, TargetPlatform.android]) {
        calls.clear();
        await WindowChrome.setMinimumSize(
          desktopMinWindowSize,
          platform: mobile,
        );
        expect(calls, isEmpty);
      }
    });

    testWidgets(
      'macOS narrow window header keeps title clear of traffic lights at 380x600',
      (tester) async {
        tester.view.physicalSize = desktopMinWindowSize;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const titleKey = ValueKey('macos-narrow-title');
        await tester.pumpWidget(
          MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: WindowHeaderLayout(
                height: getWindowHeaderHeight(isMacOS: true),
                header: const WindowHeader(
                  title: Text(
                    'FlSpeak Very Long Window Title That Must Not Overlap Traffic Lights',
                    key: titleKey,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                child: const SizedBox.expand(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final titleRect = tester.getRect(find.byKey(titleKey));
        expect(
          titleRect.left,
          greaterThanOrEqualTo(macOSTrafficLightsArea.width),
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('WindowHeaderActions', () {
    testWidgets(
      'renders all 4 buttons on Windows with correct caption glyphs',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: WindowHeaderBar(
                height: 32,
                onDragStart: _noop,
                onDoubleTap: _noop,
                actions: WindowHeaderActions(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Pin button
        expect(find.byIcon(Icons.push_pin_outlined), findsOneWidget);

        // Caption glyph icons: minimize, maximize, close
        expect(
          find.byWidgetPredicate(
            (w) => w is CaptionIcon && w.glyph == CaptionGlyph.minimize,
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is CaptionIcon && w.glyph == CaptionGlyph.maximize,
          ),
          findsOneWidget,
        );
        expect(
          find.byWidgetPredicate(
            (w) => w is CaptionIcon && w.glyph == CaptionGlyph.close,
          ),
          findsOneWidget,
        );

        // Verify repo rule: No Tooltip widgets exist in the tree
        expect(find.byType(Tooltip), findsNothing);
      },
    );

    testWidgets('pin button toggles isPinned and calls setAlwaysOnTop', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: WindowHeaderBar(
              height: 32,
              onDragStart: _noop,
              onDoubleTap: _noop,
              actions: WindowHeaderActions(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byIcon(Icons.push_pin_outlined));
      await tester.pumpAndSettle();

      expect(calls.any((c) => c.method == 'setAlwaysOnTop'), isTrue);
    });

    testWidgets('minimize button triggers WindowChrome.minimize', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: WindowHeaderBar(
              height: 32,
              onDragStart: _noop,
              onDoubleTap: _noop,
              actions: WindowHeaderActions(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final minimizeFinder = find.byWidgetPredicate(
        (w) => w is CaptionIcon && w.glyph == CaptionGlyph.minimize,
      );
      await tester.tap(minimizeFinder);
      await tester.pumpAndSettle();

      expect(calls.any((c) => c.method == 'minimize'), isTrue);
    });

    testWidgets('maximize switches glyph between maximize and restore', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: WindowHeaderBar(
              height: 32,
              onDragStart: _noop,
              onDoubleTap: _noop,
              actions: WindowHeaderActions(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byWidgetPredicate(
          (w) => w is CaptionIcon && w.glyph == CaptionGlyph.maximize,
        ),
        findsOneWidget,
      );

      // Change state to maximized
      WindowChrome.isMaximized.value = true;
      await tester.pumpAndSettle();

      expect(
        find.byWidgetPredicate(
          (w) => w is CaptionIcon && w.glyph == CaptionGlyph.restore,
        ),
        findsOneWidget,
      );
    });

    testWidgets('close button triggers WindowChrome.close', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: WindowHeaderBar(
              height: 32,
              onDragStart: _noop,
              onDoubleTap: _noop,
              actions: WindowHeaderActions(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final closeFinder = find.byWidgetPredicate(
        (w) => w is CaptionIcon && w.glyph == CaptionGlyph.close,
      );
      await tester.tap(closeFinder);
      await tester.pumpAndSettle();

      expect(calls.any((c) => c.method == 'close'), isTrue);
    });
  });
}

void _noop() {}
