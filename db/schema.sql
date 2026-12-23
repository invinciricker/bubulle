-- =====================================================================================
-- Bubulle: the whole database.
--
-- The tables live in the schema "game", which Supabase does not put online. The only doors
-- are the functions of "public" at the end of this file. Each one first asks "who are you?"
-- (game.me) and "may you see this question?" (game.can_see).
--
-- A note is a prediction one friend makes about another. The two of them see it; others only if
-- it was opened to them AND the other of the two said yes. A sealed note hides its words and
-- number from the person it is about until the day it opens.
-- Private questions: only the author, the person it is about and the people they ticked.
-- Whoever runs the Supabase project (Erick) can still read the tables: the app says so.
-- =====================================================================================
create schema if not exists game;
revoke all on schema game from public;

create table game.players (
  id text primary key default substr(replace(gen_random_uuid()::text, '-', ''), 1, 10),
  user_id uuid unique,                       -- the sign-in account, once they joined
  handle text unique check (handle ~ '^[a-z0-9_-]{2,20}$'),
  name text not null check (char_length(name) between 1 and 30),
  kind text not null default 'human' check (kind in ('human', 'ai')),
  rel text check (char_length(rel) <= 20),   -- sister, friend... (the list is in the app)
  rel_text text check (char_length(rel_text) <= 40),   -- own words, instead of the list
  rel_to text references game.players on delete set null,
  lang text not null default 'en' check (lang in ('en', 'fr')),
  hue int not null default 0 check (hue between 0 and 11),
  host boolean not null default false,
  young boolean not null default false,      -- under 18: no love life content, in either direction
  hello text check (char_length(hello) <= 140),   -- the line that greets them, written by whoever invites them
  link text unique,                          -- their own link: anybody who has it can join as their friend
  invited_by text references game.players on delete set null,
  joined_at timestamptz,
  created_at timestamptz not null default now()
);

create table game.invites (
  code text primary key default substr(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 1, 24),
  player text not null references game.players on delete cascade,
  made_by text references game.players on delete cascade,
  made_at timestamptz not null default now(),
  used_at timestamptz
);

create table game.questions (
  id text primary key default substr(replace(gen_random_uuid()::text, '-', ''), 1, 10),
  kind text not null default 'bet' check (kind in ('bet', 'resolution', 'note')),
  cat text not null check (cat in ('love','money','wins','fails','gang','reso','ai','space','science','planet','world','sport','screen','weird','us','brave','work','family','dreams','grow','every','silly')),
  adult boolean not null default false,      -- hidden from under-18s, like the whole love theme
  q_en text check (char_length(q_en) <= 180), q_fr text check (char_length(q_fr) <= 180),
  rule_en text check (char_length(rule_en) <= 500), rule_fr text check (char_length(rule_fr) <= 500),
  note_en text check (char_length(note_en) <= 500), note_fr text check (char_length(note_fr) <= 500),
  source text check (source like 'https://%' and char_length(source) <= 300),
  unchecked boolean not null default false,  -- facts written from memory
  about text references game.players on delete cascade,
  author text not null references game.players on delete cascade,
  audience text not null default 'all' check (audience in ('all', 'some', 'two')),
  ok boolean not null default true,          -- notes: did the other one agree to show it?
  asked_by text references game.players on delete set null,
  seal date,                                 -- notes: the day it opens
  status text not null default 'open' check (status in ('waiting', 'open', 'yes', 'no', 'void')),
  opens date not null,
  closes date not null,
  happened_on date,
  settled_by text references game.players on delete set null,
  target int check (target between 1 and 52),     -- resolutions: how many good weeks make a YES
  edited_at timestamptz,
  created_at timestamptz not null default now(),
  check (coalesce(q_en, q_fr) is not null and (kind = 'note' or coalesce(rule_en, rule_fr) is not null)),
  check (kind = 'note' or (audience <> 'two' and ok and seal is null)),
  check (kind <> 'note' or (about is not null and about <> author)),
  check ((status in ('yes', 'no')) = (happened_on is not null)),
  check (kind <> 'resolution' or (about is not null and target is not null))
);
create index on game.questions (about);

create table game.ticks (                    -- who may see a private question
  question text references game.questions on delete cascade,
  player text references game.players on delete cascade,
  primary key (question, player)
);

create table game.answers (                  -- every number ever given; the latest one counts
  id bigint generated always as identity primary key,
  question text not null references game.questions on delete cascade,
  player text not null references game.players on delete cascade,
  pct int not null check (pct between 0 and 100),
  hope int check (hope in (0, 1)),           -- notes: what they hope, beside what they think
  why text check (char_length(why) <= 400), why_fr text check (char_length(why_fr) <= 400),
  at timestamptz not null default now()
);
create index on game.answers (question, player, at);

create table game.messages (                 -- the talk under a note
  id bigint generated always as identity primary key,
  question text not null references game.questions on delete cascade,
  player text not null references game.players on delete cascade,
  text text not null check (char_length(text) between 1 and 400),
  at timestamptz not null default now()
);
create index on game.messages (question);

create table game.weeks (                    -- resolutions: one line per week
  question text references game.questions on delete cascade,
  week int check (week between 1 and 52),
  kept boolean not null,
  primary key (question, week)
);

create table game.cheers (
  id bigint generated always as identity primary key,
  question text not null references game.questions on delete cascade,
  player text not null references game.players on delete cascade,
  kind text not null check (kind in ('bravo', 'allez', 'oeil')),
  day date not null,
  unique (question, player, day)
);

-- ------------------------------------------------------------------ who, when, may they?
create function game.today() returns date language sql stable set search_path = '' as
$$ select (now() at time zone 'Europe/Paris')::date $$;

create function game.day(t timestamptz) returns date language sql immutable set search_path = '' as
$$ select (t at time zone 'Europe/Paris')::date $$;

create function game.me() returns text language plpgsql stable set search_path = '' as $$
declare p text;
begin
  select id into p from game.players where user_id = auth.uid();
  if p is null then raise exception 'not_player'; end if;
  return p;
end $$;

-- Circles. You see your friends and the friends of your friends: two steps along "who invited whom".
-- Everybody further away stays unknown to you, and you to them.
create function game.near(a text, b text) returns boolean language sql stable set search_path = '' as $$
  select a = b or exists (select 1 from game.players x left join game.players xi on xi.id = x.invited_by, game.players y left join game.players yi on yi.id = y.invited_by
    where x.id = a and y.id = b and (y.kind = 'ai' or x.invited_by = b or y.invited_by = a or x.invited_by = y.invited_by or xi.invited_by = b or yi.invited_by = a)) $$;
-- The name of somebody further away, for the viewer: a code that says nothing.
create function game.mask(viewer text, p text) returns text language sql stable set search_path = '' as
$$ select case when p is null or game.near(viewer, p) then p else 'x' || substr(md5(p || viewer), 1, 8) end $$;

create function game.can_see(q game.questions, p text) returns boolean language sql stable set search_path = '' as $$
  select case
    when p in (q.author, coalesce(q.about, q.author)) then true
    when (q.cat = 'love' or q.adult) and exists (select 1 from game.players where id = p and young) then false
    when q.status = 'waiting' or q.audience = 'two' or not q.ok then false
    when q.audience = 'all' then (q.about is null or game.near(p, q.about))
      and (game.near(p, q.author) or q.about is null and exists (select 1 from game.players where id = q.author and host))
    else exists (select 1 from game.ticks t where t.question = q.id and t.player = p)
  end $$;

-- A sealed note, for the person it is about, before its day.
create function game.is_sealed(q game.questions, p text) returns boolean language sql stable set search_path = '' as
$$ select q.kind = 'note' and q.seal is not null and p = q.about and game.today() < q.seal $$;

-- Who may edit and settle: the person it is about; else the author or the host.
create function game.mine(q game.questions, p text) returns boolean language sql stable set search_path = '' as $$
  select case
    when q.about is not null then p = q.about or (q.status = 'waiting' and p = q.author)
    else p = q.author or (q.audience = 'all' and exists (select 1 from game.players where id = p and host))
  end $$;

create function game.others_in(q text, p text) returns boolean language sql stable set search_path = '' as
$$ select exists (select 1 from game.answers a join game.players x on x.id = a.player
                  where a.question = q and a.player <> p and x.kind = 'human') $$;

-- ------------------------------------------------------------------ the money
-- Fine = (miss in points)² / 100 euros, split equally among everybody else who had a number.
-- It is paid day by day over the life of the question: day d uses the number that stood when
-- the day began, so a late answer plays for less and nobody can answer after the fact.
-- The goldfish (null player) always says 50. The person a question is about wins and loses
-- nothing: they can change the result.
-- Settled questions give their real result; open ones are priced at the players' average.
create function game.nets(p_viewer text, p_private boolean)
returns table (question text, player text, net numeric, settled boolean)
language sql stable set search_path = '' as $$
with qs as (
  select q.id, q.about, q.opens o, q.status in ('yes', 'no') settled,
         case when q.status in ('yes', 'no') then q.happened_on else q.closes end h,
         case q.status when 'yes' then 100 when 'no' then 0 end r
  from game.questions q
  where q.status in ('open', 'yes', 'no') and q.kind <> 'note'   -- no money between friends
    and (case when p_private then q.audience = 'some' and game.can_see(q, p_viewer) else q.audience = 'all' end)
), a as (
  select x.id, x.question, x.player, x.pct, greatest(game.day(x.at), qs.o) d
  from game.answers x join qs on qs.id = x.question
  where game.day(x.at) < qs.h and x.player is distinct from qs.about
), mean as (
  select question, avg(pct) / 100 p from (
    select distinct on (question, player) question, pct from a order by question, player, id desc) z group by question
), cuts as (
  select id question, o d from qs where h > o union select question, d from a
), seg as (
  select c.question, c.d, lead(c.d, 1, qs.h) over (partition by c.question order by c.d) - c.d len, qs.h - qs.o life
  from cuts c join qs on qs.id = c.question
), act as (
  select distinct on (s.question, s.d, a.player) s.question, s.d, s.len, s.life, a.player, a.pct
  from seg s join a on a.question = s.question and a.d <= s.d
  order by s.question, s.d, a.player, a.id desc
), all_in as (
  select * from act union all select question, d, len, life, null, 50 from seg
), priced as (                               -- a settled question has one ending, an open one has two
  select i.*, e.r, e.w, qs.settled from all_in i join qs on qs.id = i.question
  left join mean m on m.question = i.question
  cross join lateral (values (100, case when qs.settled then (qs.r = 100)::int else m.p end),
                             (0,   case when qs.settled then (qs.r = 0)::int else 1 - m.p end)) e(r, w)
  where e.w > 0
), fines as (
  select *, power(r - pct, 2)::numeric / 100 fine,
         count(*) over s n, sum(power(r - pct, 2)::numeric / 100) over s pot
  from priced window s as (partition by question, d, r)
)
select question, coalesce(player, 'fish'),
       sum(w * len / life * ((pot - fine) / (n - 1) - fine)), bool_and(settled)
from fines where n > 1 group by question, player
$$;

-- ------------------------------------------------------------------ the doors
-- Everything this player may see, in one answer.
create function public.app_state() returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare m text := game.me(); is_host boolean;
begin
  select host into is_host from game.players where id = m;
  return jsonb_build_object(
    'me', m, 'today', game.today(),
    'players', (select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind, 'rel', rel, 'rel_text', rel_text,
        'rel_to', game.mask(m, rel_to), 'hue', hue, 'host', host, 'nolove', young, 'joined', joined_at is not null, 'lang', lang,
        'handle', case when id = m or is_host then handle end, 'hello', case when joined_at is null and invited_by = m then hello end,
        'ours', invited_by = m) order by created_at) from game.players where game.near(m, id)),
    'invites', (select coalesce(jsonb_agg(jsonb_build_object('code', i.code, 'player', i.player)), '[]') from game.invites i
        where i.used_at is null and (i.made_by = m or is_host)),
    'link', (select link from game.players where id = m),
    'questions', (select coalesce(jsonb_agg(
      case when game.is_sealed(q, m) then jsonb_build_object('id', q.id, 'kind', 'note', 'cat', 'us', 'author', q.author, 'about', q.about, 'seal', q.seal, 'sealed', true, 'status', q.status,
        'opens', q.opens, 'closes', q.closes, 'audience', 'two', 'ok', true, 'people', '[]'::jsonb, 'at', q.created_at, 'mine', false, 'answers', '[]'::jsonb, 'hist', '[]'::jsonb, 'msgs', '[]'::jsonb, 'n', 1)
      else to_jsonb(q) - 'created_at' || jsonb_build_object(
        'at', q.created_at,
        -- a note's numbers and talk open once yours is in, like every other number
        'hist', case when q.kind = 'note' then (select coalesce(jsonb_agg(jsonb_build_object('p', game.mask(m, a.player), 'pct', a.pct, 'why', a.why, 'why_fr', a.why_fr, 'hope', a.hope, 'at', a.at) order by a.id), '[]')
             from game.answers a where a.question = q.id and (q.status <> 'open' or exists (select 1 from game.answers b where b.question = q.id and b.player = m))) end,
        'msgs', case when q.kind = 'note' then (select coalesce(jsonb_agg(jsonb_build_object('p', game.mask(m, g.player), 'text', g.text, 'at', g.at) order by g.id), '[]')
             from game.messages g where g.question = q.id and (q.status <> 'open' or exists (select 1 from game.answers b where b.question = q.id and b.player = m))) end,
        'mine', game.mine(q, m),
        'people', case when q.audience = 'some' or q.kind = 'note' then (select coalesce(jsonb_agg(game.mask(m, t.player)), '[]') from game.ticks t where t.question = q.id) end,
        'author', game.mask(m, q.author), 'asked_by', game.mask(m, q.asked_by),
        'locked', game.others_in(q.id, m),
        'n', (select count(distinct a.player) from game.answers a where a.question = q.id),
        'weeks', case when q.kind = 'resolution' then (select coalesce(jsonb_object_agg(w.week, w.kept), '{}') from game.weeks w where w.question = q.id) end,
        'cheers', case when q.kind = 'resolution' then (select coalesce(jsonb_agg(jsonb_build_object('p', game.mask(m, c.player), 'kind', c.kind, 'day', c.day) order by c.id), '[]')
             from game.cheers c where c.question = q.id) end,
        -- the others' numbers stay sealed until yours is in
        'answers', (select coalesce(jsonb_agg(jsonb_build_object('p', game.mask(m, z.player), 'pct', z.pct, 'why', case when game.near(m, z.player) then z.why end, 'why_fr', case when game.near(m, z.player) then z.why_fr end, 'at', z.at,
                  'first', z.first, 'changes', z.n - 1)), '[]')
             from (select distinct on (a.player) a.player, a.pct, a.why, a.why_fr, a.at, count(*) over (partition by a.player) n,
                     first_value(a.pct) over (partition by a.player order by a.id) first
                   from game.answers a where a.question = q.id and q.kind <> 'note'
                     and (a.player = m or q.status in ('yes', 'no', 'void')
                          or exists (select 1 from game.answers b where b.question = q.id and b.player = m))
                   order by a.player, a.id desc) z)
      ) end order by q.created_at, q.id), '[]') from game.questions q where game.can_see(q, m)),
    'bank', (select jsonb_object_agg(k, v) from (
        select 'public' k, (select coalesce(jsonb_agg(to_jsonb(n) || jsonb_build_object('player', game.mask(m, n.player))), '[]') from game.nets(m, false) n where settled) v
        union all select 'private', (select coalesce(jsonb_agg(to_jsonb(n) || jsonb_build_object('player', game.mask(m, n.player))), '[]') from game.nets(m, true) n where settled)
        union all select 'track', (select coalesce(jsonb_object_agg(game.mask(m, player), net), '{}') from (select player, sum(net) net from game.nets(m, false) group by player) t)
        union all select 'numbers', (select coalesce(jsonb_object_agg(game.mask(m, player), n), '{}') from (select a.player, count(distinct a.question) n from game.answers a
             join game.questions q on q.id = a.question where q.audience = 'all' group by a.player) t)) b)
  );
end $$;

create function public.lock_in(q text, pct int, why text default null) returns void language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare m text := game.me(); x game.questions; last game.answers;
begin
  select * into x from game.questions where id = q;
  if x.id is null or not game.can_see(x, m) or x.kind = 'note' then raise exception 'not_found'; end if;
  if x.status <> 'open' or game.today() > x.closes then raise exception 'closed'; end if;
  if pct is null or pct < 1 or pct > 99 then raise exception 'bad'; end if;
  select * into last from game.answers a where a.question = q and a.player = m order by id desc limit 1;
  if last.pct = lock_in.pct then
    update game.answers a set why = nullif(trim(lock_in.why), '') where a.id = last.id;   -- same number: only the reason changes
    return;
  end if;
  if last.at > now() - interval '7 days' then raise exception 'too_soon'; end if;
  insert into game.answers (question, player, pct, why) values (q, m, pct, nullif(trim(why), ''));
end $$;

create function public.save_question(p jsonb) returns text language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); x game.questions; old game.questions; ppl text[]; isnew boolean; ans boolean := false; r text;
begin
  select * into old from game.questions where id = p->>'id';
  isnew := old.id is null;
  if isnew and p ? 'id' then raise exception 'not_found'; end if;
  if old.kind = 'note' or p->>'kind' = 'note' or coalesce(p->>'audience', 'some') not in ('all', 'some') then raise exception 'bad'; end if;
  if p->>'cat' = 'love' and exists (select 1 from game.players where young and id in (m, p->>'about')) then raise exception 'bad'; end if;
  if not isnew and not game.mine(old, m) then raise exception 'not_yours'; end if;
  if not isnew and old.status not in ('open', 'waiting') then raise exception 'closed'; end if;
  ppl := array(select distinct jsonb_array_elements_text(coalesce(p->'people', '[]')));
  if exists (select 1 from unnest(ppl) u where not exists (select 1 from game.players g where g.id = u and g.kind = 'human' and g.joined_at is not null and game.near(m, g.id))) then raise exception 'bad'; end if;
  if isnew then
    if not exists (select 1 from game.players where id = m and host) and (select count(*) from game.questions where author = m and created_at > now() - interval '1 day') >= 60 then raise exception 'too_many'; end if;
    if p->>'about' is not null and not exists (select 1 from game.players where id = p->>'about' and kind = 'human' and game.near(m, id)) then raise exception 'bad'; end if;
    if coalesce(p->>'kind', 'bet') = 'resolution' and p->>'about' is distinct from m then raise exception 'not_yours'; end if;
    insert into game.questions (kind, cat, q_en, q_fr, rule_en, rule_fr, note_en, note_fr, about, author, audience, status, opens, closes, target)
    values (coalesce(p->>'kind', 'bet'), p->>'cat', nullif(trim(p->>'q_en'), ''), nullif(trim(p->>'q_fr'), ''), nullif(trim(p->>'rule_en'), ''), nullif(trim(p->>'rule_fr'), ''),
      nullif(trim(p->>'note_en'), ''), nullif(trim(p->>'note_fr'), ''), p->>'about', m, coalesce(p->>'audience', 'some'),
      case when p->>'about' is null or p->>'about' = m then 'open' else 'waiting' end,
      greatest(game.today(), date '2026-12-31'), (p->>'closes')::date, (p->>'target')::int)
    returning * into x;
  else
    ans := game.others_in(old.id, m);
    -- people answered for the audience they were shown: it can only get smaller after that
    if ans and (coalesce(p->>'audience', old.audience) = 'all' and old.audience = 'some'
        or old.audience = 'some' and exists (select 1 from unnest(ppl) u where u not in (select t.player from game.ticks t where t.question = old.id))) then raise exception 'audience_locked'; end if;
    update game.questions g set cat = coalesce(p->>'cat', g.cat),
      q_en = nullif(trim(p->>'q_en'), ''), q_fr = nullif(trim(p->>'q_fr'), ''), rule_en = nullif(trim(p->>'rule_en'), ''), rule_fr = nullif(trim(p->>'rule_fr'), ''),
      note_en = nullif(trim(p->>'note_en'), ''), note_fr = nullif(trim(p->>'note_fr'), ''),
      audience = coalesce(p->>'audience', g.audience), closes = coalesce((p->>'closes')::date, g.closes), target = coalesce((p->>'target')::int, g.target),
      edited_at = case when ans then now() else g.edited_at end
    where g.id = old.id returning * into x;
  end if;
  if x.closes < game.today() or x.closes > date '2027-12-31' then raise exception 'bad_date'; end if;
  delete from game.ticks t where t.question = x.id;
  if x.audience = 'some' then
    insert into game.ticks select x.id, u from unnest(ppl) u where u not in (x.author, coalesce(x.about, x.author));
  end if;
  return x.id;
end $$;

-- ---- notes between friends
create function game.tick(q text, m text, people text[]) returns void language plpgsql set search_path = '' as $$
begin
  if exists (select 1 from unnest(people) u where not exists (select 1 from game.players g where g.id = u and g.kind = 'human' and g.joined_at is not null and game.near(m, g.id))) then raise exception 'bad'; end if;
  delete from game.ticks where question = q;
  insert into game.ticks select distinct q, u from unnest(people) u join game.questions x on x.id = q where u not in (x.author, x.about);
end $$;

create function public.send_note(p jsonb) returns text language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); a text := p->>'about'; aud text := coalesce(p->>'audience', 'two'); sealed date := (p->>'seal')::date; n text;
begin
  if a = m or not exists (select 1 from game.players where id = a and kind = 'human' and game.near(m, id)) then raise exception 'bad'; end if;
  if p->>'cat' = 'love' and exists (select 1 from game.players where young and id in (m, a)) then raise exception 'bad'; end if;
  if sealed is not null then if sealed <> date '2027-12-31' then raise exception 'bad_date'; end if; aud := 'two'; end if;   -- nobody can agree to show what they can't read
  if not exists (select 1 from game.players where id = m and host) and (select count(*) from game.questions where author = m and created_at > now() - interval '1 day') >= 60 then raise exception 'too_many'; end if;
  insert into game.questions (kind, cat, q_en, q_fr, about, author, audience, ok, asked_by, seal, opens, closes)
  values ('note', p->>'cat', nullif(trim(p->>'q_en'), ''), nullif(trim(p->>'q_fr'), ''), a, m, aud, aud = 'two', case when aud <> 'two' then m end, sealed, greatest(game.today(), date '2026-12-31'), date '2027-12-31') returning id into n;
  if aud = 'some' then perform game.tick(n, m, array(select jsonb_array_elements_text(coalesce(p->'people', '[]')))); end if;
  insert into game.answers (question, player, pct, why, hope) values (n, m, (p->>'pct')::int, nullif(trim(p->>'why'), ''), (p->>'hope')::int);
  return n;
end $$;

-- A note you may see, that is a note, and that you may write under.
create function game.note(q text, m text) returns game.questions language plpgsql stable set search_path = '' as $$
declare x game.questions;
begin
  select * into x from game.questions where id = q and kind = 'note';
  if x.id is null or not game.can_see(x, m) or game.is_sealed(x, m) then raise exception 'not_found'; end if;
  return x;
end $$;

create function public.note_number(q text, pct int, why text default null, hope int default null) returns void language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare m text := game.me(); x game.questions := game.note(q, m); last game.answers;
begin
  if x.status <> 'open' then raise exception 'closed'; end if;
  if note_number.pct is null or note_number.pct not between 0 and 100 then raise exception 'bad'; end if;
  select * into last from game.answers a where a.question = note_number.q and a.player = m order by a.id desc limit 1;
  if last.pct = note_number.pct and last.hope is not distinct from note_number.hope and nullif(trim(note_number.why), '') is null then return; end if;
  if (select count(*) from game.answers a where a.question = note_number.q and a.player = m and a.at > now() - interval '1 day') >= 20 then raise exception 'too_many'; end if;
  insert into game.answers (question, player, pct, why, hope) values (note_number.q, m, note_number.pct, nullif(trim(note_number.why), ''), note_number.hope);
end $$;

create function public.reply(q text, text text) returns void language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare m text := game.me(); x game.questions := game.note(q, m);
begin
  if not exists (select 1 from game.answers a where a.question = reply.q and a.player = m) then raise exception 'not_found'; end if;   -- your number first
  if nullif(trim(reply.text), '') is null then raise exception 'bad'; end if;
  if (select count(*) from game.messages g where g.player = m and g.at > now() - interval '1 day') >= 300 then raise exception 'too_many'; end if;
  insert into game.messages (question, player, text) values (reply.q, m, trim(reply.text));
end $$;

-- Showing a note to more people takes both: one asks, the other says yes. Showing it to fewer is free.
create function public.share_note(q text, audience text, people text[]) returns void language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare m text := game.me(); x game.questions := game.note(q, m); wider boolean;
begin
  if m not in (x.author, x.about) then raise exception 'not_yours'; end if;
  if share_note.audience not in ('two', 'some', 'all') or x.seal is not null and game.today() < x.seal then raise exception 'bad'; end if;
  wider := case share_note.audience when 'two' then false when 'all' then x.audience <> 'all'
    else x.audience = 'two' or (x.audience = 'some' and exists (select 1 from unnest(share_note.people) u where u not in (x.author, x.about) and u not in (select t.player from game.ticks t where t.question = x.id))) end;
  -- friends of friends answered for the audience they were shown
  if wider and exists (select 1 from game.answers a where a.question = x.id and a.player not in (x.author, x.about)) then raise exception 'audience_locked'; end if;
  update game.questions g set audience = share_note.audience, ok = case when share_note.audience = 'two' then true when wider then false else g.ok end,
    asked_by = case when share_note.audience = 'two' then null when wider then m else g.asked_by end where g.id = x.id;
  perform game.tick(x.id, m, case when share_note.audience = 'some' then share_note.people else '{}' end);
end $$;

create function public.share_ok(q text, ok boolean) returns void language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare m text := game.me(); x game.questions := game.note(q, m);
begin
  if x.ok or m not in (x.author, x.about) or m = x.asked_by then raise exception 'not_yours'; end if;
  if share_ok.ok then update game.questions g set ok = true where g.id = x.id;
  else update game.questions g set ok = true, audience = 'two', asked_by = null where g.id = x.id; delete from game.ticks t where t.question = x.id; end if;
end $$;

-- Who can see several of my questions at once ("share all of Erick's year with...").
create function public.share_all(ids text[], new_audience text, people text[]) returns int language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); x game.questions; n int := 0; u text;
begin
  if new_audience not in ('all', 'some') then raise exception 'bad'; end if;
  for x in select * from game.questions where id = any(ids) and status = 'open' loop
    if not game.mine(x, m) or x.about is distinct from m then raise exception 'not_yours'; end if;
    continue when x.kind = 'note' or game.others_in(x.id, m);
    update game.questions set audience = new_audience where id = x.id;
    delete from game.ticks where question = x.id;
    if new_audience = 'some' then
      insert into game.ticks select x.id, g.id from game.players g where g.id = any(people) and g.id not in (x.author, m) and g.joined_at is not null and game.near(m, g.id);
    end if;
    n := n + 1;
  end loop;
  return n;
end $$;

-- A question about you that somebody else wrote: nobody sees it until you say yes.
create function public.approve(q text, ok boolean) returns void language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); x game.questions;
begin
  select * into x from game.questions where id = q;
  if x.id is null or x.status <> 'waiting' or x.about is distinct from m then raise exception 'not_yours'; end if;
  if ok then update game.questions set status = 'open', opens = greatest(game.today(), date '2026-12-31') where id = q;
  else delete from game.questions where id = q; end if;
end $$;

create function public.settle(q text, result text, on_day date default null) returns void language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); x game.questions; d date := coalesce(on_day, game.today());
begin
  select * into x from game.questions where id = q;
  if x.id is null or not game.can_see(x, m) then raise exception 'not_found'; end if;
  if not game.mine(x, m) or game.is_sealed(x, m) then raise exception 'not_yours'; end if;
  if result = 'open' then
    if x.status not in ('yes', 'no', 'void') then raise exception 'bad'; end if;
    update game.questions set status = 'open', happened_on = null, settled_by = null where id = q; return;
  end if;
  if x.status <> 'open' or result not in ('yes', 'no', 'void') then raise exception 'bad'; end if;
  if d > game.today() or d < x.opens then raise exception 'bad_date'; end if;
  update game.questions set status = result, happened_on = case when result <> 'void' then d end, settled_by = m where id = q;
end $$;

create function public.delete_question(q text) returns void language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); x game.questions;
begin
  select * into x from game.questions where id = q;
  if x.id is null or not game.can_see(x, m) then raise exception 'not_found'; end if;
  if not game.mine(x, m) and not (x.kind = 'note' and m = x.author) then raise exception 'not_yours'; end if;
  delete from game.questions where id = q;
end $$;

create function public.week_mark(q text, week int, kept boolean) returns void language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare m text := game.me(); x game.questions;
begin
  select * into x from game.questions where id = q;
  if x.id is null or x.kind <> 'resolution' or x.about <> m then raise exception 'not_yours'; end if;
  if x.status <> 'open' then raise exception 'closed'; end if;
  if date '2027-01-04' + (week_mark.week - 1) * 7 > game.today() then raise exception 'too_soon'; end if;   -- week 1 starts on Monday 4 January 2027
  if week_mark.kept is null then delete from game.weeks w where w.question = q and w.week = week_mark.week; return; end if;
  insert into game.weeks values (q, week_mark.week, week_mark.kept) on conflict (question, week) do update set kept = excluded.kept;
end $$;

create function public.cheer(q text, kind text) returns void language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare m text := game.me(); x game.questions;
begin
  select * into x from game.questions where id = q;
  if x.id is null or not game.can_see(x, m) then raise exception 'not_found'; end if;
  if x.kind <> 'resolution' or x.about = m then raise exception 'bad'; end if;
  insert into game.cheers (question, player, kind, day) values (q, m, cheer.kind, game.today())
  on conflict (question, player, day) do update set kind = excluded.kind;
end $$;

create function public.save_me(p jsonb) returns void language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); t text := coalesce(p->>'id', m); g game.players;
begin
  select * into g from game.players where id = t;
  -- yourself, or somebody you invited who has not joined yet
  if g.id is null or not (t = m or (g.invited_by = m and g.joined_at is null)) then raise exception 'not_yours'; end if;
  if p->>'rel_to' = t or not exists (select 1 from game.players where id = coalesce(p->>'rel_to', m) and game.near(m, id)) then raise exception 'bad'; end if;
  update game.players set name = coalesce(nullif(trim(p->>'name'), ''), name), lang = coalesce(p->>'lang', lang), hue = coalesce((p->>'hue')::int, hue),
    rel = case when p ? 'rel' then p->>'rel' else rel end, rel_text = case when p ? 'rel_text' then nullif(trim(p->>'rel_text'), '') else rel_text end,
    rel_to = case when p ? 'rel_to' then p->>'rel_to' else rel_to end, hello = case when p ? 'hello' then nullif(trim(p->>'hello'), '') else hello end where id = t;
end $$;

create function public.invite(p jsonb) returns text language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); n text; c text;
begin
  if (select count(*) from game.players where invited_by = m and joined_at is null) >= 30 then raise exception 'too_many'; end if;
  if p->>'rel_to' is not null and not exists (select 1 from game.players where id = p->>'rel_to' and game.near(m, id)) then raise exception 'bad'; end if;
  insert into game.players (name, rel, rel_text, rel_to, lang, hello, invited_by, hue)
  values (trim(p->>'name'), p->>'rel', nullif(trim(p->>'rel_text'), ''), coalesce(p->>'rel_to', m), coalesce(p->>'lang', 'en'), nullif(trim(p->>'hello'), ''), m, floor(random() * 12)::int) returning id into n;
  insert into game.invites (player, made_by) values (n, m) returning code into c;
  return c;
end $$;

create function public.uninvite(player text) returns void language plpgsql security definer set search_path = '' as $$
declare m text := game.me();
begin
  delete from game.players g where g.id = uninvite.player and g.joined_at is null and g.kind = 'human'
    and (g.invited_by = m or exists (select 1 from game.players h where h.id = m and h.host));
  if not found then raise exception 'not_yours'; end if;
end $$;

-- A forgotten password: the host makes a fresh link for that person.
create function public.new_link(player text) returns text language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); c text;
begin
  -- the host for anybody; everyone for themselves, to keep as a spare key
  if not (new_link.player = m or exists (select 1 from game.players where id = m and host)) or not exists (select 1 from game.players g where g.id = new_link.player and g.kind = 'human') then raise exception 'not_yours'; end if;
  delete from game.invites i where i.player = new_link.player and i.used_at is null;
  insert into game.invites (player, made_by) values (new_link.player, m) returning code into c;
  return c;
end $$;

-- Your own link: anybody who has it can join as your friend. Asking for a new one kills the old one.
create function public.my_link(fresh boolean default false) returns text language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); c text;
begin
  update game.players set link = 'l' || substr(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 1, 20) where id = m and (link is null or fresh);
  select link into c from game.players where id = m; return c;
end $$;

create function public.leave_game() returns void language plpgsql security definer set search_path = '' as $$
declare m text := game.me(); u uuid := auth.uid();
begin
  if exists (select 1 from game.players where id = m and host) then raise exception 'host'; end if;
  -- questions for everyone that they wrote (not about them) stay, under the host's name
  update game.questions set author = (select id from game.players where host order by created_at limit 1)
    where author = m and about is null and audience = 'all';
  delete from game.players where id = m;
  delete from auth.users where id = u;
end $$;

-- What a link shows before there is an account: who invited you and, if a friend wrote you a note, the note
-- without its number. Otherwise three questions to try.
create function public.invite_info(c text) returns jsonb language sql stable security definer set search_path = '' as $$
  with who as (
    select p.id, p.name, p.lang, p.user_id is not null again, p.handle, b.name by_name, p.young, false open, p.hello, p.hue, p.rel, p.rel_text, r.name rel_name, r.id is null or r.id = b.id rel_by, b.hue by_hue, b.id by_id from game.invites i join game.players p on p.id = i.player left join game.players b on b.id = coalesce(p.invited_by, nullif(i.made_by, p.id)) left join game.players r on r.id = p.rel_to where i.code = c and i.used_at is null
    union all select null, '?', b.lang, false, null, b.name, false, true, null, null, null, null, null, true, b.hue, b.id from game.players b where b.link = c
  ), n as (
    select q.id, q.cat, q.q_en, q.q_fr, a.name by_name, a.id by_id from game.questions q join who on who.id = q.about and not who.again join game.players a on a.id = q.author
    where q.kind = 'note' and q.seal is null and q.status = 'open' order by q.created_at desc limit 1
  )
  select jsonb_build_object('name', w.name, 'lang', w.lang, 'again', w.again, 'handle', w.handle, 'by', w.by_name, 'open', w.open, 'young', w.young, 'hello', w.hello, 'hue', w.hue, 'rel', w.rel, 'rel_text', w.rel_text, 'rel_name', case when not w.rel_by then w.rel_name end, 'by_hue', w.by_hue, 'by_id', w.by_id,
    'note', (select jsonb_build_object('id', n.id, 'cat', n.cat, 'q_en', n.q_en, 'q_fr', n.q_fr, 'by', n.by_name, 'by_id', n.by_id) from n),
    'questions', (select jsonb_agg(jsonb_build_object('id', q.id, 'cat', q.cat, 'q_en', q.q_en, 'q_fr', q.q_fr, 'rule_en', q.rule_en, 'rule_fr', q.rule_fr, 'note_en', q.note_en, 'note_fr', q.note_fr))
      from game.questions q where q.id in ('F2', 'Q30', 'P18') and q.audience = 'all' and q.status = 'open' and q.closes >= game.today()))
  from who w $$;

-- The friend's number and reason, in exchange for yours.
create function public.invite_reveal(c text, mine int) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('pct', a.pct, 'why', a.why, 'hope', a.hope) from game.invites i join game.players p on p.id = i.player and p.user_id is null
  join game.questions q on q.about = p.id and q.kind = 'note' and q.seal is null and q.status = 'open' join game.answers a on a.question = q.id and a.player = q.author
  where i.code = c and i.used_at is null and mine between 0 and 100 order by q.created_at desc, a.id desc limit 1 $$;

-- Called only by the server function "join", which makes the sign-in account.
create function public.claim_check(c text, h text) returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('player', p.id, 'user_id', p.user_id, 'handle', p.handle, 'taken', exists (select 1 from game.players o where o.handle = h and o.id <> p.id))
  from game.invites i join game.players p on p.id = i.player where i.code = c and i.used_at is null
  union all select jsonb_build_object('player', null, 'user_id', null, 'handle', null, 'taken', exists (select 1 from game.players o where o.handle = h))
  from game.players b where b.link = c and (select count(*) from game.players k where k.invited_by = b.id and k.joined_at > now() - interval '1 day') < 40 $$;

create function public.claim(c text, u uuid, h text, n text, l text, r text default null, y boolean default false, k int default null) returns text language plpgsql security definer set search_path = '' as $$
declare p text; b text;
begin
  update game.invites set used_at = now() where code = c and used_at is null returning player into p;
  if p is not null then
    update game.players set user_id = u, handle = coalesce(handle, h), name = coalesce(nullif(trim(n), ''), name), lang = coalesce(l, lang), young = young or y, hue = coalesce(k, hue), joined_at = coalesce(joined_at, now()) where id = p;
    return p;
  end if;
  select id into b from game.players where link = c;
  if b is null then raise exception 'not_found'; end if;
  insert into game.players (user_id, handle, name, lang, rel, rel_to, invited_by, young, hue, joined_at)
  values (u, h, trim(n), coalesce(l, 'en'), r, b, b, y, coalesce(k, floor(random() * 12)::int), now()) returning id into p;
  return p;
end $$;

create function public.ping() returns text language sql set search_path = '' as $$ select 'blub' $$;

-- ------------------------------------------------------------------ the locks
alter table game.players enable row level security;
alter table game.invites enable row level security;
alter table game.questions enable row level security;
alter table game.ticks enable row level security;
alter table game.answers enable row level security;
alter table game.weeks enable row level security;
alter table game.messages enable row level security;
alter table game.cheers enable row level security;
revoke all on all tables in schema game from public, anon, authenticated;
revoke all on all functions in schema game from public, anon, authenticated;
revoke execute on function public.app_state(), public.lock_in(text, int, text), public.save_question(jsonb), public.share_all(text[], text, text[]),
  public.approve(text, boolean), public.settle(text, text, date), public.delete_question(text), public.week_mark(text, int, boolean), public.cheer(text, text),
  public.save_me(jsonb), public.invite(jsonb), public.uninvite(text), public.new_link(text), public.leave_game(), public.send_note(jsonb), public.note_number(text, int, text, int), public.reply(text, text), public.share_note(text, text, text[]), public.share_ok(text, boolean), public.my_link(boolean), public.invite_reveal(text, int), public.invite_info(text),
  public.claim_check(text, text), public.claim(text, uuid, text, text, text, text, boolean, int), public.ping() from public, anon, authenticated;
grant execute on function public.app_state(), public.lock_in(text, int, text), public.save_question(jsonb), public.share_all(text[], text, text[]),
  public.approve(text, boolean), public.settle(text, text, date), public.delete_question(text), public.week_mark(text, int, boolean), public.cheer(text, text),
  public.save_me(jsonb), public.invite(jsonb), public.uninvite(text), public.new_link(text), public.leave_game(), public.send_note(jsonb), public.note_number(text, int, text, int), public.reply(text, text), public.share_note(text, text, text[]), public.share_ok(text, boolean), public.my_link(boolean) to authenticated;
grant execute on function public.invite_info(text), public.invite_reveal(text, int), public.ping() to anon, authenticated;
grant execute on function public.claim_check(text, text), public.claim(text, uuid, text, text, text, text, boolean, int) to service_role;
