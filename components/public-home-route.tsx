import type { Locale } from '@/lib/domain';
import { publicCatalogue } from '@/lib/public-catalogue';
import { catalogueOffset } from '@/lib/public-routes';
import { homepageCopy, pageMetadata, siteSchema } from '@/lib/seo';
import Qitta from './qitta';
import { StructuredData } from './structured-data';

type SearchParams = Record<string, string | string[] | undefined>;
export type HomeRouteProps = { searchParams: Promise<SearchParams> };

export async function homeMetadata(locale: Locale, searchParams: Promise<SearchParams>) {
  const params = await searchParams;
  return pageMetadata('/', locale, homepageCopy[locale], {
    index:
      params.auth === undefined &&
      params.workspace === undefined &&
      params.application === undefined,
  });
}

export async function PublicHomeRoute({
  locale,
  searchParams,
}: HomeRouteProps & { locale: Locale }) {
  const offset = catalogueOffset((await searchParams).offset);
  const catalogue = await publicCatalogue(offset);
  return (
    <>
      <StructuredData entries={siteSchema(locale)} />
      <Qitta catalogue={catalogue} offset={offset} />
    </>
  );
}
