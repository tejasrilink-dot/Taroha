/*
  Track explicit approval-email and payment-link delivery attempts.
  This migration is prepared locally only; apply it through the reviewed
  Supabase deployment process. It does not modify existing booking/payment rows.
*/

ALTER TABLE public.workflow_email_events
  DROP CONSTRAINT IF EXISTS workflow_email_events_event_type_check,
  DROP CONSTRAINT IF EXISTS workflow_email_events_status_check;

ALTER TABLE public.workflow_email_events
  ADD COLUMN IF NOT EXISTS action_request_id uuid;

ALTER TABLE public.workflow_email_events
  ADD CONSTRAINT workflow_email_events_event_type_check
    CHECK (event_type IN (
      'request_received', 'request_approved', 'request_rejected',
      'payment_submitted', 'payment_rejected', 'payment_verified', 'payment_link'
    )),
  ADD CONSTRAINT workflow_email_events_status_check
    CHECK (status IN ('pending', 'sent', 'failed', 'uncertain'));

CREATE UNIQUE INDEX IF NOT EXISTS workflow_email_events_action_request_idx
  ON public.workflow_email_events(action_request_id)
  WHERE action_request_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.claim_workflow_email_attempt(
  p_booking_id uuid,
  p_event_type text,
  p_request_id uuid,
  p_allow_resend boolean DEFAULT false,
  p_payment_id uuid DEFAULT NULL
)
RETURNS TABLE (
  claimed boolean,
  event_id uuid,
  status text,
  last_error text,
  delivered_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
  v_event public.workflow_email_events%ROWTYPE;
BEGIN
  IF p_event_type NOT IN ('request_approved', 'request_rejected', 'payment_link', 'payment_verified') OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'The delivery request is invalid.';
  END IF;

  SELECT b.* INTO v_booking
  FROM public.bookings AS b
  WHERE b.id = p_booking_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The booking could not be found.';
  END IF;
  IF p_event_type = 'request_approved' AND v_booking.status NOT IN (
    'awaiting_payment', 'payment_submitted', 'confirmed', 'completed'
  ) THEN
    RAISE EXCEPTION 'Approve the booking before sending its approval email.';
  END IF;
  IF p_event_type = 'request_rejected' AND v_booking.status <> 'rejected' THEN
    RAISE EXCEPTION 'The booking request must be declined before sending its update.';
  END IF;
  IF p_event_type = 'payment_link' AND v_booking.status <> 'awaiting_payment' THEN
    RAISE EXCEPTION 'A payment link is available only for a booking awaiting payment.';
  END IF;
  IF p_event_type = 'payment_verified' AND (p_payment_id IS NULL OR v_booking.payment_status <> 'paid') THEN
    RAISE EXCEPTION 'Payment must be verified before sending its confirmation.';
  END IF;

  SELECT e.* INTO v_event
  FROM public.workflow_email_events AS e
  WHERE e.action_request_id = p_request_id
  LIMIT 1;
  IF FOUND THEN
    claimed := false;
    event_id := v_event.id;
    status := v_event.status;
    last_error := v_event.last_error;
    delivered_at := v_event.delivered_at;
    RETURN NEXT;
    RETURN;
  END IF;

  SELECT e.* INTO v_event
  FROM public.workflow_email_events AS e
  WHERE e.booking_id = p_booking_id AND e.event_type = p_event_type
    AND (p_payment_id IS NULL OR e.payment_id = p_payment_id)
  ORDER BY e.created_at DESC, e.id DESC
  LIMIT 1
  FOR UPDATE;

  IF FOUND AND v_event.status = 'pending' AND v_event.action_request_id IS NOT NULL THEN
    IF v_event.created_at < now() - interval '5 minutes' THEN
      UPDATE public.workflow_email_events AS e
      SET status = 'uncertain',
          last_error = 'Delivery status is unknown because the previous attempt stopped before its result was recorded.'
      WHERE e.id = v_event.id;
      v_event.status := 'uncertain';
      v_event.last_error := 'Delivery status is unknown because the previous attempt stopped before its result was recorded.';
    END IF;
  END IF;

  IF FOUND AND v_event.status = 'pending' AND v_event.action_request_id IS NULL THEN
    UPDATE public.workflow_email_events AS e
    SET action_request_id = p_request_id
    WHERE e.id = v_event.id
    RETURNING e.* INTO v_event;
    claimed := true;
  ELSIF FOUND AND v_event.status = 'pending' THEN
    claimed := false;
  ELSIF FOUND AND v_event.status = 'uncertain' AND NOT p_allow_resend THEN
    claimed := false;
  ELSIF FOUND AND v_event.status = 'sent' AND NOT p_allow_resend THEN
    claimed := false;
  ELSE
    INSERT INTO public.workflow_email_events (
      booking_id, payment_id, event_type, status, action_request_id
    ) VALUES (
      p_booking_id, p_payment_id, p_event_type, 'pending', p_request_id
    )
    RETURNING * INTO v_event;
    claimed := true;
  END IF;

  event_id := v_event.id;
  status := v_event.status;
  last_error := v_event.last_error;
  delivered_at := v_event.delivered_at;
  RETURN NEXT;
END;
$$;

ALTER FUNCTION public.claim_workflow_email_attempt(uuid, text, uuid, boolean, uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.claim_workflow_email_attempt(uuid, text, uuid, boolean, uuid)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_workflow_email_attempt(uuid, text, uuid, boolean, uuid)
  TO service_role;
