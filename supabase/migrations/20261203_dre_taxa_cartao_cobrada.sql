-- DRE: taxa de cartão/maquininha repassada ao cliente (receita própria), por linha de venda
alter table public.sales add column if not exists card_fee_charged numeric(12,2) not null default 0 check (card_fee_charged >= 0);
comment on column public.sales.card_fee_charged is 'Taxa de cartão/maquininha cobrada do cliente nesta linha de venda (R$). Receita própria no DRE; a taxa paga à maquininha vai em commission.';
