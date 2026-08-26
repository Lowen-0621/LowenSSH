import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/cluster.dart';
import 'package:lowenssh/core/evidence.dart';
import 'package:lowenssh/core/glm.dart';
import 'package:lowenssh/core/llm_plan_reviewer.dart';
import 'package:lowenssh/core/remediation.dart';

RemediationPlan _plan() => RemediationPlan(
  id: 'p1',
  incidentId: 'i1',
  clusterId: 'c1',
  title: 'replace config',
  createdAt: DateTime.utc(2026),
  actions: const [
    RemediationAction(
      id: 'a1',
      type: RemediationActionType.replaceConfigAtomically,
      target: TargetSelector(hostIds: ['h1']),
      parameters: {
        'path': '/etc/app.conf',
        'content': 'super-secret-config',
        'expectedCurrentHash':
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      },
      idempotencyKey: 'i1:a1',
    ),
  ],
);

EvidenceGraph _graph() => EvidenceGraph(incidentId: 'i1')
  ..addNode(
    EvidenceNode(
      id: 'e1',
      incidentId: 'i1',
      kind: EvidenceKind.probe,
      label: 'config',
      hostId: 'h1',
      observedAt: DateTime.utc(2026),
      source: 'test',
      contentHash: canonicalSha256('evidence'),
      data: const {'apiKey': 'must-not-leak', 'status': 'bad'},
      excerpt: 'raw-secret-log',
    ),
  );

const _cluster = ClusterDefinition(
  id: 'c1',
  name: 'c1',
  nodes: [ClusterNode(hostId: 'h1', role: 'web')],
);

void main() {
  group('LLM 独立复核脱敏', () {
    test('配置正文、API Key 和证据原文不进入提示词', () async {
      late List<ChatMessage> captured;
      final reviewer = LlmPlanReviewer(
        complete: (messages) async {
          captured = messages;
          return '{"approved":true,"findings":[]}';
        },
      );
      final result = await reviewer.review(_plan(), _cluster, _graph());
      final prompt = captured.last.content!;

      expect(result.approved, true);
      expect(prompt, isNot(contains('super-secret-config')));
      expect(prompt, isNot(contains('must-not-leak')));
      expect(prompt, isNot(contains('raw-secret-log')));
      expect(prompt, contains('redacted'));
      expect(prompt, contains('sha256'));
    });

    test('支持 JSON fenced response', () async {
      final reviewer = LlmPlanReviewer(
        complete: (_) async =>
            '```json\n{"approved":false,"findings":["补偿语义不足"]}\n```',
      );
      final result = await reviewer.review(_plan(), _cluster, _graph());
      expect(result.approved, false);
      expect(result.findings.single, '补偿语义不足');
    });

    test('非结构化响应拒绝而不是猜测', () async {
      final reviewer = LlmPlanReviewer(complete: (_) async => 'looks good');
      await expectLater(
        reviewer.review(_plan(), _cluster, _graph()),
        throwsFormatException,
      );
    });
  });
}
