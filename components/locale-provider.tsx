'use client';
import { createContext, useContext, type ReactNode } from 'react';
import type { Locale } from '@/lib/domain';

const InitialLocale = createContext<Locale | undefined>(undefined);

export function LocaleProvider({ locale, children }: { locale?: Locale; children: ReactNode }) {
  return <InitialLocale.Provider value={locale}>{children}</InitialLocale.Provider>;
}

export function useInitialLocale() {
  return useContext(InitialLocale);
}
