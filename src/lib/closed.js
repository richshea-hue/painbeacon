// Build-time access to clinics that have permanently closed.
//
// A closed clinic is not in clinics_public at all (the view filters it out —
// see clinic_closed.sql), so nothing built from getClinics() can show it: no
// profile, no place on an area or state list, no map pin, no search hit, no
// rank, no sitemap line. This loader exists for the one thing left over, the
// clinic's OLD address. /clinic/<slug>/ is in Google's index and in other
// people's links, and it should say "gone", not "not found":
//
//   closed-clinics.json  (src/pages/closed-clinics.json.js, built from here)
//     -> functions/clinic/_middleware.js answers 410 Gone for those slugs.
//
// Reads the clinics_closed_public VIEW only: slug, name, city, state, zone.
// No phone or address; a closed practice's details are not ours to keep
// publishing.

import { getClinics, displayName, stateName, stateSlug, titleCase } from './data.js';

// PostgREST's answers for "there is no such relation": the migration has not
// been run on this database yet. Same handling as listings.js.
const NO_SUCH_VIEW = new Set(['PGRST205', '42P01']);

async function fetchRows(url, key) {
  const res = await fetch(`${url.replace(/\/$/, '')}/rest/v1/clinics_closed_public?select=*`, {
    headers: { apikey: key, Authorization: `Bearer ${key}` },
  });
  if (res.ok) return await res.json();
  const body = await res.text();
  let code = '';
  try { code = JSON.parse(body).code || ''; } catch { /* not JSON */ }
  if (res.status === 404 || NO_SUCH_VIEW.has(code)) {
    console.warn(
      '[closed] clinics_closed_public does not exist on this database yet — ' +
        'building with no closed clinics. Run clinic_closed.sql to turn the flag on.'
    );
    return [];
  }
  // A permissions change or an outage. Failing is right: a build that quietly
  // forgot which clinics closed would turn their 410s back into plain 404s.
  throw new Error(`[closed] Supabase ${res.status}: ${body}`);
}

// Where to send someone who followed a link to a closed clinic: the area page
// that covered it, if that page is still being built (some other clinic is
// still open in the zone), otherwise the state hub. Pure, so it can be tested.
export function closedEntry(row, liveClinics) {
  const st = stateSlug(row.state);
  const inZone = row.zone_slug ? liveClinics.find((c) => c.zoneSlug === row.zone_slug && c.zoneUrlSlug) : null;
  const area = inZone
    ? { label: `${inZone.zoneLabel}, ${String(row.state).toUpperCase()}`, href: `/pain-clinics/${inZone.stateSlug}/${inZone.zoneUrlSlug}/` }
    : st && liveClinics.some((c) => c.stateSlug === st)
      ? { label: stateName(String(row.state).toUpperCase()), href: `/pain-clinics/${st}/` }
      : { label: 'all states', href: '/pain-clinics/' };
  return {
    name: displayName(row.name),
    city: [titleCase(row.city), String(row.state || '').toUpperCase()].filter(Boolean).join(', '),
    areaLabel: area.label,
    areaHref: area.href,
  };
}

let _cache = null;

/** Map of slug -> { name, city, areaLabel, areaHref } for every closed clinic. */
export async function getClosedClinics() {
  if (_cache) return _cache;
  const url = process.env.SUPABASE_URL;
  const key = process.env.SUPABASE_ANON_KEY || process.env.SUPABASE_SERVICE_KEY;

  // No Supabase = a laptop build on fictional sample data, which has no closures.
  const rows = url && key ? await fetchRows(url, key) : [];
  const clinics = await getClinics();
  const liveSlugs = new Set(clinics.map((c) => c.slug));

  _cache = new Map();
  for (const r of rows) {
    if (!r.slug || !r.name) continue;
    if (liveSlugs.has(r.slug)) {
      // The two views disagree. Never 410 a page this same build is publishing.
      console.warn(`[closed] "${r.slug}" is in BOTH clinics_public and clinics_closed_public — leaving its page alone.`);
      continue;
    }
    _cache.set(r.slug, closedEntry(r, clinics));
  }
  console.log(`[closed] ${_cache.size} closed clinic URL(s) will answer 410`);
  return _cache;
}
