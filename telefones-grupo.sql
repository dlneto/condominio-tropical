-- Condomínio Tropical — conferência de telefone do grupo de WhatsApp
-- Implantada em 21/12/2026, a pedido do Davi, como camada a mais de
-- segurança do autocadastro: o link secreto só é postado no grupo, então
-- quem se cadastra deveria ser alguém do grupo. Na hora do autocadastro,
-- o telefone informado é conferido contra a lista de telefones dos
-- participantes do grupo e o resultado fica gravado no cadastro pendente
-- para o administrador ver no dashboard ("✅ Telefone consta no grupo" ou
-- "⚠️ Telefone NÃO consta no grupo — confira antes de aprovar").
-- É ALERTA, não bloqueio: cadastro fora da lista continua entrando como
-- pendente (a lista veio de capturas e pode não ter todo mundo; a pessoa
-- pode informar outro número). Quem decide continua sendo o Davi.
-- O morador NÃO vê o resultado da conferência.
--
-- Este arquivo tem só a ESTRUTURA e as funções — nenhum telefone.
-- A carga dos telefones da planilha do grupo é feita à parte, direto no
-- banco, e o arquivo de carga (com dados pessoais) NÃO vai para o GitHub.
--
-- Como aplicar num banco que já existe: cole este arquivo inteiro no
-- SQL Editor do Supabase e execute uma vez. Depois execute a carga dos
-- telefones (arquivo privado, fora do repositório). É idempotente:
-- executar de novo não quebra nada.
-- Em instalação nova, o schema.sql já traz tudo isto; falta só a carga.

-- telefones dos participantes do grupo (só o número normalizado e a
-- casa da tag, quando houver; sem nomes). RLS ligado e nenhuma política
-- pública: só as funções security definer enxergam a tabela.
create table if not exists public.telefones_grupo (
  telefone_normalizado text primary key
    check (telefone_normalizado ~ '^[0-9]{10,15}$'),
  casa int references public.casas(numero),
  atualizado_em timestamptz not null default now()
);
alter table public.telefones_grupo enable row level security;

-- resultado da conferência gravado no cadastro (preenchido no
-- autocadastro; null = cadastro anterior à conferência ou manual)
alter table public.moradores
  add column if not exists telefone_no_grupo boolean;
alter table public.moradores
  add column if not exists telefone_grupo_casa int;

-- normaliza um telefone para comparação: só dígitos; tira o DDI 55
-- quando presente (12/13 dígitos viram DDD+número, 10/11 dígitos) e o
-- zero de tronco (0+DDD+número). Internacional fora do Brasil fica como
-- está (só dígitos, com o código do país).
create or replace function public.ct_normalizar_telefone(p_telefone text)
returns text language plpgsql immutable set search_path = public as $$
declare v text := regexp_replace(coalesce(p_telefone,''), '[^0-9]', '', 'g');
begin
  if v = '' then return null; end if;
  if char_length(v) in (12,13) and left(v,2) = '55' then
    v := substr(v,3);
  elsif char_length(v) in (11,12) and left(v,1) = '0' then
    v := substr(v,2);
  end if;
  return v;
end $$;

-- confere um telefone contra a lista do grupo. Retorna jsonb
-- {no_grupo: boolean, casa: int|null} (casa = tag no grupo, se houver).
-- Helper interno: não chamável de fora (revoke no fim do schema.sql;
-- aqui também, para o arquivo incremental valer sozinho).
create or replace function public.ct_conferir_telefone_grupo(p_telefone text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_norm text := public.ct_normalizar_telefone(p_telefone);
        v_casa int;
begin
  if v_norm is null then
    return jsonb_build_object('no_grupo', false, 'casa', null);
  end if;
  select casa into v_casa from public.telefones_grupo
   where telefone_normalizado = v_norm;
  if not found then
    return jsonb_build_object('no_grupo', false, 'casa', null);
  end if;
  return jsonb_build_object('no_grupo', true, 'casa', v_casa);
end $$;

revoke execute on function public.ct_normalizar_telefone(text)
  from public, anon, authenticated;
revoke execute on function public.ct_conferir_telefone_grupo(text)
  from public, anon, authenticated;

-- ------------------------------------------------------------ autocadastro
-- Mesma função de sempre (link secreto, honeypot, rate-limit, desafio,
-- validações), agora gravando também o resultado da conferência do
-- telefone no cadastro pendente. Não bloqueia nem muda erro nenhum.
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
  v_resposta text; v_conf jsonb;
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
  -- conferência do telefone contra o grupo (alerta p/ o admin, sem bloquear)
  v_conf := public.ct_conferir_telefone_grupo(p_telefone);
  insert into public.moradores
    (casa, nome, telefone, data_nascimento, responsavel_contrato,
     login, email, sal, senha_hash, ativo, precisa_trocar_senha, pendente,
     origem, aceite_lgpd_em, telefone_no_grupo, telefone_grupo_casa)
  values (p_casa, trim(p_nome), nullif(trim(coalesce(p_telefone,'')),''),
          p_data_nascimento, true, v_login, v_email, v_sal,
          public.ct_hash(v_sal, p_senha), false, false, true, 'autocadastro',
          now(), (v_conf->>'no_grupo')::boolean,
          (v_conf->>'casa')::int)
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

-- ------------------------------------------------------------- painel
-- ct_painel recriado igual ao schema.sql, com telefone_no_grupo e
-- telefone_grupo_casa incluídos SOMENTE na lista de pendentes (que só o
-- admin recebe). Morador nunca vê o resultado da conferência.
create or replace function public.ct_painel(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s record; v_casas jsonb;
begin
  select * into s from public.ct_exigir_login(p_token);
  perform public.ct_mural_limpar();
  select coalesce(jsonb_agg(casa_json order by numero), '[]'::jsonb) into v_casas
  from (
    select c.numero,
      jsonb_build_object(
        'numero', c.numero,
        'cadastrada', c.cadastrada,
        'moradores', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', m.id, 'nome', m.nome, 'telefone', m.telefone,
            'data_nascimento', m.data_nascimento,
            'responsavel_contrato', m.responsavel_contrato,
            'login', m.login, 'email', m.email, 'ativo', m.ativo,
            'precisa_trocar_senha', m.precisa_trocar_senha,
            'pendente', m.pendente, 'origem', m.origem,
            'criado_em', m.criado_em,
            'ultimo_acesso', m.ultimo_acesso) order by m.responsavel_contrato desc, m.nome)
          from public.moradores m where m.casa = c.numero
            and (s.tipo = 'admin' or not m.pendente)), '[]'::jsonb),
        'veiculos', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', v.id, 'placa', v.placa, 'modelo', v.modelo, 'cor', v.cor,
            'pendente', v.pendente)
            order by v.placa)
          from public.veiculos v where v.casa = c.numero
            and (s.tipo = 'admin' or not v.pendente)), '[]'::jsonb)
      ) as casa_json
    from public.casas c
    where s.tipo = 'admin' or c.numero = s.casa
  ) t;
  return jsonb_build_object(
    'tipo', s.tipo,
    'minha_casa', s.casa,
    'pendentes', case when s.tipo <> 'admin' then '[]'::jsonb else coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id, 'casa', m.casa, 'nome', m.nome, 'telefone', m.telefone,
        'data_nascimento', m.data_nascimento,
        'responsavel_contrato', m.responsavel_contrato, 'login', m.login,
        'email', m.email, 'aceite_lgpd_em', m.aceite_lgpd_em,
        'criado_em', m.criado_em,
        'telefone_no_grupo', m.telefone_no_grupo,
        'telefone_grupo_casa', m.telefone_grupo_casa,
        'veiculos', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', v.id, 'placa', v.placa, 'modelo', v.modelo, 'cor', v.cor)
            order by v.placa)
          from public.veiculos v where v.morador_id = m.id and v.pendente),
          '[]'::jsonb))
        order by m.criado_em)
      from public.moradores m where m.pendente), '[]'::jsonb) end,
    'casas', v_casas,
    'informacoes', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', i.id, 'titulo', i.titulo, 'texto', i.texto, 'fixada', i.fixada,
        'criado_em', i.criado_em, 'atualizado_em', i.atualizado_em)
        order by i.fixada desc, i.criado_em desc)
      from public.informacoes i), '[]'::jsonb),
    'ocorrencias', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', o.id, 'casa', o.casa, 'tipo', o.tipo, 'descricao', o.descricao,
        'acao', o.acao, 'responsavel', o.responsavel, 'status', o.status,
        'criada_por', o.criada_por, 'criado_em', o.criado_em,
        'atualizado_em', o.atualizado_em,
        'atualizacoes', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', a.id, 'texto', a.texto, 'autor', a.autor, 'criado_em', a.criado_em)
            order by a.criado_em)
          from public.ocorrencia_atualizacoes a where a.ocorrencia_id = o.id),
          '[]'::jsonb))
        order by o.criado_em desc)
      from public.ocorrencias o
      where s.tipo = 'admin' or o.casa = s.casa or o.casa is null), '[]'::jsonb),
    'mural', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id, 'titulo', p.titulo, 'texto', p.texto,
        'autor_nome', p.autor_nome, 'autor_tipo', p.autor_tipo, 'casa', p.casa,
        'meu', (s.tipo = 'morador' and p.autor_id = s.morador_id),
        'validade_dias', p.validade_dias, 'expira_em', p.expira_em,
        'criado_em', p.criado_em, 'atualizado_em', p.atualizado_em,
        'comentarios', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', c.id, 'texto', c.texto, 'autor_nome', c.autor_nome,
            'autor_tipo', c.autor_tipo, 'casa', c.casa,
            'meu', (s.tipo = 'morador' and c.autor_id = s.morador_id),
            'criado_em', c.criado_em, 'atualizado_em', c.atualizado_em)
            order by c.criado_em)
          from public.mural_comentarios c where c.post_id = p.id),
          '[]'::jsonb))
        order by p.criado_em desc)
      from public.mural_posts p), '[]'::jsonb)
  );
end $$;
