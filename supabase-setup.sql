-- =====================================================================
-- The Arc database setup (formerly Dial Desk)  (version 19: The Arc, clients, agency leads, attachments, more than one Owner; version 11: appointments page, callers undo bookings; version 10: deals & agencies, new caller statuses, about company; version 9: lead stats, combined filters, callers reassign; version 8: appointment showed and revert deal to lead, time clock and caller timesheets, call volume report, editable notes, On Ice status, follow-up dates, multiple contacts)
-- Paste this whole file into Supabase > SQL Editor > New query > Run.
-- Safe to run again: it creates what is missing and updates the rest.
-- Your leads, calls and people are kept.
-- =====================================================================

create extension if not exists pgcrypto;
create extension if not exists pg_trgm;

-- ---------- People ----------------------------------------------------
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text not null,
  full_name text not null default '',
  role text not null default 'caller' check (role in ('owner','admin','caller')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Only invited emails can create an account (the very first account becomes the owner).
create table if not exists public.invites (
  email text primary key,
  role text not null default 'caller' check (role in ('admin','caller')),
  invited_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);

-- Version 3: salesperson role
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (role in ('owner','admin','salesperson','caller'));
alter table public.invites drop constraint if exists invites_role_check;
alter table public.invites add constraint invites_role_check check (role in ('admin','salesperson','caller'));

-- ---------- Leads ------------------------------------------------------
create table if not exists public.leads (
  id uuid primary key default gen_random_uuid(),
  first_name text not null default '',
  last_name text not null default '',
  title text not null default '',
  company text not null default '',
  phone text not null default '',
  mobile text not null default '',
  company_phone text not null default '',
  email text not null default '',
  address text not null default '',
  city text not null default '',
  state text not null default '',
  zip text not null default '',
  industry text not null default '',
  website text not null default '',
  employees text not null default '',
  revenue text not null default '',
  linkedin text not null default '',
  zoominfo_id text not null default '',
  extra jsonb not null default '{}'::jsonb,
  status text not null default 'new'
    check (status in ('new','call1','call2','call3','gatekeeper','appointment','dead','bad_info')),
  owner_id uuid references public.profiles(id) on delete set null,
  attempts int not null default 0,
  last_call_at timestamptz,
  callback_at timestamptz,
  appt_at timestamptz,
  appt_rep text not null default '',
  appt_booked_by uuid references public.profiles(id) on delete set null,
  notes text not null default '',
  notes_by uuid references public.profiles(id) on delete set null,
  notes_at timestamptz,
  source text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  phone_key text generated always as (right(regexp_replace(phone, '[^0-9]', '', 'g'), 10)) stored,
  mobile_key text generated always as (right(regexp_replace(mobile, '[^0-9]', '', 'g'), 10)) stored,
  email_key text generated always as (lower(btrim(email))) stored,
  search_text text generated always as (lower(
    company || ' ' || first_name || ' ' || last_name || ' ' || email || ' ' || title || ' ' || notes || ' ' ||
    regexp_replace(phone || ' ' || mobile || ' ' || company_phone, '[^0-9 ]', '', 'g'))) stored
);

-- Version 2 additions (added to existing databases too)
alter table public.leads add column if not exists deleted_at timestamptz;
alter table public.leads add column if not exists deleted_by uuid references public.profiles(id) on delete set null;
-- Version 3 additions: conversion to an opportunity, last edited by
alter table public.leads drop constraint if exists leads_status_check;
alter table public.leads add constraint leads_status_check
  check (status in ('new','needs_rebook','call1','call2','call3','on_ice','engaged','has_agency','already_opp','gatekeeper','appointment','converted','dead','bad_info'));
alter table public.leads add column if not exists sales_owner_id uuid references public.profiles(id) on delete set null;
alter table public.leads add column if not exists opportunity_id uuid;
alter table public.leads add column if not exists converted_at timestamptz;
alter table public.leads add column if not exists converted_by uuid references public.profiles(id) on delete set null;
alter table public.leads add column if not exists pre_convert_status text;
alter table public.leads add column if not exists updated_by uuid references public.profiles(id) on delete set null;
alter table public.leads drop column if exists status_rank;
alter table public.leads add column status_rank int generated always as (
  case status when 'new' then 1 when 'call1' then 2 when 'call2' then 3 when 'call3' then 4 when 'engaged' then 5 when 'has_agency' then 6
    when 'on_ice' then 7 when 'already_opp' then 8 when 'gatekeeper' then 9 when 'appointment' then 10 when 'converted' then 11
    when 'bad_info' then 12 when 'dead' then 13 else 14 end) stored;
create index if not exists leads_sales_owner_idx on public.leads (sales_owner_id) where sales_owner_id is not null;

create index if not exists leads_owner_status_idx on public.leads (owner_id, status);
create index if not exists leads_status_idx on public.leads (status);
create index if not exists leads_updated_idx on public.leads (updated_at desc);
create index if not exists leads_created_idx on public.leads (created_at);
create index if not exists leads_last_call_idx on public.leads (last_call_at desc nulls last);
create index if not exists leads_deleted_idx on public.leads (deleted_at) where deleted_at is not null;
create index if not exists leads_appt_idx on public.leads (appt_at) where status = 'appointment';
create index if not exists leads_phone_key_idx on public.leads (phone_key) where phone_key <> '';
create index if not exists leads_mobile_key_idx on public.leads (mobile_key) where mobile_key <> '';
create index if not exists leads_email_key_idx on public.leads (email_key) where email_key <> '';
create index if not exists leads_zoominfo_idx on public.leads (zoominfo_id) where zoominfo_id <> '';
create index if not exists leads_search_idx on public.leads using gin (search_text gin_trgm_ops);

-- ---------- Call log ---------------------------------------------------
create table if not exists public.calls (
  id bigint generated always as identity primary key,
  lead_id uuid references public.leads(id) on delete set null,
  caller_id uuid references public.profiles(id) on delete set null,
  status text not null,
  note text not null default '',
  created_at timestamptz not null default now()
);
alter table public.calls add column if not exists prev jsonb;  -- lead state before the call, for Undo
create index if not exists calls_lead_idx on public.calls (lead_id, created_at desc);
create index if not exists calls_created_idx on public.calls (created_at);
create index if not exists calls_caller_idx on public.calls (caller_id, created_at);

-- ---------- Notes (dated comments on a lead) ----------------------------
create table if not exists public.lead_notes (
  id bigint generated always as identity primary key,
  lead_id uuid not null references public.leads(id) on delete cascade,
  author_id uuid references public.profiles(id) on delete set null default auth.uid(),
  body text not null check (length(btrim(body)) > 0),
  created_at timestamptz not null default now()
);
create index if not exists lead_notes_lead_idx on public.lead_notes (lead_id, created_at desc);

-- ---------- Helpers ----------------------------------------------------
create or replace function public.touch_updated_at() returns trigger
language plpgsql as $$
begin
  new.updated_at := now();
  new.updated_by := coalesce(auth.uid(), new.updated_by);
  return new;
end $$;
drop trigger if exists leads_touch on public.leads;
create trigger leads_touch before update on public.leads
  for each row execute function public.touch_updated_at();

create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and active)
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and active and role in ('owner','admin'))
$$;

create or replace function public.is_owner() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and active and role = 'owner')
$$;

create or replace function public.is_sales() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and active and role = 'salesperson')
$$;

-- Salespeople, admins and the owner: see every lead and opportunity, see reports.
create or replace function public.can_sell() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and active and role in ('owner','admin','salesperson'))
$$;

-- Only admins may move leads to or from the trash.
create or replace function public.guard_leads() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if (new.deleted_at is distinct from old.deleted_at) and auth.uid() is not null and not public.is_admin() then
    raise exception 'Only admins can delete or restore leads.';
  end if;
  if coalesce(current_setting('dialdesk.bypass', true), '') <> 'on' and auth.uid() is not null and not public.is_admin()
     and (new.sales_owner_id is distinct from old.sales_owner_id or new.opportunity_id is distinct from old.opportunity_id
          or new.converted_at is distinct from old.converted_at
          or (new.status = 'converted') is distinct from (old.status = 'converted')) then
    raise exception 'Use the Convert lead button to convert leads.';
  end if;
  return new;
end $$;
drop trigger if exists leads_guard on public.leads;
create trigger leads_guard before update on public.leads
  for each row execute function public.guard_leads();

-- Keep the lead's "latest note" (shown on the Lead board and searchable) in step with its notes.
create or replace function public.refresh_latest_note() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  lid uuid;
  n record;
begin
  if tg_op = 'DELETE' then lid := old.lead_id; else lid := new.lead_id; end if;
  select body, author_id, created_at into n from public.lead_notes
    where lead_id = lid and deleted_at is null order by created_at desc, id desc limit 1;
  update public.leads set notes = coalesce(n.body, ''), notes_by = n.author_id, notes_at = n.created_at
    where id = lid and (notes, notes_by, notes_at) is distinct from (coalesce(n.body, ''), n.author_id, n.created_at);
  return null;
end $$;
drop trigger if exists lead_notes_latest on public.lead_notes;
create trigger lead_notes_latest after insert or update or delete on public.lead_notes
  for each row execute function public.refresh_latest_note();

-- Move notes written in version 1 into the dated notes timeline (runs once per lead).
insert into public.lead_notes (lead_id, author_id, body, created_at)
select l.id, l.notes_by, l.notes, coalesce(l.notes_at, l.updated_at)
from public.leads l
where btrim(l.notes) <> '' and not exists (select 1 from public.lead_notes n where n.lead_id = l.id);

-- New sign-ups: first account is the owner; everyone else must be invited.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  inv public.invites%rowtype;
begin
  if not exists (select 1 from public.profiles) then
    insert into public.profiles (id, email, full_name, role)
    values (new.id, lower(new.email), coalesce(new.raw_user_meta_data->>'full_name', ''), 'owner');
    return new;
  end if;
  select * into inv from public.invites where email = lower(new.email);
  if not found then
    raise exception 'NOT_INVITED: % has not been invited to Dial Desk', new.email;
  end if;
  insert into public.profiles (id, email, full_name, role)
  values (new.id, lower(new.email), coalesce(new.raw_user_meta_data->>'full_name', ''), inv.role);
  delete from public.invites where email = lower(new.email);
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------- Security rules (row level security) ------------------------
alter table public.profiles enable row level security;
alter table public.invites enable row level security;
alter table public.leads enable row level security;
alter table public.calls enable row level security;
alter table public.lead_notes enable row level security;

drop policy if exists "team reads profiles" on public.profiles;
create policy "team reads profiles" on public.profiles for select to authenticated using (public.is_member());

drop policy if exists "admins read invites" on public.invites;
create policy "admins read invites" on public.invites for select to authenticated using (public.is_admin());
drop policy if exists "admins create invites" on public.invites;
create policy "admins create invites" on public.invites for insert to authenticated
  with check (public.is_admin() and (role in ('caller','salesperson') or public.is_owner()));
drop policy if exists "admins remove invites" on public.invites;
create policy "admins remove invites" on public.invites for delete to authenticated using (public.is_admin());

-- Callers see and edit only their own leads that are not in the trash; admins see everything.
drop policy if exists "read leads" on public.leads;
create policy "read leads" on public.leads for select to authenticated
  using (public.is_admin() or (public.can_sell() and deleted_at is null)
    or (public.is_member() and owner_id = auth.uid() and deleted_at is null));
drop policy if exists "admins add leads" on public.leads;
create policy "admins add leads" on public.leads for insert to authenticated with check (public.is_admin());
drop policy if exists "update leads" on public.leads;
create policy "update leads" on public.leads for update to authenticated
  using (public.is_admin() or (public.is_member() and deleted_at is null
    and (owner_id = auth.uid() or (public.is_sales() and sales_owner_id = auth.uid()))))
  with check (public.is_admin() or (public.is_member()
    and (owner_id = auth.uid() or (public.is_sales() and sales_owner_id = auth.uid()))));
drop policy if exists "admins delete leads" on public.leads;
create policy "admins delete leads" on public.leads for delete to authenticated using (public.is_admin());

drop policy if exists "read calls" on public.calls;
create policy "read calls" on public.calls for select to authenticated
  using (public.can_sell() or (public.is_member() and (caller_id = auth.uid()
    or exists (select 1 from public.leads l where l.id = calls.lead_id and l.owner_id = auth.uid()))));
-- Calls are only written through log_call() / undo_call() below.

drop policy if exists "read notes" on public.lead_notes;
create policy "read notes" on public.lead_notes for select to authenticated
  using (public.can_sell() or (public.is_member() and exists (
    select 1 from public.leads l where l.id = lead_notes.lead_id and l.owner_id = auth.uid() and l.deleted_at is null)));
drop policy if exists "add notes" on public.lead_notes;
create policy "add notes" on public.lead_notes for insert to authenticated
  with check (public.is_admin() or (public.is_member() and author_id = auth.uid() and exists (
    select 1 from public.leads l where l.id = lead_notes.lead_id and l.deleted_at is null
      and (l.owner_id = auth.uid() or (public.is_sales() and l.sales_owner_id = auth.uid())))));
drop policy if exists "remove notes" on public.lead_notes;
create policy "remove notes" on public.lead_notes for delete to authenticated
  using (public.is_admin() or (public.is_member() and author_id = auth.uid()));

-- ---------- Actions ------------------------------------------------------
drop function if exists public.log_call(uuid, text, text, timestamptz, timestamptz, text);
create function public.log_call(
  p_lead uuid, p_status text, p_note text default '',
  p_callback timestamptz default null, p_appt_at timestamptz default null, p_appt_rep text default '')
returns bigint language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype;
  cid bigint;
  boss uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found then raise exception 'That lead no longer exists.'; end if;
  if l.deleted_at is not null then raise exception 'This lead is in the trash.'; end if;
  if l.status = 'converted' then raise exception 'This lead was converted to an opportunity.'; end if;
  if not (public.is_admin() or l.owner_id = auth.uid() or l.owner_id is null) then
    raise exception 'This lead belongs to another caller.';
  end if;
  if p_status not in ('call1','call2','call3','gatekeeper','appointment','dead','bad_info') then
    raise exception 'Unknown status.';
  end if;
  if p_status = 'appointment' and p_appt_at is null then
    raise exception 'Set the appointment date and time.';
  end if;
  -- After the 3rd call the lead goes On Ice and back to the Owner.
  if p_status = 'call3' then
    select id into boss from public.profiles where role = 'owner' and active order by created_at limit 1;
  end if;
  update public.leads set
    status = case when p_status = 'call3' then 'on_ice' else p_status end,
    attempts = attempts + 1,
    last_call_at = now(),
    callback_at = case when p_status in ('call1','call2','gatekeeper') then p_callback else null end,
    appt_at = case when p_status = 'appointment' then p_appt_at else appt_at end,
    appt_rep = case when p_status = 'appointment' then coalesce(p_appt_rep, '') else appt_rep end,
    appt_booked_by = case when p_status = 'appointment' then auth.uid() else appt_booked_by end,
    owner_id = case when p_status = 'call3' then coalesce(boss, owner_id, auth.uid()) else coalesce(owner_id, auth.uid()) end
  where id = p_lead;
  insert into public.calls (lead_id, caller_id, status, note, prev)
  values (p_lead, auth.uid(), p_status, coalesce(p_note, ''), jsonb_build_object(
    'status', l.status, 'attempts', l.attempts, 'last_call_at', l.last_call_at, 'callback_at', l.callback_at,
    'appt_at', l.appt_at, 'appt_rep', l.appt_rep, 'appt_booked_by', l.appt_booked_by, 'owner_id', l.owner_id))
  returning id into cid;
  return cid;
end $$;

-- Undo a logged call: puts the lead back exactly as it was and removes the call.
create or replace function public.undo_call(p_call bigint) returns void
language plpgsql security definer set search_path = public as $$
declare
  c public.calls%rowtype;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into c from public.calls where id = p_call;
  if not found then raise exception 'That call was already undone.'; end if;
  if c.caller_id is distinct from auth.uid() and not public.is_admin() then
    raise exception 'You can only undo your own calls.';
  end if;
  if c.prev is null or c.lead_id is null then raise exception 'This call can''t be undone.'; end if;
  if exists (select 1 from public.calls where lead_id = c.lead_id and id > c.id) then
    raise exception 'A newer call was logged on this lead, so this one can''t be undone.';
  end if;
  update public.leads set
    status = c.prev->>'status',
    attempts = coalesce((c.prev->>'attempts')::int, 0),
    last_call_at = (c.prev->>'last_call_at')::timestamptz,
    callback_at = (c.prev->>'callback_at')::timestamptz,
    appt_at = (c.prev->>'appt_at')::timestamptz,
    appt_rep = coalesce(c.prev->>'appt_rep', ''),
    appt_booked_by = (c.prev->>'appt_booked_by')::uuid,
    owner_id = (c.prev->>'owner_id')::uuid
  where id = c.lead_id;
  delete from public.calls where id = p_call;
end $$;

create or replace function public.pull_leads(p_n int default 25) returns int
language plpgsql security definer set search_path = public as $$
declare
  n int;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  with picked as (
    select id from public.leads
    where owner_id is null and status = 'new' and deleted_at is null
    order by created_at, id
    limit least(greatest(coalesce(p_n, 25), 1), 100)
    for update skip locked)
  update public.leads set owner_id = auth.uid() where id in (select id from picked);
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.unassigned_count() returns int
language sql stable security definer set search_path = public as $$
  select case when public.is_member()
    then (select count(*)::int from public.leads where owner_id is null and status = 'new' and deleted_at is null) else 0 end
$$;

-- Runs with the caller's own permissions, so callers only count their own leads.
drop function if exists public.status_counts(uuid, boolean, text);
create or replace function public.status_counts(p_owner uuid default null, p_unassigned boolean default false,
  p_search text default '', p_trash boolean default false)
returns table (status text, n bigint) language sql stable set search_path = public as $$
  select l.status, count(*) from public.leads l
  where (l.deleted_at is not null) = coalesce(p_trash, false)
    and (p_owner is null or l.owner_id = p_owner)
    and (not coalesce(p_unassigned, false) or l.owner_id is null)
    and (coalesce(p_search, '') = '' or l.search_text like '%' || p_search || '%')
  group by l.status
$$;

create or replace function public.trash_count() returns bigint
language sql stable set search_path = public as $$
  select count(*) from public.leads where deleted_at is not null
$$;

drop function if exists public.team_stats(timestamptz);
create or replace function public.team_stats(p_since timestamptz)
returns table (caller_id uuid, calls bigint, gatekeeper bigint, appointments bigint, dead bigint, bad_info bigint)
language sql stable set search_path = public as $$
  select c.caller_id, count(*),
    count(*) filter (where c.status = 'gatekeeper'),
    count(*) filter (where c.status = 'appointment'),
    count(*) filter (where c.status = 'dead'),
    count(*) filter (where c.status = 'bad_info')
  from public.calls c where c.created_at >= p_since group by c.caller_id
$$;

create or replace function public.import_leads(p_rows jsonb, p_owner uuid default null, p_source text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; ins int := 0; dup int := 0;
  pk text; mk text; ek text; zk text;
begin
  if not public.is_admin() then raise exception 'Only admins can import leads.'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    pk := right(regexp_replace(coalesce(r->>'phone', ''), '[^0-9]', '', 'g'), 10);
    mk := right(regexp_replace(coalesce(r->>'mobile', ''), '[^0-9]', '', 'g'), 10);
    ek := lower(btrim(coalesce(r->>'email', '')));
    zk := btrim(coalesce(r->>'zoominfo_id', ''));
    if exists (select 1 from public.leads l where l.deleted_at is null and (
         (length(pk) = 10 and (l.phone_key = pk or l.mobile_key = pk))
      or (length(mk) = 10 and (l.phone_key = mk or l.mobile_key = mk))
      or (ek <> '' and l.email_key = ek)
      or (zk <> '' and l.zoominfo_id = zk))) then
      dup := dup + 1;
      continue;
    end if;
    insert into public.leads (first_name, last_name, title, company, phone, mobile, company_phone, email,
      address, city, state, zip, industry, website, employees, revenue, linkedin, zoominfo_id, extra, owner_id, source)
    values (coalesce(r->>'first_name',''), coalesce(r->>'last_name',''), coalesce(r->>'title',''), coalesce(r->>'company',''),
      coalesce(r->>'phone',''), coalesce(r->>'mobile',''), coalesce(r->>'company_phone',''), coalesce(r->>'email',''),
      coalesce(r->>'address',''), coalesce(r->>'city',''), coalesce(r->>'state',''), coalesce(r->>'zip',''),
      coalesce(r->>'industry',''), coalesce(r->>'website',''), coalesce(r->>'employees',''), coalesce(r->>'revenue',''),
      coalesce(r->>'linkedin',''), zk, coalesce(r->'extra', '{}'::jsonb), p_owner, coalesce(p_source, ''));
    ins := ins + 1;
  end loop;
  return jsonb_build_object('inserted', ins, 'duplicates', dup);
end $$;

create or replace function public.set_member(p_user uuid, p_role text, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only the owner can change roles.'; end if;
  if p_user = auth.uid() then raise exception 'You can''t change your own role.'; end if;
  if p_role not in ('admin','salesperson','caller') then raise exception 'Unknown role.'; end if;
  update public.profiles set role = p_role, active = coalesce(p_active, true) where id = p_user;
end $$;

create or replace function public.set_my_name(p_name text) returns void
language plpgsql security definer set search_path = public as $$
begin
  update public.profiles set full_name = left(btrim(coalesce(p_name, '')), 80) where id = auth.uid();
end $$;

create or replace function public.storage_used() returns bigint
language sql stable security definer set search_path = public as $$
  select case when public.is_admin() then pg_database_size(current_database()) else 0 end
$$;

-- =====================================================================
-- Version 3: clients, agencies, opportunities, reports, edit history
-- =====================================================================

-- ---------- Clients (the company a deal is with) ----------
create table if not exists public.clients (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) > 0),
  name_key text generated always as (lower(btrim(name))) stored,
  phone text not null default '',
  website text not null default '',
  industry text not null default '',
  employees text not null default '',
  revenue text not null default '',
  address text not null default '',
  city text not null default '',
  state text not null default '',
  zip text not null default '',
  country text not null default '',
  description text not null default '',
  created_by uuid references public.profiles(id) on delete set null default auth.uid(),
  updated_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists clients_name_key_idx on public.clients (name_key);

-- ---------- Agencies (who some clients buy through) ----------
create table if not exists public.agencies (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(btrim(name)) > 0),
  name_key text generated always as (lower(btrim(name))) stored,
  contact_name text not null default '',
  phone text not null default '',
  email text not null default '',
  website text not null default '',
  created_by uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now()
);
create unique index if not exists agencies_name_key_idx on public.agencies (name_key);

-- ---------- Opportunities (deals) ----------
create table if not exists public.opportunities (
  id uuid primary key default gen_random_uuid(),
  deal_name text not null check (length(btrim(deal_name)) > 0),
  client_id uuid not null references public.clients(id),
  agency_id uuid references public.agencies(id) on delete set null,
  owner_id uuid references public.profiles(id) on delete set null,
  type text not null default 'first_deal' check (type in ('first_deal','returning')),
  stage text not null default 'prospecting'
    check (stage in ('prospecting','proposal','nurturing','closed_won','closed_lost')),
  probability int not null default 10 check (probability between 0 and 100),
  amount numeric(14,2),
  close_date date not null default (current_date + 30),
  lead_source text not null default '',
  next_step text not null default '',
  description text not null default '',
  products text[] not null default '{}',
  contact_name text not null default '',
  contact_title text not null default '',
  contact_email text not null default '',
  contact_phone text not null default '',
  lead_id uuid references public.leads(id) on delete set null,
  converted_by uuid references public.profiles(id) on delete set null,
  created_by uuid references public.profiles(id) on delete set null default auth.uid(),
  updated_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  closed_at timestamptz,
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null
);
create index if not exists opps_owner_idx on public.opportunities (owner_id);
create index if not exists opps_stage_idx on public.opportunities (stage);
create index if not exists opps_close_idx on public.opportunities (close_date);
create index if not exists opps_client_idx on public.opportunities (client_id);
create index if not exists opps_lead_idx on public.opportunities (lead_id);

create table if not exists public.opp_notes (
  id bigint generated always as identity primary key,
  opp_id uuid not null references public.opportunities(id) on delete cascade,
  author_id uuid references public.profiles(id) on delete set null default auth.uid(),
  body text not null check (length(btrim(body)) > 0),
  created_at timestamptz not null default now()
);
create index if not exists opp_notes_opp_idx on public.opp_notes (opp_id, created_at desc);

-- ---------- Edit history ----------
create table if not exists public.change_log (
  id bigint generated always as identity primary key,
  table_name text not null,
  row_id uuid not null,
  action text not null default 'update',
  changed_by uuid references public.profiles(id) on delete set null,
  changes jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists change_log_row_idx on public.change_log (row_id, created_at desc);

-- Records which tracked fields changed (old -> new) and who changed them.
create or replace function public.log_changes() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  o jsonb; n jsonb; ch jsonb := '{}'::jsonb; i int; k text;
begin
  if tg_op = 'INSERT' then
    insert into public.change_log (table_name, row_id, action, changed_by)
    values (tg_table_name, new.id, case when tg_table_name = 'opportunities' and new.lead_id is not null then 'converted' else 'created' end, auth.uid());
    return null;
  end if;
  o := to_jsonb(old); n := to_jsonb(new);
  for i in 0 .. tg_nargs - 1 loop
    k := tg_argv[i];
    if (o -> k) is distinct from (n -> k) then
      ch := ch || jsonb_build_object(k, jsonb_build_array(o -> k, n -> k));
    end if;
  end loop;
  if ch <> '{}'::jsonb then
    insert into public.change_log (table_name, row_id, action, changed_by, changes) values (tg_table_name, new.id, 'update', auth.uid(), ch);
  end if;
  return null;
end $$;

drop trigger if exists leads_history on public.leads;
create trigger leads_history after update on public.leads for each row execute function public.log_changes(
  'first_name','last_name','title','company','phone','mobile','company_phone','email','address','city','state','zip',
  'industry','website','employees','revenue','linkedin','status','owner_id','sales_owner_id','callback_at','appt_at','appt_rep','deleted_at');

drop trigger if exists opps_history on public.opportunities;
create trigger opps_history after insert or update on public.opportunities for each row execute function public.log_changes(
  'deal_name','client_id','agency_id','owner_id','type','stage','probability','amount','close_date','lead_source','next_step',
  'description','products','contact_name','contact_title','contact_email','contact_phone','deleted_at');

drop trigger if exists clients_history on public.clients;
create trigger clients_history after update on public.clients for each row execute function public.log_changes(
  'name','phone','website','industry','employees','revenue','address','city','state','zip','country','description');

-- ---------- Opportunity rules ----------
create or replace function public.stage_probability(p_stage text) returns int
language sql immutable as $$
  select case p_stage when 'prospecting' then 10 when 'nurturing' then 25 when 'proposal' then 75
    when 'closed_won' then 100 else 0 end
$$;

drop trigger if exists opps_touch on public.opportunities;
create trigger opps_touch before update on public.opportunities for each row execute function public.touch_updated_at();
drop trigger if exists clients_touch on public.clients;
create trigger clients_touch before update on public.clients for each row execute function public.touch_updated_at();

create or replace function public.guard_opps() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.closed_at := case when new.stage in ('closed_won','closed_lost') then now() else null end;
    return new;
  end if;
  if auth.uid() is not null and not public.is_admin() then
    if new.deleted_at is distinct from old.deleted_at then raise exception 'Only admins can delete or restore opportunities.'; end if;
    if new.owner_id is distinct from old.owner_id then raise exception 'Only admins can reassign opportunities.'; end if;
  end if;
  new.created_by := old.created_by;
  new.created_at := old.created_at;
  if new.stage in ('closed_won','closed_lost') then
    if old.stage not in ('closed_won','closed_lost') or old.closed_at is null then new.closed_at := now(); end if;
  else
    new.closed_at := null;
  end if;
  return new;
end $$;
drop trigger if exists opps_guard on public.opportunities;
create trigger opps_guard before insert or update on public.opportunities for each row execute function public.guard_opps();

-- ---------- Security rules ----------
alter table public.clients enable row level security;
alter table public.agencies enable row level security;
alter table public.opportunities enable row level security;
alter table public.opp_notes enable row level security;
alter table public.change_log enable row level security;

drop policy if exists "read clients" on public.clients;
create policy "read clients" on public.clients for select to authenticated using (public.is_member());
drop policy if exists "add clients" on public.clients;
create policy "add clients" on public.clients for insert to authenticated with check (public.can_sell());
drop policy if exists "edit clients" on public.clients;
create policy "edit clients" on public.clients for update to authenticated using (public.can_sell()) with check (public.can_sell());

drop policy if exists "read agencies" on public.agencies;
create policy "read agencies" on public.agencies for select to authenticated using (public.is_member());
drop policy if exists "add agencies" on public.agencies;
create policy "add agencies" on public.agencies for insert to authenticated with check (public.can_sell());
drop policy if exists "edit agencies" on public.agencies;
create policy "edit agencies" on public.agencies for update to authenticated using (public.can_sell()) with check (public.can_sell());

-- Everyone in sales sees every deal; a salesperson edits the deals they own or created.
drop policy if exists "read opps" on public.opportunities;
create policy "read opps" on public.opportunities for select to authenticated using (public.can_sell());
drop policy if exists "add opps" on public.opportunities;
create policy "add opps" on public.opportunities for insert to authenticated
  with check (public.is_admin() or (public.is_sales() and created_by = auth.uid()));
drop policy if exists "edit opps" on public.opportunities;
create policy "edit opps" on public.opportunities for update to authenticated
  using (public.is_admin() or (public.is_sales() and deleted_at is null and (owner_id = auth.uid() or created_by = auth.uid())))
  with check (public.is_admin() or (public.is_sales() and (owner_id = auth.uid() or created_by = auth.uid())));
drop policy if exists "remove opps" on public.opportunities;
create policy "remove opps" on public.opportunities for delete to authenticated using (public.is_admin());

drop policy if exists "read opp notes" on public.opp_notes;
create policy "read opp notes" on public.opp_notes for select to authenticated using (public.can_sell());
drop policy if exists "add opp notes" on public.opp_notes;
create policy "add opp notes" on public.opp_notes for insert to authenticated
  with check (public.is_admin() or (public.is_sales() and author_id = auth.uid() and exists (
    select 1 from public.opportunities o where o.id = opp_notes.opp_id and o.deleted_at is null
      and (o.owner_id = auth.uid() or o.created_by = auth.uid()))));
drop policy if exists "remove opp notes" on public.opp_notes;
create policy "remove opp notes" on public.opp_notes for delete to authenticated
  using (public.is_admin() or (public.is_member() and author_id = auth.uid()));

drop policy if exists "read history" on public.change_log;
create policy "read history" on public.change_log for select to authenticated
  using (public.can_sell() or (public.is_member() and table_name = 'leads' and exists (
    select 1 from public.leads l where l.id = change_log.row_id and l.owner_id = auth.uid())));

-- ---------- Actions ----------
create or replace function public.ensure_client(p_name text, p_fields jsonb default '{}'::jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare cid uuid; f jsonb := coalesce(p_fields, '{}'::jsonb);
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if coalesce(btrim(p_name), '') = '' then raise exception 'Enter a client name.'; end if;
  select id into cid from public.clients where name_key = lower(btrim(p_name));
  if cid is not null then return cid; end if;
  if not (public.can_sell() or coalesce(current_setting('dialdesk.bypass', true), '') = 'on') then
    raise exception 'Only sales can add clients.';
  end if;
  insert into public.clients (name, phone, website, industry, employees, revenue, address, city, state, zip, country, created_by)
  values (btrim(p_name), coalesce(f->>'phone',''), coalesce(f->>'website',''), coalesce(f->>'industry',''),
    coalesce(f->>'employees',''), coalesce(f->>'revenue',''), coalesce(f->>'address',''), coalesce(f->>'city',''),
    coalesce(f->>'state',''), coalesce(f->>'zip',''), coalesce(f->>'country',''), auth.uid())
  on conflict (name_key) do nothing
  returning id into cid;
  if cid is null then select id into cid from public.clients where name_key = lower(btrim(p_name)); end if;
  return cid;
end $$;

create or replace function public.ensure_agency(p_name text) returns uuid
language plpgsql security definer set search_path = public as $$
declare aid uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if coalesce(btrim(p_name), '') = '' then return null; end if;
  select id into aid from public.agencies where name_key = lower(btrim(p_name));
  if aid is not null then return aid; end if;
  insert into public.agencies (name, created_by) values (btrim(p_name), auth.uid())
  on conflict (name_key) do nothing returning id into aid;
  if aid is null then select id into aid from public.agencies where name_key = lower(btrim(p_name)); end if;
  return aid;
end $$;

-- Convert a lead into an opportunity owned by a salesperson ("Appointment Set!" for callers).
-- convert_lead() is defined in the version 8 section below.

-- Undo a conversion (right after it happens): removes the deal and puts the lead back.
create or replace function public.unconvert_lead(p_lead uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l public.leads%rowtype;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.status <> 'converted' then raise exception 'This lead isn''t converted.'; end if;
  if not (public.is_admin() or l.converted_by = auth.uid()) then raise exception 'Only the person who converted it can undo this.'; end if;
  perform set_config('dialdesk.bypass', 'on', true);
  delete from public.opportunities where id = l.opportunity_id;
  update public.leads set status = coalesce(l.pre_convert_status, 'appointment'), sales_owner_id = null, opportunity_id = null,
    converted_at = null, converted_by = null, pre_convert_status = null
  where id = p_lead;
  perform set_config('dialdesk.bypass', 'off', true);
end $$;

-- =====================================================================
-- Version 4: follow-up dates, multiple contacts per deal, notes kept when deleted
-- =====================================================================

-- Stages: Negotiation/Review removed (existing deals move to Proposal/Price Quote).
alter table public.opportunities drop constraint if exists opportunities_stage_check;
update public.opportunities set stage = 'proposal' where stage = 'negotiation';
alter table public.opportunities add constraint opportunities_stage_check
  check (stage in ('prospecting','proposal','nurturing','agreement','closed_won','closed_lost'));
alter table public.opportunities add column if not exists follow_up_date date;
alter table public.opportunities alter column close_date drop not null;
create index if not exists opps_follow_idx on public.opportunities (follow_up_date);
drop trigger if exists opps_history on public.opportunities;
create trigger opps_history after insert or update on public.opportunities for each row execute function public.log_changes(
  'deal_name','client_id','agency_id','owner_id','type','stage','probability','amount','follow_up_date','lead_source',
  'description','products','deleted_at');

-- Notes are never erased: deleting hides them but keeps them in the history, and they can be restored.
alter table public.lead_notes add column if not exists deleted_at timestamptz;
alter table public.lead_notes add column if not exists deleted_by uuid references public.profiles(id) on delete set null;
alter table public.opp_notes add column if not exists deleted_at timestamptz;
alter table public.opp_notes add column if not exists deleted_by uuid references public.profiles(id) on delete set null;
drop policy if exists "remove notes" on public.lead_notes;
drop policy if exists "remove opp notes" on public.opp_notes;

create or replace function public.set_note_deleted(p_kind text, p_id bigint, p_deleted boolean) returns void
language plpgsql security definer set search_path = public as $$
declare a uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if p_kind = 'lead' then select author_id into a from public.lead_notes where id = p_id;
  elsif p_kind = 'opp' then select author_id into a from public.opp_notes where id = p_id;
  else raise exception 'Unknown note.'; end if;
  if not found then raise exception 'That note no longer exists.'; end if;
  if not (public.is_admin() or a = auth.uid()) then raise exception 'You can only delete your own notes.'; end if;
  if p_kind = 'lead' then
    update public.lead_notes set deleted_at = case when p_deleted then now() end, deleted_by = case when p_deleted then auth.uid() end where id = p_id;
  else
    update public.opp_notes set deleted_at = case when p_deleted then now() end, deleted_by = case when p_deleted then auth.uid() end where id = p_id;
  end if;
end $$;

-- Contacts on a deal (any number).
create table if not exists public.opp_contacts (
  id uuid primary key default gen_random_uuid(),
  opp_id uuid not null references public.opportunities(id) on delete cascade,
  name text not null default '',
  title text not null default '',
  email text not null default '',
  phone text not null default '',
  created_by uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null
);
create index if not exists opp_contacts_opp_idx on public.opp_contacts (opp_id, created_at);

-- Bring each deal's original contact into the contacts list (runs once per deal).
insert into public.opp_contacts (opp_id, name, title, email, phone, created_by, created_at)
select o.id, o.contact_name, o.contact_title, o.contact_email, o.contact_phone, o.created_by, o.created_at
from public.opportunities o
where btrim(o.contact_name || o.contact_email || o.contact_phone) <> ''
  and not exists (select 1 from public.opp_contacts c where c.opp_id = o.id);

-- Contact changes show in the deal's history.
create or replace function public.log_contact() returns trigger
language plpgsql security definer set search_path = public as $$
declare act text; ch jsonb := '{}'::jsonb; k text;
begin
  if tg_op = 'INSERT' then act := 'contact_added'; ch := jsonb_build_object('name', jsonb_build_array(null, new.name));
  elsif new.deleted_at is not null and old.deleted_at is null then act := 'contact_removed'; ch := jsonb_build_object('name', jsonb_build_array(old.name, null));
  elsif new.deleted_at is null and old.deleted_at is not null then act := 'contact_restored'; ch := jsonb_build_object('name', jsonb_build_array(null, new.name));
  else
    act := 'contact_edited';
    foreach k in array array['name','title','email','phone'] loop
      if (to_jsonb(old) -> k) is distinct from (to_jsonb(new) -> k) then
        ch := ch || jsonb_build_object(k, jsonb_build_array(to_jsonb(old) -> k, to_jsonb(new) -> k));
      end if;
    end loop;
    if ch = '{}'::jsonb then return null; end if;
    ch := ch || jsonb_build_object('contact', jsonb_build_array(null, new.name));
  end if;
  insert into public.change_log (table_name, row_id, action, changed_by, changes) values ('opportunities', new.opp_id, act, auth.uid(), ch);
  return null;
end $$;
drop trigger if exists opp_contacts_history on public.opp_contacts;
create trigger opp_contacts_history after insert or update on public.opp_contacts for each row execute function public.log_contact();

alter table public.opp_contacts enable row level security;
drop policy if exists "read contacts" on public.opp_contacts;
create policy "read contacts" on public.opp_contacts for select to authenticated using (public.can_sell());
drop policy if exists "add contacts" on public.opp_contacts;
create policy "add contacts" on public.opp_contacts for insert to authenticated
  with check (public.is_admin() or (public.is_sales() and exists (select 1 from public.opportunities o
    where o.id = opp_contacts.opp_id and o.deleted_at is null and (o.owner_id = auth.uid() or o.created_by = auth.uid()))));
drop policy if exists "edit contacts" on public.opp_contacts;
create policy "edit contacts" on public.opp_contacts for update to authenticated
  using (public.is_admin() or (public.is_sales() and exists (select 1 from public.opportunities o
    where o.id = opp_contacts.opp_id and o.deleted_at is null and (o.owner_id = auth.uid() or o.created_by = auth.uid()))))
  with check (public.is_admin() or (public.is_sales() and exists (select 1 from public.opportunities o
    where o.id = opp_contacts.opp_id and (o.owner_id = auth.uid() or o.created_by = auth.uid()))));

-- =====================================================================
-- Version 5: editable notes (old wording kept in history), On Ice status
-- =====================================================================
alter table public.lead_notes add column if not exists edited_at timestamptz;
alter table public.lead_notes add column if not exists edited_by uuid references public.profiles(id) on delete set null;
alter table public.opp_notes add column if not exists edited_at timestamptz;
alter table public.opp_notes add column if not exists edited_by uuid references public.profiles(id) on delete set null;
alter table public.calls add column if not exists edited_at timestamptz;
alter table public.calls add column if not exists edited_by uuid references public.profiles(id) on delete set null;

-- Edit a note (or the note saved with a call). The author or an admin can edit; the old wording goes into the history.
create or replace function public.edit_note(p_kind text, p_id bigint, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare a uuid; old_body text; rid uuid; tbl text;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if p_kind = 'lead' then
    select author_id, body, lead_id into a, old_body, rid from public.lead_notes where id = p_id; tbl := 'leads';
  elsif p_kind = 'opp' then
    select author_id, body, opp_id into a, old_body, rid from public.opp_notes where id = p_id; tbl := 'opportunities';
  elsif p_kind = 'call' then
    select caller_id, note, lead_id into a, old_body, rid from public.calls where id = p_id; tbl := 'leads';
  else raise exception 'Unknown note.'; end if;
  if not found then raise exception 'That note no longer exists.'; end if;
  if not (public.is_admin() or a = auth.uid()) then raise exception 'You can only edit your own notes.'; end if;
  if p_kind <> 'call' and coalesce(btrim(p_body), '') = '' then raise exception 'A note can''t be empty. Use Delete instead.'; end if;
  if coalesce(old_body, '') = coalesce(p_body, '') then return; end if;
  if p_kind = 'lead' then
    update public.lead_notes set body = p_body, edited_at = now(), edited_by = auth.uid() where id = p_id;
  elsif p_kind = 'opp' then
    update public.opp_notes set body = p_body, edited_at = now(), edited_by = auth.uid() where id = p_id;
  else
    update public.calls set note = coalesce(p_body, ''), edited_at = now(), edited_by = auth.uid() where id = p_id;
  end if;
  if rid is not null then
    insert into public.change_log (table_name, row_id, action, changed_by, changes)
    values (tbl, rid, case when p_kind = 'call' then 'call_note_edited' else 'note_edited' end, auth.uid(),
      jsonb_build_object('body', jsonb_build_array(old_body, p_body), 'note_id', jsonb_build_array(null, p_id)));
  end if;
end $$;

-- =====================================================================
-- Version 6: call volume report (calls per caller per day) and hours worked
-- =====================================================================
-- Calls and appointments per caller per day (Central time). Admins see everyone; others only themselves.
create or replace function public.call_report(p_from timestamptz, p_to timestamptz)
returns table (caller_id uuid, day date, calls bigint, appts bigint)
language sql stable security definer set search_path = public as $$
  with c as (
    select k.caller_id, (k.created_at at time zone 'America/Chicago')::date as d, count(*) as n,
      count(*) filter (where k.status = 'appointment') as a
    from public.calls k
    where public.is_member() and k.created_at >= p_from and k.created_at < p_to and k.caller_id is not null
      and (public.is_admin() or k.caller_id = auth.uid())
    group by 1, 2),
  v as (
    select l.converted_by as caller_id, (l.converted_at at time zone 'America/Chicago')::date as d, count(*) as a
    from public.leads l
    where public.is_member() and l.converted_at >= p_from and l.converted_at < p_to and l.converted_by is not null
      and (public.is_admin() or l.converted_by = auth.uid())
    group by 1, 2)
  select coalesce(c.caller_id, v.caller_id), coalesce(c.d, v.d), coalesce(c.n, 0), coalesce(c.a, 0) + coalesce(v.a, 0)
  from c full join v on c.caller_id = v.caller_id and c.d = v.d
$$;

-- Hours worked per caller per month, typed in by admins on the Reports page.
create table if not exists public.caller_hours (
  caller_id uuid not null references public.profiles(id) on delete cascade,
  month date not null,
  hours numeric(7,2) not null check (hours >= 0),
  updated_by uuid references public.profiles(id) on delete set null default auth.uid(),
  updated_at timestamptz not null default now(),
  primary key (caller_id, month)
);
alter table public.caller_hours enable row level security;
drop policy if exists "admins read hours" on public.caller_hours;
create policy "admins read hours" on public.caller_hours for select to authenticated using (public.is_admin());
drop policy if exists "admins add hours" on public.caller_hours;
create policy "admins add hours" on public.caller_hours for insert to authenticated with check (public.is_admin());
drop policy if exists "admins edit hours" on public.caller_hours;
create policy "admins edit hours" on public.caller_hours for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists "admins remove hours" on public.caller_hours;
create policy "admins remove hours" on public.caller_hours for delete to authenticated using (public.is_admin());

-- =====================================================================
-- Version 7: time clock (clock in / out, breaks) and caller timesheets
-- =====================================================================
-- One row per shift. Hours worked = clock_out - clock_in - break_minutes.
create table if not exists public.time_entries (
  id bigserial primary key,
  caller_id uuid not null references public.profiles(id) on delete cascade,
  clock_in timestamptz not null,
  clock_out timestamptz,
  break_minutes int not null default 0,
  break_started_at timestamptz,
  note text not null default '',
  created_by uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  constraint time_entries_out_after_in check (clock_out is null or clock_out > clock_in),
  constraint time_entries_break_ok check (break_minutes between 0 and 1440),
  constraint time_entries_break_fits check (clock_out is null or extract(epoch from (clock_out - clock_in)) >= break_minutes * 60)
);
-- A person can only have one open shift at a time.
create unique index if not exists time_entries_one_open on public.time_entries (caller_id) where clock_out is null;
create index if not exists time_entries_caller_in on public.time_entries (caller_id, clock_in);
create index if not exists time_entries_in on public.time_entries (clock_in);
drop trigger if exists time_entries_touch on public.time_entries;
create trigger time_entries_touch before update on public.time_entries
  for each row execute function public.touch_updated_at();

-- Callers see only their own shifts; admins and the owner see and edit everyone's.
-- Callers never write to the table directly: they use clock_in(), start_break(), end_break(), set_break() and clock_out().
alter table public.time_entries enable row level security;
drop policy if exists "read time" on public.time_entries;
create policy "read time" on public.time_entries for select to authenticated
  using (public.is_member() and (caller_id = auth.uid() or public.is_admin()));
drop policy if exists "admins add time" on public.time_entries;
create policy "admins add time" on public.time_entries for insert to authenticated with check (public.is_admin());
drop policy if exists "admins edit time" on public.time_entries;
create policy "admins edit time" on public.time_entries for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists "admins remove time" on public.time_entries;
create policy "admins remove time" on public.time_entries for delete to authenticated using (public.is_admin());

create or replace function public.clock_in() returns public.time_entries
language plpgsql security definer set search_path = public as $$
declare r public.time_entries;
begin
  if not public.is_member() then raise exception 'Sign in to Dial Desk first.'; end if;
  if exists (select 1 from public.time_entries where caller_id = auth.uid() and clock_out is null) then
    raise exception 'You are already clocked in.';
  end if;
  insert into public.time_entries (caller_id, clock_in, created_by) values (auth.uid(), now(), auth.uid()) returning * into r;
  return r;
end $$;

create or replace function public.start_break() returns public.time_entries
language plpgsql security definer set search_path = public as $$
declare r public.time_entries;
begin
  select * into r from public.time_entries where caller_id = auth.uid() and clock_out is null for update;
  if not found then raise exception 'Clock in first.'; end if;
  if r.break_started_at is not null then raise exception 'You are already on a break.'; end if;
  update public.time_entries set break_started_at = now() where id = r.id returning * into r;
  return r;
end $$;

create or replace function public.end_break() returns public.time_entries
language plpgsql security definer set search_path = public as $$
declare r public.time_entries;
begin
  select * into r from public.time_entries where caller_id = auth.uid() and clock_out is null for update;
  if not found then raise exception 'You are not clocked in.'; end if;
  if r.break_started_at is null then raise exception 'You are not on a break.'; end if;
  update public.time_entries
     set break_minutes = least(1440, break_minutes + greatest(0, round(extract(epoch from (now() - break_started_at)) / 60)::int)),
         break_started_at = null
   where id = r.id returning * into r;
  return r;
end $$;

-- Type in the break length directly (0 if no break, or any odd amount). Replaces any running break timer.
create or replace function public.set_break(p_minutes int) returns public.time_entries
language plpgsql security definer set search_path = public as $$
declare r public.time_entries;
begin
  if p_minutes is null or p_minutes < 0 or p_minutes > 1440 then raise exception 'Enter break minutes from 0 to 1440.'; end if;
  update public.time_entries set break_minutes = p_minutes, break_started_at = null
   where caller_id = auth.uid() and clock_out is null returning * into r;
  if not found then raise exception 'You are not clocked in.'; end if;
  return r;
end $$;

-- Clock out. p_break = total break minutes for the shift (null = use the break timer).
create or replace function public.clock_out(p_break int default null) returns public.time_entries
language plpgsql security definer set search_path = public as $$
declare r public.time_entries; mins int;
begin
  select * into r from public.time_entries where caller_id = auth.uid() and clock_out is null for update;
  if not found then raise exception 'You are not clocked in.'; end if;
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

-- =====================================================================
-- Version 8: "Appointment showed" checkbox (pays the caller on the appointment date)
--            and sending a deal back to a lead
-- =====================================================================
alter table public.opportunities add column if not exists appt_at timestamptz;
alter table public.opportunities add column if not exists appt_showed boolean not null default false;
alter table public.opportunities add column if not exists appt_showed_at timestamptz;
alter table public.opportunities add column if not exists appt_showed_by uuid references public.profiles(id) on delete set null;
alter table public.opportunities add column if not exists reverted_at timestamptz;
alter table public.opportunities add column if not exists reverted_by uuid references public.profiles(id) on delete set null;
create index if not exists opps_showed_idx on public.opportunities (converted_by) where appt_showed;

-- Deals made before version 8: copy the appointment time over from the lead (only where nobody has set or cleared it on the deal).
update public.opportunities o set appt_at = l.appt_at
  from public.leads l
 where o.lead_id = l.id and o.appt_at is null and l.appt_at is not null
   and not exists (select 1 from public.change_log c where c.row_id = o.id and c.changes ? 'appt_at');

drop function if exists public.convert_lead(uuid, uuid, text, text, text, text, text, numeric, date, text, text, text[]);
drop function if exists public.convert_lead(uuid, uuid, text, text, text, text, text, numeric, date, timestamptz, text, text[]);
create function public.convert_lead(
  p_lead uuid, p_sales uuid, p_deal text, p_client text, p_agency text default '',
  p_type text default 'first_deal', p_stage text default 'prospecting', p_amount numeric default null,
  p_follow_up date default null, p_appt_at timestamptz default null, p_description text default '', p_products text[] default '{}')
returns uuid language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype; cid uuid; aid uuid; oid uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.deleted_at is not null then raise exception 'That lead is no longer available.'; end if;
  if l.status = 'converted' then raise exception 'This lead was already converted.'; end if;
  if not (public.can_sell() or l.owner_id = auth.uid()) then raise exception 'This lead belongs to another caller.'; end if;
  if not exists (select 1 from public.profiles where id = p_sales and active and role in ('salesperson','admin','owner')) then
    raise exception 'Choose a salesperson.';
  end if;
  if coalesce(btrim(p_deal), '') = '' then raise exception 'Enter a deal name.'; end if;
  perform set_config('dialdesk.bypass', 'on', true);
  cid := public.ensure_client(p_client, jsonb_build_object(
    'phone', coalesce(nullif(l.company_phone, ''), l.phone), 'website', l.website, 'industry', l.industry,
    'employees', l.employees, 'revenue', l.revenue, 'address', l.address, 'city', l.city, 'state', l.state, 'zip', l.zip));
  aid := public.ensure_agency(coalesce(nullif(btrim(p_agency), ''), l.agency_name));
  -- Agency details the caller collected fill in any blanks on the agency.
  if aid is not null then
    update public.agencies set contact_name = case when contact_name = '' then l.agency_contact else contact_name end,
      phone = case when phone = '' then l.agency_phone else phone end, email = case when email = '' then l.agency_email else email end
    where id = aid;
  end if;
  if l.about <> '' then update public.clients set description = l.about where id = cid and description = ''; end if;
  insert into public.opportunities (deal_name, client_id, agency_id, owner_id, type, stage, probability, amount,
    follow_up_date, lead_source, description, products, contact_name, contact_title, contact_email, contact_phone,
    lead_id, converted_by, created_by, appt_at, appt_company)
  values (btrim(p_deal), cid, aid, p_sales, coalesce(p_type, 'first_deal'), coalesce(p_stage, 'prospecting'),
    public.stage_probability(coalesce(p_stage, 'prospecting')), p_amount,
    coalesce(p_follow_up, (p_appt_at at time zone 'America/Chicago')::date),
    'Call Center', coalesce(p_description, ''), coalesce(p_products, '{}'),
    btrim(l.first_name || ' ' || l.last_name), l.title, l.email, coalesce(nullif(l.phone, ''), l.mobile),
    l.id, auth.uid(), auth.uid(), coalesce(p_appt_at, l.appt_at), btrim(p_client))
  returning id into oid;
  if btrim(l.first_name || l.last_name || l.email || l.phone || l.mobile) <> '' then
    insert into public.opp_contacts (opp_id, name, title, email, phone, created_by)
    values (oid, btrim(l.first_name || ' ' || l.last_name), l.title, l.email, coalesce(nullif(l.phone, ''), l.mobile), auth.uid());
  end if;
  update public.leads set pre_convert_status = status, status = 'converted', sales_owner_id = p_sales,
    opportunity_id = oid, converted_at = now(), converted_by = auth.uid(), callback_at = null,
    appt_at = coalesce(p_appt_at, appt_at), appt_booked_by = case when p_appt_at is not null then auth.uid() else appt_booked_by end
  where id = p_lead;
  perform set_config('dialdesk.bypass', 'off', true);
  return oid;
end $$;

-- Deal rules: only admins delete/restore or reassign; who marked "showed" and when is filled in automatically;
-- a deal sent back to a lead can't be restored (convert the lead again instead).
create or replace function public.guard_opps() returns trigger
language plpgsql security definer set search_path = public as $$
declare bypass boolean := coalesce(current_setting('dialdesk.bypass', true), '') = 'on';
begin
  if tg_op = 'INSERT' then
    new.closed_at := case when new.stage in ('closed_won','closed_lost') then now() else null end;
    new.appt_showed_at := case when new.appt_showed then now() end;
    new.appt_showed_by := case when new.appt_showed then auth.uid() end;
    new.reverted_at := null; new.reverted_by := null;
    return new;
  end if;
  if auth.uid() is not null and not public.is_admin() and not bypass then
    if new.deleted_at is distinct from old.deleted_at then raise exception 'Only admins can delete or restore opportunities.'; end if;
    if new.owner_id is distinct from old.owner_id then raise exception 'Only admins can reassign opportunities.'; end if;
  end if;
  if not bypass then
    if new.reverted_at is distinct from old.reverted_at or new.reverted_by is distinct from old.reverted_by then
      raise exception 'Use the Revert to lead button to send a deal back.';
    end if;
    if old.reverted_at is not null and new.deleted_at is null then
      raise exception 'This deal was sent back to a lead. Convert the lead again instead of restoring the deal.';
    end if;
  end if;
  if new.appt_showed is distinct from old.appt_showed then
    new.appt_showed_at := case when new.appt_showed then now() end;
    new.appt_showed_by := case when new.appt_showed then auth.uid() end;
  else
    new.appt_showed_at := old.appt_showed_at; new.appt_showed_by := old.appt_showed_by;
  end if;
  new.created_by := old.created_by;
  new.created_at := old.created_at;
  if new.stage in ('closed_won','closed_lost') then
    if old.stage not in ('closed_won','closed_lost') or old.closed_at is null then new.closed_at := now(); end if;
  else
    new.closed_at := null;
  end if;
  return new;
end $$;

drop trigger if exists opps_history on public.opportunities;
create trigger opps_history after insert or update on public.opportunities for each row execute function public.log_changes(
  'deal_name','client_id','agency_id','owner_id','type','stage','probability','amount','follow_up_date','lead_source',
  'description','products','appt_at','appt_showed','reverted_at','deleted_at');

-- Send a deal back to its lead. The deal is kept (hidden, in the history) and the lead returns to the caller
-- with the status it had before it was converted. A note on the lead says who sent it back and why.
create or replace function public.revert_opportunity(p_opp uuid, p_reason text default '') returns uuid
language plpgsql security definer set search_path = public as $$
declare o public.opportunities%rowtype; l public.leads%rowtype; why text := btrim(coalesce(p_reason, ''));
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into o from public.opportunities where id = p_opp for update;
  if not found or o.deleted_at is not null then raise exception 'That opportunity is no longer available.'; end if;
  if not (public.is_admin() or (public.is_sales() and (o.owner_id = auth.uid() or o.created_by = auth.uid()))) then
    raise exception 'Only the deal owner or an admin can send a deal back to a lead.';
  end if;
  if o.lead_id is null then raise exception 'This deal didn''t start as a lead, so there is no lead to send it back to.'; end if;
  select * into l from public.leads where id = o.lead_id for update;
  if not found then raise exception 'The original lead no longer exists.'; end if;
  if l.deleted_at is not null then raise exception 'The original lead is in the Trash. Ask an admin to restore it first.'; end if;
  perform set_config('dialdesk.bypass', 'on', true);
  update public.opportunities set deleted_at = now(), deleted_by = auth.uid(), reverted_at = now(), reverted_by = auth.uid()
   where id = o.id;
  if l.opportunity_id = o.id then
    update public.leads set status = coalesce(nullif(l.pre_convert_status, 'converted'), 'appointment'), sales_owner_id = null,
      opportunity_id = null, converted_at = null, converted_by = null, pre_convert_status = null
     where id = l.id;
  end if;
  insert into public.lead_notes (lead_id, author_id, body)
  values (l.id, auth.uid(), 'Sent back from the deal "' || o.deal_name || '"' || case when why <> '' then '. Reason: ' || why else '.' end);
  perform set_config('dialdesk.bypass', 'off', true);
  return l.id;
end $$;

-- Appointments that showed, per caller per day of the appointment (Central time). This is what the $50 bonus pays on.
-- Admins get everyone; others only themselves. Deals sent back to a lead still count if they were marked showed.
create or replace function public.appt_pay_report(p_from date, p_to date)
returns table (caller_id uuid, day date, showed bigint)
language sql stable security definer set search_path = public as $$
  select x.caller_id, x.d, count(*)
  from (select o.converted_by as caller_id, (coalesce(o.appt_at, o.appt_showed_at) at time zone 'America/Chicago')::date as d
          from public.opportunities o
         where public.is_member() and o.appt_showed and o.converted_by is not null
           and (o.deleted_at is null or o.reverted_at is not null)
           and (public.is_admin() or o.converted_by = auth.uid())) x
  where x.d between p_from and p_to
  group by 1, 2
$$;

-- =====================================================================
-- Version 9: lead stats report, combined lead filters, callers can reassign their leads
-- =====================================================================
-- Status counts for the Leads chips, now honoring the extra filters (state, industry, last contact, callback).
drop function if exists public.status_counts(uuid, boolean, text, boolean);
create or replace function public.status_counts(p_owner uuid default null, p_unassigned boolean default false,
  p_search text default '', p_trash boolean default false, p_state text default '', p_industry text default '',
  p_never boolean default false, p_last_before timestamptz default null, p_last_after timestamptz default null,
  p_callback text default '')
returns table (status text, n bigint) language sql stable set search_path = public as $$
  select l.status, count(*) from public.leads l
  where (l.deleted_at is not null) = coalesce(p_trash, false)
    and (p_owner is null or l.owner_id = p_owner)
    and (not coalesce(p_unassigned, false) or l.owner_id is null)
    and (coalesce(p_search, '') = '' or l.search_text like '%' || p_search || '%')
    and (coalesce(p_state, '') = '' or l.state ilike p_state)
    and (coalesce(p_industry, '') = '' or l.industry ilike '%' || p_industry || '%')
    and (not coalesce(p_never, false) or l.last_call_at is null)
    and (p_last_before is null or l.last_call_at < p_last_before)
    and (p_last_after is null or l.last_call_at >= p_last_after)
    and (coalesce(p_callback, '') = ''
      or (p_callback = 'due' and l.callback_at <= now())
      or (p_callback = 'upcoming' and l.callback_at > now())
      or (p_callback = 'none' and l.callback_at is null))
  group by l.status
$$;

-- Lead stats (admins): live leads per caller per status, with never-called, overdue-callback and gone-cold counts.
create or replace function public.lead_status_report()
returns table (owner_id uuid, status text, n bigint, never_called bigint, callbacks_due bigint, stale30 bigint)
language sql stable security definer set search_path = public as $$
  select l.owner_id, l.status, count(*),
    count(*) filter (where l.last_call_at is null),
    count(*) filter (where l.callback_at <= now() and l.status in ('new','call1','call2','call3','gatekeeper')),
    count(*) filter (where l.last_call_at < now() - interval '30 days' and l.status in ('new','call1','call2','call3','gatekeeper'))
  from public.leads l
  where public.is_admin() and l.deleted_at is null
  group by l.owner_id, l.status
$$;

-- Callers can hand one of their leads to someone else. It shows in the lead's history as a change of Caller, by them.
create or replace function public.reassign_lead(p_lead uuid, p_to uuid, p_note text default '') returns void
language plpgsql security definer set search_path = public as $$
declare l public.leads%rowtype; why text := btrim(coalesce(p_note, ''));
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.deleted_at is not null then raise exception 'That lead is no longer available.'; end if;
  if not (public.is_admin() or l.owner_id = auth.uid()) then raise exception 'You can only reassign your own leads.'; end if;
  if not exists (select 1 from public.profiles where id = p_to and active and role in ('caller','admin','owner')) then
    raise exception 'Choose an active caller.';
  end if;
  if l.owner_id is not distinct from p_to then raise exception 'That lead is already assigned to them.'; end if;
  update public.leads set owner_id = p_to where id = p_lead;
  if why <> '' then
    insert into public.lead_notes (lead_id, author_id, body) values (p_lead, auth.uid(), 'Reassigned: ' || why);
  end if;
end $$;

-- =====================================================================
-- Version 10: Deals & Agencies, caller statuses Engaged / Has Agency / Already Opportunity,
--             About company, Call Center deal source, Qualifying -> Proposal marks the appointment showed
-- =====================================================================
alter table public.leads add column if not exists about text not null default '';
alter table public.leads add column if not exists agency_name text not null default '';
alter table public.leads add column if not exists agency_contact text not null default '';
alter table public.leads add column if not exists agency_phone text not null default '';
alter table public.leads add column if not exists agency_email text not null default '';

drop trigger if exists leads_history on public.leads;
create trigger leads_history after update on public.leads for each row execute function public.log_changes(
  'first_name','last_name','title','company','phone','mobile','company_phone','email','address','city','state','zip',
  'industry','website','employees','revenue','linkedin','about','agency_name','agency_contact','agency_phone','agency_email',
  'status','owner_id','sales_owner_id','callback_at','appt_at','appt_rep','deleted_at');

-- Deals that came from the call center are "Call Center" (was "Cold Calling"). Done quietly, without filling the history.
alter table public.opportunities disable trigger opps_history;
update public.opportunities set lead_source = 'Call Center' where lead_source = 'Cold Calling';
alter table public.opportunities enable trigger opps_history;

-- Logging a call. New: Engaged and Has Agency (stay with the caller, can have a callback); Already Opportunity.
-- Leads marked Already Opportunity, Dead or Bad Information, and leads after the 3rd call, go back to the Owner.
create or replace function public.log_call(
  p_lead uuid, p_status text, p_note text default '',
  p_callback timestamptz default null, p_appt_at timestamptz default null, p_appt_rep text default '')
returns bigint language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype;
  cid bigint;
  boss uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found then raise exception 'That lead no longer exists.'; end if;
  if l.deleted_at is not null then raise exception 'This lead is in the trash.'; end if;
  if l.status = 'converted' then raise exception 'This lead was converted to a deal.'; end if;
  if not (public.is_admin() or l.owner_id = auth.uid() or l.owner_id is null) then
    raise exception 'This lead belongs to another caller.';
  end if;
  if p_status not in ('call1','call2','call3','engaged','has_agency','already_opp','appointment','dead','bad_info') then
    raise exception 'Unknown status.';
  end if;
  if p_status = 'appointment' and p_appt_at is null then
    raise exception 'Set the appointment date and time.';
  end if;
  if p_status in ('call3','already_opp','dead','bad_info') then
    select id into boss from public.profiles where role = 'owner' and active order by created_at limit 1;
  end if;
  update public.leads set
    status = case when p_status = 'call3' then 'on_ice' else p_status end,
    attempts = attempts + 1,
    last_call_at = now(),
    callback_at = case when p_status in ('call1','call2','engaged','has_agency') then p_callback else null end,
    appt_at = case when p_status = 'appointment' then p_appt_at else appt_at end,
    appt_rep = case when p_status = 'appointment' then coalesce(p_appt_rep, '') else appt_rep end,
    appt_booked_by = case when p_status = 'appointment' then auth.uid() else appt_booked_by end,
    owner_id = case when p_status in ('call3','already_opp','dead','bad_info') then coalesce(boss, owner_id, auth.uid()) else coalesce(owner_id, auth.uid()) end
  where id = p_lead;
  insert into public.calls (lead_id, caller_id, status, note, prev)
  values (p_lead, auth.uid(), p_status, coalesce(p_note, ''), jsonb_build_object(
    'status', l.status, 'attempts', l.attempts, 'last_call_at', l.last_call_at, 'callback_at', l.callback_at,
    'appt_at', l.appt_at, 'appt_rep', l.appt_rep, 'appt_booked_by', l.appt_booked_by, 'owner_id', l.owner_id))
  returning id into cid;
  return cid;
end $$;

drop function if exists public.team_stats(timestamptz);
create function public.team_stats(p_since timestamptz)
returns table (caller_id uuid, calls bigint, engaged bigint, has_agency bigint, already_opp bigint, appointments bigint, dead bigint, bad_info bigint)
language sql stable set search_path = public as $$
  select c.caller_id, count(*),
    count(*) filter (where c.status = 'engaged'),
    count(*) filter (where c.status = 'has_agency'),
    count(*) filter (where c.status in ('already_opp','gatekeeper')),
    count(*) filter (where c.status = 'appointment'),
    count(*) filter (where c.status = 'dead'),
    count(*) filter (where c.status = 'bad_info')
  from public.calls c where c.created_at >= p_since group by c.caller_id
$$;

create or replace function public.lead_status_report()
returns table (owner_id uuid, status text, n bigint, never_called bigint, callbacks_due bigint, stale30 bigint)
language sql stable security definer set search_path = public as $$
  select l.owner_id, l.status, count(*),
    count(*) filter (where l.last_call_at is null),
    count(*) filter (where l.callback_at <= now() and l.status in ('new','call1','call2','call3','engaged','has_agency','gatekeeper')),
    count(*) filter (where l.last_call_at < now() - interval '30 days' and l.status in ('new','call1','call2','call3','engaged','has_agency','gatekeeper'))
  from public.leads l
  where public.is_admin() and l.deleted_at is null
  group by l.owner_id, l.status
$$;

-- Imports also take an "About company" column.
create or replace function public.import_leads(p_rows jsonb, p_owner uuid default null, p_source text default '')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; ins int := 0; dup int := 0;
  pk text; mk text; ek text; zk text;
begin
  if not public.is_admin() then raise exception 'Only admins can import leads.'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    pk := right(regexp_replace(coalesce(r->>'phone', ''), '[^0-9]', '', 'g'), 10);
    mk := right(regexp_replace(coalesce(r->>'mobile', ''), '[^0-9]', '', 'g'), 10);
    ek := lower(btrim(coalesce(r->>'email', '')));
    zk := btrim(coalesce(r->>'zoominfo_id', ''));
    if exists (select 1 from public.leads l where l.deleted_at is null and (
         (length(pk) = 10 and (l.phone_key = pk or l.mobile_key = pk))
      or (length(mk) = 10 and (l.phone_key = mk or l.mobile_key = mk))
      or (ek <> '' and l.email_key = ek)
      or (zk <> '' and l.zoominfo_id = zk))) then
      dup := dup + 1;
      continue;
    end if;
    insert into public.leads (first_name, last_name, title, company, phone, mobile, company_phone, email,
      address, city, state, zip, industry, website, employees, revenue, linkedin, zoominfo_id, about, extra, owner_id, source)
    values (coalesce(r->>'first_name',''), coalesce(r->>'last_name',''), coalesce(r->>'title',''), coalesce(r->>'company',''),
      coalesce(r->>'phone',''), coalesce(r->>'mobile',''), coalesce(r->>'company_phone',''), coalesce(r->>'email',''),
      coalesce(r->>'address',''), coalesce(r->>'city',''), coalesce(r->>'state',''), coalesce(r->>'zip',''),
      coalesce(r->>'industry',''), coalesce(r->>'website',''), coalesce(r->>'employees',''), coalesce(r->>'revenue',''),
      coalesce(r->>'linkedin',''), zk, left(coalesce(r->>'about',''), 2000), coalesce(r->'extra', '{}'::jsonb), p_owner, coalesce(p_source, ''));
    ins := ins + 1;
  end loop;
  return jsonb_build_object('inserted', ins, 'duplicates', dup);
end $$;

-- Deal rules (as in version 8), plus: moving a deal from Qualifying to Proposal/Quote marks the appointment as showed.
create or replace function public.guard_opps() returns trigger
language plpgsql security definer set search_path = public as $$
declare bypass boolean := coalesce(current_setting('dialdesk.bypass', true), '') = 'on';
begin
  if tg_op = 'INSERT' then
    new.closed_at := case when new.stage in ('closed_won','closed_lost') then now() else null end;
    new.appt_showed_at := case when new.appt_showed then now() end;
    new.appt_showed_by := case when new.appt_showed then auth.uid() end;
    new.reverted_at := null; new.reverted_by := null;
    return new;
  end if;
  if auth.uid() is not null and not public.is_admin() and not bypass then
    if new.deleted_at is distinct from old.deleted_at then raise exception 'Only admins can delete or restore deals.'; end if;
    if new.owner_id is distinct from old.owner_id then raise exception 'Only admins can reassign deals.'; end if;
  end if;
  if not bypass then
    if new.reverted_at is distinct from old.reverted_at or new.reverted_by is distinct from old.reverted_by then
      raise exception 'Use the Revert to lead button to send a deal back.';
    end if;
    if old.reverted_at is not null and new.deleted_at is null then
      raise exception 'This deal was sent back to a lead. Convert the lead again instead of restoring the deal.';
    end if;
  end if;
  if old.stage = 'prospecting' and new.stage = 'proposal' and not old.appt_showed then
    new.appt_showed := true;
  end if;
  if new.appt_showed is distinct from old.appt_showed then
    new.appt_showed_at := case when new.appt_showed then now() end;
    new.appt_showed_by := case when new.appt_showed then auth.uid() end;
  else
    new.appt_showed_at := old.appt_showed_at; new.appt_showed_by := old.appt_showed_by;
  end if;
  new.created_by := old.created_by;
  new.created_at := old.created_at;
  if new.stage in ('closed_won','closed_lost') then
    if old.stage not in ('closed_won','closed_lost') or old.closed_at is null then new.closed_at := now(); end if;
  else
    new.closed_at := null;
  end if;
  return new;
end $$;

-- =====================================================================
-- Version 11: Appointments page (replaces the CSR Details sheet), callers can undo an appointment they booked,
--             About company filled from ZoomInfo columns kept on older leads
-- =====================================================================
-- The company name and admin notes shown on the Appointments page. Everything else there comes from the deal:
-- contact (contact_name), sales rep (owner_id), CSR (converted_by), date (appt_at), qualified/showed (appt_showed).
alter table public.opportunities add column if not exists appt_company text not null default '';
alter table public.opportunities add column if not exists appt_notes text not null default '';
update public.opportunities o set appt_company = c.name from public.clients c
 where c.id = o.client_id and o.appt_company = '' and o.converted_by is not null;

drop trigger if exists opps_history on public.opportunities;
create trigger opps_history after insert or update on public.opportunities for each row execute function public.log_changes(
  'deal_name','client_id','agency_id','owner_id','type','stage','probability','amount','follow_up_date','lead_source',
  'description','products','appt_at','appt_showed','appt_company','appt_notes','contact_name','converted_by','reverted_at','deleted_at');

-- Leads imported before version 10 kept ZoomInfo's company description in their extra columns: move it into About company.
update public.leads l set about = left(x.v, 2000)
from (select l2.id, (select e.value from jsonb_each_text(l2.extra) e
        where lower(regexp_replace(e.key, '[^a-zA-Z0-9]', '', 'g')) in
          ('companydescription','description','aboutcompany','about','companyoverview','overview','bio','companybio')
          and btrim(e.value) <> '' limit 1) as v
      from public.leads l2 where l2.about = '' and l2.extra <> '{}'::jsonb) x
where l.id = x.id and x.v is not null;

-- Deal rules (as in version 10), plus: only admins change who booked the appointment (the CSR), since that decides who is paid.
create or replace function public.guard_opps() returns trigger
language plpgsql security definer set search_path = public as $$
declare bypass boolean := coalesce(current_setting('dialdesk.bypass', true), '') = 'on';
begin
  if tg_op = 'INSERT' then
    new.closed_at := case when new.stage in ('closed_won','closed_lost') then now() else null end;
    new.appt_showed_at := case when new.appt_showed then now() end;
    new.appt_showed_by := case when new.appt_showed then auth.uid() end;
    new.reverted_at := null; new.reverted_by := null;
    return new;
  end if;
  if auth.uid() is not null and not public.is_admin() and not bypass then
    if new.deleted_at is distinct from old.deleted_at then raise exception 'Only admins can delete or restore deals.'; end if;
    if new.owner_id is distinct from old.owner_id then raise exception 'Only admins can reassign deals.'; end if;
    if new.converted_by is distinct from old.converted_by then raise exception 'Only admins can change the CSR who booked an appointment.'; end if;
  end if;
  if not bypass then
    if new.reverted_at is distinct from old.reverted_at or new.reverted_by is distinct from old.reverted_by then
      raise exception 'Use the Revert to lead button to send a deal back.';
    end if;
    if old.reverted_at is not null and new.deleted_at is null then
      raise exception 'This deal was sent back to a lead. Convert the lead again instead of restoring the deal.';
    end if;
  end if;
  if old.stage = 'prospecting' and new.stage = 'proposal' and not old.appt_showed then
    new.appt_showed := true;
  end if;
  if new.appt_showed is distinct from old.appt_showed then
    new.appt_showed_at := case when new.appt_showed then now() end;
    new.appt_showed_by := case when new.appt_showed then auth.uid() end;
  else
    new.appt_showed_at := old.appt_showed_at; new.appt_showed_by := old.appt_showed_by;
  end if;
  new.created_by := old.created_by;
  new.created_at := old.created_at;
  if new.stage in ('closed_won','closed_lost') then
    if old.stage not in ('closed_won','closed_lost') or old.closed_at is null then new.closed_at := now(); end if;
  else
    new.closed_at := null;
  end if;
  return new;
end $$;

-- Send a deal back to its lead. Deal owner/creator salesperson or an admin can always do it;
-- the caller who booked it can too, while the deal is still Qualifying and the appointment hasn't been marked showed.
create or replace function public.revert_opportunity(p_opp uuid, p_reason text default '') returns uuid
language plpgsql security definer set search_path = public as $$
declare o public.opportunities%rowtype; l public.leads%rowtype; why text := btrim(coalesce(p_reason, ''));
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into o from public.opportunities where id = p_opp for update;
  if not found or o.deleted_at is not null then raise exception 'That deal is no longer available.'; end if;
  if not (public.is_admin() or (public.is_sales() and (o.owner_id = auth.uid() or o.created_by = auth.uid()))) then
    if o.converted_by is distinct from auth.uid() then
      raise exception 'Only the deal owner, an admin, or the caller who booked it can send it back.';
    end if;
    if o.stage <> 'prospecting' or o.appt_showed then
      raise exception 'The salesperson has already started on this deal, so ask them or an admin to send it back.';
    end if;
  end if;
  if o.lead_id is null then raise exception 'This deal didn''t start as a lead, so there is no lead to send it back to.'; end if;
  select * into l from public.leads where id = o.lead_id for update;
  if not found then raise exception 'The original lead no longer exists.'; end if;
  if l.deleted_at is not null then raise exception 'The original lead is in the Trash. Ask an admin to restore it first.'; end if;
  perform set_config('dialdesk.bypass', 'on', true);
  update public.opportunities set deleted_at = now(), deleted_by = auth.uid(), reverted_at = now(), reverted_by = auth.uid()
   where id = o.id;
  if l.opportunity_id = o.id then
    update public.leads set status = coalesce(nullif(l.pre_convert_status, 'converted'), 'appointment'), sales_owner_id = null,
      opportunity_id = null, converted_at = null, converted_by = null, pre_convert_status = null
     where id = l.id;
  end if;
  insert into public.lead_notes (lead_id, author_id, body)
  values (l.id, auth.uid(), 'Sent back from the deal "' || o.deal_name || '"' || case when why <> '' then '. Reason: ' || why else '.' end);
  perform set_config('dialdesk.bypass', 'off', true);
  return l.id;
end $$;

-- ---------- Access for signed-in users (row level security still applies) ----------
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant usage, select on all sequences in schema public to authenticated;
grant execute on all functions in schema public to authenticated;
revoke execute on function public.log_call(uuid, text, text, timestamptz, timestamptz, text) from anon;
revoke execute on function public.undo_call(bigint) from anon;
revoke execute on function public.pull_leads(int) from anon;
revoke execute on function public.import_leads(jsonb, uuid, text) from anon;
revoke execute on function public.set_member(uuid, text, boolean) from anon;
revoke execute on function public.set_my_name(text) from anon;
revoke execute on function public.storage_used() from anon;
revoke execute on function public.convert_lead(uuid, uuid, text, text, text, text, text, numeric, date, timestamptz, text, text[]) from anon;
revoke execute on function public.unconvert_lead(uuid) from anon;
revoke execute on function public.set_note_deleted(text, bigint, boolean) from anon;
revoke execute on function public.edit_note(text, bigint, text) from anon;
revoke execute on function public.call_report(timestamptz, timestamptz) from anon;
revoke execute on function public.ensure_client(text, jsonb) from anon;
revoke execute on function public.ensure_agency(text) from anon;
revoke execute on function public.clock_in() from anon;
revoke execute on function public.start_break() from anon;
revoke execute on function public.end_break() from anon;
revoke execute on function public.set_break(int) from anon;
revoke execute on function public.clock_out(int) from anon;
revoke execute on function public.revert_opportunity(uuid, text) from anon;
revoke execute on function public.appt_pay_report(date, date) from anon;
revoke execute on function public.lead_status_report() from anon;
revoke execute on function public.reassign_lead(uuid, uuid, text) from anon;

-- Version 12: New lead button
-- Adds one lead by hand. Callers' new leads are always assigned to themselves;
-- admins (and the Owner) can assign it to anyone or leave it unassigned. Salespeople can't add leads.
create or replace function public.create_lead(p jsonb, p_owner uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  pk text; mk text; ek text; own uuid; new_id uuid; hit public.leads%rowtype;
begin
  if not (public.is_admin() or (public.is_member() and not public.can_sell())) then
    raise exception 'Only callers and admins can add leads.';
  end if;
  own := case when public.is_admin() then p_owner else auth.uid() end;
  if btrim(coalesce(p->>'company','')) = '' and btrim(coalesce(p->>'first_name','')) = ''
     and btrim(coalesce(p->>'last_name','')) = '' then
    raise exception 'Add a company or a contact name.';
  end if;
  pk := right(regexp_replace(coalesce(p->>'phone', ''), '[^0-9]', '', 'g'), 10);
  mk := right(regexp_replace(coalesce(p->>'mobile', ''), '[^0-9]', '', 'g'), 10);
  ek := lower(btrim(coalesce(p->>'email', '')));
  select * into hit from public.leads l where l.deleted_at is null and (
       (length(pk) = 10 and (l.phone_key = pk or l.mobile_key = pk))
    or (length(mk) = 10 and (l.phone_key = mk or l.mobile_key = mk))
    or (ek <> '' and l.email_key = ek)) limit 1;
  if found then
    raise exception 'This lead is already in Dial Desk (% · %). Ask an admin if you need it.',
      coalesce(nullif(hit.company,''), btrim(hit.first_name || ' ' || hit.last_name)),
      coalesce((select coalesce(nullif(full_name,''), email) from public.profiles where id = hit.owner_id), 'unassigned');
  end if;
  insert into public.leads (first_name, last_name, title, company, phone, mobile, company_phone, email,
    address, city, state, zip, industry, website, employees, revenue, linkedin, about, owner_id, source)
  values (btrim(coalesce(p->>'first_name','')), btrim(coalesce(p->>'last_name','')), btrim(coalesce(p->>'title','')),
    btrim(coalesce(p->>'company','')), btrim(coalesce(p->>'phone','')), btrim(coalesce(p->>'mobile','')),
    btrim(coalesce(p->>'company_phone','')), btrim(coalesce(p->>'email','')), btrim(coalesce(p->>'address','')),
    btrim(coalesce(p->>'city','')), btrim(coalesce(p->>'state','')), btrim(coalesce(p->>'zip','')),
    btrim(coalesce(p->>'industry','')), btrim(coalesce(p->>'website','')), btrim(coalesce(p->>'employees','')),
    btrim(coalesce(p->>'revenue','')), btrim(coalesce(p->>'linkedin','')), left(btrim(coalesce(p->>'about','')), 2000),
    own, 'Added by ' || coalesce((select coalesce(nullif(full_name,''), email) from public.profiles where id = auth.uid()), 'hand'))
  returning id into new_id;
  return new_id;
end $$;
revoke execute on function public.create_lead(jsonb, uuid) from anon;


-- Version 15: appointments from the old CSR Details sheet (Reports > Appointments)
create table if not exists public.appt_history (
  id bigserial primary key,
  company text not null default '',
  contact text not null default '',
  sales_rep text not null default '',
  csr text not null default '',
  appt_date date,
  qualified boolean not null default false,
  notes text not null default '',
  created_at timestamptz not null default now(),
  unique (company, appt_date)
);
alter table public.appt_history enable row level security;
drop policy if exists "read appt history" on public.appt_history;
create policy "read appt history" on public.appt_history for select to authenticated using (public.can_sell());
drop policy if exists "admins add appt history" on public.appt_history;
create policy "admins add appt history" on public.appt_history for insert to authenticated with check (public.is_admin());
drop policy if exists "admins edit appt history" on public.appt_history;
create policy "admins edit appt history" on public.appt_history for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists "admins delete appt history" on public.appt_history;
create policy "admins delete appt history" on public.appt_history for delete to authenticated using (public.is_admin());

-- Let signed-in users reach the table (Supabase does not do this on its own for new tables in this project).
grant select, insert, update, delete on public.appt_history to authenticated;
grant usage, select on sequence public.appt_history_id_seq to authenticated;

-- Version 17: rename team members; appointments added by hand
-- Owner can rename anyone; admins can rename callers and salespeople.
create or replace function public.set_member_name(p_user uuid, p_name text) returns void
language plpgsql security definer set search_path = public as $$
declare r text;
begin
  select role into r from public.profiles where id = p_user;
  if r is null then raise exception 'That person isn''t on the team.'; end if;
  if not (public.is_owner() or (public.is_admin() and r in ('caller','salesperson')) or p_user = auth.uid()) then
    raise exception 'Only the Owner can rename admins.';
  end if;
  if btrim(coalesce(p_name, '')) = '' then raise exception 'Type a name.'; end if;
  update public.profiles set full_name = left(btrim(p_name), 80) where id = p_user;
end $$;
revoke execute on function public.set_member_name(uuid, text) from anon;

-- Appointments added by hand live with the sheet appointments (names only, no lead or deal).
alter table public.appt_history add column if not exists source text not null default 'sheet';
alter table public.appt_history add column if not exists added_by uuid references public.profiles(id) on delete set null;
grant select, insert, update, delete on public.appt_history to authenticated;
grant usage, select on sequence public.appt_history_id_seq to authenticated;


-- =====================================================================
-- The Arc, version 19 (was Dial Desk)
--   * More than one Owner: Dan Newman becomes an Owner. The first Owner account (the main Owner) can't be changed by anyone else.
--   * Leads that callers mark 3rd Call, Already Opportunity, Dead or Bad Information still go back to the main Owner.
--   * Has Agency: the agency becomes its own lead for the same caller, noting the company it represents.
--   * Salespeople can add leads (they own them).
--   * Clients: owner, agency, client source, deal type, follow-up date, billing and content contacts.
--     Salespeople edit only the clients they own or created; everyone in sales can see them all.
--   * Agencies: agency source, billing and content contacts.
--   * Deals: billing and content contacts, new deal type "New Client, Returning Agency".
--   * File attachments on deals, clients and agencies.
-- Paste this whole file into Supabase > SQL Editor > New query and click Run. It is safe to run more than once.
-- =====================================================================

-- ---------- Owners --------------------------------------------------------
-- The main Owner is the first Owner account ever made.
create or replace function public.main_owner() returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.profiles where role = 'owner' order by created_at limit 1
$$;

create or replace function public.set_member(p_user uuid, p_role text, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only an Owner can change roles.'; end if;
  if p_user = auth.uid() then raise exception 'You can''t change your own role.'; end if;
  if p_user = public.main_owner() then raise exception 'The main Owner account can''t be changed.'; end if;
  if p_role not in ('owner','admin','salesperson','caller') then raise exception 'Unknown role.'; end if;
  update public.profiles set role = p_role, active = coalesce(p_active, true) where id = p_user;
end $$;

-- Dan Newman gets Owner access (only if exactly one Dan Newman is on the team, and never the main Owner).
update public.profiles set role = 'owner'
where lower(btrim(full_name)) like 'dan newman%' and role <> 'owner' and active
  and (select count(*) from public.profiles where lower(btrim(full_name)) like 'dan newman%') = 1;

-- ---------- Calls: callers' dead-end leads go back to the main Owner ---------
create or replace function public.log_call(
  p_lead uuid, p_status text, p_note text default '',
  p_callback timestamptz default null, p_appt_at timestamptz default null, p_appt_rep text default '')
returns bigint language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype;
  cid bigint;
  boss uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found then raise exception 'That lead no longer exists.'; end if;
  if l.deleted_at is not null then raise exception 'This lead is in the trash.'; end if;
  if l.status = 'converted' then raise exception 'This lead was converted to a deal.'; end if;
  if not (public.is_admin() or l.owner_id = auth.uid() or l.owner_id is null) then
    raise exception 'This lead belongs to another caller.';
  end if;
  if p_status not in ('call1','call2','call3','engaged','has_agency','already_opp','appointment','dead','bad_info') then
    raise exception 'Unknown status.';
  end if;
  if p_status = 'appointment' and p_appt_at is null then
    raise exception 'Set the appointment date and time.';
  end if;
  -- Callers' leads go back to the main Owner (the first Owner account). Salespeople keep their own leads.
  if p_status in ('call3','already_opp','dead','bad_info') and not public.is_sales() then
    select id into boss from public.profiles where role = 'owner' and active order by created_at limit 1;
  end if;
  update public.leads set
    status = case when p_status = 'call3' then 'on_ice' else p_status end,
    attempts = attempts + 1,
    last_call_at = now(),
    callback_at = case when p_status in ('call1','call2','engaged','has_agency') then p_callback else null end,
    appt_at = case when p_status = 'appointment' then p_appt_at else appt_at end,
    appt_rep = case when p_status = 'appointment' then coalesce(p_appt_rep, '') else appt_rep end,
    appt_booked_by = case when p_status = 'appointment' then auth.uid() else appt_booked_by end,
    owner_id = case when p_status in ('call3','already_opp','dead','bad_info') then coalesce(boss, owner_id, auth.uid()) else coalesce(owner_id, auth.uid()) end
  where id = p_lead;
  insert into public.calls (lead_id, caller_id, status, note, prev)
  values (p_lead, auth.uid(), p_status, coalesce(p_note, ''), jsonb_build_object(
    'status', l.status, 'attempts', l.attempts, 'last_call_at', l.last_call_at, 'callback_at', l.callback_at,
    'appt_at', l.appt_at, 'appt_rep', l.appt_rep, 'appt_booked_by', l.appt_booked_by, 'owner_id', l.owner_id))
  returning id into cid;
  return cid;
end $$;

-- ---------- Has Agency: the agency becomes a lead for the same caller ----------
alter table public.leads add column if not exists agency_for text not null default '';
alter table public.leads add column if not exists agency_lead_id uuid;

drop trigger if exists leads_history on public.leads;
create trigger leads_history after update on public.leads for each row execute function public.log_changes(
  'first_name','last_name','title','company','phone','mobile','company_phone','email','address','city','state','zip',
  'industry','website','employees','revenue','linkedin','about','agency_name','agency_contact','agency_phone','agency_email','agency_for',
  'status','owner_id','sales_owner_id','callback_at','appt_at','appt_rep','deleted_at');

-- Finds the agency's lead (same name, phone or email) or makes a new one for the caller who has this lead,
-- and notes on it which company the agency represents. Returns {id, created, owner, mine}.
create or replace function public.link_agency_lead(p_lead uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype; a public.leads%rowtype; made boolean := false; nm text; co text; pk text; ek text; who text; fn text;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.deleted_at is not null then raise exception 'That lead is no longer available.'; end if;
  if not (public.is_admin() or l.owner_id = auth.uid() or (public.is_sales() and l.sales_owner_id = auth.uid())) then
    raise exception 'This lead belongs to another caller.';
  end if;
  nm := btrim(l.agency_name);
  if nm = '' then return null; end if;
  co := coalesce(nullif(btrim(l.company), ''), nullif(btrim(l.first_name || ' ' || l.last_name), ''), 'a lead');
  who := coalesce((select coalesce(nullif(full_name, ''), email) from public.profiles where id = auth.uid()), 'a caller');
  if l.agency_lead_id is not null then
    select * into a from public.leads where id = l.agency_lead_id and deleted_at is null;
  end if;
  if a.id is null then
    pk := right(regexp_replace(coalesce(l.agency_phone, ''), '[^0-9]', '', 'g'), 10);
    ek := lower(btrim(coalesce(l.agency_email, '')));
    select * into a from public.leads x
     where x.deleted_at is null and x.id <> l.id
       and (lower(btrim(x.company)) = lower(nm) or (length(pk) = 10 and (x.phone_key = pk or x.mobile_key = pk)) or (ek <> '' and x.email_key = ek))
     order by (lower(btrim(x.company)) = lower(nm)) desc, x.created_at
     limit 1;
  end if;
  if a.id is null then
    fn := split_part(btrim(l.agency_contact), ' ', 1);
    insert into public.leads (company, first_name, last_name, phone, email, owner_id, source, agency_for, about)
    values (nm, fn, btrim(substr(btrim(l.agency_contact), length(fn) + 1)), btrim(l.agency_phone), btrim(l.agency_email),
      coalesce(l.owner_id, auth.uid()), 'Agency for ' || co || ' (added by ' || who || ')', co,
      'Agency that represents ' || co || '.')
    returning * into a;
    made := true;
  end if;
  if made or position(lower(co) in lower(a.agency_for)) = 0 then
    if not made then
      update public.leads set agency_for = case when agency_for = '' then co else agency_for || ', ' || co end where id = a.id;
    end if;
    insert into public.lead_notes (lead_id, author_id, body)
    values (a.id, auth.uid(), 'Agency for ' || co || '. ' || who || ' marked ' || co || ' as Has Agency'
      || case when btrim(l.agency_contact) <> '' then ' (agency contact: ' || btrim(l.agency_contact) || ')' else '' end || '.');
  end if;
  if l.agency_lead_id is distinct from a.id then
    update public.leads set agency_lead_id = a.id where id = l.id;
  end if;
  return jsonb_build_object('id', a.id, 'created', made, 'mine', a.owner_id = auth.uid(),
    'owner', coalesce((select coalesce(nullif(full_name, ''), email) from public.profiles where id = a.owner_id), 'nobody'));
end $$;

-- Undo for link_agency_lead(): unlinks, and removes the agency lead again if it was just made and nobody has worked it.
create or replace function public.unlink_agency_lead(p_lead uuid, p_agency uuid, p_created boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare l public.leads%rowtype; a public.leads%rowtype; co text;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found then return; end if;
  if not (public.is_admin() or l.owner_id = auth.uid() or (public.is_sales() and l.sales_owner_id = auth.uid())) then
    raise exception 'This lead belongs to another caller.';
  end if;
  co := coalesce(nullif(btrim(l.company), ''), nullif(btrim(l.first_name || ' ' || l.last_name), ''), 'a lead');
  update public.leads set agency_lead_id = null where id = p_lead and agency_lead_id = p_agency;
  select * into a from public.leads where id = p_agency for update;
  if not found then return; end if;
  if p_created and a.attempts = 0 and a.status = 'new' and not exists (select 1 from public.calls where lead_id = a.id) then
    delete from public.leads where id = a.id;
  else
    update public.leads set agency_for = array_to_string(array_remove(string_to_array(agency_for, ', '), co), ', ') where id = a.id;
    delete from public.lead_notes where id = (select id from public.lead_notes where lead_id = a.id and author_id = auth.uid()
      and body like 'Agency for ' || co || '.%' and created_at > now() - interval '1 day' order by created_at desc limit 1);
  end if;
end $$;

-- ---------- Salespeople can add leads (owned by them) ----------
create or replace function public.create_lead(p jsonb, p_owner uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  pk text; mk text; ek text; own uuid; new_id uuid; hit public.leads%rowtype;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  own := case when public.is_admin() then p_owner else auth.uid() end;
  if btrim(coalesce(p->>'company','')) = '' and btrim(coalesce(p->>'first_name','')) = ''
     and btrim(coalesce(p->>'last_name','')) = '' then
    raise exception 'Add a company or a contact name.';
  end if;
  pk := right(regexp_replace(coalesce(p->>'phone', ''), '[^0-9]', '', 'g'), 10);
  mk := right(regexp_replace(coalesce(p->>'mobile', ''), '[^0-9]', '', 'g'), 10);
  ek := lower(btrim(coalesce(p->>'email', '')));
  select * into hit from public.leads l where l.deleted_at is null and (
       (length(pk) = 10 and (l.phone_key = pk or l.mobile_key = pk))
    or (length(mk) = 10 and (l.phone_key = mk or l.mobile_key = mk))
    or (ek <> '' and l.email_key = ek)) limit 1;
  if found then
    raise exception 'This lead is already in The Arc (% · %). Ask an admin if you need it.',
      coalesce(nullif(hit.company,''), btrim(hit.first_name || ' ' || hit.last_name)),
      coalesce((select coalesce(nullif(full_name,''), email) from public.profiles where id = hit.owner_id), 'unassigned');
  end if;
  insert into public.leads (first_name, last_name, title, company, phone, mobile, company_phone, email,
    address, city, state, zip, industry, website, employees, revenue, linkedin, about, owner_id, source)
  values (btrim(coalesce(p->>'first_name','')), btrim(coalesce(p->>'last_name','')), btrim(coalesce(p->>'title','')),
    btrim(coalesce(p->>'company','')), btrim(coalesce(p->>'phone','')), btrim(coalesce(p->>'mobile','')),
    btrim(coalesce(p->>'company_phone','')), btrim(coalesce(p->>'email','')), btrim(coalesce(p->>'address','')),
    btrim(coalesce(p->>'city','')), btrim(coalesce(p->>'state','')), btrim(coalesce(p->>'zip','')),
    btrim(coalesce(p->>'industry','')), btrim(coalesce(p->>'website','')), btrim(coalesce(p->>'employees','')),
    btrim(coalesce(p->>'revenue','')), btrim(coalesce(p->>'linkedin','')), left(btrim(coalesce(p->>'about','')), 2000),
    own, 'Added by ' || coalesce((select coalesce(nullif(full_name,''), email) from public.profiles where id = auth.uid()), 'hand'))
  returning id into new_id;
  return new_id;
end $$;

-- ---------- Agencies: source, billing and content contacts ----------
alter table public.agencies add column if not exists source text not null default '';
alter table public.agencies add column if not exists billing_contact jsonb not null default '{}'::jsonb;
alter table public.agencies add column if not exists content_contact jsonb not null default '{}'::jsonb;

-- ---------- Deals: billing and content contacts, new deal type ----------
alter table public.opportunities add column if not exists billing_contact jsonb not null default '{}'::jsonb;
alter table public.opportunities add column if not exists content_contact jsonb not null default '{}'::jsonb;
alter table public.opportunities drop constraint if exists opportunities_type_check;
alter table public.opportunities add constraint opportunities_type_check check (type in ('first_deal','returning','new_returning_agency'));

drop trigger if exists opps_history on public.opportunities;
create trigger opps_history after insert or update on public.opportunities for each row execute function public.log_changes(
  'deal_name','client_id','agency_id','owner_id','type','stage','probability','amount','follow_up_date','lead_source',
  'description','products','appt_at','appt_showed','appt_company','appt_notes','contact_name','converted_by','reverted_at','deleted_at',
  'billing_contact','content_contact');

-- ---------- Clients: owner, agency, source, deal type, follow up, contacts ----------
alter table public.clients add column if not exists owner_id uuid references public.profiles(id) on delete set null;
alter table public.clients alter column owner_id set default auth.uid();
alter table public.clients add column if not exists agency_id uuid references public.agencies(id) on delete set null;
alter table public.clients add column if not exists client_source text not null default '';
alter table public.clients add column if not exists client_type text not null default 'first_deal';
alter table public.clients drop constraint if exists clients_type_check;
alter table public.clients add constraint clients_type_check check (client_type in ('first_deal','returning','new_returning_agency'));
alter table public.clients add column if not exists follow_up_date date;
alter table public.clients add column if not exists billing_contact jsonb not null default '{}'::jsonb;
alter table public.clients add column if not exists content_contact jsonb not null default '{}'::jsonb;
create index if not exists clients_owner_idx on public.clients (owner_id);
create index if not exists clients_agency_idx on public.clients (agency_id);

-- Fill in clients made before version 19 from their deals (quietly, without filling the history).
alter table public.clients disable trigger clients_history;
update public.clients c set owner_id = coalesce(
    (select o.owner_id from public.opportunities o where o.client_id = c.id and o.deleted_at is null and o.owner_id is not null order by o.created_at limit 1),
    c.created_by)
 where c.owner_id is null;
update public.clients c set agency_id =
    (select o.agency_id from public.opportunities o where o.client_id = c.id and o.deleted_at is null and o.agency_id is not null order by o.created_at desc limit 1)
 where c.agency_id is null;
update public.clients c set client_source = coalesce(
    (select o.lead_source from public.opportunities o where o.client_id = c.id and o.deleted_at is null and o.lead_source <> '' order by o.created_at limit 1), '')
 where c.client_source = '';
alter table public.clients enable trigger clients_history;

drop trigger if exists clients_history on public.clients;
create trigger clients_history after update on public.clients for each row execute function public.log_changes(
  'name','phone','website','industry','employees','revenue','address','city','state','zip','country','description',
  'owner_id','agency_id','client_source','client_type','follow_up_date','billing_contact','content_contact');

-- Only admins and Owners change who owns a client; who made it never changes.
create or replace function public.guard_clients() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' then
    new.created_by := old.created_by;
    new.created_at := old.created_at;
    if auth.uid() is not null and not public.is_admin() and coalesce(current_setting('dialdesk.bypass', true), '') <> 'on'
       and new.owner_id is distinct from old.owner_id then
      raise exception 'Only admins can change who owns a client.';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists clients_guard on public.clients;
create trigger clients_guard before update on public.clients for each row execute function public.guard_clients();

-- Everyone in sales sees every client; salespeople edit the clients they own or created.
drop policy if exists "edit clients" on public.clients;
create policy "edit clients" on public.clients for update to authenticated
  using (public.is_admin() or (public.is_sales() and (owner_id = auth.uid() or created_by = auth.uid())))
  with check (public.is_admin() or (public.is_sales() and (owner_id = auth.uid() or created_by = auth.uid())));

-- Find or make a client. New: owner_id, agency_id, client_source and client_type can be passed in p_fields.
create or replace function public.ensure_client(p_name text, p_fields jsonb default '{}'::jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare cid uuid; f jsonb := coalesce(p_fields, '{}'::jsonb);
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if coalesce(btrim(p_name), '') = '' then raise exception 'Enter a client name.'; end if;
  select id into cid from public.clients where name_key = lower(btrim(p_name));
  if cid is not null then return cid; end if;
  if not (public.can_sell() or coalesce(current_setting('dialdesk.bypass', true), '') = 'on') then
    raise exception 'Only sales can add clients.';
  end if;
  insert into public.clients (name, phone, website, industry, employees, revenue, address, city, state, zip, country, created_by,
    owner_id, agency_id, client_source, client_type)
  values (btrim(p_name), coalesce(f->>'phone',''), coalesce(f->>'website',''), coalesce(f->>'industry',''),
    coalesce(f->>'employees',''), coalesce(f->>'revenue',''), coalesce(f->>'address',''), coalesce(f->>'city',''),
    coalesce(f->>'state',''), coalesce(f->>'zip',''), coalesce(f->>'country',''), auth.uid(),
    coalesce(nullif(f->>'owner_id','')::uuid, auth.uid()), nullif(f->>'agency_id','')::uuid,
    coalesce(f->>'client_source',''), coalesce(nullif(f->>'client_type',''), 'first_deal'))
  on conflict (name_key) do nothing
  returning id into cid;
  if cid is null then select id into cid from public.clients where name_key = lower(btrim(p_name)); end if;
  return cid;
end $$;

-- Appointment Set!: the new client belongs to the salesperson, gets the agency, and its source is Call Center.
create or replace function public.convert_lead(
  p_lead uuid, p_sales uuid, p_deal text, p_client text, p_agency text default '',
  p_type text default 'first_deal', p_stage text default 'prospecting', p_amount numeric default null,
  p_follow_up date default null, p_appt_at timestamptz default null, p_description text default '', p_products text[] default '{}')
returns uuid language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype; cid uuid; aid uuid; oid uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.deleted_at is not null then raise exception 'That lead is no longer available.'; end if;
  if l.status = 'converted' then raise exception 'This lead was already converted.'; end if;
  if not (public.can_sell() or l.owner_id = auth.uid()) then raise exception 'This lead belongs to another caller.'; end if;
  if not exists (select 1 from public.profiles where id = p_sales and active and role in ('salesperson','admin','owner')) then
    raise exception 'Choose a salesperson.';
  end if;
  if coalesce(btrim(p_deal), '') = '' then raise exception 'Enter a deal name.'; end if;
  perform set_config('dialdesk.bypass', 'on', true);
  cid := public.ensure_client(p_client, jsonb_build_object(
    'phone', coalesce(nullif(l.company_phone, ''), l.phone), 'website', l.website, 'industry', l.industry,
    'employees', l.employees, 'revenue', l.revenue, 'address', l.address, 'city', l.city, 'state', l.state, 'zip', l.zip,
    'owner_id', p_sales, 'client_source', 'Call Center'));
  aid := public.ensure_agency(coalesce(nullif(btrim(p_agency), ''), l.agency_name));
  -- Agency details the caller collected fill in any blanks on the agency.
  if aid is not null then
    update public.agencies set contact_name = case when contact_name = '' then l.agency_contact else contact_name end,
      phone = case when phone = '' then l.agency_phone else phone end, email = case when email = '' then l.agency_email else email end
    where id = aid;
    update public.agencies set source = 'Call Center' where id = aid and source = '';
  end if;
  if l.about <> '' then update public.clients set description = l.about where id = cid and description = ''; end if;
  if aid is not null then update public.clients set agency_id = aid where id = cid and agency_id is null; end if;
  insert into public.opportunities (deal_name, client_id, agency_id, owner_id, type, stage, probability, amount,
    follow_up_date, lead_source, description, products, contact_name, contact_title, contact_email, contact_phone,
    lead_id, converted_by, created_by, appt_at, appt_company)
  values (btrim(p_deal), cid, aid, p_sales, coalesce(p_type, 'first_deal'), coalesce(p_stage, 'prospecting'),
    public.stage_probability(coalesce(p_stage, 'prospecting')), p_amount,
    coalesce(p_follow_up, (p_appt_at at time zone 'America/Chicago')::date),
    'Call Center', coalesce(p_description, ''), coalesce(p_products, '{}'),
    btrim(l.first_name || ' ' || l.last_name), l.title, l.email, coalesce(nullif(l.phone, ''), l.mobile),
    l.id, auth.uid(), auth.uid(), coalesce(p_appt_at, l.appt_at), btrim(p_client))
  returning id into oid;
  if btrim(l.first_name || l.last_name || l.email || l.phone || l.mobile) <> '' then
    insert into public.opp_contacts (opp_id, name, title, email, phone, created_by)
    values (oid, btrim(l.first_name || ' ' || l.last_name), l.title, l.email, coalesce(nullif(l.phone, ''), l.mobile), auth.uid());
  end if;
  update public.leads set pre_convert_status = status, status = 'converted', sales_owner_id = p_sales,
    opportunity_id = oid, converted_at = now(), converted_by = auth.uid(), callback_at = null,
    appt_at = coalesce(p_appt_at, appt_at), appt_booked_by = case when p_appt_at is not null then auth.uid() else appt_booked_by end
  where id = p_lead;
  perform set_config('dialdesk.bypass', 'off', true);
  return oid;
end $$;

-- ---------- File attachments on deals, clients and agencies ----------
create table if not exists public.attachments (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('opp','client','agency')),
  parent_id uuid not null,
  name text not null check (length(btrim(name)) > 0),
  path text not null unique,
  size bigint not null default 0,
  mime text not null default '',
  uploaded_by uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now()
);
create index if not exists attachments_parent_idx on public.attachments (parent_id, created_at desc);

-- Who may add files: admins and Owners anywhere; salespeople on deals and clients they own or created, and on any agency.
create or replace function public.can_attach(p_kind text, p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() or (public.can_sell() and case p_kind
    when 'agency' then true
    when 'opp' then exists (select 1 from public.opportunities o where o.id = p_id and o.deleted_at is null and (o.owner_id = auth.uid() or o.created_by = auth.uid()))
    when 'client' then exists (select 1 from public.clients c where c.id = p_id and (c.owner_id = auth.uid() or c.created_by = auth.uid()))
    else false end)
$$;

alter table public.attachments enable row level security;
drop policy if exists "read attachments" on public.attachments;
create policy "read attachments" on public.attachments for select to authenticated using (public.can_sell());
drop policy if exists "add attachments" on public.attachments;
create policy "add attachments" on public.attachments for insert to authenticated
  with check (uploaded_by = auth.uid() and public.can_attach(kind, parent_id));
drop policy if exists "remove attachments" on public.attachments;
create policy "remove attachments" on public.attachments for delete to authenticated
  using (public.is_admin() or (public.can_sell() and uploaded_by = auth.uid()));
grant select, insert, update, delete on public.attachments to authenticated;

-- The files themselves live in a private storage bucket (50 MB per file).
insert into storage.buckets (id, name, public, file_size_limit)
values ('attachments', 'attachments', false, 52428800)
on conflict (id) do update set public = false, file_size_limit = 52428800;
drop policy if exists "arc read files" on storage.objects;
create policy "arc read files" on storage.objects for select to authenticated
  using (bucket_id = 'attachments' and public.can_sell());
drop policy if exists "arc add files" on storage.objects;
create policy "arc add files" on storage.objects for insert to authenticated
  with check (bucket_id = 'attachments' and public.can_sell());
drop policy if exists "arc remove files" on storage.objects;
create policy "arc remove files" on storage.objects for delete to authenticated
  using (bucket_id = 'attachments' and (public.is_admin() or owner_id = auth.uid()::text));

-- ---------- Access ----------
revoke execute on function public.main_owner() from anon;
revoke execute on function public.set_member(uuid, text, boolean) from anon;
revoke execute on function public.link_agency_lead(uuid) from anon;
revoke execute on function public.unlink_agency_lead(uuid, uuid, boolean) from anon;
revoke execute on function public.create_lead(jsonb, uuid) from anon;
revoke execute on function public.ensure_client(text, jsonb) from anon;
revoke execute on function public.can_attach(text, uuid) from anon;
revoke execute on function public.convert_lead(uuid, uuid, text, text, text, text, text, numeric, date, timestamptz, text, text[]) from anon;
revoke execute on function public.log_call(uuid, text, text, timestamptz, timestamptz, text) from anon;

-- =====================================================================
-- The Arc, version 20: notes on clients
-- Paste this whole file into Supabase > SQL Editor > New query and click Run. It is safe to run more than once.
-- =====================================================================
create table if not exists public.client_notes (
  id bigint generated always as identity primary key,
  client_id uuid not null references public.clients(id) on delete cascade,
  author_id uuid references public.profiles(id) on delete set null default auth.uid(),
  body text not null check (length(btrim(body)) > 0),
  created_at timestamptz not null default now(),
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null,
  edited_at timestamptz,
  edited_by uuid references public.profiles(id) on delete set null
);
create index if not exists client_notes_client_idx on public.client_notes (client_id, created_at desc);

-- Everyone in sales reads client notes; admins, Owners and the client's owner (or whoever added the client) write them.
alter table public.client_notes enable row level security;
drop policy if exists "read client notes" on public.client_notes;
create policy "read client notes" on public.client_notes for select to authenticated using (public.can_sell());
drop policy if exists "add client notes" on public.client_notes;
create policy "add client notes" on public.client_notes for insert to authenticated
  with check (public.is_admin() or (public.is_sales() and author_id = auth.uid() and exists (
    select 1 from public.clients c where c.id = client_notes.client_id and (c.owner_id = auth.uid() or c.created_by = auth.uid()))));
grant select, insert, update, delete on public.client_notes to authenticated;
grant usage, select on sequence public.client_notes_id_seq to authenticated;

-- Notes on agencies (v21).
create table if not exists public.agency_notes (
  id bigint generated always as identity primary key,
  agency_id uuid not null references public.agencies(id) on delete cascade,
  author_id uuid references public.profiles(id) on delete set null default auth.uid(),
  body text not null check (length(btrim(body)) > 0),
  created_at timestamptz not null default now(),
  deleted_at timestamptz,
  deleted_by uuid references public.profiles(id) on delete set null,
  edited_at timestamptz,
  edited_by uuid references public.profiles(id) on delete set null
);
create index if not exists agency_notes_agency_idx on public.agency_notes (agency_id, created_at desc);

-- Salespeople, admins and the Owner read and add agency notes. Only the author or an admin edits or deletes one
-- (through edit_note / set_note_deleted below; there is no direct update or delete).
alter table public.agency_notes enable row level security;
drop policy if exists "read agency notes" on public.agency_notes;
create policy "read agency notes" on public.agency_notes for select to authenticated using (public.can_sell());
drop policy if exists "add agency notes" on public.agency_notes;
create policy "add agency notes" on public.agency_notes for insert to authenticated
  with check (public.can_sell() and author_id = auth.uid());
grant select, insert on public.agency_notes to authenticated;
grant usage, select on sequence public.agency_notes_id_seq to authenticated;

-- Deleting and editing notes now covers client notes too (kind 'client').
create or replace function public.set_note_deleted(p_kind text, p_id bigint, p_deleted boolean) returns void
language plpgsql security definer set search_path = public as $$
declare a uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if p_kind = 'lead' then select author_id into a from public.lead_notes where id = p_id;
  elsif p_kind = 'opp' then select author_id into a from public.opp_notes where id = p_id;
  elsif p_kind = 'client' then select author_id into a from public.client_notes where id = p_id;
  elsif p_kind = 'agency' then select author_id into a from public.agency_notes where id = p_id;
  else raise exception 'Unknown note.'; end if;
  if not found then raise exception 'That note no longer exists.'; end if;
  if not (public.is_admin() or a = auth.uid()) then raise exception 'You can only delete your own notes.'; end if;
  if p_kind = 'lead' then
    update public.lead_notes set deleted_at = case when p_deleted then now() end, deleted_by = case when p_deleted then auth.uid() end where id = p_id;
  elsif p_kind = 'client' then
    update public.client_notes set deleted_at = case when p_deleted then now() end, deleted_by = case when p_deleted then auth.uid() end where id = p_id;
  elsif p_kind = 'agency' then
    update public.agency_notes set deleted_at = case when p_deleted then now() end, deleted_by = case when p_deleted then auth.uid() end where id = p_id;
  else
    update public.opp_notes set deleted_at = case when p_deleted then now() end, deleted_by = case when p_deleted then auth.uid() end where id = p_id;
  end if;
end $$;

create or replace function public.edit_note(p_kind text, p_id bigint, p_body text) returns void
language plpgsql security definer set search_path = public as $$
declare a uuid; old_body text; rid uuid; tbl text;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if p_kind = 'lead' then
    select author_id, body, lead_id into a, old_body, rid from public.lead_notes where id = p_id; tbl := 'leads';
  elsif p_kind = 'opp' then
    select author_id, body, opp_id into a, old_body, rid from public.opp_notes where id = p_id; tbl := 'opportunities';
  elsif p_kind = 'client' then
    select author_id, body, client_id into a, old_body, rid from public.client_notes where id = p_id; tbl := 'clients';
  elsif p_kind = 'agency' then
    select author_id, body, agency_id into a, old_body, rid from public.agency_notes where id = p_id; tbl := 'agencies';
  elsif p_kind = 'call' then
    select caller_id, note, lead_id into a, old_body, rid from public.calls where id = p_id; tbl := 'leads';
  else raise exception 'Unknown note.'; end if;
  if not found then raise exception 'That note no longer exists.'; end if;
  if not (public.is_admin() or a = auth.uid()) then raise exception 'You can only edit your own notes.'; end if;
  if p_kind <> 'call' and coalesce(btrim(p_body), '') = '' then raise exception 'A note can''t be empty. Use Delete instead.'; end if;
  if coalesce(old_body, '') = coalesce(p_body, '') then return; end if;
  if p_kind = 'lead' then
    update public.lead_notes set body = p_body, edited_at = now(), edited_by = auth.uid() where id = p_id;
  elsif p_kind = 'opp' then
    update public.opp_notes set body = p_body, edited_at = now(), edited_by = auth.uid() where id = p_id;
  elsif p_kind = 'client' then
    update public.client_notes set body = p_body, edited_at = now(), edited_by = auth.uid() where id = p_id;
  elsif p_kind = 'agency' then
    update public.agency_notes set body = p_body, edited_at = now(), edited_by = auth.uid() where id = p_id;
  else
    update public.calls set note = coalesce(p_body, ''), edited_at = now(), edited_by = auth.uid() where id = p_id;
  end if;
  if rid is not null then
    insert into public.change_log (table_name, row_id, action, changed_by, changes)
    values (tbl, rid, case when p_kind = 'call' then 'call_note_edited' else 'note_edited' end, auth.uid(),
      jsonb_build_object('body', jsonb_build_array(old_body, p_body), 'note_id', jsonb_build_array(null, p_id)));
  end if;
end $$;

revoke execute on function public.set_note_deleted(text, bigint, boolean) from anon;
revoke execute on function public.edit_note(text, bigint, text) from anon;

select 'The Arc database is up to date' as result;

-- =====================================================================
-- Version 22: Finances (Finance role + access switch, invoices, commissions, allocations, finance files)
-- =====================================================================

-- ---------- Role and permission ----------
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check check (role in ('owner','admin','salesperson','caller','finance'));
alter table public.invites drop constraint if exists invites_role_check;
alter table public.invites add constraint invites_role_check check (role in ('admin','salesperson','caller','finance'));
alter table public.profiles add column if not exists finance boolean not null default false;

-- Finance access: Owners, the Finance role, and anyone the Owner switched Finance on for.
create or replace function public.can_finance() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and active and (role in ('owner','finance') or finance))
$$;
revoke execute on function public.can_finance() from anon;

-- (Inviting: the existing "admins create invites" policy already lets only an Owner invite anyone
--  other than callers and salespeople, so only an Owner can invite a Finance person.)

create or replace function public.set_member(p_user uuid, p_role text, p_active boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only an Owner can change roles.'; end if;
  if p_user = auth.uid() then raise exception 'You can''t change your own role.'; end if;
  if p_user = public.main_owner() then raise exception 'The main Owner account can''t be changed.'; end if;
  if p_role not in ('owner','admin','salesperson','caller','finance') then raise exception 'Unknown role.'; end if;
  update public.profiles set role = p_role, active = coalesce(p_active, true) where id = p_user;
end $$;

-- The Owner turns Finance access on or off for one person.
create or replace function public.set_finance(p_user uuid, p_on boolean) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_owner() then raise exception 'Only an Owner can change Finance access.'; end if;
  update public.profiles set finance = coalesce(p_on, false) where id = p_user;
end $$;
revoke execute on function public.set_finance(uuid, boolean) from anon;

-- People can't give themselves Finance access by editing their own profile row.
create or replace function public.guard_profile_finance() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.finance is distinct from old.finance and auth.uid() is not null and not public.is_owner() then
    raise exception 'Only an Owner can change Finance access.';
  end if;
  return new;
end $$;
drop trigger if exists profiles_finance_guard on public.profiles;
create trigger profiles_finance_guard before update on public.profiles for each row execute function public.guard_profile_finance();

-- Finance people read Closed Won deals (and any deal that already has finance records).
drop policy if exists "finance reads deals" on public.opportunities;
create policy "finance reads deals" on public.opportunities for select to authenticated using (public.can_finance());

-- ---------- Invoices (a deal can have several: payment plans) ----------
create table if not exists public.deal_invoices (
  id uuid primary key default gen_random_uuid(),
  opp_id uuid not null references public.opportunities(id) on delete cascade,
  invoice_no text not null default '',
  amount numeric(14,2),
  due_date date,
  ar_submitted_on date,
  sent_on date,
  paid_on date,
  collected numeric(14,2),
  notes text not null default '',
  created_by uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now()
);
-- v33: part payments. collected = amount received so far; null = the full amount once paid_on is set.
alter table public.deal_invoices add column if not exists collected numeric(14,2);
alter table public.deal_invoices drop constraint if exists deal_invoices_collected_ok;
alter table public.deal_invoices add constraint deal_invoices_collected_ok check (collected is null or collected >= 0);
create index if not exists deal_invoices_opp_idx on public.deal_invoices (opp_id, due_date);

-- ---------- Commissions (any number of salespeople, each with their own rate) ----------
create table if not exists public.deal_commissions (
  id uuid primary key default gen_random_uuid(),
  opp_id uuid not null references public.opportunities(id) on delete cascade,
  person_id uuid references public.profiles(id) on delete set null,
  person_name text not null default '',
  rate numeric(6,3),                 -- percent: 2, 3, 4, 7.5 or a custom percent
  manual_amount numeric(14,2),       -- Custom/Manual: a typed dollar amount instead of a percent
  paid_on date,                      -- when the commission was paid out
  notes text not null default '',
  created_by uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  check (rate is not null or manual_amount is not null),
  check (rate is null or (rate >= 0 and rate <= 100))
);
create index if not exists deal_commissions_opp_idx on public.deal_commissions (opp_id);

-- ---------- Allocations (on the deal, not the invoice) ----------
create table if not exists public.deal_allocations (
  id uuid primary key default gen_random_uuid(),
  opp_id uuid not null references public.opportunities(id) on delete cascade,
  allocation text not null check (length(btrim(allocation)) > 0),
  secondary text not null default 'None',
  amount numeric(14,2),
  notes text not null default '',
  created_by uuid references public.profiles(id) on delete set null default auth.uid(),
  created_at timestamptz not null default now(),
  updated_by uuid references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now()
);
create index if not exists deal_allocations_opp_idx on public.deal_allocations (opp_id);

-- updated_at / updated_by on every edit
create or replace function public.touch_fin() returns trigger
language plpgsql set search_path = public as $$
begin new.updated_at := now(); new.updated_by := auth.uid(); return new; end $$;
drop trigger if exists deal_invoices_touch on public.deal_invoices;
create trigger deal_invoices_touch before update on public.deal_invoices for each row execute function public.touch_fin();
drop trigger if exists deal_commissions_touch on public.deal_commissions;
create trigger deal_commissions_touch before update on public.deal_commissions for each row execute function public.touch_fin();
drop trigger if exists deal_allocations_touch on public.deal_allocations;
create trigger deal_allocations_touch before update on public.deal_allocations for each row execute function public.touch_fin();

-- Only Finance people read or change any of it.
alter table public.deal_invoices enable row level security;
alter table public.deal_commissions enable row level security;
alter table public.deal_allocations enable row level security;
drop policy if exists "finance invoices" on public.deal_invoices;
create policy "finance invoices" on public.deal_invoices for all to authenticated using (public.can_finance()) with check (public.can_finance());
drop policy if exists "finance commissions" on public.deal_commissions;
create policy "finance commissions" on public.deal_commissions for all to authenticated using (public.can_finance()) with check (public.can_finance());
drop policy if exists "finance allocations" on public.deal_allocations;
create policy "finance allocations" on public.deal_allocations for all to authenticated using (public.can_finance()) with check (public.can_finance());
grant select, insert, update, delete on public.deal_invoices, public.deal_commissions, public.deal_allocations to authenticated;

-- ---------- Finance files (attachments kind 'fin', stored under fin/<deal id>/) ----------
alter table public.attachments drop constraint if exists attachments_kind_check;
alter table public.attachments add constraint attachments_kind_check check (kind in ('opp','client','agency','fin'));

create or replace function public.can_attach(p_kind text, p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select case when p_kind = 'fin' then public.can_finance()
    else public.is_admin() or (public.can_sell() and case p_kind
      when 'agency' then true
      when 'opp' then exists (select 1 from public.opportunities o where o.id = p_id and o.deleted_at is null and (o.owner_id = auth.uid() or o.created_by = auth.uid()))
      when 'client' then exists (select 1 from public.clients c where c.id = p_id and (c.owner_id = auth.uid() or c.created_by = auth.uid()))
      else false end) end
$$;

drop policy if exists "read attachments" on public.attachments;
create policy "read attachments" on public.attachments for select to authenticated
  using (case when kind = 'fin' then public.can_finance() else public.can_sell() end);
drop policy if exists "remove attachments" on public.attachments;
create policy "remove attachments" on public.attachments for delete to authenticated
  using (case when kind = 'fin' then public.can_finance()
    else public.is_admin() or (public.can_sell() and uploaded_by = auth.uid()) end);

drop policy if exists "arc read files" on storage.objects;
create policy "arc read files" on storage.objects for select to authenticated
  using (bucket_id = 'attachments' and case when name like 'fin/%' then public.can_finance() else public.can_sell() end);
drop policy if exists "arc add files" on storage.objects;
create policy "arc add files" on storage.objects for insert to authenticated
  with check (bucket_id = 'attachments' and case when name like 'fin/%' then public.can_finance() else public.can_sell() end);
drop policy if exists "arc remove files" on storage.objects;
create policy "arc remove files" on storage.objects for delete to authenticated
  using (bucket_id = 'attachments' and case when name like 'fin/%' then public.can_finance()
    else (public.is_admin() or owner_id = auth.uid()::text) end);

select 'The Ark database is up to date (v22 Finances)' as result;

-- =====================================================================
-- The Ark version 23: add people without an email, invite them later
--   * Owners and admins can add a person by name only. They show up everywhere right away
--     (assign leads, timesheets, reports) but can't sign in yet (profiles.email is blank).
--   * Later, "Invite" gives that person an email. When they create their account with it,
--     the account takes over everything already recorded under their name.
--   * Same rules as inviting: admins add/invite callers and salespeople; only an Owner adds
--     or invites admins and Finance people.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

-- A person added without an email has no login yet, so their profile isn't tied to a login.
do $$
declare c text;
begin
  for c in select conname from pg_constraint
    where conrelid = 'public.profiles'::regclass and contype = 'f' and confrelid = 'auth.users'::regclass
  loop
    execute format('alter table public.profiles drop constraint %I', c);
  end loop;
end $$;
alter table public.profiles alter column email drop not null;

-- An invite can be for a person who is already on the team without a login.
alter table public.invites add column if not exists profile_id uuid references public.profiles(id) on delete cascade;
create unique index if not exists invites_profile_one on public.invites (profile_id) where profile_id is not null;
-- Invites for someone already on the team go through invite_member(), which checks their role.
drop policy if exists "admins create invites" on public.invites;
create policy "admins create invites" on public.invites for insert to authenticated
  with check (public.is_admin() and profile_id is null and (role in ('caller','salesperson') or public.is_owner()));

-- Who may add or invite someone with this role.
create or replace function public.can_add_role(p_role text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() and (p_role in ('caller','salesperson') or (public.is_owner() and p_role in ('admin','finance')))
$$;
revoke execute on function public.can_add_role(text) from anon;

-- Invite a person who has no login yet (or change the email on their invite).
create or replace function public.invite_member(p_user uuid, p_email text) returns void
language plpgsql security definer set search_path = public as $$
declare p public.profiles%rowtype; e text := lower(btrim(coalesce(p_email, '')));
begin
  select * into p from public.profiles where id = p_user;
  if not found then raise exception 'That person isn''t on the team.'; end if;
  if p.email is not null then raise exception '% already has an account.', p.full_name; end if;
  if not public.can_add_role(p.role) then raise exception 'Only an Owner can invite admins, Owners and Finance people.'; end if;
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Type a valid email address.'; end if;
  if exists (select 1 from public.profiles where lower(email) = e) then
    raise exception '% already belongs to someone on the team.', e;
  end if;
  if exists (select 1 from public.invites where email = e and profile_id is distinct from p_user) then
    raise exception '% has already been invited.', e;
  end if;
  delete from public.invites where profile_id = p_user;
  insert into public.invites (email, role, invited_by, profile_id) values (e, p.role, auth.uid(), p_user);
end $$;
revoke execute on function public.invite_member(uuid, text) from anon;

-- Add a person by name. With an email they are invited at the same time; without one, invite them later.
create or replace function public.add_member(p_name text, p_role text, p_email text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare nid uuid := gen_random_uuid();
begin
  if not public.can_add_role(p_role) then
    if public.is_admin() then raise exception 'Only an Owner can add admins and Finance people.'; end if;
    raise exception 'Only admins and Owners can add people.';
  end if;
  if btrim(coalesce(p_name, '')) = '' then raise exception 'Type a name.'; end if;
  insert into public.profiles (id, email, full_name, role) values (nid, null, left(btrim(p_name), 80), p_role);
  if btrim(coalesce(p_email, '')) <> '' then perform public.invite_member(nid, p_email); end if;
  return nid;
end $$;
revoke execute on function public.add_member(text, text, text) from anon;

-- Move everything recorded under a no-login person onto their new account, then remove the stand-in.
-- Only called by handle_new_user (no one can run it from the page).
create or replace function public.merge_member(p_old uuid, p_new uuid, p_email text) returns void
language plpgsql security definer set search_path = public as $$
declare r record; has boolean; done text[] := '{}'; t text;
begin
  insert into public.profiles
  select (jsonb_populate_record(null::public.profiles,
    to_jsonb(o) || jsonb_build_object('id', p_new, 'email', lower(p_email)))).*
  from public.profiles o where o.id = p_old;

  -- Every column that points at a person. Triggers are paused on those tables so this
  -- doesn't show up as edits in history or bump "last updated".
  for r in
    select c.conrelid::regclass::text as tbl, a.attname as col
    from pg_constraint c join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
    where c.contype = 'f' and c.confrelid = 'public.profiles'::regclass and array_length(c.conkey, 1) = 1
  loop
    execute format('select exists (select 1 from %s where %I = $1)', r.tbl, r.col) into has using p_old;
    if has then
      if not r.tbl = any(done) then
        execute format('alter table %s disable trigger user', r.tbl);
        done := done || r.tbl;
      end if;
      execute format('update %s set %I = $1 where %I = $2', r.tbl, r.col, r.col) using p_new, p_old;
    end if;
  end loop;

  -- Person ids saved inside edit history and call Undo data.
  if not 'change_log' = any(done) and not 'public.change_log' = any(done) then
    alter table public.change_log disable trigger user; done := done || 'change_log'::text;
  end if;
  update public.change_log set changes = replace(changes::text, p_old::text, p_new::text)::jsonb
    where changes::text like '%' || p_old::text || '%';
  if not 'calls' = any(done) and not 'public.calls' = any(done) then
    alter table public.calls disable trigger user; done := done || 'calls'::text;
  end if;
  update public.calls set prev = replace(prev::text, p_old::text, p_new::text)::jsonb
    where prev is not null and prev::text like '%' || p_old::text || '%';

  foreach t in array done loop
    execute format('alter table %s enable trigger user', t);
  end loop;

  delete from public.profiles where id = p_old;
end $$;
revoke execute on function public.merge_member(uuid, uuid, text) from public, anon, authenticated;

-- New sign-ups: first account is the owner; everyone else must be invited.
-- An invite for someone already on the team (added without an email) becomes that person.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  inv public.invites%rowtype;
begin
  if not exists (select 1 from public.profiles) then
    insert into public.profiles (id, email, full_name, role)
    values (new.id, lower(new.email), coalesce(new.raw_user_meta_data->>'full_name', ''), 'owner');
    return new;
  end if;
  select * into inv from public.invites where email = lower(new.email);
  if not found then
    raise exception 'NOT_INVITED: % has not been invited to The Ark', new.email;
  end if;
  delete from public.invites where email = lower(new.email);
  if inv.profile_id is not null and exists (select 1 from public.profiles where id = inv.profile_id and email is null) then
    perform public.merge_member(inv.profile_id, new.id, new.email);
  else
    insert into public.profiles (id, email, full_name, role)
    values (new.id, lower(new.email), coalesce(new.raw_user_meta_data->>'full_name', ''), inv.role);
  end if;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

select 'The Ark version 23 is ready (add people without an email)' as result;

-- =====================================================================
-- The Ark version 24: agencies, Needs Rebooked, Agreement Submitted, deleting
--   * New lead status "Needs Rebooked": a salesperson ticks it on a deal and the deal goes back
--     to the caller who owns the lead, marked Needs Rebooked.
--   * Leads have a "Has Agency" box (leads.is_agency = this lead IS an agency). Leads made by
--     marking another lead Has Agency get it ticked, and the agency is added to the Agencies tab
--     with the client it represents (agencies.agency_for).
--   * Setting an appointment on / converting an agency lead makes one deal per client it represents,
--     all through that agency. Sending those deals back puts the leads back with their caller.
--   * New deal stage "Agreement Submitted". Only Owners and admins can mark a deal Closed Won
--     (or move it out of Closed Won).
--   * Admins and Owners can delete clients (their deals go to the Trash too) and agencies.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

-- ---------- Lead status: Needs Rebooked ----------
alter table public.leads drop constraint if exists leads_status_check;
alter table public.leads add constraint leads_status_check
  check (status in ('new','needs_rebook','call1','call2','call3','on_ice','engaged','has_agency','already_opp','gatekeeper','appointment','converted','dead','bad_info'));
alter table public.leads drop column if exists status_rank;
alter table public.leads add column status_rank int generated always as (
  case status when 'needs_rebook' then 0 when 'new' then 1 when 'call1' then 2 when 'call2' then 3 when 'call3' then 4 when 'engaged' then 5 when 'has_agency' then 6
    when 'on_ice' then 7 when 'already_opp' then 8 when 'gatekeeper' then 9 when 'appointment' then 10 when 'converted' then 11
    when 'bad_info' then 12 when 'dead' then 13 else 14 end) stored;

-- ---------- Leads that are agencies ----------
alter table public.leads add column if not exists is_agency boolean not null default false;
update public.leads set is_agency = true where not is_agency and agency_for <> '';
drop trigger if exists leads_history on public.leads;
create trigger leads_history after update on public.leads for each row execute function public.log_changes(
  'first_name','last_name','title','company','phone','mobile','company_phone','email','address','city','state','zip',
  'industry','website','employees','revenue','linkedin','about','agency_name','agency_contact','agency_phone','agency_email','agency_for',
  'is_agency','status','owner_id','sales_owner_id','callback_at','appt_at','appt_rep','deleted_at');

-- Who an agency represents (company names, comma separated).
alter table public.agencies add column if not exists agency_for text not null default '';

-- Adds a company to an agency's "Client" list (once).
create or replace function public.add_agency_client(p_agency uuid, p_client text) returns void
language plpgsql security definer set search_path = public as $$
declare co text := btrim(coalesce(p_client, ''));
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if p_agency is null or co = '' then return; end if;
  update public.agencies set agency_for = case when agency_for = '' then co else agency_for || ', ' || co end
   where id = p_agency and not (lower(co) = any (string_to_array(lower(agency_for), ', ')));
  -- A client already in the Clients list with no agency gets this one.
  update public.clients set agency_id = p_agency where name_key = lower(co) and agency_id is null and deleted_at is null;
end $$;
revoke execute on function public.add_agency_client(uuid, text) from anon;

-- ---------- Clients can be deleted (soft: hidden, with their deals in the Trash) ----------
alter table public.clients add column if not exists deleted_at timestamptz;
alter table public.clients add column if not exists deleted_by uuid references public.profiles(id) on delete set null;

create or replace function public.delete_client(p_client uuid) returns int
language plpgsql security definer set search_path = public as $$
declare n int;
begin
  if not public.is_admin() then raise exception 'Only admins and Owners can delete clients.'; end if;
  update public.opportunities set deleted_at = now(), deleted_by = auth.uid()
   where client_id = p_client and deleted_at is null;
  get diagnostics n = row_count;
  update public.clients set deleted_at = now(), deleted_by = auth.uid() where id = p_client;
  return n;
end $$;
revoke execute on function public.delete_client(uuid) from anon;

-- Agencies are removed for good: their clients and deals become Direct; notes and file records go too.
create or replace function public.delete_agency(p_agency uuid) returns setof text
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Only admins and Owners can delete agencies.'; end if;
  return query delete from public.attachments where kind = 'agency' and parent_id = p_agency returning path;
  delete from public.agencies where id = p_agency;
end $$;
revoke execute on function public.delete_agency(uuid) from anon;

-- Finding a client by name brings a deleted one back instead of failing on the duplicate name.
create or replace function public.ensure_client(p_name text, p_fields jsonb default '{}'::jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare cid uuid; gone boolean; f jsonb := coalesce(p_fields, '{}'::jsonb);
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  if coalesce(btrim(p_name), '') = '' then raise exception 'Enter a client name.'; end if;
  select id, deleted_at is not null into cid, gone from public.clients where name_key = lower(btrim(p_name));
  if cid is not null then
    if gone then update public.clients set deleted_at = null, deleted_by = null where id = cid; end if;
    return cid;
  end if;
  if not (public.can_sell() or coalesce(current_setting('dialdesk.bypass', true), '') = 'on') then
    raise exception 'Only sales can add clients.';
  end if;
  insert into public.clients (name, phone, website, industry, employees, revenue, address, city, state, zip, country, created_by,
    owner_id, agency_id, client_source, client_type)
  values (btrim(p_name), coalesce(f->>'phone',''), coalesce(f->>'website',''), coalesce(f->>'industry',''),
    coalesce(f->>'employees',''), coalesce(f->>'revenue',''), coalesce(f->>'address',''), coalesce(f->>'city',''),
    coalesce(f->>'state',''), coalesce(f->>'zip',''), coalesce(f->>'country',''), auth.uid(),
    coalesce(nullif(f->>'owner_id','')::uuid, auth.uid()), nullif(f->>'agency_id','')::uuid,
    coalesce(f->>'client_source',''), coalesce(nullif(f->>'client_type',''), 'first_deal'))
  on conflict (name_key) do nothing
  returning id into cid;
  if cid is null then select id into cid from public.clients where name_key = lower(btrim(p_name)); end if;
  return cid;
end $$;

drop policy if exists "remove agencies" on public.agencies;
create policy "remove agencies" on public.agencies for delete to authenticated using (public.is_admin());

-- ---------- Has Agency: the agency becomes a lead (ticked Has Agency) and goes on the Agencies tab ----------
-- p_client = who the agency represents (defaults to this lead's company).
drop function if exists public.link_agency_lead(uuid);
create or replace function public.link_agency_lead(p_lead uuid, p_client text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype; a public.leads%rowtype; made boolean := false; nm text; co text; pk text; ek text; who text; fn text; aid uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.deleted_at is not null then raise exception 'That lead is no longer available.'; end if;
  if not (public.is_admin() or l.owner_id = auth.uid() or (public.is_sales() and l.sales_owner_id = auth.uid())) then
    raise exception 'This lead belongs to another caller.';
  end if;
  nm := btrim(l.agency_name);
  if nm = '' then return null; end if;
  co := coalesce(nullif(btrim(coalesce(p_client, '')), ''), nullif(btrim(l.company), ''), nullif(btrim(l.first_name || ' ' || l.last_name), ''), 'a lead');
  who := coalesce((select coalesce(nullif(full_name, ''), email) from public.profiles where id = auth.uid()), 'a caller');
  if l.agency_lead_id is not null then
    select * into a from public.leads where id = l.agency_lead_id and deleted_at is null;
  end if;
  if a.id is null then
    pk := right(regexp_replace(coalesce(l.agency_phone, ''), '[^0-9]', '', 'g'), 10);
    ek := lower(btrim(coalesce(l.agency_email, '')));
    select * into a from public.leads x
     where x.deleted_at is null and x.id <> l.id
       and (lower(btrim(x.company)) = lower(nm) or (length(pk) = 10 and (x.phone_key = pk or x.mobile_key = pk)) or (ek <> '' and x.email_key = ek))
     order by (lower(btrim(x.company)) = lower(nm)) desc, x.created_at
     limit 1;
  end if;
  if a.id is null then
    fn := split_part(btrim(l.agency_contact), ' ', 1);
    insert into public.leads (company, first_name, last_name, phone, email, owner_id, source, agency_for, about, is_agency)
    values (nm, fn, btrim(substr(btrim(l.agency_contact), length(fn) + 1)), btrim(l.agency_phone), btrim(l.agency_email),
      coalesce(l.owner_id, auth.uid()), 'Agency for ' || co || ' (added by ' || who || ')', co,
      'Agency that represents ' || co || '.', true)
    returning * into a;
    made := true;
  end if;
  if made or not (lower(co) = any (string_to_array(lower(a.agency_for), ', '))) then
    if not made then
      update public.leads set agency_for = case when agency_for = '' then co else agency_for || ', ' || co end where id = a.id;
    end if;
    insert into public.lead_notes (lead_id, author_id, body)
    values (a.id, auth.uid(), 'Agency for ' || co || '. ' || who || ' marked ' || co || ' as Has Agency'
      || case when btrim(l.agency_contact) <> '' then ' (agency contact: ' || btrim(l.agency_contact) || ')' else '' end || '.');
  end if;
  if not a.is_agency then update public.leads set is_agency = true where id = a.id; end if;
  if l.agency_lead_id is distinct from a.id then
    update public.leads set agency_lead_id = a.id where id = l.id;
  end if;
  -- The agency on the Agencies tab, with what the caller collected and who it represents.
  aid := public.ensure_agency(nm);
  update public.agencies set contact_name = case when contact_name = '' then btrim(l.agency_contact) else contact_name end,
    phone = case when phone = '' then btrim(l.agency_phone) else phone end,
    email = case when email = '' then btrim(l.agency_email) else email end,
    source = case when source = '' then 'Call Center' else source end
   where id = aid;
  perform public.add_agency_client(aid, co);
  return jsonb_build_object('id', a.id, 'created', made, 'mine', a.owner_id = auth.uid(), 'agency_id', aid,
    'owner', coalesce((select coalesce(nullif(full_name, ''), email) from public.profiles where id = a.owner_id), 'nobody'));
end $$;
revoke execute on function public.link_agency_lead(uuid, text) from anon;

-- ---------- Deal stages: Agreement Submitted; only Owners/admins mark Closed Won ----------
alter table public.opportunities drop constraint if exists opportunities_stage_check;
alter table public.opportunities add constraint opportunities_stage_check
  check (stage in ('prospecting','proposal','nurturing','agreement','closed_won','closed_lost'));
create or replace function public.stage_probability(p_stage text) returns int
language sql immutable as $$
  select case p_stage when 'prospecting' then 10 when 'nurturing' then 25 when 'proposal' then 75
    when 'agreement' then 90 when 'closed_won' then 100 else 0 end
$$;

create or replace function public.guard_opps() returns trigger
language plpgsql security definer set search_path = public as $$
declare bypass boolean := coalesce(current_setting('dialdesk.bypass', true), '') = 'on';
begin
  if tg_op = 'INSERT' then
    if new.stage = 'closed_won' and auth.uid() is not null and not public.is_admin() and not bypass then
      raise exception 'Only an Owner or admin can mark a deal Closed Won.';
    end if;
    new.closed_at := case when new.stage in ('closed_won','closed_lost') then now() else null end;
    new.appt_showed_at := case when new.appt_showed then now() end;
    new.appt_showed_by := case when new.appt_showed then auth.uid() end;
    new.reverted_at := null; new.reverted_by := null;
    return new;
  end if;
  if auth.uid() is not null and not public.is_admin() and not bypass then
    if new.deleted_at is distinct from old.deleted_at then raise exception 'Only admins can delete or restore deals.'; end if;
    if new.owner_id is distinct from old.owner_id then raise exception 'Only admins can reassign deals.'; end if;
    if new.converted_by is distinct from old.converted_by then raise exception 'Only admins can change the CSR who booked an appointment.'; end if;
    if new.stage is distinct from old.stage and 'closed_won' in (new.stage, old.stage) then
      raise exception 'Only an Owner or admin can mark a deal Closed Won or change a Closed Won deal''s stage.';
    end if;
  end if;
  if not bypass then
    if new.reverted_at is distinct from old.reverted_at or new.reverted_by is distinct from old.reverted_by then
      raise exception 'Use the Revert to lead button to send a deal back.';
    end if;
    if old.reverted_at is not null and new.deleted_at is null then
      raise exception 'This deal was sent back to a lead. Convert the lead again instead of restoring the deal.';
    end if;
  end if;
  if old.stage = 'prospecting' and new.stage = 'proposal' and not old.appt_showed then
    new.appt_showed := true;
  end if;
  if new.appt_showed is distinct from old.appt_showed then
    new.appt_showed_at := case when new.appt_showed then now() end;
    new.appt_showed_by := case when new.appt_showed then auth.uid() end;
  else
    new.appt_showed_at := old.appt_showed_at; new.appt_showed_by := old.appt_showed_by;
  end if;
  new.created_by := old.created_by;
  new.created_at := old.created_at;
  if new.stage in ('closed_won','closed_lost') then
    if old.stage not in ('closed_won','closed_lost') or old.closed_at is null then new.closed_at := now(); end if;
  else
    new.closed_at := null;
  end if;
  return new;
end $$;

-- ---------- Appointment Set! / Convert ----------
-- An agency lead (Has Agency ticked) goes on the Agencies tab and makes one deal per client it represents.
create or replace function public.convert_lead(
  p_lead uuid, p_sales uuid, p_deal text, p_client text, p_agency text default '',
  p_type text default 'first_deal', p_stage text default 'prospecting', p_amount numeric default null,
  p_follow_up date default null, p_appt_at timestamptz default null, p_description text default '', p_products text[] default '{}')
returns uuid language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype; cl public.leads%rowtype; cid uuid; aid uuid; oid uuid; first_oid uuid;
  names text[] := '{}'; nm text; dn text; co text;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.deleted_at is not null then raise exception 'That lead is no longer available.'; end if;
  if l.status = 'converted' then raise exception 'This lead was already converted.'; end if;
  if not (public.can_sell() or l.owner_id = auth.uid()) then raise exception 'This lead belongs to another caller.'; end if;
  if not exists (select 1 from public.profiles where id = p_sales and active and role in ('salesperson','admin','owner')) then
    raise exception 'Choose a salesperson.';
  end if;
  if coalesce(btrim(p_deal), '') = '' then raise exception 'Enter a deal name.'; end if;
  if coalesce(p_stage, '') = 'closed_won' and not public.is_admin() then
    raise exception 'Only an Owner or admin can mark a deal Closed Won.';
  end if;
  perform set_config('dialdesk.bypass', 'on', true);
  co := coalesce(nullif(btrim(l.company), ''), btrim(l.first_name || ' ' || l.last_name));

  if l.is_agency then
    -- The agency itself, with this lead's details.
    aid := public.ensure_agency(coalesce(nullif(btrim(p_agency), ''), co));
    update public.agencies set contact_name = case when contact_name = '' then btrim(l.first_name || ' ' || l.last_name) else contact_name end,
      phone = case when phone = '' then coalesce(nullif(l.phone, ''), nullif(l.company_phone, ''), l.mobile) else phone end,
      email = case when email = '' then l.email else email end,
      website = case when website = '' then l.website else website end,
      source = case when source = '' then 'Call Center' else source end
     where id = aid;
    -- Its clients: the companies in its Client list (each lead marked Has Agency adds itself there).
    select coalesce(array_agg(n order by n), '{}') into names
      from (select distinct on (lower(btrim(x))) btrim(x) n from unnest(string_to_array(l.agency_for, ',')) x
             where btrim(x) <> '' order by lower(btrim(x))) d;
  end if;

  if coalesce(array_length(names, 1), 0) = 0 then
    -- An ordinary lead (or an agency with no clients named yet): one deal, as before.
    names := array[btrim(p_client)];
    if aid is null then aid := public.ensure_agency(coalesce(nullif(btrim(p_agency), ''), l.agency_name)); end if;
    if aid is not null and not l.is_agency then
      update public.agencies set contact_name = case when contact_name = '' then l.agency_contact else contact_name end,
        phone = case when phone = '' then l.agency_phone else phone end, email = case when email = '' then l.agency_email else email end
      where id = aid;
      update public.agencies set source = 'Call Center' where id = aid and source = '';
    end if;
  end if;

  foreach nm in array names loop
    cl := null;
    if l.is_agency then
      -- The client's own lead: same name, or one name starts with the other ("Acme" / "Acme Corp").
      select * into cl from public.leads c where c.agency_lead_id = l.id and c.deleted_at is null and c.status <> 'converted'
        and btrim(c.company) <> '' and (lower(nm) like lower(btrim(c.company)) || '%' or lower(btrim(c.company)) like lower(nm) || '%')
       order by (lower(btrim(c.company)) = lower(nm)) desc limit 1;
    end if;
    if cl.id is null then cl := l; end if;
    cid := public.ensure_client(nm, jsonb_build_object(
      'phone', coalesce(nullif(cl.company_phone, ''), cl.phone), 'website', cl.website, 'industry', cl.industry,
      'employees', cl.employees, 'revenue', cl.revenue, 'address', cl.address, 'city', cl.city, 'state', cl.state, 'zip', cl.zip,
      'owner_id', p_sales, 'client_source', 'Call Center'));
    if cl.about <> '' and not (cl.id = l.id and l.is_agency) then
      update public.clients set description = cl.about where id = cid and description = '';
    end if;
    if aid is not null then update public.clients set agency_id = aid where id = cid and agency_id is null; end if;
    if l.is_agency then perform public.add_agency_client(aid, nm); end if;
    -- "Agency - Nov 2026" becomes "Client - Nov 2026" for each client of an agency.
    dn := btrim(p_deal);
    if l.is_agency and lower(nm) <> lower(co) then
      dn := case when co <> '' and lower(left(dn, length(co))) = lower(co) then nm || substr(dn, length(co) + 1) else nm || ' - ' || dn end;
    end if;
    insert into public.opportunities (deal_name, client_id, agency_id, owner_id, type, stage, probability, amount,
      follow_up_date, lead_source, description, products, contact_name, contact_title, contact_email, contact_phone,
      lead_id, converted_by, created_by, appt_at, appt_company)
    values (dn, cid, aid, p_sales, coalesce(p_type, 'first_deal'), coalesce(p_stage, 'prospecting'),
      public.stage_probability(coalesce(p_stage, 'prospecting')), p_amount,
      coalesce(p_follow_up, (p_appt_at at time zone 'America/Chicago')::date),
      'Call Center', coalesce(p_description, ''), coalesce(p_products, '{}'),
      btrim(l.first_name || ' ' || l.last_name), l.title, l.email, coalesce(nullif(l.phone, ''), l.mobile),
      l.id, auth.uid(), auth.uid(), coalesce(p_appt_at, l.appt_at), nm)
    returning id into oid;
    if first_oid is null then first_oid := oid; end if;
    if btrim(l.first_name || l.last_name || l.email || l.phone || l.mobile) <> '' then
      insert into public.opp_contacts (opp_id, name, title, email, phone, created_by)
      values (oid, btrim(l.first_name || ' ' || l.last_name), l.title, l.email, coalesce(nullif(l.phone, ''), l.mobile), auth.uid());
    end if;
    -- The client's own lead (marked Has Agency) is converted along with it.
    if cl.id <> l.id then
      update public.leads set pre_convert_status = status, status = 'converted', sales_owner_id = p_sales,
        opportunity_id = oid, converted_at = now(), converted_by = auth.uid(), callback_at = null
      where id = cl.id;
    end if;
  end loop;

  update public.leads set pre_convert_status = status, status = 'converted', sales_owner_id = p_sales,
    opportunity_id = first_oid, converted_at = now(), converted_by = auth.uid(), callback_at = null,
    appt_at = coalesce(p_appt_at, appt_at), appt_booked_by = case when p_appt_at is not null then auth.uid() else appt_booked_by end
  where id = p_lead;
  perform set_config('dialdesk.bypass', 'off', true);
  return first_oid;
end $$;
revoke execute on function public.convert_lead(uuid, uuid, text, text, text, text, text, numeric, date, timestamptz, text, text[]) from anon;

-- Undo right after converting: removes every deal it made and puts the leads back.
create or replace function public.unconvert_lead(p_lead uuid) returns void
language plpgsql security definer set search_path = public as $$
declare l public.leads%rowtype; ids uuid[];
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.status <> 'converted' then raise exception 'This lead isn''t converted.'; end if;
  if not (public.is_admin() or l.converted_by = auth.uid()) then raise exception 'Only the person who converted it can undo this.'; end if;
  perform set_config('dialdesk.bypass', 'on', true);
  select coalesce(array_agg(id), '{}') into ids from public.opportunities
   where id = l.opportunity_id or (lead_id = p_lead and deleted_at is null and reverted_at is null and created_at >= l.converted_at);
  update public.leads set status = coalesce(nullif(pre_convert_status, 'converted'), 'appointment'), sales_owner_id = null, opportunity_id = null,
    converted_at = null, converted_by = null, pre_convert_status = null
  where opportunity_id = any (ids) or id = p_lead;
  delete from public.opportunities where id = any (ids);
  perform set_config('dialdesk.bypass', 'off', true);
end $$;

-- ---------- Send a deal back (Revert to lead / Needs Rebooked) ----------
-- p_rebook = true: the lead goes back to its caller marked "Needs Rebooked".
-- Deals made from an agency lead go back together. Leads always return to their caller.
drop function if exists public.revert_opportunity(uuid, text);
create or replace function public.revert_opportunity(p_opp uuid, p_reason text default '', p_rebook boolean default false) returns uuid
language plpgsql security definer set search_path = public as $$
declare o public.opportunities%rowtype; l public.leads%rowtype; why text := btrim(coalesce(p_reason, '')); ids uuid[];
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into o from public.opportunities where id = p_opp for update;
  if not found or o.deleted_at is not null then raise exception 'That deal is no longer available.'; end if;
  if not (public.is_admin() or (public.is_sales() and (o.owner_id = auth.uid() or o.created_by = auth.uid()))) then
    if p_rebook then raise exception 'Only the deal owner or an admin can mark a deal Needs Rebooked.'; end if;
    if o.converted_by is distinct from auth.uid() then
      raise exception 'Only the deal owner, an admin, or the caller who booked it can send it back.';
    end if;
    if o.stage <> 'prospecting' or o.appt_showed then
      raise exception 'The salesperson has already started on this deal, so ask them or an admin to send it back.';
    end if;
  end if;
  if p_rebook and o.stage = 'closed_won' then raise exception 'This deal is Closed Won, so it can''t be rebooked.'; end if;
  if o.lead_id is null then raise exception 'This deal didn''t start as a lead, so there is no lead to send it back to.'; end if;
  select * into l from public.leads where id = o.lead_id for update;
  if not found then raise exception 'The original lead no longer exists.'; end if;
  if l.deleted_at is not null then raise exception 'The original lead is in the Trash. Ask an admin to restore it first.'; end if;
  perform set_config('dialdesk.bypass', 'on', true);
  -- An agency's deals (one per client) go back together; Closed Won ones stay.
  select coalesce(array_agg(id), '{}') into ids from public.opportunities
   where id = o.id or (l.is_agency and lead_id = l.id and deleted_at is null and stage <> 'closed_won');
  update public.opportunities set deleted_at = now(), deleted_by = auth.uid(), reverted_at = now(), reverted_by = auth.uid()
   where id = any (ids);
  update public.leads set
      status = case when p_rebook and id = l.id then 'needs_rebook' else coalesce(nullif(pre_convert_status, 'converted'), 'appointment') end,
      owner_id = coalesce(owner_id, converted_by),
      sales_owner_id = null, opportunity_id = null, converted_at = null, converted_by = null, pre_convert_status = null
   where opportunity_id = any (ids);
  insert into public.lead_notes (lead_id, author_id, body)
  values (l.id, auth.uid(), case when p_rebook then 'Needs Rebooked: sent back from the deal "' else 'Sent back from the deal "' end
    || o.deal_name || '"' || case when cardinality(ids) > 1 then ' (and ' || (cardinality(ids) - 1) || ' more deal' || case when cardinality(ids) > 2 then 's' else '' end || ' through this agency)' else '' end
    || case when why <> '' then '. Reason: ' || why else '.' end);
  perform set_config('dialdesk.bypass', 'off', true);
  return l.id;
end $$;
revoke execute on function public.revert_opportunity(uuid, text, boolean) from anon;

select 'The Ark version 24 is ready (agencies, Needs Rebooked, Agreement Submitted, deleting)' as result;

-- =====================================================================
-- The Ark version 25: "Needs Rebooked" sorts last when the Leads list is sorted by status.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================
alter table public.leads drop column if exists status_rank;
alter table public.leads add column status_rank int generated always as (
  case status when 'new' then 1 when 'call1' then 2 when 'call2' then 3 when 'call3' then 4 when 'engaged' then 5 when 'has_agency' then 6
    when 'on_ice' then 7 when 'already_opp' then 8 when 'gatekeeper' then 9 when 'appointment' then 10 when 'converted' then 11
    when 'bad_info' then 12 when 'dead' then 13 when 'needs_rebook' then 14 else 15 end) stored;

select 'The Ark version 25 is ready (Needs Rebooked sorts last)' as result;

-- =====================================================================
-- The Ark version 26: how long leads have been On Ice (Reusable after 6 months)
--   * leads.on_ice_at = when the lead went On Ice (3rd Call). Set automatically whenever a
--     lead becomes On Ice, cleared when it leaves On Ice.
--   * on_ice_report(): every live On Ice lead with that date, for Reports > Lead stats.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

alter table public.leads add column if not exists on_ice_at timestamptz;
create index if not exists leads_on_ice_idx on public.leads (on_ice_at) where status = 'on_ice';

create or replace function public.stamp_on_ice() returns trigger
language plpgsql as $$
begin
  if new.status = 'on_ice' then
    if tg_op = 'INSERT' or old.status is distinct from 'on_ice' or new.on_ice_at is null then
      new.on_ice_at := coalesce(case when tg_op = 'UPDATE' and old.status = 'on_ice' then old.on_ice_at end, now());
    end if;
  else
    new.on_ice_at := null;
  end if;
  return new;
end $$;
drop trigger if exists leads_on_ice on public.leads;
create trigger leads_on_ice before insert or update of status, on_ice_at on public.leads
  for each row execute function public.stamp_on_ice();

-- Leads already On Ice: the date of their 3rd Call, else when the history shows them going On Ice,
-- else their last call, else when they were added (imported On Ice).
alter table public.leads disable trigger user;
update public.leads l set on_ice_at = coalesce(
    (select max(c.created_at) from public.calls c where c.lead_id = l.id and c.status = 'call3'),
    (select max(h.created_at) from public.change_log h where h.row_id = l.id and h.changes->'status'->>1 = 'on_ice'),
    l.last_call_at, l.created_at)
 where l.status = 'on_ice' and l.on_ice_at is null;
alter table public.leads enable trigger user;

create or replace function public.on_ice_report()
returns table (id uuid, company text, first_name text, last_name text, phone text, mobile text, company_phone text,
  owner_id uuid, on_ice_at timestamptz, last_call_at timestamptz, attempts int)
language sql stable security definer set search_path = public as $$
  select l.id, l.company, l.first_name, l.last_name, l.phone, l.mobile, l.company_phone, l.owner_id,
    coalesce(l.on_ice_at, l.last_call_at, l.created_at), l.last_call_at, l.attempts
  from public.leads l
  where public.is_admin() and l.deleted_at is null and l.status = 'on_ice'
  order by coalesce(l.on_ice_at, l.last_call_at, l.created_at)
$$;
revoke execute on function public.on_ice_report() from anon;

select 'The Ark version 26 is ready (On Ice age, Reusable leads)' as result;

-- =====================================================================
-- The Ark version 27: imports keep each lead's status and owner (e.g. from Salesforce)
--   * import_leads() takes, per row: status, owner_id, last_call_at and on_ice_at (all optional).
--     Rows without them import as before (New, assigned to the person picked on the Import page).
--   * Matching leads already in The Ark: phone, email or ZoomInfo ID as before, then first + last
--     name + company, then (for rows with no person name and no email) company + street address.
--     Rows from the same import are never matched against each other (p_since = when it started).
--   * A lead imported On Ice keeps the date it went On Ice (its last activity) when the file has one.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

-- Fast lookups for the new matching rules.
create index if not exists leads_name_company_idx on public.leads (lower(btrim(company)), lower(btrim(first_name)), lower(btrim(last_name))) where deleted_at is null;
create index if not exists leads_company_address_idx on public.leads (lower(btrim(company)), lower(btrim(address))) where deleted_at is null;

-- On Ice date: a lead inserted On Ice keeps a date given with it.
create or replace function public.stamp_on_ice() returns trigger
language plpgsql as $$
begin
  if new.status = 'on_ice' then
    if tg_op = 'INSERT' then
      new.on_ice_at := coalesce(new.on_ice_at, now());
    elsif old.status is distinct from 'on_ice' then
      new.on_ice_at := now();
    elsif new.on_ice_at is null then
      new.on_ice_at := coalesce(old.on_ice_at, now());
    end if;
  else
    new.on_ice_at := null;
  end if;
  return new;
end $$;

drop function if exists public.import_leads(jsonb, uuid, text);
create or replace function public.import_leads(p_rows jsonb, p_owner uuid default null, p_source text default '', p_since timestamptz default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; ins int := 0; dup int := 0;
  pk text; mk text; ek text; zk text; fn text; ln text; co text; ad text; st text; own uuid; lc timestamptz; oi timestamptz;
  ok_status text[] := array['new','call1','call2','engaged','has_agency','on_ice','already_opp','gatekeeper','bad_info','dead','needs_rebook'];
begin
  if not public.is_admin() then raise exception 'Only admins can import leads.'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    pk := right(regexp_replace(coalesce(r->>'phone', ''), '[^0-9]', '', 'g'), 10);
    mk := right(regexp_replace(coalesce(r->>'mobile', ''), '[^0-9]', '', 'g'), 10);
    ek := lower(btrim(coalesce(r->>'email', '')));
    zk := btrim(coalesce(r->>'zoominfo_id', ''));
    fn := lower(btrim(coalesce(r->>'first_name', ''))); ln := lower(btrim(coalesce(r->>'last_name', '')));
    co := lower(btrim(coalesce(r->>'company', ''))); ad := lower(btrim(coalesce(r->>'address', '')));
    -- Each rule is its own lookup so it can use an index (fast even with tens of thousands of leads).
    if (length(pk) = 10 and exists (select 1 from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
          and (l.phone_key = pk or l.mobile_key = pk)))
    or (length(mk) = 10 and exists (select 1 from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
          and (l.phone_key = mk or l.mobile_key = mk)))
    or (ek <> '' and exists (select 1 from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
          and l.email_key = ek))
    or (zk <> '' and exists (select 1 from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
          and l.zoominfo_id = zk))
    or (co <> '' and (fn <> '' or ln <> '') and exists (select 1 from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
          and lower(btrim(l.company)) = co and lower(btrim(l.first_name)) = fn and lower(btrim(l.last_name)) = ln))
    or (co <> '' and fn = '' and ln = '' and ek = '' and exists (select 1 from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
          and lower(btrim(l.company)) = co and lower(btrim(l.address)) = ad
          and btrim(l.first_name) = '' and btrim(l.last_name) = '' and btrim(l.email) = '')) then
      dup := dup + 1;
      continue;
    end if;
    st := coalesce(nullif(r->>'status', ''), 'new');
    if not st = any (ok_status) then st := 'new'; end if;
    own := p_owner;
    if nullif(r->>'owner_id', '') is not null then
      select id into own from public.profiles where id = (r->>'owner_id')::uuid and active;
      own := coalesce(own, p_owner);
    end if;
    lc := case when coalesce(r->>'last_call_at', '') ~ '^\d{4}-\d{2}-\d{2}' then (r->>'last_call_at')::timestamptz end;
    oi := case when st = 'on_ice' and coalesce(r->>'on_ice_at', '') ~ '^\d{4}-\d{2}-\d{2}' then (r->>'on_ice_at')::timestamptz end;
    insert into public.leads (first_name, last_name, title, company, phone, mobile, company_phone, email,
      address, city, state, zip, industry, website, employees, revenue, linkedin, zoominfo_id, about, extra, owner_id, source,
      status, last_call_at, on_ice_at)
    values (coalesce(r->>'first_name',''), coalesce(r->>'last_name',''), coalesce(r->>'title',''), coalesce(r->>'company',''),
      coalesce(r->>'phone',''), coalesce(r->>'mobile',''), coalesce(r->>'company_phone',''), coalesce(r->>'email',''),
      coalesce(r->>'address',''), coalesce(r->>'city',''), coalesce(r->>'state',''), coalesce(r->>'zip',''),
      coalesce(r->>'industry',''), coalesce(r->>'website',''), coalesce(r->>'employees',''), coalesce(r->>'revenue',''),
      coalesce(r->>'linkedin',''), zk, left(coalesce(r->>'about',''), 2000), coalesce(r->'extra', '{}'::jsonb), own, coalesce(p_source, ''),
      st, lc, oi);
    ins := ins + 1;
  end loop;
  return jsonb_build_object('inserted', ins, 'duplicates', dup);
end $$;
revoke execute on function public.import_leads(jsonb, uuid, text, timestamptz) from anon;

select 'The Ark version 27 is ready (imports keep status and owner)' as result;

-- =====================================================================
-- The Ark version 28: re-importing fills in missing details on leads already in The Ark
--   * import_leads(..., p_fill => true): when a row matches a lead that's already here (same rules
--     as before), any of that lead's EMPTY fields are filled from the file: name, title, phones,
--     email, street, city, state, ZIP, industry, website, employees, revenue, LinkedIn, about.
--     Extra columns are added where missing. Nothing that already has a value is changed, and
--     status and owner are never touched.
--   * The result also says how many existing leads got new details ('filled').
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

drop function if exists public.import_leads(jsonb, uuid, text, timestamptz);
create or replace function public.import_leads(p_rows jsonb, p_owner uuid default null, p_source text default '',
  p_since timestamptz default null, p_fill boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r jsonb; ins int := 0; dup int := 0; filled int := 0; n int;
  pk text; mk text; ek text; zk text; fn text; ln text; co text; ad text; st text; own uuid; lc timestamptz; oi timestamptz; mid uuid;
  ok_status text[] := array['new','call1','call2','engaged','has_agency','on_ice','already_opp','gatekeeper','bad_info','dead','needs_rebook'];
begin
  if not public.is_admin() then raise exception 'Only admins can import leads.'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    pk := right(regexp_replace(coalesce(r->>'phone', ''), '[^0-9]', '', 'g'), 10);
    mk := right(regexp_replace(coalesce(r->>'mobile', ''), '[^0-9]', '', 'g'), 10);
    ek := lower(btrim(coalesce(r->>'email', '')));
    zk := btrim(coalesce(r->>'zoominfo_id', ''));
    fn := lower(btrim(coalesce(r->>'first_name', ''))); ln := lower(btrim(coalesce(r->>'last_name', '')));
    co := lower(btrim(coalesce(r->>'company', ''))); ad := lower(btrim(coalesce(r->>'address', '')));
    -- The lead already in The Ark, if any. Each rule is its own lookup so it can use an index.
    mid := null;
    if length(pk) = 10 then
      select id into mid from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
        and (l.phone_key = pk or l.mobile_key = pk) order by l.created_at limit 1;
    end if;
    if mid is null and length(mk) = 10 then
      select id into mid from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
        and (l.phone_key = mk or l.mobile_key = mk) order by l.created_at limit 1;
    end if;
    if mid is null and ek <> '' then
      select id into mid from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
        and l.email_key = ek order by l.created_at limit 1;
    end if;
    if mid is null and zk <> '' then
      select id into mid from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
        and l.zoominfo_id = zk order by l.created_at limit 1;
    end if;
    if mid is null and co <> '' and (fn <> '' or ln <> '') then
      select id into mid from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
        and lower(btrim(l.company)) = co and lower(btrim(l.first_name)) = fn and lower(btrim(l.last_name)) = ln order by l.created_at limit 1;
    end if;
    if mid is null and co <> '' and fn = '' and ln = '' and ek = '' then
      select id into mid from public.leads l where l.deleted_at is null and (p_since is null or l.created_at < p_since)
        and lower(btrim(l.company)) = co and lower(btrim(l.address)) = ad
        and btrim(l.first_name) = '' and btrim(l.last_name) = '' and btrim(l.email) = '' order by l.created_at limit 1;
    end if;
    if mid is not null then
      dup := dup + 1;
      if p_fill then
        update public.leads l set
          first_name = case when btrim(l.first_name) = '' and btrim(l.last_name) = '' then coalesce(r->>'first_name', '') else l.first_name end,
          last_name = case when btrim(l.first_name) = '' and btrim(l.last_name) = '' then coalesce(r->>'last_name', '') else l.last_name end,
          title = case when btrim(l.title) = '' then coalesce(r->>'title', '') else l.title end,
          phone = case when btrim(l.phone) = '' then coalesce(r->>'phone', '') else l.phone end,
          mobile = case when btrim(l.mobile) = '' then coalesce(r->>'mobile', '') else l.mobile end,
          company_phone = case when btrim(l.company_phone) = '' then coalesce(r->>'company_phone', '') else l.company_phone end,
          email = case when btrim(l.email) = '' then coalesce(r->>'email', '') else l.email end,
          address = case when btrim(l.address) = '' then coalesce(r->>'address', '') else l.address end,
          city = case when btrim(l.city) = '' then coalesce(r->>'city', '') else l.city end,
          state = case when btrim(l.state) = '' then coalesce(r->>'state', '') else l.state end,
          zip = case when btrim(l.zip) = '' then coalesce(r->>'zip', '') else l.zip end,
          industry = case when btrim(l.industry) = '' then coalesce(r->>'industry', '') else l.industry end,
          website = case when btrim(l.website) = '' then coalesce(r->>'website', '') else l.website end,
          employees = case when btrim(l.employees) = '' then coalesce(r->>'employees', '') else l.employees end,
          revenue = case when btrim(l.revenue) = '' then coalesce(r->>'revenue', '') else l.revenue end,
          linkedin = case when btrim(l.linkedin) = '' then coalesce(r->>'linkedin', '') else l.linkedin end,
          zoominfo_id = case when btrim(l.zoominfo_id) = '' then zk else l.zoominfo_id end,
          about = case when btrim(l.about) = '' then left(coalesce(r->>'about', ''), 2000) else l.about end,
          extra = coalesce(r->'extra', '{}'::jsonb) || l.extra
        where l.id = mid and (
             (btrim(l.first_name) = '' and btrim(l.last_name) = '' and btrim(coalesce(r->>'first_name', '') || coalesce(r->>'last_name', '')) <> '')
          or (btrim(l.title) = '' and btrim(coalesce(r->>'title', '')) <> '')
          or (btrim(l.phone) = '' and btrim(coalesce(r->>'phone', '')) <> '')
          or (btrim(l.mobile) = '' and btrim(coalesce(r->>'mobile', '')) <> '')
          or (btrim(l.company_phone) = '' and btrim(coalesce(r->>'company_phone', '')) <> '')
          or (btrim(l.email) = '' and btrim(coalesce(r->>'email', '')) <> '')
          or (btrim(l.address) = '' and btrim(coalesce(r->>'address', '')) <> '')
          or (btrim(l.city) = '' and btrim(coalesce(r->>'city', '')) <> '')
          or (btrim(l.state) = '' and btrim(coalesce(r->>'state', '')) <> '')
          or (btrim(l.zip) = '' and btrim(coalesce(r->>'zip', '')) <> '')
          or (btrim(l.industry) = '' and btrim(coalesce(r->>'industry', '')) <> '')
          or (btrim(l.website) = '' and btrim(coalesce(r->>'website', '')) <> '')
          or (btrim(l.employees) = '' and btrim(coalesce(r->>'employees', '')) <> '')
          or (btrim(l.revenue) = '' and btrim(coalesce(r->>'revenue', '')) <> '')
          or (btrim(l.linkedin) = '' and btrim(coalesce(r->>'linkedin', '')) <> '')
          or (btrim(l.about) = '' and btrim(coalesce(r->>'about', '')) <> '')
          or not (l.extra @> coalesce(r->'extra', '{}'::jsonb) or l.extra ?& array(select jsonb_object_keys(coalesce(r->'extra', '{}'::jsonb)))));
        get diagnostics n = row_count;
        filled := filled + n;
      end if;
      continue;
    end if;
    st := coalesce(nullif(r->>'status', ''), 'new');
    if not st = any (ok_status) then st := 'new'; end if;
    own := p_owner;
    if nullif(r->>'owner_id', '') is not null then
      select id into own from public.profiles where id = (r->>'owner_id')::uuid and active;
      own := coalesce(own, p_owner);
    end if;
    lc := case when coalesce(r->>'last_call_at', '') ~ '^\d{4}-\d{2}-\d{2}' then (r->>'last_call_at')::timestamptz end;
    oi := case when st = 'on_ice' and coalesce(r->>'on_ice_at', '') ~ '^\d{4}-\d{2}-\d{2}' then (r->>'on_ice_at')::timestamptz end;
    insert into public.leads (first_name, last_name, title, company, phone, mobile, company_phone, email,
      address, city, state, zip, industry, website, employees, revenue, linkedin, zoominfo_id, about, extra, owner_id, source,
      status, last_call_at, on_ice_at)
    values (coalesce(r->>'first_name',''), coalesce(r->>'last_name',''), coalesce(r->>'title',''), coalesce(r->>'company',''),
      coalesce(r->>'phone',''), coalesce(r->>'mobile',''), coalesce(r->>'company_phone',''), coalesce(r->>'email',''),
      coalesce(r->>'address',''), coalesce(r->>'city',''), coalesce(r->>'state',''), coalesce(r->>'zip',''),
      coalesce(r->>'industry',''), coalesce(r->>'website',''), coalesce(r->>'employees',''), coalesce(r->>'revenue',''),
      coalesce(r->>'linkedin',''), zk, left(coalesce(r->>'about',''), 2000), coalesce(r->'extra', '{}'::jsonb), own, coalesce(p_source, ''),
      st, lc, oi);
    ins := ins + 1;
  end loop;
  return jsonb_build_object('inserted', ins, 'duplicates', dup, 'filled', filled);
end $$;
revoke execute on function public.import_leads(jsonb, uuid, text, timestamptz, boolean) from anon;

select 'The Ark version 28 is ready (re-imports fill in missing details)' as result;

-- =====================================================================
-- The Ark version 30: Lead Source, agency addresses, salespeople edit everything,
-- Deliverable Whiteboard, CSR credit from the Appointments sheet
--   * leads.lead_source (New Lead form: Self-Generated, Website, Inbound, ZoomInfo, Tradeshow, Referral).
--     A deal made from the lead takes it as its Client Source.
--   * Agency address and billing address: agencies.address / billing_address, and on a lead marked
--     Has Agency (leads.agency_address / agency_billing_address).
--   * Has Agency: the lead's company is added to the Clients tab under the agency.
--   * Salespeople can edit every lead, deal and client (not just their own), add notes, contacts and files.
--   * opp_notes.kind: 'note' or 'deliverable' (the Deliverable Whiteboard on a deal).
--   * Timesheets: "booked" follows the CSR on the deal (the Appointments sheet), and appointments added by
--     hand on the Appointments sheet count for the CSR named there (booked, and the $50 bonus when Qualified).
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

alter table public.leads add column if not exists lead_source text not null default '';
alter table public.leads add column if not exists agency_address text not null default '';
alter table public.leads add column if not exists agency_billing_address text not null default '';
alter table public.agencies add column if not exists address text not null default '';
alter table public.agencies add column if not exists billing_address text not null default '';
alter table public.opp_notes add column if not exists kind text not null default 'note';
alter table public.opp_notes drop constraint if exists opp_notes_kind_check;
alter table public.opp_notes add constraint opp_notes_kind_check check (kind in ('note','deliverable'));

-- ---------- Salespeople edit everything ----------
drop policy if exists "update leads" on public.leads;
create policy "update leads" on public.leads for update to authenticated
  using (public.is_admin() or (public.can_sell() and deleted_at is null)
    or (public.is_member() and deleted_at is null and owner_id = auth.uid()))
  with check (public.is_admin() or public.can_sell() or (public.is_member() and owner_id = auth.uid()));

drop policy if exists "edit opps" on public.opportunities;
create policy "edit opps" on public.opportunities for update to authenticated
  using (public.is_admin() or (public.is_sales() and deleted_at is null))
  with check (public.is_admin() or public.is_sales());

drop policy if exists "edit clients" on public.clients;
create policy "edit clients" on public.clients for update to authenticated
  using (public.can_sell()) with check (public.can_sell());

drop policy if exists "add opp notes" on public.opp_notes;
create policy "add opp notes" on public.opp_notes for insert to authenticated
  with check (public.is_admin() or (public.is_sales() and author_id = auth.uid() and exists (
    select 1 from public.opportunities o where o.id = opp_notes.opp_id and o.deleted_at is null)));

drop policy if exists "add contacts" on public.opp_contacts;
create policy "add contacts" on public.opp_contacts for insert to authenticated
  with check (public.is_admin() or (public.is_sales() and exists (select 1 from public.opportunities o
    where o.id = opp_contacts.opp_id and o.deleted_at is null)));
drop policy if exists "edit contacts" on public.opp_contacts;
create policy "edit contacts" on public.opp_contacts for update to authenticated
  using (public.is_admin() or (public.is_sales() and exists (select 1 from public.opportunities o
    where o.id = opp_contacts.opp_id and o.deleted_at is null)))
  with check (public.is_admin() or public.is_sales());

create or replace function public.can_attach(p_kind text, p_id uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select case when p_kind = 'fin' then public.can_finance()
    else public.is_admin() or (public.can_sell() and case p_kind
      when 'agency' then true
      when 'opp' then exists (select 1 from public.opportunities o where o.id = p_id and o.deleted_at is null)
      when 'client' then exists (select 1 from public.clients c where c.id = p_id)
      else false end) end
$$;

-- ---------- New Lead: Lead Source ----------
create or replace function public.create_lead(p jsonb, p_owner uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  pk text; mk text; ek text; own uuid; new_id uuid; hit public.leads%rowtype;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  own := case when public.is_admin() then p_owner else auth.uid() end;
  if btrim(coalesce(p->>'company','')) = '' and btrim(coalesce(p->>'first_name','')) = ''
     and btrim(coalesce(p->>'last_name','')) = '' then
    raise exception 'Add a company or a contact name.';
  end if;
  pk := right(regexp_replace(coalesce(p->>'phone', ''), '[^0-9]', '', 'g'), 10);
  mk := right(regexp_replace(coalesce(p->>'mobile', ''), '[^0-9]', '', 'g'), 10);
  ek := lower(btrim(coalesce(p->>'email', '')));
  select * into hit from public.leads l where l.deleted_at is null and (
       (length(pk) = 10 and (l.phone_key = pk or l.mobile_key = pk))
    or (length(mk) = 10 and (l.phone_key = mk or l.mobile_key = mk))
    or (ek <> '' and l.email_key = ek)) limit 1;
  if found then
    raise exception 'This lead is already in The Ark (% · %). Ask an admin if you need it.',
      coalesce(nullif(hit.company,''), btrim(hit.first_name || ' ' || hit.last_name)),
      coalesce((select coalesce(nullif(full_name,''), email) from public.profiles where id = hit.owner_id), 'unassigned');
  end if;
  insert into public.leads (first_name, last_name, title, company, phone, mobile, company_phone, email,
    address, city, state, zip, industry, website, employees, revenue, linkedin, about, owner_id, source, lead_source)
  values (btrim(coalesce(p->>'first_name','')), btrim(coalesce(p->>'last_name','')), btrim(coalesce(p->>'title','')),
    btrim(coalesce(p->>'company','')), btrim(coalesce(p->>'phone','')), btrim(coalesce(p->>'mobile','')),
    btrim(coalesce(p->>'company_phone','')), btrim(coalesce(p->>'email','')), btrim(coalesce(p->>'address','')),
    btrim(coalesce(p->>'city','')), btrim(coalesce(p->>'state','')), btrim(coalesce(p->>'zip','')),
    btrim(coalesce(p->>'industry','')), btrim(coalesce(p->>'website','')), btrim(coalesce(p->>'employees','')),
    btrim(coalesce(p->>'revenue','')), btrim(coalesce(p->>'linkedin','')), left(btrim(coalesce(p->>'about','')), 2000),
    own, 'Added by ' || coalesce((select coalesce(nullif(full_name,''), email) from public.profiles where id = auth.uid()), 'hand'),
    btrim(coalesce(p->>'lead_source','')))
  returning id into new_id;
  return new_id;
end $$;
revoke execute on function public.create_lead(jsonb, uuid) from anon;

-- A deal made from a lead takes the lead's Lead Source as its Client Source.
create or replace function public.opp_lead_source() returns trigger
language plpgsql security definer set search_path = public as $$
declare s text;
begin
  if new.lead_id is not null then
    select nullif(btrim(lead_source), '') into s from public.leads where id = new.lead_id;
    if s is not null then new.lead_source := s; end if;
  end if;
  return new;
end $$;
drop trigger if exists opps_lead_source on public.opportunities;
create trigger opps_lead_source before insert on public.opportunities for each row execute function public.opp_lead_source();

-- ---------- Has Agency: addresses, and the company goes on the Clients tab under the agency ----------
create or replace function public.link_agency_lead(p_lead uuid, p_client text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  l public.leads%rowtype; a public.leads%rowtype; made boolean := false; nm text; co text; pk text; ek text; who text; fn text; aid uuid; cid uuid;
begin
  if not public.is_member() then raise exception 'Please sign in again.'; end if;
  select * into l from public.leads where id = p_lead for update;
  if not found or l.deleted_at is not null then raise exception 'That lead is no longer available.'; end if;
  if not (public.can_sell() or l.owner_id = auth.uid()) then
    raise exception 'This lead belongs to another caller.';
  end if;
  nm := btrim(l.agency_name);
  if nm = '' then return null; end if;
  co := coalesce(nullif(btrim(coalesce(p_client, '')), ''), nullif(btrim(l.company), ''), nullif(btrim(l.first_name || ' ' || l.last_name), ''), 'a lead');
  who := coalesce((select coalesce(nullif(full_name, ''), email) from public.profiles where id = auth.uid()), 'a caller');
  if l.agency_lead_id is not null then
    select * into a from public.leads where id = l.agency_lead_id and deleted_at is null;
  end if;
  if a.id is null then
    pk := right(regexp_replace(coalesce(l.agency_phone, ''), '[^0-9]', '', 'g'), 10);
    ek := lower(btrim(coalesce(l.agency_email, '')));
    select * into a from public.leads x
     where x.deleted_at is null and x.id <> l.id
       and (lower(btrim(x.company)) = lower(nm) or (length(pk) = 10 and (x.phone_key = pk or x.mobile_key = pk)) or (ek <> '' and x.email_key = ek))
     order by (lower(btrim(x.company)) = lower(nm)) desc, x.created_at
     limit 1;
  end if;
  if a.id is null then
    fn := split_part(btrim(l.agency_contact), ' ', 1);
    insert into public.leads (company, first_name, last_name, phone, email, address, owner_id, source, agency_for, about, is_agency, lead_source)
    values (nm, fn, btrim(substr(btrim(l.agency_contact), length(fn) + 1)), btrim(l.agency_phone), btrim(l.agency_email), btrim(l.agency_address),
      coalesce(l.owner_id, auth.uid()), 'Agency for ' || co || ' (added by ' || who || ')', co,
      'Agency that represents ' || co || '.' || case when btrim(l.agency_billing_address) <> '' then ' Billing address: ' || btrim(l.agency_billing_address) || '.' else '' end,
      true, l.lead_source)
    returning * into a;
    made := true;
  end if;
  if made or not (lower(co) = any (string_to_array(lower(a.agency_for), ', '))) then
    if not made then
      update public.leads set agency_for = case when agency_for = '' then co else agency_for || ', ' || co end where id = a.id;
    end if;
    insert into public.lead_notes (lead_id, author_id, body)
    values (a.id, auth.uid(), 'Agency for ' || co || '. ' || who || ' marked ' || co || ' as Has Agency'
      || case when btrim(l.agency_contact) <> '' then ' (agency contact: ' || btrim(l.agency_contact) || ')' else '' end || '.');
  end if;
  update public.leads set is_agency = true, address = case when btrim(address) = '' then btrim(l.agency_address) else address end where id = a.id;
  if l.agency_lead_id is distinct from a.id then
    update public.leads set agency_lead_id = a.id where id = l.id;
  end if;
  -- The agency on the Agencies tab, with what the caller collected and who it represents.
  aid := public.ensure_agency(nm);
  update public.agencies set contact_name = case when contact_name = '' then btrim(l.agency_contact) else contact_name end,
    phone = case when phone = '' then btrim(l.agency_phone) else phone end,
    email = case when email = '' then btrim(l.agency_email) else email end,
    address = case when btrim(l.agency_address) <> '' then btrim(l.agency_address) else address end,
    billing_address = case when btrim(l.agency_billing_address) <> '' then btrim(l.agency_billing_address) else billing_address end,
    source = case when source = '' then 'Call Center' else source end
   where id = aid;
  perform public.add_agency_client(aid, co);
  -- The company this agency represents becomes a client under the agency (Clients tab).
  perform set_config('dialdesk.bypass', 'on', true);
  cid := public.ensure_client(co, jsonb_build_object(
    'phone', coalesce(nullif(l.company_phone, ''), l.phone), 'website', l.website, 'industry', l.industry,
    'employees', l.employees, 'revenue', l.revenue, 'address', l.address, 'city', l.city, 'state', l.state, 'zip', l.zip,
    'owner_id', case when public.can_sell() then auth.uid() else public.main_owner() end, 'agency_id', aid,
    'client_source', coalesce(nullif(btrim(l.lead_source), ''), 'Call Center')));
  update public.clients set agency_id = aid where id = cid and agency_id is null;
  update public.clients set description = l.about where id = cid and description = '' and l.about <> '';
  perform set_config('dialdesk.bypass', 'off', true);
  return jsonb_build_object('id', a.id, 'created', made, 'mine', a.owner_id = auth.uid(), 'agency_id', aid, 'client_id', cid,
    'owner', coalesce((select coalesce(nullif(full_name, ''), email) from public.profiles where id = a.owner_id), 'nobody'));
end $$;
revoke execute on function public.link_agency_lead(uuid, text) from anon;

-- ---------- Timesheets: credit the CSR on the Appointments sheet ----------
-- A hand-added Appointments sheet row counts for the teammate whose full name is in its CSR box
-- (unless a deal for the same company on the same day already counts).
create or replace function public.sheet_csr(p_name text) returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.profiles where lower(btrim(full_name)) = lower(btrim(p_name)) and btrim(coalesce(p_name, '')) <> ''
  order by active desc, created_at limit 1
$$;

create or replace function public.call_report(p_from timestamptz, p_to timestamptz)
returns table (caller_id uuid, day date, calls bigint, appts bigint)
language sql stable security definer set search_path = public as $$
  with c as (
    select k.caller_id, (k.created_at at time zone 'America/Chicago')::date as d, count(*) as n,
      count(*) filter (where k.status = 'appointment') as a
    from public.calls k
    where public.is_member() and k.created_at >= p_from and k.created_at < p_to and k.caller_id is not null
      and (public.is_admin() or k.caller_id = auth.uid())
    group by 1, 2),
  bk as (
    -- Booked: one per lead (or per deal made without a lead), credited to the CSR on the deal.
    select o.converted_by as caller_id, min(coalesce(l.converted_at, o.created_at)) as at
    from public.opportunities o left join public.leads l on l.id = o.lead_id
    where o.converted_by is not null and (o.deleted_at is null or o.reverted_at is not null)
    group by o.converted_by, coalesce(o.lead_id, o.id)
    union all
    select public.sheet_csr(h.csr), h.created_at
    from public.appt_history h
    where h.source = 'manual' and public.sheet_csr(h.csr) is not null
      and not exists (select 1 from public.opportunities o
        where o.converted_by is not null and (o.deleted_at is null or o.reverted_at is not null)
          and lower(btrim(coalesce(nullif(o.appt_company, ''), (select name from public.clients where id = o.client_id), ''))) = lower(btrim(h.company))
          and (coalesce(o.appt_at, o.created_at) at time zone 'America/Chicago')::date = h.appt_date)),
  v as (
    select b.caller_id, (b.at at time zone 'America/Chicago')::date as d, count(*) as a
    from bk b
    where public.is_member() and b.at >= p_from and b.at < p_to and b.caller_id is not null
      and (public.is_admin() or b.caller_id = auth.uid())
    group by 1, 2)
  select coalesce(c.caller_id, v.caller_id), coalesce(c.d, v.d), coalesce(c.n, 0), coalesce(c.a, 0) + coalesce(v.a, 0)
  from c full join v on c.caller_id = v.caller_id and c.d = v.d
$$;

create or replace function public.appt_pay_report(p_from date, p_to date)
returns table (caller_id uuid, day date, showed bigint)
language sql stable security definer set search_path = public as $$
  select x.caller_id, x.d, count(*)
  from (select o.converted_by as caller_id, (coalesce(o.appt_at, o.appt_showed_at) at time zone 'America/Chicago')::date as d
          from public.opportunities o
         where public.is_member() and o.appt_showed and o.converted_by is not null
           and (o.deleted_at is null or o.reverted_at is not null)
           and (public.is_admin() or o.converted_by = auth.uid())
        union all
        select public.sheet_csr(h.csr), h.appt_date
          from public.appt_history h
         where public.is_member() and h.source = 'manual' and h.qualified and h.appt_date is not null
           and public.sheet_csr(h.csr) is not null
           and (public.is_admin() or public.sheet_csr(h.csr) = auth.uid())
           and not exists (select 1 from public.opportunities o
             where o.converted_by is not null and o.appt_showed and (o.deleted_at is null or o.reverted_at is not null)
               and lower(btrim(coalesce(nullif(o.appt_company, ''), (select name from public.clients where id = o.client_id), ''))) = lower(btrim(h.company))
               and (coalesce(o.appt_at, o.appt_showed_at) at time zone 'America/Chicago')::date = h.appt_date)) x
  where x.d between p_from and p_to
  group by 1, 2
$$;
revoke execute on function public.call_report(timestamptz, timestamptz) from anon;
revoke execute on function public.appt_pay_report(date, date) from anon;
revoke execute on function public.sheet_csr(text) from anon;


-- =====================================================================
-- The Ark version 32: callers keep seeing the leads they booked
--   * A caller can see (not edit) a converted lead they booked (leads.converted_by = them), even if the
--     lead is now assigned to someone else, plus its calls, notes and history. On the Leads page these show
--     under the Appointment Set filter.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

create or replace function public.sees_lead(p_lead uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.leads l where l.id = p_lead and l.deleted_at is null
    and (l.owner_id = auth.uid() or (l.status = 'converted' and l.converted_by = auth.uid())))
$$;
revoke execute on function public.sees_lead(uuid) from anon;

drop policy if exists "read leads" on public.leads;
create policy "read leads" on public.leads for select to authenticated
  using (public.is_admin() or (public.can_sell() and deleted_at is null)
    or (public.is_member() and deleted_at is null
      and (owner_id = auth.uid() or (status = 'converted' and converted_by = auth.uid()))));

drop policy if exists "read calls" on public.calls;
create policy "read calls" on public.calls for select to authenticated
  using (public.can_sell() or (public.is_member() and (caller_id = auth.uid() or public.sees_lead(calls.lead_id))));

drop policy if exists "read notes" on public.lead_notes;
create policy "read notes" on public.lead_notes for select to authenticated
  using (public.can_sell() or (public.is_member() and public.sees_lead(lead_notes.lead_id)));

drop policy if exists "read history" on public.change_log;
create policy "read history" on public.change_log for select to authenticated
  using (public.can_sell() or (public.is_member() and table_name = 'leads' and public.sees_lead(change_log.row_id)));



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

