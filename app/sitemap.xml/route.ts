import { sitemapListings, sitemapXml } from '@/lib/sitemap';

export const dynamic = 'force-dynamic';

export async function GET() {
  const listings = await sitemapListings().catch(() => null);
  // Leave the public information pages discoverable during a catalogue outage.
  return new Response(sitemapXml(listings ?? []), {
    headers: {
      'Content-Type': 'application/xml; charset=utf-8',
      'Cache-Control': listings ? 'public, max-age=0, s-maxage=900' : 'no-store',
    },
  });
}
