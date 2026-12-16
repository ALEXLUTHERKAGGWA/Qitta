import { withCheckinUpload } from './checkin-upload';
import { runMaintenance } from './maintenance';
import { createClient } from '@supabase/supabase-js';
import { after } from 'next/server';
import { ZodError } from 'zod';
import agreementTerms from '../contracts/adoption-v2.json';
import { agreementPdf } from './agreement';
import { storedPhoneVerified, type Application, type Locale } from './domain';
import { apiErrorKey } from './errors';
import { imageExtension, scrubImage } from './image-scrub';
import { scrubMp4 } from './mp4';
import { notificationEmail, safeError } from './notifications';
import { persistAgreementPdf } from './pdf-store';
import { appOrigin } from './site-origin';
import {
  validateAction,
  validateResourceRequest,
  validatePageCursor,
  validateTailQuery,
  validateCatalogueQuery,
  validateAdminQueue,
  validateApplicationId,
  validateDeletionRequest,
} from './validation';
import { authSessionId, deletionCodeDigest, generateDeletionCode } from './deletion-code';
import ar from '../locales/ar';
import en from '../locales/en';
import { privacyController } from './privacy-config';
import { liveAdoptionReady, supabaseEnv as env } from './site-readiness';
import { photoLimit, videoLimit } from './video-upload';
const maxVideoUploadBytes = () => (process.env.VERCEL === '1' ? photoLimit : videoLimit);
const json = (data: unknown, status = 200, cache = 'no-store') =>
  Response.json(data, {
    status,
    headers: { 'Cache-Control': cache, 'X-Content-Type-Options': 'nosniff' },
  });
function service() {
  const e = env();
  if (!e.service) throw Error('setupNeeded');
  return createClient(e.url, e.service, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}
function assert(result: { error: any }) {
  if (result.error) {
    const e = new Error(result.error.message) as Error & { details?: string[]; code?: string };
    e.code = result.error.code;
    try {
      const detail = JSON.parse(result.error.details || 'null');
      if (Array.isArray(detail))
        e.details = detail.filter((v) => typeof v === 'string' && /^[a-zA-Z]{1,40}$/.test(v));
    } catch {}
    throw e;
  }
}
let catalog: { until: number; url: string; data: any } | undefined;
async function user(req: Request) {
  const e = env();
  const token = req.headers.get('authorization')?.replace(/^Bearer\s+/i, '');
  if (!token) throw Error('securityError');
  const sb = createClient(e.url, e.key, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: 'Bearer ' + token } },
  });
  const { data, error } = await sb.auth.getUser(token);
  if (error || !data.user) throw Error('securityError');
  return { sb, user: data.user, token };
}
async function hydrate(data: any) {
  const items = [...(data.checkins || []), ...(data.happy_tails || [])];
  const paths = [
    ...new Set<string>(items.map((k) => k.photo).filter((p) => p && !p.startsWith('https://'))),
  ];
  if (paths.length) {
    const signed = await service().storage.from('checkins').createSignedUrls(paths, 900);
    assert(signed);
    const map = new Map((signed.data || []).map((v) => [v.path, v.signedUrl]));
    for (const k of items)
      if (k.photo && !k.photo.startsWith('https://')) k.photo = map.get(k.photo) || '';
  }
  return data;
}
export async function pdfFor(id: string) {
  const admin = service();
  const g = await admin.from('agreements').select('*').eq('application_id', id).single();
  assert(g);
  if (g.data.voided_at) throw Error('agreementInactive');
  if (g.data.requires_rescuer_confirmation && !g.data.rescuer_confirmed_at)
    throw Error('agreementAwaitingRescuer');
  if (g.data.document_path) return g.data.document_path;
  const a = await admin.from('applications').select('*').eq('id', id).single();
  assert(a);
  const locale = g.data.locale as Locale;
  const app: Application = {
    ...a.data,
    messages: [],
    agreement: {
      id: g.data.id,
      name: g.data.typed_name,
      at: g.data.signed_at,
      version: g.data.version,
      clauses: g.data.clauses,
      cats: g.data.cat_snapshot,
      spay_by: g.data.spay_by,
      rescuer: g.data.rescuer_snapshot,
      fee: g.data.fee_snapshot ?? undefined,
      rescuer_typed_name: g.data.rescuer_typed_name,
      rescuer_confirmed_at: g.data.rescuer_confirmed_at,
    },
  };
  const doc = await agreementPdf(app, '', locale);
  return persistAgreementPdf(admin, g.data, new Uint8Array(doc.output('arraybuffer')));
}
async function completeDeletion(admin: ReturnType<typeof service>, actorId: string) {
  for (const bucket of ['cat-media', 'vet-documents', 'checkins'])
    await removePrefix(admin, bucket, actorId);
  const deleted = await admin.auth.admin.deleteUser(actorId);
  if (deleted.error && deleted.error.code !== 'user_not_found') assert(deleted);
  assert(
    await admin
      .from('account_deletions')
      .update({ completed_at: new Date().toISOString(), last_error: null })
      .eq('actor_id', actorId),
  );
}
async function retryDeletions(admin: ReturnType<typeof service>) {
  const jobs = await admin
    .from('account_deletions')
    .select('actor_id')
    .is('completed_at', null)
    .order('requested_at')
    .limit(10);
  assert(jobs);
  for (const job of jobs.data || [])
    try {
      await completeDeletion(admin, job.actor_id);
    } catch (error) {
      console.error('qitta_deletion_retry', { actorId: job.actor_id, error: safeError(error) });
      await admin
        .from('account_deletions')
        .update({ last_error: safeError(error) })
        .eq('actor_id', job.actor_id);
    }
}
async function cron(req: Request, trusted = false, notificationsOnly = false) {
  if (
    !trusted &&
    (!process.env.CRON_SECRET ||
      req.headers.get('authorization') !== 'Bearer ' + process.env.CRON_SECRET)
  )
    return json({ error: 'securityError' }, 401);
  const admin = service();
  const maintenance = { data: trusted ? null : await runMaintenance(admin, !notificationsOnly) };
  if (!trusted) {
    assert(await admin.rpc('queue_due_chats'));
  }
  if (!trusted && !notificationsOnly) {
    catalog = undefined;
    await cleanupMedia(admin);
    await retryDeletions(admin);
  }
  if (!process.env.RESEND_API_KEY || !process.env.EMAIL_FROM)
    return json({ maintenance: maintenance.data, email: 'provider_not_configured' }, 503);
  const batch = await admin.rpc('claim_email_batch', { batch_size: trusted ? 5 : 40 });
  assert(batch);
  let sent = 0;
  const failed: string[] = [];
  for (const task of batch.data || []) {
    try {
      const recipient = await admin.auth.admin.getUserById(task.recipient_id);
      if (!recipient.data.user?.email) throw Error('recipient_missing');
      const p = await admin.from('profiles').select('locale').eq('id', task.recipient_id).single();
      const locale: Locale = p.data?.locale === 'ar' ? 'ar' : 'en';
      if (task.kind === 'unread_chat') {
        const unread = await admin.rpc('chat_email_pending', { task_id: task.id });
        assert(unread);
        if (!unread.data) {
          await admin
            .from('email_outbox')
            .update({ cancelled_at: new Date().toISOString(), lease_until: null })
            .eq('id', task.id);
          continue;
        }
      }
      const email = notificationEmail(
        task,
        locale,
        appOrigin(process.env.NEXT_PUBLIC_APP_URL) || new URL(req.url).origin,
      );
      let attachments: any[] = [];
      if (task.kind === 'agreement') {
        const agreement = await admin
          .from('agreements')
          .select('voided_at,ended_at')
          .eq('application_id', task.entity_id)
          .single();
        assert(agreement);
        if (agreement.data!.voided_at || agreement.data!.ended_at) {
          await admin
            .from('email_outbox')
            .update({ cancelled_at: new Date().toISOString(), lease_until: null })
            .eq('id', task.id);
          continue;
        }
        const file = await admin.storage.from('agreements').download(await pdfFor(task.entity_id));
        assert(file);
        attachments = [
          {
            filename: 'Qitta-adoption-agreement.pdf',
            content: Buffer.from(await file.data!.arrayBuffer()).toString('base64'),
          },
        ];
      }
      const response = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
          Authorization: 'Bearer ' + process.env.RESEND_API_KEY,
          'Content-Type': 'application/json',
          'Idempotency-Key': task.id,
        },
        body: JSON.stringify({
          from: process.env.EMAIL_FROM,
          to: [recipient.data.user.email],
          subject: email.subject,
          html: email.html,
          text: email.text + '\n\n' + email.url,
          ...(attachments.length ? { attachments } : {}),
        }),
      });
      if (!response.ok) {
        const detail = await response.text();
        throw Error('Resend HTTP ' + response.status + ' ' + detail);
      }
      assert(await admin.rpc('mark_email_delivered', { task_id: task.id }));
      sent++;
    } catch (err) {
      failed.push(task.id);
      const detail = safeError(err);
      console.error('qitta_email_failed', { taskId: task.id, error: detail });
      const result = await admin.rpc('email_failed', { task_id: task.id, details: detail });
      if (result.error)
        console.error('qitta_email_retry_failed', {
          taskId: task.id,
          error: safeError(result.error.message),
        });
    }
  }
  return json({ maintenance: maintenance.data, sent, failed });
}
async function cleanupMedia(admin: ReturnType<typeof service>) {
  const jobs = await admin
    .from('storage_cleanup_jobs')
    .select('*')
    .lte('next_attempt_at', new Date().toISOString())
    .order('created_at')
    .limit(100);
  assert(jobs);
  for (const job of jobs.data || []) {
    try {
      if (job.bucket === 'checkins') {
        const used = await admin.from('checkins').select('id').eq('photo', job.path).limit(1);
        assert(used);
        if (used.data?.length) {
          assert(await admin.from('storage_cleanup_jobs').delete().eq('id', job.id));
          assert(await admin.from('checkin_uploads').delete().eq('path', job.path));
          continue;
        }
      }
      const registered = await admin
        .from('media_assets')
        .select('public_url')
        .eq('path', job.path)
        .maybeSingle();
      assert(registered);
      if (registered.data) {
        const used = await admin.rpc('media_referenced', { asset_url: registered.data.public_url });
        assert(used);
        if (used.data) {
          assert(await admin.from('storage_cleanup_jobs').delete().eq('id', job.id));
          continue;
        }
      }
      assert(await admin.storage.from(job.bucket).remove([job.path]));
      if (job.bucket === 'cat-media')
        assert(await admin.from('media_assets').delete().eq('path', job.path));
      if (job.bucket === 'checkins')
        assert(await admin.from('checkin_uploads').delete().eq('path', job.path));
      assert(await admin.from('storage_cleanup_jobs').delete().eq('id', job.id));
    } catch (error) {
      const details = safeError(error);
      console.error('qitta_media_cleanup_failed', { id: job.id, error: details });
      assert(
        await admin
          .from('storage_cleanup_jobs')
          .update({
            attempts: job.attempts + 1,
            last_error: details,
            next_attempt_at: new Date(
              Date.now() + Math.min(21600, 60 * 2 ** Math.min(job.attempts, 12)) * 1000,
            ).toISOString(),
          })
          .eq('id', job.id),
      );
    }
  }
}
async function removePrefix(admin: any, bucket: string, prefix: string) {
  const entries: any[] = [];
  for (let offset = 0; ; offset += 1000) {
    const r = await admin.storage.from(bucket).list(prefix, { limit: 1000, offset });
    assert(r);
    entries.push(...(r.data || []));
    if ((r.data || []).length < 1000) break;
  }
  const files = [];
  for (const item of entries) {
    const path = prefix + '/' + item.name;
    if (!item.id) await removePrefix(admin, bucket, path);
    else files.push(path);
  }
  for (let n = 0; n < files.length; n += 1000)
    assert(await admin.storage.from(bucket).remove(files.slice(n, n + 1000)));
}
function boundedBody(req: Request, limit: number) {
  if (Number(req.headers.get('content-length')) > limit) throw Error('validationError');
  let bytes = 0;
  return req.body?.pipeThrough(
    new TransformStream<Uint8Array, Uint8Array>({
      transform(chunk, controller) {
        bytes += chunk.byteLength;
        if (bytes > limit) throw Error('validationError');
        controller.enqueue(chunk);
      },
    }),
  );
}

async function readSmallJson(req: Request): Promise<unknown> {
  try {
    return await new Response(boundedBody(req, 4096)).json();
  } catch {
    throw Error('validationError');
  }
}

async function sendDeletionCode(
  actor: { id: string; email?: string; email_confirmed_at?: string },
  token: string,
) {
  if (!actor.email || !actor.email_confirmed_at) throw Error('deletionEmailRequired');
  const key = process.env.RESEND_API_KEY;
  const from = process.env.EMAIL_FROM;
  if (!key || !from) throw Error('setupNeeded');
  const admin = service();
  const profile = await admin.from('profiles').select('locale').eq('id', actor.id).single();
  assert(profile);
  const session = authSessionId(token);
  const code = generateDeletionCode();
  assert(
    await admin.rpc('issue_deletion_challenge', {
      actor: actor.id,
      session_key: session,
      digest: await deletionCodeDigest(actor.id, session, code),
    }),
  );
  const t = profile.data?.locale === 'ar' ? ar : en;
  const response = await fetch('https://api.resend.com/emails', {
    method: 'POST',
    headers: { Authorization: 'Bearer ' + key, 'Content-Type': 'application/json' },
    body: JSON.stringify({
      from,
      to: [actor.email],
      subject: t.deletionCodeSubject,
      text: t.deletionCodeEmail.replace('{code}', code),
    }),
  });
  if (!response.ok) {
    console.error('qitta_delete_code_delivery_failed', { status: response.status });
    throw Error('deletionCodeDelivery');
  }
  return json({ ok: true });
}

export async function handle(req: Request) {
  const url = new URL(req.url);
  const path = url.pathname.replace('/api/', '');
  const requestId = crypto.randomUUID();
  try {
    const e = env();
    const controller = privacyController();
    const liveReady = liveAdoptionReady(e, controller !== null);
    if (path === 'diagnostics/pdf') return json({ error: 'notFound' }, 404);
    if (path === 'config' && req.method === 'GET')
      return json({
        url: liveReady ? e.url : '',
        anonKey: liveReady ? e.key : '',
        turnstileKey: process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY || '',
        configured: liveReady,
        privacy: controller,
        videoMaxBytes: maxVideoUploadBytes(),
      });
    if (path === 'agreement-terms' && req.method === 'GET') {
      if (!e.url || !e.key) return json(agreementTerms, 200, 'public, max-age=60');
      const result = await createClient(e.url, e.key, { auth: { persistSession: false } }).rpc(
        'qitta_agreement_terms',
      );
      assert(result);
      return json(result.data, 200, 'public, max-age=60');
    }
    let resourceRequest: ReturnType<typeof validateResourceRequest> | undefined;
    if (req.method === 'POST' && ['documents', 'agreement-url', 'rescuer-contact'].includes(path)) {
      resourceRequest = validateResourceRequest(await readSmallJson(req));
    }
    const tailsQuery =
      path === 'tails' && req.method === 'GET' ? validateTailQuery(url.searchParams) : null;
    const catalogueQuery =
      path === 'cats' && req.method === 'GET' ? validateCatalogueQuery(url.searchParams) : null;
    const threadMatch =
      req.method === 'GET' ? path.match(/^application\/([^/]+)(\/messages)?$/) : null;
    const applicationId = threadMatch ? validateApplicationId(threadMatch[1]) : null;
    const messageCursor = threadMatch?.[2] ? validatePageCursor(url.searchParams) : null;
    const queueQuery =
      path === 'admin-queue' && req.method === 'GET' ? validateAdminQueue(url.searchParams) : null;
    if (!e.url || !e.key) return json({ error: 'setupNeeded' }, 503);
    if (path === 'cron' && req.method === 'GET') return await cron(req);
    if (path === 'notifications' && req.method === 'GET') return await cron(req, false, true);
    if (['POST', 'DELETE'].includes(req.method)) {
      const origin = req.headers.get('origin');
      if (
        origin &&
        origin !== new URL(req.url).origin &&
        origin !== appOrigin(process.env.NEXT_PUBLIC_APP_URL)
      )
        throw Error('securityError');
    }
    if (path.startsWith('cats/') && req.method === 'GET') {
      const cid = validateApplicationId(path.slice(5));
      const r = await createClient(e.url, e.key, { auth: { persistSession: false } }).rpc(
        'qitta_public_listing',
        { cid },
      );
      assert(r);
      return json(r.data);
    }
    if (catalogueQuery) {
      const first = !url.search;
      if (first && catalog && catalog.until >= Date.now() && catalog.url === e.url)
        return json(catalog.data, 200, 'public, max-age=15, s-maxage=15');
      const result = await createClient(e.url, e.key, { auth: { persistSession: false } }).rpc(
        'qitta_catalogue',
        { filters: catalogueQuery },
      );
      assert(result);
      if (first) catalog = { data: result.data, url: e.url, until: Date.now() + 15000 };
      return json(result.data, 200, 'public, max-age=15, s-maxage=15');
    }
    if (tailsQuery) {
      const result = await createClient(e.url, e.key, { auth: { persistSession: false } }).rpc(
        'qitta_tails',
        { page_size: 6, ...tailsQuery },
      );
      assert(result);
      return json(await hydrate(result.data));
    }
    const { sb, user: u, token } = await user(req);
    if (queueQuery) {
      const result = await sb.rpc('qitta_admin_queue', queueQuery);
      assert(result);
      return json(await hydrate(result.data));
    }
    if (path === 'me' && req.method === 'GET') {
      const p = await sb.from('profiles').select('*').eq('id', u.id).single();
      if (p.error || !p.data) throw Error('securityError');
      const deleting = !!p.data.deleted_at;
      if (deleting) {
        const job = await service()
          .from('account_deletions')
          .select('completed_at')
          .eq('actor_id', u.id)
          .maybeSingle();
        if (!job.data || job.data.completed_at) throw Error('securityError');
      }
      return json({
        session: {
          id: u.id,
          role: p.data.role,
          name: p.data.full_name || u.email?.split('@')[0],
          phone_verified: storedPhoneVerified(u.phone, u.phone_confirmed_at),
          deleting,
        },
        locale: p.data.locale,
        consent: !!p.data.consent_at,
        adult: p.data.adult,
      });
    }
    if (path === 'workspace' && req.method === 'GET') {
      const r = await sb.rpc('qitta_workspace');
      assert(r);
      return json(await hydrate(r.data));
    }
    if (applicationId) {
      if (messageCursor) {
        const result = await sb.rpc('qitta_messages', { aid: applicationId, ...messageCursor });
        assert(result);
        return json(result.data);
      }
      const result = await sb.rpc('qitta_application', { aid: applicationId });
      assert(result);
      return json(await hydrate(result.data));
    }
    if (path === 'action' && req.method === 'POST') {
      if (!liveReady) throw Error('setupNeeded');
      if (+(req.headers.get('content-length') || 0) > 8 * 1024 * 1024)
        return json({ error: 'required' }, 413);
      const body = await req.text();
      if (new TextEncoder().encode(body).length > 8 * 1024 * 1024)
        return json({ error: 'validationError' }, 413);
      let input: unknown;
      try {
        input = JSON.parse(body);
      } catch {
        throw Error('validationError');
      }
      const p = validateAction(input);
      if (['apply', 'save_listing', 'save_rescuer'].includes(p.action)) {
        if (!process.env.TURNSTILE_SECRET_KEY) throw Error('setupNeeded');
        if (!p.captcha_token) throw Error('captchaNeeded');
        const checked: any = await fetch(
          'https://challenges.cloudflare.com/turnstile/v0/siteverify',
          {
            method: 'POST',
            body: new URLSearchParams({
              secret: process.env.TURNSTILE_SECRET_KEY,
              response: p.captcha_token,
            }),
          },
        ).then((r) => r.json());
        if (!checked.success) throw Error('captchaNeeded');
      }
      const admin = service();
      const submit = async () => {
        const result = await admin.rpc('qitta_action_as', { actor_id: u.id, p });
        assert(result);
        return result;
      };
      let r;
      if (p.action === 'checkin' && p.photo) {
        const match = /^data:(image\/(?:webp|jpeg));base64,([A-Za-z0-9+/=]+)$/.exec(p.photo);
        if (!match) throw Error('unsupportedImage');
        const bytes = scrubImage(new Uint8Array(Buffer.from(match[2], 'base64')), match[1]);
        if (bytes.length > 4 * 1024 * 1024) throw Error('unsupportedImage');
        const authorized = await sb
          .from('applications')
          .select('adopter_id,status')
          .eq('id', p.id)
          .single();
        assert(authorized);
        if (authorized.data!.adopter_id !== u.id || authorized.data!.status !== 'completed')
          throw Error('securityError');
        const path = u.id + '/' + p.id + '/' + crypto.randomUUID() + '.' + imageExtension(match[1]);
        p.photo = path;
        r = await withCheckinUpload(
          admin,
          { path, actorId: u.id, applicationId: p.id, bytes, mime: match[1] },
          submit,
        );
      } else r = await submit();
      if (
        [
          'save_listing',
          'publish',
          'pause_listing',
          'approve_rescuer',
          'coming_soon',
          'set_settings',
          'handover',
          'cancel_adoption',
          'return_cat',
        ].includes(p.action)
      )
        catalog = undefined;
      if (r.data?.patch) await hydrate(r.data.patch);
      // Next and the Sites compatibility runtime retain this work after the response.
      // The transaction tells us whether it actually queued email, including auto-flags.
      if (r.data?.email_queued && process.env.RESEND_API_KEY)
        after(async () => {
          try {
            await cron(req, true);
          } catch (err) {
            console.error('qitta_delivery_queued', { requestId, error: safeError(err) });
          }
        });
      return json(r.data);
    }
    if (path === 'media' && req.method === 'POST') {
      if (!liveReady) throw Error('setupNeeded');
      assert(await service().rpc('consume_media_rate', { actor_id: u.id }));
      const r = await sb.from('rescuers').select('status').eq('id', u.id).single();
      if (r.data?.status !== 'approved') throw Error('securityError');
      let form: FormData;
      try {
        form = await new Response(boundedBody(req, maxVideoUploadBytes() + 128 * 1024), {
          headers: req.headers,
        }).formData();
      } catch {
        throw Error('unsupportedMedia');
      }
      const file = form.get('file') as File;
      const cid = String(form.get('cat_id'));
      if (
        !/^[0-9a-f-]{36}$/i.test(cid) ||
        !file ||
        typeof file.arrayBuffer !== 'function' ||
        file.size > (file.type === 'video/mp4' ? maxVideoUploadBytes() : photoLimit)
      )
        throw Error('photos');
      if (!['image/webp', 'image/jpeg', 'video/mp4'].includes(file.type))
        throw Error('unsupportedMedia');
      const bytes =
        file.type === 'video/mp4'
          ? scrubMp4(new Uint8Array(await file.arrayBuffer()))
          : scrubImage(new Uint8Array(await file.arrayBuffer()), file.type);
      const key =
        u.id +
        '/' +
        cid +
        '/' +
        crypto.randomUUID() +
        '.' +
        (file.type === 'video/mp4' ? 'mp4' : imageExtension(file.type));
      const admin = service();
      assert(await admin.storage.from('cat-media').upload(key, bytes, { contentType: file.type }));
      const url = admin.storage.from('cat-media').getPublicUrl(key).data.publicUrl;
      const recorded = await admin.from('media_assets').insert({
        path: key,
        owner_id: u.id,
        cat_id: cid,
        content_type: file.type,
        public_url: url,
      });
      if (recorded.error) {
        await admin.storage.from('cat-media').remove([key]);
        assert(recorded);
      }
      return json({ url });
    }
    if (path === 'rescuer-contact' && resourceRequest) {
      const result = await sb.rpc('qitta_rescuer_contact', { rid: resourceRequest.id });
      assert(result);
      return json(result.data);
    }
    if (path === 'documents' && resourceRequest) {
      const p = resourceRequest;
      let data: any;
      if (p.pending) {
        const row = await sb
          .from('listing_updates')
          .select('health')
          .eq('cat_id', p.id)
          .maybeSingle();
        assert(row);
        data = row.data?.health;
      }
      if (!data) {
        const row = await sb.from('health_records').select('data').eq('cat_id', p.id).single();
        assert(row);
        data = row.data!.data;
      }
      const paths = [data.passport_path, data.certificate_path].filter(Boolean);
      const signed = await sb.storage.from('vet-documents').createSignedUrls(paths, 300);
      assert(signed);
      return json({ urls: (signed.data || []).map((x) => x.signedUrl) });
    }
    if (path === 'agreement-url' && resourceRequest) {
      const p = resourceRequest;
      const permitted = await sb.rpc('agreement_downloadable', { aid: p.id });
      assert(permitted);
      const signed = await sb.storage.from('agreements').createSignedUrl(await pdfFor(p.id), 300);
      assert(signed);
      return json({ url: signed.data!.signedUrl });
    }
    if (path === 'export' && req.method === 'GET') {
      const data = await sb.rpc('qitta_export');
      assert(data);
      return json(data.data);
    }
    if (path === 'account/delete-code' && req.method === 'POST')
      return await sendDeletionCode(u, token);
    if (path === 'account' && req.method === 'DELETE') {
      const admin = service();
      const { code } = validateDeletionRequest(await readSmallJson(req));
      const session = authSessionId(token);
      const authorized = await admin.rpc('authorize_account_deletion', {
        actor: u.id,
        session_key: session,
        digest: code ? await deletionCodeDigest(u.id, session, code) : null,
      });
      assert(authorized);
      if (!authorized.data) throw Error('deletionCodeInvalid');
      try {
        await completeDeletion(admin, u.id);
        return json({ ok: true });
      } catch (error) {
        await admin
          .from('account_deletions')
          .update({ last_error: safeError(error) })
          .eq('actor_id', u.id);
        console.error('qitta_deletion_retry', { requestId, error: safeError(error) });
        throw Error('deletionRetry');
      }
    }
    return json({ error: 'securityError' }, 404);
  } catch (err) {
    if (err instanceof ZodError)
      return json(
        { error: 'validationError', fields: err.issues.map((i) => i.path.join('.')), requestId },
        400,
      );
    const message = err instanceof Error ? err.message : 'error';
    const key = apiErrorKey(message);
    if (key === 'error')
      console.error('qitta_api_error', { requestId, path, error: safeError(err) });
    return json(
      { error: key, requestId, details: (err as { details?: string[] })?.details },
      key === 'error'
        ? 500
        : key === 'securityError'
          ? 403
          : key === 'rateLimit'
            ? 429
            : [
                  'listingUnavailable',
                  'reservedEditConflict',
                  'pairUnavailable',
                  'agreementChanged',
                  'agreementNotReady',
                  'healthGate',
                  'updateConflict',
                  'selfAdoption',
                  'agreementInactive',
                  'agreementAwaitingRescuer',
                  'rescuerApplicationMissing',
                  'contactUnavailable',
                ].includes(key)
              ? 409
              : 400,
    );
  }
}
