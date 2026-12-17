-- =====================================================================
-- The Ark version 36: clock-in rules for callers (Central time)
--   * No clock-in before 9:00 AM, and none that would start at or after 5:00 PM.
--   * Clock-in time snaps to 15-minute steps with a 5-minute grace:
--     9:00-9:05 -> 9:00, 9:06-9:20 -> 9:15, 9:21-9:35 -> 9:30, and so on.
--   * Every open caller shift is clocked out at 5:00 PM on the day it started (auto_clock_out()).
--     It runs whenever a caller uses the time clock and whenever timesheets load, and every 5 minutes
--     through pg_cron when that extension is available.
--   * Admins and Owners are not limited; admins can still fix any shift by hand.
--   * Only shifts clocked in after this update follow the rules (time_entries.ruled). Every shift already in
--     The Ark, including anyone clocked in right now, stays exactly as it is.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

alter table public.time_entries add column if not exists ruled boolean not null default false;

-- 15-minute step with 5 minutes of grace, in Central time.
create or replace function public.round_clock_in(p_at timestamptz) returns timestamptz
language sql stable set search_path = public as $$
  with t as (select date_trunc('minute', p_at at time zone 'America/Chicago') as l),
       q as (select l, date_trunc('hour', l) + make_interval(mins => (extract(minute from l)::int / 15) * 15) as base from t)
  select (case when extract(epoch from (l - base)) / 60 <= 5 then base else base + interval '15 minutes' end) at time zone 'America/Chicago' from q
$$;

-- 5:00 PM Central on the day a shift started.
create or replace function public.shift_end(p_in timestamptz) returns timestamptz
language sql stable set search_path = public as $$
  select ((p_in at time zone 'America/Chicago')::date + time '17:00') at time zone 'America/Chicago'
$$;

-- Clock out every caller shift still open after 5:00 PM (at 5:00 PM). A running break counts up to 5:00 PM.
create or replace function public.auto_clock_out() returns int
language plpgsql security definer set search_path = public as $$
declare r record; n int := 0; fin timestamptz; brk int;
begin
  for r in select e.* from public.time_entries e join public.profiles p on p.id = e.caller_id
            where e.clock_out is null and e.ruled and p.role = 'caller' and now() >= public.shift_end(e.clock_in) for update of e loop
    fin := greatest(public.shift_end(r.clock_in), r.clock_in + interval '1 minute');
    brk := r.break_minutes + case when r.break_started_at is null then 0
             else greatest(0, round(extract(epoch from (least(fin, now()) - r.break_started_at)) / 60)::int) end;
    brk := least(brk, floor(extract(epoch from (fin - r.clock_in)) / 60)::int, 1440);
    update public.time_entries
       set clock_out = fin, break_minutes = greatest(0, brk), break_started_at = null,
           note = btrim(coalesce(note, '') || ' Clocked out automatically at 5:00 PM.')
     where id = r.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function public.auto_clock_out() from anon;
grant execute on function public.auto_clock_out() to authenticated;

create or replace function public.clock_in() returns public.time_entries
language plpgsql security definer set search_path = public as $$
declare r public.time_entries; is_caller boolean; v_at timestamptz; mins int;
begin
  if not public.is_member() then raise exception 'Sign in to The Ark first.'; end if;
  perform public.auto_clock_out();
  if exists (select 1 from public.time_entries where caller_id = auth.uid() and clock_out is null) then
    raise exception 'You are already clocked in.';
  end if;
  is_caller := exists (select 1 from public.profiles where id = auth.uid() and role = 'caller');
  v_at := now();
  if is_caller then
    mins := extract(hour from (now() at time zone 'America/Chicago'))::int * 60 + extract(minute from (now() at time zone 'America/Chicago'))::int;
    if mins < 9 * 60 then raise exception 'Clock-in opens at 9:00 AM.'; end if;
    v_at := public.round_clock_in(now());
    if v_at >= public.shift_end(now()) then raise exception 'Clock-in is closed for today. Shifts end at 5:00 PM.'; end if;
  end if;
  insert into public.time_entries (caller_id, clock_in, created_by, ruled) values (auth.uid(), v_at, auth.uid(), is_caller) returning * into r;
  return r;
end $$;

-- Clock out. p_break = total break minutes for the shift (null = use the break timer).
create or replace function public.clock_out(p_break int default null) returns public.time_entries
language plpgsql security definer set search_path = public as $$
declare r public.time_entries; mins int;
begin
  perform public.auto_clock_out();
  select * into r from public.time_entries where caller_id = auth.uid() and clock_out is null for update;
  if not found then
    if exists (select 1 from public.time_entries where caller_id = auth.uid() and note like '%Clocked out automatically at 5:00 PM.%'
                 and clock_out > now() - interval '1 day') then
      raise exception 'You were clocked out automatically at 5:00 PM.';
    end if;
    raise exception 'You are not clocked in.';
  end if;
  if now() <= r.clock_in then
    raise exception 'Your shift starts at %. Wait until then to clock out, or ask an admin to remove it.',
      to_char(r.clock_in at time zone 'America/Chicago', 'FMHH12:MI AM');
  end if;
  mins := coalesce(p_break, r.break_minutes + case when r.break_started_at is null then 0
            else greatest(0, round(extract(epoch from (now() - r.break_started_at)) / 60)::int) end);
  if mins < 0 or mins > 1440 then raise exception 'Enter break minutes from 0 to 1440.'; end if;
  if extract(epoch from (now() - r.clock_in)) < mins * 60 then
    raise exception 'The break is longer than the shift. Lower the break minutes.';
  end if;
  update public.time_entries set clock_out = now(), break_minutes = mins, break_started_at = null
   where id = r.id returning * into r;
  return r;
end $$;

-- Close shifts at 5:00 PM even when nobody has The Ark open (every 5 minutes), if pg_cron can be turned on.
do $$
begin
  begin
    create extension if not exists pg_cron;
  exception when others then
    raise notice 'pg_cron is not available; shifts close at 5:00 PM the next time anyone opens the time clock or timesheets.';
    return;
  end;
  begin
    perform cron.unschedule('ark-auto-clock-out');
  exception when others then null;
  end;
  perform cron.schedule('ark-auto-clock-out', '*/5 * * * *', 'select public.auto_clock_out()');
exception when others then
  raise notice 'Could not schedule the 5:00 PM clock-out job (%); it still runs whenever the time clock or timesheets load.', sqlerrm;
end $$;

select 'The Ark v36 is ready' as result;
