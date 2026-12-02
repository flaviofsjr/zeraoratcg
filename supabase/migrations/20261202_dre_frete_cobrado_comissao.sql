-- DRE: frete cobrado do cliente (envios) e comissão por linha de venda
alter table public.sales add column if not exists commission numeric(12,2) not null default 0 check (commission >= 0);
comment on column public.sales.commission is 'Comissão/taxa cobrada pelo canal nesta linha de venda (R$). Despesa variável de venda no DRE.';
alter table public.shipments add column if not exists shipping_charged numeric(12,2) not null default 0 check (shipping_charged >= 0);
comment on column public.shipments.shipping_charged is 'Frete cobrado do cliente neste envio (R$). Receita própria no DRE; shipping_cost é o frete pago.';
