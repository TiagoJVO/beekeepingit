import { ErrorResponse, User, UserManager } from "oidc-client-ts";
import type {
  CreateSignoutRequestArgs,
  INavigator,
  IWindow,
  NavigateResponse,
  UserManagerSettings,
} from "oidc-client-ts";

/** A renewal starts 60 s before the access token expires, so its retries have to fit in that. */
const RENEWAL_RETRIES = 2;
const RENEWAL_RETRY_DELAY_MS = 5_000;
/** How long sign-out waits for the provider to revoke the refresh token. */
const REVOCATION_TIMEOUT_MS = 5_000;

/**
 * oidc-client-ts's own manager, changed where this app needs it to be (NFR-SEC-1).
 *
 * The session is renewed with the refresh token only: the CSP and `X-Frame-Options` rule out the
 * library's iframe (#891). Sign-out revokes that token, and reaches the provider's end-session
 * endpoint by way of `signOutViaPath`, with that endpoint's path and query in `next`.
 *
 * Authentik ignores a sign-out, and keeps the session, while the browser has a flow unfinished
 * there, and opening "Manage account" leaves one (#958). The library has no setting for a step
 * in between, so this rewrites the address it is about to open and leaves the rest to it.
 */
export class AdminUserManager extends UserManager {
  private renewal?: Promise<User | null>;

  constructor(
    settings: UserManagerSettings,
    private readonly signOutViaPath: string,
    redirectNavigator?: INavigator,
  ) {
    super(settings, redirectNavigator);
  }

  // The access token lasts 15 minutes and the refresh token hours, so coming back in between has
  // to renew before anyone decides this browser is signed out. The library's constructor calls
  // this before this class's fields exist: nothing may read one ahead of the first `await`.
  override async getUser(raiseEvent?: boolean): Promise<User | null> {
    const stored = await this._loadUser();
    // A renewal that fails leaves the expired user, which shows the login screen.
    if (stored?.expired && stored.refresh_token) await this.signinSilent().catch(() => {});
    return super.getUser(raiseEvent);
  }

  override signinSilent(): Promise<User | null> {
    this.renewal ??= this.renew().finally(() => {
      this.renewal = undefined;
    });
    return this.renewal;
  }

  // Every tab shares the stored session, so another one can end or replace it at any point here.
  // Each step goes on only while the store still holds the token this renewal started with.
  private async renew(): Promise<User | null> {
    const stored = await this._loadUser();
    const sent = stored?.refresh_token;
    if (!sent) {
      await this.removeUser();
      return null;
    }
    const replaced = async () => (await this._loadUser())?.refresh_token !== sent;

    for (let retry = 0; ; retry++) {
      if (await replaced()) return this.adoptStored();
      try {
        const response = await this._client.useRefreshToken({
          state: { ...stored, refresh_token: sent, data: stored.state },
          timeoutInSeconds: this.settings.silentRequestTimeoutInSeconds,
        });
        if (await replaced()) return this.adoptStored();
        const user = new User({ ...stored, ...response });
        await this.storeUser(user);
        await this._events.load(user);
        return user;
      } catch (error) {
        if (await replaced()) return this.adoptStored();
        if (error instanceof ErrorResponse && error.error === "invalid_grant") {
          await this.removeUser();
          return null;
        }
        if (retry === RENEWAL_RETRIES) throw error;
        await new Promise((resolve) => setTimeout(resolve, RENEWAL_RETRY_DELAY_MS));
      }
    }
  }

  private async adoptStored(): Promise<User | null> {
    const user = await this._loadUser();
    if (user) await this._events.load(user);
    else await this._events.unload();
    return user;
  }

  protected override async _signoutStart(
    args: CreateSignoutRequestArgs | undefined,
    handle: IWindow,
  ): Promise<NavigateResponse> {
    const user = await this._loadUser();
    // Kept here, as a renewal refused during the revocation would empty the store.
    const request = { id_token_hint: user?.id_token, ...args };
    if (user?.refresh_token) await this.revoke(user.refresh_token);

    if (!this.signOutViaPath) return super._signoutStart(request, handle);
    return super._signoutStart(request, {
      navigate: (params) =>
        handle.navigate({ ...params, url: viaPath(params.url, this.signOutViaPath) }),
      close: () => handle.close(),
    });
  }

  // Best effort, and through the token client: `revokeTokens()` writes the user back to the store
  // once the answer arrives, which may be after sign-out has removed it.
  private async revoke(refreshToken: string): Promise<void> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([
      this._client.revokeToken(refreshToken, "refresh_token").catch(() => {}),
      new Promise<void>((resolve) => {
        timer = setTimeout(resolve, REVOCATION_TIMEOUT_MS);
      }),
    ]);
    clearTimeout(timer);
  }
}

/** `url` moved into the `next` parameter of `path`, on the same host and without naming it. */
function viaPath(url: string, path: string): string {
  const target = new URL(url);
  const via = new URL(path, target.origin);
  via.searchParams.set("next", target.pathname + target.search);
  return via.toString();
}
