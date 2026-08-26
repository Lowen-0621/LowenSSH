import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/crypto.dart';
import 'package:lowenssh/core/snapshot_store.dart';

void main() {
  group('加密配置快照', () {
    setUp(() => setCryptoKeyForTesting('snapshot-test-key'));

    test('内容加密落盘、哈希校验并可恢复权限', () {
      final directory = Directory.systemTemp.createTempSync('snapshot-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final store = ConfigSnapshotStore(directory);
      final bytes = Uint8List.fromList(utf8.encode('secret-config'));
      final saved = store.save(
        id: 'snapshot-1--host-1',
        hostId: 'host-1',
        remotePath: '/etc/app.conf',
        bytes: bytes,
        permissions: 0x1A4,
        createdAt: DateTime.utc(2026),
      );
      final raw = File(
        '${directory.path}/snapshot-1--host-1.json',
      ).readAsStringSync();
      final restored = store.load('snapshot-1--host-1');

      expect(raw, isNot(contains('secret-config')));
      expect(saved.contentHash, sha256Bytes(bytes));
      expect(restored!.bytes, bytes);
      expect(restored.permissions, 0x1A4);
      expect(restored.remotePath, '/etc/app.conf');
    });

    test('相同 ID 相同内容幂等，不同内容冲突', () {
      final directory = Directory.systemTemp.createTempSync('snapshot-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final store = ConfigSnapshotStore(directory);
      final first = store.save(
        id: 'snapshot-1--host-1',
        hostId: 'host-1',
        remotePath: '/etc/app.conf',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      final replay = store.save(
        id: 'snapshot-1--host-1',
        hostId: 'host-1',
        remotePath: '/etc/app.conf',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      expect(replay.contentHash, first.contentHash);
      expect(
        () => store.save(
          id: 'snapshot-1--host-1',
          hostId: 'host-1',
          remotePath: '/etc/app.conf',
          bytes: Uint8List.fromList([9]),
        ),
        throwsStateError,
      );
    });
  });
}
