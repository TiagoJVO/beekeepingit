// Mirrors the field app's client/lib/features/members/member_display.dart, so both apps show the
// same person the same way (#582, #815).

/** The last 8 characters of a user id: enough to tell members apart when they have no name. */
export function shortMemberId(id: string): string {
  return id.slice(-8);
}

// Everything that renders as blank, including fillers Unicode does not class as white space.
const BLANK = /[\p{White_Space}\u115F\u1160\u2800\u3164\uFFA0]+/gu;
// Characters that render as nothing but can reorder, hide or imitate the text around them.
const INVISIBLE = /[\p{Cc}\p{Default_Ignorable_Code_Point}\uFFF9-\uFFFB]/gu;

/**
 * Make a display name safe to show as someone's identity, or `undefined` when nothing readable is
 * left. People choose their own name, so it could otherwise reorder a row or pass for another
 * member's (NFR-SEC-1).
 */
export function displayName(raw: string | undefined): string | undefined {
  const name = raw?.replace(BLANK, " ").replace(INVISIBLE, "").replace(/ +/g, " ").trim();
  return name || undefined;
}

/**
 * Wrap a name in first-strong-isolate marks before putting it inside a sentence, so a
 * right-to-left name cannot reorder the text after it (#845). A name alone in its own element
 * needs `<bdi>` or nothing.
 */
export function isolated(name: string): string {
  return `\u2068${name}\u2069`;
}
