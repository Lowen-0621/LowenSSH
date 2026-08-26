import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/plan_verifier.dart';
import 'package:lowenssh/core/remediation.dart';
import 'package:lowenssh/core/reviewed_plan_store.dart';

void main() {
  test('验证结果与独立复核可原子持久化', () {
    final directory = Directory.systemTemp.createTempSync('reviewed-plan-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final plan = RemediationPlan(
      id: 'plan-1',
      incidentId: 'incident-1',
      clusterId: 'cluster-1',
      title: 'plan',
      createdAt: DateTime.utc(2026),
      actions: const [],
    );
    final record = ReviewedPlanRecord(
      plan: plan,
      deterministic: const PlanVerificationResult(
        accepted: true,
        planDigest:
            'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
        issues: [],
        evidenceCoverage: 1,
        blastRadius: 1,
      ),
      independent: const IndependentReviewResult(
        approved: true,
        reviewer: 'test-reviewer',
      ),
      updatedAt: DateTime.utc(2026, 8, 20),
    );
    final store = ReviewedPlanStore(directory)..save(record);
    final restored = store.load('plan-1');

    expect(restored, isNotNull);
    expect(restored!.accepted, true);
    expect(restored.independent!.reviewer, 'test-reviewer');
    expect(restored.deterministic.evidenceCoverage, 1);
    expect(File('${directory.path}/plan-1.json.tmp').existsSync(), false);
    expect(() => store.load('../escape'), throwsArgumentError);
  });
}
