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
