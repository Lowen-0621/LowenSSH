import 'dart:async';

import 'cancellation.dart';
import 'cluster.dart';
import 'remediation.dart';
import 'reviewed_plan_store.dart';
import 'transaction.dart';

class ConditionCheckResult {
  final bool passed;
  final String summary;

  const ConditionCheckResult({required this.passed, required this.summary});
}

class ActionExecutionResult {
  final bool succeeded;
  final bool changed;
  final String summary;

  const ActionExecutionResult({
    required this.succeeded,
    required this.changed,
    required this.summary,
  });
}

abstract interface class TypedActionTransport {
  Future<ConditionCheckResult> check(TypedCondition condition, String hostId);

  Future<ActionExecutionResult> execute(
    RemediationAction action,
    String hostId,
  );
}

class SagaTransactionEngine {
  final TransactionStore store;
  final TypedActionTransport? Function(String hostId) resolveTransport;
  final HostOperationLockRegistry locks;

  const SagaTransactionEngine({
    required this.store,
    required this.resolveTransport,
    required this.locks,
  });

  TransactionRecord create({
    required String transactionId,
    required ReviewedPlanRecord reviewedPlan,
  }) {
    if (!reviewedPlan.accepted) {
      throw StateError('计划尚未通过确定性和独立双重验证');
    }
    final existing = store.load(transactionId);
    if (existing != null) {
      if (existing.planDigest != reviewedPlan.deterministic.planDigest) {
        throw StateError('事务 ID 已被其他计划占用');
      }
      return existing;
    }
    final now = DateTime.now().toUtc();
    final record = TransactionRecord(
      id: transactionId,
      planId: reviewedPlan.plan.id,
      planDigest: reviewedPlan.deterministic.planDigest,
      incidentId: reviewedPlan.plan.incidentId,
      clusterId: reviewedPlan.plan.clusterId,
      createdAt: now,
    )..addEvent(type: 'transaction_created', message: '事务已从双重验证计划创建');
    store.save(record);
    return record;
  }

  void approve(TransactionRecord record, String approvedBy) {
    if (record.status == TransactionStatus.approved) return;
    if (record.status != TransactionStatus.verified) {
      throw StateError('当前状态不允许审批: ${record.status.name}');
    }
    if (approvedBy.trim().isEmpty) throw ArgumentError('审批人不能为空');
    final now = DateTime.now().toUtc();
    record
      ..status = TransactionStatus.approved
      ..approvedBy = approvedBy.trim()
      ..approvedAt = now
      ..addEvent(type: 'transaction_approved', message: '用户已批准事务', time: now);
    store.save(record);
  }

  Future<TransactionRecord> execute(
    TransactionRecord record,
    ReviewedPlanRecord reviewedPlan,
    ClusterDefinition cluster, {
    CancellationToken? cancellation,
  }) async {
    if (record.isTerminal) return record;
    if (record.status != TransactionStatus.approved) {
      throw StateError('事务必须先审批');
    }
    if (!reviewedPlan.accepted ||
        record.planDigest != reviewedPlan.deterministic.planDigest) {
      throw StateError('执行时计划验证状态或摘要已变化');
    }
    if (record.clusterId != cluster.id) throw StateError('事务目标集群不一致');

    final forward = _topologicalForwardActions(reviewedPlan.plan.actions);
    final targetHosts = <String>{
      for (final action in forward) ...action.target.resolve(cluster),
    };
    if (!locks.tryAcquireAll(record.id, targetHosts)) {
      throw StateError('目标主机正在被其他事务占用');
    }

    try {
      record
        ..status = TransactionStatus.prechecking
        ..addEvent(type: 'precheck_started', message: '开始事务前置检查');
      store.save(record);

      for (final action in forward) {
        if (cancellation?.isCancelled ?? false) {
          return await _stopAndCompensate(
            record,
            reviewedPlan.plan,
            '用户取消事务',
            cancelled: true,
          );
        }
        record.currentActionId = action.id;
        final targets = action.target.resolve(cluster);
        final canaryCount = cluster.canaryCount.clamp(1, targets.length);
        final canaries = targets.take(canaryCount).toList();
        final remaining = targets.skip(canaryCount).toList();

        record
          ..status = TransactionStatus.canaryRunning
          ..addEvent(
            type: 'canary_started',
            message: '开始金丝雀批次',
            actionId: action.id,
            data: {'hosts': canaries},
          );
        store.save(record);
        final canarySucceeded = await _executeBatch(record, action, canaries);
        if (!canarySucceeded) {
          return await _stopAndCompensate(record, reviewedPlan.plan, '金丝雀批次失败');
        }
        if (cancellation?.isCancelled ?? false) {
          return await _stopAndCompensate(
            record,
            reviewedPlan.plan,
            '用户取消事务',
            cancelled: true,
          );
        }

        for (
          var offset = 0;
          offset < remaining.length;
          offset += action.maxConcurrency
        ) {
          if (cancellation?.isCancelled ?? false) {
            return await _stopAndCompensate(
              record,
              reviewedPlan.plan,
              '用户取消事务',
              cancelled: true,
            );
          }
          final end = (offset + action.maxConcurrency).clamp(
            0,
            remaining.length,
          );
          final batch = remaining.sublist(offset, end);
          record
            ..status = TransactionStatus.batchRunning
            ..addEvent(
              type: 'batch_started',
              message: '开始后续批次',
              actionId: action.id,
              data: {'hosts': batch},
            );
          store.save(record);
          final batchSucceeded = await _executeBatch(record, action, batch);
          if (!batchSucceeded) {
            return await _stopAndCompensate(record, reviewedPlan.plan, '后续批次失败');
          }
        }
      }

      record
        ..status = TransactionStatus.succeeded
        ..currentActionId = null
        ..addEvent(type: 'transaction_succeeded', message: '全部动作和健康验证通过');
      store.save(record);
      return record;
    } finally {
      locks.releaseAll(record.id);
    }
  }

  TransactionRecord recover(TransactionRecord record) {
    if (record.isTerminal) return record;
    final uncertain = record.steps.values.where(
      (step) => step.status == HostActionStatus.executing,
    );
    if (uncertain.isNotEmpty) {
      for (final step in uncertain) {
        step
          ..status = HostActionStatus.uncertain
          ..error = '应用在远端写操作完成状态未知时重启';
      }
      record
        ..status = TransactionStatus.manualIntervention
        ..failureReason = '存在执行结果未知的远端写操作，禁止自动重放'
        ..addEvent(
          type: 'recovery_requires_review',
          message: '发现 EXECUTING 状态，事务转人工复核',
        );
      store.save(record);
    }
    return record;
  }

  Future<bool> _executeBatch(
    TransactionRecord record,
    RemediationAction action,
    List<String> hostIds,
  ) async {
    if (hostIds.isEmpty) return true;
    final results = await Future.wait(
      hostIds.map((hostId) => _executeHost(record, action, hostId)),
    );
    return results.every((result) => result);
  }

  Future<bool> _executeHost(
    TransactionRecord record,
    RemediationAction action,
    String hostId,
  ) async {
    final key = '${action.id}@$hostId';
    final existing = record.steps[key];
    if (existing?.status == HostActionStatus.succeeded) return true;
    if (existing?.status == HostActionStatus.executing) {
      existing!
        ..status = HostActionStatus.uncertain
        ..error = '检测到未决 EXECUTING 状态';
      store.save(record);
      return false;
    }
    final step =
        existing ??
        HostActionRecord(
          actionId: action.id,
          hostId: hostId,
          updatedAt: DateTime.now().toUtc(),
        );
    record.steps[key] = step;
    final transport = resolveTransport(hostId);
    if (transport == null) {
      return _failStep(record, step, '主机未连接');
    }

    try {
      step
        ..status = HostActionStatus.prechecking
        ..updatedAt = DateTime.now().toUtc();
      store.save(record);
      for (final condition in action.preconditions) {
        final result = await transport.check(condition, hostId);
        if (!result.passed) {
          return _failStep(record, step, '前置条件失败: ${result.summary}');
        }
      }

      // 先持久化 EXECUTING，再触发远端副作用。崩溃恢复时禁止自动重放。
      step
        ..status = HostActionStatus.executing
        ..attempts += 1
        ..updatedAt = DateTime.now().toUtc();
      record.addEvent(
        type: 'action_executing',
        message: '开始执行类型化动作',
        actionId: action.id,
        hostId: hostId,
      );
      store.save(record);
      final result = await transport.execute(action, hostId);
      if (!result.succeeded) {
        return _failStep(record, step, result.summary);
      }

      step
        ..status = HostActionStatus.validating
        ..summary = result.summary
        ..updatedAt = DateTime.now().toUtc();
      store.save(record);
      for (final condition in [
        ...action.invariants,
        ...action.postconditions,
      ]) {
        final check = await transport.check(condition, hostId);
        if (!check.passed) {
          return _failStep(record, step, '执行后验证失败: ${check.summary}');
        }
      }

      step
        ..status = HostActionStatus.succeeded
        ..updatedAt = DateTime.now().toUtc();
      if (!record.completedForwardKeys.contains(key)) {
        record.completedForwardKeys.add(key);
      }
      record.addEvent(
        type: 'action_succeeded',
        message: result.summary,
        actionId: action.id,
        hostId: hostId,
      );
      store.save(record);
      return true;
    } catch (error) {
      return _failStep(record, step, error.toString());
    }
  }

  bool _failStep(
    TransactionRecord record,
    HostActionRecord step,
    String error,
  ) {
    step
      ..status = HostActionStatus.failed
      ..error = error
      ..updatedAt = DateTime.now().toUtc();
    record.addEvent(
      type: 'action_failed',
      message: error,
      actionId: step.actionId,
      hostId: step.hostId,
    );
    store.save(record);
    return false;
  }

  Future<TransactionRecord> _stopAndCompensate(
    TransactionRecord record,
    RemediationPlan plan,
    String reason, {
    bool cancelled = false,
  }) async {
    record
      ..status = TransactionStatus.propagationStopped
      ..failureReason = reason
      ..addEvent(type: 'propagation_stopped', message: reason);
    store.save(record);
    final actions = {for (final action in plan.actions) action.id: action};
    var compensationFailed = false;

    record
      ..status = TransactionStatus.compensating
      ..addEvent(type: 'compensation_started', message: '开始逆序补偿已成功动作');
    store.save(record);
    for (final key in record.completedForwardKeys.reversed) {
      final forwardStep = record.steps[key]!;
      final forwardAction = actions[forwardStep.actionId]!;
      final compensationId = forwardAction.compensationActionId;
      if (compensationId == null) {
        compensationFailed = true;
        forwardStep
          ..status = HostActionStatus.compensationFailed
          ..error = '动作不可逆或未配置补偿';
        continue;
      }
      final compensation = actions[compensationId];
      final transport = resolveTransport(forwardStep.hostId);
      if (compensation == null || transport == null) {
        compensationFailed = true;
        forwardStep
          ..status = HostActionStatus.compensationFailed
          ..error = compensation == null ? '补偿动作不存在' : '补偿时主机未连接';
        continue;
      }
      forwardStep
        ..status = HostActionStatus.compensating
        ..updatedAt = DateTime.now().toUtc();
      store.save(record);
      try {
        final result = await transport.execute(
          compensation,
          forwardStep.hostId,
        );
        if (!result.succeeded) throw StateError(result.summary);
        forwardStep
          ..status = HostActionStatus.compensated
          ..summary = result.summary
          ..updatedAt = DateTime.now().toUtc();
        record.addEvent(
          type: 'action_compensated',
          message: result.summary,
          actionId: forwardAction.id,
          hostId: forwardStep.hostId,
        );
      } catch (error) {
        compensationFailed = true;
        forwardStep
          ..status = HostActionStatus.compensationFailed
          ..error = error.toString()
          ..updatedAt = DateTime.now().toUtc();
        record.addEvent(
          type: 'compensation_failed',
          message: error.toString(),
          actionId: forwardAction.id,
          hostId: forwardStep.hostId,
        );
      }
      store.save(record);
    }

    record
      ..status = compensationFailed
          ? TransactionStatus.manualIntervention
          : cancelled
          ? TransactionStatus.cancelled
          : TransactionStatus.rolledBack
      ..currentActionId = null
      ..addEvent(
        type: compensationFailed
            ? 'manual_intervention'
            : 'transaction_rolled_back',
        message: compensationFailed ? '部分动作无法补偿，需要人工处理' : '已完成全部补偿',
      );
    store.save(record);
    return record;
  }

  static List<RemediationAction> _topologicalForwardActions(
    List<RemediationAction> actions,
  ) {
    final forward = actions
        .where((action) => action.mode == ActionMode.forward)
        .toList();
    final byId = {for (final action in forward) action.id: action};
    final visited = <String>{};
    final result = <RemediationAction>[];

    void visit(RemediationAction action) {
      if (!visited.add(action.id)) return;
      for (final dependency in action.dependsOn) {
        final target = byId[dependency];
        if (target != null) visit(target);
      }
      result.add(action);
    }

    for (final action in forward) {
      visit(action);
    }
    return result;
  }
}
