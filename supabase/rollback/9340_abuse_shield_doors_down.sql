-- Undo 9340. Takes out only the marked words, so later changes in the same functions stay.
begin;
do $$ declare f text; begin
  foreach f in array array['public.help_submit', 'marketing.page_submit', 'workforce.careers_apply', 'commerce.shop_ask_question', 'commerce.shop_notify_stock', 'public.school_apply', 'accounting.supplier_signup_submit',
    'public.funeral_condolence', 'public.getly_join_waitlist', 'marketing.newsletter_signup', 'marketing.set_cookie_consent', 'sysadmin.signup_block', 'public.create_tenant'] loop
    execute regexp_replace(pg_get_functiondef(to_regproc(f)), '/\*shield\*/.*?/\*shield-end\*/', '', 'g');
  end loop;
end $$;
update sysadmin.server_keys set scopes = array_remove(scopes, 'public.srv_human_');
drop function public.srv_human_checked(text), public.signup_needs_human(), platform.form_guard(text, text);
drop table sysadmin.human_checks;
commit;
notify pgrst, 'reload schema';
