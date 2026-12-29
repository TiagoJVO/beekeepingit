import { useEffect, useMemo } from "react";
import { useQuery } from "@tanstack/react-query";
import { useAuth } from "react-oidc-context";
import { useTranslation } from "react-i18next";
import { createApiClient, type ApiClient } from "../api/client";
import { getProfile } from "../api/profile";
import type { AppConfig } from "../config/env";
import { normalizeLocale } from "../i18n/supportedLocales";

/** One request per sign-in, shared by everyone who needs the user record. */
export function profileQuery(client: ApiClient, subject: string | null) {
  return {
    queryKey: ["profile", subject],
    queryFn: () => getProfile(client),
    staleTime: Infinity,
    gcTime: Infinity,
  };
}

/**
 * Show the app in the language chosen in the account, over the browser's, as the field app does
 * (#1087). A failure, or a language we do not ship, keeps the current one.
 *
 * `enabled` must be true only for a member or an operator: reading the profile creates the record.
 */
export function useAccountLanguage(config: AppConfig, { enabled }: { enabled: boolean }): void {
  const auth = useAuth();
  const { i18n } = useTranslation();
  const token = auth.user?.access_token ?? null;
  const client = useMemo(
    () => createApiClient(config.apiBaseUrl, () => token),
    [config.apiBaseUrl, token],
  );
  const query = useQuery({
    ...profileQuery(client, auth.user?.profile.sub ?? null),
    enabled,
    retry: false,
  });
  const locale = normalizeLocale(query.data?.locale);

  useEffect(() => {
    if (locale) void i18n.changeLanguage(locale);
  }, [i18n, locale]);
}
