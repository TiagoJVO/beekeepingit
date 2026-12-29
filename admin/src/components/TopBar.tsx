import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { ProductLogo } from "./ProductLogo";

/** The header of the signed-in screens: logo, the app's area and its actions. */
export function TopBar({ children }: { readonly children: ReactNode }) {
  const { t } = useTranslation();
  return (
    <header className="topbar">
      <div className="topbar-brand">
        <ProductLogo />
        <span>{t("app.area")}</span>
      </div>
      <nav aria-label={t("app.title")} className="nav-actions">
        {children}
      </nav>
    </header>
  );
}
