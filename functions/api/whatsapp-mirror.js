// Axis — Receptor do espelho WhatsApp -> CRM da Dra. Joice
// POST /api/whatsapp-mirror  (Cloudflare Pages Function)
// Recebe os eventos da bridge (contrato ESPELHO-CRM.md, schemaVersion 1),
// valida o header X-Api-Key DENTRO do banco (RPC joice_wa_mirror_ingest,
// hash sha256 em joice.robot_keys) e grava conversa/mensagens no schema joice.
// A chave nunca fica neste codigo: ela chega no header e so o hash existe no banco.
import { SB, KEY } from '../_lib.js';

export async function onRequestPost(ctx) {
  const key = ctx.request.headers.get('x-api-key') || '';
  if (!key) return Response.json({ ok: false, error: 'unauthorized' }, { status: 401 });
  let p;
  try { p = await ctx.request.json(); } catch (e) {
    return Response.json({ ok: false, error: 'invalid_json' }, { status: 400 });
  }
  const r = await fetch(`${SB}/rest/v1/rpc/joice_wa_mirror_ingest`, {
    method: 'POST',
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_key: key, p })
  });
  const t = await r.text();
  if (!r.ok) {
    let m = ''; try { m = JSON.parse(t).message; } catch (e) {}
    if (m === 'chave_invalida') return Response.json({ ok: false, error: 'unauthorized' }, { status: 401 });
    return Response.json({ ok: false, error: m || 'ingest_failed' }, { status: 400 });
  }
  return Response.json(t ? JSON.parse(t) : { ok: true });
}

export async function onRequest(ctx) {
  if (ctx.request.method !== 'POST') {
    return Response.json({ ok: false, error: 'method_not_allowed' }, { status: 405 });
  }
  return onRequestPost(ctx);
}
