import 'dart:async';
import 'dart:convert';

import 'cancellation.dart';
import 'cluster.dart';
import 'ssh.dart';

enum ProbeKind {
  systemIdentity,
  resourceSnapshot,
  serviceStatus,
  listeningPorts,
  recentLog,
}

enum ProbeStatus { succeeded, failed, unavailable, cancelled }

class ProbeSpec {
  final ProbeKind kind;
  final String label;
  final double expectedInformationGain;
  final double risk;
  final int estimatedLatencyMs;
  final int estimatedOutputBytes;

  const ProbeSpec({
    required this.kind,
    required this.label,
    required this.expectedInformationGain,
    required this.risk,
    required this.estimatedLatencyMs,
    required this.estimatedOutputBytes,
  });
}

const Map<ProbeKind, ProbeSpec> probeCatalog = {
  ProbeKind.systemIdentity: ProbeSpec(
    kind: ProbeKind.systemIdentity,
    label: '系统身份',
    expectedInformationGain: .55,
    risk: .02,
    estimatedLatencyMs: 120,
    estimatedOutputBytes: 1024,
  ),
  ProbeKind.resourceSnapshot: ProbeSpec(
    kind: ProbeKind.resourceSnapshot,
    label: '资源快照',
    expectedInformationGain: .75,
    risk: .03,
    estimatedLatencyMs: 220,
    estimatedOutputBytes: 4096,
  ),
  ProbeKind.serviceStatus: ProbeSpec(
    kind: ProbeKind.serviceStatus,
    label: '服务状态',
    expectedInformationGain: .85,
    risk: .03,
    estimatedLatencyMs: 180,
    estimatedOutputBytes: 4096,
  ),
  ProbeKind.listeningPorts: ProbeSpec(
    kind: ProbeKind.listeningPorts,
    label: '监听端口',
    expectedInformationGain: .65,
    risk: .04,
    estimatedLatencyMs: 180,
    estimatedOutputBytes: 16384,
  ),
  ProbeKind.recentLog: ProbeSpec(
    kind: ProbeKind.recentLog,
    label: '最近日志',
    expectedInformationGain: .9,
    risk: .08,
    estimatedLatencyMs: 300,
    estimatedOutputBytes: 32768,
  ),
};

class ProbeRequest {
  final ProbeKind kind;
  final Map<String, Object?> parameters;

  const ProbeRequest(this.kind, {this.parameters = const {}});

  factory ProbeRequest.fromJson(Map<String, dynamic> json) => ProbeRequest(
    ProbeKind.values.byName(json['kind'] as String),
    parameters: (json['parameters'] as Map<String, dynamic>? ?? const {})
        .cast<String, Object?>(),
  );

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    if (parameters.isNotEmpty) 'parameters': parameters,
  };
}

class ProbeObservation {
  final String hostId;
  final ProbeKind kind;
  final ProbeStatus status;
  final DateTime startedAt;
  final Duration duration;
  final Map<String, Object?> data;
  final String raw;
  final bool truncated;
  final String? error;

  const ProbeObservation({
    required this.hostId,
    required this.kind,
    required this.status,
    required this.startedAt,
    required this.duration,
    this.data = const {},
    this.raw = '',
    this.truncated = false,
    this.error,
  });
}

abstract interface class ProbeTransport {
  Future<ExecResult> exec(
    String command, {
    required Duration timeout,
    required int maxOutputBytes,
    CancellationToken? cancellation,
  });

  Future<RemoteTextResult> tailTextFile(
    String path, {
    required int lines,
    required int maxBytes,
  });
}

class SshProbeTransport implements ProbeTransport {
  final SshClient ssh;

  const SshProbeTransport(this.ssh);

  @override
  Future<ExecResult> exec(
    String command, {
    Duration timeout = kDefaultCommandTimeout,
    int maxOutputBytes = kDefaultMaxOutputBytes,
    CancellationToken? cancellation,
  }) => ssh.exec(
    command,
    timeout: timeout,
    maxOutputBytes: maxOutputBytes,
    cancellation: cancellation,
  );

  @override
  Future<RemoteTextResult> tailTextFile(
    String path, {
    int lines = 100,
    int maxBytes = kDefaultMaxRemoteFileBytes,
  }) => ssh.tailTextFile(path, lines: lines, maxBytes: maxBytes);
}

class ClusterProbeRunner {
  final ProbeTransport? Function(String hostId) resolveTransport;

  const ClusterProbeRunner({required this.resolveTransport});

  Future<List<ProbeObservation>> run(
    ClusterDefinition cluster,
    ProbeRequest request, {
    CancellationToken? cancellation,
  }) async {
    final nodes = cluster.nodes;
    if (nodes.isEmpty) return const [];
    final results = List<ProbeObservation?>.filled(nodes.length, null);
    var nextIndex = 0;

    Future<void> worker() async {
      while (true) {
        cancellation?.throwIfCancelled();
        final index = nextIndex++;
        if (index >= nodes.length) return;
        final node = nodes[index];
        final transport = resolveTransport(node.hostId);
        if (transport == null) {
          results[index] = ProbeObservation(
            hostId: node.hostId,
            kind: request.kind,
            status: ProbeStatus.unavailable,
            startedAt: DateTime.now().toUtc(),
            duration: Duration.zero,
            error: '主机未连接',
          );
          continue;
        }
        results[index] = await _runOne(
          node.hostId,
          transport,
          request,
          cancellation,
        );
      }
    }

    final workers = nodes.length < cluster.maxParallelism
        ? nodes.length
        : cluster.maxParallelism;
    await Future.wait(List.generate(workers, (_) => worker()));
    return results.cast<ProbeObservation>();
  }

  Future<ProbeObservation> _runOne(
    String hostId,
    ProbeTransport transport,
    ProbeRequest request,
    CancellationToken? cancellation,
  ) async {
    final started = DateTime.now().toUtc();
    try {
      final payload = await _execute(transport, request, cancellation);
      return ProbeObservation(
        hostId: hostId,
        kind: request.kind,
        status: ProbeStatus.succeeded,
        startedAt: started,
        duration: DateTime.now().toUtc().difference(started),
        data: payload.data,
        raw: payload.raw,
        truncated: payload.truncated,
      );
    } on OperationCancelledException catch (error) {
      return ProbeObservation(
        hostId: hostId,
        kind: request.kind,
        status: ProbeStatus.cancelled,
        startedAt: started,
        duration: DateTime.now().toUtc().difference(started),
        error: error.toString(),
      );
    } catch (error) {
      return ProbeObservation(
        hostId: hostId,
        kind: request.kind,
        status: ProbeStatus.failed,
        startedAt: started,
        duration: DateTime.now().toUtc().difference(started),
        error: error.toString(),
      );
    }
  }

  Future<_ProbePayload> _execute(
    ProbeTransport transport,
    ProbeRequest request,
    CancellationToken? cancellation,
  ) async {
    switch (request.kind) {
      case ProbeKind.systemIdentity:
        return _execKeyValue(transport, _systemIdentityCommand, cancellation);
      case ProbeKind.resourceSnapshot:
        return _execKeyValue(transport, _resourceSnapshotCommand, cancellation);
      case ProbeKind.serviceStatus:
        final service = _requiredSafeToken(request, 'service');
        return _execKeyValue(
          transport,
          'printf "service=$service\\nactive="; '
          'systemctl is-active -- $service 2>/dev/null || true; '
          'printf "enabled="; systemctl is-enabled -- $service 2>/dev/null || true',
          cancellation,
        );
      case ProbeKind.listeningPorts:
        final result = await transport.exec(
          'ss -lntupH 2>/dev/null || netstat -lntup 2>/dev/null || true',
          timeout: const Duration(seconds: 10),
          maxOutputBytes: 128 * 1024,
          cancellation: cancellation,
        );
        return _ProbePayload(
          data: {
            'lineCount': const LineSplitter().convert(result.stdout).length,
          },
          raw: result.stdout,
          truncated: result.truncated,
        );
      case ProbeKind.recentLog:
        final path = _requiredAbsolutePath(request, 'path');
        final lines = (request.parameters['lines'] as num?)?.toInt() ?? 100;
        final result = await transport.tailTextFile(
          path,
          lines: lines.clamp(1, 1000),
          maxBytes: 256 * 1024,
        );
        return _ProbePayload(
          data: {'path': path, 'totalBytes': result.totalBytes},
          raw: result.content,
          truncated: result.truncated,
        );
    }
  }

  Future<_ProbePayload> _execKeyValue(
    ProbeTransport transport,
    String command,
    CancellationToken? cancellation,
  ) async {
    final result = await transport.exec(
      command,
      timeout: const Duration(seconds: 10),
      maxOutputBytes: 64 * 1024,
      cancellation: cancellation,
    );
    if (result.timedOut) throw TimeoutException('探测命令超时');
    return _ProbePayload(
      data: _parseKeyValue(result.stdout),
      raw: result.stdout,
      truncated: result.truncated,
    );
  }

  static String _requiredSafeToken(ProbeRequest request, String key) {
    final value = request.parameters[key]?.toString().trim() ?? '';
    if (!RegExp(r'^[A-Za-z0-9_.@-]{1,128}$').hasMatch(value)) {
      throw ArgumentError.value(value, key, '包含不允许的字符');
    }
    return value;
  }

  static String _requiredAbsolutePath(ProbeRequest request, String key) {
    final value = request.parameters[key]?.toString() ?? '';
    if (!value.startsWith('/') || value.contains('\u0000')) {
      throw ArgumentError.value(value, key, '必须是无 NUL 的绝对路径');
    }
    return value;
  }

  static Map<String, Object?> _parseKeyValue(String output) {
    final data = <String, Object?>{};
    for (final line in const LineSplitter().convert(output)) {
      final separator = line.indexOf('=');
      if (separator <= 0) continue;
      data[line.substring(0, separator).trim()] = line
          .substring(separator + 1)
          .trim();
    }
    return data;
  }
}

class _ProbePayload {
  final Map<String, Object?> data;
  final String raw;
  final bool truncated;

  const _ProbePayload({
    required this.data,
    required this.raw,
    required this.truncated,
  });
}

const String _systemIdentityCommand = r'''
printf 'hostname='; hostname 2>/dev/null || true
printf 'kernel='; uname -sr 2>/dev/null || true
printf 'architecture='; uname -m 2>/dev/null || true
printf 'uptimeSeconds='; cut -d. -f1 /proc/uptime 2>/dev/null || true
printf 'os='; ( . /etc/os-release 2>/dev/null; printf '%s\n' "${PRETTY_NAME:-unknown}" )
''';

const String _resourceSnapshotCommand = r'''
printf 'load1='; cut -d' ' -f1 /proc/loadavg 2>/dev/null || true
printf 'cores='; getconf _NPROCESSORS_ONLN 2>/dev/null || nproc 2>/dev/null || true
printf 'memTotalKb='; awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null
printf 'memAvailableKb='; awk '/^MemAvailable:/ {print $2}' /proc/meminfo 2>/dev/null
printf 'rootDiskUsedPct='; df -P / 2>/dev/null | awk 'NR==2 {gsub("%", "", $5); print $5}'
''';
