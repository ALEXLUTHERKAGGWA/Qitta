import { test } from 'node:test';
import assert from 'node:assert/strict';
import { rememberOAuthCat, takeOAuthCat } from '../lib/auth-return.ts';
import { localeCookie, readLocale } from '../lib/locale-preference.ts';
import { validateResourceRequest } from '../lib/validation.ts';

const id = '41000000-0000-4000-8000-000000000001';

test('Google callback restores only a valid cat ID once within the same-tab window', () => {
  const values = new Map<string, string>();
  const storage = {
    getItem: (key: string) => values.get(key) ?? null,
    setItem: (key: string, value: string) => values.set(key, value),
    removeItem: (key: string) => {
      values.delete(key);
    },
  };
  rememberOAuthCat(storage, id, 1000);
  assert.equal(takeOAuthCat(storage, 2000), id);
  assert.equal(takeOAuthCat(storage, 2000), undefined);
  rememberOAuthCat(storage, id, 1000);
  assert.equal(takeOAuthCat(storage, 1000 + 30 * 60 * 1000), undefined);
  rememberOAuthCat(storage, 'https://example.com');
  assert.equal(takeOAuthCat(storage), undefined);
});

test('the first server render accepts only a supported locale cookie', () => {
  assert.equal(readLocale('ar'), 'ar');
  assert.equal(readLocale('en'), 'en');
  assert.equal(readLocale('ar; Path=/elsewhere'), undefined);
  assert.equal(
    localeCookie('ar', true),
    'qitta_locale=ar; Path=/; Max-Age=31536000; SameSite=Lax; Secure',
  );
});

test('private resource requests require a UUID and validate the pending flag', () => {
  assert.deepEqual(validateResourceRequest({ id, pending: true }), { id, pending: true });
  for (const value of [{}, { id: 'bad' }, { id: [id] }, { id, pending: 'true' }])
    assert.throws(() => validateResourceRequest(value));
});

test('catalogue, tails and chat cursors validate malformed parameters before RPC', async () => {
  const { validateTailQuery, validatePageCursor, validateCatalogueQuery } =
    await import('../lib/validation.ts');
  assert.throws(() => validatePageCursor(new URLSearchParams({ before_id: id })));
  assert.throws(() => validateTailQuery(new URLSearchParams({ cat: 'bad' })));
  assert.throws(() =>
    validatePageCursor(new URLSearchParams({ before_at: '2026-02-31T00:00:00Z', before_id: id })),
  );
  const valid = { before_at: '2026-11-08T12:34:00+04:00', before_id: id };
  assert.deepEqual(validatePageCursor(new URLSearchParams(valid)), valid);
  assert.throws(() => validateCatalogueQuery(new URLSearchParams({ offset: '-1' })));
  assert.throws(() => validateCatalogueQuery(new URLSearchParams({ tags: 'cats,anything' })));
});

test('CSP scopes active content to nonced scripts, Supabase and Turnstile', async () => {
  const { contentSecurityPolicy, createScriptNonce, securityHeaders } =
    await import('../lib/security-headers.ts');
  const nonce = createScriptNonce();
  const policy = contentSecurityPolicy(nonce, 'https://project.supabase.co');
  const script = policy.split('; ').find((rule) => rule.startsWith('script-src'))!;
  assert(script.includes("'nonce-" + nonce + "'"));
  assert(script.includes("'strict-dynamic'"));
  assert(!script.includes("'unsafe-inline'") && !script.includes("'unsafe-eval'"));
  assert(policy.includes('wss://project.supabase.co'));
  assert(policy.includes("frame-ancestors 'none'"));
  assert.equal(securityHeaders['Strict-Transport-Security'], 'max-age=31536000');
});

test('a new browser follows the stored profile locale and an explicit device choice wins', async () => {
  const { sessionLocale } = await import('../lib/locale-preference.ts');
  assert.equal(sessionLocale(undefined, 'ar'), 'ar');
  assert.equal(sessionLocale('en', 'ar'), 'en');
  assert.equal(sessionLocale('ar', 'en'), 'ar');
  assert.equal(sessionLocale(undefined, undefined), 'en');
});

test('the health deadline email identifies a neuter exception in both languages', async () => {
  const { notificationEmail } = await import('../lib/notifications.ts');
  const { date } = await import('../lib/domain.ts');
  const task = {
    id,
    kind: 'health_reminder',
    payload: {
      cat_name: 'Miso',
      cat_name_ar: 'ميسو',
      due_at: '2026-11-19',
      failing_items: ['neutered'],
    },
  };
  for (const locale of ['en', 'ar'] as const) {
    const mail = notificationEmail(task, locale, 'https://qitta.test');
    assert(mail.text.includes(date(task.payload.due_at, locale)));
    assert(mail.text.includes(locale === 'ar' ? 'تم التعقيم' : 'Spayed / neutered'));
    assert(mail.url.includes('workspace=cats'));
  }
});

test('public catalogue and contract reads do not wait for an Auth session', async () => {
  const { api } = await import('../lib/supabase.ts');
  const calls: { path: string; token: string | null }[] = [];
  const previous = globalThis.fetch;
  globalThis.fetch = async (url, options) => {
    calls.push({ path: String(url), token: new Headers(options?.headers).get('Authorization') });
    return Response.json({});
  };
  try {
    await Promise.all([api('cats'), api('agreement-terms')]);
  } finally {
    globalThis.fetch = previous;
  }
  assert.deepEqual(calls, [
    { path: '/api/cats', token: null },
    { path: '/api/agreement-terms', token: null },
  ]);
});
