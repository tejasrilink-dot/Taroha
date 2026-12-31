export type WorkflowEmailDeliveryEvent = {
  id: string;
  booking_id: string;
  payment_id: string | null;
  event_type: string;
  status: 'pending' | 'sent' | 'failed';
  last_error: string | null;
  created_at: string;
  delivered_at: string | null;
};

type ParsedTimestamp = {
  milliseconds: number;
  subMillisecondMicroseconds: number;
};

function parseTimestamp(value: string): ParsedTimestamp | null {
  const milliseconds = Date.parse(value);
  if (!Number.isFinite(milliseconds)) return null;
  const fraction = value.match(/\.(\d+)(?=Z|[+-]\d{2}:?\d{2}$)/)?.[1] ?? '';
  return {
    milliseconds,
    subMillisecondMicroseconds: Number(fraction.padEnd(6, '0').slice(3, 6)),
  };
}

function compareTimestamps(left: ParsedTimestamp, right: ParsedTimestamp) {
  return left.milliseconds - right.milliseconds
    || left.subMillisecondMicroseconds - right.subMillisecondMicroseconds;
}

export function compareWorkflowEmailEventTimestamps(left: string, right: string) {
  const leftTime = parseTimestamp(left);
  const rightTime = parseTimestamp(right);
  if (!leftTime || !rightTime) return null;
  return compareTimestamps(leftTime, rightTime);
}

function statusPriority(status: WorkflowEmailDeliveryEvent['status']) {
  return status === 'failed' ? 2 : status === 'pending' ? 1 : 0;
}

function compareEvents(left: WorkflowEmailDeliveryEvent, right: WorkflowEmailDeliveryEvent) {
  const leftTime = parseTimestamp(left.created_at);
  const rightTime = parseTimestamp(right.created_at);
  if (leftTime && rightTime) {
    const timeDifference = compareTimestamps(leftTime, rightTime);
    if (timeDifference) return timeDifference;

    if (left.status === 'sent' && right.status === 'failed') {
      const deliveryTime = left.delivered_at ? parseTimestamp(left.delivered_at) : null;
      if (deliveryTime && compareTimestamps(deliveryTime, rightTime) > 0) return 1;
    }
    if (right.status === 'sent' && left.status === 'failed') {
      const deliveryTime = right.delivered_at ? parseTimestamp(right.delivered_at) : null;
      if (deliveryTime && compareTimestamps(deliveryTime, leftTime) > 0) return -1;
    }
  }

  // When timestamps cannot order attempts, prefer showing an unresolved state.
  const priorityDifference = statusPriority(left.status) - statusPriority(right.status);
  if (priorityDifference) return priorityDifference;
  if (!leftTime && rightTime) return -1;
  if (leftTime && !rightTime) return 1;
  return left.id === right.id ? 0 : left.id > right.id ? 1 : -1;
}

export function getUnresolvedWorkflowEmailEvents(events: WorkflowEmailDeliveryEvent[]) {
  const latestByEvent = new Map<string, WorkflowEmailDeliveryEvent>();
  for (const event of events) {
    const key = JSON.stringify([event.booking_id, event.event_type, event.payment_id]);
    const previous = latestByEvent.get(key);
    if (!previous || compareEvents(event, previous) > 0) latestByEvent.set(key, event);
  }

  return [...latestByEvent.values()]
    .filter(event => event.status !== 'sent')
    .sort((left, right) => compareEvents(right, left));
}
