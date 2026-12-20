package luaruntime

import (
	"context"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

const runtimeChecks = `
local big = R.num('90071992547409931234')
local m = R.map('Record',{big,false,'90071992547409931234',2,'kind',3})
assert(R.is(m,'Record',3) and R.get(m,'kind')==3 and R.get(m,'missing')==nil)
assert(R.get(m,R.num('90071992547409931234.0'))==false)
R.set(m,big,1)
assert(R.eq(m,R.map('Record',{'kind',3,'90071992547409931234',2,big,1})))
assert(R.eq(R.values(m),R.list(1,2,3)))
assert(R.atom('x')==R.atom('x') and R.None==R.tag('None'))
assert(R.eq(R.Ok(R.Some(3)),R.tag('Ok',R.Some(3))))
local a=R.collect(R.range(5,0,-2))
R.insert(a,1,false); assert(R.remove(a,1)==false)
R.reserve(a,20); R.erase(a,1,2); R.resize(a,4,0)
assert(R.capacity(a)==20 and R.eq(a,R.list(5,1,0,0)))
R.set(a,2,2); R.pop_back(a); R.sort(a)
assert(R.str(a)=='[1, 2, 5]' and R.get(a,0)==1)
local twice=setmetatable({},{__call=function(_,x) return x*2 end})
assert(R.sum(R.map(a,twice))==16)
assert(R.eq(R.collect(R.enumerate(R.list(false))),R.list(R.tuple(0,false))))
local g=R.generator(function(emit) emit(1); emit(2); return 3 end)
assert(R.eq(R.collect(g),R.list(1,2)) and R.empty(R.collect(g)))
assert(R.eq(R.collect(R.range(big,big+2)),R.list(big,big+1)))
if not pcall(R.ask,R.None,R.atom('x')) then else error('ask should reject non-pid') end
assert(not pcall(R.cdef,'int abs(int);') or jit)
if jit then
    R.cdef('int abs(int);')
    assert(R.C.abs(-12)==12 and R.C('abs',-1)==1)
else assert(not pcall(R.cdef,'int abs(int);')) end
`

func TestEmbeddedRuntime(t *testing.T) {
	var src strings.Builder
	for _, name := range []string{"runtime.lua", "numbers.lua"} {
		data, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		src.Write(data)
		src.WriteByte('\n')
	}
	src.WriteString(runtimeChecks)
	for _, name := range []string{"luajit", "lua5.5", "lua"} {
		t.Run(name, func(t *testing.T) {
			path, err := exec.LookPath(name)
			if err != nil {
				t.Skip(err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, path, "-")
			cmd.Stdin = strings.NewReader(src.String())
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("%v: %s", err, out)
			}
		})
	}
}
