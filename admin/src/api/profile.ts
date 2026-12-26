import type { ApiClient } from "./client";

/**
 * Make sure the caller has a user record (`GET /profile`). The identity service creates it on the
 * first call, and nothing else does (#899).
 */
export async function ensureProfile(client: ApiClient): Promise<void> {
  await client.get<unknown>("/profile");
}
