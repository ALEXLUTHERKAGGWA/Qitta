/** Prefer operator configuration, otherwise the current request host, never a
 * hard-coded preview hostname. Invalid or missing hosts omit absolute metadata. */
export function appOrigin(
  configured?: string,
  host?: string | null,
  protocol?: string | null,
): string | undefined {
  if (configured) {
    try {
      const url = new URL(configured);
      if (['http:', 'https:'].includes(url.protocol)) return url.origin;
    } catch {}
  }
  if (!host || !/^([a-z0-9.-]+|\[[a-f0-9:]+\])(:\d{1,5})?$/i.test(host)) return;
  const scheme =
    protocol === 'http' || protocol === 'https'
      ? protocol
      : /^(localhost|127\.0\.0\.1|terminal\.local)(:|$)/.test(host)
        ? 'http'
        : 'https';
  return new URL(scheme + '://' + host).origin;
}
