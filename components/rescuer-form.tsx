'use client';
import { emirates, normalizePhone, validPhone, type Emirate } from '@/lib/domain';
import { ArrowUpRight, ShieldCheck } from 'lucide-react';
import { useState } from 'react';
import { Captcha } from './auth-forms';
import { getSupabase } from '@/lib/supabase';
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
  const [catsInCare, setCatsInCare] = useState(old?.cats_in_care ?? 0);
  const [vetReference, setVetReference] = useState(old?.vet_reference || '');
  const [idFile, setIdFile] = useState<File | null>(null);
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
              if (!coverage.length || !pledge || !validPhone(wa)) throw Error('required');
              if (!instagram && !website && !vetReference.trim() && !idFile && !old?.id_proof_path)
                throw Error('required');
              let idProofPath = old?.id_proof_path || '';
              if (idFile && !demo) {
                if (
                  idFile.size > 10 * 1024 * 1024 ||
                  !['application/pdf', 'image/jpeg', 'image/png'].includes(idFile.type)
                )
                  throw Error('documents');
                const sb = await getSupabase();
                if (!sb) throw Error('setupNeeded');
                const ext =
                  idFile.type === 'application/pdf'
                    ? 'pdf'
                    : idFile.type === 'image/png'
                      ? 'png'
                      : 'jpg';
                idProofPath = `${session.id}/id-proof-${crypto.randomUUID()}.${ext}`;
                const { error } = await sb.storage
                  .from('vet-documents')
                  .upload(idProofPath, idFile, { upsert: false });
                if (error) throw error;
              } else if (idFile) idProofPath = 'demo/' + idFile.name;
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
                  whatsapp: normalizePhone(wa),
                  whatsapp_public: publicWa,
                  cats_in_care: catsInCare,
                  vet_reference: vetReference,
                  id_proof_path: idProofPath,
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
            <input
              type="tel"
              dir="ltr"
              required
              value={wa}
              onChange={(e) => setWa(e.target.value)}
            />
          </Field>
          <Field label={t.catsInCare}>
            <input
              type="number"
              min={0}
              max={500}
              required
              value={catsInCare}
              onChange={(e) => setCatsInCare(+e.target.value)}
            />
          </Field>
          <p className="muted small">{t.proofHelp}</p>
          <Field label={t.vetReference}>
            <input value={vetReference} onChange={(e) => setVetReference(e.target.value)} />
          </Field>
          <Field label={t.idProof}>
            <input
              type="file"
              accept="application/pdf,image/jpeg,image/png"
              onChange={(e) => setIdFile(e.target.files?.[0] || null)}
            />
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
