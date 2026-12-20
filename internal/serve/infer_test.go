package serve

import (
	"fmt"
	"strings"
	"testing"
)

func inferenceServer(src string) *Server {
	s := New(nil, nil)
	s.workspace["main.simp"] = true
	s.session.SetFile("main.simp", src)
	return s
}

func TestApostropheTypes(t *testing.T) {
	s := inferenceServer(`fun wrap'T(xs:List'T):Tuple'Int'(List'T)=
    return (1,xs)
books := [Book%{title:"Simp"}]
nested := [books]
result := wrap(books)
`)
	idx := s.buildIndex().docs["main.simp"]
	for name, want := range map[string]string{"books": "List'Book", "nested": "List'List'Book", "result": "Tuple'Int'(List'Book)"} {
		if got := idx.types.display(idx.top[name]); got != want {
			t.Errorf("%s: got %q, want %q", name, got, want)
		}
	}
}

func TestInference(t *testing.T) {
	s := inferenceServer(`fun identity'T(x:'T):'T=
    return x
fun first'T(xs:List'T):'T=
    return xs[0]
fun twice(x)=
    tmp := x + x
    return tmp
fun choice(b)=
    if b:
        return 1
    return "other"
fun cycle(x)=
    return cycle(x)
a := identity(7)
b := identity("text")
c := first([[1,2]])
d := twice(3)
e := [1,2].map(|x|{x + 1})
f := Book%{title:"hello", cost:3}
g := f[@title]
h := f.cost
i := choice(true)
j := cycle(0)
k := [1,2].size()
l := Some(5)
m := (a,b)
`)
	idx := s.buildIndex().docs["main.simp"]
	for name, want := range map[string]string{"a": "Int", "b": "Str", "c": "List'Int", "d": "Int", "e": "List'Int", "f": "Book", "g": "Str", "h": "Int", "i": "Int | Str", "j": "", "k": "Int", "l": "Option'Int", "m": "Tuple'Int'Str"} {
		sym := idx.top[name]
		if sym == nil {
			t.Errorf("missing %s", name)
			continue
		}
		if got := idx.types.display(sym); got != want {
			t.Errorf("%s: got %q want %q", name, got, want)
		}
	}
}

func TestStdlibInference(t *testing.T) {
	s := inferenceServer(`parts := " a,b ".trim().split(",")
joined := ["a", "b"].join("-")
upper_text := "abc".upper()
maybe := Some(2).map(|x|{x * 3})
maybe_value := maybe.unwrap_or(0)
none_value := None.unwrap_or("xx")
okay := Ok(2).ok()
parsed := parse_int("42")
clamped := clamp(12, 0, 10)
paired := Some(1).zip(Some("aa"))
zipped_none := None.zip(Some(1))
mapped_err := Err(@bad).map_err(|e|{return @wrapped})
from_option := None.ok_or("missing")
matched := match Ok(3):
    Ok(v) => v
    Err(_) => 0
loop_value := loop:
    break 42
while_value := for i in [1,2,3]:
    if i > 1:
        break "xx"
`)
	idx := s.buildIndex().docs["main.simp"]
	want := map[string]string{
		"parts": "List'Str", "joined": "Str", "upper_text": "Str",
		"maybe": "Option'Int", "maybe_value": "Int", "none_value": "Str",
		"okay": "Option'Int", "parsed": "Option'Int", "clamped": "Int",
		"paired": "Option'(Tuple'Int'Str)", "zipped_none": "Option'(Tuple'Any'Int)", "mapped_err": "Result'Any'Atom",
		"from_option": "Result'Any'Str", "matched": "Int",
		"loop_value": "Int", "while_value": "Str",
	}
	for name, typ := range want {
		sym := idx.top[name]
		if sym == nil {
			t.Errorf("missing %s", name)
			continue
		}
		if got := idx.types.display(sym); got != typ {
			t.Errorf("%s: got %q, want %q", name, got, typ)
		}
	}
}

func TestDefaultParameterInference(t *testing.T) {
	s := inferenceServer(`fun render(name, punctuation \\ "!")=
    return "Hi {name}{punctuation}"
text := render("Ada")
`)
	idx := s.buildIndex().docs["main.simp"]
	if got := idx.types.display(idx.top["text"]); got != "Str" {
		t.Fatalf("text type = %q, want Str", got)
	}
}

func TestInferenceEdit(t *testing.T) {
	s := inferenceServer("use Utils\na := Utils.get()\n")
	s.workspace["Utils.simp"] = true
	s.session.SetFile("Utils.simp", "fun get()=\n    return 1\n")
	prev := s.buildIndex()
	for _, want := range []string{"Int", "Str"} {
		w := s.buildIndex()
		idx := w.docs["main.simp"]
		if got := idx.types.display(idx.top["a"]); got != want {
			t.Fatalf("got %q want %q", got, want)
		}
		if w != s.buildIndex() {
			t.Fatal("lost snapshot")
		}
		s.session.SetFile("Utils.simp", "fun get()=\n    return \"text\"\n")
	}
	if prev == s.buildIndex() {
		t.Fatal("stale snapshot")
	}
}

func TestInferencePatterns(t *testing.T) {
	s := inferenceServer(`fun pick(@count)=
    return 2
fun pick(_)=
    return "other"
fun echo(value)=
    return value
count := pick(@count)
label := pick(@other)
num := echo(1)
word := echo("word")
left, right := (num,word)
[one,Some(two)] := [1,Some("hello")]
for idx, item in enumerate([1.2,2.3]):
    print(idx,item)
efor enum_idx, enum_val in [1.2,2.3]:
    print(enum_idx,enum_val)
if_value := if true:
    1
else:
    2
if_mixed := if true: 1 else: "text"
`)
	idx := s.buildIndex().docs["main.simp"]
	want := map[string]string{"count": "Int", "label": "Str", "num": "Int", "word": "Str", "value": "Int | Str", "left": "Int", "right": "Str", "one": "Int", "two": "Str", "idx": "Int", "item": "Decimal", "enum_idx": "Int", "enum_val": "Decimal", "if_value": "Int", "if_mixed": "Int | Str"}
	for _, sym := range idx.all {
		if expected, ok := want[sym.Name]; ok {
			if got := idx.types.display(sym); got != expected {
				t.Errorf("%s: got %q want %q", sym.Name, got, expected)
			}
			delete(want, sym.Name)
		}
	}
	if len(want) > 0 {
		t.Fatalf("missing symbols: %v", want)
	}
	sym := idx.top["right"]
	if !strings.Contains(symbolMarkdown(idx, sym), "right: Str") {
		t.Error("hover missing type")
	}
	if got, _ := completionItemFor(idx, sym).Detail.Get(); got != "Str" {
		t.Errorf("completion detail: %q", got)
	}
}

func BenchmarkInference(b *testing.B) {
	var src strings.Builder
	for i := 0; i < 1000; i++ {
		fmt.Fprintf(&src, "v%d := [1,2,3]\n", i)
	}
	s := inferenceServer(src.String())
	off := strings.Index(src.String(), "v999")
	b.Run("hoverMarkdown", func(b *testing.B) {
		for b.Loop() {
			idx := s.buildIndex().docs["main.simp"]
			symbolMarkdown(idx, idx.occurrenceAt(off).Sym)
		}
	})
	b.Run("warm", func(b *testing.B) {
		idx := s.buildIndex().docs["main.simp"]
		if got := idx.types.display(idx.top["v999"]); got != "List'Int" {
			b.Fatal(got)
		}
		for b.Loop() {
			idx := s.buildIndex().docs["main.simp"]
			idx.types.display(idx.top["v999"])
		}
	})
	b.Run("reindex", func(b *testing.B) {
		for b.Loop() {
			s.index = nil
			idx := s.buildIndex().docs["main.simp"]
			idx.types.display(idx.top["v999"])
		}
	})
}
