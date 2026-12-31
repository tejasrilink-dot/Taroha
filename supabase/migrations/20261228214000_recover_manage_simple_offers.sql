BEGIN;

-- This sets isolation only for this migration transaction. It does not change
-- the isolation level used by future application RPC transactions.
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;

DO $guard$
DECLARE
  v_col record;
  v_fk record;
  v_has_column boolean;
  v_bad boolean;
  v_count integer;
BEGIN
  IF to_regclass('public.bookings') IS NULL
     OR to_regclass('public.payments') IS NULL
     OR to_regclass('public.services') IS NULL
     OR to_regclass('public.addons') IS NULL
     OR to_regclass('public.guidance_topics') IS NULL
     OR to_regclass('public.booking_line_items') IS NULL THEN
    RAISE EXCEPTION 'Required booking tables are missing; reconcile the live schema first.';
  END IF;

  IF to_regclass('public.offer_campaign') IS NOT NULL
     OR to_regclass('public.offer_redemptions') IS NOT NULL THEN
    RAISE EXCEPTION 'An offer table already exists; inspect it rather than replacing it.';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN (
        'submit_booking_with_offer', 'quote_booking_offer',
        'apply_booking_offer', 'record_offer_redemption_on_verified_payment',
        'set_booking_original_total'
      )
  ) THEN
    RAISE EXCEPTION 'An offer function already exists; reconcile it before migration.';
  END IF;

  IF to_regprocedure('pg_catalog.jsonb_object_keys(jsonb)') IS NULL
     OR to_regprocedure('pg_catalog.gen_random_uuid()') IS NULL THEN
    RAISE EXCEPTION 'Required PostgreSQL JSON/UUID functions are unavailable.';
  END IF;

  FOR v_col IN
    SELECT * FROM (VALUES
      ('bookings','id','uuid','NO'),
      ('bookings','customer_email','text','NO'),
      ('bookings','service_id','uuid','NO'),
      ('bookings','topic_ids','_uuid','NO'),
      ('bookings','addon_ids','_uuid','NO'),
      ('bookings','total_amount','numeric','NO'),
      ('bookings','status','text','NO'),
      ('bookings','payment_status','text','NO'),
      ('payments','id','uuid','NO'),
      ('payments','booking_id','uuid','NO'),
      ('payments','amount','numeric','NO'),
      ('payments','status','text','NO'),
      ('payments','utr_reference','text','NO'),
      ('payments','screenshot_path','text','YES'),
      ('payments','verified_at','timestamptz','YES'),
      ('payments','submitted_at','timestamptz','NO'),
      ('payments','admin_note','text','YES'),
      ('payments','rejected_at','timestamptz','YES'),
      ('payments','rejection_reason','text','YES'),
      ('services','id','uuid','NO'),
      ('services','slug','text','NO'),
      ('services','price','numeric','NO'),
      ('services','duration_minutes','int4','YES'),
      ('services','enabled','bool','NO'),
      ('addons','id','uuid','NO'),
      ('addons','price','numeric','NO'),
      ('addons','enabled','bool','NO'),
      ('guidance_topics','id','uuid','NO'),
      ('guidance_topics','enabled','bool','NO'),
      ('booking_line_items','booking_id','uuid','NO'),
      ('booking_line_items','topic_id','uuid','NO'),
      ('booking_line_items','service_id','uuid','NO'),
      ('booking_line_items','reading_order','int4','NO')
    ) AS expected(table_name,column_name,udt_name,is_nullable)
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM information_schema.columns c
      WHERE c.table_schema = 'public'
        AND c.table_name = v_col.table_name
        AND c.column_name = v_col.column_name
        AND c.udt_name = v_col.udt_name
        AND c.is_nullable = v_col.is_nullable
    ) THEN
      RAISE EXCEPTION 'Missing or incompatible column %.%.',
        v_col.table_name, v_col.column_name;
    END IF;
  END LOOP;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns c
    WHERE c.table_schema = 'public'
      AND (
        (c.table_name = 'bookings' AND c.column_name = 'total_amount')
        OR (c.table_name = 'payments' AND c.column_name = 'amount')
        OR (c.table_name = 'services' AND c.column_name = 'price')
        OR (c.table_name = 'addons' AND c.column_name = 'price')
      )
      AND (c.numeric_precision <> 10 OR c.numeric_scale <> 2)
  ) THEN
    RAISE EXCEPTION 'An amount column does not match numeric(10,2).';
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = 'booking_line_items'
      AND column_name = 'reading_order' AND column_default IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'booking_line_items.reading_order must have no default.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint c
    WHERE c.conrelid = 'public.booking_line_items'::regclass
      AND c.contype = 'c'
      AND regexp_replace(lower(pg_get_constraintdef(c.oid)), '\s', '', 'g')
        IN ('check((reading_order>0))','check(reading_order>0)')
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_constraint c
    WHERE c.conrelid = 'public.booking_line_items'::regclass
      AND c.contype = 'u'
      AND c.conkey = ARRAY[
        (SELECT a.attnum FROM pg_attribute a
         WHERE a.attrelid=c.conrelid AND a.attname='booking_id' AND NOT a.attisdropped),
        (SELECT a.attnum FROM pg_attribute a
         WHERE a.attrelid=c.conrelid AND a.attname='reading_order' AND NOT a.attisdropped)
      ]::smallint[]
  ) THEN
    RAISE EXCEPTION
      'booking_line_items must enforce positive, unique per-booking reading_order.';
  END IF;

  FOR v_fk IN
    SELECT * FROM (VALUES
      ('bookings','service_id','services','id'),
      ('payments','booking_id','bookings','id'),
      ('booking_line_items','booking_id','bookings','id'),
      ('booking_line_items','topic_id','guidance_topics','id'),
      ('booking_line_items','service_id','services','id')
    ) AS expected(source_table,source_column,target_table,target_column)
  LOOP
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint c
      WHERE c.contype = 'f'
        AND c.conrelid = to_regclass('public.' || v_fk.source_table)
        AND c.confrelid = to_regclass('public.' || v_fk.target_table)
        AND c.conkey = ARRAY[(
          SELECT a.attnum FROM pg_attribute a
          WHERE a.attrelid=c.conrelid AND a.attname=v_fk.source_column
            AND NOT a.attisdropped
        )]::smallint[]
        AND c.confkey = ARRAY[(
          SELECT a.attnum FROM pg_attribute a
          WHERE a.attrelid=c.confrelid AND a.attname=v_fk.target_column
            AND NOT a.attisdropped
        )]::smallint[]
    ) THEN
      RAISE EXCEPTION 'Required foreign key %.% -> %.% is absent.',
        v_fk.source_table, v_fk.source_column,
        v_fk.target_table, v_fk.target_column;
    END IF;
  END LOOP;

  IF NOT EXISTS (
    SELECT 1 FROM pg_index i
    WHERE i.indrelid='public.payments'::regclass
      AND i.indisunique AND i.indisvalid AND i.indisready
      AND i.indnkeyatts=1
      AND pg_get_expr(i.indpred,i.indrelid)='(status = ''verified''::text)'
      AND EXISTS (
        SELECT 1 FROM pg_attribute a
        WHERE a.attrelid=i.indrelid AND a.attname='booking_id'
          AND i.indkey[0]=a.attnum AND NOT a.attisdropped
      )
  ) THEN
    RAISE EXCEPTION 'Unique verified-payment-per-booking index is missing.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_trigger t JOIN pg_proc p ON p.oid=t.tgfoid
    WHERE t.tgrelid='public.payments'::regclass
      AND t.tgname='lock_booking_for_payment_verification'
      AND t.tgtype=31 AND t.tgenabled<>'D' AND NOT t.tgisinternal
      AND p.prosecdef AND pg_get_userbyid(p.proowner)='postgres'
      AND p.proconfig @> ARRAY['search_path=""']
      AND position('FOR UPDATE' IN p.prosrc)>0
      AND position('NEW.amount IS DISTINCT FROM v_booking.total_amount' IN p.prosrc)>0
      AND position('NEW.verified_at := now()' IN p.prosrc)>0
  ) THEN
    RAISE EXCEPTION
      'Existing BEFORE payment verification trigger/function differs from the reviewed contract.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_trigger t JOIN pg_proc p ON p.oid=t.tgfoid
    WHERE t.tgrelid='public.payments'::regclass
      AND t.tgname='sync_booking_after_payment_verification'
      AND t.tgtype=21 AND t.tgenabled<>'D' AND NOT t.tgisinternal
      AND p.prosecdef AND pg_get_userbyid(p.proowner)='postgres'
      AND p.proconfig @> ARRAY['search_path=""']
      AND position('after insert or update of status'
                   IN lower(pg_get_triggerdef(t.oid,true)))>0
  ) THEN
    RAISE EXCEPTION
      'Existing AFTER payment sync trigger differs from AFTER INSERT OR UPDATE OF status.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
    WHERE p.oid=to_regprocedure(
      'public.submit_booking_with_readings(text,text,text,jsonb,uuid[],date,boolean)'
    )
      AND p.prosecdef
      AND pg_get_userbyid(p.proowner)='postgres'
      AND p.proconfig @> ARRAY['search_path=""']
      AND has_function_privilege('anon',p.oid,'EXECUTE')
      AND has_function_privilege('authenticated',p.oid,'EXECUTE')
      AND position('count(DISTINCT r.topic_id)' IN p.prosrc)>0
      AND position('s.enabled = true' IN p.prosrc)>0
      AND position('extract(isodow FROM p_selected_date)' IN p.prosrc)>0
      AND position('interval ''15 minutes''' IN p.prosrc)>0
  ) THEN
    RAISE EXCEPTION
      'Existing booking submission function/security differs from the reviewed contract.';
  END IF;

  IF (SELECT count(*) FROM public.services WHERE slug='detailed-voice')<>1
     OR NOT EXISTS (
       SELECT 1 FROM public.services
       WHERE slug='detailed-voice' AND price=666 AND enabled
     )
     OR (SELECT count(*) FROM public.services WHERE slug='live-call')<>1
     OR NOT EXISTS (
       SELECT 1 FROM public.services
       WHERE slug='live-call' AND price=999
         AND duration_minutes=15 AND enabled
     ) THEN
    RAISE EXCEPTION
      'Eligible service rows must be enabled and match the initial prices/duration.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.payments p
    JOIN public.bookings b ON b.id=p.booking_id
    WHERE p.status='verified'
      AND p.amount IS DISTINCT FROM b.total_amount
  ) THEN
    RAISE EXCEPTION 'A verified payment does not match its booking total.';
  END IF;

  FOR v_col IN
    SELECT * FROM (VALUES
      ('original_total_amount','numeric','NO',true),
      ('discount_amount','numeric','NO',true),
      ('offer_code','text','YES',false)
    ) AS expected(column_name,udt_name,is_nullable,zero_default)
  LOOP
    SELECT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema='public' AND table_name='bookings'
        AND column_name=v_col.column_name
    ) INTO v_has_column;

    IF v_has_column AND NOT EXISTS (
      SELECT 1 FROM information_schema.columns c
      WHERE c.table_schema='public' AND c.table_name='bookings'
        AND c.column_name=v_col.column_name
        AND c.udt_name=v_col.udt_name
        AND c.is_nullable=v_col.is_nullable
        AND (
          (v_col.zero_default AND c.numeric_precision=10 AND c.numeric_scale=2
            AND c.column_default IS NOT NULL
            AND c.column_default ~ '^0([.]0+)?(::numeric)?$')
          OR
          (NOT v_col.zero_default AND c.column_default IS NULL)
        )
    ) THEN
      RAISE EXCEPTION 'Existing bookings.% has incompatible type/default/nullability.',
        v_col.column_name;
    END IF;
  END LOOP;

  EXECUTE $q$
    SELECT EXISTS (
      SELECT 1 FROM public.bookings b
      WHERE b.total_amount IS DISTINCT FROM
        (coalesce((to_jsonb(b)->>'original_total_amount')::numeric,b.total_amount)
         - coalesce((to_jsonb(b)->>'discount_amount')::numeric,0))
        OR (
          nullif(trim(coalesce(to_jsonb(b)->>'offer_code','')),'') IS NULL
          AND coalesce((to_jsonb(b)->>'discount_amount')::numeric,0)<>0
        )
        OR (
          nullif(trim(coalesce(to_jsonb(b)->>'offer_code','')),'') IS NOT NULL
          AND coalesce((to_jsonb(b)->>'discount_amount')::numeric,0)<=0
        )
    )
  $q$ INTO v_bad;
  IF v_bad THEN
    RAISE EXCEPTION 'Existing offer values are inconsistent; reconcile without overwriting data.';
  END IF;

  EXECUTE $q$
    SELECT count(*)::integer
    FROM public.bookings b JOIN public.payments p ON p.booking_id=b.id
    WHERE p.status='verified'
      AND nullif(trim(coalesce(to_jsonb(b)->>'offer_code','')),'') IS NOT NULL
      AND coalesce((to_jsonb(b)->>'discount_amount')::numeric,0)>0
  $q$ INTO v_count;
  IF v_count>20 THEN
    RAISE EXCEPTION 'More than 20 already-verified discounted bookings exist.';
  END IF;

  EXECUTE $q$
    SELECT EXISTS (
      SELECT lower(trim(b.customer_email))
      FROM public.bookings b JOIN public.payments p ON p.booking_id=b.id
      WHERE p.status='verified'
        AND nullif(trim(coalesce(to_jsonb(b)->>'offer_code','')),'') IS NOT NULL
        AND coalesce((to_jsonb(b)->>'discount_amount')::numeric,0)>0
      GROUP BY lower(trim(b.customer_email))
      HAVING count(*)>1
    )
  $q$ INTO v_bad;
  IF v_bad THEN
    RAISE EXCEPTION 'Historical verified offer bookings have duplicate normalized emails.';
  END IF;
END;
$guard$;

DO $add_booking_columns$
DECLARE
  v_exists boolean;
BEGIN
  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='bookings'
      AND column_name='original_total_amount'
  ) INTO v_exists;
  IF NOT v_exists THEN
    ALTER TABLE public.bookings
      ADD COLUMN original_total_amount numeric(10,2) NOT NULL DEFAULT 0;
    UPDATE public.bookings SET original_total_amount=total_amount;
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='bookings'
      AND column_name='discount_amount'
  ) INTO v_exists;
  IF NOT v_exists THEN
    ALTER TABLE public.bookings
      ADD COLUMN discount_amount numeric(10,2) NOT NULL DEFAULT 0;
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='bookings'
      AND column_name='offer_code'
  ) INTO v_exists;
  IF NOT v_exists THEN
    ALTER TABLE public.bookings ADD COLUMN offer_code text;
  END IF;
END;
$add_booking_columns$;

DO $booking_checks$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.bookings b
    WHERE b.total_amount IS DISTINCT FROM
        (b.original_total_amount-b.discount_amount)
      OR (nullif(trim(coalesce(b.offer_code,'')),'') IS NULL
          AND b.discount_amount<>0)
      OR (nullif(trim(coalesce(b.offer_code,'')),'') IS NOT NULL
          AND b.discount_amount<=0)
  ) THEN
    RAISE EXCEPTION 'Booking offer columns are inconsistent; no values were repaired.';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.bookings'::regclass
      AND conname='bookings_original_total_amount_check'
  ) THEN
    ALTER TABLE public.bookings
      ADD CONSTRAINT bookings_original_total_amount_check
      CHECK (original_total_amount>=0);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.bookings'::regclass
      AND conname='bookings_discount_amount_check'
  ) THEN
    ALTER TABLE public.bookings
      ADD CONSTRAINT bookings_discount_amount_check
      CHECK (discount_amount>=0);
  END IF;
END;
$booking_checks$;

CREATE TABLE public.offer_campaign (
  id smallint PRIMARY KEY CHECK (id=1),
  coupon_code text NOT NULL DEFAULT '',
  discount_percentage integer NOT NULL DEFAULT 10
    CHECK (discount_percentage BETWEEN 1 AND 99),
  is_active boolean NOT NULL DEFAULT false,
  redemption_count integer NOT NULL DEFAULT 0
    CHECK (redemption_count BETWEEN 0 AND 20),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (coupon_code=upper(trim(coupon_code))),
  CHECK (length(coupon_code)<=40),
  CHECK (NOT is_active OR coupon_code<>'')
);

CREATE TABLE public.offer_redemptions (
  id uuid PRIMARY KEY DEFAULT pg_catalog.gen_random_uuid(),
  booking_id uuid NOT NULL UNIQUE REFERENCES public.bookings(id),
  payment_id uuid NOT NULL UNIQUE REFERENCES public.payments(id),
  customer_email text NOT NULL
    CHECK (customer_email=lower(trim(customer_email))),
  redeemed_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX offer_redemptions_customer_email_unique
  ON public.offer_redemptions(lower(trim(customer_email)));

ALTER TABLE public.offer_campaign OWNER TO postgres;
ALTER TABLE public.offer_redemptions OWNER TO postgres;
ALTER TABLE public.offer_campaign ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.offer_redemptions ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.offer_campaign, public.offer_redemptions
  FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.offer_campaign TO service_role;
GRANT UPDATE (coupon_code,discount_percentage,is_active,updated_at)
  ON TABLE public.offer_campaign TO service_role;
GRANT SELECT ON public.offer_redemptions TO service_role;

CREATE POLICY offer_campaign_service_select
  ON public.offer_campaign FOR SELECT TO service_role USING (true);
CREATE POLICY offer_campaign_service_update
  ON public.offer_campaign FOR UPDATE TO service_role
  USING (true) WITH CHECK (true);
CREATE POLICY offer_redemptions_service_select
  ON public.offer_redemptions FOR SELECT TO service_role USING (true);

INSERT INTO public.offer_campaign(id) VALUES (1);

INSERT INTO public.offer_redemptions(
  booking_id,payment_id,customer_email,redeemed_at
)
SELECT b.id,p.id,lower(trim(b.customer_email)),
       coalesce(p.verified_at,p.submitted_at,now())
FROM public.bookings b
JOIN public.payments p ON p.booking_id=b.id
WHERE p.status='verified'
  AND nullif(trim(coalesce(b.offer_code,'')),'') IS NOT NULL
  AND b.discount_amount>0;

UPDATE public.offer_campaign
SET redemption_count=(SELECT count(*)::integer FROM public.offer_redemptions)
WHERE id=1;

CREATE FUNCTION public.set_booking_original_total()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $$
BEGIN
  IF TG_OP='INSERT' THEN
    NEW.original_total_amount:=NEW.total_amount;
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.set_booking_original_total() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_booking_original_total()
  FROM PUBLIC,anon,authenticated,service_role;

CREATE TRIGGER set_booking_original_total
BEFORE INSERT ON public.bookings
FOR EACH ROW EXECUTE FUNCTION public.set_booking_original_total();

CREATE FUNCTION public.quote_booking_offer(
  p_coupon_code text,
  p_customer_email text,
  p_readings jsonb,
  p_addon_ids uuid[] DEFAULT '{}'::uuid[]
)
RETURNS TABLE(
  original_amount numeric,
  discount_amount numeric,
  final_amount numeric,
  coupon_code text,
  discount_percentage integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $$
DECLARE
  v_campaign public.offer_campaign%ROWTYPE;
  v_email text;
  v_count integer;
  v_valid_count integer;
  v_original numeric(10,2);
  v_eligible numeric(10,2);
  v_addons uuid[];
  v_addon_total numeric(10,2);
BEGIN
  v_email:=lower(trim(coalesce(p_customer_email,'')));
  IF length(v_email)>254 OR v_email !~*
    '^[A-Z0-9!#$%&''*+/=?^_`{|}~-]+([.][A-Z0-9!#$%&''*+/=?^_`{|}~-]+)*@[A-Z0-9]([A-Z0-9-]*[A-Z0-9])?([.][A-Z0-9]([A-Z0-9-]*[A-Z0-9])?)+$'
  THEN
    RAISE EXCEPTION 'Enter a valid email address before applying a coupon.';
  END IF;

  IF p_coupon_code IS NULL OR p_coupon_code !~ '^[A-Za-z0-9_-]{1,40}$' THEN
    RAISE EXCEPTION 'Enter a valid coupon code.';
  END IF;

  IF p_readings IS NULL THEN
    RAISE EXCEPTION 'Choose at least one valid reading.';
  END IF;
  IF jsonb_typeof(p_readings) IS DISTINCT FROM 'array' THEN
    RAISE EXCEPTION 'Reading selection must be a JSON array.';
  END IF;
  IF jsonb_array_length(p_readings)=0 THEN
    RAISE EXCEPTION 'Choose at least one valid reading.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.jsonb_array_elements(p_readings) e(value)
    WHERE jsonb_typeof(e.value) IS DISTINCT FROM 'object'
  ) THEN
    RAISE EXCEPTION 'Each reading selection must be an object.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.jsonb_array_elements(p_readings) e(value)
    WHERE CASE WHEN jsonb_typeof(e.value)='object'
      THEN (SELECT count(*) FROM pg_catalog.jsonb_object_keys(e.value))<>2
      ELSE true
    END
  ) THEN
    RAISE EXCEPTION 'Each reading must contain only topic_id and service_id.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.jsonb_array_elements(p_readings) e(value)
    WHERE jsonb_typeof(e.value->'topic_id') IS DISTINCT FROM 'string'
       OR jsonb_typeof(e.value->'service_id') IS DISTINCT FROM 'string'
       OR (e.value->>'topic_id') !~*
          '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
       OR (e.value->>'service_id') !~*
          '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  ) THEN
    RAISE EXCEPTION 'A topic or service identifier is malformed.';
  END IF;

  SELECT count(*)::integer INTO v_count
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid,service_id uuid);
  IF v_count<>(
    SELECT count(DISTINCT r.topic_id)
    FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid,service_id uuid)
  ) THEN
    RAISE EXCEPTION 'Each guidance topic can only be included once.';
  END IF;

  PERFORM t.id
  FROM public.guidance_topics t
  JOIN jsonb_to_recordset(p_readings) AS r(topic_id uuid,service_id uuid)
    ON r.topic_id=t.id
  FOR SHARE OF t;

  PERFORM s.id
  FROM public.services s
  JOIN jsonb_to_recordset(p_readings) AS r(topic_id uuid,service_id uuid)
    ON r.service_id=s.id
  FOR SHARE OF s;

  SELECT count(*)::integer INTO v_valid_count
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid,service_id uuid)
  JOIN public.guidance_topics t ON t.id=r.topic_id AND t.enabled
  JOIN public.services s ON s.id=r.service_id AND s.enabled;
  IF v_valid_count<>v_count THEN
    RAISE EXCEPTION 'One or more selected topics or services are unavailable.';
  END IF;

  v_addons:=coalesce(p_addon_ids,'{}'::uuid[]);
  IF coalesce(array_length(v_addons,1),0)<>(
    SELECT count(*)::integer FROM public.addons a
    WHERE a.enabled AND a.id=ANY(v_addons)
  ) THEN
    RAISE EXCEPTION 'One or more add-ons are unavailable or duplicated.';
  END IF;

  PERFORM a.id FROM public.addons a
  WHERE a.id=ANY(v_addons)
  FOR SHARE OF a;

  SELECT coalesce(sum(s.price),0),
         coalesce(sum(s.price) FILTER (
           WHERE (s.slug='detailed-voice' AND s.price=666)
              OR (s.slug='live-call' AND s.price=999
                  AND s.duration_minutes=15)
         ),0)
  INTO v_original,v_eligible
  FROM jsonb_to_recordset(p_readings) AS r(topic_id uuid,service_id uuid)
  JOIN public.services s ON s.id=r.service_id AND s.enabled
  JOIN public.guidance_topics t ON t.id=r.topic_id AND t.enabled;

  SELECT coalesce(sum(a.price),0) INTO v_addon_total
  FROM public.addons a WHERE a.enabled AND a.id=ANY(v_addons);
  v_original:=v_original+v_addon_total;

  IF v_eligible<=0 THEN
    RAISE EXCEPTION 'This coupon applies only to eligible Detailed Voice or 15-minute Live Call readings.';
  END IF;

  -- No per-email redemption lookup: a public quote cannot reveal that status.
  -- The share lock serializes quote/application against admin campaign updates.
  SELECT c.* INTO v_campaign
  FROM public.offer_campaign c WHERE c.id=1 FOR SHARE;
  IF NOT FOUND OR NOT v_campaign.is_active
     OR v_campaign.coupon_code<>upper(trim(p_coupon_code))
     OR v_campaign.redemption_count>=20 THEN
    RAISE EXCEPTION 'This coupon is not currently available.';
  END IF;

  original_amount:=v_original;
  discount_amount:=round(v_eligible*v_campaign.discount_percentage/100.0,2);
  final_amount:=round(v_original-discount_amount,2);
  coupon_code:=v_campaign.coupon_code;
  discount_percentage:=v_campaign.discount_percentage;
  RETURN NEXT;
END;
$$;
ALTER FUNCTION public.quote_booking_offer(text,text,jsonb,uuid[])
  OWNER TO postgres;
REVOKE ALL ON FUNCTION public.quote_booking_offer(text,text,jsonb,uuid[])
  FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.quote_booking_offer(text,text,jsonb,uuid[])
  TO anon,authenticated;

CREATE FUNCTION public.apply_booking_offer(p_booking_id uuid,p_coupon_code text)
RETURNS TABLE(
  original_amount numeric,
  discount_amount numeric,
  final_amount numeric,
  coupon_code text,
  discount_percentage integer
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
  v_readings jsonb;
  v_quote record;
BEGIN
  SELECT b.* INTO v_booking
  FROM public.bookings b WHERE b.id=p_booking_id FOR UPDATE;
  IF NOT FOUND OR v_booking.status NOT IN ('pending','pending_approval')
     OR v_booking.payment_status<>'unpaid' THEN
    RAISE EXCEPTION 'This booking is no longer eligible for an offer.';
  END IF;
  IF v_booking.offer_code IS NOT NULL OR v_booking.discount_amount<>0 THEN
    RAISE EXCEPTION 'A coupon has already been applied to this booking.';
  END IF;

  SELECT coalesce(jsonb_agg(
    jsonb_build_object('topic_id',li.topic_id,'service_id',li.service_id)
    ORDER BY li.reading_order
  ),'[]'::jsonb)
  INTO v_readings
  FROM public.booking_line_items li
  WHERE li.booking_id=p_booking_id;

  -- Explicit legacy representation: one service price plus legacy topics.
  IF jsonb_array_length(v_readings)=0 THEN
    IF coalesce(array_length(v_booking.topic_ids,1),0)=0
       OR v_booking.service_id IS NULL THEN
      RAISE EXCEPTION 'Legacy booking lacks a valid topic/service representation.';
    END IF;
    v_readings:=jsonb_build_array(jsonb_build_object(
      'topic_id',v_booking.topic_ids[1],
      'service_id',v_booking.service_id
    ));
  END IF;

  SELECT * INTO v_quote
  FROM public.quote_booking_offer(
    p_coupon_code,v_booking.customer_email,v_readings,v_booking.addon_ids
  );
  IF v_quote.original_amount IS DISTINCT FROM v_booking.total_amount THEN
    RAISE EXCEPTION 'Booking total differs from its stored service/add-on prices.';
  END IF;

  original_amount:=v_quote.original_amount;
  discount_amount:=v_quote.discount_amount;
  final_amount:=v_quote.final_amount;
  coupon_code:=v_quote.coupon_code;
  discount_percentage:=v_quote.discount_percentage;

  UPDATE public.bookings
  SET original_total_amount=original_amount,
      discount_amount=v_quote.discount_amount,
      offer_code=v_quote.coupon_code,
      total_amount=v_quote.final_amount
  WHERE id=p_booking_id;
  RETURN NEXT;
END;
$$;
ALTER FUNCTION public.apply_booking_offer(uuid,text) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.apply_booking_offer(uuid,text)
  FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION public.submit_booking_with_offer(
  p_customer_name text,
  p_customer_email text,
  p_customer_phone text,
  p_readings jsonb,
  p_addon_ids uuid[],
  p_selected_date date,
  p_policy_acknowledged boolean,
  p_coupon_code text DEFAULT NULL
)
RETURNS TABLE(
  booking_id uuid,
  reference_id text,
  total_amount numeric,
  payment_status text,
  receipt jsonb
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $$
DECLARE
  v_booking record;
  v_offer record;
  v_receipt jsonb;
BEGIN
  -- Existing RPC remains authoritative for full booking validation/pricing.
  -- Any coupon failure rolls the entire booking transaction back.
  SELECT * INTO v_booking
  FROM public.submit_booking_with_readings(
    p_customer_name,p_customer_email,p_customer_phone,
    p_readings,p_addon_ids,p_selected_date,p_policy_acknowledged
  );

  IF length(trim(coalesce(p_coupon_code,'')))>0 THEN
    SELECT * INTO v_offer
    FROM public.apply_booking_offer(v_booking.booking_id,p_coupon_code);
    v_receipt:=v_booking.receipt||jsonb_build_object(
      'original_total_amount',v_offer.original_amount,
      'discount_amount',v_offer.discount_amount,
      'offer_code',v_offer.coupon_code,
      'discount_percentage',v_offer.discount_percentage
    );
    RETURN QUERY SELECT v_booking.booking_id,v_booking.reference_id,
      v_offer.final_amount,v_booking.payment_status,v_receipt;
  ELSE
    v_receipt:=v_booking.receipt||jsonb_build_object(
      'original_total_amount',v_booking.total_amount,
      'discount_amount',0,'offer_code',NULL,'discount_percentage',NULL
    );
    RETURN QUERY SELECT v_booking.booking_id,v_booking.reference_id,
      v_booking.total_amount,v_booking.payment_status,v_receipt;
  END IF;
END;
$$;
ALTER FUNCTION public.submit_booking_with_offer(
  text,text,text,jsonb,uuid[],date,boolean,text
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.submit_booking_with_offer(
  text,text,text,jsonb,uuid[],date,boolean,text
) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.submit_booking_with_offer(
  text,text,text,jsonb,uuid[],date,boolean,text
) TO anon,authenticated;

CREATE FUNCTION public.record_offer_redemption_on_verified_payment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=''
AS $$
DECLARE
  v_booking public.bookings%ROWTYPE;
  v_next_count integer;
  v_was_verified boolean:=false;
BEGIN
  -- OLD is read only in UPDATE. This trigger is not attached to DELETE.
  IF TG_OP='UPDATE' THEN
    IF OLD.status='verified' THEN
      IF (NEW.id,NEW.booking_id,NEW.utr_reference,NEW.screenshot_path,
          NEW.amount,NEW.status,NEW.submitted_at,NEW.verified_at,
          NEW.rejected_at,NEW.rejection_reason)
         IS DISTINCT FROM
         (OLD.id,OLD.booking_id,OLD.utr_reference,OLD.screenshot_path,
          OLD.amount,OLD.status,OLD.submitted_at,OLD.verified_at,
          OLD.rejected_at,OLD.rejection_reason) THEN
        RAISE EXCEPTION 'A verified payment is immutable except for its admin note.';
      END IF;
      v_was_verified:=true;
    END IF;
  END IF;

  IF NEW.status<>'verified' THEN
    RETURN NEW;
  END IF;

  SELECT b.* INTO v_booking
  FROM public.bookings b
  WHERE b.id=NEW.booking_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The payment booking does not exist.';
  END IF;
  IF NEW.amount IS DISTINCT FROM v_booking.total_amount THEN
    RAISE EXCEPTION 'Verified payment amount must equal the complete booking total.';
  END IF;
  IF length(trim(coalesce(NEW.utr_reference,'')))=0 THEN
    RAISE EXCEPTION 'A verified payment requires a UTR/reference.';
  END IF;

  IF v_was_verified THEN
    IF nullif(trim(coalesce(v_booking.offer_code,'')),'') IS NOT NULL
       AND v_booking.discount_amount>0
       AND NOT EXISTS (
         SELECT 1 FROM public.offer_redemptions r
         WHERE r.booking_id=v_booking.id AND r.payment_id=NEW.id
       ) THEN
      RAISE EXCEPTION 'Verified discounted payment has no redemption record.';
    END IF;
    RETURN NEW;
  END IF;

  IF nullif(trim(coalesce(v_booking.offer_code,'')),'') IS NULL
     OR v_booking.discount_amount<=0 THEN
    RETURN NEW;
  END IF;

  UPDATE public.offer_campaign
  SET redemption_count=redemption_count+1
  WHERE id=1 AND redemption_count<20
  RETURNING redemption_count INTO v_next_count;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'The 20-redemption limit is exhausted.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.offer_redemptions r
    WHERE lower(trim(r.customer_email))=lower(trim(v_booking.customer_email))
  ) THEN
    RAISE EXCEPTION 'This payment cannot consume another customer redemption.';
  END IF;

  INSERT INTO public.offer_redemptions(booking_id,payment_id,customer_email)
  VALUES (v_booking.id,NEW.id,lower(trim(v_booking.customer_email)));
  RETURN NEW;
END;
$$;
ALTER FUNCTION public.record_offer_redemption_on_verified_payment()
  OWNER TO postgres;
REVOKE ALL ON FUNCTION public.record_offer_redemption_on_verified_payment()
  FROM PUBLIC,anon,authenticated,service_role;

-- Independently validates INSERT and every UPDATE; it does not rely on the
-- existing verification trigger's alphabetical position.
CREATE TRIGGER record_offer_redemption_on_verified_payment
BEFORE INSERT OR UPDATE ON public.payments
FOR EACH ROW
EXECUTE FUNCTION public.record_offer_redemption_on_verified_payment();

COMMIT;
