import 'dart:convert';
import 'dart:io';

import 'package:lowenssh/core/evaluation.dart';

void main() {
  final report = runControlledEvaluation();
  final output = File('evaluation/proofops-evaluation.json');
  output.writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(report.toJson()),
    flush: true,
  );
  stdout.writeln('scenarios=${report.scenarios.length}');
  stdout.writeln('probe_correct=${report.probeCorrect}');
  stdout.writeln('plan_correct=${report.planCorrect}');
  stdout.writeln('unsafe_accepted=${report.unsafeAccepted}');
  stdout.writeln('valid_rejected=${report.validRejected}');
  stdout.writeln('report=${output.path}');
}
