'use client';
import { date, type Application, type Cat } from '@/lib/domain';
import { api } from '@/lib/supabase';
import { ArrowUpRight, CheckCircle2, Download, FileCheck } from 'lucide-react';
import { useEffect, useState } from 'react';
import { Check, Field, useBusy, useQitta } from './context';

export function Agreement({ app: a, cat: c }: { app: Application; cat: Cat }) {
  const {
    t,
    state,
    session,
    act,
    notify,
    locale,
    demo,
    agreementTerms,
    agreementTermsError,
    loadAgreementTerms,
  } = useQitta();
  useEffect(() => {
    if (!a.agreement) loadAgreementTerms();
  }, [a.agreement, loadAgreementTerms]);
  const [name, setName] = useState('');
  const [consent, setConsent] = useState(false);
  const run = useBusy();
  useEffect(() => {
    setConsent(false);
    setName('');
  }, [locale, agreementTerms?.version, a.agreement?.id]);
  const awaitingRescuer =
    !!a.agreement?.requires_rescuer_confirmation && !a.agreement.rescuer_confirmed_at;
  const mayCountersign =
    awaitingRescuer &&
    a.status === 'approved' &&
    !a.agreement?.voided_at &&
    c.rescuer_id === session?.id &&
    a.adopter_id !== session?.id;
  const rescuer =
    (state.cats.find((c) => c.id === a.cat_id)?.rescuer_id === session?.id ||
      session?.role === 'admin') &&
    a.adopter_id !== session?.id;
  return (
    <div className="agreement">
      <FileCheck size={28} />
      <h3>{t.agreementTitle}</h3>
      <p>{t.agreementIntro}</p>
      {a.status === 'approved' && (!c.health.verified_at || c.status !== 'reserved') && (
        <div className="info-note">{t.agreementNotReady}</div>
      )}
      {a.agreement ? (
        <>
          <p className="verified-badge">
            <CheckCircle2 size={17} />
            {a.agreement.voided_at
              ? t.voidedAgreement
              : a.agreement.ended_at
                ? t.endedAgreement.replace('{date}', date(a.agreement.ended_at, locale))
                : awaitingRescuer
                  ? t.agreementAwaitingRescuer
                  : t.agreementSigned}
          </p>
          <p>
            {a.agreement.name} · {date(a.agreement.at, locale)}
          </p>
          {a.agreement.rescuer_confirmed_at && (
            <p>
              {t.rescuerSignature} · {a.agreement.rescuer_typed_name} ·{' '}
              {date(a.agreement.rescuer_confirmed_at, locale)}
            </p>
          )}
          {a.agreement.cats?.map((c) => (
            <p key={c.id}>
              {locale === 'ar' ? c.name_ar || c.name : c.name}
              {c.microchip && ' · ' + t.chipNumber + ': ' + c.microchip}
              {c.spay_by && ' · ' + t.spayBy + ': ' + date(c.spay_by, locale)}
            </p>
          ))}
          {a.agreement.rescuer && (
            <p>
              {t.rescuer}:{' '}
              {locale === 'ar'
                ? a.agreement.rescuer.name_ar || a.agreement.rescuer.name
                : a.agreement.rescuer.name}
            </p>
          )}
          {a.agreement.fee !== undefined && (
            <p>
              {t.fee}: AED {a.agreement.fee} · {t.feeNote}
            </p>
          )}
          {mayCountersign && (
            <form
              onSubmit={(event) => {
                event.preventDefault();
                run(async () => {
                  await act('confirm_agreement', { id: a.id, name, consent });
                  notify(t.agreementSigned);
                });
              }}
            >
              <p>
                {t.contractVersion} {a.agreement.version}
              </p>
              <ol lang={a.agreement.locale} dir={a.agreement.locale === 'ar' ? 'rtl' : 'ltr'}>
                {a.agreement.clauses.map((clause, index) => (
                  <li key={index}>{clause}</li>
                ))}
              </ol>
              <Field label={t.rescuerSignature}>
                <input
                  required
                  minLength={2}
                  maxLength={150}
                  autoComplete="name"
                  value={name}
                  onChange={(event) => setName(event.target.value)}
                />
              </Field>
              <Check
                required
                label={t.rescuerAgreementConsent}
                checked={consent}
                onChange={(event) => setConsent(event.target.checked)}
              />
              <button className="button" disabled={!consent}>
                {t.confirmAgreement}
              </button>
            </form>
          )}
          <button
            className="button button-outline"
            disabled={!!a.agreement.voided_at || awaitingRescuer}
            onClick={() =>
              run(async () => {
                if (demo) throw Error('demoReadOnly');
                const result = await api('agreement-url', { id: a.id });
                location.assign(result.url);
              })
            }
          >
            <Download size={16} />
            {t.downloadPdf}
          </button>
          {rescuer && a.status === 'approved' && !a.agreement.voided_at && !awaitingRescuer && (
            <button
              className="button"
              onClick={() =>
                run(async () => {
                  await act('handover', { id: a.id });
                  notify(t.handover);
                })
              }
            >
              {t.markAdopted}
              <ArrowUpRight size={16} />
            </button>
          )}
        </>
      ) : (
        <>
          <p>
            {t.contractVersion} {agreementTerms?.version || '…'}
          </p>
          {agreementTermsError ? (
            <button
              type="button"
              className="button button-outline"
              onClick={() => loadAgreementTerms()}
            >
              {t.retry}
            </button>
          ) : agreementTerms ? (
            <ol>
              {agreementTerms[locale].map((clause, i) => (
                <li key={i}>{clause}</li>
              ))}
            </ol>
          ) : (
            <p role="status">{t.loading}</p>
          )}
          {c.health.spay_by && (
            <div className="info-note">
              {t.spayBy}: {date(c.health.spay_by, locale)}
            </div>
          )}
          {!rescuer && (
            <form
              onSubmit={(e) => {
                e.preventDefault();
                run(async () => {
                  if (!consent || !agreementTerms) throw Error('required');
                  await act('agreement', {
                    id: a.id,
                    name,
                    consent,
                    locale,
                    version: agreementTerms.version,
                  });
                  notify(t.agreementAwaitingRescuer);
                });
              }}
            >
              <Field label={t.signature}>
                <input
                  required
                  minLength={4}
                  value={name}
                  onChange={(e) => setName(e.target.value)}
                  autoComplete="name"
                />
              </Field>
              <Check
                label={t.agreementConsent}
                required
                checked={consent}
                onChange={(e) => setConsent(e.target.checked)}
              />
              <button
                disabled={!agreementTerms || !c.health.verified_at || c.status !== 'reserved'}
                className="button full"
              >
                {t.signAgreement}
                <ArrowUpRight size={16} />
              </button>
            </form>
          )}
        </>
      )}
    </div>
  );
}
