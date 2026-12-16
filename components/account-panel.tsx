'use client';
import { asciiDigits } from '@/lib/domain';
import { api, getSupabase } from '@/lib/supabase';
import { Download } from 'lucide-react';
import { useState } from 'react';
import { Field, useBusy, useQitta } from './context';

export function AccountPanel() {
  const { t, state, setState, demo, session, setSession, notify, close, setPage } = useQitta();
  const [confirm, setConfirm] = useState('');
  const [code, setCode] = useState('');
  const [sent, setSent] = useState(false);
  const [busy, setBusy] = useState(false);
  const run = useBusy();
  return (
    <>
      <h2>{t.account}</h2>
      <button
        className="button button-outline full"
        onClick={() =>
          run(async () => {
            const data = demo
              ? {
                  profile: state.profile,
                  applications: state.apps.filter((a) => a.adopter_id === session?.id),
                  checkins: state.checkins,
                }
              : await api('export');
            const url = URL.createObjectURL(
              new Blob([JSON.stringify(data, null, 2)], { type: 'application/json' }),
            );
            const a = document.createElement('a');
            a.href = url;
            a.download = 'qitta-data.json';
            document.body.appendChild(a);
            a.click();
            a.remove();
            setTimeout(() => URL.revokeObjectURL(url), 60_000);
          })
        }
      >
        <Download size={17} />
        {t.exportData}
      </button>
      <hr />
      <p>{t.accountDeletedRetention}</p>
      {session?.deleting && <p className="info-note">{t.deletionRetry}</p>}
      <p>{t.deletePrompt}</p>
      <Field label={t.confirm}>
        <input dir="ltr" value={confirm} onChange={(e) => setConfirm(e.target.value)} />
      </Field>
      {!demo && !session?.deleting && (
        <>
          <p>{t.deletionCodeHelp}</p>
          <button
            type="button"
            className="button button-outline full"
            disabled={busy || confirm !== 'DELETE'}
            onClick={() => {
              setBusy(true);
              run(async () => {
                await api('account/delete-code', {});
                setSent(true);
                setCode('');
                notify(t.deletionCodeSent);
              }).finally(() => setBusy(false));
            }}
          >
            {sent ? t.resendDeletionCode : t.sendDeletionCode}
          </button>
          {sent && (
            <Field label={t.deletionCode}>
              <input
                dir="ltr"
                inputMode="numeric"
                autoComplete="one-time-code"
                maxLength={6}
                value={code}
                onChange={(event) =>
                  setCode(asciiDigits(event.target.value).replace(/[^0-9]/g, ''))
                }
              />
            </Field>
          )}
        </>
      )}
      <button
        disabled={
          busy || confirm !== 'DELETE' || (!demo && !session?.deleting && code.length !== 6)
        }
        className="button button-danger full"
        onClick={() =>
          run(async () => {
            if (!demo) {
              await api('account', code ? { code } : {}, 'DELETE');
              const sb = await getSupabase();
              await sb?.auth.signOut({ scope: 'local' });
              setState((s) => ({ ...s, profile: null, apps: [], checkins: [], saved: [] }));
            } else {
              localStorage.removeItem('qitta-demo-v1');
              setState((s) => ({
                ...s,
                profile: null,
                apps: s.apps.filter((a) => a.adopter_id !== session?.id),
                checkins: [],
                saved: [],
                reports: s.reports.filter((r) => r.target_id !== session?.id),
              }));
            }
            setSession(null);
            setPage('home');
            close();
            notify(t.deletionRequested);
          })
        }
      >
        {session?.deleting ? t.retryDeletion : t.deleteAccount}
      </button>
      <button
        className="auth-toggle"
        onClick={() =>
          run(async () => {
            const sb = await getSupabase();
            if (sb) await sb.auth.signOut();
            setSession(null);
            setPage('home');
            close();
          })
        }
      >
        {t.signOut}
      </button>
    </>
  );
}
