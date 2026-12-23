# ErpJoy MCP server

Lets an AI tool (Claude, ChatGPT, Cursor, VS Code...) read a company's records and prepare changes, over one address:
`https://app.erpjoy.com/api/mcp`. People connect and manage it at Integrations > AI connections.
It is separate from the Business Brain server in `backend/services/brain-service/lib/mcp.js`, which only answers questions about the Brain and uses `gk_` company keys.

## How it works

| Part | Where |
|---|---|
| Endpoint (Streamable HTTP, no sessions or streams) | `frontend/pages/api/mcp.ts`, `frontend/lib/mcp/protocol.ts` |
| Sign-in: OAuth 2.1, PKCE, dynamic registration, refresh tokens | `frontend/pages/api/oauth/`, `frontend/pages/oauth/authorize.tsx` |
| Discovery (`/.well-known/...`) | rewrites in `frontend/next.config.js`, `frontend/lib/mcp/site.ts` |
| Connections, tokens, approvals, log | migration 9070 |
| Tools and the check around them | migration 9071 |
| Tool list, with what each takes | migration 9072 |

The web server passes the tool's own token to `mcp_session` and `mcp_call`, and the database does every check.
Only registering a new tool needs a server key (any `SERVER_KEY_*` already set for the app), so nobody can use up the hourly limit from outside.
A tool runs as the person who connected it: `mcp.run_tool` is owned by the `authenticated` role, so row level security applies. **Never change that owner to `postgres`.**

## Safety rules

- Off for each company until an owner or admin switches it on. Only owners and admins may connect until they allow everyone.
- A change waits for the person to approve it, unless an owner or admin chose "Save straight away".
- No tool deletes, moves money, or sends an invoice or quote. Ticket changes run the company's own support rules, which may email the customer.
- Hidden and masked fields (Access page) are removed in the database, with anything worked out from them (`mcp.ruled`). Read-only fields can't be changed.
- A company with an approved-address rule: only the owner can connect, because calls come from the AI company's servers.
- A company that requires single sign-on: only connections made after signing in with SSO work.
- 120 requests a minute for each connection. Connections end after 90 days, personal keys after 30, 90 or 365.
- The log keeps which tool ran and how it went for 90 days. The text of a requested change is kept with the request, for the same time.

## Adding a tool

1. Add a branch to `mcp.run_tool`. Use the person's own rights: call functions the app already uses, or write to tables they can write to.
2. Add a row to `mcp.tools`. `gate` is the Access permission to check first.
3. If it returns a value worked out from other fields, or under a new name, add it to `mcp.ruled`.
4. If it takes the id of a record, check that `mcp.target_of` names it, so the person sees what they approve.
5. If it adds something, add its table to the list in `mcp.still_saved`, or a repeat of it within 5 minutes is refused with an error.
6. Add a check to `scripts/mcp-test/test.sql`.

## Testing

`scripts/mcp-test/run.sh` applies the migrations to a throwaway local container called `mcp-test-db` (a copy of the schema) and runs the checks. Never use a live database.
Web side: `node --import ./tests/_alias.mjs --test tests/mcp.test.mts` in `frontend`.

## Going live

Apply 9070, 9071, 9072, 9081, 9082 and 9083 in order, then deploy the app. Undo: `supabase/rollback/9070_mcp_server_down.sql`.
