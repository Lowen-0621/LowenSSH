import 'package:flutter_test/flutter_test.dart';
import 'package:lowenssh/core/cluster.dart';

void main() {
  group('集群领域模型', () {
    const cluster = ClusterDefinition(
      id: 'cluster-1',
      name: '支付生产集群',
      environment: 'production',
      maxParallelism: 2,
      canaryCount: 1,
      nodes: [
        ClusterNode(
          hostId: 'web-1',
          role: 'web',
          labels: {'zone': 'a'},
          services: ['nginx'],
        ),
        ClusterNode(
          hostId: 'web-2',
          role: 'web',
          labels: {'zone': 'b'},
          services: ['nginx'],
        ),
        ClusterNode(hostId: 'db-1', role: 'db', services: ['postgresql']),
      ],
      dependencies: [
        ServiceDependency(fromService: 'nginx', toService: 'postgresql'),
      ],
    );

    test('JSON 往返保留节点、标签和依赖', () {
      final round = ClusterDefinition.fromJson(cluster.toJson());
      expect(round.name, cluster.name);
      expect(round.nodes.length, 3);
      expect(round.nodes.first.labels['zone'], 'a');
      expect(round.dependencies.single.toService, 'postgresql');
      expect(round.maxParallelism, 2);
    });

    test('按角色和标签稳定选择节点', () {
      expect(cluster.selectHostIds(roles: {'web'}), ['web-1', 'web-2']);
      expect(cluster.selectHostIds(labels: {'zone': 'b'}), ['web-2']);
    });

    test('拒绝未知主机、重复节点和越界金丝雀', () {
      const invalid = ClusterDefinition(
        id: 'bad',
        name: 'bad',
        canaryCount: 3,
        nodes: [
          ClusterNode(hostId: 'known'),
          ClusterNode(hostId: 'known'),
        ],
      );
      final result = validateCluster(invalid, {'known'});
      expect(result.isValid, false);
      expect(result.errors.any((e) => e.contains('重复')), true);
      expect(result.errors.any((e) => e.contains('canaryCount')), true);

      final unknown = validateCluster(
        const ClusterDefinition(
          id: 'unknown',
          name: 'unknown',
          nodes: [ClusterNode(hostId: 'missing')],
        ),
        {'known'},
      );
      expect(unknown.errors.single, contains('不存在'));
    });
  });
}
