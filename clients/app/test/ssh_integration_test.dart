import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/cancellation.dart';
import 'package:lowenssh/core/host_key.dart';
import 'package:lowenssh/core/ssh.dart';

void main() {
  final enabled = Platform.environment['LOWENSSH_INTEGRATION_SSH'] == '1';

  test(
    '真实 SSH：指纹信任、执行治理与 SFTP 读取',
    () async {
      final host =
          Platform.environment['LOWENSSH_TEST_SSH_HOST'] ?? '127.0.0.1';
      final port = int.parse(Platform.environment['LOWENSSH_TEST_SSH_PORT']!);
      final user = Platform.environment['LOWENSSH_TEST_SSH_USER'] ?? 'lowen';
      final password = Platform.environment['LOWENSSH_TEST_SSH_PASSWORD']!;

      late HostKeyChallenge challenge;
      final first = SshClient();
      try {
        await first.connect(host, port, user, password);
        fail('首次连接不应自动信任 Host Key');
      } on HostKeyNotTrustedException catch (e) {
        challenge = e.challenge;
      } finally {
        first.close();
      }

      final mismatch = SshClient();
      await expectLater(
        mismatch.connect(
          host,
          port,
          user,
          password,
          expectedHostKeyType: challenge.type,
          expectedHostKeyFingerprint: 'SHA256:not-the-server-key',
        ),
        throwsA(isA<HostKeyMismatchException>()),
      );
      mismatch.close();

      final ssh = SshClient();
      await ssh.connect(
        host,
        port,
        user,
        password,
        expectedHostKeyType: challenge.type,
        expectedHostKeyFingerprint: challenge.fingerprint,
      );
      addTearDown(ssh.close);

      final echo = await ssh.exec('printf proofops-ok');
      expect(echo.stdout, 'proofops-ok');
      expect(echo.exitCode, 0);

      final limited = await ssh.exec(
        'head -c 4096 /dev/zero | tr "\\0" x',
        maxOutputBytes: 128,
      );
      expect(limited.truncated, true);
      expect(limited.stdout.length, 128);

      final timedOut = await ssh.exec(
        'sleep 2',
        timeout: const Duration(milliseconds: 150),
      );
      expect(timedOut.timedOut, true);
      expect(timedOut.exitCode, 124);

      final cancellation = CancellationController();
      final running = ssh.exec('sleep 5', cancellation: cancellation.token);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      cancellation.cancel();
      await expectLater(running, throwsA(isA<OperationCancelledException>()));

      final file = await ssh.readTextFile('/tmp/proofops.log');
      expect(file.content, contains('line-1'));
      expect(file.truncated, false);

      final tail = await ssh.tailTextFile('/tmp/proofops.log', lines: 2);
      expect(tail.content, 'line-3\nline-4');
      expect(tail.truncated, true);
    },
    skip: enabled ? false : '需要本地临时 OpenSSH 容器',
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
