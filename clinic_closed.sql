-- ===========================================================================
-- PainBeacon — a clinic that has closed for good comes off the site and
-- stays off.
--
-- The case that prompted this: Omega Pain Management, PC in Knoxville, TN
-- (NPI 1003233743). Its own website reads "Permanently Closed", but its NPI is
-- still active in the federal registry, so nothing in the monthly sync would
-- ever have taken the page down. `nppes_active` only says what NPPES thinks;
-- this is what WE know.
--
-- Three columns on public.clinics:
--   closed         true = permanently closed. The row is KEPT, on purpose: a
--                  row that stays in the table is an NPI the sync already
--                  knows, so it can never be inserted again as "new".
--   closed_at      when we marked it.
--   closed_reason  one short line of evidence ("own website says ...").
--
-- How the site honors it, with no page-by-page filtering to forget:
--   clinics_public         gains a WHERE. Everything the site builds (clinic
--                          pages, state and area lists, metros, the map and
--                          its search index, rankings, the sitemap, kit links)
--                          reads this view, so a closed clinic is simply not
--                          there. A folded duplicate of a closed practice
--                          (primary_npi -> a closed row) goes with it.
--   clinics_closed_public  NEW. The few facts needed to answer an old URL
--                          honestly: /clinic/<slug>/ returns 410 Gone with a
--                          link to the area page (functions/clinic/_middleware.js).
--   hot_prospects,
--   outreach_list          gain the same filter. Nobody should be pitched a
--                          listing for a practice that no longer exists.
--
-- The NPPES sync (scripts/sync_nppes.py, v7) reads `closed`, never writes it,
-- skips closed rows entirely, and sends every PATCH with closed=is.false so
-- the database itself refuses an update to a closed row.
--
-- The view bodies below are the live definitions as read back with
-- pg_get_viewdef on 2026-12-21, plus the new WHERE / join. Column lists are
-- unchanged, so CREATE OR REPLACE is enough. security_invoker is re-asserted
-- on each because CREATE OR REPLACE VIEW drops reloptions; clinics_public MUST
-- stay OFF or the anon build key loses the table and every Cloudflare deploy
-- fails with 42501.
--
-- ORDER: run this BEFORE the code that goes with it is merged. The site build
-- tolerates either order, but the sync and build_confirm_targets.py select the
-- `closed` column and will stop with a 400 until it exists.
--
-- Idempotent: safe to run twice.
--
-- Verify afterwards:
--   select relname, reloptions from pg_class
--    where relnamespace = 'public'::regnamespace and relkind = 'v';
--   -> clinics_public and clinics_closed_public: {security_invoker=off}
--      hot_prospects and outreach_list:          {security_invoker=on}
--   select count(*) from clinics_public;          -- one fewer than before
--   select * from clinics_closed_public;          -- the Omega row
--
-- To close another clinic later (and its folded duplicates go with it):
--   update public.clinics
--      set closed = true, closed_at = now(), closed_reason = '<evidence>'
--    where npi = <npi>;
-- then trigger a Cloudflare rebuild. To reopen one: closed = false.
-- ===========================================================================

alter table public.clinics
  add column if not exists closed boolean not null default false,
  add column if not exists closed_at timestamptz,
  add column if not exists closed_reason text;

comment on column public.clinics.closed is
  'Permanently closed. Hides the clinic from clinics_public (and so the whole site); '
  'its old URL answers 410. Set by hand only: the NPPES sync never writes it and skips closed rows.';
comment on column public.clinics.closed_at is 'When the clinic was marked closed.';
comment on column public.clinics.closed_reason is 'One short line of evidence for the closure.';

alter table public.clinics drop constraint if exists clinics_closed_reason_short;
alter table public.clinics add constraint clinics_closed_reason_short
  check (closed_reason is null or char_length(closed_reason) <= 300);

-- ---------------------------------------------------------------------------
-- clinics_public: same columns, closed clinics (and their folded duplicates)
-- left out.
-- ---------------------------------------------------------------------------
create or replace view public.clinics_public as
 SELECT c.npi,
    c.enumeration_type,
    c.name,
    c.slug,
    c.address_1,
    c.address_2,
    c.city,
    c.state,
    c.postal_code,
    c.country,
    c.phone,
    c.fax,
    c.website,
    c.primary_taxonomy_code,
    c.primary_taxonomy_desc,
    c.all_taxonomy_codes,
    c.provider_credentials,
    c.services,
    c.conditions_treated,
    c.procedures_offered,
    c.accepted_insurance,
    c.aggregate_rating,
    c.review_count,
    c.profile_photo,
    c.latitude,
    c.longitude,
    c.hours,
    c.google_place_id,
    c.google_maps_uri,
    c.photo_name,
    c.listing_tier,
    c.enhanced_description,
    c.booking_url,
    c.enhanced_photos,
    c.enhanced_providers,
    c.primary_npi,
    c.zone_slug,
    c.zone_name,
    z.is_oversized,
    z.featured_monthly,
    c.enumeration_date,
    c.accepts_medicare_cms,
    c.accepts_medicare_self_reported,
    c.brand_name
   FROM clinics c
     LEFT JOIN zones z ON z.zone_slug = c.zone_slug
     LEFT JOIN clinics p ON p.npi = c.primary_npi
  WHERE NOT c.closed
    AND NOT COALESCE(p.closed, false);

alter view public.clinics_public set (security_invoker = off);

-- ---------------------------------------------------------------------------
-- clinics_closed_public: what an old URL needs, and nothing else. No phone,
-- no address, no reason: a closed practice's details are not ours to keep
-- publishing.
-- ---------------------------------------------------------------------------
create or replace view public.clinics_closed_public as
 SELECT c.slug,
    c.name,
    c.city,
    c.state,
    c.zone_slug,
    COALESCE(c.closed_at, p.closed_at) AS closed_at
   FROM clinics c
     LEFT JOIN clinics p ON p.npi = c.primary_npi
  WHERE c.slug IS NOT NULL
    AND (c.closed OR COALESCE(p.closed, false));

alter view public.clinics_closed_public set (security_invoker = off);

-- Supabase's default grants make a new public view writable by anon. This one
-- is not auto-updatable (it joins), but say what is meant anyway.
revoke all on public.clinics_closed_public from anon, authenticated;
grant select on public.clinics_closed_public to anon, authenticated;

-- ---------------------------------------------------------------------------
-- The two outreach views: same columns, closed clinics left out.
-- ---------------------------------------------------------------------------
create or replace view public.hot_prospects as
 SELECT
        CASE
            WHEN (sync_note ~~* 'moved%'::text) THEN 'A — just moved'::text
            WHEN (sync_note ~~* '%official changed%'::text) THEN 'B — new decision-maker'::text
            WHEN ((sync_note ~~* 'new from NPPES sync%'::text) AND (enumeration_date IS NOT NULL) AND (enumeration_date > (CURRENT_DATE - '1 year 6 mons'::interval))) THEN 'C — newly registered practice'::text
            WHEN (sync_note ~~* 'new from NPPES sync%'::text) THEN 'D — newly added to directory'::text
            ELSE 'E — other change'::text
        END AS priority,
    npi,
    name,
    slug,
    address_1,
    address_2,
    city,
    state,
    postal_code,
    phone,
    authorized_official_name AS contact_name,
    authorized_official_title AS contact_title,
    enumeration_date,
    sync_note,
    last_synced_at,
    (('https://painbeacon.com/clinic/'::text || slug) || '/?claim=1&src=hot'::text) AS claim_url,
    (('https://painbeacon.com/clinic/'::text || slug) || '/'::text) AS profile_url
   FROM clinics
  WHERE ((sync_note IS NOT NULL) AND (COALESCE(listing_tier, 'free'::text) = 'free'::text) AND (COALESCE(outreach_status, 'not_contacted'::text) = 'not_contacted'::text) AND COALESCE(nppes_active, true))
    AND NOT closed;

alter view public.hot_prospects set (security_invoker = on);

create or replace view public.outreach_list as
 SELECT npi,
    name,
    city,
    state,
    phone,
    website,
    authorized_official_name AS contact_name,
    authorized_official_title AS contact_title,
    primary_taxonomy_desc AS specialty,
    COALESCE(estimated_provider_count, 0) AS providers,
    COALESCE(review_count, 0) AS reviews,
    COALESCE(aggregate_rating, (0)::numeric) AS rating,
    enumeration_type,
    COALESCE(listing_tier, 'free'::text) AS listing_tier,
    COALESCE(outreach_status, 'not_contacted'::text) AS outreach_status,
    outreach_channel,
    contacted_at,
    ((('https://painbeacon.com/clinic/'::text || slug) || '/?claim=1&src='::text) || lower(state)) AS claim_url,
    (('https://painbeacon.com/clinic/'::text || slug) || '/'::text) AS profile_url
   FROM clinics
  WHERE NOT closed;

alter view public.outreach_list set (security_invoker = on);

-- ---------------------------------------------------------------------------
-- Omega Pain Management, PC — Knoxville, TN. Matched on NPI AND slug so a
-- typo in either closes nothing. The `not closed` keeps a re-run from moving
-- closed_at.
-- ---------------------------------------------------------------------------
update public.clinics
   set closed = true,
       closed_at = now(),
       closed_reason = 'Own website (omegapaindoctor.com) says "Permanently Closed"; checked 2026-12-21.'
 where npi = 1003233743
   and slug = 'tn-knoxville-omega-pain-management-pc'
   and not closed;
