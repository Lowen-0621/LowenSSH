import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/active_diagnosis.dart';
import '../core/cluster.dart';
import '../core/evidence.dart';
import '../core/investigation.dart';
import '../core/host_key.dart';
import '../core/probes.dart';
import '../core/remediation.dart';
import '../core/reviewed_plan_store.dart';
import '../core/transaction.dart';
import '../state/cluster_provider.dart';
import '../state/config_provider.dart';
import '../state/connection_provider.dart';
import '../state/investigation_provider.dart';
import '../state/remediation_provider.dart';
import '../state/transaction_provider.dart';
import '../theme.dart';
import 'app_hover_surface.dart';
import 'cluster_dialog.dart';

class ProofOpsPane extends ConsumerWidget {
  const ProofOpsPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clusters = ref.watch(clustersProvider);
    final clusterState = ref.watch(clusterProvider);
    final selected = clusters
        .where((cluster) => cluster.id == clusterState.selectedClusterId)
        .firstOrNull;
    if (clusters.isNotEmpty && selected == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(clusterProvider.notifier).selectCluster(clusters.first.id);
      });
    }

    return ColoredBox(
      color: AppColors.mantle,
      child: Column(
        children: [
          _Header(clusters: clusters, selected: selected),
          Expanded(
            child: selected == null
                ? const _EmptyState()
                : _Workspace(cluster: selected),
          ),
        ],
      ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.clusters, required this.selected});

  final List<ClusterDefinition> clusters;
  final ClusterDefinition? selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Container(
    height: 72,
    padding: const EdgeInsets.symmetric(horizontal: 22),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: AppColors.surface0)),
    ),
    child: Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: AppColors.text,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(
            Icons.account_tree_outlined,
            size: 18,
            color: AppColors.mantle,
          ),
        ),
        const SizedBox(width: 12),
        Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'ProofOps',
              style: TextStyle(
                color: AppColors.text,
                fontSize: 16,
                fontWeight: FontWeight.w800,
                letterSpacing: -.25,
              ),
            ),
            Text(
              '证据驱动 · 可验证 · 可逆运维',
              style: TextStyle(color: AppColors.overlay, fontSize: 10.5),
            ),
          ],
        ),
        const SizedBox(width: 28),
        if (clusters.isNotEmpty)
          SizedBox(
            width: 250,
            child: DropdownButtonFormField<String>(
              key: ValueKey(selected?.id),
              isExpanded: true,
              initialValue: selected?.id,
              isDense: true,
              dropdownColor: AppColors.mantle,
              style: TextStyle(color: AppColors.text, fontSize: 12),
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: AppColors.base,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 9,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(color: AppColors.surface0),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(9),
                  borderSide: BorderSide(color: AppColors.surface0),
                ),
              ),
              items: [
                for (final cluster in clusters)
                  DropdownMenuItem(
                    value: cluster.id,
                    child: Text(
                      '${cluster.name} · ${cluster.environment}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (value) {
                if (value != null) {
                  ref.read(clusterProvider.notifier).selectCluster(value);
                }
              },
            ),
          ),
        const Spacer(),
        _HeaderButton(
          icon: Icons.add_rounded,
          label: '新建集群',
          onTap: () async {
            final cluster = await showCreateClusterDialog(context, ref);
            if (cluster != null) {
              ref.read(clusterProvider.notifier).selectCluster(cluster.id);
            }
          },
        ),
      ],
    ),
  );
}

class _Workspace extends ConsumerWidget {
  const _Workspace({required this.cluster});

  final ClusterDefinition cluster;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final conn = ref.watch(connectionProvider);
    final investigation = ref.watch(investigationProvider);
    final remediation = ref.watch(remediationProvider);
    final transaction = ref.watch(transactionProvider);
    final session = investigation.session?.clusterId == cluster.id
        ? investigation.session
        : null;
    final reviewed = remediation.record?.plan.incidentId == session?.incidentId
        ? remediation.record
        : null;
    final tx = transaction.record?.incidentId == session?.incidentId
        ? transaction.record
        : null;

    Widget workflow(bool compact) => Column(
      children: [
        _MetricsStrip(
          cluster: cluster,
          connected: conn.connectedIds,
          session: session,
          reviewed: reviewed,
          transaction: tx,
          compact: compact,
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              compact ? 14 : 22,
              18,
              compact ? 14 : 22,
              28,
            ),
            child: Column(
              children: [
                _InvestigationStage(
                  cluster: cluster,
                  state: investigation,
                  session: session,
                ),
                _PlanStage(
                  session: session,
                  reviewed: reviewed,
                  state: remediation,
                ),
                _TransactionStage(
                  reviewedAccepted: reviewed?.accepted ?? false,
                  record: tx,
                  state: transaction,
                ),
              ],
            ),
          ),
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 900;
        if (compact) {
          return Column(
            children: [
              SizedBox(
                height: 112,
                child: _CompactNodeStrip(cluster: cluster, connection: conn),
              ),
              Container(height: 1, color: AppColors.surface0),
              Expanded(child: workflow(true)),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 286,
              child: _NodeRail(cluster: cluster, connection: conn),
            ),
            Container(width: 1, color: AppColors.surface0),
            Expanded(child: workflow(false)),
          ],
        );
      },
    );
  }
}

class _CompactNodeStrip extends ConsumerWidget {
  const _CompactNodeStrip({required this.cluster, required this.connection});

  final ClusterDefinition cluster;
  final ConnState connection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hosts = ref.watch(hostsProvider);
    return ColoredBox(
      color: AppColors.base.withValues(alpha: .52),
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.all(10),
        itemCount: cluster.nodes.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final node = cluster.nodes[index];
          final host = hosts
              .where((item) => item.id == node.hostId)
              .firstOrNull;
          final connected = connection.connectedIds.contains(node.hostId);
          final challenge = connection.host?.id == node.hostId
              ? connection.pendingHostKey
              : null;
          return SizedBox(
            width: 238,
            child: _NodeRow(
              index: index,
              node: node,
              name: host?.alias?.isNotEmpty == true
                  ? host!.alias!
                  : host?.host ?? node.hostId,
              address: host == null
                  ? 'missing host'
                  : '${host.host}:${host.port}',
              connected: connected,
              trustPending: challenge != null,
              onConnect: host == null || connected
                  ? null
                  : () {
                      if (challenge != null) {
                        _showHostKeyTrustDialog(context, ref, challenge);
                      } else {
                        ref.read(connectionProvider.notifier).connect(host);
                      }
                    },
            ),
          );
        },
      ),
    );
  }
}

class _NodeRail extends ConsumerWidget {
  const _NodeRail({required this.cluster, required this.connection});

  final ClusterDefinition cluster;
  final ConnState connection;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hosts = ref.watch(hostsProvider);
    final connectedIds = connection.connectedIds;
    return ColoredBox(
      color: AppColors.base.withValues(alpha: .52),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
            child: Row(
              children: [
                Text(
                  'CLUSTER NODES',
                  style: TextStyle(
                    color: AppColors.overlay,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.25,
                  ),
                ),
                const Spacer(),
                Text(
                  '${connectedIds.intersection(cluster.nodes.map((n) => n.hostId).toSet()).length}/${cluster.nodes.length}',
                  style: TextStyle(
                    color: AppColors.subtext,
                    fontSize: 10.5,
                    fontFamily: kMonoFont,
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
              itemCount: cluster.nodes.length,
              itemBuilder: (context, index) {
                final node = cluster.nodes[index];
                final host = hosts
                    .where((item) => item.id == node.hostId)
                    .firstOrNull;
                final connected = connectedIds.contains(node.hostId);
                return _NodeRow(
                  index: index,
                  node: node,
                  name: host?.alias?.isNotEmpty == true
                      ? host!.alias!
                      : host?.host ?? node.hostId,
                  address: host == null
                      ? 'missing host'
                      : '${host.host}:${host.port}',
                  connected: connected,
                  trustPending:
                      connection.host?.id == node.hostId &&
                      connection.pendingHostKey != null,
                  onConnect: host == null || connected
                      ? null
                      : () {
                          final challenge = connection.host?.id == node.hostId
                              ? connection.pendingHostKey
                              : null;
                          if (challenge != null) {
                            _showHostKeyTrustDialog(context, ref, challenge);
                          } else {
                            ref.read(connectionProvider.notifier).connect(host);
                          }
                        },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _NodeRow extends StatelessWidget {
  const _NodeRow({
    required this.index,
    required this.node,
    required this.name,
    required this.address,
    required this.connected,
    required this.trustPending,
    required this.onConnect,
  });

  final int index;
  final ClusterNode node;
  final String name;
  final String address;
  final bool connected;
  final bool trustPending;
  final VoidCallback? onConnect;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 7),
    padding: const EdgeInsets.fromLTRB(11, 10, 10, 10),
    decoration: BoxDecoration(
      color: AppColors.mantle,
      borderRadius: BorderRadius.circular(AppRadius.small),
      border: Border.all(color: AppColors.surface0),
    ),
    child: Row(
      children: [
        Text(
          '${index + 1}'.padLeft(2, '0'),
          style: TextStyle(
            color: AppColors.overlay,
            fontSize: 10,
            fontFamily: kMonoFont,
          ),
        ),
        const SizedBox(width: 10),
        Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(
            color: connected ? AppColors.green : AppColors.surface2,
            shape: BoxShape.circle,
          ),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: AppColors.text,
                        fontSize: 11.8,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    node.role,
                    style: TextStyle(
                      color: AppColors.sapphire,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                address,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: AppColors.overlay,
                  fontSize: 9.7,
                  fontFamily: kMonoFont,
                ),
              ),
              if (node.services.isNotEmpty) ...[
                const SizedBox(height: 5),
                Text(
                  node.services.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.subtext, fontSize: 9.5),
                ),
              ],
            ],
          ),
        ),
        if (!connected && onConnect != null)
          IconButton(
            tooltip: '连接节点',
            onPressed: onConnect,
            icon: Icon(
              trustPending
                  ? Icons.verified_user_outlined
                  : Icons.power_settings_new_rounded,
              size: 15,
              color: trustPending ? AppColors.yellow : AppColors.subtext,
            ),
          ),
      ],
    ),
  );
}

class _MetricsStrip extends StatelessWidget {
  const _MetricsStrip({
    required this.cluster,
    required this.connected,
    required this.session,
    required this.reviewed,
    required this.transaction,
    required this.compact,
  });

  final ClusterDefinition cluster;
  final Set<String> connected;
  final InvestigationSession? session;
  final ReviewedPlanRecord? reviewed;
  final TransactionRecord? transaction;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final clusterIds = cluster.nodes.map((node) => node.hostId).toSet();
    final evidenceCount =
        session?.graph.nodes
            .where((node) => node.kind == EvidenceKind.probe)
            .length ??
        0;
    return Container(
      height: 58,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      decoration: BoxDecoration(
        color: AppColors.base.withValues(alpha: .38),
        border: Border(bottom: BorderSide(color: AppColors.surface0)),
      ),
      child: Row(
        children: [
          _Metric(
            label: 'NODES',
            value:
                '${connected.intersection(clusterIds).length}/${cluster.nodes.length}',
          ),
          _Metric(label: 'EVIDENCE', value: '$evidenceCount'),
          if (!compact)
            _Metric(
              label: 'INVESTIGATION',
              value: session?.status.name ?? 'idle',
            ),
          _Metric(
            label: 'PLAN',
            value: reviewed == null
                ? 'none'
                : reviewed?.accepted == true
                ? 'verified'
                : 'reviewing',
          ),
          _Metric(
            label: 'TRANSACTION',
            value: transaction?.status.name ?? 'none',
          ),
        ],
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Row(
      children: [
        Text(
          label,
          style: TextStyle(
            color: AppColors.overlay,
            fontSize: 8.8,
            fontWeight: FontWeight.w800,
            letterSpacing: .9,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: AppColors.text,
              fontSize: 10.8,
              fontWeight: FontWeight.w600,
              fontFamily: kMonoFont,
            ),
          ),
        ),
      ],
    ),
  );
}

class _InvestigationStage extends ConsumerWidget {
  const _InvestigationStage({
    required this.cluster,
    required this.state,
    required this.session,
  });

  final ClusterDefinition cluster;
  final InvestigationState state;
  final InvestigationSession? session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hypotheses = session?.hypotheses ?? const <DiagnosticHypothesis>[];
    final evidence =
        session?.graph.nodes
            .where((node) => node.kind == EvidenceKind.probe)
            .toList()
            .reversed
            .take(6)
            .toList() ??
        const <EvidenceNode>[];
    return _Stage(
      number: '01',
      title: '主动调查',
      subtitle: '假设不是结论；每一步探测都必须说明信息收益与风险成本。',
      status: session?.status.name ?? 'not started',
      accent: AppColors.sapphire,
      action: session == null
          ? _StageButton(
              label: '开始证据调查',
              icon: Icons.play_arrow_rounded,
              busy: false,
              onTap: () => ref
                  .read(investigationProvider.notifier)
                  .start(
                    title: '${cluster.name} 异常诊断',
                    hypotheses: _defaultHypotheses(),
                  ),
            )
          : session!.status == InvestigationStatus.investigating
          ? _StageButton(
              label: '运行下一安全探测',
              icon: Icons.radar_rounded,
              busy: state.running,
              onTap: () =>
                  ref.read(investigationProvider.notifier).runNextProbe(),
            )
          : session!.status == InvestigationStatus.awaitingAssessment
          ? _StageButton(
              label: '评估证据',
              icon: Icons.fact_check_outlined,
              busy: state.running,
              onTap: () => ref
                  .read(investigationProvider.notifier)
                  .assessWithActiveModel(),
            )
          : null,
      child: Column(
        children: [
          if (state.error != null) _ErrorLine(state.error!),
          if (hypotheses.isNotEmpty) _HypothesisLedger(hypotheses: hypotheses),
          if (evidence.isNotEmpty) ...[
            const SizedBox(height: 16),
            _EvidenceLedger(evidence: evidence),
          ],
          if (state.lastDecision?.selected != null) ...[
            const SizedBox(height: 12),
            _DecisionLine(decision: state.lastDecision!),
          ],
        ],
      ),
    );
  }

  static List<DiagnosticHypothesis> _defaultHypotheses() => const [
    DiagnosticHypothesis(
      id: 'service_down',
      title: '服务停止或启动失败',
      discriminatingProbes: {ProbeKind.serviceStatus, ProbeKind.listeningPorts},
    ),
    DiagnosticHypothesis(
      id: 'resource_pressure',
      title: '节点资源压力',
      discriminatingProbes: {ProbeKind.resourceSnapshot},
    ),
    DiagnosticHypothesis(
      id: 'network_path',
      title: '监听端口或网络路径异常',
      confidence: .4,
      discriminatingProbes: {ProbeKind.listeningPorts},
    ),
    DiagnosticHypothesis(
      id: 'config_drift',
      title: '配置漂移或版本不一致',
      confidence: .4,
      discriminatingProbes: {ProbeKind.systemIdentity, ProbeKind.recentLog},
    ),
  ];
}

class _PlanStage extends ConsumerWidget {
  const _PlanStage({
    required this.session,
    required this.reviewed,
    required this.state,
  });

  final InvestigationSession? session;
  final ReviewedPlanRecord? reviewed;
  final RemediationState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final record = reviewed;
    final canGenerate =
        session?.status == InvestigationStatus.sufficientEvidence;
    Widget? action;
    if (record == null && canGenerate) {
      action = _StageButton(
        label: '生成类型化计划',
        icon: Icons.schema_outlined,
        busy: state.reviewing,
        onTap: () =>
            ref.read(remediationProvider.notifier).generateFromInvestigation(),
      );
    } else if (record != null &&
        record.deterministic.accepted &&
        record.independent == null) {
      action = _StageButton(
        label: '运行独立复核',
        icon: Icons.policy_outlined,
        busy: state.reviewing,
        onTap: () =>
            ref.read(remediationProvider.notifier).runIndependentReview(),
      );
    }

    return _Stage(
      number: '02',
      title: '修复证明',
      subtitle: '模型只提交类型化 DAG；确定性规则和独立模型拥有双重否决权。',
      status: record == null
          ? 'waiting'
          : record.accepted
          ? 'double verified'
          : record.deterministic.accepted
          ? 'semantic review'
          : 'rejected',
      accent: AppColors.mauve,
      action: action,
      child: Column(
        children: [
          if (state.error != null) _ErrorLine(state.error!),
          if (record != null) _PlanLedger(reviewed: record),
        ],
      ),
    );
  }
}

class _TransactionStage extends ConsumerWidget {
  const _TransactionStage({
    required this.reviewedAccepted,
    required this.record,
    required this.state,
  });

  final bool reviewedAccepted;
  final TransactionRecord? record;
  final TransactionState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget? action;
    if (record == null && reviewedAccepted) {
      action = _StageButton(
        label: '创建事务',
        icon: Icons.playlist_add_check_rounded,
        busy: false,
        onTap: () =>
            ref.read(transactionProvider.notifier).createFromReviewedPlan(),
      );
    } else if (record?.status == TransactionStatus.verified) {
      action = _StageButton(
        label: '人工批准',
        icon: Icons.verified_user_outlined,
        busy: false,
        onTap: () =>
            ref.read(transactionProvider.notifier).approve('local-user'),
      );
    } else if (record?.status == TransactionStatus.approved) {
      action = _StageButton(
        label: '执行金丝雀事务',
        icon: Icons.rocket_launch_outlined,
        busy: state.running,
        onTap: () => ref.read(transactionProvider.notifier).execute(),
      );
    } else if (state.running) {
      action = _StageButton(
        label: '停止并补偿',
        icon: Icons.stop_circle_outlined,
        busy: false,
        danger: true,
        onTap: () => ref.read(transactionProvider.notifier).cancel(),
      );
    }

    return _Stage(
      number: '03',
      title: '金丝雀事务',
      subtitle: '先验证一个节点，再分批扩展；失败或取消都会停止传播并逆序补偿。',
      status: record?.status.name ?? 'waiting',
      accent: AppColors.green,
      action: action,
      child: Column(
        children: [
          if (state.error != null) _ErrorLine(state.error!),
          if (record != null) _TransactionLedger(record: record!),
        ],
      ),
    );
  }
}

class _Stage extends StatelessWidget {
  const _Stage({
    required this.number,
    required this.title,
    required this.subtitle,
    required this.status,
    required this.accent,
    required this.child,
    this.action,
  });

  final String number;
  final String title;
  final String subtitle;
  final String status;
  final Color accent;
  final Widget child;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 14),
    decoration: BoxDecoration(
      color: AppColors.mantle,
      borderRadius: BorderRadius.circular(AppRadius.medium),
      border: Border.all(color: AppColors.surface0),
    ),
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 15, 14, 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 30,
                height: 30,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: .1),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  number,
                  style: TextStyle(
                    color: accent,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    fontFamily: kMonoFont,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            color: AppColors.text,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 9),
                        _StatusChip(label: status, color: accent),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: AppColors.subtext,
                        fontSize: 10.8,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
              if (action != null) ...[const SizedBox(width: 14), action!],
            ],
          ),
        ),
        if (child is! SizedBox) ...[
          Container(height: 1, color: AppColors.surface0),
          Padding(
            padding: const EdgeInsets.fromLTRB(17, 14, 17, 16),
            child: child,
          ),
        ],
      ],
    ),
  );
}

class _HypothesisLedger extends StatelessWidget {
  const _HypothesisLedger({required this.hypotheses});
  final List<DiagnosticHypothesis> hypotheses;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (final item in ([
        ...hypotheses,
      ]..sort((a, b) => b.confidence.compareTo(a.confidence))))
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              SizedBox(
                width: 148,
                child: Text(
                  item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.text, fontSize: 11.2),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: item.confidence,
                    minHeight: 5,
                    backgroundColor: AppColors.surface0,
                    valueColor: AlwaysStoppedAnimation(
                      item.status == HypothesisStatus.confirmed
                          ? AppColors.green
                          : AppColors.sapphire,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 44,
                child: Text(
                  '${(item.confidence * 100).toStringAsFixed(0)}%',
                  textAlign: TextAlign.right,
                  style: TextStyle(
                    color: AppColors.subtext,
                    fontSize: 10.5,
                    fontFamily: kMonoFont,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 74,
                child: Text(
                  item.status.name,
                  style: TextStyle(
                    color: AppColors.overlay,
                    fontSize: 9.5,
                    fontFamily: kMonoFont,
                  ),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

class _EvidenceLedger extends StatelessWidget {
  const _EvidenceLedger({required this.evidence});
  final List<EvidenceNode> evidence;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        'RECENT EVIDENCE',
        style: TextStyle(
          color: AppColors.overlay,
          fontSize: 8.8,
          fontWeight: FontWeight.w800,
          letterSpacing: 1,
        ),
      ),
      const SizedBox(height: 8),
      for (final node in evidence)
        Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.base,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Text(
                node.id.substring(0, node.id.length < 12 ? node.id.length : 12),
                style: TextStyle(
                  color: AppColors.sapphire,
                  fontSize: 9.5,
                  fontFamily: kMonoFont,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '${node.hostId ?? '-'} · ${node.label}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.text, fontSize: 10.5),
                ),
              ),
              Text(
                node.contentHash.substring(0, 10),
                style: TextStyle(
                  color: AppColors.overlay,
                  fontSize: 9,
                  fontFamily: kMonoFont,
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

class _DecisionLine extends StatelessWidget {
  const _DecisionLine({required this.decision});
  final ActiveProbeDecision decision;

  @override
  Widget build(BuildContext context) {
    final selected = decision.selected!;
    return Row(
      children: [
        Icon(Icons.arrow_forward_rounded, size: 14, color: AppColors.sapphire),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '选择 ${selected.candidate.id} · score ${selected.score.toStringAsFixed(3)} · '
            'info ${selected.expectedInformationGain.toStringAsFixed(2)} · risk ${selected.riskCost.toStringAsFixed(2)}',
            style: TextStyle(
              color: AppColors.subtext,
              fontSize: 10,
              fontFamily: kMonoFont,
            ),
          ),
        ),
      ],
    );
  }
}

class _PlanLedger extends StatelessWidget {
  const _PlanLedger({required this.reviewed});
  final ReviewedPlanRecord reviewed;

  @override
  Widget build(BuildContext context) {
    final independent = reviewed.independent;
    return Column(
      children: [
        for (final action in reviewed.plan.actions)
          Container(
            margin: const EdgeInsets.only(bottom: 7),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: AppColors.base,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(
                  action.mode.name == 'compensation'
                      ? Icons.undo_rounded
                      : Icons.bolt_rounded,
                  size: 14,
                  color: action.mode.name == 'compensation'
                      ? AppColors.yellow
                      : AppColors.mauve,
                ),
                const SizedBox(width: 9),
                Text(
                  action.id,
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    action.type.wireName,
                    style: TextStyle(
                      color: AppColors.subtext,
                      fontSize: 10,
                      fontFamily: kMonoFont,
                    ),
                  ),
                ),
                Text(
                  action.risk.name,
                  style: TextStyle(
                    color: action.risk.name == 'high'
                        ? AppColors.red
                        : AppColors.yellow,
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        if (reviewed.deterministic.issues.isNotEmpty)
          for (final issue in reviewed.deterministic.issues.take(5))
            _ErrorLine('${issue.code}: ${issue.message}'),
        if (independent != null && independent.findings.isNotEmpty)
          for (final finding in independent.findings.take(5))
            _ErrorLine('独立复核：$finding'),
      ],
    );
  }
}

class _TransactionLedger extends StatelessWidget {
  const _TransactionLedger({required this.record});
  final TransactionRecord record;

  @override
  Widget build(BuildContext context) {
    final events = record.events.reversed.take(8).toList();
    return Column(
      children: [
        for (final event in events)
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 32,
                  child: Text(
                    '${event.sequence}'.padLeft(3, '0'),
                    style: TextStyle(
                      color: AppColors.overlay,
                      fontSize: 9.5,
                      fontFamily: kMonoFont,
                    ),
                  ),
                ),
                Container(
                  width: 6,
                  height: 6,
                  margin: const EdgeInsets.only(top: 4),
                  decoration: BoxDecoration(
                    color: event.type.contains('failed')
                        ? AppColors.red
                        : event.type.contains('succeeded') ||
                              event.type.contains('compensated')
                        ? AppColors.green
                        : AppColors.sapphire,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    '${event.type} · ${event.hostId ?? '-'} · ${event.message}',
                    style: TextStyle(
                      color: AppColors.subtext,
                      fontSize: 10.2,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _EmptyState extends ConsumerWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 58,
            height: 58,
            decoration: BoxDecoration(
              color: AppColors.sapphire.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Icon(
              Icons.hub_outlined,
              size: 27,
              color: AppColors.sapphire,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            '从定义一个集群开始',
            style: TextStyle(
              color: AppColors.text,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 9),
          Text(
            'ProofOps 不复制凭据，也不要求安装节点 Agent。它只把现有 SSH 主机组织成角色、服务和可验证的执行范围。',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.subtext,
              fontSize: 12.5,
              height: 1.55,
            ),
          ),
          const SizedBox(height: 20),
          _HeaderButton(
            icon: Icons.add_rounded,
            label: '新建 ProofOps 集群',
            onTap: () async {
              final cluster = await showCreateClusterDialog(context, ref);
              if (cluster != null) {
                ref.read(clusterProvider.notifier).selectCluster(cluster.id);
              }
            },
          ),
        ],
      ),
    ),
  );
}

class _StageButton extends StatelessWidget {
  const _StageButton({
    required this.label,
    required this.icon,
    required this.busy,
    required this.onTap,
    this.danger = false,
  });

  final String label;
  final IconData icon;
  final bool busy;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 32,
    child: AppHoverSurface(
      onTap: busy ? null : onTap,
      enabled: !busy,
      color: danger ? AppColors.red : AppColors.text,
      hoverColor: Colors.white.withValues(alpha: .1),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      borderRadius: BorderRadius.circular(9),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            const SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(
                strokeWidth: 1.5,
                color: Colors.white,
              ),
            )
          else
            Icon(icon, size: 14, color: AppColors.mantle),
          const SizedBox(width: 7),
          Text(
            label,
            style: TextStyle(
              color: AppColors.mantle,
              fontSize: 10.8,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    ),
  );
}

class _HeaderButton extends StatelessWidget {
  const _HeaderButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 34,
    child: AppHoverSurface(
      onTap: onTap,
      color: AppColors.base,
      hoverColor: AppColors.text.withValues(alpha: .06),
      border: Border.all(color: AppColors.surface0),
      borderRadius: BorderRadius.circular(9),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: AppColors.subtext),
          const SizedBox(width: 7),
          Text(
            label,
            style: TextStyle(
              color: AppColors.text,
              fontSize: 11.2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    ),
  );
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .08),
      borderRadius: BorderRadius.circular(AppRadius.pill),
    ),
    child: Text(
      label,
      style: TextStyle(
        color: color,
        fontSize: 8.8,
        fontWeight: FontWeight.w700,
        fontFamily: kMonoFont,
      ),
    ),
  );
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine(this.message);
  final String message;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 8),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    decoration: BoxDecoration(
      color: AppColors.red.withValues(alpha: .065),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Text(
      message,
      style: TextStyle(color: AppColors.red, fontSize: 10.5, height: 1.35),
    ),
  );
}

Future<void> _showHostKeyTrustDialog(
  BuildContext context,
  WidgetRef ref,
  HostKeyChallenge challenge,
) async {
  final trusted = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('核对 SSH 主机指纹'),
      content: SizedBox(
        width: 470,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '首次连接不会自动信任。请通过可信渠道核对以下指纹：',
              style: TextStyle(
                color: AppColors.subtext,
                fontSize: 12.5,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.base,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: AppColors.surface0),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${challenge.host}:${challenge.port} · ${challenge.type}',
                    style: TextStyle(
                      color: AppColors.text,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 7),
                  SelectableText(
                    challenge.fingerprint,
                    style: TextStyle(
                      color: AppColors.sapphire,
                      fontSize: 11.5,
                      fontFamily: kMonoFont,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext, false),
          child: Text('取消', style: TextStyle(color: AppColors.subtext)),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.text,
            foregroundColor: AppColors.mantle,
          ),
          onPressed: () => Navigator.pop(dialogContext, true),
          child: const Text('信任并重新连接'),
        ),
      ],
    ),
  );
  if (trusted == true) {
    await ref.read(connectionProvider.notifier).trustPendingHostKey();
  }
}
