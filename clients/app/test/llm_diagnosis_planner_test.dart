import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/active_diagnosis.dart';
import 'package:lowenssh/core/cluster.dart';
import 'package:lowenssh/core/glm.dart';
import 'package:lowenssh/core/investigation.dart';
import 'package:lowenssh/core/llm_diagnosis.dart';
import 'package:lowenssh/core/llm_remediation_planner.dart';
import 'package:lowenssh/core/plan_verifier.dart';
import 'package:lowenssh/core/probes.dart';

const _cluster = ClusterDefinition(
  id: 'cluster-1',
  name: 'cluster',
  nodes: [
    ClusterNode(hostId: 'h1', role: 'web', services: ['nginx']),
    ClusterNode(hostId: 'h2', role: 'web', services: ['nginx']),
  ],
);

InvestigationSession _awaitingAssessment() {
  final session = InvestigationSession.start(
    incidentId: 'incident-1',
    clusterId: 'cluster-1',
    title: 'nginx down',
    hypotheses: const [
      DiagnosticHypothesis(
        id: 'service-down',
        title: '服务停止',
        discriminatingProbes: {ProbeKind.serviceStatus},
      ),
      DiagnosticHypothesis(
        id: 'network',
        title: '网络异常',
        confidence: .3,
        discriminatingProbes: {ProbeKind.listeningPorts},
      ),
    ],
    candidates: const [
      ProbeCandidate(
        id: 'service-nginx',
        request: ProbeRequest(
          ProbeKind.serviceStatus,
          parameters: {'service': 'nginx'},
        ),
        hostIds: ['h1', 'h2'],
        discriminatesHypothesisIds: {'service-down', 'network'},
      ),
    ],
    startedAt: DateTime.utc(2026),
  );
  session.recordProbeObservations('service-nginx', [
    ProbeObservation(
      hostId: 'h1',
      kind: ProbeKind.serviceStatus,
      status: ProbeStatus.succeeded,
      startedAt: DateTime.utc(2026, 1, 1, 0, 0, 1),
      duration: const Duration(milliseconds: 10),
      data: const {'active': 'inactive'},
      raw: 'active=inactive\ntoken=must-not-leak',
    ),
    ProbeObservation(
      hostId: 'h2',
      kind: ProbeKind.serviceStatus,
      status: ProbeStatus.succeeded,
      startedAt: DateTime.utc(2026, 1, 1, 0, 0, 2),
      duration: const Duration(milliseconds: 10),
      data: const {'active': 'inactive'},
      raw: 'active=inactive',
    ),
  ]);
  return session;
}

void main() {
  group('LLM 证据评估器', () {
    test('只接受现有 ID、范围数值并脱敏常见秘密', () async {
      final session = _awaitingAssessment();
      final evidence = session.graph.nodes
          .where((node) => node.kind.name == 'probe')
          .toList();
      late List<ChatMessage> captured;
      final assessor = LlmEvidenceAssessor(
        complete: (messages) async {
          captured = messages;
          return jsonEncode({
            'assessments': [
              for (final node in evidence)
                {
                  'hypothesisId': 'service-down',
                  'evidenceId': node.id,
                  'impact': .9,
                  'reliability': .95,
                  'reason': 'service inactive',
                },
            ],
          });
        },
      );
      final assessments = await assessor.assess(session);

      expect(assessments.length, 2);
      expect(captured.last.content, isNot(contains('must-not-leak')));
      session.applyAssessments(assessments);
      expect(session.hypotheses.first.status, HypothesisStatus.confirmed);
      expect(
        session.nextDecision().kind,
        ActiveProbeDecisionKind.sufficientEvidence,
      );
    });

    test('模型引用未知 evidenceId 时拒绝', () async {
      final assessor = LlmEvidenceAssessor(
        complete: (_) async =>
            '{"assessments":[{"hypothesisId":"service-down","evidenceId":"missing","impact":1,"reliability":1}]}',
      );
      await expectLater(
        assessor.assess(_awaitingAssessment()),
        throwsFormatException,
      );
    });
  });

  group('LLM 类型化修复计划生成器', () {
    test('本地强制覆盖身份、审批和幂等字段并通过验证', () async {
      final session = _awaitingAssessment();
      final evidence = session.graph.nodes
          .where((node) => node.kind.name == 'probe')
          .toList();
      session.applyAssessments([
        for (final node in evidence)
          HypothesisAssessment(
            hypothesisId: 'service-down',
            evidenceId: node.id,
            impact: .9,
            reliability: .95,
          ),
      ]);
      session.nextDecision();
      late List<ChatMessage> captured;
      final planner = LlmRemediationPlanner(
        complete: (messages) async {
          captured = messages;
          return jsonEncode({
            'title': 'restart nginx canary',
            'actions': [
              {
                'id': 'restart-nginx',
                'type': 'restart_service',
                'mode': 'forward',
                'target': {
                  'hostIds': ['h1', 'h2'],
                },
                'parameters': {'service': 'nginx'},
                'evidenceIds': evidence.map((node) => node.id).toList(),
                'preconditions': [
                  {
                    'id': 'pre',
                    'kind': 'serviceState',
                    'parameters': {'service': 'nginx'},
                    'expected': 'inactive',
                  },
                ],
                'invariants': [
                  {
                    'id': 'port',
                    'kind': 'portListening',
                    'parameters': {'port': 80},
                    'expected': true,
                  },
                ],
                'postconditions': [
                  {
                    'id': 'post',
                    'kind': 'serviceState',
                    'parameters': {'service': 'nginx'},
                    'expected': 'active',
                  },
                ],
                'reversible': false,
                'irreversibilityReason':
                    'restart cannot restore process memory',
                'risk': 'medium',
                'requiresApproval': false,
                'maxConcurrency': 1,
                'timeoutSeconds': 60,
                'idempotencyKey': 'model-controlled-value',
              },
            ],
          });
        },
      );
      final plan = await planner.generate(
        planId: 'plan-local',
        investigation: session,
        cluster: _cluster,
        createdAt: DateTime.utc(2026, 8, 20),
      );

      expect(plan.id, 'plan-local');
      expect(plan.incidentId, session.incidentId);
      expect(plan.actions.single.requiresApproval, true);
      expect(plan.actions.single.idempotencyKey, 'incident-1:restart-nginx');
      expect(captured.last.content, isNot(contains('must-not-leak')));
      final verified = const DeterministicPlanVerifier().verify(
        plan,
        _cluster,
        session.graph,
      );
      expect(
        verified.accepted,
        true,
        reason: verified.issues.map((e) => e.code).join(','),
      );
    });

    test('原始 Shell 动作类型无法解析', () async {
      final session = _awaitingAssessment();
      final evidence = session.graph.nodes
          .where((node) => node.kind.name == 'probe')
          .toList();
      session.applyAssessments([
        for (final node in evidence)
          HypothesisAssessment(
            hypothesisId: 'service-down',
            evidenceId: node.id,
            impact: .9,
          ),
      ]);
      session.nextDecision();
      final planner = LlmRemediationPlanner(
        complete: (_) async =>
            '{"title":"bad","actions":[{"id":"raw","type":"exec_shell","target":{"hostIds":["h1"]}}]}',
      );
      await expectLater(
        planner.generate(
          planId: 'plan',
          investigation: session,
          cluster: _cluster,
        ),
        throwsArgumentError,
      );
    });
  });
}
