/*
  Individual topic/format readings within one booking and one combined order total.

  This migration is prepared for review only. It is not applied here.
*/

CREATE TABLE public.booking_line_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_id uuid NOT NULL REFERENCES public.bookings(id) ON DELETE CASCADE,
  topic_id uuid NOT NULL REFERENCES public.guidance_topics(id),
  service_id uuid NOT NULL REFERENCES public.services(id),
  reading_order integer NOT NULL CHECK (reading_order > 0),
  price_at_booking numeric(10,2) NOT NULL CHECK (price_at_booking >= 0),
  question text NOT NULL,
  additional_context text,
  slot_id uuid REFERENCES public.appointment_slots(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (booking_id, topic_id),
  UNIQUE (booking_id, reading_order)
);

ALTER TABLE public.booking_line_items OWNER TO postgres;
ALTER TABLE public.booking_line_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.booking_line_items FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.booking_line_items TO authenticated;
CREATE INDEX booking_line_items_slot_id_idx
  ON public.booking_line_items(slot_id)
  WHERE slot_id IS NOT NULL;
CREATE UNIQUE INDEX booking_line_items_booking_slot_unique
  ON public.booking_line_items(booking_id, slot_id)
  WHERE slot_id IS NOT NULL;

DO $migration$
DECLARE
  v_has_equivalent_index boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1
    FROM pg_index AS i
    JOIN pg_attribute AS a
      ON a.attrelid = i.indrelid
     AND a.attname = 'booking_id'
     AND NOT a.attisdropped
    WHERE i.indrelid = 'public.payments'::regclass
      AND i.indisunique
      AND i.indisvalid
      AND i.indisready
      AND i.indpred IS NOT NULL
      AND i.indnkeyatts = 1
      AND i.indkey[0] = a.attnum
      AND pg_get_expr(i.indpred, i.indrelid) = '(status = ''verified''::text)'
  )
  INTO v_has_equivalent_index;

  IF NOT v_has_equivalent_index THEN
    IF EXISTS (
      SELECT p.booking_id
      FROM public.payments AS p
      WHERE p.status = 'verified'
      GROUP BY p.booking_id
      HAVING count(*) > 1
    ) THEN
      RAISE EXCEPTION USING
        ERRCODE = '23505',
        MESSAGE = 'Cannot enforce one verified payment per booking: duplicate verified payment rows exist. Manually reconcile the affected payment records and booking totals, preserving records; do not delete them automatically.';
    END IF;

    EXECUTE 'CREATE UNIQUE INDEX payments_one_verified_per_booking_idx ON public.payments(booking_id) WHERE status = ''verified''';
  END IF;
END;
$migration$;

ALTER TABLE public.bookings
  ADD COLUMN IF NOT EXISTS reservation_expires_at timestamptz;
CREATE INDEX bookings_reservation_expiry_idx
  ON public.bookings(reservation_expires_at)
  WHERE status IN ('pending', 'awaiting_payment');

DROP POLICY IF EXISTS "admin_read_booking_line_items" ON public.booking_line_items;
CREATE POLICY "admin_read_booking_line_items"
ON public.booking_line_items FOR SELECT TO authenticated
USING (public.is_taroha_admin());

CREATE OR REPLACE FUNCTION public.booking_payment_expiry_hours()
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT coalesce(
    (
      SELECT CASE
        WHEN s.value ->> 'payment_expiry_hours' ~ '^[1-9][0-9]{0,3}$'
          THEN (s.value ->> 'payment_expiry_hours')::integer
        ELSE NULL
      END
      FROM public.business_settings AS s
      WHERE s.key = 'payments'
    ),
    24
  );
$$;

ALTER FUNCTION public.booking_payment_expiry_hours() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.booking_payment_expiry_hours() FROM PUBLIC, anon, authenticated;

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

  IF TG_OP = 'UPDATE' THEN
    IF OLD.status = 'verified' THEN
      IF (NEW.id, NEW.booking_id, NEW.utr_reference, NEW.screenshot_path, NEW.amount,
          NEW.status, NEW.submitted_at, NEW.verified_at)
        IS DISTINCT FROM
         (OLD.id, OLD.booking_id, OLD.utr_reference, OLD.screenshot_path, OLD.amount,
          OLD.status, OLD.submitted_at, OLD.verified_at) THEN
        RAISE EXCEPTION 'A verified payment is immutable except for its admin note.';
      END IF;
      RETURN NEW;
    END IF;
  END IF;

  IF NEW.status <> 'verified' THEN
    RETURN NEW;
  END IF;

  SELECT b.*
  INTO v_booking
  FROM public.bookings AS b
  WHERE b.id = NEW.booking_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The payment booking does not exist.';
  END IF;
  IF v_booking.status = 'cancelled' THEN
    RAISE EXCEPTION 'A payment cannot be verified for a cancelled booking.';
  END IF;
  IF NEW.amount IS DISTINCT FROM v_booking.total_amount THEN
    RAISE EXCEPTION 'The verified payment amount must equal the complete booking total.';
  END IF;
  IF length(trim(coalesce(NEW.utr_reference, ''))) = 0 THEN
    RAISE EXCEPTION 'A payment needs a UTR reference before it can be verified.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM public.payments AS p
    WHERE p.booking_id = NEW.booking_id
      AND p.status = 'verified'
      AND p.id IS DISTINCT FROM NEW.id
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
BEFORE INSERT OR UPDATE OR DELETE
ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.lock_booking_for_payment_verification();

CREATE OR REPLACE FUNCTION public.sync_booking_after_payment_verification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking_id uuid;
BEGIN
  -- The existing admin dashboard can confirm a booking by updating bookings directly;
  -- that workflow does not create a payments row. This trigger only handles verified payment rows.
  IF NEW.status <> 'verified' THEN
    RETURN NULL;
  END IF;
  IF TG_OP = 'UPDATE' THEN
    IF OLD.status = 'verified' THEN
      RETURN NULL;
    END IF;
  END IF;

  UPDATE public.bookings AS b
  SET payment_status = 'paid',
      status = CASE
        WHEN b.status IN ('pending', 'awaiting_payment') THEN 'confirmed'
        ELSE b.status
      END,
      reservation_expires_at = NULL
  WHERE b.id = NEW.booking_id
    AND b.status <> 'cancelled'
  RETURNING b.id INTO v_booking_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'A verified payment cannot confirm a cancelled or missing booking.';
  END IF;

  RETURN NULL;
END;
$$;

ALTER FUNCTION public.sync_booking_after_payment_verification() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.sync_booking_after_payment_verification() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS sync_booking_after_payment_verification ON public.payments;
CREATE TRIGGER sync_booking_after_payment_verification
AFTER INSERT OR UPDATE OF status
ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.sync_booking_after_payment_verification();

CREATE OR REPLACE FUNCTION public.expire_unpaid_booking_reservations()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking_id uuid;
  v_expired_count integer;
  v_row_count integer;
BEGIN
  v_expired_count := 0;
  FOR v_booking_id IN
    SELECT b.id
    FROM public.bookings AS b
    WHERE b.status IN ('pending', 'awaiting_payment')
      AND b.payment_status <> 'paid'
      AND (
        b.payment_status = 'rejected'
        OR b.reservation_expires_at <= now()
        OR EXISTS (
          SELECT 1
          FROM public.payments AS failed_payment
          WHERE failed_payment.booking_id = b.id
            AND failed_payment.status = 'rejected'
        )
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.payments AS p
        WHERE p.booking_id = b.id
          AND p.status = 'verified'
      )
    ORDER BY b.id
    FOR UPDATE OF b SKIP LOCKED
  LOOP
    UPDATE public.bookings AS b
    SET status = 'cancelled',
        payment_status = CASE
          WHEN EXISTS (
            SELECT 1
            FROM public.payments AS failed_payment
            WHERE failed_payment.booking_id = b.id
              AND failed_payment.status = 'rejected'
          ) THEN 'rejected'
          ELSE b.payment_status
        END,
        cancelled_at = coalesce(b.cancelled_at, now()),
        reservation_expires_at = NULL
    WHERE b.id = v_booking_id
      AND b.status IN ('pending', 'awaiting_payment')
      AND b.payment_status <> 'paid'
      AND (
        b.payment_status = 'rejected'
        OR b.reservation_expires_at <= now()
        OR EXISTS (
          SELECT 1
          FROM public.payments AS failed_payment
          WHERE failed_payment.booking_id = b.id
            AND failed_payment.status = 'rejected'
        )
      )
      AND NOT EXISTS (
        SELECT 1
        FROM public.payments AS p
        WHERE p.booking_id = b.id
          AND p.status = 'verified'
      );
    GET DIAGNOSTICS v_row_count = ROW_COUNT;
    v_expired_count := v_expired_count + v_row_count;
  END LOOP;
  RETURN v_expired_count;
END;
$$;

ALTER FUNCTION public.expire_unpaid_booking_reservations() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.expire_unpaid_booking_reservations() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.release_rejected_payment_reservation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  IF NEW.status = 'rejected' THEN
    PERFORM public.expire_unpaid_booking_reservations();
  END IF;
  RETURN NULL;
END;
$$;

ALTER FUNCTION public.release_rejected_payment_reservation() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.release_rejected_payment_reservation() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS release_rejected_payment_reservation ON public.payments;
CREATE TRIGGER release_rejected_payment_reservation
AFTER INSERT OR UPDATE OF status
ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.release_rejected_payment_reservation();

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

  IF NEW.status IN ('cancelled', 'completed', 'confirmed') OR NEW.payment_status = 'paid' THEN
    NEW.reservation_expires_at := NULL;
  ELSIF TG_OP = 'INSERT' THEN
    NEW.reservation_expires_at :=
      now() + make_interval(hours => public.booking_payment_expiry_hours());
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
    NEW.reservation_expires_at :=
      now() + make_interval(hours => public.booking_payment_expiry_hours());
  ELSIF NEW.payment_status = 'rejected' THEN
    NEW.reservation_expires_at := now();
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
      AND v_booking_status IN ('pending', 'awaiting_payment', 'confirmed') THEN
      RAISE EXCEPTION 'Every active live-call reading needs its own appointment slot.';
    END IF;
    RETURN NEW;
  END IF;
  IF v_service_slug IS DISTINCT FROM 'live-call' THEN
    RAISE EXCEPTION 'Only live-call readings can use appointment slots.';
  END IF;

  SELECT s.availability_day_id
  INTO v_day_id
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
  SELECT s.*
  INTO v_slot
  FROM public.appointment_slots AS s
  WHERE s.id = NEW.slot_id
  FOR UPDATE;
  IF NOT FOUND
    OR NOT v_slot.is_open
    OR v_slot.starts_at <= now()
    OR v_slot.ends_at - v_slot.starts_at <> interval '15 minutes'
    OR (v_slot.starts_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_slot_date
    OR (v_slot.ends_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_slot_date THEN
    RAISE EXCEPTION 'The selected live-call slot is not open for this booking date.';
  END IF;
  IF v_booking_status NOT IN ('pending', 'awaiting_payment', 'confirmed') THEN
    RAISE EXCEPTION 'Only active bookings can reserve live-call slots.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.bookings AS b
    WHERE b.id <> NEW.booking_id
      AND b.slot_id = NEW.slot_id
      AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
  ) OR EXISTS (
    SELECT 1
    FROM public.booking_line_items AS li
    JOIN public.bookings AS b ON b.id = li.booking_id
    WHERE b.id <> NEW.booking_id
      AND li.slot_id = NEW.slot_id
      AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
  ) THEN
    RAISE EXCEPTION 'That live-call slot is already reserved.';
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
    IF OLD.status NOT IN ('pending', 'awaiting_payment', 'confirmed')
      AND NEW.status IN ('pending', 'awaiting_payment', 'confirmed')
      AND EXISTS (
        SELECT 1
        FROM public.booking_line_items AS li
        WHERE li.booking_id = NEW.id
      ) THEN
      RAISE EXCEPTION 'A cancelled or completed multi-reading booking cannot be reactivated.';
    END IF;
    IF NEW.slot_id IS NOT DISTINCT FROM OLD.slot_id
      AND NEW.selected_date IS NOT DISTINCT FROM OLD.selected_date
      AND NEW.status IS NOT DISTINCT FROM OLD.status THEN
      RETURN NEW;
    END IF;
  END IF;

  IF NEW.slot_id IS NULL
    OR NEW.status NOT IN ('pending', 'awaiting_payment', 'confirmed') THEN
    RETURN NEW;
  END IF;

  SELECT s.availability_day_id
  INTO v_day_id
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

  SELECT s.*
  INTO v_slot
  FROM public.appointment_slots AS s
  WHERE s.id = NEW.slot_id
  FOR UPDATE;
  IF NOT FOUND
    OR NOT v_slot.is_open
    OR v_slot.starts_at <= now()
    OR v_slot.ends_at - v_slot.starts_at <> interval '15 minutes'
    OR (v_slot.starts_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_available_date
    OR (v_slot.ends_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_available_date THEN
    RAISE EXCEPTION 'The selected live-call slot is no longer available.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.bookings AS b
    WHERE b.id <> NEW.id
      AND b.slot_id = NEW.slot_id
      AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
  ) OR EXISTS (
    SELECT 1
    FROM public.booking_line_items AS li
    JOIN public.bookings AS b ON b.id = li.booking_id
    WHERE b.id <> NEW.id
      AND li.slot_id = NEW.slot_id
      AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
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

CREATE OR REPLACE FUNCTION public.validate_appointment_slot()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_available_date date;
  v_day_is_open boolean;
  v_validate_schedule boolean;
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') THEN
    IF EXISTS (
      SELECT 1
      FROM public.bookings AS b
      WHERE b.slot_id = OLD.id
    ) OR EXISTS (
      SELECT 1
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE li.slot_id = OLD.id
    ) THEN
      RAISE EXCEPTION 'This slot is referenced by a booking and cannot be changed or deleted.';
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF NEW.availability_day_id IS DISTINCT FROM OLD.availability_day_id THEN
      RAISE EXCEPTION 'A slot cannot be moved to another availability date.';
    END IF;
    v_validate_schedule :=
      NEW.starts_at IS DISTINCT FROM OLD.starts_at
      OR NEW.ends_at IS DISTINCT FROM OLD.ends_at
      OR (NEW.is_open AND NOT OLD.is_open);
  ELSE
    v_validate_schedule := true;
  END IF;

  IF v_validate_schedule THEN
    SELECT d.available_date, d.is_open
    INTO v_available_date, v_day_is_open
    FROM public.availability_days AS d
    WHERE d.id = NEW.availability_day_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'The selected availability date does not exist.';
    END IF;
    IF NOT v_day_is_open THEN
      RAISE EXCEPTION 'Slots can only be scheduled on an open availability date.';
    END IF;
    IF NEW.starts_at IS NULL OR NEW.ends_at IS NULL THEN
      RAISE EXCEPTION 'Both slot start and end times are required.';
    END IF;
    IF NEW.starts_at <= now() THEN
      RAISE EXCEPTION 'The slot start time must be in the future.';
    END IF;
    IF NEW.ends_at <= NEW.starts_at THEN
      RAISE EXCEPTION 'The slot end time must be later than its start time.';
    END IF;
    IF NEW.ends_at - NEW.starts_at <> interval '15 minutes' THEN
      RAISE EXCEPTION 'Live-call slots must be 15 minutes long.';
    END IF;
    IF (NEW.starts_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_available_date
      OR (NEW.ends_at AT TIME ZONE 'Asia/Kolkata')::date IS DISTINCT FROM v_available_date THEN
      RAISE EXCEPTION 'Slot start and end times must fall on the selected availability date.';
    END IF;
    IF EXISTS (
      SELECT 1
      FROM public.appointment_slots AS existing
      WHERE existing.availability_day_id = NEW.availability_day_id
        AND existing.id IS DISTINCT FROM NEW.id
        AND existing.starts_at < NEW.ends_at
        AND existing.ends_at > NEW.starts_at
    ) THEN
      RAISE EXCEPTION 'This slot overlaps another slot on the same date.';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION public.validate_appointment_slot() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.validate_appointment_slot() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_available_appointment_slots(p_availability_day_id uuid)
RETURNS TABLE (
  id uuid,
  starts_at timestamptz,
  ends_at timestamptz
)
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
    AND s.is_open = true
    AND d.is_open = true
    AND s.starts_at > now()
    AND s.ends_at - s.starts_at = interval '15 minutes'
    AND (s.starts_at AT TIME ZONE 'Asia/Kolkata')::date = d.available_date
    AND (s.ends_at AT TIME ZONE 'Asia/Kolkata')::date = d.available_date
    AND NOT EXISTS (
      SELECT 1
      FROM public.bookings AS b
      WHERE b.slot_id = s.id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    )
    AND NOT EXISTS (
      SELECT 1
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE li.slot_id = s.id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    )
  ORDER BY s.starts_at;
END;
$$;

ALTER FUNCTION public.get_available_appointment_slots(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_available_appointment_slots(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_available_appointment_slots(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.submit_booking_with_readings(
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_readings jsonb,
  p_addon_ids uuid[],
  p_selected_date date,
  p_policy_acknowledged boolean
)
RETURNS TABLE (
  booking_id uuid,
  reference_id text,
  total_amount numeric,
  payment_status text,
  receipt jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_day public.availability_days%ROWTYPE;
  v_service record;
  v_reading_count integer;
  v_valid_count integer;
  v_active_count integer;
  v_live_call_count integer;
  v_slot_count integer;
  v_unique_slot_count integer;
  v_readings_total numeric(10,2);
  v_addon_total numeric(10,2);
  v_total numeric(10,2);
  v_phone_digits text;
  v_reference text;
  v_booking_id uuid;
  v_topic_ids uuid[];
  v_first_service_id uuid;
  v_first_question text;
  v_first_context text;
  v_legacy_slot_id uuid;
  v_slot_ids uuid[];
  v_receipt_readings jsonb;
  v_receipt_addons jsonb;
  v_receipt jsonb;
BEGIN
  IF length(trim(coalesce(p_customer_name, ''))) < 2 THEN
    RAISE EXCEPTION 'Please provide your full name.';
  END IF;
  IF trim(coalesce(p_customer_email, '')) !~* '^[a-z0-9.!#$%&''*+/=?^_`{|}~-]+@[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' THEN
    RAISE EXCEPTION 'Please provide a valid email address.';
  END IF;
  IF trim(coalesce(p_customer_phone, '')) !~ '^[+]?[0-9() -]+$' THEN
    RAISE EXCEPTION 'Please provide a valid Indian mobile number.';
  END IF;
  v_phone_digits := regexp_replace(coalesce(p_customer_phone, ''), '\D', '', 'g');
  IF v_phone_digits !~ '^[6-9][0-9]{9}$' AND v_phone_digits !~ '^91[6-9][0-9]{9}$' THEN
    RAISE EXCEPTION 'Please provide a valid Indian mobile number.';
  END IF;
  IF left(trim(coalesce(p_customer_phone, '')), 1) = '+'
    AND v_phone_digits !~ '^91[6-9][0-9]{9}$' THEN
    RAISE EXCEPTION 'Please provide a valid Indian mobile number.';
  END IF;
  IF p_policy_acknowledged IS NOT TRUE THEN
    RAISE EXCEPTION 'Booking policies must be acknowledged.';
  END IF;
  IF p_selected_date IS NULL
    OR extract(isodow FROM p_selected_date) NOT IN (6, 7)
    OR p_selected_date < (now() AT TIME ZONE 'Asia/Kolkata')::date THEN
    RAISE EXCEPTION 'Please choose an available Saturday or Sunday.';
  END IF;
  IF p_readings IS NULL OR jsonb_typeof(p_readings) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Choose at least one guidance topic and reading format.';
  END IF;

  SELECT count(*) INTO v_reading_count
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text);
  IF v_reading_count = 0 THEN
    RAISE EXCEPTION 'Choose at least one guidance topic and reading format.';
  END IF;
  IF EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text)
    WHERE r.topic_id IS NULL
      OR r.service_id IS NULL
      OR length(trim(coalesce(r.question, ''))) < 5
  ) THEN
    RAISE EXCEPTION 'Every reading needs a topic, format, and question of at least five characters.';
  END IF;
  IF v_reading_count <> (
    SELECT count(DISTINCT r.topic_id)
    FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text)
  ) THEN
    RAISE EXCEPTION 'Each guidance topic can only be included once per booking.';
  END IF;

  PERFORM t.id
  FROM public.guidance_topics AS t
  JOIN jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text)
    ON r.topic_id = t.id
  FOR SHARE OF t;
  PERFORM s.id
  FROM public.services AS s
  JOIN jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text)
    ON r.service_id = s.id
  FOR SHARE OF s;
  PERFORM a.id
  FROM public.addons AS a
  WHERE a.id = ANY(coalesce(p_addon_ids, '{}'::uuid[]))
  FOR SHARE OF a;

  SELECT count(*) INTO v_valid_count
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text)
  JOIN public.guidance_topics AS t ON t.id = r.topic_id AND t.enabled = true;
  IF v_valid_count <> v_reading_count THEN
    RAISE EXCEPTION 'One or more selected guidance topics are unavailable.';
  END IF;
  SELECT count(*) INTO v_valid_count
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text)
  JOIN public.services AS s ON s.id = r.service_id AND s.enabled = true;
  IF v_valid_count <> v_reading_count THEN
    RAISE EXCEPTION 'One or more selected reading formats are unavailable.';
  END IF;

  SELECT coalesce(sum(s.price), 0) INTO v_readings_total
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text)
  JOIN public.services AS s ON s.id = r.service_id AND s.enabled = true;

  IF coalesce(array_length(p_addon_ids, 1), 0) <> (
    SELECT count(*)
    FROM public.addons AS a
    WHERE a.enabled = true AND a.id = ANY(coalesce(p_addon_ids, '{}'::uuid[]))
  ) THEN
    RAISE EXCEPTION 'One or more selected add-ons are unavailable.';
  END IF;
  SELECT coalesce(sum(a.price), 0) INTO v_addon_total
  FROM public.addons AS a
  WHERE a.enabled = true AND a.id = ANY(coalesce(p_addon_ids, '{}'::uuid[]));
  v_total := v_readings_total + v_addon_total;

  SELECT count(*) INTO v_live_call_count
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text, slot_id uuid)
  JOIN public.services AS s ON s.id = r.service_id
  WHERE s.slug = 'live-call';

  SELECT count(r.slot_id), count(DISTINCT r.slot_id)
  INTO v_slot_count, v_unique_slot_count
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text, slot_id uuid);
  IF v_slot_count <> v_live_call_count
    OR v_slot_count <> v_unique_slot_count
    OR EXISTS (
      SELECT 1
      FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text, slot_id uuid)
      JOIN public.services AS s ON s.id = r.service_id
      WHERE (s.slug = 'live-call' AND r.slot_id IS NULL)
        OR (s.slug <> 'live-call' AND r.slot_id IS NOT NULL)
    ) THEN
    RAISE EXCEPTION 'Choose one unique appointment slot for every live-call reading, and no slots for other formats.';
  END IF;

  SELECT array_agg(r.slot_id ORDER BY r.slot_id)
  INTO v_slot_ids
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text, slot_id uuid)
  WHERE r.slot_id IS NOT NULL;

  SELECT array_agg((r.value ->> 'topic_id')::uuid ORDER BY r.ordinality)
  INTO v_topic_ids
  FROM jsonb_array_elements(p_readings) WITH ORDINALITY AS r(value, ordinality);
  v_first_service_id := (p_readings -> 0 ->> 'service_id')::uuid;
  v_first_question := trim(p_readings -> 0 ->> 'question');
  v_first_context := nullif(trim(p_readings -> 0 ->> 'additional_context'), '');

  SELECT r.slot_id INTO v_legacy_slot_id
  FROM jsonb_array_elements(p_readings) WITH ORDINALITY AS input(value, ordinality)
  CROSS JOIN LATERAL jsonb_to_record(input.value) AS r(
    topic_id uuid,
    service_id uuid,
    question text,
    additional_context text,
    slot_id uuid
  )
  JOIN public.services AS s ON s.id = r.service_id
  WHERE s.slug = 'live-call'
  ORDER BY input.ordinality
  LIMIT 1;

  PERFORM public.expire_unpaid_booking_reservations();

  SELECT * INTO v_day
  FROM public.availability_days
  WHERE available_date = p_selected_date AND is_open = true
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'That date is not currently open for bookings.';
  END IF;

  IF v_live_call_count > 0 THEN
    PERFORM s.id
    FROM public.appointment_slots AS s
    WHERE s.id = ANY(v_slot_ids)
    ORDER BY s.id
    FOR UPDATE OF s;

    SELECT count(*) INTO v_valid_count
    FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text, slot_id uuid)
    JOIN public.services AS service ON service.id = r.service_id AND service.slug = 'live-call'
    JOIN public.appointment_slots AS slot
      ON slot.id = r.slot_id
      AND slot.availability_day_id = v_day.id
      AND slot.is_open = true
      AND slot.starts_at > now()
      AND slot.ends_at - slot.starts_at = interval '15 minutes'
      AND (slot.starts_at AT TIME ZONE 'Asia/Kolkata')::date = p_selected_date
      AND (slot.ends_at AT TIME ZONE 'Asia/Kolkata')::date = p_selected_date;
    IF v_valid_count <> v_live_call_count THEN
      RAISE EXCEPTION 'One or more selected live-call slots are no longer available for that date.';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.bookings AS b
      WHERE b.slot_id = ANY(v_slot_ids)
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    ) OR EXISTS (
      SELECT 1
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE li.slot_id = ANY(v_slot_ids)
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    ) THEN
      RAISE EXCEPTION 'One or more selected live-call slots are already reserved.';
    END IF;
  END IF;

  FOR v_service IN
    SELECT s.id, s.slug, count(*)::integer AS requested_count
    FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid, service_id uuid, question text, additional_context text)
    JOIN public.services AS s ON s.id = r.service_id AND s.enabled = true
    GROUP BY s.id, s.slug
  LOOP
    IF v_service.slug IN ('text-reading', 'voice-note', 'detailed-voice') THEN
      SELECT count(*) INTO v_active_count
      FROM public.bookings AS b
      WHERE b.selected_date = p_selected_date
        AND b.service_id = v_service.id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
        AND NOT EXISTS (
          SELECT 1 FROM public.booking_line_items AS li WHERE li.booking_id = b.id
        );

      SELECT v_active_count + count(li.id) INTO v_active_count
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE b.selected_date = p_selected_date
        AND li.service_id = v_service.id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed');

      IF (v_service.slug = 'text-reading' AND v_active_count + v_service.requested_count > v_day.written_capacity)
        OR (v_service.slug = 'voice-note' AND v_active_count + v_service.requested_count > v_day.voice_capacity)
        OR (v_service.slug = 'detailed-voice' AND v_active_count + v_service.requested_count > v_day.detailed_voice_capacity) THEN
        RAISE EXCEPTION 'Reading capacity for % is full on that date.', v_service.slug;
      END IF;
    END IF;
  END LOOP;

  v_reference := 'TRH-' || upper(substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 6));
  INSERT INTO public.bookings (
    reference_id, customer_name, customer_email, customer_phone, topic_ids,
    service_id, addon_ids, question, additional_context, selected_date, slot_id,
    total_amount, policy_acknowledged
  )
  VALUES (
    v_reference, trim(p_customer_name), lower(trim(p_customer_email)), trim(p_customer_phone),
    v_topic_ids, v_first_service_id, coalesce(p_addon_ids, '{}'::uuid[]),
    v_first_question, v_first_context, p_selected_date, v_legacy_slot_id, v_total, true
  )
  RETURNING id INTO v_booking_id;

  INSERT INTO public.booking_line_items (
    booking_id, topic_id, service_id, reading_order, price_at_booking,
    question, additional_context, slot_id
  )
  SELECT
    v_booking_id, r.topic_id, r.service_id, input.ordinality::integer, s.price,
    trim(r.question), nullif(trim(r.additional_context), ''), r.slot_id
  FROM jsonb_array_elements(p_readings) WITH ORDINALITY AS input(value, ordinality)
  CROSS JOIN LATERAL jsonb_to_record(input.value) AS r(
    topic_id uuid,
    service_id uuid,
    question text,
    additional_context text,
    slot_id uuid
  )
  JOIN public.services AS s ON s.id = r.service_id AND s.enabled = true;

  SELECT coalesce(
    jsonb_agg(jsonb_build_object(
      'topic_name', t.name,
      'format_name', service.name,
      'price', li.price_at_booking,
      'slot_starts_at', slot.starts_at,
      'slot_ends_at', slot.ends_at
    ) ORDER BY li.reading_order),
    '[]'::jsonb
  )
  INTO v_receipt_readings
  FROM public.booking_line_items AS li
  JOIN public.guidance_topics AS t ON t.id = li.topic_id
  JOIN public.services AS service ON service.id = li.service_id
  LEFT JOIN public.appointment_slots AS slot ON slot.id = li.slot_id
  WHERE li.booking_id = v_booking_id;

  SELECT coalesce(
    jsonb_agg(jsonb_build_object('name', a.name, 'price', a.price) ORDER BY a.sort_order),
    '[]'::jsonb
  )
  INTO v_receipt_addons
  FROM public.addons AS a
  WHERE a.enabled = true
    AND a.id = ANY(coalesce(p_addon_ids, '{}'::uuid[]));

  v_receipt := jsonb_build_object(
    'selected_date', p_selected_date,
    'readings', v_receipt_readings,
    'addons', v_receipt_addons
  );
  RETURN QUERY SELECT v_booking_id, v_reference, v_total, 'unpaid'::text, v_receipt;
END;
$$;

ALTER FUNCTION public.submit_booking_with_readings(text, text, text, jsonb, uuid[], date, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.submit_booking_with_readings(text, text, text, jsonb, uuid[], date, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_booking_with_readings(text, text, text, jsonb, uuid[], date, boolean) TO anon, authenticated;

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
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_service public.services%ROWTYPE;
  v_day public.availability_days%ROWTYPE;
  v_slot public.appointment_slots%ROWTYPE;
  v_total numeric(10,2);
  v_addon_total numeric(10,2);
  v_active_count integer;
  v_valid_count integer;
  v_reference text;
  v_booking_id uuid;
  v_phone_digits text;
BEGIN
  PERFORM public.expire_unpaid_booking_reservations();

  IF length(trim(coalesce(p_customer_name, ''))) < 2 THEN
    RAISE EXCEPTION 'Please provide your full name.';
  END IF;
  IF trim(coalesce(p_customer_email, '')) !~* '^[a-z0-9.!#$%&''*+/=?^_`{|}~-]+@[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' THEN
    RAISE EXCEPTION 'Please provide a valid email address.';
  END IF;
  IF trim(coalesce(p_customer_phone, '')) !~ '^[+]?[0-9() -]+$' THEN
    RAISE EXCEPTION 'Please provide a valid Indian mobile number.';
  END IF;
  v_phone_digits := regexp_replace(coalesce(p_customer_phone, ''), '\D', '', 'g');
  IF v_phone_digits !~ '^[6-9][0-9]{9}$' AND v_phone_digits !~ '^91[6-9][0-9]{9}$' THEN
    RAISE EXCEPTION 'Please provide a valid Indian mobile number.';
  END IF;
  IF left(trim(coalesce(p_customer_phone, '')), 1) = '+'
    AND v_phone_digits !~ '^91[6-9][0-9]{9}$' THEN
    RAISE EXCEPTION 'Please provide a valid Indian mobile number.';
  END IF;
  IF coalesce(array_length(p_topic_ids, 1), 0) = 0 THEN
    RAISE EXCEPTION 'Choose at least one guidance topic.';
  END IF;
  IF length(trim(coalesce(p_question, ''))) < 5 THEN
    RAISE EXCEPTION 'Please provide a little more detail about your question.';
  END IF;
  IF p_policy_acknowledged IS NOT TRUE THEN
    RAISE EXCEPTION 'Booking policies must be acknowledged.';
  END IF;
  IF p_selected_date IS NULL
    OR extract(isodow FROM p_selected_date) NOT IN (6, 7)
    OR p_selected_date < (now() AT TIME ZONE 'Asia/Kolkata')::date THEN
    RAISE EXCEPTION 'Please choose an available Saturday or Sunday.';
  END IF;

  PERFORM t.id
  FROM public.guidance_topics AS t
  WHERE t.id = ANY(p_topic_ids)
  FOR SHARE OF t;
  SELECT count(*) INTO v_valid_count
  FROM public.guidance_topics AS t
  WHERE t.enabled = true
    AND t.id = ANY(p_topic_ids);
  IF v_valid_count <> array_length(p_topic_ids, 1) THEN
    RAISE EXCEPTION 'One or more selected guidance topics are unavailable.';
  END IF;

  SELECT * INTO v_service
  FROM public.services
  WHERE id = p_service_id AND enabled = true
  FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Selected reading format is unavailable'; END IF;

  SELECT * INTO v_day
  FROM public.availability_days
  WHERE available_date = p_selected_date AND is_open = true
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'That date is not currently open for bookings'; END IF;

  PERFORM a.id
  FROM public.addons AS a
  WHERE a.id = ANY(coalesce(p_addon_ids, '{}'::uuid[]))
  FOR SHARE OF a;
  SELECT coalesce(sum(price), 0) INTO v_addon_total
  FROM public.addons
  WHERE enabled = true AND id = ANY(coalesce(p_addon_ids, '{}'::uuid[]));
  IF coalesce(array_length(p_addon_ids, 1), 0) <> (
    SELECT count(*)
    FROM public.addons
    WHERE enabled = true AND id = ANY(coalesce(p_addon_ids, '{}'::uuid[]))
  ) THEN
    RAISE EXCEPTION 'One or more selected add-ons are unavailable';
  END IF;
  v_total := v_service.price + v_addon_total;

  IF v_service.slug = 'live-call' THEN
    IF p_slot_id IS NULL THEN RAISE EXCEPTION 'Please choose a live-call time'; END IF;
    -- Keep day-then-slot lock ordering consistent with the multi-reading and admin RPCs.
    SELECT * INTO v_slot
    FROM public.appointment_slots
    WHERE id = p_slot_id
      AND availability_day_id = v_day.id
      AND is_open = true
      AND starts_at > now()
      AND ends_at - starts_at = interval '15 minutes'
      AND (starts_at AT TIME ZONE 'Asia/Kolkata')::date = p_selected_date
      AND (ends_at AT TIME ZONE 'Asia/Kolkata')::date = p_selected_date
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'That live-call slot is no longer available'; END IF;
    IF EXISTS (
      SELECT 1
      FROM public.bookings AS b
      WHERE b.slot_id = p_slot_id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    ) OR EXISTS (
      SELECT 1
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE li.slot_id = p_slot_id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    ) THEN
      RAISE EXCEPTION 'That live-call slot is no longer available';
    END IF;
  ELSE
    SELECT (
      SELECT count(*)
      FROM public.bookings AS b
      WHERE b.selected_date = p_selected_date
        AND b.service_id = p_service_id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
        AND NOT EXISTS (
          SELECT 1
          FROM public.booking_line_items AS li
          WHERE li.booking_id = b.id
        )
    ) + (
      SELECT count(*)
      FROM public.booking_line_items AS li
      JOIN public.bookings AS b ON b.id = li.booking_id
      WHERE b.selected_date = p_selected_date
        AND li.service_id = p_service_id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    ) INTO v_active_count;
    IF v_service.slug = 'text-reading' AND v_active_count >= v_day.written_capacity THEN RAISE EXCEPTION 'Written reading capacity is full for that date'; END IF;
    IF v_service.slug = 'voice-note' AND v_active_count >= v_day.voice_capacity THEN RAISE EXCEPTION 'Voice-note capacity is full for that date'; END IF;
    IF v_service.slug = 'detailed-voice' AND v_active_count >= v_day.detailed_voice_capacity THEN RAISE EXCEPTION 'Detailed voice capacity is full for that date'; END IF;
    IF p_slot_id IS NOT NULL THEN RAISE EXCEPTION 'This reading format does not use a call slot'; END IF;
  END IF;

  v_reference := 'TRH-' || upper(substr(replace(pg_catalog.gen_random_uuid()::text, '-', ''), 1, 6));
  INSERT INTO public.bookings (
    reference_id, customer_name, customer_email, customer_phone, topic_ids,
    service_id, addon_ids, question, additional_context, selected_date, slot_id,
    total_amount, policy_acknowledged
  )
  VALUES (
    v_reference, trim(p_customer_name), lower(trim(p_customer_email)), trim(p_customer_phone),
    coalesce(p_topic_ids, '{}'::uuid[]), p_service_id, coalesce(p_addon_ids, '{}'::uuid[]),
    trim(p_question), nullif(trim(p_additional_context), ''), p_selected_date,
    p_slot_id, v_total, true
  )
  RETURNING id INTO v_booking_id;

  RETURN QUERY SELECT v_booking_id, v_reference, v_total;
END;
$$;

ALTER FUNCTION public.submit_booking(text, text, text, uuid[], uuid, uuid[], text, text, date, uuid, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.submit_booking(text, text, text, uuid[], uuid, uuid[], text, text, date, uuid, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_booking(text, text, text, uuid[], uuid, uuid[], text, text, date, uuid, boolean) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_update_appointment_slot(
  p_slot_id uuid,
  p_starts_at timestamptz,
  p_ends_at timestamptz,
  p_is_open boolean
)
RETURNS public.appointment_slots
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_day_id uuid;
  v_slot public.appointment_slots%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_taroha_admin() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Administrator access is required.';
  END IF;

  PERFORM public.expire_unpaid_booking_reservations();

  SELECT s.availability_day_id INTO v_day_id
  FROM public.appointment_slots AS s
  WHERE s.id = p_slot_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The selected slot no longer exists.';
  END IF;

  PERFORM 1
  FROM public.availability_days AS d
  WHERE d.id = v_day_id
  FOR UPDATE;
  SELECT s.* INTO v_slot
  FROM public.appointment_slots AS s
  WHERE s.id = p_slot_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The selected slot no longer exists.';
  END IF;

  UPDATE public.appointment_slots
  SET starts_at = p_starts_at,
      ends_at = p_ends_at,
      is_open = p_is_open
  WHERE id = p_slot_id
  RETURNING * INTO v_slot;
  RETURN v_slot;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_delete_appointment_slot(p_slot_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_day_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_taroha_admin() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Administrator access is required.';
  END IF;

  PERFORM public.expire_unpaid_booking_reservations();

  SELECT s.availability_day_id INTO v_day_id
  FROM public.appointment_slots AS s
  WHERE s.id = p_slot_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The selected slot no longer exists.';
  END IF;

  PERFORM 1
  FROM public.availability_days AS d
  WHERE d.id = v_day_id
  FOR UPDATE;
  PERFORM 1
  FROM public.appointment_slots AS s
  WHERE s.id = p_slot_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The selected slot no longer exists.';
  END IF;

  DELETE FROM public.appointment_slots WHERE id = p_slot_id;
END;
$$;

ALTER FUNCTION public.admin_update_appointment_slot(uuid, timestamptz, timestamptz, boolean) OWNER TO postgres;
ALTER FUNCTION public.admin_delete_appointment_slot(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.admin_update_appointment_slot(uuid, timestamptz, timestamptz, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.admin_delete_appointment_slot(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_update_appointment_slot(uuid, timestamptz, timestamptz, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_delete_appointment_slot(uuid) TO authenticated;

UPDATE public.services
SET duration_minutes = 15
WHERE slug = 'live-call';

UPDATE public.website_content AS content
SET value = jsonb_set(
  content.value,
  '{items}',
  (
    SELECT coalesce(
      jsonb_agg(
        CASE
          WHEN item.value = '"Live call sessions last 10 minutes."'::jsonb
            THEN '"Live call sessions last 15 minutes."'::jsonb
          ELSE item.value
        END
        ORDER BY item.ordinality
      ),
      '[]'::jsonb
    )
    FROM jsonb_array_elements(content.value -> 'items') WITH ORDINALITY AS item(value, ordinality)
  ),
  false
)
WHERE content.key = 'policies'
  AND jsonb_typeof(content.value -> 'items') = 'array';
