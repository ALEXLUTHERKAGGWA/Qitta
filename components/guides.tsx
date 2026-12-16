'use client';
import { ArrowUpRight, BookOpen, Flag } from 'lucide-react';
import { useEffect, useState } from 'react';
import { getConfig } from '@/lib/supabase';
import type { PrivacyController } from '@/lib/privacy-config';
import { Field, Modal, useQitta } from './context';
import { GuideContent } from './guide-content';

export function GuideModal() {
  const { t, locale, modal, state, agreementTerms, agreementTermsError, loadAgreementTerms } =
    useQitta();
  useEffect(() => {
    if (modal === 'promise') loadAgreementTerms();
  }, [modal, loadAgreementTerms]);
  const [controller, setController] = useState<PrivacyController | null>(null);
  useEffect(() => {
    if (modal !== 'privacy') return;
    let active = true;
    getConfig()
      .then((config) => {
        if (active) setController(config.privacy ?? null);
      })
      .catch(() => {});
    return () => {
      active = false;
    };
  }, [modal]);
  const title =
    modal === 'privacy'
      ? t.privacyTitle
      : modal === 'proof'
        ? t.catProof
        : modal === 'promise'
          ? t.agreementTitle
          : t.uaeGuide;
  const kind = modal;
  if (kind !== 'privacy' && kind !== 'proof' && kind !== 'uae' && kind !== 'promise') return null;
  return (
    <Modal title={title}>
      <div className="prose">
        <BookOpen size={27} />
        <h2>{title}</h2>
        {kind === 'promise' && agreementTermsError ? (
          <button className="button button-outline" onClick={() => loadAgreementTerms()}>
            {t.retry}
          </button>
        ) : (
          <GuideContent
            kind={kind}
            t={t}
            locale={locale}
            content={state.content}
            controller={controller}
            terms={agreementTerms}
          />
        )}
      </div>
    </Modal>
  );
}

export function StartRescuerApplication() {
  const { open, t } = useQitta();
  return (
    <button className="button" onClick={() => open('rescuer')}>
      {t.join}
    </button>
  );
}

export function ReportModal() {
  const { t, cat, act, notify, close, session, demo, open } = useQitta();
  const [reason, setReason] = useState('');
  const [target, setTarget] = useState('cat');
  return (
    <Modal title={t.report}>
      <div className="form-heading">
        <Flag size={26} />
        <h2>{t.report}</h2>
      </div>
      <form
        onSubmit={async (e) => {
          e.preventDefault();
          if (!session && !demo) {
            open('auth');
            return;
          }
          try {
            await act('report', {
              target_id: target === 'cat' ? cat?.id : cat?.rescuer_id,
              target_type: target,
              reason,
            });
            notify(t.reportSent);
            close();
          } catch {
            notify(t.error);
          }
        }}
      >
        <Field label={t.reportTarget}>
          <select value={target} onChange={(e) => setTarget(e.target.value)}>
            <option value="cat">{t.cat}</option>
            <option value="rescuer">{t.rescuer}</option>
          </select>
        </Field>
        <Field label={t.reportReason}>
          <textarea
            required
            minLength={8}
            maxLength={2000}
            value={reason}
            onChange={(e) => setReason(e.target.value)}
          />
        </Field>
        <button className="button full">
          {t.submit}
          <ArrowUpRight size={16} />
        </button>
      </form>
    </Modal>
  );
}
