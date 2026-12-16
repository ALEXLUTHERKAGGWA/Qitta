'use client';
import { rememberOAuthCat } from '@/lib/auth-return';
import { localeCookie } from '@/lib/locale-preference';
import { demoAdopter, rescuerIds } from '@/lib/seed';
import { getSupabase } from '@/lib/supabase';
import { ArrowUpRight, PawPrint } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';
import { Check, Field, useBusy, useQitta } from './context';
// Google sign-in is OUT for v1 (Alex, 2026-12-16 — email-only registration;
// Supabase Google provider disabled). Flip to true + enable the provider in
// Supabase Auth to re-enable; button code below is kept intact.
const GOOGLE_SIGN_IN_ENABLED = false;
declare global {
  interface Window {
    turnstile?: {
      render: (el: HTMLElement, opts: Record<string, unknown>) => string;
      remove: (id: string) => void;
      reset: (id: string) => void;
    };
  }
}
export function Captcha({ onToken }: { onToken: (s: string) => void }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    let widget = '';
    let removed = false;
    async function init() {
      const c: any = await fetch('/api/config').then((r) => r.json());
      if (!c.turnstileKey) return;
      if (!document.querySelector('script[data-turnstile]')) {
        const script = document.createElement('script');
        script.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
        script.dataset.turnstile = 'true';
        script.async = true;
        const nonce = document.querySelector<HTMLScriptElement>('script[nonce]')?.nonce;
        if (nonce) script.nonce = nonce;
        document.head.appendChild(script);
        await new Promise<void>((resolve) => {
          script.onload = () => resolve();
        });
      }
      if (!removed && ref.current && window.turnstile)
        widget = window.turnstile.render(ref.current, {
          sitekey: c.turnstileKey,
          callback: onToken,
          'expired-callback': () => onToken(''),
        });
    }
    init();
    const reset = () => {
      if (widget) window.turnstile?.reset(widget);
      onToken('');
    };
    addEventListener('qitta-captcha-reset', reset);
    return () => {
      removed = true;
      removeEventListener('qitta-captcha-reset', reset);
      if (widget) window.turnstile?.remove(widget);
    };
  }, []);
  return <div ref={ref} className="captcha" />;
}

export function AuthForm() {
  const { t, demo, setSession, open, cat, close, notify, setPage, refresh, locale, syncSession } =
    useQitta();
  const [signup, setSignup] = useState(false);
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [name, setName] = useState('');
  const [adult, setAdult] = useState(false);
  const [consent, setConsent] = useState(false);
  const [busy, setBusy] = useState(false);
  const [token, setToken] = useState('');
  const run = useBusy();
  function rememberAuthLanguage() {
    document.cookie = localeCookie(locale, location.protocol === 'https:');
  }
  function demoRole(role: 'adopter' | 'rescuer') {
    const rescuer = role === 'rescuer';
    setSession({
      id: rescuer ? rescuerIds[0] : demoAdopter,
      role,
      name: rescuer ? 'Sandy Paws Collective' : 'Demo Adopter',
      email_verified: true,
    });
    close();
    setPage(rescuer ? 'workspace' : 'home');
  }
  async function help(recovery: boolean) {
    setBusy(true);
    await run(async () => {
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw Error('emailError');
      const sb = await getSupabase();
      rememberAuthLanguage();
      const result = recovery
        ? await sb!.auth.resetPasswordForEmail(email, {
            redirectTo: location.origin + '/?auth=recovery',
            captchaToken: token,
          })
        : await sb!.auth.resend({
            type: 'signup',
            email,
            options: { emailRedirectTo: location.origin, captchaToken: token },
          });
      if (result.error) throw result.error;
      notify(recovery ? t.recoverySent : t.confirmationSent);
      dispatchEvent(new Event('qitta-captcha-reset'));
    });
    setBusy(false);
  }
  return (
    <>
      <div className="form-heading">
        <PawPrint size={30} />
        <div className="eyebrow">
          {t.brand} · {t.brandArabic}
        </div>
        <h2>{t.welcome}</h2>
        <p>{t.loginDesc}</p>
      </div>
      {demo ? (
        <>
          <div className="info-note">{t.demoNotice}</div>
          <div className="demo-roles">
            {(['adopter', 'rescuer'] as const).map((role) => (
              <button
                className={'button ' + (role === 'adopter' ? '' : 'button-outline')}
                key={role}
                onClick={() => demoRole(role)}
              >
                {role === 'adopter' ? t.demoAdopter : t.demoRescuer}
                <ArrowUpRight size={16} />
              </button>
            ))}
          </div>
        </>
      ) : (
        <>
          <Check
            label={t.adultConsent}
            checked={adult}
            onChange={(e) => setAdult(e.target.checked)}
          />
          <Check
            label={t.privacyConsent}
            checked={consent}
            onChange={(e) => setConsent(e.target.checked)}
          />
          <button type="button" className="text-link small" onClick={() => open('privacy')}>
            {t.privacy}
          </button>
          {GOOGLE_SIGN_IN_ENABLED && (
            <>
              <button
                className="button button-outline full"
                disabled={!adult || !consent}
                onClick={() =>
                  run(async () => {
                    localStorage.setItem('qitta-auth-consent', new Date().toISOString());
                    rememberAuthLanguage();
                    const sb = await getSupabase();
                    rememberOAuthCat(sessionStorage, cat?.id);
                    const result = await sb!.auth.signInWithOAuth({
                      provider: 'google',
                      options: { redirectTo: new URL('/', location.origin).href },
                    });
                    if (result.error) {
                      rememberOAuthCat(sessionStorage);
                      throw result.error;
                    }
                  })
                }
              >
                <span className="google-g">G</span>
                {t.google}
              </button>
              <div className="or-line">{t.or}</div>
            </>
          )}
          <form
            onSubmit={(e) => {
              e.preventDefault();
              setBusy(true);
              run(async () => {
                const sb = await getSupabase();
                if (signup) {
                  if (!adult || !consent) throw Error('required');
                  rememberAuthLanguage();
                  const { error } = await sb!.auth.signUp({
                    email,
                    password,
                    options: {
                      data: {
                        full_name: name,
                        adult: true,
                        consent_at: new Date().toISOString(),
                        locale,
                      },
                      captchaToken: token,
                      emailRedirectTo: location.origin,
                    },
                  });
                  if (error) throw error;
                  notify(t.checkEmail);
                } else {
                  const { error } = await sb!.auth.signInWithPassword({
                    email,
                    password,
                    options: { captchaToken: token },
                  });
                  if (error) throw error;
                  const signed = await syncSession();
                  if (!signed) throw Error('securityError');
                  notify(t.signedIn);
                  if (cat) open('profile', cat);
                  else close();
                }
              }).finally(() => setBusy(false));
            }}
          >
            {signup && (
              <Field label={t.fullName}>
                <input
                  required
                  value={name}
                  onChange={(e) => setName(e.target.value)}
                  autoComplete="name"
                />
              </Field>
            )}
            <Field label={t.email}>
              <input
                dir="ltr"
                type="email"
                required
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                autoComplete="email"
              />
            </Field>
            <Field label={t.password}>
              <input
                dir="ltr"
                type="password"
                required
                minLength={signup ? 8 : 1}
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                autoComplete={signup ? 'new-password' : 'current-password'}
              />
            </Field>
            <Captcha onToken={setToken} />
            <button disabled={busy} className="button full">
              {busy ? t.wait : signup ? t.emailSignup : t.emailLogin}
              <ArrowUpRight size={16} />
            </button>
          </form>
          <div className="auth-help">
            <button disabled={busy} className="text-link" onClick={() => help(true)}>
              {t.forgotPassword}
            </button>
            <button disabled={busy} className="text-link" onClick={() => help(false)}>
              {t.resendConfirmation}
            </button>
          </div>
          <button className="auth-toggle" onClick={() => setSignup(!signup)}>
            {signup ? t.existing : t.signup}
          </button>
        </>
      )}
    </>
  );
}

export function PasswordRecoveryForm() {
  const { t, close, notify } = useQitta();
  const [password, setPassword] = useState('');
  const [busy, setBusy] = useState(false);
  const run = useBusy();
  return (
    <>
      <h2>{t.recoveryTitle}</h2>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          setBusy(true);
          run(async () => {
            const sb = await getSupabase();
            if (!sb) throw Error('setupNeeded');
            const result = await sb.auth.updateUser({ password });
            if (result.error) throw result.error;
            notify(t.passwordUpdated);
            close();
            history.replaceState(null, '', '/');
          }).finally(() => setBusy(false));
        }}
      >
        <Field label={t.newPassword}>
          <input
            dir="ltr"
            type="password"
            minLength={8}
            required
            autoComplete="new-password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
          />
        </Field>
        <button disabled={busy} className="button full">
          {busy ? t.wait : t.save}
        </button>
      </form>
    </>
  );
}
