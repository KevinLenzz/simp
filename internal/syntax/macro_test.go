package syntax

import "testing"

func TestExpand(t *testing.T) {
	for _, tc := range []struct{ name, src, want string }{
		{"ordinary", "// macro nope() =\nfoo(1) # {{x}}\n", "// macro nope() =\nfoo(1) # {{x}}\n"},
		{"balanced", `macro pair(a,b) =
  ({{a}}, {{ b }})
x = pair(f(1, 2), ["a,b)", {x: 3}])`, `x = (f(1, 2), ["a,b)", {x: 3}])`},
		{"protected", "macro m() =\n  ok\n\"m()\" 'm()' `m()` # m()\n/* m() */ obj.m() m() // m()\n", "\"m()\" 'm()' `m()` # m()\n/* m() */ obj.m() ok // m()\n"},
		{"template literals", `macro show(x) =
  "{{x}}" # {{x}}
  {{x}}
show(y)`, `"{{x}}" # {{x}}
y`},
		{"nested", `macro emit(flag, *xs) =
  section:
    {% if flag %}
      {% for x in xs %}
        use({{x}})
    {% else %}
      skip
  done
block:
  emit(true, a, f(b,c))
emit(false)`, "block:\n  section:\n    use(a)\n    use(f(b,c))\n  done\nsection:\n  skip\ndone"},
		{"list", `macro each(xs) =
  {% for x in xs %}
    {% if x != "skip" %}
      {{x}}
each([a,skip,b])`, "a\nb"},
		{"forward", "wrap(id(x))\nmacro wrap(x) =\n  [{{x}}]\nmacro id(x) =\n  {{x}}\n", "[x]\n"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			got, err := Expand(tc.src)
			if err != nil || got != tc.want {
				t.Fatalf("got %q, %v; want %q", got, err, tc.want)
			}
		})
	}
}
func TestExpandErrors(t *testing.T) {
	for _, src := range []string{"macro f() =\nf()", "macro f(x,x) =\n  x", "macro f(x) =\n  {{x}}\nf()", "macro f() =\n  f()\nf()", "macro f() =\n  {{run()}}\nf()", "macro f() =\n  {{bad}}\nf()", "macro f() =\n  ok\nf(]", "macro f() =\n  {% if true %}\nf()"} {
		if _, err := Expand(src); err == nil {
			t.Errorf("expected error for %q", src)
		}
	}
}
