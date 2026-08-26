/// SSH 客户端 —— 一个实例持有一个长连接，多条命令复用同一会话。
/// 移植自 TS 版 ssh.ts（CLI 用 ssh2，这里用 dartssh2）。
///
/// 为什么长连接复用：agentic loop 里连续执行多条命令，每次重连既慢又丢上下文。
/// 非线程安全：一个实例对应一台机器一个会话，由上层串行使用。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:dartssh2/dartssh2.dart';
import 'package:uuid/uuid.dart';
import 'cancellation.dart';
import 'host_key.dart';

const Duration kDefaultCommandTimeout = Duration(seconds: 30);
const int kDefaultMaxOutputBytes = 1024 * 1024;
const int kDefaultMaxRemoteFileBytes = 512 * 1024;

/// 命令执行结果。stdout/stderr 共享同一捕获预算。
class ExecResult {
  final String stdout;
  final String stderr;
  final int exitCode;
  final bool timedOut;
  final bool truncated;

  const ExecResult(
    this.stdout,
    this.stderr,
    this.exitCode, {
    this.timedOut = false,
    this.truncated = false,
  });
}

class RemoteTextResult {
  final String content;
  final int totalBytes;
  final bool truncated;

  const RemoteTextResult({
    required this.content,
    required this.totalBytes,
    required this.truncated,
  });
}

class RemoteBytesResult {
  final Uint8List bytes;
  final int totalBytes;
  final bool truncated;
  final int? permissions;

  const RemoteBytesResult({
    required this.bytes,
    required this.totalBytes,
    required this.truncated,
    this.permissions,
  });
}

/// stdout/stderr 共用的字节预算；超限后继续消费但不再保存。
class SshOutputBudget {
  final int maxBytes;
  final BytesBuilder _stdout = BytesBuilder(copy: false);
  final BytesBuilder _stderr = BytesBuilder(copy: false);
  int _captured = 0;
  bool truncated = false;

  SshOutputBudget(this.maxBytes) {
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', '必须大于 0');
    }
  }

  void addStdout(List<int> bytes) => _add(_stdout, bytes);

  void addStderr(List<int> bytes) => _add(_stderr, bytes);

  void _add(BytesBuilder target, List<int> bytes) {
    final remaining = maxBytes - _captured;
    if (remaining <= 0) {
      if (bytes.isNotEmpty) truncated = true;
      return;
    }
    final take = math.min(remaining, bytes.length);
    if (take > 0) {
      target.add(bytes.sublist(0, take));
      _captured += take;
    }
    if (take < bytes.length) truncated = true;
  }

  String get stdout => utf8.decode(_stdout.toBytes(), allowMalformed: true);

  String get stderr => utf8.decode(_stderr.toBytes(), allowMalformed: true);
}

enum _ExecEnd { completed, failed, timedOut, cancelled }

/// 远程文件项
class RemoteFile {
  final String name;
  final String path;
  final int size;
  final bool isDir;
  final String perms;
  const RemoteFile({
    required this.name,
    required this.path,
    required this.size,
    required this.isDir,
    required this.perms,
  });
}

class SshClient {
  static const _uuid = Uuid();
  SSHClient? _client;
  SSHSocket? _socket;
  SftpClient? _sftp;
  bool _connected = false;
  final Set<SSHSession> _activeExecSessions = {};

  /// 建立连接。10s 超时。
  /// 传 privateKeyPem 走密钥认证（可带 passphrase）；否则用 password 走密码认证。
  Future<void> connect(
    String host,
    int port,
    String username,
    String password, {
    String? privateKeyPem,
    String? passphrase,
    String? expectedHostKeyType,
    String? expectedHostKeyFingerprint,
    Duration authenticationTimeout = const Duration(seconds: 15),
  }) async {
    _socket = await SSHSocket.connect(
      host,
      port == 0 ? 22 : port,
      timeout: const Duration(seconds: 10),
    );
    // 有私钥则解析为 identities 走公钥认证，否则回调返回密码
    final identities =
        (privateKeyPem != null && privateKeyPem.trim().isNotEmpty)
        ? SSHKeyPair.fromPem(privateKeyPem, passphrase)
        : null;
    HostKeyChallenge? challenge;
    HostKeyTrustResult? trustResult;
    _client = SSHClient(
      _socket!,
      username: username,
      identities: identities,
      onPasswordRequest: () => password,
      onVerifyHostKey: (type, fingerprintBytes) {
        final fingerprint = utf8.decode(fingerprintBytes);
        challenge = HostKeyChallenge(
          host: host,
          port: port == 0 ? 22 : port,
          type: type,
          fingerprint: fingerprint,
        );
        trustResult = evaluateHostKey(
          actualType: type,
          actualFingerprint: fingerprint,
          expectedType: expectedHostKeyType,
          expectedFingerprint: expectedHostKeyFingerprint,
        );
        return trustResult!.decision == HostKeyTrustDecision.trusted;
      },
    );
    try {
      await _client!.authenticated.timeout(authenticationTimeout);
      _connected = true;
    } catch (_) {
      close();
      final observed = challenge;
      final decision = trustResult?.decision;
      if (observed != null && decision == HostKeyTrustDecision.unknown) {
        throw HostKeyNotTrustedException(observed);
      }
      if (observed != null && decision == HostKeyTrustDecision.mismatch) {
        throw HostKeyMismatchException(
          challenge: observed,
          expectedType: expectedHostKeyType,
          expectedFingerprint: expectedHostKeyFingerprint ?? '',
        );
      }
      rethrow;
    }
  }

  bool isConnected() => _connected && _client != null;

  /// 开一个交互式 shell（PTY），供 xterm 双向绑定。
  /// 与 exec 各走独立 channel：exec 给 agent 拿结构化结果，shell 给用户手敲。
  Future<SSHSession> shell({int width = 80, int height = 24}) async {
    final client = _client;
    if (client == null || !_connected) {
      throw StateError('SSH 未连接，先调用 connect()');
    }
    return client.shell(
      pty: SSHPtyConfig(width: width, height: height),
    );
  }

  /// 执行一条命令，带超时、取消和共享输出上限。
  Future<ExecResult> exec(
    String command, {
    Duration timeout = kDefaultCommandTimeout,
    int maxOutputBytes = kDefaultMaxOutputBytes,
    CancellationToken? cancellation,
  }) async {
    final client = _client;
    if (client == null || !_connected) {
      throw StateError('SSH 未连接，先调用 connect()');
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', '必须大于 0');
    }
    cancellation?.throwIfCancelled();

    final session = await client.execute(command).timeout(timeout);
    _activeExecSessions.add(session);
    final output = SshOutputBudget(maxOutputBytes);
    final stdoutDrain = _drain(session.stdout, output.addStdout);
    final stderrDrain = _drain(session.stderr, output.addStderr);
    final end = Completer<_ExecEnd>();
    Object? sessionError;

    void complete(_ExecEnd value) {
      if (!end.isCompleted) end.complete(value);
    }

    final timer = Timer(timeout, () => complete(_ExecEnd.timedOut));
    final unregisterCancel = cancellation?.onCancel(
      () => complete(_ExecEnd.cancelled),
    );
    session.done.then(
      (_) => complete(_ExecEnd.completed),
      onError: (Object error, StackTrace _) {
        sessionError = error;
        complete(_ExecEnd.failed);
      },
    );

    final reason = await end.future;
    timer.cancel();
    unregisterCancel?.call();

    if (reason == _ExecEnd.timedOut || reason == _ExecEnd.cancelled) {
      try {
        session.kill(SSHSignal.TERM);
      } catch (_) {}
      session.close();
      try {
        await session.done.timeout(const Duration(seconds: 2));
      } catch (_) {}
    }

    try {
      await Future.wait([
        stdoutDrain,
        stderrDrain,
      ]).timeout(const Duration(seconds: 2));
    } catch (_) {
      // Channel 强制关闭时流可能报错；已捕获的数据仍可用于超时结果。
    } finally {
      _activeExecSessions.remove(session);
    }

    if (reason == _ExecEnd.cancelled) {
      throw const OperationCancelledException('SSH 命令已取消');
    }
    if (reason == _ExecEnd.failed && sessionError != null) {
      throw sessionError!;
    }

    return ExecResult(
      output.stdout,
      output.stderr,
      session.exitCode ?? (reason == _ExecEnd.timedOut ? 124 : 0),
      timedOut: reason == _ExecEnd.timedOut,
      truncated: output.truncated,
    );
  }

  static Future<void> _drain(
    Stream<Uint8List> stream,
    void Function(List<int>) onData,
  ) async {
    await for (final chunk in stream) {
      onData(chunk);
    }
  }

  /// 懒开 SFTP 通道
  Future<SftpClient> _sftpClient() async {
    final client = _client;
    if (client == null || !_connected) {
      throw StateError('SSH 未连接');
    }
    return _sftp ??= await client.sftp();
  }

  /// 列目录。过滤 . 和 ..，目录在前、名称升序。
  Future<List<RemoteFile>> listDir(String path) async {
    _validateRemotePath(path);
    final sftp = await _sftpClient();
    final base = path.endsWith('/') ? path : '$path/';
    final names = await sftp.listdir(path);
    final files = <RemoteFile>[];
    for (final e in names) {
      if (e.filename == '.' || e.filename == '..') continue;
      files.add(
        RemoteFile(
          name: e.filename,
          path: base + e.filename,
          size: e.attr.size ?? 0,
          isDir: e.attr.isDirectory,
          // longname 首列形如 drwxr-xr-x
          perms: e.longname.split(RegExp(r'\s+')).firstOrNull ?? '',
        ),
      );
    }
    files.sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return files;
  }

  /// 通过 SFTP 读取文本文件，避免路径进入 Shell 语法。
  Future<RemoteTextResult> readTextFile(
    String path, {
    int maxBytes = kDefaultMaxRemoteFileBytes,
  }) async {
    _validateRemotePath(path);
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', '必须大于 0');
    }
    final sftp = await _sftpClient();
    final attrs = await sftp.stat(path);
    final total = attrs.size ?? 0;
    final length = math.min(total, maxBytes);
    final file = await sftp.open(path, mode: SftpFileOpenMode.read);
    try {
      final bytes = await file.readBytes(length: length);
      return RemoteTextResult(
        content: utf8.decode(bytes, allowMalformed: true),
        totalBytes: total,
        truncated: total > length,
      );
    } finally {
      await file.close();
    }
  }

  Future<RemoteBytesResult> readFileBytes(
    String path, {
    int maxBytes = kDefaultMaxRemoteFileBytes,
  }) async {
    _validateRemotePath(path);
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', '必须大于 0');
    }
    final sftp = await _sftpClient();
    final attrs = await sftp.stat(path);
    final total = attrs.size ?? 0;
    final length = math.min(total, maxBytes);
    final file = await sftp.open(path, mode: SftpFileOpenMode.read);
    try {
      final bytes = await file.readBytes(length: length);
      return RemoteBytesResult(
        bytes: bytes,
        totalBytes: total,
        truncated: total > length,
        permissions: attrs.mode?.value,
      );
    } finally {
      await file.close();
    }
  }

  /// 先通过 SFTP 写入同目录临时文件，再用固定 `mv -f --` 原子替换。
  Future<void> writeFileAtomic(
    String path,
    Uint8List bytes, {
    int? permissions,
  }) async {
    _validateRemotePath(path);
    if (bytes.length > 256 * 1024) {
      throw ArgumentError.value(bytes.length, 'bytes', '配置内容超过 256 KiB');
    }
    final sftp = await _sftpClient();
    final temporary = '$path.lowenssh-${_uuid.v4()}.tmp';
    SftpFile? file;
    try {
      file = await sftp.open(
        temporary,
        mode:
            SftpFileOpenMode.write |
            SftpFileOpenMode.create |
            SftpFileOpenMode.truncate |
            SftpFileOpenMode.exclusive,
      );
      await file.writeBytes(bytes);
      await file.close();
      file = null;
      if (permissions != null) {
        await sftp.setStat(
          temporary,
          SftpFileAttrs(mode: SftpFileMode.value(permissions)),
        );
      }
      final move = await exec(
        'mv -f -- ${_shellQuote(temporary)} ${_shellQuote(path)}',
        timeout: const Duration(seconds: 10),
        maxOutputBytes: 16 * 1024,
      );
      if (move.exitCode != 0 || move.timedOut) {
        throw StateError('原子替换失败: ${move.stderr}');
      }
    } catch (_) {
      try {
        await file?.close();
      } catch (_) {}
      try {
        await sftp.remove(temporary);
      } catch (_) {}
      rethrow;
    }
  }

  /// 通过 SFTP 从文件尾部读取有限字节，再在本地截取最后若干行。
  Future<RemoteTextResult> tailTextFile(
    String path, {
    int lines = 100,
    int maxBytes = kDefaultMaxRemoteFileBytes,
  }) async {
    _validateRemotePath(path);
    if (lines <= 0 || lines > 10000) {
      throw ArgumentError.value(lines, 'lines', '必须在 1..10000 之间');
    }
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', '必须大于 0');
    }
    final sftp = await _sftpClient();
    final attrs = await sftp.stat(path);
    final total = attrs.size ?? 0;
    final length = math.min(total, maxBytes);
    final offset = math.max(0, total - length);
    final file = await sftp.open(path, mode: SftpFileOpenMode.read);
    try {
      final bytes = await file.readBytes(length: length, offset: offset);
      final decoded = utf8.decode(bytes, allowMalformed: true);
      final allLines = const LineSplitter().convert(decoded);
      final selected = allLines.length <= lines
          ? allLines
          : allLines.sublist(allLines.length - lines);
      return RemoteTextResult(
        content: selected.join('\n'),
        totalBytes: total,
        truncated: offset > 0 || allLines.length > lines,
      );
    } finally {
      await file.close();
    }
  }

  static void _validateRemotePath(String path) {
    if (path.isEmpty || !path.startsWith('/') || path.contains('\u0000')) {
      throw ArgumentError.value(path, 'path', '必须是无 NUL 的绝对路径');
    }
  }

  static String _shellQuote(String value) =>
      "'${value.replaceAll("'", "'\\''")}'";

  /// 删除文件
  Future<void> deleteFile(String path) async {
    _validateRemotePath(path);
    final sftp = await _sftpClient();
    await sftp.remove(path);
  }

  /// 新建目录
  Future<void> mkdir(String path) async {
    _validateRemotePath(path);
    final sftp = await _sftpClient();
    await sftp.mkdir(path);
  }

  /// 重命名/移动
  Future<void> rename(String from, String to) async {
    _validateRemotePath(from);
    _validateRemotePath(to);
    final sftp = await _sftpClient();
    await sftp.rename(from, to);
  }

  /// 开一条本地端口转发 channel：把数据转发到远端 remoteHost:remotePort。
  /// 由 port_forward.dart 的隧道管理器调用，每个本地连接对应一条 channel。
  Future<SSHForwardChannel> forwardLocal(String remoteHost, int remotePort) {
    final client = _client;
    if (client == null || !_connected) {
      throw StateError('SSH 未连接，无法开端口转发');
    }
    return client.forwardLocal(remoteHost, remotePort);
  }

  /// 关闭连接
  void close() {
    for (final session in List<SSHSession>.of(_activeExecSessions)) {
      session.close();
    }
    _activeExecSessions.clear();
    _sftp?.close();
    _client?.close();
    _socket?.close();
    _sftp = null;
    _client = null;
    _socket = null;
    _connected = false;
  }
}
