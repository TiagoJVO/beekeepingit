import { randomUUID } from "node:crypto";
import type { Page } from "@playwright/test";
import { test, expect } from "./fixtures";
import { apiJson, enableSemantics, loginAndCaptureToken } from "./helpers";

/**
 * Switching, leaving and deleting an organization from the app's screens (#506, FR-ONB-3,
 * FR-TEN-2, D-3): the seed user with no organization makes one of their own, switches from it to
 * the seed organization by its invitation, which deletes theirs, leaves the seed organization,
 * and deletes a last one of their own. They end with no organization, as they started.
 *
 * No retry: each run deletes two organizations, and an account with three waiting to be erased
 * cannot create another until the nightly job has run.
 */
test.describe.configure({ retries: 0 });

const ADMIN_USER = process.env.E2E_USER ?? "test.beekeeper@beekeepingit.local";
const ADMIN_PASS = process.env.E2E_PASS ?? "dev-password123";
const MEMBER_USER = process.env.E2E_NON_OPERATOR_USER ?? "non.operator@beekeepingit.local";
const MEMBER_PASS = process.env.E2E_NON_OPERATOR_PASS ?? "dev-password123";

async function open(page: Page, route: string) {
  await page.evaluate((to) => {
    location.hash = `#${to}`;
  }, route);
}

test("switch, leave and delete from the app", async ({ browser }) => {
  const member = await loginAndCaptureToken(browser, MEMBER_USER, MEMBER_PASS);
  const admin = await loginAndCaptureToken(browser, ADMIN_USER, ADMIN_PASS);
  const { page } = member;
  let token = member.token;
  page.on("request", (request) => {
    const auth = request.headers()["authorization"];
    if (auth?.startsWith("Bearer ") && request.url().includes("/v1/")) {
      token = auth.slice("Bearer ".length);
    }
  });
  const api = (method: string, path: string, body?: unknown) =>
    apiJson(page, token, method, path, body);
  const mine = () => api("GET", "/organizations/me");
  const create = async (name: string) => {
    const { status, json } = await api("POST", "/organizations", { id: randomUUID(), name });
    expect(status, `create ${name}: ${JSON.stringify(json)}`).toBe(201);
    return json.id as string;
  };
  // A fresh start on the app, which then knows what was made over REST. Home is up once the
  // session is restored: a route set before that ends at sign-in.
  const restart = async () => {
    await page.goto("/");
    await enableSemantics(page);
    await expect(page.getByRole("heading", { name: "Home", exact: true })).toBeVisible({
      timeout: 60_000,
    });
  };
  const button = (name: string | RegExp) => page.getByRole("button", { name, exact: true });
  const todoId = randomUUID();
  const todo = `E2E leave: rever as alças ${Date.now()}`;

  try {
    await page.setViewportSize({ width: 1280, height: 3000 });
    expect((await api("PATCH", "/profile", { name: "Non Operator" })).status).toBe(200);
    expect((await mine()).status, "the account must start with no organization").toBe(404);

    const seed = await apiJson(admin.page, admin.token, "GET", "/organizations/me");
    expect(seed.status).toBe(200);
    const seedId = seed.json.id as string;
    const seedName = seed.json.name as string;

    // Years overdue, so that Home lists it first once this device holds the seed organization's
    // data.
    const made = await apiJson(admin.page, admin.token, "POST", "/todos", {
      id: todoId,
      title: todo,
      priority: "high",
      due_date: new Date(Date.now() - 3650 * 86_400_000).toISOString().slice(0, 10),
    });
    expect(made.status, JSON.stringify(made.json)).toBeLessThan(300);

    // Switch: a person with an organization is not moved by the invitation.
    const own = `E2E own ${Date.now()}`;
    const ownId = await create(own);
    const invited = await apiJson(
      admin.page,
      admin.token,
      "POST",
      `/organizations/${seedId}/invitations`,
      { email: MEMBER_USER, role: "user" },
    );
    expect(invited.status, JSON.stringify(invited.json)).toBe(201);
    expect((await mine()).json.id).toBe(ownId);

    await restart();
    await open(page, "/account");
    await expect(page.getByText(`You have been invited to ${seedName}`)).toBeVisible({
      timeout: 60_000,
    });
    await button("See invitation").click();
    await expect(page.getByText(`Leaving deletes ${own}`)).toBeVisible();
    await expect(button("Export data")).toBeVisible();
    const join = button(`Delete ${own} and join ${seedName}`);
    await expect(join).toBeDisabled();
    await page.getByRole("checkbox", { name: /cannot be undone/ }).click();
    await join.click();
    await expect(page.getByText(`You joined ${seedName}.`).first()).toBeVisible();
    await expect(page).toHaveURL(/#\/home/);
    expect((await mine()).json.id).toBe(seedId);
    expect((await api("GET", `/organizations/${ownId}`)).status).toBe(404);

    // The store is reopened and read again: until then, what is unsent cannot be counted and
    // leaving would ask about it.
    await expect(page.getByText(todo).first()).toBeVisible({ timeout: 90_000 });

    // Leave: the others stay, and the account is back at onboarding.
    await open(page, "/organization/leave");
    await expect(page.getByText(`You will lose access to ${seedName}.`)).toBeVisible({
      timeout: 60_000,
    });
    await button("Leave").click();
    await expect(page.getByText(`You left ${seedName}.`).first()).toBeVisible();
    await expect(page).toHaveURL(/#\/organization\/new/);
    expect((await mine()).status).toBe(404);
    expect((await apiJson(admin.page, admin.token, "GET", "/organizations/me")).status).toBe(200);

    // Delete: the last member.
    const last = `E2E last ${Date.now()}`;
    await create(last);
    await restart();
    await open(page, "/organization/leave");
    await expect(page.getByText(`Leaving deletes ${last}`)).toBeVisible({ timeout: 60_000 });
    const remove = button("Delete organisation and leave");
    await expect(remove).toBeDisabled();
    await page.getByRole("checkbox", { name: /cannot be undone/ }).click();
    await remove.click();
    await expect(page.getByText(`You deleted ${last}.`).first()).toBeVisible();
    await expect(page).toHaveURL(/#\/organization\/new/);
    expect((await mine()).status).toBe(404);
  } finally {
    await apiJson(admin.page, admin.token, "DELETE", `/todos/${todoId}`).catch(() => {});
    await member.context.close();
    await admin.context.close();
  }
});
