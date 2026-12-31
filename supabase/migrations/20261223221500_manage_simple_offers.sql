BEGIN;

CREATE TABLE public.offer_campaign (
  id smallint PRIMARY KEY CHECK (id = 1),
  coupon_code text NOT NULL DEFAULT '',
  discount_percentage integer NOT NULL DEFAULT 10
    CHECK (discount_percentage BETWEEN 1 AND 99),
  is_active boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (coupon_code = upper(trim(coupon_code))),
  CHECK (length(coupon_code) <= 40),
  CHECK (NOT is_active OR coupon_code <> '')
);

INSERT INTO public.offer_campaign (id)
VALUES (1)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.bookings
  ADD COLUMN original_total_amount numeric(10,2) NOT NULL DEFAULT 0
    CHECK (original_total_amount >= 0),
  ADD COLUMN discount_amount numeric(10,2) NOT NULL DEFAULT 0
    CHECK (discount_amount >= 0),
  ADD COLUMN offer_code text;

UPDATE public.bookings
SET original_total_amount = total_amount;

CREATE OR REPLACE FUNCTION public.set_booking_original_total()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.original_total_amount := NEW.total_amount;
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.set_booking_original_total() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS set_booking_original_total ON public.bookings;
CREATE TRIGGER set_booking_original_total
BEFORE INSERT ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.set_booking_original_total();

CREATE TABLE public.offer_redemptions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  booking_id uuid NOT NULL UNIQUE REFERENCES public.bookings(id),
  payment_id uuid NOT NULL UNIQUE REFERENCES public.payments(id),
  customer_email text NOT NULL,
  redeemed_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX offer_redemptions_customer_email_unique
  ON public.offer_redemptions (lower(customer_email));

ALTER TABLE public.offer_campaign ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.offer_redemptions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.offer_campaign, public.offer_redemptions FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE ON public.offer_campaign TO service_role;
GRANT SELECT, INSERT ON public.offer_redemptions TO service_role;

CREATE OR REPLACE FUNCTION public.quote_booking_offer(
  p_coupon_code text,
  p_customer_email text,
  p_readings jsonb,
  p_addon_ids uuid[] DEFAULT '{}'::uuid[]
)
RETURNS TABLE (
  original_amount numeric,
  discount_amount numeric,
  final_amount numeric,
  coupon_code text,
  discount_percentage integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_campaign public.offer_campaign%ROWTYPE;
  v_email text;
  v_original numeric(10,2);
  v_eligible numeric(10,2);
  v_redeemed_count integer;
BEGIN
  v_email := lower(trim(coalesce(p_customer_email, '')));
  IF v_email !~* '^[a-z0-9.!#$%&''*+/=?^_`{|}~-]+@[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' THEN
    RAISE EXCEPTION 'Enter a valid email address before applying a coupon.';
  END IF;
  IF length(trim(coalesce(p_coupon_code, ''))) = 0 OR length(trim(p_coupon_code)) > 40 THEN
    RAISE EXCEPTION 'Enter a valid coupon code.';
  END IF;
  SELECT campaign.* INTO v_campaign
  FROM public.offer_campaign AS campaign
  WHERE campaign.id = 1;
  IF NOT FOUND OR NOT v_campaign.is_active
    OR v_campaign.coupon_code <> upper(trim(p_coupon_code)) THEN
    RAISE EXCEPTION 'This coupon code is not active or valid.';
  END IF;

  SELECT count(*) INTO v_redeemed_count
  FROM public.offer_redemptions;
  IF v_redeemed_count >= 20 THEN
    RAISE EXCEPTION 'This offer has reached its 20-customer limit.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.offer_redemptions AS redemption
    WHERE lower(redemption.customer_email) = v_email
  ) THEN
    RAISE EXCEPTION 'This customer has already redeemed the offer.';
  END IF;
  IF p_readings IS NULL OR jsonb_typeof(p_readings) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Choose a reading before applying this coupon.';
  END IF;

  SELECT
    coalesce(sum(service.price), 0),
    coalesce(sum(service.price) FILTER (WHERE service.slug IN ('detailed-voice', 'live-call')), 0)
  INTO v_original, v_eligible
  FROM jsonb_to_recordset(p_readings) AS reading(service_id uuid)
  JOIN public.services AS service ON service.id = reading.service_id;

  SELECT v_original + coalesce(sum(addon.price), 0)
  INTO v_original
  FROM public.addons AS addon
  WHERE addon.id = ANY(coalesce(p_addon_ids, '{}'::uuid[]))
    AND addon.enabled = true;

  IF v_eligible <= 0 THEN
    RAISE EXCEPTION 'This coupon is only valid for Detailed Voice Reading and Live Call Session.';
  END IF;

  original_amount := v_original;
  discount_amount := round(v_eligible * v_campaign.discount_percentage / 100.0, 2);
  final_amount := round(v_original - discount_amount, 2);
  coupon_code := v_campaign.coupon_code;
  discount_percentage := v_campaign.discount_percentage;
  RETURN NEXT;
END;
$$;

ALTER FUNCTION public.quote_booking_offer(text, text, jsonb, uuid[]) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.quote_booking_offer(text, text, jsonb, uuid[]) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.quote_booking_offer(text, text, jsonb, uuid[]) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.apply_booking_offer(
  p_booking_id uuid,
  p_coupon_code text
)
RETURNS TABLE (
  original_amount numeric,
  discount_amount numeric,
  final_amount numeric,
  coupon_code text,
  discount_percentage integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
  v_readings jsonb;
  v_quote record;
BEGIN
  SELECT booking.* INTO v_booking
  FROM public.bookings AS booking
  WHERE booking.id = p_booking_id
  FOR UPDATE;
  IF NOT FOUND OR v_booking.status NOT IN ('pending', 'pending_approval')
    OR v_booking.payment_status <> 'unpaid' THEN
    RAISE EXCEPTION 'This booking is no longer eligible for an offer.';
  END IF;
  IF v_booking.offer_code IS NOT NULL THEN
    RAISE EXCEPTION 'A coupon has already been applied to this booking.';
  END IF;

  SELECT coalesce(
    jsonb_agg(jsonb_build_object('service_id', item.service_id) ORDER BY item.reading_order),
    '[]'::jsonb
  )
  INTO v_readings
  FROM public.booking_line_items AS item
  WHERE item.booking_id = p_booking_id;

  IF jsonb_array_length(v_readings) = 0 THEN
    v_readings := jsonb_build_array(jsonb_build_object('service_id', v_booking.service_id));
  END IF;

  SELECT * INTO v_quote
  FROM public.quote_booking_offer(
    p_coupon_code,
    v_booking.customer_email,
    v_readings,
    v_booking.addon_ids
  );

  IF v_quote.original_amount IS DISTINCT FROM v_booking.total_amount THEN
    RAISE EXCEPTION 'The booking total changed. Refresh and try again.';
  END IF;
  original_amount := v_quote.original_amount;
  discount_amount := v_quote.discount_amount;
  final_amount := v_quote.final_amount;
  coupon_code := v_quote.coupon_code;
  discount_percentage := v_quote.discount_percentage;
  UPDATE public.bookings
  SET original_total_amount = original_amount,
      discount_amount = v_quote.discount_amount,
      offer_code = v_quote.coupon_code,
      total_amount = v_quote.final_amount
  WHERE id = p_booking_id;
  RETURN NEXT;
END;
$$;

ALTER FUNCTION public.apply_booking_offer(uuid, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.apply_booking_offer(uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.submit_booking_with_offer(
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_readings jsonb,
  p_addon_ids uuid[],
  p_selected_date date,
  p_policy_acknowledged boolean,
  p_coupon_code text DEFAULT NULL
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
  v_booking record;
  v_offer record;
  v_receipt jsonb;
BEGIN
  SELECT * INTO v_booking
  FROM public.submit_booking_with_readings(
    p_customer_name,
    p_customer_email,
    p_customer_phone,
    p_readings,
    p_addon_ids,
    p_selected_date,
    p_policy_acknowledged
  );

  IF length(trim(coalesce(p_coupon_code, ''))) > 0 THEN
    SELECT * INTO v_offer
    FROM public.apply_booking_offer(v_booking.booking_id, p_coupon_code);
    v_receipt := v_booking.receipt || jsonb_build_object(
      'original_total_amount', v_offer.original_amount,
      'discount_amount', v_offer.discount_amount,
      'offer_code', v_offer.coupon_code,
      'discount_percentage', v_offer.discount_percentage
    );
    RETURN QUERY SELECT v_booking.booking_id, v_booking.reference_id,
      v_offer.final_amount, v_booking.payment_status, v_receipt;
  ELSE
    v_receipt := v_booking.receipt || jsonb_build_object(
      'original_total_amount', v_booking.total_amount,
      'discount_amount', 0,
      'offer_code', NULL,
      'discount_percentage', NULL
    );
    RETURN QUERY SELECT v_booking.booking_id, v_booking.reference_id,
      v_booking.total_amount, v_booking.payment_status, v_receipt;
  END IF;
END;
$$;

ALTER FUNCTION public.submit_booking_with_offer(text, text, text, jsonb, uuid[], date, boolean, text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.submit_booking_with_offer(text, text, text, jsonb, uuid[], date, boolean, text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.submit_booking_with_offer(text, text, text, jsonb, uuid[], date, boolean, text) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.record_offer_redemption_on_verified_payment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
  v_redemption_count integer;
BEGIN
  IF NEW.status <> 'verified'
    OR (TG_OP = 'UPDATE' AND OLD.status = 'verified') THEN
    RETURN NEW;
  END IF;

  SELECT booking.* INTO v_booking
  FROM public.bookings AS booking
  WHERE booking.id = NEW.booking_id
  FOR UPDATE;
  IF NOT FOUND OR v_booking.offer_code IS NULL OR v_booking.discount_amount <= 0 THEN
    RETURN NEW;
  END IF;

  PERFORM campaign.id
  FROM public.offer_campaign AS campaign
  WHERE campaign.id = 1
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The offer campaign could not be checked.';
  END IF;
  SELECT count(*) INTO v_redemption_count
  FROM public.offer_redemptions;
  IF v_redemption_count >= 20 THEN
    RAISE EXCEPTION 'This offer has reached its 20-customer limit; this payment cannot be verified with the discount.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.offer_redemptions AS redemption
    WHERE lower(redemption.customer_email) = lower(v_booking.customer_email)
  ) THEN
    RAISE EXCEPTION 'This customer has already redeemed the offer.';
  END IF;

  INSERT INTO public.offer_redemptions (booking_id, payment_id, customer_email)
  VALUES (v_booking.id, NEW.id, lower(v_booking.customer_email));
  RETURN NEW;
END;
$$;

ALTER FUNCTION public.record_offer_redemption_on_verified_payment() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_offer_redemption_on_verified_payment() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS record_offer_redemption_on_verified_payment ON public.payments;
CREATE TRIGGER record_offer_redemption_on_verified_payment
BEFORE INSERT OR UPDATE OF status ON public.payments
FOR EACH ROW EXECUTE FUNCTION public.record_offer_redemption_on_verified_payment();

COMMIT;
