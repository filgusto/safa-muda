import { describe, expect, it } from "vitest";
import { googleConfigurado } from "./provedores-sociais.ts";

describe("googleConfigurado", () => {
  it("só vale com as duas credenciais", () => {
    expect(googleConfigurado({})).toBe(false);
    expect(googleConfigurado({ GOOGLE_CLIENT_ID: "id" })).toBe(false);
    expect(googleConfigurado({ GOOGLE_CLIENT_SECRET: "segredo" })).toBe(false);
    // `env_file` traz a linha comentada como string vazia em alguns casos.
    expect(
      googleConfigurado({
        GOOGLE_CLIENT_ID: "  ",
        GOOGLE_CLIENT_SECRET: "segredo",
      }),
    ).toBe(false);
    expect(
      googleConfigurado({
        GOOGLE_CLIENT_ID: "id.apps.googleusercontent.com",
        GOOGLE_CLIENT_SECRET: "segredo",
      }),
    ).toBe(true);
  });
});
