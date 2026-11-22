/*
# Create TAROHA booking platform foundation

1. New Tables
- `profiles` stores authenticated account roles and names; role values are customer or admin.
- `services` stores the four reading formats, pricing, descriptions, and enabled state.
- `guidance_topics` stores the fourteen selectable reading topics.
- `addons` stores optional booking add-ons and pricing.
- `business_settings` stores public and admin-editable business configuration as JSON.
- `website_content` stores published/editable page content as JSON.
- `availability_days` stores admin-opened weekend dates and per-format capacities.
- `appointment_slots` stores live-call appointment slots.
- `bookings` stores customer requests, selected services, topics, add-ons, dates, totals, and lifecycle status.
- `payments` stores manual payment submissions and verification history.
- `rescheduling_requests` stores customer change requests awaiting admin approval.
- `reviews` stores moderated customer testimonials and consent choices.
- `audit_events` stores admin activity records.

2. Security
- Row-level security is enabled on every table.
- Public visitors may read enabled services, topics, add-ons, published site content, open availability, approved reviews, and business display settings.
- Public booking creation goes through a SECURITY DEFINER function that recalculates pricing and validates availability server-side.
- Only authenticated accounts with an admin profile may view or change customer, payment, availability, content, review, and audit records.
- Customer-authored review submissions are insert-only and remain pending until approved.
- Admin-only functions are not executable by anon users.

3. Important notes
- Booking status changes preserve the original record; history is never deleted by normal workflows.
- Live-call slots are protected by row locking and a unique partial index for active bookings.
- Seed content uses stable slugs so this migration can be safely replayed on a new database.
*/

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS profiles (
  id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text,
  role text NOT NULL DEFAULT 'customer' CHECK (role IN ('customer', 'admin')),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS services (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text UNIQUE NOT NULL,
  name text NOT NULL,
  description text NOT NULL,
  price numeric(10,2) NOT NULL CHECK (price >= 0),
  duration_minutes integer,
  enabled boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS guidance_topics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text UNIQUE NOT NULL,
  name text NOT NULL,
  description text NOT NULL DEFAULT '',
  enabled boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS addons (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug text UNIQUE NOT NULL,
  name text NOT NULL,
  description text NOT NULL,
  price numeric(10,2) NOT NULL CHECK (price >= 0),
  enabled boolean NOT NULL DEFAULT true,
  sort_order integer NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS business_settings (
  key text PRIMARY KEY,
  value jsonb NOT NULL DEFAULT '{}'::jsonb,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS website_content (
  key text PRIMARY KEY,
  value jsonb NOT NULL DEFAULT '{}'::jsonb,
  published boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS availability_days (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  available_date date UNIQUE NOT NULL,
  is_open boolean NOT NULL DEFAULT true,
  written_capacity integer NOT NULL DEFAULT 5 CHECK (written_capacity >= 0),
  voice_capacity integer NOT NULL DEFAULT 4 CHECK (voice_capacity >= 0),
  detailed_voice_capacity integer NOT NULL DEFAULT 2 CHECK (detailed_voice_capacity >= 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS appointment_slots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  availability_day_id uuid NOT NULL REFERENCES availability_days(id) ON DELETE CASCADE,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  is_open boolean NOT NULL DEFAULT true,
  UNIQUE (availability_day_id, starts_at)
);

CREATE TABLE IF NOT EXISTS bookings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reference_id text UNIQUE NOT NULL,
  customer_name text NOT NULL,
  customer_email text NOT NULL,
  customer_phone text NOT NULL,
  topic_ids uuid[] NOT NULL DEFAULT '{}',
  service_id uuid NOT NULL REFERENCES services(id),
  addon_ids uuid[] NOT NULL DEFAULT '{}',
  question text NOT NULL,
  additional_context text,
  selected_date date NOT NULL,
  slot_id uuid REFERENCES appointment_slots(id),
  total_amount numeric(10,2) NOT NULL CHECK (total_amount >= 0),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'awaiting_payment', 'confirmed', 'completed', 'cancelled')),
  payment_status text NOT NULL DEFAULT 'unpaid' CHECK (payment_status IN ('unpaid', 'submitted', 'paid', 'rejected')),
  policy_acknowledged boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  cancelled_at timestamptz
);

CREATE TABLE IF NOT EXISTS payments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_id uuid NOT NULL REFERENCES bookings(id) ON DELETE CASCADE,
  utr_reference text NOT NULL,
  screenshot_path text,
  amount numeric(10,2) NOT NULL CHECK (amount >= 0),
  status text NOT NULL DEFAULT 'submitted' CHECK (status IN ('submitted', 'verified', 'rejected', 'needs_info')),
  submitted_at timestamptz NOT NULL DEFAULT now(),
  verified_at timestamptz,
  admin_note text
);

CREATE TABLE IF NOT EXISTS rescheduling_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_id uuid NOT NULL REFERENCES bookings(id) ON DELETE CASCADE,
  requested_date date NOT NULL,
  requested_slot_id uuid REFERENCES appointment_slots(id),
  reason text,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'declined')),
  created_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz
);

CREATE TABLE IF NOT EXISTS reviews (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  customer_name text NOT NULL,
  rating integer NOT NULL CHECK (rating BETWEEN 1 AND 5),
  review_text text NOT NULL,
  service_id uuid REFERENCES services(id),
  consent_to_publish boolean NOT NULL DEFAULT false,
  name_display text NOT NULL DEFAULT 'anonymous' CHECK (name_display IN ('first', 'full', 'anonymous')),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected')),
  featured boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS audit_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  actor_id uuid REFERENCES auth.users(id),
  action text NOT NULL,
  entity_type text NOT NULL,
  entity_id uuid,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS bookings_selected_date_idx ON bookings(selected_date);
CREATE INDEX IF NOT EXISTS bookings_status_idx ON bookings(status);
CREATE INDEX IF NOT EXISTS payments_booking_id_idx ON payments(booking_id);
CREATE INDEX IF NOT EXISTS reviews_status_featured_idx ON reviews(status, featured);
CREATE UNIQUE INDEX IF NOT EXISTS active_live_slot_booking_idx ON bookings(slot_id) WHERE slot_id IS NOT NULL AND status IN ('pending', 'awaiting_payment', 'confirmed');

CREATE OR REPLACE FUNCTION public.handle_new_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name)
  VALUES (new.id, new.raw_user_meta_data ->> 'full_name')
  ON CONFLICT (id) DO NOTHING;
  RETURN new;
END;
$$;

DROP TRIGGER IF EXISTS on_auth_user_created_profile ON auth.users;
CREATE TRIGGER on_auth_user_created_profile
AFTER INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.handle_new_profile();

CREATE OR REPLACE FUNCTION public.submit_booking(
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_topic_ids uuid[],
  p_service_id uuid,
  p_addon_ids uuid[],
  p_question text,
  p_additional_context text,
  p_selected_date date,
  p_slot_id uuid,
  p_policy_acknowledged boolean
)
RETURNS TABLE (booking_id uuid, reference_id text, total_amount numeric)
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_service services%ROWTYPE;
  v_day availability_days%ROWTYPE;
  v_slot appointment_slots%ROWTYPE;
  v_total numeric(10,2);
  v_addon_total numeric(10,2);
  v_active_count integer;
  v_reference text;
  v_booking_id uuid;
BEGIN
  IF length(trim(coalesce(p_customer_name, ''))) < 2 OR length(trim(coalesce(p_customer_email, ''))) < 5 OR length(trim(coalesce(p_customer_phone, ''))) < 7 THEN
    RAISE EXCEPTION 'Please provide complete customer details';
  END IF;
  IF length(trim(coalesce(p_question, ''))) < 5 THEN
    RAISE EXCEPTION 'Please provide a little more detail about your question';
  END IF;
  IF p_policy_acknowledged IS NOT TRUE THEN
    RAISE EXCEPTION 'Booking policies must be acknowledged';
  END IF;
  IF EXTRACT(ISODOW FROM p_selected_date) NOT IN (6, 7) OR p_selected_date < CURRENT_DATE THEN
    RAISE EXCEPTION 'Please choose an available Saturday or Sunday';
  END IF;

  SELECT * INTO v_service FROM services WHERE id = p_service_id AND enabled = true;
  IF NOT FOUND THEN RAISE EXCEPTION 'Selected reading format is unavailable'; END IF;

  SELECT * INTO v_day FROM availability_days WHERE available_date = p_selected_date AND is_open = true FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That date is not currently open for bookings'; END IF;

  SELECT COALESCE(SUM(price), 0) INTO v_addon_total FROM addons WHERE enabled = true AND id = ANY(COALESCE(p_addon_ids, '{}'));
  IF COALESCE(array_length(p_addon_ids, 1), 0) <> (SELECT COUNT(*) FROM addons WHERE enabled = true AND id = ANY(COALESCE(p_addon_ids, '{}'))) THEN
    RAISE EXCEPTION 'One or more selected add-ons are unavailable';
  END IF;
  v_total := v_service.price + v_addon_total;

  IF v_service.slug = 'live-call' THEN
    IF p_slot_id IS NULL THEN RAISE EXCEPTION 'Please choose a live-call time'; END IF;
    SELECT * INTO v_slot FROM appointment_slots WHERE id = p_slot_id AND availability_day_id = v_day.id AND is_open = true FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That live-call slot is no longer available'; END IF;
    IF EXISTS (SELECT 1 FROM bookings WHERE slot_id = p_slot_id AND status IN ('pending', 'awaiting_payment', 'confirmed')) THEN
      RAISE EXCEPTION 'That live-call slot is no longer available';
    END IF;
  ELSE
    SELECT COUNT(*) INTO v_active_count FROM bookings b WHERE b.selected_date = p_selected_date AND b.service_id = p_service_id AND b.status IN ('pending', 'awaiting_payment', 'confirmed');
    IF v_service.slug = 'text-reading' AND v_active_count >= v_day.written_capacity THEN RAISE EXCEPTION 'Written reading capacity is full for that date'; END IF;
    IF v_service.slug = 'voice-note' AND v_active_count >= v_day.voice_capacity THEN RAISE EXCEPTION 'Voice-note capacity is full for that date'; END IF;
    IF v_service.slug = 'detailed-voice' AND v_active_count >= v_day.detailed_voice_capacity THEN RAISE EXCEPTION 'Detailed voice capacity is full for that date'; END IF;
    IF p_slot_id IS NOT NULL THEN RAISE EXCEPTION 'This reading format does not use a call slot'; END IF;
  END IF;

  v_reference := 'TRH-' || upper(substr(encode(gen_random_bytes(4), 'hex'), 1, 6));
  INSERT INTO bookings (reference_id, customer_name, customer_email, customer_phone, topic_ids, service_id, addon_ids, question, additional_context, selected_date, slot_id, total_amount, policy_acknowledged)
  VALUES (v_reference, trim(p_customer_name), lower(trim(p_customer_email)), trim(p_customer_phone), COALESCE(p_topic_ids, '{}'), p_service_id, COALESCE(p_addon_ids, '{}'), trim(p_question), NULLIF(trim(p_additional_context), ''), p_selected_date, p_slot_id, v_total, true)
  RETURNING id INTO v_booking_id;

  RETURN QUERY SELECT v_booking_id, v_reference, v_total;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_booking(text, text, text, uuid[], uuid, uuid[], text, text, date, uuid, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_booking(text, text, text, uuid[], uuid, uuid[], text, text, date, uuid, boolean) TO anon, authenticated;

ALTER TABLE profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE services ENABLE ROW LEVEL SECURITY;
ALTER TABLE guidance_topics ENABLE ROW LEVEL SECURITY;
ALTER TABLE addons ENABLE ROW LEVEL SECURITY;
ALTER TABLE business_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE website_content ENABLE ROW LEVEL SECURITY;
ALTER TABLE availability_days ENABLE ROW LEVEL SECURITY;
ALTER TABLE appointment_slots ENABLE ROW LEVEL SECURITY;
ALTER TABLE bookings ENABLE ROW LEVEL SECURITY;
ALTER TABLE payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE rescheduling_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE reviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE audit_events ENABLE ROW LEVEL SECURITY;

GRANT SELECT ON services, guidance_topics, addons, business_settings, website_content, availability_days, appointment_slots, reviews TO anon, authenticated;
GRANT SELECT ON profiles, bookings, payments, rescheduling_requests, audit_events TO authenticated;
GRANT UPDATE (full_name) ON profiles TO authenticated;
GRANT INSERT (customer_name, rating, review_text, service_id, consent_to_publish, name_display) ON reviews TO anon, authenticated;
GRANT UPDATE ON services, guidance_topics, addons, business_settings, website_content, availability_days, appointment_slots, bookings, payments, rescheduling_requests, reviews, audit_events TO authenticated;
GRANT INSERT ON audit_events TO authenticated;

DROP POLICY IF EXISTS "public_read_enabled_services" ON services;
CREATE POLICY "public_read_enabled_services" ON services FOR SELECT TO anon, authenticated USING (enabled = true OR EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_update_services" ON services;
CREATE POLICY "admin_update_services" ON services FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "public_read_enabled_topics" ON guidance_topics;
CREATE POLICY "public_read_enabled_topics" ON guidance_topics FOR SELECT TO anon, authenticated USING (enabled = true OR EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_update_topics" ON guidance_topics;
CREATE POLICY "admin_update_topics" ON guidance_topics FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "public_read_enabled_addons" ON addons;
CREATE POLICY "public_read_enabled_addons" ON addons FOR SELECT TO anon, authenticated USING (enabled = true OR EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_update_addons" ON addons;
CREATE POLICY "admin_update_addons" ON addons FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "public_read_settings" ON business_settings;
CREATE POLICY "public_read_settings" ON business_settings FOR SELECT TO anon, authenticated USING (key IN ('brand', 'contact', 'payments'));
DROP POLICY IF EXISTS "admin_update_settings" ON business_settings;
CREATE POLICY "admin_update_settings" ON business_settings FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "public_read_published_content" ON website_content;
CREATE POLICY "public_read_published_content" ON website_content FOR SELECT TO anon, authenticated USING (published = true OR EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_update_content" ON website_content;
CREATE POLICY "admin_update_content" ON website_content FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "public_read_open_days" ON availability_days;
CREATE POLICY "public_read_open_days" ON availability_days FOR SELECT TO anon, authenticated USING (is_open = true OR EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_manage_days" ON availability_days;
CREATE POLICY "admin_manage_days" ON availability_days FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "public_read_open_slots" ON appointment_slots;
CREATE POLICY "public_read_open_slots" ON appointment_slots FOR SELECT TO anon, authenticated USING (is_open = true OR EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_manage_slots" ON appointment_slots;
CREATE POLICY "admin_manage_slots" ON appointment_slots FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "admin_read_bookings" ON bookings;
CREATE POLICY "admin_read_bookings" ON bookings FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_update_bookings" ON bookings;
CREATE POLICY "admin_update_bookings" ON bookings FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "admin_read_payments" ON payments;
CREATE POLICY "admin_read_payments" ON payments FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_update_payments" ON payments;
CREATE POLICY "admin_update_payments" ON payments FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "admin_read_reschedules" ON rescheduling_requests;
CREATE POLICY "admin_read_reschedules" ON rescheduling_requests FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_update_reschedules" ON rescheduling_requests;
CREATE POLICY "admin_update_reschedules" ON rescheduling_requests FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "public_read_approved_reviews" ON reviews;
CREATE POLICY "public_read_approved_reviews" ON reviews FOR SELECT TO anon, authenticated USING (status = 'approved' OR EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "public_submit_reviews" ON reviews;
CREATE POLICY "public_submit_reviews" ON reviews FOR INSERT TO anon, authenticated WITH CHECK (status = 'pending' AND consent_to_publish = true);
DROP POLICY IF EXISTS "admin_update_reviews" ON reviews;
CREATE POLICY "admin_update_reviews" ON reviews FOR UPDATE TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin')) WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

DROP POLICY IF EXISTS "admin_read_profiles" ON profiles;
CREATE POLICY "admin_read_profiles" ON profiles FOR SELECT TO authenticated USING (id = auth.uid() OR EXISTS (SELECT 1 FROM profiles p WHERE p.id = auth.uid() AND p.role = 'admin'));
DROP POLICY IF EXISTS "own_profile_update" ON profiles;
CREATE POLICY "own_profile_update" ON profiles FOR UPDATE TO authenticated USING (id = auth.uid()) WITH CHECK (id = auth.uid());
DROP POLICY IF EXISTS "admin_read_audit" ON audit_events;
CREATE POLICY "admin_read_audit" ON audit_events FOR SELECT TO authenticated USING (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));
DROP POLICY IF EXISTS "admin_insert_audit" ON audit_events;
CREATE POLICY "admin_insert_audit" ON audit_events FOR INSERT TO authenticated WITH CHECK (EXISTS (SELECT 1 FROM profiles WHERE id = auth.uid() AND role = 'admin'));

INSERT INTO services (slug, name, description, price, duration_minutes, sort_order) VALUES
('text-reading', 'Text Reading', 'Clear, personalised guidance in written form.', 333, NULL, 1),
('voice-note', 'Voice Note Reading', 'Warm, intuitive clarity for your situation.', 444, NULL, 2),
('detailed-voice', 'Detailed Voice Reading', 'Deep insight, emotional guidance and next steps.', 666, NULL, 3),
('live-call', 'Live Call Session', 'Real-time conversation for deeper understanding.', 999, 10, 4)
ON CONFLICT (slug) DO NOTHING;

INSERT INTO guidance_topics (slug, name, description, sort_order) VALUES
('yes-no', 'Yes / No with Explanation', 'A direct answer with the clarity behind it.', 1),
('past-present-future', 'Past–Present–Future', 'A three-card view of your current path.', 2),
('general-guidance', 'General Guidance Reading', 'A spacious reading for what wants your attention.', 3),
('love-relationships', 'Love & Relationships', 'Insight for connection, partnership and the heart.', 4),
('career-opportunities', 'Career & Opportunities', 'Clarity around work, direction and next steps.', 5),
('money-finances', 'Money & Finances', 'A reflective look at resources and possibility.', 6),
('new-beginnings', 'New Beginnings & Life Changes', 'Support while you step into something new.', 7),
('family-emotional', 'Family & Emotional Matters', 'Gentle perspective for tender personal matters.', 8),
('friendships-connections', 'Friendships & Connections', 'Understanding the bonds that shape your world.', 9),
('self-growth', 'Self-Growth & Inner Clarity', 'A return to your own inner compass.', 10),
('life-purpose', 'Life Path & Purpose', 'Questions of meaning, direction and alignment.', 11),
('feeling-stuck', 'Feeling Stuck? Your Next Steps', 'A grounded way forward when the path feels unclear.', 12),
('health-wellness', 'Health & Wellness Energy Check', 'Reflective support for your overall energetic wellbeing.', 13),
('breakup-heartache', 'Breakup or Heartache Clarity', 'Compassionate insight for moving through change.', 14)
ON CONFLICT (slug) DO NOTHING;

INSERT INTO addons (slug, name, description, price, sort_order) VALUES
('follow-up', 'Follow-up Question', 'Ask one extra question within 24 hours.', 99, 1),
('affirmation', 'Affirmation + Healing Message', 'A personalised grounding message after your reading.', 150, 2)
ON CONFLICT (slug) DO NOTHING;

INSERT INTO business_settings (key, value) VALUES
('brand', '{"name":"TAROHA","tagline":"Find clarity within.","instagram":"@taroha.official","logo":"/images/TARO.png"}'::jsonb),
('contact', '{"phone":"+91 87124 10249","email":"hello@taroha.studio"}'::jsonb),
('payments', '{"upi_id":"taroha@upi","qr_image":"","payment_mode":"Manual UPI","payment_expiry_hours":24}'::jsonb)
ON CONFLICT (key) DO NOTHING;

INSERT INTO website_content (key, value) VALUES
('home', '{"hero_eyebrow":"A quiet space for honest reflection","hero_heading":"Find clarity within.","hero_intro":"Taroha offers thoughtful tarot readings for the moments when you want to listen more closely to yourself.","about_heading":"A little more light for the road ahead","about_body":"Every reading is an invitation to pause, notice what is already unfolding, and meet your next step with more intention.","founder_preview":"Taroha is held with warmth, curiosity and respect for your own inner knowing."}'::jsonb),
('about', '{"heading":"A softer way to seek clarity","body":"Taroha is a premium, personal tarot studio created for reflective conversations. Readings are offered with care, clear communication and space for your own agency.","principles":["Clarity without certainty","Reflection before reaction","Guidance that returns you to yourself"]}'::jsonb),
('founder', '{"name":"Your reader’s name","intro":"This space will hold a warm introduction from the founder and reader behind Taroha.","story":"Share the story behind Taroha here when you are ready.","journey":"Share your personal journey with tarot here.","philosophy":"Share your reading philosophy here.","expect":"Expect a comfortable, respectful reading shaped around the format you choose.","message":"A personal message from the founder will appear here.","portrait":""}'::jsonb),
('policies', '{"items":["All bookings are subject to availability and manual approval.","Payment must be completed and verified before a booking is confirmed.","Live call sessions last 10 minutes.","Rescheduling requests require admin approval.","Confirmed bookings cannot be cancelled directly by customers.","Follow-up questions are available only when purchased as an add-on.","Reading delivery timelines will be communicated clearly.","Tarot readings are for personal reflection and guidance, not professional medical, financial or legal advice."]}'::jsonb),
('footer', '{"intro":"Thoughtful tarot readings for the moments that ask you to come back to yourself.","copyright":"© 2026 Taroha. All rights reserved."}'::jsonb)
ON CONFLICT (key) DO NOTHING;
