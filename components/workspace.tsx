'use client';
import { date } from '@/lib/domain';
import { api } from '@/lib/supabase';
import { applyPatch } from '@/lib/state-patch';
import {
  ArrowUpRight,
  BarChart3,
  BookOpen,
  Clock,
  FileCheck,
  Flag,
  Heart,
  MessageCircle,
  PawPrint,
  Plus,
  Settings,
  ShieldCheck,
  User,
} from 'lucide-react';
import { useEffect, useRef, useState } from 'react';
import { ContentPanel, Flags, RescuerQueue, SettingsPanel, Stats, TailQueue } from './admin-panels';
import { ApplicationPanel } from './applications';
import { Empty, useQitta } from './context';
import { ListingQueue } from './listing-review';
type QueueCursor = { before_at: string; before_id: string };
const pagedTabs = [
  'rescuerQueue',
  'listingQueue',
  'flags',
  'tails',
  'applications',
  'stats',
  'audit',
];

export default function Workspace() {
  const { t, session, state, setState, open, setPage, selectedApp, setSelectedApp, locale, demo } =
    useQitta();
  const [tab, setTab] = useState(
    selectedApp
      ? 'applications'
      : session?.role === 'admin'
        ? 'stats'
        : session?.role === 'rescuer'
          ? 'cats'
          : 'applications',
  );
  useEffect(() => {
    const u = new URL(location.href);
    setTab(
      selectedApp
        ? 'applications'
        : u.searchParams.get('workspace') ||
            (session?.role === 'admin'
              ? 'stats'
              : session?.role === 'rescuer'
                ? 'cats'
                : 'applications'),
    );
  }, [session?.role]);
  const [queueCursor, setQueueCursor] = useState<QueueCursor | null>(null);
  const [queueBusy, setQueueBusy] = useState(false);
  const [queueError, setQueueError] = useState(false);
  const queueEpoch = useRef(0);
  const queueActive = !demo && session?.role === 'admin' && pagedTabs.includes(tab);
  async function loadQueue(cursor?: QueueCursor) {
    const generation = ++queueEpoch.current;
    setQueueBusy(true);
    setQueueError(false);
    try {
      const query = new URLSearchParams({ queue: tab, ...cursor });
      const result = await api('admin-queue?' + query.toString());
      if (generation !== queueEpoch.current) return;
      setState((state) => applyPatch(state, result, session?.id));
      setQueueCursor(result.next ?? null);
    } catch {
      if (generation === queueEpoch.current) setQueueError(true);
    } finally {
      if (generation === queueEpoch.current) setQueueBusy(false);
    }
  }
  useEffect(() => {
    setQueueCursor(null);
    setQueueError(false);
    if (queueActive) void loadQueue();
    return () => {
      queueEpoch.current++;
    };
  }, [tab, queueActive, session?.id]);

  if (!session)
    return (
      <div className="container workspace">
        <Empty title={t.welcome}>
          <button className="button" onClick={() => open('auth')}>
            {t.signIn}
          </button>
        </Empty>
      </div>
    );
  const options =
    session.role === 'admin'
      ? [
          ['stats', t.stats, BarChart3],
          ['rescuerQueue', t.rescuerQueue, ShieldCheck],
          ['listingQueue', t.listingQueue, FileCheck],
          ['flags', t.flags, Flag],
          ['applications', t.applications, MessageCircle],
          ['tails', t.tailReview, Heart],
          ['settings', t.settings, Settings],
          ['cms', t.cms, BookOpen],
          ['audit', t.audit, Clock],
        ]
      : session.role === 'rescuer'
        ? [
            ['cats', t.myCats, PawPrint],
            ['applications', t.applications, MessageCircle],
            ['profile', t.forRescuers, User],
          ]
        : [
            ['applications', t.myApplications, MessageCircle],
            ['profile', t.profileTitle, User],
          ];
  return (
    <main className="container workspace">
      <div className="workspace-heading">
        <div>
          <div className="eyebrow">{session.role === 'admin' ? t.admin : t.dashboard}</div>
          <h1>{session.name}</h1>
        </div>
        <button className="button button-outline" onClick={() => setPage('home')}>
          {t.home}
          <ArrowUpRight size={16} />
        </button>
      </div>
      <div className="workspace-layout">
        <aside className="workspace-nav">
          {options.map(([key, label, Icon]) => {
            const I = Icon as typeof PawPrint;
            return (
              <button
                className={tab === key ? 'active' : ''}
                key={key as string}
                onClick={() => {
                  setTab(key as string);
                  setSelectedApp('');
                }}
              >
                <I size={18} />
                {label as string}
              </button>
            );
          })}
          <button onClick={() => open('account')}>
            <User size={18} />
            {t.account}
          </button>
        </aside>
        <section className="workspace-content">
          {demo && <div className="info-note">{t.demoReadOnly}</div>}
          {tab === 'cats' && (
            <>
              <div className="panel-title">
                <h2>{t.myCats}</h2>
                <button className="button button-small" onClick={() => open('listing')}>
                  <Plus size={17} />
                  {t.newCat}
                </button>
              </div>
              {state.rescuers.find((r) => r.id === session.id)?.status !== 'approved' ? (
                <Empty title={t.approvalPending} />
              ) : (
                <div className="listing-rows">
                  {state.cats
                    .filter((c) => c.rescuer_id === session.id)
                    .map((c) => (
                      <div className="listing-row" key={c.id}>
                        <img
                          src={c.photos[0]?.url}
                          alt={locale === 'ar' ? c.photos[0]?.alt_ar : c.photos[0]?.alt_en}
                        />
                        <div>
                          <h3>{locale === 'ar' ? c.name_ar || c.name : c.name}</h3>
                          <span className={'status-badge ' + c.status}>{t[c.status]}</span>
                          <small>{t.emirates[c.emirate]}</small>
                        </div>
                        <button
                          className="button button-outline button-small"
                          onClick={() => open('listing', c)}
                        >
                          {t.editListing}
                          <ArrowUpRight size={15} />
                        </button>
                      </div>
                    ))}
                </div>
              )}
            </>
          )}
          {tab === 'applications' && <ApplicationPanel />}
          {tab === 'profile' && (
            <Empty
              title={session.role === 'rescuer' ? t.forRescuers : t.profileTitle}
              body={t.profileDesc}
            >
              <button
                className="button"
                onClick={() => open(session.role === 'rescuer' ? 'rescuer' : 'profile')}
              >
                {t.save}
                <ArrowUpRight size={16} />
              </button>
            </Empty>
          )}
          {tab === 'stats' && <Stats />}
          {tab === 'settings' && <SettingsPanel />}
          {tab === 'cms' && <ContentPanel />}
          {tab === 'audit' && (
            <>
              <h2>{t.audit}</h2>
              {state.audit.length ? (
                <div className="audit-list">
                  {state.audit.slice(0, 80).map((l, i) => (
                    <div key={i}>
                      <Clock size={15} />
                      <span>
                        <strong>{(t as any)[l.action] || l.action}</strong>
                        <small>{l.actor}</small>
                      </span>
                      <time>{date(l.at, locale)}</time>
                    </div>
                  ))}
                </div>
              ) : (
                <Empty title={t.emptyQueue} />
              )}
            </>
          )}
          {tab === 'rescuerQueue' && <RescuerQueue />}
          {tab === 'listingQueue' && <ListingQueue />}
          {tab === 'flags' && <Flags onApplication={() => setTab('applications')} />}
          {tab === 'tails' && <TailQueue />}
          {queueActive && (
            <div className="load-more">
              {queueBusy && <p role="status">{t.loading}</p>}
              {queueError && (
                <button
                  className="button button-outline"
                  onClick={() => void loadQueue(queueCursor ?? undefined)}
                >
                  {t.retry}
                </button>
              )}
              {!queueError && queueCursor && (
                <button
                  className="button button-outline"
                  disabled={queueBusy}
                  onClick={() => void loadQueue(queueCursor)}
                >
                  {t.loadMore}
                </button>
              )}
            </div>
          )}
        </section>
      </div>
    </main>
  );
}
