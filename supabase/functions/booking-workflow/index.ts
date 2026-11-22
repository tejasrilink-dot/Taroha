import {
  emailShell,
  errorMessage,
  escapeHtml,
  attemptWorkflowEmail,
  createPaymentToken,
  hashToken,
  isRecord,
  jsonResponse,
  paymentPageUrl,
  requireAdmin,
  serviceClient,
} from '../_shared/workflow.ts';

type PaymentLinkDetails = {
  reference_id: string;
  total_amount: number;
  booking_status: string;
  payment_status: string;
  selected_date: string;
  expires_at: string;
  readings: Array<Record<string, unknown>>;
  addons: Array<Record<string, unknown>>;
  upi_id: string | null;
  payee_name: string | null;
  qr_storage_path: string | null;
};

function isString(value: unknown): value is string {
  return typeof value === 'string';
}

async function lookupPaymentLink(admin: ReturnType<typeof serviceClient>, token: string) {
  if (!/^[A-Za-z0-9_-]{40,50}$/.test(token)) throw new Error('This payment link is invalid or expired.');
  const tokenHash = await hashToken(token);
  const { data, error } = await admin.rpc('lookup_booking_payment_link', { p_token_hash: tokenHash });
  if (error) throw new Error(error.message);
  const row = Array.isArray(data) ? data[0] : data;
  if (!isPaymentLinkDetails(row)) throw new Error('This payment link is invalid or expired.');
  return { tokenHash, details: row };
}

function isPaymentLinkDetails(value: unknown): value is PaymentLinkDetails {
  return isRecord(value)
    && isString(value.reference_id)
    && typeof value.total_amount === 'number'
    && Number.isFinite(value.total_amount)
    && isString(value.booking_status)
    && isString(value.payment_status)
    && isString(value.selected_date)
    && isString(value.expires_at)
    && Array.isArray(value.readings)
    && value.readings.every(isRecord)
    && Array.isArray(value.addons)
    && value.addons.every(isRecord)
    && (value.upi_id === null || isString(value.upi_id))
    && (value.payee_name === null || isString(value.payee_name))
    && (value.qr_storage_path === null || isString(value.qr_storage_path));
}

async function paymentDetails(admin: ReturnType<typeof serviceClient>, token: string) {
  const { details } = await lookupPaymentLink(admin, token);
  let qrUrl: string | null = null;
  if (details.qr_storage_path) {
    const { data, error } = await admin.storage
      .from('taroha-payment-proofs')
      .createSignedUrl(details.qr_storage_path, 300);
    if (error) throw new Error(`The UPI QR code could not be loaded: ${error.message}`);
    qrUrl = data.signedUrl;
  }
  return {
    reference_id: details.reference_id,
    total_amount: Number(details.total_amount),
    booking_status: details.booking_status,
    payment_status: details.payment_status,
    selected_date: details.selected_date,
    expires_at: details.expires_at,
    readings: details.readings,
    addons: details.addons,
    upi_id: details.upi_id,
    payee_name: details.payee_name,
    qr_url: qrUrl,
  };
}

function sendApprovalEmail(
  admin: ReturnType<typeof serviceClient>,
  booking: { id: string; reference_id: string; customer_name: string; customer_email: string; total_amount: number },
  link: string,
  expiresAt: string,
) {
  const deadline = new Date(expiresAt).toLocaleString('en-IN', {
    dateStyle: 'medium',
    timeStyle: 'short',
    timeZone: 'Asia/Kolkata',
  });
  const content = `<p>Hello ${escapeHtml(booking.customer_name)},</p><p>Your booking request <strong>${escapeHtml(booking.reference_id)}</strong> has been approved. Complete the combined payment of <strong>₹${Number(booking.total_amount).toLocaleString('en-IN')}</strong> using the secure link below.</p><p><a href="${escapeHtml(link)}" style="display:inline-block;padding:12px 18px;background:#423a33;color:#fff;text-decoration:none">View payment instructions</a></p><p>Please submit your UTR/reference and payment screenshot before <strong>${escapeHtml(deadline)}</strong>. Your booking is confirmed only after Taroha verifies the payment.</p>`;
  return attemptWorkflowEmail(
    admin,
    { booking_id: booking.id, event_type: 'request_approved' },
    booking.customer_email,
    `Your Taroha request is approved · ${booking.reference_id}`,
    emailShell('Your request is approved', content),
    `Hello ${booking.customer_name}, your booking ${booking.reference_id} is approved. Pay ₹${Number(booking.total_amount).toLocaleString('en-IN')} at ${link} before ${deadline}. Your booking is confirmed after payment verification.`,
  );
}

function requireText(value: unknown, label: string, maximum = 1000) {
  if (!isString(value) || !value.trim() || value.trim().length > maximum) {
    throw new Error(`${label} is required and must be no more than ${maximum} characters.`);
  }
  return value.trim();
}

async function imageExtension(file: File) {
  if (file.size < 12 || file.size > 5 * 1024 * 1024) return null;
  const bytes = new Uint8Array(await file.slice(0, 12).arrayBuffer());
  const png = bytes[0] === 0x89 && bytes[1] === 0x50 && bytes[2] === 0x4e && bytes[3] === 0x47;
  const jpeg = bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;
  const webp = String.fromCharCode(...bytes.slice(0, 4)) === 'RIFF'
    && String.fromCharCode(...bytes.slice(8, 12)) === 'WEBP';
  if (file.type === 'image/png' && png) return 'png';
  if (file.type === 'image/jpeg' && jpeg) return 'jpg';
  if (file.type === 'image/webp' && webp) return 'webp';
  return null;
}

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('ok', { headers: {
    'Access-Control-Allow-Origin': '*',
    'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
    'Access-Control-Allow-Methods': 'POST, OPTIONS',
  } });
  if (request.method !== 'POST') return jsonResponse(405, { error: 'Use POST for this endpoint.' });

  try {
    const admin = serviceClient();
    const contentType = request.headers.get('Content-Type') ?? '';
    if (contentType.includes('multipart/form-data')) {
      const form = await request.formData();
      const action = form.get('action');
      if (action === 'submit_payment') {
        const token = requireText(form.get('token'), 'Payment link');
        const utr = requireText(form.get('utr_reference'), 'UTR/reference', 100);
        const file = form.get('proof');
        if (!(file instanceof File)) throw new Error('Choose a payment screenshot to continue.');
        const extension = await imageExtension(file);
        if (!extension) {
          throw new Error('Upload a JPG, PNG, or WebP payment screenshot up to 5 MB.');
        }
        const { details, tokenHash } = await lookupPaymentLink(admin, token);
        if (details.booking_status !== 'awaiting_payment' || details.payment_status === 'submitted') {
          throw new Error('This booking already has a payment awaiting review.');
        }
        const { data: linkRow, error: linkError } = await admin
          .from('booking_payment_links')
          .select('booking_id')
          .eq('token_hash', tokenHash)
          .is('revoked_at', null)
          .maybeSingle();
        if (linkError) throw new Error(`The payment reservation could not be checked: ${linkError.message}`);
        if (!linkRow) throw new Error('This payment link is invalid or expired.');
        const path = `${linkRow.booking_id}/${crypto.randomUUID()}.${extension}`;
        const { error: uploadError } = await admin.storage
          .from('taroha-payment-proofs')
          .upload(path, file, { contentType: file.type, upsert: false });
        if (uploadError) throw new Error(`Payment proof could not be stored: ${uploadError.message}`);

        const { data, error } = await admin.rpc('submit_booking_payment', {
          p_token_hash: tokenHash,
          p_utr_reference: utr,
          p_screenshot_path: path,
        });
        if (error) {
          const { error: cleanupError } = await admin.storage.from('taroha-payment-proofs').remove([path]);
          const cleanupMessage = cleanupError ? ` Uploaded file cleanup also failed: ${cleanupError.message}` : '';
          throw new Error(`${error.message}${cleanupMessage}`);
        }
        const receipt = Array.isArray(data) ? data[0] : data;
        if (!isRecord(receipt)
          || !isString(receipt.booking_id)
          || !isString(receipt.payment_id)
          || !isString(receipt.reference_id)) {
          throw new Error('Payment was submitted, but its confirmation could not be loaded. Contact Taroha before resubmitting.');
        }
        const { data: booking, error: bookingError } = await admin
          .from('bookings')
          .select('id, reference_id, customer_name, customer_email')
          .eq('id', receipt.booking_id)
          .single();
        const emailError = bookingError
          ? `Payment was submitted, but its confirmation email details could not be loaded: ${bookingError.message}`
          : await attemptWorkflowEmail(
            admin,
            { booking_id: booking.id, payment_id: receipt.payment_id, event_type: 'payment_submitted' },
            booking.customer_email,
            `Payment received · ${booking.reference_id}`,
            emailShell('Payment received', `<p>Hello ${escapeHtml(booking.customer_name)},</p><p>Your payment details for <strong>${escapeHtml(booking.reference_id)}</strong> have been received. Taroha will review the UTR and proof. Your appointment is not confirmed until verification is complete.</p>`),
            `Your payment for ${booking.reference_id} has been received and is awaiting verification. Your appointment is not confirmed yet.`,
          );
        return jsonResponse(200, {
          ok: true,
          reference_id: receipt.reference_id,
          payment_status: 'submitted',
          email_sent: !emailError,
          email_error: emailError || null,
        });
      }

      if (action === 'admin_upload_qr') {
        await requireAdmin(request, admin);
        const file = form.get('qr_image');
        if (!(file instanceof File)) {
          throw new Error('Upload a JPG, PNG, or WebP QR image up to 5 MB.');
        }
        const extension = await imageExtension(file);
        if (!extension) throw new Error('Upload a JPG, PNG, or WebP QR image up to 5 MB.');
        const path = `settings/upi-${crypto.randomUUID()}.${extension}`;
        const { error: uploadError } = await admin.storage.from('taroha-payment-proofs')
          .upload(path, file, { contentType: file.type, upsert: false });
        if (uploadError) throw new Error(`UPI QR upload failed: ${uploadError.message}`);
        const { data: current, error: readError } = await admin
          .from('business_settings').select('value').eq('key', 'payments').maybeSingle();
        if (readError) throw new Error(`Payment settings could not be loaded: ${readError.message}`);
        const values = isRecord(current?.value) ? current.value : {};
        const { error: updateError } = await admin.from('business_settings').upsert({
          key: 'payments',
          value: { ...values, qr_storage_path: path },
        });
        if (updateError) throw new Error(`QR was uploaded but payment settings could not be saved: ${updateError.message}`);
        return jsonResponse(200, { ok: true });
      }

      return jsonResponse(400, { error: 'Unsupported form action.' });
    }

    const body: unknown = await request.json();
    if (!isRecord(body) || !isString(body.action)) return jsonResponse(400, { error: 'A valid action is required.' });
    const action = body.action;

    if (action === 'payment_details') {
      if (!isString(body.token)) return jsonResponse(400, { error: 'The payment link is invalid or expired.' });
      const details = await paymentDetails(admin, body.token);
      return jsonResponse(200, { ok: true, details });
    }

    await requireAdmin(request, admin);

    if (action === 'admin_cleanup_expired') {
      const { data, error } = await admin.rpc('get_expired_payment_reservations');
      if (error) throw new Error(`Expired reservations could not be released: ${error.message}`);
      return jsonResponse(200, { ok: true, expired_count: data });
    }

    if (action === 'admin_update_payment_settings') {
      const upiId = typeof body.upi_id === 'string' ? body.upi_id.trim() : '';
      const payeeName = typeof body.payee_name === 'string' ? body.payee_name.trim() : '';
      const hours = Number(body.payment_expiry_hours);
      if (upiId.length > 200 || payeeName.length > 120 || !Number.isInteger(hours) || hours < 1 || hours > 720) {
        throw new Error('Enter a valid UPI ID, payee name, and payment deadline between 1 and 720 hours.');
      }
      const { data: current, error: readError } = await admin
        .from('business_settings').select('value').eq('key', 'payments').maybeSingle();
      if (readError) throw new Error(`Payment settings could not be loaded: ${readError.message}`);
      const values = isRecord(current?.value) ? current.value : {};
      const { error } = await admin.from('business_settings').upsert({
        key: 'payments',
        value: { ...values, upi_id: upiId, payee_name: payeeName, payment_expiry_hours: hours },
      });
      if (error) throw new Error(`Payment settings could not be saved: ${error.message}`);
      return jsonResponse(200, { ok: true });
    }

    if (action === 'admin_approve_request' || action === 'admin_resend_approval') {
      const bookingId = requireText(body.booking_id, 'Booking ID', 80);
      const { data: booking, error: bookingError } = await admin
        .from('bookings')
        .select('id, reference_id, customer_name, customer_email, total_amount, status, reservation_expires_at')
        .eq('id', bookingId)
        .single();
      if (bookingError) throw new Error(`Booking could not be loaded: ${bookingError.message}`);
      const { data: setting, error: settingError } = await admin
        .from('business_settings').select('value').eq('key', 'payments').maybeSingle();
      if (settingError) throw new Error(`Payment settings could not be loaded: ${settingError.message}`);
      const settingValue = isRecord(setting?.value) ? setting.value : {};
      if (typeof settingValue.upi_id !== 'string' || !settingValue.upi_id.trim()) {
        throw new Error('Configure the real UPI ID in Admin → Payment setup before sending a payment link.');
      }
      const token = createPaymentToken();
      const tokenHash = await hashToken(token);
      const link = paymentPageUrl(token);
      let expiresAt: string;
      if (action === 'admin_approve_request') {
        const hours = Number(settingValue.payment_expiry_hours);
        const validHours = Number.isInteger(hours) && hours >= 1 && hours <= 720 ? hours : 24;
        expiresAt = new Date(Date.now() + validHours * 60 * 60 * 1000).toISOString();
        const { data, error } = await admin.rpc('admin_approve_booking_request', {
          p_booking_id: bookingId,
          p_token_hash: tokenHash,
          p_expires_at: expiresAt,
          p_approval_note: typeof body.note === 'string' ? body.note.trim().slice(0, 1000) || null : null,
        });
        if (error) throw new Error(error.message);
        const approval = Array.isArray(data) ? data[0] : data;
        if (!isRecord(approval) || approval.reference_id !== booking.reference_id || !isString(approval.expires_at)
          || !Number.isFinite(Date.parse(approval.expires_at))) {
          throw new Error('The request was approved, but its payment-link details could not be confirmed. Refresh the booking and resend the link.');
        }
        expiresAt = approval.expires_at;
      } else {
        if (typeof booking.reservation_expires_at !== 'string') throw new Error('This booking has no active payment deadline.');
        const { data, error } = await admin.rpc('rotate_booking_payment_link', {
          p_booking_id: bookingId,
          p_token_hash: tokenHash,
        });
        if (error) throw new Error(error.message);
        const rotation = Array.isArray(data) ? data[0] : data;
        if (!isRecord(rotation) || rotation.reference_id !== booking.reference_id || !isString(rotation.expires_at)
          || !Number.isFinite(Date.parse(rotation.expires_at))) {
          throw new Error('The payment link was rotated, but its details could not be confirmed. Refresh the booking and resend the link.');
        }
        expiresAt = rotation.expires_at;
      }
      const emailError = await sendApprovalEmail(admin, booking, link, expiresAt);
      return jsonResponse(200, {
        ok: true,
        email_sent: !emailError,
        email_error: emailError || null,
        expires_at: expiresAt,
      });
    }

    if (action === 'admin_reject_request') {
      const bookingId = requireText(body.booking_id, 'Booking ID', 80);
      const reason = typeof body.reason === 'string' ? body.reason.trim().slice(0, 1000) : '';
      const { error } = await admin.rpc('admin_reject_booking_request', {
        p_booking_id: bookingId,
        p_reason: reason || null,
      });
      if (error) throw new Error(error.message);
      const { data: booking, error: bookingError } = await admin
        .from('bookings')
        .select('id, reference_id, customer_name, customer_email')
        .eq('id', bookingId)
        .single();
      if (bookingError) {
        return jsonResponse(200, { ok: true, email_sent: false, email_error: `Request was rejected, but its email details could not be loaded: ${bookingError.message}` });
      }
      const emailError = await attemptWorkflowEmail(
        admin,
        { booking_id: booking.id, event_type: 'request_rejected' },
        booking.customer_email,
        `Booking request update · ${booking.reference_id}`,
        emailShell('An update on your request', `<p>Hello ${escapeHtml(booking.customer_name)},</p><p>We are unable to approve booking request <strong>${escapeHtml(booking.reference_id)}</strong> at this time.</p>${reason ? `<p>${escapeHtml(reason)}</p>` : ''}<p>Please contact Taroha if you would like help with another date.</p>`),
        `We are unable to approve booking request ${booking.reference_id} at this time.${reason ? ` ${reason}` : ''}`,
      );
      return jsonResponse(200, { ok: true, email_sent: !emailError, email_error: emailError || null });
    }

    if (action === 'admin_payment_details') {
      const paymentId = requireText(body.payment_id, 'Payment ID', 80);
      const { data: payment, error } = await admin
        .from('payments')
        .select('id, booking_id, utr_reference, amount, status, submitted_at, verified_at, rejected_at, rejection_reason, admin_note, screenshot_path')
        .eq('id', paymentId)
        .single();
      if (error) throw new Error(`Payment could not be loaded: ${error.message}`);
      let screenshotUrl: string | null = null;
      if (payment.screenshot_path) {
        const { data, error: signedUrlError } = await admin.storage
          .from('taroha-payment-proofs')
          .createSignedUrl(payment.screenshot_path, 300);
        if (signedUrlError) throw new Error(`Payment screenshot could not be opened: ${signedUrlError.message}`);
        screenshotUrl = data.signedUrl;
      }
      return jsonResponse(200, { ok: true, payment: { ...payment, screenshot_url: screenshotUrl } });
    }

    if (action === 'admin_verify_payment') {
      const paymentId = requireText(body.payment_id, 'Payment ID', 80);
      const { data: payment, error: paymentError } = await admin
        .from('payments').select('booking_id').eq('id', paymentId).single();
      if (paymentError) throw new Error(`Payment could not be loaded: ${paymentError.message}`);
      const { data, error } = await admin.rpc('admin_verify_booking_payment', { p_payment_id: paymentId });
      if (error) throw new Error(error.message);
      const verification = Array.isArray(data) ? data[0] : data;
      if (!isRecord(verification) || verification.booking_id !== payment.booking_id || !isString(verification.reference_id)
        || !isString(verification.customer_email)) {
        throw new Error('Payment was verified, but its confirmation details could not be loaded. Refresh the booking.');
      }
      const { data: booking, error: bookingError } = await admin
        .from('bookings').select('id, reference_id, customer_name, customer_email')
        .eq('id', payment.booking_id).single();
      if (bookingError) {
        return jsonResponse(200, { ok: true, email_sent: false, email_error: `Payment was verified, but confirmation email details could not be loaded: ${bookingError.message}` });
      }
      const emailError = await attemptWorkflowEmail(
        admin,
        { booking_id: booking.id, payment_id: paymentId, event_type: 'payment_verified' },
        booking.customer_email,
        `Booking confirmed · ${booking.reference_id}`,
        emailShell('Your booking is confirmed', `<p>Hello ${escapeHtml(booking.customer_name)},</p><p>Your payment has been verified and booking <strong>${escapeHtml(booking.reference_id)}</strong> is confirmed. Taroha will share any remaining appointment details separately.</p>`),
        `Your payment has been verified and booking ${booking.reference_id} is confirmed.`,
      );
      return jsonResponse(200, { ok: true, email_sent: !emailError, email_error: emailError || null });
    }

    if (action === 'admin_reject_payment') {
      const paymentId = requireText(body.payment_id, 'Payment ID', 80);
      const reason = requireText(body.reason, 'Rejection reason', 1000);
      const { data, error } = await admin.rpc('admin_reject_booking_payment', {
        p_payment_id: paymentId,
        p_reason: reason,
      });
      if (error) throw new Error(error.message);
      const booking = Array.isArray(data) ? data[0] : data;
      if (!isRecord(booking) || !isString(booking.booking_id) || !isString(booking.customer_email)
        || !isString(booking.reference_id)) {
        return jsonResponse(200, { ok: true, email_sent: false, email_error: 'Payment was rejected, but the customer email details could not be loaded.' });
      }
      const { data: bookingData, error: bookingError } = await admin
        .from('bookings').select('customer_name').eq('id', booking.booking_id).single();
      if (bookingError) {
        return jsonResponse(200, { ok: true, email_sent: false, email_error: `Payment was rejected, but its email details could not be loaded: ${bookingError.message}` });
      }
      const emailError = await attemptWorkflowEmail(
        admin,
        { booking_id: booking.booking_id, payment_id: paymentId, event_type: 'payment_rejected' },
        booking.customer_email,
        `Payment needs an update · ${String(booking.reference_id)}`,
        emailShell('Please review your payment details', `<p>Hello ${escapeHtml(bookingData.customer_name)},</p><p>The payment submitted for <strong>${escapeHtml(String(booking.reference_id))}</strong> could not be verified yet.</p><p>${escapeHtml(reason)}</p><p>Your payment link remains available until its original deadline. Please correct the details and resubmit.</p>`),
        `The payment for ${String(booking.reference_id)} could not be verified. ${reason} You can resubmit using your original payment link before its deadline.`,
      );
      return jsonResponse(200, { ok: true, email_sent: !emailError, email_error: emailError || null });
    }

    return jsonResponse(400, { error: 'Unsupported action.' });
  } catch (error) {
    const message = errorMessage(error);
    const status = /restricted|administrator access/i.test(message) ? 403 : /sign in|administrator account/i.test(message) ? 401 : 400;
    return jsonResponse(status, { error: message });
  }
});
