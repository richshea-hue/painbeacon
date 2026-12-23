// node --test src/lib/closed.test.mjs
// A closed clinic's old URL answers 410 with a link onward. closedEntry picks
// that link, and it must only ever point at a page this build produced.
import test from 'node:test';
import assert from 'node:assert/strict';
import { closedEntry } from './closed.js';

const live = [
  { slug: 'a', stateSlug: 'tn', zoneSlug: 'knoxville-tn', zoneUrlSlug: 'knoxville', zoneLabel: 'Knoxville' },
  { slug: 'b', stateSlug: 'tn', zoneSlug: 'nashville-tn', zoneUrlSlug: 'nashville', zoneLabel: 'Nashville' },
];
const omega = { slug: 'tn-knoxville-omega-pain-management-pc', name: 'OMEGA PAIN MANAGEMENT, PC', city: 'KNOXVILLE', state: 'TN', zone_slug: 'knoxville-tn' };

test('links to the area page when other clinics are still open there', () => {
  assert.deepEqual(closedEntry(omega, live), {
    name: 'Omega Pain Management, PC',
    city: 'Knoxville, TN',
    areaLabel: 'Knoxville, TN',
    areaHref: '/pain-clinics/tn/knoxville/',
  });
});

test('falls back to the state hub when it was the last clinic in its area', () => {
  const e = closedEntry({ ...omega, zone_slug: 'oak-ridge-tn' }, live);
  assert.equal(e.areaHref, '/pain-clinics/tn/');
  assert.equal(e.areaLabel, 'Tennessee');
});

test('falls back to the states index when the state has no clinics left', () => {
  const e = closedEntry({ ...omega, state: 'GU', zone_slug: null }, live);
  assert.equal(e.areaHref, '/pain-clinics/');
});
