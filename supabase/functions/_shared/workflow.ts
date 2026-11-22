import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.57.4';

export const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, content-type, x-client-info',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

export type JsonRecord = Record<string, unknown>;

export function isRecord(value: unknown): value is JsonRecord {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

export function jsonResponse(status: number, body: JsonRecord) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      'Cache-Control': 'no-store',
      'Content-Type': 'application/json',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

export function serviceClient(): SupabaseClient {
  const url = Deno.env.get('SUPABASE_URL');
  const key = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!url || !key) throw new Error('Supabase server credentials are not configured.');
  return createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
}

export async function requireAdmin(request: Request, admin: SupabaseClient) {
  const authorization = request.headers.get('Authorization') ?? '';
  const match = authorization.match(/^Bearer\s+(.+)$/i);
  const url = Deno.env.get('SUPABASE_URL');
  const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
  if (!match || !url || !anonKey) throw new Error('Sign in with an administrator account to continue.');

  const authClient = createClient(url, anonKey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: { Authorization: `Bearer ${match[1]}` } },
  });
  const { data: userResult, error: userError } = await authClient.auth.getUser(match[1]);
  if (userError || !userResult.user) throw new Error('Your sign-in has expired. Sign in again.');
  const { data: profile, error: profileError } = await admin
    .from('profiles')
    .select('role')
    .eq('id', userResult.user.id)
    .maybeSingle();
  if (profileError) throw new Error(`Administrator access could not be checked: ${profileError.message}`);
  if (profile?.role !== 'admin') throw new Error('This action is restricted to Taroha administrators.');
  return userResult.user;
}

export function hashToken(token: string): Promise<string> {
  return crypto.subtle.digest('SHA-256', new TextEncoder().encode(token)).then((digest) =>
    Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('')
  );
}

export function createPaymentToken() {
  const bytes = crypto.getRandomValues(new Uint8Array(32));
  const binary = Array.from(bytes, byte => String.fromCharCode(byte)).join('');
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

export function paymentPageUrl(token: string) {
  const baseUrl = Deno.env.get('PUBLIC_SITE_URL');
  if (!baseUrl) throw new Error('PUBLIC_SITE_URL is not configured for payment links.');
  const url = new URL(baseUrl);
  if (url.protocol !== 'https:') throw new Error('PUBLIC_SITE_URL must use HTTPS.');
  url.searchParams.set('payment', token);
  return url.toString();
}

type EmailEvent = {
  booking_id: string;
  payment_id?: string | null;
  event_type: string;
};

export async function sendWorkflowEmail(
  admin: SupabaseClient,
  event: EmailEvent,
  recipient: string,
  subject: string,
  html: string,
  text: string,
) {
  const pendingQuery = admin
    .from('workflow_email_events')
    .select('id')
    .eq('booking_id', event.booking_id)
    .eq('event_type', event.event_type)
    .eq('status', 'pending');
  if (event.payment_id) pendingQuery.eq('payment_id', event.payment_id);
  const { data: pendingEvent, error: pendingError } = await pendingQuery
    .order('created_at', { ascending: false })
    .limit(1)
    .maybeSingle();
  if (pendingError) throw new Error(`Email delivery tracking could not be loaded: ${pendingError.message}`);

  let eventRow = pendingEvent;
  if (!eventRow) {
    const { data, error: insertError } = await admin
      .from('workflow_email_events')
      .insert({
        booking_id: event.booking_id,
        payment_id: event.payment_id ?? null,
        event_type: event.event_type,
        status: 'pending',
      })
      .select('id')
      .single();
    if (insertError) throw new Error(`Email delivery tracking could not be recorded: ${insertError.message}`);
    eventRow = data;
  }

  let deliveryError = '';
  const apiKey = Deno.env.get('RESEND_API_KEY');
  const from = Deno.env.get('RESEND_FROM_EMAIL');
  if (!apiKey || !from) {
    deliveryError = 'Resend is not configured. Set RESEND_API_KEY and RESEND_FROM_EMAIL in Supabase Edge Function secrets.';
  } else {
    try {
      const response = await fetch('https://api.resend.com/emails', {
        method: 'POST',
        headers: {
          Authorization: `Bearer ${apiKey}`,
          'Content-Type': 'application/json',
        },
        body: JSON.stringify({ from, to: [recipient], subject, html, text }),
      });
      if (!response.ok) {
        const detail = await response.text();
        deliveryError = `Resend rejected the email (${response.status}): ${detail.slice(0, 500)}`;
      }
    } catch (error) {
      deliveryError = `Email delivery failed: ${error instanceof Error ? error.message : 'network error'}`;
    }
  }

  const { error: updateError } = await admin
    .from('workflow_email_events')
    .update({
      status: deliveryError ? 'failed' : 'sent',
      last_error: deliveryError || null,
      delivered_at: deliveryError ? null : new Date().toISOString(),
    })
    .eq('id', eventRow.id);
  if (updateError) throw new Error(`Email result could not be recorded: ${updateError.message}`);
  return deliveryError;
}

export async function attemptWorkflowEmail(
  admin: SupabaseClient,
  event: EmailEvent,
  recipient: string,
  subject: string,
  html: string,
  text: string,
) {
  try {
    return await sendWorkflowEmail(admin, event, recipient, subject, html, text);
  } catch (error) {
    return `Email status could not be delivered or recorded: ${error instanceof Error ? error.message : 'unknown error'}`;
  }
}

export function emailShell(title: string, content: string) {
  return `<!doctype html><html><body style="margin:0;background:#f7f4ee;color:#2d2925;font-family:Arial,sans-serif"><main style="max-width:620px;margin:32px auto;padding:32px;background:#fff"><p style="font-size:12px;letter-spacing:2px;text-transform:uppercase;color:#8a6c58">Taroha</p><h1 style="font-weight:500">${escapeHtml(title)}</h1>${content}<p style="margin-top:32px;color:#746d66">With care,<br>Taroha</p></main></body></html>`;
}

export function escapeHtml(value: string) {
  return value.replace(/[&<>"']/g, character => ({
    '&': '&amp;',
    '<': '&lt;',
    '>': '&gt;',
    '"': '&quot;',
    "'": '&#39;',
  })[character] ?? character);
}

export function errorMessage(error: unknown) {
  return error instanceof Error ? error.message : 'The request could not be completed.';
}
