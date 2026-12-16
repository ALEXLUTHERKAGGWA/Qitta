import { NextResponse, type NextRequest } from 'next/server';
import { contentSecurityPolicy, createScriptNonce } from './lib/security-headers';

export function proxy(request: NextRequest) {
  const nonce = createScriptNonce();
  const policy = contentSecurityPolicy(
    nonce,
    process.env.NEXT_PUBLIC_SUPABASE_URL,
    process.env.NODE_ENV === 'development',
  );
  const headers = new Headers(request.headers);
  headers.set('Content-Security-Policy', policy);
  const response = NextResponse.next({ request: { headers } });
  response.headers.set('Content-Security-Policy', policy);
  response.headers.set('Cache-Control', 'private, no-store');
  return response;
}

export const config = {
  matcher: ['/((?!api/|_next/|images/|fonts/|favicon\\.svg|.*\\.[a-z0-9]+$).*)'],
};
