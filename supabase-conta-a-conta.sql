-- Conta a Conta: banco de dados para salas compartilhadas
-- Execute este arquivo no SQL Editor do seu projeto Supabase.

create table if not exists public.terco_salas (
  codigo text primary key,
  estado jsonb not null,
  atualizado_em timestamptz not null default now()
);

alter table public.terco_salas enable row level security;

-- O navegador não recebe acesso direto à tabela.
revoke all on public.terco_salas from anon, authenticated;

create or replace function public.criar_sala(p_codigo text, p_estado jsonb)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_codigo !~ '^[A-HJ-NP-Z2-9]{8}$' then
    raise exception 'Código inválido';
  end if;
  insert into public.terco_salas(codigo, estado)
  values (p_codigo, p_estado);
  return true;
exception when unique_violation then
  return false;
end;
$$;

create or replace function public.consultar_sala(p_codigo text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare resultado jsonb;
begin
  select jsonb_build_object('estado', estado)
    into resultado
    from public.terco_salas
   where codigo = upper(p_codigo);
  return resultado;
end;
$$;

create or replace function public.atualizar_sala(p_codigo text, p_estado jsonb)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.terco_salas
     set estado = p_estado,
         atualizado_em = now()
   where codigo = upper(p_codigo);
  return found;
end;
$$;

revoke all on function public.criar_sala(text, jsonb) from public;
revoke all on function public.consultar_sala(text) from public;
revoke all on function public.atualizar_sala(text, jsonb) from public;

grant execute on function public.criar_sala(text, jsonb) to anon, authenticated;
grant execute on function public.consultar_sala(text) to anon, authenticated;
grant execute on function public.atualizar_sala(text, jsonb) to anon, authenticated;
