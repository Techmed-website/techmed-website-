-- Rollback for supabase/migrations/20261205000001_authoritative_paid_student_roster.sql
-- Restores the production definitions captured on 2026-12-05 before the migration (these were never in the repo).
-- Only run this if the new roster causes a regression. It re-introduces the original bug (students without a
-- cbt.profiles row vanish from the Students tab).

create or replace function cbt._fi_contact(p_user uuid)
 returns table(full_name text, email text, phone text)
 language sql stable security definer set search_path to 'cbt', 'pg_temp'
as $$
  select coalesce(nullif(p.full_name, ''), nullif(u.raw_user_meta_data ->> 'full_name', ''), nullif(u.raw_user_meta_data ->> 'name', '')),
         coalesce(nullif(p.email, ''), nullif(u.email, '')),
         coalesce(nullif(p.phone, ''), nullif(u.raw_user_meta_data ->> 'phone', ''), nullif(u.raw_user_meta_data ->> 'whatsapp_phone', ''))
  from cbt.profiles p left join auth.users u on u.id = p.id
  where p.id = p_user
$$;

create or replace function cbt._is_paid_student(p_user uuid)
 returns boolean language plpgsql stable security definer set search_path to 'cbt', 'pg_temp'
as $$
begin
  return exists (
    select 1 from public.entitlements e join auth.users u on u.id = p_user
    where e.resource_id like 'cohort-%' and e.is_active and e.revoked_at is null
      and (e.expires_at is null or e.expires_at > now())
      and (e.user_id = p_user
           or (e.user_id is null and u.email_confirmed_at is not null and lower(trim(e.customer_email)) = lower(trim(u.email)))));
end $$;

create or replace function cbt._plan_name(p_user uuid)
 returns text language plpgsql stable security definer set search_path to 'cbt', 'pg_temp'
as $$
declare v text;
begin
  select initcap(replace(e.resource_id, 'cohort-', '')) into v from public.entitlements e
  where e.user_id = p_user and e.resource_id like 'cohort-%' and e.is_active and e.revoked_at is null
    and (e.expires_at is null or e.expires_at > now())
  order by case e.resource_id when 'cohort-ultimate' then 1 when 'cohort-mastery' then 2 else 3 end limit 1;
  return v;
end $$;

create or replace function cbt._plan_start(p_user uuid)
 returns timestamptz language plpgsql stable security definer set search_path to 'cbt', 'pg_temp'
as $$
declare v timestamptz;
begin
  select min(coalesce(e.starts_at, e.granted_at, e.created_at)) into v from public.entitlements e
  where e.user_id = p_user and e.resource_id like 'cohort-%' and e.is_active and e.revoked_at is null;
  return v;
end $$;

create or replace function cbt.staff_students()
 returns jsonb language plpgsql stable security definer set search_path to 'cbt', 'pg_temp'
as $$
begin
  perform cbt._require_class_staff();
  return (
    select coalesce(jsonb_agg(row_to_json(r)::jsonb order by r.name), '[]'::jsonb)
    from (
      select x.user_id, c.full_name name, c.email, c.phone, cbt._plan_name(x.user_id) plan,
             cbt._attendance(x.user_id) attendance,
             (select coalesce(sum((select count(*) from cbt.attempt_answers aa where aa.attempt_id = t.id and aa.selected_option is not null)), 0)
                from cbt.attempts t where t.user_id = x.user_id and t.started_at > now() - interval '7 days' and t.status <> 'rejected') questions_7d,
             (select max(t.started_at) from cbt.attempts t where t.user_id = x.user_id) last_practice,
             (select round(avg(100.0 * t.score / nullif(t.total, 0))) from cbt.attempts t join cbt.assessments a on a.id = t.assessment_id
                where t.user_id = x.user_id and t.status = 'final' and (a.type in ('weekly_drill', 'challenge', 'mock') or (not a.personal))
                  and t.submitted_at > now() - interval '30 days') test_avg_30d,
             (select coalesce(jsonb_agg(jsonb_build_object('at', t.submitted_at, 'title', a.title, 'type', a.type, 'score', t.score, 'total', t.total) order by t.submitted_at desc), '[]'::jsonb)
                from (select t.* from cbt.attempts t join cbt.assessments a on a.id = t.assessment_id
                      where t.user_id = x.user_id and t.status = 'final' and (a.type in ('weekly_drill', 'challenge', 'mock') or (not a.personal))
                      order by t.submitted_at desc limit 8) t join cbt.assessments a on a.id = t.assessment_id) tests,
             (select jsonb_build_object('body', body, 'at', created_at) from cbt.student_reviews sr where sr.student_id = x.user_id order by created_at desc limit 1) last_review
      from (
        select distinct coalesce(e.user_id, au.id) as user_id
        from public.entitlements e
        left join auth.users au on e.user_id is null and au.email_confirmed_at is not null and lower(trim(au.email)) = lower(trim(e.customer_email))
        where e.resource_id like 'cohort-%' and e.is_active and e.revoked_at is null
          and (e.expires_at is null or e.expires_at > now()) and coalesce(e.user_id, au.id) is not null
      ) x
      cross join lateral cbt._fi_contact(x.user_id) c
    ) r
  );
end $$;

create or replace function cbt.staff_class_today()
 returns jsonb language plpgsql stable security definer set search_path to 'cbt', 'pg_temp'
as $$
begin
  perform cbt._require_class_staff();
  return jsonb_build_object(
    'role', cbt.my_role(), 'now', now(), 'date', cbt._lagos_today(),
    'enrolled', (
      select count(distinct coalesce(e.user_id, au.id)) from public.entitlements e
      left join auth.users au on e.user_id is null and au.email_confirmed_at is not null and lower(trim(au.email)) = lower(trim(e.customer_email))
      where e.resource_id like 'cohort-%' and e.is_active and e.revoked_at is null
        and (e.expires_at is null or e.expires_at > now()) and coalesce(e.user_id, au.id) is not null),
    'today', (
      select coalesce(jsonb_agg(cbt._session_json(s, true) || jsonb_build_object(
        'present', (select count(*) from cbt.class_attendance a where a.session_id = s.id and a.status = 'present'),
        'late', (select count(*) from cbt.class_attendance a where a.session_id = s.id and a.status = 'late')
      ) order by s.started_at), '[]'::jsonb)
      from cbt.class_sessions s
      where s.class_date = cbt._lagos_today() and s.slot in ('A', 'B', 'X') and s.started_at is not null),
    'history', (
      select coalesce(jsonb_agg(jsonb_build_object(
        'id', h.id, 'date', h.class_date, 'slot', h.slot, 'slot_label', cbt._slot_label(h.slot), 'subject', h.subject,
        'started_at', h.started_at,
        'attended', (select count(*) from cbt.class_attendance a where a.session_id = h.id and a.status in ('present', 'late'))
      ) order by h.started_at desc), '[]'::jsonb)
      from (select * from cbt.class_sessions cs
            where cs.slot is not null and cs.started_at is not null
              and (cs.slot <> 'day' or exists (select 1 from cbt.class_attendance x where x.session_id = cs.id))
            order by cs.started_at desc limit 60) h));
end $$;

create or replace function cbt.staff_roster(p_session uuid)
 returns jsonb language plpgsql stable security definer set search_path to 'cbt', 'pg_temp'
as $$
declare s cbt.class_sessions;
begin
  perform cbt._require_class_staff();
  select * into s from cbt.class_sessions where id = p_session;
  return (select coalesce(jsonb_agg(jsonb_build_object('user_id', x.user_id, 'name', c.full_name, 'email', c.email, 'phone', c.phone,
            'plan', cbt._plan_name(x.user_id), 'status', a.status, 'method', a.method, 'at', a.at,
            'elsewhere', (select o.subject from cbt.class_sessions o join cbt.class_attendance oa on oa.session_id = o.id
                           where o.id <> p_session and o.class_date = s.class_date and o.slot = s.slot and s.slot <> 'X'
                             and oa.user_id = x.user_id and oa.status in ('present', 'late') limit 1))
            order by case a.status when 'present' then 1 when 'late' then 2 when 'excused' then 3 when 'absent' then 4 else 5 end, c.full_name), '[]'::jsonb)
          from (select distinct e.user_id from public.entitlements e where e.resource_id like 'cohort-%' and e.is_active and e.revoked_at is null
                  and (e.expires_at is null or e.expires_at > now()) and e.user_id is not null) x
          cross join lateral cbt._fi_contact(x.user_id) c
          left join cbt.class_attendance a on a.session_id = p_session and a.user_id = x.user_id);
end $$;

-- Remove the new helpers (nothing else depends on them once the functions above are restored).
drop function if exists cbt.staff_link_verified_accounts();
drop function if exists cbt._link_verified_plan_accounts();
drop function if exists cbt._paid_roster();
drop function if exists cbt._paid_entitlements();

-- Undo the one-time link of the two verified students (10 entitlement rows: 2 plans + 8 included books).
update public.entitlements
   set user_id = null, updated_at = now(),
       metadata = metadata - 'linked_by' - 'linked_at'
 where id in ('16019694-7006-47bd-baa0-ef1090bf8eff', 'fd02132a-97d7-4665-8f64-02a236316c52', 'b7357c15-d0c1-4c5c-a464-4f6a1a289988',
              '25be0bd4-5cf1-42ea-8db2-53b1fb2d49d3', '7ffa602d-5518-4bf5-9d86-b20f1e6bfcf0', 'ac93cc5f-b245-4c39-ab66-e11b87116cea',
              '3f941e87-25ec-4ade-9617-f705f2556e51', '260b50ca-71db-4fe3-8970-8f729ddf460e', 'ef900690-5c0a-4fa2-8189-709401ef64ce',
              '2b19c8f7-e946-4e67-be9a-0fa509141238')
   and metadata ->> 'linked_by' = 'verified_email_match';
