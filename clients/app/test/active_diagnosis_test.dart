import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/active_diagnosis.dart';
import 'package:lowenssh/core/probes.dart';

void main() {
  group('假设置信度更新', () {
    test('两条可靠支持证据可把候选提升为 confirmed', () {
      const hypothesis = DiagnosticHypothesis(id: 'disk-full', title: '磁盘已满');
      final updated = const HypothesisManager()
          .apply(
            [hypothesis],
            const [
              HypothesisAssessment(
                hypothesisId: 'disk-full',
                evidenceId: 'e1',
                impact: .9,
              ),
              HypothesisAssessment(
                hypothesisId: 'disk-full',
                evidenceId: 'e2',
                impact: .8,
              ),
            ],
          )
          .single;

      expect(updated.confidence, greaterThan(.85));
      expect(updated.status, HypothesisStatus.confirmed);
      expect(updated.supportingEvidenceIds, ['e1', 'e2']);
    });

    test('支持和反驳证据可重复应用但 evidenceId 不重复', () {
      const assessment = HypothesisAssessment(
        hypothesisId: 'network',
        evidenceId: 'e1',
        impact: -.6,
      );
      final updated = const HypothesisManager()
          .apply(
            const [DiagnosticHypothesis(id: 'network', title: '网络异常')],
            const [assessment, assessment],
          )
          .single;
      expect(updated.confidence, lessThan(.5));
      expect(updated.contradictingEvidenceIds, ['e1']);
    });

    test('拒绝越界 impact 和 reliability', () {
      expect(
        () => const HypothesisManager().apply(
          const [DiagnosticHypothesis(id: 'h', title: 'h')],
          const [
            HypothesisAssessment(
              hypothesisId: 'h',
              evidenceId: 'e',
              impact: 1.1,
            ),
          ],
        ),
        throwsArgumentError,
      );
    });
  });

  group('风险约束主动探测', () {
    const hypotheses = [
      DiagnosticHypothesis(
        id: 'service-down',
        title: '服务停止',
        confidence: .5,
        discriminatingProbes: {ProbeKind.serviceStatus},
      ),
      DiagnosticHypothesis(
        id: 'bad-config',
        title: '配置错误',
        confidence: .5,
        discriminatingProbes: {ProbeKind.recentLog},
      ),
    ];
    const candidates = [
      ProbeCandidate(
        id: 'service',
        request: ProbeRequest(
          ProbeKind.serviceStatus,
          parameters: {'service': 'nginx'},
        ),
        hostIds: ['h1'],
        discriminatesHypothesisIds: {'service-down', 'bad-config'},
      ),
      ProbeCandidate(
        id: 'logs',
        request: ProbeRequest(
          ProbeKind.recentLog,
          parameters: {'path': '/var/log/nginx/error.log'},
        ),
        hostIds: ['h1'],
        discriminatesHypothesisIds: {'bad-config'},
      ),
    ];

    test('优先选择信息覆盖高且成本低的探测', () {
      final decision = const ActiveProbePlanner().decide(
        hypotheses: hypotheses,
        candidates: candidates,
      );
      expect(decision.kind, ActiveProbeDecisionKind.probe);
      expect(decision.selected!.candidate.id, 'service');
      expect(decision.ranking.first.score, greaterThan(.1));
    });

    test('已执行候选不会重复选择', () {
      final decision = const ActiveProbePlanner().decide(
        hypotheses: hypotheses,
        candidates: candidates,
        executedCandidateIds: {'service'},
      );
      expect(decision.selected!.candidate.id, 'logs');
    });

    test('高置信、显著领先且有两条证据时停止探测', () {
      final decision = const ActiveProbePlanner().decide(
        hypotheses: const [
          DiagnosticHypothesis(
            id: 'confirmed',
            title: 'confirmed',
            confidence: .9,
            supportingEvidenceIds: ['e1', 'e2'],
          ),
          DiagnosticHypothesis(id: 'other', title: 'other', confidence: .4),
        ],
        candidates: candidates,
      );
      expect(decision.kind, ActiveProbeDecisionKind.sufficientEvidence);
    });

    test('预算耗尽或收益阈值过高时 ABSTAIN', () {
      final budget =
          const ActiveProbePlanner(
            policy: ActiveProbePolicy(maxProbes: 1),
          ).decide(
            hypotheses: hypotheses,
            candidates: candidates,
            executedCandidateIds: {'service'},
          );
      expect(budget.kind, ActiveProbeDecisionKind.abstain);

      final lowValue = const ActiveProbePlanner(
        policy: ActiveProbePolicy(minimumScore: 2),
      ).decide(hypotheses: hypotheses, candidates: candidates);
      expect(lowValue.kind, ActiveProbeDecisionKind.abstain);
    });
  });
}
