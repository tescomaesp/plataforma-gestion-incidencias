-- ============================================================================
-- Migración 12: el administrador puede editar los datos de una incidencia
--  · Corrige o amplía datos del cliente, fechas, producto, tipo de defecto,
--    motivo y entrega del ticket de compra, en cualquier estado.
--  · No se editan las incidencias borradas (hay que restaurarlas antes).
--  · Cada edición queda en el historial (evento EDITADO) con los campos que
--    cambiaron, su valor anterior y el nuevo.
--  · Solo se envían los campos que se quieren cambiar; el resto se conserva.
-- ============================================================================

create or replace function public.editar_incidencia(p_id int, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v public.incidents%rowtype;
  v_prod public.products%rowtype;
  n_nombre text; n_email text; n_phone text; n_compra date; n_incid date;
  n_sku text; n_desc text; n_in_cat boolean; n_estado_prod public.product_status;
  n_defecto int; n_motivo text; n_ticket boolean;
  cambios jsonb := '{}'::jsonb;
begin
  if not public.is_admin() then raise exception 'Solo el administrador puede editar incidencias.'; end if;
  select * into v from public.incidents where id = p_id for update;
  if not found then raise exception 'No existe la incidencia.'; end if;
  if v.deleted_at is not null then raise exception 'La incidencia está borrada. Restáurala para poder editarla.'; end if;

  -- Valores nuevos: el enviado o, si no se envía, el actual.
  n_nombre := case when d ? 'customer_full_name' then trim(coalesce(d->>'customer_full_name', '')) else v.customer_full_name end;
  n_email  := case when d ? 'customer_email' then nullif(lower(trim(coalesce(d->>'customer_email', ''))), '') else v.customer_email end;
  n_phone  := case when d ? 'customer_phone' then nullif(trim(coalesce(d->>'customer_phone', '')), '') else v.customer_phone end;
  n_motivo := case when d ? 'reason' then trim(coalesce(d->>'reason', '')) else v.reason end;
  n_ticket := case when d ? 'receipt_confirmed' then (d->>'receipt_confirmed')::boolean else v.receipt_confirmed end;
  n_defecto := case when d ? 'defect_type_id' then (d->>'defect_type_id')::int else v.defect_type_id end;
  begin
    n_compra := case when d ? 'purchase_date' then nullif(d->>'purchase_date', '')::date else v.purchase_date end;
    n_incid  := case when d ? 'incident_date' then nullif(d->>'incident_date', '')::date else v.incident_date end;
  exception when others then raise exception 'Las fechas no son válidas.';
  end;

  -- Producto: si cambia la referencia, se toma la descripción del catálogo
  -- o, si no está, la indicada a mano.
  n_sku := case when d ? 'sku' then upper(trim(coalesce(d->>'sku', ''))) else v.sku end;
  n_desc := v.product_description; n_in_cat := v.in_catalog; n_estado_prod := v.product_status_at_creation;
  if n_sku = '' then raise exception 'Indica la referencia del producto.'; end if;
  if n_sku <> v.sku or d ? 'product_description' then
    select * into v_prod from public.products where sku = n_sku;
    if found then
      n_desc := v_prod.description; n_in_cat := true; n_estado_prod := v_prod.status;
    else
      n_desc := trim(coalesce(d->>'product_description', ''));
      if n_desc = '' then raise exception 'La referencia % no está en el catálogo: indica la descripción del producto.', n_sku; end if;
      n_in_cat := false; n_estado_prod := null;
    end if;
  end if;

  -- Validaciones (las importadas se editan con reglas más flexibles, como al importarlas).
  if n_nombre = '' then raise exception 'Indica el nombre del cliente.'; end if;
  if not v.is_historical and n_nombre !~ '\S+\s+\S+' then raise exception 'Indica el nombre y al menos un apellido del cliente.'; end if;
  if n_email is not null and n_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'El correo del cliente no es válido.'; end if;
  if n_phone is not null and length(regexp_replace(n_phone, '\D', '', 'g')) < 9 then
    raise exception 'El teléfono del cliente debe tener al menos 9 dígitos.';
  end if;
  if not v.is_historical and n_phone is null and n_email is null then
    raise exception 'El cliente debe tener al menos un teléfono o un correo.';
  end if;
  if not v.is_historical and length(n_motivo) < 10 then raise exception 'Explica el motivo de la incidencia (mínimo 10 caracteres).'; end if;
  if n_incid is null then raise exception 'Indica la fecha de la incidencia.'; end if;
  if not v.is_historical and n_compra is null then raise exception 'Indica la fecha de compra.'; end if;
  if n_incid > current_date or n_compra > current_date then raise exception 'Las fechas no pueden ser futuras.'; end if;
  if n_compra is not null and n_incid < n_compra then raise exception 'La fecha de la incidencia no puede ser anterior a la de compra.'; end if;
  if n_defecto is not null and not exists (select 1 from public.defect_types where id = n_defecto) then
    raise exception 'El tipo de defecto no existe.';
  end if;
  if not v.is_historical and n_defecto is null then raise exception 'Elige el tipo de defecto.'; end if;

  -- Registro de cambios: solo lo que realmente cambia.
  if n_nombre is distinct from v.customer_full_name then cambios := cambios || jsonb_build_object('Cliente', jsonb_build_array(v.customer_full_name, n_nombre)); end if;
  if n_phone is distinct from v.customer_phone then cambios := cambios || jsonb_build_object('Teléfono', jsonb_build_array(v.customer_phone, n_phone)); end if;
  if n_email is distinct from v.customer_email then cambios := cambios || jsonb_build_object('Correo', jsonb_build_array(v.customer_email, n_email)); end if;
  if n_compra is distinct from v.purchase_date then cambios := cambios || jsonb_build_object('Fecha de compra', jsonb_build_array(v.purchase_date, n_compra)); end if;
  if n_incid is distinct from v.incident_date then cambios := cambios || jsonb_build_object('Fecha de incidencia', jsonb_build_array(v.incident_date, n_incid)); end if;
  if n_sku is distinct from v.sku or n_desc is distinct from v.product_description then
    cambios := cambios || jsonb_build_object('Producto', jsonb_build_array(v.sku || ' · ' || v.product_description, n_sku || ' · ' || n_desc));
  end if;
  if n_defecto is distinct from v.defect_type_id then
    cambios := cambios || jsonb_build_object('Tipo de defecto', jsonb_build_array(
      (select name from public.defect_types where id = v.defect_type_id), (select name from public.defect_types where id = n_defecto)));
  end if;
  if n_motivo is distinct from v.reason then cambios := cambios || jsonb_build_object('Motivo', jsonb_build_array(v.reason, n_motivo)); end if;
  if n_ticket is distinct from v.receipt_confirmed then
    cambios := cambios || jsonb_build_object('Ticket de compra',
      jsonb_build_array(case when v.receipt_confirmed then 'Sí entrega' else 'No entrega' end, case when n_ticket then 'Sí entrega' else 'No entrega' end));
  end if;

  if cambios = '{}'::jsonb then return cambios; end if;

  update public.incidents set
    customer_full_name = n_nombre, customer_email = n_email, customer_phone = n_phone,
    purchase_date = n_compra, incident_date = n_incid,
    sku = n_sku, product_description = left(n_desc, 255), in_catalog = n_in_cat, product_status_at_creation = n_estado_prod,
    defect_type_id = n_defecto, reason = n_motivo, receipt_confirmed = n_ticket
  where id = p_id;

  insert into public.incident_events (incident_id, user_id, event_type, message)
  values (p_id, auth.uid(), 'EDITADO', cambios::text);
  return cambios;
end $$;

revoke execute on function public.editar_incidencia(int, jsonb) from public, anon;
grant execute on function public.editar_incidencia(int, jsonb) to authenticated;
