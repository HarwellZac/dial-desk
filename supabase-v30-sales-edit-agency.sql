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

select 'The Ark version 30 is ready (Lead Source, agency addresses, salespeople edit everything, deliverables, CSR credit)' as result;
