/// ProofOps 集群领域模型。集群只引用 Host.id，不复制地址或凭据。
library;

class ClusterNode {
  final String hostId;
  final String role;
  final Map<String, String> labels;
  final List<String> services;

  const ClusterNode({
    required this.hostId,
    this.role = 'worker',
    this.labels = const {},
    this.services = const [],
  });

  factory ClusterNode.fromJson(Map<String, dynamic> json) => ClusterNode(
    hostId: json['hostId'] as String,
    role: json['role'] as String? ?? 'worker',
    labels: (json['labels'] as Map<String, dynamic>? ?? const {}).map(
      (key, value) => MapEntry(key, value.toString()),
    ),
    services: (json['services'] as List<dynamic>? ?? const [])
        .map((value) => value.toString())
        .toList(),
  );

  Map<String, dynamic> toJson() => {
    'hostId': hostId,
    'role': role,
    if (labels.isNotEmpty) 'labels': labels,
    if (services.isNotEmpty) 'services': services,
  };
}

class ServiceDependency {
  final String fromService;
  final String toService;
  final String relation;

  const ServiceDependency({
    required this.fromService,
    required this.toService,
    this.relation = 'depends_on',
  });

  factory ServiceDependency.fromJson(Map<String, dynamic> json) =>
      ServiceDependency(
        fromService: json['fromService'] as String,
        toService: json['toService'] as String,
        relation: json['relation'] as String? ?? 'depends_on',
      );

  Map<String, dynamic> toJson() => {
    'fromService': fromService,
    'toService': toService,
    'relation': relation,
  };
}

class ClusterDefinition {
  final String id;
  final String name;
  final String environment;
  final List<ClusterNode> nodes;
  final List<ServiceDependency> dependencies;
  final int maxParallelism;
  final int canaryCount;

  const ClusterDefinition({
    required this.id,
    required this.name,
    this.environment = 'lab',
    this.nodes = const [],
    this.dependencies = const [],
    this.maxParallelism = 3,
    this.canaryCount = 1,
  });

  factory ClusterDefinition.fromJson(Map<String, dynamic> json) =>
      ClusterDefinition(
        id: json['id'] as String,
        name: json['name'] as String,
        environment: json['environment'] as String? ?? 'lab',
        nodes: (json['nodes'] as List<dynamic>? ?? const [])
            .map((value) => ClusterNode.fromJson(value as Map<String, dynamic>))
            .toList(),
        dependencies: (json['dependencies'] as List<dynamic>? ?? const [])
            .map(
              (value) =>
                  ServiceDependency.fromJson(value as Map<String, dynamic>),
            )
            .toList(),
        maxParallelism: ((json['maxParallelism'] as num?)?.toInt() ?? 3).clamp(
          1,
          10,
        ),
        canaryCount: ((json['canaryCount'] as num?)?.toInt() ?? 1).clamp(1, 10),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'environment': environment,
    'nodes': nodes.map((node) => node.toJson()).toList(),
    if (dependencies.isNotEmpty)
      'dependencies': dependencies.map((edge) => edge.toJson()).toList(),
    'maxParallelism': maxParallelism,
    'canaryCount': canaryCount,
  };

  List<String> selectHostIds({
    Set<String> roles = const {},
    Map<String, String> labels = const {},
  }) => nodes
      .where((node) {
        if (roles.isNotEmpty && !roles.contains(node.role)) return false;
        return labels.entries.every(
          (entry) => node.labels[entry.key] == entry.value,
        );
      })
      .map((node) => node.hostId)
      .toList(growable: false);

  ClusterDefinition copyWith({
    String? name,
    String? environment,
    List<ClusterNode>? nodes,
    List<ServiceDependency>? dependencies,
    int? maxParallelism,
    int? canaryCount,
  }) => ClusterDefinition(
    id: id,
    name: name ?? this.name,
    environment: environment ?? this.environment,
    nodes: nodes ?? this.nodes,
    dependencies: dependencies ?? this.dependencies,
    maxParallelism: maxParallelism ?? this.maxParallelism,
    canaryCount: canaryCount ?? this.canaryCount,
  );
}

class ClusterValidationResult {
  final List<String> errors;

  const ClusterValidationResult(this.errors);

  bool get isValid => errors.isEmpty;
}

ClusterValidationResult validateCluster(
  ClusterDefinition cluster,
  Set<String> knownHostIds,
) {
  final errors = <String>[];
  if (cluster.name.trim().isEmpty) errors.add('集群名称不能为空');
  if (cluster.nodes.isEmpty) errors.add('集群至少需要一个节点');

  final seen = <String>{};
  for (final node in cluster.nodes) {
    if (!knownHostIds.contains(node.hostId)) {
      errors.add('节点引用了不存在的主机: ${node.hostId}');
    }
    if (!seen.add(node.hostId)) errors.add('集群节点重复: ${node.hostId}');
    if (node.role.trim().isEmpty) errors.add('节点角色不能为空: ${node.hostId}');
  }

  if (cluster.maxParallelism < 1 || cluster.maxParallelism > 10) {
    errors.add('maxParallelism 必须在 1..10 之间');
  }
  if (cluster.canaryCount < 1 || cluster.canaryCount > cluster.nodes.length) {
    errors.add('canaryCount 必须在 1..节点数 之间');
  }
  return ClusterValidationResult(errors);
}
