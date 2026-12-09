-- =====================================================================
-- The Ark version 33: part payments on invoices
--   * deal_invoices.collected = how much of the invoice has been received so far.
--     Blank (null) on older invoices means: the full amount once it has a paid date, otherwise $0.
--   * Finances > Closed Deals lets finance people edit Invoice #, Amount, Collected, Paid Date
--     and Due Date right in the list.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================

alter table public.deal_invoices add column if not exists collected numeric(14,2);
alter table public.deal_invoices drop constraint if exists deal_invoices_collected_ok;
alter table public.deal_invoices add constraint deal_invoices_collected_ok check (collected is null or collected >= 0);

notify pgrst, 'reload schema';

select 'The Ark version 33 is ready (part payments on invoices)' as result;
