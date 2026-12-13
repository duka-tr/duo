// Renders the screenshots used in the README, on the website and in store
// listings: the real widgets with sample conversations, in English and
// Turkish, light and dark.
//
//   flutter test --update-goldens tools/screenshots
//
// The images are written to docs/images/screenshots/, and the GitHub social
// preview (uploaded by hand in the repository settings) to
// docs/images/social-preview.png. This is a tool, not a
// test: `flutter test` alone only runs test/, and the comparison without
// --update-goldens differs between systems because of font rendering.
import 'dart:io';

import 'package:duo/src/app/app.dart';
import 'package:duo/src/app/duo_controller.dart';
import 'package:duo/src/app/settings.dart';
import 'package:duo/src/core/history/chat_entry.dart';
import 'package:duo/src/core/node/peer.dart';
import 'package:duo/src/ui/logo.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../test/support/fakes.dart';
import '../../test/support/test_nodes.dart';

const _output = '../../docs/images/screenshots';

/// Sample texts, per language.
const Map<String, Map<String, String>> _texts = {
  'en': {
    'phone': 'Pixel 8',
    'tablet': 'Galaxy Tab',
    'pc': 'Office PC',
    'nearby': 'Living room laptop',
    'ask': 'Can you send me the slides for tomorrow?',
    'slides': 'Q4 review.pdf',
    'here': 'Here you go, the notes are on the last page.',
    'photo': 'IMG_2041.jpg',
    'link': 'https://duka.tr/duo/',
    'thanks': 'Thanks! Sending the video from the weekend too.',
    'video': 'weekend.mp4',
  },
  'tr': {
    'phone': 'Pixel 8',
    'tablet': 'Galaxy Tab',
    'pc': 'Ofis PC',
    'nearby': 'Salondaki dizüstü',
    'ask': 'Yarınki sunumu atabilir misin?',
    'slides': '4. çeyrek raporu.pdf',
    'here': 'Buyur, notlar son sayfada.',
    'photo': 'IMG_2041.jpg',
    'link': 'https://duka.tr/duo/',
    'thanks': 'Teşekkürler! Hafta sonu videosunu da gönderiyorum.',
    'video': 'hafta-sonu.mp4',
  },
};

const _phoneId = 'bbbbbbbbbbbbbbbb';
const _tabletId = 'cccccccccccccccc';
const _pcId = 'dddddddddddddddd';
const _nearbyId = 'eeeeeeeeeeeeeeee';

late Directory _temp;

Future<void> _loadFonts() async {
  final root = Platform.environment['FLUTTER_ROOT'] ?? '';
  final fonts = '$root/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final file in files) {
      final bytes = File('$fonts/$file').readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(Uint8List.fromList(bytes))));
    }
    await loader.load();
  }

  await load('Roboto', ['roboto-regular.ttf', 'roboto-medium.ttf', 'roboto-bold.ttf', 'roboto-light.ttf']);
  await load('MaterialIcons', ['materialicons-regular.otf']);
}

/// The conversation as seen from the computer: [incoming] entries came from
/// the phone.
List<ChatEntry> _conversation(String lang, String peerId, {required bool fromComputer}) {
  final t = _texts[lang]!;
  final today = DateTime.now();
  DateTime at(int hour, int minute) => DateTime(today.year, today.month, today.day, hour, minute);
  var n = 0;
  ChatEntry entry({
    required bool byComputer,
    required DateTime time,
    String? text,
    String? file,
    int? size,
    EntryStatus? status,
  }) {
    final outgoing = byComputer == fromComputer;
    return ChatEntry(
      id: '${++n}'.padRight(32, '0'),
      peerId: peerId,
      outgoing: outgoing,
      kind: file == null ? EntryKind.text : EntryKind.file,
      timestamp: time,
      status: status ?? (outgoing ? EntryStatus.delivered : EntryStatus.received),
      text: text,
      fileName: file,
      fileSize: size,
      path: file == null ? null : '/files/$file',
    );
  }

  return [
    entry(byComputer: false, time: at(9, 12), text: t['ask']),
    entry(byComputer: true, time: at(9, 13), file: t['slides'], size: 2457600),
    entry(byComputer: true, time: at(9, 13), text: t['here']),
    entry(byComputer: false, time: at(9, 15), file: t['photo'], size: 3250586),
    entry(byComputer: true, time: at(9, 16), text: t['link']),
    entry(byComputer: false, time: at(9, 18), text: t['thanks']),
    entry(byComputer: false, time: at(9, 18), file: t['video'], size: 190840832, status: EntryStatus.transferring),
  ];
}

Future<(FakeNode, DuoController)> _show(
  WidgetTester tester, {
  required String lang,
  required ThemeMode theme,
  required Size size,
  required double pixelRatio,
  required bool onComputer,
  String? open,
}) async {
  final t = _texts[lang]!;
  final node = FakeNode();
  if (onComputer) {
    node.peerList
      ..add(
        PeerInfo(
          id: _phoneId,
          name: t['phone']!,
          platform: 'android',
          form: 'phone',
          paired: true,
          nearby: true,
          link: PeerLink.online,
        ),
      )
      ..add(
        PeerInfo(
          id: _tabletId,
          name: t['tablet']!,
          platform: 'android',
          form: 'tablet',
          paired: true,
          nearby: false,
          link: PeerLink.offline,
        ),
      )
      ..add(
        PeerInfo(
          id: _nearbyId,
          name: t['nearby']!,
          platform: 'windows',
          form: 'computer',
          paired: false,
          nearby: true,
          link: PeerLink.offline,
        ),
      );
    node.conversations[_phoneId] = _conversation(lang, _phoneId, fromComputer: true);
  } else {
    node.peerList
      ..add(
        PeerInfo(
          id: _pcId,
          name: t['pc']!,
          platform: 'windows',
          form: 'computer',
          paired: true,
          nearby: true,
          link: PeerLink.online,
        ),
      )
      ..add(
        PeerInfo(
          id: _tabletId,
          name: t['tablet']!,
          platform: 'android',
          form: 'tablet',
          paired: true,
          nearby: false,
          link: PeerLink.offline,
        ),
      )
      ..add(
        PeerInfo(
          id: _nearbyId,
          name: t['nearby']!,
          platform: 'windows',
          form: 'computer',
          paired: false,
          nearby: true,
          link: PeerLink.offline,
        ),
      );
    node.conversations[_pcId] = _conversation(lang, _pcId, fromComputer: false);
  }
  final video = '7'.padRight(32, '0');
  node.progress[video] = const TransferProgress(122159104, 190840832);

  final settings = await tester.runAsync(
    () => AppSettings.load(File('${_temp.path}/settings-$lang.json'), defaultDeviceName: 'Duo'),
  );
  await tester.runAsync(() async {
    await settings!.setLanguageCode(lang);
    await settings.setThemeMode(theme);
  });

  tester.view.physicalSize = size * pixelRatio;
  tester.view.devicePixelRatio = pixelRatio;
  addTearDown(tester.view.reset);
  final controller = DuoController(node: node, settings: settings!);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    DuoApp(controller: controller, settings: settings, platform: FakePlatformServices(_temp), deviceId: node.id),
  );
  if (open != null) {
    await controller.select(open);
  }
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return (node, controller);
}

Future<void> _save(WidgetTester tester, String name) =>
    expectLater(find.byType(DuoApp), matchesGoldenFile('$_output/$name.png'));

void main() {
  setUpAll(() async {
    await _loadFonts();
    _temp = await Directory.systemTemp.createTemp('duo_shots_');
  });
  tearDownAll(() => deleteTempDirectory(_temp));

  const desktop = Size(1100, 700);
  const phone = Size(412, 892);

  for (final lang in _texts.keys) {
    for (final theme in [ThemeMode.dark, ThemeMode.light]) {
      testWidgets('desktop $lang ${theme.name}', (tester) async {
        await _show(tester, lang: lang, theme: theme, size: desktop, pixelRatio: 1.5, onComputer: true, open: _phoneId);
        await _save(tester, 'desktop-${theme.name}-$lang');
      });
    }

    testWidgets('phone list $lang', (tester) async {
      final (node, _) = await _show(
        tester,
        lang: lang,
        theme: ThemeMode.dark,
        size: phone,
        pixelRatio: 2.625,
        onComputer: false,
      );
      // Two new messages from the computer show as unread.
      final t = _texts[lang]!;
      for (final text in [t['here']!, t['link']!]) {
        node.receive(
          ChatEntry(
            id: text.hashCode.toRadixString(16).padRight(32, '0'),
            peerId: _pcId,
            outgoing: false,
            kind: EntryKind.text,
            timestamp: DateTime.now(),
            status: EntryStatus.received,
            text: text,
          ),
        );
      }
      await tester.pump(const Duration(milliseconds: 300));
      await _save(tester, 'phone-devices-$lang');
    });

    testWidgets('phone chat $lang', (tester) async {
      await _show(
        tester,
        lang: lang,
        theme: ThemeMode.dark,
        size: phone,
        pixelRatio: 2.625,
        onComputer: false,
        open: _pcId,
      );
      await _save(tester, 'phone-chat-$lang');
    });

    testWidgets('phone pairing $lang', (tester) async {
      final (node, _) = await _show(
        tester,
        lang: lang,
        theme: ThemeMode.dark,
        size: phone,
        pixelRatio: 2.625,
        onComputer: false,
      );
      node.emitPairing(
        PairingRequest(
          peerId: _nearbyId,
          peerName: _texts[lang]!['nearby']!,
          platform: 'windows',
          code: '482915',
          incoming: false,
          respond: (_) {},
        ),
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await _save(tester, 'phone-pairing-$lang');
    });
  }

  // Runs last: it frames the dark desktop screenshot rendered above.
  testWidgets('social preview', (tester) async {
    tester.view.physicalSize = const Size(1280, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final shot = File('docs/images/screenshots/desktop-dark-en.png');
    final bytes = shot.existsSync() ? shot.readAsBytesSync() : null;
    final image = bytes == null ? null : MemoryImage(bytes);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF0B1F1D), Color(0xFF0F3D38)],
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(72, 0, 0, 0),
            child: Row(
              children: [
                const SizedBox(
                  width: 430,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      DuoLogo(size: 112),
                      SizedBox(height: 28),
                      Text(
                        'Duo',
                        style: TextStyle(
                          fontFamily: 'Roboto',
                          fontSize: 84,
                          fontWeight: FontWeight.w500,
                          color: Colors.white,
                        ),
                      ),
                      SizedBox(height: 8),
                      Text(
                        'A private chat between your own devices.',
                        style: TextStyle(fontFamily: 'Roboto', fontSize: 30, height: 1.25, color: Color(0xFFCCFBF1)),
                      ),
                      SizedBox(height: 20),
                      Text(
                        'Text, files and the clipboard over your local network. '
                        'End-to-end encrypted. No accounts, no cloud.',
                        style: TextStyle(fontFamily: 'Roboto', fontSize: 20, height: 1.4, color: Color(0xFF99C9C2)),
                      ),
                      SizedBox(height: 28),
                      Text(
                        'duka.tr',
                        style: TextStyle(
                          fontFamily: 'Roboto',
                          fontSize: 22,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF5EEAD4),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 48),
                if (image != null)
                  Expanded(
                    child: ClipRRect(
                      borderRadius: const BorderRadius.only(
                        topLeft: Radius.circular(18),
                        bottomLeft: Radius.circular(18),
                      ),
                      child: Image(image: image, fit: BoxFit.cover, alignment: Alignment.centerLeft, height: 500),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (image != null) {
      await tester.runAsync(() => precacheImage(image, tester.element(find.byType(Image))));
    }
    await tester.pump();
    await expectLater(find.byType(Directionality).first, matchesGoldenFile('../../docs/images/social-preview.png'));
  });
}
