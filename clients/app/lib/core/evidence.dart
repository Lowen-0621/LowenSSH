import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'probes.dart';

enum EvidenceKind {
  host,
  service,
  metric,
  logEvent,
  configSnapshot,
  hypothesis,
  probe,
  action,
  healthCheck,
}

enum EvidenceRelation {
  dependsOn,
  observedOn,
  supports,
  contradicts,
  affects,
  causedBy,
  validatedBy,
  compensates,
}

class EvidenceNode {
  final String id;
  final String incidentId;
  final EvidenceKind kind;
  final String label;
  final String? hostId;
  final DateTime observedAt;
  final String source;
  final String contentHash;
  final Map<String, Object?> data;
  final String excerpt;
  final bool truncated;

  const EvidenceNode({
    required this.id,
    required this.incidentId,
    required this.kind,
    required this.label,
    this.hostId,
    required this.observedAt,
    required this.source,
    required this.contentHash,
    this.data = const {},
    this.excerpt = '',
    this.truncated = false,
  });

  factory EvidenceNode.fromProbe(
    String incidentId,
    ProbeObservation observation,
  ) {
    final payload = {
      'hostId': observation.hostId,
      'kind': observation.kind.name,
      'status': observation.status.name,
      'data': observation.data,
      'raw': observation.raw,
      'error': observation.error,
      'truncated': observation.truncated,
    };
    final contentHash = canonicalSha256(payload);
    final identity = canonicalSha256({
      'incidentId': incidentId,
      'hostId': observation.hostId,
      'kind': observation.kind.name,
      'observedAt': observation.startedAt.toUtc().toIso8601String(),
      'contentHash': contentHash,
    });
    final excerpt = observation.raw.length <= 4096
        ? observation.raw
        : observation.raw.substring(0, 4096);
    return EvidenceNode(
      id: 'ev-${identity.substring(0, 24)}',
      incidentId: incidentId,
      kind: EvidenceKind.probe,
      label: probeCatalog[observation.kind]?.label ?? observation.kind.name,
      hostId: observation.hostId,
      observedAt: observation.startedAt.toUtc(),
      source: 'probe:${observation.kind.name}',
      contentHash: contentHash,
      data: {
        ...observation.data,
        'status': observation.status.name,
        'durationMs': observation.duration.inMilliseconds,
        if (observation.error != null) 'error': observation.error,
      },
      excerpt: excerpt,
      truncated: observation.truncated || observation.raw.length > 4096,
    );
  }

  factory EvidenceNode.fromJson(Map<String, dynamic> json) => EvidenceNode(
    id: json['id'] as String,
    incidentId: json['incidentId'] as String,
    kind: EvidenceKind.values.byName(json['kind'] as String),
    label: json['label'] as String,
    hostId: json['hostId'] as String?,
    observedAt: DateTime.parse(json['observedAt'] as String).toUtc(),
    source: json['source'] as String,
    contentHash: json['contentHash'] as String,
    data: (json['data'] as Map<String, dynamic>? ?? const {})
        .cast<String, Object?>(),
    excerpt: json['excerpt'] as String? ?? '',
    truncated: json['truncated'] as bool? ?? false,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'incidentId': incidentId,
    'kind': kind.name,
    'label': label,
    if (hostId != null) 'hostId': hostId,
    'observedAt': observedAt.toUtc().toIso8601String(),
    'source': source,
    'contentHash': contentHash,
    'data': data,
    if (excerpt.isNotEmpty) 'excerpt': excerpt,
    'truncated': truncated,
  };
}

class EvidenceEdge {
  final String fromId;
  final String toId;
  final EvidenceRelation relation;
  final double weight;
  final String reason;

  const EvidenceEdge({
    required this.fromId,
    required this.toId,
    required this.relation,
    this.weight = 1,
    this.reason = '',
  });

  factory EvidenceEdge.fromJson(Map<String, dynamic> json) => EvidenceEdge(
    fromId: json['fromId'] as String,
    toId: json['toId'] as String,
    relation: EvidenceRelation.values.byName(json['relation'] as String),
    weight: (json['weight'] as num?)?.toDouble() ?? 1,
    reason: json['reason'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'fromId': fromId,
    'toId': toId,
    'relation': relation.name,
    'weight': weight,
    if (reason.isNotEmpty) 'reason': reason,
  };
}

class EvidenceGraph {
  static const int maxNodes = 2000;
  static const int maxEdges = 10000;

  final String incidentId;
  final Map<String, EvidenceNode> _nodes;
  final List<EvidenceEdge> _edges;

  EvidenceGraph({
    required this.incidentId,
    Iterable<EvidenceNode> nodes = const [],
    Iterable<EvidenceEdge> edges = const [],
  }) : _nodes = {for (final node in nodes) node.id: node},
       _edges = List.of(edges);

  List<EvidenceNode> get nodes => List.unmodifiable(_nodes.values);

  List<EvidenceEdge> get edges => List.unmodifiable(_edges);

  EvidenceNode addProbeObservation(ProbeObservation observation) {
    final node = EvidenceNode.fromProbe(incidentId, observation);
    addNode(node);
    return node;
  }

  void addNode(EvidenceNode node) {
    if (node.incidentId != incidentId) {
      throw ArgumentError('证据节点 incidentId 不匹配');
    }
    if (_nodes.containsKey(node.id)) return;
    if (_nodes.length >= maxNodes) throw StateError('证据节点已达到安全上限');
    _nodes[node.id] = node;
  }

  void upsertNode(EvidenceNode node) {
    if (node.incidentId != incidentId) {
      throw ArgumentError('证据节点 incidentId 不匹配');
    }
    if (!_nodes.containsKey(node.id) && _nodes.length >= maxNodes) {
      throw StateError('证据节点已达到安全上限');
    }
    _nodes[node.id] = node;
  }

  bool containsNode(String nodeId) => _nodes.containsKey(nodeId);

  void addEdge(EvidenceEdge edge) {
    if (!_nodes.containsKey(edge.fromId) || !_nodes.containsKey(edge.toId)) {
      throw ArgumentError('证据关系引用了不存在的节点');
    }
    if (edge.weight < -1 || edge.weight > 1) {
      throw ArgumentError.value(edge.weight, 'weight', '必须在 -1..1 之间');
    }
    if (_edges.length >= maxEdges) throw StateError('证据关系已达到安全上限');
    if (_edges.any(
      (item) =>
          item.fromId == edge.fromId &&
          item.toId == edge.toId &&
          item.relation == edge.relation,
    )) {
      return;
    }
    _edges.add(edge);
  }

  List<EvidenceNode> relatedTo(String nodeId, {EvidenceRelation? relation}) {
    final ids = _edges
        .where(
          (edge) =>
              (edge.fromId == nodeId || edge.toId == nodeId) &&
              (relation == null || edge.relation == relation),
        )
        .map((edge) => edge.fromId == nodeId ? edge.toId : edge.fromId)
        .toSet();
    return [
      for (final id in ids)
        if (_nodes[id] != null) _nodes[id]!,
    ];
  }

  factory EvidenceGraph.fromJson(Map<String, dynamic> json) => EvidenceGraph(
    incidentId: json['incidentId'] as String,
    nodes: (json['nodes'] as List<dynamic>? ?? const []).map(
      (value) => EvidenceNode.fromJson(value as Map<String, dynamic>),
    ),
    edges: (json['edges'] as List<dynamic>? ?? const []).map(
      (value) => EvidenceEdge.fromJson(value as Map<String, dynamic>),
    ),
  );

  Map<String, dynamic> toJson() => {
    'incidentId': incidentId,
    'nodes': _nodes.values.map((node) => node.toJson()).toList(),
    'edges': _edges.map((edge) => edge.toJson()).toList(),
  };
}

class EvidenceStore {
  final Directory directory;

  EvidenceStore(this.directory);

  void save(EvidenceGraph graph) {
    _validateIncidentId(graph.incidentId);
    if (!directory.existsSync()) directory.createSync(recursive: true);
    final file = File('${directory.path}/${graph.incidentId}.json');
    final temporary = File('${file.path}.tmp');
    temporary.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(graph.toJson()),
      flush: true,
    );
    temporary.renameSync(file.path);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', file.path]);
      } catch (_) {}
    }
  }

  EvidenceGraph? load(String incidentId) {
    _validateIncidentId(incidentId);
    final file = File('${directory.path}/$incidentId.json');
    if (!file.existsSync()) return null;
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    return EvidenceGraph.fromJson(json);
  }

  static void _validateIncidentId(String incidentId) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(incidentId)) {
      throw ArgumentError.value(incidentId, 'incidentId', '格式不合法');
    }
  }
}

String canonicalSha256(Object? value) {
  final canonical = jsonEncode(_canonicalize(value));
  final digest = SHA256Digest().process(
    Uint8List.fromList(utf8.encode(canonical)),
  );
  return digest.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}

Object? _canonicalize(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => key.toString()).toList()..sort();
    return {for (final key in keys) key: _canonicalize(value[key])};
  }
  if (value is Iterable) return value.map(_canonicalize).toList();
  return value;
}
