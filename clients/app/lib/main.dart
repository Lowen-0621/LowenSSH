import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'theme.dart';
import 'core/crypto.dart';
import 'core/lock_store.dart';
import 'state/agent_provider.dart';
import 'state/connection_provider.dart';
import 'state/settings_provider.dart';
import 'ui/app_shell.dart';
import 'ui/lock_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await initializeCrypto();
    runApp(const ProviderScope(child: LowenSshApp()));
  } catch (e) {
    runApp(_StartupFailureApp(message: e.toString()));
  }
}

class _StartupFailureApp extends StatelessWidget {
  const _StartupFailureApp({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildTheme(),
    home: Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.security_rounded, size: 42),
                const SizedBox(height: 18),
                const Text(
                  '安全存储初始化失败',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(height: 1.5),
                ),
                const SizedBox(height: 8),
                const Text(
                  '为避免使用不安全的默认密钥，LowenSSH 未加载主机凭据。请检查系统 Keychain 权限后重新启动。',
                  textAlign: TextAlign.center,
                  style: TextStyle(height: 1.5),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class LowenSshApp extends ConsumerStatefulWidget {
  const LowenSshApp({super.key});

  @override
  ConsumerState<LowenSshApp> createState() => _LowenSshAppState();
}

class _LowenSshAppState extends ConsumerState<LowenSshApp> {
  // 已设主密码时，启动需先解锁；未设则直接进入
  late bool _unlocked = !hasMasterPassword();

  @override
  void initState() {
    super.initState();
    // 连接池 LRU 踢人时跳过「AI 任务正在跑」的主机：注入查询回调，
    // 避免 connectionProvider 反向依赖 agentProvider。
    ref.read(connectionProvider.notifier).isHostBusy = (hostId) =>
        ref.read(agentProvider.notifier).isBusy(hostId);
  }

  @override
  Widget build(BuildContext context) {
    // 监听配色变化：themeId 变 → 重建 MaterialApp → buildTheme 读到新 AppColors
    ref.watch(settingsProvider.select((s) => s.themeId));
    return MaterialApp(
      title: 'LowenSSH',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      // 解锁后使用短淡入，避免进入工具时出现明显的页面缩放。
      home: AnimatedSwitcher(
        duration: AppMotion.page,
        switchInCurve: AppMotion.standard,
        switchOutCurve: Curves.easeIn,
        transitionBuilder: (child, anim) =>
            FadeTransition(opacity: anim, child: child),
        child: _unlocked
            ? const AppShell(key: ValueKey('shell'))
            : LockScreen(
                key: const ValueKey('lock'),
                onUnlocked: () => setState(() => _unlocked = true),
              ),
      ),
    );
  }
}
