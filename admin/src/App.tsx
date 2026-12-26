import { useState } from "react";
import { AuthProvider } from "react-oidc-context";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { readConfig } from "./config/env";
import type { AppConfig } from "./config/env";
import { buildOidcConfig } from "./auth/oidcConfig";
import { AdminUserManager } from "./auth/adminUserManager";
import { AdminGuard } from "./auth/AdminGuard";
import { ConfigError } from "./components/ConfigError";

const queryClient = new QueryClient({
  defaultOptions: { queries: { retry: false, refetchOnWindowFocus: false } },
});

export function App() {
  const { config, missing } = readConfig();

  // Misconfiguration surfaces as a clear screen instead of a blank page or a crash.
  if (!config) {
    return <ConfigError missing={missing} />;
  }

  return <ConfiguredApp config={config} />;
}

function ConfiguredApp({ config }: { config: AppConfig }) {
  // Built once: the manager holds the renewal timers and the session.
  const [auth] = useState(() => {
    const { onSigninCallback, ...settings } = buildOidcConfig(config);
    const userManager = new AdminUserManager(settings, config.signOutViaPath);
    return { onSigninCallback, userManager };
  });

  return (
    <AuthProvider {...auth}>
      <QueryClientProvider client={queryClient}>
        <AdminGuard config={config} />
      </QueryClientProvider>
    </AuthProvider>
  );
}
