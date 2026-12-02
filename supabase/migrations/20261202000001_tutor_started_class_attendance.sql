-- Tutor-started, per-class attendance.
--
-- Before: one automatic "Live class" session per day (7–11 PM), created by cron, with "late" fixed at 7:15 PM
-- whether or not the tutor had arrived. Attendance was recorded once per day.
--
-- Now:
--   * Each class (Session A 7:00, Session B 9:10, or an extra class) is its own session, started by the tutor
--     from the staff portal. Starting generates the check-in code.
--   * "Late" counts from the moment the tutor starts the class (default 15 min grace, tutor can choose 0–60).
--   * Check-in stays open until the tutor ends it, or 2h30 after start at the latest.
--   * Attendance is counted per class slot (date + A/B/extra). Parallel streams (Biology / Mathematics in the
--     same slot) count as one class: attending either one counts.
--
-- This migration is additive: the old RPCs (my_attendance, class_checkin, staff_today, ensure_class_session)
-- keep working for the currently deployed site. Remove them with 20261202000002 after the new site is live.

alter table cbt.class_sessions
  add column if not exists subject text,
  add column if not exists slot text,
  add column if not exists started_at timestamptz,
  add column if not exists started_by uuid references auth.users(id) on delete set null,
  add column if not exists ended_at timestamptz,
  add column if not exists late_after_min int not null default 15;

do $$ begin
  alter table cbt.class_sessions add constraint class_sessions_slot_check check (slot is null or slot in ('A', 'B', 'X', 'day'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table cbt.class_sessions add constraint class_sessions_late_after_check check (late_after_min between 0 and 60);
exception when duplicate_object then null; end $$;

-- Existing whole-day sessions become one legacy "day" class each, so their marks still count.
update cbt.class_sessions
   set slot = 'day', subject = coalesce(subject, 'Live class'), started_at = coalesce(started_at, starts_at), ended_at = coalesce(ended_at, ends_at)
 where title = 'Live class' and slot is null;

create index if not exists class_sessions_open_idx on cbt.class_sessions (code) where ended_at is null and started_at is not null;
create index if not exists class_sessions_started_idx on cbt.class_sessions (started_at desc) where slot is not null;

-- Wrong-code tries are no longer tied to one session (the code is what identifies the class).
alter table cbt.checkin_tries alter column session_id drop not null;
create index if not exists checkin_tries_user_at_idx on cbt.checkin_tries (user_id, at desc);

-- ---------------------------------------------------------------------------------------------------------
-- helpers

create or replace function cbt._lagos_today() returns date
language sql stable set search_path to 'cbt', 'pg_temp' as $$ select (now() at time zone 'Africa/Lagos')::date $$;

create or replace function cbt._slot_label(p_slot text) returns text
language sql immutable set search_path to 'cbt', 'pg_temp' as $$
  select case p_slot when 'A' then 'Session A' when 'B' then 'Session B' when 'X' then 'Extra class' else 'Live class' end $$;

create or replace function cbt._session_open(s cbt.class_sessions) returns boolean
language sql stable set search_path to 'cbt', 'pg_temp' as $$
  select s.started_at is not null and s.ended_at is null and now() < s.ends_at $$;

-- A 6-character code no other open class is using.
create or replace function cbt._open_class_code() returns text
language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare v text; i int := 0;
begin
  loop
    v := cbt._class_code(); i := i + 1;
    exit when i > 20 or not exists (select 1 from cbt.class_sessions s where s.code = v and s.started_at is not null and s.ended_at is null and now() < s.ends_at);
  end loop;
  return v;
end $$;

create or replace function cbt._session_json(s cbt.class_sessions, p_with_code boolean) returns jsonb
language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  select jsonb_build_object(
    'id', s.id, 'date', s.class_date, 'slot', s.slot, 'slot_label', cbt._slot_label(s.slot), 'subject', s.subject,
    'started_at', s.started_at, 'late_after', s.started_at + make_interval(mins => s.late_after_min), 'grace_min', s.late_after_min,
    'ends_at', s.ends_at, 'ended_at', s.ended_at, 'open', cbt._session_open(s),
    'started_by', (select c.full_name from cbt._fi_contact(s.started_by) c)
  ) || case when p_with_code then jsonb_build_object('code', s.code) else '{}'::jsonb end $$;

-- ---------------------------------------------------------------------------------------------------------
-- per-class attendance summary for one student (same keys as before, plus present/absent and richer recent rows)

create or replace function cbt._attendance(p_user uuid, p_from timestamptz default '-infinity', p_to timestamptz default 'infinity')
returns jsonb language sql stable security definer set search_path to 'cbt', 'pg_temp' as $$
  with s as (
    select cs.*, (cs.ended_at is null and now() < cs.ends_at) is_open
      from cbt.class_sessions cs
     where cs.slot is not null and cs.started_at is not null and cs.started_at <= now()
       and (cs.slot <> 'day' or exists (select 1 from cbt.class_attendance x where x.session_id = cs.id))   -- old auto day-sessions only if used
       and cs.started_at >= greatest(p_from, coalesce((((cbt._plan_start(p_user) at time zone 'Africa/Lagos')::date)::timestamp at time zone 'Africa/Lagos'), '-infinity'))
       and cs.started_at < p_to),
  m as (
    select s.class_date, s.slot, s.subject, s.started_at, a.status, a.at,
           case a.status when 'present' then 1 when 'late' then 2 when 'excused' then 3 else 4 end rk
      from s left join cbt.class_attendance a on a.session_id = s.id and a.user_id = p_user
     where not (a.status is null and s.is_open)),          -- a class still in progress is not "missed" yet
  k as (
    select distinct on (class_date, slot) class_date, slot, rk, at, coalesce(status, 'absent') status,
           case when rk < 4 then subject
                else (select string_agg(distinct m2.subject, ' / ') from m m2 where m2.class_date = m.class_date and m2.slot = m.slot) end subject,
           min(started_at) over (partition by class_date, slot) slot_start
      from m order by class_date, slot, rk, started_at)
  select jsonb_build_object(
    'held', count(*) filter (where status <> 'excused'),
    'attended', count(*) filter (where status in ('present', 'late')),
    'present', count(*) filter (where status = 'present'),
    'late', count(*) filter (where status = 'late'),
    'excused', count(*) filter (where status = 'excused'),
    'absent', count(*) filter (where status = 'absent'),
    'rate', round(100.0 * count(*) filter (where status in ('present', 'late')) / nullif(count(*) filter (where status <> 'excused'), 0)),
    'recent', coalesce((select jsonb_agg(jsonb_build_object('date', r.class_date, 'slot', r.slot, 'slot_label', cbt._slot_label(r.slot),
                                                            'subject', r.subject, 'status', r.status, 'at', r.at) order by r.slot_start desc)
                          from (select * from k order by slot_start desc limit 12) r), '[]'::jsonb))
  from k $$;

-- ---------------------------------------------------------------------------------------------------------
-- student RPCs

create or replace function cbt.class_my_attendance() returns jsonb
language plpgsql stable security definer set search_path to 'cbt', 'pg_temp' as $$
declare uid uuid := auth.uid();
begin
  if uid is null or cbt.is_guest() then return null; end if;
  if not cbt._is_paid_student(uid) then return jsonb_build_object('paid', false); end if;
  return jsonb_build_object('paid', true, 'plan', cbt._plan_name(uid), 'now', now(),
    'today', (select coalesce(jsonb_agg(cbt._session_json(s, false) || jsonb_build_object('status', a.status, 'at', a.at) order by s.started_at), '[]'::jsonb)
                from cbt.class_sessions s left join cbt.class_attendance a on a.session_id = s.id and a.user_id = uid
               where s.class_date = cbt._lagos_today() and s.slot in ('A', 'B', 'X') and s.started_at is not null),
    'stats', cbt._attendance(uid));
end $$;

create or replace function cbt.class_checkin_code(p_code text) returns jsonb
language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare uid uuid := auth.uid(); v_code text := upper(regexp_replace(coalesce(p_code, ''), '\s', '', 'g'));
        s cbt.class_sessions; v_status text; v_tries int; v_prev text;
begin
  if uid is null or cbt.is_guest() then return jsonb_build_object('ok', false, 'reason', 'sign_in'); end if;
  if not cbt._is_paid_student(uid) then return jsonb_build_object('ok', false, 'reason', 'not_enrolled'); end if;

  select count(*) into v_tries from cbt.checkin_tries where user_id = uid and at > now() - interval '30 minutes';
  if v_tries >= 10 then return jsonb_build_object('ok', false, 'reason', 'too_many_tries'); end if;

  select * into s from cbt.class_sessions cs
   where cs.code = v_code and cs.slot in ('A', 'B', 'X') and cs.started_at is not null and cs.ended_at is null and now() < cs.ends_at
   order by cs.started_at desc limit 1;

  if s.id is null then
    insert into cbt.checkin_tries (user_id, session_id) values (uid, null);
    if not exists (select 1 from cbt.class_sessions cs where cs.slot in ('A', 'B', 'X') and cs.started_at is not null and cs.ended_at is null and now() < cs.ends_at) then
      return jsonb_build_object('ok', false, 'reason', 'no_live_class');
    end if;
    return jsonb_build_object('ok', false, 'reason', 'wrong_code', 'tries_left', greatest(0, 9 - v_tries));
  end if;

  select status into v_prev from cbt.class_attendance where session_id = s.id and user_id = uid;
  if v_prev in ('present', 'late') then
    return jsonb_build_object('ok', true, 'already', true, 'status', v_prev, 'subject', s.subject, 'stats', cbt._attendance(uid));
  end if;

  v_status := case when now() > s.started_at + make_interval(mins => s.late_after_min) then 'late' else 'present' end;
  insert into cbt.class_attendance (session_id, user_id, status, method) values (s.id, uid, v_status, 'code')
  on conflict (session_id, user_id) do update set status = excluded.status, method = 'code', at = now(), marked_by = null;
  return jsonb_build_object('ok', true, 'status', v_status, 'subject', s.subject, 'session_id', s.id, 'stats', cbt._attendance(uid));
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- staff RPCs

create or replace function cbt.staff_class_today() returns jsonb
language plpgsql stable security definer set search_path to 'cbt', 'pg_temp' as $$
begin
  perform cbt._require_class_staff();
  return jsonb_build_object('role', cbt.my_role(), 'now', now(), 'date', cbt._lagos_today(),
    'enrolled', (select count(distinct e.user_id) from public.entitlements e where e.resource_id like 'cohort-%' and e.is_active and e.revoked_at is null
                   and (e.expires_at is null or e.expires_at > now()) and e.user_id is not null),
    'today', (select coalesce(jsonb_agg(cbt._session_json(s, true) || jsonb_build_object(
                  'present', (select count(*) from cbt.class_attendance a where a.session_id = s.id and a.status = 'present'),
                  'late', (select count(*) from cbt.class_attendance a where a.session_id = s.id and a.status = 'late')) order by s.started_at), '[]'::jsonb)
                from cbt.class_sessions s where s.class_date = cbt._lagos_today() and s.slot in ('A', 'B', 'X') and s.started_at is not null),
    'history', (select coalesce(jsonb_agg(jsonb_build_object('id', h.id, 'date', h.class_date, 'slot', h.slot, 'slot_label', cbt._slot_label(h.slot),
                  'subject', h.subject, 'started_at', h.started_at,
                  'attended', (select count(*) from cbt.class_attendance a where a.session_id = h.id and a.status in ('present', 'late'))) order by h.started_at desc), '[]'::jsonb)
                from (select * from cbt.class_sessions cs where cs.slot is not null and cs.started_at is not null
                        and (cs.slot <> 'day' or exists (select 1 from cbt.class_attendance x where x.session_id = cs.id))
                      order by cs.started_at desc limit 60) h));
end $$;

create or replace function cbt.staff_start_class(p_slot text, p_subject text, p_grace int default 15) returns jsonb
language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare uid uuid := cbt._require_class_staff(); v_subject text := btrim(coalesce(p_subject, '')); v_title text; s cbt.class_sessions;
begin
  if p_slot not in ('A', 'B', 'X') then raise exception 'slot must be A, B or X' using errcode = '22023'; end if;
  if length(v_subject) not between 2 and 60 then raise exception 'subject is required' using errcode = '22023'; end if;
  if coalesce(p_grace, 15) not between 0 and 60 then raise exception 'grace must be 0 to 60 minutes' using errcode = '22023'; end if;
  v_title := v_subject || ' · ' || cbt._slot_label(p_slot);

  select * into s from cbt.class_sessions where class_date = cbt._lagos_today() and title = v_title for update;
  if found then
    if cbt._session_open(s) then return jsonb_build_object('ok', true, 'already', true, 'session', cbt._session_json(s, true)); end if;
    -- Ended by mistake: reopen check-in with a fresh code. Lateness still counts from the original start.
    update cbt.class_sessions set ended_at = null, ends_at = greatest(ends_at, now() + interval '1 hour'), code = cbt._open_class_code()
     where id = s.id returning * into s;
    perform cbt._audit('class_reopen', 'class_sessions', s.id::text, jsonb_build_object('subject', v_subject, 'slot', p_slot));
    return jsonb_build_object('ok', true, 'reopened', true, 'session', cbt._session_json(s, true));
  end if;

  insert into cbt.class_sessions (class_date, title, subject, slot, starts_at, ends_at, started_at, started_by, created_by, late_after_min, code)
  values (cbt._lagos_today(), v_title, v_subject, p_slot, now(), now() + interval '2 hours 30 minutes', now(), uid, uid, coalesce(p_grace, 15), cbt._open_class_code())
  returning * into s;
  perform cbt._audit('class_start', 'class_sessions', s.id::text, jsonb_build_object('subject', v_subject, 'slot', p_slot, 'grace', s.late_after_min));
  return jsonb_build_object('ok', true, 'session', cbt._session_json(s, true));
end $$;

create or replace function cbt.staff_end_class(p_session uuid) returns jsonb
language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare s cbt.class_sessions;
begin
  perform cbt._require_class_staff();
  update cbt.class_sessions set ended_at = now() where id = p_session and ended_at is null returning * into s;
  if s.id is null then select * into s from cbt.class_sessions where id = p_session; end if;
  if s.id is null then raise exception 'class not found' using errcode = 'P0002'; end if;
  perform cbt._audit('class_end', 'class_sessions', s.id::text, '{}'::jsonb);
  return jsonb_build_object('ok', true, 'session', cbt._session_json(s, true));
end $$;

-- Same signature as before; now also avoids clashing with another open class's code.
create or replace function cbt.staff_new_code(p_session uuid) returns text
language plpgsql volatile security definer set search_path to 'cbt', 'pg_temp' as $$
declare v text;
begin
  perform cbt._require_class_staff();
  v := cbt._open_class_code();
  update cbt.class_sessions set code = v where id = p_session;
  return v;
end $$;

-- Same shape as before plus "elsewhere": the parallel class (same date and slot) the student attended instead.
create or replace function cbt.staff_roster(p_session uuid) returns jsonb
language plpgsql stable security definer set search_path to 'cbt', 'pg_temp' as $$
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

-- ---------------------------------------------------------------------------------------------------------
-- privileges

revoke all on function cbt._lagos_today(), cbt._slot_label(text), cbt._session_open(cbt.class_sessions), cbt._open_class_code(),
  cbt._session_json(cbt.class_sessions, boolean), cbt._attendance(uuid, timestamptz, timestamptz) from public, anon, authenticated;
revoke all on function cbt.class_my_attendance(), cbt.class_checkin_code(text), cbt.staff_class_today(), cbt.staff_start_class(text, text, int),
  cbt.staff_end_class(uuid), cbt.staff_new_code(uuid), cbt.staff_roster(uuid) from public, anon;
grant execute on function cbt.class_my_attendance(), cbt.class_checkin_code(text), cbt.staff_class_today(), cbt.staff_start_class(text, text, int),
  cbt.staff_end_class(uuid), cbt.staff_new_code(uuid), cbt.staff_roster(uuid) to authenticated;
