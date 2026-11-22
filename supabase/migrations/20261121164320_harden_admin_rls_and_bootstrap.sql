/*
  TAROHA RLS recursion and first-admin hardening.

  Run after the four existing TAROHA migrations and before creating any
  authenticated users. This migration does not create or alter application
  tables and does not change existing profile roles.
*/

CREATE OR REPLACE FUNCTION public.is_taroha_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.profiles AS p
    WHERE p.id = auth.uid()
      AND p.role = 'admin'
  );
$$;

ALTER FUNCTION public.is_taroha_admin() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.is_taroha_admin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_taroha_admin() TO anon, authenticated;

CREATE OR REPLACE FUNCTION public.handle_new_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name, role)
  VALUES (new.id, new.raw_user_meta_data ->> 'full_name', 'customer')
  ON CONFLICT (id) DO NOTHING;
  RETURN new;
END;
$$;

ALTER FUNCTION public.handle_new_profile() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.handle_new_profile() FROM PUBLIC, anon, authenticated;

DROP POLICY IF EXISTS "public_read_enabled_services" ON public.services;
CREATE POLICY "public_read_enabled_services"
ON public.services FOR SELECT TO anon, authenticated
USING (enabled = true OR public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_services" ON public.services;
CREATE POLICY "admin_update_services"
ON public.services FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "public_read_enabled_topics" ON public.guidance_topics;
CREATE POLICY "public_read_enabled_topics"
ON public.guidance_topics FOR SELECT TO anon, authenticated
USING (enabled = true OR public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_topics" ON public.guidance_topics;
CREATE POLICY "admin_update_topics"
ON public.guidance_topics FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "public_read_enabled_addons" ON public.addons;
CREATE POLICY "public_read_enabled_addons"
ON public.addons FOR SELECT TO anon, authenticated
USING (enabled = true OR public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_addons" ON public.addons;
CREATE POLICY "admin_update_addons"
ON public.addons FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_settings" ON public.business_settings;
CREATE POLICY "admin_update_settings"
ON public.business_settings FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "public_read_published_content" ON public.website_content;
CREATE POLICY "public_read_published_content"
ON public.website_content FOR SELECT TO anon, authenticated
USING (published = true OR public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_content" ON public.website_content;
CREATE POLICY "admin_update_content"
ON public.website_content FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "public_read_open_days" ON public.availability_days;
CREATE POLICY "public_read_open_days"
ON public.availability_days FOR SELECT TO anon, authenticated
USING (is_open = true OR public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_manage_days" ON public.availability_days;
CREATE POLICY "admin_manage_days"
ON public.availability_days FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "public_read_open_slots" ON public.appointment_slots;
CREATE POLICY "public_read_open_slots"
ON public.appointment_slots FOR SELECT TO anon, authenticated
USING (is_open = true OR public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_manage_slots" ON public.appointment_slots;
CREATE POLICY "admin_manage_slots"
ON public.appointment_slots FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_read_bookings" ON public.bookings;
CREATE POLICY "admin_read_bookings"
ON public.bookings FOR SELECT TO authenticated
USING (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_bookings" ON public.bookings;
CREATE POLICY "admin_update_bookings"
ON public.bookings FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_read_payments" ON public.payments;
CREATE POLICY "admin_read_payments"
ON public.payments FOR SELECT TO authenticated
USING (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_payments" ON public.payments;
CREATE POLICY "admin_update_payments"
ON public.payments FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_read_reschedules" ON public.rescheduling_requests;
CREATE POLICY "admin_read_reschedules"
ON public.rescheduling_requests FOR SELECT TO authenticated
USING (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_reschedules" ON public.rescheduling_requests;
CREATE POLICY "admin_update_reschedules"
ON public.rescheduling_requests FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "public_read_approved_reviews" ON public.reviews;
CREATE POLICY "public_read_approved_reviews"
ON public.reviews FOR SELECT TO anon, authenticated
USING (status = 'approved' OR public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_update_reviews" ON public.reviews;
CREATE POLICY "admin_update_reviews"
ON public.reviews FOR UPDATE TO authenticated
USING (public.is_taroha_admin())
WITH CHECK (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_read_profiles" ON public.profiles;
CREATE POLICY "admin_read_profiles"
ON public.profiles FOR SELECT TO authenticated
USING (id = auth.uid() OR public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_read_audit" ON public.audit_events;
CREATE POLICY "admin_read_audit"
ON public.audit_events FOR SELECT TO authenticated
USING (public.is_taroha_admin());

DROP POLICY IF EXISTS "admin_insert_audit" ON public.audit_events;
CREATE POLICY "admin_insert_audit"
ON public.audit_events FOR INSERT TO authenticated
WITH CHECK (public.is_taroha_admin());
