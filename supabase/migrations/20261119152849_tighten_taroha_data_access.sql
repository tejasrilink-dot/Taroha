/*
# Tighten TAROHA data access grants

1. Security changes
- Removes broad default anon/authenticated table permissions from all TAROHA tables.
- Re-grants only the public reads and writes required by the customer website.
- Keeps bookings, payments, rescheduling, profiles, and audit events unavailable to anon users.
- Restricts profile updates to the editable name column.
- Revokes direct execution of the profile trigger helper.
- Keeps the public booking RPC executable because it is the server-validated customer booking entry point.

2. Policy behavior
- Existing row-level policies remain the row-level authorization layer.
- These grants now make the database permissions match those policies instead of exposing unused verbs.
*/

REVOKE ALL ON profiles, services, guidance_topics, addons, business_settings, website_content, availability_days, appointment_slots, bookings, payments, rescheduling_requests, reviews, audit_events FROM anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.handle_new_profile() FROM PUBLIC, anon, authenticated;

GRANT SELECT ON services, guidance_topics, addons, availability_days, appointment_slots, reviews TO anon, authenticated;
GRANT SELECT ON business_settings, website_content TO anon, authenticated;
GRANT INSERT (customer_name, rating, review_text, service_id, consent_to_publish, name_display) ON reviews TO anon, authenticated;

GRANT SELECT ON profiles, bookings, payments, rescheduling_requests, audit_events TO authenticated;
GRANT UPDATE (full_name) ON profiles TO authenticated;
GRANT UPDATE ON services, guidance_topics, addons, business_settings, website_content, availability_days, appointment_slots, bookings, payments, rescheduling_requests, reviews TO authenticated;
GRANT INSERT ON audit_events TO authenticated;

GRANT EXECUTE ON FUNCTION public.submit_booking(text, text, text, uuid[], uuid, uuid[], text, text, date, uuid, boolean) TO anon, authenticated;
