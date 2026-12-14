/**
 * Login com Google (Better Auth, provedor social).
 *
 * Opcional: lib/auth.ts só registra o provedor quando as duas variáveis
 * existem. Lidas em runtime, nunca no topo do módulo (ADR 0002) — e o
 * formulário descobre pela rota /api/provedores se deve mostrar o botão. Sem
 * o provedor registrado, o endpoint /sign-in/social responde 404 e o botão
 * ficava girando para sempre (foi o que aconteceu em produção).
 *
 *   GOOGLE_CLIENT_ID      público no fluxo OAuth; fica só no servidor
 *   GOOGLE_CLIENT_SECRET  secreto; nunca vai ao navegador
 */
export function googleConfigurado(
  env: Record<string, string | undefined> = process.env,
): boolean {
  return Boolean(
    env.GOOGLE_CLIENT_ID?.trim() && env.GOOGLE_CLIENT_SECRET?.trim(),
  );
}
