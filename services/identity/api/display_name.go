package api

import (
	"regexp"
	"strings"
)

// excessMarks matches a run of more than four non-spacing or enclosing marks on
// one base: stacked further they paint over the neighbouring rows (#844). Four
// covers pointed Hebrew, Vietnamese, Arabic and Thai. Spacing marks sit beside
// the base and do not stack.
var excessMarks = regexp.MustCompile(`([\p{Mn}\p{Me}]{4})[\p{Mn}\p{Me}]+`)

// sanitizeDisplayName makes a name safe to show as someone's identity (#824,
// NFR-SEC-1): every kind of white space or blank filler becomes one space, and
// characters that render as nothing are dropped, and stacked combining marks are
// capped. "" means nothing readable is left.
//
// Dropping the invisible characters also drops the joiners and variation
// selectors that some writing needs, and what is stored cannot be restored: the
// Persian zero-width non-joiner, the Sinhala zero-width joiner, joined emoji
// (a family becomes its members) and emoji colour selectors. Accepted (#824):
// the same characters can make two names look alike.
//
// The field app (member_display.dart) and the admin app (memberIdentity.ts)
// apply the same rules, and contracts/validation/display-name.corpus.json runs
// against all three. They can still differ on the mark cap for recently added
// marks: each runtime has its own Unicode version.
func sanitizeDisplayName(raw string) string {
	var b strings.Builder
	for _, r := range raw {
		switch {
		case isSpaceLike(r):
			b.WriteByte(' ')
		case !isInvisible(r):
			b.WriteRune(r)
		}
	}
	collapsed := strings.Join(strings.FieldsFunc(b.String(), func(r rune) bool { return r == ' ' }), " ")
	// After the drop, so an invisible character cannot split a run in two.
	return excessMarks.ReplaceAllString(collapsed, "$1")
}

// isSpaceLike covers white space and the characters that are not classed as
// spaces yet render as blank (Hangul fillers, the empty braille pattern).
func isSpaceLike(r rune) bool {
	switch {
	case r >= 0x09 && r <= 0x0D, r == 0x20, r == 0x85, r == 0xA0, r == 0x1680,
		r >= 0x2000 && r <= 0x200A, r == 0x2028, r == 0x2029, r == 0x202F,
		r == 0x205F, r == 0x3000,
		r == 0x115F, r == 0x1160, r == 0x2800, r == 0x3164, r == 0xFFA0:
		return true
	}
	return false
}

// isInvisible is the controls plus Unicode's Default_Ignorable_Code_Point,
// spelled out as ranges. Add a code point because it has that property.
func isInvisible(r rune) bool {
	switch {
	case r <= 0x1F, // C0 controls
		r >= 0x7F && r <= 0x9F,       // DEL and C1 controls
		r == 0x00AD,                  // soft hyphen
		r == 0x034F,                  // combining grapheme joiner
		r == 0x061C,                  // Arabic letter mark
		r >= 0x17B4 && r <= 0x17B5,   // Khmer inherent vowels
		r >= 0x180B && r <= 0x180F,   // Mongolian variation selectors
		r >= 0x200B && r <= 0x200F,   // zero-width characters and direction marks
		r >= 0x202A && r <= 0x202E,   // bidi embedding and override
		r >= 0x2060 && r <= 0x206F,   // word joiner, isolates, format controls
		r >= 0xFE00 && r <= 0xFE0F,   // variation selectors 1 to 16
		r == 0xFEFF,                  // byte order mark
		r >= 0xFFF0 && r <= 0xFFFB,   // reserved and interlinear annotation
		r >= 0x1BCA0 && r <= 0x1BCA3, // shorthand format controls
		r >= 0x1D173 && r <= 0x1D17A, // musical format controls
		r >= 0xE0000 && r <= 0xE0FFF: // tags and variation selectors 17 to 256
		return true
	}
	return false
}
