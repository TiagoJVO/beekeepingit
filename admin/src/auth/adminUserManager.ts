import { UserManager } from "oidc-client-ts";
import type {
  CreateSignoutRequestArgs,
  INavigator,
  IWindow,
  NavigateResponse,
  UserManagerSettings,
} from "oidc-client-ts";

/**
 * oidc-client-ts's own manager, whose sign-out reaches the provider's end-session endpoint by way
 * of `signOutViaPath`, with that endpoint's path and query in `next` (NFR-SEC-1).
 *
 * Authentik ignores a sign-out, and keeps the session, while the browser has a flow unfinished
 * there, and opening "Manage account" leaves one (#958). The library has no setting for a step
 * in between, so this rewrites the address it is about to open and leaves the rest to it.
 */
export class AdminUserManager extends UserManager {
  constructor(
    settings: UserManagerSettings,
    private readonly signOutViaPath: string,
    redirectNavigator?: INavigator,
  ) {
    super(settings, redirectNavigator);
  }

  protected override _signoutStart(
    args: CreateSignoutRequestArgs | undefined,
    handle: IWindow,
  ): Promise<NavigateResponse> {
    if (!this.signOutViaPath) return super._signoutStart(args, handle);
    return super._signoutStart(args, {
      navigate: (params) =>
        handle.navigate({ ...params, url: viaPath(params.url, this.signOutViaPath) }),
      close: () => handle.close(),
    });
  }
}

/** `url` moved into the `next` parameter of `path`, on the same host and without naming it. */
function viaPath(url: string, path: string): string {
  const target = new URL(url);
  const via = new URL(path, target.origin);
  via.searchParams.set("next", target.pathname + target.search);
  return via.toString();
}
