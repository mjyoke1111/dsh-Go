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
    addSection('# $trimmedTitle');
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
          section
            ..write('\n\n<details>\n<summary>Thought process</summary>\n\n')
            ..write(reasoning)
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
        addSection('> Note (${item.kind}): ${item.text.trim()}');
    }
  }

  return out.toString();
}
