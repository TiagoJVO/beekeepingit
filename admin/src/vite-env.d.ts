/// <reference types="vite/client" />

interface ImportMetaEnv {
  readonly VITE_OIDC_ISSUER?: string;
  readonly VITE_OIDC_CLIENT_ID?: string;
  readonly VITE_OIDC_REDIRECT_URI?: string;
  readonly VITE_API_BASE_URL?: string;
  readonly VITE_ACCOUNT_URL?: string;
  readonly VITE_OIDC_SIGN_OUT_VIA_PATH?: string;
  readonly VITE_FEATURE_QUOTAS_SEAM?: string;
}

interface ImportMeta {
  readonly env: ImportMetaEnv;
}
