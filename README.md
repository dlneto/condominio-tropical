# Condomínio Tropical

App de administração de moradores do condomínio: 34 casas alugadas,
moradores agrupados por casa (nome, telefone, data de nascimento com idade
calculada, responsável pelo contrato de locação), carros por casa
(placa, modelo e cor), mural de avisos (validade de 1, 3, 7 ou 30 dias,
remoção automática ao expirar, comentários), informações importantes e
ocorrências (tipo, descrição, ação, responsável, status e histórico de
atualizações).

- Página estática no GitHub Pages (`index.html`):
  https://dlneto.github.io/condominio-tropical/ — dados no Supabase
  (projeto `condominio-tropical`, dentro da organização YCC por decisão
  do Davi para manter o plano free; banco, chaves e permissões próprios,
  sem mistura com os dados da Ceia/igreja).
- **Autocadastro pelo link**: o Davi não distribui login para ninguém.
  A pessoa abre o link, toca em "Sou morador, quero me cadastrar",
  escolhe a casa no seletor das 34 (casas já cadastradas ficam opacas e
  não selecionáveis; casa com cadastro aguardando liberação também fica
  opaca), preenche nome, telefone, data de nascimento, se é responsável
  pelo contrato, carros (placa/modelo/cor, opcionais, até 5) e cria o
  próprio login e senha. O cadastro entra **pendente** e a pessoa só
  acessa depois que o administrador aprova no dashboard, na seção
  "Cadastros aguardando liberação" (aprovar libera conta, carros e a
  casa; recusar apaga o cadastro pendente e libera a casa).
- **Morador adicional**: se a casa já está cadastrada, ela continua
  opaca no seletor principal, mas existe a opção secundária "minha casa
  já está cadastrada, quero entrar como morador", que permite escolher a
  casa ocupada e cadastrar-se como morador adicional — também pendente
  de aprovação do administrador.
- Login único por pessoa, validado (duplicado recebe mensagem amigável).
  Quem se autocadastra já define a própria senha (sem troca forçada) e,
  ao tentar entrar antes da liberação, vê o aviso de que o cadastro
  aguarda o administrador.
- **Privacidade e LGPD**: antes de concluir o autocadastro, a pessoa lê
  o bloco "Privacidade e LGPD" (dados coletados, finalidade, quem
  acessa, participação voluntária, não venda/compartilhamento para
  publicidade, direitos de acessar/corrigir/excluir e encerrar a
  participação falando com o administrador) e precisa marcar o "de
  acordo" — sem marcar, o cadastro não conclui. O aceite fica registrado
  no banco em `aceite_lgpd_em` (data/hora) e aparece para o admin na
  lista de pendentes. Cadastros criados pelo administrador têm
  `aceite_lgpd_em` nulo e `origem = 'admin'` (autocadastro:
  `origem = 'autocadastro'`). O mesmo texto resumido fica acessível
  depois do login pelo link "Privacidade e LGPD" no rodapé.
- Cadastro criado pelo admin no dashboard: senha inicial
  `TROPICAL-MUDAR` com troca obrigatória no primeiro acesso; a conta só
  funciona depois que o administrador ativa o morador.
- Morador enxerga só a própria casa (mural e informações importantes são
  de todos os logados); o dashboard completo é exclusivo do
  administrador Davi (login `admin`, senha definida por ele na primeira
  abertura).
- Nenhuma tabela é acessível direto pelo público: tudo passa por funções
  RPC `security definer` com autorização interna (ver `schema.sql`).
  No front vai só a chave pública (anon) do Supabase; a `service_role`
  nunca vai para a página nem para o repositório.

## Instalar no celular (texto pronto para o WhatsApp)

📱 *Salve o aplicativo do condomínio no seu celular:*

*Android (Chrome):* abra o link https://dlneto.github.io/condominio-tropical/
no Chrome, toque no menu ⋮ (três pontinhos) e escolha "Adicionar à tela
inicial" ou "Instalar app". Confirme em "Instalar"/"Adicionar".

*iPhone (Safari):* abra o link no Safari, toque no botão Compartilhar
(quadrado com seta para cima) e escolha "Adicionar à Tela de Início".
Confirme em "Adicionar".

Pronto: o ícone do Condomínio Tropical fica na tela do celular, igual a
um aplicativo. Essas instruções também estão na própria página, na tela
inicial, em "Instale no celular".

## Ícone do app

`icon.svg` (publicado, favicon), `icon-192.png` e `icon-512.png`
(gerados e válidos, referenciados no `index.html` como favicon/
apple-touch-icon e no `manifest.json`). A integração do GitHub usada
pela publicação só envia arquivos de texto, então os dois PNGs precisam
ser enviados uma única vez pela página do repo (Add file → Upload
files) para a instalação como app ficar completa no Android/iPhone.
