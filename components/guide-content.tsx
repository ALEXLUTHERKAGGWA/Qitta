import { emirates, type Locale } from '@/lib/domain';
import type { PrivacyController } from '@/lib/privacy-config';
import type { Dictionary } from '@/locales/en';
import { ArrowUpRight } from 'lucide-react';
import type { AgreementTerms, Store } from './context';

export function GuideContent({
  kind,
  t,
  locale,
  content = {},
  controller,
  terms,
}: {
  kind: 'privacy' | 'proof' | 'uae' | 'promise';
  t: Dictionary;
  locale: Locale;
  content?: Store['content'];
  controller?: PrivacyController | null;
  terms?: AgreementTerms | null;
}) {
  if (kind === 'privacy') {
    return (
      <>
        <p>{t.privacyIntro}</p>
        <p>{t.privacyBody}</p>
        {controller ? (
          <>
            <h3>{t.dataController}</h3>
            <p>
              {controller.name} · {locale === 'ar' ? controller.addressAr : controller.addressEn}
            </p>
            <a href={'mailto:' + controller.email}>{controller.email}</a>
            <h3>{t.processingDetails}</h3>
            <p>{locale === 'ar' ? controller.processingAr : controller.processingEn}</p>
          </>
        ) : (
          <p className="info-note">{t.policyDraft}</p>
        )}
        <a
          target="_blank"
          rel="noreferrer"
          href="https://u.ae/en/about-the-uae/digital-uae/data/data-protection-laws"
        >
          {t.sources} <ArrowUpRight size={15} />
        </a>
      </>
    );
  }
  if (kind === 'promise') {
    return terms ? (
      <ol className="agreement-clauses">
        {terms[locale].map((clause, i) => (
          <li key={i}>{clause}</li>
        ))}
      </ol>
    ) : (
      <p role="status">{t.loading}</p>
    );
  }
  return (
    <>
      <p>{content[kind]?.[locale] || (kind === 'proof' ? t.guideProofBody : t.guideUaeBody)}</p>
      {kind === 'uae' && (
        <>
          {emirates.map((e) => (
            <section key={e}>
              <h3>{t.emirates[e]}</h3>
              <p>
                {content[e]?.[locale] ||
                  (e === 'dubai' ? t.dubaiStep : e === 'abu_dhabi' ? t.abuDhabiStep : t.otherStep)}
              </p>
            </section>
          ))}
          <p className="info-note">{t.summer}</p>
          <a
            target="_blank"
            rel="noreferrer"
            href="https://www.dmt.gov.ae/en/Media-Centre/News/The-Department-of-Municipalities-And-Transport-Urges-The-Public-To-Register-Their-Cats-And-Dogs"
          >
            {t.sources} · TAMM <ArrowUpRight size={15} />
          </a>
        </>
      )}
    </>
  );
}
