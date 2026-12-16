'use client';
import { date } from '@/lib/domain';
import { catPath, localizedPath } from '@/lib/public-routes';
import { api } from '@/lib/supabase';
import { useState } from 'react';
import { useBusy, useQitta } from './context';
export function HappyTails({ catId }: { catId?: string }) {
  const { t, locale, demo } = useQitta();
  const run = useBusy();
  const [items, setItems] = useState<any[]>([]),
    [loaded, setLoaded] = useState(false),
    [more, setMore] = useState(true),
    [busy, setBusy] = useState(false);
  async function load() {
    setBusy(true);
    try {
      if (demo) {
        setLoaded(true);
        setMore(false);
        return;
      }
      const last = items.at(-1);
      const query = new URLSearchParams();
      if (catId) query.set('cat', catId);
      if (last) {
        query.set('before_at', last.created_at);
        query.set('before_id', last.id);
      }
      const result = await api('tails?' + query);
      setItems((old) => [...old, ...result.happy_tails]);
      setMore(result.has_more);
      setLoaded(true);
    } finally {
      setBusy(false);
    }
  }
  return (
    <section className="container happy-tails" id={catId ? undefined : 'happy-tails'}>
      <div className="section-heading">
        <h2>{t.happyTailsTitle}</h2>
        <p>{t.happyTailsIntro}</p>
      </div>
      <div className="tail-grid">
        {items.map((item) => (
          <article className="panel" key={item.id}>
            {item.photo && <img src={item.photo} alt={t.happyTailsTitle} loading="lazy" />}
            <h3>{locale === 'ar' ? item.cat_name_ar || item.cat_name : item.cat_name}</h3>
            <p>{item.body}</p>
            <small>{date(item.created_at, locale)}</small>
            <a href={localizedPath(catPath(item.cat_id), locale)}>{t.more}</a>
          </article>
        ))}
      </div>
      {loaded && !items.length && <p>{t.noTails}</p>}
      {more && (
        <button className="button button-outline" disabled={busy} onClick={() => run(load)}>
          {busy ? t.wait : loaded ? t.loadMoreTails : t.readHappyTails}
        </button>
      )}
    </section>
  );
}
