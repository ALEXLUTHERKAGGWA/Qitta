'use client';
import { daysAgo, emirates, type Settings as AppSettings } from '@/lib/domain';
import { ArrowUpRight, Flag } from 'lucide-react';
import { useState } from 'react';
import { Check, Empty, Field, useBusy, useQitta } from './context';
export function Stats() {
  const { t, state } = useQitta();
  const completed = state.apps.filter((a) => a.status === 'completed');
  const avg = state.stats
    ? state.stats.avg
    : completed.length
      ? Math.round(
          completed.reduce(
            (s, a) =>
              s +
              daysAgo(
                state.cats.find((c) => c.id === a.cat_id)?.created_at || a.created_at,
                new Date(a.completed_at || new Date()),
              ),
            0,
          ) / completed.length,
        )
      : null;
  return (
    <>
      <h2>{t.stats}</h2>
      <div className="stats-grid">
        {[
          [
            t.listed,
            state.stats?.listed ??
              state.cats.filter((c) => ['available', 'reserved'].includes(c.status)).length,
          ],
          [
            t.adoptions,
            state.stats?.adopted ?? state.cats.filter((c) => c.status === 'adopted').length,
          ],
          [t.averageDays, avg === null ? '–' : avg],
        ].map(([label, value]) => (
          <div className="stat-card" key={label}>
            <span>{label}</span>
            <strong>{value}</strong>
          </div>
        ))}
      </div>
      <div className="panel">
        <h3>{t.byEmirate}</h3>
        {emirates.map((e) => {
          const n =
            state.stats?.emirates[e] ??
            state.cats.filter((c) => c.emirate === e && c.status === 'available').length;
          const total = state.stats
            ? Object.values(state.stats.emirates).reduce((sum, count) => sum + count, 0)
            : state.cats.length;
          return (
            <div className="stat-bar" key={e}>
              <span>{t.emirates[e]}</span>
              <div>
                <i style={{ width: (n / Math.max(total, 1)) * 100 + '%' }} />
              </div>
              <strong>{n}</strong>
            </div>
          );
        })}
      </div>
    </>
  );
}

export function SettingsPanel() {
  const { t, state, act, notify } = useQitta();
  const [s, setS] = useState(state.settings);
  const run = useBusy();
  const fields: [Exclude<keyof AppSettings, 'coming_soon'>, string, number, number][] = [
    ['min_age_weeks', t.minAge, 16, 52],
    ['health_valid_days', t.healthDays, 1, 30],
    ['recheck_days', t.recheckDays, 1, 183],
    ['fee_cap', t.feeCap, 0, 5000],
    ['application_cap', t.appCap, 1, 10],
    ['waiting_days', t.waitDays, 1, 365],
    ['media_hour_limit', t.mediaHourLimit, 9, 500],
    ['media_day_limit', t.mediaDayLimit, 9, 5000],
  ];
  return (
    <>
      <h2>{t.settings}</h2>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          run(async () => {
            await act('set_settings', { settings: s });
            notify(t.success);
          });
        }}
      >
        <div className="form-grid">
          {fields.map(([key, label, min, max]) => (
            <Field key={key} label={label}>
              <input
                type="number"
                min={min}
                max={max}
                value={s[key]}
                onChange={(e) => setS((v) => ({ ...v, [key]: +e.target.value }))}
                required
              />
            </Field>
          ))}
        </div>
        <p>{t.mediaQuotaHelp}</p>
        <Check
          label={t.comingSoon}
          checked={s.coming_soon}
          onChange={(e) => setS((v) => ({ ...v, coming_soon: e.target.checked }))}
        />
        <button className="button">
          {t.save}
          <ArrowUpRight size={16} />
        </button>
      </form>
    </>
  );
}

export function ContentPanel() {
  const { t, state, act, notify } = useQitta();
  const [key, setKey] = useState('proof');
  const initial = (k: string, lang: 'en' | 'ar') => state.content[k]?.[lang] || '';
  const [en, setEn] = useState(initial('proof', 'en'));
  const [ar, setAr] = useState(initial('proof', 'ar'));
  const run = useBusy();
  return (
    <>
      <h2>{t.cms}</h2>
      <Field label={t.guide}>
        <select
          value={key}
          onChange={(e) => {
            setKey(e.target.value);
            setEn(initial(e.target.value, 'en'));
            setAr(initial(e.target.value, 'ar'));
          }}
        >
          <option value="proof">{t.catProof}</option>
          <option value="uae">{t.uaeGuide}</option>
          {emirates.map((e) => (
            <option key={e} value={e}>
              {t.emirates[e]}
            </option>
          ))}
        </select>
      </Field>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          run(async () => {
            await act('set_content', { key, en, ar });
            notify(t.success);
          });
        }}
      >
        <Field label={t.contentEn}>
          <textarea
            dir="ltr"
            rows={9}
            required
            value={en}
            onChange={(e) => setEn(e.target.value)}
          />
        </Field>
        <Field label={t.contentAr}>
          <textarea
            dir="rtl"
            rows={9}
            required
            value={ar}
            onChange={(e) => setAr(e.target.value)}
          />
        </Field>
        <button className="button">{t.save}</button>
      </form>
    </>
  );
}

export function RescuerQueue() {
  const { t, state, act, notify, locale } = useQitta();
  const run = useBusy();
  const rs = state.rescuers.filter((r) => r.status === 'pending');
  return (
    <>
      <h2>{t.rescuerQueue}</h2>
      {rs.length ? (
        rs.map((r) => (
          <article className="panel" key={r.id}>
            <h3>{locale === 'ar' ? r.name_ar || r.name : r.name}</h3>
            <p>{r.emirates.map((e) => t.emirates[e]).join(' · ')}</p>
            <p>
              {t.clinic}: {r.clinic}
            </p>
            <p>
              {t.catsInCare}: {r.cats_in_care ?? 0}
            </p>
            {r.whatsapp && <p dir="ltr">{r.whatsapp}</p>}
            {r.vet_reference && (
              <p>
                {t.vetReference}: {r.vet_reference}
              </p>
            )}
            {r.id_proof_path && <p>{t.idProofProvided}</p>}
            {r.instagram && (
              <a href={r.instagram} target="_blank" rel="noreferrer">
                {t.instagram}
              </a>
            )}
            {r.website && (
              <a href={r.website} target="_blank" rel="noreferrer">
                {t.website}
              </a>
            )}
            <div className="button-row">
              <button
                className="button button-outline"
                onClick={() =>
                  run(async () => {
                    await act('approve_rescuer', { id: r.id, approve: false });
                    notify(t.success);
                  })
                }
              >
                {t.reject}
              </button>
              <button
                className="button"
                onClick={() =>
                  run(async () => {
                    await act('approve_rescuer', { id: r.id, approve: true });
                    notify(t.success);
                  })
                }
              >
                {t.approveRescuer}
              </button>
            </div>
          </article>
        ))
      ) : (
        <Empty title={t.emptyQueue} />
      )}
    </>
  );
}

export function Flags({ onApplication }: { onApplication: () => void }) {
  const { t, state, act, notify, locale, open, setSelectedApp } = useQitta();
  const run = useBusy();
  const flags = state.reports.filter((r) => !r.resolved);
  return (
    <>
      <h2>{t.flags}</h2>
      {flags.length ? (
        flags.map((r) => {
          const cat = state.cats.find((c) => c.id === r.target_id);
          const app = state.apps.find((a) => a.id === r.target_id);
          const rescuer = state.rescuers.find((u) => u.id === r.target_id);
          return (
            <article className="panel" key={r.id}>
              <Flag size={20} />
              <h3>
                {r.reason === 'Auto flag'
                  ? t.autoFlag
                  : r.reason === 'Identity changed after approval'
                    ? t.rescuerIdentityChanged
                    : r.reason === 'Health record check failed'
                      ? t.healthRecordFlag
                      : r.reason === 'Listing copy needs review'
                        ? t.listingCopyFlag
                        : r.reason}
              </h3>
              {cat && (
                <>
                  <p>{locale === 'ar' ? cat.name_ar : cat.name}</p>
                  <button className="button button-outline" onClick={() => open('cat', cat)}>
                    {t.viewContent}
                  </button>
                  <button
                    className="button button-outline"
                    onClick={() =>
                      run(async () => {
                        await act('pause_listing', { id: cat.id });
                        notify(t.success);
                      })
                    }
                  >
                    {t.paused}
                  </button>
                </>
              )}
              {app && (
                <>
                  <p>
                    {state.cats.find((c) => c.id === app.cat_id)?.name} · {app.profile.full_name}
                  </p>
                  <button
                    className="button button-outline"
                    onClick={() => {
                      setSelectedApp(app.id);
                      onApplication();
                    }}
                  >
                    {t.viewConversation}
                  </button>
                </>
              )}
              {rescuer && (
                <>
                  <h4>{locale === 'ar' ? rescuer.name_ar || rescuer.name : rescuer.name}</h4>
                  <p>{rescuer.clinic}</p>
                  <p>{rescuer.instagram}</p>
                  <p>{rescuer.website}</p>
                  <p dir="ltr">{rescuer.whatsapp}</p>
                  <p>{rescuer.emirates.map((e) => t.emirates[e]).join(' · ')}</p>
                  <button
                    className="button button-outline"
                    onClick={() =>
                      run(async () => {
                        await act('approve_rescuer', { id: rescuer.id, approve: false });
                        notify(t.success);
                      })
                    }
                  >
                    {t.reject}
                  </button>
                </>
              )}
              <p className="muted small">{r.target_id}</p>
              <button
                className="button button-outline"
                onClick={() =>
                  run(async () => {
                    await act('resolve', { id: r.id });
                    notify(t.success);
                  })
                }
              >
                {t.resolve}
              </button>
            </article>
          );
        })
      ) : (
        <Empty title={t.emptyQueue} />
      )}
    </>
  );
}

export function TailQueue() {
  const { t, state, act, notify } = useQitta();
  const run = useBusy();
  const posts = state.checkins.filter(
    (k) => k.publication_requested && ['pending', 'approved'].includes(k.moderation_status || ''),
  );
  return (
    <>
      <h2>{t.tailReview}</h2>
      {posts.length ? (
        posts.map((k) => (
          <article key={k.id} className="panel">
            {k.photo && <img className="tail-photo" src={k.photo} alt={k.body} />}
            <p>{k.body}</p>
            {k.public && (
              <button
                className="text-link"
                onClick={() =>
                  run(async () => {
                    await act('unpublish_tail', { id: k.id });
                    notify(t.success);
                  })
                }
              >
                {t.unpublishTail}
              </button>
            )}
            <div className="button-row">
              <button
                className="button button-outline"
                onClick={() =>
                  run(async () => {
                    await act('moderate_tail', { id: k.id, approve: false });
                    notify(t.success);
                  })
                }
              >
                {t.reject}
              </button>
              <button
                className="button"
                onClick={() =>
                  run(async () => {
                    await act('moderate_tail', { id: k.id, approve: true });
                    notify(t.success);
                  })
                }
              >
                {t.approve}
              </button>
            </div>
          </article>
        ))
      ) : (
        <Empty title={t.emptyQueue} />
      )}
    </>
  );
}
