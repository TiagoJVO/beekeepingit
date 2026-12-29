import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import type { RenderResult } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { AuthContextProps } from "react-oidc-context";
import { AccessDenied } from "./AccessDenied";
import { AppShell } from "./AppShell";
import { ConfigError } from "./ConfigError";
import { ErrorScreen } from "./ErrorScreen";
import { Loading } from "./Loading";
import { LoginScreen } from "./LoginScreen";
import { OrganizationPicker } from "./OrganizationPicker";
import type { AppConfig } from "../config/env";
import * as organizations from "../api/organizations";
import * as members from "../api/members";
import { settleQueries } from "../test/settleQueries";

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

beforeEach(() => {
  useAuthMock.mockReturnValue({
    isAuthenticated: true,
    user: { access_token: "tok", profile: { sub: "u1" } } as unknown as AuthContextProps["user"],
  });
  vi.spyOn(organizations, "getOrganization").mockResolvedValue({
    data: { id: "o1", name: "Org", address: "1 Main St", role: "admin" },
    etag: '"v1"',
  });
  vi.spyOn(members, "listMembers").mockResolvedValue({
    data: [{ user_id: "m1", role: "user", status: "active" }],
    page: { next_cursor: null, limit: 50 },
  });
  vi.spyOn(members, "listMemberNames").mockResolvedValue({
    data: [{ user_id: "m1", name: "Rui" }],
    page: { next_cursor: null, limit: 50 },
  });
});

afterEach(() => {
  vi.clearAllMocks();
});

async function renderShell(): Promise<RenderResult> {
  const queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const view = render(
    <QueryClientProvider client={queryClient}>
      <AppShell
        config={config}
        userName="Ada"
        orgName="Org"
        orgId="o1"
        accountUrl={config.accountUrl}
        onSignOut={vi.fn()}
      />
    </QueryClientProvider>,
  );
  await settleQueries(queryClient);
  return view;
}

function renderPicker() {
  const query = { isLoading: false, isError: false, hasNextPage: false };
  return render(
    <OrganizationPicker
      organizations={[{ id: "o1", name: "Org", member_count: 1 }]}
      query={query as unknown as Parameters<typeof OrganizationPicker>[0]["query"]}
      search=""
      onSearchChange={vi.fn()}
      onSelect={vi.fn()}
      userName="Ada"
      onSignOut={vi.fn()}
    />,
  );
}

const logo = () => screen.getByRole("img", { name: "BeekeepingIT by Melargil" });
const honey = () => [...document.querySelectorAll(".btn-primary")].map((b) => b.textContent);

/** The button is labelled in words, with a decorative icon beside them. */
function expectIcon(control: HTMLElement): void {
  expect(control.querySelector("svg")).toHaveAttribute("aria-hidden", "true");
}

describe("the product logo (#1086)", () => {
  it.each([
    ["sign-in", <LoginScreen onSignIn={vi.fn()} />],
    ["loading", <Loading message="Wait" />],
    ["access denied", <AccessDenied reason="not-admin" onSignOut={vi.fn()} />],
    ["error", <ErrorScreen heading="Oh" message="No" />],
    ["configuration error", <ConfigError missing={["VITE_X"]} />],
  ])("is on the %s screen", (_screen, element) => {
    render(element);

    expect(logo()).toBeInTheDocument();
  });

  it("is in the shell's header, with the app's area named beside it", async () => {
    await renderShell();

    expect(screen.getByRole("banner")).toContainElement(logo());
    expect(screen.getByRole("banner")).toHaveTextContent("Admin");
  });

  it("is in the picker's header", () => {
    renderPicker();

    expect(screen.getByRole("banner")).toContainElement(logo());
  });
});

describe("one honey button per view (#1086)", () => {
  it("in the shell it is the one that creates: Send invitation", async () => {
    await renderShell();

    expect(honey()).toEqual(["Send invitation"]);
    expect(screen.getByRole("button", { name: "Save changes" })).toHaveClass("btn-secondary");
    expect(screen.getByRole("button", { name: "Discard changes" })).toHaveClass("btn-quiet");
  });

  it("the picker has none", () => {
    renderPicker();

    expect(honey()).toEqual([]);
  });
});

describe("icons beside their labels (docs/brand/icons.md)", () => {
  it("marks manage account and remove, in the row and in the dialog", async () => {
    await renderShell();

    expectIcon(screen.getByRole("link", { name: "Manage account" }));
    const remove = screen.getByRole("button", { name: /^remove .*rui/i });
    expectIcon(remove);
    await userEvent.click(remove);
    expectIcon(screen.getByRole("button", { name: "Remove member" }));
  });

  it("marks search", () => {
    renderPicker();

    expectIcon(screen.getByRole("button", { name: "Search" }));
  });
});

describe("the roster as stacked rows on a phone (#1087)", () => {
  // `display: block` drops the implicit table roles in some browsers; explicit ones stay.
  it("states its table roles explicitly", async () => {
    await renderShell();

    const table = screen.getByRole("table", { name: /current members/i });
    expect(table).toHaveAttribute("role", "table");
    const roles = (selector: string) =>
      new Set([...table.querySelectorAll(selector)].map((e) => e.getAttribute("role")));
    expect(roles("thead, tbody")).toEqual(new Set(["rowgroup"]));
    expect(roles("tr")).toEqual(new Set(["row"]));
    expect(roles("th")).toEqual(new Set(["columnheader"]));
    expect(roles("td")).toEqual(new Set(["cell"]));
  });
});
