import { afterEach, describe, expect, it, vi } from "vitest";
import { render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { axe } from "jest-axe";
import { useState } from "react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { AuthContextProps } from "react-oidc-context";
import { OrganizationPicker } from "./OrganizationPicker";
import { useOrganizations } from "../hooks/useOrganizations";
import { ApiError } from "../api/client";
import type { AppConfig } from "../config/env";
import * as organizations from "../api/organizations";
import type { OrganizationSummary } from "../api/organizations";
import * as profile from "../api/profile";
import { settleQueries } from "../test/settleQueries";

// Mock the OIDC auth context, same convention as the other component tests in this app.
const useAuthMock = vi.fn<() => Partial<AuthContextProps>>();
vi.mock("react-oidc-context", () => ({
  useAuth: () => useAuthMock(),
}));

const config: AppConfig = {
  oidcIssuer: "https://auth.example/o/bk/",
  oidcClientId: "beekeepingit-admin",
  oidcRedirectUri: "http://localhost:5174",
  apiBaseUrl: "https://app.example",
  accountUrl: "",
  signOutViaPath: "",
  quotasSeamEnabled: false,
};

function authenticated(): Partial<AuthContextProps> {
  return {
    isLoading: false,
    isAuthenticated: true,
    user: { access_token: "tok", profile: { sub: "op-1" } } as AuthContextProps["user"],
  };
}

// A thin harness wiring the real `useOrganizations` hook into `OrganizationPicker` — search
// state lives at the caller (mirroring `AdminGuard`), so this is exactly how the app composes
// the two, rather than hand-mocking the hook's return shape.
function Harness({
  onSelect,
  onSignOut,
}: {
  onSelect: (org: OrganizationSummary) => void;
  onSignOut: () => void;
}) {
  const [search, setSearch] = useState("");
  const { query, organizations: orgs } = useOrganizations(config, { enabled: true, search });
  return (
    <OrganizationPicker
      organizations={orgs}
      query={query}
      search={search}
      onSearchChange={setSearch}
      onSelect={onSelect}
      userName="Opal Operator"
      onSignOut={onSignOut}
    />
  );
}

let queryClient: QueryClient;
/** Wait for the requests an action started, as the render helper does for the first ones. */
const settle = () => settleQueries(queryClient);

async function renderPicker(onSelect = vi.fn(), onSignOut = vi.fn()) {
  vi.spyOn(profile, "getProfile").mockResolvedValue({ locale: null });
  useAuthMock.mockReturnValue(authenticated());
  queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const view = render(
    <QueryClientProvider client={queryClient}>
      <Harness onSelect={onSelect} onSignOut={onSignOut} />
    </QueryClientProvider>,
  );
  await settleQueries(queryClient);
  return view;
}

afterEach(() => {
  vi.clearAllMocks();
});

describe("OrganizationPicker", () => {
  // A right-to-left name would otherwise reorder the sentence after it (#845).
  it("isolates the operator's name in the intro", async () => {
    vi.spyOn(organizations, "listOrganizations").mockResolvedValue({
      data: [],
      page: { next_cursor: null, limit: 50 },
    });

    await renderPicker();

    expect(screen.getByText(/signed in as \u2068Opal Operator\u2069\./i)).toBeInTheDocument();
  });

  it("lists organizations and lets the operator select one (#469)", async () => {
    vi.spyOn(organizations, "listOrganizations").mockResolvedValue({
      data: [
        { id: "org-a", name: "Apiário Alfa", member_count: 3 },
        { id: "org-b", name: "Apiário Beta", member_count: 7 },
      ],
      page: { next_cursor: null, limit: 50 },
    });
    const onSelect = vi.fn();

    await renderPicker(onSelect);

    const row = await screen.findByRole("button", { name: /apiário alfa/i });
    await userEvent.click(row);

    expect(onSelect).toHaveBeenCalledWith(
      expect.objectContaining({ id: "org-a", name: "Apiário Alfa" }),
    );
  });

  it("submits a search and refetches filtered by it, restarting pagination", async () => {
    const list = vi.spyOn(organizations, "listOrganizations").mockResolvedValue({
      data: [{ id: "org-a", name: "Apiário Alfa", member_count: 3 }],
      page: { next_cursor: null, limit: 50 },
    });

    await renderPicker();

    await screen.findByRole("button", { name: /apiário alfa/i });
    await userEvent.type(screen.getByLabelText(/search organisations/i), "Alfa");
    await userEvent.click(screen.getByRole("button", { name: /^search$/i }));
    await settle();

    await waitFor(() =>
      expect(list).toHaveBeenLastCalledWith(expect.anything(), { cursor: null, q: "Alfa" }),
    );
    // The operator's user record is ensured once, not on every search (#899).
    await screen.findByRole("button", { name: /apiário alfa/i });
    expect(profile.getProfile).toHaveBeenCalledOnce();
  });

  it("loads the next page on demand (cursor pagination)", async () => {
    const list = vi
      .spyOn(organizations, "listOrganizations")
      .mockResolvedValueOnce({
        data: [{ id: "org-a", name: "Apiário Alfa", member_count: 3 }],
        page: { next_cursor: "cursor-2", limit: 50 },
      })
      .mockResolvedValueOnce({
        data: [{ id: "org-b", name: "Apiário Beta", member_count: 7 }],
        page: { next_cursor: null, limit: 50 },
      });

    await renderPicker();

    await screen.findByRole("button", { name: /apiário alfa/i });
    await userEvent.click(screen.getByRole("button", { name: /load more organisations/i }));
    await settle();

    await screen.findByRole("button", { name: /apiário beta/i });
    expect(list).toHaveBeenCalledTimes(2);
  });

  it("shows a retryable error when the list fails to load (keyboard-operable retry)", async () => {
    vi.spyOn(organizations, "listOrganizations").mockRejectedValue(
      new ApiError("network", 0, "offline"),
    );

    await renderPicker();

    expect(await screen.findByRole("alert")).toHaveTextContent(/could not reach the server/i);
    expect(screen.getByRole("button", { name: /try again/i })).toBeInTheDocument();
  });

  it("shows an empty state when no organizations match the search", async () => {
    vi.spyOn(organizations, "listOrganizations").mockResolvedValue({
      data: [],
      page: { next_cursor: null, limit: 50 },
    });

    await renderPicker();

    expect(await screen.findByText(/no organisations match/i)).toBeInTheDocument();
  });

  it("has no automatically-detectable accessibility violations", async () => {
    vi.spyOn(organizations, "listOrganizations").mockResolvedValue({
      data: [{ id: "org-a", name: "Apiário Alfa", member_count: 3 }],
      page: { next_cursor: null, limit: 50 },
    });

    const { container } = await renderPicker();
    await screen.findByRole("button", { name: /apiário alfa/i });

    expect(await axe(container)).toHaveNoViolations();
  });
});
