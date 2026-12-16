'use client';
import type { Cat } from '@/lib/domain';
import { date } from '@/lib/domain';
import { api } from '@/lib/supabase';
import { useEffect, useState } from 'react';
import { Check, Empty, useBusy, useQitta } from './context';
export function ListingQueue() {
  const { t, state } = useQitta();
  const candidates = state.cats.filter(
    (c) => c.pending_update || ['in_review', 'paused', 'coming_soon'].includes(c.status),
  );
  const ids = new Set(candidates.map((c) => c.id));
  return (
    <>
      <h2>{t.listingQueue}</h2>
      {candidates.length ? (
        candidates
          .filter((c) => !c.bonded_id || !ids.has(c.bonded_id) || c.id < c.bonded_id)
          .map((c) => <ReviewCat key={c.id} cat={c} />)
      ) : (
        <Empty title={t.emptyQueue} />
      )}
    </>
  );
}
export function ReviewCat({ cat }: { cat: Cat }) {
  const { t, state, act, notify } = useQitta();
  const run = useBusy();
  const [reviewed, setReviewed] = useState(false);
  const pair = state.cats.find((c) => c.id === cat.bonded_id);
  const cats = [cat, ...(pair ? [pair] : [])];
  const revisions = Object.fromEntries(
    cats.filter((c) => c.pending_update).map((c) => [c.id, c.pending_update!.revision]),
  );
  const revision = JSON.stringify(revisions);
  useEffect(() => setReviewed(false), [revision]);
  return (
    <section className="panel">
      <p>{t.bondedReview}</p>
      {cats.map((c) => (
        <ReviewRecord key={c.id + String(c.pending_update?.revision)} cat={c} />
      ))}
      <Check
        label={t.verifyDocs}
        checked={reviewed}
        onChange={(e) => setReviewed(e.target.checked)}
      />
      <button
        className="button"
        disabled={!reviewed || (!!cat.bonded_id && !pair)}
        onClick={() =>
          run(async () => {
            await act('publish', { id: cat.id, reviewed, revisions });
            notify(t.success);
          })
        }
      >
        {t.verifyPublish}
      </button>
      {state.settings.coming_soon && cat.ready_from && (
        <button
          className="button button-outline"
          disabled={!reviewed}
          onClick={() =>
            run(async () => {
              await act('coming_soon', { id: cat.id, reviewed, revisions });
              notify(t.success);
            })
          }
        >
          {t.coming_soon}
        </button>
      )}
    </section>
  );
}
function ReviewRecord({ cat: original }: { cat: Cat }) {
  const { t, locale, demo, notify } = useQitta();
  const run = useBusy();
  const [docs, setDocs] = useState<string[]>([]);
  const c = original.pending_update
    ? { ...original, ...original.pending_update.data, health: original.pending_update.health }
    : original;
  return (
    <article>
      <h3>{locale === 'ar' ? c.name_ar || c.name : c.name}</h3>
      {original.pending_update && <p className="info-note">{t.pendingRecordReview}</p>}
      <div className="review-gallery">
        {c.photos.map((p, i) => (
          <img
            key={i}
            src={p.url}
            alt={locale === 'ar' ? p.alt_ar || p.alt_en : p.alt_en || p.alt_ar}
            loading="lazy"
          />
        ))}
      </div>
      {c.video_url && <video controls src={c.video_url} />}
      <p>
        {t.fee}: AED {c.fee} · {t.emirates[c.emirate]} · {c.area} · {t[c.sex]}
      </p>
      <p>
        {t.types[c.type as keyof typeof t.types] || c.type} · {c.colour} · {date(c.dob, locale)}
      </p>
      <p>{c.tags.map((k) => (t as any)[k] || k).join(' · ')}</p>
      <p dir="ltr">{c.story_en}</p>
      <p dir="rtl">{c.story_ar}</p>
      <p>{c.medical_en}</p>
      <p dir="rtl">{c.medical_ar}</p>
      <dl>
        {Object.entries(c.health)
          .filter(([k]) => !['passport_path', 'certificate_path', 'verified_at'].includes(k))
          .map(([k, v]) => (
            <div key={k}>
              <dt>{(t as any)[k] || k}</dt>
              <dd>{Array.isArray(v) ? v.join(' · ') : String(v)}</dd>
            </div>
          ))}
      </dl>
      <button
        className="button button-outline"
        onClick={() =>
          run(async () => {
            if (demo) {
              notify(t.noDocsDemo);
              return;
            }
            setDocs(
              (await api('documents', { id: c.id, pending: !!original.pending_update })).urls,
            );
          })
        }
      >
        {t.viewDocs}
      </button>
      {docs.map((url, i) => (
        <a key={i} href={url} target="_blank" rel="noreferrer">
          {i === 0 ? t.passport : t.certificate}
        </a>
      ))}
    </article>
  );
}
