import ar from '../locales/ar.ts';
import en from '../locales/en.ts';
import { date, type Locale } from './domain.ts';
export interface MailTask {
  id: string;
  kind: string;
  entity_id?: string;
  payload: Record<string, any>;
}
const escape = (v: string) =>
  v.replace(
    /[&<>"']/g,
    (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!,
  );
export function notificationEmail(task: MailTask, locale: Locale, origin: string) {
  const t = locale === 'ar' ? ar : en;
  const p = task.payload || {};
  const label = (k: string) => (typeof (t as any)[k] === 'string' ? (t as any)[k] : k);
  const cat = locale === 'ar' ? p.cat_name_ar || p.cat_name || t.cat : p.cat_name || t.cat;
  const name =
    locale === 'ar'
      ? p.rescuer_name_ar || p.rescuer_name || p.name || ''
      : p.rescuer_name || p.name || '';
  const decision =
    p.decision === 'approved'
      ? t.decisionApproved
      : p.decision === 'rejected'
        ? t.decisionRejected
        : label(p.status || p.decision || 'pending');
  const values: Record<string, string> = {
    cat,
    name,
    decision,
    note: p.note || '',
    reason:
      p.reason === 'Identity changed after approval'
        ? t.rescuerIdentityChanged
        : p.reason === 'Health record check failed'
          ? t.healthRecordFlag
          : p.reason === 'Listing copy needs review'
            ? t.listingCopyFlag
            : p.reason || '',
    queue: label(
      (
        {
          admin_rescuer: 'rescuerQueue',
          admin_listing: 'listingQueue',
          admin_report: 'flags',
          admin_tail: 'tailReview',
        } as any
      )[task.kind] || 'queue',
    ),
    kind: label(p.kind || 'followups'),
    items: (p.failing_items || []).map(label).join(' · '),
    due: p.due_at ? date(p.due_at, locale) : '',
    time: p.at
      ? new Intl.DateTimeFormat(locale === 'ar' ? 'ar-AE' : 'en-GB', {
          dateStyle: 'full',
          timeStyle: 'short',
          timeZone: 'Asia/Dubai',
        }).format(new Date(p.at))
      : '',
  };
  if (task.kind === 'meeting') values.kind = p.meeting_kind === 'home' ? t.homeCheck : t.meetGreet;
  const templates: Record<string, string> = {
    unread_chat: t.emailUnread,
    application: t.emailApplication,
    application_received: t.emailReceived,
    status: t.emailStatus,
    meeting: t.emailMeeting,
    agreement: t.emailAgreement,
    agreement_confirmation: t.emailConfirmAgreement,
    listing_live: t.emailLive,
    health_update: t.emailPause,
    health_reminder: values.due ? t.emailHealthDue : t.emailHealth,
    rescuer_review: t.emailRescuer,
    admin_rescuer: t.emailAdmin,
    admin_listing: t.emailAdmin,
    admin_report: t.emailAdmin,
    admin_tail: t.emailAdmin,
    reminder:
      p.kind === 'booster'
        ? t.emailBooster
        : p.kind === 'annual_care'
          ? t.emailAnnual
          : t.emailCheckin,
  };
  const text = (templates[task.kind] || t.notification).replace(
    /\{(\w+)\}/g,
    (_, key) => values[key] || '',
  );
  const url = new URL('/', origin);
  if (p.application_id) url.searchParams.set('application', p.application_id);
  url.searchParams.set(
    'workspace',
    task.kind.startsWith('admin_')
      ? (
          {
            admin_rescuer: 'rescuerQueue',
            admin_listing: 'listingQueue',
            admin_report: 'flags',
            admin_tail: 'tails',
          } as any
        )[task.kind]
      : ['health_update', 'health_reminder', 'listing_live'].includes(task.kind)
        ? 'cats'
        : 'applications',
  );
  const subjects: Record<string, string> = {
    unread_chat: t.unreadMessages,
    application: t.applications,
    application_received: t.applications,
    status: t.notification,
    meeting: t.scheduled,
    agreement: t.agreementSigned,
    agreement_confirmation: t.confirmAgreement,
    listing_live: t.vetVerified,
    health_update: t.paused,
    health_reminder: t.reminders,
    rescuer_review: t.forRescuers,
    reminder: t.reminders,
  };
  const subject =
    'Qitta · ' +
    (subjects[task.kind] || t.queue) +
    (p.cat_name ? ' · ' + cat : '') +
    (p.decision ? ' · ' + decision : '');
  return {
    subject,
    text,
    url: url.href,
    html: `<div dir="${locale === 'ar' ? 'rtl' : 'ltr'}" style="font-family:Arial,sans-serif;color:#1e2b23"><h2>${escape(subject)}</h2><p>${escape(text)}</p><p>${escape(t.safety)}</p><p><a href="${escape(url.href)}">${escape(t.emailOpen)}</a></p></div>`,
  };
}
export function safeError(error: unknown) {
  return (error instanceof Error ? error.message : String(error))
    .replace(/Bearer\s+\S+/gi, 'Bearer [redacted]')
    .replace(/[^\s@]+@[^\s@]+\.[^\s@]+/g, '[email]')
    .replace(/https?:\/\/\S+/g, '[url]')
    .replace(/\+?9715\d{8}/g, '[phone]')
    .slice(0, 1500);
}
