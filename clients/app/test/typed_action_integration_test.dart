import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/crypto.dart';
import 'package:lowenssh/core/host_key.dart';
import 'package:lowenssh/core/remediation.dart';
import 'package:lowenssh/core/snapshot_store.dart';
import 'package:lowenssh/core/ssh.dart';
import 'package:lowenssh/core/ssh_typed_actions.dart';

void main() {
  final enabled =
      Platform.environment['LOWENSSH_INTEGRATION_TYPED_ACTION'] == '1';

  test(
    '真实 SSH：原子配置替换、条件验证与快照补偿',
    () async {
      setCryptoKeyForTesting('typed-action-integration-key');
      final port = int.parse(Platform.environment['LOWENSSH_TEST_SSH_PORT']!);
      final password =
          Platform.environment['LOWENSSH_TEST_SSH_PASSWORD'] ??
          'lowenssh-test-password';
      late HostKeyChallenge challenge;
      final preview = SshClient();
      try {
        await preview.connect('127.0.0.1', port, 'lowen', password);
        fail('首次连接不应自动信任');
      } on HostKeyNotTrustedException catch (error) {
        challenge = error.challenge;
      } finally {
        preview.close();
      }

      final ssh = SshClient();
      await ssh.connect(
        '127.0.0.1',
        port,
        'lowen',
        password,
        expectedHostKeyType: challenge.type,
        expectedHostKeyFingerprint: challenge.fingerprint,
      );
      addTearDown(ssh.close);
      await ssh.exec("printf 'old-config' > /tmp/proofops.conf");

      final snapshotDir = Directory.systemTemp.createTempSync(
        'typed-snapshot-',
      );
      addTearDown(() => snapshotDir.deleteSync(recursive: true));
      final transport = SshTypedActionTransport(
        ssh: ssh,
        snapshots: ConfigSnapshotStore(snapshotDir),
      );
      final oldHash = sha256Bytes(utf8.encode('old-config'));
      final newHash = sha256Bytes(utf8.encode('new-config'));

      final precheck = await transport.check(
        TypedCondition(
          id: 'old-hash',
          kind: ConditionKind.fileHash,
          parameters: const {'path': '/tmp/proofops.conf'},
          expected: oldHash,
        ),
        'node-1',
      );
      expect(precheck.passed, true);

      final replace = await transport.execute(
        RemediationAction(
          id: 'replace',
          type: RemediationActionType.replaceConfigAtomically,
          target: const TargetSelector(hostIds: ['node-1']),
          parameters: {
            'path': '/tmp/proofops.conf',
            'content': 'new-config',
            'expectedCurrentHash': oldHash,
            'snapshotId': 'snapshot-1',
          },
          idempotencyKey: 'replace',
        ),
        'node-1',
      );
      expect(replace.succeeded, true);
      expect(
        (await ssh.readTextFile('/tmp/proofops.conf')).content,
        'new-config',
      );

      final postcheck = await transport.check(
        TypedCondition(
          id: 'new-hash',
          kind: ConditionKind.fileHash,
          parameters: const {'path': '/tmp/proofops.conf'},
          expected: newHash,
        ),
        'node-1',
      );
      expect(postcheck.passed, true);

      final restore = await transport.execute(
        const RemediationAction(
          id: 'restore',
          type: RemediationActionType.restoreConfigSnapshot,
          mode: ActionMode.compensation,
          target: TargetSelector(hostIds: ['node-1']),
          parameters: {
            'path': '/tmp/proofops.conf',
            'snapshotId': 'snapshot-1',
          },
          idempotencyKey: 'restore',
        ),
        'node-1',
      );
      expect(restore.succeeded, true);
      expect(
        (await ssh.readTextFile('/tmp/proofops.conf')).content,
        'old-config',
      );

      const quotedPath = "/tmp/proofops-'quoted.conf";
      await ssh.writeFileAtomic(quotedPath, utf8.encode('quoted-path-ok'));
      expect((await ssh.readTextFile(quotedPath)).content, 'quoted-path-ok');
    },
    skip: enabled ? false : '需要本地临时 OpenSSH 容器',
    timeout: const Timeout(Duration(seconds: 45)),
  );
}
