
-- =========================================================
-- CONTA A CONTA — BANCO DE DADOS COMPLETO
-- Projeto: hybnoyvuizthoynhxfex
-- Compatível com o index.html enviado
-- =========================================================

-- 1. TABELAS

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

create index if not exists idx_terco_participantes_codigo
on public.terco_participantes(codigo);

-- 2. SEGURANÇA DAS TABELAS

alter table public.terco_salas enable row level security;
alter table public.terco_participantes enable row level security;

revoke all on public.terco_salas from anon, authenticated;
revoke all on public.terco_participantes from anon, authenticated;

-- =========================================================
-- 3. CRIAR SALA
-- =========================================================

create or replace function public.criar_sala(
    p_codigo text,
    p_nome text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_token text;
    v_id uuid;
    v_estado jsonb;
    v_nome text;
begin
    v_nome := trim(p_nome);

    if v_nome is null or v_nome = '' then
        raise exception 'Informe seu nome.';
    end if;

    if length(v_nome) > 30 then
        raise exception 'O nome deve ter no máximo 30 caracteres.';
    end if;

    if p_codigo is null or length(trim(p_codigo)) <> 8 then
        raise exception 'Código de sala inválido.';
    end if;

    v_token := gen_random_uuid()::text;

    v_estado := jsonb_build_object(
        'm', null,
        'modo', 'dezena',
        'i', 0,
        'nomes', jsonb_build_array(v_nome)
    );

    insert into public.terco_salas (
        codigo,
        estado
    )
    values (
        upper(trim(p_codigo)),
        v_estado
    );

    insert into public.terco_participantes (
        codigo,
        nome,
        token_hash,
        administrador
    )
    values (
        upper(trim(p_codigo)),
        v_nome,
        md5(v_token),
        true
    )
    returning id into v_id;

    return jsonb_build_object(
        'token', v_token,
        'participante', jsonb_build_object(
            'id', v_id,
            'nome', v_nome,
            'administrador', true
        ),
        'estado', v_estado
    );
end;
$$;

-- =========================================================
-- 4. ENTRAR EM UMA SALA
-- =========================================================

create or replace function public.entrar_sala(
    p_codigo text,
    p_nome text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_codigo text;
    v_nome text;
    v_token text;
    v_id uuid;
    v_estado jsonb;
begin
    v_codigo := upper(trim(p_codigo));
    v_nome := trim(p_nome);

    if v_nome is null or v_nome = '' then
        raise exception 'Informe seu nome.';
    end if;

    if length(v_nome) > 30 then
        raise exception 'O nome deve ter no máximo 30 caracteres.';
    end if;

    select estado
    into v_estado
    from public.terco_salas
    where codigo = v_codigo
    for update;

    if not found then
        raise exception 'Sala não encontrada. Confira o código.';
    end if;

    v_token := gen_random_uuid()::text;

    insert into public.terco_participantes (
        codigo,
        nome,
        token_hash,
        administrador
    )
    values (
        v_codigo,
        v_nome,
        md5(v_token),
        false
    )
    returning id into v_id;

    v_estado := jsonb_set(
        v_estado,
        '{nomes}',
        coalesce(v_estado->'nomes', '[]'::jsonb)
        || jsonb_build_array(v_nome),
        true
    );

    update public.terco_salas
    set
        estado = v_estado,
        atualizado_em = now()
    where codigo = v_codigo;

    return jsonb_build_object(
        'token', v_token,
        'participante', jsonb_build_object(
            'id', v_id,
            'nome', v_nome,
            'administrador', false
        ),
        'estado', v_estado
    );
end;
$$;

-- =========================================================
-- 5. CONSULTAR E SINCRONIZAR A SALA
-- =========================================================

create or replace function public.consultar_sala(
    p_codigo text,
    p_token text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_codigo text;
    v_estado jsonb;
    v_participante jsonb;
    v_participantes jsonb;
begin
    v_codigo := upper(trim(p_codigo));

    select estado
    into v_estado
    from public.terco_salas
    where codigo = v_codigo;

    if not found then
        raise exception 'Sala não encontrada.';
    end if;

    select jsonb_build_object(
        'id', id,
        'nome', nome,
        'administrador', administrador
    )
    into v_participante
    from public.terco_participantes
    where codigo = v_codigo
      and token_hash = md5(p_token);

    if v_participante is null then
        raise exception 'Identificação inválida. Entre novamente na sala.';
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
    where codigo = v_codigo;

    return jsonb_build_object(
        'estado', v_estado,
        'participante', v_participante,
        'participantes', v_participantes
    );
end;
$$;

-- =========================================================
-- 6. CONFIGURAR E INICIAR O TERÇO
-- =========================================================

create or replace function public.configurar_sala(
    p_codigo text,
    p_token text,
    p_misterio text,
    p_modo text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_codigo text;
    v_estado jsonb;
    v_admin boolean;
begin
    v_codigo := upper(trim(p_codigo));

    if p_misterio not in (
        'gozosos',
        'luminosos',
        'dolorosos',
        'gloriosos'
    ) then
        raise exception 'Mistério inválido.';
    end if;

    if p_modo not in (
        'dezena',
        'oracao',
        'ave'
    ) then
        raise exception 'Modo de divisão inválido.';
    end if;

    select administrador
    into v_admin
    from public.terco_participantes
    where codigo = v_codigo
      and token_hash = md5(p_token);

    if not found or v_admin is not true then
        raise exception 'Somente o administrador pode iniciar o terço.';
    end if;

    select estado
    into v_estado
    from public.terco_salas
    where codigo = v_codigo
    for update;

    if not found then
        raise exception 'Sala não encontrada.';
    end if;

    if v_estado->>'m' is not null then
        raise exception 'O terço já foi iniciado.';
    end if;

    v_estado := v_estado || jsonb_build_object(
        'm', p_misterio,
        'modo', p_modo,
        'i', 0
    );

    update public.terco_salas
    set
        estado = v_estado,
        atualizado_em = now()
    where codigo = v_codigo;

    return v_estado;
end;
$$;

-- =========================================================
-- 7. AVANÇAR OU VOLTAR AS ORAÇÕES
-- =========================================================

create or replace function public.mover_sala(
    p_codigo text,
    p_token text,
    p_direcao integer
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_codigo text;
    v_estado jsonb;
    v_participante_id uuid;
    v_admin_id uuid;
    v_responsavel_id uuid;
    v_total integer;
    v_indice integer;
    v_novo_indice integer;
    v_dezena integer;
    v_dentro integer;
    v_posicao integer;
    v_modo text;
begin
    v_codigo := upper(trim(p_codigo));

    if p_direcao not in (-1, 1) then
        raise exception 'Direção inválida.';
    end if;

    select estado
    into v_estado
    from public.terco_salas
    where codigo = v_codigo
    for update;

    if not found then
        raise exception 'Sala não encontrada.';
    end if;

    if v_estado->>'m' is null then
        raise exception 'O terço ainda não foi iniciado.';
    end if;

    select id
    into v_participante_id
    from public.terco_participantes
    where codigo = v_codigo
      and token_hash = md5(p_token);

    if not found then
        raise exception 'Identificação inválida.';
    end if;

    select id
    into v_admin_id
    from public.terco_participantes
    where codigo = v_codigo
      and administrador = true
    order by criado_em, id
    limit 1;

    select count(*)
    into v_total
    from public.terco_participantes
    where codigo = v_codigo;

    if v_total = 0 then
        raise exception 'Não existem participantes na sala.';
    end if;

    v_indice := greatest(
        0,
        least(
            74,
            coalesce((v_estado->>'i')::integer, 0)
        )
    );

    -- Determina quem é responsável pela etapa atual.

    if v_indice < 8 or v_indice > 72 then

        v_responsavel_id := v_admin_id;

    else

        v_modo := coalesce(v_estado->>'modo', 'dezena');

        v_dezena := (v_indice - 8) / 13;
        v_dentro := (v_indice - 8) % 13;

        if v_modo = 'dezena' then

            v_posicao := v_dezena;

        elsif v_modo = 'oracao' then

            v_posicao := v_dezena * 13 + v_dentro;

        elsif v_modo = 'ave' then

            if v_dentro between 1 and 10 then
                v_posicao := v_dezena * 10 + (v_dentro - 1);
            else
                v_posicao := v_dezena;
            end if;

        else

            v_responsavel_id := v_admin_id;

        end if;

        if v_responsavel_id is null then

            select id
            into v_responsavel_id
            from public.terco_participantes
            where codigo = v_codigo
            order by criado_em, id
            offset (v_posicao % v_total)
            limit 1;

        end if;

    end if;

    if v_participante_id <> v_responsavel_id then
        raise exception 'Somente o responsável por esta oração pode avançar ou voltar.';
    end if;

    v_novo_indice := greatest(
        0,
        least(74, v_indice + p_direcao)
    );

    v_estado := jsonb_set(
        v_estado,
        '{i}',
        to_jsonb(v_novo_indice),
        true
    );

    update public.terco_salas
    set
        estado = v_estado,
        atualizado_em = now()
    where codigo = v_codigo;

    return v_estado;
end;
$$;

-- =========================================================
-- 8. PERMISSÕES DAS FUNÇÕES
-- =========================================================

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

-- =========================================================
-- FIM
-- =========================================================
