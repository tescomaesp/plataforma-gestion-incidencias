import { useEffect, useState, type FormEvent } from 'react';
import { mensajeError, supabase } from '../lib/supabase';
import type { Incidencia, TipoDefecto } from '../lib/tipos';
import { AreaTexto, Aviso, Boton, Campo, Selector } from './ui';

/**
 * Formulario del administrador para corregir o ampliar los datos de una incidencia.
 * Solo envía lo que cambia; el servidor valida y deja constancia en el historial.
 */
export default function EditarIncidencia({ t, alGuardar, alCancelar }:
  { t: Incidencia; alGuardar: (resumen: string) => void; alCancelar: () => void }) {
  const [tipos, setTipos] = useState<TipoDefecto[]>([]);
  const [nombre, setNombre] = useState(t.customer_full_name);
  const [telefono, setTelefono] = useState(t.customer_phone ?? '');
  const [correo, setCorreo] = useState(t.customer_email ?? '');
  const [dni, setDni] = useState(t.customer_dni ?? '');
  const [compra, setCompra] = useState(t.purchase_date ?? '');
  const [incidencia, setIncidencia] = useState(t.incident_date);
  const [sku, setSku] = useState(t.sku);
  const [descManual, setDescManual] = useState('');
  const [defecto, setDefecto] = useState(t.defect_type_id ? String(t.defect_type_id) : '');
  const [motivo, setMotivo] = useState(t.reason);
  const [ticket, setTicket] = useState(t.receipt_confirmed ? 'si' : 'no');
  const [error, setError] = useState<string | null>(null);
  const [guardando, setGuardando] = useState(false);

  useEffect(() => {
    // Todos los tipos (también los desactivados), para no perder el que ya tiene.
    supabase.from('defect_types').select('*').order('sort').then(({ data }) => setTipos((data ?? []) as TipoDefecto[]));
  }, []);

  async function guardar(e: FormEvent) {
    e.preventDefault();
    const d: Record<string, unknown> = {};
    if (nombre.trim() !== t.customer_full_name) d.customer_full_name = nombre;
    if (telefono.trim() !== (t.customer_phone ?? '')) d.customer_phone = telefono;
    if (correo.trim().toLowerCase() !== (t.customer_email ?? '')) d.customer_email = correo;
    if (dni.trim().toUpperCase() !== (t.customer_dni ?? '')) d.customer_dni = dni;
    if (compra !== (t.purchase_date ?? '')) d.purchase_date = compra;
    if (incidencia !== t.incident_date) d.incident_date = incidencia;
    if (sku.trim().toUpperCase() !== t.sku) d.sku = sku;
    if (descManual.trim()) d.product_description = descManual;
    if (defecto !== (t.defect_type_id ? String(t.defect_type_id) : '')) d.defect_type_id = defecto ? Number(defecto) : null;
    if (motivo.trim() !== t.reason) d.reason = motivo;
    if ((ticket === 'si') !== t.receipt_confirmed) d.receipt_confirmed = ticket === 'si';
    if (Object.keys(d).length === 0) { alCancelar(); return; }

    setGuardando(true); setError(null);
    const { data, error } = await supabase.rpc('editar_incidencia', { p_id: t.id, d });
    setGuardando(false);
    if (error) { setError(mensajeError(error)); return; }
    const campos = Object.keys((data ?? {}) as object);
    alGuardar(campos.length ? `Datos guardados: ${campos.join(', ').toLowerCase()}. Queda registrado en el historial.` : 'No había cambios que guardar.');
  }

  return (
    <form onSubmit={guardar} className="flex flex-col gap-4 rounded-lg border-2 border-esmalte bg-white p-5">
      <div>
        <h2 className="text-xl font-bold">Editar datos de la incidencia</h2>
        <p className="text-sm text-acero">Solo el administrador puede editar. Cada cambio queda registrado en el historial con el valor anterior.</p>
      </div>
      {error && <Aviso tipo="error">{error}</Aviso>}
      <Campo id="ed-nombre" etiqueta="Nombre completo del cliente" required value={nombre} onChange={(e) => setNombre(e.target.value)} />
      <div className="grid gap-4 sm:grid-cols-2">
        <Campo id="ed-telefono" etiqueta="Teléfono" type="tel" value={telefono} onChange={(e) => setTelefono(e.target.value)} />
        <Campo id="ed-correo" etiqueta="Correo electrónico" type="email" value={correo} onChange={(e) => setCorreo(e.target.value)} />
      </div>
      <Campo id="ed-dni" etiqueta="DNI / NIE" value={dni} maxLength={20} onChange={(e) => setDni(e.target.value)} />
      <div className="grid gap-4 sm:grid-cols-2">
        <Campo id="ed-compra" etiqueta="Fecha de compra" type="date" value={compra} onChange={(e) => setCompra(e.target.value)} />
        <Campo id="ed-incidencia" etiqueta="Fecha de la incidencia" type="date" required value={incidencia} onChange={(e) => setIncidencia(e.target.value)} />
      </div>
      <div className="grid gap-4 sm:grid-cols-[12rem_1fr]">
        <Campo id="ed-sku" etiqueta="Referencia" required value={sku} onChange={(e) => setSku(e.target.value)} />
        <Campo id="ed-desc" etiqueta="Descripción (solo si no está en el catálogo)" value={descManual}
          placeholder={t.product_description} onChange={(e) => setDescManual(e.target.value)} />
      </div>
      <div className="grid gap-4 sm:grid-cols-2">
        <Selector id="ed-defecto" etiqueta="Tipo de defecto" value={defecto} onChange={(e) => setDefecto(e.target.value)}>
          <option value="">Sin tipo</option>
          {tipos.map((x) => <option key={x.id} value={x.id}>{x.name}{x.active ? '' : ' (desactivado)'}</option>)}
        </Selector>
        <Selector id="ed-ticket" etiqueta="¿Entrega ticket de compra?" value={ticket} onChange={(e) => setTicket(e.target.value)}>
          <option value="si">Sí entrega ticket</option>
          <option value="no">No entrega ticket</option>
        </Selector>
      </div>
      <AreaTexto id="ed-motivo" etiqueta="Motivo" required value={motivo} onChange={(e) => setMotivo(e.target.value)} />
      <div className="flex flex-wrap gap-3">
        <Boton type="submit" disabled={guardando}>{guardando ? 'Guardando…' : 'Guardar cambios'}</Boton>
        <Boton type="button" variante="discreto" onClick={alCancelar}>Cancelar</Boton>
      </div>
    </form>
  );
}
