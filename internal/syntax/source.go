package syntax

import (
	"fmt"
	"regexp"
)

// Only line-leading declarations participate in import discovery. Inline names
// shadow files throughout their source; this is not a lexical scope parser.
var ModuleLine = regexp.MustCompile(`(?m)^[ \t\r]*(?:pub[ \t]+)?(use|mod)[ \t\r]+([A-Za-z_][A-Za-z_0-9]*)\b`)

// MaskedSource hides literals and comments while keeping byte offsets and
// newlines, so import discovery never matches inside them.
func MaskedSource(src string) (mask string, err error) {
	buf, _, lerr := lexMask(src)
	if lerr != nil {
		return "", fmt.Errorf("lex: byte %d: %s", lerr.at, lerr.msg)
	}
	return string(buf), nil
}
