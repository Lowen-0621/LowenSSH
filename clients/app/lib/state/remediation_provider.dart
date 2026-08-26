import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/cluster.dart';
import '../core/glm.dart';
import '../core/llm_plan_reviewer.dart';
import '../core/llm_remediation_planner.dart';
import '../core/plan_verifier.dart';
import '../core/remediation.dart';
import '../core/reviewed_plan_store.dart';
import 'config_provider.dart';
import 'investigation_provider.dart';

class RemediationState {
  final ReviewedPlanRecord? record;
  final bool reviewing;
  final String? error;

  const RemediationState({this.record, this.reviewing = false, this.error});

  RemediationState copyWith({
    ReviewedPlanRecord? record,
    bool? reviewing,
    String? error,
    bool clearError = false,
  }) => RemediationState(
    record: record ?? this.record,
    reviewing: reviewing ?? this.reviewing,
    error: clearError ? null : (error ?? this.error),
  );
}

class RemediationNotifier extends Notifier<RemediationState> {
  static const _uuid = Uuid();
  ReviewedPlanStore get _store => ReviewedPlanStore(
    Directory(
      '${Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.'}'
      '/.lowenssh/plans',
    ),
  );

  @override
  RemediationState build() => const RemediationState();

  ReviewedPlanRecord verifyDraft(RemediationPlan plan) {
    final investigation = ref.read(investigationProvider).session;
    if (investigation == null) throw StateError('当前没有调查会话');
    if (plan.incidentId != investigation.incidentId) {
      throw ArgumentError('计划不属于当前调查');
    }
    final cluster = _cluster(plan.clusterId);
    final deterministic = const DeterministicPlanVerifier().verify(
      plan,
      cluster,
      investigation.graph,
    );
    final record = ReviewedPlanRecord(
      plan: plan,
      deterministic: deterministic,
      updatedAt: DateTime.now().toUtc(),
    );
    _store.save(record);
    state = RemediationState(record: record);
    return record;
  }

  Future<void> generateFromInvestigation() async {
    if (state.reviewing) return;
    final investigation = ref.read(investigationProvider).session;
    if (investigation == null) {
      state = state.copyWith(error: '当前没有调查会话');
      return;
    }
    final provider = ref.read(configProvider).activeProvider;
    if (!provider.configured) {
      state = state.copyWith(error: '当前模型尚未配置 API Key');
      return;
    }
    state = state.copyWith(reviewing: true, clearError: true);
    try {
      final planner = LlmRemediationPlanner(
        complete: GlmClient(provider.toLlmConfig()).complete,
      );
      final plan = await planner.generate(
        planId: 'plan-${_uuid.v4()}',
        investigation: investigation,
        cluster: _cluster(investigation.clusterId),
      );
      verifyDraft(plan);
    } catch (error) {
      state = state.copyWith(reviewing: false, error: error.toString());
    }
  }

  Future<void> runIndependentReview() async {
    final record = state.record;
    if (record == null || state.reviewing) return;
    if (!record.deterministic.accepted) {
      state = state.copyWith(error: '确定性验证未通过，不能调用独立模型复核');
      return;
    }
    final investigation = ref.read(investigationProvider).session;
    if (investigation == null ||
        investigation.incidentId != record.plan.incidentId) {
      state = state.copyWith(error: '调查会话与计划不一致');
      return;
    }
    final config = ref.read(configProvider);
    final configured = config.providers.where(
      (provider) => provider.configured,
    );
    final reviewerProvider = configured.firstWhere(
      (provider) => provider.id != config.activeProviderId,
      orElse: () => config.activeProvider,
    );
    if (!reviewerProvider.configured) {
      state = state.copyWith(error: '没有可用于独立复核的模型配置');
      return;
    }

    state = state.copyWith(reviewing: true, clearError: true);
    final reviewer = LlmPlanReviewer(
      complete: GlmClient(reviewerProvider.toLlmConfig()).complete,
      reviewerName: '${reviewerProvider.name}/${reviewerProvider.model}',
    );
    final coordinator = PlanReviewCoordinator(reviewer: reviewer);
    try {
      final finalReview = await coordinator.review(
        record.plan,
        _cluster(record.plan.clusterId),
        investigation.graph,
      );
      final updated = ReviewedPlanRecord(
        plan: record.plan,
        deterministic: finalReview.deterministic,
        independent: finalReview.independent,
        updatedAt: DateTime.now().toUtc(),
      );
      _store.save(updated);
      state = RemediationState(record: updated);
    } catch (error) {
      state = state.copyWith(reviewing: false, error: error.toString());
    }
  }

  void load(String planId) {
    final record = _store.load(planId);
    if (record == null) throw StateError('找不到计划: $planId');
    state = RemediationState(record: record);
  }

  ClusterDefinition _cluster(String clusterId) =>
      ref
          .read(configProvider)
          .clusters
          .where((cluster) => cluster.id == clusterId)
          .firstOrNull ??
      (throw StateError('找不到计划目标集群: $clusterId'));
}

final remediationProvider =
    NotifierProvider<RemediationNotifier, RemediationState>(
      RemediationNotifier.new,
    );
