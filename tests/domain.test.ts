import { pdfText } from './support/pdf-text.ts';
import { readFileSync } from 'node:fs';
const terms = JSON.parse(
  readFileSync(new URL('../contracts/adoption-v2.json', import.meta.url), 'utf8'),
);
import { test } from 'node:test';
import assert from 'node:assert/strict';
import {
  gate,
  travelReady,
  validPhone,
  normalizePhone,
  flaggedText,
  hideContact,
  defaultSettings,
} from '../lib/domain.ts';
import { seedCats } from '../lib/seed.ts';
import en from '../locales/en.ts';
import ar from '../locales/ar.ts';
import { scrubWebp } from '../lib/webp.ts';
test('English and Arabic have identical locale keys', () => {
  const keys = (o: object, p = ''): string[] =>
    Object.entries(o).flatMap(([k, v]) => (typeof v === 'object' ? keys(v, p + k + '.') : [p + k]));
  assert.deepEqual(keys(en).sort(), keys(ar).sort());
});
test('all sample available cats satisfy the gate', () => {
  for (const c of seedCats) assert.deepEqual(gate(c), [], c.name);
});
test('positive FIV cats are eligible, invalid chip and underage kittens are blocked', () => {
  assert.deepEqual(gate(seedCats[9]), []);
  const c = structuredClone(seedCats[0]);
  c.health.microchip = '123';
  c.dob = new Date().toISOString();
  const errors = gate(c);
  assert(errors.includes('microchip'));
  assert(errors.includes('age'));
});
test('vet-signed spay exception needs a future spay-by date', () => {
  const c = structuredClone(seedCats[0]);
  c.health.neutered = false;
  assert(gate(c).includes('neutered'));
  c.health.exception_signed = true;
  c.health.spay_by = '2099-01-01';
  assert(!gate(c).includes('neutered'));
});
test('publishing requires a recent check, while a listed cat can use the six-month window', () => {
  const c = structuredClone(seedCats[0]);
  c.health.checked_at = new Date(Date.now() - 50 * 86400000).toISOString().slice(0, 10);
  assert(gate(c).includes('check'));
  assert(!gate(c, defaultSettings, new Date(), false).includes('check'));
});
test('travel tagging requires the chip to precede rabies', () => {
  assert(travelReady(seedCats[0].health));
  assert(!travelReady({ ...seedCats[0].health, chip_date: '2099-01-01' }));
});
test('UAE mobile validation, moderation and contact masking', () => {
  assert(validPhone('050 123 4567'));
  assert.equal(normalizePhone('0501234567'), '+971501234567');
  assert(!validPhone('+97141234567'));
  assert(flaggedText('للبيع'));
  assert(flaggedText('Please pay a deposit'));
  assert(!hideContact('hello@example.com +971 50 123 4567').includes('example'));
});
test('server WebP scrubber removes EXIF and GPS metadata', () => {
  const chunk = (name: string, bytes: Uint8Array) => {
    const out = new Uint8Array(8 + bytes.length + (bytes.length % 2));
    out.set(new TextEncoder().encode(name));
    new DataView(out.buffer).setUint32(4, bytes.length, true);
    out.set(bytes, 8);
    return out;
  };
  const img = chunk('VP8 ', new Uint8Array([0, 1, 2, 3]));
  const exif = chunk('EXIF', new TextEncoder().encode('GPS SECRET'));
  const input = new Uint8Array(12 + img.length + exif.length);
  input.set(new TextEncoder().encode('RIFF'));
  new DataView(input.buffer).setUint32(4, input.length - 8, true);
  input.set(new TextEncoder().encode('WEBP'), 8);
  input.set(img, 12);
  input.set(exif, 12 + img.length);
  const out = scrubWebp(input);
  assert(!new TextDecoder().decode(out).includes('GPS'));
  assert.equal(out.length, 12 + img.length);
  assert.throws(() => scrubWebp(new Uint8Array(20)));
});
test('UAE contact phones normalize and validate without verification', async () => {
  const { normalizePhone, validPhone } = await import('../lib/domain.ts');
  assert.equal(normalizePhone('0501234567'), '+971501234567');
  assert.equal(normalizePhone('971501234567'), '+971501234567');
  assert(validPhone('+971501234567'));
  assert(!validPhone('+97141234567'));
  assert(!validPhone(''));
});
test('Dubai calendar dates match SQL around midnight and the health gate uses the same date', async () => {
  const { dubaiToday } = await import('../lib/domain.ts');
  assert.equal(dubaiToday(new Date('2026-11-03T21:00:00Z')), '2026-11-04');
  const c = structuredClone(seedCats[0]);
  c.health.booster_due = '2026-11-03';
  assert(gate(c, defaultSettings, new Date('2026-11-03T21:00:00Z'), false).includes('vaccines'));
});
test('a canvas without WebP encoding gets re-encoded as JPEG with its real MIME type', async () => {
  const { encodeCanvas } = await import('../lib/media.ts');
  const calls: string[] = [];
  const canvas = {
    width: 2,
    height: 2,
    getContext: () => ({ fillRect() {} }),
    toBlob: (done: (b: Blob) => void, type: string) => {
      calls.push(type);
      done(new Blob(['bytes'], { type: type === 'image/webp' ? 'image/png' : 'image/jpeg' }));
    },
  };
  const blob = await encodeCanvas(canvas as any);
  assert.equal(blob.type, 'image/jpeg');
  assert.deepEqual(calls, ['image/webp', 'image/jpeg']);
});
test('JPEG scrubber removes GPS/EXIF/comments, including trailing data, without changing encoded image', async () => {
  const { readFile } = await import('node:fs/promises');
  const { scrubJpeg } = await import('../lib/jpeg.ts');
  const original = new Uint8Array(
    await readFile(new URL('../public/images/cat-1.jpg', import.meta.url)),
  );
  const metadata = new TextEncoder().encode('EXIF GPS=private-location');
  const app = new Uint8Array(metadata.length + 4);
  app.set([255, 225, 0, metadata.length + 2]);
  app.set(metadata, 4);
  const dirty = new Uint8Array(original.length + app.length + 8);
  dirty.set(original.slice(0, 2));
  dirty.set(app, 2);
  dirty.set(original.slice(2), 2 + app.length);
  dirty.set(new TextEncoder().encode('GPSLEAK!'), original.length + app.length);
  assert.deepEqual(scrubJpeg(dirty), scrubJpeg(original));
  assert(!new TextDecoder().decode(scrubJpeg(dirty)).includes('private-location'));
  assert.throws(() => scrubJpeg(new Uint8Array([255, 216, 255, 225, 0, 100])));
});
test('agreement bytes and SHA are deterministic across repeated generation', async () => {
  const { agreementPdf } = await import('../lib/agreement.ts');
  const { sha256 } = await import('../lib/pdf-store.ts');
  const app: any = {
    id: '20000000-0000-4000-8000-000000000001',
    agreement: {
      id: '30000000-0000-4000-8000-000000000001',
      name: 'Sample adopter',
      at: '2026-11-03T12:00:00.000Z',
      version: 1,
      clauses: [terms.en[0], terms.en[1]],
      cats: [{ id: 'a', name: 'Miso' }],
    },
  };
  const first = new Uint8Array((await agreementPdf(app, 'Miso', 'en')).output('arraybuffer'));
  const second = new Uint8Array((await agreementPdf(app, 'Miso', 'en')).output('arraybuffer'));
  assert.equal(await sha256(first), await sha256(second));
  assert.deepEqual(first, second);
});
test('notification bodies contain the decision, time, cat and failing items with application deep links', async () => {
  const { notificationEmail } = await import('../lib/notifications.ts');
  const task = (kind: string, payload: any) => ({ id: 'test', kind, payload });
  for (const lang of ['en', 'ar'] as const) {
    const r = notificationEmail(
      task('rescuer_review', { decision: 'rejected', rescuer_name: 'Rescue Team' }),
      lang,
      'https://qitta.test',
    );
    assert(r.text.includes(lang === 'ar' ? ar.decisionRejected : en.decisionRejected));
    const m = notificationEmail(
      task('meeting', {
        cat_name: 'Miso',
        application_id: 'abc',
        at: '2026-11-04T10:00:00Z',
        meeting_kind: 'home',
      }),
      lang,
      'https://qitta.test',
    );
    assert(m.text.includes('Miso'));
    assert(m.url.includes('application=abc'));
    const h = notificationEmail(
      task('health_update', { cat_name: 'Miso', failing_items: ['vaccines'] }),
      lang,
      'https://qitta.test',
    );
    assert(h.text.includes(lang === 'ar' ? ar.vaccines : en.vaccines));
    for (const kind of ['booster', 'annual_care'])
      assert(
        notificationEmail(
          task('reminder', { cat_name: 'Miso', kind }),
          lang,
          'https://qitta.test',
        ).text.includes('Miso'),
      );
  }
});

test('contact masking preserves calendar dates but masks complete UAE phones', () => {
  const text = hideContact(
    'Meet 05-11-2026, 05/11/2026 or 05 11 2026. Call 050-123-4567 or +971 50 123 4567.',
  );
  assert(text.includes('05-11-2026'));
  assert(text.includes('05/11/2026'));
  assert(text.includes('05 11 2026'));
  assert(!text.includes('123'));
});
test('auth errors map by stable code and unrelated duplicate constraints remain diagnostic errors', async () => {
  const { errorKey, apiErrorKey } = await import('../lib/errors.ts');
  assert.equal(
    errorKey({ code: 'invalid_credentials', message: 'Invalid login credentials' }),
    'invalidCredentials',
  );
  assert.equal(errorKey({ code: 'email_not_confirmed' }), 'emailUnconfirmed');
  assert.equal(apiErrorKey('duplicate'), 'duplicate');
  assert.equal(
    apiErrorKey('duplicate key value violates unique constraint "reminder_per_cat"'),
    'error',
  );
});
test('metadata uses configured domain or current request host and has no preview fallback', async () => {
  const { appOrigin } = await import('../lib/site-origin.ts');
  assert.equal(appOrigin('https://qitta.ae/', 'preview.test', 'https'), 'https://qitta.ae');
  assert.equal(appOrigin(undefined, 'qitta.ae', 'https'), 'https://qitta.ae');
  assert.equal(appOrigin(undefined, 'localhost:3000', 'http'), 'http://localhost:3000');
  assert.equal(appOrigin(undefined, 'terminal.local:4173'), 'http://terminal.local:4173');
  assert.equal(appOrigin(undefined, null, null), undefined);
  assert.equal(appOrigin(undefined, 'evil.test/path', 'https'), undefined);
});
test('only harmless copy edits can retain verification', async () => {
  const { harmlessListingEdit } = await import('../lib/domain.ts');
  const before = structuredClone(seedCats[0]);
  const after = structuredClone(before);
  after.story_en += ' A correction.';
  assert(harmlessListingEdit(before, after));
  for (const edit of [
    (c: any) => c.fee++,
    (c: any) => (c.health.vet = 'Other vet'),
    (c: any) => c.photos.pop(),
    (c: any) => (c.story_en = 'for sale'),
  ]) {
    const c = structuredClone(after);
    edit(c);
    assert(!harmlessListingEdit(before, c));
  }
});
test('new agreement PDF includes microchips, rescuer and vet-cost fee snapshots', async () => {
  const { agreementPdf } = await import('../lib/agreement.ts');
  const app: any = {
    id: '20000000-0000-4000-8000-000000000001',
    agreement: {
      id: '30000000-0000-4000-8000-000000000001',
      name: 'Sample adopter',
      at: '2026-11-04T12:00:00.000Z',
      version: 1,
      clauses: [terms.en[4]],
      cats: [{ id: 'a', name: 'Miso', microchip: '900123456789012' }],
      rescuer: { name: 'Kind Rescue' },
      fee: 350,
    },
  };
  const pdf = pdfText((await agreementPdf(app, 'Miso', 'en')).output());
  assert(pdf.includes('900123456789012'));
  assert(pdf.includes('Kind Rescue'));
  assert(pdf.includes('350'));
  assert(pdf.includes('AED'));
});

test('successive dates are never consumed as a phone number', () => {
  assert.equal(
    hideContact('05-11-2026 05-12-2026 05 11 2026 05 12 2026'),
    '05-11-2026 05-12-2026 05 11 2026 05 12 2026',
  );
});
test('thread refresh preserves older loaded pages and newer Realtime messages', async () => {
  const { mergeApplication } = await import('../lib/application-state.ts');
  const message = (id: string, created_at: string) => ({
    id,
    created_at,
    sender_id: 'u',
    text: id,
  });
  const previous: any = {
    id: 'a',
    has_older_messages: false,
    messages: [message('1', '2026-11-01'), message('3', '2026-11-03')],
  };
  const next: any = {
    id: 'a',
    status: 'approved',
    has_older_messages: true,
    messages: [message('2', '2026-11-02')],
  };
  const merged = mergeApplication(previous, next);
  assert.deepEqual(
    merged.messages.map((m) => m.id),
    ['1', '2', '3'],
  );
  assert.equal(merged.has_older_messages, false);
  assert.equal(merged.status, 'approved');
});
