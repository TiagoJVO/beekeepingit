import type { AuthContextProps } from "react-oidc-context";
import type { AppConfig } from "../config/env";

/**
 * Sign out, returning the person to the app's own login screen (NFR-SEC-1).
 *
 * The browser's tabs share one stored session. When another tab has already signed out, the store
 * is empty and there is no `id_token` left to identify the session with. The provider answers a
 * sign-out without one with a 400 page (auth.md §8.18, #831), so this tab only forgets its own
 * copy. The other tab was the one to end the session at the provider. Sending this tab's own old
 * token instead is no better: with no session, the provider asks for a sign-in first.
 */
export async function signOut(
  auth: Pick<AuthContextProps, "signoutRedirect" | "removeUser">,
  config: AppConfig,
): Promise<void> {
  if (hasStoredIdToken(config)) {
    await auth.signoutRedirect();
  } else {
    await auth.removeUser();
  }
}

/** Whether oidc-client-ts would find an `id_token` to send, read from where it keeps the user. */
function hasStoredIdToken(config: AppConfig): boolean {
  const stored = window.localStorage.getItem(
    `oidc.user:${config.oidcIssuer}:${config.oidcClientId}`,
  );
  if (!stored) return false;
  try {
    const user = JSON.parse(stored) as { id_token?: unknown } | null;
    return Boolean(user?.id_token);
  } catch {
    return false;
  }
}
