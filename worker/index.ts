import { contentSecurityPolicy, createScriptNonce, securityHeaders } from '../lib/security-headers';
import handler from 'vinext/server/fetch-handler';
import { runWithConnectorBinding } from '../lib/connector-context';
import type { ConnectorBinding } from '../lib/connector-contract.mjs';
import { siteOrigin } from '../lib/public-routes';

const legacyHosts = new Set(['www.qitta.ae', 'qitta-uae.felineflint1.chatgpt.site']);

const worker = {
  async fetch(
    request: Request,
    env: Cloudflare.Env,
    ctx: ExecutionContext<{ CONNECTORS?: ConnectorBinding }>,
  ) {
    const url = new URL(request.url);
    if (
      !import.meta.env.DEV &&
      legacyHosts.has(url.hostname) &&
      ['GET', 'HEAD'].includes(request.method)
    ) {
      const canonical = new URL(siteOrigin);
      canonical.pathname = url.pathname;
      canonical.search = url.search;
      return new Response(null, {
        status: 301,
        headers: { ...securityHeaders, Location: canonical.href },
      });
    }
    let binding = ctx.props?.CONNECTORS;
    // Local preview emulates the same request-scoped capability. This branch and
    // the auxiliary service binding are absent from production builds.
    if (import.meta.env.DEV && !binding && env.CONNECTORS) {
      const preview = env.CONNECTORS;
      const expiresAt = Date.now() + 60_000;
      binding = {
        async getContext() {
          if (Date.now() >= expiresAt) return { status: 'request_context_expired' };
          return preview.getContext?.() ?? { status: 'binding_unavailable' };
        },
        async invoke(connectorId, actionName, args) {
          if (Date.now() >= expiresAt) {
            return {
              status: 'request_context_expired',
              message: 'This request has expired. Please try again.',
            };
          }
          return preview.invoke(connectorId, actionName, args);
        },
      };
    }
    const path = url.pathname;
    const page =
      !import.meta.env.DEV &&
      !/^\/(?:api|_next|images|fonts)\//.test(path) &&
      !/\.[a-z0-9]+$/i.test(path);
    const policy = page
      ? contentSecurityPolicy(createScriptNonce(), process.env.NEXT_PUBLIC_SUPABASE_URL)
      : null;
    let appRequest = request;
    if (policy) {
      const headers = new Headers(request.headers);
      headers.set('Content-Security-Policy', policy);
      appRequest = new Request(request, { headers });
    }
    const response = await runWithConnectorBinding(binding, () =>
      handler.fetch(appRequest, env, ctx),
    );
    const headers = new Headers(response.headers);
    for (const [key, value] of Object.entries(securityHeaders)) headers.set(key, value);
    if (policy && headers.get('content-type')?.startsWith('text/html')) {
      headers.set('Content-Security-Policy', policy);
      headers.set('Cache-Control', 'private, no-store');
    }
    return new Response(response.body, {
      status: response.status,
      statusText: response.statusText,
      headers,
    });
  },
};

export default worker;
