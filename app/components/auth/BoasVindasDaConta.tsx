"use client";

import { useEffect } from "react";

/**
 * Banner de boas-vindas da primeira visita a "Minha conta".
 *
 * Aparece só quando a página é aberta com `?boas-vindas=1`, parâmetro que o
 * login com Google acrescenta ao `newUserCallbackURL` (a primeira entrada de
 * uma conta nova). Depois de exibido, o parâmetro sai do endereço, então
 * recarregar a página ou voltar a ela não mostra o aviso outra vez.
 */
export function BoasVindasDaConta() {
  useEffect(() => {
    const url = new URL(window.location.href);
    if (!url.searchParams.has("boas-vindas")) return;
    url.searchParams.delete("boas-vindas");
    // replaceState, e não router.replace: não refaz a requisição ao servidor,
    // então o banner já renderizado continua na tela.
    window.history.replaceState(window.history.state, "", url);
  }, []);

  return (
    <aside
      role="status"
      className="mb-10 rounded-lg border-l-4 border-emerald-500/30 bg-emerald-500/5 p-4 text-sm leading-[1.7] text-emerald-900 dark:text-emerald-200"
    >
      <p className="font-semibold">Boas-vindas ao Safa Muda!</p>
      <p>
        Esta é a página da sua conta. Aqui você cadastra seus dados, define o
        que fica público no seu perfil e, se quiser, exclui a conta. Pode
        voltar aqui quando quiser pelo menu do usuário.
      </p>
      <p className="mt-2">
        Para começar a explorar, clique no logo{" "}
        <strong>Safa Muda</strong> no topo da página e vá para a página
        inicial.
      </p>
    </aside>
  );
}
