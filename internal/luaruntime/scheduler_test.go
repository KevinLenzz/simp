package luaruntime

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const schedulerChecks = `
local function fails(msg,fn,...)
    local ok,err=pcall(fn,...)
    assert(not ok and tostring(err):find(msg,1,true),tostring(err))
end
local a,b=R.chan(),R.chan(0)
assert(R.select({{'send',a,1},{'recv',a}},true)==0)
fails('deadlock',R.select,{{'send',a,1},{'recv',a}})
assert(R.select({{'recv',a},{'send',a,2}},true)==0)
local sender=R.spawn(function()
    return R.select({{'send',b,10},{'send',a,false}})
end)
R.yield()
local i,v=R.select({{'recv',a},{'recv',b}})
assert(i==1 and v==false and R.select({{'recv',b}},true)==0)
i,v=R.join(sender)
assert(i==2 and v==nil)
local reader=R.spawn(function() return R.select({{'recv',a},{'recv',b}}) end)
R.yield()
assert(R.select({{'send',b,42}})==1)
assert(R.select({{'send',a,7}},true)==0)
i,v=R.join(reader)
assert(i==2 and v==42)

local c=R.chan(1)
R.send(c,1)
local s=R.spawn(function() return R.select({{'send',c,2},{'recv',a}}) end)
R.yield()
assert(R.recv(c)==1 and R.select({{'send',c,3}},true)==0)
R.close(c)
assert(R.join(s)==1 and R.recv(c)==2 and R.recv(c)==nil)
i,v=R.select({{'recv',c}},true)
assert(i==1 and v==nil)
fails('closed channel',R.send,c,4)
local blocked=R.spawn(function() R.send(b,9) end)
R.yield(); R.close(b)
fails('closed channel',R.join,blocked)
assert(R.recv(b)==nil)

local nested=R.spawn(function()
    local inner=R.generator(function(emit) emit(R.recv(a)) end)
    return R.generator(function(emit) emit(inner.nextValue()) end).nextValue()
end)
fails('deadlock',R.join,nested)
R.send(a,17)
assert(R.join(nested)==17)
local bad=R.spawn(function() R.yield(); error('task failed') end)
local proxy=R.spawn(function() return R.join(bad) end)
fails('task failed',R.join,proxy)
fails('task failed',R.join,bad)

local jobs={}
for j=1,10000 do
    jobs[j]=R.spawn(function(n) R.yield(); R.send(a,n); return n end,j)
end
for j=1,10000 do assert(R.recv(a)==j) end
for j=1,10000 do assert(R.join(jobs[j])==j) end
`

func TestScheduler(t *testing.T) {
	data, err := os.ReadFile("runtime.lua")
	if err != nil {
		t.Fatal(err)
	}
	src := string(data) + "\n" + schedulerChecks
	for _, name := range []string{"luajit", "lua5.5", "clx"} {
		t.Run(name, func(t *testing.T) {
			bin := name
			if name == "clx" && os.Getenv("CLX") != "" {
				bin = os.Getenv("CLX")
			}
			path, err := exec.LookPath(bin)
			if err != nil {
				t.Skip(err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, path, "-")
			cmd.Stdin = strings.NewReader(src)
			if name == "clx" {
				dir := t.TempDir()
				if err := os.WriteFile(filepath.Join(dir, "main.lua"), []byte(src), 0600); err != nil {
					t.Fatal(err)
				}
				path, err = filepath.Abs(path)
				if err != nil {
					t.Fatal(err)
				}
				build := exec.CommandContext(ctx, path, "main.lua", "-o", "scheduler")
				build.Dir = dir
				if out, err := build.CombinedOutput(); err != nil {
					t.Fatalf("%v: %s", err, out)
				}
				cmd = exec.CommandContext(ctx, filepath.Join(dir, "scheduler"))
			}
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("%v: %s", err, out)
			}
		})
	}
}
