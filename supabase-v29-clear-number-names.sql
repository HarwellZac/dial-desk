-- =====================================================================
-- The Ark version 29 (one-off data fix): clear contact names that are only numbers.
--   Salesforce had placeholder names like "2" "3" on 8,587 leads (no real contact).
--   They become blank, and the page shows "Unknown" for any lead with no contact name.
--   A later fill-in import can still add a real name. Edit history keeps the old values.
-- Safe to run more than once. Paste into Supabase > SQL Editor > Run.
-- =====================================================================
with u as (
  update public.leads set first_name = '', last_name = ''
   where deleted_at is null
     and btrim(first_name || last_name) <> ''
     and btrim(first_name || ' ' || last_name) ~ '^[0-9 ]+$'
  returning 1)
select count(*) as names_cleared, 'The Ark version 29 is ready (number-only names cleared)' as result from u;
