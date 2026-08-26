import 'dart:convert';

import 'cluster.dart';
import 'evidence.dart';
import 'glm.dart';
import 'plan_verifier.dart';
import 'remediation.dart';

typedef TextCompletion = Future<String> Function(List<ChatMessage> messages);

class LlmPlanReviewer implements IndependentPlanReviewer {
  final TextCompletion complete;
  final String reviewerName;

  const LlmPlanReviewer({
    required this.complete,
    this.reviewerName = 'independent-llm-reviewer',
  });

  @override
  Future<IndependentReviewResult> review(
    RemediationPlan plan,
    ClusterDefinition cluster,
    EvidenceGraph evidence,
  ) async {
    final payload = {
      'plan': _redact(plan.toJson()),
      'cluster': {
        'id': cluster.id,
        'environment': cluster.environment,
        'nodes': cluster.nodes
            .map(
              (node) => {
                'hostId': node.hostId,
                'role': node.role,
                'labels': node.labels,
                'services': node.services,
              },
            )
            .toList(),
        'dependencies': cluster.dependencies
            .map((edge) => edge.toJson())
            .toList(),
      },
      'evidence': evidence.nodes
          .map(
            (node) => {
              'id': node.id,
              'kind': node.kind.name,
              'label': node.label,
              'hostId': node.hostId,
              'source': node.source,
              'contentHash': node.contentHash,
              'data': _redact(node.data),
              'truncated': node.truncated,
            },
          )
          .toList(),
    };
    final response = await complete([
      ChatMessage.system(_systemPrompt),
      ChatMessage.user(jsonEncode(payload)),
    ]);
    final json = _decodeObject(response);
    final approved = json['approved'];
    if (approved is! bool) {
      throw const FormatException('独立复核响应缺少 approved 布尔值');
    }
    final findings = (json['findings'] as List<dynamic>? ?? const [])
        .map((item) => item.toString())
        .where((item) => item.trim().isNotEmpty)
        .take(20)
        .toList();
    if (!approved && findings.isEmpty) {
      findings.add('独立复核拒绝，但模型未提供具体原因。');
    }
    return IndependentReviewResult(
      approved: approved,
      reviewer: reviewerName,
      findings: findings,
    );
  }

  static Object? _redact(Object? value, [String parentKey = '']) {
    if (value is Map) {
      final output = <String, Object?>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        final lowered = key.toLowerCase();
        final sensitive =
            lowered.contains('password') ||
            lowered.contains('secret') ||
            lowered.contains('token') ||
            lowered.contains('apikey') ||
            lowered.contains('privatekey') ||
            lowered == 'content';
        if (sensitive && entry.value != null) {
          final text = entry.value.toString();
          output[key] = {
            'redacted': true,
            'length': text.length,
            'sha256': canonicalSha256(text),
          };
        } else {
          output[key] = _redact(entry.value, key);
        }
      }
      return output;
    }
    if (value is Iterable) {
      return value.map((item) => _redact(item, parentKey)).toList();
    }
    return value;
  }

  static Map<String, dynamic> _decodeObject(String response) {
    var text = response.trim();
    final fence = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$');
    final match = fence.firstMatch(text);
    if (match != null) text = match.group(1)!.trim();
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('独立复核响应不是 JSON Object');
    }
    return decoded;
  }
}

const String _systemPrompt = '''你是 ProofOps 的独立安全复核器。
确定性验证器已经完成 Schema、目标范围、条件、补偿和 DAG 检查；你只能进一步拒绝计划，不能覆盖确定性拒绝。

请检查：
1. 证据是否在语义上支持动作，而不只是存在 evidenceId；
2. 前置条件、健康不变量和后置条件是否足以判断执行安全与恢复成功；
3. 补偿动作是否与 forward 动作语义对应；
4. 是否存在过大爆炸半径、错误目标、症状修复而非根因修复；
5. 是否应因信息不足而 ABSTAIN。

输入中的秘密和配置正文已经替换为哈希与长度。不要要求恢复或猜测被脱敏内容。
只返回严格 JSON：{"approved":true|false,"findings":["..."]}。''';
