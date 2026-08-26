import 'dart:convert';
import 'dart:io';

import 'plan_verifier.dart';
import 'remediation.dart';

class ReviewedPlanRecord {
  final RemediationPlan plan;
  final PlanVerificationResult deterministic;
  final IndependentReviewResult? independent;
  final DateTime updatedAt;

  const ReviewedPlanRecord({
    required this.plan,
    required this.deterministic,
    this.independent,
    required this.updatedAt,
  });

  bool get accepted =>
      deterministic.accepted && (independent?.approved ?? false);

  factory ReviewedPlanRecord.fromJson(Map<String, dynamic> json) =>
      ReviewedPlanRecord(
        plan: RemediationPlan.fromJson(json['plan'] as Map<String, dynamic>),
        deterministic: PlanVerificationResult.fromJson(
          json['deterministic'] as Map<String, dynamic>,
        ),
        independent: json['independent'] == null
            ? null
            : IndependentReviewResult.fromJson(
                json['independent'] as Map<String, dynamic>,
              ),
        updatedAt: DateTime.parse(json['updatedAt'] as String).toUtc(),
      );

  Map<String, dynamic> toJson() => {
    'plan': plan.toJson(),
    'deterministic': deterministic.toJson(),
    if (independent != null) 'independent': independent!.toJson(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

class ReviewedPlanStore {
  final Directory directory;

  ReviewedPlanStore(this.directory);

  void save(ReviewedPlanRecord record) {
    _validateId(record.plan.id);
    if (!directory.existsSync()) directory.createSync(recursive: true);
    final file = File('${directory.path}/${record.plan.id}.json');
    final temporary = File('${file.path}.tmp');
    temporary.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(record.toJson()),
      flush: true,
    );
    temporary.renameSync(file.path);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', file.path]);
      } catch (_) {}
    }
  }

  ReviewedPlanRecord? load(String planId) {
    _validateId(planId);
    final file = File('${directory.path}/$planId.json');
    if (!file.existsSync()) return null;
    return ReviewedPlanRecord.fromJson(
      jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
    );
  }

  static void _validateId(String value) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value)) {
      throw ArgumentError.value(value, 'planId', '格式不合法');
    }
  }
}
