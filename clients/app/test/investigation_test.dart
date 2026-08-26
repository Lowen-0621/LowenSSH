import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/active_diagnosis.dart';
import 'package:lowenssh/core/evidence.dart';
import 'package:lowenssh/core/investigation.dart';
import 'package:lowenssh/core/probes.dart';

InvestigationSession _session() => InvestigationSession.start(
  incidentId: 'incident-1',
  clusterId: 'cluster-1',
  title: '支付服务不可用',
  startedAt: DateTime.utc(2026, 8, 20),
  hypotheses: const [
    DiagnosticHypothesis(
      id: 'service-down',
      title: '服务停止',
      confidence: .5,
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
      id: 'service-status',
      request: ProbeRequest(
        ProbeKind.serviceStatus,
        parameters: {'service': 'nginx'},
      ),
      hostIds: ['h1', 'h2'],
      discriminatesHypothesisIds: {'service-down', 'network'},
    ),
  ],
);

ProbeObservation _observation(String hostId, int second) => ProbeObservation(
  hostId: hostId,
  kind: ProbeKind.serviceStatus,
  status: ProbeStatus.succeeded,
  startedAt: DateTime.utc(2026, 8, 20, 0, 0, second),
  duration: const Duration(milliseconds: 20),
  data: const {'active': 'inactive'},
  raw: 'service=nginx\nactive=inactive',
);

void main() {
  group('可恢复调查会话', () {
    test('探测、证据评估和充分证据停止形成闭环', () {
      final session = _session();
      final decision = session.nextDecision();
      expect(decision.selected!.candidate.id, 'service-status');

      final evidence = session.recordProbeObservations('service-status', [
        _observation('h1', 1),
        _observation('h2', 2),
      ]);
      expect(session.status, InvestigationStatus.awaitingAssessment);
      expect(evidence.length, 2);
      expect(
        session.graph.nodes
            .where((node) => node.kind == EvidenceKind.host)
            .length,
        2,
      );
      expect(() => session.nextDecision(), throwsStateError);

      session.applyAssessments([
        for (final node in evidence)
          HypothesisAssessment(
            hypothesisId: 'service-down',
            evidenceId: node.id,
            impact: .9,
            reason: '两台节点服务均为 inactive',
          ),
      ], assessedAt: DateTime.utc(2026, 8, 20, 0, 1));
      expect(session.status, InvestigationStatus.investigating);
      expect(session.hypotheses.first.status, HypothesisStatus.confirmed);
      expect(
        session.graph.edges
            .where((edge) => edge.relation == EvidenceRelation.supports)
            .length,
        2,
      );

      final complete = session.nextDecision();
      expect(complete.kind, ActiveProbeDecisionKind.sufficientEvidence);
      expect(session.status, InvestigationStatus.sufficientEvidence);
    });

    test('拒绝候选范围外主机和未知证据', () {
      final session = _session();
      expect(
        () => session.recordProbeObservations('service-status', [
          _observation('outside', 1),
        ]),
        throwsArgumentError,
      );

      session.recordProbeObservations('service-status', [
        _observation('h1', 1),
      ]);
      expect(
        () => session.applyAssessments(const [
          HypothesisAssessment(
            hypothesisId: 'service-down',
            evidenceId: 'missing',
            impact: 1,
          ),
        ]),
        throwsArgumentError,
      );
    });

    test('会话可原子持久化并从等待评估状态恢复', () {
      final session = _session();
      session.recordProbeObservations('service-status', [
        _observation('h1', 1),
      ]);
      final directory = Directory.systemTemp.createTempSync('investigation-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final store = InvestigationStore(directory)..save(session);
      final restored = store.load('incident-1');

      expect(restored, isNotNull);
      expect(restored!.status, InvestigationStatus.awaitingAssessment);
      expect(restored.pendingCandidateId, 'service-status');
      expect(restored.executedCandidateIds, {'service-status'});
      expect(restored.graph.nodes.length, session.graph.nodes.length);
      expect(() => store.load('../escape'), throwsArgumentError);
    });
  });
}
