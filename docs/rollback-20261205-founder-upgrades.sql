-- Rollback for 20261205000002_founder_upgrades_and_roster_guards.sql (+ 000003).
-- Order matters. Run all of it in one transaction.
begin;

-- 1. Switch off every founder upgrade first. Without the new roster, an upgrade row would otherwise look like an
--    ordinary plan entitlement and could outlive its pay-by date.
update public.entitlements
   set revoked_at = coalesce(revoked_at, now()),
       revocation_reason = coalesce(revocation_reason, 'Rolled back with the upgrade feature'),
       updated_at = now()
 where grant_source = 'admin_grant' and metadata ->> 'granted_via' = 'admin_upgrade';

-- 2. Stop the scheduled jobs.
select cron.unschedule('techmed-upgrade-deadlines');
select cron.unschedule('techmed-link-verified-accounts');

-- 3. Drop the new functions.
drop function if exists cbt.staff_roster_health();
drop function if exists cbt.admin_list_upgrades(text);
drop function if exists cbt.admin_revoke_upgrade(uuid, text);
drop function if exists cbt.admin_set_upgrade_deadline(uuid, timestamptz);
drop function if exists cbt.admin_upgrade_student(text, text, timestamptz, int, text);
drop function if exists cbt._expire_upgrades();

-- 4. Restore the roster as it was after 20261205000001: drop the upgrade-aware versions, then re-run these parts of
--    supabase/migrations/20261205000001_authoritative_paid_student_roster.sql, in this order:
--    section 2 (cbt._paid_entitlements), section 3 (cbt._paid_roster), section 5 (cbt.staff_students),
--    then the REVOKE ... from public, anon, authenticated line for the two helpers.
drop function if exists cbt._paid_roster();
drop function if exists cbt._paid_entitlements();
-- (re-run sections 2, 3 and 5 here)

commit;
