import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/cluster.dart';
import '../core/config.dart';
import '../state/config_provider.dart';
import '../theme.dart';

Future<ClusterDefinition?> showCreateClusterDialog(
  BuildContext context,
  WidgetRef ref,
) => showDialog<ClusterDefinition>(
  context: context,
  barrierDismissible: false,
  builder: (_) => const _CreateClusterDialog(),
);

class _CreateClusterDialog extends ConsumerStatefulWidget {
  const _CreateClusterDialog();

  @override
  ConsumerState<_CreateClusterDialog> createState() =>
      _CreateClusterDialogState();
}

class _CreateClusterDialogState extends ConsumerState<_CreateClusterDialog> {
  final _name = TextEditingController();
  final Set<String> _selected = {};
  final Map<String, String> _roles = {};
  final Map<String, TextEditingController> _services = {};
  String _environment = 'lab';
  int _maxParallelism = 3;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    for (final controller in _services.values) {
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hosts = ref.watch(hostsProvider);
    for (final host in hosts) {
      _roles.putIfAbsent(host.id, () => 'worker');
      _services.putIfAbsent(host.id, TextEditingController.new);
    }

    return Dialog(
      backgroundColor: AppColors.mantle,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.large),
        side: BorderSide(color: AppColors.surface0),
      ),
      child: SizedBox(
        width: 720,
        height: 620,
        child: Column(
          children: [
            _header(context),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 22, 24, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: _textField(_name, '集群名称', '支付生产集群')),
                        const SizedBox(width: 16),
                        SizedBox(
                          width: 170,
                          child: _selectField(
                            label: '环境',
                            value: _environment,
                            values: const ['lab', 'staging', 'production'],
                            onChanged: (value) =>
                                setState(() => _environment = value),
                          ),
                        ),
                        const SizedBox(width: 16),
                        SizedBox(
                          width: 130,
                          child: _selectField<int>(
                            label: '最大并发',
                            value: _maxParallelism,
                            values: List.generate(10, (index) => index + 1),
                            onChanged: (value) =>
                                setState(() => _maxParallelism = value),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Text(
                      '节点与职责',
                      style: TextStyle(
                        color: AppColors.text,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '选择已有主机，并声明它在该集群中的角色与服务。凭据不会复制到集群配置。',
                      style: TextStyle(
                        color: AppColors.subtext,
                        fontSize: 11.5,
                        height: 1.45,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (hosts.isEmpty)
                      _emptyHosts()
                    else
                      for (final host in hosts) _hostRow(host),
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _error!,
                        style: TextStyle(color: AppColors.red, fontSize: 12),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            _footer(context, hosts),
          ],
        ),
      ),
    );
  }

  Widget _header(BuildContext context) => Container(
    height: 66,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: AppColors.surface0)),
    ),
    child: Row(
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: AppColors.sapphire.withValues(alpha: .12),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(Icons.hub_outlined, size: 17, color: AppColors.sapphire),
        ),
        const SizedBox(width: 11),
        Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '新建 ProofOps 集群',
              style: TextStyle(
                color: AppColors.text,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              'SSH-only · 不安装节点 Agent',
              style: TextStyle(color: AppColors.overlay, fontSize: 10.5),
            ),
          ],
        ),
        const Spacer(),
        IconButton(
          onPressed: () => Navigator.pop(context),
          icon: Icon(Icons.close_rounded, color: AppColors.subtext),
        ),
      ],
    ),
  );

  Widget _footer(BuildContext context, List<Host> hosts) => Container(
    height: 70,
    padding: const EdgeInsets.symmetric(horizontal: 24),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: AppColors.surface0)),
    ),
    child: Row(
      children: [
        Text(
          '已选择 ${_selected.length}/${hosts.length} 节点',
          style: TextStyle(color: AppColors.subtext, fontSize: 11.5),
        ),
        const Spacer(),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text('取消', style: TextStyle(color: AppColors.subtext)),
        ),
        const SizedBox(width: 8),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.text,
            foregroundColor: AppColors.mantle,
          ),
          onPressed: () => _save(context, hosts),
          child: const Text('创建集群'),
        ),
      ],
    ),
  );

  Widget _hostRow(Host host) {
    final selected = _selected.contains(host.id);
    final display = host.alias?.isNotEmpty == true ? host.alias! : host.host;
    return AnimatedContainer(
      duration: AppMotion.switcher,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: selected
            ? AppColors.sapphire.withValues(alpha: .055)
            : AppColors.base,
        borderRadius: BorderRadius.circular(AppRadius.small),
        border: Border.all(
          color: selected ? AppColors.sapphire : AppColors.surface0,
        ),
      ),
      child: Row(
        children: [
          Checkbox(
            value: selected,
            onChanged: (value) => setState(() {
              if (value == true) {
                _selected.add(host.id);
              } else {
                _selected.remove(host.id);
              }
            }),
          ),
          SizedBox(
            width: 155,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  display,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.text,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '${host.user}@${host.host}:${host.port}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: AppColors.overlay,
                    fontSize: 10.5,
                    fontFamily: kMonoFont,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 120,
            child: _compactDropdown<String>(
              value: _roles[host.id]!,
              values: const ['worker', 'web', 'api', 'db', 'cache'],
              onChanged: selected
                  ? (value) => setState(() => _roles[host.id] = value)
                  : null,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: TextField(
              controller: _services[host.id],
              enabled: selected,
              style: TextStyle(color: AppColors.text, fontSize: 11.5),
              decoration: InputDecoration(
                isDense: true,
                hintText: '服务，逗号分隔：nginx, api',
                hintStyle: TextStyle(color: AppColors.overlay, fontSize: 11),
                filled: true,
                fillColor: AppColors.mantle,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: AppColors.surface0),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: AppColors.surface0),
                ),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 9,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _emptyHosts() => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(24),
    decoration: BoxDecoration(
      color: AppColors.base,
      borderRadius: BorderRadius.circular(AppRadius.small),
      border: Border.all(color: AppColors.surface0),
    ),
    child: Text(
      '主机簿为空。请先关闭窗口并从左侧添加至少一台主机。',
      textAlign: TextAlign.center,
      style: TextStyle(color: AppColors.subtext, fontSize: 12),
    ),
  );

  Widget _textField(
    TextEditingController controller,
    String label,
    String hint,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _fieldLabel(label),
      const SizedBox(height: 5),
      TextField(
        controller: controller,
        style: TextStyle(color: AppColors.text, fontSize: 12.5),
        decoration: _inputDecoration(hint),
      ),
    ],
  );

  Widget _selectField<T>({
    required String label,
    required T value,
    required List<T> values,
    required ValueChanged<T> onChanged,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _fieldLabel(label),
      const SizedBox(height: 5),
      _compactDropdown(value: value, values: values, onChanged: onChanged),
    ],
  );

  Widget _fieldLabel(String label) => Text(
    label,
    style: TextStyle(
      color: AppColors.subtext,
      fontSize: 10.5,
      fontWeight: FontWeight.w600,
    ),
  );

  InputDecoration _inputDecoration(String hint) => InputDecoration(
    isDense: true,
    hintText: hint,
    hintStyle: TextStyle(color: AppColors.overlay, fontSize: 11.5),
    filled: true,
    fillColor: AppColors.base,
    contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: AppColors.surface0),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: AppColors.surface0),
    ),
  );

  Widget _compactDropdown<T>({
    required T value,
    required List<T> values,
    ValueChanged<T>? onChanged,
  }) => DropdownButtonFormField<T>(
    initialValue: value,
    isDense: true,
    dropdownColor: AppColors.mantle,
    style: TextStyle(color: AppColors.text, fontSize: 11.5),
    decoration: _inputDecoration(''),
    items: [
      for (final item in values)
        DropdownMenuItem<T>(value: item, child: Text(item.toString())),
    ],
    onChanged: onChanged == null
        ? null
        : (value) {
            if (value != null) onChanged(value);
          },
  );

  void _save(BuildContext context, List<Host> hosts) {
    if (_name.text.trim().isEmpty) {
      setState(() => _error = '请输入集群名称');
      return;
    }
    if (_selected.isEmpty) {
      setState(() => _error = '至少选择一台主机');
      return;
    }
    final nodes = [
      for (final host in hosts)
        if (_selected.contains(host.id))
          ClusterNode(
            hostId: host.id,
            role: _roles[host.id]!,
            services: _services[host.id]!.text
                .split(',')
                .map((value) => value.trim())
                .where((value) => value.isNotEmpty)
                .toSet()
                .toList(),
          ),
    ];
    try {
      final cluster = ref
          .read(configProvider.notifier)
          .addClusterEntry(
            name: _name.text,
            environment: _environment,
            nodes: nodes,
            maxParallelism: _maxParallelism.clamp(1, nodes.length),
            canaryCount: 1,
          );
      Navigator.pop(context, cluster);
    } catch (error) {
      setState(() => _error = error.toString());
    }
  }
}
