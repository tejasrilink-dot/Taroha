-- Manual repair for an already-applied migration.
-- Replaces only the two booking RPC definitions and reapplies their existing ownership/grants.
BEGIN;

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

COMMIT;
