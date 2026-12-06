/// Tolerant JSON readers shared by the parsers.
///
/// The Host validates everything it receives but the client must never crash
/// on a newer Host that adds fields or event types, so every reader returns
/// `null` instead of throwing on a shape it does not expect.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

typedef JsonMap = Map<String, Object?>;

JsonMap? asMap(Object? value) {
  if (value is Map<String, Object?>) return value;
  if (value is Map) {
    return value.map((key, v) => MapEntry(key.toString(), v));
  }
  return null;
}

JsonMap asMapOrEmpty(Object? value) => asMap(value) ?? const {};

List<Object?>? asList(Object? value) {
  if (value is List<Object?>) return value;
  if (value is List) return value.cast<Object?>();
  return null;
}

List<Object?> asListOrEmpty(Object? value) => asList(value) ?? const [];

String? asString(Object? value) => value is String ? value : null;

bool? asBool(Object? value) => value is bool ? value : null;

int? asInt(Object? value) {
  if (value is int) return value;
  if (value is double && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt();
  }
  return null;
}

num? asNum(Object? value) => value is num ? value : null;

/// Milliseconds since the epoch to a local [DateTime]; `null` when absent.
DateTime? asEpochMs(Object? value) {
  final ms = asInt(value);
  return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
}

/// Reads a list of strings, dropping non-string members.
List<String> asStringList(Object? value) => asListOrEmpty(value).whereType<String>().toList(growable: false);

/// Decodes JSON text; `null` when the text is not JSON.
Object? tryDecodeJson(String text) {
  try {
    return jsonDecode(text);
  } on FormatException {
    return null;
  }
}

final Random _random = Random.secure();

const _hexDigits = <int>[
  0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
  0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66,
];

/// RFC 4122 version-4 UUID, used for rpc ids, stream ids and request ids.
String uuidV4() {
  final w0 = _random.nextInt(0x100000000);
  final w1 = (_random.nextInt(0x100000000) & 0xffff0fff) | 0x00004000;
  final w2 = (_random.nextInt(0x100000000) & 0x3fffffff) | 0x80000000;
  final w3 = _random.nextInt(0x100000000);
  final out = Uint8List(36);
  out[0] = _hexDigits[(w0 >>> 28) & 0xf];
  out[1] = _hexDigits[(w0 >>> 24) & 0xf];
  out[2] = _hexDigits[(w0 >>> 20) & 0xf];
  out[3] = _hexDigits[(w0 >>> 16) & 0xf];
  out[4] = _hexDigits[(w0 >>> 12) & 0xf];
  out[5] = _hexDigits[(w0 >>> 8) & 0xf];
  out[6] = _hexDigits[(w0 >>> 4) & 0xf];
  out[7] = _hexDigits[w0 & 0xf];
  out[8] = 0x2d;
  out[9] = _hexDigits[(w1 >>> 28) & 0xf];
  out[10] = _hexDigits[(w1 >>> 24) & 0xf];
  out[11] = _hexDigits[(w1 >>> 20) & 0xf];
  out[12] = _hexDigits[(w1 >>> 16) & 0xf];
  out[13] = 0x2d;
  out[14] = _hexDigits[(w1 >>> 12) & 0xf];
  out[15] = _hexDigits[(w1 >>> 8) & 0xf];
  out[16] = _hexDigits[(w1 >>> 4) & 0xf];
  out[17] = _hexDigits[w1 & 0xf];
  out[18] = 0x2d;
  out[19] = _hexDigits[(w2 >>> 28) & 0xf];
  out[20] = _hexDigits[(w2 >>> 24) & 0xf];
  out[21] = _hexDigits[(w2 >>> 20) & 0xf];
  out[22] = _hexDigits[(w2 >>> 16) & 0xf];
  out[23] = 0x2d;
  out[24] = _hexDigits[(w2 >>> 12) & 0xf];
  out[25] = _hexDigits[(w2 >>> 8) & 0xf];
  out[26] = _hexDigits[(w2 >>> 4) & 0xf];
  out[27] = _hexDigits[w2 & 0xf];
  out[28] = _hexDigits[(w3 >>> 28) & 0xf];
  out[29] = _hexDigits[(w3 >>> 24) & 0xf];
  out[30] = _hexDigits[(w3 >>> 20) & 0xf];
  out[31] = _hexDigits[(w3 >>> 16) & 0xf];
  out[32] = _hexDigits[(w3 >>> 12) & 0xf];
  out[33] = _hexDigits[(w3 >>> 8) & 0xf];
  out[34] = _hexDigits[(w3 >>> 4) & 0xf];
  out[35] = _hexDigits[w3 & 0xf];
  return String.fromCharCodes(out);
}
