import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/evidence.dart';
import 'package:lowenssh/core/probes.dart';

void main() {
  group('Typed Evidence Graph', () {
    test('规范 JSON 哈希不受 Map 插入顺序影响', () {
      final first = canonicalSha256({
        'b': 2,
        'a': {'y': 2, 'x': 1},
      });
      final second = canonicalSha256({
        'a': {'x': 1, 'y': 2},
        'b': 2,
      });
      expect(first, second);
    });

    test('ProbeObservation 转为带溯源和有限摘要的证据', () {
      final raw = List.filled(5000, 'x').join();
      final observation = ProbeObservation(
        hostId: 'h1',
        kind: ProbeKind.recentLog,
        status: ProbeStatus.succeeded,
        startedAt: DateTime.utc(2026, 8, 20, 1),
        duration: const Duration(milliseconds: 12),
        data: const {'path': '/var/log/app.log'},
        raw: raw,
      );
      final first = EvidenceNode.fromProbe('incident-1', observation);
      final second = EvidenceNode.fromProbe('incident-1', observation);

      expect(first.id, second.id);
      expect(first.contentHash, second.contentHash);
      expect(first.source, 'probe:recentLog');
      expect(first.excerpt.length, 4096);
      expect(first.truncated, true);
      expect(first.data['durationMs'], 12);
    });

    test('关系必须引用图内节点且不可重复', () {
      final graph = EvidenceGraph(incidentId: 'incident-1');
      final probe = EvidenceNode(
        id: 'probe',
        incidentId: 'incident-1',
        kind: EvidenceKind.probe,
        label: 'probe',
        hostId: 'h1',
        observedAt: DateTime.utc(2026),
        source: 'test',
        contentHash: canonicalSha256('probe'),
      );
      final hypothesis = EvidenceNode(
        id: 'hypothesis',
        incidentId: 'incident-1',
        kind: EvidenceKind.hypothesis,
        label: 'hypothesis',
        observedAt: DateTime.utc(2026),
        source: 'test',
        contentHash: canonicalSha256('hypothesis'),
      );
      graph
        ..addNode(probe)
        ..addNode(hypothesis)
        ..addEdge(
          const EvidenceEdge(
            fromId: 'probe',
            toId: 'hypothesis',
            relation: EvidenceRelation.supports,
          ),
        )
        ..addEdge(
          const EvidenceEdge(
            fromId: 'probe',
            toId: 'hypothesis',
            relation: EvidenceRelation.supports,
          ),
        );

      expect(graph.edges.length, 1);
      expect(
        graph.relatedTo('hypothesis', relation: EvidenceRelation.supports),
        [probe],
      );
      expect(
        () => graph.addEdge(
          const EvidenceEdge(
            fromId: 'missing',
            toId: 'hypothesis',
            relation: EvidenceRelation.supports,
          ),
        ),
        throwsArgumentError,
      );
    });

    test('证据图可原子持久化并恢复', () {
      final directory = Directory.systemTemp.createTempSync('evidence-test-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final graph = EvidenceGraph(incidentId: 'incident-1')
        ..addNode(
          EvidenceNode(
            id: 'node-1',
            incidentId: 'incident-1',
            kind: EvidenceKind.metric,
            label: 'load',
            observedAt: DateTime.utc(2026),
            source: 'test',
            contentHash: canonicalSha256({'load': 1}),
            data: const {'load': 1},
          ),
        );
      final store = EvidenceStore(directory)..save(graph);
      final restored = store.load('incident-1');

      expect(restored, isNotNull);
      expect(restored!.nodes.single.data['load'], 1);
      expect(File('${directory.path}/incident-1.json.tmp').existsSync(), false);
      expect(() => store.load('../escape'), throwsArgumentError);
    });
  });
}
