import { publicDataClient, publicLaunchReady } from './public-catalogue';
import { infoPaths } from './public-pages';
import { alternatesFor, catPath, publicLocales, publicUrl } from './public-routes';

interface ListingEntry {
  id: string;
  last_modified: string;
}

const rpcPageSize = 2000;
const sitemapUrlLimit = 50_000;
const listingLimit = Math.floor(sitemapUrlLimit / publicLocales.length) - infoPaths.length;

export async function sitemapListings() {
  if (!publicLaunchReady()) return [];
  const client = publicDataClient();
  if (!client) return [];
  const entries: ListingEntry[] = [];
  const signal = AbortSignal.timeout(5000);
  let afterId: string | null = null;
  while (entries.length < listingLimit) {
    const { data, error } = await client
      .rpc('qitta_sitemap', { after_id: afterId })
      .abortSignal(signal);
    if (error || !Array.isArray(data)) throw new Error('liveUnavailable');
    entries.push(...(data as ListingEntry[]));
    if (data.length < rpcPageSize) break;
    const last = entries.at(-1)?.id;
    if (!last || last === afterId) throw new Error('liveUnavailable');
    afterId = last;
  }
  return entries.slice(0, listingLimit);
}

const escapeXml = (value: string) =>
  value.replace(
    /[&<>"']/g,
    (char) =>
      ({
        '&': '&amp;',
        '<': '&lt;',
        '>': '&gt;',
        '"': '&quot;',
        "'": '&apos;',
      })[char]!,
  );

export function sitemapXml(listings: ListingEntry[]) {
  const pages = [
    ...infoPaths.map((path) => ({ path, date: undefined })),
    ...listings.map((cat) => ({ path: catPath(cat.id), date: new Date(cat.last_modified) })),
  ];
  const entries = pages.flatMap(({ path, date }) => {
    const links = Object.entries(alternatesFor(path))
      .map(
        ([lang, url]) =>
          '<xhtml:link rel="alternate" hreflang="' + lang + '" href="' + escapeXml(url) + '"/>',
      )
      .join('');
    const lastmod =
      date && Number.isFinite(date.getTime())
        ? '<lastmod>' + date.toISOString() + '</lastmod>'
        : '';
    return publicLocales.map(
      (locale) =>
        '<url><loc>' + escapeXml(publicUrl(path, locale)) + '</loc>' + lastmod + links + '</url>',
    );
  });
  return [
    '<?xml version="1.0" encoding="UTF-8"?>',
    '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">',
    ...entries,
    '</urlset>',
  ].join('\n');
}
