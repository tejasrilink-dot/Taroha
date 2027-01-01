import { useCallback, useEffect, useState, type FormEvent } from 'react';
import { AlertCircle, CheckCircle2, Clock3, LoaderCircle, Upload, X } from 'lucide-react';
import { supabase } from '@/lib/supabase';
import { parsePaymentTotals } from '@/lib/paymentTotals';
import {
  compareWorkflowEmailEventTimestamps,
  getUnresolvedWorkflowEmailEvents,
  type WorkflowEmailDeliveryEvent,
} from '@/lib/emailDeliveryStatus';
import type { BookingRecord } from '@/types';

type PaymentDetails = {
  reference_id: string;
  original_total_amount: number;
  discount_amount: number;
  offer_code: string | null;
  total_amount: number;
  booking_status: string;
  payment_status: string;
  selected_date: string;
  expires_at: string;
  readings: Array<{
    topic?: string;
    format?: string;
    price?: number;
    slot_starts_at?: string | null;
    slot_ends_at?: string | null;
  }>;
  addons: Array<{ name?: string; price?: number }>;
  upi_id: string | null;
  payee_name: string | null;
  qr_url: string | null;
};

type PaymentReview = {
  id: string;
  utr_reference: string;
  amount: number;
  status: string;
  submitted_at: string;
  rejection_reason: string | null;
  screenshot_url: string | null;
};

export type WorkflowModalMode = 'approve' | 'reject_request' | 'review_payment';

export type WorkflowBooking = BookingRecord & {
  payments?: Array<{
    id: string;
    status: string;
    utr_reference: string;
    amount: number;
    submitted_at: string;
    verified_at?: string | null;
    rejected_at?: string | null;
  }>;
  booking_line_items?: Array<{
    id: string;
    reading_order: number;
    price_at_booking: number;
    question: string;
    slot_id: string | null;
    guidance_topics?: { name: string } | null;
    services?: { name: string; slug: string; duration_minutes: number | null } | null;
    appointment_slots?: { starts_at: string; ends_at: string } | null;
  }>;
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

async function messageOf(error: unknown, fallback: string) {
  if (isRecord(error) && error.context instanceof Response) {
    try {
      const payload: unknown = await error.context.clone().json();
      if (isRecord(payload) && typeof payload.error === 'string' && payload.error.trim()) {
        return payload.error;
      }
    } catch {
      // Some platform errors do not include a JSON response body.
    }
  }
  return error instanceof Error && error.message ? error.message : fallback;
}

function parsePaymentDetails(value: Record<string, unknown>): PaymentDetails | null {
  const totals = parsePaymentTotals(value);
  if (!totals
    || typeof value.reference_id !== 'string'
    || typeof value.booking_status !== 'string'
    || typeof value.payment_status !== 'string'
    || typeof value.selected_date !== 'string'
    || typeof value.expires_at !== 'string'
    || !Array.isArray(value.readings)
    || !Array.isArray(value.addons)
    || (value.upi_id !== null && typeof value.upi_id !== 'string')
    || (value.payee_name !== null && typeof value.payee_name !== 'string')
    || (value.qr_url !== null && typeof value.qr_url !== 'string')) return null;
  const readings: PaymentDetails['readings'] = [];
  for (const entry of value.readings) {
    if (!isRecord(entry)
      || (entry.topic !== undefined && typeof entry.topic !== 'string')
      || (entry.format !== undefined && typeof entry.format !== 'string')
      || (entry.price !== undefined && !Number.isFinite(Number(entry.price)))
      || (entry.slot_starts_at !== undefined && entry.slot_starts_at !== null && typeof entry.slot_starts_at !== 'string')
      || (entry.slot_ends_at !== undefined && entry.slot_ends_at !== null && typeof entry.slot_ends_at !== 'string')) return null;
    readings.push({
      topic: typeof entry.topic === 'string' ? entry.topic : undefined,
      format: typeof entry.format === 'string' ? entry.format : undefined,
      price: entry.price === undefined ? undefined : Number(entry.price),
      slot_starts_at: typeof entry.slot_starts_at === 'string' ? entry.slot_starts_at : null,
      slot_ends_at: typeof entry.slot_ends_at === 'string' ? entry.slot_ends_at : null,
    });
  }
  const addons: PaymentDetails['addons'] = [];
  for (const entry of value.addons) {
    if (!isRecord(entry)
      || (entry.name !== undefined && typeof entry.name !== 'string')
      || (entry.price !== undefined && !Number.isFinite(Number(entry.price)))) return null;
    addons.push({
      name: typeof entry.name === 'string' ? entry.name : undefined,
      price: entry.price === undefined ? undefined : Number(entry.price),
    });
  }
  return {
    reference_id: value.reference_id,
    ...totals,
    booking_status: value.booking_status,
    payment_status: value.payment_status,
    selected_date: value.selected_date,
    expires_at: value.expires_at,
    readings,
    addons,
    upi_id: typeof value.upi_id === 'string' ? value.upi_id : null,
    payee_name: typeof value.payee_name === 'string' ? value.payee_name : null,
    qr_url: typeof value.qr_url === 'string' ? value.qr_url : null,
  };
}

async function invokeWorkflow(action: string, values: Record<string, unknown> = {}) {
  const { data, error } = await supabase.functions.invoke('booking-workflow', {
    body: { action, ...values },
  });
  if (error) throw new Error(error.message);
  if (!isRecord(data) || data.ok !== true) {
    throw new Error(isRecord(data) && typeof data.error === 'string' ? data.error : 'The request could not be completed.');
  }
  return data;
}

const money = (amount: number) => `₹${amount.toLocaleString('en-IN')}`;
const slotFormatter = new Intl.DateTimeFormat('en-IN', {
  hour: 'numeric',
  minute: '2-digit',
  timeZone: 'Asia/Kolkata',
});

function slotTime(value: string) {
  return slotFormatter.format(new Date(value));
}

function upiPaymentLink(details: PaymentDetails) {
  if (!details.upi_id) return '';
  const params = new URLSearchParams({
    pa: details.upi_id,
    pn: details.payee_name || 'Taroha',
    am: Number(details.total_amount).toFixed(2),
    cu: 'INR',
    tn: `Taroha booking ${details.reference_id}`,
  });
  return `upi://pay?${params.toString()}`;
}

function emailEventPageFilter(
  cursor: Pick<WorkflowEmailDeliveryEvent, 'created_at' | 'id'> | null,
  upperBound: Pick<WorkflowEmailDeliveryEvent, 'created_at' | 'id'>,
) {
  const upperTime = upperBound.created_at;
  if (!cursor) {
    return `created_at.lt.${upperTime},and(created_at.eq.${upperTime},id.lte.${upperBound.id})`;
  }

  const cursorTime = cursor.created_at;
  const timestampComparison = compareWorkflowEmailEventTimestamps(cursorTime, upperTime);
  if (timestampComparison === null) {
    throw new Error('Email event history contains an invalid timestamp.');
  }
  if (timestampComparison === 0) {
    return `and(created_at.eq.${upperTime},id.gt.${cursor.id},id.lte.${upperBound.id})`;
  }

  return [
    `and(created_at.eq.${cursorTime},id.gt.${cursor.id})`,
    `and(created_at.gt.${cursorTime},created_at.lt.${upperTime})`,
    `and(created_at.eq.${upperTime},id.lte.${upperBound.id})`,
  ].join(',');
}

export function BookingPaymentPage({ token, onReturnHome }: { token: string; onReturnHome: () => void }) {
  const [details, setDetails] = useState<PaymentDetails | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [utr, setUtr] = useState('');
  const [proof, setProof] = useState<File | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [submitted, setSubmitted] = useState(false);
  const [emailWarning, setEmailWarning] = useState('');

  const load = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      const { data, error: invokeError } = await supabase.functions.invoke('booking-workflow', {
        body: { action: 'payment_details', token },
      });
      if (invokeError) throw invokeError;
      if (!isRecord(data) || data.ok !== true || !isRecord(data.details)) {
        throw new Error(isRecord(data) && typeof data.error === 'string' ? data.error : 'This payment link is invalid or expired.');
      }
      const parsed = parsePaymentDetails(data.details);
      if (!parsed) {
        throw new Error('Payment instructions could not be safely loaded. Contact Taroha before paying.');
      }
      setDetails(parsed);
    } catch (loadError) {
      setError(await messageOf(loadError, 'Payment instructions could not be loaded.'));
    } finally {
      setLoading(false);
    }
  }, [token]);

  useEffect(() => {
    void load();
  }, [load]);

  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (!proof) {
      setError('Add a screenshot or image of your payment confirmation.');
      return;
    }
    setSubmitting(true);
    setError('');
    try {
      const form = new FormData();
      form.set('action', 'submit_payment');
      form.set('token', token);
      form.set('utr_reference', utr.trim());
      form.set('proof', proof);
      const { data, error: invokeError } = await supabase.functions.invoke('booking-workflow', { body: form });
      if (invokeError) throw invokeError;
      if (!isRecord(data) || data.ok !== true) {
        throw new Error(isRecord(data) && typeof data.error === 'string' ? data.error : 'Payment details could not be submitted.');
      }
      setSubmitted(true);
      setEmailWarning(typeof data.email_error === 'string' ? data.email_error : '');
      setDetails(current => current ? { ...current, booking_status: 'payment_submitted', payment_status: 'submitted' } : current);
    } catch (submitError) {
      setError(await messageOf(submitError, 'Payment details could not be submitted. Please try again.'));
    } finally {
      setSubmitting(false);
    }
  };

  return <main className="page-shell payment-page">
    <section className="payment-panel">
      <button className="payment-brand" onClick={onReturnHome}>TAROHA</button>
      {loading ? <div className="loading-state"><LoaderCircle className="spin" size={22} /> Loading secure payment instructions…</div>
        : error && !details ? <div className="payment-state-error"><AlertCircle size={23} /><h1>Payment link unavailable</h1><p>{error}</p><button onClick={() => void load()}>Try again</button></div>
          : details && <>
            <p className="eyebrow">Booking {details.reference_id}</p>
            <h1>Complete your payment.</h1>
            <p className="payment-lede">Your request is approved. Submit the combined payment and proof before the deadline. Taroha will confirm your booking after verification.</p>
            <div className="payment-deadline"><Clock3 size={16} /><span>Deadline: {new Date(details.expires_at).toLocaleString('en-IN', { dateStyle: 'medium', timeStyle: 'short', timeZone: 'Asia/Kolkata' })} IST</span></div>
            <div className="payment-order">
              <p className="eyebrow">Order summary</p>
              {details.readings.map((reading, index) => <article className="payment-order-line" key={`${reading.topic}-${index}`}>
                <div><strong>{reading.topic ?? 'Reading'}</strong><span>{reading.format ?? 'Reading format'}</span>
                  {reading.slot_starts_at && reading.slot_ends_at && <small>{new Date(`${details.selected_date}T00:00:00`).toLocaleDateString('en-IN', { day: 'numeric', month: 'long', year: 'numeric' })} · {slotTime(reading.slot_starts_at)} – {slotTime(reading.slot_ends_at)}</small>}
                </div>
                <b>{money(Number(reading.price ?? 0))}</b>
              </article>)}
              {details.addons.map((addon, index) => <div className="payment-order-addon" key={`${addon.name}-${index}`}><span>{addon.name ?? 'Add-on'}</span><b>{money(Number(addon.price ?? 0))}</b></div>)}
              {details.discount_amount > 0 && <>
                <div className="payment-order-addon"><span>Original total</span><b>{money(details.original_total_amount)}</b></div>
                <div className="payment-order-addon"><span>Offer{details.offer_code ? ` · ${details.offer_code}` : ''}</span><b>−{money(details.discount_amount)}</b></div>
              </>}
              <div className="payment-grand-total"><span>Final payable amount</span><strong>{money(Number(details.total_amount))}</strong></div>
            </div>
            {details.payment_status === 'paid' || details.booking_status === 'confirmed'
              ? <div className="payment-status success"><CheckCircle2 size={20} /><span>Your payment is verified and booking is confirmed.</span></div>
              : details.booking_status === 'payment_submitted' || details.payment_status === 'submitted' || submitted
                ? <div className="payment-status"><CheckCircle2 size={20} /><span>Your payment details have been submitted and are awaiting Taroha’s review.</span></div>
                : <form className="payment-submit-form" onSubmit={submit}>
                  <p className="eyebrow">Pay using UPI</p>
                  {details.qr_url && <img className="payment-qr" src={details.qr_url} alt="Taroha UPI payment QR code" referrerPolicy="no-referrer" />}
                  {details.upi_id
                    ? <div className="upi-details"><span>UPI ID</span><strong>{details.upi_id}</strong>{details.payee_name && <small>Payee: {details.payee_name}</small>}</div>
                    : <p className="payment-config-warning">UPI instructions have not been configured yet. Please contact Taroha before making a payment.</p>}
                  {details.upi_id && <a className="button button-dark upi-pay-link" href={upiPaymentLink(details)}>Pay {money(Number(details.total_amount))} in a UPI app</a>}
                  {details.upi_id && <p className="payment-privacy-note">The UPI app will open with the final payable amount prefilled. Please confirm the amount before paying.</p>}
                  <label>UTR or transaction reference<input required minLength={6} maxLength={100} value={utr} onChange={event => setUtr(event.target.value)} placeholder="Enter your UPI transaction reference" /></label>
                  <label className="proof-upload">Payment screenshot<input required type="file" accept="image/jpeg,image/png,image/webp" onChange={event => setProof(event.target.files?.[0] ?? null)} /><span><Upload size={15} />{proof ? proof.name : 'Choose JPG, PNG, or WebP (up to 5 MB)'}</span></label>
                  <p className="payment-privacy-note">Your screenshot is stored in private storage and visible only to Taroha administrators.</p>
                  {error && <p className="form-error" role="alert"><AlertCircle size={15} /> {error}</p>}
                  {emailWarning && <p className="form-error" role="alert"><AlertCircle size={15} /> Your payment was submitted, but we could not send the email confirmation: {emailWarning}</p>}
                  <button type="submit" className="button button-dark" disabled={submitting || !details.upi_id}>{submitting ? 'Submitting…' : 'Submit payment details'}</button>
                </form>}
            {submitted && emailWarning && <p className="form-error" role="alert"><AlertCircle size={15} /> Payment was submitted, but email delivery failed. Taroha has the submission and will review it.</p>}
          </>}
    </section>
  </main>;
}

export function BookingWorkflowModal({
  booking,
  mode,
  onClose,
  onDone,
}: {
  booking: WorkflowBooking;
  mode: WorkflowModalMode;
  onClose: () => void;
  onDone: (notice?: { type: 'success' | 'error'; message: string }) => void;
}) {
  const payment = booking.payments?.find(item => item.status === 'submitted');
  const paymentId = payment?.id;
  const [paymentDetails, setPaymentDetails] = useState<PaymentReview | null>(null);
  const [reason, setReason] = useState('');
  const [note, setNote] = useState('');
  const [loading, setLoading] = useState(mode === 'review_payment');
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState('');
  const [emailWarning, setEmailWarning] = useState('');
  const title = mode === 'approve' ? 'Approve booking request'
    : mode === 'reject_request' ? 'Decline booking request' : 'Review submitted payment';

  useEffect(() => {
    if (mode !== 'review_payment' || !paymentId) {
      setLoading(false);
      return;
    }
    let active = true;
    const load = async () => {
      try {
        const data = await invokeWorkflow('admin_payment_details', { payment_id: paymentId });
        if (active && isRecord(data.payment)) setPaymentDetails(data.payment as PaymentReview);
      } catch (loadError) {
        if (active) setError(await messageOf(loadError, 'Payment details could not be loaded.'));
      } finally {
        if (active) setLoading(false);
      }
    };
    void load();
    return () => { active = false; };
  }, [mode, paymentId]);

  const run = async (action: string, values: Record<string, unknown>, successMessage: string) => {
    setSaving(true);
    setError('');
    try {
      const data = await invokeWorkflow(action, values);
      const warning = typeof data.email_error === 'string' ? data.email_error : '';
      setEmailWarning(warning);
      onDone({
        type: 'success',
        message: warning ? `${successMessage} Follow-up email: ${warning}` : successMessage,
      });
      onClose();
    } catch (actionError) {
      const message = await messageOf(actionError, 'The booking update could not be saved.');
      setError(message);
      onDone({ type: 'error', message });
    } finally {
      setSaving(false);
    }
  };

  const submit = () => {
    if (saving) return;
    if (mode === 'approve') void run('admin_approve_request', { booking_id: booking.id, note }, 'Booking approved. Send the approval email and payment link as separate steps.');
    if (mode === 'reject_request') void run('admin_reject_request', { booking_id: booking.id, reason }, 'Booking request declined.');
    if (mode === 'review_payment' && payment) {
      if (reason.trim()) void run('admin_reject_payment', { payment_id: payment.id, reason }, 'Payment marked Failed.');
      else void run('admin_verify_payment', { payment_id: payment.id }, 'Payment Verified ✓ Booking confirmed.');
    }
  };

  return <div className="workflow-modal-backdrop" role="presentation" onMouseDown={event => { if (event.target === event.currentTarget) onClose(); }}>
    <section className="workflow-modal" role="dialog" aria-modal="true" aria-labelledby="workflow-modal-title">
      <button className="workflow-modal-close" onClick={onClose} aria-label="Close"><X size={19} /></button>
      <p className="eyebrow">{booking.reference_id}</p>
      <h2 id="workflow-modal-title">{title}</h2>
      <p className="workflow-customer">{booking.customer_name} · {booking.customer_email} · {money(Number(booking.total_amount))}</p>
      {mode === 'approve' && <><p>Approving reserves the selected appointment slots. You can send the approval email and private UPI payment link as separate tracked actions after approval. The booking remains unconfirmed until payment is verified.</p><label>Note for your records <span className="optional">optional</span><textarea rows={3} value={note} onChange={event => setNote(event.target.value)} maxLength={1000} /></label></>}
      {mode === 'reject_request' && <><p>Declining releases the request without changing its appointment records.</p><label>Reason to share with the customer <span className="optional">optional</span><textarea rows={3} value={reason} onChange={event => setReason(event.target.value)} maxLength={1000} /></label></>}
      {mode === 'review_payment' && <div className="payment-review-details">
        {loading ? <div className="loading-state"><LoaderCircle className="spin" size={18} /> Loading payment proof…</div>
          : paymentDetails ? <>
            <p><strong>UTR/reference:</strong> {paymentDetails.utr_reference}</p>
            <p><strong>Submitted:</strong> {new Date(paymentDetails.submitted_at).toLocaleString('en-IN')}</p>
            <p><strong>Submitted amount:</strong> {money(Number(paymentDetails.amount))}</p>
            {paymentDetails.screenshot_url && <a className="payment-proof-link" href={paymentDetails.screenshot_url} target="_blank" rel="noreferrer"><img className="payment-proof-preview" src={paymentDetails.screenshot_url} alt={`Payment proof for ${booking.reference_id}`} referrerPolicy="no-referrer" />Open private payment screenshot</a>}
            {paymentDetails.rejection_reason && <p><strong>Previous rejection:</strong> {paymentDetails.rejection_reason}</p>}
            <label>Rejection reason <span className="optional">leave blank to verify payment</span><textarea rows={3} value={reason} onChange={event => setReason(event.target.value)} maxLength={1000} /></label>
          </> : payment ? <p>Payment proof is unavailable.</p> : <p>No submitted payment is awaiting review.</p>}
      </div>}
      {error && <p className="form-error" role="alert"><AlertCircle size={15} /> {error}</p>}
      {emailWarning && <p className="workflow-email-warning" role="alert"><AlertCircle size={15} /> Payment was verified, but the follow-up needs attention: {emailWarning}. Refresh the booking to see its latest status.</p>}
      <div className="workflow-modal-actions">
        <button type="button" className="button button-secondary" onClick={onClose} disabled={saving}>Close</button>
        <button type="button" className="button button-dark" disabled={saving || loading || (mode === 'review_payment' && !payment)}
          onClick={submit}>
          {saving ? 'Saving…' : mode === 'approve' ? 'Approve and email payment link' : mode === 'reject_request' ? 'Decline request' : reason.trim() ? 'Reject payment and notify' : 'Verify payment and confirm'}
        </button>
      </div>
    </section>
  </div>;
}

export function PaymentSettingsAdmin() {
  const [upiId, setUpiId] = useState('');
  const [payeeName, setPayeeName] = useState('');
  const [expiryHours, setExpiryHours] = useState('24');
  const [qrFile, setQrFile] = useState<File | null>(null);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [feedback, setFeedback] = useState<{ type: 'success' | 'error'; text: string } | null>(null);

  useEffect(() => {
    let active = true;
    const load = async () => {
      const { data, error } = await supabase.from('business_settings').select('value').eq('key', 'payments').maybeSingle();
      if (!active) return;
      if (error) {
        setFeedback({ type: 'error', text: `Payment settings could not be loaded: ${error.message}` });
      } else {
        const values = isRecord(data?.value) ? data.value : {};
        setUpiId(typeof values.upi_id === 'string' ? values.upi_id : '');
        setPayeeName(typeof values.payee_name === 'string' ? values.payee_name : '');
        setExpiryHours(String(values.payment_expiry_hours ?? 24));
      }
      setLoading(false);
    };
    void load();
    return () => { active = false; };
  }, []);

  const save = async (event: FormEvent) => {
    event.preventDefault();
    setSaving(true);
    setFeedback(null);
    try {
      if (qrFile) {
        const form = new FormData();
        form.set('action', 'admin_upload_qr');
        form.set('qr_image', qrFile);
        const { data, error } = await supabase.functions.invoke('booking-workflow', { body: form });
        if (error) throw error;
        if (!isRecord(data) || data.ok !== true) throw new Error(isRecord(data) && typeof data.error === 'string' ? data.error : 'QR upload failed.');
      }
      const data = await invokeWorkflow('admin_update_payment_settings', {
        upi_id: upiId,
        payee_name: payeeName,
        payment_expiry_hours: Number(expiryHours),
      });
      if (data.ok !== true) throw new Error('Payment settings could not be saved.');
      setQrFile(null);
      setFeedback({ type: 'success', text: 'UPI payment settings saved.' });
    } catch (saveError) {
      setFeedback({ type: 'error', text: await messageOf(saveError, 'Payment settings could not be saved.') });
    } finally {
      setSaving(false);
    }
  };

  return <div className="admin-content">
    <section className="admin-panel payment-settings-panel">
      <div className="panel-heading"><div><p className="eyebrow">Manual UPI</p><h2>Payment instructions</h2></div></div>
      <p>These details are shown only on a valid, expiring payment link. Leave UPI details blank until the real account is ready.</p>
      {loading ? <div className="loading-state"><LoaderCircle className="spin" size={18} /> Loading payment settings…</div>
        : <form className="payment-settings-form" onSubmit={save}>
          <label>UPI ID<input value={upiId} onChange={event => setUpiId(event.target.value)} maxLength={200} placeholder="your-business@upi" /></label>
          <label>Payee name<input value={payeeName} onChange={event => setPayeeName(event.target.value)} maxLength={120} placeholder="Business account name" /></label>
          <label>Payment deadline (hours)<input type="number" min={1} max={720} step={1} required value={expiryHours} onChange={event => setExpiryHours(event.target.value)} /></label>
          <label className="proof-upload">UPI QR image<input type="file" accept="image/jpeg,image/png,image/webp" onChange={event => setQrFile(event.target.files?.[0] ?? null)} /><span><Upload size={15} />{qrFile ? qrFile.name : 'Optional JPG, PNG, or WebP up to 5 MB'}</span></label>
          <p className="payment-privacy-note">Screenshots and QR images are held in a private bucket. Never enter email gateway, Supabase service-role, or other secret keys here.</p>
          {feedback && <p className={feedback.type === 'success' ? 'form-message' : 'form-error'} role={feedback.type === 'success' ? 'status' : 'alert'}>{feedback.text}</p>}
          <button type="submit" className="button button-dark" disabled={saving}>{saving ? 'Saving…' : 'Save payment settings'}</button>
        </form>}
    </section>
  </div>;
}

export function EmailDeliveryFailures({ refreshKey }: { refreshKey: number }) {
  const [failures, setFailures] = useState<WorkflowEmailDeliveryEvent[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [reloadKey, setReloadKey] = useState(0);
  const [dismissedIds, setDismissedIds] = useState<Set<string>>(() => {
    try {
      const stored = window.localStorage.getItem('taroha.dismissed-email-failures');
      const parsed: unknown = stored ? JSON.parse(stored) : [];
      return new Set(Array.isArray(parsed) ? parsed.filter((id): id is string => typeof id === 'string') : []);
    } catch {
      return new Set();
    }
  });
  const refreshStatus = useCallback(() => setReloadKey(value => value + 1), []);
  const dismissFailure = useCallback((id: string) => {
    setDismissedIds(current => {
      const next = new Set(current);
      next.add(id);
      try {
        window.localStorage.setItem('taroha.dismissed-email-failures', JSON.stringify([...next]));
      } catch {
        // Keep dismissal available for this session when browser storage is unavailable.
      }
      return next;
    });
  }, []);
  useEffect(() => {
    window.addEventListener('focus', refreshStatus);
    return () => window.removeEventListener('focus', refreshStatus);
  }, [refreshStatus]);
  useEffect(() => {
    let active = true;
    setLoading(true);
    setError('');
    const load = async () => {
      const events: WorkflowEmailDeliveryEvent[] = [];
      const pageSize = 500;
      try {
        const { data: newestEvent, error: newestEventError } = await supabase
          .from('workflow_email_events')
          .select('created_at, id')
          .order('created_at', { ascending: false })
          .order('id', { ascending: false })
          .limit(1)
          .maybeSingle();
        if (newestEventError) throw newestEventError;
        if (!active) return;
        if (!newestEvent) {
          setFailures([]);
          return;
        }

        let cursor: Pick<WorkflowEmailDeliveryEvent, 'created_at' | 'id'> | null = null;
        while (true) {
          let query = supabase
            .from('workflow_email_events')
            .select('id, booking_id, payment_id, event_type, status, last_error, created_at, delivered_at')
            .lte('created_at', newestEvent.created_at)
            .order('created_at', { ascending: true })
            .order('id', { ascending: true })
            .limit(pageSize);
          query = query.or(emailEventPageFilter(cursor, newestEvent));
          const { data, error: queryError } = await query;
          if (queryError) throw queryError;
          if (!active) return;
          const page = data ?? [];
          if (!page.length) break;
          const lastEvent = page[page.length - 1];
          const upperComparison = compareWorkflowEmailEventTimestamps(
            lastEvent.created_at,
            newestEvent.created_at,
          );
          if (upperComparison === null) {
            throw new Error('Email event history contains an invalid timestamp.');
          }
          if (
            upperComparison > 0
            || (upperComparison === 0 && lastEvent.id > newestEvent.id)
          ) {
            throw new Error('Email event history pagination exceeded its starting boundary.');
          }
          if (cursor) {
            const timestampComparison = compareWorkflowEmailEventTimestamps(
              lastEvent.created_at,
              cursor.created_at,
            );
            if (
              timestampComparison === null
              || timestampComparison < 0
              || (timestampComparison === 0 && lastEvent.id <= cursor.id)
            ) {
              throw new Error('Email event history pagination did not advance.');
            }
          }
          events.push(...page);
          if (page.length < pageSize) break;
          cursor = { created_at: lastEvent.created_at, id: lastEvent.id };
        }
        setFailures(getUnresolvedWorkflowEmailEvents(events));
      } catch (loadError) {
        if (active) {
          setError(await messageOf(loadError, 'Email delivery status could not be loaded.'));
          setFailures([]);
        }
      } finally {
        if (active) setLoading(false);
      }
    };
    void load();
    return () => { active = false; };
  }, [refreshKey, reloadKey]);
  if (loading) return <section className="email-delivery-alert" role="status"><strong>Checking email delivery status…</strong></section>;
  if (error) return <section className="email-delivery-alert" role="alert">
    <div><strong>Email delivery status unavailable</strong><p>{error}</p></div>
    <button type="button" onClick={refreshStatus}>Refresh status</button>
  </section>;
  const visibleFailures = failures.filter(item => !dismissedIds.has(item.id));
  if (!visibleFailures.length) return null;
  return <section className="email-delivery-alert" role="status">
    <div>
      <strong>Email delivery needs attention</strong>
      {visibleFailures.map(item => <div className="email-delivery-row" key={item.id}>
        <p>Booking {item.booking_id} · {item.event_type.replace(/_/g, ' ')} ({item.status}): {item.last_error ?? (item.status === 'pending' ? 'Delivery is still pending.' : 'Email delivery failed.')}</p>
        <button type="button" aria-label={`Dismiss email delivery warning for booking ${item.booking_id}`} onClick={() => dismissFailure(item.id)}>Dismiss</button>
      </div>)}
    </div>
    <button type="button" onClick={refreshStatus}>Refresh status</button>
  </section>;
}
