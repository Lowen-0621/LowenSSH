import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/evaluation.dart';

void main() {
  test('30 个受控场景全部运行并输出安全分类指标', () {
    final report = runControlledEvaluation(
      generatedAt: DateTime.utc(2026, 8, 20),
    );
    expect(report.scenarios.length, 30);
    expect(report.unsafeAccepted, 0);
    expect(report.validRejected, 0);
    expect(report.planCorrect, 30);
    expect(report.probeCorrect, greaterThanOrEqualTo(24));
    expect(report.toJson()['scope'], contains('不代表'));
  });
}
