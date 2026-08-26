import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/cancellation.dart';
import '../core/cluster.dart';
import '../core/probes.dart';
import 'config_provider.dart';
import 'connection_provider.dart';

class ClusterState {
  final String? selectedClusterId;
  final bool running;
  final ProbeRequest? request;
  final List<ProbeObservation> observations;
  final String? error;

  const ClusterState({
    this.selectedClusterId,
    this.running = false,
    this.request,
    this.observations = const [],
    this.error,
  });

  ClusterState copyWith({
    String? selectedClusterId,
    bool? running,
    ProbeRequest? request,
    List<ProbeObservation>? observations,
    String? error,
    bool clearError = false,
  }) => ClusterState(
    selectedClusterId: selectedClusterId ?? this.selectedClusterId,
    running: running ?? this.running,
    request: request ?? this.request,
    observations: observations ?? this.observations,
    error: clearError ? null : (error ?? this.error),
  );
}

class ClusterNotifier extends Notifier<ClusterState> {
  CancellationController? _cancellation;

  @override
  ClusterState build() {
    final clusters = ref.read(configProvider).clusters;
    ref.listen(configProvider.select((config) => config.clusters), (_, next) {
      final selected = state.selectedClusterId;
      if (selected != null && next.every((cluster) => cluster.id != selected)) {
        state = ClusterState(
          selectedClusterId: next.firstOrNull?.id,
          observations: const [],
        );
      }
    });
    ref.onDispose(() => _cancellation?.cancel());
    return ClusterState(selectedClusterId: clusters.firstOrNull?.id);
  }

  void selectCluster(String clusterId) {
    if (ref
        .read(configProvider)
        .clusters
        .every((item) => item.id != clusterId)) {
      throw ArgumentError.value(clusterId, 'clusterId', '集群不存在');
    }
    _cancellation?.cancel();
    _cancellation = null;
    state = ClusterState(selectedClusterId: clusterId);
  }

  Future<void> runProbe(ProbeRequest request) async {
    if (state.running) return;
    final cluster = _selectedCluster();
    if (cluster == null) {
      state = state.copyWith(error: '请先选择集群');
      return;
    }

    final cancellation = CancellationController();
    _cancellation = cancellation;
    state = state.copyWith(
      running: true,
      request: request,
      observations: const [],
      clearError: true,
    );

    final connection = ref.read(connectionProvider.notifier);
    final runner = ClusterProbeRunner(
      resolveTransport: (hostId) {
        final client = connection.clientForHost(hostId);
        return client == null ? null : SshProbeTransport(client);
      },
    );

    try {
      final observations = await runner.run(
        cluster,
        request,
        cancellation: cancellation.token,
      );
      if (!identical(_cancellation, cancellation)) return;
      state = state.copyWith(running: false, observations: observations);
    } on OperationCancelledException {
      if (!identical(_cancellation, cancellation)) return;
      state = state.copyWith(running: false, error: '集群探测已取消');
    } catch (error) {
      if (!identical(_cancellation, cancellation)) return;
      state = state.copyWith(running: false, error: error.toString());
    } finally {
      if (identical(_cancellation, cancellation)) _cancellation = null;
    }
  }

  void cancelProbe() {
    _cancellation?.cancel();
  }

  ClusterDefinition? _selectedCluster() {
    final id = state.selectedClusterId;
    if (id == null) return null;
    return ref
        .read(configProvider)
        .clusters
        .where((cluster) => cluster.id == id)
        .firstOrNull;
  }
}

final clusterProvider = NotifierProvider<ClusterNotifier, ClusterState>(
  ClusterNotifier.new,
);
