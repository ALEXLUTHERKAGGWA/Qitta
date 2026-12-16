'use client';
import { ageMonths, ageText, daysAgo, emirates, travelReady, type Cat } from '@/lib/domain';
import {
  ArrowUpRight,
  ChevronDown,
  Clock,
  Heart,
  MapPin,
  PawPrint,
  Plus,
  Search,
  ShieldCheck,
  SlidersHorizontal,
} from 'lucide-react';
import { useEffect, useMemo, useState, type MouseEvent } from 'react';
import {
  catalogueHref,
  cataloguePageSize,
  catPath,
  localizedPath,
  primaryClick,
} from '@/lib/public-routes';
import { api } from '@/lib/supabase';
import { applyPatch } from '@/lib/state-patch';
import { Check as CheckField, Empty, Field, useQitta } from './context';

export function Browse() {
  const { t, locale, state, loading, loadError, demo, setState, notify, catalogueOffset } =
    useQitta();
  const [tab, setTab] = useState('all');
  const [emirate, setEmirate] = useState('');
  const [age, setAge] = useState('');
  const [sex, setSex] = useState('');
  const [more, setMore] = useState(false);
  const [sort, setSort] = useState('newest');
  const [special, setSpecial] = useState(false);
  const [travel, setTravel] = useState(false);
  const [withTags, setWithTags] = useState<string[]>([]);
  const [maxFee, setMaxFee] = useState(state.settings.fee_cap);
  const [limit, setLimit] = useState(8);
  const [query, setQuery] = useState('');
  useEffect(() => setMaxFee(state.settings.fee_cap), [state.settings.fee_cap]);
  useEffect(() => {
    const fn = () => setTab('saved');
    if (new URLSearchParams(location.search).get('view') === 'saved') fn();
    addEventListener('qitta-saved', fn);
    return () => removeEventListener('qitta-saved', fn);
  }, []);
  const localCats = useMemo(
    () =>
      state.cats
        .filter((c) => state.rescuers.some((r) => r.id === c.rescuer_id && r.status === 'approved'))
        .filter(
          (c) =>
            ['available', 'reserved', 'adopted'].includes(c.status) ||
            (c.status === 'coming_soon' && state.settings.coming_soon),
        )
        .filter((c) =>
          tab === 'saved'
            ? state.saved.includes(c.id)
            : c.status !== 'adopted' &&
              (tab === 'bonded'
                ? !!c.bonded_id
                : tab === 'waiting'
                  ? daysAgo(c.published_at || c.created_at) >= state.settings.waiting_days
                  : true),
        )
        .filter(
          (c) =>
            (!emirate || c.emirate === emirate) &&
            (!sex || c.sex === sex) &&
            (!age ||
              (age === 'kitten'
                ? ageMonths(c.dob) < 12
                : age === 'adult'
                  ? ageMonths(c.dob) >= 12 && ageMonths(c.dob) < 84
                  : ageMonths(c.dob) >= 84)) &&
            (!special || c.tags.includes('special')) &&
            (!travel || travelReady(c.health)) &&
            c.fee <= maxFee &&
            withTags.every((v) => c.tags.includes(v)) &&
            (!query || (c.name + ' ' + c.name_ar).toLowerCase().includes(query.toLowerCase())),
        )
        .sort((a, b) =>
          sort === 'longest'
            ? (a.published_at || a.created_at).localeCompare(b.published_at || b.created_at)
            : (daysAgo(b.published_at || b.created_at) >= state.settings.waiting_days ? 1 : 0) -
                (daysAgo(a.published_at || a.created_at) >= state.settings.waiting_days ? 1 : 0) ||
              (b.published_at || b.created_at).localeCompare(a.published_at || a.created_at),
        ),
    [state, tab, emirate, sex, age, special, travel, maxFee, withTags, sort, query],
  );
  const remote = !demo && tab !== 'saved';
  const search = new URLSearchParams();
  for (const [key, value] of Object.entries({
    tab: tab === 'all' ? '' : tab,
    emirate,
    age,
    sex,
    sort: sort === 'newest' ? '' : sort,
    special: special ? 'true' : '',
    travel: travel ? 'true' : '',
    tags: withTags.join(','),
    maxFee: maxFee < state.settings.fee_cap ? String(maxFee) : '',
    query: query.trim().slice(0, 100),
  }))
    if (value) search.set(key, value);
  const searchKey = search.toString();
  const [remotePage, setRemotePage] = useState<{
    key: string;
    cats: Cat[];
    next_offset: number | null;
  }>();
  const [searching, setSearching] = useState(false);
  const [browseError, setBrowseError] = useState(false);
  const [tryAgain, setTryAgain] = useState(0);
  const page = remotePage?.key === searchKey ? remotePage : searchKey ? undefined : state.catalogue;
  const cats = remote ? (page?.cats ?? []) : localCats;
  const pending = (remote && !page && loading) || (searching && !page);
  const failed = (loadError && !page) || browseError;
  useEffect(() => {
    setBrowseError(false);
    setSearching(false);
    if (!remote || loading || !searchKey) return;
    let active = true;
    setSearching(true);
    const timer = setTimeout(() => {
      api('cats?' + searchKey)
        .then((data) => {
          if (!active) return;
          setRemotePage({ key: searchKey, cats: data.cats, next_offset: data.next_offset });
          setState((state) => applyPatch(state, { rescuers: data.rescuers }));
        })
        .catch(() => {
          if (active) setBrowseError(true);
        })
        .finally(() => {
          if (active) setSearching(false);
        });
    }, 230);
    return () => {
      active = false;
      clearTimeout(timer);
    };
  }, [remote, loading, searchKey, tryAgain, setState]);

  async function nextPage() {
    if (searching || page?.next_offset == null) return;
    search.set('offset', String(page.next_offset));
    setSearching(true);
    try {
      const data = await api('cats?' + search.toString());
      setRemotePage({
        key: searchKey,
        cats: [
          ...cats,
          ...data.cats.filter((item: Cat) => !cats.some((cat) => cat.id === item.id)),
        ],
        next_offset: data.next_offset,
      });
      setState((state) => applyPatch(state, { rescuers: data.rescuers }));
    } catch {
      notify(t.liveUnavailable);
    } finally {
      setSearching(false);
    }
  }
  function reset() {
    setEmirate('');
    setAge('');
    setSex('');
    setSpecial(false);
    setTravel(false);
    setWithTags([]);
    setMaxFee(state.settings.fee_cap);
    setQuery('');
    setTab('all');
  }
  return (
    <section className="container browse-section" id="browse">
      <div className="section-heading browse-heading">
        <div>
          <div className="eyebrow">{t.browseEyebrow}</div>
          <h2>{tab === 'saved' ? t.savedCats : t.browseTitle}</h2>
          <p>{t.browseDesc}</p>
        </div>
        <span className="little-heart" aria-hidden="true">
          ♡
        </span>
      </div>
      <div className="browse-tabs" role="tablist">
        {[
          ['all', t.allCats],
          ['waiting', t.longWait],
          ['bonded', t.bonded],
        ].map(([key, label]) => (
          <button
            role="tab"
            aria-selected={tab === key}
            className={tab === key ? 'active' : ''}
            key={key}
            onClick={() => {
              setTab(key);
              setLimit(8);
            }}
          >
            {key === 'all' ? (
              <PawPrint size={15} />
            ) : key === 'waiting' ? (
              <Clock size={15} />
            ) : (
              <Heart size={15} />
            )}{' '}
            {label}
            {key === 'all' && demo && (
              <small>{state.cats.filter((c) => c.status === 'available').length}</small>
            )}
          </button>
        ))}
      </div>
      <div className="filter-bar">
        <label>
          <MapPin size={17} />
          <select
            aria-label={t.emirate}
            value={emirate}
            onChange={(e) => setEmirate(e.target.value)}
          >
            <option value="">{t.allEmirates}</option>
            {emirates.map((e) => (
              <option key={e} value={e}>
                {t.emirates[e]}
              </option>
            ))}
          </select>
          <ChevronDown size={14} />
        </label>
        <label>
          <PawPrint size={17} />
          <select aria-label={t.age} value={age} onChange={(e) => setAge(e.target.value)}>
            <option value="">{t.allAges}</option>
            <option value="kitten">{t.kitten}</option>
            <option value="adult">{t.adultCat}</option>
            <option value="senior">{t.senior}</option>
          </select>
          <ChevronDown size={14} />
        </label>
        <label className="sex-filter">
          <select aria-label={t.sex} value={sex} onChange={(e) => setSex(e.target.value)}>
            <option value="">
              {t.sex}: {t.anySex}
            </option>
            <option value="male">{t.male}</option>
            <option value="female">{t.female}</option>
          </select>
          <ChevronDown size={14} />
        </label>
        <button
          className={'more-filters ' + (more ? 'active' : '')}
          onClick={() => setMore(!more)}
          aria-expanded={more}
        >
          <SlidersHorizontal size={16} />
          {t.filters}
          {[special, travel, ...withTags].filter(Boolean).length > 0 && (
            <small>{[special, travel, ...withTags].filter(Boolean).length}</small>
          )}
        </button>
        <div className="filter-search">
          <Search size={16} />
          <input
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            placeholder={t.search}
            aria-label={t.search}
          />
        </div>
      </div>
      {more && (
        <div className="extended-filters">
          <div>
            <strong>{t.goodWith}</strong>
            <div className="check-row">
              {['kids', 'cats', 'dogs'].map((k) => (
                <CheckField
                  key={k}
                  label={t[k as 'kids']}
                  checked={withTags.includes(k)}
                  onChange={(e) =>
                    setWithTags(
                      e.target.checked ? [...withTags, k] : withTags.filter((v) => v !== k),
                    )
                  }
                />
              ))}
            </div>
          </div>
          <CheckField
            label={t.special}
            checked={special}
            onChange={(e) => setSpecial(e.target.checked)}
          />
          <CheckField
            label={t.travel}
            checked={travel}
            onChange={(e) => setTravel(e.target.checked)}
          />
          <Field label={t.maxFee + ': ' + maxFee}>
            <input
              type="range"
              min="0"
              max={state.settings.fee_cap}
              step="25"
              value={maxFee}
              onChange={(e) => setMaxFee(+e.target.value)}
            />
          </Field>
          <button className="text-link" onClick={reset}>
            {t.clear}
          </button>
        </div>
      )}
      <div className="results-line">
        <span aria-live="polite">
          {!pending && !failed && cats.length > 0 && (
            <>
              <strong>{cats.length}</strong> {t.showing}
            </>
          )}
        </span>
        <label>
          {t.sort}:{' '}
          <select value={sort} onChange={(e) => setSort(e.target.value)}>
            <option value="newest">{t.newest}</option>
            <option value="longest">{t.longest}</option>
          </select>
        </label>
      </div>
      {failed ? (
        <Empty title={t.liveUnavailable}>
          <button
            className="button"
            onClick={() => (loadError ? location.reload() : setTryAgain(tryAgain + 1))}
          >
            {t.retryLoad}
          </button>
        </Empty>
      ) : pending ? (
        <div className="cat-grid" aria-label={t.loading}>
          {Array.from({ length: 4 }, (_, i) => (
            <div className="skeleton-card" key={i}>
              <div />
              <span />
              <span />
            </div>
          ))}
        </div>
      ) : cats.length ? (
        <div className="cat-grid">
          {(remote ? cats : cats.slice(0, limit)).map((c) => (
            <CatCard key={c.id} cat={c} />
          ))}
        </div>
      ) : (
        <Empty
          title={tab === 'saved' ? t.noSaved : t.noCats}
          body={tab === 'saved' ? t.noSavedDesc : t.noCatsDesc}
        >
          <button className="button" onClick={reset}>
            {t.clear}
          </button>
        </Empty>
      )}
      <div className="load-more">
        {remote && !searchKey && catalogueOffset > 0 && (
          <a
            className="button button-outline"
            href={catalogueHref(locale, catalogueOffset - cataloguePageSize)}
          >
            {t.back}
          </a>
        )}
        {remote && page?.next_offset != null ? (
          searchKey ? (
            <button
              className="button button-outline"
              disabled={searching}
              onClick={() => void nextPage()}
            >
              {t.loadMore} <Plus size={16} />
            </button>
          ) : (
            <a
              className="button button-outline"
              href={catalogueHref(locale, page.next_offset)}
              aria-disabled={searching || undefined}
              onClick={(event) => {
                if (!primaryClick(event)) return;
                event.preventDefault();
                void nextPage();
              }}
            >
              {t.loadMore} <Plus size={16} />
            </a>
          )
        ) : !remote && cats.length > limit ? (
          <button className="button button-outline" onClick={() => setLimit(limit + 8)}>
            {t.loadMore} <Plus size={16} />
          </button>
        ) : cats.length > 0 ? (
          <p>
            <PawPrint size={14} /> {t.shownAll}
          </p>
        ) : null}
      </div>
    </section>
  );
}

export function CatCard({ cat: c }: { cat: Cat }) {
  const { t, locale, state, open, act, notify } = useQitta();
  const name = locale === 'ar' ? c.name_ar || c.name : c.name;
  const href = localizedPath(catPath(c.id), locale);
  function showCat(event: MouseEvent<HTMLAnchorElement>) {
    if (!primaryClick(event)) return;
    event.preventDefault();
    open('cat', c);
  }
  return (
    <article className="cat-card">
      <div className="cat-photo">
        <a
          className="cat-photo-link"
          href={href}
          onClick={showCat}
          aria-label={t.more + ' ' + name}
        >
          <img
            src={c.photos[0]?.url || '/images/cat-1.jpg'}
            alt={(locale === 'ar' ? c.photos[0]?.alt_ar : c.photos[0]?.alt_en) || name}
            loading="lazy"
            decoding="async"
          />
        </a>
        <div className="cat-photo-tags">
          {c.bonded_id ? (
            <span className="photo-tag">
              <Heart size={12} />
              {t.bondedTag}
            </span>
          ) : daysAgo(c.published_at || c.created_at) >= state.settings.waiting_days ? (
            <span className="photo-tag warm">
              <Clock size={12} />
              {t.waitingTag}
            </span>
          ) : (
            <span className="photo-tag">
              <span className="status-dot" />
              {t[c.status]}
            </span>
          )}
        </div>
        <button
          className={'save-heart ' + (state.saved.includes(c.id) ? 'is-saved' : '')}
          aria-label={state.saved.includes(c.id) ? t.unsaveCat : t.saveCat}
          aria-pressed={state.saved.includes(c.id)}
          onClick={() => act('save_cat', { id: c.id }).catch(() => notify(t.error))}
        >
          <Heart size={18} fill={state.saved.includes(c.id) ? 'currentColor' : 'none'} />
        </button>
      </div>
      <div className="cat-card-body">
        <div className="cat-name-row">
          <h3>
            <a href={href} onClick={showCat}>
              {name}
            </a>
          </h3>
          <span className="cat-sex">{c.sex === 'male' ? '♂' : '♀'}</span>
        </div>
        <p className="cat-meta">
          {ageText(c.dob, locale, t.ageUnits)}
          <span>·</span>
          {t[c.sex]}
          <span>·</span>
          {t.types[c.type as keyof typeof t.types] || c.type}
        </p>
        <div className="cat-location">
          <MapPin size={13} />
          {t.emirates[c.emirate]}
          <span>·</span>
          {t.areaNames[c.area as keyof typeof t.areaNames] || c.area}
        </div>
        <div className="personality-tags">
          {c.tags.slice(0, 2).map((k) => (
            <span key={k}>{t[k === 'special' ? 'specialTag' : (k as 'lap')]}</span>
          ))}
        </div>
        <div className="cat-card-footer">
          <span>
            <ShieldCheck size={14} />
            {c.health.verified_at ? t.vetVerified : t.coming_soon}
          </span>
          <a href={href} aria-label={t.more + ' ' + name} onClick={showCat}>
            <ArrowUpRight size={19} />
          </a>
        </div>
      </div>
    </article>
  );
}
