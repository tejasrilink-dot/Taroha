export type PaymentTotals = {
  original_total_amount: number;
  discount_amount: number;
  total_amount: number;
  offer_code: string | null;
};

export function parsePaymentTotals(value: Record<string, unknown>): PaymentTotals | null {
  const originalTotal = Number(value.original_total_amount);
  const discount = Number(value.discount_amount);
  const total = Number(value.total_amount);
  const offerCode = value.offer_code;
  if (!Number.isFinite(originalTotal) || !Number.isFinite(discount) || !Number.isFinite(total)
    || originalTotal < 0 || discount < 0 || total < 0
    || discount > originalTotal + 0.01
    || Math.abs(originalTotal - discount - total) > 0.01
    || (offerCode !== null && typeof offerCode !== 'string')) return null;
  return {
    original_total_amount: originalTotal,
    discount_amount: discount,
    total_amount: total,
    offer_code: typeof offerCode === 'string' ? offerCode : null,
  };
}
