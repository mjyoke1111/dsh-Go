import 'dart:math';

import 'dart:typed_data';

final _secureRandom = Random.secure();

/// Fills [length] bytes of [target] starting at [offset] with cryptographically
/// secure random bytes, drawing 4 bytes per [Random.secure] call instead of
/// one byte at a time.
void fillRandomBytes(Uint8List target, [int offset = 0, int? length]) {
  final count = length ?? (target.length - offset);
  if (offset < 0 || count < 0 || offset + count > target.length) {
    throw RangeError.range(count, 0, target.length - offset, 'length');
  }

  var i = offset;
  final end = offset + count;
  final fullEnd = end - 3;
  while (i < fullEnd) {
    final word = _secureRandom.nextInt(0x100000000);
    target[i] = word & 0xff;
    target[i + 1] = (word >>> 8) & 0xff;
    target[i + 2] = (word >>> 16) & 0xff;
    target[i + 3] = (word >>> 24) & 0xff;
    i += 4;
  }
  if (i < end) {
    var word = _secureRandom.nextInt(0x100000000);
    while (i < end) {
      target[i++] = word & 0xff;
      word >>>= 8;
    }
  }
}

Uint8List randomBytes(int length) {
  final bytes = Uint8List(length);
  fillRandomBytes(bytes, 0, length);
  return bytes;
}

extension ListX<T> on List<T> {
  bool equals(List<T> other) {
    if (other.length != length) return false;
    for (int i = 0; i < length; i++) {
      if (this[i] != other[i]) return false;
    }
    return true;
  }
}

/// Compares [a] and [b] for equality without leaking timing information
/// about the contents of either list.
///
/// Every byte is XORed and accumulated with a bitwise OR; there is a single
/// comparison at the end and no data-dependent branch or early return based
/// on byte contents, unlike [ListX.equals]. Intended for comparing secret
/// values such as MACs, where an early-exit comparison lets an attacker
/// learn how many leading bytes of their guess were correct from response
/// timing.
bool constantTimeEquals(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
