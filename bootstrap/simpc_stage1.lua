local R = {}
do
local unpack = table.unpack or unpack
local function pack(...) return {n = select('#', ...), ...} end
local atoms = {}
function R.atom(name)
    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end
    return atoms[name]
end
function R.list(...) return {kind='List', ...} end
function R.tuple(...) return {kind='Tuple', ...} end
R.None = {kind='None', tag=true}
function R.tag(name, ...)
    if name == 'None' and select('#', ...) == 0 then return R.None end
    return {kind=name, tag=true, ...}
end
function R.Ok(...) return R.tag('Ok', ...) end
function R.Err(...) return R.tag('Err', ...) end
function R.Some(...) return R.tag('Some', ...) end

-- Numeric hooks are installed by the next chunk, not at runtime initialization.
local function numeric(v) return R.numeric and R.numeric(v) or type(v)=='number' end
local function less(a,b)
    if R.compare and numeric(a) and numeric(b) then return R.compare(a,b)<0 end
    return a<b
end
local function add(a,b)
    if R.arith and numeric(a) and numeric(b) then return R.arith('+',a,b) end
    return a+b
end
local function key(k)
    if numeric(k) then return 'n' .. (R.numberKey and R.numberKey(k) or tostring(k)) end
    if type(k)=='string' then return 's' .. k end
    return k
end
local function index(i)
    if type(i) ~= 'number' and numeric(i) then i = tonumber(R.numberKey(i)) end
    assert(type(i)=='number' and i >= 0 and i % 1 == 0, 'expected nonnegative integer index')
    return i
end
-- Keep index arithmetic separate: clx otherwise evaluates it for nonnumeric map keys.
function R.offset(k) return index(k)+1 end
function R.map(name, flat)
    if type(name) ~= 'string' then return R.transform(name, flat) end
    local m = {kind=name=='' and 'Map' or name, entries={}, order={}}
    assert(#flat % 2 == 0, 'expected key/value pairs')
    for i=1,#flat,2 do R.set(m, flat[i], flat[i+1]) end
    return m
end
function R.get(o, k)
    if type(o)=='string' then
        local i = R.offset(k)
        if i <= #o then return o:sub(i,i) end
        return nil
    end
    if o.entries then
        local e = o.entries[key(k)]
        if e then return e.value end
        return nil
    end
    if numeric(k) then return o[R.offset(k)] end
    return o[k]
end
function R.set(o, k, v)
    assert(v ~= nil, 'use None instead of nil')
    if o.entries then
        local id = key(k)
        local e = o.entries[id]
        if not e then
            e = {key=k}
            o.entries[id], o.order[#o.order+1] = e, e
        end
        e.value = v
    else
        local i = R.offset(k)
        assert(o.kind=='List' and i <= #o, 'invalid list assignment')
        o[i] = v
    end
    return v
end
function R.len(o) return type(o)=='table' and o.order and #o.order or #o end
R.size = R.len
function R.empty(o) return R.len(o)==0 end
function R.is(o, kind, n)
    return type(o)=='table' and o.kind==kind and (n==nil or R.len(o)==n)
end
local function equal(a,b,seen)
    if rawequal(a,b) then return true end
    if numeric(a) or numeric(b) then return numeric(a) and numeric(b) and key(a)==key(b) end
    if type(a)~='table' or type(b)~='table' or not a.kind or a.kind~=b.kind then return false end
    if a.tag~=b.tag or (not a.entries)~=(not b.entries) then return false end
    if not (a.entries or a.tag or a.kind=='List' or a.kind=='Tuple') then return false end
    if R.len(a)~=R.len(b) then return false end
    if seen[a] and seen[a][b] then return true end
    seen[a] = seen[a] or {}
    seen[a][b] = true
    if a.entries then
        for id,e in pairs(a.entries) do
            if not b.entries[id] or not equal(e.value,b.entries[id].value,seen) then return false end
        end
    else
        for i=1,#a do if not equal(a[i],b[i],seen) then return false end end
    end
    return true
end
function R.eq(a,b) return equal(a,b,{}) end
local function render(v,active)
    if numeric(v) then return R.numberKey(v) end
    if type(v)~='table' or not v.kind then return tostring(v) end
    if active[v] then return '...' end
    active[v] = true
    local parts, left, right = {}, '(', ')'
    if v.entries then
        left, right = (v.kind=='Map' and '' or v.kind)..'{', '}'
        for i,e in ipairs(v.order) do parts[i]=render(e.key,active)..': '..render(e.value,active) end
    else
        if v.tag then
            left = v.kind..'('
            if #v==0 then left,right=v.kind,'' end
        elseif v.kind=='List' then left,right='[',']'
        elseif v.kind=='Atom' then left,right='@'..v.name,''
        elseif v.kind~='Tuple' then left,right='<'..v.kind..'>','' end
        for i=1,#v do parts[i]=render(v[i],active) end
    end
    active[v]=nil
    return left..table.concat(parts,', ')..right
end
function R.str(v) return render(v,{}) end
function R.print(...)
    local out = {}
    for i=1,select('#',...) do out[i]=R.str(select(i,...)) end
    print(table.concat(out,' '))
end

local tasks,current={},nil
local actor_send
function R.generator(fn)
    -- Capture a stable frame, not a parameter slot reused by clx on suspension.
    local state={fn=fn}
    local co = coroutine.create(function() state.fn(coroutine.yield) end)
    return {kind='Generator', nextValue=function()
        if coroutine.status(co)=='dead' then return nil end
        while true do
            local ok,v = coroutine.resume(co)
            if not ok then error(v,0) end
            if coroutine.status(co)=='dead' then return nil end
            if not (current and current.wait) then return v end
            -- Forward scheduler suspension through nested generator frames.
            coroutine.yield()
        end
    end}
end
function R.iter(o)
    if type(o)=='function' then return o end
    if type(o)=='string' then return o:gmatch('.') end
    if o.nextValue then return o.nextValue end
    local i=0
    return function()
        i=i+1
        if o.entries then
            local e=o.order[i]
            if e then return R.tuple(e.key,e.value) end
            return nil
        end
        return o[i]
    end
end
function R.enumerate(o,start)
    return R.generator(function(emit)
        local i=start or 0
        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end
    end)
end
function R.range(first,last,step)
    if last==nil then first,last=0,first end
    step=step or 1
    assert(not R.eq(step,0),'zero range step')
    return R.generator(function(emit)
        local i, up=first,less(0,step)
        while (up and less(i,last)) or (not up and less(last,i)) do
            emit(i)
            i=add(i,step)
        end
    end)
end
function R.collect(o)
    local a=R.list()
    for x in R.iter(o) do a[#a+1]=x end
    return a
end
function R.transform(o,f)
    if o==R.None then return R.None end
    if R.is(o,'Some',1) then return R.Some(f(o[1])) end
    if R.is(o,'Ok',1) then return R.Ok(f(o[1])) end
    if R.is(o,'Err',1) then return o end
    local a=R.list()
    for x in R.iter(o) do R.push_back(a,f(x)) end
    return a
end
function R.filter(o,f)
    if o==R.None then return R.None end
    if R.is(o,'Some',1) then if f(o[1]) then return o end return R.None end
    local a=R.list()
    for x in R.iter(o) do if f(x) then a[#a+1]=x end end
    return a
end
function R.reduce(o,f,init)
    local acc=init
    for x in R.iter(o) do
        if acc==nil then acc=x else acc=f(acc,x) end
    end
    return acc
end
function R.fold(o,init,f) return R.reduce(o,f,init) end
function R.for_each(o,f) for x in R.iter(o) do f(x) end end
R.foreach=R.for_each
function R.any(o,f) for x in R.iter(o) do if f(x) then return true end end return false end
function R.all(o,f) for x in R.iter(o) do if not f(x) then return false end end return true end
function R.sum(o) return R.reduce(o,add,0) end
function R.zip(a,b)
    if a==R.None or R.is(a,'Some',1) or b==R.None or R.is(b,'Some',1) then
        if R.is(a,'Some',1) and R.is(b,'Some',1) then return R.Some(R.tuple(a[1],b[1])) end
        return R.None
    end
    local nextB=R.iter(b)
    local out=R.list()
    for x in R.iter(a) do
        local y=nextB()
        if y==nil then break end
        out[#out+1]=R.tuple(x,y)
    end
    return out
end
function R.keys(m) return R.transform(m,function(p) return p[1] end) end
function R.values(m) return R.transform(m,function(p) return p[2] end) end

-- Vector capacity is a logical high-water mark; Lua manages physical storage.
local function bound(a,i)
    i=index(i)
    assert(i<=#a,'index out of bounds')
    return i
end
function R.at(a,i)
    local v=R.get(a,i)
    assert(v~=nil,'index out of bounds')
    return v
end
function R.front(a) return R.at(a,0) end
function R.back(a) return R.at(a,#a-1) end
function R.capacity(a) return math.max(#a,a.cap or 0) end
function R.reserve(a,n) a.cap=math.max(R.capacity(a),index(n)); return a end
function R.shrink_to_fit(a) a.cap=#a; return a end
function R.insert(a,i,v)
    assert(v~=nil,'cannot insert nil')
    table.insert(a,bound(a,i)+1,v)
    return a
end
function R.push_back(a,v) return R.insert(a,#a,v) end
function R.push_front(a,v) return R.insert(a,0,v) end
R.push,R.append,R.emplace_back=R.push_back,R.push_back,R.push_back
function R.remove(a,i)
    R.reserve(a,#a)
    R.at(a,i)
    return table.remove(a,index(i)+1)
end
function R.pop_back(a) return R.remove(a,#a-1) end
function R.pop_front(a) return R.remove(a,0) end
R.pop=R.pop_back
function R.erase(a,i,j)
    if a.entries then
        local id=key(i)
        for p,e in ipairs(a.order) do
            if e==a.entries[id] then table.remove(a.order,p); a.entries[id]=nil; break end
        end
        return a
    end
    i=bound(a,i)
    j=bound(a,j or i+1)
    assert(j>=i,'reversed erase range')
    R.reserve(a,#a)
    for p=i+1,#a do a[p]=a[p+j-i] end
    return a
end
function R.clear(a)
    if a.entries then a.entries,a.order={},{}; return a end
    return R.erase(a,0,#a)
end
function R.resize(a,n,v)
    n=index(n)
    if n<#a then return R.erase(a,n,#a) end
    if v==nil then v=R.None end
    for i=#a+1,n do a[i]=v end
    return a
end
function R.extend(a,b)
    if a==b then b=R.collect(b) end
    for x in R.iter(b) do a[#a+1]=x end
    return a
end
function R.assign(a,b,v)
    if a==b then return a end
    R.clear(a)
    if numeric(b) then return R.resize(a,b,v) end
    return R.extend(a,b)
end
function R.slice(a,i,j)
    if type(a)=='string' then
        local n=#a
        i=index(i or 0); j=index(j or n)
        assert(j<=n,'string slice out of bounds')
        assert(j>=i,'reversed string slice range')
        return a:sub(i+1,j)
    end
    local out=R.list()
    for p=bound(a,i or 0)+1,bound(a,j or #a) do out[#out+1]=a[p] end
    return out
end
function R.swap(a,i,j)
    if j==nil then
        local tmp=R.collect(a)
        R.assign(a,i); R.assign(i,tmp)
    else
        local x,y=R.at(a,i),R.at(a,j)
        R.set(a,i,y); R.set(a,j,x)
    end
    return a
end
function R.reverse(a)
    for i=1,math.floor(#a/2) do local j=#a-i+1; a[i],a[j]=a[j],a[i] end
    return a
end
function R.sort(a,f)
    if f then table.sort(a,function(x,y) return f(x,y) end) else table.sort(a,less) end
    return a
end
function R.sorted(o,f) return R.sort(R.collect(o),f) end
function R.find_if(o,f)
    local i=0
    for x in R.iter(o) do if f(x) then return i end; i=i+1 end
    return -1
end
function R.find(o,v) return R.find_if(o,function(x) return R.eq(x,v) end) end
function R.contains(o,v)
    if type(o)=='string' then return type(v)=='string' and o:find(v,1,true)~=nil end
    if type(o)=='table' and o.entries then return o.entries[key(v)]~=nil end
    return R.find(o,v)~=-1
end
function R.count(o,v)
    local n=0
    for x in R.iter(o) do if R.eq(x,v) then n=n+1 end end
    return n
end

-- FIFO queues with constant-time removal of losing select cases.
local function push(q,node)
    node.prev,node.owner=q.last,q
    if q.last then q.last.next=node else q.first=node end
    q.last=node
end
local function unlink(node)
    local q=node.owner
    if node.prev then node.prev.next=node.next else q.first=node.next end
    if node.next then node.next.prev=node.prev else q.last=node.prev end
    node.prev,node.next,node.owner=nil,nil,nil
end
local function cancel(w)
    for _,node in ipairs(w) do unlink(node) end
end
local function register(w,q,i,v)
    local node={waiter=w,i=i,value=v}
    w[#w+1]=node
    push(q,node)
end
local function wake(node,value,err)
    local w=node.waiter
    cancel(w)
    w.i,w.value,w.err=node.i,value,err
    if w.task then push(tasks,w.task) end
end
local function tick()
    local t=tasks.first
    unlink(t)
    current=t
    local result=pack(coroutine.resume(t.co))
    current=nil
    if coroutine.status(t.co)=='dead' then
        t.result=result
        while t.joiners.first do wake(t.joiners.first) end
    elseif not t.wait then push(tasks,t) end
end
local function park(w)
    if current then
        -- Generator frames forward this suspension to the task coroutine.
        current.wait=w
        coroutine.yield()
        current.wait=nil
    else
        while not w.i do
            if not tasks.first then
                cancel(w)
                error('cooperative scheduler deadlock')
            end
            tick()
        end
    end
    if w.err then error(w.err,0) end
    return w.i,w.value
end
function R.spawn(fn,...)
    local args=pack(...)
    args.fn=fn
    local t={kind='Task',joiners={},co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}
    push(tasks,t)
    return t
end
function R.join(t)
    if not t.result then
        local w={task=current}
        register(w,t.joiners,1)
        park(w)
    end
    local r=t.result
    if not r[1] then error(r[2],0) end
    return unpack(r,2,r.n)
end
function R.yield(...)
    local co,main=coroutine.running()
    if co and not main then return coroutine.yield(...) end
    if tasks.first then tick() end
end
function R.channel(cap)
    return {kind='Channel',limit=cap and index(cap) or math.huge,head=1,tail=0,queue={},send={},recv={}}
end
function R.chan(n) return R.channel(n or 0) end
local function buffer(c,v)
    c.tail=c.tail+1
    c.queue[c.tail]=v
end
local function trySend(c,v)
    assert(not c.closed,'closed channel')
    if c.recv.first then wake(c.recv.first,v)
    elseif c.tail-c.head+1<c.limit then buffer(c,v)
    else return false end
    return true
end
local function tryRecv(c)
    local sender=c.send.first
    if c.head<=c.tail then
        local v=c.queue[c.head]
        c.queue[c.head],c.head=nil,c.head+1
        -- Reserve the freed slot before another sender can overtake this one.
        if sender then buffer(c,sender.value); wake(sender) end
        return true,v
    end
    if sender then wake(sender); return true,sender.value end
    return c.closed,nil
end
function R.send(c,v)
    if type(c)=='table' and c.kind=='Pid' then return actor_send(c,v) end
    assert(v~=nil,'cannot send nil')
    if not trySend(c,v) then
        local w={task=current}
        register(w,c.send,1,v)
        park(w)
    end
end
function R.recv(c)
    local ok,v=tryRecv(c)
    if ok then return v end
    local w={task=current}
    register(w,c.recv,1)
    local _,value=park(w)
    return value
end
R.receive=R.recv
function R.select(cases,hasDefault)
    for _,case in ipairs(cases) do
        assert(case[1]=='recv' or case[1]=='send','invalid select operation')
        assert(case[2].kind=='Channel','expected channel')
        assert(case[1]~='send' or case[3]~=nil,'cannot send nil')
    end
    -- Probe before registering so a select cannot rendezvous with itself.
    for i,case in ipairs(cases) do
        if case[1]=='recv' then
            local ok,v=tryRecv(case[2])
            if ok then return i,v end
        elseif trySend(case[2],case[3]) then return i,nil end
    end
    if hasDefault then return 0,nil end
    local w={task=current}
    for i,case in ipairs(cases) do register(w,case[2][case[1]],i,case[3]) end
    return park(w)
end
function R.close(c)
    c.closed=true
    while c.recv.first do wake(c.recv.first) end
    while c.send.first do wake(c.send.first,nil,'closed channel') end
end

-- Shared-nothing actors. Each actor owns an isolated state table and consumes
-- its FIFO mailbox one message at a time. Messages and spawn arguments are
-- deep-copied at the boundary; Pid capabilities are passed by reference.
local next_actor_id, actors, actor_names = 0, {}, {}
local function actor_name(v)
    if type(v)=='table' and v.kind=='Atom' then return v.name end
    return v
end
local function actor_copy(v, seen)
    if type(v)~='table' then
        local t=type(v)
        assert(t~='function' and t~='thread' and t~='userdata',
            'cannot send executable or host value to actor: '..t)
        return v
    end
    if R.numeric and R.numeric(v) then return v end
    local kind=rawget(v,'kind')
    if kind=='Atom' or kind=='None' or kind=='Pid' then return v end
    seen=seen or {}
    if seen[v] then return seen[v] end
    if kind=='List' then
        local out=R.list()
        seen[v]=out
        for i=1,#v do out[i]=actor_copy(v[i],seen) end
        return out
    end
    if kind=='Tuple' then
        local out=R.tuple()
        seen[v]=out
        for i=1,#v do out[i]=actor_copy(v[i],seen) end
        return out
    end
    if v.entries then
        local out={kind=kind or 'Map', entries={}, order={}}
        seen[v]=out
        for _,e in ipairs(v.order) do R.set(out,actor_copy(e.key,seen),actor_copy(e.value,seen)) end
        return out
    end
    if kind and v.tag==true then
        local out={kind=kind, tag=true}
        seen[v]=out
        for i=1,#v do out[i]=actor_copy(v[i],seen) end
        return out
    end
    error('cannot send value of kind '..tostring(kind)..' to actor; actors accept data values and Pid references')
end
local function resolve_actor(pid)
    if type(pid)=='table' and pid.kind=='Pid' then
        local a=actors[pid.id]
        if a and a.status~='stopped' then return a end
    end
    return nil
end
local function actor_deliver(a, env)
    local node=a.waits.first
    if node then wake(node, env)
    else
        a.tail=a.tail+1
        a.mailbox[a.tail]=env
    end
end
local function actor_receive(a)
    if a.head<=a.tail then
        local env=a.mailbox[a.head]
        a.mailbox[a.head],a.head=nil,a.head+1
        return env
    end
    local w={task=current}
    register(w,a.waits,1,nil)
    local _, env=park(w)
    return env
end
local function actor_error_text(err)
    if type(err)=='string' then return err end
    return R.str(err)
end
local function actor_finish(a, reason)
    a.status='stopped'
    if a.name and actor_names[a.name]==a.pid then actor_names[a.name]=nil end
    while a.head<=a.tail do
        local env=a.mailbox[a.head]
        a.mailbox[a.head],a.head=nil,a.head+1
        if env.reply then R.send(env.reply,R.Err(reason)) end
    end
    actors[a.id]=nil
    local monitors=a.monitors
    a.monitors={}
    for _,watcher_pid in ipairs(monitors) do
        local watcher=resolve_actor(watcher_pid)
        if watcher then actor_deliver(watcher,{__request=false,msg=R.tag('down',a.pid,reason)}) end
    end
end
local function actor_invoke(fn, ...)
    if R.call then return R.call(fn, ...) end
    return fn(...)
end
local function actor_loop(a)
    if current then current.actor=a end
    while not a.stop_requested do
        local env=actor_receive(a)
        local reply=env.reply
        local ok, value=pcall(actor_invoke,a.def.handler,a.state,env.msg)
        if ok then
            if reply then
                local copied_ok, copied=pcall(actor_copy,value)
                if copied_ok then R.send(reply,R.Ok(copied))
                else R.send(reply,R.Err(actor_error_text(copied))) end
            end
        else
            local reason=actor_error_text(value)
            if reply then R.send(reply,R.Err(reason)) end
            a.stop_requested=true
            if not a.stop_reason or a.stop_reason==R.atom('normal') then a.stop_reason=reason end
        end
        if not a.stop_requested then R.yield() end
    end
    actor_finish(a,a.stop_reason or R.atom('normal'))
end
function R.actor_def(name, init, handler)
    return {kind='ActorDef', name=name, init=init, handler=handler}
end
local function spawn_actor(def, name, args)
    assert(type(def)=='table' and def.kind=='ActorDef','expected an actor definition')
    assert(type(def.init)=='function' or type(def.init)=='table','invalid actor initializer')
    assert(type(def.handler)=='function' or type(def.handler)=='table','invalid actor handler')
    local copied={}
    for i=1,args.n do copied[i]=actor_copy(args[i]) end
    local ok, state=pcall(actor_invoke,def.init,unpack(copied,1,args.n))
    if not ok then error(state,0) end
    assert(type(state)=='table','actor state must be a table')
    next_actor_id=next_actor_id+1
    local pid={kind='Pid',id=next_actor_id}
    local nm=nil
    if name~=nil and name~=R.None then
        nm=actor_name(name)
        assert(type(nm)=='string' and nm~='','actor name must be an atom or string')
        assert(actor_names[nm]==nil,'actor name already registered: '..nm)
    end
    local a={
        id=next_actor_id, pid=pid, def=def, state=state, name=nm, status='running',
        mailbox={}, head=1, tail=0, waits={first=nil,last=nil},
        monitors={}, stop_requested=false, stop_reason=R.atom('normal')
    }
    actors[a.id]=a
    if nm then actor_names[nm]=pid end
    R.spawn(actor_loop,a)
    return pid
end
function R.actor_spawn(def, ...)
    return spawn_actor(def, nil, pack(...))
end
function R.actor_spawn_named(def, name, ...)
    return spawn_actor(def, name, pack(...))
end
actor_send=function(pid, v)
    local a=resolve_actor(pid)
    assert(a,'actor is not running')
    actor_deliver(a,{__request=false,msg=actor_copy(v)})
    return R.None
end
function R.ask(pid, msg)
    assert(type(pid)=='table' and pid.kind=='Pid','ask expects an actor Pid')
    local a=resolve_actor(pid)
    if not a then return R.Err(R.atom('stopped')) end
    local reply=R.channel(1)
    actor_deliver(a,{__request=true, reply=reply, msg=actor_copy(msg)})
    local result=R.recv(reply)
    if result==nil then return R.Err(R.atom('stopped')) end
    return result
end
function R.is_pid(v)
    return type(v)=='table' and v.kind=='Pid'
end
function R.whereis(name)
    local nm=actor_name(name)
    local pid=actor_names[nm]
    if pid and resolve_actor(pid) then return R.Some(pid) end
    return R.None
end
function R.stop(reason)
    local a=current and current.actor
    assert(a,'stop() can only be called inside an actor handler')
    a.stop_requested=true
    a.stop_reason=reason==nil and R.atom('normal') or reason
    return R.None
end
function R.crash(reason)
    if reason==nil then error('actor crashed',0) end
    if type(reason)=='string' then error(reason,0) end
    error(R.str(reason),0)
end
function R.monitor(target)
    local watcher=current and current.actor
    assert(watcher,'monitor() can only be called inside an actor handler')
    local a=resolve_actor(target)
    if not a then
        actor_deliver(watcher,{__request=false,msg=R.tag('down',target,R.atom('stopped'))})
        return R.None
    end
    for _,pid in ipairs(a.monitors) do
        if pid==watcher.pid then return R.None end
    end
    a.monitors[#a.monitors+1]=watcher.pid
    return R.None
end
function R.demonitor(target)
    local watcher=current and current.actor
    if not watcher then return R.None end
    local a=resolve_actor(target)
    if not a then return R.None end
    for i,pid in ipairs(a.monitors) do
        if pid==watcher.pid then table.remove(a.monitors,i); break end
    end
    return R.None
end
function R.upgrade(pid, def)
    assert(type(def)=='table' and def.kind=='ActorDef','upgrade expects an actor definition')
    local a=resolve_actor(pid)
    assert(a,'actor is not running')
    a.def=def
    return R.None
end

local ffi
local function native()
    if not ffi then
        local ok,mod=pcall(require,'ffi')
        assert(ok,'C interop requires LuaJIT ffi')
        ffi=mod
    end
    return ffi
end
function R.cdef(decl) return native().cdef(decl) end
function R.loadlib(name) return native().load(name) end
function R.cstr(ptr) return native().string(ptr) end
-- FFI returns 64-bit integers as cdata. Convert them to Simp numbers.
function R.cvalue(v)
    if type(v)~='cdata' then return v end
    local s=tostring(v)
    local digits=s:match('^(-?%d+)LL$') or s:match('^(-?%d+)ULL$')
    if digits then return R.num(digits) end
    return v
end
-- C takes machine numbers: convert arbitrary-precision values at the boundary.
local function cplain(v)
    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end
    return v
end
function R.cargs(...)
    local n=select('#',...)
    local a={}
    for i=1,n do a[i]=cplain((select(i,...))) end
    return unpack(a,1,n)
end
R.C=setmetatable({}, {
    __index=function(_,name) return function(...) return R.cvalue(native().C[name](R.cargs(...))) end end,
    __call=function(_,name,...) return R.cvalue(native().C[name](R.cargs(...))) end
})
end

-- Embedded after local R = {}. Magnitudes are unsigned decimal strings;
-- scale counts fractional places. Keep native results short enough that
-- LuaJIT's default tostring never rounds them or switches to exponent form.
do
    local mt = {}
    local function trim(s)
        local i = s:find('[^0]')
        return i and s:sub(i) or '0'
    end

    local function pad(s, n)
        if s == '0' or n == 0 then return s end
        return s .. string.rep('0', n)
    end

    local function make(sign, digits, scale)
        digits = trim(digits)
        if digits == '0' then return 0 end
        if scale < 0 then
            digits, scale = pad(digits, -scale), 0
        elseif scale > 0 then
            local last = #digits
            while scale > 0 and digits:byte(last) == 48 do
                last, scale = last - 1, scale - 1
            end
            digits = digits:sub(1, last)
        end
        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end
        return setmetatable({sign = sign, digits = digits, scale = scale}, mt)
    end

    function R.num(s)
        if type(s) ~= 'string' then error('expected numeric string') end
        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')
        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')
        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end
        exp = tonumber(exp or '0')
        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end
        return make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)
    end

    function R.numeric(v)
        if type(v) == 'number' then return v > -math.huge and v < math.huge end
        return type(v) == 'table' and getmetatable(v) == mt
    end

    local function parts(v)
        if not R.numeric(v) then error('expected finite number') end
        if type(v) == 'table' then return v.sign, v.digits, v.scale end
        if v == 0 then return 1, '0', 0 end
        if v % 1 ~= 0 then return parts(R.num(tostring(v))) end
        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)
        if v < 0 then return -1, s:sub(2), 0 end
        return 1, s, 0
    end

    function R.numberKey(v)
        local sign, d, k = parts(v)
        if k >= #d then
            d = '0.' .. string.rep('0', k - #d) .. d
        elseif k > 0 then
            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)
        end
        return (sign < 0 and '-' or '') .. d
    end

    local function cmp(a, b)
        if #a ~= #b then return #a < #b and -1 or 1 end
        if a == b then return 0 end
        return a < b and -1 or 1
    end

    local function align(a, i, b, j)
        local k = math.max(i, j)
        return pad(a, k-i), pad(b, k-j), k
    end

    function R.compare(x, y)
        local s, a, i = parts(x)
        local t, b, j = parts(y)
        if s ~= t then return s end
        return s * cmp(align(a, i, b, j))
    end

    function R.neg(x)
        local s, a, i = parts(x)
        return make(-s, a, i)
    end

    -- Compute a + direction*b, with a >= b for subtraction.
    local function combine(a, b, direction)
        local out, carry = {}, 0
        local n = math.max(#a, #b)
        for p = 0, n-1 do
            local x = p < #a and a:byte(#a-p)-48 or 0
            local y = p < #b and b:byte(#b-p)-48 or 0
            local z = x + direction*y + carry
            out[n-p+1] = string.char(48 + z%10)
            carry = math.floor(z/10)
        end
        out[1] = carry == 1 and '1' or ''
        return trim(table.concat(out))
    end

    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.
    local function chunks(d)
        local v = {}
        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end
        return v
    end

    local function mul(a, b)
        if a == '0' or b == '0' then return '0' end
        local x, y, out = chunks(a), chunks(b), {}
        for i = 1, #x do
            local carry = 0
            for j = 1, #y do
                local p = i+j-1
                local z = x[i]*y[j] + (out[p] or 0) + carry
                out[p], carry = z%1000000, math.floor(z/1000000)
            end
            out[i+#y] = carry
        end
        local text = {}
        for i = #out, 1, -1 do text[#text+1] = string.format('%06d', out[i]) end
        return trim(table.concat(text))
    end

    local function divide(a, b, fractional)
        if b == '0' then error('division by zero') end
        local multiples = {[0] = '0', b}
        for n = 2, 9 do multiples[n] = combine(multiples[n-1], b, 1) end
        local rem, out = '0', {}
        local function step(d)
            rem = trim(rem .. d)
            local n = 9
            while cmp(rem, multiples[n]) < 0 do n = n-1 end
            if n > 0 then rem = combine(rem, multiples[n], -1) end
            out[#out+1] = string.char(48+n)
        end
        for p = 1, #a do step(a:sub(p,p)) end
        local q = trim(table.concat(out))
        if not fractional or rem == '0' then return q, rem, 0 end

        -- A terminating reduced denominator divides 10^k for k <= log2(b).
        -- Continue far enough to distinguish it from a repeating quotient.
        local limit = math.max(4*#b, #b+34)
        out = {}
        while rem ~= '0' and #out < limit do step('0') end
        local frac = table.concat(out)
        if rem ~= '0' then
            if #q > 34 then return pad(q:sub(1,34), #q-34), rem, 0 end
            local places = q == '0' and frac:find('[^0]')+33 or 34-#q
            frac = frac:sub(1, places)
        end
        return q .. frac, rem, #frac
    end

    local function power(x, sign, exponent, scale)
        if scale ~= 0 then error('expected integer exponent') end
        if exponent == '0' then return 1 end
        if R.compare(x, 0) == 0 then
            if sign < 0 then error('division by zero') end
            return 0
        end
        if R.compare(x, 1) == 0 then return 1 end
        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end
        local n = tonumber(exponent)
        if n > 9007199254740991 then error('power exponent out of range') end
        local result = 1
        while n > 0 do
            if n%2 == 1 then result = R.arith('*', result, x) end
            n = math.floor(n/2)
            if n > 0 then x = R.arith('*', x, x) end
        end
        if sign < 0 then return R.arith('/', 1, result) end
        return result
    end

    function R.arith(op, x, y)
        local s, a, i = parts(x)
        local t, b, j = parts(y)
        if op == '*' then return make(s*t, mul(a,b), i+j) end
        if op == '^' or op == '**' then return power(x, t, b, j) end
        local k
        a, b, k = align(a, i, b, j)
        if op == '+' or op == '-' then
            if op == '-' then t = -t end
            if s == t then return make(s, combine(a,b,1), k) end
            if cmp(a,b) < 0 then return make(t, combine(b,a,-1), k) end
            return make(s, combine(a,b,-1), k)
        end
        if op == '/' or op == '//' or op == '%' then
            local q, r, places = divide(a, b, op == '/')
            if op == '/' then return make(s*t, q, places) end
            if s ~= t and r ~= '0' then
                q, r = combine(q,'1',1), combine(b,r,-1)
            end
            if op == '%' then return make(t, r, k) end
            return make(s*t, q, 0)
        end
        error('unknown arithmetic operator: ' .. tostring(op))
    end

    function R.abs(x)
        if R.compare(x,0) < 0 then return R.neg(x) end
        return x
    end
    function R.min(x,y)
        if R.compare(x,y) <= 0 then return x end
        return y
    end
    function R.max(x,y)
        if R.compare(x,y) >= 0 then return x end
        return y
    end
    function R.clamp(x,lo,hi)
        assert(R.compare(lo,hi) <= 0,'clamp bounds reversed')
        if R.compare(x,lo) < 0 then return lo end
        if R.compare(x,hi) > 0 then return hi end
        return x
    end
    function R.floor(x)
        local s,a,k = parts(x)
        if k == 0 then return make(s,a,0) end
        if #a <= k then return s < 0 and -1 or 0 end
        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)
        local v = make(s,whole,0)
        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end
        return v
    end
    function R.ceil(x)
        local s,a,k = parts(x)
        if k == 0 then return make(s,a,0) end
        if #a <= k then return s > 0 and 1 or 0 end
        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)
        local v = make(s,whole,0)
        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end
        return v
    end
    function R.round(x)
        local s,a,k = parts(x)
        if k == 0 then return make(s,a,0) end
        local whole = #a > k and a:sub(1,#a-k) or '0'
        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a
        local v = make(1,whole,0)
        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end
        if s < 0 then return R.neg(v) end
        return v
    end
    function R.gcd(a,b)
        local _,_,ka = parts(a); local _,_,kb = parts(b)
        assert(ka == 0 and kb == 0,'gcd expects integers')
        local x,y = R.abs(a),R.abs(b)
        while R.compare(y,0) ~= 0 do
            local r = R.arith('%',x,y)
            x,y = y,R.abs(r)
        end
        return x
    end
    function R.divmod(a,b)
        return R.tuple(R.arith('//',a,b), R.arith('%',a,b))
    end
    function R.sqrt(x)
        if R.compare(x,0) < 0 then error('sqrt of negative number') end
        if R.compare(x,0) == 0 then return 0 end
        local approx = tonumber(R.numberKey(x))
        if not approx or approx == math.huge then error('number out of range for sqrt') end
        local y = R.num(string.format('%.17g',math.sqrt(approx)))
        for _=1,8 do y = R.arith('/',R.arith('+',y,R.arith('/',x,y)),2) end
        return y
    end
    function R.pow(x,y) return R.arith('^',x,y) end
    function R.parse_int(text)
        if type(text) ~= 'string' or not text:match('^[+-]?%d+$') then return R.None end
        local ok,v = pcall(R.num,text)
        if not ok then return R.None end
        return R.Some(v)
    end
    function R.parse_decimal(text)
        if type(text) ~= 'string' or not text:match('^[+-]?[%d%.]+[eE]?[+-]?%d*$') then return R.None end
        local ok,v = pcall(R.num,text)
        if not ok then return R.None end
        return R.Some(v)
    end
    function R.random() return math.random() end
    function R.random_int(lo,hi)
        local a,b = tonumber(R.numberKey(lo)),tonumber(R.numberKey(hi))
        assert(a and b and a <= b,'invalid random range')
        return math.random(a,b)
    end
    function R.random_seed(seed)
        math.randomseed(tonumber(R.numberKey(seed)))
        return R.None
    end

    mt.__tostring, mt.__unm = R.numberKey, R.neg
    mt.__eq = function(a,b) return R.compare(a,b) == 0 end
    mt.__lt = function(a,b) return R.compare(a,b) < 0 end
    mt.__le = function(a,b) return R.compare(a,b) <= 0 end
    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do
        mt[name] = function(a,b) return R.arith(op,a,b) end
    end
end

do
local unpack = table.unpack or unpack
local spread, kw, named = {}, {}, {}
function R.spread(list) return setmetatable({list}, spread) end
function R.kw(map) return setmetatable({map}, kw) end
function R.named(name,value) return setmetatable({name,value}, named) end

function R.args(...)
    local a,k = R.list(), R.map('',{})
    local function keyword(name,value)
        assert(type(name)=='string', 'expected string keyword')
        assert(R.get(k,name)==nil, 'duplicate keyword: '..name)
        R.set(k,name,value)
    end
    for i=1,select('#',...) do
        local v = select(i,...)
        local marker = getmetatable(v)
        if marker==spread then
            assert(R.is(v[1],'List') or R.is(v[1],'Tuple'), 'expected list to spread')
            for _,x in ipairs(v[1]) do a[#a+1]=x end
        elseif marker==kw then
            assert(type(v[1])=='table' and v[1].entries, 'expected keyword map')
            for _,e in ipairs(v[1].order) do keyword(e.key,e.value) end
        elseif marker==named then
            keyword(v[1],v[2])
        else
            assert(v~=nil, 'use None instead of nil')
            a[#a+1]=v
        end
    end
    return a,k
end

-- Keep keywords marked so forwarding through a vararg wrapper is lossless.
function R.call(fn,...)
    for i=1,select('#',...) do
        local marker = getmetatable((select(i,...)))
        if marker==spread or marker==kw or marker==named then
            local a,k = R.args(...)
            if #k.order>0 then a[#a+1]=R.kw(k) end
            return fn(unpack(a))
        end
    end
    return fn(...)
end

local callable = {__call=function(self,...) return R.call(self.fn,...) end}
local nameKey,docKey,wrappedKey = R.atom('name'),R.atom('doc'),R.atom('wrapped')
function R.fn(name,fn,doc)
    return setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)
end
R.FunTools = {__module=true}
function R.FunTools.wraps(original)
    return function(wrapper)
        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end
        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original
        return wrapper
    end
end
function R.field(v,name)
    if v.__module then
        assert(v[name]~=nil,'unknown field: '..name)
        return v[name]
    end
    return R.get(v,R.atom(name))
end
function R.dot(receiver,name,fallback,...)
    if receiver==R.C then return R.call(R.C[name],...) end
    if type(receiver)=='table' and receiver.__module then
        assert(name:sub(1,1)~='_', 'private module field: '..name)
        local field = R.get(receiver,name)
        assert(field~=nil, 'unknown module field: '..name)
        return R.call(field,...)
    end
    if type(receiver)=='table' and (receiver.entries or receiver.kind=='Fn') then
        local field=R.get(receiver,R.atom(name))
        if field~=nil then return R.call(field,...) end
    end
    return R.call(fallback,receiver,...)
end

local function kind(v)
    if R.numeric(v) then return 'Num' end
    local t = type(v)
    if t=='table' then return rawget(v,'kind') or t end
    if t=='string' then return 'Str' end
    if t=='boolean' then return 'Bool' end
    if t=='function' then return 'Fn' end
    return t
end

-- Split only outside nested generic arguments.
local function split(s,sep)
    local parts,start,depth = {},1,0
    for i=1,#s do
        local c=s:sub(i,i)
        if c=='[' or c=='<' or c=='{' then depth=depth+1
        elseif c==']' or c=='>' or c=='}' then depth=depth-1
        elseif depth==0 and c==sep then
            parts[#parts+1]=s:sub(start,i-1)
            start=i+1
        end
    end
    parts[#parts+1]=s:sub(start)
    return parts
end
local function isChar(v)
    return type(v)=='string' and v:match('^[%z\1-\127\194-\244][\128-\191]*$')~=nil
end
local function dynamicType(v)
    local t=kind(v)
    if t=='Num' then return R.numberKey(v):find('%.') and 'Decimal' or 'Int' end
    if t=='Str' and isChar(v) then return 'Char' end
    return t
end
local function matches(v,s,G)
    local union=split(s,'|')
    if #union>1 then
        -- Only commit bindings from a successful alternative.
        for _,alt in ipairs(union) do
            local trial=setmetatable({}, {__index=G})
            if matches(v,alt,trial) then
                for name,t in pairs(trial) do G[name]=t end
                return true
            end
        end
        return false
    end
    local record,keys=s:match('^([%w_]+)%%{(.*)}$')
    if record then
        if kind(v)~=record or type(v)~='table' or not v.entries then return false end
        local required,extras={},{}
        for k in keys:gmatch('[^,]+') do
            local prefix=k:sub(1,1)
            if prefix=="'" then extras[#extras+1]=k
            else
                local key
                if prefix=='@' then key=R.atom(k:sub(2))
                else key=k:sub(2):gsub('..',function(pair) return string.char(tonumber(pair,16)) end) end
                if R.get(v,key)==nil then return false end
                required[key]=true
            end
        end
        if #extras==0 then return true end
        local function accepts(extra,t)
            local g=G[extra]
            if g==nil then return true end
            if type(g)=='string' then return g==t end
            if type(g)=='table' then return g[t]==true end
            return false
        end
        local function repr(key)
            if type(key)=='string' then return 's'..key end
            if R.numeric(key) then return 'n'..R.numberKey(key) end
            if type(key)=='table' and key.kind=='Atom' then return 'a'..key.name end
            return type(key)..R.str(key)
        end
        local available={}
        for _,e in ipairs(v.order) do
            if not required[e.key] then
                available[#available+1]={key=e.key,type=dynamicType(e.key)}
            end
        end
        table.sort(available,function(a,b)
            if a.type~=b.type then return a.type<b.type end
            return repr(a.key)<repr(b.key)
        end)
        local assignment,used,results={},{},{}
        local found=false
        local function search(pos)
            if pos>#extras then
                found=true
                for i,extra in ipairs(extras) do
                    local set=results[extra]
                    if not set then set={}; results[extra]=set end
                    set[assignment[i]]=true
                end
                return
            end
            local extra=extras[pos]
            for idx,cand in ipairs(available) do
                if not used[idx] and accepts(extra,cand.type) then
                    used[idx]=true
                    assignment[pos]=cand.type
                    search(pos+1)
                    used[idx]=false
                    assignment[pos]=nil
                end
            end
        end
        search(1)
        if not found then return false end
        for extra,set in pairs(results) do G[extra]=set end
        return true
    end
    local base,args=s:match('^([%w_]+)%[(.*)%]$')
    if not base then base,args=s:match('^([%w_]+)<(.*)>$') end
    if not base then base,args=s:match("^([%w_]+)('[%w_]+)$") end
    base=base or s
    if base=='Any' then return true end
    if base:sub(1,1)=="'" then
        local t=dynamicType(v)
        if type(G[base])=='table' then
            if not G[base][t] then return false end
            G[base]=t
            return true
        end
        if G[base] then return G[base]==t end
        G[base]=t
        return true
    end
    if base=='Option' then return v==R.None or (R.is(v,'Some',1) and (not args or matches(v[1],args,G))) end
    if base=='Result' then return R.is(v,'Ok',1) or R.is(v,'Err',1) end
    if base=='Decimal' then return R.numeric(v) end
    if base=='Char' then return isChar(v) end
    if base=='Number' then return R.numeric(v) end
    if base=='Int' then return R.numeric(v) and not R.numberKey(v):find('%.') end
    if kind(v)~=base then return false end
    if not args then return true end
    local types=split(args,',')
    if base=='List' then
        if #types~=1 then return false end
        for _,x in ipairs(v) do if not matches(x,types[1],G) then return false end end
    elseif base=='Map' then
        if #types~=2 then return false end
        for _,e in ipairs(v.order) do
            if not matches(e.key,types[1],G) or not matches(e.value,types[2],G) then return false end
        end
    elseif base=='Tuple' then
        if #types~=#v then return false end
        for i,t in ipairs(types) do if not matches(v[i],t,G) then return false end end
    end
    return true
end
function R.typed(value,s,G,label)
    assert(matches(value,(s:gsub('%s+','')),G or {}), 'expected '..(label or s)..', got '..kind(value))
    return value
end
R.listAssign = R.assign
function R.assign(old,new)
    assert(kind(old)==kind(new), 'cannot assign '..kind(new)..' to '..kind(old))
    return new
end

R.ops = {}
local active = setmetatable({}, {__mode='k'})
function R.bin(op,a,b)
    local fn=R.ops[op]
    if fn then
        -- Re-entering the same operator from its overload uses the built-in.
        local thread=coroutine.running() or R
        local busy=active[thread] or {}
        if not busy[op] then
            active[thread],busy[op]=busy,true
            local ok,result=pcall(R.call,fn,a,b)
            busy[op]=nil
            if not ok then error(result,0) end
            return result
        end
    end
    if op=='in' then return R.contains(b,a) end
        if op=='is' then return rawequal(a,b) end
        if op=='==' then return R.eq(a,b) end
    if op=='!=' or op=='~=' then return not R.eq(a,b) end
    local cmp
    if R.numeric(a) and R.numeric(b) then
        if op~='<' and op~='>' and op~='<=' and op~='>=' then return R.arith(op,a,b) end
        cmp=R.compare(a,b)
    elseif type(a)=='string' and type(b)=='string' then
        if op=='+' or op=='..' then return a..b end
        if op=='/' then
            if a=='' then return b end
            return (a:gsub('/+$',''))..'/'..(b:gsub('^/+',''))
        end
        cmp=a==b and 0 or (a<b and -1 or 1)
    end
    if cmp then
        if op=='<' then return cmp<0 end
        if op=='>' then return cmp>0 end
        if op=='<=' then return cmp<=0 end
        if op=='>=' then return cmp>=0 end
    end
    error('unsupported operator: '..kind(a)..' '..op..' '..kind(b))
end

-- `?` raises an unwind marker that R.catch turns into an early return from
-- the innermost R.fn call. This keeps ? usable inside short-circuit
-- expressions, arguments, closures and if-expressions.
local unwind = {}
function R.propagate(v)
    if R.is(v,'Err') or v==R.None then
        error({[unwind]=true,value=v},0)
    end
    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')
    return v[1]
end
function R.catch(fn)
    return function(...)
        local ok,value=pcall(fn,...)
        if ok then return value end
        if type(value)=='table' and value[unwind] then return value.value end
        error(value,0)
    end
end
end

-- Higher-level pure Lua standard library used by the implicit Prelude.
do
local task_join = R.join
local function kind(v) return type(v)=='table' and v.kind or nil end
local function is_some(v) return R.is(v,'Some',1) end
local function is_ok(v) return R.is(v,'Ok',1) end
local function is_err(v) return R.is(v,'Err',1) end
local function present(v) return is_some(v) or is_ok(v) end
local function message(v)
    if type(v)=='string' then return v end
    return R.str(v)
end
local function order(a,b)
    if R.numeric(a) and R.numeric(b) then return R.compare(a,b) end
    if a < b then return -1 end
    if a > b then return 1 end
    return 0
end
local function utf8chars(s)
    local out = {}
    local i,n = 1,#s
    while i <= n do
        local b = s:byte(i)
        local width = 1
        if b >= 240 then width = 4 elseif b >= 224 then width = 3 elseif b >= 192 then width = 2 end
        if i + width - 1 > n then width = 1 end
        out[#out+1] = s:sub(i,i+width-1)
        i = i + width
    end
    return out
end

-- ---- strings ----
function R.split(text, separator)
    assert(type(text)=='string' and type(separator)=='string','split expects strings')
    local out = R.list()
    if separator == '' then
        out = utf8chars(text)
        return out
    end
    local pos = 1
    while true do
        local first,last = text:find(separator,pos,true)
        if not first then out[#out+1] = text:sub(pos); break end
        out[#out+1] = text:sub(pos,first-1)
        pos = last + 1
    end
    return out
end
function R.join(items, separator)
    if separator == nil then return task_join(items) end
    assert(type(separator)=='string','join separator must be a string')
    local parts = {}
    local i = 0
    for value in R.iter(items) do
        i = i + 1
        parts[i] = type(value)=='string' and value or R.str(value)
    end
    return table.concat(parts,separator)
end
function R.lower(text)
    assert(type(text)=='string','lower expects a string')
    return string.lower(text)
end
function R.upper(text)
    assert(type(text)=='string','upper expects a string')
    return string.upper(text)
end
function R.trim(text)
    assert(type(text)=='string','trim expects a string')
    return (text:gsub('^%s+',''):gsub('%s+$',''))
end
function R.trim_start(text)
    assert(type(text)=='string','trim_start expects a string')
    return (text:gsub('^%s+',''))
end
function R.trim_end(text)
    assert(type(text)=='string','trim_end expects a string')
    return (text:gsub('%s+$',''))
end
function R.starts_with(text,prefix)
    assert(type(text)=='string' and type(prefix)=='string','starts_with expects strings')
    return text:sub(1,#prefix) == prefix
end
function R.ends_with(text,suffix)
    assert(type(text)=='string' and type(suffix)=='string','ends_with expects strings')
    return suffix == '' or text:sub(#text-#suffix+1) == suffix
end
function R.replace(text,old,new)
    assert(type(text)=='string' and type(old)=='string' and type(new)=='string','replace expects strings')
    if old == '' then return text end
    local out,pos = {},1
    while true do
        local first,last = text:find(old,pos,true)
        if not first then out[#out+1] = text:sub(pos); break end
        out[#out+1] = text:sub(pos,first-1)
        out[#out+1] = new
        pos = last + 1
    end
    return table.concat(out)
end
function R.utf8_len(text)
    assert(type(text)=='string','utf8_len expects a string')
    return #utf8chars(text)
end
function R.utf8_chars(text)
    assert(type(text)=='string','utf8_chars expects a string')
    local out = R.list()
    for _,ch in ipairs(utf8chars(text)) do out[#out+1] = ch end
    return out
end
function R.utf8_slice(text,first,last)
    assert(type(text)=='string','utf8_slice expects a string')
    local chars = utf8chars(text)
    local i = first and tonumber(R.numberKey(first)) or 0
    local j = last and tonumber(R.numberKey(last)) or #chars
    assert(i >= 0 and j >= i and j <= #chars,'utf8_slice out of bounds')
    local out = {}
    for p=i+1,j do out[#out+1] = chars[p] end
    return table.concat(out)
end

-- ---- Option and Result ----
function R.is_some(v) return is_some(v) end
function R.is_none(v) return v == R.None end
function R.is_ok(v) return is_ok(v) end
function R.is_err(v) return is_err(v) end
function R.ok(v)
    if is_ok(v) then return R.Some(v[1]) end
    if is_err(v) then return R.None end
    if v == R.None or is_some(v) then return v end
    error('expected Result or Option')
end
function R.err(v)
    if is_err(v) then return R.Some(v[1]) end
    if is_ok(v) then return R.None end
    error('expected Result')
end
function R.unwrap(v)
    if present(v) then return v[1] end
    if v == R.None then error('called unwrap on None') end
    if is_err(v) then error('called unwrap on Err: '..R.str(v[1])) end
    error('expected Option or Result')
end
function R.unwrap_err(v)
    if is_err(v) then return v[1] end
    if is_ok(v) then error('called unwrap_err on Ok: '..R.str(v[1])) end
    error('expected Result')
end
function R.expect(v,text)
    if present(v) then return v[1] end
    local msg = message(text)
    if v == R.None then error(msg..': None') end
    if is_err(v) then error(msg..': '..R.str(v[1])) end
    error('expected Option or Result')
end
function R.expect_err(v,text)
    if is_err(v) then return v[1] end
    local msg = message(text)
    if is_ok(v) then error(msg..': Ok('..R.str(v[1])..')') end
    error('expected Result')
end
function R.unwrap_or(v,fallback)
    if present(v) then return v[1] end
    if v == R.None or is_err(v) then return fallback end
    error('expected Option or Result')
end
function R.unwrap_or_else(v,fn)
    if present(v) then return v[1] end
    if v == R.None then return fn() end
    if is_err(v) then return fn(v[1]) end
    error('expected Option or Result')
end
function R.map_err(v,fn)
    if is_err(v) then return R.Err(fn(v[1])) end
    if is_ok(v) or v == R.None or is_some(v) then return v end
    error('expected Result or Option')
end
function R.and_then(v,fn)
    if v == R.None or is_err(v) then return v end
    if present(v) then return fn(v[1]) end
    error('expected Option or Result')
end
function R.or_else(v,fn)
    if v == R.None then return fn() end
    if is_err(v) then return fn(v[1]) end
    if present(v) then return v end
    error('expected Option or Result')
end
function R.option_or(v,fallback)
    if present(v) then return v end
    if v == R.None or is_err(v) then return fallback end
    error('expected Option or Result')
end
function R.ok_or(v,err)
    if is_some(v) then return R.Ok(v[1]) end
    if v == R.None then return R.Err(err) end
    if is_ok(v) or is_err(v) then return v end
    error('expected Option or Result')
end
function R.ok_or_else(v,fn)
    if is_some(v) then return R.Ok(v[1]) end
    if v == R.None then return R.Err(fn()) end
    if is_ok(v) or is_err(v) then return v end
    error('expected Option or Result')
end
function R.is_some_and(v,predicate)
    if not is_some(v) then return false end
    return predicate(v[1]) == true
end
function R.is_ok_and(v,predicate)
    if not is_ok(v) then return false end
    return predicate(v[1]) == true
end
function R.inspect(v,fn)
    if present(v) then fn(v[1]) end
    return v
end
function R.map_or(v,fallback,fn)
    if present(v) then return fn(v[1]) end
    if v == R.None or is_err(v) then return fallback end
    error('expected Option or Result')
end
function R.map_or_else(v,fallback,fn)
    if present(v) then return fn(v[1]) end
    if v == R.None then return fallback() end
    if is_err(v) then return fallback(v[1]) end
    error('expected Option or Result')
end
function R.flatten(v)
    if present(v) then return v[1] end
    if v == R.None or is_err(v) then return v end
    error('expected Option or Result')
end

-- ---- collections ----
function R.flat_map(items,fn)
    local out = R.list()
    for value in R.iter(items) do
        for nested in R.iter(fn(value)) do out[#out+1] = nested end
    end
    return out
end
function R.filter_map(items,fn)
    local out = R.list()
    for value in R.iter(items) do
        local mapped = fn(value)
        if is_some(mapped) then out[#out+1] = mapped[1] end
    end
    return out
end
function R.partition(items,predicate)
    local yes,no = R.list(),R.list()
    for value in R.iter(items) do
        if predicate(value) then yes[#yes+1] = value else no[#no+1] = value end
    end
    return R.tuple(yes,no)
end
function R.group_by(items,keyfn)
    local out = R.map('',{})
    for value in R.iter(items) do
        local key = keyfn(value)
        local bucket = R.get(out,key)
        if bucket == nil then bucket = R.list(); R.set(out,key,bucket) end
        bucket[#bucket+1] = value
    end
    return out
end
function R.unique(items)
    local out = R.list()
    for value in R.iter(items) do
        local exists = false
        for _,seen in ipairs(out) do if R.eq(seen,value) then exists = true; break end end
        if not exists then out[#out+1] = value end
    end
    return out
end
function R.take(items,count)
    local n = tonumber(R.numberKey(count))
    assert(n and n >= 0,'take count must be nonnegative')
    local out, i = R.list(),0
    for value in R.iter(items) do
        if i >= n then break end
        out[#out+1] = value; i = i + 1
    end
    return out
end
function R.skip(items,count)
    local n = tonumber(R.numberKey(count))
    assert(n and n >= 0,'skip count must be nonnegative')
    local out, i = R.list(),0
    for value in R.iter(items) do
        if i >= n then out[#out+1] = value end
        i = i + 1
    end
    return out
end
function R.take_while(items,predicate)
    local out = R.list()
    for value in R.iter(items) do
        if not predicate(value) then break end
        out[#out+1] = value
    end
    return out
end
function R.skip_while(items,predicate)
    local out, keeping = R.list(),false
    for value in R.iter(items) do
        if not keeping and not predicate(value) then keeping = true end
        if keeping then out[#out+1] = value end
    end
    return out
end
function R.min_by(items,keyfn)
    local found,best,bestKey = false,nil,nil
    for value in R.iter(items) do
        if not found then
            found,best,bestKey = true,value,keyfn(value)
        else
            local key = keyfn(value)
            if order(key,bestKey) < 0 then best,bestKey = value,key end
        end
    end
    if not found then return R.None end
    return R.Some(best)
end
function R.max_by(items,keyfn)
    local found,best,bestKey = false,nil,nil
    for value in R.iter(items) do
        if not found then
            found,best,bestKey = true,value,keyfn(value)
        else
            local key = keyfn(value)
            if order(key,bestKey) > 0 then best,bestKey = value,key end
        end
    end
    if not found then return R.None end
    return R.Some(best)
end
function R.sort_by(items,keyfn)
    local out = R.collect(items)
    local keyed = {}
    for i,value in ipairs(out) do keyed[i] = {value=value, key=keyfn(value), index=i} end
    table.sort(keyed,function(a,b)
        local c = order(a.key,b.key)
        if c ~= 0 then return c < 0 end
        return a.index < b.index
    end)
    for i,item in ipairs(keyed) do out[i] = item.value end
    return out
end
function R.index_of(items,value) return R.find(items,value) end
function R.sum_by(items,fn)
    local sum = 0
    for value in R.iter(items) do sum = R.arith('+',sum,fn(value)) end
    return sum
end

-- ---- maps ----
function R.entries(m)
    assert(type(m)=='table' and m.entries,'entries expects a Map')
    local out = R.list()
    for tuple in R.iter(m) do out[#out+1] = tuple end
    return out
end
function R.has_key(m,key)
    assert(type(m)=='table' and m.entries,'has_key expects a Map')
    return R.get(m,key) ~= nil
end
function R.get_or(m,key,fallback)
    local value = R.get(m,key)
    if value == nil then return fallback end
    return value
end
function R.merge(a,b)
    assert(type(a)=='table' and a.entries and type(b)=='table' and b.entries,'merge expects Maps')
    local name = a.kind == 'Map' and '' or a.kind
    local out = R.map(name,{})
    for _,e in ipairs(a.order) do R.set(out,e.key,e.value) end
    for _,e in ipairs(b.order) do R.set(out,e.key,e.value) end
    return out
end
function R.map_values(m,fn)
    assert(type(m)=='table' and m.entries,'map_values expects a Map')
    local name = m.kind == 'Map' and '' or m.kind
    local out = R.map(name,{})
    for _,e in ipairs(m.order) do R.set(out,e.key,fn(e.value)) end
    return out
end
function R.put(m,key,value)
    assert(type(m)=='table' and m.entries,'put expects a Map')
    R.set(m,key,value)
    return m
end
function R.update(m,key,fn)
    assert(type(m)=='table' and m.entries,'update expects a Map')
    local current = R.get(m,key)
    if current == nil then return m end
    R.set(m,key,fn(current))
    return m
end

-- ---- files, environment and paths ----
local function io_available() return type(io)=='table' and io.open ~= nil end
function R.cli_args()
    local out = R.list()
    if type(arg) ~= 'table' then return out end
    local n = 0
    for k in pairs(arg) do if type(k)=='number' and k > n then n = k end end
    for i=1,n do out[#out+1] = tostring(arg[i]) end
    return out
end
function R.env(name)
    assert(type(name)=='string','env expects a variable name')
    local ok,value = pcall(function() return os.getenv(name) end)
    if not ok or value == nil then return R.None end
    return R.Some(value)
end
function R.read_file(path)
    assert(type(path)=='string','read_file expects a path')
    if not io_available() then return R.Err('io library unavailable') end
    local f,err = io.open(path,'rb')
    if not f then return R.Err(err or 'cannot open file') end
    local data = f:read('*a')
    f:close()
    if data == nil then return R.Err('cannot read file') end
    return R.Ok(data)
end
function R.write_file(path,data)
    assert(type(path)=='string','write_file expects a path')
    if type(data) ~= 'string' then data = R.str(data) end
    if not io_available() then return R.Err('io library unavailable') end
    local f,err = io.open(path,'wb')
    if not f then return R.Err(err or 'cannot open file') end
    local ok,writeErr = f:write(data)
    f:close()
    if not ok then return R.Err(writeErr or 'cannot write file') end
    return R.Ok(true)
end
function R.read_stdin()
    if type(io) ~= 'table' or io.read == nil then return R.Err('io library unavailable') end
    local data = io.read('*a')
    if data == nil then return R.Err('cannot read stdin') end
    return R.Ok(data)
end
function R.exit(code)
    local n = code and tonumber(R.numberKey(code)) or 0
    if os and os.exit then os.exit(n) end
    return R.None
end
function R.path_join(a,b)
    assert(type(a)=='string' and type(b)=='string','path_join expects strings')
    if b:sub(1,1) == '/' or a == '' then return b end
    if b == '' then return a end
    if a:sub(-1) == '/' then return a..b end
    return a..'/'..b
end
function R.path_dirname(path)
    assert(type(path)=='string','path_dirname expects a string')
    local trimmed = path:gsub('/+$','')
    local i = trimmed:match('^.*()/')
    if not i then return '.' end
    if i == 1 then return '/' end
    return trimmed:sub(1,i-1)
end
function R.path_basename(path)
    assert(type(path)=='string','path_basename expects a string')
    local trimmed = path:gsub('/+$','')
    return trimmed:match('([^/]*)$') or ''
end
function R.path_ext(path)
    assert(type(path)=='string','path_ext expects a string')
    local base = path:match('([^/]*)$') or ''
    local dot = base:match('()%.')
    while dot do
        local nextDot = base:match('()%.',dot+1)
        if not nextDot then break end
        dot = nextDot
    end
    if not dot or dot == 1 then return '' end
    return base:sub(dot)
end
local function shell_quote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end
local function shell_ok(cmd)
    local ok = os.execute(cmd)
    return ok == true or ok == 0
end
function R.cwd()
    local ok, value = pcall(function() return os.getenv('PWD') end)
    if ok and type(value) == 'string' and value ~= '' then return value end
    return '.'
end
function R.path_exists(path)
    assert(type(path)=='string','path_exists expects a string')
    local f = io.open(path,'rb')
    if f then f:close(); return true end
    return shell_ok('test -e ' .. shell_quote(path))
end
function R.make_dir(path)
    assert(type(path)=='string','make_dir expects a string')
    if path == '' then return false end
    return shell_ok('mkdir -p -- ' .. shell_quote(path))
end
function R.remove_tree(path)
    assert(type(path)=='string','remove_tree expects a string')
    if path == '' or path == '/' then return false end
    return shell_ok('rm -rf -- ' .. shell_quote(path))
end
function R.list_dir(path)
    assert(type(path)=='string','list_dir expects a string')
    local out = R.list()
    local p = io.popen('find ' .. shell_quote(path) .. " -mindepth 1 -maxdepth 1 -printf '%f\\n' 2>/dev/null")
    if not p then return out end
    local names = {}
    for line in p:lines() do names[#names+1] = line end
    p:close()
    table.sort(names)
    for i=1,#names do out[i] = names[i] end
    return out
end
function R.copy_file(src,dst)
    assert(type(src)=='string' and type(dst)=='string','copy_file expects paths')
    local input = io.open(src,'rb')
    if not input then return R.Err('cannot open ' .. src) end
    local data = input:read('*a')
    input:close()
    return R.write_file(dst, data)
end
function R.script_path()
    if type(debug) ~= 'table' or type(debug.getinfo) ~= 'function' then return '' end
    local info = debug.getinfo(1, 'S')
    if type(info) ~= 'table' then return '' end
    local source = info.source or ''
    if source:sub(1, 1) == '@' then return source:sub(2) end
    return ''
end
function R.shell_quote(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end
function R.run_command(cmd)
    assert(type(cmd)=='string','run_command expects a string')
    local marker = '__SIMP_RC__'
    local p = io.popen('(' .. cmd .. ') 2>&1; printf "\\n' .. marker .. '%s\\n" "$?"')
    if not p then return R.list(-1, '') end
    local lines = {}
    for line in p:lines() do lines[#lines+1] = line end
    p:close()
    local text = table.concat(lines, '\n')
    local idx = text:match('()\n' .. marker .. '%d+\n?$')
    if not idx then return R.list(-1, text) end
    local rc = tonumber(text:sub(idx + 1 + #marker):match('^(%d+)'))
    return R.list(rc or -1, text:sub(1, idx - 1))
end
function R.sha256(text, raw)
    assert(type(text) == 'string', 'sha256 expects a string')
    local U = 4294967296
    local function u32(x) return x % U end
    local bitlib = rawget(_G, 'bit')
    if not bitlib then
        local ok, m = pcall(require, 'bit')
        if ok then bitlib = m end
    end
    if not bitlib then bitlib = rawget(_G, 'bit32') end
    local band, bor, bxor, bnot, rrot
    if bitlib and bitlib.band then
        band = function(a,b) return u32(bitlib.band(a,b)) end
        bor = function(a,b) return u32(bitlib.bor(a,b)) end
        bxor = function(a,b) return u32(bitlib.bxor(a,b)) end
        bnot = function(a) return u32(bitlib.bnot(a)) end
        if bitlib.ror then
            rrot = function(x,n) return u32(bitlib.ror(x,n)) end
        elseif bitlib.rrotate then
            rrot = function(x,n) return u32(bitlib.rrotate(x,n)) end
        else
            local rshift, lshift = bitlib.rshift, bitlib.lshift
            rrot = function(x,n)
                n = n % 32
                if n == 0 then return u32(x) end
                return u32(bor(u32(rshift(x,n)), u32(lshift(x, 32 - n))))
            end
        end
    else
        band = function(a,b)
            a, b = u32(a), u32(b)
            local res, p = 0, 1
            for _ = 1, 32 do
                local aa, bb = a % 2, b % 2
                if aa == 1 and bb == 1 then res = res + p end
                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2
            end
            return res
        end
        bor = function(a,b)
            a, b = u32(a), u32(b)
            local res, p = 0, 1
            for _ = 1, 32 do
                local aa, bb = a % 2, b % 2
                if aa == 1 or bb == 1 then res = res + p end
                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2
            end
            return res
        end
        bxor = function(a,b)
            a, b = u32(a), u32(b)
            local res, p = 0, 1
            for _ = 1, 32 do
                local aa, bb = a % 2, b % 2
                if aa ~= bb then res = res + p end
                a, b, p = (a - aa) / 2, (b - bb) / 2, p * 2
            end
            return res
        end
        bnot = function(a) return U - 1 - u32(a) end
        local function rshift(a,n) n = n % 32; return math.floor(u32(a) / 2^n) end
        local function lshift(a,n) n = n % 32; return u32(u32(a) * 2^n) end
        rrot = function(x,n)
            n = n % 32
            if n == 0 then return u32(x) end
            return u32(rshift(x,n) + lshift(x, 32 - n))
        end
    end
    local K = {
        0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
        0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
        0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
        0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
        0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
        0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
        0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
        0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
    }
    local H = {0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19}
    local msg = text
    local bits = #msg * 8
    msg = msg .. string.char(128)
    local pad = (56 - (#msg % 64)) % 64
    if pad > 0 then msg = msg .. string.rep(string.char(0), pad) end
    local hi, lo = math.floor(bits / U), bits % U
    for shift = 24, 0, -8 do msg = msg .. string.char(math.floor(hi / (2^shift)) % 256) end
    for shift = 24, 0, -8 do msg = msg .. string.char(math.floor(lo / (2^shift)) % 256) end
    local w = {}
    for pos = 1, #msg, 64 do
        local chunk = msg:sub(pos, pos + 63)
        for i = 1, 16 do
            local b1, b2, b3, b4 = chunk:byte((i-1)*4+1, (i-1)*4+4)
            w[i] = ((b1*256 + b2)*256 + b3)*256 + b4
        end
        for i = 17, 64 do
            local x, y = w[i-15], w[i-2]
            local s0 = bxor(bxor(rrot(x,7), rrot(x,18)), math.floor(x / 8))
            local s1 = bxor(bxor(rrot(y,17), rrot(y,19)), math.floor(y / 1024))
            w[i] = (w[i-16] + s0 + w[i-7] + s1) % U
        end
        local a,b,c,d,e,f,g,h = H[1],H[2],H[3],H[4],H[5],H[6],H[7],H[8]
        for i = 1, 64 do
            local S1 = bxor(bxor(rrot(e,6), rrot(e,11)), rrot(e,25))
            local ch = bxor(band(e,f), band(bnot(e),g))
            local temp1 = (h + S1 + ch + K[i] + w[i]) % U
            local S0 = bxor(bxor(rrot(a,2), rrot(a,13)), rrot(a,22))
            local maj = bxor(bxor(band(a,b), band(a,c)), band(b,c))
            local temp2 = (S0 + maj) % U
            h, g, f, e = g, f, e, (d + temp1) % U
            d, c, b, a = c, b, a, (temp1 + temp2) % U
        end
        H[1] = (H[1] + a) % U; H[2] = (H[2] + b) % U; H[3] = (H[3] + c) % U; H[4] = (H[4] + d) % U
        H[5] = (H[5] + e) % U; H[6] = (H[6] + f) % U; H[7] = (H[7] + g) % U; H[8] = (H[8] + h) % U
    end
    if raw then
        local bytes = {}
        for i = 1, 8 do
            local v = H[i]
            bytes[i] = string.char(math.floor(v / 16777216) % 256, math.floor(v / 65536) % 256, math.floor(v / 256) % 256, v % 256)
        end
        return table.concat(bytes)
    end
    local out = {}
    for i = 1, 8 do out[i] = string.format('%08x', H[i]) end
    return table.concat(out)
end
end


do
local unpack = table.unpack or unpack
local function wrap(lib,name)
    return function(...)
        local fn=assert(lib and lib[name], 'Lua library function unavailable: '..name)
        local args = {...}
        for i=1,#args do
            local v=args[i]
            if type(v)=='table' and R.numeric(v) then
                args[i]=tonumber(R.numberKey(v))
            end
        end
        local result = fn(unpack(args))
        if result == nil then return R.None end
        return result
    end
end
R.Lua = {__module=true}
R.Lua.string={__module=true}
R.Lua.string.len=wrap(string,"len")
R.Lua.string.lower=wrap(string,"lower")
R.Lua.string.upper=wrap(string,"upper")
R.Lua.string.reverse=wrap(string,"reverse")
R.Lua.string.sub=wrap(string,"sub")
R.Lua.string.rep=wrap(string,"rep")
R.Lua.string.char=wrap(string,"char")
R.Lua.string.format=wrap(string,"format")
R.Lua.string.find=wrap(string,"find")
R.Lua.string.match=wrap(string,"match")
R.Lua.string.gmatch=wrap(string,"gmatch")
R.Lua.string.gsub=wrap(string,"gsub")
R.Lua.string.byte=wrap(string,"byte")
R.Lua.math={__module=true}
R.Lua.math.abs=wrap(math,"abs")
R.Lua.math.ceil=wrap(math,"ceil")
R.Lua.math.floor=wrap(math,"floor")
R.Lua.math.sqrt=wrap(math,"sqrt")
R.Lua.math.exp=wrap(math,"exp")
R.Lua.math.log=wrap(math,"log")
R.Lua.math.sin=wrap(math,"sin")
R.Lua.math.cos=wrap(math,"cos")
R.Lua.math.tan=wrap(math,"tan")
R.Lua.math.rad=wrap(math,"rad")
R.Lua.math.deg=wrap(math,"deg")
R.Lua.math.min=wrap(math,"min")
R.Lua.math.max=wrap(math,"max")
R.Lua.math.fmod=wrap(math,"fmod")
R.Lua.math.modf=function(x) local a,c=math.modf(tonumber(R.numberKey(x)) or x); return R.tuple(a,c) end
R.Lua.math.random=wrap(math,"random")
R.Lua.math.randomseed=wrap(math,"randomseed")
R.Lua.table={__module=true}
R.Lua.table.concat=wrap(table,"concat")
R.Lua.table.insert=wrap(table,"insert")
R.Lua.table.remove=wrap(table,"remove")
R.Lua.table.sort=wrap(table,"sort")
R.Lua.table.pack=wrap(table,"pack")
R.Lua.os={__module=true}
R.Lua.os.clock=wrap(os,"clock")
R.Lua.os.time=wrap(os,"time")
R.Lua.os.date=wrap(os,"date")
end


do
-- R.typed asserts on mismatch and can return false on success.
function R.patternTyped(v,t,G)
    local ok = pcall(R.typed,v,t,G)
    return ok
end
function R.patternShape(v,tag)
    return not v.entries and (v.tag==true)==tag
end
function R.patternMap(v,name)
    return type(v)=='table' and v.entries~=nil and (name=='' or R.is(v,name))
end
function R.patternList(v,n)
    return R.is(v,'List') and R.len(v)>=n
end
function R.patternPrefix(v,p)
    return type(v)=='string' and v:sub(1,#p)==p
end
function R.patternAfter(v,p)
    return v:sub(#p+1)
end
function R.patternArgs(a,k,names,rest,kw)
    if not rest and #a>#names then return false end
    local used={}
    local count=0
    for i,name in ipairs(names) do
        if i<=#a then
            if name and R.get(k,name)~=nil then return false end
        else
            if not name or used[name] or R.get(k,name)==nil then return false end
            used[name]=true
            count=count+1
        end
    end
    return kw or count==R.len(k)
end
function R.patternArg(a,k,i,name)
    if i<#a then return R.get(a,i) end
    return R.get(k,name)
end
function R.patternRest(a,n)
    local t=R.list()
    for i=n+1,#a do t[#t+1]=a[i] end
    return t
end
function R.patternKeys(k,names)
    local used,t={},R.map('',{})
    for _,name in ipairs(names) do if name then used[name]=true end end
    for _,e in ipairs(k.order) do
        if not used[e.key] then R.set(t,e.key,e.value) end
    end
    return t
end
end

local P = {}
P["filter"] = R.fn("filter",assert(R["filter"]),"Keep the elements for which predicate returns true. Returns a new list in encounter order and leaves the input unchanged.\n\nExample: `[1, 2, 3].filter(|n|{n > 1})` returns `[2, 3]`.")
P["map"] = R.fn("map",assert(R["transform"]),"Apply transform to each element and return the results in a new list.\n\nExample: `[1, 2].map(|n|{n * 2})` returns `[2, 4]`.")
P["transform"] = R.fn("transform",assert(R["transform"]),"Apply a function to each element and collect the results in order.")
P["size"] = R.fn("size",assert(R["size"]),"Count the elements in a collection, entries in a map, or bytes in a string.")
P["len"] = R.fn("len",assert(R["len"]),"Return the number of elements, map entries, or string bytes.")
P["empty"] = R.fn("empty",assert(R["empty"]),"Return true if the collection has no elements.")
P["all"] = R.fn("all",assert(R["all"]),"Return true if every element satisfies predicate. An empty input returns true.")
P["any"] = R.fn("any",assert(R["any"]),"Return true as soon as an element satisfies predicate. An empty input returns false.")
P["for_each"] = R.fn("for_each",assert(R["for_each"]),"Call action once for each element in iteration order.")
P["sum"] = R.fn("sum",assert(R["sum"]),"Add all elements, starting from zero.")
P["reduce"] = R.fn("reduce",assert(R["reduce"]),"Combine elements from left to right. Without an initial value the first element becomes the accumulator.")
P["fold"] = R.fn("fold",assert(R["fold"]),"Start with initial and call combine(accumulator, element) for each element.")
P["collect"] = R.fn("collect",assert(R["collect"]),"Copy an iterable into a new list, consuming an iterator if supplied.")
P["enumerate"] = R.fn("enumerate",assert(R["enumerate"]),"Yield (index, element) pairs. The first index defaults to zero.")
P["range"] = R.fn("range",assert(R["range"]),"Yield numbers up to but excluding stop. Start defaults to zero and step to one. The step must be nonzero.")
P["zip"] = R.fn("zip",assert(R["zip"]),"Pair corresponding elements in order, stopping at the shorter input.")
P["keys"] = R.fn("keys",assert(R["keys"]),"Return the keys in insertion order.")
P["values"] = R.fn("values",assert(R["values"]),"Return the values in key insertion order.")
P["at"] = R.fn("at",assert(R["at"]),"Return the element at a zero-based index. An invalid index raises an error.")
P["front"] = R.fn("front",assert(R["front"]),"Return the first element. An empty list raises an error.")
P["back"] = R.fn("back",assert(R["back"]),"Return the last element. An empty list raises an error.")
P["capacity"] = R.fn("capacity",assert(R["capacity"]),"Return the logical capacity, which is at least the current size.")
P["reserve"] = R.fn("reserve",assert(R["reserve"]),"Raise the logical capacity to at least count without changing the size.")
P["shrink_to_fit"] = R.fn("shrink_to_fit",assert(R["shrink_to_fit"]),"Set the logical capacity to the current size and return the same list.")
P["insert"] = R.fn("insert",assert(R["insert"]),"Insert value before the zero-based index and return the modified list.")
P["push_back"] = R.fn("push_back",assert(R["push_back"]),"Append value in place and return the same list.")
P["push_front"] = R.fn("push_front",assert(R["push_front"]),"Insert value at the beginning and return the modified list.")
P["push"] = R.fn("push",assert(R["push_back"]),"Append value in place. Alias for push_back.")
P["append"] = R.fn("append",assert(R["push_back"]),"Append one value and return the modified list.")
P["emplace_back"] = R.fn("emplace_back",assert(R["push_back"]),"Append one value in place. Alias for push_back.")
P["remove"] = R.fn("remove",assert(R["remove"]),"Remove and return the element at a zero-based index.")
P["pop_back"] = R.fn("pop_back",assert(R["pop_back"]),"Remove and return the last element. An empty list raises an error.")
P["pop_front"] = R.fn("pop_front",assert(R["pop_front"]),"Remove and return the first element. An empty list raises an error.")
P["pop"] = R.fn("pop",assert(R["pop_back"]),"Remove and return the last element. Alias for pop_back.")
P["erase"] = R.fn("erase",assert(R["erase"]),"Remove a key or index, or erase the half-open interval [start, stop) in place.")
P["clear"] = R.fn("clear",assert(R["clear"]),"Remove all elements or entries and return the same collection.")
P["resize"] = R.fn("resize",assert(R["resize"]),"Change the list size in place. New positions hold fill, defaulting to None.")
P["extend"] = R.fn("extend",assert(R["extend"]),"Append every element of other and return the modified list.")
P["assign"] = R.fn("assign",assert(R["listAssign"]),"Replace the contents with elements from another iterable or count copies of value.")
P["slice"] = R.fn("slice",assert(R["slice"]),"Copy elements from start inclusive to stop exclusive. Omitted bounds default to zero and the list size.")
P["swap"] = R.fn("swap",assert(R["swap"]),"Exchange the contents of two lists or swap two indexed elements in place.")
P["reverse"] = R.fn("reverse",assert(R["reverse"]),"Reverse the list in place and return it.")
P["sort"] = R.fn("sort",assert(R["sort"]),"Sort the list in place. An optional comparator returns true when its first argument belongs before its second.")
P["sorted"] = R.fn("sorted",assert(R["sorted"]),"Return a sorted copy without changing the input. The optional comparator must not block.")
P["find_if"] = R.fn("find_if",assert(R["find_if"]),"Return the zero-based index of the first matching element, or -1 if none matches.")
P["find"] = R.fn("find",assert(R["find"]),"Return the first zero-based index of value, or -1 if absent.")
P["contains"] = R.fn("contains",assert(R["contains"]),"Test whether the collection contains value. For maps this tests key membership.")
P["count"] = R.fn("count",assert(R["count"]),"Count the elements equal to value.")
P["split"] = R.fn("split",assert(R["split"]),"Split text by a literal separator. An empty separator splits into UTF-8 characters.")
P["join"] = R.fn("join",assert(R["join"]),"Join values with a separator. With one task argument, wait for the spawned task.")
P["lower"] = R.fn("lower",assert(R["lower"]),"Convert ASCII letters to lowercase.")
P["upper"] = R.fn("upper",assert(R["upper"]),"Convert ASCII letters to uppercase.")
P["trim"] = R.fn("trim",assert(R["trim"]),"Remove leading and trailing whitespace.")
P["trim_start"] = R.fn("trim_start",assert(R["trim_start"]),"Remove leading whitespace.")
P["trim_end"] = R.fn("trim_end",assert(R["trim_end"]),"Remove trailing whitespace.")
P["starts_with"] = R.fn("starts_with",assert(R["starts_with"]),"Return true when text starts with prefix.")
P["ends_with"] = R.fn("ends_with",assert(R["ends_with"]),"Return true when text ends with suffix.")
P["replace"] = R.fn("replace",assert(R["replace"]),"Replace every plain occurrence of old with new.")
P["utf8_len"] = R.fn("utf8_len",assert(R["utf8_len"]),"Count Unicode code points in text.")
P["utf8_chars"] = R.fn("utf8_chars",assert(R["utf8_chars"]),"Split text into single UTF-8 characters.")
P["utf8_slice"] = R.fn("utf8_slice",assert(R["utf8_slice"]),"Extract a zero-based half-open slice by Unicode code points.")
P["is_some"] = R.fn("is_some",assert(R["is_some"]),"Return true when value is Some.")
P["is_none"] = R.fn("is_none",assert(R["is_none"]),"Return true when value is None.")
P["is_ok"] = R.fn("is_ok",assert(R["is_ok"]),"Return true when value is Ok.")
P["is_err"] = R.fn("is_err",assert(R["is_err"]),"Return true when value is Err.")
P["ok"] = R.fn("ok",assert(R["ok"]),"Convert a Result to Option: Ok(x) becomes Some(x), Err becomes None.")
P["err"] = R.fn("err",assert(R["err"]),"Convert a Result to Option: Err(e) becomes Some(e), Ok becomes None.")
P["unwrap"] = R.fn("unwrap",assert(R["unwrap"]),"Unwrap Ok or Some, raising an error for Err or None.")
P["unwrap_err"] = R.fn("unwrap_err",assert(R["unwrap_err"]),"Unwrap the error of Err, raising an error for Ok.")
P["expect"] = R.fn("expect",assert(R["expect"]),"Unwrap Ok or Some, raising message with the failing value otherwise.")
P["expect_err"] = R.fn("expect_err",assert(R["expect_err"]),"Unwrap Err, raising message with Ok otherwise.")
P["unwrap_or"] = R.fn("unwrap_or",assert(R["unwrap_or"]),"Return the contained value, or fallback for Err and None.")
P["unwrap_or_else"] = R.fn("unwrap_or_else",assert(R["unwrap_or_else"]),"Return the contained value, or call fallback lazily for Err or None.")
P["map_err"] = R.fn("map_err",assert(R["map_err"]),"Transform an Err value, leaving Ok and Option values unchanged.")
P["and_then"] = R.fn("and_then",assert(R["and_then"]),"Chain Option or Result computations without nested matching.")
P["or_else"] = R.fn("or_else",assert(R["or_else"]),"Return the value when present, otherwise call a fallback producing a value.")
P["or"] = R.fn("or",assert(R["option_or"]),"Return the value when present, otherwise return the fallback value.")
P["ok_or"] = R.fn("ok_or",assert(R["ok_or"]),"Convert None to Err(err) and Some(x) to Ok(x).")
P["ok_or_else"] = R.fn("ok_or_else",assert(R["ok_or_else"]),"Convert None to Err(fallback()) and Some(x) to Ok(x).")
P["is_some_and"] = R.fn("is_some_and",assert(R["is_some_and"]),"Return true when Some exists and satisfies predicate.")
P["is_ok_and"] = R.fn("is_ok_and",assert(R["is_ok_and"]),"Return true when Ok exists and satisfies predicate.")
P["inspect"] = R.fn("inspect",assert(R["inspect"]),"Call action on the contained value when present and return the original value.")
P["map_or"] = R.fn("map_or",assert(R["map_or"]),"Map or return a default value when Err or None.")
P["map_or_else"] = R.fn("map_or_else",assert(R["map_or_else"]),"Map or call a lazy default function when Err or None.")
P["flatten"] = R.fn("flatten",assert(R["flatten"]),"Flatten a nested Option or Result by one level.")
P["flat_map"] = R.fn("flat_map",assert(R["flat_map"]),"Map each element to an iterable and concatenate the results.")
P["filter_map"] = R.fn("filter_map",assert(R["filter_map"]),"Map elements and keep only Some results.")
P["partition"] = R.fn("partition",assert(R["partition"]),"Split elements into a tuple of passing and failing lists.")
P["group_by"] = R.fn("group_by",assert(R["group_by"]),"Group elements into a Map keyed by the result of key.")
P["unique"] = R.fn("unique",assert(R["unique"]),"Remove duplicate elements while preserving first occurrence order.")
P["take"] = R.fn("take",assert(R["take"]),"Return at most count elements from the front.")
P["skip"] = R.fn("skip",assert(R["skip"]),"Return elements after skipping the first count.")
P["take_while"] = R.fn("take_while",assert(R["take_while"]),"Take elements while predicate is true.")
P["skip_while"] = R.fn("skip_while",assert(R["skip_while"]),"Skip elements while predicate is true, then keep the rest.")
P["min_by"] = R.fn("min_by",assert(R["min_by"]),"Return Some(element) with the smallest key, or None when empty.")
P["max_by"] = R.fn("max_by",assert(R["max_by"]),"Return Some(element) with the largest key, or None when empty.")
P["sort_by"] = R.fn("sort_by",assert(R["sort_by"]),"Return a copy sorted by the key returned from keyfn.")
P["index_of"] = R.fn("index_of",assert(R["index_of"]),"Return the zero-based index of value, or -1 when absent.")
P["sum_by"] = R.fn("sum_by",assert(R["sum_by"]),"Sum values produced by fn for every element.")
P["entries"] = R.fn("entries",assert(R["entries"]),"Return key-value pairs in insertion order.")
P["has_key"] = R.fn("has_key",assert(R["has_key"]),"Return true when key exists in the map.")
P["get_or"] = R.fn("get_or",assert(R["get_or"]),"Return the value for key, or fallback when the key is absent.")
P["merge"] = R.fn("merge",assert(R["merge"]),"Return a new map containing entries of left and right; right wins on duplicates.")
P["map_values"] = R.fn("map_values",assert(R["map_values"]),"Return a new map with transform applied to each entry value.")
P["put"] = R.fn("put",assert(R["put"]),"Set a key in place and return the map.")
P["update"] = R.fn("update",assert(R["update"]),"Replace an existing value with transform(value) and return the map.")
P["abs"] = R.fn("abs",assert(R["abs"]),"Return the absolute value.")
P["min"] = R.fn("min",assert(R["min"]),"Return the smaller of two numbers.")
P["max"] = R.fn("max",assert(R["max"]),"Return the larger of two numbers.")
P["clamp"] = R.fn("clamp",assert(R["clamp"]),"Clamp x into the inclusive range [low, high].")
P["floor"] = R.fn("floor",assert(R["floor"]),"Round down to an integer.")
P["ceil"] = R.fn("ceil",assert(R["ceil"]),"Round up to an integer.")
P["round"] = R.fn("round",assert(R["round"]),"Round to the nearest integer, halves away from zero.")
P["gcd"] = R.fn("gcd",assert(R["gcd"]),"Return the greatest common divisor of two integers.")
P["divmod"] = R.fn("divmod",assert(R["divmod"]),"Return the integer quotient and remainder as a tuple.")
P["parse_int"] = R.fn("parse_int",assert(R["parse_int"]),"Parse a decimal integer, returning None when invalid.")
P["parse_decimal"] = R.fn("parse_decimal",assert(R["parse_decimal"]),"Parse a decimal number, returning None when invalid.")
P["sqrt"] = R.fn("sqrt",assert(R["sqrt"]),"Return the square root with high-precision decimal iteration.")
P["pow"] = R.fn("pow",assert(R["pow"]),"Raise x to an integer power.")
P["random"] = R.fn("random",assert(R["random"]),"Return a random decimal in [0, 1).")
P["random_int"] = R.fn("random_int",assert(R["random_int"]),"Return a random integer in [low, high].")
P["random_seed"] = R.fn("random_seed",assert(R["random_seed"]),"Seed the pseudo-random generator.")
P["cli_args"] = R.fn("cli_args",assert(R["cli_args"]),"Return command line arguments as a list of strings.")
P["env"] = R.fn("env",assert(R["env"]),"Read an environment variable as Option'Str.")
P["read_file"] = R.fn("read_file",assert(R["read_file"]),"Read a whole file as Result'Str'Str.")
P["write_file"] = R.fn("write_file",assert(R["write_file"]),"Write text to a file, returning Ok(true) or Err(message).")
P["read_stdin"] = R.fn("read_stdin",assert(R["read_stdin"]),"Read all of standard input as Result'Str'Str.")
P["exit"] = R.fn("exit",assert(R["exit"]),"Exit the process with an integer status code.")
P["path_join"] = R.fn("path_join",assert(R["path_join"]),"Join two path segments.")
P["path_dirname"] = R.fn("path_dirname",assert(R["path_dirname"]),"Return the directory portion of a path.")
P["path_basename"] = R.fn("path_basename",assert(R["path_basename"]),"Return the final component of a path.")
P["path_ext"] = R.fn("path_ext",assert(R["path_ext"]),"Return the final extension including the dot, or an empty string.")


local D={}
local function foreign(t)
    assert(type(t)=='table','module must export a table')
    return setmetatable({__module=true},{__index=t})
end
do
local v1
local v2
local v3
local v4
local v5
local v6
local v7
local v8
local v9
local v10
local v11
local v12
local v13
local v14
local v15
local v16
local v17
local v18
local v19
local v20
local v21
local v22
local v23
local v24
local v25 = {__module=true}
do
local v26
local v27
local v28
local v29
local v30
local v31
local v32
local v33
local v34
local v35
local v36
local v37
local v38
local v39
local v40
local v41
local v42
local v43
local v44
local v45
local v46
local v47
local v48
local v49
local v50
local v51
local v52
local v53
local v54
local v55
local v56
local v57
local v58
local v59
local v60
v26 = R.fn("macro_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v61 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v61))
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for macro_fail") end)
v25["macro_fail"] = v26
v27 = R.fn("m_startswith",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v62 = R.patternArg(A,K,0,"s")
local v63 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v62),R.call(P["len"],v63)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v62,R.num("1"),R.call(P["len"],v63)),v63)) end

end
return R.None
end end
error("no matching clause for m_startswith") end)
v25["m_startswith"] = v27
v28 = R.fn("m_endswith",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","suffix"},false,false) then
local v64 = R.patternArg(A,K,0,"s")
local v65 = R.patternArg(A,K,1,"suffix")

do
do return (R.bin(">=",R.call(P["len"],v64),R.call(P["len"],v65)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v64,R.bin("+",R.bin("-",R.call(P["len"],v64),R.call(P["len"],v65)),R.num("1")),R.call(P["len"],v64)),v65)) end

end
return R.None
end end
error("no matching clause for m_endswith") end)
v25["m_endswith"] = v28
v29 = R.fn("m_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v66 = R.patternArg(A,K,0,"s")

do
local v67 = R.num("1")
local v68 = R.call(P["len"],v66)
while (R.bin("<=",v67,v68) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v66,v67),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v66,v67),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v66,v67),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v66,v67),R.num("10")))) do
v67 = R.assign(v67,R.bin("+",v67,R.num("1")))
end
while (R.bin(">=",v68,v67) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v66,v68),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v66,v68),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v66,v68),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v66,v68),R.num("10")))) do
v68 = R.assign(v68,R.bin("-",v68,R.num("1")))
end
if R.bin("<",v68,v67) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v66,v67,v68) end

end
return R.None
end end
error("no matching clause for m_trim") end)
v25["m_trim"] = v29
v30 = R.fn("m_indent",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v69 = R.patternArg(A,K,0,"s")

do
local v70 = R.num("1")
local v71 = R.call(P["len"],v69)
while (R.bin("<=",v70,v71) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v69,v70),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v69,v70),R.num("9")))) do
v70 = R.assign(v70,R.bin("+",v70,R.num("1")))
end
if R.bin("==",v70,R.num("1")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v69,R.num("1"),R.bin("-",v70,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_indent") end)
v25["m_indent"] = v30
v31 = R.fn("m_find_char",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v72 = R.patternArg(A,K,0,"s")
local v73 = R.patternArg(A,K,1,"target")
local v74 = R.patternArg(A,K,2,"from")

do
local v75 = v74
local v76 = R.call(P["len"],v72)
while R.bin("<=",v75,v76) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v72,v75),v73) then
do return v75 end
end
v75 = R.assign(v75,R.bin("+",v75,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_char") end)
v25["m_find_char"] = v31
v32 = R.fn("m_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle","from"},false,false) then
local v77 = R.patternArg(A,K,0,"s")
local v78 = R.patternArg(A,K,1,"needle")
local v79 = R.patternArg(A,K,2,"from")

do
local v80 = R.call(P["len"],v77)
local v81 = R.call(P["len"],v78)
if R.bin("==",v81,R.num("0")) then
do return v79 end
end
local v82 = v79
while R.bin("<=",R.bin("-",R.bin("+",v82,v81),R.num("1")),v80) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v77,v82,R.bin("-",R.bin("+",v82,v81),R.num("1"))),v78) then
do return v82 end
end
v82 = R.assign(v82,R.bin("+",v82,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_sub") end)
v25["m_find_sub"] = v32
v33 = R.fn("m_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v83 = R.patternArg(A,K,0,"src")

do
local v84 = R.list()
local v85 = R.num("1")
local v86 = R.num("1")
local v87 = R.call(P["len"],v83)
while R.bin("<=",v86,v87) do
local v88 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v83,v86)
if (R.bin("==",v88,R.num("10")) or R.bin("==",v88,R.num("13"))) then
R.call(P["push_back"],v84,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v83,v85,R.bin("-",v86,R.num("1"))))
if ((R.bin("==",v88,R.num("13")) and R.bin("<=",R.bin("+",v86,R.num("1")),v87)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v83,R.bin("+",v86,R.num("1"))),R.num("10"))) then
v86 = R.assign(v86,R.bin("+",v86,R.num("1")))
end
v85 = R.assign(v85,R.bin("+",v86,R.num("1")))
end
v86 = R.assign(v86,R.bin("+",v86,R.num("1")))
end
if (R.bin("<=",v85,v87) or R.bin("==",v87,R.num("0"))) then
R.call(P["push_back"],v84,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v83,v85,v87))
end
do return v84 end

end
return R.None
end end
error("no matching clause for m_split_lines") end)
v25["m_split_lines"] = v33
v34 = R.fn("m_is_word_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v89 = R.patternArg(A,K,0,"c")

do
do return ((((R.bin(">=",v89,R.num("65")) and R.bin("<=",v89,R.num("90"))) or (R.bin(">=",v89,R.num("97")) and R.bin("<=",v89,R.num("122")))) or R.bin("==",v89,R.num("95"))) or R.bin(">=",v89,R.num("128"))) end

end
return R.None
end end
error("no matching clause for m_is_word_start") end)
v25["m_is_word_start"] = v34
v35 = R.fn("m_is_word_char",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v90 = R.patternArg(A,K,0,"c")

do
do return (R.call(v34,v90) or (R.bin(">=",v90,R.num("48")) and R.bin("<=",v90,R.num("57")))) end

end
return R.None
end end
error("no matching clause for m_is_word_char") end)
v25["m_is_word_char"] = v35
v36 = R.fn("m_word_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","i"},false,false) then
local v91 = R.patternArg(A,K,0,"s")
local v92 = R.patternArg(A,K,1,"i")

do
local v93 = R.list()
while (R.bin("<=",v92,R.call(P["len"],v91)) and R.call(v35,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v91,v92))) do
R.call(P["push_back"],v93,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v91,v92,v92))
v92 = R.assign(v92,R.bin("+",v92,R.num("1")))
end
do return R.call(P["join"],v93,"") end

end
return R.None
end end
error("no matching clause for m_word_at") end)
v25["m_word_at"] = v36
v37 = R.fn("m_parse_header",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v94 = R.patternArg(A,K,0,"line")

do
local v95 = R.call(v29,v94)
if ((not R.call(v27,v95,"macro ")) and (not R.call(v27,v95,"macro\\t"))) then
do return R.list() end
end
local v96 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v95,R.num("6"),R.call(P["len"],v95)))
if R.bin("==",R.call(P["len"],v96),R.num("0")) then
do return R.list() end
end
local v97 = R.num("1")
while (R.bin("<=",v97,R.call(P["len"],v96)) and R.call(v35,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v96,v97))) do
v97 = R.assign(v97,R.bin("+",v97,R.num("1")))
end
local v98 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v96,R.num("1"),R.bin("-",v97,R.num("1")))
if R.bin("==",R.call(P["len"],v98),R.num("0")) then
do return R.list() end
end
while (R.bin("<=",v97,R.call(P["len"],v96)) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v96,v97),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v96,v97),R.num("9")))) do
v97 = R.assign(v97,R.bin("+",v97,R.num("1")))
end
if (R.bin(">",v97,R.call(P["len"],v96)) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v96,v97),R.num("40"))) then
do return R.list() end
end
local v99 = R.call(v31,v96,R.num("41"),R.bin("+",v97,R.num("1")))
if R.bin("<",v99,R.num("0")) then
do return R.list() end
end
local v100 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v96,R.bin("+",v99,R.num("1")),R.call(P["len"],v96)))
if R.bin("!=",v100,"=") then
do return R.list() end
end
local v101 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v96,R.bin("+",v97,R.num("1")),R.bin("-",v99,R.num("1")))
local v102 = R.list()
local v103 = ""
if R.bin("!=",R.call(v29,v101),"") then
local v104 = R.num("1")
local v105 = R.call(P["len"],v101)
local v106 = R.num("1")
while R.bin("<=",v106,v105) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v101,v106),R.num("44")) then
local v107 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v101,v104,R.bin("-",v106,R.num("1"))))
if R.call(v27,v107,"*") then
v103 = R.assign(v103,R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v107,R.num("2"),R.call(P["len"],v107))))
else
R.call(P["push_back"],v102,v107)
end
v104 = R.assign(v104,R.bin("+",v106,R.num("1")))
end
v106 = R.assign(v106,R.bin("+",v106,R.num("1")))
end
local v108 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v101,v104,v105))
if R.bin("!=",v108,"") then
if R.call(v27,v108,"*") then
v103 = R.assign(v103,R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v108,R.num("2"),R.call(P["len"],v108))))
else
R.call(P["push_back"],v102,v108)
end
end
end
do return R.list(v98,v102,v103) end

end
return R.None
end end
error("no matching clause for m_parse_header") end)
v25["m_parse_header"] = v37
v38 = R.fn("m_find_macro",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"defs","name"},false,false) then
local v109 = R.patternArg(A,K,0,"defs")
local v110 = R.patternArg(A,K,1,"name")

do
for v111 in R.iter(v109) do
if true then
local v112 = v111

if R.bin("==",R.get(v112,R.num("0")),v110) then
do return v112 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for m_find_macro") end)
v25["m_find_macro"] = v38
v39 = R.fn("m_collect",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v113 = R.patternArg(A,K,0,"src")

do
local v114 = R.call(v33,v113)
local v115 = R.list()
local v116 = R.list()
local v117 = R.num("0")
while R.bin("<",v117,R.call(P["len"],v114)) do
local v118 = R.list()
if (R.call(v27,R.call(v29,R.get(v114,v117)),"macro ") or R.call(v27,R.call(v29,R.get(v114,v117)),"macro\\t")) then
v118 = R.assign(v118,R.call(v37,R.get(v114,v117)))
if R.bin("==",R.call(P["len"],v118),R.num("0")) then
R.call(v26,"invalid mac definition")
end
end
if R.bin("==",R.call(P["len"],v118),R.num("0")) then
R.call(P["push_back"],v116,R.get(v114,v117))
v117 = R.assign(v117,R.bin("+",v117,R.num("1")))
else
local v119 = R.call(v30,R.get(v114,v117))
local v120 = ""
local v121 = R.list()
v117 = R.assign(v117,R.bin("+",v117,R.num("1")))
while R.bin("<",v117,R.call(P["len"],v114)) do
local v122 = R.get(v114,v117)
local v123 = R.call(v29,v122)
if R.bin("==",v123,"") then
R.call(P["push_back"],v121,"")
v117 = R.assign(v117,R.bin("+",v117,R.num("1")))
else
local v124 = R.call(v30,v122)
if R.bin("<=",R.call(P["len"],v124),R.call(P["len"],v119)) then
break
end
if R.bin("==",v120,"") then
v120 = R.assign(v120,v124)
end
if (not R.call(v27,v124,v120)) then
R.call(v26,"inconsistent mac indentation")
end
R.call(P["push_back"],v121,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v122,R.bin("+",R.call(P["len"],v120),R.num("1")),R.call(P["len"],v122)))
v117 = R.assign(v117,R.bin("+",v117,R.num("1")))
end
end
R.call(v40,v121)
if R.bin("==",R.call(P["len"],v121),R.num("0")) then
R.call(v26,"expected indented mac body")
end
R.call(P["push_back"],v115,R.list(R.get(v118,R.num("0")),R.get(v118,R.num("1")),R.get(v118,R.num("2")),v121))
R.call(P["push_back"],v116,"")
end
end
do return R.list(v115,R.call(P["join"],v116,"\n")) end

end
return R.None
end end
error("no matching clause for m_collect") end)
v25["m_collect"] = v39
v40 = R.fn("remove_trailing_empty",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v125 = R.patternArg(A,K,0,"items")

do
while (R.bin(">",R.call(P["len"],v125),R.num("0")) and R.bin("==",R.call(v29,R.get(v125,R.bin("-",R.call(P["len"],v125),R.num("1")))),"")) do
R.call(P["remove"],v125,R.bin("-",R.call(P["len"],v125),R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for remove_trailing_empty") end)
v25["remove_trailing_empty"] = v40
v41 = R.fn("m_env_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"env","name"},false,false) then
local v126 = R.patternArg(A,K,0,"env")
local v127 = R.patternArg(A,K,1,"name")

do
local v128 = R.bin("-",R.call(P["len"],v126),R.num("1"))
while R.bin(">=",v128,R.num("0")) do
if R.bin("==",R.get(R.get(v126,v128),R.num("0")),v127) then
do return R.get(R.get(v126,v128),R.num("1")) end
end
v128 = R.assign(v128,R.bin("-",v128,R.num("1")))
end
do return R.list() end

end
return R.None
end end
error("no matching clause for m_env_get") end)
v25["m_env_get"] = v41
v42 = R.fn("m_env_set",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"env","name","value"},false,false) then
local v129 = R.patternArg(A,K,0,"env")
local v130 = R.patternArg(A,K,1,"name")
local v131 = R.patternArg(A,K,2,"value")

do
local v132 = R.list()
for v133 in R.iter(v129) do
if true then
local v134 = v133

R.call(P["push_back"],v132,v134)
end end
R.call(P["push_back"],v132,R.list(v130,v131))
do return v132 end

end
return R.None
end end
error("no matching clause for m_env_set") end)
v25["m_env_set"] = v42
v43 = R.fn("m_bool",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"b"},false,false) then
local v135 = R.patternArg(A,K,0,"b")

do
if v135 then
do return R.list("str","true") end
end
do return R.list("str","false") end

end
return R.None
end end
error("no matching clause for m_bool") end)
v25["m_bool"] = v43
v44 = R.fn("m_truth",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"v"},false,false) then
local v136 = R.patternArg(A,K,0,"v")

do
if R.bin("==",R.call(P["len"],v136),R.num("0")) then
do return false end
end
if R.bin("==",R.get(v136,R.num("0")),"list") then
do return R.bin(">",R.call(P["len"],R.get(v136,R.num("1"))),R.num("0")) end
end
local v137 = R.get(v136,R.num("1"))
do return (((R.bin("!=",v137,"") and R.bin("!=",v137,"false")) and R.bin("!=",v137,"nil")) and R.bin("!=",v137,"0")) end

end
return R.None
end end
error("no matching clause for m_truth") end)
v25["m_truth"] = v44
v45 = R.fn("m_repr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"v"},false,false) then
local v138 = R.patternArg(A,K,0,"v")

do
if R.bin("==",R.call(P["len"],v138),R.num("0")) then
do return "" end
end
if R.bin("==",R.get(v138,R.num("0")),"list") then
do return R.call(P["join"],R.get(v138,R.num("1")),",") end
end
do return R.get(v138,R.num("1")) end

end
return R.None
end end
error("no matching clause for m_repr") end)
v25["m_repr"] = v45
v46 = R.fn("m_skip_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","i","quote"},false,false) then
local v139 = R.patternArg(A,K,0,"s")
local v140 = R.patternArg(A,K,1,"i")
local v141 = R.patternArg(A,K,2,"quote")

do
local v142 = R.call(P["len"],v139)
local v143 = R.bin("+",v140,R.num("1"))
while R.bin("<=",v143,v142) do
local v144 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v139,v143)
if (R.bin("==",v144,R.num("92")) and R.bin("!=",v141,R.num("96"))) then
v143 = R.assign(v143,R.bin("+",v143,R.num("2")))
elseif R.bin("==",v144,v141) then
do return R.bin("+",v143,R.num("1")) end
else
v143 = R.assign(v143,R.bin("+",v143,R.num("1")))
end
end
do return R.bin("+",v142,R.num("1")) end

end
return R.None
end end
error("no matching clause for m_skip_string") end)
v25["m_skip_string"] = v46
v47 = R.fn("m_find_op",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","op","word"},false,false) then
local v145 = R.patternArg(A,K,0,"s")
local v146 = R.patternArg(A,K,1,"op")
local v147 = R.patternArg(A,K,2,"word")

do
local v148 = R.num("1")
local v149 = R.call(P["len"],v145)
local v150 = R.num("0")
while R.bin("<=",v148,v149) do
local v151 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v145,v148)
if ((R.bin("==",v151,R.num("34")) or R.bin("==",v151,R.num("39"))) or R.bin("==",v151,R.num("96"))) then
v148 = R.assign(v148,R.call(v46,v145,v148,v151))
elseif ((R.bin("==",v151,R.num("40")) or R.bin("==",v151,R.num("91"))) or R.bin("==",v151,R.num("123"))) then
v150 = R.assign(v150,R.bin("+",v150,R.num("1")))
v148 = R.assign(v148,R.bin("+",v148,R.num("1")))
elseif ((R.bin("==",v151,R.num("41")) or R.bin("==",v151,R.num("93"))) or R.bin("==",v151,R.num("125"))) then
v150 = R.assign(v150,R.bin("-",v150,R.num("1")))
v148 = R.assign(v148,R.bin("+",v148,R.num("1")))
elseif (R.bin("==",v150,R.num("0")) and R.call(v27,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v145,v148,v149),v146)) then
local v152 = true
if v147 then
local v153 = (R.bin("==",v148,R.num("1")) or (not R.call(v35,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v145,R.bin("-",v148,R.num("1"))))))
local v154 = R.bin("+",v148,R.call(P["len"],v146))
local v155 = (R.bin(">",v154,v149) or (not R.call(v35,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v145,v154))))
v152 = R.assign(v152,(v153 and v155))
end
if v152 then
do return v148 end
end
v148 = R.assign(v148,R.bin("+",v148,R.num("1")))
else
v148 = R.assign(v148,R.bin("+",v148,R.num("1")))
end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_op") end)
v25["m_find_op"] = v47
v48 = R.fn("m_split_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v156 = R.patternArg(A,K,0,"s")

do
local v157 = R.list()
local v158 = R.num("1")
local v159 = R.num("0")
local v160 = R.num("1")
local v161 = R.call(P["len"],v156)
while R.bin("<=",v160,v161) do
local v162 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v156,v160)
if ((R.bin("==",v162,R.num("34")) or R.bin("==",v162,R.num("39"))) or R.bin("==",v162,R.num("96"))) then
v160 = R.assign(v160,R.call(v46,v156,v160,v162))
elseif ((R.bin("==",v162,R.num("40")) or R.bin("==",v162,R.num("91"))) or R.bin("==",v162,R.num("123"))) then
v159 = R.assign(v159,R.bin("+",v159,R.num("1")))
v160 = R.assign(v160,R.bin("+",v160,R.num("1")))
elseif ((R.bin("==",v162,R.num("41")) or R.bin("==",v162,R.num("93"))) or R.bin("==",v162,R.num("125"))) then
v159 = R.assign(v159,R.bin("-",v159,R.num("1")))
v160 = R.assign(v160,R.bin("+",v160,R.num("1")))
elseif (R.bin("==",v162,R.num("44")) and R.bin("==",v159,R.num("0"))) then
R.call(P["push_back"],v157,R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v156,v158,R.bin("-",v160,R.num("1")))))
v158 = R.assign(v158,R.bin("+",v160,R.num("1")))
v160 = R.assign(v160,R.bin("+",v160,R.num("1")))
else
v160 = R.assign(v160,R.bin("+",v160,R.num("1")))
end
end
local v163 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v156,v158,v161))
if R.bin("!=",v163,"") then
R.call(P["push_back"],v157,v163)
end
do return v157 end

end
return R.None
end end
error("no matching clause for m_split_list") end)
v25["m_split_list"] = v48
v49 = R.fn("m_unquote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v164 = R.patternArg(A,K,0,"s")

do
if R.bin(">=",R.call(P["len"],v164),R.num("2")) then
local v165 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v164,R.num("1"))
if ((R.bin("==",v165,R.num("34")) or R.bin("==",v165,R.num("39"))) or R.bin("==",v165,R.num("96"))) then
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v164,R.num("2"),R.bin("-",R.call(P["len"],v164),R.num("1"))) end
end
end
do return v164 end

end
return R.None
end end
error("no matching clause for m_unquote") end)
v25["m_unquote"] = v49
v50 = R.fn("m_eval",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"expr","env"},false,false) then
local v166 = R.patternArg(A,K,0,"expr")
local v167 = R.patternArg(A,K,1,"env")

do
local v168 = R.call(v29,v166)
local v169 = R.call(v47,v168,"||",false)
if R.bin("<",v169,R.num("0")) then
v169 = R.assign(v169,R.call(v47,v168," or ",true))
end
if R.bin(">",v169,R.num("0")) then
local v170 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.num("1"),R.bin("-",v169,R.num("1"))),v167)
if R.call(v44,v170) then
do return R.call(v43,true) end
end
local v171 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.bin("+",v169,R.num("2")),R.call(P["len"],v168)),v167)
do return R.call(v43,R.call(v44,v171)) end
end
v169 = R.assign(v169,R.call(v47,v168,"&&",false))
if R.bin("<",v169,R.num("0")) then
v169 = R.assign(v169,R.call(v47,v168," and ",true))
end
if R.bin(">",v169,R.num("0")) then
local v172 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.num("1"),R.bin("-",v169,R.num("1"))),v167)
if (not R.call(v44,v172)) then
do return R.call(v43,false) end
end
local v173 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.bin("+",v169,R.num("2")),R.call(P["len"],v168)),v167)
do return R.call(v43,R.call(v44,v173)) end
end
v169 = R.assign(v169,R.call(v47,v168,"==",false))
if R.bin(">",v169,R.num("0")) then
local v174 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.num("1"),R.bin("-",v169,R.num("1"))),v167)
local v175 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.bin("+",v169,R.num("2")),R.call(P["len"],v168)),v167)
do return R.call(v43,R.bin("==",R.call(v45,v174),R.call(v45,v175))) end
end
v169 = R.assign(v169,R.call(v47,v168,"!=",false))
if R.bin(">",v169,R.num("0")) then
local v176 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.num("1"),R.bin("-",v169,R.num("1"))),v167)
local v177 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.bin("+",v169,R.num("2")),R.call(P["len"],v168)),v167)
do return R.call(v43,R.bin("!=",R.call(v45,v176),R.call(v45,v177))) end
end
if R.call(v27,v168,"not ") then
do return R.call(v43,(not R.call(v44,R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.num("5"),R.call(P["len"],v168)),v167)))) end
end
if R.call(v27,v168,"!") then
do return R.call(v43,(not R.call(v44,R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.num("2"),R.call(P["len"],v168)),v167)))) end
end
if (R.bin(">=",R.call(P["len"],v168),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v168,R.num("1")),R.num("34"))) then
do return R.list("str",R.call(v49,v168)) end
end
if (R.bin(">=",R.call(P["len"],v168),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v168,R.num("1")),R.num("39"))) then
do return R.list("str",R.call(v49,v168)) end
end
if (R.bin(">=",R.call(P["len"],v168),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v168,R.num("1")),R.num("96"))) then
do return R.list("str",R.call(v49,v168)) end
end
if (R.call(v27,v168,"[") and R.call(v28,v168,"]")) then
local v178 = R.call(v48,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v168,R.num("2"),R.bin("-",R.call(P["len"],v168),R.num("1"))))
local v179 = R.list()
for v180 in R.iter(v178) do
if true then
local v181 = v180

R.call(P["push_back"],v179,R.call(v45,R.call(v50,v181,v167)))
end end
do return R.list("list",v179) end
end
if R.bin("==",v168,"true") then
do return R.call(v43,true) end
end
if ((R.bin("==",v168,"false") or R.bin("==",v168,"nil")) or R.bin("==",v168,"None")) then
do return R.call(v43,false) end
end
local v182 = R.call(v41,v167,v168)
if R.bin("==",R.call(P["len"],v182),R.num("0")) then
R.call(v26,R.bin("+","unknown template name ",v168))
end
do return v182 end

end
return R.None
end end
error("no matching clause for m_eval") end)
v25["m_eval"] = v50
v51 = R.fn("m_strip_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","start","stop","base"},false,false) then
local v183 = R.patternArg(A,K,0,"lines")
local v184 = R.patternArg(A,K,1,"start")
local v185 = R.patternArg(A,K,2,"stop")
local v186 = R.patternArg(A,K,3,"base")

do
local v187 = R.list()
local v188 = ""
for v189 in R.iter(R.call(P["range"],v184,v185)) do
if true then
local v190 = v189

local v191 = R.get(v183,v190)
if (R.bin("!=",R.call(v29,v191),"") and R.bin("==",v188,"")) then
v188 = R.assign(v188,R.call(v30,v191))
end
end end
local v192 = v184
while R.bin("<",v192,v185) do
local v193 = R.get(v183,v192)
if R.bin("==",R.call(v29,v193),"") then
R.call(P["push_back"],v187,"")
else
R.call(P["push_back"],v187,R.bin("+",v186,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v193,R.bin("+",R.call(P["len"],v188),R.num("1")),R.call(P["len"],v193))))
end
v192 = R.assign(v192,R.bin("+",v192,R.num("1")))
end
do return v187 end

end
return R.None
end end
error("no matching clause for m_strip_block") end)
v25["m_strip_block"] = v51
v52 = R.fn("m_subst_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line","env"},false,false) then
local v194 = R.patternArg(A,K,0,"line")
local v195 = R.patternArg(A,K,1,"env")

do
local v196 = R.list()
local v197 = R.num("1")
local v198 = R.call(P["len"],v194)
while R.bin("<=",v197,v198) do
local v199 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v194,v197)
if ((R.bin("==",v199,R.num("34")) or R.bin("==",v199,R.num("39"))) or R.bin("==",v199,R.num("96"))) then
local v200 = R.call(v46,v194,v197,v199)
R.call(P["push_back"],v196,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v194,v197,R.bin("-",v200,R.num("1"))))
v197 = R.assign(v197,v200)
elseif (R.bin("==",v199,R.num("35")) or ((R.bin("==",v199,R.num("47")) and R.bin("<",v197,v198)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v194,R.bin("+",v197,R.num("1"))),R.num("47")))) then
R.call(P["push_back"],v196,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v194,v197,v198))
v197 = R.assign(v197,R.bin("+",v198,R.num("1")))
elseif ((R.bin("==",v199,R.num("123")) and R.bin("<",v197,v198)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v194,R.bin("+",v197,R.num("1"))),R.num("123"))) then
local v201 = R.call(v32,v194,"}}",R.bin("+",v197,R.num("2")))
if R.bin("<",v201,R.num("0")) then
R.call(v26,"unterminated template placeholder")
end
local v202 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v194,R.bin("+",v197,R.num("2")),R.bin("-",v201,R.num("1"))))
local v203 = R.call(v50,v202,v195)
R.call(P["push_back"],v196,R.call(v45,v203))
v197 = R.assign(v197,R.bin("+",v201,R.num("2")))
else
R.call(P["push_back"],v196,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v194,v197,v197))
v197 = R.assign(v197,R.bin("+",v197,R.num("1")))
end
end
do return R.call(P["join"],v196,"") end

end
return R.None
end end
error("no matching clause for m_subst_line") end)
v25["m_subst_line"] = v52
v53 = R.fn("m_block_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","start","base"},false,false) then
local v204 = R.patternArg(A,K,0,"lines")
local v205 = R.patternArg(A,K,1,"start")
local v206 = R.patternArg(A,K,2,"base")

do
local v207 = v205
while R.bin("<",v207,R.call(P["len"],v204)) do
local v208 = R.get(v204,v207)
if R.bin("==",R.call(v29,v208),"") then
v207 = R.assign(v207,R.bin("+",v207,R.num("1")))
elseif R.bin(">",R.call(P["len"],R.call(v30,v208)),R.call(P["len"],v206)) then
v207 = R.assign(v207,R.bin("+",v207,R.num("1")))
else
break
end
end
do return v207 end

end
return R.None
end end
error("no matching clause for m_block_end") end)
v25["m_block_end"] = v53
v54 = R.fn("m_render",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","env","depth"},false,false) then
local v209 = R.patternArg(A,K,0,"lines")
local v210 = R.patternArg(A,K,1,"env")
local v211 = R.patternArg(A,K,2,"depth")

do
if R.bin(">",v211,R.num("64")) then
R.call(v26,"template nesting limit exceeded")
end
local v212 = R.list()
local v213 = R.num("0")
while R.bin("<",v213,R.call(P["len"],v209)) do
local v214 = R.get(v209,v213)
local v215 = R.call(v29,v214)
local v216 = R.call(v30,v214)
if (R.call(v27,v215,"{%") and R.call(v28,v215,"%}")) then
local v217 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v215,R.num("3"),R.bin("-",R.call(P["len"],v215),R.num("2"))))
if R.call(v27,v217,"if ") then
local v218 = R.call(v53,v209,R.bin("+",v213,R.num("1")),v216)
local v219 = R.call(v51,v209,R.bin("+",v213,R.num("1")),v218,v216)
local v220 = R.list()
if (R.bin("<",v218,R.call(P["len"],v209)) and R.call(v27,R.call(v29,R.get(v209,v218)),"{% else")) then
local v221 = R.call(v53,v209,R.bin("+",v218,R.num("1")),v216)
v220 = R.assign(v220,R.call(v51,v209,R.bin("+",v218,R.num("1")),v221,v216))
v218 = R.assign(v218,v221)
end
local v222 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v217,R.num("4"),R.call(P["len"],v217)),v210)
local v223 = R.list()
if R.call(v44,v222) then
v223 = R.assign(v223,v219)
else
v223 = R.assign(v223,v220)
end
for v224 in R.iter(R.call(v54,v223,v210,R.bin("+",v211,R.num("1")))) do
if true then
local v225 = v224

R.call(P["push_back"],v212,v225)
end end
v213 = R.assign(v213,v218)
elseif R.call(v27,v217,"for ") then
local v226 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v217,R.num("5"),R.call(P["len"],v217))
local v227 = R.call(v32,v226," in ",R.num("1"))
if R.bin("<",v227,R.num("1")) then
R.call(v26,"invalid for directive")
end
local v228 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v226,R.num("1"),R.bin("-",v227,R.num("1"))))
local v229 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v226,R.bin("+",v227,R.num("4")),R.call(P["len"],v226)))
local v230 = R.call(v53,v209,R.bin("+",v213,R.num("1")),v216)
local v231 = R.call(v51,v209,R.bin("+",v213,R.num("1")),v230,v216)
local v232 = R.call(v50,v229,v210)
if R.bin("!=",R.get(v232,R.num("0")),"list") then
R.call(v26,"for directive expects a list")
end
for v233 in R.iter(R.get(v232,R.num("1"))) do
if true then
local v234 = v233

local v235 = R.call(v42,v210,v228,R.list("str",v234))
for v236 in R.iter(R.call(v54,v231,v235,R.bin("+",v211,R.num("1")))) do
if true then
local v237 = v236

R.call(P["push_back"],v212,v237)
end end
end end
v213 = R.assign(v213,v230)
elseif R.call(v27,v217,"else") then
R.call(v26,"unexpected else directive")
else
R.call(v26,"invalid template directive")
end
else
R.call(P["push_back"],v212,R.call(v52,v214,v210))
v213 = R.assign(v213,R.bin("+",v213,R.num("1")))
end
end
do return v212 end

end
return R.None
end end
error("no matching clause for m_render") end)
v25["m_render"] = v54
v55 = R.fn("m_parse_call_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","open_at"},false,false) then
local v238 = R.patternArg(A,K,0,"src")
local v239 = R.patternArg(A,K,1,"open_at")

do
local v240 = R.call(P["len"],v238)
local v241 = R.list()
local v242 = R.bin("+",v239,R.num("1"))
local v243 = v242
local v244 = R.num("0")
while R.bin("<=",v243,v240) do
local v245 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v238,v243)
if ((R.bin("==",v245,R.num("34")) or R.bin("==",v245,R.num("39"))) or R.bin("==",v245,R.num("96"))) then
v243 = R.assign(v243,R.call(v46,v238,v243,v245))
elseif ((R.bin("==",v245,R.num("47")) and R.bin("<",v243,v240)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v238,R.bin("+",v243,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v243,v240) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v238,v243),R.num("10"))) do
v243 = R.assign(v243,R.bin("+",v243,R.num("1")))
end
elseif R.bin("==",v245,R.num("35")) then
while (R.bin("<=",v243,v240) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v238,v243),R.num("10"))) do
v243 = R.assign(v243,R.bin("+",v243,R.num("1")))
end
elseif ((R.bin("==",v245,R.num("40")) or R.bin("==",v245,R.num("91"))) or R.bin("==",v245,R.num("123"))) then
v244 = R.assign(v244,R.bin("+",v244,R.num("1")))
v243 = R.assign(v243,R.bin("+",v243,R.num("1")))
elseif ((R.bin("==",v245,R.num("41")) or R.bin("==",v245,R.num("93"))) or R.bin("==",v245,R.num("125"))) then
if R.bin("==",v244,R.num("0")) then
if R.bin("!=",v245,R.num("41")) then
R.call(v26,"mismatched mac argument delimiter")
end
local v246 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v238,v242,R.bin("-",v243,R.num("1"))))
if R.bin("!=",v246,"") then
R.call(P["push_back"],v241,v246)
end
do return R.list(v241,R.bin("+",v243,R.num("1"))) end
end
v244 = R.assign(v244,R.bin("-",v244,R.num("1")))
v243 = R.assign(v243,R.bin("+",v243,R.num("1")))
elseif (R.bin("==",v245,R.num("44")) and R.bin("==",v244,R.num("0"))) then
local v247 = R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v238,v242,R.bin("-",v243,R.num("1"))))
if R.bin("==",v247,"") then
R.call(v26,"empty mac argument")
end
R.call(P["push_back"],v241,v247)
v242 = R.assign(v242,R.bin("+",v243,R.num("1")))
v243 = R.assign(v243,R.bin("+",v243,R.num("1")))
else
v243 = R.assign(v243,R.bin("+",v243,R.num("1")))
end
end
R.call(v26,"unterminated mac call")
do return R.list(v241,R.bin("+",v240,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_parse_call_args") end)
v25["m_parse_call_args"] = v55
v56 = R.fn("m_line_indent_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","start"},false,false) then
local v248 = R.patternArg(A,K,0,"src")
local v249 = R.patternArg(A,K,1,"start")

do
local v250 = v249
while (R.bin(">",v250,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v248,R.bin("-",v250,R.num("1"))),R.num("10"))) do
v250 = R.assign(v250,R.bin("-",v250,R.num("1")))
end
local v251 = v250
while (R.bin("<",v251,v249) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v248,v251),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v248,v251),R.num("9")))) do
v251 = R.assign(v251,R.bin("+",v251,R.num("1")))
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v248,v250,R.bin("-",v251,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_line_indent_at") end)
v25["m_line_indent_at"] = v56
v57 = R.fn("m_render_call",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"mac","args"},false,false) then
local v252 = R.patternArg(A,K,0,"mac")
local v253 = R.patternArg(A,K,1,"args")

do
local v254 = R.get(v252,R.num("1"))
local v255 = R.get(v252,R.num("2"))
if (R.bin("<",R.call(P["len"],v253),R.call(P["len"],v254)) or (R.bin("==",v255,"") and R.bin("!=",R.call(P["len"],v253),R.call(P["len"],v254)))) then
R.call(v26,R.bin("+","wrong argument count for mac ",R.get(v252,R.num("0"))))
end
local v256 = R.list()
local v257 = R.num("0")
while R.bin("<",v257,R.call(P["len"],v254)) do
v256 = R.assign(v256,R.call(v42,v256,R.get(v254,v257),R.list("str",R.get(v253,v257))))
v257 = R.assign(v257,R.bin("+",v257,R.num("1")))
end
if R.bin("!=",v255,"") then
local v258 = R.list()
local v259 = R.call(P["len"],v254)
while R.bin("<",v259,R.call(P["len"],v253)) do
R.call(P["push_back"],v258,R.get(v253,v259))
v259 = R.assign(v259,R.bin("+",v259,R.num("1")))
end
v256 = R.assign(v256,R.call(v42,v256,v255,R.list("list",v258)))
end
local v260 = R.call(v54,R.get(v252,R.num("3")),v256,R.num("0"))
do return R.call(P["join"],v260,"\n") end

end
return R.None
end end
error("no matching clause for m_render_call") end)
v25["m_render_call"] = v57
v58 = R.fn("m_expand_calls",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","defs","depth"},false,false) then
local v261 = R.patternArg(A,K,0,"src")
local v262 = R.patternArg(A,K,1,"defs")
local v263 = R.patternArg(A,K,2,"depth")

do
if R.bin(">",v263,R.num("64")) then
R.call(v26,"mac recursion limit exceeded")
end
local v264 = R.list()
local v265 = R.num("1")
local v266 = R.call(P["len"],v261)
while R.bin("<=",v265,v266) do
local v267 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v265)
if R.bin("==",v267,R.num("34")) then
if ((R.bin("<=",R.bin("+",v265,R.num("2")),v266) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("2"))),R.num("34"))) then
local v268 = R.bin("+",v265,R.num("3"))
while (R.bin("<=",R.bin("+",v268,R.num("2")),v266) and (not ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v268),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v268,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v268,R.num("2"))),R.num("34"))))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v268),R.num("92")) then
v268 = R.assign(v268,R.bin("+",v268,R.num("2")))
else
v268 = R.assign(v268,R.bin("+",v268,R.num("1")))
end
end
if R.bin("<=",R.bin("+",v268,R.num("2")),v266) then
v268 = R.assign(v268,R.bin("+",v268,R.num("3")))
end
R.call(P["push_back"],v264,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v265,R.bin("-",v268,R.num("1"))))
v265 = R.assign(v265,v268)
else
local v269 = R.call(v46,v261,v265,R.num("34"))
R.call(P["push_back"],v264,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v265,R.bin("-",v269,R.num("1"))))
v265 = R.assign(v265,v269)
end
elseif R.bin("==",v267,R.num("96")) then
local v270 = R.call(v46,v261,v265,R.num("96"))
R.call(P["push_back"],v264,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v265,R.bin("-",v270,R.num("1"))))
v265 = R.assign(v265,v270)
elseif ((R.bin("==",v267,R.num("47")) and R.bin("<",v265,v266)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("1"))),R.num("47"))) then
local v271 = v265
while (R.bin("<=",v271,v266) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v271),R.num("10"))) do
v271 = R.assign(v271,R.bin("+",v271,R.num("1")))
end
R.call(P["push_back"],v264,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v265,R.bin("-",v271,R.num("1"))))
v265 = R.assign(v265,v271)
elseif R.bin("==",v267,R.num("35")) then
local v272 = v265
while (R.bin("<=",v272,v266) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v272),R.num("10"))) do
v272 = R.assign(v272,R.bin("+",v272,R.num("1")))
end
R.call(P["push_back"],v264,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v265,R.bin("-",v272,R.num("1"))))
v265 = R.assign(v265,v272)
elseif ((R.bin("==",v267,R.num("47")) and R.bin("<",v265,v266)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("1"))),R.num("42"))) then
local v273 = R.bin("+",v265,R.num("2"))
while (R.bin("<=",R.bin("+",v273,R.num("1")),v266) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v273),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v273,R.num("1"))),R.num("47"))))) do
v273 = R.assign(v273,R.bin("+",v273,R.num("1")))
end
R.call(P["push_back"],v264,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v265,R.bin("+",v273,R.num("1"))))
v265 = R.assign(v265,R.bin("+",v273,R.num("2")))
elseif (((R.bin("==",v267,R.num("40")) and R.bin("<=",R.bin("+",v265,R.num("2")),v266)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v265,R.num("2"))),R.num("13")))) then
local v274 = R.bin("+",v265,R.num("2"))
while (R.bin("<=",R.bin("+",v274,R.num("1")),v266) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v274),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("+",v274,R.num("1"))),R.num("41"))))) do
v274 = R.assign(v274,R.bin("+",v274,R.num("1")))
end
R.call(P["push_back"],v264,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v265,R.bin("+",v274,R.num("1"))))
v265 = R.assign(v265,R.bin("+",v274,R.num("2")))
elseif R.call(v34,v267) then
local v275 = v265
local v276 = R.call(v36,v261,v265)
v265 = R.assign(v265,R.bin("+",v265,R.call(P["len"],v276)))
local v277 = R.call(v38,v262,v276)
local v278 = (R.bin(">",v275,R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,R.bin("-",v275,R.num("1"))),R.num("46")))
if (R.bin(">",R.call(P["len"],v277),R.num("0")) and (not v278)) then
local v279 = v265
while (R.bin("<=",v279,v266) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v279),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v279),R.num("9")))) do
v279 = R.assign(v279,R.bin("+",v279,R.num("1")))
end
if (R.bin("<=",v279,v266) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v261,v279),R.num("40"))) then
local v280 = R.call(v55,v261,v279)
local v281 = R.get(v280,R.num("0"))
local v282 = R.get(v280,R.num("1"))
local v283 = R.call(v58,R.call(v57,v277,v281),v262,R.bin("+",v263,R.num("1")))
local v284 = R.call(v56,v261,v275)
if R.bin("!=",v284,"") then
v283 = R.assign(v283,R.call(v59,v283,v284))
end
R.call(P["push_back"],v264,v283)
v265 = R.assign(v265,v282)
else
R.call(P["push_back"],v264,v276)
end
else
R.call(P["push_back"],v264,v276)
end
else
R.call(P["push_back"],v264,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v261,v265,v265))
v265 = R.assign(v265,R.bin("+",v265,R.num("1")))
end
end
do return R.call(P["join"],v264,"") end

end
return R.None
end end
error("no matching clause for m_expand_calls") end)
v25["m_expand_calls"] = v58
v59 = R.fn("m_replace_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"text","indent"},false,false) then
local v285 = R.patternArg(A,K,0,"text")
local v286 = R.patternArg(A,K,1,"indent")

do
local v287 = R.list()
local v288 = R.num("1")
local v289 = R.call(P["len"],v285)
while R.bin("<=",v288,v289) do
local v290 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v285,v288)
if R.bin("==",v290,R.num("10")) then
R.call(P["push_back"],v287,R.bin("+","\n",v286))
else
R.call(P["push_back"],v287,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v285,v288,v288))
end
v288 = R.assign(v288,R.bin("+",v288,R.num("1")))
end
do return R.call(P["join"],v287,"") end

end
return R.None
end end
error("no matching clause for m_replace_newline") end)
v25["m_replace_newline"] = v59
v60 = R.fn("expand_macros",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v291 = R.patternArg(A,K,0,"src")

do
local v292 = R.call(v39,v291)
local v293 = R.get(v292,R.num("0"))
if R.bin("==",R.call(P["len"],v293),R.num("0")) then
do return v291 end
end
local v294 = R.get(v292,R.num("1"))
if R.call(v28,v291,"\n") then
v294 = R.assign(v294,R.bin("+",v294,"\n"))
end
do return R.call(v58,v294,v293,R.num("0")) end

end
return R.None
end end
error("no matching clause for expand_macros") end)
v25["expand_macros"] = v60
end
local v295 = {__module=true}
do
local v296
local v297
local v298
local v299
local v300
local v301
local v302
local v303
local v304
local v305
local v306
local v307
local v308
local v309
local v310
local v311
local v312
local v313
local v314
local v315
local v316
local v317
local v318
local v319
local v320
local v321
local v322
local v323
local v324
local v325
local v326
local v327
local v328
local v329
local v330
local v331
local v332
local v333
local v334
local v335
local v336
local v337
local v338
local v339
local v340
local v341
local v342
local v343
local v344
local v345
local v346
local v347
local v348
local v349
local v350
local v351
local v352
local v353
local v354
local v355
local v356 = R.list("","",R.num("1"),R.num("1"))
local v357 = ""
local v358 = R.list()
local v359 = false
v296 = R.fn("set_source_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v360 = R.patternArg(A,K,0,"name")

do
v357 = R.assign(v357,v360)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_source_file") end)
v295["set_source_file"] = v296
v297 = R.fn("parser_clear",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
v356 = R.assign(v356,R.list("","",R.num("1"),R.num("1")))
v357 = R.assign(v357,"")
v358 = R.assign(v358,R.list())
v359 = R.assign(v359,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for parser_clear") end)
v295["parser_clear"] = v297
v298 = R.fn("add_diagnostic",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"file","line","col","msg"},false,false) then
local v361 = R.patternArg(A,K,0,"file")
local v362 = R.patternArg(A,K,1,"line")
local v363 = R.patternArg(A,K,2,"col")
local v364 = R.patternArg(A,K,3,"msg")

do
local v365 = R.list(v361,v362,v363,v364)
if R.bin(">",R.call(P["len"],v358),R.num("0")) then
local v366 = R.get(v358,R.bin("-",R.call(P["len"],v358),R.num("1")))
if (((R.bin("==",R.get(v366,R.num("0")),v361) and R.bin("==",R.get(v366,R.num("1")),v362)) and R.bin("==",R.get(v366,R.num("2")),v363)) and R.bin("==",R.get(v366,R.num("3")),v364)) then
do return R["None"] end
end
end
R.call(P["push_back"],v358,v365)
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_diagnostic") end)
v295["add_diagnostic"] = v298
v299 = R.fn("parser_error_count",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.call(P["len"],v358) end

end
return R.None
end end
error("no matching clause for parser_error_count") end)
v295["parser_error_count"] = v299
v300 = R.fn("parser_errors",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return v358 end

end
return R.None
end end
error("no matching clause for parser_errors") end)
v295["parser_errors"] = v300
v301 = R.fn("print_parser_diagnostics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
for v367 in R.iter(v358) do
if true then
local v368 = v367

if R.bin("!=",R.get(v368,R.num("0")),"") then
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.get(v368,R.num("0"))),":"),R.call(R["str"],R.get(v368,R.num("1")))),":"),R.call(R["str"],R.get(v368,R.num("2")))),": "),R.get(v368,R.num("3"))))
else
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.call(R["str"],R.get(v368,R.num("1")))),":"),R.call(R["str"],R.get(v368,R.num("2")))),": "),R.get(v368,R.num("3"))))
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for print_parser_diagnostics") end)
v295["print_parser_diagnostics"] = v301
v302 = R.fn("pfail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v369 = R.patternArg(A,K,0,"msg")

do
local v370 = v356
local v371 = R.num("1")
local v372 = R.num("1")
if (R.bin(">",R.call(P["len"],v370),R.num("3")) and R.bin(">",R.get(v370,R.num("2")),R.num("0"))) then
v371 = R.assign(v371,R.get(v370,R.num("2")))
v372 = R.assign(v372,R.get(v370,R.num("3")))
end
R.call(v298,v357,v371,v372,v369)
v359 = R.assign(v359,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for pfail") end)
v295["pfail"] = v302
v303 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v373 = R.patternArg(A,K,0,"msg")

do
R.call(v302,v373)
R.call(v301)
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for fail") end)
v295["fail"] = v303
v304 = R.fn("tk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v374 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("eof","",R.num("0"),R.num("0")) end
end
local v375 = R.get(v374,R.num("0"))
local v376 = R.get(v374,R.num("1"))
if R.bin("<",v376,R.call(P["len"],v375)) then
local v377 = R.get(v375,v376)
v356 = R.assign(v356,v377)
do return v377 end
end
v356 = R.assign(v356,R.list("eof","",R.num("0"),R.num("0")))
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk") end)
v295["tk"] = v304
v305 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v378 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v304,v378),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v295["tt"] = v305
v306 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v379 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v304,v379),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v295["tk_kind"] = v306
v307 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v380 = R.patternArg(A,K,0,"ps")

do
local v381 = R.get(v380,R.num("0"))
local v382 = R.bin("+",R.get(v380,R.num("1")),R.num("1"))
if R.bin("<",v382,R.call(P["len"],v381)) then
do return R.get(R.get(v381,v382),R.num("1")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for next_tt") end)
v295["next_tt"] = v307
v308 = R.fn("tok_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","offset"},false,false) then
local v383 = R.patternArg(A,K,0,"ps")
local v384 = R.patternArg(A,K,1,"offset")

do
local v385 = R.get(v383,R.num("0"))
local v386 = R.bin("+",R.get(v383,R.num("1")),v384)
if R.bin("<",v386,R.call(P["len"],v385)) then
do return R.get(v385,v386) end
end
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tok_at") end)
v295["tok_at"] = v308
v309 = R.fn("adv",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v387 = R.patternArg(A,K,0,"ps")

do
if (not v359) then
R.set(v387,R.num("1"),R.bin("+",R.get(v387,R.num("1")),R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v295["adv"] = v309
v310 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v388 = R.patternArg(A,K,0,"ps")
local v389 = R.patternArg(A,K,1,"text")

do
if v359 then
do return false end
end
if R.bin("==",R.call(v305,v388),v389) then
R.call(v309,v388)
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for eat") end)
v295["eat"] = v310
v311 = R.fn("token_label",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v390 = R.patternArg(A,K,0,"ps")

do
local v391 = R.call(v304,v390)
if R.bin("==",R.get(v391,R.num("0")),"nl") then
do return "newline" end
end
if R.bin("==",R.get(v391,R.num("0")),"eof") then
do return "end of file" end
end
if R.bin("==",R.get(v391,R.num("1")),"") then
do return R.get(v391,R.num("0")) end
end
do return R.get(v391,R.num("1")) end

end
return R.None
end end
error("no matching clause for token_label") end)
v295["token_label"] = v311
v312 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v392 = R.patternArg(A,K,0,"ps")
local v393 = R.patternArg(A,K,1,"text")

do
if v359 then
do return R["None"] end
end
if (not R.call(v310,v392,v393)) then
R.call(v302,R.bin("+",R.bin("+",R.bin("+","expected ",v393)," got "),R.call(v311,v392)))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for need") end)
v295["need"] = v312
v313 = R.fn("need_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v394 = R.patternArg(A,K,0,"ps")
local v395 = R.patternArg(A,K,1,"kind")

do
if v359 then
do return R["None"] end
end
if R.bin("!=",R.call(v306,v394),v395) then
R.call(v302,R.bin("+",R.bin("+",R.bin("+","expected ",v395)," token got "),R.call(v311,v394)))
end
R.call(v309,v394)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v295["need_kind"] = v313
v314 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v396 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v306,v396),"nl") then
R.call(v309,v396)
elseif (R.bin(">",R.call(P["len"],v396),R.num("2")) and R.get(v396,R.num("2"))) then
R.set(v396,R.num("2"),false)
else
R.call(v313,v396,"nl")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for end_statement") end)
v295["end_statement"] = v314
v315 = R.fn("trim_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v397 = R.patternArg(A,K,0,"s")

do
local v398 = R.num("1")
local v399 = R.call(P["len"],v397)
while (R.bin("<=",v398,v399) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v397,v398),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v397,v398),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v397,v398),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v397,v398),R.num("13")))) do
v398 = R.assign(v398,R.bin("+",v398,R.num("1")))
end
while (R.bin(">=",v399,v398) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v397,v399),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v397,v399),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v397,v399),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v397,v399),R.num("13")))) do
v399 = R.assign(v399,R.bin("-",v399,R.num("1")))
end
if R.bin("<",v399,v398) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v397,v398,v399) end

end
return R.None
end end
error("no matching clause for trim_doc") end)
v295["trim_doc"] = v315
v316 = R.fn("pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v400 = R.patternArg(A,K,0,"ps")

do
if R.bin(">",R.call(P["len"],v400),R.num("4")) then
do return R.get(v400,R.num("4")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for pending_doc") end)
v295["pending_doc"] = v316
v317 = R.fn("set_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v401 = R.patternArg(A,K,0,"ps")
local v402 = R.patternArg(A,K,1,"text")

do
while R.bin("<=",R.call(P["len"],v401),R.num("4")) do
R.call(P["push_back"],v401,"")
end
R.set(v401,R.num("4"),v402)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_pending_doc") end)
v295["set_pending_doc"] = v317
v318 = R.fn("clear_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v403 = R.patternArg(A,K,0,"ps")

do
while R.bin("<=",R.call(P["len"],v403),R.num("4")) do
R.call(P["push_back"],v403,"")
end
R.set(v403,R.num("4"),"")
do return R["None"] end

end
return R.None
end end
error("no matching clause for clear_pending_doc") end)
v295["clear_pending_doc"] = v318
v319 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v404 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v404,"or") or R.bin("==",v404,"||")) then
do return R.num("1") end
end
if (R.bin("==",v404,"and") or R.bin("==",v404,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v404,"==") or R.bin("==",v404,"!=")) or R.bin("==",v404,"<")) or R.bin("==",v404,"<=")) or R.bin("==",v404,">")) or R.bin("==",v404,">=")) then
do return R.num("3") end
end
if (R.bin("==",v404,"+") or R.bin("==",v404,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v404,"*") or R.bin("==",v404,"/")) or R.bin("==",v404,"%")) then
do return R.num("5") end
end
do return R.num("0") end

end
return R.None
end end
error("no matching clause for prec") end)
v295["prec"] = v319
v320 = R.fn("recover_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","start_pos"},false,false) then
local v405 = R.patternArg(A,K,0,"ps")
local v406 = R.patternArg(A,K,1,"start_pos")

do
local v407 = R.get(v405,R.num("0"))
local v408 = v406
local v409 = R.num("0")
local v410 = R.call(P["len"],v407)
while R.bin("<",v408,v410) do
local v411 = R.get(R.get(v407,v408),R.num("0"))
if R.bin("==",v411,"eof") then
break
end
if R.bin("==",v411,"nl") then
if R.bin("==",v409,R.num("0")) then
v408 = R.assign(v408,R.bin("+",v408,R.num("1")))
if (R.bin("<",v408,v410) and R.bin("==",R.get(R.get(v407,v408),R.num("0")),"indent")) then
v409 = R.assign(v409,R.num("1"))
v408 = R.assign(v408,R.bin("+",v408,R.num("1")))
else
break
end
else
v408 = R.assign(v408,R.bin("+",v408,R.num("1")))
end
elseif R.bin("==",v411,"indent") then
v409 = R.assign(v409,R.bin("+",v409,R.num("1")))
v408 = R.assign(v408,R.bin("+",v408,R.num("1")))
elseif R.bin("==",v411,"dedent") then
if R.bin("==",v409,R.num("0")) then
break
end
v409 = R.assign(v409,R.bin("-",v409,R.num("1")))
v408 = R.assign(v408,R.bin("+",v408,R.num("1")))
if R.bin("==",v409,R.num("0")) then
break
end
else
v408 = R.assign(v408,R.bin("+",v408,R.num("1")))
end
end
R.set(v405,R.num("1"),v408)
v359 = R.assign(v359,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for recover_statement") end)
v295["recover_statement"] = v320
v321 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v412 = R.patternArg(A,K,0,"ps")

do
local v413 = R.list()
while R.bin("!=",R.call(v306,v412),"eof") do
if R.bin("==",R.call(v306,v412),"nl") then
R.call(v309,v412)
elseif R.bin("==",R.call(v306,v412),"doc") then
R.call(v317,v412,R.call(v315,R.get(R.call(v304,v412),R.num("1"))))
R.call(v309,v412)
else
local v414 = R.get(v412,R.num("1"))
local v415 = R.call(v344,v412)
if v359 then
R.call(v318,v412)
R.call(v320,v412,v414)
else
R.call(P["push_back"],v413,v415)
R.call(v318,v412)
end
end
end
do return v413 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v295["parse_program"] = v321
v322 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v416 = R.patternArg(A,K,0,"ps")

do
R.call(v313,v416,"nl")
R.call(v313,v416,"indent")
local v417 = R.list()
while (R.bin("!=",R.call(v306,v416),"dedent") and R.bin("!=",R.call(v306,v416),"eof")) do
if R.bin("==",R.call(v306,v416),"nl") then
R.call(v309,v416)
elseif R.bin("==",R.call(v306,v416),"doc") then
R.call(v317,v416,R.call(v315,R.get(R.call(v304,v416),R.num("1"))))
R.call(v309,v416)
else
local v418 = R.get(v416,R.num("1"))
local v419 = R.call(v344,v416)
if v359 then
R.call(v318,v416)
R.call(v320,v416,v418)
else
R.call(P["push_back"],v417,v419)
R.call(v318,v416)
end
end
end
R.call(v313,v416,"dedent")
do return v417 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v295["parse_block"] = v322
v323 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v420 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("error") end
end
R.call(v309,v420)
local v421 = R.list()
local v422 = R.call(v345,v420)
R.call(v312,v420,":")
local v423 = R.call(v322,v420)
R.call(P["push_back"],v421,R.list(v422,v423))
while R.bin("==",R.call(v305,v420),"elif") do
R.call(v309,v420)
local v424 = R.call(v345,v420)
R.call(v312,v420,":")
local v425 = R.call(v322,v420)
R.call(P["push_back"],v421,R.list(v424,v425))
end
local v426 = R.list()
if R.bin("==",R.call(v305,v420),"else") then
R.call(v309,v420)
R.call(v312,v420,":")
v426 = R.assign(v426,R.call(v322,v420))
end
do return R.list("if",v421,v426) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v295["parse_if"] = v323
v324 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v427 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("error") end
end
R.call(v309,v427)
local v428 = R.call(v345,v427)
R.call(v312,v427,":")
local v429 = R.call(v322,v427)
do return R.list("while",v428,v429) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v295["parse_while"] = v324
v325 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v430 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("pwild") end
end
local v431 = R.call(v328,v430)
if (not R.call(v310,v430,",")) then
do return v431 end
end
local v432 = R.list(v431)
while true do
if v359 then
break
end
R.call(P["push_back"],v432,R.call(v328,v430))
if (not R.call(v310,v430,",")) then
break
end
end
do return R.list("ptuple",v432) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v295["parse_pattern_multi"] = v325
v326 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v433 = R.patternArg(A,K,0,"ps")
local v434 = R.patternArg(A,K,1,"kind")

do
if v359 then
do return R.list("error") end
end
R.call(v309,v433)
local v435 = R.call(v325,v433)
R.call(v312,v433,"in")
local v436 = R.call(v345,v433)
R.call(v312,v433,":")
local v437 = R.call(v322,v433)
if R.bin("==",v434,"efor") then
do return R.list("for",v435,v436,v437,true) end
end
do return R.list("for",v435,v436,v437,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v295["parse_for"] = v326
v327 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v438 = R.patternArg(A,K,0,"ps")
local v439 = R.patternArg(A,K,1,"typ")

do
local v440 = R.list()
local v441 = R.list()
if (not R.call(v310,v438,"}")) then
while true do
if v359 then
break
end
local v442 = R.call(v304,v438)
local v443 = R.get(v442,R.num("0"))
local v444 = R.get(v442,R.num("1"))
if R.bin("==",v443,"atom") then
R.call(v309,v438)
local v445 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v444,R.num("2"),R.call(P["len"],v444))
R.call(P["push_back"],v440,R.list("atom",v445))
if R.call(v310,v438,":") then
R.call(P["push_back"],v441,R.call(v328,v438))
else
R.call(P["push_back"],v441,R.list("pvar",v445))
end
elseif R.bin("==",v443,"str") then
R.call(v309,v438)
R.call(P["push_back"],v440,R.list("str",v444))
R.call(v312,v438,":")
R.call(P["push_back"],v441,R.call(v328,v438))
elseif R.bin("==",v444,"[") then
R.call(v309,v438)
local v446 = R.call(v345,v438)
R.call(v312,v438,"]")
R.call(v312,v438,":")
R.call(P["push_back"],v440,v446)
R.call(P["push_back"],v441,R.call(v328,v438))
elseif R.bin("==",v443,"name") then
R.call(v309,v438)
R.call(P["push_back"],v440,R.list("atom",v444))
if R.call(v310,v438,":") then
R.call(P["push_back"],v441,R.call(v328,v438))
else
R.call(P["push_back"],v441,R.list("pvar",v444))
end
else
R.call(v302,R.bin("+","bad map pattern key ",v444))
break
end
if (not R.call(v310,v438,",")) then
R.call(v312,v438,"}")
break
end
end
end
do return R.list("pmap",v439,v440,v441) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v295["parse_map_pattern"] = v327
v328 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v447 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("pwild") end
end
local v448 = R.call(v304,v447)
local v449 = R.get(v448,R.num("0"))
local v450 = R.get(v448,R.num("1"))
if R.bin("==",v450,"{") then
R.call(v309,v447)
do return R.call(v327,v447,"") end
end
if ((R.bin("==",v449,"name") and R.bin("==",R.call(v307,v447),"%")) and R.bin("==",R.get(R.call(v308,v447,R.num("2")),R.num("1")),"{")) then
R.call(v309,v447)
R.call(v309,v447)
R.call(v309,v447)
do return R.call(v327,v447,v450) end
end
if R.bin("==",v450,"_") then
R.call(v309,v447)
do return R.list("pwild") end
end
if R.bin("==",v449,"num") then
R.call(v309,v447)
do return R.list("plit",R.list("num",v450)) end
end
if R.bin("==",v450,"^") then
R.call(v309,v447)
local v451 = R.call(v305,v447)
R.call(v309,v447)
do return R.list("plit",R.list("var",v451)) end
end
if R.bin("==",v450,"$") then
R.call(v309,v447)
local v452 = R.call(v305,v447)
R.call(v309,v447)
do return R.list("plit",R.list("var",v452)) end
end
if ((R.bin("==",v449,"name") and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v450,R.num("1"),R.num("1")),"$")) and R.bin(">",R.call(P["len"],v450),R.num("1"))) then
R.call(v309,v447)
do return R.list("plit",R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v450,R.num("2"),R.call(P["len"],v450)))) end
end
if R.bin("==",v449,"str") then
R.call(v309,v447)
if ((R.bin("==",R.call(v305,v447),"<>") or R.bin("==",R.call(v305,v447),"+")) or R.bin("==",R.call(v305,v447),"..")) then
R.call(v309,v447)
do return R.list("pprefix",R.list("str",v450),R.call(v328,v447)) end
end
do return R.list("plit",R.list("str",v450)) end
end
if R.bin("==",v449,"atom") then
R.call(v309,v447)
local v453 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v450,R.num("2"),R.call(P["len"],v450))
if R.bin("==",R.call(v305,v447),"(") then
R.call(v309,v447)
local v454 = R.list()
if (not R.call(v310,v447,")")) then
while true do
if v359 then
break
end
R.call(P["push_back"],v454,R.call(v328,v447))
if (not R.call(v310,v447,",")) then
R.call(v312,v447,")")
break
end
end
end
do return R.list("ptag",v453,v454) end
end
do return R.list("plit",R.list("atom",v453)) end
end
if (R.bin("==",v450,"true") or R.bin("==",v450,"false")) then
R.call(v309,v447)
do return R.list("plit",R.list("bool",v450)) end
end
if R.bin("==",v450,"None") then
R.call(v309,v447)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v450,"[") then
R.call(v309,v447)
local v455 = R.list()
local v456 = R.list()
if (not R.call(v310,v447,"]")) then
while true do
if v359 then
break
end
R.call(P["push_back"],v455,R.call(v328,v447))
if R.call(v310,v447,"|") then
v456 = R.assign(v456,R.list(R.call(v328,v447)))
R.call(v312,v447,"]")
break
end
if (not R.call(v310,v447,",")) then
R.call(v312,v447,"]")
break
end
end
end
do return R.list("plist",v455,v456) end
end
if R.bin("==",v450,"(") then
R.call(v309,v447)
local v457 = R.list()
if (not R.call(v310,v447,")")) then
while true do
if v359 then
break
end
R.call(P["push_back"],v457,R.call(v328,v447))
if (not R.call(v310,v447,",")) then
R.call(v312,v447,")")
break
end
end
end
do return R.list("ptuple",v457) end
end
if R.bin("==",v449,"name") then
R.call(v309,v447)
if R.bin("==",R.call(v305,v447),"(") then
R.call(v309,v447)
local v458 = R.list()
if (not R.call(v310,v447,")")) then
while true do
if v359 then
break
end
R.call(P["push_back"],v458,R.call(v328,v447))
if (not R.call(v310,v447,",")) then
R.call(v312,v447,")")
break
end
end
end
do return R.list("ptag",v450,v458) end
end
do return R.list("pvar",v450) end
end
R.call(v302,R.bin("+","bad pattern token ",v450))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v295["parse_pattern"] = v328
v329 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v459 = R.patternArg(A,K,0,"ps")
local v460 = R.patternArg(A,K,1,"mode")

do
if v359 then
do return R.list() end
end
local v461 = R.list()
local v462 = R.num("0")
while true do
if v359 then
break
end
local v463 = R.call(v304,v459)
local v464 = R.get(v463,R.num("0"))
local v465 = R.get(v463,R.num("1"))
if (((R.bin("==",v464,"eof") or R.bin("==",v464,"nl")) or R.bin("==",v464,"indent")) or R.bin("==",v464,"dedent")) then
break
end
if R.bin("==",v462,R.num("0")) then
if (R.bin("==",v460,"param") and ((R.bin("==",v465,",") or R.bin("==",v465,")")) or R.bin("==",v465,"\\\\"))) then
break
end
if (R.bin("==",v460,"closure_param") and ((R.bin("==",v465,",") or R.bin("==",v465,"|")) or R.bin("==",v465,")"))) then
break
end
if (R.bin("==",v460,"return") and (R.bin("==",v465,"=") or R.bin("==",v465,"when"))) then
break
end
if (R.bin("==",v460,"decl") and (R.bin("==",v465,"=") or R.bin("==",v465,":="))) then
break
end
end
if ((R.bin("==",v465,"(") or R.bin("==",v465,"[")) or R.bin("==",v465,"{")) then
v462 = R.assign(v462,R.bin("+",v462,R.num("1")))
elseif ((R.bin("==",v465,")") or R.bin("==",v465,"]")) or R.bin("==",v465,"}")) then
v462 = R.assign(v462,R.bin("-",v462,R.num("1")))
end
R.call(P["push_back"],v461,v465)
R.call(v309,v459)
end
do return v461 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v295["read_annotation"] = v329
v330 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v466 = R.patternArg(A,K,0,"ps")
local v467 = R.patternArg(A,K,1,"closing")

do
R.call(v312,v466,"(")
local v468 = R.list()
local v469 = R.list()
local v470 = R.list()
local v471 = R.list()
local v472 = R.num("0")
if (not R.call(v310,v466,")")) then
while true do
if v359 then
break
end
if (R.bin("==",R.call(v305,v466),"*") or R.bin("==",R.call(v305,v466),"**")) then
local v473 = R.call(v305,v466)
R.call(v309,v466)
local v474 = R.call(v328,v466)
if R.call(v310,v466,":") then
v474 = R.assign(v474,R.list("pann",v474,R.call(v329,v466,"param")))
end
if R.bin("==",v473,"**") then
v471 = R.assign(v471,v474)
else
v470 = R.assign(v470,v474)
end
else
R.call(P["push_back"],v468,R.call(v328,v466))
R.call(P["push_back"],v469,R.list())
if R.call(v310,v466,":") then
local v475 = R.call(v329,v466,"param")
local v476 = v472
while R.bin("<",v476,R.call(P["len"],v468)) do
R.set(v468,v476,R.list("pann",R.get(v468,v476),v475))
v476 = R.assign(v476,R.bin("+",v476,R.num("1")))
end
v472 = R.assign(v472,R.call(P["len"],v468))
end
if R.call(v310,v466,"\\\\") then
R.set(v469,R.bin("-",R.call(P["len"],v469),R.num("1")),R.list(R.call(v345,v466)))
end
end
if (not R.call(v310,v466,",")) then
R.call(v312,v466,v467)
break
end
end
end
do return R.list(v468,v469,v470,v471) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v295["parse_params"] = v330
v331 = R.fn("parse_closure_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v477 = R.patternArg(A,K,0,"ps")

do
local v478 = R.list()
local v479 = R.list()
local v480 = R.list()
if R.bin("==",R.call(v305,v477),"|") then
R.call(v309,v477)
do return R.list(v478,v479,v480) end
end
while true do
if v359 then
break
end
if (R.bin("==",R.call(v305,v477),"*") or R.bin("==",R.call(v305,v477),"**")) then
local v481 = R.call(v305,v477)
R.call(v309,v477)
local v482 = R.call(v328,v477)
if R.bin("==",v481,"**") then
v480 = R.assign(v480,v482)
else
v479 = R.assign(v479,v482)
end
else
local v483 = R.call(v328,v477)
if R.call(v310,v477,":") then
v483 = R.assign(v483,R.list("pann",v483,R.call(v329,v477,"closure_param")))
end
R.call(P["push_back"],v478,v483)
end
if (not R.call(v310,v477,",")) then
R.call(v312,v477,"|")
break
end
end
do return R.list(v478,v479,v480) end

end
return R.None
end end
error("no matching clause for parse_closure_params") end)
v295["parse_closure_params"] = v331
v332 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v484 = R.patternArg(A,K,0,"ps")

do
local v485 = R.list()
while R.bin("==",R.call(v305,v484),"'") do
R.call(v309,v484)
local v486 = R.call(v305,v484)
R.call(v309,v484)
R.call(P["push_back"],v485,R.bin("+","'",v486))
end
do return v485 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v295["parse_clause_generics"] = v332
v333 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","decorators","doc"},false,false) then
local v487 = R.patternArg(A,K,0,"ps")
local v488 = R.patternArg(A,K,1,"decorators")
local v489 = R.patternArg(A,K,2,"doc")

do
local v490 = R.call(v305,v487)
R.call(v309,v487)
local v491 = R.call(v305,v487)
R.call(v309,v487)
local v492 = R.list()
while true do
if v359 then
break
end
local v493 = R.call(v332,v487)
if R.bin("!=",R.call(v305,v487),"(") then
R.call(v302,"expected function parameters")
break
end
local v494 = R.call(v330,v487,")")
local v495 = R.get(v494,R.num("0"))
local v496 = R.get(v494,R.num("1"))
local v497 = R.get(v494,R.num("2"))
local v498 = R.get(v494,R.num("3"))
local v499 = R.list()
if R.call(v310,v487,":") then
v499 = R.assign(v499,R.call(v329,v487,"return"))
end
local v500 = R.list()
if R.call(v310,v487,"when") then
v500 = R.assign(v500,R.list(R.call(v345,v487)))
end
R.call(v312,v487,"=")
local v501 = R.call(v322,v487)
R.call(P["push_back"],v492,R.list(v495,v496,v500,v501,v499,v493,v497,v498))
if (((R.bin("==",R.call(v305,v487),"fun") or R.bin("==",R.call(v305,v487),"op")) and R.bin("==",R.call(v305,v487),v490)) and R.bin("==",R.call(v307,v487),v491)) then
R.call(v309,v487)
R.call(v309,v487)
else
break
end
end
do return R.list(v490,v491,v492,v488,v489) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v295["parse_function"] = v333
v334 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v502 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("error") end
end
R.call(v309,v502)
local v503 = R.call(v305,v502)
R.call(v309,v502)
local v504 = R.list()
while R.bin("==",R.call(v305,v502),"'") do
R.call(v309,v502)
R.call(P["push_back"],v504,R.bin("+","'",R.call(v305,v502)))
R.call(v309,v502)
end
R.call(v312,v502,"=")
local v505 = R.call(v329,v502,"typedef")
R.call(v314,v502)
do return R.list("typedef",v503,v504,v505) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v295["parse_typedef"] = v334
v335 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v506 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("error") end
end
R.call(v309,v506)
local v507 = R.list(R.list("name",R.call(v305,v506)))
R.call(v309,v506)
while true do
if v359 then
break
end
if R.bin("==",R.call(v305,v506),"...") then
R.call(v309,v506)
R.call(P["push_back"],v507,R.list("all"))
break
end
if (not R.call(v310,v506,".")) then
break
end
if R.bin("==",R.call(v305,v506),"...") then
R.call(v309,v506)
R.call(P["push_back"],v507,R.list("all"))
break
end
if R.call(v310,v506,"{") then
local v508 = R.list()
if (not R.call(v310,v506,"}")) then
while true do
if v359 then
break
end
R.call(P["push_back"],v508,R.call(v305,v506))
R.call(v309,v506)
if (not R.call(v310,v506,",")) then
R.call(v312,v506,"}")
break
end
end
end
R.call(P["push_back"],v507,R.list("group",v508))
break
end
R.call(P["push_back"],v507,R.list("name",R.call(v305,v506)))
R.call(v309,v506)
end
R.call(v314,v506)
do return R.list("use",v507) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v295["parse_use"] = v335
v336 = R.fn("parse_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v509 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("error") end
end
R.call(v309,v509)
local v510 = R.call(v305,v509)
R.call(v309,v509)
R.call(v312,v509,":")
local v511 = R.call(v322,v509)
do return R.list("mod",v510,v511) end

end
return R.None
end end
error("no matching clause for parse_mod") end)
v295["parse_mod"] = v336
v337 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v512 = R.patternArg(A,K,0,"ps")
local v513 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v512),R.num("4")) then
do return false end
end
for v514 in R.iter(R.get(v512,R.num("3"))) do
if true then
local v515 = v514

if R.bin("==",v515,v513) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_active") end)
v295["label_active"] = v337
v338 = R.fn("scan_top_assign",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","want"},false,false) then
local v516 = R.patternArg(A,K,0,"ps")
local v517 = R.patternArg(A,K,1,"want")

do
local v518 = R.get(v516,R.num("0"))
local v519 = R.get(v516,R.num("1"))
local v520 = R.num("0")
while R.bin("<",v519,R.call(P["len"],v518)) do
local v521 = R.get(v518,v519)
local v522 = R.get(v521,R.num("0"))
local v523 = R.get(v521,R.num("1"))
if (((R.bin("==",v522,"nl") or R.bin("==",v522,"eof")) or R.bin("==",v522,"indent")) or R.bin("==",v522,"dedent")) then
do return false end
end
if (R.bin("==",v520,R.num("0")) and R.bin("==",v523,v517)) then
do return true end
end
if ((R.bin("==",v523,"(") or R.bin("==",v523,"[")) or R.bin("==",v523,"{")) then
v520 = R.assign(v520,R.bin("+",v520,R.num("1")))
elseif ((R.bin("==",v523,")") or R.bin("==",v523,"]")) or R.bin("==",v523,"}")) then
v520 = R.assign(v520,R.bin("-",v520,R.num("1")))
end
v519 = R.assign(v519,R.bin("+",v519,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_top_assign") end)
v295["scan_top_assign"] = v338
v339 = R.fn("parse_arg_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v524 = R.patternArg(A,K,0,"ps")

do
local v525 = R.list()
if v359 then
do return v525 end
end
if R.call(v310,v524,")") then
do return v525 end
end
while true do
if v359 then
break
end
if R.call(v310,v524,"*") then
R.call(P["push_back"],v525,R.list("spread",R.call(v345,v524)))
elseif R.call(v310,v524,"**") then
R.call(P["push_back"],v525,R.list("kwspread",R.call(v345,v524)))
elseif (R.bin("==",R.call(v306,v524),"name") and R.bin("==",R.call(v307,v524),"=")) then
local v526 = R.call(v305,v524)
R.call(v309,v524)
R.call(v309,v524)
R.call(P["push_back"],v525,R.list("named",v526,R.call(v345,v524)))
else
R.call(P["push_back"],v525,R.call(v345,v524))
end
if R.call(v310,v524,",") then
if R.call(v310,v524,")") then
break
end
else
R.call(v312,v524,")")
break
end
end
do return v525 end

end
return R.None
end end
error("no matching clause for parse_arg_list") end)
v295["parse_arg_list"] = v339
v340 = R.fn("parse_decorator_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v527 = R.patternArg(A,K,0,"ps")

do
local v528 = R.call(v304,v527)
R.call(v309,v527)
local v529 = R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v528,R.num("1")),R.num("2"),R.call(P["len"],R.get(v528,R.num("1")))))
if R.bin("==",R.call(v305,v527),"(") then
R.call(v309,v527)
v529 = R.assign(v529,R.list("call",v529,R.call(v339,v527)))
end
do return v529 end

end
return R.None
end end
error("no matching clause for parse_decorator_expr") end)
v295["parse_decorator_expr"] = v340
v341 = R.fn("scan_send",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v530 = R.patternArg(A,K,0,"ps")

do
local v531 = R.get(v530,R.num("0"))
local v532 = R.get(v530,R.num("1"))
local v533 = R.num("0")
local v534 = true
while R.bin("<",v532,R.call(P["len"],v531)) do
local v535 = R.get(v531,v532)
local v536 = R.get(v535,R.num("0"))
local v537 = R.get(v535,R.num("1"))
if (((R.bin("==",v536,"nl") or R.bin("==",v536,"eof")) or R.bin("==",v536,"indent")) or R.bin("==",v536,"dedent")) then
do return false end
end
if R.bin("==",v533,R.num("0")) then
if (R.bin("==",v537,":=") or R.bin("==",v537,"=")) then
do return false end
end
if R.bin("==",v537,"<-") then
if v534 then
do return false end
end
local v538 = R.get(R.get(v531,R.bin("-",v532,R.num("1"))),R.num("1"))
if ((R.bin("!=",R.call(v319,v538),R.num("0")) or R.bin("==",v538,"not")) or R.bin("==",v538,"!")) then
do local unused = R["None"] end
else
do return true end
end
end
end
if ((R.bin("==",v537,"(") or R.bin("==",v537,"[")) or R.bin("==",v537,"{")) then
v533 = R.assign(v533,R.bin("+",v533,R.num("1")))
elseif ((R.bin("==",v537,")") or R.bin("==",v537,"]")) or R.bin("==",v537,"}")) then
v533 = R.assign(v533,R.bin("-",v533,R.num("1")))
end
v534 = R.assign(v534,false)
v532 = R.assign(v532,R.bin("+",v532,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_send") end)
v295["scan_send"] = v341
v342 = R.fn("parse_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v539 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("error") end
end
R.call(v309,v539)
R.call(v312,v539,":")
R.call(v313,v539,"nl")
R.call(v313,v539,"indent")
local v540 = R.list()
while (((not v359) and R.bin("!=",R.call(v306,v539),"dedent")) and R.bin("!=",R.call(v306,v539),"eof")) do
if R.bin("==",R.call(v306,v539),"nl") then
R.call(v309,v539)
elseif R.bin("==",R.call(v305,v539),"default") then
R.call(v309,v539)
R.call(v312,v539,":")
local v541 = R.call(v322,v539)
R.call(P["push_back"],v540,R.list("default",v541))
else
R.call(v312,v539,"case")
if (R.bin("==",R.call(v306,v539),"name") and R.bin("==",R.call(v307,v539),":=")) then
local v542 = R.call(v305,v539)
R.call(v309,v539)
R.call(v309,v539)
local v543 = R.call(v345,v539)
R.call(v312,v539,":")
local v544 = R.call(v322,v539)
R.call(P["push_back"],v540,R.list("recv",v542,R.get(v543,R.num("1")),v544))
else
local v545 = R.call(v345,v539)
if R.bin("==",R.call(v305,v539),"<-") then
R.call(v309,v539)
local v546 = R.call(v345,v539)
R.call(v312,v539,":")
local v547 = R.call(v322,v539)
R.call(P["push_back"],v540,R.list("send",v545,v546,v547))
else
R.call(v312,v539,":")
local v548 = R.call(v322,v539)
if R.bin("==",R.get(v545,R.num("0")),"receive") then
R.call(P["push_back"],v540,R.list("recv","",R.get(v545,R.num("1")),v548))
else
R.call(v302,"invalid select case")
end
end
end
end
end
R.call(v313,v539,"dedent")
do return R.list("select",v540) end

end
return R.None
end end
error("no matching clause for parse_select") end)
v295["parse_select"] = v342
v343 = R.fn("parse_actor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v549 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("error") end
end
R.call(v309,v549)
if R.bin("!=",R.call(v306,v549),"name") then
R.call(v302,"expected actor name")
do return R.list("error") end
end
local v550 = R.call(v305,v549)
if ((R.bin("==",R.call(P["len"],v550),R.num("0")) or R.bin("<",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v550,R.num("1")),R.num("65"))) or R.bin(">",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v550,R.num("1")),R.num("90"))) then
R.call(v302,R.bin("+","expected uppercase actor name, got ",v550))
end
R.call(v309,v549)
local v551 = R.list()
if R.bin("==",R.call(v305,v549),"(") then
local v552 = R.call(v330,v549,")")
v551 = R.assign(v551,R.get(v552,R.num("0")))
for v553 in R.iter(R.get(v552,R.num("1"))) do
if true then
local v554 = v553

if R.bin(">",R.call(P["len"],v554),R.num("0")) then
R.call(v302,"actor parameters do not support default values")
end
end end
if (R.bin(">",R.call(P["len"],R.get(v552,R.num("2"))),R.num("0")) or R.bin(">",R.call(P["len"],R.get(v552,R.num("3"))),R.num("0"))) then
R.call(v302,"actor parameters do not support *args or **kwargs")
end
end
R.call(v312,v549,":")
R.call(v313,v549,"nl")
R.call(v313,v549,"indent")
local v555 = R.list()
local v556 = R.list()
local v557 = false
while (((not v359) and R.bin("!=",R.call(v306,v549),"dedent")) and R.bin("!=",R.call(v306,v549),"eof")) do
if (R.bin("==",R.call(v306,v549),"nl") or R.bin("==",R.call(v306,v549),"doc")) then
R.call(v309,v549)
elseif R.bin("==",R.call(v305,v549),"state") then
if v557 then
R.call(v302,"actor state fields must be declared before on handlers")
break
end
R.call(v309,v549)
if R.bin("!=",R.call(v306,v549),"name") then
R.call(v302,"expected state name")
break
end
local v558 = R.call(v305,v549)
R.call(v309,v549)
local v559 = R.list()
if R.call(v310,v549,":") then
v559 = R.assign(v559,R.call(v329,v549,"decl"))
end
if ((not R.call(v310,v549,"=")) and (not R.call(v310,v549,":="))) then
R.call(v312,v549,"=")
end
local v560 = R.call(v345,v549)
R.call(v314,v549)
R.call(P["push_back"],v555,R.list(v558,v559,v560))
elseif R.bin("==",R.call(v305,v549),"on") then
v557 = R.assign(v557,true)
R.call(v309,v549)
local v561 = R.call(v325,v549)
local v562 = R.list()
if R.call(v310,v549,"when") then
v562 = R.assign(v562,R.list(R.call(v345,v549)))
end
R.call(v312,v549,":")
local v563 = R.call(v322,v549)
R.call(P["push_back"],v556,R.list(v561,v562,v563))
else
R.call(v302,R.bin("+","expected state or on in actor body, got ",R.call(v311,v549)))
break
end
end
R.call(v313,v549,"dedent")
do return R.list("actor",v550,v551,v555,v556) end

end
return R.None
end end
error("no matching clause for parse_actor") end)
v295["parse_actor"] = v343
v344 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v564 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("error") end
end
local v565 = R.call(v304,v564)
local v566 = R.get(v565,R.num("1"))
local v567 = R.call(v316,v564)
local v568 = R.list()
if ((R.bin("==",R.get(v565,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v566),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v566,R.num("1"),R.num("1")),"@")) then
while ((R.bin("==",R.call(v306,v564),"atom") and R.bin(">",R.call(P["len"],R.call(v305,v564)),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.call(v305,v564),R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v568,R.call(v340,v564))
if R.call(v310,v564,";") then
do local unused = R["None"] end
end
while R.bin("==",R.call(v306,v564),"nl") do
R.call(v309,v564)
end
end
if (R.bin("==",R.call(v305,v564),"fun") or R.bin("==",R.call(v305,v564),"op")) then
do return R.call(v333,v564,v568,v567) end
end
if (R.bin("==",R.call(v306,v564),"name") and R.bin("==",R.call(v307,v564),":=")) then
local v569 = R.call(v305,v564)
R.call(v309,v564)
R.call(v309,v564)
local v570 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("decl",v569,R.list("decorate",v568,v570)) end
end
R.call(v302,"expected function or declaration after decorator")
end
if R.bin("==",v566,"use") then
do return R.call(v335,v564) end
end
if R.bin("==",v566,"typedef") then
do return R.call(v334,v564) end
end
if (R.bin("==",v566,"actor") and R.bin("==",R.get(R.call(v308,v564,R.num("1")),R.num("0")),"name")) then
do return R.call(v343,v564) end
end
if R.bin("==",v566,"select") then
do return R.call(v342,v564) end
end
if R.bin("==",v566,"mod") then
do return R.call(v336,v564) end
end
if (R.bin("==",v566,"fun") or R.bin("==",v566,"op")) then
do return R.call(v333,v564,v568,v567) end
end
if R.bin("==",v566,"yield") then
R.call(v309,v564)
if R.bin("==",R.call(v306,v564),"nl") then
R.call(v313,v564,"nl")
do return R.list("yield",R.list("none")) end
end
local v571 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("yield",v571) end
end
if R.bin("==",v566,"go") then
R.call(v309,v564)
local v572 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("go",v572) end
end
if (((R.bin("==",R.get(v565,R.num("0")),"name") or R.bin("==",v566,"block")) and R.bin("==",R.call(v307,v564),":")) and R.bin("==",R.get(R.call(v308,v564,R.num("2")),R.num("0")),"nl")) then
local v573 = v566
R.call(v309,v564)
R.call(v309,v564)
if R.bin("<",R.call(P["len"],v564),R.num("4")) then
R.call(P["push_back"],v564,R.list())
end
R.call(P["push_back"],R.get(v564,R.num("3")),v573)
local v574 = R.call(v322,v564)
R.call(P["remove"],R.get(v564,R.num("3")),R.bin("-",R.call(P["len"],R.get(v564,R.num("3"))),R.num("1")))
do return R.list("labeled",v573,v574) end
end
if R.bin("==",v566,"if") then
do return R.call(v323,v564) end
end
if R.bin("==",v566,"while") then
do return R.call(v324,v564) end
end
if (R.bin("==",v566,"for") or R.bin("==",v566,"efor")) then
do return R.call(v326,v564,v566) end
end
if R.bin("==",v566,"return") then
R.call(v309,v564)
if R.bin("==",R.call(v306,v564),"nl") then
R.call(v313,v564,"nl")
do return R.list("return",R.list("none")) end
end
local v575 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("return",v575) end
end
if R.bin("==",v566,"break") then
R.call(v309,v564)
if R.bin("==",R.call(v306,v564),"nl") then
R.call(v313,v564,"nl")
do return R.list("break") end
end
local v576 = R.call(v304,v564)
if ((R.bin("==",R.get(v576,R.num("0")),"name") and R.bin("==",R.get(R.call(v308,v564,R.num("1")),R.num("0")),"nl")) and R.call(v337,v564,R.get(v576,R.num("1")))) then
R.call(v309,v564)
R.call(v314,v564)
do return R.list("break_label",R.get(v576,R.num("1"))) end
end
local v577 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("break_value",v577) end
end
if (R.bin("==",R.get(v565,R.num("0")),"name") and R.bin("==",R.call(v307,v564),":=")) then
R.call(v309,v564)
R.call(v309,v564)
local v578 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("decl",v566,v578) end
end
if R.call(v341,v564) then
local v579 = R.call(v345,v564)
R.call(v312,v564,"<-")
local v580 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("send",v579,v580) end
end
if (R.bin("==",R.get(v565,R.num("0")),"name") and R.bin("==",R.call(v307,v564),":")) then
R.call(v309,v564)
R.call(v309,v564)
local v581 = R.call(v329,v564,"decl")
if R.bin("==",R.call(P["len"],v581),R.num("0")) then
R.call(v302,"empty type annotation")
end
if ((not R.call(v310,v564,"=")) and (not R.call(v310,v564,":="))) then
R.call(v302,"expected = after type annotation")
end
local v582 = R.call(v345,v564)
if ((R.bin(">",R.call(P["len"],v581),R.num("0")) and R.bin("==",R.get(v582,R.num("0")),"maplit")) and R.bin("==",R.get(v582,R.num("1")),"")) then
R.set(v582,R.num("1"),R.get(v581,R.num("0")))
end
R.call(v314,v564)
do return R.list("decl_typed",v566,v581,v582) end
end
if R.call(v338,v564,":=") then
local v583 = R.call(v325,v564)
R.call(v312,v564,":=")
local v584 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("destructure",v583,v584) end
end
local v585 = R.call(v345,v564)
if R.bin("==",R.call(v305,v564),"=") then
R.call(v309,v564)
local v586 = R.call(v345,v564)
R.call(v314,v564)
do return R.list("assign",v585,v586) end
end
R.call(v314,v564)
do return R.list("expr",v585) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v295["parse_statement"] = v344
v345 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v587 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("none") end
end
do return R.call(v346,v587,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v295["parse_expr"] = v345
v346 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v588 = R.patternArg(A,K,0,"ps")
local v589 = R.patternArg(A,K,1,"minp")

do
local v590 = R.call(v347,v588)
while true do
if v359 then
break
end
local v591 = R.call(v305,v588)
local v592 = R.call(v319,v591)
if (R.bin("==",v592,R.num("0")) or R.bin("<",v592,v589)) then
break
end
R.call(v309,v588)
local v593 = R.call(v346,v588,R.bin("+",v592,R.num("1")))
v590 = R.assign(v590,R.list("binary",v591,v590,v593))
end
do return v590 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v295["parse_binary"] = v346
v347 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v594 = R.patternArg(A,K,0,"ps")

do
local v595 = R.call(v305,v594)
if ((R.bin("==",v595,"-") or R.bin("==",v595,"not")) or R.bin("==",v595,"!")) then
R.call(v309,v594)
do return R.list("unary",v595,R.call(v347,v594)) end
end
if R.bin("==",v595,"<-") then
R.call(v309,v594)
do return R.list("receive",R.call(v348,v594)) end
end
do return R.call(v348,v594) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v295["parse_unary"] = v347
v348 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v596 = R.patternArg(A,K,0,"ps")

do
local v597 = R.call(v355,v596)
while true do
if v359 then
break
end
if R.bin("==",R.call(v305,v596),"(") then
R.call(v309,v596)
local v598 = R.call(v339,v596)
v597 = R.assign(v597,R.list("call",v597,v598))
elseif R.bin("==",R.call(v305,v596),".") then
R.call(v309,v596)
local v599 = R.call(v305,v596)
R.call(v309,v596)
v597 = R.assign(v597,R.list("field",v597,v599))
elseif R.bin("==",R.call(v305,v596),"[") then
R.call(v309,v596)
local v600 = R.call(v345,v596)
R.call(v312,v596,"]")
v597 = R.assign(v597,R.list("index",v597,v600))
elseif R.bin("==",R.call(v305,v596),"?") then
R.call(v309,v596)
v597 = R.assign(v597,R.list("propagate",v597))
else
break
end
end
do return v597 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v295["parse_postfix"] = v348
v349 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v601 = R.patternArg(A,K,0,"ps")
local v602 = R.patternArg(A,K,1,"map_keys")
local v603 = R.patternArg(A,K,2,"vals")

do
while ((not v359) and (not R.call(v310,v601,"}"))) do
local v604 = R.call(v304,v601)
local v605 = R.get(v604,R.num("0"))
local v606 = R.get(v604,R.num("1"))
if R.bin("==",v605,"atom") then
R.call(v309,v601)
local v607 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v606,R.num("2"),R.call(P["len"],v606))
R.call(P["push_back"],v602,R.list("atom",v607))
if R.call(v310,v601,":") then
R.call(P["push_back"],v603,R.call(v345,v601))
else
R.call(P["push_back"],v603,R.list("var",v607))
end
elseif R.bin("==",v605,"str") then
R.call(v309,v601)
R.call(P["push_back"],v602,R.list("str",v606))
R.call(v312,v601,":")
R.call(P["push_back"],v603,R.call(v345,v601))
elseif R.bin("==",v606,"[") then
R.call(v309,v601)
local v608 = R.call(v345,v601)
R.call(v312,v601,"]")
R.call(v312,v601,":")
R.call(P["push_back"],v602,v608)
R.call(P["push_back"],v603,R.call(v345,v601))
elseif R.bin("==",v605,"name") then
R.call(v309,v601)
R.call(P["push_back"],v602,R.list("atom",v606))
R.call(v312,v601,":")
R.call(P["push_back"],v603,R.call(v345,v601))
else
R.call(v302,R.bin("+","bad map key ",v606))
break
end
if (not R.call(v310,v601,",")) then
R.call(v312,v601,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v295["parse_map_entries"] = v349
v350 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v609 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v306,v609),"nl") then
do return R.list(R.call(v322,v609),true) end
end
local v610 = R.call(v345,v609)
do return R.list(R.list(R.list("expr",v610)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v295["parse_branch_body"] = v350
v351 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v611 = R.patternArg(A,K,0,"ps")

do
R.call(v309,v611)
local v612 = R.list()
local v613 = R.call(v345,v611)
R.call(v312,v611,":")
local v614 = R.call(v350,v611)
R.call(P["push_back"],v612,R.list(v613,R.get(v614,R.num("0"))))
local v615 = R.get(v614,R.num("1"))
while R.bin("==",R.call(v305,v611),"elif") do
R.call(v309,v611)
local v616 = R.call(v345,v611)
R.call(v312,v611,":")
local v617 = R.call(v350,v611)
R.call(P["push_back"],v612,R.list(v616,R.get(v617,R.num("0"))))
v615 = R.assign(v615,R.get(v617,R.num("1")))
end
local v618 = R.list()
if R.bin("==",R.call(v305,v611),"else") then
R.call(v309,v611)
R.call(v312,v611,":")
local v619 = R.call(v350,v611)
v618 = R.assign(v618,R.get(v619,R.num("0")))
v615 = R.assign(v615,R.get(v619,R.num("1")))
end
if v615 then
R.set(v611,R.num("2"),true)
end
do return R.list("ifexpr",v612,v618) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v295["parse_if_expr"] = v351
v352 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v620 = R.patternArg(A,K,0,"ps")

do
R.call(v309,v620)
local v621 = R.list(R.call(v345,v620))
while R.call(v310,v620,",") do
R.call(P["push_back"],v621,R.call(v345,v620))
end
R.call(v312,v620,":")
R.call(v313,v620,"nl")
R.call(v313,v620,"indent")
local v622 = R.list()
while (((not v359) and R.bin("!=",R.call(v306,v620),"dedent")) and R.bin("!=",R.call(v306,v620),"eof")) do
if R.bin("==",R.call(v306,v620),"nl") then
R.call(v309,v620)
else
local v623 = R.call(v325,v620)
local v624 = R.list()
if R.call(v310,v620,"when") then
v624 = R.assign(v624,R.list(R.call(v345,v620)))
end
R.call(v312,v620,"=>")
local v625 = R.list()
if R.bin("==",R.call(v306,v620),"nl") then
v625 = R.assign(v625,R.call(v322,v620))
elseif (R.bin("==",R.call(v305,v620),"_") and R.bin("==",R.call(v307,v620),"")) then
R.call(v309,v620)
R.call(v313,v620,"nl")
else
local v626 = R.call(v345,v620)
v625 = R.assign(v625,R.list(R.list("expr",v626)))
R.call(v314,v620)
end
R.call(P["push_back"],v622,R.list(v623,v624,v625))
end
end
R.call(v313,v620,"dedent")
R.set(v620,R.num("2"),true)
do return R.list("matchexpr",v621,v622) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v295["parse_match_expr"] = v352
v353 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v627 = R.patternArg(A,K,0,"ps")
local v628 = R.patternArg(A,K,1,"kind")

do
R.call(v309,v627)
if R.bin("==",v628,"while") then
local v629 = R.call(v345,v627)
R.call(v312,v627,":")
local v630 = R.call(v322,v627)
R.set(v627,R.num("2"),true)
do return R.list("loopexpr","while",v629,R.list(),R.list(),v630) end
end
if (R.bin("==",v628,"for") or R.bin("==",v628,"efor")) then
local v631 = R.call(v325,v627)
R.call(v312,v627,"in")
local v632 = R.call(v345,v627)
R.call(v312,v627,":")
local v633 = R.call(v322,v627)
R.set(v627,R.num("2"),true)
do return R.list("loopexpr",v628,R.list("none"),v631,v632,v633) end
end
R.call(v312,v627,":")
local v634 = R.call(v322,v627)
R.set(v627,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v634) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v295["parse_loop_expr"] = v353
v354 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v635 = R.patternArg(A,K,0,"ps")

do
local v636 = R.list()
if v359 then
do return v636 end
end
if R.call(v310,v635,"}") then
do return v636 end
end
while true do
if v359 then
break
end
local v637 = R.call(v304,v635)
local v638 = R.get(v637,R.num("1"))
local v639 = R.list()
while ((R.bin("==",R.get(v637,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v638),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v638,R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v639,R.call(v340,v635))
if R.call(v310,v635,";") then
do local unused = R["None"] end
end
v637 = R.assign(v637,R.call(v304,v635))
v638 = R.assign(v638,R.get(v637,R.num("1")))
end
if R.bin(">",R.call(P["len"],v639),R.num("0")) then
if (R.bin("==",R.get(v637,R.num("0")),"name") and R.bin("==",R.call(v307,v635),":=")) then
R.call(v309,v635)
R.call(v309,v635)
R.call(P["push_back"],v636,R.list("decl",v638,R.list("decorate",v639,R.call(v345,v635))))
else
R.call(v302,"expected decorated declaration in closure")
end
elseif R.bin("==",R.get(v637,R.num("0")),"doc") then
R.call(v309,v635)
elseif R.bin("==",v638,"return") then
R.call(v309,v635)
if (R.bin("==",R.call(v305,v635),"}") or R.bin("==",R.call(v305,v635),";")) then
R.call(P["push_back"],v636,R.list("return",R.list("none")))
else
R.call(P["push_back"],v636,R.list("return",R.call(v345,v635)))
end
elseif R.bin("==",v638,"break") then
R.call(v309,v635)
if (R.bin("==",R.call(v305,v635),"}") or R.bin("==",R.call(v305,v635),";")) then
R.call(P["push_back"],v636,R.list("break"))
else
R.call(P["push_back"],v636,R.list("break_value",R.call(v345,v635)))
end
elseif (R.bin("==",R.get(v637,R.num("0")),"name") and R.bin("==",R.call(v307,v635),":=")) then
R.call(v309,v635)
R.call(v309,v635)
R.call(P["push_back"],v636,R.list("decl",v638,R.call(v345,v635)))
elseif R.call(v341,v635) then
local v640 = R.call(v345,v635)
R.call(v312,v635,"<-")
local v641 = R.call(v345,v635)
R.call(P["push_back"],v636,R.list("send",v640,v641))
else
local v642 = R.call(v345,v635)
if R.bin("==",R.call(v305,v635),"=") then
R.call(v309,v635)
R.call(P["push_back"],v636,R.list("assign",v642,R.call(v345,v635)))
else
R.call(P["push_back"],v636,R.list("expr",v642))
end
end
if R.call(v310,v635,"}") then
break
end
R.call(v312,v635,";")
if R.call(v310,v635,"}") then
break
end
end
do return v636 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v295["parse_closure_body"] = v354
v355 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v643 = R.patternArg(A,K,0,"ps")

do
if v359 then
do return R.list("none") end
end
local v644 = R.call(v304,v643)
local v645 = R.get(v644,R.num("0"))
local v646 = R.get(v644,R.num("1"))
if (((R.bin("==",v645,"nl") or R.bin("==",v645,"eof")) or R.bin("==",v645,"indent")) or R.bin("==",v645,"dedent")) then
R.call(v302,R.bin("+","unexpected token ",R.call(v311,v643)))
do return R.list("none") end
end
if (((R.bin("==",v645,"name") and R.bin("==",v646,"spawn")) and R.bin("!=",R.call(v307,v643),"(")) and R.bin("==",R.get(R.call(v308,v643,R.num("1")),R.num("0")),"name")) then
R.call(v309,v643)
local v647 = R.call(v348,v643)
local v648 = ""
if R.call(v310,v643,"as") then
local v649 = R.call(v304,v643)
if R.bin("!=",R.get(v649,R.num("0")),"atom") then
R.call(v302,"expected @name after actor as")
else
v648 = R.assign(v648,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v649,R.num("1")),R.num("2"),R.call(P["len"],R.get(v649,R.num("1")))))
R.call(v309,v643)
end
end
do return R.list("spawn",v647,v648) end
end
if R.bin("==",v646,"if") then
do return R.call(v351,v643) end
end
if R.bin("==",v646,"match") then
do return R.call(v352,v643) end
end
if (((R.bin("==",v646,"loop") or R.bin("==",v646,"while")) or R.bin("==",v646,"for")) or R.bin("==",v646,"efor")) then
do return R.call(v353,v643,v646) end
end
if R.bin("==",v646,"{") then
R.call(v309,v643)
local v650 = R.list()
local v651 = R.list()
R.call(v349,v643,v650,v651)
do return R.list("maplit","",v650,v651) end
end
if ((R.bin("==",v645,"name") and R.bin("==",R.call(v307,v643),"%")) and R.bin("==",R.get(R.call(v308,v643,R.num("2")),R.num("1")),"{")) then
R.call(v309,v643)
R.call(v309,v643)
R.call(v309,v643)
local v652 = R.list()
local v653 = R.list()
R.call(v349,v643,v652,v653)
do return R.list("maplit",v646,v652,v653) end
end
if R.bin("==",v646,"(") then
R.call(v309,v643)
if R.call(v310,v643,")") then
do return R.list("tuple",R.list()) end
end
local v654 = R.call(v345,v643)
if R.call(v310,v643,")") then
do return v654 end
end
R.call(v312,v643,",")
local v655 = R.list(v654)
while true do
if R.call(v310,v643,")") then
break
end
R.call(P["push_back"],v655,R.call(v345,v643))
if R.call(v310,v643,",") then
if R.call(v310,v643,")") then
break
end
else
R.call(v312,v643,")")
break
end
end
do return R.list("tuple",v655) end
end
if R.bin("==",v646,"[") then
R.call(v309,v643)
local v656 = R.list()
if (not R.call(v310,v643,"]")) then
while true do
R.call(P["push_back"],v656,R.call(v345,v643))
if R.call(v310,v643,",") then
if R.call(v310,v643,"]") then
break
end
else
R.call(v312,v643,"]")
break
end
end
end
do return R.list("list",v656) end
end
if (R.bin("==",v646,"|") or R.bin("==",v646,"||")) then
R.call(v309,v643)
local v657 = R.list()
local v658 = R.list()
local v659 = R.list()
if R.bin("==",v646,"|") then
local v660 = R.call(v331,v643)
v657 = R.assign(v657,R.get(v660,R.num("0")))
v658 = R.assign(v658,R.get(v660,R.num("1")))
v659 = R.assign(v659,R.get(v660,R.num("2")))
end
while R.bin("==",R.call(v306,v643),"nl") do
R.call(v309,v643)
end
R.call(v312,v643,"{")
local v661 = R.call(v354,v643)
do return R.list("closure",v657,v661,v658,v659) end
end
R.call(v309,v643)
if R.bin("==",v645,"num") then
do return R.list("num",v646) end
end
if R.bin("==",v645,"str") then
do return R.list("str",v646) end
end
if (R.bin("==",v646,"true") or R.bin("==",v646,"false")) then
do return R.list("bool",v646) end
end
if R.bin("==",v646,"None") then
do return R.list("none") end
end
if R.bin("==",v645,"atom") then
local v662 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v646,R.num("2"),R.call(P["len"],v646))
if R.bin("==",R.call(v305,v643),"(") then
R.call(v309,v643)
local v663 = R.call(v339,v643)
do return R.list("tag",v662,v663) end
end
do return R.list("atom",v662) end
end
if R.bin("==",v645,"name") then
do return R.list("var",v646) end
end
R.call(v302,R.bin("+","unexpected token ",R.call(v311,v643)))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v295["parse_primary"] = v355
end
local v664 = {__module=true}
do
local v665 = ""
local v666 = false
local v667
v667 = R.fn("set_lex_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v668 = R.patternArg(A,K,0,"name")

do
v665 = R.assign(v665,v668)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_lex_file") end)
v664["set_lex_file"] = v667
local v669
v669 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v670 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v670,R.num("65")) and R.bin("<=",v670,R.num("90"))) or (R.bin(">=",v670,R.num("97")) and R.bin("<=",v670,R.num("122")))) or R.bin("==",v670,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v664["is_letter"] = v669
local v671
v671 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v672 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v672,R.num("48")) and R.bin("<=",v672,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v664["is_digit"] = v671
local v673
v673 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v674 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v674,R.num("32")) or R.bin("==",v674,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v664["is_space"] = v673
local v675
v675 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v676 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v676,R.num("10")) or R.bin("==",v676,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v664["is_newline"] = v675
local v677
v677 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v678 = R.patternArg(A,K,0,"src")
local v679 = R.patternArg(A,K,1,"i")
local v680 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v679,v680) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v678,v679),R.num("13"))) and R.bin("<=",R.bin("+",v679,R.num("1")),v680)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v678,R.bin("+",v679,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v664["newline_len"] = v677
local v681
v681 = R.fn("lex_line_starts",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v682 = R.patternArg(A,K,0,"src")

do
local v683 = R.list(R.num("1"))
local v684 = R.num("1")
local v685 = R.call(P["len"],v682)
while R.bin("<=",v684,v685) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v682,v684),R.num("10")) then
R.call(P["push_back"],v683,R.bin("+",v684,R.num("1")))
end
v684 = R.assign(v684,R.bin("+",v684,R.num("1")))
end
do return v683 end

end
return R.None
end end
error("no matching clause for lex_line_starts") end)
v664["lex_line_starts"] = v681
local v686
v686 = R.fn("lex_line_col",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","pos"},false,false) then
local v687 = R.patternArg(A,K,0,"st")
local v688 = R.patternArg(A,K,1,"pos")

do
local v689 = R.get(v687,R.num("7"))
local v690 = R.num("0")
local v691 = R.bin("-",R.call(P["len"],v689),R.num("1"))
while R.bin("<",v690,v691) do
local v692 = R.bin("/",R.bin("+",R.bin("+",v690,v691),R.num("1")),R.num("2"))
v692 = R.assign(v692,R.bin("-",v692,R.bin("%",v692,R.num("1"))))
if R.bin("<=",R.get(v689,v692),v688) then
v690 = R.assign(v690,v692)
else
v691 = R.assign(v691,R.bin("-",v692,R.num("1")))
end
end
do return R.list(R.bin("+",v690,R.num("1")),R.bin("+",R.bin("-",v688,R.get(v689,v690)),R.num("1"))) end

end
return R.None
end end
error("no matching clause for lex_line_col") end)
v664["lex_line_col"] = v686
local v693
v693 = R.fn("push_token",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","kind","text","pos"},false,false) then
local v694 = R.patternArg(A,K,0,"st")
local v695 = R.patternArg(A,K,1,"kind")
local v696 = R.patternArg(A,K,2,"text")
local v697 = R.patternArg(A,K,3,"pos")

do
local v698 = R.call(v686,v694,v697)
R.call(P["push_back"],R.get(v694,R.num("5")),R.list(v695,v696,R.get(v698,R.num("0")),R.get(v698,R.num("1"))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for push_token") end)
v664["push_token"] = v693
local v699
v699 = R.fn("lex_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","pos","msg"},false,false) then
local v700 = R.patternArg(A,K,0,"src")
local v701 = R.patternArg(A,K,1,"pos")
local v702 = R.patternArg(A,K,2,"msg")

do
local v703 = R.num("1")
local v704 = R.num("1")
local v705 = R.num("1")
while (R.bin("<",v705,v701) and R.bin("<=",v705,R.call(P["len"],v700))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v700,v705),R.num("10")) then
v703 = R.assign(v703,R.bin("+",v703,R.num("1")))
v704 = R.assign(v704,R.num("1"))
else
v704 = R.assign(v704,R.bin("+",v704,R.num("1")))
end
v705 = R.assign(v705,R.bin("+",v705,R.num("1")))
end
R.call(v295["add_diagnostic"],v665,v703,v704,v702)
v666 = R.assign(v666,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for lex_fail") end)
v664["lex_fail"] = v699
local v706
v706 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v707 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v707,R.num("3"))) or R.bin("!=",R.get(v707,R.num("4")),R.num("0"))) then
do return true end
end
local v708 = R.get(v707,R.num("0"))
local v709 = R.get(v707,R.num("2"))
local v710 = R.get(v707,R.num("1"))
local v711 = R.num("0")
while (R.bin("<=",v710,v709) and R.call(v673,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v708,v710))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v708,v710),R.num("9")) then
v711 = R.assign(v711,R.bin("+",v711,R.num("4")))
else
v711 = R.assign(v711,R.bin("+",v711,R.num("1")))
end
v710 = R.assign(v710,R.bin("+",v710,R.num("1")))
end
if R.bin(">",v710,v709) then
R.set(v707,R.num("1"),v710)
do return false end
end
local v712 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v708,v710)
if R.call(v675,v712) then
v710 = R.assign(v710,R.bin("+",v710,R.call(v677,v708,v710,v709)))
R.set(v707,R.num("1"),v710)
do return false end
end
if ((R.bin("==",v712,R.num("47")) and R.bin("<=",R.bin("+",v710,R.num("1")),v709)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v708,R.bin("+",v710,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v710,v709) and (not R.call(v675,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v708,v710)))) do
v710 = R.assign(v710,R.bin("+",v710,R.num("1")))
end
R.set(v707,R.num("1"),v710)
do return false end
end
local v713 = R.get(v707,R.num("6"))
local v714 = R.get(v713,R.bin("-",R.call(P["len"],v713),R.num("1")))
if R.bin(">",v711,v714) then
local v715 = R.get(v707,R.num("5"))
local v716 = R.bin("-",R.call(P["len"],v715),R.num("1"))
while (R.bin(">=",v716,R.num("0")) and R.bin("==",R.get(R.get(v715,v716),R.num("0")),"nl")) do
v716 = R.assign(v716,R.bin("-",v716,R.num("1")))
end
if (R.bin(">=",v716,R.num("0")) and (R.bin("==",R.get(R.get(v715,v716),R.num("1")),"|") or R.bin("==",R.get(R.get(v715,v716),R.num("1")),"||"))) then
R.set(v707,R.num("1"),v710)
R.set(v707,R.num("3"),false)
do return true end
end
R.call(P["push_back"],v713,v711)
R.call(v693,v707,"indent","",v710)
elseif R.bin("<",v711,v714) then
while (R.bin(">",R.call(P["len"],v713),R.num("1")) and R.bin("<",v711,R.get(v713,R.bin("-",R.call(P["len"],v713),R.num("1"))))) do
R.call(P["remove"],v713,R.bin("-",R.call(P["len"],v713),R.num("1")))
R.call(v693,v707,"dedent","",v710)
end
end
R.set(v707,R.num("1"),v710)
R.set(v707,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v664["lex_at_line_start"] = v706
local v717
v717 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v718 = R.patternArg(A,K,0,"st")

do
local v719 = R.get(v718,R.num("0"))
local v720 = R.get(v718,R.num("2"))
local v721 = R.get(v718,R.num("1"))
local v722 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v721)
if R.call(v673,v722) then
R.set(v718,R.num("1"),R.bin("+",v721,R.num("1")))
do return R["None"] end
end
if R.call(v675,v722) then
if R.bin("==",R.get(v718,R.num("4")),R.num("0")) then
R.call(v693,v718,"nl","\n",v721)
R.set(v718,R.num("3"),true)
end
R.set(v718,R.num("1"),R.bin("+",v721,R.call(v677,v719,v721,v720)))
do return R["None"] end
end
if ((R.bin("==",v722,R.num("47")) and R.bin("<=",R.bin("+",v721,R.num("1")),v720)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("1"))),R.num("47"))) then
local v723 = v721
while (R.bin("<=",v723,v720) and (not R.call(v675,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v723)))) do
v723 = R.assign(v723,R.bin("+",v723,R.num("1")))
end
R.set(v718,R.num("1"),v723)
do return R["None"] end
end
if ((R.bin("==",v722,R.num("47")) and R.bin("<=",R.bin("+",v721,R.num("1")),v720)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("1"))),R.num("42"))) then
local v724 = R.bin("+",v721,R.num("2"))
while (R.bin("<=",R.bin("+",v724,R.num("1")),v720) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v724),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v724,R.num("1"))),R.num("47"))))) do
v724 = R.assign(v724,R.bin("+",v724,R.num("1")))
end
if R.bin(">",R.bin("+",v724,R.num("1")),v720) then
R.call(v699,v719,v721,"unterminated block comment")
do return R["None"] end
end
R.set(v718,R.num("1"),R.bin("+",v724,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v722,R.num("40")) and R.bin("<=",R.bin("+",v721,R.num("2")),v720)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("2"))),R.num("13")))) then
local v725 = R.bin("+",v721,R.num("2"))
while (R.bin("<=",R.bin("+",v725,R.num("1")),v720) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v725),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v725,R.num("1"))),R.num("41"))))) do
v725 = R.assign(v725,R.bin("+",v725,R.num("1")))
end
if R.bin(">",R.bin("+",v725,R.num("1")),v720) then
R.call(v699,v719,v721,"unterminated doc comment")
do return R["None"] end
end
R.call(v693,v718,"doc",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,R.bin("+",v721,R.num("2")),R.bin("-",v725,R.num("1"))),v721)
R.set(v718,R.num("1"),R.bin("+",v725,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v722,R.num("34")) and R.bin("<=",R.bin("+",v721,R.num("2")),v720)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("2"))),R.num("34"))) then
local v726 = R.bin("+",v721,R.num("3"))
local v727 = false
while R.bin("<=",R.bin("+",v726,R.num("2")),v720) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v726),R.num("92")) then
v726 = R.assign(v726,R.bin("+",v726,R.num("2")))
elseif ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v726),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v726,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v726,R.num("2"))),R.num("34"))) then
v726 = R.assign(v726,R.bin("+",v726,R.num("3")))
v727 = R.assign(v727,true)
break
else
v726 = R.assign(v726,R.bin("+",v726,R.num("1")))
end
end
if (not v727) then
R.call(v699,v719,v721,"unterminated multiline string")
do return R["None"] end
end
R.call(v693,v718,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("-",v726,R.num("1"))),v721)
R.set(v718,R.num("1"),v726)
do return R["None"] end
end
if R.bin("==",v722,R.num("34")) then
local v728 = R.bin("+",v721,R.num("1"))
local v729 = false
while R.bin("<=",v728,v720) do
local v730 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v728)
if R.bin("==",v730,R.num("92")) then
v728 = R.assign(v728,R.bin("+",v728,R.num("2")))
elseif R.bin("==",v730,R.num("34")) then
v728 = R.assign(v728,R.bin("+",v728,R.num("1")))
v729 = R.assign(v729,true)
break
else
v728 = R.assign(v728,R.bin("+",v728,R.num("1")))
end
end
if (not v729) then
R.call(v699,v719,v721,"unterminated string")
do return R["None"] end
end
R.call(v693,v718,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("-",v728,R.num("1"))),v721)
R.set(v718,R.num("1"),v728)
do return R["None"] end
end
if R.bin("==",v722,R.num("96")) then
local v731 = R.bin("+",v721,R.num("1"))
while (R.bin("<=",v731,v720) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v731),R.num("96"))) do
v731 = R.assign(v731,R.bin("+",v731,R.num("1")))
end
if R.bin(">",v731,v720) then
R.call(v699,v719,v721,"unterminated raw string")
do return R["None"] end
end
v731 = R.assign(v731,R.bin("+",v731,R.num("1")))
R.call(v693,v718,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("-",v731,R.num("1"))),v721)
R.set(v718,R.num("1"),v731)
do return R["None"] end
end
if R.call(v671,v722) then
local v732 = v721
while (R.bin("<=",v732,v720) and R.call(v671,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v732))) do
v732 = R.assign(v732,R.bin("+",v732,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v732,R.num("1")),v720) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v732),R.num("46"))) and R.call(v671,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v732,R.num("1"))))) then
v732 = R.assign(v732,R.bin("+",v732,R.num("1")))
while (R.bin("<=",v732,v720) and R.call(v671,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v732))) do
v732 = R.assign(v732,R.bin("+",v732,R.num("1")))
end
end
if (R.bin("<=",v732,v720) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v732),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v732),R.num("69")))) then
local v733 = R.bin("+",v732,R.num("1"))
if (R.bin("<=",v733,v720) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v733),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v733),R.num("45")))) then
v733 = R.assign(v733,R.bin("+",v733,R.num("1")))
end
if (R.bin("<=",v733,v720) and R.call(v671,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v733))) then
v732 = R.assign(v732,v733)
while (R.bin("<=",v732,v720) and R.call(v671,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v732))) do
v732 = R.assign(v732,R.bin("+",v732,R.num("1")))
end
end
end
R.call(v693,v718,"num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("-",v732,R.num("1"))),v721)
R.set(v718,R.num("1"),v732)
do return R["None"] end
end
if ((R.bin("==",v722,R.num("64")) and R.bin("<=",R.bin("+",v721,R.num("1")),v720)) and R.call(v669,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("1"))))) then
local v734 = R.bin("+",v721,R.num("1"))
while (R.bin("<=",v734,v720) and (R.call(v669,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v734)) or R.call(v671,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v734)))) do
v734 = R.assign(v734,R.bin("+",v734,R.num("1")))
end
R.call(v693,v718,"atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("-",v734,R.num("1"))),v721)
R.set(v718,R.num("1"),v734)
do return R["None"] end
end
if ((R.bin("==",v722,R.num("36")) and R.bin("<=",R.bin("+",v721,R.num("1")),v720)) and R.call(v669,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,R.bin("+",v721,R.num("1"))))) then
local v735 = R.bin("+",v721,R.num("1"))
while (R.bin("<=",v735,v720) and (R.call(v669,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v735)) or R.call(v671,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v735)))) do
v735 = R.assign(v735,R.bin("+",v735,R.num("1")))
end
R.call(v693,v718,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("-",v735,R.num("1"))),v721)
R.set(v718,R.num("1"),v735)
do return R["None"] end
end
if R.call(v669,v722) then
local v736 = v721
while (R.bin("<=",v736,v720) and (R.call(v669,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v736)) or R.call(v671,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v719,v736)))) do
v736 = R.assign(v736,R.bin("+",v736,R.num("1")))
end
R.call(v693,v718,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("-",v736,R.num("1"))),v721)
R.set(v718,R.num("1"),v736)
do return R["None"] end
end
local v737 = ""
if R.bin("<=",R.bin("+",v721,R.num("2")),v720) then
v737 = R.assign(v737,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("+",v721,R.num("2"))))
end
if R.bin("==",v737,"...") then
R.call(v693,v718,"op",v737,v721)
R.set(v718,R.num("1"),R.bin("+",v721,R.num("3")))
do return R["None"] end
end
local v738 = ""
if R.bin("<=",R.bin("+",v721,R.num("1")),v720) then
v738 = R.assign(v738,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,R.bin("+",v721,R.num("1"))))
end
if ((((((((((((((R.bin("==",v738,":=") or R.bin("==",v738,"=>")) or R.bin("==",v738,"==")) or R.bin("==",v738,"!=")) or R.bin("==",v738,">=")) or R.bin("==",v738,"<=")) or R.bin("==",v738,"&&")) or R.bin("==",v738,"||")) or R.bin("==",v738,"->")) or R.bin("==",v738,"<-")) or R.bin("==",v738,"..")) or R.bin("==",v738,"**")) or R.bin("==",v738,"<>")) or R.bin("==",v738,"::")) or R.bin("==",v738,"\\\\")) then
R.call(v693,v718,"op",v738,v721)
R.set(v718,R.num("1"),R.bin("+",v721,R.num("2")))
do return R["None"] end
end
local v739 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v719,v721,v721)
if ((R.bin("==",v739,"(") or R.bin("==",v739,"[")) or R.bin("==",v739,"{")) then
R.set(v718,R.num("4"),R.bin("+",R.get(v718,R.num("4")),R.num("1")))
elseif ((R.bin("==",v739,")") or R.bin("==",v739,"]")) or R.bin("==",v739,"}")) then
R.set(v718,R.num("4"),R.bin("-",R.get(v718,R.num("4")),R.num("1")))
end
R.call(v693,v718,"op",v739,v721)
R.set(v718,R.num("1"),R.bin("+",v721,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v664["scan_one"] = v717
local v740
v740 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v741 = R.patternArg(A,K,0,"src")

do
v666 = R.assign(v666,false)
v741 = R.assign(v741,R.call(v25["expand_macros"],v741))
local v742 = R.list(v741,R.num("1"),R.call(P["len"],v741),true,R.num("0"),R.list(),R.list(R.num("0")),R.call(v681,v741))
while (R.bin("<=",R.get(v742,R.num("1")),R.get(v742,R.num("2"))) and (not v666)) do
local v743 = R.call(v706,v742)
if ((v743 and R.bin("<=",R.get(v742,R.num("1")),R.get(v742,R.num("2")))) and (not v666)) then
R.call(v717,v742)
end
end
if v666 then
do return R.list(R.list("eof","",R.num("1"),R.num("1"))) end
end
local v744 = R.get(v742,R.num("5"))
if (R.bin("==",R.call(P["len"],v744),R.num("0")) or R.bin("!=",R.get(R.get(v744,R.bin("-",R.call(P["len"],v744),R.num("1"))),R.num("0")),"nl")) then
R.call(v693,v742,"nl","\n",R.bin("+",R.get(v742,R.num("2")),R.num("1")))
end
local v745 = R.get(v742,R.num("6"))
while R.bin(">",R.call(P["len"],v745),R.num("1")) do
R.call(P["remove"],v745,R.bin("-",R.call(P["len"],v745),R.num("1")))
R.call(v693,v742,"dedent","",R.bin("+",R.get(v742,R.num("2")),R.num("1")))
end
R.call(v693,v742,"eof","",R.bin("+",R.get(v742,R.num("2")),R.num("1")))
do return v744 end

end
return R.None
end end
error("no matching clause for lex") end)
v664["lex"] = v740
end
local v746 = {__module=true}
do
local v747
local v748
local v749
local v750
local v751
local v752
local v753
local v754
local v755
v747 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v756 = R.patternArg(A,K,0,"root")
local v757 = R.patternArg(A,K,1,"ctx")

do
for v758 in R.iter(R.get(v757,R.num("3"))) do
if true then
local v759 = v758

if R.bin("==",R.get(v759,R.num("0")),v756) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v746["module_loaded"] = v747
v748 = R.fn("module_loading",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v760 = R.patternArg(A,K,0,"root")
local v761 = R.patternArg(A,K,1,"ctx")

do
for v762 in R.iter(R.get(v761,R.num("13"))) do
if true then
local v763 = v762

if R.bin("==",v763,v760) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loading") end)
v746["module_loading"] = v748
v749 = R.fn("read_module_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir"},false,false) then
local v764 = R.patternArg(A,K,0,"root")
local v765 = R.patternArg(A,K,1,"dir")

do
local v766 = R.bin("+",R.bin("+",R.bin("+",v765,"/"),v764),".simp")
local v767 = R.call(P["read_file"],v766)
if (not R.call(P["is_err"],v767)) then
do return R.list(R.call(P["unwrap"],v767),v766) end
end
local v768 = R.bin("+",R.bin("+",R.bin("+",v765,"/"),v764),"/mod.simp")
local v769 = R.call(P["read_file"],v768)
if R.call(P["is_err"],v769) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","missing module ",v764),": "),R.call(R["str"],R.call(P["unwrap_err"],v769))))
end
do return R.list(R.call(P["unwrap"],v769),v768) end

end
return R.None
end end
error("no matching clause for read_module_source") end)
v746["read_module_source"] = v749
v750 = R.fn("collect_inline_mods",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v770 = R.patternArg(A,K,0,"stmts")
local v771 = R.patternArg(A,K,1,"out")

do
for v772 in R.iter(v770) do
if true then
local v773 = v772

if R.bin("==",R.get(v773,R.num("0")),"mod") then
R.call(P["push_back"],v771,R.get(v773,R.num("1")))
R.call(v750,R.get(v773,R.num("2")),v771)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_inline_mods") end)
v746["collect_inline_mods"] = v750
v751 = R.fn("name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v774 = R.patternArg(A,K,0,"items")
local v775 = R.patternArg(A,K,1,"want")

do
for v776 in R.iter(v774) do
if true then
local v777 = v776

if R.bin("==",v777,v775) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for name_in_list") end)
v746["name_in_list"] = v751
v752 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v778 = R.patternArg(A,K,0,"root")
local v779 = R.patternArg(A,K,1,"dir")
local v780 = R.patternArg(A,K,2,"ctx")

do
if R.call(v747,v778,v780) then
do return R["None"] end
end
if R.call(v748,v778,v780) then
R.call(v295["fail"],R.bin("+","import cycle at module ",v778))
end
R.call(P["push_back"],R.get(v780,R.num("13")),v778)
local v781 = R.call(v749,v778,v779)
local v782 = R.get(v781,R.num("0"))
R.call(v664["set_lex_file"],R.get(v781,R.num("1")))
R.call(v295["set_source_file"],R.get(v781,R.num("1")))
local v783 = R.call(v664["lex"],v782)
local v784 = R.list(v783,R.num("0"),false,R.list())
local v785 = R.call(v295["parse_program"],v784)
R.call(v755,v785,v779,v780)
R.call(P["remove"],R.get(v780,R.num("13")),R.bin("-",R.call(P["len"],R.get(v780,R.num("13"))),R.num("1")))
R.call(P["push_back"],R.get(v780,R.num("3")),R.list(v778,v785,v782))
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v746["load_module"] = v752
v753 = R.fn("package_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v786 = R.patternArg(A,K,0,"root")
local v787 = R.patternArg(A,K,1,"ctx")

do
if R.bin("<=",R.call(P["len"],v787),R.num("14")) then
do return false end
end
do return R.call(v751,R.get(v787,R.num("14")),v786) end

end
return R.None
end end
error("no matching clause for package_root") end)
v746["package_root"] = v753
v754 = R.fn("resolve_uses_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx","inline_names"},false,false) then
local v788 = R.patternArg(A,K,0,"stmts")
local v789 = R.patternArg(A,K,1,"dir")
local v790 = R.patternArg(A,K,2,"ctx")
local v791 = R.patternArg(A,K,3,"inline_names")

do
for v792 in R.iter(v788) do
if true then
local v793 = v792

if R.bin("==",R.get(v793,R.num("0")),"use") then
local v794 = R.get(v793,R.num("1"))
if R.bin(">",R.call(P["len"],v794),R.num("0")) then
local v795 = R.get(R.get(v794,R.num("0")),R.num("1"))
if ((R.bin("!=",v795,"FunTools") and (not R.call(v751,v791,v795))) and (not R.call(v753,v795,v790))) then
R.call(v752,v795,v789,v790)
end
end
elseif R.bin("==",R.get(v793,R.num("0")),"mod") then
R.call(v754,R.get(v793,R.num("2")),v789,v790,v791)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses_with") end)
v746["resolve_uses_with"] = v754
v755 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v796 = R.patternArg(A,K,0,"stmts")
local v797 = R.patternArg(A,K,1,"dir")
local v798 = R.patternArg(A,K,2,"ctx")

do
local v799 = R.list()
R.call(v750,v796,v799)
R.call(v754,v796,v797,v798,v799)
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v746["resolve_uses"] = v755
end
local v800 = {__module=true}
do
local v801
local v802
local v803
local v804
local v805
local v806
local v807
local v808
local v809
local v810
local v811
local v812
local v813
local v814
local v815
local v816
local v817
local v818
local v819
v801 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v820 = R.patternArg(A,K,0,"items")
local v821 = R.patternArg(A,K,1,"want")

do
for v822 in R.iter(v820) do
if true then
local v823 = v822

if R.bin("==",v823,v821) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v800["in_type_list"] = v801
v802 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v824 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v824),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v824,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v800["type_starts_quote"] = v802
v803 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v825 = R.patternArg(A,K,0,"items")
local v826 = R.patternArg(A,K,1,"start")
local v827 = R.patternArg(A,K,2,"stop")

do
local v828 = R.list()
local v829 = v826
while (R.bin("<",v829,v827) and R.bin("<",v829,R.call(P["len"],v825))) do
R.call(P["push_back"],v828,R.get(v825,v829))
v829 = R.assign(v829,R.bin("+",v829,R.num("1")))
end
do return v828 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v800["type_text_slice"] = v803
v804 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v830 = R.patternArg(A,K,0,"tokens")

do
local v831 = R.list()
local v832 = R.num("0")
while R.bin("<",v832,R.call(P["len"],v830)) do
local v833 = R.get(v830,v832)
if ((R.bin("==",v833,"'") and R.bin("<",R.bin("+",v832,R.num("1")),R.call(P["len"],v830))) and R.bin("!=",R.get(v830,R.bin("+",v832,R.num("1"))),"(")) then
R.call(P["push_back"],v831,R.bin("+","'",R.get(v830,R.bin("+",v832,R.num("1")))))
v832 = R.assign(v832,R.bin("+",v832,R.num("2")))
else
R.call(P["push_back"],v831,v833)
v832 = R.assign(v832,R.bin("+",v832,R.num("1")))
end
end
do return v831 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v800["normalize_type_tokens"] = v804
v805 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v834 = R.patternArg(A,K,0,"aliases")
local v835 = R.patternArg(A,K,1,"name")

do
for v836 in R.iter(v834) do
if true then
local v837 = v836

if R.bin("==",R.get(v837,R.num("0")),v835) then
do return v837 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v800["find_type_alias"] = v805
v806 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v838 = R.patternArg(A,K,0,"params")
local v839 = R.patternArg(A,K,1,"tok")

do
local v840 = R.num("0")
while R.bin("<",v840,R.call(P["len"],v838)) do
if R.bin("==",R.get(v838,v840),v839) then
do return v840 end
end
v840 = R.assign(v840,R.bin("+",v840,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v800["alias_param_index"] = v806
v807 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v841 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v841),R.num("0")) then
do return R.list() end
end
local v842 = false
local v843 = R.num("0")
for v844 in R.iter(v841) do
if true then
local v845 = v844

if (R.bin("==",v845,"(") or R.bin("==",v845,"[")) then
v843 = R.assign(v843,R.bin("+",v843,R.num("1")))
elseif (R.bin("==",v845,")") or R.bin("==",v845,"]")) then
v843 = R.assign(v843,R.bin("-",v843,R.num("1")))
elseif (R.bin("==",v845,"|") and R.bin("==",v843,R.num("0"))) then
v842 = R.assign(v842,true)
end
end end
if (v842 or R.bin("==",R.get(v841,R.num("0")),"(")) then
local v846 = R.list("'","(")
for v847 in R.iter(v841) do
if true then
local v848 = v847

R.call(P["push_back"],v846,v848)
end end
R.call(P["push_back"],v846,")")
do return v846 end
end
if R.call(v802,R.get(v841,R.num("0"))) then
do return v841 end
end
local v849 = R.list(R.bin("+","'",R.get(v841,R.num("0"))))
local v850 = R.num("1")
while R.bin("<",v850,R.call(P["len"],v841)) do
R.call(P["push_back"],v849,R.get(v841,v850))
v850 = R.assign(v850,R.bin("+",v850,R.num("1")))
end
do return v849 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v800["type_quote_arg"] = v807
v808 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v851 = R.patternArg(A,K,0,"tokens")
local v852 = R.patternArg(A,K,1,"open_at")

do
local v853 = R.num("0")
local v854 = v852
while R.bin("<",v854,R.call(P["len"],v851)) do
if R.bin("==",R.get(v851,v854),"(") then
v853 = R.assign(v853,R.bin("+",v853,R.num("1")))
elseif R.bin("==",R.get(v851,v854),")") then
v853 = R.assign(v853,R.bin("-",v853,R.num("1")))
if R.bin("==",v853,R.num("0")) then
do return v854 end
end
end
v854 = R.assign(v854,R.bin("+",v854,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v851),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v800["type_group_end"] = v808
v809 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v855 = R.patternArg(A,K,0,"tokens")
local v856 = R.patternArg(A,K,1,"aliases")
local v857 = R.patternArg(A,K,2,"vars")
local v858 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v858,R.num("32")) or R.bin("==",R.call(P["len"],v856),R.num("0"))) then
do return v855 end
end
local v859 = R.list()
local v860 = R.num("0")
while R.bin("<",v860,R.call(P["len"],v855)) do
local v861 = R.get(v855,v860)
if ((R.bin("==",v861,"'") and R.bin("<",R.bin("+",v860,R.num("1")),R.call(P["len"],v855))) and R.bin("==",R.get(v855,R.bin("+",v860,R.num("1"))),"(")) then
local v862 = R.call(v808,v855,R.bin("+",v860,R.num("1")))
local v863 = R.call(v803,v855,R.bin("+",v860,R.num("2")),v862)
R.call(P["push_back"],v859,"'")
R.call(P["push_back"],v859,"(")
for v864 in R.iter(R.call(v809,v863,v856,v857,R.bin("+",v858,R.num("1")))) do
if true then
local v865 = v864

R.call(P["push_back"],v859,v865)
end end
R.call(P["push_back"],v859,")")
v860 = R.assign(v860,R.bin("+",v862,R.num("1")))
elseif (R.call(v802,v861) and R.bin(">",R.call(P["len"],v861),R.num("1"))) then
local v866 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v861,R.num("2"),R.call(P["len"],v861))
local v867 = R.list()
if (not R.call(v801,v857,v866)) then
v867 = R.assign(v867,R.call(v805,v856,v866))
end
if (R.bin(">",R.call(P["len"],v867),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v867,R.num("1"))),R.num("0"))) then
local v868 = R.call(v809,R.get(v867,R.num("2")),v856,v857,R.bin("+",v858,R.num("1")))
for v869 in R.iter(R.call(v807,v868)) do
if true then
local v870 = v869

R.call(P["push_back"],v859,v870)
end end
v860 = R.assign(v860,R.bin("+",v860,R.num("1")))
else
R.call(P["push_back"],v859,v861)
v860 = R.assign(v860,R.bin("+",v860,R.num("1")))
end
else
local v871 = R.call(v805,v856,v861)
if R.bin("==",R.call(P["len"],v871),R.num("0")) then
R.call(P["push_back"],v859,v861)
v860 = R.assign(v860,R.bin("+",v860,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v871,R.num("1"))),R.num("0")) then
for v872 in R.iter(R.call(v809,R.get(v871,R.num("2")),v856,v857,R.bin("+",v858,R.num("1")))) do
if true then
local v873 = v872

R.call(P["push_back"],v859,v873)
end end
v860 = R.assign(v860,R.bin("+",v860,R.num("1")))
else
local v874 = R.call(P["len"],R.get(v871,R.num("1")))
local v875 = R.list()
local v876 = R.bin("+",v860,R.num("1"))
while (R.bin("<",R.call(P["len"],v875),v874) and R.bin("<",v876,R.call(P["len"],v855))) do
if ((R.bin("==",R.get(v855,v876),"'") and R.bin("<",R.bin("+",v876,R.num("1")),R.call(P["len"],v855))) and R.bin("==",R.get(v855,R.bin("+",v876,R.num("1"))),"(")) then
local v877 = R.call(v808,v855,R.bin("+",v876,R.num("1")))
R.call(P["push_back"],v875,R.call(v803,v855,v876,R.bin("+",v877,R.num("1"))))
v876 = R.assign(v876,R.bin("+",v877,R.num("1")))
else
R.call(P["push_back"],v875,R.list(R.get(v855,v876)))
v876 = R.assign(v876,R.bin("+",v876,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v875),v874) then
local v878 = R.list()
for v879 in R.iter(R.get(v871,R.num("2"))) do
if true then
local v880 = v879

local v881 = R.call(v806,R.get(v871,R.num("1")),v880)
if R.bin(">=",v881,R.num("0")) then
for v882 in R.iter(R.call(v809,R.get(v875,v881),v856,v857,R.bin("+",v858,R.num("1")))) do
if true then
local v883 = v882

R.call(P["push_back"],v878,v883)
end end
else
R.call(P["push_back"],v878,v880)
end
end end
for v884 in R.iter(R.call(v809,v878,v856,v857,R.bin("+",v858,R.num("1")))) do
if true then
local v885 = v884

R.call(P["push_back"],v859,v885)
end end
v860 = R.assign(v860,v876)
else
R.call(P["push_back"],v859,v861)
v860 = R.assign(v860,R.bin("+",v860,R.num("1")))
end
end
end
end
do return v859 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v800["expand_type_tokens"] = v809
v810 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v886 = R.patternArg(A,K,0,"ts")

do
local v887 = R.get(v886,R.num("0"))
local v888 = R.get(v886,R.num("1"))
if R.bin("<",v888,R.call(P["len"],v887)) then
do return R.get(v887,v888) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v800["ts_peek"] = v810
v811 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v889 = R.patternArg(A,K,0,"ts")

do
local v890 = R.call(v810,v889)
R.set(v889,R.num("1"),R.bin("+",R.get(v889,R.num("1")),R.num("1")))
do return v890 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v800["ts_next"] = v811
v812 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v891 = R.patternArg(A,K,0,"ts")

do
local v892 = R.list(R.call(v813,v891,R.call(v811,v891)))
while R.bin("==",R.call(v810,v891),"|") do
R.call(v811,v891)
R.call(P["push_back"],v892,R.call(v813,v891,R.call(v811,v891)))
end
if R.bin("==",R.call(P["len"],v892),R.num("1")) then
do return R.get(v892,R.num("0")) end
end
do return R.list("type","|",v892,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v800["parse_type_union"] = v812
v813 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v893 = R.patternArg(A,K,0,"ts")
local v894 = R.patternArg(A,K,1,"first")

do
local v895 = R.list()
local v896 = R.list()
local v897 = (((R.bin("==",v894,"List") or R.bin("==",v894,"Option")) or R.bin("==",v894,"Iterable")) or R.bin("==",v894,"Iterator"))
while R.call(v802,R.call(v810,v893)) do
local v898 = R.call(v811,v893)
local v899 = R.list()
if (R.bin("==",v898,"'") and R.bin("==",R.call(v810,v893),"(")) then
R.call(v811,v893)
v899 = R.assign(v899,R.call(v812,v893))
if R.bin("==",R.call(v810,v893),")") then
R.call(v811,v893)
end
elseif v897 then
v899 = R.assign(v899,R.call(v813,v893,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v898,R.num("2"),R.call(P["len"],v898))))
else
v899 = R.assign(v899,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v898,R.num("2"),R.call(P["len"],v898)),R.list(),R.list()))
end
R.call(P["push_back"],v895,v899)
if v897 then
break
end
end
if R.bin("==",R.call(v810,v893),"%") then
R.call(v811,v893)
if R.bin("==",R.call(v810,v893),"{") then
R.call(v811,v893)
end
while (R.bin("!=",R.call(v810,v893),"}") and R.bin("!=",R.call(v810,v893),"")) do
R.call(P["push_back"],v896,R.call(v811,v893))
if R.bin("==",R.call(v810,v893),",") then
R.call(v811,v893)
end
end
if R.bin("==",R.call(v810,v893),"}") then
R.call(v811,v893)
end
end
if R.bin("==",R.call(v810,v893),"?") then
R.call(v811,v893)
v894 = R.assign(v894,R.bin("+",v894,"?"))
end
do return R.list("type",v894,v895,v896) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v800["parse_type_from"] = v813
v814 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v900 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v900,R.num("1")),R.bin("+",v900,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v800["hex_digit"] = v814
v815 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v901 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v901,R.num("1"),R.num("1")),"\"") then
do return v901 end
end
local v902 = "s"
local v903 = R.num("2")
local v904 = R.bin("-",R.call(P["len"],v901),R.num("1"))
while R.bin("<=",v903,v904) do
local v905 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v901,v903)
if (R.bin("==",v905,R.num("92")) and R.bin("<=",R.bin("+",v903,R.num("1")),v904)) then
v903 = R.assign(v903,R.bin("+",v903,R.num("1")))
v905 = R.assign(v905,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v901,v903))
if R.bin("==",v905,R.num("110")) then
v905 = R.assign(v905,R.num("10"))
elseif R.bin("==",v905,R.num("116")) then
v905 = R.assign(v905,R.num("9"))
elseif R.bin("==",v905,R.num("114")) then
v905 = R.assign(v905,R.num("13"))
end
end
local v906 = R.num("0")
local v907 = v905
while R.bin(">=",v907,R.num("16")) do
v907 = R.assign(v907,R.bin("-",v907,R.num("16")))
v906 = R.assign(v906,R.bin("+",v906,R.num("1")))
end
v902 = R.assign(v902,R.bin("+",R.bin("+",v902,R.call(v814,v906)),R.call(v814,v907)))
v903 = R.assign(v903,R.bin("+",v903,R.num("1")))
end
do return v902 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v800["encode_map_key"] = v815
v816 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v908 = R.patternArg(A,K,0,"node")
local v909 = R.patternArg(A,K,1,"vars")
local v910 = R.patternArg(A,K,2,"is_arg")

do
local v911 = R.get(v908,R.num("1"))
if (v910 and R.call(v801,v909,R.bin("+","'",v911))) then
do return R.bin("+","'",v911) end
end
local v912 = R.get(v908,R.num("2"))
local v913 = R.get(v908,R.num("3"))
if R.bin(">",R.call(P["len"],v913),R.num("0")) then
local v914 = R.list()
for v915 in R.iter(v913) do
if true then
local v916 = v915

R.call(P["push_back"],v914,R.call(v815,v916))
end end
do return R.bin("+",R.bin("+",R.bin("+",v911,"%{"),R.call(P["join"],v914,",")),"}") end
end
if R.bin("==",R.call(P["len"],v912),R.num("0")) then
do return v911 end
end
local v917 = R.list()
for v918 in R.iter(v912) do
if true then
local v919 = v918

R.call(P["push_back"],v917,R.call(v816,v919,v909,true))
end end
if R.bin("==",v911,"|") then
do return R.call(P["join"],v917,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v911,"["),R.call(P["join"],v917,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v800["encode_type_node"] = v816
v817 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v920 = R.patternArg(A,K,0,"tokens")
local v921 = R.patternArg(A,K,1,"aliases")
local v922 = R.patternArg(A,K,2,"vars")

do
local v923 = R.call(v804,v920)
do return R.call(v809,v923,v921,v922,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v800["type_tokens"] = v817
v818 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v924 = R.patternArg(A,K,0,"tokens")
local v925 = R.patternArg(A,K,1,"aliases")
local v926 = R.patternArg(A,K,2,"vars")

do
local v927 = R.call(v817,v924,v925,v926)
if R.bin("==",R.call(P["len"],v927),R.num("0")) then
do return "" end
end
local v928 = R.list(v927,R.num("0"))
local v929 = R.call(v812,v928)
do return R.call(v816,v929,v926,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v800["type_encode"] = v818
v819 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v930 = R.patternArg(A,K,0,"tokens")
local v931 = R.patternArg(A,K,1,"aliases")
local v932 = R.patternArg(A,K,2,"vars")

do
local v933 = R.call(v817,v930,v931,v932)
do return R.call(P["join"],v933,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v800["type_display"] = v819
end
local v934 = {__module=true}
do
local v935
local v936
local v937
local v938
local v939
local v940
local v941
local v942
local v943
local v944
local v945
local v946
local v947
local v948
local v949
local v950
local v951
local v952
local v953
local v954
local v955
local v956
local v957
local v958
local v959
local v960
local v961
local v962
local v963
local v964
local v965
local v966
local v967
local v968
local v969
local v970
local v971
local v972
local v973
local v974
local v975
local v976
local v977
local v978
local v979
local v980
local v981
local v982
local v983
local v984
local v985
local v986
local v987
local v988
local v989
local v990
local v991
local v992
local v993
local v994
local v995
local v996
local v997
v935 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","chan","channel","spawn","join","send","recv","receive","close","select","yield","ask","is_pid","whereis","monitor","demonitor","upgrade","stop","crash","C","cdef","loadlib","cstr","cwd","path_exists","make_dir","remove_tree","list_dir","copy_file","sha256","shell_quote","run_command","script_path","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v934["builtin_list"] = v935
v936 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v998 = R.patternArg(A,K,0,"items")
local v999 = R.patternArg(A,K,1,"want")

do
for v1000 in R.iter(v998) do
if true then
local v1001 = v1000

if R.bin("==",v1001,v999) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v934["in_list"] = v936
v937 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1002 = R.patternArg(A,K,0,"name")

do
do return R.call(v936,R.call(v935),v1002) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v934["is_builtin"] = v937
v938 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1003 = R.patternArg(A,K,0,"name")

do
if ((((((((((((((((((((((((((((((((((((R.bin("==",v1003,"Lua") or R.bin("==",v1003,"print")) or R.bin("==",v1003,"str")) or R.bin("==",v1003,"Some")) or R.bin("==",v1003,"Ok")) or R.bin("==",v1003,"Err")) or R.bin("==",v1003,"chan")) or R.bin("==",v1003,"channel")) or R.bin("==",v1003,"spawn")) or R.bin("==",v1003,"send")) or R.bin("==",v1003,"recv")) or R.bin("==",v1003,"receive")) or R.bin("==",v1003,"close")) or R.bin("==",v1003,"select")) or R.bin("==",v1003,"yield")) or R.bin("==",v1003,"ask")) or R.bin("==",v1003,"is_pid")) or R.bin("==",v1003,"whereis")) or R.bin("==",v1003,"monitor")) or R.bin("==",v1003,"demonitor")) or R.bin("==",v1003,"upgrade")) or R.bin("==",v1003,"stop")) or R.bin("==",v1003,"crash")) or R.bin("==",v1003,"C")) or R.bin("==",v1003,"cdef")) or R.bin("==",v1003,"loadlib")) or R.bin("==",v1003,"cstr")) or R.bin("==",v1003,"cwd")) or R.bin("==",v1003,"path_exists")) or R.bin("==",v1003,"make_dir")) or R.bin("==",v1003,"remove_tree")) or R.bin("==",v1003,"list_dir")) or R.bin("==",v1003,"copy_file")) or R.bin("==",v1003,"sha256")) or R.bin("==",v1003,"shell_quote")) or R.bin("==",v1003,"run_command")) or R.bin("==",v1003,"script_path")) then
do return R.bin("+",R.bin("+","R[",R.call(v962,v1003)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v962,v1003)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v934["builtin_ref"] = v938
v939 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1004 = R.patternArg(A,K,0,"name")
local v1005 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v936,R.get(v1005,R.num("0")),v1004) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v934["is_user_fn"] = v939
v940 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v1006 = R.patternArg(A,K,0,"out")
local v1007 = R.patternArg(A,K,1,"name")

do
if (not R.call(v936,v1006,v1007)) then
R.call(P["push_back"],v1006,v1007)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v934["add_local_name"] = v940
v941 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v1008 = R.patternArg(A,K,0,"pat")
local v1009 = R.patternArg(A,K,1,"out")

do
local v1010 = R.get(v1008,R.num("0"))
if R.bin("==",v1010,"pann") then
R.call(v941,R.get(v1008,R.num("1")),v1009)
elseif R.bin("==",v1010,"pvar") then
R.call(v940,v1009,R.get(v1008,R.num("1")))
elseif R.bin("==",v1010,"plist") then
for v1011 in R.iter(R.get(v1008,R.num("1"))) do
if true then
local v1012 = v1011

R.call(v941,v1012,v1009)
end end
for v1013 in R.iter(R.get(v1008,R.num("2"))) do
if true then
local v1014 = v1013

R.call(v941,v1014,v1009)
end end
elseif R.bin("==",v1010,"ptag") then
for v1015 in R.iter(R.get(v1008,R.num("2"))) do
if true then
local v1016 = v1015

R.call(v941,v1016,v1009)
end end
elseif R.bin("==",v1010,"ptuple") then
for v1017 in R.iter(R.get(v1008,R.num("1"))) do
if true then
local v1018 = v1017

R.call(v941,v1018,v1009)
end end
elseif R.bin("==",v1010,"pmap") then
for v1019 in R.iter(R.get(v1008,R.num("2"))) do
if true then
local v1020 = v1019

R.call(v942,v1020,v1009)
end end
for v1021 in R.iter(R.get(v1008,R.num("3"))) do
if true then
local v1022 = v1021

R.call(v941,v1022,v1009)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v934["collect_pat_locals"] = v941
v942 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v1023 = R.patternArg(A,K,0,"node")
local v1024 = R.patternArg(A,K,1,"out")

do
local v1025 = R.get(v1023,R.num("0"))
if R.bin("==",v1025,"closure") then
for v1026 in R.iter(R.get(v1023,R.num("1"))) do
if true then
local v1027 = v1026

R.call(v941,v1027,v1024)
end end
if (R.bin(">",R.call(P["len"],v1023),R.num("3")) and R.bin(">",R.call(P["len"],R.get(v1023,R.num("3"))),R.num("0"))) then
R.call(v941,R.get(v1023,R.num("3")),v1024)
end
if (R.bin(">",R.call(P["len"],v1023),R.num("4")) and R.bin(">",R.call(P["len"],R.get(v1023,R.num("4"))),R.num("0"))) then
R.call(v941,R.get(v1023,R.num("4")),v1024)
end
R.call(v943,R.get(v1023,R.num("2")),v1024)
elseif R.bin("==",v1025,"decorate") then
for v1028 in R.iter(R.get(v1023,R.num("1"))) do
if true then
local v1029 = v1028

R.call(v942,v1029,v1024)
end end
R.call(v942,R.get(v1023,R.num("2")),v1024)
elseif R.bin("==",v1025,"ifexpr") then
for v1030 in R.iter(R.get(v1023,R.num("1"))) do
if true then
local v1031 = v1030

R.call(v942,R.get(v1031,R.num("0")),v1024)
R.call(v943,R.get(v1031,R.num("1")),v1024)
end end
R.call(v943,R.get(v1023,R.num("2")),v1024)
elseif R.bin("==",v1025,"matchexpr") then
for v1032 in R.iter(R.get(v1023,R.num("1"))) do
if true then
local v1033 = v1032

R.call(v942,v1033,v1024)
end end
for v1034 in R.iter(R.get(v1023,R.num("2"))) do
if true then
local v1035 = v1034

R.call(v941,R.get(v1035,R.num("0")),v1024)
for v1036 in R.iter(R.get(v1035,R.num("1"))) do
if true then
local v1037 = v1036

R.call(v942,v1037,v1024)
end end
R.call(v943,R.get(v1035,R.num("2")),v1024)
end end
elseif R.bin("==",v1025,"loopexpr") then
R.call(v942,R.get(v1023,R.num("2")),v1024)
if R.bin(">",R.call(P["len"],R.get(v1023,R.num("3"))),R.num("0")) then
R.call(v941,R.get(v1023,R.num("3")),v1024)
end
if R.bin(">",R.call(P["len"],R.get(v1023,R.num("4"))),R.num("0")) then
R.call(v942,R.get(v1023,R.num("4")),v1024)
end
R.call(v943,R.get(v1023,R.num("5")),v1024)
elseif R.bin("==",v1025,"call") then
R.call(v942,R.get(v1023,R.num("1")),v1024)
for v1038 in R.iter(R.get(v1023,R.num("2"))) do
if true then
local v1039 = v1038

R.call(v942,v1039,v1024)
end end
elseif R.bin("==",v1025,"field") then
R.call(v942,R.get(v1023,R.num("1")),v1024)
elseif R.bin("==",v1025,"index") then
R.call(v942,R.get(v1023,R.num("1")),v1024)
R.call(v942,R.get(v1023,R.num("2")),v1024)
elseif (R.bin("==",v1025,"list") or R.bin("==",v1025,"tuple")) then
for v1040 in R.iter(R.get(v1023,R.num("1"))) do
if true then
local v1041 = v1040

R.call(v942,v1041,v1024)
end end
elseif R.bin("==",v1025,"maplit") then
for v1042 in R.iter(R.get(v1023,R.num("2"))) do
if true then
local v1043 = v1042

R.call(v942,v1043,v1024)
end end
for v1044 in R.iter(R.get(v1023,R.num("3"))) do
if true then
local v1045 = v1044

R.call(v942,v1045,v1024)
end end
elseif R.bin("==",v1025,"unary") then
R.call(v942,R.get(v1023,R.num("2")),v1024)
elseif R.bin("==",v1025,"binary") then
R.call(v942,R.get(v1023,R.num("2")),v1024)
R.call(v942,R.get(v1023,R.num("3")),v1024)
elseif R.bin("==",v1025,"propagate") then
R.call(v942,R.get(v1023,R.num("1")),v1024)
elseif R.bin("==",v1025,"tag") then
for v1046 in R.iter(R.get(v1023,R.num("2"))) do
if true then
local v1047 = v1046

R.call(v942,v1047,v1024)
end end
elseif R.bin("==",v1025,"spawn") then
R.call(v942,R.get(v1023,R.num("1")),v1024)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v934["collect_expr_locals"] = v942
v943 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v1048 = R.patternArg(A,K,0,"stmts")
local v1049 = R.patternArg(A,K,1,"out")

do
for v1050 in R.iter(v1048) do
if true then
local v1051 = v1050

local v1052 = R.get(v1051,R.num("0"))
if R.bin("==",v1052,"decl") then
R.call(v940,v1049,R.get(v1051,R.num("1")))
R.call(v942,R.get(v1051,R.num("2")),v1049)
elseif R.bin("==",v1052,"decl_typed") then
R.call(v940,v1049,R.get(v1051,R.num("1")))
R.call(v942,R.get(v1051,R.num("3")),v1049)
elseif R.bin("==",v1052,"destructure") then
R.call(v941,R.get(v1051,R.num("1")),v1049)
R.call(v942,R.get(v1051,R.num("2")),v1049)
elseif R.bin("==",v1052,"labeled") then
R.call(v943,R.get(v1051,R.num("2")),v1049)
elseif R.bin("==",v1052,"assign") then
if R.bin("==",R.get(R.get(v1051,R.num("1")),R.num("0")),"var") then
R.call(v940,v1049,R.get(R.get(v1051,R.num("1")),R.num("1")))
end
R.call(v942,R.get(v1051,R.num("2")),v1049)
elseif R.bin("==",v1052,"expr") then
R.call(v942,R.get(v1051,R.num("1")),v1049)
elseif R.bin("==",v1052,"return") then
R.call(v942,R.get(v1051,R.num("1")),v1049)
elseif R.bin("==",v1052,"break_value") then
R.call(v942,R.get(v1051,R.num("1")),v1049)
elseif R.bin("==",v1052,"send") then
R.call(v942,R.get(v1051,R.num("1")),v1049)
R.call(v942,R.get(v1051,R.num("2")),v1049)
elseif R.bin("==",v1052,"go") then
R.call(v942,R.get(v1051,R.num("1")),v1049)
elseif R.bin("==",v1052,"yield") then
R.call(v942,R.get(v1051,R.num("1")),v1049)
elseif R.bin("==",v1052,"select") then
for v1053 in R.iter(R.get(v1051,R.num("1"))) do
if true then
local v1054 = v1053

if R.bin("==",R.get(v1054,R.num("0")),"recv") then
if R.bin("!=",R.get(v1054,R.num("1")),"") then
R.call(v940,v1049,R.get(v1054,R.num("1")))
end
R.call(v942,R.get(v1054,R.num("2")),v1049)
R.call(v943,R.get(v1054,R.num("3")),v1049)
elseif R.bin("==",R.get(v1054,R.num("0")),"send") then
R.call(v942,R.get(v1054,R.num("1")),v1049)
R.call(v942,R.get(v1054,R.num("2")),v1049)
R.call(v943,R.get(v1054,R.num("3")),v1049)
else
R.call(v943,R.get(v1054,R.num("1")),v1049)
end
end end
elseif R.bin("==",v1052,"if") then
for v1055 in R.iter(R.get(v1051,R.num("1"))) do
if true then
local v1056 = v1055

R.call(v942,R.get(v1056,R.num("0")),v1049)
R.call(v943,R.get(v1056,R.num("1")),v1049)
end end
R.call(v943,R.get(v1051,R.num("2")),v1049)
elseif R.bin("==",v1052,"while") then
R.call(v942,R.get(v1051,R.num("1")),v1049)
R.call(v943,R.get(v1051,R.num("2")),v1049)
elseif R.bin("==",v1052,"for") then
R.call(v941,R.get(v1051,R.num("1")),v1049)
R.call(v942,R.get(v1051,R.num("2")),v1049)
R.call(v943,R.get(v1051,R.num("3")),v1049)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v934["collect_stmt_locals"] = v943
v944 = R.fn("collect_actor_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","states","out"},false,false) then
local v1057 = R.patternArg(A,K,0,"stmts")
local v1058 = R.patternArg(A,K,1,"states")
local v1059 = R.patternArg(A,K,2,"out")

do
for v1060 in R.iter(v1057) do
if true then
local v1061 = v1060

local v1062 = R.get(v1061,R.num("0"))
if R.bin("==",v1062,"decl") then
R.call(v940,v1059,R.get(v1061,R.num("1")))
R.call(v942,R.get(v1061,R.num("2")),v1059)
elseif R.bin("==",v1062,"decl_typed") then
R.call(v940,v1059,R.get(v1061,R.num("1")))
R.call(v942,R.get(v1061,R.num("3")),v1059)
elseif R.bin("==",v1062,"destructure") then
R.call(v941,R.get(v1061,R.num("1")),v1059)
R.call(v942,R.get(v1061,R.num("2")),v1059)
elseif R.bin("==",v1062,"labeled") then
R.call(v944,R.get(v1061,R.num("2")),v1058,v1059)
elseif R.bin("==",v1062,"assign") then
if (R.bin("==",R.get(R.get(v1061,R.num("1")),R.num("0")),"var") and (not R.call(v936,v1058,R.get(R.get(v1061,R.num("1")),R.num("1"))))) then
R.call(v940,v1059,R.get(R.get(v1061,R.num("1")),R.num("1")))
end
R.call(v942,R.get(v1061,R.num("2")),v1059)
elseif R.bin("==",v1062,"expr") then
R.call(v942,R.get(v1061,R.num("1")),v1059)
elseif R.bin("==",v1062,"return") then
R.call(v942,R.get(v1061,R.num("1")),v1059)
elseif R.bin("==",v1062,"break_value") then
R.call(v942,R.get(v1061,R.num("1")),v1059)
elseif R.bin("==",v1062,"send") then
R.call(v942,R.get(v1061,R.num("1")),v1059)
R.call(v942,R.get(v1061,R.num("2")),v1059)
elseif R.bin("==",v1062,"go") then
R.call(v942,R.get(v1061,R.num("1")),v1059)
elseif R.bin("==",v1062,"yield") then
R.call(v942,R.get(v1061,R.num("1")),v1059)
elseif R.bin("==",v1062,"select") then
for v1063 in R.iter(R.get(v1061,R.num("1"))) do
if true then
local v1064 = v1063

if R.bin("==",R.get(v1064,R.num("0")),"recv") then
if R.bin("!=",R.get(v1064,R.num("1")),"") then
R.call(v940,v1059,R.get(v1064,R.num("1")))
end
R.call(v942,R.get(v1064,R.num("2")),v1059)
R.call(v944,R.get(v1064,R.num("3")),v1058,v1059)
elseif R.bin("==",R.get(v1064,R.num("0")),"send") then
R.call(v942,R.get(v1064,R.num("1")),v1059)
R.call(v942,R.get(v1064,R.num("2")),v1059)
R.call(v944,R.get(v1064,R.num("3")),v1058,v1059)
else
R.call(v944,R.get(v1064,R.num("1")),v1058,v1059)
end
end end
elseif R.bin("==",v1062,"if") then
for v1065 in R.iter(R.get(v1061,R.num("1"))) do
if true then
local v1066 = v1065

R.call(v942,R.get(v1066,R.num("0")),v1059)
R.call(v944,R.get(v1066,R.num("1")),v1058,v1059)
end end
R.call(v944,R.get(v1061,R.num("2")),v1058,v1059)
elseif R.bin("==",v1062,"while") then
R.call(v942,R.get(v1061,R.num("1")),v1059)
R.call(v944,R.get(v1061,R.num("2")),v1058,v1059)
elseif R.bin("==",v1062,"for") then
R.call(v941,R.get(v1061,R.num("1")),v1059)
R.call(v942,R.get(v1061,R.num("2")),v1059)
R.call(v944,R.get(v1061,R.num("3")),v1058,v1059)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_actor_stmt_locals") end)
v934["collect_actor_stmt_locals"] = v944
v945 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1067 = R.patternArg(A,K,0,"items")

do
local v1068 = R.list()
for v1069 in R.iter(v1067) do
if true then
local v1070 = v1069

R.call(P["push_back"],v1068,v1070)
end end
do return v1068 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v934["copy_list"] = v945
v946 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v1071 = R.patternArg(A,K,0,"ctx")
local v1072 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v1071),v1072) then
do return R.get(v1071,v1072) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v934["ctx_extra"] = v946
v947 = R.fn("var_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1073 = R.patternArg(A,K,0,"name")

do
if (R.bin(">",R.call(P["len"],v1073),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1073,R.num("1"),R.num("1")),"$")) then
do return R.bin("+","priv_",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1073,R.num("2"),R.call(P["len"],v1073))) end
end
do return v1073 end

end
return R.None
end end
error("no matching clause for var_name") end)
v934["var_name"] = v947
v948 = R.fn("is_private_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1074 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v1074),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1074,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for is_private_name") end)
v934["is_private_name"] = v948
v949 = R.fn("lookup_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1075 = R.patternArg(A,K,0,"ctx")
local v1076 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1075),R.num("10")) then
do return "" end
end
local v1077 = R.get(v1075,R.num("10"))
local v1078 = R.bin("-",R.call(P["len"],v1077),R.num("1"))
while R.bin(">=",v1078,R.num("0")) do
if R.bin("==",R.get(R.get(v1077,v1078),R.num("0")),v1076) then
do return R.get(R.get(v1077,v1078),R.num("1")) end
end
v1078 = R.assign(v1078,R.bin("-",v1078,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for lookup_binding") end)
v934["lookup_binding"] = v949
v950 = R.fn("add_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1079 = R.patternArg(A,K,0,"ctx")
local v1080 = R.patternArg(A,K,1,"name")
local v1081 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1079,R.num("10")),R.list(v1080,v1081))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_binding") end)
v934["add_binding"] = v950
v951 = R.fn("prealloc_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1082 = R.patternArg(A,K,0,"ctx")
local v1083 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1082),R.num("12")) then
do return "" end
end
for v1084 in R.iter(R.get(v1082,R.num("12"))) do
if true then
local v1085 = v1084

if R.bin("==",R.get(v1085,R.num("0")),v1083) then
do return R.get(v1085,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for prealloc_get") end)
v934["prealloc_get"] = v951
v952 = R.fn("prealloc_add",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1086 = R.patternArg(A,K,0,"ctx")
local v1087 = R.patternArg(A,K,1,"name")
local v1088 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1086,R.num("12")),R.list(v1087,v1088))
do return R["None"] end

end
return R.None
end end
error("no matching clause for prealloc_add") end)
v934["prealloc_add"] = v952
v953 = R.fn("fresh_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1089 = R.patternArg(A,K,0,"ctx")
local v1090 = R.patternArg(A,K,1,"prefix")

do
local v1091 = R.get(v1089,R.num("11"))
local v1092 = R.get(v1091,R.num("0"))
R.set(v1091,R.num("0"),R.bin("+",v1092,R.num("1")))
do return R.bin("+",R.bin("+","_",v1090),R.call(R["str"],v1092)) end

end
return R.None
end end
error("no matching clause for fresh_name") end)
v934["fresh_name"] = v953
v954 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v1093 = R.patternArg(A,K,0,"ctx")
local v1094 = R.patternArg(A,K,1,"extra")

do
local v1095 = R.call(v945,R.call(v946,v1093,R.num("5")))
for v1096 in R.iter(v1094) do
if true then
local v1097 = v1096

R.call(v940,v1095,v1097)
end end
local v1098 = R.call(v945,R.call(v946,v1093,R.num("6")))
local v1099 = R.list()
if R.bin(">",R.call(P["len"],R.call(v946,v1093,R.num("16"))),R.num("0")) then
v1099 = R.assign(v1099,R.call(v945,R.call(v946,v1093,R.num("16"))))
end
do return R.list(R.get(v1093,R.num("0")),R.get(v1093,R.num("1")),R.get(v1093,R.num("2")),R.get(v1093,R.num("3")),R.get(v1093,R.num("4")),v1095,v1098,R.call(v945,R.call(v946,v1093,R.num("7"))),R.call(v945,R.call(v946,v1093,R.num("8"))),R.call(v945,R.call(v946,v1093,R.num("9"))),R.call(v945,R.call(v946,v1093,R.num("10"))),R.call(v946,v1093,R.num("11")),R.call(v945,R.call(v946,v1093,R.num("12"))),R.call(v945,R.call(v946,v1093,R.num("13"))),R.call(v945,R.call(v946,v1093,R.num("14"))),R.call(v945,R.call(v946,v1093,R.num("15"))),v1099) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v934["child_ctx"] = v954
v955 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1100 = R.patternArg(A,K,0,"ctx")
local v1101 = R.patternArg(A,K,1,"label")

do
local v1102 = R.call(v945,R.call(v946,v1100,R.num("6")))
R.call(P["push_back"],v1102,v1101)
local v1103 = R.call(v945,R.call(v946,v1100,R.num("5")))
local v1104 = R.list()
if R.bin(">",R.call(P["len"],R.call(v946,v1100,R.num("16"))),R.num("0")) then
v1104 = R.assign(v1104,R.call(v945,R.call(v946,v1100,R.num("16"))))
end
do return R.list(R.get(v1100,R.num("0")),R.get(v1100,R.num("1")),R.get(v1100,R.num("2")),R.get(v1100,R.num("3")),R.get(v1100,R.num("4")),v1103,v1102,R.call(v945,R.call(v946,v1100,R.num("7"))),R.call(v945,R.call(v946,v1100,R.num("8"))),R.call(v945,R.call(v946,v1100,R.num("9"))),R.call(v945,R.call(v946,v1100,R.num("10"))),R.call(v946,v1100,R.num("11")),R.call(v945,R.call(v946,v1100,R.num("12"))),R.call(v945,R.call(v946,v1100,R.num("13"))),R.call(v945,R.call(v946,v1100,R.num("14"))),R.call(v945,R.call(v946,v1100,R.num("15"))),v1104) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v934["child_label_ctx"] = v955
v956 = R.fn("actor_state_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1105 = R.patternArg(A,K,0,"name")

do
do return R.bin("+",R.bin("+","R.get(_state, R.atom(",R.call(v962,v1105)),"))") end

end
return R.None
end end
error("no matching clause for actor_state_read") end)
v934["actor_state_read"] = v956
v957 = R.fn("actor_state_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1106 = R.patternArg(A,K,0,"ctx")
local v1107 = R.patternArg(A,K,1,"name")

do
if (R.bin(">",R.call(P["len"],v1106),R.num("16")) and R.call(v936,R.get(v1106,R.num("16")),v1107)) then
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for actor_state_present") end)
v934["actor_state_present"] = v957
v958 = R.fn("actor_state_names",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"states"},false,false) then
local v1108 = R.patternArg(A,K,0,"states")

do
local v1109 = R.list()
for v1110 in R.iter(v1108) do
if true then
local v1111 = v1110

R.call(P["push_back"],v1109,R.get(v1111,R.num("0")))
end end
do return v1109 end

end
return R.None
end end
error("no matching clause for actor_state_names") end)
v934["actor_state_names"] = v958
v959 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1112 = R.patternArg(A,K,0,"ctx")
local v1113 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v1112),R.num("6")) then
do return false end
end
for v1114 in R.iter(R.get(v1112,R.num("6"))) do
if true then
local v1115 = v1114

if R.bin("==",v1115,v1113) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v934["label_present"] = v959
v960 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1116 = R.patternArg(A,K,0,"name")
local v1117 = R.patternArg(A,K,1,"ctx")

do
for v1118 in R.iter(R.get(v1117,R.num("4"))) do
if true then
local v1119 = v1118

if R.bin("==",R.get(v1119,R.num("0")),v1116) then
do return R.get(v1119,R.num("1")) end
end
end end
for v1120 in R.iter(R.get(v1117,R.num("1"))) do
if true then
local v1121 = v1120

if R.bin("==",R.get(v1121,R.num("0")),v1116) then
do return R.get(v1121,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v934["alias_target"] = v960
v961 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v1122 = R.patternArg(A,K,0,"root")
local v1123 = R.patternArg(A,K,1,"field")
local v1124 = R.patternArg(A,K,2,"ctx")

do
for v1125 in R.iter(R.get(v1124,R.num("2"))) do
if true then
local v1126 = v1125

if R.bin("==",R.get(v1126,R.num("0")),v1122) then
if R.call(v936,R.get(v1126,R.num("1")),v1123) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v1122),"__"),v1123) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v934["module_field_target"] = v961
v962 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1127 = R.patternArg(A,K,0,"s")

do
local v1128 = R.list()
R.call(P["push_back"],v1128,"\"")
local v1129 = R.num("1")
local v1130 = R.call(P["len"],v1127)
while R.bin("<=",v1129,v1130) do
local v1131 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1127,v1129)
if R.bin("==",v1131,R.num("34")) then
R.call(P["push_back"],v1128,"\\\"")
elseif R.bin("==",v1131,R.num("92")) then
R.call(P["push_back"],v1128,"\\\\")
elseif R.bin("==",v1131,R.num("10")) then
R.call(P["push_back"],v1128,"\\n")
elseif R.bin("==",v1131,R.num("13")) then
R.call(P["push_back"],v1128,"\\r")
elseif R.bin("==",v1131,R.num("9")) then
R.call(P["push_back"],v1128,"\\t")
else
R.call(P["push_back"],v1128,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1127,v1129,v1129))
end
v1129 = R.assign(v1129,R.bin("+",v1129,R.num("1")))
end
R.call(P["push_back"],v1128,"\"")
do return R.call(P["join"],v1128,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v934["lua_quote"] = v962
v963 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1132 = R.patternArg(A,K,0,"s")

do
local v1133 = R.num("1")
local v1134 = R.call(P["len"],v1132)
while (R.bin("<=",v1133,v1134) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1132,v1133),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1132,v1133),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1132,v1133),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1132,v1133),R.num("13")))) do
v1133 = R.assign(v1133,R.bin("+",v1133,R.num("1")))
end
while (R.bin(">=",v1134,v1133) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1132,v1134),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1132,v1134),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1132,v1134),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1132,v1134),R.num("13")))) do
v1134 = R.assign(v1134,R.bin("-",v1134,R.num("1")))
end
if R.bin("<",v1134,v1133) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1132,v1133,v1134) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v934["trim_text"] = v963
v964 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v1135 = R.patternArg(A,K,0,"raw")
local v1136 = R.patternArg(A,K,1,"open_at")
local v1137 = R.patternArg(A,K,2,"last")

do
local v1138 = R.num("1")
local v1139 = R.bin("+",v1136,R.num("1"))
local v1140 = R.num("0")
while R.bin("<=",v1139,v1137) do
local v1141 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1135,v1139)
if R.bin("!=",v1140,R.num("0")) then
if R.bin("==",v1141,R.num("92")) then
v1139 = R.assign(v1139,R.bin("+",v1139,R.num("2")))
elseif R.bin("==",v1141,v1140) then
v1140 = R.assign(v1140,R.num("0"))
v1139 = R.assign(v1139,R.bin("+",v1139,R.num("1")))
else
v1139 = R.assign(v1139,R.bin("+",v1139,R.num("1")))
end
elseif (R.bin("==",v1141,R.num("34")) or R.bin("==",v1141,R.num("96"))) then
v1140 = R.assign(v1140,v1141)
v1139 = R.assign(v1139,R.bin("+",v1139,R.num("1")))
elseif R.bin("==",v1141,R.num("123")) then
v1138 = R.assign(v1138,R.bin("+",v1138,R.num("1")))
v1139 = R.assign(v1139,R.bin("+",v1139,R.num("1")))
elseif R.bin("==",v1141,R.num("125")) then
v1138 = R.assign(v1138,R.bin("-",v1138,R.num("1")))
if R.bin("==",v1138,R.num("0")) then
do return v1139 end
end
v1139 = R.assign(v1139,R.bin("+",v1139,R.num("1")))
else
v1139 = R.assign(v1139,R.bin("+",v1139,R.num("1")))
end
end
R.call(v295["fail"],"unterminated string interpolation")
do return v1137 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v934["interpolation_end"] = v964
v965 = R.fn("normalize_triple_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v1142 = R.patternArg(A,K,0,"body")

do
local v1143 = false
local v1144 = R.num("1")
local v1145 = R.call(P["len"],v1142)
while R.bin("<=",v1144,v1145) do
local v1146 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1144)
if (R.bin("==",v1146,R.num("10")) or R.bin("==",v1146,R.num("13"))) then
v1143 = R.assign(v1143,true)
end
v1144 = R.assign(v1144,R.bin("+",v1144,R.num("1")))
end
local v1147 = R.list()
local v1148 = R.num("1")
local v1149 = R.num("1")
while true do
local v1150 = v1148
while (R.bin("<=",v1150,v1145) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1150),R.num("10"))) do
v1150 = R.assign(v1150,R.bin("+",v1150,R.num("1")))
end
local v1151 = R.bin("-",v1150,R.num("1"))
if (R.bin(">=",v1151,v1148) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1151),R.num("13"))) then
v1151 = R.assign(v1151,R.bin("-",v1151,R.num("1")))
end
local v1152 = v1148
if v1143 then
local v1153 = v1148
while (R.bin("<=",v1153,v1151) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1153),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1153),R.num("9")))) do
v1153 = R.assign(v1153,R.bin("+",v1153,R.num("1")))
end
if (R.bin("<=",v1153,v1151) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1153),R.num("124"))) then
v1152 = R.assign(v1152,R.bin("+",v1153,R.num("1")))
end
end
R.call(P["push_back"],v1147,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1142,v1152,v1151))
if R.bin(">",v1150,v1145) then
break
end
R.call(P["push_back"],v1147,"\n")
v1148 = R.assign(v1148,R.bin("+",v1150,R.num("1")))
end
do return R.call(P["join"],v1147,"") end

end
return R.None
end end
error("no matching clause for normalize_triple_content") end)
v934["normalize_triple_content"] = v965
v966 = R.fn("cg_string_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"content","ctx"},false,false) then
local v1154 = R.patternArg(A,K,0,"content")
local v1155 = R.patternArg(A,K,1,"ctx")

do
local v1156 = R.call(P["len"],v1154)
local v1157 = R.list()
local v1158 = R.list()
local v1159 = R.num("1")
while R.bin("<=",v1159,v1156) do
local v1160 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1154,v1159)
if R.bin("==",v1160,R.num("92")) then
if R.bin(">",R.bin("+",v1159,R.num("1")),v1156) then
R.call(v295["fail"],"unterminated string escape")
end
local v1161 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1154,R.bin("+",v1159,R.num("1")))
if R.bin("==",v1161,R.num("110")) then
R.call(P["push_back"],v1158,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v1161,R.num("116")) then
R.call(P["push_back"],v1158,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v1161,R.num("114")) then
R.call(P["push_back"],v1158,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v1161,R.num("92")) or R.bin("==",v1161,R.num("34"))) or R.bin("==",v1161,R.num("39"))) or R.bin("==",v1161,R.num("123"))) or R.bin("==",v1161,R.num("125"))) or R.bin("==",v1161,R.num("36"))) or R.bin("==",v1161,R.num("35"))) then
R.call(P["push_back"],v1158,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1161))
else
R.call(v295["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1154,v1159,R.bin("+",v1159,R.num("1")))))
end
v1159 = R.assign(v1159,R.bin("+",v1159,R.num("2")))
elseif (R.bin("==",v1160,R.num("123")) or (((R.bin("==",v1160,R.num("36")) or R.bin("==",v1160,R.num("35"))) and R.bin("<=",R.bin("+",v1159,R.num("1")),v1156)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1154,R.bin("+",v1159,R.num("1"))),R.num("123")))) then
local v1162 = v1159
if (R.bin("==",v1160,R.num("36")) or R.bin("==",v1160,R.num("35"))) then
v1162 = R.assign(v1162,R.bin("+",v1159,R.num("1")))
end
if R.bin(">",R.call(P["len"],v1158),R.num("0")) then
R.call(P["push_back"],v1157,R.call(v962,R.call(P["join"],v1158,"")))
v1158 = R.assign(v1158,R.list())
end
local v1163 = R.call(v964,v1154,v1162,v1156)
local v1164 = R.call(v963,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1154,R.bin("+",v1162,R.num("1")),R.bin("-",v1163,R.num("1"))))
if R.bin("==",v1164,"") then
R.call(v295["fail"],"empty string interpolation")
end
local v1165 = R.call(v664["lex"],v1164)
local v1166 = R.list(v1165,R.num("0"),false,R.list())
local v1167 = R.call(v295["parse_expr"],v1166)
R.call(P["push_back"],v1157,R.bin("+",R.bin("+","R.str(",R.call(v972,v1167,v1155)),")"))
v1159 = R.assign(v1159,R.bin("+",v1163,R.num("1")))
else
R.call(P["push_back"],v1158,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1154,v1159,v1159))
v1159 = R.assign(v1159,R.bin("+",v1159,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v1158),R.num("0")) then
R.call(P["push_back"],v1157,R.call(v962,R.call(P["join"],v1158,"")))
end
if R.bin("==",R.call(P["len"],v1157),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v1157),R.num("1")) then
do return R.get(v1157,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v1157," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string_content") end)
v934["cg_string_content"] = v966
v967 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v1168 = R.patternArg(A,K,0,"raw")
local v1169 = R.patternArg(A,K,1,"ctx")

do
if (R.bin(">=",R.call(P["len"],v1168),R.num("6")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1168,R.num("1"),R.num("3")),"\"\"\"")) then
local v1170 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1168,R.num("4"),R.bin("-",R.call(P["len"],v1168),R.num("3")))
do return R.call(v966,R.call(v965,v1170),v1169) end
end
do return R.call(v966,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1168,R.num("2"),R.bin("-",R.call(P["len"],v1168),R.num("1"))),v1169) end

end
return R.None
end end
error("no matching clause for cg_string") end)
v934["cg_string"] = v967
v968 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v1171 = R.patternArg(A,K,0,"level")

do
local v1172 = R.list()
local v1173 = R.num("0")
while R.bin("<",v1173,v1171) do
R.call(P["push_back"],v1172,"    ")
v1173 = R.assign(v1173,R.bin("+",v1173,R.num("1")))
end
do return R.call(P["join"],v1172,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v934["spaces"] = v968
v969 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v1174 = R.patternArg(A,K,0,"lines")
local v1175 = R.patternArg(A,K,1,"body")
local v1176 = R.patternArg(A,K,2,"level")
local v1177 = R.patternArg(A,K,3,"ctx")

do
local v1178 = R.num("0")
while R.bin("<",v1178,R.call(P["len"],v1175)) do
local v1179 = R.get(v1175,v1178)
if (R.bin("==",v1178,R.bin("-",R.call(P["len"],v1175),R.num("1"))) and R.bin("==",R.get(v1179,R.num("0")),"expr")) then
R.call(P["push_back"],v1174,R.bin("+",R.bin("+",R.bin("+",R.call(v968,v1176),"do return "),R.call(v972,R.get(v1179,R.num("1")),v1177))," end"))
else
R.call(v979,v1174,v1179,v1176,v1177)
end
v1178 = R.assign(v1178,R.bin("+",v1178,R.num("1")))
end
R.call(P["push_back"],v1174,R.bin("+",R.call(v968,v1176),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v934["cg_closure_body"] = v969
v970 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1180 = R.patternArg(A,K,0,"node")
local v1181 = R.patternArg(A,K,1,"ctx")

do
local v1182 = R.get(v1180,R.num("1"))
local v1183 = R.get(v1180,R.num("2"))
local v1184 = R.list()
local v1185 = R.list()
if R.bin(">",R.call(P["len"],v1180),R.num("3")) then
v1184 = R.assign(v1184,R.get(v1180,R.num("3")))
end
if R.bin(">",R.call(P["len"],v1180),R.num("4")) then
v1185 = R.assign(v1185,R.get(v1180,R.num("4")))
end
local v1186 = R.list()
for v1187 in R.iter(v1182) do
if true then
local v1188 = v1187

R.call(v941,v1188,v1186)
end end
if R.bin(">",R.call(P["len"],v1184),R.num("0")) then
R.call(v941,v1184,v1186)
end
if R.bin(">",R.call(P["len"],v1185),R.num("0")) then
R.call(v941,v1185,v1186)
end
R.call(v943,v1183,v1186)
local v1189 = R.call(v954,v1181,v1186)
R.set(v1189,R.num("7"),R.list())
R.set(v1189,R.num("8"),R.list())
local v1190 = R.list()
for v1191 in R.iter(v1182) do
if true then
local v1192 = v1191

R.call(P["push_back"],v1190,R.call(v986,v1192))
end end
local v1193 = R.bin("+",R.bin("+","{",R.call(P["join"],v1190,", ")),"}")
local v1194 = R.list()
local v1195 = R.list()
local v1196 = R.list()
local v1197 = R.num("0")
while R.bin("<",v1197,R.call(P["len"],v1182)) do
local v1198 = R.call(v986,R.get(v1182,v1197))
local v1199 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1197)),", "),v1198),")")
local v1200 = R.call(v987,R.get(v1182,v1197),v1199,v1196,v1189)
if R.bin("!=",R.get(v1200,R.num("0")),"true") then
R.call(P["push_back"],v1194,R.get(v1200,R.num("0")))
end
for v1201 in R.iter(R.get(v1200,R.num("1"))) do
if true then
local v1202 = v1201

R.call(P["push_back"],v1195,v1202)
end end
v1197 = R.assign(v1197,R.bin("+",v1197,R.num("1")))
end
local v1203 = "false"
if R.bin(">",R.call(P["len"],v1184),R.num("0")) then
v1203 = R.assign(v1203,"true")
end
local v1204 = "false"
if R.bin(">",R.call(P["len"],v1185),R.num("0")) then
v1204 = R.assign(v1204,"true")
end
if R.bin(">",R.call(P["len"],v1184),R.num("0")) then
local v1205 = R.call(v987,v1184,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1182))),")"),v1196,v1189)
if R.bin("!=",R.get(v1205,R.num("0")),"true") then
R.call(P["push_back"],v1194,R.get(v1205,R.num("0")))
end
for v1206 in R.iter(R.get(v1205,R.num("1"))) do
if true then
local v1207 = v1206

R.call(P["push_back"],v1195,v1207)
end end
end
if R.bin(">",R.call(P["len"],v1185),R.num("0")) then
local v1208 = R.call(v987,v1185,R.bin("+",R.bin("+","R.patternKeys(K,",v1193),")"),v1196,v1189)
if R.bin("!=",R.get(v1208,R.num("0")),"true") then
R.call(P["push_back"],v1194,R.get(v1208,R.num("0")))
end
for v1209 in R.iter(R.get(v1208,R.num("1"))) do
if true then
local v1210 = v1209

R.call(P["push_back"],v1195,v1210)
end end
end
local v1211 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1193),","),v1203),","),v1204),")")
if R.bin(">",R.call(P["len"],v1194),R.num("0")) then
v1211 = R.assign(v1211,R.bin("+",R.bin("+",v1211," and "),R.call(P["join"],v1194," and ")))
end
local v1212 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v962,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v1212,"    local G={}")
R.call(P["push_back"],v1212,R.bin("+",R.bin("+","    if ",v1211)," then"))
for v1213 in R.iter(v1195) do
if true then
local v1214 = v1213

R.call(P["push_back"],v1212,R.bin("+","        ",v1214))
end end
R.call(v969,v1212,v1183,R.num("3"),v1189)
R.call(P["push_back"],v1212,"    end")
R.call(P["push_back"],v1212,R.bin("+",R.bin("+","    error(",R.call(v962,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v1212,"end)")
do return R.call(P["join"],v1212,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v934["cg_closure"] = v970
v971 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v1215 = R.patternArg(A,K,0,"args")
local v1216 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1215),R.num("0")) then
do return "" end
end
local v1217 = R.list()
for v1218 in R.iter(v1215) do
if true then
local v1219 = v1218

local v1220 = R.get(v1219,R.num("0"))
if R.bin("==",v1220,"spread") then
R.call(P["push_back"],v1217,R.bin("+",R.bin("+","R.spread(",R.call(v972,R.get(v1219,R.num("1")),v1216)),")"))
elseif R.bin("==",v1220,"kwspread") then
R.call(P["push_back"],v1217,R.bin("+",R.bin("+","R.kw(",R.call(v972,R.get(v1219,R.num("1")),v1216)),")"))
elseif R.bin("==",v1220,"named") then
R.call(P["push_back"],v1217,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.named(",R.call(v962,R.get(v1219,R.num("1")))),", "),R.call(v972,R.get(v1219,R.num("2")),v1216)),")"))
else
R.call(P["push_back"],v1217,R.call(v972,v1219,v1216))
end
end end
do return R.bin("+",", ",R.call(P["join"],v1217,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v934["cg_args"] = v971
v972 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1221 = R.patternArg(A,K,0,"node")
local v1222 = R.patternArg(A,K,1,"ctx")

do
local v1223 = R.get(v1221,R.num("0"))
if R.bin("==",v1223,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v962,R.get(v1221,R.num("1")))),")") end
end
if R.bin("==",v1223,"str") then
local v1224 = R.get(v1221,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1224,R.num("1"),R.num("1")),"`") then
local v1225 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1224,R.num("2"),R.bin("-",R.call(P["len"],v1224),R.num("1")))
do return R.call(v962,v1225) end
end
do return R.call(v967,v1224,v1222) end
end
if R.bin("==",v1223,"bool") then
do return R.get(v1221,R.num("1")) end
end
if R.bin("==",v1223,"none") then
do return "R.None" end
end
if R.bin("==",v1223,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v962,R.get(v1221,R.num("1")))),")") end
end
if R.bin("==",v1223,"var") then
local v1226 = R.get(v1221,R.num("1"))
if (R.bin(">",R.call(P["len"],v1222),R.num("5")) and R.call(v936,R.get(v1222,R.num("5")),v1226)) then
do return R.bin("+","v_",R.call(v947,v1226)) end
end
local v1227 = R.call(v949,v1222,v1226)
if R.bin("!=",v1227,"") then
do return v1227 end
end
local v1228 = R.call(v960,v1226,v1222)
if R.bin("!=",v1228,"") then
do return v1228 end
end
if R.call(v939,v1226,v1222) then
do return R.bin("+","simp_",v1226) end
end
if R.call(v937,v1226) then
do return R.call(v938,v1226) end
end
do return R.bin("+","v_",R.call(v947,v1226)) end
end
if R.bin("==",v1223,"list") then
local v1229 = R.get(v1221,R.num("1"))
local v1230 = R.list()
for v1231 in R.iter(v1229) do
if true then
local v1232 = v1231

R.call(P["push_back"],v1230,R.call(v972,v1232,v1222))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v1230,", ")),")") end
end
if R.bin("==",v1223,"tuple") then
local v1233 = R.get(v1221,R.num("1"))
local v1234 = R.list()
for v1235 in R.iter(v1233) do
if true then
local v1236 = v1235

R.call(P["push_back"],v1234,R.call(v972,v1236,v1222))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1234,", ")),")") end
end
if R.bin("==",v1223,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v972,R.get(v1221,R.num("1")),v1222)),")") end
end
if R.bin("==",v1223,"receive") then
do return R.bin("+",R.bin("+","(function(v) if v==nil then return R.None end return v end)(R.recv(",R.call(v972,R.get(v1221,R.num("1")),v1222)),"))") end
end
if R.bin("==",v1223,"tag") then
do return R.bin("+",R.bin("+",R.bin("+","R.tag(",R.call(v962,R.get(v1221,R.num("1")))),R.call(v971,R.get(v1221,R.num("2")),v1222)),")") end
end
if R.bin("==",v1223,"spawn") then
local v1237 = R.get(v1221,R.num("1"))
local v1238 = R.get(v1221,R.num("2"))
local v1239 = ""
local v1240 = ""
if R.bin("==",R.get(v1237,R.num("0")),"call") then
v1239 = R.assign(v1239,R.call(v972,R.get(v1237,R.num("1")),v1222))
v1240 = R.assign(v1240,R.call(v971,R.get(v1237,R.num("2")),v1222))
else
v1239 = R.assign(v1239,R.call(v972,v1237,v1222))
end
if R.bin("!=",v1238,"") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.actor_spawn_named(",v1239),", "),R.call(v962,v1238)),v1240),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.actor_spawn(",v1239),v1240),")") end
end
if R.bin("==",v1223,"decorate") then
local v1241 = R.call(v972,R.get(v1221,R.num("2")),v1222)
local v1242 = R.get(v1221,R.num("1"))
local v1243 = R.bin("-",R.call(P["len"],v1242),R.num("1"))
while R.bin(">=",v1243,R.num("0")) do
v1241 = R.assign(v1241,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v972,R.get(v1242,v1243),v1222)),", "),v1241),")"))
v1243 = R.assign(v1243,R.bin("-",v1243,R.num("1")))
end
do return v1241 end
end
if R.bin("==",v1223,"field") then
local v1244 = R.get(v1221,R.num("1"))
if (R.bin("==",R.get(v1244,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1222),R.num("5")) and R.call(v936,R.get(v1222,R.num("5")),R.get(v1244,R.num("1")))))) then
local v1245 = R.call(v961,R.get(v1244,R.num("1")),R.get(v1221,R.num("2")),v1222)
if R.bin("!=",v1245,"") then
do return v1245 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v972,R.get(v1221,R.num("1")),v1222)),", "),R.call(v962,R.get(v1221,R.num("2")))),")") end
end
if R.bin("==",v1223,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v972,R.get(v1221,R.num("1")),v1222)),", "),R.call(v972,R.get(v1221,R.num("2")),v1222)),")") end
end
if R.bin("==",v1223,"call") then
local v1246 = R.get(v1221,R.num("1"))
if R.bin("==",R.get(v1246,R.num("0")),"field") then
local v1247 = R.get(v1246,R.num("1"))
local v1248 = R.get(v1246,R.num("2"))
if (R.bin("==",R.get(v1247,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1222),R.num("5")) and R.call(v936,R.get(v1222,R.num("5")),R.get(v1247,R.num("1")))))) then
local v1249 = R.call(v961,R.get(v1247,R.num("1")),v1248,v1222)
if R.bin("!=",v1249,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v1249),R.call(v971,R.get(v1221,R.num("2")),v1222)),")") end
end
end
local v1250 = R.bin("+","v_",R.call(v947,v1248))
if (R.bin(">",R.call(P["len"],v1222),R.num("5")) and R.call(v936,R.get(v1222,R.num("5")),v1248)) then
v1250 = R.assign(v1250,R.bin("+","v_",R.call(v947,v1248)))
else
local v1251 = R.call(v949,v1222,v1248)
if R.bin("!=",v1251,"") then
v1250 = R.assign(v1250,v1251)
else
local v1252 = R.call(v960,v1248,v1222)
if R.bin("!=",v1252,"") then
v1250 = R.assign(v1250,v1252)
elseif R.call(v939,v1248,v1222) then
v1250 = R.assign(v1250,R.bin("+","simp_",v1248))
elseif R.call(v937,v1248) then
v1250 = R.assign(v1250,R.call(v938,v1248))
end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v972,v1247,v1222)),", "),R.call(v962,v1248)),", "),v1250),R.call(v971,R.get(v1221,R.num("2")),v1222)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v972,v1246,v1222)),R.call(v971,R.get(v1221,R.num("2")),v1222)),")") end
end
if R.bin("==",v1223,"closure") then
do return R.call(v970,v1221,v1222) end
end
if R.bin("==",v1223,"maplit") then
local v1253 = R.get(v1221,R.num("1"))
local v1254 = R.get(v1221,R.num("2"))
local v1255 = R.get(v1221,R.num("3"))
local v1256 = R.list()
local v1257 = R.num("0")
while R.bin("<",v1257,R.call(P["len"],v1254)) do
R.call(P["push_back"],v1256,R.call(v972,R.get(v1254,v1257),v1222))
R.call(P["push_back"],v1256,R.call(v972,R.get(v1255,v1257),v1222))
v1257 = R.assign(v1257,R.bin("+",v1257,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v962,v1253)),",{"),R.call(P["join"],v1256,",")),"})") end
end
if R.bin("==",v1223,"ifexpr") then
do return R.call(v981,v1221,v1222) end
end
if R.bin("==",v1223,"matchexpr") then
do return R.call(v982,v1221,v1222) end
end
if R.bin("==",v1223,"loopexpr") then
do return R.call(v983,v1221,v1222) end
end
if R.bin("==",v1223,"unary") then
local v1258 = R.get(v1221,R.num("1"))
local v1259 = R.call(v972,R.get(v1221,R.num("2")),v1222)
if (R.bin("==",v1258,"not") or R.bin("==",v1258,"!")) then
do return R.bin("+",R.bin("+","(not ",v1259),")") end
end
if R.bin("==",v1258,"-") then
do return R.bin("+",R.bin("+","R.neg(",v1259),")") end
end
do return v1259 end
end
if R.bin("==",v1223,"binary") then
local v1260 = R.get(v1221,R.num("1"))
local v1261 = R.call(v972,R.get(v1221,R.num("2")),v1222)
local v1262 = R.call(v972,R.get(v1221,R.num("3")),v1222)
if (R.bin("==",v1260,"and") or R.bin("==",v1260,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1261)," and "),v1262),")") end
end
if (R.bin("==",v1260,"or") or R.bin("==",v1260,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1261)," or "),v1262),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v962,v1260)),", "),v1261),", "),v1262),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v934["cg_expr"] = v972
v973 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1263 = R.patternArg(A,K,0,"lines")
local v1264 = R.patternArg(A,K,1,"stmts")
local v1265 = R.patternArg(A,K,2,"level")
local v1266 = R.patternArg(A,K,3,"ctx")

do
for v1267 in R.iter(v1264) do
if true then
local v1268 = v1267

R.call(v979,v1263,v1268,v1265,v1266)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v934["cg_body"] = v973
v974 = R.fn("cg_go_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1269 = R.patternArg(A,K,0,"lines")
local v1270 = R.patternArg(A,K,1,"node")
local v1271 = R.patternArg(A,K,2,"level")
local v1272 = R.patternArg(A,K,3,"ctx")

do
local v1273 = R.call(v968,v1271)
if R.bin("==",R.get(v1270,R.num("0")),"call") then
local v1274 = R.get(v1270,R.num("1"))
local v1275 = R.get(v1270,R.num("2"))
if R.bin("==",R.get(v1274,R.num("0")),"field") then
local v1276 = R.get(v1274,R.num("1"))
local v1277 = R.get(v1274,R.num("2"))
local v1278 = R.bin("+","v_",R.call(v947,v1277))
if (R.bin(">",R.call(P["len"],v1272),R.num("5")) and R.call(v936,R.get(v1272,R.num("5")),v1277)) then
v1278 = R.assign(v1278,R.bin("+","v_",R.call(v947,v1277)))
else
local v1279 = R.call(v949,v1272,v1277)
if R.bin("!=",v1279,"") then
v1278 = R.assign(v1278,v1279)
else
local v1280 = R.call(v960,v1277,v1272)
if R.bin("!=",v1280,"") then
v1278 = R.assign(v1278,v1280)
elseif R.call(v939,v1277,v1272) then
v1278 = R.assign(v1278,R.bin("+","simp_",v1277))
elseif R.call(v937,v1277) then
v1278 = R.assign(v1278,R.call(v938,v1277))
end
end
end
R.call(P["push_back"],v1269,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1273,"R.spawn(R.dot, "),R.call(v972,v1276,v1272)),", "),R.call(v962,v1277)),", "),v1278),R.call(v971,v1275,v1272)),")"))
else
R.call(P["push_back"],v1269,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1273,"R.spawn(R.call, "),R.call(v972,v1274,v1272)),R.call(v971,v1275,v1272)),")"))
end
else
R.call(P["push_back"],v1269,R.bin("+",R.bin("+",R.bin("+",v1273,"R.spawn(R.call, "),R.call(v972,v1270,v1272)),")"))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_go_stmt") end)
v934["cg_go_stmt"] = v974
v975 = R.fn("cg_select",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1281 = R.patternArg(A,K,0,"lines")
local v1282 = R.patternArg(A,K,1,"node")
local v1283 = R.patternArg(A,K,2,"level")
local v1284 = R.patternArg(A,K,3,"ctx")

do
local v1285 = R.call(v968,v1283)
local v1286 = R.call(v968,R.bin("+",v1283,R.num("1")))
local v1287 = R.get(v1282,R.num("1"))
R.call(P["push_back"],v1281,R.bin("+",v1285,"do"))
R.call(P["push_back"],v1281,R.bin("+",v1286,"local _cases = {}"))
local v1288 = R.num("1")
local v1289 = false
local v1290 = R.list()
for v1291 in R.iter(v1287) do
if true then
local v1292 = v1291

if R.bin("==",R.get(v1292,R.num("0")),"default") then
v1289 = R.assign(v1289,true)
v1290 = R.assign(v1290,R.get(v1292,R.num("1")))
else
if R.bin("==",R.get(v1292,R.num("0")),"recv") then
R.call(P["push_back"],v1281,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1286,"_cases["),R.call(R["str"],v1288)),"] = {\"recv\", "),R.call(v972,R.get(v1292,R.num("2")),v1284)),"}"))
else
R.call(P["push_back"],v1281,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1286,"_cases["),R.call(R["str"],v1288)),"] = {\"send\", "),R.call(v972,R.get(v1292,R.num("1")),v1284)),", "),R.call(v972,R.get(v1292,R.num("2")),v1284)),"}"))
end
v1288 = R.assign(v1288,R.bin("+",v1288,R.num("1")))
end
end end
local v1293 = "false"
if v1289 then
v1293 = R.assign(v1293,"true")
end
R.call(P["push_back"],v1281,R.bin("+",R.bin("+",R.bin("+",v1286,"local _idx, _val = R.select(_cases, "),v1293),")"))
local v1294 = true
local v1295 = R.num("1")
for v1296 in R.iter(v1287) do
if true then
local v1297 = v1296

if R.bin("!=",R.get(v1297,R.num("0")),"default") then
if v1294 then
R.call(P["push_back"],v1281,R.bin("+",R.bin("+",R.bin("+",v1286,"if _idx == "),R.call(R["str"],v1295))," then"))
v1294 = R.assign(v1294,false)
else
R.call(P["push_back"],v1281,R.bin("+",R.bin("+",R.bin("+",v1286,"elseif _idx == "),R.call(R["str"],v1295))," then"))
end
if (R.bin("==",R.get(v1297,R.num("0")),"recv") and R.bin("!=",R.get(v1297,R.num("1")),"")) then
R.call(P["push_back"],v1281,R.bin("+",R.bin("+",R.bin("+",R.call(v968,R.bin("+",v1283,R.num("2"))),"local v_"),R.call(v947,R.get(v1297,R.num("1"))))," = (function(v) if v==nil then return R.None end return v end)(_val)"))
end
R.call(v973,v1281,R.get(v1297,R.num("3")),R.bin("+",v1283,R.num("2")),v1284)
v1295 = R.assign(v1295,R.bin("+",v1295,R.num("1")))
end
end end
if v1289 then
if v1294 then
R.call(v973,v1281,v1290,R.bin("+",v1283,R.num("1")),v1284)
else
R.call(P["push_back"],v1281,R.bin("+",v1286,"else"))
R.call(v973,v1281,v1290,R.bin("+",v1283,R.num("2")),v1284)
end
end
if (not v1294) then
R.call(P["push_back"],v1281,R.bin("+",v1286,"end"))
end
R.call(P["push_back"],v1281,R.bin("+",v1285,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_select") end)
v934["cg_select"] = v975
v976 = R.fn("cg_target_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1298 = R.patternArg(A,K,0,"node")
local v1299 = R.patternArg(A,K,1,"ctx")

do
local v1300 = R.get(v1298,R.num("0"))
if R.bin("==",v1300,"var") then
do return R.call(v972,v1298,v1299) end
end
if R.bin("==",v1300,"field") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v976,R.get(v1298,R.num("1")),v1299)),", R.atom("),R.call(v962,R.get(v1298,R.num("2")))),"))") end
end
if R.bin("==",v1300,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v976,R.get(v1298,R.num("1")),v1299)),", "),R.call(v972,R.get(v1298,R.num("2")),v1299)),")") end
end
R.call(v295["fail"],"unsupported assignment target")
do return "nil" end

end
return R.None
end end
error("no matching clause for cg_target_get") end)
v934["cg_target_get"] = v976
v977 = R.fn("actor_param_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","ctx"},false,false) then
local v1301 = R.patternArg(A,K,0,"params")
local v1302 = R.patternArg(A,K,1,"ctx")

do
local v1303 = R.list()
for v1304 in R.iter(v1301) do
if true then
local v1305 = v1304

R.call(v941,v1305,v1303)
end end
local v1306 = R.call(v954,v1302,v1303)
local v1307 = R.list()
for v1308 in R.iter(v1301) do
if true then
local v1309 = v1308

R.call(P["push_back"],v1307,R.call(v986,v1309))
end end
local v1310 = R.bin("+",R.bin("+","{",R.call(P["join"],v1307,", ")),"}")
local v1311 = R.list(R.bin("+",R.bin("+","R.patternArgs(A,K,",v1310),",false,false)"))
local v1312 = R.list()
local v1313 = R.list()
local v1314 = R.num("0")
while R.bin("<",v1314,R.call(P["len"],v1301)) do
local v1315 = R.call(v986,R.get(v1301,v1314))
local v1316 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1314)),", "),v1315),")")
local v1317 = R.call(v987,R.get(v1301,v1314),v1316,v1313,v1306)
if R.bin("!=",R.get(v1317,R.num("0")),"true") then
R.call(P["push_back"],v1311,R.get(v1317,R.num("0")))
end
for v1318 in R.iter(R.get(v1317,R.num("1"))) do
if true then
local v1319 = v1318

R.call(P["push_back"],v1312,v1319)
end end
v1314 = R.assign(v1314,R.bin("+",v1314,R.num("1")))
end
do return R.list(R.call(P["join"],v1311," and "),v1312,v1306) end

end
return R.None
end end
error("no matching clause for actor_param_code") end)
v934["actor_param_code"] = v977
v978 = R.fn("cg_actor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx","target"},false,false) then
local v1320 = R.patternArg(A,K,0,"lines")
local v1321 = R.patternArg(A,K,1,"node")
local v1322 = R.patternArg(A,K,2,"level")
local v1323 = R.patternArg(A,K,3,"ctx")
local v1324 = R.patternArg(A,K,4,"target")

do
local v1325 = R.get(v1321,R.num("1"))
local v1326 = R.get(v1321,R.num("2"))
local v1327 = R.get(v1321,R.num("3"))
local v1328 = R.get(v1321,R.num("4"))
local v1329 = R.call(v968,v1322)
local v1330 = R.call(v968,R.bin("+",v1322,R.num("1")))
local v1331 = R.call(v968,R.bin("+",v1322,R.num("2")))
local v1332 = R.call(v968,R.bin("+",v1322,R.num("3")))
local v1333 = R.call(v977,v1326,v1323)
local v1334 = R.get(v1333,R.num("0"))
local v1335 = R.get(v1333,R.num("1"))
local v1336 = R.get(v1333,R.num("2"))
R.call(P["push_back"],v1320,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1329,v1324)," = R.actor_def("),R.call(v962,v1325)),", R.fn("),R.call(v962,R.bin("+",v1325,".init"))),", function(...)"))
R.call(P["push_back"],v1320,R.bin("+",v1330,"local A,K=R.args(...)"))
R.call(P["push_back"],v1320,R.bin("+",v1330,"do local G={}"))
R.call(P["push_back"],v1320,R.bin("+",R.bin("+",R.bin("+",v1330,"if "),v1334)," then"))
for v1337 in R.iter(v1335) do
if true then
local v1338 = v1337

R.call(P["push_back"],v1320,R.bin("+",v1331,v1338))
end end
R.call(P["push_back"],v1320,R.bin("+",v1331,"local _state = R.map(\"\",{})"))
for v1339 in R.iter(v1327) do
if true then
local v1340 = v1339

local v1341 = R.get(v1340,R.num("0"))
local v1342 = R.get(v1340,R.num("1"))
local v1343 = R.call(v972,R.get(v1340,R.num("2")),v1336)
if R.bin(">",R.call(P["len"],v1342),R.num("0")) then
local v1344 = R.call(v800["type_encode"],v1342,R.call(v946,v1336,R.num("9")),R.call(v946,v1336,R.num("7")))
local v1345 = R.call(v800["type_display"],v1342,R.call(v946,v1336,R.num("9")),R.call(v946,v1336,R.num("7")))
v1343 = R.assign(v1343,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1343),", "),R.call(v962,v1344)),", nil, "),R.call(v962,v1345)),")"))
end
R.call(P["push_back"],v1320,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1331,"R.set(_state, R.atom("),R.call(v962,v1341)),"), "),v1343),")"))
R.call(v950,v1336,v1341,R.call(v956,v1341))
end end
R.call(P["push_back"],v1320,R.bin("+",v1331,"return _state"))
R.call(P["push_back"],v1320,R.bin("+",v1330,"end"))
R.call(P["push_back"],v1320,R.bin("+",v1330,"end"))
R.call(P["push_back"],v1320,R.bin("+",R.bin("+",R.bin("+",v1330,"error("),R.call(v962,R.bin("+","no matching actor constructor for ",v1325))),")"))
R.call(P["push_back"],v1320,R.bin("+",R.bin("+",R.bin("+",v1329,"end), R.fn("),R.call(v962,R.bin("+",v1325,".handler"))),", function(_state, _msg)"))
local v1346 = R.call(v958,v1327)
local v1347 = R.list()
for v1348 in R.iter(v1328) do
if true then
local v1349 = v1348

R.call(v941,R.get(v1349,R.num("0")),v1347)
if R.bin(">",R.call(P["len"],R.get(v1349,R.num("1"))),R.num("0")) then
R.call(v942,R.get(R.get(v1349,R.num("1")),R.num("0")),v1347)
end
R.call(v944,R.get(v1349,R.num("2")),v1346,v1347)
end end
local v1350 = R.call(v954,v1323,v1347)
R.set(v1350,R.num("16"),v1346)
for v1351 in R.iter(v1346) do
if true then
local v1352 = v1351

R.call(v950,v1350,v1352,R.call(v956,v1352))
end end
for v1353 in R.iter(v1328) do
if true then
local v1354 = v1353

local v1355 = R.get(v1354,R.num("0"))
local v1356 = R.get(v1354,R.num("1"))
local v1357 = R.get(v1354,R.num("2"))
local v1358 = R.list()
local v1359 = R.call(v987,v1355,"_msg",v1358,v1350)
R.call(P["push_back"],v1320,R.bin("+",v1330,"do local G={}"))
R.call(P["push_back"],v1320,R.bin("+",R.bin("+",R.bin("+",v1330,"if "),R.get(v1359,R.num("0")))," then"))
for v1360 in R.iter(R.get(v1359,R.num("1"))) do
if true then
local v1361 = v1360

R.call(P["push_back"],v1320,R.bin("+",v1331,v1361))
end end
if R.bin(">",R.call(P["len"],v1356),R.num("0")) then
R.call(P["push_back"],v1320,R.bin("+",R.bin("+",R.bin("+",v1331,"if "),R.call(v972,R.get(v1356,R.num("0")),v1350))," then"))
R.call(v973,v1320,v1357,R.bin("+",v1322,R.num("3")),v1350)
R.call(P["push_back"],v1320,R.bin("+",v1332,"do return R.None end"))
R.call(P["push_back"],v1320,R.bin("+",v1331,"end"))
else
R.call(v973,v1320,v1357,R.bin("+",v1322,R.num("2")),v1350)
R.call(P["push_back"],v1320,R.bin("+",v1331,"do return R.None end"))
end
R.call(P["push_back"],v1320,R.bin("+",v1330,"end"))
R.call(P["push_back"],v1320,R.bin("+",v1330,"end"))
end end
R.call(P["push_back"],v1320,R.bin("+",R.bin("+",R.bin("+",v1330,"error("),R.call(v962,R.bin("+",R.bin("+","unhandled actor message for ",v1325),": ")))," .. R.str(_msg))"))
R.call(P["push_back"],v1320,R.bin("+",v1329,"end))"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_actor") end)
v934["cg_actor"] = v978
v979 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1362 = R.patternArg(A,K,0,"lines")
local v1363 = R.patternArg(A,K,1,"node")
local v1364 = R.patternArg(A,K,2,"level")
local v1365 = R.patternArg(A,K,3,"ctx")

do
local v1366 = R.call(v968,v1364)
local v1367 = R.get(v1363,R.num("0"))
if R.bin("==",v1367,"decl") then
if R.bin("==",v1364,R.num("0")) then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"v_"),R.call(v947,R.get(v1363,R.num("1"))))," = "),R.call(v972,R.get(v1363,R.num("2")),v1365)))
else
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"local v_"),R.call(v947,R.get(v1363,R.num("1"))))," = "),R.call(v972,R.get(v1363,R.num("2")),v1365)))
end
elseif R.bin("==",v1367,"decl_typed") then
local v1368 = R.call(v800["type_encode"],R.get(v1363,R.num("2")),R.call(v946,v1365,R.num("9")),R.call(v946,v1365,R.num("7")))
local v1369 = R.call(v800["type_display"],R.get(v1363,R.num("2")),R.call(v946,v1365,R.num("9")),R.call(v946,v1365,R.num("7")))
local v1370 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v972,R.get(v1363,R.num("3")),v1365)),","),R.call(v962,v1368)),",nil,"),R.call(v962,v1369)),")")
if R.bin("==",v1364,R.num("0")) then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"v_"),R.call(v947,R.get(v1363,R.num("1"))))," = "),v1370))
else
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"local v_"),R.call(v947,R.get(v1363,R.num("1"))))," = "),v1370))
end
elseif R.bin("==",v1367,"destructure") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",v1366,"local _destructure = "),R.call(v972,R.get(v1363,R.num("2")),v1365)))
local v1371 = R.list()
local v1372 = R.call(v987,R.get(v1363,R.num("1")),"_destructure",v1371,v1365)
if R.bin("!=",R.get(v1372,R.num("0")),"true") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"if not ("),R.get(v1372,R.num("0"))),") then error("),R.call(v962,"pattern match failed")),") end"))
end
for v1373 in R.iter(R.get(v1372,R.num("1"))) do
if true then
local v1374 = v1373

R.call(P["push_back"],v1362,R.bin("+",v1366,v1374))
end end
elseif R.bin("==",v1367,"labeled") then
R.call(P["push_back"],v1362,R.bin("+",v1366,"do"))
R.call(P["push_back"],v1362,R.bin("+",v1366,"    local unused = (function()"))
local v1375 = R.call(v955,v1365,R.get(v1363,R.num("1")))
R.call(v973,v1362,R.get(v1363,R.num("2")),R.bin("+",v1364,R.num("2")),v1375)
R.call(P["push_back"],v1362,R.bin("+",v1366,"    end)()"))
R.call(P["push_back"],v1362,R.bin("+",v1366,"end"))
elseif R.bin("==",v1367,"break_label") then
if R.call(v959,v1365,R.get(v1363,R.num("1"))) then
R.call(P["push_back"],v1362,R.bin("+",v1366,"do return end"))
else
R.call(v295["fail"],R.bin("+","unknown break label ",R.get(v1363,R.num("1"))))
end
elseif R.bin("==",v1367,"assign") then
local v1376 = R.get(v1363,R.num("1"))
if R.bin("==",R.get(v1376,R.num("0")),"var") then
local v1377 = R.get(v1376,R.num("1"))
if ((not (R.bin(">",R.call(P["len"],v1365),R.num("5")) and R.call(v936,R.get(v1365,R.num("5")),v1377))) and R.call(v957,v1365,v1377)) then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"R.set(_state, R.atom("),R.call(v962,v1377)),"), "),R.call(v972,R.get(v1363,R.num("2")),v1365)),")"))
else
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"v_"),R.call(v947,v1377))," = "),R.call(v972,R.get(v1363,R.num("2")),v1365)))
end
elseif R.bin("==",R.get(v1376,R.num("0")),"index") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"R.set("),R.call(v976,R.get(v1376,R.num("1")),v1365)),", "),R.call(v972,R.get(v1376,R.num("2")),v1365)),", "),R.call(v972,R.get(v1363,R.num("2")),v1365)),")"))
elseif R.bin("==",R.get(v1376,R.num("0")),"field") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"R.set("),R.call(v976,R.get(v1376,R.num("1")),v1365)),", R.atom("),R.call(v962,R.get(v1376,R.num("2")))),"), "),R.call(v972,R.get(v1363,R.num("2")),v1365)),")"))
else
R.call(v295["fail"],"unsupported assignment target")
end
elseif R.bin("==",v1367,"expr") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"do local unused = "),R.call(v972,R.get(v1363,R.num("1")),v1365))," end"))
elseif R.bin("==",v1367,"return") then
local v1378 = R.call(v972,R.get(v1363,R.num("1")),v1365)
if R.bin(">",R.call(P["len"],R.call(v946,v1365,R.num("8"))),R.num("0")) then
local v1379 = R.call(v800["type_encode"],R.get(v1365,R.num("8")),R.call(v946,v1365,R.num("9")),R.call(v946,v1365,R.num("7")))
local v1380 = R.call(v800["type_display"],R.get(v1365,R.num("8")),R.call(v946,v1365,R.num("9")),R.call(v946,v1365,R.num("7")))
v1378 = R.assign(v1378,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1378),","),R.call(v962,v1379)),",G,"),R.call(v962,v1380)),")"))
end
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"do return "),v1378)," end"))
elseif R.bin("==",v1367,"break") then
R.call(P["push_back"],v1362,R.bin("+",v1366,"do break end"))
elseif R.bin("==",v1367,"break_value") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"do _result = "),R.call(v972,R.get(v1363,R.num("1")),v1365)),"; break end"))
elseif R.bin("==",v1367,"send") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1366,"R.send("),R.call(v972,R.get(v1363,R.num("1")),v1365)),", "),R.call(v972,R.get(v1363,R.num("2")),v1365)),")"))
elseif R.bin("==",v1367,"go") then
R.call(v974,v1362,R.get(v1363,R.num("1")),v1364,v1365)
elseif R.bin("==",v1367,"yield") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"emitValue("),R.call(v972,R.get(v1363,R.num("1")),v1365)),")"))
elseif R.bin("==",v1367,"select") then
R.call(v975,v1362,v1363,v1364,v1365)
elseif R.bin("==",v1367,"if") then
local v1381 = R.get(v1363,R.num("1"))
local v1382 = R.get(v1363,R.num("2"))
local v1383 = true
for v1384 in R.iter(v1381) do
if true then
local v1385 = v1384

if v1383 then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"if "),R.call(v972,R.get(v1385,R.num("0")),v1365))," then"))
v1383 = R.assign(v1383,false)
else
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"elseif "),R.call(v972,R.get(v1385,R.num("0")),v1365))," then"))
end
R.call(v973,v1362,R.get(v1385,R.num("1")),R.bin("+",v1364,R.num("1")),v1365)
end end
if R.bin(">",R.call(P["len"],v1382),R.num("0")) then
R.call(P["push_back"],v1362,R.bin("+",v1366,"else"))
R.call(v973,v1362,v1382,R.bin("+",v1364,R.num("1")),v1365)
end
R.call(P["push_back"],v1362,R.bin("+",v1366,"end"))
elseif R.bin("==",v1367,"while") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"while "),R.call(v972,R.get(v1363,R.num("1")),v1365))," do"))
R.call(v973,v1362,R.get(v1363,R.num("2")),R.bin("+",v1364,R.num("1")),v1365)
R.call(P["push_back"],v1362,R.bin("+",v1366,"end"))
elseif R.bin("==",v1367,"for") then
local v1386 = R.call(v972,R.get(v1363,R.num("2")),v1365)
if (R.bin(">",R.call(P["len"],v1363),R.num("4")) and R.get(v1363,R.num("4"))) then
v1386 = R.assign(v1386,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1386),")"))
end
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"for _item in R.iter("),v1386),") do"))
local v1387 = R.list()
local v1388 = R.call(v987,R.get(v1363,R.num("1")),"_item",v1387,v1365)
if R.bin("!=",R.get(v1388,R.num("0")),"true") then
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"    if "),R.get(v1388,R.num("0")))," then"))
for v1389 in R.iter(R.get(v1388,R.num("1"))) do
if true then
local v1390 = v1389

R.call(P["push_back"],v1362,R.bin("+",R.bin("+",v1366,"        "),v1390))
end end
R.call(v973,v1362,R.get(v1363,R.num("3")),R.bin("+",v1364,R.num("2")),v1365)
R.call(P["push_back"],v1362,R.bin("+",v1366,"    end"))
else
for v1391 in R.iter(R.get(v1388,R.num("1"))) do
if true then
local v1392 = v1391

R.call(P["push_back"],v1362,R.bin("+",R.bin("+",v1366,"    "),v1392))
end end
R.call(v973,v1362,R.get(v1363,R.num("3")),R.bin("+",v1364,R.num("1")),v1365)
end
R.call(P["push_back"],v1362,R.bin("+",v1366,"end"))
elseif (R.bin("==",v1367,"fun") or R.bin("==",v1367,"op")) then
if R.bin("==",R.get(v1363,R.num("0")),"fun") then
local v1393 = R.bin("+","v_",R.call(v947,R.get(v1363,R.num("1"))))
R.call(v940,R.get(v1365,R.num("5")),R.get(v1363,R.num("1")))
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",v1366,"local "),v1393))
R.call(v995,v1362,v1363,v1393,v1365)
end
elseif R.bin("==",v1367,"mod") then
local v1394 = R.call(v951,v1365,R.get(v1363,R.num("1")))
if R.bin("==",v1394,"") then
v1394 = R.assign(v1394,R.call(v953,v1365,"mod"))
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",v1366,"local "),v1394))
end
R.call(v950,v1365,R.get(v1363,R.num("1")),v1394)
R.call(P["push_back"],v1362,R.bin("+",v1366,"do"))
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",R.bin("+",v1366,"    "),v1394)," = {__module=true}"))
local v1395 = R.list()
R.call(v943,R.get(v1363,R.num("2")),v1395)
local v1396 = R.call(v954,v1365,v1395)
R.set(v1396,R.num("12"),R.list())
R.call(v994,v1362,v1394,R.get(v1363,R.num("2")),R.bin("+",v1364,R.num("1")),v1396)
R.call(P["push_back"],v1362,R.bin("+",v1366,"end"))
elseif R.bin("==",v1367,"actor") then
local v1397 = R.bin("+","v_",R.call(v947,R.get(v1363,R.num("1"))))
R.call(v940,R.get(v1365,R.num("5")),R.get(v1363,R.num("1")))
R.call(P["push_back"],v1362,R.bin("+",R.bin("+",v1366,"local "),v1397))
R.call(v978,v1362,v1363,v1364,v1365,v1397)
elseif R.bin("==",v1367,"use") then
R.call(v993,R.get(v1363,R.num("1")),v1365)
elseif R.bin("==",v1367,"use_legacy") then
do return R["None"] end
elseif R.bin("==",v1367,"typedef") then
do return R["None"] end
else
R.call(v295["fail"],R.bin("+","unsupported statement ",v1367))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v934["cg_stmt"] = v979
v980 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1398 = R.patternArg(A,K,0,"lines")
local v1399 = R.patternArg(A,K,1,"stmts")
local v1400 = R.patternArg(A,K,2,"level")
local v1401 = R.patternArg(A,K,3,"ctx")

do
local v1402 = R.num("0")
while R.bin("<",v1402,R.call(P["len"],v1399)) do
if (R.bin("==",v1402,R.bin("-",R.call(P["len"],v1399),R.num("1"))) and R.bin("==",R.get(R.get(v1399,v1402),R.num("0")),"expr")) then
R.call(P["push_back"],v1398,R.bin("+",R.bin("+",R.bin("+",R.call(v968,v1400),"do return "),R.call(v972,R.get(R.get(v1399,v1402),R.num("1")),v1401))," end"))
else
R.call(v979,v1398,R.get(v1399,v1402),v1400,v1401)
end
v1402 = R.assign(v1402,R.bin("+",v1402,R.num("1")))
end
R.call(P["push_back"],v1398,R.bin("+",R.call(v968,v1400),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v934["cg_branch_body"] = v980
v981 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1403 = R.patternArg(A,K,0,"node")
local v1404 = R.patternArg(A,K,1,"ctx")

do
local v1405 = R.list("(function()")
local v1406 = R.get(v1403,R.num("1"))
local v1407 = R.get(v1403,R.num("2"))
local v1408 = true
for v1409 in R.iter(v1406) do
if true then
local v1410 = v1409

if v1408 then
R.call(P["push_back"],v1405,R.bin("+",R.bin("+","    if ",R.call(v972,R.get(v1410,R.num("0")),v1404))," then"))
v1408 = R.assign(v1408,false)
else
R.call(P["push_back"],v1405,R.bin("+",R.bin("+","    elseif ",R.call(v972,R.get(v1410,R.num("0")),v1404))," then"))
end
R.call(v980,v1405,R.get(v1410,R.num("1")),R.num("2"),v1404)
end end
if R.bin(">",R.call(P["len"],v1407),R.num("0")) then
R.call(P["push_back"],v1405,"    else")
R.call(v980,v1405,v1407,R.num("2"),v1404)
end
R.call(P["push_back"],v1405,"    end")
R.call(P["push_back"],v1405,"    do return R.None end")
R.call(P["push_back"],v1405,"end)()")
do return R.call(P["join"],v1405,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v934["cg_if_expr"] = v981
v982 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1411 = R.patternArg(A,K,0,"node")
local v1412 = R.patternArg(A,K,1,"ctx")

do
local v1413 = R.list("(function()")
local v1414 = R.get(v1411,R.num("1"))
local v1415 = R.call(v972,R.get(v1414,R.num("0")),v1412)
if R.bin(">",R.call(P["len"],v1414),R.num("1")) then
local v1416 = R.list()
for v1417 in R.iter(v1414) do
if true then
local v1418 = v1417

R.call(P["push_back"],v1416,R.call(v972,v1418,v1412))
end end
v1415 = R.assign(v1415,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1416,", ")),")"))
end
R.call(P["push_back"],v1413,R.bin("+","    local _match_val = ",v1415))
for v1419 in R.iter(R.get(v1411,R.num("2"))) do
if true then
local v1420 = v1419

local v1421 = R.get(v1420,R.num("0"))
local v1422 = R.get(v1420,R.num("1"))
local v1423 = R.get(v1420,R.num("2"))
local v1424 = R.list()
local v1425 = R.call(v987,v1421,"_match_val",v1424,v1412)
local v1426 = R.get(v1425,R.num("0"))
local v1427 = R.get(v1425,R.num("1"))
R.call(P["push_back"],v1413,R.bin("+",R.bin("+","    if ",v1426)," then"))
for v1428 in R.iter(v1427) do
if true then
local v1429 = v1428

R.call(P["push_back"],v1413,R.bin("+","        ",v1429))
end end
if R.bin(">",R.call(P["len"],v1422),R.num("0")) then
R.call(P["push_back"],v1413,R.bin("+",R.bin("+","        if ",R.call(v972,R.get(v1422,R.num("0")),v1412))," then"))
R.call(v980,v1413,v1423,R.num("3"),v1412)
R.call(P["push_back"],v1413,"        end")
else
R.call(v980,v1413,v1423,R.num("2"),v1412)
end
R.call(P["push_back"],v1413,"    end")
end end
R.call(P["push_back"],v1413,"    do return R.None end")
R.call(P["push_back"],v1413,"end)()")
do return R.call(P["join"],v1413,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v934["cg_match_expr"] = v982
v983 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1430 = R.patternArg(A,K,0,"node")
local v1431 = R.patternArg(A,K,1,"ctx")

do
local v1432 = R.list("(function()","    local _result = R.None")
local v1433 = R.get(v1430,R.num("1"))
local v1434 = R.get(v1430,R.num("2"))
local v1435 = R.get(v1430,R.num("3"))
local v1436 = R.get(v1430,R.num("4"))
local v1437 = R.get(v1430,R.num("5"))
if R.bin("==",v1433,"while") then
R.call(P["push_back"],v1432,R.bin("+",R.bin("+","    while ",R.call(v972,v1434,v1431))," do"))
R.call(v973,v1432,v1437,R.num("2"),v1431)
R.call(P["push_back"],v1432,"    end")
elseif R.bin("==",v1433,"loop") then
R.call(P["push_back"],v1432,"    while true do")
R.call(v973,v1432,v1437,R.num("2"),v1431)
R.call(P["push_back"],v1432,"    end")
else
local v1438 = R.call(v972,v1436,v1431)
if R.bin("==",v1433,"efor") then
v1438 = R.assign(v1438,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1438),")"))
end
R.call(P["push_back"],v1432,R.bin("+",R.bin("+","    for _item in R.iter(",v1438),") do"))
local v1439 = R.list()
local v1440 = R.call(v987,v1435,"_item",v1439,v1431)
local v1441 = R.get(v1440,R.num("0"))
local v1442 = R.get(v1440,R.num("1"))
if R.bin("!=",v1441,"true") then
R.call(P["push_back"],v1432,R.bin("+",R.bin("+","        if ",v1441)," then"))
for v1443 in R.iter(v1442) do
if true then
local v1444 = v1443

R.call(P["push_back"],v1432,R.bin("+","            ",v1444))
end end
R.call(v973,v1432,v1437,R.num("3"),v1431)
R.call(P["push_back"],v1432,"        end")
else
for v1445 in R.iter(v1442) do
if true then
local v1446 = v1445

R.call(P["push_back"],v1432,R.bin("+","        ",v1446))
end end
R.call(v973,v1432,v1437,R.num("2"),v1431)
end
R.call(P["push_back"],v1432,"    end")
end
R.call(P["push_back"],v1432,"    do return _result end")
R.call(P["push_back"],v1432,"end)()")
do return R.call(P["join"],v1432,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v934["cg_loop_expr"] = v983
v984 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v1447 = R.patternArg(A,K,0,"seen")
local v1448 = R.patternArg(A,K,1,"name")

do
for v1449 in R.iter(v1447) do
if true then
local v1450 = v1449

if R.bin("==",R.get(v1450,R.num("0")),v1448) then
do return R.get(v1450,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v934["seen_find"] = v984
v985 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1451 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v1451,R.num("0")),"pann") then
do return R.call(v985,R.get(v1451,R.num("1"))) end
end
do return v1451 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v934["unwrap_pattern"] = v985
v986 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1452 = R.patternArg(A,K,0,"pat")

do
local v1453 = R.call(v985,v1452)
if R.bin("==",R.get(v1453,R.num("0")),"pvar") then
do return R.call(v962,R.get(v1453,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v934["pat_arg_name"] = v986
v987 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v1454 = R.patternArg(A,K,0,"pat")
local v1455 = R.patternArg(A,K,1,"val")
local v1456 = R.patternArg(A,K,2,"seen")
local v1457 = R.patternArg(A,K,3,"ctx")

do
local v1458 = R.get(v1454,R.num("0"))
if R.bin("==",v1458,"pann") then
local v1459 = R.call(v800["type_encode"],R.get(v1454,R.num("2")),R.call(v946,v1457,R.num("9")),R.call(v946,v1457,R.num("7")))
local v1460 = R.call(v987,R.get(v1454,R.num("1")),v1455,v1456,v1457)
local v1461 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v1455),", "),R.call(v962,v1459)),", G)")
if R.bin("!=",R.get(v1460,R.num("0")),"true") then
v1461 = R.assign(v1461,R.bin("+",R.bin("+",v1461," and "),R.get(v1460,R.num("0"))))
end
do return R.list(v1461,R.get(v1460,R.num("1"))) end
end
if R.bin("==",v1458,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v1458,"pvar") then
local v1462 = R.get(v1454,R.num("1"))
local v1463 = R.call(v984,v1456,v1462)
if R.bin("!=",v1463,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1455),", "),v1463),")"),R.list()) end
end
R.call(P["push_back"],v1456,R.list(v1462,v1455))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",R.call(v947,v1462))," = "),v1455))) end
end
if R.bin("==",v1458,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1455),", "),R.call(v972,R.get(v1454,R.num("1")),v1457)),")"),R.list()) end
end
if R.bin("==",v1458,"pprefix") then
local v1464 = R.call(v972,R.get(v1454,R.num("1")),v1457)
local v1465 = R.call(v987,R.get(v1454,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v1455),", "),v1464),")"),v1456,v1457)
local v1466 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v1455),", "),v1464),")")
if R.bin("!=",R.get(v1465,R.num("0")),"true") then
v1466 = R.assign(v1466,R.bin("+",R.bin("+",v1466," and "),R.get(v1465,R.num("0"))))
end
do return R.list(v1466,R.get(v1465,R.num("1"))) end
end
if R.bin("==",v1458,"plist") then
local v1467 = R.get(v1454,R.num("1"))
local v1468 = R.get(v1454,R.num("2"))
local v1469 = R.list()
local v1470 = R.list()
if R.bin(">",R.call(P["len"],v1468),R.num("0")) then
R.call(P["push_back"],v1469,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v1455),", "),R.call(R["str"],R.call(P["len"],v1467))),")"))
else
R.call(P["push_back"],v1469,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1455),", "),R.call(v962,"List")),", "),R.call(R["str"],R.call(P["len"],v1467))),")"))
end
R.call(P["push_back"],v1469,R.bin("+",R.bin("+","R.patternShape(",v1455),", false)"))
local v1471 = R.num("0")
for v1472 in R.iter(v1467) do
if true then
local v1473 = v1472

local v1474 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1455),", "),R.call(R["str"],v1471)),")")
local v1475 = R.call(v987,v1473,v1474,v1456,v1457)
if R.bin("!=",R.get(v1475,R.num("0")),"true") then
R.call(P["push_back"],v1469,R.get(v1475,R.num("0")))
end
for v1476 in R.iter(R.get(v1475,R.num("1"))) do
if true then
local v1477 = v1476

R.call(P["push_back"],v1470,v1477)
end end
v1471 = R.assign(v1471,R.bin("+",v1471,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1468),R.num("0")) then
local v1478 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v1455),", "),R.call(R["str"],R.call(P["len"],v1467))),")")
local v1479 = R.call(v987,R.get(v1468,R.num("0")),v1478,v1456,v1457)
if R.bin("!=",R.get(v1479,R.num("0")),"true") then
R.call(P["push_back"],v1469,R.get(v1479,R.num("0")))
end
for v1480 in R.iter(R.get(v1479,R.num("1"))) do
if true then
local v1481 = v1480

R.call(P["push_back"],v1470,v1481)
end end
end
do return R.list(R.call(P["join"],v1469," and "),v1470) end
end
if (R.bin("==",v1458,"ptag") or R.bin("==",v1458,"ptuple")) then
local v1482 = "Tuple"
local v1483 = false
if R.bin("==",v1458,"ptag") then
v1482 = R.assign(v1482,R.get(v1454,R.num("1")))
v1483 = R.assign(v1483,true)
end
local v1484 = R.list()
if R.bin("==",v1458,"ptag") then
v1484 = R.assign(v1484,R.get(v1454,R.num("2")))
else
v1484 = R.assign(v1484,R.get(v1454,R.num("1")))
end
local v1485 = R.list()
local v1486 = R.list()
R.call(P["push_back"],v1485,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1455),", "),R.call(v962,v1482)),", "),R.call(R["str"],R.call(P["len"],v1484))),")"))
if v1483 then
R.call(P["push_back"],v1485,R.bin("+",R.bin("+","R.patternShape(",v1455),", true)"))
else
R.call(P["push_back"],v1485,R.bin("+",R.bin("+","R.patternShape(",v1455),", false)"))
end
local v1487 = R.num("0")
for v1488 in R.iter(v1484) do
if true then
local v1489 = v1488

local v1490 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1455),", "),R.call(R["str"],v1487)),")")
local v1491 = R.call(v987,v1489,v1490,v1456,v1457)
if R.bin("!=",R.get(v1491,R.num("0")),"true") then
R.call(P["push_back"],v1485,R.get(v1491,R.num("0")))
end
for v1492 in R.iter(R.get(v1491,R.num("1"))) do
if true then
local v1493 = v1492

R.call(P["push_back"],v1486,v1493)
end end
v1487 = R.assign(v1487,R.bin("+",v1487,R.num("1")))
end end
do return R.list(R.call(P["join"],v1485," and "),v1486) end
end
if R.bin("==",v1458,"pmap") then
local v1494 = R.get(v1454,R.num("1"))
local v1495 = R.get(v1454,R.num("2"))
local v1496 = R.get(v1454,R.num("3"))
local v1497 = R.list()
local v1498 = R.list()
R.call(P["push_back"],v1497,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v1455),", "),R.call(v962,v1494)),")"))
local v1499 = R.num("0")
while R.bin("<",v1499,R.call(P["len"],v1495)) do
local v1500 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1455),", "),R.call(v972,R.get(v1495,v1499),v1457)),")")
R.call(P["push_back"],v1497,R.bin("+",v1500," ~= nil"))
local v1501 = R.call(v987,R.get(v1496,v1499),v1500,v1456,v1457)
if R.bin("!=",R.get(v1501,R.num("0")),"true") then
R.call(P["push_back"],v1497,R.get(v1501,R.num("0")))
end
for v1502 in R.iter(R.get(v1501,R.num("1"))) do
if true then
local v1503 = v1502

R.call(P["push_back"],v1498,v1503)
end end
v1499 = R.assign(v1499,R.bin("+",v1499,R.num("1")))
end
do return R.list(R.call(P["join"],v1497," and "),v1498) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v934["pat_code"] = v987
v988 = R.fn("stmts_have_yield",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1504 = R.patternArg(A,K,0,"stmts")

do
for v1505 in R.iter(v1504) do
if true then
local v1506 = v1505

local v1507 = R.get(v1506,R.num("0"))
if R.bin("==",v1507,"yield") then
do return true end
end
if R.bin("==",v1507,"if") then
for v1508 in R.iter(R.get(v1506,R.num("1"))) do
if true then
local v1509 = v1508

if R.call(v988,R.get(v1509,R.num("1"))) then
do return true end
end
end end
if R.call(v988,R.get(v1506,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1507,"while") then
if R.call(v988,R.get(v1506,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1507,"for") then
if R.call(v988,R.get(v1506,R.num("3"))) then
do return true end
end
elseif R.bin("==",v1507,"labeled") then
if R.call(v988,R.get(v1506,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1507,"select") then
for v1510 in R.iter(R.get(v1506,R.num("1"))) do
if true then
local v1511 = v1510

if (R.bin("==",R.get(v1511,R.num("0")),"recv") or R.bin("==",R.get(v1511,R.num("0")),"send")) then
if R.call(v988,R.get(v1511,R.num("3"))) then
do return true end
end
elseif R.call(v988,R.get(v1511,R.num("1"))) then
do return true end
end
end end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for stmts_have_yield") end)
v934["stmts_have_yield"] = v988
v989 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v1512 = R.patternArg(A,K,0,"lines")
local v1513 = R.patternArg(A,K,1,"clause")
local v1514 = R.patternArg(A,K,2,"level")
local v1515 = R.patternArg(A,K,3,"ctx")

do
local v1516 = R.get(v1513,R.num("0"))
local v1517 = R.get(v1513,R.num("2"))
local v1518 = R.get(v1513,R.num("3"))
local v1519 = R.list()
local v1520 = R.list()
if R.bin(">",R.call(P["len"],v1513),R.num("6")) then
v1519 = R.assign(v1519,R.get(v1513,R.num("6")))
end
if R.bin(">",R.call(P["len"],v1513),R.num("7")) then
v1520 = R.assign(v1520,R.get(v1513,R.num("7")))
end
local v1521 = R.list()
for v1522 in R.iter(v1516) do
if true then
local v1523 = v1522

R.call(P["push_back"],v1521,R.call(v986,v1523))
end end
local v1524 = R.bin("+",R.bin("+","{",R.call(P["join"],v1521,", ")),"}")
local v1525 = R.list()
local v1526 = R.list()
local v1527 = R.list()
local v1528 = "false"
if R.bin(">",R.call(P["len"],v1519),R.num("0")) then
v1528 = R.assign(v1528,"true")
end
local v1529 = "false"
if R.bin(">",R.call(P["len"],v1520),R.num("0")) then
v1529 = R.assign(v1529,"true")
end
R.call(P["push_back"],v1525,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1524),","),v1528),","),v1529),")"))
local v1530 = R.num("0")
for v1531 in R.iter(v1516) do
if true then
local v1532 = v1531

local v1533 = R.call(v986,v1532)
local v1534 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1530)),", "),v1533),")")
local v1535 = R.call(v987,v1532,v1534,v1527,v1515)
if R.bin("!=",R.get(v1535,R.num("0")),"true") then
R.call(P["push_back"],v1525,R.get(v1535,R.num("0")))
end
for v1536 in R.iter(R.get(v1535,R.num("1"))) do
if true then
local v1537 = v1536

R.call(P["push_back"],v1526,v1537)
end end
v1530 = R.assign(v1530,R.bin("+",v1530,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1519),R.num("0")) then
local v1538 = R.call(v987,v1519,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1516))),")"),v1527,v1515)
if R.bin("!=",R.get(v1538,R.num("0")),"true") then
R.call(P["push_back"],v1525,R.get(v1538,R.num("0")))
end
for v1539 in R.iter(R.get(v1538,R.num("1"))) do
if true then
local v1540 = v1539

R.call(P["push_back"],v1526,v1540)
end end
end
if R.bin(">",R.call(P["len"],v1520),R.num("0")) then
local v1541 = R.call(v987,v1520,R.bin("+",R.bin("+","R.patternKeys(K,",v1524),")"),v1527,v1515)
if R.bin("!=",R.get(v1541,R.num("0")),"true") then
R.call(P["push_back"],v1525,R.get(v1541,R.num("0")))
end
for v1542 in R.iter(R.get(v1541,R.num("1"))) do
if true then
local v1543 = v1542

R.call(P["push_back"],v1526,v1543)
end end
end
local v1544 = R.call(v968,v1514)
local v1545 = R.call(v968,R.bin("+",v1514,R.num("1")))
local v1546 = R.call(v968,R.bin("+",v1514,R.num("2")))
R.call(P["push_back"],v1512,R.bin("+",v1544,"do"))
R.call(P["push_back"],v1512,R.bin("+",v1545,"local G={}"))
R.call(P["push_back"],v1512,R.bin("+",R.bin("+",R.bin("+",v1545,"if "),R.call(P["join"],v1525," and "))," then"))
for v1547 in R.iter(v1526) do
if true then
local v1548 = v1547

R.call(P["push_back"],v1512,R.bin("+",v1546,v1548))
end end
if R.call(v988,v1518) then
if R.bin(">",R.call(P["len"],v1517),R.num("0")) then
R.call(P["push_back"],v1512,R.bin("+",R.bin("+",R.bin("+",v1546,"if "),R.call(v972,R.get(v1517,R.num("0")),v1515))," then"))
R.call(P["push_back"],v1512,R.bin("+",R.call(v968,R.bin("+",v1514,R.num("3"))),"return R.generator(function(emitValue)"))
R.call(v973,v1512,v1518,R.bin("+",v1514,R.num("4")),v1515)
R.call(P["push_back"],v1512,R.bin("+",R.call(v968,R.bin("+",v1514,R.num("3"))),"end)"))
R.call(P["push_back"],v1512,R.bin("+",v1546,"end"))
R.call(P["push_back"],v1512,R.bin("+",v1546,"do return R.None end"))
else
R.call(P["push_back"],v1512,R.bin("+",v1546,"return R.generator(function(emitValue)"))
R.call(v973,v1512,v1518,R.bin("+",v1514,R.num("3")),v1515)
R.call(P["push_back"],v1512,R.bin("+",v1546,"end)"))
end
elseif R.bin(">",R.call(P["len"],v1517),R.num("0")) then
R.call(P["push_back"],v1512,R.bin("+",R.bin("+",R.bin("+",v1546,"if "),R.call(v972,R.get(v1517,R.num("0")),v1515))," then"))
R.call(v973,v1512,v1518,R.bin("+",v1514,R.num("3")),v1515)
R.call(P["push_back"],v1512,R.bin("+",R.call(v968,R.bin("+",v1514,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v1512,R.bin("+",v1546,"end"))
else
R.call(v973,v1512,v1518,R.bin("+",v1514,R.num("2")),v1515)
R.call(P["push_back"],v1512,R.bin("+",v1546,"do return R.None end"))
end
R.call(P["push_back"],v1512,R.bin("+",v1545,"end"))
R.call(P["push_back"],v1512,R.bin("+",v1544,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v934["cg_clause"] = v989
v990 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v1549 = R.patternArg(A,K,0,"lines")
local v1550 = R.patternArg(A,K,1,"name")
local v1551 = R.patternArg(A,K,2,"clause")
local v1552 = R.patternArg(A,K,3,"level")
local v1553 = R.patternArg(A,K,4,"ctx")

do
local v1554 = R.get(v1551,R.num("0"))
local v1555 = R.get(v1551,R.num("1"))
local v1556 = R.call(P["len"],v1554)
local v1557 = R.neg(R.num("1"))
local v1558 = R.num("0")
while R.bin("<",v1558,v1556) do
if (R.bin(">",R.call(P["len"],R.get(v1555,v1558)),R.num("0")) and R.bin("<",v1557,R.num("0"))) then
v1557 = R.assign(v1557,v1558)
end
v1558 = R.assign(v1558,R.bin("+",v1558,R.num("1")))
end
if R.bin("<",v1557,R.num("0")) then
do return R["None"] end
end
local v1559 = v1557
while R.bin("<",v1559,v1556) do
local v1560 = R.list()
local v1561 = R.num("0")
while R.bin("<",v1561,v1559) do
R.call(P["push_back"],v1560,R.call(v986,R.get(v1554,v1561)))
v1561 = R.assign(v1561,R.bin("+",v1561,R.num("1")))
end
local v1562 = R.bin("+",R.bin("+","{",R.call(P["join"],v1560,", ")),"}")
local v1563 = R.list()
local v1564 = R.list()
local v1565 = R.list()
R.call(P["push_back"],v1563,R.bin("+",R.bin("+","R.patternArgs(A,K,",v1562),",false,false)"))
v1561 = R.assign(v1561,R.num("0"))
while R.bin("<",v1561,v1559) do
local v1566 = R.call(v986,R.get(v1554,v1561))
local v1567 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1561)),", "),v1566),")")
local v1568 = R.call(v987,R.get(v1554,v1561),v1567,v1565,v1553)
if R.bin("!=",R.get(v1568,R.num("0")),"true") then
R.call(P["push_back"],v1563,R.get(v1568,R.num("0")))
end
for v1569 in R.iter(R.get(v1568,R.num("1"))) do
if true then
local v1570 = v1569

R.call(P["push_back"],v1564,v1570)
end end
v1561 = R.assign(v1561,R.bin("+",v1561,R.num("1")))
end
local v1571 = R.call(v968,v1552)
local v1572 = R.call(v968,R.bin("+",v1552,R.num("1")))
local v1573 = R.call(v968,R.bin("+",v1552,R.num("2")))
R.call(P["push_back"],v1549,R.bin("+",v1571,"do"))
R.call(P["push_back"],v1549,R.bin("+",v1572,"local G={}"))
R.call(P["push_back"],v1549,R.bin("+",R.bin("+",R.bin("+",v1572,"if "),R.call(P["join"],v1563," and "))," then"))
for v1574 in R.iter(v1564) do
if true then
local v1575 = v1574

R.call(P["push_back"],v1549,R.bin("+",v1573,v1575))
end end
local v1576 = R.list()
v1561 = R.assign(v1561,R.num("0"))
while R.bin("<",v1561,v1559) do
local v1577 = R.call(v986,R.get(v1554,v1561))
R.call(P["push_back"],v1576,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1561)),", "),v1577),")"))
v1561 = R.assign(v1561,R.bin("+",v1561,R.num("1")))
end
local v1578 = v1559
while R.bin("<",v1578,v1556) do
local v1579 = R.call(v985,R.get(v1554,v1578))
if R.bin("!=",R.get(v1579,R.num("0")),"pvar") then
R.call(v295["fail"],"default parameter must be a simple name")
end
local v1580 = R.get(v1579,R.num("1"))
local v1581 = R.call(v972,R.get(R.get(v1555,v1578),R.num("0")),v1553)
R.call(P["push_back"],v1549,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1573,"local v_"),R.call(v947,v1580))," = "),v1581))
R.call(P["push_back"],v1576,R.bin("+","v_",R.call(v947,v1580)))
v1578 = R.assign(v1578,R.bin("+",v1578,R.num("1")))
end
local v1582 = R.bin("+","R.call(",v1550)
if R.bin(">",R.call(P["len"],v1576),R.num("0")) then
v1582 = R.assign(v1582,R.bin("+",R.bin("+",v1582,", "),R.call(P["join"],v1576,", ")))
end
v1582 = R.assign(v1582,R.bin("+",v1582,")"))
R.call(P["push_back"],v1549,R.bin("+",R.bin("+",R.bin("+",v1573,"do return "),v1582)," end"))
R.call(P["push_back"],v1549,R.bin("+",v1572,"end"))
R.call(P["push_back"],v1549,R.bin("+",v1571,"end"))
v1559 = R.assign(v1559,R.bin("+",v1559,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v934["cg_wrappers"] = v990
v991 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1583 = R.patternArg(A,K,0,"stmts")

do
local v1584 = R.list()
for v1585 in R.iter(v1583) do
if true then
local v1586 = v1585

if R.bin("==",R.get(v1586,R.num("0")),"typedef") then
R.call(P["push_back"],v1584,R.list(R.get(v1586,R.num("1")),R.get(v1586,R.num("2")),R.call(v800["normalize_type_tokens"],R.get(v1586,R.num("3")))))
end
end end
do return v1584 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v934["collect_aliases"] = v991
v992 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v1587 = R.patternArg(A,K,0,"ctx")
local v1588 = R.patternArg(A,K,1,"clause")

do
local v1589 = R.list()
for v1590 in R.iter(R.get(v1588,R.num("0"))) do
if true then
local v1591 = v1590

R.call(v941,v1591,v1589)
end end
for v1592 in R.iter(R.get(v1588,R.num("1"))) do
if true then
local v1593 = v1592

if R.bin(">",R.call(P["len"],v1593),R.num("0")) then
R.call(v942,R.get(v1593,R.num("0")),v1589)
end
end end
R.call(v943,R.get(v1588,R.num("3")),v1589)
local v1594 = R.call(v954,v1587,v1589)
if R.bin(">",R.call(P["len"],v1588),R.num("5")) then
R.set(v1594,R.num("7"),R.get(v1588,R.num("5")))
else
R.set(v1594,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v1588),R.num("4")) then
R.set(v1594,R.num("8"),R.get(v1588,R.num("4")))
else
R.set(v1594,R.num("8"),R.list())
end
do return v1594 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v934["clause_ctx"] = v992
v993 = R.fn("resolve_use_segments",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"segments","ctx"},false,false) then
local v1595 = R.patternArg(A,K,0,"segments")
local v1596 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1595),R.num("0")) then
do return R["None"] end
end
local v1597 = R.get(R.get(v1595,R.num("0")),R.num("1"))
local v1598 = ""
if R.bin("==",v1597,"FunTools") then
v1598 = R.assign(v1598,"R[\"FunTools\"]")
else
v1598 = R.assign(v1598,R.call(v949,v1596,v1597))
if R.bin("==",v1598,"") then
R.call(v295["fail"],R.bin("+","unknown module ",v1597))
end
end
if (R.bin("==",R.call(P["len"],v1595),R.num("1")) and R.bin("!=",v1597,"FunTools")) then
do return R["None"] end
end
local v1599 = R.num("1")
while R.bin("<",v1599,R.call(P["len"],v1595)) do
local v1600 = R.get(v1595,v1599)
local v1601 = R.get(v1600,R.num("0"))
if R.bin("==",v1601,"name") then
if R.bin("==",v1599,R.bin("-",R.call(P["len"],v1595),R.num("1"))) then
R.call(v950,v1596,R.get(v1600,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1598),", "),R.call(v962,R.get(v1600,R.num("1")))),")"))
else
v1598 = R.assign(v1598,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1598),", "),R.call(v962,R.get(v1600,R.num("1")))),")"))
end
elseif R.bin("==",v1601,"group") then
for v1602 in R.iter(R.get(v1600,R.num("1"))) do
if true then
local v1603 = v1602

R.call(v950,v1596,v1603,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1598),", "),R.call(v962,v1603)),")"))
end end
elseif R.bin("==",v1601,"all") then
R.call(v295["fail"],R.bin("+","use ... is not supported for module ",v1597))
end
v1599 = R.assign(v1599,R.bin("+",v1599,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_use_segments") end)
v934["resolve_use_segments"] = v993
v994 = R.fn("cg_module_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","table_var","body","level","ctx"},false,false) then
local v1604 = R.patternArg(A,K,0,"lines")
local v1605 = R.patternArg(A,K,1,"table_var")
local v1606 = R.patternArg(A,K,2,"body")
local v1607 = R.patternArg(A,K,3,"level")
local v1608 = R.patternArg(A,K,4,"ctx")

do
local v1609 = R.call(v968,v1607)
local v1610 = R.list()
for v1611 in R.iter(v1606) do
if true then
local v1612 = v1611

if R.bin("==",R.get(v1612,R.num("0")),"fun") then
local v1613 = R.call(v953,v1608,"fn")
R.call(v950,v1608,R.get(v1612,R.num("1")),v1613)
R.call(P["push_back"],v1610,R.bin("+","local ",v1613))
elseif R.bin("==",R.get(v1612,R.num("0")),"actor") then
local v1614 = R.call(v953,v1608,"fn")
R.call(v950,v1608,R.get(v1612,R.num("1")),v1614)
R.call(P["push_back"],v1610,R.bin("+","local ",v1614))
elseif R.bin("==",R.get(v1612,R.num("0")),"mod") then
local v1615 = R.call(v953,v1608,"mod")
R.call(v950,v1608,R.get(v1612,R.num("1")),v1615)
R.call(v952,v1608,R.get(v1612,R.num("1")),v1615)
R.call(P["push_back"],v1610,R.bin("+","local ",v1615))
end
end end
local v1616 = R.call(v945,R.call(v946,v1608,R.num("9")))
for v1617 in R.iter(R.call(v991,v1606)) do
if true then
local v1618 = v1617

R.call(P["push_back"],v1616,v1618)
end end
R.set(v1608,R.num("9"),v1616)
for v1619 in R.iter(v1606) do
if true then
local v1620 = v1619

if R.bin("==",R.get(v1620,R.num("0")),"use") then
R.call(v993,R.get(v1620,R.num("1")),v1608)
end
end end
for v1621 in R.iter(v1610) do
if true then
local v1622 = v1621

R.call(P["push_back"],v1604,R.bin("+",v1609,v1622))
end end
for v1623 in R.iter(v1606) do
if true then
local v1624 = v1623

local v1625 = R.get(v1624,R.num("0"))
if R.bin("==",v1625,"fun") then
local v1626 = R.call(v949,v1608,R.get(v1624,R.num("1")))
R.call(v995,v1604,v1624,v1626,v1608)
if (not R.call(v948,R.get(v1624,R.num("1")))) then
R.call(P["push_back"],v1604,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1609,v1605),"["),R.call(v962,R.get(v1624,R.num("1")))),"] = "),v1626))
end
elseif R.bin("==",v1625,"actor") then
local v1627 = R.call(v949,v1608,R.get(v1624,R.num("1")))
R.call(v978,v1604,v1624,v1607,v1608,v1627)
if (not R.call(v948,R.get(v1624,R.num("1")))) then
R.call(P["push_back"],v1604,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1609,v1605),"["),R.call(v962,R.get(v1624,R.num("1")))),"] = "),v1627))
end
elseif R.bin("==",v1625,"mod") then
R.call(v979,v1604,v1624,v1607,v1608)
local v1628 = R.call(v949,v1608,R.get(v1624,R.num("1")))
if (not R.call(v948,R.get(v1624,R.num("1")))) then
R.call(P["push_back"],v1604,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1609,v1605),"["),R.call(v962,R.get(v1624,R.num("1")))),"] = "),v1628))
end
elseif (R.bin("==",v1625,"use") or R.bin("==",v1625,"typedef")) then
do local unused = R["None"] end
elseif (R.bin("==",v1625,"decl") or R.bin("==",v1625,"decl_typed")) then
R.call(v979,v1604,v1624,v1607,v1608)
if (not R.call(v948,R.get(v1624,R.num("1")))) then
R.call(P["push_back"],v1604,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1609,v1605),"["),R.call(v962,R.get(v1624,R.num("1")))),"] = v_"),R.call(v947,R.get(v1624,R.num("1")))))
end
elseif R.bin("==",v1625,"assign") then
R.call(v979,v1604,v1624,v1607,v1608)
if (R.bin("==",R.get(R.get(v1624,R.num("1")),R.num("0")),"var") and (not R.call(v948,R.get(R.get(v1624,R.num("1")),R.num("1"))))) then
R.call(P["push_back"],v1604,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1609,v1605),"["),R.call(v962,R.get(R.get(v1624,R.num("1")),R.num("1")))),"] = v_"),R.call(v947,R.get(R.get(v1624,R.num("1")),R.num("1")))))
end
else
R.call(v979,v1604,v1624,v1607,v1608)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_module_body") end)
v934["cg_module_body"] = v994
v995 = R.fn("cg_fun_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","target","ctx"},false,false) then
local v1629 = R.patternArg(A,K,0,"lines")
local v1630 = R.patternArg(A,K,1,"node")
local v1631 = R.patternArg(A,K,2,"target")
local v1632 = R.patternArg(A,K,3,"ctx")

do
local v1633 = R.get(v1630,R.num("1"))
local v1634 = R.get(v1630,R.num("2"))
local v1635 = v1631
R.call(P["push_back"],v1629,R.bin("+",R.bin("+",R.bin("+",v1635," = R.fn("),R.call(v962,v1633)),", function(...) local A,K=R.args(...)"))
for v1636 in R.iter(v1634) do
if true then
local v1637 = v1636

local v1638 = R.call(v992,v1632,v1637)
R.call(v989,v1629,v1637,R.num("1"),v1638)
end end
for v1639 in R.iter(v1634) do
if true then
local v1640 = v1639

local v1641 = R.call(v992,v1632,v1640)
R.call(v990,v1629,v1635,v1640,R.num("1"),v1641)
end end
R.call(P["push_back"],v1629,R.bin("+",R.bin("+","    error(",R.call(v962,R.bin("+","no matching clause for ",v1633))),")"))
R.call(P["push_back"],v1629,"end)")
if (R.bin(">",R.call(P["len"],v1630),R.num("4")) and R.bin("!=",R.get(v1630,R.num("4")),"")) then
R.call(P["push_back"],v1629,R.bin("+",R.bin("+",v1631,"[R.atom(\"doc\")] = "),R.call(v962,R.get(v1630,R.num("4")))))
end
if R.bin(">",R.call(P["len"],v1630),R.num("3")) then
local v1642 = R.get(v1630,R.num("3"))
local v1643 = R.bin("-",R.call(P["len"],v1642),R.num("1"))
while R.bin(">=",v1643,R.num("0")) do
R.call(P["push_back"],v1629,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1631," = R.call("),R.call(v972,R.get(v1642,v1643),v1632)),", "),v1631),")"))
v1643 = R.assign(v1643,R.bin("-",v1643,R.num("1")))
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun_target") end)
v934["cg_fun_target"] = v995
v996 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v1644 = R.patternArg(A,K,0,"lines")
local v1645 = R.patternArg(A,K,1,"node")
local v1646 = R.patternArg(A,K,2,"prefix")
local v1647 = R.patternArg(A,K,3,"ctx")

do
R.call(v995,v1644,v1645,R.bin("+",v1646,R.get(v1645,R.num("1"))),v1647)
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v934["cg_fun"] = v996
v997 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v1648 = R.patternArg(A,K,0,"stmts")
local v1649 = R.patternArg(A,K,1,"ctx")

do
R.set(v1649,R.num("0"),R.list())
for v1650 in R.iter(v1648) do
if true then
local v1651 = v1650

if (R.bin("==",R.get(v1651,R.num("0")),"fun") or R.bin("==",R.get(v1651,R.num("0")),"actor")) then
R.call(P["push_back"],R.get(v1649,R.num("0")),R.get(v1651,R.num("1")))
end
end end
R.set(v1649,R.num("4"),R.list())
R.set(v1649,R.num("5"),R.list())
R.set(v1649,R.num("7"),R.list())
R.set(v1649,R.num("8"),R.list())
R.set(v1649,R.num("9"),R.list())
local v1652 = R.list()
for v1653 in R.iter(R.call(v946,v1649,R.num("15"))) do
if true then
local v1654 = v1653

R.call(P["push_back"],v1652,v1654)
end end
local v1655 = R.list()
for v1656 in R.iter(R.get(v1649,R.num("3"))) do
if true then
local v1657 = v1656

R.call(P["push_back"],v1655,R.list("mod",R.get(v1657,R.num("0")),R.get(v1657,R.num("1"))))
local v1658 = R.call(v953,v1649,"mod")
R.call(v952,v1649,R.get(v1657,R.num("0")),v1658)
R.call(v950,v1649,R.get(v1657,R.num("0")),v1658)
R.call(P["push_back"],v1652,R.bin("+","local ",v1658))
end end
for v1659 in R.iter(v1655) do
if true then
local v1660 = v1659

R.call(v979,v1652,v1660,R.num("0"),v1649)
end end
local v1661 = R.list()
for v1662 in R.iter(v1648) do
if true then
local v1663 = v1662

if (R.bin("==",R.get(v1663,R.num("0")),"decl") or R.bin("==",R.get(v1663,R.num("0")),"decl_typed")) then
R.call(v940,v1661,R.get(v1663,R.num("1")))
elseif R.bin("==",R.get(v1663,R.num("0")),"destructure") then
R.call(v941,R.get(v1663,R.num("1")),v1661)
end
end end
for v1664 in R.iter(v1661) do
if true then
local v1665 = v1664

R.call(P["push_back"],v1652,R.bin("+","local v_",R.call(v947,v1665)))
end end
for v1666 in R.iter(v1648) do
if true then
local v1667 = v1666

if (R.bin("==",R.get(v1667,R.num("0")),"mod") and R.bin("==",R.call(v951,v1649,R.get(v1667,R.num("1"))),"")) then
local v1668 = R.call(v953,v1649,"mod")
R.call(v952,v1649,R.get(v1667,R.num("1")),v1668)
R.call(v950,v1649,R.get(v1667,R.num("1")),v1668)
R.call(P["push_back"],v1652,R.bin("+","local ",v1668))
end
end end
R.set(v1649,R.num("9"),R.call(v991,v1648))
R.set(v1649,R.num("5"),R.list())
R.call(v943,v1648,R.get(v1649,R.num("5")))
for v1669 in R.iter(v1661) do
if true then
local v1670 = v1669

R.call(v940,R.get(v1649,R.num("5")),v1670)
end end
for v1671 in R.iter(v1648) do
if true then
local v1672 = v1671

if R.bin("==",R.get(v1672,R.num("0")),"use") then
R.call(v993,R.get(v1672,R.num("1")),v1649)
end
end end
for v1673 in R.iter(v1648) do
if true then
local v1674 = v1673

if R.bin("==",R.get(v1674,R.num("0")),"fun") then
R.call(v996,v1652,v1674,"simp_",v1649)
elseif R.bin("==",R.get(v1674,R.num("0")),"op") then
R.call(v995,v1652,v1674,R.bin("+",R.bin("+","R.ops[",R.call(v962,R.get(v1674,R.num("1")))),"]"),v1649)
elseif R.bin("==",R.get(v1674,R.num("0")),"actor") then
R.call(v978,v1652,v1674,R.num("0"),v1649,R.bin("+","simp_",R.get(v1674,R.num("1"))))
else
R.call(v979,v1652,v1674,R.num("0"),v1649)
end
end end
do return R.call(P["join"],v1652,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v934["gen_program"] = v997
end
local v1675 = {__module=true}
do
local v1676
v1676 = R.fn("read_runtime_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1677 = R.patternArg(A,K,0,"path")

do
local v1678 = R.call(P["read_file"],v1677)
if R.call(P["is_err"],v1678) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read runtime ",v1677),": "),R.call(R["str"],R.call(P["unwrap_err"],v1678))))
end
do return R.call(P["unwrap"],v1678) end

end
return R.None
end end
error("no matching clause for read_runtime_file") end)
v1675["read_runtime_file"] = v1676
local v1679
v1679 = R.fn("find_runtime_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"start_dir"},false,false) then
local v1680 = R.patternArg(A,K,0,"start_dir")

do
local v1681 = v1680
if R.bin("==",v1681,"") then
v1681 = R.assign(v1681,".")
end
local v1682 = R.num("0")
while R.bin("<",v1682,R.num("8")) do
for v1683 in R.iter(R.list(R.bin("+",v1681,"/runtime.lua"),R.bin("+",v1681,"/selfhost/runtime.lua"))) do
if true then
local v1684 = v1683

if R.call(R["path_exists"],v1684) then
do return v1684 end
end
end end
local v1685 = R.call(P["path_dirname"],v1681)
if R.bin("==",v1685,v1681) then
break
end
v1681 = R.assign(v1681,v1685)
v1682 = R.assign(v1682,R.bin("+",v1682,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for find_runtime_from") end)
v1675["find_runtime_from"] = v1679
local v1686
v1686 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"start_dir"},false,false) then
local v1687 = R.patternArg(A,K,0,"start_dir")

do
local v1688 = R.call(P["env"],"SIMP_RUNTIME")
if R.call(P["is_some"],v1688) then
do return R.call(v1676,R.call(P["unwrap"],v1688)) end
end
local v1689 = R.call(v1679,v1687)
if R.bin("!=",v1689,"") then
do return R.call(v1676,v1689) end
end
local v1690 = R.call(R["script_path"])
if R.bin("!=",v1690,"") then
v1689 = R.assign(v1689,R.call(v1679,R.call(P["path_dirname"],v1690)))
if R.bin("!=",v1689,"") then
do return R.call(v1676,v1689) end
end
end
v1689 = R.assign(v1689,R.call(v1679,R.call(R["cwd"])))
if R.bin("!=",v1689,"") then
do return R.call(v1676,v1689) end
end
R.call(v295["fail"],"cannot find runtime.lua; set SIMP_RUNTIME or place runtime.lua next to the input/project/compiler")
do return "" end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v1675["runtime_bundle"] = v1686
end
local v1691 = {__module=true}
do
local v1692
local v1693
local v1694
local v1695
local v1696
local v1697
local v1698
local v1699
local v1700
local v1701
local v1702
local v1703
local v1704
local v1705
local v1706
local v1707
local v1708
local v1709
local v1710
local v1711
local v1712
local v1713
local v1714
local v1715
local v1716
local v1717
local v1718
local v1719
local v1720
local v1721
local v1722
local v1723
local v1724
local v1725
local v1726
local v1727
local v1728
local v1729
local v1730
local v1731
local v1732
local v1733
local v1734
local v1735
local v1736
local v1737
local v1738
local v1739
local v1740
local v1741
local v1742
local v1743
local v1744
local v1745
local v1746
local v1747
local v1748
local v1749
local v1750
local v1751
local v1752
local v1753
local v1754
local v1755
local v1756
local v1757
local v1758
local v1759
local v1760
local v1761
v1692 = R.fn("proj_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v1762 = R.patternArg(A,K,0,"s")
local v1763 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v1762),R.call(P["len"],v1763)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1762,R.num("1"),R.call(P["len"],v1763)),v1763)) end

end
return R.None
end end
error("no matching clause for proj_starts_with") end)
v1691["proj_starts_with"] = v1692
v1693 = R.fn("proj_name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v1764 = R.patternArg(A,K,0,"items")
local v1765 = R.patternArg(A,K,1,"want")

do
for v1766 in R.iter(v1764) do
if true then
local v1767 = v1766

if R.bin("==",v1767,v1765) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list") end)
v1691["proj_name_in_list"] = v1693
v1694 = R.fn("proj_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1768 = R.patternArg(A,K,0,"s")

do
local v1769 = R.num("1")
local v1770 = R.call(P["len"],v1768)
while (R.bin("<=",v1769,v1770) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1768,v1769),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1768,v1769),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1768,v1769),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1768,v1769),R.num("10")))) do
v1769 = R.assign(v1769,R.bin("+",v1769,R.num("1")))
end
while (R.bin(">=",v1770,v1769) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1768,v1770),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1768,v1770),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1768,v1770),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1768,v1770),R.num("10")))) do
v1770 = R.assign(v1770,R.bin("-",v1770,R.num("1")))
end
if R.bin("<",v1770,v1769) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1768,v1769,v1770) end

end
return R.None
end end
error("no matching clause for proj_trim") end)
v1691["proj_trim"] = v1694
v1695 = R.fn("proj_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1771 = R.patternArg(A,K,0,"src")

do
local v1772 = R.list()
local v1773 = R.num("1")
local v1774 = R.num("1")
local v1775 = R.call(P["len"],v1771)
while R.bin("<=",v1774,v1775) do
local v1776 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1771,v1774)
if (R.bin("==",v1776,R.num("10")) or R.bin("==",v1776,R.num("13"))) then
R.call(P["push_back"],v1772,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1771,v1773,R.bin("-",v1774,R.num("1"))))
if ((R.bin("==",v1776,R.num("13")) and R.bin("<=",R.bin("+",v1774,R.num("1")),v1775)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1771,R.bin("+",v1774,R.num("1"))),R.num("10"))) then
v1774 = R.assign(v1774,R.bin("+",v1774,R.num("1")))
end
v1773 = R.assign(v1773,R.bin("+",v1774,R.num("1")))
end
v1774 = R.assign(v1774,R.bin("+",v1774,R.num("1")))
end
if R.bin("<=",v1773,v1775) then
R.call(P["push_back"],v1772,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1771,v1773,v1775))
end
do return v1772 end

end
return R.None
end end
error("no matching clause for proj_split_lines") end)
v1691["proj_split_lines"] = v1695
v1696 = R.fn("proj_find_byte",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v1777 = R.patternArg(A,K,0,"s")
local v1778 = R.patternArg(A,K,1,"target")
local v1779 = R.patternArg(A,K,2,"from")

do
local v1780 = v1779
local v1781 = R.call(P["len"],v1777)
while R.bin("<=",v1780,v1781) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1777,v1780),v1778) then
do return v1780 end
end
v1780 = R.assign(v1780,R.bin("+",v1780,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_byte") end)
v1691["proj_find_byte"] = v1696
v1697 = R.fn("proj_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle"},false,false) then
local v1782 = R.patternArg(A,K,0,"s")
local v1783 = R.patternArg(A,K,1,"needle")

do
local v1784 = R.call(P["len"],v1782)
local v1785 = R.call(P["len"],v1783)
if R.bin("==",v1785,R.num("0")) then
do return R.num("1") end
end
local v1786 = R.num("1")
while R.bin("<=",R.bin("-",R.bin("+",v1786,v1785),R.num("1")),v1784) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1782,v1786,R.bin("-",R.bin("+",v1786,v1785),R.num("1"))),v1783) then
do return v1786 end
end
v1786 = R.assign(v1786,R.bin("+",v1786,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_sub") end)
v1691["proj_find_sub"] = v1697
v1698 = R.fn("proj_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1787 = R.patternArg(A,K,0,"s")

do
local v1788 = R.call(v1696,v1787,R.num("34"),R.num("1"))
if R.bin("<",v1788,R.num("0")) then
do return "" end
end
local v1789 = R.call(v1696,v1787,R.num("34"),R.bin("+",v1788,R.num("1")))
if R.bin("<",v1789,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1787,R.bin("+",v1788,R.num("1")),R.bin("-",v1789,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_quoted") end)
v1691["proj_quoted"] = v1698
v1699 = R.fn("proj_all_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1790 = R.patternArg(A,K,0,"s")

do
local v1791 = R.list()
local v1792 = R.num("1")
local v1793 = R.call(P["len"],v1790)
while R.bin("<=",v1792,v1793) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1790,v1792),R.num("34")) then
local v1794 = R.call(v1696,v1790,R.num("34"),R.bin("+",v1792,R.num("1")))
if R.bin("<",v1794,R.num("0")) then
do return v1791 end
end
R.call(P["push_back"],v1791,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1790,R.bin("+",v1792,R.num("1")),R.bin("-",v1794,R.num("1"))))
v1792 = R.assign(v1792,R.bin("+",v1794,R.num("1")))
else
v1792 = R.assign(v1792,R.bin("+",v1792,R.num("1")))
end
end
do return v1791 end

end
return R.None
end end
error("no matching clause for proj_all_quoted") end)
v1691["proj_all_quoted"] = v1699
v1700 = R.fn("proj_attr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"rest","key"},false,false) then
local v1795 = R.patternArg(A,K,0,"rest")
local v1796 = R.patternArg(A,K,1,"key")

do
local v1797 = R.call(v1697,v1795,v1796)
if R.bin("<",v1797,R.num("0")) then
do return "" end
end
local v1798 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1795,R.bin("+",v1797,R.call(P["len"],v1796)),R.call(P["len"],v1795))
local v1799 = R.call(v1696,v1798,R.num("61"),R.num("1"))
if R.bin("<",v1799,R.num("0")) then
do return "" end
end
do return R.call(v1698,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1798,R.bin("+",v1799,R.num("1")),R.call(P["len"],v1798))) end

end
return R.None
end end
error("no matching clause for proj_attr") end)
v1691["proj_attr"] = v1700
v1701 = R.fn("proj_lower",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1800 = R.patternArg(A,K,0,"s")

do
local v1801 = R.list()
local v1802 = R.num("1")
local v1803 = R.call(P["len"],v1800)
while R.bin("<=",v1802,v1803) do
local v1804 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1800,v1802)
if (R.bin(">=",v1804,R.num("65")) and R.bin("<=",v1804,R.num("90"))) then
v1804 = R.assign(v1804,R.bin("+",v1804,R.num("32")))
end
R.call(P["push_back"],v1801,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1804))
v1802 = R.assign(v1802,R.bin("+",v1802,R.num("1")))
end
do return R.call(P["join"],v1801,"") end

end
return R.None
end end
error("no matching clause for proj_lower") end)
v1691["proj_lower"] = v1701
v1702 = R.fn("proj_repo_normalize",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1805 = R.patternArg(A,K,0,"s")

do
local v1806 = R.call(v1694,v1805)
while (R.bin(">",R.call(P["len"],v1806),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,R.call(P["len"],v1806)),R.num("47"))) do
v1806 = R.assign(v1806,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1806,R.num("1"),R.bin("-",R.call(P["len"],v1806),R.num("1"))))
end
if (R.bin(">=",R.call(P["len"],v1806),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1806,R.bin("-",R.call(P["len"],v1806),R.num("3")),R.call(P["len"],v1806)),".git")) then
v1806 = R.assign(v1806,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1806,R.num("1"),R.bin("-",R.call(P["len"],v1806),R.num("4"))))
end
while (R.bin(">",R.call(P["len"],v1806),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,R.call(P["len"],v1806)),R.num("47"))) do
v1806 = R.assign(v1806,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1806,R.num("1"),R.bin("-",R.call(P["len"],v1806),R.num("1"))))
end
if R.call(v1692,v1806,"https://") then
v1806 = R.assign(v1806,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1806,R.num("9"),R.call(P["len"],v1806)))
end
if R.call(v1692,v1806,"github.com/") then
do return R.call(v1701,v1806) end
end
do return v1806 end

end
return R.None
end end
error("no matching clause for proj_repo_normalize") end)
v1691["proj_repo_normalize"] = v1702
v1703 = R.fn("parse_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1807 = R.patternArg(A,K,0,"src")

do
local v1808 = ""
local v1809 = R.list()
local v1810 = R.list()
local v1811 = R.list()
local v1812 = ""
local v1813 = R.list()
local v1814 = R.list()
local v1815 = ""
for v1816 in R.iter(R.call(v1695,v1807)) do
if true then
local v1817 = v1816

local v1818 = R.call(v1694,v1817)
if R.bin("==",R.call(P["len"],v1818),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.num("1"),R.num("1")),"#") then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.num("1"),R.num("1")),"[") then
local v1819 = R.call(v1696,v1818,R.num("93"),R.num("2"))
if R.bin(">",v1819,R.num("0")) then
v1815 = R.assign(v1815,R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.num("2"),R.bin("-",v1819,R.num("1")))))
end
elseif (R.bin("==",v1815,"") and R.call(v1692,v1818,"module")) then
local v1820 = R.call(v1696,v1818,R.num("61"),R.num("1"))
if R.bin(">",v1820,R.num("0")) then
v1808 = R.assign(v1808,R.call(v1702,R.call(v1698,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.bin("+",v1820,R.num("1")),R.call(P["len"],v1818)))))
end
elseif (R.bin("==",v1815,"") and R.call(v1692,v1818,"targets")) then
local v1821 = R.call(v1696,v1818,R.num("61"),R.num("1"))
if R.bin(">",v1821,R.num("0")) then
for v1822 in R.iter(R.call(v1699,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.bin("+",v1821,R.num("1")),R.call(P["len"],v1818)))) do
if true then
local v1823 = v1822

R.call(P["push_back"],v1813,v1823)
end end
end
elseif (R.bin("==",v1815,"") and R.call(v1692,v1818,"target")) then
local v1824 = R.call(v1696,v1818,R.num("61"),R.num("1"))
if R.bin(">",v1824,R.num("0")) then
v1812 = R.assign(v1812,R.call(v1698,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.bin("+",v1824,R.num("1")),R.call(P["len"],v1818))))
end
elseif R.bin("==",v1815,"dependencies") then
local v1825 = R.call(v1696,v1818,R.num("61"),R.num("1"))
if R.bin(">",v1825,R.num("0")) then
local v1826 = R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.num("1"),R.bin("-",v1825,R.num("1"))))
local v1827 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.bin("+",v1825,R.num("1")),R.call(P["len"],v1818))
R.call(P["push_back"],v1809,R.list(v1826,R.call(v1702,R.call(v1700,v1827,"git")),R.call(v1700,v1827,"version"),R.call(v1700,v1827,"kind"),R.call(v1700,v1827,"entry"),R.call(v1700,v1827,"cdef")))
end
elseif R.bin("==",v1815,"replace") then
local v1828 = R.call(v1696,v1818,R.num("61"),R.num("1"))
if R.bin(">",v1828,R.num("0")) then
local v1829 = R.call(v1702,R.call(v1698,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.num("1"),R.bin("-",v1828,R.num("1")))))
local v1830 = R.call(v1698,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.bin("+",v1828,R.num("1")),R.call(P["len"],v1818)))
R.call(P["push_back"],v1810,R.list(v1829,v1830))
end
elseif R.bin("==",v1815,"workspace") then
if R.call(v1692,v1818,"members") then
local v1831 = R.call(v1696,v1818,R.num("61"),R.num("1"))
if R.bin(">",v1831,R.num("0")) then
for v1832 in R.iter(R.call(v1699,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.bin("+",v1831,R.num("1")),R.call(P["len"],v1818)))) do
if true then
local v1833 = v1832

R.call(P["push_back"],v1811,v1833)
end end
end
end
elseif R.bin("==",v1815,"external") then
local v1834 = R.call(v1696,v1818,R.num("61"),R.num("1"))
if R.bin(">",v1834,R.num("0")) then
local v1835 = R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.num("1"),R.bin("-",v1834,R.num("1"))))
local v1836 = R.call(v1698,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1818,R.bin("+",v1834,R.num("1")),R.call(P["len"],v1818)))
R.call(P["push_back"],v1814,R.list(v1835,v1836))
end
end
end end
do return R.list(v1808,v1809,v1810,v1811,v1812,v1813,v1814) end

end
return R.None
end end
error("no matching clause for parse_manifest") end)
v1691["parse_manifest"] = v1703
v1704 = R.fn("project_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1837 = R.patternArg(A,K,0,"root")

do
local v1838 = R.call(P["read_file"],R.bin("+",v1837,"/simp.toml"))
if R.call(P["is_err"],v1838) then
do return R.list() end
end
do return R.call(v1703,R.call(P["unwrap"],v1838)) end

end
return R.None
end end
error("no matching clause for project_manifest") end)
v1691["project_manifest"] = v1704
v1705 = R.fn("proj_toml_array",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1839 = R.patternArg(A,K,0,"items")

do
if R.bin("==",R.call(P["len"],v1839),R.num("0")) then
do return "[]" end
end
local v1840 = R.list()
for v1841 in R.iter(v1839) do
if true then
local v1842 = v1841

R.call(P["push_back"],v1840,R.bin("+",R.bin("+","'",v1842),"'"))
end end
do return R.bin("+",R.bin("+","[",R.call(P["join"],v1840,", ")),"]") end

end
return R.None
end end
error("no matching clause for proj_toml_array") end)
v1691["proj_toml_array"] = v1705
v1706 = R.fn("proj_find_pair",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","key"},false,false) then
local v1843 = R.patternArg(A,K,0,"items")
local v1844 = R.patternArg(A,K,1,"key")

do
for v1845 in R.iter(v1843) do
if true then
local v1846 = v1845

if R.bin("==",R.get(v1846,R.num("0")),v1844) then
do return v1846 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_find_pair") end)
v1691["proj_find_pair"] = v1706
v1707 = R.fn("project_normalized_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1847 = R.patternArg(A,K,0,"root")

do
local v1848 = R.call(P["read_file"],R.bin("+",v1847,"/simp.toml"))
if R.call(P["is_err"],v1848) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v1847))
end
local v1849 = R.call(v1703,R.call(P["unwrap"],v1848))
local v1850 = R.get(v1849,R.num("0"))
local v1851 = R.get(v1849,R.num("1"))
local v1852 = R.get(v1849,R.num("2"))
local v1853 = R.get(v1849,R.num("3"))
local v1854 = R.get(v1849,R.num("4"))
if R.bin("==",v1854,"") then
v1854 = R.assign(v1854,"luajit")
end
local v1855 = R.get(v1849,R.num("5"))
local v1856 = R.get(v1849,R.num("6"))
local v1857 = R.list(R.bin("+",R.bin("+","module = '",v1850),"'"),R.bin("+",R.bin("+","target = '",v1854),"'"),R.bin("+","targets = ",R.call(v1705,v1855)),"")
if R.bin(">",R.call(P["len"],v1851),R.num("0")) then
R.call(P["push_back"],v1857,"[dependencies]")
local v1858 = R.list()
for v1859 in R.iter(v1851) do
if true then
local v1860 = v1859

R.call(P["push_back"],v1858,R.get(v1860,R.num("0")))
end end
v1858 = R.assign(v1858,R.call(v1729,v1858))
for v1861 in R.iter(v1858) do
if true then
local v1862 = v1861

local v1863 = R.call(v1706,v1851,v1862)
R.call(P["push_back"],v1857,R.bin("+",R.bin("+","[dependencies.",v1862),"]"))
R.call(P["push_back"],v1857,R.bin("+",R.bin("+","git = '",R.get(v1863,R.num("1"))),"'"))
R.call(P["push_back"],v1857,R.bin("+",R.bin("+","version = '",R.get(v1863,R.num("2"))),"'"))
if R.bin("!=",R.get(v1863,R.num("3")),"") then
R.call(P["push_back"],v1857,R.bin("+",R.bin("+","kind = '",R.get(v1863,R.num("3"))),"'"))
end
if R.bin("!=",R.get(v1863,R.num("4")),"") then
R.call(P["push_back"],v1857,R.bin("+",R.bin("+","entry = '",R.get(v1863,R.num("4"))),"'"))
end
if (R.bin(">",R.call(P["len"],v1863),R.num("5")) and R.bin("!=",R.get(v1863,R.num("5")),"")) then
R.call(P["push_back"],v1857,R.bin("+",R.bin("+","cdef = '",R.get(v1863,R.num("5"))),"'"))
end
R.call(P["push_back"],v1857,"")
end end
end
R.call(P["push_back"],v1857,"[replace]")
local v1864 = R.list()
for v1865 in R.iter(v1852) do
if true then
local v1866 = v1865

R.call(P["push_back"],v1864,R.get(v1866,R.num("0")))
end end
v1864 = R.assign(v1864,R.call(v1729,v1864))
for v1867 in R.iter(v1864) do
if true then
local v1868 = v1867

local v1869 = R.call(v1706,v1852,v1868)
R.call(P["push_back"],v1857,R.bin("+",R.bin("+",R.bin("+",R.bin("+","'",v1868),"' = '"),R.get(v1869,R.num("1"))),"'"))
end end
if R.bin(">",R.call(P["len"],v1864),R.num("0")) then
R.call(P["push_back"],v1857,"")
end
R.call(P["push_back"],v1857,"[workspace]")
R.call(P["push_back"],v1857,R.bin("+","members = ",R.call(v1705,v1853)))
if R.bin(">",R.call(P["len"],v1856),R.num("0")) then
R.call(P["push_back"],v1857,"")
R.call(P["push_back"],v1857,"[external]")
local v1870 = R.list()
for v1871 in R.iter(v1856) do
if true then
local v1872 = v1871

R.call(P["push_back"],v1870,R.get(v1872,R.num("0")))
end end
v1870 = R.assign(v1870,R.call(v1729,v1870))
for v1873 in R.iter(v1870) do
if true then
local v1874 = v1873

local v1875 = R.call(v1706,v1856,v1874)
R.call(P["push_back"],v1857,R.bin("+",R.bin("+",R.bin("+",v1874," = '"),R.get(v1875,R.num("1"))),"'"))
end end
end
do return R.bin("+",R.call(P["join"],v1857,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for project_normalized_manifest") end)
v1691["project_normalized_manifest"] = v1707
v1708 = R.fn("project_is_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1876 = R.patternArg(A,K,0,"path")

do
do return (not R.call(P["is_err"],R.call(P["read_file"],R.bin("+",v1876,"/simp.toml")))) end

end
return R.None
end end
error("no matching clause for project_is_dir") end)
v1691["project_is_dir"] = v1708
v1709 = R.fn("project_entry_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1877 = R.patternArg(A,K,0,"root")

do
local v1878 = R.call(P["read_file"],R.bin("+",v1877,"/src/main.simp"))
local v1879 = R.call(P["read_file"],R.bin("+",v1877,"/src/lib.simp"))
if (not R.call(P["is_err"],v1878)) then
if (not R.call(P["is_err"],v1879)) then
do return R.bin("+",R.bin("+",R.call(P["unwrap"],v1879),"\n"),R.call(P["unwrap"],v1878)) end
end
do return R.call(P["unwrap"],v1878) end
end
if (not R.call(P["is_err"],v1879)) then
do return R.call(P["unwrap"],v1879) end
end
R.call(v295["fail"],"project has neither src/main.simp nor src/lib.simp")
do return "" end

end
return R.None
end end
error("no matching clause for project_entry_source") end)
v1691["project_entry_source"] = v1709
v1710 = R.fn("project_lookup_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"local_dirs","repo"},false,false) then
local v1880 = R.patternArg(A,K,0,"local_dirs")
local v1881 = R.patternArg(A,K,1,"repo")

do
local v1882 = R.bin("-",R.call(P["len"],v1880),R.num("1"))
while R.bin(">=",v1882,R.num("0")) do
if R.bin("==",R.get(R.get(v1880,v1882),R.num("0")),v1881) then
do return R.get(R.get(v1880,v1882),R.num("1")) end
end
v1882 = R.assign(v1882,R.bin("-",v1882,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for project_lookup_local") end)
v1691["project_lookup_local"] = v1710
v1711 = R.fn("project_parse_units",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dir","ctx"},false,false) then
local v1883 = R.patternArg(A,K,0,"src")
local v1884 = R.patternArg(A,K,1,"dir")
local v1885 = R.patternArg(A,K,2,"ctx")

do
R.call(v664["set_lex_file"],R.bin("+",v1884,"/lib.simp"))
R.call(v295["set_source_file"],R.bin("+",v1884,"/lib.simp"))
local v1886 = R.call(v664["lex"],v1883)
local v1887 = R.list(v1886,R.num("0"),false,R.list())
local v1888 = R.call(v295["parse_program"],v1887)
R.call(v746["resolve_uses"],v1888,v1884,v1885)
do return v1888 end

end
return R.None
end end
error("no matching clause for project_parse_units") end)
v1691["project_parse_units"] = v1711
v1712 = R.fn("project_local_dirs",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v1889 = R.patternArg(A,K,0,"root")
local v1890 = R.patternArg(A,K,1,"manifest")

do
local v1891 = R.list()
for v1892 in R.iter(R.get(v1890,R.num("3"))) do
if true then
local v1893 = v1892

local v1894 = R.bin("+",R.bin("+",v1889,"/"),v1893)
local v1895 = R.call(v1704,v1894)
if (R.bin(">",R.call(P["len"],v1895),R.num("0")) and R.bin("!=",R.get(v1895,R.num("0")),"")) then
R.call(P["push_back"],v1891,R.list(R.get(v1895,R.num("0")),v1894))
end
end end
for v1896 in R.iter(R.get(v1890,R.num("2"))) do
if true then
local v1897 = v1896

R.call(P["push_back"],v1891,R.list(R.get(v1897,R.num("0")),R.bin("+",R.bin("+",v1889,"/"),R.get(v1897,R.num("1")))))
end end
do return v1891 end

end
return R.None
end end
error("no matching clause for project_local_dirs") end)
v1691["project_local_dirs"] = v1712
v1713 = R.fn("proj_alloc_var",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1898 = R.patternArg(A,K,0,"ctx")
local v1899 = R.patternArg(A,K,1,"prefix")

do
local v1900 = R.get(v1898,R.num("11"))
local v1901 = R.get(v1900,R.num("0"))
R.set(v1900,R.num("0"),R.bin("+",v1901,R.num("1")))
do return R.bin("+",R.bin("+","_",v1899),R.call(R["str"],v1901)) end

end
return R.None
end end
error("no matching clause for proj_alloc_var") end)
v1691["proj_alloc_var"] = v1713
v1714 = R.fn("proj_add_prelude_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","line"},false,false) then
local v1902 = R.patternArg(A,K,0,"ctx")
local v1903 = R.patternArg(A,K,1,"line")

do
R.call(P["push_back"],R.get(v1902,R.num("15")),v1903)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_prelude_line") end)
v1691["proj_add_prelude_line"] = v1714
v1715 = R.fn("proj_add_external_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","alias","var"},false,false) then
local v1904 = R.patternArg(A,K,0,"ctx")
local v1905 = R.patternArg(A,K,1,"alias")
local v1906 = R.patternArg(A,K,2,"var")

do
R.call(P["push_back"],R.get(v1904,R.num("10")),R.list(v1905,v1906))
R.call(P["push_back"],R.get(v1904,R.num("14")),v1905)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_external_binding") end)
v1691["proj_add_external_binding"] = v1715
v1716 = R.fn("proj_lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1907 = R.patternArg(A,K,0,"s")

do
local v1908 = R.list()
R.call(P["push_back"],v1908,"\"")
local v1909 = R.num("1")
local v1910 = R.call(P["len"],v1907)
while R.bin("<=",v1909,v1910) do
local v1911 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1907,v1909)
if R.bin("==",v1911,R.num("34")) then
R.call(P["push_back"],v1908,"\\\"")
elseif R.bin("==",v1911,R.num("92")) then
R.call(P["push_back"],v1908,"\\\\")
elseif R.bin("==",v1911,R.num("10")) then
R.call(P["push_back"],v1908,"\\n")
elseif R.bin("==",v1911,R.num("13")) then
R.call(P["push_back"],v1908,"\\r")
elseif R.bin("==",v1911,R.num("9")) then
R.call(P["push_back"],v1908,"\\t")
else
R.call(P["push_back"],v1908,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1907,v1909,v1909))
end
v1909 = R.assign(v1909,R.bin("+",v1909,R.num("1")))
end
R.call(P["push_back"],v1908,"\"")
do return R.call(P["join"],v1908,"") end

end
return R.None
end end
error("no matching clause for proj_lua_quote") end)
v1691["proj_lua_quote"] = v1716
v1717 = R.fn("proj_install_lua_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","ctx"},false,false) then
local v1912 = R.patternArg(A,K,0,"alias")
local v1913 = R.patternArg(A,K,1,"dir")
local v1914 = R.patternArg(A,K,2,"entry")
local v1915 = R.patternArg(A,K,3,"ctx")

do
if ((((R.bin("==",v1914,"") or R.bin("<",R.call(P["len"],v1914),R.num("4"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1914,R.bin("-",R.call(P["len"],v1914),R.num("3")),R.call(P["len"],v1914)),".lua")) or R.bin(">=",R.call(v1697,v1914,".."),R.num("0"))) or R.call(v1692,v1914,"/")) then
R.call(v295["fail"],R.bin("+","invalid Lua entry ",v1914))
end
local v1916 = R.bin("+",R.bin("+",v1913,"/"),v1914)
local v1917 = R.call(P["read_file"],v1916)
if R.call(P["is_err"],v1917) then
R.call(v295["fail"],R.bin("+","missing Lua dependency entry ",v1916))
end
local v1918 = R.call(P["unwrap"],v1917)
if R.call(v1692,v1918,"#!") then
v1918 = R.assign(v1918,R.bin("+","--",v1918))
end
local v1919 = R.call(v1713,v1915,"dep")
R.call(v1715,v1915,v1912,v1919)
R.call(v1714,v1915,R.bin("+",R.bin("+","local ",v1919)," = {__module=true}"))
R.call(v1714,v1915,"do")
R.call(v1714,v1915,"    local loader = loadstring or load")
R.call(v1714,v1915,R.bin("+",R.bin("+",R.bin("+",R.bin("+","    local chunk = assert(loader(",R.call(v1716,v1918)),", "),R.call(v1716,R.bin("+",R.bin("+",R.bin("+","@",v1912),"/"),v1914))),"))"))
R.call(v1714,v1915,"    local value = chunk()")
R.call(v1714,v1915,"    assert(type(value) == 'table' or type(value) == 'function', 'Lua entry must return a table or function')")
R.call(v1714,v1915,"    if type(value) == 'function' then value = {default = value} end")
R.call(v1714,v1915,R.bin("+",R.bin("+","    for k, v in pairs(value) do ",v1919),"[tostring(k)] = v end"))
R.call(v1714,v1915,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_lua_dep") end)
v1691["proj_install_lua_dep"] = v1717
v1718 = R.fn("proj_c_has",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","sub"},false,false) then
local v1920 = R.patternArg(A,K,0,"s")
local v1921 = R.patternArg(A,K,1,"sub")

do
do return R.bin(">=",R.call(v1697,v1920,v1921),R.num("0")) end

end
return R.None
end end
error("no matching clause for proj_c_has") end)
v1691["proj_c_has"] = v1718
v1719 = R.fn("proj_c_first_word",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1922 = R.patternArg(A,K,0,"s")

do
local v1923 = R.num("1")
local v1924 = R.list()
while R.bin("<=",v1923,R.call(P["len"],v1922)) do
local v1925 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1922,v1923)
if (((R.bin(">=",v1925,R.num("65")) and R.bin("<=",v1925,R.num("90"))) or (R.bin(">=",v1925,R.num("97")) and R.bin("<=",v1925,R.num("122")))) or R.bin("==",v1925,R.num("95"))) then
R.call(P["push_back"],v1924,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1922,v1923,v1923))
v1923 = R.assign(v1923,R.bin("+",v1923,R.num("1")))
else
break
end
end
do return R.call(P["join"],v1924,"") end

end
return R.None
end end
error("no matching clause for proj_c_first_word") end)
v1691["proj_c_first_word"] = v1719
v1720 = R.fn("proj_c_skip_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1926 = R.patternArg(A,K,0,"s")

do
local v1927 = R.call(v1719,v1926)
do return (((((((((((((((R.bin("==",v1927,"if") or R.bin("==",v1927,"for")) or R.bin("==",v1927,"while")) or R.bin("==",v1927,"switch")) or R.bin("==",v1927,"return")) or R.bin("==",v1927,"else")) or R.bin("==",v1927,"sizeof")) or R.bin("==",v1927,"typedef")) or R.bin("==",v1927,"struct")) or R.bin("==",v1927,"enum")) or R.bin("==",v1927,"union")) or R.bin("==",v1927,"static")) or R.call(v1692,v1926,"#")) or R.call(v1692,v1926,"//")) or R.call(v1692,v1926,"/*")) or R.call(v1692,v1926,"*")) end

end
return R.None
end end
error("no matching clause for proj_c_skip_line") end)
v1691["proj_c_skip_line"] = v1720
v1721 = R.fn("proj_c_type",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"words"},false,false) then
local v1928 = R.patternArg(A,K,0,"words")

do
local v1929 = R.bin("+",R.bin("+"," ",v1928)," ")
if (R.call(v1718,v1929," char ") and R.call(v1718,v1929,"*")) then
do return R.list("const char *","string") end
end
if R.call(v1718,v1929," void ") then
do return R.list("void","void") end
end
if R.call(v1718,v1929," double ") then
do return R.list("double","number") end
end
if R.call(v1718,v1929," float ") then
do return R.list("float","number") end
end
if R.call(v1718,v1929," long long ") then
do return R.list("long long","integer") end
end
if R.call(v1718,v1929," unsigned long ") then
do return R.list("unsigned long","integer") end
end
if R.call(v1718,v1929," unsigned int ") then
do return R.list("unsigned int","integer") end
end
if R.call(v1718,v1929," unsigned ") then
do return R.list("unsigned int","integer") end
end
if R.call(v1718,v1929," long ") then
do return R.list("long","integer") end
end
if R.call(v1718,v1929," short ") then
do return R.list("short","integer") end
end
if R.call(v1718,v1929," size_t ") then
do return R.list("size_t","integer") end
end
if R.call(v1718,v1929," int ") then
do return R.list("int","integer") end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_c_type") end)
v1691["proj_c_type"] = v1721
v1722 = R.fn("proj_c_parse_param",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"param"},false,false) then
local v1930 = R.patternArg(A,K,0,"param")

do
local v1931 = R.call(v1694,v1930)
if (R.bin("==",v1931,"") or R.bin("==",v1931,"void")) then
do return R.list() end
end
local v1932 = R.call(v1721,v1931)
if R.bin("==",R.call(P["len"],v1932),R.num("0")) then
R.call(v295["fail"],R.bin("+","unsupported C parameter type ",v1931))
end
do return v1932 end

end
return R.None
end end
error("no matching clause for proj_c_parse_param") end)
v1691["proj_c_parse_param"] = v1722
v1723 = R.fn("proj_c_parse_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v1933 = R.patternArg(A,K,0,"line")

do
local v1934 = R.call(v1694,v1933)
if (R.bin("==",R.call(P["len"],v1934),R.num("0")) or R.call(v1720,v1934)) then
do return R.list() end
end
local v1935 = R.call(v1696,v1934,R.num("40"),R.num("1"))
if R.bin("<=",v1935,R.num("1")) then
do return R.list() end
end
local v1936 = R.bin("-",v1935,R.num("1"))
while (R.bin(">=",v1936,R.num("1")) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1934,v1936),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1934,v1936),R.num("9")))) do
v1936 = R.assign(v1936,R.bin("-",v1936,R.num("1")))
end
local v1937 = v1936
while R.bin(">=",v1937,R.num("1")) do
local v1938 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1934,v1937)
if ((((R.bin(">=",v1938,R.num("65")) and R.bin("<=",v1938,R.num("90"))) or (R.bin(">=",v1938,R.num("97")) and R.bin("<=",v1938,R.num("122")))) or (R.bin(">=",v1938,R.num("48")) and R.bin("<=",v1938,R.num("57")))) or R.bin("==",v1938,R.num("95"))) then
v1937 = R.assign(v1937,R.bin("-",v1937,R.num("1")))
else
break
end
end
local v1939 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1934,R.bin("+",v1937,R.num("1")),v1936)
if R.bin("==",v1939,"") then
do return R.list() end
end
local v1940 = R.call(v1696,v1934,R.num("41"),R.bin("+",v1935,R.num("1")))
if R.bin("<",v1940,R.num("0")) then
do return R.list() end
end
local v1941 = R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1934,R.bin("+",v1940,R.num("1")),R.call(P["len"],v1934)))
if ((R.bin("!=",v1941,"") and (not R.call(v1692,v1941,"{"))) and (not R.call(v1692,v1941,";"))) then
do return R.list() end
end
local v1942 = R.call(v1721,R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1934,R.num("1"),v1937)))
if R.bin("==",R.call(P["len"],v1942),R.num("0")) then
do return R.list() end
end
local v1943 = R.list()
local v1944 = R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1934,R.bin("+",v1935,R.num("1")),R.bin("-",v1940,R.num("1"))))
if (R.bin("!=",v1944,"") and R.bin("!=",v1944,"void")) then
local v1945 = R.num("1")
local v1946 = R.num("1")
while R.bin("<=",v1946,R.call(P["len"],v1944)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1944,v1946),R.num("44")) then
local v1947 = R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1944,v1945,R.bin("-",v1946,R.num("1"))))
if R.bin("!=",v1947,"") then
R.call(P["push_back"],v1943,R.call(v1722,v1947))
end
v1945 = R.assign(v1945,R.bin("+",v1946,R.num("1")))
end
v1946 = R.assign(v1946,R.bin("+",v1946,R.num("1")))
end
local v1948 = R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1944,v1945,R.call(P["len"],v1944)))
if R.bin("!=",v1948,"") then
R.call(P["push_back"],v1943,R.call(v1722,v1948))
end
end
do return R.list(v1939,R.get(v1942,R.num("0")),R.get(v1942,R.num("1")),v1943) end

end
return R.None
end end
error("no matching clause for proj_c_parse_line") end)
v1691["proj_c_parse_line"] = v1723
v1724 = R.fn("proj_c_functions",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1949 = R.patternArg(A,K,0,"src")

do
local v1950 = R.list()
local v1951 = R.list()
for v1952 in R.iter(R.call(v1695,v1949)) do
if true then
local v1953 = v1952

local v1954 = R.call(v1723,v1953)
if (R.bin(">",R.call(P["len"],v1954),R.num("0")) and (not R.call(v1693,v1951,R.get(v1954,R.num("0"))))) then
R.call(P["push_back"],v1951,R.get(v1954,R.num("0")))
R.call(P["push_back"],v1950,v1954)
end
end end
do return v1950 end

end
return R.None
end end
error("no matching clause for proj_c_functions") end)
v1691["proj_c_functions"] = v1724
v1725 = R.fn("proj_install_c_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","cdef_extra","ctx"},false,false) then
local v1955 = R.patternArg(A,K,0,"alias")
local v1956 = R.patternArg(A,K,1,"dir")
local v1957 = R.patternArg(A,K,2,"entry")
local v1958 = R.patternArg(A,K,3,"cdef_extra")
local v1959 = R.patternArg(A,K,4,"ctx")

do
if ((((R.bin("==",v1957,"") or R.bin("<",R.call(P["len"],v1957),R.num("3"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1957,R.bin("-",R.call(P["len"],v1957),R.num("1")),R.call(P["len"],v1957)),".c")) or R.bin(">=",R.call(v1697,v1957,".."),R.num("0"))) or R.call(v1692,v1957,"/")) then
R.call(v295["fail"],R.bin("+","invalid C entry ",v1957))
end
local v1960 = R.bin("+",R.bin("+",v1956,"/"),v1957)
local v1961 = R.call(P["read_file"],v1960)
if R.call(P["is_err"],v1961) then
R.call(v295["fail"],R.bin("+","missing C dependency entry ",v1960))
end
local v1962 = R.call(P["unwrap"],v1961)
local v1963 = R.call(v1724,v1962)
if R.bin("==",R.call(P["len"],v1963),R.num("0")) then
R.call(v295["fail"],R.bin("+","no C functions found in ",v1960))
end
local v1964 = R.bin("+",R.bin("+",R.call(v1739),"/c/"),R.call(R["sha256"],v1962))
R.call(R["make_dir"],v1964)
local v1965 = R.bin("+",v1964,"/lib.so")
if (not R.call(R["path_exists"],v1965)) then
local v1966 = R.call(v1738,"CC")
if R.bin("==",v1966,"") then
v1966 = R.assign(v1966,"cc")
end
local v1967 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1966," -shared -fPIC -O2 -o "),R.call(R["shell_quote"],v1965))," "),R.call(R["shell_quote"],v1960))," -lm")
local v1968 = R.call(R["run_command"],v1967)
if R.bin("!=",R.get(v1968,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v1964)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","compile C dependency ",v1955),": "),R.call(v1694,R.get(v1968,R.num("1")))))
end
end
local v1969 = R.list()
for v1970 in R.iter(v1963) do
if true then
local v1971 = v1970

local v1972 = R.list()
for v1973 in R.iter(R.get(v1971,R.num("3"))) do
if true then
local v1974 = v1973

R.call(P["push_back"],v1972,R.get(v1974,R.num("0")))
end end
if R.bin("==",R.call(P["len"],v1972),R.num("0")) then
R.call(P["push_back"],v1972,"void")
end
R.call(P["push_back"],v1969,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.get(v1971,R.num("1"))," "),R.get(v1971,R.num("0"))),"("),R.call(P["join"],v1972,", ")),");"))
end end
if R.bin("!=",v1958,"") then
v1969 = R.assign(v1969,R.list(v1958))
end
local v1975 = R.call(P["join"],v1969,"\n")
local v1976 = R.call(v1713,v1959,"dep")
R.call(v1715,v1959,v1955,v1976)
R.call(v1714,v1959,R.bin("+",R.bin("+","local ",v1976)," = {__module=true}"))
R.call(v1714,v1959,"do")
R.call(v1714,v1959,"    local ok, ffi = pcall(require, 'ffi')")
R.call(v1714,v1959,"    assert(ok, 'C dependency requires LuaJIT FFI')")
R.call(v1714,v1959,R.bin("+",R.bin("+","    ffi.cdef(",R.call(v1716,v1975)),")"))
R.call(v1714,v1959,R.bin("+",R.bin("+","    local lib = ffi.load(",R.call(v1716,v1965)),")"))
R.call(v1714,v1959,"    local function wrap(name)")
R.call(v1714,v1959,"        return function(...) return R.cvalue(lib[name](R.cargs(...))) end")
R.call(v1714,v1959,"    end")
for v1977 in R.iter(v1963) do
if true then
local v1978 = v1977

R.call(v1714,v1959,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    ",v1976),"[\""),R.get(v1978,R.num("0"))),"\"] = wrap(\""),R.get(v1978,R.num("0"))),"\")"))
end end
R.call(v1714,v1959,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_c_dep") end)
v1691["proj_install_c_dep"] = v1725
v1726 = R.fn("project_load_packages",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","ctx"},false,false) then
local v1979 = R.patternArg(A,K,0,"root")
local v1980 = R.patternArg(A,K,1,"manifest")
local v1981 = R.patternArg(A,K,2,"ctx")

do
local v1982 = R.call(v1712,v1979,v1980)
local v1983 = R.call(P["read_file"],R.bin("+",v1979,"/simp.lock"))
local v1984 = ""
if (not R.call(P["is_err"],v1983)) then
v1984 = R.assign(v1984,R.call(P["unwrap"],v1983))
end
local v1985 = R.list()
for v1986 in R.iter(R.get(v1980,R.num("1"))) do
if true then
local v1987 = v1986

local v1988 = R.get(v1987,R.num("0"))
local v1989 = R.get(v1987,R.num("1"))
local v1990 = R.get(v1987,R.num("2"))
local v1991 = R.get(v1987,R.num("3"))
local v1992 = R.get(v1987,R.num("4"))
local v1993 = ""
if R.bin(">",R.call(P["len"],v1987),R.num("5")) then
v1993 = R.assign(v1993,R.get(v1987,R.num("5")))
end
local v1994 = R.call(v1710,v1982,v1989)
if R.bin("==",v1994,"") then
local v1995 = R.call(v1746,v1984,v1989,v1990)
local v1996 = R.call(v1745,v1989,v1990,v1995)
v1994 = R.assign(v1994,R.get(v1996,R.num("0")))
end
if R.bin("==",v1991,"lua") then
R.call(v1717,v1988,v1994,v1992,v1981)
elseif R.bin("==",v1991,"c") then
R.call(v1725,v1988,v1994,v1992,v1993,v1981)
else
local v1997 = R.call(P["read_file"],R.bin("+",v1994,"/src/lib.simp"))
if R.call(P["is_err"],v1997) then
R.call(v295["fail"],R.bin("+",R.bin("+","missing package source ",v1994),"/src/lib.simp"))
end
R.call(P["push_back"],R.get(v1981,R.num("14")),v1988)
R.call(P["push_back"],v1985,R.list(v1988,R.bin("+",v1994,"/src"),R.call(P["unwrap"],v1997)))
end
end end
for v1998 in R.iter(R.get(v1980,R.num("6"))) do
if true then
local v1999 = v1998

local v2000 = R.get(v1999,R.num("0"))
local v2001 = R.get(v1999,R.num("1"))
local v2002 = R.call(v1713,v1981,"dep")
R.call(v1715,v1981,v2000,v2002)
R.call(v1714,v1981,R.bin("+",R.bin("+","local ",v2002)," = {__module=true}"))
R.call(v1714,v1981,"do")
R.call(v1714,v1981,"    local x = _G")
local v2003 = R.list()
local v2004 = R.num("1")
local v2005 = R.num("1")
while R.bin("<=",v2005,R.call(P["len"],v2001)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2001,v2005),R.num("46")) then
R.call(P["push_back"],v2003,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2001,v2004,R.bin("-",v2005,R.num("1"))))
v2004 = R.assign(v2004,R.bin("+",v2005,R.num("1")))
end
v2005 = R.assign(v2005,R.bin("+",v2005,R.num("1")))
end
R.call(P["push_back"],v2003,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2001,v2004,R.call(P["len"],v2001)))
for v2006 in R.iter(v2003) do
if true then
local v2007 = v2006

R.call(v1714,v1981,R.bin("+",R.bin("+","    x = x[",R.call(v1716,v2007)),"]"))
end end
R.call(v1714,v1981,R.bin("+",R.bin("+","    for k, v in pairs(x) do ",v2002),"[tostring(k)] = v end"))
R.call(v1714,v1981,"end")
end end
for v2008 in R.iter(v1985) do
if true then
local v2009 = v2008

local v2010 = R.call(v1711,R.get(v2009,R.num("2")),R.get(v2009,R.num("1")),v1981)
R.call(P["push_back"],R.get(v1981,R.num("3")),R.list(R.get(v2009,R.num("0")),v2010,R.get(v2009,R.num("2"))))
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_load_packages") end)
v1691["project_load_packages"] = v1726
v1727 = R.fn("proj_hex32",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v2011 = R.patternArg(A,K,0,"n")

do
local v2012 = ""
local v2013 = R.num("0")
while R.bin("<",v2013,R.num("8")) do
local v2014 = R.bin("%",v2011,R.num("16"))
v2012 = R.assign(v2012,R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v2014,R.num("1")),R.bin("+",v2014,R.num("1"))),v2012))
v2011 = R.assign(v2011,R.bin("/",R.bin("-",v2011,v2014),R.num("16")))
v2013 = R.assign(v2013,R.bin("+",v2013,R.num("1")))
end
do return v2012 end

end
return R.None
end end
error("no matching clause for proj_hex32") end)
v1691["proj_hex32"] = v1727
v1728 = R.fn("proj_hash_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2015 = R.patternArg(A,K,0,"s")

do
local v2016 = R.num("5381")
local v2017 = R.num("1")
local v2018 = R.call(P["len"],v2015)
while R.bin("<=",v2017,v2018) do
v2016 = R.assign(v2016,R.bin("%",R.bin("+",R.bin("*",v2016,R.num("33")),R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2015,v2017)),R.num("2147483648")))
v2017 = R.assign(v2017,R.bin("+",v2017,R.num("1")))
end
do return R.call(v1727,v2016) end

end
return R.None
end end
error("no matching clause for proj_hash_text") end)
v1691["proj_hash_text"] = v1728
v1729 = R.fn("proj_sorted_strings",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v2019 = R.patternArg(A,K,0,"items")

do
local v2020 = R.list()
for v2021 in R.iter(v2019) do
if true then
local v2022 = v2021

R.call(P["push_back"],v2020,v2022)
end end
local v2023 = R.list()
while R.bin(">",R.call(P["len"],v2020),R.num("0")) do
local v2024 = R.num("0")
local v2025 = R.num("1")
while R.bin("<",v2025,R.call(P["len"],v2020)) do
if R.bin("<",R.get(v2020,v2025),R.get(v2020,v2024)) then
v2024 = R.assign(v2024,v2025)
end
v2025 = R.assign(v2025,R.bin("+",v2025,R.num("1")))
end
R.call(P["push_back"],v2023,R.get(v2020,v2024))
R.call(P["remove"],v2020,v2024)
end
do return v2023 end

end
return R.None
end end
error("no matching clause for proj_sorted_strings") end)
v1691["proj_sorted_strings"] = v1729
v1730 = R.fn("proj_hash_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2026 = R.patternArg(A,K,0,"name")

do
do return ((((R.bin("==",v2026,".git") or R.bin("==",v2026,"simp.lock")) or R.bin("==",v2026,"vendor")) or R.bin("==",v2026,"dist")) or R.bin("==",v2026,"target")) end

end
return R.None
end end
error("no matching clause for proj_hash_ignored") end)
v1691["proj_hash_ignored"] = v1730
v1731 = R.fn("proj_is_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2027 = R.patternArg(A,K,0,"name")

do
do return ((R.call(v1730,v2027) or R.bin("==",v2027,".simp")) or R.call(v1692,v2027,".simp-")) end

end
return R.None
end end
error("no matching clause for proj_is_ignored") end)
v1691["proj_is_ignored"] = v1731
v1732 = R.fn("proj_tree_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v2028 = R.patternArg(A,K,0,"dir")

do
local v2029 = R.list()
R.call(v1733,v2028,"",v2029)
do return R.call(R["sha256"],R.call(P["join"],v2029,"")) end

end
return R.None
end end
error("no matching clause for proj_tree_hash") end)
v1691["proj_tree_hash"] = v1732
v1733 = R.fn("proj_tree_hash_walk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v2030 = R.patternArg(A,K,0,"dir")
local v2031 = R.patternArg(A,K,1,"base")
local v2032 = R.patternArg(A,K,2,"out")

do
for v2033 in R.iter(R.call(v1729,R.call(R["list_dir"],v2030))) do
if true then
local v2034 = v2033

if (not R.call(v1730,v2034)) then
local v2035 = R.bin("+",R.bin("+",v2030,"/"),v2034)
local v2036 = v2034
if R.bin("!=",v2031,"") then
v2036 = R.assign(v2036,R.bin("+",R.bin("+",v2031,"/"),v2034))
end
local v2037 = R.call(P["read_file"],v2035)
if R.call(P["is_err"],v2037) then
R.call(v1733,v2035,v2036,v2032)
else
R.call(P["push_back"],v2032,R.bin("+",R.bin("+",v2036,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),R.call(R["sha256"],R.call(P["unwrap"],v2037),true)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_tree_hash_walk") end)
v1691["proj_tree_hash_walk"] = v1733
v1734 = R.fn("proj_collect_file_hashes",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v2038 = R.patternArg(A,K,0,"dir")
local v2039 = R.patternArg(A,K,1,"base")
local v2040 = R.patternArg(A,K,2,"out")

do
for v2041 in R.iter(R.call(v1729,R.call(R["list_dir"],v2038))) do
if true then
local v2042 = v2041

if (not R.call(v1731,v2042)) then
local v2043 = R.bin("+",R.bin("+",v2038,"/"),v2042)
local v2044 = v2042
if R.bin("!=",v2039,"") then
v2044 = R.assign(v2044,R.bin("+",R.bin("+",v2039,"/"),v2042))
end
local v2045 = R.call(P["read_file"],v2043)
if R.call(P["is_err"],v2045) then
R.call(v1734,v2043,v2044,v2040)
else
R.call(P["push_back"],v2040,R.list(v2044,R.call(R["sha256"],R.call(P["unwrap"],v2045))))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_collect_file_hashes") end)
v1691["proj_collect_file_hashes"] = v1734
v1735 = R.fn("proj_copy_tree",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dst"},false,false) then
local v2046 = R.patternArg(A,K,0,"src")
local v2047 = R.patternArg(A,K,1,"dst")

do
R.call(R["make_dir"],v2047)
for v2048 in R.iter(R.call(R["list_dir"],v2046)) do
if true then
local v2049 = v2048

if (not R.call(v1731,v2049)) then
local v2050 = R.bin("+",R.bin("+",v2046,"/"),v2049)
local v2051 = R.bin("+",R.bin("+",v2047,"/"),v2049)
local v2052 = R.call(P["read_file"],v2050)
if R.call(P["is_err"],v2052) then
R.call(v1735,v2050,v2051)
else
R.call(P["unwrap"],R.call(P["write_file"],v2051,R.call(P["unwrap"],v2052)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_copy_tree") end)
v1691["proj_copy_tree"] = v1735
v1736 = R.fn("proj_pair_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pairs","key"},false,false) then
local v2053 = R.patternArg(A,K,0,"pairs")
local v2054 = R.patternArg(A,K,1,"key")

do
for v2055 in R.iter(v2053) do
if true then
local v2056 = v2055

if R.bin("==",R.get(v2056,R.num("0")),v2054) then
do return R.get(v2056,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_pair_find") end)
v1691["proj_pair_find"] = v1736
v1737 = R.fn("proj_hash_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version"},false,false) then
local v2057 = R.patternArg(A,K,0,"hashes")
local v2058 = R.patternArg(A,K,1,"repo")
local v2059 = R.patternArg(A,K,2,"version")

do
for v2060 in R.iter(v2057) do
if true then
local v2061 = v2060

if R.bin("==",R.get(v2061,R.num("0")),v2058) then
for v2062 in R.iter(R.get(v2061,R.num("1"))) do
if true then
local v2063 = v2062

if R.bin("==",R.get(v2063,R.num("0")),v2059) then
do return R.get(v2063,R.num("1")) end
end
end end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_hash_find") end)
v1691["proj_hash_find"] = v1737
v1738 = R.fn("proj_env_value",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2064 = R.patternArg(A,K,0,"name")

do
local v2065 = R.call(P["env"],v2064)
if R.call(P["is_some"],v2065) then
do return R.call(P["unwrap"],v2065) end
end
do return "" end

end
return R.None
end end
error("no matching clause for proj_env_value") end)
v1691["proj_env_value"] = v1738
v1739 = R.fn("proj_cache_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v2066 = R.call(v1738,"SIMP_CACHE")
if R.bin("==",v2066,"") then
local v2067 = R.call(v1738,"HOME")
if R.bin("!=",v2067,"") then
v2066 = R.assign(v2066,R.bin("+",v2067,"/.cache/simp/mod"))
else
v2066 = R.assign(v2066,".simp-cache/mod")
end
end
if (not R.call(v1692,v2066,"/")) then
v2066 = R.assign(v2066,R.bin("+",R.bin("+",R.call(R["cwd"]),"/"),v2066))
end
do return v2066 end

end
return R.None
end end
error("no matching clause for proj_cache_root") end)
v1691["proj_cache_root"] = v1739
v1740 = R.fn("proj_repo_url",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v2068 = R.patternArg(A,K,0,"repo")

do
if R.call(v1692,v2068,"github.com/") then
do return R.bin("+","https://",v2068) end
end
if (R.call(v1692,v2068,"https://") or R.call(v1692,v2068,"file:///")) then
do return v2068 end
end
R.call(v295["fail"],R.bin("+","unsupported module URL ",v2068))
do return "" end

end
return R.None
end end
error("no matching clause for proj_repo_url") end)
v1691["proj_repo_url"] = v1740
v1741 = R.fn("proj_valid_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"version"},false,false) then
local v2069 = R.patternArg(A,K,0,"version")

do
if (R.bin("<",R.call(P["len"],v2069),R.num("2")) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2069,R.num("1")),R.num("118"))) then
do return false end
end
local v2070 = R.num("2")
local v2071 = false
while R.bin("<=",v2070,R.call(P["len"],v2069)) do
local v2072 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2069,v2070)
if (R.bin(">=",v2072,R.num("48")) and R.bin("<=",v2072,R.num("57"))) then
v2071 = R.assign(v2071,true)
elseif (not (((((R.bin(">=",v2072,R.num("65")) and R.bin("<=",v2072,R.num("90"))) or (R.bin(">=",v2072,R.num("97")) and R.bin("<=",v2072,R.num("122")))) or R.bin("==",v2072,R.num("46"))) or R.bin("==",v2072,R.num("45"))) or R.bin("==",v2072,R.num("43")))) then
do return false end
end
v2070 = R.assign(v2070,R.bin("+",v2070,R.num("1")))
end
do return v2071 end

end
return R.None
end end
error("no matching clause for proj_valid_version") end)
v1691["proj_valid_version"] = v1741
v1742 = R.fn("proj_clean_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v2073 = R.patternArg(A,K,0,"dir")

do
for v2074 in R.iter(R.call(R["list_dir"],v2073)) do
if true then
local v2075 = v2074

local v2076 = R.bin("+",R.bin("+",v2073,"/"),v2075)
if R.call(v1730,v2075) then
R.call(R["remove_tree"],v2076)
else
local v2077 = R.call(P["read_file"],v2076)
if R.call(P["is_err"],v2077) then
R.call(v1742,v2076)
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_clean_ignored") end)
v1691["proj_clean_ignored"] = v1742
v1743 = R.fn("proj_run",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"cmd","what"},false,false) then
local v2078 = R.patternArg(A,K,0,"cmd")
local v2079 = R.patternArg(A,K,1,"what")

do
local v2080 = R.call(R["run_command"],v2078)
if R.bin("!=",R.get(v2080,R.num("0")),R.num("0")) then
R.call(v295["fail"],R.bin("+",R.bin("+",v2079,": "),R.call(v1694,R.get(v2080,R.num("1")))))
end
do return R.call(v1694,R.get(v2080,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_run") end)
v1691["proj_run"] = v1743
v1744 = R.fn("proj_check_cached_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"entry","src","expected"},false,false) then
local v2081 = R.patternArg(A,K,0,"entry")
local v2082 = R.patternArg(A,K,1,"src")
local v2083 = R.patternArg(A,K,2,"expected")

do
local v2084 = R.call(P["read_file"],R.bin("+",v2081,"/sha256"))
if R.call(P["is_err"],v2084) then
R.call(v295["fail"],"corrupt module cache: missing hash")
end
local v2085 = R.call(v1694,R.call(P["unwrap"],v2084))
local v2086 = R.call(v1732,v2082)
if R.bin("!=",v2085,v2086) then
R.call(v295["fail"],"corrupt module cache: hash mismatch")
end
if (R.bin("!=",v2083,"") and R.bin("!=",v2083,v2086)) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2083),", got "),v2086))
end
do return R.list(v2082,v2086) end

end
return R.None
end end
error("no matching clause for proj_check_cached_module") end)
v1691["proj_check_cached_module"] = v1744
v1745 = R.fn("proj_fetch_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo","version","expected"},false,false) then
local v2087 = R.patternArg(A,K,0,"repo")
local v2088 = R.patternArg(A,K,1,"version")
local v2089 = R.patternArg(A,K,2,"expected")

do
if (not R.call(v1741,v2088)) then
R.call(v295["fail"],R.bin("+","invalid module version ",v2088))
end
local v2090 = R.call(v1740,v2087)
local v2091 = R.call(R["sha256"],R.bin("+",R.bin("+",v2090,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),v2088))
local v2092 = R.call(v1739)
R.call(R["make_dir"],v2092)
local v2093 = R.bin("+",R.bin("+",v2092,"/"),v2091)
local v2094 = R.bin("+",v2093,"/src")
if R.call(R["path_exists"],v2093) then
do return R.call(v1744,v2093,v2094,v2089) end
end
local v2095 = R.bin("+",R.bin("+",v2092,"/.fetch-"),v2091)
if R.call(R["path_exists"],v2095) then
R.call(R["remove_tree"],v2095)
end
R.call(R["make_dir"],v2095)
local v2096 = R.bin("+",v2095,"/src")
local v2097 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","git -c core.hooksPath=/dev/null clone --quiet --depth 1 --branch ",R.call(R["shell_quote"],v2088))," --single-branch "),R.call(R["shell_quote"],v2090))," "),R.call(R["shell_quote"],v2096))
local v2098 = R.call(R["run_command"],v2097)
if R.bin("!=",R.get(v2098,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v2095)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","fetch ",v2087),"@"),v2088),": "),R.call(v1694,R.get(v2098,R.num("1")))))
end
R.call(v1742,v2096)
if R.call(R["path_exists"],R.bin("+",v2096,"/.git")) then
R.call(R["remove_tree"],R.bin("+",v2096,"/.git"))
end
local v2099 = R.call(v1732,v2096)
if (R.bin("!=",v2089,"") and R.bin("!=",v2089,v2099)) then
R.call(R["remove_tree"],v2095)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2089),", got "),v2099))
end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2095,"/sha256"),v2099))
local v2100 = R.call(R["run_command"],R.bin("+",R.bin("+",R.bin("+","mv ",R.call(R["shell_quote"],v2095))," "),R.call(R["shell_quote"],v2093)))
if R.bin("!=",R.get(v2100,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v2095)
if R.call(R["path_exists"],v2093) then
do return R.call(v1744,v2093,v2094,v2089) end
end
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","cannot install module cache ",v2087),"@"),v2088),": "),R.call(v1694,R.get(v2100,R.num("1")))))
end
do return R.list(v2094,v2099) end

end
return R.None
end end
error("no matching clause for proj_fetch_module") end)
v1691["proj_fetch_module"] = v1745
v1746 = R.fn("proj_lock_get_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lock","repo","version"},false,false) then
local v2101 = R.patternArg(A,K,0,"lock")
local v2102 = R.patternArg(A,K,1,"repo")
local v2103 = R.patternArg(A,K,2,"version")

do
if R.bin("==",v2101,"") then
do return "" end
end
local v2104 = R.bin("+",R.bin("+","\"",v2102),"\": {")
local v2105 = R.call(v1697,v2101,v2104)
if R.bin("<",v2105,R.num("0")) then
do return "" end
end
local v2106 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2101,R.bin("+",v2105,R.call(P["len"],v2104)),R.call(P["len"],v2101))
local v2107 = R.bin("+",R.bin("+","\"",v2103),"\": \"")
local v2108 = R.call(v1697,v2106,v2107)
if R.bin("<",v2108,R.num("0")) then
do return "" end
end
local v2109 = R.bin("+",v2108,R.call(P["len"],v2107))
local v2110 = R.call(v1696,v2106,R.num("34"),v2109)
if R.bin("<",v2110,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2106,v2109,R.bin("-",v2110,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_lock_get_hash") end)
v1691["proj_lock_get_hash"] = v1746
v1747 = R.fn("proj_cmp_num_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v2111 = R.patternArg(A,K,0,"a")
local v2112 = R.patternArg(A,K,1,"b")

do
local v2113 = R.num("1")
while (R.bin("<",v2113,R.call(P["len"],v2111)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2111,v2113),R.num("48"))) do
v2113 = R.assign(v2113,R.bin("+",v2113,R.num("1")))
end
local v2114 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2111,v2113,R.call(P["len"],v2111))
local v2115 = R.num("1")
while (R.bin("<",v2115,R.call(P["len"],v2112)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2112,v2115),R.num("48"))) do
v2115 = R.assign(v2115,R.bin("+",v2115,R.num("1")))
end
local v2116 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2112,v2115,R.call(P["len"],v2112))
if R.bin("!=",R.call(P["len"],v2114),R.call(P["len"],v2116)) then
if R.bin(">",R.call(P["len"],v2114),R.call(P["len"],v2116)) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end
end
if R.bin("==",v2114,v2116) then
do return R.num("0") end
end
if R.bin(">",v2114,v2116) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_cmp_num_text") end)
v1691["proj_cmp_num_text"] = v1747
v1748 = R.fn("proj_version_gt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v2117 = R.patternArg(A,K,0,"a")
local v2118 = R.patternArg(A,K,1,"b")

do
if R.bin("==",v2118,"") then
do return true end
end
if R.bin("==",v2117,v2118) then
do return false end
end
local v2119 = v2117
if (R.bin(">",R.call(P["len"],v2119),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2119,R.num("1")),R.num("118"))) then
v2119 = R.assign(v2119,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2119,R.num("2"),R.call(P["len"],v2119)))
end
local v2120 = v2118
if (R.bin(">",R.call(P["len"],v2120),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2120,R.num("1")),R.num("118"))) then
v2120 = R.assign(v2120,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2120,R.num("2"),R.call(P["len"],v2120)))
end
local v2121 = R.call(v1749,v2119)
local v2122 = R.call(v1749,v2120)
local v2123 = R.num("0")
while (R.bin("<",v2123,R.call(P["len"],v2121)) or R.bin("<",v2123,R.call(P["len"],v2122))) do
local v2124 = "0"
local v2125 = "0"
if R.bin("<",v2123,R.call(P["len"],v2121)) then
v2124 = R.assign(v2124,R.get(v2121,v2123))
end
if R.bin("<",v2123,R.call(P["len"],v2122)) then
v2125 = R.assign(v2125,R.get(v2122,v2123))
end
local v2126 = R.call(v1747,v2124,v2125)
if R.bin("!=",v2126,R.num("0")) then
do return R.bin(">",v2126,R.num("0")) end
end
v2123 = R.assign(v2123,R.bin("+",v2123,R.num("1")))
end
do return R.bin(">",v2117,v2118) end

end
return R.None
end end
error("no matching clause for proj_version_gt") end)
v1691["proj_version_gt"] = v1748
v1749 = R.fn("pro_split_ver",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2127 = R.patternArg(A,K,0,"s")

do
local v2128 = R.list()
local v2129 = R.num("1")
local v2130 = R.num("1")
while R.bin("<=",v2130,R.call(P["len"],v2127)) do
local v2131 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2127,v2130)
if (R.bin("==",v2131,R.num("46")) or R.bin("==",v2131,R.num("45"))) then
R.call(P["push_back"],v2128,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2127,v2129,R.bin("-",v2130,R.num("1"))))
v2129 = R.assign(v2129,R.bin("+",v2130,R.num("1")))
end
v2130 = R.assign(v2130,R.bin("+",v2130,R.num("1")))
end
if R.bin("<=",v2129,R.call(P["len"],v2127)) then
R.call(P["push_back"],v2128,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2127,v2129,R.call(P["len"],v2127)))
end
do return v2128 end

end
return R.None
end end
error("no matching clause for pro_split_ver") end)
v1691["pro_split_ver"] = v1749
v1750 = R.fn("proj_record_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version","h"},false,false) then
local v2132 = R.patternArg(A,K,0,"hashes")
local v2133 = R.patternArg(A,K,1,"repo")
local v2134 = R.patternArg(A,K,2,"version")
local v2135 = R.patternArg(A,K,3,"h")

do
for v2136 in R.iter(v2132) do
if true then
local v2137 = v2136

if R.bin("==",R.get(v2137,R.num("0")),v2133) then
for v2138 in R.iter(R.get(v2137,R.num("1"))) do
if true then
local v2139 = v2138

if R.bin("==",R.get(v2139,R.num("0")),v2134) then
do return R["None"] end
end
end end
R.call(P["push_back"],R.get(v2137,R.num("1")),R.list(v2134,v2135))
do return R["None"] end
end
end end
R.call(P["push_back"],v2132,R.list(v2133,R.list(R.list(v2134,v2135))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_hash") end)
v1691["proj_record_hash"] = v1750
v1751 = R.fn("proj_record_selected",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"selected","repo","version"},false,false) then
local v2140 = R.patternArg(A,K,0,"selected")
local v2141 = R.patternArg(A,K,1,"repo")
local v2142 = R.patternArg(A,K,2,"version")

do
local v2143 = R.call(v1736,v2140,v2141)
if R.bin("==",v2143,"") then
R.call(P["push_back"],v2140,R.list(v2141,v2142))
elseif R.call(v1748,v2142,v2143) then
for v2144 in R.iter(v2140) do
if true then
local v2145 = v2144

if R.bin("==",R.get(v2145,R.num("0")),v2141) then
R.set(v2145,R.num("1"),v2142)
end
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_selected") end)
v1691["proj_record_selected"] = v1751
v1752 = R.fn("proj_record_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dirs","repo","dir"},false,false) then
local v2146 = R.patternArg(A,K,0,"dirs")
local v2147 = R.patternArg(A,K,1,"repo")
local v2148 = R.patternArg(A,K,2,"dir")

do
for v2149 in R.iter(v2146) do
if true then
local v2150 = v2149

if R.bin("==",R.get(v2150,R.num("0")),v2147) then
do return R["None"] end
end
end end
R.call(P["push_back"],v2146,R.list(v2147,v2148))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_dir") end)
v1691["proj_record_dir"] = v1752
v1753 = R.fn("proj_collect_deps",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","local_dirs","selected","hashes","lock_text","locked"},false,false) then
local v2151 = R.patternArg(A,K,0,"root")
local v2152 = R.patternArg(A,K,1,"manifest")
local v2153 = R.patternArg(A,K,2,"local_dirs")
local v2154 = R.patternArg(A,K,3,"selected")
local v2155 = R.patternArg(A,K,4,"hashes")
local v2156 = R.patternArg(A,K,5,"lock_text")
local v2157 = R.patternArg(A,K,6,"locked")

do
local v2158 = R.list()
for v2159 in R.iter(R.get(v2152,R.num("1"))) do
if true then
local v2160 = v2159

R.call(P["push_back"],v2158,v2160)
end end
local v2161 = R.list()
local v2162 = R.list()
local v2163 = R.num("0")
while R.bin("<",v2163,R.call(P["len"],v2158)) do
local v2164 = R.get(v2158,v2163)
local v2165 = R.get(v2164,R.num("0"))
local v2166 = R.get(v2164,R.num("1"))
local v2167 = R.get(v2164,R.num("2"))
local v2168 = R.get(v2164,R.num("3"))
if R.bin("==",v2166,"") then
R.call(v295["fail"],R.bin("+",R.bin("+","dependency ",v2165)," has no git repository"))
end
if R.bin("==",v2167,"") then
R.call(v295["fail"],R.bin("+",R.bin("+","dependency ",v2165)," has no version"))
end
local v2169 = R.bin("+",R.bin("+",v2166,"@"),v2167)
if R.bin("==",R.call(v1736,v2161,v2169),"") then
R.call(P["push_back"],v2161,R.list(v2169,"1"))
local v2170 = ""
if v2157 then
v2170 = R.assign(v2170,R.call(v1746,v2156,v2166,v2167))
if R.bin("==",v2170,"") then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","simp.lock missing ",v2166),"@"),v2167))
end
end
local v2171 = R.call(v1710,v2153,v2166)
local v2172 = ""
if R.bin("!=",v2171,"") then
v2172 = R.assign(v2172,R.call(v1732,v2171))
if (R.bin("!=",v2170,"") and R.bin("!=",v2170,v2172)) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2170),", got "),v2172))
end
else
local v2173 = R.call(v1745,v2166,v2167,v2170)
v2171 = R.assign(v2171,R.get(v2173,R.num("0")))
v2172 = R.assign(v2172,R.get(v2173,R.num("1")))
end
R.call(v1752,v2162,v2166,v2171)
R.call(v1751,v2154,v2166,v2167)
R.call(v1750,v2155,v2166,v2167,v2172)
local v2174 = R.call(v1704,v2171)
if R.bin(">",R.call(P["len"],v2174),R.num("0")) then
for v2175 in R.iter(R.get(v2174,R.num("1"))) do
if true then
local v2176 = v2175

R.call(P["push_back"],v2158,v2176)
end end
end
end
v2163 = R.assign(v2163,R.bin("+",v2163,R.num("1")))
end
do return R.list(v2154,v2155,v2162) end

end
return R.None
end end
error("no matching clause for proj_collect_deps") end)
v1691["proj_collect_deps"] = v1753
v1754 = R.fn("proj_build_lock",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","selected","hashes"},false,false) then
local v2177 = R.patternArg(A,K,0,"root")
local v2178 = R.patternArg(A,K,1,"manifest")
local v2179 = R.patternArg(A,K,2,"selected")
local v2180 = R.patternArg(A,K,3,"hashes")

do
local v2181 = R.call(R["sha256"],R.call(v1707,v2177))
local v2182 = R.list()
for v2183 in R.iter(v2179) do
if true then
local v2184 = v2183

R.call(P["push_back"],v2182,R.get(v2184,R.num("0")))
end end
v2182 = R.assign(v2182,R.call(v1729,v2182))
local v2185 = R.list("{","  \"format\": 1,",R.bin("+",R.bin("+","  \"root\": \"",v2181),"\","))
if R.bin("==",R.call(P["len"],v2182),R.num("0")) then
R.call(P["push_back"],v2185,"  \"selected\": {},")
else
R.call(P["push_back"],v2185,"  \"selected\": {")
local v2186 = R.num("0")
while R.bin("<",v2186,R.call(P["len"],v2182)) do
local v2187 = R.get(v2182,v2186)
local v2188 = ","
if R.bin("==",v2186,R.bin("-",R.call(P["len"],v2182),R.num("1"))) then
v2188 = R.assign(v2188,"")
end
R.call(P["push_back"],v2185,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    \"",v2187),"\": \""),R.call(v1736,v2179,v2187)),"\""),v2188))
v2186 = R.assign(v2186,R.bin("+",v2186,R.num("1")))
end
R.call(P["push_back"],v2185,"  },")
end
local v2189 = R.list()
for v2190 in R.iter(v2180) do
if true then
local v2191 = v2190

R.call(P["push_back"],v2189,R.get(v2191,R.num("0")))
end end
v2189 = R.assign(v2189,R.call(v1729,v2189))
if R.bin("==",R.call(P["len"],v2189),R.num("0")) then
R.call(P["push_back"],v2185,"  \"hashes\": {}")
else
R.call(P["push_back"],v2185,"  \"hashes\": {")
local v2192 = R.num("0")
while R.bin("<",v2192,R.call(P["len"],v2189)) do
local v2193 = R.get(v2189,v2192)
local v2194 = ","
if R.bin("==",v2192,R.bin("-",R.call(P["len"],v2189),R.num("1"))) then
v2194 = R.assign(v2194,"")
end
R.call(P["push_back"],v2185,R.bin("+",R.bin("+","    \"",v2193),"\": {"))
local v2195 = R.list()
for v2196 in R.iter(v2180) do
if true then
local v2197 = v2196

if R.bin("==",R.get(v2197,R.num("0")),v2193) then
for v2198 in R.iter(R.get(v2197,R.num("1"))) do
if true then
local v2199 = v2198

R.call(P["push_back"],v2195,R.get(v2199,R.num("0")))
end end
end
end end
v2195 = R.assign(v2195,R.call(v1729,v2195))
local v2200 = R.num("0")
while R.bin("<",v2200,R.call(P["len"],v2195)) do
local v2201 = R.get(v2195,v2200)
local v2202 = ","
if R.bin("==",v2200,R.bin("-",R.call(P["len"],v2195),R.num("1"))) then
v2202 = R.assign(v2202,"")
end
local v2203 = R.call(v1737,v2180,v2193,v2201)
R.call(P["push_back"],v2185,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","      \"",v2201),"\": \""),v2203),"\""),v2202))
v2200 = R.assign(v2200,R.bin("+",v2200,R.num("1")))
end
R.call(P["push_back"],v2185,R.bin("+","    }",v2194))
v2192 = R.assign(v2192,R.bin("+",v2192,R.num("1")))
end
R.call(P["push_back"],v2185,"  }")
end
R.call(P["push_back"],v2185,"}")
do return R.bin("+",R.call(P["join"],v2185,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for proj_build_lock") end)
v1691["proj_build_lock"] = v1754
v1755 = R.fn("project_sync",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","locked"},false,false) then
local v2204 = R.patternArg(A,K,0,"root")
local v2205 = R.patternArg(A,K,1,"locked")

do
local v2206 = R.call(v1704,v2204)
if R.bin("==",R.call(P["len"],v2206),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2204))
end
local v2207 = R.call(v1712,v2204,v2206)
local v2208 = R.bin("+",v2204,"/simp.lock")
local v2209 = R.call(P["read_file"],v2208)
local v2210 = ""
if (not R.call(P["is_err"],v2209)) then
v2210 = R.assign(v2210,R.call(P["unwrap"],v2209))
end
local v2211 = R.list()
local v2212 = R.list()
local v2213 = R.call(v1753,v2204,v2206,v2207,v2211,v2212,v2210,v2205)
v2211 = R.assign(v2211,R.get(v2213,R.num("0")))
v2212 = R.assign(v2212,R.get(v2213,R.num("1")))
local v2214 = R.call(v1754,v2204,v2206,v2211,v2212)
if v2205 then
if R.bin("==",v2210,"") then
R.call(v295["fail"],"simp.lock is missing")
end
if R.bin("!=",v2210,v2214) then
R.call(v295["fail"],"simp.lock differs from resolved graph")
end
do return R["None"] end
end
if R.bin("!=",v2210,v2214) then
R.call(P["unwrap"],R.call(P["write_file"],v2208,v2214))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_sync") end)
v1691["project_sync"] = v1755
v1756 = R.fn("project_init",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","module"},false,false) then
local v2215 = R.patternArg(A,K,0,"root")
local v2216 = R.patternArg(A,K,1,"module")

do
if R.call(R["path_exists"],R.bin("+",v2215,"/simp.toml")) then
R.call(v295["fail"],R.bin("+","simp.toml already exists in ",v2215))
end
if R.bin("==",v2216,"") then
R.call(v295["fail"],"module path must not be empty")
end
R.call(R["make_dir"],v2215)
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2215,"/simp.toml"),R.bin("+",R.bin("+","module = \"",v2216),"\"\ntarget = \"luajit\"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_init") end)
v1691["project_init"] = v1756
v1757 = R.fn("proj_dep_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","repo","version","kind","entry"},false,false) then
local v2217 = R.patternArg(A,K,0,"alias")
local v2218 = R.patternArg(A,K,1,"repo")
local v2219 = R.patternArg(A,K,2,"version")
local v2220 = R.patternArg(A,K,3,"kind")
local v2221 = R.patternArg(A,K,4,"entry")

do
local v2222 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v2217," = { git = \""),v2218),"\", version = \""),v2219),"\"")
if R.bin("!=",v2220,"") then
v2222 = R.assign(v2222,R.bin("+",R.bin("+",R.bin("+",v2222,", kind = \""),v2220),"\""))
end
if R.bin("!=",v2221,"") then
v2222 = R.assign(v2222,R.bin("+",R.bin("+",R.bin("+",v2222,", entry = \""),v2221),"\""))
end
do return R.bin("+",v2222," }") end

end
return R.None
end end
error("no matching clause for proj_dep_line") end)
v1691["proj_dep_line"] = v1757
v1758 = R.fn("project_add_dependency",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","alias","repo","version","kind","entry"},false,false) then
local v2223 = R.patternArg(A,K,0,"root")
local v2224 = R.patternArg(A,K,1,"alias")
local v2225 = R.patternArg(A,K,2,"repo")
local v2226 = R.patternArg(A,K,3,"version")
local v2227 = R.patternArg(A,K,4,"kind")
local v2228 = R.patternArg(A,K,5,"entry")

do
local v2229 = R.bin("+",v2223,"/simp.toml")
local v2230 = R.call(P["read_file"],v2229)
if R.call(P["is_err"],v2230) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2223))
end
local v2231 = R.call(v1695,R.call(P["unwrap"],v2230))
local v2232 = R.call(v1757,v2224,v2225,v2226,v2227,v2228)
local v2233 = R.neg(R.num("1"))
local v2234 = R.call(P["len"],v2231)
local v2235 = R.num("0")
while R.bin("<",v2235,R.call(P["len"],v2231)) do
local v2236 = R.call(v1694,R.get(v2231,v2235))
if (R.bin(">",R.call(P["len"],v2236),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2236,R.num("1"),R.num("1")),"[")) then
local v2237 = R.call(v1696,v2236,R.num("93"),R.num("2"))
local v2238 = ""
if R.bin(">",v2237,R.num("0")) then
v2238 = R.assign(v2238,R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2236,R.num("2"),R.bin("-",v2237,R.num("1")))))
end
if (R.bin(">=",v2233,R.num("0")) and R.bin("==",v2234,R.call(P["len"],v2231))) then
v2234 = R.assign(v2234,v2235)
end
if R.bin("==",v2238,"dependencies") then
v2233 = R.assign(v2233,v2235)
end
end
v2235 = R.assign(v2235,R.bin("+",v2235,R.num("1")))
end
if R.bin("<",v2233,R.num("0")) then
local v2239 = R.list()
for v2240 in R.iter(v2231) do
if true then
local v2241 = v2240

R.call(P["push_back"],v2239,v2241)
end end
if (R.bin(">",R.call(P["len"],v2239),R.num("0")) and R.bin("!=",R.call(v1694,R.get(v2239,R.bin("-",R.call(P["len"],v2239),R.num("1")))),"")) then
R.call(P["push_back"],v2239,"")
end
R.call(P["push_back"],v2239,"[dependencies]")
R.call(P["push_back"],v2239,v2232)
R.call(P["unwrap"],R.call(P["write_file"],v2229,R.bin("+",R.call(P["join"],v2239,"\n"),"\n")))
do return R["None"] end
end
local v2242 = R.neg(R.num("1"))
local v2243 = R.bin("+",v2233,R.num("1"))
while (R.bin("<",v2243,v2234) and R.bin("<",v2242,R.num("0"))) do
local v2244 = R.call(v1694,R.get(v2231,v2243))
if (R.bin(">",R.call(P["len"],v2244),R.num("0")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2244,R.num("1"),R.num("1")),"#")) then
local v2245 = R.call(v1696,v2244,R.num("61"),R.num("1"))
if (R.bin(">",v2245,R.num("0")) and R.bin("==",R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2244,R.num("1"),R.bin("-",v2245,R.num("1")))),v2224)) then
v2242 = R.assign(v2242,v2243)
end
end
v2243 = R.assign(v2243,R.bin("+",v2243,R.num("1")))
end
local v2246 = R.list()
v2235 = R.assign(v2235,R.num("0"))
while R.bin("<",v2235,R.call(P["len"],v2231)) do
if (R.bin("<",v2242,R.num("0")) and R.bin("==",v2235,v2234)) then
R.call(P["push_back"],v2246,v2232)
end
if R.bin("==",v2235,v2242) then
R.call(P["push_back"],v2246,v2232)
else
R.call(P["push_back"],v2246,R.get(v2231,v2235))
end
v2235 = R.assign(v2235,R.bin("+",v2235,R.num("1")))
end
if (R.bin("<",v2242,R.num("0")) and R.bin("==",v2234,R.call(P["len"],v2231))) then
R.call(P["push_back"],v2246,v2232)
end
R.call(P["unwrap"],R.call(P["write_file"],v2229,R.bin("+",R.call(P["join"],v2246,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_add_dependency") end)
v1691["project_add_dependency"] = v1758
v1759 = R.fn("proj_collect_use_roots",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","used"},false,false) then
local v2247 = R.patternArg(A,K,0,"dir")
local v2248 = R.patternArg(A,K,1,"used")

do
for v2249 in R.iter(R.call(R["list_dir"],v2247)) do
if true then
local v2250 = v2249

local v2251 = R.bin("+",R.bin("+",v2247,"/"),v2250)
local v2252 = R.call(P["read_file"],v2251)
if R.call(P["is_err"],v2252) then
R.call(v1759,v2251,v2248)
elseif ((R.call(v1692,v2250,"") and R.bin(">=",R.call(P["len"],v2250),R.num("5"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2250,R.bin("-",R.call(P["len"],v2250),R.num("4")),R.call(P["len"],v2250)),".simp")) then
for v2253 in R.iter(R.call(v1695,R.call(P["unwrap"],v2252))) do
if true then
local v2254 = v2253

local v2255 = R.call(v1694,v2254)
if R.call(v1692,v2255,"use ") then
local v2256 = R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2255,R.num("5"),R.call(P["len"],v2255)))
local v2257 = R.num("1")
while (R.bin("<=",v2257,R.call(P["len"],v2256)) and ((((R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2256,v2257),R.num("48")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2256,v2257),R.num("57"))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2256,v2257),R.num("65")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2256,v2257),R.num("90")))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2256,v2257),R.num("97")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2256,v2257),R.num("122")))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2256,v2257),R.num("95")))) do
v2257 = R.assign(v2257,R.bin("+",v2257,R.num("1")))
end
local v2258 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2256,R.num("1"),R.bin("-",v2257,R.num("1")))
if (R.bin("!=",v2258,"") and (not R.call(v1693,v2248,v2258))) then
R.call(P["push_back"],v2248,v2258)
end
end
end end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_collect_use_roots") end)
v1691["proj_collect_use_roots"] = v1759
v1760 = R.fn("project_tidy",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2259 = R.patternArg(A,K,0,"root")

do
local v2260 = R.call(v1704,v2259)
if R.bin("==",R.call(P["len"],v2260),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2259))
end
local v2261 = R.list()
R.call(v1759,R.bin("+",v2259,"/src"),v2261)
local v2262 = R.bin("+",v2259,"/simp.toml")
local v2263 = R.call(P["read_file"],v2262)
if R.call(P["is_err"],v2263) then
do return R["None"] end
end
local v2264 = R.call(v1695,R.call(P["unwrap"],v2263))
local v2265 = R.list()
local v2266 = false
for v2267 in R.iter(v2264) do
if true then
local v2268 = v2267

local v2269 = R.call(v1694,v2268)
if (R.bin(">",R.call(P["len"],v2269),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2269,R.num("1"),R.num("1")),"[")) then
local v2270 = R.call(v1696,v2269,R.num("93"),R.num("2"))
local v2271 = ""
if R.bin(">",v2270,R.num("0")) then
v2271 = R.assign(v2271,R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2269,R.num("2"),R.bin("-",v2270,R.num("1")))))
end
v2266 = R.assign(v2266,R.bin("==",v2271,"dependencies"))
R.call(P["push_back"],v2265,v2268)
elseif ((v2266 and R.bin(">",R.call(P["len"],v2269),R.num("0"))) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2269,R.num("1"),R.num("1")),"#")) then
local v2272 = R.call(v1696,v2269,R.num("61"),R.num("1"))
if R.bin(">",v2272,R.num("0")) then
local v2273 = R.call(v1694,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2269,R.num("1"),R.bin("-",v2272,R.num("1"))))
if R.call(v1693,v2261,v2273) then
R.call(P["push_back"],v2265,v2268)
end
else
do local unused = R["None"] end
end
else
R.call(P["push_back"],v2265,v2268)
end
end end
R.call(P["unwrap"],R.call(P["write_file"],v2262,R.bin("+",R.call(P["join"],v2265,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_tidy") end)
v1691["project_tidy"] = v1760
v1761 = R.fn("project_vendor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2274 = R.patternArg(A,K,0,"root")

do
R.call(v1755,v2274,true)
local v2275 = R.call(v1704,v2274)
local v2276 = R.call(v1712,v2274,v2275)
local v2277 = R.call(P["unwrap"],R.call(P["read_file"],R.bin("+",v2274,"/simp.lock")))
local v2278 = R.list()
local v2279 = R.list()
local v2280 = R.call(v1753,v2274,v2275,v2276,v2278,v2279,v2277,true)
v2278 = R.assign(v2278,R.get(v2280,R.num("0")))
local v2281 = R.get(v2280,R.num("2"))
local v2282 = R.bin("+",v2274,"/vendor")
if R.call(R["path_exists"],v2282) then
R.call(v295["fail"],R.bin("+","refusing to overwrite existing ",v2282))
end
R.call(R["make_dir"],v2282)
local v2283 = R.list("[packages]")
for v2284 in R.iter(v2278) do
if true then
local v2285 = v2284

local v2286 = R.get(v2285,R.num("0"))
local v2287 = R.get(v2285,R.num("1"))
local v2288 = R.call(v1736,v2281,v2286)
if R.bin("==",v2288,"") then
R.call(v295["fail"],R.bin("+","missing resolved directory for ",v2286))
end
local v2289 = R.call(R["sha256"],v2286)
R.call(v1735,v2288,R.bin("+",R.bin("+",v2282,"/"),v2289))
R.call(P["push_back"],v2283,R.bin("+",R.bin("+","[packages.\"",v2286),"\"]"))
R.call(P["push_back"],v2283,R.bin("+",R.bin("+","dir = \"",v2289),"\""))
R.call(P["push_back"],v2283,R.bin("+",R.bin("+","version = \"",v2287),"\""))
local v2290 = R.list()
R.call(v1734,v2288,"",v2290)
R.call(P["push_back"],v2283,R.bin("+",R.bin("+","[packages.\"",v2286),"\".files]"))
for v2291 in R.iter(v2290) do
if true then
local v2292 = v2291

R.call(P["push_back"],v2283,R.bin("+",R.bin("+",R.bin("+",R.bin("+","\"",R.get(v2292,R.num("0"))),"\" = '"),R.get(v2292,R.num("1"))),"'"))
end end
end end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2282,"/index.toml"),R.bin("+",R.call(P["join"],v2283,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_vendor") end)
v1691["project_vendor"] = v1761
end
v1 = R.fn("new_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(R.num("0")),R.list(),R.list(),R.list(),R.list(),R.list()) end

end
return R.None
end end
error("no matching clause for new_ctx") end)
v2 = R.fn("ctx_digest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","ctx"},false,false) then
local v2293 = R.patternArg(A,K,0,"src")
local v2294 = R.patternArg(A,K,1,"ctx")

do
local v2295 = R.list(v2293)
for v2296 in R.iter(R.get(v2294,R.num("3"))) do
if true then
local v2297 = v2296

if R.bin(">",R.call(P["len"],v2297),R.num("2")) then
R.call(P["push_back"],v2295,R.get(v2297,R.num("2")))
end
end end
if R.bin(">",R.call(P["len"],v2294),R.num("15")) then
for v2298 in R.iter(R.get(v2294,R.num("15"))) do
if true then
local v2299 = v2298

R.call(P["push_back"],v2295,v2299)
end end
end
do return R.call(v1691["proj_hash_text"],R.call(P["join"],v2295,"\n")) end

end
return R.None
end end
error("no matching clause for ctx_digest") end)
v3 = R.fn("json_escape",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2300 = R.patternArg(A,K,0,"s")

do
local v2301 = R.list()
local v2302 = R.num("1")
local v2303 = R.call(P["len"],v2300)
while R.bin("<=",v2302,v2303) do
local v2304 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2300,v2302)
if R.bin("==",v2304,R.num("34")) then
R.call(P["push_back"],v2301,"\\\"")
elseif R.bin("==",v2304,R.num("92")) then
R.call(P["push_back"],v2301,"\\\\")
elseif R.bin("==",v2304,R.num("10")) then
R.call(P["push_back"],v2301,"\\n")
elseif R.bin("==",v2304,R.num("13")) then
R.call(P["push_back"],v2301,"\\r")
elseif R.bin("==",v2304,R.num("9")) then
R.call(P["push_back"],v2301,"\\t")
else
R.call(P["push_back"],v2301,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2300,v2302,v2302))
end
v2302 = R.assign(v2302,R.bin("+",v2302,R.num("1")))
end
do return R.call(P["join"],v2301,"") end

end
return R.None
end end
error("no matching clause for json_escape") end)
v4 = R.fn("build_cache_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"digest","output"},false,false) then
local v2305 = R.patternArg(A,K,0,"digest")
local v2306 = R.patternArg(A,K,1,"output")

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","{\"digest\": \"",R.call(v3,v2305)),"\", \"output\": \""),R.call(v3,v2306)),"\"}"),"\n") end

end
return R.None
end end
error("no matching clause for build_cache_content") end)
v5 = R.fn("build_cache_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2307 = R.patternArg(A,K,0,"root")
local v2308 = R.patternArg(A,K,1,"output")
local v2309 = R.patternArg(A,K,2,"digest")

do
local v2310 = R.call(P["read_file"],R.bin("+",v2307,"/.simp/cache/build.json"))
if R.call(P["is_err"],v2310) then
do return false end
end
local v2311 = R.call(v4,v2309,v2308)
do return (R.bin("==",R.call(P["unwrap"],v2310),v2311) and R.call(R["path_exists"],v2308)) end

end
return R.None
end end
error("no matching clause for build_cache_read") end)
v6 = R.fn("build_cache_write",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2312 = R.patternArg(A,K,0,"root")
local v2313 = R.patternArg(A,K,1,"output")
local v2314 = R.patternArg(A,K,2,"digest")

do
R.call(R["make_dir"],R.bin("+",v2312,"/.simp/cache"))
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2312,"/.simp/cache/build.json"),R.call(v4,v2314,v2313)))
do return R["None"] end

end
return R.None
end end
error("no matching clause for build_cache_write") end)
v7 = R.fn("abort_parse_errors",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
if R.bin(">",R.call(v295["parser_error_count"]),R.num("0")) then
R.call(v295["print_parser_diagnostics"])
R.call(P["exit"],R.num("1"))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for abort_parse_errors") end)
v8 = R.fn("is_simp_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2315 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">=",R.call(P["len"],v2315),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2315,R.bin("-",R.call(P["len"],v2315),R.num("4")),R.call(P["len"],v2315)),".simp")) end

end
return R.None
end end
error("no matching clause for is_simp_file") end)
v9 = R.fn("collect_simp_files",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","out"},false,false) then
local v2316 = R.patternArg(A,K,0,"dir")
local v2317 = R.patternArg(A,K,1,"out")

do
for v2318 in R.iter(R.call(R["list_dir"],v2316)) do
if true then
local v2319 = v2318

if (((((R.bin("!=",v2319,"packages") and R.bin("!=",v2319,"vendor")) and R.bin("!=",v2319,"target")) and R.bin("!=",v2319,"node_modules")) and R.bin("!=",v2319,".git")) and R.bin("!=",v2319,".simp")) then
local v2320 = R.bin("+",R.bin("+",v2316,"/"),v2319)
local v2321 = R.call(P["read_file"],v2320)
if R.call(P["is_err"],v2321) then
R.call(v9,v2320,v2317)
elseif R.call(v8,v2319) then
if (not R.call(v10,v2317,v2320)) then
R.call(P["push_back"],v2317,v2320)
end
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_simp_files") end)
v10 = R.fn("proj_name_in_list_main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v2322 = R.patternArg(A,K,0,"items")
local v2323 = R.patternArg(A,K,1,"want")

do
for v2324 in R.iter(v2322) do
if true then
local v2325 = v2324

if R.bin("==",v2325,v2323) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list_main") end)
v11 = R.fn("parse_all_sources",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"files"},false,false) then
local v2326 = R.patternArg(A,K,0,"files")

do
for v2327 in R.iter(v2326) do
if true then
local v2328 = v2327

local v2329 = R.call(P["read_file"],v2328)
if R.call(P["is_err"],v2329) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2328),": "),R.call(R["str"],R.call(P["unwrap_err"],v2329))))
end
R.call(v664["set_lex_file"],v2328)
R.call(v295["set_source_file"],v2328)
local v2330 = R.call(v664["lex"],R.call(P["unwrap"],v2329))
local v2331 = R.list(v2330,R.num("0"),false,R.list())
R.call(v295["parse_program"],v2331)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_all_sources") end)
v12 = R.fn("compile_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2332 = R.patternArg(A,K,0,"input")
local v2333 = R.patternArg(A,K,1,"output")

do
R.call(v295["parser_clear"])
local v2334 = R.call(P["read_file"],v2332)
if R.call(P["is_err"],v2334) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2332),": "),R.call(R["str"],R.call(P["unwrap_err"],v2334))))
end
local v2335 = R.call(P["unwrap"],v2334)
R.call(v664["set_lex_file"],v2332)
R.call(v295["set_source_file"],v2332)
local v2336 = R.call(v664["lex"],v2335)
local v2337 = R.list(v2336,R.num("0"),false,R.list())
local v2338 = R.call(v295["parse_program"],v2337)
R.call(v7)
local v2339 = R.call(v1)
R.call(v746["resolve_uses"],v2338,R.call(P["path_dirname"],v2332),v2339)
R.call(v7)
local v2340 = R.call(v1675["runtime_bundle"],R.call(P["path_dirname"],v2332))
local v2341 = R.call(v934["gen_program"],v2338,v2339)
R.call(P["unwrap"],R.call(P["write_file"],v2333,R.bin("+",R.bin("+",R.bin("+",v2340,"\n"),v2341),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_file") end)
v13 = R.fn("compile_project",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output"},false,false) then
local v2342 = R.patternArg(A,K,0,"root")
local v2343 = R.patternArg(A,K,1,"output")

do
R.call(v295["parser_clear"])
local v2344 = R.call(v1691["project_manifest"],v2342)
if R.bin("==",R.call(P["len"],v2344),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2342))
end
local v2345 = R.call(v1691["project_entry_source"],v2342)
local v2346 = R.bin("+",v2342,"/src/main.simp")
if (not R.call(R["path_exists"],v2346)) then
v2346 = R.assign(v2346,R.bin("+",v2342,"/src/lib.simp"))
end
R.call(v664["set_lex_file"],v2346)
R.call(v295["set_source_file"],v2346)
local v2347 = R.call(v664["lex"],v2345)
local v2348 = R.list(v2347,R.num("0"),false,R.list())
local v2349 = R.call(v295["parse_program"],v2348)
local v2350 = R.call(v1)
R.call(v1691["project_load_packages"],v2342,v2344,v2350)
R.call(v746["resolve_uses"],v2349,R.bin("+",v2342,"/src"),v2350)
R.call(v7)
local v2351 = R.call(v1675["runtime_bundle"],v2342)
local v2352 = R.call(v1691["proj_hash_text"],R.call(P["join"],R.list(R.call(v2,v2345,v2350),v2351),"\n"))
if R.call(v5,v2342,v2343,v2352) then
do return R["None"] end
end
local v2353 = R.call(v934["gen_program"],v2349,v2350)
R.call(P["unwrap"],R.call(P["write_file"],v2343,R.bin("+",R.bin("+",R.bin("+",v2351,"\n"),v2353),"\n")))
R.call(v6,v2342,v2343,v2352)
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_project") end)
v14 = R.fn("compile_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2354 = R.patternArg(A,K,0,"input")
local v2355 = R.patternArg(A,K,1,"output")

do
if R.call(v1691["project_is_dir"],v2354) then
R.call(v13,v2354,v2355)
else
R.call(v12,v2354,v2355)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_input") end)
v15 = R.fn("output_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2356 = R.patternArg(A,K,0,"input")

do
if (R.bin(">=",R.call(P["len"],v2356),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2356,R.bin("-",R.call(P["len"],v2356),R.num("4")),R.call(P["len"],v2356)),".simp")) then
do return R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2356,R.num("1"),R.bin("-",R.call(P["len"],v2356),R.num("5"))),".lua") end
end
if R.call(v1691["project_is_dir"],v2356) then
do return R.bin("+",v2356,"/main.lua") end
end
do return R.bin("+",v2356,".lua") end

end
return R.None
end end
error("no matching clause for output_name") end)
v16 = R.fn("check_project_syntax",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2357 = R.patternArg(A,K,0,"root")
local v2358 = R.patternArg(A,K,1,"manifest")

do
local v2359 = R.list()
if R.call(R["path_exists"],R.bin("+",v2357,"/src")) then
R.call(v9,R.bin("+",v2357,"/src"),v2359)
end
if R.call(R["path_exists"],R.bin("+",v2357,"/lib.simp")) then
if (not R.call(v10,v2359,R.bin("+",v2357,"/lib.simp"))) then
R.call(P["push_back"],v2359,R.bin("+",v2357,"/lib.simp"))
end
end
for v2360 in R.iter(R.get(v2358,R.num("3"))) do
if true then
local v2361 = v2360

local v2362 = R.bin("+",R.bin("+",v2357,"/"),v2361)
if R.call(R["path_exists"],R.bin("+",v2362,"/src")) then
R.call(v9,R.bin("+",v2362,"/src"),v2359)
end
end end
for v2363 in R.iter(R.get(v2358,R.num("2"))) do
if true then
local v2364 = v2363

local v2365 = R.bin("+",R.bin("+",v2357,"/"),R.get(v2364,R.num("1")))
if R.call(R["path_exists"],R.bin("+",v2365,"/src")) then
R.call(v9,R.bin("+",v2365,"/src"),v2359)
end
end end
R.call(v11,v2359)
R.call(v7)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_syntax") end)
v17 = R.fn("check_project_semantics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2366 = R.patternArg(A,K,0,"root")
local v2367 = R.patternArg(A,K,1,"manifest")

do
R.call(v295["parser_clear"])
local v2368 = R.call(v1691["project_entry_source"],v2366)
local v2369 = R.bin("+",v2366,"/src/main.simp")
if (not R.call(R["path_exists"],v2369)) then
v2369 = R.assign(v2369,R.bin("+",v2366,"/src/lib.simp"))
end
R.call(v664["set_lex_file"],v2369)
R.call(v295["set_source_file"],v2369)
local v2370 = R.call(v664["lex"],v2368)
local v2371 = R.list(v2370,R.num("0"),false,R.list())
local v2372 = R.call(v295["parse_program"],v2371)
local v2373 = R.call(v1)
R.call(v1691["project_load_packages"],v2366,v2367,v2373)
R.call(v746["resolve_uses"],v2372,R.bin("+",v2366,"/src"),v2373)
R.call(v7)
R.call(v934["gen_program"],v2372,v2373)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_semantics") end)
v18 = R.fn("check_single_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2374 = R.patternArg(A,K,0,"input")

do
R.call(v295["parser_clear"])
R.call(v11,R.list(v2374))
R.call(v7)
R.call(v295["parser_clear"])
local v2375 = R.call(P["read_file"],v2374)
if R.call(P["is_err"],v2375) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2374),": "),R.call(R["str"],R.call(P["unwrap_err"],v2375))))
end
R.call(v664["set_lex_file"],v2374)
R.call(v295["set_source_file"],v2374)
local v2376 = R.call(v664["lex"],R.call(P["unwrap"],v2375))
local v2377 = R.list(v2376,R.num("0"),false,R.list())
local v2378 = R.call(v295["parse_program"],v2377)
local v2379 = R.call(v1)
R.call(v746["resolve_uses"],v2378,R.call(P["path_dirname"],v2374),v2379)
R.call(v7)
R.call(v934["gen_program"],v2378,v2379)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_single_file") end)
v19 = R.fn("check_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2380 = R.patternArg(A,K,0,"input")

do
if R.call(v1691["project_is_dir"],v2380) then
local v2381 = R.call(v1691["project_manifest"],v2380)
R.call(v295["parser_clear"])
R.call(v16,v2380,v2381)
R.call(v17,v2380,v2381)
else
local v2382 = R.call(P["path_dirname"],v2380)
if R.bin("==",R.call(P["path_basename"],v2382),"src") then
local v2383 = R.call(P["path_dirname"],v2382)
if R.call(v1691["project_is_dir"],v2383) then
local v2384 = R.call(v1691["project_manifest"],v2383)
R.call(v295["parser_clear"])
R.call(v16,v2383,v2384)
R.call(v17,v2383,v2384)
do return R["None"] end
end
end
R.call(v18,v2380)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_input") end)
v20 = R.fn("run_build_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2385 = R.patternArg(A,K,0,"args")

do
local v2386 = ""
local v2387 = R.list()
local v2388 = R.num("0")
while R.bin("<",v2388,R.call(P["len"],v2385)) do
local v2389 = R.get(v2385,v2388)
if (R.bin("==",v2389,"-o") or R.bin("==",v2389,"--output")) then
if R.bin(">=",R.bin("+",v2388,R.num("1")),R.call(P["len"],v2385)) then
R.call(v295["fail"],R.bin("+","missing output path after ",v2389))
end
v2386 = R.assign(v2386,R.get(v2385,R.bin("+",v2388,R.num("1"))))
v2388 = R.assign(v2388,R.bin("+",v2388,R.num("2")))
elseif (R.bin("==",v2389,"--bundle") or R.bin("==",v2389,"--locked")) then
v2388 = R.assign(v2388,R.bin("+",v2388,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v2389),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2389,R.num("1"),R.num("2")),"--")) then
v2388 = R.assign(v2388,R.bin("+",v2388,R.num("1")))
else
R.call(P["push_back"],v2387,v2389)
v2388 = R.assign(v2388,R.bin("+",v2388,R.num("1")))
end
end
local v2390 = "."
if R.bin(">",R.call(P["len"],v2387),R.num("1")) then
R.call(v295["fail"],"usage: simpc build [--bundle] [-o OUTPUT] [INPUT]")
end
if R.bin("==",R.call(P["len"],v2387),R.num("1")) then
v2390 = R.assign(v2390,R.get(v2387,R.num("0")))
end
if R.bin("==",v2386,"") then
v2386 = R.assign(v2386,R.call(v15,v2390))
end
R.call(v14,v2390,v2386)
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_build_cli") end)
v21 = R.fn("split_at_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"spec"},false,false) then
local v2391 = R.patternArg(A,K,0,"spec")

do
local v2392 = R.call(P["len"],v2391)
while (R.bin(">=",v2392,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2391,v2392),R.num("64"))) do
v2392 = R.assign(v2392,R.bin("-",v2392,R.num("1")))
end
if (R.bin("<=",v2392,R.num("1")) or R.bin("==",v2392,R.call(P["len"],v2391))) then
R.call(v295["fail"],"expected REPO@v1.2.3")
end
do return R.list(R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2391,R.num("1"),R.bin("-",v2392,R.num("1"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2391,R.bin("+",v2392,R.num("1")),R.call(P["len"],v2391))) end

end
return R.None
end end
error("no matching clause for split_at_version") end)
v22 = R.fn("repo_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v2393 = R.patternArg(A,K,0,"repo")

do
local v2394 = R.call(P["len"],v2393)
while (R.bin(">=",v2394,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2393,v2394),R.num("47"))) do
v2394 = R.assign(v2394,R.bin("-",v2394,R.num("1")))
end
local v2395 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2393,R.bin("+",v2394,R.num("1")),R.call(P["len"],v2393))
if (R.bin(">=",R.call(P["len"],v2395),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2395,R.bin("-",R.call(P["len"],v2395),R.num("3")),R.call(P["len"],v2395)),".git")) then
v2395 = R.assign(v2395,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2395,R.num("1"),R.bin("-",R.call(P["len"],v2395),R.num("4"))))
end
if R.bin("==",R.call(P["len"],v2395),R.num("0")) then
R.call(v295["fail"],"cannot derive dependency alias")
end
local v2396 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2395,R.num("1"))
if (R.bin(">=",v2396,R.num("97")) and R.bin("<=",v2396,R.num("122"))) then
v2395 = R.assign(v2395,R.bin("+",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.bin("-",v2396,R.num("32"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2395,R.num("2"),R.call(P["len"],v2395))))
end
do return v2395 end

end
return R.None
end end
error("no matching clause for repo_alias") end)
v23 = R.fn("run_add_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2397 = R.patternArg(A,K,0,"args")

do
local v2398 = ""
local v2399 = ""
local v2400 = ""
local v2401 = R.list()
local v2402 = R.num("0")
while R.bin("<",v2402,R.call(P["len"],v2397)) do
local v2403 = R.get(v2397,v2402)
if (R.bin("==",v2403,"--kind") or R.bin("==",v2403,"--entry")) then
if R.bin(">=",R.bin("+",v2402,R.num("1")),R.call(P["len"],v2397)) then
R.call(v295["fail"],R.bin("+","missing value after ",v2403))
end
if R.bin("==",v2403,"--kind") then
v2399 = R.assign(v2399,R.get(v2397,R.bin("+",v2402,R.num("1"))))
else
v2400 = R.assign(v2400,R.get(v2397,R.bin("+",v2402,R.num("1"))))
end
v2402 = R.assign(v2402,R.bin("+",v2402,R.num("2")))
elseif (R.bin(">",R.call(P["len"],v2403),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2403,R.num("1"),R.num("2")),"--")) then
v2402 = R.assign(v2402,R.bin("+",v2402,R.num("1")))
else
R.call(P["push_back"],v2401,v2403)
v2402 = R.assign(v2402,R.bin("+",v2402,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v2401),R.num("1")) then
local v2404 = R.call(v21,R.get(v2401,R.num("0")))
v2398 = R.assign(v2398,R.call(v22,R.get(v2404,R.num("0"))))
R.call(v1691["project_add_dependency"],".",v2398,R.get(v2404,R.num("0")),R.get(v2404,R.num("1")),v2399,v2400)
elseif R.bin("==",R.call(P["len"],v2401),R.num("2")) then
local v2405 = R.call(v21,R.get(v2401,R.num("1")))
R.call(v1691["project_add_dependency"],".",R.get(v2401,R.num("0")),R.get(v2405,R.num("0")),R.get(v2405,R.num("1")),v2399,v2400)
else
R.call(v295["fail"],"usage: simpc add [--kind KIND] [--entry FILE] [Alias] REPO@v1.2.3")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_add_cli") end)
v24 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v2406 = R.call(P["cli_args"])
if R.bin("==",R.call(P["len"],v2406),R.num("0")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua | simpc build [-o OUTPUT] [INPUT] | simpc check [INPUT] | simpc init/sync/tidy/add/vendor")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
if R.bin("==",R.get(v2406,R.num("0")),"build") then
R.call(v20,R.dot(v2406,"slice",P["slice"],R.num("1"),R.call(P["len"],v2406)))
do return R["None"] end
end
if R.bin("==",R.get(v2406,R.num("0")),"check") then
local v2407 = "."
if R.bin(">",R.call(P["len"],v2406),R.num("1")) then
v2407 = R.assign(v2407,R.get(v2406,R.num("1")))
end
R.call(v19,v2407)
do return R["None"] end
end
if R.bin("==",R.get(v2406,R.num("0")),"init") then
if R.bin("!=",R.call(P["len"],v2406),R.num("2")) then
R.call(v295["fail"],"usage: simpc init MODULE")
end
R.call(v1691["project_init"],".",R.get(v2406,R.num("1")))
do return R["None"] end
end
if R.bin("==",R.get(v2406,R.num("0")),"sync") then
local v2408 = false
if (R.bin(">",R.call(P["len"],v2406),R.num("1")) and R.bin("==",R.get(v2406,R.num("1")),"--locked")) then
v2408 = R.assign(v2408,true)
end
R.call(v1691["project_sync"],".",v2408)
do return R["None"] end
end
if R.bin("==",R.get(v2406,R.num("0")),"tidy") then
R.call(v1691["project_tidy"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2406,R.num("0")),"add") then
R.call(v23,R.dot(v2406,"slice",P["slice"],R.num("1"),R.call(P["len"],v2406)))
do return R["None"] end
end
if R.bin("==",R.get(v2406,R.num("0")),"vendor") then
R.call(v1691["project_vendor"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2406,R.num("0")),"-o") then
if R.bin("<",R.call(P["len"],v2406),R.num("3")) then
R.call(v295["fail"],"usage: simpc -o OUTPUT INPUT")
end
R.call(v14,R.get(v2406,R.num("2")),R.get(v2406,R.num("1")))
do return R["None"] end
end
if R.bin("<",R.call(P["len"],v2406),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
R.call(v14,R.get(v2406,R.num("0")),R.get(v2406,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v24)

end
