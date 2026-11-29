-- Cálculo Rápido · recordes do site por módulo
-- Cole no Supabase: SQL Editor → New query → Run. Pode rodar de novo.
--
-- Tipos: fast = conta certa mais rápida do módulo (segundos), round = rodada perfeita com a menor média (segundos),
--        streak = maior sequência de acertos (vale para o site todo, part = 'all').
-- Segurança: só a função submit_record grava; exige jogador no ranking, recusa tempos impossíveis e guarda só o melhor.
-- O administrador pode apagar um recorde suspeito com admin_clear_record.

create table if not exists public.records (
  part       text not null,
  kind       text not null,
  player_id  uuid references auth.users(id) on delete set null,
  name       text not null,
  value      numeric not null,
  detail     text,
  created_at timestamptz not null default now(),
  primary key (part, kind)
);
alter table public.records enable row level security;
drop policy if exists "recordes publicos" on public.records;
create policy "recordes publicos" on public.records for select using (true);
grant select on public.records to anon, authenticated;
revoke insert, update, delete, truncate on public.records from anon, authenticated;

create or replace function public.submit_record(p_part text, p_kind text, p_value numeric, p_detail text) returns json
language plpgsql security definer set search_path = public as $$
declare pl public.players; cur public.records; achou boolean; melhor boolean;
begin
  if auth.uid() is null then raise exception 'sem sessão'; end if;
  select * into pl from public.players where id = auth.uid();
  if not found then return json_build_object('global', false); end if;
  if p_kind not in ('fast', 'round', 'streak') or p_part not in ('add', 'sub', 'mul', 'div', 'fra', 'dec', 'cut', 'all') then
    raise exception 'recorde inválido';
  end if;
  if (p_kind = 'fast'   and (p_value < 0.35 or p_value > 120))
  or (p_kind = 'round'  and (p_value < 0.6  or p_value > 120))
  or (p_kind = 'streak' and (p_value < 3    or p_value > 500 or p_value <> trunc(p_value))) then
    raise exception 'valor fora do possível';
  end if;
  if p_kind = 'streak' then p_part := 'all'; end if;
  select * into cur from public.records where part = p_part and kind = p_kind for update;
  achou := found;
  melhor := not achou or (p_kind = 'streak' and p_value > cur.value) or (p_kind <> 'streak' and p_value < cur.value);
  if melhor then
    insert into public.records (part, kind, player_id, name, value, detail, created_at)
    values (p_part, p_kind, auth.uid(), pl.name, round(p_value, 2), left(coalesce(p_detail, ''), 80), now())
    on conflict (part, kind) do update
      set player_id = excluded.player_id, name = excluded.name, value = excluded.value, detail = excluded.detail, created_at = now();
  end if;
  return json_build_object('global', melhor);
end $$;

create or replace function public.admin_clear_record(p_part text, p_kind text) returns void
language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  delete from public.records where part = p_part and kind = p_kind;
end $$;

revoke all on function public.submit_record(text, text, numeric, text) from public, anon;
revoke all on function public.admin_clear_record(text, text) from public, anon;
grant execute on function public.submit_record(text, text, numeric, text) to authenticated;
grant execute on function public.admin_clear_record(text, text) to authenticated;
