-- Rollback for 6827: the free plan goes back to 3 business modules
update sysadmin.plan_limits set max_modules = 3 where plan = 'free';
