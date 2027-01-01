import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent, type ReactNode } from 'react';
import type { Session } from '@supabase/supabase-js';
import {
  AlertCircle,
  ArrowRight,
  ArrowUpRight,
  BookOpenText,
  CalendarCheck,
  CalendarDays,
  Check,
  CheckCircle2,
  ChevronLeft,
  CircleDollarSign,
  CircleUserRound,
  Clock3,
  Copy,
  ExternalLink,
  Filter,
  Instagram,
  LayoutDashboard,
  LoaderCircle,
  LockKeyhole,
  Mail,
  Menu as MenuIcon,
  MessageCircle,
  Pencil,
  Quote,
  Search,
  Settings2,
  ShieldCheck,
  Sparkles,
  Star,
  Trash2,
  WalletCards,
  X,
} from 'lucide-react';
import { supabase } from '@/lib/supabase';
import { fallbackContent } from '@/data';
import type { Addon, AppointmentSlot, AvailabilityDay, AvailableAppointmentSlot, BookingRecord, Review, Service, SiteContent, Topic } from '@/types';
import { BookingPaymentPage, BookingWorkflowModal, EmailDeliveryFailures, PaymentSettingsAdmin, type WorkflowBooking, type WorkflowModalMode } from '@/BookingWorkflow';

type Page = 'home' | 'about' | 'menu' | 'founder' | 'reviews' | 'booking' | 'contact' | 'admin';
type ProfileCheck =
  | { session: Session; status: 'loading' }
  | { session: Session; status: 'error'; message: string }
  | { session: Session; status: 'ready'; profile: { role: string; full_name: string | null } };

function getErrorMessage(error: unknown, fallback: string) {
  if (error instanceof Error && error.message) return error.message;
  if (typeof error === 'object' && error !== null && 'message' in error && typeof error.message === 'string') return error.message;
  return fallback;
}

type WebsiteContentRow = { key: string; value: unknown };

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function mergePublishedContent(rows: WebsiteContentRow[]) {
  const sections = new Map(rows.map(row => [row.key, isRecord(row.value) ? row.value : null]));
  let usedFallback = false;
  const section = (key: keyof SiteContent) => {
    const value = sections.get(key) ?? null;
    if (!value) usedFallback = true;
    return value;
  };
  const text = (value: Record<string, unknown> | null, key: string, fallback: string) => {
    const result = value?.[key];
    if (typeof result === 'string') return result;
    usedFallback = true;
    return fallback;
  };
  const textList = (value: Record<string, unknown> | null, key: string, fallback: string[]) => {
    const result = value?.[key];
    if (Array.isArray(result) && result.every(item => typeof item === 'string')) return result;
    usedFallback = true;
    return fallback;
  };

  const home = section('home');
  const about = section('about');
  const founder = section('founder');
  const savedFounderName = text(founder, 'name', fallbackContent.founder.name);
  const founderName = savedFounderName === 'Your reader’s name' ? fallbackContent.founder.name : savedFounderName;
  const policies = section('policies');
  const footer = section('footer');
  return {
    content: {
      home: {
        hero_eyebrow: text(home, 'hero_eyebrow', fallbackContent.home.hero_eyebrow),
        hero_heading: text(home, 'hero_heading', fallbackContent.home.hero_heading),
        hero_intro: text(home, 'hero_intro', fallbackContent.home.hero_intro),
        about_heading: text(home, 'about_heading', fallbackContent.home.about_heading),
        about_body: text(home, 'about_body', fallbackContent.home.about_body),
        founder_preview: text(home, 'founder_preview', fallbackContent.home.founder_preview),
      },
      about: {
        heading: text(about, 'heading', fallbackContent.about.heading),
        body: text(about, 'body', fallbackContent.about.body),
        principles: textList(about, 'principles', fallbackContent.about.principles),
      },
      founder: {
        name: founderName,
        intro: text(founder, 'intro', fallbackContent.founder.intro),
        story: text(founder, 'story', fallbackContent.founder.story),
        journey: text(founder, 'journey', fallbackContent.founder.journey),
        philosophy: text(founder, 'philosophy', fallbackContent.founder.philosophy),
        expect: text(founder, 'expect', fallbackContent.founder.expect),
        message: text(founder, 'message', fallbackContent.founder.message),
        portrait: text(founder, 'portrait', fallbackContent.founder.portrait) || fallbackContent.founder.portrait,
      },
      policies: { items: textList(policies, 'items', fallbackContent.policies.items) },
      footer: {
        intro: text(footer, 'intro', fallbackContent.footer.intro),
        copyright: text(footer, 'copyright', fallbackContent.footer.copyright),
      },
    } satisfies SiteContent,
    usedFallback,
  };
}

function PublicDataNotice({ errors, usedFallback, loading, onRetry }: { errors: string[]; usedFallback: boolean; loading: boolean; onRetry: () => void }) {
  if (!errors.length && !usedFallback && !loading) return null;
  return <aside className={`public-data-notice ${errors.length ? 'public-data-notice-error' : ''}`} role={errors.length ? 'alert' : 'status'}>
    <div>
      {loading && <p>Refreshing live website data…</p>}
      {errors.length > 0 && <><strong>Some live website data could not be loaded.</strong><ul>{errors.map(error => <li key={error}>{error}</li>)}</ul></>}
      {usedFallback && <p>Some website copy is using clearly marked local fallback content because published Supabase content is missing or unavailable.</p>}
    </div>
    {errors.length > 0 && <button className="public-data-retry" onClick={onRetry}>Try again</button>}
  </aside>;
}

type BookingDraft = {
  customerName: string;
  email: string;
  phone: string;
  date: string;
};

type ReadingSelection = {
  serviceId: string;
  question: string;
  context: string;
  slotId: string;
};

type BookingReceiptReading = {
  topic_name: string;
  format_name: string;
  price: number;
  slot_starts_at: string | null;
  slot_ends_at: string | null;
};

type BookingReceiptAddon = { name: string; price: number };
type BookingReceipt = {
  reference_id: string;
  original_total_amount: number;
  discount_amount: number;
  offer_code: string | null;
  total_amount: number;
  payment_status: string;
  selected_date: string;
  readings: BookingReceiptReading[];
  addons: BookingReceiptAddon[];
};

type OfferQuote = {
  original_amount: number;
  discount_amount: number;
  final_amount: number;
  coupon_code: string;
  discount_percentage: number;
};

type AdminBookingRecord = WorkflowBooking & {
  approved_at?: string | null;
  rejected_at?: string | null;
  legacy_topic_names?: string[];
  legacy_topic_lookup_error?: string;
  workflow_events?: AdminWorkflowDelivery[];
};

type AdminWorkflowDelivery = {
  id: string;
  booking_id: string;
  event_type: string;
  status: 'pending' | 'sent' | 'failed' | 'uncertain';
  action_request_id: string | null;
  last_error: string | null;
  created_at: string;
  delivered_at: string | null;
};

type DeliveryKind = 'approval' | 'payment_link';

async function edgeFunctionErrorMessage(error: unknown, fallback: string) {
  if (isRecord(error) && error.context instanceof Response) {
    try {
      const payload: unknown = await error.context.clone().json();
      if (isRecord(payload) && typeof payload.error === 'string' && payload.error.trim()) return payload.error;
    } catch {
      // Some gateway failures do not return JSON.
    }
  }
  return getErrorMessage(error, fallback);
}

function parseBookingReceipt(value: unknown): Omit<BookingReceipt, 'reference_id' | 'total_amount' | 'payment_status'> | null {
  if (!isRecord(value) || typeof value.selected_date !== 'string'
    || !Array.isArray(value.readings) || !Array.isArray(value.addons)) return null;
  const readings: BookingReceiptReading[] = [];
  for (const entry of value.readings) {
    if (!isRecord(entry) || typeof entry.topic_name !== 'string' || typeof entry.format_name !== 'string'
      || !Number.isFinite(Number(entry.price))
      || (entry.slot_starts_at !== null && typeof entry.slot_starts_at !== 'string')
      || (entry.slot_ends_at !== null && typeof entry.slot_ends_at !== 'string')) return null;
    readings.push({
      topic_name: entry.topic_name,
      format_name: entry.format_name,
      price: Number(entry.price),
      slot_starts_at: entry.slot_starts_at,
      slot_ends_at: entry.slot_ends_at,
    });
  }
  const addons: BookingReceiptAddon[] = [];
  for (const entry of value.addons) {
    if (!isRecord(entry) || typeof entry.name !== 'string' || !Number.isFinite(Number(entry.price))) return null;
    addons.push({ name: entry.name, price: Number(entry.price) });
  }
  if (!Number.isFinite(Number(value.original_total_amount))
    || !Number.isFinite(Number(value.discount_amount))
    || (value.offer_code !== null && typeof value.offer_code !== 'string')) return null;
  return {
    selected_date: value.selected_date,
    original_total_amount: Number(value.original_total_amount),
    discount_amount: Number(value.discount_amount),
    offer_code: typeof value.offer_code === 'string' ? value.offer_code : null,
    readings,
    addons,
  };
}

type AvailabilityCapacities = Pick<AvailabilityDay, 'written_capacity' | 'voice_capacity' | 'detailed_voice_capacity'>;
type AvailabilityCapacityDraft = Record<keyof AvailabilityCapacities, string>;

const money = (value: number) => `₹${value.toLocaleString('en-IN')}`;
const serviceDurationMinutes = (service: Pick<Service, 'slug' | 'duration_minutes'> | null | undefined) =>
  service?.slug === 'live-call' ? 15 : service?.duration_minutes;

function availabilityWriteError(error: unknown, operation: 'add' | 'update') {
  const details = isRecord(error) ? error : {};
  const code = typeof details.code === 'string' ? details.code : '';
  const status = typeof details.status === 'number' ? details.status : 0;
  const message = getErrorMessage(error, 'The availability change could not be saved.');
  if (code === '23505') return 'This date is already in the availability calendar.';
  if (code === '42501' || status === 401 || status === 403 || /permission denied|row-level security/i.test(message)) {
    return operation === 'add'
      ? 'Supabase denied adding this date. The authenticated admin role needs INSERT permission on public.availability_days and an admin-only INSERT RLS policy.'
      : 'Supabase denied this update. Confirm that the signed-in account is an administrator and that the availability UPDATE policy is enabled.';
  }
  return message;
}

const activeBookingStatuses: BookingRecord['status'][] = ['pending', 'awaiting_payment', 'payment_submitted', 'confirmed'];

const slotTimeFormatter = new Intl.DateTimeFormat('en-IN', {
  hour: 'numeric',
  minute: '2-digit',
  timeZone: 'Asia/Kolkata',
});

function formatSlotTime(value: string) {
  return slotTimeFormatter.format(new Date(value));
}

function timeInputValue(value: string) {
  return new Intl.DateTimeFormat('en-GB', {
    hour: '2-digit',
    minute: '2-digit',
    hourCycle: 'h23',
    timeZone: 'Asia/Kolkata',
  }).format(new Date(value));
}

function slotTimestamp(date: string, time: string) {
  return new Date(`${date}T${time}:00+05:30`).toISOString();
}

function kolkataDateValue(date = new Date()) {
  const parts = new Intl.DateTimeFormat('en-CA', {
    timeZone: 'Asia/Kolkata',
    year: 'numeric',
    month: '2-digit',
    day: '2-digit',
  }).formatToParts(date);
  const values = Object.fromEntries(parts.map(part => [part.type, part.value]));
  return `${values.year}-${values.month}-${values.day}`;
}

const dailyLiveCallTimes = [8, 20].flatMap(hour => Array.from({ length: 8 }, (_, index) => {
  const startMinutes = hour * 60 + index * 15;
  const endMinutes = startMinutes + 15;
  const toTime = (minutes: number) => `${String(Math.floor(minutes / 60)).padStart(2, '0')}:${String(minutes % 60).padStart(2, '0')}`;
  return { startsAt: toTime(startMinutes), endsAt: toTime(endMinutes) };
}));

function localDateValue(date = new Date()) {
  const year = date.getFullYear();
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  return `${year}-${month}-${day}`;
}
const navItems: { label: string; page: Page }[] = [
  { label: 'Home', page: 'home' },
  { label: 'About Taroha', page: 'about' },
  { label: 'Reading Menu', page: 'menu' },
  { label: 'Meet Your Reader', page: 'founder' },
  { label: 'Reviews', page: 'reviews' },
  { label: 'Book a Reading', page: 'booking' },
  { label: 'Contact', page: 'contact' },
];

function Stars({ rating = 5 }: { rating?: number }) {
  return <span className="stars" aria-label={`${rating} out of 5 stars`}>{Array.from({ length: 5 }).map((_, index) => <Star key={index} size={14} fill={index < rating ? 'currentColor' : 'none'} />)}</span>;
}

function Button({ children, onClick, variant = 'primary', type = 'button', disabled = false, icon }: { children: ReactNode; onClick?: () => void; variant?: 'primary' | 'secondary' | 'text' | 'dark'; type?: 'button' | 'submit'; disabled?: boolean; icon?: ReactNode }) {
  return <button type={type} onClick={onClick} disabled={disabled} className={`button button-${variant}`}><span>{children}</span>{icon ?? (variant === 'primary' ? <ArrowUpRight size={16} /> : null)}</button>;
}

function SectionHeading({ eyebrow, title, body, align = 'left' }: { eyebrow?: string; title: string; body?: string; align?: 'left' | 'center' }) {
  return <div className={`section-heading ${align === 'center' ? 'section-heading-center' : ''}`}>
    {eyebrow && <p className="eyebrow">{eyebrow}</p>}
    <h2>{title}</h2>
    {body && <p className="section-lede">{body}</p>}
  </div>;
}

function Logo({ compact = false }: { compact?: boolean }) {
  return <img className={`brand-logo ${compact ? 'brand-logo-compact' : ''}`} src="/images/TARO.png" alt="Taroha" />;
}

function Header({ page, navigate }: { page: Page; navigate: (page: Page) => void }) {
  const [open, setOpen] = useState(false);
  const go = (next: Page) => { setOpen(false); navigate(next); };
  return <header className="site-header">
    <div className="header-inner">
      <button className="logo-button" onClick={() => go('home')} aria-label="Taroha home"><Logo compact /></button>
      <nav className="desktop-nav">{navItems.map(item => <button key={item.page} className={page === item.page ? 'nav-link nav-link-active' : 'nav-link'} onClick={() => go(item.page)}>{item.label}</button>)}</nav>
      <div className="header-actions"><button className="header-instagram" onClick={() => window.open('https://www.instagram.com/taroha.official', '_blank', 'noopener,noreferrer')} aria-label="Instagram"><Instagram size={17} /></button><Button onClick={() => go('booking')} variant="dark">Start your reading</Button><button className="mobile-menu" onClick={() => setOpen(!open)} aria-label="Toggle menu">{open ? <X size={22} /> : <MenuIcon size={22} />}</button></div>
    </div>
    {open && <div className="mobile-nav">{navItems.map(item => <button key={item.page} className={page === item.page ? 'mobile-nav-link mobile-nav-link-active' : 'mobile-nav-link'} onClick={() => go(item.page)}>{item.label}<ArrowRight size={15} /></button>)}</div>}
  </header>;
}

function Footer({ navigate, content }: { navigate: (page: Page) => void; content: SiteContent }) {
  return <footer className="site-footer"><div className="footer-main"><div className="footer-brand"><Logo /><p>{content.footer.intro}</p><button className="instagram-link" onClick={() => window.open('https://www.instagram.com/taroha.official', '_blank', 'noopener,noreferrer')}><Instagram size={16} /> @taroha.official</button><a className="footer-email" href="mailto:taroha.official@gmail.com">taroha.official@gmail.com</a></div><div className="footer-links"><div><p className="footer-label">Explore</p>{navItems.slice(0, 5).map(item => <button key={item.page} onClick={() => navigate(item.page)}>{item.label}</button>)}</div><div><p className="footer-label">Begin here</p>{navItems.slice(5).map(item => <button key={item.page} onClick={() => navigate(item.page)}>{item.label}</button>)}</div></div></div><div className="footer-bottom"><span>{content.footer.copyright}</span><span>For reflection, not prediction.</span></div></footer>;
}

function HomePage({ content, services, reviews, navigate }: { content: SiteContent; services: Service[]; reviews: Review[]; navigate: (page: Page) => void }) {
  const featured = reviews.filter(review => review.status === 'approved' && review.consent_to_publish && review.featured).slice(0, 2);
  return <main>
    <section className="hero-section"><div className="hero-copy"><p className="eyebrow">{content.home.hero_eyebrow}</p><h1>{content.home.hero_heading}</h1><p className="hero-intro">{content.home.hero_intro}</p><div className="hero-actions"><Button onClick={() => navigate('menu')}>Explore readings</Button><button className="quiet-link" onClick={() => navigate('booking')}>Book your reading <ArrowRight size={16} /></button></div><div className="hero-note"><span className="line" /><span>Personal, considered, beautifully held.</span></div></div><div className="hero-art"><div className="art-orbit orbit-one" /><div className="art-orbit orbit-two" /><div className="art-moon"><div className="moon-cut" /></div><div className="art-card"><span>XVII</span><strong>THE STAR</strong><small>hope · renewal · direction</small></div><Sparkles className="art-sparkle sparkle-one" size={16} /><Sparkles className="art-sparkle sparkle-two" size={11} /><span className="art-star star-one">✦</span><span className="art-star star-two">✧</span><div className="art-caption"><span>taroha / 01</span><span>find clarity within</span></div></div></section>
    <section className="intro-section page-width"><div className="intro-image approach-visual" role="img" aria-label="An editorial illustration of two tarot cards in warm natural tones"><div className="approach-surface"><span className="approach-sun" /><span className="approach-shadow" /><div className="approach-card approach-card-back"><span>II</span><i /><strong>THE HERMIT</strong><small>quiet · reflection</small></div><div className="approach-card approach-card-front"><span>XVII</span><i /><strong>THE STAR</strong><small>hope · renewal</small></div><span className="approach-visual-caption">A little more light<br />for the road ahead</span></div><span className="image-caption">A moment for reflection</span></div><div className="intro-copy"><p className="eyebrow">The Taroha approach</p><h2>{content.home.about_heading}</h2><p>{content.home.about_body}</p><div className="principle-list"><div><span>01</span><strong>Come as you are</strong><p>No performance, no perfect question required.</p></div><div><span>02</span><strong>Leave with more light</strong><p>A reading that honours your agency and your next step.</p></div></div><button className="text-link" onClick={() => navigate('about')}>About Taroha <ArrowUpRight size={15} /></button></div></section>
    <OffersSection navigate={navigate} />
    <section className="formats-section"><div className="page-width"><SectionHeading eyebrow="Choose your way in" title="A reading for the moment you are in." body="Start with the format that feels most natural. Your topics shape the reading; your chosen format shapes how the guidance arrives." />{services.length ? <div className="format-grid">{services.map((service, index) => <button className="format-card" key={service.id} onClick={() => navigate('booking')}><span className="format-number">{String(index + 1).padStart(2, '0')}</span><h3>{service.name}</h3><p>{service.description}</p><strong>{money(Number(service.price))}</strong><ArrowUpRight className="card-arrow" size={18} /></button>)}</div> : <p className="public-empty-message">No reading services are currently available.</p>}</div></section>
    <section className="how-section page-width"><div className="how-intro"><p className="eyebrow">A simple ritual</p><h2>How it works</h2><p>Thoughtful, transparent and shaped around your actual question.</p></div><div className="steps-list"><div className="step"><span>01</span><div><h3>Choose your focus</h3><p>Select the topics that are asking for your attention.</p></div></div><div className="step"><span>02</span><div><h3>Choose your format</h3><p>Pick the pace and depth that feels right for you.</p></div></div><div className="step"><span>03</span><div><h3>Receive your clarity</h3><p>Submit your request, then let the next step be held with care.</p></div></div></div></section>
    <section className="testimonial-section"><div className="page-width"><div className="testimonial-heading"><SectionHeading eyebrow="Kind words" title="What stays with you." body="A few reflections from people who made space for their own clarity." /><button className="text-link" onClick={() => navigate('reviews')}>Read all reviews <ArrowUpRight size={15} /></button></div>{featured.length ? <div className="testimonial-grid">{featured.map(review => <article className="testimonial-card" key={review.id}><Quote size={25} /><Stars rating={review.rating} /><p>“{review.review_text}”</p><footer><strong>{review.name_display === 'anonymous' ? 'A Taroha customer' : review.name_display === 'first' ? review.customer_name.trim().split(/\s+/)[0] : review.customer_name}</strong>{review.services?.name && <span>{review.services.name}</span>}</footer></article>)}</div> : <div className="empty-featured"><Sparkles size={20} /><p>Be the first to share the experience of a Taroha reading.</p><button className="text-link" onClick={() => navigate('reviews')}>Share your experience <ArrowRight size={15} /></button></div>}</div></section>
    <section className="founder-preview page-width"><div className="founder-preview-copy"><p className="eyebrow">Meet your reader</p><h2>A reading is a conversation, not a verdict.</h2><p>{content.home.founder_preview}</p><button className="text-link" onClick={() => navigate('founder')}>Meet your reader <ArrowUpRight size={15} /></button></div><div className={content.founder.portrait ? 'founder-mark founder-mark-photo' : 'founder-mark'}>{content.founder.portrait ? <img src={content.founder.portrait} alt={content.founder.name} /> : <><CircleUserRound size={48} strokeWidth={1} /><span>Your portrait<br />can be added here</span></>}</div></section>
    <section className="home-cta"><div className="page-width"><p className="eyebrow">Your next chapter</p><h2>What is asking<br /><em>to be seen?</em></h2><Button onClick={() => navigate('booking')}>Book a reading</Button></div></section>
  </main>;
}

function OffersSection({ navigate }: { navigate: (page: Page) => void }) {
  const [offer, setOffer] = useState<{ coupon_code: string; discount_percentage: number } | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [copied, setCopied] = useState(false);

  useEffect(() => {
    let active = true;
    const loadOffer = async () => {
      try {
        const { data, error: invokeError } = await supabase.functions.invoke('booking-workflow', {
          body: { action: 'public_offer' },
        });
        if (invokeError) throw invokeError;
        if (!isRecord(data) || data.ok !== true) {
          throw new Error(isRecord(data) && typeof data.error === 'string' ? data.error : 'The offer could not be loaded.');
        }
        if (data.offer === null) {
          if (active) setOffer(null);
          return;
        }
        if (!isRecord(data.offer) || typeof data.offer.coupon_code !== 'string'
          || typeof data.offer.discount_percentage !== 'number'
          || !Number.isInteger(data.offer.discount_percentage)) {
          throw new Error('The active offer details are incomplete.');
        }
        if (active) setOffer({
          coupon_code: data.offer.coupon_code,
          discount_percentage: Number(data.offer.discount_percentage),
        });
      } catch (loadError) {
        if (active) setError(getErrorMessage(loadError, 'The offer could not be loaded.'));
      } finally {
        if (active) setLoading(false);
      }
    };
    void loadOffer();
    return () => { active = false; };
  }, []);

  const copyCode = async () => {
    if (!offer) return;
    try {
      await navigator.clipboard.writeText(offer.coupon_code);
      setCopied(true);
      window.setTimeout(() => setCopied(false), 1800);
    } catch (copyError) {
      setError(getErrorMessage(copyError, 'The coupon could not be copied. Select the code to copy it manually.'));
    }
  };

  if (loading || (!offer && !error)) return null;
  return <section className="offers-section page-width" aria-label="Offers">
    {offer
      ? <div className="public-offer-card">
        <div><p className="eyebrow">A little something for your reading</p><h2>{offer.discount_percentage}% off eligible readings</h2><p>Use this offer for Detailed Voice Reading and Live Call Session. One redemption per customer; limited to 20 verified payments.</p></div>
        <div className="public-offer-code"><span>Coupon code</span><strong>{offer.coupon_code}</strong><button type="button" onClick={() => void copyCode()}><Copy size={14} />{copied ? 'Copied' : 'Copy code'}</button><Button onClick={() => navigate('booking')} variant="dark">Use offer</Button></div>
      </div>
      : <p className="public-offer-error" role="alert">Offers could not be loaded right now: {error}</p>}
  </section>;
}

function AboutPage({ content, navigate }: { content: SiteContent; navigate: (page: Page) => void }) {
  return <main className="page-shell"><section className="page-hero page-width about-page-hero"><p className="eyebrow">About Taroha</p><h1>{content.about.heading}</h1><p>{content.about.body}</p></section><section className="about-editorial page-width"><div className="editorial-marker">T / 01</div><div><p className="eyebrow">An intentional experience</p><h2>Cards can open a door.<br /><em>You choose what comes next.</em></h2><p className="large-copy">Taroha was created for the in-between moments: when an old answer no longer fits, when something new is forming, or when you simply want to hear your own intuition without the noise.</p><div className="principles-large">{content.about.principles.map((principle, index) => <div key={principle}><span>0{index + 1}</span><strong>{principle}</strong></div>)}</div></div></section><section className="about-band"><div className="page-width"><SectionHeading eyebrow="Before you book" title="A few things worth knowing." body="The most useful reading is one that feels grounded, clear and respectful of your choices." /><div className="policy-grid">{content.policies.items.slice(0, 6).map((policy, index) => <div className="policy-item" key={policy}><span>0{index + 1}</span><p>{policy}</p></div>)}</div><Button onClick={() => navigate('booking')}>Book with intention</Button></div></section></main>;
}

function MenuPage({ services, topics, addons, navigate }: { services: Service[]; topics: Topic[]; addons: Addon[]; navigate: (page: Page) => void }) {
  return <main className="page-shell"><section className="page-hero page-width"><p className="eyebrow">The official reading menu</p><h1>Choose the question<br /><em>beneath the question.</em></h1><p>Topics give your reading direction. The format gives it a voice. Select one of each when you are ready.</p></section><section className="menu-layout page-width"><div className="topic-column"><div className="menu-section-heading"><span>01</span><div><h2>Guidance options</h2><p>Choose one or more.</p></div></div><div className="topic-list">{topics.length ? topics.map((topic, index) => <div className="topic-row" key={topic.id}><span>{String(index + 1).padStart(2, '0')}</span><strong>{topic.name}</strong><p>{topic.description}</p></div>) : <p className="public-empty-message">No guidance topics are currently available.</p>}</div></div><div className="service-column"><div className="menu-section-heading"><span>02</span><div><h2>Personalised readings</h2><p>Choose one primary format.</p></div></div>{services.length ? services.map(service => <button className="service-menu-card" key={service.id} onClick={() => navigate('booking')}><div><h3>{service.name}</h3><p>{service.description}</p>{serviceDurationMinutes(service) && <span className="service-meta"><Clock3 size={13} /> {serviceDurationMinutes(service)} minutes</span>}</div><strong>{money(Number(service.price))}</strong><ArrowUpRight size={18} /></button>) : <p className="public-empty-message">No reading services are currently available.</p>}<div className="addon-box"><p className="eyebrow">Optional add-ons</p>{addons.length ? addons.map(addon => <div className="addon-row" key={addon.id}><div><strong>{addon.name}</strong><p>{addon.description}</p></div><span>{money(Number(addon.price))}</span></div>) : <p className="public-empty-message">No add-ons are currently available.</p>}</div><Button onClick={() => navigate('booking')}>Build your reading</Button></div></section><section className="menu-reference page-width"><div><p className="eyebrow">Taroha / the reading menu</p><h2>Every option, held in one place.</h2><p>Service details and prices above are loaded from the published Taroha catalog.</p></div><img src="/images/TARO.png" alt="Taroha wordmark" /></section></main>;
}

function CopyParagraphs({ text, className }: { text: string; className?: string }) {
  const paragraphs = text.split(/\n\s*\n/).map(paragraph => paragraph.trim()).filter(Boolean);
  return <div className={className}>{paragraphs.map((paragraph, index) => <p key={index}>{paragraph}</p>)}</div>;
}

function FounderPage({ content, navigate }: { content: SiteContent; navigate: (page: Page) => void }) {
  const founder = content.founder;
  return <main className="page-shell"><section className="founder-hero page-width"><div className="founder-portrait">{founder.portrait ? <img src={founder.portrait} alt={founder.name} /> : <div className="portrait-placeholder"><CircleUserRound size={56} strokeWidth={1} /><span>Your photograph<br />will appear here</span></div>}<span className="portrait-caption">the person behind taroha</span></div><div className="founder-hero-copy"><p className="eyebrow">Meet your reader</p><p className="reader-subheading">The person behind your reading.</p><h1>{founder.name}</h1><CopyParagraphs text={founder.intro} className="founder-copy-paragraphs founder-intro-copy" /></div></section><section className="founder-story page-width"><div className="story-index">T / 02</div><div className="story-content"><p className="eyebrow">The story behind Taroha</p><CopyParagraphs text={founder.story} className="founder-copy-paragraphs founder-story-copy" /><div className="story-columns"><div><p className="eyebrow">My journey with tarot</p><CopyParagraphs text={founder.journey} className="founder-copy-paragraphs" /></div><div><p className="eyebrow">My reading philosophy</p><CopyParagraphs text={founder.philosophy} className="founder-copy-paragraphs" /></div></div></div></section><section className="expect-section"><div className="page-width expect-grid"><div><p className="eyebrow">What to expect</p><h2>A softer place to ask the real question.</h2></div><div><p>{founder.expect}</p><div className="expect-points"><span><Check size={16} /> Personalised attention</span><span><Check size={16} /> Clear communication</span><span><Check size={16} /> Space for reflection</span></div></div></div></section><section className="founder-message page-width"><Quote size={28} /><p>{founder.message}</p><span>— from the founder of Taroha</span></section><section className="page-cta page-width"><p className="eyebrow">Your next chapter</p><h2>Ready to find<br /><em>clarity within?</em></h2><Button onClick={() => navigate('booking')}>Book your reading</Button></section></main>;
}

function ReviewsPage({ reviews, services, onReviewSubmitted }: { reviews: Review[]; services: Service[]; onReviewSubmitted: () => void }) {
  const [showForm, setShowForm] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [message, setMessage] = useState<{ type: 'success' | 'error'; text: string } | null>(null);
  const [form, setForm] = useState({
    name: '',
    rating: 5,
    text: '',
    serviceId: '',
    display: 'anonymous' as 'first' | 'full' | 'anonymous',
    consent: false,
    website: '',
  });
  const published = reviews.filter(review => review.status === 'approved' && review.consent_to_publish);
  const submitReview = async (event: FormEvent) => {
    event.preventDefault();
    const name = form.name.trim();
    const text = form.text.trim();
    if (form.website.trim()) {
      setMessage({ type: 'error', text: 'This submission could not be accepted. Please try again.' });
      return;
    }
    if (name.length < 2 || name.length > 80 || text.length < 10 || text.length > 2000) {
      setMessage({ type: 'error', text: 'Enter a name (2–80 characters) and an experience (10–2,000 characters).' });
      return;
    }
    if (!form.consent) {
      setMessage({ type: 'error', text: 'Please confirm that Taroha may publish your experience.' });
      return;
    }
    setSubmitting(true);
    setMessage(null);
    try {
      const { error } = await supabase.from('reviews').insert({
        customer_name: name,
        rating: form.rating,
        review_text: text,
        service_id: form.serviceId || null,
        name_display: form.display,
        consent_to_publish: true,
        status: 'approved',
      });
      if (error) throw error;
      setMessage({ type: 'success', text: 'Thank you. Your experience is now published below.' });
      setForm({ name: '', rating: 5, text: '', serviceId: '', display: 'anonymous', consent: false, website: '' });
      onReviewSubmitted();
    } catch {
      setMessage({ type: 'error', text: 'We could not publish that just now. Please try again.' });
    } finally {
      setSubmitting(false);
    }
  };
  return <main className="page-shell">
    <section className="page-hero page-width reviews-hero">
      <p className="eyebrow">Customer experiences</p>
      <h1>Words from<br /><em>our customers.</em></h1>
      <p>Real experiences, shared with permission. A little window into what a Taroha reading can feel like.</p>
      <Button onClick={() => { setMessage(null); setShowForm(true); }}>Share your experience</Button>
    </section>
    <section className="reviews-grid page-width">
      {published.length
        ? published.map(review => <article className="review-card" key={review.id}>
          <div className="review-card-top"><Stars rating={review.rating} /><span>{review.services?.name ?? 'Taroha reading'}</span></div>
          <p>“{review.review_text}”</p>
          <footer>{review.name_display === 'anonymous' ? 'A Taroha customer' : review.name_display === 'first' ? review.customer_name.trim().split(/\s+/)[0] : review.customer_name}</footer>
        </article>)
        : <div className="empty-state"><Sparkles size={23} /><h3>Your words will live here.</h3><p>Be the first to share an experience with Taroha.</p></div>}
    </section>
    <section className="review-note"><div className="page-width"><Quote size={28} /><p>Sharing your experience can help someone else feel a little less alone in their question.</p></div></section>
    {showForm && <div className="modal-backdrop" onClick={() => setShowForm(false)}>
      <div className="review-modal" onClick={event => event.stopPropagation()}>
        <button className="modal-close" onClick={() => setShowForm(false)} aria-label="Close review form"><X size={19} /></button>
        <p className="eyebrow">Share your experience</p>
        <h2>Your words, held with care.</h2>
        <form onSubmit={submitReview}>
          <label>Your name<input required minLength={2} maxLength={80} value={form.name} onChange={event => setForm(current => ({ ...current, name: event.target.value }))} autoComplete="name" /></label>
          <label>Rating<div className="rating-picker">{[1, 2, 3, 4, 5].map(rating => <button type="button" key={rating} onClick={() => setForm(current => ({ ...current, rating }))} className={rating <= form.rating ? 'rating-star rating-star-active' : 'rating-star'} aria-label={`${rating} out of 5 stars`}><Star size={22} fill="currentColor" /></button>)}</div></label>
          <label>Reading type <span className="optional">optional</span><select value={form.serviceId} onChange={event => setForm(current => ({ ...current, serviceId: event.target.value }))}><option value="">Prefer not to say</option>{services.map(service => <option key={service.id} value={service.id}>{service.name}</option>)}</select></label>
          <label>Your experience<textarea required minLength={10} maxLength={2000} rows={5} value={form.text} onChange={event => setForm(current => ({ ...current, text: event.target.value }))} /></label>
          <label className="review-honeypot" aria-hidden="true">Leave this field empty<input tabIndex={-1} autoComplete="off" value={form.website} onChange={event => setForm(current => ({ ...current, website: event.target.value }))} /></label>
          <fieldset><legend>How may we display your name?</legend><label className="radio-line"><input type="radio" checked={form.display === 'first'} onChange={() => setForm(current => ({ ...current, display: 'first' }))} /> Display my first name</label><label className="radio-line"><input type="radio" checked={form.display === 'full'} onChange={() => setForm(current => ({ ...current, display: 'full' }))} /> Display my full name</label><label className="radio-line"><input type="radio" checked={form.display === 'anonymous'} onChange={() => setForm(current => ({ ...current, display: 'anonymous' }))} /> Publish anonymously</label></fieldset>
          <label className="consent-line"><input type="checkbox" checked={form.consent} onChange={event => setForm(current => ({ ...current, consent: event.target.checked }))} required /><span>I give Taroha permission to publish my experience. It will appear immediately.</span></label>
          {message && <p className={message.type === 'success' ? 'form-message' : 'form-error'} role={message.type === 'success' ? 'status' : 'alert'}>{message.text}</p>}
          <Button type="submit" disabled={submitting}>{submitting ? 'Publishing…' : 'Share your experience'}</Button>
        </form>
      </div>
    </div>}
  </main>;
}

function OrderSummary({ services, addons, selectedAddonIds, topics, selectedTopicIds, readings, slots, selectedDate }: { services: Service[]; addons: Addon[]; selectedAddonIds: string[]; topics: Topic[]; selectedTopicIds: string[]; readings: Record<string, ReadingSelection>; slots: AvailableAppointmentSlot[]; selectedDate: string }) {
  const selectedAddons = addons.filter(addon => selectedAddonIds.includes(addon.id));
  const selectedTopics = topics.filter(topic => selectedTopicIds.includes(topic.id));
  const selectedReadings = selectedTopics.map(topic => ({
    topic,
    service: services.find(service => service.id === readings[topic.id]?.serviceId),
    slot: slots.find(slot => slot.id === readings[topic.id]?.slotId),
  }));
  const readingTotal = selectedReadings.reduce((sum, reading) => sum + Number(reading.service?.price ?? 0), 0);
  const addonTotal = selectedAddons.reduce((sum, addon) => sum + Number(addon.price), 0);
  return <aside className="order-summary">
    <div className="summary-top"><p className="eyebrow">Your reading summary</p><span>Live total</span></div>
    <div className="summary-reading-list">
      {selectedReadings.length ? selectedReadings.map(({ topic, service, slot }) => <article className="summary-reading" key={topic.id}>
        <strong>{topic.name}</strong>
        <p>{service?.name ?? 'Choose a format'}<span>{service ? money(Number(service.price)) : '—'}</span></p>
        {slot && <small>{selectedDate ? new Date(`${selectedDate}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'short' }) : ''} · {formatSlotTime(slot.starts_at)} – {formatSlotTime(slot.ends_at)}</small>}
      </article>) : <p className="summary-empty">Choose at least one guidance topic.</p>}
    </div>
    {selectedAddons.length > 0 && <div className="summary-block"><span className="summary-label">Add-ons</span>{selectedAddons.map(addon => <p key={addon.id}>{addon.name}<span>{money(Number(addon.price))}</span></p>)}</div>}
    <div className="summary-total"><span>Total payable</span><strong>{money(readingTotal + addonTotal)}</strong></div>
    <p className="summary-footnote">Each reading is priced separately. The server verifies current service and add-on prices when you submit.</p>
  </aside>;
}

function BookingPage({ services, topics, addons, availability, policies, onSubmitted }: { services: Service[]; topics: Topic[]; addons: Addon[]; availability: AvailabilityDay[]; policies: string[]; onSubmitted: () => void }) {
  const [step, setStep] = useState(0);
  const [topicIds, setTopicIds] = useState<string[]>([]);
  const [readingSelections, setReadingSelections] = useState<Record<string, ReadingSelection>>({});
  const [addonIds, setAddonIds] = useState<string[]>([]);
  const [draft, setDraft] = useState<BookingDraft>({ customerName: '', email: '', phone: '', date: '' });
  const [acknowledged, setAcknowledged] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState('');
  const [couponCode, setCouponCode] = useState('');
  const [offerQuote, setOfferQuote] = useState<OfferQuote | null>(null);
  const [offerError, setOfferError] = useState('');
  const [quotingOffer, setQuotingOffer] = useState(false);
  const [result, setResult] = useState<BookingReceipt | null>(null);
  const [slots, setSlots] = useState<AvailableAppointmentSlot[]>([]);
  const [slotsLoading, setSlotsLoading] = useState(false);
  const [slotsError, setSlotsError] = useState('');
  const [slotRetry, setSlotRetry] = useState(0);
  const submissionLock = useRef(false);
  const hasLiveCall = topicIds.some(topicId => services.find(service => service.id === readingSelections[topicId]?.serviceId)?.slug === 'live-call');
  const addonsStep = 1 + topicIds.length;
  const detailsStep = addonsStep + 1;
  const dateStep = hasLiveCall ? -1 : detailsStep + 1;
  const reviewStep = hasLiveCall ? detailsStep + 1 : dateStep + 1;
  const isFormatStep = step >= 1 && step < addonsStep;
  const currentTopicId = isFormatStep ? topicIds[step - 1] : '';
  const currentTopic = topics.find(topic => topic.id === currentTopicId);
  const currentReading = currentTopicId ? readingSelections[currentTopicId] : undefined;
  const currentService = services.find(service => service.id === currentReading?.serviceId);
  const activeDays = availability.filter(day => day.is_open && day.available_date >= kolkataDateValue());
  const selectedDay = availability.find(day => day.available_date === draft.date && day.is_open);
  const updateDraft = (key: keyof BookingDraft, value: string) => {
    if (key === 'date' && value !== draft.date) {
      setReadingSelections(current => Object.fromEntries(
        Object.entries(current).map(([topicId, reading]) => [topicId, { ...reading, slotId: '' }]),
      ));
    }
    setDraft(current => ({ ...current, [key]: value }));
    if (key === 'email') setOfferQuote(null);
    setError('');
  };
  const updateReading = (topicId: string, values: Partial<ReadingSelection>) => {
    setReadingSelections(current => ({
      ...current,
      [topicId]: {
        serviceId: current[topicId]?.serviceId ?? '',
        question: current[topicId]?.question ?? '',
        context: current[topicId]?.context ?? '',
        slotId: current[topicId]?.slotId ?? '',
        ...(values.serviceId !== undefined && values.serviceId !== current[topicId]?.serviceId ? { slotId: '' } : {}),
        ...values,
      },
    }));
    setOfferQuote(null);
    setError('');
  };
  const toggleTopic = (id: string) => {
    if (topicIds.includes(id)) {
      setTopicIds(current => current.filter(topicId => topicId !== id));
      setReadingSelections(current => {
        const next = { ...current };
        delete next[id];
        return next;
      });
    } else {
      setTopicIds(current => [...current, id]);
    }
    setOfferQuote(null);
    setError('');
  };
  const toggleAddon = (id: string) => {
    setAddonIds(current => current.includes(id) ? current.filter(addonId => addonId !== id) : [...current, id]);
    setOfferQuote(null);
  };
  const selectedSlotIdsByOtherReadings = new Set(topicIds
    .filter(topicId => topicId !== currentTopicId)
    .map(topicId => readingSelections[topicId]?.slotId)
    .filter((slotId): slotId is string => Boolean(slotId)));
  const slotsForCurrentReading = slots.filter(slot => !selectedSlotIdsByOtherReadings.has(slot.id));
  useEffect(() => {
    let active = true;
    if (!hasLiveCall || !selectedDay?.id) {
      setSlots([]);
      setSlotsError('');
      setSlotsLoading(false);
      return () => { active = false; };
    }

    const loadSlots = async () => {
      setSlots([]);
      setSlotsError('');
      setSlotsLoading(true);
      try {
        const { data, error: slotError } = await supabase.rpc('get_available_appointment_slots', {
          p_availability_day_id: selectedDay.id,
        });
        if (slotError) throw slotError;
        if (active) setSlots((data ?? []) as AvailableAppointmentSlot[]);
      } catch (slotRequestError) {
        if (active) setSlotsError(getErrorMessage(slotRequestError, 'We could not load live-call times.'));
      } finally {
        if (active) setSlotsLoading(false);
      }
    };

    void loadSlots();
    return () => { active = false; };
  }, [hasLiveCall, selectedDay?.id, slotRetry]);
  const validIndianMobile = (value: string) => {
    const trimmed = value.trim();
    if (!/^\+?[0-9()\s-]+$/.test(trimmed)) return false;
    const digits = value.replace(/\D/g, '');
    return trimmed.startsWith('+')
      ? /^91[6-9]\d{9}$/.test(digits)
      : /^(?:[6-9]\d{9}|91[6-9]\d{9})$/.test(digits);
  };
  const allReadingsValid = topicIds.length > 0 && topicIds.every(topicId => {
    const reading = readingSelections[topicId];
    return Boolean(reading?.serviceId && services.some(service => service.id === reading.serviceId)
      && reading.question.trim().length >= 5);
  });
  const validateCustomerDetails = () => {
    if (draft.customerName.trim().length < 2) return 'Enter your full name (at least 2 characters).';
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(draft.email.trim())) return 'Enter a valid email address.';
    if (!validIndianMobile(draft.phone)) return 'Enter a valid 10-digit Indian mobile number.';
    if (!allReadingsValid) return 'Choose a format and enter a question for every selected topic.';
    return '';
  };
  const validateLiveCallSelection = (topicId: string) => {
    if (!activeDays.some(day => day.available_date === draft.date)) return 'Choose an open date for your live-call reading.';
    if (slotsLoading) return 'Please wait while we load live-call times.';
    if (slotsError) return 'Live-call times could not be loaded. Retry before continuing.';
    const slotId = readingSelections[topicId]?.slotId;
    const chosenByAnotherReading = topicIds.some(otherId => otherId !== topicId && readingSelections[otherId]?.slotId === slotId);
    if (!slotId || chosenByAnotherReading || !slots.some(slot => slot.id === slotId)) return 'Choose a different open time for each live-call reading.';
    return '';
  };
  const validateStep = () => {
    if (step === 0 && topicIds.length === 0) return 'Choose at least one guidance topic to continue.';
    if (isFormatStep && !services.some(service => service.id === currentReading?.serviceId)) return `Choose a format for ${currentTopic?.name ?? 'this reading'} to continue.`;
    if (isFormatStep && currentTopicId && currentService?.slug === 'live-call') return validateLiveCallSelection(currentTopicId);
    if (step === detailsStep) return validateCustomerDetails();
    if (step === dateStep) {
      if (!activeDays.some(day => day.available_date === draft.date)) return 'Choose an available date.';
    }
    if (step === reviewStep && !acknowledged) return 'Acknowledge the booking policies before submitting.';
    return '';
  };
  const validateBooking = () => {
    if (topicIds.length === 0) return 'Choose at least one guidance topic.';
    if (!allReadingsValid) return 'Choose a format and enter a question for every selected topic.';
    const detailsError = validateCustomerDetails();
    if (detailsError) return detailsError;
    if (!activeDays.some(day => day.available_date === draft.date)) return 'Choose an available date.';
    if (hasLiveCall) {
      for (const topicId of topicIds) {
        if (services.find(service => service.id === readingSelections[topicId]?.serviceId)?.slug !== 'live-call') continue;
        const liveCallError = validateLiveCallSelection(topicId);
        if (liveCallError) return liveCallError;
      }
    }
    if (!acknowledged) return 'Acknowledge the booking policies before submitting.';
    return '';
  };
  const next = () => {
    const validationError = validateStep();
    if (validationError) { setError(validationError); return; }
    setError('');
    setStep(current => current === detailsStep && hasLiveCall
      ? reviewStep
      : Math.min(reviewStep, current + 1));
  };
  const progressLabels = ['Topics', ...topicIds.map((_, index) => `Reading ${index + 1}`), 'Add-ons', 'Details', ...(!hasLiveCall ? ['Date'] : []), 'Review'];
  const firstLiveCallStep = topicIds.findIndex(topicId => services.find(service => service.id === readingSelections[topicId]?.serviceId)?.slug === 'live-call') + 1;
  const canContinueFormat = Boolean(currentService)
    && (currentService?.slug !== 'live-call' || !validateLiveCallSelection(currentTopicId));
  const applyCoupon = async () => {
    const code = couponCode.trim();
    if (!code) {
      setOfferError('Enter a coupon code.');
      return;
    }
    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(draft.email.trim())) {
      setOfferError('Enter a valid email address before applying a coupon.');
      return;
    }
    if (!allReadingsValid) {
      setOfferError('Choose a reading format before applying a coupon.');
      return;
    }
    setQuotingOffer(true);
    setOfferError('');
    setOfferQuote(null);
    try {
      const { data, error: quoteError } = await supabase.rpc('quote_booking_offer', {
        p_coupon_code: code,
        p_customer_email: draft.email.trim(),
        p_readings: topicIds.map(topicId => ({
          topic_id: topicId,
          service_id: readingSelections[topicId].serviceId,
        })),
        p_addon_ids: addonIds,
      });
      if (quoteError) throw quoteError;
      const quote = Array.isArray(data) ? data[0] : data;
      if (!isRecord(quote)
        || !Number.isFinite(Number(quote.original_amount))
        || !Number.isFinite(Number(quote.discount_amount))
        || !Number.isFinite(Number(quote.final_amount))
        || typeof quote.coupon_code !== 'string'
        || typeof quote.discount_percentage !== 'number') {
        throw new Error('The server could not confirm the coupon discount.');
      }
      setOfferQuote({
        original_amount: Number(quote.original_amount),
        discount_amount: Number(quote.discount_amount),
        final_amount: Number(quote.final_amount),
        coupon_code: quote.coupon_code,
        discount_percentage: quote.discount_percentage,
      });
    } catch (quoteError) {
      setOfferError(getErrorMessage(quoteError, 'The coupon could not be applied.'));
    } finally {
      setQuotingOffer(false);
    }
  };
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (submissionLock.current) return;
    const validationError = validateBooking();
    if (validationError) { setError(validationError); return; }
    if (couponCode.trim() && offerQuote?.coupon_code !== couponCode.trim().toUpperCase()) {
      setError('Apply your coupon again to confirm the current discount before submitting.');
      return;
    }
    submissionLock.current = true;
    setSubmitting(true);
    setError('');
    try {
      const { data, error: submitError } = await supabase.rpc('submit_booking_with_offer', {
        p_customer_name: draft.customerName.trim(),
        p_customer_email: draft.email.trim(),
        p_customer_phone: draft.phone.trim(),
        p_readings: topicIds.map(topicId => ({
          topic_id: topicId,
          service_id: readingSelections[topicId].serviceId,
          question: readingSelections[topicId].question.trim(),
          additional_context: readingSelections[topicId].context.trim(),
          slot_id: services.find(service => service.id === readingSelections[topicId].serviceId)?.slug === 'live-call'
            ? readingSelections[topicId].slotId
            : null,
        })),
        p_addon_ids: addonIds,
        p_selected_date: draft.date,
        p_policy_acknowledged: acknowledged,
        p_coupon_code: couponCode.trim() || null,
      });
      if (submitError) throw submitError;
      const booking = data?.[0];
      if (typeof booking?.reference_id !== 'string' || booking.total_amount === null || booking.total_amount === undefined) {
        throw new Error('Supabase did not confirm the booking. Please try again.');
      }
      const totalAmount = Number(booking.total_amount);
      if (!Number.isFinite(totalAmount)) throw new Error('Supabase returned an invalid booking total. Please contact Taroha before retrying.');
      const receipt = parseBookingReceipt(booking.receipt);
      if (!receipt || typeof booking.payment_status !== 'string') {
        throw new Error(`Booking ${booking.reference_id} was received, but its receipt could not be loaded. Contact Taroha before retrying.`);
      }
      setResult({
        ...receipt,
        reference_id: booking.reference_id,
        total_amount: totalAmount,
        payment_status: booking.payment_status,
      });
      onSubmitted();
    } catch (submitError) {
      setError(getErrorMessage(submitError, 'We could not submit your request. Please try again.'));
    } finally {
      submissionLock.current = false;
      setSubmitting(false);
    }
  };
  if (result) return <main className="page-shell"><section className="success-page page-width">
    <div className="success-icon"><CheckCircle2 size={30} /></div>
    <p className="eyebrow">Request received</p>
    <h1>Thank you for choosing Taroha.</h1>
    <p>Your booking request is now with us and is awaiting Taroha’s approval. Please do not make a payment yet; if approved, we will send a secure payment link to <strong>{draft.email}</strong>.</p>
    <div className="booking-reference">
      <span>Booking reference</span><strong>{result.reference_id}</strong>
      <span>Request status</span><strong>pending approval</strong>
    </div>
    <div className="receipt-summary">
      <p className="eyebrow">Your order</p>
      {result.readings.map((reading, index) => <article className="receipt-line" key={`${reading.topic_name}-${index}`}>
        <strong>{reading.topic_name}</strong>
        <span>{reading.format_name} · {money(reading.price)}</span>
        {reading.slot_starts_at && reading.slot_ends_at && <small>{new Date(`${result.selected_date}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'long', year: 'numeric' })} · {formatSlotTime(reading.slot_starts_at)} – {formatSlotTime(reading.slot_ends_at)}</small>}
      </article>)}
      {result.addons.length > 0 && <div className="receipt-addons"><span>Add-ons</span>{result.addons.map((addon, index) => <p key={`${addon.name}-${index}`}>{addon.name}<strong>{money(addon.price)}</strong></p>)}</div>}
      {result.discount_amount > 0 && <>
        <div className="receipt-cost-row"><span>Original total</span><strong>{money(result.original_total_amount)}</strong></div>
        <div className="receipt-cost-row"><span>Offer{result.offer_code ? ` · ${result.offer_code}` : ''}</span><strong>−{money(result.discount_amount)}</strong></div>
      </>}
      <div className="receipt-total"><span>Final payable amount</span><strong>{money(result.total_amount)}</strong></div>
    </div>
    <Button onClick={() => window.location.hash = 'home'}>Return home</Button>
  </section></main>;
  return <main className="page-shell">
    <section className="booking-header page-width"><div><p className="eyebrow">Book a reading</p><h1>Make room for<br /><em>your question.</em></h1></div><p>One thoughtful step at a time. You will see your exact total before anything is submitted.</p></section>
    <section className="booking-shell page-width">
      <div className="booking-main">
        <div className="progress-bar" style={{ gridTemplateColumns: `repeat(${progressLabels.length}, minmax(0, 1fr))` }}>{progressLabels.map((label, index) => <div className={index <= step ? 'progress-step progress-step-active' : 'progress-step'} key={`${label}-${index}`}><span>{index < step ? <Check size={13} /> : index + 1}</span><label>{label}</label></div>)}</div>
        {step === 0 && <div className="booking-step"><StepTitle eyebrow="Step 01" title="What is asking for your attention?" body="Choose one or more areas. Your topics guide each individual reading." />{!topics.length && <p className="public-empty-message">No guidance topics are currently available, so booking cannot continue.</p>}<div className="select-grid">{topics.map(topic => <button type="button" key={topic.id} className={topicIds.includes(topic.id) ? 'select-card select-card-active' : 'select-card'} aria-pressed={topicIds.includes(topic.id)} onClick={() => toggleTopic(topic.id)}><span className="select-check">{topicIds.includes(topic.id) && <Check size={13} />}</span><strong>{topic.name}</strong><p>{topic.description}</p></button>)}</div></div>}
        {isFormatStep && currentTopic && <div className="booking-step">
          <StepTitle eyebrow={`Reading ${step} of ${topicIds.length}`} title={`How would you like to receive your ${currentTopic.name} reading?`} body="Choose your preferred format for this reading." />
          {!services.length && <p className="public-empty-message">No reading services are currently available, so booking cannot continue.</p>}
          <div className="booking-service-list">{services.map(item => { const duration = serviceDurationMinutes(item); return <button type="button" key={item.id} aria-pressed={currentReading?.serviceId === item.id} className={currentReading?.serviceId === item.id ? 'booking-service booking-service-active' : 'booking-service'} onClick={() => updateReading(currentTopic.id, { serviceId: item.id })}><span className="select-check">{currentReading?.serviceId === item.id && <Check size={13} />}</span><div><strong>{item.name}</strong><p>{item.description}</p>{duration && <small><Clock3 size={13} /> {duration}-minute session</small>}</div><b>{money(Number(item.price))}</b></button>; })}</div>
          {currentService?.slug === 'live-call' && <section className="live-call-reading-appointments">
            <div className="availability-note"><CalendarCheck size={18} /><span>Each Live Call reading needs its own 15-minute appointment. Choose an open date, then a different time for each call.</span></div>
            <h3>Choose your appointment date</h3>
            {activeDays.length ? <div className="date-grid">{activeDays.map(day => <button type="button" key={day.id} aria-pressed={draft.date === day.available_date} className={draft.date === day.available_date ? 'date-card date-card-active' : 'date-card'} onClick={() => updateDraft('date', day.available_date)}><span>{new Date(`${day.available_date}T00:00:00`).toLocaleDateString('en-IN', { weekday: 'short' })}</span><strong>{new Date(`${day.available_date}T00:00:00`).getDate()}</strong><small>{new Date(`${day.available_date}T00:00:00`).toLocaleDateString('en-IN', { month: 'short' })}</small></button>)}</div> : <p className="slot-empty">No open dates are currently available.</p>}
            {draft.date && <div className="live-slot-picker">
              <h3>Choose a 15-minute time</h3>
              <p>Times already assigned to another reading in this order are hidden. The server checks availability again before booking.</p>
              {slotsLoading && <div className="slot-loading"><LoaderCircle className="spin" size={18} /> Loading open live-call times…</div>}
              {slotsError && <div className="slot-error" role="alert"><p><AlertCircle size={15} /> {slotsError}</p><button type="button" onClick={() => setSlotRetry(retry => retry + 1)}>Retry loading times</button></div>}
              {!slotsLoading && !slotsError && slotsForCurrentReading.length > 0 && <div className="slot-grid">{slotsForCurrentReading.map(slot => <button type="button" key={slot.id} aria-pressed={currentReading?.slotId === slot.id} className={currentReading?.slotId === slot.id ? 'slot-card slot-card-active' : 'slot-card'} onClick={() => updateReading(currentTopic.id, { slotId: slot.id })}><Clock3 size={15} />{formatSlotTime(slot.starts_at)} – {formatSlotTime(slot.ends_at)}</button>)}</div>}
              {!slotsLoading && !slotsError && slotsForCurrentReading.length === 0 && <p className="slot-empty">{slots.length ? 'Every currently available time is selected for another reading.' : 'No open live-call times are listed for this date.'}</p>}
            </div>}
          </section>}
        </div>}
        {step === addonsStep && <div className="booking-step"><StepTitle eyebrow={`Step ${String(topicIds.length + 2).padStart(2, '0')}`} title="Would you like to add a little more?" body="Optional, never required. Your total updates as you choose." />{!addons.length && <p className="public-empty-message">No add-ons are currently available.</p>}<div className="addon-select-list">{addons.map(addon => <button type="button" key={addon.id} aria-pressed={addonIds.includes(addon.id)} className={addonIds.includes(addon.id) ? 'addon-select addon-select-active' : 'addon-select'} onClick={() => toggleAddon(addon.id)}><span className="select-check">{addonIds.includes(addon.id) && <Check size={13} />}</span><div><strong>{addon.name}</strong><p>{addon.description}</p></div><b>{money(Number(addon.price))}</b></button>)}</div><div className="no-addon"><span>Prefer to keep it simple?</span><button type="button" onClick={() => setAddonIds([])}>Continue without add-ons</button></div></div>}
        {step === detailsStep && <div className="booking-step"><StepTitle eyebrow={`Step ${String(topicIds.length + 3).padStart(2, '0')}`} title="Tell us a little about yourself." body="Your details and question for each reading help us respond with care." /><div className="form-grid"><label>Full name<input required value={draft.customerName} onChange={event => updateDraft('customerName', event.target.value)} placeholder="Your name" autoComplete="name" /></label><label>Email address<input required type="email" value={draft.email} onChange={event => updateDraft('email', event.target.value)} placeholder="you@example.com" autoComplete="email" /></label><label>Indian mobile number<input required type="tel" value={draft.phone} onChange={event => updateDraft('phone', event.target.value)} placeholder="+91 98765 43210" autoComplete="tel" /></label></div><div className="reading-question-list">{topicIds.map((topicId, index) => { const topic = topics.find(item => item.id === topicId); const reading = readingSelections[topicId]; return <section className="reading-question-card" key={topicId}><p className="eyebrow">Reading {index + 1} · {topic?.name}</p><label>Your question or situation<textarea required rows={4} value={reading?.question ?? ''} onChange={event => updateReading(topicId, { question: event.target.value })} placeholder={`What would you like guidance around for ${topic?.name ?? 'this topic'}?`} /></label><label>Additional context <span className="optional">optional</span><textarea rows={3} value={reading?.context ?? ''} onChange={event => updateReading(topicId, { context: event.target.value })} placeholder="Anything else you would like your reader to know?" /></label></section>; })}</div></div>}
        {step === dateStep && <div className="booking-step">
          <StepTitle eyebrow={`Step ${String(dateStep + 1).padStart(2, '0')}`} title="Choose a weekend that feels right." body="Readings are held on dates opened by Taroha. Live-call appointments are selected with each individual reading." />
          <div className="availability-note"><CalendarCheck size={18} /><span>Dates are manually opened and capacity-controlled.</span></div>
          {activeDays.length ? <div className="date-grid">{activeDays.map(day => <button type="button" key={day.id} aria-pressed={draft.date === day.available_date} className={draft.date === day.available_date ? 'date-card date-card-active' : 'date-card'} onClick={() => updateDraft('date', day.available_date)}><span>{new Date(`${day.available_date}T00:00:00`).toLocaleDateString('en-IN', { weekday: 'short' })}</span><strong>{new Date(`${day.available_date}T00:00:00`).getDate()}</strong><small>{new Date(`${day.available_date}T00:00:00`).toLocaleDateString('en-IN', { month: 'short' })}</small></button>)}</div> : <div className="empty-state compact"><CalendarDays size={23} /><h3>No dates are open yet.</h3><p>Please check back soon or contact Taroha for availability.</p></div>}
        </div>}
        {step === reviewStep && <form className="booking-step" onSubmit={submit} noValidate>
          <StepTitle eyebrow={`Step ${String(reviewStep + 1).padStart(2, '0')}`} title="Review before you send." body="Your request is not confirmed until Taroha approves availability and verifies payment." />
          <div className="review-details">
            <div><span>Customer</span><strong>{draft.customerName}</strong><p>{draft.email} · {draft.phone}</p></div>
            {topicIds.map((topicId, index) => {
              const topic = topics.find(item => item.id === topicId);
              const service = services.find(item => item.id === readingSelections[topicId]?.serviceId);
              const reading = readingSelections[topicId];
              const slot = slots.find(item => item.id === reading?.slotId);
              return <div className="review-reading-detail" key={topicId}>
                <span>Reading {index + 1} · {topic?.name}</span>
                <strong>{service?.name} · {service ? money(Number(service.price)) : 'Format required'}</strong>
                <p>{reading?.question}</p>
                {reading?.context && <p>{reading.context}</p>}
                {service?.slug === 'live-call' && <p>{draft.date ? new Date(`${draft.date}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'long', year: 'numeric' }) : 'Date required'} · {slot ? `${formatSlotTime(slot.starts_at)} – ${formatSlotTime(slot.ends_at)}` : 'Choose a time'}</p>}
              </div>;
            })}
            <div><span>Requested date</span><strong>{draft.date ? new Date(`${draft.date}T00:00:00`).toLocaleDateString('en-IN', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' }) : '—'}</strong><p>{hasLiveCall ? 'Individual appointment times are listed with each Live Call reading.' : 'No specific time required'}</p></div>
          </div>
          <div className="booking-offer">
            <p className="eyebrow">Have a coupon?</p>
            <div className="booking-offer-controls">
              <label>Coupon code<input value={couponCode} onChange={event => {
                setCouponCode(event.target.value);
                setOfferQuote(null);
                setOfferError('');
                setError('');
              }} maxLength={40} autoCapitalize="characters" /></label>
              <button type="button" className="button button-secondary" onClick={() => void applyCoupon()} disabled={quotingOffer}>
                {quotingOffer ? 'Checking…' : 'Apply coupon'}
              </button>
            </div>
            <p className="payment-privacy-note">Coupons apply only to Detailed Voice Reading and Live Call Session. One successful redemption per customer.</p>
            {offerError && <p className="form-error" role="alert"><AlertCircle size={15} /> {offerError}</p>}
            {offerQuote && <div className="offer-quote" role="status">
              <p><span>Original total</span><strong>{money(offerQuote.original_amount)}</strong></p>
              <p><span>{offerQuote.coupon_code} · {offerQuote.discount_percentage}% off</span><strong>−{money(offerQuote.discount_amount)}</strong></p>
              <p className="offer-quote-final"><span>Final payable amount</span><strong>{money(offerQuote.final_amount)}</strong></p>
            </div>}
          </div>
          <div className="policy-ack"><p className="eyebrow">Before you book</p>{policies.map(policy => <span key={policy}><Check size={14} /> {policy}</span>)}<label className="consent-line"><input type="checkbox" checked={acknowledged} onChange={event => { setAcknowledged(event.target.checked); setError(''); }} required /><span>I have read and acknowledge the booking policies.</span></label></div>
          {error && <p className="form-error" role="alert"><AlertCircle size={15} /> {error}</p>}
          {error && hasLiveCall && <button type="button" className="review-availability-link" onClick={() => { setError(''); setStep(firstLiveCallStep); }}>Review live-call selections</button>}
          <Button type="submit" disabled={submitting}>{submitting ? 'Submitting request…' : 'Submit booking request'}</Button>
        </form>}
        {step < reviewStep && <div className="booking-controls">{step > 0 && <button className="back-button" onClick={() => { setError(''); setStep(step - 1); }}><ChevronLeft size={16} /> Back</button>}<Button onClick={next} disabled={isFormatStep && !canContinueFormat}>{step === dateStep ? 'Review request' : 'Continue'} <ArrowRight size={16} /></Button></div>}
        {error && step < reviewStep && <p className="form-error booking-error" role="alert"><AlertCircle size={15} /> {error}</p>}
      </div>
      <OrderSummary services={services} addons={addons} selectedAddonIds={addonIds} topics={topics} selectedTopicIds={topicIds} readings={readingSelections} slots={slots} selectedDate={draft.date} />
    </section>
  </main>;
}

function StepTitle({ eyebrow, title, body }: { eyebrow: string; title: string; body: string }) { return <div className="step-title"><p className="eyebrow">{eyebrow}</p><h2>{title}</h2><p>{body}</p></div>; }

function ContactPage({ navigate }: { navigate: (page: Page) => void }) {
  return <main className="page-shell"><section className="page-hero page-width"><p className="eyebrow">Contact</p><h1>Let’s make space<br /><em>for the question.</em></h1><p>For booking questions, availability or a little help choosing a format, write to Taroha.</p></section><section className="contact-grid page-width"><div className="contact-card"><Mail size={21} /><p className="eyebrow">Email</p><a href="mailto:taroha.official@gmail.com">taroha.official@gmail.com</a><span>We usually reply within 1–2 business days.</span></div><div className="contact-card"><MessageCircle size={21} /><p className="eyebrow">WhatsApp</p><a href="https://wa.me/918712410249" target="_blank" rel="noreferrer">+91 87124 10249</a><span>For booking-related conversations.</span></div><div className="contact-card"><Instagram size={21} /><p className="eyebrow">Instagram</p><a href="https://www.instagram.com/taroha.official" target="_blank" rel="noreferrer">@taroha.official</a><span>Follow along for gentle reminders.</span></div></section><section className="contact-bottom page-width"><div><p className="eyebrow">Ready when you are</p><h2>Start with what<br /><em>you know.</em></h2></div><Button onClick={() => navigate('booking')}>Book a reading</Button></section></main>;
}

function AuthPanel({ onAuthenticated }: { onAuthenticated: (session: Session) => void }) {
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [error, setError] = useState('');
  const [success, setSuccess] = useState('');
  const [busy, setBusy] = useState(false);
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    setBusy(true);
    setError('');
    setSuccess('');
    try {
      const { data, error: signInError } = await supabase.auth.signInWithPassword({ email, password });
      if (signInError) throw signInError;
      if (!data.session) {
        setError('Sign-in did not establish a session. Please try again.');
        return;
      }
      setSuccess('Signed in. Verifying administrator access…');
      onAuthenticated(data.session);
    } catch (signInError) {
      setError(getErrorMessage(signInError, 'We could not sign you in. Please try again.'));
    } finally {
      setBusy(false);
    }
  };
  return <div className="auth-card"><div className="auth-lock"><LockKeyhole size={20} /></div><p className="eyebrow">Private area</p><h1>Welcome back.</h1><p>Sign in to manage bookings, payments, availability and your website.</p><form onSubmit={submit}><label>Email address<input required type="email" autoComplete="username" value={email} onChange={event => setEmail(event.target.value)} /></label><label>Password<input required type="password" autoComplete="current-password" value={password} onChange={event => setPassword(event.target.value)} /></label>{error && <p className="form-error"><AlertCircle size={15} /> {error}</p>}{success && <p className="form-message"><CheckCircle2 size={15} /> {success}</p>}<Button type="submit" disabled={busy}>{busy ? 'Please wait…' : 'Sign in securely'}</Button></form></div>;
}

function AdminPage({ session, sessionStatus, sessionError, retrySessionCheck, onAuthenticated, content, services, availability, availabilityLoading, availabilityError, reviews, refresh }: { session: Session | null; sessionStatus: 'loading' | 'ready' | 'error'; sessionError: string; retrySessionCheck: () => void; onAuthenticated: (session: Session) => void; content: SiteContent; services: Service[]; availability: AvailabilityDay[]; availabilityLoading: boolean; availabilityError: string; reviews: Review[]; refresh: () => void }) {
  const [profileCheck, setProfileCheck] = useState<ProfileCheck | null>(null);
  const [bookings, setBookings] = useState<AdminBookingRecord[]>([]);
  const [bookingLoadError, setBookingLoadError] = useState('');
  const [tab, setTab] = useState<'overview' | 'bookings' | 'availability' | 'slots' | 'payments' | 'offers' | 'reviews' | 'content'>('overview');
  const [loading, setLoading] = useState(false);
  const [bookingFilter, setBookingFilter] = useState('all');
  const [search, setSearch] = useState('');
  const [profileRetry, setProfileRetry] = useState(0);
  const [logoutError, setLogoutError] = useState('');
  const [loggingOut, setLoggingOut] = useState(false);
  const [workflowModal, setWorkflowModal] = useState<{ booking: AdminBookingRecord; mode: WorkflowModalMode } | null>(null);
  const [workflowNotice, setWorkflowNotice] = useState('');
  const [workflowToast, setWorkflowToast] = useState<{ type: 'success' | 'error'; message: string } | null>(null);
  const [deliveryBusy, setDeliveryBusy] = useState<Record<string, boolean>>({});
  const deliveryLocks = useRef(new Set<string>());
  const [workflowRefresh, setWorkflowRefresh] = useState(0);
  const userId = session?.user.id;
  useEffect(() => {
    if (!session || !userId) return;
    let active = true;
    setProfileCheck({ session, status: 'loading' });
    setBookings([]);
    const loadProfile = async () => {
      try {
        const { data, error } = await supabase.from('profiles').select('role, full_name').eq('id', userId).maybeSingle();
        if (error) throw error;
        if (!data) {
          if (active) setProfileCheck({ session, status: 'error', message: 'No profile was found for this account, so administrator access could not be verified.' });
          return;
        }
        if (active) setProfileCheck({ session, status: 'ready', profile: data });
      } catch (error) {
        if (active) setProfileCheck({ session, status: 'error', message: getErrorMessage(error, 'We could not verify your administrator profile. Please try again.') });
      }
    };
    void loadProfile();
    return () => { active = false; };
  }, [session, userId, profileRetry]);
  const profileState = session && profileCheck?.session === session
    ? profileCheck
    : session ? { session, status: 'loading' as const } : null;
  const profile = profileState?.status === 'ready' ? profileState.profile : null;
  const isAdmin = profile?.role === 'admin';
  const signOut = async () => {
    setLoggingOut(true);
    setLogoutError('');
    try {
      const { error } = await supabase.auth.signOut();
      if (error) throw error;
    } catch (error) {
      setLogoutError(getErrorMessage(error, 'We could not sign you out. Please try again.'));
    } finally {
      setLoggingOut(false);
    }
  };
  useEffect(() => {
    if (!isAdmin) return;
    setLoading(true);
    setBookingLoadError('');
    let active = true;
    const loadBookings = async () => {
      try {
        const { data: cleanupResult, error: cleanupError } = await supabase.functions.invoke('booking-workflow', {
          body: { action: 'admin_cleanup_expired' },
        });
        if (cleanupError) {
          if (active) setWorkflowNotice(`Expired reservation cleanup could not run: ${cleanupError.message}`);
        } else if (isRecord(cleanupResult) && cleanupResult.ok !== true) {
          if (active) setWorkflowNotice(`Expired reservation cleanup could not run: ${typeof cleanupResult.error === 'string' ? cleanupResult.error : 'Unknown error'}`);
        }
        const [bookingsResult, topicsResult] = await Promise.all([
          supabase.from('bookings').select('*, services(name, slug), appointment_slots(starts_at, ends_at), payments(id, utr_reference, amount, status, submitted_at, verified_at, rejected_at), booking_line_items(id, booking_id, topic_id, service_id, reading_order, price_at_booking, question, additional_context, slot_id, guidance_topics(name), services(name, slug, duration_minutes), appointment_slots(starts_at, ends_at))').order('created_at', { ascending: false }),
          supabase.from('guidance_topics').select('id, name'),
        ]);
        if (bookingsResult.error) throw bookingsResult.error;
        const bookingIds = (bookingsResult.data ?? []).map(booking => booking.id);
        const deliveryResult = bookingIds.length
          ? await supabase.from('workflow_email_events')
            .select('id, booking_id, event_type, status, action_request_id, last_error, created_at, delivered_at')
            .in('booking_id', bookingIds)
            .order('created_at', { ascending: true })
            .order('id', { ascending: true })
          : { data: [], error: null };
        if (deliveryResult.error) throw deliveryResult.error;
        if (active) {
          const names: Record<string, string> = {};
          if (!topicsResult.error) {
            for (const topic of topicsResult.data ?? []) names[topic.id] = topic.name;
          }
          const topicLookupError = topicsResult.error
            ? getErrorMessage(topicsResult.error, 'Legacy booking topic names could not be loaded.')
            : undefined;
          const deliveryByBooking = new Map<string, AdminWorkflowDelivery[]>();
          for (const event of (deliveryResult.data ?? []) as AdminWorkflowDelivery[]) {
            deliveryByBooking.set(event.booking_id, [...(deliveryByBooking.get(event.booking_id) ?? []), event]);
          }
          setBookings((bookingsResult.data ?? []).map(booking => ({
            ...booking,
            workflow_events: deliveryByBooking.get(booking.id) ?? [],
            legacy_topic_names: (booking.topic_ids ?? []).map((topicId: string) => names[topicId] ?? `Topic unavailable (${topicId})`),
            legacy_topic_lookup_error: topicLookupError,
          })) as AdminBookingRecord[]);
        }
      } catch (error) {
        if (active) setBookingLoadError(getErrorMessage(error, 'Bookings could not be loaded.'));
      } finally {
        if (active) setLoading(false);
      }
    };
    void loadBookings();
    return () => { active = false; };
  }, [isAdmin, refresh]);
  if (sessionStatus === 'loading') return <main className="admin-shell"><div className="loading-state"><LoaderCircle className="spin" size={23} /> Checking your session…</div></main>;
  if (sessionStatus === 'error') return <main className="admin-shell"><div className="auth-card"><div className="auth-lock"><AlertCircle size={20} /></div><p className="eyebrow">Session check failed</p><h1>We could not check your sign-in.</h1><p>{sessionError}</p><Button onClick={retrySessionCheck} icon={<ArrowRight size={16} />}>Retry session check</Button></div></main>;
  if (!session) return <main className="admin-shell"><AuthPanel onAuthenticated={onAuthenticated} /></main>;
  if (profileState?.status === 'loading') return <main className="admin-shell"><div className="loading-state"><LoaderCircle className="spin" size={23} /> Checking your access…</div></main>;
  if (profileState?.status === 'error') return <main className="admin-shell"><div className="auth-card"><div className="auth-lock"><AlertCircle size={20} /></div><p className="eyebrow">Access check failed</p><h1>We could not verify your access.</h1><p>{profileState.message}</p><Button onClick={() => setProfileRetry(retry => retry + 1)} icon={<ArrowRight size={16} />}>Retry access check</Button></div></main>;
  if (!isAdmin) return <main className="admin-shell"><div className="auth-card"><div className="auth-lock"><ShieldCheck size={20} /></div><p className="eyebrow">Access restricted</p><h1>This area is private.</h1><p>Your account is signed in, but it does not have administrator access.</p>{logoutError && <p className="form-error"><AlertCircle size={15} /> {logoutError}</p>}<Button onClick={signOut} disabled={loggingOut} variant="secondary">{loggingOut ? 'Signing out…' : 'Sign out'}</Button></div></main>;
  const counts = {
    pending: bookings.filter(booking => ['pending', 'pending_approval'].includes(booking.status)).length,
    awaiting: bookings.filter(booking => ['awaiting_payment', 'payment_submitted'].includes(booking.status)).length,
    confirmed: bookings.filter(booking => booking.status === 'confirmed').length,
    completed: bookings.filter(booking => booking.status === 'completed').length,
    cancelled: bookings.filter(booking => ['cancelled', 'rejected', 'expired'].includes(booking.status)).length,
    revenue: bookings.filter(booking => booking.payment_status === 'paid').reduce((sum, booking) => sum + Number(booking.total_amount), 0),
  };
  const filteredBookings = bookings.filter(booking => (bookingFilter === 'all' || booking.status === bookingFilter) && `${booking.reference_id} ${booking.customer_name} ${booking.customer_email}`.toLowerCase().includes(search.toLowerCase()));
  const updateBooking = async (id: string, status: BookingRecord['status']) => {
    const { data, error } = await supabase.from('bookings').update({
      status,
      payment_status: status === 'confirmed' ? 'paid' : undefined,
      completed_at: status === 'completed' ? new Date().toISOString() : undefined,
    }).eq('id', id).select('id').maybeSingle();
    if (error) {
      setWorkflowNotice(`Booking update failed: ${error.message}`);
      setWorkflowToast({ type: 'error', message: `Booking update failed: ${error.message}` });
      return;
    }
    if (!data) {
      setWorkflowNotice('No booking was updated. Confirm that your signed-in account is an administrator.');
      setWorkflowToast({ type: 'error', message: 'No booking was updated. Confirm administrator access and retry.' });
      return;
    }
    const message = status === 'completed' ? 'Booking marked Completed ✓.' : status === 'confirmed'
      ? 'Legacy manual confirmation updated the parent booking only; it did not create a verified payments record.'
      : 'Booking status updated.';
    setWorkflowNotice(message);
    setWorkflowToast({ type: 'success', message });
    refresh();
  };
  const sendBookingDelivery = async (booking: AdminBookingRecord, kind: DeliveryKind, resend: boolean) => {
    const lockKey = `${booking.id}:${kind}`;
    if (deliveryLocks.current.has(lockKey)) return;
    const eventType = kind === 'approval' ? 'request_approved' : 'payment_link';
    const previous = [...(booking.workflow_events ?? [])].reverse().find(event => event.event_type === eventType);
    if (resend && previous?.status === 'sent') {
      const details = kind === 'payment_link' ? ' The current payment link will be revoked.' : '';
      if (!window.confirm(`Resend the ${kind === 'approval' ? 'approval email' : 'payment link'} to ${booking.customer_email}?${details}`)) return;
    }
    const deliveryMayBeUncertain = previous?.status === 'uncertain'
      || (previous?.status === 'pending' && Boolean(previous.action_request_id)
        && Date.now() - Date.parse(previous.created_at) >= 5 * 60 * 1000);
    if (resend && deliveryMayBeUncertain) {
      const details = kind === 'payment_link' ? ' The current payment link will be rotated.' : '';
      if (!window.confirm(`The last delivery result is uncertain. Check with the customer before continuing. Resend anyway?${details}`)) return;
    }
    deliveryLocks.current.add(lockKey);
    setDeliveryBusy(current => ({ ...current, [lockKey]: true }));
    const title = kind === 'approval' ? 'approval email' : 'payment link';
    setWorkflowToast(null);
    setWorkflowNotice('');
    try {
      const { data, error } = await supabase.functions.invoke('booking-workflow', {
        body: {
          action: kind === 'approval' ? 'admin_send_approval_email' : 'admin_send_payment_link',
          booking_id: booking.id,
          request_id: crypto.randomUUID(),
          resend,
        },
      });
      if (error) throw new Error(await edgeFunctionErrorMessage(error, `${title} could not be sent.`));
      if (!isRecord(data) || data.ok !== true || typeof data.delivery_status !== 'string') {
        throw new Error(isRecord(data) && typeof data.error === 'string' ? data.error : `${title} delivery status could not be confirmed.`);
      }
      if (data.delivery_status === 'sent') {
        const deliveredAt = typeof data.delivered_at === 'string'
          ? new Date(data.delivered_at).toLocaleString('en-IN')
          : 'time unavailable';
        const message = `${kind === 'approval' ? 'Approval email' : 'Payment link'} sent ✓ (${deliveredAt}).`;
        setWorkflowNotice(message);
        setWorkflowToast({ type: 'success', message });
      } else {
        const failure = typeof data.email_error === 'string' && data.email_error
          ? data.email_error
          : `Delivery status: ${data.delivery_status}.`;
        const message = `${kind === 'approval' ? 'Approval email' : 'Payment link'} ${data.delivery_status}: ${failure}`;
        setWorkflowNotice(message);
        setWorkflowToast({ type: 'error', message });
      }
      setWorkflowRefresh(version => version + 1);
      refresh();
    } catch (error) {
      const message = await edgeFunctionErrorMessage(error, `${title} could not be sent.`);
      setWorkflowNotice(`${kind === 'approval' ? 'Approval email' : 'Payment link'} failed: ${message}`);
      setWorkflowToast({ type: 'error', message: `${title} failed: ${message}` });
      setWorkflowRefresh(version => version + 1);
      refresh();
    } finally {
      deliveryLocks.current.delete(lockKey);
      setDeliveryBusy(current => ({ ...current, [lockKey]: false }));
    }
  };
  const toggleDay = async (day: AvailabilityDay) => {
    const { data, error } = await supabase.from('availability_days').update({ is_open: !day.is_open }).eq('id', day.id).select('id').maybeSingle();
    if (error) throw error;
    if (!data) throw new Error('No availability record was updated. Refresh the dashboard and try again.');
    refresh();
  };
  const addAvailability = async (date: string) => {
    const { error } = await supabase.from('availability_days').insert({ available_date: date, is_open: true });
    if (error) throw error;
    refresh();
  };
  const saveAvailabilityCapacities = async (day: AvailabilityDay, capacities: AvailabilityCapacities) => {
    const { data, error } = await supabase.from('availability_days').update(capacities).eq('id', day.id).select('id').maybeSingle();
    if (error) throw error;
    if (!data) throw new Error('No availability record was updated. Refresh the dashboard and try again.');
    refresh();
  };
  const tabItems = [{ key: 'overview', label: 'Overview', icon: LayoutDashboard }, { key: 'bookings', label: 'Bookings', icon: BookOpenText }, { key: 'availability', label: 'Availability', icon: CalendarDays }, { key: 'slots', label: 'Live-call slots', icon: Clock3 }, { key: 'payments', label: 'Payment setup', icon: WalletCards }, { key: 'offers', label: 'Manage Offer', icon: Sparkles }, { key: 'reviews', label: 'Reviews', icon: Star }, { key: 'content', label: 'Website content', icon: Pencil }];
  const openWorkflow = (booking: AdminBookingRecord, mode: WorkflowModalMode) => setWorkflowModal({ booking, mode });
  const refreshWorkflow = (notice?: { type: 'success' | 'error'; message: string }) => {
    setWorkflowRefresh(version => version + 1);
    refresh();
    if (notice) {
      setWorkflowNotice(notice.message);
      setWorkflowToast(notice);
    }
  };
  return <main className="admin-shell">
    <div className="admin-layout">
      <aside className="admin-sidebar">
        <div className="admin-logo"><Logo compact /><span>studio control</span></div>
        <div className="admin-nav">{tabItems.map(item => {
          const Icon = item.icon;
          return <button key={item.key} className={tab === item.key ? 'admin-nav-link admin-nav-link-active' : 'admin-nav-link'} onClick={() => setTab(item.key as typeof tab)}><Icon size={17} />{item.label}</button>;
        })}</div>
        <div className="admin-side-bottom">
          <span><CircleUserRound size={16} /> {profile.full_name || session.user.email}</span>
          {logoutError && <p className="form-error"><AlertCircle size={15} /> {logoutError}</p>}
          <button onClick={signOut} disabled={loggingOut}><LogOutIcon /> {loggingOut ? 'Signing out…' : 'Sign out'}</button>
        </div>
      </aside>
      <section className="admin-main">
        <div className="admin-topbar">
          <div><p className="eyebrow">Taroha / private dashboard</p><h1>{tabItems.find(item => item.key === tab)?.label}</h1></div>
          <button className="admin-view-site" onClick={() => window.location.hash = 'home'}><ExternalLink size={15} /> View website</button>
        </div>
        {workflowToast && <div className={`admin-action-toast admin-action-toast-${workflowToast.type}`} role={workflowToast.type === 'error' ? 'alert' : 'status'} aria-live="polite">
          <span>{workflowToast.message}</span>
          <button type="button" onClick={() => setWorkflowToast(null)} aria-label="Dismiss notification"><X size={16} /></button>
        </div>}
        {workflowNotice && <p className={workflowToast?.type === 'error' || workflowNotice.toLowerCase().includes('failed') || workflowNotice.toLowerCase().includes('could not') || workflowNotice.toLowerCase().includes('uncertain') ? 'form-error workflow-notice' : 'form-message workflow-notice'} role="status">{workflowNotice}</p>}
        {tab === 'overview' && <div className="admin-content">
          <div className="stat-grid">
            <StatCard label="Pending approval" value={counts.pending} icon={<Clock3 size={18} />} tone="sand" />
            <StatCard label="Awaiting payment" value={counts.awaiting} icon={<WalletCards size={18} />} tone="blue" />
            <StatCard label="Confirmed" value={counts.confirmed} icon={<CheckCircle2 size={18} />} tone="green" />
            <StatCard label="Verified revenue" value={money(counts.revenue)} icon={<CircleDollarSign size={18} />} tone="dark" />
          </div>
          <div className="admin-two-col">
            <div className="admin-panel">
              <div className="panel-heading"><div><p className="eyebrow">Latest requests</p><h2>Bookings to look at</h2></div><button className="text-link" onClick={() => setTab('bookings')}>View all <ArrowRight size={14} /></button></div>
              {bookingLoadError ? <p className="booking-load-error" role="alert">{bookingLoadError}</p> : bookings.slice(0, 5).map(booking => <BookingRow key={booking.id} booking={booking} onUpdate={updateBooking} onWorkflow={openWorkflow} onDelivery={sendBookingDelivery} deliveryBusy={deliveryBusy} />)}
              {!loading && !bookingLoadError && !bookings.length && <EmptyAdmin text="New booking requests will appear here." />}
            </div>
            <div className="admin-panel">
              <div className="panel-heading"><div><p className="eyebrow">This week</p><h2>Open dates</h2></div><CalendarDays size={19} /></div>
              {availability.filter(day => day.is_open).slice(0, 6).map(day => <div className="availability-mini" key={day.id}><div><strong>{new Date(`${day.available_date}T00:00:00`).toLocaleDateString('en-IN', { weekday: 'short', day: 'numeric', month: 'short' })}</strong><span>Open for requests</span></div><span className="status-dot status-dot-open" /></div>)}
            </div>
          </div>
        </div>}
        {tab === 'bookings' && <div className="admin-content">
          <EmailDeliveryFailures refreshKey={workflowRefresh} />
          <div className="admin-toolbar">
            <div className="search-field"><Search size={16} /><input placeholder="Search by name or booking ID" value={search} onChange={event => setSearch(event.target.value)} /></div>
            <div className="filter-select"><Filter size={15} /><select value={bookingFilter} onChange={event => setBookingFilter(event.target.value)}>
              <option value="all">All bookings</option>
              <option value="pending_approval">Pending approval</option>
              <option value="pending">Legacy pending</option>
              <option value="awaiting_payment">Awaiting payment</option>
              <option value="payment_submitted">Payment submitted</option>
              <option value="confirmed">Confirmed</option>
              <option value="completed">Completed</option>
              <option value="rejected">Rejected</option>
              <option value="expired">Expired</option>
              <option value="cancelled">Cancelled</option>
            </select></div>
          </div>
          <div className="admin-panel table-panel">
            <div className="booking-table-head"><span>Customer</span><span>Reading</span><span>Date</span><span>Status</span><span>Amount</span><span>Action</span></div>
            {loading ? <div className="loading-state"><LoaderCircle className="spin" size={20} /> Loading bookings…</div>
              : bookingLoadError ? <p className="booking-load-error" role="alert">{bookingLoadError}</p>
                : filteredBookings.length ? filteredBookings.map(booking => <BookingRow key={booking.id} booking={booking} onUpdate={updateBooking} onWorkflow={openWorkflow} onDelivery={sendBookingDelivery} deliveryBusy={deliveryBusy} detailed />)
                  : <EmptyAdmin text="No bookings match this view." />}
          </div>
        </div>}
        {tab === 'availability' && <AvailabilityAdmin availability={availability} loading={availabilityLoading} error={availabilityError} onRetry={refresh} onAddDate={addAvailability} onToggle={toggleDay} onUpdateCapacities={saveAvailabilityCapacities} />}
        {tab === 'slots' && <AppointmentSlotsAdmin availability={availability} onChanged={refresh} />}
        {tab === 'payments' && <PaymentSettingsAdmin />}
        {tab === 'offers' && <OffersAdmin />}
        {tab === 'reviews' && <ReviewsAdmin reviews={reviews} services={services} refresh={refresh} />}
        {tab === 'content' && <ContentAdmin content={content} refresh={refresh} />}
      </section>
    </div>
    {workflowModal && <BookingWorkflowModal
      booking={workflowModal.booking}
      mode={workflowModal.mode}
      onClose={() => setWorkflowModal(null)}
      onDone={refreshWorkflow}
    />}
  </main>;
}

function LogOutIcon() { return <span className="logout-icon">↗</span>; }
function StatCard({ label, value, icon, tone }: { label: string; value: string | number; icon: ReactNode; tone: string }) { return <div className={`stat-card stat-card-${tone}`}><span className="stat-icon">{icon}</span><p>{label}</p><strong>{value}</strong><span className="stat-trend">Live from database</span></div>; }
function BookingRow({
  booking,
  onUpdate,
  onWorkflow,
  onDelivery,
  deliveryBusy,
  detailed = false,
}: {
  booking: AdminBookingRecord;
  onUpdate: (id: string, status: BookingRecord['status']) => void;
  onWorkflow?: (booking: AdminBookingRecord, mode: WorkflowModalMode) => void;
  onDelivery: (booking: AdminBookingRecord, kind: DeliveryKind, resend: boolean) => void;
  deliveryBusy: Record<string, boolean>;
  detailed?: boolean;
}) {
  const lineItems = [...(booking.booking_line_items ?? [])].sort((a, b) => a.reading_order - b.reading_order);
  const latestEvent = (eventType: string) => [...(booking.workflow_events ?? [])].reverse().find(event => event.event_type === eventType);
  const approvalEmail = latestEvent('request_approved');
  const paymentLink = latestEvent('payment_link');
  const submittedPayment = booking.payments?.find(payment => payment.status === 'submitted');
  const verifiedPayment = booking.payments?.find(payment => payment.status === 'verified');
  const failedPayment = booking.payments?.find(payment => payment.status === 'rejected');
  const paymentEvidence = verifiedPayment ?? submittedPayment;
  // Older approved bookings predate payment-link delivery tracking. A payment
  // submission proves the customer reached the private payment page, so show
  // that link as used instead of leaving the stage misleadingly pending.
  const paymentLinkStatus = paymentEvidence ? 'used' : paymentLink?.status ?? 'pending';
  const paymentLinkTimestamp = paymentEvidence?.submitted_at
    ?? paymentLink?.delivered_at
    ?? paymentLink?.created_at
    ?? null;
  const bookingWorkflowStatus = booking.status === 'confirmed' || booking.status === 'completed'
    ? booking.status
    : booking.status === 'awaiting_payment'
      ? 'awaiting_payment'
      : booking.status === 'payment_submitted'
        ? 'payment_submitted'
        : booking.status === 'rejected' || booking.status === 'cancelled' || booking.status === 'expired'
          ? booking.status
          : 'pending';
  const bookingWorkflowTimestamp = booking.status === 'completed'
    ? booking.completed_at
    : booking.status === 'confirmed'
      ? verifiedPayment?.verified_at ?? booking.approved_at ?? null
      : booking.status === 'awaiting_payment'
        ? booking.approved_at ?? null
        : booking.status === 'payment_submitted'
          ? submittedPayment?.submitted_at ?? null
          : booking.status === 'cancelled'
            ? booking.cancelled_at ?? null
            : booking.status === 'rejected'
              ? booking.rejected_at ?? null
              : ['pending', 'pending_approval'].includes(booking.status)
                ? booking.created_at
                : null;
  const legacyTopics = booking.legacy_topic_names ?? (booking.topic_ids ?? []).map(topicId => `Topic unavailable (${topicId})`);
  const legacySlotTime = booking.appointment_slots
    ? `${formatSlotTime(booking.appointment_slots.starts_at)} – ${formatSlotTime(booking.appointment_slots.ends_at)}`
    : booking.services?.slug === 'live-call' ? 'Time unavailable' : '';
  return <div className={detailed ? 'booking-row booking-row-detailed' : 'booking-row'}>
    <div className="booking-customer"><span className="customer-avatar">{booking.customer_name.charAt(0)}</span><div><strong>{booking.customer_name}</strong><span>{booking.reference_id}</span></div></div>
    <div className="booking-service-cell">
      {lineItems.length ? <div className="booking-reading-lines">{lineItems.map(item => <article key={item.id}>
        <strong>{item.guidance_topics?.name ?? 'Guidance topic'}</strong>
        <span>{item.services?.name ?? 'Reading format'}{serviceDurationMinutes(item.services) ? ` · ${serviceDurationMinutes(item.services)}-minute session` : ''} · {money(Number(item.price_at_booking))}</span>
        <p>{item.question}</p>
        {item.additional_context && <small>{item.additional_context}</small>}
        {item.services?.slug === 'live-call' && <small className="booking-line-slot">{item.appointment_slots ? `${formatSlotTime(item.appointment_slots.starts_at)} – ${formatSlotTime(item.appointment_slots.ends_at)}` : 'Time unavailable'}</small>}
      </article>)}</div> : <div className="booking-reading-lines"><article>
        <strong>{legacyTopics.length ? legacyTopics.join(', ') : 'Guidance topic unavailable'}</strong>
        <span>{booking.services?.name || 'Reading'}{booking.services?.slug === 'live-call' ? ' · 15-minute session' : ''}</span>
        {booking.question && <p>{booking.question}</p>}
        {booking.additional_context && <small>{booking.additional_context}</small>}
        {booking.legacy_topic_lookup_error && <small>Topic names could not be loaded: {booking.legacy_topic_lookup_error}</small>}
      </article></div>}
    </div>
    <div className="booking-date-cell">
      <span>{new Date(`${booking.selected_date}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'short' })}</span>
      {!lineItems.length && legacySlotTime && <small className="booking-slot-time">{legacySlotTime}</small>}
    </div>
    <span className={`status-pill status-${booking.status}`}>{booking.status.replace(/_/g, ' ')}</span>
    <strong className="booking-amount">{money(Number(booking.total_amount))}<small className="booking-payment-status">{booking.payment_status.replace('_', ' ')}</small></strong>
    <div className="booking-workflow-tracker" aria-label={`Workflow for ${booking.reference_id}`}>
      <WorkflowStep label="Approval email" status={approvalEmail?.status ?? 'pending'} timestamp={approvalEmail?.delivered_at ?? approvalEmail?.created_at} error={approvalEmail?.last_error} />
      <WorkflowStep label="Payment link" status={paymentLinkStatus} timestamp={paymentLinkTimestamp} error={paymentEvidence ? null : paymentLink?.last_error} />
      <WorkflowStep label="Payment" status={verifiedPayment ? 'verified' : submittedPayment ? 'pending' : failedPayment ? 'failed' : 'pending'} timestamp={verifiedPayment?.verified_at ?? submittedPayment?.submitted_at ?? failedPayment?.rejected_at ?? null} />
      <WorkflowStep label="Booking" status={bookingWorkflowStatus} timestamp={bookingWorkflowTimestamp} />
    </div>
    <div className="booking-actions">
      {['pending', 'pending_approval'].includes(booking.status) && <>
        <button onClick={() => onWorkflow?.(booking, 'approve')}>Approve request</button>
        <button className="booking-cancel" onClick={() => onWorkflow?.(booking, 'reject_request')}>Decline</button>
        {!lineItems.length && <button className="legacy-manual-confirm" onClick={() => onUpdate(booking.id, 'confirmed')}>Manual confirm (legacy)</button>}
      </>}
      {['awaiting_payment', 'payment_submitted'].includes(booking.status) && booking.payments?.some(payment => payment.status === 'submitted') && <button onClick={() => onWorkflow?.(booking, 'review_payment')}>Review payment</button>}
      {['awaiting_payment', 'payment_submitted', 'confirmed', 'completed'].includes(booking.status) && <DeliveryAction kind="approval" booking={booking} event={approvalEmail} busy={Boolean(deliveryBusy[`${booking.id}:approval`])} onDelivery={onDelivery} />}
      {booking.status === 'awaiting_payment' && !submittedPayment && <DeliveryAction kind="payment_link" booking={booking} event={paymentLink} busy={Boolean(deliveryBusy[`${booking.id}:payment_link`])} onDelivery={onDelivery} />}
      {booking.status === 'awaiting_payment' && !lineItems.length && <button className="legacy-manual-confirm" onClick={() => onUpdate(booking.id, 'confirmed')}>Manual confirm (legacy)</button>}
      {booking.status === 'confirmed' && <button onClick={() => onUpdate(booking.id, 'completed')}>Complete</button>}
      {['pending', 'pending_approval', 'awaiting_payment'].includes(booking.status) && <button className="booking-cancel" onClick={() => onUpdate(booking.id, 'cancelled')}>Cancel</button>}
    </div>
  </div>;
}

function WorkflowStep({ label, status, timestamp, error }: {
  label: string;
  status: string;
  timestamp?: string | null;
  error?: string | null;
}) {
  const visibleStatus = status === 'sent' ? 'Sent' : status === 'verified' ? 'Verified'
    : status === 'used' ? 'Used' : status === 'confirmed' ? 'Confirmed'
      : status === 'completed' ? 'Completed' : status === 'failed' ? 'Failed'
        : status === 'uncertain' ? 'Check status'
          : status === 'awaiting_payment' ? 'Awaiting payment'
            : status === 'payment_submitted' ? 'Awaiting verification'
              : status === 'rejected' ? 'Declined'
                : status === 'cancelled' ? 'Cancelled'
                  : status === 'expired' ? 'Expired' : 'Pending approval';
  return <span className={`workflow-step workflow-step-${status}`} title={error ?? undefined}>
    <strong>{label}</strong><em>{visibleStatus}</em>
    {timestamp && <small>{new Date(timestamp).toLocaleString('en-IN')}</small>}
    {error && <small className="workflow-step-error">{error}</small>}
  </span>;
}

function DeliveryAction({ kind, booking, event, busy, onDelivery }: {
  kind: DeliveryKind;
  booking: AdminBookingRecord;
  event: AdminWorkflowDelivery | undefined;
  busy: boolean;
  onDelivery: (booking: AdminBookingRecord, kind: DeliveryKind, resend: boolean) => void;
}) {
  const title = kind === 'approval' ? 'approval email' : 'payment link';
  const sent = event?.status === 'sent';
  const failed = event?.status === 'failed';
  const stalePending = event?.status === 'pending' && Boolean(event.action_request_id)
    && Date.now() - Date.parse(event.created_at) >= 5 * 60 * 1000;
  const uncertain = event?.status === 'uncertain' || stalePending;
  const inFlight = busy || (event?.status === 'pending' && Boolean(event.action_request_id) && !stalePending);
  const buttonLabel = inFlight ? 'Sending…' : sent ? `Resend ${title}` : failed ? `Retry ${title}`
    : uncertain ? `Resend ${title}` : `Send ${title}`;
  return <span className="delivery-action">
    <button type="button" disabled={inFlight} onClick={() => onDelivery(booking, kind, sent || uncertain || failed)}>{buttonLabel}</button>
    {failed && event?.last_error && <small className="delivery-action-error">Failed: {event.last_error}</small>}
    {uncertain && <small className="delivery-action-error">Delivery result is uncertain. Check before resending.</small>}
    {sent && event?.delivered_at && <small>Sent {new Date(event.delivered_at).toLocaleString('en-IN')}</small>}
  </span>;
}
function EmptyAdmin({ text }: { text: string }) { return <div className="empty-admin"><Sparkles size={20} /><span>{text}</span></div>; }

function AvailabilityAdmin({
  availability,
  loading,
  error: loadError,
  onRetry,
  onAddDate,
  onToggle,
  onUpdateCapacities,
}: {
  availability: AvailabilityDay[];
  loading: boolean;
  error: string;
  onRetry: () => void;
  onAddDate: (date: string) => Promise<void>;
  onToggle: (day: AvailabilityDay) => Promise<void>;
  onUpdateCapacities: (day: AvailabilityDay, capacities: AvailabilityCapacities) => Promise<void>;
}) {
  const [dialogOpen, setDialogOpen] = useState(false);
  const [selectedDate, setSelectedDate] = useState('');
  const [dateError, setDateError] = useState('');
  const [savingDate, setSavingDate] = useState(false);
  const [savingDayId, setSavingDayId] = useState('');
  const [feedback, setFeedback] = useState<{ type: 'success' | 'error'; message: string } | null>(null);
  const [capacityDrafts, setCapacityDrafts] = useState<Record<string, AvailabilityCapacityDraft>>({});

  useEffect(() => {
    setCapacityDrafts(Object.fromEntries(availability.map(day => [day.id, {
      written_capacity: String(day.written_capacity),
      voice_capacity: String(day.voice_capacity),
      detailed_voice_capacity: String(day.detailed_voice_capacity),
    }])));
  }, [availability]);

  const updateCapacityDraft = (dayId: string, key: keyof AvailabilityCapacityDraft, value: string) => {
    setCapacityDrafts(current => ({ ...current, [dayId]: { ...current[dayId], [key]: value } }));
  };

  const addDate = async (event: FormEvent) => {
    event.preventDefault();
    setDateError('');
    if (!selectedDate) { setDateError('Choose a date to add.'); return; }
    if (selectedDate < localDateValue()) { setDateError('Past dates cannot be added.'); return; }
    const dateValue = new Date(`${selectedDate}T00:00:00`);
    if (Number.isNaN(dateValue.getTime()) || ![0, 6].includes(dateValue.getDay())) {
      setDateError('Choose a Saturday or Sunday.');
      return;
    }
    if (availability.some(day => day.available_date === selectedDate)) {
      setDateError('This date is already in the availability calendar.');
      return;
    }

    setSavingDate(true);
    try {
      await onAddDate(selectedDate);
      setDialogOpen(false);
      setSelectedDate('');
      setFeedback({ type: 'success', message: `${dateValue.toLocaleDateString('en-IN', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' })} added to availability.` });
    } catch (error) {
      setDateError(availabilityWriteError(error, 'add'));
    } finally {
      setSavingDate(false);
    }
  };

  const toggleDate = async (day: AvailabilityDay) => {
    setSavingDayId(day.id);
    setFeedback(null);
    try {
      await onToggle(day);
      const date = new Date(`${day.available_date}T00:00:00`).toLocaleDateString('en-IN', { weekday: 'long', day: 'numeric', month: 'long' });
      setFeedback({ type: 'success', message: `${date} ${day.is_open ? 'closed' : 'opened'} for booking.` });
    } catch (error) {
      setFeedback({ type: 'error', message: availabilityWriteError(error, 'update') });
    } finally {
      setSavingDayId('');
    }
  };

  const saveCapacities = async (day: AvailabilityDay) => {
    const draft = capacityDrafts[day.id];
    const rawCapacities = [draft?.written_capacity, draft?.voice_capacity, draft?.detailed_voice_capacity];
    const capacities = {
      written_capacity: Number(draft?.written_capacity),
      voice_capacity: Number(draft?.voice_capacity),
      detailed_voice_capacity: Number(draft?.detailed_voice_capacity),
    };
    if (rawCapacities.some(value => !value?.trim()) || Object.values(capacities).some(value => !Number.isInteger(value) || value < 0)) {
      setFeedback({ type: 'error', message: 'Capacities must be whole numbers greater than or equal to zero.' });
      return;
    }

    setSavingDayId(day.id);
    setFeedback(null);
    try {
      await onUpdateCapacities(day, capacities);
      setFeedback({ type: 'success', message: 'Reading capacities saved.' });
    } catch (error) {
      setFeedback({ type: 'error', message: availabilityWriteError(error, 'update') });
    } finally {
      setSavingDayId('');
    }
  };

  return <div className="admin-content">
    <div className="admin-intro-row">
      <div><p className="eyebrow">Admin calendar</p><h2>Open the dates you can hold.</h2><p>Choose Saturdays or Sundays individually. Capacities keep each format intentional.</p></div>
      <Button variant="secondary" icon={<PlusIcon />} disabled={loading || Boolean(loadError)} onClick={() => { setDateError(''); setSelectedDate(''); setDialogOpen(true); }}>Add a date</Button>
    </div>
    {feedback && <p className={feedback.type === 'success' ? 'availability-feedback availability-feedback-success' : 'availability-feedback'} role={feedback.type === 'success' ? 'status' : 'alert'}>{feedback.message}</p>}
    {loadError && <div className="availability-load-error" role="alert"><p>{loadError}</p><button type="button" onClick={onRetry}>Retry loading dates</button></div>}
    {loading && <div className="availability-loading"><LoaderCircle className="spin" size={18} /> {availability.length ? 'Refreshing dates…' : 'Loading availability dates…'}</div>}
    {!loading && !loadError && availability.length === 0 && <EmptyAdmin text="No availability dates have been added yet." />}
    {!loadError && availability.length > 0 && <div className="availability-admin-grid">{availability.map(day => {
      const date = new Date(`${day.available_date}T00:00:00`);
      const draft = capacityDrafts[day.id] ?? {
        written_capacity: String(day.written_capacity),
        voice_capacity: String(day.voice_capacity),
        detailed_voice_capacity: String(day.detailed_voice_capacity),
      };
      const saving = savingDayId === day.id;
      const operationInProgress = Boolean(savingDayId);
      const capacitiesChanged = draft.written_capacity !== String(day.written_capacity)
        || draft.voice_capacity !== String(day.voice_capacity)
        || draft.detailed_voice_capacity !== String(day.detailed_voice_capacity);
      return <article className={day.is_open ? 'availability-admin-card availability-admin-card-open' : 'availability-admin-card'} key={day.id}>
        <div className="availability-card-head">
          <div><span>{date.toLocaleDateString('en-IN', { weekday: 'long' })}</span><strong>{date.toLocaleDateString('en-IN', { day: 'numeric', month: 'long', year: 'numeric' })}</strong></div>
          <button type="button" aria-label={`${day.is_open ? 'Close' : 'Open'} ${day.available_date}`} aria-pressed={day.is_open} disabled={operationInProgress} onClick={() => void toggleDate(day)} className={day.is_open ? 'toggle toggle-on' : 'toggle'}><span /></button>
        </div>
        <div className="capacity-list">
          <label>Written<input aria-label={`Written capacity for ${day.available_date}`} type="number" min="0" step="1" disabled={operationInProgress} value={draft.written_capacity} onChange={event => updateCapacityDraft(day.id, 'written_capacity', event.target.value)} /></label>
          <label>Voice note<input aria-label={`Voice note capacity for ${day.available_date}`} type="number" min="0" step="1" disabled={operationInProgress} value={draft.voice_capacity} onChange={event => updateCapacityDraft(day.id, 'voice_capacity', event.target.value)} /></label>
          <label>Detailed voice<input aria-label={`Detailed voice capacity for ${day.available_date}`} type="number" min="0" step="1" disabled={operationInProgress} value={draft.detailed_voice_capacity} onChange={event => updateCapacityDraft(day.id, 'detailed_voice_capacity', event.target.value)} /></label>
          <span>Live call <b>Managed by appointment slots</b></span>
        </div>
        <div className="availability-card-actions">
          <button type="button" disabled={operationInProgress || !capacitiesChanged} onClick={() => void saveCapacities(day)}>{saving ? 'Saving…' : 'Save capacities'}</button>
        </div>
        <p className={day.is_open ? 'availability-status is-open' : 'availability-status'}>{day.is_open ? 'Open for booking requests' : 'Closed to customers'}</p>
      </article>;
    })}</div>}
    {dialogOpen && <div className="modal-backdrop" onClick={() => !savingDate && setDialogOpen(false)}>
      <section className="availability-dialog" role="dialog" aria-modal="true" aria-labelledby="availability-dialog-title" onClick={event => event.stopPropagation()}>
        <button type="button" className="modal-close" aria-label="Close date picker" disabled={savingDate} onClick={() => setDialogOpen(false)}><X size={19} /></button>
        <p className="eyebrow">Add availability</p>
        <h2 id="availability-dialog-title">Choose one weekend date.</h2>
        <p>Only the date you select will be added. New dates use the existing default capacities.</p>
        <form className="availability-date-form" onSubmit={addDate} noValidate>
          <label htmlFor="availability-date">Date</label>
          <input id="availability-date" type="date" min={localDateValue()} value={selectedDate} onChange={event => { setSelectedDate(event.target.value); setDateError(''); }} required />
          <span className="availability-date-hint">Saturday or Sunday</span>
          {dateError && <p className="form-error" role="alert"><AlertCircle size={15} /> {dateError}</p>}
          <div className="availability-dialog-actions"><button type="button" disabled={savingDate} onClick={() => setDialogOpen(false)}>Cancel</button><Button type="submit" disabled={savingDate}>{savingDate ? 'Saving date…' : 'Save date'}</Button></div>
        </form>
      </section>
    </div>}
  </div>;
}

type SlotTimeDraft = { key: number; startsAt: string; endsAt: string };
type BulkGenerationSummary = {
  eligibleDates: number;
  alreadyPresentSlots: number;
  createdSlots: number;
  skippedDates: number;
  errors: { date: string; message: string }[];
};

function AppointmentSlotsAdmin({ availability, onChanged }: { availability: AvailabilityDay[]; onChanged: () => void }) {
  const [slots, setSlots] = useState<AppointmentSlot[]>([]);
  const [activeSlotIds, setActiveSlotIds] = useState<Set<string>>(new Set());
  const [referencedSlotIds, setReferencedSlotIds] = useState<Set<string>>(new Set());
  const [selectedDayId, setSelectedDayId] = useState('');
  const [drafts, setDrafts] = useState<SlotTimeDraft[]>([{ key: 0, startsAt: '', endsAt: '' }]);
  const [editingSlotId, setEditingSlotId] = useState('');
  const [editStart, setEditStart] = useState('');
  const [editEnd, setEditEnd] = useState('');
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [bulkGenerating, setBulkGenerating] = useState(false);
  const [bulkSummary, setBulkSummary] = useState<BulkGenerationSummary | null>(null);
  const [loadError, setLoadError] = useState('');
  const [feedback, setFeedback] = useState<{ type: 'success' | 'error'; message: string } | null>(null);
  const [nextDraftKey, setNextDraftKey] = useState(1);
  const selectedDay = availability.find(day => day.id === selectedDayId);

  const loadSlots = useCallback(async () => {
    setLoading(true);
    setLoadError('');
    try {
      const [slotResult, bookingResult, lineItemResult] = await Promise.all([
        supabase.from('appointment_slots').select('id, availability_day_id, starts_at, ends_at, is_open').order('starts_at'),
        supabase.from('bookings').select('slot_id, status').not('slot_id', 'is', null),
        supabase.from('booking_line_items').select('slot_id, bookings!inner(status)').not('slot_id', 'is', null),
      ]);
      if (slotResult.error) throw slotResult.error;
      if (bookingResult.error) throw bookingResult.error;
      if (lineItemResult.error) throw lineItemResult.error;
      setSlots((slotResult.data ?? []) as AppointmentSlot[]);
      const legacyReservations = (bookingResult.data ?? []).flatMap(booking =>
        booking.slot_id ? [{ slotId: booking.slot_id, status: booking.status }] : []);
      const lineItemReservations = (lineItemResult.data ?? []).flatMap(item => {
        const booking = Array.isArray(item.bookings) ? item.bookings[0] : item.bookings;
        return item.slot_id && booking
          ? [{ slotId: item.slot_id, status: booking.status }]
          : [];
      });
      const allReservations = [...legacyReservations, ...lineItemReservations];
      setReferencedSlotIds(new Set(allReservations.map(reservation => reservation.slotId)));
      setActiveSlotIds(new Set(allReservations
        .filter(reservation => activeBookingStatuses.includes(reservation.status))
        .map(reservation => reservation.slotId)));
    } catch (requestError) {
      setLoadError(getErrorMessage(requestError, 'Live-call slots could not be loaded.'));
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { void loadSlots(); }, [loadSlots]);
  useEffect(() => {
    if (!availability.some(day => day.id === selectedDayId && day.is_open)) {
      setSelectedDayId(availability.find(day => day.is_open)?.id ?? '');
    }
  }, [availability, selectedDayId]);

  const validateRange = (day: AvailabilityDay, startTime: string, endTime: string, excludeSlotId?: string) => {
    if (!/^\d{2}:\d{2}$/.test(startTime) || !/^\d{2}:\d{2}$/.test(endTime)) return 'Enter both a start and end time.';
    const [startHour, startMinute] = startTime.split(':').map(Number);
    const [endHour, endMinute] = endTime.split(':').map(Number);
    if (startHour > 23 || startMinute > 59 || endHour > 23 || endMinute > 59) return 'Enter valid 24-hour times.';
    const startsAt = Date.parse(slotTimestamp(day.available_date, startTime));
    const endsAt = Date.parse(slotTimestamp(day.available_date, endTime));
    if (startsAt <= Date.now()) return 'Slot start times must be in the future.';
    if (endsAt <= startsAt) return 'The end time must be later than the start time.';
    if (endsAt - startsAt !== 15 * 60 * 1000) return 'Live-call slots must be 15 minutes long.';
    const collision = slots.find(slot => {
      if (slot.availability_day_id !== day.id || slot.id === excludeSlotId) return false;
      const existingStart = Date.parse(slot.starts_at);
      const existingEnd = Date.parse(slot.ends_at);
      return existingStart < endsAt && existingEnd > startsAt;
    });
    if (collision) return Date.parse(collision.starts_at) === startsAt
      ? 'A slot with that start time already exists.'
      : 'This time overlaps another slot on the same date.';
    return '';
  };

  const addDraft = () => {
    setDrafts(current => [...current, { key: nextDraftKey, startsAt: '', endsAt: '' }]);
    setNextDraftKey(current => current + 1);
  };

  const createSlots = async (event: FormEvent) => {
    event.preventDefault();
    setFeedback(null);
    if (!selectedDay) {
      setFeedback({ type: 'error', message: 'Choose an open availability date first.' });
      return;
    }
    if (!selectedDay.is_open) {
      setFeedback({ type: 'error', message: 'Slots can only be added to an open availability date.' });
      return;
    }
    const newRanges: { startsAt: number; endsAt: number }[] = [];
    for (const draft of drafts) {
      const validationError = validateRange(selectedDay, draft.startsAt, draft.endsAt);
      if (validationError) {
        setFeedback({ type: 'error', message: validationError });
        return;
      }
      const startsAt = Date.parse(slotTimestamp(selectedDay.available_date, draft.startsAt));
      const endsAt = Date.parse(slotTimestamp(selectedDay.available_date, draft.endsAt));
      if (newRanges.some(range => range.startsAt === startsAt)) {
        setFeedback({ type: 'error', message: 'Two new slots cannot have the same start time.' });
        return;
      }
      if (newRanges.some(range => range.startsAt < endsAt && range.endsAt > startsAt)) {
        setFeedback({ type: 'error', message: 'The new slots overlap each other.' });
        return;
      }
      newRanges.push({ startsAt, endsAt });
    }

    setSaving(true);
    try {
      const { error } = await supabase.rpc('admin_create_appointment_slots', {
        p_availability_day_id: selectedDay.id,
        p_slots: drafts.map(draft => ({
          starts_at: slotTimestamp(selectedDay.available_date, draft.startsAt),
          ends_at: slotTimestamp(selectedDay.available_date, draft.endsAt),
        })),
      });
      if (error) throw error;
      setDrafts([{ key: nextDraftKey, startsAt: '', endsAt: '' }]);
      setNextDraftKey(current => current + 1);
      setFeedback({ type: 'success', message: `Created ${drafts.length} live-call slot${drafts.length === 1 ? '' : 's'}.` });
      await loadSlots();
      onChanged();
    } catch (requestError) {
      setFeedback({ type: 'error', message: getErrorMessage(requestError, 'The slots could not be created.') });
    } finally {
      setSaving(false);
    }
  };

  const saveSlot = async (slot: AppointmentSlot, day: AvailabilityDay, startsAt: string, endsAt: string, isOpen: boolean, preserveTimestamps = false) => {
    if (referencedSlotIds.has(slot.id)) {
      setFeedback({
        type: 'error',
        message: activeSlotIds.has(slot.id)
          ? 'This slot has an active booking and is locked.'
          : 'This slot is referenced by a historical booking and is locked to preserve its appointment details.',
      });
      return;
    }
    const startTime = preserveTimestamps ? timeInputValue(startsAt) : startsAt;
    const endTime = preserveTimestamps ? timeInputValue(endsAt) : endsAt;
    const validationError = preserveTimestamps && !isOpen ? '' : validateRange(day, startTime, endTime, slot.id);
    if (validationError) {
      setFeedback({ type: 'error', message: validationError });
      return;
    }
    setSaving(true);
    setFeedback(null);
    try {
      const { error } = await supabase.rpc('admin_update_appointment_slot', {
        p_slot_id: slot.id,
        p_starts_at: preserveTimestamps ? startsAt : slotTimestamp(day.available_date, startsAt),
        p_ends_at: preserveTimestamps ? endsAt : slotTimestamp(day.available_date, endsAt),
        p_is_open: isOpen,
      });
      if (error) throw error;
      setEditingSlotId('');
      setFeedback({ type: 'success', message: isOpen === slot.is_open ? 'Slot timing updated.' : `Slot ${isOpen ? 'reopened' : 'closed'}.` });
      await loadSlots();
      onChanged();
    } catch (requestError) {
      setFeedback({ type: 'error', message: getErrorMessage(requestError, 'The slot could not be updated.') });
    } finally {
      setSaving(false);
    }
  };

  const deleteSlot = async (slot: AppointmentSlot) => {
    if (referencedSlotIds.has(slot.id)) {
      setFeedback({
        type: 'error',
        message: activeSlotIds.has(slot.id)
          ? 'This slot has an active booking and cannot be deleted.'
          : 'This slot is referenced by a historical booking and cannot be deleted.',
      });
      return;
    }
    if (!window.confirm('Delete this unbooked live-call slot? This cannot be undone.')) return;
    setSaving(true);
    setFeedback(null);
    try {
      const { error } = await supabase.rpc('admin_delete_appointment_slot', { p_slot_id: slot.id });
      if (error) throw error;
      setFeedback({ type: 'success', message: 'Slot deleted.' });
      await loadSlots();
      onChanged();
    } catch (requestError) {
      setFeedback({ type: 'error', message: getErrorMessage(requestError, 'The slot could not be deleted.') });
    } finally {
      setSaving(false);
    }
  };

  const generateSlotsForAllOpenDates = async () => {
    const today = kolkataDateValue();
    const openFutureDays = availability.filter(day => day.is_open && day.available_date > today);
    const plan = openFutureDays.map(day => {
      const daySlots = slots.filter(slot => slot.availability_day_id === day.id);
      const existingSchedule = dailyLiveCallTimes.map(time => {
        const startsAtMs = Date.parse(slotTimestamp(day.available_date, time.startsAt));
        const endsAtMs = Date.parse(slotTimestamp(day.available_date, time.endsAt));
        const exists = daySlots.some(slot => Date.parse(slot.starts_at) === startsAtMs && Date.parse(slot.ends_at) === endsAtMs);
        const conflicts = !exists && daySlots.some(slot => {
          const existingStart = Date.parse(slot.starts_at);
          const existingEnd = Date.parse(slot.ends_at);
          return existingStart === startsAtMs || (existingStart < endsAtMs && existingEnd > startsAtMs);
        });
        return { ...time, startsAtMs, endsAtMs, exists, conflicts };
      });
      return {
        day,
        existingCount: existingSchedule.filter(item => item.exists).length,
        missing: existingSchedule.filter(item => !item.exists && !item.conflicts),
        conflicts: existingSchedule.filter(item => item.conflicts).length,
      };
    });
    const eligible = plan.filter(item => item.existingCount < dailyLiveCallTimes.length);
    const alreadyPresentSlots = plan.reduce((count, item) => count + item.existingCount, 0);
    const skippedDates = availability.length - eligible.length;
    const expectedNewSlots = eligible.reduce((count, item) => count + item.missing.length, 0);
    const conflictingDates = eligible.filter(item => item.conflicts > 0);
    const confirmation = [
      'Generate Slots for All Open Dates?',
      '',
      `The standard schedule contains 16 live-call slots for each of ${eligible.length} eligible open future date${eligible.length === 1 ? '' : 's'}. Only missing slots will be created.`,
      `${alreadyPresentSlots} scheduled slot${alreadyPresentSlots === 1 ? ' is' : 's are'} already present and will be preserved.`,
      `${expectedNewSlots} new slot${expectedNewSlots === 1 ? '' : 's'} will be submitted for creation.`,
      `${skippedDates} date${skippedDates === 1 ? '' : 's'} will be skipped (closed, past, or already complete).`,
      conflictingDates.length ? `${conflictingDates.length} date${conflictingDates.length === 1 ? ' has' : 's have'} existing slots that conflict with part of the schedule; those times will not be overwritten.` : '',
      '',
      'Continue?',
    ].filter(Boolean).join('\n');

    if (!window.confirm(confirmation)) return;
    setBulkGenerating(true);
    setBulkSummary(null);
    const summary: BulkGenerationSummary = {
      eligibleDates: eligible.length,
      alreadyPresentSlots,
      createdSlots: 0,
      skippedDates,
      errors: [],
    };

    try {
      for (const item of eligible) {
        if (item.conflicts > 0) {
          summary.errors.push({
            date: item.day.available_date,
            message: `${item.conflicts} scheduled time${item.conflicts === 1 ? ' conflicts' : 's conflict'} with an existing slot and was left unchanged.`,
          });
        }
        if (item.missing.length === 0) continue;

        try {
          const { data, error } = await supabase.rpc('admin_create_appointment_slots', {
            p_availability_day_id: item.day.id,
            p_slots: item.missing.map(slot => ({
              starts_at: slotTimestamp(item.day.available_date, slot.startsAt),
              ends_at: slotTimestamp(item.day.available_date, slot.endsAt),
            })),
          });
          if (error) throw error;
          const createdCount = data?.length ?? 0;
          if (createdCount !== item.missing.length) {
            throw new Error(`The database confirmed ${createdCount} of ${item.missing.length} requested slots.`);
          }
          summary.createdSlots += createdCount;
        } catch (requestError) {
          summary.errors.push({
            date: item.day.available_date,
            message: getErrorMessage(requestError, 'Slot creation failed. Retry safely after refreshing.'),
          });
        }
      }

      await loadSlots();
      if (summary.createdSlots > 0) onChanged();
      setBulkSummary(summary);
    } finally {
      setBulkGenerating(false);
    }
  };

  return <div className="admin-content">
    <div className="admin-intro-row">
      <div><p className="eyebrow">Live-call schedule</p><h2>Manage appointment slots.</h2><p>Create multiple times for an open date. Slots with pending, awaiting-payment or confirmed bookings are locked.</p></div>
    </div>
    {feedback && <p className={feedback.type === 'success' ? 'availability-feedback availability-feedback-success' : 'availability-feedback'} role={feedback.type === 'success' ? 'status' : 'alert'}>{feedback.message}</p>}
    {loadError && <div className="availability-load-error" role="alert"><p>{loadError}</p><button type="button" onClick={() => void loadSlots()}>Retry loading slots</button></div>}
    <div className="admin-panel slot-bulk-panel">
      <div>
        <p className="eyebrow">Standard daily schedule</p>
        <h3>Generate Slots for All Open Dates</h3>
        <p>Creates 16 fifteen-minute slots per eligible future open date: 8:00–10:00 AM and 8:00–10:00 PM IST. Existing slots are preserved.</p>
      </div>
      <button type="button" disabled={loading || saving || bulkGenerating || Boolean(loadError)} onClick={() => void generateSlotsForAllOpenDates()}>
        {bulkGenerating ? 'Generating slots…' : 'Generate Slots for All Open Dates'}
      </button>
    </div>
    {bulkSummary && <section className="slot-bulk-summary" aria-label="Bulk slot generation summary" role="status">
      <strong>{bulkSummary.errors.length ? 'Generation finished with issues.' : 'Generation complete.'}</strong>
      <p>{bulkSummary.eligibleDates} eligible dates · {bulkSummary.alreadyPresentSlots} slots already present · {bulkSummary.createdSlots} new slots created · {bulkSummary.skippedDates} dates skipped</p>
      {bulkSummary.errors.length > 0 && <ul>{bulkSummary.errors.map((item, index) => <li key={`${item.date}-${index}`}><strong>{item.date}:</strong> {item.message}</li>)}</ul>}
    </section>}
    {availability.length === 0
      ? <EmptyAdmin text="Add an availability date before creating live-call slots." />
      : <form className="admin-panel slot-create-panel" onSubmit={createSlots}>
        <div className="slot-create-heading"><div><p className="eyebrow">Create slots</p><h3>Choose an open date and times.</h3></div><label>Availability date<select value={selectedDayId} onChange={event => setSelectedDayId(event.target.value)} required><option value="" disabled>Select an open date</option>{availability.map(day => <option key={day.id} value={day.id} disabled={!day.is_open}>{new Date(`${day.available_date}T00:00:00`).toLocaleDateString('en-IN', { weekday: 'short', day: 'numeric', month: 'long', year: 'numeric' })}{day.is_open ? '' : ' · Closed'}</option>)}</select></label></div>
        {!selectedDay && <p className="slot-empty">No open availability dates are available for slot creation.</p>}
        {drafts.map((draft, index) => <div className="slot-draft-row" key={draft.key}><span>Slot {index + 1}</span><label>Start time<input type="time" value={draft.startsAt} onChange={event => setDrafts(current => current.map(item => item.key === draft.key ? { ...item, startsAt: event.target.value } : item))} required /></label><label>End time<input type="time" value={draft.endsAt} onChange={event => setDrafts(current => current.map(item => item.key === draft.key ? { ...item, endsAt: event.target.value } : item))} required /></label><button type="button" aria-label={`Remove slot ${index + 1}`} disabled={drafts.length === 1 || saving} onClick={() => setDrafts(current => current.filter(item => item.key !== draft.key))}><X size={15} /></button></div>)}
        <div className="slot-form-actions"><button type="button" disabled={saving} onClick={addDraft}><PlusIcon /> Add another time</button><button type="submit" disabled={saving || loading || !selectedDay}>{saving ? 'Creating slots…' : 'Create slots'}</button></div>
      </form>}
    <div className="slot-groups-heading"><p className="eyebrow">Schedule</p><h3>Slots by availability date</h3></div>
    {loading && <div className="availability-loading"><LoaderCircle className="spin" size={18} /> Loading live-call slots…</div>}
    {!loading && !loadError && availability.map(day => {
      const daySlots = slots.filter(slot => slot.availability_day_id === day.id).sort((a, b) => a.starts_at.localeCompare(b.starts_at));
      const dateLabel = new Date(`${day.available_date}T00:00:00`).toLocaleDateString('en-IN', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric' });
      return <section className="slot-date-group" key={day.id}>
        <header><div><h4>{dateLabel}</h4><span className={day.is_open ? 'availability-status is-open' : 'availability-status'}>{day.is_open ? 'Open date' : 'Closed date'}</span></div></header>
        {daySlots.length === 0 ? <p className="slot-empty">No slots scheduled.</p> : daySlots.map(slot => {
          const booked = activeSlotIds.has(slot.id);
          const referenced = referencedSlotIds.has(slot.id);
          const historicalBooking = referenced && !booked;
          const durationMinutes = (Date.parse(slot.ends_at) - Date.parse(slot.starts_at)) / 60000;
          const incompatibleDuration = durationMinutes !== 15;
          const durationLabel = Number.isFinite(durationMinutes) ? `${durationMinutes} min` : 'invalid duration';
          const editing = editingSlotId === slot.id;
          const canReopen = day.is_open && Date.parse(slot.starts_at) > Date.now();
          return <article className="managed-slot-row" key={slot.id}>
            <div className="managed-slot-time">
              {editing
                ? <><label>Start<input type="time" value={editStart} onChange={event => setEditStart(event.target.value)} /></label><label>End<input type="time" value={editEnd} onChange={event => setEditEnd(event.target.value)} /></label></>
                : <strong>{formatSlotTime(slot.starts_at)} – {formatSlotTime(slot.ends_at)}</strong>}
              <span className={slot.is_open ? 'managed-slot-status managed-slot-open' : 'managed-slot-status'}>{slot.is_open ? 'Open' : 'Closed'}</span>
              {booked && <span className="managed-slot-status managed-slot-booked">Booked · locked</span>}
              {historicalBooking && <span className="managed-slot-status managed-slot-historical">Historical booking · locked</span>}
              {incompatibleDuration && <span className="managed-slot-status managed-slot-incompatible">Incompatible · {durationLabel}</span>}
            </div>
            {incompatibleDuration && <p className="managed-slot-incompatible-note">This slot does not meet the 15-minute availability rule and is excluded from customer availability. Its stored timing has not been changed; review it manually.</p>}
            {referenced
              ? <p className="managed-slot-lock">{booked ? 'Active booking' : 'Historical booking reference'} — timing and slot controls are unavailable to preserve the appointment record.</p>
              : <div className="managed-slot-actions">
                {editing
                  ? <><button type="button" disabled={saving} onClick={() => void saveSlot(slot, day, editStart, editEnd, slot.is_open)}><Check size={14} /> Save timing</button><button type="button" disabled={saving} onClick={() => setEditingSlotId('')}>Cancel</button></>
                  : <><button type="button" disabled={saving || !day.is_open} onClick={() => { setEditingSlotId(slot.id); setEditStart(timeInputValue(slot.starts_at)); setEditEnd(timeInputValue(slot.ends_at)); }}><Pencil size={14} /> Edit timing</button><button type="button" disabled={saving || (!slot.is_open && (!canReopen || incompatibleDuration))} onClick={() => void saveSlot(slot, day, slot.starts_at, slot.ends_at, !slot.is_open, true)}>{slot.is_open ? 'Close' : 'Reopen'}</button><button type="button" className="managed-slot-delete" disabled={saving} onClick={() => void deleteSlot(slot)}><Trash2 size={14} /> Delete</button></>}
              </div>}
          </article>;
        })}
      </section>;
    })}
  </div>;
}

function PlusIcon() { return <span>+</span>; }
function OffersAdmin() {
  const [couponCode, setCouponCode] = useState('');
  const [discountPercentage, setDiscountPercentage] = useState('10');
  const [isActive, setIsActive] = useState(false);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [feedback, setFeedback] = useState<{ type: 'success' | 'error'; text: string } | null>(null);

  useEffect(() => {
    let active = true;
    const loadOffer = async () => {
      try {
        const { data, error } = await supabase.functions.invoke('booking-workflow', {
          body: { action: 'admin_get_offer' },
        });
        if (error) throw error;
        if (!isRecord(data) || data.ok !== true || !isRecord(data.offer)
          || typeof data.offer.coupon_code !== 'string'
          || typeof data.offer.discount_percentage !== 'number'
          || typeof data.offer.is_active !== 'boolean') {
          throw new Error(isRecord(data) && typeof data.error === 'string' ? data.error : 'Offer settings could not be loaded.');
        }
        if (active) {
          setCouponCode(data.offer.coupon_code);
          setDiscountPercentage(String(data.offer.discount_percentage));
          setIsActive(data.offer.is_active);
        }
      } catch (loadError) {
        if (active) setFeedback({ type: 'error', text: getErrorMessage(loadError, 'Offer settings could not be loaded.') });
      } finally {
        if (active) setLoading(false);
      }
    };
    void loadOffer();
    return () => { active = false; };
  }, []);

  const save = async (event: FormEvent) => {
    event.preventDefault();
    setSaving(true);
    setFeedback(null);
    try {
      const { data, error } = await supabase.functions.invoke('booking-workflow', {
        body: {
          action: 'admin_save_offer',
          coupon_code: couponCode,
          discount_percentage: Number(discountPercentage),
          is_active: isActive,
        },
      });
      if (error) throw error;
      if (!isRecord(data) || data.ok !== true || !isRecord(data.offer)) {
        throw new Error(isRecord(data) && typeof data.error === 'string' ? data.error : 'The offer could not be saved.');
      }
      setCouponCode(String(data.offer.coupon_code));
      setDiscountPercentage(String(data.offer.discount_percentage));
      setIsActive(data.offer.is_active === true);
      setFeedback({ type: 'success', text: 'Offer saved. The public Offers section is now up to date.' });
    } catch (saveError) {
      setFeedback({ type: 'error', text: getErrorMessage(saveError, 'The offer could not be saved.') });
    } finally {
      setSaving(false);
    }
  };

  return <div className="admin-content">
    <div className="admin-intro-row"><div><p className="eyebrow">One simple campaign</p><h2>Manage Offer</h2><p>Set the coupon displayed on your website. It applies only to Detailed Voice Reading and Live Call Session.</p></div></div>
    <section className="admin-panel offer-admin-panel">
      {loading ? <div className="loading-state"><LoaderCircle className="spin" size={18} /> Loading offer settings…</div>
        : <form className="offer-admin-form" onSubmit={save}>
          <label>Coupon name / code<input value={couponCode} onChange={event => setCouponCode(event.target.value)} maxLength={40} placeholder="e.g. TAROHA20" required={isActive} /></label>
          <label>Discount percentage<input type="number" min={1} max={99} step={1} value={discountPercentage} onChange={event => setDiscountPercentage(event.target.value)} required /></label>
          <div className="offer-admin-toggle">
            <div><strong>Offer status</strong><span>{isActive ? 'Active — visible on your website' : 'Inactive — hidden from customers'}</span></div>
            <button type="button" className={isActive ? 'toggle toggle-on' : 'toggle'} role="switch" aria-checked={isActive} aria-label="Toggle offer active status" onClick={() => setIsActive(value => !value)}><span /></button>
          </div>
          <p className="payment-privacy-note">The initial campaign is limited to 20 successfully verified payments and one redemption per customer email. The limit is fixed.</p>
          {feedback && <p className={feedback.type === 'success' ? 'form-message' : 'form-error'} role={feedback.type === 'success' ? 'status' : 'alert'}>{feedback.text}</p>}
          <button type="submit" className="button button-dark" disabled={saving}>{saving ? 'Saving…' : 'Save Offer'}</button>
        </form>}
    </section>
  </div>;
}

function ReviewsAdmin({ reviews, services, refresh }: { reviews: Review[]; services: Service[]; refresh: () => void }) {
  const [deletingId, setDeletingId] = useState('');
  const [error, setError] = useState('');
  const removeReview = async (review: Review) => {
    if (!window.confirm(`Delete the customer experience from ${review.customer_name}? This cannot be undone.`)) return;
    setDeletingId(review.id);
    setError('');
    try {
      const { data, error: deleteError } = await supabase
        .from('reviews')
        .delete()
        .eq('id', review.id)
        .select('id')
        .maybeSingle();
      if (deleteError) throw deleteError;
      if (!data) throw new Error('No review was deleted. Confirm that your administrator session is active.');
      refresh();
    } catch (deleteError) {
      setError(getErrorMessage(deleteError, 'The review could not be deleted.'));
    } finally {
      setDeletingId('');
    }
  };
  return <div className="admin-content">
    <div className="admin-intro-row"><div><p className="eyebrow">Customer experiences</p><h2>Reviews, shared directly.</h2><p>New experiences appear on the website immediately. Delete any review you no longer want published.</p></div></div>
    {error && <p className="form-error workflow-notice" role="alert">{error}</p>}
    <div className="review-admin-list">{reviews.length ? reviews.map(review => <div className="review-admin-card" key={review.id}>
      <div className="review-admin-top"><div><Stars rating={review.rating} /><span>{new Date(review.created_at).toLocaleDateString('en-IN')}</span></div><span className={`status-pill status-${review.status}`}>{review.status === 'approved' ? 'Published' : 'Legacy hidden'}</span></div>
      <p>“{review.review_text}”</p>
      <div className="review-admin-meta"><span>{review.customer_name} · {review.name_display}</span><span>{review.services?.name ?? services.find(service => service.id === review.service_id)?.name ?? 'Format not shared'}</span></div>
      <div className="review-admin-actions"><button type="button" className="review-delete-button" disabled={deletingId === review.id} onClick={() => void removeReview(review)}><Trash2 size={14} />{deletingId === review.id ? 'Deleting…' : 'Delete review'}</button></div>
    </div>) : <EmptyAdmin text="Submitted customer experiences will appear here." />}</div>
  </div>;
}
function ContentAdmin({ content, refresh }: { content: SiteContent; refresh: () => void }) { const [heading, setHeading] = useState(content.home.hero_heading); const [intro, setIntro] = useState(content.home.hero_intro); const [saving, setSaving] = useState(false); const save = async () => { setSaving(true); await supabase.from('website_content').update({ value: { ...content.home, hero_heading: heading, hero_intro: intro } }).eq('key', 'home'); setSaving(false); refresh(); }; return <div className="admin-content"><div className="admin-intro-row"><div><p className="eyebrow">Website content</p><h2>Keep the public voice current.</h2><p>These edits publish to the home page without changing the structure of your site.</p></div><Button onClick={save} disabled={saving}>{saving ? 'Saving…' : 'Save changes'}</Button></div><div className="admin-panel content-editor"><label>Hero heading<input value={heading} onChange={event => setHeading(event.target.value)} /></label><label>Hero introduction<textarea rows={5} value={intro} onChange={event => setIntro(event.target.value)} /></label><div className="content-preview"><p className="eyebrow">Preview</p><h2>{heading}</h2><p>{intro}</p></div></div><div className="content-settings-grid"><div><Settings2 size={18} /><strong>More content controls</strong><p>Founder profile, about page, policies and footer content are stored in the same editable content library.</p></div><div><ShieldCheck size={18} /><strong>Protected publishing</strong><p>Only signed-in administrator accounts can change public content.</p></div></div></div>; }

export default function App() {
  const [page, setPage] = useState<Page>((window.location.hash.replace('#', '') as Page) || 'home');
  const [paymentToken, setPaymentToken] = useState(() => new URLSearchParams(window.location.search).get('payment') ?? '');
  const [services, setServices] = useState<Service[]>([]);
  const [topics, setTopics] = useState<Topic[]>([]);
  const [addons, setAddons] = useState<Addon[]>([]);
  const [reviews, setReviews] = useState<Review[]>([]);
  const [availability, setAvailability] = useState<AvailabilityDay[]>([]);
  const [content, setContent] = useState<SiteContent>(fallbackContent);
  const [contentUsesFallback, setContentUsesFallback] = useState(true);
  const [catalogLoading, setCatalogLoading] = useState(true);
  const [siteDataLoading, setSiteDataLoading] = useState(true);
  const [initialDataLoaded, setInitialDataLoaded] = useState(false);
  const [catalogErrors, setCatalogErrors] = useState<string[]>([]);
  const [siteDataErrors, setSiteDataErrors] = useState<string[]>([]);
  const [session, setSession] = useState<Session | null>(null);
  const [sessionStatus, setSessionStatus] = useState<'loading' | 'ready' | 'error'>('loading');
  const [sessionError, setSessionError] = useState('');
  const sessionCheckId = useRef(0);
  const [dataVersion, setDataVersion] = useState(0);
  const [catalogVersion, setCatalogVersion] = useState(0);
  const navigate = (next: Page) => {
    if (new URLSearchParams(window.location.search).has('payment')) {
      window.history.replaceState(null, '', `${window.location.pathname}${window.location.hash}`);
      setPaymentToken('');
    }
    window.location.hash = next;
    setPage(next);
    window.scrollTo({ top: 0, behavior: 'smooth' });
  };
  const refresh = useCallback(() => setDataVersion(current => current + 1), []);
  const retryPublicData = useCallback(() => {
    setCatalogVersion(current => current + 1);
    setDataVersion(current => current + 1);
  }, []);
  const acceptSession = useCallback((authSession: Session | null) => {
    ++sessionCheckId.current;
    setSession(authSession);
    setSessionError('');
    setSessionStatus('ready');
  }, []);
  const checkSession = useCallback(async () => {
    const checkId = ++sessionCheckId.current;
    setSessionStatus('loading');
    setSessionError('');
    try {
      const { data, error } = await supabase.auth.getSession();
      if (error) throw error;
      if (checkId !== sessionCheckId.current) return;
      setSession(data.session);
      setSessionStatus('ready');
    } catch (error) {
      if (checkId !== sessionCheckId.current) return;
      setSession(null);
      setSessionError(getErrorMessage(error, 'We could not check your Supabase session. Please try again.'));
      setSessionStatus('error');
    }
  }, []);
  useEffect(() => {
    const handleHash = () => {
      setPage((window.location.hash.replace('#', '') as Page) || 'home');
      setPaymentToken(new URLSearchParams(window.location.search).get('payment') ?? '');
    };
    window.addEventListener('hashchange', handleHash);
    window.addEventListener('popstate', handleHash);
    return () => {
      window.removeEventListener('hashchange', handleHash);
      window.removeEventListener('popstate', handleHash);
    };
  }, []);
  useEffect(() => {
    const { data: { subscription } } = supabase.auth.onAuthStateChange((_event, authSession) => {
      acceptSession(authSession);
    });
    void checkSession();
    return () => {
      subscription.unsubscribe();
    };
  }, [acceptSession, checkSession]);
  useEffect(() => {
    let active = true;
    const load = async () => {
      setCatalogLoading(true);
      setCatalogErrors([]);
      try {
        const [servicesResult, topicsResult, addonsResult] = await Promise.all([
        supabase.from('services').select('*').eq('enabled', true).order('sort_order'),
        supabase.from('guidance_topics').select('*').eq('enabled', true).order('sort_order'),
        supabase.from('addons').select('*').eq('enabled', true).order('sort_order'),
      ]);
        if (!active) return;
        const errors = [
          servicesResult.error && `Services: ${servicesResult.error.message}`,
          topicsResult.error && `Guidance topics: ${topicsResult.error.message}`,
          addonsResult.error && `Add-ons: ${addonsResult.error.message}`,
        ].filter((error): error is string => Boolean(error));
        setCatalogErrors(errors);
        setServices(servicesResult.error ? [] : (servicesResult.data ?? []) as Service[]);
        setTopics(topicsResult.error ? [] : (topicsResult.data ?? []) as Topic[]);
        setAddons(addonsResult.error ? [] : (addonsResult.data ?? []) as Addon[]);
      } catch (error) {
        if (!active) return;
        setServices([]);
        setTopics([]);
        setAddons([]);
        setCatalogErrors([`Reading catalog: ${getErrorMessage(error, 'Unexpected Supabase request failure.')}`]);
      } finally {
        if (active) setCatalogLoading(false);
      }
    };
    void load();
    return () => { active = false; };
  }, [catalogVersion]);
  useEffect(() => {
    let active = true;
    const load = async () => {
      setSiteDataLoading(true);
      setSiteDataErrors([]);
      try {
        const [reviewsResult, availabilityResult, contentResult] = await Promise.all([
          supabase.from('reviews').select('*, services(name)').order('created_at', { ascending: false }),
          supabase.from('availability_days').select('*').order('available_date'),
          supabase.from('website_content').select('key, value').eq('published', true),
        ]);
        if (!active) return;
        const errors = [
          reviewsResult.error && `Reviews: ${reviewsResult.error.message}`,
          availabilityResult.error && `Availability: ${availabilityResult.error.message}`,
          contentResult.error && `Website content: ${contentResult.error.message}`,
        ].filter((error): error is string => Boolean(error));
        setSiteDataErrors(errors);
        setReviews(reviewsResult.error ? [] : (reviewsResult.data ?? []) as Review[]);
        setAvailability(availabilityResult.error ? [] : (availabilityResult.data ?? []) as AvailabilityDay[]);
        const publishedContent = mergePublishedContent(contentResult.error ? [] : (contentResult.data ?? []) as WebsiteContentRow[]);
        setContent(publishedContent.content);
        setContentUsesFallback(publishedContent.usedFallback);
      } catch (error) {
        if (!active) return;
        setReviews([]);
        setAvailability([]);
        const fallback = mergePublishedContent([]);
        setContent(fallback.content);
        setContentUsesFallback(true);
        setSiteDataErrors([`Website data: ${getErrorMessage(error, 'Unexpected Supabase request failure.')}`]);
      } finally {
        if (active) setSiteDataLoading(false);
      }
    };
    void load();
    return () => { active = false; };
  }, [dataVersion, session]);
  useEffect(() => {
    if (!catalogLoading && !siteDataLoading) setInitialDataLoaded(true);
  }, [catalogLoading, siteDataLoading]);
  const availabilityLoadError = siteDataErrors.find(error => error.startsWith('Availability:') || error.startsWith('Website data:')) ?? '';
  const pageContent = useMemo(() => {
    if (page === 'home') return <HomePage content={content} services={services} reviews={reviews} navigate={navigate} />;
    if (page === 'about') return <AboutPage content={content} navigate={navigate} />;
    if (page === 'menu') return <MenuPage services={services} topics={topics} addons={addons} navigate={navigate} />;
    if (page === 'founder') return <FounderPage content={content} navigate={navigate} />;
    if (page === 'reviews') return <ReviewsPage reviews={reviews} services={services} onReviewSubmitted={refresh} />;
    if (page === 'booking') return <BookingPage services={services} topics={topics} addons={addons} availability={availability} policies={content.policies.items} onSubmitted={refresh} />;
    if (page === 'contact') return <ContactPage navigate={navigate} />;
    return <AdminPage session={session} sessionStatus={sessionStatus} sessionError={sessionError} retrySessionCheck={checkSession} onAuthenticated={acceptSession} content={content} services={services} availability={availability} availabilityLoading={siteDataLoading} availabilityError={availabilityLoadError} reviews={reviews} refresh={refresh} />;
  }, [page, content, reviews, services, topics, addons, availability, session, sessionStatus, sessionError, checkSession, acceptSession, refresh, siteDataLoading, availabilityLoadError]);
  if (paymentToken) return <BookingPaymentPage token={paymentToken} onReturnHome={() => {
    window.history.replaceState(null, '', `${window.location.pathname}#home`);
    setPaymentToken('');
    setPage('home');
  }} />;
  if (page === 'admin') return <><AdminPage session={session} sessionStatus={sessionStatus} sessionError={sessionError} retrySessionCheck={checkSession} onAuthenticated={acceptSession} content={content} services={services} availability={availability} availabilityLoading={siteDataLoading} availabilityError={availabilityLoadError} reviews={reviews} refresh={refresh} /></>;
  if (!initialDataLoaded) return <div className="app"><Header page={page} navigate={navigate} /><main className="public-data-loading"><LoaderCircle className="spin" size={23} /><span>Loading Taroha website data…</span></main></div>;
  return <div className="app"><Header page={page} navigate={navigate} /><PublicDataNotice errors={[...catalogErrors, ...siteDataErrors]} usedFallback={contentUsesFallback} loading={catalogLoading || siteDataLoading} onRetry={retryPublicData} />{pageContent}<Footer navigate={navigate} content={content} /></div>;
}
