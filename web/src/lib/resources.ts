// TECHMED Resources data model.
//
// Every entry here is a real TECHMED product or resource — sourced from
// supabase/functions/pay-initiate/index.ts (authoritative prices/names for
// paid products) and resources.html (the live static site's existing
// resource descriptions and the real free QuizBoot practice link). Nothing
// here is invented: no fabricated prices, URLs, testimonials or stats.
//
// Paystack integration on the legacy site is a dynamic, server-initiated
// flow (POST to a Supabase Edge Function, which returns a one-time
// Paystack authorization_url) — not a static payment link. Since no static
// Paystack Payment Link exists for these products yet, `paystackUrl` is
// left undefined everywhere for now; WhatsApp remains the real, working
// acquisition path (same wa.me number and message pattern as the legacy
// buyWhatsApp() flow). When static Paystack links exist, set `paystackUrl`
// per resource and the Buy with Paystack button appears automatically.
//
// Content-managed: getResources() reads from the Sanity `resource` document
// type (studio/schemaTypes/resource.ts) with FALLBACK_RESOURCES below as
// the fallback — same pattern as FAQ.astro/FounderWelcome.astro elsewhere
// in this codebase. Once resources are published in Sanity, they take over
// automatically; no page or component code needs to change. Publishing a
// new resource is a Sanity Studio task, not an Astro code change.
import { fetchSanity } from './sanity';

export type ResourceCategory =
  | 'Academic'
  | 'Admission'
  | 'Quizzes'
  | 'Digital Tools'
  | 'Growth'
  | 'Opportunities';

export type ResourceType =
  | 'Guide'
  | 'Blueprint'
  | 'Booster System'
  | 'Quiz'
  | 'Tool'
  | 'Course'
  | 'Webinar'
  | 'Opportunity'
  | 'Other';

export type ResourceStatus = 'free' | 'paid';

export interface ResourceInclusions {
  core?: string; // e.g. "20% discount (₦4,000)"
  mastery?: boolean; // included in Mastery
  ultimate?: boolean; // included in Ultimate
  /** Overrides the default Mastery & Ultimate sentence on the detail page. */
  masteryText?: string;
  note?: string;
}

export interface Resource {
  id: string;
  slug: string;
  title: string;
  description: string;
  category: ResourceCategory;
  subject?: 'English' | 'Chemistry' | 'Biology' | 'Physics' | 'Admission' | 'General';
  type: ResourceType;
  status: ResourceStatus;
  /** Naira amount. Omitted entirely (not zero) when pricing isn't public yet. */
  price?: number;
  /** Original/standard price shown crossed out next to `price` (e.g. early-bird offers). */
  compareAtPrice?: number;
  currency?: string;
  /** Display order, lower first — same convention as the faqItem schema's `order` field. */
  order?: number;
  /** Sanity image asset URL. When absent, the card/detail views fall back to a category icon. */
  primaryImage?: string;
  /** Additional Sanity image asset URLs shown on the detail page. */
  previewImages?: string[];
  /** Inline SVG markup, matching FeatureCard's icon pattern — not Sanity-editable (arbitrary HTML from a CMS field is an XSS risk); only ever developer-authored in FALLBACK_RESOURCES below. */
  thumbnail?: string;
  featured?: boolean;
  tags?: string[];
  /** Verb-first label for the primary action, e.g. "View Guide", "Start Quiz". */
  actionLabel: string;
  /** Internal or external URL for free resources / tools with direct access. */
  accessUrl?: string;
  /** Static Paystack Payment Link, when one exists for this product. */
  paystackUrl?: string;
  /** wa.me acquisition link with a pre-filled, product-specific message. */
  whatsappUrl?: string;
  /** For resources that live entirely off-site (e.g. a partner platform). */
  externalUrl?: string;
  /** Detail-page-only copy: what a student gets. */
  whatsIncluded?: string[];
  /** Detail-page-only copy: who this resource is built for. */
  whoItsFor?: string;
  /** Inclusions across UTME 2027 preparation tiers (Core, Mastery, Ultimate) */
  inclusions?: ResourceInclusions;
  deliveryFormat?: 'PDF eBook' | 'Interactive Web' | 'Quiz Platform' | 'Platform Tool';
  sampleExcerpt?: string;
  isAvailableStandalone?: boolean;
  /** Code-managed entries are always listed, even when Sanity is the live
   * source (Sanity entries with the same slug win). Used for products whose
   * pages must exist regardless of CMS state. */
  codeManaged?: boolean;
  /** False until the free sample excerpt is uploaded; hides "Read Free Preview". */
  previewReady?: boolean;
  /** Public free-preview PDF (a short excerpt), opened in the reader in preview mode. */
  previewPdfUrl?: string;
  /** Listed but not yet on sale (e.g. the book file isn't ready). */
  comingSoon?: boolean;
  /** Delivered another way (e.g. per-university research pages), never in the PDF reader. */
  notInReader?: boolean;
  /** Prominent extra that comes with the product (shown under the price and on the card). */
  bonus?: {
    label: string; // short card badge, e.g. "+ 1,003-question online practice bank"
    title: string;
    text: string;
    points?: string[];
  };
  /** 1200×630 social-share image (falls back to primaryImage). */
  ogImage?: string;
  /** Short subtitle / tagline shown under the title. */
  tagline?: string;
  /** Book facts for the detail page and Book structured data. */
  book?: {
    series?: string;
    edition: string;
    pages?: string;
    chapters?: number;
    author?: string;
  };
  /** Other TECHMED resources this one links to (shown on the detail page). */
  linkedResources?: { slug: string; note: string }[];
  /** KAIRO practice link (topic-by-topic and year-by-year practice). */
  kairoUrl?: string;
  /** Sold on another platform (e.g. QuizBoot): the buy button opens externalUrl instead of TECHMED checkout. */
  soldExternally?: boolean;
  /** Reader: draw the faint centred TECHMED logo from this page onward. */
  watermarkFromPage?: number;
  isBundle?: boolean;
  bundleItemIds?: string[];
  bundleItems?: {
    id: string;
    title: string;
    description: string;
    fileType: string;
    readerUrl: string;
    badge?: string;
  }[];
}


const WHATSAPP_NUMBER = '2347044255045';

function whatsapp(text: string): string {
  return `https://wa.me/${WHATSAPP_NUMBER}?text=${encodeURIComponent(text)}`;
}

const ICONS = {
  guide: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M4 19.5A2.5 2.5 0 0 1 6.5 17H20"/><path d="M6.5 2H20v20H6.5A2.5 2.5 0 0 1 4 19.5v-15A2.5 2.5 0 0 1 6.5 2z"/></svg>`,
  quiz: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="10"/><path d="M9.5 9a2.5 2.5 0 0 1 5 0c0 1.5-2.5 2-2.5 3.5"/><line x1="12" y1="17" x2="12.01" y2="17"/></svg>`,
  flask: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M9 2h6"/><path d="M10 2v6.5L4.5 18a2 2 0 0 0 1.7 3h11.6a2 2 0 0 0 1.7-3L14 8.5V2"/></svg>`,
  leaf: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M11 20A7 7 0 0 1 4 13V8a1 1 0 0 1 1-1h5a7 7 0 0 1 7 7v1a5 5 0 0 1-5 5z"/><path d="M4 8c6-1 9 2 10 8"/></svg>`,
  bolt: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><polygon points="13 2 3 14 12 14 11 22 21 10 12 10 13 2"/></svg>`,
  target: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="10"/><circle cx="12" cy="12" r="6"/><circle cx="12" cy="12" r="2"/></svg>`,
  folder: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M22 19a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h5l2 3h9a2 2 0 0 1 2 2z"/></svg>`,
  flag: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><path d="M4 15s1-1 4-1 5 2 8 2 4-1 4-1V3s-1 1-4 1-5-2-8-2-4 1-4 1z"/><line x1="4" y1="22" x2="4" y2="3"/></svg>`,
  compass: `<svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2"><circle cx="12" cy="12" r="10"/><polygon points="16.24 7.76 14.12 14.12 7.76 16.24 9.88 9.88 16.24 7.76"/></svg>`,
};

// Fallback icon by category — used whenever a resource has neither a real
// primaryImage nor a hand-picked `thumbnail`, e.g. every resource authored
// through Sanity (thumbnail is deliberately not a CMS field). Keeps the
// placeholder meaningful instead of a generic blank box.
const CATEGORY_ICONS: Record<ResourceCategory, string> = {
  Academic: ICONS.flask,
  Admission: ICONS.compass,
  Quizzes: ICONS.quiz,
  'Digital Tools': ICONS.guide,
  Growth: ICONS.bolt,
  Opportunities: ICONS.flag,
};

export function resourceIcon(resource: Resource): string {
  return resource.thumbnail ?? CATEGORY_ICONS[resource.category];
}

export const FALLBACK_RESOURCES: Resource[] = [
  {
    id: 'admission-intelligence-guide-2026',
    slug: 'techmed-admission-intelligence-guide-2026',
    title: 'TECHMED Admission Intelligence Guide 2026',
    description:
      'The complete Nigerian university admission roadmap — how to secure admission or move forward strategically without wasting years.',
    category: 'Admission',
    subject: 'Admission',
    type: 'Guide',
    status: 'free',
    order: 1,
    thumbnail: ICONS.compass,
    primaryImage: '/images/resources/admission-intelligence-guide-2026.jpg',
    featured: true,
    tags: ['Admission', 'Strategy', 'Free'],
    actionLabel: 'View Guide',
    accessUrl: '/techmed-admission-intelligence-guide-2026.pdf',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    whatsIncluded: [
      'A full breakdown of how Nigerian university admission actually works',
      'Strategic planning guidance for choosing courses and universities',
      'How to move forward if a previous attempt did not go as planned',
    ],
    whoItsFor:
      'Any student — first-time candidate or one rewriting UTME — who wants a clear, strategic view of the admission process before making decisions.',
  },
  {
    id: 'free-quiz-practice',
    slug: 'free-quiz-practice',
    title: 'Free CBT Practice on KAIRO',
    description:
      '13,000+ JAMB past questions with explanations, a daily quiz and a leaderboard on KAIRO. Free, with no activation code or PIN.',
    category: 'Quizzes',
    subject: 'General',
    type: 'Quiz',
    status: 'free',
    order: 2,
    thumbnail: ICONS.quiz,
    primaryImage: '/images/resources/free-quiz-practice.jpg',
    tags: ['Quiz', 'Practice', 'Free'],
    actionLabel: 'Practise on KAIRO',
    externalUrl: 'https://kairo.techmedng.com',
    deliveryFormat: 'Free CBT app',
    isAvailableStandalone: true,
    whatsIncluded: [
      '13,000+ JAMB past questions across every subject',
      'Explanations for every question after you submit',
      'A daily quiz with a leaderboard',
      'No activation code, no PIN, and guests can start without an account',
    ],
    whoItsFor: 'Students who want consistent, low-friction practice without a paywall.',
  },
  {
    id: 'booster-bundle',
    slug: 'all-science-boosters-bundle',
    title: 'All Science Boosters Bundle',
    description:
      'The complete triple science revision suite — Chemistry, Biology, and Physics Booster Systems combined into one unified study bundle.',
    category: 'Academic',
    subject: 'General',
    type: 'Booster System',
    status: 'paid',
    order: 2.5,
    price: 9000,
    currency: 'NGN',
    thumbnail: ICONS.flask,
    primaryImage: '/images/resources/chemistry-booster-system.jpg',
    featured: true,
    tags: ['Bundle', 'Chemistry', 'Biology', 'Physics', 'Mastery Included'],
    actionLabel: 'Open Bundle in Reader',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    isBundle: true,
    bundleItemIds: ['chemistry-booster', 'biology-booster', 'physics-booster'],
    bundleItems: [
      {
        id: 'chemistry-booster',
        title: 'Chemistry Booster System',
        description: 'The Mole Concept Cure & Ultimate Formula Bank covering stoichiometry, acids, equilibrium & organic reactions.',
        fileType: 'PDF Document',
        readerUrl: '/library/read/chemistry-booster',
        badge: 'Included in Bundle',
      },
      {
        id: 'biology-booster',
        title: 'Biology Booster System',
        description: 'Memory aids, high-yield rapid revision tables, recurring misconceptions and examiner traps for rapid recall.',
        fileType: 'PDF Document',
        readerUrl: '/library/read/biology-booster',
        badge: 'Included in Bundle',
      },
      {
        id: 'physics-booster',
        title: 'Physics Booster System',
        description: 'Calculation frameworks, formula banks, and the step-by-step Examiner Traps Playbook.',
        fileType: 'PDF Document',
        readerUrl: '/library/read/physics-booster',
        badge: 'Included in Bundle',
      },
    ],
    inclusions: {
      mastery: true,
      ultimate: true,
      note: 'Included in Mastery and Ultimate cohorts. Available standalone as a triple-science package.',
    },
    whatsIncluded: [
      'Chemistry Booster System (PDF & Embedded Reader)',
      'Biology Booster System (PDF & Embedded Reader)',
      'Physics Booster System (PDF & Embedded Reader)',
    ],
    whoItsFor: 'Candidates taking UTME Chemistry, Biology, and Physics who want all three booster systems together.',
  },
  {
    id: 'chemistry-booster',
    slug: 'chemistry-booster-system',
    title: 'Chemistry Booster System',
    description:
      'High-yield revision for maximum Chemistry score — the Mole Concept Cure plus the Ultimate Formula Bank, covering stoichiometry, acids and bases, equilibrium, electrolysis, organic chemistry and more.',
    category: 'Academic',
    subject: 'Chemistry',
    type: 'Booster System',
    status: 'paid',
    order: 3,
    price: 5000,
    currency: 'NGN',
    thumbnail: ICONS.flask,
    primaryImage: '/images/resources/chemistry-booster-system.jpg',
    featured: true,
    tags: ['Chemistry', 'Revision', 'Mastery Included'],
    actionLabel: 'Order via WhatsApp',
    whatsappUrl: whatsapp('Hi TECHMED, I want to buy the Chemistry Booster System. Price: ₦5,000. My name is ______.'),
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    inclusions: {
      core: '20% discount (₦4,000 for Core students)',
      mastery: true,
      ultimate: true,
      note: 'Included in Mastery and Ultimate cohort plans. Available standalone to all students.',
    },
    whatsIncluded: [
      'The Mole Concept Cure',
      'The Ultimate Chemistry Formula Bank',
      'Coverage of stoichiometry, acids/bases, equilibrium, electrolysis and organic chemistry',
    ],
    whoItsFor: 'UTME candidates who want a fast, high-yield route to a stronger Chemistry score.',
  },
  {
    id: 'biology-booster',
    slug: 'biology-booster-system',
    title: 'Biology Booster System',
    description:
      'Memory aids, recall shortcuts and frequently tested patterns — rapid revision tables, common misconceptions and exam-oriented content for maximum Biology score.',
    category: 'Academic',
    subject: 'Biology',
    type: 'Booster System',
    status: 'paid',
    order: 4,
    price: 3000,
    currency: 'NGN',
    thumbnail: ICONS.leaf,
    primaryImage: '/images/resources/biology-booster-system.jpg',
    tags: ['Biology', 'Revision', 'Mastery Included'],
    actionLabel: 'Order via WhatsApp',
    whatsappUrl: whatsapp('Hi TECHMED, I want to buy the Biology Booster System. Price: ₦3,000. My name is ______.'),
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    inclusions: {
      core: '20% discount (₦2,400 for Core students)',
      mastery: true,
      ultimate: true,
      note: 'Included in Mastery and Ultimate cohort plans. Available standalone to all students.',
    },
    whatsIncluded: [
      'Rapid revision tables built for recall under exam pressure',
      'Common misconceptions and how examiners test them',
      'Exam-oriented content across the full Biology syllabus',
    ],
    whoItsFor: 'UTME candidates who want to lock in Biology recall quickly before exam day.',
  },
  {
    id: 'physics-booster',
    slug: 'physics-booster-system',
    title: 'Physics Booster System',
    description:
      'Master calculations, solve smart, score high — the Ultimate Formula Bank, the Examiner Traps Playbook, and a strategy cheatsheet for step-by-step problem-solving speed.',
    category: 'Academic',
    subject: 'Physics',
    type: 'Booster System',
    status: 'paid',
    order: 5,
    price: 3000,
    currency: 'NGN',
    thumbnail: ICONS.bolt,
    primaryImage: '/images/resources/physics-booster-system.jpg',
    tags: ['Physics', 'Revision', 'Mastery Included'],
    actionLabel: 'Order via WhatsApp',
    whatsappUrl: whatsapp('Hi TECHMED, I want to buy the Physics Booster System. Price: ₦3,000. My name is ______.'),
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    inclusions: {
      core: '20% discount (₦2,400 for Core students)',
      mastery: true,
      ultimate: true,
      note: 'Included in Mastery and Ultimate cohort plans. Available standalone to all students.',
    },
    whatsIncluded: [
      'The Ultimate Physics Formula Bank',
      'The Examiner Traps Playbook',
      'A step-by-step problem-solving strategy cheatsheet',
    ],
    whoItsFor: 'UTME candidates who want faster, more accurate Physics problem-solving under time pressure.',
  },
  {
    id: 'post-utme-brainstorming-hub',
    slug: 'post-utme-brainstorming-hub',
    title: 'Post Brainstorming Hub — All Universities',
    description:
      'A structured system for Post-UTME preparation across universities that require it — daily drills, timed practice exams, performance tracking and focused review.',
    category: 'Admission',
    subject: 'Admission',
    type: 'Course',
    status: 'paid',
    order: 6,
    price: 3000,
    currency: 'NGN',
    thumbnail: ICONS.target,
    primaryImage: '/images/resources/post-utme-brainstorming-hub.jpg',
    tags: ['Post-UTME', 'Admission', 'Ultimate Included'],
    actionLabel: 'Order via WhatsApp',
    whatsappUrl: whatsapp('Hi TECHMED, I want to buy the Post Brainstorming Hub — All Universities. Price: ₦3,000. My name is ______.'),
    deliveryFormat: 'Interactive Web',
    isAvailableStandalone: true,
    inclusions: {
      ultimate: true,
      note: 'Included in Ultimate plan. Available standalone for any target university.',
    },
    whatsIncluded: [
      'Daily Post-UTME practice drills',
      'Weekly timed practice exams',
      'Performance tracking and likely-question focus areas',
    ],
    whoItsFor: 'Students preparing for Post-UTME at any university that runs a screening exam.',
  },
  {
    id: 'university-research-file',
    slug: 'university-research-file',
    title: 'Detailed University Research File',
    description:
      'Everything you need to gain admission at a specific university — 5-year Post-UTME trends, detailed solutions, departmental cut-offs, merit list info, admission guidance and scholarship tips, all in one file.',
    category: 'Admission',
    subject: 'Admission',
    type: 'Guide',
    status: 'paid',
    order: 7,
    price: 1000,
    currency: 'NGN',
    thumbnail: ICONS.folder,
    primaryImage: '/images/resources/university-research-file.jpg',
    tags: ['Admission', 'Research'],
    actionLabel: 'Order via WhatsApp',
    whatsappUrl: whatsapp('Hi TECHMED, I want to buy the Detailed University Research File. Price: ₦1,000. My name is ______.'),
    notInReader: true,
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    whatsIncluded: [
      '5-year Post-UTME question trends for your chosen university',
      'Departmental cut-off marks and merit list information',
      'Admission guidance and scholarship tips specific to that university',
    ],
    whoItsFor: 'Students who already know which university they are targeting and want the full research done for them.',
  },
  {
    id: 'operation-100',
    slug: 'operation-100',
    title: 'Operation 100 — 2027 Edition',
    description:
      '10,000 JAMB past questions in 100 days on KAIRO: exactly 100 a day whether you take 1 subject or 4, weak-topic reports after every set, tier leaderboards and full UTME mocks. 5 Dec 2026 to 14 Mar 2027.',
    category: 'Opportunities',
    subject: 'General',
    type: 'Opportunity',
    status: 'paid',
    order: 8,
    currency: 'NGN',
    thumbnail: ICONS.flag,
    primaryImage: '/images/resources/operation-100.jpg',
    tags: ['JAMB', 'CBT', 'Daily Race', 'Ultimate Included'],
    actionLabel: 'Join Operation 100',
    externalUrl: '/operation-100',
    whatsappUrl: whatsapp('Hi TECHMED, I want to join the Operation 100 2027 waitlist. My name is ______ and I am preparing for JAMB. Please notify me when registration opens.'),
    deliveryFormat: 'Platform Tool',
    isAvailableStandalone: true,
    inclusions: {
      ultimate: true,
      note: 'Free for Ultimate. ₦3,000 for all four subjects for TECHMED class students, ₦5,000 for everyone else.',
    },
    whatsIncluded: [
      '100 daily past questions across Physics, Chemistry, Biology, Mathematics and English',
      'A consistent, structured daily practice rhythm',
      'A competitive environment built around consistency, not cramming',
    ],
    whoItsFor: 'JAMB candidates who want daily accountability and structured practice in the run-up to their exam.',
  },
  {
    id: 'kairo',
    slug: 'kairo',
    title: 'KAIRO',
    description:
      'KAIRO is live and free: JAMB CBT practice with 13,000+ past questions in every subject, a daily quiz with a leaderboard, and a clear picture of your progress. No activation code, no PIN.',
    category: 'Digital Tools',
    subject: 'General',
    type: 'Tool',
    status: 'free',
    order: 9,
    thumbnail: ICONS.guide,
    tags: ['CBT', 'Free', 'Practice'],
    actionLabel: 'Open KAIRO',
    accessUrl: 'https://kairo.techmedng.com',
    deliveryFormat: 'Platform Tool',
    isAvailableStandalone: true,
    whatsIncluded: [
      "Free JAMB CBT practice in every subject, with instant results",
      'A daily quiz with a leaderboard, and guidance built around your own progress',
    ],
    whoItsFor: 'Students who want a clearer picture of their own progress and what to focus on next.',
  },
  {
    id: 'organic-chemistry-mastery',
    slug: 'organic-chemistry-mastery',
    codeManaged: true,
    previewReady: true,
    // Served from the private bucket by reader-file (preview file only, no sign-in).
    previewPdfUrl: 'https://unbgborbhxzsotaieiun.supabase.co/functions/v1/reader-file?resource=organic-chemistry-mastery&mode=preview',
    title: 'Organic Chemistry Mastery',
    tagline: 'Understand the Structures. Master the Reactions. Conquer the Questions.',
    description:
      'A complete foundation for SSCE and UTME Chemistry, taking students from the fundamentals of organic chemistry to hydrocarbons, alcohols, phenols, carboxylic acids, esters, fats and soaps, amines, carbohydrates, proteins and polymers. With 19 comprehensive chapters, 1,000+ questions, 600+ authentic past questions, worked examples and over 200 custom diagrams, this guide transforms Organic Chemistry from a collection of confusing reactions into concepts you can understand, connect and apply.',
    category: 'Academic',
    subject: 'Chemistry',
    type: 'Guide',
    status: 'paid',
    order: 2.6,
    price: 3000,
    compareAtPrice: 5000,
    currency: 'NGN',
    thumbnail: ICONS.flask,
    primaryImage: '/images/resources/organic-chemistry-mastery-cover-600.jpg',
    ogImage: '/images/resources/organic-chemistry-mastery-og.jpg',
    featured: true,
    tags: ['Chemistry', 'Organic Chemistry', 'Think Smart Series', 'Mastery Included'],
    actionLabel: 'Unlock E-book',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    book: {
      series: 'Think Smart Series',
      edition: 'First Edition 2027',
      pages: 'Approximately 440',
      chapters: 19,
      author: 'TECHMED',
    },
    bonus: {
      label: '+ 1,003-question online practice bank',
      title: 'Exclusive bonus: 1,003-question online practice bank',
      text: 'Every buyer gets private access to the Organic Chemistry Mastery 1,000+ Question Bank on QuizBoot. The quiz link and access passcode are inside the full e-book.',
      points: [
        '923 questions drawn from the book, plus 80 bonus JAMB-style UTME Extra questions',
        'Fresh 63-question randomised tests in 50-minute attempts',
        'Instant marking with explanations, unlimited retakes and leaderboard access',
      ],
    },
    inclusions: {
      core: '20% off for active TECHMED Core students',
      mastery: true,
      ultimate: true,
      masteryText:
        'Included with full enrolment on or before 30 November 2026, subject to the applicable package inclusion. No separate purchase required.',
      note: 'Included in the applicable package enrolments. Read online in the TECHMED Library.',
    },
    whatsIncluded: [
      '19 comprehensive chapters covering the foundations and major areas of Organic Chemistry.',
      '1,000+ questions, each with an explanation.',
      '600+ authentic JAMB, WAEC and NECO past questions, alongside TECHMED practice questions and short-answer calculations.',
      'Approximately 180 step-by-step worked examples.',
      '285 end-of-chapter questions with detailed answer explanations.',
      '200+ custom scientific diagrams, reaction maps, structures and illustrations.',
      'A complete reaction map and a reference table of 22 key organic reactions.',
      'A guide to 20 essential chemical tests, including what each test detects.',
      'Functional-group comparison tables, IUPAC and common names, and a 35-term glossary.',
      'UTME Focus, UTME Trap Alerts, Common Mistakes and Quick Revision tables.',
      'Exclusive 1,003-question online practice bank: 923 questions drawn from the book and 80 bonus JAMB-style UTME Extra questions.',
      'Fresh 63-question randomised tests, 50-minute attempts, instant marking, explanations, unlimited retakes and leaderboard access.',
    ],
    whoItsFor:
      'Students who find Organic Chemistry difficult to understand, struggle to distinguish functional groups or find it hard to remember and apply organic reactions. Designed for JAMB UTME, WAEC and NECO candidates who want to build a strong foundation, understand the relationships between organic compounds and practise extensively with examination-standard questions.',
  },
  {
    id: 'mole-concept-cure',
    slug: 'mole-concept-cure',
    codeManaged: true,
    previewReady: true,
    previewPdfUrl: '/previews/mole-concept-cure-free-preview.pdf',
    title: 'The Mole Concept Cure',
    tagline: 'Understand the Mole. Master the Calculations. Conquer the Questions.',
    description:
      'A complete guide to chemical calculations, stoichiometry and the mole concept for JAMB UTME, WAEC and NECO. Featuring 10 chapters, 600+ questions, 300+ real past questions, step-by-step worked examples and the TECHMED five-step method for solving chemical calculations with confidence.',
    category: 'Academic',
    subject: 'Chemistry',
    type: 'Guide',
    status: 'paid',
    order: 2.7,
    price: 3000,
    compareAtPrice: 5000,
    currency: 'NGN',
    thumbnail: ICONS.flask,
    primaryImage: '/images/resources/mole-concept-cure-cover-600.jpg',
    ogImage: '/images/resources/mole-concept-cure-og.jpg',
    featured: true,
    tags: ['Chemistry', 'Mole Concept', 'Stoichiometry', 'Think Smart Series', 'Mastery Included'],
    actionLabel: 'Unlock E-book',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    book: {
      series: 'Think Smart Series',
      edition: 'Second Edition 2027',
      pages: '211',
      chapters: 10,
      author: 'TECHMED',
    },
    inclusions: {
      core: '20% off for active TECHMED Core students',
      mastery: true,
      ultimate: true,
      note: 'Included in Mastery and Ultimate. Read online in the TECHMED Library.',
    },
    whatsIncluded: [
      '10 comprehensive chapters covering the mole concept, chemical calculations and stoichiometry.',
      '600+ questions, including 300+ authentic JAMB, WAEC and NECO past questions.',
      '100+ step-by-step worked examples using the TECHMED five-step calculation method.',
      'A 102-question timed practice bank to test your understanding and calculation speed.',
      'A Question-Pattern Library showing how examiners construct recurring mole-concept questions.',
      '60+ custom scientific diagrams and illustrations.',
      'UTME Focus, UTME Trap Alerts and Common Mistakes in every chapter.',
      'Chapter-end assessments, answer keys and detailed explanations.',
      'Formula sheets, revision tools and an examination-readiness checklist.',
    ],
    whoItsFor:
      'Candidates who struggle with chemical calculations or find mole-concept questions difficult to approach. Ideal for students preparing for JAMB UTME, WAEC and NECO who want to understand the principles behind the calculations, develop a reliable problem-solving method and practise with examination-standard questions.',
  },
  // ---------------------------------------------------------------------
  // TECHMED Physics (Think Smart Series, First Edition 2027).
  // Product ids = slugs = file names in the private paid-resources bucket
  // (<id>.pdf, optional <id>-free-preview.pdf). Access rules live in
  // public.products (supabase/migrations/20261120000001_physics_library.sql):
  // the Workbook includes the Formula Bank and the Physics Challenge; Mastery
  // and Ultimate include all three.
  // Switches: comingSoon (not on sale yet), previewReady (free preview on/off).
  // A file with another name is found through products.metadata.file_path.
  // ---------------------------------------------------------------------
  {
    id: 'oral-english-guide',
    slug: 'oral-english-guide',
    codeManaged: true,
    previewReady: false,
    // File: paid-resources/oral-english-guide.pdf (products.metadata.file_path).
    // On sale since 26 Nov 2026. The same entitlement unlocks /oral-english.
    title: 'TECHMED Oral English Guide',
    tagline: 'Hear the sound. Ignore the spelling. Win the marks.',
    description:
      'Every JAMB oral English topic, vowels, consonants, word stress, emphatic stress and rhymes, with British English audio for every word and 421 past and practice questions to test yourself.',
    category: 'Academic',
    subject: 'English',
    type: 'Guide',
    status: 'paid',
    order: 1.5,
    price: 1000,
    currency: 'NGN',
    thumbnail: ICONS.guide,
    primaryImage: '/images/resources/oral-english-guide-cover-600.jpg',
    ogImage: '/images/og/oral-english.png',
    featured: true,
    tags: ['Use of English', 'Oral English', 'JAMB Past Questions', 'Audio', 'Think Smart Series', 'Mastery Included'],
    actionLabel: 'Unlock E-book',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    watermarkFromPage: 2,
    book: {
      series: 'Think Smart Series',
      edition: 'First Edition 2027',
      pages: '224',
      chapters: 5,
      author: 'TECHMED',
    },
    bonus: {
      label: '+ Audio page & 5 timed challenges',
      title: 'Included: the interactive Oral English page',
      text: 'Buying the guide also unlocks techmedng.com/oral-english: every sound, word and sentence from the book to hear in British English, a Word Bank of about 1,500 words, and five timed challenges built from 421 JAMB past and practice questions.',
    },
    inclusions: {
      core: '20% off for active TECHMED Core students (₦800)',
      mastery: true,
      ultimate: true,
      masteryText: 'Free, included in your plan. No separate purchase required.',
      note: 'Read online in the TECHMED Library. Read-only: no downloads.',
    },
    whatsIncluded: [
      'All five parts of JAMB oral English: vowels, consonants, word stress, emphatic stress and rhymes.',
      'Every one of the 20 vowel sounds and the consonants students confuse, each with how to say it, its spellings and the traps.',
      'Words that lie about their spelling (colonel, plait, heir, buoy), silent letters, -ed and -s endings, and noun–verb stress pairs.',
      '421 JAMB past and TECHMED practice questions, each with the answer explained.',
      'The interactive Oral English page: hear every word in British English, search a 1,500-word Word Bank, and take five timed challenges.',
    ],
    whoItsFor:
      'Every UTME candidate, because Use of English is compulsory and oral English questions are the ones students most often guess. Also useful for WAEC and NECO.',
  },
  {
    id: 'physics-calculation-workbook',
    slug: 'physics-calculation-workbook',
    codeManaged: true,
    // No free preview (decided Nov 2026).
    previewReady: false,
    // File: paid-resources/TECHMED_Physics_Calculation_Workbook_COMPLETE.pdf
    // (products.metadata.file_path). On sale since 20 Nov 2026.
    title: 'TECHMED Physics Calculation Workbook',
    tagline: 'Understand the Formula. Master the Method. Solve with Confidence.',
    description:
      'Every Physics calculation JAMB has ever asked, taught step by step. Learn the formula, master the method, and solve with confidence on the basic JAMB calculator.',
    category: 'Academic',
    subject: 'Physics',
    type: 'Guide',
    status: 'paid',
    order: 2.8,
    price: 3000,
    currency: 'NGN',
    thumbnail: ICONS.bolt,
    primaryImage: '/images/resources/physics-calculation-workbook-cover-600.jpg',
    ogImage: '/images/resources/physics-calculation-workbook-og.jpg',
    featured: true,
    tags: ['Physics', 'Calculations', 'JAMB Past Questions', 'Think Smart Series', 'Mastery Included'],
    actionLabel: 'Unlock E-book',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    watermarkFromPage: 2,
    kairoUrl: 'https://kairo.techmedng.com',
    book: {
      series: 'Think Smart Series',
      edition: 'First Edition 2027',
      pages: 'About 1,100',
      chapters: 25,
      author: 'TECHMED',
    },
    bonus: {
      label: '+ Master Formula Bank & Physics Challenge',
      title: 'Included: Master Formula Bank and the Physics Challenge',
      text: 'The Master Formula Bank is inside the book as back matter, so you never pay for it separately. Workbook owners also get private access to the TECHMED Physics Challenge on QuizBoot from their Library.',
    },
    inclusions: {
      core: '20% off for active TECHMED Core students (₦2,400)',
      mastery: true,
      ultimate: true,
      masteryText: 'Free, included in your plan. No separate purchase required.',
      note: 'Read online in the TECHMED Library. Read-only: no downloads.',
    },
    linkedResources: [
      { slug: 'physics-master-formula-bank', note: 'Already inside the Workbook as back matter. Do not buy it separately.' },
      { slug: 'physics-challenge', note: 'Workbook owners get the private link in their Library.' },
    ],
    whatsIncluded: [
      'Every calculation question in TECHMED’s JAMB Physics banks (1978 to 2025), fully solved, including diagram questions redrawn in TECHMED style.',
      'Built for the basic JAMB on-screen calculator (+ − × ÷ √ only).',
      'The Six-Step Method: Decode, Identify, Convert, Select, Solve, Verify.',
      'Worked examples, “Ideas Check” concept sets and a Formula Finder in every chapter.',
      'UTME trap alerts, with answers at the end of every chapter.',
      '25 chapters, plus the complete Master Formula Bank as back matter.',
      'Each chapter links to its topic page on KAIRO for topic-by-topic and year-by-year practice.',
      'Private access to the TECHMED Physics Challenge on QuizBoot.',
    ],
    whoItsFor:
      'JAMB UTME candidates (and WAEC and NECO candidates) who lose marks on Physics calculations: those who are not sure which formula a question needs, forget to convert units, or run out of time on the basic JAMB calculator.',
  },
  {
    id: 'physics-master-formula-bank',
    slug: 'physics-master-formula-bank',
    codeManaged: true,
    title: 'TECHMED Physics Master Formula Bank',
    tagline: 'Every UTME Physics formula, what each symbol means, and how to recognise the question that needs it.',
    description:
      'A revision guide, not a list of formulas. Each formula comes with what every symbol means and the exact clue that tells you to use it.',
    category: 'Academic',
    subject: 'Physics',
    type: 'Guide',
    status: 'paid',
    order: 2.9,
    price: 1000,
    currency: 'NGN',
    thumbnail: ICONS.bolt,
    primaryImage: '/images/resources/physics-master-formula-bank-cover-600.jpg',
    ogImage: '/images/resources/physics-master-formula-bank-og.jpg',
    tags: ['Physics', 'Formulas', 'Revision', 'Think Smart Series', 'Mastery Included'],
    actionLabel: 'Unlock E-book',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: true,
    watermarkFromPage: 2,
    book: {
      series: 'Think Smart Series',
      edition: 'First Edition 2027',
      pages: '25',
      author: 'TECHMED',
    },
    inclusions: {
      mastery: true,
      ultimate: true,
      masteryText: 'Included in your plan. No separate purchase required.',
      note: 'Already own the Physics Calculation Workbook? The Formula Bank is inside it, and it is in your Library at no extra cost.',
    },
    linkedResources: [
      { slug: 'physics-calculation-workbook', note: 'Ready for the full method? The Workbook teaches every JAMB Physics calculation step by step, and this Formula Bank is inside it.' },
    ],
    whatsIncluded: [
      'All 25 UTME Physics topics, each with a formula table.',
      'For every formula: “Where” (what each symbol means and its unit) and “Use when” (the clue in a question that calls for the formula).',
      'Yellow “Remember” rows that warn about the usual traps, such as “from rest means u = 0” and “add 273 to °C for gas laws”.',
      'A page of physical constants and unit prefixes.',
      'Every formula works on the basic JAMB calculator (+ − × ÷ √).',
    ],
    whoItsFor:
      'Students who know the formulas but cannot tell which one a question wants, and students who want a short Physics revision guide but cannot afford the full Workbook yet.',
  },
  {
    id: 'physics-challenge',
    slug: 'physics-challenge',
    codeManaged: true,
    // Not created on QuizBoot yet. When it is: put the PUBLIC paid QuizBoot link
    // in externalUrl, add a Sanity Quiz (category "Book bonus", book = Physics
    // Calculation Workbook) with the PRIVATE link sealed, and remove comingSoon.
    comingSoon: true,
    title: 'TECHMED Physics Challenge',
    description:
      'Timed JAMB-style Physics calculation practice on QuizBoot, built from the TECHMED Physics question banks.',
    category: 'Quizzes',
    subject: 'Physics',
    type: 'Quiz',
    status: 'paid',
    order: 2.95,
    price: 500,
    currency: 'NGN',
    thumbnail: ICONS.quiz,
    tags: ['Physics', 'Quiz', 'QuizBoot', 'Mastery Included'],
    actionLabel: 'Start the Challenge',
    deliveryFormat: 'Quiz Platform',
    isAvailableStandalone: true,
    notInReader: true,
    // Everyone else buys the public paid copy on QuizBoot (set externalUrl).
    soldExternally: true,
    inclusions: {
      mastery: true,
      ultimate: true,
      masteryText: 'Included in your plan: open it from the Quiz Hub in your dashboard.',
      note: 'Own the Physics Calculation Workbook? Your private link is in your Library and Quiz Hub. Do not buy it again.',
    },
    linkedResources: [
      { slug: 'physics-calculation-workbook', note: 'Learn the method first. Workbook owners get the Challenge included.' },
    ],
    whatsIncluded: [
      'JAMB-style Physics calculation questions on QuizBoot.',
      'Instant marking on QuizBoot.',
    ],
    whoItsFor: 'Students who want to test their Physics calculation speed and accuracy under exam conditions.',
  },
  {
    id: 'physics-mechanics-electricity',
    slug: 'physics-mechanics-electricity-manual',
    title: 'Physics Mechanics & Electricity Manual',
    description:
      'High-yield derivations, circuit analysis, kinematics problem solving, and work-energy-power frameworks mapped to the UTME syllabus.',
    category: 'Academic',
    subject: 'Physics',
    type: 'Guide',
    status: 'paid',
    order: 11,
    currency: 'NGN',
    thumbnail: ICONS.bolt,
    tags: ['Physics', 'Mastery Included', 'Manual'],
    actionLabel: 'Included in Mastery',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: false,
    inclusions: {
      mastery: true,
      ultimate: true,
      note: 'Delivered directly to enrolled Mastery & Ultimate students on or before 30 November 2026.',
    },
    whatsIncluded: [
      'Comprehensive mechanics breakdown: motion, friction, circular motion & simple machines',
      'Current electricity and capacitor network simplification cheatsheet',
      'Step-by-step dimensional analysis shortcuts',
    ],
    whoItsFor: 'Mastery and Ultimate students who want to turn physics calculations into dependable marks.',
  },
  {
    id: 'genetics-ecology-manual',
    slug: 'genetics-ecology-manual',
    title: 'Genetics & Ecology Mastery Manual',
    description:
      'High-yield breakdowns of genetic crosses, pedigrees, sex linkage, ecosystem dynamics, and nutrient cycles designed for rapid recall.',
    category: 'Academic',
    subject: 'Biology',
    type: 'Guide',
    status: 'paid',
    order: 12,
    currency: 'NGN',
    thumbnail: ICONS.leaf,
    tags: ['Biology', 'Mastery Included', 'Manual'],
    actionLabel: 'Included in Mastery',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: false,
    inclusions: {
      mastery: true,
      ultimate: true,
      note: 'Delivered directly to enrolled Mastery & Ultimate students on or before 30 November 2026.',
    },
    whatsIncluded: [
      'Monohybrid and dihybrid cross patterns without manual Punnett square lag',
      'Pedigree chart interpretation rules',
      'Ecology terms, biomes, and examiner traps frequently repeated in UTME',
    ],
    whoItsFor: 'Mastery and Ultimate students aiming to maximize accuracy on heavy-weight biology topics.',
  },
  {
    id: 'secrets-to-mental-math',
    slug: 'secrets-to-mental-math',
    title: 'Secrets to Mental Math',
    description:
      'Speed calculation techniques, estimation tactics, and mental math shortcuts to solve calculation questions in 30 seconds or less without a calculator.',
    category: 'Academic',
    subject: 'General',
    type: 'Guide',
    status: 'paid',
    order: 13,
    currency: 'NGN',
    thumbnail: ICONS.guide,
    tags: ['Speed', 'Math', 'Mastery Included'],
    actionLabel: 'Included in Mastery',
    deliveryFormat: 'PDF eBook',
    isAvailableStandalone: false,
    inclusions: {
      mastery: true,
      ultimate: true,
      note: 'Delivered directly to enrolled Mastery & Ultimate students on or before 30 November 2026.',
    },
    whatsIncluded: [
      'Rapid percentage, ratio, and fraction conversions',
      'Square roots and powers estimation for physics and chemistry calculations',
      'Exam-room time compression strategies',
    ],
    whoItsFor: 'All candidates who feel standard UTME time limits (40 seconds per question) hold them back.',
  },
];

export const RESOURCE_CATEGORIES: ResourceCategory[] = [
  'Academic',
  'Admission',
  'Quizzes',
  'Digital Tools',
  'Growth',
  'Opportunities',
];

// Excludes drafts — see the identical fix/comment on SUBJECT_QUERY in
// src/lib/syllabus.ts for why this matters.
const RESOURCE_QUERY = `*[_type == "resource" && !(_id in path("drafts.**"))] {
  "id": _id,
  "slug": slug.current,
  title,
  description,
  category,
  subject,
  type,
  status,
  price,
  compareAtPrice,
  currency,
  order,
  featured,
  tags,
  actionLabel,
  accessUrl,
  paystackUrl,
  whatsappUrl,
  externalUrl,
  whatsIncluded,
  whoItsFor,
  inclusions,
  deliveryFormat,
  sampleExcerpt,
  isAvailableStandalone,
  "primaryImage": primaryImage.asset->url,
  "previewImages": previewImages[].asset->url
}`;

function byOrder(a: Resource, b: Resource): number {
  const orderA = a.order ?? Number.MAX_SAFE_INTEGER;
  const orderB = b.order ?? Number.MAX_SAFE_INTEGER;
  if (orderA !== orderB) return orderA - orderB;
  return a.title.localeCompare(b.title);
}

// Content-managed: pulls from Sanity's `resource` documents, sorted by
// `order` (a missing order value sinks to the end, then ties break by
// title) — falls back to FALLBACK_RESOURCES, already sorted, if Sanity has
// no resources published yet or is unreachable.
export async function getResources(): Promise<Resource[]> {
  const resources = await fetchSanity<Resource[]>(RESOURCE_QUERY, FALLBACK_RESOURCES);
  // Code-managed products are always listed; a Sanity entry with the same
  // slug takes over its copy (so editors can refine wording in Sanity).
  const slugs = new Set(resources.map((r) => r.slug));
  const merged = [
    ...resources.map((r) => {
      // Sanity documents have their own ids (e.g. "resource-chemistry-booster-system").
      // Use the product id the database, payments and reader all understand,
      // matched by slug, so ownership and the reader work for every book.
      const code = FALLBACK_RESOURCES.find((f) => f.slug === r.slug);
      if (!code) return r;
      // Code-managed products (the Think Smart e-books) keep their full page
      // copy from code; a Sanity entry only makes them pickable in the Studio
      // (e.g. as a quiz's Book) and can never overwrite the page.
      if (code.codeManaged) return { ...stripEmpty(r), ...code, id: code.id };
      // Keep Sanity's copy, but fill in how the product is delivered when the
      // CMS entry doesn't say (e.g. booster systems are PDF e-books → reader).
      return { ...r, id: code.id, deliveryFormat: r.deliveryFormat ?? code.deliveryFormat, notInReader: code.notInReader };
    }),
    ...FALLBACK_RESOURCES.filter((f) => f.codeManaged && !slugs.has(f.slug)),
  ];
  return merged.sort(byOrder);
}

function stripEmpty<T extends object>(obj: T): Partial<T> {
  return Object.fromEntries(
    Object.entries(obj).filter(([, v]) => v !== null && v !== undefined && !(Array.isArray(v) && v.length === 0)),
  ) as Partial<T>;
}

export function formatNaira(amount: number): string {
  return `₦${amount.toLocaleString('en-NG')}`;
}

/**
 * Can a student buy this resource on its own right now? Only when it is a
 * paid, standalone product with a real, published price. Resources without a
 * price (e.g. Operation 100 before registration opens) are never shown with
 * an "Unlock" button.
 */
export function isPurchasable(resource: Resource): boolean {
  return (
    resource.status === 'paid' &&
    !resource.comingSoon &&
    !resource.soldExternally &&
    typeof resource.price === 'number' &&
    resource.price > 0 &&
    resource.isAvailableStandalone !== false
  );
}

/** Only e-books open in the in-site reader, so only they get a "Read Free Preview" link. */
/** Every PDF e-book (free or paid) opens in the TECHMED reader, never as a raw file. */
export function opensInReader(resource: Resource): boolean {
  if (resource.notInReader) return false;
  return resource.deliveryFormat === 'PDF eBook' || Boolean(resource.accessUrl?.toLowerCase().endsWith('.pdf'));
}

export function readerUrl(resource: Resource): string {
  return `/library/read/${resource.id}/`;
}

/** Sold on a partner platform, with a public link that is ready to share. */
export function externalBuyUrl(resource: Resource): string | undefined {
  if (resource.status !== 'paid' || !resource.soldExternally || resource.comingSoon) return undefined;
  return resource.externalUrl;
}

export function hasReaderPreview(resource: Resource): boolean {
  // Only when a real preview file exists — never a link that leads nowhere.
  return Boolean(resource.previewPdfUrl) && resource.previewReady !== false;
}

export interface PriceDisplay {
  /** Main label, e.g. "FREE", "₦3,000", "Included in Ultimate", "Opening soon". */
  label: string;
  /** Crossed-out original price, when an offer price is active. */
  compareAt?: string;
}

export function priceDisplay(resource: Resource): PriceDisplay {
  if (resource.status === 'free') return { label: 'FREE' };
  if (resource.comingSoon) return { label: 'Coming soon' };
  if (typeof resource.price === 'number' && resource.price > 0) {
    const hasOffer = typeof resource.compareAtPrice === 'number' && resource.compareAtPrice > resource.price;
    return {
      label: formatNaira(resource.price),
      compareAt: hasOffer ? formatNaira(resource.compareAtPrice as number) : undefined,
    };
  }
  if (resource.inclusions?.ultimate && !resource.inclusions?.mastery) return { label: 'Included in Ultimate' };
  if (resource.inclusions?.mastery) return { label: 'Included in Mastery' };
  return { label: 'Opening soon' };
}

export function getResourceBySlug(resources: Resource[], slug: string): Resource | undefined {
  return resources.find((resource) => resource.slug === slug);
}

export function getFeaturedResource(resources: Resource[]): Resource | undefined {
  return resources.find((resource) => resource.featured);
}

export function getResourcesByCategory(resources: Resource[], category: ResourceCategory | 'All'): Resource[] {
  if (category === 'All') return resources;
  return resources.filter((resource) => resource.category === category);
}

export function getQuizResources(resources: Resource[]): Resource[] {
  return resources.filter((resource) => resource.type === 'Quiz');
}
