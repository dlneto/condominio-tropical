-- Proteção anti-rajada do autocadastro — Condomínio Tropical (20/12/2026)
-- Executar no SQL Editor do Supabase ANTES de publicar a página nova.
-- Não altera dados de moradores. Depois de publicar a página nova e
-- confirmar que o cadastro funciona, executar o PASSO 2 (fim do arquivo)
-- para fechar a assinatura antiga sem desafio.

-- ------------------------------------------------- proteção anti-rajada
-- Implantada em 20/12/2026 após rajada automatizada de 30 cadastros de
-- teste ("Teste ChaosMonkey N") pelo autocadastro público.
-- Travas: (1) rate-limit no banco, (2) desafio matemático validado no
-- servidor (uso único, expira em 15 min), (3) honeypot no formulário,
-- (4) bloqueio do padrão conhecido de teste.
create table if not exists public.desafios_cadastro (
  id uuid primary key default gen_random_uuid(),
  resposta text not null,
  criado_em timestamptz not null default now()
);
alter table public.desafios_cadastro enable row level security;

-- emite um desafio novo para o formulário de autocadastro
create or replace function public.ct_novo_desafio()
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_a int; v_b int; v_id uuid;
begin
  delete from public.desafios_cadastro
   where criado_em < now() - interval '1 hour';
  v_a := 2 + floor(random() * 8)::int;
  v_b := 2 + floor(random() * 8)::int;
  insert into public.desafios_cadastro (resposta)
  values ((v_a + v_b)::text) returning id into v_id;
  return jsonb_build_object('id', v_id,
    'pergunta', 'Quanto é ' || v_a || ' + ' || v_b || '?');
end $$;

-- rate-limit + padrão de teste (helper interno, não chamável de fora)
create or replace function public.ct_proteger_autocadastro(p_nome text, p_login text)
returns void language plpgsql security definer set search_path = public as $$
declare v_15min int; v_hora int; v_pendentes int;
begin
  if lower(trim(coalesce(p_nome,''))) like 'teste chaosmonkey%'
     or lower(trim(coalesce(p_login,''))) like 'chaosmonkey%' then
    raise exception 'cadastro recusado'; end if;
  select count(*) into v_15min from public.moradores
   where origem = 'autocadastro'
     and criado_em > now() - interval '15 minutes';
  select count(*) into v_hora from public.moradores
   where origem = 'autocadastro'
     and criado_em > now() - interval '1 hour';
  select count(*) into v_pendentes from public.moradores where pendente;
  if v_15min >= 6 or v_hora >= 12 or v_pendentes >= 8 then
    raise exception 'muitos cadastros recentes'; end if;
end $$;

create or replace function public.ct_autocadastro(
  p_casa int, p_nome text, p_telefone text, p_data_nascimento date,
  p_email text, p_login text, p_senha text, p_veiculos jsonb,
  p_aceite_lgpd boolean, p_desafio_id uuid, p_desafio_resposta text,
  p_honeypot text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_login text := lower(trim(coalesce(p_login,'')));
  v_email text := lower(trim(coalesce(p_email,'')));
  v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
  v_id uuid; v_ocupada boolean; v jsonb; v_placa text; v_qtd int;
  v_resposta text;
begin
  -- travas anti-robô (valem também para chamada direta na API)
  if trim(coalesce(p_honeypot,'')) <> '' then
    raise exception 'cadastro recusado'; end if;
  perform public.ct_proteger_autocadastro(p_nome, p_login);
  delete from public.desafios_cadastro
   where id = p_desafio_id
     and criado_em > now() - interval '15 minutes'
  returning resposta into v_resposta;
  if v_resposta is null
     or trim(coalesce(p_desafio_resposta,'')) <> v_resposta then
    raise exception 'desafio incorreto'; end if;
  if p_casa is null or p_casa not between 1 and 37 then
    raise exception 'casa invalida'; end if;
  if char_length(trim(coalesce(p_nome,''))) < 2 then
    raise exception 'nome invalido'; end if;
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'email invalido'; end if;
  if exists (select 1 from public.moradores where lower(email) = v_email) then
    raise exception 'email ja existe'; end if;
  if v_login = 'admin' or v_login !~ '^[a-z0-9._-]{3,30}$' then
    raise exception 'login invalido'; end if;
  if exists (select 1 from public.moradores where login = v_login) then
    raise exception 'login ja existe'; end if;
  if char_length(coalesce(p_senha,'')) < 6 or p_senha = 'TROPICAL-MUDAR' then
    raise exception 'senha curta'; end if;
  if not coalesce(p_aceite_lgpd,false) then
    raise exception 'aceite lgpd obrigatorio'; end if;
  select (c.cadastrada or exists (select 1 from public.moradores m
            where m.casa = c.numero
              and (m.ativo or m.responsavel_contrato or m.login is not null)))
    into v_ocupada from public.casas c where c.numero = p_casa;
  if v_ocupada then
    raise exception 'casa ja cadastrada'; end if;
  if exists (select 1 from public.moradores
       where casa = p_casa and pendente) then
    raise exception 'casa com cadastro aguardando liberacao'; end if;
  insert into public.moradores
    (casa, nome, telefone, data_nascimento, responsavel_contrato,
     login, email, sal, senha_hash, ativo, precisa_trocar_senha, pendente,
     origem, aceite_lgpd_em)
  values (p_casa, trim(p_nome), nullif(trim(coalesce(p_telefone,'')),''),
          p_data_nascimento, true, v_login, v_email, v_sal,
          public.ct_hash(v_sal, p_senha), false, false, true, 'autocadastro',
          now())
  returning id into v_id;
  v_qtd := case when jsonb_typeof(coalesce(p_veiculos,'[]'::jsonb)) = 'array'
             then jsonb_array_length(p_veiculos) else 0 end;
  if v_qtd > 5 then raise exception 'veiculos demais'; end if;
  for v in select * from jsonb_array_elements(coalesce(p_veiculos,'[]'::jsonb)) loop
    v_placa := upper(regexp_replace(coalesce(v->>'placa',''), '[^A-Za-z0-9]', '', 'g'));
    if v_placa = '' and trim(coalesce(v->>'modelo','')) = ''
       and trim(coalesce(v->>'cor','')) = '' then
      continue;
    end if;
    if char_length(v_placa) not between 6 and 8
       or trim(coalesce(v->>'modelo','')) = ''
       or trim(coalesce(v->>'cor','')) = '' then
      raise exception 'veiculo incompleto'; end if;
    if exists (select 1 from public.veiculos
                where casa = p_casa and placa = v_placa) then
      raise exception 'placa ja cadastrada'; end if;
    insert into public.veiculos (casa, placa, modelo, cor, pendente, morador_id)
    values (p_casa, v_placa, trim(v->>'modelo'), trim(v->>'cor'), true, v_id);
  end loop;
  return jsonb_build_object('ok', true, 'pendente', true, 'casa', p_casa);
end $$;


revoke execute on function public.ct_proteger_autocadastro(text,text) from public, anon, authenticated;
revoke execute on function public.ct_novo_desafio() from public, authenticated;
grant execute on function public.ct_novo_desafio() to anon;
revoke execute on function public.ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean,uuid,text,text) from public, authenticated;
grant execute on function public.ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean,uuid,text,text) to anon;

-- PASSO 2 (só depois de publicar a página nova e testar o cadastro):
-- fecha a porta antiga sem captcha/rate-limit.
-- drop function if exists public.ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean);
