-- ==============================================================================
-- One authoritative definition of "active TECHMED paid-class student"
-- ==============================================================================
-- Problem (proven against production, 2026-12-05):
--   * The staff Students tab (cbt.staff_students) showed 50 students; 60 unique students hold a currently valid
--     Core / Mastery / Ultimate entitlement (51 purchases + 9 scholarships).
--   * Root cause: staff_students built its list correctly, then did
--         cross join lateral cbt._fi_contact(user_id)
--     and _fi_contact selected FROM cbt.profiles. A student whose account has no cbt.profiles row (profiles are
--     created lazily, 200 of 686 auth users have none) produced zero contact rows, so the CROSS JOIN silently
--     dropped them. 9 linked paid students were lost that way, plus the unlinked purchaser(s) were dropped
--     whenever their email was not yet matched to a confirmed account. (The "10" the portal was short by is
--     these students, one of whom is also counted differently by user id vs. email.)
--   * Eligibility was re-implemented in 8+ places with different rules: `like 'cohort-%'`, no grace period,
--     `user_id is not null` (staff_roster, staff_class_today), email fallback only in some of them.
--
-- Fix:
--   cbt._paid_entitlements()  every currently valid plan entitlement + the identity it resolves to
--   cbt._paid_roster()        exactly one row per student (the source of truth)
--   and every dependent (staff_students, staff_class_today.enrolled, staff_roster, _is_paid_student,
--   _plan_name, _plan_start, _fi_contact) now reads from them.
--
-- Safety: only CREATE OR REPLACE of functions (grants are preserved) plus a one-time, narrowly scoped link of
-- entitlement rows to a verified account. Nothing is deleted. No RLS or table definition is touched.
-- Previous definitions are in docs/rollback-20261205-authoritative-paid-roster.sql.
-- ==============================================================================

-- ------------------------------------------------------------------------------
-- 1. Contact details must never remove a student: LEFT JOIN from the id, always one row.
--    Same output as before whenever a profile exists; falls back to the auth record (incl. auth phone).
-- ------------------------------------------------------------------------------
create or replace function cbt._fi_contact(p_user uuid)
returns table(full_name text, email text, phone text)
language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  select coalesce(nullif(p.full_name, ''), nullif(u.raw_user_meta_data ->> 'full_name', ''), nullif(u.raw_user_meta_data ->> 'name', '')),
         coalesce(nullif(p.email, ''), nullif(u.email, '')),
         coalesce(nullif(p.phone, ''), nullif(u.raw_user_meta_data ->> 'phone', ''), nullif(u.raw_user_meta_data ->> 'whatsapp_phone', ''), nullif(u.phone, ''))
  from (select p_user as id) k
  left join cbt.profiles p on p.id = k.id
  left join auth.users u on u.id = k.id
$$;

-- ------------------------------------------------------------------------------
-- 2. Every currently valid plan entitlement, with the identity it belongs to.
--
--    Eligible = plan resource (canonical Core / Mastery / Ultimate; standalone e-books never match),
--    is_active, not revoked, started (starts_at null or <= now), and not past its access end where the access
--    end is expires_at + the plan grace period (public.entitlement_access_end), exactly as plan_status_for.
--    Any grant_source counts (purchase, scholarship, future admin grants), so nobody is excluded by a label.
--
--    Identity: the entitlement's user_id when set. Otherwise the auth user whose CONFIRMED email equals the
--    entitlement email after lower(btrim()), but only when exactly one such user exists. Unconfirmed emails
--    are never trusted (anyone can sign up with someone else's email address). Names are never used.
-- ------------------------------------------------------------------------------
create or replace function cbt._paid_entitlements()
returns table(entitlement_id uuid, user_id uuid, resolved_user_id uuid, email text, plan text, plan_level int,
              grant_source text, starts_at timestamptz, expires_at timestamptz, access_end timestamptz, in_grace boolean)
language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  select e.id, e.user_id, coalesce(e.user_id, m.id), lower(btrim(e.customer_email)),
         public.canonical_product_id(e.resource_id),
         case public.canonical_product_id(e.resource_id) when 'cohort-ultimate' then 3 when 'cohort-mastery' then 2 else 1 end,
         e.grant_source, e.starts_at, e.expires_at,
         public.entitlement_access_end(e.resource_id, e.expires_at),
         (e.expires_at is not null and e.expires_at <= now())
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
    and (e.user_id is not null or coalesce(lower(btrim(e.customer_email)), '') <> '')
$$;

-- ------------------------------------------------------------------------------
-- 3. THE roster: exactly one row per student, however many entitlements they hold.
--    student_key = auth user id when known, else 'email:<normalised email>'.
--    Plan shown = highest level (Ultimate > Mastery > Core), then open-ended / latest expiry (matches
--    plan_status_for, i.e. what the student sees on their own dashboard).
--    link_status: linked (entitlement carries the auth user id) | email_match (resolved through a confirmed
--    account with the same email, entitlement row not yet linked) | unlinked (no confirmed account yet).
-- ------------------------------------------------------------------------------
create or replace function cbt._paid_roster()
returns table(student_key text, user_id uuid, email text, plan text, plan_level int, grant_type text,
              has_scholarship boolean, has_purchase boolean, link_status text, subscription_status text,
              coverage_ends_at timestamptz, access_ends_at timestamptz, in_grace boolean, entitlement_count int)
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
           bool_or(user_id is not null) any_linked, count(*)::int n
    from pe group by k
  )
  select t.k, t.resolved_user_id, t.email, t.plan, t.plan_level,
         case when t.grant_source in ('scholarship', 'purchase') then t.grant_source else coalesce(t.grant_source, 'purchase') end,
         a.sch, a.pur,
         case when a.any_linked then 'linked' when t.resolved_user_id is not null then 'email_match' else 'unlinked' end,
         case when t.in_grace then 'grace' when t.expires_at is null then 'open_ended' else 'active' end,
         t.expires_at, t.access_end, t.in_grace, a.n
  from top t join agg a using (k)
$$;

-- ------------------------------------------------------------------------------
-- 4. Everything that asks "is this user a paid student?" now asks the roster.
--    (class_my_attendance, class_checkin_code, class_checkin, my_attendance, mail_audience, recap all call it.)
-- ------------------------------------------------------------------------------
create or replace function cbt._is_paid_student(p_user uuid)
returns boolean language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  select p_user is not null and exists (select 1 from cbt._paid_roster() r where r.user_id = p_user)
$$;

create or replace function cbt._plan_name(p_user uuid)
returns text language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  select initcap(replace(r.plan, 'cohort-', '')) from cbt._paid_roster() r where p_user is not null and r.user_id = p_user
$$;

-- Attendance window start: earliest plan start (expired plans included, as before), now also resolved by verified email.
create or replace function cbt._plan_start(p_user uuid)
returns timestamptz language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  select min(coalesce(e.starts_at, e.granted_at, e.created_at))
  from public.entitlements e
  where p_user is not null
    and public.canonical_product_id(e.resource_id) in ('cohort-core', 'cohort-mastery', 'cohort-ultimate')
    and e.is_active and e.revoked_at is null
    and (e.user_id = p_user
         or (e.user_id is null and exists (select 1 from auth.users u
               where u.id = p_user and u.email_confirmed_at is not null
                 and lower(btrim(u.email)) = lower(btrim(e.customer_email)))))
$$;

-- ------------------------------------------------------------------------------
-- 5. Staff portal: Students tab. Same name / signature / existing keys (the deployed page keeps working);
--    new keys are additive. One row per roster student, no LIMIT, no inner join on contact or profile.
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
      cross join lateral cbt._fi_contact(ro.user_id) c   -- always exactly one row now (LEFT JOINs), never filters
    ) r
  );
end
$$;

-- ------------------------------------------------------------------------------
-- 6. Staff portal: Classes tab counters and the per-class attendance roster.
-- ------------------------------------------------------------------------------
create or replace function cbt.staff_class_today()
returns jsonb language plpgsql stable security definer set search_path to 'cbt', 'pg_temp' as $$
begin
  perform cbt._require_class_staff();
  return jsonb_build_object(
    'role', cbt.my_role(),
    'now', now(),
    'date', cbt._lagos_today(),
    'enrolled', (select count(*) from cbt._paid_roster()),
    'today', (
      select coalesce(jsonb_agg(cbt._session_json(s, true) || jsonb_build_object(
        'present', (select count(*) from cbt.class_attendance a where a.session_id = s.id and a.status = 'present'),
        'late', (select count(*) from cbt.class_attendance a where a.session_id = s.id and a.status = 'late')
      ) order by s.started_at), '[]'::jsonb)
      from cbt.class_sessions s
      where s.class_date = cbt._lagos_today() and s.slot in ('A', 'B', 'X') and s.started_at is not null
    ),
    'history', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', h.id, 'date', h.class_date, 'slot', h.slot,
        'slot_label', cbt._slot_label(h.slot), 'subject', h.subject,
        'started_at', h.started_at,
        'attended', (select count(*) from cbt.class_attendance a where a.session_id = h.id and a.status in ('present', 'late'))
      ) order by h.started_at desc), '[]'::jsonb)
      from (
        select * from cbt.class_sessions cs
        where cs.slot is not null and cs.started_at is not null
          and (cs.slot <> 'day' or exists (select 1 from cbt.class_attendance x where x.session_id = cs.id))
        order by cs.started_at desc
        limit 60
      ) h
    )
  );
end
$$;

-- Per-class roster. Attendance rows need an auth user, so students with no account yet cannot appear here
-- (they are visible, flagged, on the Students tab); everyone who CAN check in does, via the roster identity.
create or replace function cbt.staff_roster(p_session uuid)
returns jsonb language plpgsql stable security definer set search_path to 'cbt', 'pg_temp' as $$
declare s cbt.class_sessions;
begin
  perform cbt._require_class_staff();
  select * into s from cbt.class_sessions where id = p_session;
  return (select coalesce(jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', coalesce(c.full_name, c.email), 'email', c.email, 'phone', c.phone,
            'plan', initcap(replace(x.plan, 'cohort-', '')), 'status', a.status, 'method', a.method, 'at', a.at,
            'elsewhere', (select o.subject from cbt.class_sessions o join cbt.class_attendance oa on oa.session_id = o.id
                           where o.id <> p_session and o.class_date = s.class_date and o.slot = s.slot and s.slot <> 'X'
                             and oa.user_id = x.user_id and oa.status in ('present', 'late') limit 1))
            order by case a.status when 'present' then 1 when 'late' then 2 when 'excused' then 3 when 'absent' then 4 else 5 end, coalesce(c.full_name, c.email)), '[]'::jsonb)
          from cbt._paid_roster() x
          cross join lateral cbt._fi_contact(x.user_id) c
          left join cbt.class_attendance a on a.session_id = p_session and a.user_id = x.user_id
          where x.user_id is not null);
end
$$;

-- ------------------------------------------------------------------------------
-- 7. Account linking. Persist the link for students resolved through a verified (confirmed, exact, unique)
--    email match. Never guesses, never uses names, never creates accounts, never touches orders / payments.
--    Only entitlement rows with user_id IS NULL belonging to roster students are updated.
-- ------------------------------------------------------------------------------
create or replace function cbt._link_verified_plan_accounts()
returns int language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare n int;
begin
  with t as (
    select distinct pe.email, pe.resolved_user_id as uid
    from cbt._paid_entitlements() pe
    where pe.user_id is null and pe.resolved_user_id is not null
  )
  update public.entitlements e
     set user_id = t.uid,
         updated_at = now(),
         metadata = coalesce(e.metadata, '{}'::jsonb) || jsonb_build_object('linked_by', 'verified_email_match', 'linked_at', now())
    from t
   where e.user_id is null
     and lower(btrim(e.customer_email)) = t.email;
  get diagnostics n = row_count;
  return n;
end $$;

-- Staff button on the Students tab: admin only, no client-supplied ids, audited.
create or replace function cbt.staff_link_verified_accounts()
returns jsonb language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare n int;
begin
  perform cbt._require_admin();
  n := cbt._link_verified_plan_accounts();
  perform cbt._audit('link_verified_accounts', 'entitlements', null, jsonb_build_object('rows', n));
  return jsonb_build_object('ok', true, 'linked_rows', n,
    'still_unlinked', (select count(*) from cbt._paid_roster() where link_status <> 'linked'));
end $$;

-- ------------------------------------------------------------------------------
-- 8. Privileges. Internal helpers are not callable by clients; staff RPCs keep their existing grants.
-- ------------------------------------------------------------------------------
revoke all on function cbt._paid_entitlements(), cbt._paid_roster(), cbt._link_verified_plan_accounts() from public, anon, authenticated;
revoke all on function cbt.staff_link_verified_accounts() from public, anon;
grant execute on function cbt.staff_link_verified_accounts() to authenticated;

-- ------------------------------------------------------------------------------
-- 9. One-time data fix: the two students who bought before registering and now hold confirmed accounts under
--    the same email (ayenifaith97@gmail.com, ayodelejosh158@gmail.com) get their entitlement rows linked.
--    Applies only to rows that the roster itself proves belong to a verified account.
-- ------------------------------------------------------------------------------
select cbt._link_verified_plan_accounts();
