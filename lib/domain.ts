export type Locale = 'en' | 'ar';
export type Role = 'adopter' | 'rescuer' | 'admin';
export type CatStatus =
  'draft' | 'in_review' | 'available' | 'reserved' | 'adopted' | 'paused' | 'coming_soon';
export const emirates = [
  'dubai',
  'abu_dhabi',
  'sharjah',
  'ajman',
  'ras_al_khaimah',
  'fujairah',
  'umm_al_quwain',
] as const;
export type Emirate = (typeof emirates)[number];
export const areas: Record<Emirate, string[]> = {
  dubai: ['Al Barsha', 'JVC', 'Dubai Marina', 'Mirdif', 'Deira', 'Other'],
  abu_dhabi: ['Al Reem Island', 'Khalifa City', 'Al Raha', 'Al Ain', 'Other'],
  sharjah: ['Al Majaz', 'Al Nahda', 'Muwaileh', 'Other'],
  ajman: ['Al Nuaimiya', 'Al Rashidiya', 'Al Jurf', 'Other'],
  ras_al_khaimah: ['Al Hamra', 'Mina Al Arab', 'Other'],
  fujairah: ['City Centre', 'Dibba', 'Other'],
  umm_al_quwain: ['Al Salamah', 'Al Raas', 'Other'],
};
export const tags = [
  'lap',
  'playful',
  'shy',
  'calm',
  'chatty',
  'kids',
  'cats',
  'dogs',
  'indoor',
  'special',
] as const;
export interface Cat {
  id: string;
  name: string;
  name_ar: string;
  dob: string;
  estimated: boolean;
  sex: 'male' | 'female';
  colour: string;
  type: string;
  emirate: Emirate;
  area: string;
  tags: string[];
  story_en: string;
  story_ar: string;
  medical_en: string;
  medical_ar: string;
  fee: number;
  status: CatStatus;
  rescuer_id: string;
  photos: { url: string; alt_en: string; alt_ar: string }[];
  video_url?: string;
  bonded_id?: string;
  created_at: string;
  published_at?: string | null;
  pending_update?: { revision: string; data: Partial<Cat>; health: Health; submitted_at: string };
  health: Health;
  ready_from?: string;
  happy_tails?: string;
}
export interface Health {
  fvrcp_dates: string[];
  rabies_date: string;
  booster_due: string;
  vet: string;
  microchip: string;
  chip_date: string;
  neutered: boolean;
  exception_signed: boolean;
  spay_by?: string;
  fiv: 'negative' | 'positive' | 'unknown';
  felv: 'negative' | 'positive' | 'unknown';
  tested_at: string;
  dewormed_at: string;
  flea_at: string;
  checked_at: string;
  verified_at?: string;
  passport_path?: string;
  certificate_path?: string;
}
export interface Settings {
  min_age_weeks: number;
  health_valid_days: number;
  recheck_days: number;
  fee_cap: number;
  application_cap: number;
  coming_soon: boolean;
  waiting_days: number;
  media_hour_limit: number;
  media_day_limit: number;
}
export const defaultSettings: Settings = {
  min_age_weeks: 16,
  health_valid_days: 30,
  recheck_days: 183,
  fee_cap: 750,
  application_cap: 3,
  coming_soon: false,
  waiting_days: 60,
  media_hour_limit: 32,
  media_day_limit: 64,
};
export function dubaiToday(now = new Date()) {
  const parts = new Intl.DateTimeFormat('en-CA-u-ca-gregory-nu-latn', {
    timeZone: 'Asia/Dubai',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).formatToParts(now);
  const get = (type: string) => parts.find((p) => p.type === type)!.value;
  return get('year') + '-' + get('month') + '-' + get('day');
}
export function storedPhoneVerified(phone: string | undefined, confirmed: unknown) {
  return !!confirmed && validPhone(phone || '');
}
export function ageMonths(dob: string, now = new Date()) {
  const born = dob.split('-').map(Number),
    today = dubaiToday(now).split('-').map(Number);
  return Math.max(0, (today[0] - born[0]) * 12 + today[1] - born[1] - (today[2] < born[2] ? 1 : 0));
}
export function date(d: string, locale: Locale = 'en') {
  if (!d || Number.isNaN(new Date(d).getTime())) return '–';
  return new Intl.DateTimeFormat(locale === 'ar' ? 'ar-AE' : 'en-GB', {
    day: '2-digit',
    month: '2-digit',
    year: 'numeric',
    timeZone: 'Asia/Dubai',
  }).format(new Date(d));
}
export function daysAgo(d: string, now = new Date()) {
  return Math.max(0, Math.floor((now.getTime() - new Date(d).getTime()) / 86400000));
}
export function asciiDigits(value: string) {
  return value.replace(/[٠-٩۰-۹]/g, (digit) =>
    String(digit.charCodeAt(0) - (digit >= '۰' ? 0x06f0 : 0x0660)),
  );
}

export function normalizePhone(value: string) {
  const cleaned = asciiDigits(value)
    .replace(/[\s()-]/g, '')
    .replace(/^00971/, '+971');
  return /^05\d{8}$/.test(cleaned)
    ? '+971' + cleaned.slice(1)
    : /^9715\d{8}$/.test(cleaned)
      ? '+' + cleaned
      : cleaned;
}
export function validPhone(value: string) {
  return /^\+9715\d{8}$/.test(normalizePhone(value));
}
export function travelReady(h: Health) {
  return !!h.chip_date && !!h.rabies_date && h.chip_date <= h.rabies_date;
}
export function gate(cat: Cat, settings = defaultSettings, now = new Date(), publish = true) {
  const h = cat.health;
  const today = dubaiToday(now);
  const errors: string[] = [];
  if (
    !cat.dob ||
    Number.isNaN(new Date(cat.dob).getTime()) ||
    (new Date(today).getTime() - new Date(cat.dob).getTime()) / 604800000 < settings.min_age_weeks
  )
    errors.push('age');
  if (
    h.fvrcp_dates.length < 2 ||
    h.fvrcp_dates.some((d) => !d || d > today) ||
    !h.rabies_date ||
    h.rabies_date > today ||
    !h.booster_due ||
    h.booster_due < today
  )
    errors.push('vaccines');
  if (!/^\d{15}$/.test(h.microchip) || !h.chip_date || h.chip_date > today)
    errors.push('microchip');
  if (!h.neutered && !(h.exception_signed && h.spay_by && h.spay_by >= today))
    errors.push('neutered');
  if (h.fiv === 'unknown' || h.felv === 'unknown' || !h.tested_at || h.tested_at > today)
    errors.push('tested');
  if (!h.dewormed_at || !h.flea_at || h.dewormed_at > today || h.flea_at > today)
    errors.push('parasites');
  if (
    !h.checked_at ||
    h.checked_at > today ||
    daysAgo(h.checked_at, new Date(today)) >
      (publish ? settings.health_valid_days : settings.recheck_days) ||
    !h.vet
  )
    errors.push('check');
  if (!h.passport_path || !h.certificate_path) errors.push('documents');
  if (
    cat.photos.length < 3 ||
    cat.photos.length > 8 ||
    cat.photos.some((p) => !p.alt_en && !p.alt_ar)
  )
    errors.push('photos');
  if (cat.fee < 0 || cat.fee > settings.fee_cap) errors.push('fee');
  return errors;
}
export const flaggedText = (s: string) =>
  /(?:for\s+sale|breeder|deposit|للبيع|عربون|مربي\s*قطط)/i.test(s);
export function hideContact(s: string) {
  return asciiDigits(s)
    .replace(/[^\s@]+@[^\s@]+\.[^\s@]+/g, '[•••]')
    .replace(
      /(?<!\d)(?!\d{2}[ /-]\d{2}[ /-]\d{4}(?!\d))(?:(?:\+?971|00971)[ ()-]*5(?:[ ()-]*\d){8}|05(?:[ ()-]*\d){8})(?!\d)/g,
      '[•••]',
    );
}
export interface AdopterProfile {
  full_name: string;
  emirate: Emirate;
  area: string;
  housing: string;
  floor: number;
  netted: boolean;
  pets_allowed: boolean;
  other_pets: string;
  kids: string;
  hours_alone: number;
  experience: string;
  relocation_plan: string;
  adult: boolean;
  consent: boolean;
}
export interface Application {
  id: string;
  cat_id: string;
  adopter_id: string;
  status: string;
  answers: string[];
  profile: AdopterProfile;
  created_at: string;
  has_older_messages?: boolean;
  last_message_no?: number;
  unread_count?: number;
  last_read_no?: number;
  completed_at?: string;
  scheduled_at?: string;
  meeting_kind?: string;
  note?: string;
  contact_shared?: boolean;
  contact_text?: string;
  agreement?: {
    id?: string;
    voided_at?: string;
    ended_at?: string;
    name: string;
    at: string;
    version: number;
    clauses: string[];
    locale?: Locale;
    requires_rescuer_confirmation?: boolean;
    rescuer_typed_name?: string;
    rescuer_confirmed_at?: string;
    cats?: {
      id: string;
      name: string;
      name_ar: string;
      dob?: string;
      spay_by?: string;
      microchip?: string;
      fee?: number;
    }[];
    spay_by?: string;
    rescuer?: { id?: string; name: string; name_ar?: string };
    fee?: number;
  };
  messages: {
    id: string;
    message_no?: number;
    sender_id: string;
    text: string;
    created_at: string;
  }[];
}

export function randomId() {
  if (typeof crypto.randomUUID === 'function') return crypto.randomUUID();
  const b = crypto.getRandomValues(new Uint8Array(16));
  b[6] = (b[6] & 15) | 64;
  b[8] = (b[8] & 63) | 128;
  const h = Array.from(b, (n) => n.toString(16).padStart(2, '0')).join('');
  return (
    h.slice(0, 8) +
    '-' +
    h.slice(8, 12) +
    '-' +
    h.slice(12, 16) +
    '-' +
    h.slice(16, 20) +
    '-' +
    h.slice(20)
  );
}

// The database repeats this comparison, so a client cannot keep sensitive edits live.
export function harmlessListingEdit(before: Cat | undefined, after: Cat) {
  if (
    !before ||
    !['available', 'reserved'].includes(before.status) ||
    !before.health.verified_at ||
    flaggedText([after.name, after.name_ar, after.story_en, after.story_ar].join(' '))
  )
    return false;
  const keys = [
    'dob',
    'estimated',
    'sex',
    'colour',
    'type',
    'emirate',
    'area',
    'tags',
    'medical_en',
    'medical_ar',
    'fee',
    'photos',
    'video_url',
    'bonded_id',
    'ready_from',
  ] as const;
  const stable = (value: unknown): string =>
    JSON.stringify(value, (_, v) =>
      v && typeof v === 'object' && !Array.isArray(v)
        ? Object.fromEntries(
            Object.entries(v)
              .filter(([k]) => !['verified_at', 'verified_by'].includes(k))
              .sort(([a], [b]) => a.localeCompare(b)),
          )
        : v,
    );
  return (
    keys.every((k) => stable(before[k]) === stable(after[k])) &&
    stable(before.health) === stable(after.health)
  );
}

export function ageText(
  dob: string,
  locale: Locale,
  units: { month: Record<string, string>; year: Record<string, string> },
  now = new Date(),
) {
  const months = ageMonths(dob, now),
    n = months < 12 ? months : Math.floor(months / 12),
    labels = months < 12 ? units.month : units.year;
  const category = new Intl.PluralRules(locale).select(n);
  return (labels[category] || labels.other).replace('{n}', new Intl.NumberFormat(locale).format(n));
}
