import { parsePaymentTotals } from '../src/lib/paymentTotals.ts';

Deno.test('regular payment totals preserve the full booking amount', () => {
  const totals = parsePaymentTotals({
    original_total_amount: 2148,
    discount_amount: 0,
    total_amount: 2148,
    offer_code: null,
  });
  if (!totals || totals.total_amount !== 2148 || totals.discount_amount !== 0) {
    throw new Error('A regular booking total should remain unchanged.');
  }
});

Deno.test('discounted payment totals preserve the coupon-adjusted amount', () => {
  const totals = parsePaymentTotals({
    original_total_amount: 2148,
    discount_amount: 322.2,
    total_amount: 1825.8,
    offer_code: 'TAROHA15',
  });
  if (!totals || totals.total_amount !== 1825.8 || totals.offer_code !== 'TAROHA15') {
    throw new Error('A discounted booking should retain its final payable amount and coupon.');
  }
});

Deno.test('inconsistent booking totals are rejected before showing payment instructions', () => {
  const totals = parsePaymentTotals({
    original_total_amount: 2148,
    discount_amount: 322.2,
    total_amount: 2148,
    offer_code: 'TAROHA15',
  });
  if (totals !== null) throw new Error('An inconsistent amount must not be accepted.');
});
