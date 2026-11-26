# Backend: moduł Open Mercato `mobile_sync`

Pierwsza wersja modułu synchronizacji mobilnej: `POST /api/mobile_sync/push` i `GET /api/mobile_sync/pull` dla `customers.comment` oraz `customers.customer` (tylko odczyt). Opis, wyniki testów i ograniczenia: [`docs/research-open-mercato.md`](../docs/research-open-mercato.md) §11–§14. Kontrakt: [`docs/sync-contract.md`](../docs/sync-contract.md).

| Ścieżka | Co to jest |
|---|---|
| `mobile_sync/` | moduł do aplikacji OM (`src/modules/mobile_sync`) |
| `scripts/om-live-check.mjs` | testy standardowego API OM (logowanie, `409`, równoczesne edycje, usuwanie) |
| `scripts/mobile-sync-push-check.mjs` | testy `POST /api/mobile_sync/push` (10 scenariuszy) |
| `scripts/mobile-sync-pull-check.mjs` | testy `GET /api/mobile_sync/pull` (stronicowanie, zmiany, usunięcia z telefonu i z panelu OM) |

## Uruchomienie w lokalnej aplikacji OM

1. Aplikacja z `npx create-mercato-app <nazwa> --preset crm` i `yarn setup` (Postgres na porcie z `DATABASE_URL` w `.env`).
2. Skopiuj `mobile_sync/` do `src/modules/mobile_sync/`.
3. W `src/modules.ts` dopisz `{ id: 'mobile_sync', from: '@app' }` do `enabledModules`.
4. `yarn generate`, `yarn db:migrate`, potem restart `yarn dev`.
5. Testy (Node 24, konto demo `admin@acme.com`): `node scripts/mobile-sync-push-check.mjs http://localhost:3000` i `node scripts/mobile-sync-pull-check.mjs http://localhost:3000`.
