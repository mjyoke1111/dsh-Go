import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/feather_platform.dart';
import '../../state/chat_state.dart';
import '../../state/connection_state.dart';
import '../../state/crash_log.dart';
import '../../state/drafts_state.dart';
import '../../state/haptics.dart';
import '../../state/hosts_state.dart';
import '../../state/sessions_state.dart';
import '../../state/settings_state.dart';
import '../../theme/feather_theme.dart';
import '../settings/diagnostics_page.dart';
import '../widgets/engine_logs_sheet.dart';
import 'conversation_outline_sheet.dart';
import 'empty_chat_canvas.dart';
import 'model_picker_sheet.dart';
import 'session_export_sheet.dart';
import 'slash_command_palette.dart';

export 'empty_chat_canvas.dart'
    show ComposerPromptInsertion, PromptTemplatesSheet, composerPromptInsertionProvider, showPromptTemplatesSheet;

const int _kMaxImageBytes = 20 * 1024 * 1024;
const int _kMaxFileBytes = 25 * 1024 * 1024;
const int _kMaxAttachments = 8;
const int _kIsolateBase64ThresholdBytes = 64 * 1024;
const int _kMaxConcurrentImageEncodes = 2;

class _QueuedImage {
  _QueuedImage({
    required this.name,
    required this.bytes,
    required this.mediaType,
    required int thumbnailDimension,
  }) : previewProvider = ResizeImage(
         MemoryImage(bytes),
         width: thumbnailDimension,
         height: thumbnailDimension,
       );

  final String name;
  final Uint8List bytes;
  final String mediaType;
  final ImageProvider<Object> previewProvider;

  void evictPreview() {
    unawaited(previewProvider.evict());
  }
}

class _QueuedFile {
  const _QueuedFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

/// Signature DeepSeek-inspired rounded mobile composer with hairline border,
/// per-session draft persistence, edit-and-resend mode, slash-command palette,
/// background base64 image encoding, compact model pill, and crisp send/stop.
class ComposerBar extends ConsumerStatefulWidget {
  const ComposerBar({
    super.key,
    required this.onOpenSettings,
    this.editingMessage,
    this.onCancelEdit,
    this.onOpenSearch,
    this.onOpenOutline,
    this.onOpenExport,
    this.onCopyMarkdown,
    this.onNewChat,
    this.onOpenDiagnostics,
    this.onViewLogs,
    this.maxPaletteHeight = 220,
    this.compactHeight = false,
  });

  final VoidCallback onOpenSettings;
  final UserChatItem? editingMessage;
  final VoidCallback? onCancelEdit;
  final VoidCallback? onOpenSearch;
  final VoidCallback? onOpenOutline;
  final VoidCallback? onOpenExport;
  final VoidCallback? onCopyMarkdown;
  final VoidCallback? onNewChat;
  final VoidCallback? onOpenDiagnostics;
  final VoidCallback? onViewLogs;
  final double maxPaletteHeight;
  final bool compactHeight;

  /// Runs asynchronous [task] over [items] with bounded [maxConcurrency] while
  /// preserving exact input order. Used for background image base64 encoding to
  /// cap peak RAM on multi-attachment sends.
  @visibleForTesting
  static Future<List<T>> runBoundedConcurrency<T, I>(
    List<I> items,
    Future<T> Function(I item) task, {
    int maxConcurrency = _kMaxConcurrentImageEncodes,
  }) async {
    if (items.isEmpty) return const [];
    final results = List<T?>.filled(items.length, null);
    var nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        final index = nextIndex++;
        if (index >= items.length) return;
        results[index] = await task(items[index]);
      }
    }

    final workerCount = math.min(math.max(1, maxConcurrency), items.length);
    await Future.wait([
      for (var w = 0; w < workerCount; w++) worker(),
    ]);
    return [
      for (final value in results) value as T,
    ];
  }

  @override
  ConsumerState<ComposerBar> createState() => _ComposerBarState();
}

class _ComposerBarState extends ConsumerState<ComposerBar> {
  static final RegExp _slashQueryRegex = RegExp(r'^/[a-zA-Z0-9_-]*$');

  static bool _isTrimWhitespace(int cu) {
    if (cu <= 0x20) {
      return cu == 0x20 || (cu >= 0x09 && cu <= 0x0D);
    }
    if (cu < 0x85) return false;
    return cu == 0x0085 ||
        cu == 0x00A0 ||
        cu == 0x1680 ||
        (cu >= 0x2000 && cu <= 0x200A) ||
        cu == 0x2028 ||
        cu == 0x2029 ||
        cu == 0x202F ||
        cu == 0x205F ||
        cu == 0x3000 ||
        cu == 0xFEFF;
  }

  /// Zero-allocation check equivalent to `s.trim().isNotEmpty` that exits in
  /// O(1) on normal typing whenever either end is non-whitespace.
  static bool _hasNonWhitespace(String s) {
    final len = s.length;
    if (len == 0) return false;
    if (!_isTrimWhitespace(s.codeUnitAt(0)) || !_isTrimWhitespace(s.codeUnitAt(len - 1))) {
      return true;
    }
    for (var i = 1; i < len - 1; i++) {
      if (!_isTrimWhitespace(s.codeUnitAt(i))) return true;
    }
    return false;
  }

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  final List<_QueuedImage> _images = [];
  final List<_QueuedFile> _files = [];

  bool _focused = false;
  bool _hasText = false;
  bool _picking = false;
  bool _encoding = false;
  bool _togglingThink = false;
  bool _updatingController = false;

  String _currentDraftKey = kNewSessionDraftKey;
  String _currentHostId = HostProfile.localId;
  String? _slashQuery;
  int _slashSelectedIndex = 0;
  List<SkillInfo> _skills = const [];
  bool _skillsLoaded = false;
  bool _loadingSkills = false;

  late final ContentInsertionConfiguration _contentInsertionConfig = ContentInsertionConfiguration(
    allowedMimeTypes: const <String>['image/png', 'image/jpeg', 'image/gif', 'image/webp'],
    onContentInserted: _onContentInserted,
  );

  @override
  void initState() {
    super.initState();
    _focusNode.onKeyEvent = _handleKeyEvent;
    _focusNode.addListener(_onFocusChange);
    _controller.addListener(_onTextChange);
    final activeId = ref.read(activeSessionIdProvider);
    _currentDraftKey = activeId ?? kNewSessionDraftKey;
    _currentHostId = ref.read(hostsProvider).activeHostId;
    _restoreDraft(_currentDraftKey, hostId: _currentHostId, notify: false);
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    // Never hijack navigation or confirmation keys during active CJK IME composition.
    if (!_controller.value.composing.isCollapsed) return KeyEventResult.ignored;

    final key = event.logicalKey;
    final slashOpen = _slashQuery != null && widget.editingMessage == null;

    if (slashOpen) {
      if (key == LogicalKeyboardKey.escape && event is KeyDownEvent) {
        setState(() {
          _slashQuery = null;
          _slashSelectedIndex = 0;
        });
        return KeyEventResult.handled;
      }
      final entries = SlashCommandPalette.filterEntries(_slashQuery!, _skills);
      if (entries.isNotEmpty) {
        if (key == LogicalKeyboardKey.arrowDown) {
          setState(() => _slashSelectedIndex = (_slashSelectedIndex + 1) % entries.length);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.arrowUp) {
          setState(() => _slashSelectedIndex = (_slashSelectedIndex - 1 + entries.length) % entries.length);
          return KeyEventResult.handled;
        }
        if (event is KeyDownEvent &&
            (key == LogicalKeyboardKey.tab ||
                ((key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) &&
                    !HardwareKeyboard.instance.isShiftPressed))) {
          final target = entries[_slashSelectedIndex.clamp(0, entries.length - 1)];
          _onSelectSlashCommand(target);
          return KeyEventResult.handled;
        }
      }
    }

    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    if (key == LogicalKeyboardKey.escape) {
      if (widget.editingMessage != null) {
        widget.onCancelEdit?.call();
        _restoreDraft(_currentDraftKey);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      final hasCtrlOrMeta = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
      final hasShift = HardwareKeyboard.instance.isShiftPressed;
      final isDesktop = ref.read(featherPlatformProvider).isDesktop;
      if (hasCtrlOrMeta || (isDesktop && !hasShift)) {
        final sending = ref.read(chatProvider).sending;
        final isEditing = widget.editingMessage != null;
        final canSend = (isEditing ? _hasText : _hasDraft) && !sending && !_encoding;
        if (canSend) {
          unawaited(_send());
        }
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  void didUpdateWidget(ComposerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextEdit = widget.editingMessage;
    final prevEdit = oldWidget.editingMessage;
    if (nextEdit != null && nextEdit.key != prevEdit?.key) {
      _setControllerText(nextEdit.text.trim(), syncDraft: false, notify: false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    } else if (nextEdit == null && prevEdit != null) {
      _restoreDraft(_currentDraftKey, notify: false);
    }
  }

  void _restoreDraft(String draftKey, {String? hostId, bool notify = true}) {
    final targetHostId = hostId ?? _currentHostId;
    final saved = ref.read(draftsProvider.notifier).draftFor(draftKey, hostId: targetHostId);
    _setControllerText(saved, syncDraft: false, notify: notify);
  }

  void _setControllerText(String text, {required bool syncDraft, bool notify = true}) {
    _updatingController = true;
    try {
      _controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
    } finally {
      _updatingController = false;
    }
    _syncTextDerivedState(writeDraft: syncDraft, notify: notify);
  }

  void _onFocusChange() {
    if (_focused != _focusNode.hasFocus) {
      setState(() => _focused = _focusNode.hasFocus);
    }
  }

  void _onTextChange() {
    if (_updatingController) return;
    _syncTextDerivedState(writeDraft: widget.editingMessage == null, notify: true);
  }

  void _syncTextDerivedState({required bool writeDraft, required bool notify}) {
    final raw = _controller.text;
    if (writeDraft) {
      ref.read(draftsProvider.notifier).setDraft(_currentDraftKey, raw, hostId: _currentHostId);
    }
    final nextHasText = _hasNonWhitespace(raw);
    final nextSlashQuery =
        widget.editingMessage == null &&
            _images.isEmpty &&
            _files.isEmpty &&
            raw.isNotEmpty &&
            raw.codeUnitAt(0) == 0x2F &&
            _slashQueryRegex.hasMatch(raw)
        ? raw
        : null;

    if (nextSlashQuery != null && !_skillsLoaded && !_loadingSkills) {
      Future<void>.microtask(() {
        if (mounted) unawaited(_ensureSkillsLoaded());
      });
    }

    if (nextHasText != _hasText || nextSlashQuery != _slashQuery) {
      final resetSelection = nextSlashQuery != _slashQuery;
      if (notify && mounted) {
        setState(() {
          _hasText = nextHasText;
          _slashQuery = nextSlashQuery;
          if (resetSelection) _slashSelectedIndex = 0;
        });
      } else {
        _hasText = nextHasText;
        _slashQuery = nextSlashQuery;
        if (resetSelection) _slashSelectedIndex = 0;
      }
    }
  }

  Future<void> _ensureSkillsLoaded() async {
    if (!ref.read(connectionProvider).isConnected) return;
    final sid = ref.read(chatProvider).sessionId ?? ref.read(activeSessionIdProvider);
    if (sid == null) return;
    if (_loadingSkills || _skillsLoaded) return;
    setState(() => _loadingSkills = true);
    try {
      final fetched = await ref.read(chatProvider.notifier).fetchAvailableSkills();
      if (!mounted) return;
      final currentSid = ref.read(chatProvider).sessionId ?? ref.read(activeSessionIdProvider);
      if (currentSid != sid) return;
      setState(() {
        _skills = fetched;
        _skillsLoaded = true;
      });
    } on Object {
      // Keep _skillsLoaded = false so transient RPC failures can retry cleanly.
    } finally {
      if (mounted) setState(() => _loadingSkills = false);
    }
  }

  @override
  void dispose() {
    for (final img in _images) {
      img.evictPreview();
    }
    _images.clear();
    _focusNode.removeListener(_onFocusChange);
    _controller.removeListener(_onTextChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  _QueuedImage _createQueuedImage({
    required String name,
    required Uint8List bytes,
    required String mediaType,
  }) {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 2.0;
    final thumbnailDim = (22 * dpr).round().clamp(48, 96);
    return _QueuedImage(
      name: name,
      bytes: bytes,
      mediaType: mediaType,
      thumbnailDimension: thumbnailDim,
    );
  }

  String _extensionForMediaType(String mediaType) {
    return switch (mediaType.toLowerCase()) {
      'image/png' => 'png',
      'image/jpeg' => 'jpg',
      'image/gif' => 'gif',
      'image/webp' => 'webp',
      _ => 'img',
    };
  }

  void _onContentInserted(KeyboardInsertedContent content) {
    if (!mounted || _encoding || widget.editingMessage != null) return;
    if (_attachmentCount >= _kMaxAttachments) {
      _showSnack('Maximum $_kMaxAttachments attachments per message.');
      return;
    }
    final bytes = content.data;
    if (bytes == null || bytes.isEmpty) return;
    if (bytes.length > _kMaxImageBytes) {
      _showSnack('Skipped pasted image (exceeds 20 MB).');
      return;
    }
    final sniffed = _sniffImageMediaType(bytes);
    final mime = content.mimeType.trim().toLowerCase();
    final mediaType = sniffed ?? (mime.startsWith('image/') ? mime : null);
    if (mediaType == null) {
      _showSnack('Skipped pasted image (unsupported image format).');
      return;
    }
    final uri = Uri.tryParse(content.uri);
    final rawName = uri != null && uri.pathSegments.isNotEmpty ? uri.pathSegments.last.trim() : '';
    final fileName = rawName.isNotEmpty ? rawName : 'pasted-image.${_extensionForMediaType(mediaType)}';
    setState(() {
      _images.add(_createQueuedImage(name: fileName, bytes: bytes, mediaType: mediaType));
      _slashQuery = null;
      _slashSelectedIndex = 0;
    });
  }

  int get _attachmentCount => _images.length + _files.length;

  bool get _hasDraft => _hasText || _images.isNotEmpty || _files.isNotEmpty;

  bool get _hapticsEnabled => ref.read(settingsProvider).hapticsEnabled;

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

  String? _imageMediaTypeFromExtension(String? ext) {
    return switch (ext?.toLowerCase()) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'heic' => 'image/heic',
      'heif' => 'image/heif',
      'bmp' => 'image/bmp',
      _ => null,
    };
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  void _showSnack(String message) {
    if (!mounted) return;
    final safeMessage = FeatherCrashLog.redact(message);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(safeMessage)));
  }

  Future<void> _pickImages() async {
    if (_picking || _encoding) return;
    final remaining = _kMaxAttachments - _attachmentCount;
    if (remaining <= 0) {
      _showSnack('Maximum $_kMaxAttachments attachments per message.');
      return;
    }
    setState(() => _picking = true);
    try {
      final List<PlatformFile> picked;
      if (remaining == 1) {
        final single = await FilePicker.pickFile(
          type: FileType.image,
          compressionQuality: 88,
        );
        picked = single == null ? const [] : [single];
      } else {
        picked = await FilePicker.pickFiles(
          type: FileType.image,
          compressionQuality: 88,
        );
      }
      if (!mounted || picked.isEmpty) return;
      final added = <_QueuedImage>[];
      for (final file in picked.take(remaining)) {
        final knownLength = file.lengthSync();
        if (knownLength != null && knownLength > _kMaxImageBytes) {
          _showSnack('Skipped ${file.name} (exceeds 20 MB).');
          continue;
        }
        final builder = BytesBuilder(copy: false);
        var tooLarge = false;
        await for (final chunk in file.readAsByteStream()) {
          if (builder.length + chunk.length > _kMaxImageBytes) {
            tooLarge = true;
            break;
          }
          builder.add(chunk);
        }
        if (tooLarge) {
          _showSnack('Skipped ${file.name} (exceeds 20 MB).');
          continue;
        }
        final bytes = builder.takeBytes();
        if (bytes.isEmpty) {
          _showSnack('Skipped ${file.name} (empty).');
          continue;
        }
        final mediaType = _sniffImageMediaType(bytes) ?? _imageMediaTypeFromExtension(file.extension);
        if (mediaType == null) {
          _showSnack('Skipped ${file.name} (unsupported image format).');
          continue;
        }
        added.add(_createQueuedImage(name: file.name, bytes: bytes, mediaType: mediaType));
      }
      if (!mounted) return;
      if (added.isNotEmpty) {
        setState(() {
          _images.addAll(added);
          _slashQuery = null;
        });
      }
    } catch (e) {
      _showSnack('Could not pick image: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _pickFiles() async {
    if (_picking || _encoding) return;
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
          addedImages.add(_createQueuedImage(name: file.name, bytes: bytes, mediaType: imageType));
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
          _slashQuery = null;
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
    FeatherHaptics.light(_hapticsEnabled);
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

  bool _tryHandleLocalSlashCommand(String trimmed) {
    final cmd = trimmed.toLowerCase();
    switch (cmd) {
      case '/new':
      case '/clear':
        _clearComposerAndDraft();
        if (widget.onNewChat != null) {
          widget.onNewChat!();
        } else {
          ref.read(activeSessionIdProvider.notifier).select(null);
        }
        return true;
      case '/model':
        _clearComposerAndDraft();
        unawaited(showModelPickerSheet(context, onOpenSettings: widget.onOpenSettings));
        return true;
      case '/think':
        _clearComposerAndDraft();
        if (ref.read(chatProvider.notifier).canToggleDeepThink) {
          unawaited(_toggleDeepThink());
        } else {
          _showSnack('Active model does not support toggling DeepThink.');
        }
        return true;
      case '/copy':
        _clearComposerAndDraft();
        widget.onCopyMarkdown?.call();
        return true;
      case '/export':
        _clearComposerAndDraft();
        if (widget.onOpenExport != null) {
          widget.onOpenExport!();
        } else {
          final chat = ref.read(chatProvider);
          unawaited(
            showSessionExportSheet(
              context,
              items: chat.items,
              title: chat.title,
              sessionId: chat.sessionId,
            ),
          );
        }
        return true;
      case '/outline':
        _clearComposerAndDraft();
        if (widget.onOpenOutline != null) {
          widget.onOpenOutline!();
        } else {
          final chat = ref.read(chatProvider);
          unawaited(
            showConversationOutlineSheet(
              context,
              items: chat.items,
              onJumpToItem: (_, _) {},
            ),
          );
        }
        return true;
      case '/search':
        _clearComposerAndDraft();
        widget.onOpenSearch?.call();
        return true;
      case '/templates':
        _clearComposerAndDraft();
        unawaited(
          showPromptTemplatesSheet(
            context,
            onInsert: _insertTemplatePrompt,
          ),
        );
        return true;
      case '/perf':
        _clearComposerAndDraft();
        if (widget.onOpenDiagnostics != null) {
          widget.onOpenDiagnostics!();
        } else {
          unawaited(
            Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const DiagnosticsPage()),
            ),
          );
        }
        return true;
      case '/logs':
        _clearComposerAndDraft();
        if (widget.onViewLogs != null) {
          widget.onViewLogs!();
        } else {
          unawaited(showEngineLogsSheet(context, ref));
        }
        return true;
      default:
        return false;
    }
  }

  void _insertTemplatePrompt(String prompt) {
    if (!_hasNonWhitespace(prompt)) return;
    if (widget.editingMessage != null) {
      widget.onCancelEdit?.call();
    }
    final existing = _controller.text;
    final nextText = !_hasNonWhitespace(existing) ? prompt : '$existing\n$prompt';
    _setControllerText(nextText, syncDraft: true);
    _focusNode.requestFocus();
  }

  void _clearAttachments() {
    if (_images.isEmpty && _files.isEmpty) return;
    for (final img in _images) {
      img.evictPreview();
    }
    setState(() {
      _images.clear();
      _files.clear();
    });
  }

  void _clearComposerAndDraft() {
    ref.read(draftsProvider.notifier).clearDraft(_currentDraftKey, hostId: _currentHostId);
    _setControllerText('', syncDraft: false);
  }

  void _onSelectSlashCommand(SlashCommandEntry entry) {
    FeatherHaptics.selection(_hapticsEnabled);
    if (entry.kind == SlashCommandKind.local) {
      _tryHandleLocalSlashCommand(entry.command);
      return;
    }
    if (entry.kind == SlashCommandKind.host) {
      _setControllerText(entry.command, syncDraft: false);
      unawaited(_send());
      return;
    }
    // Skill: populate `/skill ` so the user can add optional arguments or send immediately.
    _setControllerText('${entry.command} ', syncDraft: true);
    _focusNode.requestFocus();
  }

  static Future<PromptImage> _encodePromptImage(_QueuedImage img) async {
    if (img.bytes.length > _kIsolateBase64ThresholdBytes) {
      final transferable = TransferableTypedData.fromList(<TypedData>[img.bytes]);
      final base64Data = await Isolate.run(() {
        final materialized = transferable.materialize().asUint8List();
        return base64Encode(materialized);
      });
      return PromptImage(mediaType: img.mediaType, base64Data: base64Data, name: img.name);
    }
    return PromptImage.fromBytes(img.bytes, mediaType: img.mediaType, name: img.name);
  }

  /// Encodes queued image attachments with bounded isolate concurrency (= 2)
  /// to cap peak RAM instead of spawning up to 8 concurrent 20 MB copies.
  static Future<List<PromptImage>> _encodePromptImagesBounded(List<_QueuedImage> queuedImages) {
    return ComposerBar.runBoundedConcurrency<PromptImage, _QueuedImage>(
      queuedImages,
      _encodePromptImage,
      maxConcurrency: _kMaxConcurrentImageEncodes,
    );
  }

  Future<void> _send() async {
    if (_encoding) return;
    final rawTextSnapshot = _controller.text;
    final text = rawTextSnapshot.trim();
    if (text.isEmpty && _images.isEmpty && _files.isEmpty) return;

    final editing = widget.editingMessage;
    if (editing != null) {
      if (text.isEmpty) return;
      if (!ref.read(connectionProvider).isConnected) {
        _showSnack('Connect to a local or remote engine before sending.');
        return;
      }
      FeatherHaptics.light(_hapticsEnabled);
      final ok = await ref.read(chatProvider.notifier).editAndResend(editing, text);
      if (!mounted) return;
      if (ok) {
        _setControllerText('', syncDraft: false);
        widget.onCancelEdit?.call();
      }
      return;
    }

    if (_images.isEmpty && _files.isEmpty && text.startsWith('/') && _tryHandleLocalSlashCommand(text)) {
      FeatherHaptics.light(_hapticsEnabled);
      return;
    }

    if (!ref.read(connectionProvider).isConnected) {
      _showSnack('Connect to a local or remote engine before sending.');
      return;
    }

    FeatherHaptics.light(_hapticsEnabled);

    final sendDraftKey = _currentDraftKey;
    final sendHostId = _currentHostId;
    final queuedImages = List<_QueuedImage>.of(_images);
    final queuedFiles = List<_QueuedFile>.of(_files);
    final files = [
      for (final f in queuedFiles) (name: f.name, bytes: f.bytes),
    ];

    final needsIsolateEncode = queuedImages.any((img) => img.bytes.length > _kIsolateBase64ThresholdBytes);
    List<PromptImage> images;
    if (needsIsolateEncode) {
      setState(() => _encoding = true);
      try {
        images = await _encodePromptImagesBounded(queuedImages);
      } on Object catch (e) {
        if (mounted) {
          _showSnack('Failed to encode image attachment: $e');
        }
        return;
      } finally {
        if (mounted) setState(() => _encoding = false);
      }
      if (!mounted || _currentDraftKey != sendDraftKey || _currentHostId != sendHostId) return;
    } else {
      images = [
        for (final img in queuedImages)
          PromptImage.fromBytes(img.bytes, mediaType: img.mediaType, name: img.name),
      ];
    }

    final textUnchanged = _controller.text == rawTextSnapshot;
    if (textUnchanged) {
      ref.read(draftsProvider.notifier).clearDraft(sendDraftKey, hostId: sendHostId);
      _updatingController = true;
      try {
        _controller.clear();
      } finally {
        _updatingController = false;
      }
    }
    setState(() {
      for (final img in queuedImages) {
        if (_images.remove(img)) {
          img.evictPreview();
        }
      }
      _files.removeWhere(queuedFiles.contains);
      final remainingText = _controller.text;
      _hasText = _hasNonWhitespace(remainingText);
      _slashQuery =
          widget.editingMessage == null &&
              _images.isEmpty &&
              _files.isEmpty &&
              remainingText.isNotEmpty &&
              remainingText.codeUnitAt(0) == 0x2F &&
              _slashQueryRegex.hasMatch(remainingText)
          ? remainingText
          : null;
      _slashSelectedIndex = 0;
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
    ref.listen<String?>(activeSessionIdProvider, (previous, next) {
      if (previous != next) {
        _skills = const [];
        _skillsLoaded = false;
      }
      final nextKey = next ?? kNewSessionDraftKey;
      if (nextKey == _currentDraftKey) return;
      _currentDraftKey = nextKey;
      _clearAttachments();
      if (widget.editingMessage != null) {
        widget.onCancelEdit?.call();
      }
      _restoreDraft(nextKey, hostId: _currentHostId);
    });

    ref.listen<String>(hostsProvider.select((h) => h.activeHostId), (previous, next) {
      if (next == _currentHostId) return;
      _currentHostId = next;
      _skills = const [];
      _skillsLoaded = false;
      _clearAttachments();
      if (widget.editingMessage != null) {
        widget.onCancelEdit?.call();
      }
      _restoreDraft(_currentDraftKey, hostId: next);
    });

    ref.listen<DshClient?>(connectionProvider.select((c) => c.client), (previous, next) {
      if (!identical(previous, next)) {
        _skills = const [];
        _skillsLoaded = false;
      }
    });

    ref.listen<ComposerPromptInsertion>(composerPromptInsertionProvider, (previous, next) {
      if (next.nonce == 0 || previous?.nonce == next.nonce) return;
      _insertTemplatePrompt(next.text);
    });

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
    final isEditing = widget.editingMessage != null;
    final canSend = (isEditing ? _hasText : _hasDraft) && !sending && !_encoding;
    final onPrimary = Theme.of(context).colorScheme.onPrimary;

    final showSlashPalette = _slashQuery != null && !isEditing;
    // Subscribe to viewInsets only while the slash palette is open so soft
    // keyboard slide animations never rebuild ComposerBar on normal typing.
    double liveAvailableHeight = double.infinity;
    if (showSlashPalette) {
      final screenHeight = MediaQuery.sizeOf(context).height;
      final localBottomInset = MediaQuery.viewInsetsOf(context).bottom;
      final scaffoldState = Scaffold.maybeOf(context);
      final scaffoldBottomInset =
          scaffoldState?.context.getInheritedWidgetOfExactType<MediaQuery>()?.data.viewInsets.bottom ?? 0.0;
      final effectiveBottomInset = math.max(localBottomInset, scaffoldBottomInset);
      final appBarHeight = scaffoldState?.appBarMaxHeight ?? 0.0;
      liveAvailableHeight = math.max(0.0, screenHeight - effectiveBottomInset - appBarHeight);
    }

    return SafeArea(
      top: false,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final boundedHeight = constraints.hasBoundedHeight
              ? math.min(constraints.maxHeight, liveAvailableHeight)
              : liveAvailableHeight;
          final Widget? paletteWidget;
          if (showSlashPalette) {
            final paletteBudget = math.max(0.0, boundedHeight - 152.0);
            final effectiveMaxPaletteHeight = math.min(
              math.max(0.0, widget.maxPaletteHeight),
              math.min(paletteBudget, math.max(0.0, boundedHeight * 0.34)),
            );
            paletteWidget = SlashCommandPalette(
              query: _slashQuery!,
              skills: _skills,
              loadingSkills: _loadingSkills,
              maxHeight: effectiveMaxPaletteHeight,
              highlightedIndex: _slashSelectedIndex,
              onSelect: _onSelectSlashCommand,
            );
          } else {
            paletteWidget = null;
          }

          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (paletteWidget != null)
                  constraints.hasBoundedHeight ? Flexible(child: paletteWidget) : paletteWidget,
            AnimatedContainer(
              duration: FeatherStyle.animFast,
              curve: FeatherStyle.animCurve,
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: isEditing
                      ? c.accent
                      : (_focused ? c.accent.withValues(alpha: 0.75) : c.border),
                  width: 1,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (isEditing)
                    Container(
                      padding: const EdgeInsets.fromLTRB(14, 8, 10, 6),
                      decoration: BoxDecoration(
                        color: c.accentSoft.withValues(alpha: 0.65),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(23)),
                        border: Border(bottom: BorderSide(color: c.border, width: 1)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.edit_outlined, size: 14, color: c.accent),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Editing message',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: c.accent),
                            ),
                          ),
                          const SizedBox(width: 6),
                          InkWell(
                            onTap: () {
                              widget.onCancelEdit?.call();
                              _restoreDraft(_currentDraftKey);
                            },
                            borderRadius: BorderRadius.circular(8),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    'Cancel',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      color: c.inkSecondary,
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Icon(Icons.close_rounded, size: 14, color: c.inkSecondary),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (!isEditing && (_images.isNotEmpty || _files.isNotEmpty))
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
                                  child: Image(
                                    image: _images[i].previewProvider,
                                    width: 22,
                                    height: 22,
                                    fit: BoxFit.cover,
                                    gaplessPlayback: true,
                                    errorBuilder: (_, _, _) => Container(
                                      width: 22,
                                      height: 22,
                                      color: c.surfaceRaised,
                                      alignment: Alignment.center,
                                      child: Icon(Icons.broken_image_outlined, size: 14, color: c.inkMuted),
                                    ),
                                  ),
                                ),
                                onRemove: _encoding
                                    ? null
                                    : () => setState(() {
                                        final removed = _images.removeAt(i);
                                        removed.evictPreview();
                                      }),
                              ),
                            for (var i = 0; i < _files.length; i++)
                              _AttachmentChip(
                                label: '${_files[i].name} · ${_formatBytes(_files[i].bytes.length)}',
                                leading: Icon(Icons.description_outlined, size: 15, color: c.inkSecondary),
                                onRemove: _encoding ? null : () => setState(() => _files.removeAt(i)),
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
                      maxLines: (widget.compactHeight ||
                              (constraints.hasBoundedHeight && constraints.maxHeight < 300))
                          ? 3
                          : 6,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      contentInsertionConfiguration: isEditing ? null : _contentInsertionConfig,
                      style: TextStyle(fontSize: 15, height: 1.45, color: c.ink),
                      decoration: InputDecoration(
                        hintText: isEditing ? 'Edit message...' : 'Message DSH...',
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
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Flexible(
                                flex: 3,
                                child: Tooltip(
                                  message: 'Select model',
                                  child: InkWell(
                                    onTap: () => unawaited(
                                      showModelPickerSheet(context, onOpenSettings: widget.onOpenSettings),
                                    ),
                                    borderRadius: BorderRadius.circular(16),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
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
                                            const SizedBox(width: 4),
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
                              ),
                              if (canToggleDeepThink) ...[
                                const SizedBox(width: 4),
                                Flexible(
                                  flex: 2,
                                  child: Tooltip(
                                    message: isDeepThinkActive ? 'Disable DeepThink' : 'Enable DeepThink',
                                    child: InkWell(
                                      onTap: _togglingThink ? null : () => unawaited(_toggleDeepThink()),
                                      borderRadius: BorderRadius.circular(16),
                                      child: AnimatedContainer(
                                        duration: FeatherStyle.animFast,
                                        curve: FeatherStyle.animCurve,
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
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
                                            Flexible(
                                              child: Text(
                                                'DeepThink',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: isDeepThinkActive ? FontWeight.w600 : FontWeight.w500,
                                                  color: isDeepThinkActive ? c.accent : c.inkSecondary,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        if (!isEditing) ...[
                          const SizedBox(width: 2),
                          IconButton(
                            onPressed: (_picking || _encoding) ? null : _pickImages,
                            tooltip: 'Attach image',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            padding: EdgeInsets.zero,
                            icon: Icon(Icons.image_outlined, size: 19, color: c.inkSecondary),
                          ),
                          IconButton(
                            onPressed: (_picking || _encoding) ? null : _pickFiles,
                            tooltip: 'Attach file',
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                            padding: EdgeInsets.zero,
                            icon: Icon(Icons.attach_file_rounded, size: 19, color: c.inkSecondary),
                          ),
                        ],
                        const SizedBox(width: 4),
                        if (running && !isEditing)
                          Tooltip(
                            message: 'Stop generating',
                            child: Semantics(
                              button: true,
                              label: 'Stop generating',
                              child: Material(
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
                              ),
                            ),
                          )
                        else
                          Tooltip(
                            message: isEditing ? 'Save edit' : 'Send message',
                            child: Semantics(
                              button: true,
                              enabled: canSend,
                              label: isEditing ? 'Save edit' : 'Send message',
                              child: Material(
                                color: canSend ? c.accent : c.surfaceRaised,
                                shape: const CircleBorder(),
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: canSend ? _send : null,
                                  child: SizedBox.square(
                                    dimension: 34,
                                    child: (sending || _encoding)
                                        ? Padding(
                                            padding: const EdgeInsets.all(9),
                                            child: CircularProgressIndicator(strokeWidth: 1.8, color: c.inkMuted),
                                          )
                                        : Icon(
                                            isEditing ? Icons.check_rounded : Icons.arrow_upward_rounded,
                                            size: 19,
                                            color: canSend ? onPrimary : c.inkMuted,
                                          ),
                                  ),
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
              ],
            ),
          );
        },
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
  final VoidCallback? onRemove;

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
          Tooltip(
            message: 'Remove $label',
            child: Semantics(
              button: true,
              enabled: onRemove != null,
              label: 'Remove $label',
              child: InkWell(
                onTap: onRemove,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: Icon(
                    Icons.close_rounded,
                    size: 14,
                    color: onRemove == null ? c.inkMuted.withValues(alpha: 0.45) : c.inkMuted,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
