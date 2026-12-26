import { OidcClient } from "oidc-client-ts";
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
 *
 * Otherwise the browser goes to the provider's end-session endpoint by way of `signOutViaPath`.
 * Authentik ignores a sign-out, and keeps the session, while the browser has a flow unfinished
 * there, and opening "Manage account" leaves one (#958). oidc-client-ts cannot add that step to
 * its own redirect, so this only has it build the request.
 */
export async function signOut(
  auth: Pick<AuthContextProps, "signoutRedirect" | "removeUser">,
  config: AppConfig,
  navigate: (url: string) => void = (url) => window.location.assign(url),
): Promise<void> {
  const idToken = storedIdToken(config);
  if (!idToken) {
    await auth.removeUser();
    return;
  }
  if (!config.signOutViaPath) {
    await auth.signoutRedirect();
    return;
  }

  await auth.removeUser();
  let url: string;
  try {
    const client = new OidcClient({
      authority: config.oidcIssuer,
      client_id: config.oidcClientId,
      redirect_uri: config.oidcRedirectUri,
      post_logout_redirect_uri: config.oidcRedirectUri,
    });
    const request = await client.createSignoutRequest({ id_token_hint: idToken });
    url = viaPath(new URL(request.url), config.signOutViaPath);
  } catch {
    // Most likely offline. The library then fails the same way, and the app shows its error.
    await auth.signoutRedirect({ id_token_hint: idToken });
    return;
  }
  navigate(url);
}

/** `target` moved into the `next` parameter of `path`, on the same host and without naming it. */
function viaPath(target: URL, path: string): string {
  const via = new URL(path, target.origin);
  via.searchParams.set("next", target.pathname + target.search);
  return via.toString();
}

/** The `id_token` oidc-client-ts would send, read from where it keeps the user. */
function storedIdToken(config: AppConfig): string | null {
  const stored = window.localStorage.getItem(
    `oidc.user:${config.oidcIssuer}:${config.oidcClientId}`,
  );
  if (!stored) return null;
  try {
    const user = JSON.parse(stored) as { id_token?: unknown } | null;
    return typeof user?.id_token === "string" && user.id_token ? user.id_token : null;
  } catch {
    return null;
  }
}
