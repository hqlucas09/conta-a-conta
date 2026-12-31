
-- CONTA A CONTA
-- Nova estrutura de participantes e sessões

create extension if not exists pgcrypto;

create table if not exists public.terco_salas (
  codigo text primary key,
  estado jsonb not null,
  atualizado_em timestamptz not null default now()
);

create table if not exists public.terco_participantes (
  id uuid primary key default gen_random_uuid(),
  codigo text not null references public.terco_salas(codigo) on delete cascade,
  nome text not null,
  token_hash text not null,
  administrador boolean not null default false,
  criado_em timestamptz not null default now(),
  unique (codigo, id)
);

alter table public.terco_salas enable row level security;
alter table public.terco_participantes enable row level security;

revoke all on public.terco_salas from anon, authenticated;
revoke all on public.terco_participantes from anon, authenticated;

create or replace function public.criar_sala(
  p_codigo text,
  p_nome text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_token text := encode(gen_random_bytes(32), 'hex');
  v_id uuid;
begin
  if p_codigo !~ '^[A-HJ-NP-Z2-9]{8}$' then
    raise exception 'Código inválido';
  end if;

  if length(trim(p_nome)) not between 1 and 30 then
    raise exception 'Nome inválido';
  end if;

  insert into public.terco_salas(codigo, estado)
  values (
    upper(p_codigo),
    jsonb_build_object(
      'nomes', jsonb_build_array(trim(p_nome)),
      'modo', 'dezena',
      'i', 0,
      'm', null,
      'data', '',
      'troca', '{}'
    )
  );

  insert into public.terco_participantes
    (codigo, nome, token_hash, administrador)
  values
    (upper(p_codigo), trim(p_nome), encode(digest(v_token, 'sha256'), 'hex'), true)
  returning id into v_id;

  return jsonb_build_object(
    'codigo', upper(p_codigo),
    'token', v_token,
    'id', v_id,
    'nome', trim(p_nome),
    'administrador', true
  );
end;
$$;

create or replace function public.entrar_sala(
  p_codigo text,
  p_nome text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_token text := encode(gen_random_bytes(32), 'hex');
  v_id uuid;
begin
  if length(trim(p_nome)) not between 1 and 30 then
    raise exception 'Nome inválido';
  end if;

  if not exists (
    select 1 from public.terco_salas
    where codigo = upper(p_codigo)
  ) then
    raise exception 'Sala não encontrada';
  end if;

  insert into public.terco_participantes
    (codigo, nome, token_hash)
  values
    (upper(p_codigo), trim(p_nome), encode(digest(v_token, 'sha256'), 'hex'))
  returning id into v_id;

  update public.terco_salas
  set estado = jsonb_set(
    estado,
    '{nomes}',
    coalesce(estado->'nomes', '[]'::jsonb) || to_jsonb(trim(p_nome))
  )
  where codigo = upper(p_codigo);

  return jsonb_build_object(
    'codigo', upper(p_codigo),
    'token', v_token,
    'id', v_id,
    'nome', trim(p_nome),
    'administrador', false
  );
end;
$$;

create or replace function public.consultar_sala(p_codigo text)
returns jsonb
language sql
security definer
set search_path = public
as $$
  select jsonb_build_object('estado', estado)
  from public.terco_salas
  where codigo = upper(p_codigo);
$$;

revoke all on function public.criar_sala(text,text) from public;
revoke all on function public.entrar_sala(text,text) from public;
revoke all on function public.consultar_sala(text) from public;

grant execute on function public.criar_sala(text,text) to anon, authenticated;
grant execute on function public.entrar_sala(text,text) to anon, authenticated;
grant execute on function public.consultar_sala(text) to anon, authenticated;
