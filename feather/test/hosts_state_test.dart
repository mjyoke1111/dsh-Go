import 'dart:convert';

import 'package:dsh_feather/state/hosts_state.dart';
import 'package:dsh_feather/state/shared_prefs_provider.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

ProviderContainer _containerFor(SharedPreferences prefs) {
  final container = ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
  );
  addTearDown(container.dispose);
  return container;
}

Future<({SharedPreferences prefs, ProviderContainer container})> _createHostsTestEnv({
  Map<String, Object> initialPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();
  return (prefs: prefs, container: _containerFor(prefs));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const directHost = HostProfile(
    id: 'host-http-1',
    name: 'Home Desktop',
    kind: HostKind.directHttp,
    url: 'https://dsh.example.com:8443/api?token=ignored-in-subtitle',
    token: 'tok-direct-123',
  );

  const sshHost = HostProfile(
    id: 'host-ssh-1',
    name: 'Build Box',
    kind: HostKind.sshTunnel,
    sshHost: 'box.example.com',
    sshPort: 2222,
    sshUsername: 'alice',
    sshPassword: 'pw',
    sshPrivateKey: '-----BEGIN OPENSSH PRIVATE KEY-----\nTEST\n-----END OPENSSH PRIVATE KEY-----',
    remotePort: 4080,
    remoteToken: 'tok-ssh-456',
  );

  group('HostProfile serialization & formatting', () {
    test('round-trips directHttp and sshTunnel profiles through JSON cleanly', () {
      final decodedDirect = HostProfile.fromJson(directHost.toJson());
      expect(decodedDirect, directHost);
      expect(decodedDirect.hashCode, directHost.hashCode);
      expect(decodedDirect.isLocal, isFalse);
      expect(decodedDirect.subtitle, 'dsh.example.com:8443/api');

      final decodedSsh = HostProfile.fromJson(sshHost.toJson());
      expect(decodedSsh, sshHost);
      expect(decodedSsh.hashCode, sshHost.hashCode);
      expect(decodedSsh.isLocal, isFalse);
      expect(decodedSsh.subtitle, 'alice@box.example.com:2222 → :4080');

      const defaultSsh = HostProfile(
        id: 'ssh-default',
        name: 'Server',
        kind: HostKind.sshTunnel,
        sshHost: '10.0.0.5',
        sshUsername: 'ubuntu',
      );
      expect(defaultSsh.subtitle, 'ubuntu@10.0.0.5 → :3080');
      expect(HostProfile.local.isLocal, isTrue);
      expect(HostProfile.local.subtitle, 'On-device runtime');
      expect(HostKind.parse('unknown_kind'), HostKind.directHttp);
    });
  });

  group('HostsController', () {
    test('initializes with HostProfile.local as the sole and active host', () async {
      final env = await _createHostsTestEnv();
      final state = env.container.read(hostsProvider);

      expect(state.hosts, [HostProfile.local]);
      expect(state.activeHostId, HostProfile.localId);
      expect(state.activeHost, HostProfile.local);
    });

    test('saves, updates, selects, and persists directHttp and sshTunnel hosts', () async {
      final env = await _createHostsTestEnv();
      final notifier = env.container.read(hostsProvider.notifier);

      await notifier.saveHost(directHost);
      await notifier.saveHost(sshHost);

      var state = env.container.read(hostsProvider);
      final scrubbedDirect = directHost.copyWith(url: 'https://dsh.example.com:8443/api');
      expect(state.hosts, [HostProfile.local, scrubbedDirect, sshHost]);
      expect(state.hosts.first, HostProfile.local);

      // Update an existing host in place without duplicating it or displacing local.
      final updatedDirect = directHost.copyWith(
        name: 'Office Workstation',
        url: 'http://192.168.1.42:3080',
        token: 'tok-updated',
      );
      await notifier.saveHost(updatedDirect);

      state = env.container.read(hostsProvider);
      expect(state.hosts, [HostProfile.local, updatedDirect, sshHost]);

      // Select SSH host and verify persistence across a fresh ProviderContainer.
      await notifier.selectHost(sshHost.id);
      state = env.container.read(hostsProvider);
      expect(state.activeHostId, sshHost.id);
      expect(state.activeHost, sshHost);

      final reloaded = _containerFor(env.prefs);
      final reloadedState = reloaded.read(hostsProvider);
      expect(reloadedState.hosts, [HostProfile.local, updatedDirect, sshHost]);
      expect(reloadedState.activeHostId, sshHost.id);
      expect(reloadedState.activeHost, sshHost);

      // Selecting an unknown id falls back to local.
      await notifier.selectHost('nonexistent-id');
      expect(env.container.read(hostsProvider).activeHostId, HostProfile.localId);
    });

    test('removes remote hosts and resets active host to local when active host is removed', () async {
      final env = await _createHostsTestEnv();
      final notifier = env.container.read(hostsProvider.notifier);

      await notifier.saveHost(directHost);
      await notifier.saveHost(sshHost);
      await notifier.selectHost(sshHost.id);

      // Removing a non-active host keeps activeHostId intact.
      await notifier.removeHost(directHost.id);
      var state = env.container.read(hostsProvider);
      expect(state.hosts, [HostProfile.local, sshHost]);
      expect(state.activeHostId, sshHost.id);

      // Removing the active remote host falls back to HostProfile.local and persists.
      await notifier.removeHost(sshHost.id);
      state = env.container.read(hostsProvider);
      expect(state.hosts, [HostProfile.local]);
      expect(state.activeHostId, HostProfile.localId);
      expect(state.activeHost, HostProfile.local);

      final reloaded = _containerFor(env.prefs);
      final reloadedState = reloaded.read(hostsProvider);
      expect(reloadedState.hosts, [HostProfile.local]);
      expect(reloadedState.activeHostId, HostProfile.localId);
    });

    test('HostProfile.local cannot be removed, overwritten, or displaced from index 0', () async {
      final env = await _createHostsTestEnv(
        initialPrefs: {
          'feather.hosts.v1': jsonEncode([
            HostProfile.local.copyWith(name: 'Spoofed Local').toJson(),
            directHost.toJson(),
            directHost.toJson(),
            const HostProfile(id: '', name: 'Empty ID', kind: HostKind.directHttp).toJson(),
            sshHost.toJson(),
          ]),
          'feather.active_host_id.v1': 'missing-host',
        },
      );

      final initialState = env.container.read(hostsProvider);
      expect(initialState.hosts, [HostProfile.local, directHost, sshHost]);
      expect(initialState.hosts.first, HostProfile.local);
      expect(initialState.activeHostId, HostProfile.localId);

      final notifier = env.container.read(hostsProvider.notifier);
      await notifier.removeHost(HostProfile.localId);
      await notifier.saveHost(HostProfile.local.copyWith(name: 'Renamed Local'));
      await notifier.saveHost(const HostProfile(id: 'other-local', name: 'Other', kind: HostKind.local));
      await notifier.saveHost(const HostProfile(id: '   ', name: 'Blank', kind: HostKind.directHttp));

      final afterState = env.container.read(hostsProvider);
      expect(afterState.hosts, [HostProfile.local, directHost, sshHost]);
      expect(afterState.hosts.first, HostProfile.local);
    });
  });
}
