import 'dart:math' as math;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../theme/feather_theme.dart';

enum SlashCommandKind { local, host, skill }

/// Represents a single selectable entry in [SlashCommandPalette].
class SlashCommandEntry {
  const SlashCommandEntry({
    required this.command,
    required this.description,
    required this.kind,
    required this.icon,
  });

  /// Leading slash command token (e.g. `'/model'`, `'/compact'`, `'/review'`).
  final String command;
  final String description;
  final SlashCommandKind kind;
  final IconData icon;
}

const List<SlashCommandEntry> kBuiltInSlashCommands = [
  SlashCommandEntry(
    command: '/new',
    description: 'Start a new conversation',
    kind: SlashCommandKind.local,
    icon: Icons.add_rounded,
  ),
  SlashCommandEntry(
    command: '/clear',
    description: 'Clear view and open a fresh chat',
    kind: SlashCommandKind.local,
    icon: Icons.cleaning_services_outlined,
  ),
  SlashCommandEntry(
    command: '/model',
    description: 'Switch model or reasoning effort',
    kind: SlashCommandKind.local,
    icon: Icons.tune_rounded,
  ),
  SlashCommandEntry(
    command: '/think',
    description: 'Toggle DeepThink reasoning',
    kind: SlashCommandKind.local,
    icon: Icons.psychology_alt_outlined,
  ),
  SlashCommandEntry(
    command: '/copy',
    description: 'Copy conversation as Markdown',
    kind: SlashCommandKind.local,
    icon: Icons.copy_all_rounded,
  ),
  SlashCommandEntry(
    command: '/search',
    description: 'Search messages in this chat',
    kind: SlashCommandKind.local,
    icon: Icons.search_rounded,
  ),
  SlashCommandEntry(
    command: '/outline',
    description: 'Jump to any turn in this chat',
    kind: SlashCommandKind.local,
    icon: Icons.format_list_numbered_rounded,
  ),
  SlashCommandEntry(
    command: '/compact',
    description: 'Compact conversation context on host',
    kind: SlashCommandKind.host,
    icon: Icons.compress_rounded,
  ),
  SlashCommandEntry(
    command: '/templates',
    description: 'Insert or manage prompt templates',
    kind: SlashCommandKind.local,
    icon: Icons.auto_fix_high_outlined,
  ),
  SlashCommandEntry(
    command: '/perf',
    description: 'Open performance & diagnostics',
    kind: SlashCommandKind.local,
    icon: Icons.speed_rounded,
  ),
  SlashCommandEntry(
    command: '/export',
    description: 'Inspect stats & export (.md / .json)',
    kind: SlashCommandKind.local,
    icon: Icons.ios_share_rounded,
  ),
  SlashCommandEntry(
    command: '/logs',
    description: 'View local engine logs',
    kind: SlashCommandKind.local,
    icon: Icons.receipt_long_outlined,
  ),
];

/// Floating autocomplete palette shown above the composer when typing `/...`.
class SlashCommandPalette extends StatelessWidget {
  const SlashCommandPalette({
    super.key,
    required this.query,
    required this.skills,
    required this.loadingSkills,
    required this.onSelect,
    this.maxHeight = 220,
    this.highlightedIndex,
  });

  /// Current slash query starting with `'/'` (e.g. `'/'`, `'/mo'`).
  final String query;
  final List<SkillInfo> skills;
  final bool loadingSkills;
  final ValueChanged<SlashCommandEntry> onSelect;
  final double maxHeight;
  final int? highlightedIndex;

  static List<SlashCommandEntry> filterEntries(String query, List<SkillInfo> skills) {
    final filter = query.startsWith('/') ? query.substring(1).toLowerCase() : query.toLowerCase();
    final builtInNames = <String>{
      for (final item in kBuiltInSlashCommands) item.command.toLowerCase(),
    };
    final all = <SlashCommandEntry>[
      ...kBuiltInSlashCommands,
      for (final skill in skills)
        if (skill.name.trim().isNotEmpty && !builtInNames.contains('/${skill.name.trim().toLowerCase()}'))
          SlashCommandEntry(
            command: '/${skill.name.trim()}',
            description: skill.description.trim().isNotEmpty
                ? skill.description.trim()
                : (skill.whenToUse?.trim().isNotEmpty == true ? skill.whenToUse!.trim() : 'Run host skill'),
            kind: SlashCommandKind.skill,
            icon: Icons.auto_awesome_outlined,
          ),
    ];

    if (filter.isEmpty) return all;

    final prefixMatches = <SlashCommandEntry>[];
    final substringMatches = <SlashCommandEntry>[];
    for (final entry in all) {
      final token = entry.command.substring(1).toLowerCase();
      if (token.startsWith(filter)) {
        prefixMatches.add(entry);
      } else if (token.contains(filter) || entry.description.toLowerCase().contains(filter)) {
        substringMatches.add(entry);
      }
    }
    return [...prefixMatches, ...substringMatches];
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final entries = filterEntries(query, skills);
    if (entries.isEmpty && !loadingSkills) {
      return const SizedBox.shrink();
    }

    final screenHeight = MediaQuery.sizeOf(context).height;
    final localBottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final scaffoldBottomInset =
        Scaffold.maybeOf(context)?.context.getInheritedWidgetOfExactType<MediaQuery>()?.data.viewInsets.bottom ?? 0.0;
    final availableHeight = math.max(0.0, screenHeight - math.max(localBottomInset, scaffoldBottomInset));
    final safeMaxHeight = math.max(0.0, maxHeight);
    if (safeMaxHeight <= 0) {
      return const SizedBox.shrink();
    }
    final desiredHeight = math.max(36.0, availableHeight * 0.34);
    final effectiveMaxHeight = math.min(safeMaxHeight, desiredHeight);

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      constraints: BoxConstraints(maxHeight: effectiveMaxHeight),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.border, width: 1),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(13),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (loadingSkills && effectiveMaxHeight >= 32.0)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 7, 12, 4),
                child: Row(
                  children: [
                    SizedBox.square(
                      dimension: 11,
                      child: CircularProgressIndicator(strokeWidth: 1.5, color: c.accent),
                    ),
                    const SizedBox(width: 7),
                    Flexible(
                      child: Text(
                        'Loading skills...',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: c.inkMuted),
                      ),
                    ),
                  ],
                ),
              ),
            if (entries.isNotEmpty)
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => Divider(color: c.border, height: 1),
                  itemBuilder: (context, index) {
                    final entry = entries[index];
                    final isHighlighted =
                        highlightedIndex != null &&
                        entries.isNotEmpty &&
                        index == highlightedIndex!.clamp(0, entries.length - 1);
                    final tag = switch (entry.kind) {
                      SlashCommandKind.local => null,
                      SlashCommandKind.host => 'host',
                      SlashCommandKind.skill => 'skill',
                    };
                    return Material(
                      color: isHighlighted ? c.accentSoft.withValues(alpha: 0.7) : Colors.transparent,
                      child: InkWell(
                        onTap: () => onSelect(entry),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                          child: Row(
                            children: [
                              Icon(entry.icon, size: 16, color: isHighlighted ? c.accent : c.inkSecondary),
                              const SizedBox(width: 9),
                            Flexible(
                              flex: 2,
                              child: Text(
                                entry.command,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: FeatherStyle.mono(
                                  fontSize: 12.5,
                                  height: 1.2,
                                  fontWeight: FontWeight.w600,
                                  color: c.ink,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 3,
                              child: Text(
                                entry.description,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: c.inkMuted),
                              ),
                            ),
                            if (tag != null) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                decoration: BoxDecoration(
                                  color: entry.kind == SlashCommandKind.skill ? c.accentSoft : c.surface,
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(
                                    color: entry.kind == SlashCommandKind.skill
                                        ? c.accent.withValues(alpha: 0.35)
                                        : c.border,
                                    width: 1,
                                  ),
                                ),
                                child: Text(
                                  tag,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    color: entry.kind == SlashCommandKind.skill ? c.accent : c.inkMuted,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}
