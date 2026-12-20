-- Condomínio Tropical — administração de moradores (34 casas alugadas)
-- Rode este arquivo inteiro no SQL Editor do projeto Supabase
-- condominio-tropical. Pode rodar de novo sem duplicar (idempotente).
--
-- Modelo de acesso (sem Supabase Auth; mesmo padrão validado na Ceia):
--   * Nenhuma tabela é legível/gravável direto pelo público (RLS ligado,
--     sem políticas para anon). Tudo passa por funções RPC security definer.
--   * Login por usuário/senha guardados com hash SHA-256 + sal por usuário.
--   * Autocadastro pelo link: a pessoa escolhe a casa, preenche os dados
--     e cria o próprio login/senha; o cadastro entra PENDENTE
--     (pendente = true, ativo = false) e só acessa depois que o
--     administrador aprova no dashboard. Casa livre = casa + primeiro
--     morador; casa já cadastrada fica opaca no seletor principal, mas
--     existe a opção "minha casa já está cadastrada" para entrar como
--     morador adicional (também pendente de aprovação).
--   * Cadastro criado pelo admin: senha inicial TROPICAL-MUDAR, com troca
--     obrigatória no primeiro acesso, e a conta só funciona depois que o
--     admin ativa o morador (ativo = true).
--   * Sessão: token aleatório guardado com hash, validade de 30 dias.
--   * Morador enxerga só a própria casa; admin enxerga e edita tudo.

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------- tabelas
create table if not exists public.casas (
  numero int primary key check (numero between 1 and 34),
  cadastrada boolean not null default false,
  atualizado_em timestamptz not null default now()
);
insert into public.casas (numero)
  select generate_series(1, 34)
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
            'login', m.login, 'ativo', m.ativo,
            'precisa_trocar_senha', m.precisa_trocar_senha,
            'pendente', m.pendente, 'origem', m.origem,
            'criado_em', m.criado_em,
            'ultimo_acesso', m.ultimo_acesso) order by m.responsavel_contrato desc, m.nome)
          from public.moradores m where m.casa = c.numero
            and (s.tipo = 'admin' or m.ativo)), '[]'::jsonb),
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
        'aceite_lgpd_em', m.aceite_lgpd_em,
        'criado_em', m.criado_em,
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
create or replace function public.ct_salvar_morador(
  p_token text, p_id uuid, p_casa int, p_nome text, p_telefone text,
  p_data_nascimento date, p_responsavel boolean, p_login text, p_ativo boolean)
returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_id uuid; v_login text := nullif(lower(trim(coalesce(p_login,''))), '');
  v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  perform public.ct_exigir_admin(p_token);
  if p_responsavel then
    update public.moradores set responsavel_contrato = false
     where casa = p_casa and (p_id is null or id <> p_id);
  end if;
  if p_id is null then
    insert into public.moradores
      (casa, nome, telefone, data_nascimento, responsavel_contrato,
       login, sal, senha_hash, ativo, precisa_trocar_senha, pendente, origem)
    values (p_casa, trim(p_nome), nullif(trim(coalesce(p_telefone,'')),''),
            p_data_nascimento, coalesce(p_responsavel,false), v_login, v_sal,
            public.ct_hash(v_sal, 'TROPICAL-MUDAR'),
            coalesce(p_ativo,false), true, false, 'admin')
    returning id into v_id;
  else
    update public.moradores set
      casa = p_casa, nome = trim(p_nome),
      telefone = nullif(trim(coalesce(p_telefone,'')),''),
      data_nascimento = p_data_nascimento,
      responsavel_contrato = coalesce(p_responsavel,false),
      login = v_login, ativo = coalesce(p_ativo,false),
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
    precisa_trocar_senha = true where id = p_id;
  if not found then raise exception 'morador nao encontrado'; end if;
  delete from public.sessoes where morador_id = p_id;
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


-- ------------------------------------------------------------- autocadastro
-- remove a assinatura antiga do autocadastro (sem o aceite LGPD), se existir
drop function if exists public.ct_autocadastro(int,text,text,text,date,boolean,text,text,jsonb);
-- estado público das casas para o seletor do autocadastro (sem dados pessoais):
-- livre | pendente (aguardando liberação) | ocupada (já cadastrada)
create or replace function public.ct_casas_publicas()
returns jsonb language sql security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'numero', c.numero,
    'status', case
      when c.cadastrada or exists (select 1 from public.moradores m
             where m.casa = c.numero and m.ativo) then 'ocupada'
      when exists (select 1 from public.moradores m
             where m.casa = c.numero and m.pendente) then 'pendente'
      else 'livre' end) order by c.numero), '[]'::jsonb)
  from public.casas c
$$;

-- autocadastro pelo link: entra pendente; só acessa após aprovação do admin.
-- p_modo: 'casa' (casa livre, primeiro morador) ou
--         'adicional' (casa já cadastrada, morador adicional).
-- p_veiculos: jsonb array de {placa, modelo, cor} (opcional, até 5).
create or replace function public.ct_autocadastro(
  p_casa int, p_modo text, p_nome text, p_telefone text,
  p_data_nascimento date, p_responsavel boolean,
  p_login text, p_senha text, p_veiculos jsonb, p_aceite_lgpd boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_login text := lower(trim(coalesce(p_login,'')));
  v_sal text := encode(extensions.gen_random_bytes(16), 'hex');
  v_id uuid; v_ocupada boolean; v jsonb; v_placa text; v_qtd int;
begin
  if p_casa is null or p_casa not between 1 and 34 then
    raise exception 'casa invalida'; end if;
  if p_modo not in ('casa','adicional') then
    raise exception 'modo invalido'; end if;
  if char_length(trim(coalesce(p_nome,''))) < 2 then
    raise exception 'nome invalido'; end if;
  if v_login = 'admin' or v_login !~ '^[a-z0-9._-]{3,30}$' then
    raise exception 'login invalido'; end if;
  if exists (select 1 from public.moradores where login = v_login) then
    raise exception 'login ja existe'; end if;
  if char_length(coalesce(p_senha,'')) < 6 or p_senha = 'TROPICAL-MUDAR' then
    raise exception 'senha curta'; end if;
  if not coalesce(p_aceite_lgpd,false) then
    raise exception 'aceite lgpd obrigatorio'; end if;
  select (c.cadastrada or exists (select 1 from public.moradores m
            where m.casa = c.numero and m.ativo))
    into v_ocupada from public.casas c where c.numero = p_casa;
  if p_modo = 'casa' and v_ocupada then
    raise exception 'casa ja cadastrada'; end if;
  if p_modo = 'casa' and exists (select 1 from public.moradores
       where casa = p_casa and pendente) then
    raise exception 'casa com cadastro aguardando liberacao'; end if;
  if p_modo = 'adicional' and not v_ocupada then
    raise exception 'casa ainda nao cadastrada'; end if;
  if coalesce(p_responsavel,false) and exists (select 1 from public.moradores
       where casa = p_casa and responsavel_contrato) then
    raise exception 'casa ja tem responsavel'; end if;
  insert into public.moradores
    (casa, nome, telefone, data_nascimento, responsavel_contrato,
     login, sal, senha_hash, ativo, precisa_trocar_senha, pendente, origem,
     aceite_lgpd_em)
  values (p_casa, trim(p_nome), nullif(trim(coalesce(p_telefone,'')),''),
          p_data_nascimento, coalesce(p_responsavel,false), v_login, v_sal,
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

-- ------------------------------------------------------------- permissões
-- helpers internos não são chamáveis de fora
revoke execute on function public.ct_hash(text,text) from public, anon, authenticated;
revoke execute on function public.ct_sessao(text) from public, anon, authenticated;
revoke execute on function public.ct_exigir_admin(text) from public, anon, authenticated;
revoke execute on function public.ct_exigir_login(text) from public, anon, authenticated;
revoke execute on function public.ct_nova_sessao(text,uuid) from public, anon, authenticated;
revoke execute on function public.ct_mural_limpar() from public, anon, authenticated;
revoke execute on function public.ct_autor(text,uuid) from public, anon, authenticated;

-- RPCs da página: só a chave pública (anon) chama; a autorização é interna
do $$
declare f text;
begin
  foreach f in array array[
    'ct_estado()',
    'ct_casas_publicas()',
    'ct_autocadastro(int,text,text,text,date,boolean,text,text,jsonb,boolean)',
    'ct_aprovar_cadastro(text,uuid)',
    'ct_recusar_cadastro(text,uuid)',
    'ct_definir_senha_admin(text)',
    'ct_login(text,text)',
    'ct_sair(text)',
    'ct_trocar_senha(text,text,text)',
    'ct_painel(text)',
    'ct_salvar_morador(text,uuid,int,text,text,date,boolean,text,boolean)',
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
