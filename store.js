// The real database (Supabase). preview.js offers the same doors (state, call, join, login, logout)
// without a database, to try the app; it is never put online because it names people.
(function () {
  const err = (code) => Object.assign(new Error(code), { code });
  const KNOWN = ['too_soon', 'closed', 'bad_date', 'audience_locked', 'not_player', 'host', 'too_many', 'not_found', 'bad'];

  // ---------------------------------------------------------------- the real one
  function live({ url, key, domain }) {
    const K = 'bubulle:session'; let s = null; try { s = JSON.parse(localStorage.getItem(K)); } catch {}
    const keepS = (v) => { s = v; try { v ? localStorage.setItem(K, JSON.stringify(v)) : localStorage.removeItem(K); } catch {} };
    async function http(path, body, token) {
      let r; const c = new AbortController(), t = setTimeout(() => c.abort(), 15000);
      try { r = await fetch(url + path, { method: 'POST', signal: c.signal, headers: { apikey: key, 'Content-Type': 'application/json', ...(token ? { Authorization: 'Bearer ' + token } : {}) }, body: JSON.stringify(body) }); }
      catch { throw err('offline'); } finally { clearTimeout(t); }
      const text = await r.text(); let j = null; try { j = JSON.parse(text); } catch {}
      if (!r.ok) throw Object.assign(err(r.status === 429 ? 'many' : (j && (KNOWN.includes(j.message) ? j.message : j.code_name)) || 'other'), { status: r.status });
      return j;
    }
    let refreshing = null;
    async function token() {
      if (!s) throw err('signed_out');
      if (s.until > Date.now() + 60000) return s.access;
      refreshing ||= http('/auth/v1/token?grant_type=refresh_token', { refresh_token: s.refresh }).then(save, (e) => { if (e.status >= 400 && e.status < 500 && e.status !== 429) { keepS(null); throw err('signed_out'); } throw e; }).finally(() => { refreshing = null; });
      await refreshing; return s.access;
    }
    const save = (j) => keepS({ access: j.access_token, refresh: j.refresh_token, until: Date.now() + j.expires_in * 1000 });
    const call = async (fn, args = {}) => { const t = await token(); try { return await http('/rest/v1/rpc/' + fn, args, t); } catch (e) { if (e.status === 401) { s.until = 0; return http('/rest/v1/rpc/' + fn, args, await token()); } throw e; } };
    const login = async (user, password) => { try { save(await http('/auth/v1/token?grant_type=password', { email: user.trim().toLowerCase() + '@' + domain, password })); } catch (e) { throw e.status === 400 || e.status === 422 ? err('login') : e; } };
    return { mode: 'live', where: () => 'account', ready: async () => {}, signedIn: () => !!s, call, login, state: () => call('app_state'),
      info: (code) => http('/rest/v1/rpc/invite_info', { c: code }),
      reveal: (code, mine) => http('/rest/v1/rpc/invite_reveal', { c: code, mine }),
      join: async (o) => { await http('/functions/v1/join', o); await login(o.handle, o.password); },
      logout: () => { const a = s && s.access; keepS(null); if (a) fetch(url + '/auth/v1/logout?scope=local', { method: 'POST', headers: { apikey: key, Authorization: 'Bearer ' + a } }).catch(() => {}); } };
  }

  if (window.CONFIG && CONFIG.url) window.STORE = live(CONFIG);
})();
