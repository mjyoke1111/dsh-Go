import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';

/// Restores real loopback `dart:io` HTTP/WebSocket networking inside
/// `flutter_test` (which otherwise installs a mock HTTP client returning 400).
class RealLoopbackHttpOverrides extends HttpOverrides {}

/// Runs [body] with real loopback `dart:io` HTTP and WebSocket sockets enabled.
Future<T> runWithRealLoopbackHttp<T>(Future<T> Function() body) {
  return HttpOverrides.runWithHttpOverrides(body, RealLoopbackHttpOverrides());
}

/// Fault injection / gating rule for [MockDshServer.failNextRequest] or
/// [MockDshServer.gateNextRequest].
class MockRequestRule {
  MockRequestRule({
    this.httpStatus,
    this.rpcErrorCode,
    this.rpcErrorMessage,
    this.gate,
    this.onMatched,
    this.holdForever = false,
  });

  final int? httpStatus;
  final String? rpcErrorCode;
  final String? rpcErrorMessage;
  final Completer<void>? gate;
  final void Function()? onMatched;
  final bool holdForever;
}

class _MockSessionRecord {
  _MockSessionRecord({
    required this.sessionId,
    required this.createdAtMs,
    required this.updatedAtMs,
    this.cwd,
    this.title,
    this.blank = true,
  });

  final String sessionId;
  final int createdAtMs;
  int updatedAtMs;
  String? cwd;
  String? title;
  bool running = false;
  bool blank;
  int nextSeq = 1;
  int turnCounter = 0;
  int assistantRevision = 0;
  Map<String, Object?>? activeAttempt;
  ModelSelection? selectedModel;

  /// Durable log records `{event: {...}}`, strictly ordered by `seq`.
  final List<Map<String, Object?>> records = <Map<String, Object?>>[];

  int get cursor => records.isEmpty ? -1 : ((records.last['event']! as Map<String, Object?>)['seq']! as int);

  Map<String, Object?> toSummaryJson() => <String, Object?>{
    'sessionId': sessionId,
    'updatedAt': updatedAtMs,
    'running': running,
    'blank': blank,
    'agentAvailable': true,
    'cwd': ?cwd,
    'projections': <String, Object?>{
      'asOfSeq': cursor < 0 ? 0 : cursor,
      'values': <String, Object?>{
        if (title != null && title!.isNotEmpty) 'title': title,
        if (selectedModel != null)
          'modelSelection': <String, Object?>{'next': selectedModel!.toJson()},
      },
    },
  };
}

class _MockMuxClient {
  _MockMuxClient({required this.clientId, required this.socket});

  final String clientId;
  final WebSocket socket;
  String? eventsStreamId;
  final Map<String, String> followStreams = <String, String>{}; // streamId -> sessionId
  final Set<String> workspaceStreams = <String>{};
  bool closed = false;

  void sendFrame(Map<String, Object?> frame) {
    if (closed) return;
    try {
      socket.add(jsonEncode(frame));
    } on Object {
      closed = true;
    }
  }

  void sendItem(String streamId, Object? value) {
    sendFrame(<String, Object?>{'type': 'item', 'streamId': streamId, 'value': value});
  }

  void sendError(String streamId, String code, String message) {
    sendFrame(<String, Object?>{
      'type': 'error',
      'streamId': streamId,
      'error': <String, Object?>{'code': code, 'message': message},
    });
  }
}

/// Real loopback `HttpServer` + `WebSocketTransformer` implementing the genuine
/// DSH auth cookie handshake, Host/Origin fence, unary JSON-RPC (`POST /api/*`),
/// binary uploads (`POST /api/session/uploadFileBinary`), permanent deletion
/// bridge routes, and multiplexed WebSocket (`/api/remote.mux`).
class MockDshServer {
  MockDshServer._(this._server, this._launchToken) {
    _cookieName = 'dsh-auth-mock${_server.port}';
    _serverSub = _server.listen(_handleHttpRequest);
  }

  static Future<MockDshServer> start({
    String launchToken = 'mock-launch-token',
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    return MockDshServer._(server, launchToken);
  }

  final HttpServer _server;
  late final StreamSubscription<HttpRequest> _serverSub;
  late final String _cookieName;

  String _launchToken;
  int _cookieCounter = 0;
  int _clientCounter = 0;
  int _sessionCounter = 0;
  int _uploadCounter = 0;
  int _attemptCounter = 0;
  int _settingsRevision = 1;

  final Set<String> _validCookies = <String>{};
  final Set<_MockMuxClient> _muxClients = <_MockMuxClient>{};
  final Map<String, _MockSessionRecord> _sessions = <String, _MockSessionRecord>{};
  final Set<String> _archivedSessionIds = <String>{};
  final Map<String, ({String value, String source, bool writable})> _credentials =
      <String, ({String value, String source, bool writable})>{};
  final Map<String, Map<String, Object?>> _customProviders = <String, Map<String, Object?>>{};
  final Map<String, ({ImageAttachment attachment, Uint8List bytes})> _attachments =
      <String, ({ImageAttachment attachment, Uint8List bytes})>{};
  final Map<String, Map<String, Object?>> _pendingWaterfalls = <String, Map<String, Object?>>{};
  final Map<String, List<MockRequestRule>> _rules = <String, List<MockRequestRule>>{};
  final List<Completer<void>> _holdForeverCompleters = <Completer<void>>[];

  /// Configurable server capabilities.
  bool supportBinaryUpload = true;
  bool supportPermanentDeletion = true;
  bool autoCommitUserPrompt = true;
  String? expectedHostHeader;
  Map<String, Object?> modelCatalogJson = <String, Object?>{
    'default': <String, Object?>{'provider': 'deepseek-official', 'model': 'deepseek-chat'},
    'routableProviders': <String>['deepseek-official'],
    'groups': <Map<String, Object?>>[
      <String, Object?>{
        'id': 'deepseek-official',
        'name': 'DeepSeek',
        'models': <Map<String, Object?>>[
          <String, Object?>{'id': 'deepseek-chat', 'name': 'DeepSeek Chat'},
          <String, Object?>{'id': 'deepseek-reasoner', 'name': 'DeepSeek Reasoner'},
        ],
      },
    ],
    'failures': <Object?>[],
  };

  /// Observable recordings for assertions.
  final List<String> rpcCallOrder = <String>[];
  final List<({String endpoint, Map<String, Object?> args})> recordedRpcCalls =
      <({String endpoint, Map<String, Object?> args})>[];
  final List<String> followedSessionIds = <String>[];
  final List<Map<String, Object?>> recordedPromptRequests = <Map<String, Object?>>[];
  final List<({String sessionId, String? name, Uint8List bytes})> recordedBinaryUploads =
      <({String sessionId, String? name, Uint8List bytes})>[];
  final List<({String sessionId, String? name, Uint8List bytes})> recordedInlineUploads =
      <({String sessionId, String? name, Uint8List bytes})>[];
  final List<Map<String, Object?>> recordedEventResponses = <Map<String, Object?>>[];
  final List<({String ref, String value})> recordedCredentialsSet = <({String ref, String value})>[];
  int loginAttempts = 0;
  int wsUpgradeCount = 0;
  int createSessionCount = 0;
  int cancelCalls = 0;

  int get port => _server.port;
  Uri get baseUri => Uri.parse('http://127.0.0.1:$port');
  String get launchToken => _launchToken;
  String get launchUrl => 'http://127.0.0.1:$port/?token=$_launchToken';
  int get activeSocketCount => _muxClients.length;
  int get activeWorkspaceWatcherCount =>
      _muxClients.where((c) => !c.closed && c.workspaceStreams.isNotEmpty).length;
  List<String> get sessionIds => List<String>.unmodifiable(_sessions.keys);
  List<String> get archivedSessionIds => List<String>.unmodifiable(_archivedSessionIds);
  Map<String, String> get storedCredentials => Map<String, String>.unmodifiable(<String, String>{
    for (final entry in _credentials.entries) entry.key: entry.value.value,
  });

  /// Configures a credential on the server before tests connect.
  void setServerCredential(
    String ref,
    String value, {
    String source = 'file',
    bool writable = true,
  }) {
    _credentials[ref] = (value: value, source: source, writable: writable);
  }

  /// Configures an existing custom `llm-pi-ai` provider on the server.
  void setServerCustomProvider(ProviderProfile profile) {
    _customProviders[profile.route] = profile.toJson();
    _settingsRevision++;
  }

  /// Registers a durable image attachment retrievable via `session/attachment`.
  void putAttachment(ImageAttachment attachment, Uint8List bytes) {
    _attachments[attachment.attachmentId] = (attachment: attachment, bytes: bytes);
  }

  /// Queues a one-shot failure or async gate for the next HTTP/RPC request
  /// matching [endpointOrPath] (e.g. `'session/prompt'`, `'session/create'`,
  /// `'/api/session/uploadFileBinary'`, `'/dsh-go/v1/sessions/delete'`, `'GET /'`).
  void failNextRequest(
    String endpointOrPath, {
    int? httpStatus,
    String? rpcErrorCode,
    String? rpcErrorMessage,
    Completer<void>? gate,
    void Function()? onMatched,
    bool holdForever = false,
  }) {
    (_rules[endpointOrPath] ??= <MockRequestRule>[]).add(
      MockRequestRule(
        httpStatus: httpStatus,
        rpcErrorCode: rpcErrorCode,
        rpcErrorMessage: rpcErrorMessage,
        gate: gate,
        onMatched: onMatched,
        holdForever: holdForever,
      ),
    );
  }

  /// Seeds a session with optional pre-existing turn/message events for history
  /// pagination, branching, or initial sync testing.
  String seedSession({
    String? sessionId,
    String? title,
    String? cwd,
    List<({String userText, String assistantText, String? reasoning, TokenUsage? usage})> turns =
        const [],
    DateTime? updatedAt,
  }) {
    final id = sessionId ?? 'sess-${++_sessionCounter}';
    final nowMs = (updatedAt ?? DateTime.now()).millisecondsSinceEpoch;
    final rec = _MockSessionRecord(
      sessionId: id,
      createdAtMs: nowMs,
      updatedAtMs: nowMs,
      cwd: cwd,
      title: title,
      blank: turns.isEmpty,
    );
    for (final turn in turns) {
      final turnNo = ++rec.turnCounter;
      final tMs = nowMs + rec.nextSeq * 10;
      _appendRecord(rec, <String, Object?>{
        'seq': rec.nextSeq++,
        'time': tMs,
        'type': 'turn/start',
        'data': <String, Object?>{'turn': turnNo},
      }, broadcast: false);
      _appendRecord(rec, <String, Object?>{
        'seq': rec.nextSeq++,
        'time': tMs + 1,
        'type': 'user/message',
        'data': <String, Object?>{
          'id': 'u${rec.nextSeq}',
          'role': 'user',
          'source': <String, Object?>{'kind': 'user'},
          'content': <Map<String, Object?>>[
            <String, Object?>{'type': 'text', 'text': turn.userText},
          ],
        },
      }, broadcast: false);
      _appendRecord(rec, <String, Object?>{
        'seq': rec.nextSeq++,
        'time': tMs + 2,
        'type': 'assistant/message',
        'data': <String, Object?>{
          'turn': turnNo,
          'step': 1,
          if (turn.usage != null) 'usage': _usageJson(turn.usage!),
          'message': <String, Object?>{
            'id': 'a${rec.nextSeq}',
            'role': 'assistant',
            'source': <String, Object?>{'kind': 'model', 'model': 'deepseek-chat'},
            'content': <Map<String, Object?>>[
              if (turn.reasoning != null && turn.reasoning!.isNotEmpty)
                <String, Object?>{'type': 'reasoning', 'text': turn.reasoning},
              <String, Object?>{'type': 'text', 'text': turn.assistantText},
            ],
          },
        },
      }, broadcast: false);
      _appendRecord(rec, <String, Object?>{
        'seq': rec.nextSeq++,
        'time': tMs + 3,
        'type': 'turn/end',
        'data': <String, Object?>{
          'turn': turnNo,
          'reason': <String, Object?>{'kind': 'completed'},
        },
      }, broadcast: false);
    }
    _sessions[id] = rec;
    return id;
  }

  /// Streams assistant reasoning and text deltas on [sessionId] over live
  /// `session/follow` WebSocket streams.
  Future<String> pushAssistantDeltas(
    String sessionId, {
    List<String> reasoningDeltas = const [],
    List<String> textDeltas = const [],
    Duration stepDelay = Duration.zero,
    bool finishTurn = true,
    TokenUsage? usage,
    String model = 'deepseek-chat',
    String? title,
  }) async {
    final rec = _sessions[sessionId];
    if (rec == null) throw StateError('Unknown mock session $sessionId');

    if (!rec.running) {
      rec.running = true;
      rec.turnCounter++;
      _appendRecord(rec, <String, Object?>{
        'seq': rec.nextSeq++,
        'time': DateTime.now().millisecondsSinceEpoch,
        'type': 'turn/start',
        'data': <String, Object?>{'turn': rec.turnCounter},
      });
      _broadcastHostEvent('api-session/status', <Object?>[sessionId, true]);
    }

    final attemptId = 'att-${++_attemptCounter}';
    final startedAfterSeq = rec.cursor;
    final turnNo = rec.turnCounter;
    final startRev = ++rec.assistantRevision;
    final recordedChunks = <Map<String, Object?>>[];
    final fullReasoning = StringBuffer();
    final fullText = StringBuffer();
    var chunkIndex = 0;

    rec.activeAttempt = <String, Object?>{
      'attemptId': attemptId,
      'startedAfterSeq': startedAfterSeq,
      'turn': turnNo,
      'step': 1,
      'nextIndex': 0,
      'stream': recordedChunks,
      '_reasoningBuf': fullReasoning,
      '_textBuf': fullText,
      '_model': model,
    };

    _broadcastFollowFrame(sessionId, <String, Object?>{
      'type': 'assistant-stream',
      'frame': <String, Object?>{
        'type': 'start',
        'attemptId': attemptId,
        'revision': startRev,
        'turn': turnNo,
        'step': 1,
        'startedAfterSeq': startedAfterSeq,
      },
    });

    for (final delta in reasoningDeltas) {
      if (stepDelay > Duration.zero) {
        await Future<void>.delayed(stepDelay);
      }
      if (rec.activeAttempt == null) return attemptId;
      fullReasoning.write(delta);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final chunk = <String, Object?>{'type': 'reasoning-delta', 'index': 0, 'text': delta};
      recordedChunks.add(<String, Object?>{'type': 'chunk', 'time': nowMs, 'chunk': chunk});
      rec.activeAttempt!['nextIndex'] = chunkIndex + 1;
      _broadcastFollowFrame(sessionId, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': attemptId,
          'revision': ++rec.assistantRevision,
          'index': chunkIndex++,
          'time': nowMs,
          'chunk': chunk,
        },
      });
    }

    for (final delta in textDeltas) {
      if (stepDelay > Duration.zero) {
        await Future<void>.delayed(stepDelay);
      }
      if (rec.activeAttempt == null) return attemptId;
      fullText.write(delta);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final chunk = <String, Object?>{'type': 'text-delta', 'index': 1, 'text': delta};
      recordedChunks.add(<String, Object?>{'type': 'chunk', 'time': nowMs, 'chunk': chunk});
      rec.activeAttempt!['nextIndex'] = chunkIndex + 1;
      _broadcastFollowFrame(sessionId, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': attemptId,
          'revision': ++rec.assistantRevision,
          'index': chunkIndex++,
          'time': nowMs,
          'chunk': chunk,
        },
      });
    }

    if (usage != null && rec.activeAttempt != null) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final chunk = <String, Object?>{'type': 'usage', 'usage': _usageJson(usage)};
      recordedChunks.add(<String, Object?>{'type': 'chunk', 'time': nowMs, 'chunk': chunk});
      rec.activeAttempt!['nextIndex'] = chunkIndex + 1;
      _broadcastFollowFrame(sessionId, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'chunk',
          'attemptId': attemptId,
          'revision': ++rec.assistantRevision,
          'index': chunkIndex++,
          'time': nowMs,
          'chunk': chunk,
        },
      });
    }

    if (finishTurn && rec.activeAttempt != null) {
      final msgSeq = rec.nextSeq++;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      rec.activeAttempt = null;
      _broadcastFollowFrame(sessionId, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'end',
          'attemptId': attemptId,
          'revision': ++rec.assistantRevision,
          'index': chunkIndex,
          'outcome': <String, Object?>{
            'kind': 'committed',
            'eventType': 'assistant/message',
            'seq': msgSeq,
          },
        },
      });
      _appendRecord(rec, <String, Object?>{
        'seq': msgSeq,
        'time': nowMs,
        'type': 'assistant/message',
        'data': <String, Object?>{
          'turn': turnNo,
          'step': 1,
          if (usage != null) 'usage': _usageJson(usage),
          'message': <String, Object?>{
            'id': 'a$msgSeq',
            'role': 'assistant',
            'source': <String, Object?>{'kind': 'model', 'model': model},
            'content': <Map<String, Object?>>[
              if (fullReasoning.isNotEmpty)
                <String, Object?>{'type': 'reasoning', 'text': fullReasoning.toString()},
              if (fullText.isNotEmpty)
                <String, Object?>{'type': 'text', 'text': fullText.toString()},
            ],
          },
        },
      });
      if (title != null && title.isNotEmpty) {
        rec.title = title;
        _appendRecord(rec, <String, Object?>{
          'seq': rec.nextSeq++,
          'time': nowMs + 1,
          'type': 'session/title',
          'data': <String, Object?>{
            'title': title,
            'source': <String, Object?>{'kind': 'provider'},
          },
        });
      }
      rec.running = false;
      rec.blank = false;
      rec.updatedAtMs = nowMs;
      _appendRecord(rec, <String, Object?>{
        'seq': rec.nextSeq++,
        'time': nowMs + 2,
        'type': 'turn/end',
        'data': <String, Object?>{
          'turn': turnNo,
          'reason': <String, Object?>{'kind': 'completed'},
        },
      });
      _broadcastHostEvent('api-session/status', <Object?>[sessionId, false]);
      _broadcastHostEvent('api-session/activity', <Object?>[sessionId, nowMs]);
    }

    return attemptId;
  }

  /// Pushes a durable `tool/call` (and optional `tool/result`) onto [sessionId].
  void pushToolCall(
    String sessionId, {
    required String callId,
    required String name,
    required String arguments,
    String? resultText,
    bool isError = false,
  }) {
    final rec = _sessions[sessionId];
    if (rec == null) throw StateError('Unknown mock session $sessionId');
    final turnNo = rec.turnCounter == 0 ? ++rec.turnCounter : rec.turnCounter;
    final callSeq = rec.nextSeq++;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _appendRecord(rec, <String, Object?>{
      'seq': callSeq,
      'time': nowMs,
      'type': 'tool/call',
      'data': <String, Object?>{
        'turn': turnNo,
        'step': 1,
        'callId': callId,
        'name': name,
        'arguments': arguments,
      },
    });
    if (resultText != null) {
      _appendRecord(rec, <String, Object?>{
        'seq': rec.nextSeq++,
        'time': nowMs + 1,
        'type': 'tool/result',
        'sourceEventSeqs': <int>[callSeq],
        'data': <String, Object?>{
          'turn': turnNo,
          'step': 1,
          'message': <String, Object?>{
            'id': 'tr_$callId',
            'role': 'tool',
            'toolCallId': callId,
            'isError': isError,
            'source': <String, Object?>{'kind': 'tool'},
            'content': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': resultText},
            ],
          },
        },
      });
    }
  }

  /// Pushes an interactive `approval/request` waterfall on `$events`.
  void pushApprovalRequest(
    String sessionId, {
    required String eventId,
    required String toolName,
    String? callId,
    String? reason,
  }) {
    final frame = <String, Object?>{
      'type': 'waterfall',
      'event': 'approval/request',
      'eventId': eventId,
      'agentId': sessionId,
      'request': <String, Object?>{
        'toolName': toolName,
        'callId': ?callId,
        'reason': ?reason,
        if (reason != null) 'displayReason': <String, String>{'en': reason},
      },
    };
    _pendingWaterfalls[eventId] = frame;
    _broadcastRawHostFrame(frame);
  }

  /// Pushes an interactive `user-questions/request` waterfall on `$events`.
  void pushUserQuestion(
    String sessionId, {
    required String eventId,
    required List<Map<String, Object?>> questions,
    String? waitCallId,
  }) {
    final frame = <String, Object?>{
      'type': 'waterfall',
      'event': 'user-questions/request',
      'eventId': eventId,
      'agentId': sessionId,
      'request': <String, Object?>{
        'questions': questions,
        if (waitCallId != null) 'wait': <String, Object?>{'callId': waitCallId, 'timed': false},
      },
    };
    _pendingWaterfalls[eventId] = frame;
    _broadcastRawHostFrame(frame);
  }

  /// Broadcasts a live `api-session/error` host event for [sessionId].
  void pushSessionError(String sessionId, String message) {
    final rec = _sessions[sessionId];
    if (rec != null) {
      rec.running = false;
      rec.activeAttempt = null;
    }
    _broadcastHostEvent('api-session/error', <Object?>[sessionId, message]);
  }

  /// Ends an active turn with a durable `turn/end` (`kind: 'error'`) without
  /// emitting usage on the failing turn (useful for testing turn-scoped usage).
  void pushTurnErrorEnd(
    String sessionId, {
    String code = 'PROVIDER_ERROR',
    String message = 'Upstream provider error',
  }) {
    final rec = _sessions[sessionId];
    if (rec == null) throw StateError('Unknown mock session $sessionId');
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final active = rec.activeAttempt;
    rec.activeAttempt = null;
    if (active != null) {
      _broadcastFollowFrame(sessionId, <String, Object?>{
        'type': 'assistant-stream',
        'frame': <String, Object?>{
          'type': 'end',
          'attemptId': active['attemptId'],
          'revision': ++rec.assistantRevision,
          'index': active['nextIndex'],
          'outcome': <String, Object?>{'kind': 'abandoned'},
        },
      });
    }
    rec.running = false;
    _appendRecord(rec, <String, Object?>{
      'seq': rec.nextSeq++,
      'time': nowMs,
      'type': 'turn/end',
      'data': <String, Object?>{
        'turn': rec.turnCounter,
        'reason': <String, Object?>{
          'kind': 'error',
          'error': <String, Object?>{'code': code, 'message': message},
        },
      },
    });
    _broadcastHostEvent('api-session/status', <Object?>[sessionId, false]);
  }

  /// Updates the archived session set and broadcasts it on `workspace/follow`.
  void pushWorkspaceArchived(List<String> archivedIds) {
    _archivedSessionIds
      ..clear()
      ..addAll(archivedIds);
    _broadcastWorkspaceFrame(<String, Object?>{
      'type': 'archived',
      'archivedSessionIds': List<String>.unmodifiable(_archivedSessionIds),
    });
  }

  /// Forcibly drops all active WebSocket links to test real `DshMux` reconnect
  /// and `session/follow` resync.
  Future<void> dropAllSockets({
    int closeCode = 1001,
    String reason = 'simulated drop',
  }) async {
    final clients = _muxClients.toList(growable: false);
    _muxClients.clear();
    for (final client in clients) {
      client.closed = true;
      try {
        await client.socket.close(closeCode, reason);
      } on Object {
        // Ignore already-closed sockets.
      }
    }
  }

  /// Rotates the launch token and optionally invalidates all previously minted
  /// session cookies so subsequent HTTP/WebSocket calls receive HTTP 401.
  void rotateToken(String newToken, {bool invalidateCookies = true}) {
    _launchToken = newToken;
    if (invalidateCookies) {
      _validCookies.clear();
    }
  }

  Future<void> close() async {
    for (final completer in _holdForeverCompleters) {
      if (!completer.isCompleted) completer.complete();
    }
    _holdForeverCompleters.clear();
    await dropAllSockets(closeCode: 1000, reason: 'server closing');
    await _serverSub.cancel();
    await _server.close(force: true);
  }

  // ---------------------------------------------------------------------------
  // HTTP & WebSocket server internals

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;

      // Trust fence checks matching real dsh web behavior.
      final origin = request.headers.value('origin');
      final host = request.headers.value(HttpHeaders.hostHeader);
      if (origin != null && origin.isNotEmpty) {
        final parsedOrigin = Uri.tryParse(origin);
        final originAuthority = parsedOrigin == null
            ? ''
            : (parsedOrigin.hasPort ? '${parsedOrigin.host}:${parsedOrigin.port}' : parsedOrigin.host);
        if (host != null && originAuthority != host) {
          request.response
            ..statusCode = HttpStatus.forbidden
            ..write('Origin mismatch');
          await request.response.close();
          return;
        }
      }
      if (expectedHostHeader != null && host != expectedHostHeader) {
        request.response
          ..statusCode = HttpStatus.forbidden
          ..write('Host header rejected');
        await request.response.close();
        return;
      }

      if (path == '/api/remote.mux') {
        await _handleMuxUpgrade(request);
        return;
      }

      if (request.method == 'GET' && (path == '/' || path.isEmpty)) {
        await _handleRootGet(request);
        return;
      }

      if (request.method == 'POST' && path == '/api/session/uploadFileBinary') {
        await _handleBinaryUpload(request);
        return;
      }

      if (request.method == 'GET' && path == sessionDeletionCapabilityPath) {
        await _handleDeletionCapability(request);
        return;
      }

      if (request.method == 'POST' && path == sessionDeletionPath) {
        await _handlePermanentDelete(request);
        return;
      }

      if (request.method == 'POST' && path.startsWith('/api/')) {
        final endpoint = path.substring('/api/'.length);
        await _handleRpc(request, endpoint);
        return;
      }

      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Not found: $path');
      await request.response.close();
    } on Object {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } on Object {
        // Socket already closed.
      }
    }
  }

  bool _hasValidCookie(HttpRequest request) {
    final header = request.headers.value(HttpHeaders.cookieHeader);
    if (header == null || header.isEmpty) return false;
    for (final part in header.split(';')) {
      final trimmed = part.trim();
      final eq = trimmed.indexOf('=');
      if (eq <= 0) continue;
      final name = trimmed.substring(0, eq).trim();
      final value = trimmed.substring(eq + 1).trim();
      if (name == _cookieName && _validCookies.contains(value)) {
        return true;
      }
    }
    return false;
  }

  MockRequestRule? _takeRule(String key) {
    final queue = _rules[key];
    if (queue == null || queue.isEmpty) return null;
    final rule = queue.removeAt(0);
    if (queue.isEmpty) _rules.remove(key);
    return rule;
  }

  Future<bool> _applyHttpRule(HttpRequest request, MockRequestRule? rule) async {
    if (rule == null) return false;
    rule.onMatched?.call();
    if (rule.holdForever) {
      final hold = Completer<void>();
      _holdForeverCompleters.add(hold);
      await hold.future;
      return true;
    }
    if (rule.gate != null) {
      await rule.gate!.future;
    }
    if (rule.httpStatus != null) {
      request.response
        ..statusCode = rule.httpStatus!
        ..headers.contentType = ContentType.text
        ..write(rule.rpcErrorMessage ?? 'Simulated HTTP ${rule.httpStatus}');
      await request.response.close();
      return true;
    }
    return false;
  }

  Future<void> _handleRootGet(HttpRequest request) async {
    final rule = _takeRule('GET /');
    if (await _applyHttpRule(request, rule)) return;

    final token = request.uri.queryParameters['token'];
    if (token != null) {
      loginAttempts++;
      if (token != _launchToken) {
        request.response
          ..statusCode = HttpStatus.unauthorized
          ..write('Invalid launch token');
        await request.response.close();
        return;
      }
      final cookieValue = 'v1.mockpayload.${++_cookieCounter}';
      _validCookies.add(cookieValue);
      request.response
        ..statusCode = HttpStatus.seeOther
        ..headers.set(HttpHeaders.locationHeader, './')
        ..headers.add(
          HttpHeaders.setCookieHeader,
          '$_cookieName=$cookieValue; Max-Age=2592000; Path=/; HttpOnly; SameSite=Strict',
        );
      await request.response.close();
      return;
    }

    if (!_hasValidCookie(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..write('Authentication required');
      await request.response.close();
      return;
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.text
      ..write('OK');
    await request.response.close();
  }

  Future<void> _handleBinaryUpload(HttpRequest request) async {
    final rule = _takeRule('/api/session/uploadFileBinary');
    if (await _applyHttpRule(request, rule)) return;

    if (!_hasValidCookie(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..write('Unauthorized');
      await request.response.close();
      return;
    }
    if (!supportBinaryUpload) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Binary upload route not mounted');
      await request.response.close();
      return;
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    final sessionId = request.uri.queryParameters['sessionId'] ?? '';
    final name = request.uri.queryParameters['name'];
    recordedBinaryUploads.add((sessionId: sessionId, name: name, bytes: bytes));
    final receiptId = 'bin-rcpt-${++_uploadCounter}';
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(
        jsonEncode(<String, Object?>{
          'ok': true,
          'value': <String, Object?>{
            'receiptId': receiptId,
            'file': <String, Object?>{
              'attachmentId': 'att-$receiptId',
              'name': ?name,
              'bytes': bytes.length,
            },
          },
        }),
      );
    await request.response.close();
  }

  Future<void> _handleDeletionCapability(HttpRequest request) async {
    final rule = _takeRule(sessionDeletionCapabilityPath);
    if (await _applyHttpRule(request, rule)) return;

    if (!_hasValidCookie(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..write('Unauthorized');
      await request.response.close();
      return;
    }
    if (!supportPermanentDeletion) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Not supported');
      await request.response.close();
      return;
    }
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(<String, Object?>{'version': 1, 'supported': true}));
    await request.response.close();
  }

  Future<void> _handlePermanentDelete(HttpRequest request) async {
    final rule = _takeRule(sessionDeletionPath);
    if (await _applyHttpRule(request, rule)) return;

    if (!_hasValidCookie(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..write('Unauthorized');
      await request.response.close();
      return;
    }
    if (!supportPermanentDeletion) {
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Not supported');
      await request.response.close();
      return;
    }
    final raw = await utf8.decoder.bind(request).join();
    final decoded = jsonDecode(raw) as Map<String, Object?>;
    final sessionId = decoded['sessionId'] as String? ?? '';
    _sessions.remove(sessionId);
    _archivedSessionIds.remove(sessionId);
    _broadcastHostEvent('api-session/removed', <Object?>[sessionId]);
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(<String, Object?>{'deleted': true, 'sessionId': sessionId}));
    await request.response.close();
  }

  Future<void> _handleRpc(HttpRequest request, String endpoint) async {
    final rule = _takeRule(endpoint) ?? _takeRule('/api/$endpoint');
    if (await _applyHttpRule(request, rule)) return;

    if (!_hasValidCookie(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..write('Unauthorized');
      await request.response.close();
      return;
    }

    final rawBody = await utf8.decoder.bind(request).join();
    final decoded = jsonDecode(rawBody) as Map<String, Object?>;
    final rpcId = decoded['rpcId'] as String? ?? '';
    final payload = decoded['payload'] as Map<String, Object?>? ?? const <String, Object?>{};
    final args = (payload['args'] as Map<Object?, Object?>? ?? const <Object?, Object?>{}).map(
      (k, v) => MapEntry(k.toString(), v),
    );

    rpcCallOrder.add(endpoint);
    recordedRpcCalls.add((endpoint: endpoint, args: args));

    if (rule != null && rule.rpcErrorCode != null) {
      await _writeRpcError(
        request,
        rpcId,
        rule.rpcErrorCode!,
        rule.rpcErrorMessage ?? 'Simulated RPC failure',
      );
      return;
    }

    try {
      final resultValue = _dispatchRpc(endpoint, args);
      await _writeRpcOk(request, rpcId, resultValue);
    } on DshRemoteException catch (error) {
      await _writeRpcError(request, rpcId, error.code, error.message);
    }
  }

  Object? _dispatchRpc(String endpoint, Map<String, Object?> args) {
    final req = _asStringKeyMap(args['request']);
    switch (endpoint) {
      case 'session/list':
        final list = _sessions.values.toList()
          ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
        return <String, Object?>{
          'items': <Map<String, Object?>>[for (final s in list) s.toSummaryJson()],
        };

      case 'session/create':
        createSessionCount++;
        final id = (req['sessionId'] as String?) ?? 'sess-${++_sessionCounter}';
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final rec = _MockSessionRecord(
          sessionId: id,
          createdAtMs: nowMs,
          updatedAtMs: nowMs,
          cwd: req['cwd'] as String?,
          blank: true,
        );
        _sessions[id] = rec;
        _broadcastHostEvent('api-session/added', <Object?>[rec.toSummaryJson()]);
        return <String, Object?>{'sessionId': id};

      case 'session/rename':
        final id = req['sessionId'] as String? ?? '';
        final title = req['title'] as String? ?? '';
        final rec = _sessions[id];
        if (rec == null) throw const DshRemoteException('session/not-found', 'Session not found');
        rec.title = title;
        rec.updatedAtMs = DateTime.now().millisecondsSinceEpoch;
        _appendRecord(rec, <String, Object?>{
          'seq': rec.nextSeq++,
          'time': rec.updatedAtMs,
          'type': 'session/title',
          'data': <String, Object?>{
            'title': title,
            'source': <String, Object?>{'kind': 'user'},
          },
        });
        return <String, Object?>{'title': title};

      case 'session/projections':
        final id = req['sessionId'] as String? ?? '';
        final rec = _sessions[id];
        if (rec == null) return null;
        return <String, Object?>{
          'asOfSeq': rec.cursor < 0 ? 0 : rec.cursor,
          'values': <String, Object?>{
            if (rec.title != null && rec.title!.isNotEmpty) 'title': rec.title,
            'inbox': <String, Object?>{'next-turn': <Object?>[], 'next-step': <Object?>[]},
          },
        };

      case 'session/updateQueue':
        return <String, Object?>{'ok': true};

      case 'session/fork':
        final sourceId = req['sessionId'] as String? ?? '';
        final atSeq = (req['atSeq'] as num?)?.toInt();
        final source = _sessions[sourceId];
        if (source == null) throw const DshRemoteException('session/not-found', 'Source session not found');
        final childId = 'sess-fork-${++_sessionCounter}';
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final child = _MockSessionRecord(
          sessionId: childId,
          createdAtMs: nowMs,
          updatedAtMs: nowMs,
          cwd: source.cwd,
          title: source.title,
          blank: false,
        );
        for (final record in source.records) {
          final event = record['event']! as Map<String, Object?>;
          final seq = event['seq']! as int;
          if (atSeq == null || seq <= atSeq) {
            child.records.add(jsonDecode(jsonEncode(record)) as Map<String, Object?>);
            if (seq >= child.nextSeq) child.nextSeq = seq + 1;
          }
        }
        child.turnCounter = source.turnCounter;
        _sessions[childId] = child;
        _broadcastHostEvent('api-session/added', <Object?>[child.toSummaryJson()]);
        return <String, Object?>{'sessionId': childId};

      case 'session/prompt':
        recordedPromptRequests.add(req);
        final sessionId = req['sessionId'] as String? ?? '';
        final rec = _sessions[sessionId];
        if (rec == null) throw const DshRemoteException('session/not-found', 'Session not found');
        if (autoCommitUserPrompt) {
          final requestId = req['requestId'] as String?;
          final contentRaw = req['content'] as List<Object?>? ?? const <Object?>[];
          final wireContent = <Map<String, Object?>>[];
          for (final part in contentRaw) {
            if (part is! Map) continue;
            final type = part['type'];
            if (type == 'text') {
              wireContent.add(<String, Object?>{'type': 'text', 'text': part['text'] ?? ''});
            } else if (type == 'image') {
              final attId = 'img-${++_uploadCounter}';
              final mediaType = part['mediaType'] as String? ?? 'image/png';
              final name = part['name'] as String?;
              final b64 = part['data'] as String? ?? '';
              final bytes = b64.isEmpty ? Uint8List(0) : base64Decode(b64);
              final att = ImageAttachment(
                attachmentId: attId,
                mediaType: mediaType,
                name: name,
                bytes: bytes.length,
              );
              _attachments[attId] = (attachment: att, bytes: bytes);
              wireContent.add(<String, Object?>{
                'type': 'image',
                'attachment': att.toJson(),
              });
            } else if (type == 'file') {
              final receiptId = part['receiptId'] as String? ?? '';
              wireContent.add(<String, Object?>{
                'type': 'file',
                'attachment': <String, Object?>{
                  'attachmentId': 'att-$receiptId',
                  'name': receiptId,
                },
              });
            }
          }
          final seq = rec.nextSeq++;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          rec.blank = false;
          rec.updatedAtMs = nowMs;
          _appendRecord(rec, <String, Object?>{
            'seq': seq,
            'time': nowMs,
            'type': 'user/message',
            'data': <String, Object?>{
              'id': 'u$seq',
              'role': 'user',
              'source': <String, Object?>{'kind': 'user', 'rpcId': ?requestId},
              'content': wireContent,
            },
          });
          _broadcastHostEvent('api-session/activity', <Object?>[sessionId, nowMs]);
        }
        return <String, Object?>{'accepted': true};

      case 'session/cancel':
        cancelCalls++;
        final sessionId = req['sessionId'] as String? ?? '';
        final rec = _sessions[sessionId];
        if (rec != null && rec.running) {
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          final active = rec.activeAttempt;
          rec.activeAttempt = null;
          if (active != null) {
            final fullText = (active['_textBuf'] as StringBuffer?)?.toString() ?? '';
            final fullReasoning = (active['_reasoningBuf'] as StringBuffer?)?.toString() ?? '';
            final model = active['_model'] as String? ?? 'deepseek-chat';
            final msgSeq = rec.nextSeq++;
            _broadcastFollowFrame(sessionId, <String, Object?>{
              'type': 'assistant-stream',
              'frame': <String, Object?>{
                'type': 'end',
                'attemptId': active['attemptId'],
                'revision': ++rec.assistantRevision,
                'index': active['nextIndex'],
                'outcome': <String, Object?>{
                  'kind': 'committed',
                  'eventType': 'assistant/message',
                  'seq': msgSeq,
                },
              },
            });
            _appendRecord(rec, <String, Object?>{
              'seq': msgSeq,
              'time': nowMs,
              'type': 'assistant/message',
              'data': <String, Object?>{
                'turn': rec.turnCounter,
                'step': 1,
                'interrupted': true,
                'message': <String, Object?>{
                  'id': 'a$msgSeq',
                  'role': 'assistant',
                  'source': <String, Object?>{'kind': 'model', 'model': model},
                  'content': <Map<String, Object?>>[
                    if (fullReasoning.isNotEmpty)
                      <String, Object?>{'type': 'reasoning', 'text': fullReasoning},
                    if (fullText.isNotEmpty)
                      <String, Object?>{'type': 'text', 'text': fullText},
                  ],
                },
              },
            });
          }
          rec.running = false;
          _appendRecord(rec, <String, Object?>{
            'seq': rec.nextSeq++,
            'time': nowMs + 1,
            'type': 'turn/end',
            'data': <String, Object?>{
              'turn': rec.turnCounter,
              'reason': <String, Object?>{
                'kind': 'aborted',
                'reason': <String, Object?>{'kind': 'user'},
              },
            },
          });
          _broadcastHostEvent('api-session/status', <Object?>[sessionId, false]);
        }
        return <String, Object?>{'accepted': true};

      case 'session/page':
        final address = _asStringKeyMap(req['address']);
        final sessionId = address['sessionId'] as String? ?? '';
        final rec = _sessions[sessionId];
        if (rec == null) throw const DshRemoteException('session/not-found', 'Session not found');
        final throughSeq = (req['throughSeq'] as num?)?.toInt() ?? rec.cursor;
        final beforeSeq = (req['beforeSeq'] as num?)?.toInt();
        final maxMessages = (req['maxMessages'] as num?)?.toInt() ?? 50;
        final eligible = <Map<String, Object?>>[
          for (final record in rec.records)
            if (((record['event']! as Map<String, Object?>)['seq']! as int) <= throughSeq &&
                (beforeSeq == null ||
                    ((record['event']! as Map<String, Object?>)['seq']! as int) < beforeSeq))
              record,
        ];
        final start = eligible.length > maxMessages ? eligible.length - maxMessages : 0;
        final page = eligible.sublist(start);
        return <String, Object?>{
          'records': page,
          'hasMore': start > 0,
        };

      case 'session/modelCatalog':
        return modelCatalogJson;

      case 'session/selectModel':
        final sessionId = req['sessionId'] as String? ?? '';
        final provider = req['provider'] as String? ?? '';
        final model = req['model'] as String? ?? '';
        final reasoningEffort = req['reasoningEffort'] as String?;
        final selected = ModelSelection(
          provider: provider,
          model: model,
          reasoningEffort: reasoningEffort,
        );
        final rec = _sessions[sessionId];
        if (rec != null) {
          rec.selectedModel = selected;
          _appendRecord(rec, <String, Object?>{
            'seq': rec.nextSeq++,
            'time': DateTime.now().millisecondsSinceEpoch,
            'type': 'model/selection',
            'data': selected.toJson(),
          });
        }
        return <String, Object?>{'selected': selected.toJson()};

      case 'session/attachment':
        final attMap = _asStringKeyMap(req['attachment']);
        final attId = (attMap['attachmentId'] as String?) ?? (req['attachmentId'] as String?) ?? '';
        final stored = _attachments[attId];
        if (stored == null) {
          throw const DshRemoteException('attachment/not-found', 'Attachment not found');
        }
        return <String, Object?>{
          'attachment': stored.attachment.toJson(),
          'data': base64Encode(stored.bytes),
        };

      case 'fileUploads/upload':
        final sessionId = args['agentId'] as String? ?? '';
        final data = req['data'] as String? ?? '';
        final name = req['name'] as String?;
        final bytes = data.isEmpty ? Uint8List(0) : base64Decode(data);
        recordedInlineUploads.add((sessionId: sessionId, name: name, bytes: bytes));
        final receiptId = 'inline-rcpt-${++_uploadCounter}';
        return <String, Object?>{
          'receiptId': receiptId,
          'file': <String, Object?>{
            'attachmentId': 'att-$receiptId',
            'name': ?name,
            'bytes': bytes.length,
          },
        };

      case 'commands/execute':
        final line = args['line'] as String? ?? '';
        return <String, Object?>{
          'commandId': 'cmd-1',
          'result': <String, Object?>{'kind': 'success', 'text': 'Executed $line'},
        };

      case 'skills/list':
        return <String, Object?>{'skills': <Object?>[]};

      case 'workspace/archiveSession':
        final sessionId = req['sessionId'] as String? ?? '';
        _archivedSessionIds.add(sessionId);
        pushWorkspaceArchived(_archivedSessionIds.toList(growable: false));
        return <String, Object?>{'archivedSessionIds': _archivedSessionIds.toList(growable: false)};

      case 'workspace/unarchiveSession':
        final sessionId = req['sessionId'] as String? ?? '';
        _archivedSessionIds.remove(sessionId);
        pushWorkspaceArchived(_archivedSessionIds.toList(growable: false));
        return <String, Object?>{'archivedSessionIds': _archivedSessionIds.toList(growable: false)};

      case r'$events/result':
        recordedEventResponses.add(args);
        final eventId = args['eventId'] as String? ?? '';
        final senderClientId = args['clientId'] as String? ?? '';
        _pendingWaterfalls.remove(eventId);
        for (final client in _muxClients) {
          if (client.clientId != senderClientId && client.eventsStreamId != null) {
            client.sendItem(client.eventsStreamId!, <String, Object?>{
              'type': 'cancel',
              'eventId': eventId,
            });
          }
        }
        return <String, Object?>{'ok': true};

      case 'credentials/describe':
        final refs = (args['refs'] as List<Object?>? ?? const <Object?>[]).whereType<String>();
        final out = <String, Object?>{};
        for (final ref in refs) {
          final entry = _credentials[ref];
          out[ref] = <String, Object?>{
            'configured': entry != null,
            'writable': entry?.writable ?? true,
            if (entry != null) 'source': entry.source,
          };
        }
        return out;

      case 'credentials/set':
        final ref = args['ref'] as String? ?? '';
        final value = args['value'] as String? ?? '';
        recordedCredentialsSet.add((ref: ref, value: value));
        _credentials[ref] = (value: value, source: 'file', writable: true);
        _broadcastHostEvent('credentials/reference-updated', <Object?>[ref]);
        return null;

      case 'credentials/unset':
        final ref = args['ref'] as String? ?? '';
        _credentials.remove(ref);
        _broadcastHostEvent('credentials/reference-updated', <Object?>[ref]);
        return null;

      case 'settings/describe':
        return <String, Object?>{
          'writable': true,
          'namespaces': <Map<String, Object?>>[
            _piAiNamespaceView(),
          ],
        };

      case 'settings/mutate':
        final ns = args['ns'] as String? ?? '';
        if (ns != piAiSettingsNs) {
          throw DshRemoteException('settings/not-found', 'Unknown settings namespace $ns');
        }
        final ops = args['ops'] as List<Object?>? ?? const <Object?>[];
        for (final rawOp in ops) {
          final op = _asStringKeyMap(rawOp);
          final kind = op['op'] as String?;
          final opPath = (op['path'] as List<Object?>? ?? const <Object?>[]).whereType<String>().toList();
          if (opPath.length == 2 && opPath[0] == 'providers') {
            final route = opPath[1];
            if (kind == 'set') {
              _customProviders[route] = _asStringKeyMap(op['value']);
            } else if (kind == 'unset') {
              _customProviders.remove(route);
            }
          }
        }
        _settingsRevision++;
        _broadcastHostEvent('settings/document-updated', <Object?>[piAiSettingsNs, _settingsRevision]);
        return _piAiNamespaceView();

      case 'llm/discoverModels':
        return <Map<String, Object?>>[
          <String, Object?>{'id': 'mock-model-1', 'name': 'Mock Model 1'},
        ];

      default:
        throw DshRemoteException('gateway/not-found', 'Unhandled mock RPC endpoint: $endpoint');
    }
  }

  Map<String, Object?> _piAiNamespaceView() => <String, Object?>{
    'ns': piAiSettingsNs,
    'revision': _settingsRevision,
    'value': <String, Object?>{
      'providers': Map<String, Object?>.of(_customProviders),
    },
    'user': <String, Object?>{
      'providers': Map<String, Object?>.of(_customProviders),
    },
  };

  Future<void> _handleMuxUpgrade(HttpRequest request) async {
    if (!_hasValidCookie(request)) {
      request.response
        ..statusCode = HttpStatus.unauthorized
        ..write('Unauthorized WebSocket upgrade');
      await request.response.close();
      return;
    }

    wsUpgradeCount++;
    final socket = await WebSocketTransformer.upgrade(request);
    final client = _MockMuxClient(
      clientId: 'mock-client-${++_clientCounter}',
      socket: socket,
    );
    _muxClients.add(client);

    socket.listen(
      (dynamic raw) {
        if (raw is! String) return;
        final frame = jsonDecode(raw) as Map<String, Object?>;
        final type = frame['type'] as String?;
        final streamId = frame['streamId'] as String? ?? '';
        switch (type) {
          case 'open':
            final endpoint = frame['endpoint'] as String? ?? '';
            final payload = _asStringKeyMap(frame['payload']);
            final args = _asStringKeyMap(payload['args']);
            _handleMuxOpen(client, streamId, endpoint, args);
          case 'cancel':
            if (client.eventsStreamId == streamId) client.eventsStreamId = null;
            client.followStreams.remove(streamId);
            client.workspaceStreams.remove(streamId);
          default:
            break;
        }
      },
      onDone: () {
        client.closed = true;
        _muxClients.remove(client);
      },
      onError: (Object _) {
        client.closed = true;
        _muxClients.remove(client);
      },
    );
  }

  /// Configurable initial snapshot window cap (defaults to honoring client's
  /// `maxMessages` so pagination tests can set a smaller cap if desired).
  int? maxSnapshotRecordsOverride;

  void _handleMuxOpen(
    _MockMuxClient client,
    String streamId,
    String endpoint,
    Map<String, Object?> args,
  ) {
    if (endpoint == hostEventsEndpoint) {
      client.eventsStreamId = streamId;
      client.sendItem(streamId, <String, Object?>{
        'type': 'ready',
        'clientId': client.clientId,
        'host': <String, Object?>{'home': '/home/mock'},
      });
      for (final waterfall in _pendingWaterfalls.values) {
        client.sendItem(streamId, waterfall);
      }
      return;
    }

    if (endpoint == 'workspace/follow' || endpoint == 'workspaces/watch') {
      client.workspaceStreams.add(streamId);
      client.sendItem(streamId, <String, Object?>{
        'type': 'baseline',
        'value': <String, Object?>{
          'items': <Object?>[],
          'archivedSessionIds': _archivedSessionIds.toList(growable: false),
          'pinnedSessionIds': <String>[],
        },
      });
      return;
    }

    if (endpoint == 'session/follow') {
      final req = _asStringKeyMap(args['request']);
      final address = _asStringKeyMap(req['address']);
      final sessionId = address['sessionId'] as String? ?? '';
      followedSessionIds.add(sessionId);

      final rec = _sessions[sessionId];
      if (rec == null) {
        client.sendError(streamId, 'session/not-found', 'Session $sessionId not found');
        return;
      }

      client.followStreams[streamId] = sessionId;
      final limit = maxSnapshotRecordsOverride ?? (req['maxMessages'] as num?)?.toInt() ?? 500;
      final start = rec.records.length > limit ? rec.records.length - limit : 0;
      final snapshotRecords = rec.records.sublist(start);
      final active = rec.activeAttempt;

      client.sendItem(streamId, <String, Object?>{
        'type': 'snapshot',
        'header': <String, Object?>{
          'id': rec.sessionId,
          'version': 4,
          'createdAt': rec.createdAtMs,
          'cwd': ?rec.cwd,
        },
        'cursor': rec.cursor,
        'records': snapshotRecords,
        'hasMore': start > 0,
        'projections': <String, Object?>{
          'asOfSeq': rec.cursor < 0 ? 0 : rec.cursor,
          'values': <String, Object?>{
            if (rec.title != null && rec.title!.isNotEmpty) 'title': rec.title,
            if (rec.selectedModel != null)
              'modelSelection': <String, Object?>{'next': rec.selectedModel!.toJson()},
          },
        },
        'assistantStream': <String, Object?>{
          'revision': rec.assistantRevision,
          if (active != null)
            'activeAttempt': <String, Object?>{
              'attemptId': active['attemptId'],
              'startedAfterSeq': active['startedAfterSeq'],
              'turn': active['turn'],
              'step': active['step'],
              'nextIndex': active['nextIndex'],
              'stream': active['stream'],
            },
        },
      });
      return;
    }

    client.sendError(streamId, 'gateway/not-found', 'Unhandled mux stream: $endpoint');
  }

  void _appendRecord(_MockSessionRecord rec, Map<String, Object?> event, {bool broadcast = true}) {
    final record = <String, Object?>{'event': event};
    rec.records.add(record);
    if (broadcast) {
      _broadcastFollowFrame(rec.sessionId, <String, Object?>{'type': 'event', 'event': event});
    }
  }

  void _broadcastFollowFrame(String sessionId, Map<String, Object?> frame) {
    for (final client in _muxClients) {
      for (final entry in client.followStreams.entries) {
        if (entry.value == sessionId) {
          client.sendItem(entry.key, frame);
        }
      }
    }
  }

  void _broadcastHostEvent(String eventName, List<Object?> args) {
    _broadcastRawHostFrame(<String, Object?>{
      'type': 'emit',
      'event': eventName,
      'args': args,
    });
  }

  void _broadcastRawHostFrame(Map<String, Object?> frame) {
    for (final client in _muxClients) {
      final streamId = client.eventsStreamId;
      if (streamId != null) {
        client.sendItem(streamId, frame);
      }
    }
  }

  void _broadcastWorkspaceFrame(Map<String, Object?> frame) {
    for (final client in _muxClients) {
      for (final streamId in client.workspaceStreams) {
        client.sendItem(streamId, frame);
      }
    }
  }

  Future<void> _writeRpcOk(HttpRequest request, String rpcId, Object? value) async {
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(
        jsonEncode(<String, Object?>{
          'type': 'server-response',
          'rpcId': rpcId,
          'result': <String, Object?>{
            'ok': true,
            'value': ?value,
          },
        }),
      );
    await request.response.close();
  }

  Future<void> _writeRpcError(
    HttpRequest request,
    String rpcId,
    String code,
    String message,
  ) async {
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(
        jsonEncode(<String, Object?>{
          'type': 'server-response',
          'rpcId': rpcId,
          'result': <String, Object?>{
            'ok': false,
            'error': <String, Object?>{'code': code, 'message': message, 'details': <String, Object?>{}},
          },
        }),
      );
    await request.response.close();
  }

  static Map<String, Object?> _asStringKeyMap(Object? raw) {
    if (raw is! Map) return <String, Object?>{};
    return <String, Object?>{
      for (final entry in raw.entries) entry.key.toString(): entry.value,
    };
  }

  static Map<String, Object?> _usageJson(TokenUsage usage) => <String, Object?>{
    'inputTokens': usage.inputTokens,
    'outputTokens': usage.outputTokens,
    'totalTokens': ?usage.totalTokens,
    'cacheReadTokens': ?usage.cacheReadTokens,
    'cacheWriteTokens': ?usage.cacheWriteTokens,
    'reasoningTokens': ?usage.reasoningTokens,
  };
}
