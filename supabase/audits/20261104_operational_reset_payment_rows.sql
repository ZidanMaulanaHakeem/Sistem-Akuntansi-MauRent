-- Optional read-only audit. Run only if rental_payments exists in public schema.
select
  payment.id, payment.order_id, order_row.order_number,
  payment.paid_at, payment.amount, payment.payment_method,
  payment.reference, payment.notes, payment.recorded_by, payment.created_at
from public.rental_payments payment
join public.rental_orders order_row on order_row.id = payment.order_id
order by payment.paid_at, order_row.order_number, payment.id;
