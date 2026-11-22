/*
  Booking approval and manual UPI payment workflow.

  Forward-only migration. Do not execute from this workspace; review and apply
  through the project's normal Supabase migration process after backup/review.
*/

ALTER TABLE public.bookings
  DROP CONSTRAINT IF EXISTS bookings_status_check;
ALTER TABLE public.bookings
  ADD CONSTRAINT bookings_status_check
  CHECK (status IN (
    'pending', 'pending_approval', 'awaiting_payment', 'payment_submitted',
    'confirmed', 'completed', 'cancelled', 'rejected', 'expired'
  ));

ALTER TABLE public.bookings
  DROP CONSTRAINT IF EXISTS bookings_payment_status_check;
ALTER TABLE public.bookings
  ADD CONSTRAINT bookings_payment_status_check
  CHECK (payment_status IN ('unpaid', 'submitted', 'paid', 'rejected', 'expired'));

ALTER TABLE public.bookings
  ADD COLUMN IF NOT EXISTS approved_at timestamptz,
  ADD COLUMN IF NOT EXISTS rejected_at timestamptz,
  ADD COLUMN IF NOT EXISTS rejection_reason text,
  ADD COLUMN IF NOT EXISTS approval_note text;

ALTER TABLE public.payments
  ADD COLUMN IF NOT EXISTS rejected_at timestamptz,
  ADD COLUMN IF NOT EXISTS rejection_reason text;

DO $migration$
BEGIN
  IF EXISTS (
    WITH live_slot_references AS (
      SELECT b.slot_id, b.id AS booking_id
      FROM public.bookings AS b
      WHERE b.slot_id IS NOT NULL
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
      UNION ALL
      SELECT li.slot_id, li.booking_id
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE li.slot_id IS NOT NULL
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    )
    SELECT 1
    FROM live_slot_references
    GROUP BY slot_id
    HAVING count(DISTINCT booking_id) > 1
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = '23505',
      MESSAGE = 'Active bookings already share an appointment slot across legacy and line-item references. Reconcile the affected bookings manually without deleting booking or slot records before applying this migration.';
  END IF;
END;
$migration$;

CREATE TABLE IF NOT EXISTS public.booking_payment_links (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  booking_id uuid NOT NULL REFERENCES public.bookings(id) ON DELETE CASCADE,
  token_hash text NOT NULL UNIQUE CHECK (token_hash ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz NOT NULL,
  revoked_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.booking_payment_links OWNER TO postgres;
ALTER TABLE public.booking_payment_links ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.booking_payment_links FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.booking_payment_links TO service_role;
CREATE INDEX IF NOT EXISTS booking_payment_links_booking_id_idx
  ON public.booking_payment_links(booking_id);

CREATE TABLE IF NOT EXISTS public.workflow_email_events (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  booking_id uuid NOT NULL REFERENCES public.bookings(id) ON DELETE CASCADE,
  payment_id uuid REFERENCES public.payments(id) ON DELETE SET NULL,
  event_type text NOT NULL CHECK (event_type IN (
    'request_received', 'request_approved', 'request_rejected',
    'payment_submitted', 'payment_rejected', 'payment_verified'
  )),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'sent', 'failed')),
  last_error text,
  created_at timestamptz NOT NULL DEFAULT now(),
  delivered_at timestamptz
);
ALTER TABLE public.workflow_email_events OWNER TO postgres;
ALTER TABLE public.workflow_email_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.workflow_email_events FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.workflow_email_events TO service_role;
GRANT SELECT ON public.workflow_email_events TO authenticated;
GRANT SELECT ON public.profiles, public.services, public.guidance_topics, public.addons,
  public.appointment_slots, public.booking_line_items TO service_role;
GRANT SELECT, INSERT, UPDATE ON public.business_settings TO service_role;
DROP POLICY IF EXISTS "admin_read_workflow_email_events" ON public.workflow_email_events;
CREATE POLICY "admin_read_workflow_email_events"
ON public.workflow_email_events FOR SELECT TO authenticated
USING (public.is_taroha_admin());
CREATE INDEX IF NOT EXISTS workflow_email_events_booking_created_idx
  ON public.workflow_email_events(booking_id, created_at DESC);
CREATE INDEX IF NOT EXISTS workflow_email_events_failed_idx
  ON public.workflow_email_events(created_at DESC)
  WHERE status = 'failed';

CREATE OR REPLACE FUNCTION public.enqueue_booking_workflow_email()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_event_type text;
  v_payment_id uuid;
BEGIN
  IF TG_TABLE_NAME = 'bookings' THEN
    IF OLD.status IN ('pending', 'pending_approval') AND NEW.status = 'awaiting_payment' THEN
      v_event_type := 'request_approved';
    ELSIF OLD.status IN ('pending', 'pending_approval') AND NEW.status = 'rejected' THEN
      v_event_type := 'request_rejected';
    ELSIF NEW.status = 'payment_submitted' AND OLD.status IS DISTINCT FROM NEW.status THEN
      v_event_type := 'payment_submitted';
      SELECT p.id INTO v_payment_id
      FROM public.payments AS p
      WHERE p.booking_id = NEW.id AND p.status = 'submitted'
      ORDER BY p.submitted_at DESC
      LIMIT 1;
    ELSIF NEW.payment_status = 'paid'
      AND OLD.payment_status IS DISTINCT FROM NEW.payment_status
      AND EXISTS (
        SELECT 1 FROM public.payments AS p
        WHERE p.booking_id = NEW.id AND p.status = 'verified'
      ) THEN
      v_event_type := 'payment_verified';
      SELECT p.id INTO v_payment_id
      FROM public.payments AS p
      WHERE p.booking_id = NEW.id AND p.status = 'verified'
      ORDER BY p.verified_at DESC
      LIMIT 1;
    END IF;
    IF v_event_type IS NOT NULL THEN
      INSERT INTO public.workflow_email_events (booking_id, payment_id, event_type)
      VALUES (NEW.id, v_payment_id, v_event_type);
    END IF;
  ELSIF TG_TABLE_NAME = 'payments' AND NEW.status = 'rejected' THEN
    IF TG_OP = 'INSERT' THEN
      INSERT INTO public.workflow_email_events (booking_id, payment_id, event_type)
      VALUES (NEW.booking_id, NEW.id, 'payment_rejected');
    ELSIF TG_OP = 'UPDATE' AND OLD.status IS DISTINCT FROM NEW.status THEN
      INSERT INTO public.workflow_email_events (booking_id, payment_id, event_type)
      VALUES (NEW.booking_id, NEW.id, 'payment_rejected');
    END IF;
  END IF;
  RETURN NULL;
END;
$$;
ALTER FUNCTION public.enqueue_booking_workflow_email() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.enqueue_booking_workflow_email() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS enqueue_booking_workflow_email ON public.bookings;
CREATE TRIGGER enqueue_booking_workflow_email
AFTER UPDATE OF status, payment_status ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.enqueue_booking_workflow_email();
DROP TRIGGER IF EXISTS enqueue_payment_workflow_email ON public.payments;
CREATE TRIGGER enqueue_payment_workflow_email
AFTER INSERT OR UPDATE OF status ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.enqueue_booking_workflow_email();

CREATE OR REPLACE FUNCTION public.revoke_inactive_booking_payment_links()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.status IN ('confirmed', 'completed', 'cancelled', 'rejected', 'expired') THEN
    UPDATE public.booking_payment_links
    SET revoked_at = coalesce(revoked_at, now())
    WHERE booking_id = NEW.id AND revoked_at IS NULL;
  END IF;
  RETURN NULL;
END;
$$;
ALTER FUNCTION public.revoke_inactive_booking_payment_links() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.revoke_inactive_booking_payment_links() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS revoke_inactive_booking_payment_links ON public.bookings;
CREATE TRIGGER revoke_inactive_booking_payment_links
AFTER UPDATE OF status ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.revoke_inactive_booking_payment_links();

DROP INDEX IF EXISTS public.active_live_slot_booking_idx;
CREATE UNIQUE INDEX active_live_slot_booking_idx
  ON public.bookings(slot_id)
  WHERE slot_id IS NOT NULL
    AND status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed');

DROP INDEX IF EXISTS public.bookings_reservation_expiry_idx;
CREATE INDEX bookings_reservation_expiry_idx
  ON public.bookings(reservation_expires_at)
  WHERE status IN ('pending', 'awaiting_payment', 'payment_submitted');

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'taroha-payment-proofs',
  'taroha-payment-proofs',
  false,
  5242880,
  ARRAY['image/jpeg', 'image/png', 'image/webp']
)
ON CONFLICT (id) DO UPDATE
SET public = false,
    file_size_limit = 5242880,
    allowed_mime_types = ARRAY['image/jpeg', 'image/png', 'image/webp'];

DROP POLICY IF EXISTS "admin_read_taroha_payment_proofs" ON storage.objects;
CREATE POLICY "admin_read_taroha_payment_proofs"
ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'taroha-payment-proofs'
  AND public.is_taroha_admin()
);

CREATE OR REPLACE FUNCTION public.set_new_booking_pending_approval()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.status = 'pending' THEN
    NEW.status := 'pending_approval';
    NEW.payment_status := 'unpaid';
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.set_new_booking_pending_approval() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_new_booking_pending_approval() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS set_new_booking_pending_approval ON public.bookings;
DROP TRIGGER IF EXISTS aaa_set_new_booking_pending_approval ON public.bookings;
CREATE TRIGGER aaa_set_new_booking_pending_approval
BEFORE INSERT ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.set_new_booking_pending_approval();

CREATE OR REPLACE FUNCTION public.set_booking_reservation_expiry()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.status = 'cancelled' THEN
    NEW.cancelled_at := coalesce(NEW.cancelled_at, now());
  END IF;

  IF NEW.status IN ('pending_approval', 'confirmed', 'completed', 'cancelled', 'rejected', 'expired')
    OR NEW.payment_status = 'paid' THEN
    NEW.reservation_expires_at := NULL;
  ELSIF NEW.status IN ('awaiting_payment', 'payment_submitted') THEN
    IF NEW.reservation_expires_at IS NULL THEN
      NEW.reservation_expires_at :=
        now() + make_interval(hours => public.booking_payment_expiry_hours());
    END IF;
  ELSIF TG_OP = 'INSERT' AND NEW.reservation_expires_at IS NULL THEN
    NEW.reservation_expires_at :=
      now() + make_interval(hours => public.booking_payment_expiry_hours());
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.set_booking_reservation_expiry() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_booking_reservation_expiry() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS set_booking_reservation_expiry ON public.bookings;
CREATE TRIGGER set_booking_reservation_expiry
BEFORE INSERT OR UPDATE OF status, payment_status, reservation_expires_at
ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.set_booking_reservation_expiry();

CREATE OR REPLACE FUNCTION public.protect_booking_payment_confirmation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.payment_status = 'paid'
    OR (NEW.status = 'confirmed' AND OLD.status IS DISTINCT FROM NEW.status) THEN
    IF EXISTS (
      SELECT 1 FROM public.booking_line_items AS li WHERE li.booking_id = NEW.id
    ) AND NOT EXISTS (
      SELECT 1 FROM public.payments AS p
      WHERE p.booking_id = NEW.id AND p.status = 'verified'
    ) THEN
      RAISE EXCEPTION 'A multi-reading booking can only be marked paid or confirmed after a payment row is verified.';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.protect_booking_payment_confirmation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.protect_booking_payment_confirmation() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS aaa_protect_booking_payment_confirmation ON public.bookings;
CREATE TRIGGER aaa_protect_booking_payment_confirmation
BEFORE UPDATE OF status, payment_status ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.protect_booking_payment_confirmation();

UPDATE public.bookings AS b
SET reservation_expires_at = b.created_at
  + make_interval(hours => public.booking_payment_expiry_hours())
WHERE b.status IN ('pending', 'awaiting_payment')
  AND b.payment_status <> 'paid'
  AND b.reservation_expires_at IS NULL
  AND NOT EXISTS (
    SELECT 1
    FROM public.payments AS p
    WHERE p.booking_id = b.id
      AND p.status = 'verified'
  );

CREATE OR REPLACE FUNCTION public.expire_unpaid_booking_reservations()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking_id uuid;
  v_expired_count integer := 0;
  v_row_count integer;
BEGIN
  FOR v_booking_id IN
    SELECT b.id
    FROM public.bookings AS b
    WHERE b.status IN ('pending', 'awaiting_payment', 'payment_submitted')
      AND b.payment_status <> 'paid'
      AND b.reservation_expires_at IS NOT NULL
      AND b.reservation_expires_at <= now()
      AND NOT EXISTS (
        SELECT 1 FROM public.payments AS p
        WHERE p.booking_id = b.id AND p.status = 'verified'
      )
    ORDER BY b.id
    FOR UPDATE OF b SKIP LOCKED
  LOOP
    UPDATE public.bookings AS b
    SET status = 'expired',
        payment_status = 'expired',
        reservation_expires_at = NULL
    WHERE b.id = v_booking_id
      AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted')
      AND b.payment_status <> 'paid'
      AND b.reservation_expires_at <= now()
      AND NOT EXISTS (
        SELECT 1 FROM public.payments AS p
        WHERE p.booking_id = b.id AND p.status = 'verified'
      );
    GET DIAGNOSTICS v_row_count = ROW_COUNT;
    v_expired_count := v_expired_count + v_row_count;

    UPDATE public.booking_payment_links
    SET revoked_at = coalesce(revoked_at, now())
    WHERE booking_id = v_booking_id AND revoked_at IS NULL;
  END LOOP;
  RETURN v_expired_count;
END;
$$;
ALTER FUNCTION public.expire_unpaid_booking_reservations() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.expire_unpaid_booking_reservations() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.enforce_booking_capacity_on_submission()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
  v_day public.availability_days%ROWTYPE;
  v_service record;
  v_count integer;
BEGIN
  SELECT b.* INTO v_booking
  FROM public.bookings AS b
  WHERE b.id = NEW.id;
  IF NOT FOUND OR v_booking.status NOT IN (
    'pending', 'pending_approval', 'awaiting_payment', 'payment_submitted', 'confirmed'
  ) THEN
    RETURN NULL;
  END IF;
  SELECT d.* INTO v_day
  FROM public.availability_days AS d
  WHERE d.available_date = v_booking.selected_date;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The selected availability date no longer exists.';
  END IF;

  FOR v_service IN
    SELECT s.id, s.slug
    FROM public.services AS s
    WHERE s.slug IN ('text-reading', 'voice-note', 'detailed-voice')
  LOOP
    SELECT count(*) INTO v_count
    FROM (
      SELECT b.id AS request_id
      FROM public.bookings AS b
      WHERE b.selected_date = v_booking.selected_date
        AND b.status IN ('pending', 'pending_approval', 'awaiting_payment', 'payment_submitted', 'confirmed')
        AND b.service_id = v_service.id
        AND NOT EXISTS (
          SELECT 1 FROM public.booking_line_items AS li WHERE li.booking_id = b.id
        )
      UNION ALL
      SELECT li.id AS request_id
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE b.selected_date = v_booking.selected_date
        AND b.status IN ('pending', 'pending_approval', 'awaiting_payment', 'payment_submitted', 'confirmed')
        AND li.service_id = v_service.id
    ) AS requested;

    IF (v_service.slug = 'text-reading' AND v_count > v_day.written_capacity)
      OR (v_service.slug = 'voice-note' AND v_count > v_day.voice_capacity)
      OR (v_service.slug = 'detailed-voice' AND v_count > v_day.detailed_voice_capacity) THEN
      RAISE EXCEPTION 'Reading capacity for % is full on that date.', v_service.slug;
    END IF;
  END LOOP;
  RETURN NULL;
END;
$$;
ALTER FUNCTION public.enforce_booking_capacity_on_submission() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.enforce_booking_capacity_on_submission() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS enforce_booking_capacity_on_submission ON public.bookings;
CREATE CONSTRAINT TRIGGER enforce_booking_capacity_on_submission
AFTER INSERT ON public.bookings
DEFERRABLE INITIALLY DEFERRED
FOR EACH ROW EXECUTE FUNCTION public.enforce_booking_capacity_on_submission();

CREATE OR REPLACE FUNCTION public.get_available_appointment_slots(p_availability_day_id uuid)
RETURNS TABLE (id uuid, starts_at timestamptz, ends_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM public.expire_unpaid_booking_reservations();
  RETURN QUERY
  SELECT s.id, s.starts_at, s.ends_at
  FROM public.appointment_slots AS s
  JOIN public.availability_days AS d ON d.id = s.availability_day_id
  WHERE s.availability_day_id = p_availability_day_id
    AND s.is_open
    AND d.is_open
    AND s.starts_at > now()
    AND s.ends_at - s.starts_at = interval '15 minutes'
    AND (s.starts_at AT TIME ZONE 'Asia/Kolkata')::date = d.available_date
    AND (s.ends_at AT TIME ZONE 'Asia/Kolkata')::date = d.available_date
    AND NOT EXISTS (
      SELECT 1 FROM public.bookings AS b
      WHERE b.slot_id = s.id
        AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed')
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE li.slot_id = s.id
        AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed')
    )
  ORDER BY s.starts_at;
END;
$$;
ALTER FUNCTION public.get_available_appointment_slots(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_available_appointment_slots(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_available_appointment_slots(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.validate_booking_line_item_slot()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking_date date;
  v_booking_status text;
  v_service_slug text;
  v_day_id uuid;
  v_day_is_open boolean;
  v_slot public.appointment_slots%ROWTYPE;
  v_slot_date date;
BEGIN
  SELECT b.selected_date, b.status
  INTO v_booking_date, v_booking_status
  FROM public.bookings AS b
  WHERE b.id = NEW.booking_id
  FOR SHARE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The parent booking does not exist.';
  END IF;

  SELECT s.slug INTO v_service_slug
  FROM public.services AS s
  WHERE s.id = NEW.service_id;
  IF NEW.slot_id IS NULL THEN
    IF v_service_slug = 'live-call'
      AND v_booking_status IN ('pending', 'pending_approval', 'awaiting_payment', 'payment_submitted', 'confirmed') THEN
      RAISE EXCEPTION 'Every active live-call reading needs its own appointment slot.';
    END IF;
    RETURN NEW;
  END IF;
  IF v_service_slug IS DISTINCT FROM 'live-call' THEN
    RAISE EXCEPTION 'Only live-call readings can use appointment slots.';
  END IF;

  SELECT s.availability_day_id INTO v_day_id
  FROM public.appointment_slots AS s
  WHERE s.id = NEW.slot_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The selected live-call slot is not open for this booking date.';
  END IF;
  SELECT d.available_date, d.is_open
  INTO v_slot_date, v_day_is_open
  FROM public.availability_days AS d
  WHERE d.id = v_day_id
  FOR UPDATE;
  IF NOT FOUND OR NOT v_day_is_open OR v_slot_date IS DISTINCT FROM v_booking_date THEN
    RAISE EXCEPTION 'The selected live-call slot is not open for this booking date.';
  END IF;
  SELECT s.* INTO v_slot
  FROM public.appointment_slots AS s
  WHERE s.id = NEW.slot_id
  FOR UPDATE;
  IF NOT FOUND OR NOT v_slot.is_open OR v_slot.starts_at <= now()
    OR v_slot.ends_at - v_slot.starts_at <> interval '15 minutes'
    OR (v_slot.starts_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_slot_date
    OR (v_slot.ends_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_slot_date THEN
    RAISE EXCEPTION 'The selected live-call slot is not open for this booking date.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.bookings AS b
    WHERE b.id <> NEW.booking_id AND b.slot_id = NEW.slot_id
      AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed')
  ) OR EXISTS (
    SELECT 1 FROM public.booking_line_items AS li
    JOIN public.bookings AS b ON b.id = li.booking_id
    WHERE b.id <> NEW.booking_id AND li.slot_id = NEW.slot_id
      AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed')
  ) THEN
    RAISE EXCEPTION 'That live-call slot is already reserved.';
  END IF;

  IF v_booking_status NOT IN ('pending_approval', 'pending', 'awaiting_payment', 'payment_submitted', 'confirmed') THEN
    RAISE EXCEPTION 'This booking cannot reserve live-call slots in its current state.';
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.validate_booking_line_item_slot() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.validate_booking_line_item_slot() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS validate_booking_line_item_slot ON public.booking_line_items;
CREATE TRIGGER validate_booking_line_item_slot
BEFORE INSERT OR UPDATE OF slot_id, service_id, booking_id
ON public.booking_line_items
FOR EACH ROW EXECUTE FUNCTION public.validate_booking_line_item_slot();

CREATE OR REPLACE FUNCTION public.validate_booking_slot_reservation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_day_id uuid;
  v_available_date date;
  v_day_is_open boolean;
  v_slot public.appointment_slots%ROWTYPE;
BEGIN
  IF TG_OP = 'UPDATE' THEN
    IF OLD.status IN ('cancelled', 'completed', 'rejected', 'expired')
      AND NEW.status IN ('pending', 'pending_approval', 'awaiting_payment', 'payment_submitted', 'confirmed') THEN
      RAISE EXCEPTION 'An inactive booking cannot be reactivated.';
    END IF;
    IF NEW.slot_id IS NOT DISTINCT FROM OLD.slot_id
      AND NEW.selected_date IS NOT DISTINCT FROM OLD.selected_date
      AND NEW.status IS NOT DISTINCT FROM OLD.status THEN
      RETURN NEW;
    END IF;
  END IF;

  IF NEW.slot_id IS NULL THEN
    RETURN NEW;
  END IF;
  IF NEW.status NOT IN ('pending', 'pending_approval', 'awaiting_payment', 'payment_submitted', 'confirmed') THEN
    RETURN NEW;
  END IF;

  SELECT s.availability_day_id INTO v_day_id
  FROM public.appointment_slots AS s
  WHERE s.id = NEW.slot_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The selected live-call slot does not exist.';
  END IF;
  SELECT d.available_date, d.is_open
  INTO v_available_date, v_day_is_open
  FROM public.availability_days AS d
  WHERE d.id = v_day_id
  FOR UPDATE;
  IF NOT FOUND OR NOT v_day_is_open OR v_available_date IS DISTINCT FROM NEW.selected_date THEN
    RAISE EXCEPTION 'The selected live-call slot is not open for this booking date.';
  END IF;
  SELECT s.* INTO v_slot
  FROM public.appointment_slots AS s
  WHERE s.id = NEW.slot_id
  FOR UPDATE;
  IF NOT FOUND OR NOT v_slot.is_open OR v_slot.starts_at <= now()
    OR v_slot.ends_at - v_slot.starts_at <> interval '15 minutes'
    OR (v_slot.starts_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_available_date
    OR (v_slot.ends_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_available_date THEN
    RAISE EXCEPTION 'The selected live-call slot is no longer available.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.bookings AS b
    WHERE b.id <> NEW.id AND b.slot_id = NEW.slot_id
      AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed')
  ) OR EXISTS (
    SELECT 1 FROM public.booking_line_items AS li
    JOIN public.bookings AS b ON b.id = li.booking_id
    WHERE b.id <> NEW.id AND li.slot_id = NEW.slot_id
      AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed')
  ) THEN
    RAISE EXCEPTION 'That live-call slot is already reserved.';
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.validate_booking_slot_reservation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.validate_booking_slot_reservation() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS validate_booking_slot_reservation ON public.bookings;
CREATE TRIGGER validate_booking_slot_reservation
BEFORE INSERT OR UPDATE OF slot_id, selected_date, status
ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.validate_booking_slot_reservation();

CREATE OR REPLACE FUNCTION public.lock_booking_for_payment_verification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF OLD.status = 'verified' THEN
      RAISE EXCEPTION 'A verified payment cannot be deleted.';
    END IF;
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.status = 'verified' THEN
    IF (NEW.id, NEW.booking_id, NEW.utr_reference, NEW.screenshot_path, NEW.amount,
        NEW.status, NEW.submitted_at, NEW.verified_at, NEW.rejected_at, NEW.rejection_reason)
      IS DISTINCT FROM
       (OLD.id, OLD.booking_id, OLD.utr_reference, OLD.screenshot_path, OLD.amount,
        OLD.status, OLD.submitted_at, OLD.verified_at, OLD.rejected_at, OLD.rejection_reason) THEN
      RAISE EXCEPTION 'A verified payment is immutable except for its admin note.';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.status <> 'verified' THEN
    RETURN NEW;
  END IF;
  SELECT b.* INTO v_booking
  FROM public.bookings AS b
  WHERE b.id = NEW.booking_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The payment booking does not exist.';
  END IF;
  IF v_booking.status IN ('cancelled', 'rejected', 'expired')
    OR v_booking.payment_status = 'paid' AND v_booking.status <> 'confirmed' THEN
    RAISE EXCEPTION 'A payment cannot be verified for an inactive booking.';
  END IF;
  IF v_booking.status NOT IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed') THEN
    RAISE EXCEPTION 'A payment cannot be verified before the booking is approved.';
  END IF;
  IF v_booking.status <> 'confirmed'
    AND (v_booking.reservation_expires_at IS NULL OR v_booking.reservation_expires_at <= now()) THEN
    RAISE EXCEPTION 'The payment reservation has expired.';
  END IF;
  IF NEW.amount IS DISTINCT FROM v_booking.total_amount THEN
    RAISE EXCEPTION 'The verified payment amount must equal the complete booking total.';
  END IF;
  IF length(trim(coalesce(NEW.utr_reference, ''))) = 0 THEN
    RAISE EXCEPTION 'A payment needs a UTR reference before it can be verified.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.payments AS p
    WHERE p.booking_id = NEW.booking_id AND p.status = 'verified' AND p.id IS DISTINCT FROM NEW.id
  ) THEN
    RAISE EXCEPTION 'This booking already has a verified payment.';
  END IF;
  NEW.verified_at := now();
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.lock_booking_for_payment_verification() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.lock_booking_for_payment_verification() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS lock_booking_for_payment_verification ON public.payments;
CREATE TRIGGER lock_booking_for_payment_verification
BEFORE INSERT OR UPDATE OR DELETE ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.lock_booking_for_payment_verification();

CREATE OR REPLACE FUNCTION public.sync_booking_after_payment_verification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.status <> 'verified' OR (TG_OP = 'UPDATE' AND OLD.status = 'verified') THEN
    RETURN NULL;
  END IF;
  UPDATE public.bookings AS b
  SET payment_status = 'paid',
      status = CASE
        WHEN b.status IN ('pending', 'awaiting_payment', 'payment_submitted') THEN 'confirmed'
        ELSE b.status
      END,
      reservation_expires_at = NULL
  WHERE b.id = NEW.booking_id
    AND b.status NOT IN ('cancelled', 'rejected', 'expired');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'A verified payment cannot confirm an inactive booking.';
  END IF;
  UPDATE public.booking_payment_links
  SET revoked_at = coalesce(revoked_at, now())
  WHERE booking_id = NEW.booking_id AND revoked_at IS NULL;
  RETURN NULL;
END;
$$;
ALTER FUNCTION public.sync_booking_after_payment_verification() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.sync_booking_after_payment_verification() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS sync_booking_after_payment_verification ON public.payments;
CREATE TRIGGER sync_booking_after_payment_verification
AFTER INSERT OR UPDATE OF status ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.sync_booking_after_payment_verification();

CREATE OR REPLACE FUNCTION public.release_rejected_payment_reservation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.status = 'rejected' THEN
    UPDATE public.bookings AS b
    SET status = CASE
          WHEN b.reservation_expires_at IS NOT NULL AND b.reservation_expires_at > now()
            THEN 'awaiting_payment'
          ELSE 'expired'
        END,
        payment_status = CASE
          WHEN b.reservation_expires_at IS NOT NULL AND b.reservation_expires_at > now()
            THEN 'rejected'
          ELSE 'expired'
        END,
        reservation_expires_at = CASE
          WHEN b.reservation_expires_at IS NOT NULL AND b.reservation_expires_at > now()
            THEN b.reservation_expires_at
          ELSE NULL
        END
    WHERE b.id = NEW.booking_id
      AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted')
      AND NOT EXISTS (
        SELECT 1 FROM public.payments AS p
        WHERE p.booking_id = b.id AND p.status = 'verified'
      );
  END IF;
  RETURN NULL;
END;
$$;
ALTER FUNCTION public.release_rejected_payment_reservation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.release_rejected_payment_reservation() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS release_rejected_payment_reservation ON public.payments;
CREATE TRIGGER release_rejected_payment_reservation
AFTER INSERT OR UPDATE OF status ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.release_rejected_payment_reservation();

CREATE OR REPLACE FUNCTION public.admin_approve_booking_request(
  p_booking_id uuid,
  p_token_hash text,
  p_expires_at timestamptz,
  p_approval_note text DEFAULT NULL
)
RETURNS TABLE (reference_id text, expires_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
  v_slot_ids uuid[];
  v_day_id uuid;
  v_open boolean;
  v_day_date date;
  v_count integer;
BEGIN
  IF p_token_hash !~ '^[0-9a-f]{64}$' OR p_expires_at <= now()
    OR p_expires_at > now() + interval '30 days' THEN
    RAISE EXCEPTION 'The payment link token or expiry is invalid.';
  END IF;
  PERFORM public.expire_unpaid_booking_reservations();
  SELECT b.* INTO v_booking
  FROM public.bookings AS b
  WHERE b.id = p_booking_id
  FOR UPDATE;
  IF NOT FOUND OR v_booking.status NOT IN ('pending', 'pending_approval') THEN
    RAISE EXCEPTION 'This booking is no longer awaiting approval.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.payments AS p
    WHERE p.booking_id = p_booking_id AND p.status = 'verified'
  ) THEN
    RAISE EXCEPTION 'A booking with a verified payment cannot be approved again.';
  END IF;
  SELECT d.id, d.available_date, d.is_open
  INTO v_day_id, v_day_date, v_open
  FROM public.availability_days AS d
  WHERE d.available_date = v_booking.selected_date
  FOR UPDATE;
  IF NOT FOUND OR NOT v_open
    OR v_day_date IS DISTINCT FROM v_booking.selected_date
    OR v_booking.selected_date < (now() AT TIME ZONE 'Asia/Kolkata')::date THEN
    RAISE EXCEPTION 'The appointment date is no longer open.';
  END IF;

  SELECT array_agg(slot_id ORDER BY slot_id)
  INTO v_slot_ids
  FROM (
    SELECT li.slot_id
    FROM public.booking_line_items AS li
    WHERE li.booking_id = p_booking_id AND li.slot_id IS NOT NULL
    UNION
    SELECT v_booking.slot_id WHERE v_booking.slot_id IS NOT NULL
  ) AS requested(slot_id);

  IF coalesce(array_length(v_slot_ids, 1), 0) > 0 THEN
    PERFORM s.id
    FROM public.appointment_slots AS s
    WHERE s.id = ANY(v_slot_ids)
    ORDER BY s.id
    FOR UPDATE OF s;
    SELECT count(*) INTO v_count
    FROM public.appointment_slots AS s
    WHERE s.id = ANY(v_slot_ids)
      AND s.availability_day_id = v_day_id
      AND s.is_open
      AND s.starts_at > now()
      AND s.ends_at - s.starts_at = interval '15 minutes'
      AND (s.starts_at AT TIME ZONE 'Asia/Kolkata')::date = v_booking.selected_date
      AND (s.ends_at AT TIME ZONE 'Asia/Kolkata')::date = v_booking.selected_date;
    IF v_count <> cardinality(v_slot_ids) THEN
      RAISE EXCEPTION 'One or more requested live-call appointments are no longer available.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.bookings AS b
      WHERE b.id <> p_booking_id AND b.slot_id = ANY(v_slot_ids)
        AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed')
    ) OR EXISTS (
      SELECT 1 FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE b.id <> p_booking_id AND li.slot_id = ANY(v_slot_ids)
        AND b.status IN ('pending', 'awaiting_payment', 'payment_submitted', 'confirmed')
    ) THEN
      RAISE EXCEPTION 'One or more requested live-call appointments have already been reserved.';
    END IF;
  END IF;

  UPDATE public.booking_payment_links
  SET revoked_at = coalesce(revoked_at, now())
  WHERE booking_id = p_booking_id AND revoked_at IS NULL;
  INSERT INTO public.booking_payment_links (booking_id, token_hash, expires_at)
  VALUES (p_booking_id, p_token_hash, p_expires_at);

  UPDATE public.bookings AS b
  SET status = 'awaiting_payment',
      payment_status = CASE WHEN b.payment_status = 'rejected' THEN 'unpaid' ELSE b.payment_status END,
      approved_at = now(),
      approval_note = nullif(trim(coalesce(p_approval_note, '')), ''),
      rejection_reason = NULL,
      reservation_expires_at = p_expires_at
  WHERE b.id = p_booking_id
  RETURNING b.reference_id INTO reference_id;
  expires_at := p_expires_at;
  RETURN NEXT;
END;
$$;
ALTER FUNCTION public.admin_approve_booking_request(uuid, text, timestamptz, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.admin_approve_booking_request(uuid, text, timestamptz, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_approve_booking_request(uuid, text, timestamptz, text) TO service_role;

CREATE OR REPLACE FUNCTION public.admin_reject_booking_request(
  p_booking_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.bookings AS b
  SET status = 'rejected',
      payment_status = CASE WHEN b.payment_status = 'paid' THEN 'paid' ELSE 'unpaid' END,
      rejected_at = now(),
      rejection_reason = nullif(trim(coalesce(p_reason, '')), ''),
      reservation_expires_at = NULL
  WHERE b.id = p_booking_id
    AND b.status IN ('pending', 'pending_approval');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This booking is no longer awaiting approval.';
  END IF;
  UPDATE public.booking_payment_links
  SET revoked_at = coalesce(revoked_at, now())
  WHERE booking_id = p_booking_id AND revoked_at IS NULL;
END;
$$;
ALTER FUNCTION public.admin_reject_booking_request(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.admin_reject_booking_request(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_reject_booking_request(uuid, text) TO service_role;

CREATE OR REPLACE FUNCTION public.rotate_booking_payment_link(
  p_booking_id uuid,
  p_token_hash text
)
RETURNS TABLE (reference_id text, expires_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
BEGIN
  IF p_token_hash !~ '^[0-9a-f]{64}$' THEN
    RAISE EXCEPTION 'The payment link token is invalid.';
  END IF;
  SELECT b.* INTO v_booking
  FROM public.bookings AS b
  WHERE b.id = p_booking_id
  FOR UPDATE;
  IF NOT FOUND OR v_booking.status <> 'awaiting_payment'
    OR v_booking.reservation_expires_at IS NULL
    OR v_booking.reservation_expires_at <= now() THEN
    RAISE EXCEPTION 'This booking is no longer eligible for a payment link.';
  END IF;
  UPDATE public.booking_payment_links
  SET revoked_at = coalesce(revoked_at, now())
  WHERE booking_id = p_booking_id AND revoked_at IS NULL;
  INSERT INTO public.booking_payment_links (booking_id, token_hash, expires_at)
  VALUES (p_booking_id, p_token_hash, v_booking.reservation_expires_at);
  reference_id := v_booking.reference_id;
  expires_at := v_booking.reservation_expires_at;
  RETURN NEXT;
END;
$$;
ALTER FUNCTION public.rotate_booking_payment_link(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.rotate_booking_payment_link(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.rotate_booking_payment_link(uuid, text) TO service_role;

CREATE OR REPLACE FUNCTION public.lookup_booking_payment_link(p_token_hash text)
RETURNS TABLE (
  reference_id text,
  total_amount numeric,
  booking_status text,
  payment_status text,
  selected_date date,
  expires_at timestamptz,
  readings jsonb,
  addons jsonb,
  upi_id text,
  payee_name text,
  qr_storage_path text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  PERFORM public.expire_unpaid_booking_reservations();
  RETURN QUERY
  SELECT b.reference_id,
         b.total_amount,
         b.status,
         b.payment_status,
         b.selected_date,
         l.expires_at,
         CASE
           WHEN EXISTS (SELECT 1 FROM public.booking_line_items AS li WHERE li.booking_id = b.id)
           THEN (
             SELECT coalesce(jsonb_agg(jsonb_build_object(
               'topic', t.name, 'format', s.name, 'price', li.price_at_booking,
               'slot_starts_at', slot.starts_at, 'slot_ends_at', slot.ends_at
             ) ORDER BY li.reading_order), '[]'::jsonb)
             FROM public.booking_line_items AS li
             JOIN public.guidance_topics AS t ON t.id = li.topic_id
             JOIN public.services AS s ON s.id = li.service_id
             LEFT JOIN public.appointment_slots AS slot ON slot.id = li.slot_id
             WHERE li.booking_id = b.id
           )
           ELSE jsonb_build_array(jsonb_build_object(
             'topic', coalesce((
               SELECT string_agg(t.name, ', ' ORDER BY t.name)
               FROM public.guidance_topics AS t
               WHERE t.id = ANY(b.topic_ids)
             ), 'Reading'),
             'format', service.name,
             'price', service.price,
             'slot_starts_at', legacy_slot.starts_at,
             'slot_ends_at', legacy_slot.ends_at
           ))
         END,
         coalesce((
           SELECT jsonb_agg(jsonb_build_object('name', a.name, 'price', a.price) ORDER BY a.sort_order)
           FROM public.addons AS a
           WHERE a.id = ANY(b.addon_ids)
         ), '[]'::jsonb),
         settings.value ->> 'upi_id',
         settings.value ->> 'payee_name',
         settings.value ->> 'qr_storage_path'
  FROM public.booking_payment_links AS l
  JOIN public.bookings AS b ON b.id = l.booking_id
  JOIN public.services AS service ON service.id = b.service_id
  LEFT JOIN public.appointment_slots AS legacy_slot ON legacy_slot.id = b.slot_id
  LEFT JOIN public.business_settings AS settings ON settings.key = 'payments'
  WHERE l.token_hash = p_token_hash
    AND l.revoked_at IS NULL
    AND l.expires_at > now()
    AND b.reservation_expires_at > now()
    AND b.status IN ('awaiting_payment', 'payment_submitted')
  LIMIT 1;
END;
$$;
ALTER FUNCTION public.lookup_booking_payment_link(text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.lookup_booking_payment_link(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.lookup_booking_payment_link(text) TO service_role;

CREATE OR REPLACE FUNCTION public.submit_booking_payment(
  p_token_hash text,
  p_utr_reference text,
  p_screenshot_path text
)
RETURNS TABLE (booking_id uuid, payment_id uuid, reference_id text, total_amount numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking_id uuid;
  v_booking public.bookings%ROWTYPE;
  v_link public.booking_payment_links%ROWTYPE;
  v_payment_id uuid;
BEGIN
  IF p_token_hash !~ '^[0-9a-f]{64}$'
    OR length(trim(coalesce(p_utr_reference, ''))) < 6
    OR length(trim(p_utr_reference)) > 100
    OR p_screenshot_path IS NULL
    OR p_screenshot_path !~ '^[0-9a-f-]{36}/[A-Za-z0-9._-]+$' THEN
    RAISE EXCEPTION 'Provide a valid UTR/reference and payment proof image.';
  END IF;
  SELECT l.booking_id INTO v_booking_id
  FROM public.booking_payment_links AS l
  WHERE l.token_hash = p_token_hash;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This payment link is invalid or expired.';
  END IF;
  SELECT b.* INTO v_booking
  FROM public.bookings AS b
  WHERE b.id = v_booking_id
  FOR UPDATE;
  SELECT l.* INTO v_link
  FROM public.booking_payment_links AS l
  WHERE l.token_hash = p_token_hash AND l.booking_id = v_booking_id
  FOR UPDATE;
  IF NOT FOUND OR v_link.revoked_at IS NOT NULL OR v_link.expires_at <= now()
    OR v_booking.reservation_expires_at IS NULL OR v_booking.reservation_expires_at <= now()
    OR v_booking.status NOT IN ('awaiting_payment', 'payment_submitted') THEN
    RAISE EXCEPTION 'This payment link is no longer active.';
  END IF;
  IF v_booking.status = 'payment_submitted' OR EXISTS (
    SELECT 1 FROM public.payments AS p
    WHERE p.booking_id = v_booking_id AND p.status IN ('submitted', 'verified')
  ) THEN
    RAISE EXCEPTION 'A payment submission is already awaiting review.';
  END IF;
  IF split_part(p_screenshot_path, '/', 1) <> v_booking_id::text THEN
    RAISE EXCEPTION 'The payment proof does not match this booking.';
  END IF;
  INSERT INTO public.payments (
    booking_id, utr_reference, screenshot_path, amount, status, submitted_at
  )
  VALUES (
    v_booking_id, trim(p_utr_reference), p_screenshot_path, v_booking.total_amount, 'submitted', now()
  )
  RETURNING id INTO v_payment_id;
  UPDATE public.bookings
  SET status = 'payment_submitted', payment_status = 'submitted'
  WHERE id = v_booking_id;
  booking_id := v_booking_id;
  payment_id := v_payment_id;
  reference_id := v_booking.reference_id;
  total_amount := v_booking.total_amount;
  RETURN NEXT;
END;
$$;
ALTER FUNCTION public.submit_booking_payment(text, text, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.submit_booking_payment(text, text, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_booking_payment(text, text, text) TO service_role;
GRANT SELECT, INSERT, UPDATE ON public.payments, public.bookings TO service_role;

CREATE OR REPLACE FUNCTION public.admin_reject_booking_payment(
  p_payment_id uuid,
  p_reason text
)
RETURNS TABLE (booking_id uuid, reference_id text, customer_email text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_payment public.payments%ROWTYPE;
BEGIN
  SELECT p.* INTO v_payment
  FROM public.payments AS p
  WHERE p.id = p_payment_id
  FOR UPDATE;
  IF NOT FOUND OR v_payment.status <> 'submitted' THEN
    RAISE EXCEPTION 'This payment is no longer awaiting verification.';
  END IF;
  UPDATE public.payments
  SET status = 'rejected',
      rejected_at = now(),
      rejection_reason = nullif(trim(coalesce(p_reason, '')), ''),
      admin_note = nullif(trim(coalesce(p_reason, '')), '')
  WHERE id = p_payment_id;
  SELECT b.id, b.reference_id, b.customer_email
  INTO booking_id, reference_id, customer_email
  FROM public.bookings AS b
  WHERE b.id = v_payment.booking_id;
  RETURN NEXT;
END;
$$;
ALTER FUNCTION public.admin_reject_booking_payment(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.admin_reject_booking_payment(uuid, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_reject_booking_payment(uuid, text) TO service_role;

CREATE OR REPLACE FUNCTION public.admin_verify_booking_payment(p_payment_id uuid)
RETURNS TABLE (booking_id uuid, reference_id text, customer_email text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking_id uuid;
BEGIN
  SELECT p.booking_id INTO v_booking_id
  FROM public.payments AS p
  WHERE p.id = p_payment_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The payment record does not exist.';
  END IF;
  UPDATE public.payments SET status = 'verified' WHERE id = p_payment_id AND status = 'submitted';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'This payment is no longer awaiting verification.';
  END IF;
  SELECT b.id, b.reference_id, b.customer_email
  INTO booking_id, reference_id, customer_email
  FROM public.bookings AS b
  WHERE b.id = v_booking_id AND b.status = 'confirmed' AND b.payment_status = 'paid';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Payment verification did not confirm the booking.';
  END IF;
  RETURN NEXT;
END;
$$;
ALTER FUNCTION public.admin_verify_booking_payment(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.admin_verify_booking_payment(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_verify_booking_payment(uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.get_expired_payment_reservations()
RETURNS integer
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT public.expire_unpaid_booking_reservations();
$$;
ALTER FUNCTION public.get_expired_payment_reservations() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_expired_payment_reservations() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_expired_payment_reservations() TO service_role;

UPDATE public.services
SET duration_minutes = 15
WHERE slug = 'live-call' AND duration_minutes IS DISTINCT FROM 15;

UPDATE public.business_settings
SET value = jsonb_set(
  jsonb_set(value, '{upi_id}', '""'::jsonb, true),
  '{qr_image}', '""'::jsonb, true
)
WHERE key = 'payments'
  AND value ->> 'upi_id' = 'taroha@upi';

UPDATE public.website_content AS content
SET value = jsonb_set(
  content.value,
  '{items}',
  (
    SELECT coalesce(
      jsonb_agg(to_jsonb(replace(item.value #>> '{}', '10 minutes', '15 minutes')) ORDER BY item.ordinality),
      '[]'::jsonb
    )
    FROM jsonb_array_elements(content.value -> 'items') WITH ORDINALITY AS item(value, ordinality)
  )
)
WHERE content.key = 'policies'
  AND jsonb_typeof(content.value -> 'items') = 'array'
  AND content.value::text ILIKE '%10 minutes%';
