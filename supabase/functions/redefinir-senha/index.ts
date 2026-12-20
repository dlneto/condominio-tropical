// Condomínio Tropical — "esqueci a senha" por e-mail (Edge Function).
//
// A página (GitHub Pages) chama esta função com o e-mail informado.
// A função usa a service_role (variável automática do Supabase, só aqui
// dentro — nunca no front nem no repositório) para pedir ao banco o
// token de redefinição (RPC ct_criar_token_redefinicao, grant só
// service_role) e envia o link pelo Resend.
// A resposta é SEMPRE genérica, exista ou não o e-mail cadastrado.
//
// Segredos necessários (supabase secrets set ...):
//   RESEND_API_KEY  chave da conta Resend
//   EMAIL_FROM      remetente verificado no Resend,
//                   ex.: "Condomínio Tropical <nao-responda@seudominio.com.br>"
//   APP_URL         (opcional) padrão https://dlneto.github.io/condominio-tropical/
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const generico = () =>
  new Response(JSON.stringify({ ok: true }), {
    headers: { ...cors, "Content-Type": "application/json" },
  });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return generico();
  try {
    const { email } = await req.json().catch(() => ({}));
    if (!email || typeof email !== "string") return generico();

    const supabaseUrl = Deno.env.get("SUPABASE_URL")!;
    const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
    const r = await fetch(
      `${supabaseUrl}/rest/v1/rpc/ct_criar_token_redefinicao`,
      {
        method: "POST",
        headers: {
          apikey: serviceKey,
          Authorization: `Bearer ${serviceKey}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ p_email: email }),
      },
    );
    const linhas = r.ok ? await r.json().catch(() => []) : [];
    const linha = Array.isArray(linhas) ? linhas[0] : linhas;
    if (!linha?.token || !linha?.email) return generico();

    const appUrl = (Deno.env.get("APP_URL") ??
      "https://dlneto.github.io/condominio-tropical/").replace(/\/?$/, "/");
    const link = `${appUrl}?reset=${linha.token}`;
    const resendKey = Deno.env.get("RESEND_API_KEY");
    const from = Deno.env.get("EMAIL_FROM");
    if (!resendKey || !from) {
      console.error("RESEND_API_KEY/EMAIL_FROM não configurados");
      return generico();
    }
    const envio = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${resendKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        from,
        to: [linha.email],
        subject: "Condomínio Tropical — redefinir sua senha",
        text:
          `Olá, ${linha.nome || "moradora"}!\n\n` +
          `Recebemos um pedido para redefinir a senha do aplicativo do ` +
          `Condomínio Tropical.\n\nCrie uma nova senha neste link ` +
          `(vale por 1 hora, uso único):\n${link}\n\n` +
          `Se não foi você, ignore este e-mail — sua senha continua a mesma.`,
      }),
    });
    if (!envio.ok) console.error("Resend recusou o envio", envio.status);
  } catch (e) {
    console.error("erro na redefinição de senha", e);
  }
  return generico();
});
