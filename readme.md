TAROHA — Final launch checklist
8
Completed milestones

3
Partially completed

5
Pending milestones


Phase 1 — Database and security
- Done
   Create all 13 core database tables.
- Done
   Configure RLS and database access policies.
- Done
   Configure admin authentication and roles.
- Done
   Configure availability and appointment slots.
- Done
   Configure individual reading line items and combined pricing.
- Done
   Fix booking reference generation.
- Done
   Apply booking approval and manual UPI workflow migration.
- Done
   Verify the new workflow tables, RPCs and private storage bucket.
Phase 2 — Customer website and booking
- Done
   Connect public website content to Supabase.
- Done
   Connect reading services, topics and add-ons.
- Done
   Implement multi-topic booking and pricing.
- Done
   Implement Live Call slot selection.
- Done
   Successfully test a combined ₹777 booking.
Phase 3 — Booking approval and payment workflow
- Done
   Create database approval and payment workflow.
- Done
   Complete Edge Function and frontend integration review.
- Done
   Verify secure payment-link routing.
- Done
   Verify Deno-specific compatibility.
Phase 4 — Payment and email configuration
- DONE
   Save the supplied UPI ID and upload the original PhonePe QR through the existing payment settings; the original PNG is unchanged and its storage path is configured.
- BLOCKED
   Configure the Resend API key and verified sender; the existing approval, payment, rejection and confirmation email templates are implemented. The API key and a verified sender email are still required.
- BLOCKED
   Set PUBLIC_SITE_URL, RESEND_API_KEY and RESEND_FROM_EMAIL in Supabase Edge Function secrets. No custom secrets are configured; Supabase provides its project environment values automatically. Never put the service-role key in the frontend or share it in chat.
- BLOCKED
   Deploy booking-workflow; 20261122190000_private_payment_settings.sql is already applied and its RLS policies are verified. CLI deployment needs a Supabase access token with function-write permission.
- BLOCKED
   Run the customer approval, payment submission/rejection and payment confirmation email tests after configuration and deployment.
Phase 5 — Admin dashboard
- Done
   Admin login and dashboard access.
- Pending
   Test booking approval and rejection.
- Pending
   Test payment screenshot and UTR review.
- Pending
   Test payment verification and rejection.
- Pending
   Verify slot reservation and expiry handling.
Phase 6 — Complete customer journey
- Pending
   Test booking request submission.
- Pending
   Test approval email and payment link.
- Pending
   Test UPI payment submission.
- Pending
   Test admin payment verification.
- Pending
   Test final booking confirmation email.
- Pending
   Test reading delivery and review submission.
Phase 7 — Final launch
- Pending
   Test mobile responsiveness.
- Pending
   Check all website links and navigation.
- Pending
   Check production build and deployment.
- Pending
   Final security and production readiness check.