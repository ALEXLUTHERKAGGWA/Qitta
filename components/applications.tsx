'use client';
import { applyPatch } from '@/lib/state-patch';
import { date, type Application, type Cat } from '@/lib/domain';
import { api } from '@/lib/supabase';
import { ArrowUpRight, Calendar, CheckCircle2, Flag, Send, ShieldCheck } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';
import { Agreement } from './adoption-agreement';
import { Handover } from './adoption-handover';
import { Empty, Field, useBusy, useQitta } from './context';
export function ApplicationPanel() {
  const { t, state, session, selectedApp, setSelectedApp, locale, demo, setState, notify } =
    useQitta();
  useEffect(() => {
    if (!selectedApp || demo) return;
    let alive = true;
    api('application/' + selectedApp)
      .then((data) => {
        if (alive)
          setState((s) =>
            applyPatch(
              s,
              {
                apps: [data.application],
                cats: data.cats,
                checkins: data.checkins,
              },
              session?.id,
            ),
          );
      })
      .catch(() => {
        if (alive) notify(t.error);
      });
    return () => {
      alive = false;
    };
  }, [selectedApp, demo]);
  const apps = state.apps.filter(
    (a) =>
      session?.role === 'admin' ||
      a.adopter_id === session?.id ||
      state.cats.find((c) => c.id === a.cat_id)?.rescuer_id === session?.id,
  );
  const selected = apps.find((a) => a.id === selectedApp);
  return (
    <>
      <div className="panel-title">
        <h2>{t.applications}</h2>
        <span className="count-pill">{apps.length}</span>
      </div>
      {apps.length === 0 ? (
        <Empty title={t.noApplications} body={t.noApplicationsDesc} />
      ) : (
        <>
          <div className="application-list">
            {apps.map((a) => {
              const c = state.cats.find((c) => c.id === a.cat_id);
              return (
                <button
                  className={'application-row ' + (selectedApp === a.id ? 'selected' : '')}
                  key={a.id}
                  onClick={() => setSelectedApp(a.id)}
                >
                  <img
                    src={c?.photos[0]?.url}
                    alt={locale === 'ar' ? c?.photos[0]?.alt_ar : c?.photos[0]?.alt_en}
                  />
                  <span>
                    <strong>{locale === 'ar' ? c?.name_ar : c?.name}</strong>
                    <small>
                      {session && c?.rescuer_id === session.id && a.adopter_id !== session.id
                        ? a.profile.full_name
                        : date(a.created_at, locale)}
                    </small>
                  </span>
                  <span className={'status-badge ' + a.status}>
                    {(t as any)[a.status] || a.status}
                  </span>
                  {!!a.unread_count && (
                    <span className="count-pill" aria-label={t.unreadMessages}>
                      {a.unread_count}
                    </span>
                  )}
                  <ArrowUpRight size={17} />
                </button>
              );
            })}
          </div>
          {selected && <ApplicationDetail key={selected.id} app={selected} />}
        </>
      )}
    </>
  );
}

export function ApplicationDetail({ app: a }: { app: Application }) {
  const { t, state, session, act, notify, locale, demo, setState, page, selectedApp } = useQitta();
  const [confirmApproval, setConfirmApproval] = useState(false);
  const [olderBusy, setOlderBusy] = useState(false);
  const [text, setText] = useState('');
  const [meeting, setMeeting] = useState('');
  const [kind, setKind] = useState('meet');
  const [contact, setContact] = useState('');
  const [note, setNote] = useState(t.declineTemplate);
  const run = useBusy();
  const readSent = useRef(0);
  useEffect(() => {
    if (demo || page !== 'workspace' || selectedApp !== a.id) return;
    const read = () => {
      if (document.visibilityState !== 'visible') return;
      const through = Math.max(0, ...a.messages.map((m) => m.message_no || 0));
      if (through > Math.max(a.last_read_no || 0, readSent.current)) {
        readSent.current = through;
        act('mark_read', { id: a.id, through_no: through }).catch(() => {
          readSent.current = 0;
        });
      }
    };
    read();
    document.addEventListener('visibilitychange', read);
    return () => document.removeEventListener('visibilitychange', read);
  }, [a.id, a.messages, a.last_read_no, page, selectedApp, demo]);
  const c = state.cats.find((c) => c.id === a.cat_id);
  const rescuer =
    (state.cats.find((c) => c.id === a.cat_id)?.rescuer_id === session?.id ||
      session?.role === 'admin') &&
    a.adopter_id !== session?.id;
  return (
    <div className="application-detail">
      <div className="panel-title">
        <h3>{rescuer ? a.profile.full_name : t.chat}</h3>
        <span className="status-badge">{(t as any)[a.status]}</span>
      </div>
      {rescuer && (
        <>
          <div className="profile-summary">
            <span>
              {t.emirates[a.profile.emirate]} · {a.profile.area}
            </span>
            <span>
              {a.profile.housing === 'apartment' ? t.apartment : t.villa} · {t.floor}{' '}
              {a.profile.floor}
            </span>
            <span>
              {t.hours}: {a.profile.hours_alone}
            </span>
            <span>✓ {t.netted}</span>
            <span>✓ {t.petsAllowed}</span>
            <span>
              {t.otherPets}: {a.profile.other_pets}
            </span>
            <span>
              {t.kidsHome}: {a.profile.kids}
            </span>
          </div>
          <h4>{t.experience}</h4>
          <p>{a.profile.experience}</p>
          <h4>{t.relocation}</h4>
          <p>{a.profile.relocation_plan}</p>
          {a.answers.map((answer, i) => (
            <div key={i}>
              <h4>{[t.q1, t.q2, t.q3][i]}</h4>
              <p>{answer}</p>
            </div>
          ))}
        </>
      )}
      {a.note && <div className="info-note">{a.note}</div>}
      {a.scheduled_at && (
        <div className="info-note">
          <Calendar size={18} />
          {a.meeting_kind === 'home' ? t.homeCheck : t.meetGreet} ·{' '}
          {new Intl.DateTimeFormat(locale === 'ar' ? 'ar-AE' : 'en-GB', {
            dateStyle: 'short',
            timeStyle: 'short',
            timeZone: 'Asia/Dubai',
          }).format(new Date(a.scheduled_at))}
        </div>
      )}
      {a.contact_shared && <p className="info-note">{a.contact_text}</p>}
      <div className="chat-box">
        <div className="safety-note">
          <ShieldCheck size={17} />
          {t.safety}
        </div>
        <p className="muted small">{a.contact_shared ? t.chatSafety : t.contactHidden}</p>
        <div className="messages" aria-live="polite">
          {a.has_older_messages && (
            <button
              disabled={olderBusy || !a.messages.length}
              className="text-link"
              onClick={() => {
                setOlderBusy(true);
                run(async () => {
                  const first = a.messages[0];
                  const data = await api(
                    'application/' +
                      a.id +
                      '/messages?before_at=' +
                      encodeURIComponent(first.created_at) +
                      '&before_id=' +
                      first.id,
                  );
                  setState((s) => ({
                    ...s,
                    apps: s.apps.map((app) =>
                      app.id === a.id
                        ? {
                            ...app,
                            has_older_messages: data.has_older_messages,
                            messages: [
                              ...data.messages,
                              ...app.messages.filter(
                                (m) => !data.messages.some((old: any) => old.id === m.id),
                              ),
                            ],
                          }
                        : app,
                    ),
                  }));
                }).finally(() => setOlderBusy(false));
              }}
            >
              {olderBusy ? t.wait : t.olderMessages}
            </button>
          )}
          {a.messages.map((m) => (
            <div className={'message ' + (m.sender_id === session?.id ? 'own' : '')} key={m.id}>
              <p>{m.text}</p>
              <small>
                {new Intl.DateTimeFormat(locale === 'ar' ? 'ar-AE' : 'en-GB', {
                  timeStyle: 'short',
                  timeZone: 'Asia/Dubai',
                }).format(new Date(m.created_at))}
              </small>
            </div>
          ))}
        </div>
        {!['declined', 'withdrawn', 'cancelled', 'returned'].includes(a.status) && (
          <form
            className="message-compose"
            onSubmit={(e) => {
              e.preventDefault();
              run(async () => {
                await act('message', { id: a.id, text });
                setText('');
              });
            }}
          >
            <input
              aria-label={t.message}
              placeholder={t.message}
              value={text}
              onChange={(e) => setText(e.target.value)}
              required
              maxLength={2000}
            />
            <button className="icon-button" aria-label={t.send}>
              <Send size={19} />
            </button>
          </form>
        )}
        <ConversationReport id={a.id} />
      </div>
      {rescuer && ['pending', 'reviewing'].includes(a.status) && (
        <div className="review-actions">
          <Field label={t.notes}>
            <textarea value={note} onChange={(e) => setNote(e.target.value)} />
          </Field>
          <div className="button-row">
            <button
              className="button button-outline"
              onClick={() =>
                run(async () => {
                  await act('change_application', { id: a.id, status: 'declined', note });
                  notify(t.success);
                })
              }
            >
              {t.decline}
            </button>
            <button className="button" onClick={() => setConfirmApproval(true)}>
              {t.approve}
              <CheckCircle2 size={17} />
            </button>
          </div>
          {confirmApproval && (
            <div className="panel" role="alertdialog" aria-label={t.approveConfirm}>
              <h4>{t.approveConfirm}</h4>
              <p>{t.approveConsequences}</p>
              <div className="button-row">
                <button className="button button-outline" onClick={() => setConfirmApproval(false)}>
                  {t.close}
                </button>
                <button
                  className="button"
                  onClick={() =>
                    run(async () => {
                      await act('change_application', { id: a.id, status: 'approved' });
                      setConfirmApproval(false);
                      notify(t.success);
                    })
                  }
                >
                  {t.approve}
                </button>
              </div>
            </div>
          )}
        </div>
      )}
      {rescuer &&
        !['declined', 'withdrawn', 'completed', 'cancelled', 'returned'].includes(a.status) && (
          <details className="schedule-panel">
            <summary>{t.schedule}</summary>
            <Field label={t.meetingKind}>
              <select value={kind} onChange={(e) => setKind(e.target.value)}>
                <option value="meet">{t.meetGreet}</option>
                <option value="home">{t.homeCheck}</option>
              </select>
            </Field>
            <Field label={t.meetingTime}>
              <input
                type="datetime-local"
                value={meeting}
                onChange={(e) => setMeeting(e.target.value)}
              />
            </Field>
            <button
              className="button button-small"
              disabled={!meeting}
              onClick={() =>
                run(async () => {
                  await act('schedule', {
                    id: a.id,
                    time: new Date(meeting + '+04:00').toISOString(),
                    kind,
                  });
                  notify(t.scheduled);
                })
              }
            >
              {t.schedule}
            </button>
            <Field label={t.contactDetails}>
              <input
                minLength={3}
                maxLength={500}
                value={contact}
                onChange={(e) => setContact(e.target.value)}
              />
            </Field>
            <button
              className="button button-outline button-small"
              disabled={Array.from(contact.trim()).length < 3}
              onClick={() =>
                run(async () => {
                  await act('share_contact', { id: a.id, contact });
                  notify(t.success);
                })
              }
            >
              {t.shareContact}
            </button>
          </details>
        )}
      {!rescuer && ['pending', 'reviewing'].includes(a.status) && (
        <button
          className="text-link danger"
          onClick={() =>
            run(async () => {
              await act('withdraw', { id: a.id });
              notify(t.success);
            })
          }
        >
          {t.withdraw}
        </button>
      )}
      {!c && <div className="info-note">{t.applicationCatUnavailable}</div>}
      {c &&
        ['approved', 'cancelled', 'completed', 'returned'].includes(a.status) &&
        a.agreement && <Agreement app={a} cat={c} />}{' '}
      {c && a.status === 'approved' && !a.agreement && <Agreement app={a} cat={c} />}{' '}
      {c && a.status === 'completed' && <Handover app={a} cat={c} />}
      <LifecycleActions app={a} />
    </div>
  );
}

function ConversationReport({ id }: { id: string }) {
  const { t, act, notify } = useQitta();
  const [expanded, setExpanded] = useState(false);
  const [reason, setReason] = useState('');
  const run = useBusy();

  return (
    <div>
      <button
        type="button"
        className="button button-outline"
        aria-expanded={expanded}
        onClick={() => setExpanded(!expanded)}
      >
        <Flag size={16} />
        {t.reportConversation}
      </button>
      {expanded && (
        <form
          onSubmit={(event) => {
            event.preventDefault();
            run(async () => {
              const trimmed = reason.trim();
              if (Array.from(trimmed).length < 3) throw Error('validationError');
              await act('report', { target_type: 'application', target_id: id, reason: trimmed });
              setExpanded(false);
              setReason('');
              notify(t.success);
            });
          }}
        >
          <Field label={t.reportReason}>
            <textarea
              required
              minLength={3}
              maxLength={5000}
              value={reason}
              onChange={(event) => setReason(event.target.value)}
            />
          </Field>
          <button className="button">{t.report}</button>
        </form>
      )}
    </div>
  );
}

export function LifecycleActions({ app }: { app: Application }) {
  const { t, session, act, notify, state } = useQitta();
  const [reason, setReason] = useState('');
  const run = useBusy();
  const owner = state.cats.find((c) => c.id === app.cat_id)?.rescuer_id;
  const canReturn = owner === session?.id || session?.role === 'admin';
  if (app.status !== 'approved' && !(app.status === 'completed' && canReturn)) return null;
  const returning = app.status === 'completed';
  const minimum = returning ? 5 : 1;
  return (
    <section className="panel">
      <h3>{returning ? t.returnCat : t.cancelAdoption}</h3>
      <p>{returning ? t.returnHelp : t.cancelHelp}</p>
      <form
        onSubmit={(e) => {
          e.preventDefault();
          run(async () => {
            const trimmed = reason.trim();
            if (Array.from(trimmed).length < minimum)
              throw Error(returning ? 'returnReasonShort' : 'required');
            await act(returning ? 'return_cat' : 'cancel_adoption', {
              id: app.id,
              reason: trimmed,
            });
            notify(t.success);
          });
        }}
      >
        <Field label={returning ? t.returnReason : t.cancelReason}>
          <textarea
            required
            minLength={minimum}
            maxLength={2000}
            value={reason}
            onChange={(e) => setReason(e.target.value)}
          />
        </Field>
        <button className="button button-outline">
          {returning ? t.returnCat : t.cancelAdoption}
        </button>
      </form>
    </section>
  );
}
