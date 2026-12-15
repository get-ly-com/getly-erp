select cron.unschedule('shipping-recovery-daily') where exists (select 1 from cron.job where jobname = 'shipping-recovery-daily');
drop function if exists commerce.sr7390_notify_all();
drop function if exists commerce.shipping_recovery(uuid, int);
drop function if exists commerce.sr7390_build(uuid, int);
drop function if exists commerce.sr7390_rows(uuid, timestamptz);
