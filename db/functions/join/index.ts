// "join": turns an invitation into an account. The only server code of the app.
// It checks the invitation, makes the sign-in account (no e-mail is ever sent: the address is a
// hidden one built from the username) and hands the player over to it.
// Deploy with verify_jwt off: people who join have no account yet.
const DOMAIN = 'players.bubulle.invalid';   // same as in web/config.js
const json = (status: number, body: unknown) => new Response(JSON.stringify(body), { status, headers: { 'Content-Type': 'application/json', 'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'apikey, content-type, authorization' } });

export function makeHandler(url: string, secret: string) {
  const admin = async (path: string, method: string, body: unknown) => {
    const headers: Record<string, string> = { apikey: secret, 'Content-Type': 'application/json' };
    if (!secret.startsWith('sb_')) headers.Authorization = 'Bearer ' + secret;   // old-style keys are tokens, the new ones are not
    const r = await fetch(url + path, { method, headers, body: JSON.stringify(body) });
    const text = await r.text(); return { ok: r.ok, status: r.status, data: text ? JSON.parse(text) : null };
  };
  return async (req: Request): Promise<Response> => {
    if (req.method === 'OPTIONS') return json(200, {});
    if (req.method !== 'POST') return json(405, { code_name: 'other' });
    let b; try { b = await req.json(); } catch { return json(400, { code_name: 'other' }); }
    const code = String(b.code || ''), handle = String(b.handle || '').trim().toLowerCase(), password = String(b.password || ''), name = String(b.name || '').trim().slice(0, 30), lang = b.lang === 'fr' ? 'fr' : 'en';
    const rel = /^[a-z]{3,20}$/.test(String(b.rel || '')) ? String(b.rel) : null, young = b.young === true, hue = Number.isInteger(b.hue) && b.hue >= 0 && b.hue < 12 ? b.hue : null;
    if (!/^[a-z0-9]{10,64}$/.test(code)) return json(400, { code_name: 'used' });
    if (!/^[a-z0-9_-]{2,20}$/.test(handle)) return json(400, { code_name: 'handle' });
    if (password.length < 8 || password.length > 72) return json(400, { code_name: 'weak' });
    const c = await admin('/rest/v1/rpc/claim_check', 'POST', { c: code, h: handle });
    if (!c.ok) return json(500, { code_name: 'other' });
    if (!c.data) return json(400, { code_name: 'used' });
    if (c.data.taken) return json(400, { code_name: 'taken' });
    if (!name && !c.data.player) return json(400, { code_name: 'need_name' });
    let user = c.data.user_id;
    if (user) { const u = await admin('/auth/v1/admin/users/' + user, 'PUT', { password }); if (!u.ok) return json(u.status === 422 ? 400 : 500, { code_name: u.status === 422 ? 'weak' : 'other' }); }
    else {
      const u = await admin('/auth/v1/admin/users', 'POST', { email: handle + '@' + DOMAIN, password, email_confirm: true });
      if (!u.ok) { console.error('create user', u.status, u.data); return json(u.status === 422 ? 400 : 500, { code_name: u.data?.error_code === 'weak_password' ? 'weak' : u.data?.error_code === 'email_exists' ? 'taken' : 'other' }); }
      user = u.data.id;
    }
    const done = await admin('/rest/v1/rpc/claim', 'POST', { c: code, u: user, h: handle, n: name, l: lang, r: rel, y: young, k: hue });
    if (!done.ok) { if (!c.data.user_id) await admin('/auth/v1/admin/users/' + user, 'DELETE', {}); return json(400, { code_name: 'used' }); }
    return json(200, { ok: true });
  };
}
// deno-lint-ignore no-explicit-any
const D = (globalThis as any).Deno;
if (D?.serve) { const keys = JSON.parse(D.env.get('SUPABASE_SECRET_KEYS') || '{}'); D.serve(makeHandler(D.env.get('SUPABASE_URL'), keys.default || Object.values(keys)[0] || D.env.get('SUPABASE_SERVICE_ROLE_KEY'))); }
