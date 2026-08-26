import 'cluster.dart';
import 'evidence.dart';
import 'remediation.dart';

enum VerificationSeverity { warning, error }

class VerificationIssue {
  final VerificationSeverity severity;
  final String code;
  final String path;
  final String message;

  const VerificationIssue({
    required this.severity,
    required this.code,
    required this.path,
    required this.message,
  });

  factory VerificationIssue.fromJson(Map<String, dynamic> json) =>
      VerificationIssue(
        severity: VerificationSeverity.values.byName(
          json['severity'] as String,
        ),
        code: json['code'] as String,
        path: json['path'] as String,
        message: json['message'] as String,
      );

  Map<String, dynamic> toJson() => {
    'severity': severity.name,
    'code': code,
    'path': path,
    'message': message,
  };
}

class PlanVerificationResult {
  final bool accepted;
  final String planDigest;
  final List<VerificationIssue> issues;
  final double evidenceCoverage;
  final int blastRadius;

  const PlanVerificationResult({
    required this.accepted,
    required this.planDigest,
    required this.issues,
    required this.evidenceCoverage,
    required this.blastRadius,
  });

  factory PlanVerificationResult.fromJson(Map<String, dynamic> json) =>
      PlanVerificationResult(
        accepted: json['accepted'] as bool,
        planDigest: json['planDigest'] as String,
        issues: (json['issues'] as List<dynamic>)
            .map(
              (item) =>
                  VerificationIssue.fromJson(item as Map<String, dynamic>),
            )
            .toList(),
        evidenceCoverage: (json['evidenceCoverage'] as num).toDouble(),
        blastRadius: (json['blastRadius'] as num).toInt(),
      );

  Map<String, dynamic> toJson() => {
    'accepted': accepted,
    'planDigest': planDigest,
    'issues': issues.map((issue) => issue.toJson()).toList(),
    'evidenceCoverage': evidenceCoverage,
    'blastRadius': blastRadius,
  };
}

class RemediationPolicy {
  final String version;
  final Set<RemediationActionType> allowedTypes;
  final Set<RemediationActionType> allowedIrreversibleTypes;
  final int maxTargets;
  final int maxConcurrency;
  final int maxTimeoutSeconds;
  final int minEvidencePerForwardAction;

  const RemediationPolicy({
    this.version = 'proofops-v1',
    this.allowedTypes = const {
      RemediationActionType.restartService,
      RemediationActionType.reloadService,
      RemediationActionType.replaceConfigAtomically,
      RemediationActionType.restoreConfigSnapshot,
      RemediationActionType.stopProcess,
      RemediationActionType.startContainer,
    },
    this.allowedIrreversibleTypes = const {
      RemediationActionType.restartService,
      RemediationActionType.reloadService,
      RemediationActionType.stopProcess,
    },
    this.maxTargets = 10,
    this.maxConcurrency = 5,
    this.maxTimeoutSeconds = 300,
    this.minEvidencePerForwardAction = 1,
  });
}

class DeterministicPlanVerifier {
  final RemediationPolicy policy;

  const DeterministicPlanVerifier({this.policy = const RemediationPolicy()});

  PlanVerificationResult verify(
    RemediationPlan plan,
    ClusterDefinition cluster,
    EvidenceGraph evidence,
  ) {
    final issues = <VerificationIssue>[];
    final actionById = <String, RemediationAction>{};
    final idempotencyKeys = <String>{};
    final referencedCompensations = <String>{};
    final affectedHosts = <String>{};
    var coveredForwardActions = 0;
    var forwardActions = 0;

    void error(String code, String path, String message) => issues.add(
      VerificationIssue(
        severity: VerificationSeverity.error,
        code: code,
        path: path,
        message: message,
      ),
    );

    void warning(String code, String path, String message) => issues.add(
      VerificationIssue(
        severity: VerificationSeverity.warning,
        code: code,
        path: path,
        message: message,
      ),
    );

    if (plan.incidentId != evidence.incidentId) {
      error('INCIDENT_MISMATCH', 'incidentId', '计划与证据图 incidentId 不一致');
    }
    if (plan.clusterId != cluster.id) {
      error('CLUSTER_MISMATCH', 'clusterId', '计划目标集群不一致');
    }
    if (plan.policyVersion != policy.version) {
      error('POLICY_VERSION', 'policyVersion', '计划策略版本与当前验证器不一致');
    }
    if (plan.title.trim().isEmpty) {
      error('EMPTY_TITLE', 'title', '计划标题不能为空');
    }
    if (plan.actions.isEmpty) {
      error('NO_ACTIONS', 'actions', '计划至少需要一个动作');
    }

    for (var index = 0; index < plan.actions.length; index++) {
      final action = plan.actions[index];
      final path = 'actions[$index]';
      if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(action.id)) {
        error('ACTION_ID', '$path.id', '动作 id 格式不合法');
      } else if (actionById.containsKey(action.id)) {
        error('DUPLICATE_ACTION', '$path.id', '动作 id 重复');
      } else {
        actionById[action.id] = action;
      }
      if (!policy.allowedTypes.contains(action.type)) {
        error('ACTION_NOT_ALLOWED', '$path.type', '动作类型不在策略允许目录');
      }
      if (action.idempotencyKey.trim().isEmpty) {
        error('IDEMPOTENCY_REQUIRED', '$path.idempotencyKey', '缺少幂等键');
      } else if (!idempotencyKeys.add(action.idempotencyKey)) {
        error('DUPLICATE_IDEMPOTENCY', '$path.idempotencyKey', '幂等键重复');
      }
      if (action.maxConcurrency < 1 ||
          action.maxConcurrency > policy.maxConcurrency ||
          action.maxConcurrency > cluster.maxParallelism) {
        error('CONCURRENCY_LIMIT', '$path.maxConcurrency', '并发数超过策略或集群上限');
      }
      if (action.timeoutSeconds < 1 ||
          action.timeoutSeconds > policy.maxTimeoutSeconds) {
        error('TIMEOUT_LIMIT', '$path.timeoutSeconds', '动作超时不在允许范围');
      }

      final knownHostIds = cluster.nodes.map((node) => node.hostId).toSet();
      final unknownExplicitHosts = action.target.hostIds
          .where((id) => !knownHostIds.contains(id))
          .toList();
      if (unknownExplicitHosts.isNotEmpty) {
        error('TARGET_OUTSIDE_CLUSTER', '$path.target', '目标包含集群外主机');
      }
      final targets = action.target.resolve(cluster);
      if (targets.isEmpty) {
        error('EMPTY_TARGET', '$path.target', '目标选择器没有匹配节点');
      }
      if (targets.length > policy.maxTargets) {
        error('BLAST_RADIUS', '$path.target', '单动作目标数超过策略上限');
      }
      affectedHosts.addAll(targets);

      _validateParameters(action, path, error);
      _validateConditions(action, path, error);
      final minimumRisk = _minimumRisk(action.type);
      if (action.risk.index < minimumRisk.index) {
        error('RISK_UNDERSTATED', '$path.risk', '动作风险等级低于类型最低要求');
      }

      if (action.mode == ActionMode.forward) {
        forwardActions++;
        if (action.evidenceIds.length >= policy.minEvidencePerForwardAction &&
            action.evidenceIds.every(evidence.containsNode)) {
          coveredForwardActions++;
        }
        if (action.evidenceIds.length < policy.minEvidencePerForwardAction) {
          error('EVIDENCE_REQUIRED', '$path.evidenceIds', '变更动作缺少证据引用');
        }
        for (final evidenceId in action.evidenceIds) {
          if (!evidence.containsNode(evidenceId)) {
            error('UNKNOWN_EVIDENCE', '$path.evidenceIds', '引用了不存在的证据');
          }
        }
        if (action.preconditions.isEmpty) {
          error('PRECONDITION_REQUIRED', '$path.preconditions', '缺少执行前置条件');
        }
        if (action.invariants.isEmpty) {
          error('INVARIANT_REQUIRED', '$path.invariants', '缺少健康不变量');
        }
        if (action.postconditions.isEmpty) {
          error('POSTCONDITION_REQUIRED', '$path.postconditions', '缺少成功判定');
        }
        if (!action.requiresApproval) {
          error('APPROVAL_REQUIRED', '$path.requiresApproval', '首期所有写动作必须审批');
        }
        if (action.reversible) {
          if (action.compensationActionId == null) {
            error(
              'COMPENSATION_REQUIRED',
              '$path.compensationActionId',
              '可逆动作缺少补偿动作',
            );
          } else {
            referencedCompensations.add(action.compensationActionId!);
          }
        } else {
          if (!policy.allowedIrreversibleTypes.contains(action.type)) {
            error(
              'IRREVERSIBLE_NOT_ALLOWED',
              '$path.reversible',
              '该类型不允许声明为不可逆',
            );
          }
          if (action.irreversibilityReason.trim().isEmpty) {
            error(
              'IRREVERSIBLE_REASON',
              '$path.irreversibilityReason',
              '不可逆动作必须说明原因',
            );
          }
        }
      } else {
        if (action.compensationActionId != null) {
          error(
            'NESTED_COMPENSATION',
            '$path.compensationActionId',
            '补偿动作不能再次引用补偿',
          );
        }
        if (action.dependsOn.isNotEmpty) {
          warning(
            'COMPENSATION_DEPENDENCY',
            '$path.dependsOn',
            '补偿动作依赖将在逆序回滚时忽略',
          );
        }
      }
    }

    for (var index = 0; index < plan.actions.length; index++) {
      final action = plan.actions[index];
      final path = 'actions[$index]';
      for (final dependency in action.dependsOn) {
        if (!actionById.containsKey(dependency)) {
          error('UNKNOWN_DEPENDENCY', '$path.dependsOn', '依赖动作不存在');
        }
        if (dependency == action.id) {
          error('SELF_DEPENDENCY', '$path.dependsOn', '动作不能依赖自身');
        }
      }
      final compensationId = action.compensationActionId;
      if (compensationId != null) {
        final compensation = actionById[compensationId];
        if (compensation == null) {
          error(
            'UNKNOWN_COMPENSATION',
            '$path.compensationActionId',
            '补偿动作不存在',
          );
        } else if (compensation.mode != ActionMode.compensation) {
          error(
            'INVALID_COMPENSATION_MODE',
            '$path.compensationActionId',
            '引用目标不是补偿动作',
          );
        }
      }
    }
    if (_hasDependencyCycle(plan.actions)) {
      error('DEPENDENCY_CYCLE', 'actions', '动作依赖图存在循环');
    }
    for (final action in plan.actions.where(
      (item) => item.mode == ActionMode.compensation,
    )) {
      if (!referencedCompensations.contains(action.id)) {
        warning(
          'ORPHAN_COMPENSATION',
          'actions.${action.id}',
          '补偿动作未被任何 forward 动作引用',
        );
      }
    }

    final coverage = forwardActions == 0
        ? 0.0
        : coveredForwardActions / forwardActions;
    return PlanVerificationResult(
      accepted: issues.every(
        (issue) => issue.severity != VerificationSeverity.error,
      ),
      planDigest: canonicalSha256(plan.toJson()),
      issues: issues,
      evidenceCoverage: coverage,
      blastRadius: affectedHosts.length,
    );
  }

  static void _validateParameters(
    RemediationAction action,
    String path,
    void Function(String, String, String) error,
  ) {
    final parameters = action.parameters;
    bool safeToken(String key) => RegExp(
      r'^[A-Za-z0-9_.@-]{1,128}$',
    ).hasMatch(parameters[key]?.toString() ?? '');
    bool absolutePath(String key) {
      final value = parameters[key]?.toString() ?? '';
      return value.startsWith('/') && !value.contains('\u0000');
    }

    switch (action.type) {
      case RemediationActionType.restartService:
      case RemediationActionType.reloadService:
        if (!safeToken('service')) {
          error('INVALID_SERVICE', '$path.parameters.service', '服务名不合法');
        }
      case RemediationActionType.replaceConfigAtomically:
        if (!absolutePath('path')) {
          error('INVALID_PATH', '$path.parameters.path', '配置路径必须是绝对路径');
        }
        final content = parameters['content']?.toString() ?? '';
        if (content.isEmpty || content.length > 256 * 1024) {
          error(
            'INVALID_CONTENT',
            '$path.parameters.content',
            '配置内容为空或超过 256 KiB',
          );
        }
        if (!RegExp(
          r'^[a-fA-F0-9]{64}$',
        ).hasMatch(parameters['expectedCurrentHash']?.toString() ?? '')) {
          error(
            'EXPECTED_HASH',
            '$path.parameters.expectedCurrentHash',
            '缺少当前配置 SHA-256',
          );
        }
        if (!safeToken('snapshotId')) {
          error(
            'INVALID_SNAPSHOT',
            '$path.parameters.snapshotId',
            '原子替换必须绑定合法快照 ID',
          );
        }
      case RemediationActionType.restoreConfigSnapshot:
        if (!absolutePath('path')) {
          error('INVALID_PATH', '$path.parameters.path', '恢复路径必须是绝对路径');
        }
        if (!safeToken('snapshotId')) {
          error('INVALID_SNAPSHOT', '$path.parameters.snapshotId', '快照 ID 不合法');
        }
      case RemediationActionType.stopProcess:
        final pid = (parameters['pid'] as num?)?.toInt() ?? 0;
        if (pid <= 1) {
          error('INVALID_PID', '$path.parameters.pid', 'PID 必须大于 1');
        }
        if ((parameters['expectedCommand']?.toString() ?? '').trim().isEmpty) {
          error(
            'PROCESS_IDENTITY',
            '$path.parameters.expectedCommand',
            '必须绑定预期进程身份',
          );
        }
      case RemediationActionType.startContainer:
        if (!safeToken('container')) {
          error('INVALID_CONTAINER', '$path.parameters.container', '容器名不合法');
        }
      case RemediationActionType.rollbackContainerImage:
        if (!safeToken('container')) {
          error('INVALID_CONTAINER', '$path.parameters.container', '容器名不合法');
        }
        if (!RegExp(
          r'^[A-Za-z0-9._:/@-]{1,256}$',
        ).hasMatch(parameters['image']?.toString() ?? '')) {
          error('INVALID_IMAGE', '$path.parameters.image', '镜像引用不合法');
        }
      case RemediationActionType.freeKnownTempSpace:
        final tempPath = parameters['path']?.toString() ?? '';
        if (!(tempPath.startsWith('/tmp/') ||
            tempPath.startsWith('/var/tmp/'))) {
          error('TEMP_SCOPE', '$path.parameters.path', '只允许清理已知临时目录');
        }
        final maxBytes = (parameters['maxBytes'] as num?)?.toInt() ?? 0;
        if (maxBytes <= 0) {
          error('TEMP_LIMIT', '$path.parameters.maxBytes', '必须设置正数清理上限');
        }
    }
  }

  static void _validateConditions(
    RemediationAction action,
    String path,
    void Function(String, String, String) error,
  ) {
    final all = [
      ...action.preconditions,
      ...action.invariants,
      ...action.postconditions,
    ];
    final ids = <String>{};
    for (var index = 0; index < all.length; index++) {
      final condition = all[index];
      final conditionPath = '$path.conditions[$index]';
      if (!ids.add(condition.id)) {
        error('DUPLICATE_CONDITION', '$conditionPath.id', '条件 ID 重复');
      }
      switch (condition.kind) {
        case ConditionKind.serviceState:
          if (!RegExp(
            r'^[A-Za-z0-9_.@-]{1,128}$',
          ).hasMatch(condition.parameters['service']?.toString() ?? '')) {
            error('CONDITION_SERVICE', conditionPath, '服务状态条件缺少合法服务名');
          }
        case ConditionKind.fileHash:
          final pathValue = condition.parameters['path']?.toString() ?? '';
          if (!pathValue.startsWith('/') || pathValue.contains('\u0000')) {
            error('CONDITION_PATH', conditionPath, '文件哈希条件路径不合法');
          }
        case ConditionKind.portListening:
          final port = (condition.parameters['port'] as num?)?.toInt() ?? 0;
          if (port < 1 || port > 65535) {
            error('CONDITION_PORT', conditionPath, '端口条件超出范围');
          }
        case ConditionKind.metricThreshold:
          if ((condition.parameters['metric']?.toString() ?? '').isEmpty ||
              condition.expected is! num) {
            error('CONDITION_METRIC', conditionPath, '指标条件缺少名称或数值阈值');
          }
        case ConditionKind.containerImage:
          if (!RegExp(
            r'^[A-Za-z0-9_.@-]{1,128}$',
          ).hasMatch(condition.parameters['container']?.toString() ?? '')) {
            error('CONDITION_CONTAINER', conditionPath, '容器镜像条件缺少合法容器名');
          }
      }
      if (condition.expected == null) {
        error('CONDITION_EXPECTED', '$conditionPath.expected', '条件缺少期望值');
      }
    }
  }

  static ActionRisk _minimumRisk(RemediationActionType type) => switch (type) {
    RemediationActionType.reloadService => ActionRisk.low,
    RemediationActionType.restartService ||
    RemediationActionType.startContainer ||
    RemediationActionType.freeKnownTempSpace => ActionRisk.medium,
    RemediationActionType.replaceConfigAtomically ||
    RemediationActionType.restoreConfigSnapshot ||
    RemediationActionType.stopProcess ||
    RemediationActionType.rollbackContainerImage => ActionRisk.high,
  };

  static bool _hasDependencyCycle(List<RemediationAction> actions) {
    final dependencies = {
      for (final action in actions) action.id: action.dependsOn,
    };
    final visiting = <String>{};
    final visited = <String>{};

    bool visit(String id) {
      if (visiting.contains(id)) return true;
      if (!visited.add(id)) return false;
      visiting.add(id);
      for (final dependency in dependencies[id] ?? const <String>[]) {
        if (dependencies.containsKey(dependency) && visit(dependency)) {
          return true;
        }
      }
      visiting.remove(id);
      return false;
    }

    return dependencies.keys.any(visit);
  }
}

class IndependentReviewResult {
  final bool approved;
  final String reviewer;
  final List<String> findings;

  const IndependentReviewResult({
    required this.approved,
    required this.reviewer,
    this.findings = const [],
  });

  factory IndependentReviewResult.fromJson(Map<String, dynamic> json) =>
      IndependentReviewResult(
        approved: json['approved'] as bool,
        reviewer: json['reviewer'] as String,
        findings: (json['findings'] as List<dynamic>? ?? const [])
            .map((item) => item.toString())
            .toList(),
      );

  Map<String, dynamic> toJson() => {
    'approved': approved,
    'reviewer': reviewer,
    'findings': findings,
  };
}

abstract interface class IndependentPlanReviewer {
  Future<IndependentReviewResult> review(
    RemediationPlan plan,
    ClusterDefinition cluster,
    EvidenceGraph evidence,
  );
}

class FinalPlanReview {
  final PlanVerificationResult deterministic;
  final IndependentReviewResult? independent;

  const FinalPlanReview({required this.deterministic, this.independent});

  bool get accepted =>
      deterministic.accepted && (independent?.approved ?? false);
}

class PlanReviewCoordinator {
  final DeterministicPlanVerifier verifier;
  final IndependentPlanReviewer reviewer;

  const PlanReviewCoordinator({
    required this.reviewer,
    this.verifier = const DeterministicPlanVerifier(),
  });

  Future<FinalPlanReview> review(
    RemediationPlan plan,
    ClusterDefinition cluster,
    EvidenceGraph evidence,
  ) async {
    final deterministic = verifier.verify(plan, cluster, evidence);
    if (!deterministic.accepted) {
      return FinalPlanReview(deterministic: deterministic);
    }
    try {
      final independent = await reviewer.review(plan, cluster, evidence);
      return FinalPlanReview(
        deterministic: deterministic,
        independent: independent,
      );
    } catch (error) {
      return FinalPlanReview(
        deterministic: deterministic,
        independent: IndependentReviewResult(
          approved: false,
          reviewer: 'unavailable',
          findings: ['独立复核失败: $error'],
        ),
      );
    }
  }
}
