-- =====================================================================
-- The Ark version 35 (one-off records correction, 2026-12-11)
--   Every invoice that has a Paid Date gets Collected = its invoice Amount.
--   This fixes old records only. It is NOT a new rule: part payments
--   typed in later keep working as before.
--   The old Collected values are saved first in deal_invoices_v35_backup,
--   so the change can be undone (see the bottom of this file).
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

-- 1. Keep a copy of what is about to change (only the first run fills it).
create table if not exists public.deal_invoices_v35_backup (
  id uuid primary key,
  old_collected numeric(14,2),
  saved_at timestamptz not null default now()
);
alter table public.deal_invoices_v35_backup enable row level security;  -- not readable from the website
revoke all on public.deal_invoices_v35_backup from anon, authenticated;

insert into public.deal_invoices_v35_backup (id, old_collected)
select id, collected
from public.deal_invoices
where paid_on is not null
  and amount is not null
  and collected is distinct from amount
on conflict (id) do nothing;

-- 2. The correction.
update public.deal_invoices
set collected = amount
where paid_on is not null
  and amount is not null
  and collected is distinct from amount;

-- 3. Check: should say 0 invoices still to fix.
select
  (select count(*) from public.deal_invoices_v35_backup) as invoices_corrected,
  (select count(*) from public.deal_invoices
    where paid_on is not null and amount is not null
      and collected is distinct from amount) as invoices_still_to_fix;

-- ---------------------------------------------------------------------
-- To UNDO (only if needed): run these two lines on their own.
-- update public.deal_invoices d set collected = b.old_collected
--   from public.deal_invoices_v35_backup b where b.id = d.id;
-- drop table public.deal_invoices_v35_backup;
-- ---------------------------------------------------------------------
