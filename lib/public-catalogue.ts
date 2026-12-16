import { createClient } from '@supabase/supabase-js';
import { cache } from 'react';
import type { Cat, Settings } from './domain';
import { privacyController } from './privacy-config';
import type { Rescuer } from './seed';
import { liveAdoptionReady, supabaseEnv } from './site-readiness';

export interface PublicCatalogue {
  cats: Cat[];
  rescuers: Rescuer[];
  next_offset: number | null;
  settings: Settings;
  content: Record<string, { en: string; ar: string }>;
}

export function publicDataClient() {
  const { url, key } = supabaseEnv();
  if (!url || !key) return null;
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
}

export function publicLaunchReady() {
  return liveAdoptionReady(supabaseEnv(), privacyController() !== null);
}

export async function readPublicCatalogue(
  offset = 0,
  signal = AbortSignal.timeout(3500),
): Promise<PublicCatalogue | null> {
  const client = publicDataClient();
  if (!client) return null;
  const result = await client.rpc('qitta_catalogue', { filters: { offset } }).abortSignal(signal);
  if (result.error) throw new Error('liveUnavailable');
  return result.data ?? null;
}

export const publicCatalogue = cache(async (offset = 0) => {
  if (!publicLaunchReady()) return null;
  return readPublicCatalogue(offset).catch(() => null);
});
