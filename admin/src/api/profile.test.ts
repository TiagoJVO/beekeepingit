import { expect, it, vi } from "vitest";
import type { ApiClient } from "./client";
import { ensureProfile } from "./profile";

it("reads GET /profile, which creates the caller's user record on first use", async () => {
  const get = vi.fn().mockResolvedValue({ id: "u1" });

  await ensureProfile({ get } as unknown as ApiClient);

  expect(get).toHaveBeenCalledWith("/profile");
});
