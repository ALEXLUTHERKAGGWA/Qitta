'use client';
import { emirates, normalizePhone, validPhone, type Emirate } from '@/lib/domain';
import { ArrowUpRight, ShieldCheck } from 'lucide-react';
import { useState } from 'react';
import { Captcha } from './auth-forms';
import { Check, Field, useBusy, useQitta } from './context';
export function RescuerForm() {
  const { t, session, open, act, notify, close, state, demo } = useQitta();
  const [token, setToken] = useState('');
  const old = state.rescuers.find((r) => r.id === session?.id);
  const [name, setName] = useState(old?.name || '');
  const [nameAr, setNameAr] = useState(old?.name_ar || '');
  const [kind, setKind] = useState(old?.kind || 'individual');
  const [coverage, setCoverage] = useState<Emirate[]>(old?.emirates || ['dubai']);
  const [instagram, setInstagram] = useState(old?.instagram || '');
  const [website, setWebsite] = useState(old?.website || '');
  const [clinic, setClinic] = useState(old?.clinic || '');
  const [wa, setWa] = useState(old?.whatsapp || '');
  const [publicWa, setPublicWa] = useState(old?.whatsapp_public || false);
  const [pledge, setPledge] = useState(false);
  const run = useBusy();
  return (
    <>
      <div className="form-heading">
        <ShieldCheck size={28} />
        <h2>{t.rescuerSignupTitle}</h2>
        <p>{t.rescuerDesc}</p>
      </div>
      {!session ? (
        <button className="button full" onClick={() => open('auth')}>
          {t.signIn}
          <ArrowUpRight size={17} />
        </button>
      ) : (
        <form
          onSubmit={(e) => {
            e.preventDefault();
            run(async () => {
              if (!coverage.length || !pledge || (wa && !validPhone(wa))) throw Error('required');
              await act('save_rescuer', {
                captcha_token: token,
                rescuer: {
                  name,
                  name_ar: nameAr,
                  kind,
                  emirates: coverage,
                  instagram,
                  website,
                  clinic,
                  whatsapp: wa ? normalizePhone(wa) : '',
                  whatsapp_public: publicWa,
                },
              });
              notify(old?.status === 'approved' ? t.profileUpdated : t.approvalPending);
              close();
            });
          }}
        >
          <div className="form-grid">
            <Field label={t.org}>
              <input value={name} required onChange={(e) => setName(e.target.value)} />
            </Field>
            <Field label={t.nameAr}>
              <input dir="rtl" value={nameAr} onChange={(e) => setNameAr(e.target.value)} />
            </Field>
          </div>
          <Field label={t.rescuer}>
            <select value={kind} onChange={(e) => setKind(e.target.value)}>
              <option value="individual">{t.individual}</option>
              <option value="group">{t.group}</option>
            </select>
          </Field>
          <Field label={t.coverage}>
            <div className="check-row">
              {emirates.map((v) => (
                <Check
                  key={v}
                  label={t.emirates[v]}
                  checked={coverage.includes(v)}
                  onChange={(e) =>
                    setCoverage(
                      e.target.checked ? [...coverage, v] : coverage.filter((a) => a !== v),
                    )
                  }
                />
              ))}
            </div>
          </Field>
          <div className="form-grid">
            <Field label={t.instagram}>
              <input
                type="url"
                dir="ltr"
                value={instagram}
                onChange={(e) => setInstagram(e.target.value)}
              />
            </Field>
            <Field label={t.website}>
              <input
                type="url"
                dir="ltr"
                value={website}
                onChange={(e) => setWebsite(e.target.value)}
              />
            </Field>
          </div>
          <Field label={t.clinic}>
            <input required value={clinic} onChange={(e) => setClinic(e.target.value)} />
          </Field>
          <Field label={t.whatsappOpt}>
            <input type="tel" dir="ltr" value={wa} onChange={(e) => setWa(e.target.value)} />
          </Field>
          <Check
            label={t.whatsappConsent}
            checked={publicWa}
            onChange={(e) => setPublicWa(e.target.checked)}
          />
          <Check
            label={t.rescuePledge}
            checked={pledge}
            onChange={(e) => setPledge(e.target.checked)}
            required
          />
          {!demo && <Captcha onToken={setToken} />}
          <button className="button full">
            {t.requestApproval}
            <ArrowUpRight size={17} />
          </button>
        </form>
      )}
    </>
  );
}
