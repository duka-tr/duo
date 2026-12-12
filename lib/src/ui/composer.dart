import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import '../app/app.dart';
import '../core/node/duo_node.dart';

/// The message field with buttons for files and the clipboard.
///
/// On desktop, Enter sends and Shift+Enter starts a new line; on phones the
/// keyboard's Enter key starts a new line and the send button sends.
class Composer extends StatefulWidget {
  const Composer({super.key, required this.peerId});

  final String peerId;

  @override
  State<Composer> createState() => _ComposerState();
}

class _ComposerState extends State<Composer> {
  final _text = TextEditingController();
  late final FocusNode _focus = FocusNode(onKeyEvent: _onKey);

  bool get _isDesktop => Platform.isWindows || Platform.isLinux || Platform.isMacOS;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_isDesktop || event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final enter = event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (enter && !HardwareKeyboard.instance.isShiftPressed) {
      unawaited(_sendTyped());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _sendTyped() async {
    // Blank lines around a typed message are leftovers of the keyboard (an
    // extra Enter). Indentation of the first line is kept; the clipboard is
    // sent exactly as copied.
    final text = _text.text.replaceFirst(RegExp(r'^(?:[ \t]*\n)+'), '').trimRight();
    if (text.isEmpty) {
      return;
    }
    if (await _sendText(text)) {
      _text.clear();
    }
    _focus.requestFocus();
  }

  Future<bool> _sendText(String text) async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    if (!DuoNode.fitsInMessage(text)) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.textTooLong)));
      return false;
    }
    await DuoScope.of(context).node.sendText(widget.peerId, text);
    return true;
  }

  Future<void> _sendClipboard() async {
    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) {
      messenger.showSnackBar(SnackBar(content: Text(l10n.clipboardEmpty)));
      return;
    }
    if (mounted) {
      await _sendText(text);
    }
  }

  Future<void> _sendFiles() async {
    final node = DuoScope.of(context).node;
    final files = await openFiles();
    for (final file in files) {
      await node.sendFile(widget.peerId, File(file.path));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final canSend = _text.text.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 6, 8, 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          IconButton(
            key: const Key('attach-file'),
            tooltip: l10n.attachFile,
            icon: const Icon(Icons.attach_file_rounded),
            onPressed: () => unawaited(_sendFiles()),
          ),
          IconButton(
            key: const Key('send-clipboard'),
            tooltip: l10n.sendClipboard,
            icon: const Icon(Icons.content_paste_go_rounded),
            onPressed: () => unawaited(_sendClipboard()),
          ),
          Expanded(
            child: TextField(
              key: const Key('composer-field'),
              controller: _text,
              focusNode: _focus,
              minLines: 1,
              maxLines: 6,
              keyboardType: TextInputType.multiline,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: l10n.composerHint,
                filled: true,
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton.filled(
            key: const Key('send'),
            tooltip: l10n.send,
            icon: const Icon(Icons.send_rounded),
            onPressed: canSend ? () => unawaited(_sendTyped()) : null,
          ),
        ],
      ),
    );
  }
}
