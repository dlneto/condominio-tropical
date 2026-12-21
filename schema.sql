-- Condomínio Tropical — administração de moradores (37 casas alugadas)
-- Rode este arquivo inteiro no SQL Editor do projeto Supabase
-- condominio-tropical. Pode rodar de novo sem duplicar (idempotente).
--
-- Modelo de acesso (sem Supabase Auth; mesmo padrão validado na Ceia):
--   * Nenhuma tabela é legível/gravável direto pelo público (RLS ligado,
--     sem políticas para anon). Tudo passa por funções RPC security definer.
--   * Login por usuário/senha guardados com hash SHA-256 + sal por usuário.
--   * Autocadastro pelo link: SOMENTE a pessoa responsável pelo contrato
--     da casa se autocadastra (uma conta de acesso por casa); ela escolhe
--     a casa livre, preenche os dados (e-mail obrigatório, para acesso e
--     recuperação de senha) e cria o próprio login/senha. O cadastro
--     entra PENDENTE (pendente = true, ativo = false) e só acessa depois
--     que o administrador aprova no dashboard. Casa já cadastrada ou com
--     cadastro aguardando liberação fica opaca e não selecionável — não
--     existe autocadastro de morador adicional.
--   * Depois de aprovada e logada, a responsável cadastra os DEMAIS
--     moradores da casa dentro do app (nome, telefone, data de
--     nascimento; sem login/senha — são só registros da casa) e gerencia
--     os carros da casa.
--   * "Esqueci a senha": token de redefinição com hash no banco,
--     validade curta e uso único. O link é enviado por e-mail pela Edge
--     Function supabase/functions/redefinir-senha (service_role só lá,
--     nunca no front/repo); alternativa imediata: o admin gera um código
--     de redefinição no dashboard e passa para a moradora.
--   * Cadastro criado pelo admin: senha inicial TROPICAL-MUDAR, com troca
--     obrigatória no primeiro acesso, e a conta só funciona depois que o
--     admin ativa o morador (ativo = true).
--   * Sessão: token aleatório guardado com hash, validade de 30 dias.
--   * Morador enxerga só a própria casa; admin enxerga e edita tudo.

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------- tabelas
create table if not exists public.casas (
  numero int primary key check (numero between 1 and 37),
  cadastrada boolean not null default false,
  atualizado_em timestamptz not null default now()
);
-- correção 20/12/2026: são 37 casas. Em banco já criado, troca o
-- check antigo pelo novo (1–37) de forma idempotente.
alter table public.casas drop constraint if exists casas_numero_check;
alter table public.casas
  add constraint casas_numero_check check (numero between 1 and 37);
insert into public.casas (numero)
  select generate_series(1, 37)
  on conflict (numero) do nothing;

create table if not exists public.moradores (
  id uuid primary key default gen_random_uuid(),
  casa int not null references public.casas(numero),
  nome text not null check (char_length(trim(nome)) between 2 and 120),
  telefone text check (telefone is null or char_length(telefone) between 8 and 20),
  data_nascimento date,
  responsavel_contrato boolean not null default false,
  login text unique,
  senha_hash text,
  sal text,
  ativo boolean not null default false,
  precisa_trocar_senha boolean not null default true,
  ultimo_acesso timestamptz,
  criado_em timestamptz not null default now()
);
-- autocadastro: pendente aguardando liberação do administrador
alter table public.moradores add column if not exists pendente boolean not null default false;
alter table public.moradores add column if not exists origem text not null default 'admin';
-- aceite das orientações de privacidade/LGPD no autocadastro (data/hora);
-- cadastro criado pelo admin fica null (origem = 'admin')
alter table public.moradores add column if not exists aceite_lgpd_em timestamptz;
-- e-mail da responsável (obrigatório no autocadastro; acesso e
-- recuperação de senha). Moradores adicionais não têm e-mail/login.
alter table public.moradores add column if not exists email text;
create unique index if not exists moradores_email_unico
  on public.moradores (lower(email)) where email is not null;
-- conferência do telefone contra a lista do grupo de WhatsApp
-- (21/12/2026): preenchida no autocadastro; null = cadastro anterior
-- à conferência ou manual. Alerta para o admin, nunca bloqueio.
alter table public.moradores
  add column if not exists telefone_no_grupo boolean;
alter table public.moradores
  add column if not exists telefone_grupo_casa int;

-- um único responsável pelo contrato por casa
create unique index if not exists moradores_um_responsavel_por_casa
  on public.moradores (casa) where responsavel_contrato;

create table if not exists public.veiculos (
  id uuid primary key default gen_random_uuid(),
  casa int not null references public.casas(numero),
  placa text not null check (char_length(trim(placa)) between 6 and 8),
  modelo text not null check (char_length(trim(modelo)) between 1 and 60),
  cor text not null check (char_length(trim(cor)) between 1 and 40),
  criado_em timestamptz not null default now(),
  unique (casa, placa)
);

-- carros informados no autocadastro ficam pendentes até a aprovação
alter table public.veiculos add column if not exists pendente boolean not null default false;
alter table public.veiculos add column if not exists morador_id uuid references public.moradores(id) on delete set null;

create table if not exists public.informacoes (
  id uuid primary key default gen_random_uuid(),
  titulo text not null check (char_length(trim(titulo)) between 2 and 160),
  texto text not null check (char_length(trim(texto)) between 1 and 4000),
  fixada boolean not null default false,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.ocorrencias (
  id uuid primary key default gen_random_uuid(),
  casa int references public.casas(numero),
  tipo text not null check (char_length(trim(tipo)) between 2 and 80),
  descricao text not null check (char_length(trim(descricao)) between 2 and 2000),
  acao text check (acao is null or char_length(acao) <= 2000),
  responsavel text check (responsavel is null or char_length(responsavel) <= 120),
  status text not null default 'Aberta'
    check (status in ('Aberta','Em andamento','Resolvida','Cancelada')),
  criada_por text,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.ocorrencia_atualizacoes (
  id uuid primary key default gen_random_uuid(),
  ocorrencia_id uuid not null references public.ocorrencias(id) on delete cascade,
  texto text not null check (char_length(trim(texto)) between 1 and 2000),
  autor text,
  criado_em timestamptz not null default now()
);

-- Mural: avisos de moradores/admin com validade de 1, 3, 7 ou 30 dias;
-- ao expirar, aviso e comentários são removidos automaticamente
-- (limpeza feita a cada leitura/escrita do mural e do painel).
create table if not exists public.mural_posts (
  id uuid primary key default gen_random_uuid(),
  autor_id uuid references public.moradores(id) on delete set null,
  autor_tipo text not null check (autor_tipo in ('admin','morador')),
  autor_nome text not null,
  casa int references public.casas(numero),
  titulo text not null check (char_length(trim(titulo)) between 2 and 160),
  texto text not null check (char_length(trim(texto)) between 1 and 4000),
  validade_dias int not null check (validade_dias in (1,3,7,30)),
  expira_em timestamptz not null,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.mural_comentarios (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.mural_posts(id) on delete cascade,
  autor_id uuid references public.moradores(id) on delete set null,
  autor_tipo text not null check (autor_tipo in ('admin','morador')),
  autor_nome text not null,
  casa int references public.casas(numero),
  texto text not null check (char_length(trim(texto)) between 1 and 2000),
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.admin (
  id int primary key check (id = 1),
  login text not null default 'admin',
  senha_hash text,
  sal text
);
insert into public.admin (id) values (1) on conflict (id) do nothing;

create table if not exists public.sessoes (
  token_hash text primary key,
  tipo text not null check (tipo in ('admin','morador')),
  morador_id uuid references public.moradores(id) on delete cascade,
  expira_em timestamptz not null default now() + interval '30 days',
  criado_em timestamptz not null default now()
);

-- tokens/códigos de redefinição de senha: só o hash fica no banco,
-- validade curta, uso único (usado_em preenchido ao confirmar).
create table if not exists public.redefinicoes_senha (
  id uuid primary key default gen_random_uuid(),
  morador_id uuid not null references public.moradores(id) on delete cascade,
  tipo text not null check (tipo in ('email','codigo')),
  token_hash text not null unique,
  expira_em timestamptz not null,
  usado_em timestamptz,
  criado_em timestamptz not null default now()
);

-- RLS ligado e nenhuma política: acesso direto do público = nenhum.
alter table public.casas enable row level security;
alter table public.moradores enable row level security;
alter table public.veiculos enable row level security;
alter table public.informacoes enable row level security;
alter table public.ocorrencias enable row level security;
alter table public.ocorrencia_atualizacoes enable row level security;
alter table public.mural_posts enable row level security;
alter table public.mural_comentarios enable row level security;
alter table public.admin enable row level security;
alter table public.sessoes enable row level security;
alter table public.redefinicoes_senha enable row level security;

-- ---------------------------------------------------------------- helpers
create or replace function public.ct_hash(p_sal text, p_senha text)
returns text language sql immutable as
$$ select encode(extensions.digest(p_sal || ':' || p_senha, 'sha256'), 'hex') $$;

create or replace function public.ct_sessao(p_token text)
returns table (tipo text, morador_id uuid, casa int)
language sql security definer set search_path = public as $$
  select s.tipo, s.morador_id, m.casa
  from public.sessoes s
  left join public.moradores m on m.id = s.morador_id
  where s.token_hash = encode(extensions.digest(coalesce(p_token,''), 'sha256'), 'hex')
    and s.expira_em > now()
$$;

create or replace function public.ct_exigir_admin(p_token text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.ct_sessao(p_token) where tipo = 'admin') then
    raise exception 'nao autorizado';
  end if;
end $$;

-- devolve (tipo, morador_id, casa) ou levanta erro
create or replace function public.ct_exigir_login(p_token text)
returns table (tipo text, morador_id uuid, casa int)
language plpgsql security definer set search_path = public as $$
begin
  return query select * from public.ct_sessao(p_token);
  if not found then raise exception 'nao autorizado'; end if;
end $$;

create or replace function public.ct_nova_sessao(p_tipo text, p_morador uuid)
returns text language plpgsql security definer set search_path = public as $$
declare v_token text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  insert into public.sessoes (token_hash, tipo, morador_id)
  values (encode(extensions.digest(v_token, 'sha256'), 'hex'), p_tipo, p_morador);
  return v_token;
end $$;

-- remove avisos do mural já expirados (comentários caem em cascata)
create or replace function public.ct_mural_limpar()
returns void language sql security definer set search_path = public as $$
  delete from public.mural_posts where expira_em <= now()
$$;

-- nome/casa de exibição de quem está logado
create or replace function public.ct_autor(p_tipo text, p_morador uuid)
returns table (nome text, casa int)
language sql security definer set search_path = public as $$
  select case when p_tipo = 'admin' then 'Administrador' else m.nome end,
         case when p_tipo = 'admin' then null else m.casa end
  from (select 1) x
  left join public.moradores m on m.id = p_morador
$$;

-- ------------------------------------------------------------------ login
-- estado inicial: admin ainda sem senha? (para a tela de primeira configuração)
create or replace function public.ct_estado()
returns jsonb language sql security definer set search_path = public as $$
  select jsonb_build_object(
    'admin_configurado', exists (select 1 from public.admin where senha_hash is not null))
$$;

-- primeira configuração: define a senha do admin (só funciona uma vez)
create or replace function public.ct_definir_senha_admin(p_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  if char_length(coalesce(p_senha,'')) < 8 then
    raise exception 'senha curta';
  end if;
  update public.admin
     set sal = v_sal, senha_hash = public.ct_hash(v_sal, p_senha)
   where id = 1 and senha_hash is null;
  if not found then raise exception 'admin ja configurado'; end if;
  return jsonb_build_object('token', public.ct_nova_sessao('admin', null), 'tipo', 'admin');
end $$;

create or replace function public.ct_login(p_login text, p_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_login text := lower(trim(coalesce(p_login,'')));
  r record;
begin
  -- admin
  select * into r from public.admin where login = v_login;
  if found and r.senha_hash is not null
     and r.senha_hash = public.ct_hash(r.sal, coalesce(p_senha,'')) then
    return jsonb_build_object('token', public.ct_nova_sessao('admin', null),
                              'tipo', 'admin', 'nome', 'Administrador');
  end if;
  -- morador (só conta ativada pelo admin)
  select * into r from public.moradores where login = v_login;
  if found and r.pendente and r.senha_hash is not null
     and r.senha_hash = public.ct_hash(r.sal, coalesce(p_senha,'')) then
    raise exception 'cadastro aguardando liberacao';
  end if;
  if found and r.ativo and r.senha_hash is not null
     and r.senha_hash = public.ct_hash(r.sal, coalesce(p_senha,'')) then
    update public.moradores set ultimo_acesso = now() where id = r.id;
    return jsonb_build_object('token', public.ct_nova_sessao('morador', r.id),
                              'tipo', 'morador', 'nome', r.nome, 'casa', r.casa,
                              'precisa_trocar_senha', r.precisa_trocar_senha);
  end if;
  raise exception 'nao autorizado';
end $$;

create or replace function public.ct_sair(p_token text)
returns void language sql security definer set search_path = public as $$
  delete from public.sessoes
   where token_hash = encode(extensions.digest(coalesce(p_token,''), 'sha256'), 'hex')
$$;

create or replace function public.ct_trocar_senha(p_token text, p_atual text, p_nova text)
returns void language plpgsql security definer set search_path = public as $$
declare
  s record; r record; v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  select * into s from public.ct_exigir_login(p_token);
  if char_length(coalesce(p_nova,'')) < 6 then raise exception 'senha curta'; end if;
  if p_nova = 'TROPICAL-MUDAR' then raise exception 'escolha outra senha'; end if;
  if s.tipo = 'admin' then
    select * into r from public.admin where id = 1;
    if r.senha_hash <> public.ct_hash(r.sal, coalesce(p_atual,'')) then
      raise exception 'nao autorizado'; end if;
    update public.admin set sal = v_sal,
      senha_hash = public.ct_hash(v_sal, p_nova) where id = 1;
  else
    select * into r from public.moradores where id = s.morador_id;
    if r.senha_hash <> public.ct_hash(r.sal, coalesce(p_atual,'')) then
      raise exception 'nao autorizado'; end if;
    update public.moradores set sal = v_sal,
      senha_hash = public.ct_hash(v_sal, p_nova),
      precisa_trocar_senha = false where id = s.morador_id;
  end if;
end $$;

-- admin troca a própria senha pelo dashboard (pedido do Davi em
-- 2026-12-20): exige sessão de admin E a senha atual; mínimo de 8
-- caracteres. As sessões de admin ficam na tabela sessoes
-- (tipo = 'admin'), então as outras sessões de admin são encerradas
-- e só a sessão atual continua valendo.
create or replace function public.ct_trocar_senha_admin(
  p_token text, p_senha_atual text, p_nova_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r record;
  v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
  v_encerradas int;
begin
  perform public.ct_exigir_admin(p_token);
  if char_length(coalesce(p_nova_senha,'')) < 8 then
    raise exception 'senha curta'; end if;
  if p_nova_senha = 'TROPICAL-MUDAR' then
    raise exception 'escolha outra senha'; end if;
  select * into r from public.admin where id = 1;
  if r.senha_hash is null
     or r.senha_hash <> public.ct_hash(r.sal, coalesce(p_senha_atual,'')) then
    raise exception 'senha atual nao confere'; end if;
  update public.admin set sal = v_sal,
    senha_hash = public.ct_hash(v_sal, p_nova_senha) where id = 1;
  delete from public.sessoes
   where tipo = 'admin'
     and token_hash <> encode(extensions.digest(coalesce(p_token,''), 'sha256'), 'hex');
  get diagnostics v_encerradas = row_count;
  return jsonb_build_object('ok', true, 'sessoes_encerradas', v_encerradas);
end $$;

-- ------------------------------------------------------------- leitura
-- painel completo (admin) ou só a própria casa (morador)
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

-- ------------------------------------------------------------- escrita admin
-- remove a assinatura antiga (sem e-mail), se existir
drop function if exists public.ct_salvar_morador(text,uuid,int,text,text,date,boolean,text,boolean);
-- Admin cadastra/edita moradores. Uma conta de acesso por casa: login
-- só para a responsável pelo contrato; demais moradores são registros
-- sem login/senha/e-mail.
create or replace function public.ct_salvar_morador(
  p_token text, p_id uuid, p_casa int, p_nome text, p_telefone text,
  p_data_nascimento date, p_responsavel boolean, p_login text, p_ativo boolean,
  p_email text)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_id uuid; v_login text := nullif(lower(trim(coalesce(p_login,''))), '');
  v_email text := nullif(lower(trim(coalesce(p_email,''))), '');
  v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  perform public.ct_exigir_admin(p_token);
  if v_login is not null and not coalesce(p_responsavel,false) then
    raise exception 'conta so para responsavel'; end if;
  if v_email is not null and v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'email invalido'; end if;
  if v_login is not null and exists (select 1 from public.moradores
       where casa = p_casa and login is not null
         and (p_id is null or id <> p_id)) then
    raise exception 'casa ja tem conta'; end if;
  if p_responsavel then
    update public.moradores set responsavel_contrato = false
     where casa = p_casa and (p_id is null or id <> p_id);
  end if;
  if p_id is null then
    insert into public.moradores
      (casa, nome, telefone, data_nascimento, responsavel_contrato,
       login, email, sal, senha_hash, ativo, precisa_trocar_senha, pendente, origem)
    values (p_casa, trim(p_nome), nullif(trim(coalesce(p_telefone,'')),''),
            p_data_nascimento, coalesce(p_responsavel,false), v_login,
            case when v_login is null then null else v_email end,
            case when v_login is null then null else v_sal end,
            case when v_login is null then null
                 else public.ct_hash(v_sal, 'TROPICAL-MUDAR') end,
            case when v_login is null then false else coalesce(p_ativo,false) end,
            v_login is not null, false, 'admin')
    returning id into v_id;
  else
    update public.moradores set
      casa = p_casa, nome = trim(p_nome),
      telefone = nullif(trim(coalesce(p_telefone,'')),''),
      data_nascimento = p_data_nascimento,
      responsavel_contrato = coalesce(p_responsavel,false),
      login = v_login,
      email = case when v_login is null then null else v_email end,
      ativo = case when v_login is null then false else coalesce(p_ativo,false) end,
      senha_hash = case when v_login is null then null else senha_hash end,
      sal = case when v_login is null then null else sal end,
      precisa_trocar_senha = case when v_login is null then false
                                   else precisa_trocar_senha end,
      pendente = pendente and not coalesce(p_ativo,false)
     where id = p_id
    returning id into v_id;
    if v_id is null then raise exception 'morador nao encontrado'; end if;
  end if;
  update public.casas set cadastrada = true, atualizado_em = now()
   where numero = p_casa;
  return v_id;
end $$;

-- admin redefine a senha do morador para a inicial (volta a exigir troca)
create or replace function public.ct_redefinir_senha_morador(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  perform public.ct_exigir_admin(p_token);
  update public.moradores set sal = v_sal,
    senha_hash = public.ct_hash(v_sal, 'TROPICAL-MUDAR'),
    precisa_trocar_senha = true where id = p_id and login is not null;
  if not found then raise exception 'morador sem login'; end if;
  delete from public.sessoes where morador_id = p_id;
end $$;

-- admin define uma nova senha para a moradora direto pelo dashboard
-- (pedido do Davi em 2026-12-20): mínimo de 8 caracteres, novo
-- sal/hash, sessões e códigos/tokens de redefinição dela são apagados
-- (força novo login) e a troca é exigida no próximo acesso, porque a
-- senha definida pelo admin é temporária. O fluxo de código de
-- redefinição (ct_gerar_codigo_redefinicao) continua existindo.
create or replace function public.ct_definir_senha_morador(
  p_token text, p_id uuid, p_nova_senha text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r record;
  v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  perform public.ct_exigir_admin(p_token);
  if char_length(coalesce(p_nova_senha,'')) < 8 then
    raise exception 'senha curta'; end if;
  if p_nova_senha = 'TROPICAL-MUDAR' then
    raise exception 'escolha outra senha'; end if;
  update public.moradores set sal = v_sal,
    senha_hash = public.ct_hash(v_sal, p_nova_senha),
    precisa_trocar_senha = true
   where id = p_id and login is not null
  returning nome, casa, login into r;
  if not found then raise exception 'morador sem login'; end if;
  delete from public.sessoes where morador_id = p_id;
  delete from public.redefinicoes_senha where morador_id = p_id;
  return jsonb_build_object('ok', true, 'nome', r.nome,
                            'casa', r.casa, 'login', r.login);
end $$;

create or replace function public.ct_excluir_morador(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_casa int;
begin
  perform public.ct_exigir_admin(p_token);
  delete from public.veiculos where morador_id = p_id and pendente;
  delete from public.moradores where id = p_id returning casa into v_casa;
  if v_casa is not null and not exists
       (select 1 from public.moradores where casa = v_casa) then
    update public.casas set cadastrada = false, atualizado_em = now()
     where numero = v_casa;
  end if;
end $$;

-- ------------------------------------------------- escrita admin ou morador
-- veículo: admin em qualquer casa; morador só na própria
create or replace function public.ct_salvar_veiculo(
  p_token text, p_id uuid, p_casa int, p_placa text, p_modelo text, p_cor text)
returns uuid language plpgsql security definer set search_path = public as $$
declare s record; v_id uuid;
  v_placa text := upper(regexp_replace(coalesce(p_placa,''), '[^A-Za-z0-9]', '', 'g'));
begin
  select * into s from public.ct_exigir_login(p_token);
  if s.tipo <> 'admin' and s.casa <> p_casa then
    raise exception 'nao autorizado'; end if;
  if p_id is null then
    insert into public.veiculos (casa, placa, modelo, cor)
    values (p_casa, v_placa, trim(p_modelo), trim(p_cor))
    returning id into v_id;
  else
    update public.veiculos set placa = v_placa, modelo = trim(p_modelo),
      cor = trim(p_cor)
     where id = p_id and casa = p_casa
    returning id into v_id;
    if v_id is null then raise exception 'veiculo nao encontrado'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.ct_excluir_veiculo(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from public.ct_exigir_login(p_token);
  delete from public.veiculos
   where id = p_id and (s.tipo = 'admin' or casa = s.casa);
end $$;

create or replace function public.ct_salvar_informacao(
  p_token text, p_id uuid, p_titulo text, p_texto text, p_fixada boolean)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  perform public.ct_exigir_admin(p_token);
  if p_id is null then
    insert into public.informacoes (titulo, texto, fixada)
    values (trim(p_titulo), trim(p_texto), coalesce(p_fixada,false))
    returning id into v_id;
  else
    update public.informacoes set titulo = trim(p_titulo), texto = trim(p_texto),
      fixada = coalesce(p_fixada,false), atualizado_em = now()
     where id = p_id returning id into v_id;
    if v_id is null then raise exception 'informacao nao encontrada'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.ct_excluir_informacao(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.ct_exigir_admin(p_token);
  delete from public.informacoes where id = p_id;
end $$;

-- ocorrência: morador abre para a própria casa; admin abre/edita qualquer uma
create or replace function public.ct_salvar_ocorrencia(
  p_token text, p_id uuid, p_casa int, p_tipo text, p_descricao text,
  p_acao text, p_responsavel text, p_status text)
returns uuid language plpgsql security definer set search_path = public as $$
declare s record; v_id uuid; v_autor text;
begin
  select * into s from public.ct_exigir_login(p_token);
  if s.tipo = 'admin' then
    v_autor := 'Administrador';
    if p_id is null then
      insert into public.ocorrencias
        (casa, tipo, descricao, acao, responsavel, status, criada_por)
      values (p_casa, trim(p_tipo), trim(p_descricao),
              nullif(trim(coalesce(p_acao,'')),''),
              nullif(trim(coalesce(p_responsavel,'')),''),
              coalesce(nullif(p_status,''),'Aberta'), v_autor)
      returning id into v_id;
    else
      update public.ocorrencias set casa = p_casa, tipo = trim(p_tipo),
        descricao = trim(p_descricao),
        acao = nullif(trim(coalesce(p_acao,'')),''),
        responsavel = nullif(trim(coalesce(p_responsavel,'')),''),
        status = coalesce(nullif(p_status,''), status),
        atualizado_em = now()
       where id = p_id returning id into v_id;
      if v_id is null then raise exception 'ocorrencia nao encontrada'; end if;
    end if;
  else
    if p_id is not null then raise exception 'nao autorizado'; end if;
    select nome into v_autor from public.moradores where id = s.morador_id;
    insert into public.ocorrencias (casa, tipo, descricao, status, criada_por)
    values (s.casa, trim(p_tipo), trim(p_descricao), 'Aberta',
            v_autor || ' (casa ' || s.casa || ')')
    returning id into v_id;
  end if;
  return v_id;
end $$;

create or replace function public.ct_excluir_ocorrencia(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public.ct_exigir_admin(p_token);
  delete from public.ocorrencias where id = p_id;
end $$;

create or replace function public.ct_adicionar_atualizacao(
  p_token text, p_ocorrencia uuid, p_texto text)
returns uuid language plpgsql security definer set search_path = public as $$
declare s record; v_id uuid; v_autor text; v_casa int;
begin
  select * into s from public.ct_exigir_login(p_token);
  select casa into v_casa from public.ocorrencias where id = p_ocorrencia;
  if not found then raise exception 'ocorrencia nao encontrada'; end if;
  if s.tipo <> 'admin' and v_casa is distinct from s.casa then
    raise exception 'nao autorizado'; end if;
  if s.tipo = 'admin' then v_autor := 'Administrador';
  else select nome || ' (casa ' || s.casa || ')' into v_autor
         from public.moradores where id = s.morador_id; end if;
  insert into public.ocorrencia_atualizacoes (ocorrencia_id, texto, autor)
  values (p_ocorrencia, trim(p_texto), v_autor) returning id into v_id;
  update public.ocorrencias set atualizado_em = now() where id = p_ocorrencia;
  return v_id;
end $$;

-- ------------------------------------------------------------- mural
-- aviso: qualquer logado publica; editar/excluir só o autor ou o admin.
-- Trocar a validade na edição conta o novo prazo a partir de agora;
-- manter a mesma validade preserva o prazo original.
create or replace function public.ct_salvar_mural_post(
  p_token text, p_id uuid, p_titulo text, p_texto text, p_validade_dias int)
returns uuid language plpgsql security definer set search_path = public as $$
declare s record; a record; v_id uuid; v_antiga int;
begin
  select * into s from public.ct_exigir_login(p_token);
  perform public.ct_mural_limpar();
  if p_validade_dias not in (1,3,7,30) then
    raise exception 'validade invalida'; end if;
  if p_id is null then
    select * into a from public.ct_autor(s.tipo, s.morador_id);
    insert into public.mural_posts
      (autor_id, autor_tipo, autor_nome, casa, titulo, texto,
       validade_dias, expira_em)
    values (s.morador_id, s.tipo, a.nome, a.casa, trim(p_titulo),
            trim(p_texto), p_validade_dias,
            now() + make_interval(days => p_validade_dias))
    returning id into v_id;
  else
    select validade_dias into v_antiga from public.mural_posts
     where id = p_id
       and (s.tipo = 'admin' or autor_id = s.morador_id);
    if not found then raise exception 'nao autorizado'; end if;
    update public.mural_posts set
      titulo = trim(p_titulo), texto = trim(p_texto),
      validade_dias = p_validade_dias,
      expira_em = case when p_validade_dias <> v_antiga
                    then now() + make_interval(days => p_validade_dias)
                    else expira_em end,
      atualizado_em = now()
     where id = p_id
    returning id into v_id;
  end if;
  return v_id;
end $$;

create or replace function public.ct_excluir_mural_post(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from public.ct_exigir_login(p_token);
  delete from public.mural_posts
   where id = p_id and (s.tipo = 'admin' or autor_id = s.morador_id);
  if not found then raise exception 'nao autorizado'; end if;
end $$;

create or replace function public.ct_salvar_mural_comentario(
  p_token text, p_id uuid, p_post uuid, p_texto text)
returns uuid language plpgsql security definer set search_path = public as $$
declare s record; a record; v_id uuid;
begin
  select * into s from public.ct_exigir_login(p_token);
  perform public.ct_mural_limpar();
  if p_id is null then
    if not exists (select 1 from public.mural_posts where id = p_post) then
      raise exception 'aviso nao encontrado'; end if;
    select * into a from public.ct_autor(s.tipo, s.morador_id);
    insert into public.mural_comentarios
      (post_id, autor_id, autor_tipo, autor_nome, casa, texto)
    values (p_post, s.morador_id, s.tipo, a.nome, a.casa, trim(p_texto))
    returning id into v_id;
  else
    update public.mural_comentarios set texto = trim(p_texto),
      atualizado_em = now()
     where id = p_id and (s.tipo = 'admin' or autor_id = s.morador_id)
    returning id into v_id;
    if v_id is null then raise exception 'nao autorizado'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.ct_excluir_mural_comentario(
  p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from public.ct_exigir_login(p_token);
  delete from public.mural_comentarios
   where id = p_id and (s.tipo = 'admin' or autor_id = s.morador_id);
  if not found then raise exception 'nao autorizado'; end if;
end $$;


-- --------------------------------------- moradores da casa (responsável)
-- Só a responsável pelo contrato, já aprovada e logada, cadastra/edita/
-- exclui os demais moradores da própria casa (sem login/senha/e-mail).
create or replace function public.ct_salvar_morador_casa(
  p_token text, p_id uuid, p_nome text, p_telefone text,
  p_data_nascimento date)
returns uuid language plpgsql security definer set search_path = public as $$
declare s record; v_id uuid;
  v_telefone text := nullif(trim(coalesce(p_telefone,'')),'');
begin
  select * into s from public.ct_exigir_login(p_token);
  if s.tipo <> 'morador' or not exists (select 1 from public.moradores
       where id = s.morador_id and responsavel_contrato and ativo
         and not pendente) then
    raise exception 'nao autorizado'; end if;
  if char_length(trim(coalesce(p_nome,''))) < 2 then
    raise exception 'nome invalido'; end if;
  if v_telefone is not null and char_length(v_telefone) not between 8 and 20 then
    raise exception 'telefone invalido'; end if;
  if p_id is null then
    insert into public.moradores
      (casa, nome, telefone, data_nascimento, responsavel_contrato,
       login, email, sal, senha_hash, ativo, precisa_trocar_senha,
       pendente, origem)
    values (s.casa, trim(p_nome), v_telefone, p_data_nascimento, false,
            null, null, null, null, false, false, false, 'responsavel')
    returning id into v_id;
  else
    update public.moradores set nome = trim(p_nome), telefone = v_telefone,
      data_nascimento = p_data_nascimento
     where id = p_id and casa = s.casa and login is null
       and not responsavel_contrato and not pendente
    returning id into v_id;
    if v_id is null then raise exception 'morador nao encontrado'; end if;
  end if;
  return v_id;
end $$;

create or replace function public.ct_excluir_morador_casa(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare s record;
begin
  select * into s from public.ct_exigir_login(p_token);
  if s.tipo <> 'morador' or not exists (select 1 from public.moradores
       where id = s.morador_id and responsavel_contrato and ativo
         and not pendente) then
    raise exception 'nao autorizado'; end if;
  delete from public.moradores
   where id = p_id and casa = s.casa and login is null
     and not responsavel_contrato and not pendente;
  if not found then raise exception 'morador nao encontrado'; end if;
end $$;

-- ------------------------------------------------- esqueci a senha
-- Cria o token de redefinição por e-mail e devolve (nome, email, token)
-- SOMENTE para a Edge Function (grant só service_role; ver permissões).
-- A página nunca recebe o token: a resposta ao usuário é sempre genérica
-- ("se o e-mail estiver cadastrado, enviamos as instruções").
create or replace function public.ct_criar_token_redefinicao(p_email text)
returns table (nome text, email text, token text)
language plpgsql security definer set search_path = public as $$
declare r record; v_token text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  delete from public.redefinicoes_senha where expira_em <= now();
  select m.* into r from public.moradores m
   where lower(m.email) = lower(trim(coalesce(p_email,'')))
     and m.login is not null and m.ativo and not m.pendente;
  if not found then return; end if;
  update public.redefinicoes_senha set usado_em = now()
   where morador_id = r.id and usado_em is null;
  insert into public.redefinicoes_senha (morador_id, tipo, token_hash, expira_em)
  values (r.id, 'email',
          encode(extensions.digest(v_token, 'sha256'), 'hex'),
          now() + interval '1 hour');
  return query select r.nome, r.email, v_token;
end $$;

-- Alternativa imediata: admin gera um código de redefinição (validade
-- 24h, uso único) e passa para a moradora. Devolve o código uma vez.
create or replace function public.ct_gerar_codigo_redefinicao(
  p_token text, p_id uuid)
returns text language plpgsql security definer set search_path = public as $$
declare
  v_alfabeto text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  v_codigo text := ''; v_bytes bytea := extensions.gen_random_bytes(10);
  i int;
begin
  perform public.ct_exigir_admin(p_token);
  if not exists (select 1 from public.moradores
                  where id = p_id and login is not null) then
    raise exception 'morador sem login'; end if;
  for i in 0..9 loop
    v_codigo := v_codigo || substr(v_alfabeto,
      1 + (get_byte(v_bytes, i) % length(v_alfabeto)), 1);
  end loop;
  update public.redefinicoes_senha set usado_em = now()
   where morador_id = p_id and usado_em is null;
  insert into public.redefinicoes_senha (morador_id, tipo, token_hash, expira_em)
  values (p_id, 'codigo',
          encode(extensions.digest(v_codigo, 'sha256'), 'hex'),
          now() + interval '24 hours');
  return v_codigo;
end $$;

-- Confirma a redefinição pelo link do e-mail (token de uso único).
create or replace function public.ct_confirmar_redefinicao(
  p_token text, p_nova_senha text)
returns void language plpgsql security definer set search_path = public as $$
declare r record; v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  if char_length(coalesce(p_nova_senha,'')) < 6
     or p_nova_senha = 'TROPICAL-MUDAR' then
    raise exception 'senha curta'; end if;
  select * into r from public.redefinicoes_senha
   where token_hash = encode(extensions.digest(coalesce(p_token,''), 'sha256'), 'hex')
     and tipo = 'email' and usado_em is null and expira_em > now();
  if not found then raise exception 'link invalido ou expirado'; end if;
  update public.moradores set sal = v_sal,
    senha_hash = public.ct_hash(v_sal, p_nova_senha),
    precisa_trocar_senha = false where id = r.morador_id;
  update public.redefinicoes_senha set usado_em = now()
   where morador_id = r.morador_id and usado_em is null;
  delete from public.sessoes where morador_id = r.morador_id;
end $$;

-- Confirma a redefinição pelo código do administrador (login ou e-mail
-- + código de uso único).
create or replace function public.ct_confirmar_redefinicao_codigo(
  p_identificador text, p_codigo text, p_nova_senha text)
returns void language plpgsql security definer set search_path = public as $$
declare
  r record; m record;
  v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
  v_codigo text := upper(regexp_replace(coalesce(p_codigo,''), '[^A-Za-z0-9]', '', 'g'));
begin
  if char_length(coalesce(p_nova_senha,'')) < 6
     or p_nova_senha = 'TROPICAL-MUDAR' then
    raise exception 'senha curta'; end if;
  select * into m from public.moradores
   where login is not null and ativo and not pendente
     and (login = lower(trim(coalesce(p_identificador,'')))
          or lower(email) = lower(trim(coalesce(p_identificador,''))));
  if not found then raise exception 'codigo invalido ou expirado'; end if;
  select * into r from public.redefinicoes_senha
   where morador_id = m.id and tipo = 'codigo' and usado_em is null
     and expira_em > now()
     and token_hash = encode(extensions.digest(v_codigo, 'sha256'), 'hex');
  if not found then raise exception 'codigo invalido ou expirado'; end if;
  update public.moradores set sal = v_sal,
    senha_hash = public.ct_hash(v_sal, p_nova_senha),
    precisa_trocar_senha = false where id = m.id;
  update public.redefinicoes_senha set usado_em = now()
   where morador_id = m.id and usado_em is null;
  delete from public.sessoes where morador_id = m.id;
end $$;

-- ------------------------------------------------------------- autocadastro
-- remove assinaturas antigas do autocadastro (sem LGPD; com modo
-- adicional/responsável sim-não), se existirem
drop function if exists public.ct_autocadastro(int,text,text,text,date,boolean,text,text,jsonb);
drop function if exists public.ct_autocadastro(int,text,text,text,date,boolean,text,text,jsonb,boolean);
-- assinatura com captcha mas sem convite do grupo (antes de 21/12/2026)
drop function if exists public.ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean,uuid,text,text);
-- estado público das casas para o seletor do autocadastro (sem dados pessoais):
-- livre | pendente (aguardando liberação) | ocupada (já cadastrada)
create or replace function public.ct_casas_publicas()
returns jsonb language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'numero', c.numero,
    'status', case
      when c.cadastrada or exists (select 1 from public.moradores m
             where m.casa = c.numero
               and (m.ativo or m.responsavel_contrato or m.login is not null))
        then 'ocupada'
      when exists (select 1 from public.moradores m
             where m.casa = c.numero and m.pendente) then 'pendente'
      else 'livre' end) order by c.numero), '[]'::jsonb)
  from public.casas c
$$;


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

-- --------------------------------------- telefones do grupo (WhatsApp)
-- Camada a mais de segurança (21/12/2026): o link secreto só é postado
-- no grupo, então quem se cadastra deveria ser alguém do grupo. O
-- telefone do autocadastro é conferido contra esta lista e o resultado
-- fica no cadastro pendente para o admin ver no dashboard. É ALERTA,
-- não bloqueio, e o morador não vê o resultado. Só número normalizado
-- e casa da tag (sem nomes); RLS ligado, nenhuma política pública.
-- A carga dos telefones é feita à parte, direto no banco: nenhum
-- telefone fica neste arquivo nem no repositório.
create table if not exists public.telefones_grupo (
  telefone_normalizado text primary key
    check (telefone_normalizado ~ '^[0-9]{10,15}$'),
  casa int references public.casas(numero),
  atualizado_em timestamptz not null default now()
);
alter table public.telefones_grupo enable row level security;

-- normaliza para comparação: só dígitos; tira DDI 55 (12/13 dígitos
-- viram DDD+número) e zero de tronco. Internacional fica como está.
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

-- confere um telefone contra a lista do grupo:
-- {no_grupo: boolean, casa: int|null} (casa = tag no grupo, se houver)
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

-- Autocadastro pelo link: SOMENTE a responsável pelo contrato da casa
-- (responsavel_contrato = true sempre; uma conta por casa). Casa já
-- cadastrada ou com cadastro aguardando liberação é recusada.
-- E-mail obrigatório e único (acesso e recuperação de senha).
-- p_veiculos: jsonb array de {placa, modelo, cor} (opcional, até 5).
-- p_convite: código do link secreto do grupo, validado antes de tudo.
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

-- admin aprova um autocadastro pendente (libera conta, carros e a casa)
create or replace function public.ct_aprovar_cadastro(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_casa int;
begin
  perform public.ct_exigir_admin(p_token);
  update public.moradores set pendente = false, ativo = true
   where id = p_id and pendente returning casa into v_casa;
  if v_casa is null then raise exception 'cadastro pendente nao encontrado'; end if;
  update public.veiculos set pendente = false where morador_id = p_id;
  update public.casas set cadastrada = true, atualizado_em = now()
   where numero = v_casa;
end $$;

-- admin recusa: apaga o cadastro pendente e os carros dele, liberando a casa
create or replace function public.ct_recusar_cadastro(p_token text, p_id uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_casa int;
begin
  perform public.ct_exigir_admin(p_token);
  delete from public.veiculos where morador_id = p_id and pendente;
  delete from public.moradores where id = p_id and pendente
    returning casa into v_casa;
  if v_casa is null then raise exception 'cadastro pendente nao encontrado'; end if;
  if not exists (select 1 from public.moradores where casa = v_casa) then
    update public.casas set cadastrada = false, atualizado_em = now()
     where numero = v_casa;
  end if;
end $$;

-- admin reseta uma casa de uma vez: apaga veículos, moradores
-- (responsável, demais moradores e cadastro pendente), sessões e
-- códigos/tokens de redefinição ligados a eles, e libera a casa para
-- novo cadastro. Avisos do Mural, comentários e ocorrências são
-- mantidos como histórico do condomínio: mural_posts/mural_comentarios
-- têm autor_id com on delete set null (nome e casa já ficam gravados
-- no próprio aviso/comentário) e ocorrencias não referencia morador.
-- Idempotente: resetar casa já livre apenas confirma o estado.
create or replace function public.ct_resetar_casa(p_token text, p_casa int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_cadastrada boolean;
  v_moradores int;
  v_veiculos int;
  v_sessoes int;
  v_codigos int;
begin
  perform public.ct_exigir_admin(p_token);
  if p_casa is null or p_casa not between 1 and 37 then
    raise exception 'casa invalida';
  end if;
  select cadastrada into v_cadastrada
    from public.casas
   where numero = p_casa
     for update;
  if not found then raise exception 'casa nao encontrada'; end if;

  select count(*) into v_moradores
    from public.moradores where casa = p_casa;
  select count(*) into v_veiculos
    from public.veiculos where casa = p_casa;
  select count(*) into v_sessoes
    from public.sessoes s
    join public.moradores m on m.id = s.morador_id
   where m.casa = p_casa;
  select count(*) into v_codigos
    from public.redefinicoes_senha r
    join public.moradores m on m.id = r.morador_id
   where m.casa = p_casa;

  delete from public.veiculos where casa = p_casa;
  delete from public.sessoes
   where morador_id in (select id from public.moradores where casa = p_casa);
  delete from public.redefinicoes_senha
   where morador_id in (select id from public.moradores where casa = p_casa);
  delete from public.moradores where casa = p_casa;
  update public.casas
     set cadastrada = false, atualizado_em = now()
   where numero = p_casa;

  return jsonb_build_object(
    'ok', true,
    'casa', p_casa,
    'ja_estava_livre', not v_cadastrada and v_moradores = 0 and v_veiculos = 0,
    'moradores_excluidos', v_moradores,
    'veiculos_excluidos', v_veiculos,
    'sessoes_excluidas', v_sessoes,
    'codigos_excluidos', v_codigos);
end $$;

-- ------------------------------------------------------------- permissões
-- helpers internos não são chamáveis de fora
revoke execute on function public.ct_hash(text,text) from public, anon, authenticated;
revoke execute on function public.ct_sessao(text) from public, anon, authenticated;
revoke execute on function public.ct_exigir_admin(text) from public, anon, authenticated;
revoke execute on function public.ct_exigir_login(text) from public, anon, authenticated;
revoke execute on function public.ct_nova_sessao(text,uuid) from public, anon, authenticated;
revoke execute on function public.ct_mural_limpar() from public, anon, authenticated;
revoke execute on function public.ct_autor(text,uuid) from public, anon, authenticated;
revoke execute on function public.ct_proteger_autocadastro(text,text) from public, anon, authenticated;
revoke execute on function public.ct_normalizar_telefone(text) from public, anon, authenticated;
revoke execute on function public.ct_conferir_telefone_grupo(text) from public, anon, authenticated;
-- token de redefinição por e-mail: só a Edge Function (service_role)
revoke execute on function public.ct_criar_token_redefinicao(text)
  from public, anon, authenticated;
grant execute on function public.ct_criar_token_redefinicao(text) to service_role;

-- RPCs da página: só a chave pública (anon) chama; a autorização é interna
do $$
declare f text;
begin
  foreach f in array array[
    'ct_estado()',
    'ct_casas_publicas()',
    'ct_novo_desafio()',
    'ct_validar_convite(text)',
    'ct_gerar_convite(text)',
    'ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean,uuid,text,text,text)',
    'ct_aprovar_cadastro(text,uuid)',
    'ct_recusar_cadastro(text,uuid)',
    'ct_resetar_casa(text,int)',
    'ct_definir_senha_admin(text)',
    'ct_login(text,text)',
    'ct_sair(text)',
    'ct_trocar_senha(text,text,text)',
    'ct_trocar_senha_admin(text,text,text)',
    'ct_definir_senha_morador(text,uuid,text)',
    'ct_painel(text)',
    'ct_salvar_morador(text,uuid,int,text,text,date,boolean,text,boolean,text)',
    'ct_salvar_morador_casa(text,uuid,text,text,date)',
    'ct_excluir_morador_casa(text,uuid)',
    'ct_gerar_codigo_redefinicao(text,uuid)',
    'ct_confirmar_redefinicao(text,text)',
    'ct_confirmar_redefinicao_codigo(text,text,text)',
    'ct_redefinir_senha_morador(text,uuid)',
    'ct_excluir_morador(text,uuid)',
    'ct_salvar_veiculo(text,uuid,int,text,text,text)',
    'ct_excluir_veiculo(text,uuid)',
    'ct_salvar_informacao(text,uuid,text,text,boolean)',
    'ct_excluir_informacao(text,uuid)',
    'ct_salvar_ocorrencia(text,uuid,int,text,text,text,text,text)',
    'ct_excluir_ocorrencia(text,uuid)',
    'ct_adicionar_atualizacao(text,uuid,text)',
    'ct_salvar_mural_post(text,uuid,text,text,int)',
    'ct_excluir_mural_post(text,uuid)',
    'ct_salvar_mural_comentario(text,uuid,uuid,text)',
    'ct_excluir_mural_comentario(text,uuid)'
  ] loop
    execute format('revoke execute on function public.%s from public, authenticated', f);
    execute format('grant execute on function public.%s to anon', f);
  end loop;
end $$;
