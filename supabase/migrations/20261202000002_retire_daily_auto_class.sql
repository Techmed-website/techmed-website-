-- Run AFTER the new dashboard + staff portal (tutor-started classes) are deployed.
-- Retires the automatic once-a-day "Live class" session and the RPCs only the old pages used.

do $$ begin perform cron.unschedule('kairo-class-session'); exception when others then null; end $$;

-- Auto-created day sessions nobody checked into (e.g. ones created after the switch) are noise in the history.
delete from cbt.class_sessions s
 where s.slot is distinct from 'A' and s.slot is distinct from 'B' and s.slot is distinct from 'X'
   and s.title = 'Live class'
   and not exists (select 1 from cbt.class_attendance a where a.session_id = s.id);

drop function if exists cbt.my_attendance();
drop function if exists cbt.class_checkin(text);
drop function if exists cbt.staff_today();
drop function if exists cbt.ensure_class_session(date);
