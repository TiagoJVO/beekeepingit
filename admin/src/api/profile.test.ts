import { expect, it, vi } from "vitest";
import type { ApiClient } from "./client";
import { getProfile } from "./profile";

const created_at = "2026-01-01T10:00:00Z";

function clientAnswering(profile: object) {
  const get = vi.fn().mockResolvedValue({ id: "u1", ...profile });
  return { get, client: { get } as unknown as ApiClient };
}

it("reads GET /profile, which creates the caller's user record on first use", async () => {
  const { get, client } = clientAnswering({ locale: "en-GB" });

  await getProfile(client);

  expect(get).toHaveBeenCalledWith("/profile");
});

it("gives the language of a record that was edited", async () => {
  const { client } = clientAnswering({
    locale: "pt-PT",
    created_at,
    updated_at: "2026-02-01T10:00:00Z",
  });

  await expect(getProfile(client)).resolves.toEqual({ locale: "pt-PT" });
});

it("gives none for a record nobody edited, whose language is only the server's default", async () => {
  const { client } = clientAnswering({ locale: "en-GB", created_at, updated_at: created_at });

  await expect(getProfile(client)).resolves.toEqual({ locale: null });
});
