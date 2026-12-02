-- Caixa da VCards (Fase 1 da estrutura financeira 2027).
-- O recurso só aparece para quem tiver uma linha em cash_settings (hoje, só o dono da VCards).
-- O extrato (cash_movements) é a fonte da verdade do dinheiro; cash_allocations diz
-- quais pedidos (PV/PC) cada movimento quita. Nenhuma tabela existente é alterada.

-- 1) Liga o recurso por usuário
create table if not exists public.cash_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  cash_start_date date not null default date '2027-01-01',
  created_at timestamptz not null default now()
);
comment on table public.cash_settings is 'Usuários com o Caixa habilitado. Pedidos anteriores a cash_start_date são considerados quitados fora do caixa (exceto vendas com paid = false).';
alter table public.cash_settings enable row level security;
drop policy if exists cash_settings_owner_select on public.cash_settings;
create policy cash_settings_owner_select on public.cash_settings
  for select to authenticated using ((select auth.uid()) = user_id);
-- Sem policy de insert/update: só o administrador habilita o recurso.

-- 2) Contas
create table if not exists public.cash_accounts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  name text not null check (char_length(name) between 1 and 60),
  kind text not null check (kind in ('banco','especie','pago_pelo_socio')),
  active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  unique (user_id, name),
  unique (id, user_id)
);
comment on column public.cash_accounts.kind is 'banco | especie | pago_pelo_socio (conta de passagem: dinheiro que passou pelo bolso do dono; saldo sempre zero)';
alter table public.cash_accounts enable row level security;
drop policy if exists cash_accounts_owner_all on public.cash_accounts;
create policy cash_accounts_owner_all on public.cash_accounts
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id and exists (select 1 from public.cash_settings cs where cs.user_id = (select auth.uid())));

-- 3) Movimentos (extrato)
create table if not exists public.cash_movements (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  account_id uuid not null,
  movement_date date not null default current_date,
  kind text not null check (kind in ('aporte','retirada','venda_recebida','compra_paga','frete_pago','despesa_paga','transferencia','ajuste')),
  amount numeric(12,2) not null check (amount <> 0),
  description text check (description is null or char_length(description) <= 300),
  customer_id uuid references public.customers(id) on delete set null,
  supplier_id uuid references public.suppliers(id) on delete set null,
  expense_id uuid references public.expenses(id) on delete restrict,
  shipment_id uuid references public.shipments(id) on delete restrict,
  group_id uuid,
  reconciled boolean not null default false,
  reconciled_at timestamptz,
  notes text,
  created_at timestamptz not null default now(),
  foreign key (account_id, user_id) references public.cash_accounts(id, user_id) on delete restrict,
  unique (id, user_id),
  -- Entradas positivas, saídas negativas
  constraint cash_movements_sign check (
    (kind in ('aporte','venda_recebida') and amount > 0)
    or (kind in ('retirada','compra_paga','frete_pago','despesa_paga') and amount < 0)
    or kind in ('transferencia','ajuste')
  )
);
comment on column public.cash_movements.amount is 'Com sinal: entrada > 0, saída < 0';
comment on column public.cash_movements.group_id is 'Liga lançamentos que nascem juntos: as duas pontas de uma transferência, ou aporte+pagamento / recebimento+retirada na conta Pago pelo Flávio';
create index if not exists cash_movements_user_date_idx on public.cash_movements (user_id, movement_date desc);
create index if not exists cash_movements_account_idx on public.cash_movements (account_id, user_id);
create index if not exists cash_movements_expense_idx on public.cash_movements (expense_id) where expense_id is not null;
create index if not exists cash_movements_shipment_idx on public.cash_movements (shipment_id) where shipment_id is not null;
create index if not exists cash_movements_customer_idx on public.cash_movements (customer_id) where customer_id is not null;
create index if not exists cash_movements_supplier_idx on public.cash_movements (supplier_id) where supplier_id is not null;
create index if not exists cash_movements_group_idx on public.cash_movements (group_id) where group_id is not null;
alter table public.cash_movements enable row level security;
drop policy if exists cash_movements_owner_all on public.cash_movements;
create policy cash_movements_owner_all on public.cash_movements
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

-- 4) Alocações: quanto de cada movimento quita cada pedido
create table if not exists public.cash_allocations (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  movement_id uuid not null,
  target_kind text not null check (target_kind in ('pedido_venda','pedido_compra','frete_cobrado')),
  order_no integer not null,
  amount numeric(12,2) not null check (amount > 0),
  created_at timestamptz not null default now(),
  foreign key (movement_id, user_id) references public.cash_movements(id, user_id) on delete cascade
);
comment on column public.cash_allocations.amount is 'Valor absoluto quitado do pedido (sempre positivo)';
create index if not exists cash_allocations_movement_idx on public.cash_allocations (movement_id, user_id);
create index if not exists cash_allocations_target_idx on public.cash_allocations (user_id, target_kind, order_no);
alter table public.cash_allocations enable row level security;
drop policy if exists cash_allocations_owner_all on public.cash_allocations;
create policy cash_allocations_owner_all on public.cash_allocations
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

-- 5) Saldo de cada pedido (a receber / a pagar)
create or replace view public.v_order_balances
with (security_invoker = true) as
with st as (
  select u.user_id, coalesce(cs.cash_start_date, date '2027-01-01') as start_date
  from (select distinct user_id from public.sales union select distinct user_id from public.purchases) u
  left join public.cash_settings cs on cs.user_id = u.user_id
),
alloc as (
  select user_id, target_kind, order_no, sum(amount) as allocated
  from public.cash_allocations
  where target_kind in ('pedido_venda','pedido_compra')
  group by 1,2,3
),
so as (
  select s.user_id, 'pedido_venda'::text as target_kind, s.order_no,
         min(s.sale_date) as order_date,
         (array_agg(s.customer_id) filter (where s.customer_id is not null))[1] as customer_id,
         null::uuid as supplier_id,
         (array_agg(s.buyer) filter (where s.buyer is not null))[1] as counterpart,
         round(sum(case when coalesce(s.is_trade,false) then 0 else coalesce(s.sale_price,0) * coalesce(s.quantity,1) end), 2) as total,
         bool_and(coalesce(s.paid,false)) as all_paid,
         count(*) as items
  from public.sales s
  where s.order_no is not null
  group by s.user_id, s.order_no
),
po as (
  select p.user_id, 'pedido_compra'::text as target_kind, p.order_no,
         min(p.purchase_date) as order_date,
         null::uuid as customer_id,
         (array_agg(p.supplier_id) filter (where p.supplier_id is not null))[1] as supplier_id,
         (array_agg(p.supplier) filter (where p.supplier is not null))[1] as counterpart,
         round(sum(case when coalesce(p.is_trade,false) then 0 else coalesce(p.total_amount,0) + coalesce(p.shipping_cost,0) end), 2) as total,
         null::boolean as all_paid,
         count(*) as items
  from public.purchases p
  where p.order_no is not null
  group by p.user_id, p.order_no
),
o as (select * from so union all select * from po)
select o.user_id, o.target_kind, o.order_no, o.order_date, o.customer_id, o.supplier_id, o.counterpart,
       o.items, o.total,
       coalesce(a.allocated, 0) as allocated,
       (o.order_date < st.start_date) as before_cash_start,
       greatest(case
         when o.order_date < st.start_date and o.target_kind = 'pedido_compra' then 0
         when o.order_date < st.start_date and o.all_paid then 0
         else o.total - coalesce(a.allocated, 0)
       end, 0) as open_amount
from o
join st on st.user_id = o.user_id
left join alloc a on a.user_id = o.user_id and a.target_kind = o.target_kind and a.order_no = o.order_no;

-- 6) Mantém sales.paid em dia: o pedido fica "pago" quando as alocações cobrem o total
create or replace function public.sync_sale_paid_from_allocations()
returns trigger
language plpgsql
security invoker
set search_path = public
as $$
declare
  r record;
  v_total numeric;
  v_alloc numeric;
begin
  for r in
    select distinct user_id, order_no from (
      select new.user_id, new.order_no, new.target_kind where tg_op in ('INSERT','UPDATE')
      union all
      select old.user_id, old.order_no, old.target_kind where tg_op in ('DELETE','UPDATE')
    ) x where target_kind = 'pedido_venda'
  loop
    select coalesce(sum(case when coalesce(is_trade,false) then 0 else coalesce(sale_price,0)*coalesce(quantity,1) end),0)
      into v_total from sales where user_id = r.user_id and order_no = r.order_no;
    select coalesce(sum(amount),0) into v_alloc
      from cash_allocations where user_id = r.user_id and target_kind = 'pedido_venda' and order_no = r.order_no;
    update sales set paid = (v_alloc >= v_total - 0.005)
      where user_id = r.user_id and order_no = r.order_no
        and paid is distinct from (v_alloc >= v_total - 0.005);
  end loop;
  return null;
end;
$$;

drop trigger if exists cash_allocations_sync_sale_paid on public.cash_allocations;
create trigger cash_allocations_sync_sale_paid
  after insert or update or delete on public.cash_allocations
  for each row execute function public.sync_sale_paid_from_allocations();
