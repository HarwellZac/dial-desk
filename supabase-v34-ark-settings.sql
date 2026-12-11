-- =====================================================================
-- The Ark version 34: Owner settings, caller "My appointments", deliverables notepad
--   * app_settings: lists the Owners edit from Settings in the top bar (Lead Source, Client Source, Deal Type).
--     Everyone signed in can read them; only Owners can change them.
--   * Deal Type is no longer limited to the three built-in values, so Owners can add their own.
--   * my_appointments(): a caller's own booked appointments (their deals plus the Appointments sheet rows
--     with their name as CSR), for Reports > My appointments. Callers still can't see deals themselves.
--   * opportunities.deliverables_pad (+ _at, _by): the Deliverable Whiteboard notepad on each deal.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

create table if not exists public.app_settings (
  key text primary key,
  value jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null
);
alter table public.app_settings enable row level security;
drop policy if exists "read settings" on public.app_settings;
create policy "read settings" on public.app_settings for select to authenticated using (public.is_member());
drop policy if exists "owners add settings" on public.app_settings;
create policy "owners add settings" on public.app_settings for insert to authenticated with check (public.is_owner());
drop policy if exists "owners edit settings" on public.app_settings;
create policy "owners edit settings" on public.app_settings for update to authenticated using (public.is_owner()) with check (public.is_owner());
drop policy if exists "owners delete settings" on public.app_settings;
create policy "owners delete settings" on public.app_settings for delete to authenticated using (public.is_owner());
grant select, insert, update, delete on public.app_settings to authenticated;

-- Deal Type: any non-blank value (Owners add new ones in Settings).
alter table public.opportunities drop constraint if exists opportunities_type_check;
alter table public.opportunities add constraint opportunities_type_check check (btrim(type) <> '');
alter table public.clients drop constraint if exists clients_type_check;
alter table public.clients add constraint clients_type_check check (btrim(client_type) <> '');

-- Deliverable Whiteboard notepad (not logged in the deal's edit history, since it saves as you type).
alter table public.opportunities add column if not exists deliverables_pad text not null default '';
alter table public.opportunities add column if not exists deliverables_at timestamptz;
alter table public.opportunities add column if not exists deliverables_by uuid references public.profiles(id) on delete set null;

-- A caller's own appointments: live deals they booked, plus Appointments sheet rows with their name as CSR
-- (a sheet row for the same company and day as one of their deals is skipped).
create or replace function public.my_appointments()
returns table (src text, company text, contact text, csr_name text, appt_at timestamptz, appt_day date, qualified boolean, converted_at timestamptz)
language sql stable security definer set search_path = public as $$
  with d as (
    select coalesce(nullif(o.appt_company, ''), (select c.name from public.clients c where c.id = o.client_id), o.deal_name, '') as company,
      coalesce(o.contact_name, '') as contact, o.appt_at, coalesce(o.appt_showed, false) as qualified,
      coalesce(l.converted_at, o.created_at) as converted_at
    from public.opportunities o left join public.leads l on l.id = o.lead_id
    where public.is_member() and o.converted_by = auth.uid() and o.deleted_at is null
  )
  select 'deal'::text, d.company, d.contact, (select full_name from public.profiles where id = auth.uid()),
    d.appt_at, (d.appt_at at time zone 'America/Chicago')::date, d.qualified, d.converted_at
  from d
  union all
  select 'sheet'::text, h.company, h.contact, h.csr, null::timestamptz, h.appt_date, h.qualified,
    case when h.source = 'manual' then h.created_at end
  from public.appt_history h
  where public.is_member() and public.sheet_csr(h.csr) = auth.uid()
    and not exists (select 1 from d where lower(btrim(d.company)) = lower(btrim(h.company))
      and (d.appt_at at time zone 'America/Chicago')::date = h.appt_date)
$$;
revoke execute on function public.my_appointments() from anon;
grant execute on function public.my_appointments() to authenticated;

select 'The Ark v34 is ready' as result;
