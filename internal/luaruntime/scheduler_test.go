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

local seen={}
local order=R.actor_def('Order', function() return R.map('',{}) end, function(state,msg)
    local n=msg[1]
    seen[#seen+1]=n
    return n
end)
local p=R.actor_spawn(order)
for i=1,100 do R.actor_send(p,R.tuple(i)) end
local last=R.ask(p,R.tuple(101))
assert(last.kind=='Ok' and last[1]==101)
assert(#seen==101 and seen[1]==1 and seen[100]==100 and seen[101]==101)

local sequence={}
local ping=R.actor_def('Ping', function() return R.map('',{}) end, function(state,msg)
    sequence[#sequence+1]=msg[1]
    return msg[1]
end)
local a,b=R.actor_spawn(ping),R.actor_spawn(ping)
for i=1,4 do
    R.actor_send(a,R.tuple('a'..i))
    R.actor_send(b,R.tuple('b'..i))
end
R.ask(a,R.tuple('end'))
assert(sequence[1]=='a1' and sequence[2]=='b1' and sequence[3]=='a2' and sequence[4]=='b2',
    table.concat(sequence,','))

local selfdef=R.actor_def('SelfWait', function() return R.map('',{}) end, function(state,msg)
    return R.ask(msg[1],R.atom('wait'))
end)
local selfp=R.actor_spawn(selfdef)
fails('deadlock',R.ask,selfp,R.tuple(selfp))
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
