-- Undo 9240. This brings back the checks that Postgres refuses, so the five actions fail again.
-- The passkeys rule can only go back while core.passkeys is empty: checking any saved row raises the
-- same error. In that case this file stops and changes nothing (run it in one transaction).
do $patch$
declare x record; def text; hits int;
begin
  for x in select * from (values
    ('integrations.flow_compile_list(uuid,jsonb,text,boolean,integer,jsonb,integer)',
     $a$AND (s->>'link' !~ '^/[A-Za-z0-9/_?=&.%{}-]*$' OR length(s->>'link') > 301) THEN$a$,
     $b$AND s->>'link' !~ '^/[A-Za-z0-9/_?=&.%{}-]{0,300}$' THEN$b$),
    ('marketing.native_push_register(uuid,text,text)',
     $a$IF coalesce(p_token, '') !~ '^[A-Za-z0-9_:.-]+$' OR length(p_token) NOT BETWEEN 20 AND 4096 THEN$a$,
     $b$IF coalesce(p_token, '') !~ '^[A-Za-z0-9_:.-]{20,4096}$' THEN$b$),
    ('commerce.dispute_evidence_clean(jsonb)',
     $a$if l ~* '^https?://[^\s]+$' and length(regexp_replace(l, '^https?://', '', 'i')) between 3 and 500 and$a$,
     $b$if l ~* '^https?://[^\s]{3,500}$' and$b$),
    ('commerce.search_rule_save(uuid,jsonb)',
     $a$(coalesce(commerce.growth_https(p_data->>'url'), false) OR (coalesce(p_data->>'url', '') ~ '^/[A-Za-z0-9/_.?=&-]*$' AND length(p_data->>'url') <= 301))$a$,
     $b$(commerce.growth_https(p_data->>'url') OR coalesce(p_data->>'url', '') ~ '^/[A-Za-z0-9/_.?=&-]{0,300}$')$b$)
  ) t(fn, now_is, was) loop
    def := pg_get_functiondef(x.fn::regprocedure);
    hits := (length(def) - length(replace(def, x.now_is, ''))) / length(x.now_is);
    if hits <> 1 then raise exception '9240 undo: expected the new check once in %, found %', x.fn, hits; end if;
    execute replace(def, x.now_is, x.was);
  end loop;
end $patch$;

alter table core.passkeys drop constraint passkeys_credential_id_check,
  add constraint passkeys_credential_id_check check (credential_id ~ '^[A-Za-z0-9_-]{22,1400}$');
