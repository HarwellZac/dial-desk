-- =====================================================================
-- The Ark version 31 (one-off, 2026-12-03): invoices due before July 1, 2026 are paid in full
--   * Unpaid invoices due before 2026-07-01: marked paid on their due date.
--   * Closed Won deals with no invoice yet (e.g. imported from Salesforce) get one invoice for the
--     full deal amount, due on the close date:
--       - closed before 2026-07-01: paid on the close date (Paid In Full, collected)
--       - closed on/after 2026-07-01: left unpaid (still due)
--   * Every invoice added here says so in its notes, so it can be found later.
-- Safe to run more than once (deals that already have an invoice are skipped).
-- =====================================================================

update public.deal_invoices set paid_on = due_date,
  notes = case when notes = '' then '' else notes || E'\n' end || 'Marked paid in full (due before July 1, 2026).'
 where paid_on is null and due_date < date '2026-07-01';

insert into public.deal_invoices (opp_id, amount, due_date, paid_on, notes)
select o.id, o.amount, (o.closed_at at time zone 'America/Chicago')::date,
  case when (o.closed_at at time zone 'America/Chicago')::date < date '2026-07-01' then (o.closed_at at time zone 'America/Chicago')::date end,
  case when (o.closed_at at time zone 'America/Chicago')::date < date '2026-07-01'
    then 'Added automatically: full deal amount, paid in full (due before July 1, 2026).'
    else 'Added automatically: full deal amount, due on the close date.' end
  from public.opportunities o
 where o.stage = 'closed_won' and o.deleted_at is null and o.closed_at is not null and coalesce(o.amount, 0) > 0
   and not exists (select 1 from public.deal_invoices i where i.opp_id = o.id);

select (select count(*) from public.deal_invoices where paid_on is not null) as paid_invoices,
       (select count(*) from public.deal_invoices where paid_on is null) as invoices_still_due;
