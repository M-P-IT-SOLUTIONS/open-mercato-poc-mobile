# Research: Open Mercato pod kątem PoC mobilnego

**Autor:** Jakub Haftaniuk (backend)
**Data:** 25.11.2026
**Źródło:** kod `open-mercato/open-mercato`, gałąź `main`, commit `ffc8ada7` (25.11.2026)
**Cel:** odpowiedzi na 6 pytań otwartych z [`sync-contract.md`](sync-contract.md) (wersja 1, §5; od wersji 2 odpowiedzi są w §6 kontraktu) i z [`plan-wdrozeniowy-mikolaj-dygon.md`](plan-wdrozeniowy-mikolaj-dygon.md) §9.

Ścieżki plików poniżej są względne do katalogu głównego repo Open Mercato.
**Fakt** to coś, co jest w kodzie. **Założenie / propozycja** to moja decyzja projektowa do zatwierdzenia.

---

## TL;DR

| # | Pytanie | Odpowiedź w skrócie |
|---|---|---|
| 1 | Czy OM przyjmie UUID nadany przez telefon? | **Nie** przez standardowe API (schemat `create` nie ma pola `id`, baza nadaje `gen_random_uuid()`). Potrzebne mapowanie `clientId → serverId` w module mobilnym. |
| 2 | Nośnik wersji | **`updated_at`** rekordu. OM ma wbudowany optimistic lock na tym polu (nagłówek `x-om-ext-optimistic-lock-expected-updated-at`, odpowiedź `409`). |
| 3 | Pull przyrostowy z usunięciami | **Standardowe API tego nie daje** (brak filtra „zmienione od”, usunięte rekordy są ukryte). Potrzebny endpoint `pull` w module mobilnym. |
| 4 | Rejestr `opId` | Własna tabela w module mobilnym, wzorowana na `cart_idempotency_keys` z modułu `cart`. TTL: propozycja 30 dni. |
| 5 | Logowanie z telefonu | `POST /api/auth/login` (form-data, `remember=true`) → JWT na 8 h + refresh token na 30 dni; odświeżanie `POST /api/auth/session/refresh`. Tenant i organizacja są w tokenie. |
| 6 | Błędy walidacji | `400 { error, details: <zod issues> }`, konflikt `409 { error: "record_modified", code: "optimistic_lock_conflict", … }`. Moduł mobilny tłumaczy to na `rejected` / `conflict` z kontraktu. |

**Wniosek na pytanie ze specyfikacji (§4.1):** standardowe API wystarczy do **zapisu** (przez komendy OM), ale **nie wystarczy** do synchronizacji offline: brakuje ID z klienta, idempotencji, pull przyrostowego i widoczności usunięć. Dedykowany, cienki moduł `mobile_sync` ma sens. Moduł nie pisze do tabel core, tylko wywołuje istniejące komendy (`customers.comments.*`).

---

## 0. Ważna korekta: „notatka” w OM to `CustomerComment`

W Open Mercato nie ma encji „note”. Notatki na osi czasu klienta to **komentarze**.

**Fakty** (`packages/core/src/modules/customers/data/entities.ts`, encja `CustomerComment`, tabela `customer_comments`):

| Pole (DB) | Typ | Uwagi |
|---|---|---|
| `id` | uuid, `defaultRaw: gen_random_uuid()` | nadaje baza |
| `entity_id` | uuid → `customer_entities` | klient (osoba albo firma) |
| `deal_id` | uuid, null | opcjonalnie powiązanie z dealem |
| `body` | text | treść |
| `author_user_id` | uuid, null | **ID użytkownika, nie nazwa** |
| `appearance_icon`, `appearance_color` | text, null | wygląd w UI |
| `organization_id`, `tenant_id` | uuid | zakres danych |
| `created_at`, `updated_at` | timestamp | `updated_at` ustawiane przy każdej zmianie |
| `deleted_at` | timestamp, null | kolumna jest, ale komenda `delete` usuwa komentarz **fizycznie** (sprawdzone na żywo, §11) |

- Identyfikator typu encji w OM: `customers:customer_comment` (`E.customers.customer_comment`).
- Eventy: `customers.comment.created`, `customers.comment.updated`, `customers.comment.deleted` (`customers/events.ts`).
- API: `GET/POST/PUT/DELETE /api/customers/comments` (`customers/api/comments/route.ts`), uprawnienia `customers.activities.view` / `customers.activities.manage`.
- Komendy: `customers.comments.create`, `.update`, `.delete` (`customers/commands/comments.ts`).

**Walidacja** (`customers/data/validators.ts`, `commentCreateSchema`):
`entityId` (uuid, wymagane), `body` (1–8000 znaków, wymagane), `dealId`, `authorUserId`, `appearanceIcon` (≤100), `appearanceColor` (`#RRGGBB`) – opcjonalne.

**Wpływ na kontrakt:**
- `entityType: "customers.note"` → proponuję **`customers.comment`**.
- Pole `customerId` → po stronie OM to `entityId` (mapowanie może zostać w module mobilnym, nazwa `customerId` na drucie jest OK).
- Pole `authorName` **nie istnieje**. Do wyboru: (a) zwracać `authorUserId` i nazwę dociągać osobno, (b) moduł mobilny dokleja `authorName` w odpowiedzi `pull`. ~~Propozycja: (b)~~ **Ustalone 26.11: (a), czyli `authorUserId`** (ADR-0017 Dygonia). Tak OM przechowuje autora i tak zwraca go jego własne `POST /api/customers/comments`; nazwa użytkownika w OM bywa pusta.

---

## 1. Czy OM przyjmuje ID nadane przez klienta?

**Fakt:** nie przez standardowe API.
- `commentCreateSchema` nie ma pola `id`, a zod domyślnie wycina nieznane pola.
- Komenda `customers.comments.create` tworzy rekord przez `em.create(CustomerComment, {...})` bez `id`, więc ID nadaje baza.
- Odpowiedź `POST` zwraca `{ id, authorUserId }`, czyli serwer zwraca swoje ID.

**Propozycja:** fallback z planu Dygonia (§13), ale **mapowanie trzyma serwer**, nie telefon:
- Moduł mobilny ma tabelę `mobile_sync_id_map (tenant_id, organization_id, entity_type, client_id, server_id)` z unikalnością na `(tenant_id, entity_type, client_id)`.
- Telefon nadal używa swojego UUID wszędzie (push, pull, relacje). Moduł tłumaczy `client_id ↔ server_id` na wejściu i wyjściu.
- Rekordy utworzone w panelu webowym (bez `client_id`) wychodzą w `pull` z `id = server_id`. Telefon i tak traktuje ID jako nieprzezroczysty string, więc to działa.

Dzięki temu **po stronie aplikacji nic się nie zmienia** (decyzja D2 zostaje), a dodatkowa kolumna `server_id` w Drift nie jest potrzebna.

Alternatywa: dopisać do core'a możliwość podania `id` w `commentCreateSchema`. To zmiana w core (wbrew zasadzie §8 specyfikacji), więc dopiero jako PR do OM po PoC.

---

## 2. Co jest nośnikiem wersji?

**Fakt:** `updated_at`. OM ma **wbudowany optimistic lock** (`packages/shared/src/lib/crud/optimistic-lock*.ts`, spec `.ai/specs/implemented/2026-05-25-oss-optimistic-locking.md`):
- Domyślnie **włączony** dla wszystkich encji CRUD (zmienna `OM_OPTIMISTIC_LOCK`, wyłączenie: `off`).
- Klient wysyła oczekiwane `updated_at` w nagłówku **`x-om-ext-optimistic-lock-expected-updated-at`** (ISO).
- Przy niezgodności: **`409`** z ciałem:
  ```json
  { "error": "record_modified", "code": "optimistic_lock_conflict",
    "currentUpdatedAt": "…", "expectedUpdatedAt": "…" }
  ```
- Bez nagłówka sprawdzenia nie ma (mechanizm jest „addytywny”).
- Jest też helper dla komend (`optimistic-lock-command.ts`), gdy zapis idzie przez komendę, a nie przez trasę CRUD.

**Propozycja:** `version` w kontrakcie = `updated_at` w ISO (np. `"2026-11-25T10:15:00.123Z"`). Telefon traktuje to jako nieprzezroczysty token (D3), więc nic się nie zmienia.

**Do sprawdzenia na żywym OM (ryzyko):**
- Odpowiedź `409` z OM **nie zawiera aktualnego rekordu**. Moduł mobilny musi go doczytać sam, żeby zwrócić `serverRecord`.
- Sprawdzenie wersji i zapis to dwa osobne kroki (odczyt `updated_at`, potem zapis w komendzie). Nie widzę blokady wiersza (`SELECT … FOR UPDATE`). Przy dwóch równoczesnych aktualizacjach w tej samej milisekundzie obie mogą przejść. To dokładnie test z §4.3 specyfikacji („dwie równoczesne aktualizacje”), więc trzeba go zrobić na prawdziwym OM. Jeśli przejdą obie, moduł mobilny może serializować operacje na rekordzie blokadą w swojej transakcji.

---

## 3. Pull przyrostowy i usunięcia

**Fakt:** standardowe `GET /api/customers/comments` przyjmuje `page`, `pageSize` (max **100**), `entityId`, `dealId`, `sortField` (`createdAt` / `updatedAt`), `sortDir`.
- **Brak** filtra „zmienione od” (`updatedSince` itp.). Nie znalazłem go ani w trasie, ani w fabryce CRUD (`shared/lib/crud/factory.ts`).
- Usunięte rekordy są **ukryte** (`softDeleteField: 'deletedAt'`). Fabryka ma opcję `allowWithDeleted`, ale trasa komentarzy jej nie włącza.
- Lista zwraca pola w `snake_case` (`entity_id`, `updated_at`, …).

**Wniosek:** potrzebny jest endpoint **`GET /api/mobile_sync/pull`** w module mobilnym:
- kursor = `(updated_at, id)` zakodowany jako nieprzezroczysty string, sortowanie rosnąco,
- zwraca też usunięcia (tombstone). **Korekta po teście na żywo (§11):** komenda `customers.comments.delete` robi `em.remove`, czyli usuwa wiersz, a nie ustawia `deleted_at`. Moduł mobilny musi więc sam prowadzić tabelę usunięć, zasilaną przez operacje `delete` z push i przez subscriber eventu `customers.comment.deleted` (usunięcia z panelu webowego),
- odczyt przez mechanizmy OM z zakresem tenant/organizacja (np. `findWithDecryption`, jak w trasie komentarzy), żeby zadziałało szyfrowanie pól, jeśli jest włączone,
- mapuje ID przez `mobile_sync_id_map` (pkt 1) i oddaje autora jako `authorUserId`.

Klienci (`customers.customer`, tylko odczyt) są w `customer_entities` (`kind: person | company`). Dla nich ten sam mechanizm pull.

---

## 4. Rejestr `opId` (idempotencja)

**Fakt:** standardowe API CRUD **nie ma** idempotencji. Jedyny wzorzec w OM to moduł `cart`:
- `cart/lib/idempotency.ts` + tabela `cart_idempotency_keys` (`@Unique(['cartId', 'key'])`),
- nagłówek `Idempotency-Key`, zapisany wynik + skrót (SHA-256) treści żądania,
- ten sam klucz z inną treścią → `422 idempotency_key_mismatch`.

**Propozycja** (do akceptacji):
- Tabela `mobile_sync_operations`: `tenant_id`, `organization_id`, `user_id`, `op_id`, `request_digest`, `status`, `result` (JSON), `created_at`; unikalność na `(tenant_id, user_id, op_id)` – zgodnie z kontraktem.
- Ten sam `opId` z inną treścią → `rejected` z kodem `IDEMPOTENCY_KEY_MISMATCH` (jak w `cart`).
- **TTL: 30 dni** (tyle, ile żyje refresh token, pkt 5). Starsze wpisy czyści worker. Telefon i tak nie wyśle operacji starszej niż sesja.

**Ryzyko (do sprawdzenia):** kontrakt wymaga zapisu wyniku **w tej samej transakcji** co skutek biznesowy. Komendy komentarzy robią `em.fork()` i własny `flush()`, więc nie dołączą automatycznie do mojej transakcji. Szyna komend ma `transactionalEm` (`shared/lib/commands/command-bus.ts`), ale trzeba sprawdzić, czy komendy komentarzy go respektują. Plan B: najpierw zapisać w rejestrze „w trakcie” (rezerwacja unikalnym kluczem), potem komenda, potem wynik; przy restarcie w połowie rekord wykrywamy przez `mobile_sync_id_map`.

Uwaga: spec OM „Offline Field Mode” (niżej) wprost wymaga, żeby sprawdzenie idempotencji szło **przed** optimistic lockiem. Inaczej ponowienie udanej operacji dostałoby fałszywe `409`. Moduł mobilny musi zachować tę kolejność.

---

## 5. Logowanie aplikacji mobilnej

**Fakty** (`packages/core/src/modules/auth/api/`, `packages/shared/src/lib/auth/server.ts`):
- **Logowanie:** `POST /api/auth/login`, treść jako **form-data** albo `application/x-www-form-urlencoded` (**nie JSON**): `email`, `password`, `remember=true`, opcjonalnie `tenantId`.
  Odpowiedź: `{ ok: true, token: "<JWT>", refreshToken: "<…>", redirect }`. `refreshToken` jest tylko przy `remember=true`.
- **Token dostępu:** JWT ważny **8 h**. Serwer przyjmuje `Authorization: Bearer <JWT>` (a w przeglądarce cookie `auth_token`).
- **Refresh:** `POST /api/auth/session/refresh` z `{ "refreshToken": "…" }` → `{ ok: true, accessToken, expiresIn: 28800 }`. Sesja żyje **30 dni** (`REMEMBER_ME_DAYS`). Limit: 15 odświeżeń na minutę.
- **Ochrona cross-site:** logowanie odrzuca żądania z obcym `Origin` (`isCrossSiteBrowserRequest`). Natywna aplikacja (dio) nie wysyła `Origin` ani `Sec-Fetch-Site`, więc **przechodzi**.
- **Alternatywa:** klucze API (moduł `api_keys`), nagłówek `x-api-key` albo `Authorization: ApiKey …`. Nadają się do integracji serwer–serwer, **nie** do aplikacji z wieloma handlowcami (brak tożsamości użytkownika).
- Tenant i organizacja są w JWT (`tenantId`, `orgId`). Zgodnie z kontraktem moduł mobilny bierze je z tokenu i ignoruje payload.

**Propozycja:** login + refresh jak wyżej. Po stronie aplikacji: `401` → jedna próba refresh → przy porażce stan `authRequired` (jak w ADR-0012).

**Do sprawdzenia:** czy dla użytkownika z MFA logowanie zwraca stan pośredni. W PoC używamy konta bez MFA.

---

## 6. Kody błędów walidacji

**Fakty:**
- Błąd schematu (zod) w trasie CRUD: **`400`** `{ "error": "Invalid input", "details": [ <zod issues: path, message, code> ] }` (`shared/lib/crud/factory.ts`).
- Błędy domenowe z komend: `CrudHttpError(status, { error: "<przetłumaczony komunikat>" })`, np. `400` „Comment id is required”, `404` dla nieistniejącego rekordu.
- Konflikt wersji: `409` z `code: "optimistic_lock_conflict"` (pkt 2).
- Brak uprawnień: `401` / `403`.

**Propozycja mapowania w module mobilnym** (wynik per operacja w `push`):

| Z OM | W kontrakcie |
|---|---|
| zod `400` | `rejected`, `error.code = "VALIDATION_ERROR"`, `details.field` = pierwszy element `path` |
| `409 optimistic_lock_conflict` | `conflict`, `error.code = "VERSION_CONFLICT"`, `serverRecord` + `serverVersion` doczytane przez moduł |
| `404` przy `update`/`delete` | `conflict` z `serverRecord: null` albo z `deletedAt` (zgodnie z regułami fake serwera) |
| `403` dla konkretnego rekordu | `rejected`, `error.code = "FORBIDDEN"` |
| `401` | błąd całego żądania (klasa `auth`) |

---

## 7. Pozostałe ustalenia ze specyfikacji (§4.1, §4.4)

- **Moduł `data_sync`** to **inna rzecz**: hub importu/eksportu z systemami zewnętrznymi (adaptery, kolejka, przebiegi z kursorem, np. Akeneo). Nie nadaje się do synchronizacji telefonu, ale jego zasady warto przejąć: kursor nieprzezroczysty, zapis po każdej paczce, błędy per pozycja.
- **Spec OM „Offline Field Mode”** (`.ai/specs/2026-09-22-offline-field-mode.md`, status: *Specification*, niezaimplementowany). Dotyczy sklepu (storefront, koszyk), nie CRM, ale ma tę samą filozofię co nasz PoC: outbox intencji, paczki z kluczem idempotencji, zatwierdzanie zmian dopiero online, bez last-write-wins. **Warto go pokazać Karwatce jako dowód, że nasz kierunek jest zgodny z ich myśleniem.**
- **Eventy:** `customers.comment.created/updated/deleted` są `persistent`, więc subscriber może na nie reagować. **Push notifications już istnieją** jako pakiety `channel-fcm`, `channel-apns`, `channel-expo`. Zgodnie ze specyfikacją w PoC zostajemy przy pollingu, a sygnał „pobierz nowe dane” przez FCM to naturalny następny krok bez pisania własnego FCM.
- **Rozszerzanie bez ruszania core:** moduł dodaje się w aplikacji OM (`src/modules.ts`, `from: '@app'`), z własnymi trasami API, encjami, migracjami i ACL. Nadpisania cudzych modułów przez `overrides`. Docelowo publikacja w katalogu `modules.openmercato.com`. Aplikację do developmentu tworzy `create-mercato-app`.
- **Do obserwacji:** w OM jest otwarty draft PR „docs(specs): propose CRM notes and activity rollup” (open-mercato/open-mercato#10703). Może zmienić model notatek CRM, więc warto go śledzić.

---

## 8. Proponowane zmiany w `sync-contract.md`

1. `entityType: "customers.note"` → `"customers.comment"`.
2. `version` = `updated_at` w ISO-8601 (nadal nieprzezroczysty dla klienta).
3. ~~`authorName` zostaje na drucie~~ Autor na drucie jako `authorUserId` (OM `author_user_id`), nadawany przez serwer; klient go nie wysyła (ustalone 26.11).
4. Opcjonalne pole `dealId` w notatce (można pominąć w PoC).
5. Nowy kod błędu `IDEMPOTENCY_KEY_MISMATCH` (`rejected`).
6. Sekcja „Logowanie”: `POST /api/auth/login` (form-data), `POST /api/auth/session/refresh`, JWT 8 h, refresh 30 dni.
7. ID z klienta (D2) zostaje bez zmian po stronie aplikacji. Mapowanie robi moduł mobilny.

## 9. Następne kroki (backend)

1. Postawić lokalne OM (Docker) i sprawdzić na żywo: logowanie z emulatora (`10.0.2.2`), `409` przy nieaktualnym nagłówku, dwie równoczesne aktualizacje.
2. Szkielet modułu `mobile_sync`: tabele `mobile_sync_operations` i `mobile_sync_id_map`, trasy `push` i `pull`, ACL. Od początku z podziałem na rdzeń i rejestr adapterów encji (§10), z dwoma adapterami: `customers.customer` i `customers.comment`.
3. Test end-to-end z aplikacją Dygonia (`SYNC_BACKEND=om`).

## 10. Uniwersalny fundament: rdzeń i adaptery (decyzja 25.11.2026)

**Kontekst:** Mężyk doprecyzował po specyfikacji, że sync ma być wspólnym fundamentem pod różne aplikacje zintegrowane z OM (field sales, field service, WMS, mobile commerce). Backend ma być niezależny od technologii klienta (Flutter, React Native, PWA), a kolejne moduły OM mają się dać podpiąć bez przepisywania synchronizacji. Jednocześnie nie budujemy dużego frameworka: jeden działający flow.

**Rozważone warianty:**

| Wariant | Opis | Ocena |
|---|---|---|
| A | Kod pod jedną encję, rozszerzalność tylko opisana w dokumentacji | Najtaniej teraz, ale pierwszą wersję trzeba będzie potem rozplątywać |
| **B (wybrany)** | Rdzeń `mobile_sync` + rejestr adapterów encji, w PoC dwa adaptery | Prawie ten sam koszt co A; kolejna encja = nowy adapter |
| C | Generyczny mechanizm z konfiguracji / automatyczne mapowanie encji OM | Sprzeczne ze specyfikacją §8 („nie tworzymy rozbudowanego frameworka”) |

**Uzasadnienie wyboru B:** podział rdzeń/adapter i tak wynika z kodu OM. Idempotencja, mapowanie ID, kursor i tłumaczenie błędów nie zależą od encji, a komendy, walidacja i odczyt zależą. Rozdzielenie ich od początku prawie nic nie kosztuje.

**Fakty z OM, na których to stoi:** optimistic lock na `updated_at` jest domyślnie włączony dla wszystkich encji CRUD (§2). Dla komentarzy potwierdziłem też osobne komendy (`customers.comments.create/update/delete`), walidator zod i event `customers.comment.deleted` (§0, §3). Komentarze są usuwane fizycznie, więc usunięcia w `pull` pochodzą z tabeli modułu, a nie z `deleted_at` (§11). Że inne encje wyglądają tak samo, to **założenie**: nie sprawdzałem ich.

**Założenia do sprawdzenia:**

- czy adaptery da się rejestrować z innych modułów OM, czy rejestr musi siedzieć w `mobile_sync`;
- które przyszłe encje (zadania, deale, zamówienia) mają optimistic lock i soft delete; dla tych bez soft delete potrzebne jest inne źródło usunięć, np. tabela zasilana eventami `*.deleted`;
- PWA: inne zachowanie ochrony cross-site logowania i CORS (przeglądarka wysyła `Origin`).

Szczegóły podziału i szkic interfejsu adaptera: [`sync-contract.md`](sync-contract.md) §7.

## 11. Testy na żywym OM (26.11.2026)

**Środowisko:** lokalna aplikacja `create-mercato-app` (preset `crm`, `yarn setup --no-infra`), Postgres 17 (pgvector) w Podmanie, konto demo `admin@acme.com`. Skrypt: Node 24 + `fetch`, wszystkie żądania z tokenem `Bearer`.

| # | Test | Wynik | Wniosek |
|---|---|---|---|
| 1 | `POST /api/auth/login` (form-data, `remember=true`) | `200`, pola `ok`, `token`, `refreshToken`, `redirect` | ✅ zgodne z §5 |
| 2 | `POST /api/auth/session/refresh` | `200`, `accessToken`, `expiresIn: 28800` | ✅ zgodne z §5 |
| 3 | `POST /api/customers/comments` | `201 { id, authorUserId }` | ✅ ID nadaje serwer (§1) |
| 4 | Ten sam `POST` drugi raz (zgubiona odpowiedź) | `201`, **drugi rekord** z innym ID | ✅ potwierdza: standardowe API nie ma idempotencji, rejestr `opId` jest konieczny |
| 5 | `PUT` z aktualnym `updated_at` w nagłówku lock | `200 { ok: true }` | ✅ |
| 6 | `PUT` z nieaktualnym `updated_at` | `409 { error: "record_modified", code: "optimistic_lock_conflict", currentUpdatedAt, expectedUpdatedAt }` | ✅ zgodne z §2; ciało nie zawiera rekordu |
| 7 | **Dwa równoczesne `PUT` z tą samą wersją bazową**, 5 prób | **5 na 5: oba `200`**, wygrywa ostatni zapis | ❌ **ryzyko potwierdzone**: lock OM nie chroni przed równoczesnymi zapisami (lost update) |
| 8 | `PUT` bez nagłówka lock | `200` | ✅ sprawdzenie jest opcjonalne; moduł mobilny musi zawsze wysyłać wersję |
| 9 | `POST` z pustym `body` | `400 { error: "Invalid input", details: [ zod issue, path: ["body"] ] }` | ✅ zgodne z §6 |
| 10 | `DELETE` i odczyt z bazy | `200`; wiersza **nie ma w tabeli** | ❌ **korekta**: usunięcie fizyczne, nie soft delete (§3) |

**Dodatkowo:** lista zwraca `updated_at` w formacie Postgresa (`"2026-11-26 17:07:29.609+00"`), a `409` w ISO (`"2026-11-26T17:07:29.895Z"`). Nagłówek lock przyjmuje oba. Moduł mobilny normalizuje wersję do ISO.

**Konsekwencje dla modułu `mobile_sync`:**

1. **Serializacja zapisów na rekordzie.** Przed wywołaniem komendy OM moduł bierze blokadę na `(tenant, entityType, id)`, np. `pg_advisory_xact_lock`, i dopiero wtedy sprawdza wersję. Bez tego dwa telefony mogą nadpisać sobie zmiany bez konfliktu.
2. **Tabela usunięć** (`mobile_sync_tombstones`) zasilana z push `delete` i z subscribera `customers.comment.deleted`. `pull` łączy rekordy z tabeli OM z tą tabelą.
3. **Idempotencja** zostaje jak w §4. Test 4 pokazuje, że bez niej retry tworzy duplikaty.

Czego nie sprawdzałem: logowania z emulatora Androida (`10.0.2.2`), zachowania przy MFA, atomowości rejestru `opId` (wymaga kodu modułu).

## 12. Moduł `mobile_sync`: pierwsza wersja push (26.11.2026)

**Gdzie:** lokalna aplikacja OM, `src/modules/mobile_sync/` (moduł `@app`, wpis w `src/modules.ts`). Od 10.12 kod jest w repo [M-P-IT-SOLUTIONS/mercato-mobile-sync](https://github.com/M-P-IT-SOLUTIONS/mercato-mobile-sync) (§16); ścieżki plików poniżej są względem `src/modules/mobile_sync/` w tym repo.

| Plik | Co robi |
|---|---|
| `migrations/Migration20261126180000_mobile_sync.ts` | tabele `mobile_sync_operations` (rejestr `opId`, unikalność `tenant + user + opId`, hash żądania, zapisany wynik) i `mobile_sync_id_map` (`clientId ↔ serverId`) |
| `lib/types.ts` | interfejs `MobileSyncAdapter` (`load`, `create`, `update`, `delete`), format rekordu na drucie, normalizacja wersji do ISO |
| `lib/adapters/customerComment.ts` | adapter `customers.comment`: zapis przez komendy `customers.comments.*`, odczyt SQL z zakresem tenant + organizacja |
| `lib/registry.ts` | rejestr adapterów |
| `lib/push.ts` | rdzeń: blokada `pg_advisory_xact_lock` na `opId` i na rekordzie → idempotencja → mapowanie ID → kontrola wersji → komenda OM → zapis wyniku |
| `api/push/route.ts` | `POST /api/mobile_sync/push`, tenant i organizacja z tokenu, wymagane uprawnienie `customers.activities.manage` |

**Test na żywo** (skrypt Node, 2 przebiegi, oba z tym samym wynikiem):

| # | Scenariusz | Wynik |
|---|---|---|
| 1 | `create` z UUID nadanym przez telefon | `applied`; rekord wraca z ID telefonu, w OM ma inne ID, mapowanie zapisane |
| 2 | ten sam `create` drugi raz (zgubiona odpowiedź) | `applied`, `replayed: true`; **na serwerze 1 rekord** |
| 3 | ten sam `opId`, inna treść | `rejected`, `IDEMPOTENCY_KEY_MISMATCH` |
| 4 | `update` z aktualną wersją | `applied`, nowa wersja w ISO |
| 5 | `update` z nieaktualną wersją | `conflict`, `VERSION_CONFLICT`, `serverRecord` z aktualną treścią |
| 6 | **dwa równoczesne `update` z tą samą wersją, 5 rund × 2 przebiegi** | **zawsze jeden `applied`, jeden `conflict`** (bez modułu: oba `200`, §11) |
| 7 | `create` z pustą treścią | `rejected`, `VALIDATION_ERROR`, `details.field = "body"` |
| 8 | nieznany `entityType` | `rejected`, `UNKNOWN_ENTITY_TYPE` |
| 9–10 | `delete`, potem `delete` jeszcze raz | oba `applied` (usuwanie idempotentne) |

**Ograniczenia tej wersji:**

- ~~Nie ma `pull` ani tabeli usunięć.~~ Zrobione w §13.
- Zapis w OM i zapis wyniku w rejestrze to dwie transakcje (komendy komentarzy otwierają własny `em.fork()`). Gdy serwer padnie pomiędzy nimi, komentarz w OM już jest, a rejestr i mapowanie ID się wycofają, więc ponowienie `create` zrobi duplikat. Do rozwiązania przez `transactionalEm` w komendach OM albo rezerwację `opId` przed zapisem.
- Brak adaptera `customers.customer` (tylko odczyt) i uprawnień per adapter (na razie jedno uprawnienie na całą trasę).
- Odczyt w adapterze nie odszyfrowuje pól. W tej lokalnej instancji szyfrowanie jest wyłączone (`TENANT_DATA_ENCRYPTION=no`), bo KMS nie działał od pierwszego startu i dane i tak były zapisywane jawnie.
- ~~`authorName` wychodzi `null`~~ Zmienione 26.11: moduł oddaje `authorUserId` zamiast `authorName` (§14).

## 13. Moduł `mobile_sync`: pull i usunięcia (26.11.2026)

**Nowe pliki:**

| Plik | Co robi |
|---|---|
| `migrations/Migration20261126190000_mobile_sync_tombstones.ts` | tabela `mobile_sync_tombstones` (tenant, organizacja, typ, ID z OM, czas usunięcia) |
| `subscribers/customers-comment-deleted.ts` | subscriber eventu `customers.comment.deleted`: zapisuje usunięcie, także zrobione w panelu OM |
| `lib/tombstones.ts` | zapis usunięcia (używa go subscriber i `push` przy `delete`, na wypadek zgubionego eventu) |
| `lib/pull.ts` | rdzeń `pull`: zmiany z adaptera + usunięcia z tabeli, scalone po `(czas, id)`, kursor `base64url("<czas>|<id>")`, tłumaczenie ID z OM na ID telefonu |
| `api/pull/route.ts` | `GET /api/mobile_sync/pull?entityType=&since=&limit=`, uprawnienie `customers.activities.view` |
| adapter `customerComment.ts` | nowa metoda `pullChanges`: komentarze zmienione po kursorze, rosnąco po `(updated_at, id)` |

**Test na żywo** (`test/live/mobile-sync-pull-check.mjs` w repo modułu):

| # | Scenariusz | Wynik |
|---|---|---|
| 1 | pełny pull stronami po 2 | 4 strony, 7 rekordów, bez duplikatów, ostatnia strona `hasMore: false` |
| 2 | pull od ostatniego kursora, nic się nie zmieniło | 0 rekordów, kursor bez zmian |
| 3 | telefon tworzy komentarz (`push`), potem pull | 1 rekord z **ID nadanym przez telefon** |
| 4 | telefon edytuje, potem pull | tylko nowy stan; wersja równa `newVersion` z odpowiedzi `push` |
| 5 | komentarz dodany i **usunięty w panelu OM** (zwykłe API, nie `mobile_sync`) | pull pokazuje go, a potem tombstone z `deletedAt` |
| 6 | telefon usuwa swój komentarz | tombstone z **ID telefonu** |
| 7 | zły kursor / nieznany typ | `400 INVALID_CURSOR` / `400 UNKNOWN_ENTITY_TYPE` |

Test `push` z §12 uruchomiony ponownie po zmianach: wyniki bez zmian.

**Ograniczenia:**

- Usunięcia sprzed włączenia modułu nie mają tombstone'ów. Telefon, który zsynchronizował się wcześniej, ich nie zobaczy (na produkcji: pełny pull przy pierwszym uruchomieniu nowej wersji).
- Kursor oparty na czasie zakłada, że zapis z wcześniejszym `updated_at` nie zostanie zatwierdzony po zapisie z późniejszym. Przy długich transakcjach rekord mógłby zostać pominięty. Typowe rozwiązanie: cofać kursor o kilka sekund (duplikaty są nieszkodliwe, bo klient nadpisuje rekord).
- `updated_at` nadaje aplikacja (zegar Node), a czas usunięcia baza (`clock_timestamp()`). Na jednym serwerze to bez znaczenia, przy kilku instancjach aplikacji warto ujednolicić źródło czasu.
- Przywrócenie usuniętego rekordu (`create` po usunięciu) nie czyści tombstone'a.
- Tombstone'y nie wygasają (brak czyszczenia starych wpisów).

## 14. Uzgodnienie z klientem Dygonia (26.11.2026)

Dygoń na `main` zmienił `customers.note` → `customers.comment` (z migracją lokalnej bazy) i zastąpił `authorName` polem `authorUserId` (ADR-0017). Rozbieżności rozstrzygnięte według zgodności z OM:

| Temat | Było u nas | Było u Dygonia | Przyjęte | Dlaczego |
|---|---|---|---|---|
| Autor komentarza | `authorName` | `authorUserId` | **`authorUserId`** | OM przechowuje `author_user_id`, a jego `POST /api/customers/comments` zwraca `authorUserId` |
| Nazwy pól | camelCase, `customerId` | camelCase, pytanie otwarte | **camelCase, `customerId`** | wejście komend OM jest w camelCase; `entityId` z OM zderzyłoby się z `entityId` (ID rekordu) w kopercie |
| Wersja | `updated_at` ISO | przykłady `"4"`/`"5"` | **`updated_at` ISO** | optimistic lock OM; dla klienta nadal nieprzezroczysty string |
| Pytania otwarte 1–6 | odpowiedzi (§1–§6) | lista pytań | **odpowiedzi** | sprawdzone w kodzie i na żywo |

Przy okazji moduł dostał adapter `customers.customer` (tylko odczyt: `displayName`, `kind`, usunięcia z `deleted_at`). Aplikacja Dygonia pobiera klientów, więc bez niego jej cykl synchronizacji z prawdziwym OM dostawałby `400 UNKNOWN_ENTITY_TYPE`.

Testy po zmianach: skrypt `push` (bez zmian w wynikach), skrypt `pull` (+ `authorUserId` w komentarzu, `customers.customer`: pull działa, push → `READ_ONLY_ENTITY`), `dart test` w `om_offline_sync` (44/44), `flutter test` (1/1), `flutter analyze` (bez uwag).

## 15. Test end-to-end: aplikacja na Androidzie + OM z modułem (26.11.2026)

Emulator Androida (API 36), aplikacja z `--dart-define=SYNC_BACKEND=om`, `OM_BASE_URL=http://10.0.2.2:3000` i tokenem konta demo; lokalne OM z modułem `mobile_sync`.

| Krok (specyfikacja §7) | Wynik |
|---|---|
| pobranie danych | komentarze i klienci z OM w aplikacji |
| offline (tryb samolotowy): edycja + nowy komentarz | zapis lokalny, kolejka 2, lista klientów dostępna offline |
| restart aplikacji | zmiany i kolejka zachowane |
| online + synchronizacja | oba komentarze w OM, każdy jeden raz |
| konflikt (telefon offline, zmiana tego samego komentarza przez zwykłe API OM) | aplikacja pokazuje obie wersje; „Zachowaj moją” zapisuje wersję telefonu w OM |
| usunięcie w panelu OM | komentarz znika z telefonu po synchronizacji (tombstone z subscribera) |

Drobne uwagi do UI klienta (poprawione tego samego dnia w `lib/features/comments/comment_edit_screen.dart`): długa wersja ISO nie mieściła się w nagłówku ekranu edycji (overflow), więc stoi teraz w osobnej linii; przy zmianach czekających lub w konflikcie etykieta brzmi „wersja bazowa” zamiast „wersja serwera”, bo to wersja, na której bazował telefon (aktualna wersja serwera jest w arkuszu konfliktu). Aplikacja używa stałego tokenu (`OM_API_TOKEN`), bez logowania i odświeżania z §5 kontraktu.

## 16. Moduły w osobnych repozytoriach i logowanie przez QR (10.12.2026)

**Decyzja:** backend to dwa moduły OM, każdy we własnym prywatnym repozytorium organizacji, w układzie [`create-mercato-module`](https://github.com/open-mercato/create-mercato-module) (`package.json` z `mercatoModule`, kod w `src/modules/<id>`). Na razie używane lokalnie, bez publikacji (`"private": true`); później `npx create-mercato-module publish <id>` i wpis w katalogu `modules.openmercato.com`. Kod usunięty z `backend/` tego repo, żeby nie było kopii.

| Repozytorium | Moduł | Zmiany względem §12–§14 |
|---|---|---|
| [mercato-mobile-sync](https://github.com/M-P-IT-SOLUTIONS/mercato-mobile-sync) | `mobile_sync` | własne uprawnienie `mobile_sync.sync` (admin, employee) zamiast pożyczonych z modułu klientów; uprawnienia per adapter (`features.read/write`) sprawdzane przez RBAC OM; publiczna rejestracja adapterów |
| [mercato-mobile-auth](https://github.com/M-P-IT-SOLUTIONS/mercato-mobile-auth) | `mobile_auth` | nowy: logowanie aplikacji przez kod QR z panelu OM (kontrakt §5.1) |

**Logowanie przez QR, jak działa:** strona w panelu OM tworzy jednorazowy kod (256 bitów, 120 s, w bazie tylko SHA-256, nowy kod anuluje poprzedni) i pokazuje go jako QR z adresem serwera. Aplikacja wysyła kod na `POST /api/mobile_auth/pair`; kod jest zajmowany atomowo, sesja powstaje przez `authService.createSession` OM (ten sam mechanizm co `auth/autologin`), telefon trafia do modułu `devices`, logowanie idzie do audytu (`auth.login.success`). Trasa publiczna ma limit 10 prób na minutę i jeden komunikat dla każdego nieważnego kodu.

**Testy na żywo (lokalne OM 0.10.1):** 10 scenariuszy API (tworzenie, status, logowanie telefonu, wywołanie API i refresh tokenem telefonu, ponowne użycie odrzucone, starszy kod anulowany, zły kod, zła treść, brak tworzenia bez logowania) + wygasły kod odrzucony + `429` po 10 próbach; strona w panelu sprawdzona w przeglądarce (QR, odliczanie, „Połączono: Pixel 8”) na desktopie i szerokości telefonu. `mobile_sync` po zmianie uprawnień: skrypty push/pull bez zmian w wynikach.

**Ustalenia z OM przy okazji:**

- `create-mercato-module link` łączy repo modułu z aplikacją przez dowiązanie; ręcznie można też skopiować `src/modules/<id>`.
- W presecie `crm` (0.10.1) włączenie modułu `devices` wymaga też `translations`: bez niego indeksator OM przy rejestracji urządzenia szuka tabeli `entity_translations` i panel pokazuje ostrzeżenie o schemacie bazy.

**Aplikacja (dodane 10.12):** ekran „Połącz z Open Mercato” przy braku sesji, skaner QR (`mobile_scanner`) i pole „wklej link”, zapis sesji w `flutter_secure_storage`, adres serwera z kodu, odświeżanie tokenu przy `401` (jedna próba, `HttpSyncApi.create(refreshAccessToken:)`), „Rozłącz to urządzenie”. Testy: `dart test` w pakiecie 48/48 (4 nowe na odświeżanie), `flutter test` 8/8 (7 nowych: parsowanie linku, ekran „Połącz”), `flutter analyze` czysto. Na emulatorze z lokalnym OM: aplikacja zbudowana **bez** tokenu → ekran „Połącz” → link z kodu → zalogowana i zsynchronizowana; sesja przetrwała restart; „Rozłącz” wraca do „Połącz” i po restarcie sesji nie ma; zepsuty token zastąpiony nowym z refresh tokenu, synchronizacja przeszła. Kamera emulatora (wirtualna scena) działa, ale skanu plakatu nie dało się zautomatyzować: kamerą sceny steruje się myszą/klawiaturą w oknie emulatora.

**Kod 6-cyfrowy (10.12, wieczór):** pole „wklej link” okazało się bezużyteczne dla człowieka (panel nigdzie nie pokazuje linku), więc zastąpił je kod 6-cyfrowy pod QR. Serwer: kolumna `short_code_hash` (HMAC z `JWT_SECRET`, bo milion kodów da się odwrócić z samego SHA-256), unikalny indeks wśród `pending`, globalny limit błędnych kodów (`rateLimiterService`, 30/min, klucz `global`). Sprawdzone: `pairing-check.mjs` (kod 6-cyfrowy loguje, drugi raz `400`, `code` + `shortCode` naraz `400 VALIDATION_ERROR`), `short-code-limit-check.mjs` przy limicie 3: `400, 400, 400, 429, 429`; na emulatorze kod z panelu (`718 318`) przepisany w aplikacji → zalogowana i zsynchronizowana, panel pokazał „Połączono”.

**Otwarte:** potwierdzenie w panelu po zeskanowaniu (ochrona przed sfotografowanym kodem); zachowanie przy MFA z modułu enterprise (**założenie**: panel jest już zalogowany z MFA); skan na prawdziwym telefonie (potrzebny adres serwera osiągalny z telefonu i HTTPS albo wyjątek cleartext); nazwy paczek npm (`@mpitsol/…` to propozycja) i licencja do decyzji firmy.

