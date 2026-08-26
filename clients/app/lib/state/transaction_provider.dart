import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/cancellation.dart';
import '../core/cluster.dart';
import '../core/saga_executor.dart';
import '../core/snapshot_store.dart';
import '../core/ssh_typed_actions.dart';
import '../core/transaction.dart';
import 'config_provider.dart';
import 'connection_provider.dart';
import 'remediation_provider.dart';

final HostOperationLockRegistry _transactionLocks = HostOperationLockRegistry();

class TransactionState {
  final TransactionRecord? record;
  final bool running;
  final String? error;

  const TransactionState({this.record, this.running = false, this.error});

  TransactionState copyWith({
    TransactionRecord? record,
    bool? running,
    String? error,
    bool clearError = false,
  }) => TransactionState(
    record: record ?? this.record,
    running: running ?? this.running,
    error: clearError ? null : (error ?? this.error),
  );
}

class TransactionNotifier extends Notifier<TransactionState> {
  static const _uuid = Uuid();
  CancellationController? _cancellation;

  String get _baseDirectory =>
      '${Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.'}'
      '/.lowenssh';

  TransactionStore get _store =>
      TransactionStore(Directory('$_baseDirectory/transactions'));

  ConfigSnapshotStore get _snapshots =>
      ConfigSnapshotStore(Directory('$_baseDirectory/snapshots'));

  @override
  TransactionState build() {
    ref.onDispose(() => _cancellation?.cancel());
    return const TransactionState();
  }

  TransactionRecord createFromReviewedPlan() {
    final reviewed = ref.read(remediationProvider).record;
    if (reviewed == null || !reviewed.accepted) {
      throw StateError('计划尚未通过双重验证');
    }
    final engine = _engine();
    final record = engine.create(
      transactionId: 'tx-${_uuid.v4()}',
      reviewedPlan: reviewed,
    );
    state = TransactionState(record: record);
    return record;
  }

  void approve(String approvedBy) {
    final record = state.record;
    if (record == null) throw StateError('当前没有事务');
    _engine().approve(record, approvedBy);
    state = state.copyWith(record: record, clearError: true);
  }

  Future<void> execute() async {
    final record = state.record;
    final reviewed = ref.read(remediationProvider).record;
    if (record == null || reviewed == null || state.running) return;
    final cluster = _cluster(record.clusterId);
    final cancellation = CancellationController();
    _cancellation = cancellation;
    state = state.copyWith(running: true, clearError: true);
    final refresh = Timer.periodic(const Duration(milliseconds: 150), (_) {
      if (identical(_cancellation, cancellation)) {
        state = TransactionState(record: record, running: true);
      }
    });
    try {
      await _engine().execute(
        record,
        reviewed,
        cluster,
        cancellation: cancellation.token,
      );
      state = TransactionState(record: record);
    } catch (error) {
      state = TransactionState(record: record, error: error.toString());
    } finally {
      refresh.cancel();
      if (identical(_cancellation, cancellation)) _cancellation = null;
    }
  }

  void cancel() {
    _cancellation?.cancel();
  }

  void load(String transactionId) {
    final record = _store.load(transactionId);
    if (record == null) throw StateError('找不到事务: $transactionId');
    final recovered = _engine().recover(record);
    state = TransactionState(record: recovered);
  }

  SagaTransactionEngine _engine() {
    final connections = ref.read(connectionProvider.notifier);
    final snapshots = _snapshots;
    return SagaTransactionEngine(
      store: _store,
      locks: _transactionLocks,
      resolveTransport: (hostId) {
        final ssh = connections.clientForHost(hostId);
        return ssh == null
            ? null
            : SshTypedActionTransport(ssh: ssh, snapshots: snapshots);
      },
    );
  }

  ClusterDefinition _cluster(String clusterId) =>
      ref
          .read(configProvider)
          .clusters
          .where((cluster) => cluster.id == clusterId)
          .firstOrNull ??
      (throw StateError('找不到事务目标集群: $clusterId'));
}

final transactionProvider =
    NotifierProvider<TransactionNotifier, TransactionState>(
      TransactionNotifier.new,
    );
