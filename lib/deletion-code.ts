import { z } from 'zod';

const sessionClaim = z.object({ session_id: z.string().uuid() });

// Read this claim only after Supabase has validated the bearer token.
export function authSessionId(verifiedToken: string) {
  try {
    const encoded = verifiedToken.split('.')[1].replace(/-/g, '+').replace(/_/g, '/');
    return sessionClaim.parse(JSON.parse(atob(encoded))).session_id;
  } catch {
    throw Error('securityError');
  }
}

export function generateDeletionCode() {
  return Array.from(crypto.getRandomValues(new Uint32Array(6)), (v) => v % 10).join('');
}

export async function deletionCodeDigest(actor: string, session: string, code: string) {
  const secret = process.env.ACCOUNT_DELETION_SECRET || '';
  if (secret.length < 32) throw Error('setupNeeded');
  const encoder = new TextEncoder();
  const key = await crypto.subtle.importKey(
    'raw',
    encoder.encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const mac = await crypto.subtle.sign(
    'HMAC',
    key,
    encoder.encode(`delete:${actor}:${session}:${code}`),
  );
  return Array.from(new Uint8Array(mac), (v) => v.toString(16).padStart(2, '0')).join('');
}
