/*
  Keep payment instructions private to administrators and valid payment links.
  The Edge Function uses the service role to return them only after validating
  a payment-link token.
*/

DROP POLICY IF EXISTS "public_read_settings" ON public.business_settings;
CREATE POLICY "public_read_settings"
ON public.business_settings FOR SELECT TO anon, authenticated
USING (key IN ('brand', 'contact'));

DROP POLICY IF EXISTS "admin_read_settings" ON public.business_settings;
CREATE POLICY "admin_read_settings"
ON public.business_settings FOR SELECT TO authenticated
USING (public.is_taroha_admin());
