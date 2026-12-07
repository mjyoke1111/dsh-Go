// SPDX-FileCopyrightText: 2026 DeepSeek
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

/// Binary Remote results over HTTP (`workspaceFiles/readBytes`,
/// `officeToPdf/render`).
///
/// The Host's Connection (`@deepseek-ai/dsh-client-connection`,
/// `fullResponse`) answers a result carrying byte attachments as
/// `multipart/form-data`: a `metadata` field holding the usual
/// `server-response` envelope, with `null` placeholders where bytes go, plus
/// an `attachments` table `[{path, codec: 'bytes', part}]`; each `part` names
/// one more field with the raw bytes. [decodeBinaryResponse] puts the bytes
/// back as [Uint8List]s, the way the official client's `parseBinaryResponse`
/// (`@deepseek-ai/dsh-client-connection`) does.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'errors.dart';
import 'json.dart';

final _partNamePattern = RegExp(r'''(?:^|;\s*)name="([^"]*)"''', caseSensitive: false);

/// One `multipart/form-data` body split into its fields (name → bytes).
Map<String, Uint8List> parseFormData(Uint8List body, String boundary) {
  final delimiter = ascii.encode('--$boundary');
  final nextDelimiter = Uint8List(2 + delimiter.length)
    ..[0] = 13
    ..[1] = 10
    ..setRange(2, 2 + delimiter.length, delimiter);
  final fields = <String, Uint8List>{};
  var at = _indexOf(body, delimiter, 0);
  if (at < 0) throw const DshProtocolException('multipart body without its boundary');
  while (true) {
    var start = at + delimiter.length;
    // `--boundary--` closes the body.
    if (start + 1 < body.length && body[start] == 0x2d && body[start + 1] == 0x2d) break;
    start = _skipLineBreak(body, start);
    final headerEnd = _indexOf(body, const [13, 10, 13, 10], start);
    if (headerEnd < 0) throw const DshProtocolException('multipart part without headers');
    final headers = utf8.decode(Uint8List.sublistView(body, start, headerEnd), allowMalformed: true);
    final contentStart = headerEnd + 4;
    final next = _indexOf(body, nextDelimiter, contentStart);
    if (next < 0) throw const DshProtocolException('multipart part without an end');
    final name = _partNamePattern.firstMatch(headers)?.group(1);
    if (name == null) throw const DshProtocolException('multipart part without a name');
    if (fields.containsKey(name)) throw DshProtocolException('multipart field $name appears twice');
    fields[name] = Uint8List.sublistView(body, contentStart, next);
    at = next + 2;
  }
  return fields;
}

/// The `server-response` envelope of a binary result, its byte placeholders
/// filled in. Throws [DshProtocolException] for anything malformed.
Map<String, Object?> decodeBinaryResponse(Uint8List body, String boundary) {
  final fields = parseFormData(body, boundary);
  final metadata = fields.remove('metadata');
  if (metadata == null) throw const DshProtocolException('binary response without metadata');
  final envelope = asMap(tryDecodeJson(utf8.decode(metadata, allowMalformed: true)));
  final result = asMap(envelope?['result']);
  final attachments = envelope?['attachments'];
  if (envelope == null || result == null || result['ok'] != true || attachments is! List || attachments.isEmpty) {
    throw const DshProtocolException('invalid binary response envelope');
  }
  final root = <String, Object?>{'value': result['value']};
  for (final attachment in attachments) {
    final map = asMap(attachment);
    final part = map?['part'];
    final path = map?['path'];
    if (map == null || map['codec'] != 'bytes' || part is! String || path is! List) {
      throw const DshProtocolException('invalid binary response attachment');
    }
    final bytes = fields.remove(part);
    if (bytes == null) throw DshProtocolException('binary response is missing part $part');
    Object? parent = root;
    Object key = 'value';
    for (final Object? segment in path) {
      final value = _child(parent, key);
      final present =
          (value is List && segment is int && segment >= 0 && segment < value.length) ||
          (value is Map && segment is String && value.containsKey(segment));
      if (!present) throw const DshProtocolException('invalid binary response path');
      parent = value;
      key = segment as Object;
    }
    if (_child(parent, key) != null) throw const DshProtocolException('binary response placeholder is not null');
    switch (parent) {
      case final List<Object?> list:
        list[key as int] = bytes;
      case final Map<Object?, Object?> object:
        object[key] = bytes;
    }
  }
  if (fields.isNotEmpty) throw const DshProtocolException('binary response has unclaimed parts');
  return {
    ...envelope,
    'result': {...result, 'value': root['value']},
  };
}

Object? _child(Object? parent, Object key) => switch (parent) {
  final List<Object?> list when key is int => list[key],
  final Map<Object?, Object?> map => map[key],
  _ => null,
};

int _skipLineBreak(Uint8List body, int at) {
  if (at + 1 < body.length && body[at] == 13 && body[at + 1] == 10) return at + 2;
  if (at < body.length && body[at] == 10) return at + 1;
  return at;
}

int _indexOf(Uint8List haystack, List<int> needle, int from) {
  final needleLength = needle.length;
  if (needleLength == 0) return from;
  final last = haystack.length - needleLength;
  if (from > last) return -1;
  final first = needle[0];
  final lastIndex = needleLength - 1;
  final lastByte = needle[lastIndex];
  var i = from;
  while (i <= last) {
    i = haystack.indexOf(first, i);
    if (i < 0 || i > last) return -1;
    if (haystack[i + lastIndex] == lastByte) {
      var matched = true;
      for (var j = 1; j < lastIndex; j++) {
        if (haystack[i + j] != needle[j]) {
          matched = false;
          break;
        }
      }
      if (matched) return i;
    }
    i++;
  }
  return -1;
}
