# om_offline_sync

Offline-first storage and synchronization engine for Open Mercato mobile clients (pure Dart).

- **Local database** — Drift/SQLite, the single source of truth for the UI.
- **Outbox** — every local write stores the row and the queued operation in one transaction. Never-sent operations are coalesced; later operations are chained to the version returned by the server.
- **SyncEngine** — mutex-guarded cycle: push (batched, FIFO, one operation per entity per batch) → pull (cursor based). Network/server errors are retried with exponential backoff, auth errors stop the cycle, validation errors mark operations as failed, conflicts wait for a decision.
- **Conflicts** — detected on the server through `baseVersion`, stored with a server snapshot, resolved with `resolveKeepLocal` / `resolveTakeServer`.
- **SyncScheduler** — manual, debounced-after-write, connectivity, periodic and retry-timer triggers.
- **Transports** — `HttpSyncApi` (dio), `ReplayableSyncApi` (re-send the last batch), `FakeSyncApi` + `FakeOpenMercatoServer` (contract-compliant in-memory server with failure injection).

```dart
final db = OfflineDatabase(executor);
final engine = SyncEngine(
  database: db,
  api: HttpSyncApi.create(baseUrl: url, tokenProvider: readToken),
  handlers: [CustomersHandler(db), CustomerCommentsHandler(db)],
);
final comments = CustomerCommentsRepository(db);

await comments.create(customerId: customerId, body: 'Offline comment');
final result = await engine.syncNow();
```

## Adding an entity type

1. Add a Drift table using `SyncMetadataColumns` and register it in `OfflineDatabase`.
2. Implement `SyncEntityHandler` (wire ↔ row mapping).
3. Write a repository that calls `OutboxStore.enqueue` inside the same transaction as the row write.
4. Register the handler in `SyncEngine` (parents before children).

## Development

```bash
dart run build_runner build   # regenerate Drift code
dart test
```

The wire contract is described in `../../docs/sync-contract.md`.
