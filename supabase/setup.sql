-- Cálculo Rápido · ranking do duelo
-- Cole tudo no Supabase: SQL Editor → New query → Run. Pode rodar de novo sem problema.
--
-- Segurança:
--   * Ninguém escreve direto na tabela. O ranking é público para leitura; só as funções abaixo gravam.
--   * O XP é calculado AQUI, no servidor, a partir do resultado da partida. O navegador não diz quanto XP ganhou.
--   * Limites contra abuso: placar coerente, no máximo 80 XP por partida, 1 partida a cada 30 s,
--     3.000 XP por dia, e robôs só rendem o XP do nível que o jogador já liberou no servidor.
--   * Como o site é estático, alguém com conhecimento técnico ainda pode registrar partidas falsas dentro desses
--     limites. Os limites impedem que isso dispare o ranking.

create table if not exists public.players (
  id           uuid primary key references auth.users(id) on delete cascade,
  name         text not null check (char_length(name) between 3 and 16 and name ~ '^[A-Za-zÀ-ÿ0-9 _.-]+$'),
  xp           integer not null default 0 check (xp >= 0),
  xp_week      integer not null default 0,
  week_start   date    not null default (date_trunc('week', now()))::date,
  xp_today     integer not null default 0,
  day          date    not null default current_date,
  wins         integer not null default 0,
  losses       integer not null default 0,
  draws        integer not null default 0,
  online_wins  integer not null default 0,
  best_bot     smallint not null default 0,   -- maior robô liberado (0 = Aprendiz ... 7 = Lenda)
  best_streak  smallint not null default 0,
  last_match   timestamptz,
  created_at   timestamptz not null default now()
);
create unique index if not exists players_name_unique on public.players (lower(name));
create index if not exists players_xp on public.players (xp desc);
create index if not exists players_week on public.players (week_start, xp_week desc);

alter table public.players enable row level security;
-- Projetos novos do Supabase não liberam tabelas novas automaticamente: libera só a LEITURA (escrever continua só pelas funções).
grant usage on schema public to anon, authenticated;
grant select on public.players to anon, authenticated;
revoke insert, update, delete, truncate on public.players from anon, authenticated;
drop policy if exists "ranking publico" on public.players;
create policy "ranking publico" on public.players for select using (true);
-- Sem políticas de insert/update/delete: escrever só pelas funções.

-- Escolher ou trocar o nome no ranking
create or replace function public.set_name(p_name text)
returns public.players language plpgsql security definer set search_path = public as $$
declare r public.players; n text := btrim(p_name);
begin
  if auth.uid() is null then raise exception 'sem sessão'; end if;
  if n is null or char_length(n) < 3 or char_length(n) > 16 or n !~ '^[A-Za-zÀ-ÿ0-9 _.-]+$' then
    raise exception 'nome inválido';
  end if;
  insert into players (id, name) values (auth.uid(), n)
  on conflict (id) do update set name = excluded.name
  returning * into r;
  return r;
exception when unique_violation then
  raise exception 'nome em uso';
end $$;

-- Registrar uma partida e calcular o XP
create or replace function public.record_match(p_mode text, p_bot int, p_result text, p_me int, p_op int, p_streak int)
returns public.players language plpgsql security definer set search_path = public as $$
declare
  r public.players; gain int; base int; b int;
  wk date := (date_trunc('week', now()))::date;
begin
  select * into r from players where id = auth.uid() for update;
  if not found then raise exception 'escolha um nome primeiro'; end if;
  if p_mode not in ('ai','online') or p_result not in ('win','loss','draw') then raise exception 'dados inválidos'; end if;
  if p_me < 0 or p_op < 0 or p_me + p_op > 10 then raise exception 'placar inválido'; end if;
  if (p_result = 'win' and p_me <= p_op) or (p_result = 'loss' and p_me >= p_op) or (p_result = 'draw' and p_me <> p_op) then
    raise exception 'placar inválido';
  end if;
  if r.last_match is not null and now() - r.last_match < interval '30 seconds' then raise exception 'partida rápida demais'; end if;

  if p_mode = 'ai' then
    if p_bot < 0 or p_bot > 7 then raise exception 'robô inválido'; end if;
    b := least(p_bot, r.best_bot);                       -- robô acima do liberado rende como o liberado
    base := case p_result when 'win' then 20 when 'draw' then 8 else 4 end;
    gain := round(base * (1 + 0.25 * b)) + p_me;
  else
    base := case p_result when 'win' then 40 when 'draw' then 15 else 8 end;
    gain := base + 2 * p_me;
  end if;
  if coalesce(p_streak,0) >= 10 then gain := gain + 10; elsif coalesce(p_streak,0) >= 5 then gain := gain + 5; end if;
  gain := least(gain, 80);

  if r.day <> current_date then r.xp_today := 0; end if;
  if r.week_start <> wk then r.xp_week := 0; end if;
  gain := greatest(0, least(gain, 3000 - r.xp_today));

  update players set
    xp          = xp + gain,
    xp_week     = r.xp_week + gain,
    week_start  = wk,
    xp_today    = r.xp_today + gain,
    day         = current_date,
    wins        = wins   + (p_result = 'win')::int,
    losses      = losses + (p_result = 'loss')::int,
    draws       = draws  + (p_result = 'draw')::int,
    online_wins = online_wins + (p_mode = 'online' and p_result = 'win')::int,
    best_bot    = case when p_mode = 'ai' and p_result = 'win' and p_bot >= best_bot and best_bot < 7 then best_bot + 1 else best_bot end,
    best_streak = greatest(best_streak, least(coalesce(p_streak,0), 10)),
    last_match  = now()
  where id = r.id
  returning * into r;
  return r;
end $$;

revoke all on function public.set_name(text) from public, anon;
revoke all on function public.record_match(text,int,text,int,int,int) from public, anon;
grant execute on function public.set_name(text) to authenticated;
grant execute on function public.record_match(text,int,text,int,int,int) to authenticated;
