-- ============================================================================
-- Migración 13: DNI del cliente (opcional)
--  · Nuevo campo customer_dni en las incidencias. No es obligatorio y no se
--    valida el formato (admite DNI, NIE o pasaporte); se guarda en mayúsculas
--    y sin espacios, puntos ni guiones.
--  · Se acepta al crear un ticket, al editarlo (administrador) y al importar
--    incidencias antiguas (columna "DNI").
-- ============================================================================

alter table public.incidents add column if not exists customer_dni varchar(20);

create or replace function public.crear_incidencia(d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_store int; v_prod public.products%rowtype; v_desc text; v_in_cat boolean := true;
  v_email text := nullif(lower(trim(coalesce(d->>'customer_email', ''))), '');
  v_phone text := nullif(trim(coalesce(d->>'customer_phone', '')), '');
  v_dni text := nullif(upper(regexp_replace(coalesce(d->>'customer_dni', ''), '[\s.-]', '', 'g')), '');
  v_nombre text := trim(coalesce(d->>'customer_full_name', ''));
  v_motivo text := trim(coalesce(d->>'reason', ''));
  v_sku text := upper(trim(coalesce(d->>'sku', '')));
  v_ticket text := lower(coalesce(d->>'receipt_confirmed', ''));
  v_compra date; v_incid date; v_fotos text[]; v_path text; v_n int; v_num text; v_id int;
  v_year int := extract(year from current_date);
begin
  if public.is_central() then
    select id into v_store from public.stores where id = (d->>'store_id')::int and active;
    if v_store is null then raise exception 'Elige la tienda de la incidencia.'; end if;
  else
    v_store := public.current_store_id();
    if v_store is null then raise exception 'No tienes permiso para abrir incidencias.'; end if;
  end if;

  if v_sku = '' then raise exception 'Indica la referencia del producto.'; end if;
  select * into v_prod from public.products where sku = v_sku;
  if found then
    v_desc := v_prod.description;
  else
    v_in_cat := false;
    v_desc := trim(coalesce(d->>'product_description', ''));
    if v_desc = '' then raise exception 'La referencia % no está en el catálogo: indica la descripción del producto.', v_sku; end if;
  end if;

  if not exists (select 1 from public.defect_types where id = (d->>'defect_type_id')::int and active) then
    raise exception 'Elige el tipo de defecto.';
  end if;
  if length(v_motivo) < 10 then raise exception 'Explica el motivo de la incidencia (mínimo 10 caracteres).'; end if;
  if v_nombre !~ '\S+\s+\S+' then raise exception 'Indica el nombre y al menos un apellido del cliente.'; end if;
  if v_phone is null then raise exception 'Indica el teléfono del cliente.'; end if;
  if v_dni is not null and length(v_dni) > 20 then raise exception 'El DNI es demasiado largo.'; end if;
  if length(regexp_replace(v_phone, '\D', '', 'g')) < 9 then
    raise exception 'El teléfono del cliente debe tener al menos 9 dígitos.';
  end if;
  if v_email is not null and v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'El correo del cliente no es válido.'; end if;

  begin
    v_compra := (d->>'purchase_date')::date; v_incid := (d->>'incident_date')::date;
  exception when others then raise exception 'Las fechas no son válidas.';
  end;
  if v_compra is null or v_incid is null then raise exception 'Indica la fecha de compra y la de la incidencia.'; end if;
  if v_incid > current_date or v_compra > current_date then raise exception 'Las fechas no pueden ser futuras.'; end if;
  if v_incid < v_compra then raise exception 'La fecha de la incidencia no puede ser anterior a la de compra.'; end if;
  if v_ticket not in ('true', 'false') then
    raise exception 'Indica si el cliente entrega el ticket de compra.';
  end if;
  if coalesce((d->>'gdpr_consent')::boolean, false) is not true then
    raise exception 'Falta el consentimiento del cliente para el tratamiento de sus datos (RGPD).';
  end if;

  select array_agg(x) into v_fotos from jsonb_array_elements_text(coalesce(d->'fotos', '[]'::jsonb)) x;
  if coalesce(array_length(v_fotos, 1), 0) = 0 then raise exception 'Añade al menos una foto del producto.'; end if;
  if array_length(v_fotos, 1) > 6 then raise exception 'Como máximo 6 fotos por incidencia.'; end if;
  foreach v_path in array v_fotos loop
    if (storage.foldername(v_path))[1] is distinct from v_store::text
       or not exists (select 1 from storage.objects where bucket_id = 'incidencias' and name = v_path)
       or exists (select 1 from public.incident_photos where storage_path = v_path) then
      raise exception 'Una de las fotos no es válida. Vuelve a adjuntarla.';
    end if;
  end loop;

  insert into public.incident_counters (year, last_value) values (v_year, 1)
  on conflict (year) do update set last_value = public.incident_counters.last_value + 1
  returning last_value into v_n;
  v_num := 'INC-' || v_year || '-' || lpad(v_n::text, 5, '0');

  insert into public.incidents (number, store_id, created_by, sku, product_description, in_catalog,
    product_status_at_creation, defect_type_id, reason, customer_full_name, customer_email, customer_phone, customer_dni,
    purchase_date, incident_date, receipt_confirmed, gdpr_consent, gdpr_consent_at)
  values (v_num, v_store, auth.uid(), v_sku, v_desc, v_in_cat, case when v_in_cat then v_prod.status end,
    (d->>'defect_type_id')::int, v_motivo, v_nombre, v_email, v_phone, v_dni,
    v_compra, v_incid, v_ticket = 'true', true, now())
  returning id into v_id;

  insert into public.incident_photos (incident_id, storage_path, mime_type, size_bytes, uploaded_by)
  select v_id, o.name, o.metadata->>'mimetype', (o.metadata->>'size')::int, auth.uid()
  from storage.objects o where o.bucket_id = 'incidencias' and o.name = any(v_fotos);

  insert into public.incident_events (incident_id, user_id, event_type) values (v_id, auth.uid(), 'CREADO');
  return jsonb_build_object('id', v_id, 'number', v_num);
end $$;

create or replace function public.editar_incidencia(p_id int, d jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v public.incidents%rowtype;
  v_prod public.products%rowtype;
  n_nombre text; n_email text; n_phone text; n_dni text; n_compra date; n_incid date;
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
  n_dni    := case when d ? 'customer_dni' then nullif(upper(regexp_replace(coalesce(d->>'customer_dni', ''), '[\s.-]', '', 'g')), '') else v.customer_dni end;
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
  if n_dni is not null and length(n_dni) > 20 then raise exception 'El DNI es demasiado largo.'; end if;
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
  if n_dni is distinct from v.customer_dni then cambios := cambios || jsonb_build_object('DNI', jsonb_build_array(v.customer_dni, n_dni)); end if;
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
    customer_full_name = n_nombre, customer_email = n_email, customer_phone = n_phone, customer_dni = n_dni,
    purchase_date = n_compra, incident_date = n_incid,
    sku = n_sku, product_description = left(n_desc, 255), in_catalog = n_in_cat, product_status_at_creation = n_estado_prod,
    defect_type_id = n_defecto, reason = n_motivo, receipt_confirmed = n_ticket
  where id = p_id;

  insert into public.incident_events (incident_id, user_id, event_type, message)
  values (p_id, auth.uid(), 'EDITADO', cambios::text);
  return cambios;
end $$;

-- Importación de incidencias antiguas (central). Con p_aplicar = false, vista previa.
-- Cada fila: {tienda, fecha_incidencia, fecha_compra, sku, producto, tipo_defecto,
--             motivo, cliente, correo, telefono, resultado, respuesta}
create or replace function public.importar_incidencias(p_filas jsonb, p_nombre text, p_aplicar boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  f jsonb; i int := 0; v_err text; v_store int; v_compra date; v_incid date; v_res text; v_def int;
  v_sku text; v_desc text; v_prod public.products%rowtype; v_email text; v_phone text; v_import bigint;
  n_ok int := 0; n_err int := 0; errores jsonb := '[]'::jsonb; v_id int;
begin
  if not public.is_central() then raise exception 'Solo la central puede importar incidencias.'; end if;
  if jsonb_typeof(p_filas) <> 'array' or jsonb_array_length(p_filas) = 0 then raise exception 'El archivo no contiene filas.'; end if;
  if p_aplicar then
    insert into public.incident_imports (file_name, created_by) values (coalesce(p_nombre, 'importación'), auth.uid())
    returning id into v_import;
  end if;

  for f in select * from jsonb_array_elements(p_filas) loop
    i := i + 1; v_err := null; v_store := null; v_def := null; v_res := null;
    select id into v_store from public.stores
      where upper(code) = upper(trim(coalesce(f->>'tienda', ''))) or lower(name) = lower(trim(coalesce(f->>'tienda', '')));
    begin
      v_incid := nullif(trim(coalesce(f->>'fecha_incidencia', '')), '')::date;
      v_compra := nullif(trim(coalesce(f->>'fecha_compra', '')), '')::date;
    exception when others then v_err := 'Fecha no válida (usa AAAA-MM-DD o DD/MM/AAAA).';
    end;
    v_sku := upper(trim(coalesce(f->>'sku', '')));
    v_email := nullif(lower(trim(coalesce(f->>'correo', ''))), '');
    v_phone := nullif(trim(coalesce(f->>'telefono', '')), '');
    v_res := case upper(translate(trim(coalesce(f->>'resultado', '')), 'áéíóúÁÉÍÓÚ', 'aeiouAEIOU'))
               when '' then null when 'CAMBIO' then 'CAMBIO' when 'NO CUBRE' then 'NO_CUBRE' when 'NO_CUBRE' then 'NO_CUBRE'
               when 'REPARACION' then 'REPARACION' when 'COMPENSACION' then 'COMPENSACION'
               when 'VALE TIENDA' then 'VALE_TIENDA' when 'VALE_TIENDA' then 'VALE_TIENDA' when 'VALE' then 'VALE_TIENDA'
               when 'REEMBOLSO' then 'REEMBOLSO' else '?' end;
    select id into v_def from public.defect_types where lower(name) = lower(trim(coalesce(f->>'tipo_defecto', '')));

    if v_err is not null then null;
    elsif v_store is null then v_err := 'Tienda no encontrada: ' || coalesce(f->>'tienda', '(vacía)');
    elsif v_incid is null then v_err := 'Falta la fecha de la incidencia.';
    elsif v_sku = '' then v_err := 'Falta la referencia (SKU).';
    elsif length(trim(coalesce(f->>'cliente', ''))) = 0 then v_err := 'Falta el nombre del cliente.';
    elsif v_res = '?' then v_err := 'Resultado no válido: ' || (f->>'resultado') || ' (cambio, no cubre, reparación, compensación, vale tienda o reembolso).';
    elsif v_compra is not null and v_incid < v_compra then v_err := 'La fecha de la incidencia es anterior a la de compra.';
    end if;

    if v_err is not null then
      n_err := n_err + 1;
      if jsonb_array_length(errores) < 200 then errores := errores || jsonb_build_object('fila', i + 1, 'error', v_err); end if;
      continue;
    end if;
    n_ok := n_ok + 1;

    if p_aplicar then
      select * into v_prod from public.products where sku = v_sku;
      v_desc := coalesce(v_prod.description, nullif(trim(coalesce(f->>'producto', '')), ''), '(sin descripción)');
      insert into public.incidents (number, store_id, sku, product_description, in_catalog, product_status_at_creation,
        defect_type_id, reason, customer_full_name, customer_email, customer_phone, customer_dni, purchase_date, incident_date,
        status, resolution_type, resolution_text, resolved_at, is_historical, import_id)
      values ('HIS-' || lpad(nextval('public.historical_number_seq')::text, 5, '0'), v_store, v_sku, left(v_desc, 255),
        v_prod.sku is not null, v_prod.status, v_def, coalesce(nullif(trim(f->>'motivo'), ''), '(importada sin motivo)'),
        left(trim(f->>'cliente'), 150), v_email, v_phone,
        left(nullif(upper(regexp_replace(coalesce(f->>'dni', ''), '[\s.-]', '', 'g')), ''), 20), v_compra, v_incid,
        case when v_res is null then 'ABIERTO' else 'RESUELTO' end::public.incident_status,
        v_res::public.resolution_type, nullif(trim(coalesce(f->>'respuesta', '')), ''),
        case when v_res is not null then v_incid::timestamptz end, true, v_import)
      returning id into v_id;
      insert into public.incident_events (incident_id, user_id, event_type) values (v_id, auth.uid(), 'IMPORTADO');
    end if;
  end loop;

  if p_aplicar then
    update public.incident_imports set total = i, importadas = n_ok, errores = n_err where id = v_import;
  end if;
  return jsonb_build_object('total', i, 'validas', n_ok, 'errores', n_err, 'detalle_errores', errores);
end $$;
