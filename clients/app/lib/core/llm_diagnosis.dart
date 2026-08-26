import 'dart:convert';

import 'active_diagnosis.dart';
import 'evidence.dart';
import 'glm.dart';
import 'investigation.dart';
import 'llm_plan_reviewer.dart';

class LlmEvidenceAssessor {
  final TextCompletion complete;

  const LlmEvidenceAssessor({required this.complete});

  Future<List<HypothesisAssessment>> assess(
    InvestigationSession session,
  ) async {
    if (session.status != InvestigationStatus.awaitingAssessment) {
      throw StateError('调查当前没有待评估证据');
    }
    final linkedEvidence = session.graph.edges
        .where(
          (edge) =>
              edge.relation == EvidenceRelation.supports ||
              edge.relation == EvidenceRelation.contradicts,
        )
        .map((edge) => edge.fromId)
        .toSet();
    final evidence = session.graph.nodes
        .where(
          (node) =>
              node.kind == EvidenceKind.probe &&
              !linkedEvidence.contains(node.id),
        )
        .toList();
    if (evidence.isEmpty) throw StateError('没有未评估的 Probe 证据');

    final payload = {
      'hypotheses': session.hypotheses
          .map(
            (item) => {
              'id': item.id,
              'title': item.title,
              'description': item.description,
              'currentConfidence': item.confidence,
            },
          )
          .toList(),
      'evidence': evidence
          .map(
            (node) => {
              'id': node.id,
              'hostId': node.hostId,
              'label': node.label,
              'data': node.data,
              'excerpt': _redactSecrets(node.excerpt),
              'truncated': node.truncated,
            },
          )
          .toList(),
    };
    final response = await complete([
      ChatMessage.system(_assessmentPrompt),
      ChatMessage.user(jsonEncode(payload)),
    ]);
    final decoded = _decode(response);
    final hypothesisIds = session.hypotheses.map((item) => item.id).toSet();
    final evidenceIds = evidence.map((item) => item.id).toSet();
    final assessments = <HypothesisAssessment>[];
    for (final item in decoded) {
      final hypothesisId = item['hypothesisId'] as String? ?? '';
      final evidenceId = item['evidenceId'] as String? ?? '';
      if (!hypothesisIds.contains(hypothesisId)) {
        throw FormatException('模型引用未知 hypothesisId: $hypothesisId');
      }
      if (!evidenceIds.contains(evidenceId)) {
        throw FormatException('模型引用未知 evidenceId: $evidenceId');
      }
      final impact = (item['impact'] as num?)?.toDouble();
      final reliability = (item['reliability'] as num?)?.toDouble();
      if (impact == null || impact < -1 || impact > 1) {
        throw const FormatException('impact 必须在 -1..1');
      }
      if (reliability == null || reliability < 0 || reliability > 1) {
        throw const FormatException('reliability 必须在 0..1');
      }
      assessments.add(
        HypothesisAssessment(
          hypothesisId: hypothesisId,
          evidenceId: evidenceId,
          impact: impact,
          reliability: reliability,
          reason: item['reason'] as String? ?? '',
        ),
      );
    }
    if (assessments.isEmpty) {
      throw const FormatException('模型没有返回任何证据评估');
    }
    return assessments;
  }

  static List<Map<String, dynamic>> _decode(String response) {
    var text = response.trim();
    final fence = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$');
    final match = fence.firstMatch(text);
    if (match != null) text = match.group(1)!.trim();
    final json = jsonDecode(text);
    final list = json is Map<String, dynamic> ? json['assessments'] : json;
    if (list is! List) throw const FormatException('评估响应不是 JSON 数组');
    return list.map((item) => (item as Map).cast<String, dynamic>()).toList();
  }

  static String _redactSecrets(String text) => text.replaceAll(
    RegExp(
      r'(password|passwd|token|api[_-]?key|secret)\s*[:=]\s*[^\s,;]+',
      caseSensitive: false,
    ),
    r'$1=<redacted>',
  );
}

const String _assessmentPrompt = '''你是 ProofOps 的证据评估器，不是执行器。
只能根据输入中的现有 evidenceId 评估现有 hypothesisId，不得创建新 ID，不得提出或执行命令。

对每一条有区分力的“证据—假设”关系输出：
- impact：-1 到 1；正数支持，负数反驳，0 表示无关；
- reliability：0 到 1，表示证据可靠性；
- reason：简短说明，不得补造未观察事实。

只返回严格 JSON：{"assessments":[{"hypothesisId":"...","evidenceId":"...","impact":0.0,"reliability":0.0,"reason":"..."}]}。''';
