// 410 Gone for clinics that have permanently closed.
//
// A closed clinic's page is not built any more (clinics_public leaves it out),
// so its old URL would be a plain 404: "we don't know this address". That is
// the wrong answer for a page Google has indexed and other sites link to. 410
// says "it was here and it is gone for good", which gets it dropped from
// search results sooner and stops the recrawls. The body is a real page that
// names the clinic and links to the area it was in, so a person who followed
// an old link still has somewhere to go.
//
// Why not a redirect to the city page: a redirect tells a search engine the
// clinic's page MOVED there. It didn't, and Google treats that kind of
// redirect as a soft 404 anyway.
//
// How it works: let the static site answer first. Only when that answer is a
// 404 do we look the slug up in /closed-clinics.json (built from Supabase at
// build time, see src/lib/closed.js). So a live clinic page costs nothing
// extra, and this file can never take one down.
//
// Fails open: if anything here goes wrong the visitor gets the ordinary 404.

let mapPromise = null;

function loadMap(env, requestUrl) {
  if (!mapPromise) {
    mapPromise = env.ASSETS.fetch(new URL('/closed-clinics.json', requestUrl))
      .then((r) => (r.ok ? r.json() : {}))
      .catch(() => {
        mapPromise = null; // retry on the next request
        return {};
      });
  }
  return mapPromise;
}

const setText = (text) => ({ element: (el) => { el.setInnerContent(text); } });

export async function onRequest(context) {
  const { request, env, next } = context;
  const res = await next();
  if (res.status !== 404) return res;

  try {
    const url = new URL(request.url);
    const m = url.pathname.match(/^\/clinic\/([a-z0-9-]+)\/?$/);
    if (!m) return res;

    const map = await loadMap(env, url);
    const hit = Object.prototype.hasOwnProperty.call(map, m[1]) ? map[m[1]] : null;
    if (!hit) return res;

    const headers = {
      'Content-Type': 'text/html; charset=utf-8',
      'X-Robots-Tag': 'noindex',
      'Cache-Control': 'public, max-age=3600',
    };
    const page = await env.ASSETS.fetch(new URL('/clinic-closed/', url));
    if (!page.ok) {
      return new Response('This clinic has permanently closed.', {
        status: 410,
        headers: { ...headers, 'Content-Type': 'text/plain; charset=utf-8' },
      });
    }
    const filled = new HTMLRewriter()
      .on('[data-closed-name]', setText(hit.name))
      .on('[data-closed-detail]', setText(hit.city ? `${hit.name} in ${hit.city}` : hit.name))
      .on('a[data-closed-area]', {
        element(el) {
          el.setAttribute('href', hit.areaHref);
          el.setInnerContent(`other pain clinics in ${hit.areaLabel}`);
        },
      })
      .transform(page);
    return new Response(filled.body, { status: 410, headers });
  } catch (e) {
    return res; // fail open
  }
}
