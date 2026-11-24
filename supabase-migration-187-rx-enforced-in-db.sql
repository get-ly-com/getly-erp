-- 187: prescription medicines can only be sold through commerce.pharmacy_sale, which checks the
-- prescription and records the dispense in the same transaction as the sale. Before this, the check
-- ran after the sale had already been saved, so a sale could go through without a prescription.
CREATE OR REPLACE FUNCTION commerce.ph_block_rx_lines() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF coalesce(current_setting('getly.rx_sale', true), '') <> 'on'
     AND EXISTS (SELECT 1 FROM commerce.pharmacy_drugs d WHERE d.tenant_id = NEW.tenant_id AND d.item_id = NEW.item_id AND d.needs_rx) THEN
    RAISE EXCEPTION '% needs a prescription. Sell it from the register and choose the prescription.',
      (SELECT name FROM inventory.items WHERE id = NEW.item_id);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS order_lines_rx_guard ON commerce.order_lines;
CREATE TRIGGER order_lines_rx_guard BEFORE INSERT ON commerce.order_lines FOR EACH ROW EXECUTE FUNCTION commerce.ph_block_rx_lines();

CREATE OR REPLACE FUNCTION commerce.pharmacy_sale(p_tenant uuid, p_client_id text, p_data jsonb, p_rung_at timestamptz, p_prescription uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_sale jsonb; v_rx jsonb;
BEGIN
  PERFORM commerce.ph_require(p_tenant, 'write');
  PERFORM set_config('getly.rx_sale', 'on', true);
  IF p_data ? 'gift_code' THEN
    v_sale := commerce.register_gift_card_sale(p_tenant, p_data)::jsonb;
  ELSE
    v_sale := commerce.restaurant_sale_once(p_tenant, p_client_id, p_data, p_rung_at);
  END IF;
  PERFORM set_config('getly.rx_sale', '', true);
  -- Raises (and so undoes the whole sale) when a prescription medicine has no valid prescription
  v_rx := commerce.pharmacy_record_sale(p_tenant, (v_sale ->> 'id')::uuid, p_prescription);
  RETURN v_sale || jsonb_build_object('pharmacy', v_rx);
END $$;
REVOKE ALL ON FUNCTION commerce.pharmacy_sale(uuid, text, jsonb, timestamptz, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION commerce.pharmacy_sale(uuid, text, jsonb, timestamptz, uuid) TO authenticated;
REVOKE ALL ON FUNCTION commerce.ph_block_rx_lines() FROM public, anon, authenticated;
