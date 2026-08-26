import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/active_diagnosis.dart';
import 'package:lowenssh/core/cluster.dart';
import 'package:lowenssh/core/config.dart';
import 'package:lowenssh/core/investigation.dart';
import 'package:lowenssh/core/plan_verifier.dart';
import 'package:lowenssh/core/probes.dart';
import 'package:lowenssh/core/remediation.dart';
import 'package:lowenssh/core/reviewed_plan_store.dart';
import 'package:lowenssh/core/transaction.dart';
import 'package:lowenssh/state/cluster_provider.dart';
import 'package:lowenssh/state/config_provider.dart';
import 'package:lowenssh/state/connection_provider.dart';
import 'package:lowenssh/state/investigation_provider.dart';
import 'package:lowenssh/state/remediation_provider.dart';
import 'package:lowenssh/state/transaction_provider.dart';
import 'package:lowenssh/theme.dart';
import 'package:lowenssh/ui/proofops_pane.dart';

const _cluster = ClusterDefinition(
  id: 'cluster-1',
  name: '支付生产集群',
  environment: 'production',
  nodes: [
    ClusterNode(hostId: 'h1', role: 'web', services: ['nginx']),
    ClusterNode(hostId: 'h2', role: 'api', services: ['payment-api']),
    ClusterNode(hostId: 'h3', role: 'db', services: ['postgresql']),
  ],
);

InvestigationSession _investigation() {
  final session = InvestigationSession.start(
    incidentId: 'incident-1',
    clusterId: 'cluster-1',
    title: '支付服务不可用',
    hypotheses: const [
      DiagnosticHypothesis(id: 'service_down', title: '服务停止'),
      DiagnosticHypothesis(
        id: 'resource_pressure',
        title: '节点资源压力',
        confidence: .3,
      ),
    ],
    candidates: const [
      ProbeCandidate(
        id: 'service',
        request: ProbeRequest(ProbeKind.serviceStatus),
        hostIds: ['h1', 'h2'],
      ),
    ],
    startedAt: DateTime.utc(2026),
  );
  final evidence = session.recordProbeObservations('service', [
    ProbeObservation(
      hostId: 'h1',
      kind: ProbeKind.serviceStatus,
      status: ProbeStatus.succeeded,
      startedAt: DateTime.utc(2026, 1, 1, 0, 0, 1),
      duration: const Duration(milliseconds: 20),
      data: const {'active': 'inactive'},
      raw: 'active=inactive',
    ),
    ProbeObservation(
      hostId: 'h2',
      kind: ProbeKind.serviceStatus,
      status: ProbeStatus.succeeded,
      startedAt: DateTime.utc(2026, 1, 1, 0, 0, 2),
      duration: const Duration(milliseconds: 20),
      data: const {'active': 'inactive'},
      raw: 'active=inactive',
    ),
  ]);
  session.applyAssessments([
    for (final node in evidence)
      HypothesisAssessment(
        hypothesisId: 'service_down',
        evidenceId: node.id,
        impact: .9,
      ),
  ]);
  session.nextDecision();
  return session;
}

ReviewedPlanRecord _reviewed() {
  final plan = RemediationPlan(
    id: 'plan-1',
    incidentId: 'incident-1',
    clusterId: 'cluster-1',
    title: '重启 nginx',
    createdAt: DateTime.utc(2026),
    actions: const [
      RemediationAction(
        id: 'restart-nginx',
        type: RemediationActionType.restartService,
        target: TargetSelector(hostIds: ['h1']),
        parameters: {'service': 'nginx'},
        reversible: false,
        irreversibilityReason: 'restart is not reversible',
        risk: ActionRisk.medium,
        idempotencyKey: 'restart-nginx',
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
      blastRadius: 1,
    ),
    independent: const IndependentReviewResult(
      approved: true,
      reviewer: 'reviewer',
    ),
    updatedAt: DateTime.utc(2026),
  );
}

TransactionRecord _transaction() =>
    TransactionRecord(
        id: 'tx-1',
        planId: 'plan-1',
        planDigest:
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        incidentId: 'incident-1',
        clusterId: 'cluster-1',
        createdAt: DateTime.utc(2026),
        status: TransactionStatus.batchRunning,
      )
      ..addEvent(type: 'canary_started', message: '开始金丝雀', hostId: 'h1')
      ..addEvent(type: 'action_succeeded', message: 'nginx 已恢复', hostId: 'h1')
      ..addEvent(type: 'batch_started', message: '开始后续批次');

class _ConfigNotifier extends ConfigNotifier {
  final AppConfig initial;
  _ConfigNotifier(this.initial);
  @override
  AppConfig build() => initial;
}

class _ConnectionNotifier extends ConnectionNotifier {
  final ConnState initial;
  _ConnectionNotifier(this.initial);
  @override
  ConnState build() => initial;
}

class _ClusterNotifier extends ClusterNotifier {
  final ClusterState initial;
  _ClusterNotifier(this.initial);
  @override
  ClusterState build() => initial;
}

class _InvestigationNotifier extends InvestigationNotifier {
  final InvestigationState initial;
  _InvestigationNotifier(this.initial);
  @override
  InvestigationState build() => initial;
}

class _RemediationNotifier extends RemediationNotifier {
  final RemediationState initial;
  _RemediationNotifier(this.initial);
  @override
  RemediationState build() => initial;
}

class _TransactionNotifier extends TransactionNotifier {
  final TransactionState initial;
  _TransactionNotifier(this.initial);
  @override
  TransactionState build() => initial;
}

Widget _preview() {
  final investigation = _investigation();
  final reviewed = _reviewed();
  final transaction = _transaction();
  const config = AppConfig(
    hosts: [
      Host(id: 'h1', alias: 'web-01', host: '10.0.0.11'),
      Host(id: 'h2', alias: 'api-01', host: '10.0.0.12'),
      Host(id: 'h3', alias: 'db-01', host: '10.0.0.13'),
    ],
    clusters: [_cluster],
  );
  return ProviderScope(
    overrides: [
      configProvider.overrideWith(() => _ConfigNotifier(config)),
      connectionProvider.overrideWith(
        () => _ConnectionNotifier(const ConnState(connectedIds: {'h1', 'h2'})),
      ),
      clusterProvider.overrideWith(
        () => _ClusterNotifier(
          const ClusterState(selectedClusterId: 'cluster-1'),
        ),
      ),
      investigationProvider.overrideWith(
        () =>
            _InvestigationNotifier(InvestigationState(session: investigation)),
      ),
      remediationProvider.overrideWith(
        () => _RemediationNotifier(RemediationState(record: reviewed)),
      ),
      transactionProvider.overrideWith(
        () => _TransactionNotifier(
          TransactionState(record: transaction, running: true),
        ),
      ),
    ],
    child: MaterialApp(
      theme: buildTheme(),
      home: const Scaffold(body: SizedBox.expand(child: ProofOpsPane())),
    ),
  );
}

void main() {
  testWidgets('ProofOps 完整状态在桌面尺寸无布局溢出', (tester) async {
    tester.view.physicalSize = const Size(1440, 920);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_preview());
    await tester.pumpAndSettle();

    expect(find.text('ProofOps'), findsOneWidget);
    expect(find.text('支付生产集群 · production'), findsOneWidget);
    expect(find.text('主动调查'), findsOneWidget);
    expect(find.text('修复证明'), findsOneWidget);
    expect(find.text('金丝雀事务'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });

  testWidgets('ProofOps 在最小窗口内容宽度使用紧凑节点带', (tester) async {
    tester.view.physicalSize = const Size(700, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_preview());
    await tester.pumpAndSettle();

    expect(find.text('ProofOps'), findsOneWidget);
    expect(find.text('主动调查'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
