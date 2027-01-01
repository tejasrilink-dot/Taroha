# Booking workflow Edge Function

The `booking-workflow` function handles admin approval, payment-link access,
private proof uploads, payment review, UPI settings, and transactional email
notifications through the Gmail Apps Script gateway.
It uses the Supabase service-role key only in the Edge Function environment;
never add that key to the Vite app or a `VITE_*` variable.

## Deployment configuration

These workflow migrations depend on the checked-in base schema and
`20261122150000_individual_reading_line_items.sql`; apply migrations in order
only after reviewing the SQL and confirming the target project state. The
forward-only payment-settings migration removes anonymous access to the UPI
settings row while preserving administrator reads. Apply it before enabling
payment links. The explicit send/resend flow also requires
`20270101010000_track_admin_booking_deliveries.sql` before deploying the Edge
Function changes:

```powershell
supabase functions deploy booking-workflow
supabase secrets set PUBLIC_SITE_URL=https://your-site.example
```

Supabase provides `SUPABASE_URL`, `SUPABASE_ANON_KEY`, and
`SUPABASE_SERVICE_ROLE_KEY` to Edge Functions. Do not copy their values into
source files or commit them.

Set `GMAIL_GATEWAY_URL` and `GMAIL_GATEWAY_SECRET` as Supabase Edge Function
secrets using the secure Supabase CLI or dashboard. Do not put their values in
source files or commit them.

Set `PUBLIC_SITE_URL` to the HTTPS origin serving the frontend; payment links
use the root URL and the frontend reads the `payment` query parameter there.
Configure the Gmail Apps Script gateway before enabling customer email.
Approval emails, payment-link emails, and payment-confirmation emails are
recorded in `workflow_email_events`. A service-role-only claim function
serializes send attempts; pending attempts block duplicates and interrupted
attempts become `uncertain` instead of being blindly resent. The admin can
retry failed attempts or intentionally resend a sent/uncertain email from the
Bookings tab. Payment-link retries rotate the active token before delivery.

The `taroha-payment-proofs` storage bucket is private. The function validates
image type/size, uploads proofs with server credentials, and returns short-lived
signed URLs only to the payment-link holder (for the configured UPI QR) or a
verified administrator (for payment proofs).

## Payment setup

After deployment, set the real UPI ID and payee name in Admin → Payment setup.
The migration intentionally clears the checked-in placeholder UPI ID. Do not
enable customer payments until these details and the Gmail email gateway are verified.
Payment-link expiry defaults to 24 hours and can be configured from 1 to 720
hours.
