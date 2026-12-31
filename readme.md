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
- DONE
   Approval, payment, rejection and confirmation emails are routed through the Gmail Apps Script gateway.
- DONE
   Configure PUBLIC_SITE_URL for payment links and keep GMAIL_GATEWAY_URL and GMAIL_GATEWAY_SECRET in Supabase Edge Function secrets. Never put secret values in the frontend or source files.
- DONE
   Deploy booking-workflow and configure the Vercel frontend. 20261122190000_private_payment_settings.sql is applied and verified; the deployed frontend now reaches the Edge Function and invalid payment tokens are rejected.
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

Offer campaign
- Apply `supabase/migrations/20261223221500_manage_simple_offers.sql` before deploying the updated frontend and `booking-workflow` Edge Function.
- Use Admin → Manage Offer to set one coupon code, its 1–99% discount, and active status. Only Detailed Voice Reading and Live Call Session line items are discounted.
- The initial campaign permits 20 verified payment redemptions, with one redemption per normalized customer email. The limit is fixed in the database.
- Payments continue through the existing manual UPI flow. The discounted total is shown in payment instructions and must match the amount verified by an administrator.
- The payment page also opens a UPI app with the backend-calculated final amount prefilled. This remains manual UPI payment and verification; there is no automated payment-gateway integration.

Customer experiences and contact email
- Apply `supabase/migrations/20261223230000_publish_reviews_and_update_contact.sql` before deploying the updated frontend and `booking-workflow` Edge Function.
- New reviews require publication consent and valid name/review lengths, publish immediately, and can only be deleted by an authenticated Taroha administrator. The database retains legacy pending/rejected records; valid consented pending reviews are published by the migration.
- The official email is `taroha.official@gmail.com` in the website footer/contact page and booking notification templates.
- The supplied reader photograph is stored at `public/images/taroha-reader.jpeg`. The migration fills the existing `founder.portrait` field with `/images/taroha-reader.jpeg` only when that field is blank; any existing portrait URL is preserved.