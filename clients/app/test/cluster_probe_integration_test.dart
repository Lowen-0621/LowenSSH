import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/cluster.dart';
import 'package:lowenssh/core/host_key.dart';
import 'package:lowenssh/core/probes.dart';
import 'package:lowenssh/core/ssh.dart';

void main() {
  final enabled = Platform.environment['LOWENSSH_INTEGRATION_CLUSTER'] == '1';

  test(
    '真实三节点集群并行探测',
    () async {
      final ports = Platform.environment['LOWENSSH_TEST_SSH_PORTS']!
          .split(',')
          .map(int.parse)
          .toList();
      expect(ports.length, 3);
      final password =
          Platform.environment['LOWENSSH_TEST_SSH_PASSWORD'] ??
          'lowenssh-test-password';

      final clients = <String, SshClient>{};
      for (var index = 0; index < ports.length; index++) {
        final hostId = 'node-${index + 1}';
        late HostKeyChallenge challenge;
        final preview = SshClient();
        try {
          await preview.connect('127.0.0.1', ports[index], 'lowen', password);
          fail('首次连接不应自动信任');
        } on HostKeyNotTrustedException catch (error) {
          challenge = error.challenge;
        } finally {
          preview.close();
        }

        final client = SshClient();
        await client.connect(
          '127.0.0.1',
          ports[index],
          'lowen',
          password,
          expectedHostKeyType: challenge.type,
          expectedHostKeyFingerprint: challenge.fingerprint,
        );
        clients[hostId] = client;
      }
      addTearDown(() {
        for (final client in clients.values) {
          client.close();
        }
      });

      const cluster = ClusterDefinition(
        id: 'integration-cluster',
        name: 'integration-cluster',
        maxParallelism: 2,
        nodes: [
          ClusterNode(hostId: 'node-1', role: 'web'),
          ClusterNode(hostId: 'node-2', role: 'web'),
          ClusterNode(hostId: 'node-3', role: 'db'),
        ],
      );
      final runner = ClusterProbeRunner(
        resolveTransport: (hostId) => SshProbeTransport(clients[hostId]!),
      );

      final identities = await runner.run(
        cluster,
        const ProbeRequest(ProbeKind.systemIdentity),
      );
      expect(identities.map((item) => item.hostId), [
        'node-1',
        'node-2',
        'node-3',
      ]);
      expect(
        identities.every((item) => item.status == ProbeStatus.succeeded),
        true,
      );
      expect(identities.every((item) => item.data['kernel'] != null), true);

      final resources = await runner.run(
        cluster,
        const ProbeRequest(ProbeKind.resourceSnapshot),
      );
      expect(resources.every((item) => item.data['memTotalKb'] != null), true);
      expect(
        resources.every((item) => item.data['rootDiskUsedPct'] != null),
        true,
      );
    },
    skip: enabled ? false : '需要三个本地临时 OpenSSH 容器',
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
