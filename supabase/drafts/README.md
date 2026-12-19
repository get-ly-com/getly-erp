# Draft migrations (not applied)

Nothing in this folder has been applied to production. The live database is described by:

- migrations/4600_core_automation_engine.sql: exact export of what was applied on 2026-12-12
- migrations/4610_core_automation_hardening.sql: lockdown + real approval engine (applied 2026-12-12)

core_automation_unapplied/  Earlier drafts of 4600-4850. They point to accounting.tenants and
                            accounting.user_is_member, which do not exist, and several numbers are
                            duplicated. Kept for reference only.
phase4_5_unreviewed/        Phase 4 (supplier operations, 5000-5006) and Phase 5 (market
                            intelligence, 5100-5105), written by agents that were stopped before
                            review. Not tested, not reviewed.
