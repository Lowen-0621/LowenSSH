import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/config.dart';
import '../core/crypto.dart';
import '../core/host_key.dart';
import '../core/ssh.dart';
import 'config_provider.dart';

/// 连接阶段
enum ConnPhase { idle, connecting, connected, error }

/// 连接状态至少展示半秒，既保留操作反馈，也不让转场阻塞工作。
const kConnectionTransitionDuration = Duration(milliseconds: 560);

/// 连接状态：阶段 + 当前主机 + 错误信息 + 活动 SshClient
/// 对外仍暴露「当前展示主机」的连接快照，UI 用法不变（conn.client/.isConnected/.host）。
/// connectedIds：池中所有已连接主机的 id（多连接并存，左栏据此给每台标绿点）。
class ConnState {
  final ConnPhase phase;
  final Host? host;
  final String? error;
  final SshClient? client;
  final Set<String> connectedIds;
  final HostKeyChallenge? pendingHostKey;

  const ConnState({
    this.phase = ConnPhase.idle,
    this.host,
    this.error,
    this.client,
    this.connectedIds = const {},
    this.pendingHostKey,
  });

  bool get isConnected => phase == ConnPhase.connected && client != null;

  ConnState copyWith({
    ConnPhase? phase,
    Host? host,
    String? error,
    SshClient? client,
    Set<String>? connectedIds,
    HostKeyChallenge? pendingHostKey,
    bool clearPendingHostKey = false,
  }) => ConnState(
    phase: phase ?? this.phase,
    host: host ?? this.host,
    error: error,
    client: client ?? this.client,
    connectedIds: connectedIds ?? this.connectedIds,
    pendingHostKey: clearPendingHostKey
        ? null
        : (pendingHostKey ?? this.pendingHostKey),
  );
}

/// 连接池里的一台主机连接条目
class _ConnEntry {
  final Host host;
  ConnPhase phase;
  String? error;
  SshClient? client;
  HostKeyChallenge? pendingHostKey;
  DateTime lastUsed; // LRU：最近一次被选为当前主机的时刻

  _ConnEntry({required this.host, this.phase = ConnPhase.connecting})
    : lastUsed = DateTime.now();
}

/// 同时最多保活的连接数（LRU 上限）
const int kMaxLiveConns = 10;

/// 连接管理 Notifier —— 多连接池 + LRU。
/// 每台主机各自保活一条 SSH 连接，切主机不再断开旧连接（终端/SFTP 得以隔离保活）。
/// 对外 state 始终是「当前展示主机」的 ConnState。
class ConnectionNotifier extends Notifier<ConnState> {
  final Map<String, _ConnEntry> _pool = {};
  final Map<String, Future<void>> _connectOperations = {};
  String? _currentId; // 当前展示主机 id

  /// 判断某主机的 AI 任务是否在跑（LRU 踢人时跳过它）。
  /// 由 agentProvider 注入回调，避免反向依赖。
  bool Function(String hostId)? isHostBusy;

  @override
  ConnState build() => const ConnState();

  /// 池里所有已连接主机的 id（供 UI 给每台标绿点）
  Set<String> get connectedIds => _pool.entries
      .where((e) => e.value.phase == ConnPhase.connected)
      .map((e) => e.key)
      .toSet();

  /// 按 hostId 获取已连接客户端。只暴露已完成认证的连接。
  SshClient? clientForHost(String hostId) {
    final entry = _pool[hostId];
    if (entry?.phase != ConnPhase.connected) return null;
    return entry?.client;
  }

  Map<String, SshClient> connectedClientsSnapshot() => {
    for (final entry in _pool.entries)
      if (entry.value.phase == ConnPhase.connected &&
          entry.value.client != null)
        entry.key: entry.value.client!,
  };

  /// 把某条目投影成对外 state，并带上整池的 connectedIds
  void _publish(_ConnEntry entry) {
    state = ConnState(
      phase: entry.phase,
      host: entry.host,
      error: entry.error,
      client: entry.client,
      connectedIds: connectedIds,
      pendingHostKey: entry.pendingHostKey,
    );
  }

  /// 连接到指定主机：
  /// - 已在池中且已连 → 直接切为当前（不重连）
  /// - 否则新建连接，必要时按 LRU 踢掉最久未用的一台
  Future<void> connect(Host host) {
    final inFlight = _connectOperations[host.id];
    if (inFlight != null) return inFlight;

    late final Future<void> operation;
    operation = _connectOnce(host).whenComplete(() {
      if (identical(_connectOperations[host.id], operation)) {
        _connectOperations.remove(host.id);
      }
    });
    _connectOperations[host.id] = operation;
    return operation;
  }

  Future<void> _connectOnce(Host host) async {
    final existing = _pool[host.id];
    if (existing != null && existing.phase == ConnPhase.connected) {
      // 保活连接只保留极短的进入态，让用户看清连接对象，不拖慢返回工作台。
      _currentId = host.id;
      state = ConnState(
        phase: ConnPhase.connecting,
        host: existing.host,
        connectedIds: connectedIds,
      );
      await Future<void>.delayed(kConnectionTransitionDuration);
      _select(host.id);
      return;
    }

    // 新连接前先腾位置（不含正在连/将要连的这台）
    _evictIfNeeded(excludeId: host.id);

    final entry = _ConnEntry(host: host, phase: ConnPhase.connecting);
    _pool[host.id] = entry;
    _currentId = host.id;
    _publish(entry); // connecting

    try {
      final visualStart = DateTime.now();
      final client = SshClient();
      // 优先密钥认证：主机指定了 keyId 且密钥仍存在则取私钥材料，否则回退密码
      String password = '';
      String? pem;
      String? passphrase;
      if (host.keyId != null) {
        final mat = getKeyMaterial(host.keyId!);
        if (mat != null) {
          pem = mat.pem;
          passphrase = mat.passphrase;
        }
      }
      // 没有可用私钥时才解密密码（密钥认证失败也保留密码兜底）
      password = decrypt(host.passwordEnc) ?? '';
      await client.connect(
        host.host,
        host.port,
        host.user,
        password,
        privateKeyPem: pem,
        passphrase: passphrase,
        expectedHostKeyType: host.hostKeyType,
        expectedHostKeyFingerprint: host.hostKeyFingerprint,
      );
      // 用户可能在握手期间删除/断开了这台主机；迟到连接不得重新入池。
      if (!identical(_pool[host.id], entry)) {
        client.close();
        return;
      }
      // 只为主页保留半秒左右的状态反馈；慢网络不会额外等待。
      final elapsed = DateTime.now().difference(visualStart);
      if (elapsed < kConnectionTransitionDuration) {
        await Future<void>.delayed(kConnectionTransitionDuration - elapsed);
      }
      entry
        ..client = client
        ..phase = ConnPhase.connected
        ..error = null
        ..pendingHostKey = null
        ..lastUsed = DateTime.now();
    } on HostKeyNotTrustedException catch (e) {
      entry
        ..phase = ConnPhase.error
        ..error = e.toString()
        ..pendingHostKey = e.challenge;
    } on HostKeyMismatchException catch (e) {
      entry
        ..phase = ConnPhase.error
        ..error =
            '${e.toString()}\n已保存：${e.expectedFingerprint}\n'
            '当前收到：${e.challenge.fingerprint}'
        ..pendingHostKey = null;
    } catch (e) {
      entry
        ..phase = ConnPhase.error
        ..error = e.toString()
        ..pendingHostKey = null;
    }
    // 连接期间用户可能已切到别的主机，只在仍停留此主机时刷新对外 state
    if (_currentId == host.id) _publish(entry);
  }

  /// 用户核对首次连接指纹后保存信任并重新连接。
  Future<void> trustPendingHostKey() async {
    final challenge = state.pendingHostKey;
    final host = state.host;
    if (challenge == null || host == null) {
      throw StateError('当前没有待确认的 SSH 主机指纹');
    }
    final trusted = ref
        .read(configProvider.notifier)
        .trustHost(host.id, challenge.type, challenge.fingerprint);
    _pool.remove(host.id)?.client?.close();
    await connect(trusted);
  }

  /// 切换当前展示主机（点击左栏已连接的主机时）
  void _select(String hostId) {
    final entry = _pool[hostId];
    if (entry == null) return;
    _currentId = hostId;
    entry.lastUsed = DateTime.now();
    _publish(entry);
  }

  /// 公开的切换入口：已在池中就切过去并返回 true；否则返回 false（调用方去 connect）
  bool switchTo(String hostId) {
    if (_pool.containsKey(hostId)) {
      _select(hostId);
      return true;
    }
    return false;
  }

  /// LRU 腾位：池满时踢掉最久未用、且 AI 任务不在跑、且非当前主机的一台
  void _evictIfNeeded({String? excludeId}) {
    while (_pool.length >= kMaxLiveConns) {
      final candidates =
          _pool.entries
              .where(
                (e) =>
                    e.key != excludeId &&
                    e.key != _currentId &&
                    !(isHostBusy?.call(e.key) ?? false),
              )
              .toList()
            ..sort((a, b) => a.value.lastUsed.compareTo(b.value.lastUsed));
      if (candidates.isEmpty) break; // 没有可踢的（都在忙或就剩当前），放弃腾位
      final victim = candidates.first;
      victim.value.client?.close();
      _pool.remove(victim.key);
    }
  }

  /// 主动断开当前主机，从池移除，并切到池中另一台（若有）
  void disconnect() {
    final id = _currentId;
    if (id == null) return;
    _pool[id]?.client?.close();
    _pool.remove(id);
    // 切到剩下里最近用过的一台，没有则回到空态
    if (_pool.isEmpty) {
      _currentId = null;
      state = const ConnState();
    } else {
      final next = _pool.entries.reduce(
        (a, b) => a.value.lastUsed.isAfter(b.value.lastUsed) ? a : b,
      );
      _select(next.key);
    }
  }

  /// 主动断开当前主机并退出工作状态。
  ///
  /// 与 [disconnect] 不同：即使连接池还有其他主机，也不会自动切换过去，而是明确
  /// 回到首页；其他已保活连接仍可从左栏再次选择，避免无意中关闭不相关会话。
  void disconnectAndReturnHome() {
    final id = _currentId;
    if (id != null) {
      _pool[id]?.client?.close();
      _pool.remove(id);
    }
    _currentId = null;
    state = ConnState(connectedIds: connectedIds);
  }
}

final connectionProvider = NotifierProvider<ConnectionNotifier, ConnState>(
  ConnectionNotifier.new,
);
