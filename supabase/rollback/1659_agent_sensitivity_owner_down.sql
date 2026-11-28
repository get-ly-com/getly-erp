update planning.agent_registry set sensitivity = 'normal'
where key in ('vat_return_prep', 'tax_loose_ends', 'tax_calendar_sync', 'payment_run_prep');
delete from supabase_migrations.schema_migrations where name = '1659_agent_sensitivity_owner';
