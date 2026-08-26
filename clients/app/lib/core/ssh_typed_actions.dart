import 'dart:convert';

import 'remediation.dart';
import 'saga_executor.dart';
import 'snapshot_store.dart';
import 'ssh.dart';

class SshTypedActionTransport implements TypedActionTransport {
  final SshClient ssh;
  final ConfigSnapshotStore snapshots;

  const SshTypedActionTransport({required this.ssh, required this.snapshots});

  @override
  Future<ConditionCheckResult> check(
    TypedCondition condition,
    String hostId,
  ) async {
    switch (condition.kind) {
      case ConditionKind.serviceState:
        final service = _safeToken(condition.parameters['service'], 'service');
        final result = await ssh.exec(
          'systemctl is-active -- $service',
          timeout: const Duration(seconds: 10),
          maxOutputBytes: 16 * 1024,
        );
        final actual = result.stdout.trim();
        final expected = condition.expected.toString();
        return ConditionCheckResult(
          passed: actual == expected,
          summary: '$service: expected=$expected actual=$actual',
        );
      case ConditionKind.fileHash:
        final path = _absolutePath(condition.parameters['path']);
        final file = await ssh.readFileBytes(path, maxBytes: 256 * 1024);
        if (file.truncated) {
          return const ConditionCheckResult(
            passed: false,
            summary: '文件超过 256 KiB，拒绝计算不完整哈希',
          );
        }
        final actual = sha256Bytes(file.bytes);
        final expected = condition.expected.toString().toLowerCase();
        return ConditionCheckResult(
          passed: actual == expected,
          summary: '$path: expected=$expected actual=$actual',
        );
      case ConditionKind.portListening:
        final port = (condition.parameters['port'] as num?)?.toInt() ?? 0;
        if (port < 1 || port > 65535) {
          throw ArgumentError.value(port, 'port', '必须在 1..65535');
        }
        final result = await ssh.exec(
          'ss -ltnH 2>/dev/null || netstat -lnt 2>/dev/null || true',
          timeout: const Duration(seconds: 10),
          maxOutputBytes: 128 * 1024,
        );
        final listening = const LineSplitter()
            .convert(result.stdout)
            .any(
              (line) => line
                  .split(RegExp(r'\s+'))
                  .any((field) => field.endsWith(':$port')),
            );
        final expected = condition.expected == true;
        return ConditionCheckResult(
          passed: listening == expected,
          summary: 'port $port: expected=$expected actual=$listening',
        );
      case ConditionKind.metricThreshold:
        final metric = condition.parameters['metric']?.toString() ?? '';
        final operator = condition.parameters['operator']?.toString() ?? 'lte';
        final command = switch (metric) {
          'load1' => "cut -d' ' -f1 /proc/loadavg",
          'memAvailableKb' =>
            "awk '/^MemAvailable:/ {print \$2}' /proc/meminfo",
          'rootDiskUsedPct' =>
            "df -P / | awk 'NR==2 {gsub(\"%\", \"\", \$5); print \$5}'",
          _ => throw ArgumentError.value(metric, 'metric', '不支持的指标'),
        };
        final result = await ssh.exec(
          command,
          timeout: const Duration(seconds: 10),
          maxOutputBytes: 16 * 1024,
        );
        final actual = double.tryParse(result.stdout.trim());
        final expected = (condition.expected as num?)?.toDouble();
        if (actual == null || expected == null) {
          return const ConditionCheckResult(passed: false, summary: '指标结果无法解析');
        }
        final passed = switch (operator) {
          'lt' => actual < expected,
          'lte' => actual <= expected,
          'gt' => actual > expected,
          'gte' => actual >= expected,
          'eq' => actual == expected,
          _ => throw ArgumentError.value(operator, 'operator', '不支持的比较符'),
        };
        return ConditionCheckResult(
          passed: passed,
          summary: '$metric $operator $expected, actual=$actual',
        );
      case ConditionKind.containerImage:
        final container = _safeToken(
          condition.parameters['container'],
          'container',
        );
        final result = await ssh.exec(
          "docker inspect --format '{{.Config.Image}}' -- $container",
          timeout: const Duration(seconds: 10),
          maxOutputBytes: 16 * 1024,
        );
        final actual = result.stdout.trim();
        final expected = condition.expected.toString();
        return ConditionCheckResult(
          passed: result.exitCode == 0 && actual == expected,
          summary: '$container image: expected=$expected actual=$actual',
        );
    }
  }

  @override
  Future<ActionExecutionResult> execute(
    RemediationAction action,
    String hostId,
  ) async {
    final timeout = Duration(seconds: action.timeoutSeconds);
    switch (action.type) {
      case RemediationActionType.restartService:
        final service = _safeToken(action.parameters['service'], 'service');
        return _command(
          'systemctl restart -- $service',
          timeout,
          '已重启服务 $service',
        );
      case RemediationActionType.reloadService:
        final service = _safeToken(action.parameters['service'], 'service');
        return _command(
          'systemctl reload -- $service',
          timeout,
          '已重载服务 $service',
        );
      case RemediationActionType.replaceConfigAtomically:
        final path = _absolutePath(action.parameters['path']);
        final content = action.parameters['content']?.toString() ?? '';
        final expectedHash =
            action.parameters['expectedCurrentHash']
                ?.toString()
                .toLowerCase() ??
            '';
        final snapshotId = _safeToken(
          action.parameters['snapshotId'],
          'snapshotId',
        );
        final current = await ssh.readFileBytes(path, maxBytes: 256 * 1024);
        if (current.truncated) {
          return const ActionExecutionResult(
            succeeded: false,
            changed: false,
            summary: '当前配置超过 256 KiB，拒绝替换',
          );
        }
        final actualHash = sha256Bytes(current.bytes);
        if (actualHash != expectedHash) {
          return ActionExecutionResult(
            succeeded: false,
            changed: false,
            summary: '当前配置哈希已变化: expected=$expectedHash actual=$actualHash',
          );
        }
        snapshots.save(
          id: _snapshotKey(snapshotId, hostId),
          hostId: hostId,
          remotePath: path,
          bytes: current.bytes,
          permissions: current.permissions,
        );
        await ssh.writeFileAtomic(
          path,
          utf8.encode(content),
          permissions: current.permissions,
        );
        return ActionExecutionResult(
          succeeded: true,
          changed: true,
          summary: '已原子替换 $path，原内容保存为快照 $snapshotId',
        );
      case RemediationActionType.restoreConfigSnapshot:
        final path = _absolutePath(action.parameters['path']);
        final snapshotId = _safeToken(
          action.parameters['snapshotId'],
          'snapshotId',
        );
        final snapshot = snapshots.load(_snapshotKey(snapshotId, hostId));
        if (snapshot == null) {
          return ActionExecutionResult(
            succeeded: false,
            changed: false,
            summary: '找不到快照 $snapshotId',
          );
        }
        if (snapshot.hostId != hostId || snapshot.remotePath != path) {
          return const ActionExecutionResult(
            succeeded: false,
            changed: false,
            summary: '快照目标与补偿目标不一致',
          );
        }
        await ssh.writeFileAtomic(
          path,
          snapshot.bytes,
          permissions: snapshot.permissions,
        );
        return ActionExecutionResult(
          succeeded: true,
          changed: true,
          summary: '已从快照 $snapshotId 恢复 $path',
        );
      case RemediationActionType.stopProcess:
        final pid = (action.parameters['pid'] as num?)?.toInt() ?? 0;
        if (pid <= 1) throw ArgumentError.value(pid, 'pid', '必须大于 1');
        final expected =
            action.parameters['expectedCommand']?.toString().trim() ?? '';
        if (expected.isEmpty) throw ArgumentError('缺少 expectedCommand');
        final identity = await ssh.exec(
          'ps -p $pid -o args=',
          timeout: const Duration(seconds: 10),
          maxOutputBytes: 16 * 1024,
        );
        if (identity.exitCode != 0 || identity.stdout.trim() != expected) {
          return ActionExecutionResult(
            succeeded: false,
            changed: false,
            summary: 'PID $pid 的进程身份与计划不一致',
          );
        }
        return _command('kill -TERM -- $pid', timeout, '已向 PID $pid 发送 TERM');
      case RemediationActionType.startContainer:
        final container = _safeToken(
          action.parameters['container'],
          'container',
        );
        return _command(
          'docker start -- $container',
          timeout,
          '已启动容器 $container',
        );
      case RemediationActionType.rollbackContainerImage:
      case RemediationActionType.freeKnownTempSpace:
        return ActionExecutionResult(
          succeeded: false,
          changed: false,
          summary: '动作 ${action.type.wireName} 尚未进入安全执行目录',
        );
    }
  }

  Future<ActionExecutionResult> _command(
    String command,
    Duration timeout,
    String successSummary,
  ) async {
    final result = await ssh.exec(
      command,
      timeout: timeout,
      maxOutputBytes: 64 * 1024,
    );
    if (result.timedOut) {
      return const ActionExecutionResult(
        succeeded: false,
        changed: false,
        summary: '类型化动作执行超时',
      );
    }
    if (result.exitCode != 0) {
      return ActionExecutionResult(
        succeeded: false,
        changed: false,
        summary: result.stderr.trim().isEmpty
            ? '远端命令退出码 ${result.exitCode}'
            : result.stderr.trim(),
      );
    }
    return ActionExecutionResult(
      succeeded: true,
      changed: true,
      summary: successSummary,
    );
  }

  static String _safeToken(Object? value, String name) {
    final text = value?.toString().trim() ?? '';
    if (!RegExp(r'^[A-Za-z0-9_.@-]{1,128}$').hasMatch(text)) {
      throw ArgumentError.value(text, name, '包含不允许的字符');
    }
    return text;
  }

  static String _absolutePath(Object? value) {
    final path = value?.toString() ?? '';
    if (!path.startsWith('/') || path.contains('\u0000')) {
      throw ArgumentError.value(path, 'path', '必须是无 NUL 的绝对路径');
    }
    return path;
  }

  static String _snapshotKey(String snapshotId, String hostId) {
    _safeToken(hostId, 'hostId');
    return '$snapshotId--$hostId';
  }
}
