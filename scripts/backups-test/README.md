# Testing Backups (migrations 8950 to 8953)

Everything here is for a local test database. Nothing points at a live system.

| File | What it does | About |
| --- | --- | --- |
| `local-helpers.sql` | Adds helpers the local copy may lack, and a stand-in server key. Refuses to run on a real project. | 1 s |
| `rules.sql` | Schedules, permissions, copy, compare, restore, undo. Rolls back. `sh sql.sh rules.sql` | 55 s |
| `safety-setup.sql` + `safety-restore.sql` | What a restore must never remove or change. Rolls back. Give both files to `sql.sh`. | 50 s |
| `safety-setup.sql` + `safety-copies.sql` | Second check at confirm, undo, clearing old copies, uploads and passwords. | 60 s |
| `large.sh` | A company with 1,300 lists, more than the database has locks for, while another session writes. Removes what it makes; `sh large.sh clean` if it was stopped. | 100 s |
| `e2e.mts` | The whole journey against real FTP, SFTP, WebDAV, S3 and storage servers. | 50 s |
| `ui.mjs` | Runs the app on port 3190 against the local database, to use the screens by hand. | |

Run the SQL tests one after the other: together they hold too many locks.

Unit tests: `node --import ./tests/_alias.mjs --test tests/backups.test.mts` from `frontend/`.

After applying 8952 locally, switch its timer off so nothing is sent out: `select cron.unschedule('company-backups');`

Test servers, all on 127.0.0.1 (see `e2e.mts` for names and folders):
storage-api 56401, atmoz/sftp 56402, delfer/alpine-ftp-server 56403 (passive 56410-56419), bytemark/webdav 56404, chrislusf/seaweedfs S3 56405 with a bucket `erp-backups`.
`STORAGE_ENV` is a file with ANON_KEY, SERVICE_KEY and AUTH_JWT_SECRET of the local stack. Do not commit it.
