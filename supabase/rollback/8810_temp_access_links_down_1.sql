-- Undo 8810, step 1 of 2: end every link (removes guests' memberships and sessions) and switch the request check off.
-- Then wait about a minute and check the app still loads, and only then run step 2. Run as one, every request would
-- call a check that no longer exists.
select temp_access.end_link(id, 'revoked', 'Temporary access was removed') from temp_access.links where status in ('active', 'pending');
alter role authenticator reset pgrst.db_pre_request;
notify pgrst, 'reload config';
