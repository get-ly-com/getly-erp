-- 472: switch on row-level security for the last tables that had it off.
-- None of these is granted to anon or authenticated; they are read only by
-- server code and SECURITY DEFINER functions owned by postgres, which are
-- unaffected. This stops a future accidental GRANT from exposing them.
ALTER TABLE pos.secrets            ENABLE ROW LEVEL SECURITY;
ALTER TABLE pos.registers          ENABLE ROW LEVEL SECURITY;
ALTER TABLE pos.counters           ENABLE ROW LEVEL SECURITY;
ALTER TABLE pos.settings           ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.custom_reports     ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.lookalike_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.mms_campaigns      ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.push_campaigns     ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.push_config        ENABLE ROW LEVEL SECURITY;
ALTER TABLE marketing.push_devices       ENABLE ROW LEVEL SECURITY;
ALTER TABLE demo.config            ENABLE ROW LEVEL SECURITY;
ALTER TABLE demo.config_retired    ENABLE ROW LEVEL SECURITY;
ALTER TABLE demo.snapshot          ENABLE ROW LEVEL SECURITY;
ALTER TABLE demo_seed.log          ENABLE ROW LEVEL SECURITY;
ALTER TABLE demo_seed.rows         ENABLE ROW LEVEL SECURITY;
