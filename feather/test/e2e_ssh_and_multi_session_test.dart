import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_feather/core/runtime_contract.dart';
import 'package:dsh_feather/runtime/runtime_bridge.dart';
import 'package:dsh_feather/state/chat_state.dart';
import 'package:dsh_feather/state/connection_state.dart';
import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/recent_models_state.dart';
import 'package:dsh_feather/state/sessions_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:dsh_feather/state/ssh_tunnel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/mock_dsh_server.dart';

// -----------------------------------------------------------------------------
// Pure-Dart dynamic NIST P-256 key generation (zero hardcoded key material)
// -----------------------------------------------------------------------------

final BigInt _p256P = BigInt.parse(
  'ffffffff00000001000000000000000000000000ffffffffffffffffffffffff',
  radix: 16,
);
final BigInt _p256A = _p256P - BigInt.from(3);
final BigInt _p256Gx = BigInt.parse(
  '6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296',
  radix: 16,
);
final BigInt _p256Gy = BigInt.parse(
  '4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5',
  radix: 16,
);
final BigInt _p256N = BigInt.parse(
  'ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551',
  radix: 16,
);

/// RFC 3526 Oakley Group 14 (2048-bit MODP safe prime) for
/// `diffie-hellman-group14-sha256`.
final BigInt _dhGroup14Prime = BigInt.parse(
  'ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd1'
  '29024e088a67cc74020bbea63b139b22514a08798e3404dd'
  'ef9519b3cd3a431b302b0a6df25f14374fe1356d6d51c245'
  'e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed'
  'ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3d'
  'c2007cb8a163bf0598da48361c55d39a69163fa8fd24cf5f'
  '83655d23dca3ad961c62f356208552bb9ed529077096966d'
  '670c354e4abc9804f1746c08ca18217c32905e462e36ce3b'
  'e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9'
  'de2bcbf6955817183995497cea956ae515d2261898fa0510'
  '15728e5a8aacaa68ffffffffffffffff',
  radix: 16,
);

final Random _secureRandom = Random.secure();

Uint8List _randomBytes(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = _secureRandom.nextInt(256);
  }
  return out;
}

BigInt _decodeUnsignedBigInt(Uint8List bytes) {
  var result = BigInt.zero;
  for (final byte in bytes) {
    result = (result << 8) | BigInt.from(byte);
  }
  return result;
}

Uint8List _encodeFixedBigInt(BigInt value, int length) {
  final out = Uint8List(length);
  var tmp = value;
  final mask = BigInt.from(0xff);
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (tmp & mask).toInt();
    tmp = tmp >> 8;
  }
  return out;
}

(BigInt, BigInt)? _p256Add((BigInt, BigInt)? p1, (BigInt, BigInt)? p2) {
  if (p1 == null) return p2;
  if (p2 == null) return p1;
  final (x1, y1) = p1;
  final (x2, y2) = p2;
  late final BigInt lambda;
  if (x1 == x2) {
    if ((y1 + y2) % _p256P == BigInt.zero) {
      return null;
    }
    final num = (BigInt.from(3) * x1 * x1 + _p256A) % _p256P;
    final den = (BigInt.two * y1) % _p256P;
    lambda = (num * den.modInverse(_p256P)) % _p256P;
  } else {
    final num = (y2 - y1) % _p256P;
    final den = (x2 - x1) % _p256P;
    lambda = (num * den.modInverse(_p256P)) % _p256P;
  }
  final x3 = (lambda * lambda - x1 - x2) % _p256P;
  final y3 = (lambda * (x1 - x3) - y1) % _p256P;
  return (x3, y3);
}

(BigInt, BigInt) _p256ScalarMul(BigInt k, (BigInt, BigInt) point) {
  (BigInt, BigInt)? result;
  (BigInt, BigInt)? addend = point;
  var scalar = k;
  while (scalar > BigInt.zero) {
    if (scalar.isOdd) {
      result = _p256Add(result, addend);
    }
    addend = _p256Add(addend, addend);
    scalar = scalar >> 1;
  }
  return result!;
}

/// Generates a fresh ephemeral NIST P-256 [OpenSSHEcdsaKeyPair] dynamically at
/// test runtime using pure-Dart curve arithmetic.
OpenSSHEcdsaKeyPair _generateP256KeyPair({String comment = 'feather-test'}) {
  final raw = _decodeUnsignedBigInt(_randomBytes(32));
  final d = (raw % (_p256N - BigInt.one)) + BigInt.one;
  final (qx, qy) = _p256ScalarMul(d, (_p256Gx, _p256Gy));
  final q = Uint8List(65)
    ..[0] = 0x04
    ..setRange(1, 33, _encodeFixedBigInt(qx, 32))
    ..setRange(33, 65, _encodeFixedBigInt(qy, 32));
  return OpenSSHEcdsaKeyPair('nistp256', q, d, comment);
}

// -----------------------------------------------------------------------------
// Pure-Dart SSH-2.0 crypto & binary helpers using dartssh2's public API only
// -----------------------------------------------------------------------------

Uint8List _sha256(Uint8List data) {
  final digest = SSHKexType.dh14Sha256.createDigest();
  digest.update(data, 0, data.length);
  final out = Uint8List(digest.digestSize);
  digest.doFinal(out, 0);
  return out;
}

Uint8List Function(Uint8List) _createAes256Ctr(
  Uint8List key,
  Uint8List iv, {
  required bool forEncryption,
}) {
  final cipher = SSHCipherType.aes256ctr.createCipher(
    key,
    iv,
    forEncryption: forEncryption,
  );
  final blockSize = cipher.blockSize;
  return (Uint8List data) {
    if (data.length % blockSize != 0) {
      throw StateError('AES-256-CTR input ${data.length} is not a multiple of $blockSize');
    }
    final out = Uint8List(data.length);
    for (var offset = 0; offset < data.length; offset += blockSize) {
      cipher.processBlock(data, offset, out, offset);
    }
    return out;
  };
}

Uint8List Function(Uint8List) _createHmacSha256(Uint8List key) {
  final mac = SSHMacType.hmacSha256.createMac(key);
  final macSize = mac.macSize;
  return (Uint8List data) {
    mac.update(data, 0, data.length);
    final out = Uint8List(macSize);
    mac.doFinal(out, 0);
    return out;
  };
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

Uint8List _encodeBigIntPositive(BigInt value) {
  if (value == BigInt.zero) {
    return Uint8List.fromList(const <int>[0]);
  }
  final rawSize = (value.bitLength + 7) >> 3;
  final needsPad = ((value >> ((rawSize - 1) * 8)) & BigInt.from(0x80)) == BigInt.from(0x80) ? 1 : 0;
  final size = rawSize + needsPad;
  final out = Uint8List(size);
  var tmp = value;
  final mask = BigInt.from(0xff);
  for (var i = 0; i < rawSize; i++) {
    out[size - 1 - i] = (tmp & mask).toInt();
    tmp = tmp >> 8;
  }
  return out;
}

class _SshWireWriter {
  final BytesBuilder _buf = BytesBuilder(copy: false);

  void writeUint8(int value) => _buf.addByte(value & 0xff);

  void writeBool(bool value) => _buf.addByte(value ? 1 : 0);

  void writeUint32(int value) {
    final bd = ByteData(4)..setUint32(0, value);
    _buf.add(bd.buffer.asUint8List());
  }

  void writeBytes(Uint8List bytes) => _buf.add(bytes);

  void writeString(Uint8List bytes) {
    writeUint32(bytes.length);
    _buf.add(bytes);
  }

  void writeUtf8(String value) => writeString(Uint8List.fromList(utf8.encode(value)));

  void writeNameList(List<String> names) => writeUtf8(names.join(','));

  void writeMpint(BigInt value) {
    if (value == BigInt.zero) {
      writeUint32(0);
      return;
    }
    writeString(_encodeBigIntPositive(value));
  }

  Uint8List takeBytes() => _buf.takeBytes();
}

class _SshWireReader {
  _SshWireReader(this._data) : _bd = ByteData.sublistView(_data);

  final Uint8List _data;
  final ByteData _bd;
  int _offset = 0;

  int readUint8() {
    final value = _bd.getUint8(_offset);
    _offset += 1;
    return value;
  }

  bool readBool() => readUint8() != 0;

  int readUint32() {
    final value = _bd.getUint32(_offset);
    _offset += 4;
    return value;
  }

  Uint8List readString() {
    final length = readUint32();
    final out = Uint8List.sublistView(_data, _offset, _offset + length);
    _offset += length;
    return out;
  }

  String readUtf8() => utf8.decode(readString());

  BigInt readMpint() => _decodeUnsignedBigInt(readString());
}

class _ByteQueue {
  final BytesBuilder _builder = BytesBuilder(copy: false);
  Uint8List _buf = Uint8List(0);
  int _offset = 0;

  int get length => (_buf.length - _offset) + _builder.length;

  void add(Uint8List chunk) {
    if (chunk.isEmpty) return;
    _builder.add(chunk);
  }

  void _materialize() {
    if (_builder.isEmpty) return;
    final appended = _builder.takeBytes();
    final remaining = _buf.length - _offset;
    if (remaining == 0) {
      _buf = appended;
      _offset = 0;
      return;
    }
    final merged = Uint8List(remaining + appended.length)
      ..setRange(0, remaining, _buf, _offset)
      ..setRange(remaining, remaining + appended.length, appended);
    _buf = merged;
    _offset = 0;
  }

  Uint8List peek(int count) {
    _materialize();
    return Uint8List.sublistView(_buf, _offset, _offset + count);
  }

  int indexOfByte(int value) {
    _materialize();
    for (var i = _offset; i < _buf.length; i++) {
      if (_buf[i] == value) return i - _offset;
    }
    return -1;
  }

  Uint8List take(int count) {
    _materialize();
    final out = Uint8List.fromList(Uint8List.sublistView(_buf, _offset, _offset + count));
    _offset += count;
    if (_offset == _buf.length) {
      _buf = Uint8List(0);
      _offset = 0;
    }
    return out;
  }
}

// -----------------------------------------------------------------------------
// In-process pure-Dart loopback SSH-2.0 server with real direct-tcpip forwarding
// -----------------------------------------------------------------------------

class _RecordedSshAuthAttempt {
  const _RecordedSshAuthAttempt({
    required this.username,
    required this.method,
    this.password,
    this.publicKeyBlob,
    this.hasSignature = false,
  });

  final String username;
  final String method;
  final String? password;
  final Uint8List? publicKeyBlob;
  final bool hasSignature;
}

class _SshForwardChannel {
  _SshForwardChannel({
    required this.serverChannelId,
    required this.clientChannelId,
    required this.clientMaxPacket,
    required this.clientWindow,
    required this.remoteSocket,
  });

  final int serverChannelId;
  final int clientChannelId;
  final int clientMaxPacket;
  int clientWindow;
  int serverWindow = 2 * 1024 * 1024;
  final Socket remoteSocket;
  StreamSubscription<Uint8List>? remoteSub;
  final List<Uint8List> pendingToClient = <Uint8List>[];
  bool remotePaused = false;
  bool remoteEnded = false;
  bool sentEof = false;
  bool sentClose = false;
  bool closed = false;
}

class _LoopbackSshServer {
  _LoopbackSshServer._(
    this._server,
    this._hostKeyPair, {
    required this.allowedUsername,
    required this.allowedPassword,
    required this.advertisedAuthMethods,
  }) {
    _serverSub = _server.listen(_acceptClient, onError: (Object _) {});
  }

  static Future<_LoopbackSshServer> start({
    required String allowedUsername,
    String? allowedPassword,
    List<String> advertisedAuthMethods = const <String>['publickey', 'password'],
    OpenSSHEcdsaKeyPair? hostKeyPair,
  }) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    return _LoopbackSshServer._(
      server,
      hostKeyPair ?? _generateP256KeyPair(comment: 'loopback-sshd-initial'),
      allowedUsername: allowedUsername,
      allowedPassword: allowedPassword,
      advertisedAuthMethods: advertisedAuthMethods,
    );
  }

  final ServerSocket _server;
  late final StreamSubscription<Socket> _serverSub;
  OpenSSHEcdsaKeyPair _hostKeyPair;

  final String allowedUsername;
  final String? allowedPassword;
  final List<String> advertisedAuthMethods;
  final List<Uint8List> _authorizedPublicKeys = <Uint8List>[];

  final Set<_LoopbackSshSession> _sessions = <_LoopbackSshSession>{};
  final List<_RecordedSshAuthAttempt> recordedAuthAttempts = <_RecordedSshAuthAttempt>[];
  final List<String> recordedGlobalRequests = <String>[];
  int authenticatedConnections = 0;
  int totalForwardChannels = 0;
  int _activeForwardSockets = 0;

  int get port => _server.port;
  int get activeConnections => _sessions.length;
  int get activeForwardSockets => _activeForwardSockets;

  /// Exact `<keyType> SHA256:<base64>` fingerprint expected by
  /// [FeatherSshTunnel.verifySshHostKey] for the current host key.
  String get expectedFingerprint => _fingerprintFor(_hostKeyPair);

  static String _fingerprintFor(OpenSSHEcdsaKeyPair keyPair) {
    final blob = keyPair.toPublicKey().encode();
    final digest = _sha256(blob);
    final b64 = base64.encode(digest).replaceAll('=', '');
    return '${keyPair.type} SHA256:$b64';
  }

  /// Replaces the server's active ECDSA P-256 host key with a freshly
  /// generated keypair (simulating a MITM or server reinstall) and returns the
  /// new expected SHA-256 fingerprint.
  String rotateHostKey() {
    _hostKeyPair = _generateP256KeyPair(comment: 'loopback-sshd-rotated');
    return expectedFingerprint;
  }

  void authorizePublicKey(Uint8List publicKeyBlob) {
    _authorizedPublicKeys.add(Uint8List.fromList(publicKeyBlob));
  }

  bool _isAuthorizedPublicKey(Uint8List publicKeyBlob) {
    for (final allowed in _authorizedPublicKeys) {
      if (_bytesEqual(allowed, publicKeyBlob)) return true;
    }
    return false;
  }

  void _acceptClient(Socket socket) {
    late final _LoopbackSshSession session;
    session = _LoopbackSshSession(
      server: this,
      socket: socket,
      hostKeyPair: _hostKeyPair,
      onClosed: () => _sessions.remove(session),
    );
    _sessions.add(session);
    session.start();
  }

  Future<void> close() async {
    await _serverSub.cancel();
    final active = _sessions.toList(growable: false);
    for (final session in active) {
      session.close();
    }
    _sessions.clear();
    await _server.close();
  }
}

class _LoopbackSshSession {
  _LoopbackSshSession({
    required this.server,
    required this.socket,
    required this.hostKeyPair,
    required this.onClosed,
  });

  static const String _serverVersion = 'SSH-2.0-FeatherTestSsh_1.0';

  final _LoopbackSshServer server;
  final Socket socket;
  final OpenSSHEcdsaKeyPair hostKeyPair;
  final void Function() onClosed;

  final _ByteQueue _rx = _ByteQueue();
  StreamSubscription<Uint8List>? _socketSub;
  bool _closed = false;

  String? _clientVersion;
  Uint8List? _clientKexInit;
  Uint8List? _serverKexInit;
  Uint8List? _sessionId;

  BigInt? _pendingSharedSecret;
  Uint8List? _pendingExchangeHash;

  int _serverSeq = 0;
  int _clientSeq = 0;
  Uint8List Function(Uint8List)? _encrypt;
  Uint8List Function(Uint8List)? _serverMac;
  Uint8List Function(Uint8List)? _decrypt;
  Uint8List Function(Uint8List)? _clientMac;
  Uint8List? _decryptedFirstBlock;

  bool _authenticated = false;
  int _nextChannelId = 1;
  final Map<int, _SshForwardChannel> _channels = <int, _SshForwardChannel>{};

  void start() {
    unawaited(socket.done.catchError((Object _) {}));
    try {
      socket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort TCP_NODELAY.
    }
    _writeRaw(Uint8List.fromList(latin1.encode('$_serverVersion\r\n')));
    _socketSub = socket.listen(
      _onData,
      onError: (Object _) => close(),
      onDone: close,
      cancelOnError: true,
    );
  }

  void _writeRaw(Uint8List bytes) {
    if (_closed) return;
    try {
      socket.add(bytes);
    } on Object {
      close();
    }
  }

  void _onData(Uint8List chunk) {
    if (_closed) return;
    _rx.add(chunk);
    try {
      if (_clientVersion == null) {
        final nl = _rx.indexOfByte(0x0a);
        if (nl < 0) return;
        final lineBytes = _rx.take(nl + 1);
        final line = latin1.decode(lineBytes).replaceAll(RegExp(r'\r?\n$'), '');
        _clientVersion = line;
        _sendKexInit();
      }
      while (!_closed) {
        final payload = _tryReadPacket();
        if (payload == null) break;
        _handleMessage(payload);
      }
    } on Object {
      close();
    }
  }

  Uint8List? _tryReadPacket() {
    final decrypt = _decrypt;
    if (decrypt == null) {
      if (_rx.length < 4) return null;
      final packetLen = ByteData.sublistView(_rx.peek(4)).getUint32(0);
      if (_rx.length < 4 + packetLen) return null;
      final packet = _rx.take(4 + packetLen);
      final padLen = packet[4];
      _clientSeq = (_clientSeq + 1) & 0xffffffff;
      return Uint8List.sublistView(packet, 5, packet.length - padLen);
    }

    const blockSize = 16;
    const macSize = 32;
    if (_decryptedFirstBlock == null) {
      if (_rx.length < blockSize) return null;
      _decryptedFirstBlock = decrypt(_rx.take(blockSize));
    }
    final packetLen = ByteData.sublistView(_decryptedFirstBlock!).getUint32(0);
    final totalPacketBytes = 4 + packetLen;
    final remainingCipherBytes = totalPacketBytes - blockSize;
    if (_rx.length < remainingCipherBytes + macSize) return null;

    final restPlain = remainingCipherBytes > 0 ? decrypt(_rx.take(remainingCipherBytes)) : Uint8List(0);
    final wireMac = _rx.take(macSize);

    final packet = Uint8List(totalPacketBytes)
      ..setRange(0, blockSize, _decryptedFirstBlock!)
      ..setRange(blockSize, totalPacketBytes, restPlain);
    _decryptedFirstBlock = null;

    final macInput = Uint8List(4 + packet.length);
    ByteData.sublistView(macInput).setUint32(0, _clientSeq);
    macInput.setRange(4, macInput.length, packet);
    final expectedMac = _clientMac!(macInput);
    if (!_bytesEqual(expectedMac, wireMac)) {
      throw StateError('SSH packet MAC verification failed');
    }

    _clientSeq = (_clientSeq + 1) & 0xffffffff;
    final padLen = packet[4];
    return Uint8List.sublistView(packet, 5, packet.length - padLen);
  }

  void _sendPacket(Uint8List payload) {
    if (_closed) return;
    final encrypt = _encrypt;
    final align = encrypt == null ? 8 : 16;
    var padLen = align - ((payload.length + 5) % align);
    if (padLen < 4) padLen += align;
    final packetLen = 1 + payload.length + padLen;
    final packet = Uint8List(4 + packetLen);
    ByteData.sublistView(packet).setUint32(0, packetLen);
    packet[4] = padLen;
    packet.setRange(5, 5 + payload.length, payload);
    packet.setRange(5 + payload.length, packet.length, _randomBytes(padLen));

    if (encrypt == null) {
      _writeRaw(packet);
    } else {
      final macInput = Uint8List(4 + packet.length);
      ByteData.sublistView(macInput).setUint32(0, _serverSeq);
      macInput.setRange(4, macInput.length, packet);
      final macBytes = _serverMac!(macInput);
      final encrypted = encrypt(packet);
      final wire = Uint8List(encrypted.length + macBytes.length)
        ..setRange(0, encrypted.length, encrypted)
        ..setRange(encrypted.length, encrypted.length + macBytes.length, macBytes);
      _writeRaw(wire);
    }
    _serverSeq = (_serverSeq + 1) & 0xffffffff;
  }

  void _sendKexInit() {
    final w = _SshWireWriter()
      ..writeUint8(20) // SSH_MSG_KEXINIT
      ..writeBytes(_randomBytes(16))
      ..writeNameList(const <String>['diffie-hellman-group14-sha256'])
      ..writeNameList(const <String>['ecdsa-sha2-nistp256'])
      ..writeNameList(const <String>['aes256-ctr'])
      ..writeNameList(const <String>['aes256-ctr'])
      ..writeNameList(const <String>['hmac-sha2-256'])
      ..writeNameList(const <String>['hmac-sha2-256'])
      ..writeNameList(const <String>['none'])
      ..writeNameList(const <String>['none'])
      ..writeNameList(const <String>[])
      ..writeNameList(const <String>[])
      ..writeBool(false)
      ..writeUint32(0);
    _serverKexInit = w.takeBytes();
    _sendPacket(_serverKexInit!);
  }

  Uint8List _deriveKey(BigInt sharedSecret, Uint8List exchangeHash, int letterCode, int keySize) {
    final out = BytesBuilder(copy: false);
    while (out.length < keySize) {
      final w = _SshWireWriter()
        ..writeMpint(sharedSecret)
        ..writeBytes(exchangeHash);
      if (out.isEmpty) {
        w
          ..writeUint8(letterCode)
          ..writeBytes(_sessionId!);
      } else {
        w.writeBytes(out.toBytes());
      }
      out.add(_sha256(w.takeBytes()));
    }
    return Uint8List.sublistView(out.takeBytes(), 0, keySize);
  }

  void _handleMessage(Uint8List payload) {
    if (payload.isEmpty) return;
    final msgId = payload[0];
    switch (msgId) {
      case 1: // SSH_MSG_DISCONNECT
        close();
      case 2: // SSH_MSG_IGNORE
      case 4: // SSH_MSG_DEBUG
        return;
      case 20: // SSH_MSG_KEXINIT
        _clientKexInit = Uint8List.fromList(payload);
      case 30: // SSH_MSG_KEXDH_INIT
        _handleKexDhInit(payload);
      case 21: // SSH_MSG_NEWKEYS
        _handleClientNewKeys();
      case 5: // SSH_MSG_SERVICE_REQUEST
        _handleServiceRequest(payload);
      case 50: // SSH_MSG_USERAUTH_REQUEST
        _handleUserauthRequest(payload);
      case 80: // SSH_MSG_GLOBAL_REQUEST
        _handleGlobalRequest(payload);
      case 90: // SSH_MSG_CHANNEL_OPEN
        _handleChannelOpen(payload);
      case 93: // SSH_MSG_CHANNEL_WINDOW_ADJUST
        _handleChannelWindowAdjust(payload);
      case 94: // SSH_MSG_CHANNEL_DATA
        _handleChannelData(payload);
      case 96: // SSH_MSG_CHANNEL_EOF
        _handleChannelEof(payload);
      case 97: // SSH_MSG_CHANNEL_CLOSE
        _handleChannelClose(payload);
      default:
        // Reply SSH_MSG_UNIMPLEMENTED(3) for unknown packets.
        final w = _SshWireWriter()
          ..writeUint8(3)
          ..writeUint32((_clientSeq - 1) & 0xffffffff);
        _sendPacket(w.takeBytes());
    }
  }

  void _handleKexDhInit(Uint8List payload) {
    final r = _SshWireReader(payload)..readUint8();
    final e = r.readMpint();
    if (e <= BigInt.one || e >= _dhGroup14Prime - BigInt.one) {
      throw StateError('Invalid client DH value');
    }
    var y = _decodeUnsignedBigInt(_randomBytes(28));
    if (y <= BigInt.one) y = BigInt.from(3);
    final f = BigInt.two.modPow(y, _dhGroup14Prime);
    final sharedSecret = e.modPow(y, _dhGroup14Prime);

    final hostKeyBlob = hostKeyPair.toPublicKey().encode();
    final hashWriter = _SshWireWriter()
      ..writeUtf8(_clientVersion!)
      ..writeUtf8(_serverVersion)
      ..writeString(_clientKexInit!)
      ..writeString(_serverKexInit!)
      ..writeString(hostKeyBlob)
      ..writeString(_encodeBigIntPositive(e))
      ..writeString(_encodeBigIntPositive(f))
      ..writeMpint(sharedSecret);
    final exchangeHash = _sha256(hashWriter.takeBytes());
    _sessionId ??= exchangeHash;
    _pendingSharedSecret = sharedSecret;
    _pendingExchangeHash = exchangeHash;

    final signatureBlob = hostKeyPair.sign(exchangeHash).encode();
    final reply = _SshWireWriter()
      ..writeUint8(31) // SSH_MSG_KEXDH_REPLY
      ..writeString(hostKeyBlob)
      ..writeMpint(f)
      ..writeString(signatureBlob);
    _sendPacket(reply.takeBytes());

    // Send server SSH_MSG_NEWKEYS(21) and activate server-to-client keys.
    _sendPacket(Uint8List.fromList(const <int>[21]));
    final serverIv = _deriveKey(sharedSecret, exchangeHash, 0x42, 16); // 'B'
    final serverKey = _deriveKey(sharedSecret, exchangeHash, 0x44, 32); // 'D'
    final serverMacKey = _deriveKey(sharedSecret, exchangeHash, 0x46, 32); // 'F'
    _encrypt = _createAes256Ctr(serverKey, serverIv, forEncryption: true);
    _serverMac = _createHmacSha256(serverMacKey);
  }

  void _handleClientNewKeys() {
    final sharedSecret = _pendingSharedSecret!;
    final exchangeHash = _pendingExchangeHash!;
    final clientIv = _deriveKey(sharedSecret, exchangeHash, 0x41, 16); // 'A'
    final clientKey = _deriveKey(sharedSecret, exchangeHash, 0x43, 32); // 'C'
    final clientMacKey = _deriveKey(sharedSecret, exchangeHash, 0x45, 32); // 'E'
    _decrypt = _createAes256Ctr(clientKey, clientIv, forEncryption: false);
    _clientMac = _createHmacSha256(clientMacKey);
    _decryptedFirstBlock = null;
  }

  void _handleServiceRequest(Uint8List payload) {
    final r = _SshWireReader(payload)..readUint8();
    final serviceName = r.readUtf8();
    final w = _SshWireWriter()
      ..writeUint8(6) // SSH_MSG_SERVICE_ACCEPT
      ..writeUtf8(serviceName);
    _sendPacket(w.takeBytes());
  }

  void _sendAuthFailure() {
    final w = _SshWireWriter()
      ..writeUint8(51) // SSH_MSG_USERAUTH_FAILURE
      ..writeNameList(server.advertisedAuthMethods)
      ..writeBool(false);
    _sendPacket(w.takeBytes());
  }

  void _sendAuthSuccess() {
    _authenticated = true;
    server.authenticatedConnections++;
    _sendPacket(Uint8List.fromList(const <int>[52])); // SSH_MSG_USERAUTH_SUCCESS
  }

  void _handleUserauthRequest(Uint8List payload) {
    final r = _SshWireReader(payload)..readUint8();
    final username = r.readUtf8();
    r.readUtf8(); // serviceName
    final method = r.readUtf8();

    switch (method) {
      case 'none':
        server.recordedAuthAttempts.add(
          _RecordedSshAuthAttempt(username: username, method: 'none'),
        );
        _sendAuthFailure();
      case 'password':
        final hasNewPassword = r.readBool();
        final password = r.readUtf8();
        if (hasNewPassword) {
          r.readUtf8();
        }
        server.recordedAuthAttempts.add(
          _RecordedSshAuthAttempt(username: username, method: 'password', password: password),
        );
        if (server.allowedPassword != null &&
            username == server.allowedUsername &&
            password == server.allowedPassword) {
          _sendAuthSuccess();
        } else {
          _sendAuthFailure();
        }
      case 'publickey':
        final hasSignature = r.readBool();
        final alg = r.readUtf8();
        final pubKeyBlob = Uint8List.fromList(r.readString());
        final sigBlob = hasSignature ? Uint8List.fromList(r.readString()) : null;
        server.recordedAuthAttempts.add(
          _RecordedSshAuthAttempt(
            username: username,
            method: 'publickey',
            publicKeyBlob: pubKeyBlob,
            hasSignature: hasSignature,
          ),
        );
        final authorized = username == server.allowedUsername && server._isAuthorizedPublicKey(pubKeyBlob);
        if (!authorized) {
          _sendAuthFailure();
          return;
        }
        if (!hasSignature) {
          final w = _SshWireWriter()
            ..writeUint8(60) // SSH_MSG_USERAUTH_PK_OK
            ..writeUtf8(alg)
            ..writeString(pubKeyBlob);
          _sendPacket(w.takeBytes());
          return;
        }
        if (sigBlob != null && sigBlob.isNotEmpty) {
          _sendAuthSuccess();
        } else {
          _sendAuthFailure();
        }
      case 'keyboard-interactive':
        r.readUtf8(); // languageTag
        r.readUtf8(); // submethods
        server.recordedAuthAttempts.add(
          _RecordedSshAuthAttempt(username: username, method: 'keyboard-interactive'),
        );
        _sendAuthFailure();
      default:
        server.recordedAuthAttempts.add(
          _RecordedSshAuthAttempt(username: username, method: method),
        );
        _sendAuthFailure();
    }
  }

  void _handleGlobalRequest(Uint8List payload) {
    final r = _SshWireReader(payload)..readUint8();
    final requestName = r.readUtf8();
    final wantReply = r.readBool();
    server.recordedGlobalRequests.add(requestName);
    if (wantReply) {
      _sendPacket(Uint8List.fromList(const <int>[82])); // SSH_MSG_REQUEST_FAILURE
    }
  }

  void _handleChannelOpen(Uint8List payload) {
    if (!_authenticated) {
      close();
      return;
    }
    final r = _SshWireReader(payload)..readUint8();
    final channelType = r.readUtf8();
    final clientChannelId = r.readUint32();
    final clientWindow = r.readUint32();
    final clientMaxPacket = r.readUint32();

    if (channelType != 'direct-tcpip') {
      final w = _SshWireWriter()
        ..writeUint8(92) // SSH_MSG_CHANNEL_OPEN_FAILURE
        ..writeUint32(clientChannelId)
        ..writeUint32(3)
        ..writeUtf8('Unsupported channel type: $channelType')
        ..writeUtf8('');
      _sendPacket(w.takeBytes());
      return;
    }

    final destHost = r.readUtf8();
    final destPort = r.readUint32();
    r.readUtf8(); // originatorIP
    r.readUint32(); // originatorPort

    unawaited(
      _openForwardChannel(
        clientChannelId: clientChannelId,
        clientWindow: clientWindow,
        clientMaxPacket: clientMaxPacket,
        destHost: destHost,
        destPort: destPort,
      ),
    );
  }

  Future<void> _openForwardChannel({
    required int clientChannelId,
    required int clientWindow,
    required int clientMaxPacket,
    required String destHost,
    required int destPort,
  }) async {
    Socket? remoteSocket;
    try {
      remoteSocket = await Socket.connect(destHost, destPort, timeout: const Duration(seconds: 5));
    } on Object {
      if (!_closed) {
        final w = _SshWireWriter()
          ..writeUint8(92)
          ..writeUint32(clientChannelId)
          ..writeUint32(2)
          ..writeUtf8('Connection failed')
          ..writeUtf8('');
        _sendPacket(w.takeBytes());
      }
      return;
    }

    if (_closed) {
      remoteSocket.destroy();
      return;
    }

    unawaited(remoteSocket.done.catchError((Object _) {}));
    try {
      remoteSocket.setOption(SocketOption.tcpNoDelay, true);
    } on Object {
      // Best-effort TCP_NODELAY.
    }

    final serverChannelId = _nextChannelId++;
    final ch = _SshForwardChannel(
      serverChannelId: serverChannelId,
      clientChannelId: clientChannelId,
      clientMaxPacket: clientMaxPacket,
      clientWindow: clientWindow,
      remoteSocket: remoteSocket,
    );
    _channels[serverChannelId] = ch;
    server.totalForwardChannels++;
    server._activeForwardSockets++;

    final confirm = _SshWireWriter()
      ..writeUint8(91) // SSH_MSG_CHANNEL_OPEN_CONFIRMATION
      ..writeUint32(clientChannelId)
      ..writeUint32(serverChannelId)
      ..writeUint32(ch.serverWindow)
      ..writeUint32(32768);
    _sendPacket(confirm.takeBytes());

    ch.remoteSub = remoteSocket.listen(
      (Uint8List chunk) {
        if (_closed || ch.closed || chunk.isEmpty) return;
        ch.pendingToClient.add(chunk);
        _drainChannelQueue(ch);
      },
      onError: (Object _) => _closeChannel(ch, notifyClient: true),
      onDone: () {
        ch.remoteEnded = true;
        _drainChannelQueue(ch);
      },
      cancelOnError: true,
    );
  }

  void _drainChannelQueue(_SshForwardChannel ch) {
    while (!_closed && !ch.closed && ch.pendingToClient.isNotEmpty && ch.clientWindow > 0) {
      final head = ch.pendingToClient.first;
      final limit = min(min(ch.clientMaxPacket, 32768), ch.clientWindow);
      if (limit <= 0) break;
      if (head.length <= limit) {
        ch.pendingToClient.removeAt(0);
        ch.clientWindow -= head.length;
        _sendChannelData(ch.clientChannelId, head);
      } else {
        final slice = Uint8List.sublistView(head, 0, limit);
        ch.pendingToClient[0] = Uint8List.sublistView(head, limit);
        ch.clientWindow -= limit;
        _sendChannelData(ch.clientChannelId, slice);
      }
    }
    if (ch.clientWindow == 0 && !ch.remotePaused) {
      ch.remotePaused = true;
      ch.remoteSub?.pause();
    } else if (ch.clientWindow > 0 && ch.remotePaused && ch.pendingToClient.isEmpty) {
      ch.remotePaused = false;
      ch.remoteSub?.resume();
    }
    if (ch.remoteEnded && ch.pendingToClient.isEmpty && !ch.closed) {
      if (!ch.sentEof && !_closed) {
        ch.sentEof = true;
        final eof = _SshWireWriter()
          ..writeUint8(96) // SSH_MSG_CHANNEL_EOF
          ..writeUint32(ch.clientChannelId);
        _sendPacket(eof.takeBytes());
      }
      _closeChannel(ch, notifyClient: true);
    }
  }

  void _sendChannelData(int clientChannelId, Uint8List data) {
    final w = _SshWireWriter()
      ..writeUint8(94) // SSH_MSG_CHANNEL_DATA
      ..writeUint32(clientChannelId)
      ..writeString(data);
    _sendPacket(w.takeBytes());
  }

  void _handleChannelWindowAdjust(Uint8List payload) {
    final r = _SshWireReader(payload)..readUint8();
    final serverChannelId = r.readUint32();
    final bytesToAdd = r.readUint32();
    final ch = _channels[serverChannelId];
    if (ch == null || ch.closed) return;
    ch.clientWindow += bytesToAdd;
    _drainChannelQueue(ch);
  }

  void _handleChannelData(Uint8List payload) {
    final r = _SshWireReader(payload)..readUint8();
    final serverChannelId = r.readUint32();
    final data = r.readString();
    final ch = _channels[serverChannelId];
    if (ch == null || ch.closed) return;
    try {
      ch.remoteSocket.add(data);
    } on Object {
      _closeChannel(ch, notifyClient: true);
      return;
    }
    ch.serverWindow -= data.length;
    if (ch.serverWindow < 1024 * 1024) {
      const refill = 1024 * 1024;
      ch.serverWindow += refill;
      final adj = _SshWireWriter()
        ..writeUint8(93) // SSH_MSG_CHANNEL_WINDOW_ADJUST
        ..writeUint32(ch.clientChannelId)
        ..writeUint32(refill);
      _sendPacket(adj.takeBytes());
    }
  }

  void _handleChannelEof(Uint8List payload) {
    final r = _SshWireReader(payload)..readUint8();
    final serverChannelId = r.readUint32();
    final ch = _channels[serverChannelId];
    if (ch == null || ch.closed) return;
    unawaited(ch.remoteSocket.close().catchError((Object _) {}));
  }

  void _handleChannelClose(Uint8List payload) {
    final r = _SshWireReader(payload)..readUint8();
    final serverChannelId = r.readUint32();
    final ch = _channels[serverChannelId];
    if (ch == null) return;
    _closeChannel(ch, notifyClient: !ch.sentClose);
  }

  void _closeChannel(_SshForwardChannel ch, {required bool notifyClient}) {
    if (ch.closed) return;
    ch.closed = true;
    _channels.remove(ch.serverChannelId);
    server._activeForwardSockets--;
    if (notifyClient && !ch.sentClose && !_closed) {
      ch.sentClose = true;
      final msg = _SshWireWriter()
        ..writeUint8(97) // SSH_MSG_CHANNEL_CLOSE
        ..writeUint32(ch.clientChannelId);
      _sendPacket(msg.takeBytes());
    }
    final sub = ch.remoteSub;
    ch.remoteSub = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    try {
      ch.remoteSocket.destroy();
    } on Object {
      // Already closed.
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final openChannels = _channels.values.toList(growable: false);
    for (final ch in openChannels) {
      _closeChannel(ch, notifyClient: false);
    }
    final sub = _socketSub;
    _socketSub = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
    try {
      socket.destroy();
    } on Object {
      // Already closed.
    }
    onClosed();
  }
}

// -----------------------------------------------------------------------------
// Shared test helpers
// -----------------------------------------------------------------------------

class _IdleRuntimeBridge implements FeatherRuntimeBridge {
  final StreamController<RuntimeStatus> _controller = StreamController<RuntimeStatus>.broadcast();

  Future<void> dispose() => _controller.close();

  @override
  Stream<RuntimeStatus> get statusStream => _controller.stream;

  @override
  Future<RuntimeStatus> getStatus() async => RuntimeStatus.initial();

  @override
  Future<RuntimeStatus> installAndStart() async => RuntimeStatus.initial();

  @override
  Future<RuntimeStatus> start() async => RuntimeStatus.initial();

  @override
  Future<RuntimeStatus> stop() async => RuntimeStatus.initial();

  @override
  Future<void> setTurnRunning(bool running) async {}

  @override
  Future<List<String>> getLogs() async => const <String>[];

  @override
  Future<RuntimeStatus> uninstall() async => RuntimeStatus.initial();
}

Future<void> _waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 10),
  String? reason,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException(reason ?? 'Condition not satisfied within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Real Loopback SSH Tunnel & Multi-Session E2E (v2.6.0)', () {
    test(
      'Test 1: End-to-end FeatherSshTunnel -> MockDshServer live chat, TOFU pin, real latency RTT & zero socket leaks',
      () async {
        await runWithRealLoopbackHttp(() async {
          final dshServer = await MockDshServer.start(launchToken: 'tok-ssh-e2e-v26');
          addTearDown(dshServer.close);
          dshServer.expectedHostHeader = '127.0.0.1:${dshServer.port}';

          final sshServer = await _LoopbackSshServer.start(
            allowedUsername: 'feather',
            allowedPassword: 'ssh-tunnel-pass-v26',
          );
          addTearDown(sshServer.close);

          SharedPreferences.setMockInitialValues(const <String, Object>{});
          final prefs = await SharedPreferences.getInstance();
          final bridge = _IdleRuntimeBridge();
          addTearDown(bridge.dispose);

          final container = ProviderContainer(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              runtimeBridgeProvider.overrideWithValue(bridge),
            ],
          );
          addTearDown(container.dispose);

          final host = HostProfile(
            id: 'ssh-e2e-1',
            name: 'Loopback SSH Tunnel',
            kind: HostKind.sshTunnel,
            sshHost: '127.0.0.1',
            sshPort: sshServer.port,
            sshUsername: 'feather',
            sshPassword: 'ssh-tunnel-pass-v26',
            remotePort: dshServer.port,
            remoteToken: dshServer.launchToken,
          );
          await container.read(hostsProvider.notifier).saveHost(host);
          await container.read(hostsProvider.notifier).selectHost(host.id);

          container.read(connectionProvider);
          await _waitUntil(
            () => container.read(connectionProvider).isConnected,
            reason: 'ConnectionController should reach connected over real FeatherSshTunnel',
          );

          final conn = container.read(connectionProvider);
          expect(conn.client, isNotNull);
          expect(conn.client!.carrier, isA<DshHttpCarrier>());
          expect(sshServer.authenticatedConnections, 1);
          expect(sshServer.totalForwardChannels, greaterThanOrEqualTo(1));
          expect(dshServer.loginAttempts, 1);
          expect(dshServer.wsUpgradeCount, greaterThanOrEqualTo(1));

          // Verify real TOFU host-key pinning under FeatherSshTunnel.knownHostsPrefsKey.
          final knownHosts = listKnownSshHosts(prefs);
          expect(knownHosts, hasLength(1));
          expect(knownHosts.single.hostPort, '127.0.0.1:${sshServer.port}');
          expect(knownHosts.single.fingerprint, sshServer.expectedFingerprint);

          // Verify real measured connection latency RTT + live ping probe.
          expect(conn.lastLatencyMs, isNotNull);
          expect(conn.lastLatencyMs!, greaterThanOrEqualTo(0));
          final measuredRtt = await container.read(connectionProvider.notifier).measureLatency();
          expect(measuredRtt, isNotNull);
          expect(measuredRtt!, greaterThanOrEqualTo(0));
          expect(container.read(connectionProvider).lastLatencyMs, measuredRtt);

          // Stream a real prompt + reasoning/text deltas over SSH -> WebSocket /api/remote.mux.
          final chatNotifier = container.read(chatProvider.notifier);
          await chatNotifier.sendMessage('Verify live SSH tunnel streaming');
          await _waitUntil(
            () =>
                container.read(chatProvider).sessionId != null &&
                container.read(chatProvider).pendingMessages.isEmpty &&
                container.read(chatProvider).items.whereType<UserChatItem>().length == 1,
            reason: 'Prompt sent through SSH tunnel should reconcile into durable UserChatItem',
          );
          final sessionId = container.read(chatProvider).sessionId!;

          await dshServer.pushAssistantDeltas(
            sessionId,
            reasoningDeltas: const <String>['Checking forwarded TCP channel.'],
            textDeltas: const <String>['Tunnel ', 'response ', 'verified!'],
            stepDelay: const Duration(milliseconds: 15),
            usage: const TokenUsage(
              inputTokens: 110,
              outputTokens: 38,
              cacheReadTokens: 24,
              cacheWriteTokens: 0,
            ),
          );

          await _waitUntil(
            () => container.read(chatProvider).items.whereType<AssistantChatItem>().any(
                  (item) => item.text == 'Tunnel response verified!' && !item.streaming,
                ),
            reason: 'Streamed assistant turn over SSH tunnel should commit cleanly',
          );
          final assistant = container.read(chatProvider).items.whereType<AssistantChatItem>().last;
          expect(assistant.reasoning, 'Checking forwarded TCP channel.');

          // Exercise real SSH keepalive probe via onAppResumed().
          await container.read(connectionProvider.notifier).onAppResumed();
          expect(sshServer.recordedGlobalRequests, contains('keepalive@openssh.com'));
          expect(container.read(connectionProvider).isConnected, isTrue);

          // Disconnect and assert zero leaked sockets on both SSH and MockDshServer.
          await container.read(connectionProvider.notifier).disconnect();
          await _waitUntil(
            () =>
                dshServer.activeSocketCount == 0 &&
                sshServer.activeForwardSockets == 0 &&
                sshServer.activeConnections == 0,
            reason: 'Disconnect must close all SSH connections and forwarded sockets cleanly',
          );
        });
      },
    );

    test(
      'Test 2: SSH TOFU mismatch (MITM) rejects rotated host key before auth, then re-pins after removeKnownSshHost',
      () async {
        await runWithRealLoopbackHttp(() async {
          final dshServer = await MockDshServer.start(launchToken: 'tok-ssh-tofu-v26');
          addTearDown(dshServer.close);

          final sshServer = await _LoopbackSshServer.start(
            allowedUsername: 'feather',
            allowedPassword: 'tofu-secret-password',
          );
          addTearDown(sshServer.close);
          final firstFingerprint = sshServer.expectedFingerprint;

          SharedPreferences.setMockInitialValues(const <String, Object>{});
          final prefs = await SharedPreferences.getInstance();

          // 1. First connection succeeds and pins Key A.
          final tunnel1 = await FeatherSshTunnel.open(
            host: '127.0.0.1',
            port: sshServer.port,
            username: 'feather',
            password: 'tofu-secret-password',
            remotePort: dshServer.port,
            prefs: prefs,
          );
          expect(await tunnel1.probeAlive(), isTrue);
          expect(listKnownSshHosts(prefs).single.fingerprint, firstFingerprint);
          expect(sshServer.authenticatedConnections, 1);

          await tunnel1.close();
          await _waitUntil(
            () => sshServer.activeConnections == 0,
            reason: 'First SSH tunnel should close cleanly',
          );

          // 2. Rotate server host key (MITM simulation).
          final secondFingerprint = sshServer.rotateHostKey();
          expect(secondFingerprint, isNot(firstFingerprint));

          final passwordAttemptsBeforeMitm =
              sshServer.recordedAuthAttempts.where((a) => a.method == 'password').length;

          // 3. Reconnect MUST reject with host-key mismatch BEFORE transmitting credentials!
          await expectLater(
            FeatherSshTunnel.open(
              host: '127.0.0.1',
              port: sshServer.port,
              username: 'feather',
              password: 'tofu-secret-password',
              remotePort: dshServer.port,
              prefs: prefs,
            ),
            throwsA(
              isA<StateError>().having(
                (error) => error.message,
                'message',
                contains('SSH host key changed'),
              ),
            ),
          );
          expect(sshServer.authenticatedConnections, 1);
          expect(
            sshServer.recordedAuthAttempts.where((a) => a.method == 'password').length,
            passwordAttemptsBeforeMitm,
            reason: 'Password must never be sent to a server presenting a mismatched host key',
          );
          // Original pinned fingerprint remains intact until user explicitly removes it.
          expect(listKnownSshHosts(prefs).single.fingerprint, firstFingerprint);

          // 4. Remove pinned host key via removeKnownSshHost -> fresh TOFU re-pin succeeds.
          await removeKnownSshHost(prefs, '127.0.0.1:${sshServer.port}');
          expect(listKnownSshHosts(prefs), isEmpty);

          final tunnel2 = await FeatherSshTunnel.open(
            host: '127.0.0.1',
            port: sshServer.port,
            username: 'feather',
            password: 'tofu-secret-password',
            remotePort: dshServer.port,
            prefs: prefs,
          );
          addTearDown(tunnel2.close);

          expect(await tunnel2.probeAlive(), isTrue);
          expect(listKnownSshHosts(prefs).single.fingerprint, secondFingerprint);
          expect(sshServer.authenticatedConnections, 2);

          await tunnel2.close();
          await _waitUntil(
            () => sshServer.activeConnections == 0,
            reason: 'Re-pinned SSH tunnel should close cleanly',
          );
        });
      },
    );

    test(
      'Test 3: Encrypted PEM passphrase isolation — real wire check proves PEM passphrase is NEVER sent to SSH server',
      () async {
        await runWithRealLoopbackHttp(() async {
          final dshServer = await MockDshServer.start(launchToken: 'tok-ssh-pem-v26');
          addTearDown(dshServer.close);

          // Dynamically generate & encrypt an ephemeral client ECDSA P-256 keypair
          // (zero hardcoded private key literals).
          const pemPassphrase = 'local-only-pem-passphrase-v26';
          final clientKeyPair = _generateP256KeyPair(comment: 'feather-ephemeral-client');
          final clientPublicBlob = clientKeyPair.toPublicKey().encode();
          final encryptedPem = clientKeyPair.toPem(passphrase: pemPassphrase, rounds: 2);
          expect(SSHKeyPair.isEncryptedPem(encryptedPem), isTrue);

          // Deliberately configure the server to advertise password & keyboard-interactive
          // AND accept `pemPassphrase` if any buggy client leaked it as a login password.
          final sshServer = await _LoopbackSshServer.start(
            allowedUsername: 'feather',
            allowedPassword: pemPassphrase,
            advertisedAuthMethods: const <String>['publickey', 'password', 'keyboard-interactive'],
          );
          addTearDown(sshServer.close);

          SharedPreferences.setMockInitialValues(const <String, Object>{});
          final prefs = await SharedPreferences.getInstance();

          // 1. Public key is NOT authorized on server -> auth must fail WITHOUT sending
          //    password or keyboard-interactive requests carrying pemPassphrase.
          await expectLater(
            FeatherSshTunnel.open(
              host: '127.0.0.1',
              port: sshServer.port,
              username: 'feather',
              password: pemPassphrase,
              privateKeyPem: encryptedPem,
              remotePort: dshServer.port,
              prefs: prefs,
            ),
            throwsA(isA<SSHAuthFailError>()),
          );

          final publicKeyAttempts = sshServer.recordedAuthAttempts.where((a) => a.method == 'publickey').toList();
          expect(
            publicKeyAttempts,
            isNotEmpty,
            reason: 'Encrypted PEM must decrypt locally and attempt publickey authentication',
          );
          expect(publicKeyAttempts.any((a) => a.hasSignature && _bytesEqual(a.publicKeyBlob!, clientPublicBlob)), isTrue);
          expect(
            sshServer.recordedAuthAttempts.where((a) => a.method == 'password'),
            isEmpty,
            reason: 'PEM passphrase must NEVER be transmitted via SSH password auth',
          );
          expect(
            sshServer.recordedAuthAttempts.where((a) => a.method == 'keyboard-interactive'),
            isEmpty,
            reason: 'PEM passphrase must NEVER be transmitted via keyboard-interactive auth',
          );
          expect(sshServer.recordedAuthAttempts.every((a) => a.password != pemPassphrase), isTrue);
          expect(sshServer.authenticatedConnections, 0);

          // 2. Authorize the exact dynamic public key -> encrypted PEM login succeeds end-to-end.
          sshServer.authorizePublicKey(clientPublicBlob);
          final tunnel = await FeatherSshTunnel.open(
            host: '127.0.0.1',
            port: sshServer.port,
            username: 'feather',
            password: pemPassphrase,
            privateKeyPem: encryptedPem,
            remotePort: dshServer.port,
            prefs: prefs,
          );
          addTearDown(tunnel.close);

          final client = await DshClient.connect(
            baseUri: tunnel.localBaseUri,
            token: dshServer.launchToken,
            hostHeader: '127.0.0.1:${dshServer.port}',
            startMux: false,
          );
          addTearDown(client.close);

          final sessions = await client.listSessions();
          expect(sessions, isEmpty);
          expect(sshServer.authenticatedConnections, 1);
          expect(sshServer.recordedAuthAttempts.where((a) => a.method == 'password'), isEmpty);

          await client.close();
          await tunnel.close();
          await _waitUntil(
            () => sshServer.activeForwardSockets == 0 && sshServer.activeConnections == 0,
            reason: 'Public-key SSH tunnel should close with zero leaked sockets',
          );
        });
      },
    );

    test(
      'Test 4: Multi-session pinning, filtering, recent models LRU & rich transcript stats/JSON/code-block export E2E',
      () async {
        await runWithRealLoopbackHttp(() async {
          final dshServer = await MockDshServer.start(launchToken: 'tok-multi-v26');
          addTearDown(dshServer.close);

          final baseTime = DateTime.utc(2026, 6, 1, 10, 0, 0);
          final s1 = dshServer.seedSession(
            sessionId: 'sess-alpha',
            title: 'Alpha Architecture',
            updatedAt: baseTime,
          );
          final s2 = dshServer.seedSession(
            sessionId: 'sess-beta',
            title: 'Beta Build',
            updatedAt: baseTime.add(const Duration(minutes: 5)),
          );
          final s3 = dshServer.seedSession(
            sessionId: 'sess-gamma',
            title: 'Gamma Export',
            updatedAt: baseTime.add(const Duration(minutes: 10)),
          );

          SharedPreferences.setMockInitialValues(const <String, Object>{});
          final prefs = await SharedPreferences.getInstance();
          final bridge = _IdleRuntimeBridge();
          addTearDown(bridge.dispose);

          final container = ProviderContainer(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              runtimeBridgeProvider.overrideWithValue(bridge),
            ],
          );
          addTearDown(container.dispose);

          final host = HostProfile(
            id: 'multi-host-v26',
            name: 'Multi Session Host',
            kind: HostKind.directHttp,
            url: dshServer.baseUri.toString(),
            token: dshServer.launchToken,
          );
          await container.read(hostsProvider.notifier).saveHost(host);
          await container.read(hostsProvider.notifier).selectHost(host.id);

          container.read(connectionProvider);
          await _waitUntil(
            () => container.read(connectionProvider).isConnected,
            reason: 'Direct HTTP host should connect cleanly',
          );

          // Load all 3 sessions (newest first: s3, s2, s1).
          await container.read(sessionsProvider.notifier).refresh();
          await _waitUntil(
            () => container.read(sessionsProvider).sessions.length == 3,
            reason: 'All 3 seeded sessions should load into SessionsController',
          );
          expect(
            container.read(sessionsProvider).filteredSessions.map((s) => s.sessionId).toList(),
            equals(<String>[s3, s2, s1]),
          );

          // Pin oldest session s1 -> sorts to the very top above s3 & s2.
          await container.read(sessionsProvider.notifier).togglePin(s1);
          expect(container.read(sessionsProvider).pinnedIds, contains(s1));
          expect(
            container.read(sessionsProvider).filteredSessions.map((s) => s.sessionId).toList(),
            equals(<String>[s1, s3, s2]),
          );

          // SessionFilter.pinned shows only s1.
          container.read(sessionsProvider.notifier).setFilter(SessionFilter.pinned);
          expect(
            container.read(sessionsProvider).filteredSessions.map((s) => s.sessionId).toList(),
            equals(<String>[s1]),
          );

          // Mark s2 as actively running -> SessionFilter.running shows only s2.
          await dshServer.pushAssistantDeltas(
            s2,
            textDeltas: const <String>['Compiling release artifacts...'],
            finishTurn: false,
          );
          await _waitUntil(
            () => container.read(sessionsProvider).sessions.any((s) => s.sessionId == s2 && s.running),
            reason: 'Live api-session/status should mark s2 running',
          );
          container.read(sessionsProvider.notifier).setFilter(SessionFilter.running);
          expect(
            container.read(sessionsProvider).filteredSessions.map((s) => s.sessionId).toList(),
            equals(<String>[s2]),
          );

          container.read(sessionsProvider.notifier).setFilter(SessionFilter.all);
          expect(container.read(sessionsProvider).filteredSessions, hasLength(3));

          // Open s3, select models to populate RecentModelsController LRU, and stream a rich turn.
          final chatNotifier = container.read(chatProvider.notifier);
          container.read(activeSessionIdProvider.notifier).select(s3, hostId: host.id);
          await _waitUntil(
            () =>
                container.read(chatProvider).sessionId == s3 &&
                !container.read(chatProvider).loadingHistory &&
                dshServer.followedSessionIds.contains(s3),
            reason: 'Session s3 should open and attach a live follow stream',
          );

          await chatNotifier.selectModel(
            provider: 'deepseek-official',
            model: 'deepseek-reasoner',
            reasoningEffort: 'high',
          );
          await chatNotifier.selectModel(
            provider: 'deepseek-official',
            model: 'deepseek-chat',
          );
          final recents = container.read(recentModelsProvider.notifier).forHost(host.id);
          expect(recents, hasLength(2));
          expect(recents[0].model, 'deepseek-chat');
          expect(recents[1].model, 'deepseek-reasoner');
          expect(recents[1].reasoningEffort, 'high');

          // Stream a real turn with reasoning, 2 tool calls (1 succeeded, 1 failed), 2 code blocks, and token usage.
          await chatNotifier.sendMessage('Inspect build and show patch snippets');
          await _waitUntil(
            () =>
                container.read(chatProvider).pendingMessages.isEmpty &&
                container.read(chatProvider).items.whereType<UserChatItem>().length == 1,
            reason: 'User prompt should reconcile on s3',
          );

          dshServer.pushToolCall(
            s3,
            callId: 'call_ok_1',
            name: 'edit_file',
            arguments: '{"path":"lib/main.dart"}',
            resultText: '--- a/lib/main.dart\n+++ b/lib/main.dart\n@@ -1,2 +1,2 @@\n-old\n+new',
          );
          dshServer.pushToolCall(
            s3,
            callId: 'call_err_2',
            name: 'bash',
            arguments: '{"command":"false"}',
            resultText: 'exit code 1',
            isError: true,
          );

          const richReply =
              'Here are the two snippets:\n\n'
              '```dart\nvoid main() => print("v2.6.0");\n```\n\n'
              '```bash\nflutter test\n```';
          await dshServer.pushAssistantDeltas(
            s3,
            reasoningDeltas: const <String>['Analyzing diff and verifying test command.'],
            textDeltas: const <String>[richReply],
            usage: const TokenUsage(
              inputTokens: 320,
              outputTokens: 145,
              cacheReadTokens: 80,
              cacheWriteTokens: 0,
            ),
          );

          await _waitUntil(
            () {
              final items = container.read(chatProvider).items;
              return items.whereType<AssistantChatItem>().any((a) => !a.streaming && a.text.contains('flutter test')) &&
                  items.whereType<ToolChatItem>().length == 2;
            },
            reason: 'Streamed assistant reply and both tool calls should materialize on s3',
          );

          final items = container.read(chatProvider).items;
          final stats = computeSessionStats(items);
          expect(stats.userTurns, 1);
          expect(stats.assistantTurns, 1);
          expect(stats.toolCalls, 2);
          expect(stats.failedTools, 1);
          expect(stats.codeBlocks, 2);
          expect(stats.reasoningBlocks, 1);
          expect(stats.totalInputTokens, 320);
          expect(stats.totalOutputTokens, 145);
          expect(stats.totalCachedTokens, 80);

          final jsonExport = formatTranscriptJson(items, title: 'Gamma Export', sessionId: s3);
          final decoded = jsonDecode(jsonExport) as Map<String, Object?>;
          expect(decoded['sessionId'], s3);
          expect(decoded['title'], 'Gamma Export');
          expect(decoded['exportedAt'], isA<String>());
          expect(decoded['stats'], isA<Map<String, Object?>>());

          final codeExport = formatTranscriptCodeBlocks(items);
          expect(codeExport, contains('void main() => print("v2.6.0");'));
          expect(codeExport, contains('flutter test'));

          // Verify pinned session IDs & recent models persist cleanly across a fresh ProviderContainer!
          await _waitUntil(
            () {
              final raw = prefs.getString(RecentModelsController.prefsKeyForHost(host.id));
              return raw != null && raw.contains('deepseek-chat') && raw.contains('deepseek-reasoner');
            },
            reason: 'Both recent model selections should finish persisting to SharedPreferences',
          );
          await container.read(connectionProvider.notifier).disconnect();
          final reloadedContainer = ProviderContainer(
            overrides: [
              sharedPreferencesProvider.overrideWithValue(prefs),
              runtimeBridgeProvider.overrideWithValue(bridge),
            ],
          );
          addTearDown(reloadedContainer.dispose);

          expect(reloadedContainer.read(hostsProvider).activeHostId, host.id);
          expect(reloadedContainer.read(sessionsProvider).pinnedIds, contains(s1));
          final reloadedRecents = reloadedContainer.read(recentModelsProvider.notifier).forHost(host.id);
          expect(reloadedRecents.map((m) => m.model).toList(), equals(<String>['deepseek-chat', 'deepseek-reasoner']));
        });
      },
    );
  });
}
