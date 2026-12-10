# Kontrakt synchronizacji: aplikacja mobilna ↔ Open Mercato

**Status:** wersja 2 (25.11.2026). Propozycja strony mobilnej uzupełniona o odpowiedzi backendu (Jakub Haftaniuk) na podstawie kodu Open Mercato: [`research-open-mercato.md`](research-open-mercato.md). Punkty z §6 trzeba jeszcze sprawdzić na uruchomionym OM. Podział na rdzeń i adaptery encji: §7.
**Implementacja referencyjna:**
- klient: `packages/om_offline_sync/lib/src/api/` (`contract.dart`, `http_sync_api.dart`),
- serwer (fake, zgodny z kontraktem): `packages/om_offline_sync/lib/src/fake/fake_open_mercato_server.dart`.

Fake serwer to wykonywalna specyfikacja zachowania backendu. Testy w `packages/om_offline_sync/test/` opisują oczekiwane odpowiedzi w każdym scenariuszu.

---

## 1. Zasady ogólne

| Zasada | Szczegóły |
|---|---|
| Autoryzacja | `Authorization: Bearer <JWT>`, natywna autoryzacja OM (logowanie i odświeżanie: §5). **Tenant i organizacja wyłącznie z tokenu.** Klient nigdy nie wysyła `tenantId`/`organizationId`, a serwer ignorowałby je, gdyby się pojawiły. |
| Identyfikatory rekordów | UUID generowany przez klienta (`entityId`) jest ID rekordu **na drucie** (decyzja D2). OM nie przyjmuje ID z zewnątrz, więc moduł `mobile_sync` trzyma mapowanie `clientId ↔ serverId` i tłumaczy je na wejściu i wyjściu. Rekordy utworzone w panelu OM mają na drucie `id` = ID z OM. Klient traktuje ID jako nieprzezroczysty string. |
| Wersja rekordu | Nieprzezroczysty string (`version`). Klient go nie interpretuje, tylko odsyła jako `baseVersion`. W OM jest to `updated_at` rekordu w ISO-8601 UTC (np. `"2026-11-25T10:15:00.123Z"`). Serwer sprawdza go wbudowanym optimistic lockiem OM. |
| Idempotencja | `opId` (UUID) jest unikalny w zakresie tenant + użytkownik. Serwer zapisuje wynik operacji w tabeli modułu `mobile_sync`, docelowo **w tej samej transakcji** co skutek biznesowy (do sprawdzenia, §6). Ponowny `opId` zwraca zapisany wynik z `replayed: true` i nie wykonuje operacji ponownie. Ten sam `opId` z inną treścią daje `rejected` z kodem `IDEMPOTENCY_KEY_MISMATCH`. Sprawdzenie idempotencji jest **przed** sprawdzeniem wersji, żeby ponowienie udanej operacji nie dało fałszywego konfliktu. Wpisy są przechowywane 30 dni. |
| Konflikty | Optymistyczna kontrola współbieżności: `baseVersion` ≠ bieżąca wersja daje `status: conflict` z aktualnym stanem serwera. **Bez last-write-wins.** |
| Walidacja | Serwer jest źródłem prawdy (Command Pattern / walidatory OM). Błąd walidacji jednej operacji daje `status: rejected` tylko dla niej, a reszta paczki jest przetwarzana. |
| Zapisy | Wyłącznie przez mechanizmy OM (komendy, walidacja, eventy). Żadnych bezpośrednich zapisów do tabel core. |
| Pola nadawane przez serwer | Np. autor komentarza (`authorUserId` = OM `author_user_id`) pochodzi z uwierzytelnionego użytkownika. Klient go nie wysyła, a wartości przysłane przez klienta serwer ignoruje. |
| Daty | ISO-8601 UTC. |

## 2. Typy encji

| `entityType` | Kierunek | Pola biznesowe (wire) | Encja w OM |
|---|---|---|---|
| `customers.customer` | tylko pull | `displayName`, `kind` (`person`/`company`) | `CustomerEntity` (`customer_entities`) |
| `customers.comment` | push + pull | zapis: `customerId`, `body`; tylko odczyt: `authorUserId` | `CustomerComment` (`customer_comments`) |

`customers.comment` odpowiada encji OM `CustomerComment` (to, co w UI nazywaliśmy „notatką”; encji „note” w OM nie ma).

- `customerId` na drucie = `entityId` w OM (klient: osoba albo firma).
- `body`: wymagane, 1–8000 znaków (walidacja OM).
- `authorUserId` = OM `author_user_id`: nadaje je komenda OM z tokenu, a po stronie klienta jest `null`, dopóki komentarz nie zostanie potwierdzony. Klient go nie wysyła; serwer ignoruje je w payloadzie. Innego pola autora (np. nazwy) nie ma (ADR-0017). Tak samo OM przechowuje autora i tak zwraca go jego własne `POST /api/customers/comments`.
- `customers.customer` jest w OM usuwany miękko (`deleted_at`), więc usunięcia klientów idą w `pull` jako rekordy z `deletedAt`.
- Poza zakresem PoC (OM je ma, klient pomija): `dealId`, `appearanceIcon`, `appearanceColor`.

**Nazwy pól na wire (pytanie 7):** camelCase (`customerId`, `authorUserId`), spójnie z resztą kontraktu i z wejściem komend OM (zod w OM przyjmuje camelCase, np. `entityId`, `authorUserId`). snake_case (`entity_id`) zwracają tylko listy OM. Klient na drucie widzi `customerId`, a nie OM-owe `entityId`, bo `entityId` w kopercie operacji to ID rekordu. Tłumaczenie robi adapter w module `mobile_sync`. Po stronie klienta mapowanie siedzi w handlerach encji (`CustomerCommentsHandler`, `CustomersHandler`).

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
      "baseVersion": "2026-11-25T09:58:12.481Z",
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
      "newVersion": "2026-11-25T10:15:01.204Z",
      "record": { "id": "b7e3d5c1-…", "version": "2026-11-25T10:15:01.204Z", "updatedAt": "…", "deletedAt": null,
                  "customerId": "…", "body": "Nowa treść", "authorUserId": "…" }
    },
    {
      "opId": "…",
      "status": "conflict",
      "entityId": "…",
      "error": { "code": "VERSION_CONFLICT", "message": "Version mismatch" },
      "serverVersion": "2026-11-25T10:02:44.910Z",
      "serverRecord": { "id": "…", "version": "2026-11-25T10:02:44.910Z", "updatedAt": "…", "deletedAt": null, "body": "…" }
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
| `rejected` | walidacja / uprawnienia do rekordu / typ tylko do odczytu / `opId` użyty z inną treścią | operacja `failed`, bez automatycznego retry; użytkownik poprawia dane albo odrzuca zmiany |

Kody `error.code` i ich źródło w OM:

| `error.code` | `status` | Skąd w OM |
|---|---|---|
| `VALIDATION_ERROR` | `rejected` | `400 { error, details: [zod issues] }`; `details.field` = pierwszy element `path` |
| `FORBIDDEN` | `rejected` | `403` dla konkretnego rekordu albo brak uprawnienia do zapisu danego typu (§7) |
| `READ_ONLY_ENTITY` | `rejected` | push dla typu tylko do odczytu (`customers.customer`) |
| `IDEMPOTENCY_KEY_MISMATCH` | `rejected` | ten sam `opId` z inną treścią (wzorzec z modułu `cart` OM) |
| `VERSION_CONFLICT` | `conflict` | `409 { code: "optimistic_lock_conflict" }`; OM nie zwraca rekordu, więc `serverRecord` doczytuje moduł `mobile_sync` |
| `VERSION_CONFLICT` | `conflict` | `404` przy `update` (rekord nie istnieje albo usunięty): `serverRecord: null` albo z `deletedAt`, zgodnie z regułami poniżej |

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
    { "id": "…", "version": "2026-11-25T10:15:00.123Z", "updatedAt": "2026-11-25T10:15:00.123Z", "deletedAt": null,
      "customerId": "…", "body": "…", "authorUserId": "…" }
  ],
  "nextCursor": "MjAyNi0xMS0yNVQxMDoxNTowMC4xMjMwMDBafGIzZjQ…",
  "hasMore": false
}
```

- Kursor jest **nieprzezroczysty** i nadaje go serwer. W OM: zakodowana para `(updated_at, id)`, sortowanie rosnąco. Klient go tylko przechowuje.
- Ten endpoint jest w module `mobile_sync`, bo standardowe `GET /api/customers/comments` nie ma filtra „zmienione od”, ukrywa usunięte rekordy i ma limit `pageSize` 100. Moduł czyta dane przez mechanizmy OM (zakres tenant/organizacja, odszyfrowanie pól), tłumaczy ID (§1) i nazwy pól (§2).
- Zwracany jest **bieżący stan** rekordów zmienionych po kursorze, uporządkowany rosnąco po kursorze.
- Usunięcia muszą być widoczne (`deletedAt` ≠ `null`, tombstone). Inaczej pull przyrostowy ich nie zobaczy. OM usuwa komentarze **fizycznie** (sprawdzone 26.11), więc tombstone'y pochodzą z tabeli usunięć w module `mobile_sync`, zasilanej przez push `delete` i event `customers.comment.deleted`.
- Wariant minimalny (pierwsza iteracja): pełna lista bez `since`, `hasMore: false`. Klient działa tak samo.
- **Stan 26.11:** endpoint działa w module `mobile_sync` z kursorem i usunięciami (także z panelu OM). Wersja i `updatedAt` w ISO-8601, `nextCursor` jak w przykładzie jest nieprzezroczystym stringiem (research §13). Błędy: `400 INVALID_CURSOR`, `400 UNKNOWN_ENTITY_TYPE`.

## 5. Logowanie (natywne endpointy OM)

| Krok | Żądanie | Odpowiedź |
|---|---|---|
| Logowanie | `POST /api/auth/login`, treść **form-data** albo `application/x-www-form-urlencoded` (nie JSON): `email`, `password`, `remember=true`, opcjonalnie `tenantId` | `{ "ok": true, "token": "<JWT>", "refreshToken": "<…>", "redirect": "…" }` |
| Wywołania API | `Authorization: Bearer <JWT>` | — |
| Odświeżenie | `POST /api/auth/session/refresh`, JSON `{ "refreshToken": "…" }` | `{ "ok": true, "accessToken": "<JWT>", "expiresIn": 28800 }` |

- JWT ważny **8 h**, refresh token **30 dni** (`REMEMBER_ME_DAYS`). Refresh ma limit 15 wywołań na minutę.
- Klient: `401` → jedna próba odświeżenia → przy porażce stan `authRequired` (ADR-0012). Refresh token przechowywany w `flutter_secure_storage` (D13).
- Stan klienta na 26.11: w trybie `SYNC_BACKEND=om` aplikacja bierze token z `--dart-define=OM_API_TOKEN` (bez logowania i odświeżania). Na demo wystarczy, ale JWT OM wygasa po 8 h. Od 10.12 bez tego tokenu aplikacja loguje się kodem QR (§5.1) i odświeża token sama.
- Natywna aplikacja nie wysyła `Origin`, więc przechodzi przez ochronę cross-site logowania OM.
- Klucze API OM (`x-api-key`) nie nadają się do aplikacji, bo nie niosą tożsamości handlowca.

### 5.1 Logowanie przez kod QR (moduł `mobile_auth`)

Zalecany sposób logowania aplikacji: bez wpisywania hasła na telefonie i bez adresu serwera wbudowanego w aplikację. Zastępuje stały token z `OM_API_TOKEN`. Moduł: [M-P-IT-SOLUTIONS/mercato-mobile-auth](https://github.com/M-P-IT-SOLUTIONS/mercato-mobile-auth).

1. Użytkownik zalogowany w panelu OM otwiera **Aplikacja mobilna → Logowanie w aplikacji mobilnej** i klika „Pokaż kod QR”.
2. Aplikacja skanuje kod. Zawartość QR:

   ```
   openmercato-mobile://pair?server=<adres serwera>&code=<kod>
   ```

   `server` to adres bazowy OM dla wszystkich dalszych wywołań (na emulatorze `http://10.0.2.2:3000`), `code` to jednorazowy kod (43 znaki, base64url). Kod jest ważny **120 s** i działa **raz**; nowy kod w panelu unieważnia poprzedni.
3. Aplikacja wywołuje `POST {server}/api/mobile_auth/pair`, JSON:

   ```json
   { "code": "…", "deviceId": "<stały UUID instalacji>", "platform": "android",
     "deviceName": "Pixel 8", "clientAppVersion": "0.1.0", "osVersion": "16" }
   ```

   `deviceId` i `platform` (`ios` / `android` / `web`) są wymagane, reszta opcjonalna.

   **Kod 6-cyfrowy (od 10.12):** panel pokazuje pod QR także kod `123 456` (to samo logowanie, ten sam czas życia, jednorazowy). Gdy nie da się zeskanować, użytkownik wpisuje go w aplikacji, a ta wysyła `"shortCode": "123456"` zamiast `"code"` (dokładnie jedno z nich). Cyfry nie zawierają adresu serwera, więc aplikacja bierze go z konfiguracji (`OM_BASE_URL` z pliku `.env` przy budowaniu, `--dart-define-from-file=.env`; użytkownik go nie zmienia). Serwer trzyma tylko HMAC kodu, kody aktywne w tej samej chwili są unikalne, a błędne kody 6-cyfrowe mają dodatkowo **globalny** limit na cały serwer (domyślnie 30 na minutę, `MOBILE_AUTH_SHORT_CODE_FAILURES_PER_MINUTE`), bo milion kombinacji da się zgadywać z wielu adresów IP.
4. Odpowiedź `200`:

   ```json
   { "ok": true, "token": "<JWT>", "refreshToken": "<…>", "expiresIn": 28800,
     "tenantId": "…", "organizationId": "…", "userId": "…" }
   ```

   Od tej chwili jak po zwykłym logowaniu: `Authorization: Bearer <JWT>`, odświeżanie przez `POST /api/auth/session/refresh` (tabela wyżej). Aplikacja zapisuje `server`, `token` i `refreshToken` w `flutter_secure_storage`.

| Błąd `pair` | Znaczenie | Reakcja klienta |
|---|---|---|
| `400 INVALID_PAIRING_CODE` | kod nieznany, użyty, zastąpiony albo wygasły (jedna odpowiedź dla wszystkich) | „Kod nieważny, wygeneruj nowy w panelu” |
| `400 VALIDATION_ERROR` | brak `deviceId` / `platform` albo zły format | błąd aplikacji |
| `403 ACCOUNT_UNAVAILABLE` | konto albo tenant nieaktywne | komunikat dla użytkownika |
| `429` | za dużo prób (10 na minutę z jednego IP) | odczekać |
| `429 TOO_MANY_ATTEMPTS` | za dużo błędnych kodów 6-cyfrowych na całym serwerze | odczekać minutę albo zeskanować QR |

Telefon pojawia się na liście urządzeń użytkownika w OM (moduł `devices`). Panel sam pokazuje „Połączono: <deviceName>”.

**Stan klienta (10.12):** zaimplementowane w aplikacji PoC. Bez `OM_API_TOKEN` aplikacja startuje od ekranu „Połącz z Open Mercato” (skaner QR `mobile_scanner` albo wpisanie kodu 6-cyfrowego), zapisuje `server`, token, refresh token i stały `deviceId` instalacji w `flutter_secure_storage`, wszystkie wywołania kieruje na `server` z kodu, a przy `401` raz odświeża token i powtarza żądanie (ADR-0012). „Narzędzia demo → Rozłącz to urządzenie” usuwa sesję i dane lokalne.

## 6. Odpowiedzi backendu i punkty do sprawdzenia

Odpowiedzi na pytania otwarte z poprzedniej wersji (szczegóły i ścieżki w kodzie OM: [`research-open-mercato.md`](research-open-mercato.md)):

| # | Pytanie | Odpowiedź |
|---|---|---|
| 1 | Czy OM przyjmuje ID nadane przez klienta? | Nie. Mapowanie `clientId ↔ serverId` w module `mobile_sync` (§1). Klient bez zmian. |
| 2 | Nośnik wersji | `updated_at` w ISO-8601, optimistic lock OM (§1). |
| 3 | Pull przyrostowy z usunięciami | Standardowe API go nie daje; endpoint `pull` w module `mobile_sync` (§4). |
| 4 | Rejestr `opId` i TTL | Tabela modułu `mobile_sync`, unikalność `(tenant, użytkownik, opId)`, 30 dni (§1). |
| 5 | Logowanie i odświeżanie tokenu | Natywne endpointy OM (§5). |
| 6 | Kody błędów | Tabela kodów w §3. |
| 7 | Nazwy pól na wire, pole klienta w `CustomerComment` | camelCase; pole klienta w OM to `entityId` (w listach `entity_id`), na drucie `customerId` (§2). |

Do sprawdzenia na uruchomionym OM (ryzyka, nie blokują kontraktu):

1. ~~**Równoczesne aktualizacje.**~~ **Sprawdzone 26.11: problem jest.** Dwa równoczesne `PUT` z tą samą wersją przeszły oba w 5 na 5 prób (research §11). Moduł `mobile_sync` serializuje zapisy na rekordzie blokadą w bazie i dopiero pod nią sprawdza wersję.
2. **Atomowość rejestru `opId`.** Komendy komentarzy OM otwierają własny kontekst bazy. Jeśli nie da się ich objąć jedną transakcją z zapisem wyniku, moduł najpierw rezerwuje `opId`, a przerwaną operację rozpoznaje po mapowaniu ID.
3. **Logowanie z emulatora** przez `10.0.2.2` i konto bez MFA.

## 7. Rozszerzalność: rdzeń i adaptery encji

**Decyzja (25.11.2026, po rozmowie z Mężykiem):** synchronizacja ma być wspólnym fundamentem pod różne aplikacje mobilne zintegrowane z OM (field sales, field service, WMS, mobile commerce), a nie mechanizmem pod jeden flow. Aplikacje różnią się interfejsem i logiką biznesową, wspólny jest **sposób synchronizacji**. W PoC nie budujemy frameworka (specyfikacja §8): robimy jeden działający flow, ale z podziałem na rdzeń i adaptery, żeby kolejna encja była nowym adapterem, a nie zmianą rdzenia.

### Niezależność od technologii klienta

- Protokół to zwykły HTTP + JSON, token `Bearer` w nagłówku i koperta operacji z §3. Nic w kontrakcie nie zależy od Fluttera; z tego samego API może korzystać React Native albo PWA.
- Kontrakt opisuje tylko format na drucie. Lokalna baza, outbox i strategia ponowień to sprawa klienta (tu: Flutter + Drift).
- Moduł `mobile_sync` publikuje swoje trasy w OpenAPI, tak jak pozostałe moduły OM.
- **Do sprawdzenia dla PWA:** przeglądarka wysyła nagłówek `Origin`, więc ochrona cross-site logowania OM (§5) i CORS zadziałają inaczej niż dla aplikacji natywnej. Inaczej też przechowuje się refresh token. W PoC tego nie testujemy.

### Podział modułu `mobile_sync`

| Część | Odpowiada za | Zależy od typu encji? |
|---|---|---|
| **Rdzeń** | trasy `push` i `pull`, autoryzacja i zakres tenant/organizacja z tokenu, rejestr `opId` (idempotencja), mapowanie `clientId ↔ serverId`, kolejność operacji w paczce, kursor `pull`, tłumaczenie błędów na kody z §3 | nie |
| **Adapter encji** | jedna klasa na `entityType`: walidacja payloadu, wywołanie komend OM (create/update/delete), odczyt rekordów do `pull`, tłumaczenie pól OM ↔ drut, wymagane uprawnienia RBAC, flaga „tylko odczyt” | tak |

Rdzeń wybiera adapter po `entityType` z rejestru. Dodanie encji z innego modułu OM (np. zlecenia serwisowego) to nowy adapter i wpis w rejestrze; rdzeń i kontrakt zostają bez zmian.

Interfejs adaptera w implementacji (`src/modules/mobile_sync/lib/types.ts` w [mercato-mobile-sync](https://github.com/M-P-IT-SOLUTIONS/mercato-mobile-sync)). Kontrolę wersji, blokadę, mapowanie ID i kursor robi rdzeń, więc adapter jest prosty:

```ts
interface MobileSyncAdapter {
  entityType: string                 // 'customers.comment'
  readOnly: boolean                  // true → push zwraca READ_ONLY_ENTITY
  features: { read: string[]; write: string[] }   // uprawnienia OM wymagane dla tego typu
  load(ctx, serverId): Promise<WireRecord | null>
  create(ctx, payload): Promise<string /* serverId z OM */>
  update(ctx, serverId, payload): Promise<void>
  delete(ctx, serverId): Promise<void>
  pullChanges(ctx, after, limit): Promise<PullChange[]>   // rosnąco po (czas zmiany, id)
}
```

Uprawnienia: obie trasy wymagają `mobile_sync.sync` (domyślnie admin i employee), a każdy typ dodatkowo swoich uprawnień OM (`features`): brak uprawnienia do zapisu daje dla operacji `rejected` z `FORBIDDEN`, brak uprawnienia do odczytu daje `403 FORBIDDEN` dla `pull`. Komentarze: odczyt `customers.activities.view`, zapis `customers.activities.manage`; klienci: `customers.people.view` i `customers.companies.view`.

### Domyślne zachowanie i wyjątki

- **Wersja:** domyślnie `updated_at` i optimistic lock OM (§1). Encja, która go nie ma, potrzebuje w adapterze własnej kontroli wersji.
- **Usunięcia w `pull`:** tabela usunięć w rdzeniu `mobile_sync`, zasilana przez push `delete` i eventy `*.deleted` z OM. Tak musi działać już `customers.comment`, bo OM usuwa komentarze fizycznie. Encja z prawdziwym soft delete może zamiast tego czytać `deleted_at`.
- **Encje, których nie da się sensownie edytować wersjami** (np. stany magazynowe jako przyrosty „+5 / −2”), wymagają osobnych typów operacji. To poza zakresem PoC; kontrakt dopuszcza to, bo `op` i `payload` interpretuje adapter.
- **Nieznany `entityType`** → w `push` `rejected` z kodem `UNKNOWN_ENTITY_TYPE`, w `pull` `400 UNKNOWN_ENTITY_TYPE` (moduł tak robi; fake serwer go dziś nie zwraca).

### Zakres PoC

Dwa adaptery: `customers.customer` (tylko odczyt) i `customers.comment` (push + pull), zgodnie z §2. Oba działają w module (stan 26.11).

### Do sprawdzenia

1. Czy adapter da się zarejestrować z innego modułu OM (bez zmiany `mobile_sync`), czy rejestr musi być w samym module.
2. Które encje OM, które mogą się przydać później (zadania, deale, zamówienia), mają optimistic lock na `updated_at` i soft delete.

### Strona klienta

Silnik ma już rejestr handlerów (`SyncEntityHandler`), co pasuje do podziału rdzeń/adaptery. Tabele danych (`Customers`, `CustomerComments`) są zdefiniowane w bazie wewnątrz pakietu `om_offline_sync`, więc inna aplikacja musiałaby zmieniać sam pakiet, żeby dodać swoje encje (ADR-0016: do wydzielenia, gdy dojdą kolejne encje).
