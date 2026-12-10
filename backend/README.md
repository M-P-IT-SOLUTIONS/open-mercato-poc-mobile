# Backend: moduły Open Mercato

Backend aplikacji to dwa moduły Open Mercato, każdy we własnym (prywatnym) repozytorium organizacji. Tu nie ma już kodu backendu, żeby nie było dwóch kopii.

| Repozytorium | Moduł | Co robi |
|---|---|---|
| [M-P-IT-SOLUTIONS/mercato-mobile-sync](https://github.com/M-P-IT-SOLUTIONS/mercato-mobile-sync) | `mobile_sync` | `POST /api/mobile_sync/push`, `GET /api/mobile_sync/pull`: idempotencja, konflikty, usunięcia, adaptery `customers.comment` i `customers.customer` |
| [M-P-IT-SOLUTIONS/mercato-mobile-auth](https://github.com/M-P-IT-SOLUTIONS/mercato-mobile-auth) | `mobile_auth` | logowanie aplikacji przez kod QR z panelu OM (`POST /api/mobile_auth/pair`) |

Format komunikacji aplikacja ↔ serwer opisuje [`docs/sync-contract.md`](../docs/sync-contract.md) (logowanie przez QR: §5). Wyniki testów i decyzje: [`docs/research-open-mercato.md`](../docs/research-open-mercato.md).

## Lokalne Open Mercato z modułami

1. Aplikacja OM: `npx create-mercato-app <nazwa> --preset crm`, potem `yarn setup`.
2. Moduły, z folderu aplikacji (wymaga `gh auth login` z dostępem do organizacji):

   ```bash
   npx create-mercato-module link M-P-IT-SOLUTIONS/mercato-mobile-sync
   npx create-mercato-module link M-P-IT-SOLUTIONS/mercato-mobile-auth
   ```

   Bez narzędzia: skopiuj `src/modules/<id>` z repozytorium do `src/modules/` aplikacji i dopisz `{ id: '<id>', from: '@app' }` do `src/modules.ts`.
3. `mobile_auth` potrzebuje modułów core `devices` i `translations` (w presecie `crm` trzeba je dopisać do `src/modules.ts`: `{ id: 'translations', from: '@open-mercato/core' }`, `{ id: 'devices', from: '@open-mercato/core' }`).
4. `yarn generate`, `yarn db:migrate`, `yarn mercato auth sync-role-acls`, restart `yarn dev`.
5. Dla emulatora Androida w `.env` aplikacji: `MOBILE_AUTH_PUBLIC_URL=http://10.0.2.2:3000` (adres serwera wpisywany do kodu QR).

Testy na żywo leżą w repozytoriach modułów (`test/live/*.mjs`).
