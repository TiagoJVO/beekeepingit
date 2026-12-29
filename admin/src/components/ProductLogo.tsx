import { useTranslation } from "react-i18next";
import logo from "../../../docs/brand/logos/beekeepingit-on-dark.svg";

/** The product logo, for plum grounds (docs/brand/README.md). */
export function ProductLogo() {
  const { t } = useTranslation();
  return <img className="product-logo" src={logo} alt={t("app.logoAlt")} />;
}
