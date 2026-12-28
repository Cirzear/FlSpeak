import 'package:flspeak/core/platform/screen_audio_channel.dart';
import 'package:flspeak/core/webrtc_bindings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(ScreenAudioChannel.channelName);
  const webRtcChannel = MethodChannel('FlutterWebRTC.Method');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(webRtcChannel, null);
    const ScreenAudioChannel().setAudioTrackEndedHandler(null);
    WebRTC.initialized = false;
    resetWebRtcInitializeForTest();
    debugDefaultTargetPlatformOverride = null;
  });

  group('ScreenAudioChannel', () {
    test(
      'getCapabilities parses host map without invoking FlutterWebRTC.Method',
      () async {
        final webRtcCalls = <String>[];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(webRtcChannel, (call) async {
              webRtcCalls.add(call.method);
              return null;
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              expect(call.method, 'getScreenAudioCapabilities');
              return <String, dynamic>{
                'screenAudioSupported': true,
                'screenAudioExcludesSelf': true,
                'windowAudioSupported': true,
                'windowAudioExcludesSelf': true,
                'unsupportedReason': null,
                'windowUnsupportedReason': null,
                'hasAppCaptureRestriction': false,
                'backend': 'screencapturekit',
              };
            });

        const screenAudio = ScreenAudioChannel();
        final caps = await screenAudio.getCapabilities();

        expect(caps.screenAudioSupported, isTrue);
        expect(caps.screenAudioExcludesSelf, isTrue);
        expect(caps.windowAudioSupported, isTrue);
        expect(caps.windowAudioExcludesSelf, isTrue);
        expect(caps.backend, 'screencapturekit');
        expect(webRtcCalls, isEmpty);
      },
    );

    test('getCapabilities returns unsupported on MissingPluginException, PlatformException, or non-Map', () async {
      const screenAudio = ScreenAudioChannel();

      // MissingPluginException (e.g. Android where host channel is absent).
      expect(
        await screenAudio.getCapabilities(),
        ScreenAudioCapabilities.unsupported,
      );

      // PlatformException.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'probe_failed');
          });
      expect(
        await screenAudio.getCapabilities(),
        ScreenAudioCapabilities.unsupported,
      );

      // Non-map payload.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => 'invalid');
      expect(
        await screenAudio.getCapabilities(),
        ScreenAudioCapabilities.unsupported,
      );
    });

    test('startMacOsScreenAudioCapture wraps native track and wires enabled and stop through official FlutterWebRTC.Method', () async {
      final screenAudioCalls = <MethodCall>[];
      final webRtcCalls = <MethodCall>[];
      WebRTC.initialized = true;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            screenAudioCalls.add(call);
            if (call.method == 'startScreenAudioCapture') {
              return <String, dynamic>{
                'trackId': 'mac-audio-42',
                'label': 'Screen Audio',
                'kind': 'audio',
                'enabled': true,
              };
            }
            return true;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(webRtcChannel, (call) async {
            webRtcCalls.add(call);
            return null;
          });

      const screenAudio = ScreenAudioChannel();
      final track = await screenAudio.startMacOsScreenAudioCapture(
        sourceId: '1234',
        sourceType: SourceType.Window,
        streamId: 'stream-local-1',
      );

      expect(track, isA<HostScreenAudioTrack>());
      expect(track!.id, 'mac-audio-42');
      expect(track.label, 'Screen Audio');
      expect(track.kind, 'audio');
      expect(track.enabled, isTrue);
      expect(track.muted, isFalse);

      expect(screenAudioCalls, hasLength(1));
      expect(screenAudioCalls.single.method, 'startScreenAudioCapture');
      expect(screenAudioCalls.single.arguments, <String, dynamic>{
        'sourceId': '1234',
        'sourceType': 'window',
        'streamId': 'stream-local-1',
      });

      var muteCount = 0;
      var unmuteCount = 0;
      track.onMute = () => muteCount++;
      track.onUnMute = () => unmuteCount++;

      track.enabled = false;
      await pumpEventQueue();
      expect(track.enabled, isFalse);
      expect(track.muted, isTrue);
      expect(muteCount, 1);

      track.enabled = true;
      await pumpEventQueue();
      expect(track.enabled, isTrue);
      expect(track.muted, isFalse);
      expect(unmuteCount, 1);

      await track.stop();
      await screenAudio.stopMacOsScreenAudioCapture(trackId: track.id);

      expect(webRtcCalls.map((c) => c.method).toList(), [
        'mediaStreamTrackSetEnable',
        'mediaStreamTrackSetEnable',
        'trackDispose',
      ]);
      expect(webRtcCalls[0].arguments, <String, dynamic>{
        'trackId': 'mac-audio-42',
        'enabled': false,
        'peerConnectionId': 'local',
      });
      expect(webRtcCalls[1].arguments, <String, dynamic>{
        'trackId': 'mac-audio-42',
        'enabled': true,
        'peerConnectionId': 'local',
      });
      expect(webRtcCalls[2].arguments, <String, dynamic>{
        'trackId': 'mac-audio-42',
      });

      expect(screenAudioCalls.last.method, 'stopScreenAudioCapture');
      expect(screenAudioCalls.last.arguments, <String, dynamic>{
        'trackId': 'mac-audio-42',
      });
    });

    test('startMacOsScreenAudioCapture returns null on null, empty trackId, or plugin error', () async {
      const screenAudio = ScreenAudioChannel();

      expect(
        await screenAudio.startMacOsScreenAudioCapture(
          sourceId: '1',
          sourceType: SourceType.Screen,
          streamId: 's1',
        ),
        isNull,
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async => null);
      expect(
        await screenAudio.startMacOsScreenAudioCapture(
          sourceId: '1',
          sourceType: SourceType.Screen,
          streamId: 's1',
        ),
        isNull,
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (call) async => <String, dynamic>{'trackId': ''},
          );
      expect(
        await screenAudio.startMacOsScreenAudioCapture(
          sourceId: '1',
          sourceType: SourceType.Screen,
          streamId: 's1',
        ),
        isNull,
      );

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(code: 'capture_failed');
          });
      expect(
        await screenAudio.startMacOsScreenAudioCapture(
          sourceId: '1',
          sourceType: SourceType.Screen,
          streamId: 's1',
        ),
        isNull,
      );
    });

    test('setAudioTrackEndedHandler dispatches native onAudioTrackEnded calls until cleared', () async {
      const screenAudio = ScreenAudioChannel();
      final endedTrackIds = <String>[];
      screenAudio.setAudioTrackEndedHandler(endedTrackIds.add);

      const codec = StandardMethodCodec();
      Future<void> sendNativeCall(String method, Object? arguments) async {
        final encoded = codec.encodeMethodCall(MethodCall(method, arguments));
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              ScreenAudioChannel.channelName,
              encoded,
              (_) {},
            );
      }

      await sendNativeCall('onAudioTrackEnded', {'trackId': 'mac-audio-99'});
      await sendNativeCall('onAudioTrackEnded', {'trackId': ''});
      await sendNativeCall('otherMethod', {'trackId': 'ignored'});

      expect(endedTrackIds, ['mac-audio-99']);

      screenAudio.setAudioTrackEndedHandler(null);
      await sendNativeCall('onAudioTrackEnded', {'trackId': 'mac-audio-100'});
      expect(endedTrackIds, ['mac-audio-99']);
    });

    test('preparePeerConnectionFactory runs before WebRTC.initialize on macOS and is skipped on non-macOS', () async {
      final order = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            order.add('screen_audio:${call.method}');
            return true;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(webRtcChannel, (call) async {
            order.add('webrtc:${call.method}');
            return null;
          });

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await const ScreenAudioChannel().preparePeerConnectionFactory();
      expect(order, isEmpty);

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await ensureWebRtcInitialized();
      expect(order.first, 'screen_audio:preparePeerConnectionFactory');
      expect(order.any((entry) => entry.startsWith('webrtc:')), isTrue);
    });

    test('preparePeerConnectionFactory PlatformException aborts ensureWebRtcInitialized without falling back to default factory', () async {
      final webRtcCalls = <String>[];
      var shouldFail = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'preparePeerConnectionFactory');
            if (shouldFail) {
              throw PlatformException(
                code: 'factory_init_failed',
                message: 'plugin missing',
              );
            }
            return true;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(webRtcChannel, (call) async {
            webRtcCalls.add(call.method);
            return null;
          });

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await expectLater(
        ensureWebRtcInitialized(),
        throwsA(isA<PlatformException>()),
      );
      expect(webRtcCalls, isEmpty);

      // Subsequent retry succeeds cleanly after transient failure cleared cached future.
      shouldFail = false;
      await ensureWebRtcInitialized();
      expect(webRtcCalls, isNotEmpty);
    });

    test('FlutterWebRtcBindings.createVideoRenderer runs ensureWebRtcInitialized before createVideoRenderer channel call', () async {
      final order = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            order.add('screen_audio:${call.method}');
            return true;
          });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(webRtcChannel, (call) async {
            order.add('webrtc:${call.method}');
            if (call.method == 'createVideoRenderer') {
              return <String, dynamic>{'textureId': 7};
            }
            return null;
          });

      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      const bindings = FlutterWebRtcBindings();
      final renderer = bindings.createVideoRenderer();
      await renderer.initialize();
      addTearDown(() async {
        await renderer.dispose();
      });

      expect(order.first, 'screen_audio:preparePeerConnectionFactory');
      final initIdx = order.indexOf('webrtc:initialize');
      final createIdx = order.indexOf('webrtc:createVideoRenderer');
      expect(initIdx, greaterThan(0));
      expect(createIdx, greaterThan(initIdx));
    });
  });
}
