-- Paid-student roster + founder upgrade regression suite.
-- Run against the real database; it changes data to exercise edge cases and then ENDS WITH A DELIBERATE EXCEPTION,
-- so every change is rolled back. A passing run prints "PAID-ROSTER-TESTS" followed by one PASS/FAIL line per check
-- inside the error message. Any line starting with FAIL means the roster or upgrade logic regressed.
do $$
declare
  res text[] := '{}';
  adm uuid; tut uuid; sch uuid; pur uuid; mas uuid; ult uuid; nonpaid uuid; ebook uuid; unconf uuid; pur_email text;
  j jsonb; n int; n2 int; code text; sess jsonb; d text; up uuid; tot int; orig_exp timestamptz; r jsonb;
begin
  select id into adm from cbt.profiles where role::text = 'admin' order by created_at limit 1;
  select id into tut from cbt.profiles where role::text = 'tutor' order by created_at limit 1;
  select user_id into sch from cbt._paid_roster() where grant_type = 'scholarship' and user_id is not null and entitlement_count = 1 limit 1;
  select user_id into pur from cbt._paid_roster() where grant_type = 'purchase' and plan_level = 1 and entitlement_count = 1 and not has_upgrade and user_id is not null limit 1;
  select user_id into mas from cbt._paid_roster() where plan_level = 2 and user_id is not null limit 1;
  select user_id into ult from cbt._paid_roster() where plan_level = 3 and user_id is not null limit 1;
  select u.id into nonpaid from auth.users u where not exists (select 1 from cbt._paid_roster() r where r.user_id = u.id) and not coalesce(u.is_anonymous, false) and u.email_confirmed_at is not null limit 1;
  select u.id into unconf from auth.users u where u.email_confirmed_at is null and not coalesce(u.is_anonymous, false) and u.email is not null limit 1;
  select lower(btrim(email)) into pur_email from auth.users where id = pur;

  -- ---------- roster integrity + health ----------
  select count(*) into tot from cbt._paid_roster();
  perform set_config('request.jwt.claims', jsonb_build_object('sub', adm, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', adm::text, true);
  set local role authenticated;
  j := cbt.staff_roster_health();
  reset role;
  res := array_append(res, format('%s health: roster=%s independent=%s unrecognised=%s ok=%s', case when (j->>'ok')='true' then 'PASS' else 'FAIL' end, j->>'roster', j->>'independent', j->>'checkin_unrecognised', j->>'ok'));
  select count(*) - count(distinct student_key) into n from cbt._paid_roster();
  res := array_append(res, format('%s one row per student (duplicates=%s)', case when n = 0 then 'PASS' else 'FAIL' end, n));
  set local role authenticated; j := cbt.staff_students(); reset role;
  res := array_append(res, format('%s staff_students lists every roster student: %s of %s', case when jsonb_array_length(j) = tot then 'PASS' else 'FAIL' end, jsonb_array_length(j), tot));
  res := array_append(res, format('%s students with no cbt.profiles row are listed (%s)', case when (select count(*) from jsonb_array_elements(j) x where (x->>'user_id') is not null and not exists (select 1 from cbt.profiles p where p.id = (x->>'user_id')::uuid)) = (select count(*) from cbt._paid_roster() r where r.user_id is not null and not exists (select 1 from cbt.profiles p where p.id = r.user_id)) then 'PASS' else 'FAIL' end,
     (select count(*) from jsonb_array_elements(j) x where (x->>'user_id') is not null and not exists (select 1 from cbt.profiles p where p.id = (x->>'user_id')::uuid))));
  res := array_append(res, format('%s no active plan entitlement is left unlinked while a verified account exists', case when not exists (select 1 from cbt._paid_roster() where link_status = 'email_match') then 'PASS' else 'INFO (auto-link job will fix within 10 min)' end));
  res := array_append(res, format('%s cron jobs present: %s', case when (select count(*) from cron.job where jobname in ('techmed-upgrade-deadlines', 'techmed-link-verified-accounts')) = 2 then 'PASS' else 'FAIL' end, (select string_agg(jobname || '@' || schedule, ', ') from cron.job where jobname in ('techmed-upgrade-deadlines', 'techmed-link-verified-accounts'))));

  -- ---------- check-in for purchase, scholarship, mastery, ultimate ----------
  set local role authenticated; sess := cbt.staff_start_class('X', 'Regression class', 15); reset role;
  code := sess->'session'->>'code';
  foreach up in array array[sch, pur, mas, ult] loop
    continue when up is null;
    perform set_config('request.jwt.claims', jsonb_build_object('sub', up, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', up::text, true);
    set local role authenticated;
    j := cbt.class_my_attendance(); d := cbt.class_checkin_code(code)::text;
    reset role;
    res := array_append(res, format('%s check-in %s plan=%s result=%s', case when (j->>'paid')='true' and d::jsonb->>'ok'='true' and position(code in j::text)=0 then 'PASS' else 'FAIL' end, left(up::text, 8), j->>'plan', d::jsonb->>'status'));
  end loop;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', nonpaid, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', nonpaid::text, true);
  set local role authenticated; d := cbt.class_checkin_code(code)::text; reset role;
  res := array_append(res, format('%s non-paid account is refused (%s)', case when d::jsonb->>'reason' = 'not_enrolled' then 'PASS' else 'FAIL' end, d::jsonb->>'reason'));

  -- ---------- expiry, grace, revocation, duplicates, e-books, unlinked ----------
  select min(expires_at) into orig_exp from public.entitlements where user_id = pur and public.canonical_product_id(resource_id) = 'cohort-core';
  update public.entitlements set expires_at = now() - interval '1 day' where user_id = pur and public.canonical_product_id(resource_id) like 'cohort-%';
  res := array_append(res, format('%s expired 1 day ago stays in (grace)', case when (select in_grace from cbt._paid_roster() where user_id = pur) then 'PASS' else 'FAIL' end));
  update public.entitlements set expires_at = now() - interval '4 days' where user_id = pur and public.canonical_product_id(resource_id) like 'cohort-%';
  res := array_append(res, format('%s expired 4 days ago is out', case when not exists (select 1 from cbt._paid_roster() where user_id = pur) and not cbt._is_paid_student(pur) then 'PASS' else 'FAIL' end));
  update public.entitlements set expires_at = orig_exp where user_id = pur and public.canonical_product_id(resource_id) like 'cohort-%';
  update public.entitlements set revoked_at = now() where user_id = pur and public.canonical_product_id(resource_id) like 'cohort-%';
  res := array_append(res, format('%s revoked is out', case when not cbt._is_paid_student(pur) then 'PASS' else 'FAIL' end));
  update public.entitlements set revoked_at = null where user_id = pur and public.canonical_product_id(resource_id) like 'cohort-%';

  insert into public.entitlements (user_id, customer_email, resource_id, grant_source, is_active, expires_at, starts_at)
    select sch, lower(email), 'cohort-core', 'purchase', true, now() + interval '30 days', now() - interval '1 hour' from auth.users where id = sch;
  select count(*) into n from cbt._paid_roster() where user_id = sch;
  res := array_append(res, format('%s multiple entitlements still one row (%s)', case when n = 1 then 'PASS' else 'FAIL' end, n));
  select id into ebook from auth.users u where not exists (select 1 from cbt._paid_roster() r where r.user_id = u.id) and u.email_confirmed_at is not null and not coalesce(u.is_anonymous, false) offset 3 limit 1;
  insert into public.entitlements (user_id, customer_email, resource_id, grant_source, is_active, starts_at)
    select ebook, lower(email), 'physics-booster', 'purchase', true, now() - interval '1 day' from auth.users where id = ebook;
  res := array_append(res, format('%s e-book buyer is not a paid-class student', case when not cbt._is_paid_student(ebook) then 'PASS' else 'FAIL' end));
  insert into public.entitlements (user_id, customer_email, resource_id, grant_source, is_active, expires_at, starts_at)
    values (null, '  Zz.Unlinked.Test@Example.INVALID ', 'cohort-core', 'purchase', true, now() + interval '30 days', now() - interval '1 hour');
  insert into public.entitlements (user_id, customer_email, resource_id, grant_source, is_active, expires_at, starts_at)
    select null, upper(email), 'cohort-core', 'purchase', true, now() + interval '30 days', now() - interval '1 hour' from auth.users where id = unconf;
  res := array_append(res, format('%s unlinked student listed once, unconfirmed email never linked', case when (select count(*) from cbt._paid_roster() where student_key = 'email:zz.unlinked.test@example.invalid' and link_status = 'unlinked') = 1 and (select link_status from cbt._paid_roster() where email = lower((select email from auth.users where id = unconf)) limit 1) = 'unlinked' then 'PASS' else 'FAIL' end));

  -- ---------- founder upgrades ----------
  perform set_config('request.jwt.claims', jsonb_build_object('sub', adm, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', adm::text, true);
  set local role authenticated;
  r := cbt.admin_upgrade_student(pur_email, 'mastery', now() + interval '10 days', 5000, 'paid half by transfer');
  reset role;
  up := (r->>'entitlement_id')::uuid;
  res := array_append(res, format('%s U1 upgrade Core->Mastery: roster level=%s grant_type=%s has_upgrade=%s plan_name=%s', case when (select plan_level = 2 and has_upgrade and grant_type = 'purchase' from cbt._paid_roster() where user_id = pur) and cbt._plan_name(pur) = 'Mastery' and cbt._is_paid_student(pur) then 'PASS' else 'FAIL' end,
     (select plan_level from cbt._paid_roster() where user_id = pur), (select grant_type from cbt._paid_roster() where user_id = pur), (select has_upgrade from cbt._paid_roster() where user_id = pur), cbt._plan_name(pur)));
  res := array_append(res, format('%s U1b real access system sees Mastery (resource_access_for=%s, plan_status_for=%s)', case when public.resource_access_for(pur, pur_email, 'cohort-mastery') and (select plan from public.plan_status_for(pur, pur_email)) = 'cohort-mastery' then 'PASS' else 'FAIL' end, public.resource_access_for(pur, pur_email, 'cohort-mastery'), (select plan from public.plan_status_for(pur, pur_email))));
  res := array_append(res, format('%s U2 audit row written', case when exists (select 1 from cbt.audit_log where action = 'upgrade_student' and entity_id = up::text) then 'PASS' else 'FAIL' end));

  set local role authenticated;
  begin perform cbt.admin_upgrade_student(pur_email, 'mastery', now() + interval '5 days'); res := array_append(res, 'FAIL U3 same plan accepted'); exception when others then res := array_append(res, 'PASS U3 same plan refused: ' || sqlerrm); end;
  begin perform cbt.admin_upgrade_student(pur_email, 'core', null); res := array_append(res, 'FAIL U3 downgrade accepted'); exception when others then res := array_append(res, 'PASS U3 downgrade refused: ' || sqlerrm); end;
  begin perform cbt.admin_upgrade_student(pur_email, 'platinum', null); res := array_append(res, 'FAIL U3 unknown plan accepted'); exception when others then res := array_append(res, 'PASS U3 unknown plan refused: ' || sqlerrm); end;
  begin perform cbt.admin_upgrade_student(pur_email, 'ultimate', now() - interval '1 day'); res := array_append(res, 'FAIL U3 past deadline accepted'); exception when others then res := array_append(res, 'PASS U3 past deadline refused: ' || sqlerrm); end;
  begin perform cbt.admin_upgrade_student('nobody.here@example.com', 'ultimate', null); res := array_append(res, 'FAIL U3 non-student accepted'); exception when others then res := array_append(res, 'PASS U3 non-student refused: ' || sqlerrm); end;
  begin perform cbt.admin_upgrade_student('not-an-email', 'ultimate', null); res := array_append(res, 'FAIL U3 bad email accepted'); exception when others then res := array_append(res, 'PASS U3 bad email refused: ' || sqlerrm); end;
  reset role;

  perform set_config('request.jwt.claims', jsonb_build_object('sub', pur, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', pur::text, true);
  set local role authenticated;
  begin perform cbt.admin_upgrade_student(pur_email, 'ultimate', null); res := array_append(res, 'FAIL U4 student could upgrade themselves'); exception when others then res := array_append(res, 'PASS U4 student cannot upgrade: ' || sqlerrm); end;
  begin perform cbt.admin_set_upgrade_deadline(up, null); res := array_append(res, 'FAIL U4 student could change deadline'); exception when others then res := array_append(res, 'PASS U4 student cannot change deadline: ' || sqlerrm); end;
  begin perform cbt.admin_revoke_upgrade(up, 'x'); res := array_append(res, 'FAIL U4 student could revoke'); exception when others then res := array_append(res, 'PASS U4 student cannot revoke: ' || sqlerrm); end;
  begin perform cbt.admin_list_upgrades(null); res := array_append(res, 'FAIL U4 student could list upgrades'); exception when others then res := array_append(res, 'PASS U4 student cannot list upgrades: ' || sqlerrm); end;
  reset role;
  if tut is not null then
    perform set_config('request.jwt.claims', jsonb_build_object('sub', tut, 'role', 'authenticated')::text, true);
    perform set_config('request.jwt.claim.sub', tut::text, true);
    set local role authenticated;
    begin perform cbt.admin_upgrade_student(pur_email, 'ultimate', null); res := array_append(res, 'FAIL U4 tutor could upgrade'); exception when others then res := array_append(res, 'PASS U4 tutor (not founder) cannot upgrade: ' || sqlerrm); end;
    reset role;
  end if;
  set local role anon;
  begin perform cbt.admin_upgrade_student(pur_email, 'ultimate', null); res := array_append(res, 'FAIL U4 anon could upgrade'); exception when others then res := array_append(res, 'PASS U4 anon cannot upgrade: ' || sqlerrm); end;
  reset role;

  -- deadline passes: roster drops the upgrade instantly, cron job revokes it for the rest of the system
  update public.entitlements set metadata = metadata || jsonb_build_object('pay_by', now() - interval '1 minute'), expires_at = now() - interval '1 minute' where id = up;
  res := array_append(res, format('%s U5 after the pay-by date the roster is back to Core at once (level=%s)', case when (select plan_level from cbt._paid_roster() where user_id = pur) = 1 and cbt._is_paid_student(pur) then 'PASS' else 'FAIL' end, (select plan_level from cbt._paid_roster() where user_id = pur)));
  n := cbt._expire_upgrades();
  res := array_append(res, format('%s U5b cron job revoked %s upgrade; real access back to Core (mastery access=%s, plan=%s)', case when n = 1 and not public.resource_access_for(pur, pur_email, 'cohort-mastery') and (select plan from public.plan_status_for(pur, pur_email)) = 'cohort-core' then 'PASS' else 'FAIL' end, n, public.resource_access_for(pur, pur_email, 'cohort-mastery'), (select plan from public.plan_status_for(pur, pur_email))));

  -- extend: reinstates
  perform set_config('request.jwt.claims', jsonb_build_object('sub', adm, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', adm::text, true);
  set local role authenticated;
  perform cbt.admin_set_upgrade_deadline(up, now() + interval '5 days');
  reset role;
  res := array_append(res, format('%s U6 extending the date reinstates the upgrade', case when (select plan_level from cbt._paid_roster() where user_id = pur) = 2 then 'PASS' else 'FAIL' end));
  -- no deadline
  set local role authenticated;
  perform cbt.admin_set_upgrade_deadline(up, null);
  reset role;
  n := cbt._expire_upgrades();
  res := array_append(res, format('%s U7 "no deadline" stays active (expired by cron=%s, pay_by=%s)', case when n = 0 and (select plan_level from cbt._paid_roster() where user_id = pur) = 2 and (select upgrade_pay_by from cbt._paid_roster() where user_id = pur) is null then 'PASS' else 'FAIL' end, n, (select upgrade_pay_by from cbt._paid_roster() where user_id = pur)));
  -- revoke
  set local role authenticated;
  perform cbt.admin_revoke_upgrade(up, 'test');
  j := cbt.admin_list_upgrades(pur_email);
  reset role;
  res := array_append(res, format('%s U8 revoke returns student to Core; list shows status=%s', case when (select plan_level from cbt._paid_roster() where user_id = pur) = 1 and j->0->>'status' = 'revoked' then 'PASS' else 'FAIL' end, j->0->>'status'));
  -- upgrade a student who has not created an account yet
  set local role authenticated;
  r := cbt.admin_upgrade_student('zz.unlinked.test@example.invalid', 'ultimate', now() + interval '3 days', null, 'unlinked upgrade');
  reset role;
  res := array_append(res, format('%s U9 unlinked student can be upgraded (stays one row, level=%s, link=%s)', case when (select count(*) from cbt._paid_roster() where student_key = 'email:zz.unlinked.test@example.invalid') = 1 and (select plan_level from cbt._paid_roster() where student_key = 'email:zz.unlinked.test@example.invalid') = 3 then 'PASS' else 'FAIL' end,
     (select plan_level from cbt._paid_roster() where student_key = 'email:zz.unlinked.test@example.invalid'), (select link_status from cbt._paid_roster() where student_key = 'email:zz.unlinked.test@example.invalid')));
  set local role authenticated; j := cbt.staff_roster_health(); reset role;
  res := array_append(res, format('%s U10 health still ok after all changes (roster=%s independent=%s)', case when (j->>'ok')='true' then 'PASS' else 'FAIL' end, j->>'roster', j->>'independent'));

  raise exception E'PAID-ROSTER-TESTS\n%', array_to_string(res, E'\n');
end $$;
