-- Cálculo Rápido · contas por e-mail, progresso na nuvem e painel de administração
-- Cole tudo no Supabase: SQL Editor → New query → Run. Pode rodar de novo sem problema.
--
-- Segurança:
--   * Progresso: cada pessoa só lê e grava o próprio (regras RLS por usuário).
--   * Administradores ficam numa tabela que ninguém lê nem altera pelo site; só o SQL Editor mexe nela.
--   * Toda função admin_* confere no servidor se quem chamou é administrador. Sem isso, responde "acesso negado".
--   * Um administrador não consegue apagar a própria conta nem a de outro administrador pelo painel.

-- 1) Progresso salvo na nuvem (estrelas, recordes, curiosidades…)
create table if not exists public.progress (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  data       jsonb not null default '{}'::jsonb check (pg_column_size(data) < 100000),
  updated_at timestamptz not null default now()
);
alter table public.progress enable row level security;
drop policy if exists "progresso proprio ler" on public.progress;
create policy "progresso proprio ler" on public.progress for select using (auth.uid() = user_id);
drop policy if exists "progresso proprio criar" on public.progress;
create policy "progresso proprio criar" on public.progress for insert with check (auth.uid() = user_id);
drop policy if exists "progresso proprio atualizar" on public.progress;
create policy "progresso proprio atualizar" on public.progress for update using (auth.uid() = user_id) with check (auth.uid() = user_id);
revoke all on public.progress from anon;
grant select, insert, update on public.progress to authenticated;

-- 2) Administradores
create table if not exists public.admins (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.admins enable row level security;  -- sem políticas: nenhum acesso direto pelo site
revoke all on public.admins from anon, authenticated;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.admins where user_id = auth.uid())
$$;

create or replace function public._require_admin() returns void
language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.is_admin() then raise exception 'acesso negado'; end if;
end $$;

-- Números gerais do sistema
create or replace function public.admin_stats() returns json
language plpgsql stable security definer set search_path = public, auth as $$
declare r json;
begin
  perform public._require_admin();
  select json_build_object(
    'contas',            (select count(*) from auth.users),
    'com_email',         (select count(*) from auth.users where not coalesce(is_anonymous, false)),
    'anonimas',          (select count(*) from auth.users where coalesce(is_anonymous, false)),
    'anonimas_sem_nome', (select count(*) from auth.users u where coalesce(u.is_anonymous, false) and not exists (select 1 from public.players p where p.id = u.id)),
    'no_ranking',        (select count(*) from public.players),
    'ativos_semana',     (select count(*) from public.players where week_start = (date_trunc('week', now()))::date and xp_week > 0),
    'partidas',          (select coalesce(sum(wins + losses + draws), 0) from public.players),
    'xp_total',          (select coalesce(sum(xp), 0) from public.players),
    'novas_7d',          (select count(*) from auth.users where created_at > now() - interval '7 days'),
    'admins',            (select count(*) from public.admins),
    'por_dia', (select coalesce(json_agg(json_build_object('dia', d::date, 'n', (select count(*) from auth.users where created_at::date = d::date)) order by d), '[]'::json)
                from generate_series((now() - interval '13 days')::date, now()::date, interval '1 day') d)
  ) into r;
  return r;
end $$;

-- Lista de contas, com busca e filtro (all, email, anon, ranking)
create or replace function public.admin_users(p_search text default '', p_filter text default 'all', p_limit int default 50, p_offset int default 0)
returns table(id uuid, email text, anonimo boolean, nome text, xp int, vitorias int, derrotas int, empates int,
              criado timestamptz, ultimo_login timestamptz, ultima_partida timestamptz, admin boolean)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  perform public._require_admin();
  return query
    select u.id, u.email::text, coalesce(u.is_anonymous, false), p.name, coalesce(p.xp, 0), coalesce(p.wins, 0), coalesce(p.losses, 0), coalesce(p.draws, 0),
           u.created_at, u.last_sign_in_at, p.last_match, exists (select 1 from public.admins a where a.user_id = u.id)
    from auth.users u
    left join public.players p on p.id = u.id
    where (p_filter = 'all'
           or (p_filter = 'email'   and not coalesce(u.is_anonymous, false))
           or (p_filter = 'anon'    and coalesce(u.is_anonymous, false))
           or (p_filter = 'ranking' and p.id is not null))
      and (coalesce(p_search, '') = '' or u.email ilike '%' || p_search || '%' or p.name ilike '%' || p_search || '%')
    order by coalesce(p.xp, 0) desc, u.created_at desc
    limit least(greatest(p_limit, 1), 200) offset greatest(p_offset, 0);
end $$;

create or replace function public.admin_set_name(p_id uuid, p_name text) returns void
language plpgsql security definer set search_path = public as $$
declare n text := btrim(p_name);
begin
  perform public._require_admin();
  if n is null or char_length(n) < 3 or char_length(n) > 16 or n !~ '^[A-Za-zÀ-ÿ0-9 _.-]+$' then raise exception 'nome inválido'; end if;
  update public.players set name = n where id = p_id;
  if not found then raise exception 'esse usuário não está no ranking'; end if;
exception when unique_violation then raise exception 'nome em uso';
end $$;

create or replace function public.admin_set_xp(p_id uuid, p_xp int) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  update public.players set xp = greatest(0, p_xp), xp_week = least(xp_week, greatest(0, p_xp)) where id = p_id;
  if not found then raise exception 'esse usuário não está no ranking'; end if;
end $$;

create or replace function public.admin_remove_player(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  delete from public.players where id = p_id;
end $$;

create or replace function public.admin_delete_user(p_id uuid) returns void
language plpgsql security definer set search_path = public, auth as $$
begin
  perform public._require_admin();
  if p_id = auth.uid() then raise exception 'você não pode apagar a própria conta pelo painel'; end if;
  if exists (select 1 from public.admins where user_id = p_id) then raise exception 'não é possível apagar outro administrador'; end if;
  delete from auth.users where id = p_id;
end $$;

-- Sem envio de e-mail configurado, quem esquecer a senha pede ao administrador uma senha nova
create or replace function public.admin_set_password(p_id uuid, p_pass text) returns void
language plpgsql security definer set search_path = public, auth, extensions as $$
begin
  perform public._require_admin();
  if p_pass is null or char_length(p_pass) < 6 then raise exception 'a senha precisa ter pelo menos 6 caracteres'; end if;
  update auth.users set encrypted_password = extensions.crypt(p_pass, extensions.gen_salt('bf')), updated_at = now()
  where id = p_id and not coalesce(is_anonymous, false);
  if not found then raise exception 'só contas com e-mail têm senha'; end if;
end $$;

-- Apaga contas anônimas antigas que nunca escolheram um nome (visitantes de passagem)
create or replace function public.admin_cleanup_anon(p_days int default 7) returns int
language plpgsql security definer set search_path = public, auth as $$
declare n int;
begin
  perform public._require_admin();
  delete from auth.users u
  where coalesce(u.is_anonymous, false)
    and u.created_at < now() - make_interval(days => greatest(p_days, 1))
    and not exists (select 1 from public.players p where p.id = u.id)
    and not exists (select 1 from public.admins a where a.user_id = u.id);
  get diagnostics n = row_count;
  return n;
end $$;

revoke all on function public.is_admin() from public, anon;
revoke all on function public._require_admin() from public, anon, authenticated;
revoke all on function public.admin_stats() from public, anon;
revoke all on function public.admin_users(text, text, int, int) from public, anon;
revoke all on function public.admin_set_name(uuid, text) from public, anon;
revoke all on function public.admin_set_xp(uuid, int) from public, anon;
revoke all on function public.admin_remove_player(uuid) from public, anon;
revoke all on function public.admin_delete_user(uuid) from public, anon;
revoke all on function public.admin_set_password(uuid, text) from public, anon;
revoke all on function public.admin_cleanup_anon(int) from public, anon;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.admin_stats() to authenticated;
grant execute on function public.admin_users(text, text, int, int) to authenticated;
grant execute on function public.admin_set_name(uuid, text) to authenticated;
grant execute on function public.admin_set_xp(uuid, int) to authenticated;
grant execute on function public.admin_remove_player(uuid) to authenticated;
grant execute on function public.admin_delete_user(uuid) to authenticated;
grant execute on function public.admin_set_password(uuid, text) to authenticated;
grant execute on function public.admin_cleanup_anon(int) to authenticated;

-- 3) Tornar-se administrador (rode depois de criar sua conta com e-mail no site; troque pelo seu e-mail):
-- insert into public.admins (user_id) select id from auth.users where email = 'seu-email@exemplo.com' on conflict do nothing;
