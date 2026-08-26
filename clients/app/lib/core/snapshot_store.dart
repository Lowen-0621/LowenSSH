import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'crypto.dart';

class ConfigSnapshot {
  final String id;
  final String hostId;
  final String remotePath;
  final String contentHash;
  final Uint8List bytes;
  final int? permissions;
  final DateTime createdAt;

  const ConfigSnapshot({
    required this.id,
    required this.hostId,
    required this.remotePath,
    required this.contentHash,
    required this.bytes,
    this.permissions,
    required this.createdAt,
  });
}

class ConfigSnapshotStore {
  final Directory directory;

  ConfigSnapshotStore(this.directory);

  ConfigSnapshot save({
    required String id,
    required String hostId,
    required String remotePath,
    required Uint8List bytes,
    int? permissions,
    DateTime? createdAt,
  }) {
    _validateId(id, 'snapshotId');
    _validateId(hostId, 'hostId');
    if (!remotePath.startsWith('/') || remotePath.contains('\u0000')) {
      throw ArgumentError.value(remotePath, 'remotePath', '必须是无 NUL 的绝对路径');
    }
    if (bytes.length > 256 * 1024) {
      throw ArgumentError.value(bytes.length, 'bytes', '快照超过 256 KiB');
    }
    final hash = sha256Bytes(bytes);
    final existing = load(id);
    if (existing != null) {
      if (existing.hostId != hostId ||
          existing.remotePath != remotePath ||
          existing.contentHash != hash) {
        throw StateError('快照 ID 已被不同内容占用');
      }
      return existing;
    }

    if (!directory.existsSync()) directory.createSync(recursive: true);
    final timestamp = (createdAt ?? DateTime.now()).toUtc();
    final json = {
      'id': id,
      'hostId': hostId,
      'remotePath': remotePath,
      'contentHash': hash,
      'contentEnc': encrypt(base64.encode(bytes)),
      'permissions': permissions,
      'createdAt': timestamp.toIso8601String(),
    };
    final file = File('${directory.path}/$id.json');
    final temporary = File('${file.path}.tmp');
    temporary.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(json),
      flush: true,
    );
    temporary.renameSync(file.path);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', file.path]);
      } catch (_) {}
    }
    return ConfigSnapshot(
      id: id,
      hostId: hostId,
      remotePath: remotePath,
      contentHash: hash,
      bytes: bytes,
      permissions: permissions,
      createdAt: timestamp,
    );
  }

  ConfigSnapshot? load(String id) {
    _validateId(id, 'snapshotId');
    final file = File('${directory.path}/$id.json');
    if (!file.existsSync()) return null;
    final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final encoded = decrypt(json['contentEnc'] as String);
    if (encoded == null) throw StateError('快照密文为空');
    final bytes = Uint8List.fromList(base64.decode(encoded));
    final expectedHash = json['contentHash'] as String;
    if (sha256Bytes(bytes) != expectedHash) {
      throw StateError('快照完整性校验失败');
    }
    return ConfigSnapshot(
      id: json['id'] as String,
      hostId: json['hostId'] as String,
      remotePath: json['remotePath'] as String,
      contentHash: expectedHash,
      bytes: bytes,
      permissions: (json['permissions'] as num?)?.toInt(),
      createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
    );
  }

  static void _validateId(String value, String name) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value)) {
      throw ArgumentError.value(value, name, '格式不合法');
    }
  }
}

String sha256Bytes(List<int> bytes) {
  final digest = SHA256Digest().process(Uint8List.fromList(bytes));
  return digest.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
}
