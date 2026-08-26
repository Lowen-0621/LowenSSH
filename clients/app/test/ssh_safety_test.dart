import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/cancellation.dart';
import 'package:lowenssh/core/ssh.dart';

void main() {
  group('SSH 输出预算', () {
    test('stdout 与 stderr 共用同一字节上限', () {
      final budget = SshOutputBudget(5)
        ..addStdout(utf8.encode('abc'))
        ..addStderr(utf8.encode('def'));

      expect(budget.stdout, 'abc');
      expect(budget.stderr, 'de');
      expect(budget.truncated, true);
    });

    test('达到上限后继续接收不会增加内存结果', () {
      final budget = SshOutputBudget(3)
        ..addStdout(utf8.encode('abc'))
        ..addStdout(List<int>.filled(1000, 120));

      expect(budget.stdout, 'abc');
      expect(budget.truncated, true);
    });

    test('非法上限立即拒绝', () {
      expect(() => SshOutputBudget(0), throwsArgumentError);
    });
  });

  group('取消令牌', () {
    test('取消只通知仍注册的监听器一次', () async {
      final controller = CancellationController();
      var kept = 0;
      var removed = 0;
      controller.token.onCancel(() => kept++);
      final unregister = controller.token.onCancel(() => removed++);
      unregister();

      controller.cancel();
      controller.cancel();
      await Future<void>.delayed(Duration.zero);

      expect(kept, 1);
      expect(removed, 0);
      expect(controller.token.isCancelled, true);
      expect(
        controller.token.throwIfCancelled,
        throwsA(isA<OperationCancelledException>()),
      );
    });
  });

  group('SFTP 路径安全', () {
    final ssh = SshClient();

    test('拒绝相对路径和 NUL', () async {
      await expectLater(ssh.listDir('var/log'), throwsArgumentError);
      await expectLater(
        ssh.readTextFile('/var/log/\u0000auth.log'),
        throwsArgumentError,
      );
    });

    test('tail 行数范围在连接检查前验证', () async {
      await expectLater(
        ssh.tailTextFile('/var/log/app.log', lines: 0),
        throwsArgumentError,
      );
      await expectLater(
        ssh.tailTextFile('/var/log/app.log', lines: 10001),
        throwsArgumentError,
      );
    });
  });
}
