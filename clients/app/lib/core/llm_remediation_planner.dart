import 'dart:convert';

import 'cluster.dart';
import 'evidence.dart';
import 'glm.dart';
import 'investigation.dart';
import 'llm_plan_reviewer.dart';
import 'remediation.dart';

class LlmRemediationPlanner {
  final TextCompletion complete;

  const LlmRemediationPlanner({required this.complete});

  Future<RemediationPlan> generate({
    required String planId,
    required InvestigationSession investigation,
    required ClusterDefinition cluster,
    DateTime? createdAt,
  }) async {
    if (investigation.status != InvestigationStatus.sufficientEvidence) {
      throw StateError('证据尚未达到生成修复计划的阈值');
    }
    final payload = {
      'incidentId': investigation.incidentId,
      'cluster': cluster.toJson(),
      'hypotheses': investigation.hypotheses
          .map((item) => item.toJson())
          .toList(),
      'evidence': investigation.graph.nodes
          .where((node) => node.kind == EvidenceKind.probe)
          .map(
            (node) => {
              'id': node.id,
              'hostId': node.hostId,
              'label': node.label,
              'data': node.data,
              'excerpt': _redactSecrets(node.excerpt),
              'contentHash': node.contentHash,
            },
          )
          .toList(),
      'allowedActionTypes': const [
        'restart_service',
        'reload_service',
        'replace_config_atomically',
        'restore_config_snapshot',
        'stop_process',
        'start_container',
      ],
    };
    final response = await complete([
      ChatMessage.system(_plannerPrompt),
      ChatMessage.user(jsonEncode(payload)),
    ]);
    final generated = _decode(response);
    final actionsJson = (generated['actions'] as List<dynamic>? ?? const [])
        .map((item) => (item as Map).cast<String, dynamic>())
        .toList();
    if (actionsJson.isEmpty) throw const FormatException('模型未生成修复动作');
    final actionIds = <String>{};
    for (final action in actionsJson) {
      final id = action['id'] as String? ?? '';
      if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(id) ||
          !actionIds.add(id)) {
        throw FormatException('动作 ID 缺失、重复或格式不合法: $id');
      }
      action['requiresApproval'] = true;
      action['idempotencyKey'] = '${investigation.incidentId}:$id';
    }
    return RemediationPlan.fromJson({
      'id': planId,
      'incidentId': investigation.incidentId,
      'clusterId': cluster.id,
      'title': generated['title'] as String? ?? 'ProofOps 修复计划',
      'createdAt': (createdAt ?? DateTime.now()).toUtc().toIso8601String(),
      'policyVersion': 'proofops-v1',
      'actions': actionsJson,
    });
  }

  static Map<String, dynamic> _decode(String response) {
    var text = response.trim();
    final fence = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$');
    final match = fence.firstMatch(text);
    if (match != null) text = match.group(1)!.trim();
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('修复计划响应不是 JSON Object');
    }
    return decoded;
  }

  static String _redactSecrets(String text) => text.replaceAll(
    RegExp(
      r'(password|passwd|token|api[_-]?key|secret)\s*[:=]\s*[^\s,;]+',
      caseSensitive: false,
    ),
    r'$1=<redacted>',
  );
}

const String _plannerPrompt = '''你是 ProofOps 的类型化修复计划生成器，不是执行器。
只能从 allowedActionTypes 中选择动作，不得输出原始 Shell 命令。
每个 forward 动作必须引用真实 evidenceIds，包含 target、parameters、preconditions、invariants、postconditions、risk、maxConcurrency、timeoutSeconds。
可逆动作必须引用 mode=compensation 的补偿动作；不可逆动作必须 reversible=false 并说明 irreversibilityReason。
服务名、容器名只允许字母数字和 _ . @ -；路径必须是绝对路径。
证据不足时不要猜测，返回空 actions。
只返回严格 JSON：{"title":"...","actions":[...]}。''';
