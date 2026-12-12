// Widget smoke tests: the whole app with a fake node. Decisions D-15
// (English and Turkish) and D-17 (one adaptive Flutter UI for phones and
// desktops).
import 'dart:io';

import 'package:duo/src/app/app.dart';
import 'package:duo/src/app/duo_controller.dart';
import 'package:duo/src/app/settings.dart';
import 'package:duo/src/core/history/chat_entry.dart';
import 'package:duo/src/core/node/peer.dart';
import 'package:duo/src/core/protocol/messages.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';
import '../support/test_nodes.dart';

late Directory temp;
late FakeNode node;
late FakePlatformServices platform;
late AppSettings settings;

const Size phone = Size(400, 800);
const Size desktop = Size(1200, 800);

/// Pumps enough frames for dialogs, routes and snack bars to finish
/// animating. `pumpAndSettle` cannot be used: the search indicator spins
/// forever.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<DuoController> pumpApp(WidgetTester tester, {Size size = desktop}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final controller = DuoController(node: node, settings: settings);
  addTearDown(controller.dispose);
  await tester.pumpWidget(DuoApp(controller: controller, settings: settings, platform: platform, deviceId: node.id));
  await settle(tester);
  return controller;
}

ChatEntry _received(String id, {EntryKind kind = EntryKind.text, String? text, String? fileName, String? path}) =>
    ChatEntry(
      id: id.padRight(32, '0'),
      peerId: 'bbbbbbbbbbbbbbbb',
      outgoing: false,
      kind: kind,
      timestamp: DateTime(2026, 12, 12, 9),
      status: EntryStatus.received,
      text: text,
      fileName: fileName,
      fileSize: fileName == null ? null : 2048,
      path: path,
    );

void main() {
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('duo_ui_');
    node = FakeNode();
    platform = FakePlatformServices(temp);
    settings = await AppSettings.load(File('${temp.path}/settings.json'), defaultDeviceName: 'Test PC');
    await settings.setLanguageCode('en');
  });

  tearDown(() => deleteTempDirectory(temp));

  testWidgets('starts with the search screen when no device is around', (tester) async {
    await pumpApp(tester);
    expect(find.text('Looking for devices…'), findsOneWidget);
    expect(find.text('Choose a device to start.'), findsOneWidget);
  });

  testWidgets('D-15: the whole interface switches to Turkish', (tester) async {
    // Real file I/O never completes inside the test's fake clock.
    await tester.runAsync(() => settings.setLanguageCode('tr'));
    node.peerList.add(nearbyPeer());
    await pumpApp(tester);
    expect(find.text('Yakındakiler'), findsOneWidget);
    expect(find.text('Eşleş'), findsOneWidget);
    expect(find.text('Adresle bağlan'), findsOneWidget);
  });

  testWidgets('D-15: the language can be changed in settings', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const Key('open-settings')));
    await settle(tester);
    await tester.tap(find.text('English'));
    await settle(tester);
    await tester.tap(find.text('Türkçe').last);
    await settle(tester);
    expect(find.text('Ayarlar'), findsOneWidget);
    expect(settings.languageCode, 'tr');
  });

  testWidgets('tapping a nearby device starts pairing; a failure is reported', (tester) async {
    node.peerList.add(nearbyPeer());
    node.failPair = true;
    await pumpApp(tester);
    await tester.tap(find.text('Pair'));
    await settle(tester);
    expect(node.pairCalls, ['cccccccccccccccc']);
    expect(find.text('Could not reach Laptop.'), findsOneWidget);
  });

  testWidgets('D-07: the pairing dialog shows the code and confirms', (tester) async {
    await pumpApp(tester);
    final answers = <bool>[];
    final request = PairingRequest(
      peerId: 'bbbbbbbbbbbbbbbb',
      peerName: 'Pixel',
      platform: 'android',
      code: '042917',
      incoming: true,
      respond: answers.add,
    );
    node.emitPairing(request);
    await settle(tester);
    expect(find.text('042 917'), findsOneWidget);
    expect(find.text('Pixel wants to pair with this device.'), findsOneWidget);

    await tester.tap(find.text('Codes match'));
    await tester.pump();
    expect(answers, [true]);
    expect(find.text('Waiting for Pixel to confirm…'), findsOneWidget);

    request.status = PairingStatus.succeeded;
    node.peerList.add(pairedPeer());
    node.emitPairing(request);
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Paired with Pixel.'), findsOneWidget);
  });

  testWidgets('canceling the pairing dialog closes only the dialog', (tester) async {
    await pumpApp(tester, size: phone);
    late PairingRequest request;
    request = PairingRequest(
      peerId: 'bbbbbbbbbbbbbbbb',
      peerName: 'Pixel',
      platform: 'android',
      code: '123456',
      incoming: false,
      respond: (accepted) {
        // The node reports the end right away, as it does after a decline.
        request.status = PairingStatus.failed;
        node.emitPairing(request);
      },
    );
    node.emitPairing(request);
    await settle(tester);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(find.byType(AlertDialog), findsNothing);
    // The home screen is still there (no second pop).
    expect(find.text('Looking for devices…'), findsOneWidget);
  });

  testWidgets('D-17: on a phone, a conversation opens as its own page and Back returns', (tester) async {
    node.peerList.add(pairedPeer());
    await pumpApp(tester, size: phone);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    expect(find.byKey(const Key('composer-field')), findsOneWidget);
    expect(find.byKey(const Key('device-list')), findsNothing);
    await tester.tap(find.byTooltip('Back'));
    await settle(tester);
    expect(find.byKey(const Key('device-list')), findsOneWidget);
  });

  testWidgets('D-20: tablets, phones and computers get their own icons', (tester) async {
    node.peerList
      ..add(pairedPeer(id: 'aaaaaaaaaaaaaaaa', name: 'Pad', form: 'tablet'))
      ..add(pairedPeer(name: 'Old phone')) // sent no form: guessed from Android
      ..add(nearbyPeer());
    await pumpApp(tester);
    Finder iconOf(String id, IconData icon) =>
        find.descendant(of: find.byKey(Key('peer-$id')), matching: find.byIcon(icon));
    expect(iconOf('aaaaaaaaaaaaaaaa', Icons.tablet_android), findsOneWidget);
    expect(iconOf('bbbbbbbbbbbbbbbb', Icons.smartphone), findsOneWidget);
    expect(find.byIcon(Icons.laptop), findsOneWidget);
  });

  testWidgets('D-17: on a desktop, list and conversation are side by side; Enter sends', (tester) async {
    node.peerList.add(pairedPeer());
    await pumpApp(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    expect(find.byKey(const Key('device-list')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('composer-field')), 'Merhaba');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send')));
    await settle(tester);
    expect(node.sentTexts, [('bbbbbbbbbbbbbbbb', 'Merhaba')]);
    expect(find.text('Waiting to send'), findsOneWidget);

    // Blank lines left by the keyboard are not sent; indentation is kept.
    await tester.enterText(find.byKey(const Key('composer-field')), '\n  code();\n  done(); \n\n');
    await tester.pump();
    await tester.tap(find.byKey(const Key('send')));
    await settle(tester);
    expect(node.sentTexts.last, ('bbbbbbbbbbbbbbbb', '  code();\n  done();'));

    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      await tester.enterText(find.byKey(const Key('composer-field')), 'second');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester);
      expect(node.sentTexts.last, ('bbbbbbbbbbbbbbbb', 'second'));
    }
  });

  testWidgets('the clipboard button sends the copied text', (tester) async {
    node.peerList.add(pairedPeer());
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') {
        return {'text': 'kopyalanan metin'};
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await pumpApp(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    await tester.tap(find.byKey(const Key('send-clipboard')));
    await settle(tester);
    expect(node.sentTexts, [('bbbbbbbbbbbbbbbb', 'kopyalanan metin')]);
  });

  testWidgets('text over the limit is not sent and the person is told why', (tester) async {
    node.peerList.add(pairedPeer());
    await pumpApp(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('composer-field')), 'x' * (maxTextBytes + 1));
    await tester.pump();
    await tester.tap(find.byKey(const Key('send')));
    await settle(tester);
    expect(node.sentTexts, isEmpty);
    expect(find.textContaining('too long for a message'), findsOneWidget);
  });

  testWidgets('received text can be copied; received files can be opened', (tester) async {
    node.peerList.add(pairedPeer());
    node.conversations['bbbbbbbbbbbbbbbb'] = [
      _received('1', text: 'parola: 1234'),
      _received('2', kind: EntryKind.file, fileName: 'rapor.pdf', path: '/tmp/rapor.pdf'),
    ];
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await pumpApp(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);

    await tester.tap(find.byKey(Key('copy-${'1'.padRight(32, '0')}')));
    await settle(tester);
    expect(copied, 'parola: 1234');

    expect(find.text('rapor.pdf'), findsOneWidget);
    await tester.tap(find.byKey(Key('open-${'2'.padRight(32, '0')}')));
    await settle(tester);
    expect(platform.opened, ['/tmp/rapor.pdf']);
  });

  testWidgets('D-21: a file waiting for approval can be accepted or declined', (tester) async {
    node.peerList.add(pairedPeer());
    ChatEntry waiting(String id) => ChatEntry(
      id: id.padRight(32, '0'),
      peerId: 'bbbbbbbbbbbbbbbb',
      outgoing: false,
      kind: EntryKind.file,
      timestamp: DateTime(2026, 12, 12, 9),
      status: EntryStatus.waiting,
      fileName: 'video$id.mp4',
      fileSize: 2048,
    );
    node.conversations['bbbbbbbbbbbbbbbb'] = [waiting('1'), waiting('2')];
    await pumpApp(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    expect(find.text('Receive this file?'), findsNWidgets(2));
    await tester.tap(find.byKey(Key('accept-${'1'.padRight(32, '0')}')));
    await tester.tap(find.byKey(Key('decline-${'2'.padRight(32, '0')}')));
    await settle(tester);
    expect(node.accepted, ['1'.padRight(32, '0')]);
    expect(node.declined, ['2'.padRight(32, '0')]);
  });

  testWidgets('D-21: receiving without asking is on by default and can be turned off', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const Key('open-settings')));
    await settle(tester);
    final toggle = find.byKey(const Key('accept-files'));
    await tester.scrollUntilVisible(toggle, 100, scrollable: find.byType(Scrollable).first);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await tester.tap(toggle);
    await settle(tester);
    expect(settings.acceptFiles, isFalse);
  });

  testWidgets('new messages in another conversation show an unread badge', (tester) async {
    node.peerList.add(pairedPeer());
    await pumpApp(tester);
    node.receive(_received('3', text: 'hi'));
    await settle(tester);
    expect(find.text('1'), findsOneWidget);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    expect(find.text('1'), findsNothing);
  });

  testWidgets('an offline device shows that messages wait', (tester) async {
    node.peerList.add(pairedPeer(link: PeerLink.offline));
    await pumpApp(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    expect(find.byKey(const Key('offline-banner')), findsOneWidget);
  });

  testWidgets('connect by address validates the input', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const Key('connect-by-address')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('connect-address')), '999.1.1.1');
    await tester.tap(find.text('Connect'));
    await settle(tester);
    expect(find.text('Enter an IP address such as 192.168.1.20.'), findsOneWidget);
    expect(node.connectCalls, isEmpty);

    await tester.enterText(find.byKey(const Key('connect-address')), '192.168.1.30');
    await tester.tap(find.text('Connect'));
    await settle(tester);
    expect(node.connectCalls.single.$1.address, '192.168.1.30');
    expect(node.connectCalls.single.$2, 47411);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('unpairing asks first, then forgets the device', (tester) async {
    node.peerList.add(pairedPeer());
    await pumpApp(tester);
    await tester.tap(find.text('Pixel'));
    await settle(tester);
    await tester.tap(find.byKey(const Key('device-menu')));
    await settle(tester);
    await tester.tap(find.text('Unpair'));
    await settle(tester);
    expect(find.text('Unpair Pixel?'), findsOneWidget);
    await tester.tap(find.text('Unpair').last);
    await settle(tester);
    expect(node.forgotten, ['bbbbbbbbbbbbbbbb']);
  });

  testWidgets('About names duka.tr and links to the website, support, privacy policy and source', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const Key('open-settings')));
    await settle(tester);
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(find.byKey(const Key('privacy-policy')), 100, scrollable: scrollable);
    expect(find.textContaining('Made by duka.tr'), findsOneWidget);
    expect(find.text('support@duka.tr'), findsOneWidget);
    for (final key in ['website', 'support', 'privacy-policy']) {
      await tester.tap(find.byKey(Key(key)));
      await settle(tester);
    }
    expect(platform.webPages.map((u) => u.toString()), [
      'https://duka.tr/duo/',
      'mailto:support@duka.tr',
      'https://duka.tr/duo/privacy/',
    ]);
  });

  testWidgets('the device name can be changed and empty names are refused', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const Key('open-settings')));
    await settle(tester);
    expect(find.text('Test PC'), findsOneWidget);
    await tester.tap(find.byKey(const Key('device-name')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('device-name-field')), '   ');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(find.text('Enter a name.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('device-name-field')), 'Ofis PC');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(settings.deviceName, 'Ofis PC');
    expect(find.text('Ofis PC'), findsOneWidget);
  });
}
