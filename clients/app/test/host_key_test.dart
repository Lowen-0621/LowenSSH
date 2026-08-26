import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/host_key.dart';

void main() {
  group('SSH Host Key 信任', () {
    test('首次连接没有已保存指纹时要求人工确认', () {
      final result = evaluateHostKey(
        actualType: 'ssh-ed25519',
        actualFingerprint: 'SHA256:first',
      );
      expect(result.decision, HostKeyTrustDecision.unknown);
    });

    test('类型和指纹都匹配时允许连接', () {
      final result = evaluateHostKey(
        actualType: 'ssh-ed25519',
        actualFingerprint: 'SHA256:trusted',
        expectedType: 'ssh-ed25519',
        expectedFingerprint: 'SHA256:trusted',
      );
      expect(result.decision, HostKeyTrustDecision.trusted);
    });

    test('指纹变化时拒绝连接', () {
      final result = evaluateHostKey(
        actualType: 'ssh-ed25519',
        actualFingerprint: 'SHA256:changed',
        expectedType: 'ssh-ed25519',
        expectedFingerprint: 'SHA256:trusted',
      );
      expect(result.decision, HostKeyTrustDecision.mismatch);
    });

    test('密钥算法变化时即使指纹文本相同也拒绝', () {
      final result = evaluateHostKey(
        actualType: 'ssh-rsa',
        actualFingerprint: 'SHA256:trusted',
        expectedType: 'ssh-ed25519',
        expectedFingerprint: 'SHA256:trusted',
      );
      expect(result.decision, HostKeyTrustDecision.mismatch);
    });
  });
}
