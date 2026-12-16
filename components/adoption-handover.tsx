'use client';
import { date, type Application, type Cat } from '@/lib/domain';
import { blobData, cleanImage } from '@/lib/media';
import { Calendar, Heart } from 'lucide-react';
import { useState } from 'react';
import { Check, Field, useBusy, useQitta } from './context';

export function Handover({ app: a, cat: c }: { app: Application; cat: Cat }) {
  const { t, state, session, act, notify, locale, demo } = useQitta();
  const [body, setBody] = useState('');
  const [photo, setPhoto] = useState('');
  const [publish, setPublish] = useState(false);
  const run = useBusy();
  return (
    <div className="handover">
      <Heart size={30} />
      <h3>{t.handover}</h3>
      <p>{t.handoverDesc}</p>
      <h4>{t.registration}</h4>
      <p>
        {state.content[a.profile.emirate]?.[locale] ||
          (a.profile.emirate === 'dubai'
            ? t.dubaiStep
            : a.profile.emirate === 'abu_dhabi'
              ? t.abuDhabiStep
              : t.otherStep)}
      </p>
      {[5, 6, 7, 8].includes(new Date().getUTCMonth()) && <p className="info-note">{t.summer}</p>}
      <h4>{t.followups}</h4>
      <div className="checkin-dates">
        {[t.day3, t.week2, t.month3].map((v, i) => (
          <div key={i}>
            <Calendar size={16} />
            <span>
              {v}
              <small>
                {date(
                  new Date(
                    new Date(a.completed_at || a.created_at).getTime() + [3, 14, 90][i] * 86400000,
                  ).toISOString(),
                  locale,
                )}
              </small>
            </span>
          </div>
        ))}
      </div>
      {session?.id === a.adopter_id && (
        <form
          onSubmit={(e) => {
            e.preventDefault();
            run(async () => {
              await act('checkin', { id: a.id, body, photo, public: publish });
              setBody('');
              setPhoto('');
              notify(t.tailSaved);
            });
          }}
        >
          <Field label={t.photoPrompt}>
            <textarea
              required
              minLength={10}
              maxLength={5000}
              value={body}
              onChange={(e) => setBody(e.target.value)}
            />
            <input
              type="file"
              accept="image/jpeg,image/png,image/webp"
              onChange={(e) =>
                run(async () => {
                  const file = e.target.files?.[0];
                  if (file) setPhoto(await blobData(await cleanImage(file)));
                })
              }
            />
          </Field>
          {photo && <img className="tail-photo" src={photo} alt={body} />}
          <Check
            label={t.tailConsent}
            checked={publish}
            onChange={(e) => setPublish(e.target.checked)}
          />
          <button className="button full">{t.submit}</button>
        </form>
      )}
      {state.checkins
        .filter((x) => x.application_id === a.id)
        .map((x) => (
          <article className="panel" key={x.id}>
            {x.photo && <img className="tail-photo" src={x.photo} alt={x.body} />}
            <p>{x.body}</p>
            <small>
              {date(x.created_at, locale)} ·{' '}
              {x.moderation_status === 'pending'
                ? t.tailPending
                : x.public
                  ? t.happyTails
                  : t.privateUpdate}
            </small>
            {(session?.id === a.adopter_id || session?.role === 'admin') &&
              (x.public || x.publication_requested) && (
                <button
                  className="text-link"
                  onClick={() =>
                    run(async () => {
                      await act('unpublish_tail', { id: x.id });
                      notify(t.success);
                    })
                  }
                >
                  {t.unpublishTail}
                </button>
              )}
          </article>
        ))}
    </div>
  );
}
