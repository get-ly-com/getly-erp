# Frontend

Next.js with the **pages router** only; do not add an `app/` folder. Product screens are in
`pages/dashboard/<module>/`, server routes in `pages/api/`, shared code in `components/` and `lib/`.

- Read `DESIGN.md` before changing how a screen looks. Use its colour tokens and shared classes; never
  hard-code a colour.
- Call database functions with `rpc(schema, fn, params)` from `lib/db.ts`. It adds the open company and
  gives common database errors friendly text; others come through as raw messages. Call gateway services with `api` from `lib/api.ts`.
- `rpc` turns a null result into `{ success: true }`, so do not test for an empty result with `!result`.
- Wrap product screens in `AppShell`, and add new ones to their module's `*Nav.tsx`. The sidebar, search
  and shortcuts are built from those files.
- Public pages (`pages/shop/` and its components) must not import `AppShell` or any `*Nav` file. That
  import loop has taken every shop page down. Use `lib/shopMoney.ts` for money helpers.
- Keep `"strictNullChecks": false` in `tsconfig.json`; Next can switch it on and break many files.
- Avoid new `any`. Much older code uses it, but new code should have real types.
- Tests are in `tests/*.test.mts`. Test logic in `lib/`, and open the screen itself to check the page.
