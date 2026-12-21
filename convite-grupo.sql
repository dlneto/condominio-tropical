-- Link secreto de convite do grupo — Condomínio Tropical (21/12/2026)
-- Decisão do Davi: cadastro novo só pelo link postado no grupo de
-- WhatsApp do condomínio (ex.: .../?convite=TROPICAL-XXXXXX).
-- Quem abre o app sem código válido vê só o login, sem formulário.
-- O código nunca fica em texto puro: no banco só o hash SHA-256.
--
-- ORDEM DE PUBLICAÇÃO:
--   PASSO 1 (este arquivo, parte principal): executar no SQL Editor
--     do Supabase ANTES de publicar a página nova. Não altera dados
--     de moradores. A página antiga continua funcionando pela
--     assinatura antiga de ct_autocadastro (sem convite) até o
--     PASSO 2 — por isso não demorar entre os passos.
--   Depois: publicar a página nova, entrar como admin, gerar o
--     primeiro código no dashboard ("Link de convite do grupo") e
--     postar o link no grupo. ATENÇÃO: até existir um código
--     configurado, ct_validar_convite retorna false e NINGUÉM se
--     cadastra pela página nova (comportamento desejado nesse
--     intervalo curto; login de quem já tem conta não é afetado).
--   PASSO 2 (fim do arquivo): depois de publicar a página nova e
--     testar, remover a assinatura antiga sem convite.

-- ------------------------------------------------- convite do grupo
-- Linha única (id = 1). Trocar o código = substituir o hash: o link
-- anterior morre na hora. RLS ligado, nenhuma política pública:
-- acesso só pelas RPCs security definer abaixo.
create table if not exists public.convite_grupo (
  id int primary key check (id = 1),
  codigo_hash text not null,
  atualizado_em timestamptz not null default now()
);
alter table public.convite_grupo enable row level security;

-- confere o código do link; devolve só true/false, nada além disso.
-- false para código vazio/ausente ou nenhum convite configurado.
create or replace function public.ct_validar_convite(p_codigo text)
returns boolean language sql security definer set search_path = public as $$
  select exists (
    select 1 from public.convite_grupo
     where id = 1
       and trim(coalesce(p_codigo, '')) <> ''
       and codigo_hash = encode(
             extensions.digest(upper(trim(p_codigo)), 'sha256'), 'hex'))
$$;

-- admin gera um código novo (TROPICAL-XXXXXX, 6 caracteres sem
-- ambíguos 0/O/1/I), grava só o hash substituindo o anterior e
-- devolve o código em texto puro uma única vez — ele não fica
-- guardado em lugar nenhum e não pode ser recuperado depois.
create or replace function public.ct_gerar_convite(p_token text)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_alfabeto constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_bytes bytea := extensions.gen_random_bytes(6);
  v_codigo text := 'TROPICAL-';
  i int;
begin
  perform public.ct_exigir_admin(p_token);
  for i in 0..5 loop
    v_codigo := v_codigo ||
      substr(v_alfabeto, (get_byte(v_bytes, i) % 32) + 1, 1);
  end loop;
  insert into public.convite_grupo (id, codigo_hash, atualizado_em)
  values (1, encode(extensions.digest(v_codigo, 'sha256'), 'hex'), now())
  on conflict (id) do update
    set codigo_hash = excluded.codigo_hash,
        atualizado_em = excluded.atualizado_em;
  return v_codigo;
end $$;

-- nova assinatura do autocadastro, com p_convite no fim: o convite é
-- validado ANTES de qualquer outra coisa. Captcha, honeypot,
-- rate-limit, bloqueio do padrão de teste e todas as validações
-- atuais continuam intactos depois dele.
create or replace function public.ct_autocadastro(
  p_casa int, p_nome text, p_telefone text, p_data_nascimento date,
  p_email text, p_login text, p_senha text, p_veiculos jsonb,
  p_aceite_lgpd boolean, p_desafio_id uuid, p_desafio_resposta text,
  p_honeypot text, p_convite text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_login text := lower(trim(coalesce(p_login,'')));
  v_email text := lower(trim(coalesce(p_email,'')));
  v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
  v_id uuid; v_ocupada boolean; v jsonb; v_placa text; v_qtd int;
  v_resposta text;
begin
  -- link secreto do grupo: sem convite válido, nada mais é avaliado
  if not public.ct_validar_convite(p_convite) then
    raise exception 'convite inválido'; end if;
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

revoke execute on function public.ct_validar_convite(text) from public, authenticated;
grant execute on function public.ct_validar_convite(text) to anon;
revoke execute on function public.ct_gerar_convite(text) from public, authenticated;
grant execute on function public.ct_gerar_convite(text) to anon;
revoke execute on function public.ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean,uuid,text,text,text) from public, authenticated;
grant execute on function public.ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean,uuid,text,text,text) to anon;

-- OPCIONAL (não recomendado; prefira gerar pelo dashboard, que cria
-- código aleatório): configurar um código inicial manualmente.
-- Substitua o marcador pelo código escolhido, execute uma vez e NÃO
-- grave o código real neste arquivo nem no repositório.
-- insert into public.convite_grupo (id, codigo_hash, atualizado_em)
-- values (1, encode(extensions.digest(upper('<CODIGO-ESCOLHIDO>'), 'sha256'), 'hex'), now())
-- on conflict (id) do update
--   set codigo_hash = excluded.codigo_hash,
--       atualizado_em = excluded.atualizado_em;

-- PASSO 2 (só depois de publicar a página nova, gerar o primeiro
-- código, postar o link no grupo e testar um cadastro controlado):
-- fecha a porta antiga sem convite.
-- drop function if exists public.ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean,uuid,text,text);
