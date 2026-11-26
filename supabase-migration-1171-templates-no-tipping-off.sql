-- 1171: never offer a customer email for records that must stay internal.
-- Suspicious activity/transaction reports, sanctions and watchlist hits, AML alerts and supervision,
-- fraud investigations/flags/evidence, whistleblowing, internal investigations, disciplinary cases.
-- Sending these to the person concerned can be "tipping off" or expose a reporter.
-- Applied at read time in core.templates_for (nothing is deleted) and in the generator for new rows.

create or replace function core.tpl_internal_only(p_module text, p_kind text, p_key text)
returns boolean language sql immutable set search_path to '' as $$
  select p_module = 'crm' and p_kind = 'email' and p_key like 'send\_%'
     and p_key ~ '(suspicious|_sars?$|_sars?_|transaction_report|sanctions_hits|watchlist|aml_alerts|aml_supervision|aml_data|fraud_(investigations|flags|evidence|cases|referrals|detections)|document_fraud|whistleblow|investigation|disciplin|tipping)'
$$;

do $$
declare src text := pg_get_functiondef('core.templates_for(text,text)'::regprocedure);
begin
  if position('tpl_internal_only' in src) = 0 then
    src := replace(src, 'order by m.module_key, m.kind, m.key, array_position(v_chain, m.scope);',
      'and not core.tpl_internal_only(m.module_key, m.kind, m.key)' || chr(10) ||
      '   order by m.module_key, m.kind, m.key, array_position(v_chain, m.scope);');
    execute src;
  end if;
end $$;

do $$
declare src text := pg_get_functiondef('core.generate_trade_templates_deep()'::regprocedure);
begin
  if position('tpl_internal_only' in src) = 0 then
    src := replace(src, $q$where sc->>'link' = 'customer' and jsonb_array_length(coalesce(sc->'fields', '[]')) > 0$q$,
      $q$where sc->>'link' = 'customer' and jsonb_array_length(coalesce(sc->'fields', '[]')) > 0
        and not core.tpl_internal_only('crm', 'email', left('send_' || (sc->>'code'), 60))$q$);
    execute src;
  end if;
end $$;
