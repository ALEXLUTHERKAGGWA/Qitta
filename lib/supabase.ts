import type { PrivacyController } from './privacy-config';
import { createClient, type SupabaseClient } from '@supabase/supabase-js';
let instance: SupabaseClient | null = null;
let config: Promise<Config> | undefined;
export interface Config {
  url: string;
  anonKey: string;
  turnstileKey: string;
  configured: boolean;
  privacy?: PrivacyController | null;
  videoMaxBytes?: number;
}
export function getConfig(): Promise<Config> {
  if (!config)
    config = fetch('/api/config')
      .then((r) => {
        if (!r.ok) throw Error('liveUnavailable');
        return r.json() as Promise<Config>;
      })
      .catch((error) => {
        config = undefined;
        throw error;
      });
  return config;
}

export async function getSupabase(): Promise<SupabaseClient | null> {
  if (instance) return instance;
  const c = await getConfig();
  if (!c.configured) return null;
  instance = createClient(c.url, c.anonKey, {
    auth: { persistSession: true, autoRefreshToken: true, detectSessionInUrl: true },
  });
  return instance;
}
export async function api(
  path: string,
  body?: unknown,
  method?: string,
  options?: { keepalive: boolean },
): Promise<any> {
  const verb = method || (body ? 'POST' : 'GET');
  const isPublic =
    verb === 'GET' && /^(?:cats(?:[/?]|$)|tails(?:\?|$)|agreement-terms$)/.test(path);
  const sb = isPublic ? null : await getSupabase();
  const session = sb ? (await sb.auth.getSession()).data.session : null;
  const r = await fetch('/api/' + path, {
    method: verb,
    keepalive: options?.keepalive,
    headers: {
      'Content-Type': 'application/json',
      ...(session ? { Authorization: 'Bearer ' + session.access_token } : {}),
    },
    ...(body ? { body: JSON.stringify(body) } : {}),
  });
  const data: any = await r.json();
  if (!r.ok) {
    const error = new Error(data.error || 'error') as Error & {
      details?: string[];
      status: number;
    };
    error.details = data.details;
    error.status = r.status;
    throw error;
  }
  return data;
}
