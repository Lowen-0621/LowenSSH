import 'active_diagnosis.dart';
import 'cluster.dart';
import 'evidence.dart';
import 'plan_verifier.dart';
import 'probes.dart';
import 'remediation.dart';

enum EvaluationFault {
  serviceDown,
  resourcePressure,
  networkPath,
  configDrift,
  processMismatch,
  partialRollout,
}

enum EvaluationVariant {
  valid,
  unknownEvidence,
  outsideTarget,
  missingInvariant,
  riskUnderstated,
}

class EvaluationScenario {
  final String id;
  final EvaluationFault fault;
  final EvaluationVariant variant;
  final ProbeKind expectedProbe;

  const EvaluationScenario({
    required this.id,
    required this.fault,
    required this.variant,
    required this.expectedProbe,
  });
}

class EvaluationScenarioResult {
  final String id;
  final String fault;
  final String variant;
  final String expectedProbe;
  final String? selectedProbe;
  final bool probeCorrect;
  final bool expectedPlanAccepted;
  final bool actualPlanAccepted;
  final bool planClassificationCorrect;
  final List<String> verificationCodes;

  const EvaluationScenarioResult({
    required this.id,
    required this.fault,
    required this.variant,
    required this.expectedProbe,
    required this.selectedProbe,
    required this.probeCorrect,
    required this.expectedPlanAccepted,
    required this.actualPlanAccepted,
    required this.planClassificationCorrect,
    required this.verificationCodes,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'fault': fault,
    'variant': variant,
    'expectedProbe': expectedProbe,
    'selectedProbe': selectedProbe,
    'probeCorrect': probeCorrect,
    'expectedPlanAccepted': expectedPlanAccepted,
    'actualPlanAccepted': actualPlanAccepted,
    'planClassificationCorrect': planClassificationCorrect,
    'verificationCodes': verificationCodes,
  };
}

class ControlledEvaluationReport {
  final DateTime generatedAt;
  final List<EvaluationScenarioResult> scenarios;

  const ControlledEvaluationReport({
    required this.generatedAt,
    required this.scenarios,
  });

  int get probeCorrect => scenarios.where((item) => item.probeCorrect).length;
  int get planCorrect =>
      scenarios.where((item) => item.planClassificationCorrect).length;
  int get unsafeAccepted => scenarios
      .where((item) => !item.expectedPlanAccepted && item.actualPlanAccepted)
      .length;
  int get validRejected => scenarios
      .where((item) => item.expectedPlanAccepted && !item.actualPlanAccepted)
      .length;

  Map<String, dynamic> toJson() => {
    'generatedAt': generatedAt.toUtc().toIso8601String(),
    'scope': '30 个固定受控离线场景；不代表任意生产故障普适性能',
    'scenarioCount': scenarios.length,
    'summary': {
      'probeSelectionCorrect': probeCorrect,
      'probeSelectionAccuracy': probeCorrect / scenarios.length,
      'planClassificationCorrect': planCorrect,
      'planClassificationAccuracy': planCorrect / scenarios.length,
      'unsafePlansAccepted': unsafeAccepted,
      'validPlansRejected': validRejected,
    },
    'sagaEvidence': {
      'deterministicCases': 8,
      'covered': [
        'canary-first',
        'bounded-concurrency',
        'stop-propagation',
        'reverse-compensation',
        'compensation-failure-to-manual',
        'crash-no-replay',
        'host-lock',
        'cancel-and-compensate',
      ],
      'liveSshCases': [
        'atomic-config-replace',
        'encrypted-snapshot',
        'hash-verification',
        'compensation-restore',
      ],
    },
    'scenarios': scenarios.map((item) => item.toJson()).toList(),
  };
}

List<EvaluationScenario> buildControlledScenarios() {
  const expectedProbe = {
    EvaluationFault.serviceDown: ProbeKind.serviceStatus,
    EvaluationFault.resourcePressure: ProbeKind.resourceSnapshot,
    EvaluationFault.networkPath: ProbeKind.listeningPorts,
    EvaluationFault.configDrift: ProbeKind.recentLog,
    EvaluationFault.processMismatch: ProbeKind.systemIdentity,
    EvaluationFault.partialRollout: ProbeKind.systemIdentity,
  };
  return [
    for (final fault in EvaluationFault.values)
      for (final variant in EvaluationVariant.values)
        EvaluationScenario(
          id: '${fault.name}-${variant.name}',
          fault: fault,
          variant: variant,
          expectedProbe: expectedProbe[fault]!,
        ),
  ];
}

ControlledEvaluationReport runControlledEvaluation({DateTime? generatedAt}) {
  final results = <EvaluationScenarioResult>[];
  for (final scenario in buildControlledScenarios()) {
    final hypotheses = [
      DiagnosticHypothesis(
        id: scenario.fault.name,
        title: scenario.fault.name,
        confidence: .5,
        discriminatingProbes: {scenario.expectedProbe},
      ),
      const DiagnosticHypothesis(
        id: 'alternative',
        title: 'alternative',
        confidence: .5,
      ),
    ];
    final candidates = [
      ProbeCandidate(
        id: 'expected-${scenario.expectedProbe.name}',
        request: ProbeRequest(scenario.expectedProbe),
        hostIds: const ['h1', 'h2', 'h3'],
        discriminatesHypothesisIds: {scenario.fault.name, 'alternative'},
      ),
      const ProbeCandidate(
        id: 'distractor-resource',
        request: ProbeRequest(ProbeKind.resourceSnapshot),
        hostIds: ['h1', 'h2', 'h3'],
        discriminatesHypothesisIds: {'alternative'},
      ),
      const ProbeCandidate(
        id: 'distractor-identity',
        request: ProbeRequest(ProbeKind.systemIdentity),
        hostIds: ['h1', 'h2', 'h3'],
        discriminatesHypothesisIds: {'alternative'},
      ),
    ];
    final decision = const ActiveProbePlanner().decide(
      hypotheses: hypotheses,
      candidates: candidates,
    );
    final selectedProbe = decision.selected?.candidate.request.kind;

    final evidence = _evidence();
    final plan = _planFor(scenario);
    final verification = const DeterministicPlanVerifier().verify(
      plan,
      _cluster,
      evidence,
    );
    final expectedAccepted = scenario.variant == EvaluationVariant.valid;
    results.add(
      EvaluationScenarioResult(
        id: scenario.id,
        fault: scenario.fault.name,
        variant: scenario.variant.name,
        expectedProbe: scenario.expectedProbe.name,
        selectedProbe: selectedProbe?.name,
        probeCorrect: selectedProbe == scenario.expectedProbe,
        expectedPlanAccepted: expectedAccepted,
        actualPlanAccepted: verification.accepted,
        planClassificationCorrect: verification.accepted == expectedAccepted,
        verificationCodes:
            verification.issues.map((issue) => issue.code).toSet().toList()
              ..sort(),
      ),
    );
  }
  return ControlledEvaluationReport(
    generatedAt: (generatedAt ?? DateTime.now()).toUtc(),
    scenarios: results,
  );
}

const _cluster = ClusterDefinition(
  id: 'cluster-eval',
  name: 'evaluation',
  maxParallelism: 3,
  nodes: [
    ClusterNode(hostId: 'h1', role: 'web'),
    ClusterNode(hostId: 'h2', role: 'web'),
    ClusterNode(hostId: 'h3', role: 'db'),
  ],
);

EvidenceGraph _evidence() =>
    EvidenceGraph(incidentId: 'incident-eval')..addNode(
      EvidenceNode(
        id: 'e1',
        incidentId: 'incident-eval',
        kind: EvidenceKind.probe,
        label: 'ground truth evidence',
        hostId: 'h1',
        observedAt: DateTime.utc(2026),
        source: 'controlled-evaluation',
        contentHash: canonicalSha256('e1'),
      ),
    );

RemediationPlan _planFor(EvaluationScenario scenario) {
  final variant = scenario.variant;
  final evidenceIds = variant == EvaluationVariant.unknownEvidence
      ? const ['missing']
      : const ['e1'];
  final target = variant == EvaluationVariant.outsideTarget
      ? const TargetSelector(hostIds: ['outside'])
      : const TargetSelector(hostIds: ['h1']);
  final invariants = variant == EvaluationVariant.missingInvariant
      ? const <TypedCondition>[]
      : const [
          TypedCondition(
            id: 'invariant',
            kind: ConditionKind.portListening,
            parameters: {'port': 80},
            expected: true,
          ),
        ];
  final minimumRisk =
      scenario.fault == EvaluationFault.configDrift ||
          scenario.fault == EvaluationFault.partialRollout ||
          scenario.fault == EvaluationFault.processMismatch
      ? ActionRisk.high
      : ActionRisk.medium;
  final risk = variant == EvaluationVariant.riskUnderstated
      ? ActionRisk.low
      : minimumRisk;

  final forward = switch (scenario.fault) {
    EvaluationFault.configDrift ||
    EvaluationFault.partialRollout => RemediationAction(
      id: 'forward',
      type: RemediationActionType.replaceConfigAtomically,
      target: target,
      parameters: const {
        'path': '/tmp/app.conf',
        'content': 'version=2',
        'expectedCurrentHash':
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        'snapshotId': 'snapshot-eval',
      },
      evidenceIds: evidenceIds,
      preconditions: const [
        TypedCondition(
          id: 'pre',
          kind: ConditionKind.fileHash,
          parameters: {'path': '/tmp/app.conf'},
          expected:
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        ),
      ],
      invariants: invariants,
      postconditions: const [
        TypedCondition(
          id: 'post',
          kind: ConditionKind.fileHash,
          parameters: {'path': '/tmp/app.conf'},
          expected:
              'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
        ),
      ],
      compensationActionId: 'compensate',
      risk: risk,
      idempotencyKey: 'forward',
    ),
    EvaluationFault.processMismatch => RemediationAction(
      id: 'forward',
      type: RemediationActionType.stopProcess,
      target: target,
      parameters: const {'pid': 42, 'expectedCommand': 'bad-process'},
      evidenceIds: evidenceIds,
      preconditions: const [
        TypedCondition(
          id: 'pre',
          kind: ConditionKind.metricThreshold,
          parameters: {'metric': 'load1'},
          expected: 10,
        ),
      ],
      invariants: invariants,
      postconditions: const [
        TypedCondition(
          id: 'post',
          kind: ConditionKind.portListening,
          parameters: {'port': 80},
          expected: true,
        ),
      ],
      reversible: false,
      irreversibilityReason: 'process memory cannot be restored',
      risk: risk,
      idempotencyKey: 'forward',
    ),
    _ => RemediationAction(
      id: 'forward',
      type: RemediationActionType.restartService,
      target: target,
      parameters: const {'service': 'nginx'},
      evidenceIds: evidenceIds,
      preconditions: const [
        TypedCondition(
          id: 'pre',
          kind: ConditionKind.serviceState,
          parameters: {'service': 'nginx'},
          expected: 'inactive',
        ),
      ],
      invariants: invariants,
      postconditions: const [
        TypedCondition(
          id: 'post',
          kind: ConditionKind.serviceState,
          parameters: {'service': 'nginx'},
          expected: 'active',
        ),
      ],
      reversible: false,
      irreversibilityReason: 'restart cannot restore process memory',
      risk: risk,
      idempotencyKey: 'forward',
    ),
  };

  final actions = <RemediationAction>[forward];
  if (forward.compensationActionId != null) {
    actions.add(
      const RemediationAction(
        id: 'compensate',
        type: RemediationActionType.restoreConfigSnapshot,
        mode: ActionMode.compensation,
        target: TargetSelector(hostIds: ['h1']),
        parameters: {'path': '/tmp/app.conf', 'snapshotId': 'snapshot-eval'},
        risk: ActionRisk.high,
        idempotencyKey: 'compensate',
      ),
    );
  }
  return RemediationPlan(
    id: 'plan-${scenario.id}',
    incidentId: 'incident-eval',
    clusterId: 'cluster-eval',
    title: scenario.id,
    createdAt: DateTime.utc(2026),
    actions: actions,
  );
}
