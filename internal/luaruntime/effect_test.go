package luaruntime

import (
	"context"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

const effectChecks = `
local function eq(a,b,msg) assert(a==b, (msg or '')..' got '..tostring(a)..' want '..tostring(b)) end
assert(R.chan==nil and R.channel==nil and R.spawn==nil and R.send==nil and R.recv==nil and R.select==nil and R.close==nil)

local Ask=R.effect_group('Ask',{'ask'})
local function answer() return R.call(Ask.ask)+1 end
eq(R.handle('Ask',{ask=R.fn('Ask.ask',function(args) return 40 end)},function() return answer() end),41)

-- implicit resume and abort
local x=R.handle('Ask',{ask=function(args) return 5 end},function() return R.call(Ask.ask)*2 end)
eq(x,10)
local y=R.handle('Ask',{ask=function(args) return R.abort('stop') end},function() return R.call(Ask.ask)+1 end)
eq(y,'stop')

-- nested propagation and handler clause using outer effect
local out={}
local r=R.handle('Ask',{ask=function() return 5 end},function()
  return R.handle('Log',{log=function(args) out[#out+1]=args[1]; return R.None end},function()
    local a=R.call(Ask.ask); R.call(R.effect_group('Log',{'log'}).log,'v='..tostring(a)); return a+1
  end)
end)
eq(r,6); eq(out[1],'v=5')
local Log=R.effect_group('Log',{'log'})
local r2=R.handle('Ask',{ask=function() return 10 end},function()
  return R.handle('Log',{log=function(args) return R.call(Ask.ask)+args[1] end},function()
    return R.call(Log.log,2)
  end)
end)
eq(r2,12)

-- state handler with closure state
local State=R.effect_group('State',{'get','put'})
local count=0
local function bump()
  local n=R.call(State.get); R.call(State.put,n+1); return n
end
local s=R.handle('State',{
  get=function() return count end,
  put=function(args) count=args[1]; return R.None end,
},function() local a=bump(); local b=bump(); return R.tuple(a,b,R.call(State.get)) end)
eq(count,2); eq(R.get(s,0),0); eq(R.get(s,1),1); eq(R.get(s,2),2)

-- ? is Fail effect; without explicit handler R.fn returns failure early
local function failer(v) return R.propagate(v) end
local wrapped=R.fn('failer',function() return failer(R.Err(R.atom('bad'))) end)
local res=R.call(wrapped)
eq(R.is(res,'Err',1) and res[1].name,'bad')
local opt=R.fn('opt',function() return failer(R.None) end)
assert(R.call(opt)==R.None)
-- explicit handler can recover by resuming with a value
local recovered=R.handle('Fail',{fail=function(args) return 3 end},function() return failer(R.Err(R.atom('x')))+1 end)
eq(recovered,4)
-- or abort with the original failure value
local aborted=R.handle('Fail',{fail=function(args) return R.abort(args[1]) end},function() return failer(R.Err(R.atom('x'))) end)
eq(R.is(aborted,'Err',1) and aborted[1].name,'x')
-- unhandled user effect fails clearly
local bad,err=pcall(function() return R.perform('Missing','op',{}) end)
assert(not bad and tostring(err):find('unhandled effect Missing.op',1,true),tostring(err))

-- actor + effect handler + blocking ask inside handled body
local Doubler=R.actor_def('Doubler',function() local st=R.map('',{}); R.set(st,R.atom('n'),21); return st end,function(st,msg) return R.get(st,R.atom('n'))*2 end)
local Pair=R.effect_group('Pair',{'one','peer'})
local function facade(state,msg)
  local peer=R.get(state,R.atom('peer'))
  local v=R.handle('Pair',{
    one=function() return 1 end,
    peer=function() return R.ask(peer,R.atom('get'))[1] end,
  },function() return R.call(Pair.one)+R.call(Pair.peer) end)
  return v+1
end
local Facade=R.actor_def('Facade',function(peer) local st=R.map('',{}); R.set(st,R.atom('peer'),peer); return st end,facade)
local d=R.actor_spawn(Doubler)
local f=R.actor_spawn(Facade,d)
local rr=R.ask(f,R.atom('q'))
assert(rr.kind=='Ok' and rr[1]==44, R.str(rr))
`

func TestEffects(t *testing.T) {
	var src strings.Builder
	for _, name := range []string{"runtime.lua", "numbers.lua", "calls.lua", "stdlib.lua"} {
		data, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		src.Write(data)
		src.WriteByte('\n')
	}
	src.WriteString(effectChecks)
	for _, name := range []string{"luajit", "lua5.5", "lua"} {
		t.Run(name, func(t *testing.T) {
			path, err := exec.LookPath(name)
			if err != nil {
				t.Skip(err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, path, "-")
			cmd.Stdin = strings.NewReader(src.String())
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("%v: %s", err, out)
			}
		})
	}
}
