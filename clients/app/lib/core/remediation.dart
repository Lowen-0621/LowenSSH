import 'cluster.dart';

enum RemediationActionType {
  restartService,
  reloadService,
  replaceConfigAtomically,
  restoreConfigSnapshot,
  stopProcess,
  startContainer,
  rollbackContainerImage,
  freeKnownTempSpace,
}

extension RemediationActionTypeWire on RemediationActionType {
  String get wireName => switch (this) {
    RemediationActionType.restartService => 'restart_service',
    RemediationActionType.reloadService => 'reload_service',
    RemediationActionType.replaceConfigAtomically =>
      'replace_config_atomically',
    RemediationActionType.restoreConfigSnapshot => 'restore_config_snapshot',
    RemediationActionType.stopProcess => 'stop_process',
    RemediationActionType.startContainer => 'start_container',
    RemediationActionType.rollbackContainerImage => 'rollback_container_image',
    RemediationActionType.freeKnownTempSpace => 'free_known_temp_space',
  };

  static RemediationActionType parse(String value) =>
      RemediationActionType.values.firstWhere(
        (type) => type.wireName == value,
        orElse: () => throw ArgumentError.value(value, 'type', '未知动作类型'),
      );
}

enum ActionRisk { low, medium, high, critical }

enum ActionMode { forward, compensation }

enum ConditionKind {
  serviceState,
  fileHash,
  portListening,
  metricThreshold,
  containerImage,
}

class TargetSelector {
  final List<String> hostIds;
  final Set<String> roles;
  final Map<String, String> labels;

  const TargetSelector({
    this.hostIds = const [],
    this.roles = const {},
    this.labels = const {},
  });

  factory TargetSelector.fromJson(Map<String, dynamic> json) => TargetSelector(
    hostIds: (json['hostIds'] as List<dynamic>? ?? const [])
        .map((value) => value.toString())
        .toList(),
    roles: (json['roles'] as List<dynamic>? ?? const [])
        .map((value) => value.toString())
        .toSet(),
    labels: (json['labels'] as Map<String, dynamic>? ?? const {}).map(
      (key, value) => MapEntry(key, value.toString()),
    ),
  );

  Map<String, dynamic> toJson() => {
    if (hostIds.isNotEmpty) 'hostIds': hostIds,
    if (roles.isNotEmpty) 'roles': roles.toList()..sort(),
    if (labels.isNotEmpty) 'labels': labels,
  };

  List<String> resolve(ClusterDefinition cluster) {
    final explicit = hostIds.toSet();
    return cluster.nodes
        .where((node) {
          if (explicit.isNotEmpty && !explicit.contains(node.hostId)) {
            return false;
          }
          if (roles.isNotEmpty && !roles.contains(node.role)) return false;
          return labels.entries.every(
            (entry) => node.labels[entry.key] == entry.value,
          );
        })
        .map((node) => node.hostId)
        .toList(growable: false);
  }
}

class TypedCondition {
  final String id;
  final ConditionKind kind;
  final Map<String, Object?> parameters;
  final Object? expected;

  const TypedCondition({
    required this.id,
    required this.kind,
    this.parameters = const {},
    this.expected,
  });

  factory TypedCondition.fromJson(Map<String, dynamic> json) => TypedCondition(
    id: json['id'] as String,
    kind: ConditionKind.values.byName(json['kind'] as String),
    parameters: (json['parameters'] as Map<String, dynamic>? ?? const {})
        .cast<String, Object?>(),
    expected: json['expected'],
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    if (parameters.isNotEmpty) 'parameters': parameters,
    if (expected != null) 'expected': expected,
  };
}

class RemediationAction {
  final String id;
  final RemediationActionType type;
  final ActionMode mode;
  final TargetSelector target;
  final Map<String, Object?> parameters;
  final List<String> evidenceIds;
  final List<String> dependsOn;
  final List<TypedCondition> preconditions;
  final List<TypedCondition> invariants;
  final List<TypedCondition> postconditions;
  final String? compensationActionId;
  final bool reversible;
  final String irreversibilityReason;
  final ActionRisk risk;
  final bool requiresApproval;
  final int maxConcurrency;
  final int timeoutSeconds;
  final String idempotencyKey;

  const RemediationAction({
    required this.id,
    required this.type,
    this.mode = ActionMode.forward,
    required this.target,
    this.parameters = const {},
    this.evidenceIds = const [],
    this.dependsOn = const [],
    this.preconditions = const [],
    this.invariants = const [],
    this.postconditions = const [],
    this.compensationActionId,
    this.reversible = true,
    this.irreversibilityReason = '',
    this.risk = ActionRisk.medium,
    this.requiresApproval = true,
    this.maxConcurrency = 1,
    this.timeoutSeconds = 60,
    required this.idempotencyKey,
  });

  factory RemediationAction.fromJson(Map<String, dynamic> json) =>
      RemediationAction(
        id: json['id'] as String,
        type: RemediationActionTypeWire.parse(json['type'] as String),
        mode: ActionMode.values.byName(
          json['mode'] as String? ?? ActionMode.forward.name,
        ),
        target: TargetSelector.fromJson(json['target'] as Map<String, dynamic>),
        parameters: (json['parameters'] as Map<String, dynamic>? ?? const {})
            .cast<String, Object?>(),
        evidenceIds: (json['evidenceIds'] as List<dynamic>? ?? const [])
            .map((value) => value.toString())
            .toList(),
        dependsOn: (json['dependsOn'] as List<dynamic>? ?? const [])
            .map((value) => value.toString())
            .toList(),
        preconditions: _conditions(json['preconditions']),
        invariants: _conditions(json['invariants']),
        postconditions: _conditions(json['postconditions']),
        compensationActionId: json['compensationActionId'] as String?,
        reversible: json['reversible'] as bool? ?? true,
        irreversibilityReason: json['irreversibilityReason'] as String? ?? '',
        risk: ActionRisk.values.byName(
          json['risk'] as String? ?? ActionRisk.medium.name,
        ),
        requiresApproval: json['requiresApproval'] as bool? ?? true,
        maxConcurrency: (json['maxConcurrency'] as num?)?.toInt() ?? 1,
        timeoutSeconds: (json['timeoutSeconds'] as num?)?.toInt() ?? 60,
        idempotencyKey: json['idempotencyKey'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.wireName,
    'mode': mode.name,
    'target': target.toJson(),
    if (parameters.isNotEmpty) 'parameters': parameters,
    if (evidenceIds.isNotEmpty) 'evidenceIds': evidenceIds,
    if (dependsOn.isNotEmpty) 'dependsOn': dependsOn,
    if (preconditions.isNotEmpty)
      'preconditions': preconditions.map((item) => item.toJson()).toList(),
    if (invariants.isNotEmpty)
      'invariants': invariants.map((item) => item.toJson()).toList(),
    if (postconditions.isNotEmpty)
      'postconditions': postconditions.map((item) => item.toJson()).toList(),
    if (compensationActionId != null)
      'compensationActionId': compensationActionId,
    'reversible': reversible,
    if (irreversibilityReason.isNotEmpty)
      'irreversibilityReason': irreversibilityReason,
    'risk': risk.name,
    'requiresApproval': requiresApproval,
    'maxConcurrency': maxConcurrency,
    'timeoutSeconds': timeoutSeconds,
    'idempotencyKey': idempotencyKey,
  };

  static List<TypedCondition> _conditions(Object? value) =>
      (value as List<dynamic>? ?? const [])
          .map((item) => TypedCondition.fromJson(item as Map<String, dynamic>))
          .toList();
}

class RemediationPlan {
  final String id;
  final String incidentId;
  final String clusterId;
  final String title;
  final DateTime createdAt;
  final String policyVersion;
  final List<RemediationAction> actions;

  const RemediationPlan({
    required this.id,
    required this.incidentId,
    required this.clusterId,
    required this.title,
    required this.createdAt,
    this.policyVersion = 'proofops-v1',
    required this.actions,
  });

  factory RemediationPlan.fromJson(Map<String, dynamic> json) =>
      RemediationPlan(
        id: json['id'] as String,
        incidentId: json['incidentId'] as String,
        clusterId: json['clusterId'] as String,
        title: json['title'] as String,
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
        policyVersion: json['policyVersion'] as String? ?? 'proofops-v1',
        actions: (json['actions'] as List<dynamic>)
            .map(
              (item) =>
                  RemediationAction.fromJson(item as Map<String, dynamic>),
            )
            .toList(),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'incidentId': incidentId,
    'clusterId': clusterId,
    'title': title,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'policyVersion': policyVersion,
    'actions': actions.map((action) => action.toJson()).toList(),
  };
}
