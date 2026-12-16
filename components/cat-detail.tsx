'use client';
import { HappyTails } from './happy-tails';

import { ageText, date, travelReady, type Cat } from '@/lib/domain';
import { api } from '@/lib/supabase';
import { catalogueHref, catPath, localizedPath, publicUrl } from '@/lib/public-routes';
import { applyPatch } from '@/lib/state-patch';
import {
  ArrowUpRight,
  CheckCircle2,
  Clock,
  Flag,
  Globe,
  Heart,
  Link as LinkIcon,
  MapPin,
  MessageCircle,
  PawPrint,
  ShieldCheck,
} from 'lucide-react';
import { useEffect, useState } from 'react';
import { Modal, useBusy, useQitta } from './context';

export function CatDetail({ cat: c, standalone = false }: { cat: Cat; standalone?: boolean }) {
  const { t, locale, state, session, open, act, notify, demo, setState } = useQitta();
  const [photo, setPhoto] = useState(0);
  const [sharing, setSharing] = useState(false);
  const run = useBusy();
  const rescuer = state.rescuers.find((r) => r.id === c.rescuer_id);
  const partner = state.cats.find((item) => item.id === c.bonded_id);
  useEffect(() => {
    if (demo || !c.bonded_id || partner) return;
    let active = true;
    api('cats/' + c.bonded_id)
      .then((data) => {
        if (active && data.cat)
          setState((state) => applyPatch(state, { cats: [data.cat], rescuers: data.rescuers }));
      })
      .catch(() => {});
    return () => {
      active = false;
    };
  }, [demo, c.bonded_id, partner?.id, setState]);
  const name = locale === 'ar' ? c.name_ar || c.name : c.name;
  const h = c.health;
  const Heading = standalone ? 'h1' : 'h2';
  const shareUrl = publicUrl(catPath(c.id), locale);
  const adopted = c.status === 'adopted';
  const related = (state.catalogue?.cats ?? [])
    .filter((item) => item.id !== c.id && item.status === 'available')
    .sort((a, b) => Number(b.emirate === c.emirate) - Number(a.emirate === c.emirate))
    .slice(0, 3);
  function apply() {
    if (demo) {
      notify(t.demoReadOnly);
      return;
    }
    if (!session) {
      open('auth', c);
      return;
    }
    if (!session.email_verified) {
      notify(t.checkEmail);
      return;
    }
    if (!state.profile) {
      open('profile', c);
      return;
    }
    open('apply', c);
  }
  const checklist: [string, string, boolean][] = [
    [
      t.fvrcp,
      h.fvrcp_dates.map((v) => date(v, locale)).join(' · '),
      h.fvrcp_dates.filter(Boolean).length >= 2,
    ],
    [t.rabies, date(h.rabies_date, locale), !!h.rabies_date],
    [t.microchip, date(h.chip_date, locale), !!h.chip_date],
    [
      h.neutered ? t.neutered : t.exception,
      h.spay_by ? t.spayBy + ': ' + date(h.spay_by, locale) : h.neutered ? '✓' : t.unknown,
      h.neutered || h.exception_signed,
    ],
    [
      t.tested,
      `FIV: ${t[h.fiv]} · FeLV: ${t[h.felv]} · ${date(h.tested_at, locale)}`,
      h.fiv !== 'unknown' && h.felv !== 'unknown',
    ],
    [
      t.parasites,
      date(h.dewormed_at, locale) + ' · ' + date(h.flea_at, locale),
      !!h.dewormed_at && !!h.flea_at,
    ],
    [t.check, date(h.checked_at, locale), !!h.checked_at],
    [t.due, date(h.booster_due, locale), !!h.booster_due],
  ];
  const content = (
    <>
      <div className="detail-grid">
        <div className="detail-gallery">
          <img
            className="detail-cover"
            src={c.photos[photo]?.url}
            alt={(locale === 'ar' ? c.photos[photo]?.alt_ar : c.photos[photo]?.alt_en) || name}
            fetchPriority={standalone && photo === 0 ? 'high' : undefined}
            decoding="async"
          />
          <div className="gallery-thumbs">
            {c.photos.map((p, i) => (
              <button
                className={photo === i ? 'selected' : ''}
                key={i}
                onClick={() => setPhoto(i)}
                aria-label={locale === 'ar' ? p.alt_ar : p.alt_en}
              >
                <img src={p.url} alt="" loading="lazy" decoding="async" />
              </button>
            ))}
          </div>
          {c.video_url && <video controls preload="metadata" src={c.video_url} />}
          <div className="detail-rescuer">
            <span className="avatar">
              <PawPrint size={22} />
            </span>
            <div>
              <small>{t.meetRescuer}</small>
              <strong>{locale === 'ar' ? rescuer?.name_ar || rescuer?.name : rescuer?.name}</strong>
              {rescuer?.status === 'approved' && (
                <span className="verified-badge">
                  <ShieldCheck size={13} />
                  {t.verified}
                </span>
              )}
            </div>
            {!demo && session && rescuer?.whatsapp_public && (
              <button
                type="button"
                className="icon-button"
                aria-label={t.contactOnWhatsApp}
                onClick={() =>
                  run(async () => {
                    const { whatsapp } = await api('rescuer-contact', { id: rescuer.id });
                    if (typeof whatsapp !== 'string' || !/^\+9715\d{8}$/.test(whatsapp))
                      throw Error('contactUnavailable');
                    location.assign('https://wa.me/' + whatsapp.slice(1));
                  })
                }
              >
                <MessageCircle />
              </button>
            )}
          </div>
        </div>
        <div className="detail-info">
          <div className="eyebrow">{t[c.status]}</div>
          <Heading>
            {name}
            <span className="cat-sex">{c.sex === 'male' ? '♂' : '♀'}</span>
          </Heading>
          <p>
            {ageText(c.dob, locale, t.ageUnits)} · {t[c.sex]} ·{' '}
            {t.types[c.type as keyof typeof t.types] || c.type}
            {c.estimated && <small> · {t.estimated}</small>}
          </p>
          <p className="location">
            <MapPin size={15} />
            {t.emirates[c.emirate]} · {t.areaNames[c.area as keyof typeof t.areaNames] || c.area}
          </p>
          <div className="personality-tags">
            {c.tags.map((k) => (
              <span key={k}>{t[k === 'special' ? 'specialTag' : (k as 'lap')]}</span>
            ))}
          </div>
          <h3>{t.aboutCat}</h3>
          <p className="story">
            {locale === 'ar' ? c.story_ar || c.story_en : c.story_en || c.story_ar}
          </p>
          {c.bonded_id && (
            <div className="info-note">
              <Heart size={18} />
              <div>
                {t.bondedNote}
                {partner && (
                  <a className="text-link" href={localizedPath(catPath(partner.id), locale)}>
                    {t.more} {locale === 'ar' ? partner.name_ar || partner.name : partner.name}
                    <ArrowUpRight size={14} />
                  </a>
                )}
              </div>
            </div>
          )}
          <div className="fee-line">
            <strong>
              {c.fee
                ? new Intl.NumberFormat(locale === 'ar' ? 'ar-AE' : 'en-AE', {
                    style: 'currency',
                    currency: 'AED',
                    maximumFractionDigits: 0,
                  }).format(c.fee)
                : t.noFee}
            </strong>
            {c.fee > 0 && <small>{t.feeNote}</small>}
          </div>
          {adopted && (
            <p className="info-note">
              {locale === 'ar' ? name + ' وجد بيتًا.' : name + ' has found a home.'}{' '}
              <a href={catalogueHref(locale)}>{t.find}</a>
            </p>
          )}
          {['available', 'coming_soon'].includes(c.status) && (
            <button className="button full" onClick={apply}>
              {c.status === 'coming_soon' ? t.reserve : t.apply + ' ' + name}
              <ArrowUpRight size={18} />
            </button>
          )}
          {c.ready_from && (
            <p>
              {t.readyFrom}: {date(c.ready_from, locale)}
            </p>
          )}
          <div className="detail-actions">
            <button
              className="button button-outline"
              onClick={() => act('save_cat', { id: c.id }).catch(() => notify(t.error))}
            >
              <Heart size={16} fill={state.saved.includes(c.id) ? 'currentColor' : 'none'} />
              {t.saved}
            </button>
            <button className="button button-outline" onClick={() => setSharing(!sharing)}>
              <LinkIcon size={16} />
              {t.share}
            </button>
            <button className="text-link" onClick={() => open('report', c)}>
              <Flag size={14} />
              {t.report}
            </button>
          </div>
          {sharing && (
            <div className="share-row">
              <a
                className="text-link"
                target="_blank"
                rel="noreferrer"
                href={'https://wa.me/?text=' + encodeURIComponent(name + ' · Qitta ' + shareUrl)}
              >
                {t.whatsapp}
                <ArrowUpRight size={15} />
              </a>
              <button
                className="text-link"
                onClick={async () => {
                  try {
                    await navigator.clipboard.writeText(shareUrl);
                    notify(t.copied);
                  } catch {
                    notify(t.error);
                  }
                }}
              >
                {t.copy}
              </button>
            </div>
          )}
          <div className="safety-note">
            <ShieldCheck size={18} />
            <span>{t.safety}</span>
          </div>
        </div>
      </div>
      <section className="health-section">
        <div className="health-title">
          <h3>{t.health}</h3>
          {h.verified_at && (
            <span className="verified-badge">
              <ShieldCheck size={15} />
              {t.vetVerified} ✓
            </span>
          )}
        </div>
        <p>{t.healthDesc}</p>
        <div className="health-grid">
          {checklist.map(([label, value, done]) => (
            <div key={label}>
              {done ? <CheckCircle2 size={19} /> : <Clock size={19} />}
              <span>
                <strong>{label}</strong>
                <small>{value}</small>
              </span>
            </div>
          ))}
        </div>
        {travelReady(h) && (
          <div className="travel-note">
            <Globe size={18} />
            <div>
              <strong>{t.travel}</strong>
              <p>{t.travelNote}</p>
            </div>
          </div>
        )}
        <h3>{t.medical}</h3>
        <p>{locale === 'ar' ? c.medical_ar : c.medical_en}</p>
        {(h.fiv === 'positive' || h.felv === 'positive') && (
          <p className="info-note">{t.fivKind}</p>
        )}
        {c.status === 'adopted' && <HappyTails key={c.id} catId={c.id} />}
        {demo && <p className="muted small">{t.noDocsDemo}</p>}
        <p className="muted small">{t.noPayments}</p>
      </section>
      {standalone && adopted && related.length > 0 && (
        <section className="prose">
          <h2>{locale === 'ar' ? 'قطط أخرى تبحث عن بيت' : 'Other cats looking for a home'}</h2>
          <ul>
            {related.map((item) => (
              <li key={item.id}>
                <a href={localizedPath(catPath(item.id), locale)}>
                  {locale === 'ar' ? item.name_ar || item.name : item.name}
                </a>
              </li>
            ))}
          </ul>
        </section>
      )}
    </>
  );
  return standalone ? (
    <main className="container public-listing">
      <a className="text-link" href={catalogueHref(locale)}>
        {t.home}
      </a>
      {content}
    </main>
  ) : (
    <Modal wide title={name}>
      {content}
    </Modal>
  );
}
