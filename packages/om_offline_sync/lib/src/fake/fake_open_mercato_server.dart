import 'package:clock/clock.dart';

import '../api/contract.dart';
import '../entities/customer_notes.dart';
import '../entities/customers.dart';
import '../model/enums.dart';

/// In-memory stand-in for Open Mercato + the mobile integration module,
/// implementing the server side of `docs/sync-contract.md`:
///
/// * optimistic concurrency — `baseVersion` must equal the current version,
/// * idempotency — results are stored per `opId` together with the effect;
///   a repeated `opId` returns the stored result with `replayed: true`,
/// * soft deletes visible in pull (`deletedAt`),
/// * monotonic change sequence used as the pull cursor,
/// * server-side validation (empty note body, unknown customer, read-only).
class FakeOpenMercatoServer {
  FakeOpenMercatoServer({
    Clock? clock,
    this.readOnlyEntityTypes = const {customerEntityType},
  }) : _clock = clock ?? const Clock();

  final Clock _clock;
  final Set<String> readOnlyEntityTypes;

  final Map<String, Map<String, _FakeRecord>> _tables = {};
  final Map<String, OperationResult> _processed = {};
  int _changeSeq = 0;

  /// Called after every state change (used by the app to persist state).
  void Function()? onChanged;

  int get processedOperationCount => _processed.length;

  // ------------------------------------------------------ admin / device B --

  /// Creates or updates a record "from another device / the OM admin panel".
  RemoteRecord upsertExternal(
    String entityType,
    String id,
    Map<String, dynamic> fields,
  ) {
    final table = _table(entityType);
    final current = table[id];
    final record = _write(
      entityType,
      id,
      current == null || current.isDeleted
          ? fields
          : {...current.fields, ...fields},
      previous: current,
    );
    _notify();
    return record;
  }

  RemoteRecord? deleteExternal(String entityType, String id) {
    final current = _table(entityType)[id];
    if (current == null || current.isDeleted) return null;
    final record = _write(
      entityType,
      id,
      current.fields,
      previous: current,
      deleted: true,
    );
    _notify();
    return record;
  }

  RemoteRecord? find(String entityType, String id) =>
      _table(entityType)[id]?.toRemote();

  List<RemoteRecord> list(String entityType, {bool includeDeleted = false}) => [
    for (final r in _table(entityType).values)
      if (includeDeleted || !r.isDeleted) r.toRemote(),
  ];

  // ---------------------------------------------------------------- push --

  OperationResult applyOperation(PushOperation op) {
    final previous = _processed[op.opId];
    if (previous != null) return previous.copyWith(replayed: true);
    final result = _execute(op);
    // Effect and stored result are committed together (single-threaded).
    _processed[op.opId] = result;
    _notify();
    return result;
  }

  OperationResult _execute(PushOperation op) {
    if (readOnlyEntityTypes.contains(op.entityType)) {
      return _rejected(op, 'READ_ONLY_ENTITY', 'Entity type is read-only');
    }
    final validationError = _validate(op);
    if (validationError != null) return validationError;

    final table = _table(op.entityType);
    final current = table[op.entityId];

    switch (op.opType) {
      case OpType.create:
        if (current != null && !current.isDeleted) {
          return _conflict(op, current, 'Record already exists');
        }
        if (current != null && op.baseVersion != current.version.toString()) {
          return _conflict(op, current, 'Record was deleted on the server');
        }
        return _applied(
          op,
          _write(op.entityType, op.entityId, op.payload, previous: current),
        );
      case OpType.update:
        if (current == null) return _conflict(op, null, 'Record not found');
        if (current.isDeleted) {
          return _conflict(op, current, 'Record was deleted on the server');
        }
        if (op.baseVersion != current.version.toString()) {
          return _conflict(op, current, 'Version mismatch');
        }
        return _applied(
          op,
          _write(op.entityType, op.entityId, {
            ...current.fields,
            ...op.payload,
          }, previous: current),
        );
      case OpType.delete:
        if (current == null || current.isDeleted) {
          return OperationResult(
            opId: op.opId,
            status: OperationStatus.applied,
            entityId: op.entityId,
            newVersion: current?.version.toString(),
          );
        }
        if (op.baseVersion != current.version.toString()) {
          return _conflict(op, current, 'Version mismatch');
        }
        return _applied(
          op,
          _write(
            op.entityType,
            op.entityId,
            current.fields,
            previous: current,
            deleted: true,
          ),
        );
    }
  }

  OperationResult? _validate(PushOperation op) {
    if (op.entityType != customerNoteEntityType) return null;
    if (op.opType == OpType.delete) return null;
    final p = op.payload;
    final checkBody =
        op.opType == OpType.create || p.containsKey(CustomerNoteFields.body);
    if (checkBody) {
      final body = p[CustomerNoteFields.body];
      if (body is! String || body.trim().isEmpty) {
        return _rejected(
          op,
          'VALIDATION_ERROR',
          'Note body must not be empty',
          details: {'field': CustomerNoteFields.body},
        );
      }
    }
    if (op.opType == OpType.create) {
      final customerId = p[CustomerNoteFields.customerId];
      final customer = customerId is String
          ? _table(customerEntityType)[customerId]
          : null;
      if (customer == null || customer.isDeleted) {
        return _rejected(
          op,
          'VALIDATION_ERROR',
          'Unknown customer',
          details: {'field': CustomerNoteFields.customerId},
        );
      }
    }
    return null;
  }

  OperationResult _applied(PushOperation op, RemoteRecord record) =>
      OperationResult(
        opId: op.opId,
        status: OperationStatus.applied,
        entityId: op.entityId,
        newVersion: record.version,
        record: record,
      );

  OperationResult _conflict(
    PushOperation op,
    _FakeRecord? current,
    String message,
  ) => OperationResult(
    opId: op.opId,
    status: OperationStatus.conflict,
    entityId: op.entityId,
    error: OperationError(code: 'VERSION_CONFLICT', message: message),
    serverRecord: current?.toRemote(),
    serverVersion: current?.version.toString(),
  );

  OperationResult _rejected(
    PushOperation op,
    String code,
    String message, {
    Map<String, dynamic>? details,
  }) => OperationResult(
    opId: op.opId,
    status: OperationStatus.rejected,
    entityId: op.entityId,
    error: OperationError(code: code, message: message, details: details),
  );

  // ---------------------------------------------------------------- pull --

  PullPage pull(String entityType, {String? cursor, int limit = 100}) {
    final after = int.tryParse(cursor ?? '') ?? 0;
    final changed =
        _table(entityType).values.where((r) => r.changeSeq > after).toList()
          ..sort((a, b) => a.changeSeq.compareTo(b.changeSeq));
    final page = changed.take(limit).toList();
    return PullPage(
      items: [for (final r in page) r.toRemote()],
      nextCursor: page.isEmpty ? cursor : page.last.changeSeq.toString(),
      hasMore: changed.length > page.length,
    );
  }

  // ------------------------------------------------------------- helpers --

  Map<String, _FakeRecord> _table(String entityType) =>
      _tables.putIfAbsent(entityType, () => {});

  RemoteRecord _write(
    String entityType,
    String id,
    Map<String, dynamic> fields, {
    required _FakeRecord? previous,
    bool deleted = false,
  }) {
    final now = _clock.now().toUtc();
    final record = _FakeRecord(
      id: id,
      fields: Map.of(fields),
      version: (previous?.version ?? 0) + 1,
      updatedAt: now,
      deletedAt: deleted ? now : null,
      changeSeq: ++_changeSeq,
    );
    _table(entityType)[id] = record;
    return record.toRemote();
  }

  void _notify() => onChanged?.call();

  // ------------------------------------------------------- persistence --

  Map<String, dynamic> toJson() => {
    'changeSeq': _changeSeq,
    'tables': {
      for (final t in _tables.entries)
        t.key: [for (final r in t.value.values) r.toJson()],
    },
    'processed': [for (final r in _processed.values) r.toJson()],
  };

  void restore(Map<String, dynamic> json) {
    _tables.clear();
    _processed.clear();
    _changeSeq = json['changeSeq'] as int? ?? 0;
    final tables = (json['tables'] as Map? ?? const {}).cast<String, dynamic>();
    for (final t in tables.entries) {
      _tables[t.key] = {
        for (final r in t.value as List)
          (r as Map)['id'] as String: _FakeRecord.fromJson(
            r.cast<String, dynamic>(),
          ),
      };
    }
    for (final r in (json['processed'] as List? ?? const [])) {
      final result = OperationResult.fromJson((r as Map).cast());
      _processed[result.opId] = result;
    }
  }
}

class _FakeRecord {
  _FakeRecord({
    required this.id,
    required this.fields,
    required this.version,
    required this.updatedAt,
    required this.deletedAt,
    required this.changeSeq,
  });

  factory _FakeRecord.fromJson(Map<String, dynamic> json) => _FakeRecord(
    id: json['id'] as String,
    fields: (json['fields'] as Map).cast<String, dynamic>(),
    version: json['version'] as int,
    updatedAt: DateTime.parse(json['updatedAt'] as String),
    deletedAt: json['deletedAt'] == null
        ? null
        : DateTime.parse(json['deletedAt'] as String),
    changeSeq: json['changeSeq'] as int,
  );

  final String id;
  final Map<String, dynamic> fields;
  final int version;
  final DateTime updatedAt;
  final DateTime? deletedAt;
  final int changeSeq;

  bool get isDeleted => deletedAt != null;

  RemoteRecord toRemote() => RemoteRecord(
    id: id,
    version: version.toString(),
    updatedAt: updatedAt,
    deletedAt: deletedAt,
    fields: Map.of(fields),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'fields': fields,
    'version': version,
    'updatedAt': updatedAt.toIso8601String(),
    'deletedAt': deletedAt?.toIso8601String(),
    'changeSeq': changeSeq,
  };
}
