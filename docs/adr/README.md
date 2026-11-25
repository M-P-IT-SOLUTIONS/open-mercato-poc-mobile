# Decyzje techniczne (ADR-lite)

Krótkie zapisy decyzji wymagane przez specyfikację (§8: „Decyzje techniczne zapisujemy wraz z krótkim uzasadnieniem”). Pełny kontekst jest w `docs/plan-wdrozeniowy-mikolaj-dygon.md` §3 i §14.

| # | Decyzja | Uzasadnienie | Konsekwencje |
|---|---|---|---|
| 0001 | **Encja demo: notatka klienta CRM** (`customers.note`) + read-only cache klientów (`customers.customer`) | realny przypadek użycia z relacją do klienta | aplikacja pobiera też klientów (pull-only), żeby offline dało się wybrać klienta dla nowej notatki |
| 0002 | **Drift (SQLite)** jako lokalna baza i jedyne źródło odczytu dla UI | relacje, transakcje, migracje, reaktywne `watch()`, testy na bazie w pamięci; Isar porzucony, Hive bez transakcji i relacji | generowany kod (`build_runner`); daty zapisywane jako unix-seconds |
| 0003 | **UUID z klienta = ID w OM** | brak mapowania ID tymczasowych; `create` naturalnie idempotentny; relacje offline | wymaga akceptacji ID z zewnątrz przez OM (pytanie otwarte) |
| 0004 | **Wersja jako nieprzezroczysty token** (`String`) | klient niezależny od implementacji wersjonowania w OM | porównanie wersji wyłącznie po stronie serwera |
| 0005 | **Outbox w tej samej bazie, zapis w jednej transakcji** z rekordem | atomowość: nie ma zmian bez operacji ani operacji bez zmian | repozytoria zawsze piszą przez `OutboxStore.enqueue` |
| 0006 | **Koalescencja + łańcuchowanie wersji** dla wielu zmian jednego rekordu | mniej requestów, brak fałszywych konfliktów | koalescencja tylko dla operacji, których serwer na pewno nie wykonał (`pending` z `attempts == 0` albo `failed`); po `applied` następne operacje rekordu dostają `baseVersion = newVersion` |
| 0007 | **Kolejność: FIFO, blokada per rekord** | operacje zależne zachowują kolejność, a jeden zablokowany rekord nie blokuje całej kolejki | `failed`/`conflict` wstrzymują tylko kolejne operacje tego samego rekordu |
| 0008 | **Push paczką, wynik per `opId`** | mniej round-tripów, częściowy sukces | serwer musi przetwarzać operacje po kolei i zwracać wynik dla każdej |
| 0009 | **Pull nie nadpisuje rekordów z lokalnymi zmianami; kursor nie przesuwa się za pominięty rekord** | nie tracimy zmian użytkownika ani zmian serwera | strona z pominiętym rekordem jest pobierana ponownie, dopóki rekord nie zostanie uregulowany; snapshot otwartego konfliktu jest odświeżany |
| 0010 | **Konflikt: wykrycie + decyzja użytkownika** („Zachowaj moją” / „Weź z serwera”), bez last-write-wins | wymóg specyfikacji; prosty i zrozumiały UX | merge per pole poza zakresem; model (patch + snapshot) go nie wyklucza |
| 0011 | **Mutex cyklu synchronizacji** (równoległe wywołania dołączają do bieżącego cyklu) | brak podwójnego wysłania i wyścigów na outboxie | `syncNow()` zwraca ten sam `Future` |
| 0012 | **Klasy błędów: network / auth / server / validation / conflict** | różne reakcje: retry, stop, `failed`, decyzja użytkownika | `auth` nie zużywa prób i nie zmienia danych |
| 0013 | **Wyzwalacze: ręczny, po zapisie (debounce), powrót sieci, powrót aplikacji, polling 60 s, timer najbliższego retry** | spełnia wymóg ręcznej i automatycznej synchronizacji bez pracy w tle | brak WorkManager/BGTask w PoC |
| 0014 | **Provider + ChangeNotifier** w aplikacji demo; pakiet udostępnia tylko `Stream`/`Future` | minimum zależności; pakiet niezależny od state managementu | — |
| 0015 | **`FakeOpenMercatoServer` zgodny z kontraktem** + demo na emulatorze Androida | praca niezależna od backendu, deterministyczne testy, wiarygodne demo offline (tryb samolotowy odcina też fake) | stan fake serwera zapisywany do JSON, więc restart aplikacji go nie kasuje |
| 0016 | **Pakiet `packages/om_offline_sync` w czystym Dart** | testy bez Fluttera, łatwe wydzielenie jako open source | tabele encji demo są w pakiecie (do wydzielenia, gdy dojdą kolejne encje) |
