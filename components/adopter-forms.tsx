'use client';
import {
  areas,
  emirates,
  normalizePhone,
  validPhone,
  type AdopterProfile,
  type Cat,
  type Emirate,
} from '@/lib/domain';
import { ArrowUpRight, PawPrint, ShieldCheck } from 'lucide-react';
import { useState } from 'react';
import { Captcha } from './auth-forms';
import { Check, Field, useBusy, useQitta } from './context';
export function ProfileForm() {
  const { t, state, session, act, cat, open, close, notify } = useQitta();
  const [p, setP] = useState<AdopterProfile>(
    state.profile || {
      full_name: session?.name || '',
      emirate: 'dubai',
      area: 'Al Barsha',
      housing: 'apartment',
      floor: 0,
      netted: false,
      pets_allowed: false,
      other_pets: '',
      kids: '',
      hours_alone: 4,
      experience: '',
      relocation_plan: '',
      adult: false,
      consent: false,
      contact_phone: '',
    },
  );
  const [busy, setBusy] = useState(false);
  const run = useBusy();
  const set = (k: keyof AdopterProfile, v: unknown) => setP((s) => ({ ...s, [k]: v }));
  return (
    <>
      <div className="form-heading">
        <HomeIcon />
        <h2>{t.profileTitle}</h2>
        <p>{t.profileDesc}</p>
      </div>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          setBusy(true);
          run(async () => {
            if (!p.adult || !p.consent || !p.netted || !p.pets_allowed)
              throw Error('profileIncomplete');
            const contactPhone = (p.contact_phone || '').trim();
            if (contactPhone && !validPhone(contactPhone)) throw Error('phoneError');
            await act('save_profile', {
              profile: { ...p, contact_phone: contactPhone ? normalizePhone(contactPhone) : '' },
            });
            notify(t.success);
            if (cat) open('apply', cat);
            else close();
          }).finally(() => setBusy(false));
        }}
      >
        <div className="form-grid">
          <Field label={t.fullName}>
            <input
              value={p.full_name}
              required
              onChange={(e) => set('full_name', e.target.value)}
              autoComplete="name"
            />
          </Field>
          <Field label={t.contactPhone}>
            <input
              dir="ltr"
              type="tel"
              inputMode="tel"
              autoComplete="tel"
              placeholder="+971 5X XXX XXXX"
              value={p.contact_phone || ''}
              onChange={(e) => set('contact_phone', e.target.value)}
            />
            <small>{t.contactPhoneHint}</small>
          </Field>
          <Field label={t.emirate}>
            <select
              value={p.emirate}
              onChange={(e) => {
                set('emirate', e.target.value);
                set('area', areas[e.target.value as Emirate][0]);
              }}
            >
              {emirates.map((v) => (
                <option value={v} key={v}>
                  {t.emirates[v]}
                </option>
              ))}
            </select>
          </Field>
          <Field label={t.area}>
            <select value={p.area} onChange={(e) => set('area', e.target.value)}>
              {areas[p.emirate].map((v) => (
                <option value={v} key={v}>
                  {t.areaNames[v as keyof typeof t.areaNames] || v}
                </option>
              ))}
            </select>
          </Field>
          <Field label={t.housing}>
            <select value={p.housing} onChange={(e) => set('housing', e.target.value)}>
              <option value="apartment">{t.apartment}</option>
              <option value="villa">{t.villa}</option>
            </select>
          </Field>
          <Field label={t.floor}>
            <input
              type="number"
              min="0"
              max="200"
              value={p.floor}
              onChange={(e) => set('floor', +e.target.value)}
            />
          </Field>
          <Field label={t.hours}>
            <input
              type="number"
              min="0"
              max="24"
              required
              value={p.hours_alone}
              onChange={(e) => set('hours_alone', +e.target.value)}
            />
          </Field>
          <Field label={t.otherPets}>
            <input
              required
              value={p.other_pets}
              onChange={(e) => set('other_pets', e.target.value)}
            />
          </Field>
          <Field label={t.kidsHome}>
            <input required value={p.kids} onChange={(e) => set('kids', e.target.value)} />
          </Field>
        </div>
        <Check
          label={t.netted}
          checked={p.netted}
          onChange={(e) => set('netted', e.target.checked)}
          required
        />
        <Check
          label={t.petsAllowed}
          checked={p.pets_allowed}
          onChange={(e) => set('pets_allowed', e.target.checked)}
          required
        />
        <Field label={t.experience}>
          <textarea
            required
            minLength={10}
            value={p.experience}
            onChange={(e) => set('experience', e.target.value)}
          />
        </Field>
        <Field label={t.relocation}>
          <textarea
            required
            minLength={20}
            value={p.relocation_plan}
            onChange={(e) => set('relocation_plan', e.target.value)}
          />
        </Field>
        <Check
          label={t.adultConsent}
          checked={p.adult}
          onChange={(e) => set('adult', e.target.checked)}
          required
        />
        <Check
          label={t.privacyConsent}
          checked={p.consent}
          onChange={(e) => set('consent', e.target.checked)}
          required
        />
        <button className="button full" disabled={busy}>
          {busy ? t.wait : t.profileSave}
          <ArrowUpRight size={16} />
        </button>
      </form>
    </>
  );
}

export function HomeIcon() {
  return <PawPrint size={28} />;
}

export function ApplyForm({ cat }: { cat: Cat }) {
  const { t, locale, act, notify, close, setPage, setSelectedApp, demo } = useQitta();
  const [answers, setAnswers] = useState(['', '', '']);
  const [token, setToken] = useState('');
  const [busy, setBusy] = useState(false);
  const run = useBusy();
  return (
    <>
      <div className="application-cat">
        <img
          src={cat.photos[0]?.url}
          alt={locale === 'ar' ? cat.photos[0]?.alt_ar : cat.photos[0]?.alt_en}
        />
        <span>
          <small>{t.apply}</small>
          <h2>{locale === 'ar' ? cat.name_ar : cat.name}</h2>
        </span>
      </div>
      <h3>{t.questions}</h3>
      {cat.bonded_id && <p className="info-note">{t.bondedNote}</p>}
      {cat.status === 'coming_soon' && <p className="info-note">{t.reservationOnly}</p>}
      <form
        onSubmit={(e) => {
          e.preventDefault();
          setBusy(true);
          run(async () => {
            const app = await act('apply', { cat_id: cat.id, answers, captcha_token: token });
            notify(t.applicationSent);
            if (app?.id) setSelectedApp(app.id);
            close();
            setPage('workspace');
          }).finally(() => setBusy(false));
        }}
      >
        {[t.q1, t.q2, t.q3].map((q, i) => (
          <Field key={i} label={q}>
            <textarea
              required
              minLength={10}
              maxLength={2000}
              value={answers[i]}
              onChange={(e) => setAnswers((a) => a.map((v, j) => (j === i ? e.target.value : v)))}
            />
          </Field>
        ))}
        <div className="safety-note">
          <ShieldCheck size={18} />
          {t.safety}
        </div>
        {!demo && <Captcha onToken={setToken} />}
        <button disabled={busy} className="button full">
          {busy ? t.wait : t.sendApplication}
          <ArrowUpRight size={16} />
        </button>
      </form>
    </>
  );
}
