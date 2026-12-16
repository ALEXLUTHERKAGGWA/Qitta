import type { Locale } from './domain';

type Copy = Record<Locale, { title: string; description: string }>;
export const guidePages = {
  'adoption-checklist': {
    en: {
      title: 'UAE Cat Adoption Checklist',
      description:
        'Prepare your home and check local pet registration before adopting a rescue cat in the UAE.',
    },
    ar: {
      title: 'خطوات تبنّي قطة في الإمارات',
      description: 'جهّز بيتك وتحقّق من خطوات التسجيل في إمارتك قبل تبنّي قطة مُنقَذة.',
    },
  },
  'cat-proof-your-home': {
    en: {
      title: 'How to Cat-Proof Your Home',
      description:
        'Make windows, balconies and everyday spaces safer before bringing your cat home.',
    },
    ar: {
      title: 'كيف تجعل بيتك آمنًا لقطتك',
      description: 'اجعل النوافذ والشرفات وأماكن المعيشة أكثر أمانًا قبل استقبال قطتك.',
    },
  },
} satisfies Record<string, Copy>;
export const infoPages = {
  guides: {
    en: {
      title: 'Cat Adoption Guides',
      description:
        'Read Qitta’s UAE adoption checklist and learn how to make your home safer for cats.',
    },
    ar: {
      title: 'أدلة تبنّي القطط',
      description: 'اقرأ خطوات التبنّي في الإمارات وتعرّف إلى طرق جعل بيتك أكثر أمانًا للقطط.',
    },
  },
  rescuers: {
    en: {
      title: 'List Rescue Cats for Adoption in the UAE',
      description:
        'Learn how verified rescuers can prepare a listing and find an adoptive home for a rescued cat.',
    },
    ar: {
      title: 'اعرض قططًا مُنقَذة للتبنّي في الإمارات',
      description: 'تعرّف إلى خطوات توثيق المنقذين وإعداد إعلان للعثور على بيت لقطة مُنقَذة.',
    },
  },
  promise: {
    en: {
      title: 'The Qitta Adoption Promise',
      description:
        'Read the commitments that guide a Qitta adoption and the care a rescued cat needs after handover.',
    },
    ar: {
      title: 'وعد التبنّي من قطة',
      description:
        'اقرأ الالتزامات التي تنظّم التبنّي عبر قطة وتعرّف إلى الرعاية المطلوبة بعد التسليم.',
    },
  },
  privacy: {
    en: {
      title: 'Privacy Policy',
      description: 'Learn how Qitta uses adoption-related information and how to manage your data.',
    },
    ar: {
      title: 'سياسة الخصوصية',
      description: 'تعرّف إلى كيفية استخدام قطة لبيانات التبنّي وطريقة إدارة معلوماتك.',
    },
  },
  about: {
    en: {
      title: 'About Qitta',
      description: 'Qitta connects people looking to adopt with verified cat rescuers in the UAE.',
    },
    ar: {
      title: 'عن قطة',
      description: 'تربط قطة الراغبين في التبنّي بمنقذي القطط الموثّقين في الإمارات.',
    },
  },
  contact: {
    en: {
      title: 'Contact Qitta',
      description:
        'Find the right place for a question about an adoption, a listing report or a privacy request.',
    },
    ar: {
      title: 'تواصل مع قطة',
      description:
        'اعرف أين تطرح سؤالًا عن التبنّي أو تبلّغ عن إعلان أو تقدّم طلبًا بشأن الخصوصية.',
    },
  },
  terms: {
    en: {
      title: 'Adoption Terms',
      description:
        'Read the bilingual Qitta adoption agreement and how it is signed during an adoption.',
    },
    ar: {
      title: 'شروط التبنّي',
      description: 'اقرأ اتفاقية التبنّي عبر قطة وتعرّف إلى طريقة توقيعها خلال إجراءات التبنّي.',
    },
  },
  faq: {
    en: {
      title: 'Cat Adoption FAQ',
      description:
        'Common questions about eligibility, vet-cost contributions and permission to keep a cat in a rented home.',
    },
    ar: {
      title: 'الأسئلة الشائعة عن تبنّي القطط',
      description:
        'إجابات عن شروط التبنّي والمساهمة في التكاليف البيطرية والسماح بتربية قطة في مسكن مستأجر.',
    },
  },
} satisfies Record<string, Copy>;

export type GuideSlug = keyof typeof guidePages;
export type InfoSlug = keyof typeof infoPages;
export const adoptionGuidePath = '/guides/adoption-checklist';
export const catProofPath = '/guides/cat-proof-your-home';

export const infoPaths = [
  '/',
  ...Object.keys(infoPages).map((slug) => '/' + slug),
  ...Object.keys(guidePages).map((slug) => '/guides/' + slug),
];

export const isGuideSlug = (slug: string): slug is GuideSlug => Object.hasOwn(guidePages, slug);
export const isInfoSlug = (slug: string): slug is InfoSlug => Object.hasOwn(infoPages, slug);
