-- ============================================================================
-- Migración 11: conversación entre la central y la tienda en cada incidencia
--  · Mientras la incidencia está EN REVISIÓN, la central y la tienda del ticket
--    pueden escribirse mensajes. Quedan guardados en el ticket.
--  · Al resolverse (o si se borra) la conversación queda cerrada, pero visible.
--  · La incidencia guarda quién escribió el último mensaje, para avisar en el
--    listado ("Tienes un mensaje" / "La tienda ha respondido").
-- ============================================================================

alter table public.incidents add column if not exists last_message_by text
  check (last_message_by in ('CENTRAL', 'TIENDA'));
alter table public.incidents add column if not exists last_message_at timestamptz;

create table if not exists public.incident_messages (
  id           bigserial primary key,
  incident_id  int not null references public.incidents(id) on delete cascade,
  user_id      uuid references public.profiles(id),
  autor        text not null check (autor in ('CENTRAL', 'TIENDA')),
  body         text not null check (length(trim(body)) between 1 and 2000),
  created_at   timestamptz not null default now()
);
create index if not exists incident_messages_incidencia on public.incident_messages (incident_id, created_at);

-- Lectura: la central ve todo; cada tienda, los mensajes de sus tickets no borrados.
-- Escritura: solo mediante enviar_mensaje().
alter table public.incident_messages enable row level security;
drop policy if exists messages_select on public.incident_messages;
create policy messages_select on public.incident_messages for select to authenticated
  using (exists (select 1 from public.incidents i where i.id = incident_id
                 and (public.is_central() or (i.store_id = public.current_store_id() and i.deleted_at is null))));

create or replace function public.enviar_mensaje(p_id int, p_texto text) returns bigint
language plpgsql security definer set search_path = public as $$
declare
  v_store int; v_estado public.incident_status; v_borrada timestamptz;
  v_autor text; v_texto text := trim(coalesce(p_texto, '')); v_id bigint;
begin
  if public.is_central() then v_autor := 'CENTRAL';
  elsif public.current_store_id() is not null then v_autor := 'TIENDA';
  else raise exception 'No tienes permiso para escribir en esta incidencia.';
  end if;

  select store_id, status, deleted_at into v_store, v_estado, v_borrada
  from public.incidents where id = p_id for update;
  if v_store is null or (v_autor = 'TIENDA' and (v_store <> public.current_store_id() or v_borrada is not null)) then
    raise exception 'No existe la incidencia o no tienes acceso.';
  end if;
  if v_borrada is not null then raise exception 'La incidencia está borrada.'; end if;
  if v_estado <> 'EN_REVISION' then
    raise exception 'Solo se puede conversar mientras la incidencia está en revisión.';
  end if;
  if v_texto = '' then raise exception 'Escribe el mensaje.'; end if;
  if length(v_texto) > 2000 then raise exception 'El mensaje es demasiado largo (máximo 2000 caracteres).'; end if;

  insert into public.incident_messages (incident_id, user_id, autor, body)
  values (p_id, auth.uid(), v_autor, v_texto) returning id into v_id;
  update public.incidents set last_message_by = v_autor, last_message_at = now() where id = p_id;
  return v_id;
end $$;

revoke all on public.incident_messages from anon;
revoke all on sequence public.incident_messages_id_seq from anon;
grant select on public.incident_messages to authenticated;
revoke execute on function public.enviar_mensaje(int, text) from public, anon;
grant execute on function public.enviar_mensaje(int, text) to authenticated;
