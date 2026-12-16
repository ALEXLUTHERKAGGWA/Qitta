import assert from 'node:assert/strict';
import { test } from 'node:test';
import { liveAdoptionReady } from '../lib/site-readiness.ts';

test('connecting Supabase keeps the preview available until launch is approved', () => {
  const settings = {
    QITTA_LAUNCH_APPROVED: 'false',
    RESEND_API_KEY: 'test',
    EMAIL_FROM: 'test@example.com',
    ACCOUNT_DELETION_SECRET: 'x'.repeat(32),
    CRON_SECRET: 'x'.repeat(32),
  };
  const saved = Object.entries(settings).map(([key]) => [key, process.env[key]] as const);
  Object.assign(process.env, settings);
  const supabase = { url: 'https://example.supabase.co', key: 'test', service: 'test' };
  try {
    assert.equal(liveAdoptionReady(supabase, true), false);
    process.env.QITTA_LAUNCH_APPROVED = 'true';
    assert.equal(liveAdoptionReady(supabase, false), false);
    assert.equal(liveAdoptionReady(supabase, true), true);
  } finally {
    for (const [key, value] of saved) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  }
});
