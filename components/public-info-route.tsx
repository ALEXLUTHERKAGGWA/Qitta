import { notFound } from 'next/navigation';
import type { Locale } from '@/lib/domain';
import { privacyController } from '@/lib/privacy-config';
import { publicCatalogue, publicDataClient, publicLaunchReady } from '@/lib/public-catalogue';
import {
  adoptionGuidePath,
  guidePages,
  infoPages,
  isGuideSlug,
  isInfoSlug,
  type InfoSlug,
} from '@/lib/public-pages';
import { localizedPath, catalogueHref } from '@/lib/public-routes';
import { articleSchema, breadcrumbs, pageMetadata } from '@/lib/seo';
import ar from '@/locales/ar';
import en from '@/locales/en';
import fallbackTerms from '@/contracts/adoption-v2.json';
import { GuideContent } from './guide-content';
import { StartRescuerApplication } from './guides';
import Qitta from './qitta';
import { StructuredData } from './structured-data';

const faq = {
  en: [
    [
      'Who can apply?',
      'Applicants must be at least 18 and verify a UAE mobile number. A verified rescuer reviews the application and discusses the cat’s needs and your home with you.',
    ],
    [
      'How much does adoption cost?',
      'Each listing shows any contribution toward verified vet expenses. Check the listing for the amount and what it covers. Qitta does not process adoption payments.',
    ],
    [
      'Can I apply if I rent my home?',
      'Yes, if your tenancy and building rules allow cats. Confirm permission with your landlord or building management before applying.',
    ],
  ],
  ar: [
    [
      'من يمكنه التقدّم للتبنّي؟',
      'يجب أن يكون عمر المتقدّم 18 عامًا على الأقل وأن يتحقّق من رقم هاتف إماراتي. يراجع منقذ موثّق الطلب ويناقش معك احتياجات القطة وظروف بيتك.',
    ],
    [
      'كم يكلف التبنّي؟',
      'يوضّح كل إعلان أي مساهمة في النفقات البيطرية الموثّقة وما تغطّيه. لا تُعالج قطة مدفوعات التبنّي.',
    ],
    [
      'هل يمكنني التقدّم إذا كنت أستأجر مسكني؟',
      'نعم، إذا كان عقد الإيجار ونظام المبنى يسمحان بتربية القطط. تأكّد من الإذن لدى المالك أو إدارة المبنى قبل التقدّم.',
    ],
  ],
};

export type InfoRouteProps = { params: Promise<{ section?: string; guide?: string }> };

function resolvePage({ section, guide }: Awaited<InfoRouteProps['params']>, locale: Locale) {
  if (guide && isGuideSlug(guide)) {
    return { path: '/guides/' + guide, copy: guidePages[guide][locale], guide } as const;
  }
  if (section && isInfoSlug(section)) {
    return { path: '/' + section, copy: infoPages[section][locale], section } as const;
  }
  notFound();
}

export async function infoMetadata(locale: Locale, params: InfoRouteProps['params']) {
  const page = resolvePage(await params, locale);
  return pageMetadata(page.path, locale, page.copy, { article: !!page.guide });
}

async function currentTerms() {
  if (!publicLaunchReady()) return fallbackTerms;
  const result = await publicDataClient()
    ?.rpc('qitta_agreement_terms')
    .abortSignal(AbortSignal.timeout(3500));
  return result?.data ?? null;
}

async function InfoContent({ section, locale }: { section: InfoSlug; locale: Locale }) {
  const t = locale === 'ar' ? ar : en;
  const arabic = locale === 'ar';
  const href = (path: string) => localizedPath(path, locale);
  switch (section) {
    case 'guides':
      return (
        <ul>
          {Object.entries(guidePages).map(([slug, page]) => (
            <li key={slug}>
              <a href={href('/guides/' + slug)}>{page[locale].title}</a>
              <p>{page[locale].description}</p>
            </li>
          ))}
        </ul>
      );
    case 'rescuers':
      return (
        <>
          <p>{t.rescuerDesc}</p>
          <p>
            {arabic
              ? 'ابدأ بطلب توثيق حساب المنقذ. بعد الموافقة، أضف صورًا واضحة وقصة القطة وموقعها العام وسجلاتها البيطرية كي يراجعها فريق قطة قبل النشر.'
              : 'Apply for rescuer verification first. Once approved, add clear photos, the cat’s story, its general location and veterinary records. Qitta reviews the listing before it appears in the catalogue.'}
          </p>
          <StartRescuerApplication />
        </>
      );
    case 'privacy':
      return <GuideContent kind="privacy" t={t} locale={locale} controller={privacyController()} />;
    case 'promise': {
      const terms = await currentTerms().catch(() => null);
      return terms ? (
        <GuideContent kind="promise" t={t} locale={locale} terms={terms} />
      ) : (
        <p>{t.liveUnavailable}</p>
      );
    }
    case 'terms':
      return (
        <>
          <p>
            {arabic
              ? 'يوقّع المتبنّي والمنقذ الاتفاقية خلال إجراءات التبنّي. يعرض الطلب النسخة المعتمدة للتوقيع.'
              : 'The adopter and rescuer sign the agreement during the adoption. The application shows the version that applies to that adoption.'}
          </p>
          <p>{t.noSales}</p>
          <p>
            <a href={href('/promise')}>{t.agreementTitle}</a>
          </p>
        </>
      );
    case 'about':
      return (
        <>
          <p>
            {arabic
              ? 'قطة منصّة لتبنّي القطط المُنقَذة في الإمارات. يقدّم منقذون موثّقون القطط التي يرعونها، ويتعرّف المتبنّون إلى احتياجات كل قطة قبل تقديم الطلب.'
              : 'Qitta is a rescue-only cat adoption platform for the UAE. Verified rescuers introduce the cats in their care, and adopters can learn what each cat needs before applying.'}
          </p>
          <p>{t.noSales}</p>
          {privacyController() && (
            <p>
              <a href={href('/privacy')}>{t.dataController}</a>
            </p>
          )}
          <ul>
            <li>
              <a href={catalogueHref(locale)}>{t.find}</a>
            </li>
            <li>
              <a href={href('/rescuers')}>{t.forRescuers}</a>
            </li>
          </ul>
        </>
      );
    case 'contact': {
      const controller = privacyController();
      return (
        <>
          <h2>{arabic ? 'عن طلب التبنّي أو الإعلان' : 'Adoptions and listings'}</h2>
          <p>
            {arabic
              ? 'استخدم محادثة طلب التبنّي للسؤال عن طلب قائم. إذا لاحظت مشكلة في إعلان، افتح صفحة القطة واختر الإبلاغ.'
              : 'For an existing adoption application, use its chat to reach the rescuer. If you spot a problem with a listing, open the cat’s page and choose Report.'}
          </p>
          <h2>{t.privacy}</h2>
          <p>
            {arabic
              ? 'يمكن إدارة طلبات البيانات من قسم الحساب والخصوصية.'
              : 'Use Account & privacy for requests about your data.'}
          </p>
          {controller && (
            <p>
              <a href={'mailto:' + controller.email}>{controller.email}</a>
            </p>
          )}
          <p>
            <a href={href('/privacy')}>{t.privacy}</a>
          </p>
        </>
      );
    }
    case 'faq':
      return (
        <>
          {faq[locale].map(([question, answer]) => (
            <section key={question}>
              <h2>{question}</h2>
              <p>{answer}</p>
            </section>
          ))}
          <a href={href(adoptionGuidePath)}>{t.guide}</a>
        </>
      );
  }
}

export async function PublicInfoRoute({ locale, params }: InfoRouteProps & { locale: Locale }) {
  const page = resolvePage(await params, locale);
  const t = locale === 'ar' ? ar : en;
  const crumbs = page.guide ? [{ label: infoPages.guides[locale].title, path: '/guides' }] : [];
  const entries = [breadcrumbs(locale, [...crumbs, { label: page.copy.title, path: page.path }])];
  const catalogue = page.guide ? await publicCatalogue() : null;
  return (
    <>
      <StructuredData
        entries={
          page.guide
            ? [...entries, articleSchema(page.path, locale, page.copy.title, page.copy.description)]
            : entries
        }
      />
      <Qitta routePath={page.path}>
        <main className="container editorial-page">
          <article className="prose">
            <h1>{page.copy.title}</h1>
            {page.guide ? (
              <GuideContent
                kind={page.guide === 'adoption-checklist' ? 'uae' : 'proof'}
                t={t}
                locale={locale}
                content={catalogue?.content}
              />
            ) : (
              <InfoContent section={page.section} locale={locale} />
            )}
            <p>
              <a href={catalogueHref(locale)}>{t.find}</a>
            </p>
          </article>
        </main>
      </Qitta>
    </>
  );
}
