import 'dart:convert';
import 'dart:io';

import 'active_diagnosis.dart';
import 'evidence.dart';
import 'probes.dart';

enum InvestigationStatus {
  investigating,
  awaitingAssessment,
  sufficientEvidence,
  abstained,
  cancelled,
}

class InvestigationSession {
  final String incidentId;
  final String clusterId;
  final String title;
  final DateTime startedAt;
  InvestigationStatus status;
  EvidenceGraph graph;
  List<DiagnosticHypothesis> hypotheses;
  final List<ProbeCandidate> candidates;
  final Set<String> executedCandidateIds;
  String? pendingCandidateId;
  String? conclusionReason;

  InvestigationSession._({
    required this.incidentId,
    required this.clusterId,
    required this.title,
    required this.startedAt,
    required this.status,
    required this.graph,
    required this.hypotheses,
    required this.candidates,
    required this.executedCandidateIds,
    this.pendingCandidateId,
    this.conclusionReason,
  });

  factory InvestigationSession.start({
    required String incidentId,
    required String clusterId,
    required String title,
    required List<DiagnosticHypothesis> hypotheses,
    required List<ProbeCandidate> candidates,
    DateTime? startedAt,
  }) {
    _validateId(incidentId, 'incidentId');
    _validateId(clusterId, 'clusterId');
    if (title.trim().isEmpty) throw ArgumentError('调查标题不能为空');
    if (hypotheses.isEmpty) throw ArgumentError('至少需要一个候选假设');
    if (candidates.isEmpty) throw ArgumentError('至少需要一个安全探测候选');
    if (hypotheses.map((item) => item.id).toSet().length != hypotheses.length) {
      throw ArgumentError('候选假设 id 重复');
    }
    if (candidates.map((item) => item.id).toSet().length != candidates.length) {
      throw ArgumentError('探测候选 id 重复');
    }

    final observedAt = (startedAt ?? DateTime.now()).toUtc();
    final graph = EvidenceGraph(incidentId: incidentId);
    for (final hypothesis in hypotheses) {
      graph.addNode(hypothesis.toEvidenceNode(incidentId, observedAt));
    }
    return InvestigationSession._(
      incidentId: incidentId,
      clusterId: clusterId,
      title: title.trim(),
      startedAt: observedAt,
      status: InvestigationStatus.investigating,
      graph: graph,
      hypotheses: List.of(hypotheses),
      candidates: List.of(candidates),
      executedCandidateIds: {},
    );
  }

  ActiveProbeDecision nextDecision({
    ActiveProbePlanner planner = const ActiveProbePlanner(),
  }) {
    if (status == InvestigationStatus.awaitingAssessment) {
      throw StateError('上一轮证据尚未评估');
    }
    if (status == InvestigationStatus.cancelled) {
      throw StateError('调查已取消');
    }
    final decision = planner.decide(
      hypotheses: hypotheses,
      candidates: candidates,
      executedCandidateIds: executedCandidateIds,
    );
    switch (decision.kind) {
      case ActiveProbeDecisionKind.probe:
        status = InvestigationStatus.investigating;
        break;
      case ActiveProbeDecisionKind.sufficientEvidence:
        status = InvestigationStatus.sufficientEvidence;
        conclusionReason = decision.reason;
        break;
      case ActiveProbeDecisionKind.abstain:
        status = InvestigationStatus.abstained;
        conclusionReason = decision.reason;
        break;
    }
    return decision;
  }

  List<EvidenceNode> recordProbeObservations(
    String candidateId,
    List<ProbeObservation> observations,
  ) {
    if (status != InvestigationStatus.investigating) {
      throw StateError('当前调查状态不允许记录新探测');
    }
    final candidate = candidates
        .where((item) => item.id == candidateId)
        .firstOrNull;
    if (candidate == null) throw ArgumentError('未知探测候选: $candidateId');
    if (executedCandidateIds.contains(candidateId)) {
      throw StateError('探测候选已执行: $candidateId');
    }
    if (observations.isEmpty) throw ArgumentError('探测结果不能为空');
    final allowedHosts = candidate.hostIds.toSet();
    if (observations.any((item) => !allowedHosts.contains(item.hostId))) {
      throw ArgumentError('探测结果包含候选范围外的主机');
    }

    final evidence = <EvidenceNode>[];
    for (final observation in observations) {
      final hostNode = _hostNode(observation.hostId, observation.startedAt);
      graph.upsertNode(hostNode);
      final probeNode = graph.addProbeObservation(observation);
      graph.addEdge(
        EvidenceEdge(
          fromId: probeNode.id,
          toId: hostNode.id,
          relation: EvidenceRelation.observedOn,
          reason: '探测结果来自该主机',
        ),
      );
      evidence.add(probeNode);
    }
    executedCandidateIds.add(candidateId);
    pendingCandidateId = candidateId;
    status = InvestigationStatus.awaitingAssessment;
    return evidence;
  }

  void applyAssessments(
    List<HypothesisAssessment> assessments, {
    HypothesisManager manager = const HypothesisManager(),
    DateTime? assessedAt,
  }) {
    if (status != InvestigationStatus.awaitingAssessment) {
      throw StateError('当前没有等待评估的证据');
    }
    final hypothesisIds = hypotheses.map((item) => item.id).toSet();
    for (final assessment in assessments) {
      if (!hypothesisIds.contains(assessment.hypothesisId)) {
        throw ArgumentError('评估引用未知假设: ${assessment.hypothesisId}');
      }
      if (!graph.containsNode(assessment.evidenceId)) {
        throw ArgumentError('评估引用未知证据: ${assessment.evidenceId}');
      }
    }

    hypotheses = manager.apply(hypotheses, assessments);
    final timestamp = (assessedAt ?? DateTime.now()).toUtc();
    for (final hypothesis in hypotheses) {
      graph.upsertNode(hypothesis.toEvidenceNode(incidentId, timestamp));
    }
    for (final assessment in assessments) {
      if (assessment.impact == 0) continue;
      graph.addEdge(
        EvidenceEdge(
          fromId: assessment.evidenceId,
          toId: 'hyp-${assessment.hypothesisId}',
          relation: assessment.impact > 0
              ? EvidenceRelation.supports
              : EvidenceRelation.contradicts,
          weight: assessment.impact.abs() * assessment.reliability,
          reason: assessment.reason,
        ),
      );
    }
    pendingCandidateId = null;
    status = InvestigationStatus.investigating;
  }

  void cancel() {
    status = InvestigationStatus.cancelled;
    conclusionReason = '用户取消调查';
  }

  EvidenceNode _hostNode(String hostId, DateTime observedAt) {
    final hash = canonicalSha256({'incidentId': incidentId, 'hostId': hostId});
    return EvidenceNode(
      id: 'host-${hash.substring(0, 24)}',
      incidentId: incidentId,
      kind: EvidenceKind.host,
      label: hostId,
      hostId: hostId,
      observedAt: observedAt.toUtc(),
      source: 'cluster:$clusterId',
      contentHash: hash,
      data: {'hostId': hostId},
    );
  }

  factory InvestigationSession.fromJson(Map<String, dynamic> json) =>
      InvestigationSession._(
        incidentId: json['incidentId'] as String,
        clusterId: json['clusterId'] as String,
        title: json['title'] as String,
        startedAt: DateTime.parse(json['startedAt'] as String).toUtc(),
        status: InvestigationStatus.values.byName(json['status'] as String),
        graph: EvidenceGraph.fromJson(json['graph'] as Map<String, dynamic>),
        hypotheses: (json['hypotheses'] as List<dynamic>)
            .map(
              (value) =>
                  DiagnosticHypothesis.fromJson(value as Map<String, dynamic>),
            )
            .toList(),
        candidates: (json['candidates'] as List<dynamic>)
            .map(
              (value) => ProbeCandidate.fromJson(value as Map<String, dynamic>),
            )
            .toList(),
        executedCandidateIds:
            (json['executedCandidateIds'] as List<dynamic>? ?? const [])
                .map((value) => value.toString())
                .toSet(),
        pendingCandidateId: json['pendingCandidateId'] as String?,
        conclusionReason: json['conclusionReason'] as String?,
      );

  Map<String, dynamic> toJson() => {
    'incidentId': incidentId,
    'clusterId': clusterId,
    'title': title,
    'startedAt': startedAt.toUtc().toIso8601String(),
    'status': status.name,
    'graph': graph.toJson(),
    'hypotheses': hypotheses.map((item) => item.toJson()).toList(),
    'candidates': candidates.map((item) => item.toJson()).toList(),
    'executedCandidateIds': (executedCandidateIds.toList()..sort()),
    if (pendingCandidateId != null) 'pendingCandidateId': pendingCandidateId,
    if (conclusionReason != null) 'conclusionReason': conclusionReason,
  };

  static void _validateId(String value, String name) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value)) {
      throw ArgumentError.value(value, name, '格式不合法');
    }
  }
}

class InvestigationStore {
  final Directory directory;

  InvestigationStore(this.directory);

  void save(InvestigationSession session) {
    if (!directory.existsSync()) directory.createSync(recursive: true);
    final file = File('${directory.path}/${session.incidentId}.json');
    final temporary = File('${file.path}.tmp');
    temporary.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(session.toJson()),
      flush: true,
    );
    temporary.renameSync(file.path);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', file.path]);
      } catch (_) {}
    }
  }

  InvestigationSession? load(String incidentId) {
    InvestigationSession._validateId(incidentId, 'incidentId');
    final file = File('${directory.path}/$incidentId.json');
    if (!file.existsSync()) return null;
    return InvestigationSession.fromJson(
      jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
    );
  }
}
