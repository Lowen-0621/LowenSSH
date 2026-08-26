import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/active_diagnosis.dart';
import '../core/cancellation.dart';
import '../core/cluster.dart';
import '../core/investigation.dart';
import '../core/glm.dart';
import '../core/llm_diagnosis.dart';
import '../core/probes.dart';
import 'cluster_provider.dart';
import 'config_provider.dart';
import 'connection_provider.dart';

class InvestigationState {
  final InvestigationSession? session;
  final bool running;
  final ActiveProbeDecision? lastDecision;
  final List<ProbeObservation> latestObservations;
  final String? error;

  const InvestigationState({
    this.session,
    this.running = false,
    this.lastDecision,
    this.latestObservations = const [],
    this.error,
  });

  InvestigationState copyWith({
    InvestigationSession? session,
    bool? running,
    ActiveProbeDecision? lastDecision,
    List<ProbeObservation>? latestObservations,
    String? error,
    bool clearError = false,
  }) => InvestigationState(
    session: session ?? this.session,
    running: running ?? this.running,
    lastDecision: lastDecision ?? this.lastDecision,
    latestObservations: latestObservations ?? this.latestObservations,
    error: clearError ? null : (error ?? this.error),
  );
}

class InvestigationNotifier extends Notifier<InvestigationState> {
  static const _uuid = Uuid();
  CancellationController? _cancellation;

  InvestigationStore get _store => InvestigationStore(
    Directory(
      '${Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.'}'
      '/.lowenssh/investigations',
    ),
  );

  @override
  InvestigationState build() {
    ref.onDispose(() => _cancellation?.cancel());
    return const InvestigationState();
  }

  InvestigationSession start({
    required String title,
    required List<DiagnosticHypothesis> hypotheses,
    List<ProbeCandidate>? candidates,
  }) {
    final cluster = _selectedCluster();
    if (cluster == null) throw StateError('请先选择集群');
    final defaultCandidates = buildDefaultProbeCandidates(
      cluster.nodes.map((node) => node.hostId).toList(),
      {for (final node in cluster.nodes) node.hostId: node.services},
      hypotheses,
    );
    final session = InvestigationSession.start(
      incidentId: 'inc-${_uuid.v4()}',
      clusterId: cluster.id,
      title: title,
      hypotheses: hypotheses,
      candidates: candidates ?? defaultCandidates,
    );
    _store.save(session);
    state = InvestigationState(session: session);
    return session;
  }

  void load(String incidentId) {
    final session = _store.load(incidentId);
    if (session == null) throw StateError('找不到调查: $incidentId');
    _cancellation?.cancel();
    _cancellation = null;
    state = InvestigationState(session: session);
  }

  Future<void> runNextProbe() async {
    final session = state.session;
    if (session == null || state.running) return;
    final decision = session.nextDecision();
    if (decision.kind != ActiveProbeDecisionKind.probe) {
      _store.save(session);
      state = state.copyWith(session: session, lastDecision: decision);
      return;
    }

    final candidate = decision.selected!.candidate;
    final cluster = _clusterById(session.clusterId);
    if (cluster == null) {
      state = state.copyWith(error: '调查引用的集群已不存在');
      return;
    }
    final selectedHosts = candidate.hostIds.toSet();
    final scoped = cluster.copyWith(
      nodes: cluster.nodes
          .where((node) => selectedHosts.contains(node.hostId))
          .toList(),
      maxParallelism: cluster.maxParallelism,
      canaryCount: 1,
    );
    if (scoped.nodes.isEmpty) {
      state = state.copyWith(error: '探测候选没有有效目标节点');
      return;
    }

    final cancellation = CancellationController();
    _cancellation = cancellation;
    state = state.copyWith(
      running: true,
      lastDecision: decision,
      latestObservations: const [],
      clearError: true,
    );
    final connections = ref.read(connectionProvider.notifier);
    final runner = ClusterProbeRunner(
      resolveTransport: (hostId) {
        final client = connections.clientForHost(hostId);
        return client == null ? null : SshProbeTransport(client);
      },
    );

    try {
      final observations = await runner.run(
        scoped,
        candidate.request,
        cancellation: cancellation.token,
      );
      if (!identical(_cancellation, cancellation)) return;
      session.recordProbeObservations(candidate.id, observations);
      _store.save(session);
      state = state.copyWith(
        session: session,
        running: false,
        latestObservations: observations,
      );
    } on OperationCancelledException {
      if (!identical(_cancellation, cancellation)) return;
      state = state.copyWith(running: false, error: '调查探测已取消');
    } catch (error) {
      if (!identical(_cancellation, cancellation)) return;
      state = state.copyWith(running: false, error: error.toString());
    } finally {
      if (identical(_cancellation, cancellation)) _cancellation = null;
    }
  }

  void applyAssessments(List<HypothesisAssessment> assessments) {
    final session = state.session;
    if (session == null) throw StateError('当前没有调查');
    session.applyAssessments(assessments);
    _store.save(session);
    state = state.copyWith(session: session, clearError: true);
  }

  Future<void> assessWithActiveModel() async {
    final session = state.session;
    if (session == null || state.running) return;
    final provider = ref.read(configProvider).activeProvider;
    if (!provider.configured) {
      state = state.copyWith(error: '当前模型尚未配置 API Key');
      return;
    }
    state = state.copyWith(running: true, clearError: true);
    try {
      final assessor = LlmEvidenceAssessor(
        complete: GlmClient(provider.toLlmConfig()).complete,
      );
      final assessments = await assessor.assess(session);
      session.applyAssessments(assessments);
      _store.save(session);
      state = state.copyWith(session: session, running: false);
    } catch (error) {
      state = state.copyWith(running: false, error: error.toString());
    }
  }

  void cancel() {
    _cancellation?.cancel();
    final session = state.session;
    if (session == null) return;
    session.cancel();
    _store.save(session);
    state = state.copyWith(session: session, running: false);
  }

  ClusterDefinition? _selectedCluster() {
    final selectedId = ref.read(clusterProvider).selectedClusterId;
    if (selectedId == null) return null;
    return _clusterById(selectedId);
  }

  ClusterDefinition? _clusterById(String clusterId) => ref
      .read(configProvider)
      .clusters
      .where((cluster) => cluster.id == clusterId)
      .firstOrNull;
}

final investigationProvider =
    NotifierProvider<InvestigationNotifier, InvestigationState>(
      InvestigationNotifier.new,
    );
