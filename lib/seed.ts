import type { Cat, Emirate, Health } from './domain';
const ago = (n: number) => new Date(Date.now() - n * 86400000).toISOString().slice(0, 10);
export const rescuerIds = [
  '10000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000003',
];
export const demoAdmin = '10000000-0000-4000-8000-000000000004';
export const demoAdopter = '10000000-0000-4000-8000-000000000005';
export interface Rescuer {
  id: string;
  name: string;
  name_ar: string;
  kind: string;
  emirates: Emirate[];
  instagram: string;
  website: string;
  clinic: string;
  status: string;
  whatsapp?: string;
  whatsapp_public?: boolean;
  cats_in_care?: number;
  vet_reference?: string;
  id_proof_path?: string;
}
export const seedRescuers: Rescuer[] = [
  {
    id: rescuerIds[0],
    name: 'Sandy Paws Collective',
    name_ar: 'مجموعة كفوف الرمال',
    kind: 'group',
    emirates: ['dubai', 'sharjah'],
    instagram: 'https://instagram.com',
    website: '',
    clinic: 'Sample partner clinic · Dubai',
    status: 'approved',
    whatsapp: '+971501234567',
    cats_in_care: 6,
    vet_reference: 'Sample partner clinic reference',
    id_proof_path: '',
  },
  {
    id: rescuerIds[1],
    name: 'The Cat People',
    name_ar: 'أصدقاء القطط',
    kind: 'group',
    emirates: ['abu_dhabi'],
    instagram: '',
    website: '',
    clinic: 'Sample partner clinic · Abu Dhabi',
    status: 'approved',
    whatsapp: '+971501234567',
    cats_in_care: 4,
    vet_reference: 'Sample partner clinic reference',
    id_proof_path: '',
  },
  {
    id: rescuerIds[2],
    name: 'Little Lives UAE',
    name_ar: 'أرواح صغيرة الإمارات',
    kind: 'individual',
    emirates: ['ajman', 'sharjah'],
    instagram: '',
    website: '',
    clinic: 'Sample partner clinic · Ajman',
    status: 'approved',
    whatsapp: '+971501234567',
    cats_in_care: 3,
    vet_reference: 'Sample partner clinic reference',
    id_proof_path: '',
  },
];
const names = [
  'Miso',
  'Luna',
  'Simba',
  'Olive',
  'Zaatar',
  'Mochi',
  'Nala',
  'Finn',
  'Cleo',
  'Sami',
  'Coco',
  'Noor',
];
const arabic = [
  'ميسو',
  'لونا',
  'سيمبا',
  'أوليف',
  'زعتر',
  'موتشي',
  'نالا',
  'فين',
  'كليو',
  'سامي',
  'كوكو',
  'نور',
];
const stories = [
  'I’m a sunny little soul with an impressive talent for finding the comfiest spot in the house. A gentle cuddle, a window to watch the world, and a person to call my own: that’s my kind of happiness.',
  'A little curious, a little cuddly, and always ready to make an ordinary afternoon feel special. I like a slow introduction, a feather toy, and somewhere warm to curl up near you.',
  'I have a big heart and a very small wish: a safe home and a friend who stays. I’ll greet you at the door and supervise your day from the nearest soft blanket.',
  'I’m a quiet companion who takes time to trust. Once I know I’m safe, you’ll discover a world of tiny head bumps and very loyal company.',
];
const arStories = [
  'أنا روح صغيرة مرحة وأبرع في العثور على أريح مكان في البيت. حضن لطيف ونافذة أراقب منها العالم وشخص أُحبه: هذه سعادتي.',
  'فضولي وأحب الأحضان، ومستعد لأجعل كل يوم أجمل. أحب التعارف الهادئ ولعبة الريشة ومكاناً دافئاً قربك.',
  'قلبي كبير وأمنيتي صغيرة: بيت آمن وصديق يبقى معي. سأستقبلك عند الباب وأرافق يومك من بطانيتي الناعمة.',
  'أنا رفيق هادئ أحتاج وقتاً لأثق. عندما أشعر بالأمان، ستكتشف الكثير من اللمسات اللطيفة والصحبة الوفية.',
];
export const catId = (i: number) => `20000000-0000-4000-8000-${String(i + 1).padStart(12, '0')}`;
export const seedCats: Cat[] = names.map((name, i) => {
  const h: Health = {
    fvrcp_dates: [ago(80), ago(52)],
    rabies_date: ago(45),
    booster_due: ago(-300),
    vet: 'Sample partner clinic',
    microchip: `9000000000000${String(i + 1).padStart(2, '0')}`,
    chip_date: ago(i === 3 ? 30 : 82),
    neutered: true,
    exception_signed: false,
    fiv: i === 9 ? 'positive' : 'negative',
    felv: 'negative',
    tested_at: ago(45),
    dewormed_at: ago(15),
    flea_at: ago(15),
    checked_at: ago(8),
    verified_at: ago(7),
    passport_path: 'demo/passport.pdf',
    certificate_path: 'demo/vet-certificate.pdf',
  };
  const location: Emirate[] = [
    'dubai',
    'abu_dhabi',
    'dubai',
    'sharjah',
    'ajman',
    'dubai',
    'abu_dhabi',
    'abu_dhabi',
    'dubai',
    'ajman',
    'abu_dhabi',
    'sharjah',
  ];
  const pair = i === 6 ? catId(7) : i === 7 ? catId(6) : undefined;
  return {
    id: catId(i),
    name,
    name_ar: arabic[i],
    dob: ago([730, 240, 1095, 450, 200, 550, 1000, 1000, 3200, 1500, 365, 600][i]),
    estimated: i % 2 === 0,
    sex: i % 3 === 1 ? 'female' : 'male',
    colour: [
      'Ginger',
      'Tabby',
      'Black & white',
      'Grey',
      'Ginger',
      'White',
      'Calico',
      'Tabby',
      'Black',
      'Black & white',
      'Grey',
      'Calico',
    ][i],
    type: i % 3 === 0 ? 'Arabian Mau' : 'Domestic Shorthair',
    emirate: location[i],
    area:
      location[i] === 'dubai'
        ? ['Al Barsha', 'JVC', 'Dubai Marina'][i % 3]
        : location[i] === 'abu_dhabi'
          ? 'Al Reem Island'
          : location[i] === 'sharjah'
            ? 'Al Majaz'
            : 'Al Nuaimiya',
    tags: [
      ['lap', 'calm', 'cats'],
      ['playful', 'kids'],
      ['calm', 'chatty'],
      ['shy', 'cats'],
      ['playful', 'chatty'],
      ['lap', 'kids'],
      ['calm', 'cats'],
      ['playful', 'cats'],
      ['calm', 'lap'],
      ['special', 'lap', 'cats'],
      ['playful', 'dogs'],
      ['shy', 'calm'],
    ][i],
    story_en: stories[i % 4],
    story_ar: arStories[i % 4],
    medical_en:
      i === 9
        ? 'FIV positive. A calm indoor home and a supportive vet will help Sami thrive.'
        : 'Routine care and lots of love. Please keep vaccinations up to date.',
    medical_ar:
      i === 9
        ? 'نتيجة FIV إيجابية. بيت داخلي هادئ وطبيب متابع يساعدان سامي على الازدهار.'
        : 'رعاية دورية والكثير من الحب. يرجى المحافظة على اللقاحات.',
    fee: [250, 300, 0, 200, 250, 350, 200, 200, 0, 0, 300, 200][i],
    status: 'available',
    rescuer_id: rescuerIds[location[i] === 'abu_dhabi' ? 1 : location[i] === 'ajman' ? 2 : 0],
    photos: [0, 1, 2].map(() => ({
      url: `/images/cat-${i + 1}.jpg`,
      alt_en: `${name}, a rescued ${['Ginger', 'Tabby', 'Black & white', 'Grey', 'Ginger', 'White', 'Calico', 'Tabby', 'Black', 'Black & white', 'Grey', 'Calico'][i].toLowerCase()} cat looking for a home`,
      alt_ar: `${arabic[i]}، قطة مُنقذة تبحث عن بيت`,
    })),
    bonded_id: pair,
    created_at: ago([72, 12, 65, 8, 21, 5, 90, 90, 125, 101, 2, 36][i]),
    health: h,
  };
});
