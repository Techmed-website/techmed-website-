-- admin_list_upgrades(p_email): also match upgrades that belong to the auth account with that email, so the student
-- dialog shows a student's upgrade history even when their contact email differs from the email they paid with.
create or replace function cbt.admin_list_upgrades(p_email text default null)
returns jsonb language plpgsql stable security definer set search_path to 'cbt', 'pg_temp' as $$
begin
  perform cbt._require_admin();
  return (select coalesce(jsonb_agg(jsonb_build_object(
      'id', e.id, 'email', lower(btrim(e.customer_email)), 'plan', initcap(replace(e.resource_id, 'cohort-', '')),
      'from_plan', initcap(replace(coalesce(e.metadata ->> 'from_plan', ''), 'cohort-', '')),
      'pay_by', nullif(e.metadata ->> 'pay_by', '')::timestamptz, 'amount_ngn', (e.metadata ->> 'amount_paid_ngn')::int,
      'note', e.metadata ->> 'note', 'created_at', e.created_at, 'revoked_at', e.revoked_at, 'revocation_reason', e.revocation_reason,
      'status', case when e.revoked_at is not null then 'revoked'
                     when nullif(e.metadata ->> 'pay_by', '') is not null and (e.metadata ->> 'pay_by')::timestamptz <= now() then 'expired'
                     else 'active' end) order by e.created_at desc), '[]'::jsonb)
    from public.entitlements e
    where e.grant_source = 'admin_grant' and e.metadata ->> 'granted_via' = 'admin_upgrade'
      and (p_email is null
           or lower(btrim(e.customer_email)) = lower(btrim(p_email))
           or e.user_id in (select u.id from auth.users u where lower(btrim(u.email)) = lower(btrim(p_email)))));
end $$;
