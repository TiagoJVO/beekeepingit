import { ErrorResponse, User, UserManager } from "oidc-client-ts";
import type {
  CreateSignoutRequestArgs,
  INavigator,
  IWindow,
  NavigateResponse,
  SigninResponse,
  UserManagerSettings,
} from "oidc-client-ts";

/**
 * A failing renewal is retried for as long as the access token lasts, and this often at least, so
 * that one started on an expired token survives a blip too.
 */
const MIN_RENEWAL_RETRIES = 2;
const RENEWAL_RETRY_DELAY_MS = 5_000;
/** OAuth errors that blame the provider. Any other one refuses the refresh token for good. */
const PROVIDER_FAULTS = ["server_error", "temporarily_unavailable"];
/** How long sign-out waits for the provider to revoke the refresh token. */
const REVOCATION_TIMEOUT_MS = 5_000;

/**
 * oidc-client-ts's own manager, changed where this app needs it to be (NFR-SEC-1).
 *
 * The session is renewed with the refresh token only: the CSP and `X-Frame-Options` rule out the
 * library's iframe (#891). Sign-out, and a sign-in over an earlier session, revoke that token.
 * Sign-out reaches the provider's end-session endpoint by way of `signOutViaPath`, with that
 * endpoint's path and query in `next`.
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

  // Every tab shares the stored session, so another one can end, replace or renew it at any point
  // here. Each step goes on only while the store still holds what this renewal started with.
  private async renew(): Promise<User | null> {
    const stored = await this._loadUser();
    const sent = stored?.refresh_token;
    if (!sent) {
      await this.removeUser();
      return null;
    }
    const replaced = async () => {
      const now = await this._loadUser();
      // The refresh token is not rotated: a renewal elsewhere shows only in the access token.
      return now?.refresh_token !== sent || now?.access_token !== stored.access_token;
    };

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
        if (error instanceof ErrorResponse && !PROVIDER_FAULTS.includes(error.error ?? "")) {
          await this.removeUser();
          return null;
        }
        // Throwing puts the error screen over the whole app, losing anything not yet saved.
        if (retry >= MIN_RENEWAL_RETRIES && stored.expired !== false) throw error;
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

  // A sign-in over an earlier session would otherwise leave its refresh token redeemable (#889).
  // Not waited for, so it cannot hold up or fail the sign-in.
  protected override async _buildUser(response: SigninResponse, verifySub?: string): Promise<User> {
    const previous = (await this._loadUser().catch(() => null))?.refresh_token;
    const user = await super._buildUser(response, verifySub);
    if (previous && previous !== user.refresh_token) void this.revoke(previous);
    return user;
  }

  protected override async _signoutStart(
    args: CreateSignoutRequestArgs | undefined,
    handle: IWindow,
  ): Promise<NavigateResponse> {
    const user = await this._loadUser();
    // Read here, as the store is emptied before the request is built.
    const request = { id_token_hint: user?.id_token, ...args };
    // Forgotten before the revocation is waited for: a tab closed meanwhile leaves nothing behind.
    await this.storeUser(null);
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
