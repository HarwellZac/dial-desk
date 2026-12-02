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
