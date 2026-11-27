import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react';
import { mensajeError, supabase } from '../lib/supabase';
import { fechaHora } from '../lib/formato';
import { Aviso, Boton } from './ui';

interface Mensaje { id: number; autor: 'CENTRAL' | 'TIENDA'; body: string; created_at: string }

/**
 * Conversación entre la central y la tienda dentro de una incidencia.
 * Solo se puede escribir mientras está en revisión; después queda como registro.
 */
export default function Conversacion({ incidenciaId, abierta, soyCentral, alEnviar }:
  { incidenciaId: number; abierta: boolean; soyCentral: boolean; alEnviar?: () => void }) {
  const [mensajes, setMensajes] = useState<Mensaje[]>([]);
  const [texto, setTexto] = useState('');
  const [enviando, setEnviando] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const final = useRef<HTMLDivElement>(null);

  const cargar = useCallback(async () => {
    const { data } = await supabase.from('incident_messages').select('id, autor, body, created_at')
      .eq('incident_id', incidenciaId).order('created_at');
    setMensajes((data ?? []) as Mensaje[]);
  }, [incidenciaId]);

  useEffect(() => { cargar(); }, [cargar]);
  // Mientras está en revisión, se comprueba cada 20 s si hay mensajes nuevos.
  useEffect(() => {
    if (!abierta) return;
    const t = setInterval(cargar, 20000);
    return () => clearInterval(t);
  }, [abierta, cargar]);
  useEffect(() => { final.current?.scrollIntoView({ block: 'nearest' }); }, [mensajes.length]);

  async function enviar(e: FormEvent) {
    e.preventDefault();
    if (!texto.trim()) return;
    setEnviando(true); setError(null);
    const { error } = await supabase.rpc('enviar_mensaje', { p_id: incidenciaId, p_texto: texto });
    setEnviando(false);
    if (error) { setError(mensajeError(error)); return; }
    setTexto(''); await cargar(); alEnviar?.();
  }

  if (!abierta && mensajes.length === 0) return null;
  const mio = (m: Mensaje) => (m.autor === 'CENTRAL') === soyCentral;

  return (
    <section aria-label="Conversación con la tienda" className="flex flex-col gap-3 rounded-lg border border-pizarra bg-white p-5">
      <div>
        <h2 className="text-xl font-bold">Conversación {soyCentral ? 'con la tienda' : 'con la central'}</h2>
        <p className="text-sm text-acero">
          {abierta ? 'Abierta mientras la incidencia está en revisión. Se actualiza sola cada pocos segundos.'
            : 'Conversación cerrada. Queda guardada como parte del ticket.'}
        </p>
      </div>
      {mensajes.length === 0 ? <p className="text-acero">Todavía no hay mensajes.</p> : (
        <ol className="flex max-h-96 flex-col gap-2 overflow-y-auto rounded-md bg-porcelana p-3">
          {mensajes.map((m) => (
            <li key={m.id} className={`flex max-w-[85%] flex-col rounded-lg px-3 py-2 ${mio(m)
              ? 'self-end bg-pizarra text-white' : 'self-start border border-linea bg-white'}`}>
              <span className={`text-xs font-bold ${mio(m) ? 'text-white/80' : 'text-acero'}`}>
                {m.autor === 'CENTRAL' ? 'Central' : 'Tienda'} · {fechaHora(m.created_at)}
              </span>
              <span className="whitespace-pre-wrap">{m.body}</span>
            </li>
          ))}
          <div ref={final} />
        </ol>
      )}
      {error && <Aviso tipo="error">{error}</Aviso>}
      {abierta && (
        <form onSubmit={enviar} className="flex flex-col gap-2 sm:flex-row sm:items-end">
          <label className="sr-only" htmlFor="mensaje">Escribe un mensaje</label>
          <textarea id="mensaje" rows={2} maxLength={2000} value={texto} onChange={(e) => setTexto(e.target.value)}
            onKeyDown={(e) => { if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) enviar(e); }}
            placeholder={soyCentral ? 'Pregunta o indica algo a la tienda…' : 'Responde a la central…'}
            className="min-h-11 flex-1 rounded-md border border-linea bg-white px-3 py-2 focus:border-pizarra focus:outline-none focus:ring-2 focus:ring-pizarra/30" />
          <Boton type="submit" disabled={enviando || !texto.trim()}>{enviando ? 'Enviando…' : 'Enviar'}</Boton>
        </form>
      )}
    </section>
  );
}
