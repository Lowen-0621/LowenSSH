import 'dart:math' as math;

import 'evidence.dart';
import 'probes.dart';

enum HypothesisStatus {
  candidate,
  supported,
  contradicted,
  confirmed,
  rejected,
}

class DiagnosticHypothesis {
  final String id;
  final String title;
  final String description;
  final double confidence;
  final Set<ProbeKind> discriminatingProbes;
  final List<String> supportingEvidenceIds;
  final List<String> contradictingEvidenceIds;

  const DiagnosticHypothesis({
    required this.id,
    required this.title,
    this.description = '',
    this.confidence = .5,
    this.discriminatingProbes = const {},
    this.supportingEvidenceIds = const [],
    this.contradictingEvidenceIds = const [],
  });

  factory DiagnosticHypothesis.fromJson(Map<String, dynamic> json) =>
      DiagnosticHypothesis(
        id: json['id'] as String,
        title: json['title'] as String,
        description: json['description'] as String? ?? '',
        confidence: (json['confidence'] as num?)?.toDouble() ?? .5,
        discriminatingProbes:
            (json['discriminatingProbes'] as List<dynamic>? ?? const [])
                .map((value) => ProbeKind.values.byName(value.toString()))
                .toSet(),
        supportingEvidenceIds:
            (json['supportingEvidenceIds'] as List<dynamic>? ?? const [])
                .map((value) => value.toString())
                .toList(),
        contradictingEvidenceIds:
            (json['contradictingEvidenceIds'] as List<dynamic>? ?? const [])
                .map((value) => value.toString())
                .toList(),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    if (description.isNotEmpty) 'description': description,
    'confidence': confidence,
    if (discriminatingProbes.isNotEmpty)
      'discriminatingProbes': discriminatingProbes
          .map((kind) => kind.name)
          .toList(),
    if (supportingEvidenceIds.isNotEmpty)
      'supportingEvidenceIds': supportingEvidenceIds,
    if (contradictingEvidenceIds.isNotEmpty)
      'contradictingEvidenceIds': contradictingEvidenceIds,
  };

  HypothesisStatus get status {
    if (confidence >= .85 && supportingEvidenceIds.length >= 2) {
      return HypothesisStatus.confirmed;
    }
    if (confidence <= .15 && contradictingEvidenceIds.length >= 2) {
      return HypothesisStatus.rejected;
    }
    if (confidence > .55) return HypothesisStatus.supported;
    if (confidence < .45) return HypothesisStatus.contradicted;
    return HypothesisStatus.candidate;
  }

  DiagnosticHypothesis copyWith({
    double? confidence,
    List<String>? supportingEvidenceIds,
    List<String>? contradictingEvidenceIds,
  }) => DiagnosticHypothesis(
    id: id,
    title: title,
    description: description,
    confidence: confidence ?? this.confidence,
    discriminatingProbes: discriminatingProbes,
    supportingEvidenceIds: supportingEvidenceIds ?? this.supportingEvidenceIds,
    contradictingEvidenceIds:
        contradictingEvidenceIds ?? this.contradictingEvidenceIds,
  );

  EvidenceNode toEvidenceNode(String incidentId, DateTime observedAt) {
    final payload = {
      'id': id,
      'title': title,
      'description': description,
      'confidence': confidence,
      'status': status.name,
    };
    return EvidenceNode(
      id: 'hyp-$id',
      incidentId: incidentId,
      kind: EvidenceKind.hypothesis,
      label: title,
      observedAt: observedAt.toUtc(),
      source: 'diagnostic-hypothesis',
      contentHash: canonicalSha256(payload),
      data: payload,
    );
  }
}

class HypothesisAssessment {
  final String hypothesisId;
  final String evidenceId;
  final double impact;
  final double reliability;
  final String reason;

  const HypothesisAssessment({
    required this.hypothesisId,
    required this.evidenceId,
    required this.impact,
    this.reliability = 1,
    this.reason = '',
  });
}

class HypothesisManager {
  final double evidenceStrength;

  const HypothesisManager({this.evidenceStrength = 2.2});

  List<DiagnosticHypothesis> apply(
    List<DiagnosticHypothesis> hypotheses,
    List<HypothesisAssessment> assessments,
  ) {
    final byHypothesis = <String, List<HypothesisAssessment>>{};
    for (final assessment in assessments) {
      if (assessment.impact < -1 || assessment.impact > 1) {
        throw ArgumentError.value(assessment.impact, 'impact', '必须在 -1..1');
      }
      if (assessment.reliability < 0 || assessment.reliability > 1) {
        throw ArgumentError.value(
          assessment.reliability,
          'reliability',
          '必须在 0..1',
        );
      }
      byHypothesis
          .putIfAbsent(assessment.hypothesisId, () => [])
          .add(assessment);
    }

    return hypotheses
        .map((hypothesis) {
          final related = byHypothesis[hypothesis.id] ?? const [];
          var logOdds = _logit(hypothesis.confidence);
          final supports = [...hypothesis.supportingEvidenceIds];
          final contradicts = [...hypothesis.contradictingEvidenceIds];
          for (final assessment in related) {
            logOdds +=
                assessment.impact * assessment.reliability * evidenceStrength;
            if (assessment.impact > 0 &&
                !supports.contains(assessment.evidenceId)) {
              supports.add(assessment.evidenceId);
            }
            if (assessment.impact < 0 &&
                !contradicts.contains(assessment.evidenceId)) {
              contradicts.add(assessment.evidenceId);
            }
          }
          return hypothesis.copyWith(
            confidence: _sigmoid(logOdds).clamp(.01, .99),
            supportingEvidenceIds: supports,
            contradictingEvidenceIds: contradicts,
          );
        })
        .toList(growable: false);
  }

  static double _logit(double probability) {
    final bounded = probability.clamp(.01, .99);
    return math.log(bounded / (1 - bounded));
  }

  static double _sigmoid(double value) => 1 / (1 + math.exp(-value));
}

class ProbeCandidate {
  final String id;
  final ProbeRequest request;
  final List<String> hostIds;
  final Set<String> discriminatesHypothesisIds;

  const ProbeCandidate({
    required this.id,
    required this.request,
    required this.hostIds,
    this.discriminatesHypothesisIds = const {},
  });

  factory ProbeCandidate.fromJson(Map<String, dynamic> json) => ProbeCandidate(
    id: json['id'] as String,
    request: ProbeRequest.fromJson(json['request'] as Map<String, dynamic>),
    hostIds: (json['hostIds'] as List<dynamic>)
        .map((value) => value.toString())
        .toList(),
    discriminatesHypothesisIds:
        (json['discriminatesHypothesisIds'] as List<dynamic>? ?? const [])
            .map((value) => value.toString())
            .toSet(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'request': request.toJson(),
    'hostIds': hostIds,
    if (discriminatesHypothesisIds.isNotEmpty)
      'discriminatesHypothesisIds': discriminatesHypothesisIds.toList(),
  };
}

List<ProbeCandidate> buildDefaultProbeCandidates(
  List<String> allHostIds,
  Map<String, List<String>> servicesByHost,
  List<DiagnosticHypothesis> hypotheses,
) {
  Set<String> discriminates(ProbeKind kind) => hypotheses
      .where((hypothesis) => hypothesis.discriminatingProbes.contains(kind))
      .map((hypothesis) => hypothesis.id)
      .toSet();

  final candidates = <ProbeCandidate>[
    ProbeCandidate(
      id: 'system-identity',
      request: const ProbeRequest(ProbeKind.systemIdentity),
      hostIds: allHostIds,
      discriminatesHypothesisIds: discriminates(ProbeKind.systemIdentity),
    ),
    ProbeCandidate(
      id: 'resource-snapshot',
      request: const ProbeRequest(ProbeKind.resourceSnapshot),
      hostIds: allHostIds,
      discriminatesHypothesisIds: discriminates(ProbeKind.resourceSnapshot),
    ),
    ProbeCandidate(
      id: 'listening-ports',
      request: const ProbeRequest(ProbeKind.listeningPorts),
      hostIds: allHostIds,
      discriminatesHypothesisIds: discriminates(ProbeKind.listeningPorts),
    ),
  ];

  final services =
      servicesByHost.values.expand((items) => items).toSet().toList()..sort();
  for (final service in services) {
    final hostIds = servicesByHost.entries
        .where((entry) => entry.value.contains(service))
        .map((entry) => entry.key)
        .toList();
    candidates.add(
      ProbeCandidate(
        id: 'service-$service',
        request: ProbeRequest(
          ProbeKind.serviceStatus,
          parameters: {'service': service},
        ),
        hostIds: hostIds,
        discriminatesHypothesisIds: discriminates(ProbeKind.serviceStatus),
      ),
    );
  }
  return candidates;
}

class ProbeScore {
  final ProbeCandidate candidate;
  final double score;
  final double expectedInformationGain;
  final double riskCost;
  final double latencyCost;
  final double tokenCost;

  const ProbeScore({
    required this.candidate,
    required this.score,
    required this.expectedInformationGain,
    required this.riskCost,
    required this.latencyCost,
    required this.tokenCost,
  });
}

enum ActiveProbeDecisionKind { probe, sufficientEvidence, abstain }

class ActiveProbeDecision {
  final ActiveProbeDecisionKind kind;
  final ProbeScore? selected;
  final List<ProbeScore> ranking;
  final String reason;

  const ActiveProbeDecision({
    required this.kind,
    this.selected,
    this.ranking = const [],
    required this.reason,
  });
}

class ActiveProbePolicy {
  final double informationWeight;
  final double riskWeight;
  final double latencyWeight;
  final double tokenWeight;
  final double minimumScore;
  final int maxProbes;
  final double confirmationThreshold;
  final double confirmationGap;

  const ActiveProbePolicy({
    this.informationWeight = 1,
    this.riskWeight = .4,
    this.latencyWeight = .15,
    this.tokenWeight = .15,
    this.minimumScore = .1,
    this.maxProbes = 12,
    this.confirmationThreshold = .85,
    this.confirmationGap = .2,
  });
}

class ActiveProbePlanner {
  final ActiveProbePolicy policy;

  const ActiveProbePlanner({this.policy = const ActiveProbePolicy()});

  ActiveProbeDecision decide({
    required List<DiagnosticHypothesis> hypotheses,
    required List<ProbeCandidate> candidates,
    Set<String> executedCandidateIds = const {},
  }) {
    final sortedHypotheses = [...hypotheses]
      ..sort((a, b) => b.confidence.compareTo(a.confidence));
    if (_hasSufficientEvidence(sortedHypotheses)) {
      return ActiveProbeDecision(
        kind: ActiveProbeDecisionKind.sufficientEvidence,
        reason: '最高置信假设已达到阈值，并有至少两条支持证据。',
      );
    }
    if (executedCandidateIds.length >= policy.maxProbes) {
      return ActiveProbeDecision(
        kind: ActiveProbeDecisionKind.abstain,
        reason: '已达到最大探测预算，证据仍不足，转人工处理。',
      );
    }

    final available = candidates
        .where((candidate) => !executedCandidateIds.contains(candidate.id))
        .toList();
    if (available.isEmpty) {
      return const ActiveProbeDecision(
        kind: ActiveProbeDecisionKind.abstain,
        reason: '没有剩余的安全探测候选，无法继续区分根因。',
      );
    }

    final totalUncertainty = hypotheses.fold<double>(
      0,
      (sum, hypothesis) => sum + _binaryEntropy(hypothesis.confidence),
    );
    final ranking =
        available.map((candidate) {
          final spec = probeCatalog[candidate.request.kind]!;
          final coveredUncertainty = hypotheses
              .where(
                (hypothesis) =>
                    candidate.discriminatesHypothesisIds.isEmpty ||
                    candidate.discriminatesHypothesisIds.contains(
                      hypothesis.id,
                    ),
              )
              .fold<double>(
                0,
                (sum, hypothesis) =>
                    sum + _binaryEntropy(hypothesis.confidence),
              );
          final coverage = totalUncertainty <= 0
              ? 0.0
              : (coveredUncertainty / totalUncertainty).clamp(0.0, 1.0);
          final informationGain = spec.expectedInformationGain * coverage;
          final risk = spec.risk;
          final latency = (spec.estimatedLatencyMs / 2000).clamp(0.0, 1.0);
          final estimatedTokens = spec.estimatedOutputBytes / 4;
          final tokenCost = (estimatedTokens / 8000).clamp(0.0, 1.0);
          final score =
              policy.informationWeight * informationGain -
              policy.riskWeight * risk -
              policy.latencyWeight * latency -
              policy.tokenWeight * tokenCost;
          return ProbeScore(
            candidate: candidate,
            score: score,
            expectedInformationGain: informationGain,
            riskCost: risk,
            latencyCost: latency,
            tokenCost: tokenCost,
          );
        }).toList()..sort((a, b) {
          final byScore = b.score.compareTo(a.score);
          return byScore != 0
              ? byScore
              : a.candidate.id.compareTo(b.candidate.id);
        });

    final selected = ranking.first;
    if (selected.score < policy.minimumScore) {
      return ActiveProbeDecision(
        kind: ActiveProbeDecisionKind.abstain,
        ranking: ranking,
        reason: '剩余探测的信息收益不足以覆盖风险和成本。',
      );
    }
    return ActiveProbeDecision(
      kind: ActiveProbeDecisionKind.probe,
      selected: selected,
      ranking: ranking,
      reason: '选择风险约束后预期信息收益最高的探测。',
    );
  }

  bool _hasSufficientEvidence(List<DiagnosticHypothesis> hypotheses) {
    if (hypotheses.isEmpty) return false;
    final first = hypotheses.first;
    final second = hypotheses.length > 1 ? hypotheses[1].confidence : 0.0;
    return first.confidence >= policy.confirmationThreshold &&
        first.confidence - second >= policy.confirmationGap &&
        first.supportingEvidenceIds.length >= 2;
  }

  static double _binaryEntropy(double probability) {
    final p = probability.clamp(.000001, .999999);
    return -(p * math.log(p) + (1 - p) * math.log(1 - p)) / math.ln2;
  }
}
