/**
 * Confere as variáveis de ambiente de uma instância em produção.
 *
 * Roda na partida do servidor (instrumentation.ts), não no import de módulo:
 * `next build` roda com NODE_ENV=production antes de qualquer segredo existir
 * (ver ADR 0002). Devolve a lista de problemas; vazia quer dizer "ok".
 *
 * O rigor total só vale para um deploy de verdade — endereço https. Uma
 * instância local em produção (a CI dos testes E2E, por exemplo) só precisa do
 * essencial.
 */
export function problemasDoAmbiente(
  env: Record<string, string | undefined>,
): string[] {
  const problemas: string[] = [];
  const falta = (nome: string) => !env[nome]?.trim();

  if (falta("DATABASE_URL")) problemas.push("DATABASE_URL não definida.");

  const segredo = env.AUTH_SECRET ?? "";
  if (segredo.length < 32) {
    problemas.push("AUTH_SECRET precisa ter pelo menos 32 caracteres.");
  }

  // Meio CAPTCHA é pior que nenhum: com só a chave pública o formulário
  // mostra o desafio e o servidor não confere; com só a secreta, o servidor
  // exigiria uma resposta que o formulário não tem como produzir.
  const semSiteKey = falta("TURNSTILE_SITE_KEY");
  const semSecretKey = falta("TURNSTILE_SECRET_KEY");
  if (semSiteKey !== semSecretKey) {
    problemas.push(
      "TURNSTILE_SITE_KEY e TURNSTILE_SECRET_KEY precisam ser definidas juntas.",
    );
  }

  // Meio Google é pior que nenhum: com só uma das duas variáveis o provedor
  // não é registrado (lib/provedores-sociais.ts), o botão desaparece do site
  // e ninguém descobre por quê. Sem as duas, o login por e-mail segue normal.
  const semGoogleId = falta("GOOGLE_CLIENT_ID");
  const semGoogleSecret = falta("GOOGLE_CLIENT_SECRET");
  if (semGoogleId !== semGoogleSecret) {
    problemas.push(
      "GOOGLE_CLIENT_ID e GOOGLE_CLIENT_SECRET precisam ser definidas juntas (ou nenhuma, para desligar o login com o Google).",
    );
  }

  const url = env.NEXT_PUBLIC_SERVER_URL ?? "";
  if (!url) {
    problemas.push("NEXT_PUBLIC_SERVER_URL não definida.");
    return problemas;
  }
  if (!url.startsWith("https://")) return problemas;

  // Numa instância pública o CAPTCHA deixa de ser opcional: sem ele, um
  // script cria contas em massa e cada uma dispara um e-mail pelo SMTP do
  // projeto (reputação do remetente, custo, caixa de terceiros cheia).
  if (semSiteKey && semSecretKey) {
    problemas.push(
      "TURNSTILE_SITE_KEY e TURNSTILE_SECRET_KEY são obrigatórias numa instância pública (CAPTCHA do cadastro).",
    );
  }

  for (const nome of [
    "S3_ENDPOINT",
    "S3_PUBLIC_ENDPOINT",
    "S3_ACCESS_KEY",
    "S3_SECRET_KEY",
    "SMTP_HOST",
    "CONTATO_EMAIL",
  ]) {
    if (falta(nome)) problemas.push(`${nome} não definida.`);
  }

  if (
    env.S3_PUBLIC_ENDPOINT &&
    !env.S3_PUBLIC_ENDPOINT.startsWith("https://")
  ) {
    problemas.push(
      "S3_PUBLIC_ENDPOINT precisa ser https: o navegador envia as fotos direto a ele.",
    );
  }
  if (/CHANGE_ME/.test(Object.values(env).join(" "))) {
    problemas.push("Há variável com valor de exemplo (CHANGE_ME).");
  }

  return problemas;
}
