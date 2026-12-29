#!/usr/bin/env bash
# Guard: every Authentik surface a user passes through stays BeekeepingIT-branded,
# and every brand value stays the app's own (#648, FR-ONB-1, FR-UX-1, NFR-SEC-1, D-18).
#
# WHY A GUARD AND NOT JUST A REVIEW. The branding is the security control here, not
# decoration: the sign-in page is the ONE moment in the product where a user types a
# password, and it happens on a different hostname than the app. Stock Authentik chrome on
# that page — the red wordmark, the stock photograph, a Bootstrap-blue primary button — is
# indistinguishable from a phishing hop to the person looking at it. Every failure mode
# below is silent: the page still renders, the login still works, it just stops looking
# like this product.
#
#   1. ONE BRAND ROW, LIVE. `authentik_brands.brand` for `domain: authentik-default` skins
#      EVERY page authentik renders — the sign-in flow, the enrolment flow, the flow
#      executor's post-submit end pages and the Django-rendered static pages. So the whole
#      acceptance criterion rides on a single entry, and the blueprint has three documented
#      ways to leave an entry looking present while it does nothing (see
#      check-logout-invalidation-posture.sh, which found each of them live): `state: absent`
#      deletes it on apply, `conditions:` can gate it off, and a quoted model name is a
#      DIFFERENT string to the importer's model lookup. A second brand entry is worse than
#      none — last-wins, silently.
#
#   2. THE PRIMARY ACTION IS HONEY. `docs/design/prototype.md`'s "honey is the only primary
#      action" rule is enforced in the client by BrandTokens/AppTheme and by a contrast
#      test; nothing enforced it on the IdP's page, which is why the primary control in the
#      auth flow was Bootstrap blue for as long as it was. Asserted on the rule that
#      actually paints it (`.pf-c-button.pf-m-primary`), not on "the file mentions honey".
#
#   3. NO INVENTED BRAND VALUES. The CSS this replaced used #E8B979 on #1a120b — two hexes
#      that appear NOWHERE in the app. They read as brand colours and were nobody's brand.
#      So every hex on these two surfaces must be a token in
#      client/lib/theming/brand_tokens.dart, which is the file that carries the measured
#      contrast ratios and the role rules. This is the assertion that keeps "where did this
#      colour come from" answerable a year from now.
#
#   4. THE LOGO IS THE BRAND'S, INLINE. The product logo, inlined as a data URI through
#      `.Files.Get` — inline because the password-entry page must fetch NOTHING from a third
#      party or from another origin (NFR-SEC-1). Helm's `.Files.Get` returns the EMPTY STRING
#      for a path that is not in the chart and raises nothing, so a moved or renamed file
#      ships a login page with no logo, and a green render. The chart's copies of the logo and
#      of the tab icon are checked byte-for-byte against their sources: a chart cannot read
#      files outside itself, so an unguarded duplicate drifts.
#
#   5. THE MAILS STAY OURS. Our templates only take effect because Django searches
#      `TEMPLATES[0]["DIRS"]` — `[CONFIG.get("email.template_dir")]` — before the per-app
#      loader; drop `AUTHENTIK_EMAIL__TEMPLATE_DIR` and they are inert with no error
#      anywhere. Every mail sits in one frame, has a text part, speaks its reader's language
#      in our words and names no other product. The invitation the organizations service
#      sends uses a copy of the frame, which must stay equal to the sign-in server's.
#
#   6. THE SENDER IS NAMED AND ITS ADDRESS IS DECLARED A PLACEHOLDER. Choosing a real
#      sending domain belongs to #417, so this guard does not assert a domain — it asserts
#      that the field is still SPLIT (so #417 sets one value), that the display name is the
#      product name, and that the retired single `from:` key has not come back anywhere in
#      this repo's values, where it would be silently ignored by the template.
#
#   7. THE BRAND'S IMAGE FIELDS CARRY A VALUE THE SERIALIZER ACCEPTS. `branding_logo`,
#      `branding_favicon` and `branding_default_flow_background` are
#      `authentik.admin.files.fields.FileField` — a `TextField` whose
#      `default_validators = [validate_file_name]` (authentik/admin/files/validation.py, read
#      at the pinned 2026.11.1). Getting one wrong does not merely lose an icon: the
#      blueprint's `Importer.apply` is ATOMIC, so a rejected value rolls the WHOLE file back —
#      no OAuth2 provider, no application, no login, on every environment that reconciles it.
#      This check judges whatever is set, in the lint gate instead of on a live cluster.
#
#   8. THE TAB ICON IS OURS, AND THE THREE NAMES IT RESTS ON AGREE (#859). The brand names a
#      media file, the chart renders it into `ConfigMap beekeepingit-authentik-media`, and the
#      external release mounts that ConfigMap into Authentik's media folder. A name that
#      differs on any side is a tab with no icon and no error anywhere.
#
# Deterministic and offline: asserts over the chart SOURCE, no cluster, and no YAML parser
# (the blueprint carries custom `!KeyOf`/`!Find`/`!Env` tags and Go template expressions
# that a plain parser rejects). Same engine style as
# scripts/check-logout-invalidation-posture.sh.
#
# Run by `task repo:authentik-brand-posture` -> `task repo:lint` -> `task ci`.
# Written up in docs/architecture/auth.md §8.19 (rules 1-6) and §8.20 (rules 7 and 8, and the
# two cross-repo contracts).
#
# Exit codes: 0 = branding intact, 1 = drift.
set -euo pipefail

# An optional argument overrides the tree this guard reads — used ONLY by
# scripts/test-authentik-brand-posture.sh, which builds mutated copies of the handful of
# files below in a temp dir. Same "fixture path" affordance the sibling guards expose, just
# rooted a level higher because this posture spans the blueprint, the chart values, the
# config Secret, the mails and two image files.
repo_root="${1:-$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)}"
chart="${repo_root}/infra/helm/beekeepingit/charts/authentik"
blueprint="${chart}/files/beekeepingit.blueprint.yaml"
chart_values="${chart}/values.yaml"
config_secret="${chart}/templates/config-secret.yaml"
email_dir="${chart}/files/email"
frame="${email_dir}/beekeepingit_frame.html"
go_frame="${repo_root}/services/organizations/api/email_frame.html"
go_mail="${repo_root}/services/organizations/api/invitation_email.go"
email_configmap="${chart}/templates/email-templates-configmap.yaml"
mark_chart="${chart}/files/beekeepingit-mark.png"
mark_source="${repo_root}/client/web/icons/Icon-192.png"
tokens="${repo_root}/client/lib/theming/brand_tokens.dart"
media_configmap="${chart}/templates/media-configmap.yaml"
logo_chart="${chart}/files/beekeepingit-logo.svg"
logo_source="${repo_root}/docs/brand/logos/beekeepingit-on-dark.svg"
fonts="${chart}/files/fonts"

fail() {
  printf '✗ [authentik-brand] %s\n' "$1" >&2
  shift
  for line in "$@"; do printf '  %s\n' "${line}" >&2; done
  exit 1
}

for f in "${blueprint}" "${chart_values}" "${config_secret}" \
  "${mark_chart}" "${mark_source}" "${tokens}" "${media_configmap}" \
  "${logo_chart}" "${logo_source}" "${email_configmap}" "${frame}" "${go_frame}" "${go_mail}" \
  "${email_dir}/account_confirmation.html" "${email_dir}/password_reset.html" \
  "${email_dir}/source_linked.html"; do
  [ -f "${f}" ] || fail "missing file: ${f}"
done

# --- (1) exactly one live brand entry -----------------------------------------------------
# Walked by indentation from the `- model:` line to the next entry, so a `state:`/
# `conditions:` key belonging to a NEIGHBOURING entry can never be mistaken for this one's.
brand_block="$(awk '
  /^  - model:/ { inbrand = ($3 == "authentik_brands.brand") }
  inbrand { print }
' "${blueprint}")"

brand_count="$(grep -cE '^  - model:[[:space:]]+authentik_brands\.brand[[:space:]]*$' "${blueprint}" || true)"
[ "${brand_count}" = "1" ] || fail \
  "expected exactly ONE unquoted \`- model: authentik_brands.brand\` entry, found ${brand_count}." \
  "A second entry silently wins (last-wins on apply); zero entries means the sign-in," \
  "enrolment, post-submit and post-logout pages all fall back to stock authentik chrome." \
  "A QUOTED model name is a different string to the importer and is not counted here."

if grep -qE '^[[:space:]]*(state|conditions):' <<<"${brand_block}"; then
  fail "the brand entry carries a \`state:\` or \`conditions:\` key." \
    "\`state: absent\` deletes the brand on apply and \`conditions:\` can gate it off —" \
    "either one un-brands every flow page while the entry still reads as present."
fi

# Tolerant of both YAML spellings — the entry uses the inline-flow form
# (`identifiers: { domain: authentik-default }`) today, but a reflow to block style must not
# read as drift.
grep -qE '[{,[:space:]]domain:[[:space:]]*["'\'']?authentik-default["'\'']?[[:space:]]*[},]?[[:space:]]*$' <<<"${brand_block}" || fail \
  "the brand entry no longer identifies \`domain: authentik-default\`." \
  "That is the row authentik resolves for every flow page; another domain skins nothing."

for key in branding_title branding_custom_css; do
  n="$(printf '%s\n' "${brand_block}" | grep -cE "^[[:space:]]*${key}:" || true)"
  [ "${n}" = "1" ] || fail "brand entry sets \`${key}\` ${n} times; expected exactly 1." \
    "Duplicate keys are last-wins in PyYAML and raise nothing."
done

grep -qE '^[[:space:]]*branding_title:[[:space:]]*["'\'']?BeekeepingIT["'\'']?[[:space:]]*$' <<<"${brand_block}" || fail \
  "\`branding_title\` is not BeekeepingIT — the browser tab and page title name the IdP instead."

# --- (1b) ours is the default unless an operator chose another, with all three flows (#957) -----
# Without `default` a row that already exists stays a non-default brand, and authentik serves
# its built-in one. Each line is compared whole, and set once.
brand_line() {
  local key="$1" want="$2" got
  got="$(grep -E "^      ${key}:" <<<"${brand_block}" || true)"
  [ "${got}" = "      ${key}: ${want}" ] || fail "the brand entry must set \`${key}: ${want}\` once."
}
# `default` spans several lines: joined, with single spaces.
got="$(awk '/^      default:/ { on = 1; printf "%s", $0; next }
  on && /^        / { printf " %s", $0; next } { on = 0 }' <<<"${brand_block}" | tr -s ' ')"
[ "${got}" = ' default: !Condition [ OR, !Condition [NOR, !Find [authentik_brands.brand, [default, true]]], !Find [authentik_brands.brand, [domain, authentik-default], [default, true]], ]' ] ||
  fail "the brand entry must make ours the default only when no other brand is."
brand_line flow_authentication '!KeyOf flow-default-authentication'
brand_line flow_invalidation '!KeyOf flow-default-invalidation'
brand_line flow_user_settings '!KeyOf flow-default-user-settings'
# The two flows are authentik's: looked up (`state: created`), never written.
for flow in invalidation user-settings; do
  entry="$(awk -v id="    id: flow-default-${flow}" '
    /^  - model:/ { if (hit) print block; block = ""; hit = 0 }
    /^  - / || /^    / { block = block $0 "\n" }
    $0 == id { hit = 1 }
    END { if (hit) print block }
  ' "${blueprint}")"
  want="  - model: authentik_flows.flow
    id: flow-default-${flow}
    state: created
    identifiers: { slug: default-${flow}-flow }"
  [ "$(grep -vE '^[[:space:]]*(#|$)' <<<"${entry}")" = "${want}" ] ||
    fail "the lookup of default-${flow}-flow must be exactly:" "${want}"
done

# --- the CSS block scalar, isolated by indentation ----------------------------------------
css="$(printf '%s\n' "${brand_block}" | awk '
  /^[[:space:]]*branding_custom_css:[[:space:]]*\|[[:space:]]*$/ {
    match($0, /^[[:space:]]*/); key_indent = RLENGTH; incss = 1; next
  }
  incss {
    if ($0 ~ /^[[:space:]]*$/) { print; next }
    match($0, /^[[:space:]]*/)
    if (RLENGTH <= key_indent) { incss = 0; next }
    print
  }
')"
[ -n "${css}" ] || fail "\`branding_custom_css\` is empty or is not a \`|\` block scalar." \
  "It carries the whole look of these pages (only the tab icon is a file, #859), so an empty" \
  "value is a stock login page."

# --- (2) the primary action is honey, not authentik's blue --------------------------------
primary_rule="$(printf '%s\n' "${css}" | grep -F '.pf-c-button.pf-m-primary{' || true)"
[ -n "${primary_rule}" ] || fail \
  "no \`.pf-c-button.pf-m-primary{...}\` rule — the primary control on the sign-in and" \
  "enrolment pages falls back to authentik's Bootstrap blue, which is the 'one honey" \
  "primary action' rule broken on the one page where a password is typed."
case "${primary_rule}" in
  *"background:#FCAE1A"*) : ;;
  *) fail "the primary button is not filled with BrandTokens.honey (#FCAE1A)." \
      "That fill is the app's own PrimaryActionButton colour; anything else makes the" \
      "primary action of the auth flow a different colour from the primary action of the app." ;;
esac

# --- (3) no invented brand values: every hex is a token ------------------------------------
# Every branded surface is checked with one loop — the flow CSS and the mails.
hexes="$(printf '%s\n%s\n' "${css}" "$(cat "${email_dir}"/* "${go_frame}" "${go_mail}")" \
  | grep -oE '#[0-9A-Fa-f]{6}' | tr '[:lower:]' '[:upper:]' | sort -u)"
[ -n "${hexes}" ] || fail "no colours found on the branded surfaces at all."
while IFS= read -r hex; do
  [ -n "${hex}" ] || continue
  if ! grep -qiE "Color\(0xFF${hex#\#}\)" "${tokens}"; then
    fail "colour ${hex} is not a token in client/lib/theming/brand_tokens.dart." \
      "Brand hexes are defined once, in that file, with their measured contrast ratios and" \
      "role rules; a hex that lives only here is exactly the #E8B979/#1a120b situation #648" \
      "replaced — a colour that reads as the brand and is nobody's brand. Add the token" \
      "there first (or use an existing one), then use it here."
  fi
done <<EOF
${hexes}
EOF

# --- (3a) no `<`, `>` or `&` — authentik rewrites them and the rule dies silently ----------
# authentik serves this field through
# `mark_safe(custom_css.translate(_json_script_escapes))` (brands/utils.py) into a `<style>`
# element, and Django's `_json_script_escapes` maps `<`, `>` and `&` to the literal
# sequences `<`, `>`, `&`. CSS reads `\u` as an escaped literal `u`, so a
# child combinator arrives as part of a class name: `.foo>a` becomes `.foou003Ea`, which
# matches nothing — valid CSS, no console error, rule gone. That is exactly the failure mode
# this guard exists for, and it cost the D-18 hit-target floor on the flow footer links once
# already (infra review, #648).
badchars="$(printf '%s\n' "${css}" | grep -nE '[<>&]' || true)"
if [ -n "${badchars}" ]; then
  fail "the brand CSS contains \`<\`, \`>\` or \`&\`: ${badchars}" \
    "authentik rewrites all three to literal \\u003C / \\u003E / \\u0026 before the browser" \
    "parses them, so the rule survives as text and matches nothing. Use a descendant" \
    "selector instead of a child combinator, and spell any entity another way."
fi

# --- (3b) the branded page fetches NOTHING off-origin ---------------------------------------
# The blueprint's typography comment says a Google Fonts <link> on the password page would
# leak every sign-in to a third party — but nothing stopped one being ADDED. Pinning the logo
# line (below) only rejects REPLACING the inlined mark; an `@import`, a webfont `src:`, or a
# second `url(https://…)` next to it would sail through. So: no `@import` at all, and every
# `url(` in the block must open with `data:`.
if grep -qiF '@import' <<<"${css}"; then
  fail "the brand CSS contains an \`@import\` — the sign-in page would fetch it at load." \
    "This is the password-entry page: it must pull nothing from a third party or from" \
    "another origin (NFR-SEC-1). Inline the content instead."
fi
offsite="$(printf '%s\n' "${css}" | grep -oE 'url\(["'\'']?[^)"'\'']*' | grep -viE 'url\(["'\'']?data:' || true)"
if [ -n "${offsite}" ]; then
  fail "the brand CSS references a non-\`data:\` URL: ${offsite}" \
    "Every asset on the sign-in page is inlined on purpose — an off-origin fetch leaks the" \
    "sign-in to whoever serves it, and makes the login page fail when that host is down."
fi

# --- (4) the logo is the brand's, inlined through .Files.Get --------------------------------
# The size is added at render: without one the picture is drawn at a browser's default.
grep -qF 'url("data:image/svg+xml;base64,{{ .Files.Get "files/beekeepingit-logo.svg" | required "the sign-in logo is not in the chart: see .sourceignore" | replace "viewBox=" "width=\"240\" height=\"45\" viewBox=" | b64enc }}")' <<<"${css}" || fail \
  "the sign-in logo is no longer inlined from \`files/beekeepingit-logo.svg\` via \`.Files.Get\`." \
  "A remote URL would make the password page fetch from another origin (NFR-SEC-1); a changed" \
  "path renders an EMPTY data URI, because Helm's .Files.Get returns \"\" for a missing path" \
  "and raises nothing, so \`required\` stays."
grep -qF 'content:var(--bkit-logo) / "BeekeepingIT by Melargil"' <<<"${css}" || fail \
  "the sign-in logo has lost its text alternative."
# Flux drops every image from the chart it fetches, unless `.sourceignore` keeps it. Staging had no
# logo for that reason, while CI, which renders the checkout, was green.
grep -qxF '!infra/helm/**/*.png' "${repo_root}/.sourceignore" 2>/dev/null || fail \
  ".sourceignore no longer keeps the chart's images, so the sign-in page loses its logo on a cluster." \
  "Flux excludes *.png by default: https://fluxcd.io/flux/components/source/gitrepositories/#default-exclusions"
cmp -s "${mark_chart}" "${mark_source}" || fail \
  "files/beekeepingit-mark.png has drifted from client/web/icons/Icon-192.png." \
  "A Helm chart cannot read files outside itself, so the copy is unavoidable — but an" \
  "unguarded copy means the sign-in tab keeps showing the OLD app icon after a rebrand." \
  "Re-copy it: cp client/web/icons/Icon-192.png ${mark_chart#"${repo_root}/"}"

# --- (5) the email override is wired, and the mails are ours ------------------------------
grep -qE '^[[:space:]]*AUTHENTIK_EMAIL__TEMPLATE_DIR:' "${config_secret}" || fail \
  "config-secret.yaml no longer renders AUTHENTIK_EMAIL__TEMPLATE_DIR." \
  "Without it Django never searches the mounted directory, our templates are inert," \
  "and authentik's own mails go out with nothing to show for it."
# The VALUE, not just the key. `/templates` is half of a CROSS-REPO contract: the Authentik
# workload is an external Flux HelmRelease in beekeepingit-gitops (ADR-0012/ADR-0016), and
# since #858 that release mounts `beekeepingit-authentik-email-templates` at
# `/templates/email` — one directory BELOW this value, because Django resolves the template
# by the name the email stage asks for (`email/account_confirmation.html`) and a ConfigMap
# key cannot contain `/`. Move this value on its own and the mount lands somewhere Django
# never searches: Authentik's built-in template renders, the mail still goes out, and
# nothing in EITHER repo says so. Changing it needs a paired PR against beekeepingit-gitops.
grep -qE '^[[:space:]]*templateDir:[[:space:]]*/templates[[:space:]]*$' "${chart_values}" || fail \
  "authentik.email.templateDir is not \`/templates\` (or is gone) — see AUTHENTIK_EMAIL__TEMPLATE_DIR." \
  "That path is half of a cross-repo contract: beekeepingit-gitops mounts the" \
  "beekeepingit-authentik-email-templates ConfigMap at \`/templates/email\` on the Authentik" \
  "server and worker (#858). Changing it here without the paired change there silently" \
  "un-brands the mail — Django falls back to Authentik's own template and still sends."

# Django reads a tag on ONE line only. A `{#` that closes further down is no comment: its text
# goes out in the mail and any tag inside it runs, which stopped every sign-up (#973).
for template in "${email_dir}"/*.html "${email_dir}"/*.txt; do
  open_tag="$(sed -E 's/\{(#[^}]*#|%[^}]*%|\{[^}]*\})\}//g' "${template}" | grep -nE '\{[#%{]' | head -1 || true)"
  [ -z "${open_tag}" ] || fail \
    "$(basename "${template}") opens a template tag that does not close on the same line: ${open_tag}" \
    "Use {% comment %} … {% endcomment %} for a comment of several lines."
done

# What a reader can get: every file without its comments.
for template in "${email_dir}"/*; do
  shown="$(sed -E 's/\{#[^}]*#\}//g; /\{% comment %\}/,/\{% endcomment %\}/d' "${template}")"
  if grep -qi 'authentik' <<<"${shown}"; then
    fail "$(basename "${template}") names authentik outside a comment: a reader knows BeekeepingIT only."
  fi
  if grep -qE '\{%[[:space:]]*(trans|blocktrans)' <<<"${shown}"; then
    fail "$(basename "${template}") uses a catalogue string. The mails carry their own words in both" \
      "languages: an unknown msgid is untranslated, and a known one is authentik's wording."
  fi
done

for mail in "${email_dir}"/*.html; do
  [ "${mail}" = "${frame}" ] && continue
  [ "$(head -n 1 "${mail}")" = '{% extends "email/beekeepingit_frame.html" %}' ] || fail \
    "$(basename "${mail}") must start with {% extends \"email/beekeepingit_frame.html\" %}." \
    "Django allows nothing before that tag, and without it the mail has no design."
  [ -f "${mail%.html}.txt" ] || fail "$(basename "${mail}") has no .txt beside it: every mail has a text part."
  if grep -qi '<img' "${mail}"; then
    fail "$(basename "${mail}") holds a picture: the frame's logo is the only one."
  fi
done

for txt in "${email_dir}"/*.txt; do
  for tag in '{% autoescape off %}' '{% endautoescape %}'; do
    grep -qF "${tag}" "${txt}" || fail \
      "$(basename "${txt}") needs {% autoescape off %}: escaped, the link breaks at its first \`&\`."
  done
done
pt_test='LANGUAGE_CODE|slice:":2" == "pt"'
for name in account_confirmation password_reset; do
  for template in "${email_dir}/${name}.html" "${email_dir}/${name}.txt"; do
    grep -qF "${pt_test}" "${template}" || fail "$(basename "${template}") has no Portuguese."
  done
  grep -qF '{% get_current_language as LANGUAGE_CODE %}' "${email_dir}/${name}.txt" || fail \
    "${name}.txt never reads the language, so it is always English."
done

# The frame: one picture, the logo (#1079), at one constant address on this environment's app,
# with no query, no referrer and a text alternative for a client that blocks images.
[ "$(grep -oE '<img [^>]*>' "${frame}" | wc -l | tr -d '[:space:]')" = "1" ] || fail \
  "the frame must have exactly one <img>: the logo."
img="$(grep -oE '<img [^>]*>' "${frame}")"
for want in 'src="__APP_ORIGIN__/brand/email-logo.png"' 'alt="BeekeepingIT by Melargil"' \
  'referrerpolicy="no-referrer"'; do
  grep -qF -- "${want}" <<<"${img}" || fail "the frame's logo lacks ${want}."
done
lang="{% if ${pt_test} %}pt-PT{% else %}en-GB{% endif %}"
for want in "<html lang=\"${lang}\" dir=\"ltr\">" "<div lang=\"${lang}\" dir=\"ltr\">" '<title>' \
  '<meta name="color-scheme" content="light dark">' \
  '<meta name="supported-color-schemes" content="light dark">' \
  '@media (prefers-color-scheme: dark)'; do
  grep -qF -- "${want}" "${frame}" || fail "the frame lacks ${want}."
done
# The organizations service's copy differs only in how the two template languages spell a part.
copy="$(sed "1d
  s/${lang}/{{.Lang}}/g
  s/{% block title %}{% endblock %}/{{.Title}}/
  s/{% block content %}{% endblock %}/{{template \"content\" .}}/
  s/{% block small %}{% endblock %}/{{template \"small\" .}}/
  s/__APP_ORIGIN__/{{.AppOrigin}}/" "${frame}")"
diff <(printf '%s\n' "${copy}") "${go_frame}" >&2 || fail \
  "services/organizations/api/email_frame.html differs from files/email/beekeepingit_frame.html."
# The heading and the button are written inside each mail's content, the same everywhere.
h1="<h1 style=\"margin:0 0 16px 0;font-family:'Playfair Display',Georgia,'Times New Roman',serif;font-size:24px;line-height:32px;font-weight:700;\">"
button='<td bgcolor="#FCAE1A" style="border-radius:10px;mso-padding-alt:14px 28px;">'
for mail in "${email_dir}/account_confirmation.html" "${email_dir}/password_reset.html" \
  "${email_dir}/source_linked.html" "${go_mail}"; do
  headings="$(grep -oE '<h1[^>]*>' "${mail}" || true)"
  if [ -z "${headings}" ] || grep -qvxF "${h1}" <<<"${headings}"; then
    fail "$(basename "${mail}"): every <h1> must be ${h1}"
  fi
  [ "${mail##*/}" = source_linked.html ] && continue
  buttons="$(grep -oE '<td bgcolor="#FCAE1A"[^>]*>' "${mail}" || true)"
  [ "${buttons}" = "${button}" ] || fail "$(basename "${mail}"): its button cell must be ${button}"
done
grep -qF '(.Files.Glob "files/email/*").AsConfig | replace "__APP_ORIGIN__" (required ' "${email_configmap}" || fail \
  "the email ConfigMap no longer fills in __APP_ORIGIN__, so the mails ask for a broken picture."

# --- (6) the sender stays split, named, and placeholder-marked -----------------------------
grep -qE '^[[:space:]]*fromName:[[:space:]]*BeekeepingIT[[:space:]]*$' "${chart_values}" || fail \
  "authentik.email.fromName is not BeekeepingIT — the inbox line goes back to a bare address."
grep -qE '^[[:space:]]*fromAddress:' "${chart_values}" || fail \
  "authentik.email.fromAddress is gone; #417 needs exactly one value to set per environment."
from_line="$(grep -E '^[[:space:]]*AUTHENTIK_EMAIL__FROM:' "${config_secret}" || true)"
case "${from_line}" in
  *.fromName*.fromAddress*) : ;;
  *) fail "AUTHENTIK_EMAIL__FROM is no longer composed from fromName + fromAddress." \
      "Rendering the bare address drops the display name, which is the branding half of the" \
      "sender — the inbox line goes back to reading as a bare address on an unfamiliar" \
      "domain, which is the same phishing-shaped hand-off one surface further on." ;;
esac

# Only under `authentik:` (`email:` in the subchart's own values): `services.smtp.from` is the
# organizations service's sender and is a current key (#417).
legacy="$(awk '
  FNR == 1 { top = "" }
  /^[^[:space:]#]/ { top = $1 }
  (top == "authentik:" || top == "email:") && /^[[:space:]]*from:[[:space:]]*[^[:space:]#]+@/ {
    print FILENAME
  }
' "${chart_values}" "${repo_root}/infra/helm/beekeepingit/values.yaml" \
  "${repo_root}"/infra/helm/beekeepingit/environments/*.yaml)"
[ -z "${legacy}" ] || fail \
  "a retired \`from: <address>\` key is back in: ${legacy}" \
  "The chart template rejects it outright at render time; use fromName + fromAddress."

# --- (7) the brand's image fields carry a value the serializer accepts ---------------------
# Mirrors `validate_file_name` (authentik/admin/files/validation.py @ 2026.11.1), which accepts
# a value in exactly three shapes and rejects everything else:
#
#   /static…                      -> StaticBackend  (served from the pod's web/dist)
#   http:… | https://… | fa://…   -> PassthroughBackend (returned to the browser verbatim)
#   otherwise a RELATIVE upload name -> the media file backend, i.e. a file that has to exist
#     in Authentik's own storage: `^[a-zA-Z0-9._/-]+$` (after `%(theme)s` is folded to a word),
#     no `//`, no `..` component, not absolute, not starting with `.`
#
# This guard accepts a NARROWER set than authentik does: `http:`/`https://` is rejected here
# because these fields render on the credential page, which fetches nothing off-origin
# (NFR-SEC-1) — see the rule itself for the argument.
#
# So a `data:` URI is rejected — the charset alone kills the `:` and `;` — and so is an
# absolute pod path such as `/templates/email/favicon.png`. Both are the plausible guesses,
# and both would take the whole blueprint down with them. This check is deliberately silent
# when a field is absent (its default is a file in authentik's own image).
for key in branding_logo branding_favicon branding_default_flow_background; do
  line="$(printf '%s\n' "${brand_block}" | grep -E "^[[:space:]]*${key}:" || true)"
  [ -n "${line}" ] || continue

  n="$(printf '%s\n' "${line}" | wc -l | tr -d '[:space:]')"
  [ "${n}" = "1" ] || fail "brand entry sets \`${key}\` ${n} times; expected at most 1." \
    "Duplicate keys are last-wins in PyYAML and raise nothing."

  # Strip the key, surrounding whitespace and one layer of YAML quoting.
  value="$(printf '%s\n' "${line}" \
    | sed -E "s/^[[:space:]]*${key}:[[:space:]]*//; s/[[:space:]]*\$//; s/^\"(.*)\"\$/\1/; s/^'(.*)'\$/\1/")"

  case "${value}" in
    *'{{'*) fail "\`${key}\` is a Helm expression, not a literal: ${value}" \
        "This guard cannot evaluate one, and an unevaluatable value here is exactly the case" \
        "that only a live cluster can judge — which is what makes it dangerous: a value" \
        "Authentik's serializer rejects fails the WHOLE blueprint atomically (no provider, no" \
        "application, no login), not just this icon. Use a literal." ;;
    "" | "|" | ">" | "|-" | ">-") fail "\`${key}\` is empty or a block scalar: ${value}" \
        "\`validate_file_name\` rejects an empty name outright, and a multi-line value is not" \
        "a file name. That failure takes the whole blueprint down with it." ;;
  esac

  # Shape 2, NARROWED. `http:`/`https://` is a shape authentik accepts and this deployment
  # does not (security review, #859). These three fields render into `base/skeleton.html` as
  # `<link rel="icon" href="…">` etc. on the SIGN-IN page, and `auth.<env>` is a different
  # origin from `app.<env>`: an off-origin subresource there is a request logged by whoever
  # serves it on every single sign-in — client IP, UA, timestamp — and, because the two hosts
  # are same-SITE, `SameSite=Lax` cookies ride along with it, correlating "this browser" with
  # "is on the credential page now". It is the same invariant the blueprint's typography
  # comment already states for a Google Fonts `<link>`, and the reason the brand mark is
  # inlined as a data URI. That posture lived only in prose while this guard waved an
  # `https://` value straight through. (Note also that the validator's prefix test is
  # literally `http:`, so a PLAINTEXT URL passes it server-side and is stopped only by the
  # browser's mixed-content block.)
  case "${value}" in
    http:* | https://*) fail "\`${key}: ${value}\` points the sign-in page at another origin." \
        "Authentik accepts it; this deployment does not. The sign-in page is the one page in" \
        "the product where a password is typed, and it must fetch NOTHING off-origin" \
        "(NFR-SEC-1) — an off-origin favicon is a per-sign-in request logged by whoever serves" \
        "it, carried with same-site cookies, and it makes the credential page depend on that" \
        "host being up. Use a \`/static…\` path or a relative media name served by the" \
        "Authentik pod itself. See #859 and docs/architecture/auth.md §8.20." ;;
  esac

  # Shape 1 (+ `fa://`, which the web UI resolves to a bundled Font Awesome class and fetches
  # nothing for): accepted as-is.
  case "${value}" in
    /static* | fa://*) continue ;;
  esac

  # Shape 3: a relative upload name. `%(theme)s` is folded to a plain word first, exactly as
  # the validator does, so a themed name is not rejected for its parentheses.
  probe="$(printf '%s' "${value}" | sed 's/%(theme)s/theme/g')"
  bad=""
  grep -qE '^[A-Za-z0-9._/-]+$' <<<"${probe}" \
    || bad="only letters, digits, '.', '-', '_', '/' and the %(theme)s placeholder are allowed"
  case "${value}" in
    *//*) bad="a duplicate '/' is rejected" ;;
  esac
  case "${probe}" in
    /*) bad="an absolute path is rejected — the pod's own filesystem is NOT reachable this way" ;;
    .. | ../* | */.. | */../*) bad="a '..' component is rejected" ;;
    .*) bad="a name starting with '.' is rejected" ;;
  esac
  [ -z "${bad}" ] || fail \
    "\`${key}: ${value}\` is not a value Authentik's serializer accepts — ${bad}." \
    "\`FileField\`'s validate_file_name takes only: a \`/static…\` path, an" \
    "\`http:\`/\`https://\`/\`fa://\` URL, or a RELATIVE media file name" \
    "(^[a-zA-Z0-9._/-]+\$, no //, no .., not absolute, not leading '.'). A \`data:\` URI and an" \
    "absolute pod path are both rejected. And a rejected value does not merely lose the icon:" \
    "Importer.apply is atomic, so the WHOLE blueprint rolls back — no OAuth2 provider, no" \
    "application, no login. See #859 and docs/architecture/auth.md §8.20."
done

# --- (8) the tab icon (#859) ---------------------------------------------------------------
# Half of a CROSS-REPO contract: beekeepingit-gitops mounts `beekeepingit-authentik-media` at
# `/media/public/beekeepingit` on Authentik (media folder `/media`, tenant schema `public`), so
# the brand value is that last directory plus the ConfigMap key.
grep -qE '^      branding_favicon: beekeepingit/favicon\.png$' <<<"${brand_block}" || fail \
  "the brand no longer sets \`branding_favicon: beekeepingit/favicon.png\`." \
  "Without it the sign-in tab shows Authentik's icon; another name is a file nobody mounts." \
  "See docs/architecture/auth.md §8.20."
grep -qxF '  name: beekeepingit-authentik-media' "${media_configmap}" || fail \
  "the icon ConfigMap is no longer named \`beekeepingit-authentik-media\`." \
  "beekeepingit-gitops mounts it by that name; an optional mount of a missing one is silent."
grep -qxF '  favicon.png: {{ .Files.Get "files/beekeepingit-mark.png" | b64enc }}' "${media_configmap}" || fail \
  "the icon ConfigMap no longer carries the brand mark under the key \`favicon.png\`." \
  "\`.Files.Get\` returns nothing for a missing path, so a wrong one ships an empty icon."

# --- (9) the dark theme, the logo and the one honey button (#1082) --------------------------
# Authentik reads `theme.base`; a plain `theme: dark` is ignored and the page follows the device.
grep -qxF '          theme: { base: dark }' <<<"${brand_block}" || fail \
  "the brand no longer asks for the dark theme as \`theme: { base: dark }\`."
# The account page takes its logo from the brand. Same cross-repo mount as the tab icon.
grep -qxF '      branding_logo: beekeepingit/logo.svg' <<<"${brand_block}" || fail \
  "the brand no longer sets \`branding_logo: beekeepingit/logo.svg\`, so authentik's logo shows."
grep -qxF '  logo.svg: {{ .Files.Get "files/beekeepingit-logo.svg" | b64enc }}' "${media_configmap}" || fail \
  "the media ConfigMap no longer carries the logo under the key \`logo.svg\`."
cmp -s "${logo_chart}" "${logo_source}" || fail \
  "files/beekeepingit-logo.svg differs from docs/brand/logos/beekeepingit-on-dark.svg."
# Only the main button is honey: the promoted Google button is outlined.
grep -qF '.pf-c-button.pf-m-primary[part~="source-item-promoted"]{background:transparent!important' <<<"${css}" || fail \
  "the Google button is no longer outlined, so the sign-in page has two honey buttons."

# --- (10) the app's ground and faces (#1082) --------------------------------------------------
# The flow pages' ground is the app's sign-in ground, whatever value that token has.
plum="$(sed -nE 's/.*static const plum700 = Color\(0xFF([0-9A-F]{6})\).*/\1/p' "${tokens}")"
grep -qF -- "--bkit-ground:#${plum};" <<<"${css}" || fail \
  "the flow pages' ground is not BrandTokens.plum700 (#${plum})."
# The chart's fonts are the client's: SOURCES.txt says which, and how they were made.
[ -f "${fonts}/SOURCES.txt" ] || fail "files/fonts/SOURCES.txt is missing."
listed=0
while read -r source_sum source copy_sum copy; do
  case "${source_sum}" in '' | '#'*) continue ;; esac
  [ "$(sha256sum "${repo_root}/client/fonts/${source}" | cut -d' ' -f1)" = "${source_sum}" ] || fail \
    "client/fonts/${source} changed: remake ${copy} as files/fonts/SOURCES.txt says."
  [ "$(sha256sum "${fonts}/${copy}" | cut -d' ' -f1)" = "${copy_sum}" ] || fail \
    "files/fonts/${copy} is not the copy that SOURCES.txt records."
  grep -qF "{{ .Files.Get \"files/fonts/${copy}\" | required" <<<"${css}" || fail \
    "the brand CSS no longer inlines files/fonts/${copy}."
  family="${source%%/*}"
  cmp -s "${repo_root}/client/fonts/${family}/OFL.txt" "${fonts}/OFL-${family}.txt" || fail \
    "files/fonts/OFL-${family}.txt is not the licence beside the client's font."
  listed=$((listed + 1))
done <"${fonts}/SOURCES.txt"
[ "${listed}" -eq "$(find "${fonts}" -name '*.woff2' | wc -l)" ] || fail \
  "files/fonts has a .woff2 that SOURCES.txt does not account for."
without_swap="$(grep -F '@font-face{' <<<"${css}" | grep -vF 'font-display:swap;' || true)"
[ -z "${without_swap}" ] || fail "a @font-face has no \`font-display:swap\`, so text is hidden while it loads."

printf '✓ [authentik-brand] flow pages + mails carry BeekeepingIT branding, every hex is a brand token, sender stays split for #417\n'
