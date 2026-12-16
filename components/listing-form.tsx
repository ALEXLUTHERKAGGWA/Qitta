'use client';
import { prepareListingVideo } from '@/lib/video-upload';
import {
  areas,
  dubaiToday,
  emirates,
  gate,
  harmlessListingEdit,
  randomId,
  tags,
  type Cat,
  type Emirate,
  type Health,
} from '@/lib/domain';
import { blobData, cleanImage } from '@/lib/media';
import { getConfig, getSupabase } from '@/lib/supabase';
import { ArrowUpRight, PawPrint, Trash2 } from 'lucide-react';
import { useRef, useState } from 'react';
import { Captcha } from './auth-forms';
import { Check, Field, useBusy, useQitta } from './context';
const emptyHealth: Health = {
  fvrcp_dates: ['', ''],
  rabies_date: '',
  booster_due: '',
  vet: '',
  microchip: '',
  chip_date: '',
  neutered: false,
  exception_signed: false,
  fiv: 'unknown',
  felv: 'unknown',
  tested_at: '',
  dewormed_at: '',
  flea_at: '',
  checked_at: '',
};

export function ListingForm({ cat: existing }: { cat?: Cat }) {
  const { t, session, locale, act, demo, state, notify, close } = useQitta();
  const [c, setC] = useState<Cat>(
    (existing?.pending_update
      ? { ...existing, ...existing.pending_update.data, health: existing.pending_update.health }
      : existing) || {
      id: randomId(),
      name: '',
      name_ar: '',
      dob: '',
      estimated: true,
      sex: 'male',
      colour: 'Ginger',
      type: 'Domestic Shorthair',
      emirate: 'dubai',
      area: 'Al Barsha',
      tags: ['indoor'],
      story_en: '',
      story_ar: '',
      medical_en: '',
      medical_ar: '',
      fee: 0,
      status: 'draft',
      rescuer_id: session!.id,
      photos: [],
      created_at: new Date().toISOString(),
      health: { ...emptyHealth },
    },
  );
  const [busy, setBusy] = useState(false);
  const [errors, setErrors] = useState<string[]>([]);
  const [docFiles, setDocFiles] = useState<Record<string, File>>({});
  const uploadedDocs = useRef(new Map<File, string>());
  const [photoAlt, setPhotoAlt] = useState('');
  const [token, setToken] = useState('');
  const run = useBusy();
  const field = (k: keyof Cat, v: unknown) => setC((s) => ({ ...s, [k]: v }));
  const health = (k: keyof Health, v: unknown) =>
    setC((s) => ({ ...s, health: { ...s.health, [k]: v } }));
  async function uploadFile(file: File, bucket: string, path: string) {
    const sb = await getSupabase();
    if (!sb) throw Error('setupNeeded');
    const { error } = await sb.storage
      .from(bucket)
      .upload(session!.id + '/' + c.id + '/' + path, file, { upsert: false });
    if (error) throw error;
    return session!.id + '/' + c.id + '/' + path;
  }
  async function save(review: boolean) {
    setBusy(true);
    await run(async () => {
      const draft = structuredClone(c);
      if (!draft.name || (!draft.story_en && !draft.story_ar)) throw Error('required');
      for (const [key, file] of Object.entries(docFiles)) {
        if (
          file.size > 10 * 1024 * 1024 ||
          !['application/pdf', 'image/jpeg', 'image/png'].includes(file.type)
        )
          throw Error('documents');
        let path = uploadedDocs.current.get(file);
        if (!path) {
          path = demo
            ? 'demo/' + file.name
            : await uploadFile(
                file,
                'vet-documents',
                key +
                  '-' +
                  randomId() +
                  '.' +
                  (file.type === 'application/pdf'
                    ? 'pdf'
                    : file.type === 'image/png'
                      ? 'png'
                      : 'jpg'),
              );
          uploadedDocs.current.set(file, path);
        }
        draft.health[key as 'passport_path'] = path;
        health(key as keyof Health, path);
      }
      if (review && !harmlessListingEdit(existing, draft)) {
        const errs = gate(draft, state.settings);
        const soon =
          state.settings.coming_soon && draft.ready_from && draft.ready_from >= dubaiToday();
        const blocking = soon ? errs.filter((e) => ['photos', 'fee'].includes(e)) : errs;
        setErrors(blocking);
        if (blocking.length) throw Error('gateFailed');
      }
      await act('save_listing', { cat: draft, review, captcha_token: token });
      notify(harmlessListingEdit(existing, draft) ? t.listingUpdated : t.listingSaved);
      close();
    });
    setBusy(false);
  }
  return (
    <>
      <div className="form-heading">
        <PawPrint size={28} />
        <h2>{t.listingTitle}</h2>
        <p>{t.privateDoc}</p>
        {existing?.pending_update && <div className="info-note">{t.pendingRecordReview}</div>}
      </div>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          save(true);
        }}
      >
        <div className="form-grid">
          <Field label={t.name}>
            <input
              value={c.name}
              required
              onChange={(e) => field('name', e.target.value)}
              maxLength={80}
            />
          </Field>
          <Field label={t.nameAr}>
            <input
              dir="rtl"
              value={c.name_ar}
              onChange={(e) => field('name_ar', e.target.value)}
              maxLength={80}
            />
          </Field>
          <Field label={t.dob}>
            <input
              type="date"
              value={c.dob}
              required
              max={dubaiToday()}
              onChange={(e) => field('dob', e.target.value)}
            />
          </Field>
          <Field label={t.sex}>
            <select value={c.sex} onChange={(e) => field('sex', e.target.value)}>
              <option value="male">{t.male}</option>
              <option value="female">{t.female}</option>
            </select>
          </Field>
        </div>
        <Check
          label={t.estimate}
          checked={c.estimated}
          onChange={(e) => field('estimated', e.target.checked)}
        />
        <div className="form-grid">
          <Field label={t.breed}>
            <select value={c.type} onChange={(e) => field('type', e.target.value)}>
              {Object.entries(t.types).map(([k, v]) => (
                <option key={k} value={k}>
                  {v}
                </option>
              ))}
            </select>
          </Field>
          <Field label={t.coat}>
            <select value={c.colour} onChange={(e) => field('colour', e.target.value)}>
              {Object.entries(t.coats).map(([k, v]) => (
                <option key={k} value={k}>
                  {v}
                </option>
              ))}
            </select>
          </Field>
          <Field label={t.emirate}>
            <select
              value={c.emirate}
              onChange={(e) => {
                field('emirate', e.target.value);
                field('area', areas[e.target.value as Emirate][0]);
              }}
            >
              {emirates.map((v) => (
                <option key={v} value={v}>
                  {t.emirates[v]}
                </option>
              ))}
            </select>
          </Field>
          <Field label={t.area}>
            <select value={c.area} onChange={(e) => field('area', e.target.value)}>
              {areas[c.emirate].map((v) => (
                <option value={v} key={v}>
                  {t.areaNames[v as keyof typeof t.areaNames]}
                </option>
              ))}
            </select>
          </Field>
        </div>
        <div className="check-row">
          {tags.map((k) => (
            <Check
              key={k}
              label={t[k === 'special' ? 'specialTag' : (k as 'lap')]}
              checked={c.tags.includes(k)}
              onChange={(e) =>
                field('tags', e.target.checked ? [...c.tags, k] : c.tags.filter((v) => v !== k))
              }
            />
          ))}
        </div>
        <Field label={t.photoAlt}>
          <input value={photoAlt} onChange={(e) => setPhotoAlt(e.target.value)} />
        </Field>
        <Field label={t.photoUpload}>
          <input
            type="file"
            accept="image/jpeg,image/png,image/webp"
            multiple
            disabled={busy}
            onChange={async (e) => {
              const files = Array.from(e.target.files || []);
              setBusy(true);
              await run(async () => {
                if (!photoAlt || c.photos.length + files.length > 8) throw Error('photos');
                const photos = [...c.photos];
                for (const file of files) {
                  const blob = await cleanImage(file);
                  let url = await blobData(blob);
                  if (!demo) {
                    const sb = await getSupabase();
                    const token = (await sb!.auth.getSession()).data.session!.access_token;
                    const form = new FormData();
                    form.set(
                      'file',
                      new File([blob], blob.type === 'image/jpeg' ? 'photo.jpg' : 'photo.webp', {
                        type: blob.type,
                      }),
                    );
                    form.set('cat_id', c.id);
                    const response = await fetch('/api/media', {
                      method: 'POST',
                      headers: { Authorization: 'Bearer ' + token },
                      body: form,
                    });
                    const result: any = await response.json();
                    if (!response.ok) throw Error(result.error);
                    url = result.url;
                  }
                  photos.push({
                    url,
                    alt_en: locale === 'en' ? photoAlt : '',
                    alt_ar: locale === 'ar' ? photoAlt : '',
                  });
                }
                field('photos', photos);
              });
              setBusy(false);
            }}
          />
        </Field>
        <p className="muted small">{t.photoHelp}</p>
        <div className="upload-previews">
          {c.photos.map((p, i) => (
            <div key={i}>
              <img src={p.url} alt={p.alt_en || p.alt_ar} />
              <button
                type="button"
                aria-label={t.removePhoto}
                onClick={() =>
                  field(
                    'photos',
                    c.photos.filter((_, n) => n !== i),
                  )
                }
              >
                <Trash2 size={14} />
              </button>
              <button
                type="button"
                aria-label={t.makeCover}
                onClick={() => field('photos', [p, ...c.photos.filter((_, n) => n !== i)])}
              >
                {i === 0 ? '✓' : i + 1}
              </button>
            </div>
          ))}
        </div>
        <Field label={t.video}>
          <input
            type="file"
            accept="video/mp4,video/quicktime,.mov"
            onChange={(e) =>
              run(async () => {
                const f = e.target.files?.[0];
                if (!f) return;
                if (demo) throw Error('demoReadOnly');
                notify(t.videoPreparing);
                const config = await getConfig();
                const video = await prepareListingVideo(f, config.videoMaxBytes);
                const sb = await getSupabase();
                const token = (await sb!.auth.getSession()).data.session!.access_token;
                const form = new FormData();
                form.set('file', video);
                form.set('cat_id', c.id);
                const response = await fetch('/api/media', {
                  method: 'POST',
                  headers: { Authorization: 'Bearer ' + token },
                  body: form,
                });
                const data: any = await response.json();
                if (!response.ok) throw Error(data.error);
                field('video_url', data.url);
                notify(t.success);
              })
            }
          />
        </Field>
        {(['story_en', 'story_ar', 'medical_en', 'medical_ar'] as const).map((k, i) => (
          <Field key={k} label={[t.storyEn, t.storyAr, t.medicalEn, t.medicalAr][i]}>
            <textarea
              dir={k.endsWith('ar') ? 'rtl' : 'ltr'}
              value={c[k]}
              onChange={(e) => field(k, e.target.value)}
              maxLength={5000}
            />
          </Field>
        ))}
        <div className="form-grid">
          <Field label={t.fee}>
            <input
              type="number"
              min="0"
              max={state.settings.fee_cap}
              value={c.fee}
              onChange={(e) => field('fee', +e.target.value)}
            />
          </Field>
          <Field label={t.bondId}>
            <select
              value={c.bonded_id || ''}
              onChange={(e) => field('bonded_id', e.target.value || undefined)}
            >
              <option value="">{t.noBond}</option>
              {state.cats
                .filter(
                  (x) =>
                    x.rescuer_id === session?.id &&
                    x.id !== c.id &&
                    (!x.bonded_id || x.id === c.bonded_id),
                )
                .map((x) => (
                  <option key={x.id} value={x.id}>
                    {locale === 'ar' ? x.name_ar : x.name}
                  </option>
                ))}
            </select>
          </Field>
        </div>
        <h3>{t.health}</h3>
        <div className="form-grid">
          {(
            [
              'vet',
              'microchip',
              'chip_date',
              'rabies_date',
              'booster_due',
              'tested_at',
              'dewormed_at',
              'flea_at',
              'checked_at',
            ] as const
          ).map((k, i) => (
            <Field
              key={k}
              label={
                [
                  t.vet,
                  t.chipNumber,
                  t.chipDate,
                  t.rabiesDate,
                  t.boosterDue,
                  t.testDate,
                  t.dewormed,
                  t.flea,
                  t.checkedDate,
                ][i]
              }
            >
              <input
                type={i >= 2 ? 'date' : 'text'}
                value={c.health[k]}
                pattern={k === 'microchip' ? '[0-9]{15}' : undefined}
                onChange={(e) => health(k, e.target.value)}
              />
            </Field>
          ))}
          {[0, 1].map((n) => (
            <Field key={n} label={n === 0 ? t.fvrcp1 : t.fvrcp2}>
              <input
                type="date"
                value={c.health.fvrcp_dates[n] || ''}
                onChange={(e) =>
                  health(
                    'fvrcp_dates',
                    c.health.fvrcp_dates.map((v, i) => (i === n ? e.target.value : v)),
                  )
                }
              />
            </Field>
          ))}
          {(['fiv', 'felv'] as const).map((k) => (
            <Field key={k} label={k === 'fiv' ? 'FIV' : 'FeLV'}>
              <select value={c.health[k]} onChange={(e) => health(k, e.target.value)}>
                {(['unknown', 'negative', 'positive'] as const).map((v) => (
                  <option key={v} value={v}>
                    {t[v]}
                  </option>
                ))}
              </select>
            </Field>
          ))}
        </div>
        <Check
          label={t.neutered}
          checked={c.health.neutered}
          onChange={(e) => health('neutered', e.target.checked)}
        />
        {!c.health.neutered && (
          <>
            <Check
              label={t.exception}
              checked={c.health.exception_signed}
              onChange={(e) => health('exception_signed', e.target.checked)}
            />
            <Field label={t.spayBy}>
              <input
                type="date"
                value={c.health.spay_by || ''}
                onChange={(e) => health('spay_by', e.target.value)}
              />
            </Field>
          </>
        )}
        <div className="form-grid">
          {(['passport_path', 'certificate_path'] as const).map((k, i) => (
            <Field key={k} label={i === 0 ? t.passport : t.certificate}>
              <input
                type="file"
                accept="application/pdf,image/jpeg,image/png"
                disabled={busy}
                onChange={(e) => {
                  const file = e.target.files?.[0];
                  if (file) setDocFiles((s) => ({ ...s, [k]: file }));
                }}
              />
              {c.health[k] && <small>✓</small>}
            </Field>
          ))}
        </div>
        {state.settings.coming_soon && (
          <Field label={t.readyFrom}>
            <input
              type="date"
              value={c.ready_from || ''}
              onChange={(e) => field('ready_from', e.target.value)}
            />
          </Field>
        )}
        {errors.length > 0 && (
          <div className="info-note">
            {t.gateFailed}
            <ul>
              {errors.map((k) => (
                <li key={k}>{t[k as 'age']}</li>
              ))}
            </ul>
          </div>
        )}
        {!demo && <Captcha onToken={setToken} />}
        <div className="button-row">
          <button
            type="button"
            className="button button-outline"
            disabled={busy}
            onClick={() => save(false)}
          >
            {t.saveDraft}
          </button>
          <button className="button" disabled={busy}>
            {busy ? t.wait : harmlessListingEdit(existing, c) ? t.save : t.submitReview}
            <ArrowUpRight size={17} />
          </button>
        </div>
      </form>
    </>
  );
}
