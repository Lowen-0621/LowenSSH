import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../core/cluster.dart';
import '../core/config.dart';
import '../core/chat_store.dart';

/// 应用配置 Notifier —— 加载/增删主机/改 LLM，变更后刷新依赖此 provider 的 UI
class ConfigNotifier extends Notifier<AppConfig> {
  @override
  AppConfig build() => loadConfig();

  /// 新增主机（密码加密落库），返回新建主机
  Host addHostEntry({
    String? alias,
    required String host,
    int port = 22,
    String user = 'root',
    String? password,
    String? keyId,
  }) {
    final h = addHost(
      alias: alias,
      host: host,
      port: port,
      user: user,
      password: password,
      keyId: keyId,
    );
    state = loadConfig(); // 刷新
    return h;
  }

  /// 删除主机（连同其对话存档一起清理）
  void deleteHost(String id) {
    removeHost(id);
    deleteChat(id); // 清理落盘的对话历史
    state = loadConfig();
  }

  /// 更新某供应商的配置（apiKey/model/baseURL）
  void updateProvider(
    String id, {
    String? apiKey,
    String? model,
    String? baseURL,
  }) {
    final cfg = loadConfig();
    final providers = cfg.providers
        .map(
          (p) => p.id == id
              ? p.copyWith(apiKey: apiKey, model: model, baseURL: baseURL)
              : p,
        )
        .toList();
    saveConfig(cfg.copyWith(providers: providers));
    state = loadConfig();
  }

  /// 切换当前激活的供应商
  void setActiveProvider(String id) {
    final cfg = loadConfig();
    saveConfig(cfg.copyWith(activeProviderId: id));
    state = loadConfig();
  }

  /// 重新从盘加载（密钥库变更后，主机的 keyId 引用可能被清，需同步刷新）
  void reload() => state = loadConfig();

  /// 保存首次人工核对通过的 SSH 服务端指纹。
  Host trustHost(String hostId, String type, String fingerprint) {
    final host = trustHostKey(hostId, type, fingerprint);
    state = loadConfig();
    return host;
  }

  /// 主机合法换 Key 时由用户显式清除，下一次连接重新显示指纹。
  void resetHostTrust(String hostId) {
    clearHostKeyTrust(hostId);
    state = loadConfig();
  }

  ClusterDefinition addClusterEntry({
    required String name,
    String environment = 'lab',
    required List<ClusterNode> nodes,
    List<ServiceDependency> dependencies = const [],
    int maxParallelism = 3,
    int canaryCount = 1,
  }) {
    final cluster = addCluster(
      name: name,
      environment: environment,
      nodes: nodes,
      dependencies: dependencies,
      maxParallelism: maxParallelism,
      canaryCount: canaryCount,
    );
    state = loadConfig();
    return cluster;
  }

  void updateClusterEntry(ClusterDefinition cluster) {
    updateCluster(cluster);
    state = loadConfig();
  }

  void deleteCluster(String clusterId) {
    removeCluster(clusterId);
    state = loadConfig();
  }
}

final configProvider = NotifierProvider<ConfigNotifier, AppConfig>(
  ConfigNotifier.new,
);

/// 主机列表 provider（派生）
final hostsProvider = Provider<List<Host>>((ref) {
  return ref.watch(configProvider).hosts;
});

final clustersProvider = Provider<List<ClusterDefinition>>((ref) {
  return ref.watch(configProvider).clusters;
});
