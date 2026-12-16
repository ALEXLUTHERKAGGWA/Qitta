'use client';
import { takeOAuthCat } from '@/lib/auth-return';
import { localeCookie, localeCookieName, readLocale } from '@/lib/locale-preference';
import { defaultSettings, type Cat, type Locale } from '@/lib/domain';
import type { PublicCatalogue } from '@/lib/public-catalogue';
import { catPath, localizedPath } from '@/lib/public-routes';
import { seedCats, seedRescuers } from '@/lib/seed';
import { applyPatch, mergePublicCatalogue } from '@/lib/state-patch';
import { api, getSupabase } from '@/lib/supabase';
import ar from '@/locales/ar';
import en from '@/locales/en';
import { useCallback, useEffect, useRef, useState } from 'react';
import type { AgreementTerms, Session, Store } from './context';
import { useInitialLocale } from './locale-provider';
const initial: Store = {
  cats: [],
  rescuers: [],
  apps: [],
  profile: null,
  settings: defaultSettings,
  saved: [],
  reports: [],
  audit: [],
  content: {},
  checkins: [],
};
export interface InitialListing {
  cat: Cat | null;
  rescuers: Store['rescuers'];
  demo: boolean;
}

function catalogueState(catalogue?: PublicCatalogue | null, listing?: InitialListing): Store {
  const cats = [...(catalogue?.cats ?? [])];
  const rescuers = new Map(catalogue?.rescuers.map((rescuer) => [rescuer.id, rescuer]));
  if (listing?.cat && !cats.some((cat) => cat.id === listing.cat?.id)) cats.push(listing.cat);
  for (const rescuer of listing?.rescuers ?? []) rescuers.set(rescuer.id, rescuer);
  return {
    ...initial,
    ...(catalogue
      ? {
          settings: catalogue.settings,
          content: catalogue.content,
          catalogue: { cats: catalogue.cats, next_offset: catalogue.next_offset },
        }
      : {}),
    cats,
    rescuers: [...rescuers.values()],
  };
}

export function useQittaState({
  routePath,
  catalogue,
  offset,
  initialListing,
}: {
  routePath: string;
  catalogue?: PublicCatalogue | null;
  offset: number;
  initialListing?: InitialListing;
}) {
  const locale = useInitialLocale() ?? 'en';
  const t = locale === 'ar' ? ar : en;
  const basePath = localizedPath(routePath, locale);
  const cataloguePath = 'cats' + (offset ? '?offset=' + offset : '');
  const [state, setState] = useState<Store>(() => catalogueState(catalogue, initialListing)),
    [session, setSession] = useState<Session | null>(null),
    [demo, setDemo] = useState(initialListing?.demo ?? false),
    [loading, setLoading] = useState(!catalogue && !initialListing),
    [loadError, setLoadError] = useState(false),
    [modal, setModal] = useState(''),
    [cat, setCat] = useState<Cat | null>(null),
    [toast, setToast] = useState(''),
    [selectedApp, setSelectedApp] = useState(''),
    [page, setPage] = useState('home'),
    [agreementTerms, setAgreementTerms] = useState<AgreementTerms | null>(null),
    [agreementTermsError, setAgreementTermsError] = useState(false);
  const termsRequest = useRef<Promise<AgreementTerms> | undefined>(undefined);
  const stateRef = useRef(state);
  stateRef.current = state;
  const publicState = useRef<Store>(state);
  const modalRef = useRef(modal);
  modalRef.current = modal;
  const sessionRef = useRef(session);
  sessionRef.current = session;
  const boot = useRef<
    { id: string; pending?: Promise<Session | null>; done?: Session } | undefined
  >(undefined);
  const epoch = useRef(0);
  const notify = useCallback((message: string) => setToast(message), []);
  const setLocale = useCallback(
    async (value: Locale) => {
      if (value === locale) return;
      document.cookie = localeCookie(value, location.protocol === 'https:');
      localStorage.setItem('qitta-locale', value);
      if (sessionRef.current && !sessionRef.current.deleting) {
        await api('action', { action: 'set_locale', locale: value }, 'POST', {
          keepalive: true,
        }).catch(() => notify(t.localeSyncPending));
      }
    },
    [locale, notify, t.localeSyncPending],
  );
  const loadAgreementTerms = useCallback((force = false) => {
    if (!termsRequest.current || force) {
      if (force) setAgreementTerms(null);
      setAgreementTermsError(false);
      const request: Promise<AgreementTerms> = api('agreement-terms');
      termsRequest.current = request;
      request.then(
        (terms) => {
          if (termsRequest.current === request) setAgreementTerms(terms);
        },
        () => {
          if (termsRequest.current === request) {
            termsRequest.current = undefined;
            setAgreementTermsError(true);
          }
        },
      );
    }
  }, []);
  const open = useCallback(
    (m: string, c?: Cat) => {
      setModal(m);
      if (c) setCat(c);
      else if (['auth', 'profile', 'rescuer', 'listing'].includes(m)) setCat(null);
      if (
        m === 'cat' &&
        c &&
        ['available', 'coming_soon', 'reserved', 'adopted'].includes(c.status)
      ) {
        const url = new URL(location.href);
        url.pathname = localizedPath(catPath(c.id), locale);
        url.search = '';
        url.hash = '';
        if (location.pathname !== url.pathname) history.pushState({ qittaCat: true }, '', url);
      }
    },
    [locale],
  );
  const close = useCallback(() => {
    setModal('');
    if (modalRef.current === 'cat' && history.state?.qittaCat && location.pathname !== basePath) {
      history.back();
      return;
    }
    const url = new URL(location.href);
    const legacyCat = url.searchParams.has('cat');
    url.searchParams.delete('cat');
    if (history.state?.qittaCat && url.pathname !== basePath) url.pathname = basePath;
    if (legacyCat || url.pathname !== location.pathname) history.replaceState(null, '', url);
  }, [basePath]);
  const refresh = useCallback(async () => {
    const generation = epoch.current;
    const data = await api('workspace');
    if (generation === epoch.current) setState((s) => applyPatch(s, data, sessionRef.current?.id));
  }, []);
  const syncSession = useCallback(async () => {
    const sb = await getSupabase();
    if (!sb) return null;
    const auth = (await sb.auth.getSession()).data.session;
    if (!auth) return null;
    if (boot.current?.id === auth.user.id) {
      if (boot.current.pending) return boot.current.pending;
      if (boot.current.done) return boot.current.done;
    }
    const generation = epoch.current;
    const current = {
      id: auth.user.id,
      pending: undefined as Promise<Session | null> | undefined,
      done: undefined as Session | undefined,
    };
    boot.current = current;
    current.pending = (async () => {
      try {
        const me = await api('me');
        if (generation !== epoch.current) return null;
        setSession(me.session);
        sessionRef.current = me.session;
        if (!me.session.deleting) {
          if (localStorage.getItem('qitta-auth-consent')) {
            await api('action', { action: 'consent', adult: true, consent: true });
            localStorage.removeItem('qitta-auth-consent');
          }
          await refresh();
        }
        current.done = me.session;
        return me.session;
      } catch (error) {
        if (boot.current === current) boot.current = undefined;
        throw error;
      } finally {
        current.pending = undefined;
      }
    })();
    return current.pending;
  }, [refresh]);
  useEffect(() => {
    let alive = true;
    let unsubscribe = () => {};
    (async () => {
      try {
        const incoming = new URL(location.href);
        const recovery = incoming.searchParams.get('auth') === 'recovery';
        const authReturn =
          recovery || new URLSearchParams(incoming.hash.slice(1)).has('access_token');
        const sb = await getSupabase();
        if (!alive) return;
        if (sb) {
          const sub = sb.auth.onAuthStateChange((event, sess) => {
            if (event === 'PASSWORD_RECOVERY') {
              setModal('recovery');
              return;
            }
            if (event === 'SIGNED_OUT') {
              epoch.current++;
              boot.current = undefined;
              sessionRef.current = null;
              setSession(null);
              setPage('home');
              setState(publicState.current);
            }
            if (event === 'SIGNED_IN' && sess)
              setTimeout(() => syncSession().catch(() => notify(t.error)), 0);
          });
          unsubscribe = () => sub.data.subscription.unsubscribe();
          if (recovery) setModal('recovery');
          const latest =
            routePath === '/'
              ? api(cataloguePath).then((data: PublicCatalogue) => {
                  if (!alive) return;
                  publicState.current = catalogueState(data, initialListing);
                  setState((current) => mergePublicCatalogue(current, publicState.current));
                })
              : Promise.resolve();
          await Promise.all([latest, syncSession()]);
          const u = new URL(location.href);
          // Supabase returns to the existing allowlisted home URL. Restore the UI language
          // once the client has received and stored the callback session.
          if (alive && routePath === '/' && authReturn && sessionRef.current) {
            const cookiePrefix = localeCookieName + '=';
            const preferred = readLocale(
              document.cookie
                .split(/;\s*/)
                .find((value) => value.startsWith(cookiePrefix))
                ?.slice(cookiePrefix.length),
            );
            if (preferred && preferred !== locale) {
              u.pathname = localizedPath('/', preferred);
              location.replace(u.href);
              return;
            }
          }
          if (u.searchParams.has('workspace') || u.searchParams.has('application')) {
            setPage('workspace');
            setSelectedApp(u.searchParams.get('application') || '');
          }
        } else {
          setDemo(true);
          setState({ ...initial, cats: seedCats, rescuers: seedRescuers });
        }
        const requested = new URL(location.href).searchParams.get('cat');
        const resume = sessionRef.current ? takeOAuthCat(sessionStorage) : undefined;
        const id = requested || resume;
        if (id) {
          const result = sb ? await api('cats/' + id) : { cat: seedCats.find((c) => c.id === id) };
          const match = result.cat;
          if (match) {
            setState((s) => applyPatch(s, { cats: [match], rescuers: result.rescuers }));
            if (!requested && resume) open('cat', match);
            else {
              setCat(match);
              setModal('cat');
            }
          }
        }
      } catch {
        if (alive) {
          setLoadError(true);
          notify(t.liveUnavailable);
        }
      } finally {
        if (alive) setLoading(false);
      }
    })();
    return () => {
      alive = false;
      unsubscribe();
    };
  }, []);
  useEffect(() => {
    if (!toast) return;
    const id = setTimeout(() => setToast(''), 5000);
    return () => clearTimeout(id);
  }, [toast]);
  useEffect(() => {
    const pop = () => {
      const id = location.pathname.match(/^(?:\/ar)?\/cats\/([0-9a-f-]+)$/i)?.[1];
      if (!id || location.pathname === basePath) {
        setModal('');
        return;
      }
      const found = state.cats.find((c) => c.id === id);
      if (found) {
        setCat(found);
        setModal('cat');
      }
    };
    addEventListener('popstate', pop);
    return () => removeEventListener('popstate', pop);
  }, [basePath, state.cats]);
  const refreshApplication = useCallback(async (id: string) => {
    const data = await api('application/' + id);
    if (data.application)
      setState((s) =>
        applyPatch(
          s,
          { apps: [data.application], cats: data.cats, checkins: data.checkins },
          sessionRef.current?.id,
        ),
      );
  }, []);
  useEffect(() => {
    if (demo || !session) return;
    let stop = () => {};
    let active = true;
    getSupabase().then((sb) => {
      if (!sb || !active) return;
      const ch = sb
        .channel('workspace-' + session.id)
        .on(
          'postgres_changes',
          { event: 'INSERT', schema: 'public', table: 'messages' },
          (payload) => {
            const m = payload.new as any;
            setState((s) => ({
              ...s,
              apps: s.apps.map((a) => {
                if (a.id !== m.application_id || a.messages.some((x) => x.id === m.id)) return a;
                return {
                  ...a,
                  messages: [...a.messages, m],
                  last_message_no: Math.max(a.last_message_no || 0, m.message_no || 0),
                  unread_count:
                    (a.unread_count || 0) +
                    ((a.adopter_id === session.id ||
                      s.cats.find((c) => c.id === a.cat_id)?.rescuer_id === session.id) &&
                    m.sender_id !== session.id &&
                    (m.message_no || 0) > Math.max(a.last_read_no || 0, a.last_message_no || 0)
                      ? 1
                      : 0),
                };
              }),
            }));
          },
        )
        .on(
          'postgres_changes',
          { event: '*', schema: 'public', table: 'applications' },
          (payload) => {
            const row = payload.new as any;
            if (row?.id) {
              const isKnown = stateRef.current.apps.some((app) => app.id === row.id);
              const isParticipant =
                row.adopter_id === session.id ||
                stateRef.current.cats.some(
                  (cat) => cat.id === row.cat_id && cat.rescuer_id === session.id,
                );
              if (isKnown || isParticipant) refreshApplication(row.id).catch(() => {});
            } else if ((payload.old as any)?.id)
              setState((s) => ({
                ...s,
                apps: s.apps.filter((a) => a.id !== (payload.old as any).id),
              }));
          },
        )
        .on(
          'postgres_changes',
          {
            event: '*',
            schema: 'public',
            table: 'application_reads',
            filter: 'user_id=eq.' + session.id,
          },
          (payload) => {
            const row = payload.new as any;
            if (row?.application_id) refreshApplication(row.application_id).catch(() => {});
          },
        )
        .on(
          'postgres_changes',
          { event: 'UPDATE', schema: 'public', table: 'profiles', filter: 'id=eq.' + session.id },
          () => {
            api('me')
              .then((me) => setSession(me.session))
              .catch(() => {});
          },
        )
        .subscribe();
      stop = () => {
        sb.removeChannel(ch);
      };
    });
    return () => {
      active = false;
      stop();
    };
  }, [demo, session?.id, refreshApplication]);
  async function act(action: string, p: Record<string, unknown>) {
    if (action === 'save_cat' && !session) {
      open('auth');
      return;
    }
    if (demo) throw Error('demoReadOnly');
    try {
      const result = await api('action', { action, ...p });
      if (result.patch) {
        setState((s) => applyPatch(s, result.patch, session?.id));
        if (result.patch.actor_profile)
          setSession((s) => (s ? { ...s, ...result.patch.actor_profile } : s));
      }
      return result;
    } catch (error) {
      if ((error as Error).message === 'agreementChanged') throw error;
    }
  }
  return {
    t,
    locale,
    routePath,
    catalogueOffset: offset,
    setLocale,
    state,
    setState,
    session,
    setSession,
    demo,
    loading,
    loadError,
    modal,
    open,
    close,
    cat,
    notify,
    act,
    selectedApp,
    setSelectedApp,
    page,
    setPage,
    refresh,
    syncSession,
    agreementTerms,
    agreementTermsError,
    loadAgreementTerms,
    toast,
    setToast,
  };
}
