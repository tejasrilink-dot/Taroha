/*
# Bootstrap the first TAROHA owner account

1. Data behavior
- The first authenticated account created in a new TAROHA project is assigned the `admin` role.
- Every later account is assigned the `customer` role.
- Existing profile names are preserved when the trigger runs again.

2. Security
- The role is derived inside a SECURITY DEFINER trigger, not from browser input.
- The existing admin-only row policies continue to protect the dashboard and private records.

3. Important note
- This is a single-owner bootstrap for a fresh project. After the first account exists, public sign-ups cannot become administrators.
*/

CREATE OR REPLACE FUNCTION public.handle_new_profile()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_role text;
BEGIN
  v_role := CASE WHEN EXISTS (SELECT 1 FROM public.profiles) THEN 'customer' ELSE 'admin' END;
  INSERT INTO public.profiles (id, full_name, role)
  VALUES (new.id, new.raw_user_meta_data ->> 'full_name', v_role)
  ON CONFLICT (id) DO NOTHING;
  RETURN new;
END;
$$;
