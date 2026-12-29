import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { render, screen, waitFor } from "@testing-library/react";
import type { RenderResult } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { axe } from "jest-axe";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { AuthContextProps } from "react-oidc-context";
import { AdminGuard } from "./AdminGuard";
import { ApiError } from "../api/client";
import type { AppConfig } from "../config/env";
import * as organizations from "../api/organizations";
import * as members from "../api/members";
import * as profile from "../api/profile";
import i18n from "../i18n";
import { settleQueries } from "../test/settleQueries";

// --- Mock the OIDC auth context. Each test sets the return value of useAuth. ---
const useAuthMock = vi.fn<() => Partial<AuthContextProps>>();
vi.mock("react-oidc-context", () => ({
  useAuth: () => useAuthMock(),
}));

const config: AppConfig = {
  oidcIssuer: "https://auth.example/o/bk/",
  oidcClientId: "beekeepingit-admin",
  oidcRedirectUri: "http://localhost:5174",
  apiBaseUrl: "https://app.example",
  accountUrl: "https://auth.example/if/user/#/settings",
  signOutViaPath: "",
  quotasSeamEnabled: false,
};

const signinRedirect = vi.fn();
const signoutRedirect = vi.fn();
const removeUser = vi.fn();

function authenticatedAs(name: string): Partial<AuthContextProps> {
  return authenticatedWith({ name });
}

function authenticatedWith(profile: Record<string, string>): Partial<AuthContextProps> {
  return {
    isLoading: false,
    error: undefined,
    isAuthenticated: true,
    // Minimal User shape the guard reads.
    user: { access_token: "tok", profile } as unknown as AuthContextProps["user"],
    signinRedirect,
    signoutRedirect,
    removeUser,
  };
}

let queryClient: QueryClient;
/** Wait for the requests an action started, as the render helper does for the first ones. */
const settle = () => settleQueries(queryClient);

async function renderGuard({ settle = true } = {}): Promise<RenderResult> {
  queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const view = render(
    <QueryClientProvider client={queryClient}>
      <AdminGuard config={config} />
    </QueryClientProvider>,
  );
  if (settle) await settleQueries(queryClient);
  return view;
}

const getProfile = vi.spyOn(profile, "getProfile");
beforeEach(() => {
  getProfile.mockResolvedValue({ locale: null });
  vi.spyOn(members, "listMemberNames").mockResolvedValue({
    data: [],
    page: { next_cursor: null, limit: 50 },
  });
});

afterEach(async () => {
  await i18n.changeLanguage("en-GB");
  window.localStorage.clear();
  vi.clearAllMocks();
});

describe("AdminGuard", () => {
  it("shows the login screen when unauthenticated and starts sign-in on click", async () => {
    useAuthMock.mockReturnValue({
      isLoading: false,
      isAuthenticated: false,
      signinRedirect,
      signoutRedirect,
    });

    await renderGuard();

    expect(screen.getByRole("heading", { name: /sign in to the admin app/i })).toBeInTheDocument();
    await userEvent.click(screen.getByRole("button", { name: /sign in/i }));
    expect(signinRedirect).toHaveBeenCalledOnce();
  });

  it("ALLOWS an admin: renders the guarded shell (NFR-ROL-1)", async () => {
    useAuthMock.mockReturnValue(authenticatedAs("Ana Admin"));
    vi.spyOn(organizations, "getMyOrganization").mockResolvedValue({
      id: "o1",
      name: "Apiário Central",
      role: "admin",
    });
    vi.spyOn(organizations, "getOrganization").mockResolvedValue({
      data: { id: "o1", name: "Apiário Central", address: "Rua das Flores 1", role: "admin" },
      etag: '"v1"',
    });

    await renderGuard();

    expect(
      await screen.findByText(/signed in as \u2068ana admin\u2069 · apiário central/i),
    ).toBeInTheDocument();
    expect(screen.getByText(/signed in as admin/i)).toBeInTheDocument();
    // The shell's first administrative screen is organization management (#73).
    expect(
      await screen.findByRole("heading", { name: /organisation details/i }),
    ).toBeInTheDocument();
  });

  it("DENIES a non-admin (user role) with a clear message (NFR-ROL-1)", async () => {
    useAuthMock.mockReturnValue(authenticatedAs("Uwe User"));
    vi.spyOn(organizations, "getMyOrganization").mockResolvedValue({
      id: "o1",
      name: "Apiário Central",
      role: "user",
    });

    await renderGuard();

    expect(
      await screen.findByRole("heading", { name: /admin access required/i }),
    ).toBeInTheDocument();
    expect(screen.queryByRole("heading", { name: /welcome/i })).not.toBeInTheDocument();
  });

  it("DENIES with a no-organization message on a 404 (genuinely not a platform operator either)", async () => {
    useAuthMock.mockReturnValue(authenticatedAs("New User"));
    vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
      new ApiError("not-found", 404, "no membership"),
    );
    // The operator-detection call (#469): a 403 here means this caller has no organization AND
    // is not a platform operator — the pre-existing "no organization" denial, unchanged.
    vi.spyOn(organizations, "listOrganizations").mockRejectedValue(
      new ApiError("forbidden", 403, "not a platform operator"),
    );

    await renderGuard();

    expect(await screen.findByText(/not a member of any organisation/i)).toBeInTheDocument();
    expect(getProfile).not.toHaveBeenCalled();
  });

  describe("platform operator (#469, D-32)", () => {
    function operatorOrgs(): organizations.OrganizationList {
      return {
        data: [
          { id: "org-a", name: "Apiário Alfa", member_count: 3 },
          { id: "org-b", name: "Apiário Beta", member_count: 7 },
        ],
        page: { next_cursor: null, limit: 50 },
      };
    }

    it("shows the organization picker for a verified operator (no membership, GET /organizations succeeds)", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Opal Operator"));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockResolvedValue(operatorOrgs());

      await renderGuard();

      expect(
        await screen.findByRole("heading", { name: /choose an organisation to administer/i }),
      ).toBeInTheDocument();
      expect(screen.getByRole("button", { name: /apiário alfa/i })).toBeInTheDocument();
      expect(screen.getByRole("button", { name: /apiário beta/i })).toBeInTheDocument();
      // The organization-tier "admin access required"/"no organization" screens never render here.
      expect(
        screen.queryByRole("heading", { name: /admin access required/i }),
      ).not.toBeInTheDocument();
    });

    it("selecting an organization drives the detail screens with THAT org's data and shows the persistent operator banner", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Opal Operator"));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockResolvedValue(operatorOrgs());
      const getOrgById = vi.spyOn(organizations, "getOrganizationById").mockResolvedValue({
        data: { id: "org-b", name: "Apiário Beta", address: "Rua B", role: "admin" },
        etag: '"v1"',
      });
      vi.spyOn(members, "listMembers").mockResolvedValue({
        data: [],
        page: { next_cursor: null, limit: 50 },
      });

      await renderGuard();

      await userEvent.click(await screen.findByRole("button", { name: /apiário beta/i }));
      await settle();

      // The banner names the SELECTED org and is visible alongside the detail screens.
      const banner = await screen.findByRole("status");
      expect(banner).toHaveTextContent(/platform operator view/i);
      expect(banner).toHaveTextContent(/apiário beta/i);

      // The org-settings screen reads the SELECTED org (org-b) via /organizations/{orgId}, never
      // "my organization" — proving the selected org drives the detail screens, not "my org".
      await waitFor(() => expect(getOrgById).toHaveBeenCalledWith(expect.anything(), "org-b"));
      expect(await screen.findByDisplayValue("Apiário Beta")).toBeInTheDocument();
    });

    // The services refuse an operator they have no user record for, and only GET /profile creates
    // one (#899). A brand-new operator must get it before opening an organization.
    it("creates the operator's own user record before showing the picker", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Opal Operator"));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockResolvedValue(operatorOrgs());
      let finish = (): void => undefined;
      getProfile.mockReturnValue(
        new Promise((resolve) => (finish = () => resolve({ locale: null }))),
      );

      await renderGuard({ settle: false });

      await waitFor(() => expect(getProfile).toHaveBeenCalledOnce());
      expect(screen.queryByRole("button", { name: /apiário alfa/i })).not.toBeInTheDocument();
      finish();
      expect(await screen.findByRole("button", { name: /apiário alfa/i })).toBeInTheDocument();
    });

    it("shows a retryable error when that record cannot be created", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Opal Operator"));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockResolvedValue(operatorOrgs());
      getProfile.mockRejectedValueOnce(new ApiError("network", 0, "offline"));

      await renderGuard();

      await userEvent.click(await screen.findByRole("button", { name: /try again|retry/i }));
      await settle();
      expect(await screen.findByRole("button", { name: /apiário alfa/i })).toBeInTheDocument();
      expect(getProfile).toHaveBeenCalledTimes(2);
    });

    it("switching organizations returns the operator to the picker", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Opal Operator"));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockResolvedValue(operatorOrgs());
      vi.spyOn(organizations, "getOrganizationById").mockResolvedValue({
        data: { id: "org-b", name: "Apiário Beta", address: "Rua B", role: "admin" },
        etag: '"v1"',
      });
      vi.spyOn(members, "listMembers").mockResolvedValue({
        data: [],
        page: { next_cursor: null, limit: 50 },
      });

      await renderGuard();

      await userEvent.click(await screen.findByRole("button", { name: /apiário beta/i }));
      await settle();
      await screen.findByText(/platform operator view/i);

      await userEvent.click(screen.getByRole("button", { name: /switch organisation/i }));
      await settle();

      expect(
        await screen.findByRole("heading", { name: /choose an organisation to administer/i }),
      ).toBeInTheDocument();
    });

    it("shows a retryable error when the operator-detection call fails on the network", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Opal Operator"));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockRejectedValue(
        new ApiError("network", 0, "offline"),
      );

      await renderGuard();

      expect(
        await screen.findByRole("heading", { name: /could not verify your access/i }),
      ).toBeInTheDocument();
      expect(screen.getByText(/could not reach the server/i)).toBeInTheDocument();
    });

    it("the organization picker has no automatically-detectable accessibility violations", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Opal Operator"));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockResolvedValue(operatorOrgs());

      const { container } = await renderGuard();
      await screen.findByRole("heading", { name: /choose an organisation to administer/i });

      expect(await axe(container)).toHaveNoViolations();
    });

    it("the operator-context banner + detail screens have no automatically-detectable accessibility violations", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Opal Operator"));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockResolvedValue(operatorOrgs());
      vi.spyOn(organizations, "getOrganizationById").mockResolvedValue({
        data: { id: "org-b", name: "Apiário Beta", address: "Rua B", role: "admin" },
        etag: '"v1"',
      });
      vi.spyOn(members, "listMembers").mockResolvedValue({
        data: [],
        page: { next_cursor: null, limit: 50 },
      });

      const { container } = await renderGuard();
      await userEvent.click(await screen.findByRole("button", { name: /apiário beta/i }));
      await settle();
      await screen.findByText(/platform operator view/i);

      expect(await axe(container)).toHaveNoViolations();
    });
  });

  describe("signing out", () => {
    beforeEach(() => {
      vi.spyOn(organizations, "getMyOrganization").mockResolvedValue({
        id: "o1",
        name: "Org",
        role: "user",
      });
    });

    it("signs the denied user out on request", async () => {
      window.localStorage.setItem(
        `oidc.user:${config.oidcIssuer}:${config.oidcClientId}`,
        JSON.stringify({ id_token: "id-token" }),
      );
      useAuthMock.mockReturnValue(authenticatedAs("Uwe User"));

      await renderGuard();
      await userEvent.click(screen.getByRole("button", { name: /sign out/i }));

      expect(signoutRedirect).toHaveBeenCalledOnce();
    });

    // The provider answers 400 to a sign-out it cannot match to a session (#831).
    it("signs out locally when another tab already ended the session", async () => {
      useAuthMock.mockReturnValue(authenticatedAs("Uwe User"));

      await renderGuard();
      await userEvent.click(screen.getByRole("button", { name: /sign out/i }));

      expect(removeUser).toHaveBeenCalledOnce();
      expect(signoutRedirect).not.toHaveBeenCalled();
    });
  });

  describe("the signed-in person's name (#838)", () => {
    beforeEach(() => {
      vi.spyOn(organizations, "getMyOrganization").mockResolvedValue({
        id: "o1",
        name: "Org",
        role: "admin",
      });
      vi.spyOn(organizations, "getOrganization").mockResolvedValue({
        data: { id: "o1", name: "Org", address: "1 Main St", role: "admin" },
        etag: '"v1"',
      });
      vi.spyOn(members, "listMembers").mockResolvedValue({
        data: [],
        page: { next_cursor: null, limit: 50 },
      });
    });

    const preferred_username = "federated-0123456789abcdef0123456789abcdef";

    it.each([
      ["no name", { preferred_username, email: "ana@hive.example" }],
      ["a blank name", { preferred_username, name: " ", email: "ana@hive.example" }],
    ])("greets a person with %s by email, never by username", async (_case, claims) => {
      useAuthMock.mockReturnValue(authenticatedWith(claims));

      const { container } = await renderGuard();

      expect(
        screen.getByText("Signed in as \u2068ana@hive.example\u2069 · Org"),
      ).toBeInTheDocument();
      expect(container).not.toHaveTextContent(/federated-/);
    });

    it.each([
      ["en-GB", "Signed in as \u2068unnamed account\u2069 · Org"],
      ["pt-PT", "Sessão iniciada como \u2068conta sem nome\u2069 · Org"],
    ])("has a localized text when there is no email either (%s)", async (locale, expected) => {
      useAuthMock.mockReturnValue(authenticatedWith({ preferred_username }));
      await i18n.changeLanguage(locale);

      await renderGuard();

      expect(screen.getByText(expected)).toBeInTheDocument();
    });
  });

  it("shows an auth error with a retry that restarts sign-in", async () => {
    useAuthMock.mockReturnValue({
      isLoading: false,
      error: new Error("token exchange failed") as AuthContextProps["error"],
      isAuthenticated: false,
      signinRedirect,
      signoutRedirect,
    });

    await renderGuard();

    expect(await screen.findByRole("heading", { name: /sign-in failed/i })).toBeInTheDocument();
    await userEvent.click(screen.getByRole("button", { name: /try again/i }));
    expect(signinRedirect).toHaveBeenCalledOnce();
  });

  it("shows a retryable access error when the role lookup fails on the network", async () => {
    useAuthMock.mockReturnValue(authenticatedAs("Ann Admin"));
    vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
      new ApiError("network", 0, "offline"),
    );

    await renderGuard();

    expect(
      await screen.findByRole("heading", { name: /could not verify your access/i }),
    ).toBeInTheDocument();
    expect(screen.getByText(/could not reach the server/i)).toBeInTheDocument();
  });

  it("the admin shell has no automatically-detectable accessibility violations", async () => {
    useAuthMock.mockReturnValue(authenticatedAs("Ana Admin"));
    vi.spyOn(organizations, "getMyOrganization").mockResolvedValue({
      id: "o1",
      name: "Org",
      role: "admin",
    });
    vi.spyOn(organizations, "getOrganization").mockResolvedValue({
      data: { id: "o1", name: "Org", address: "1 Main St", role: "admin" },
      etag: '"v1"',
    });

    const { container } = await renderGuard();
    await screen.findByRole("heading", { name: /organisation details/i });

    expect(await axe(container)).toHaveNoViolations();
  });

  describe("the account's language (#1087, D-34)", () => {
    function signedInAsAdmin(): void {
      useAuthMock.mockReturnValue(authenticatedWith({ sub: "u1", name: "Ana Admin" }));
      vi.spyOn(organizations, "getMyOrganization").mockResolvedValue({
        id: "o1",
        name: "Org",
        role: "admin",
      });
      vi.spyOn(organizations, "getOrganization").mockResolvedValue({
        data: { id: "o1", name: "Org", address: "1 Main St", role: "admin" },
        etag: '"v1"',
      });
      vi.spyOn(members, "listMembers").mockResolvedValue({
        data: [],
        page: { next_cursor: null, limit: 50 },
      });
    }

    it("wins over the browser's, on the screen and in the tab's title", async () => {
      signedInAsAdmin();
      getProfile.mockResolvedValue({ locale: "pt-PT" });

      await renderGuard();

      expect(
        await screen.findByRole("heading", { name: "Dados da organização" }),
      ).toBeInTheDocument();
      expect(document.documentElement.lang).toBe("pt-PT");
      expect(document.title).toBe("Administração BeekeepingIT");
    });

    it.each([
      ["the record was never edited", null],
      ["it is one the app does not ship", "fr-FR"],
    ])("leaves the browser's when %s", async (_case, locale) => {
      signedInAsAdmin();
      getProfile.mockResolvedValue({ locale });
      await i18n.changeLanguage("pt-PT");

      await renderGuard();

      expect(
        await screen.findByRole("heading", { name: "Dados da organização" }),
      ).toBeInTheDocument();
    });

    it("leaves the shell usable when the profile cannot be read", async () => {
      signedInAsAdmin();
      getProfile.mockRejectedValue(new ApiError("network", 0, "offline"));

      await renderGuard();

      expect(getProfile).toHaveBeenCalled();
      expect(
        await screen.findByRole("heading", { name: /organisation details/i }),
      ).toBeInTheDocument();
      expect(screen.queryByRole("alert")).not.toBeInTheDocument();
    });

    it("is applied for an operator too, from the one profile request", async () => {
      useAuthMock.mockReturnValue(authenticatedWith({ sub: "u1", name: "Opal Operator" }));
      vi.spyOn(organizations, "getMyOrganization").mockRejectedValue(
        new ApiError("not-found", 404, "no membership"),
      );
      vi.spyOn(organizations, "listOrganizations").mockResolvedValue({
        data: [{ id: "org-a", name: "Apiário Alfa", member_count: 3 }],
        page: { next_cursor: null, limit: 50 },
      });
      getProfile.mockResolvedValue({ locale: "pt-PT" });

      await renderGuard();

      expect(
        await screen.findByRole("heading", { name: "Escolha uma organização para administrar" }),
      ).toBeInTheDocument();
      expect(getProfile).toHaveBeenCalledOnce();
    });
  });
});
