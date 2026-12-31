-- CONTA A CONTA
-- SQL completo para o Supabase
-- Execute no SQL Editor do projeto.

create extension if not exists pgcrypto with schema extensions;

-- =====================================================
-- 1. TABELAS
-- =====================================================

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
  criado_em timestamptz not null default now()
);

create index if not exists terco_participantes_codigo_idx
on public.terco_participantes(codigo);

alter table public.terco_salas enable row level security;
alter table public.terco_participantes enable row level security;

revoke all on public.terco_salas from anon, authenticated;
revoke all on public.terco_participantes from anon, authenticated;

-- =====================================================
-- 2. FUNÇÃO INTERNA PARA VALIDAR TOKEN
-- =====================================================

create or replace function public.terco_hash_token(p_token text)
returns text
language sql
immutable
as $$
  select md5(p_token);
$$;

revoke all on function public.terco_hash_token(text) from public, anon, authenticated;

-- =====================================================
-- 3. IDENTIFICAR RESPONSÁVEL POR CADA ETAPA
-- =====================================================

create or replace function public.terco_responsavel(
  p_codigo text,
  p_indice integer,
  p_modo text
)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_admin uuid;
  v_ids uuid[];
  v_total integer;
  v_dezena integer;
  v_posicao integer;
  v_slot integer;
begin
  select id
  into v_admin
  from public.terco_participantes
  where codigo = p_codigo
    and administrador = true
  order by criado_em
  limit 1;

  -- Etapas iniciais e finais ficam com o administrador.
  if p_indice < 8 or p_indice > 72 then
    return v_admin;
  end if;

  select array_agg(id order by criado_em, id)
  into v_ids
  from public.terco_participantes
  where codigo = p_codigo;

  v_total := coalesce(array_length(v_ids, 1), 0);

  if v_total = 0 then
    return null;
  end if;

  v_dezena := floor((p_indice - 8)::numeric / 13)::integer;
  v_posicao := mod(p_indice - 8, 13);

  if p_modo = 'dezena' then
    v_slot := v_dezena;

  elsif p_modo = 'oracao' then
    v_slot := (v_dezena * 13) + v_posicao;

  elsif p_modo = 'ave' then
    if v_posicao between 1 and 10 then
      v_slot := (v_dezena * 10) + (v_posicao - 1);
    else
      v_slot := v_dezena;
    end if;

  else
    return v_admin;
  end if;

  return v_ids[mod(v_slot, v_total) + 1];
end;
$$;

revoke all on function public.terco_responsavel(text, integer, text)
from public, anon, authenticated;

-- =====================================================
-- 4. CRIAR SALA
-- =====================================================

create or replace function public.criar_sala(
  p_codigo text,
  p_nome text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_token text;
  v_id uuid;
  v_estado jsonb;
begin
  if p_codigo is null or trim(p_codigo) = '' then
    raise exception 'Código inválido.';
  end if;

  if p_nome is null or trim(p_nome) = '' then
    raise exception 'Informe seu nome.';
  end if;

  if exists (
    select 1 from public.terco_salas
    where codigo = p_codigo
  ) then
    raise exception 'Este código já está em uso.';
  end if;

  v_token := gen_random_uuid()::text || gen_random_uuid()::text;

  v_estado := jsonb_build_object(
    'nomes', jsonb_build_array(trim(p_nome)),
    'modo', 'dezena',
    'i', 0,
    'm', null,
    'data', '',
    'troca', '{}'
  );

  insert into public.terco_salas(codigo, estado)
  values (p_codigo, v_estado);

  insert into public.terco_participantes(
    codigo,
    nome,
    token_hash,
    administrador
  )
  values (
    p_codigo,
    trim(p_nome),
    public.terco_hash_token(v_token),
    true
  )
  returning id into v_id;

  return jsonb_build_object(
    'token', v_token,
    'participante', jsonb_build_object(
      'id', v_id,
      'nome', trim(p_nome),
      'administrador', true
    ),
    'estado', v_estado
  );
end;
$$;

-- =====================================================
-- 5. ENTRAR EM UMA SALA
-- =====================================================

create or replace function public.entrar_sala(
  p_codigo text,
  p_nome text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_token text;
  v_id uuid;
  v_estado jsonb;
  v_nomes jsonb;
begin
  if p_nome is null or trim(p_nome) = '' then
    raise exception 'Informe seu nome.';
  end if;

  select estado
  into v_estado
  from public.terco_salas
  where codigo = p_codigo
  for update;

  if not found then
    raise exception 'Sala não encontrada.';
  end if;

  v_token := gen_random_uuid()::text || gen_random_uuid()::text;

  insert into public.terco_participantes(
    codigo,
    nome,
    token_hash,
    administrador
  )
  values (
    p_codigo,
    trim(p_nome),
    public.terco_hash_token(v_token),
    false
  )
  returning id into v_id;

  select coalesce(
    jsonb_agg(nome order by criado_em, id),
    '[]'::jsonb
  )
  into v_nomes
  from public.terco_participantes
  where codigo = p_codigo;

  update public.terco_salas
  set estado = jsonb_set(estado, '{nomes}', v_nomes, true),
      atualizado_em = now()
  where codigo = p_codigo
  returning estado into v_estado;

  return jsonb_build_object(
    'token', v_token,
    'participante', jsonb_build_object(
      'id', v_id,
      'nome', trim(p_nome),
      'administrador', false
    ),
    'estado', v_estado
  );
end;
$$;

-- =====================================================
-- 6. CONSULTAR SALA
-- =====================================================

create or replace function public.consultar_sala(
  p_codigo text,
  p_token text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_estado jsonb;
  v_participante record;
  v_participantes jsonb;
begin
  select estado
  into v_estado
  from public.terco_salas
  where codigo = p_codigo;

  if not found then
    raise exception 'Sala não encontrada.';
  end if;

  select id, nome, administrador
  into v_participante
  from public.terco_participantes
  where codigo = p_codigo
    and token_hash = public.terco_hash_token(p_token);

  if not found then
    raise exception 'Participante não autorizado.';
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', id,
        'nome', nome,
        'administrador', administrador
      )
      order by criado_em, id
    ),
    '[]'::jsonb
  )
  into v_participantes
  from public.terco_participantes
  where codigo = p_codigo;

  return jsonb_build_object(
    'estado', v_estado,
    'participante', jsonb_build_object(
      'id', v_participante.id,
      'nome', v_participante.nome,
      'administrador', v_participante.administrador
    ),
    'participantes', v_participantes
  );
end;
$$;

-- =====================================================
-- 7. CONFIGURAR O TERÇO
-- =====================================================

create or replace function public.configurar_sala(
  p_codigo text,
  p_token text,
  p_misterio text,
  p_modo text
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_admin boolean;
  v_estado jsonb;
begin
  select administrador
  into v_admin
  from public.terco_participantes
  where codigo = p_codigo
    and token_hash = public.terco_hash_token(p_token);

  if not found or v_admin is not true then
    raise exception 'Somente o administrador pode configurar o terço.';
  end if;

  if p_modo not in ('dezena', 'oracao', 'ave') then
    raise exception 'Modo de divisão inválido.';
  end if;

  if p_misterio is null or trim(p_misterio) = '' then
    raise exception 'Selecione um mistério.';
  end if;

  update public.terco_salas
  set estado = jsonb_set(
        jsonb_set(
          jsonb_set(estado, '{m}', to_jsonb(p_misterio), true),
          '{modo}', to_jsonb(p_modo), true
        ),
        '{i}', '0'::jsonb, true
      ),
      atualizado_em = now()
  where codigo = p_codigo
  returning estado into v_estado;

  return v_estado;
end;
$$;

-- =====================================================
-- 8. AVANÇAR OU VOLTAR ETAPA
-- =====================================================

create or replace function public.mover_sala(
  p_codigo text,
  p_token text,
  p_direcao integer
)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_estado jsonb;
  v_participante uuid;
  v_admin boolean;
  v_indice integer;
  v_destino integer;
  v_modo text;
  v_responsavel uuid;
begin
  if p_direcao not in (-1, 1) then
    raise exception 'Movimento inválido.';
  end if;

  select estado
  into v_estado
  from public.terco_salas
  where codigo = p_codigo
  for update;

  if not found then
    raise exception 'Sala não encontrada.';
  end if;

  select id, administrador
  into v_participante, v_admin
  from public.terco_participantes
  where codigo = p_codigo
    and token_hash = public.terco_hash_token(p_token);

  if not found then
    raise exception 'Participante não autorizado.';
  end if;

  if v_estado->>'m' is null then
    raise exception 'O administrador ainda não iniciou o terço.';
  end if;

  v_indice := coalesce((v_estado->>'i')::integer, 0);
  v_destino := v_indice + p_direcao;
  v_modo := coalesce(v_estado->>'modo', 'dezena');

  if v_destino < 0 or v_destino > 74 then
    raise exception 'Não existe outra etapa nessa direção.';
  end if;

  -- Ao avançar, valida quem é responsável pela etapa atual.
  -- Ao voltar, valida quem é responsável pela etapa de destino.
  if v_admin is not true then
    if p_direcao = 1 then
      v_responsavel := public.terco_responsavel(
        p_codigo,
        v_indice,
        v_modo
      );
    else
      v_responsavel := public.terco_responsavel(
        p_codigo,
        v_destino,
        v_modo
      );
    end if;

    if v_responsavel is distinct from v_participante then
      raise exception 'Somente o responsável por esta etapa pode avançar ou voltar.';
    end if;
  end if;

  update public.terco_salas
  set estado = jsonb_set(estado, '{i}', to_jsonb(v_destino), true),
      atualizado_em = now()
  where codigo = p_codigo
  returning estado into v_estado;

  return v_estado;
end;
$$;

-- =====================================================
-- 9. PERMISSÕES DAS FUNÇÕES
-- =====================================================

revoke all on function public.criar_sala(text, text) from public;
revoke all on function public.entrar_sala(text, text) from public;
revoke all on function public.consultar_sala(text, text) from public;
revoke all on function public.configurar_sala(text, text, text, text) from public;
revoke all on function public.mover_sala(text, text, integer) from public;

grant execute on function public.criar_sala(text, text) to anon, authenticated;
grant execute on function public.entrar_sala(text, text) to anon, authenticated;
grant execute on function public.consultar_sala(text, text) to anon, authenticated;
grant execute on function public.configurar_sala(text, text, text, text) to anon, authenticated;
grant execute on function public.mover_sala(text, text, integer) to anon, authenticated;
