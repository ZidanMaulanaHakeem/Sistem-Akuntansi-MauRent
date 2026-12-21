-- Refund records represent actual cash movements. Do not cascade-delete them
-- or their journals; retain the existing explicit delete guard as defense in depth.
begin;

do $$
begin
  if to_regclass('public.rental_orders') is null
     or to_regclass('public.revenue_records') is null
     or to_regclass('public.rental_order_refunds') is null then
    raise exception 'Apply MauRent migrations through 20261104140000 before this migration';
  end if;
end $$;

drop trigger if exists trg_cleanup_rental_refund_journal
  on public.rental_order_refunds;
drop function if exists public.cleanup_rental_refund_journal();

alter table public.rental_order_refunds
  drop constraint if exists rental_order_refunds_order_id_fkey,
  drop constraint if exists rental_order_refunds_revenue_record_id_fkey;

alter table public.rental_order_refunds
  add constraint rental_order_refunds_order_id_fkey
    foreign key (order_id) references public.rental_orders(id) on delete restrict,
  add constraint rental_order_refunds_revenue_record_id_fkey
    foreign key (revenue_record_id) references public.revenue_records(id) on delete restrict;

commit;
notify pgrst, 'reload schema';
