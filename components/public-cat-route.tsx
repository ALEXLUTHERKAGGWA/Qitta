import { notFound } from 'next/navigation';
import type { Locale } from '@/lib/domain';
import { publicCat } from '@/lib/public-cat';
import { publicCatalogue } from '@/lib/public-catalogue';
import { catPath, catalogueHref } from '@/lib/public-routes';
import { catCopy, catPhoto, catSchema, pageMetadata } from '@/lib/seo';
import ar from '@/locales/ar';
import en from '@/locales/en';
import Qitta from './qitta';
import { StructuredData } from './structured-data';

export type CatRouteProps = { params: Promise<{ id: string }> };

export async function catMetadata(locale: Locale, params: CatRouteProps['params']) {
  const { id } = await params;
  const result = await publicCat(id).catch(() => null);
  if (!result?.cat) return { robots: { index: false, follow: true } };
  const { cat, demo } = result;
  return pageMetadata(catPath(cat.id), locale, catCopy(cat, locale), {
    index: !demo && cat.status !== 'adopted',
    image: catPhoto(cat, locale),
  });
}

export async function PublicCatRoute({ locale, params }: CatRouteProps & { locale: Locale }) {
  const { id } = await params;
  const result = await publicCat(id).catch(() => null);
  if (!result) {
    const t = locale === 'ar' ? ar : en;
    return (
      <Qitta routePath={catPath(id)}>
        <main className="container editorial-page">
          <h1>{t.liveUnavailable}</h1>
          <a className="button" href={catalogueHref(locale)}>
            {t.find}
          </a>
        </main>
      </Qitta>
    );
  }
  if (!result.cat) notFound();

  const catalogue = result.cat.status === 'adopted' ? await publicCatalogue() : null;
  return (
    <>
      {!result.demo && <StructuredData entries={catSchema(result.cat, locale)} />}
      <Qitta routePath={catPath(result.cat.id)} initialListing={result} catalogue={catalogue} />
    </>
  );
}
