export const securityHeaders = {
  'Strict-Transport-Security': 'max-age=31536000',
  'X-Frame-Options': 'DENY',
  'X-Content-Type-Options': 'nosniff',
  'Referrer-Policy': 'strict-origin-when-cross-origin',
  'Permissions-Policy': 'camera=(), microphone=(), geolocation=()',
};

export function createScriptNonce() {
  return btoa(String.fromCharCode(...crypto.getRandomValues(new Uint8Array(18))));
}

const turnstile = 'https://challenges.cloudflare.com';

export function contentSecurityPolicy(nonce: string, backend: string | undefined, dev = false) {
  let storage = '';
  let realtime = '';
  try {
    const url = new URL(backend || '');
    if (url.protocol === 'https:' || (dev && url.protocol === 'http:')) {
      storage = ' ' + url.origin;
      realtime = ' ' + url.origin.replace(/^http/, 'ws');
    }
  } catch {}
  return [
    "default-src 'none'",
    `script-src 'self' 'nonce-${nonce}' 'strict-dynamic' ${turnstile}${dev ? " 'unsafe-eval'" : ''}`,
    "style-src 'self' 'unsafe-inline'",
    `img-src 'self' data: blob:${storage}`,
    "font-src 'self'",
    `media-src 'self' blob:${storage}`,
    `connect-src 'self'${storage}${realtime} ${turnstile}${dev ? ' ws: wss:' : ''}`,
    `frame-src ${turnstile}`,
    "worker-src 'self' blob:",
    "base-uri 'none'",
    "form-action 'self'",
    "object-src 'none'",
    "frame-ancestors 'none'",
  ].join('; ');
}
