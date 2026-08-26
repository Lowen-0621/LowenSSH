import 'dart:async';

class OperationCancelledException implements Exception {
  final String message;

  const OperationCancelledException([this.message = '操作已取消']);

  @override
  String toString() => message;
}

/// 轻量取消令牌。注册监听会返回注销函数，避免已完成操作被长期引用。
class CancellationToken {
  bool _cancelled = false;
  final Set<void Function()> _listeners = {};

  bool get isCancelled => _cancelled;

  void throwIfCancelled() {
    if (_cancelled) throw const OperationCancelledException();
  }

  void Function() onCancel(void Function() listener) {
    if (_cancelled) {
      scheduleMicrotask(listener);
      return () {};
    }
    _listeners.add(listener);
    return () => _listeners.remove(listener);
  }

  void _cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final listeners = List<void Function()>.of(_listeners);
    _listeners.clear();
    for (final listener in listeners) {
      listener();
    }
  }
}

class CancellationController {
  final CancellationToken token = CancellationToken();

  void cancel() => token._cancel();
}
