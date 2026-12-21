# Condomínio Vila Tropical — publicação (GitHub Pages + Supabase)

Estado em 20/12/2026: repo `dlneto/condominio-tropical` criado pelo Davi
(público, acessível pela integração do Muse) e projeto Supabase
`condominio-tropical` criado dentro da organização YCC — decisão do Davi,
porque criar fora da organização sairia do plano free. Banco, chaves e
permissões são próprios do projeto; os dados não se misturam com os da
Ceia/igreja.

O `schema.sql` (versão com o Mural) já foi executado com sucesso no SQL
Editor do projeto, com as correções do pgcrypto no Supabase
(`create extension if not exists pgcrypto with schema extensions`,
`extensions.digest(...)`, `extensions.gen_random_bytes(...)`), já
incorporadas ao arquivo.

Project URL: https://lpsddtayataxozormpuj.supabase.co — a chave
publishable (pública, feita para front-end) está preenchida no
`index.html`. A `service_role` NUNCA vai para a página nem para o
repositório.

Correção em 2026-12-20: a chave embutida na página estava errada (não
era a chave atual do projeto) e o app não carregava as casas
("Não consegui carregar as casas agora"). Foi substituída pela chave
publishable atual do projeto, copiada do painel Supabase; os headers
`apikey` e `Authorization: Bearer` seguem o mesmo padrão do formulário
da Ceia.

## ⚠️ Reexecutar o schema atualizado

Depois da execução acima, o Davi pediu coisas novas, já incorporadas
ao `schema.sql` e ao `index.html` desta pasta:

1. **Autocadastro pelo link** (a pessoa se cadastra e cria o próprio
   login/senha; o Davi, como administrador, libera cada cadastro) com
   seção "Cadastros aguardando liberação" no dashboard.
2. **Correção do número de casas: 37** (Davi, 20/12/2026) —
   o schema troca o check de `casas.numero` para 1–37 de forma
   idempotente e insere as casas 35–37; o autocadastro valida 1–37.
3. **Privacidade e LGPD** no autocadastro: bloco de orientações +
   checkbox obrigatório de "de acordo", com o aceite registrado em
   `aceite_lgpd_em`; texto relível depois do login pelo rodapé.
4. **Uma conta por casa — só a responsável pelo contrato** (Davi,
   20/12/2026): autocadastro somente dela (automaticamente responsável,
   sem pergunta sim/não, sem morador adicional se autocadastrando; casa
   ocupada/pendente opaca e ponto final). Depois de aprovada e logada,
   ela cadastra/edita/exclui os demais moradores da casa (sem
   login/senha) e gerencia os veículos. O bloco LGPD e o "de acordo"
   cobrem a declaração de autorização dos demais moradores, com
   lembrete curto ao cadastrar outro morador.
5. **Esqueci a senha por e-mail** (Davi, 20/12/2026): autocadastro pede
   e-mail obrigatório, validado e único (finalidade no LGPD: acesso e
   recuperação de senha). Token de redefinição com hash no banco,
   validade de 1 hora, uso único; resposta sempre genérica. Envio pela
   Edge Function `supabase/functions/redefinir-senha` (código pronto no
   repo) — falta ativar o disparo (seção abaixo). Alternativa imediata:
   código de redefinição gerado pelo admin no dashboard (24h, uso
   único), que a moradora usa na tela de entrada. A tela de "Esqueci a
   senha" já diz isso (código do administrador Davi, pedido ex. pelo
   WhatsApp; e-mail automático "em breve") e não mostra formulário de
   pedir link por e-mail enquanto o envio não estiver ativo.
6. **Resetar casa** (Davi, 20/12/2026): botão único no dashboard do
   administrador, ao abrir uma casa cadastrada/ocupada ou pendente,
   com confirmação digitando o número da casa. A RPC
   `ct_resetar_casa(p_token, p_casa)` (só admin, `security definer`,
   grant só para a chave pública como as demais RPCs da página) apaga
   veículos, moradores, sessões e códigos/tokens de redefinição da casa
   e marca `cadastrada = false`; Mural, comentários e ocorrências ficam
   como histórico (autor anulado por `on delete set null`). O front já
   chama a RPC e volta à lista atualizada com a mensagem de sucesso,
   mas **o botão só funciona depois de executar no SQL Editor o trecho
   da função `ct_resetar_casa` + revoke/grant** (ou reexecutar o
   `schema.sql` inteiro, idempotente). Nenhuma casa foi resetada na
   implantação.
7. **Modificar senhas pelo dashboard** (Davi, 20/12/2026): seção
   "🔑 Senhas" no dashboard do administrador com "Trocar minha senha
   de administrador" (senha atual + nova, mínimo de 8, confirmação) e,
   ao abrir a casa de uma moradora com login, botão "Definir nova
   senha" (admin digita a nova senha, mínimo de 8, com confirmação; a
   tela mostra a senha definida uma única vez para passar à moradora).
   RPCs novas `ct_trocar_senha_admin(p_token, p_senha_atual,
   p_nova_senha)` — confere a senha atual, grava novo sal/hash e
   encerra as outras sessões de admin — e
   `ct_definir_senha_morador(p_token, p_id, p_nova_senha)` — novo
   sal/hash, apaga sessões e códigos/tokens de redefinição da
   moradora e marca a troca como obrigatória no próximo acesso
   (senha temporária). Ambas só admin, `security definer`, grant só
   para a chave pública como as demais RPCs da página. O código de
   redefinição e o "Redefinir senha" (`TROPICAL-MUDAR`) seguem
   funcionando. **Para ativar**: executar no SQL Editor o trecho das
   duas funções + revoke/grant (ou reexecutar o `schema.sql` inteiro,
   idempotente); até lá, os botões novos avisam que a função ainda não
   foi ativada no banco. Nenhuma senha foi alterada na implantação.

Por isso, o `schema.sql` atual precisa ser **reexecutado inteiro** no
SQL Editor do projeto `condominio-tropical` (navegador logado do Davi).
O arquivo é idempotente: pode rodar por cima da versão anterior sem
duplicar nem apagar dados. Enquanto não reexecutar, o autocadastro da
página publicada não funciona (as funções novas ainda não existem no
banco); o restante (login do admin etc.) segue como já estava.

## Ativar o envio do e-mail de redefinição (falta isto)

O fluxo inteiro está implementado (página, token no banco, confirmação),
mas **o e-mail só sai de verdade depois destes passos** — não há
credencial de envio disponível no ambiente, e nenhuma foi inventada:

1. Criar conta no Resend (resend.com) e verificar um domínio remetente
   (registros DNS SPF/DKIM no domínio; sem domínio verificado o Resend
   só envia para o e-mail do dono da conta, em modo de teste).
2. Gerar a chave de API do Resend.
3. Publicar a Edge Function do repo e gravar os segredos (Supabase CLI
   logado como dlneto, na pasta do repo):
   - `supabase functions deploy redefinir-senha`
   - `supabase secrets set RESEND_API_KEY=<chave do Resend>`
   - `supabase secrets set EMAIL_FROM="Condomínio Vila Tropical <nao-responda@seudominio.com.br>"`
   - (opcional) `supabase secrets set APP_URL=https://dlneto.github.io/condominio-tropical/`
   A `SUPABASE_URL` e a `SUPABASE_SERVICE_ROLE_KEY` a função já recebe
   automaticamente do Supabase — a service_role fica só lá dentro,
   nunca no front nem no repositório.
4. Testar com o e-mail de uma casa fictícia: "Esqueci a senha" → link
   chega → nova senha → entrar. Excluir o teste depois.

Enquanto isso, a alternativa imediata já funciona: o administrador gera
o código de redefinição pelo dashboard e passa para a moradora.

## GitHub Pages

- Arquivos publicados na branch `main`: `index.html`, `schema.sql`,
  `README.md`.
- Pages: Settings → Pages → Source = branch `main`, pasta `/ (root)`.
  Link: https://dlneto.github.io/condominio-tropical/

## Primeira abertura e teste

1. Abrir o link: a página pede a **senha do administrador** (login
   `admin`) — o Davi define na hora; isso só acontece uma vez. Ninguém
   define essa senha por ele.
2. Testar o autocadastro da responsável com uma casa fictícia (e-mail,
   aceite LGPD), aprovar no dashboard, entrar como responsável,
   cadastrar outro morador da casa (sem login), registrar veículo,
   ocorrência e aviso no Mural com comentário; conferir que ela só vê a
   própria casa e que a casa fica opaca para novo autocadastro. Testar
   também o código de redefinição gerado pelo admin. Depois excluir os
   dados de teste.
3. Só então mandar o link no grupo do condomínio para os moradores
   reais se cadastrarem, liberando cada cadastro no dashboard.

## Segurança (resumo)

- Nenhuma tabela legível/gravável direto pelo público (RLS sem políticas);
  tudo passa por funções RPC `security definer` com autorização interna,
  grants só para a chave pública (publishable).
- Senhas guardadas só com hash SHA-256 + sal; sessão por token com hash,
  validade de 30 dias.
- Autocadastro entra pendente (`pendente = true`, `ativo = false`) e só
  acessa após aprovação do admin; veículos do autocadastro também ficam
  pendentes até a aprovação. Recusar apaga o cadastro e libera a casa.
- Uma conta por casa: login/e-mail só da responsável pelo contrato;
  demais moradores são registros sem login, gerenciados por ela (RPCs
  conferem sessão, casa e ser a responsável aprovada).
- Redefinição de senha: token/código guardados só com hash, validade
  curta (link 1h, código do admin 24h), uso único, sessões encerradas
  ao confirmar. A RPC que cria o token do e-mail só pode ser chamada
  pela Edge Function (`service_role`); a página nunca vê o token e a
  resposta ao usuário é sempre genérica.
- Conta criada pelo admin só funciona depois que ele ativa o morador,
  para ninguém entrar com a senha inicial `TROPICAL-MUDAR` antes da
  liberação; troca de senha obrigatória no primeiro acesso.

## Proteção anti-rajada do autocadastro (20/12/2026)

Ordem de publicação (importante): 1) executar
`protecao-autocadastro.sql` no SQL Editor do Supabase (cria
`desafios_cadastro`, `ct_novo_desafio`, rate-limit e a nova
`ct_autocadastro` com desafio+honeypot; não altera moradores);
2) publicar `index.html`/`schema.sql` no GitHub Pages; 3) testar um
cadastro controlado; 4) executar o PASSO 2 do arquivo (drop da
assinatura antiga sem desafio). Entre 1 e 4 a página antiga continua
funcionando, mas sem captcha — por isso o passo 4 não deve demorar.

Estado em 20/12/2026 à noite: passos 1, 2 e 4 feitos (SQL executado;
página publicada no commit aeda8b6; PASSO 2 executado e conferido —
`ct_autocadastro` aparece uma única vez). Teste controlado com
resposta errada foi recusado pelo rate-limit ("muitos cadastros
recentes"). Mesmo assim entraram cadastros falsos plausíveis — daí o
link secreto abaixo.

## Link secreto de convite do grupo (21/12/2026)

Cadastro novo só pelo link com `?convite=CODIGO` postado no grupo de
WhatsApp do condomínio. Sem código válido, a página mostra só o
login e um aviso; a RPC `ct_autocadastro` também recusa sem convite
válido, antes de qualquer outra validação. No banco fica só o hash
SHA-256 do código (tabela `convite_grupo`, linha única, RLS sem
políticas); nenhum código em texto puro na página ou no repo.

Ordem de publicação (importante):

1. Executar o **PASSO 1 de `convite-grupo.sql`** no SQL Editor do
   Supabase (cria `convite_grupo`, `ct_validar_convite`,
   `ct_gerar_convite` e a nova assinatura de `ct_autocadastro` com
   `p_convite`; não altera moradores). A página antiga continua
   funcionando pela assinatura antiga até o passo 5.
2. Publicar a página nova (`index.html`, `schema.sql`, docs e
   `convite-grupo.sql`) no GitHub Pages.
3. Entrar como admin e gerar o **primeiro código** no dashboard,
   seção "🔗 Link de convite do grupo" → "Gerar novo link", copiar o
   link e postar no grupo. **Até esse momento ninguém se cadastra**
   pela página nova (sem código configurado, a validação retorna
   false) — intervalo curto e desejado; login de quem já tem conta
   segue normal. O link só aparece na hora de gerar; se perder,
   gerar outro (o anterior morre na hora).
4. Testar um cadastro controlado pelo link e conferir no dashboard.
5. Executar o **PASSO 2 de `convite-grupo.sql`**:
   `drop function if exists public.ct_autocadastro(int,text,text,date,text,text,text,jsonb,boolean,uuid,text,text);`
   Entre 1 e 5 a assinatura antiga ainda aceita cadastro sem convite
   pela API — não demorar.

Estado em 21/12/2026: PASSO 1 executado no Supabase ("Success. No
rows returned"; ct_autocadastro 2x, ct_gerar_convite 1x,
ct_validar_convite 1x, convite_grupo vazia) e página nova publicada
no commit cb9a57418fde1fa0f1f73ad3ad8ffa978dedc1a3, verificada ao
vivo: sem ?convite= (ou com código falso) o cadastro não aparece e
fica só o login com o aviso do link do grupo; ct_validar_convite
retorna false para código falso/vazio; ct_autocadastro novo sem
convite válido retorna "convite inválido" sem criar cadastro.
Faltam os passos 3 (gerar o primeiro código no dashboard e postar
no grupo), 4 (teste controlado pelo link) e 5 (PASSO 2: drop da
assinatura antiga) — não demorar entre eles.

Atualização 21/12/2026 (manhã): primeiro código gerado pelo Davi no
dashboard; PASSO 2 executado e conferido (ct_autocadastro uma única
vez). Seção "🔗 Link de convite do grupo" movida para o topo da aba
Casas do admin (logo abaixo do resumo "Dashboard · 37 casas"), commit
01382da7ef471277605c5d2b6b3218b52cee5e88 — só reorganização de tela,
não invalida o link já gerado.

## Conferência de telefone do grupo (21/12/2026)

Alerta no dashboard (sem bloquear cadastro): telefone do
autocadastro conferido no servidor contra `telefones_grupo`
(número normalizado + casa da tag, sem nomes, RLS sem políticas);
resultado em `moradores.telefone_no_grupo`/`telefone_grupo_casa`,
mostrado só ao admin nos cadastros aguardando liberação.

Ordem de publicação:

1. Executar `telefones-grupo.sql` inteiro no SQL Editor do Supabase
   (estrutura e funções; nenhum telefone no arquivo).
2. Executar a **carga privada** dos telefones da planilha do grupo
   (arquivo fora do repositório, nunca publicar) e conferir a
   contagem retornada.
3. Publicar a página nova (`index.html`, `schema.sql`,
   `telefones-grupo.sql`, docs) no GitHub Pages. A página tolera o
   banco ainda sem a conferência (sem o campo, nenhum selo aparece),
   então a ordem 1–3 não quebra o app no intervalo.
4. Verificar com consulta SQL (telefone conhecido da lista x
   inventado) sem criar cadastro de teste.

## Renomeação e correção da troca de senha (21/12/2026)

A pedido do Davi, o nome exibido passou a "Condomínio Vila Tropical"
(título, cabeçalho, rodapé, manifest, docs). Link, repositório, slug
e projeto Supabase continuam `condominio-tropical`; senha inicial e
prefixo do código de convite não mudaram. Na mesma publicação entrou
a correção da troca obrigatória de senha: a tela "Troque sua senha"
passa a usar a senha digitada no login (guardada só em memória) como
senha atual, em vez de sempre enviar a inicial fixa — sem isso, quem
recebia senha temporária definida pelo admin travava com
"nao autorizado".
