-- Cálculo Rápido · imagem de perfil (avatar montado ou foto)
-- Cole no Supabase: SQL Editor → New query → Run. Pode rodar de novo.
--
-- Segurança:
--   * O avatar fica em players.avatar (público, para aparecer no ranking) e só muda pela função set_avatar, que valida tudo.
--   * Fotos ficam no espaço público "avatars". Só contas com e-mail enviam, e cada uma só grava o próprio arquivo
--     (<id>.webp ou <id>.jpg), com no máximo 256 KB. O administrador pode apagar qualquer foto.

alter table public.players add column if not exists avatar jsonb;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 262144, array['image/webp', 'image/jpeg'])
on conflict (id) do update set public = true, file_size_limit = 262144, allowed_mime_types = array['image/webp', 'image/jpeg'];

drop policy if exists "avatar ver o proprio" on storage.objects;
create policy "avatar ver o proprio" on storage.objects for select to authenticated
  using (bucket_id = 'avatars' and name in (auth.uid()::text || '.webp', auth.uid()::text || '.jpg'));
drop policy if exists "avatar enviar o proprio" on storage.objects;
create policy "avatar enviar o proprio" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and name in (auth.uid()::text || '.webp', auth.uid()::text || '.jpg')
              and not coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false));
drop policy if exists "avatar trocar o proprio" on storage.objects;
create policy "avatar trocar o proprio" on storage.objects for update to authenticated
  using (bucket_id = 'avatars' and name in (auth.uid()::text || '.webp', auth.uid()::text || '.jpg'))
  with check (bucket_id = 'avatars' and name in (auth.uid()::text || '.webp', auth.uid()::text || '.jpg')
              and not coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false));
drop policy if exists "avatar apagar o proprio ou admin" on storage.objects;
create policy "avatar apagar o proprio ou admin" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and (name in (auth.uid()::text || '.webp', auth.uid()::text || '.jpg') or public.is_admin()));

-- Salva o avatar do próprio jogador, aceitando só formatos conhecidos
create or replace function public.set_avatar(p jsonb) returns public.players
language plpgsql security definer set search_path = public as $$
declare r public.players; fr text := coalesce(p ->> 'fr', 'none'); a jsonb;
begin
  if auth.uid() is null then raise exception 'sem sessão'; end if;
  if fr not in ('none', 'gold', 'ring', 'neon') then raise exception 'moldura inválida'; end if;
  if p is null or p = 'null'::jsonb then
    a := null;
  elsif p ->> 'k' = 'photo' then
    if coalesce((auth.jwt() ->> 'is_anonymous')::boolean, false) then raise exception 'foto só para contas com e-mail'; end if;
    if coalesce(p ->> 'url', '') !~ ('^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/avatars/' || auth.uid()::text || '\.(webp|jpg)(\?v=[0-9]+)?$') then
      raise exception 'foto inválida';
    end if;
    a := jsonb_build_object('k', 'photo', 'url', p ->> 'url', 'fr', fr);
  elsif p ->> 'k' = 'b' then
    if char_length(coalesce(p ->> 'g', '')) not between 1 and 8
       or coalesce(p ->> 'c1', '') !~ '^#[0-9a-fA-F]{6}$' or coalesce(p ->> 'c2', '') !~ '^#[0-9a-fA-F]{6}$' then
      raise exception 'avatar inválido';
    end if;
    a := jsonb_build_object('k', 'b', 'g', p ->> 'g', 'c1', p ->> 'c1', 'c2', p ->> 'c2', 'fr', fr);
  else
    raise exception 'avatar inválido';
  end if;
  update public.players set avatar = a where id = auth.uid() returning * into r;
  if not found then raise exception 'escolha um nome no ranking primeiro'; end if;
  return r;
end $$;

-- Administrador remove a imagem de alguém (ex.: foto imprópria)
create or replace function public.admin_clear_avatar(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  update public.players set avatar = null where id = p_id;
end $$;

-- A lista do painel passa a trazer a imagem
drop function if exists public.admin_users(text, text, int, int);
create or replace function public.admin_users(p_search text default '', p_filter text default 'all', p_limit int default 50, p_offset int default 0)
returns table(id uuid, email text, anonimo boolean, nome text, xp int, vitorias int, derrotas int, empates int,
              criado timestamptz, ultimo_login timestamptz, ultima_partida timestamptz, admin boolean, avatar jsonb)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  perform public._require_admin();
  return query
    select u.id, u.email::text, coalesce(u.is_anonymous, false), p.name, coalesce(p.xp, 0), coalesce(p.wins, 0), coalesce(p.losses, 0), coalesce(p.draws, 0),
           u.created_at, u.last_sign_in_at, p.last_match, exists (select 1 from public.admins a where a.user_id = u.id), p.avatar
    from auth.users u
    left join public.players p on p.id = u.id
    where (p_filter = 'all'
           or (p_filter = 'email'   and not coalesce(u.is_anonymous, false))
           or (p_filter = 'anon'    and coalesce(u.is_anonymous, false))
           or (p_filter = 'ranking' and p.id is not null)
           or (p_filter = 'foto'    and p.avatar ->> 'k' = 'photo'))
      and (coalesce(p_search, '') = '' or u.email ilike '%' || p_search || '%' or p.name ilike '%' || p_search || '%')
    order by coalesce(p.xp, 0) desc, u.created_at desc
    limit least(greatest(p_limit, 1), 200) offset greatest(p_offset, 0);
end $$;

revoke all on function public.set_avatar(jsonb) from public, anon;
revoke all on function public.admin_clear_avatar(uuid) from public, anon;
revoke all on function public.admin_users(text, text, int, int) from public, anon;
grant execute on function public.set_avatar(jsonb) to authenticated;
grant execute on function public.admin_clear_avatar(uuid) to authenticated;
grant execute on function public.admin_users(text, text, int, int) to authenticated;
