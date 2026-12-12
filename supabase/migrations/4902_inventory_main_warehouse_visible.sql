-- 4902: Inventory module check (module 4 of 27).
-- Bug: inventory.main_location() creates the "Main warehouse" when a company has none, but
-- three functions call it inside the same SELECT that then looks the warehouse up. A query
-- cannot see rows inserted while it runs, so the lookup finds nothing and the user gets
-- "Location not found". Every company without a warehouse (32 on 2026-12-12, including
-- every company created since 2026-11-24) failed its first stock movement: opening stock,
-- stock adjustments, bills and invoices with items, supplier returns, sales-order deliveries.
-- procure.receive already had this fix; this applies the same one (make the warehouse in its
-- own statement first) to the other three, at one exact spot each.

DO $fix$
DECLARE
  fixes text[][] := ARRAY[
    ARRAY['inventory.move_stock_at(uuid,uuid,uuid,integer,numeric,text,uuid,uuid,uuid)',
          E'    SELECT * INTO place FROM inventory.locations\n      WHERE id = coalesce(p_location, inventory.main_location(p_tenant)) AND tenant_id = p_tenant;\n',
          E'    -- main_location() may insert the main warehouse; run it in its own statement so the lookup below sees the row.\n    IF p_location IS NULL THEN\n      PERFORM inventory.main_location(p_tenant);\n    END IF;\n'],
    ARRAY['inventory.create_supplier_return(uuid,jsonb)',
          E'    SELECT * INTO place FROM inventory.locations WHERE id = inventory.main_location(p_tenant) AND tenant_id = p_tenant;\n',
          E'    -- main_location() may insert the main warehouse; run it in its own statement so the lookup below sees the row.\n    PERFORM inventory.main_location(p_tenant);\n'],
    ARRAY['revenue.create_delivery(uuid,uuid,jsonb)',
          E'    SELECT * INTO place FROM inventory.locations WHERE id = inventory.main_location(p_tenant) AND tenant_id = p_tenant;\n',
          E'    -- main_location() may insert the main warehouse; run it in its own statement so the lookup below sees the row.\n    PERFORM inventory.main_location(p_tenant);\n']
  ];
  i int;
  def text;
BEGIN
  FOR i IN 1 .. array_length(fixes, 1) LOOP
    def := pg_get_functiondef(fixes[i][1]::regprocedure);
    IF strpos(def, fixes[i][3]) > 0 THEN
      CONTINUE; -- already fixed
    END IF;
    IF (length(def) - length(replace(def, fixes[i][2], ''))) / length(fixes[i][2]) <> 1 THEN
      RAISE EXCEPTION '4902: anchor in % not found exactly once', fixes[i][1];
    END IF;
    EXECUTE replace(def, fixes[i][2], fixes[i][3] || fixes[i][2]);
  END LOOP;
END
$fix$;
