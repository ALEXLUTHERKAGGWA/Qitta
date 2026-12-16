import { z } from 'zod';
import { areas, dubaiToday, emirates, tags } from './domain.ts';
const text = (max = 2000) => z.string().max(max);
const boundedText = (min: number, max: number) =>
  z
    .string()
    .trim()
    .refine((value) => {
      const n = Array.from(value).length;
      return n >= min && n <= max;
    });
const uuid = z.string().uuid();
const date = z
  .string()
  .regex(/^\d{4}-\d{2}-\d{2}$/)
  .refine((v) => !Number.isNaN(Date.parse(v)) && new Date(v).toISOString().slice(0, 10) === v);
const past = date.refine((v) => v <= dubaiToday());
const optionalDate = z.union([z.literal(''), date]).optional();
const health = z.object({
  fvrcp_dates: z.array(z.union([z.literal(''), past])).max(8),
  rabies_date: z.union([z.literal(''), past]),
  booster_due: z.union([z.literal(''), date]),
  vet: text(200),
  microchip: z.union([z.literal(''), z.string().regex(/^\d{15}$/)]),
  chip_date: z.union([z.literal(''), past]),
  neutered: z.boolean(),
  exception_signed: z.boolean(),
  spay_by: optionalDate,
  fiv: z.enum(['negative', 'positive', 'unknown']),
  felv: z.enum(['negative', 'positive', 'unknown']),
  tested_at: z.union([z.literal(''), past]),
  dewormed_at: z.union([z.literal(''), past]),
  flea_at: z.union([z.literal(''), past]),
  checked_at: z.union([z.literal(''), past]),
  passport_path: text(500).optional(),
  certificate_path: text(500).optional(),
});
const cat = z
  .object({
    id: uuid,
    name: text(100).min(1),
    name_ar: text(100),
    dob: past,
    estimated: z.boolean(),
    sex: z.enum(['male', 'female']),
    colour: z.enum([
      'White',
      'Black',
      'Ginger',
      'Grey',
      'Tabby',
      'Calico',
      'Black & white',
      'Cream',
      'Brown',
      'Mixed',
    ]),
    type: z.enum([
      'Domestic Shorthair',
      'Arabian Mau',
      'Persian',
      'Domestic Longhair',
      'British Shorthair',
      'Siamese',
      'Mixed',
    ]),
    emirate: z.enum(emirates),
    area: text(100),
    tags: z.array(z.enum(tags)).max(10),
    story_en: text(10000),
    story_ar: text(10000),
    medical_en: text(5000),
    medical_ar: text(5000),
    fee: z.number().finite().min(0).max(5000),
    photos: z
      .array(
        z
          .object({
            url: z.string().url().startsWith('https://').max(1000),
            alt_en: text(500),
            alt_ar: text(500),
          })
          .refine((v) => !!(v.alt_en || v.alt_ar)),
      )
      .max(8),
    video_url: z
      .union([z.literal(''), z.string().url().startsWith('https://').max(1000)])
      .optional(),
    bonded_id: z.union([z.literal(''), uuid]).optional(),
    ready_from: optionalDate,
    health,
  })
  .refine((v) => areas[v.emirate].includes(v.area))
  .refine((v) => !!(v.story_en || v.story_ar));
const profile = z.object({
  full_name: text(150).min(2),
  emirate: z.enum(emirates),
  area: text(100),
  housing: z.enum(['apartment', 'villa']),
  floor: z.number().int().min(0).max(200),
  netted: z.literal(true),
  pets_allowed: z.literal(true),
  other_pets: text(),
  kids: text(),
  hours_alone: z.number().int().min(0).max(24),
  experience: text().min(10),
  relocation_plan: text().min(20),
  adult: z.literal(true),
  consent: z.literal(true),
  contact_phone: z.union([z.literal(''), z.string().regex(/^\+9715\d{8}$/)]).optional(),
});
const settings = z
  .object({
    min_age_weeks: z.number().int().min(16).max(52),
    health_valid_days: z.number().int().min(1).max(30),
    recheck_days: z.number().int().min(1).max(183),
    fee_cap: z.number().min(0).max(5000),
    application_cap: z.number().int().min(1).max(10),
    coming_soon: z.boolean(),
    waiting_days: z.number().int().min(1).max(365),
    media_hour_limit: z.number().int().min(9).max(500).optional(),
    media_day_limit: z.number().int().min(9).max(5000).optional(),
  })
  .strict()
  .refine(
    ({ media_hour_limit, media_day_limit }) =>
      media_hour_limit === undefined ||
      media_day_limit === undefined ||
      media_hour_limit <= media_day_limit,
    { path: ['media_hour_limit'] },
  );
const id = { id: uuid };
const captcha = { captcha_token: text(5000).optional() };
const schemas: Record<string, z.ZodTypeAny> = {
  save_listing: z.object({ cat, review: z.boolean(), ...captcha }),
  save_profile: z.object({ profile }),
  set_settings: z.object({ settings }),
  set_locale: z.object({ locale: z.enum(['en', 'ar']) }),
  consent: z.object({ adult: z.literal(true), consent: z.literal(true) }),
  save_cat: z.object(id),
  publish: z.object({ ...id, reviewed: z.literal(true), revisions: z.record(uuid).optional() }),
  coming_soon: z.object({ ...id, reviewed: z.literal(true), revisions: z.record(uuid).optional() }),
  pause_listing: z.object(id),
  approve_rescuer: z.object({ ...id, approve: z.boolean() }),
  apply: z.object({ cat_id: uuid, answers: z.array(text().min(10)).min(2).max(3), ...captcha }),
  message: z.object({ ...id, text: boundedText(1, 2000) }),
  mark_read: z.object({
    ...id,
    through_no: z.number().int().nonnegative().max(Number.MAX_SAFE_INTEGER),
  }),
  change_application: z.object({
    ...id,
    status: z.enum(['reviewing', 'approved', 'declined']),
    note: text().optional(),
  }),
  withdraw: z.object(id),
  schedule: z.object({ ...id, time: z.string().datetime(), kind: z.enum(['meet', 'home']) }),
  share_contact: z.object({ ...id, contact: boundedText(3, 500) }),
  agreement: z.object({
    ...id,
    name: text(150).min(2),
    consent: z.literal(true),
    locale: z.enum(['en', 'ar']),
    version: z.number().int().positive(),
  }),
  confirm_agreement: z.object({ ...id, name: boundedText(2, 150), consent: z.literal(true) }),
  handover: z.object(id),
  cancel_adoption: z.object({ ...id, reason: boundedText(0, 2000).optional() }),
  return_cat: z.object({ ...id, reason: boundedText(5, 2000) }),
  checkin: z.object({
    ...id,
    body: boundedText(10, 5000),
    photo: text(6 * 1024 * 1024).optional(),
    public: z.boolean(),
  }),
  report: z.object({
    target_id: uuid,
    target_type: z.enum(['cat', 'rescuer', 'application', 'user']),
    reason: boundedText(3, 5000),
  }),
  resolve: z.object(id),
  moderate_tail: z.object({ ...id, approve: z.boolean() }),
  unpublish_tail: z.object(id),
  set_content: z.object({
    key: z.enum(['proof', 'uae', ...emirates]),
    en: text(20000).min(1),
    ar: text(20000).min(1),
  }),
  save_rescuer: z.object({
    rescuer: z.object({
      name: text(150).min(2),
      name_ar: text(150),
      kind: z.enum(['individual', 'group']),
      emirates: z.array(z.enum(emirates)).min(1).max(7),
      instagram: text(500),
      website: text(500),
      clinic: text(200).min(3),
      whatsapp: z.string().regex(/^\+9715\d{8}$/),
      whatsapp_public: z.boolean(),
      cats_in_care: z.number().int().min(0).max(500),
      vet_reference: text(500),
      id_proof_path: text(500),
    }).refine(
      (r) => !!(r.instagram || r.website || r.vet_reference.trim() || r.id_proof_path),
      { message: 'proofRequired' },
    ),
    ...captcha,
  }),
};
export function validateAction(value: unknown): any {
  const { action } = z.object({ action: z.string() }).parse(value);
  const schema = schemas[action];
  if (!schema) throw Error('validationError');
  return { action, ...schema.parse(value) };
}

const resourceRequest = z.object({ id: uuid, pending: z.boolean().optional() });

export function validateResourceRequest(value: unknown) {
  return resourceRequest.parse(value);
}

const pageCursor = z
  .object({
    before_at: z.string().datetime({ offset: true }).optional(),
    before_id: uuid.optional(),
  })
  .refine((v) => !!v.before_at === !!v.before_id);

export function validatePageCursor(params: URLSearchParams) {
  return pageCursor.parse(Object.fromEntries(params));
}
export function validateTailQuery(params: URLSearchParams) {
  const cursor = validatePageCursor(params);
  const cat = uuid.optional().parse(params.get('cat') ?? undefined);
  return { ...cursor, cat_filter: cat };
}
export function validateApplicationId(value: string) {
  return uuid.parse(value);
}
const catalogueQuery = z.object({
  tab: z.enum(['all', 'bonded', 'waiting']).optional(),
  emirate: z.enum(emirates).optional(),
  age: z.enum(['kitten', 'adult', 'senior']).optional(),
  sex: z.enum(['male', 'female']).optional(),
  sort: z.enum(['newest', 'longest']).optional(),
  special: z.literal('true').optional(),
  travel: z.literal('true').optional(),
  tags: z
    .array(z.enum(['kids', 'cats', 'dogs']))
    .max(3)
    .optional(),
  maxFee: z.coerce.number().finite().min(0).max(5000).optional(),
  query: text(100).optional(),
  offset: z.coerce.number().int().min(0).max(1_000_000).optional(),
});
export function validateCatalogueQuery(params: URLSearchParams) {
  const values = Object.fromEntries(params);
  return catalogueQuery.parse({ ...values, tags: values.tags?.split(',') });
}
export function validateAdminQueue(params: URLSearchParams) {
  const queue = z
    .enum(['rescuerQueue', 'listingQueue', 'flags', 'tails', 'applications', 'stats', 'audit'])
    .parse(params.get('queue'));
  return { queue, ...validatePageCursor(params) };
}

export function validateDeletionRequest(value: unknown) {
  return z
    .object({
      code: z
        .string()
        .regex(/^\d{6}$/)
        .optional(),
    })
    .parse(value);
}
