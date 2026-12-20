package luaruntime

import (
	"context"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

const actorChecks = `
local def = R.actor_def('Counter', function(n)
    return R.map('', {R.atom('n'), n})
end, function(state, msg)
    if msg.kind == 'add' then
        local n = R.get(state, R.atom('n')) + msg[1]
        R.set(state, R.atom('n'), n)
        return n
    elseif R.eq(msg, R.atom('get')) then
        return R.get(state, R.atom('n'))
    elseif R.eq(msg, R.atom('stop')) then
        R.stop()
        return 'bye'
    end
end)
local pid = R.actor_spawn_named(def, 'counter', 10)
assert(R.is_pid(pid) and R.whereis(R.atom('counter')).kind == 'Some')
assert(R.ask(pid, R.atom('get'))[1] == 10)
R.actor_send(pid, R.tag('add', 5))
assert(R.ask(pid, R.atom('get'))[1] == 15)
assert(R.ask(pid, R.tag('add', 0))[1] == 15)

-- Spawn arguments, inbound messages and replies are copied at the boundary.
local boxdef = R.actor_def('Box', function(items)
    return R.map('', {R.atom('items'), items})
end, function(state, msg)
    local items = R.get(state, R.atom('items'))
    if msg.kind == 'append' then
        items[#items + 1] = msg[1]
        return items
    elseif R.eq(msg, R.atom('get')) then
        return items
    end
end)
local data = R.list(1, 2)
local box = R.actor_spawn(boxdef, data)
data[3] = 99
local appended = R.ask(box, R.tag('append', 3))
appended[1][1] = 777
assert(R.eq(R.ask(box, R.atom('get'))[1], R.list(1, 2, 3)))
assert(R.eq(data, R.list(1, 2, 99)))
assert(not pcall(R.actor_send, box, function() end))
assert(not pcall(R.actor_send, box, boxdef))

-- Upgrading swaps the handler while preserving the state map.
local v2 = R.actor_def('Box2', boxdef.init, function(state, msg)
    local items = R.get(state, R.atom('items'))
    if msg.kind == 'append' then
        items[#items + 1] = msg[1]
        return #items
    elseif R.eq(msg, R.atom('get')) then
        return #items
    end
end)
R.upgrade(box, v2)
assert(R.ask(box, R.atom('get'))[1] == 3)
assert(R.ask(box, R.tag('append', 4))[1] == 4)
assert(R.ask(box, R.atom('get'))[1] == 4)

-- Monitoring delivers @down(pid, reason) when the watched actor crashes.
local watchdef = R.actor_def('Watch', function()
    return R.map('', {R.atom('down'), R.None})
end, function(state, msg)
    if msg.kind == 'watch' then
        R.monitor(msg[1])
        return true
    elseif msg.kind == 'down' then
        R.set(state, R.atom('down'), msg)
        return true
    elseif R.eq(msg, R.atom('down')) then
        return R.get(state, R.atom('down'))
    end
end)
local crashdef = R.actor_def('Crash', function()
    return R.map('', {})
end, function(state, msg)
    error('boom')
end)
local watcher = R.actor_spawn(watchdef)
local worker = R.actor_spawn(crashdef)
assert(R.ask(watcher, R.tag('watch', worker))[1] == true)
assert(R.ask(worker, R.atom('go')).kind == 'Err')
local down = R.ask(watcher, R.atom('down'))[1]
assert(down.kind == 'down' and R.eq(down[1], worker))

-- Named actors unregister on stop and further asks return Err.
local stopres = R.ask(pid, R.atom('stop'))
assert(stopres.kind == 'Ok' and stopres[1] == 'bye')
assert(R.whereis(R.atom('counter')) == R.None)
assert(R.ask(pid, R.atom('get')).kind == 'Err')
assert(not pcall(R.actor_send, pid, R.atom('get')))
`

func TestActors(t *testing.T) {
	data, err := os.ReadFile("runtime.lua")
	if err != nil {
		t.Fatal(err)
	}
	src := string(data) + "\n" + actorChecks
	for _, name := range []string{"luajit", "lua5.5", "lua"} {
		t.Run(name, func(t *testing.T) {
			path, err := exec.LookPath(name)
			if err != nil {
				t.Skip(err)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			defer cancel()
			cmd := exec.CommandContext(ctx, path, "-")
			cmd.Stdin = strings.NewReader(src)
			if out, err := cmd.CombinedOutput(); err != nil {
				t.Fatalf("%v: %s", err, out)
			}
		})
	}
}
