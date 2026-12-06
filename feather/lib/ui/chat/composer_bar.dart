import 'dart:async';
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
import '../../theme/feather_theme.dart';
import 'model_picker_sheet.dart';

const int _kMaxImageBytes = 20 * 1024 * 1024;
const int _kMaxFileBytes = 25 * 1024 * 1024;
const int _kMaxAttachments = 8;

class _QueuedImage {
  const _QueuedImage({required this.name, required this.bytes, required this.mediaType});

  final String name;
  final Uint8List bytes;
  final String mediaType;
}

class _QueuedFile {
  const _QueuedFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

/// Signature DeepSeek-inspired rounded mobile composer with hairline border,
/// inline attachment tray, compact model pill, and crisp send/stop action.
class ComposerBar extends ConsumerStatefulWidget {
  const ComposerBar({super.key, required this.onOpenSettings});

  final VoidCallback onOpenSettings;

  @override
  ConsumerState<ComposerBar> createState() => _ComposerBarState();
}

class _ComposerBarState extends ConsumerState<ComposerBar> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final List<_QueuedImage> _images = [];
  final List<_QueuedFile> _files = [];
  bool _focused = false;
  bool _hasText = false;
  bool _picking = false;
  bool _togglingThink = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
    _controller.addListener(_onTextChange);
  }

  void _onFocusChange() {
    if (_focused != _focusNode.hasFocus) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  void _onTextChange() {
    final nextHasText = _controller.text.trim().isNotEmpty;
    if (nextHasText != _hasText) {
      setState(() => _hasText = nextHasText);
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _controller.removeListener(_onTextChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  int get _attachmentCount => _images.length + _files.length;

  bool get _hasDraft => _hasText || _images.isNotEmpty || _files.isNotEmpty;

  String? _sniffImageMediaType(Uint8List bytes) {
    bool matches(int offset, List<int> sig) {
      if (bytes.length < offset + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (bytes[offset + i] != sig[i]) return false;
      }
      return true;
    }

    if (matches(0, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) return 'image/png';
    if (matches(0, const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
    if (matches(0, const [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
    if (matches(0, const [0x52, 0x49, 0x46, 0x46]) && matches(8, const [0x57, 0x45, 0x42, 0x50])) {
      return 'image/webp';
    }
    return null;
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickImages() async {
    if (_picking) return;
    final remaining = _kMaxAttachments - _attachmentCount;
    if (remaining <= 0) {
      _showSnack('Maximum $_kMaxAttachments attachments per message.');
      return;
    }
    setState(() => _picking = true);
    try {
      final picker = ImagePicker();
      final List<XFile> picked;
      if (remaining == 1) {
        final single = await picker.pickImage(
          source: ImageSource.gallery,
          maxWidth: 2560,
          maxHeight: 2560,
          imageQuality: 88,
          requestFullMetadata: false,
        );
        picked = single == null ? const [] : [single];
      } else {
        picked = await picker.pickMultiImage(
          maxWidth: 2560,
          maxHeight: 2560,
          imageQuality: 88,
          limit: remaining,
          requestFullMetadata: false,
        );
      }
      if (!mounted || picked.isEmpty) return;
      final added = <_QueuedImage>[];
      for (final file in picked.take(remaining)) {
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty || bytes.length > _kMaxImageBytes) {
          _showSnack('Skipped ${file.name} (empty or over 20 MB).');
          continue;
        }
        final mediaType = _sniffImageMediaType(bytes) ?? 'image/jpeg';
        added.add(_QueuedImage(name: file.name, bytes: bytes, mediaType: mediaType));
      }
      if (!mounted) return;
      if (added.isNotEmpty) setState(() => _images.addAll(added));
    } catch (e) {
      _showSnack('Could not pick image: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _pickFiles() async {
    if (_picking) return;
    final remaining = _kMaxAttachments - _attachmentCount;
    if (remaining <= 0) {
      _showSnack('Maximum $_kMaxAttachments attachments per message.');
      return;
    }
    setState(() => _picking = true);
    try {
      final picked = await FilePicker.pickFiles();
      if (!mounted || picked.isEmpty) return;
      final addedImages = <_QueuedImage>[];
      final addedFiles = <_QueuedFile>[];
      var count = 0;
      for (final file in picked) {
        if (count >= remaining) break;
        final knownLength = file.lengthSync();
        if (knownLength != null && knownLength > _kMaxFileBytes) {
          _showSnack('Skipped ${file.name} (exceeds 25 MB).');
          continue;
        }
        final builder = BytesBuilder(copy: false);
        var tooLarge = false;
        await for (final chunk in file.readAsByteStream()) {
          if (builder.length + chunk.length > _kMaxFileBytes) {
            tooLarge = true;
            break;
          }
          builder.add(chunk);
        }
        if (tooLarge) {
          _showSnack('Skipped ${file.name} (exceeds 25 MB).');
          continue;
        }
        final bytes = builder.takeBytes();
        if (bytes.isEmpty) continue;
        final imageType = _sniffImageMediaType(bytes);
        if (imageType != null && bytes.length <= _kMaxImageBytes) {
          addedImages.add(_QueuedImage(name: file.name, bytes: bytes, mediaType: imageType));
        } else {
          addedFiles.add(_QueuedFile(name: file.name, bytes: bytes));
        }
        count++;
      }
      if (!mounted) return;
      if (addedImages.isNotEmpty || addedFiles.isNotEmpty) {
        setState(() {
          _images.addAll(addedImages);
          _files.addAll(addedFiles);
        });
      }
    } catch (e) {
      _showSnack('Could not pick file: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _toggleDeepThink() async {
    if (_togglingThink) return;
    setState(() => _togglingThink = true);
    try {
      await ref.read(chatProvider.notifier).toggleDeepThink();
    } catch (e) {
      if (mounted && ref.read(chatProvider).error == null) {
        _showSnack('Could not toggle DeepThink: $e');
      }
    } finally {
      if (mounted) setState(() => _togglingThink = false);
    }
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty && _images.isEmpty && _files.isEmpty) return;
    if (!ref.read(connectionProvider).isConnected) {
      _showSnack('Connect to a local or remote engine before sending.');
      return;
    }
    final images = [
      for (final img in _images) PromptImage.fromBytes(img.bytes, mediaType: img.mediaType, name: img.name),
    ];
    final files = [
      for (final f in _files) (name: f.name, bytes: f.bytes),
    ];

    _controller.clear();
    setState(() {
      _hasText = false;
      _images.clear();
      _files.clear();
    });

    await ref.read(chatProvider.notifier).sendMessage(text, images: images, files: files);
  }

  String _modelLabel(ModelCatalog? catalog, String? currentProvider, String? currentModel) {
    final currentId = currentModel ?? catalog?.defaultSelection?.model;
    final provider = currentProvider ?? catalog?.defaultSelection?.provider;
    if (currentId == null || currentId.isEmpty) return 'Select model';
    if (catalog != null) {
      for (final m in catalog.models) {
        if (m.id == currentId && (provider == null || m.provider == provider)) {
          return m.name;
        }
      }
    }
    return currentId;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final running = ref.watch(chatProvider.select((s) => s.running));
    final sending = ref.watch(chatProvider.select((s) => s.sending));
    final (catalog, currentProvider, currentModel, effort) = ref.watch(
      chatProvider.select((s) => (s.catalog, s.currentProvider, s.currentModel, s.currentReasoningEffort)),
    );
    final chatNotifier = ref.read(chatProvider.notifier);
    final canToggleDeepThink = chatNotifier.canToggleDeepThink;
    final isDeepThinkActive = chatNotifier.isDeepThinkActive;
    final hasThinking = effort != null && effort.isNotEmpty && effort != 'off';
    final canSend = _hasDraft && !sending;
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        child: AnimatedContainer(
          duration: FeatherStyle.animFast,
          curve: FeatherStyle.animCurve,
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: _focused ? c.accent.withValues(alpha: 0.75) : c.border,
              width: 1,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_images.isNotEmpty || _files.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < _images.length; i++)
                          _AttachmentChip(
                            label: _images[i].name,
                            leading: ClipRRect(
                              borderRadius: BorderRadius.circular(5),
                              child: Image.memory(
                                _images[i].bytes,
                                width: 22,
                                height: 22,
                                fit: BoxFit.cover,
                                cacheWidth: 64,
                              ),
                            ),
                            onRemove: () => setState(() => _images.removeAt(i)),
                          ),
                        for (var i = 0; i < _files.length; i++)
                          _AttachmentChip(
                            label: '${_files[i].name} · ${_formatBytes(_files[i].bytes.length)}',
                            leading: Icon(Icons.description_outlined, size: 15, color: c.inkSecondary),
                            onRemove: () => setState(() => _files.removeAt(i)),
                          ),
                      ],
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                child: TextField(
                  controller: _controller,
                  focusNode: _focusNode,
                  minLines: 1,
                  maxLines: 6,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  style: TextStyle(fontSize: 15, height: 1.45, color: c.ink),
                  decoration: InputDecoration(
                    hintText: 'Message DSH...',
                    hintStyle: TextStyle(fontSize: 15, color: c.inkMuted),
                    filled: false,
                    isCollapsed: true,
                    contentPadding: const EdgeInsets.symmetric(vertical: 4),
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 8, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: InkWell(
                              onTap: () => unawaited(
                                showModelPickerSheet(context, onOpenSettings: widget.onOpenSettings),
                              ),
                              borderRadius: BorderRadius.circular(16),
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: c.bg,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(color: c.border, width: 1),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (hasThinking && !canToggleDeepThink) ...[
                                      Icon(Icons.psychology_alt_outlined, size: 14, color: c.accent),
                                      const SizedBox(width: 5),
                                    ],
                                    Flexible(
                                      child: Text(
                                        _modelLabel(catalog, currentProvider, currentModel),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w500,
                                          color: c.ink,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                    Icon(Icons.keyboard_arrow_down_rounded, size: 16, color: c.inkMuted),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (canToggleDeepThink) ...[
                            const SizedBox(width: 6),
                            Tooltip(
                              message: isDeepThinkActive ? 'Disable DeepThink' : 'Enable DeepThink',
                              child: InkWell(
                                onTap: _togglingThink ? null : () => unawaited(_toggleDeepThink()),
                                borderRadius: BorderRadius.circular(16),
                                child: AnimatedContainer(
                                  duration: FeatherStyle.animFast,
                                  curve: FeatherStyle.animCurve,
                                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: isDeepThinkActive ? c.accentSoft : c.surfaceRaised,
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: isDeepThinkActive ? c.accent : c.border,
                                      width: 1,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.psychology_alt_outlined,
                                        size: 14,
                                        color: isDeepThinkActive ? c.accent : c.inkSecondary,
                                      ),
                                      const SizedBox(width: 4),
                                      Text(
                                        'DeepThink',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: isDeepThinkActive ? FontWeight.w600 : FontWeight.w500,
                                          color: isDeepThinkActive ? c.accent : c.inkSecondary,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      onPressed: _picking ? null : _pickImages,
                      tooltip: 'Attach image',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                      padding: EdgeInsets.zero,
                      icon: Icon(Icons.image_outlined, size: 20, color: c.inkSecondary),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      onPressed: _picking ? null : _pickFiles,
                      tooltip: 'Attach file',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
                      padding: EdgeInsets.zero,
                      icon: Icon(Icons.attach_file_rounded, size: 20, color: c.inkSecondary),
                    ),
                    const SizedBox(width: 6),
                    if (running)
                      Material(
                        color: c.ink,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => unawaited(ref.read(chatProvider.notifier).cancelTurn()),
                          child: SizedBox.square(
                            dimension: 34,
                            child: Icon(Icons.stop_rounded, size: 18, color: c.bg),
                          ),
                        ),
                      )
                    else
                      Material(
                        color: canSend ? c.accent : c.surfaceRaised,
                        shape: const CircleBorder(),
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: canSend ? _send : null,
                          child: SizedBox.square(
                            dimension: 34,
                            child: sending
                                ? Padding(
                                    padding: const EdgeInsets.all(9),
                                    child: CircularProgressIndicator(strokeWidth: 1.8, color: c.inkMuted),
                                  )
                                : Icon(
                                    Icons.arrow_upward_rounded,
                                    size: 19,
                                    color: canSend ? onPrimary : c.inkMuted,
                                  ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AttachmentChip extends StatelessWidget {
  const _AttachmentChip({
    required this.label,
    required this.leading,
    required this.onRemove,
  });

  final String label;
  final Widget leading;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    return Container(
      margin: const EdgeInsets.only(right: 6),
      padding: const EdgeInsets.fromLTRB(6, 4, 4, 4),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          leading,
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 130),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: c.ink),
            ),
          ),
          const SizedBox(width: 4),
          InkWell(
            onTap: onRemove,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.all(2),
              child: Icon(Icons.close_rounded, size: 14, color: c.inkMuted),
            ),
          ),
        ],
      ),
    );
  }
}
