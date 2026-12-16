import type { MouseEvent } from 'react';
import type { Locale } from './domain.ts';

export const siteOrigin = 'https://qitta.ae';
export const publicLocales = ['en', 'ar'] as const;
export const alternateLocale = (locale: Locale) => (locale === 'en' ? 'ar' : 'en');
export const localizedPath = (path: string, locale: Locale) =>
  locale === 'en' ? path : '/ar' + (path === '/' ? '' : path);
export const publicUrl = (path: string, locale: Locale) => siteOrigin + localizedPath(path, locale);
export const catPath = (id: string) => '/cats/' + encodeURIComponent(id);

export function alternatesFor(path: string) {
  return {
    en: publicUrl(path, 'en'),
    ar: publicUrl(path, 'ar'),
    'x-default': publicUrl(path, 'en'),
  };
}

export function primaryClick(event: MouseEvent<HTMLAnchorElement>) {
  return (
    !event.defaultPrevented &&
    event.button === 0 &&
    !event.metaKey &&
    !event.ctrlKey &&
    !event.shiftKey &&
    !event.altKey
  );
}

// Keep the crawler's next page in sync with the public catalogue RPC's page size.
export const cataloguePageSize = 12;
export function catalogueOffset(offset: string | string[] | undefined) {
  if (typeof offset !== 'string' || !/^\d{1,6}$/.test(offset)) return 0;
  const value = Number(offset);
  return value % cataloguePageSize === 0 ? value : 0;
}

export function catalogueHref(locale: Locale, offset = 0) {
  return localizedPath('/', locale) + (offset ? '?offset=' + offset : '') + '#browse';
}
