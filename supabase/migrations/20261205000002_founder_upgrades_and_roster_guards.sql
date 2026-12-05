-- ==============================================================================
-- Founder plan upgrades (with payment deadline) + guards so the roster bug cannot come back
-- ==============================================================================
-- 1. Founder (admin) can upgrade a current paid student to a higher plan from the staff portal, for example when
--    a student pays the difference by transfer or part-pays. The upgrade is a normal plan entitlement
--    (grant_source 'admin_grant', metadata.granted_via 'admin_upgrade') so every access check (classes, check-in,
--    quizzes, books) honours it with no special cases.
--    * "pay by" date: when it passes, the upgrade is revoked and the student falls back to what they actually paid for.
--      "No deadline" leaves it open until the founder revokes it.
--    * The deadline is exact. Plans normally get a 3-day grace period; for upgrades a pg_cron job revokes the row
--      the moment the date passes, and the roster ignores it from that instant.
-- 2. Guards (the original bug must never repeat):
--    * Everything reads cbt._paid_roster (done in 20261205000001).
--    * pg_cron links students who register after paying (verified email only) every 10 minutes.
--    * cbt.staff_roster_health() recomputes the paid-student count a second, independent way; the staff page shows a
--      red banner if the two ever disagree.
--    * supabase/tests/paid_roster_invariants.sql is the regression suite (run it inside a transaction that rolls back).
-- Rollback: docs/rollback-20261205-founder-upgrades.sql
-- ==============================================================================

-- ------------------------------------------------------------------------------
-- A. Roster gains upgrade awareness. Return types change, so drop and recreate (SQL-language dependents
--    are resolved at call time, nothing else depends on these objects).
-- ------------------------------------------------------------------------------
drop function if exists cbt._paid_roster();
drop function if exists cbt._paid_entitlements();

create function cbt._paid_entitlements()
returns table(entitlement_id uuid, user_id uuid, resolved_user_id uuid, email text, plan text, plan_level int,
              grant_source text, starts_at timestamptz, expires_at timestamptz, access_end timestamptz, in_grace boolean,
              is_upgrade boolean, pay_by timestamptz)
language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  select e.id, e.user_id, coalesce(e.user_id, m.id), lower(btrim(e.customer_email)),
         public.canonical_product_id(e.resource_id),
         case public.canonical_product_id(e.resource_id) when 'cohort-ultimate' then 3 when 'cohort-mastery' then 2 else 1 end,
         e.grant_source, e.starts_at, e.expires_at,
         public.entitlement_access_end(e.resource_id, e.expires_at),
         (e.expires_at is not null and e.expires_at <= now()),
         (e.grant_source = 'admin_grant' and e.metadata ->> 'granted_via' = 'admin_upgrade'),
         nullif(e.metadata ->> 'pay_by', '')::timestamptz
  from public.entitlements e
  left join lateral (
    select (array_agg(u.id))[1] as id
    from auth.users u
    where e.user_id is null
      and u.email_confirmed_at is not null
      and coalesce(lower(btrim(e.customer_email)), '') <> ''
      and lower(btrim(u.email)) = lower(btrim(e.customer_email))
    having count(*) = 1
  ) m on true
  where public.canonical_product_id(e.resource_id) in ('cohort-core', 'cohort-mastery', 'cohort-ultimate')
    and e.is_active
    and e.revoked_at is null
    and (e.starts_at is null or e.starts_at <= now())
    and (public.entitlement_access_end(e.resource_id, e.expires_at) is null
         or public.entitlement_access_end(e.resource_id, e.expires_at) > now())
    -- an upgrade ends exactly at its pay-by date (no grace), even before the cron job has revoked the row
    and (nullif(e.metadata ->> 'pay_by', '') is null or (e.metadata ->> 'pay_by')::timestamptz > now())
    and (e.user_id is not null or coalesce(lower(btrim(e.customer_email)), '') <> '')
$$;

create function cbt._paid_roster()
returns table(student_key text, user_id uuid, email text, plan text, plan_level int, grant_type text,
              has_scholarship boolean, has_purchase boolean, link_status text, subscription_status text,
              coverage_ends_at timestamptz, access_ends_at timestamptz, in_grace boolean, entitlement_count int,
              has_upgrade boolean, upgrade_pay_by timestamptz, upgrade_entitlement_id uuid)
language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  with pe as (
    select p.*, coalesce(p.resolved_user_id::text, 'email:' || p.email) as k from cbt._paid_entitlements() p
  ),
  top as (
    select distinct on (k) k, resolved_user_id, email, plan, plan_level, grant_source, expires_at, access_end, in_grace
    from pe
    order by k, plan_level desc, (expires_at is null) desc, expires_at desc, entitlement_id
  ),
  agg as (
    select k, bool_or(grant_source = 'scholarship') sch, bool_or(grant_source = 'purchase') pur,
           bool_or(user_id is not null) any_linked, count(*)::int n, bool_or(is_upgrade) upg,
           (array_agg(pay_by order by plan_level desc, entitlement_id) filter (where is_upgrade))[1] upg_pay_by,
           (array_agg(entitlement_id order by plan_level desc, entitlement_id) filter (where is_upgrade))[1] upg_id
    from pe group by k
  )
  select t.k, t.resolved_user_id, t.email, t.plan, t.plan_level,
         -- what the student originally enrolled through; an upgrade never hides that
         case when a.sch then 'scholarship' when a.pur then 'purchase' else coalesce(t.grant_source, 'purchase') end,
         a.sch, a.pur,
         case when a.any_linked then 'linked' when t.resolved_user_id is not null then 'email_match' else 'unlinked' end,
         case when t.in_grace then 'grace' when t.expires_at is null then 'open_ended' else 'active' end,
         t.expires_at, t.access_end, t.in_grace, a.n,
         a.upg, a.upg_pay_by, a.upg_id
  from top t join agg a using (k)
$$;

revoke all on function cbt._paid_entitlements(), cbt._paid_roster() from public, anon, authenticated;

-- ------------------------------------------------------------------------------
-- B. Students tab payload: same keys as before + upgrade fields.
-- ------------------------------------------------------------------------------
create or replace function cbt.staff_students()
returns jsonb language plpgsql stable security definer set search_path to 'cbt', 'pg_temp' as $$
begin
  perform cbt._require_class_staff();
  return (
    select coalesce(jsonb_agg(row_to_json(r)::jsonb order by lower(coalesce(r.name, r.email, ''))), '[]'::jsonb)
    from (
      select ro.student_key, ro.user_id,
             coalesce(c.full_name, (select o.customer_name from public.orders o
                                     where lower(btrim(o.email)) = ro.email and nullif(btrim(o.customer_name), '') is not null
                                     order by o.created_at desc limit 1)) as name,
             coalesce(c.email, ro.email) as email,
             c.phone,
             initcap(replace(ro.plan, 'cohort-', '')) as plan, ro.plan_level, ro.grant_type, ro.has_scholarship, ro.has_purchase,
             ro.link_status, ro.subscription_status, ro.coverage_ends_at, ro.access_ends_at, ro.in_grace, ro.entitlement_count,
             ro.has_upgrade, ro.upgrade_pay_by, ro.upgrade_entitlement_id,
             case when ro.user_id is null
                  then jsonb_build_object('held', 0, 'attended', 0, 'present', 0, 'late', 0, 'excused', 0, 'absent', 0, 'rate', null, 'recent', '[]'::jsonb)
                  else cbt._attendance(ro.user_id) end as attendance,
             (select coalesce(sum((select count(*) from cbt.attempt_answers aa where aa.attempt_id = t.id and aa.selected_option is not null)), 0)
                from cbt.attempts t where t.user_id = ro.user_id and t.started_at > now() - interval '7 days' and t.status <> 'rejected') as questions_7d,
             (select max(t.started_at) from cbt.attempts t where t.user_id = ro.user_id) as last_practice,
             (select round(avg(100.0 * t.score / nullif(t.total, 0))) from cbt.attempts t join cbt.assessments a on a.id = t.assessment_id
                where t.user_id = ro.user_id and t.status = 'final' and (a.type in ('weekly_drill', 'challenge', 'mock') or (not a.personal))
                  and t.submitted_at > now() - interval '30 days') as test_avg_30d,
             (select coalesce(jsonb_agg(jsonb_build_object('at', t.submitted_at, 'title', a.title, 'type', a.type, 'score', t.score, 'total', t.total) order by t.submitted_at desc), '[]'::jsonb)
                from (select t.* from cbt.attempts t join cbt.assessments a on a.id = t.assessment_id
                      where t.user_id = ro.user_id and t.status = 'final' and (a.type in ('weekly_drill', 'challenge', 'mock') or (not a.personal))
                      order by t.submitted_at desc limit 8) t join cbt.assessments a on a.id = t.assessment_id) as tests,
             (select jsonb_build_object('body', body, 'at', created_at) from cbt.student_reviews sr where sr.student_id = ro.user_id order by created_at desc limit 1) as last_review
      from cbt._paid_roster() ro
      cross join lateral cbt._fi_contact(ro.user_id) c
    ) r
  );
end
$$;

-- ------------------------------------------------------------------------------
-- C. Founder upgrade RPCs. Admin only, identity from the session, every change audited.
-- ------------------------------------------------------------------------------
create or replace function cbt.admin_upgrade_student(p_email text, p_plan text, p_pay_by timestamptz default null,
                                                     p_amount_ngn int default null, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare
  v_admin uuid := cbt._require_admin();
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_plan text; v_level int; r record; v_id uuid; n int;
begin
  if v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Enter a valid student email address' using errcode = '22023'; end if;
  v_plan := case lower(btrim(coalesce(p_plan, ''))) when 'core' then 'cohort-core' when 'mastery' then 'cohort-mastery' when 'ultimate' then 'cohort-ultimate' end;
  if v_plan is null then raise exception 'Plan must be core, mastery or ultimate' using errcode = '22023'; end if;
  v_level := case v_plan when 'cohort-ultimate' then 3 when 'cohort-mastery' then 2 else 1 end;
  if p_pay_by is not null and p_pay_by <= now() then raise exception 'The payment deadline must be in the future' using errcode = '22023'; end if;
  if p_pay_by is not null and p_pay_by > now() + interval '400 days' then raise exception 'The payment deadline is too far away' using errcode = '22023'; end if;
  if p_amount_ngn is not null and p_amount_ngn < 0 then raise exception 'Amount cannot be negative' using errcode = '22023'; end if;

  perform pg_advisory_xact_lock(hashtextextended('upgrade:' || v_email, 0));

  select count(*) into n from cbt._paid_roster() x
   where x.email = v_email or x.user_id in (select u.id from auth.users u where lower(btrim(u.email)) = v_email);
  if n = 0 then raise exception 'No active paid student found for this email. Upgrades are for current students.' using errcode = 'P0002'; end if;
  if n > 1 then raise exception 'More than one student matches this email. Resolve the duplicate first.' using errcode = '22023'; end if;
  select x.* into r from cbt._paid_roster() x
   where x.email = v_email or x.user_id in (select u.id from auth.users u where lower(btrim(u.email)) = v_email);

  if r.plan_level >= v_level then
    raise exception 'This student is already on % or higher', initcap(replace(r.plan, 'cohort-', '')) using errcode = '22023';
  end if;

  insert into public.entitlements (user_id, customer_email, resource_id, grant_source, plan_id, starts_at, expires_at,
                                   is_active, granted_by, metadata)
  values (r.user_id, r.email, v_plan, 'admin_grant', v_plan, now(), p_pay_by, true, v_admin,
          jsonb_strip_nulls(jsonb_build_object(
            'granted_via', 'admin_upgrade',
            'from_plan', r.plan,
            'pay_by', p_pay_by,
            'amount_paid_ngn', p_amount_ngn,
            'note', nullif(btrim(coalesce(p_note, '')), ''),
            'has_founder_mentorship', v_plan = 'cohort-ultimate')))
  returning id into v_id;

  perform cbt._audit('upgrade_student', 'entitlements', v_id::text,
    jsonb_build_object('email', v_email, 'from', r.plan, 'to', v_plan, 'pay_by', p_pay_by, 'amount_ngn', p_amount_ngn));
  return jsonb_build_object('ok', true, 'entitlement_id', v_id, 'email', r.email, 'from_plan', r.plan, 'plan', v_plan, 'pay_by', p_pay_by);
end $$;

create or replace function cbt.admin_set_upgrade_deadline(p_entitlement uuid, p_pay_by timestamptz)
returns jsonb language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare e public.entitlements;
begin
  perform cbt._require_admin();
  select * into e from public.entitlements where id = p_entitlement for update;
  if not found or e.grant_source <> 'admin_grant' or e.metadata ->> 'granted_via' is distinct from 'admin_upgrade' then
    raise exception 'Upgrade not found' using errcode = 'P0002';
  end if;
  if p_pay_by is not null and p_pay_by <= now() then raise exception 'The payment deadline must be in the future' using errcode = '22023'; end if;
  if p_pay_by is not null and p_pay_by > now() + interval '400 days' then raise exception 'The payment deadline is too far away' using errcode = '22023'; end if;
  update public.entitlements
     set expires_at = p_pay_by,
         metadata = case when p_pay_by is null then metadata - 'pay_by' else metadata || jsonb_build_object('pay_by', p_pay_by) end,
         -- extending an upgrade the deadline job already switched off brings it back
         revoked_at = case when revocation_reason = 'Upgrade payment deadline passed' then null else revoked_at end,
         revocation_reason = case when revocation_reason = 'Upgrade payment deadline passed' then null else revocation_reason end,
         updated_at = now()
   where id = e.id;
  perform cbt._audit('upgrade_deadline', 'entitlements', e.id::text, jsonb_build_object('pay_by', p_pay_by, 'was', e.metadata -> 'pay_by'));
  return jsonb_build_object('ok', true, 'pay_by', p_pay_by);
end $$;

create or replace function cbt.admin_revoke_upgrade(p_entitlement uuid, p_reason text default null)
returns jsonb language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare e public.entitlements;
begin
  perform cbt._require_admin();
  select * into e from public.entitlements where id = p_entitlement for update;
  if not found or e.grant_source <> 'admin_grant' or e.metadata ->> 'granted_via' is distinct from 'admin_upgrade' then
    raise exception 'Upgrade not found' using errcode = 'P0002';
  end if;
  update public.entitlements
     set revoked_at = coalesce(revoked_at, now()),
         revocation_reason = coalesce(revocation_reason, nullif(btrim(coalesce(p_reason, '')), ''), 'Upgrade revoked by founder'),
         updated_at = now()
   where id = e.id;
  perform cbt._audit('upgrade_revoked', 'entitlements', e.id::text, jsonb_build_object('reason', p_reason));
  return jsonb_build_object('ok', true);
end $$;

-- Upgrades for one student (by email) for the student dialog; null = all upgrades.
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
      and (p_email is null or lower(btrim(e.customer_email)) = lower(btrim(p_email))));
end $$;

-- Deadline enforcement (cron, every 5 min). Reversible: extending the date reinstates the row.
create or replace function cbt._expire_upgrades()
returns int language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare n int;
begin
  update public.entitlements
     set revoked_at = now(), revocation_reason = 'Upgrade payment deadline passed', updated_at = now()
   where grant_source = 'admin_grant' and metadata ->> 'granted_via' = 'admin_upgrade'
     and revoked_at is null
     and nullif(metadata ->> 'pay_by', '') is not null and (metadata ->> 'pay_by')::timestamptz <= now();
  get diagnostics n = row_count;
  return n;
end $$;

-- ------------------------------------------------------------------------------
-- D. Roster health: an independent recount (no use of the roster functions) that the staff page compares.
-- ------------------------------------------------------------------------------
create or replace function cbt.staff_roster_health()
returns jsonb language plpgsql stable security definer set search_path to 'cbt', 'pg_temp' as $$
declare v_roster int; v_indep int; v_unrecognised int;
begin
  perform cbt._require_class_staff();
  select count(*) into v_roster from cbt._paid_roster();
  select count(distinct coalesce(e.user_id::text, au.id::text, 'email:' || lower(btrim(e.customer_email)))) into v_indep
    from public.entitlements e
    left join auth.users au on e.user_id is null and au.email_confirmed_at is not null
                           and lower(btrim(au.email)) = lower(btrim(e.customer_email))
   where public.canonical_product_id(e.resource_id) in ('cohort-core', 'cohort-mastery', 'cohort-ultimate')
     and e.is_active and e.revoked_at is null
     and (e.starts_at is null or e.starts_at <= now())
     and (public.entitlement_access_end(e.resource_id, e.expires_at) is null or public.entitlement_access_end(e.resource_id, e.expires_at) > now())
     and (nullif(e.metadata ->> 'pay_by', '') is null or (e.metadata ->> 'pay_by')::timestamptz > now())
     and (e.user_id is not null or coalesce(lower(btrim(e.customer_email)), '') <> '');
  select count(*) into v_unrecognised from cbt._paid_roster() r where r.user_id is not null and not cbt._is_paid_student(r.user_id);
  return jsonb_build_object('roster', v_roster, 'independent', v_indep, 'checkin_unrecognised', v_unrecognised,
    'unlinked', (select count(*) from cbt._paid_roster() where link_status <> 'linked'),
    'ok', v_roster = v_indep and v_unrecognised = 0, 'checked_at', now());
end $$;

-- ------------------------------------------------------------------------------
-- E. Privileges
-- ------------------------------------------------------------------------------
revoke all on function cbt._expire_upgrades() from public, anon, authenticated;
revoke all on function cbt.admin_upgrade_student(text, text, timestamptz, int, text),
  cbt.admin_set_upgrade_deadline(uuid, timestamptz), cbt.admin_revoke_upgrade(uuid, text),
  cbt.admin_list_upgrades(text), cbt.staff_roster_health() from public, anon;
grant execute on function cbt.admin_upgrade_student(text, text, timestamptz, int, text),
  cbt.admin_set_upgrade_deadline(uuid, timestamptz), cbt.admin_revoke_upgrade(uuid, text),
  cbt.admin_list_upgrades(text), cbt.staff_roster_health() to authenticated;

-- ------------------------------------------------------------------------------
-- F. Scheduled jobs (idempotent: cron.schedule with an existing name replaces it)
-- ------------------------------------------------------------------------------
select cron.schedule('techmed-upgrade-deadlines', '*/5 * * * *', 'select cbt._expire_upgrades()');
select cron.schedule('techmed-link-verified-accounts', '*/10 * * * *', 'select cbt._link_verified_plan_accounts()');
