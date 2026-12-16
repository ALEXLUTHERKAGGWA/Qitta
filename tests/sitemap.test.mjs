import assert from 'node:assert/strict';
import test from 'node:test';
import { fixture } from './support/database.mjs';
import {
  alternateLocale,
  alternatesFor,
  catalogueHref,
  catalogueOffset,
} from '../lib/public-routes.ts';

test('public links have stable localized addresses and bounded catalogue offsets', () => {
  assert.deepEqual(alternatesFor('/'), {
    en: 'https://qitta.ae/',
    ar: 'https://qitta.ae/ar',
    'x-default': 'https://qitta.ae/',
  });
  assert.equal(alternatesFor('/cats/example').ar, 'https://qitta.ae/ar/cats/example');
  assert.equal(alternateLocale('ar'), 'en');
  assert.equal(catalogueHref('ar', 24), '/ar?offset=24#browse');
  assert.equal(catalogueOffset('24'), 24);
  assert.equal(catalogueOffset('25'), 0);
  assert.equal(catalogueOffset(['24', '36']), 0);
});

test('sitemap exposes only public listing IDs and meaningful dates to anonymous callers', async () => {
  const { db, sql } = await fixture();
  const read = async (afterId = null) => {
    await db.exec('set role anon');
    try {
      return (await sql('select public.qitta_sitemap($1::uuid) as listings', [afterId])).rows[0]
        .listings;
    } finally {
      await db.exec('reset role');
    }
  };
  try {
    const before = await read();
    assert.ok(before.length > 2);
    assert.deepEqual(Object.keys(before[0]).sort(), ['id', 'last_modified']);
    assert.ok(Number.isFinite(Date.parse(before[0].last_modified)));
    assert.ok((await read(before[0].id)).every((entry) => entry.id > before[0].id));

    const [adopted, paused, changed] = before;
    const unchanged = (await sql('select updated_at from cats where id = $1', [changed.id])).rows[0]
      .updated_at;
    await sql('update cats set data = data where id = $1', [changed.id]);
    assert.deepEqual(
      (await sql('select updated_at from cats where id = $1', [changed.id])).rows[0].updated_at,
      unchanged,
    );
    await sql(
      "update cats set data = jsonb_set(data,'{story_en}',to_jsonb('Updated listing'::text)) where id = $1",
      [changed.id],
    );
    const modified = (await sql('select updated_at from cats where id = $1', [changed.id])).rows[0]
      .updated_at;
    assert.ok(new Date(modified).getTime() >= new Date(unchanged).getTime());

    await sql("update cats set status = 'adopted' where id = $1", [adopted.id]);
    await sql("update cats set status = 'paused' where id = $1", [paused.id]);
    const after = await read();
    assert.ok(after.every((entry) => entry.id !== adopted.id && entry.id !== paused.id));
  } finally {
    await db.close();
  }
});
