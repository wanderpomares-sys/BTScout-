-- BT Scout: SOMENTE objetos novos com prefixo bt_. Nenhuma tabela que já existe no projeto é alterada.
-- Como aplicar: Supabase > SQL Editor > colar tudo > Run (projeto Smart Finance Family).

create table public.bt_perfis(
  id uuid primary key references auth.users(id) on delete cascade,
  nome text not null default '',
  criado timestamptz not null default now()
);
create table public.bt_duplas(
  id uuid primary key default gen_random_uuid(),
  codigo text not null unique default upper(substr(replace(gen_random_uuid()::text,'-',''),1,6)),
  nome text not null default '',
  jogador1 text not null,
  jogador2 text not null,
  criado_por uuid not null default auth.uid() references auth.users(id) on delete cascade,
  criado timestamptz not null default now()
);
create table public.bt_membros(
  dupla_id uuid not null references public.bt_duplas(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  papel text not null check (papel in ('jogador','tecnico')),
  criado timestamptz not null default now(),
  primary key (dupla_id, user_id)
);
create index bt_membros_user_idx on public.bt_membros(user_id);
create table public.bt_solicitacoes(
  dupla_id uuid not null references public.bt_duplas(id) on delete cascade,
  tecnico_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pendente' check (status in ('pendente','autorizado','recusado','revogado')),
  criado timestamptz not null default now(),
  decidido_por uuid,
  decidido_em timestamptz,
  primary key (dupla_id, tecnico_id)
);
create index bt_solic_tecnico_idx on public.bt_solicitacoes(tecnico_id);
create table public.bt_sessoes(
  id text primary key,
  dupla_id uuid not null references public.bt_duplas(id) on delete cascade,
  dados jsonb not null,
  atualizado timestamptz not null default now(),
  atualizado_por uuid default auth.uid()
);
create index bt_sessoes_dupla_idx on public.bt_sessoes(dupla_id);
create table public.bt_torneios(
  id text primary key,
  nome text not null,
  data date,
  local text not null default '',
  dados jsonb not null,
  criado_por uuid not null default auth.uid() references auth.users(id) on delete cascade,
  atualizado timestamptz not null default now()
);
create index bt_torneios_criador_idx on public.bt_torneios(criado_por);
create table public.bt_anuncios(
  id uuid primary key default gen_random_uuid(),
  titulo text not null,
  texto text not null default '',
  cidade text not null default '',
  autor text not null default '',
  criado_por uuid not null default auth.uid() references auth.users(id) on delete cascade,
  criado timestamptz not null default now()
);
create index bt_anuncios_criador_idx on public.bt_anuncios(criado_por);
create table public.bt_privado(
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  chave text not null,
  dados jsonb not null,
  atualizado timestamptz not null default now(),
  primary key (user_id, chave)
);

create or replace function public.bt_e_membro(d uuid, papeis text[] default array['jogador','tecnico'])
returns boolean language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.bt_membros m
    where m.dupla_id = d and m.user_id = (select auth.uid()) and m.papel = any(papeis))
$$;
create or replace function public.bt_pode_ver_perfil(p uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select p = (select auth.uid())
   or exists(select 1 from public.bt_membros a join public.bt_membros b on a.dupla_id = b.dupla_id
             where a.user_id = (select auth.uid()) and b.user_id = p)
   or exists(select 1 from public.bt_solicitacoes s
             where s.tecnico_id = p and public.bt_e_membro(s.dupla_id, array['jogador']))
$$;
create or replace function public.bt_touch() returns trigger language plpgsql set search_path = '' as $$
begin new.atualizado = now(); return new; end $$;
create trigger bt_sessoes_touch before update on public.bt_sessoes for each row execute function public.bt_touch();
create trigger bt_torneios_touch before update on public.bt_torneios for each row execute function public.bt_touch();
create trigger bt_privado_touch before update on public.bt_privado for each row execute function public.bt_touch();

create or replace function public.bt_criar_dupla(p_nome text, p_j1 text, p_j2 text)
returns public.bt_duplas language plpgsql security definer set search_path = '' as $$
declare d public.bt_duplas; u uuid := (select auth.uid());
begin
  if u is null then raise exception 'login necessario'; end if;
  insert into public.bt_duplas(nome, jogador1, jogador2, criado_por) values (coalesce(p_nome,''), p_j1, p_j2, u) returning * into d;
  insert into public.bt_membros(dupla_id, user_id, papel) values (d.id, u, 'jogador');
  return d;
end $$;
create or replace function public.bt_entrar_dupla(p_codigo text)
returns public.bt_duplas language plpgsql security definer set search_path = '' as $$
declare d public.bt_duplas; u uuid := (select auth.uid());
begin
  if u is null then raise exception 'login necessario'; end if;
  select * into d from public.bt_duplas where codigo = upper(trim(p_codigo));
  if not found then raise exception 'codigo nao encontrado'; end if;
  if exists(select 1 from public.bt_membros where dupla_id = d.id and user_id = u) then return d; end if;
  if (select count(*) from public.bt_membros where dupla_id = d.id and papel = 'jogador') >= 2 then
    raise exception 'a dupla ja tem os dois jogadores';
  end if;
  insert into public.bt_membros(dupla_id, user_id, papel) values (d.id, u, 'jogador');
  return d;
end $$;
create or replace function public.bt_pedir_acesso(p_codigo text)
returns table(id uuid, nome text, jogador1 text, jogador2 text, status text)
language plpgsql security definer set search_path = '' as $$
declare d public.bt_duplas; u uuid := (select auth.uid()); st text;
begin
  if u is null then raise exception 'login necessario'; end if;
  select * into d from public.bt_duplas where codigo = upper(trim(p_codigo));
  if not found then raise exception 'codigo nao encontrado'; end if;
  if exists(select 1 from public.bt_membros m where m.dupla_id = d.id and m.user_id = u) then
    raise exception 'voce ja tem acesso a esta dupla';
  end if;
  insert into public.bt_solicitacoes as s(dupla_id, tecnico_id, status) values (d.id, u, 'pendente')
  on conflict (dupla_id, tecnico_id) do update set status = 'pendente', decidido_por = null, decidido_em = null
  returning s.status into st;
  return query select d.id, d.nome, d.jogador1, d.jogador2, st;
end $$;
create or replace function public.bt_decidir_acesso(p_dupla uuid, p_tecnico uuid, p_autorizar boolean)
returns void language plpgsql security definer set search_path = '' as $$
declare u uuid := (select auth.uid());
begin
  if not public.bt_e_membro(p_dupla, array['jogador']) then raise exception 'somente os jogadores da dupla decidem'; end if;
  if not exists(select 1 from public.bt_solicitacoes where dupla_id = p_dupla and tecnico_id = p_tecnico) then
    raise exception 'solicitacao nao encontrada';
  end if;
  if p_autorizar then
    update public.bt_solicitacoes set status = 'autorizado', decidido_por = u, decidido_em = now()
      where dupla_id = p_dupla and tecnico_id = p_tecnico;
    insert into public.bt_membros(dupla_id, user_id, papel) values (p_dupla, p_tecnico, 'tecnico')
      on conflict (dupla_id, user_id) do nothing;
  else
    update public.bt_solicitacoes set status = 'recusado', decidido_por = u, decidido_em = now()
      where dupla_id = p_dupla and tecnico_id = p_tecnico;
    delete from public.bt_membros where dupla_id = p_dupla and user_id = p_tecnico and papel = 'tecnico';
  end if;
end $$;
create or replace function public.bt_revogar_acesso(p_dupla uuid, p_tecnico uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare u uuid := (select auth.uid());
begin
  if not public.bt_e_membro(p_dupla, array['jogador']) then raise exception 'somente os jogadores da dupla revogam'; end if;
  delete from public.bt_membros where dupla_id = p_dupla and user_id = p_tecnico and papel = 'tecnico';
  update public.bt_solicitacoes set status = 'revogado', decidido_por = u, decidido_em = now()
    where dupla_id = p_dupla and tecnico_id = p_tecnico;
end $$;

alter table public.bt_perfis enable row level security;
alter table public.bt_duplas enable row level security;
alter table public.bt_membros enable row level security;
alter table public.bt_solicitacoes enable row level security;
alter table public.bt_sessoes enable row level security;
alter table public.bt_torneios enable row level security;
alter table public.bt_anuncios enable row level security;
alter table public.bt_privado enable row level security;

create policy perfis_ler on public.bt_perfis for select to authenticated using (public.bt_pode_ver_perfil(id));
create policy perfis_criar on public.bt_perfis for insert to authenticated with check (id = (select auth.uid()));
create policy perfis_editar on public.bt_perfis for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));
create policy duplas_ler on public.bt_duplas for select to authenticated using (public.bt_e_membro(id));
create policy duplas_editar on public.bt_duplas for update to authenticated using (public.bt_e_membro(id, array['jogador'])) with check (public.bt_e_membro(id, array['jogador']));
create policy duplas_apagar on public.bt_duplas for delete to authenticated using (criado_por = (select auth.uid()) and public.bt_e_membro(id, array['jogador']));
create policy membros_ler on public.bt_membros for select to authenticated using (user_id = (select auth.uid()) or public.bt_e_membro(dupla_id, array['jogador']));
create policy membros_sair on public.bt_membros for delete to authenticated using (user_id = (select auth.uid()));
create policy solic_ler on public.bt_solicitacoes for select to authenticated using (tecnico_id = (select auth.uid()) or public.bt_e_membro(dupla_id, array['jogador']));
create policy sessoes_ler on public.bt_sessoes for select to authenticated using (public.bt_e_membro(dupla_id));
create policy sessoes_criar on public.bt_sessoes for insert to authenticated with check (public.bt_e_membro(dupla_id));
create policy sessoes_editar on public.bt_sessoes for update to authenticated using (public.bt_e_membro(dupla_id)) with check (public.bt_e_membro(dupla_id));
create policy sessoes_apagar on public.bt_sessoes for delete to authenticated using (public.bt_e_membro(dupla_id));
create policy torneios_ler on public.bt_torneios for select to authenticated using (true);
create policy torneios_criar on public.bt_torneios for insert to authenticated with check (criado_por = (select auth.uid()));
create policy torneios_editar on public.bt_torneios for update to authenticated using (criado_por = (select auth.uid())) with check (criado_por = (select auth.uid()));
create policy torneios_apagar on public.bt_torneios for delete to authenticated using (criado_por = (select auth.uid()));
create policy anuncios_ler on public.bt_anuncios for select to authenticated using (true);
create policy anuncios_criar on public.bt_anuncios for insert to authenticated with check (criado_por = (select auth.uid()));
create policy anuncios_apagar on public.bt_anuncios for delete to authenticated using (criado_por = (select auth.uid()));
create policy privado_tudo on public.bt_privado for all to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

revoke all on public.bt_perfis, public.bt_duplas, public.bt_membros, public.bt_solicitacoes, public.bt_sessoes, public.bt_torneios, public.bt_anuncios, public.bt_privado from anon;
revoke insert, update on public.bt_membros, public.bt_solicitacoes from authenticated;
revoke insert on public.bt_duplas from authenticated;
revoke execute on function public.bt_e_membro(uuid, text[]), public.bt_pode_ver_perfil(uuid), public.bt_touch(),
  public.bt_criar_dupla(text,text,text), public.bt_entrar_dupla(text), public.bt_pedir_acesso(text),
  public.bt_decidir_acesso(uuid,uuid,boolean), public.bt_revogar_acesso(uuid,uuid) from public, anon;
grant execute on function public.bt_e_membro(uuid, text[]), public.bt_pode_ver_perfil(uuid),
  public.bt_criar_dupla(text,text,text), public.bt_entrar_dupla(text), public.bt_pedir_acesso(text),
  public.bt_decidir_acesso(uuid,uuid,boolean), public.bt_revogar_acesso(uuid,uuid) to authenticated;
alter publication supabase_realtime add table public.bt_sessoes;


-- BT Scout · ajustes para a Google Play (21/12/2026)
-- 1) denúncias de anúncios do mural e de torneios publicados
-- 2) o que tiver 3 denúncias some para os outros
-- 3) excluir minha conta

create table if not exists public.bt_denuncias(
  id uuid primary key default gen_random_uuid(),
  tipo text not null check (tipo in ('anuncio','torneio')),
  item_id text not null,
  user_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  motivo text not null default '',
  criado timestamptz not null default now(),
  unique(tipo,item_id,user_id));
alter table public.bt_denuncias enable row level security;
drop policy if exists bt_den_ins on public.bt_denuncias;
create policy bt_den_ins on public.bt_denuncias for insert to authenticated with check (user_id=(select auth.uid()));
drop policy if exists bt_den_sel on public.bt_denuncias;
create policy bt_den_sel on public.bt_denuncias for select to authenticated using (user_id=(select auth.uid()));

create or replace function public.bt_denuncias_de(p_tipo text, p_id text) returns int
language sql stable security definer set search_path=''
as $$ select count(*)::int from public.bt_denuncias where tipo=p_tipo and item_id=p_id $$;
revoke all on function public.bt_denuncias_de(text,text) from public, anon;
grant execute on function public.bt_denuncias_de(text,text) to authenticated;

drop policy if exists anuncios_ler on public.bt_anuncios;
create policy anuncios_ler on public.bt_anuncios for select to authenticated
  using (criado_por=(select auth.uid()) or public.bt_denuncias_de('anuncio',id::text)<3);
drop policy if exists torneios_ler on public.bt_torneios;
create policy torneios_ler on public.bt_torneios for select to authenticated
  using (criado_por=(select auth.uid()) or public.bt_denuncias_de('torneio',id)<3);

create or replace function public.bt_apagar_minha_conta() returns void
language plpgsql security definer set search_path=''
as $$
declare u uuid:=auth.uid();
begin
  if u is null then raise exception 'entre na sua conta'; end if;
  -- duplas sem outro jogador: apaga a dupla inteira (jogos, membros e pedidos em cascata)
  delete from public.bt_duplas d
   where (exists(select 1 from public.bt_membros m where m.dupla_id=d.id and m.user_id=u and m.papel='jogador')
          or d.criado_por=u)
     and not exists(select 1 from public.bt_membros m where m.dupla_id=d.id and m.user_id<>u and m.papel='jogador');
  -- duplas que continuam: passa o "criado por" para o outro jogador
  update public.bt_duplas d set criado_por=(select m.user_id from public.bt_membros m where m.dupla_id=d.id and m.user_id<>u and m.papel='jogador' order by m.criado limit 1)
   where d.criado_por=u;
  update public.bt_sessoes set atualizado_por=null where atualizado_por=u;
  update public.bt_solicitacoes set decidido_por=null where decidido_por=u;
  delete from public.bt_solicitacoes where tecnico_id=u;
  delete from public.bt_membros where user_id=u;
  delete from public.bt_denuncias where user_id=u;
  delete from public.bt_anuncios where criado_por=u;
  delete from public.bt_torneios where criado_por=u;
  delete from public.bt_privado where user_id=u;
  delete from public.bt_perfis where id=u;
end $$;
revoke all on function public.bt_apagar_minha_conta() from public, anon;
grant execute on function public.bt_apagar_minha_conta() to authenticated;
