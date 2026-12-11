-- Undo 4502. The catch-up only switched modules on; switch any back off on Setup > Modules if wanted.
drop function if exists core.used_modules(uuid);
