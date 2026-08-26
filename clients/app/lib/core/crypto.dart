/// 密码加密工具 —— 主机密码落本地存储前用 AES-256-GCM 加密，绝不存明文。
/// 1:1 移植自 TS 版 crypto.ts（再上游 Java CryptoUtil），密文格式三端互通。
///
/// 密文格式：Base64( iv[12] + cipherText + authTag[16] )。
/// pointycastle 的 GCMBlockCipher 在 doFinal 输出尾部内联 authTag，与 Java 版布局一致，
/// 故密文可与 TS/Java 端互相解密。
///
/// 密钥来源：环境变量 XWSSH_CRYPTO_KEY；任意长度经 SHA-256 派生成 32 字节 AES-256 密钥。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pointycastle/export.dart';

const int _ivLen = 12; // GCM 推荐 12 字节 IV
const int _tagLen = 16; // 认证标签 16 字节（128 位）
const String _devDefaultKey = 'xwssh-dev-default-key-change-me';
const String _cipherV2Prefix = 'v2:';
const String _keychainDataKey = 'lowenssh.crypto.data-key.v2';

const FlutterSecureStorage _secureStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(
    accountName: 'cn.lowenssh.lowenssh',
    accessibility: KeychainAccessibility.unlocked_this_device,
    synchronizable: false,
    label: 'LowenSSH credential encryption key',
    // 本机 ad-hoc 签名无法声明 Keychain Sharing；使用默认登录 Keychain。
    // 仍由 macOS Keychain 加密保护，且不启用 iCloud 同步。
    usesDataProtectionKeychain: false,
  ),
);

Uint8List? _activeKey;

/// Keychain 初始化失败时使用显式异常阻止应用带不安全默认值启动。
class CryptoInitializationException implements Exception {
  final String message;
  final Object? cause;

  const CryptoInitializationException(this.message, [this.cause]);

  @override
  String toString() => message;
}

/// 任意密钥串经 SHA-256 派生成固定 32 字节
Uint8List _deriveKey(String raw) {
  final digest = SHA256Digest();
  return digest.process(Uint8List.fromList(utf8.encode(raw)));
}

Uint8List _resolveLegacyKey() {
  final raw = Platform.environment['XWSSH_CRYPTO_KEY'];
  if (raw == null || raw.trim().isEmpty) {
    // 只用于解密升级前的无版本密文，不再用于任何新写入。
    return _deriveKey(_devDefaultKey);
  }
  return _deriveKey(raw);
}

Uint8List _requireActiveKey() {
  final key = _activeKey;
  if (key == null) {
    throw StateError('凭据密钥尚未初始化，请先调用 initializeCrypto()');
  }
  return key;
}

/// 从系统安全存储加载数据密钥；首次启动生成随机 256-bit 密钥。
///
/// 环境变量只在 Keychain 尚无密钥时作为迁移种子，随后同样写入 Keychain，
/// 避免用户移除环境变量后新密文无法解密。任何安全存储错误都显式阻止启动。
Future<void> initializeCrypto({
  FlutterSecureStorage storage = _secureStorage,
  String? environmentKey,
}) async {
  try {
    final stored = await storage.read(key: _keychainDataKey);
    if (stored != null && stored.isNotEmpty) {
      final decoded = base64.decode(stored);
      if (decoded.length != 32) {
        throw const FormatException('Keychain 数据密钥长度不是 32 字节');
      }
      _activeKey = Uint8List.fromList(decoded);
      return;
    }

    final env = environmentKey ?? Platform.environment['XWSSH_CRYPTO_KEY'];
    final generated = env != null && env.trim().isNotEmpty
        ? _deriveKey(env)
        : _randomBytes(32);
    await storage.write(key: _keychainDataKey, value: base64.encode(generated));
    _activeKey = generated;
  } catch (e) {
    _activeKey = null;
    throw CryptoInitializationException('无法初始化系统安全存储，应用已停止加载凭据。', e);
  }
}

/// 测试专用：绕过平台 Keychain 注入确定性密钥。
void setCryptoKeyForTesting(String raw) {
  _activeKey = _deriveKey(raw);
}

/// 测试专用：模拟进程重启前清空内存密钥。
void resetCryptoForTesting() {
  _activeKey = null;
}

bool get isCryptoInitialized => _activeKey != null;

bool isLegacyCiphertext(String? encrypted) =>
    encrypted != null &&
    encrypted.isNotEmpty &&
    !encrypted.startsWith(_cipherV2Prefix);

/// 生成密码学安全的随机 IV（用 Dart 内置 Random.secure，简单可靠）
Uint8List _randomBytes(int len) {
  final rnd = Random.secure();
  final bytes = Uint8List(len);
  for (var i = 0; i < len; i++) {
    bytes[i] = rnd.nextInt(256);
  }
  return bytes;
}

/// 加密：明文 → Base64(iv + 密文 + tag)。空串返回 null。
String? encrypt(String? plain) {
  if (plain == null || plain.isEmpty) return null;
  final key = _requireActiveKey();
  final iv = _randomBytes(_ivLen);

  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      true,
      AEADParameters(KeyParameter(key), _tagLen * 8, iv, Uint8List(0)),
    );
  final ct = cipher.process(Uint8List.fromList(utf8.encode(plain)));
  // ct 尾部已内联 authTag，布局与 Java/TS 版对齐：iv + 密文 + tag
  final out = Uint8List(iv.length + ct.length)
    ..setRange(0, iv.length, iv)
    ..setRange(iv.length, iv.length + ct.length, ct);
  return '$_cipherV2Prefix${base64.encode(out)}';
}

/// 解密：Base64(iv + 密文 + tag) → 明文。空串返回 null。
String? decrypt(String? enc) {
  if (enc == null || enc.isEmpty) return null;
  final isV2 = enc.startsWith(_cipherV2Prefix);
  final key = isV2 ? _requireActiveKey() : _resolveLegacyKey();
  final payload = isV2 ? enc.substring(_cipherV2Prefix.length) : enc;
  final all = base64.decode(payload);
  if (all.length < _ivLen + _tagLen) {
    throw const FormatException('AES-GCM 密文长度不足');
  }
  final iv = all.sublist(0, _ivLen);
  // pointycastle 的 GCM 解密期望输入为 密文+tag 拼接，正好是 all 去掉头部 iv
  final ctWithTag = all.sublist(_ivLen);

  final cipher = GCMBlockCipher(AESEngine())
    ..init(
      false,
      AEADParameters(KeyParameter(key), _tagLen * 8, iv, Uint8List(0)),
    );
  final plain = cipher.process(Uint8List.fromList(ctWithTag));
  return utf8.decode(plain);
}

/// 将升级前的无版本密文迁移为 Keychain 数据密钥保护的 v2 密文。
String? migrateCiphertext(String? encrypted) {
  if (!isLegacyCiphertext(encrypted)) return encrypted;
  return encrypt(decrypt(encrypted));
}
