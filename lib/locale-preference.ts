import type { Locale } from './domain.ts';

export const localeCookieName = 'qitta_locale';

export function readLocale(value?: string): Locale | undefined {
  return value === 'ar' || value === 'en' ? value : undefined;
}

export function localeCookie(locale: Locale, secure: boolean) {
  return `${localeCookieName}=${locale}; Path=/; Max-Age=31536000; SameSite=Lax${secure ? '; Secure' : ''}`;
}

export function sessionLocale(
  deviceChoice: Locale | undefined,
  profileLocale: string | undefined,
): Locale {
  return deviceChoice ?? readLocale(profileLocale) ?? 'en';
}
