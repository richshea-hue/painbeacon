// Build-time map of permanently closed clinics: { "<slug>": { name, city,
// areaLabel, areaHref } }.
//
// Read by functions/clinic/_middleware.js, which answers 410 Gone for
// /clinic/<slug>/ when the slug is in here. Built inside the Astro build, like
// city-redirects.json, so the area link always points at a page this same
// build produced. See src/lib/closed.js.

import { getClosedClinics } from '../lib/closed.js';

export async function GET() {
  const map = Object.fromEntries(await getClosedClinics());
  return new Response(JSON.stringify(map), {
    headers: { 'Content-Type': 'application/json' },
  });
}
