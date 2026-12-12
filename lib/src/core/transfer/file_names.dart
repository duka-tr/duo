import 'dart:io';

import '../protocol/messages.dart';

const Set<String> _windowsReservedNames = {
  'con', 'prn', 'aux', 'nul', //
  'com1', 'com2', 'com3', 'com4', 'com5', 'com6', 'com7', 'com8', 'com9',
  'lpt1', 'lpt2', 'lpt3', 'lpt4', 'lpt5', 'lpt6', 'lpt7', 'lpt8', 'lpt9',
};

final RegExp _forbidden = RegExp(r'[<>:"/\\|?*\x00-\x1F\x7F]');

/// Turns a file name received from a peer into a safe name for this device.
///
/// A peer could send `../../.bashrc`, `C:\Windows\x`, `CON` or names with
/// control characters. Only the last path segment is kept, characters that
/// are invalid on any supported system are replaced, Windows device names
/// are prefixed, and leading or trailing dots and spaces are removed. The
/// result is never empty and never more than [maxFileNameLength] long.
String sanitizeFileName(String name) {
  var base = name.split(RegExp(r'[/\\]')).last;
  base = base.replaceAll(_forbidden, '_').trim();
  base = base.replaceAll(RegExp(r'^[. ]+|[. ]+$'), '');
  if (base.isEmpty) {
    base = 'file';
  }
  final stem = base.split('.').first.toLowerCase();
  if (_windowsReservedNames.contains(stem)) {
    base = '_$base';
  }
  if (base.length > maxFileNameLength) {
    final dot = base.lastIndexOf('.');
    final extension = dot > 0 && base.length - dot <= 16 ? base.substring(dot) : '';
    base = base.substring(0, maxFileNameLength - extension.length) + extension;
  }
  return base;
}

/// Creates and returns an empty file in [directory] named [name], or
/// `name (1).ext`, `name (2).ext`... when that already exists.
///
/// The file is created exclusively, so existing files are never overwritten
/// and two transfers with the same name at the same time get different files.
Future<File> createUniqueFile(Directory directory, String name) async {
  await directory.create(recursive: true);
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final extension = dot > 0 ? name.substring(dot) : '';
  for (var counter = 0; ; counter++) {
    final candidateName = counter == 0 ? name : '$stem ($counter)$extension';
    final candidate = File('${directory.path}${Platform.pathSeparator}$candidateName');
    if (await candidate.exists()) {
      continue;
    }
    try {
      await candidate.create(exclusive: true);
      return candidate;
    } on FileSystemException {
      if (counter > 10000) {
        rethrow;
      }
    }
  }
}
