# Switching on Slack and Plaid

Both connections are built. Each needs Get-ly's own account with the provider, and its keys set on the
server. Keys come from the owner; nothing here is committed with real values.

## Slack (alerts and one-tap approvals)
1. Go to https://api.slack.com/apps → **Create New App** → **From a manifest**, pick a workspace,
   and paste `docs/slack-app-manifest.json`. It sets the bot scopes (`chat:write`, `channels:read`,
   `groups:read`), the user scope `identity.basic`, the redirect URL
   `https://api.get-ly.com/saas/integrations/link-callback` and the interactivity URL
   `https://api.get-ly.com/api/connect/slack-interact`.
2. In **Basic Information**, copy **Client ID**, **Client Secret** and **Signing Secret**.
3. Set them on Vercel (project multi-saas-frontend, Production) as `SLACK_CLIENT_ID`,
   `SLACK_CLIENT_SECRET`, `SLACK_SIGNING_SECRET`, then redeploy.
4. To let every company connect (not only your workspace), turn on **Manage Distribution** in the app.

## Plaid (bank feeds, US and Canada) — sandbox until launch
1. Sign up at https://dashboard.plaid.com (free). In **Developers → Keys**, copy the **client_id** and
   the **Sandbox** secret.
2. Set them on Railway, service `accounting-service` (environment production) as `PLAID_CLIENT_ID`,
   `PLAID_SECRET`, and `PLAID_ENV=sandbox`, then redeploy the service.
3. In Accounting → Bank feeds, **Connect with Plaid** then shows "(sandbox)". Plaid's sandbox bank logs in
   with user `user_good`, password `pass_good`.
4. At launch, swap in the production secret and `PLAID_ENV=production` (Plaid approves production access).

After both, set the Partner apps entries `slack` and `plaid` to available (market.apps).
