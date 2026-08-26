import 'dart:convert';
import 'dart:io';

enum TransactionStatus {
  verified,
  approved,
  prechecking,
  canaryRunning,
  canaryValidating,
  batchRunning,
  postValidating,
  propagationStopped,
  compensating,
  succeeded,
  rolledBack,
  manualIntervention,
  cancelled,
}

enum HostActionStatus {
  pending,
  prechecking,
  executing,
  validating,
  succeeded,
  failed,
  compensating,
  compensated,
  compensationFailed,
  skipped,
  uncertain,
}

class HostActionRecord {
  final String actionId;
  final String hostId;
  HostActionStatus status;
  int attempts;
  String summary;
  String? error;
  DateTime updatedAt;

  HostActionRecord({
    required this.actionId,
    required this.hostId,
    this.status = HostActionStatus.pending,
    this.attempts = 0,
    this.summary = '',
    this.error,
    required this.updatedAt,
  });

  String get key => '$actionId@$hostId';

  factory HostActionRecord.fromJson(Map<String, dynamic> json) =>
      HostActionRecord(
        actionId: json['actionId'] as String,
        hostId: json['hostId'] as String,
        status: HostActionStatus.values.byName(json['status'] as String),
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
        summary: json['summary'] as String? ?? '',
        error: json['error'] as String?,
        updatedAt: DateTime.parse(json['updatedAt'] as String).toUtc(),
      );

  Map<String, dynamic> toJson() => {
    'actionId': actionId,
    'hostId': hostId,
    'status': status.name,
    'attempts': attempts,
    if (summary.isNotEmpty) 'summary': summary,
    if (error != null) 'error': error,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
  };
}

class TransactionEvent {
  final int sequence;
  final DateTime time;
  final String type;
  final String message;
  final String? actionId;
  final String? hostId;
  final Map<String, Object?> data;

  const TransactionEvent({
    required this.sequence,
    required this.time,
    required this.type,
    required this.message,
    this.actionId,
    this.hostId,
    this.data = const {},
  });

  factory TransactionEvent.fromJson(Map<String, dynamic> json) =>
      TransactionEvent(
        sequence: (json['sequence'] as num).toInt(),
        time: DateTime.parse(json['time'] as String).toUtc(),
        type: json['type'] as String,
        message: json['message'] as String,
        actionId: json['actionId'] as String?,
        hostId: json['hostId'] as String?,
        data: (json['data'] as Map<String, dynamic>? ?? const {})
            .cast<String, Object?>(),
      );

  Map<String, dynamic> toJson() => {
    'sequence': sequence,
    'time': time.toUtc().toIso8601String(),
    'type': type,
    'message': message,
    if (actionId != null) 'actionId': actionId,
    if (hostId != null) 'hostId': hostId,
    if (data.isNotEmpty) 'data': data,
  };
}

class TransactionRecord {
  static const int maxEvents = 5000;

  final String id;
  final String planId;
  final String planDigest;
  final String incidentId;
  final String clusterId;
  final DateTime createdAt;
  TransactionStatus status;
  DateTime updatedAt;
  String? approvedBy;
  DateTime? approvedAt;
  String? currentActionId;
  String? failureReason;
  final Map<String, HostActionRecord> steps;
  final List<String> completedForwardKeys;
  final List<TransactionEvent> events;

  TransactionRecord({
    required this.id,
    required this.planId,
    required this.planDigest,
    required this.incidentId,
    required this.clusterId,
    required this.createdAt,
    this.status = TransactionStatus.verified,
    DateTime? updatedAt,
    this.approvedBy,
    this.approvedAt,
    this.currentActionId,
    this.failureReason,
    Map<String, HostActionRecord>? steps,
    List<String>? completedForwardKeys,
    List<TransactionEvent>? events,
  }) : updatedAt = (updatedAt ?? createdAt).toUtc(),
       steps = steps ?? {},
       completedForwardKeys = completedForwardKeys ?? [],
       events = events ?? [];

  bool get isTerminal => const {
    TransactionStatus.succeeded,
    TransactionStatus.rolledBack,
    TransactionStatus.manualIntervention,
    TransactionStatus.cancelled,
  }.contains(status);

  void addEvent({
    required String type,
    required String message,
    String? actionId,
    String? hostId,
    Map<String, Object?> data = const {},
    DateTime? time,
  }) {
    if (events.length >= maxEvents) throw StateError('事务事件已达到安全上限');
    final timestamp = (time ?? DateTime.now()).toUtc();
    events.add(
      TransactionEvent(
        sequence: events.length + 1,
        time: timestamp,
        type: type,
        message: message,
        actionId: actionId,
        hostId: hostId,
        data: data,
      ),
    );
    updatedAt = timestamp;
  }

  factory TransactionRecord.fromJson(Map<String, dynamic> json) {
    final steps = (json['steps'] as List<dynamic>? ?? const [])
        .map((item) => HostActionRecord.fromJson(item as Map<String, dynamic>))
        .toList();
    return TransactionRecord(
      id: json['id'] as String,
      planId: json['planId'] as String,
      planDigest: json['planDigest'] as String,
      incidentId: json['incidentId'] as String,
      clusterId: json['clusterId'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
      status: TransactionStatus.values.byName(json['status'] as String),
      updatedAt: DateTime.parse(json['updatedAt'] as String).toUtc(),
      approvedBy: json['approvedBy'] as String?,
      approvedAt: json['approvedAt'] == null
          ? null
          : DateTime.parse(json['approvedAt'] as String).toUtc(),
      currentActionId: json['currentActionId'] as String?,
      failureReason: json['failureReason'] as String?,
      steps: {for (final step in steps) step.key: step},
      completedForwardKeys:
          (json['completedForwardKeys'] as List<dynamic>? ?? const [])
              .map((item) => item.toString())
              .toList(),
      events: (json['events'] as List<dynamic>? ?? const [])
          .map(
            (item) => TransactionEvent.fromJson(item as Map<String, dynamic>),
          )
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'planId': planId,
    'planDigest': planDigest,
    'incidentId': incidentId,
    'clusterId': clusterId,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'status': status.name,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    if (approvedBy != null) 'approvedBy': approvedBy,
    if (approvedAt != null) 'approvedAt': approvedAt!.toUtc().toIso8601String(),
    if (currentActionId != null) 'currentActionId': currentActionId,
    if (failureReason != null) 'failureReason': failureReason,
    'steps': steps.values.map((step) => step.toJson()).toList(),
    'completedForwardKeys': completedForwardKeys,
    'events': events.map((event) => event.toJson()).toList(),
  };
}

class TransactionStore {
  final Directory directory;

  TransactionStore(this.directory);

  void save(TransactionRecord record) {
    _validateId(record.id);
    if (!directory.existsSync()) directory.createSync(recursive: true);
    final file = File('${directory.path}/${record.id}.json');
    final temporary = File('${file.path}.tmp');
    temporary.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(record.toJson()),
      flush: true,
    );
    temporary.renameSync(file.path);
    if (!Platform.isWindows) {
      try {
        Process.runSync('chmod', ['600', file.path]);
      } catch (_) {}
    }
  }

  TransactionRecord? load(String transactionId) {
    _validateId(transactionId);
    final file = File('${directory.path}/$transactionId.json');
    if (!file.existsSync()) return null;
    return TransactionRecord.fromJson(
      jsonDecode(file.readAsStringSync()) as Map<String, dynamic>,
    );
  }

  static void _validateId(String value) {
    if (!RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(value)) {
      throw ArgumentError.value(value, 'transactionId', '格式不合法');
    }
  }
}

class HostOperationLockRegistry {
  final Map<String, String> _owners = {};

  bool tryAcquireAll(String owner, Iterable<String> hostIds) {
    final ids = hostIds.toSet().toList()..sort();
    if (ids.any((id) => _owners[id] != null && _owners[id] != owner)) {
      return false;
    }
    for (final id in ids) {
      _owners[id] = owner;
    }
    return true;
  }

  void releaseAll(String owner) {
    _owners.removeWhere((_, currentOwner) => currentOwner == owner);
  }

  String? ownerOf(String hostId) => _owners[hostId];
}
