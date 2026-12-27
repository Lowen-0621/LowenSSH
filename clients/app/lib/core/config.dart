/// 本地配置 —— 主机簿 + GLM 接入设置，存 ~/.lowenssh/config.json。
/// 1:1 移植自 TS 版 config.ts，配置文件格式与终端端一致（两端可共享同一份）。
///
/// 内置版（不依赖后端）的持久化层：替代 Java 版的 MySQL t_host。
/// 主机密码用 AES-GCM 加密后存 passwordEnc 字段，绝不存明文（复用 crypto.dart）。
/// 配置文件权限设为 600，只有属主可读写。
library;

import 'dart:convert';
import 'dart:io';
import 'package:uuid/uuid.dart';
import 'cluster.dart';
import 'crypto.dart';

/// 一台主机的连接信息
class Host {
  final String id;
  final String? alias;
  final String host;
  final int port;
  final String user;

  /// AES-GCM 加密后的密码；未存密码则为 null
  final String? passwordEnc;

  /// 指定用哪把密钥认证（SshKey.id）；为 null 走密码认证
  final String? keyId;

  /// 首次人工确认后保存的 SSH 服务端身份。
  final String? hostKeyType;
  final String? hostKeyFingerprint;

  const Host({
    required this.id,
    this.alias,
    required this.host,
    this.port = 22,
    this.user = 'root',
    this.passwordEnc,
    this.keyId,
    this.hostKeyType,
    this.hostKeyFingerprint,
  });

  factory Host.fromJson(Map<String, dynamic> j) => Host(
    id: j['id'] as String,
    alias: j['alias'] as String?,
    host: j['host'] as String,
    port: (j['port'] as num?)?.toInt() ?? 22,
    user: j['user'] as String? ?? 'root',
    passwordEnc: j['passwordEnc'] as String?,
    keyId: j['keyId'] as String?,
    hostKeyType: j['hostKeyType'] as String?,
    hostKeyFingerprint: j['hostKeyFingerprint'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    if (alias != null) 'alias': alias,
    'host': host,
    'port': port,
    'user': user,
    if (passwordEnc != null) 'passwordEnc': passwordEnc,
    if (keyId != null) 'keyId': keyId,
    if (hostKeyType != null) 'hostKeyType': hostKeyType,
    if (hostKeyFingerprint != null) 'hostKeyFingerprint': hostKeyFingerprint,
  };

  Host copyWith({
    String? alias,
    String? host,
    int? port,
    String? user,
    String? passwordEnc,
    String? keyId,
    String? hostKeyType,
    String? hostKeyFingerprint,
    bool clearHostKey = false,
  }) => Host(
    id: id,
    alias: alias ?? this.alias,
    host: host ?? this.host,
    port: port ?? this.port,
    user: user ?? this.user,
    passwordEnc: passwordEnc ?? this.passwordEnc,
    keyId: keyId ?? this.keyId,
    hostKeyType: clearHostKey ? null : (hostKeyType ?? this.hostKeyType),
    hostKeyFingerprint: clearHostKey
        ? null
        : (hostKeyFingerprint ?? this.hostKeyFingerprint),
  );
}

/// 一把 SSH 私钥。私钥 PEM 与可选 passphrase 均经 AES-GCM 加密落盘，绝不存明文。
class SshKey {
  final String id;
  final String name; //          展示名
  final String privateKeyEnc; // 加密后的 PEM 私钥
  final String? passphraseEnc; // 加密后的 passphrase（私钥无加密则为 null）

  const SshKey({
    required this.id,
    required this.name,
    required this.privateKeyEnc,
    this.passphraseEnc,
  });

  factory SshKey.fromJson(Map<String, dynamic> j) => SshKey(
    id: j['id'] as String,
    name: j['name'] as String? ?? '未命名密钥',
    privateKeyEnc: j['privateKeyEnc'] as String,
    passphraseEnc: j['passphraseEnc'] as String?,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'privateKeyEnc': privateKeyEnc,
    if (passphraseEnc != null) 'passphraseEnc': passphraseEnc,
  };
}

/// GLM/OpenAI 兼容接入设置
class LlmConfig {
  final String baseURL;
  final String apiKey;
  final String model;

  const LlmConfig({
    required this.baseURL,
    required this.apiKey,
    required this.model,
  });

  factory LlmConfig.fromJson(Map<String, dynamic> j) => LlmConfig(
    baseURL: j['baseURL'] as String? ?? _defaultLlm.baseURL,
    apiKey: j['apiKey'] as String? ?? '',
    model: j['model'] as String? ?? _defaultLlm.model,
  );

  Map<String, dynamic> toJson() => {
    'baseURL': baseURL,
    'apiKey': apiKey,
    'model': model,
  };

  LlmConfig copyWith({String? baseURL, String? apiKey, String? model}) =>
      LlmConfig(
        baseURL: baseURL ?? this.baseURL,
        apiKey: apiKey ?? this.apiKey,
        model: model ?? this.model,
      );
}

/// 一家大模型供应商的配置。id 固定，
/// name/baseURL/model 有内置默认值，apiKey 由用户填。
class LlmProvider {
  final String id;
  final String name;
  final String baseURL;
  final String apiKey;
  final String model;

  const LlmProvider({
    required this.id,
    required this.name,
    required this.baseURL,
    this.apiKey = '',
    required this.model,
  });

  /// 是否已配置（填了 apiKey）
  bool get configured => apiKey.trim().isNotEmpty;

  /// 转成 GlmClient 用的 LlmConfig
  LlmConfig toLlmConfig() =>
      LlmConfig(baseURL: baseURL, apiKey: apiKey, model: model);

  factory LlmProvider.fromJson(Map<String, dynamic> j) => LlmProvider(
    id: j['id'] as String,
    name: j['name'] as String? ?? j['id'] as String,
    baseURL: j['baseURL'] as String? ?? '',
    apiKey: j['apiKeyEnc'] != null
        ? decrypt(j['apiKeyEnc'] as String) ?? ''
        : j['apiKey'] as String? ?? '',
    model: j['model'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'baseURL': baseURL,
    if (apiKey.isNotEmpty) 'apiKeyEnc': encrypt(apiKey),
    'model': model,
  };

  LlmProvider copyWith({String? apiKey, String? model, String? baseURL}) =>
      LlmProvider(
        id: id,
        name: name,
        baseURL: baseURL ?? this.baseURL,
        apiKey: apiKey ?? this.apiKey,
        model: model ?? this.model,
      );
}

/// 内置供应商预设（apiKey 留空待填）。
const List<LlmProvider> defaultProviders = [
  LlmProvider(
    id: 'glm',
    name: 'GLM（智谱）',
    baseURL: 'https://open.bigmodel.cn/api/paas/v4',
    model: 'glm-4.6',
  ),
  LlmProvider(
    id: 'deepseek',
    name: 'DeepSeek',
    baseURL: 'https://api.deepseek.com',
    model: 'deepseek-chat',
  ),
  LlmProvider(
    id: 'qwen',
    name: '通义千问',
    baseURL: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    model: 'qwen-plus',
  ),
  LlmProvider(
    id: 'gpt',
    name: 'OpenAI GPT',
    baseURL: 'https://api.openai.com/v1',
    model: 'gpt-4o',
  ),
  LlmProvider(
    id: 'claude',
    name: 'Claude',
    baseURL: 'https://api.anthropic.com/v1',
    model: 'claude-sonnet-4-6',
  ),
  LlmProvider(
    id: 'ark-messages',
    name: '方舟 Messages',
    baseURL: 'https://ark.cn-beijing.volces.com/api/compatible',
    model: 'ep-20261216160224-fpd9g',
  ),
  LlmProvider(
    id: 'ark-responses',
    name: '方舟 Responses',
    baseURL: 'https://ark.cn-beijing.volces.com/api/v3',
    model: 'ep-20261216160224-fpd9g',
  ),
];

class AppConfig {
  final List<Host> hosts;
  final List<SshKey> keys;
  final List<ClusterDefinition> clusters;
  final List<LlmProvider> providers;
  final String activeProviderId;

  const AppConfig({
    required this.hosts,
    this.keys = const [],
    this.clusters = const [],
    this.providers = defaultProviders,
    this.activeProviderId = 'glm',
  });

  /// 当前激活的供应商（找不到回退第一个）
  LlmProvider get activeProvider => providers.firstWhere(
    (p) => p.id == activeProviderId,
    orElse: () =>
        providers.isNotEmpty ? providers.first : defaultProviders.first,
  );

  /// 当前激活供应商的 LlmConfig（给 GlmClient 用，调用方无需改）
  LlmConfig get llm => activeProvider.toLlmConfig();

  AppConfig copyWith({
    List<Host>? hosts,
    List<SshKey>? keys,
    List<ClusterDefinition>? clusters,
    List<LlmProvider>? providers,
    String? activeProviderId,
  }) => AppConfig(
    hosts: hosts ?? this.hosts,
    keys: keys ?? this.keys,
    clusters: clusters ?? this.clusters,
    providers: providers ?? this.providers,
    activeProviderId: activeProviderId ?? this.activeProviderId,
  );
}

/// 默认 LLM 设置：GLM。apiKey 留空，首次运行提示用户填或从环境变量读
const LlmConfig _defaultLlm = LlmConfig(
  baseURL: 'https://open.bigmodel.cn/api/paas/v4',
  apiKey: '',
  model: 'glm-4.6',
);

String get _configDir =>
    '${Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.'}/.lowenssh';
String get configFile => '$_configDir/config.json';

const _uuid = Uuid();

AppConfig _emptyConfig() => const AppConfig(hosts: []);

/// 合并供应商：以内置预设为基底，用文件里同 id 的配置覆盖（保留用户填的 key/model）。
/// 保证即使老配置缺供应商，列表也始终是完整的。
List<LlmProvider> _mergeProviders(List<LlmProvider> fromFile) {
  return defaultProviders.map((preset) {
    final saved = fromFile.where((p) => p.id == preset.id).firstOrNull;
    if (saved == null) return preset;
    // 用户填了什么就用什么，baseURL/model 为空时回退预设
    return preset.copyWith(
      apiKey: saved.apiKey,
      model: saved.model.isNotEmpty ? saved.model : preset.model,
      baseURL: saved.baseURL.isNotEmpty ? saved.baseURL : preset.baseURL,
    );
  }).toList();
}

/// 读配置；不存在则返回空配置。环境变量 GLM_API_KEY 优先覆盖 GLM 供应商的 apiKey。
AppConfig loadConfig() {
  AppConfig cfg;
  var needsSecretMigration = false;
  final file = File(configFile);
  if (!file.existsSync()) {
    cfg = _emptyConfig();
  } else {
    try {
      final raw = file.readAsStringSync();
      final parsed = jsonDecode(raw) as Map<String, dynamic>;
      final hosts = (parsed['hosts'] as List<dynamic>? ?? [])
          .map((e) => Host.fromJson(e as Map<String, dynamic>))
          .toList();
      final keys = (parsed['keys'] as List<dynamic>? ?? [])
          .map((e) => SshKey.fromJson(e as Map<String, dynamic>))
          .toList();
      final clusters = (parsed['clusters'] as List<dynamic>? ?? [])
          .map((e) => ClusterDefinition.fromJson(e as Map<String, dynamic>))
          .toList();
      // 新版：providers 列表 + activeProviderId
      List<LlmProvider> providers;
      String activeId;
      if (parsed['providers'] != null) {
        final providerJson = (parsed['providers'] as List<dynamic>)
            .cast<Map<String, dynamic>>();
        needsSecretMigration = providerJson.any(
          (p) =>
              p.containsKey('apiKey') ||
              isLegacyCiphertext(p['apiKeyEnc'] as String?),
        );
        final fromFile = providerJson.map(LlmProvider.fromJson).toList();
        providers = _mergeProviders(fromFile);
        activeId = parsed['activeProviderId'] as String? ?? 'glm';
      } else if (parsed['llm'] != null) {
        // 向后兼容：旧版单 llm 字段迁移成 glm 供应商
        final old = LlmConfig.fromJson(parsed['llm'] as Map<String, dynamic>);
        needsSecretMigration = old.apiKey.isNotEmpty;
        providers = defaultProviders
            .map(
              (p) => p.id == 'glm'
                  ? p.copyWith(
                      apiKey: old.apiKey,
                      model: old.model,
                      baseURL: old.baseURL,
                    )
                  : p,
            )
            .toList();
        activeId = 'glm';
      } else {
        providers = defaultProviders;
        activeId = 'glm';
      }
      cfg = AppConfig(
        hosts: hosts,
        keys: keys,
        clusters: clusters,
        providers: providers,
        activeProviderId: activeId,
      );

      if (isCryptoInitialized) {
        final migratedHosts = cfg.hosts.map((h) {
          final migrated = migrateCiphertext(h.passwordEnc);
          if (migrated != h.passwordEnc) needsSecretMigration = true;
          return Host(
            id: h.id,
            alias: h.alias,
            host: h.host,
            port: h.port,
            user: h.user,
            passwordEnc: migrated,
            keyId: h.keyId,
            hostKeyType: h.hostKeyType,
            hostKeyFingerprint: h.hostKeyFingerprint,
          );
        }).toList();
        final migratedKeys = cfg.keys.map((k) {
          final privateKey = migrateCiphertext(k.privateKeyEnc)!;
          final passphrase = migrateCiphertext(k.passphraseEnc);
          if (privateKey != k.privateKeyEnc || passphrase != k.passphraseEnc) {
            needsSecretMigration = true;
          }
          return SshKey(
            id: k.id,
            name: k.name,
            privateKeyEnc: privateKey,
            passphraseEnc: passphrase,
          );
        }).toList();
        cfg = cfg.copyWith(hosts: migratedHosts, keys: migratedKeys);
        if (needsSecretMigration) saveConfig(cfg);
      }
    } catch (_) {
      // 配置损坏不影响启动，退回空配置（用户可重新添加）
      cfg = _emptyConfig();
    }
  }
  // 环境变量优先：覆盖 GLM 供应商的 apiKey（不写回文件）
  final envKey = Platform.environment['GLM_API_KEY'];
  if (envKey != null && envKey.trim().isNotEmpty) {
    final providers = cfg.providers
        .map((p) => p.id == 'glm' ? p.copyWith(apiKey: envKey) : p)
        .toList();
    cfg = cfg.copyWith(providers: providers);
  }
  return cfg;
}

/// 生成可持久化 JSON；环境变量注入的 GLM Key 只存在于进程内存。
///
/// 该转换独立于文件系统，便于测试“修改其他配置时不会顺带落盘环境密钥”。
Map<String, dynamic> configJsonForPersistence(
  AppConfig cfg, {
  String? environmentGlmApiKey,
}) {
  final environmentKey = environmentGlmApiKey?.trim();
  return {
    'hosts': cfg.hosts.map((h) => h.toJson()).toList(),
    'keys': cfg.keys.map((k) => k.toJson()).toList(),
    'clusters': cfg.clusters.map((cluster) => cluster.toJson()).toList(),
    'providers': cfg.providers.map((provider) {
      final injectedByEnvironment =
          provider.id == 'glm' &&
          environmentKey != null &&
          environmentKey.isNotEmpty &&
          provider.apiKey == environmentKey;
      return injectedByEnvironment
          ? provider.copyWith(apiKey: '').toJson()
          : provider.toJson();
    }).toList(),
    'activeProviderId': cfg.activeProviderId,
  };
}

/// 写配置（权限 600）。环境变量注入的 apiKey 不会持久化。
void saveConfig(AppConfig cfg) {
  final dir = Directory(_configDir);
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  final json = const JsonEncoder.withIndent('  ').convert(
    configJsonForPersistence(
      cfg,
      environmentGlmApiKey: Platform.environment['GLM_API_KEY'],
    ),
  );
  final file = File(configFile);
  file.writeAsStringSync(json);
  // Windows 不支持 chmod，忽略异常
  try {
    if (!Platform.isWindows) {
      Process.runSync('chmod', ['600', configFile]);
    }
  } catch (_) {}
}

/// 新增主机：密码加密后落库，返回带 id 的 Host。
/// keyId 非空表示用密钥认证（此时通常不存密码）。
Host addHost({
  String? alias,
  required String host,
  int port = 22,
  String user = 'root',
  String? password,
  String? keyId,
}) {
  final cfg = loadConfig();
  final newHost = Host(
    id: _uuid.v4(),
    alias: alias,
    host: host,
    port: port,
    user: user,
    passwordEnc: (password != null && password.isNotEmpty)
        ? encrypt(password)
        : null,
    keyId: keyId,
  );
  final hosts = [...cfg.hosts, newHost];
  saveConfig(cfg.copyWith(hosts: hosts));
  return newHost;
}

/// 删除主机
void removeHost(String id) {
  final cfg = loadConfig();
  final hosts = cfg.hosts.where((h) => h.id != id).toList();
  final clusters = cfg.clusters
      .map(
        (cluster) => cluster.copyWith(
          nodes: cluster.nodes.where((node) => node.hostId != id).toList(),
        ),
      )
      .where((cluster) => cluster.nodes.isNotEmpty)
      .toList();
  saveConfig(cfg.copyWith(hosts: hosts, clusters: clusters));
}

/// 取某主机的明文密码（解密）；未存返回 null
String? getHostPassword(Host host) {
  if (host.passwordEnc == null) return null;
  return decrypt(host.passwordEnc);
}

/// 主机是否已存密码
bool hasPassword(Host host) => host.passwordEnc != null;

/// 新增密钥：私钥 PEM 与 passphrase 加密后落库，返回带 id 的 SshKey
SshKey addKey({
  required String name,
  required String privateKeyPem,
  String? passphrase,
}) {
  final cfg = loadConfig();
  final newKey = SshKey(
    id: _uuid.v4(),
    name: name,
    privateKeyEnc: encrypt(privateKeyPem)!,
    passphraseEnc: (passphrase != null && passphrase.isNotEmpty)
        ? encrypt(passphrase)
        : null,
  );
  final keys = [...cfg.keys, newKey];
  saveConfig(cfg.copyWith(keys: keys));
  return newKey;
}

/// 删除密钥。引用了该密钥的主机回退为「无认证」（keyId 置空），由用户重新配置。
void removeKey(String id) {
  final cfg = loadConfig();
  final keys = cfg.keys.where((k) => k.id != id).toList();
  // 解除引用：把 keyId 指向被删密钥的主机清掉 keyId
  final hosts = cfg.hosts
      .map(
        (h) => h.keyId == id
            ? Host(
                id: h.id,
                alias: h.alias,
                host: h.host,
                port: h.port,
                user: h.user,
                passwordEnc: h.passwordEnc,
                keyId: null,
                hostKeyType: h.hostKeyType,
                hostKeyFingerprint: h.hostKeyFingerprint,
              )
            : h,
      )
      .toList();
  saveConfig(cfg.copyWith(hosts: hosts, keys: keys));
}

/// 保存首次人工核对通过的 SSH 服务端指纹。
Host trustHostKey(String hostId, String type, String fingerprint) {
  final cfg = loadConfig();
  Host? updated;
  final hosts = cfg.hosts.map((h) {
    if (h.id != hostId) return h;
    updated = h.copyWith(
      hostKeyType: type.trim(),
      hostKeyFingerprint: fingerprint.trim(),
    );
    return updated!;
  }).toList();
  if (updated == null) throw StateError('找不到待信任主机: $hostId');
  saveConfig(cfg.copyWith(hosts: hosts));
  return updated!;
}

/// 显式清除旧指纹。主机 Key 合法轮换时必须由用户主动调用，不能自动覆盖。
void clearHostKeyTrust(String hostId) {
  final cfg = loadConfig();
  final hosts = cfg.hosts
      .map((h) => h.id == hostId ? h.copyWith(clearHostKey: true) : h)
      .toList();
  saveConfig(cfg.copyWith(hosts: hosts));
}

ClusterDefinition addCluster({
  required String name,
  String environment = 'lab',
  List<ClusterNode> nodes = const [],
  List<ServiceDependency> dependencies = const [],
  int maxParallelism = 3,
  int canaryCount = 1,
}) {
  final cfg = loadConfig();
  final cluster = ClusterDefinition(
    id: _uuid.v4(),
    name: name.trim(),
    environment: environment.trim().isEmpty ? 'lab' : environment.trim(),
    nodes: nodes,
    dependencies: dependencies,
    maxParallelism: maxParallelism,
    canaryCount: canaryCount,
  );
  final validation = validateCluster(
    cluster,
    cfg.hosts.map((h) => h.id).toSet(),
  );
  if (!validation.isValid) {
    throw ArgumentError(validation.errors.join('；'));
  }
  saveConfig(cfg.copyWith(clusters: [...cfg.clusters, cluster]));
  return cluster;
}

void updateCluster(ClusterDefinition cluster) {
  final cfg = loadConfig();
  final validation = validateCluster(
    cluster,
    cfg.hosts.map((h) => h.id).toSet(),
  );
  if (!validation.isValid) {
    throw ArgumentError(validation.errors.join('；'));
  }
  var found = false;
  final clusters = cfg.clusters.map((existing) {
    if (existing.id != cluster.id) return existing;
    found = true;
    return cluster;
  }).toList();
  if (!found) throw StateError('找不到集群: ${cluster.id}');
  saveConfig(cfg.copyWith(clusters: clusters));
}

void removeCluster(String clusterId) {
  final cfg = loadConfig();
  saveConfig(
    cfg.copyWith(
      clusters: cfg.clusters
          .where((cluster) => cluster.id != clusterId)
          .toList(),
    ),
  );
}

/// 取某把密钥的明文 PEM + passphrase（解密）。找不到返回 null。
({String pem, String? passphrase})? getKeyMaterial(String keyId) {
  final cfg = loadConfig();
  final key = cfg.keys.where((k) => k.id == keyId).firstOrNull;
  if (key == null) return null;
  final pem = decrypt(key.privateKeyEnc);
  if (pem == null) return null;
  return (
    pem: pem,
    passphrase: key.passphraseEnc != null ? decrypt(key.passphraseEnc) : null,
  );
}
