'use client';
import type { AdopterProfile, Application, Cat, Locale, Role, Settings } from '@/lib/domain';
import { errorKey } from '@/lib/errors';
import type { Rescuer } from '@/lib/seed';
import type { Dictionary } from '@/locales/en';
import { PawPrint, X } from 'lucide-react';
import { createContext, useContext, useEffect, useRef } from 'react';
export interface Session {
  id: string;
  role: Role;
  name: string;
  email_verified: boolean;
  deleting?: boolean;
}
export interface Report {
  id: string;
  target_id: string;
  target_type: string;
  reason: string;
  resolved: boolean;
}
export interface Store {
  happy_tails?: { id: string; cat_id: string; body: string; photo?: string; created_at: string }[];
  catalogue?: { cats: Cat[]; next_offset: number | null };
  stats?: { listed: number; adopted: number; avg: number | null; emirates: Record<string, number> };
  cats: Cat[];
  rescuers: Rescuer[];
  apps: Application[];
  profile: AdopterProfile | null;
  settings: Settings;
  saved: string[];
  reports: Report[];
  audit: { at: string; action: string; actor: string }[];
  content: Record<string, { en: string; ar: string }>;
  checkins: {
    id: string;
    application_id: string;
    body: string;
    photo?: string;
    public: boolean;
    publication_requested?: boolean;
    moderation_status?: string;
    created_at: string;
  }[];
}
export interface AgreementTerms {
  version: number;
  en: string[];
  ar: string[];
}
export interface ContextValue {
  agreementTerms: AgreementTerms | null;
  agreementTermsError: boolean;
  loadAgreementTerms: (force?: boolean) => void;
  syncSession: () => Promise<Session | null>;
  t: Dictionary;
  locale: Locale;
  setLocale: (v: Locale) => Promise<void>;
  routePath: string;
  catalogueOffset: number;
  state: Store;
  setState: React.Dispatch<React.SetStateAction<Store>>;
  session: Session | null;
  setSession: (s: Session | null) => void;
  demo: boolean;
  loading: boolean;
  loadError: boolean;
  modal: string;
  open: (m: string, cat?: Cat) => void;
  close: () => void;
  cat: Cat | null;
  notify: (s: string) => void;
  act: (action: string, payload: Record<string, unknown>) => Promise<any>;
  selectedApp: string;
  setSelectedApp: (s: string) => void;
  page: string;
  setPage: (s: string) => void;
  refresh: () => Promise<void>;
}
export const Context = createContext<ContextValue | null>(null);
export function useQitta() {
  const c = useContext(Context);
  if (!c) throw Error('Context');
  return c;
}
export function Modal({
  children,
  wide = false,
  title,
}: {
  children: React.ReactNode;
  wide?: boolean;
  title?: string;
}) {
  const { close, t } = useQitta();
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const before = document.activeElement as HTMLElement;
    const overflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    ref.current?.focus();
    const key = (e: KeyboardEvent) => {
      if (e.key === 'Escape') close();
      if (e.key === 'Tab') {
        const nodes = ref.current?.querySelectorAll<HTMLElement>(
          'button:not([disabled]),a[href],input:not([disabled]),select,textarea,[tabindex="0"]',
        );
        if (!nodes?.length) return;
        const first = nodes[0],
          last = nodes[nodes.length - 1];
        if (e.shiftKey && document.activeElement === first) {
          e.preventDefault();
          last.focus();
        } else if (!e.shiftKey && document.activeElement === last) {
          e.preventDefault();
          first.focus();
        }
      }
    };
    document.addEventListener('keydown', key);
    return () => {
      document.body.style.overflow = overflow;
      document.removeEventListener('keydown', key);
      before?.focus();
    };
  }, [close]);
  return (
    <div
      className="overlay"
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) close();
      }}
    >
      <div
        role="dialog"
        aria-modal="true"
        aria-label={title || t.brand}
        ref={ref}
        tabIndex={-1}
        className={'modal ' + (wide ? 'modal-wide' : '')}
      >
        <button className="icon-button modal-close" aria-label={t.close} onClick={close}>
          <X size={21} />
        </button>
        {children}
      </div>
    </div>
  );
}
export function Field({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <label className="field">
      <span>{label}</span>
      {children}
    </label>
  );
}
export function Check({
  label,
  ...props
}: { label: string } & React.InputHTMLAttributes<HTMLInputElement>) {
  return (
    <label className="check">
      <input type="checkbox" {...props} />
      <span>{label}</span>
    </label>
  );
}
export function Empty({
  title,
  body,
  children,
}: {
  title: string;
  body?: string;
  children?: React.ReactNode;
}) {
  return (
    <div className="empty">
      <PawPrint size={35} strokeWidth={1.3} />
      <h3>{title}</h3>
      {body && <p>{body}</p>}
      {children}
    </div>
  );
}
export function useBusy() {
  const { notify, t } = useQitta();
  return async (fn: () => Promise<void>) => {
    try {
      await fn();
    } catch (e) {
      dispatchEvent(new Event('qitta-captcha-reset'));
      if (process.env.NODE_ENV === 'development') console.error(e);
      const key = errorKey(e);
      const message =
        typeof t[key as keyof Dictionary] === 'string'
          ? (t[key as keyof Dictionary] as string)
          : t.error;
      const details = (e as { details?: string[] })?.details;
      notify(
        message +
          (details?.length
            ? ' ' +
              details
                .map((k) =>
                  typeof t[k as keyof Dictionary] === 'string' ? t[k as keyof Dictionary] : k,
                )
                .join(' · ')
            : ''),
      );
    }
  };
}
