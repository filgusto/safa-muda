"use client";

import { useEffect, useState } from "react";
import { signIn } from "@/lib/auth-client.ts";

/**
 * Login com Google a partir dos formulários de entrada.
 *
 * O `signIn.social` do Better Auth redireciona a página inteira para o Google
 * — quando o provedor está registrado. Sem as credenciais ele responde 404
 * `PROVIDER_NOT_FOUND` e a promise resolve com erro; antes, o formulário
 * ignorava esse retorno e o botão ficava girando para sempre (aconteceu em
 * produção). Agora há três freios:
 *
 * - o botão só aparece se o servidor disser que o provedor existe
 *   (/api/provedores, ver lib/provedores-sociais.ts);
 * - um erro na resposta devolve a mensagem em pt-BR e libera o botão;
 * - se a navegação para o Google não começar em alguns segundos (aba travada,
 *   bloqueador de conteúdo, rede), o estado é liberado em vez de girar
 *   indefinidamente.
 */

export const MENSAGEM_DO_GOOGLE =
  "Não foi possível entrar com o Google. Tente de novo.";

/** Depois disto, assume que o redirecionamento não veio. */
const ESPERA_MAXIMA_MS = 15_000;

export function useLoginComGoogle() {
  const [configurado, setConfigurado] = useState<boolean | null>(null);

  useEffect(() => {
    let cancelado = false;
    fetch("/api/provedores")
      .then((resposta) => resposta.json())
      .then((corpo: { google?: boolean }) => {
        if (!cancelado) setConfigurado(Boolean(corpo.google));
      })
      // Sem resposta, esconder o botão é melhor que mostrar um botão que
      // falha: o login por e-mail continua disponível.
      .catch(() => {
        if (!cancelado) setConfigurado(false);
      });
    return () => {
      cancelado = true;
    };
  }, []);

  return { configurado: configurado === true };
}

export function useEntradaComGoogle(opcoes: {
  callbackURL: string;
  newUserCallbackURL: string;
  errorCallbackURL: string;
}) {
  const [entrandoComGoogle, setEntrandoComGoogle] = useState(false);
  const [erro, setErro] = useState<string | null>(null);

  async function entrarComGoogle() {
    setErro(null);
    setEntrandoComGoogle(true);

    const liberar = () => setEntrandoComGoogle(false);

    // Se a página sair para o Google, nada disto roda: o navegador descarta o
    // documento. Se ficou na página, o redirecionamento não veio.
    const desistir = setTimeout(() => {
      liberar();
      setErro(MENSAGEM_DO_GOOGLE);
    }, ESPERA_MAXIMA_MS);

    try {
      const resultado = await signIn.social({
        provider: "google",
        callbackURL: opcoes.callbackURL,
        newUserCallbackURL: opcoes.newUserCallbackURL,
        errorCallbackURL: opcoes.errorCallbackURL,
      });
      clearTimeout(desistir);
      // Sem `error` a resposta é a URL do Google para onde a página já está
      // indo; não mexa no botão nesse caso.
      if (resultado?.error) {
        liberar();
        setErro(MENSAGEM_DO_GOOGLE);
      }
    } catch {
      clearTimeout(desistir);
      liberar();
      setErro(MENSAGEM_DO_GOOGLE);
    }
  }

  return {
    entrarComGoogle,
    entrandoComGoogle,
    erro,
    limparErro: () => setErro(null),
  };
}
