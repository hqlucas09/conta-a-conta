
-- =========================================
-- CONTA A CONTA - BANCO COMPLETO
-- =========================================

create extension if not exists pgcrypto with schema extensions;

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

alter table public.terco_salas enable row level security;
alter table public.terco_participantes enable row level security;

revoke all on public.terco_salas from anon, authenticated;
revoke all on public.terco_participantes from anon, authenticated;

-- Remove as funções antigas incompatíveis.
drop function if exists public.criar_sala(text,jsonb);
drop function if exists public.criar_sala(text,text);
drop function if exists public.entrar_sala(text,text);
drop function if exists public.consultar_sala(text);
drop function if exists public.consultar_sala(text,text);
drop function if exists public.atualizar_sala(text,jsonb);
drop function if exists public.atualizar_sala(text,text,jsonb);
drop function if exists public.configurar_sala(text,text,text,text);
drop function if exists public.mover_sala(text,text,integer);

-- =========================================
-- CRIAR SALA
-- O criador vira o administrador.
-- =========================================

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
  v_token text;
  v_id uuid;
  v_codigo text;
  v_nome text;
begin
  v_codigo := upper(trim(p_codigo));
  v_nome := trim(p_nome);

  if v_codigo !~ '^[A-HJ-NP-Z2-9]{8}$' then
    raise exception 'Código inválido.';
  end if;

  if length(v_nome) not between 1 and 30 then
    raise exception 'Informe um nome de 1 a 30 caracteres.';
  end if;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.terco_salas(codigo, estado)
  values (
    v_codigo,
    jsonb_build_object(
      'nomes', jsonb_build_array(v_nome),
      'modo', 'dezena',
      'i', 0,
      'm', 'gozosos',
      'data', '',
      'troca', '{}'::jsonb
    )
  );

  insert into public.terco_participantes
    (codigo, nome, token_hash, administrador)
  values (
    v_codigo,
    v_nome,
    encode(extensions.digest(v_token, 'sha256'), 'hex'),
    true
  )
  returning id into v_id;

  return jsonb_build_object(
    'codigo', v_codigo,
    'token', v_token,
    'id', v_id,
    'nome', v_nome,
    'administrador', true
  );
end;
$$;

-- =========================================
-- ENTRAR NA SALA
-- Cada pessoa recebe seu próprio token.
-- =========================================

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
  v_token text;
  v_id uuid;
  v_codigo text;
  v_nome text;
begin
  v_codigo := upper(trim(p_codigo));
  v_nome := trim(p_nome);

  if length(v_nome) not between 1 and 30 then
    raise exception 'Informe um nome de 1 a 30 caracteres.';
  end if;

  perform 1
  from public.terco_salas
  where codigo = v_codigo
  for update;

  if not found then
    raise exception 'Sala não encontrada.';
  end if;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.terco_participantes
    (codigo, nome, token_hash, administrador)
  values (
    v_codigo,
    v_nome,
    encode(extensions.digest(v_token, 'sha256'), 'hex'),
    false
  )
  returning id into v_id;

  update public.terco_salas
  set estado = jsonb_set(
    estado,
    '{nomes}',
    coalesce(estado->'nomes', '[]'::jsonb) || to_jsonb(v_nome)
  ),
  atualizado_em = now()
  where codigo = v_codigo;

  return jsonb_build_object(
    'codigo', v_codigo,
    'token', v_token,
    'id', v_id,
    'nome', v_nome,
    'administrador', false
  );
end;
$$;

-- =========================================
-- CONSULTAR SALA
-- Exige o token individual.
-- =========================================

create or replace function public.consultar_sala(
  p_codigo text,
  p_token text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_estado jsonb;
  v_pessoa record;
  v_participantes jsonb;
begin
  select id, nome, administrador
  into v_pessoa
  from public.terco_participantes
  where codigo = upper(trim(p_codigo))
    and token_hash = encode(
      extensions.digest(p_token, 'sha256'), 'hex'
    );

  if not found then
    raise exception 'Participante não autorizado.';
  end if;

  select estado into v_estado
  from public.terco_salas
  where codigo = upper(trim(p_codigo));

  if not found then
    raise exception 'Sala não encontrada.';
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
  where codigo = upper(trim(p_codigo));

  return jsonb_build_object(
    'estado', v_estado,
    'participante', jsonb_build_object(
      'id', v_pessoa.id,
      'nome', v_pessoa.nome,
      'administrador', v_pessoa.administrador
    ),
    'participantes', v_participantes
  );
end;
$$;

-- =========================================
-- CONFIGURAR SALA
-- Somente o administrador pode alterar
-- o mistério e o modo de divisão.
-- =========================================

create or replace function public.configurar_sala(
  p_codigo text,
  p_token text,
  p_misterio text,
  p_modo text
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_estado jsonb;
begin
  if not exists (
    select 1
    from public.terco_participantes
    where codigo = upper(trim(p_codigo))
      and token_hash = encode(
        extensions.digest(p_token, 'sha256'), 'hex'
      )
      and administrador = true
  ) then
    raise exception 'Somente o administrador pode configurar a sala.';
  end if;

  if p_misterio not in ('gozosos','luminosos','dolorosos','gloriosos') then
    raise exception 'Mistério inválido.';
  end if;

  if p_modo not in ('dezena','oracao','ave') then
    raise exception 'Modo de divisão inválido.';
  end if;

  update public.terco_salas
  set estado = jsonb_set(
      jsonb_set(
        jsonb_set(estado, '{m}', to_jsonb(p_misterio)),
        '{modo}', to_jsonb(p_modo)
      ),
      '{i}', '0'::jsonb
    ),
    atualizado_em = now()
  where codigo = upper(trim(p_codigo))
  returning estado into v_estado;

  if not found then
    raise exception 'Sala não encontrada.';
  end if;

  return v_estado;
end;
$$;

-- =========================================
-- AVANÇAR OU VOLTAR
-- O servidor identifica quem é responsável.
--
-- Etapas 0 a 7: administrador.
-- Etapas 8 a 72: cinco dezenas.
-- Etapas 73 e 74: administrador.
--
-- Dezena: uma pessoa por dezena.
-- Oração: alterna a cada oração da dezena.
-- Ave: alterna nas dez Ave-Marias.
-- =========================================

create or replace function public.mover_sala(
  p_codigo text,
  p_token text,
  p_direcao integer
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_codigo text := upper(trim(p_codigo));
  v_estado jsonb;
  v_atual integer;
  v_alvo integer;
  v_modo text;
  v_dezena integer;
  v_posicao integer;
  v_total integer;
  v_dono uuid;
  v_pessoa uuid;
  v_administrador boolean;
begin
  if p_direcao not in (-1, 1) then
    raise exception 'Movimento inválido.';
  end if;

  select id, administrador
  into v_pessoa, v_administrador
  from public.terco_participantes
  where codigo = v_codigo
    and token_hash = encode(
      extensions.digest(p_token, 'sha256'), 'hex'
    );

  if not found then
    raise exception 'Participante não autorizado.';
  end if;

  select estado
  into v_estado
  from public.terco_salas
  where codigo = v_codigo
  for update;

  if not found then
    raise exception 'Sala não encontrada.';
  end if;

  v_atual := coalesce((v_estado->>'i')::integer, 0);
  v_alvo := v_atual;

  if p_direcao = 1 then
    v_alvo := v_atual + 1;
  else
    v_alvo := v_atual - 1;
  end if;

  if v_alvo < 0 or v_alvo > 74 then
    raise exception 'Não há mais etapas nessa direção.';
  end if;

  -- Para avançar, valida a etapa atual.
  -- Para voltar, valida a etapa para a qual está retornando.
  if v_atual < 8 or v_alvo < 8
     or v_atual >= 73 or v_alvo >= 73 then

    select id into v_dono
    from public.terco_participantes
    where codigo = v_codigo
      and administrador = true
    order by criado_em, id
    limit 1;

  else
    v_modo := coalesce(v_estado->>'modo', 'dezena');
    v_dezena := ((v_alvo - 8) / 13);
    v_posicao := mod(v_alvo - 8, 13);

    select count(*) into v_total
    from public.terco_participantes
    where codigo = v_codigo;

    if v_total = 0 then
      raise exception 'Não há participantes na sala.';
    end if;

    if v_modo = 'dezena' then
      v_posicao := v_dezena;

    elsif v_modo = 'oracao' then
      v_posicao := (v_dezena * 13) + mod(v_alvo - 8, 13);

    elsif v_modo = 'ave' then
      if v_posicao between 1 and 10 then
        v_posicao := (v_dezena * 10) + (v_posicao - 1);
      else
        v_posicao := v_dezena;
      end if;
    end if;

    v_posicao := mod(v_posicao, v_total);

    select id into v_dono
    from public.terco_participantes
    where codigo = v_codigo
    order by criado_em, id
    offset v_posicao
    limit 1;
  end if;

  if v_dono is distinct from v_pessoa then
    raise exception 'Ainda não é sua vez de avançar ou voltar.';
  end if;

  update public.terco_salas
  set estado = jsonb_set(estado, '{i}', to_jsonb(v_alvo)),
      atualizado_em = now()
  where codigo = v_codigo
  returning estado into v_estado;

  return v_estado;
end;
$$;

-- =========================================
-- PERMISSÕES
-- =========================================

revoke all on function public.criar_sala(text,text) from public;
revoke all on function public.entrar_sala(text,text) from public;
revoke all on function public.consultar_sala(text,text) from public;
revoke all on function public.configurar_sala(text,text,text,text) from public;
revoke all on function public.mover_sala(text,text,integer) from public;

grant execute on function public.criar_sala(text,text) to anon, authenticated;
grant execute on function public.entrar_sala(text,text) to anon, authenticated;
grant execute on function public.consultar_sala(text,text) to anon, authenticated;
grant execute on function public.configurar_sala(text,text,text,text) to anon, authenticated;
grant execute on function public.mover_sala(text,text,integer) to anon, authenticated;
