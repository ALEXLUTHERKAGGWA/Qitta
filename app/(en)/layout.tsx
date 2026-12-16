import type { ReactNode } from 'react';
import { PublicRootLayout, siteMetadata } from '@/components/root-layout';

export const metadata = siteMetadata;

export default function RootLayout({ children }: { children: ReactNode }) {
  return <PublicRootLayout locale="en">{children}</PublicRootLayout>;
}
