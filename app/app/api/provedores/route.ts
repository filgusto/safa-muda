import { NextResponse } from "next/server";
import { googleConfigurado } from "@/lib/provedores-sociais.ts";

// Lê o ambiente em runtime; em build as credenciais ainda não existem.
export const dynamic = "force-dynamic";

/**
 * Quais provedores de login social estão configurados, para o formulário
 * mostrar ou esconder o botão "Entrar com o Google".
 *
 * Vem por rota — e não por prop ou NEXT_PUBLIC_* — pelo mesmo motivo de
 * /api/captcha: a entrada também abre pelo menu, dentro de páginas geradas em
 * build, e a imagem é a mesma para qualquer ambiente.
 */
export async function GET() {
  return NextResponse.json(
    { google: googleConfigurado() },
    { headers: { "Cache-Control": "no-store" } },
  );
}
