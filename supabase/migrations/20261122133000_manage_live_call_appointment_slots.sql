/*
  Phase 4: live-call appointment slot management.

  This migration is prepared for review only. It is not applied here.
*/

GRANT INSERT ON public.availability_days TO authenticated;

DROP POLICY IF EXISTS "admin_insert_days" ON public.availability_days;
CREATE POLICY "admin_insert_days"
ON public.availability_days FOR INSERT TO authenticated
WITH CHECK (public.is_taroha_admin());

REVOKE ALL ON public.appointment_slots FROM PUBLIC, anon;
REVOKE INSERT, UPDATE, DELETE ON public.appointment_slots FROM authenticated;
GRANT SELECT ON public.appointment_slots TO authenticated;

DROP POLICY IF EXISTS "public_read_open_slots" ON public.appointment_slots;
DROP POLICY IF EXISTS "admin_manage_slots" ON public.appointment_slots;
DROP POLICY IF EXISTS "admin_read_slots" ON public.appointment_slots;
CREATE POLICY "admin_read_slots"
ON public.appointment_slots FOR SELECT TO authenticated
USING (public.is_taroha_admin());

DO $$
DECLARE
  v_constraint_name text;
BEGIN
  IF NOT EXISTS (
    SELECT 1
    FROM pg_constraint AS c
    WHERE c.contype = 'f'
      AND c.conrelid = 'public.bookings'::regclass
      AND c.confrelid = 'public.appointment_slots'::regclass
      AND c.conkey = ARRAY[(
        SELECT a.attnum
        FROM pg_attribute AS a
        WHERE a.attrelid = 'public.bookings'::regclass
          AND a.attname = 'slot_id'
          AND NOT a.attisdropped
      )]::smallint[]
      AND c.confdeltype = 'n'
  ) THEN
    FOR v_constraint_name IN
      SELECT c.conname
      FROM pg_constraint AS c
      WHERE c.contype = 'f'
        AND c.conrelid = 'public.bookings'::regclass
        AND c.confrelid = 'public.appointment_slots'::regclass
        AND c.conkey = ARRAY[(
          SELECT a.attnum
          FROM pg_attribute AS a
          WHERE a.attrelid = 'public.bookings'::regclass
            AND a.attname = 'slot_id'
            AND NOT a.attisdropped
        )]::smallint[]
    LOOP
      EXECUTE format('ALTER TABLE public.bookings DROP CONSTRAINT %I', v_constraint_name);
    END LOOP;

    ALTER TABLE public.bookings
      ADD CONSTRAINT bookings_slot_id_appointment_slots_fkey
      FOREIGN KEY (slot_id)
      REFERENCES public.appointment_slots(id)
      ON DELETE SET NULL;
  END IF;
END;
$$;

DROP TRIGGER IF EXISTS validate_appointment_slot ON public.appointment_slots;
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
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    ) THEN
      RAISE EXCEPTION 'This slot has an active booking and cannot be changed or deleted.';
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

CREATE TRIGGER validate_appointment_slot
BEFORE INSERT OR UPDATE OR DELETE ON public.appointment_slots
FOR EACH ROW EXECUTE FUNCTION public.validate_appointment_slot();

DROP FUNCTION IF EXISTS public.get_available_appointment_slots(uuid);
CREATE FUNCTION public.get_available_appointment_slots(p_availability_day_id uuid)
RETURNS TABLE (
  id uuid,
  starts_at timestamptz,
  ends_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT s.id, s.starts_at, s.ends_at
  FROM public.appointment_slots AS s
  JOIN public.availability_days AS d ON d.id = s.availability_day_id
  WHERE s.availability_day_id = p_availability_day_id
    AND s.is_open = true
    AND d.is_open = true
    AND s.starts_at > now()
    AND (s.starts_at AT TIME ZONE 'Asia/Kolkata')::date = d.available_date
    AND (s.ends_at AT TIME ZONE 'Asia/Kolkata')::date = d.available_date
    AND NOT EXISTS (
      SELECT 1
      FROM public.bookings AS b
      WHERE b.slot_id = s.id
        AND b.status IN ('pending', 'awaiting_payment', 'confirmed')
    )
  ORDER BY s.starts_at;
$$;

ALTER FUNCTION public.get_available_appointment_slots(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_available_appointment_slots(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.get_available_appointment_slots(uuid) TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_create_appointment_slots(
  p_availability_day_id uuid,
  p_slots jsonb
)
RETURNS SETOF public.appointment_slots
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_input record;
  v_created public.appointment_slots%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_taroha_admin() THEN
    RAISE EXCEPTION USING ERRCODE = '42501', MESSAGE = 'Administrator access is required.';
  END IF;

  PERFORM 1
  FROM public.availability_days AS d
  WHERE d.id = p_availability_day_id
    AND d.is_open = true
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Choose an existing open availability date before creating slots.';
  END IF;

  IF p_slots IS NULL OR jsonb_typeof(p_slots) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Provide one or more slot times.';
  END IF;
  IF jsonb_array_length(p_slots) = 0 THEN
    RAISE EXCEPTION 'Provide one or more slot times.';
  END IF;

  FOR v_input IN
    SELECT input.starts_at, input.ends_at
    FROM jsonb_to_recordset(p_slots) AS input(starts_at timestamptz, ends_at timestamptz)
    ORDER BY input.starts_at
  LOOP
    INSERT INTO public.appointment_slots (availability_day_id, starts_at, ends_at, is_open)
    VALUES (p_availability_day_id, v_input.starts_at, v_input.ends_at, true)
    RETURNING * INTO v_created;
    RETURN NEXT v_created;
  END LOOP;
END;
$$;

ALTER FUNCTION public.admin_create_appointment_slots(uuid, jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.admin_create_appointment_slots(uuid, jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_create_appointment_slots(uuid, jsonb) TO authenticated;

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

  SELECT s.availability_day_id
  INTO v_day_id
  FROM public.appointment_slots AS s
  WHERE s.id = p_slot_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The selected slot no longer exists.';
  END IF;

  PERFORM 1
  FROM public.availability_days AS d
  WHERE d.id = v_day_id
  FOR UPDATE;
  SELECT s.*
  INTO v_slot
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

ALTER FUNCTION public.admin_update_appointment_slot(uuid, timestamptz, timestamptz, boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.admin_update_appointment_slot(uuid, timestamptz, timestamptz, boolean) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_update_appointment_slot(uuid, timestamptz, timestamptz, boolean) TO authenticated;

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

  SELECT s.availability_day_id
  INTO v_day_id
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

ALTER FUNCTION public.admin_delete_appointment_slot(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.admin_delete_appointment_slot(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_delete_appointment_slot(uuid) TO authenticated;
