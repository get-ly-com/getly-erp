-- Postgres refuses a regular expression that repeats more than 255 times ("invalid repetition
-- count(s)"), so every call that reached one of these checks failed. Each pattern now repeats
-- without a limit and length() keeps the same limits as before.
-- Bodies are patched in place, so owner, grants, SECURITY DEFINER and search_path do not change.
do $patch$
declare x record; def text; hits int;
begin
  for x in select * from (values
    ('integrations.flow_compile_list(uuid,jsonb,text,boolean,integer,jsonb,integer)',
     $a$AND s->>'link' !~ '^/[A-Za-z0-9/_?=&.%{}-]{0,300}$' THEN$a$,
     $b$AND (s->>'link' !~ '^/[A-Za-z0-9/_?=&.%{}-]*$' OR length(s->>'link') > 301) THEN$b$),
    ('marketing.native_push_register(uuid,text,text)',
     $a$IF coalesce(p_token, '') !~ '^[A-Za-z0-9_:.-]{20,4096}$' THEN$a$,
     $b$IF coalesce(p_token, '') !~ '^[A-Za-z0-9_:.-]+$' OR length(p_token) NOT BETWEEN 20 AND 4096 THEN$b$),
    ('commerce.dispute_evidence_clean(jsonb)',
     $a$if l ~* '^https?://[^\s]{3,500}$' and$a$,
     $b$if l ~* '^https?://[^\s]+$' and length(regexp_replace(l, '^https?://', '', 'i')) between 3 and 500 and$b$),
    -- growth_https(null) is null: without the coalesce, a redirect with no address would now be saved
    ('commerce.search_rule_save(uuid,jsonb)',
     $a$(commerce.growth_https(p_data->>'url') OR coalesce(p_data->>'url', '') ~ '^/[A-Za-z0-9/_.?=&-]{0,300}$')$a$,
     $b$(coalesce(commerce.growth_https(p_data->>'url'), false) OR (coalesce(p_data->>'url', '') ~ '^/[A-Za-z0-9/_.?=&-]*$' AND length(p_data->>'url') <= 301))$b$)
  ) t(fn, was, now_is) loop
    def := pg_get_functiondef(x.fn::regprocedure);
    continue when strpos(def, x.now_is) > 0;
    hits := (length(def) - length(replace(def, x.was, ''))) / length(x.was);
    if hits <> 1 then raise exception '9240: expected the old check once in %, found %', x.fn, hits; end if;
    execute replace(def, x.was, x.now_is);
  end loop;
end $patch$;

-- Same fault in a table rule: no passkey could be saved
alter table core.passkeys drop constraint passkeys_credential_id_check,
  add constraint passkeys_credential_id_check check (credential_id ~ '^[A-Za-z0-9_-]+$' and length(credential_id) between 22 and 1400);
