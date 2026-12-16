'use client';
import { HappyTails } from './happy-tails';
import { adoptionGuidePath, catProofPath } from '@/lib/public-pages';
import { catPath, localizedPath, primaryClick } from '@/lib/public-routes';

import {
  ArrowRight,
  ArrowUpRight,
  BookOpen,
  Check,
  CheckCircle2,
  Heart,
  Home as HomeIcon,
  MapPin,
  MessageCircle,
  PawPrint,
  Search,
  ShieldCheck,
} from 'lucide-react';
import { useQitta } from './context';

import { CatMark } from './brand';
import { Browse } from './cat-browse';
export function HomePage() {
  const { t, open, state, demo, locale } = useQitta();
  const featured = demo ? state.cats.find((cat) => cat.name === 'Miso') : state.catalogue?.cats[0];
  const href = (path: string) => localizedPath(path, locale);
  return (
    <>
      <main>
        <section className="hero container">
          <div className="hero-copy">
            <div className="eyebrow">
              <span />
              {t.eyebrow}
            </div>
            <h1>
              {t.heroTitle.split('\n').map((line, index) => (
                <span key={line}>{(index ? ' ' : '') + line}</span>
              ))}
            </h1>
            <p className="hero-description">{t.heroDesc}</p>
            <div className="hero-buttons">
              <a href="#browse" className="button">
                {t.meetCats}
                <ArrowUpRight size={19} />
              </a>
              <a href="#how" className="text-link">
                {t.heroSecondary}
                <ArrowRight size={16} />
              </a>
            </div>
            <div className="rescue-note">
              <span className="mini-paw">
                <PawPrint size={18} />
              </span>
              <div>
                <strong>{t.rescueOnly}</strong>
                <p>{t.noSales}</p>
              </div>
            </div>
          </div>
          <div className="hero-visual">
            <div className="hero-image">
              <img
                src="https://vajkddkrehaclpckwvap.supabase.co/storage/v1/object/public/cat-media/brand/hero-2026-12-17.webp"
                srcSet="https://vajkddkrehaclpckwvap.supabase.co/storage/v1/object/public/cat-media/brand/hero-2026-12-17-small.webp 560w, https://vajkddkrehaclpckwvap.supabase.co/storage/v1/object/public/cat-media/brand/hero-2026-12-17.webp 1000w"
                sizes="(max-width: 700px) 92vw, (max-width: 1200px) 46vw, 520px"
                width={1000}
                height={1400}
                alt={t.heroPhoto}
                fetchPriority="high"
              />
              <span className="hero-sticker">
                <Heart size={14} fill="currentColor" />
                {t.heroTag}
              </span>
              <span className="image-scribble" aria-hidden="true">
                ♡
              </span>
            </div>
            <a
              className="hero-cat"
              href={featured ? href(catPath(featured.id)) : '#browse'}
              onClick={(event) => {
                if (!featured || !primaryClick(event)) return;
                event.preventDefault();
                open('cat', featured);
              }}
            >
              <span className="hero-cat-avatar">
                <PawPrint size={24} />
              </span>
              <span>
                <strong>
                  {featured
                    ? locale === 'ar'
                      ? featured.name_ar || featured.name
                      : featured.name
                    : t.find}
                  <span className="status-dot" />
                </strong>
                <small>{featured && demo ? t.heroCatDesc : t.meetCats}</small>
              </span>
              <span className="hero-cat-arrow">
                <ArrowUpRight size={21} />
              </span>
            </a>
            <p className="hero-handwriting">
              {t.heroNote}
              <svg viewBox="0 0 58 20" aria-hidden="true">
                <path
                  d="M1 15C20-1 35 0 50 10m-9-9 11 9-14 3"
                  fill="none"
                  stroke="currentColor"
                  strokeWidth="1.2"
                />
              </svg>
            </p>
          </div>
        </section>
        <section className="trust-strip">
          <div className="container trust-inner">
            {[
              [ShieldCheck, t.verifiedRescuers, t.trust1],
              [CheckCircle2, t.checkedCats, t.trust2],
              [MapPin, t.madeForUae, t.trust3],
            ].map(([Icon, label, desc], i) => {
              const I = Icon as typeof ShieldCheck;
              return (
                <div key={i}>
                  <I size={24} strokeWidth={1.4} />
                  <span>
                    <strong>{label as string}</strong>
                    <small>{desc as string}</small>
                  </span>
                </div>
              );
            })}
          </div>
        </section>
        <Browse />
        <HappyTails />
        <section className="how-section" id="how">
          <div className="container">
            <div className="section-heading">
              <div className="eyebrow">{t.stepEyebrow}</div>
              <h2>{t.stepTitle}</h2>
            </div>
            <div className="steps">
              {[1, 2, 3].map((n) => {
                const I = [Search, MessageCircle, HomeIcon][n - 1];
                return (
                  <article key={n}>
                    <span className="step-icon">
                      <I size={27} strokeWidth={1.3} />
                      <small>0{n}</small>
                    </span>
                    <h3>{t[('step' + n + 'Title') as keyof typeof t] as string}</h3>
                    <p>{t[('step' + n) as keyof typeof t] as string}</p>
                  </article>
                );
              })}
            </div>
          </div>
        </section>
        <section className="container guides-section">
          <div className="section-heading">
            <div className="eyebrow">{t.guidesEyebrow}</div>
            <h2>{t.guidesTitle}</h2>
          </div>
          <div className="guide-grid">
            <a className="guide-card" href={href(catProofPath)}>
              <span className="guide-art">
                <HomeIcon size={46} strokeWidth={1} />
                <PawPrint size={20} />
              </span>
              <div>
                <h3>{t.catProof}</h3>
                <p>{t.catProofDesc}</p>
                <span className="text-link">
                  {t.readGuide}
                  <ArrowUpRight size={16} />
                </span>
              </div>
            </a>
            <a className="guide-card" href={href(adoptionGuidePath)}>
              <span className="guide-art second">
                <BookOpen size={46} strokeWidth={1} />
                <Check size={20} />
              </span>
              <div>
                <h3>{t.uaeGuide}</h3>
                <p>{t.uaeGuideDesc}</p>
                <span className="text-link">
                  {t.readGuide}
                  <ArrowUpRight size={16} />
                </span>
              </div>
            </a>
          </div>
        </section>
        <section className="container">
          <div className="rescuer-cta">
            <div className="cta-cat" aria-hidden="true">
              <CatMark />
            </div>
            <div>
              <h2>
                {t.rescuerTitle.split('\n').map((x, i) => (
                  <span key={i}>{x}</span>
                ))}
              </h2>
              <p>{t.rescuerDesc}</p>
            </div>
            <a className="button button-light" href={href('/rescuers')}>
              {t.join}
              <ArrowUpRight size={18} />
            </a>
          </div>
        </section>
      </main>
    </>
  );
}
