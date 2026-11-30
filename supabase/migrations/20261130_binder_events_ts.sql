-- Usa o horário do clique enviado pelo navegador (campo ts, em ms) em vez da hora de chegada do lote.
-- Só aceita se estiver a até 10 minutos do horário do servidor; senão usa now().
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
  v_ts timestamptz;
begin
  select user_id into v_uid from public_profiles where slug = p_slug limit 1;
  if v_uid is null then return 0; end if;
  if char_length(coalesce(p_visitor,'')) not between 8 and 64
     or char_length(coalesce(p_session,'')) not between 8 and 64 then return 0; end if;
  if jsonb_typeof(p_events) <> 'array' then return 0; end if;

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

    v_ts := now();
    if coalesce(e->>'ts','') ~ '^[0-9]{12,14}$' then
      v_ts := to_timestamp((e->>'ts')::bigint / 1000.0);
      if v_ts < now() - interval '10 minutes' or v_ts > now() + interval '10 minutes' then v_ts := now(); end if;
    end if;

    insert into binder_events (user_id, visitor_id, session_id, event, inventory_id, item_name, meta, created_at)
    values (v_uid, p_visitor, p_session, e->>'event', v_inv, left(e->>'item_name', 200), v_meta, v_ts);
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

revoke all on function public.log_binder_events(text, text, text, jsonb) from public;
grant execute on function public.log_binder_events(text, text, text, jsonb) to anon, authenticated;
