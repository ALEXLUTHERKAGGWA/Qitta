import type { Metadata } from 'next';
import type { ReactNode } from 'react';
import type { Locale } from '@/lib/domain';
import { siteOrigin } from '@/lib/public-routes';
import { LocaleProvider } from './locale-provider';
import { Interactive } from './interactive';
import '@/app/globals.css';

export const siteMetadata: Metadata = {
  metadataBase: new URL(siteOrigin),
  icons: { icon: { url: '/brand/qitta-tab-cat.png', type: 'image/png', sizes: '64x64' } },
};

export function PublicRootLayout({ children, locale }: { children: ReactNode; locale: Locale }) {
  return (
    <html lang={locale} dir={locale === 'ar' ? 'rtl' : 'ltr'}>
      <body className="antialiased">
        <LocaleProvider locale={locale}>{children}</LocaleProvider>
        <Interactive />
      </body>
    </html>
  );
}
