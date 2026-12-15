import 'dart:convert';

import 'package:dsh_client/dsh_client.dart';

final RegExp _kLineBreakPattern = RegExp(r'[\r\n]+');
final RegExp _kMultiSpacePattern = RegExp(r'\s{2,}');
final RegExp _kClosingDetailsPattern = RegExp(r'</\s*details\s*>', caseSensitive: false);

/// Formats a chat transcript into clean Markdown suitable for sharing or export.
String formatTranscriptMarkdown({
  String? title,
  required List<ChatItem> items,
}) {
  final out = StringBuffer();
  void addSection(String section) {
    if (out.isNotEmpty) out.write('\n\n');
    out.write(section);
  }

  final trimmedTitle = title?.trim();
  if (trimmedTitle != null && trimmedTitle.isNotEmpty) {
    final singleLineTitle = trimmedTitle
        .replaceAll(_kLineBreakPattern, ' ')
        .replaceAll(_kMultiSpacePattern, ' ')
        .trim();
    if (singleLineTitle.isNotEmpty) {
      addSection('# $singleLineTitle');
    }
  }

  for (final item in items) {
    switch (item) {
      case UserChatItem():
        final body = item.text.trim();
        final attachmentNames = <String>[
          for (final image in item.images)
            if (image.name != null && image.name!.trim().isNotEmpty) image.name!.trim() else 'image',
          for (final file in item.files)
            if (file.name != null && file.name!.trim().isNotEmpty) file.name!.trim() else 'file',
        ];
        final section = StringBuffer('## User');
        if (body.isNotEmpty) {
          section
            ..write('\n\n')
            ..write(body);
        }
        if (attachmentNames.isNotEmpty) {
          section
            ..write('\n\n_Attachments: ')
            ..write(attachmentNames.join(', '))
            ..write('_');
        }
        addSection(section.toString());

      case AssistantChatItem():
        final reasoning = item.reasoning.trim();
        final text = item.text.trim();
        final section = StringBuffer('## Assistant');
        if (reasoning.isNotEmpty) {
          final escapedReasoning = reasoning.replaceAllMapped(
            _kClosingDetailsPattern,
            (match) => '&lt;/${match.group(0)!.substring(2)}',
          );
          section
            ..write('\n\n<details>\n<summary>Thought process</summary>\n\n')
            ..write(escapedReasoning)
            ..write('\n</details>');
        }
        if (text.isNotEmpty) {
          section
            ..write('\n\n')
            ..write(text);
        }
        addSection(section.toString());

      case ToolChatItem():
        final toolName = item.name.trim().isEmpty ? 'tool' : item.name.trim();
        addSection('> Tool `$toolName` (${item.status.name})');

      case NoticeChatItem():
        final noticeLines = item.text
            .trim()
            .replaceAll('\r\n', '\n')
            .replaceAll('\r', '\n')
            .split('\n');
        final firstLine = noticeLines.isEmpty ? '' : noticeLines.first;
        final section = StringBuffer('> Note (${item.kind}): $firstLine');
        for (var i = 1; i < noticeLines.length; i++) {
          section
            ..write('\n> ')
            ..write(noticeLines[i]);
        }
        addSection(section.toString());
    }
  }

  return out.toString();
}

/// Aggregate turn, tool, code-block, reasoning, and token statistics for a
/// chat transcript.
class SessionTranscriptStats {
  const SessionTranscriptStats({
    this.userTurns = 0,
    this.assistantTurns = 0,
    this.toolCalls = 0,
    this.failedTools = 0,
    this.codeBlocks = 0,
    this.reasoningBlocks = 0,
    this.totalInputTokens = 0,
    this.totalOutputTokens = 0,
    this.totalCachedTokens = 0,
  });

  final int userTurns;
  final int assistantTurns;
  final int toolCalls;
  final int failedTools;
  final int codeBlocks;
  final int reasoningBlocks;
  final int totalInputTokens;
  final int totalOutputTokens;
  final int totalCachedTokens;

  int get totalTokens => totalInputTokens + totalOutputTokens + totalCachedTokens;

  Map<String, Object?> toJson() => <String, Object?>{
    'userTurns': userTurns,
    'assistantTurns': assistantTurns,
    'toolCalls': toolCalls,
    'failedTools': failedTools,
    'codeBlocks': codeBlocks,
    'reasoningBlocks': reasoningBlocks,
    'totalInputTokens': totalInputTokens,
    'totalOutputTokens': totalOutputTokens,
    'totalCachedTokens': totalCachedTokens,
  };

  @override
  bool operator ==(Object other) =>
      other is SessionTranscriptStats &&
      other.userTurns == userTurns &&
      other.assistantTurns == assistantTurns &&
      other.toolCalls == toolCalls &&
      other.failedTools == failedTools &&
      other.codeBlocks == codeBlocks &&
      other.reasoningBlocks == reasoningBlocks &&
      other.totalInputTokens == totalInputTokens &&
      other.totalOutputTokens == totalOutputTokens &&
      other.totalCachedTokens == totalCachedTokens;

  @override
  int get hashCode => Object.hash(
    userTurns,
    assistantTurns,
    toolCalls,
    failedTools,
    codeBlocks,
    reasoningBlocks,
    totalInputTokens,
    totalOutputTokens,
    totalCachedTokens,
  );
}

class _ExtractedCodeBlock {
  const _ExtractedCodeBlock({
    required this.fence,
    required this.infoString,
    required this.content,
  });

  final String fence;
  final String infoString;
  final String content;
}

final RegExp _kOpeningFencePattern = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');

List<_ExtractedCodeBlock> _extractFencedCodeBlocks(String markdown) {
  if (markdown.isEmpty) return const <_ExtractedCodeBlock>[];
  final lines = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final blocks = <_ExtractedCodeBlock>[];

  String? activeFence;
  String? activeFenceChar;
  var activeFenceLen = 0;
  var activeInfo = '';
  final bodyLines = <String>[];

  for (final line in lines) {
    if (activeFence == null) {
      final match = _kOpeningFencePattern.firstMatch(line);
      if (match == null) continue;
      final fence = match.group(1)!;
      final info = match.group(2)!.trim();
      // CommonMark forbids backticks in the info string of a backtick code fence.
      if (fence.startsWith('`') && info.contains('`')) continue;
      activeFence = fence;
      activeFenceChar = fence[0];
      activeFenceLen = fence.length;
      activeInfo = info;
      bodyLines.clear();
    } else {
      final trimmedLeft = _stripUpToThreeSpaces(line);
      if (_isClosingFence(trimmedLeft, activeFenceChar!, activeFenceLen)) {
        blocks.add(
          _ExtractedCodeBlock(
            fence: activeFence,
            infoString: activeInfo,
            content: bodyLines.join('\n'),
          ),
        );
        activeFence = null;
        activeFenceChar = null;
        activeFenceLen = 0;
        activeInfo = '';
        bodyLines.clear();
      } else {
        bodyLines.add(line);
      }
    }
  }

  if (activeFence != null && bodyLines.isNotEmpty) {
    blocks.add(
      _ExtractedCodeBlock(
        fence: activeFence,
        infoString: activeInfo,
        content: bodyLines.join('\n'),
      ),
    );
  }

  return blocks;
}

String _stripUpToThreeSpaces(String line) {
  var spaces = 0;
  while (spaces < 3 && spaces < line.length && line.codeUnitAt(spaces) == 0x20) {
    spaces++;
  }
  return spaces == 0 ? line : line.substring(spaces);
}

bool _isClosingFence(String trimmedLeft, String fenceChar, int minLength) {
  final charCode = fenceChar.codeUnitAt(0);
  var count = 0;
  while (count < trimmedLeft.length && trimmedLeft.codeUnitAt(count) == charCode) {
    count++;
  }
  if (count < minLength) return false;
  for (var i = count; i < trimmedLeft.length; i++) {
    final unit = trimmedLeft.codeUnitAt(i);
    if (unit != 0x20 && unit != 0x09) return false;
  }
  return true;
}

/// Counts fenced code blocks in [markdown] using a zero-allocation index scan
/// that matches `_extractFencedCodeBlocks(markdown).length` identically.
int _countFencedCodeBlocks(String markdown) {
  final len = markdown.length;
  if (len == 0) return 0;

  var count = 0;
  var activeFenceChar = 0;
  var activeFenceLen = 0;
  var hasBodyLine = false;

  var pos = 0;
  var hasMore = true;
  while (hasMore) {
    final lineStart = pos;
    var lineEnd = pos;
    while (lineEnd < len) {
      final unit = markdown.codeUnitAt(lineEnd);
      if (unit == 0x0A || unit == 0x0D) break;
      lineEnd++;
    }
    if (lineEnd < len) {
      if (markdown.codeUnitAt(lineEnd) == 0x0D &&
          lineEnd + 1 < len &&
          markdown.codeUnitAt(lineEnd + 1) == 0x0A) {
        pos = lineEnd + 2;
      } else {
        pos = lineEnd + 1;
      }
      hasMore = true;
    } else {
      hasMore = false;
    }

    var spaces = 0;
    while (spaces < 3 && lineStart + spaces < lineEnd && markdown.codeUnitAt(lineStart + spaces) == 0x20) {
      spaces++;
    }
    final i = lineStart + spaces;

    if (activeFenceChar == 0) {
      if (i >= lineEnd) continue;
      final ch = markdown.codeUnitAt(i);
      if (ch != 0x60 && ch != 0x7E) continue;
      var fenceLen = 0;
      while (i + fenceLen < lineEnd && markdown.codeUnitAt(i + fenceLen) == ch) {
        fenceLen++;
      }
      if (fenceLen < 3) continue;
      if (ch == 0x60) {
        var hasBacktickInInfo = false;
        for (var j = i + fenceLen; j < lineEnd; j++) {
          if (markdown.codeUnitAt(j) == 0x60) {
            hasBacktickInInfo = true;
            break;
          }
        }
        if (hasBacktickInInfo) continue;
      }
      activeFenceChar = ch;
      activeFenceLen = fenceLen;
      hasBodyLine = false;
    } else {
      var closeLen = 0;
      while (i + closeLen < lineEnd && markdown.codeUnitAt(i + closeLen) == activeFenceChar) {
        closeLen++;
      }
      var isClosing = closeLen >= activeFenceLen;
      if (isClosing) {
        for (var j = i + closeLen; j < lineEnd; j++) {
          final unit = markdown.codeUnitAt(j);
          if (unit != 0x20 && unit != 0x09) {
            isClosing = false;
            break;
          }
        }
      }
      if (isClosing) {
        count++;
        activeFenceChar = 0;
        activeFenceLen = 0;
        hasBodyLine = false;
      } else {
        hasBodyLine = true;
      }
    }
  }

  if (activeFenceChar != 0 && hasBodyLine) {
    count++;
  }
  return count;
}

/// Computes aggregate turn, tool, code-block, reasoning, and token usage stats
/// across [items].
SessionTranscriptStats computeSessionStats(List<ChatItem> items) {
  var userTurns = 0;
  var assistantTurns = 0;
  var toolCalls = 0;
  var failedTools = 0;
  var codeBlocks = 0;
  var reasoningBlocks = 0;
  var totalInputTokens = 0;
  var totalOutputTokens = 0;
  var totalCachedTokens = 0;

  for (final item in items) {
    switch (item) {
      case UserChatItem():
        userTurns++;

      case AssistantChatItem():
        assistantTurns++;
        if (item.reasoning.trim().isNotEmpty) {
          reasoningBlocks++;
        }
        codeBlocks += _countFencedCodeBlocks(item.text);
        final usage = item.usage;
        if (usage != null) {
          if (usage.inputTokens > 0) {
            totalInputTokens += usage.inputTokens;
          }
          if (usage.outputTokens > 0) {
            totalOutputTokens += usage.outputTokens;
          }
          final cacheRead = usage.cacheReadTokens ?? 0;
          if (cacheRead > 0) {
            totalCachedTokens += cacheRead;
          }
          final cacheWrite = usage.cacheWriteTokens ?? 0;
          if (cacheWrite > 0) {
            totalCachedTokens += cacheWrite;
          }
        }

      case ToolChatItem():
        toolCalls++;
        if (item.status == ToolStatus.failed || item.failure != null) {
          failedTools++;
        }

      case NoticeChatItem():
        break;
    }
  }

  return SessionTranscriptStats(
    userTurns: userTurns,
    assistantTurns: assistantTurns,
    toolCalls: toolCalls,
    failedTools: failedTools,
    codeBlocks: codeBlocks,
    reasoningBlocks: reasoningBlocks,
    totalInputTokens: totalInputTokens,
    totalOutputTokens: totalOutputTokens,
    totalCachedTokens: totalCachedTokens,
  );
}

/// Formats [items] into pretty-printed JSON containing schema version, UTC
/// ISO-8601 `exportedAt` timestamp, aggregate `stats`, and clean serialized
/// turns, tools, and notices.
///
/// Pass precomputed [stats] when already available to avoid scanning [items]
/// twice.
String formatTranscriptJson(
  List<ChatItem> items, {
  String? title,
  String? sessionId,
  SessionTranscriptStats? stats,
}) {
  final resolvedStats = stats ?? computeSessionStats(items);
  final trimmedTitle = title?.trim();
  final normalizedTitle = trimmedTitle != null && trimmedTitle.isNotEmpty ? trimmedTitle : null;
  final trimmedSessionId = sessionId?.trim();
  final normalizedSessionId =
      trimmedSessionId != null && trimmedSessionId.isNotEmpty ? trimmedSessionId : null;

  final payload = <String, Object?>{
    'schemaVersion': 1,
    'exportedAt': DateTime.now().toUtc().toIso8601String(),
    'sessionId': ?normalizedSessionId,
    'title': ?normalizedTitle,
    'stats': resolvedStats.toJson(),
    'items': <Map<String, Object?>>[for (final item in items) _serializeChatItem(item)],
  };
  return const JsonEncoder.withIndent('  ').convert(payload);
}

Map<String, Object?> _serializeChatItem(ChatItem item) {
  switch (item) {
    case UserChatItem():
      final attachments = <Map<String, Object?>>[
        for (final image in item.images)
          <String, Object?>{
            'type': 'image',
            'name': image.name != null && image.name!.trim().isNotEmpty
                ? image.name!.trim()
                : 'image',
            if (image.mediaType.isNotEmpty) 'mediaType': image.mediaType,
            'bytes': ?image.bytes,
          },
        for (final file in item.files)
          <String, Object?>{
            'type': 'file',
            'name': file.name != null && file.name!.trim().isNotEmpty
                ? file.name!.trim()
                : 'file',
            'bytes': ?file.bytes,
          },
      ];
      return <String, Object?>{
        'type': 'user',
        'seq': item.seq,
        'timestamp': item.time.toUtc().toIso8601String(),
        'text': item.text,
        if (attachments.isNotEmpty) 'attachments': attachments,
      };

    case AssistantChatItem():
      final usage = item.usage;
      final trimmedModel = item.model?.trim();
      final model = trimmedModel != null && trimmedModel.isNotEmpty ? trimmedModel : null;
      final timestamp = item.time?.toUtc().toIso8601String();
      final hasReasoning = item.reasoning.trim().isNotEmpty;
      return <String, Object?>{
        'type': 'assistant',
        'id': item.id,
        'seq': ?item.seq,
        'timestamp': ?timestamp,
        'model': ?model,
        'text': item.text,
        if (hasReasoning) 'reasoning': item.reasoning,
        if (item.interrupted) 'interrupted': true,
        if (usage != null)
          'usage': <String, Object?>{
            'inputTokens': usage.inputTokens,
            'outputTokens': usage.outputTokens,
            'totalTokens': ?usage.totalTokens,
            'cacheReadTokens': ?usage.cacheReadTokens,
            'cacheWriteTokens': ?usage.cacheWriteTokens,
            'reasoningTokens': ?usage.reasoningTokens,
          },
      };

    case ToolChatItem():
      final result = item.resultText;
      final failure = item.failure;
      return <String, Object?>{
        'type': 'tool',
        'callId': item.callId,
        'seq': ?item.seq,
        'name': item.name,
        'status': item.status.name,
        if (item.arguments.isNotEmpty) 'arguments': item.arguments,
        if (result.isNotEmpty) 'result': result,
        if (failure != null)
          'failure': <String, Object?>{
            'name': failure.name,
            'code': failure.code,
            'reason': ?failure.reason,
          },
      };

    case NoticeChatItem():
      final failure = item.failure;
      return <String, Object?>{
        'type': 'notice',
        'seq': item.seq,
        'kind': item.kind,
        'text': item.text,
        if (failure != null)
          'failure': <String, Object?>{
            'code': failure.code,
            'message': failure.message,
            'status': ?failure.status,
          },
      };
  }
}

/// Extracts all fenced code blocks from assistant turns with turn headers.
///
/// Returns an empty string when [items] contains no fenced code blocks in
/// assistant turns.
String formatTranscriptCodeBlocks(List<ChatItem> items) {
  final out = StringBuffer();
  var assistantTurn = 0;

  for (final item in items) {
    if (item is! AssistantChatItem) continue;
    assistantTurn++;
    final blocks = _extractFencedCodeBlocks(item.text);
    if (blocks.isEmpty) continue;

    if (out.isNotEmpty) {
      out.write('\n\n');
    }
    out.write('## Assistant Turn $assistantTurn');
    for (final block in blocks) {
      out
        ..write('\n\n')
        ..write(block.fence)
        ..write(block.infoString)
        ..write('\n');
      if (block.content.isNotEmpty) {
        out
          ..write(block.content)
          ..write('\n');
      }
      out.write(block.fence);
    }
  }

  return out.toString();
}
