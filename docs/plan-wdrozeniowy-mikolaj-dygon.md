# Plan wdrożeniowy — Open Mercato Mobile PoC

**Osoba:** Mikołaj Dygoń — Flutter, offline-first, synchronizacja
**Współpraca:** Jakub Haftaniuk — Open Mercato, API, integracja backendowa
**Źródło:** `docs/open-mercato-specka.pdf` (M&P IT Solutions, 20.11.2026)
**Status dokumentu:** UZGODNIONY. Decyzje kluczowe są potwierdzone (§3, §14). Pozycje oznaczone `[KONTRAKT]` wymagają jeszcze potwierdzenia z Jakubem przy ustalaniu kontraktu API.

**Encja demonstracyjna:** komentarz klienta CRM: OM `CustomerComment` z modułu `customers`, typ `customers.comment`. Pierwotnie nazywany „notatką” (`customers.note`); nazwa zmieniona po ustaleniach z Jakubem.

---

## 1. Cel i zakres

### 1.1. Cel
Dostarczyć działający **Flutter Offline Sync Engine** (biblioteka/moduł) z prostym demonstratorem UI, który:

1. pobiera dane z Open Mercato,
2. przechowuje je lokalnie (lokalna baza = jedyne źródło odczytu dla UI),
3. pozwala na odczyt i modyfikację danych bez internetu,
4. kolejkuje lokalne zmiany (Outbox) i synchronizuje je po odzyskaniu połączenia,
5. poprawnie reaguje na ponowienia (idempotencja) i konflikty wersji,
6. korzysta z mechanizmów Open Mercato — bez duplikowania backendu.

### 1.2. W zakresie
- lokalna baza danych + migracje,
- Outbox Pattern (atomowy zapis danych i operacji),
- Sync Engine (push → pull, retry z exponential backoff, mutex, klasyfikacja błędów),
- wykrywanie konfliktów i prezentacja ich w UI,
- testy z listy w specyfikacji (pkt 3.5),
- prosty demonstrator UI (lista, szczegóły, edycja, dodawanie, status synchronizacji, konflikty).

### 1.3. Poza zakresem (świadomie)
- zaawansowany harmonogram pracy w tle (WorkManager/BGTaskScheduler),
- push notifications (FCM/APNs) — wystarczy polling lub ręczna synchronizacja,
- automatyczne scalanie konfliktów (merge na poziomie pól),
- pełny CRM / Field Sales,
- rozbudowany framework „na zapas” — tylko to, czego wymaga jedna encja demo, z rozszerzalnym kształtem.

---

## 2. Stan wyjściowy

| Element | Stan |
|---|---|
| Projekt Flutter | `open_mercato_poc_mobile`, szablon z `flutter create` (licznik) |
| Flutter / Dart | 3.41.9 (stable) / SDK `^3.7.2` |
| Zależności | brak poza `cupertino_icons`, `flutter_lints` |
| Repozytorium git | **brak** — do założenia pierwszego dnia |
| Backend OM | po stronie Jakuba — środowisko do ustalenia |

---

## 3. Decyzje techniczne (ADR-lite)

| # | Obszar | Decyzja | Uzasadnienie | Status |
|---|---|---|---|---|
| D0 | Encja demo | **Komentarz klienta CRM**: OM `CustomerComment`, `entityType` = `customers.comment` | realny przypadek użycia, relacja do klienta, prosty payload; fallback ze specyfikacji: własna encja przez moduł OM | ✅ potwierdzone (nazwa uzgodniona z Jakubem) |
| D1 | Lokalna baza | **Drift (SQLite)** | relacje, transakcje, migracje z weryfikacją schematu, reaktywne zapytania (`watch`), testy na bazie w pamięci; Isar jest porzucony przez autora, Hive nie ma relacji ani transakcji między boxami | ✅ potwierdzone |
| D2 | Identyfikatory nowych rekordów | **UUID generowany na kliencie** (v4), używany też jako ID w OM | brak mapowania ID tymczasowe → serwerowe, naturalna idempotencja `create`, prostsze relacje offline | ✅ potwierdzone; `[KONTRAKT]` Jakub weryfikuje, czy OM przyjmuje ID z klienta, a fallback opisuje §13 |
| D3 | Wersja rekordu | **nieprzezroczysty token `version`** (string), klient go nie interpretuje, tylko odsyła jako `baseVersion` | niezależność od tego, czy backend użyje `updated_at`, licznika czy hasha | przyjęte; `[KONTRAKT]` |
| D4 | Payload `update` | **tylko zmienione pola (patch)** + `baseVersion` | mniejszy payload, otwiera drogę do merge'a na poziomie pól w przyszłości | przyjęte; `[KONTRAKT]` |
| D5 | Wykrywanie konfliktów | na poziomie rekordu: `baseVersion != serverVersion` → `409 conflict` + aktualny snapshot serwera | wymóg specyfikacji, brak last-write-wins | zgodne ze specyfikacją |
| D6 | Push | **jeden request z paczką operacji**, odpowiedź z wynikiem per operacja | mniej round-tripów; częściowy sukces obsługiwany per `opId` | przyjęte; `[KONTRAKT]` |
| D7 | Pull | lista rekordów z parametrem `updatedSince`/kursorem; w 1. iteracji pełna lista dopuszczalna | specyfikacja nie wymaga CDC | przyjęte; `[KONTRAKT]` |
| D8 | Usunięcia | soft delete po stronie lokalnej (tombstone) + `deletedAt` w pull | inaczej pull przyrostowy nie zobaczy usunięć | przyjęte; `[KONTRAKT]` |
| D9 | Wiele operacji na tym samym rekordzie | **łańcuchowanie wersji + koalescencja** | brak fałszywych konfliktów, mniej requestów; obsługuje też zmianę zrobioną w trakcie wysyłki (§6.3) | ✅ potwierdzone |
| D10 | State management | **Provider + ChangeNotifier** (tylko w aplikacji demo) | minimum zależności, wystarczające do prostego demo; pakiet sync udostępnia czyste `Stream`y, więc nie zależy od wybranego rozwiązania | ✅ potwierdzone |
| D11 | Organizacja kodu | **osobny pakiet Dart `packages/om_offline_sync`** + aplikacja demo | specyfikacja oczekuje biblioteki, łatwiejsze wydzielenie jako open source | przyjęte |
| D12 | HTTP / łączność | `dio` (interceptory, timeouty) + `connectivity_plus` (wyzwalacz, nie wyrocznia) | sprawdzone, łatwe do mockowania | przyjęte |
| D13 | Przechowywanie tokenu | `flutter_secure_storage` | token nie trafia do SQLite | przyjęte |
| D14 | UX konfliktu | **arkusz porównania + „Zachowaj moją” / „Weź z serwera”** | pełny przepływ wykrycie → decyzja → synchronizacja; merge per pole poza zakresem PoC | ✅ potwierdzone |
| D15 | Środowisko dev i demo | **`FakeSyncApi` zgodny z kontraktem od startu, potem lokalne OM Jakuba; demo na emulatorze Androida** (offline = tryb samolotowy, host = `10.0.2.2`) | praca niezależna od gotowości backendu; tryb samolotowy realnie odcina sieć, więc demo jest wiarygodne | ✅ potwierdzone |

### 3.1. Zależności (pubspec)

| Pakiet / aplikacja | Zależności |
|---|---|
| `packages/om_offline_sync` | `drift`, `sqlite3_flutter_libs`, `path_provider`, `path`, `dio`, `uuid`, `clock`; dev: `drift_dev`, `build_runner`, `test` |
| aplikacja demo | `om_offline_sync` (path), `provider`, `connectivity_plus`, `flutter_secure_storage` |

---

## 4. Architektura

```
┌──────────────────────────── Aplikacja demo (Flutter UI) ───────────────────────────┐
│  CommentsListScreen · CommentEditScreen · SyncStatusBar · ConflictResolutionSheet   │
│  Provider: CommentsController · SyncController (ChangeNotifier)                     │
└───────────────▲─────────────────────────────────────────────┬──────────────────────┘
                │ watch() (Stream) → notifyListeners()         │ save()/delete()/syncNow()
┌───────────────┴─────────────── packages/om_offline_sync ─────▼──────────────────────┐
│  EntityRepository<T>  ──(1 transakcja)──►  LocalDatabase (Drift)                   │
│        │                                     ├─ tabele encji (np. comments)         │
│        │                                     ├─ outbox                              │
│        │                                     ├─ sync_state (kursory pull)           │
│        │                                     └─ conflicts                           │
│  SyncEngine (mutex, push → pull, backoff) ──► SyncApi (interfejs)                   │
│        ▲                                         ├─ HttpSyncApi (dio, prawdziwe OM) │
│  SyncTriggers: ręczny · reconnect · resume       └─ FakeSyncApi (testy, demo bez BE)│
│               · timer na pierwszym planie                                           │
└─────────────────────────────────────────────────────────────────────────────────────┘
                                                   │ HTTPS + natywna autoryzacja OM
                                                   ▼
                           Open Mercato + Mobile Integration Module (Jakub)
```

**Zasady:**
- UI **nigdy** nie czyta z API — wyłącznie z lokalnej bazy (`watch`).
- Repozytorium zapisuje rekord i wpis do outboxa **w jednej transakcji Drift**.
- `SyncEngine` nie zależy od Fluttera (czysty Dart), więc testy są szybkie i deterministyczne.
- Pakiet sync udostępnia wyłącznie `Stream`y i `Future`y. Kontrolery `ChangeNotifier` w aplikacji subskrybują strumienie i wołają `notifyListeners()`, więc zmiana state managementu w przyszłości nie dotknie pakietu.
- Nowy typ encji = nowa tabela + `EntityAdapter` (mapowanie JSON ↔ wiersz, `entityType`). Silnik synchronizacji jest generyczny.

### 4.1. Struktura katalogów

```
open_mercato_poc_mobile/
├─ lib/                         # aplikacja demo
│  ├─ main.dart
│  ├─ app/ (MultiProvider, konfiguracja środowiska fake/real)
│  └─ features/comments/ (ekrany, widgety, kontrolery ChangeNotifier)
├─ packages/om_offline_sync/
│  ├─ lib/src/db/               # Drift: tabele, DAO, migracje
│  ├─ lib/src/outbox/           # model operacji, OutboxDao, reguły kolejności
│  ├─ lib/src/sync/             # SyncEngine, Backoff, ErrorClassifier, triggers
│  ├─ lib/src/api/              # SyncApi, HttpSyncApi, FakeSyncApi, DTO kontraktu
│  ├─ lib/src/repository/       # EntityRepository, EntityAdapter
│  └─ test/
└─ docs/
   ├─ open-mercato-specka.pdf
   ├─ plan-wdrozeniowy-mikolaj-dygon.md
   ├─ adr/                      # krótkie zapisy decyzji (wymóg §8 specyfikacji)
   └─ sync-contract.md          # kontrakt JSON uzgodniony z Jakubem
```

---

## 5. Model danych lokalnych

### 5.1. Tabela encji demo `customer_comments` (komentarz klienta CRM, OM `CustomerComment`)

| Kolumna | Typ | Opis |
|---|---|---|
| `id` | TEXT PK | UUID generowany na kliencie (D2), identyczny z ID w OM |
| `customer_id` | TEXT | ID klienta (osoba/firma) w module `customers` |
| `body` | TEXT | treść komentarza |
| `author_user_id` | TEXT NULL | OM `author_user_id`; nadaje go serwer z tokenu, a lokalnie jest `null` do pierwszej synchronizacji (pola `authorName` nie ma) |
| `server_version` | TEXT NULL | ostatnia wersja potwierdzona przez serwer (`null` = jeszcze nie istnieje na serwerze) |
| `sync_status` | TEXT | `synced` / `pending` / `conflict` / `error` |
| `is_deleted` | BOOL | tombstone usunięcia lokalnego |
| `server_updated_at` | DATETIME NULL | do kursora pull i UI |
| `local_updated_at` | DATETIME | do UI |

### 5.2. Tabela `outbox`

| Kolumna | Typ | Opis |
|---|---|---|
| `seq` | INTEGER PK AUTOINCREMENT | globalna kolejność wysyłania |
| `op_id` | TEXT UNIQUE | UUID operacji = klucz idempotencji |
| `op_type` | TEXT | `create` / `update` / `delete` |
| `entity_type` | TEXT | np. `customers.comment` |
| `entity_id` | TEXT | ID rekordu |
| `payload` | TEXT (JSON) | pełny rekord dla `create`, patch dla `update` |
| `base_version` | TEXT NULL | wersja, na której oparto zmianę |
| `status` | TEXT | `pending` / `in_flight` / `done` / `failed` / `conflict` |
| `attempts` | INTEGER | liczba prób |
| `next_attempt_at` | DATETIME NULL | dla backoffu |
| `last_error_code` | TEXT NULL | `network` / `auth` / `validation` / `conflict` / `server` |
| `last_error_message` | TEXT NULL | szczegóły |
| `created_at` | DATETIME | |

### 5.3. Tabela `conflicts`
`op_id`, `entity_type`, `entity_id`, `local_payload`, `server_record` (JSON), `server_version`, `detected_at`, `resolved_at`, `resolution`.

### 5.4. Tabela `sync_state`
`entity_type` PK, `cursor` (np. `updatedSince`), `last_pull_at`, `last_push_at`.

---

## 6. Outbox Pattern

### 6.1. Przepływ zapisu
```
UI.save(comment)
  └─ db.transaction {
        upsert customer_comments (sync_status = pending)
        insert outbox (op_id = uuid, base_version = customer_comments.server_version)
     }
  └─ UI odświeża się natychmiast (watch)
  └─ SyncEngine.requestSync()  // nieblokujące, jeśli online
```

### 6.2. Reguły kolejności
- Operacje wysyłane według `seq` (FIFO).
- Jeśli operacja na rekordzie X jest `failed`/`conflict`, **kolejne operacje na X są wstrzymywane**. Operacje na innych rekordach idą dalej, więc jeden zablokowany rekord nie blokuje całej kolejki.
- Operacja `in_flight` przy starcie aplikacji (crash w trakcie wysyłki) wraca do `pending`. Dzięki idempotencji serwera ponowienie jest bezpieczne.

### 6.3. Wiele operacji na tym samym rekordzie — decyzja D9: łańcuchowanie + koalescencja
Problem: op1 (`update`, base v3) przechodzi i serwer nadaje v4. op2 (`update`, base v3) wywołałaby wtedy **fałszywy konflikt**.

**Koalescencja.** Wykonywana przy zapisie, w tej samej transakcji co zmiana rekordu. Dotyczy tylko operacji o statusie `pending`, nigdy `in_flight`.

| Istniejąca `pending` | Nowa zmiana | Wynik w outboxie |
|---|---|---|
| `create` | `update` | jeden `create` z pełnym, aktualnym rekordem |
| `create` | `delete` | obie operacje usunięte, rekord usunięty lokalnie (serwer nigdy go nie widział) |
| `update` | `update` | jeden `update`: scalony patch, `base_version` z pierwszej operacji |
| `update` | `delete` | jeden `delete` z `base_version` z pierwszej operacji |
| brak / `in_flight` | dowolna | nowa operacja w kolejce (do łańcuchowania) |

Scalona operacja dostaje **nowy `op_id`**. Stary `op_id` nigdy nie był wysłany, więc nie ma ryzyka kolizji z rejestrem idempotencji na serwerze.

**Łańcuchowanie.** Wykonywane po potwierdzeniu operacji przez serwer.
- Po `applied` dla rekordu X silnik w jednej transakcji: ustawia `server_version = newVersion`, oznacza operację jako `done` i podmienia `base_version` kolejnych operacji `pending` na X na `newVersion`.
- Dzięki temu zmiana zrobiona w trakcie wysyłki (op1 `in_flight`, op2 dopisana) nie generuje fałszywego konfliktu.
- Jeśli op1 dostanie `conflict` lub `rejected`, operacje następne na X są wstrzymywane (§6.2) do czasu rozwiązania.

---

## 7. Sync Engine

### 7.1. Cykl synchronizacji
```
syncNow():
  if (running) return currentFuture         // mutex: brak równoległych cykli
  running = true
  1. reset zawieszonych in_flight → pending
  2. PUSH: pobierz gotowe operacje (pending, next_attempt_at <= now, rekord niezablokowany)
           → wyślij paczką → zastosuj wynik per op_id w transakcji
  3. PULL: tylko gdy push nie zakończył się błędem auth/sieci
           → dla każdego entity_type pobierz zmiany od kursora
           → upsert, ALE nie nadpisuj rekordów z pending/conflict w outboxie
           → zapisz nowy kursor
  running = false
```

### 7.2. Klasyfikacja błędów

| Klasa | Rozpoznanie | Reakcja |
|---|---|---|
| Sieć | timeout, brak połączenia, `SocketException` | op → `pending`, `attempts++`, backoff; przerwij cykl |
| Serwer | 5xx, 429 | jak wyżej (z `Retry-After`, jeśli jest) |
| Autoryzacja | 401/403 | przerwij cykl, stan `authRequired`, **nie zwiększaj** `attempts`, dane zostają |
| Walidacja | 400/422 lub `status: rejected` | op → `failed`, bez retry, rekord `sync_status = error`, komunikat w UI |
| Konflikt | 409 lub `status: conflict` | op → `conflict`, wpis do `conflicts` ze snapshotem serwera, rekord `sync_status = conflict` |
| Duplikat | `status: applied` + `replayed: true` | traktuj jak sukces |

### 7.3. Exponential backoff
`delay = min(base * 2^attempts, max) + jitter(0–20%)`, gdzie `base = 2 s`, `max = 5 min`. Po N próbach (np. 10) operacja wciąż czeka, ale UI pokazuje ostrzeżenie. Danych **nigdy** nie usuwamy automatycznie.

### 7.4. Wyzwalacze
- ręczny przycisk „Synchronizuj”,
- powrót łączności (`connectivity_plus`), z debounce ~2 s,
- powrót aplikacji na pierwszy plan (`AppLifecycleState.resumed`),
- timer na pierwszym planie (np. co 60 s) jako polling zamiast push notifications,
- po lokalnym zapisie, jeśli jesteśmy online.

### 7.5. Ekspozycja stanu dla UI
`Stream<SyncStatus>` z polami: `idle | syncing | offline | authRequired | error`, liczba oczekujących operacji, liczba konfliktów i `lastSyncedAt`.

---

## 8. Konflikty

**Scenariusz testowy (ze specyfikacji):** A pobiera rekord → A offline, edycja → B zmienia rekord na serwerze → A wraca online i wysyła zmianę → serwer zwraca konflikt.

**Zachowanie klienta:**
1. Operacja przechodzi w stan `conflict`, a snapshot serwera trafia do `conflicts`.
2. Rekord lokalny zachowuje zmiany użytkownika i ma oznaczenie ⚠ w UI.
3. Kolejne operacje na tym rekordzie są wstrzymane.
4. Użytkownik rozwiązuje konflikt w `ConflictResolutionSheet` (decyzja D14).

**`ConflictResolutionSheet`:**
- porównanie obok siebie: „Twoja wersja” vs „Wersja z serwera” (z wyróżnieniem różniących się pól i datą zmiany serwerowej),
- **„Zachowaj moją”**: w jednej transakcji operacja konfliktowa → `done` (zastąpiona), nowa operacja `update` (nowy `op_id`) z lokalnymi wartościami i `baseVersion = serverVersion` ze snapshotu, wpis w `conflicts.resolution = keep_local`, rekord → `pending`, a potem uruchomienie synchronizacji. Jeśli serwer w międzyczasie znów się zmienił, powstaje nowy konflikt, co jest poprawne.
- **„Weź z serwera”**: w jednej transakcji rekord nadpisany snapshotem serwera (`server_version = serverVersion`, `sync_status = synced`), operacja konfliktowa i ewentualne operacje następne na tym rekordzie → `done` (odrzucone), `conflicts.resolution = take_server`.
- Dla `delete` w konflikcie: „Zachowaj moją” = ponowny `delete` z nową bazą, a „Weź z serwera” = przywrócenie rekordu lokalnie.
- Merge na poziomie pól jest poza zakresem PoC. Model danych (patch + snapshot) go nie wyklucza.

---

## 9. Kontrakt z Jakubem (szkic do uzgodnienia w etapie 1)

Szczegóły zostaną przeniesione do `docs/sync-contract.md`. Minimalny zakres ze specyfikacji (pkt 5) jest pokryty.

**Push** — `POST /api/<mobile_module>/sync/push`
```json
{
  "operations": [
    {
      "opId": "0b7c…-uuid",
      "opType": "update",
      "entityType": "customers.comment",   // OM CustomerComment
      "entityId": "5f1e…-uuid",
      "baseVersion": "v3-token",
      "payload": { "body": "Nowa treść" },
      "clientTimestamp": "2026-11-25T10:15:00Z"
    }
  ]
}
```
**Odpowiedź:**
```json
{
  "results": [
    {
      "opId": "0b7c…-uuid",
      "status": "applied | conflict | rejected",
      "replayed": false,
      "entityId": "5f1e…-uuid",
      "newVersion": "v4-token",
      "record": { "...": "aktualny rekord po zapisie" },
      "error": { "code": "VALIDATION_ERROR", "message": "…", "details": {} },
      "serverRecord": { "...": "tylko przy konflikcie" },
      "serverVersion": "v5-token"
    }
  ]
}
```
**Pull** — `GET /api/<…>?updatedSince=<cursor>&limit=100` (o ile standardowe API OM to zapewnia; w przeciwnym razie endpoint w module mobilnym)
```json
{ "items": [ { "id": "…", "version": "…", "updatedAt": "…", "deletedAt": null, "...": "pola" } ],
  "nextCursor": "…", "hasMore": false }
```
**Do potwierdzenia z Jakubem (`[KONTRAKT]`):**
1. Czy `CustomerComment` w OM przyjmuje ID nadane przez klienta (D2)? Jeśli nie, to fallback z §13.
2. Co jest nośnikiem wersji komentarza: `updated_at`, licznik czy pole w module mobilnym (D3)?
3. Czy standardowe API komentarzy zwraca `updatedAt`/`deletedAt` i filtruje po `updatedSince` (D7, D8)? Czy push idzie przez dedykowany endpoint modułu mobilnego?
4. Jakie pola komentarza są wymagane i walidowane (kształt `payload`, kody błędów walidacji)?
5. Autoryzacja: sposób logowania z aplikacji mobilnej, czas życia tokenu, refresh. Tenant i organizacja zawsze z tokenu, nigdy z payloadu.
6. Jak OM zachowuje się wobec dwóch równoczesnych aktualizacji tego samego komentarza (test z §10)?

---

## 10. Testy

| Wymóg (spec 3.5) | Test | Poziom |
|---|---|---|
| Zapis lokalny bez internetu | `FakeSyncApi(offline)`: zapis → rekord w DB + 1 operacja `pending`, brak wyjątku | unit (Drift in-memory) |
| Ponowna synchronizacja po błędzie | 1. wywołanie zwraca błąd sieci → `attempts=1`, `next_attempt_at` ustawione; 2. wywołanie: sukces → `done` | unit, sterowany zegar |
| Restart z niewysłaną kolejką | baza w pliku tymczasowym: zapis → zamknięcie DB → ponowne otwarcie → kolejka i dane obecne; `in_flight` → `pending` | integracyjny |
| Konflikt wersji | fake zwraca `conflict` + `serverRecord` → wpis w `conflicts`, rekord `conflict`, dane lokalne nienaruszone | unit |
| Zduplikowane żądanie | odpowiedź „ginie” (fake zapisuje, rzuca timeout) → ponowienie → `replayed: true` → `done`, na serwerze 1 rekord | unit + E2E z prawdziwym OM |
| Dwie operacje na tym samym rekordzie | (a) koalescencja: `update`+`update` offline → 1 operacja w outboxie, scalony patch; `create`+`delete` → 0 operacji; (b) łańcuchowanie: op1 `in_flight`, dopisana op2 → po ack op1 `base_version` op2 = `newVersion`, brak fałszywego konfliktu; stan końcowy na serwerze = ostatnia zmiana | unit |
| Rozwiązanie konfliktu | „Zachowaj moją” → nowa operacja z `baseVersion = serverVersion` → `applied`; „Weź z serwera” → rekord = snapshot, outbox pusty dla rekordu | unit |
| Dodatkowo | mutex (dwa równoległe `syncNow()` → jeden cykl), kolejność FIFO, walidacja → `failed` bez retry, 401 → `authRequired` bez utraty danych, pull nie nadpisuje rekordów `pending` | unit |

**Narzędzia:** `flutter_test` / `test`, `NativeDatabase.memory()` z Drift, `FakeSyncApi` (stanowy serwer w pamięci z wersjonowaniem i rejestrem `opId`), wstrzykiwany `Clock`.

**`FakeSyncApi` (D15)** to nie tylko mock do testów, ale pełnoprawne „środowisko” do pracy i demo, dopóki lokalne OM nie jest gotowe:
- implementuje dokładnie kontrakt z §9 (te same DTO co `HttpSyncApi`),
- trzyma rekordy z wersjami i rejestr przetworzonych `opId` (idempotencja),
- ma tryby sterowane z debug menu aplikacji: `offline`, `utrata odpowiedzi po zapisie`, `5xx`, `401`, `walidacja`, oraz akcję „zmień rekord jako urządzenie B” (wymuszenie konfliktu),
- przełączanie fake ↔ real przez konfigurację startową (`--dart-define=SYNC_BACKEND=fake|om`).

---

## 11. Etapy realizacji

Etapy są uporządkowane według zależności, nie według dat. Każdy kończy się weryfikowalnym Definition of Done.

| Etap | Mikołaj | Punkty styku z Jakubem | Definition of Done |
|---|---|---|---|
| **1 — analiza i projekt** | git init; zapis decyzji D0–D15 jako ADR; setup pakietu `om_offline_sync` (Drift, `build_runner`, lints); schemat tabel; projekt Outbox | **Spotkanie kontraktowe:** pytania 1–6 z §9 → `docs/sync-contract.md` | kontrakt zaakceptowany przez obie strony, projekt się buduje |
| **2 — podstawowy przepływ** | tabele + DAO; `EntityRepository` z atomowym zapisem do outboxa i koalescencją; `FakeSyncApi` wg kontraktu; UI (Provider): lista komentarzy klienta + edycja + dodawanie, odczyt wyłącznie z DB | Jakub: endpoint odczytu + zapis przez API; adres lokalnego OM dostępny z emulatora (`10.0.2.2`) | dane zapisują się offline i przeżywają restart; testy „zapis offline”, „restart” i koalescencji zielone |
| **3 — pierwsza synchronizacja** | `SyncEngine`: push paczką, łańcuchowanie wersji, pull z kursorem, klasyfikacja błędów, mutex; `HttpSyncApi`; logowanie / token | **Integracja z prawdziwym OM** (pierwszy E2E); Jakub: idempotencja, odpowiedzi per op | komentarz edytowany offline pojawia się w OM po syncu |
| **4 — konflikty i odporność** | backoff + `next_attempt_at`; `in_flight` recovery; `conflicts` + `ConflictResolutionSheet` (Zachowaj moją / Weź z serwera); wyzwalacze automatyczne; debug menu `FakeSyncApi` | test równoległych aktualizacji i konfliktu na prawdziwym OM | wszystkie testy z §10 zielone |
| **5 — demo i podsumowanie** | próba generalna scenariusza z §12 na emulatorze Androida; poprawki; README pakietu; wkład do dokumentu technicznego (część mobilna) | wspólne demo E2E; propozycja architektury docelowej | scenariusz §12 przechodzi w całości na prawdziwym OM |

**Bufor:** jeśli prawdziwe OM nie jest dostępne w etapie 3, rozwój i testy idą na `FakeSyncApi` bez blokady, a integracja przesuwa się do etapu 4.

---

## 12. Kryteria ukończenia (scenariusz demo ze specyfikacji)

| # | Krok | Odpowiedzialny mechanizm |
|---|---|---|
| 1 | Uruchamiamy OM i aplikację | OM lokalnie, aplikacja na emulatorze Androida (`SYNC_BACKEND=om`, host `10.0.2.2`) |
| 2 | Pobieramy kilka komentarzy klienta | pull → Drift |
| 3 | Wyłączamy internet | tryb samolotowy w emulatorze; `SyncStatus.offline` |
| 4 | Edytujemy komentarz i dodajemy nowy | repozytorium + outbox (transakcja, koalescencja), UUID z klienta |
| 5–6 | Zamykamy i otwieramy aplikację; zmiany obecne | trwałość SQLite, odtworzenie kolejki |
| 7–8 | Przywracamy internet, sync; zmiany w OM | wyzwalacz reconnect / przycisk; push → pull |
| 9 | Ponawiamy te same żądania; brak duplikatów | `opId` + idempotencja serwera; w demo przycisk „Wyślij ponownie ostatnią paczkę” (debug) |
| 10 | Symulujemy konflikt | edycja komentarza w panelu OM (urządzenie B) + edycja offline w aplikacji → `conflict` → `ConflictResolutionSheet` → rozwiązanie i ponowny sync |

---

## 13. Ryzyka i mitygacje

| Ryzyko | Wpływ | Mitygacja |
|---|---|---|
| Opóźnienie backendu / brak środowiska OM | blokada integracji | `FakeSyncApi` zgodny z kontraktem od dnia 2; kontrakt jako jedyne źródło prawdy |
| OM nie przyjmuje ID z klienta | komplikacja `create` i relacji | fallback: lokalny UUID + mapowanie `serverId` w odpowiedzi `create` (kolumna `server_id`) |
| Brak natywnego wersjonowania w encji OM | brak detekcji konfliktów | token `version` = `updatedAt` z serwera lub pole w module mobilnym (decyzja Jakuba); klient niezależny dzięki D3 |
| Standardowe API nie zwraca usunięć | pull nie widzi delete | w PoC pełny pull + porównanie zbiorów albo endpoint pull w module mobilnym |
| Rozjazd stref czasowych / zegarów | błędny kursor | kursor nadaje serwer, klient go tylko przechowuje |
| Rozrost zakresu (framework) | niedowiezienie demo | jedna encja; generyczność tylko tam, gdzie jest tania (`EntityAdapter`) |
| Natywna encja `CustomerComment` w OM okaże się trudna do integracji | opóźnienie E2E | fallback dopuszczony przez specyfikację: własna encja demo przez moduł OM; po stronie klienta zmienia się tylko `EntityAdapter` i `entityType` |
| Emulator Androida nie łączy się z lokalnym OM (HTTP) | brak E2E na emulatorze | `10.0.2.2` zamiast `localhost`; w buildzie debug `network_security_config` dopuszczający cleartext dla `10.0.2.2`; awaryjnie `adb reverse tcp:<port> tcp:<port>` |
| Koalescencja popełni błąd przy scalaniu | utrata zmiany użytkownika | koalescencja wyłącznie dla `pending` w transakcji zapisu; pokrycie wszystkich par z tabeli §6.3 testami |

---

## 14. Decyzje z konsultacji

| Pytanie | Odpowiedź | Wpływ na plan |
|---|---|---|
| Encja demonstracyjna | **Notatka klienta CRM**, po rozmowie z Jakubem: **komentarz** (OM `CustomerComment`, `customers.comment`) | §5.1 tabela `customer_comments`; pytania kontraktowe w §9; fallback w §13 |
| Autor komentarza (ustalenie z Jakubem) | w OM jest tylko `author_user_id`, pola `authorName` nie ma | autor nadawany przez serwer z tokenu, a klient go nie wysyła (ADR 0017) |
| Lokalna baza danych | **Drift / SQLite** | D1; zależności w §3.1 |
| ID rekordów tworzonych offline | **UUID z klienta = ID w OM** | D2; Jakub weryfikuje akceptację ID z zewnątrz; fallback w §13 |
| Wiele zmian offline na tym samym rekordzie | **Łańcuchowanie + koalescencja** | §6.3 (tabela reguł), testy w §10 |
| UX rozwiązywania konfliktu | **„Zachowaj moją” / „Weź z serwera”** z porównaniem wersji | §8 `ConflictResolutionSheet`, test w §10 |
| State management | **Provider + ChangeNotifier** | D10; kontrolery w §4; pakiet sync pozostaje niezależny (Streamy) |
| Środowisko dev i demo | **`FakeSyncApi` + emulator Androida** | D15; §10 tryby fake; §12 kroki 1 i 3; ryzyko cleartext/`10.0.2.2` w §13 |
| Harmonogram | bez dat — etapy według zależności | §11 |

### 14.1. Pozostaje otwarte (do zamknięcia na spotkaniu kontraktowym z Jakubem)
Pytania 1–6 z §9, czyli akceptacja ID z klienta, nośnik wersji, pull przyrostowy i usunięcia, walidacja pól komentarza, autoryzacja mobilna oraz zachowanie przy równoczesnych aktualizacjach. Pozycje D3, D4 i D6–D8 są przyjęte jako założenia klienta. Jeśli kontrakt je zmieni, zmiany dotkną tylko `HttpSyncApi` i DTO, a nie silnika ani bazy.

