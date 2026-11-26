# Kontrakt synchronizacji: aplikacja mobilna ↔ Open Mercato

**Status:** propozycja strony mobilnej. Wymaga potwierdzenia przez backend (Jakub Haftaniuk).
**Implementacja referencyjna:**
- klient: `packages/om_offline_sync/lib/src/api/` (`contract.dart`, `http_sync_api.dart`),
- serwer (fake, zgodny z kontraktem): `packages/om_offline_sync/lib/src/fake/fake_open_mercato_server.dart`.

Fake serwer to wykonywalna specyfikacja zachowania backendu. Testy w `packages/om_offline_sync/test/` opisują oczekiwane odpowiedzi w każdym scenariuszu.

---

## 1. Zasady ogólne

| Zasada | Szczegóły |
|---|---|
| Autoryzacja | `Authorization: Bearer <token>`, natywna autoryzacja OM. **Tenant i organizacja wyłącznie z tokenu.** Klient nigdy nie wysyła `tenantId`/`organizationId`, a serwer ignorowałby je, gdyby się pojawiły. |
| Identyfikatory rekordów | UUID generowany przez klienta (`entityId`) jest ID rekordu w OM (decyzja D2). |
| Wersja rekordu | Nieprzezroczysty string (`version`). Klient go nie interpretuje, tylko odsyła jako `baseVersion`. Może to być licznik, `updated_at` albo hash. |
| Idempotencja | `opId` (UUID) jest unikalny w zakresie tenant + użytkownik. Serwer zapisuje wynik operacji **w tej samej transakcji** co skutek biznesowy. Ponowny `opId` zwraca zapisany wynik z `replayed: true` i nie wykonuje operacji ponownie. |
| Konflikty | Optymistyczna kontrola współbieżności: `baseVersion` ≠ bieżąca wersja daje `status: conflict` z aktualnym stanem serwera. **Bez last-write-wins.** |
| Walidacja | Serwer jest źródłem prawdy (Command Pattern / walidatory OM). Błąd walidacji jednej operacji daje `status: rejected` tylko dla niej, a reszta paczki jest przetwarzana. |
| Zapisy | Wyłącznie przez mechanizmy OM (komendy, walidacja, eventy). Żadnych bezpośrednich zapisów do tabel core. |
| Pola nadawane przez serwer | Np. autor komentarza (`authorUserId` = OM `author_user_id`) pochodzi z uwierzytelnionego użytkownika. Klient go nie wysyła, a wartości przysłane przez klienta serwer ignoruje. |
| Daty | ISO-8601 UTC. |

## 2. Typy encji

| `entityType` | Kierunek | Pola biznesowe (wire) |
|---|---|---|
| `customers.customer` | tylko pull | `displayName`, `kind` (`person`/`company`) |
| `customers.comment` | push + pull | zapis: `customerId`, `body`; tylko odczyt: `authorUserId` |

`customers.comment` odpowiada encji OM `CustomerComment` (to, co w UI nazywaliśmy „notatką”). Pole `authorUserId` to OM `author_user_id`: nadaje je serwer z tokenu, a po stronie klienta jest `null`, dopóki komentarz nie zostanie potwierdzony. Innego pola autora (np. nazwy) nie ma.

Pola na wire są w camelCase, spójnie z resztą kontraktu (`customerId`, `authorUserId`). Jeśli moduł mobilny ma zwracać snake_case jak w OM (`author_user_id`), zmiana dotyczy tylko stałych w `CustomerCommentFields`. Po stronie klienta mapowanie siedzi w jednym miejscu: w handlerze encji (`CustomerCommentsHandler`, `CustomersHandler`).

## 3. Push: `POST /api/mobile_sync/push`

Ścieżka jest konfigurowalna w aplikacji (`--dart-define=OM_PUSH_PATH=...`).

### Request
```json
{
  "operations": [
    {
      "opId": "6f1c2c1e-6a8b-4d2f-9a51-2b0d1d4c8e10",
      "opType": "update",
      "entityType": "customers.comment",
      "entityId": "b7e3d5c1-0000-4000-8000-000000000003",
      "baseVersion": "4",
      "payload": { "body": "Nowa treść" },
      "clientTimestamp": "2026-11-25T10:15:00.000Z"
    }
  ]
}
```

| Pole | Opis |
|---|---|
| `opType` | `create` (payload = pełny rekord), `update` (payload = tylko zmienione pola), `delete` (payload = `{}`) |
| `baseVersion` | `null` dla `create` nowego rekordu. Przy `create` po usunięciu na serwerze (rozwiązanie konfliktu „zachowaj moją”) to wersja usuniętego rekordu. |
| kolejność | Operacje w paczce są uporządkowane (FIFO). Klient nigdy nie wysyła w jednej paczce dwóch operacji tego samego rekordu. Serwer przetwarza je po kolei. |

### Response `200`
```json
{
  "results": [
    {
      "opId": "6f1c2c1e-…",
      "status": "applied",
      "replayed": false,
      "entityId": "b7e3d5c1-…",
      "newVersion": "5",
      "record": { "id": "b7e3d5c1-…", "version": "5", "updatedAt": "…", "deletedAt": null,
                  "customerId": "…", "body": "Nowa treść", "authorUserId": "…" }
    },
    {
      "opId": "…",
      "status": "conflict",
      "entityId": "…",
      "error": { "code": "VERSION_CONFLICT", "message": "Version mismatch" },
      "serverVersion": "7",
      "serverRecord": { "id": "…", "version": "7", "updatedAt": "…", "deletedAt": null, "body": "…" }
    },
    {
      "opId": "…",
      "status": "rejected",
      "entityId": "…",
      "error": { "code": "VALIDATION_ERROR", "message": "Comment body must not be empty",
                 "details": { "field": "body" } }
    }
  ]
}
```

| `status` | Znaczenie | Reakcja klienta |
|---|---|---|
| `applied` | zapisano (lub `replayed: true`: zapisano wcześniej) | operacja `done`; kolejne operacje rekordu dostają `baseVersion = newVersion` |
| `conflict` | `baseVersion` nieaktualne; `serverRecord` = stan bieżący (`null` gdy rekord nie istnieje, `deletedAt` gdy usunięty) | operacja `conflict`; użytkownik wybiera „Zachowaj moją” albo „Weź z serwera” |
| `rejected` | walidacja / uprawnienia do rekordu / typ tylko do odczytu | operacja `failed`, bez automatycznego retry; użytkownik poprawia dane albo odrzuca zmiany |

Reguły serwera (zachowanie fake serwera):
- `create` na istniejącym, nieusuniętym rekordzie → `conflict`.
- `update` na rekordzie nieistniejącym → `conflict` z `serverRecord: null`. Na rekordzie usuniętym → `conflict` z `deletedAt`.
- `delete` na rekordzie już usuniętym → `applied` (operacja idempotentna).
- `create` z `baseVersion` = wersja usuniętego rekordu → przywrócenie rekordu.

### Błędy na poziomie żądania

| HTTP | Klasa po stronie klienta | Reakcja |
|---|---|---|
| brak połączenia / timeout | `network` | retry z exponential backoff (2 s → 5 min, jitter 20%) |
| `401` / `403` | `auth` | stop cyklu, operacje nietknięte (bez liczenia prób), UI: „wymagane logowanie” |
| `429` / `5xx` | `server` | retry z backoff, z uwzględnieniem `Retry-After` |
| `400` / `422` (całe żądanie) | `validation` | wszystkie operacje paczki → `failed` (błąd kontraktu) |

Format błędu żądania: `{ "error": { "code": "…", "message": "…", "details": {…} } }`.

## 4. Pull: `GET /api/mobile_sync/pull`

Parametry: `entityType` (wymagany), `since` (kursor z poprzedniej odpowiedzi; brak = od początku), `limit` (domyślnie 100).

```json
{
  "items": [
    { "id": "…", "version": "5", "updatedAt": "2026-11-25T10:15:00Z", "deletedAt": null,
      "customerId": "…", "body": "…", "authorUserId": "…" }
  ],
  "nextCursor": "1842",
  "hasMore": false
}
```

- Kursor jest **nieprzezroczysty** i nadaje go serwer (np. monotoniczny numer zmiany, `updated_at` + id). Klient go tylko przechowuje.
- Zwracany jest **bieżący stan** rekordów zmienionych po kursorze, uporządkowany rosnąco po kursorze.
- Usunięcia muszą być widoczne (`deletedAt` ≠ `null`, czyli soft delete / tombstone). Inaczej pull przyrostowy ich nie zobaczy.
- Wariant minimalny (pierwsza iteracja): pełna lista bez `since`, `hasMore: false`. Klient działa tak samo.

## 5. Pytania otwarte do backendu

1. Czy `CustomerComment` w OM przyjmuje ID nadane przez klienta? Jeśli nie, potrzebny jest fallback: mapowanie `serverId` w odpowiedzi `create`.
2. Co jest nośnikiem wersji `CustomerComment` w OM (`updated_at`, licznik, pole modułu)?
3. Czy standardowe API OM daje pull przyrostowy z usunięciami, czy potrzebny jest endpoint w module mobilnym?
4. Gdzie trzymamy rejestr `opId` → wynik (tabela modułu mobilnego) i jak długo (TTL)?
5. Sposób logowania aplikacji mobilnej (token użytkownika / API key) i odświeżanie tokenu.
6. Jakie kody błędów walidacji zwraca OM (mapowanie na `error.code` / `details.field`)?
7. Konwencja nazw pól na wire: camelCase (`customerId`, `authorUserId`) czy snake_case jak w OM (`entity_id`, `author_user_id`)? Jak w OM nazywa się pole wskazujące klienta w `CustomerComment`?
