/// SSH 服务端身份信任模型。
///
/// 首次连接只展示指纹，不自动信任；用户确认后将 type + fingerprint 绑定到主机。
/// 后续任何变化都视为潜在中间人攻击，必须拒绝连接。
library;

enum HostKeyTrustDecision { trusted, unknown, mismatch }

class HostKeyChallenge {
  final String host;
  final int port;
  final String type;
  final String fingerprint;

  const HostKeyChallenge({
    required this.host,
    required this.port,
    required this.type,
    required this.fingerprint,
  });
}

class HostKeyTrustResult {
  final HostKeyTrustDecision decision;
  final String reason;

  const HostKeyTrustResult(this.decision, this.reason);
}

HostKeyTrustResult evaluateHostKey({
  required String actualType,
  required String actualFingerprint,
  String? expectedType,
  String? expectedFingerprint,
}) {
  if (expectedFingerprint == null || expectedFingerprint.trim().isEmpty) {
    return const HostKeyTrustResult(
      HostKeyTrustDecision.unknown,
      '该主机尚未保存 SSH 指纹，需要人工核对后首次信任。',
    );
  }

  final typeMatches =
      expectedType == null ||
      expectedType.trim().isEmpty ||
      expectedType.trim() == actualType.trim();
  final fingerprintMatches =
      expectedFingerprint.trim() == actualFingerprint.trim();
  if (!typeMatches || !fingerprintMatches) {
    return const HostKeyTrustResult(
      HostKeyTrustDecision.mismatch,
      'SSH 主机指纹与已保存值不一致，连接已拒绝。',
    );
  }

  return const HostKeyTrustResult(HostKeyTrustDecision.trusted, 'SSH 主机指纹匹配。');
}

class HostKeyNotTrustedException implements Exception {
  final HostKeyChallenge challenge;

  const HostKeyNotTrustedException(this.challenge);

  @override
  String toString() => '首次连接 ${challenge.host}:${challenge.port}，请核对并信任指纹。';
}

class HostKeyMismatchException implements Exception {
  final HostKeyChallenge challenge;
  final String? expectedType;
  final String expectedFingerprint;

  const HostKeyMismatchException({
    required this.challenge,
    required this.expectedType,
    required this.expectedFingerprint,
  });

  @override
  String toString() =>
      '安全警告：${challenge.host}:${challenge.port} 的 SSH 主机指纹已变化，连接被拒绝。';
}
