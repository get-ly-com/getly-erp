---
name: release
description: Merge finished branches into master, apply their database migrations, deploy once and verify. Run it as /release <branch> [<branch>...] when the founder wants finished work shipped.
disable-model-invocation: true
---

# Release

Branches to ship: $ARGUMENTS

Live state when this started:

- Latest master: !`git log -1 --format="%h %ad %s" origin/master`
- This folder: !`git status -sb`

Goal: everything in the named branches is live, nothing already live is lost, and there is a known way back.
Production changes only after the founder types CONFIRM in this chat. Invoking this command is not that CONFIRM.

## 1. Prepare (no approval needed)

1. `git fetch origin`. Work in a clean worktree, never in a folder another session is using.
2. Merge the latest `origin/master` into each branch and resolve conflicts there, keeping both sides' behaviour.
3. List the new files in `supabase/migrations/`. Check each number is unused on master and in the live
   migration list; renumber if another session took it. Each needs a matching `_down.sql` in `supabase/rollback/`.
4. Run the checks: `npm test`, `npx tsc --noEmit -p frontend`, `npm run lint`, `npm run format:check`
   (fix the last one with `npm run format:new`).
5. Push the branches and wait for CI to pass.

## 2. Ask once

Show the founder, in plain words: what will change for users, which migrations will run, which backend
services need a redeploy, any failing or skipped check, and the way back. Then wait for CONFIRM.

## 3. Ship (after CONFIRM)

1. Database first, following `docs/MIGRATIONS.md`: one apply per change set, never several in a row.
   Wait until API 503s have stopped before continuing.
2. Fetch again. If master moved, merge it and repeat the checks. Then merge into master and push.
3. Note the current production deployment: that is the rollback point.
4. Deploy from a clean worktree whose HEAD is exactly `origin/master`:
   - App: `node scripts/deploy.mjs --head --production`. It refuses unless the folder is exactly
     `origin/master`, then runs the role and report gates. It needs
     the root `node_modules`, `frontend/.env.local` and `.vercel/project.json` in that worktree.
   - Backend: `railway up --service <service-name>` from the repo root, once for each service whose folder
     changed. A new worktree is not linked, so link it to the project first (`railway link`).

## 4. Verify

- The production address serves the new deployment, and its commit is the one on master.
- The changed screens work when opened, signed in, not only the home page.
- A public shop page (`/shop/<name>`) returns 200. These have broken while the dashboard looked fine.
- `/health` answers on each redeployed service, and logs show no new errors.

If something is broken, put the previous deployment back first and investigate afterwards.

Report: what is live, the master commit, the rollback point, and anything not verified.

## Gotchas

- A production deploy replaces the whole app. Shipping from a branch that lacks master removes other
  sessions' features. This has happened several times.
- `deploy.mjs` and the deploy guard both refuse a folder that is not master. Never use `DEPLOY_GUARD_OVERRIDE` or call
  `vercel` directly to get past them. Fix the branch, or ask the founder.
- TypeScript passes locally on files that were never committed. Check that every import is in `git ls-files`.
- Every schema change makes the API reload its schema, which can cause 503s for minutes.
- Two sessions can release at once. Check production again just before deploying.
