import 'package:dsh_client/dsh_client.dart';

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
        .replaceAll(RegExp(r'[\r\n]+'), ' ')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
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
            RegExp(r'</\s*details\s*>', caseSensitive: false),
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
