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

select 'The Ark version 32 is ready (callers see the leads they booked)' as result;
