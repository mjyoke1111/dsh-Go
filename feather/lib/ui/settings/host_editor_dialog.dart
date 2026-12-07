import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dsh_client/dsh_client.dart' show DshLaunchUrl;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../state/host_tester.dart';
import '../../state/hosts_state.dart';
import '../../state/shared_prefs_provider.dart';
import '../../theme/feather_theme.dart';

typedef HostProfileTester = Future<HostTestResult> Function(
  HostProfile host, {
  HostTestCancelToken? cancelToken,
  SharedPreferences? prefs,
});

/// Shows a clean modal sheet to add or edit a Direct HTTP/WS or SSH Tunnel host.
Future<HostProfile?> showHostEditorSheet(
  BuildContext context, {
  HostProfile? existing,
  SharedPreferences? prefs,
  HostProfileTester? hostTester,
}) {
  return showModalBottomSheet<HostProfile>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) => HostEditorSheet(existing: existing, prefs: prefs, hostTester: hostTester),
  );
}

class HostEditorSheet extends ConsumerStatefulWidget {
  const HostEditorSheet({super.key, this.existing, this.prefs, this.hostTester});

  final HostProfile? existing;
  final SharedPreferences? prefs;
  final HostProfileTester? hostTester;

  @override
  ConsumerState<HostEditorSheet> createState() => _HostEditorSheetState();
}

class _HostEditorSheetState extends ConsumerState<HostEditorSheet> {
  late HostKind _kind;
  late final TextEditingController _nameController;
  late final TextEditingController _urlController;
  late final TextEditingController _tokenController;
  late final TextEditingController _sshHostController;
  late final TextEditingController _sshPortController;
  late final TextEditingController _sshUserController;
  late final TextEditingController _sshPasswordController;
  late final TextEditingController _sshKeyController;
  late final TextEditingController _remotePortController;
  late final TextEditingController _remoteTokenController;

  bool _usePrivateKey = false;
  bool _obscureSecret = true;
  bool _obscureRemoteToken = true;
  bool _testing = false;
  HostTestCancelToken? _testCancelToken;
  HostTestResult? _testResult;
  String? _error;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _kind = e == null || e.kind == HostKind.local ? HostKind.directHttp : e.kind;
    _nameController = TextEditingController(text: e?.name ?? '');
    _urlController = TextEditingController(text: e?.url ?? '');
    _tokenController = TextEditingController(text: e?.token ?? '');
    _sshHostController = TextEditingController(text: e?.sshHost ?? '');
    _sshPortController = TextEditingController(text: '${e?.sshPort ?? 22}');
    _sshUserController = TextEditingController(text: e?.sshUsername ?? '');
    _sshPasswordController = TextEditingController(text: e?.sshPassword ?? '');
    _sshKeyController = TextEditingController(text: e?.sshPrivateKey ?? '');
    _remotePortController = TextEditingController(text: '${e?.remotePort ?? 3080}');
    _remoteTokenController = TextEditingController(text: e?.remoteToken ?? '');
    _usePrivateKey = (e?.sshPrivateKey?.trim().isNotEmpty ?? false);
  }

  void _cancelPendingTest() {
    _testCancelToken?.cancel();
    _testCancelToken = null;
    _testing = false;
  }

  @override
  void dispose() {
    _cancelPendingTest();
    _nameController.dispose();
    _urlController.dispose();
    _tokenController.dispose();
    _sshHostController.dispose();
    _sshPortController.dispose();
    _sshUserController.dispose();
    _sshPasswordController.dispose();
    _sshKeyController.dispose();
    _remotePortController.dispose();
    _remoteTokenController.dispose();
    super.dispose();
  }

  Future<void> _importKeyFile() async {
    try {
      final file = await FilePicker.pickFile();
      if (file == null || !mounted) return;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in file.readAsByteStream()) {
        if (!mounted) return;
        if (builder.length + chunk.length > 64 * 1024) {
          setState(() => _error = 'Private key file is too large (max 64 KB).');
          return;
        }
        builder.add(chunk);
      }
      if (!mounted) return;
      _sshKeyController.text = utf8.decode(builder.takeBytes(), allowMalformed: true).trim();
      setState(() => _error = null);
    } catch (e) {
      if (mounted) setState(() => _error = 'Failed to read key file: $e');
    }
  }

  HostProfile? _buildDraftProfile() {
    final name = _nameController.text.trim();
    final id = widget.existing?.id ?? 'host_${DateTime.now().microsecondsSinceEpoch}';

    if (_kind == HostKind.directHttp) {
      var rawUrl = _urlController.text.trim();
      var token = _tokenController.text.trim();
      if (rawUrl.isEmpty) {
        setState(() {
          _error = 'Enter a server URL or dsh web launch URL.';
          _testResult = null;
        });
        return null;
      }
      final launch = DshLaunchUrl.tryParse(rawUrl);
      final Uri? uri;
      if (launch != null) {
        uri = launch.baseUri;
        if (token.isEmpty) token = launch.token;
      } else {
        uri = Uri.tryParse(rawUrl);
      }
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
        setState(() {
          _error = 'Enter a valid http:// or https:// URL.';
          _testResult = null;
        });
        return null;
      }
      if (token.isEmpty && (uri.queryParameters['token']?.isNotEmpty ?? false)) {
        token = uri.queryParameters['token']!;
      }
      if (token.isEmpty) {
        setState(() {
          _error = 'Enter a launch token or paste a dsh web URL containing ?token=...';
          _testResult = null;
        });
        return null;
      }
      final cleanUri = Uri(
        scheme: uri.scheme,
        host: uri.host,
        port: uri.hasPort ? uri.port : null,
        path: uri.path == '/' ? '' : uri.path,
      );
      rawUrl = cleanUri.toString();
      return HostProfile(
        id: id,
        name: name.isEmpty ? cleanUri.host : name,
        kind: HostKind.directHttp,
        url: rawUrl,
        token: token,
      );
    }

    final sshHost = _sshHostController.text.trim();
    final sshUser = _sshUserController.text.trim();
    final sshPort = int.tryParse(_sshPortController.text.trim());
    final remotePort = int.tryParse(_remotePortController.text.trim());
    final password = _sshPasswordController.text;
    final privateKey = _sshKeyController.text.trim();
    final remoteToken = _remoteTokenController.text.trim();

    if (sshHost.isEmpty) {
      setState(() {
        _error = 'Enter an SSH hostname or IP address.';
        _testResult = null;
      });
      return null;
    }
    if (sshUser.isEmpty) {
      setState(() {
        _error = 'Enter an SSH username.';
        _testResult = null;
      });
      return null;
    }
    if (sshPort == null || sshPort < 1 || sshPort > 65535) {
      setState(() {
        _error = 'SSH port must be between 1 and 65535.';
        _testResult = null;
      });
      return null;
    }
    if (remotePort == null || remotePort < 1 || remotePort > 65535) {
      setState(() {
        _error = 'Remote DSH port must be between 1 and 65535.';
        _testResult = null;
      });
      return null;
    }
    if (_usePrivateKey && privateKey.isEmpty) {
      setState(() {
        _error = 'Paste or import an SSH private key.';
        _testResult = null;
      });
      return null;
    }
    if (!_usePrivateKey && password.isEmpty) {
      setState(() {
        _error = 'Enter an SSH password or switch to Private Key.';
        _testResult = null;
      });
      return null;
    }
    if (remoteToken.isEmpty) {
      setState(() {
        _error = 'Enter the remote dsh web launch token or URL.';
        _testResult = null;
      });
      return null;
    }

    return HostProfile(
      id: id,
      name: name.isEmpty ? '$sshUser@$sshHost' : name,
      kind: HostKind.sshTunnel,
      sshHost: sshHost,
      sshPort: sshPort,
      sshUsername: sshUser,
      sshPassword: _usePrivateKey ? null : password,
      sshPrivateKey: _usePrivateKey ? privateKey : null,
      remotePort: remotePort,
      remoteToken: remoteToken.isEmpty ? null : remoteToken,
    );
  }

  SharedPreferences? _readSharedPrefsOrNull() {
    final explicit = widget.prefs;
    if (explicit != null) return explicit;
    try {
      return ref.read(sharedPreferencesProvider);
    } on Object {
      return null;
    }
  }

  Future<void> _testConnection() async {
    if (_testing) return;
    final draft = _buildDraftProfile();
    if (draft == null) return;

    _testCancelToken?.cancel();
    final cancelToken = HostTestCancelToken();
    _testCancelToken = cancelToken;

    setState(() {
      _testing = true;
      _error = null;
      _testResult = null;
    });

    try {
      final hostTester = widget.hostTester;
      final result = hostTester != null
          ? await hostTester(
              draft,
              cancelToken: cancelToken,
              prefs: _readSharedPrefsOrNull(),
            )
          : await testHostProfile(
              draft,
              cancelToken: cancelToken,
              prefs: _readSharedPrefsOrNull(),
            );
      if (!mounted || cancelToken.isCancelled) return;
      setState(() => _testResult = result);
    } catch (e) {
      if (!mounted || cancelToken.isCancelled) return;
      setState(
        () => _testResult = HostTestResult(
          ok: false,
          latency: Duration.zero,
          summary: 'Connection test failed: $e',
        ),
      );
    } finally {
      if (identical(_testCancelToken, cancelToken)) {
        _testCancelToken = null;
      }
      if (mounted && !cancelToken.isCancelled) {
        setState(() => _testing = false);
      }
    }
  }

  void _save() {
    final profile = _buildDraftProfile();
    if (profile == null) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop(profile);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    final screenHeight = MediaQuery.sizeOf(context).height;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return LayoutBuilder(
      builder: (context, constraints) {
        final ancestorConsumedInset =
            constraints.hasBoundedHeight && constraints.maxHeight <= screenHeight - bottomInset + 1.0;
        final effectiveBottomInset = ancestorConsumedInset
            ? 0.0
            : (constraints.hasBoundedHeight
                ? math.min(bottomInset, math.max(0.0, constraints.maxHeight))
                : bottomInset);
        final usableHeight = constraints.hasBoundedHeight
            ? math.max(0.0, constraints.maxHeight - effectiveBottomInset)
            : math.max(0.0, screenHeight - bottomInset);
        final preferredMax = math.min(usableHeight * 0.92, screenHeight * 0.88);
        final sheetMaxHeight = math.min(
          usableHeight,
          math.max(math.min(180.0, usableHeight), preferredMax),
        );

        return Padding(
          padding: EdgeInsets.only(bottom: effectiveBottomInset),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: sheetMaxHeight),
            child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 10, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.existing == null ? 'Add Host' : 'Edit Host',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, size: 20, color: c.inkSecondary),
                  ),
                ],
              ),
            ),
            Divider(color: c.border, height: 1),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _SegmentPair(
                      leftLabel: 'Direct HTTP / WS',
                      rightLabel: 'SSH Tunnel',
                      rightSelected: _kind == HostKind.sshTunnel,
                      onChanged: (isSsh) {
                        final nextKind = isSsh ? HostKind.sshTunnel : HostKind.directHttp;
                        if (nextKind == _kind) return;
                        _cancelPendingTest();
                        setState(() {
                          _kind = nextKind;
                          _error = null;
                          _testResult = null;
                        });
                      },
                    ),
                    const SizedBox(height: 14),
                    TextField(
                      controller: _nameController,
                      decoration: const InputDecoration(
                        labelText: 'Display name',
                        hintText: 'e.g. Workstation or Cloud VM',
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_kind == HostKind.directHttp) ...[
                      TextField(
                        controller: _urlController,
                        keyboardType: TextInputType.url,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'Server or Launch URL',
                          hintText: 'http://192.168.1.10:3080/?token=...',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _tokenController,
                        obscureText: _obscureSecret,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        decoration: InputDecoration(
                          labelText: 'Launch token (optional if in URL)',
                          suffixIcon: IconButton(
                            tooltip: _obscureSecret ? 'Show launch token' : 'Hide launch token',
                            onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
                            icon: Icon(
                              _obscureSecret ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                              size: 18,
                            ),
                          ),
                        ),
                      ),
                    ] else ...[
                      Row(
                        children: [
                          Expanded(
                            flex: 5,
                            child: TextField(
                              controller: _sshHostController,
                              autocorrect: false,
                              decoration: const InputDecoration(
                                labelText: 'SSH Host',
                                hintText: '192.168.1.20',
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: _sshPortController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Port'),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _sshUserController,
                        autocorrect: false,
                        decoration: const InputDecoration(
                          labelText: 'SSH Username',
                          hintText: 'ubuntu',
                        ),
                      ),
                      const SizedBox(height: 12),
                      _SegmentPair(
                        leftLabel: 'Password',
                        rightLabel: 'Private Key (PEM)',
                        rightSelected: _usePrivateKey,
                        onChanged: (useKey) {
                          if (useKey == _usePrivateKey) return;
                          _cancelPendingTest();
                          setState(() {
                            _usePrivateKey = useKey;
                            _error = null;
                            _testResult = null;
                          });
                        },
                      ),
                      const SizedBox(height: 12),
                      if (!_usePrivateKey)
                        TextField(
                          controller: _sshPasswordController,
                          obscureText: _obscureSecret,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          decoration: InputDecoration(
                            labelText: 'SSH Password',
                            suffixIcon: IconButton(
                              tooltip: _obscureSecret ? 'Show password' : 'Hide password',
                              onPressed: () => setState(() => _obscureSecret = !_obscureSecret),
                              icon: Icon(
                                _obscureSecret ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                size: 18,
                              ),
                            ),
                          ),
                        )
                      else ...[
                        TextField(
                          controller: _sshKeyController,
                          minLines: 4,
                          maxLines: 6,
                          autocorrect: false,
                          enableSuggestions: false,
                          enableIMEPersonalizedLearning: false,
                          style: FeatherStyle.mono(fontSize: 11.5, color: c.ink),
                          decoration: const InputDecoration(
                            labelText: 'SSH Private Key (PEM)',
                            hintText: 'Paste OpenSSH or PEM private key',
                            alignLabelWithHint: true,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: _importKeyFile,
                            icon: const Icon(Icons.file_open_outlined, size: 16),
                            label: const Text('Import key file'),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: _remotePortController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Port'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 5,
                            child: TextField(
                              controller: _remoteTokenController,
                              obscureText: _obscureRemoteToken,
                              autocorrect: false,
                              enableSuggestions: false,
                              enableIMEPersonalizedLearning: false,
                              decoration: InputDecoration(
                                labelText: 'Remote Launch Token',
                                hintText: 'Token or dsh web URL',
                                suffixIcon: IconButton(
                                  tooltip: _obscureRemoteToken ? 'Show remote launch token' : 'Hide remote launch token',
                                  onPressed: () => setState(() => _obscureRemoteToken = !_obscureRemoteToken),
                                  icon: Icon(
                                    _obscureRemoteToken ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                                    size: 18,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(_error!, style: TextStyle(fontSize: 12.5, color: c.danger)),
                    ],
                    if (_testResult != null) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: (_testResult!.ok ? c.success : c.danger).withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: (_testResult!.ok ? c.success : c.danger).withValues(alpha: 0.35),
                            width: 1,
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(
                                _testResult!.ok
                                    ? Icons.check_circle_outline_rounded
                                    : Icons.error_outline_rounded,
                                size: 16,
                                color: _testResult!.ok ? c.success : c.danger,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _testResult!.summary,
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: _testResult!.ok ? c.success : c.danger,
                                    ),
                                  ),
                                  if (_testResult!.detail != null &&
                                      _testResult!.detail!.trim().isNotEmpty) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      _testResult!.detail!.trim(),
                                      style: FeatherStyle.mono(
                                        fontSize: 11.5,
                                        height: 1.35,
                                        color: c.inkSecondary,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _testing ? null : _testConnection,
                            child: _testing
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      SizedBox.square(
                                        dimension: 14,
                                        child: CircularProgressIndicator(strokeWidth: 1.7, color: c.accent),
                                      ),
                                      const SizedBox(width: 8),
                                      const Flexible(
                                        child: Text('Testing...', maxLines: 1, overflow: TextOverflow.ellipsis),
                                      ),
                                    ],
                                  )
                                : const Text('Test Connection', maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton(
                            onPressed: _testing ? null : _save,
                            child: const Text('Save', maxLines: 1, overflow: TextOverflow.ellipsis),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
          ),
        );
      },
    );
  }
}

class _SegmentPair extends StatelessWidget {
  const _SegmentPair({
    required this.leftLabel,
    required this.rightLabel,
    required this.rightSelected,
    required this.onChanged,
  });

  final String leftLabel;
  final String rightLabel;
  final bool rightSelected;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.featherColors;
    Widget item(String label, bool selected, VoidCallback onTap) {
      return Expanded(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: AnimatedContainer(
            duration: FeatherStyle.animFast,
            curve: FeatherStyle.animCurve,
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            decoration: BoxDecoration(
              color: selected ? c.bg : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: selected ? c.border : Colors.transparent, width: 1),
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                color: selected ? c.ink : c.inkSecondary,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.border, width: 1),
      ),
      child: Row(
        children: [
          item(leftLabel, !rightSelected, () => onChanged(false)),
          item(rightLabel, rightSelected, () => onChanged(true)),
        ],
      ),
    );
  }
}
