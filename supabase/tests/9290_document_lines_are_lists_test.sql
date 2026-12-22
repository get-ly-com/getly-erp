-- Test for 9290. Everything runs in one transaction and rolls back. Run from the repo root:
--   (echo 'begin;'; echo "create temp table before_9290 as select id, line_items, total, status from crm.quotes; create temp table versions_9290 as select count(*) n from revenue.quote_versions;"; \
--    cat supabase/migrations/9290_document_lines_are_lists.sql supabase/tests/9290_document_lines_are_lists_test.sql; echo 'rollback;') \
--     | docker exec -i supabase_db_getly-localtest psql -q -U postgres -v ON_ERROR_STOP=1
do $$
declare bad uuid; ok boolean;
begin
  select id into bad from before_9290 where line_items = '{}'::jsonb limit 1;
  assert bad is not null, 'needs a quote saved with {} lines to test the repair';

  assert not exists (select 1 from crm.quotes where jsonb_typeof(line_items) <> 'array'), 'every quote has a list';
  assert not exists (select 1 from revenue.quote_versions where jsonb_typeof(line_items) <> 'array'), 'every version has a list';
  assert not exists (select 1 from accounting.proformas where jsonb_typeof(line_items) <> 'array'), 'every proforma has a list';

  -- Nothing else moved: real lines, totals and statuses are as they were, and no version was added
  assert not exists (select 1 from before_9290 b join crm.quotes q using (id)
    where q.total is distinct from b.total or q.status <> b.status
      or (b.line_items <> '{}'::jsonb and q.line_items <> b.line_items)), 'other data is unchanged';
  assert (select count(*) from revenue.quote_versions) = (select n from versions_9290), 'the repair adds no version';
  assert (select tgenabled from pg_trigger where tgrelid = 'crm.quotes'::regclass and tgname = 'revenue_quote_version') = 'O', 'versions are kept again';

  -- Reading the lines works now, and the bad format is refused from any route
  perform jsonb_array_length(line_items) from crm.quotes where id = bad;
  begin update crm.quotes set line_items = '{}'::jsonb where id = bad; ok := false;
  exception when check_violation then ok := true; end;
  assert ok, 'quotes refuse lines that are not a list';
  raise notice '9290 tests passed';
end $$;
