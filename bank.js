// The money, in the browser. The database has its own copy of this rule (game.nets in db/schema.sql);
// tests/db.test.mjs checks that both give the same euros.
//
// Fine = (miss in points)² / 100, split equally among everybody else who had a number. It is paid
// day by day over the life of the question: day d uses the number that stood when the day began.
// The goldfish always says 50. The person a question is about wins and loses nothing.
(function (root) {
  const dayOf = (iso) => new Date(iso).toLocaleDateString('sv-SE', { timeZone: 'Europe/Paris' });
  const num = (d) => Date.parse(d + 'T00:00:00Z') / 864e5;
  /** One moment: numbers = {player: pct}, result 100 or 0 -> {player: euros}. The fish is added here. */
  function split(numbers, r) {
    const all = { ...numbers, fish: 50 }, ks = Object.keys(all), f = {}; let pot = 0;
    for (const k of ks) pot += f[k] = (r - all[k]) ** 2 / 100;
    const out = {}; for (const k of ks) out[k] = ks.length > 1 ? (pot - f[k]) / (ks.length - 1) - f[k] : 0;
    return out;
  }
  /** answers: [{q, p, pct, at}] in the order they were given. Returns [{question, player, net, settled}]. */
  function nets(questions, answers) {
    const out = [];
    for (const q of questions) {
      const settled = q.status === 'yes' || q.status === 'no';
      if (!settled && q.status !== 'open') continue;
      const o = num(q.opens), h = num(settled ? q.happened_on : q.closes);
      if (h <= o) continue;
      const a = answers.filter((x) => x.q === q.id && x.p !== q.about).map((x) => ({ ...x, d: Math.max(num(dayOf(x.at)), o), raw: num(dayOf(x.at)) })).filter((x) => x.raw < h);
      const last = {}; for (const x of a) last[x.p] = x.pct;
      const vs = Object.values(last), mean = vs.reduce((s, v) => s + v, 0) / (vs.length || 1) / 100;
      const ends = settled ? [[q.status === 'yes' ? 100 : 0, 1]] : [[100, mean], [0, 1 - mean]].filter((e) => vs.length && e[1] > 0);
      const cuts = [...new Set([o, ...a.map((x) => x.d)])].sort((x, y) => x - y), sum = {};
      cuts.forEach((d, i) => {
        const now = {}; for (const x of a) if (x.d <= d) now[x.p] = x.pct;
        if (!Object.keys(now).length) return;
        const w = ((cuts[i + 1] ?? h) - d) / (h - o);
        for (const [r, p] of ends) for (const [k, v] of Object.entries(split(now, r))) sum[k] = (sum[k] || 0) + v * w * p;
      });
      for (const [player, net] of Object.entries(sum)) out.push({ question: q.id, player, net, settled });
    }
    return out;
  }
  root.BANK = { split, nets, dayOf };
})(typeof window === 'undefined' ? globalThis : window);
