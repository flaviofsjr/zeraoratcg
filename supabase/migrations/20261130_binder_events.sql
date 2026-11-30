-- Rastreamento de uso do fichário público (binder.html).
-- Cada clique/ação relevante vira uma linha aqui. Não guarda nome, WhatsApp nem IP:
-- só um id aleatório de visitante (localStorage) e de sessão (sessionStorage).

create table if not exists public.binder_events (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  visitor_id text not null check (char_length(visitor_id) between 8 and 64),
  session_id text not null check (char_length(session_id) between 8 and 64),
  event text not null check (event in (
    'page_view','search','filter','sort',
    'open_liga','open_real_photo','add_to_cart','remove_from_cart',
    'open_cart','send_order','order_sent','click_whatsapp','click_whatsapp_order'
  )),
  inventory_id uuid,
  item_name text check (item_name is null or char_length(item_name) <= 200),
  meta jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

create index if not exists binder_events_user_created_idx on public.binder_events (user_id, created_at desc);
create index if not exists binder_events_user_event_idx on public.binder_events (user_id, event, created_at desc);
create index if not exists binder_events_session_idx on public.binder_events (session_id, created_at desc);

alter table public.binder_events enable row level security;

-- Só o dono do fichário lê os próprios eventos. Sem policy de INSERT:
-- o visitante anônimo só grava pela função abaixo.
drop policy if exists binder_events_owner_select on public.binder_events;
create policy binder_events_owner_select on public.binder_events
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists binder_events_owner_delete on public.binder_events;
create policy binder_events_owner_delete on public.binder_events
  for delete to authenticated using ((select auth.uid()) = user_id);

-- Recebe um lote de eventos do fichário. Ignora silenciosamente o que for inválido,
-- para nunca atrapalhar a navegação do cliente.
create or replace function public.log_binder_events(
  p_slug text,
  p_visitor text,
  p_session text,
  p_events jsonb
) returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid;
  v_count int := 0;
  e jsonb;
  v_inv uuid;
  v_meta jsonb;
begin
  select user_id into v_uid from public_profiles where slug = p_slug limit 1;
  if v_uid is null then return 0; end if;
  if char_length(coalesce(p_visitor,'')) not between 8 and 64
     or char_length(coalesce(p_session,'')) not between 8 and 64 then return 0; end if;
  if jsonb_typeof(p_events) <> 'array' then return 0; end if;

  -- Limite por sessão contra abuso (600 eventos/hora)
  if (select count(*) from binder_events
        where session_id = p_session and created_at > now() - interval '1 hour') >= 600 then
    return 0;
  end if;

  for e in select * from jsonb_array_elements(p_events) limit 50 loop
    if coalesce(e->>'event','') not in (
      'page_view','search','filter','sort',
      'open_liga','open_real_photo','add_to_cart','remove_from_cart',
      'open_cart','send_order','order_sent','click_whatsapp','click_whatsapp_order'
    ) then continue; end if;

    v_inv := null;
    if coalesce(e->>'inventory_id','') ~ '^[0-9a-fA-F-]{36}$' then
      select id into v_inv from inventory where id = (e->>'inventory_id')::uuid and user_id = v_uid;
    end if;

    v_meta := case when jsonb_typeof(e->'meta') = 'object' and pg_column_size(e->'meta') <= 2000
                   then e->'meta' else '{}'::jsonb end;

    insert into binder_events (user_id, visitor_id, session_id, event, inventory_id, item_name, meta, created_at)
    values (v_uid, p_visitor, p_session, e->>'event', v_inv, left(e->>'item_name', 200), v_meta, now());
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

revoke all on function public.log_binder_events(text, text, text, jsonb) from public;
grant execute on function public.log_binder_events(text, text, text, jsonb) to anon, authenticated;
