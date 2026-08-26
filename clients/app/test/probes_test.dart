import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/cancellation.dart';
import 'package:lowenssh/core/cluster.dart';
import 'package:lowenssh/core/probes.dart';
import 'package:lowenssh/core/ssh.dart';

class _FakeTransport implements ProbeTransport {
  final String output = 'hostname=node\nkernel=Linux';
  final Duration delay;
  final bool fail;
  final void Function(int delta)? onActive;

  _FakeTransport({
    this.delay = Duration.zero,
    this.fail = false,
    this.onActive,
  });

  @override
  Future<ExecResult> exec(
    String command, {
    required Duration timeout,
    required int maxOutputBytes,
    CancellationToken? cancellation,
  }) async {
    onActive?.call(1);
    try {
      if (delay > Duration.zero) await Future<void>.delayed(delay);
      cancellation?.throwIfCancelled();
      if (fail) throw StateError('probe failed');
      return ExecResult(output, '', 0);
    } finally {
      onActive?.call(-1);
    }
  }

  @override
  Future<RemoteTextResult> tailTextFile(
    String path, {
    required int lines,
    required int maxBytes,
  }) async {
    if (fail) throw StateError('tail failed');
    return const RemoteTextResult(
      content: 'line-2\nline-3',
      totalBytes: 30,
      truncated: true,
    );
  }
}

void main() {
  group('集群并行探测', () {
    const cluster = ClusterDefinition(
      id: 'c1',
      name: 'test',
      maxParallelism: 2,
      nodes: [
        ClusterNode(hostId: 'h1'),
        ClusterNode(hostId: 'h2'),
        ClusterNode(hostId: 'h3'),
        ClusterNode(hostId: 'h4'),
      ],
    );

    test('限制并发、隔离失败并保持节点顺序', () async {
      var active = 0;
      var peak = 0;
      void track(int delta) {
        active += delta;
        if (active > peak) peak = active;
      }

      final transports = {
        'h1': _FakeTransport(
          delay: const Duration(milliseconds: 15),
          onActive: track,
        ),
        'h2': _FakeTransport(
          delay: const Duration(milliseconds: 5),
          onActive: track,
        ),
        'h3': _FakeTransport(fail: true, onActive: track),
      };
      final runner = ClusterProbeRunner(
        resolveTransport: (hostId) => transports[hostId],
      );
      final results = await runner.run(
        cluster,
        const ProbeRequest(ProbeKind.systemIdentity),
      );

      expect(peak, lessThanOrEqualTo(2));
      expect(results.map((result) => result.hostId), ['h1', 'h2', 'h3', 'h4']);
      expect(results[0].status, ProbeStatus.succeeded);
      expect(results[0].data['kernel'], 'Linux');
      expect(results[2].status, ProbeStatus.failed);
      expect(results[3].status, ProbeStatus.unavailable);
    });

    test('服务名注入被单节点结果拒绝而不执行命令', () async {
      final runner = ClusterProbeRunner(
        resolveTransport: (_) => _FakeTransport(),
      );
      final result = await runner.run(
        const ClusterDefinition(
          id: 'c',
          name: 'c',
          nodes: [ClusterNode(hostId: 'h1')],
        ),
        const ProbeRequest(
          ProbeKind.serviceStatus,
          parameters: {'service': 'nginx; rm -rf /'},
        ),
      );
      expect(result.single.status, ProbeStatus.failed);
      expect(result.single.error, contains('不允许'));
    });

    test('日志探测使用受限 tail 接口', () async {
      final runner = ClusterProbeRunner(
        resolveTransport: (_) => _FakeTransport(),
      );
      final result = await runner.run(
        const ClusterDefinition(
          id: 'c',
          name: 'c',
          nodes: [ClusterNode(hostId: 'h1')],
        ),
        const ProbeRequest(
          ProbeKind.recentLog,
          parameters: {'path': '/var/log/app.log', 'lines': 2},
        ),
      );
      expect(result.single.status, ProbeStatus.succeeded);
      expect(result.single.raw, 'line-2\nline-3');
      expect(result.single.truncated, true);
    });
  });
}
