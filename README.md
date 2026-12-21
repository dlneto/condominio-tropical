# Condomínio Vila Tropical

App de administração de moradores do condomínio: 37 casas alugadas,
moradores agrupados por casa (nome, telefone, data de nascimento com idade
calculada, responsável pelo contrato de locação), veículos por casa
(placa, modelo e cor), mural de avisos (validade de 1, 3, 7 ou 30 dias,
remoção automática ao expirar, comentários), informações importantes e
ocorrências (tipo, descrição, ação, responsável, status e histórico de
atualizações).

- Página estática no GitHub Pages (`index.html`):
  https://dlneto.github.io/condominio-tropical/ — dados no Supabase
  (projeto `condominio-tropical`, dentro da organização YCC por decisão
  do Davi para manter o plano free; banco, chaves e permissões próprios,
  sem mistura com os dados da Ceia/igreja).
- **Autocadastro pelo link — só a responsável pelo contrato**: o Davi
  não distribui login para ninguém e há **uma conta de acesso por casa**.
  A responsável abre o link, toca em "Sou responsável pelo contrato da
  minha casa", escolhe a casa no seletor das 37 (casas já cadastradas
  ficam opacas e não selecionáveis, ponto final; casa com cadastro
  aguardando liberação também fica opaca), preenche nome, telefone, data
  de nascimento, **e-mail obrigatório** (validado e único por conta),
  veículos (placa/modelo/cor, opcionais, até 5) e cria o próprio login e
  senha. Ela é automaticamente a responsável pelo contrato — não há
  pergunta sim/não nem autocadastro de morador adicional. O cadastro
  entra **pendente** e ela só acessa depois que o administrador aprova
  no dashboard, na seção "Cadastros aguardando liberação" (aprovar
  libera conta, veículos e a casa; recusar apaga o cadastro pendente e
  libera a casa).
- **Demais moradores**: depois de aprovada e logada, a responsável
  cadastra os demais moradores da casa dentro do app (nome, telefone,
  data de nascimento — **sem login/senha**, são só registros da casa),
  podendo editar/excluir, e gerencia os veículos da casa. Ao cadastrar
  outro morador, a tela mostra o lembrete LGPD de que ela só deve
  informar dados de moradores da casa, com autorização deles.
- Login único por casa, validado (duplicado recebe mensagem amigável).
  Quem se autocadastra já define a própria senha (sem troca forçada) e,
  ao tentar entrar antes da liberação, vê o aviso de que o cadastro
  aguarda o administrador.
- **Esqueci a senha**: por enquanto a tela de entrada **não promete
  e-mail** — ela explica que a nova senha é criada com um código gerado
  pelo administrador (Davi), pedido a ele (ex.: pelo WhatsApp do
  condomínio), e que o envio automático por e-mail será ativado em
  breve. O fluxo por link já está montado (token com hash no banco,
  validade de 1 hora, uso único, `?reset=TOKEN`) para quando o envio
  for ativado. O envio será feito pela Edge Function
  `supabase/functions/redefinir-senha` (código neste repo): ela usa a
  `service_role` só dentro do Supabase para obter o token (RPC
  `ct_criar_token_redefinicao`, grant só `service_role`) e dispara o
  e-mail pelo Resend. **Para ativar o envio de verdade** falta (ver
  `PUBLICACAO.md`): publicar a função, criar conta/chave no Resend com
  domínio remetente verificado e gravar os segredos `RESEND_API_KEY` e
  `EMAIL_FROM`. **Alternativa imediata, já funcionando**: no dashboard,
  o administrador clica em "Gerar código de redefinição" na casa da
  moradora e passa o código (validade 24h, uso único); ela cria a nova
  senha na tela de entrada, em "Esqueci a senha", preenchendo o código.
- **Privacidade e LGPD**: antes de concluir o autocadastro, a
  responsável lê o bloco "Privacidade e LGPD" (só ela se cadastra e
  cadastra os demais moradores declarando ter autorização deles; dados
  coletados incluindo o e-mail, com finalidade de acesso e recuperação
  de senha; quem acessa; participação voluntária; não
  venda/compartilhamento para publicidade; direitos de
  acessar/corrigir/excluir e encerrar a participação falando com o
  administrador) e precisa marcar o "de acordo" — que cobre também a
  declaração de ser a responsável pelo contrato e de ter autorização
  dos demais moradores. Sem marcar, o cadastro não conclui. O aceite fica registrado
  no banco em `aceite_lgpd_em` (data/hora) e aparece para o admin na
  lista de pendentes. Cadastros criados pelo administrador têm
  `aceite_lgpd_em` nulo e `origem = 'admin'` (autocadastro:
  `origem = 'autocadastro'`). O mesmo texto resumido fica acessível
  depois do login pelo link "Privacidade e LGPD" no rodapé.
- **Resetar casa** (pedido do Davi em 2026-12-20): no dashboard, ao
  abrir uma casa cadastrada/ocupada ou com cadastro pendente, o
  administrador vê o botão "Resetar casa". A confirmação exige digitar
  o número da casa e avisa que a exclusão é definitiva: apaga moradores
  (responsável, demais moradores e cadastro pendente), veículos,
  acesso/login da responsável, sessões e códigos/tokens de redefinição,
  e a casa volta a ficar livre para novo cadastro. Avisos do Mural,
  comentários e ocorrências são mantidos como histórico do condomínio
  (o vínculo com o autor é anulado; nome e casa já ficam gravados no
  aviso/comentário). A RPC é `ct_resetar_casa(p_token, p_casa)`, só
  admin, idempotente para casa já livre. Moradora comum não vê o botão.
- **Modificar senhas pelo dashboard** (pedido do Davi em 2026-12-20):
  no dashboard do administrador há a seção "🔑 Senhas" com
  "Trocar minha senha de administrador" — pede a senha atual, nova
  senha com mínimo de 8 caracteres e confirmação; a RPC
  `ct_trocar_senha_admin(p_token, p_senha_atual, p_nova_senha)` confere
  a senha atual no banco, grava novo sal/hash e encerra as outras
  sessões de admin (a atual continua). Ao abrir a casa de uma
  moradora com login, o botão "Definir nova senha" permite ao admin
  digitar uma nova senha para ela (mínimo de 8, com confirmação); a
  RPC `ct_definir_senha_morador(p_token, p_id, p_nova_senha)` grava
  novo sal/hash, apaga as sessões e os códigos/tokens de redefinição
  dela (força novo login) e marca a troca como obrigatória no próximo
  acesso, porque a senha definida pelo admin é temporária. A tela
  mostra a senha definida uma única vez, para o admin passar à
  moradora (ex.: WhatsApp); ela não fica registrada em nenhum lugar
  visível. O fluxo de código de redefinição e o "Redefinir senha"
  (volta para `TROPICAL-MUDAR`) continuam funcionando. Moradora comum
  não vê nenhuma dessas opções. **Para ativar**: executar no SQL
  Editor do Supabase o trecho das duas funções novas + revoke/grant
  (ou reexecutar o `schema.sql` inteiro, idempotente); até lá, os
  botões novos avisam que a função ainda não foi ativada no banco.
- Cadastro criado pelo admin no dashboard: login/e-mail só para a
  responsável pelo contrato (senha inicial `TROPICAL-MUDAR` com troca
  obrigatória no primeiro acesso; a conta só funciona depois que o
  administrador ativa); demais moradores criados pelo admin também são
  registros sem login.
- A responsável enxerga só a própria casa (mural e informações
  importantes são de todas as logadas); o dashboard completo é
  exclusivo do
  administrador Davi (login `admin`, senha definida por ele na primeira
  abertura).
- Nenhuma tabela é acessível direto pelo público: tudo passa por funções
  RPC `security definer` com autorização interna (ver `schema.sql`).
  No front vai só a chave pública (publishable) do Supabase; a
  `service_role` nunca vai para a página nem para o repositório.
  (Correção em 2026-12-20: a chave embutida na página estava errada —
  não era a chave atual do projeto — e o app não carregava as casas;
  foi substituída pela chave publishable atual do projeto.)

## Instalar no celular (texto pronto para o WhatsApp)

📱 *Salve o aplicativo do condomínio no seu celular:*

*Android (Chrome):* abra o link https://dlneto.github.io/condominio-tropical/
no Chrome, toque no menu ⋮ (três pontinhos) e escolha "Adicionar à tela
inicial" ou "Instalar app". Confirme em "Instalar"/"Adicionar".

*iPhone (Safari):* abra o link no Safari, toque no botão Compartilhar
(quadrado com seta para cima) e escolha "Adicionar à Tela de Início".
Confirme em "Adicionar".

Pronto: o ícone do Condomínio Vila Tropical fica na tela do celular, igual a
um aplicativo. Essas instruções também estão na própria página, na tela
inicial, em "Instale no celular".

## Ícone do app

`icon.svg` (publicado, favicon), `icon-192.png` e `icon-512.png`
(gerados e válidos, referenciados no `index.html` como favicon/
apple-touch-icon e no `manifest.json`). Os dois PNGs foram enviados ao
GitHub e confirmados abrindo no link público em 2026-12-20, então a
instalação como app mostra a casinha tropical na tela inicial.

## Proteção anti-robô do autocadastro (20/12/2026)

Depois de uma rajada automatizada de 30 cadastros de teste
("Teste ChaosMonkey N") pelo link público, o autocadastro ganhou:

- **Continha anti-robô validada no servidor**: o formulário mostra uma
  soma simples ("Quanto é 3 + 4?"); a resposta é conferida na RPC
  `ct_autocadastro` contra o desafio emitido por `ct_novo_desafio()`
  (uso único, expira em 15 minutos). Vale também para chamada direta
  na API, sem passar pela página.
- **Rate-limit no banco**: no máximo 6 autocadastros em 15 minutos,
  12 por hora, e pausa automática se já houver 8 cadastros aguardando
  liberação — com mensagem amigável pedindo para tentar mais tarde ou
  falar com o administrador.
- **Honeypot**: campo invisível no formulário; se vier preenchido, o
  cadastro é recusado.
- **Bloqueio do padrão conhecido**: nome/login de teste da rajada
  ("Teste ChaosMonkey"/"chaosmonkey") é recusado no servidor.

Limitações honestas: a continha é simples de propósito (moradores
pouco técnicos no celular) — um script determinado que leia a pergunta
consegue responder; quem segura rajada de verdade é o rate-limit +
pausa por pendentes + aprovação manual do admin (nenhum autocadastro
acessa sem liberação). Não há captcha de terceiro, para não depender
de conta nova.

Publicação: executar `protecao-autocadastro.sql` no Supabase ANTES de
publicar a página nova; depois de testar, executar o PASSO 2 do mesmo
arquivo para remover a assinatura antiga sem desafio.

Estado em 20/12/2026 à noite: SQL passo 1 executado, página publicada
(commit aeda8b6) e PASSO 2 executado (assinatura antiga sem desafio
removida e conferida). Mesmo assim entraram cadastros falsos
plausíveis, com dados inventados com cara de gente — daí o link
secreto abaixo.

## Link secreto de convite do grupo (21/12/2026)

Decisão do Davi: cadastro novo **só pelo link postado no grupo de
WhatsApp do condomínio**, ex.
`https://dlneto.github.io/condominio-tropical/?convite=TROPICAL-XXXXXX`.
Quem abre o app sem código válido vê só o login (quem já tem conta
entra normalmente) e um aviso de que o cadastro é pelo link do grupo;
o formulário nem aparece.

- O código **não fica na página nem no repositório**: no banco
  (tabela `convite_grupo`, linha única, RLS sem políticas) fica só o
  hash SHA-256. A página confere o código da URL pela RPC
  `ct_validar_convite` (devolve só true/false) e a RPC
  `ct_autocadastro` valida o convite **antes de qualquer outra
  coisa** — vale também para chamada direta na API. Continha,
  honeypot, rate-limit e aprovação do admin continuam como camadas
  extras.
- No dashboard há a seção "🔗 Link de convite do grupo" com o botão
  "Gerar novo link" (RPC `ct_gerar_convite`, só admin): gera código
  aleatório `TROPICAL-XXXXXX` (6 caracteres sem ambíguos 0/O/1/I),
  grava só o hash substituindo o anterior — **o link antigo morre na
  hora** — e mostra o link completo uma única vez, com botão copiar.
  Se perder, gera outro. Se cadastro falso voltar a entrar, o link
  vazou de dentro do grupo: gera um novo e posta de novo.
- **Até existir um código configurado, ninguém se cadastra** pela
  página nova (`ct_validar_convite` retorna false) — comportamento
  desejado no intervalo curto até o admin gerar o primeiro código;
  o login de quem já tem conta não é afetado.

Ordem de publicação: 1) executar o PASSO 1 de `convite-grupo.sql` no
Supabase; 2) publicar a página nova; 3) entrar como admin, gerar o
primeiro código no dashboard e postar o link no grupo; 4) testar um
cadastro controlado; 5) executar o PASSO 2 de `convite-grupo.sql`
(drop da assinatura de `ct_autocadastro` sem convite). Entre 1 e 5 a
assinatura antiga ainda aceita cadastro sem convite pela API — não
demorar.

## Conferência de telefone do grupo (21/12/2026)

Camada a mais, aprovada pelo Davi: como o link secreto só é postado
no grupo de WhatsApp, o telefone informado no autocadastro é
conferido no servidor contra a lista de telefones dos participantes
do grupo (tabela `telefones_grupo`: só número normalizado e casa da
tag, sem nomes; RLS sem políticas). O resultado fica gravado no
cadastro pendente (`telefone_no_grupo`, `telefone_grupo_casa`) e o
dashboard do admin mostra, em "Cadastros aguardando liberação":
"✅ Telefone consta no grupo do WhatsApp (casa X)" — com alerta extra
se a tag indicar casa diferente da do cadastro — ou "⚠️ Telefone NÃO
consta no grupo — confira antes de aprovar".

É **alerta, não bloqueio**: a lista veio de capturas do grupo e pode
não ter todo mundo, e a pessoa pode informar outro número; cadastro
fora da lista entra como pendente do mesmo jeito e quem decide é o
admin. O morador não vê o resultado da conferência.

Nenhum telefone fica neste repositório nem na página: `schema.sql` e
`telefones-grupo.sql` têm só estrutura e funções. A carga da lista é
feita direto no banco, a partir de arquivo privado fora do repo;
para atualizar a lista (planilha nova do grupo), gerar nova carga e
executar no SQL Editor (upsert por telefone normalizado).
Normalização: só dígitos, sem DDI 55 e sem zero de tronco
(DDD+número); internacional fica como está.
