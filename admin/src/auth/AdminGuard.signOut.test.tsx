import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { User } from "oidc-client-ts";
import type { INavigator, UserManagerSettings } from "oidc-client-ts";
import { AuthProvider } from "react-oidc-context";
import { afterEach, describe, expect, it, vi } from "vitest";
import * as organizations from "../api/organizations";
import type { AppConfig } from "../config/env";
import { AdminGuard } from "./AdminGuard";
import { AdminUserManager } from "./adminUserManager";
import { buildOidcConfig } from "./oidcConfig";

const config: AppConfig = {
  oidcIssuer: "https://auth.example/o/bk/",
  oidcClientId: "beekeepingit-admin",
  oidcRedirectUri: "http://localhost:5174",
  apiBaseUrl: "https://app.example",
  accountUrl: "",
  signOutViaPath: "",
  quotasSeamEnabled: false,
};

afterEach(() => {
  window.localStorage.clear();
  vi.restoreAllMocks();
});

describe("AdminGuard during sign-out", () => {
  // A sign-in started here would replace the navigation that ends the provider's session (#1106).
  // The real provider and user manager, as only they say what the guard sees meanwhile.
  it("offers no sign-in while the browser is leaving for the provider", async () => {
    vi.spyOn(organizations, "getMyOrganization").mockResolvedValue({
      id: "o1",
      name: "Apiário Central",
      role: "user",
    });
    const navigate = vi.fn(() => new Promise<never>(() => {}));
    const redirect: INavigator = {
      prepare: () => Promise.resolve({ navigate, close: () => {} }),
      callback: () => Promise.resolve(),
    };
    const manager = new AdminUserManager(
      {
        ...(buildOidcConfig(config) as UserManagerSettings),
        automaticSilentRenew: false,
        metadata: {
          issuer: config.oidcIssuer,
          end_session_endpoint: "https://auth.example/end-session",
        },
      },
      "",
      redirect,
    );
    await manager.storeUser(
      new User({
        access_token: "access",
        id_token: "id-token",
        token_type: "Bearer",
        expires_at: Math.floor(Date.now() / 1000) + 600,
        profile: { sub: "u1", iss: config.oidcIssuer, aud: config.oidcClientId, exp: 0, iat: 0 },
      }),
    );

    render(
      <AuthProvider userManager={manager}>
        <QueryClientProvider client={new QueryClient()}>
          <AdminGuard config={config} />
        </QueryClientProvider>
      </AuthProvider>,
    );
    await userEvent.click(await screen.findByRole("button", { name: /sign out/i }));
    await waitFor(() => expect(navigate).toHaveBeenCalled());

    expect(screen.queryByRole("button", { name: /sign in/i })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /sign out/i })).not.toBeInTheDocument();
  });
});
