'use client';
import { ArrowUpRight, Globe, Heart, LogOut, Menu } from 'lucide-react';
import { useState, type MouseEvent } from 'react';
import { adoptionGuidePath, infoPages } from '@/lib/public-pages';
import { alternateLocale, catPath, localizedPath, primaryClick } from '@/lib/public-routes';
import { QittaLogo } from './brand';
import { useQitta } from './context';

function BrandLink() {
  const { t, locale, routePath, page, close, setPage } = useQitta();
  return (
    <a
      className="brand"
      draggable={false}
      href={localizedPath('/', locale)}
      aria-label={t.brand + ' · ' + t.home}
      onClick={(event) => {
        if (routePath !== '/' || !primaryClick(event) || location.search) return;
        event.preventDefault();
        close();
        if (page !== 'home') setPage('home');
        scrollTo({ top: 0, behavior: 'smooth' });
      }}
    >
      <QittaLogo label={t.brand} />
    </a>
  );
}

export function Header() {
  const {
    t,
    locale,
    routePath,
    setLocale,
    session,
    setSession,
    open,
    close,
    modal,
    cat,
    setPage,
    page,
    demo,
    state,
    loading,
  } = useQitta();
  const [menu, setMenu] = useState(false);
  const home = localizedPath('/', locale);
  const alternate = alternateLocale(locale);
  const currentPath =
    modal === 'cat' &&
    cat &&
    ['available', 'reserved', 'adopted', 'coming_soon'].includes(cat.status)
      ? catPath(cat.id)
      : routePath;
  const languageHref = localizedPath(currentPath, alternate);

  function homeSection(event: MouseEvent<HTMLAnchorElement>, id: string) {
    setMenu(false);
    if (routePath !== '/' || !primaryClick(event)) return;
    event.preventDefault();
    close();
    setPage('home');
    setTimeout(() => document.getElementById(id)?.scrollIntoView({ behavior: 'smooth' }), 30);
  }

  function switchLanguage(event: MouseEvent<HTMLAnchorElement>) {
    if (!primaryClick(event)) return;
    event.preventDefault();
    const url = new URL(languageHref, location.origin);
    url.search = location.search;
    url.hash = location.hash;
    const deadline = new Promise<void>((resolve) => setTimeout(resolve, 650));
    void Promise.race([setLocale(alternate), deadline]).finally(() => location.assign(url.href));
  }

  return (
    <>
      <header className="header">
        <div className="container nav">
          <BrandLink />
          <nav className="desktop-links" aria-label={t.menu}>
            <a
              className={routePath === '/' && page === 'home' ? 'nav-active' : ''}
              href={home + '#browse'}
              onClick={(e) => homeSection(e, 'browse')}
            >
              {t.find}
            </a>
            <a href={home + '#how'} onClick={(e) => homeSection(e, 'how')}>
              {t.how}
            </a>
            <a href={localizedPath(adoptionGuidePath, locale)}>{t.guide}</a>
          </nav>
          <div className="nav-actions">
            <a
              className="language"
              href={languageHref}
              hrefLang={alternate}
              lang={alternate}
              onClick={switchLanguage}
            >
              <Globe size={15} />
              {t.language}
            </a>
            <a
              className="saved-nav"
              href={home + '?view=saved#browse'}
              onClick={(event) => {
                if (routePath !== '/' || !primaryClick(event)) return;
                homeSection(event, 'browse');
                setTimeout(() => dispatchEvent(new CustomEvent('qitta-saved')), 80);
              }}
            >
              <Heart size={19} />
              <span>
                {t.saved}
                {state.saved.length > 0 && ' (' + state.saved.length + ')'}
              </span>
            </a>
            {session ? (
              <button
                className="button button-small"
                onClick={() => setPage(page === 'home' ? 'workspace' : 'home')}
              >
                {page === 'home' ? t.dashboard : t.home}
                {state.apps.some((app) => (app.unread_count || 0) > 0) && (
                  <span className="count-pill">
                    {state.apps.reduce((n, app) => n + (app.unread_count || 0), 0)}
                  </span>
                )}
              </button>
            ) : (
              <button className="sign-in" onClick={() => open('auth')}>
                {t.signIn}
                <ArrowUpRight size={15} />
              </button>
            )}
            <button
              className="icon-button mobile-menu"
              aria-label={t.menu}
              aria-expanded={menu}
              onClick={() => setMenu(!menu)}
            >
              <Menu size={23} />
            </button>
          </div>
        </div>
        {menu && (
          <nav className="mobile-links" aria-label={t.menu}>
            <a href={home + '#browse'} onClick={(e) => homeSection(e, 'browse')}>
              {t.find}
            </a>
            <a href={home + '#how'} onClick={(e) => homeSection(e, 'how')}>
              {t.how}
            </a>
            <a href={localizedPath(adoptionGuidePath, locale)}>{t.guide}</a>
            <a href={localizedPath('/rescuers', locale)}>{t.forRescuers}</a>
          </nav>
        )}
      </header>
      {demo && !loading && (
        <div className="demo-bar">
          <span>{t.demo}</span>
          <p>{t.demoNotice}</p>
          <button
            onClick={() => {
              if (session) {
                setSession(null);
                setPage('home');
              } else open('auth');
            }}
          >
            {session ? t.signOut : t.demoWorkspace}
            <LogOut size={13} />
          </button>
        </div>
      )}
    </>
  );
}

export function Footer() {
  const { t, locale, open, session, demo } = useQitta();
  const href = (path: string) => localizedPath(path, locale);
  return (
    <footer className="footer">
      <div className="container footer-main">
        <div>
          <BrandLink />
          <p>{t.footerLine}</p>
        </div>
        <nav aria-label={t.menu}>
          <a href={href('/guides')}>{t.guide}</a>
          <a href={href('/rescuers')}>{t.forRescuers}</a>
          <a href={href('/promise')}>{infoPages.promise[locale].title}</a>
          <a href={href('/privacy')}>{t.privacy}</a>
          <a href={href('/about')}>{locale === 'ar' ? 'عن قطة' : 'About'}</a>
          <a href={href('/contact')}>{locale === 'ar' ? 'تواصل معنا' : 'Contact'}</a>
          <a href={href('/terms')}>{infoPages.terms[locale].title}</a>
          <a href={href('/faq')}>{locale === 'ar' ? 'الأسئلة الشائعة' : 'FAQ'}</a>
          {session && <button onClick={() => open('account')}>{t.account}</button>}
          {demo && <button onClick={() => open('auth')}>{t.demoWorkspace}</button>}
        </nav>
      </div>
      <div className="container footer-bottom">
        <span>{t.copyright}</span>
        <span>
          <Heart size={12} />
          {t.rescueOnly}
        </span>
      </div>
    </footer>
  );
}
