# Identity plan: single sign-on, auto joiners/leavers, sign-in rules

Date: 2026-12-17. Status: plan only, nothing built. Everything ships to **preview first**; prod and live DB only on a yes.

Why: Okta and Entra ID have these and we don't. Mid-size buyers ask for single sign-on in the first demo, and "a fired staff member can still log in" is the biggest access risk in an ERP.

Migration block reserved: **8600-8649** (checked free on all branches).

---

## Step 1 — Single sign-on (SAML + OIDC)

**What the user sees**
- Owner: Settings → Security → Single sign-on. Pick Google Workspace / Microsoft 365 / Okta / Other. Paste the metadata URL, add email domains (e.g. `acme.com`), click **Test sign-in**, then **Turn on**.
- Optional switch: **"Staff must use single sign-on"** (password login blocked for that domain, except the emergency owner account).
- Staff: login page asks for email first; if the domain has single sign-on, it sends them to their company login.

**How**
- Use Supabase Auth's built-in SAML single sign-on (`auth.sso_providers`, `auth.sso_domains`) — set up through the Supabase admin API from our backend, never from the browser.
- OIDC (Google/Microsoft) via Supabase OAuth providers, limited to the company's domain.
- First sign-in creates the user and joins them to the company with a **default role chosen by the owner** (never admin).

**Database — 8600_sso_connections.sql**
- `identity.sso_connection` (company_id, kind saml|oidc, provider label, supabase_provider_id, domains[], enforced bool, default_role_id, status draft|tested|on, created_by, timestamps)
- `identity.sso_login_event` (company_id, user_id, connection_id, result, reason, ip, user_agent, at)
- RLS: company owners/admins read and write their own rows only. Service role writes login events.
- RPCs: `identity.sso_for_email(email)` (tenant-less, returns only "use sso: yes/no + provider id", nothing else), `identity.sso_save`, `identity.sso_mark_tested`, `identity.sso_set_enforced`.

**Backend** (Railway API): `POST /identity/sso` (create/update in Supabase admin API), `POST /identity/sso/:id/test`, `POST /identity/sso/:id/enforce`.

**Screens**: `/saas/settings/security/sso` (setup wizard, 4 steps), changed login page (email first).

**Done when**: a test Google Workspace and a test Okta dev tenant can each sign a user in on preview; enforced mode blocks password login for that domain; the owner emergency login still works.

---

## Step 2 — Automatic joiners and leavers (SCIM 2.0)

**What the user sees**
- Settings → Security → Auto user sync. Click **Create sync token** (shown once), copy the SCIM URL into Okta / Entra / Google.
- A table: "Last sync 2 min ago — 3 added, 1 removed, 0 errors" and a list of each change.
- Mapping screen: "Okta group *Finance* → ErpJoy role *Accountant*".

**How**
- SCIM 2.0 endpoints on the Railway API: `/scim/v2/Users`, `/scim/v2/Groups`, `/scim/v2/ServiceProviderConfig`, `/scim/v2/Schemas`, `/scim/v2/ResourceTypes`. Support GET (filter `userName eq`), POST, PUT, PATCH, DELETE.
- Auth: bearer token per company, stored **hashed** only; rotate and revoke from the screen. Rate limit per token.
- **Leaver = deactivate, never delete**: set user inactive, end all sessions (`auth.admin.signOut` / revoke refresh tokens), remove roles, keep their records and audit trail.
- Group → role mapping only gives roles from the mapping table; SCIM can never grant owner/admin unless the owner explicitly maps it.

**Database — 8610_scim_provisioning.sql**
- `identity.scim_token` (company_id, token_hash, label, last_used_at, revoked_at)
- `identity.scim_user_link` (company_id, external_id, user_id, active, synced_at)
- `identity.scim_group_role_map` (company_id, external_group_id, group_name, role_id)
- `identity.scim_event` (company_id, op, resource, external_id, result, error, at)
- RPCs: `identity.scim_upsert_user`, `identity.scim_deactivate_user`, `identity.scim_apply_groups` — service role only.

**Screens**: `/saas/settings/security/user-sync` (token, mapping, activity).

**Done when**: Okta dev tenant and Entra test tenant both pass their SCIM checkers against preview; removing a user in Okta ends their ErpJoy session within 1 minute.

---

## Step 3 (plan item 4) — Sign-in rules (conditional access)

**What the user sees**
- Settings → Security → Sign-in rules. Plain-English rules built from dropdowns:
  - "**Finance screens** only from **UAE, UK**"
  - "Ask for a second code when **the device is new** or **risk is high**"
  - "Block sign-in when **risk is very high**"
  - "Admins must use **a passkey or authenticator app**"
- Each rule has **Try it first** (report-only mode: logs what it *would* have done for 7 days) using our existing dry-run idea (3106).
- User blocked or challenged sees a clear reason: "Your company requires a second code from new devices."

**How**
- Reuse what we have: `security.user_fraud_risk`, `security.user_behavior_baseline`, `security.user_behavior_anomaly` give the risk level.
- New: record device (hashed fingerprint + first seen), country (from IP header at Railway/Vercel edge), session.
- Check at two points: **at sign-in** (Supabase Auth hook `custom_access_token` adds `risk`, `mfa`, `device_known` claims) and **per request** in the API middleware for protected areas (finance, payroll, settings).
- Second code via Supabase Auth MFA (TOTP now; passkeys when Supabase WebAuthn MFA is available — check before building).

**Database — 8620_signin_rules.sql**
- `identity.signin_rule` (company_id, name, area finance|payroll|admin|all, condition jsonb, action allow|require_mfa|block, mode report|on, priority)
- `identity.known_device` (company_id, user_id, device_hash, first_seen, last_seen, trusted)
- `identity.signin_decision` (company_id, user_id, rule_id, area, risk, country, device_hash, decision, mode, at)
- RPC `identity.evaluate_signin(user_id, area, ctx jsonb)` → decision + reason. Pure SQL rules, no AI (rules first).

**Screens**: `/saas/settings/security/sign-in-rules` (rule builder, report-only results), blocked/challenge page.

**Done when**: on preview, a rule in report mode logs decisions without blocking; switching it on blocks a test sign-in from a non-allowed country and asks for a code on a new device; the owner emergency account is never locked out.

---

## Safety rules for all three
- Owner emergency login always exists and can't be covered by enforced single sign-on or block rules; every use raises an alert.
- Tokens and secrets stored hashed or in `security.secrets_vault`; never in the browser.
- Every change goes into an audit log (who, what, before/after).
- Test-mode tenants only (Okta dev, Entra test, Google test domain) until launch.

## Order and size
| Step | Migration | Rough size |
|---|---|---|
| 1 Single sign-on | 8600 | 3-4 days |
| 2 Auto joiners/leavers | 8610 | 4-5 days |
| 3 Sign-in rules | 8620 | 4-5 days |

Then: access reviews (8630) and temporary admin rights (8640).

## Open checks before building
- Supabase plan supports SAML single sign-on (Pro add-on) — confirm on our project.
- Supabase passkey (WebAuthn) MFA status.
- Our login page and middleware file paths in `frontend/` and the Railway API.
