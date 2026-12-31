BEGIN;

UPDATE public.reviews
SET status = 'approved',
    updated_at = now()
WHERE status = 'pending'
  AND consent_to_publish = true
  AND length(trim(customer_name)) BETWEEN 2 AND 80
  AND length(trim(review_text)) BETWEEN 10 AND 2000;

ALTER TABLE public.reviews
  ALTER COLUMN status SET DEFAULT 'approved',
  ADD CONSTRAINT reviews_customer_name_length
    CHECK (length(trim(customer_name)) BETWEEN 2 AND 80) NOT VALID,
  ADD CONSTRAINT reviews_review_text_length
    CHECK (length(trim(review_text)) BETWEEN 10 AND 2000) NOT VALID;

DROP POLICY IF EXISTS "public_submit_reviews" ON public.reviews;
CREATE POLICY "public_submit_reviews_immediately"
ON public.reviews FOR INSERT TO anon, authenticated
WITH CHECK (
  status = 'approved'
  AND consent_to_publish = true
  AND length(trim(customer_name)) BETWEEN 2 AND 80
  AND length(trim(review_text)) BETWEEN 10 AND 2000
);

DROP POLICY IF EXISTS "public_read_approved_reviews" ON public.reviews;
CREATE POLICY "public_read_approved_reviews"
ON public.reviews FOR SELECT TO anon, authenticated
USING (
  (status = 'approved' AND consent_to_publish = true)
  OR public.is_taroha_admin()
);

GRANT INSERT (status) ON public.reviews TO anon, authenticated;

DROP POLICY IF EXISTS "admin_update_reviews" ON public.reviews;
REVOKE UPDATE ON public.reviews FROM authenticated;

GRANT DELETE ON public.reviews TO authenticated;
DROP POLICY IF EXISTS "admin_delete_reviews" ON public.reviews;
CREATE POLICY "admin_delete_reviews"
ON public.reviews FOR DELETE TO authenticated
USING (public.is_taroha_admin());

UPDATE public.business_settings
SET value = jsonb_set(
  coalesce(value, '{}'::jsonb),
  '{email}',
  to_jsonb('taroha.official@gmail.com'::text),
  true
)
WHERE key = 'contact';

UPDATE public.website_content
SET value = jsonb_set(
  coalesce(value, '{}'::jsonb),
  '{name}',
  to_jsonb('Tejasri Pulla'::text),
  true
),
updated_at = now()
WHERE key = 'founder';

UPDATE public.website_content
SET value = jsonb_set(
  coalesce(value, '{}'::jsonb),
  '{portrait}',
  to_jsonb('/images/taroha-reader.jpeg'::text),
  true
),
updated_at = now()
WHERE key = 'founder'
  AND nullif(trim(value ->> 'portrait'), '') IS NULL;

COMMIT;
