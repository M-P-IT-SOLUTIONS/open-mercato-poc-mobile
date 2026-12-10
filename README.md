# Open Mercato Mobile — Offline-first PoC

Proof of concept aplikacji mobilnej (Flutter) zintegrowanej z [Open Mercato](https://github.com/open-mercato), z pracą offline i synchronizacją. Encja demonstracyjna: **komentarz klienta CRM** (OM `CustomerComment`, typ `customers.comment`).

- Specyfikacja: [`docs/open-mercato-specka.pdf`](docs/open-mercato-specka.pdf)
- Plan wdrożeniowy (część mobilna): [`docs/plan-wdrozeniowy-mikolaj-dygon.md`](docs/plan-wdrozeniowy-mikolaj-dygon.md)
- Kontrakt API z backendem: [`docs/sync-contract.md`](docs/sync-contract.md)
- Decyzje techniczne: [`docs/adr/README.md`](docs/adr/README.md)

## Struktura

```
lib/                          aplikacja demo (Provider + ChangeNotifier)
  app/                        konfiguracja, składanie usług, fake backend, token
  features/comments/          lista i edycja komentarzy
  features/conflicts/         arkusz rozwiązywania konfliktu
  features/sync/              stan synchronizacji, pasek statusu
  features/debug/             narzędzia demo (symulacja awarii, replay, outbox)
packages/om_offline_sync/     biblioteka (czysty Dart): Drift, outbox, SyncEngine, API, fake serwer
docs/                         specyfikacja, plan, kontrakt, ADR
```

## Wymagania

- Flutter **3.41.9** przez [FVM](https://fvm.app) (`.fvmrc`): `fvm install`, a potem polecenia przez `fvm flutter …`.
- Emulator Androida (demo) albo dowolna platforma wspierana przez Flutter.

## Uruchomienie

```bash
fvm flutter pub get

# Tryb domyślny: fake Open Mercato wewnątrz aplikacji (stan zapisywany do JSON)
fvm flutter run

# Prawdziwe Open Mercato z modułami mobile_sync + mobile_auth: logowanie kodem QR
# Adres serwera w pliku .env (wzór: .env.example, plik .env nie idzie do gita)
cp .env.example .env
fvm flutter run --dart-define-from-file=.env

# To samo ze stałym tokenem zamiast QR (stary tryb, np. do testów)
fvm flutter run \
  --dart-define=SYNC_BACKEND=om \
  --dart-define=OM_BASE_URL=http://10.0.2.2:3000 \
  --dart-define=OM_API_TOKEN=<token>
# opcjonalnie: --dart-define=OM_PUSH_PATH=... --dart-define=OM_PULL_PATH=...
```

**Logowanie kodem QR** (kontrakt §5.1): bez `OM_API_TOKEN` aplikacja startuje od ekranu „Połącz z Open Mercato”. W panelu OM: „Aplikacja mobilna → Logowanie w aplikacji mobilnej → Pokaż kod QR”, potem w aplikacji „Skanuj kod QR” albo wpisz 6 cyfr spod kodu (adres serwera dla cyfr jest stały: `OM_BASE_URL` z `.env`, domyślnie `http://10.0.2.2:3000`; w aplikacji nie da się go zmienić). Przy skanie QR adres serwera aplikacja bierze z kodu, a sesję (token + refresh token) trzyma w `flutter_secure_storage`; przy `401` sama odświeża token. „Narzędzia demo → Rozłącz to urządzenie” wraca do ekranu „Połącz”.

Na emulatorze kamera pokazuje wirtualny pokój. Żeby zeskanować kod: uruchom emulator z plakatem (`emulator -avd <avd> -camera-back virtualscene -virtualscene-poster wall=<plik.png>`) i w oknie emulatora rozejrzyj się (Alt + mysz / WASD). Prościej: wpisz 6 cyfr. Backend: [`backend/README.md`](backend/README.md).

Build debug na Androidzie dopuszcza HTTP (cleartext) tylko do `10.0.2.2`, `localhost` i `127.0.0.1` (`android/app/src/debug/res/xml/network_security_config.xml`).

## Testy

```bash
cd packages/om_offline_sync
fvm dart run build_runner build      # po zmianie tabel Drift
fvm dart test                        # testy silnika synchronizacji

cd ../..
fvm flutter test                     # test widżetu aplikacji (fake backend)
```

Pokrycie scenariuszy ze specyfikacji (§3.5):

| Scenariusz | Test |
|---|---|
| zapis lokalny bez internetu | `outbox_test.dart` › *local write without internet* |
| ponowna synchronizacja po błędzie | `sync_engine_test.dart` › *retry after error* |
| restart aplikacji z niewysłaną kolejką | `sync_engine_test.dart` › *restart with unsent queue* |
| konflikt wersji | `conflict_test.dart` |
| zduplikowane żądanie | `sync_engine_test.dart` › *duplicate requests (idempotency)* |
| dwie operacje dotyczące tego samego rekordu | `outbox_test.dart` › *coalescing*, `sync_engine_test.dart` › *two operations on the same record* |

## Scenariusz demo (kryteria ukończenia, spec §7)

| # | Krok | Jak w aplikacji |
|---|---|---|
| 1–2 | Uruchom aplikację, pobierz rekordy | start → automatyczna synchronizacja (albo przycisk ⟳ / pociągnij listę) |
| 3 | Wyłącz internet | tryb samolotowy w emulatorze (działa też dla fake backendu) |
| 4 | Edytuj komentarz i dodaj nowy | ikonka ☁↑ = czeka na wysłanie; pasek „Zmiany w kolejce: N” |
| 5–6 | Zamknij i otwórz aplikację | dane i kolejka są w SQLite |
| 7–8 | Włącz internet, synchronizuj | automatycznie po powrocie sieci albo ⟳; w trybie fake sprawdź liczniki w „Narzędziach demo” |
| 9 | Ponów te same żądania | Narzędzia demo → „Wyślij ponownie ostatnią paczkę” → wyniki `replayed`, liczba komentarzy bez zmian. Dodatkowo „Zgub odpowiedź na następny push” symuluje utraconą odpowiedź. |
| 10 | Konflikt | w komentarzu menu ⋮ → „Symuluj zmianę z urządzenia B” (albo edycja w panelu OM), potem edycja lokalna offline → sync → ⚠ → „Rozwiąż konflikt” |
