import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/cancellation.dart';
import 'package:lowenssh/core/cluster.dart';
import 'package:lowenssh/core/plan_verifier.dart';
import 'package:lowenssh/core/remediation.dart';
import 'package:lowenssh/core/reviewed_plan_store.dart';
import 'package:lowenssh/core/saga_executor.dart';
import 'package:lowenssh/core/transaction.dart';

const _condition = TypedCondition(
  id: 'health',
  kind: ConditionKind.serviceState,
  parameters: {'service': 'nginx'},
  expected: 'active',
);

ReviewedPlanRecord _reviewedPlan() {
  final plan = RemediationPlan(
    id: 'plan-1',
    incidentId: 'incident-1',
    clusterId: 'cluster-1',
    title: 'replace config',
    createdAt: DateTime.utc(2026),
    actions: const [
      RemediationAction(
        id: 'replace',
        type: RemediationActionType.replaceConfigAtomically,
        target: TargetSelector(roles: {'web'}),
        parameters: {
          'path': '/etc/nginx/nginx.conf',
          'content': 'new',
          'expectedCurrentHash':
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          'snapshotId': 'snapshot-1',
        },
        evidenceIds: ['e1'],
        preconditions: [_condition],
        invariants: [_condition],
        postconditions: [_condition],
        compensationActionId: 'restore',
        risk: ActionRisk.high,
        maxConcurrency: 2,
        idempotencyKey: 'replace',
      ),
      RemediationAction(
        id: 'restore',
        type: RemediationActionType.restoreConfigSnapshot,
        mode: ActionMode.compensation,
        target: TargetSelector(roles: {'web'}),
        parameters: {
          'path': '/etc/nginx/nginx.conf',
          'snapshotId': 'snapshot-1',
        },
        risk: ActionRisk.high,
        idempotencyKey: 'restore',
      ),
    ],
  );
  return ReviewedPlanRecord(
    plan: plan,
    deterministic: const PlanVerificationResult(
      accepted: true,
      planDigest:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      issues: [],
      evidenceCoverage: 1,
      blastRadius: 3,
    ),
    independent: const IndependentReviewResult(
      approved: true,
      reviewer: 'test',
    ),
    updatedAt: DateTime.utc(2026),
  );
}

const _cluster = ClusterDefinition(
  id: 'cluster-1',
  name: 'cluster',
  canaryCount: 1,
  maxParallelism: 3,
  nodes: [
    ClusterNode(hostId: 'h1', role: 'web'),
    ClusterNode(hostId: 'h2', role: 'web'),
    ClusterNode(hostId: 'h3', role: 'web'),
  ],
);

class _FakeTransport implements TypedActionTransport {
  final Set<String> failForward;
  final Set<String> failCompensation;
  final List<String> executions;
  final void Function(int delta)? onActive;
  final Future<void> Function()? beforeCompensation;

  _FakeTransport({
    this.failForward = const {},
    this.failCompensation = const {},
    required this.executions,
    this.onActive,
    this.beforeCompensation,
  });

  @override
  Future<ConditionCheckResult> check(
    TypedCondition condition,
    String hostId,
  ) async => const ConditionCheckResult(passed: true, summary: 'ok');

  @override
  Future<ActionExecutionResult> execute(
    RemediationAction action,
    String hostId,
  ) async {
    onActive?.call(1);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      executions.add('${action.id}@$hostId');
      if (action.mode == ActionMode.compensation) {
        await beforeCompensation?.call();
      }
      final failed = action.mode == ActionMode.compensation
          ? failCompensation.contains(hostId)
          : failForward.contains(hostId);
      return ActionExecutionResult(
        succeeded: !failed,
        changed: !failed,
        summary: failed ? 'injected failure' : 'ok',
      );
    } finally {
      onActive?.call(-1);
    }
  }
}

class _Harness {
  final Directory directory;
  final TransactionStore store;
  final HostOperationLockRegistry locks = HostOperationLockRegistry();
  final List<String> executions = [];
  late final SagaTransactionEngine engine;

  _Harness({
    Set<String> failForward = const {},
    Set<String> failCompensation = const {},
    void Function(int delta)? onActive,
    Future<void> Function()? beforeCompensation,
  }) : directory = Directory.systemTemp.createTempSync('saga-test-'),
       store = TransactionStore(
         Directory.systemTemp.createTempSync('saga-store-'),
       ) {
    final transport = _FakeTransport(
      failForward: failForward,
      failCompensation: failCompensation,
      executions: executions,
      onActive: onActive,
      beforeCompensation: beforeCompensation,
    );
    engine = SagaTransactionEngine(
      store: store,
      resolveTransport: (_) => transport,
      locks: locks,
    );
  }

  void dispose() {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
    if (store.directory.existsSync()) {
      store.directory.deleteSync(recursive: true);
    }
  }

  TransactionRecord approved() {
    final record = engine.create(
      transactionId: 'tx-1',
      reviewedPlan: _reviewedPlan(),
    );
    engine.approve(record, 'Lowen');
    return record;
  }
}

void main() {
  group('金丝雀与 Saga 事务执行器', () {
    test('金丝雀先执行，后续批次受并发上限控制并最终成功', () async {
      var active = 0;
      var peak = 0;
      final harness = _Harness(
        onActive: (delta) {
          active += delta;
          if (active > peak) peak = active;
        },
      );
      addTearDown(harness.dispose);
      final record = harness.approved();

      await harness.engine.execute(record, _reviewedPlan(), _cluster);

      expect(record.status, TransactionStatus.succeeded);
      expect(harness.executions.first, 'replace@h1');
      expect(harness.executions.toSet(), {
        'replace@h1',
        'replace@h2',
        'replace@h3',
      });
      expect(peak, lessThanOrEqualTo(2));
      expect(record.completedForwardKeys.length, 3);
      expect(harness.store.load('tx-1')!.status, TransactionStatus.succeeded);
    });

    test('金丝雀失败后不传播到剩余节点', () async {
      final harness = _Harness(failForward: {'h1'});
      addTearDown(harness.dispose);
      final record = harness.approved();

      await harness.engine.execute(record, _reviewedPlan(), _cluster);

      expect(record.status, TransactionStatus.rolledBack);
      expect(harness.executions, ['replace@h1']);
      expect(
        record.events.any((event) => event.type == 'propagation_stopped'),
        true,
      );
    });

    test('后续批次部分失败时逆序补偿所有已成功节点', () async {
      final harness = _Harness(failForward: {'h3'});
      addTearDown(harness.dispose);
      final record = harness.approved();

      await harness.engine.execute(record, _reviewedPlan(), _cluster);

      expect(record.status, TransactionStatus.rolledBack);
      expect(harness.executions, containsAll(['restore@h2', 'restore@h1']));
      expect(record.steps['replace@h1']!.status, HostActionStatus.compensated);
      expect(record.steps['replace@h2']!.status, HostActionStatus.compensated);
      expect(record.steps['replace@h3']!.status, HostActionStatus.failed);
    });

    test('补偿失败时进入人工处理而不虚报回滚成功', () async {
      final harness = _Harness(failForward: {'h3'}, failCompensation: {'h2'});
      addTearDown(harness.dispose);
      final record = harness.approved();

      await harness.engine.execute(record, _reviewedPlan(), _cluster);

      expect(record.status, TransactionStatus.manualIntervention);
      expect(
        record.steps['replace@h2']!.status,
        HostActionStatus.compensationFailed,
      );
    });

    test('重启恢复遇到 EXECUTING 时禁止自动重放', () {
      final harness = _Harness();
      addTearDown(harness.dispose);
      final record = harness.approved();
      final step = HostActionRecord(
        actionId: 'replace',
        hostId: 'h1',
        status: HostActionStatus.executing,
        updatedAt: DateTime.utc(2026),
      );
      record.steps[step.key] = step;
      harness.store.save(record);

      harness.engine.recover(record);

      expect(record.status, TransactionStatus.manualIntervention);
      expect(step.status, HostActionStatus.uncertain);
      expect(record.failureReason, contains('禁止自动重放'));
    });

    test('创建、审批和终态执行均幂等', () async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      final first = harness.approved();
      final replay = harness.engine.create(
        transactionId: 'tx-1',
        reviewedPlan: _reviewedPlan(),
      );
      expect(identical(first, replay), false);
      expect(replay.planDigest, first.planDigest);

      await harness.engine.execute(first, _reviewedPlan(), _cluster);
      final count = harness.executions.length;
      await harness.engine.execute(first, _reviewedPlan(), _cluster);
      expect(harness.executions.length, count);
    });

    test('主机锁阻止两个事务同时修改同一节点', () {
      final locks = HostOperationLockRegistry();
      expect(locks.tryAcquireAll('tx-1', ['h2', 'h1']), true);
      expect(locks.tryAcquireAll('tx-2', ['h1']), false);
      expect(locks.ownerOf('h1'), 'tx-1');
      locks.releaseAll('tx-1');
      expect(locks.tryAcquireAll('tx-2', ['h1']), true);
    });

    for (final cancelled in [false, true]) {
      test('${cancelled ? '取消' : '失败'}补偿完成前保持主机锁', () async {
        final compensationStarted = Completer<void>();
        final allowCompensation = Completer<void>();
        final cancellation = CancellationController();
        final harness = _Harness(
          failForward: cancelled ? {} : {'h3'},
          onActive: (delta) {
            if (cancelled && delta < 0) cancellation.cancel();
          },
          beforeCompensation: () async {
            if (!compensationStarted.isCompleted) {
              compensationStarted.complete();
            }
            await allowCompensation.future;
          },
        );
        addTearDown(harness.dispose);
        final record = harness.approved();
        final execution = harness.engine.execute(
          record,
          _reviewedPlan(),
          _cluster,
          cancellation: cancellation.token,
        );

        try {
          await compensationStarted.future.timeout(const Duration(seconds: 3));
          expect(record.status, TransactionStatus.compensating);
          expect(harness.locks.ownerOf('h1'), record.id);
          expect(harness.locks.tryAcquireAll('tx-2', ['h1']), false);
        } finally {
          allowCompensation.complete();
          await execution;
        }

        expect(
          record.status,
          cancelled ? TransactionStatus.cancelled : TransactionStatus.rolledBack,
        );
        expect(harness.locks.ownerOf('h1'), isNull);
        expect(harness.locks.tryAcquireAll('tx-2', ['h1']), true);
      });
    }

    test('用户取消后停止传播并补偿已完成金丝雀', () async {
      final harness = _Harness();
      addTearDown(harness.dispose);
      final record = harness.approved();
      final cancellation = CancellationController();
      Future<void>.delayed(
        const Duration(milliseconds: 2),
        cancellation.cancel,
      );

      await harness.engine.execute(
        record,
        _reviewedPlan(),
        _cluster,
        cancellation: cancellation.token,
      );

      expect(record.status, TransactionStatus.cancelled);
      expect(harness.executions, ['replace@h1', 'restore@h1']);
    });
  });
}
