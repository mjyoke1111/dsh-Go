@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/message/msg_channel.dart';
import 'package:dartssh2/src/ssh_channel.dart';
import 'package:dartssh2/src/ssh_message.dart';
import 'package:dartssh2/src/ssh_packet.dart';
import 'package:dartssh2/src/utils/chunk_buffer.dart';
import 'package:dartssh2/src/utils/cipher_ext.dart';
import 'package:dartssh2/src/utils/list.dart';
import 'package:dartssh2/src/utils/openssh_chacha20_poly1305.dart';
import 'package:pointycastle/export.dart';
import 'package:test/test.dart';

Uint8List _hex(String value) => Uint8List.fromList(hex.decode(value));

Uint8List _pcGcmEncrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List plaintext,
  required Uint8List aad,
}) {
  final cipher = GCMBlockCipher(AESEngine())
    ..init(true, AEADParameters(KeyParameter(key), 128, nonce, aad));
  return cipher.process(plaintext);
}

Uint8List _pcGcmDecrypt({
  required Uint8List key,
  required Uint8List nonce,
  required Uint8List ciphertextAndTag,
  required Uint8List aad,
}) {
  final cipher = GCMBlockCipher(AESEngine())
    ..init(false, AEADParameters(KeyParameter(key), 128, nonce, aad));
  return cipher.process(ciphertextAndTag);
}

class _CountingChaChaCipher extends OpenSSHChaCha20Poly1305 {
  _CountingChaChaCipher(super.keyMaterial);

  int decryptLengthCalls = 0;

  @override
  int decryptPacketLength(Uint8List encryptedLength, int sequenceNumber) {
    decryptLengthCalls++;
    return super.decryptPacketLength(encryptedLength, sequenceNumber);
  }
}

class _CaptureSSHSocket implements SSHSocket {
  final _incoming = StreamController<Uint8List>();
  final _outgoing = StreamController<List<int>>(sync: true);
  final List<Uint8List> packets = [];
  bool _closed = false;

  _CaptureSSHSocket() {
    _outgoing.stream.listen((chunk) {
      packets.add(Uint8List.fromList(chunk));
    });
  }

  void addIncomingBytes(Uint8List bytes) {
    if (!_incoming.isClosed) {
      _incoming.add(bytes);
    }
  }

  @override
  Stream<Uint8List> get stream => _incoming.stream;

  @override
  StreamSink<List<int>> get sink => _outgoing.sink;

  @override
  Future<void> get done => _incoming.done;

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _incoming.close();
    await _outgoing.close();
  }

  @override
  void destroy() {
    unawaited(close());
  }

  @override
  Future<void> flush() async {}
}

void main() {
  final transportLibrary = reflectClass(SSHTransport).owner as LibraryMirror;
  final packetLibrary = reflectClass(SSHPacketSN).owner as LibraryMirror;
  Symbol privateSymbol(String name) =>
      MirrorSystem.getSymbol(name, transportLibrary);
  Symbol packetPrivateSymbol(String name) =>
      MirrorSystem.getSymbol(name, packetLibrary);

  void setPrivate(SSHTransport transport, String field, Object? value) {
    reflect(transport).setField(privateSymbol(field), value);
  }

  void setSequenceValue(SSHTransport transport, String field, int value) {
    final sequence =
        reflect(transport).getField(privateSymbol(field)).reflectee;
    reflect(sequence).setField(packetPrivateSymbol('_value'), value);
  }

  group('FastAesGcmCipher', () {
    test('matches official NIST SP 800-38D AES-128 & AES-256 test vectors', () {
      final vectors = <({
        String name,
        String key,
        String iv,
        String pt,
        String aad,
        String ct,
        String tag,
      })>[
        // Test Case 1: AES-128, empty plaintext, empty AAD
        (
          name: 'NIST Case 1 (AES-128, empty)',
          key: '00000000000000000000000000000000',
          iv: '000000000000000000000000',
          pt: '',
          aad: '',
          ct: '',
          tag: '58e2fccefa7e3061367f1d57a4e7455a',
        ),
        // Test Case 2: AES-128, 16-byte plaintext, empty AAD
        (
          name: 'NIST Case 2 (AES-128, 16B)',
          key: '00000000000000000000000000000000',
          iv: '000000000000000000000000',
          pt: '00000000000000000000000000000000',
          aad: '',
          ct: '0388dace60b6a392f328c2b971b2fe78',
          tag: 'ab6e47d42cec13bdf53a67b21257bddf',
        ),
        // Test Case 3: AES-128, 64-byte plaintext, empty AAD
        (
          name: 'NIST Case 3 (AES-128, 64B)',
          key: 'feffe9928665731c6d6a8f9467308308',
          iv: 'cafebabefacedbaddecaf888',
          pt: 'd9313225f88406e5a55909c5aff5269a'
              '86a7a9531534f7da2e4c303d8a318a72'
              '1c3c0c95956809532fcf0e2449a6b525'
              'b16aedf5aa0de657ba637b391aafd255',
          aad: '',
          ct: '42831ec2217774244b7221b784d0d49c'
              'e3aa212f2c02a4e035c17e2329aca12e'
              '21d514b25466931c7d8f6a5aac84aa05'
              '1ba30b396a0aac973d58e091473f5985',
          tag: '4d5c2af327cd64a62cf35abd2ba6fab4',
        ),
        // Test Case 4: AES-128, 60-byte plaintext (non-aligned), 20-byte AAD
        (
          name: 'NIST Case 4 (AES-128, 60B + 20B AAD)',
          key: 'feffe9928665731c6d6a8f9467308308',
          iv: 'cafebabefacedbaddecaf888',
          pt: 'd9313225f88406e5a55909c5aff5269a'
              '86a7a9531534f7da2e4c303d8a318a72'
              '1c3c0c95956809532fcf0e2449a6b525'
              'b16aedf5aa0de657ba637b39',
          aad: 'feedfacedeadbeeffeedfacedeadbeefabaddad2',
          ct: '42831ec2217774244b7221b784d0d49c'
              'e3aa212f2c02a4e035c17e2329aca12e'
              '21d514b25466931c7d8f6a5aac84aa05'
              '1ba30b396a0aac973d58e091',
          tag: '5bc94fbc3221a5db94fae95ae7121a47',
        ),
        // Test Case 13: AES-256, empty plaintext, empty AAD
        (
          name: 'NIST Case 13 (AES-256, empty)',
          key: '00000000000000000000000000000000'
              '00000000000000000000000000000000',
          iv: '000000000000000000000000',
          pt: '',
          aad: '',
          ct: '',
          tag: '530f8afbc74536b9a963b4f1c4cb738b',
        ),
        // Test Case 14: AES-256, 16-byte plaintext, empty AAD
        (
          name: 'NIST Case 14 (AES-256, 16B)',
          key: '00000000000000000000000000000000'
              '00000000000000000000000000000000',
          iv: '000000000000000000000000',
          pt: '00000000000000000000000000000000',
          aad: '',
          ct: 'cea7403d4d606b6e074ec5d3baf39d18',
          tag: 'd0d1c8a799996bf0265b98b5d48ab919',
        ),
        // Test Case 15: AES-256, 64-byte plaintext, empty AAD
        (
          name: 'NIST Case 15 (AES-256, 64B)',
          key: 'feffe9928665731c6d6a8f9467308308'
              'feffe9928665731c6d6a8f9467308308',
          iv: 'cafebabefacedbaddecaf888',
          pt: 'd9313225f88406e5a55909c5aff5269a'
              '86a7a9531534f7da2e4c303d8a318a72'
              '1c3c0c95956809532fcf0e2449a6b525'
              'b16aedf5aa0de657ba637b391aafd255',
          aad: '',
          ct: '522dc1f099567d07f47f37a32a84427d'
              '643a8cdcbfe5c0c97598a2bd2555d1aa'
              '8cb08e48590dbb3da7b08b1056828838'
              'c5f61e6393ba7a0abcc9f662898015ad',
          tag: 'b094dac5d93471bdec1a502270e3cc6c',
        ),
        // Test Case 16: AES-256, 60-byte plaintext (non-aligned), 20-byte AAD
        (
          name: 'NIST Case 16 (AES-256, 60B + 20B AAD)',
          key: 'feffe9928665731c6d6a8f9467308308'
              'feffe9928665731c6d6a8f9467308308',
          iv: 'cafebabefacedbaddecaf888',
          pt: 'd9313225f88406e5a55909c5aff5269a'
              '86a7a9531534f7da2e4c303d8a318a72'
              '1c3c0c95956809532fcf0e2449a6b525'
              'b16aedf5aa0de657ba637b39',
          aad: 'feedfacedeadbeeffeedfacedeadbeefabaddad2',
          ct: '522dc1f099567d07f47f37a32a84427d'
              '643a8cdcbfe5c0c97598a2bd2555d1aa'
              '8cb08e48590dbb3da7b08b1056828838'
              'c5f61e6393ba7a0abcc9f662',
          tag: '76fc6ece0f4e1768cddf8853bb2d551b',
        ),
      ];

      for (final v in vectors) {
        final key = _hex(v.key);
        final iv = _hex(v.iv);
        final pt = _hex(v.pt);
        final aad = _hex(v.aad);
        final expected = _hex('${v.ct}${v.tag}');

        final cipher = FastAesGcmCipher(key);
        final encrypted = cipher.encrypt(nonce: iv, plaintext: pt, aad: aad);
        expect(encrypted, expected, reason: '${v.name} encrypt mismatch');

        final decrypted = cipher.decrypt(
          nonce: iv,
          ciphertextAndTag: encrypted,
          aad: aad,
        );
        expect(decrypted, pt, reason: '${v.name} decrypt mismatch');
      }
    });

    test('rejects tampered ciphertext, AAD, or tag with zero plaintext leak',
        () {
      final key = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
      final nonce = Uint8List.fromList(List<int>.generate(12, (i) => 0x20 + i));
      final aad = Uint8List.fromList([0, 0, 0, 48]);
      final plaintext = Uint8List.fromList(
        List<int>.generate(48, (i) => (i * 7 + 3) & 0xff),
      );
      final cipher = FastAesGcmCipher(key);
      final encrypted = cipher.encrypt(
        nonce: nonce,
        plaintext: plaintext,
        aad: aad,
      );

      // Tamper ciphertext byte, tag byte, and AAD byte.
      for (final mode in ['ciphertext', 'tag', 'aad']) {
        final ctCopy = Uint8List.fromList(encrypted);
        final aadCopy = Uint8List.fromList(aad);
        if (mode == 'ciphertext') {
          ctCopy[17] ^= 0x80;
        } else if (mode == 'tag') {
          ctCopy[ctCopy.length - 1] ^= 0x01;
        } else {
          aadCopy[3] ^= 0x01;
        }

        final sentinelOut = Uint8List(plaintext.length)..fillRange(0, 48, 0xA5);
        expect(
          () => cipher.decryptInto(
            nonce: nonce,
            input: ctCopy,
            output: sentinelOut,
            aad: aadCopy,
          ),
          throwsA(isA<InvalidCipherTextException>()),
          reason: '$mode tamper must throw',
        );
        // Output buffer must remain completely untouched (zero plaintext leak).
        expect(
          sentinelOut,
          everyElement(0xA5),
          reason: '$mode tamper leaked plaintext into output buffer',
        );
      }
    });

    test('supports safe in-place encryptInto and decryptInto with AAD prefix',
        () {
      final key = Uint8List.fromList(List<int>.generate(16, (i) => 0xf0 ^ i));
      final nonce = Uint8List.fromList(List<int>.generate(12, (i) => i * 9));
      final payload = Uint8List.fromList(
        List<int>.generate(137, (i) => (i * 13 + 5) & 0xff),
      );

      final packet = Uint8List(4 + payload.length + FastAesGcmCipher.tagSize);
      packet[0] = 0;
      packet[1] = 0;
      packet[2] = 0;
      packet[3] = payload.length;
      packet.setRange(4, 4 + payload.length, payload);

      final cipher = FastAesGcmCipher(key);
      final written = cipher.encryptInto(
        nonce: nonce,
        aad: packet,
        aadOffset: 0,
        aadLength: 4,
        input: packet,
        inputOffset: 4,
        inputLength: payload.length,
        output: packet,
        outputOffset: 4,
      );
      expect(written, payload.length + FastAesGcmCipher.tagSize);

      // Cross-check wire bytes against PointyCastle reference.
      final expected = _pcGcmEncrypt(
        key: key,
        nonce: nonce,
        plaintext: payload,
        aad: Uint8List.sublistView(packet, 0, 4),
      );
      expect(Uint8List.sublistView(packet, 4), expected);

      // Decrypt in-place back into packet[4..].
      final decryptedLen = cipher.decryptInto(
        nonce: nonce,
        aad: packet,
        aadOffset: 0,
        aadLength: 4,
        input: packet,
        inputOffset: 4,
        inputLength: payload.length + FastAesGcmCipher.tagSize,
        output: packet,
        outputOffset: 4,
      );
      expect(decryptedLen, payload.length);
      expect(Uint8List.sublistView(packet, 4, 4 + payload.length), payload);
    });

    test('cross-verifies 20 random payloads (0 B..64 KiB) against PointyCastle',
        () {
      final rng = Random(20260707);
      final sizes = <int>[
        0,
        1,
        3,
        15,
        16,
        17,
        31,
        32,
        63,
        64,
        127,
        255,
        513,
        1024,
        4095,
        4096,
        16384,
        32768,
        49151,
        65536,
      ];
      expect(sizes, hasLength(20));

      for (var i = 0; i < sizes.length; i++) {
        final keyLen = i.isEven ? 16 : 32;
        final key = Uint8List.fromList(
          List<int>.generate(keyLen, (_) => rng.nextInt(256)),
        );
        final nonceLen = i == 18 ? 16 : 12;
        final nonce = Uint8List.fromList(
          List<int>.generate(nonceLen, (_) => rng.nextInt(256)),
        );
        final aadLen = i % 5 == 0 ? 4 : rng.nextInt(40);
        final aad = Uint8List.fromList(
          List<int>.generate(aadLen, (_) => rng.nextInt(256)),
        );
        final plaintext = Uint8List.fromList(
          List<int>.generate(sizes[i], (_) => rng.nextInt(256)),
        );

        final fast = FastAesGcmCipher(key);

        // Direction 1: FastAesGcmCipher -> PointyCastle
        final fastCt = fast.encrypt(nonce: nonce, plaintext: plaintext, aad: aad);
        final pcPt = _pcGcmDecrypt(
          key: key,
          nonce: nonce,
          ciphertextAndTag: fastCt,
          aad: aad,
        );
        expect(pcPt, plaintext, reason: 'Fast->PC failed at size=${sizes[i]}');

        // Direction 2: PointyCastle -> FastAesGcmCipher
        final pcCt = _pcGcmEncrypt(
          key: key,
          nonce: nonce,
          plaintext: plaintext,
          aad: aad,
        );
        expect(fastCt, pcCt, reason: 'Ciphertext mismatch at size=${sizes[i]}');
        final fastPt = fast.decrypt(
          nonce: nonce,
          ciphertextAndTag: pcCt,
          aad: aad,
        );
        expect(
          fastPt,
          plaintext,
          reason: 'PC->Fast failed at size=${sizes[i]}',
        );
      }
    });

    test('benchmarks FastAesGcmCipher vs PointyCastle on 4 MiB (128 x 32 KiB)',
        () {
      const packetCount = 128;
      const packetSize = 32 * 1024;
      const totalBytes = packetCount * packetSize; // 4 MiB

      final key = Uint8List.fromList(List<int>.generate(16, (i) => i));
      final baseNonce = Uint8List.fromList(List<int>.generate(12, (i) => i + 1));
      final aad = Uint8List.fromList([0, 0, 0x80, 0]);
      final plaintext = Uint8List.fromList(
        List<int>.generate(packetSize, (i) => (i * 31 + 7) & 0xff),
      );

      final fast = FastAesGcmCipher(key);
      final pc = GCMBlockCipher(AESEngine());
      final fastOut = Uint8List(packetSize + FastAesGcmCipher.tagSize);
      final fastDec = Uint8List(packetSize);

      // Brief JIT warm-up.
      for (var i = 0; i < 4; i++) {
        fast.encryptInto(
          nonce: baseNonce,
          input: plaintext,
          output: fastOut,
          aad: aad,
        );
        fast.decryptInto(
          nonce: baseNonce,
          input: fastOut,
          output: fastDec,
          aad: aad,
        );
        pc.init(true, AEADParameters(KeyParameter(key), 128, baseNonce, aad));
        final pcWarm = pc.process(plaintext);
        pc.init(false, AEADParameters(KeyParameter(key), 128, baseNonce, aad));
        pc.process(pcWarm);
      }

      // Benchmark FastAesGcmCipher (4 MiB encrypt + 4 MiB decrypt).
      final fastSw = Stopwatch()..start();
      for (var i = 0; i < packetCount; i++) {
        baseNonce[11] = i & 0xff;
        fast.encryptInto(
          nonce: baseNonce,
          input: plaintext,
          output: fastOut,
          aad: aad,
        );
        fast.decryptInto(
          nonce: baseNonce,
          input: fastOut,
          output: fastDec,
          aad: aad,
        );
      }
      fastSw.stop();
      expect(fastDec, plaintext);

      // Benchmark PointyCastle GCMBlockCipher (4 MiB encrypt + 4 MiB decrypt).
      final pcSw = Stopwatch()..start();
      late Uint8List pcDec;
      for (var i = 0; i < packetCount; i++) {
        baseNonce[11] = i & 0xff;
        pc.init(true, AEADParameters(KeyParameter(key), 128, baseNonce, aad));
        final ct = pc.process(plaintext);
        pc.init(false, AEADParameters(KeyParameter(key), 128, baseNonce, aad));
        pcDec = pc.process(ct);
      }
      pcSw.stop();
      expect(pcDec, plaintext);

      final totalMb = (totalBytes * 2) / (1024 * 1024); // encrypt + decrypt = 8 MiB
      final fastSec = fastSw.elapsedMicroseconds / 1e6;
      final pcSec = pcSw.elapsedMicroseconds / 1e6;
      final fastMbps = totalMb / (fastSec > 0 ? fastSec : 1e-9);
      final pcMbps = totalMb / (pcSec > 0 ? pcSec : 1e-9);
      final speedup = fastMbps / (pcMbps > 0 ? pcMbps : 1e-9);

      // ignore: avoid_print
      print(
        '[AES-128-GCM 4 MiB enc + 4 MiB dec] '
        'FastAesGcmCipher: ${fastMbps.toStringAsFixed(1)} MB/s '
        '(${fastSw.elapsedMilliseconds} ms) vs '
        'PointyCastle: ${pcMbps.toStringAsFixed(1)} MB/s '
        '(${pcSw.elapsedMilliseconds} ms) => '
        '${speedup.toStringAsFixed(1)}x speedup',
      );
      expect(fastSw.elapsedMicroseconds, lessThan(pcSw.elapsedMicroseconds));
    });
  });

  group('ChunkBuffer bounded steady-state capacity', () {
    test(
        'streaming 32 MiB in 1,448B chunks while consuming 32 KiB packets '
        'keeps capacity <= 256 KiB with exact byte integrity', () {
      const totalBytes = 32 * 1024 * 1024;
      const chunkSize = 1448;
      const packetSize = 32 * 1024;

      final buffer = ChunkBuffer();
      var produced = 0;
      var consumed = 0;
      var maxCapacity = 0;

      while (produced < totalBytes) {
        final take = min(chunkSize, totalBytes - produced);
        final chunk = Uint8List(take);
        for (var i = 0; i < take; i++) {
          chunk[i] = ((produced + i) * 31 + 17) & 0xff;
        }
        buffer.add(chunk);
        produced += take;
        if (buffer.capacity > maxCapacity) {
          maxCapacity = buffer.capacity;
        }

        while (buffer.length >= packetSize) {
          final view = buffer.consumeView(packetSize);
          // Spot-check first, middle, and last bytes of every 32 KiB packet.
          expect(view[0], (consumed * 31 + 17) & 0xff);
          expect(
            view[packetSize ~/ 2],
            ((consumed + packetSize ~/ 2) * 31 + 17) & 0xff,
          );
          expect(
            view[packetSize - 1],
            ((consumed + packetSize - 1) * 31 + 17) & 0xff,
          );
          consumed += packetSize;
        }
      }

      if (buffer.isNotEmpty) {
        final tail = buffer.consume();
        for (var i = 0; i < tail.length; i++) {
          expect(tail[i], ((consumed + i) * 31 + 17) & 0xff);
        }
        consumed += tail.length;
      }

      expect(consumed, totalBytes);
      expect(buffer.isEmpty, isTrue);
      expect(
        maxCapacity,
        lessThanOrEqualTo(256 * 1024),
        reason: 'Expected bounded capacity <= 256 KiB, got $maxCapacity bytes',
      );
    });

    test('compacting reallocation preserves previously returned consumeView',
        () {
      final buffer = ChunkBuffer();
      // Grow buffer to 8 KiB, consume most of it via consumeView, then trigger
      // compacting reallocation by appending until _end overflows capacity.
      final first = Uint8List.fromList(List<int>.generate(6000, (i) => i & 0xff));
      buffer.add(first);
      expect(buffer.capacity, 8192);

      final heldView = buffer.consumeView(5500);
      final heldSnapshot = Uint8List.fromList(heldView);

      // Remaining liveLength = 500. Adding 3000 bytes exceeds 8192 trailing
      // room (6000 + 3000 > 8192) while needed (3500) <= 8192 ~/ 2.
      final second =
          Uint8List.fromList(List<int>.generate(3000, (i) => (0xff - i) & 0xff));
      buffer.add(second);

      // Held view must remain byte-for-byte intact (old storage untouched).
      expect(heldView, heldSnapshot);
      // And the remaining buffered bytes are exact.
      expect(buffer.consume(500), Uint8List.sublistView(first, 5500));
      expect(buffer.consume(3000), second);
    });
  });

  group('OpenSSHChaCha20Poly1305 optimization & length caching', () {
    test('round-trips encryptPacket and encryptPacketInPlace and rejects tamper',
        () {
      final key = Uint8List.fromList(List<int>.generate(64, (i) => (i * 3) & 0xff));
      final cipher = OpenSSHChaCha20Poly1305(key);

      for (final bodyLen in [8, 16, 64, 32768]) {
        final packet = Uint8List(4 + bodyLen);
        ByteData.sublistView(packet, 0, 4).setUint32(0, bodyLen);
        for (var i = 0; i < bodyLen; i++) {
          packet[4 + i] = (i * 19 + 5) & 0xff;
        }

        final encrypted = cipher.encryptPacket(packet, 42);
        final inPlaceBuf = Uint8List(packet.length + OpenSSHChaCha20Poly1305.tagSize)
          ..setRange(0, packet.length, packet);
        cipher.encryptPacketInPlace(inPlaceBuf, packet.length, 42);

        expect(inPlaceBuf, encrypted);
        expect(cipher.decryptPacketLength(encrypted, 42), bodyLen);
        expect(cipher.decryptPacket(encrypted, 42), packet);

        final tampered = Uint8List.fromList(encrypted);
        tampered[4 + bodyLen ~/ 2] ^= 0x04;
        expect(
          () => cipher.decryptPacket(tampered, 42),
          throwsA(isA<InvalidCipherTextException>()),
        );
      }
    });

    test('caches ChaCha packet length across fragmented 1,448B TCP segments',
        () async {
      final key = Uint8List.fromList(List<int>.generate(64, (i) => i));
      final payload = Uint8List.fromList(
        [200, ...List<int>.generate(32700, (i) => (i * 11 + 3) & 0xff)],
      );

      final senderSocket = _CaptureSSHSocket();
      final sender = SSHTransport(
        senderSocket,
        algorithms: const SSHAlgorithms(
          cipher: [SSHCipherType.chacha20poly1305],
        ),
      );
      setPrivate(sender, '_clientCipherType', SSHCipherType.chacha20poly1305);
      setPrivate(sender, '_localCipherType', SSHCipherType.chacha20poly1305);
      setPrivate(sender, '_localChaChaCipher', OpenSSHChaCha20Poly1305(key));
      setPrivate(sender, '_kexInProgress', false);
      setSequenceValue(sender, '_localPacketSN', 12);

      sender.sendPacket(payload);
      final wirePacket = senderSocket.packets.last;

      final countingCipher = _CountingChaChaCipher(key);
      final receiverSocket = _CaptureSSHSocket();
      final received = Completer<Uint8List>();
      final receiver = SSHTransport(
        receiverSocket,
        algorithms: const SSHAlgorithms(
          cipher: [SSHCipherType.chacha20poly1305],
        ),
        onMessage: (packet) {
          if (!received.isCompleted) received.complete(packet);
          return true;
        },
      );
      setPrivate(receiver, '_remoteVersion', 'SSH-2.0-test');
      setPrivate(receiver, '_serverCipherType', SSHCipherType.chacha20poly1305);
      setPrivate(receiver, '_remoteCipherType', SSHCipherType.chacha20poly1305);
      setPrivate(receiver, '_remoteChaChaCipher', countingCipher);
      setPrivate(receiver, '_kexInProgress', false);
      setSequenceValue(receiver, '_remotePacketSN', 12);

      // Drip the ~32 KiB packet across ~23 x 1,448B TCP segments.
      var segments = 0;
      for (var off = 0; off < wirePacket.length; off += 1448) {
        final end = min(off + 1448, wirePacket.length);
        receiverSocket.addIncomingBytes(Uint8List.sublistView(wirePacket, off, end));
        segments++;
        await Future<void>.delayed(Duration.zero);
      }

      expect(segments, greaterThan(20));
      expect(
        await received.future.timeout(const Duration(seconds: 2)),
        payload,
      );
      // Length header was decrypted ONCE instead of ~23 times!
      expect(countingCipher.decryptLengthCalls, 1);

      await sender.close();
      await receiver.close();
    });
  });

  group('CSPRNG batching & bounded rekey pending buffer', () {
    test('fillRandomBytes handles all slice lengths and offsets cleanly', () {
      for (final len in [0, 1, 2, 3, 4, 5, 7, 8, 15, 16, 33]) {
        final buf = Uint8List(len + 6)..fillRange(0, len + 6, 0xCC);
        fillRandomBytes(buf, 3, len);
        expect(buf[0], 0xCC);
        expect(buf[1], 0xCC);
        expect(buf[2], 0xCC);
        expect(buf[len + 3], 0xCC);
        expect(buf[len + 4], 0xCC);
        expect(buf[len + 5], 0xCC);
      }
      expect(randomBytes(0), isEmpty);
      expect(randomBytes(13), hasLength(13));
      expect(
        () => fillRandomBytes(Uint8List(4), 2, 5),
        throwsRangeError,
      );
    });

    test('bounds _rekeyPendingPackets at 16 MiB and fails cleanly on stall',
        () async {
      final socket = _CaptureSSHSocket();
      final transport = SSHTransport(socket);
      setPrivate(transport, '_kexInProgress', true);

      final doneError = expectLater(
        transport.done,
        throwsA(isA<SSHStateError>()),
      );

      final chunk = Uint8List(32 * 1024)..[0] = 94; // SSH_MSG_CHANNEL_DATA
      final maxPackets = SSHTransport.maxRekeyPendingBytes ~/ chunk.length;
      for (var i = 0; i < maxPackets; i++) {
        transport.sendPacket(chunk);
      }
      expect(transport.isClosed, isFalse);

      // One more packet exceeds the 16 MiB cap and tears down cleanly.
      expect(
        () => transport.sendPacket(chunk),
        throwsA(isA<SSHStateError>()),
      );
      expect(transport.isClosed, isTrue);
      await doneError;
    });
  });

  group('SSHChannelController & SSHForwardChannel backpressure/teardown', () {
    test('pause/resume cycles do not amplify WINDOW_ADJUST on a 2 MiB window',
        () async {
      final sent = <SSHMessage>[];
      const windowSize = 2 * 1024 * 1024;
      const packetSize = 32 * 1024;
      final controller = SSHChannelController(
        localId: 1,
        localMaximumPacketSize: packetSize,
        localInitialWindowSize: windowSize,
        remoteId: 2,
        remoteMaximumPacketSize: packetSize,
        remoteInitialWindowSize: windowSize,
        sendMessage: sent.add,
      );

      final sub = controller.channel.stream.listen((_) {});

      // 20 pause/resume bursts of 32 KiB = 640 KiB (< 1 MiB threshold).
      for (var i = 0; i < 20; i++) {
        sub.pause();
        controller.handleMessage(
          SSH_Message_Channel_Data(
            recipientChannel: 1,
            data: Uint8List(packetSize),
          ),
        );
        sub.resume();
        await Future<void>.delayed(Duration.zero);
      }
      expect(
        sent.whereType<SSH_Message_Channel_Window_Adjust>(),
        isEmpty,
        reason: '20 pause/resume cycles below 1 MiB must not spam WINDOW_ADJUST',
      );

      // 12 more packets reach 1 MiB (32 x 32 KiB), emitting a single grant.
      for (var i = 0; i < 12; i++) {
        controller.handleMessage(
          SSH_Message_Channel_Data(
            recipientChannel: 1,
            data: Uint8List(packetSize),
          ),
        );
      }
      final adjusts =
          sent.whereType<SSH_Message_Channel_Window_Adjust>().toList();
      expect(adjusts, hasLength(1));
      expect(adjusts.single.bytesToAdd, 1024 * 1024);

      await sub.cancel();
    });

    test('upload loop streams multi-packet buffered chunk accurately', () async {
      final sent = <SSHMessage>[];
      final controller = SSHChannelController(
        localId: 1,
        localMaximumPacketSize: 32768,
        localInitialWindowSize: 1024 * 1024,
        remoteId: 2,
        remoteMaximumPacketSize: 32768,
        remoteInitialWindowSize: 1024 * 1024,
        sendMessage: sent.add,
      );

      final bigPayload = Uint8List.fromList(
        List<int>.generate(256 * 1024, (i) => (i * 13 + 7) & 0xff),
      );
      controller.channel.sink.add(SSHChannelData(bigPayload));
      await controller.channel.sink.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final dataMsgs = sent.whereType<SSH_Message_Channel_Data>().toList();
      expect(dataMsgs, hasLength(8));
      final reassembled = BytesBuilder(copy: false);
      for (final msg in dataMsgs) {
        reassembled.add(msg.data);
      }
      expect(reassembled.takeBytes(), bigPayload);
    });

    test('SSHForwardChannel teardown and sink errors leave zero unhandled errors',
        () async {
      final unhandled = <Object>[];

      await runZonedGuarded(() async {
        final controller1 = SSHChannelController(
          localId: 1,
          localMaximumPacketSize: 32768,
          localInitialWindowSize: 65536,
          remoteId: 2,
          remoteMaximumPacketSize: 32768,
          remoteInitialWindowSize: 65536,
          sendMessage: (_) {},
        );
        final forward1 = SSHForwardChannel(controller1.channel);
        forward1.sink.add(Uint8List.fromList([1, 2, 3, 4]));
        forward1.sink.addError(StateError('local socket reset'));
        await forward1.done.timeout(const Duration(seconds: 2));

        final controller2 = SSHChannelController(
          localId: 3,
          localMaximumPacketSize: 32768,
          localInitialWindowSize: 65536,
          remoteId: 4,
          remoteMaximumPacketSize: 32768,
          remoteInitialWindowSize: 0,
          sendMessage: (_) {},
        );
        final forward2 = SSHForwardChannel(controller2.channel);
        forward2.sink.add(Uint8List.fromList([5, 6, 7]));
        forward2.destroy();
        await forward2.done.timeout(const Duration(seconds: 2));

        await Future<void>.delayed(const Duration(milliseconds: 20));
      }, (error, stackTrace) {
        unhandled.add(error);
      });

      expect(unhandled, isEmpty);
    });
  });

  group('NativeSshCrypto FFI acceleration & pure-Dart parity', () {
    test('loads native library when FEATHER_CRYPTO_LIB is configured', () {
      final envLib = Platform.environment['FEATHER_CRYPTO_LIB'];
      if (envLib != null && envLib.isNotEmpty) {
        expect(NativeSshCrypto.isAvailable, isTrue);
        expect(NativeSshCrypto.capabilitySummary, isNot('Pure Dart'));
      } else {
        expect(NativeSshCrypto.capabilitySummary, isNotEmpty);
      }
      // ignore: avoid_print
      print(
        '[NativeSshCrypto] available=${NativeSshCrypto.isAvailable}, '
        'caps=0x${NativeSshCrypto.capabilitiesBitmask.toRadixString(16)}, '
        'summary=${NativeSshCrypto.capabilitySummary}',
      );
    });

    test('cross-verifies AES-GCM, ChaCha20-Poly1305, AES-CTR, and HMAC-SHA256',
        () {
      final rng = Random(20261207);

      // 1. AES-GCM (128/192/256, 12B & 20B nonces, 0..64 KiB including oversized >36 KiB).
      for (final keyLen in [16, 24, 32]) {
        final key = Uint8List.fromList(
          List<int>.generate(keyLen, (_) => rng.nextInt(256)),
        );
        final nativeGcm = FastAesGcmCipher(key);
        final dartGcm = FastAesGcmCipher(key, forcePureDart: true);
        expect(nativeGcm.isNative, NativeSshCrypto.isAvailable);
        expect(dartGcm.isNative, isFalse);

        for (final size in [0, 1, 15, 16, 63, 64, 4097, 32768, 65536]) {
          final nonceLen = size == 4097 ? 20 : 12;
          final nonce = Uint8List.fromList(
            List<int>.generate(nonceLen, (_) => rng.nextInt(256)),
          );
          final aadLen = size == 4097 ? 40 : 4;
          final aad = Uint8List.fromList(
            List<int>.generate(aadLen, (_) => rng.nextInt(256)),
          );
          final pt = Uint8List.fromList(
            List<int>.generate(size, (_) => rng.nextInt(256)),
          );

          final ctNative =
              nativeGcm.encrypt(nonce: nonce, plaintext: pt, aad: aad);
          final ctDart = dartGcm.encrypt(nonce: nonce, plaintext: pt, aad: aad);
          expect(ctNative, ctDart, reason: 'GCM enc key=$keyLen size=$size');

          final decNative = nativeGcm.decrypt(
            nonce: nonce,
            ciphertextAndTag: ctDart,
            aad: aad,
          );
          final decDart = dartGcm.decrypt(
            nonce: nonce,
            ciphertextAndTag: ctNative,
            aad: aad,
          );
          expect(decNative, pt);
          expect(decDart, pt);
        }

        nativeGcm.dispose();
        nativeGcm.dispose(); // idempotent
        dartGcm.dispose();
      }

      // 2. OpenSSH ChaCha20-Poly1305 native vs pure Dart.
      final chachaKey = Uint8List.fromList(
        List<int>.generate(64, (_) => rng.nextInt(256)),
      );
      final nativeChaCha = OpenSSHChaCha20Poly1305(chachaKey);
      final dartChaCha =
          OpenSSHChaCha20Poly1305(chachaKey, forcePureDart: true);
      expect(nativeChaCha.isNative, NativeSshCrypto.isAvailable);
      expect(dartChaCha.isNative, isFalse);

      for (final bodyLen in [8, 64, 264, 32768, 40960]) {
        final packet = Uint8List(4 + bodyLen);
        ByteData.sublistView(packet, 0, 4).setUint32(0, bodyLen);
        for (var i = 0; i < bodyLen; i++) {
          packet[4 + i] = rng.nextInt(256);
        }
        final ctNative = nativeChaCha.encryptPacket(packet, 99);
        final ctDart = dartChaCha.encryptPacket(packet, 99);
        expect(ctNative, ctDart, reason: 'ChaCha enc body=$bodyLen');
        expect(nativeChaCha.decryptPacketLength(ctDart, 99), bodyLen);
        expect(nativeChaCha.decryptPacket(ctDart, 99), packet);
        expect(dartChaCha.decryptPacket(ctNative, 99), packet);
      }
      nativeChaCha.dispose();
      dartChaCha.dispose();

      // 3. AES-CTR native vs PointyCastle (128/256-bit, multi-packet continuation).
      if (NativeSshCrypto.isAvailable) {
        for (final cipherType in [
          SSHCipherType.aes128ctr,
          SSHCipherType.aes256ctr,
        ]) {
          final key = Uint8List.fromList(
            List<int>.generate(cipherType.keySize, (_) => rng.nextInt(256)),
          );
          final iv = Uint8List.fromList(
            List<int>.generate(16, (_) => rng.nextInt(256)),
          );
          final nativeCtr = NativeSshCrypto.createAesCtrCipher(key, iv)!;
          final pcCtr =
              cipherType.createCipher(key, iv, forEncryption: true);

          for (final len in [16, 48, 32768, 49152]) {
            final pt = Uint8List.fromList(
              List<int>.generate(len, (_) => rng.nextInt(256)),
            );
            final ctNative = nativeCtr.processAll(pt);
            final ctPc = pcCtr.processAll(pt);
            expect(ctNative, ctPc, reason: '${cipherType.name} len=$len');
          }
          nativeCtr.dispose();
        }

        // 4. HMAC-SHA256 native vs PointyCastle (prefix, two-prefix ETM, generic Mac).
        final macKey = Uint8List.fromList(
          List<int>.generate(32, (_) => rng.nextInt(256)),
        );
        final nativeMac = NativeSshCrypto.createHmacSha256(macKey)!;
        final pcMac = HMac(SHA256Digest(), 64)..init(KeyParameter(macKey));

        final seq = Uint8List.fromList([0, 0, 0, 42]);
        final len4 = Uint8List.fromList([0, 0, 0x80, 0]);
        final payload = Uint8List.fromList(
          List<int>.generate(32768, (_) => rng.nextInt(256)),
        );

        pcMac.updateAll(seq);
        pcMac.updateAll(payload);
        final expectedStd = pcMac.finish();
        expect(nativeMac.computeWithPrefix(seq, payload), expectedStd);

        pcMac.updateAll(seq);
        pcMac.updateAll(len4);
        pcMac.updateAll(payload);
        final expectedEtm = pcMac.finish();
        expect(
          nativeMac.computeWithTwoPrefixes(seq, len4, payload),
          expectedEtm,
        );

        // Generic Mac interface parity.
        nativeMac.updateAll(seq);
        nativeMac.updateAll(payload);
        expect(nativeMac.finish(), expectedStd);

        nativeMac.dispose();
      }
    });

    test('benchmarks native FFI vs pure Dart vs PointyCastle on 4 MiB', () {
      const packetCount = 128;
      const packetSize = 32 * 1024;
      const totalBytes = packetCount * packetSize;

      final key = Uint8List.fromList(List<int>.generate(16, (i) => i));
      final nonce = Uint8List.fromList(List<int>.generate(12, (i) => i + 1));
      final aad = Uint8List.fromList([0, 0, 0x80, 0]);
      final pt = Uint8List.fromList(
        List<int>.generate(packetSize, (i) => (i * 17 + 3) & 0xff),
      );
      final out = Uint8List(packetSize + FastAesGcmCipher.tagSize);
      final dec = Uint8List(packetSize);

      final nativeGcm = FastAesGcmCipher(key);
      final dartGcm = FastAesGcmCipher(key, forcePureDart: true);

      for (var i = 0; i < 4; i++) {
        nativeGcm.encryptInto(nonce: nonce, input: pt, output: out, aad: aad);
        nativeGcm.decryptInto(nonce: nonce, input: out, output: dec, aad: aad);
        dartGcm.encryptInto(nonce: nonce, input: pt, output: out, aad: aad);
        dartGcm.decryptInto(nonce: nonce, input: out, output: dec, aad: aad);
      }

      final nativeSw = Stopwatch()..start();
      for (var i = 0; i < packetCount; i++) {
        nonce[11] = i & 0xff;
        nativeGcm.encryptInto(nonce: nonce, input: pt, output: out, aad: aad);
        nativeGcm.decryptInto(nonce: nonce, input: out, output: dec, aad: aad);
      }
      nativeSw.stop();
      expect(dec, pt);

      final dartSw = Stopwatch()..start();
      for (var i = 0; i < packetCount; i++) {
        nonce[11] = i & 0xff;
        dartGcm.encryptInto(nonce: nonce, input: pt, output: out, aad: aad);
        dartGcm.decryptInto(nonce: nonce, input: out, output: dec, aad: aad);
      }
      dartSw.stop();
      expect(dec, pt);

      final totalMb = (totalBytes * 2) / (1024 * 1024);
      final nativeMbps = totalMb /
          (nativeSw.elapsedMicroseconds > 0
              ? nativeSw.elapsedMicroseconds / 1e6
              : 1e-9);
      final dartMbps = totalMb /
          (dartSw.elapsedMicroseconds > 0
              ? dartSw.elapsedMicroseconds / 1e6
              : 1e-9);

      // ignore: avoid_print
      print(
        '[NativeSshCrypto AES-128-GCM 4+4 MiB] '
        'active (${NativeSshCrypto.capabilitySummary}): '
        '${nativeMbps.toStringAsFixed(1)} MB/s (${nativeSw.elapsedMilliseconds} ms) '
        'vs pure-Dart FastAesGcmCipher: ${dartMbps.toStringAsFixed(1)} MB/s '
        '(${dartSw.elapsedMilliseconds} ms) => '
        '${(nativeMbps / dartMbps).toStringAsFixed(1)}x vs pure Dart',
      );

      nativeGcm.dispose();
      dartGcm.dispose();
    });

    test('native FFI rejects invalid key sizes and short ciphertexts without overflow or underflow', () {
      expect(NativeSshCrypto.createAesGcm(Uint8List(40000)), isNull);
      expect(NativeSshCrypto.createAesGcm(Uint8List(15)), isNull);

      final gcm = FastAesGcmCipher(Uint8List(16));
      addTearDown(gcm.dispose);
      expect(
        () => gcm.decryptInto(
          nonce: Uint8List(12),
          input: Uint8List(10),
          output: Uint8List(16),
        ),
        throwsA(isA<InvalidCipherTextException>()),
      );

      final chacha = OpenSSHChaCha20Poly1305(Uint8List(64));
      addTearDown(chacha.dispose);
      expect(
        () => chacha.decryptPacket(Uint8List(10), 0),
        throwsArgumentError,
      );
      expect(
        () => chacha.decryptPacketLength(Uint8List(2), 0),
        throwsArgumentError,
      );

      final rawNativeChaCha = NativeSshCrypto.createChaCha20Poly1305(Uint8List(64));
      if (rawNativeChaCha != null) {
        addTearDown(rawNativeChaCha.dispose);
        expect(
          () => rawNativeChaCha.decryptPacket(Uint8List(10), 0),
          throwsA(isA<InvalidCipherTextException>()),
        );
      }
    });
  });
}
