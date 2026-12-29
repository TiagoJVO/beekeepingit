import type { ApiClient } from "./client";

export interface Profile {
  /** The language chosen in the account, or null while nobody has edited the record. */
  readonly locale: string | null;
}

/**
 * Read the caller's user record (`GET /profile`). The identity service creates it on the first
 * call, and nothing else does (#899).
 */
export async function getProfile(client: ApiClient): Promise<Profile> {
  const record = await client.get<{ locale?: string; created_at?: string; updated_at?: string }>(
    "/profile",
  );
  // A new record holds the server's default language, not a choice; only an edit moves updated_at.
  const edited = record.updated_at !== record.created_at;
  return { locale: (edited && record.locale) || null };
}
