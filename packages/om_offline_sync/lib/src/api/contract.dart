/// Wire contract between the mobile client and the Open Mercato mobile
/// integration module. Mirrors `docs/sync-contract.md`.
library;

import '../model/enums.dart';

/// Single local operation sent in a push batch.
class PushOperation {
  const PushOperation({
    required this.opId,
    required this.opType,
    required this.entityType,
    required this.entityId,
    required this.baseVersion,
    required this.payload,
    required this.clientTimestamp,
  });

  factory PushOperation.fromJson(Map<String, dynamic> json) => PushOperation(
    opId: json['opId'] as String,
    opType: OpType.values.byName(json['opType'] as String),
    entityType: json['entityType'] as String,
    entityId: json['entityId'] as String,
    baseVersion: json['baseVersion']?.toString(),
    payload: (json['payload'] as Map? ?? const {}).cast<String, dynamic>(),
    clientTimestamp: DateTime.parse(json['clientTimestamp'] as String),
  );

  final String opId;
  final OpType opType;
  final String entityType;
  final String entityId;
  final String? baseVersion;
  final Map<String, dynamic> payload;
  final DateTime clientTimestamp;

  Map<String, dynamic> toJson() => {
    'opId': opId,
    'opType': opType.name,
    'entityType': entityType,
    'entityId': entityId,
    'baseVersion': baseVersion,
    'payload': payload,
    'clientTimestamp': clientTimestamp.toUtc().toIso8601String(),
  };
}

/// Result status of a single pushed operation.
enum OperationStatus { applied, conflict, rejected }

class OperationError {
  const OperationError({required this.code, this.message, this.details});

  factory OperationError.fromJson(Map<String, dynamic> json) => OperationError(
    code: json['code'] as String? ?? 'UNKNOWN',
    message: json['message'] as String?,
    details: (json['details'] as Map?)?.cast<String, dynamic>(),
  );

  final String code;
  final String? message;
  final Map<String, dynamic>? details;

  Map<String, dynamic> toJson() => {
    'code': code,
    if (message != null) 'message': message,
    if (details != null) 'details': details,
  };

  @override
  String toString() => message == null ? code : '$code: $message';
}

/// Server record in wire format: metadata + business fields.
class RemoteRecord {
  const RemoteRecord({
    required this.id,
    required this.version,
    required this.fields,
    this.updatedAt,
    this.deletedAt,
  });

  static const _metaKeys = {'id', 'version', 'updatedAt', 'deletedAt'};

  factory RemoteRecord.fromJson(Map<String, dynamic> json) => RemoteRecord(
    id: json['id'] as String,
    version: json['version']?.toString(),
    updatedAt: _parseDate(json['updatedAt']),
    deletedAt: _parseDate(json['deletedAt']),
    fields: {
      for (final e in json.entries)
        if (!_metaKeys.contains(e.key)) e.key: e.value,
    },
  );

  final String id;
  final String? version;
  final DateTime? updatedAt;
  final DateTime? deletedAt;
  final Map<String, dynamic> fields;

  bool get isDeleted => deletedAt != null;

  Map<String, dynamic> toJson() => {
    ...fields,
    'id': id,
    'version': version,
    'updatedAt': updatedAt?.toUtc().toIso8601String(),
    'deletedAt': deletedAt?.toUtc().toIso8601String(),
  };
}

/// Result of a single pushed operation.
class OperationResult {
  const OperationResult({
    required this.opId,
    required this.status,
    this.replayed = false,
    this.entityId,
    this.newVersion,
    this.record,
    this.error,
    this.serverRecord,
    this.serverVersion,
  });

  factory OperationResult.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic>? asMap(Object? v) =>
        v is Map ? v.cast<String, dynamic>() : null;
    final record = asMap(json['record']);
    final serverRecord = asMap(json['serverRecord']);
    final error = asMap(json['error']);
    return OperationResult(
      opId: json['opId'] as String,
      status: OperationStatus.values.byName(json['status'] as String),
      replayed: json['replayed'] as bool? ?? false,
      entityId: json['entityId'] as String?,
      newVersion: json['newVersion']?.toString(),
      record: record == null ? null : RemoteRecord.fromJson(record),
      error: error == null ? null : OperationError.fromJson(error),
      serverRecord: serverRecord == null
          ? null
          : RemoteRecord.fromJson(serverRecord),
      serverVersion: json['serverVersion']?.toString(),
    );
  }

  final String opId;
  final OperationStatus status;

  /// `true` when the server already processed this `opId` and returned the
  /// stored result instead of executing the operation again.
  final bool replayed;
  final String? entityId;

  /// Version after a successful write.
  final String? newVersion;

  /// Record after a successful write.
  final RemoteRecord? record;

  /// Set for `rejected` (and optionally `conflict`).
  final OperationError? error;

  /// Current server state for `conflict` (`null` = record does not exist).
  final RemoteRecord? serverRecord;
  final String? serverVersion;

  OperationResult copyWith({bool? replayed}) => OperationResult(
    opId: opId,
    status: status,
    replayed: replayed ?? this.replayed,
    entityId: entityId,
    newVersion: newVersion,
    record: record,
    error: error,
    serverRecord: serverRecord,
    serverVersion: serverVersion,
  );

  Map<String, dynamic> toJson() => {
    'opId': opId,
    'status': status.name,
    'replayed': replayed,
    if (entityId != null) 'entityId': entityId,
    if (newVersion != null) 'newVersion': newVersion,
    if (record != null) 'record': record!.toJson(),
    if (error != null) 'error': error!.toJson(),
    if (serverRecord != null) 'serverRecord': serverRecord!.toJson(),
    if (serverVersion != null) 'serverVersion': serverVersion,
  };
}

class PushResponse {
  const PushResponse(this.results);

  factory PushResponse.fromJson(Map<String, dynamic> json) => PushResponse([
    for (final r in (json['results'] as List? ?? const []))
      OperationResult.fromJson((r as Map).cast<String, dynamic>()),
  ]);

  final List<OperationResult> results;

  Map<String, dynamic> toJson() => {
    'results': [for (final r in results) r.toJson()],
  };
}

class PullPage {
  const PullPage({
    required this.items,
    required this.nextCursor,
    required this.hasMore,
  });

  factory PullPage.fromJson(Map<String, dynamic> json) => PullPage(
    items: [
      for (final i in (json['items'] as List? ?? const []))
        RemoteRecord.fromJson((i as Map).cast<String, dynamic>()),
    ],
    nextCursor: json['nextCursor']?.toString(),
    hasMore: json['hasMore'] as bool? ?? false,
  );

  final List<RemoteRecord> items;
  final String? nextCursor;
  final bool hasMore;

  Map<String, dynamic> toJson() => {
    'items': [for (final i in items) i.toJson()],
    'nextCursor': nextCursor,
    'hasMore': hasMore,
  };
}

DateTime? _parseDate(Object? value) =>
    value is String && value.isNotEmpty ? DateTime.parse(value) : null;
