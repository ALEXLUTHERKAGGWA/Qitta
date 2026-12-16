import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { validateAction } from '../lib/validation.ts';
import { seedCats } from '../lib/seed.ts';
import { ageText, validPhone, normalizePhone } from '../lib/domain.ts';
import en from '../locales/en.ts';
import ar from '../locales/ar.ts';
import { pdfText } from './support/pdf-text.ts';
test('strict server settings reject strings, null and missing boolean', () => {
  for (const coming_soon of ['false', 0, null, undefined])
    assert.throws(() =>
      validateAction({
        action: 'set_settings',
        settings: {
          min_age_weeks: 16,
          health_valid_days: 30,
          recheck_days: 183,
          fee_cap: 750,
          application_cap: 3,
          waiting_days: 60,
          coming_soon,
        },
      }),
    );
});
test('server listing validation rejects enums, impossible dates, long text and nonboolean health flags', () => {
  const base = { action: 'save_listing', cat: structuredClone(seedCats[0]), review: true };
  base.cat.photos = base.cat.photos.map((p) => ({
    ...p,
    url: 'https://project.supabase.co/photo.webp',
  }));
  assert(validateAction(base));
  for (const edit of [
    (c: any) => (c.sex = 'other'),
    (c: any) => (c.dob = '2026-02-30'),
    (c: any) => (c.name = 'x'.repeat(101)),
    (c: any) => (c.health.neutered = 'true'),
    (c: any) => (c.emirate = 'london'),
    (c: any) => (c.health.microchip = '123'),
  ]) {
    const c = structuredClone(base);
    edit(c.cat);
    assert.throws(() => validateAction(c));
  }
});
test('caller actor fields are never forwarded and unknown actions fail', () => {
  assert.deepEqual(validateAction({ action: 'set_locale', locale: 'ar', actor_id: 'malicious' }), {
    action: 'set_locale',
    locale: 'ar',
  });
  assert.throws(() => validateAction({ action: 'not_real' }));
});
test('00971 mobile normalisation and English singular ages work', () => {
  assert(validPhone('00971501234567'));
  assert.equal(normalizePhone('00971501234567'), '+971501234567');
  const now = new Date('2026-11-05T08:00:00Z');
  assert.equal(ageText('2025-11-05', 'en', en.ageUnits, now), '1 year');
  assert.equal(ageText('2026-10-05', 'en', en.ageUnits, now), '1 month');
  assert(ageText('2026-09-05', 'ar', ar.ageUnits, now));
});
test('both PDF languages embed the shipped font and preserve Arabic or Cyrillic signatures', async () => {
  const { agreementFont } = await import('../lib/generated/agreement-font.ts');
  assert(
    Buffer.from(agreementFont, 'base64').equals(
      readFileSync(new URL('../public/fonts/AgreementArabic.ttf', import.meta.url)),
    ),
  );
  const { agreementPdf } = await import('../lib/agreement.ts');
  const app: any = {
    id: '20000000-0000-4000-8000-000000000001',
    agreement: {
      id: '30000000-0000-4000-8000-000000000001',
      name: 'محمد Алекс',
      at: '2026-11-05T08:00:00Z',
      version: 2,
      clauses: ['I will keep this cat indoors.'],
    },
  };
  for (const locale of ['en', 'ar'] as const) {
    const text = pdfText((await agreementPdf(app, 'Miso', locale)).output());
    assert(text.includes('Алекс'));
    assert(/[\u0600-\u06ff\ufb50-\ufeff]/.test(text));
  }
});

test('meeting payload preserves the time field sent by the actual form', () => {
  const payload = {
    action: 'schedule',
    id: '20000000-0000-4000-8000-000000000001',
    time: '2026-12-01T08:00:00.000Z',
    kind: 'meet',
  };
  assert.equal(validateAction(payload).time, payload.time);
});
test('Realtime messages newer than an action response retain their unread count', async () => {
  const { mergeApplication } = await import('../lib/application-state.ts');
  const base: any = { id: 'a', messages: [], unread_count: 0, last_message_no: 1, last_read_no: 1 };
  const previous = {
    ...base,
    last_message_no: 2,
    unread_count: 1,
    messages: [
      { id: 'new', message_no: 2, sender_id: 'other', text: 'Hello', created_at: '2026-11-05' },
    ],
  };
  assert.equal(mergeApplication(previous, base, 'viewer').unread_count, 1);
});
test('rescuer verification requires phone, cats in care and one proof', () => {
  const rescuer = {
    name: 'Kind Rescue',
    name_ar: '',
    kind: 'individual',
    emirates: ['dubai'],
    instagram: '',
    website: '',
    clinic: 'Partner clinic',
    whatsapp: '+971501234567',
    whatsapp_public: false,
    cats_in_care: 4,
    vet_reference: '',
    id_proof_path: '',
  };
  // No proof at all fails.
  assert.throws(() => validateAction({ action: 'save_rescuer', rescuer }));
  // Each proof route passes.
  for (const proof of [
    { instagram: 'https://instagram.com/kindrescue' },
    { website: 'https://example.org/rescue' },
    { vet_reference: 'Partner clinic, Dr A, known for two years' },
    { id_proof_path: 'user/id-proof-1.jpg' },
  ])
    assert(validateAction({ action: 'save_rescuer', rescuer: { ...rescuer, ...proof } }));
  // Phone and cats-in-care are required.
  assert.throws(() =>
    validateAction({
      action: 'save_rescuer',
      rescuer: { ...rescuer, instagram: 'https://instagram.com/x', whatsapp: '' },
    }),
  );
  assert.throws(() =>
    validateAction({
      action: 'save_rescuer',
      rescuer: { ...rescuer, instagram: 'https://instagram.com/x', cats_in_care: -1 },
    }),
  );
});
