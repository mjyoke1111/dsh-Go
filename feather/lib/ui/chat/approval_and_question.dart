import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';

import '../../theme/feather_theme.dart';

/// Inline approval banner shown directly above the composer when a tool call
/// requires human confirmation.
class ApprovalBanner extends StatefulWidget {
  const ApprovalBanner({
    super.key,
    required this.request,
    required this.onRespond,
    this.onAllowAlways,
    this.argumentsPreview,
  });

  final ApprovalRequest request;
  final Future<void> Function(ApprovalRequest request, ApprovalDecision decision) onRespond;
  final Future<void> Function(ApprovalRequest request)? onAllowAlways;
  final String? argumentsPreview;

  @override
  State<ApprovalBanner> createState() => _ApprovalBannerState();
}

class _ApprovalBannerState extends State<ApprovalBanner> {
  bool _busy = false;

  Future<void> _handleDecision(ApprovalDecision decision) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.onRespond(widget.request, decision);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleAllowAlways() async {
    final callback = widget.onAllowAlways;
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (callback != null) {
        await callback(widget.request);
      } else {
        await widget.onRespond(widget.request, ApprovalDecision.allowOnce);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final req = widget.request;
    final summary = req.describe();
    final preview = widget.argumentsPreview?.trim();

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.warning.withValues(alpha: 0.65), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.shield_outlined, size: 16, color: c.warning),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'Approve tool: ${req.toolName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.ink),
                ),
              ),
              if (_busy)
                SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 1.8, color: c.accent),
                ),
            ],
          ),
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 5),
            Text(
              summary,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, height: 1.4, color: c.inkSecondary),
            ),
          ],
          if (preview != null && preview.isNotEmpty) ...[
            const SizedBox(height: 7),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: c.codeBg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.border, width: 1),
              ),
              constraints: const BoxConstraints(maxHeight: 84),
              child: SingleChildScrollView(
                child: SelectableText(
                  preview,
                  style: FeatherStyle.mono(fontSize: 12, height: 1.4, color: c.ink),
                ),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => _handleDecision(ApprovalDecision.reject),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.danger,
                    side: BorderSide(color: c.border),
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  child: const Text('Deny'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  onPressed: _busy ? null : () => _handleDecision(ApprovalDecision.allowOnce),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  child: const Text('Allow Once'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _handleAllowAlways,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: c.ink,
                    side: BorderSide(color: c.border),
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                  ),
                  child: const Text('Allow Always', maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Inline question card for `ask_user_question` requests above the composer.
class QuestionBanner extends StatefulWidget {
  const QuestionBanner({
    super.key,
    required this.request,
    required this.onAnswer,
    required this.onReject,
  });

  final UserQuestionRequest request;
  final Future<void> Function(UserQuestionRequest request, List<QuestionAnswer> answers) onAnswer;
  final Future<void> Function(UserQuestionRequest request) onReject;

  @override
  State<QuestionBanner> createState() => _QuestionBannerState();
}

class _QuestionBannerState extends State<QuestionBanner> {
  late List<Set<int>> _selected;
  late List<TextEditingController> _customControllers;
  bool _submitting = false;
  bool _lastCanSubmit = false;

  @override
  void initState() {
    super.initState();
    _initFields();
  }

  @override
  void didUpdateWidget(QuestionBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.request.eventId != widget.request.eventId) {
      for (final c in _customControllers) {
        c.dispose();
      }
      _initFields();
    }
  }

  void _initFields() {
    final count = widget.request.questions.length;
    _selected = List.generate(count, (_) => <int>{});
    _customControllers = List.generate(count, (_) => TextEditingController());
    _lastCanSubmit = false;
  }

  @override
  void dispose() {
    for (final c in _customControllers) {
      c.dispose();
    }
    super.dispose();
  }

  bool get _canSubmit {
    for (var i = 0; i < widget.request.questions.length; i++) {
      if (_selected[i].isEmpty && _customControllers[i].text.trim().isEmpty) {
        return false;
      }
    }
    return widget.request.questions.isNotEmpty;
  }

  void _toggleOption(int qIndex, int optIndex, bool multiSelect) {
    setState(() {
      final picked = _selected[qIndex];
      if (multiSelect) {
        if (!picked.remove(optIndex)) picked.add(optIndex);
      } else {
        picked
          ..clear()
          ..add(optIndex);
        _customControllers[qIndex].clear();
      }
      _lastCanSubmit = _canSubmit;
    });
  }

  Future<void> _submit() async {
    if (_submitting || !_canSubmit) return;
    setState(() => _submitting = true);
    final questions = widget.request.questions;
    final answers = [
      for (var i = 0; i < questions.length; i++)
        QuestionAnswer(
          questions[i].id,
          selected: [
            for (var j = 0; j < questions[i].options.length; j++)
              if (_selected[i].contains(j)) questions[i].options[j].label,
          ],
          custom: _customControllers[i].text.trim().isEmpty ? null : _customControllers[i].text.trim(),
        ),
    ];
    try {
      await widget.onAnswer(widget.request, answers);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _skip() async {
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      await widget.onReject(widget.request);
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final questions = widget.request.questions;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.all(12),
      constraints: const BoxConstraints(maxHeight: 340),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.accent.withValues(alpha: 0.5), width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.help_outline_rounded, size: 16, color: c.accent),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  questions.length == 1 ? (questions.first.header ?? 'Question') : 'Questions (${questions.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.ink),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < questions.length; i++) ...[
                    if (i > 0) ...[
                      const SizedBox(height: 10),
                      Divider(color: c.border, height: 1),
                      const SizedBox(height: 10),
                    ],
                    _buildQuestion(context, i, questions[i]),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _submitting ? null : _skip,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  child: const Text('Skip'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                flex: 2,
                child: FilledButton(
                  onPressed: !_submitting && _canSubmit ? _submit : null,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 36),
                    textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                  ),
                  child: _submitting
                      ? SizedBox.square(
                          dimension: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: Theme.of(context).colorScheme.onPrimary,
                          ),
                        )
                      : const Text('Submit'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildQuestion(BuildContext context, int qIndex, UserQuestion q) {
    final c = context.featherColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(q.question, style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500, height: 1.4, color: c.ink)),
        if (q.detail != null && q.detail!.trim().isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            q.detail!.trim(),
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12.5, height: 1.4, color: c.inkSecondary),
          ),
        ],
        if (q.options.isNotEmpty) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var j = 0; j < q.options.length; j++) _buildOptionTile(context, qIndex, j, q.options[j], q.multiSelect),
            ],
          ),
        ],
        const SizedBox(height: 8),
        TextField(
          controller: _customControllers[qIndex],
          onChanged: (value) {
            var needsRebuild = false;
            if (!q.multiSelect && value.trim().isNotEmpty && _selected[qIndex].isNotEmpty) {
              _selected[qIndex].clear();
              needsRebuild = true;
            }
            final nextCanSubmit = _canSubmit;
            if (nextCanSubmit != _lastCanSubmit) {
              _lastCanSubmit = nextCanSubmit;
              needsRebuild = true;
            }
            if (needsRebuild) setState(() {});
          },
          style: TextStyle(fontSize: 13, color: c.ink),
          decoration: InputDecoration(
            hintText: q.options.isEmpty ? 'Type your answer...' : 'Or enter a custom answer...',
            fillColor: c.bg,
            contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          ),
        ),
      ],
    );
  }

  Widget _buildOptionTile(BuildContext context, int qIndex, int optIndex, QuestionOption opt, bool multi) {
    final c = context.featherColors;
    final selected = _selected[qIndex].contains(optIndex);
    return InkWell(
      onTap: _submitting ? null : () => _toggleOption(qIndex, optIndex, multi),
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: FeatherStyle.animFast,
        curve: FeatherStyle.animCurve,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : c.bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? c.accent : c.border, width: 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  multi
                      ? (selected ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded)
                      : (selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded),
                  size: 14,
                  color: selected ? c.accent : c.inkMuted,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    opt.label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected ? c.accent : c.ink,
                    ),
                  ),
                ),
              ],
            ),
            if (opt.description != null && opt.description!.trim().isNotEmpty) ...[
              const SizedBox(height: 2),
              Padding(
                padding: const EdgeInsets.only(left: 20),
                child: Text(
                  opt.description!.trim(),
                  style: TextStyle(fontSize: 11.5, color: c.inkSecondary),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
