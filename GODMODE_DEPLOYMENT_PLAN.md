# 🔥 GODMODE DEPLOYMENT PLAN - 2026-12-19

## Status Summary

**Audit Results:**
- ✅ 60 merged branches (deletable)
- 🟡 8 active branches ready to merge
- 🔴 8 stale branches (KB consolidation in progress)
- ⏳ Deployment status pending

## PHASE 1: CLEANUP (Ready Now)

### 1a. Stale Worktree Cleanup
- ✅ DONE: Removed 22 stale .log/.sql/.tsbuildinfo files

### 1b. Delete Merged Branches (Safe)
```bash
# After deployment - safe to clean
git branch -r --merged origin/master | grep "build/" | xargs -I {} git push origin --delete {}
```

Branches to delete (60 total):
- approval-engine-4600
- auto-response-8690
- backend-zero-access-sync
- bi-ask, bi-filters, bi-ledger, bi-pivot, bi-uploads
- books-check
- business-twin
- chat-visitor-link
- [etc... 50+ more in BRANCH_AUDIT.txt]

## PHASE 2: MERGE TO MASTER (Pending KB Consolidation)

### 2a. Wait for KB Parity Merge
**Status:** In progress (parallel agent working)
- kb-parity consolidates: kb-whiteboard, kb-database, kb-blog, kb-media, kb-mobile, kb-coedit2
- Expected completion: ~within next check

### 2b. Active Branches Ready to Merge (8 total)
Once kb-parity merges, merge these in order:
1. contracts-ironclad (1 commit)
2. file-scan-8680 (2 commits) 
3. kb-coedit, kb-editor, kb-embeds, kb-import, kb-share (1 commit each)
4. pos-square-gaps (2 commits)
5. wallet-checkout (1 commit)

### 2c. Verify UAE Branches Status
- cu-wave1 (3 commits) - need roadmap check
- cu-wave2 (4 commits) - need roadmap check

## PHASE 3: DEPLOY MASTER (Once Merges Complete)

### 3a. Merge All Ready Features to Master
```bash
git checkout master
git pull origin master
# For each ready branch:
git merge --no-ff build/<branch-name>
# Resolve conflicts if any
git push origin master
```

### 3b. Single Production Deploy
**Vercel:**
```bash
vercel deploy --prod
```

**Railway:**
```bash
railway up
```

## PHASE 4: VERIFY & CLEANUP

### 4a. Post-Deployment Verification
- [ ] Check Vercel deployment status
- [ ] Check Railway service status (hr-service, app, etc.)
- [ ] Verify no 503/404 errors on prod
- [ ] Check schema cache status (known issue: 30-195s reload = 503s risk)

### 4b. Delete Merged Branches from Remote
```bash
git branch -r --merged origin/master | grep "build/" | xargs -I {} git push origin --delete {}
```

### 4c. Update Memory
- Document final deployment commit
- Record which features went live
- Note any rollbacks needed

## Current Blockers

1. **KB Branch Consolidation** - 7 branches waiting for kb-parity merge
   - kb-whiteboard (13 commits)
   - kb-database (13 commits)
   - kb-blog (14 commits)
   - kb-media (13 commits)
   - kb-mobile (13 commits)
   - kb-coedit2 (13 commits)
   
   Status: Parallel agent working on merge

2. **Deployment Status** - Waiting for second agent audit
   - Need to know: any failed deployments?
   - Any rollback needed from previous failed deploy?
   - Current service health?

3. **Uncommitted Changes**
   - build/module-visibility: 196 changes (mostly template JSON)
   - Decision: Commit as-is or discard?

## Timeline

- **Now:** Complete branch audit ✅
- **Next:** Complete deployment audit ⏳
- **Phase 1-2:** Merge all ready features (< 1 hour)
- **Phase 3:** Deploy to prod (< 30 min)
- **Phase 4:** Verify & cleanup (< 15 min)

**Total ETA: ~2 hours to full cleanup + deployment**

---

## Decisions Needed from User

Before final execution:

1. **Merge Strategy:** Commit all 196 template changes on module-visibility before merging, or discard?
2. **UAE Branches:** Keep cu-wave1/cu-wave2 or discard?
3. **Deployment Target:** Production (vercel deploy --prod + railway up)?
4. **Rollback Window:** How long to monitor for issues?
