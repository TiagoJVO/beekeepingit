import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { render, screen, waitFor, within } from "@testing-library/react";
import type { RenderResult } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { axe } from "jest-axe";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { AuthContextProps } from "react-oidc-context";
import { MemberManagement } from "./MemberManagement";
import { ApiError } from "../api/client";
import type { AppConfig } from "../config/env";
import * as members from "../api/members";
import type { Member, MemberList, MemberName } from "../api/members";
import i18n from "../i18n";
import { settleQueries } from "../test/settleQueries";

// The screen is only ever reached by an authenticated admin — mock the OIDC auth context.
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

const adminMember: Member = { user_id: "user-ada", role: "admin", status: "active" };
const plainMember: Member = { user_id: "user-bob", role: "user", status: "active" };

function page(data: Member[], nextCursor: string | null = null): MemberList {
  return { data, page: { next_cursor: nextCursor, limit: 50 } };
}

function authenticated(): Partial<AuthContextProps> {
  return {
    isLoading: false,
    isAuthenticated: true,
    user: {
      access_token: "tok",
      profile: { sub: "user-ada", name: "Ana Admin" },
    } as AuthContextProps["user"],
  };
}

let queryClient: QueryClient;
/** Wait for the requests an action started, as the render helper does for the first ones. */
const settle = () => settleQueries(queryClient);

async function renderMembers(): Promise<RenderResult> {
  queryClient = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  const view = render(
    <QueryClientProvider client={queryClient}>
      <MemberManagement config={config} orgId="org-1" />
    </QueryClientProvider>,
  );
  await settleQueries(queryClient);
  return view;
}

// Members have no name unless a test gives them one, so rows read "Member <id>".
const listMemberNames = vi.spyOn(members, "listMemberNames");
beforeEach(() => {
  listMemberNames.mockResolvedValue({ data: [], page: { next_cursor: null, limit: 50 } });
});

function names(...data: MemberName[]) {
  return { data, page: { next_cursor: null, limit: 50 } };
}

afterEach(async () => {
  await i18n.changeLanguage("en-GB");
  vi.clearAllMocks();
});

describe("MemberManagement — roster (NFR-ROL-2)", () => {
  it("renders the organization's members in an accessible table", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));

    await renderMembers();

    const table = await screen.findByRole("table", { name: /current members/i });
    expect(within(table).getByText("Member user-ada")).toBeInTheDocument();
    expect(within(table).getByText("Member user-bob")).toBeInTheDocument();
    // Role + status are rendered as localized labels, not raw enum values. Ignore the per-row role
    // <option>s (which also read "Admin"/"Member") so we match the Role column cell only.
    expect(
      within(table).getByText(/^Admin$/, { ignore: "script, style, option" }),
    ).toBeInTheDocument();
    expect(within(table).getAllByText(/^Active$/)).toHaveLength(2);
  });

  it("loads the next page of members on demand (cursor pagination)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    const list = vi
      .spyOn(members, "listMembers")
      .mockResolvedValueOnce(page([adminMember], "cursor-2"))
      .mockResolvedValueOnce(page([plainMember], null));

    await renderMembers();

    await screen.findByText("Member user-ada");
    // A "load more" affordance appears only because the first page reported a next_cursor.
    await userEvent.click(screen.getByRole("button", { name: /load more members/i }));
    await settle();

    expect(await screen.findByText("Member user-bob")).toBeInTheDocument();
    // The second call carried the cursor from the first page.
    expect(list).toHaveBeenNthCalledWith(2, expect.anything(), "org-1", "cursor-2");
  });
});

describe("MemberManagement — member names (#815, FR-TEN-2)", () => {
  const uuid = "0b8f5a1e-3c4d-4e5f-8a9b-1c2d3e4f5a6b";
  const member: Member = { user_id: uuid, role: "user", status: "active" };

  it("names the member in the row, its controls and both confirmations", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, member]));
    listMemberNames.mockResolvedValue(names({ user_id: uuid, name: "Bruno Costa" }));

    const { container } = await renderMembers();

    expect(screen.getByText("Bruno Costa")).toBeInTheDocument();
    expect(container).not.toHaveTextContent(uuid);

    await userEvent.click(screen.getByRole("button", { name: "Remove Bruno Costa" }));
    const removal = screen.getByRole("alertdialog");
    expect(removal).toHaveTextContent(/\u2068Bruno Costa\u2069 will lose access/);
    await userEvent.click(within(removal).getByRole("button", { name: /cancel/i }));

    await userEvent.selectOptions(screen.getByLabelText("Change role for Bruno Costa"), "admin");
    expect(screen.getByRole("alertdialog")).toHaveTextContent(
      /\u2068Bruno Costa\u2069 will change from Member to Admin/,
    );
  });

  // People choose their own name, so a name alone must never decide who gets a role (NFR-SEC-1).
  it("tells two members with the same name apart in the row and both confirmations", async () => {
    const namesake: Member = { ...member, user_id: "0b8f5a1e-3c4d-4e5f-8a9b-1c2dffffffff" };
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([member, namesake]));
    listMemberNames.mockResolvedValue(
      names(
        { user_id: member.user_id, name: "Bruno Costa" },
        { user_id: namesake.user_id, name: "Bruno Costa" },
      ),
    );

    await renderMembers();

    expect(screen.getByText("3e4f5a6b")).toBeInTheDocument();
    const row = screen.getByText("ffffffff").closest("tr")!;

    await userEvent.click(within(row).getByRole("button"));
    expect(screen.getByRole("alertdialog")).toHaveAccessibleDescription(/ID: ffffffff/);
    await userEvent.keyboard("{Escape}");

    await userEvent.selectOptions(within(row).getByRole("combobox"), "admin");
    expect(screen.getByRole("alertdialog")).toHaveAccessibleDescription(/ID: ffffffff/);
  });

  it.each([
    ["missing from the names list", names()],
    ["listed with an empty name", names({ user_id: uuid, name: "" })],
  ])("shows a short id for a member %s", async (_case, response) => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([member]));
    listMemberNames.mockResolvedValue(response);

    const { container } = await renderMembers();

    expect(screen.getByText("Member 3e4f5a6b")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Remove Member 3e4f5a6b" })).toBeInTheDocument();
    expect(container).not.toHaveTextContent(uuid);
  });

  it("still shows the roster when the names cannot be loaded", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([member]));
    listMemberNames.mockRejectedValue(new ApiError("http", 502, "identity is unavailable"));

    await renderMembers();

    expect(screen.getByText("Member 3e4f5a6b")).toBeInTheDocument();
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  it("loads the names of each further page of members", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers")
      .mockResolvedValueOnce(page([adminMember], "cursor-2"))
      .mockResolvedValueOnce(page([member], null));
    listMemberNames
      .mockResolvedValueOnce(names({ user_id: adminMember.user_id, name: "Ana Silva" }))
      .mockResolvedValueOnce(names({ user_id: uuid, name: "Bruno Costa" }));

    await renderMembers();
    await userEvent.click(screen.getByRole("button", { name: /load more members/i }));
    await settle();

    expect(await screen.findByText("Bruno Costa")).toBeInTheDocument();
    expect(screen.getByText("Ana Silva")).toBeInTheDocument();
    expect(listMemberNames).toHaveBeenLastCalledWith(expect.anything(), "org-1", "cursor-2");
  });

  it("localizes the short id label (NFR-I18N-1)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([member]));
    await i18n.changeLanguage("pt-PT");

    await renderMembers();

    expect(screen.getByText("Membro 3e4f5a6b")).toBeInTheDocument();
  });
});

describe("MemberManagement — invite (FR-ONB-3, D-3)", () => {
  it("invites a member by email and sends the chosen role (NFR-ROL-1)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember]));
    const invite = vi.spyOn(members, "createInvitation").mockResolvedValue({
      id: "inv-1",
      email: "new@hive.co",
      role: "admin",
      status: "pending",
      delivery_status: "sent",
    });

    await renderMembers();
    await screen.findByText("Member user-ada");

    await userEvent.type(screen.getByLabelText(/email address/i), "new@hive.co");
    // Target the invite role picker exactly — roster rows now also carry "…role…" labelled selects.
    await userEvent.selectOptions(screen.getByLabelText("Role"), "admin");
    await userEvent.click(screen.getByRole("button", { name: /send invitation/i }));
    await settle();

    await waitFor(() => expect(invite).toHaveBeenCalledTimes(1));
    // createInvitation(client, orgId, { email, role }) — assert the org-scope + chosen role.
    expect(invite.mock.calls[0]![1]).toBe("org-1");
    expect(invite.mock.calls[0]![2]).toEqual({ email: "new@hive.co", role: "admin" });
    expect(await screen.findByRole("status")).toHaveTextContent(/invitation sent to new@hive\.co/i);
  });

  it.each([
    ["en-GB", /is saved, but the email could not be sent/i, /invitation sent/i],
    ["pt-PT", /ficou guardado, mas não foi possível enviar o email/i, /convite enviado/i],
  ])("warns when the invitation email was not sent (%s)", async (locale, warning, sent) => {
    await i18n.changeLanguage(locale);
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember]));
    vi.spyOn(members, "createInvitation").mockResolvedValue({
      id: "inv-1",
      email: "new@hive.co",
      role: "user",
      status: "pending",
      delivery_status: "failed",
    });

    const { container } = await renderMembers();
    await userEvent.type(container.querySelector("#invite-email")!, "new@hive.co");
    await userEvent.click(container.querySelector('button[type="submit"]')!);
    await settle();

    expect(await screen.findByRole("alert")).toHaveTextContent(warning);
    expect(screen.queryByText(sent)).not.toBeInTheDocument();
    expect(await axe(container)).toHaveNoViolations();
  });

  it.each([
    ["en-GB", /is saved, but we could not confirm that the email was sent/i, /could not be sent/i],
    ["pt-PT", /não foi possível confirmar que o email foi enviado/i, /não foi possível enviar/i],
  ])("says an unrecorded send is unconfirmed (%s)", async (locale, warning, failed) => {
    await i18n.changeLanguage(locale);
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember]));
    vi.spyOn(members, "createInvitation").mockResolvedValue({
      id: "inv-1",
      email: "new@hive.co",
      role: "user",
      status: "pending",
      delivery_status: "pending",
    });

    const { container } = await renderMembers();
    await userEvent.type(container.querySelector("#invite-email")!, "new@hive.co");
    await userEvent.click(container.querySelector('button[type="submit"]')!);
    await settle();

    expect(await screen.findByRole("alert")).toHaveTextContent(warning);
    expect(screen.queryByText(failed)).not.toBeInTheDocument();
    expect(await axe(container)).toHaveNoViolations();
  });

  it("says in plain words that no more invitation emails can be sent (429)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember]));
    vi.spyOn(members, "createInvitation").mockRejectedValue(
      new ApiError("rate-limited", 429, "raw server text"),
    );

    await renderMembers();
    await screen.findByText("Member user-ada");
    await userEvent.type(screen.getByLabelText(/email address/i), "new@hive.co");
    await userEvent.click(screen.getByRole("button", { name: /send invitation/i }));
    await settle();

    expect(
      await screen.findByText("No more invitation emails can be sent right now. Try again later."),
    ).toBeInTheDocument();
  });

  it("blocks the invite when the email is malformed and never calls the API (validation)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember]));
    const invite = vi.spyOn(members, "createInvitation");

    await renderMembers();
    await screen.findByText("Member user-ada");

    await userEvent.type(screen.getByLabelText(/email address/i), "not-an-email");
    await userEvent.click(screen.getByRole("button", { name: /send invitation/i }));
    await settle();

    expect(await screen.findByText(/enter a valid email address/i)).toBeInTheDocument();
    expect(screen.getByLabelText(/email address/i)).toHaveAttribute("aria-invalid", "true");
    expect(invite).not.toHaveBeenCalled();
  });
});

describe("MemberManagement — remove (FR-TEN-2, NFR-ROL-1)", () => {
  it("removes a member after an explicit confirmation step (destructive action)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));
    const remove = vi.spyOn(members, "removeMember").mockResolvedValue(undefined);

    await renderMembers();
    await screen.findByText("Member user-bob");

    await userEvent.click(screen.getByRole("button", { name: /remove member user-bob/i }));

    // A confirmation dialog appears; nothing has been removed yet.
    const dialog = await screen.findByRole("alertdialog");
    expect(remove).not.toHaveBeenCalled();

    await userEvent.click(within(dialog).getByRole("button", { name: /^remove member$/i }));
    await settle();

    await waitFor(() =>
      expect(remove).toHaveBeenCalledWith(expect.anything(), "org-1", "user-bob"),
    );
    await waitFor(() => expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument());
  });

  it("cancelling the confirmation does not remove the member", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));
    const remove = vi.spyOn(members, "removeMember");

    await renderMembers();
    await screen.findByText("Member user-bob");

    await userEvent.click(screen.getByRole("button", { name: /remove member user-bob/i }));
    const dialog = await screen.findByRole("alertdialog");
    await userEvent.click(within(dialog).getByRole("button", { name: /cancel/i }));

    expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument();
    expect(remove).not.toHaveBeenCalled();
  });

  it("moves focus into the confirmation dialog and closes it on Escape (a11y)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));
    const remove = vi.spyOn(members, "removeMember");

    await renderMembers();
    await screen.findByText("Member user-bob");

    await userEvent.click(screen.getByRole("button", { name: /remove member user-bob/i }));
    const dialog = await screen.findByRole("alertdialog");
    // Focus is moved into the dialog so it is announced and reachable.
    expect(dialog).toHaveFocus();

    await userEvent.keyboard("{Escape}");

    expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument();
    expect(remove).not.toHaveBeenCalled();
  });

  it("surfaces the last-admin guard (409) clearly and keeps the member (D-3)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember]));
    vi.spyOn(members, "removeMember").mockRejectedValue(
      new ApiError("conflict", 409, "cannot remove the last admin"),
    );

    await renderMembers();
    await screen.findByText("Member user-ada");

    await userEvent.click(screen.getByRole("button", { name: /remove member user-ada/i }));
    const dialog = await screen.findByRole("alertdialog");
    await userEvent.click(within(dialog).getByRole("button", { name: /^remove member$/i }));
    await settle();

    expect(await within(dialog).findByText(/can't remove the last admin/i)).toBeInTheDocument();
    // The dialog stays open so the admin sees why; the roster is unchanged.
    expect(screen.getByRole("alertdialog")).toBeInTheDocument();
  });
});

describe("MemberManagement — change role (NFR-ROL-1, D-3)", () => {
  it("shows a per-member role picker only for active members (in the roster actions)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    const invited: Member = { user_id: "user-inv", role: "user", status: "invited" };
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember, invited]));

    await renderMembers();
    await screen.findByText("Member user-bob");

    // Active members get a role picker…
    expect(screen.getByLabelText(/change role for member user-bob/i)).toBeInTheDocument();
    expect(screen.getByLabelText(/change role for member user-ada/i)).toBeInTheDocument();
    // …an invited (not-yet-active) member does not — the change endpoint is for active members.
    expect(screen.queryByLabelText(/change role for member user-inv/i)).not.toBeInTheDocument();
  });

  it("confirms, PATCHes the chosen role, reflects it in the roster and announces success", async () => {
    useAuthMock.mockReturnValue(authenticated());
    // First read: bob is a plain member; after the change the roster re-reads him as an admin.
    vi.spyOn(members, "listMembers")
      .mockResolvedValueOnce(page([adminMember, plainMember]))
      .mockResolvedValue(page([adminMember, { ...plainMember, role: "admin" }]));
    const change = vi
      .spyOn(members, "changeMemberRole")
      .mockResolvedValue({ ...plainMember, role: "admin" });

    await renderMembers();
    await screen.findByText("Member user-bob");

    // Picking a different role opens a confirmation step; nothing is sent yet.
    await userEvent.selectOptions(
      screen.getByLabelText(/change role for member user-bob/i),
      "admin",
    );
    const dialog = await screen.findByRole("alertdialog");
    expect(change).not.toHaveBeenCalled();

    await userEvent.click(within(dialog).getByRole("button", { name: /^change role$/i }));
    await settle();

    // The PATCH carries the org scope, the target user, and the chosen role.
    await waitFor(() =>
      expect(change).toHaveBeenCalledWith(expect.anything(), "org-1", "user-bob", "admin"),
    );
    // Dialog closes, success is announced, and the roster reflects the new role after refetch.
    await waitFor(() => expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument());
    expect(
      await screen.findByText(/\u2068Member user-bob\u2069 now has the role admin/i),
    ).toBeInTheDocument();
    const table = screen.getByRole("table", { name: /current members/i });
    await waitFor(() =>
      expect(
        within(table).getAllByText(/^Admin$/, { ignore: "script, style, option" }),
      ).toHaveLength(2),
    );
  });

  it("surfaces the last-admin guard (409) clearly and keeps the dialog open (D-3)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));
    vi.spyOn(members, "changeMemberRole").mockRejectedValue(
      new ApiError("conflict", 409, "cannot demote the last admin"),
    );

    await renderMembers();
    await screen.findByText("Member user-ada");

    // Demote the only admin → the server's last-admin guard rejects it.
    await userEvent.selectOptions(
      screen.getByLabelText(/change role for member user-ada/i),
      "user",
    );
    const dialog = await screen.findByRole("alertdialog");
    await userEvent.click(within(dialog).getByRole("button", { name: /^change role$/i }));
    await settle();

    expect(await within(dialog).findByText(/can't demote the last admin/i)).toBeInTheDocument();
    // The dialog stays open so the admin sees why; no success announced.
    expect(screen.getByRole("alertdialog")).toBeInTheDocument();
    expect(screen.queryByText(/now has the role/i)).not.toBeInTheDocument();
  });

  it("surfaces a 404 (no longer a member) and a 403 (not permitted) with distinct messages", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));
    const change = vi
      .spyOn(members, "changeMemberRole")
      .mockRejectedValueOnce(new ApiError("not-found", 404, "not a member"))
      .mockRejectedValueOnce(new ApiError("forbidden", 403, "not permitted"));

    await renderMembers();
    await screen.findByText("Member user-bob");

    // 404 — the target is no longer a member.
    await userEvent.selectOptions(
      screen.getByLabelText(/change role for member user-bob/i),
      "admin",
    );
    let dialog = await screen.findByRole("alertdialog");
    await userEvent.click(within(dialog).getByRole("button", { name: /^change role$/i }));
    await settle();
    expect(await within(dialog).findByText(/no longer a member/i)).toBeInTheDocument();
    await userEvent.click(within(dialog).getByRole("button", { name: /cancel/i }));

    // 403 — the server refuses (admin-only re-enforced).
    await userEvent.selectOptions(
      screen.getByLabelText(/change role for member user-bob/i),
      "admin",
    );
    dialog = await screen.findByRole("alertdialog");
    await userEvent.click(within(dialog).getByRole("button", { name: /^change role$/i }));
    await settle();
    expect(
      await within(dialog).findByText(/don't have permission to change roles/i),
    ).toBeInTheDocument();
    expect(change).toHaveBeenCalledTimes(2);
  });

  it("surfaces a network error via the shared network message", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));
    vi.spyOn(members, "changeMemberRole").mockRejectedValue(new ApiError("network", 0, "offline"));

    await renderMembers();
    await screen.findByText("Member user-bob");

    await userEvent.selectOptions(
      screen.getByLabelText(/change role for member user-bob/i),
      "admin",
    );
    const dialog = await screen.findByRole("alertdialog");
    await userEvent.click(within(dialog).getByRole("button", { name: /^change role$/i }));
    await settle();

    expect(await within(dialog).findByText(/could not reach the server/i)).toBeInTheDocument();
    expect(screen.getByRole("alertdialog")).toBeInTheDocument();
  });

  it("does not render a role picker for a member whose role is outside the fixed set", async () => {
    useAuthMock.mockReturnValue(authenticated());
    // A defensive edge: the open MembershipRole type permits a value beyond admin/user.
    const oddRole = { user_id: "user-x", role: "owner", status: "active" } as unknown as Member;
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, oddRole]));

    await renderMembers();
    await screen.findByText("Member user-x");

    // No mis-rendering select for the unknown role; the active admin still has one.
    expect(screen.queryByLabelText(/change role for member user-x/i)).not.toBeInTheDocument();
    expect(screen.getByLabelText(/change role for member user-ada/i)).toBeInTheDocument();
  });

  it("cancelling the confirmation does not change the role", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));
    const change = vi.spyOn(members, "changeMemberRole");

    await renderMembers();
    await screen.findByText("Member user-bob");

    await userEvent.selectOptions(
      screen.getByLabelText(/change role for member user-bob/i),
      "admin",
    );
    const dialog = await screen.findByRole("alertdialog");
    await userEvent.click(within(dialog).getByRole("button", { name: /cancel/i }));

    expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument();
    expect(change).not.toHaveBeenCalled();
  });

  it("moves focus into the role dialog and closes it on Escape (a11y)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));
    const change = vi.spyOn(members, "changeMemberRole");

    await renderMembers();
    await screen.findByText("Member user-bob");

    await userEvent.selectOptions(
      screen.getByLabelText(/change role for member user-bob/i),
      "admin",
    );
    const dialog = await screen.findByRole("alertdialog");
    expect(dialog).toHaveFocus();

    await userEvent.keyboard("{Escape}");

    expect(screen.queryByRole("alertdialog")).not.toBeInTheDocument();
    expect(change).not.toHaveBeenCalled();
  });

  it("renders the role-capabilities reference so an admin can inspect each role (NFR-ROL-1)", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));

    await renderMembers();
    await screen.findByText("Member user-bob");

    // The collapsible reference is present with its capability rows (row headers).
    expect(screen.getByText(/what can each role do/i)).toBeInTheDocument();
    expect(screen.getByRole("rowheader", { name: /assign member roles/i })).toBeInTheDocument();
  });
});

describe("MemberManagement — accessibility", () => {
  it("has no automatically-detectable accessibility violations", async () => {
    useAuthMock.mockReturnValue(authenticated());
    vi.spyOn(members, "listMembers").mockResolvedValue(page([adminMember, plainMember]));

    const { container } = await renderMembers();
    await screen.findByRole("table", { name: /current members/i });

    expect(await axe(container)).toHaveNoViolations();
  });
});
