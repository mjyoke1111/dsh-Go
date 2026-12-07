// Uses dart:mirrors, which is VM-only.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:mirrors';
import 'dart:typed_data';

import 'package:convert/convert.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/kex/kex_x25519.dart';
import 'package:dartssh2/src/message/msg_channel.dart';
import 'package:dartssh2/src/ssh_channel.dart';
import 'package:dartssh2/src/ssh_message.dart';
import 'package:dartssh2/src/ssh_packet.dart';
import 'package:dartssh2/src/utils/chunk_buffer.dart';
import 'package:dartssh2/src/utils/cipher_ext.dart';
import 'package:dartssh2/src/utils/list.dart';
import 'package:dartssh2/src/utils/native_crypto.dart'
    show NativeX25519LowOrderError;
import 'package:pinenacl/tweetnacl.dart';
import 'package:pointycastle/export.dart';
import 'package:test/test.dart';

Uint8List _hex(String value) => Uint8List.fromList(hex.decode(value));

Uint8List _utf8(String value) => Uint8List.fromList(utf8.encode(value));

HMac _pureHmacSha256(Uint8List key) =>
    HMac(SHA256Digest(), 64)..init(KeyParameter(key));

HMac _pureHmacSha512(Uint8List key) =>
    HMac(SHA512Digest(), 128)..init(KeyParameter(key));

CTRStreamCipher _pureCtrStream(Uint8List key, Uint8List iv) =>
    CTRStreamCipher(AESEngine())
      ..init(true, ParametersWithIV(KeyParameter(key), iv));

Uint8List _tweetNaClPublicKey(Uint8List privateKey) {
  final out = Uint8List(32);
  TweetNaCl.crypto_scalarmult_base(out, privateKey);
  return out;
}

Uint8List _tweetNaClSharedSecret(Uint8List privateKey, Uint8List peerPublic) {
  final out = Uint8List(32);
  TweetNaCl.crypto_scalarmult(out, privateKey, peerPublic);
  return out;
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

  @override
  Stream<Uint8List> get stream => _incoming.stream;

  @override
  StreamSink<List<int>> get sink => _outgoing.sink;

  @override
  Future<void> get done => _incoming.done;

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _incoming.close();
    await _outgoing.close();
  }

  @override
  void destroy() {
    if (_closed) return;
    _closed = true;
    unawaited(_incoming.close());
    unawaited(_outgoing.close());
  }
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

  T getPrivate<T>(SSHTransport transport, String field) {
    return reflect(transport).getField(privateSymbol(field)).reflectee as T;
  }

  Object? invokePrivate(
    SSHTransport transport,
    String method, [
    List<Object?> args = const [],
    Map<Symbol, dynamic> namedArgs = const {},
  ]) {
    return reflect(transport)
        .invoke(privateSymbol(method), args, namedArgs)
        .reflectee;
  }

  void setSequenceValue(SSHTransport transport, String field, int value) {
    final sequence =
        reflect(transport).getField(privateSymbol(field)).reflectee;
    reflect(sequence).setField(packetPrivateSymbol('_value'), value);
  }

  group('X25519 native FFI parity, RFC 7748 KATs & low-order rejection', () {
    const lowOrderHexPoints = [
      '0000000000000000000000000000000000000000000000000000000000000000',
      '0100000000000000000000000000000000000000000000000000000000000000',
      'e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800',
      '5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157',
      'ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
      'edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
      'eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
      '0000000000000000000000000000000000000000000000000000000000000080',
    ];

    test('matches RFC 7748 §5.2, §6.1 & 1,000-iter KATs and TweetNaCl parity',
        () {
      // End-to-end SSHKexX25519 symmetry works on both native & fallback.
      for (var i = 0; i < 8; i++) {
        final alice = SSHKexX25519();
        final bob = SSHKexX25519();
        expect(alice.publicKey.length, 32);
        expect(bob.publicKey.length, 32);
        expect(
          alice.computeSecret(bob.publicKey),
          bob.computeSecret(alice.publicKey),
        );
      }

      if (!NativeSshCrypto.hasX25519) return;

      // RFC 7748 §5.2 vector 1
      expect(
        NativeSshCrypto.x25519SharedSecret(
          _hex(
            'a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4',
          ),
          _hex(
            'e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c',
          ),
        ),
        _hex(
          'c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552',
        ),
      );

      // RFC 7748 §5.2 vector 2
      expect(
        NativeSshCrypto.x25519SharedSecret(
          _hex(
            '4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d',
          ),
          _hex(
            'e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493',
          ),
        ),
        _hex(
          '95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957',
        ),
      );

      // RFC 7748 §6.1 Alice <-> Bob
      final alicePriv = _hex(
        '77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a',
      );
      final alicePubExp = _hex(
        '8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a',
      );
      final bobPriv = _hex(
        '5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb',
      );
      final bobPubExp = _hex(
        'de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f',
      );
      final sharedExp = _hex(
        '4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742',
      );

      final alicePub = NativeSshCrypto.x25519PublicKey(alicePriv)!;
      final bobPub = NativeSshCrypto.x25519PublicKey(bobPriv)!;
      expect(alicePub, alicePubExp);
      expect(bobPub, bobPubExp);
      expect(NativeSshCrypto.x25519SharedSecret(alicePriv, bobPub), sharedExp);
      expect(NativeSshCrypto.x25519SharedSecret(bobPriv, alicePub), sharedExp);

      // RFC 7748 §5.2 1,000-iteration test
      var k = Uint8List(32)..[0] = 9;
      var u = Uint8List(32)..[0] = 9;
      for (var iter = 1; iter <= 1000; iter++) {
        final nextK = NativeSshCrypto.x25519SharedSecret(k, u)!;
        u = k;
        k = nextK;
        if (iter == 1) {
          expect(
            k,
            _hex(
              '422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079',
            ),
          );
        }
      }
      expect(
        k,
        _hex(
          '684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51',
        ),
      );

      // Random parity against pinenacl TweetNaCl
      final rng = Random(20261207);
      for (var i = 0; i < 20; i++) {
        final skA = Uint8List.fromList(
          List<int>.generate(32, (_) => rng.nextInt(256)),
        );
        final skB = Uint8List.fromList(
          List<int>.generate(32, (_) => rng.nextInt(256)),
        );
        final pkA = NativeSshCrypto.x25519PublicKey(skA)!;
        final pkB = NativeSshCrypto.x25519PublicKey(skB)!;
        expect(pkA, _tweetNaClPublicKey(skA));
        expect(pkB, _tweetNaClPublicKey(skB));
        expect(
          NativeSshCrypto.x25519SharedSecret(skA, pkB),
          _tweetNaClSharedSecret(skA, pkB),
        );
      }

      // Invalid key lengths must throw ArgumentError.
      expect(
        () => NativeSshCrypto.x25519PublicKey(Uint8List(31)),
        throwsArgumentError,
      );
      expect(
        () => NativeSshCrypto.x25519SharedSecret(Uint8List(32), Uint8List(33)),
        throwsArgumentError,
      );
    });

    test('rejects all 8 Curve25519 low-order points and wrong lengths', () {
      final kex = SSHKexX25519();
      final priv = Uint8List.fromList(List<int>.generate(32, (i) => i + 17));

      for (final pointHex in lowOrderHexPoints) {
        final peer = _hex(pointHex);
        expect(
          () => kex.computeSecret(peer),
          throwsA(isA<SSHHandshakeError>()),
          reason: 'SSHKexX25519 must reject low-order point $pointHex',
        );
        if (NativeSshCrypto.hasX25519) {
          expect(
            () => NativeSshCrypto.x25519SharedSecret(priv, peer),
            throwsStateError,
            reason: 'Native X25519 must reject low-order point $pointHex',
          );
        }
      }

      expect(
        () => kex.computeSecret(Uint8List(31)),
        throwsA(isA<SSHHandshakeError>()),
      );
      expect(
        () => kex.computeSecret(Uint8List(33)),
        throwsA(isA<SSHHandshakeError>()),
      );
    });
  });

  group('SHA-256 / SHA-512 & HMAC-SHA512 parity, KATs & benchmarks', () {
    test('verifies FIPS 180-4 SHA-256/SHA-512 KATs & PointyCastle parity', () {
      const sha256Empty =
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
      const sha256Abc =
          'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
      const sha512Empty =
          'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce'
          '47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e';
      const sha512Abc =
          'ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a'
          '2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f';

      // Verify SSHKexType digest contracts & runtime subtypes.
      final kexSha256 = SSHKexType.x25519.createDigest();
      final kexSha512 = SSHKexType.nistp521.createDigest();
      expect(kexSha256, isA<SHA256Digest>());
      expect(kexSha512, isA<SHA512Digest>());
      expect(kexSha256.process(Uint8List(0)), _hex(sha256Empty));
      expect(kexSha256.process(_utf8('abc')), _hex(sha256Abc));
      expect(kexSha512.process(Uint8List(0)), _hex(sha512Empty));
      expect(kexSha512.process(_utf8('abc')), _hex(sha512Abc));

      // Verify incremental update + buffer mutation safety on KEX digests.
      for (final pair in [
        (kexSha256, SHA256Digest(), 32),
        (kexSha512, SHA512Digest(), 64),
      ]) {
        final digest = pair.$1;
        final ref = pair.$2;
        final size = pair.$3;

        final chunk1 = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7]);
        final chunk2 = Uint8List.fromList([8, 9, 10, 11]);
        final refCopy1 = Uint8List.fromList(chunk1);
        final refCopy2 = Uint8List.fromList(chunk2);

        digest.reset();
        digest.updateByte(0x42);
        digest.update(chunk1, 1, 5);
        digest.update(chunk2, 0, chunk2.length);
        // Mutate caller buffers before doFinal().
        chunk1.fillRange(0, chunk1.length, 0xff);
        chunk2.fillRange(0, chunk2.length, 0xaa);

        final actual = Uint8List(size);
        expect(digest.doFinal(actual, 0), size);

        ref.reset();
        ref.updateByte(0x42);
        ref.update(refCopy1, 1, 5);
        ref.update(refCopy2, 0, refCopy2.length);
        final expected = Uint8List(size);
        ref.doFinal(expected, 0);
        expect(actual, expected);
      }

      // Cross-check one-shot native SHA-256 and SHA-512 across inline + >36 KiB.
      final rng = Random(20261208);
      for (final len in [0, 1, 55, 56, 64, 111, 112, 128, 4097, 36864, 49152]) {
        final data = Uint8List.fromList(
          List<int>.generate(len, (_) => rng.nextInt(256)),
        );
        if (NativeSshCrypto.hasSha256) {
          expect(
            NativeSshCrypto.sha256(data),
            SHA256Digest().process(data),
            reason: 'SHA-256 len=$len',
          );
        }
        if (NativeSshCrypto.hasSha512) {
          expect(
            NativeSshCrypto.sha512(data),
            SHA512Digest().process(data),
            reason: 'SHA-512 len=$len',
          );
        }
      }
    });

    test('verifies RFC 4231 HMAC-SHA256/512 KATs, SSHMacType & parity', () {
      final k1 = Uint8List.fromList(List<int>.filled(20, 0x0b));
      final d1 = _utf8('Hi There');
      final k2 = _utf8('Jefe');
      final d2 = _utf8('what do ya want for nothing?');
      final k6 = Uint8List.fromList(List<int>.filled(131, 0xaa));
      final d6 = _utf8(
        'Test Using Larger Than Block-Size Key - Hash Key First',
      );
      final d7 = _utf8(
        'This is a test using a larger than block-size key and a larger '
        'than block-size data. The key needs to be hashed before being '
        'used by the HMAC algorithm.',
      );

      final vectors256 = [
        (
          k1,
          d1,
          'b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7'
        ),
        (
          k2,
          d2,
          '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843'
        ),
        (
          k6,
          d6,
          '60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54'
        ),
        (
          k6,
          d7,
          '9b09ffa71b942fcb27635fbcd5b0e944bfdc63644f0713938a7f51535c3a35e2'
        ),
      ];
      final vectors512 = [
        (
          k1,
          d1,
          '87aa7cdea5ef619d4ff0b4241a1d6cb02379f4e2ce4ec2787ad0b30545e17cde'
              'daa833b7d6b8a702038b274eaea3f4e4be9d914eeb61f1702e696c203a126854'
        ),
        (
          k2,
          d2,
          '164b7a7bfcf819e2e395fbe73b56e0a387bd64222e831fd610270cd7ea250554'
              '9758bf75c05a994a6d034f65f8f0e6fdcaeab1a34d4a6b4b636e070a38bce737'
        ),
        (
          k6,
          d6,
          '80b24263c7c1a3ebb71493c1dd7be8b49b46d1f41b4aeec1121b013783f8f352'
              '6b56d037e05f2598bd0fd2215d6a1e5295e64f73f63f0aec8b915a985d786598'
        ),
        (
          k6,
          d7,
          'e37b6a775dc87dbaa4dfa9f96e5e3ffddebd71f8867289865df5a32d20cdc944'
              'b6022cac3c4982b10d5eeb55c3e4de15134676fb6de0446065c97440fa8c6a58'
        ),
      ];

      // SSHMacType.createMac must continue returning PointyCastle HMac with SSH
      // RFC key sizes (32 B for hmac-sha2-256, 64 B for hmac-sha2-512).
      final sshKey256 = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
      final sshKey512 = Uint8List.fromList(List<int>.generate(64, (i) => i + 1));
      final mac256Type = SSHMacType.hmacSha256.createMac(sshKey256);
      final mac512Type = SSHMacType.hmacSha512.createMac(sshKey512);
      expect(mac256Type, isA<HMac>());
      expect(mac512Type, isA<HMac>());
      final refPc256 = HMac(SHA256Digest(), 64)..init(KeyParameter(sshKey256));
      final refPc512 = HMac(SHA512Digest(), 128)..init(KeyParameter(sshKey512));
      expect(mac256Type.process(d1), refPc256.process(d1));
      expect(mac512Type.process(d1), refPc512.process(d1));

      if (NativeSshCrypto.isAvailable) {
        for (final v in vectors256) {
          final m = NativeSshCrypto.createHmacSha256(v.$1)!;
          expect(m.process(v.$2), _hex(v.$3));
          m.dispose();
        }
      }

      if (NativeSshCrypto.hasHmacSha512) {
        for (final v in vectors512) {
          final m = NativeSshCrypto.createHmacSha512(v.$1)!;
          expect(m.process(v.$2), _hex(v.$3));
          m.dispose();
        }

        // Prefix, two-prefix, and oversized (>36 KiB) parity vs PointyCastle.
        final rng = Random(20261209);
        final key = Uint8List.fromList(
          List<int>.generate(64, (_) => rng.nextInt(256)),
        );
        final native512 = NativeSshCrypto.createHmacSha512(key)!;
        final pc512 = _pureHmacSha512(key);

        final seq = Uint8List.fromList([0, 0, 0, 77]);
        final len4 = Uint8List.fromList([0, 0, 0xa0, 0]);
        for (final size in [0, 17, 1024, 32768, 49152]) {
          final payload = Uint8List.fromList(
            List<int>.generate(size, (_) => rng.nextInt(256)),
          );
          pc512.updateAll(seq);
          pc512.updateAll(payload);
          final expected1 = pc512.finish();
          expect(native512.computeWithPrefix(seq, payload), expected1);

          pc512.updateAll(seq);
          pc512.updateAll(len4);
          pc512.updateAll(payload);
          final expected2 = pc512.finish();
          expect(
            native512.computeWithTwoPrefixes(seq, len4, payload),
            expected2,
          );
        }
        native512.dispose();
      }
    });

    test('benchmarks SHA-256, SHA-512, HMAC-SHA512 & X25519 vs pure Dart', () {
      const iters = 32;
      const chunkSize = 32 * 1024;
      const totalBytes = iters * chunkSize;
      final data = Uint8List.fromList(
        List<int>.generate(chunkSize, (i) => (i * 31 + 7) & 0xff),
      );
      final key64 = Uint8List.fromList(List<int>.generate(64, (i) => i + 1));

      final pcSha256 = SHA256Digest();
      final pcSha512 = SHA512Digest();
      final pcHmac512 = _pureHmacSha512(key64);

      final swPc256 = Stopwatch()..start();
      for (var i = 0; i < iters; i++) {
        pcSha256.process(data);
      }
      swPc256.stop();

      final swPc512 = Stopwatch()..start();
      for (var i = 0; i < iters; i++) {
        pcSha512.process(data);
      }
      swPc512.stop();

      final swPcHmac512 = Stopwatch()..start();
      for (var i = 0; i < iters; i++) {
        pcHmac512.process(data);
      }
      swPcHmac512.stop();

      double mbPerSec(Stopwatch sw) =>
          (totalBytes / (1024 * 1024)) /
          (sw.elapsedMicroseconds / 1000000.0);

      if (NativeSshCrypto.hasSha256 &&
          NativeSshCrypto.hasSha512 &&
          NativeSshCrypto.hasHmacSha512 &&
          NativeSshCrypto.hasX25519) {
        final swNat256 = Stopwatch()..start();
        for (var i = 0; i < iters; i++) {
          NativeSshCrypto.sha256(data);
        }
        swNat256.stop();

        final swNat512 = Stopwatch()..start();
        for (var i = 0; i < iters; i++) {
          NativeSshCrypto.sha512(data);
        }
        swNat512.stop();

        final natHmac512 = NativeSshCrypto.createHmacSha512(key64)!;
        final swNatHmac512 = Stopwatch()..start();
        for (var i = 0; i < iters; i++) {
          natHmac512.process(data);
        }
        swNatHmac512.stop();
        natHmac512.dispose();

        final privA = Uint8List.fromList(List<int>.generate(32, (i) => i + 3));
        final pubB = NativeSshCrypto.x25519PublicKey(
          Uint8List.fromList(List<int>.generate(32, (i) => i + 41)),
        )!;
        const xIters = 100;
        final swNatX = Stopwatch()..start();
        for (var i = 0; i < xIters; i++) {
          NativeSshCrypto.x25519SharedSecret(privA, pubB);
        }
        swNatX.stop();

        final swDartX = Stopwatch()..start();
        for (var i = 0; i < xIters; i++) {
          _tweetNaClSharedSecret(privA, pubB);
        }
        swDartX.stop();

        // ignore: avoid_print
        print(
          '[v3.1 bench 1 MiB] '
          'SHA-256: native=${mbPerSec(swNat256).toStringAsFixed(1)} MB/s vs PC=${mbPerSec(swPc256).toStringAsFixed(1)} MB/s | '
          'SHA-512: native=${mbPerSec(swNat512).toStringAsFixed(1)} MB/s vs PC=${mbPerSec(swPc512).toStringAsFixed(1)} MB/s | '
          'HMAC-512: native=${mbPerSec(swNatHmac512).toStringAsFixed(1)} MB/s vs PC=${mbPerSec(swPcHmac512).toStringAsFixed(1)} MB/s | '
          'X25519: native=${(swNatX.elapsedMicroseconds / xIters).toStringAsFixed(0)} us vs TweetNaCl=${(swDartX.elapsedMicroseconds / xIters).toStringAsFixed(0)} us',
        );
      }
    });
  });

  group('Pre-keyed AES-CTR, partial-block streaming & Fused ETM', () {
    test('preserves partial-block CTR keystream, reset() & key-shrink init()',
        () {
      if (!NativeSshCrypto.isAvailable) return;

      final rng = Random(20261210);
      for (final keyLen in [16, 24, 32]) {
        final key = Uint8List.fromList(
          List<int>.generate(keyLen, (_) => rng.nextInt(256)),
        );
        final iv = Uint8List.fromList(
          List<int>.generate(16, (_) => rng.nextInt(256)),
        );

        final nativeCtr = NativeSshCrypto.createAesCtrCipher(key, iv)!;
        final pcCtr = _pureCtrStream(key, iv);

        // Odd chunk sizes that repeatedly cross and land inside 16-byte blocks,
        // plus an oversized >36 KiB chunk.
        for (final len in [1, 3, 5, 7, 11, 13, 17, 24, 33, 64, 40000, 2, 14]) {
          final pt = Uint8List.fromList(
            List<int>.generate(len, (_) => rng.nextInt(256)),
          );
          expect(
            nativeCtr.processBytes(pt),
            pcCtr.process(pt),
            reason: 'AES-${keyLen * 8}-CTR partial-block chunk len=$len',
          );
        }

        // Verify reset() rewinds counter and clears buffered partial keystream.
        nativeCtr.reset();
        final pcFresh = _pureCtrStream(key, iv);
        final checkBuf = Uint8List.fromList(
          List<int>.generate(29, (i) => (i * 19 + 5) & 0xff),
        );
        expect(nativeCtr.processBytes(checkBuf), pcFresh.process(checkBuf));

        nativeCtr.dispose();
      }

      // Key-shrink init() regression: initialize with 32B key, then re-init with
      // 16B key and verify trailing stale key bytes are zeroed and do not leak.
      final key32 = Uint8List.fromList(List<int>.generate(32, (i) => 0xa0 + i));
      final key16 = Uint8List.fromList(List<int>.generate(16, (i) => 0x10 + i));
      final iv1 = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
      final iv2 = Uint8List.fromList(List<int>.generate(16, (i) => 0x80 + i));
      final ctr = NativeSshCrypto.createAesCtrCipher(key32, iv1)!;
      ctr.processBytes(Uint8List(48));
      ctr.init(true, ParametersWithIV(KeyParameter(key16), iv2));

      final sample = Uint8List.fromList(
        List<int>.generate(64, (i) => (i * 13) & 0xff),
      );
      expect(ctr.processBytes(sample), _pureCtrStream(key16, iv2).process(sample));
      ctr.dispose();
    });

    test('verifies Fused AES-CTR + HMAC-SHA256/512-ETM parity & tamper safety',
        () {
      if (!NativeSshCrypto.hasFusedEtm) return;

      final rng = Random(20261211);

      for (final useSha512 in [false, true]) {
        if (useSha512 && !NativeSshCrypto.hasHmacSha512) continue;

        final aesKey = Uint8List.fromList(
          List<int>.generate(useSha512 ? 32 : 16, (_) => rng.nextInt(256)),
        );
        final aesIv = Uint8List.fromList(
          List<int>.generate(16, (_) => rng.nextInt(256)),
        );
        final macKey = Uint8List.fromList(
          List<int>.generate(useSha512 ? 64 : 32, (_) => rng.nextInt(256)),
        );

        final encCtr = NativeSshCrypto.createAesCtrCipher(aesKey, aesIv)!;
        final decCtr = NativeSshCrypto.createAesCtrCipher(aesKey, aesIv)!;
        final Mac nativeMac = useSha512
            ? NativeSshCrypto.createHmacSha512(macKey)!
            : NativeSshCrypto.createHmacSha256(macKey)!;

        expect(encCtr.canFuseEtmWith(nativeMac), isTrue);
        expect(decCtr.canFuseEtmWith(nativeMac), isTrue);

        final pcCtr = _pureCtrStream(aesKey, aesIv);
        final pcMac =
            useSha512 ? _pureHmacSha512(macKey) : _pureHmacSha256(macKey);

        var seq = 0;
        for (final payloadLen in [0, 1, 15, 256, 32768, 40960]) {
          final payload = Uint8List.fromList(
            List<int>.generate(payloadLen, (_) => rng.nextInt(256)),
          );
          final padBase = 16 - ((payloadLen + 1) % 16);
          final padLen = padBase < 4 ? padBase + 16 : padBase;
          final packetLen = 1 + payloadLen + padLen;
          final deterministicPad = Uint8List.fromList(
            List<int>.generate(padLen, (i) => (i * 7 + seq) & 0xff),
          );

          final wire = encCtr.encryptSshEtmPacket(
            mac: nativeMac,
            sequenceNumber: seq,
            payload: payload,
            paddingLength: padLen,
            fillPadding: (buf, off, len) {
              buf.setRange(off, off + len, deterministicPad);
            },
          );

          // Reference pure-Dart PointyCastle ETM wire packet.
          final ptBody = Uint8List(packetLen);
          ptBody[0] = padLen;
          ptBody.setRange(1, 1 + payloadLen, payload);
          ptBody.setRange(1 + payloadLen, packetLen, deterministicPad);
          final refCt = pcCtr.process(ptBody);
          final len4 = Uint8List(4);
          ByteData.sublistView(len4).setUint32(0, packetLen);
          final seq4 = Uint8List(4);
          ByteData.sublistView(seq4).setUint32(0, seq);
          pcMac.updateAll(seq4);
          pcMac.updateAll(len4);
          pcMac.updateAll(refCt);
          final refMac = pcMac.finish();

          expect(wire.sublist(0, 4), len4);
          expect(wire.sublist(4, 4 + packetLen), refCt);
          expect(wire.sublist(4 + packetLen), refMac);

          // Verify tampered MAC/ciphertext/seq fail WITHOUT advancing CTR state.
          final packetWithLen = wire.sublist(0, 4 + packetLen);
          final actualMac = wire.sublist(4 + packetLen);

          final badMac = Uint8List.fromList(actualMac)..[0] ^= 0x01;
          expect(
            () => decCtr.decryptEtm(
              mac: nativeMac,
              sequenceNumber: seq,
              packetWithLength: packetWithLen,
              actualMac: badMac,
            ),
            throwsA(isA<InvalidCipherTextException>()),
          );

          final badCt = Uint8List.fromList(packetWithLen)..[4] ^= 0x80;
          expect(
            () => decCtr.decryptEtm(
              mac: nativeMac,
              sequenceNumber: seq,
              packetWithLength: badCt,
              actualMac: actualMac,
            ),
            throwsA(isA<InvalidCipherTextException>()),
          );

          expect(
            () => decCtr.decryptEtm(
              mac: nativeMac,
              sequenceNumber: seq + 1,
              packetWithLength: packetWithLen,
              actualMac: actualMac,
            ),
            throwsA(isA<InvalidCipherTextException>()),
          );

          // Valid packet STILL decrypts cleanly (CTR state was untouched!).
          final decrypted = decCtr.decryptEtm(
            mac: nativeMac,
            sequenceNumber: seq,
            packetWithLength: packetWithLen,
            actualMac: actualMac,
          );
          expect(decrypted, ptBody);

          // Also verify encryptEtmInPlace matches decryptEtm.
          seq++;
          final inPlaceBuf = Uint8List(4 + packetLen + nativeMac.macSize);
          inPlaceBuf.setRange(0, 4, len4);
          inPlaceBuf.setRange(4, 4 + packetLen, ptBody);
          encCtr.encryptEtmInPlace(
            mac: nativeMac,
            sequenceNumber: seq,
            packet: inPlaceBuf,
            packetLength: packetLen,
          );
          // Advance pure-Dart CTR to stay in lockstep for next iteration.
          pcCtr.process(ptBody);
          final decInPlace = decCtr.decryptEtm(
            mac: nativeMac,
            sequenceNumber: seq,
            packetWithLength: inPlaceBuf.sublist(0, 4 + packetLen),
            actualMac: inPlaceBuf.sublist(4 + packetLen),
          );
          expect(decInPlace, ptBody);
          seq++;
        }

        encCtr.dispose();
        decCtr.dispose();
        NativeSshCrypto.disposeIfNative(nativeMac);
      }
    });

    test('SSHTransport round-trips ETM-256, ETM-512, AES-GCM & ChaCha20',
        () async {
      final sharedSecret = BigInt.parse(
        '1234567890abcdef1234567890abcdef1234567890abcdef1234567890abcdef',
        radix: 16,
      );
      final exchangeHash = Uint8List.fromList(List<int>.generate(32, (i) => i));
      final sessionId =
          Uint8List.fromList(List<int>.generate(32, (i) => 255 - i));

      final configs = [
        (SSHCipherType.aes128ctr, SSHMacType.hmacSha256Etm),
        (SSHCipherType.aes256ctr, SSHMacType.hmacSha512Etm),
        (SSHCipherType.aes128gcm, null),
        (SSHCipherType.chacha20poly1305, null),
      ];

      for (final cfg in configs) {
        final clientSock = _CaptureSSHSocket();
        final serverSock = _CaptureSSHSocket();
        final client = SSHTransport(clientSock, isServer: false);
        final server = SSHTransport(serverSock, isServer: true);

        for (final t in [client, server]) {
          setPrivate(t, '_kexType', SSHKexType.x25519);
          setPrivate(t, '_sharedSecret', sharedSecret);
          setPrivate(t, '_exchangeHash', exchangeHash);
          setPrivate(t, '_sessionId', sessionId);
          setPrivate(t, '_clientCipherType', cfg.$1);
          setPrivate(t, '_serverCipherType', cfg.$1);
          setPrivate(t, '_clientMacType', cfg.$2);
          setPrivate(t, '_serverMacType', cfg.$2);
          invokePrivate(t, '_applyLocalKeys');
          invokePrivate(t, '_applyRemoteKeys');
        }

        // Constructing a client SSHTransport sends KEXINIT immediately,
        // advancing client._localPacketSN to 1 while server._remotePacketSN
        // starts at 0. Align server's remote sequence counter before round-trip.
        final clientSnVal =
            getPrivate<SSHPacketSN>(client, '_localPacketSN').value;
        final serverRemoteSn = getPrivate<SSHPacketSN>(server, '_remotePacketSN');
        while (serverRemoteSn.value < clientSnVal) {
          serverRemoteSn.increase();
        }

        for (final size in [0, 1, 17, 512, 32768]) {
          final payload = Uint8List.fromList(
            List<int>.generate(size, (i) => (i * 29 + size) & 0xff),
          );
          clientSock.packets.clear();
          invokePrivate(client, '_writePacket', [payload]);
          expect(clientSock.packets.length, 1);

          final serverBuf = getPrivate<ChunkBuffer>(server, '_buffer');
          serverBuf.add(clientSock.packets.single);

          final received = cfg.$1 == SSHCipherType.chacha20poly1305
              ? invokePrivate(server, '_consumeChaChaPacket') as Uint8List?
              : invokePrivate(server, '_consumeEncryptedPacket') as Uint8List?;
          expect(received, payload, reason: '${cfg.$1.name} size=$size');
          getPrivate<SSHPacketSN>(server, '_remotePacketSN').increase();
        }

        await client.close();
        await server.close();
      }
    });
  });

  group('FFI bounds, stale-AAD & buffer-mutation safety guards', () {
    test('rejects stale AAD (aad == null && aadLength > 0) in NativeAesGcmHandle',
        () {
      if (!NativeSshCrypto.isAvailable) return;

      final key = Uint8List.fromList(List<int>.generate(16, (i) => i));
      final nonce = Uint8List.fromList(List<int>.generate(12, (i) => i + 1));
      final validAad = Uint8List.fromList([0xde, 0xad, 0xbe, 0xef]);
      final pt = Uint8List.fromList(List<int>.generate(32, (i) => i));
      final ct = Uint8List(32 + 16);
      final dec = Uint8List(32);

      final handle = NativeSshCrypto.createAesGcm(key)!;
      // Prime _aadView with non-empty AAD.
      handle.encryptInto(
        nonce: nonce,
        input: pt,
        output: ct,
        inputOffset: 0,
        inputLength: pt.length,
        outputOffset: 0,
        aad: validAad,
        aadOffset: 0,
        aadLength: validAad.length,
      );

      // Now passing aad: null with aadLength: 4 MUST throw ArgumentError.
      expect(
        () => handle.encryptInto(
          nonce: nonce,
          input: pt,
          output: ct,
          inputOffset: 0,
          inputLength: pt.length,
          outputOffset: 0,
          aad: null,
          aadOffset: 0,
          aadLength: 4,
        ),
        throwsArgumentError,
      );
      expect(
        () => handle.decryptInto(
          nonce: nonce,
          input: ct,
          output: dec,
          inputOffset: 0,
          inputLength: ct.length,
          outputOffset: 0,
          aad: null,
          aadOffset: 0,
          aadLength: 4,
        ),
        throwsArgumentError,
      );

      handle.dispose();
    });

    test('rejects short dst buffer in NativeChaChaHandle.encryptPacketInPlace',
        () {
      if (!NativeSshCrypto.isAvailable) return;

      final key = Uint8List.fromList(List<int>.generate(64, (i) => i));
      final handle = NativeSshCrypto.createChaCha20Poly1305(key)!;

      // plaintextLength = 12 requires dst.length >= 28 (12 + 16 tag).
      final tooShort = Uint8List(20);
      expect(
        () => handle.encryptPacketInPlace(tooShort, 12, 0),
        throwsArgumentError,
      );

      // Exact boundary (12 + 16 == 28) succeeds.
      final exact = Uint8List(28);
      ByteData.sublistView(exact, 0, 4).setUint32(0, 8);
      handle.encryptPacketInPlace(exact, 12, 0);
      expect(handle.decryptPacketLength(exact, 0), 8);

      handle.dispose();
    });

    test(
        'NativeHmacSha256 & NativeHmacSha512 handle >64B/>128B keys & buffer mutation',
        () {
      if (!NativeSshCrypto.isAvailable) return;

      final rng = Random(20261212);
      for (final keyLen in [65, 128, 131, 256]) {
        final key = Uint8List.fromList(
          List<int>.generate(keyLen, (_) => rng.nextInt(256)),
        );
        final part1 = Uint8List.fromList(
          List<int>.generate(37, (_) => rng.nextInt(256)),
        );
        final part2 = Uint8List.fromList(
          List<int>.generate(53, (_) => rng.nextInt(256)),
        );
        final orig1 = Uint8List.fromList(part1);
        final orig2 = Uint8List.fromList(part2);

        // HMAC-SHA256: >64B key + buffer mutation before doFinal().
        final nat256 = NativeSshCrypto.createHmacSha256(key)!;
        final pc256 = _pureHmacSha256(key);
        nat256.update(part1, 0, part1.length);
        nat256.update(part2, 0, part2.length);
        // Mutate caller buffers BEFORE doFinal()!
        part1.fillRange(0, part1.length, 0xee);
        part2.fillRange(0, part2.length, 0xdd);
        final out256 = nat256.finish();

        pc256.updateAll(orig1);
        pc256.updateAll(orig2);
        final ref256 = pc256.finish();
        expect(out256, ref256, reason: 'HMAC-SHA256 keyLen=$keyLen');

        // Also check computeWithPrefix on >64B key and re-init to 32B key.
        expect(nat256.computeWithPrefix(orig1, orig2), ref256);
        final shortKey = Uint8List.fromList(List<int>.generate(32, (i) => i));
        nat256.init(KeyParameter(shortKey));
        expect(
          nat256.process(orig1),
          _pureHmacSha256(shortKey).process(orig1),
        );
        nat256.dispose();

        // HMAC-SHA512: >128B key + buffer mutation before doFinal().
        if (NativeSshCrypto.hasHmacSha512) {
          final p1 = Uint8List.fromList(orig1);
          final p2 = Uint8List.fromList(orig2);
          final nat512 = NativeSshCrypto.createHmacSha512(key)!;
          final pc512 = _pureHmacSha512(key);
          nat512.update(p1, 0, p1.length);
          nat512.update(p2, 0, p2.length);
          p1.fillRange(0, p1.length, 0x11);
          p2.fillRange(0, p2.length, 0x22);
          final out512 = nat512.finish();

          pc512.updateAll(orig1);
          pc512.updateAll(orig2);
          final ref512 = pc512.finish();
          expect(out512, ref512, reason: 'HMAC-SHA512 keyLen=$keyLen');
          expect(nat512.computeWithPrefix(orig1, orig2), ref512);
          nat512.dispose();
        }
      }
    });
  });

  group('SSHTransport rekey cipher/MAC switching regression', () {
    test(
        '_verifyPacketMac uses active _remoteMacType when rekey changes _serverMacType',
        () async {
      final cipherKey = Uint8List.fromList(List<int>.generate(16, (i) => i));
      final cipherIv =
          Uint8List.fromList(List<int>.generate(16, (i) => i + 16));
      final macKey = Uint8List.fromList(List<int>.generate(32, (i) => i + 32));

      // Case A: Active remote MAC is ETM (hmacSha256Etm), while in-progress
      // rekey KEXINIT has already switched _serverMacType to non-ETM OR null
      // (e.g. negotiating AES-GCM/ChaCha20 before server NEWKEYS arrives).
      for (final nextServerMac in [SSHMacType.hmacSha256, null]) {
        final sock = _CaptureSSHSocket();
        final transport = SSHTransport(sock, isServer: false);

        // Install pure-Dart PointyCastle cipher & MAC so _consumeEncryptedPacket
        // exercises _verifyPacketMac directly even when native fused ETM exists.
        final decryptCipher = SSHCipherType.aes128ctr
            .createCipher(cipherKey, cipherIv, forEncryption: false);
        final remoteMac = _pureHmacSha256(macKey);

        setPrivate(transport, '_remoteCipherType', SSHCipherType.aes128ctr);
        setPrivate(transport, '_remoteMacType', SSHMacType.hmacSha256Etm);
        setPrivate(transport, '_decryptCipher', decryptCipher);
        setPrivate(transport, '_remoteMac', remoteMac);
        setSequenceValue(transport, '_remotePacketSN', 5);

        // Simulate rekey negotiation overwriting _serverMacType BEFORE NEWKEYS!
        setPrivate(transport, '_serverMacType', nextServerMac);

        // Build a valid incoming ETM packet for seq=5 under the OLD active keys.
        final payload = _utf8('packet-before-newkeys');
        final padLen = 16 - ((payload.length + 1) % 16);
        final adjPad = padLen < 4 ? padLen + 16 : padLen;
        final packetLen = 1 + payload.length + adjPad;
        final plainBody = Uint8List(packetLen);
        plainBody[0] = adjPad;
        plainBody.setRange(1, 1 + payload.length, payload);
        fillRandomBytes(plainBody, 1 + payload.length, adjPad);

        final encryptCipher = SSHCipherType.aes128ctr
            .createCipher(cipherKey, cipherIv, forEncryption: true);
        final encBody = encryptCipher.processAll(plainBody);

        final len4 = Uint8List(4);
        ByteData.sublistView(len4).setUint32(0, packetLen);
        final seq4 = Uint8List(4);
        ByteData.sublistView(seq4).setUint32(0, 5);

        final macCalc = _pureHmacSha256(macKey);
        macCalc.updateAll(seq4);
        macCalc.updateAll(len4);
        macCalc.updateAll(encBody);
        final macBytes = macCalc.finish();

        final buf = getPrivate<ChunkBuffer>(transport, '_buffer');
        buf.add(len4);
        buf.add(encBody);
        buf.add(macBytes);

        // Before the fix, _verifyPacketMac read _serverMacType! and threw
        // SSHPacketError('MAC algorithm mismatch') or a null-check error.
        final consumed =
            invokePrivate(transport, '_consumeEncryptedPacket') as Uint8List?;
        expect(
          consumed,
          payload,
          reason: 'rekey nextServerMac=$nextServerMac must not break active ETM',
        );

        await transport.close();
      }

      // Case B: Active remote MAC is non-ETM (hmacSha256) while rekey switched
      // _serverMacType to ETM (hmacSha256Etm) or null (AEAD).
      for (final nextServerMac in [SSHMacType.hmacSha256Etm, null]) {
        final sock = _CaptureSSHSocket();
        final transport = SSHTransport(sock, isServer: false);

        final decryptCipher = SSHCipherType.aes128ctr
            .createCipher(cipherKey, cipherIv, forEncryption: false);
        final remoteMac = _pureHmacSha256(macKey);

        setPrivate(transport, '_remoteCipherType', SSHCipherType.aes128ctr);
        setPrivate(transport, '_remoteMacType', SSHMacType.hmacSha256);
        setPrivate(transport, '_decryptCipher', decryptCipher);
        setPrivate(transport, '_remoteMac', remoteMac);
        setSequenceValue(transport, '_remotePacketSN', 9);
        setPrivate(transport, '_serverMacType', nextServerMac);

        final payload = _utf8('std-mac-before-rekey-newkeys');
        final packet = SSHPacket.pack(payload, align: 16);
        final encryptCipher = SSHCipherType.aes128ctr
            .createCipher(cipherKey, cipherIv, forEncryption: true);
        final encPacket = encryptCipher.processAll(packet);

        final seq4 = Uint8List(4);
        ByteData.sublistView(seq4).setUint32(0, 9);
        final macCalc = _pureHmacSha256(macKey);
        macCalc.updateAll(seq4);
        macCalc.updateAll(packet);
        final macBytes = macCalc.finish();

        final buf = getPrivate<ChunkBuffer>(transport, '_buffer');
        buf.add(encPacket);
        buf.add(macBytes);

        final consumed =
            invokePrivate(transport, '_consumeEncryptedPacket') as Uint8List?;
        expect(
          consumed,
          payload,
          reason:
              'rekey nextServerMac=$nextServerMac must not break active non-ETM',
        );

        await transport.close();
      }
    });
  });

  group('v3.1 reconciliation hardening (FFI bounds, disposal & backpressure)',
      () {
    test('NativeAesGcmHandle validates paddingLength, nonce, and disposed decrypt',
        () {
      if (!NativeSshCrypto.isAvailable) return;
      final key = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
      final nonce = Uint8List.fromList(List<int>.generate(12, (i) => i + 10));
      final payload = _utf8('gcm-bounds-check');
      final handle = NativeSshCrypto.createAesGcm(key)!;

      expect(
        () => handle.encryptSshPacket(
          nonce: nonce,
          payload: payload,
          paddingLength: 256,
          fillPadding: (buf, off, len) {},
        ),
        throwsA(isA<RangeError>()),
      );
      expect(
        () => handle.encryptSshPacket(
          nonce: nonce,
          payload: payload,
          paddingLength: -1,
          fillPadding: (buf, off, len) {},
        ),
        throwsA(isA<RangeError>()),
      );
      expect(
        () => handle.encryptSshPacket(
          nonce: Uint8List(0),
          payload: payload,
          paddingLength: 4,
          fillPadding: (buf, off, len) {},
        ),
        throwsA(isA<ArgumentError>()),
      );

      handle.dispose();
      // Must throw StateError even when encryptedInput is shorter than 16 bytes!
      expect(
        () => handle.decryptSshPacket(
          nonce: nonce,
          aad: Uint8List(4),
          encryptedInput: Uint8List(4),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test(
        'NativeChaChaHandle & NativeAesCtrCipher validate paddingLength and sequenceNumber',
        () {
      if (!NativeSshCrypto.isAvailable) return;
      final chachaKey = Uint8List.fromList(List<int>.generate(64, (i) => i));
      final chacha = NativeSshCrypto.createChaCha20Poly1305(chachaKey)!;
      try {
        expect(
          () => chacha.encryptSshPacket(
            payload: _utf8('hi'),
            paddingLength: 256,
            sequenceNumber: 1,
            fillPadding: (buf, off, len) {},
          ),
          throwsA(isA<RangeError>()),
        );
        expect(
          () => chacha.encryptSshPacket(
            payload: _utf8('hi'),
            paddingLength: 4,
            sequenceNumber: -1,
            fillPadding: (buf, off, len) {},
          ),
          throwsA(isA<RangeError>()),
        );
        expect(
          () => chacha.encryptSshPacket(
            payload: _utf8('hi'),
            paddingLength: 4,
            sequenceNumber: 0x100000000,
            fillPadding: (buf, off, len) {},
          ),
          throwsA(isA<RangeError>()),
        );
      } finally {
        chacha.dispose();
      }

      if (NativeSshCrypto.hasFusedEtm) {
        final key = Uint8List.fromList(List<int>.generate(16, (i) => i));
        final iv = Uint8List.fromList(List<int>.generate(16, (i) => i + 16));
        final macKey = Uint8List.fromList(List<int>.generate(32, (i) => i));
        final ctr = NativeSshCrypto.createAesCtrCipher(key, iv)!;
        final mac = NativeSshCrypto.createHmacSha256(macKey)!;
        try {
          expect(
            () => ctr.encryptSshEtmPacket(
              mac: mac,
              sequenceNumber: 0,
              payload: _utf8('hi'),
              paddingLength: 256,
              fillPadding: (buf, off, len) {},
            ),
            throwsA(isA<RangeError>()),
          );
          expect(
            () => ctr.encryptSshEtmPacket(
              mac: mac,
              sequenceNumber: -1,
              payload: _utf8('hi'),
              paddingLength: 4,
              fillPadding: (buf, off, len) {},
            ),
            throwsA(isA<RangeError>()),
          );
          expect(
            () => ctr.encryptEtmInPlace(
              mac: mac,
              sequenceNumber: -1,
              packet: Uint8List(4 + 16 + 32),
              packetLength: 16,
            ),
            throwsA(isA<RangeError>()),
          );
          expect(
            () => ctr.decryptEtm(
              mac: mac,
              sequenceNumber: -1,
              packetWithLength: Uint8List(4 + 16),
              actualMac: Uint8List(32),
            ),
            throwsA(isA<RangeError>()),
          );
        } finally {
          ctr.dispose();
          mac.dispose();
        }
      }
    });

    test('NativeSshCrypto.x25519SharedSecret throws NativeX25519LowOrderError on low-order point',
        () {
      if (!NativeSshCrypto.hasX25519) return;
      final priv = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
      final zeroPeer = Uint8List(32);
      expect(
        () => NativeSshCrypto.x25519SharedSecret(priv, zeroPeer),
        throwsA(isA<NativeX25519LowOrderError>()),
      );
    });

    test('SSHForwardChannel.waitForWritable blocks when remote window is 0 and resumes on WINDOW_ADJUST',
        () async {
      final sent = <SSHMessage>[];
      final controller = SSHChannelController(
        localId: 1,
        localMaximumPacketSize: 32 * 1024,
        localInitialWindowSize: 256 * 1024,
        remoteId: 7,
        remoteMaximumPacketSize: 32 * 1024,
        remoteInitialWindowSize: 0,
        sendMessage: sent.add,
      );
      final forward = SSHForwardChannel(controller.channel);

      // Push two chunks totaling 300 KiB > 256 KiB while remote window is 0.
      forward.sink.add(Uint8List(150 * 1024));
      forward.sink.add(Uint8List(150 * 1024));

      var resumed = false;
      final waitFuture =
          forward.waitForWritable(maxBufferedBytes: 256 * 1024).then((_) {
        resumed = true;
      });

      // Must remain suspended while remote window stays 0.
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(resumed, isFalse);
      expect(sent.whereType<SSH_Message_Channel_Data>(), isEmpty);
      expect(controller.bufferedUploadBytes, 300 * 1024);

      // Granting 32 KiB drops queued bytes to 268 KiB (still > 256 KiB).
      controller.handleMessage(
        SSH_Message_Channel_Window_Adjust(
          recipientChannel: 1,
          bytesToAdd: 32 * 1024,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(resumed, isFalse);
      expect(controller.bufferedUploadBytes, 268 * 1024);

      // Granting 32 KiB more drops queued bytes to 236 KiB <= 256 KiB -> wakes!
      controller.handleMessage(
        SSH_Message_Channel_Window_Adjust(
          recipientChannel: 1,
          bytesToAdd: 32 * 1024,
        ),
      );
      await waitFuture.timeout(const Duration(seconds: 2));
      expect(resumed, isTrue);
      expect(controller.bufferedUploadBytes, 236 * 1024);

      // Closing channel wakes any waiter even when remote window is still 0.
      forward.sink.add(Uint8List(64 * 1024));
      var closedResumed = false;
      final closeWait =
          forward.waitForWritable(maxBufferedBytes: 256 * 1024).then((_) {
        closedResumed = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(closedResumed, isFalse);

      forward.destroy();
      await closeWait.timeout(const Duration(seconds: 2));
      expect(closedResumed, isTrue);
      await forward.done.timeout(const Duration(seconds: 2));
    });
  });
}
