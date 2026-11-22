/*
# Seed initial TAROHA availability

1. Data changes
- Adds the next eight weekend dates as open booking days with conservative per-format capacity.

2. Security
- Existing availability RLS remains in place; public users can only read open days and admins can manage them.

3. Notes
- These dates are starter availability and can be closed or adjusted from the admin calendar.
*/

INSERT INTO availability_days (available_date, is_open, written_capacity, voice_capacity, detailed_voice_capacity)
SELECT day::date, true, 5, 4, 2
FROM generate_series(CURRENT_DATE + ((6 - EXTRACT(ISODOW FROM CURRENT_DATE)::int + 7) % 7), CURRENT_DATE + ((6 - EXTRACT(ISODOW FROM CURRENT_DATE)::int + 7) % 7) + 49, interval '7 days') AS day
ON CONFLICT (available_date) DO NOTHING;
