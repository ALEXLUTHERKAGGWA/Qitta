import type { Metadata } from 'next';
import ar from '@/locales/ar';
import en from '@/locales/en';
import { ageText, type Cat, type Locale } from './domain';
import { alternatesFor, catPath, publicUrl, siteOrigin } from './public-routes';

export const homepageCopy = {
  en: {
    title: 'Adopt a Rescue Cat in the UAE',
    description:
      'Meet rescued cats looking for homes across the UAE. Verified rescuers, vet records checked, no sales and no breeders.',
  },
  ar: {
    title: 'تبنّي قطط مُنقَذة في الإمارات',
    description:
      'تعرّف على قطط مُنقَذة تبحث عن بيت في الإمارات. مُنقِذون موثَّقون وسجلات بيطرية مُراجَعة، بلا بيع وبلا مُربّين.',
  },
};
const brand = (locale: Locale) => (locale === 'ar' ? 'قطة' : 'Qitta');

export const shareImage = {
  url: siteOrigin + '/images/qitta-share.jpg',
  width: 1200,
  height: 630,
  alt: 'Qitta rescue cat adoption in the UAE',
};

export function pageMetadata(
  path: string,
  locale: Locale,
  copy: { title: string; description: string },
  options: {
    index?: boolean;
    article?: boolean;
    image?: { url: string; alt?: string; width?: number; height?: number };
  } = {},
): Metadata {
  const title = copy.title + ' | ' + brand(locale);
  const { description } = copy;
  const url = publicUrl(path, locale);
  const image = options.image || shareImage;
  return {
    title,
    description,
    alternates: { canonical: url, languages: alternatesFor(path) },
    ...(options.index === false ? { robots: { index: false, follow: true } } : {}),
    openGraph: {
      title,
      description,
      url,
      siteName: brand(locale),
      type: options.article ? 'article' : 'website',
      locale: locale + '_AE',
      alternateLocale: locale === 'ar' ? 'en_AE' : 'ar_AE',
      images: [image],
    },
    twitter: { card: 'summary_large_image', title, description, images: [image] },
  };
}

export function catCopy(cat: Cat, locale: Locale) {
  const t = locale === 'ar' ? ar : en;
  const name = locale === 'ar' ? cat.name_ar || cat.name : cat.name;
  const age = ageText(cat.dob, locale, t.ageUnits);
  const area = t.emirates[cat.emirate];
  const sex = locale === 'ar' ? (cat.sex === 'male' ? 'ذكر' : 'أنثى') : cat.sex;
  const title =
    cat.status === 'adopted'
      ? locale === 'ar'
        ? name + ' وجد بيتًا'
        : name + ' found a home'
      : locale === 'ar'
        ? 'تبنّي ' + name + '، ' + sex + '، ' + age + ' في ' + area
        : 'Adopt ' +
          name +
          ', ' +
          age.replace(
            /^(\d+) (years?|months?)$/,
            (_, n, unit) => n + '-' + unit.replace(/s$/, '') + '-old',
          ) +
          ' ' +
          sex +
          ' cat in ' +
          area;
  const story =
    (locale === 'ar' ? cat.story_ar || cat.story_en : cat.story_en || cat.story_ar) || '';
  const description = (
    name +
    ' · ' +
    age +
    ' · ' +
    sex +
    ' · ' +
    area +
    '. ' +
    story.split(/\r?\n/)[0]
  )
    .trim()
    .replace(/\s+/g, ' ');
  const chars = Array.from(description);
  return {
    name,
    title,
    description: chars.length > 155 ? chars.slice(0, 154).join('') + '…' : description,
  };
}

export function catPhoto(cat: Cat, locale: Locale) {
  const photo = cat.photos[0];
  if (!photo?.url) return;
  try {
    const url = new URL(photo.url, siteOrigin);
    if (!['https:', 'http:'].includes(url.protocol)) return;
    return {
      url: url.href,
      alt: locale === 'ar' ? photo.alt_ar || cat.name_ar || cat.name : photo.alt_en || cat.name,
    };
  } catch {}
}

const orgId = siteOrigin + '/#organization';
export function siteSchema(locale: Locale) {
  return [
    {
      '@type': 'Organization',
      '@id': orgId,
      name: 'Qitta',
      alternateName: 'قطة',
      url: siteOrigin + '/',
      logo: siteOrigin + '/brand/qitta-tab-cat.png',
    },
    {
      '@type': 'WebSite',
      '@id': publicUrl('/', locale) + '#website',
      name: brand(locale),
      alternateName: brand(locale === 'ar' ? 'en' : 'ar'),
      url: publicUrl('/', locale),
      inLanguage: locale,
      publisher: { '@id': orgId },
    },
  ];
}

export function breadcrumbs(locale: Locale, crumbs: { label: string; path: string }[]) {
  return {
    '@type': 'BreadcrumbList',
    itemListElement: [{ label: locale === 'ar' ? 'الرئيسية' : 'Home', path: '/' }, ...crumbs].map(
      ({ label, path }, i) => ({
        '@type': 'ListItem',
        position: i + 1,
        name: label,
        item: publicUrl(path, locale),
      }),
    ),
  };
}

export function articleSchema(path: string, locale: Locale, title: string, description: string) {
  return {
    '@type': 'Article',
    headline: title,
    description,
    image: shareImage.url,
    inLanguage: locale,
    url: publicUrl(path, locale),
    mainEntityOfPage: publicUrl(path, locale),
    datePublished: '2026-11-30T19:49:27+04:00',
    author: { '@type': 'Organization', name: 'Qitta', url: siteOrigin + '/' },
    publisher: {
      '@type': 'Organization',
      '@id': orgId,
      name: 'Qitta',
      logo: siteOrigin + '/brand/qitta-tab-cat.png',
    },
  };
}

export function catSchema(cat: Cat, locale: Locale) {
  const { name, description } = catCopy(cat, locale);
  const path = catPath(cat.id);
  const image = catPhoto(cat, locale);
  return [
    {
      '@type': 'WebPage',
      name,
      url: publicUrl(path, locale),
      inLanguage: locale,
      description,
      ...(image
        ? {
            primaryImageOfPage: {
              '@type': 'ImageObject',
              contentUrl: image.url,
              caption: image.alt,
            },
          }
        : {}),
    },
    breadcrumbs(locale, [{ label: name, path }]),
  ];
}
