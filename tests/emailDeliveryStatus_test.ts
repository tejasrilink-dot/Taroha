import {
  getUnresolvedWorkflowEmailEvents,
  type WorkflowEmailDeliveryEvent,
} from '../src/lib/emailDeliveryStatus.ts';

function event(
  overrides: Partial<WorkflowEmailDeliveryEvent> = {},
): WorkflowEmailDeliveryEvent {
  return {
    id: 'event-1',
    booking_id: 'booking-1',
    payment_id: null,
    event_type: 'request_approved',
    status: 'failed',
    last_error: 'Gateway unavailable',
    created_at: '2026-12-12T10:00:00.000Z',
    delivered_at: null,
    ...overrides,
  };
}

function assertIds(actual: WorkflowEmailDeliveryEvent[], expected: string[]) {
  const actualIds = actual.map(item => item.id);
  if (JSON.stringify(actualIds) !== JSON.stringify(expected)) {
    throw new Error(`Expected event IDs ${JSON.stringify(expected)}, got ${JSON.stringify(actualIds)}`);
  }
}

Deno.test('a later Gmail delivery resolves the matching historical Resend failure', () => {
  const unresolved = getUnresolvedWorkflowEmailEvents([
    event({
      payment_id: 'payment-1',
      last_error: 'Resend rejected the email (403): gmail.com domain is not verified.',
    }),
    event({
      id: 'event-2',
      payment_id: 'payment-1',
      status: 'sent',
      last_error: null,
      created_at: '2026-12-12T10:05:00.000Z',
      delivered_at: '2026-12-12T10:05:01.000Z',
    }),
  ]);
  assertIds(unresolved, []);
});

Deno.test('a current Gmail delivery failure remains visible', () => {
  const unresolved = getUnresolvedWorkflowEmailEvents([
    event({
      last_error: 'Resend rejected the email (403): gmail.com domain is not verified.',
      created_at: '2026-12-12T10:00:00.000Z',
    }),
    event({
      id: 'gmail-failure',
      status: 'failed',
      last_error: 'Gmail gateway failed (503): temporarily unavailable',
      created_at: '2026-12-12T10:05:00.000Z',
    }),
  ]);
  assertIds(unresolved, ['gmail-failure']);
});

Deno.test('a later-started failure stays active if an earlier send completes afterwards', () => {
  const unresolved = getUnresolvedWorkflowEmailEvents([
    event({
      id: 'earlier-send',
      status: 'sent',
      last_error: null,
      created_at: '2026-12-12T10:00:00.000Z',
      delivered_at: '2026-12-12T10:10:00.000Z',
    }),
    event({
      id: 'later-failure',
      created_at: '2026-12-12T10:05:00.000Z',
    }),
  ]);
  assertIds(unresolved, ['later-failure']);
});

Deno.test('a successful email without an earlier failure is not an active warning', () => {
  assertIds(getUnresolvedWorkflowEmailEvents([
    event({
      status: 'sent',
      last_error: null,
      delivered_at: '2026-12-12T10:00:01.000Z',
    }),
  ]), []);
});

Deno.test('timezone offsets are normalized when comparing event times', () => {
  assertIds(getUnresolvedWorkflowEmailEvents([
    event({ created_at: '2026-12-12T15:00:00.000+05:00' }),
    event({
      id: 'later-send',
      status: 'sent',
      last_error: null,
      created_at: '2026-12-12T10:01:00.000Z',
    }),
  ]), []);
});

Deno.test('sub-millisecond timestamp precision determines event order', () => {
  assertIds(getUnresolvedWorkflowEmailEvents([
    event({ created_at: '2026-12-12T10:00:00.000100Z' }),
    event({
      id: 'later-send',
      status: 'sent',
      last_error: null,
      created_at: '2026-12-12T10:00:00.000200Z',
    }),
  ]), []);

  assertIds(getUnresolvedWorkflowEmailEvents([
    event({
      id: 'earlier-send',
      status: 'sent',
      last_error: null,
      created_at: '2026-12-12T10:00:00.000100Z',
    }),
    event({ id: 'later-failure', created_at: '2026-12-12T10:00:00.000200Z' }),
  ]), ['later-failure']);
});

Deno.test('a nullable delivery timestamp does not prevent attempt ordering', () => {
  assertIds(getUnresolvedWorkflowEmailEvents([
    event(),
    event({
      id: 'later-send',
      status: 'sent',
      last_error: null,
      created_at: '2026-12-12T10:01:00.000Z',
      delivered_at: null,
    }),
  ]), []);
});

Deno.test('an unrelated booking, event type, or payment does not resolve a failure', () => {
  const unresolved = getUnresolvedWorkflowEmailEvents([
    event({ payment_id: 'payment-1' }),
    event({ id: 'other-booking', booking_id: 'booking-2', status: 'sent', delivered_at: '2026-12-12T10:05:00.000Z' }),
    event({ id: 'other-type', event_type: 'request_rejected', status: 'sent', delivered_at: '2026-12-12T10:06:00.000Z' }),
    event({ id: 'other-payment', payment_id: 'payment-2', status: 'sent', delivered_at: '2026-12-12T10:07:00.000Z' }),
  ]);
  assertIds(unresolved, ['event-1']);
});

Deno.test('only the latest unresolved event is shown for each booking event identity', () => {
  const unresolved = getUnresolvedWorkflowEmailEvents([
    event({ id: 'older-failure' }),
    event({ id: 'latest-failure', created_at: '2026-12-12T10:02:00.000Z' }),
    event({
      id: 'another-booking-failure',
      booking_id: 'booking-2',
      created_at: '2026-12-12T10:01:00.000Z',
    }),
  ]);
  assertIds(unresolved, ['latest-failure', 'another-booking-failure']);
});

Deno.test('equal timestamps use a conservative status priority and stable ID tie-breaker', () => {
  const timestamp = '2026-12-12T10:00:00.000Z';
  assertIds(getUnresolvedWorkflowEmailEvents([
    event({ id: 'z-failure', created_at: timestamp }),
    event({
      id: 'a-success',
      status: 'sent',
      last_error: null,
      created_at: timestamp,
    }),
  ]), ['z-failure']);

  assertIds(getUnresolvedWorkflowEmailEvents([
    event({ id: 'a-failure', created_at: timestamp }),
    event({ id: 'z-failure', created_at: timestamp }),
  ]), ['z-failure']);
});

Deno.test('a successful delivery resolves an equal-start-time failure only when delivered afterwards', () => {
  const timestamp = '2026-12-12T10:00:00.000Z';
  assertIds(getUnresolvedWorkflowEmailEvents([
    event({ id: 'old-failure', created_at: timestamp }),
    event({
      id: 'later-success',
      status: 'sent',
      last_error: null,
      created_at: timestamp,
      delivered_at: '2026-12-12T10:00:01.000Z',
    }),
  ]), []);

  assertIds(getUnresolvedWorkflowEmailEvents([
    event({ id: 'current-failure', created_at: timestamp }),
    event({
      id: 'earlier-success',
      status: 'sent',
      last_error: null,
      created_at: timestamp,
      delivered_at: '2026-12-12T09:59:59.000Z',
    }),
  ]), ['current-failure']);
});

Deno.test('invalid timestamps do not let an uncertain success clear a failure', () => {
  assertIds(getUnresolvedWorkflowEmailEvents([
    event({ created_at: '' }),
    event({
      id: 'success',
      status: 'sent',
      last_error: null,
      created_at: '2026-12-12T10:01:00.000Z',
    }),
  ]), ['event-1']);
});

Deno.test('a newer pending attempt remains visible until it succeeds', () => {
  const pending = event({
    id: 'pending-retry',
    status: 'pending',
    last_error: null,
    created_at: '2026-12-12T10:02:00.000Z',
  });
  assertIds(getUnresolvedWorkflowEmailEvents([event(), pending]), ['pending-retry']);
  assertIds(getUnresolvedWorkflowEmailEvents([
    event(),
    pending,
    event({
      id: 'sent-retry',
      status: 'sent',
      last_error: null,
      created_at: '2026-12-12T10:03:00.000Z',
      delivered_at: '2026-12-12T10:03:01.000Z',
    }),
  ]), []);
});

Deno.test('no email events produce no active failures', () => {
  assertIds(getUnresolvedWorkflowEmailEvents([]), []);
});
