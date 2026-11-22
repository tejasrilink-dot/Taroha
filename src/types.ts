export type Service = {
  id: string;
  slug: string;
  name: string;
  description: string;
  price: number;
  duration_minutes: number | null;
  enabled: boolean;
  sort_order?: number;
};

export type Topic = {
  id: string;
  slug: string;
  name: string;
  description: string;
  enabled: boolean;
  sort_order?: number;
};

export type Addon = {
  id: string;
  slug: string;
  name: string;
  description: string;
  price: number;
  enabled: boolean;
  sort_order?: number;
};

export type Review = {
  id: string;
  customer_name: string;
  rating: number;
  review_text: string;
  service_id: string | null;
  services?: { name: string } | null;
  consent_to_publish: boolean;
  name_display: 'first' | 'full' | 'anonymous';
  status: 'pending' | 'approved' | 'rejected';
  featured: boolean;
  created_at: string;
};

export type AvailabilityDay = {
  id: string;
  available_date: string;
  is_open: boolean;
  written_capacity: number;
  voice_capacity: number;
  detailed_voice_capacity: number;
};

export type AppointmentSlot = {
  id: string;
  availability_day_id: string;
  starts_at: string;
  ends_at: string;
  is_open: boolean;
};

export type AvailableAppointmentSlot = Pick<AppointmentSlot, 'id' | 'starts_at' | 'ends_at'>;

export type BookingLineItem = {
  id: string;
  booking_id: string;
  topic_id: string;
  service_id: string;
  reading_order: number;
  price_at_booking: number;
  question: string;
  additional_context: string | null;
  slot_id: string | null;
  guidance_topics?: Pick<Topic, 'name'> | null;
  services?: Pick<Service, 'name' | 'slug' | 'duration_minutes'> | null;
  appointment_slots?: Pick<AppointmentSlot, 'starts_at' | 'ends_at'> | null;
};

export type BookingRecord = {
  id: string;
  reference_id: string;
  customer_name: string;
  customer_email: string;
  customer_phone: string;
  topic_ids: string[];
  service_id: string;
  services?: { name: string; slug: string } | null;
  addon_ids: string[];
  question: string;
  additional_context: string | null;
  selected_date: string;
  slot_id: string | null;
  appointment_slots?: Pick<AppointmentSlot, 'starts_at' | 'ends_at'> | null;
  booking_line_items?: BookingLineItem[];
  reservation_expires_at?: string | null;
  total_amount: number;
  status: 'pending' | 'pending_approval' | 'awaiting_payment' | 'payment_submitted' | 'confirmed' | 'completed' | 'cancelled' | 'rejected' | 'expired';
  payment_status: 'unpaid' | 'submitted' | 'paid' | 'rejected' | 'expired';
  policy_acknowledged: boolean;
  created_at: string;
  completed_at: string | null;
  cancelled_at: string | null;
};

export type SiteContent = {
  home: {
    hero_eyebrow: string;
    hero_heading: string;
    hero_intro: string;
    about_heading: string;
    about_body: string;
    founder_preview: string;
  };
  about: { heading: string; body: string; principles: string[] };
  founder: {
    name: string;
    intro: string;
    story: string;
    journey: string;
    philosophy: string;
    expect: string;
    message: string;
    portrait: string;
  };
  policies: { items: string[] };
  footer: { intro: string; copyright: string };
};
