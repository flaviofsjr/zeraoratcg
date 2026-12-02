-- Caixa: tipo "volta de troca" (dinheiro que entra/sai numa troca e ajusta o custo da carta recebida)
alter table public.cash_movements drop constraint if exists cash_movements_kind_check;
alter table public.cash_movements add constraint cash_movements_kind_check check (kind in ('aporte','retirada','venda_recebida','compra_paga','frete_pago','despesa_paga','transferencia','ajuste','volta_troca'));
alter table public.cash_movements drop constraint if exists cash_movements_sign;
alter table public.cash_movements add constraint cash_movements_sign check (
  (kind in ('aporte','venda_recebida') and amount > 0)
  or (kind in ('retirada','compra_paga','frete_pago','despesa_paga') and amount < 0)
  or kind in ('transferencia','ajuste','volta_troca')
);
alter table public.cash_allocations drop constraint if exists cash_allocations_target_kind_check;
alter table public.cash_allocations add constraint cash_allocations_target_kind_check check (target_kind in ('pedido_venda','pedido_compra','frete_cobrado','volta_troca'));
comment on column public.cash_allocations.target_kind is 'pedido_venda | pedido_compra | frete_cobrado | volta_troca (order_no = PC da troca; amount = quanto o custo da carta recebida foi ajustado)';
