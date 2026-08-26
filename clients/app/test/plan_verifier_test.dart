import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/cluster.dart';
import 'package:lowenssh/core/evidence.dart';
import 'package:lowenssh/core/plan_verifier.dart';
import 'package:lowenssh/core/remediation.dart';

const _hashA =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _hashB =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

final _cluster = const ClusterDefinition(
  id: 'cluster-1',
  name: 'cluster',
  maxParallelism: 3,
  nodes: [
    ClusterNode(hostId: 'h1', role: 'web'),
    ClusterNode(hostId: 'h2', role: 'web'),
  ],
);

EvidenceGraph _evidence() => EvidenceGraph(incidentId: 'incident-1')
  ..addNode(
    EvidenceNode(
      id: 'e1',
      incidentId: 'incident-1',
      kind: EvidenceKind.probe,
      label: 'config drift',
      hostId: 'h1',
      observedAt: DateTime.utc(2026, 8, 20),
      source: 'test',
      contentHash: canonicalSha256('e1'),
    ),
  );

TypedCondition _fileHash(String id, String expected) => TypedCondition(
  id: id,
  kind: ConditionKind.fileHash,
  parameters: const {'path': '/etc/nginx/nginx.conf'},
  expected: expected,
);

TypedCondition _serviceActive(String id) => TypedCondition(
  id: id,
  kind: ConditionKind.serviceState,
  parameters: const {'service': 'nginx'},
  expected: 'active',
);

RemediationPlan _validPlan() => RemediationPlan(
  id: 'plan-1',
  incidentId: 'incident-1',
  clusterId: 'cluster-1',
  title: '原子修复 nginx 配置',
  createdAt: DateTime.utc(2026, 8, 20),
  actions: [
    RemediationAction(
      id: 'replace-config',
      type: RemediationActionType.replaceConfigAtomically,
      target: const TargetSelector(hostIds: ['h1']),
      parameters: const {
        'path': '/etc/nginx/nginx.conf',
        'content': 'events {}\nhttp {}\n',
        'expectedCurrentHash': _hashA,
        'snapshotId': 'snapshot-1',
      },
      evidenceIds: const ['e1'],
      preconditions: [_fileHash('pre-hash', _hashA)],
      invariants: [_serviceActive('service-health')],
      postconditions: [_fileHash('post-hash', _hashB)],
      compensationActionId: 'restore-config',
      risk: ActionRisk.high,
      idempotencyKey: 'incident-1:replace-config',
    ),
    const RemediationAction(
      id: 'restore-config',
      type: RemediationActionType.restoreConfigSnapshot,
      mode: ActionMode.compensation,
      target: TargetSelector(hostIds: ['h1']),
      parameters: {'path': '/etc/nginx/nginx.conf', 'snapshotId': 'snapshot-1'},
      risk: ActionRisk.high,
      idempotencyKey: 'incident-1:restore-config',
    ),
  ],
);

class _Reviewer implements IndependentPlanReviewer {
  final bool approved;
  int calls = 0;

  _Reviewer(this.approved);

  @override
  Future<IndependentReviewResult> review(
    RemediationPlan plan,
    ClusterDefinition cluster,
    EvidenceGraph evidence,
  ) async {
    calls++;
    return IndependentReviewResult(
      approved: approved,
      reviewer: 'independent-test-reviewer',
      findings: approved ? const [] : const ['证据语义不足'],
    );
  }
}

void main() {
  group('类型化修复计划', () {
    test('JSON 往返和计划摘要稳定', () {
      final plan = _validPlan();
      final round = RemediationPlan.fromJson(plan.toJson());
      expect(
        round.actions.first.type,
        RemediationActionType.replaceConfigAtomically,
      );
      expect(round.actions.last.mode, ActionMode.compensation);
      expect(canonicalSha256(round.toJson()), canonicalSha256(plan.toJson()));
    });
  });

  group('确定性计划验证器', () {
    test('证据、条件、补偿和策略完整的计划通过', () {
      final result = const DeterministicPlanVerifier().verify(
        _validPlan(),
        _cluster,
        _evidence(),
      );
      expect(
        result.accepted,
        true,
        reason: result.issues.map((e) => e.code).join(','),
      );
      expect(result.evidenceCoverage, 1);
      expect(result.blastRadius, 1);
      expect(result.planDigest, hasLength(64));
    });

    test('缺证据、条件、审批和补偿时集中返回全部错误', () {
      final invalid = RemediationPlan(
        id: 'bad',
        incidentId: 'incident-1',
        clusterId: 'cluster-1',
        title: 'bad',
        createdAt: DateTime.utc(2026),
        actions: const [
          RemediationAction(
            id: 'restart',
            type: RemediationActionType.restartService,
            target: TargetSelector(hostIds: ['h1']),
            parameters: {'service': 'nginx'},
            requiresApproval: false,
            risk: ActionRisk.medium,
            idempotencyKey: 'restart',
          ),
        ],
      );
      final result = const DeterministicPlanVerifier().verify(
        invalid,
        _cluster,
        _evidence(),
      );
      final codes = result.issues.map((issue) => issue.code).toSet();
      expect(result.accepted, false);
      expect(
        codes,
        containsAll([
          'EVIDENCE_REQUIRED',
          'PRECONDITION_REQUIRED',
          'INVARIANT_REQUIRED',
          'POSTCONDITION_REQUIRED',
          'APPROVAL_REQUIRED',
          'COMPENSATION_REQUIRED',
        ]),
      );
    });

    test('拒绝集群外目标、参数注入、风险低报和依赖环', () {
      final plan = RemediationPlan(
        id: 'bad-graph',
        incidentId: 'incident-1',
        clusterId: 'cluster-1',
        title: 'bad graph',
        createdAt: DateTime.utc(2026),
        actions: [
          RemediationAction(
            id: 'a',
            type: RemediationActionType.restartService,
            target: const TargetSelector(hostIds: ['outside']),
            parameters: const {'service': 'nginx;rm'},
            evidenceIds: const ['e1'],
            dependsOn: const ['b'],
            preconditions: [_serviceActive('a-pre')],
            invariants: [_serviceActive('a-inv')],
            postconditions: [_serviceActive('a-post')],
            reversible: false,
            irreversibilityReason: 'restart cannot restore process memory',
            risk: ActionRisk.low,
            idempotencyKey: 'a',
          ),
          RemediationAction(
            id: 'b',
            type: RemediationActionType.reloadService,
            target: const TargetSelector(hostIds: ['h1']),
            parameters: const {'service': 'nginx'},
            evidenceIds: const ['e1'],
            dependsOn: const ['a'],
            preconditions: [_serviceActive('b-pre')],
            invariants: [_serviceActive('b-inv')],
            postconditions: [_serviceActive('b-post')],
            reversible: false,
            irreversibilityReason: 'reload is not exactly reversible',
            risk: ActionRisk.low,
            idempotencyKey: 'b',
          ),
        ],
      );
      final result = const DeterministicPlanVerifier().verify(
        plan,
        _cluster,
        _evidence(),
      );
      final codes = result.issues.map((issue) => issue.code).toSet();
      expect(codes, contains('TARGET_OUTSIDE_CLUSTER'));
      expect(codes, contains('INVALID_SERVICE'));
      expect(codes, contains('RISK_UNDERSTATED'));
      expect(codes, contains('DEPENDENCY_CYCLE'));
    });

    test('未知证据与错误补偿模式被拒绝', () {
      final base = _validPlan();
      final badForward = RemediationAction(
        id: 'replace-config',
        type: RemediationActionType.replaceConfigAtomically,
        target: const TargetSelector(hostIds: ['h1']),
        parameters: const {
          'path': '/etc/nginx/nginx.conf',
          'content': 'x',
          'expectedCurrentHash': _hashA,
          'snapshotId': 'snapshot-2',
        },
        evidenceIds: const ['missing'],
        preconditions: [_fileHash('pre', _hashA)],
        invariants: [_serviceActive('inv')],
        postconditions: [_fileHash('post', _hashB)],
        compensationActionId: 'not-compensation',
        risk: ActionRisk.high,
        idempotencyKey: 'forward',
      );
      final notCompensation = RemediationAction(
        id: 'not-compensation',
        type: RemediationActionType.reloadService,
        target: const TargetSelector(hostIds: ['h1']),
        parameters: const {'service': 'nginx'},
        evidenceIds: const ['e1'],
        preconditions: [_serviceActive('pre2')],
        invariants: [_serviceActive('inv2')],
        postconditions: [_serviceActive('post2')],
        reversible: false,
        irreversibilityReason: 'reload',
        risk: ActionRisk.low,
        idempotencyKey: 'not-compensation',
      );
      final result = const DeterministicPlanVerifier().verify(
        RemediationPlan(
          id: base.id,
          incidentId: base.incidentId,
          clusterId: base.clusterId,
          title: base.title,
          createdAt: base.createdAt,
          actions: [badForward, notCompensation],
        ),
        _cluster,
        _evidence(),
      );
      final codes = result.issues.map((issue) => issue.code).toSet();
      expect(codes, contains('UNKNOWN_EVIDENCE'));
      expect(codes, contains('INVALID_COMPENSATION_MODE'));
    });
  });

  group('独立复核协调器', () {
    test('确定性拒绝时不调用模型复核', () async {
      final reviewer = _Reviewer(true);
      final invalid = RemediationPlan(
        id: 'empty',
        incidentId: 'incident-1',
        clusterId: 'cluster-1',
        title: 'empty',
        createdAt: DateTime.utc(2026),
        actions: const [],
      );
      final result = await PlanReviewCoordinator(
        reviewer: reviewer,
      ).review(invalid, _cluster, _evidence());
      expect(result.accepted, false);
      expect(reviewer.calls, 0);
    });

    test('确定性通过后独立复核仍可否决', () async {
      final reviewer = _Reviewer(false);
      final result = await PlanReviewCoordinator(
        reviewer: reviewer,
      ).review(_validPlan(), _cluster, _evidence());
      expect(result.deterministic.accepted, true);
      expect(result.independent!.approved, false);
      expect(result.accepted, false);
      expect(reviewer.calls, 1);
    });

    test('两层都通过才最终接受', () async {
      final reviewer = _Reviewer(true);
      final result = await PlanReviewCoordinator(
        reviewer: reviewer,
      ).review(_validPlan(), _cluster, _evidence());
      expect(result.accepted, true);
    });
  });
}
