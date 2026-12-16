import './support/register-tsx.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import React from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { readFileSync } from 'node:fs';
const { Context } = await import('../components/context.tsx');
const { Agreement } = await import('../components/adoption-agreement.tsx');
const { ApplicationDetail, ApplicationPanel } = await import('../components/applications.tsx');
const { ReviewCat } = await import('../components/listing-review.tsx');
import en from '../locales/en.ts';
import ar from '../locales/ar.ts';
import { seedCats, seedRescuers, demoAdopter } from '../lib/seed.ts';
import { date, defaultSettings } from '../lib/domain.ts';
const terms = JSON.parse(readFileSync(new URL('../contracts/adoption-v2.json', import.meta.url)));
const app = {
  id: 'a',
  cat_id: seedCats[0].id,
  adopter_id: demoAdopter,
  status: 'approved',
  messages: [],
  profile: { full_name: 'Sample', emirate: 'dubai' },
  answers: [],
  created_at: '2026-11-05',
  unread_count: 3,
};
function render(component, locale = 'en', overrides = {}) {
  const value = {
    t: locale === 'ar' ? ar : en,
    locale,
    agreementTerms: terms,
    state: {
      cats: seedCats,
      rescuers: seedRescuers,
      apps: [app],
      checkins: [],
      content: {},
      settings: defaultSettings,
    },
    session: { id: demoAdopter, role: 'adopter' },
    act: async () => {},
    notify: () => {},
    open: () => {},
    ...overrides,
  };
  return renderToStaticMarkup(React.createElement(Context.Provider, { value }, component));
}
for (const locale of ['en', 'ar'])
  test('actual signing screen displays exact server clauses ' + locale, () => {
    const html = render(
      React.createElement(Agreement, { app, cat: { ...seedCats[0], status: 'reserved' } }),
      locale,
    );
    const clauses = [...html.matchAll(/<li>(.*?)<\/li>/g)].map((m) =>
      m[1].replaceAll('&#x27;', "'").replaceAll('&amp;', '&'),
    );
    assert.deepEqual(clauses, terms[locale]);
  });
test('missing application cat produces a friendly guard instead of crashing', () => {
  assert.doesNotThrow(() =>
    render(React.createElement(ApplicationDetail, { app }), 'en', {
      state: { cats: [], apps: [app], checkins: [], settings: defaultSettings },
    }),
  );
});
test('review screen displays proposed records and both bonded cats', () => {
  const cat = {
    ...seedCats[6],
    pending_update: {
      revision: 'r',
      data: { ...seedCats[6], story_en: 'Renewed story' },
      health: { ...seedCats[6].health, vet: 'Renewed clinic' },
    },
  };
  const html = render(React.createElement(ReviewCat, { cat }));
  assert(html.includes('Renewed clinic'));
  assert(html.includes('Renewed story'));
  assert(html.includes(seedCats[7].name));
});

test('returned agreements show their end date and keep the download button enabled', () => {
  const agreement = {
    name: 'Sample',
    at: '2026-10-12T12:00:00Z',
    ended_at: '2026-11-06T10:00:00Z',
  };
  for (const locale of ['en', 'ar']) {
    const dictionary = locale === 'en' ? en : ar;
    const props = { app: { ...app, status: 'returned', agreement }, cat: seedCats[0] };
    const returned = render(React.createElement(Agreement, props), locale);
    assert(returned.includes(dictionary.endedAgreement.split('{date}')[0]));
    assert(returned.includes(date(agreement.ended_at, locale)));
    assert(!returned.match(/<button[^>]* disabled=""/));
    const voided = render(
      React.createElement(Agreement, {
        ...props,
        app: {
          ...props.app,
          status: 'cancelled',
          agreement: { ...agreement, ended_at: null, voided_at: agreement.at },
        },
      }),
      locale,
    );
    assert(voided.match(/<button[^>]* disabled=""/));
  }
});

test('chat offers conversation reports and uses separate cancel and return length limits', () => {
  const approved = render(React.createElement(ApplicationDetail, { app }));
  assert(approved.includes(en.reportConversation));
  assert.match(approved, /<textarea[^>]*minLength="1"/i);
  const completed = render(
    React.createElement(ApplicationDetail, { app: { ...app, status: 'completed' } }),
    'ar',
    {
      session: { id: seedCats[0].rescuer_id, role: 'rescuer' },
    },
  );
  assert(completed.includes(ar.reportConversation));
  assert(completed.includes(ar.returnReason));
  assert.match(completed, /<textarea[^>]*minLength="5"/i);
});

test('a rescuer sees adopter names only on incoming applications', () => {
  const viewer = seedCats[0].rescuer_id;
  const outboundCat = seedCats.find((cat) => cat.rescuer_id !== viewer);
  const inbound = { ...app, profile: { ...app.profile, full_name: 'Incoming adopter' } };
  const outbound = {
    ...app,
    id: 'other',
    adopter_id: viewer,
    cat_id: outboundCat.id,
    profile: { ...app.profile, full_name: 'Viewer own name' },
  };
  const html = render(React.createElement(ApplicationPanel), 'en', {
    session: { id: viewer, role: 'rescuer' },
    state: { cats: seedCats, apps: [inbound, outbound] },
  });
  assert(html.includes('Incoming adopter'));
  assert(html.includes(date(outbound.created_at)));
  assert(!html.includes('Viewer own name'));
});
