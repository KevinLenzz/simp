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
local function spawn_task(fn,...)
    local args=pack(...)
    args.fn=fn
    local t={kind='Task',co=coroutine.create(function() return args.fn(unpack(args,1,args.n)) end)}
    push(tasks,t)
    return t
end
local function task_yield(...)
    local co,main=coroutine.running()
    if co and not main then return coroutine.yield(...) end
    if tasks.first then tick() end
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
local function actor_reply(reply, value)
    reply.value=value
    reply.ready=true
    local node=reply.waits.first
    if node then wake(node, true) end
end
local function actor_finish(a, reason)
    a.status='stopped'
    if a.name and actor_names[a.name]==a.pid then actor_names[a.name]=nil end
    while a.head<=a.tail do
        local env=a.mailbox[a.head]
        a.mailbox[a.head],a.head=nil,a.head+1
        if env.reply then actor_reply(env.reply,R.Err(reason)) end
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
                if copied_ok then actor_reply(reply,R.Ok(copied))
                else actor_reply(reply,R.Err(actor_error_text(copied))) end
            end
        else
            local reason=actor_error_text(value)
            if reply then actor_reply(reply,R.Err(reason)) end
            a.stop_requested=true
            if not a.stop_reason or a.stop_reason==R.atom('normal') then a.stop_reason=reason end
        end
        if not a.stop_requested then task_yield() end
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
    spawn_task(actor_loop,a)
    return pid
end
function R.actor_spawn(def, ...)
    return spawn_actor(def, nil, pack(...))
end
function R.actor_spawn_named(def, name, ...)
    return spawn_actor(def, name, pack(...))
end
function R.actor_send(pid, v)
    local a=resolve_actor(pid)
    assert(a,'actor is not running')
    actor_deliver(a,{__request=false,msg=actor_copy(v)})
    return R.None
end
function R.ask(pid, msg)
    assert(type(pid)=='table' and pid.kind=='Pid','ask expects an actor Pid')
    local a=resolve_actor(pid)
    if not a then return R.Err(R.atom('stopped')) end
    local reply={waits={first=nil,last=nil}, ready=false}
    actor_deliver(a,{__request=true, reply=reply, msg=actor_copy(msg)})
    if not reply.ready then
        local w={task=current}
        register(w,reply.waits,1)
        park(w)
    end
    if reply.value==nil then return R.Err(R.atom('stopped')) end
    return reply.value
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

-- Algebraic effects with Koka-style annotations. A handler clause returns the
-- value used to resume the handled operation; abort(value) escapes the nearest
-- handle and makes value its result. ? is the built-in Fail effect.
do
local handle_coros=setmetatable({}, {__mode='k'})
local abort_marker={}
R.unwind={}
function R.perform(effect, op, args)
    local co=coroutine.running()
    if co and handle_coros[co] then
        return coroutine.yield({__effect_request=true, effect=effect, op=op, args=args or {}})
    end
    if effect=='Fail' then
        local value=args and args[1] or R.None
        error({[R.unwind]=true, value=value},0)
    end
    error('unhandled effect '..tostring(effect)..'.'..tostring(op),0)
end
function R.handle(effect, clauses, body)
    local co=coroutine.create(body)
    handle_coros[co]=true
    local empty_k=R.map('',{})
    local function step(...)
        local ok, req=coroutine.resume(co,...)
        if not ok then error(req,0) end
        if coroutine.status(co)=='dead' then return req end
        if req==nil then
            if current then coroutine.yield() end
            return step()
        end
        if type(req)=='table' and req.__effect_request then
            if req.effect==effect then
                local clause=clauses[req.op]
                if not clause then error('unhandled effect operation '..effect..'.'..req.op,0) end
                local value=clause(req.args,empty_k)
                return step(value)
            end
            local pco=coroutine.running()
            if pco and handle_coros[pco] then
                local value=coroutine.yield(req)
                return step(value)
            end
            if req.effect=='Fail' then
                error({[R.unwind]=true, value=req.args and req.args[1] or R.None},0)
            end
            error('unhandled effect '..tostring(req.effect)..'.'..tostring(req.op),0)
        end
        error('unexpected yield inside effect handler',0)
    end
    local ok, result=pcall(function() return step() end)
    handle_coros[co]=nil
    if ok then return result end
    if type(result)=='table' and result[abort_marker] then return result.value end
    error(result,0)
end
function R.abort(value)
    error({[abort_marker]=true, value=value},0)
end
function R.effect_op(effect, op)
    return R.fn(effect..'.'..op,function(...)
        local n=select('#',...)
        local a={}
        for i=1,n do a[i]=select(i,...) end
        return R.perform(effect,op,a)
    end)
end
function R.effect_group(effect, names)
    local t={__module=true}
    for _,name in ipairs(names) do t[name]=R.effect_op(effect,name) end
    return t
end
function R.fail(value)
    return R.perform('Fail','fail',{value})
end
R.Fail={__module=true, fail=function(value) return R.perform('Fail','fail',{value}) end}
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

-- `?` performs the built-in Fail effect. Without an explicit handler the
-- effect unwinds to the innermost R.fn boundary, so Result/Option retain their
-- early-return semantics while handle Fail can intercept or recover failures.
function R.propagate(v)
    if R.is(v,'Err') or v==R.None then
        return R.perform('Fail','fail',{v})
    end
    assert(R.is(v,'Ok',1) or R.is(v,'Some',1),'expected Result or Option')
    return v[1]
end
function R.catch(fn)
    return function(...)
        local ok,value=pcall(fn,...)
        if ok then return value end
        if type(value)=='table' and value[R.unwind] then return value.value end
        error(value,0)
    end
end
end

-- Higher-level pure Lua standard library used by the implicit Prelude.
do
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
P["join"] = R.fn("join",assert(R["join"]),"Join values with a separator.")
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
local v356
local v357
local v358 = R.list("","",R.num("1"),R.num("1"))
local v359 = ""
local v360 = R.list()
local v361 = false
v296 = R.fn("set_source_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v362 = R.patternArg(A,K,0,"name")

do
v359 = R.assign(v359,v362)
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
v358 = R.assign(v358,R.list("","",R.num("1"),R.num("1")))
v359 = R.assign(v359,"")
v360 = R.assign(v360,R.list())
v361 = R.assign(v361,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for parser_clear") end)
v295["parser_clear"] = v297
v298 = R.fn("add_diagnostic",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"file","line","col","msg"},false,false) then
local v363 = R.patternArg(A,K,0,"file")
local v364 = R.patternArg(A,K,1,"line")
local v365 = R.patternArg(A,K,2,"col")
local v366 = R.patternArg(A,K,3,"msg")

do
local v367 = R.list(v363,v364,v365,v366)
if R.bin(">",R.call(P["len"],v360),R.num("0")) then
local v368 = R.get(v360,R.bin("-",R.call(P["len"],v360),R.num("1")))
if (((R.bin("==",R.get(v368,R.num("0")),v363) and R.bin("==",R.get(v368,R.num("1")),v364)) and R.bin("==",R.get(v368,R.num("2")),v365)) and R.bin("==",R.get(v368,R.num("3")),v366)) then
do return R["None"] end
end
end
R.call(P["push_back"],v360,v367)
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
do return R.call(P["len"],v360) end

end
return R.None
end end
error("no matching clause for parser_error_count") end)
v295["parser_error_count"] = v299
v300 = R.fn("parser_errors",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return v360 end

end
return R.None
end end
error("no matching clause for parser_errors") end)
v295["parser_errors"] = v300
v301 = R.fn("print_parser_diagnostics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
for v369 in R.iter(v360) do
if true then
local v370 = v369

if R.bin("!=",R.get(v370,R.num("0")),"") then
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.get(v370,R.num("0"))),":"),R.call(R["str"],R.get(v370,R.num("1")))),":"),R.call(R["str"],R.get(v370,R.num("2")))),": "),R.get(v370,R.num("3"))))
else
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.call(R["str"],R.get(v370,R.num("1")))),":"),R.call(R["str"],R.get(v370,R.num("2")))),": "),R.get(v370,R.num("3"))))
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
local v371 = R.patternArg(A,K,0,"msg")

do
local v372 = v358
local v373 = R.num("1")
local v374 = R.num("1")
if (R.bin(">",R.call(P["len"],v372),R.num("3")) and R.bin(">",R.get(v372,R.num("2")),R.num("0"))) then
v373 = R.assign(v373,R.get(v372,R.num("2")))
v374 = R.assign(v374,R.get(v372,R.num("3")))
end
R.call(v298,v359,v373,v374,v371)
v361 = R.assign(v361,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for pfail") end)
v295["pfail"] = v302
v303 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v375 = R.patternArg(A,K,0,"msg")

do
R.call(v302,v375)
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
local v376 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("eof","",R.num("0"),R.num("0")) end
end
local v377 = R.get(v376,R.num("0"))
local v378 = R.get(v376,R.num("1"))
if R.bin("<",v378,R.call(P["len"],v377)) then
local v379 = R.get(v377,v378)
v358 = R.assign(v358,v379)
do return v379 end
end
v358 = R.assign(v358,R.list("eof","",R.num("0"),R.num("0")))
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk") end)
v295["tk"] = v304
v305 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v380 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v304,v380),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v295["tt"] = v305
v306 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v381 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v304,v381),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v295["tk_kind"] = v306
v307 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v382 = R.patternArg(A,K,0,"ps")

do
local v383 = R.get(v382,R.num("0"))
local v384 = R.bin("+",R.get(v382,R.num("1")),R.num("1"))
if R.bin("<",v384,R.call(P["len"],v383)) then
do return R.get(R.get(v383,v384),R.num("1")) end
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
local v385 = R.patternArg(A,K,0,"ps")
local v386 = R.patternArg(A,K,1,"offset")

do
local v387 = R.get(v385,R.num("0"))
local v388 = R.bin("+",R.get(v385,R.num("1")),v386)
if R.bin("<",v388,R.call(P["len"],v387)) then
do return R.get(v387,v388) end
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
local v389 = R.patternArg(A,K,0,"ps")

do
if (not v361) then
R.set(v389,R.num("1"),R.bin("+",R.get(v389,R.num("1")),R.num("1")))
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
local v390 = R.patternArg(A,K,0,"ps")
local v391 = R.patternArg(A,K,1,"text")

do
if v361 then
do return false end
end
if R.bin("==",R.call(v305,v390),v391) then
R.call(v309,v390)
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
local v392 = R.patternArg(A,K,0,"ps")

do
local v393 = R.call(v304,v392)
if R.bin("==",R.get(v393,R.num("0")),"nl") then
do return "newline" end
end
if R.bin("==",R.get(v393,R.num("0")),"eof") then
do return "end of file" end
end
if R.bin("==",R.get(v393,R.num("1")),"") then
do return R.get(v393,R.num("0")) end
end
do return R.get(v393,R.num("1")) end

end
return R.None
end end
error("no matching clause for token_label") end)
v295["token_label"] = v311
v312 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v394 = R.patternArg(A,K,0,"ps")
local v395 = R.patternArg(A,K,1,"text")

do
if v361 then
do return R["None"] end
end
if (not R.call(v310,v394,v395)) then
R.call(v302,R.bin("+",R.bin("+",R.bin("+","expected ",v395)," got "),R.call(v311,v394)))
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
local v396 = R.patternArg(A,K,0,"ps")
local v397 = R.patternArg(A,K,1,"kind")

do
if v361 then
do return R["None"] end
end
if R.bin("!=",R.call(v306,v396),v397) then
R.call(v302,R.bin("+",R.bin("+",R.bin("+","expected ",v397)," token got "),R.call(v311,v396)))
end
R.call(v309,v396)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v295["need_kind"] = v313
v314 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v398 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v306,v398),"nl") then
R.call(v309,v398)
elseif (R.bin(">",R.call(P["len"],v398),R.num("2")) and R.get(v398,R.num("2"))) then
R.set(v398,R.num("2"),false)
else
R.call(v313,v398,"nl")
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
local v399 = R.patternArg(A,K,0,"s")

do
local v400 = R.num("1")
local v401 = R.call(P["len"],v399)
while (R.bin("<=",v400,v401) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v399,v400),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v399,v400),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v399,v400),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v399,v400),R.num("13")))) do
v400 = R.assign(v400,R.bin("+",v400,R.num("1")))
end
while (R.bin(">=",v401,v400) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v399,v401),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v399,v401),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v399,v401),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v399,v401),R.num("13")))) do
v401 = R.assign(v401,R.bin("-",v401,R.num("1")))
end
if R.bin("<",v401,v400) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v399,v400,v401) end

end
return R.None
end end
error("no matching clause for trim_doc") end)
v295["trim_doc"] = v315
v316 = R.fn("pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v402 = R.patternArg(A,K,0,"ps")

do
if R.bin(">",R.call(P["len"],v402),R.num("4")) then
do return R.get(v402,R.num("4")) end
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
local v403 = R.patternArg(A,K,0,"ps")
local v404 = R.patternArg(A,K,1,"text")

do
while R.bin("<=",R.call(P["len"],v403),R.num("4")) do
R.call(P["push_back"],v403,"")
end
R.set(v403,R.num("4"),v404)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_pending_doc") end)
v295["set_pending_doc"] = v317
v318 = R.fn("clear_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v405 = R.patternArg(A,K,0,"ps")

do
while R.bin("<=",R.call(P["len"],v405),R.num("4")) do
R.call(P["push_back"],v405,"")
end
R.set(v405,R.num("4"),"")
do return R["None"] end

end
return R.None
end end
error("no matching clause for clear_pending_doc") end)
v295["clear_pending_doc"] = v318
v319 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v406 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v406,"or") or R.bin("==",v406,"||")) then
do return R.num("1") end
end
if (R.bin("==",v406,"and") or R.bin("==",v406,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v406,"==") or R.bin("==",v406,"!=")) or R.bin("==",v406,"<")) or R.bin("==",v406,"<=")) or R.bin("==",v406,">")) or R.bin("==",v406,">=")) then
do return R.num("3") end
end
if (R.bin("==",v406,"+") or R.bin("==",v406,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v406,"*") or R.bin("==",v406,"/")) or R.bin("==",v406,"%")) then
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
local v407 = R.patternArg(A,K,0,"ps")
local v408 = R.patternArg(A,K,1,"start_pos")

do
local v409 = R.get(v407,R.num("0"))
local v410 = v408
local v411 = R.num("0")
local v412 = R.call(P["len"],v409)
while R.bin("<",v410,v412) do
local v413 = R.get(R.get(v409,v410),R.num("0"))
if R.bin("==",v413,"eof") then
break
end
if R.bin("==",v413,"nl") then
if R.bin("==",v411,R.num("0")) then
v410 = R.assign(v410,R.bin("+",v410,R.num("1")))
if (R.bin("<",v410,v412) and R.bin("==",R.get(R.get(v409,v410),R.num("0")),"indent")) then
v411 = R.assign(v411,R.num("1"))
v410 = R.assign(v410,R.bin("+",v410,R.num("1")))
else
break
end
else
v410 = R.assign(v410,R.bin("+",v410,R.num("1")))
end
elseif R.bin("==",v413,"indent") then
v411 = R.assign(v411,R.bin("+",v411,R.num("1")))
v410 = R.assign(v410,R.bin("+",v410,R.num("1")))
elseif R.bin("==",v413,"dedent") then
if R.bin("==",v411,R.num("0")) then
break
end
v411 = R.assign(v411,R.bin("-",v411,R.num("1")))
v410 = R.assign(v410,R.bin("+",v410,R.num("1")))
if R.bin("==",v411,R.num("0")) then
break
end
else
v410 = R.assign(v410,R.bin("+",v410,R.num("1")))
end
end
R.set(v407,R.num("1"),v410)
v361 = R.assign(v361,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for recover_statement") end)
v295["recover_statement"] = v320
v321 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v414 = R.patternArg(A,K,0,"ps")

do
local v415 = R.list()
while R.bin("!=",R.call(v306,v414),"eof") do
if R.bin("==",R.call(v306,v414),"nl") then
R.call(v309,v414)
elseif R.bin("==",R.call(v306,v414),"doc") then
R.call(v317,v414,R.call(v315,R.get(R.call(v304,v414),R.num("1"))))
R.call(v309,v414)
else
local v416 = R.get(v414,R.num("1"))
local v417 = R.call(v346,v414)
if v361 then
R.call(v318,v414)
R.call(v320,v414,v416)
else
R.call(P["push_back"],v415,v417)
R.call(v318,v414)
end
end
end
do return v415 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v295["parse_program"] = v321
v322 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v418 = R.patternArg(A,K,0,"ps")

do
R.call(v313,v418,"nl")
R.call(v313,v418,"indent")
local v419 = R.list()
while (R.bin("!=",R.call(v306,v418),"dedent") and R.bin("!=",R.call(v306,v418),"eof")) do
if R.bin("==",R.call(v306,v418),"nl") then
R.call(v309,v418)
elseif R.bin("==",R.call(v306,v418),"doc") then
R.call(v317,v418,R.call(v315,R.get(R.call(v304,v418),R.num("1"))))
R.call(v309,v418)
else
local v420 = R.get(v418,R.num("1"))
local v421 = R.call(v346,v418)
if v361 then
R.call(v318,v418)
R.call(v320,v418,v420)
else
R.call(P["push_back"],v419,v421)
R.call(v318,v418)
end
end
end
R.call(v313,v418,"dedent")
do return v419 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v295["parse_block"] = v322
v323 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v422 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v422)
local v423 = R.list()
local v424 = R.call(v347,v422)
R.call(v312,v422,":")
local v425 = R.call(v322,v422)
R.call(P["push_back"],v423,R.list(v424,v425))
while R.bin("==",R.call(v305,v422),"elif") do
R.call(v309,v422)
local v426 = R.call(v347,v422)
R.call(v312,v422,":")
local v427 = R.call(v322,v422)
R.call(P["push_back"],v423,R.list(v426,v427))
end
local v428 = R.list()
if R.bin("==",R.call(v305,v422),"else") then
R.call(v309,v422)
R.call(v312,v422,":")
v428 = R.assign(v428,R.call(v322,v422))
end
do return R.list("if",v423,v428) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v295["parse_if"] = v323
v324 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v429 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v429)
local v430 = R.call(v347,v429)
R.call(v312,v429,":")
local v431 = R.call(v322,v429)
do return R.list("while",v430,v431) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v295["parse_while"] = v324
v325 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v432 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("pwild") end
end
local v433 = R.call(v328,v432)
if (not R.call(v310,v432,",")) then
do return v433 end
end
local v434 = R.list(v433)
while true do
if v361 then
break
end
R.call(P["push_back"],v434,R.call(v328,v432))
if (not R.call(v310,v432,",")) then
break
end
end
do return R.list("ptuple",v434) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v295["parse_pattern_multi"] = v325
v326 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v435 = R.patternArg(A,K,0,"ps")
local v436 = R.patternArg(A,K,1,"kind")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v435)
local v437 = R.call(v325,v435)
R.call(v312,v435,"in")
local v438 = R.call(v347,v435)
R.call(v312,v435,":")
local v439 = R.call(v322,v435)
if R.bin("==",v436,"efor") then
do return R.list("for",v437,v438,v439,true) end
end
do return R.list("for",v437,v438,v439,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v295["parse_for"] = v326
v327 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v440 = R.patternArg(A,K,0,"ps")
local v441 = R.patternArg(A,K,1,"typ")

do
local v442 = R.list()
local v443 = R.list()
if (not R.call(v310,v440,"}")) then
while true do
if v361 then
break
end
local v444 = R.call(v304,v440)
local v445 = R.get(v444,R.num("0"))
local v446 = R.get(v444,R.num("1"))
if R.bin("==",v445,"atom") then
R.call(v309,v440)
local v447 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v446,R.num("2"),R.call(P["len"],v446))
R.call(P["push_back"],v442,R.list("atom",v447))
if R.call(v310,v440,":") then
R.call(P["push_back"],v443,R.call(v328,v440))
else
R.call(P["push_back"],v443,R.list("pvar",v447))
end
elseif R.bin("==",v445,"str") then
R.call(v309,v440)
R.call(P["push_back"],v442,R.list("str",v446))
R.call(v312,v440,":")
R.call(P["push_back"],v443,R.call(v328,v440))
elseif R.bin("==",v446,"[") then
R.call(v309,v440)
local v448 = R.call(v347,v440)
R.call(v312,v440,"]")
R.call(v312,v440,":")
R.call(P["push_back"],v442,v448)
R.call(P["push_back"],v443,R.call(v328,v440))
elseif R.bin("==",v445,"name") then
R.call(v309,v440)
R.call(P["push_back"],v442,R.list("atom",v446))
if R.call(v310,v440,":") then
R.call(P["push_back"],v443,R.call(v328,v440))
else
R.call(P["push_back"],v443,R.list("pvar",v446))
end
else
R.call(v302,R.bin("+","bad map pattern key ",v446))
break
end
if (not R.call(v310,v440,",")) then
R.call(v312,v440,"}")
break
end
end
end
do return R.list("pmap",v441,v442,v443) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v295["parse_map_pattern"] = v327
v328 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v449 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("pwild") end
end
local v450 = R.call(v304,v449)
local v451 = R.get(v450,R.num("0"))
local v452 = R.get(v450,R.num("1"))
if R.bin("==",v452,"{") then
R.call(v309,v449)
do return R.call(v327,v449,"") end
end
if ((R.bin("==",v451,"name") and R.bin("==",R.call(v307,v449),"%")) and R.bin("==",R.get(R.call(v308,v449,R.num("2")),R.num("1")),"{")) then
R.call(v309,v449)
R.call(v309,v449)
R.call(v309,v449)
do return R.call(v327,v449,v452) end
end
if R.bin("==",v452,"_") then
R.call(v309,v449)
do return R.list("pwild") end
end
if R.bin("==",v451,"num") then
R.call(v309,v449)
do return R.list("plit",R.list("num",v452)) end
end
if R.bin("==",v452,"^") then
R.call(v309,v449)
local v453 = R.call(v305,v449)
R.call(v309,v449)
do return R.list("plit",R.list("var",v453)) end
end
if R.bin("==",v452,"$") then
R.call(v309,v449)
local v454 = R.call(v305,v449)
R.call(v309,v449)
do return R.list("plit",R.list("var",v454)) end
end
if ((R.bin("==",v451,"name") and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v452,R.num("1"),R.num("1")),"$")) and R.bin(">",R.call(P["len"],v452),R.num("1"))) then
R.call(v309,v449)
do return R.list("plit",R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v452,R.num("2"),R.call(P["len"],v452)))) end
end
if R.bin("==",v451,"str") then
R.call(v309,v449)
if ((R.bin("==",R.call(v305,v449),"<>") or R.bin("==",R.call(v305,v449),"+")) or R.bin("==",R.call(v305,v449),"..")) then
R.call(v309,v449)
do return R.list("pprefix",R.list("str",v452),R.call(v328,v449)) end
end
do return R.list("plit",R.list("str",v452)) end
end
if R.bin("==",v451,"atom") then
R.call(v309,v449)
local v455 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v452,R.num("2"),R.call(P["len"],v452))
if R.bin("==",R.call(v305,v449),"(") then
R.call(v309,v449)
local v456 = R.list()
if (not R.call(v310,v449,")")) then
while true do
if v361 then
break
end
R.call(P["push_back"],v456,R.call(v328,v449))
if (not R.call(v310,v449,",")) then
R.call(v312,v449,")")
break
end
end
end
do return R.list("ptag",v455,v456) end
end
do return R.list("plit",R.list("atom",v455)) end
end
if (R.bin("==",v452,"true") or R.bin("==",v452,"false")) then
R.call(v309,v449)
do return R.list("plit",R.list("bool",v452)) end
end
if R.bin("==",v452,"None") then
R.call(v309,v449)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v452,"[") then
R.call(v309,v449)
local v457 = R.list()
local v458 = R.list()
if (not R.call(v310,v449,"]")) then
while true do
if v361 then
break
end
R.call(P["push_back"],v457,R.call(v328,v449))
if R.call(v310,v449,"|") then
v458 = R.assign(v458,R.list(R.call(v328,v449)))
R.call(v312,v449,"]")
break
end
if (not R.call(v310,v449,",")) then
R.call(v312,v449,"]")
break
end
end
end
do return R.list("plist",v457,v458) end
end
if R.bin("==",v452,"(") then
R.call(v309,v449)
local v459 = R.list()
if (not R.call(v310,v449,")")) then
while true do
if v361 then
break
end
R.call(P["push_back"],v459,R.call(v328,v449))
if (not R.call(v310,v449,",")) then
R.call(v312,v449,")")
break
end
end
end
do return R.list("ptuple",v459) end
end
if R.bin("==",v451,"name") then
R.call(v309,v449)
if R.bin("==",R.call(v305,v449),"(") then
R.call(v309,v449)
local v460 = R.list()
if (not R.call(v310,v449,")")) then
while true do
if v361 then
break
end
R.call(P["push_back"],v460,R.call(v328,v449))
if (not R.call(v310,v449,",")) then
R.call(v312,v449,")")
break
end
end
end
do return R.list("ptag",v452,v460) end
end
do return R.list("pvar",v452) end
end
R.call(v302,R.bin("+","bad pattern token ",v452))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v295["parse_pattern"] = v328
v329 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v461 = R.patternArg(A,K,0,"ps")
local v462 = R.patternArg(A,K,1,"mode")

do
if v361 then
do return R.list() end
end
local v463 = R.list()
local v464 = R.num("0")
while true do
if v361 then
break
end
local v465 = R.call(v304,v461)
local v466 = R.get(v465,R.num("0"))
local v467 = R.get(v465,R.num("1"))
if (((R.bin("==",v466,"eof") or R.bin("==",v466,"nl")) or R.bin("==",v466,"indent")) or R.bin("==",v466,"dedent")) then
break
end
if R.bin("==",v464,R.num("0")) then
if (R.bin("==",v462,"param") and ((R.bin("==",v467,",") or R.bin("==",v467,")")) or R.bin("==",v467,"\\\\"))) then
break
end
if (R.bin("==",v462,"closure_param") and ((R.bin("==",v467,",") or R.bin("==",v467,"|")) or R.bin("==",v467,")"))) then
break
end
if (R.bin("==",v462,"return") and (R.bin("==",v467,"=") or R.bin("==",v467,"when"))) then
break
end
if (R.bin("==",v462,"decl") and (R.bin("==",v467,"=") or R.bin("==",v467,":="))) then
break
end
end
if ((R.bin("==",v467,"(") or R.bin("==",v467,"[")) or R.bin("==",v467,"{")) then
v464 = R.assign(v464,R.bin("+",v464,R.num("1")))
elseif ((R.bin("==",v467,")") or R.bin("==",v467,"]")) or R.bin("==",v467,"}")) then
v464 = R.assign(v464,R.bin("-",v464,R.num("1")))
end
R.call(P["push_back"],v463,v467)
R.call(v309,v461)
end
do return v463 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v295["read_annotation"] = v329
v330 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v468 = R.patternArg(A,K,0,"ps")
local v469 = R.patternArg(A,K,1,"closing")

do
R.call(v312,v468,"(")
local v470 = R.list()
local v471 = R.list()
local v472 = R.list()
local v473 = R.list()
local v474 = R.num("0")
if (not R.call(v310,v468,")")) then
while true do
if v361 then
break
end
if (R.bin("==",R.call(v305,v468),"*") or R.bin("==",R.call(v305,v468),"**")) then
local v475 = R.call(v305,v468)
R.call(v309,v468)
local v476 = R.call(v328,v468)
if R.call(v310,v468,":") then
v476 = R.assign(v476,R.list("pann",v476,R.call(v329,v468,"param")))
end
if R.bin("==",v475,"**") then
v473 = R.assign(v473,v476)
else
v472 = R.assign(v472,v476)
end
else
R.call(P["push_back"],v470,R.call(v328,v468))
R.call(P["push_back"],v471,R.list())
if R.call(v310,v468,":") then
local v477 = R.call(v329,v468,"param")
local v478 = v474
while R.bin("<",v478,R.call(P["len"],v470)) do
R.set(v470,v478,R.list("pann",R.get(v470,v478),v477))
v478 = R.assign(v478,R.bin("+",v478,R.num("1")))
end
v474 = R.assign(v474,R.call(P["len"],v470))
end
if R.call(v310,v468,"\\\\") then
R.set(v471,R.bin("-",R.call(P["len"],v471),R.num("1")),R.list(R.call(v347,v468)))
end
end
if (not R.call(v310,v468,",")) then
R.call(v312,v468,v469)
break
end
end
end
do return R.list(v470,v471,v472,v473) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v295["parse_params"] = v330
v331 = R.fn("parse_closure_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v479 = R.patternArg(A,K,0,"ps")

do
local v480 = R.list()
local v481 = R.list()
local v482 = R.list()
if R.bin("==",R.call(v305,v479),"|") then
R.call(v309,v479)
do return R.list(v480,v481,v482) end
end
while true do
if v361 then
break
end
if (R.bin("==",R.call(v305,v479),"*") or R.bin("==",R.call(v305,v479),"**")) then
local v483 = R.call(v305,v479)
R.call(v309,v479)
local v484 = R.call(v328,v479)
if R.bin("==",v483,"**") then
v482 = R.assign(v482,v484)
else
v481 = R.assign(v481,v484)
end
else
local v485 = R.call(v328,v479)
if R.call(v310,v479,":") then
v485 = R.assign(v485,R.list("pann",v485,R.call(v329,v479,"closure_param")))
end
R.call(P["push_back"],v480,v485)
end
if (not R.call(v310,v479,",")) then
R.call(v312,v479,"|")
break
end
end
do return R.list(v480,v481,v482) end

end
return R.None
end end
error("no matching clause for parse_closure_params") end)
v295["parse_closure_params"] = v331
v332 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v486 = R.patternArg(A,K,0,"ps")

do
local v487 = R.list()
while R.bin("==",R.call(v305,v486),"'") do
R.call(v309,v486)
local v488 = R.call(v305,v486)
R.call(v309,v486)
R.call(P["push_back"],v487,R.bin("+","'",v488))
end
do return v487 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v295["parse_clause_generics"] = v332
v333 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","decorators","doc"},false,false) then
local v489 = R.patternArg(A,K,0,"ps")
local v490 = R.patternArg(A,K,1,"decorators")
local v491 = R.patternArg(A,K,2,"doc")

do
local v492 = R.call(v305,v489)
R.call(v309,v489)
local v493 = R.call(v305,v489)
R.call(v309,v489)
local v494 = R.list()
while true do
if v361 then
break
end
local v495 = R.call(v332,v489)
if R.bin("!=",R.call(v305,v489),"(") then
R.call(v302,"expected function parameters")
break
end
local v496 = R.call(v330,v489,")")
local v497 = R.get(v496,R.num("0"))
local v498 = R.get(v496,R.num("1"))
local v499 = R.get(v496,R.num("2"))
local v500 = R.get(v496,R.num("3"))
local v501 = R.list()
local v502 = R.list()
if R.call(v310,v489,":") then
if R.bin("==",R.call(v305,v489),"<") then
v502 = R.assign(v502,R.call(v342,v489))
if (R.bin("!=",R.call(v305,v489),"=") and R.bin("!=",R.call(v305,v489),"when")) then
v501 = R.assign(v501,R.call(v329,v489,"return"))
end
else
v501 = R.assign(v501,R.call(v329,v489,"return"))
end
end
local v503 = R.list()
if R.call(v310,v489,"when") then
v503 = R.assign(v503,R.list(R.call(v347,v489)))
end
R.call(v312,v489,"=")
local v504 = R.call(v322,v489)
R.call(P["push_back"],v494,R.list(v497,v498,v503,v504,v501,v495,v499,v500,v502))
if (((R.bin("==",R.call(v305,v489),"fun") or R.bin("==",R.call(v305,v489),"op")) and R.bin("==",R.call(v305,v489),v492)) and R.bin("==",R.call(v307,v489),v493)) then
R.call(v309,v489)
R.call(v309,v489)
else
break
end
end
do return R.list(v492,v493,v494,v490,v491) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v295["parse_function"] = v333
v334 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v505 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v505)
local v506 = R.call(v305,v505)
R.call(v309,v505)
local v507 = R.list()
while R.bin("==",R.call(v305,v505),"'") do
R.call(v309,v505)
R.call(P["push_back"],v507,R.bin("+","'",R.call(v305,v505)))
R.call(v309,v505)
end
R.call(v312,v505,"=")
local v508 = R.call(v329,v505,"typedef")
R.call(v314,v505)
do return R.list("typedef",v506,v507,v508) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v295["parse_typedef"] = v334
v335 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v509 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v509)
local v510 = R.list(R.list("name",R.call(v305,v509)))
R.call(v309,v509)
while true do
if v361 then
break
end
if R.bin("==",R.call(v305,v509),"...") then
R.call(v309,v509)
R.call(P["push_back"],v510,R.list("all"))
break
end
if (not R.call(v310,v509,".")) then
break
end
if R.bin("==",R.call(v305,v509),"...") then
R.call(v309,v509)
R.call(P["push_back"],v510,R.list("all"))
break
end
if R.call(v310,v509,"{") then
local v511 = R.list()
if (not R.call(v310,v509,"}")) then
while true do
if v361 then
break
end
R.call(P["push_back"],v511,R.call(v305,v509))
R.call(v309,v509)
if (not R.call(v310,v509,",")) then
R.call(v312,v509,"}")
break
end
end
end
R.call(P["push_back"],v510,R.list("group",v511))
break
end
R.call(P["push_back"],v510,R.list("name",R.call(v305,v509)))
R.call(v309,v509)
end
R.call(v314,v509)
do return R.list("use",v510) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v295["parse_use"] = v335
v336 = R.fn("parse_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v512 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v512)
local v513 = R.call(v305,v512)
R.call(v309,v512)
R.call(v312,v512,":")
local v514 = R.call(v322,v512)
do return R.list("mod",v513,v514) end

end
return R.None
end end
error("no matching clause for parse_mod") end)
v295["parse_mod"] = v336
v337 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v515 = R.patternArg(A,K,0,"ps")
local v516 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v515),R.num("4")) then
do return false end
end
for v517 in R.iter(R.get(v515,R.num("3"))) do
if true then
local v518 = v517

if R.bin("==",v518,v516) then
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
local v519 = R.patternArg(A,K,0,"ps")
local v520 = R.patternArg(A,K,1,"want")

do
local v521 = R.get(v519,R.num("0"))
local v522 = R.get(v519,R.num("1"))
local v523 = R.num("0")
while R.bin("<",v522,R.call(P["len"],v521)) do
local v524 = R.get(v521,v522)
local v525 = R.get(v524,R.num("0"))
local v526 = R.get(v524,R.num("1"))
if (((R.bin("==",v525,"nl") or R.bin("==",v525,"eof")) or R.bin("==",v525,"indent")) or R.bin("==",v525,"dedent")) then
do return false end
end
if (R.bin("==",v523,R.num("0")) and R.bin("==",v526,v520)) then
do return true end
end
if ((R.bin("==",v526,"(") or R.bin("==",v526,"[")) or R.bin("==",v526,"{")) then
v523 = R.assign(v523,R.bin("+",v523,R.num("1")))
elseif ((R.bin("==",v526,")") or R.bin("==",v526,"]")) or R.bin("==",v526,"}")) then
v523 = R.assign(v523,R.bin("-",v523,R.num("1")))
end
v522 = R.assign(v522,R.bin("+",v522,R.num("1")))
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
local v527 = R.patternArg(A,K,0,"ps")

do
local v528 = R.list()
if v361 then
do return v528 end
end
if R.call(v310,v527,")") then
do return v528 end
end
while true do
if v361 then
break
end
if R.call(v310,v527,"*") then
R.call(P["push_back"],v528,R.list("spread",R.call(v347,v527)))
elseif R.call(v310,v527,"**") then
R.call(P["push_back"],v528,R.list("kwspread",R.call(v347,v527)))
elseif (R.bin("==",R.call(v306,v527),"name") and R.bin("==",R.call(v307,v527),"=")) then
local v529 = R.call(v305,v527)
R.call(v309,v527)
R.call(v309,v527)
R.call(P["push_back"],v528,R.list("named",v529,R.call(v347,v527)))
else
R.call(P["push_back"],v528,R.call(v347,v527))
end
if R.call(v310,v527,",") then
if R.call(v310,v527,")") then
break
end
else
R.call(v312,v527,")")
break
end
end
do return v528 end

end
return R.None
end end
error("no matching clause for parse_arg_list") end)
v295["parse_arg_list"] = v339
v340 = R.fn("parse_decorator_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v530 = R.patternArg(A,K,0,"ps")

do
local v531 = R.call(v304,v530)
R.call(v309,v530)
local v532 = R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v531,R.num("1")),R.num("2"),R.call(P["len"],R.get(v531,R.num("1")))))
if R.bin("==",R.call(v305,v530),"(") then
R.call(v309,v530)
v532 = R.assign(v532,R.list("call",v532,R.call(v339,v530)))
end
do return v532 end

end
return R.None
end end
error("no matching clause for parse_decorator_expr") end)
v295["parse_decorator_expr"] = v340
v341 = R.fn("scan_send",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v533 = R.patternArg(A,K,0,"ps")

do
local v534 = R.get(v533,R.num("0"))
local v535 = R.get(v533,R.num("1"))
local v536 = R.num("0")
local v537 = true
while R.bin("<",v535,R.call(P["len"],v534)) do
local v538 = R.get(v534,v535)
local v539 = R.get(v538,R.num("0"))
local v540 = R.get(v538,R.num("1"))
if (((R.bin("==",v539,"nl") or R.bin("==",v539,"eof")) or R.bin("==",v539,"indent")) or R.bin("==",v539,"dedent")) then
do return false end
end
if R.bin("==",v536,R.num("0")) then
if (R.bin("==",v540,":=") or R.bin("==",v540,"=")) then
do return false end
end
if R.bin("==",v540,"<-") then
if v537 then
do return false end
end
local v541 = R.get(R.get(v534,R.bin("-",v535,R.num("1"))),R.num("1"))
if ((R.bin("!=",R.call(v319,v541),R.num("0")) or R.bin("==",v541,"not")) or R.bin("==",v541,"!")) then
do local unused = R["None"] end
else
do return true end
end
end
end
if ((R.bin("==",v540,"(") or R.bin("==",v540,"[")) or R.bin("==",v540,"{")) then
v536 = R.assign(v536,R.bin("+",v536,R.num("1")))
elseif ((R.bin("==",v540,")") or R.bin("==",v540,"]")) or R.bin("==",v540,"}")) then
v536 = R.assign(v536,R.bin("-",v536,R.num("1")))
end
v537 = R.assign(v537,false)
v535 = R.assign(v535,R.bin("+",v535,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_send") end)
v295["scan_send"] = v341
v342 = R.fn("read_effect_row",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v542 = R.patternArg(A,K,0,"ps")

do
local v543 = R.list()
if (not R.call(v310,v542,"<")) then
R.call(v302,"expected < to start effect annotation")
do return v543 end
end
while (not v361) do
local v544 = R.call(v304,v542)
if (((R.bin("==",R.get(v544,R.num("0")),"eof") or R.bin("==",R.get(v544,R.num("0")),"nl")) or R.bin("==",R.get(v544,R.num("0")),"indent")) or R.bin("==",R.get(v544,R.num("0")),"dedent")) then
R.call(v302,"unterminated effect annotation")
break
end
if R.call(v310,v542,">") then
break
end
if ((((R.bin("!=",R.call(v305,v542),",") and R.bin("!=",R.call(v305,v542),"|")) and R.bin("!=",R.get(v544,R.num("0")),"name")) and R.bin("!=",R.get(v544,R.num("0")),"type_var")) and (not (R.bin(">",R.call(P["len"],R.get(v544,R.num("1"))),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v544,R.num("1")),R.num("1"),R.num("1")),"'")))) then
R.call(v302,R.bin("+","unexpected token in effect annotation: ",R.get(v544,R.num("1"))))
break
end
R.call(P["push_back"],v543,R.call(v305,v542))
R.call(v309,v542)
end
do return v543 end

end
return R.None
end end
error("no matching clause for read_effect_row") end)
v295["read_effect_row"] = v342
v343 = R.fn("parse_effect",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v545 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v545)
if R.bin("!=",R.call(v306,v545),"name") then
R.call(v302,"expected effect name")
do return R.list("error") end
end
local v546 = R.call(v305,v545)
if ((R.bin("==",R.call(P["len"],v546),R.num("0")) or R.bin("<",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v546,R.num("1")),R.num("65"))) or R.bin(">",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v546,R.num("1")),R.num("90"))) then
R.call(v302,R.bin("+","expected uppercase effect name, got ",v546))
end
R.call(v309,v545)
R.call(v312,v545,":")
R.call(v313,v545,"nl")
R.call(v313,v545,"indent")
local v547 = R.list()
while (((not v361) and R.bin("!=",R.call(v306,v545),"dedent")) and R.bin("!=",R.call(v306,v545),"eof")) do
if (R.bin("==",R.call(v306,v545),"nl") or R.bin("==",R.call(v306,v545),"doc")) then
R.call(v309,v545)
else
if R.bin("!=",R.call(v306,v545),"name") then
R.call(v302,"expected operation name")
break
end
local v548 = R.call(v305,v545)
R.call(v309,v545)
if R.bin("!=",R.call(v305,v545),"(") then
R.call(v302,"expected ( after operation name")
break
end
local v549 = R.call(v330,v545,")")
local v550 = R.list()
if R.call(v310,v545,":") then
v550 = R.assign(v550,R.call(v329,v545,"return"))
end
R.call(v314,v545)
R.call(P["push_back"],v547,R.list(v548,R.get(v549,R.num("0")),v550))
end
end
R.call(v313,v545,"dedent")
do return R.list("effect",v546,v547) end

end
return R.None
end end
error("no matching clause for parse_effect") end)
v295["parse_effect"] = v343
v344 = R.fn("parse_handle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v551 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v551)
if R.bin("!=",R.call(v306,v551),"name") then
R.call(v302,"expected effect name after handle")
do return R.list("error") end
end
local v552 = R.call(v305,v551)
R.call(v309,v551)
R.call(v312,v551,":")
R.call(v313,v551,"nl")
R.call(v313,v551,"indent")
local v553 = R.list()
while (((not v361) and R.bin("!=",R.call(v306,v551),"dedent")) and R.bin("!=",R.call(v306,v551),"eof")) do
if (R.bin("==",R.call(v306,v551),"nl") or R.bin("==",R.call(v306,v551),"doc")) then
R.call(v309,v551)
else
if R.bin("!=",R.call(v306,v551),"name") then
R.call(v302,"expected operation name in handler")
break
end
local v554 = R.call(v305,v551)
R.call(v309,v551)
if R.bin("!=",R.call(v305,v551),"(") then
R.call(v302,"expected ( after handler operation")
break
end
local v555 = R.call(v330,v551,")")
local v556 = R.get(v555,R.num("0"))
local v557 = R.list()
if R.call(v310,v551,"when") then
v557 = R.assign(v557,R.list(R.call(v347,v551)))
end
R.call(v312,v551,"=>")
local v558 = R.list()
if R.bin("==",R.call(v306,v551),"nl") then
v558 = R.assign(v558,R.call(v322,v551))
else
local v559 = R.call(v347,v551)
R.call(v314,v551)
v558 = R.assign(v558,R.list(R.list("expr",v559)))
end
R.call(P["push_back"],v553,R.list(v554,v556,v557,v558))
end
end
R.call(v313,v551,"dedent")
if R.bin("==",R.call(P["len"],v553),R.num("0")) then
R.call(v302,"effect handler needs at least one operation clause")
end
R.call(v312,v551,"do")
R.call(v312,v551,":")
local v560 = R.list()
if R.bin("==",R.call(v306,v551),"nl") then
v560 = R.assign(v560,R.call(v322,v551))
R.set(v551,R.num("2"),true)
else
local v561 = R.call(v347,v551)
v560 = R.assign(v560,R.list(R.list("expr",v561)))
end
do return R.list("handle",v552,v553,v560) end

end
return R.None
end end
error("no matching clause for parse_handle") end)
v295["parse_handle"] = v344
v345 = R.fn("parse_actor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v562 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
R.call(v309,v562)
if R.bin("!=",R.call(v306,v562),"name") then
R.call(v302,"expected actor name")
do return R.list("error") end
end
local v563 = R.call(v305,v562)
if ((R.bin("==",R.call(P["len"],v563),R.num("0")) or R.bin("<",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v563,R.num("1")),R.num("65"))) or R.bin(">",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v563,R.num("1")),R.num("90"))) then
R.call(v302,R.bin("+","expected uppercase actor name, got ",v563))
end
R.call(v309,v562)
local v564 = R.list()
if R.bin("==",R.call(v305,v562),"(") then
local v565 = R.call(v330,v562,")")
v564 = R.assign(v564,R.get(v565,R.num("0")))
for v566 in R.iter(R.get(v565,R.num("1"))) do
if true then
local v567 = v566

if R.bin(">",R.call(P["len"],v567),R.num("0")) then
R.call(v302,"actor parameters do not support default values")
end
end end
if (R.bin(">",R.call(P["len"],R.get(v565,R.num("2"))),R.num("0")) or R.bin(">",R.call(P["len"],R.get(v565,R.num("3"))),R.num("0"))) then
R.call(v302,"actor parameters do not support *args or **kwargs")
end
end
R.call(v312,v562,":")
R.call(v313,v562,"nl")
R.call(v313,v562,"indent")
local v568 = R.list()
local v569 = R.list()
local v570 = false
while (((not v361) and R.bin("!=",R.call(v306,v562),"dedent")) and R.bin("!=",R.call(v306,v562),"eof")) do
if (R.bin("==",R.call(v306,v562),"nl") or R.bin("==",R.call(v306,v562),"doc")) then
R.call(v309,v562)
elseif R.bin("==",R.call(v305,v562),"state") then
if v570 then
R.call(v302,"actor state fields must be declared before on handlers")
break
end
R.call(v309,v562)
if R.bin("!=",R.call(v306,v562),"name") then
R.call(v302,"expected state name")
break
end
local v571 = R.call(v305,v562)
R.call(v309,v562)
local v572 = R.list()
if R.call(v310,v562,":") then
v572 = R.assign(v572,R.call(v329,v562,"decl"))
end
if ((not R.call(v310,v562,"=")) and (not R.call(v310,v562,":="))) then
R.call(v312,v562,"=")
end
local v573 = R.call(v347,v562)
R.call(v314,v562)
R.call(P["push_back"],v568,R.list(v571,v572,v573))
elseif R.bin("==",R.call(v305,v562),"on") then
v570 = R.assign(v570,true)
R.call(v309,v562)
local v574 = R.call(v325,v562)
local v575 = R.list()
if R.call(v310,v562,"when") then
v575 = R.assign(v575,R.list(R.call(v347,v562)))
end
R.call(v312,v562,":")
local v576 = R.call(v322,v562)
R.call(P["push_back"],v569,R.list(v574,v575,v576))
else
R.call(v302,R.bin("+","expected state or on in actor body, got ",R.call(v311,v562)))
break
end
end
R.call(v313,v562,"dedent")
do return R.list("actor",v563,v564,v568,v569) end

end
return R.None
end end
error("no matching clause for parse_actor") end)
v295["parse_actor"] = v345
v346 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v577 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("error") end
end
local v578 = R.call(v304,v577)
local v579 = R.get(v578,R.num("1"))
local v580 = R.call(v316,v577)
local v581 = R.list()
if ((R.bin("==",R.get(v578,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v579),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v579,R.num("1"),R.num("1")),"@")) then
while ((R.bin("==",R.call(v306,v577),"atom") and R.bin(">",R.call(P["len"],R.call(v305,v577)),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.call(v305,v577),R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v581,R.call(v340,v577))
if R.call(v310,v577,";") then
do local unused = R["None"] end
end
while R.bin("==",R.call(v306,v577),"nl") do
R.call(v309,v577)
end
end
if (R.bin("==",R.call(v305,v577),"fun") or R.bin("==",R.call(v305,v577),"op")) then
do return R.call(v333,v577,v581,v580) end
end
if (R.bin("==",R.call(v306,v577),"name") and R.bin("==",R.call(v307,v577),":=")) then
local v582 = R.call(v305,v577)
R.call(v309,v577)
R.call(v309,v577)
local v583 = R.call(v347,v577)
R.call(v314,v577)
do return R.list("decl",v582,R.list("decorate",v581,v583)) end
end
R.call(v302,"expected function or declaration after decorator")
end
if R.bin("==",v579,"use") then
do return R.call(v335,v577) end
end
if R.bin("==",v579,"typedef") then
do return R.call(v334,v577) end
end
if (R.bin("==",v579,"actor") and R.bin("==",R.get(R.call(v308,v577,R.num("1")),R.num("0")),"name")) then
do return R.call(v345,v577) end
end
if (R.bin("==",v579,"effect") and R.bin("==",R.get(R.call(v308,v577,R.num("1")),R.num("0")),"name")) then
do return R.call(v343,v577) end
end
if (R.bin("==",v579,"select") and R.bin("==",R.call(v307,v577),":")) then
R.call(v302,"`select` channel syntax was removed; use actors and message patterns")
do return R.list("error") end
end
if R.bin("==",v579,"mod") then
do return R.call(v336,v577) end
end
if (R.bin("==",v579,"fun") or R.bin("==",v579,"op")) then
do return R.call(v333,v577,v581,v580) end
end
if R.bin("==",v579,"yield") then
R.call(v309,v577)
if R.bin("==",R.call(v306,v577),"nl") then
R.call(v313,v577,"nl")
do return R.list("yield",R.list("none")) end
end
local v584 = R.call(v347,v577)
R.call(v314,v577)
do return R.list("yield",v584) end
end
if (((R.bin("==",v579,"go") and R.bin("!=",R.call(v307,v577),":=")) and R.bin("!=",R.call(v307,v577),"=")) and R.bin("!=",R.call(v307,v577),":")) then
R.call(v302,"`go` goroutine syntax was removed; use actors and spawn")
do return R.list("error") end
end
if (((R.bin("==",R.get(v578,R.num("0")),"name") or R.bin("==",v579,"block")) and R.bin("==",R.call(v307,v577),":")) and R.bin("==",R.get(R.call(v308,v577,R.num("2")),R.num("0")),"nl")) then
local v585 = v579
R.call(v309,v577)
R.call(v309,v577)
if R.bin("<",R.call(P["len"],v577),R.num("4")) then
R.call(P["push_back"],v577,R.list())
end
R.call(P["push_back"],R.get(v577,R.num("3")),v585)
local v586 = R.call(v322,v577)
R.call(P["remove"],R.get(v577,R.num("3")),R.bin("-",R.call(P["len"],R.get(v577,R.num("3"))),R.num("1")))
do return R.list("labeled",v585,v586) end
end
if R.bin("==",v579,"if") then
do return R.call(v323,v577) end
end
if R.bin("==",v579,"while") then
do return R.call(v324,v577) end
end
if (R.bin("==",v579,"for") or R.bin("==",v579,"efor")) then
do return R.call(v326,v577,v579) end
end
if R.bin("==",v579,"return") then
R.call(v309,v577)
if R.bin("==",R.call(v306,v577),"nl") then
R.call(v313,v577,"nl")
do return R.list("return",R.list("none")) end
end
local v587 = R.call(v347,v577)
R.call(v314,v577)
do return R.list("return",v587) end
end
if R.bin("==",v579,"break") then
R.call(v309,v577)
if R.bin("==",R.call(v306,v577),"nl") then
R.call(v313,v577,"nl")
do return R.list("break") end
end
local v588 = R.call(v304,v577)
if ((R.bin("==",R.get(v588,R.num("0")),"name") and R.bin("==",R.get(R.call(v308,v577,R.num("1")),R.num("0")),"nl")) and R.call(v337,v577,R.get(v588,R.num("1")))) then
R.call(v309,v577)
R.call(v314,v577)
do return R.list("break_label",R.get(v588,R.num("1"))) end
end
local v589 = R.call(v347,v577)
R.call(v314,v577)
do return R.list("break_value",v589) end
end
if (R.bin("==",R.get(v578,R.num("0")),"name") and R.bin("==",R.call(v307,v577),":=")) then
R.call(v309,v577)
R.call(v309,v577)
local v590 = R.call(v347,v577)
R.call(v314,v577)
do return R.list("decl",v579,v590) end
end
if R.call(v341,v577) then
local v591 = R.call(v347,v577)
R.call(v312,v577,"<-")
local v592 = R.call(v347,v577)
R.call(v314,v577)
do return R.list("send",v591,v592) end
end
if (R.bin("==",R.get(v578,R.num("0")),"name") and R.bin("==",R.call(v307,v577),":")) then
R.call(v309,v577)
R.call(v309,v577)
local v593 = R.call(v329,v577,"decl")
if R.bin("==",R.call(P["len"],v593),R.num("0")) then
R.call(v302,"empty type annotation")
end
if ((not R.call(v310,v577,"=")) and (not R.call(v310,v577,":="))) then
R.call(v302,"expected = after type annotation")
end
local v594 = R.call(v347,v577)
if ((R.bin(">",R.call(P["len"],v593),R.num("0")) and R.bin("==",R.get(v594,R.num("0")),"maplit")) and R.bin("==",R.get(v594,R.num("1")),"")) then
R.set(v594,R.num("1"),R.get(v593,R.num("0")))
end
R.call(v314,v577)
do return R.list("decl_typed",v579,v593,v594) end
end
if R.call(v338,v577,":=") then
local v595 = R.call(v325,v577)
R.call(v312,v577,":=")
local v596 = R.call(v347,v577)
R.call(v314,v577)
do return R.list("destructure",v595,v596) end
end
local v597 = R.call(v347,v577)
if R.bin("==",R.call(v305,v577),"=") then
R.call(v309,v577)
local v598 = R.call(v347,v577)
R.call(v314,v577)
do return R.list("assign",v597,v598) end
end
R.call(v314,v577)
do return R.list("expr",v597) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v295["parse_statement"] = v346
v347 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v599 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("none") end
end
do return R.call(v348,v599,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v295["parse_expr"] = v347
v348 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v600 = R.patternArg(A,K,0,"ps")
local v601 = R.patternArg(A,K,1,"minp")

do
local v602 = R.call(v349,v600)
while true do
if v361 then
break
end
local v603 = R.call(v305,v600)
local v604 = R.call(v319,v603)
if (R.bin("==",v604,R.num("0")) or R.bin("<",v604,v601)) then
break
end
R.call(v309,v600)
local v605 = R.call(v348,v600,R.bin("+",v604,R.num("1")))
v602 = R.assign(v602,R.list("binary",v603,v602,v605))
end
do return v602 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v295["parse_binary"] = v348
v349 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v606 = R.patternArg(A,K,0,"ps")

do
local v607 = R.call(v305,v606)
if ((R.bin("==",v607,"-") or R.bin("==",v607,"not")) or R.bin("==",v607,"!")) then
R.call(v309,v606)
do return R.list("unary",v607,R.call(v349,v606)) end
end
if R.bin("==",v607,"<-") then
R.call(v302,"channel receive syntax `<-ch` was removed; use actor ask or message handlers")
do return R.list("none") end
end
do return R.call(v350,v606) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v295["parse_unary"] = v349
v350 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v608 = R.patternArg(A,K,0,"ps")

do
local v609 = R.call(v357,v608)
while true do
if v361 then
break
end
if R.bin("==",R.call(v305,v608),"(") then
R.call(v309,v608)
local v610 = R.call(v339,v608)
v609 = R.assign(v609,R.list("call",v609,v610))
elseif R.bin("==",R.call(v305,v608),".") then
R.call(v309,v608)
local v611 = R.call(v305,v608)
R.call(v309,v608)
v609 = R.assign(v609,R.list("field",v609,v611))
elseif R.bin("==",R.call(v305,v608),"[") then
R.call(v309,v608)
local v612 = R.call(v347,v608)
R.call(v312,v608,"]")
v609 = R.assign(v609,R.list("index",v609,v612))
elseif R.bin("==",R.call(v305,v608),"?") then
R.call(v309,v608)
v609 = R.assign(v609,R.list("propagate",v609))
else
break
end
end
do return v609 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v295["parse_postfix"] = v350
v351 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v613 = R.patternArg(A,K,0,"ps")
local v614 = R.patternArg(A,K,1,"map_keys")
local v615 = R.patternArg(A,K,2,"vals")

do
while ((not v361) and (not R.call(v310,v613,"}"))) do
local v616 = R.call(v304,v613)
local v617 = R.get(v616,R.num("0"))
local v618 = R.get(v616,R.num("1"))
if R.bin("==",v617,"atom") then
R.call(v309,v613)
local v619 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v618,R.num("2"),R.call(P["len"],v618))
R.call(P["push_back"],v614,R.list("atom",v619))
if R.call(v310,v613,":") then
R.call(P["push_back"],v615,R.call(v347,v613))
else
R.call(P["push_back"],v615,R.list("var",v619))
end
elseif R.bin("==",v617,"str") then
R.call(v309,v613)
R.call(P["push_back"],v614,R.list("str",v618))
R.call(v312,v613,":")
R.call(P["push_back"],v615,R.call(v347,v613))
elseif R.bin("==",v618,"[") then
R.call(v309,v613)
local v620 = R.call(v347,v613)
R.call(v312,v613,"]")
R.call(v312,v613,":")
R.call(P["push_back"],v614,v620)
R.call(P["push_back"],v615,R.call(v347,v613))
elseif R.bin("==",v617,"name") then
R.call(v309,v613)
R.call(P["push_back"],v614,R.list("atom",v618))
R.call(v312,v613,":")
R.call(P["push_back"],v615,R.call(v347,v613))
else
R.call(v302,R.bin("+","bad map key ",v618))
break
end
if (not R.call(v310,v613,",")) then
R.call(v312,v613,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v295["parse_map_entries"] = v351
v352 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v621 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v306,v621),"nl") then
do return R.list(R.call(v322,v621),true) end
end
local v622 = R.call(v347,v621)
do return R.list(R.list(R.list("expr",v622)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v295["parse_branch_body"] = v352
v353 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v623 = R.patternArg(A,K,0,"ps")

do
R.call(v309,v623)
local v624 = R.list()
local v625 = R.call(v347,v623)
R.call(v312,v623,":")
local v626 = R.call(v352,v623)
R.call(P["push_back"],v624,R.list(v625,R.get(v626,R.num("0"))))
local v627 = R.get(v626,R.num("1"))
while R.bin("==",R.call(v305,v623),"elif") do
R.call(v309,v623)
local v628 = R.call(v347,v623)
R.call(v312,v623,":")
local v629 = R.call(v352,v623)
R.call(P["push_back"],v624,R.list(v628,R.get(v629,R.num("0"))))
v627 = R.assign(v627,R.get(v629,R.num("1")))
end
local v630 = R.list()
if R.bin("==",R.call(v305,v623),"else") then
R.call(v309,v623)
R.call(v312,v623,":")
local v631 = R.call(v352,v623)
v630 = R.assign(v630,R.get(v631,R.num("0")))
v627 = R.assign(v627,R.get(v631,R.num("1")))
end
if v627 then
R.set(v623,R.num("2"),true)
end
do return R.list("ifexpr",v624,v630) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v295["parse_if_expr"] = v353
v354 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v632 = R.patternArg(A,K,0,"ps")

do
R.call(v309,v632)
local v633 = R.list(R.call(v347,v632))
while R.call(v310,v632,",") do
R.call(P["push_back"],v633,R.call(v347,v632))
end
R.call(v312,v632,":")
R.call(v313,v632,"nl")
R.call(v313,v632,"indent")
local v634 = R.list()
while (((not v361) and R.bin("!=",R.call(v306,v632),"dedent")) and R.bin("!=",R.call(v306,v632),"eof")) do
if R.bin("==",R.call(v306,v632),"nl") then
R.call(v309,v632)
else
local v635 = R.call(v325,v632)
local v636 = R.list()
if R.call(v310,v632,"when") then
v636 = R.assign(v636,R.list(R.call(v347,v632)))
end
R.call(v312,v632,"=>")
local v637 = R.list()
if R.bin("==",R.call(v306,v632),"nl") then
v637 = R.assign(v637,R.call(v322,v632))
elseif (R.bin("==",R.call(v305,v632),"_") and R.bin("==",R.call(v307,v632),"")) then
R.call(v309,v632)
R.call(v313,v632,"nl")
else
local v638 = R.call(v347,v632)
v637 = R.assign(v637,R.list(R.list("expr",v638)))
R.call(v314,v632)
end
R.call(P["push_back"],v634,R.list(v635,v636,v637))
end
end
R.call(v313,v632,"dedent")
R.set(v632,R.num("2"),true)
do return R.list("matchexpr",v633,v634) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v295["parse_match_expr"] = v354
v355 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v639 = R.patternArg(A,K,0,"ps")
local v640 = R.patternArg(A,K,1,"kind")

do
R.call(v309,v639)
if R.bin("==",v640,"while") then
local v641 = R.call(v347,v639)
R.call(v312,v639,":")
local v642 = R.call(v322,v639)
R.set(v639,R.num("2"),true)
do return R.list("loopexpr","while",v641,R.list(),R.list(),v642) end
end
if (R.bin("==",v640,"for") or R.bin("==",v640,"efor")) then
local v643 = R.call(v325,v639)
R.call(v312,v639,"in")
local v644 = R.call(v347,v639)
R.call(v312,v639,":")
local v645 = R.call(v322,v639)
R.set(v639,R.num("2"),true)
do return R.list("loopexpr",v640,R.list("none"),v643,v644,v645) end
end
R.call(v312,v639,":")
local v646 = R.call(v322,v639)
R.set(v639,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v646) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v295["parse_loop_expr"] = v355
v356 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v647 = R.patternArg(A,K,0,"ps")

do
local v648 = R.list()
if v361 then
do return v648 end
end
if R.call(v310,v647,"}") then
do return v648 end
end
while true do
if v361 then
break
end
local v649 = R.call(v304,v647)
local v650 = R.get(v649,R.num("1"))
local v651 = R.list()
while ((R.bin("==",R.get(v649,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v650),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v650,R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v651,R.call(v340,v647))
if R.call(v310,v647,";") then
do local unused = R["None"] end
end
v649 = R.assign(v649,R.call(v304,v647))
v650 = R.assign(v650,R.get(v649,R.num("1")))
end
if R.bin(">",R.call(P["len"],v651),R.num("0")) then
if (R.bin("==",R.get(v649,R.num("0")),"name") and R.bin("==",R.call(v307,v647),":=")) then
R.call(v309,v647)
R.call(v309,v647)
R.call(P["push_back"],v648,R.list("decl",v650,R.list("decorate",v651,R.call(v347,v647))))
else
R.call(v302,"expected decorated declaration in closure")
end
elseif R.bin("==",R.get(v649,R.num("0")),"doc") then
R.call(v309,v647)
elseif R.bin("==",v650,"return") then
R.call(v309,v647)
if (R.bin("==",R.call(v305,v647),"}") or R.bin("==",R.call(v305,v647),";")) then
R.call(P["push_back"],v648,R.list("return",R.list("none")))
else
R.call(P["push_back"],v648,R.list("return",R.call(v347,v647)))
end
elseif R.bin("==",v650,"break") then
R.call(v309,v647)
if (R.bin("==",R.call(v305,v647),"}") or R.bin("==",R.call(v305,v647),";")) then
R.call(P["push_back"],v648,R.list("break"))
else
R.call(P["push_back"],v648,R.list("break_value",R.call(v347,v647)))
end
elseif (R.bin("==",R.get(v649,R.num("0")),"name") and R.bin("==",R.call(v307,v647),":=")) then
R.call(v309,v647)
R.call(v309,v647)
R.call(P["push_back"],v648,R.list("decl",v650,R.call(v347,v647)))
elseif R.call(v341,v647) then
local v652 = R.call(v347,v647)
R.call(v312,v647,"<-")
local v653 = R.call(v347,v647)
R.call(P["push_back"],v648,R.list("send",v652,v653))
else
local v654 = R.call(v347,v647)
if R.bin("==",R.call(v305,v647),"=") then
R.call(v309,v647)
R.call(P["push_back"],v648,R.list("assign",v654,R.call(v347,v647)))
else
R.call(P["push_back"],v648,R.list("expr",v654))
end
end
if R.call(v310,v647,"}") then
break
end
R.call(v312,v647,";")
if R.call(v310,v647,"}") then
break
end
end
do return v648 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v295["parse_closure_body"] = v356
v357 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v655 = R.patternArg(A,K,0,"ps")

do
if v361 then
do return R.list("none") end
end
local v656 = R.call(v304,v655)
local v657 = R.get(v656,R.num("0"))
local v658 = R.get(v656,R.num("1"))
if (((R.bin("==",v657,"nl") or R.bin("==",v657,"eof")) or R.bin("==",v657,"indent")) or R.bin("==",v657,"dedent")) then
R.call(v302,R.bin("+","unexpected token ",R.call(v311,v655)))
do return R.list("none") end
end
if ((R.bin("==",v657,"name") and R.bin("==",v658,"spawn")) and R.bin("==",R.call(v307,v655),"(")) then
R.call(v302,"`spawn(fn)` task syntax was removed; use spawn Actor(...) for actors")
do return R.list("none") end
end
if (((R.bin("==",v657,"name") and R.bin("==",v658,"spawn")) and R.bin("!=",R.call(v307,v655),"(")) and R.bin("==",R.get(R.call(v308,v655,R.num("1")),R.num("0")),"name")) then
R.call(v309,v655)
local v659 = R.call(v350,v655)
local v660 = ""
if R.call(v310,v655,"as") then
local v661 = R.call(v304,v655)
if R.bin("!=",R.get(v661,R.num("0")),"atom") then
R.call(v302,"expected @name after actor as")
else
v660 = R.assign(v660,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v661,R.num("1")),R.num("2"),R.call(P["len"],R.get(v661,R.num("1")))))
R.call(v309,v655)
end
end
do return R.list("spawn",v659,v660) end
end
if (R.bin("==",v658,"handle") and R.bin("!=",R.call(v307,v655),"(")) then
do return R.call(v344,v655) end
end
if R.bin("==",v658,"if") then
do return R.call(v353,v655) end
end
if R.bin("==",v658,"match") then
do return R.call(v354,v655) end
end
if (((R.bin("==",v658,"loop") or R.bin("==",v658,"while")) or R.bin("==",v658,"for")) or R.bin("==",v658,"efor")) then
do return R.call(v355,v655,v658) end
end
if R.bin("==",v658,"{") then
R.call(v309,v655)
local v662 = R.list()
local v663 = R.list()
R.call(v351,v655,v662,v663)
do return R.list("maplit","",v662,v663) end
end
if ((R.bin("==",v657,"name") and R.bin("==",R.call(v307,v655),"%")) and R.bin("==",R.get(R.call(v308,v655,R.num("2")),R.num("1")),"{")) then
R.call(v309,v655)
R.call(v309,v655)
R.call(v309,v655)
local v664 = R.list()
local v665 = R.list()
R.call(v351,v655,v664,v665)
do return R.list("maplit",v658,v664,v665) end
end
if R.bin("==",v658,"(") then
R.call(v309,v655)
if R.call(v310,v655,")") then
do return R.list("tuple",R.list()) end
end
local v666 = R.call(v347,v655)
if R.call(v310,v655,")") then
do return v666 end
end
R.call(v312,v655,",")
local v667 = R.list(v666)
while true do
if R.call(v310,v655,")") then
break
end
R.call(P["push_back"],v667,R.call(v347,v655))
if R.call(v310,v655,",") then
if R.call(v310,v655,")") then
break
end
else
R.call(v312,v655,")")
break
end
end
do return R.list("tuple",v667) end
end
if R.bin("==",v658,"[") then
R.call(v309,v655)
local v668 = R.list()
if (not R.call(v310,v655,"]")) then
while true do
R.call(P["push_back"],v668,R.call(v347,v655))
if R.call(v310,v655,",") then
if R.call(v310,v655,"]") then
break
end
else
R.call(v312,v655,"]")
break
end
end
end
do return R.list("list",v668) end
end
if (R.bin("==",v658,"|") or R.bin("==",v658,"||")) then
R.call(v309,v655)
local v669 = R.list()
local v670 = R.list()
local v671 = R.list()
if R.bin("==",v658,"|") then
local v672 = R.call(v331,v655)
v669 = R.assign(v669,R.get(v672,R.num("0")))
v670 = R.assign(v670,R.get(v672,R.num("1")))
v671 = R.assign(v671,R.get(v672,R.num("2")))
end
while R.bin("==",R.call(v306,v655),"nl") do
R.call(v309,v655)
end
R.call(v312,v655,"{")
local v673 = R.call(v356,v655)
do return R.list("closure",v669,v673,v670,v671) end
end
R.call(v309,v655)
if R.bin("==",v657,"num") then
do return R.list("num",v658) end
end
if R.bin("==",v657,"str") then
do return R.list("str",v658) end
end
if (R.bin("==",v658,"true") or R.bin("==",v658,"false")) then
do return R.list("bool",v658) end
end
if R.bin("==",v658,"None") then
do return R.list("none") end
end
if R.bin("==",v657,"atom") then
local v674 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v658,R.num("2"),R.call(P["len"],v658))
if R.bin("==",R.call(v305,v655),"(") then
R.call(v309,v655)
local v675 = R.call(v339,v655)
do return R.list("tag",v674,v675) end
end
do return R.list("atom",v674) end
end
if R.bin("==",v657,"name") then
do return R.list("var",v658) end
end
R.call(v302,R.bin("+","unexpected token ",R.call(v311,v655)))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v295["parse_primary"] = v357
end
local v676 = {__module=true}
do
local v677 = ""
local v678 = false
local v679
v679 = R.fn("set_lex_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v680 = R.patternArg(A,K,0,"name")

do
v677 = R.assign(v677,v680)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_lex_file") end)
v676["set_lex_file"] = v679
local v681
v681 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v682 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v682,R.num("65")) and R.bin("<=",v682,R.num("90"))) or (R.bin(">=",v682,R.num("97")) and R.bin("<=",v682,R.num("122")))) or R.bin("==",v682,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v676["is_letter"] = v681
local v683
v683 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v684 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v684,R.num("48")) and R.bin("<=",v684,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v676["is_digit"] = v683
local v685
v685 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v686 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v686,R.num("32")) or R.bin("==",v686,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v676["is_space"] = v685
local v687
v687 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v688 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v688,R.num("10")) or R.bin("==",v688,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v676["is_newline"] = v687
local v689
v689 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v690 = R.patternArg(A,K,0,"src")
local v691 = R.patternArg(A,K,1,"i")
local v692 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v691,v692) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v690,v691),R.num("13"))) and R.bin("<=",R.bin("+",v691,R.num("1")),v692)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v690,R.bin("+",v691,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v676["newline_len"] = v689
local v693
v693 = R.fn("lex_line_starts",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v694 = R.patternArg(A,K,0,"src")

do
local v695 = R.list(R.num("1"))
local v696 = R.num("1")
local v697 = R.call(P["len"],v694)
while R.bin("<=",v696,v697) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v694,v696),R.num("10")) then
R.call(P["push_back"],v695,R.bin("+",v696,R.num("1")))
end
v696 = R.assign(v696,R.bin("+",v696,R.num("1")))
end
do return v695 end

end
return R.None
end end
error("no matching clause for lex_line_starts") end)
v676["lex_line_starts"] = v693
local v698
v698 = R.fn("lex_line_col",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","pos"},false,false) then
local v699 = R.patternArg(A,K,0,"st")
local v700 = R.patternArg(A,K,1,"pos")

do
local v701 = R.get(v699,R.num("7"))
local v702 = R.num("0")
local v703 = R.bin("-",R.call(P["len"],v701),R.num("1"))
while R.bin("<",v702,v703) do
local v704 = R.bin("/",R.bin("+",R.bin("+",v702,v703),R.num("1")),R.num("2"))
v704 = R.assign(v704,R.bin("-",v704,R.bin("%",v704,R.num("1"))))
if R.bin("<=",R.get(v701,v704),v700) then
v702 = R.assign(v702,v704)
else
v703 = R.assign(v703,R.bin("-",v704,R.num("1")))
end
end
do return R.list(R.bin("+",v702,R.num("1")),R.bin("+",R.bin("-",v700,R.get(v701,v702)),R.num("1"))) end

end
return R.None
end end
error("no matching clause for lex_line_col") end)
v676["lex_line_col"] = v698
local v705
v705 = R.fn("push_token",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","kind","text","pos"},false,false) then
local v706 = R.patternArg(A,K,0,"st")
local v707 = R.patternArg(A,K,1,"kind")
local v708 = R.patternArg(A,K,2,"text")
local v709 = R.patternArg(A,K,3,"pos")

do
local v710 = R.call(v698,v706,v709)
R.call(P["push_back"],R.get(v706,R.num("5")),R.list(v707,v708,R.get(v710,R.num("0")),R.get(v710,R.num("1"))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for push_token") end)
v676["push_token"] = v705
local v711
v711 = R.fn("lex_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","pos","msg"},false,false) then
local v712 = R.patternArg(A,K,0,"src")
local v713 = R.patternArg(A,K,1,"pos")
local v714 = R.patternArg(A,K,2,"msg")

do
local v715 = R.num("1")
local v716 = R.num("1")
local v717 = R.num("1")
while (R.bin("<",v717,v713) and R.bin("<=",v717,R.call(P["len"],v712))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v712,v717),R.num("10")) then
v715 = R.assign(v715,R.bin("+",v715,R.num("1")))
v716 = R.assign(v716,R.num("1"))
else
v716 = R.assign(v716,R.bin("+",v716,R.num("1")))
end
v717 = R.assign(v717,R.bin("+",v717,R.num("1")))
end
R.call(v295["add_diagnostic"],v677,v715,v716,v714)
v678 = R.assign(v678,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for lex_fail") end)
v676["lex_fail"] = v711
local v718
v718 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v719 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v719,R.num("3"))) or R.bin("!=",R.get(v719,R.num("4")),R.num("0"))) then
do return true end
end
local v720 = R.get(v719,R.num("0"))
local v721 = R.get(v719,R.num("2"))
local v722 = R.get(v719,R.num("1"))
local v723 = R.num("0")
while (R.bin("<=",v722,v721) and R.call(v685,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v720,v722))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v720,v722),R.num("9")) then
v723 = R.assign(v723,R.bin("+",v723,R.num("4")))
else
v723 = R.assign(v723,R.bin("+",v723,R.num("1")))
end
v722 = R.assign(v722,R.bin("+",v722,R.num("1")))
end
if R.bin(">",v722,v721) then
R.set(v719,R.num("1"),v722)
do return false end
end
local v724 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v720,v722)
if R.call(v687,v724) then
v722 = R.assign(v722,R.bin("+",v722,R.call(v689,v720,v722,v721)))
R.set(v719,R.num("1"),v722)
do return false end
end
if ((R.bin("==",v724,R.num("47")) and R.bin("<=",R.bin("+",v722,R.num("1")),v721)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v720,R.bin("+",v722,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v722,v721) and (not R.call(v687,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v720,v722)))) do
v722 = R.assign(v722,R.bin("+",v722,R.num("1")))
end
R.set(v719,R.num("1"),v722)
do return false end
end
local v725 = R.get(v719,R.num("6"))
local v726 = R.get(v725,R.bin("-",R.call(P["len"],v725),R.num("1")))
if R.bin(">",v723,v726) then
local v727 = R.get(v719,R.num("5"))
local v728 = R.bin("-",R.call(P["len"],v727),R.num("1"))
while (R.bin(">=",v728,R.num("0")) and R.bin("==",R.get(R.get(v727,v728),R.num("0")),"nl")) do
v728 = R.assign(v728,R.bin("-",v728,R.num("1")))
end
if (R.bin(">=",v728,R.num("0")) and (R.bin("==",R.get(R.get(v727,v728),R.num("1")),"|") or R.bin("==",R.get(R.get(v727,v728),R.num("1")),"||"))) then
R.set(v719,R.num("1"),v722)
R.set(v719,R.num("3"),false)
do return true end
end
R.call(P["push_back"],v725,v723)
R.call(v705,v719,"indent","",v722)
elseif R.bin("<",v723,v726) then
while (R.bin(">",R.call(P["len"],v725),R.num("1")) and R.bin("<",v723,R.get(v725,R.bin("-",R.call(P["len"],v725),R.num("1"))))) do
R.call(P["remove"],v725,R.bin("-",R.call(P["len"],v725),R.num("1")))
R.call(v705,v719,"dedent","",v722)
end
end
R.set(v719,R.num("1"),v722)
R.set(v719,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v676["lex_at_line_start"] = v718
local v729
v729 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v730 = R.patternArg(A,K,0,"st")

do
local v731 = R.get(v730,R.num("0"))
local v732 = R.get(v730,R.num("2"))
local v733 = R.get(v730,R.num("1"))
local v734 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v733)
if R.call(v685,v734) then
R.set(v730,R.num("1"),R.bin("+",v733,R.num("1")))
do return R["None"] end
end
if R.call(v687,v734) then
if R.bin("==",R.get(v730,R.num("4")),R.num("0")) then
R.call(v705,v730,"nl","\n",v733)
R.set(v730,R.num("3"),true)
end
R.set(v730,R.num("1"),R.bin("+",v733,R.call(v689,v731,v733,v732)))
do return R["None"] end
end
if ((R.bin("==",v734,R.num("47")) and R.bin("<=",R.bin("+",v733,R.num("1")),v732)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("1"))),R.num("47"))) then
local v735 = v733
while (R.bin("<=",v735,v732) and (not R.call(v687,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v735)))) do
v735 = R.assign(v735,R.bin("+",v735,R.num("1")))
end
R.set(v730,R.num("1"),v735)
do return R["None"] end
end
if ((R.bin("==",v734,R.num("47")) and R.bin("<=",R.bin("+",v733,R.num("1")),v732)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("1"))),R.num("42"))) then
local v736 = R.bin("+",v733,R.num("2"))
while (R.bin("<=",R.bin("+",v736,R.num("1")),v732) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v736),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v736,R.num("1"))),R.num("47"))))) do
v736 = R.assign(v736,R.bin("+",v736,R.num("1")))
end
if R.bin(">",R.bin("+",v736,R.num("1")),v732) then
R.call(v711,v731,v733,"unterminated block comment")
do return R["None"] end
end
R.set(v730,R.num("1"),R.bin("+",v736,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v734,R.num("40")) and R.bin("<=",R.bin("+",v733,R.num("2")),v732)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("2"))),R.num("13")))) then
local v737 = R.bin("+",v733,R.num("2"))
while (R.bin("<=",R.bin("+",v737,R.num("1")),v732) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v737),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v737,R.num("1"))),R.num("41"))))) do
v737 = R.assign(v737,R.bin("+",v737,R.num("1")))
end
if R.bin(">",R.bin("+",v737,R.num("1")),v732) then
R.call(v711,v731,v733,"unterminated doc comment")
do return R["None"] end
end
R.call(v705,v730,"doc",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,R.bin("+",v733,R.num("2")),R.bin("-",v737,R.num("1"))),v733)
R.set(v730,R.num("1"),R.bin("+",v737,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v734,R.num("34")) and R.bin("<=",R.bin("+",v733,R.num("2")),v732)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("2"))),R.num("34"))) then
local v738 = R.bin("+",v733,R.num("3"))
local v739 = false
while R.bin("<=",R.bin("+",v738,R.num("2")),v732) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v738),R.num("92")) then
v738 = R.assign(v738,R.bin("+",v738,R.num("2")))
elseif ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v738),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v738,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v738,R.num("2"))),R.num("34"))) then
v738 = R.assign(v738,R.bin("+",v738,R.num("3")))
v739 = R.assign(v739,true)
break
else
v738 = R.assign(v738,R.bin("+",v738,R.num("1")))
end
end
if (not v739) then
R.call(v711,v731,v733,"unterminated multiline string")
do return R["None"] end
end
R.call(v705,v730,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("-",v738,R.num("1"))),v733)
R.set(v730,R.num("1"),v738)
do return R["None"] end
end
if R.bin("==",v734,R.num("34")) then
local v740 = R.bin("+",v733,R.num("1"))
local v741 = false
while R.bin("<=",v740,v732) do
local v742 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v740)
if R.bin("==",v742,R.num("92")) then
v740 = R.assign(v740,R.bin("+",v740,R.num("2")))
elseif R.bin("==",v742,R.num("34")) then
v740 = R.assign(v740,R.bin("+",v740,R.num("1")))
v741 = R.assign(v741,true)
break
else
v740 = R.assign(v740,R.bin("+",v740,R.num("1")))
end
end
if (not v741) then
R.call(v711,v731,v733,"unterminated string")
do return R["None"] end
end
R.call(v705,v730,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("-",v740,R.num("1"))),v733)
R.set(v730,R.num("1"),v740)
do return R["None"] end
end
if R.bin("==",v734,R.num("96")) then
local v743 = R.bin("+",v733,R.num("1"))
while (R.bin("<=",v743,v732) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v743),R.num("96"))) do
v743 = R.assign(v743,R.bin("+",v743,R.num("1")))
end
if R.bin(">",v743,v732) then
R.call(v711,v731,v733,"unterminated raw string")
do return R["None"] end
end
v743 = R.assign(v743,R.bin("+",v743,R.num("1")))
R.call(v705,v730,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("-",v743,R.num("1"))),v733)
R.set(v730,R.num("1"),v743)
do return R["None"] end
end
if R.call(v683,v734) then
local v744 = v733
while (R.bin("<=",v744,v732) and R.call(v683,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v744))) do
v744 = R.assign(v744,R.bin("+",v744,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v744,R.num("1")),v732) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v744),R.num("46"))) and R.call(v683,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v744,R.num("1"))))) then
v744 = R.assign(v744,R.bin("+",v744,R.num("1")))
while (R.bin("<=",v744,v732) and R.call(v683,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v744))) do
v744 = R.assign(v744,R.bin("+",v744,R.num("1")))
end
end
if (R.bin("<=",v744,v732) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v744),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v744),R.num("69")))) then
local v745 = R.bin("+",v744,R.num("1"))
if (R.bin("<=",v745,v732) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v745),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v745),R.num("45")))) then
v745 = R.assign(v745,R.bin("+",v745,R.num("1")))
end
if (R.bin("<=",v745,v732) and R.call(v683,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v745))) then
v744 = R.assign(v744,v745)
while (R.bin("<=",v744,v732) and R.call(v683,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v744))) do
v744 = R.assign(v744,R.bin("+",v744,R.num("1")))
end
end
end
R.call(v705,v730,"num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("-",v744,R.num("1"))),v733)
R.set(v730,R.num("1"),v744)
do return R["None"] end
end
if ((R.bin("==",v734,R.num("64")) and R.bin("<=",R.bin("+",v733,R.num("1")),v732)) and R.call(v681,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("1"))))) then
local v746 = R.bin("+",v733,R.num("1"))
while (R.bin("<=",v746,v732) and (R.call(v681,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v746)) or R.call(v683,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v746)))) do
v746 = R.assign(v746,R.bin("+",v746,R.num("1")))
end
R.call(v705,v730,"atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("-",v746,R.num("1"))),v733)
R.set(v730,R.num("1"),v746)
do return R["None"] end
end
if ((R.bin("==",v734,R.num("36")) and R.bin("<=",R.bin("+",v733,R.num("1")),v732)) and R.call(v681,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,R.bin("+",v733,R.num("1"))))) then
local v747 = R.bin("+",v733,R.num("1"))
while (R.bin("<=",v747,v732) and (R.call(v681,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v747)) or R.call(v683,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v747)))) do
v747 = R.assign(v747,R.bin("+",v747,R.num("1")))
end
R.call(v705,v730,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("-",v747,R.num("1"))),v733)
R.set(v730,R.num("1"),v747)
do return R["None"] end
end
if R.call(v681,v734) then
local v748 = v733
while (R.bin("<=",v748,v732) and (R.call(v681,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v748)) or R.call(v683,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v731,v748)))) do
v748 = R.assign(v748,R.bin("+",v748,R.num("1")))
end
R.call(v705,v730,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("-",v748,R.num("1"))),v733)
R.set(v730,R.num("1"),v748)
do return R["None"] end
end
local v749 = ""
if R.bin("<=",R.bin("+",v733,R.num("2")),v732) then
v749 = R.assign(v749,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("+",v733,R.num("2"))))
end
if R.bin("==",v749,"...") then
R.call(v705,v730,"op",v749,v733)
R.set(v730,R.num("1"),R.bin("+",v733,R.num("3")))
do return R["None"] end
end
local v750 = ""
if R.bin("<=",R.bin("+",v733,R.num("1")),v732) then
v750 = R.assign(v750,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,R.bin("+",v733,R.num("1"))))
end
if ((((((((((((((R.bin("==",v750,":=") or R.bin("==",v750,"=>")) or R.bin("==",v750,"==")) or R.bin("==",v750,"!=")) or R.bin("==",v750,">=")) or R.bin("==",v750,"<=")) or R.bin("==",v750,"&&")) or R.bin("==",v750,"||")) or R.bin("==",v750,"->")) or R.bin("==",v750,"<-")) or R.bin("==",v750,"..")) or R.bin("==",v750,"**")) or R.bin("==",v750,"<>")) or R.bin("==",v750,"::")) or R.bin("==",v750,"\\\\")) then
R.call(v705,v730,"op",v750,v733)
R.set(v730,R.num("1"),R.bin("+",v733,R.num("2")))
do return R["None"] end
end
local v751 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v731,v733,v733)
if ((R.bin("==",v751,"(") or R.bin("==",v751,"[")) or R.bin("==",v751,"{")) then
R.set(v730,R.num("4"),R.bin("+",R.get(v730,R.num("4")),R.num("1")))
elseif ((R.bin("==",v751,")") or R.bin("==",v751,"]")) or R.bin("==",v751,"}")) then
R.set(v730,R.num("4"),R.bin("-",R.get(v730,R.num("4")),R.num("1")))
end
R.call(v705,v730,"op",v751,v733)
R.set(v730,R.num("1"),R.bin("+",v733,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v676["scan_one"] = v729
local v752
v752 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v753 = R.patternArg(A,K,0,"src")

do
v678 = R.assign(v678,false)
v753 = R.assign(v753,R.call(v25["expand_macros"],v753))
local v754 = R.list(v753,R.num("1"),R.call(P["len"],v753),true,R.num("0"),R.list(),R.list(R.num("0")),R.call(v693,v753))
while (R.bin("<=",R.get(v754,R.num("1")),R.get(v754,R.num("2"))) and (not v678)) do
local v755 = R.call(v718,v754)
if ((v755 and R.bin("<=",R.get(v754,R.num("1")),R.get(v754,R.num("2")))) and (not v678)) then
R.call(v729,v754)
end
end
if v678 then
do return R.list(R.list("eof","",R.num("1"),R.num("1"))) end
end
local v756 = R.get(v754,R.num("5"))
if (R.bin("==",R.call(P["len"],v756),R.num("0")) or R.bin("!=",R.get(R.get(v756,R.bin("-",R.call(P["len"],v756),R.num("1"))),R.num("0")),"nl")) then
R.call(v705,v754,"nl","\n",R.bin("+",R.get(v754,R.num("2")),R.num("1")))
end
local v757 = R.get(v754,R.num("6"))
while R.bin(">",R.call(P["len"],v757),R.num("1")) do
R.call(P["remove"],v757,R.bin("-",R.call(P["len"],v757),R.num("1")))
R.call(v705,v754,"dedent","",R.bin("+",R.get(v754,R.num("2")),R.num("1")))
end
R.call(v705,v754,"eof","",R.bin("+",R.get(v754,R.num("2")),R.num("1")))
do return v756 end

end
return R.None
end end
error("no matching clause for lex") end)
v676["lex"] = v752
end
local v758 = {__module=true}
do
local v759
local v760
local v761
local v762
local v763
local v764
local v765
local v766
local v767
v759 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v768 = R.patternArg(A,K,0,"root")
local v769 = R.patternArg(A,K,1,"ctx")

do
for v770 in R.iter(R.get(v769,R.num("3"))) do
if true then
local v771 = v770

if R.bin("==",R.get(v771,R.num("0")),v768) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v758["module_loaded"] = v759
v760 = R.fn("module_loading",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v772 = R.patternArg(A,K,0,"root")
local v773 = R.patternArg(A,K,1,"ctx")

do
for v774 in R.iter(R.get(v773,R.num("13"))) do
if true then
local v775 = v774

if R.bin("==",v775,v772) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loading") end)
v758["module_loading"] = v760
v761 = R.fn("read_module_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir"},false,false) then
local v776 = R.patternArg(A,K,0,"root")
local v777 = R.patternArg(A,K,1,"dir")

do
local v778 = R.bin("+",R.bin("+",R.bin("+",v777,"/"),v776),".simp")
local v779 = R.call(P["read_file"],v778)
if (not R.call(P["is_err"],v779)) then
do return R.list(R.call(P["unwrap"],v779),v778) end
end
local v780 = R.bin("+",R.bin("+",R.bin("+",v777,"/"),v776),"/mod.simp")
local v781 = R.call(P["read_file"],v780)
if R.call(P["is_err"],v781) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","missing module ",v776),": "),R.call(R["str"],R.call(P["unwrap_err"],v781))))
end
do return R.list(R.call(P["unwrap"],v781),v780) end

end
return R.None
end end
error("no matching clause for read_module_source") end)
v758["read_module_source"] = v761
v762 = R.fn("collect_inline_mods",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v782 = R.patternArg(A,K,0,"stmts")
local v783 = R.patternArg(A,K,1,"out")

do
for v784 in R.iter(v782) do
if true then
local v785 = v784

if R.bin("==",R.get(v785,R.num("0")),"mod") then
R.call(P["push_back"],v783,R.get(v785,R.num("1")))
R.call(v762,R.get(v785,R.num("2")),v783)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_inline_mods") end)
v758["collect_inline_mods"] = v762
v763 = R.fn("name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v786 = R.patternArg(A,K,0,"items")
local v787 = R.patternArg(A,K,1,"want")

do
for v788 in R.iter(v786) do
if true then
local v789 = v788

if R.bin("==",v789,v787) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for name_in_list") end)
v758["name_in_list"] = v763
v764 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx"},false,false) then
local v790 = R.patternArg(A,K,0,"root")
local v791 = R.patternArg(A,K,1,"dir")
local v792 = R.patternArg(A,K,2,"ctx")

do
if R.call(v759,v790,v792) then
do return R["None"] end
end
if R.call(v760,v790,v792) then
R.call(v295["fail"],R.bin("+","import cycle at module ",v790))
end
R.call(P["push_back"],R.get(v792,R.num("13")),v790)
local v793 = R.call(v761,v790,v791)
local v794 = R.get(v793,R.num("0"))
R.call(v676["set_lex_file"],R.get(v793,R.num("1")))
R.call(v295["set_source_file"],R.get(v793,R.num("1")))
local v795 = R.call(v676["lex"],v794)
local v796 = R.list(v795,R.num("0"),false,R.list())
local v797 = R.call(v295["parse_program"],v796)
R.call(v767,v797,v791,v792)
R.call(P["remove"],R.get(v792,R.num("13")),R.bin("-",R.call(P["len"],R.get(v792,R.num("13"))),R.num("1")))
R.call(P["push_back"],R.get(v792,R.num("3")),R.list(v790,v797,v794))
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v758["load_module"] = v764
v765 = R.fn("package_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v798 = R.patternArg(A,K,0,"root")
local v799 = R.patternArg(A,K,1,"ctx")

do
if R.bin("<=",R.call(P["len"],v799),R.num("14")) then
do return false end
end
do return R.call(v763,R.get(v799,R.num("14")),v798) end

end
return R.None
end end
error("no matching clause for package_root") end)
v758["package_root"] = v765
v766 = R.fn("resolve_uses_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx","inline_names"},false,false) then
local v800 = R.patternArg(A,K,0,"stmts")
local v801 = R.patternArg(A,K,1,"dir")
local v802 = R.patternArg(A,K,2,"ctx")
local v803 = R.patternArg(A,K,3,"inline_names")

do
for v804 in R.iter(v800) do
if true then
local v805 = v804

if R.bin("==",R.get(v805,R.num("0")),"use") then
local v806 = R.get(v805,R.num("1"))
if R.bin(">",R.call(P["len"],v806),R.num("0")) then
local v807 = R.get(R.get(v806,R.num("0")),R.num("1"))
if ((R.bin("!=",v807,"FunTools") and (not R.call(v763,v803,v807))) and (not R.call(v765,v807,v802))) then
R.call(v764,v807,v801,v802)
end
end
elseif R.bin("==",R.get(v805,R.num("0")),"mod") then
R.call(v766,R.get(v805,R.num("2")),v801,v802,v803)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses_with") end)
v758["resolve_uses_with"] = v766
v767 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v808 = R.patternArg(A,K,0,"stmts")
local v809 = R.patternArg(A,K,1,"dir")
local v810 = R.patternArg(A,K,2,"ctx")

do
local v811 = R.list()
R.call(v762,v808,v811)
R.call(v766,v808,v809,v810,v811)
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v758["resolve_uses"] = v767
end
local v812 = {__module=true}
do
local v813
local v814
local v815
local v816
local v817
local v818
local v819
local v820
local v821
local v822
local v823
local v824
local v825
local v826
local v827
local v828
local v829
local v830
local v831
v813 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v832 = R.patternArg(A,K,0,"items")
local v833 = R.patternArg(A,K,1,"want")

do
for v834 in R.iter(v832) do
if true then
local v835 = v834

if R.bin("==",v835,v833) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v812["in_type_list"] = v813
v814 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v836 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v836),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v836,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v812["type_starts_quote"] = v814
v815 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v837 = R.patternArg(A,K,0,"items")
local v838 = R.patternArg(A,K,1,"start")
local v839 = R.patternArg(A,K,2,"stop")

do
local v840 = R.list()
local v841 = v838
while (R.bin("<",v841,v839) and R.bin("<",v841,R.call(P["len"],v837))) do
R.call(P["push_back"],v840,R.get(v837,v841))
v841 = R.assign(v841,R.bin("+",v841,R.num("1")))
end
do return v840 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v812["type_text_slice"] = v815
v816 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v842 = R.patternArg(A,K,0,"tokens")

do
local v843 = R.list()
local v844 = R.num("0")
while R.bin("<",v844,R.call(P["len"],v842)) do
local v845 = R.get(v842,v844)
if ((R.bin("==",v845,"'") and R.bin("<",R.bin("+",v844,R.num("1")),R.call(P["len"],v842))) and R.bin("!=",R.get(v842,R.bin("+",v844,R.num("1"))),"(")) then
R.call(P["push_back"],v843,R.bin("+","'",R.get(v842,R.bin("+",v844,R.num("1")))))
v844 = R.assign(v844,R.bin("+",v844,R.num("2")))
else
R.call(P["push_back"],v843,v845)
v844 = R.assign(v844,R.bin("+",v844,R.num("1")))
end
end
do return v843 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v812["normalize_type_tokens"] = v816
v817 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v846 = R.patternArg(A,K,0,"aliases")
local v847 = R.patternArg(A,K,1,"name")

do
for v848 in R.iter(v846) do
if true then
local v849 = v848

if R.bin("==",R.get(v849,R.num("0")),v847) then
do return v849 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v812["find_type_alias"] = v817
v818 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v850 = R.patternArg(A,K,0,"params")
local v851 = R.patternArg(A,K,1,"tok")

do
local v852 = R.num("0")
while R.bin("<",v852,R.call(P["len"],v850)) do
if R.bin("==",R.get(v850,v852),v851) then
do return v852 end
end
v852 = R.assign(v852,R.bin("+",v852,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v812["alias_param_index"] = v818
v819 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v853 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v853),R.num("0")) then
do return R.list() end
end
local v854 = false
local v855 = R.num("0")
for v856 in R.iter(v853) do
if true then
local v857 = v856

if (R.bin("==",v857,"(") or R.bin("==",v857,"[")) then
v855 = R.assign(v855,R.bin("+",v855,R.num("1")))
elseif (R.bin("==",v857,")") or R.bin("==",v857,"]")) then
v855 = R.assign(v855,R.bin("-",v855,R.num("1")))
elseif (R.bin("==",v857,"|") and R.bin("==",v855,R.num("0"))) then
v854 = R.assign(v854,true)
end
end end
if (v854 or R.bin("==",R.get(v853,R.num("0")),"(")) then
local v858 = R.list("'","(")
for v859 in R.iter(v853) do
if true then
local v860 = v859

R.call(P["push_back"],v858,v860)
end end
R.call(P["push_back"],v858,")")
do return v858 end
end
if R.call(v814,R.get(v853,R.num("0"))) then
do return v853 end
end
local v861 = R.list(R.bin("+","'",R.get(v853,R.num("0"))))
local v862 = R.num("1")
while R.bin("<",v862,R.call(P["len"],v853)) do
R.call(P["push_back"],v861,R.get(v853,v862))
v862 = R.assign(v862,R.bin("+",v862,R.num("1")))
end
do return v861 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v812["type_quote_arg"] = v819
v820 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v863 = R.patternArg(A,K,0,"tokens")
local v864 = R.patternArg(A,K,1,"open_at")

do
local v865 = R.num("0")
local v866 = v864
while R.bin("<",v866,R.call(P["len"],v863)) do
if R.bin("==",R.get(v863,v866),"(") then
v865 = R.assign(v865,R.bin("+",v865,R.num("1")))
elseif R.bin("==",R.get(v863,v866),")") then
v865 = R.assign(v865,R.bin("-",v865,R.num("1")))
if R.bin("==",v865,R.num("0")) then
do return v866 end
end
end
v866 = R.assign(v866,R.bin("+",v866,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v863),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v812["type_group_end"] = v820
v821 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v867 = R.patternArg(A,K,0,"tokens")
local v868 = R.patternArg(A,K,1,"aliases")
local v869 = R.patternArg(A,K,2,"vars")
local v870 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v870,R.num("32")) or R.bin("==",R.call(P["len"],v868),R.num("0"))) then
do return v867 end
end
local v871 = R.list()
local v872 = R.num("0")
while R.bin("<",v872,R.call(P["len"],v867)) do
local v873 = R.get(v867,v872)
if ((R.bin("==",v873,"'") and R.bin("<",R.bin("+",v872,R.num("1")),R.call(P["len"],v867))) and R.bin("==",R.get(v867,R.bin("+",v872,R.num("1"))),"(")) then
local v874 = R.call(v820,v867,R.bin("+",v872,R.num("1")))
local v875 = R.call(v815,v867,R.bin("+",v872,R.num("2")),v874)
R.call(P["push_back"],v871,"'")
R.call(P["push_back"],v871,"(")
for v876 in R.iter(R.call(v821,v875,v868,v869,R.bin("+",v870,R.num("1")))) do
if true then
local v877 = v876

R.call(P["push_back"],v871,v877)
end end
R.call(P["push_back"],v871,")")
v872 = R.assign(v872,R.bin("+",v874,R.num("1")))
elseif (R.call(v814,v873) and R.bin(">",R.call(P["len"],v873),R.num("1"))) then
local v878 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v873,R.num("2"),R.call(P["len"],v873))
local v879 = R.list()
if (not R.call(v813,v869,v878)) then
v879 = R.assign(v879,R.call(v817,v868,v878))
end
if (R.bin(">",R.call(P["len"],v879),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v879,R.num("1"))),R.num("0"))) then
local v880 = R.call(v821,R.get(v879,R.num("2")),v868,v869,R.bin("+",v870,R.num("1")))
for v881 in R.iter(R.call(v819,v880)) do
if true then
local v882 = v881

R.call(P["push_back"],v871,v882)
end end
v872 = R.assign(v872,R.bin("+",v872,R.num("1")))
else
R.call(P["push_back"],v871,v873)
v872 = R.assign(v872,R.bin("+",v872,R.num("1")))
end
else
local v883 = R.call(v817,v868,v873)
if R.bin("==",R.call(P["len"],v883),R.num("0")) then
R.call(P["push_back"],v871,v873)
v872 = R.assign(v872,R.bin("+",v872,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v883,R.num("1"))),R.num("0")) then
for v884 in R.iter(R.call(v821,R.get(v883,R.num("2")),v868,v869,R.bin("+",v870,R.num("1")))) do
if true then
local v885 = v884

R.call(P["push_back"],v871,v885)
end end
v872 = R.assign(v872,R.bin("+",v872,R.num("1")))
else
local v886 = R.call(P["len"],R.get(v883,R.num("1")))
local v887 = R.list()
local v888 = R.bin("+",v872,R.num("1"))
while (R.bin("<",R.call(P["len"],v887),v886) and R.bin("<",v888,R.call(P["len"],v867))) do
if ((R.bin("==",R.get(v867,v888),"'") and R.bin("<",R.bin("+",v888,R.num("1")),R.call(P["len"],v867))) and R.bin("==",R.get(v867,R.bin("+",v888,R.num("1"))),"(")) then
local v889 = R.call(v820,v867,R.bin("+",v888,R.num("1")))
R.call(P["push_back"],v887,R.call(v815,v867,v888,R.bin("+",v889,R.num("1"))))
v888 = R.assign(v888,R.bin("+",v889,R.num("1")))
else
R.call(P["push_back"],v887,R.list(R.get(v867,v888)))
v888 = R.assign(v888,R.bin("+",v888,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v887),v886) then
local v890 = R.list()
for v891 in R.iter(R.get(v883,R.num("2"))) do
if true then
local v892 = v891

local v893 = R.call(v818,R.get(v883,R.num("1")),v892)
if R.bin(">=",v893,R.num("0")) then
for v894 in R.iter(R.call(v821,R.get(v887,v893),v868,v869,R.bin("+",v870,R.num("1")))) do
if true then
local v895 = v894

R.call(P["push_back"],v890,v895)
end end
else
R.call(P["push_back"],v890,v892)
end
end end
for v896 in R.iter(R.call(v821,v890,v868,v869,R.bin("+",v870,R.num("1")))) do
if true then
local v897 = v896

R.call(P["push_back"],v871,v897)
end end
v872 = R.assign(v872,v888)
else
R.call(P["push_back"],v871,v873)
v872 = R.assign(v872,R.bin("+",v872,R.num("1")))
end
end
end
end
do return v871 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v812["expand_type_tokens"] = v821
v822 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v898 = R.patternArg(A,K,0,"ts")

do
local v899 = R.get(v898,R.num("0"))
local v900 = R.get(v898,R.num("1"))
if R.bin("<",v900,R.call(P["len"],v899)) then
do return R.get(v899,v900) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v812["ts_peek"] = v822
v823 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v901 = R.patternArg(A,K,0,"ts")

do
local v902 = R.call(v822,v901)
R.set(v901,R.num("1"),R.bin("+",R.get(v901,R.num("1")),R.num("1")))
do return v902 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v812["ts_next"] = v823
v824 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v903 = R.patternArg(A,K,0,"ts")

do
local v904 = R.list(R.call(v825,v903,R.call(v823,v903)))
while R.bin("==",R.call(v822,v903),"|") do
R.call(v823,v903)
R.call(P["push_back"],v904,R.call(v825,v903,R.call(v823,v903)))
end
if R.bin("==",R.call(P["len"],v904),R.num("1")) then
do return R.get(v904,R.num("0")) end
end
do return R.list("type","|",v904,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v812["parse_type_union"] = v824
v825 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v905 = R.patternArg(A,K,0,"ts")
local v906 = R.patternArg(A,K,1,"first")

do
local v907 = R.list()
local v908 = R.list()
local v909 = (((R.bin("==",v906,"List") or R.bin("==",v906,"Option")) or R.bin("==",v906,"Iterable")) or R.bin("==",v906,"Iterator"))
while R.call(v814,R.call(v822,v905)) do
local v910 = R.call(v823,v905)
local v911 = R.list()
if (R.bin("==",v910,"'") and R.bin("==",R.call(v822,v905),"(")) then
R.call(v823,v905)
v911 = R.assign(v911,R.call(v824,v905))
if R.bin("==",R.call(v822,v905),")") then
R.call(v823,v905)
end
elseif v909 then
v911 = R.assign(v911,R.call(v825,v905,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v910,R.num("2"),R.call(P["len"],v910))))
else
v911 = R.assign(v911,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v910,R.num("2"),R.call(P["len"],v910)),R.list(),R.list()))
end
R.call(P["push_back"],v907,v911)
if v909 then
break
end
end
if R.bin("==",R.call(v822,v905),"%") then
R.call(v823,v905)
if R.bin("==",R.call(v822,v905),"{") then
R.call(v823,v905)
end
while (R.bin("!=",R.call(v822,v905),"}") and R.bin("!=",R.call(v822,v905),"")) do
R.call(P["push_back"],v908,R.call(v823,v905))
if R.bin("==",R.call(v822,v905),",") then
R.call(v823,v905)
end
end
if R.bin("==",R.call(v822,v905),"}") then
R.call(v823,v905)
end
end
if R.bin("==",R.call(v822,v905),"?") then
R.call(v823,v905)
v906 = R.assign(v906,R.bin("+",v906,"?"))
end
do return R.list("type",v906,v907,v908) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v812["parse_type_from"] = v825
v826 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v912 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v912,R.num("1")),R.bin("+",v912,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v812["hex_digit"] = v826
v827 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v913 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v913,R.num("1"),R.num("1")),"\"") then
do return v913 end
end
local v914 = "s"
local v915 = R.num("2")
local v916 = R.bin("-",R.call(P["len"],v913),R.num("1"))
while R.bin("<=",v915,v916) do
local v917 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v913,v915)
if (R.bin("==",v917,R.num("92")) and R.bin("<=",R.bin("+",v915,R.num("1")),v916)) then
v915 = R.assign(v915,R.bin("+",v915,R.num("1")))
v917 = R.assign(v917,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v913,v915))
if R.bin("==",v917,R.num("110")) then
v917 = R.assign(v917,R.num("10"))
elseif R.bin("==",v917,R.num("116")) then
v917 = R.assign(v917,R.num("9"))
elseif R.bin("==",v917,R.num("114")) then
v917 = R.assign(v917,R.num("13"))
end
end
local v918 = R.num("0")
local v919 = v917
while R.bin(">=",v919,R.num("16")) do
v919 = R.assign(v919,R.bin("-",v919,R.num("16")))
v918 = R.assign(v918,R.bin("+",v918,R.num("1")))
end
v914 = R.assign(v914,R.bin("+",R.bin("+",v914,R.call(v826,v918)),R.call(v826,v919)))
v915 = R.assign(v915,R.bin("+",v915,R.num("1")))
end
do return v914 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v812["encode_map_key"] = v827
v828 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v920 = R.patternArg(A,K,0,"node")
local v921 = R.patternArg(A,K,1,"vars")
local v922 = R.patternArg(A,K,2,"is_arg")

do
local v923 = R.get(v920,R.num("1"))
if (v922 and R.call(v813,v921,R.bin("+","'",v923))) then
do return R.bin("+","'",v923) end
end
local v924 = R.get(v920,R.num("2"))
local v925 = R.get(v920,R.num("3"))
if R.bin(">",R.call(P["len"],v925),R.num("0")) then
local v926 = R.list()
for v927 in R.iter(v925) do
if true then
local v928 = v927

R.call(P["push_back"],v926,R.call(v827,v928))
end end
do return R.bin("+",R.bin("+",R.bin("+",v923,"%{"),R.call(P["join"],v926,",")),"}") end
end
if R.bin("==",R.call(P["len"],v924),R.num("0")) then
do return v923 end
end
local v929 = R.list()
for v930 in R.iter(v924) do
if true then
local v931 = v930

R.call(P["push_back"],v929,R.call(v828,v931,v921,true))
end end
if R.bin("==",v923,"|") then
do return R.call(P["join"],v929,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v923,"["),R.call(P["join"],v929,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v812["encode_type_node"] = v828
v829 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v932 = R.patternArg(A,K,0,"tokens")
local v933 = R.patternArg(A,K,1,"aliases")
local v934 = R.patternArg(A,K,2,"vars")

do
local v935 = R.call(v816,v932)
do return R.call(v821,v935,v933,v934,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v812["type_tokens"] = v829
v830 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v936 = R.patternArg(A,K,0,"tokens")
local v937 = R.patternArg(A,K,1,"aliases")
local v938 = R.patternArg(A,K,2,"vars")

do
local v939 = R.call(v829,v936,v937,v938)
if R.bin("==",R.call(P["len"],v939),R.num("0")) then
do return "" end
end
local v940 = R.list(v939,R.num("0"))
local v941 = R.call(v824,v940)
do return R.call(v828,v941,v938,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v812["type_encode"] = v830
v831 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v942 = R.patternArg(A,K,0,"tokens")
local v943 = R.patternArg(A,K,1,"aliases")
local v944 = R.patternArg(A,K,2,"vars")

do
local v945 = R.call(v829,v942,v943,v944)
do return R.call(P["join"],v945,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v812["type_display"] = v831
end
local v946 = {__module=true}
do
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
local v998
local v999
local v1000
local v1001
local v1002
local v1003
local v1004
local v1005
local v1006
local v1007
local v1008
local v1009
local v1010
local v1011
v947 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","join","ask","is_pid","whereis","monitor","demonitor","upgrade","stop","crash","abort","fail","Fail","C","cdef","loadlib","cstr","cwd","path_exists","make_dir","remove_tree","list_dir","copy_file","sha256","shell_quote","run_command","script_path","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v946["builtin_list"] = v947
v948 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v1012 = R.patternArg(A,K,0,"items")
local v1013 = R.patternArg(A,K,1,"want")

do
for v1014 in R.iter(v1012) do
if true then
local v1015 = v1014

if R.bin("==",v1015,v1013) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v946["in_list"] = v948
v949 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1016 = R.patternArg(A,K,0,"name")

do
do return R.call(v948,R.call(v947),v1016) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v946["is_builtin"] = v949
v950 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1017 = R.patternArg(A,K,0,"name")

do
if ((((((((((((((((((((((((((((((R.bin("==",v1017,"Lua") or R.bin("==",v1017,"print")) or R.bin("==",v1017,"str")) or R.bin("==",v1017,"Some")) or R.bin("==",v1017,"Ok")) or R.bin("==",v1017,"Err")) or R.bin("==",v1017,"ask")) or R.bin("==",v1017,"is_pid")) or R.bin("==",v1017,"whereis")) or R.bin("==",v1017,"monitor")) or R.bin("==",v1017,"demonitor")) or R.bin("==",v1017,"upgrade")) or R.bin("==",v1017,"stop")) or R.bin("==",v1017,"crash")) or R.bin("==",v1017,"abort")) or R.bin("==",v1017,"fail")) or R.bin("==",v1017,"Fail")) or R.bin("==",v1017,"C")) or R.bin("==",v1017,"cdef")) or R.bin("==",v1017,"loadlib")) or R.bin("==",v1017,"cstr")) or R.bin("==",v1017,"cwd")) or R.bin("==",v1017,"path_exists")) or R.bin("==",v1017,"make_dir")) or R.bin("==",v1017,"remove_tree")) or R.bin("==",v1017,"list_dir")) or R.bin("==",v1017,"copy_file")) or R.bin("==",v1017,"sha256")) or R.bin("==",v1017,"shell_quote")) or R.bin("==",v1017,"run_command")) or R.bin("==",v1017,"script_path")) then
do return R.bin("+",R.bin("+","R[",R.call(v974,v1017)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v974,v1017)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v946["builtin_ref"] = v950
v951 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1018 = R.patternArg(A,K,0,"name")
local v1019 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v948,R.get(v1019,R.num("0")),v1018) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v946["is_user_fn"] = v951
v952 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v1020 = R.patternArg(A,K,0,"out")
local v1021 = R.patternArg(A,K,1,"name")

do
if (not R.call(v948,v1020,v1021)) then
R.call(P["push_back"],v1020,v1021)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v946["add_local_name"] = v952
v953 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v1022 = R.patternArg(A,K,0,"pat")
local v1023 = R.patternArg(A,K,1,"out")

do
local v1024 = R.get(v1022,R.num("0"))
if R.bin("==",v1024,"pann") then
R.call(v953,R.get(v1022,R.num("1")),v1023)
elseif R.bin("==",v1024,"pvar") then
R.call(v952,v1023,R.get(v1022,R.num("1")))
elseif R.bin("==",v1024,"plist") then
for v1025 in R.iter(R.get(v1022,R.num("1"))) do
if true then
local v1026 = v1025

R.call(v953,v1026,v1023)
end end
for v1027 in R.iter(R.get(v1022,R.num("2"))) do
if true then
local v1028 = v1027

R.call(v953,v1028,v1023)
end end
elseif R.bin("==",v1024,"ptag") then
for v1029 in R.iter(R.get(v1022,R.num("2"))) do
if true then
local v1030 = v1029

R.call(v953,v1030,v1023)
end end
elseif R.bin("==",v1024,"ptuple") then
for v1031 in R.iter(R.get(v1022,R.num("1"))) do
if true then
local v1032 = v1031

R.call(v953,v1032,v1023)
end end
elseif R.bin("==",v1024,"pmap") then
for v1033 in R.iter(R.get(v1022,R.num("2"))) do
if true then
local v1034 = v1033

R.call(v954,v1034,v1023)
end end
for v1035 in R.iter(R.get(v1022,R.num("3"))) do
if true then
local v1036 = v1035

R.call(v953,v1036,v1023)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v946["collect_pat_locals"] = v953
v954 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v1037 = R.patternArg(A,K,0,"node")
local v1038 = R.patternArg(A,K,1,"out")

do
local v1039 = R.get(v1037,R.num("0"))
if R.bin("==",v1039,"closure") then
for v1040 in R.iter(R.get(v1037,R.num("1"))) do
if true then
local v1041 = v1040

R.call(v953,v1041,v1038)
end end
if (R.bin(">",R.call(P["len"],v1037),R.num("3")) and R.bin(">",R.call(P["len"],R.get(v1037,R.num("3"))),R.num("0"))) then
R.call(v953,R.get(v1037,R.num("3")),v1038)
end
if (R.bin(">",R.call(P["len"],v1037),R.num("4")) and R.bin(">",R.call(P["len"],R.get(v1037,R.num("4"))),R.num("0"))) then
R.call(v953,R.get(v1037,R.num("4")),v1038)
end
R.call(v955,R.get(v1037,R.num("2")),v1038)
elseif R.bin("==",v1039,"decorate") then
for v1042 in R.iter(R.get(v1037,R.num("1"))) do
if true then
local v1043 = v1042

R.call(v954,v1043,v1038)
end end
R.call(v954,R.get(v1037,R.num("2")),v1038)
elseif R.bin("==",v1039,"ifexpr") then
for v1044 in R.iter(R.get(v1037,R.num("1"))) do
if true then
local v1045 = v1044

R.call(v954,R.get(v1045,R.num("0")),v1038)
R.call(v955,R.get(v1045,R.num("1")),v1038)
end end
R.call(v955,R.get(v1037,R.num("2")),v1038)
elseif R.bin("==",v1039,"matchexpr") then
for v1046 in R.iter(R.get(v1037,R.num("1"))) do
if true then
local v1047 = v1046

R.call(v954,v1047,v1038)
end end
for v1048 in R.iter(R.get(v1037,R.num("2"))) do
if true then
local v1049 = v1048

R.call(v953,R.get(v1049,R.num("0")),v1038)
for v1050 in R.iter(R.get(v1049,R.num("1"))) do
if true then
local v1051 = v1050

R.call(v954,v1051,v1038)
end end
R.call(v955,R.get(v1049,R.num("2")),v1038)
end end
elseif R.bin("==",v1039,"loopexpr") then
R.call(v954,R.get(v1037,R.num("2")),v1038)
if R.bin(">",R.call(P["len"],R.get(v1037,R.num("3"))),R.num("0")) then
R.call(v953,R.get(v1037,R.num("3")),v1038)
end
if R.bin(">",R.call(P["len"],R.get(v1037,R.num("4"))),R.num("0")) then
R.call(v954,R.get(v1037,R.num("4")),v1038)
end
R.call(v955,R.get(v1037,R.num("5")),v1038)
elseif R.bin("==",v1039,"call") then
R.call(v954,R.get(v1037,R.num("1")),v1038)
for v1052 in R.iter(R.get(v1037,R.num("2"))) do
if true then
local v1053 = v1052

R.call(v954,v1053,v1038)
end end
elseif R.bin("==",v1039,"field") then
R.call(v954,R.get(v1037,R.num("1")),v1038)
elseif R.bin("==",v1039,"index") then
R.call(v954,R.get(v1037,R.num("1")),v1038)
R.call(v954,R.get(v1037,R.num("2")),v1038)
elseif (R.bin("==",v1039,"list") or R.bin("==",v1039,"tuple")) then
for v1054 in R.iter(R.get(v1037,R.num("1"))) do
if true then
local v1055 = v1054

R.call(v954,v1055,v1038)
end end
elseif R.bin("==",v1039,"maplit") then
for v1056 in R.iter(R.get(v1037,R.num("2"))) do
if true then
local v1057 = v1056

R.call(v954,v1057,v1038)
end end
for v1058 in R.iter(R.get(v1037,R.num("3"))) do
if true then
local v1059 = v1058

R.call(v954,v1059,v1038)
end end
elseif R.bin("==",v1039,"unary") then
R.call(v954,R.get(v1037,R.num("2")),v1038)
elseif R.bin("==",v1039,"binary") then
R.call(v954,R.get(v1037,R.num("2")),v1038)
R.call(v954,R.get(v1037,R.num("3")),v1038)
elseif R.bin("==",v1039,"propagate") then
R.call(v954,R.get(v1037,R.num("1")),v1038)
elseif R.bin("==",v1039,"tag") then
for v1060 in R.iter(R.get(v1037,R.num("2"))) do
if true then
local v1061 = v1060

R.call(v954,v1061,v1038)
end end
elseif R.bin("==",v1039,"spawn") then
R.call(v954,R.get(v1037,R.num("1")),v1038)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v946["collect_expr_locals"] = v954
v955 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v1062 = R.patternArg(A,K,0,"stmts")
local v1063 = R.patternArg(A,K,1,"out")

do
for v1064 in R.iter(v1062) do
if true then
local v1065 = v1064

local v1066 = R.get(v1065,R.num("0"))
if R.bin("==",v1066,"decl") then
R.call(v952,v1063,R.get(v1065,R.num("1")))
R.call(v954,R.get(v1065,R.num("2")),v1063)
elseif R.bin("==",v1066,"decl_typed") then
R.call(v952,v1063,R.get(v1065,R.num("1")))
R.call(v954,R.get(v1065,R.num("3")),v1063)
elseif R.bin("==",v1066,"destructure") then
R.call(v953,R.get(v1065,R.num("1")),v1063)
R.call(v954,R.get(v1065,R.num("2")),v1063)
elseif R.bin("==",v1066,"labeled") then
R.call(v955,R.get(v1065,R.num("2")),v1063)
elseif R.bin("==",v1066,"assign") then
if R.bin("==",R.get(R.get(v1065,R.num("1")),R.num("0")),"var") then
R.call(v952,v1063,R.get(R.get(v1065,R.num("1")),R.num("1")))
end
R.call(v954,R.get(v1065,R.num("2")),v1063)
elseif R.bin("==",v1066,"expr") then
R.call(v954,R.get(v1065,R.num("1")),v1063)
elseif R.bin("==",v1066,"return") then
R.call(v954,R.get(v1065,R.num("1")),v1063)
elseif R.bin("==",v1066,"break_value") then
R.call(v954,R.get(v1065,R.num("1")),v1063)
elseif R.bin("==",v1066,"send") then
R.call(v954,R.get(v1065,R.num("1")),v1063)
R.call(v954,R.get(v1065,R.num("2")),v1063)
elseif R.bin("==",v1066,"yield") then
R.call(v954,R.get(v1065,R.num("1")),v1063)
elseif R.bin("==",v1066,"if") then
for v1067 in R.iter(R.get(v1065,R.num("1"))) do
if true then
local v1068 = v1067

R.call(v954,R.get(v1068,R.num("0")),v1063)
R.call(v955,R.get(v1068,R.num("1")),v1063)
end end
R.call(v955,R.get(v1065,R.num("2")),v1063)
elseif R.bin("==",v1066,"while") then
R.call(v954,R.get(v1065,R.num("1")),v1063)
R.call(v955,R.get(v1065,R.num("2")),v1063)
elseif R.bin("==",v1066,"for") then
R.call(v953,R.get(v1065,R.num("1")),v1063)
R.call(v954,R.get(v1065,R.num("2")),v1063)
R.call(v955,R.get(v1065,R.num("3")),v1063)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v946["collect_stmt_locals"] = v955
v956 = R.fn("collect_actor_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","states","out"},false,false) then
local v1069 = R.patternArg(A,K,0,"stmts")
local v1070 = R.patternArg(A,K,1,"states")
local v1071 = R.patternArg(A,K,2,"out")

do
for v1072 in R.iter(v1069) do
if true then
local v1073 = v1072

local v1074 = R.get(v1073,R.num("0"))
if R.bin("==",v1074,"decl") then
R.call(v952,v1071,R.get(v1073,R.num("1")))
R.call(v954,R.get(v1073,R.num("2")),v1071)
elseif R.bin("==",v1074,"decl_typed") then
R.call(v952,v1071,R.get(v1073,R.num("1")))
R.call(v954,R.get(v1073,R.num("3")),v1071)
elseif R.bin("==",v1074,"destructure") then
R.call(v953,R.get(v1073,R.num("1")),v1071)
R.call(v954,R.get(v1073,R.num("2")),v1071)
elseif R.bin("==",v1074,"labeled") then
R.call(v956,R.get(v1073,R.num("2")),v1070,v1071)
elseif R.bin("==",v1074,"assign") then
if (R.bin("==",R.get(R.get(v1073,R.num("1")),R.num("0")),"var") and (not R.call(v948,v1070,R.get(R.get(v1073,R.num("1")),R.num("1"))))) then
R.call(v952,v1071,R.get(R.get(v1073,R.num("1")),R.num("1")))
end
R.call(v954,R.get(v1073,R.num("2")),v1071)
elseif R.bin("==",v1074,"expr") then
R.call(v954,R.get(v1073,R.num("1")),v1071)
elseif R.bin("==",v1074,"return") then
R.call(v954,R.get(v1073,R.num("1")),v1071)
elseif R.bin("==",v1074,"break_value") then
R.call(v954,R.get(v1073,R.num("1")),v1071)
elseif R.bin("==",v1074,"send") then
R.call(v954,R.get(v1073,R.num("1")),v1071)
R.call(v954,R.get(v1073,R.num("2")),v1071)
elseif R.bin("==",v1074,"yield") then
R.call(v954,R.get(v1073,R.num("1")),v1071)
elseif R.bin("==",v1074,"if") then
for v1075 in R.iter(R.get(v1073,R.num("1"))) do
if true then
local v1076 = v1075

R.call(v954,R.get(v1076,R.num("0")),v1071)
R.call(v956,R.get(v1076,R.num("1")),v1070,v1071)
end end
R.call(v956,R.get(v1073,R.num("2")),v1070,v1071)
elseif R.bin("==",v1074,"while") then
R.call(v954,R.get(v1073,R.num("1")),v1071)
R.call(v956,R.get(v1073,R.num("2")),v1070,v1071)
elseif R.bin("==",v1074,"for") then
R.call(v953,R.get(v1073,R.num("1")),v1071)
R.call(v954,R.get(v1073,R.num("2")),v1071)
R.call(v956,R.get(v1073,R.num("3")),v1070,v1071)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_actor_stmt_locals") end)
v946["collect_actor_stmt_locals"] = v956
v957 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1077 = R.patternArg(A,K,0,"items")

do
local v1078 = R.list()
for v1079 in R.iter(v1077) do
if true then
local v1080 = v1079

R.call(P["push_back"],v1078,v1080)
end end
do return v1078 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v946["copy_list"] = v957
v958 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v1081 = R.patternArg(A,K,0,"ctx")
local v1082 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v1081),v1082) then
do return R.get(v1081,v1082) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v946["ctx_extra"] = v958
v959 = R.fn("var_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1083 = R.patternArg(A,K,0,"name")

do
if (R.bin(">",R.call(P["len"],v1083),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1083,R.num("1"),R.num("1")),"$")) then
do return R.bin("+","priv_",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1083,R.num("2"),R.call(P["len"],v1083))) end
end
do return v1083 end

end
return R.None
end end
error("no matching clause for var_name") end)
v946["var_name"] = v959
v960 = R.fn("is_private_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1084 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v1084),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1084,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for is_private_name") end)
v946["is_private_name"] = v960
v961 = R.fn("lookup_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1085 = R.patternArg(A,K,0,"ctx")
local v1086 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1085),R.num("10")) then
do return "" end
end
local v1087 = R.get(v1085,R.num("10"))
local v1088 = R.bin("-",R.call(P["len"],v1087),R.num("1"))
while R.bin(">=",v1088,R.num("0")) do
if R.bin("==",R.get(R.get(v1087,v1088),R.num("0")),v1086) then
do return R.get(R.get(v1087,v1088),R.num("1")) end
end
v1088 = R.assign(v1088,R.bin("-",v1088,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for lookup_binding") end)
v946["lookup_binding"] = v961
v962 = R.fn("add_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1089 = R.patternArg(A,K,0,"ctx")
local v1090 = R.patternArg(A,K,1,"name")
local v1091 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1089,R.num("10")),R.list(v1090,v1091))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_binding") end)
v946["add_binding"] = v962
v963 = R.fn("prealloc_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1092 = R.patternArg(A,K,0,"ctx")
local v1093 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1092),R.num("12")) then
do return "" end
end
for v1094 in R.iter(R.get(v1092,R.num("12"))) do
if true then
local v1095 = v1094

if R.bin("==",R.get(v1095,R.num("0")),v1093) then
do return R.get(v1095,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for prealloc_get") end)
v946["prealloc_get"] = v963
v964 = R.fn("prealloc_add",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1096 = R.patternArg(A,K,0,"ctx")
local v1097 = R.patternArg(A,K,1,"name")
local v1098 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1096,R.num("12")),R.list(v1097,v1098))
do return R["None"] end

end
return R.None
end end
error("no matching clause for prealloc_add") end)
v946["prealloc_add"] = v964
v965 = R.fn("fresh_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1099 = R.patternArg(A,K,0,"ctx")
local v1100 = R.patternArg(A,K,1,"prefix")

do
local v1101 = R.get(v1099,R.num("11"))
local v1102 = R.get(v1101,R.num("0"))
R.set(v1101,R.num("0"),R.bin("+",v1102,R.num("1")))
do return R.bin("+",R.bin("+","_",v1100),R.call(R["str"],v1102)) end

end
return R.None
end end
error("no matching clause for fresh_name") end)
v946["fresh_name"] = v965
v966 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v1103 = R.patternArg(A,K,0,"ctx")
local v1104 = R.patternArg(A,K,1,"extra")

do
local v1105 = R.call(v957,R.call(v958,v1103,R.num("5")))
for v1106 in R.iter(v1104) do
if true then
local v1107 = v1106

R.call(v952,v1105,v1107)
end end
local v1108 = R.call(v957,R.call(v958,v1103,R.num("6")))
local v1109 = R.list()
if R.bin(">",R.call(P["len"],R.call(v958,v1103,R.num("16"))),R.num("0")) then
v1109 = R.assign(v1109,R.call(v957,R.call(v958,v1103,R.num("16"))))
end
do return R.list(R.get(v1103,R.num("0")),R.get(v1103,R.num("1")),R.get(v1103,R.num("2")),R.get(v1103,R.num("3")),R.get(v1103,R.num("4")),v1105,v1108,R.call(v957,R.call(v958,v1103,R.num("7"))),R.call(v957,R.call(v958,v1103,R.num("8"))),R.call(v957,R.call(v958,v1103,R.num("9"))),R.call(v957,R.call(v958,v1103,R.num("10"))),R.call(v958,v1103,R.num("11")),R.call(v957,R.call(v958,v1103,R.num("12"))),R.call(v957,R.call(v958,v1103,R.num("13"))),R.call(v957,R.call(v958,v1103,R.num("14"))),R.call(v957,R.call(v958,v1103,R.num("15"))),v1109) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v946["child_ctx"] = v966
v967 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1110 = R.patternArg(A,K,0,"ctx")
local v1111 = R.patternArg(A,K,1,"label")

do
local v1112 = R.call(v957,R.call(v958,v1110,R.num("6")))
R.call(P["push_back"],v1112,v1111)
local v1113 = R.call(v957,R.call(v958,v1110,R.num("5")))
local v1114 = R.list()
if R.bin(">",R.call(P["len"],R.call(v958,v1110,R.num("16"))),R.num("0")) then
v1114 = R.assign(v1114,R.call(v957,R.call(v958,v1110,R.num("16"))))
end
do return R.list(R.get(v1110,R.num("0")),R.get(v1110,R.num("1")),R.get(v1110,R.num("2")),R.get(v1110,R.num("3")),R.get(v1110,R.num("4")),v1113,v1112,R.call(v957,R.call(v958,v1110,R.num("7"))),R.call(v957,R.call(v958,v1110,R.num("8"))),R.call(v957,R.call(v958,v1110,R.num("9"))),R.call(v957,R.call(v958,v1110,R.num("10"))),R.call(v958,v1110,R.num("11")),R.call(v957,R.call(v958,v1110,R.num("12"))),R.call(v957,R.call(v958,v1110,R.num("13"))),R.call(v957,R.call(v958,v1110,R.num("14"))),R.call(v957,R.call(v958,v1110,R.num("15"))),v1114) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v946["child_label_ctx"] = v967
v968 = R.fn("actor_state_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1115 = R.patternArg(A,K,0,"name")

do
do return R.bin("+",R.bin("+","R.get(_state, R.atom(",R.call(v974,v1115)),"))") end

end
return R.None
end end
error("no matching clause for actor_state_read") end)
v946["actor_state_read"] = v968
v969 = R.fn("actor_state_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1116 = R.patternArg(A,K,0,"ctx")
local v1117 = R.patternArg(A,K,1,"name")

do
if (R.bin(">",R.call(P["len"],v1116),R.num("16")) and R.call(v948,R.get(v1116,R.num("16")),v1117)) then
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for actor_state_present") end)
v946["actor_state_present"] = v969
v970 = R.fn("actor_state_names",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"states"},false,false) then
local v1118 = R.patternArg(A,K,0,"states")

do
local v1119 = R.list()
for v1120 in R.iter(v1118) do
if true then
local v1121 = v1120

R.call(P["push_back"],v1119,R.get(v1121,R.num("0")))
end end
do return v1119 end

end
return R.None
end end
error("no matching clause for actor_state_names") end)
v946["actor_state_names"] = v970
v971 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1122 = R.patternArg(A,K,0,"ctx")
local v1123 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v1122),R.num("6")) then
do return false end
end
for v1124 in R.iter(R.get(v1122,R.num("6"))) do
if true then
local v1125 = v1124

if R.bin("==",v1125,v1123) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v946["label_present"] = v971
v972 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1126 = R.patternArg(A,K,0,"name")
local v1127 = R.patternArg(A,K,1,"ctx")

do
for v1128 in R.iter(R.get(v1127,R.num("4"))) do
if true then
local v1129 = v1128

if R.bin("==",R.get(v1129,R.num("0")),v1126) then
do return R.get(v1129,R.num("1")) end
end
end end
for v1130 in R.iter(R.get(v1127,R.num("1"))) do
if true then
local v1131 = v1130

if R.bin("==",R.get(v1131,R.num("0")),v1126) then
do return R.get(v1131,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v946["alias_target"] = v972
v973 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v1132 = R.patternArg(A,K,0,"root")
local v1133 = R.patternArg(A,K,1,"field")
local v1134 = R.patternArg(A,K,2,"ctx")

do
for v1135 in R.iter(R.get(v1134,R.num("2"))) do
if true then
local v1136 = v1135

if R.bin("==",R.get(v1136,R.num("0")),v1132) then
if R.call(v948,R.get(v1136,R.num("1")),v1133) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v1132),"__"),v1133) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v946["module_field_target"] = v973
v974 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1137 = R.patternArg(A,K,0,"s")

do
local v1138 = R.list()
R.call(P["push_back"],v1138,"\"")
local v1139 = R.num("1")
local v1140 = R.call(P["len"],v1137)
while R.bin("<=",v1139,v1140) do
local v1141 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1137,v1139)
if R.bin("==",v1141,R.num("34")) then
R.call(P["push_back"],v1138,"\\\"")
elseif R.bin("==",v1141,R.num("92")) then
R.call(P["push_back"],v1138,"\\\\")
elseif R.bin("==",v1141,R.num("10")) then
R.call(P["push_back"],v1138,"\\n")
elseif R.bin("==",v1141,R.num("13")) then
R.call(P["push_back"],v1138,"\\r")
elseif R.bin("==",v1141,R.num("9")) then
R.call(P["push_back"],v1138,"\\t")
else
R.call(P["push_back"],v1138,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1137,v1139,v1139))
end
v1139 = R.assign(v1139,R.bin("+",v1139,R.num("1")))
end
R.call(P["push_back"],v1138,"\"")
do return R.call(P["join"],v1138,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v946["lua_quote"] = v974
v975 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1142 = R.patternArg(A,K,0,"s")

do
local v1143 = R.num("1")
local v1144 = R.call(P["len"],v1142)
while (R.bin("<=",v1143,v1144) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1143),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1143),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1143),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1143),R.num("13")))) do
v1143 = R.assign(v1143,R.bin("+",v1143,R.num("1")))
end
while (R.bin(">=",v1144,v1143) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1144),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1144),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1144),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1142,v1144),R.num("13")))) do
v1144 = R.assign(v1144,R.bin("-",v1144,R.num("1")))
end
if R.bin("<",v1144,v1143) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1142,v1143,v1144) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v946["trim_text"] = v975
v976 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v1145 = R.patternArg(A,K,0,"raw")
local v1146 = R.patternArg(A,K,1,"open_at")
local v1147 = R.patternArg(A,K,2,"last")

do
local v1148 = R.num("1")
local v1149 = R.bin("+",v1146,R.num("1"))
local v1150 = R.num("0")
while R.bin("<=",v1149,v1147) do
local v1151 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1145,v1149)
if R.bin("!=",v1150,R.num("0")) then
if R.bin("==",v1151,R.num("92")) then
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("2")))
elseif R.bin("==",v1151,v1150) then
v1150 = R.assign(v1150,R.num("0"))
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("1")))
else
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("1")))
end
elseif (R.bin("==",v1151,R.num("34")) or R.bin("==",v1151,R.num("96"))) then
v1150 = R.assign(v1150,v1151)
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("1")))
elseif R.bin("==",v1151,R.num("123")) then
v1148 = R.assign(v1148,R.bin("+",v1148,R.num("1")))
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("1")))
elseif R.bin("==",v1151,R.num("125")) then
v1148 = R.assign(v1148,R.bin("-",v1148,R.num("1")))
if R.bin("==",v1148,R.num("0")) then
do return v1149 end
end
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("1")))
else
v1149 = R.assign(v1149,R.bin("+",v1149,R.num("1")))
end
end
R.call(v295["fail"],"unterminated string interpolation")
do return v1147 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v946["interpolation_end"] = v976
v977 = R.fn("normalize_triple_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v1152 = R.patternArg(A,K,0,"body")

do
local v1153 = false
local v1154 = R.num("1")
local v1155 = R.call(P["len"],v1152)
while R.bin("<=",v1154,v1155) do
local v1156 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1152,v1154)
if (R.bin("==",v1156,R.num("10")) or R.bin("==",v1156,R.num("13"))) then
v1153 = R.assign(v1153,true)
end
v1154 = R.assign(v1154,R.bin("+",v1154,R.num("1")))
end
local v1157 = R.list()
local v1158 = R.num("1")
local v1159 = R.num("1")
while true do
local v1160 = v1158
while (R.bin("<=",v1160,v1155) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1152,v1160),R.num("10"))) do
v1160 = R.assign(v1160,R.bin("+",v1160,R.num("1")))
end
local v1161 = R.bin("-",v1160,R.num("1"))
if (R.bin(">=",v1161,v1158) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1152,v1161),R.num("13"))) then
v1161 = R.assign(v1161,R.bin("-",v1161,R.num("1")))
end
local v1162 = v1158
if v1153 then
local v1163 = v1158
while (R.bin("<=",v1163,v1161) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1152,v1163),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1152,v1163),R.num("9")))) do
v1163 = R.assign(v1163,R.bin("+",v1163,R.num("1")))
end
if (R.bin("<=",v1163,v1161) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1152,v1163),R.num("124"))) then
v1162 = R.assign(v1162,R.bin("+",v1163,R.num("1")))
end
end
R.call(P["push_back"],v1157,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1152,v1162,v1161))
if R.bin(">",v1160,v1155) then
break
end
R.call(P["push_back"],v1157,"\n")
v1158 = R.assign(v1158,R.bin("+",v1160,R.num("1")))
end
do return R.call(P["join"],v1157,"") end

end
return R.None
end end
error("no matching clause for normalize_triple_content") end)
v946["normalize_triple_content"] = v977
v978 = R.fn("cg_string_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"content","ctx"},false,false) then
local v1164 = R.patternArg(A,K,0,"content")
local v1165 = R.patternArg(A,K,1,"ctx")

do
local v1166 = R.call(P["len"],v1164)
local v1167 = R.list()
local v1168 = R.list()
local v1169 = R.num("1")
while R.bin("<=",v1169,v1166) do
local v1170 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1164,v1169)
if R.bin("==",v1170,R.num("92")) then
if R.bin(">",R.bin("+",v1169,R.num("1")),v1166) then
R.call(v295["fail"],"unterminated string escape")
end
local v1171 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1164,R.bin("+",v1169,R.num("1")))
if R.bin("==",v1171,R.num("110")) then
R.call(P["push_back"],v1168,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v1171,R.num("116")) then
R.call(P["push_back"],v1168,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v1171,R.num("114")) then
R.call(P["push_back"],v1168,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v1171,R.num("92")) or R.bin("==",v1171,R.num("34"))) or R.bin("==",v1171,R.num("39"))) or R.bin("==",v1171,R.num("123"))) or R.bin("==",v1171,R.num("125"))) or R.bin("==",v1171,R.num("36"))) or R.bin("==",v1171,R.num("35"))) then
R.call(P["push_back"],v1168,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1171))
else
R.call(v295["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1164,v1169,R.bin("+",v1169,R.num("1")))))
end
v1169 = R.assign(v1169,R.bin("+",v1169,R.num("2")))
elseif (R.bin("==",v1170,R.num("123")) or (((R.bin("==",v1170,R.num("36")) or R.bin("==",v1170,R.num("35"))) and R.bin("<=",R.bin("+",v1169,R.num("1")),v1166)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1164,R.bin("+",v1169,R.num("1"))),R.num("123")))) then
local v1172 = v1169
if (R.bin("==",v1170,R.num("36")) or R.bin("==",v1170,R.num("35"))) then
v1172 = R.assign(v1172,R.bin("+",v1169,R.num("1")))
end
if R.bin(">",R.call(P["len"],v1168),R.num("0")) then
R.call(P["push_back"],v1167,R.call(v974,R.call(P["join"],v1168,"")))
v1168 = R.assign(v1168,R.list())
end
local v1173 = R.call(v976,v1164,v1172,v1166)
local v1174 = R.call(v975,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1164,R.bin("+",v1172,R.num("1")),R.bin("-",v1173,R.num("1"))))
if R.bin("==",v1174,"") then
R.call(v295["fail"],"empty string interpolation")
end
local v1175 = R.call(v676["lex"],v1174)
local v1176 = R.list(v1175,R.num("0"),false,R.list())
local v1177 = R.call(v295["parse_expr"],v1176)
R.call(P["push_back"],v1167,R.bin("+",R.bin("+","R.str(",R.call(v984,v1177,v1165)),")"))
v1169 = R.assign(v1169,R.bin("+",v1173,R.num("1")))
else
R.call(P["push_back"],v1168,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1164,v1169,v1169))
v1169 = R.assign(v1169,R.bin("+",v1169,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v1168),R.num("0")) then
R.call(P["push_back"],v1167,R.call(v974,R.call(P["join"],v1168,"")))
end
if R.bin("==",R.call(P["len"],v1167),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v1167),R.num("1")) then
do return R.get(v1167,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v1167," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string_content") end)
v946["cg_string_content"] = v978
v979 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v1178 = R.patternArg(A,K,0,"raw")
local v1179 = R.patternArg(A,K,1,"ctx")

do
if (R.bin(">=",R.call(P["len"],v1178),R.num("6")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1178,R.num("1"),R.num("3")),"\"\"\"")) then
local v1180 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1178,R.num("4"),R.bin("-",R.call(P["len"],v1178),R.num("3")))
do return R.call(v978,R.call(v977,v1180),v1179) end
end
do return R.call(v978,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1178,R.num("2"),R.bin("-",R.call(P["len"],v1178),R.num("1"))),v1179) end

end
return R.None
end end
error("no matching clause for cg_string") end)
v946["cg_string"] = v979
v980 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v1181 = R.patternArg(A,K,0,"level")

do
local v1182 = R.list()
local v1183 = R.num("0")
while R.bin("<",v1183,v1181) do
R.call(P["push_back"],v1182,"    ")
v1183 = R.assign(v1183,R.bin("+",v1183,R.num("1")))
end
do return R.call(P["join"],v1182,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v946["spaces"] = v980
v981 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v1184 = R.patternArg(A,K,0,"lines")
local v1185 = R.patternArg(A,K,1,"body")
local v1186 = R.patternArg(A,K,2,"level")
local v1187 = R.patternArg(A,K,3,"ctx")

do
local v1188 = R.num("0")
while R.bin("<",v1188,R.call(P["len"],v1185)) do
local v1189 = R.get(v1185,v1188)
if (R.bin("==",v1188,R.bin("-",R.call(P["len"],v1185),R.num("1"))) and R.bin("==",R.get(v1189,R.num("0")),"expr")) then
R.call(P["push_back"],v1184,R.bin("+",R.bin("+",R.bin("+",R.call(v980,v1186),"do return "),R.call(v984,R.get(v1189,R.num("1")),v1187))," end"))
else
R.call(v993,v1184,v1189,v1186,v1187)
end
v1188 = R.assign(v1188,R.bin("+",v1188,R.num("1")))
end
R.call(P["push_back"],v1184,R.bin("+",R.call(v980,v1186),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v946["cg_closure_body"] = v981
v982 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1190 = R.patternArg(A,K,0,"node")
local v1191 = R.patternArg(A,K,1,"ctx")

do
local v1192 = R.get(v1190,R.num("1"))
local v1193 = R.get(v1190,R.num("2"))
local v1194 = R.list()
local v1195 = R.list()
if R.bin(">",R.call(P["len"],v1190),R.num("3")) then
v1194 = R.assign(v1194,R.get(v1190,R.num("3")))
end
if R.bin(">",R.call(P["len"],v1190),R.num("4")) then
v1195 = R.assign(v1195,R.get(v1190,R.num("4")))
end
local v1196 = R.list()
for v1197 in R.iter(v1192) do
if true then
local v1198 = v1197

R.call(v953,v1198,v1196)
end end
if R.bin(">",R.call(P["len"],v1194),R.num("0")) then
R.call(v953,v1194,v1196)
end
if R.bin(">",R.call(P["len"],v1195),R.num("0")) then
R.call(v953,v1195,v1196)
end
R.call(v955,v1193,v1196)
local v1199 = R.call(v966,v1191,v1196)
R.set(v1199,R.num("7"),R.list())
R.set(v1199,R.num("8"),R.list())
local v1200 = R.list()
for v1201 in R.iter(v1192) do
if true then
local v1202 = v1201

R.call(P["push_back"],v1200,R.call(v1000,v1202))
end end
local v1203 = R.bin("+",R.bin("+","{",R.call(P["join"],v1200,", ")),"}")
local v1204 = R.list()
local v1205 = R.list()
local v1206 = R.list()
local v1207 = R.num("0")
while R.bin("<",v1207,R.call(P["len"],v1192)) do
local v1208 = R.call(v1000,R.get(v1192,v1207))
local v1209 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1207)),", "),v1208),")")
local v1210 = R.call(v1001,R.get(v1192,v1207),v1209,v1206,v1199)
if R.bin("!=",R.get(v1210,R.num("0")),"true") then
R.call(P["push_back"],v1204,R.get(v1210,R.num("0")))
end
for v1211 in R.iter(R.get(v1210,R.num("1"))) do
if true then
local v1212 = v1211

R.call(P["push_back"],v1205,v1212)
end end
v1207 = R.assign(v1207,R.bin("+",v1207,R.num("1")))
end
local v1213 = "false"
if R.bin(">",R.call(P["len"],v1194),R.num("0")) then
v1213 = R.assign(v1213,"true")
end
local v1214 = "false"
if R.bin(">",R.call(P["len"],v1195),R.num("0")) then
v1214 = R.assign(v1214,"true")
end
if R.bin(">",R.call(P["len"],v1194),R.num("0")) then
local v1215 = R.call(v1001,v1194,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1192))),")"),v1206,v1199)
if R.bin("!=",R.get(v1215,R.num("0")),"true") then
R.call(P["push_back"],v1204,R.get(v1215,R.num("0")))
end
for v1216 in R.iter(R.get(v1215,R.num("1"))) do
if true then
local v1217 = v1216

R.call(P["push_back"],v1205,v1217)
end end
end
if R.bin(">",R.call(P["len"],v1195),R.num("0")) then
local v1218 = R.call(v1001,v1195,R.bin("+",R.bin("+","R.patternKeys(K,",v1203),")"),v1206,v1199)
if R.bin("!=",R.get(v1218,R.num("0")),"true") then
R.call(P["push_back"],v1204,R.get(v1218,R.num("0")))
end
for v1219 in R.iter(R.get(v1218,R.num("1"))) do
if true then
local v1220 = v1219

R.call(P["push_back"],v1205,v1220)
end end
end
local v1221 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1203),","),v1213),","),v1214),")")
if R.bin(">",R.call(P["len"],v1204),R.num("0")) then
v1221 = R.assign(v1221,R.bin("+",R.bin("+",v1221," and "),R.call(P["join"],v1204," and ")))
end
local v1222 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v974,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v1222,"    local G={}")
R.call(P["push_back"],v1222,R.bin("+",R.bin("+","    if ",v1221)," then"))
for v1223 in R.iter(v1205) do
if true then
local v1224 = v1223

R.call(P["push_back"],v1222,R.bin("+","        ",v1224))
end end
R.call(v981,v1222,v1193,R.num("3"),v1199)
R.call(P["push_back"],v1222,"    end")
R.call(P["push_back"],v1222,R.bin("+",R.bin("+","    error(",R.call(v974,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v1222,"end)")
do return R.call(P["join"],v1222,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v946["cg_closure"] = v982
v983 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v1225 = R.patternArg(A,K,0,"args")
local v1226 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1225),R.num("0")) then
do return "" end
end
local v1227 = R.list()
for v1228 in R.iter(v1225) do
if true then
local v1229 = v1228

local v1230 = R.get(v1229,R.num("0"))
if R.bin("==",v1230,"spread") then
R.call(P["push_back"],v1227,R.bin("+",R.bin("+","R.spread(",R.call(v984,R.get(v1229,R.num("1")),v1226)),")"))
elseif R.bin("==",v1230,"kwspread") then
R.call(P["push_back"],v1227,R.bin("+",R.bin("+","R.kw(",R.call(v984,R.get(v1229,R.num("1")),v1226)),")"))
elseif R.bin("==",v1230,"named") then
R.call(P["push_back"],v1227,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.named(",R.call(v974,R.get(v1229,R.num("1")))),", "),R.call(v984,R.get(v1229,R.num("2")),v1226)),")"))
else
R.call(P["push_back"],v1227,R.call(v984,v1229,v1226))
end
end end
do return R.bin("+",", ",R.call(P["join"],v1227,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v946["cg_args"] = v983
v984 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1231 = R.patternArg(A,K,0,"node")
local v1232 = R.patternArg(A,K,1,"ctx")

do
local v1233 = R.get(v1231,R.num("0"))
if R.bin("==",v1233,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v974,R.get(v1231,R.num("1")))),")") end
end
if R.bin("==",v1233,"str") then
local v1234 = R.get(v1231,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1234,R.num("1"),R.num("1")),"`") then
local v1235 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1234,R.num("2"),R.bin("-",R.call(P["len"],v1234),R.num("1")))
do return R.call(v974,v1235) end
end
do return R.call(v979,v1234,v1232) end
end
if R.bin("==",v1233,"bool") then
do return R.get(v1231,R.num("1")) end
end
if R.bin("==",v1233,"none") then
do return "R.None" end
end
if R.bin("==",v1233,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v974,R.get(v1231,R.num("1")))),")") end
end
if R.bin("==",v1233,"var") then
local v1236 = R.get(v1231,R.num("1"))
if (R.bin(">",R.call(P["len"],v1232),R.num("5")) and R.call(v948,R.get(v1232,R.num("5")),v1236)) then
do return R.bin("+","v_",R.call(v959,v1236)) end
end
local v1237 = R.call(v961,v1232,v1236)
if R.bin("!=",v1237,"") then
do return v1237 end
end
local v1238 = R.call(v972,v1236,v1232)
if R.bin("!=",v1238,"") then
do return v1238 end
end
if R.call(v951,v1236,v1232) then
do return R.bin("+","simp_",v1236) end
end
if R.call(v949,v1236) then
do return R.call(v950,v1236) end
end
if R.call(v948,R.list("chan","channel","send","recv","receive","close","select","go"),v1236) then
R.call(v295["fail"],R.bin("+","old goroutine builtin removed: ",v1236))
end
do return R.bin("+","v_",R.call(v959,v1236)) end
end
if R.bin("==",v1233,"list") then
local v1239 = R.get(v1231,R.num("1"))
local v1240 = R.list()
for v1241 in R.iter(v1239) do
if true then
local v1242 = v1241

R.call(P["push_back"],v1240,R.call(v984,v1242,v1232))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v1240,", ")),")") end
end
if R.bin("==",v1233,"tuple") then
local v1243 = R.get(v1231,R.num("1"))
local v1244 = R.list()
for v1245 in R.iter(v1243) do
if true then
local v1246 = v1245

R.call(P["push_back"],v1244,R.call(v984,v1246,v1232))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1244,", ")),")") end
end
if R.bin("==",v1233,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v984,R.get(v1231,R.num("1")),v1232)),")") end
end
if R.bin("==",v1233,"tag") then
do return R.bin("+",R.bin("+",R.bin("+","R.tag(",R.call(v974,R.get(v1231,R.num("1")))),R.call(v983,R.get(v1231,R.num("2")),v1232)),")") end
end
if R.bin("==",v1233,"handle") then
do return R.call(v991,v1231,v1232) end
end
if R.bin("==",v1233,"spawn") then
local v1247 = R.get(v1231,R.num("1"))
local v1248 = R.get(v1231,R.num("2"))
local v1249 = ""
local v1250 = ""
if R.bin("==",R.get(v1247,R.num("0")),"call") then
v1249 = R.assign(v1249,R.call(v984,R.get(v1247,R.num("1")),v1232))
v1250 = R.assign(v1250,R.call(v983,R.get(v1247,R.num("2")),v1232))
else
v1249 = R.assign(v1249,R.call(v984,v1247,v1232))
end
if R.bin("!=",v1248,"") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.actor_spawn_named(",v1249),", "),R.call(v974,v1248)),v1250),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.actor_spawn(",v1249),v1250),")") end
end
if R.bin("==",v1233,"decorate") then
local v1251 = R.call(v984,R.get(v1231,R.num("2")),v1232)
local v1252 = R.get(v1231,R.num("1"))
local v1253 = R.bin("-",R.call(P["len"],v1252),R.num("1"))
while R.bin(">=",v1253,R.num("0")) do
v1251 = R.assign(v1251,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v984,R.get(v1252,v1253),v1232)),", "),v1251),")"))
v1253 = R.assign(v1253,R.bin("-",v1253,R.num("1")))
end
do return v1251 end
end
if R.bin("==",v1233,"field") then
local v1254 = R.get(v1231,R.num("1"))
if (R.bin("==",R.get(v1254,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1232),R.num("5")) and R.call(v948,R.get(v1232,R.num("5")),R.get(v1254,R.num("1")))))) then
local v1255 = R.call(v973,R.get(v1254,R.num("1")),R.get(v1231,R.num("2")),v1232)
if R.bin("!=",v1255,"") then
do return v1255 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v984,R.get(v1231,R.num("1")),v1232)),", "),R.call(v974,R.get(v1231,R.num("2")))),")") end
end
if R.bin("==",v1233,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v984,R.get(v1231,R.num("1")),v1232)),", "),R.call(v984,R.get(v1231,R.num("2")),v1232)),")") end
end
if R.bin("==",v1233,"call") then
local v1256 = R.get(v1231,R.num("1"))
if R.bin("==",R.get(v1256,R.num("0")),"field") then
local v1257 = R.get(v1256,R.num("1"))
local v1258 = R.get(v1256,R.num("2"))
if (R.bin("==",R.get(v1257,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1232),R.num("5")) and R.call(v948,R.get(v1232,R.num("5")),R.get(v1257,R.num("1")))))) then
local v1259 = R.call(v973,R.get(v1257,R.num("1")),v1258,v1232)
if R.bin("!=",v1259,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v1259),R.call(v983,R.get(v1231,R.num("2")),v1232)),")") end
end
end
local v1260 = R.bin("+","v_",R.call(v959,v1258))
if (R.bin(">",R.call(P["len"],v1232),R.num("5")) and R.call(v948,R.get(v1232,R.num("5")),v1258)) then
v1260 = R.assign(v1260,R.bin("+","v_",R.call(v959,v1258)))
else
local v1261 = R.call(v961,v1232,v1258)
if R.bin("!=",v1261,"") then
v1260 = R.assign(v1260,v1261)
else
local v1262 = R.call(v972,v1258,v1232)
if R.bin("!=",v1262,"") then
v1260 = R.assign(v1260,v1262)
elseif R.call(v951,v1258,v1232) then
v1260 = R.assign(v1260,R.bin("+","simp_",v1258))
elseif R.call(v949,v1258) then
v1260 = R.assign(v1260,R.call(v950,v1258))
end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v984,v1257,v1232)),", "),R.call(v974,v1258)),", "),v1260),R.call(v983,R.get(v1231,R.num("2")),v1232)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v984,v1256,v1232)),R.call(v983,R.get(v1231,R.num("2")),v1232)),")") end
end
if R.bin("==",v1233,"closure") then
do return R.call(v982,v1231,v1232) end
end
if R.bin("==",v1233,"maplit") then
local v1263 = R.get(v1231,R.num("1"))
local v1264 = R.get(v1231,R.num("2"))
local v1265 = R.get(v1231,R.num("3"))
local v1266 = R.list()
local v1267 = R.num("0")
while R.bin("<",v1267,R.call(P["len"],v1264)) do
R.call(P["push_back"],v1266,R.call(v984,R.get(v1264,v1267),v1232))
R.call(P["push_back"],v1266,R.call(v984,R.get(v1265,v1267),v1232))
v1267 = R.assign(v1267,R.bin("+",v1267,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v974,v1263)),",{"),R.call(P["join"],v1266,",")),"})") end
end
if R.bin("==",v1233,"ifexpr") then
do return R.call(v995,v1231,v1232) end
end
if R.bin("==",v1233,"matchexpr") then
do return R.call(v996,v1231,v1232) end
end
if R.bin("==",v1233,"loopexpr") then
do return R.call(v997,v1231,v1232) end
end
if R.bin("==",v1233,"unary") then
local v1268 = R.get(v1231,R.num("1"))
local v1269 = R.call(v984,R.get(v1231,R.num("2")),v1232)
if (R.bin("==",v1268,"not") or R.bin("==",v1268,"!")) then
do return R.bin("+",R.bin("+","(not ",v1269),")") end
end
if R.bin("==",v1268,"-") then
do return R.bin("+",R.bin("+","R.neg(",v1269),")") end
end
do return v1269 end
end
if R.bin("==",v1233,"binary") then
local v1270 = R.get(v1231,R.num("1"))
local v1271 = R.call(v984,R.get(v1231,R.num("2")),v1232)
local v1272 = R.call(v984,R.get(v1231,R.num("3")),v1232)
if (R.bin("==",v1270,"and") or R.bin("==",v1270,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1271)," and "),v1272),")") end
end
if (R.bin("==",v1270,"or") or R.bin("==",v1270,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1271)," or "),v1272),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v974,v1270)),", "),v1271),", "),v1272),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v946["cg_expr"] = v984
v985 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1273 = R.patternArg(A,K,0,"lines")
local v1274 = R.patternArg(A,K,1,"stmts")
local v1275 = R.patternArg(A,K,2,"level")
local v1276 = R.patternArg(A,K,3,"ctx")

do
for v1277 in R.iter(v1274) do
if true then
local v1278 = v1277

R.call(v993,v1273,v1278,v1275,v1276)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v946["cg_body"] = v985
v986 = R.fn("cg_target_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1279 = R.patternArg(A,K,0,"node")
local v1280 = R.patternArg(A,K,1,"ctx")

do
local v1281 = R.get(v1279,R.num("0"))
if R.bin("==",v1281,"var") then
do return R.call(v984,v1279,v1280) end
end
if R.bin("==",v1281,"field") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v986,R.get(v1279,R.num("1")),v1280)),", R.atom("),R.call(v974,R.get(v1279,R.num("2")))),"))") end
end
if R.bin("==",v1281,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v986,R.get(v1279,R.num("1")),v1280)),", "),R.call(v984,R.get(v1279,R.num("2")),v1280)),")") end
end
R.call(v295["fail"],"unsupported assignment target")
do return "nil" end

end
return R.None
end end
error("no matching clause for cg_target_get") end)
v946["cg_target_get"] = v986
v987 = R.fn("actor_param_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","ctx"},false,false) then
local v1282 = R.patternArg(A,K,0,"params")
local v1283 = R.patternArg(A,K,1,"ctx")

do
local v1284 = R.list()
for v1285 in R.iter(v1282) do
if true then
local v1286 = v1285

R.call(v953,v1286,v1284)
end end
local v1287 = R.call(v966,v1283,v1284)
local v1288 = R.list()
for v1289 in R.iter(v1282) do
if true then
local v1290 = v1289

R.call(P["push_back"],v1288,R.call(v1000,v1290))
end end
local v1291 = R.bin("+",R.bin("+","{",R.call(P["join"],v1288,", ")),"}")
local v1292 = R.list(R.bin("+",R.bin("+","R.patternArgs(A,K,",v1291),",false,false)"))
local v1293 = R.list()
local v1294 = R.list()
local v1295 = R.num("0")
while R.bin("<",v1295,R.call(P["len"],v1282)) do
local v1296 = R.call(v1000,R.get(v1282,v1295))
local v1297 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1295)),", "),v1296),")")
local v1298 = R.call(v1001,R.get(v1282,v1295),v1297,v1294,v1287)
if R.bin("!=",R.get(v1298,R.num("0")),"true") then
R.call(P["push_back"],v1292,R.get(v1298,R.num("0")))
end
for v1299 in R.iter(R.get(v1298,R.num("1"))) do
if true then
local v1300 = v1299

R.call(P["push_back"],v1293,v1300)
end end
v1295 = R.assign(v1295,R.bin("+",v1295,R.num("1")))
end
do return R.list(R.call(P["join"],v1292," and "),v1293,v1287) end

end
return R.None
end end
error("no matching clause for actor_param_code") end)
v946["actor_param_code"] = v987
v988 = R.fn("cg_actor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx","target"},false,false) then
local v1301 = R.patternArg(A,K,0,"lines")
local v1302 = R.patternArg(A,K,1,"node")
local v1303 = R.patternArg(A,K,2,"level")
local v1304 = R.patternArg(A,K,3,"ctx")
local v1305 = R.patternArg(A,K,4,"target")

do
local v1306 = R.get(v1302,R.num("1"))
local v1307 = R.get(v1302,R.num("2"))
local v1308 = R.get(v1302,R.num("3"))
local v1309 = R.get(v1302,R.num("4"))
local v1310 = R.call(v980,v1303)
local v1311 = R.call(v980,R.bin("+",v1303,R.num("1")))
local v1312 = R.call(v980,R.bin("+",v1303,R.num("2")))
local v1313 = R.call(v980,R.bin("+",v1303,R.num("3")))
local v1314 = R.call(v987,v1307,v1304)
local v1315 = R.get(v1314,R.num("0"))
local v1316 = R.get(v1314,R.num("1"))
local v1317 = R.get(v1314,R.num("2"))
R.call(P["push_back"],v1301,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1310,v1305)," = R.actor_def("),R.call(v974,v1306)),", R.fn("),R.call(v974,R.bin("+",v1306,".init"))),", function(...)"))
R.call(P["push_back"],v1301,R.bin("+",v1311,"local A,K=R.args(...)"))
R.call(P["push_back"],v1301,R.bin("+",v1311,"do local G={}"))
R.call(P["push_back"],v1301,R.bin("+",R.bin("+",R.bin("+",v1311,"if "),v1315)," then"))
for v1318 in R.iter(v1316) do
if true then
local v1319 = v1318

R.call(P["push_back"],v1301,R.bin("+",v1312,v1319))
end end
R.call(P["push_back"],v1301,R.bin("+",v1312,"local _state = R.map(\"\",{})"))
for v1320 in R.iter(v1308) do
if true then
local v1321 = v1320

local v1322 = R.get(v1321,R.num("0"))
local v1323 = R.get(v1321,R.num("1"))
local v1324 = R.call(v984,R.get(v1321,R.num("2")),v1317)
if R.bin(">",R.call(P["len"],v1323),R.num("0")) then
local v1325 = R.call(v812["type_encode"],v1323,R.call(v958,v1317,R.num("9")),R.call(v958,v1317,R.num("7")))
local v1326 = R.call(v812["type_display"],v1323,R.call(v958,v1317,R.num("9")),R.call(v958,v1317,R.num("7")))
v1324 = R.assign(v1324,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1324),", "),R.call(v974,v1325)),", nil, "),R.call(v974,v1326)),")"))
end
R.call(P["push_back"],v1301,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1312,"R.set(_state, R.atom("),R.call(v974,v1322)),"), "),v1324),")"))
R.call(v962,v1317,v1322,R.call(v968,v1322))
end end
R.call(P["push_back"],v1301,R.bin("+",v1312,"return _state"))
R.call(P["push_back"],v1301,R.bin("+",v1311,"end"))
R.call(P["push_back"],v1301,R.bin("+",v1311,"end"))
R.call(P["push_back"],v1301,R.bin("+",R.bin("+",R.bin("+",v1311,"error("),R.call(v974,R.bin("+","no matching actor constructor for ",v1306))),")"))
R.call(P["push_back"],v1301,R.bin("+",R.bin("+",R.bin("+",v1310,"end), R.fn("),R.call(v974,R.bin("+",v1306,".handler"))),", function(_state, _msg)"))
local v1327 = R.call(v970,v1308)
local v1328 = R.list()
for v1329 in R.iter(v1309) do
if true then
local v1330 = v1329

R.call(v953,R.get(v1330,R.num("0")),v1328)
if R.bin(">",R.call(P["len"],R.get(v1330,R.num("1"))),R.num("0")) then
R.call(v954,R.get(R.get(v1330,R.num("1")),R.num("0")),v1328)
end
R.call(v956,R.get(v1330,R.num("2")),v1327,v1328)
end end
local v1331 = R.call(v966,v1304,v1328)
R.set(v1331,R.num("16"),v1327)
for v1332 in R.iter(v1327) do
if true then
local v1333 = v1332

R.call(v962,v1331,v1333,R.call(v968,v1333))
end end
for v1334 in R.iter(v1309) do
if true then
local v1335 = v1334

local v1336 = R.get(v1335,R.num("0"))
local v1337 = R.get(v1335,R.num("1"))
local v1338 = R.get(v1335,R.num("2"))
local v1339 = R.list()
local v1340 = R.call(v1001,v1336,"_msg",v1339,v1331)
R.call(P["push_back"],v1301,R.bin("+",v1311,"do local G={}"))
R.call(P["push_back"],v1301,R.bin("+",R.bin("+",R.bin("+",v1311,"if "),R.get(v1340,R.num("0")))," then"))
for v1341 in R.iter(R.get(v1340,R.num("1"))) do
if true then
local v1342 = v1341

R.call(P["push_back"],v1301,R.bin("+",v1312,v1342))
end end
if R.bin(">",R.call(P["len"],v1337),R.num("0")) then
R.call(P["push_back"],v1301,R.bin("+",R.bin("+",R.bin("+",v1312,"if "),R.call(v984,R.get(v1337,R.num("0")),v1331))," then"))
R.call(v985,v1301,v1338,R.bin("+",v1303,R.num("3")),v1331)
R.call(P["push_back"],v1301,R.bin("+",v1313,"do return R.None end"))
R.call(P["push_back"],v1301,R.bin("+",v1312,"end"))
else
R.call(v985,v1301,v1338,R.bin("+",v1303,R.num("2")),v1331)
R.call(P["push_back"],v1301,R.bin("+",v1312,"do return R.None end"))
end
R.call(P["push_back"],v1301,R.bin("+",v1311,"end"))
R.call(P["push_back"],v1301,R.bin("+",v1311,"end"))
end end
R.call(P["push_back"],v1301,R.bin("+",R.bin("+",R.bin("+",v1311,"error("),R.call(v974,R.bin("+",R.bin("+","unhandled actor message for ",v1306),": ")))," .. R.str(_msg))"))
R.call(P["push_back"],v1301,R.bin("+",v1310,"end))"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_actor") end)
v946["cg_actor"] = v988
v989 = R.fn("cg_clause_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","ctx"},false,false) then
local v1343 = R.patternArg(A,K,0,"params")
local v1344 = R.patternArg(A,K,1,"ctx")

do
local v1345 = R.list()
for v1346 in R.iter(v1343) do
if true then
local v1347 = v1346

R.call(P["push_back"],v1345,R.call(v1000,v1347))
end end
local v1348 = R.bin("+",R.bin("+","{",R.call(P["join"],v1345,", ")),"}")
local v1349 = R.list(R.bin("+",R.bin("+","R.patternArgs(A,K,",v1348),",false,false)"))
local v1350 = R.list()
local v1351 = R.list()
local v1352 = R.num("0")
while R.bin("<",v1352,R.call(P["len"],v1343)) do
local v1353 = R.call(v1000,R.get(v1343,v1352))
local v1354 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1352)),", "),v1353),")")
local v1355 = R.call(v1001,R.get(v1343,v1352),v1354,v1351,v1344)
if R.bin("!=",R.get(v1355,R.num("0")),"true") then
R.call(P["push_back"],v1349,R.get(v1355,R.num("0")))
end
for v1356 in R.iter(R.get(v1355,R.num("1"))) do
if true then
local v1357 = v1356

R.call(P["push_back"],v1350,v1357)
end end
v1352 = R.assign(v1352,R.bin("+",v1352,R.num("1")))
end
do return R.list(R.call(P["join"],v1349," and "),v1350) end

end
return R.None
end end
error("no matching clause for cg_clause_params") end)
v946["cg_clause_params"] = v989
v990 = R.fn("cg_handler_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"effect","clause","ctx"},false,false) then
local v1358 = R.patternArg(A,K,0,"effect")
local v1359 = R.patternArg(A,K,1,"clause")
local v1360 = R.patternArg(A,K,2,"ctx")

do
local v1361 = R.get(v1359,R.num("0"))
local v1362 = R.get(v1359,R.num("1"))
local v1363 = R.get(v1359,R.num("2"))
local v1364 = R.get(v1359,R.num("3"))
local v1365 = R.call(v958,v1360,R.num("16"))
local v1366 = R.list()
for v1367 in R.iter(v1362) do
if true then
local v1368 = v1367

R.call(v953,v1368,v1366)
end end
if R.bin(">",R.call(P["len"],v1363),R.num("0")) then
R.call(v954,R.get(v1363,R.num("0")),v1366)
end
R.call(v956,v1364,v1365,v1366)
local v1369 = R.call(v966,v1360,v1366)
local v1370 = R.call(v989,v1362,v1369)
local v1371 = R.get(v1370,R.num("0"))
local v1372 = R.get(v1370,R.num("1"))
local v1373 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v974,R.bin("+",R.bin("+",v1358,"."),v1361))),",function(_args,_k) local A,K=_args,_k"))
R.call(P["push_back"],v1373,"    do local G={}")
R.call(P["push_back"],v1373,R.bin("+",R.bin("+","    if ",v1371)," then"))
for v1374 in R.iter(v1372) do
if true then
local v1375 = v1374

R.call(P["push_back"],v1373,R.bin("+","        ",v1375))
end end
if R.bin(">",R.call(P["len"],v1363),R.num("0")) then
R.call(P["push_back"],v1373,R.bin("+",R.bin("+","        if ",R.call(v984,R.get(v1363,R.num("0")),v1369))," then"))
R.call(v994,v1373,v1364,R.num("3"),v1369)
R.call(P["push_back"],v1373,"        end")
else
R.call(v994,v1373,v1364,R.num("2"),v1369)
end
R.call(P["push_back"],v1373,"    end")
R.call(P["push_back"],v1373,"    end")
R.call(P["push_back"],v1373,R.bin("+",R.bin("+","    error(",R.call(v974,R.bin("+",R.bin("+",R.bin("+","no matching handler clause for ",v1358),"."),v1361))),")"))
R.call(P["push_back"],v1373,"end)")
do return R.call(P["join"],v1373,"\n") end

end
return R.None
end end
error("no matching clause for cg_handler_clause") end)
v946["cg_handler_clause"] = v990
v991 = R.fn("cg_handle_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1376 = R.patternArg(A,K,0,"node")
local v1377 = R.patternArg(A,K,1,"ctx")

do
local v1378 = R.get(v1376,R.num("1"))
local v1379 = R.get(v1376,R.num("2"))
local v1380 = R.get(v1376,R.num("3"))
local v1381 = R.list()
for v1382 in R.iter(v1379) do
if true then
local v1383 = v1382

R.call(P["push_back"],v1381,R.bin("+",R.bin("+",R.bin("+","[",R.call(v974,R.get(v1383,R.num("0")))),"]="),R.call(v990,v1378,v1383,v1377)))
end end
local v1384 = R.bin("+",R.bin("+","{",R.call(P["join"],v1381,",")),"}")
local v1385 = R.call(v958,v1377,R.num("16"))
local v1386 = R.list()
R.call(v956,v1380,v1385,v1386)
local v1387 = R.call(v966,v1377,v1386)
local v1388 = R.list()
R.call(v994,v1388,v1380,R.num("1"),v1387)
local v1389 = R.bin("+",R.bin("+","function()\n",R.call(P["join"],v1388,"\n")),"\nend")
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.handle(",R.call(v974,v1378)),", "),v1384),", "),v1389),")") end

end
return R.None
end end
error("no matching clause for cg_handle_expr") end)
v946["cg_handle_expr"] = v991
v992 = R.fn("cg_effect_decl",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1390 = R.patternArg(A,K,0,"lines")
local v1391 = R.patternArg(A,K,1,"node")
local v1392 = R.patternArg(A,K,2,"level")
local v1393 = R.patternArg(A,K,3,"ctx")

do
local v1394 = R.get(v1391,R.num("1"))
local v1395 = R.get(v1391,R.num("2"))
local v1396 = R.call(v965,v1393,"effect")
R.call(v962,v1393,v1394,v1396)
local v1397 = R.list()
for v1398 in R.iter(v1395) do
if true then
local v1399 = v1398

local v1400 = R.get(v1399,R.num("0"))
R.call(v962,v1393,v1400,R.bin("+",R.bin("+",R.bin("+",v1396,"["),R.call(v974,v1400)),"]"))
R.call(P["push_back"],v1397,R.call(v974,v1400))
end end
R.call(P["push_back"],v1390,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.call(v980,v1392),"local "),v1396)," = R.effect_group("),R.call(v974,v1394)),",{"),R.call(P["join"],v1397,",")),"})"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_effect_decl") end)
v946["cg_effect_decl"] = v992
v993 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1401 = R.patternArg(A,K,0,"lines")
local v1402 = R.patternArg(A,K,1,"node")
local v1403 = R.patternArg(A,K,2,"level")
local v1404 = R.patternArg(A,K,3,"ctx")

do
local v1405 = R.call(v980,v1403)
local v1406 = R.get(v1402,R.num("0"))
if R.bin("==",v1406,"decl") then
if R.bin("==",v1403,R.num("0")) then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"v_"),R.call(v959,R.get(v1402,R.num("1"))))," = "),R.call(v984,R.get(v1402,R.num("2")),v1404)))
else
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"local v_"),R.call(v959,R.get(v1402,R.num("1"))))," = "),R.call(v984,R.get(v1402,R.num("2")),v1404)))
end
elseif R.bin("==",v1406,"decl_typed") then
local v1407 = R.call(v812["type_encode"],R.get(v1402,R.num("2")),R.call(v958,v1404,R.num("9")),R.call(v958,v1404,R.num("7")))
local v1408 = R.call(v812["type_display"],R.get(v1402,R.num("2")),R.call(v958,v1404,R.num("9")),R.call(v958,v1404,R.num("7")))
local v1409 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v984,R.get(v1402,R.num("3")),v1404)),","),R.call(v974,v1407)),",nil,"),R.call(v974,v1408)),")")
if R.bin("==",v1403,R.num("0")) then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"v_"),R.call(v959,R.get(v1402,R.num("1"))))," = "),v1409))
else
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"local v_"),R.call(v959,R.get(v1402,R.num("1"))))," = "),v1409))
end
elseif R.bin("==",v1406,"destructure") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",v1405,"local _destructure = "),R.call(v984,R.get(v1402,R.num("2")),v1404)))
local v1410 = R.list()
local v1411 = R.call(v1001,R.get(v1402,R.num("1")),"_destructure",v1410,v1404)
if R.bin("!=",R.get(v1411,R.num("0")),"true") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"if not ("),R.get(v1411,R.num("0"))),") then error("),R.call(v974,"pattern match failed")),") end"))
end
for v1412 in R.iter(R.get(v1411,R.num("1"))) do
if true then
local v1413 = v1412

R.call(P["push_back"],v1401,R.bin("+",v1405,v1413))
end end
elseif R.bin("==",v1406,"labeled") then
R.call(P["push_back"],v1401,R.bin("+",v1405,"do"))
R.call(P["push_back"],v1401,R.bin("+",v1405,"    local unused = (function()"))
local v1414 = R.call(v967,v1404,R.get(v1402,R.num("1")))
R.call(v985,v1401,R.get(v1402,R.num("2")),R.bin("+",v1403,R.num("2")),v1414)
R.call(P["push_back"],v1401,R.bin("+",v1405,"    end)()"))
R.call(P["push_back"],v1401,R.bin("+",v1405,"end"))
elseif R.bin("==",v1406,"break_label") then
if R.call(v971,v1404,R.get(v1402,R.num("1"))) then
R.call(P["push_back"],v1401,R.bin("+",v1405,"do return end"))
else
R.call(v295["fail"],R.bin("+","unknown break label ",R.get(v1402,R.num("1"))))
end
elseif R.bin("==",v1406,"assign") then
local v1415 = R.get(v1402,R.num("1"))
if R.bin("==",R.get(v1415,R.num("0")),"var") then
local v1416 = R.get(v1415,R.num("1"))
if ((not (R.bin(">",R.call(P["len"],v1404),R.num("5")) and R.call(v948,R.get(v1404,R.num("5")),v1416))) and R.call(v969,v1404,v1416)) then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"R.set(_state, R.atom("),R.call(v974,v1416)),"), "),R.call(v984,R.get(v1402,R.num("2")),v1404)),")"))
else
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"v_"),R.call(v959,v1416))," = "),R.call(v984,R.get(v1402,R.num("2")),v1404)))
end
elseif R.bin("==",R.get(v1415,R.num("0")),"index") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"R.set("),R.call(v986,R.get(v1415,R.num("1")),v1404)),", "),R.call(v984,R.get(v1415,R.num("2")),v1404)),", "),R.call(v984,R.get(v1402,R.num("2")),v1404)),")"))
elseif R.bin("==",R.get(v1415,R.num("0")),"field") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"R.set("),R.call(v986,R.get(v1415,R.num("1")),v1404)),", R.atom("),R.call(v974,R.get(v1415,R.num("2")))),"), "),R.call(v984,R.get(v1402,R.num("2")),v1404)),")"))
else
R.call(v295["fail"],"unsupported assignment target")
end
elseif R.bin("==",v1406,"expr") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"do local unused = "),R.call(v984,R.get(v1402,R.num("1")),v1404))," end"))
elseif R.bin("==",v1406,"return") then
local v1417 = R.call(v984,R.get(v1402,R.num("1")),v1404)
if R.bin(">",R.call(P["len"],R.call(v958,v1404,R.num("8"))),R.num("0")) then
local v1418 = R.call(v812["type_encode"],R.get(v1404,R.num("8")),R.call(v958,v1404,R.num("9")),R.call(v958,v1404,R.num("7")))
local v1419 = R.call(v812["type_display"],R.get(v1404,R.num("8")),R.call(v958,v1404,R.num("9")),R.call(v958,v1404,R.num("7")))
v1417 = R.assign(v1417,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1417),","),R.call(v974,v1418)),",G,"),R.call(v974,v1419)),")"))
end
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"do return "),v1417)," end"))
elseif R.bin("==",v1406,"break") then
R.call(P["push_back"],v1401,R.bin("+",v1405,"do break end"))
elseif R.bin("==",v1406,"break_value") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"do _result = "),R.call(v984,R.get(v1402,R.num("1")),v1404)),"; break end"))
elseif R.bin("==",v1406,"send") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1405,"R.actor_send("),R.call(v984,R.get(v1402,R.num("1")),v1404)),", "),R.call(v984,R.get(v1402,R.num("2")),v1404)),")"))
elseif R.bin("==",v1406,"yield") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"emitValue("),R.call(v984,R.get(v1402,R.num("1")),v1404)),")"))
elseif R.bin("==",v1406,"effect") then
R.call(v992,v1401,v1402,v1403,v1404)
elseif R.bin("==",v1406,"if") then
local v1420 = R.get(v1402,R.num("1"))
local v1421 = R.get(v1402,R.num("2"))
local v1422 = true
for v1423 in R.iter(v1420) do
if true then
local v1424 = v1423

if v1422 then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"if "),R.call(v984,R.get(v1424,R.num("0")),v1404))," then"))
v1422 = R.assign(v1422,false)
else
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"elseif "),R.call(v984,R.get(v1424,R.num("0")),v1404))," then"))
end
R.call(v985,v1401,R.get(v1424,R.num("1")),R.bin("+",v1403,R.num("1")),v1404)
end end
if R.bin(">",R.call(P["len"],v1421),R.num("0")) then
R.call(P["push_back"],v1401,R.bin("+",v1405,"else"))
R.call(v985,v1401,v1421,R.bin("+",v1403,R.num("1")),v1404)
end
R.call(P["push_back"],v1401,R.bin("+",v1405,"end"))
elseif R.bin("==",v1406,"while") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"while "),R.call(v984,R.get(v1402,R.num("1")),v1404))," do"))
R.call(v985,v1401,R.get(v1402,R.num("2")),R.bin("+",v1403,R.num("1")),v1404)
R.call(P["push_back"],v1401,R.bin("+",v1405,"end"))
elseif R.bin("==",v1406,"for") then
local v1425 = R.call(v984,R.get(v1402,R.num("2")),v1404)
if (R.bin(">",R.call(P["len"],v1402),R.num("4")) and R.get(v1402,R.num("4"))) then
v1425 = R.assign(v1425,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1425),")"))
end
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"for _item in R.iter("),v1425),") do"))
local v1426 = R.list()
local v1427 = R.call(v1001,R.get(v1402,R.num("1")),"_item",v1426,v1404)
if R.bin("!=",R.get(v1427,R.num("0")),"true") then
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"    if "),R.get(v1427,R.num("0")))," then"))
for v1428 in R.iter(R.get(v1427,R.num("1"))) do
if true then
local v1429 = v1428

R.call(P["push_back"],v1401,R.bin("+",R.bin("+",v1405,"        "),v1429))
end end
R.call(v985,v1401,R.get(v1402,R.num("3")),R.bin("+",v1403,R.num("2")),v1404)
R.call(P["push_back"],v1401,R.bin("+",v1405,"    end"))
else
for v1430 in R.iter(R.get(v1427,R.num("1"))) do
if true then
local v1431 = v1430

R.call(P["push_back"],v1401,R.bin("+",R.bin("+",v1405,"    "),v1431))
end end
R.call(v985,v1401,R.get(v1402,R.num("3")),R.bin("+",v1403,R.num("1")),v1404)
end
R.call(P["push_back"],v1401,R.bin("+",v1405,"end"))
elseif (R.bin("==",v1406,"fun") or R.bin("==",v1406,"op")) then
if R.bin("==",R.get(v1402,R.num("0")),"fun") then
local v1432 = R.bin("+","v_",R.call(v959,R.get(v1402,R.num("1"))))
R.call(v952,R.get(v1404,R.num("5")),R.get(v1402,R.num("1")))
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",v1405,"local "),v1432))
R.call(v1009,v1401,v1402,v1432,v1404)
end
elseif R.bin("==",v1406,"mod") then
local v1433 = R.call(v963,v1404,R.get(v1402,R.num("1")))
if R.bin("==",v1433,"") then
v1433 = R.assign(v1433,R.call(v965,v1404,"mod"))
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",v1405,"local "),v1433))
end
R.call(v962,v1404,R.get(v1402,R.num("1")),v1433)
R.call(P["push_back"],v1401,R.bin("+",v1405,"do"))
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",R.bin("+",v1405,"    "),v1433)," = {__module=true}"))
local v1434 = R.list()
R.call(v955,R.get(v1402,R.num("2")),v1434)
local v1435 = R.call(v966,v1404,v1434)
R.set(v1435,R.num("12"),R.list())
R.call(v1008,v1401,v1433,R.get(v1402,R.num("2")),R.bin("+",v1403,R.num("1")),v1435)
R.call(P["push_back"],v1401,R.bin("+",v1405,"end"))
elseif R.bin("==",v1406,"actor") then
local v1436 = R.bin("+","v_",R.call(v959,R.get(v1402,R.num("1"))))
R.call(v952,R.get(v1404,R.num("5")),R.get(v1402,R.num("1")))
R.call(P["push_back"],v1401,R.bin("+",R.bin("+",v1405,"local "),v1436))
R.call(v988,v1401,v1402,v1403,v1404,v1436)
elseif R.bin("==",v1406,"use") then
R.call(v1007,R.get(v1402,R.num("1")),v1404)
elseif R.bin("==",v1406,"use_legacy") then
do return R["None"] end
elseif R.bin("==",v1406,"typedef") then
do return R["None"] end
else
R.call(v295["fail"],R.bin("+","unsupported statement ",v1406))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v946["cg_stmt"] = v993
v994 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1437 = R.patternArg(A,K,0,"lines")
local v1438 = R.patternArg(A,K,1,"stmts")
local v1439 = R.patternArg(A,K,2,"level")
local v1440 = R.patternArg(A,K,3,"ctx")

do
local v1441 = R.num("0")
while R.bin("<",v1441,R.call(P["len"],v1438)) do
if (R.bin("==",v1441,R.bin("-",R.call(P["len"],v1438),R.num("1"))) and R.bin("==",R.get(R.get(v1438,v1441),R.num("0")),"expr")) then
R.call(P["push_back"],v1437,R.bin("+",R.bin("+",R.bin("+",R.call(v980,v1439),"do return "),R.call(v984,R.get(R.get(v1438,v1441),R.num("1")),v1440))," end"))
else
R.call(v993,v1437,R.get(v1438,v1441),v1439,v1440)
end
v1441 = R.assign(v1441,R.bin("+",v1441,R.num("1")))
end
R.call(P["push_back"],v1437,R.bin("+",R.call(v980,v1439),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v946["cg_branch_body"] = v994
v995 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1442 = R.patternArg(A,K,0,"node")
local v1443 = R.patternArg(A,K,1,"ctx")

do
local v1444 = R.list("(function()")
local v1445 = R.get(v1442,R.num("1"))
local v1446 = R.get(v1442,R.num("2"))
local v1447 = true
for v1448 in R.iter(v1445) do
if true then
local v1449 = v1448

if v1447 then
R.call(P["push_back"],v1444,R.bin("+",R.bin("+","    if ",R.call(v984,R.get(v1449,R.num("0")),v1443))," then"))
v1447 = R.assign(v1447,false)
else
R.call(P["push_back"],v1444,R.bin("+",R.bin("+","    elseif ",R.call(v984,R.get(v1449,R.num("0")),v1443))," then"))
end
R.call(v994,v1444,R.get(v1449,R.num("1")),R.num("2"),v1443)
end end
if R.bin(">",R.call(P["len"],v1446),R.num("0")) then
R.call(P["push_back"],v1444,"    else")
R.call(v994,v1444,v1446,R.num("2"),v1443)
end
R.call(P["push_back"],v1444,"    end")
R.call(P["push_back"],v1444,"    do return R.None end")
R.call(P["push_back"],v1444,"end)()")
do return R.call(P["join"],v1444,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v946["cg_if_expr"] = v995
v996 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1450 = R.patternArg(A,K,0,"node")
local v1451 = R.patternArg(A,K,1,"ctx")

do
local v1452 = R.list("(function()")
local v1453 = R.get(v1450,R.num("1"))
local v1454 = R.call(v984,R.get(v1453,R.num("0")),v1451)
if R.bin(">",R.call(P["len"],v1453),R.num("1")) then
local v1455 = R.list()
for v1456 in R.iter(v1453) do
if true then
local v1457 = v1456

R.call(P["push_back"],v1455,R.call(v984,v1457,v1451))
end end
v1454 = R.assign(v1454,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1455,", ")),")"))
end
R.call(P["push_back"],v1452,R.bin("+","    local _match_val = ",v1454))
for v1458 in R.iter(R.get(v1450,R.num("2"))) do
if true then
local v1459 = v1458

local v1460 = R.get(v1459,R.num("0"))
local v1461 = R.get(v1459,R.num("1"))
local v1462 = R.get(v1459,R.num("2"))
local v1463 = R.list()
local v1464 = R.call(v1001,v1460,"_match_val",v1463,v1451)
local v1465 = R.get(v1464,R.num("0"))
local v1466 = R.get(v1464,R.num("1"))
R.call(P["push_back"],v1452,R.bin("+",R.bin("+","    if ",v1465)," then"))
for v1467 in R.iter(v1466) do
if true then
local v1468 = v1467

R.call(P["push_back"],v1452,R.bin("+","        ",v1468))
end end
if R.bin(">",R.call(P["len"],v1461),R.num("0")) then
R.call(P["push_back"],v1452,R.bin("+",R.bin("+","        if ",R.call(v984,R.get(v1461,R.num("0")),v1451))," then"))
R.call(v994,v1452,v1462,R.num("3"),v1451)
R.call(P["push_back"],v1452,"        end")
else
R.call(v994,v1452,v1462,R.num("2"),v1451)
end
R.call(P["push_back"],v1452,"    end")
end end
R.call(P["push_back"],v1452,"    do return R.None end")
R.call(P["push_back"],v1452,"end)()")
do return R.call(P["join"],v1452,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v946["cg_match_expr"] = v996
v997 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1469 = R.patternArg(A,K,0,"node")
local v1470 = R.patternArg(A,K,1,"ctx")

do
local v1471 = R.list("(function()","    local _result = R.None")
local v1472 = R.get(v1469,R.num("1"))
local v1473 = R.get(v1469,R.num("2"))
local v1474 = R.get(v1469,R.num("3"))
local v1475 = R.get(v1469,R.num("4"))
local v1476 = R.get(v1469,R.num("5"))
if R.bin("==",v1472,"while") then
R.call(P["push_back"],v1471,R.bin("+",R.bin("+","    while ",R.call(v984,v1473,v1470))," do"))
R.call(v985,v1471,v1476,R.num("2"),v1470)
R.call(P["push_back"],v1471,"    end")
elseif R.bin("==",v1472,"loop") then
R.call(P["push_back"],v1471,"    while true do")
R.call(v985,v1471,v1476,R.num("2"),v1470)
R.call(P["push_back"],v1471,"    end")
else
local v1477 = R.call(v984,v1475,v1470)
if R.bin("==",v1472,"efor") then
v1477 = R.assign(v1477,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1477),")"))
end
R.call(P["push_back"],v1471,R.bin("+",R.bin("+","    for _item in R.iter(",v1477),") do"))
local v1478 = R.list()
local v1479 = R.call(v1001,v1474,"_item",v1478,v1470)
local v1480 = R.get(v1479,R.num("0"))
local v1481 = R.get(v1479,R.num("1"))
if R.bin("!=",v1480,"true") then
R.call(P["push_back"],v1471,R.bin("+",R.bin("+","        if ",v1480)," then"))
for v1482 in R.iter(v1481) do
if true then
local v1483 = v1482

R.call(P["push_back"],v1471,R.bin("+","            ",v1483))
end end
R.call(v985,v1471,v1476,R.num("3"),v1470)
R.call(P["push_back"],v1471,"        end")
else
for v1484 in R.iter(v1481) do
if true then
local v1485 = v1484

R.call(P["push_back"],v1471,R.bin("+","        ",v1485))
end end
R.call(v985,v1471,v1476,R.num("2"),v1470)
end
R.call(P["push_back"],v1471,"    end")
end
R.call(P["push_back"],v1471,"    do return _result end")
R.call(P["push_back"],v1471,"end)()")
do return R.call(P["join"],v1471,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v946["cg_loop_expr"] = v997
v998 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v1486 = R.patternArg(A,K,0,"seen")
local v1487 = R.patternArg(A,K,1,"name")

do
for v1488 in R.iter(v1486) do
if true then
local v1489 = v1488

if R.bin("==",R.get(v1489,R.num("0")),v1487) then
do return R.get(v1489,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v946["seen_find"] = v998
v999 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1490 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v1490,R.num("0")),"pann") then
do return R.call(v999,R.get(v1490,R.num("1"))) end
end
do return v1490 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v946["unwrap_pattern"] = v999
v1000 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1491 = R.patternArg(A,K,0,"pat")

do
local v1492 = R.call(v999,v1491)
if R.bin("==",R.get(v1492,R.num("0")),"pvar") then
do return R.call(v974,R.get(v1492,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v946["pat_arg_name"] = v1000
v1001 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v1493 = R.patternArg(A,K,0,"pat")
local v1494 = R.patternArg(A,K,1,"val")
local v1495 = R.patternArg(A,K,2,"seen")
local v1496 = R.patternArg(A,K,3,"ctx")

do
local v1497 = R.get(v1493,R.num("0"))
if R.bin("==",v1497,"pann") then
local v1498 = R.call(v812["type_encode"],R.get(v1493,R.num("2")),R.call(v958,v1496,R.num("9")),R.call(v958,v1496,R.num("7")))
local v1499 = R.call(v1001,R.get(v1493,R.num("1")),v1494,v1495,v1496)
local v1500 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v1494),", "),R.call(v974,v1498)),", G)")
if R.bin("!=",R.get(v1499,R.num("0")),"true") then
v1500 = R.assign(v1500,R.bin("+",R.bin("+",v1500," and "),R.get(v1499,R.num("0"))))
end
do return R.list(v1500,R.get(v1499,R.num("1"))) end
end
if R.bin("==",v1497,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v1497,"pvar") then
local v1501 = R.get(v1493,R.num("1"))
local v1502 = R.call(v998,v1495,v1501)
if R.bin("!=",v1502,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1494),", "),v1502),")"),R.list()) end
end
R.call(P["push_back"],v1495,R.list(v1501,v1494))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",R.call(v959,v1501))," = "),v1494))) end
end
if R.bin("==",v1497,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1494),", "),R.call(v984,R.get(v1493,R.num("1")),v1496)),")"),R.list()) end
end
if R.bin("==",v1497,"pprefix") then
local v1503 = R.call(v984,R.get(v1493,R.num("1")),v1496)
local v1504 = R.call(v1001,R.get(v1493,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v1494),", "),v1503),")"),v1495,v1496)
local v1505 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v1494),", "),v1503),")")
if R.bin("!=",R.get(v1504,R.num("0")),"true") then
v1505 = R.assign(v1505,R.bin("+",R.bin("+",v1505," and "),R.get(v1504,R.num("0"))))
end
do return R.list(v1505,R.get(v1504,R.num("1"))) end
end
if R.bin("==",v1497,"plist") then
local v1506 = R.get(v1493,R.num("1"))
local v1507 = R.get(v1493,R.num("2"))
local v1508 = R.list()
local v1509 = R.list()
if R.bin(">",R.call(P["len"],v1507),R.num("0")) then
R.call(P["push_back"],v1508,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v1494),", "),R.call(R["str"],R.call(P["len"],v1506))),")"))
else
R.call(P["push_back"],v1508,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1494),", "),R.call(v974,"List")),", "),R.call(R["str"],R.call(P["len"],v1506))),")"))
end
R.call(P["push_back"],v1508,R.bin("+",R.bin("+","R.patternShape(",v1494),", false)"))
local v1510 = R.num("0")
for v1511 in R.iter(v1506) do
if true then
local v1512 = v1511

local v1513 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1494),", "),R.call(R["str"],v1510)),")")
local v1514 = R.call(v1001,v1512,v1513,v1495,v1496)
if R.bin("!=",R.get(v1514,R.num("0")),"true") then
R.call(P["push_back"],v1508,R.get(v1514,R.num("0")))
end
for v1515 in R.iter(R.get(v1514,R.num("1"))) do
if true then
local v1516 = v1515

R.call(P["push_back"],v1509,v1516)
end end
v1510 = R.assign(v1510,R.bin("+",v1510,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1507),R.num("0")) then
local v1517 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v1494),", "),R.call(R["str"],R.call(P["len"],v1506))),")")
local v1518 = R.call(v1001,R.get(v1507,R.num("0")),v1517,v1495,v1496)
if R.bin("!=",R.get(v1518,R.num("0")),"true") then
R.call(P["push_back"],v1508,R.get(v1518,R.num("0")))
end
for v1519 in R.iter(R.get(v1518,R.num("1"))) do
if true then
local v1520 = v1519

R.call(P["push_back"],v1509,v1520)
end end
end
do return R.list(R.call(P["join"],v1508," and "),v1509) end
end
if (R.bin("==",v1497,"ptag") or R.bin("==",v1497,"ptuple")) then
local v1521 = "Tuple"
local v1522 = false
if R.bin("==",v1497,"ptag") then
v1521 = R.assign(v1521,R.get(v1493,R.num("1")))
v1522 = R.assign(v1522,true)
end
local v1523 = R.list()
if R.bin("==",v1497,"ptag") then
v1523 = R.assign(v1523,R.get(v1493,R.num("2")))
else
v1523 = R.assign(v1523,R.get(v1493,R.num("1")))
end
local v1524 = R.list()
local v1525 = R.list()
R.call(P["push_back"],v1524,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1494),", "),R.call(v974,v1521)),", "),R.call(R["str"],R.call(P["len"],v1523))),")"))
if v1522 then
R.call(P["push_back"],v1524,R.bin("+",R.bin("+","R.patternShape(",v1494),", true)"))
else
R.call(P["push_back"],v1524,R.bin("+",R.bin("+","R.patternShape(",v1494),", false)"))
end
local v1526 = R.num("0")
for v1527 in R.iter(v1523) do
if true then
local v1528 = v1527

local v1529 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1494),", "),R.call(R["str"],v1526)),")")
local v1530 = R.call(v1001,v1528,v1529,v1495,v1496)
if R.bin("!=",R.get(v1530,R.num("0")),"true") then
R.call(P["push_back"],v1524,R.get(v1530,R.num("0")))
end
for v1531 in R.iter(R.get(v1530,R.num("1"))) do
if true then
local v1532 = v1531

R.call(P["push_back"],v1525,v1532)
end end
v1526 = R.assign(v1526,R.bin("+",v1526,R.num("1")))
end end
do return R.list(R.call(P["join"],v1524," and "),v1525) end
end
if R.bin("==",v1497,"pmap") then
local v1533 = R.get(v1493,R.num("1"))
local v1534 = R.get(v1493,R.num("2"))
local v1535 = R.get(v1493,R.num("3"))
local v1536 = R.list()
local v1537 = R.list()
R.call(P["push_back"],v1536,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v1494),", "),R.call(v974,v1533)),")"))
local v1538 = R.num("0")
while R.bin("<",v1538,R.call(P["len"],v1534)) do
local v1539 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1494),", "),R.call(v984,R.get(v1534,v1538),v1496)),")")
R.call(P["push_back"],v1536,R.bin("+",v1539," ~= nil"))
local v1540 = R.call(v1001,R.get(v1535,v1538),v1539,v1495,v1496)
if R.bin("!=",R.get(v1540,R.num("0")),"true") then
R.call(P["push_back"],v1536,R.get(v1540,R.num("0")))
end
for v1541 in R.iter(R.get(v1540,R.num("1"))) do
if true then
local v1542 = v1541

R.call(P["push_back"],v1537,v1542)
end end
v1538 = R.assign(v1538,R.bin("+",v1538,R.num("1")))
end
do return R.list(R.call(P["join"],v1536," and "),v1537) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v946["pat_code"] = v1001
v1002 = R.fn("stmts_have_yield",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1543 = R.patternArg(A,K,0,"stmts")

do
for v1544 in R.iter(v1543) do
if true then
local v1545 = v1544

local v1546 = R.get(v1545,R.num("0"))
if R.bin("==",v1546,"yield") then
do return true end
end
if R.bin("==",v1546,"if") then
for v1547 in R.iter(R.get(v1545,R.num("1"))) do
if true then
local v1548 = v1547

if R.call(v1002,R.get(v1548,R.num("1"))) then
do return true end
end
end end
if R.call(v1002,R.get(v1545,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1546,"while") then
if R.call(v1002,R.get(v1545,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1546,"for") then
if R.call(v1002,R.get(v1545,R.num("3"))) then
do return true end
end
elseif R.bin("==",v1546,"labeled") then
if R.call(v1002,R.get(v1545,R.num("2"))) then
do return true end
end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for stmts_have_yield") end)
v946["stmts_have_yield"] = v1002
v1003 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v1549 = R.patternArg(A,K,0,"lines")
local v1550 = R.patternArg(A,K,1,"clause")
local v1551 = R.patternArg(A,K,2,"level")
local v1552 = R.patternArg(A,K,3,"ctx")

do
local v1553 = R.get(v1550,R.num("0"))
local v1554 = R.get(v1550,R.num("2"))
local v1555 = R.get(v1550,R.num("3"))
local v1556 = R.list()
local v1557 = R.list()
if R.bin(">",R.call(P["len"],v1550),R.num("6")) then
v1556 = R.assign(v1556,R.get(v1550,R.num("6")))
end
if R.bin(">",R.call(P["len"],v1550),R.num("7")) then
v1557 = R.assign(v1557,R.get(v1550,R.num("7")))
end
local v1558 = R.list()
for v1559 in R.iter(v1553) do
if true then
local v1560 = v1559

R.call(P["push_back"],v1558,R.call(v1000,v1560))
end end
local v1561 = R.bin("+",R.bin("+","{",R.call(P["join"],v1558,", ")),"}")
local v1562 = R.list()
local v1563 = R.list()
local v1564 = R.list()
local v1565 = "false"
if R.bin(">",R.call(P["len"],v1556),R.num("0")) then
v1565 = R.assign(v1565,"true")
end
local v1566 = "false"
if R.bin(">",R.call(P["len"],v1557),R.num("0")) then
v1566 = R.assign(v1566,"true")
end
R.call(P["push_back"],v1562,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1561),","),v1565),","),v1566),")"))
local v1567 = R.num("0")
for v1568 in R.iter(v1553) do
if true then
local v1569 = v1568

local v1570 = R.call(v1000,v1569)
local v1571 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1567)),", "),v1570),")")
local v1572 = R.call(v1001,v1569,v1571,v1564,v1552)
if R.bin("!=",R.get(v1572,R.num("0")),"true") then
R.call(P["push_back"],v1562,R.get(v1572,R.num("0")))
end
for v1573 in R.iter(R.get(v1572,R.num("1"))) do
if true then
local v1574 = v1573

R.call(P["push_back"],v1563,v1574)
end end
v1567 = R.assign(v1567,R.bin("+",v1567,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1556),R.num("0")) then
local v1575 = R.call(v1001,v1556,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1553))),")"),v1564,v1552)
if R.bin("!=",R.get(v1575,R.num("0")),"true") then
R.call(P["push_back"],v1562,R.get(v1575,R.num("0")))
end
for v1576 in R.iter(R.get(v1575,R.num("1"))) do
if true then
local v1577 = v1576

R.call(P["push_back"],v1563,v1577)
end end
end
if R.bin(">",R.call(P["len"],v1557),R.num("0")) then
local v1578 = R.call(v1001,v1557,R.bin("+",R.bin("+","R.patternKeys(K,",v1561),")"),v1564,v1552)
if R.bin("!=",R.get(v1578,R.num("0")),"true") then
R.call(P["push_back"],v1562,R.get(v1578,R.num("0")))
end
for v1579 in R.iter(R.get(v1578,R.num("1"))) do
if true then
local v1580 = v1579

R.call(P["push_back"],v1563,v1580)
end end
end
local v1581 = R.call(v980,v1551)
local v1582 = R.call(v980,R.bin("+",v1551,R.num("1")))
local v1583 = R.call(v980,R.bin("+",v1551,R.num("2")))
R.call(P["push_back"],v1549,R.bin("+",v1581,"do"))
R.call(P["push_back"],v1549,R.bin("+",v1582,"local G={}"))
R.call(P["push_back"],v1549,R.bin("+",R.bin("+",R.bin("+",v1582,"if "),R.call(P["join"],v1562," and "))," then"))
for v1584 in R.iter(v1563) do
if true then
local v1585 = v1584

R.call(P["push_back"],v1549,R.bin("+",v1583,v1585))
end end
if R.call(v1002,v1555) then
if R.bin(">",R.call(P["len"],v1554),R.num("0")) then
R.call(P["push_back"],v1549,R.bin("+",R.bin("+",R.bin("+",v1583,"if "),R.call(v984,R.get(v1554,R.num("0")),v1552))," then"))
R.call(P["push_back"],v1549,R.bin("+",R.call(v980,R.bin("+",v1551,R.num("3"))),"return R.generator(function(emitValue)"))
R.call(v985,v1549,v1555,R.bin("+",v1551,R.num("4")),v1552)
R.call(P["push_back"],v1549,R.bin("+",R.call(v980,R.bin("+",v1551,R.num("3"))),"end)"))
R.call(P["push_back"],v1549,R.bin("+",v1583,"end"))
R.call(P["push_back"],v1549,R.bin("+",v1583,"do return R.None end"))
else
R.call(P["push_back"],v1549,R.bin("+",v1583,"return R.generator(function(emitValue)"))
R.call(v985,v1549,v1555,R.bin("+",v1551,R.num("3")),v1552)
R.call(P["push_back"],v1549,R.bin("+",v1583,"end)"))
end
elseif R.bin(">",R.call(P["len"],v1554),R.num("0")) then
R.call(P["push_back"],v1549,R.bin("+",R.bin("+",R.bin("+",v1583,"if "),R.call(v984,R.get(v1554,R.num("0")),v1552))," then"))
R.call(v985,v1549,v1555,R.bin("+",v1551,R.num("3")),v1552)
R.call(P["push_back"],v1549,R.bin("+",R.call(v980,R.bin("+",v1551,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v1549,R.bin("+",v1583,"end"))
else
R.call(v985,v1549,v1555,R.bin("+",v1551,R.num("2")),v1552)
R.call(P["push_back"],v1549,R.bin("+",v1583,"do return R.None end"))
end
R.call(P["push_back"],v1549,R.bin("+",v1582,"end"))
R.call(P["push_back"],v1549,R.bin("+",v1581,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v946["cg_clause"] = v1003
v1004 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v1586 = R.patternArg(A,K,0,"lines")
local v1587 = R.patternArg(A,K,1,"name")
local v1588 = R.patternArg(A,K,2,"clause")
local v1589 = R.patternArg(A,K,3,"level")
local v1590 = R.patternArg(A,K,4,"ctx")

do
local v1591 = R.get(v1588,R.num("0"))
local v1592 = R.get(v1588,R.num("1"))
local v1593 = R.call(P["len"],v1591)
local v1594 = R.neg(R.num("1"))
local v1595 = R.num("0")
while R.bin("<",v1595,v1593) do
if (R.bin(">",R.call(P["len"],R.get(v1592,v1595)),R.num("0")) and R.bin("<",v1594,R.num("0"))) then
v1594 = R.assign(v1594,v1595)
end
v1595 = R.assign(v1595,R.bin("+",v1595,R.num("1")))
end
if R.bin("<",v1594,R.num("0")) then
do return R["None"] end
end
local v1596 = v1594
while R.bin("<",v1596,v1593) do
local v1597 = R.list()
local v1598 = R.num("0")
while R.bin("<",v1598,v1596) do
R.call(P["push_back"],v1597,R.call(v1000,R.get(v1591,v1598)))
v1598 = R.assign(v1598,R.bin("+",v1598,R.num("1")))
end
local v1599 = R.bin("+",R.bin("+","{",R.call(P["join"],v1597,", ")),"}")
local v1600 = R.list()
local v1601 = R.list()
local v1602 = R.list()
R.call(P["push_back"],v1600,R.bin("+",R.bin("+","R.patternArgs(A,K,",v1599),",false,false)"))
v1598 = R.assign(v1598,R.num("0"))
while R.bin("<",v1598,v1596) do
local v1603 = R.call(v1000,R.get(v1591,v1598))
local v1604 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1598)),", "),v1603),")")
local v1605 = R.call(v1001,R.get(v1591,v1598),v1604,v1602,v1590)
if R.bin("!=",R.get(v1605,R.num("0")),"true") then
R.call(P["push_back"],v1600,R.get(v1605,R.num("0")))
end
for v1606 in R.iter(R.get(v1605,R.num("1"))) do
if true then
local v1607 = v1606

R.call(P["push_back"],v1601,v1607)
end end
v1598 = R.assign(v1598,R.bin("+",v1598,R.num("1")))
end
local v1608 = R.call(v980,v1589)
local v1609 = R.call(v980,R.bin("+",v1589,R.num("1")))
local v1610 = R.call(v980,R.bin("+",v1589,R.num("2")))
R.call(P["push_back"],v1586,R.bin("+",v1608,"do"))
R.call(P["push_back"],v1586,R.bin("+",v1609,"local G={}"))
R.call(P["push_back"],v1586,R.bin("+",R.bin("+",R.bin("+",v1609,"if "),R.call(P["join"],v1600," and "))," then"))
for v1611 in R.iter(v1601) do
if true then
local v1612 = v1611

R.call(P["push_back"],v1586,R.bin("+",v1610,v1612))
end end
local v1613 = R.list()
v1598 = R.assign(v1598,R.num("0"))
while R.bin("<",v1598,v1596) do
local v1614 = R.call(v1000,R.get(v1591,v1598))
R.call(P["push_back"],v1613,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1598)),", "),v1614),")"))
v1598 = R.assign(v1598,R.bin("+",v1598,R.num("1")))
end
local v1615 = v1596
while R.bin("<",v1615,v1593) do
local v1616 = R.call(v999,R.get(v1591,v1615))
if R.bin("!=",R.get(v1616,R.num("0")),"pvar") then
R.call(v295["fail"],"default parameter must be a simple name")
end
local v1617 = R.get(v1616,R.num("1"))
local v1618 = R.call(v984,R.get(R.get(v1592,v1615),R.num("0")),v1590)
R.call(P["push_back"],v1586,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1610,"local v_"),R.call(v959,v1617))," = "),v1618))
R.call(P["push_back"],v1613,R.bin("+","v_",R.call(v959,v1617)))
v1615 = R.assign(v1615,R.bin("+",v1615,R.num("1")))
end
local v1619 = R.bin("+","R.call(",v1587)
if R.bin(">",R.call(P["len"],v1613),R.num("0")) then
v1619 = R.assign(v1619,R.bin("+",R.bin("+",v1619,", "),R.call(P["join"],v1613,", ")))
end
v1619 = R.assign(v1619,R.bin("+",v1619,")"))
R.call(P["push_back"],v1586,R.bin("+",R.bin("+",R.bin("+",v1610,"do return "),v1619)," end"))
R.call(P["push_back"],v1586,R.bin("+",v1609,"end"))
R.call(P["push_back"],v1586,R.bin("+",v1608,"end"))
v1596 = R.assign(v1596,R.bin("+",v1596,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v946["cg_wrappers"] = v1004
v1005 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1620 = R.patternArg(A,K,0,"stmts")

do
local v1621 = R.list()
for v1622 in R.iter(v1620) do
if true then
local v1623 = v1622

if R.bin("==",R.get(v1623,R.num("0")),"typedef") then
R.call(P["push_back"],v1621,R.list(R.get(v1623,R.num("1")),R.get(v1623,R.num("2")),R.call(v812["normalize_type_tokens"],R.get(v1623,R.num("3")))))
end
end end
do return v1621 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v946["collect_aliases"] = v1005
v1006 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v1624 = R.patternArg(A,K,0,"ctx")
local v1625 = R.patternArg(A,K,1,"clause")

do
local v1626 = R.list()
for v1627 in R.iter(R.get(v1625,R.num("0"))) do
if true then
local v1628 = v1627

R.call(v953,v1628,v1626)
end end
for v1629 in R.iter(R.get(v1625,R.num("1"))) do
if true then
local v1630 = v1629

if R.bin(">",R.call(P["len"],v1630),R.num("0")) then
R.call(v954,R.get(v1630,R.num("0")),v1626)
end
end end
R.call(v955,R.get(v1625,R.num("3")),v1626)
local v1631 = R.call(v966,v1624,v1626)
if R.bin(">",R.call(P["len"],v1625),R.num("5")) then
R.set(v1631,R.num("7"),R.get(v1625,R.num("5")))
else
R.set(v1631,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v1625),R.num("4")) then
R.set(v1631,R.num("8"),R.get(v1625,R.num("4")))
else
R.set(v1631,R.num("8"),R.list())
end
do return v1631 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v946["clause_ctx"] = v1006
v1007 = R.fn("resolve_use_segments",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"segments","ctx"},false,false) then
local v1632 = R.patternArg(A,K,0,"segments")
local v1633 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1632),R.num("0")) then
do return R["None"] end
end
local v1634 = R.get(R.get(v1632,R.num("0")),R.num("1"))
local v1635 = ""
if R.bin("==",v1634,"FunTools") then
v1635 = R.assign(v1635,"R[\"FunTools\"]")
else
v1635 = R.assign(v1635,R.call(v961,v1633,v1634))
if R.bin("==",v1635,"") then
R.call(v295["fail"],R.bin("+","unknown module ",v1634))
end
end
if (R.bin("==",R.call(P["len"],v1632),R.num("1")) and R.bin("!=",v1634,"FunTools")) then
do return R["None"] end
end
local v1636 = R.num("1")
while R.bin("<",v1636,R.call(P["len"],v1632)) do
local v1637 = R.get(v1632,v1636)
local v1638 = R.get(v1637,R.num("0"))
if R.bin("==",v1638,"name") then
if R.bin("==",v1636,R.bin("-",R.call(P["len"],v1632),R.num("1"))) then
R.call(v962,v1633,R.get(v1637,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1635),", "),R.call(v974,R.get(v1637,R.num("1")))),")"))
else
v1635 = R.assign(v1635,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1635),", "),R.call(v974,R.get(v1637,R.num("1")))),")"))
end
elseif R.bin("==",v1638,"group") then
for v1639 in R.iter(R.get(v1637,R.num("1"))) do
if true then
local v1640 = v1639

R.call(v962,v1633,v1640,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1635),", "),R.call(v974,v1640)),")"))
end end
elseif R.bin("==",v1638,"all") then
R.call(v295["fail"],R.bin("+","use ... is not supported for module ",v1634))
end
v1636 = R.assign(v1636,R.bin("+",v1636,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_use_segments") end)
v946["resolve_use_segments"] = v1007
v1008 = R.fn("cg_module_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","table_var","body","level","ctx"},false,false) then
local v1641 = R.patternArg(A,K,0,"lines")
local v1642 = R.patternArg(A,K,1,"table_var")
local v1643 = R.patternArg(A,K,2,"body")
local v1644 = R.patternArg(A,K,3,"level")
local v1645 = R.patternArg(A,K,4,"ctx")

do
local v1646 = R.call(v980,v1644)
local v1647 = R.list()
for v1648 in R.iter(v1643) do
if true then
local v1649 = v1648

if R.bin("==",R.get(v1649,R.num("0")),"fun") then
local v1650 = R.call(v965,v1645,"fn")
R.call(v962,v1645,R.get(v1649,R.num("1")),v1650)
R.call(P["push_back"],v1647,R.bin("+","local ",v1650))
elseif R.bin("==",R.get(v1649,R.num("0")),"actor") then
local v1651 = R.call(v965,v1645,"fn")
R.call(v962,v1645,R.get(v1649,R.num("1")),v1651)
R.call(P["push_back"],v1647,R.bin("+","local ",v1651))
elseif R.bin("==",R.get(v1649,R.num("0")),"mod") then
local v1652 = R.call(v965,v1645,"mod")
R.call(v962,v1645,R.get(v1649,R.num("1")),v1652)
R.call(v964,v1645,R.get(v1649,R.num("1")),v1652)
R.call(P["push_back"],v1647,R.bin("+","local ",v1652))
end
end end
local v1653 = R.call(v957,R.call(v958,v1645,R.num("9")))
for v1654 in R.iter(R.call(v1005,v1643)) do
if true then
local v1655 = v1654

R.call(P["push_back"],v1653,v1655)
end end
R.set(v1645,R.num("9"),v1653)
for v1656 in R.iter(v1643) do
if true then
local v1657 = v1656

if R.bin("==",R.get(v1657,R.num("0")),"use") then
R.call(v1007,R.get(v1657,R.num("1")),v1645)
end
end end
for v1658 in R.iter(v1647) do
if true then
local v1659 = v1658

R.call(P["push_back"],v1641,R.bin("+",v1646,v1659))
end end
for v1660 in R.iter(v1643) do
if true then
local v1661 = v1660

local v1662 = R.get(v1661,R.num("0"))
if R.bin("==",v1662,"fun") then
local v1663 = R.call(v961,v1645,R.get(v1661,R.num("1")))
R.call(v1009,v1641,v1661,v1663,v1645)
if (not R.call(v960,R.get(v1661,R.num("1")))) then
R.call(P["push_back"],v1641,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1646,v1642),"["),R.call(v974,R.get(v1661,R.num("1")))),"] = "),v1663))
end
elseif R.bin("==",v1662,"actor") then
local v1664 = R.call(v961,v1645,R.get(v1661,R.num("1")))
R.call(v988,v1641,v1661,v1644,v1645,v1664)
if (not R.call(v960,R.get(v1661,R.num("1")))) then
R.call(P["push_back"],v1641,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1646,v1642),"["),R.call(v974,R.get(v1661,R.num("1")))),"] = "),v1664))
end
elseif R.bin("==",v1662,"effect") then
R.call(v992,v1641,v1661,v1644,v1645)
local v1665 = R.call(v961,v1645,R.get(v1661,R.num("1")))
if (not R.call(v960,R.get(v1661,R.num("1")))) then
R.call(P["push_back"],v1641,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1646,v1642),"["),R.call(v974,R.get(v1661,R.num("1")))),"] = "),v1665))
end
elseif R.bin("==",v1662,"mod") then
R.call(v993,v1641,v1661,v1644,v1645)
local v1666 = R.call(v961,v1645,R.get(v1661,R.num("1")))
if (not R.call(v960,R.get(v1661,R.num("1")))) then
R.call(P["push_back"],v1641,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1646,v1642),"["),R.call(v974,R.get(v1661,R.num("1")))),"] = "),v1666))
end
elseif (R.bin("==",v1662,"use") or R.bin("==",v1662,"typedef")) then
do local unused = R["None"] end
elseif (R.bin("==",v1662,"decl") or R.bin("==",v1662,"decl_typed")) then
R.call(v993,v1641,v1661,v1644,v1645)
if (not R.call(v960,R.get(v1661,R.num("1")))) then
R.call(P["push_back"],v1641,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1646,v1642),"["),R.call(v974,R.get(v1661,R.num("1")))),"] = v_"),R.call(v959,R.get(v1661,R.num("1")))))
end
elseif R.bin("==",v1662,"assign") then
R.call(v993,v1641,v1661,v1644,v1645)
if (R.bin("==",R.get(R.get(v1661,R.num("1")),R.num("0")),"var") and (not R.call(v960,R.get(R.get(v1661,R.num("1")),R.num("1"))))) then
R.call(P["push_back"],v1641,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1646,v1642),"["),R.call(v974,R.get(R.get(v1661,R.num("1")),R.num("1")))),"] = v_"),R.call(v959,R.get(R.get(v1661,R.num("1")),R.num("1")))))
end
else
R.call(v993,v1641,v1661,v1644,v1645)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_module_body") end)
v946["cg_module_body"] = v1008
v1009 = R.fn("cg_fun_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","target","ctx"},false,false) then
local v1667 = R.patternArg(A,K,0,"lines")
local v1668 = R.patternArg(A,K,1,"node")
local v1669 = R.patternArg(A,K,2,"target")
local v1670 = R.patternArg(A,K,3,"ctx")

do
local v1671 = R.get(v1668,R.num("1"))
local v1672 = R.get(v1668,R.num("2"))
local v1673 = v1669
R.call(P["push_back"],v1667,R.bin("+",R.bin("+",R.bin("+",v1673," = R.fn("),R.call(v974,v1671)),", function(...) local A,K=R.args(...)"))
for v1674 in R.iter(v1672) do
if true then
local v1675 = v1674

local v1676 = R.call(v1006,v1670,v1675)
R.call(v1003,v1667,v1675,R.num("1"),v1676)
end end
for v1677 in R.iter(v1672) do
if true then
local v1678 = v1677

local v1679 = R.call(v1006,v1670,v1678)
R.call(v1004,v1667,v1673,v1678,R.num("1"),v1679)
end end
R.call(P["push_back"],v1667,R.bin("+",R.bin("+","    error(",R.call(v974,R.bin("+","no matching clause for ",v1671))),")"))
R.call(P["push_back"],v1667,"end)")
if (R.bin(">",R.call(P["len"],v1668),R.num("4")) and R.bin("!=",R.get(v1668,R.num("4")),"")) then
R.call(P["push_back"],v1667,R.bin("+",R.bin("+",v1669,"[R.atom(\"doc\")] = "),R.call(v974,R.get(v1668,R.num("4")))))
end
if R.bin(">",R.call(P["len"],v1668),R.num("3")) then
local v1680 = R.get(v1668,R.num("3"))
local v1681 = R.bin("-",R.call(P["len"],v1680),R.num("1"))
while R.bin(">=",v1681,R.num("0")) do
R.call(P["push_back"],v1667,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1669," = R.call("),R.call(v984,R.get(v1680,v1681),v1670)),", "),v1669),")"))
v1681 = R.assign(v1681,R.bin("-",v1681,R.num("1")))
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun_target") end)
v946["cg_fun_target"] = v1009
v1010 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v1682 = R.patternArg(A,K,0,"lines")
local v1683 = R.patternArg(A,K,1,"node")
local v1684 = R.patternArg(A,K,2,"prefix")
local v1685 = R.patternArg(A,K,3,"ctx")

do
R.call(v1009,v1682,v1683,R.bin("+",v1684,R.get(v1683,R.num("1"))),v1685)
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v946["cg_fun"] = v1010
v1011 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v1686 = R.patternArg(A,K,0,"stmts")
local v1687 = R.patternArg(A,K,1,"ctx")

do
R.set(v1687,R.num("0"),R.list())
for v1688 in R.iter(v1686) do
if true then
local v1689 = v1688

if (R.bin("==",R.get(v1689,R.num("0")),"fun") or R.bin("==",R.get(v1689,R.num("0")),"actor")) then
R.call(P["push_back"],R.get(v1687,R.num("0")),R.get(v1689,R.num("1")))
end
end end
R.set(v1687,R.num("4"),R.list())
R.set(v1687,R.num("5"),R.list())
R.set(v1687,R.num("7"),R.list())
R.set(v1687,R.num("8"),R.list())
R.set(v1687,R.num("9"),R.list())
local v1690 = R.list()
for v1691 in R.iter(R.call(v958,v1687,R.num("15"))) do
if true then
local v1692 = v1691

R.call(P["push_back"],v1690,v1692)
end end
local v1693 = R.list()
for v1694 in R.iter(R.get(v1687,R.num("3"))) do
if true then
local v1695 = v1694

R.call(P["push_back"],v1693,R.list("mod",R.get(v1695,R.num("0")),R.get(v1695,R.num("1"))))
local v1696 = R.call(v965,v1687,"mod")
R.call(v964,v1687,R.get(v1695,R.num("0")),v1696)
R.call(v962,v1687,R.get(v1695,R.num("0")),v1696)
R.call(P["push_back"],v1690,R.bin("+","local ",v1696))
end end
for v1697 in R.iter(v1693) do
if true then
local v1698 = v1697

R.call(v993,v1690,v1698,R.num("0"),v1687)
end end
local v1699 = R.list()
for v1700 in R.iter(v1686) do
if true then
local v1701 = v1700

if (R.bin("==",R.get(v1701,R.num("0")),"decl") or R.bin("==",R.get(v1701,R.num("0")),"decl_typed")) then
R.call(v952,v1699,R.get(v1701,R.num("1")))
elseif R.bin("==",R.get(v1701,R.num("0")),"destructure") then
R.call(v953,R.get(v1701,R.num("1")),v1699)
end
end end
for v1702 in R.iter(v1699) do
if true then
local v1703 = v1702

R.call(P["push_back"],v1690,R.bin("+","local v_",R.call(v959,v1703)))
end end
for v1704 in R.iter(v1686) do
if true then
local v1705 = v1704

if (R.bin("==",R.get(v1705,R.num("0")),"mod") and R.bin("==",R.call(v963,v1687,R.get(v1705,R.num("1"))),"")) then
local v1706 = R.call(v965,v1687,"mod")
R.call(v964,v1687,R.get(v1705,R.num("1")),v1706)
R.call(v962,v1687,R.get(v1705,R.num("1")),v1706)
R.call(P["push_back"],v1690,R.bin("+","local ",v1706))
end
end end
R.set(v1687,R.num("9"),R.call(v1005,v1686))
R.set(v1687,R.num("5"),R.list())
R.call(v955,v1686,R.get(v1687,R.num("5")))
for v1707 in R.iter(v1699) do
if true then
local v1708 = v1707

R.call(v952,R.get(v1687,R.num("5")),v1708)
end end
for v1709 in R.iter(v1686) do
if true then
local v1710 = v1709

if R.bin("==",R.get(v1710,R.num("0")),"use") then
R.call(v1007,R.get(v1710,R.num("1")),v1687)
end
end end
for v1711 in R.iter(v1686) do
if true then
local v1712 = v1711

if R.bin("==",R.get(v1712,R.num("0")),"fun") then
R.call(v1010,v1690,v1712,"simp_",v1687)
elseif R.bin("==",R.get(v1712,R.num("0")),"op") then
R.call(v1009,v1690,v1712,R.bin("+",R.bin("+","R.ops[",R.call(v974,R.get(v1712,R.num("1")))),"]"),v1687)
elseif R.bin("==",R.get(v1712,R.num("0")),"actor") then
R.call(v988,v1690,v1712,R.num("0"),v1687,R.bin("+","simp_",R.get(v1712,R.num("1"))))
else
R.call(v993,v1690,v1712,R.num("0"),v1687)
end
end end
do return R.call(P["join"],v1690,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v946["gen_program"] = v1011
end
local v1713 = {__module=true}
do
local v1714
v1714 = R.fn("read_runtime_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1715 = R.patternArg(A,K,0,"path")

do
local v1716 = R.call(P["read_file"],v1715)
if R.call(P["is_err"],v1716) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read runtime ",v1715),": "),R.call(R["str"],R.call(P["unwrap_err"],v1716))))
end
do return R.call(P["unwrap"],v1716) end

end
return R.None
end end
error("no matching clause for read_runtime_file") end)
v1713["read_runtime_file"] = v1714
local v1717
v1717 = R.fn("find_runtime_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"start_dir"},false,false) then
local v1718 = R.patternArg(A,K,0,"start_dir")

do
local v1719 = v1718
if R.bin("==",v1719,"") then
v1719 = R.assign(v1719,".")
end
local v1720 = R.num("0")
while R.bin("<",v1720,R.num("8")) do
for v1721 in R.iter(R.list(R.bin("+",v1719,"/runtime.lua"),R.bin("+",v1719,"/selfhost/runtime.lua"))) do
if true then
local v1722 = v1721

if R.call(R["path_exists"],v1722) then
do return v1722 end
end
end end
local v1723 = R.call(P["path_dirname"],v1719)
if R.bin("==",v1723,v1719) then
break
end
v1719 = R.assign(v1719,v1723)
v1720 = R.assign(v1720,R.bin("+",v1720,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for find_runtime_from") end)
v1713["find_runtime_from"] = v1717
local v1724
v1724 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"start_dir"},false,false) then
local v1725 = R.patternArg(A,K,0,"start_dir")

do
local v1726 = R.call(P["env"],"SIMP_RUNTIME")
if R.call(P["is_some"],v1726) then
do return R.call(v1714,R.call(P["unwrap"],v1726)) end
end
local v1727 = R.call(v1717,v1725)
if R.bin("!=",v1727,"") then
do return R.call(v1714,v1727) end
end
local v1728 = R.call(R["script_path"])
if R.bin("!=",v1728,"") then
v1727 = R.assign(v1727,R.call(v1717,R.call(P["path_dirname"],v1728)))
if R.bin("!=",v1727,"") then
do return R.call(v1714,v1727) end
end
end
v1727 = R.assign(v1727,R.call(v1717,R.call(R["cwd"])))
if R.bin("!=",v1727,"") then
do return R.call(v1714,v1727) end
end
R.call(v295["fail"],"cannot find runtime.lua; set SIMP_RUNTIME or place runtime.lua next to the input/project/compiler")
do return "" end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v1713["runtime_bundle"] = v1724
end
local v1729 = {__module=true}
do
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
local v1762
local v1763
local v1764
local v1765
local v1766
local v1767
local v1768
local v1769
local v1770
local v1771
local v1772
local v1773
local v1774
local v1775
local v1776
local v1777
local v1778
local v1779
local v1780
local v1781
local v1782
local v1783
local v1784
local v1785
local v1786
local v1787
local v1788
local v1789
local v1790
local v1791
local v1792
local v1793
local v1794
local v1795
local v1796
local v1797
local v1798
local v1799
v1730 = R.fn("proj_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v1800 = R.patternArg(A,K,0,"s")
local v1801 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v1800),R.call(P["len"],v1801)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1800,R.num("1"),R.call(P["len"],v1801)),v1801)) end

end
return R.None
end end
error("no matching clause for proj_starts_with") end)
v1729["proj_starts_with"] = v1730
v1731 = R.fn("proj_name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v1802 = R.patternArg(A,K,0,"items")
local v1803 = R.patternArg(A,K,1,"want")

do
for v1804 in R.iter(v1802) do
if true then
local v1805 = v1804

if R.bin("==",v1805,v1803) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list") end)
v1729["proj_name_in_list"] = v1731
v1732 = R.fn("proj_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1806 = R.patternArg(A,K,0,"s")

do
local v1807 = R.num("1")
local v1808 = R.call(P["len"],v1806)
while (R.bin("<=",v1807,v1808) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,v1807),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,v1807),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,v1807),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,v1807),R.num("10")))) do
v1807 = R.assign(v1807,R.bin("+",v1807,R.num("1")))
end
while (R.bin(">=",v1808,v1807) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,v1808),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,v1808),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,v1808),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1806,v1808),R.num("10")))) do
v1808 = R.assign(v1808,R.bin("-",v1808,R.num("1")))
end
if R.bin("<",v1808,v1807) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1806,v1807,v1808) end

end
return R.None
end end
error("no matching clause for proj_trim") end)
v1729["proj_trim"] = v1732
v1733 = R.fn("proj_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1809 = R.patternArg(A,K,0,"src")

do
local v1810 = R.list()
local v1811 = R.num("1")
local v1812 = R.num("1")
local v1813 = R.call(P["len"],v1809)
while R.bin("<=",v1812,v1813) do
local v1814 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1809,v1812)
if (R.bin("==",v1814,R.num("10")) or R.bin("==",v1814,R.num("13"))) then
R.call(P["push_back"],v1810,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1809,v1811,R.bin("-",v1812,R.num("1"))))
if ((R.bin("==",v1814,R.num("13")) and R.bin("<=",R.bin("+",v1812,R.num("1")),v1813)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1809,R.bin("+",v1812,R.num("1"))),R.num("10"))) then
v1812 = R.assign(v1812,R.bin("+",v1812,R.num("1")))
end
v1811 = R.assign(v1811,R.bin("+",v1812,R.num("1")))
end
v1812 = R.assign(v1812,R.bin("+",v1812,R.num("1")))
end
if R.bin("<=",v1811,v1813) then
R.call(P["push_back"],v1810,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1809,v1811,v1813))
end
do return v1810 end

end
return R.None
end end
error("no matching clause for proj_split_lines") end)
v1729["proj_split_lines"] = v1733
v1734 = R.fn("proj_find_byte",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v1815 = R.patternArg(A,K,0,"s")
local v1816 = R.patternArg(A,K,1,"target")
local v1817 = R.patternArg(A,K,2,"from")

do
local v1818 = v1817
local v1819 = R.call(P["len"],v1815)
while R.bin("<=",v1818,v1819) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1815,v1818),v1816) then
do return v1818 end
end
v1818 = R.assign(v1818,R.bin("+",v1818,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_byte") end)
v1729["proj_find_byte"] = v1734
v1735 = R.fn("proj_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle"},false,false) then
local v1820 = R.patternArg(A,K,0,"s")
local v1821 = R.patternArg(A,K,1,"needle")

do
local v1822 = R.call(P["len"],v1820)
local v1823 = R.call(P["len"],v1821)
if R.bin("==",v1823,R.num("0")) then
do return R.num("1") end
end
local v1824 = R.num("1")
while R.bin("<=",R.bin("-",R.bin("+",v1824,v1823),R.num("1")),v1822) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1820,v1824,R.bin("-",R.bin("+",v1824,v1823),R.num("1"))),v1821) then
do return v1824 end
end
v1824 = R.assign(v1824,R.bin("+",v1824,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_sub") end)
v1729["proj_find_sub"] = v1735
v1736 = R.fn("proj_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1825 = R.patternArg(A,K,0,"s")

do
local v1826 = R.call(v1734,v1825,R.num("34"),R.num("1"))
if R.bin("<",v1826,R.num("0")) then
do return "" end
end
local v1827 = R.call(v1734,v1825,R.num("34"),R.bin("+",v1826,R.num("1")))
if R.bin("<",v1827,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1825,R.bin("+",v1826,R.num("1")),R.bin("-",v1827,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_quoted") end)
v1729["proj_quoted"] = v1736
v1737 = R.fn("proj_all_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1828 = R.patternArg(A,K,0,"s")

do
local v1829 = R.list()
local v1830 = R.num("1")
local v1831 = R.call(P["len"],v1828)
while R.bin("<=",v1830,v1831) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1828,v1830),R.num("34")) then
local v1832 = R.call(v1734,v1828,R.num("34"),R.bin("+",v1830,R.num("1")))
if R.bin("<",v1832,R.num("0")) then
do return v1829 end
end
R.call(P["push_back"],v1829,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1828,R.bin("+",v1830,R.num("1")),R.bin("-",v1832,R.num("1"))))
v1830 = R.assign(v1830,R.bin("+",v1832,R.num("1")))
else
v1830 = R.assign(v1830,R.bin("+",v1830,R.num("1")))
end
end
do return v1829 end

end
return R.None
end end
error("no matching clause for proj_all_quoted") end)
v1729["proj_all_quoted"] = v1737
v1738 = R.fn("proj_attr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"rest","key"},false,false) then
local v1833 = R.patternArg(A,K,0,"rest")
local v1834 = R.patternArg(A,K,1,"key")

do
local v1835 = R.call(v1735,v1833,v1834)
if R.bin("<",v1835,R.num("0")) then
do return "" end
end
local v1836 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1833,R.bin("+",v1835,R.call(P["len"],v1834)),R.call(P["len"],v1833))
local v1837 = R.call(v1734,v1836,R.num("61"),R.num("1"))
if R.bin("<",v1837,R.num("0")) then
do return "" end
end
do return R.call(v1736,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1836,R.bin("+",v1837,R.num("1")),R.call(P["len"],v1836))) end

end
return R.None
end end
error("no matching clause for proj_attr") end)
v1729["proj_attr"] = v1738
v1739 = R.fn("proj_lower",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1838 = R.patternArg(A,K,0,"s")

do
local v1839 = R.list()
local v1840 = R.num("1")
local v1841 = R.call(P["len"],v1838)
while R.bin("<=",v1840,v1841) do
local v1842 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1838,v1840)
if (R.bin(">=",v1842,R.num("65")) and R.bin("<=",v1842,R.num("90"))) then
v1842 = R.assign(v1842,R.bin("+",v1842,R.num("32")))
end
R.call(P["push_back"],v1839,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1842))
v1840 = R.assign(v1840,R.bin("+",v1840,R.num("1")))
end
do return R.call(P["join"],v1839,"") end

end
return R.None
end end
error("no matching clause for proj_lower") end)
v1729["proj_lower"] = v1739
v1740 = R.fn("proj_repo_normalize",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1843 = R.patternArg(A,K,0,"s")

do
local v1844 = R.call(v1732,v1843)
while (R.bin(">",R.call(P["len"],v1844),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1844,R.call(P["len"],v1844)),R.num("47"))) do
v1844 = R.assign(v1844,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1844,R.num("1"),R.bin("-",R.call(P["len"],v1844),R.num("1"))))
end
if (R.bin(">=",R.call(P["len"],v1844),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1844,R.bin("-",R.call(P["len"],v1844),R.num("3")),R.call(P["len"],v1844)),".git")) then
v1844 = R.assign(v1844,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1844,R.num("1"),R.bin("-",R.call(P["len"],v1844),R.num("4"))))
end
while (R.bin(">",R.call(P["len"],v1844),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1844,R.call(P["len"],v1844)),R.num("47"))) do
v1844 = R.assign(v1844,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1844,R.num("1"),R.bin("-",R.call(P["len"],v1844),R.num("1"))))
end
if R.call(v1730,v1844,"https://") then
v1844 = R.assign(v1844,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1844,R.num("9"),R.call(P["len"],v1844)))
end
if R.call(v1730,v1844,"github.com/") then
do return R.call(v1739,v1844) end
end
do return v1844 end

end
return R.None
end end
error("no matching clause for proj_repo_normalize") end)
v1729["proj_repo_normalize"] = v1740
v1741 = R.fn("parse_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1845 = R.patternArg(A,K,0,"src")

do
local v1846 = ""
local v1847 = R.list()
local v1848 = R.list()
local v1849 = R.list()
local v1850 = ""
local v1851 = R.list()
local v1852 = R.list()
local v1853 = ""
for v1854 in R.iter(R.call(v1733,v1845)) do
if true then
local v1855 = v1854

local v1856 = R.call(v1732,v1855)
if R.bin("==",R.call(P["len"],v1856),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.num("1"),R.num("1")),"#") then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.num("1"),R.num("1")),"[") then
local v1857 = R.call(v1734,v1856,R.num("93"),R.num("2"))
if R.bin(">",v1857,R.num("0")) then
v1853 = R.assign(v1853,R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.num("2"),R.bin("-",v1857,R.num("1")))))
end
elseif (R.bin("==",v1853,"") and R.call(v1730,v1856,"module")) then
local v1858 = R.call(v1734,v1856,R.num("61"),R.num("1"))
if R.bin(">",v1858,R.num("0")) then
v1846 = R.assign(v1846,R.call(v1740,R.call(v1736,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.bin("+",v1858,R.num("1")),R.call(P["len"],v1856)))))
end
elseif (R.bin("==",v1853,"") and R.call(v1730,v1856,"targets")) then
local v1859 = R.call(v1734,v1856,R.num("61"),R.num("1"))
if R.bin(">",v1859,R.num("0")) then
for v1860 in R.iter(R.call(v1737,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.bin("+",v1859,R.num("1")),R.call(P["len"],v1856)))) do
if true then
local v1861 = v1860

R.call(P["push_back"],v1851,v1861)
end end
end
elseif (R.bin("==",v1853,"") and R.call(v1730,v1856,"target")) then
local v1862 = R.call(v1734,v1856,R.num("61"),R.num("1"))
if R.bin(">",v1862,R.num("0")) then
v1850 = R.assign(v1850,R.call(v1736,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.bin("+",v1862,R.num("1")),R.call(P["len"],v1856))))
end
elseif R.bin("==",v1853,"dependencies") then
local v1863 = R.call(v1734,v1856,R.num("61"),R.num("1"))
if R.bin(">",v1863,R.num("0")) then
local v1864 = R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.num("1"),R.bin("-",v1863,R.num("1"))))
local v1865 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.bin("+",v1863,R.num("1")),R.call(P["len"],v1856))
R.call(P["push_back"],v1847,R.list(v1864,R.call(v1740,R.call(v1738,v1865,"git")),R.call(v1738,v1865,"version"),R.call(v1738,v1865,"kind"),R.call(v1738,v1865,"entry"),R.call(v1738,v1865,"cdef")))
end
elseif R.bin("==",v1853,"replace") then
local v1866 = R.call(v1734,v1856,R.num("61"),R.num("1"))
if R.bin(">",v1866,R.num("0")) then
local v1867 = R.call(v1740,R.call(v1736,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.num("1"),R.bin("-",v1866,R.num("1")))))
local v1868 = R.call(v1736,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.bin("+",v1866,R.num("1")),R.call(P["len"],v1856)))
R.call(P["push_back"],v1848,R.list(v1867,v1868))
end
elseif R.bin("==",v1853,"workspace") then
if R.call(v1730,v1856,"members") then
local v1869 = R.call(v1734,v1856,R.num("61"),R.num("1"))
if R.bin(">",v1869,R.num("0")) then
for v1870 in R.iter(R.call(v1737,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.bin("+",v1869,R.num("1")),R.call(P["len"],v1856)))) do
if true then
local v1871 = v1870

R.call(P["push_back"],v1849,v1871)
end end
end
end
elseif R.bin("==",v1853,"external") then
local v1872 = R.call(v1734,v1856,R.num("61"),R.num("1"))
if R.bin(">",v1872,R.num("0")) then
local v1873 = R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.num("1"),R.bin("-",v1872,R.num("1"))))
local v1874 = R.call(v1736,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1856,R.bin("+",v1872,R.num("1")),R.call(P["len"],v1856)))
R.call(P["push_back"],v1852,R.list(v1873,v1874))
end
end
end end
do return R.list(v1846,v1847,v1848,v1849,v1850,v1851,v1852) end

end
return R.None
end end
error("no matching clause for parse_manifest") end)
v1729["parse_manifest"] = v1741
v1742 = R.fn("project_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1875 = R.patternArg(A,K,0,"root")

do
local v1876 = R.call(P["read_file"],R.bin("+",v1875,"/simp.toml"))
if R.call(P["is_err"],v1876) then
do return R.list() end
end
do return R.call(v1741,R.call(P["unwrap"],v1876)) end

end
return R.None
end end
error("no matching clause for project_manifest") end)
v1729["project_manifest"] = v1742
v1743 = R.fn("proj_toml_array",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1877 = R.patternArg(A,K,0,"items")

do
if R.bin("==",R.call(P["len"],v1877),R.num("0")) then
do return "[]" end
end
local v1878 = R.list()
for v1879 in R.iter(v1877) do
if true then
local v1880 = v1879

R.call(P["push_back"],v1878,R.bin("+",R.bin("+","'",v1880),"'"))
end end
do return R.bin("+",R.bin("+","[",R.call(P["join"],v1878,", ")),"]") end

end
return R.None
end end
error("no matching clause for proj_toml_array") end)
v1729["proj_toml_array"] = v1743
v1744 = R.fn("proj_find_pair",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","key"},false,false) then
local v1881 = R.patternArg(A,K,0,"items")
local v1882 = R.patternArg(A,K,1,"key")

do
for v1883 in R.iter(v1881) do
if true then
local v1884 = v1883

if R.bin("==",R.get(v1884,R.num("0")),v1882) then
do return v1884 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_find_pair") end)
v1729["proj_find_pair"] = v1744
v1745 = R.fn("project_normalized_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1885 = R.patternArg(A,K,0,"root")

do
local v1886 = R.call(P["read_file"],R.bin("+",v1885,"/simp.toml"))
if R.call(P["is_err"],v1886) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v1885))
end
local v1887 = R.call(v1741,R.call(P["unwrap"],v1886))
local v1888 = R.get(v1887,R.num("0"))
local v1889 = R.get(v1887,R.num("1"))
local v1890 = R.get(v1887,R.num("2"))
local v1891 = R.get(v1887,R.num("3"))
local v1892 = R.get(v1887,R.num("4"))
if R.bin("==",v1892,"") then
v1892 = R.assign(v1892,"luajit")
end
local v1893 = R.get(v1887,R.num("5"))
local v1894 = R.get(v1887,R.num("6"))
local v1895 = R.list(R.bin("+",R.bin("+","module = '",v1888),"'"),R.bin("+",R.bin("+","target = '",v1892),"'"),R.bin("+","targets = ",R.call(v1743,v1893)),"")
if R.bin(">",R.call(P["len"],v1889),R.num("0")) then
R.call(P["push_back"],v1895,"[dependencies]")
local v1896 = R.list()
for v1897 in R.iter(v1889) do
if true then
local v1898 = v1897

R.call(P["push_back"],v1896,R.get(v1898,R.num("0")))
end end
v1896 = R.assign(v1896,R.call(v1767,v1896))
for v1899 in R.iter(v1896) do
if true then
local v1900 = v1899

local v1901 = R.call(v1744,v1889,v1900)
R.call(P["push_back"],v1895,R.bin("+",R.bin("+","[dependencies.",v1900),"]"))
R.call(P["push_back"],v1895,R.bin("+",R.bin("+","git = '",R.get(v1901,R.num("1"))),"'"))
R.call(P["push_back"],v1895,R.bin("+",R.bin("+","version = '",R.get(v1901,R.num("2"))),"'"))
if R.bin("!=",R.get(v1901,R.num("3")),"") then
R.call(P["push_back"],v1895,R.bin("+",R.bin("+","kind = '",R.get(v1901,R.num("3"))),"'"))
end
if R.bin("!=",R.get(v1901,R.num("4")),"") then
R.call(P["push_back"],v1895,R.bin("+",R.bin("+","entry = '",R.get(v1901,R.num("4"))),"'"))
end
if (R.bin(">",R.call(P["len"],v1901),R.num("5")) and R.bin("!=",R.get(v1901,R.num("5")),"")) then
R.call(P["push_back"],v1895,R.bin("+",R.bin("+","cdef = '",R.get(v1901,R.num("5"))),"'"))
end
R.call(P["push_back"],v1895,"")
end end
end
R.call(P["push_back"],v1895,"[replace]")
local v1902 = R.list()
for v1903 in R.iter(v1890) do
if true then
local v1904 = v1903

R.call(P["push_back"],v1902,R.get(v1904,R.num("0")))
end end
v1902 = R.assign(v1902,R.call(v1767,v1902))
for v1905 in R.iter(v1902) do
if true then
local v1906 = v1905

local v1907 = R.call(v1744,v1890,v1906)
R.call(P["push_back"],v1895,R.bin("+",R.bin("+",R.bin("+",R.bin("+","'",v1906),"' = '"),R.get(v1907,R.num("1"))),"'"))
end end
if R.bin(">",R.call(P["len"],v1902),R.num("0")) then
R.call(P["push_back"],v1895,"")
end
R.call(P["push_back"],v1895,"[workspace]")
R.call(P["push_back"],v1895,R.bin("+","members = ",R.call(v1743,v1891)))
if R.bin(">",R.call(P["len"],v1894),R.num("0")) then
R.call(P["push_back"],v1895,"")
R.call(P["push_back"],v1895,"[external]")
local v1908 = R.list()
for v1909 in R.iter(v1894) do
if true then
local v1910 = v1909

R.call(P["push_back"],v1908,R.get(v1910,R.num("0")))
end end
v1908 = R.assign(v1908,R.call(v1767,v1908))
for v1911 in R.iter(v1908) do
if true then
local v1912 = v1911

local v1913 = R.call(v1744,v1894,v1912)
R.call(P["push_back"],v1895,R.bin("+",R.bin("+",R.bin("+",v1912," = '"),R.get(v1913,R.num("1"))),"'"))
end end
end
do return R.bin("+",R.call(P["join"],v1895,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for project_normalized_manifest") end)
v1729["project_normalized_manifest"] = v1745
v1746 = R.fn("project_is_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v1914 = R.patternArg(A,K,0,"path")

do
do return (not R.call(P["is_err"],R.call(P["read_file"],R.bin("+",v1914,"/simp.toml")))) end

end
return R.None
end end
error("no matching clause for project_is_dir") end)
v1729["project_is_dir"] = v1746
v1747 = R.fn("project_entry_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v1915 = R.patternArg(A,K,0,"root")

do
local v1916 = R.call(P["read_file"],R.bin("+",v1915,"/src/main.simp"))
local v1917 = R.call(P["read_file"],R.bin("+",v1915,"/src/lib.simp"))
if (not R.call(P["is_err"],v1916)) then
if (not R.call(P["is_err"],v1917)) then
do return R.bin("+",R.bin("+",R.call(P["unwrap"],v1917),"\n"),R.call(P["unwrap"],v1916)) end
end
do return R.call(P["unwrap"],v1916) end
end
if (not R.call(P["is_err"],v1917)) then
do return R.call(P["unwrap"],v1917) end
end
R.call(v295["fail"],"project has neither src/main.simp nor src/lib.simp")
do return "" end

end
return R.None
end end
error("no matching clause for project_entry_source") end)
v1729["project_entry_source"] = v1747
v1748 = R.fn("project_lookup_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"local_dirs","repo"},false,false) then
local v1918 = R.patternArg(A,K,0,"local_dirs")
local v1919 = R.patternArg(A,K,1,"repo")

do
local v1920 = R.bin("-",R.call(P["len"],v1918),R.num("1"))
while R.bin(">=",v1920,R.num("0")) do
if R.bin("==",R.get(R.get(v1918,v1920),R.num("0")),v1919) then
do return R.get(R.get(v1918,v1920),R.num("1")) end
end
v1920 = R.assign(v1920,R.bin("-",v1920,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for project_lookup_local") end)
v1729["project_lookup_local"] = v1748
v1749 = R.fn("project_parse_units",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dir","ctx"},false,false) then
local v1921 = R.patternArg(A,K,0,"src")
local v1922 = R.patternArg(A,K,1,"dir")
local v1923 = R.patternArg(A,K,2,"ctx")

do
R.call(v676["set_lex_file"],R.bin("+",v1922,"/lib.simp"))
R.call(v295["set_source_file"],R.bin("+",v1922,"/lib.simp"))
local v1924 = R.call(v676["lex"],v1921)
local v1925 = R.list(v1924,R.num("0"),false,R.list())
local v1926 = R.call(v295["parse_program"],v1925)
R.call(v758["resolve_uses"],v1926,v1922,v1923)
do return v1926 end

end
return R.None
end end
error("no matching clause for project_parse_units") end)
v1729["project_parse_units"] = v1749
v1750 = R.fn("project_local_dirs",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v1927 = R.patternArg(A,K,0,"root")
local v1928 = R.patternArg(A,K,1,"manifest")

do
local v1929 = R.list()
for v1930 in R.iter(R.get(v1928,R.num("3"))) do
if true then
local v1931 = v1930

local v1932 = R.bin("+",R.bin("+",v1927,"/"),v1931)
local v1933 = R.call(v1742,v1932)
if (R.bin(">",R.call(P["len"],v1933),R.num("0")) and R.bin("!=",R.get(v1933,R.num("0")),"")) then
R.call(P["push_back"],v1929,R.list(R.get(v1933,R.num("0")),v1932))
end
end end
for v1934 in R.iter(R.get(v1928,R.num("2"))) do
if true then
local v1935 = v1934

R.call(P["push_back"],v1929,R.list(R.get(v1935,R.num("0")),R.bin("+",R.bin("+",v1927,"/"),R.get(v1935,R.num("1")))))
end end
do return v1929 end

end
return R.None
end end
error("no matching clause for project_local_dirs") end)
v1729["project_local_dirs"] = v1750
v1751 = R.fn("proj_alloc_var",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1936 = R.patternArg(A,K,0,"ctx")
local v1937 = R.patternArg(A,K,1,"prefix")

do
local v1938 = R.get(v1936,R.num("11"))
local v1939 = R.get(v1938,R.num("0"))
R.set(v1938,R.num("0"),R.bin("+",v1939,R.num("1")))
do return R.bin("+",R.bin("+","_",v1937),R.call(R["str"],v1939)) end

end
return R.None
end end
error("no matching clause for proj_alloc_var") end)
v1729["proj_alloc_var"] = v1751
v1752 = R.fn("proj_add_prelude_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","line"},false,false) then
local v1940 = R.patternArg(A,K,0,"ctx")
local v1941 = R.patternArg(A,K,1,"line")

do
R.call(P["push_back"],R.get(v1940,R.num("15")),v1941)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_prelude_line") end)
v1729["proj_add_prelude_line"] = v1752
v1753 = R.fn("proj_add_external_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","alias","var"},false,false) then
local v1942 = R.patternArg(A,K,0,"ctx")
local v1943 = R.patternArg(A,K,1,"alias")
local v1944 = R.patternArg(A,K,2,"var")

do
R.call(P["push_back"],R.get(v1942,R.num("10")),R.list(v1943,v1944))
R.call(P["push_back"],R.get(v1942,R.num("14")),v1943)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_external_binding") end)
v1729["proj_add_external_binding"] = v1753
v1754 = R.fn("proj_lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1945 = R.patternArg(A,K,0,"s")

do
local v1946 = R.list()
R.call(P["push_back"],v1946,"\"")
local v1947 = R.num("1")
local v1948 = R.call(P["len"],v1945)
while R.bin("<=",v1947,v1948) do
local v1949 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1945,v1947)
if R.bin("==",v1949,R.num("34")) then
R.call(P["push_back"],v1946,"\\\"")
elseif R.bin("==",v1949,R.num("92")) then
R.call(P["push_back"],v1946,"\\\\")
elseif R.bin("==",v1949,R.num("10")) then
R.call(P["push_back"],v1946,"\\n")
elseif R.bin("==",v1949,R.num("13")) then
R.call(P["push_back"],v1946,"\\r")
elseif R.bin("==",v1949,R.num("9")) then
R.call(P["push_back"],v1946,"\\t")
else
R.call(P["push_back"],v1946,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1945,v1947,v1947))
end
v1947 = R.assign(v1947,R.bin("+",v1947,R.num("1")))
end
R.call(P["push_back"],v1946,"\"")
do return R.call(P["join"],v1946,"") end

end
return R.None
end end
error("no matching clause for proj_lua_quote") end)
v1729["proj_lua_quote"] = v1754
v1755 = R.fn("proj_install_lua_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","ctx"},false,false) then
local v1950 = R.patternArg(A,K,0,"alias")
local v1951 = R.patternArg(A,K,1,"dir")
local v1952 = R.patternArg(A,K,2,"entry")
local v1953 = R.patternArg(A,K,3,"ctx")

do
if ((((R.bin("==",v1952,"") or R.bin("<",R.call(P["len"],v1952),R.num("4"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1952,R.bin("-",R.call(P["len"],v1952),R.num("3")),R.call(P["len"],v1952)),".lua")) or R.bin(">=",R.call(v1735,v1952,".."),R.num("0"))) or R.call(v1730,v1952,"/")) then
R.call(v295["fail"],R.bin("+","invalid Lua entry ",v1952))
end
local v1954 = R.bin("+",R.bin("+",v1951,"/"),v1952)
local v1955 = R.call(P["read_file"],v1954)
if R.call(P["is_err"],v1955) then
R.call(v295["fail"],R.bin("+","missing Lua dependency entry ",v1954))
end
local v1956 = R.call(P["unwrap"],v1955)
if R.call(v1730,v1956,"#!") then
v1956 = R.assign(v1956,R.bin("+","--",v1956))
end
local v1957 = R.call(v1751,v1953,"dep")
R.call(v1753,v1953,v1950,v1957)
R.call(v1752,v1953,R.bin("+",R.bin("+","local ",v1957)," = {__module=true}"))
R.call(v1752,v1953,"do")
R.call(v1752,v1953,"    local loader = loadstring or load")
R.call(v1752,v1953,R.bin("+",R.bin("+",R.bin("+",R.bin("+","    local chunk = assert(loader(",R.call(v1754,v1956)),", "),R.call(v1754,R.bin("+",R.bin("+",R.bin("+","@",v1950),"/"),v1952))),"))"))
R.call(v1752,v1953,"    local value = chunk()")
R.call(v1752,v1953,"    assert(type(value) == 'table' or type(value) == 'function', 'Lua entry must return a table or function')")
R.call(v1752,v1953,"    if type(value) == 'function' then value = {default = value} end")
R.call(v1752,v1953,R.bin("+",R.bin("+","    for k, v in pairs(value) do ",v1957),"[tostring(k)] = v end"))
R.call(v1752,v1953,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_lua_dep") end)
v1729["proj_install_lua_dep"] = v1755
v1756 = R.fn("proj_c_has",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","sub"},false,false) then
local v1958 = R.patternArg(A,K,0,"s")
local v1959 = R.patternArg(A,K,1,"sub")

do
do return R.bin(">=",R.call(v1735,v1958,v1959),R.num("0")) end

end
return R.None
end end
error("no matching clause for proj_c_has") end)
v1729["proj_c_has"] = v1756
v1757 = R.fn("proj_c_first_word",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1960 = R.patternArg(A,K,0,"s")

do
local v1961 = R.num("1")
local v1962 = R.list()
while R.bin("<=",v1961,R.call(P["len"],v1960)) do
local v1963 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1960,v1961)
if (((R.bin(">=",v1963,R.num("65")) and R.bin("<=",v1963,R.num("90"))) or (R.bin(">=",v1963,R.num("97")) and R.bin("<=",v1963,R.num("122")))) or R.bin("==",v1963,R.num("95"))) then
R.call(P["push_back"],v1962,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1960,v1961,v1961))
v1961 = R.assign(v1961,R.bin("+",v1961,R.num("1")))
else
break
end
end
do return R.call(P["join"],v1962,"") end

end
return R.None
end end
error("no matching clause for proj_c_first_word") end)
v1729["proj_c_first_word"] = v1757
v1758 = R.fn("proj_c_skip_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1964 = R.patternArg(A,K,0,"s")

do
local v1965 = R.call(v1757,v1964)
do return (((((((((((((((R.bin("==",v1965,"if") or R.bin("==",v1965,"for")) or R.bin("==",v1965,"while")) or R.bin("==",v1965,"switch")) or R.bin("==",v1965,"return")) or R.bin("==",v1965,"else")) or R.bin("==",v1965,"sizeof")) or R.bin("==",v1965,"typedef")) or R.bin("==",v1965,"struct")) or R.bin("==",v1965,"enum")) or R.bin("==",v1965,"union")) or R.bin("==",v1965,"static")) or R.call(v1730,v1964,"#")) or R.call(v1730,v1964,"//")) or R.call(v1730,v1964,"/*")) or R.call(v1730,v1964,"*")) end

end
return R.None
end end
error("no matching clause for proj_c_skip_line") end)
v1729["proj_c_skip_line"] = v1758
v1759 = R.fn("proj_c_type",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"words"},false,false) then
local v1966 = R.patternArg(A,K,0,"words")

do
local v1967 = R.bin("+",R.bin("+"," ",v1966)," ")
if (R.call(v1756,v1967," char ") and R.call(v1756,v1967,"*")) then
do return R.list("const char *","string") end
end
if R.call(v1756,v1967," void ") then
do return R.list("void","void") end
end
if R.call(v1756,v1967," double ") then
do return R.list("double","number") end
end
if R.call(v1756,v1967," float ") then
do return R.list("float","number") end
end
if R.call(v1756,v1967," long long ") then
do return R.list("long long","integer") end
end
if R.call(v1756,v1967," unsigned long ") then
do return R.list("unsigned long","integer") end
end
if R.call(v1756,v1967," unsigned int ") then
do return R.list("unsigned int","integer") end
end
if R.call(v1756,v1967," unsigned ") then
do return R.list("unsigned int","integer") end
end
if R.call(v1756,v1967," long ") then
do return R.list("long","integer") end
end
if R.call(v1756,v1967," short ") then
do return R.list("short","integer") end
end
if R.call(v1756,v1967," size_t ") then
do return R.list("size_t","integer") end
end
if R.call(v1756,v1967," int ") then
do return R.list("int","integer") end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_c_type") end)
v1729["proj_c_type"] = v1759
v1760 = R.fn("proj_c_parse_param",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"param"},false,false) then
local v1968 = R.patternArg(A,K,0,"param")

do
local v1969 = R.call(v1732,v1968)
if (R.bin("==",v1969,"") or R.bin("==",v1969,"void")) then
do return R.list() end
end
local v1970 = R.call(v1759,v1969)
if R.bin("==",R.call(P["len"],v1970),R.num("0")) then
R.call(v295["fail"],R.bin("+","unsupported C parameter type ",v1969))
end
do return v1970 end

end
return R.None
end end
error("no matching clause for proj_c_parse_param") end)
v1729["proj_c_parse_param"] = v1760
v1761 = R.fn("proj_c_parse_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v1971 = R.patternArg(A,K,0,"line")

do
local v1972 = R.call(v1732,v1971)
if (R.bin("==",R.call(P["len"],v1972),R.num("0")) or R.call(v1758,v1972)) then
do return R.list() end
end
local v1973 = R.call(v1734,v1972,R.num("40"),R.num("1"))
if R.bin("<=",v1973,R.num("1")) then
do return R.list() end
end
local v1974 = R.bin("-",v1973,R.num("1"))
while (R.bin(">=",v1974,R.num("1")) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1972,v1974),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1972,v1974),R.num("9")))) do
v1974 = R.assign(v1974,R.bin("-",v1974,R.num("1")))
end
local v1975 = v1974
while R.bin(">=",v1975,R.num("1")) do
local v1976 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1972,v1975)
if ((((R.bin(">=",v1976,R.num("65")) and R.bin("<=",v1976,R.num("90"))) or (R.bin(">=",v1976,R.num("97")) and R.bin("<=",v1976,R.num("122")))) or (R.bin(">=",v1976,R.num("48")) and R.bin("<=",v1976,R.num("57")))) or R.bin("==",v1976,R.num("95"))) then
v1975 = R.assign(v1975,R.bin("-",v1975,R.num("1")))
else
break
end
end
local v1977 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1972,R.bin("+",v1975,R.num("1")),v1974)
if R.bin("==",v1977,"") then
do return R.list() end
end
local v1978 = R.call(v1734,v1972,R.num("41"),R.bin("+",v1973,R.num("1")))
if R.bin("<",v1978,R.num("0")) then
do return R.list() end
end
local v1979 = R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1972,R.bin("+",v1978,R.num("1")),R.call(P["len"],v1972)))
if ((R.bin("!=",v1979,"") and (not R.call(v1730,v1979,"{"))) and (not R.call(v1730,v1979,";"))) then
do return R.list() end
end
local v1980 = R.call(v1759,R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1972,R.num("1"),v1975)))
if R.bin("==",R.call(P["len"],v1980),R.num("0")) then
do return R.list() end
end
local v1981 = R.list()
local v1982 = R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1972,R.bin("+",v1973,R.num("1")),R.bin("-",v1978,R.num("1"))))
if (R.bin("!=",v1982,"") and R.bin("!=",v1982,"void")) then
local v1983 = R.num("1")
local v1984 = R.num("1")
while R.bin("<=",v1984,R.call(P["len"],v1982)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1982,v1984),R.num("44")) then
local v1985 = R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1982,v1983,R.bin("-",v1984,R.num("1"))))
if R.bin("!=",v1985,"") then
R.call(P["push_back"],v1981,R.call(v1760,v1985))
end
v1983 = R.assign(v1983,R.bin("+",v1984,R.num("1")))
end
v1984 = R.assign(v1984,R.bin("+",v1984,R.num("1")))
end
local v1986 = R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1982,v1983,R.call(P["len"],v1982)))
if R.bin("!=",v1986,"") then
R.call(P["push_back"],v1981,R.call(v1760,v1986))
end
end
do return R.list(v1977,R.get(v1980,R.num("0")),R.get(v1980,R.num("1")),v1981) end

end
return R.None
end end
error("no matching clause for proj_c_parse_line") end)
v1729["proj_c_parse_line"] = v1761
v1762 = R.fn("proj_c_functions",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v1987 = R.patternArg(A,K,0,"src")

do
local v1988 = R.list()
local v1989 = R.list()
for v1990 in R.iter(R.call(v1733,v1987)) do
if true then
local v1991 = v1990

local v1992 = R.call(v1761,v1991)
if (R.bin(">",R.call(P["len"],v1992),R.num("0")) and (not R.call(v1731,v1989,R.get(v1992,R.num("0"))))) then
R.call(P["push_back"],v1989,R.get(v1992,R.num("0")))
R.call(P["push_back"],v1988,v1992)
end
end end
do return v1988 end

end
return R.None
end end
error("no matching clause for proj_c_functions") end)
v1729["proj_c_functions"] = v1762
v1763 = R.fn("proj_install_c_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","cdef_extra","ctx"},false,false) then
local v1993 = R.patternArg(A,K,0,"alias")
local v1994 = R.patternArg(A,K,1,"dir")
local v1995 = R.patternArg(A,K,2,"entry")
local v1996 = R.patternArg(A,K,3,"cdef_extra")
local v1997 = R.patternArg(A,K,4,"ctx")

do
if ((((R.bin("==",v1995,"") or R.bin("<",R.call(P["len"],v1995),R.num("3"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1995,R.bin("-",R.call(P["len"],v1995),R.num("1")),R.call(P["len"],v1995)),".c")) or R.bin(">=",R.call(v1735,v1995,".."),R.num("0"))) or R.call(v1730,v1995,"/")) then
R.call(v295["fail"],R.bin("+","invalid C entry ",v1995))
end
local v1998 = R.bin("+",R.bin("+",v1994,"/"),v1995)
local v1999 = R.call(P["read_file"],v1998)
if R.call(P["is_err"],v1999) then
R.call(v295["fail"],R.bin("+","missing C dependency entry ",v1998))
end
local v2000 = R.call(P["unwrap"],v1999)
local v2001 = R.call(v1762,v2000)
if R.bin("==",R.call(P["len"],v2001),R.num("0")) then
R.call(v295["fail"],R.bin("+","no C functions found in ",v1998))
end
local v2002 = R.bin("+",R.bin("+",R.call(v1777),"/c/"),R.call(R["sha256"],v2000))
R.call(R["make_dir"],v2002)
local v2003 = R.bin("+",v2002,"/lib.so")
if (not R.call(R["path_exists"],v2003)) then
local v2004 = R.call(v1776,"CC")
if R.bin("==",v2004,"") then
v2004 = R.assign(v2004,"cc")
end
local v2005 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v2004," -shared -fPIC -O2 -o "),R.call(R["shell_quote"],v2003))," "),R.call(R["shell_quote"],v1998))," -lm")
local v2006 = R.call(R["run_command"],v2005)
if R.bin("!=",R.get(v2006,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v2002)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","compile C dependency ",v1993),": "),R.call(v1732,R.get(v2006,R.num("1")))))
end
end
local v2007 = R.list()
for v2008 in R.iter(v2001) do
if true then
local v2009 = v2008

local v2010 = R.list()
for v2011 in R.iter(R.get(v2009,R.num("3"))) do
if true then
local v2012 = v2011

R.call(P["push_back"],v2010,R.get(v2012,R.num("0")))
end end
if R.bin("==",R.call(P["len"],v2010),R.num("0")) then
R.call(P["push_back"],v2010,"void")
end
R.call(P["push_back"],v2007,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.get(v2009,R.num("1"))," "),R.get(v2009,R.num("0"))),"("),R.call(P["join"],v2010,", ")),");"))
end end
if R.bin("!=",v1996,"") then
v2007 = R.assign(v2007,R.list(v1996))
end
local v2013 = R.call(P["join"],v2007,"\n")
local v2014 = R.call(v1751,v1997,"dep")
R.call(v1753,v1997,v1993,v2014)
R.call(v1752,v1997,R.bin("+",R.bin("+","local ",v2014)," = {__module=true}"))
R.call(v1752,v1997,"do")
R.call(v1752,v1997,"    local ok, ffi = pcall(require, 'ffi')")
R.call(v1752,v1997,"    assert(ok, 'C dependency requires LuaJIT FFI')")
R.call(v1752,v1997,R.bin("+",R.bin("+","    ffi.cdef(",R.call(v1754,v2013)),")"))
R.call(v1752,v1997,R.bin("+",R.bin("+","    local lib = ffi.load(",R.call(v1754,v2003)),")"))
R.call(v1752,v1997,"    local function wrap(name)")
R.call(v1752,v1997,"        return function(...) return R.cvalue(lib[name](R.cargs(...))) end")
R.call(v1752,v1997,"    end")
for v2015 in R.iter(v2001) do
if true then
local v2016 = v2015

R.call(v1752,v1997,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    ",v2014),"[\""),R.get(v2016,R.num("0"))),"\"] = wrap(\""),R.get(v2016,R.num("0"))),"\")"))
end end
R.call(v1752,v1997,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_c_dep") end)
v1729["proj_install_c_dep"] = v1763
v1764 = R.fn("project_load_packages",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","ctx"},false,false) then
local v2017 = R.patternArg(A,K,0,"root")
local v2018 = R.patternArg(A,K,1,"manifest")
local v2019 = R.patternArg(A,K,2,"ctx")

do
local v2020 = R.call(v1750,v2017,v2018)
local v2021 = R.call(P["read_file"],R.bin("+",v2017,"/simp.lock"))
local v2022 = ""
if (not R.call(P["is_err"],v2021)) then
v2022 = R.assign(v2022,R.call(P["unwrap"],v2021))
end
local v2023 = R.list()
for v2024 in R.iter(R.get(v2018,R.num("1"))) do
if true then
local v2025 = v2024

local v2026 = R.get(v2025,R.num("0"))
local v2027 = R.get(v2025,R.num("1"))
local v2028 = R.get(v2025,R.num("2"))
local v2029 = R.get(v2025,R.num("3"))
local v2030 = R.get(v2025,R.num("4"))
local v2031 = ""
if R.bin(">",R.call(P["len"],v2025),R.num("5")) then
v2031 = R.assign(v2031,R.get(v2025,R.num("5")))
end
local v2032 = R.call(v1748,v2020,v2027)
if R.bin("==",v2032,"") then
local v2033 = R.call(v1784,v2022,v2027,v2028)
local v2034 = R.call(v1783,v2027,v2028,v2033)
v2032 = R.assign(v2032,R.get(v2034,R.num("0")))
end
if R.bin("==",v2029,"lua") then
R.call(v1755,v2026,v2032,v2030,v2019)
elseif R.bin("==",v2029,"c") then
R.call(v1763,v2026,v2032,v2030,v2031,v2019)
else
local v2035 = R.call(P["read_file"],R.bin("+",v2032,"/src/lib.simp"))
if R.call(P["is_err"],v2035) then
R.call(v295["fail"],R.bin("+",R.bin("+","missing package source ",v2032),"/src/lib.simp"))
end
R.call(P["push_back"],R.get(v2019,R.num("14")),v2026)
R.call(P["push_back"],v2023,R.list(v2026,R.bin("+",v2032,"/src"),R.call(P["unwrap"],v2035)))
end
end end
for v2036 in R.iter(R.get(v2018,R.num("6"))) do
if true then
local v2037 = v2036

local v2038 = R.get(v2037,R.num("0"))
local v2039 = R.get(v2037,R.num("1"))
local v2040 = R.call(v1751,v2019,"dep")
R.call(v1753,v2019,v2038,v2040)
R.call(v1752,v2019,R.bin("+",R.bin("+","local ",v2040)," = {__module=true}"))
R.call(v1752,v2019,"do")
R.call(v1752,v2019,"    local x = _G")
local v2041 = R.list()
local v2042 = R.num("1")
local v2043 = R.num("1")
while R.bin("<=",v2043,R.call(P["len"],v2039)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2039,v2043),R.num("46")) then
R.call(P["push_back"],v2041,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2039,v2042,R.bin("-",v2043,R.num("1"))))
v2042 = R.assign(v2042,R.bin("+",v2043,R.num("1")))
end
v2043 = R.assign(v2043,R.bin("+",v2043,R.num("1")))
end
R.call(P["push_back"],v2041,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2039,v2042,R.call(P["len"],v2039)))
for v2044 in R.iter(v2041) do
if true then
local v2045 = v2044

R.call(v1752,v2019,R.bin("+",R.bin("+","    x = x[",R.call(v1754,v2045)),"]"))
end end
R.call(v1752,v2019,R.bin("+",R.bin("+","    for k, v in pairs(x) do ",v2040),"[tostring(k)] = v end"))
R.call(v1752,v2019,"end")
end end
for v2046 in R.iter(v2023) do
if true then
local v2047 = v2046

local v2048 = R.call(v1749,R.get(v2047,R.num("2")),R.get(v2047,R.num("1")),v2019)
R.call(P["push_back"],R.get(v2019,R.num("3")),R.list(R.get(v2047,R.num("0")),v2048,R.get(v2047,R.num("2"))))
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_load_packages") end)
v1729["project_load_packages"] = v1764
v1765 = R.fn("proj_hex32",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v2049 = R.patternArg(A,K,0,"n")

do
local v2050 = ""
local v2051 = R.num("0")
while R.bin("<",v2051,R.num("8")) do
local v2052 = R.bin("%",v2049,R.num("16"))
v2050 = R.assign(v2050,R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v2052,R.num("1")),R.bin("+",v2052,R.num("1"))),v2050))
v2049 = R.assign(v2049,R.bin("/",R.bin("-",v2049,v2052),R.num("16")))
v2051 = R.assign(v2051,R.bin("+",v2051,R.num("1")))
end
do return v2050 end

end
return R.None
end end
error("no matching clause for proj_hex32") end)
v1729["proj_hex32"] = v1765
v1766 = R.fn("proj_hash_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2053 = R.patternArg(A,K,0,"s")

do
local v2054 = R.num("5381")
local v2055 = R.num("1")
local v2056 = R.call(P["len"],v2053)
while R.bin("<=",v2055,v2056) do
v2054 = R.assign(v2054,R.bin("%",R.bin("+",R.bin("*",v2054,R.num("33")),R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2053,v2055)),R.num("2147483648")))
v2055 = R.assign(v2055,R.bin("+",v2055,R.num("1")))
end
do return R.call(v1765,v2054) end

end
return R.None
end end
error("no matching clause for proj_hash_text") end)
v1729["proj_hash_text"] = v1766
v1767 = R.fn("proj_sorted_strings",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v2057 = R.patternArg(A,K,0,"items")

do
local v2058 = R.list()
for v2059 in R.iter(v2057) do
if true then
local v2060 = v2059

R.call(P["push_back"],v2058,v2060)
end end
local v2061 = R.list()
while R.bin(">",R.call(P["len"],v2058),R.num("0")) do
local v2062 = R.num("0")
local v2063 = R.num("1")
while R.bin("<",v2063,R.call(P["len"],v2058)) do
if R.bin("<",R.get(v2058,v2063),R.get(v2058,v2062)) then
v2062 = R.assign(v2062,v2063)
end
v2063 = R.assign(v2063,R.bin("+",v2063,R.num("1")))
end
R.call(P["push_back"],v2061,R.get(v2058,v2062))
R.call(P["remove"],v2058,v2062)
end
do return v2061 end

end
return R.None
end end
error("no matching clause for proj_sorted_strings") end)
v1729["proj_sorted_strings"] = v1767
v1768 = R.fn("proj_hash_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2064 = R.patternArg(A,K,0,"name")

do
do return ((((R.bin("==",v2064,".git") or R.bin("==",v2064,"simp.lock")) or R.bin("==",v2064,"vendor")) or R.bin("==",v2064,"dist")) or R.bin("==",v2064,"target")) end

end
return R.None
end end
error("no matching clause for proj_hash_ignored") end)
v1729["proj_hash_ignored"] = v1768
v1769 = R.fn("proj_is_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2065 = R.patternArg(A,K,0,"name")

do
do return ((R.call(v1768,v2065) or R.bin("==",v2065,".simp")) or R.call(v1730,v2065,".simp-")) end

end
return R.None
end end
error("no matching clause for proj_is_ignored") end)
v1729["proj_is_ignored"] = v1769
v1770 = R.fn("proj_tree_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v2066 = R.patternArg(A,K,0,"dir")

do
local v2067 = R.list()
R.call(v1771,v2066,"",v2067)
do return R.call(R["sha256"],R.call(P["join"],v2067,"")) end

end
return R.None
end end
error("no matching clause for proj_tree_hash") end)
v1729["proj_tree_hash"] = v1770
v1771 = R.fn("proj_tree_hash_walk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v2068 = R.patternArg(A,K,0,"dir")
local v2069 = R.patternArg(A,K,1,"base")
local v2070 = R.patternArg(A,K,2,"out")

do
for v2071 in R.iter(R.call(v1767,R.call(R["list_dir"],v2068))) do
if true then
local v2072 = v2071

if (not R.call(v1768,v2072)) then
local v2073 = R.bin("+",R.bin("+",v2068,"/"),v2072)
local v2074 = v2072
if R.bin("!=",v2069,"") then
v2074 = R.assign(v2074,R.bin("+",R.bin("+",v2069,"/"),v2072))
end
local v2075 = R.call(P["read_file"],v2073)
if R.call(P["is_err"],v2075) then
R.call(v1771,v2073,v2074,v2070)
else
R.call(P["push_back"],v2070,R.bin("+",R.bin("+",v2074,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),R.call(R["sha256"],R.call(P["unwrap"],v2075),true)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_tree_hash_walk") end)
v1729["proj_tree_hash_walk"] = v1771
v1772 = R.fn("proj_collect_file_hashes",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v2076 = R.patternArg(A,K,0,"dir")
local v2077 = R.patternArg(A,K,1,"base")
local v2078 = R.patternArg(A,K,2,"out")

do
for v2079 in R.iter(R.call(v1767,R.call(R["list_dir"],v2076))) do
if true then
local v2080 = v2079

if (not R.call(v1769,v2080)) then
local v2081 = R.bin("+",R.bin("+",v2076,"/"),v2080)
local v2082 = v2080
if R.bin("!=",v2077,"") then
v2082 = R.assign(v2082,R.bin("+",R.bin("+",v2077,"/"),v2080))
end
local v2083 = R.call(P["read_file"],v2081)
if R.call(P["is_err"],v2083) then
R.call(v1772,v2081,v2082,v2078)
else
R.call(P["push_back"],v2078,R.list(v2082,R.call(R["sha256"],R.call(P["unwrap"],v2083))))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_collect_file_hashes") end)
v1729["proj_collect_file_hashes"] = v1772
v1773 = R.fn("proj_copy_tree",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dst"},false,false) then
local v2084 = R.patternArg(A,K,0,"src")
local v2085 = R.patternArg(A,K,1,"dst")

do
R.call(R["make_dir"],v2085)
for v2086 in R.iter(R.call(R["list_dir"],v2084)) do
if true then
local v2087 = v2086

if (not R.call(v1769,v2087)) then
local v2088 = R.bin("+",R.bin("+",v2084,"/"),v2087)
local v2089 = R.bin("+",R.bin("+",v2085,"/"),v2087)
local v2090 = R.call(P["read_file"],v2088)
if R.call(P["is_err"],v2090) then
R.call(v1773,v2088,v2089)
else
R.call(P["unwrap"],R.call(P["write_file"],v2089,R.call(P["unwrap"],v2090)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_copy_tree") end)
v1729["proj_copy_tree"] = v1773
v1774 = R.fn("proj_pair_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pairs","key"},false,false) then
local v2091 = R.patternArg(A,K,0,"pairs")
local v2092 = R.patternArg(A,K,1,"key")

do
for v2093 in R.iter(v2091) do
if true then
local v2094 = v2093

if R.bin("==",R.get(v2094,R.num("0")),v2092) then
do return R.get(v2094,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_pair_find") end)
v1729["proj_pair_find"] = v1774
v1775 = R.fn("proj_hash_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version"},false,false) then
local v2095 = R.patternArg(A,K,0,"hashes")
local v2096 = R.patternArg(A,K,1,"repo")
local v2097 = R.patternArg(A,K,2,"version")

do
for v2098 in R.iter(v2095) do
if true then
local v2099 = v2098

if R.bin("==",R.get(v2099,R.num("0")),v2096) then
for v2100 in R.iter(R.get(v2099,R.num("1"))) do
if true then
local v2101 = v2100

if R.bin("==",R.get(v2101,R.num("0")),v2097) then
do return R.get(v2101,R.num("1")) end
end
end end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_hash_find") end)
v1729["proj_hash_find"] = v1775
v1776 = R.fn("proj_env_value",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2102 = R.patternArg(A,K,0,"name")

do
local v2103 = R.call(P["env"],v2102)
if R.call(P["is_some"],v2103) then
do return R.call(P["unwrap"],v2103) end
end
do return "" end

end
return R.None
end end
error("no matching clause for proj_env_value") end)
v1729["proj_env_value"] = v1776
v1777 = R.fn("proj_cache_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v2104 = R.call(v1776,"SIMP_CACHE")
if R.bin("==",v2104,"") then
local v2105 = R.call(v1776,"HOME")
if R.bin("!=",v2105,"") then
v2104 = R.assign(v2104,R.bin("+",v2105,"/.cache/simp/mod"))
else
v2104 = R.assign(v2104,".simp-cache/mod")
end
end
if (not R.call(v1730,v2104,"/")) then
v2104 = R.assign(v2104,R.bin("+",R.bin("+",R.call(R["cwd"]),"/"),v2104))
end
do return v2104 end

end
return R.None
end end
error("no matching clause for proj_cache_root") end)
v1729["proj_cache_root"] = v1777
v1778 = R.fn("proj_repo_url",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v2106 = R.patternArg(A,K,0,"repo")

do
if R.call(v1730,v2106,"github.com/") then
do return R.bin("+","https://",v2106) end
end
if (R.call(v1730,v2106,"https://") or R.call(v1730,v2106,"file:///")) then
do return v2106 end
end
R.call(v295["fail"],R.bin("+","unsupported module URL ",v2106))
do return "" end

end
return R.None
end end
error("no matching clause for proj_repo_url") end)
v1729["proj_repo_url"] = v1778
v1779 = R.fn("proj_valid_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"version"},false,false) then
local v2107 = R.patternArg(A,K,0,"version")

do
if (R.bin("<",R.call(P["len"],v2107),R.num("2")) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2107,R.num("1")),R.num("118"))) then
do return false end
end
local v2108 = R.num("2")
local v2109 = false
while R.bin("<=",v2108,R.call(P["len"],v2107)) do
local v2110 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2107,v2108)
if (R.bin(">=",v2110,R.num("48")) and R.bin("<=",v2110,R.num("57"))) then
v2109 = R.assign(v2109,true)
elseif (not (((((R.bin(">=",v2110,R.num("65")) and R.bin("<=",v2110,R.num("90"))) or (R.bin(">=",v2110,R.num("97")) and R.bin("<=",v2110,R.num("122")))) or R.bin("==",v2110,R.num("46"))) or R.bin("==",v2110,R.num("45"))) or R.bin("==",v2110,R.num("43")))) then
do return false end
end
v2108 = R.assign(v2108,R.bin("+",v2108,R.num("1")))
end
do return v2109 end

end
return R.None
end end
error("no matching clause for proj_valid_version") end)
v1729["proj_valid_version"] = v1779
v1780 = R.fn("proj_clean_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v2111 = R.patternArg(A,K,0,"dir")

do
for v2112 in R.iter(R.call(R["list_dir"],v2111)) do
if true then
local v2113 = v2112

local v2114 = R.bin("+",R.bin("+",v2111,"/"),v2113)
if R.call(v1768,v2113) then
R.call(R["remove_tree"],v2114)
else
local v2115 = R.call(P["read_file"],v2114)
if R.call(P["is_err"],v2115) then
R.call(v1780,v2114)
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_clean_ignored") end)
v1729["proj_clean_ignored"] = v1780
v1781 = R.fn("proj_run",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"cmd","what"},false,false) then
local v2116 = R.patternArg(A,K,0,"cmd")
local v2117 = R.patternArg(A,K,1,"what")

do
local v2118 = R.call(R["run_command"],v2116)
if R.bin("!=",R.get(v2118,R.num("0")),R.num("0")) then
R.call(v295["fail"],R.bin("+",R.bin("+",v2117,": "),R.call(v1732,R.get(v2118,R.num("1")))))
end
do return R.call(v1732,R.get(v2118,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_run") end)
v1729["proj_run"] = v1781
v1782 = R.fn("proj_check_cached_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"entry","src","expected"},false,false) then
local v2119 = R.patternArg(A,K,0,"entry")
local v2120 = R.patternArg(A,K,1,"src")
local v2121 = R.patternArg(A,K,2,"expected")

do
local v2122 = R.call(P["read_file"],R.bin("+",v2119,"/sha256"))
if R.call(P["is_err"],v2122) then
R.call(v295["fail"],"corrupt module cache: missing hash")
end
local v2123 = R.call(v1732,R.call(P["unwrap"],v2122))
local v2124 = R.call(v1770,v2120)
if R.bin("!=",v2123,v2124) then
R.call(v295["fail"],"corrupt module cache: hash mismatch")
end
if (R.bin("!=",v2121,"") and R.bin("!=",v2121,v2124)) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2121),", got "),v2124))
end
do return R.list(v2120,v2124) end

end
return R.None
end end
error("no matching clause for proj_check_cached_module") end)
v1729["proj_check_cached_module"] = v1782
v1783 = R.fn("proj_fetch_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo","version","expected"},false,false) then
local v2125 = R.patternArg(A,K,0,"repo")
local v2126 = R.patternArg(A,K,1,"version")
local v2127 = R.patternArg(A,K,2,"expected")

do
if (not R.call(v1779,v2126)) then
R.call(v295["fail"],R.bin("+","invalid module version ",v2126))
end
local v2128 = R.call(v1778,v2125)
local v2129 = R.call(R["sha256"],R.bin("+",R.bin("+",v2128,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),v2126))
local v2130 = R.call(v1777)
R.call(R["make_dir"],v2130)
local v2131 = R.bin("+",R.bin("+",v2130,"/"),v2129)
local v2132 = R.bin("+",v2131,"/src")
if R.call(R["path_exists"],v2131) then
do return R.call(v1782,v2131,v2132,v2127) end
end
local v2133 = R.bin("+",R.bin("+",v2130,"/.fetch-"),v2129)
if R.call(R["path_exists"],v2133) then
R.call(R["remove_tree"],v2133)
end
R.call(R["make_dir"],v2133)
local v2134 = R.bin("+",v2133,"/src")
local v2135 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","git -c core.hooksPath=/dev/null clone --quiet --depth 1 --branch ",R.call(R["shell_quote"],v2126))," --single-branch "),R.call(R["shell_quote"],v2128))," "),R.call(R["shell_quote"],v2134))
local v2136 = R.call(R["run_command"],v2135)
if R.bin("!=",R.get(v2136,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v2133)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","fetch ",v2125),"@"),v2126),": "),R.call(v1732,R.get(v2136,R.num("1")))))
end
R.call(v1780,v2134)
if R.call(R["path_exists"],R.bin("+",v2134,"/.git")) then
R.call(R["remove_tree"],R.bin("+",v2134,"/.git"))
end
local v2137 = R.call(v1770,v2134)
if (R.bin("!=",v2127,"") and R.bin("!=",v2127,v2137)) then
R.call(R["remove_tree"],v2133)
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2127),", got "),v2137))
end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2133,"/sha256"),v2137))
local v2138 = R.call(R["run_command"],R.bin("+",R.bin("+",R.bin("+","mv ",R.call(R["shell_quote"],v2133))," "),R.call(R["shell_quote"],v2131)))
if R.bin("!=",R.get(v2138,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v2133)
if R.call(R["path_exists"],v2131) then
do return R.call(v1782,v2131,v2132,v2127) end
end
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","cannot install module cache ",v2125),"@"),v2126),": "),R.call(v1732,R.get(v2138,R.num("1")))))
end
do return R.list(v2132,v2137) end

end
return R.None
end end
error("no matching clause for proj_fetch_module") end)
v1729["proj_fetch_module"] = v1783
v1784 = R.fn("proj_lock_get_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lock","repo","version"},false,false) then
local v2139 = R.patternArg(A,K,0,"lock")
local v2140 = R.patternArg(A,K,1,"repo")
local v2141 = R.patternArg(A,K,2,"version")

do
if R.bin("==",v2139,"") then
do return "" end
end
local v2142 = R.bin("+",R.bin("+","\"",v2140),"\": {")
local v2143 = R.call(v1735,v2139,v2142)
if R.bin("<",v2143,R.num("0")) then
do return "" end
end
local v2144 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2139,R.bin("+",v2143,R.call(P["len"],v2142)),R.call(P["len"],v2139))
local v2145 = R.bin("+",R.bin("+","\"",v2141),"\": \"")
local v2146 = R.call(v1735,v2144,v2145)
if R.bin("<",v2146,R.num("0")) then
do return "" end
end
local v2147 = R.bin("+",v2146,R.call(P["len"],v2145))
local v2148 = R.call(v1734,v2144,R.num("34"),v2147)
if R.bin("<",v2148,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2144,v2147,R.bin("-",v2148,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_lock_get_hash") end)
v1729["proj_lock_get_hash"] = v1784
v1785 = R.fn("proj_cmp_num_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v2149 = R.patternArg(A,K,0,"a")
local v2150 = R.patternArg(A,K,1,"b")

do
local v2151 = R.num("1")
while (R.bin("<",v2151,R.call(P["len"],v2149)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2149,v2151),R.num("48"))) do
v2151 = R.assign(v2151,R.bin("+",v2151,R.num("1")))
end
local v2152 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2149,v2151,R.call(P["len"],v2149))
local v2153 = R.num("1")
while (R.bin("<",v2153,R.call(P["len"],v2150)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2150,v2153),R.num("48"))) do
v2153 = R.assign(v2153,R.bin("+",v2153,R.num("1")))
end
local v2154 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2150,v2153,R.call(P["len"],v2150))
if R.bin("!=",R.call(P["len"],v2152),R.call(P["len"],v2154)) then
if R.bin(">",R.call(P["len"],v2152),R.call(P["len"],v2154)) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end
end
if R.bin("==",v2152,v2154) then
do return R.num("0") end
end
if R.bin(">",v2152,v2154) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_cmp_num_text") end)
v1729["proj_cmp_num_text"] = v1785
v1786 = R.fn("proj_version_gt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v2155 = R.patternArg(A,K,0,"a")
local v2156 = R.patternArg(A,K,1,"b")

do
if R.bin("==",v2156,"") then
do return true end
end
if R.bin("==",v2155,v2156) then
do return false end
end
local v2157 = v2155
if (R.bin(">",R.call(P["len"],v2157),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2157,R.num("1")),R.num("118"))) then
v2157 = R.assign(v2157,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2157,R.num("2"),R.call(P["len"],v2157)))
end
local v2158 = v2156
if (R.bin(">",R.call(P["len"],v2158),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2158,R.num("1")),R.num("118"))) then
v2158 = R.assign(v2158,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2158,R.num("2"),R.call(P["len"],v2158)))
end
local v2159 = R.call(v1787,v2157)
local v2160 = R.call(v1787,v2158)
local v2161 = R.num("0")
while (R.bin("<",v2161,R.call(P["len"],v2159)) or R.bin("<",v2161,R.call(P["len"],v2160))) do
local v2162 = "0"
local v2163 = "0"
if R.bin("<",v2161,R.call(P["len"],v2159)) then
v2162 = R.assign(v2162,R.get(v2159,v2161))
end
if R.bin("<",v2161,R.call(P["len"],v2160)) then
v2163 = R.assign(v2163,R.get(v2160,v2161))
end
local v2164 = R.call(v1785,v2162,v2163)
if R.bin("!=",v2164,R.num("0")) then
do return R.bin(">",v2164,R.num("0")) end
end
v2161 = R.assign(v2161,R.bin("+",v2161,R.num("1")))
end
do return R.bin(">",v2155,v2156) end

end
return R.None
end end
error("no matching clause for proj_version_gt") end)
v1729["proj_version_gt"] = v1786
v1787 = R.fn("pro_split_ver",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2165 = R.patternArg(A,K,0,"s")

do
local v2166 = R.list()
local v2167 = R.num("1")
local v2168 = R.num("1")
while R.bin("<=",v2168,R.call(P["len"],v2165)) do
local v2169 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2165,v2168)
if (R.bin("==",v2169,R.num("46")) or R.bin("==",v2169,R.num("45"))) then
R.call(P["push_back"],v2166,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2165,v2167,R.bin("-",v2168,R.num("1"))))
v2167 = R.assign(v2167,R.bin("+",v2168,R.num("1")))
end
v2168 = R.assign(v2168,R.bin("+",v2168,R.num("1")))
end
if R.bin("<=",v2167,R.call(P["len"],v2165)) then
R.call(P["push_back"],v2166,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2165,v2167,R.call(P["len"],v2165)))
end
do return v2166 end

end
return R.None
end end
error("no matching clause for pro_split_ver") end)
v1729["pro_split_ver"] = v1787
v1788 = R.fn("proj_record_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version","h"},false,false) then
local v2170 = R.patternArg(A,K,0,"hashes")
local v2171 = R.patternArg(A,K,1,"repo")
local v2172 = R.patternArg(A,K,2,"version")
local v2173 = R.patternArg(A,K,3,"h")

do
for v2174 in R.iter(v2170) do
if true then
local v2175 = v2174

if R.bin("==",R.get(v2175,R.num("0")),v2171) then
for v2176 in R.iter(R.get(v2175,R.num("1"))) do
if true then
local v2177 = v2176

if R.bin("==",R.get(v2177,R.num("0")),v2172) then
do return R["None"] end
end
end end
R.call(P["push_back"],R.get(v2175,R.num("1")),R.list(v2172,v2173))
do return R["None"] end
end
end end
R.call(P["push_back"],v2170,R.list(v2171,R.list(R.list(v2172,v2173))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_hash") end)
v1729["proj_record_hash"] = v1788
v1789 = R.fn("proj_record_selected",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"selected","repo","version"},false,false) then
local v2178 = R.patternArg(A,K,0,"selected")
local v2179 = R.patternArg(A,K,1,"repo")
local v2180 = R.patternArg(A,K,2,"version")

do
local v2181 = R.call(v1774,v2178,v2179)
if R.bin("==",v2181,"") then
R.call(P["push_back"],v2178,R.list(v2179,v2180))
elseif R.call(v1786,v2180,v2181) then
for v2182 in R.iter(v2178) do
if true then
local v2183 = v2182

if R.bin("==",R.get(v2183,R.num("0")),v2179) then
R.set(v2183,R.num("1"),v2180)
end
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_selected") end)
v1729["proj_record_selected"] = v1789
v1790 = R.fn("proj_record_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dirs","repo","dir"},false,false) then
local v2184 = R.patternArg(A,K,0,"dirs")
local v2185 = R.patternArg(A,K,1,"repo")
local v2186 = R.patternArg(A,K,2,"dir")

do
for v2187 in R.iter(v2184) do
if true then
local v2188 = v2187

if R.bin("==",R.get(v2188,R.num("0")),v2185) then
do return R["None"] end
end
end end
R.call(P["push_back"],v2184,R.list(v2185,v2186))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_dir") end)
v1729["proj_record_dir"] = v1790
v1791 = R.fn("proj_collect_deps",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","local_dirs","selected","hashes","lock_text","locked"},false,false) then
local v2189 = R.patternArg(A,K,0,"root")
local v2190 = R.patternArg(A,K,1,"manifest")
local v2191 = R.patternArg(A,K,2,"local_dirs")
local v2192 = R.patternArg(A,K,3,"selected")
local v2193 = R.patternArg(A,K,4,"hashes")
local v2194 = R.patternArg(A,K,5,"lock_text")
local v2195 = R.patternArg(A,K,6,"locked")

do
local v2196 = R.list()
for v2197 in R.iter(R.get(v2190,R.num("1"))) do
if true then
local v2198 = v2197

R.call(P["push_back"],v2196,v2198)
end end
local v2199 = R.list()
local v2200 = R.list()
local v2201 = R.num("0")
while R.bin("<",v2201,R.call(P["len"],v2196)) do
local v2202 = R.get(v2196,v2201)
local v2203 = R.get(v2202,R.num("0"))
local v2204 = R.get(v2202,R.num("1"))
local v2205 = R.get(v2202,R.num("2"))
local v2206 = R.get(v2202,R.num("3"))
if R.bin("==",v2204,"") then
R.call(v295["fail"],R.bin("+",R.bin("+","dependency ",v2203)," has no git repository"))
end
if R.bin("==",v2205,"") then
R.call(v295["fail"],R.bin("+",R.bin("+","dependency ",v2203)," has no version"))
end
local v2207 = R.bin("+",R.bin("+",v2204,"@"),v2205)
if R.bin("==",R.call(v1774,v2199,v2207),"") then
R.call(P["push_back"],v2199,R.list(v2207,"1"))
local v2208 = ""
if v2195 then
v2208 = R.assign(v2208,R.call(v1784,v2194,v2204,v2205))
if R.bin("==",v2208,"") then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","simp.lock missing ",v2204),"@"),v2205))
end
end
local v2209 = R.call(v1748,v2191,v2204)
local v2210 = ""
if R.bin("!=",v2209,"") then
v2210 = R.assign(v2210,R.call(v1770,v2209))
if (R.bin("!=",v2208,"") and R.bin("!=",v2208,v2210)) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2208),", got "),v2210))
end
else
local v2211 = R.call(v1783,v2204,v2205,v2208)
v2209 = R.assign(v2209,R.get(v2211,R.num("0")))
v2210 = R.assign(v2210,R.get(v2211,R.num("1")))
end
R.call(v1790,v2200,v2204,v2209)
R.call(v1789,v2192,v2204,v2205)
R.call(v1788,v2193,v2204,v2205,v2210)
local v2212 = R.call(v1742,v2209)
if R.bin(">",R.call(P["len"],v2212),R.num("0")) then
for v2213 in R.iter(R.get(v2212,R.num("1"))) do
if true then
local v2214 = v2213

R.call(P["push_back"],v2196,v2214)
end end
end
end
v2201 = R.assign(v2201,R.bin("+",v2201,R.num("1")))
end
do return R.list(v2192,v2193,v2200) end

end
return R.None
end end
error("no matching clause for proj_collect_deps") end)
v1729["proj_collect_deps"] = v1791
v1792 = R.fn("proj_build_lock",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","selected","hashes"},false,false) then
local v2215 = R.patternArg(A,K,0,"root")
local v2216 = R.patternArg(A,K,1,"manifest")
local v2217 = R.patternArg(A,K,2,"selected")
local v2218 = R.patternArg(A,K,3,"hashes")

do
local v2219 = R.call(R["sha256"],R.call(v1745,v2215))
local v2220 = R.list()
for v2221 in R.iter(v2217) do
if true then
local v2222 = v2221

R.call(P["push_back"],v2220,R.get(v2222,R.num("0")))
end end
v2220 = R.assign(v2220,R.call(v1767,v2220))
local v2223 = R.list("{","  \"format\": 1,",R.bin("+",R.bin("+","  \"root\": \"",v2219),"\","))
if R.bin("==",R.call(P["len"],v2220),R.num("0")) then
R.call(P["push_back"],v2223,"  \"selected\": {},")
else
R.call(P["push_back"],v2223,"  \"selected\": {")
local v2224 = R.num("0")
while R.bin("<",v2224,R.call(P["len"],v2220)) do
local v2225 = R.get(v2220,v2224)
local v2226 = ","
if R.bin("==",v2224,R.bin("-",R.call(P["len"],v2220),R.num("1"))) then
v2226 = R.assign(v2226,"")
end
R.call(P["push_back"],v2223,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    \"",v2225),"\": \""),R.call(v1774,v2217,v2225)),"\""),v2226))
v2224 = R.assign(v2224,R.bin("+",v2224,R.num("1")))
end
R.call(P["push_back"],v2223,"  },")
end
local v2227 = R.list()
for v2228 in R.iter(v2218) do
if true then
local v2229 = v2228

R.call(P["push_back"],v2227,R.get(v2229,R.num("0")))
end end
v2227 = R.assign(v2227,R.call(v1767,v2227))
if R.bin("==",R.call(P["len"],v2227),R.num("0")) then
R.call(P["push_back"],v2223,"  \"hashes\": {}")
else
R.call(P["push_back"],v2223,"  \"hashes\": {")
local v2230 = R.num("0")
while R.bin("<",v2230,R.call(P["len"],v2227)) do
local v2231 = R.get(v2227,v2230)
local v2232 = ","
if R.bin("==",v2230,R.bin("-",R.call(P["len"],v2227),R.num("1"))) then
v2232 = R.assign(v2232,"")
end
R.call(P["push_back"],v2223,R.bin("+",R.bin("+","    \"",v2231),"\": {"))
local v2233 = R.list()
for v2234 in R.iter(v2218) do
if true then
local v2235 = v2234

if R.bin("==",R.get(v2235,R.num("0")),v2231) then
for v2236 in R.iter(R.get(v2235,R.num("1"))) do
if true then
local v2237 = v2236

R.call(P["push_back"],v2233,R.get(v2237,R.num("0")))
end end
end
end end
v2233 = R.assign(v2233,R.call(v1767,v2233))
local v2238 = R.num("0")
while R.bin("<",v2238,R.call(P["len"],v2233)) do
local v2239 = R.get(v2233,v2238)
local v2240 = ","
if R.bin("==",v2238,R.bin("-",R.call(P["len"],v2233),R.num("1"))) then
v2240 = R.assign(v2240,"")
end
local v2241 = R.call(v1775,v2218,v2231,v2239)
R.call(P["push_back"],v2223,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","      \"",v2239),"\": \""),v2241),"\""),v2240))
v2238 = R.assign(v2238,R.bin("+",v2238,R.num("1")))
end
R.call(P["push_back"],v2223,R.bin("+","    }",v2232))
v2230 = R.assign(v2230,R.bin("+",v2230,R.num("1")))
end
R.call(P["push_back"],v2223,"  }")
end
R.call(P["push_back"],v2223,"}")
do return R.bin("+",R.call(P["join"],v2223,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for proj_build_lock") end)
v1729["proj_build_lock"] = v1792
v1793 = R.fn("project_sync",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","locked"},false,false) then
local v2242 = R.patternArg(A,K,0,"root")
local v2243 = R.patternArg(A,K,1,"locked")

do
local v2244 = R.call(v1742,v2242)
if R.bin("==",R.call(P["len"],v2244),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2242))
end
local v2245 = R.call(v1750,v2242,v2244)
local v2246 = R.bin("+",v2242,"/simp.lock")
local v2247 = R.call(P["read_file"],v2246)
local v2248 = ""
if (not R.call(P["is_err"],v2247)) then
v2248 = R.assign(v2248,R.call(P["unwrap"],v2247))
end
local v2249 = R.list()
local v2250 = R.list()
local v2251 = R.call(v1791,v2242,v2244,v2245,v2249,v2250,v2248,v2243)
v2249 = R.assign(v2249,R.get(v2251,R.num("0")))
v2250 = R.assign(v2250,R.get(v2251,R.num("1")))
local v2252 = R.call(v1792,v2242,v2244,v2249,v2250)
if v2243 then
if R.bin("==",v2248,"") then
R.call(v295["fail"],"simp.lock is missing")
end
if R.bin("!=",v2248,v2252) then
R.call(v295["fail"],"simp.lock differs from resolved graph")
end
do return R["None"] end
end
if R.bin("!=",v2248,v2252) then
R.call(P["unwrap"],R.call(P["write_file"],v2246,v2252))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_sync") end)
v1729["project_sync"] = v1793
v1794 = R.fn("project_init",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","module"},false,false) then
local v2253 = R.patternArg(A,K,0,"root")
local v2254 = R.patternArg(A,K,1,"module")

do
if R.call(R["path_exists"],R.bin("+",v2253,"/simp.toml")) then
R.call(v295["fail"],R.bin("+","simp.toml already exists in ",v2253))
end
if R.bin("==",v2254,"") then
R.call(v295["fail"],"module path must not be empty")
end
R.call(R["make_dir"],v2253)
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2253,"/simp.toml"),R.bin("+",R.bin("+","module = \"",v2254),"\"\ntarget = \"luajit\"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_init") end)
v1729["project_init"] = v1794
v1795 = R.fn("proj_dep_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","repo","version","kind","entry"},false,false) then
local v2255 = R.patternArg(A,K,0,"alias")
local v2256 = R.patternArg(A,K,1,"repo")
local v2257 = R.patternArg(A,K,2,"version")
local v2258 = R.patternArg(A,K,3,"kind")
local v2259 = R.patternArg(A,K,4,"entry")

do
local v2260 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v2255," = { git = \""),v2256),"\", version = \""),v2257),"\"")
if R.bin("!=",v2258,"") then
v2260 = R.assign(v2260,R.bin("+",R.bin("+",R.bin("+",v2260,", kind = \""),v2258),"\""))
end
if R.bin("!=",v2259,"") then
v2260 = R.assign(v2260,R.bin("+",R.bin("+",R.bin("+",v2260,", entry = \""),v2259),"\""))
end
do return R.bin("+",v2260," }") end

end
return R.None
end end
error("no matching clause for proj_dep_line") end)
v1729["proj_dep_line"] = v1795
v1796 = R.fn("project_add_dependency",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","alias","repo","version","kind","entry"},false,false) then
local v2261 = R.patternArg(A,K,0,"root")
local v2262 = R.patternArg(A,K,1,"alias")
local v2263 = R.patternArg(A,K,2,"repo")
local v2264 = R.patternArg(A,K,3,"version")
local v2265 = R.patternArg(A,K,4,"kind")
local v2266 = R.patternArg(A,K,5,"entry")

do
local v2267 = R.bin("+",v2261,"/simp.toml")
local v2268 = R.call(P["read_file"],v2267)
if R.call(P["is_err"],v2268) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2261))
end
local v2269 = R.call(v1733,R.call(P["unwrap"],v2268))
local v2270 = R.call(v1795,v2262,v2263,v2264,v2265,v2266)
local v2271 = R.neg(R.num("1"))
local v2272 = R.call(P["len"],v2269)
local v2273 = R.num("0")
while R.bin("<",v2273,R.call(P["len"],v2269)) do
local v2274 = R.call(v1732,R.get(v2269,v2273))
if (R.bin(">",R.call(P["len"],v2274),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2274,R.num("1"),R.num("1")),"[")) then
local v2275 = R.call(v1734,v2274,R.num("93"),R.num("2"))
local v2276 = ""
if R.bin(">",v2275,R.num("0")) then
v2276 = R.assign(v2276,R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2274,R.num("2"),R.bin("-",v2275,R.num("1")))))
end
if (R.bin(">=",v2271,R.num("0")) and R.bin("==",v2272,R.call(P["len"],v2269))) then
v2272 = R.assign(v2272,v2273)
end
if R.bin("==",v2276,"dependencies") then
v2271 = R.assign(v2271,v2273)
end
end
v2273 = R.assign(v2273,R.bin("+",v2273,R.num("1")))
end
if R.bin("<",v2271,R.num("0")) then
local v2277 = R.list()
for v2278 in R.iter(v2269) do
if true then
local v2279 = v2278

R.call(P["push_back"],v2277,v2279)
end end
if (R.bin(">",R.call(P["len"],v2277),R.num("0")) and R.bin("!=",R.call(v1732,R.get(v2277,R.bin("-",R.call(P["len"],v2277),R.num("1")))),"")) then
R.call(P["push_back"],v2277,"")
end
R.call(P["push_back"],v2277,"[dependencies]")
R.call(P["push_back"],v2277,v2270)
R.call(P["unwrap"],R.call(P["write_file"],v2267,R.bin("+",R.call(P["join"],v2277,"\n"),"\n")))
do return R["None"] end
end
local v2280 = R.neg(R.num("1"))
local v2281 = R.bin("+",v2271,R.num("1"))
while (R.bin("<",v2281,v2272) and R.bin("<",v2280,R.num("0"))) do
local v2282 = R.call(v1732,R.get(v2269,v2281))
if (R.bin(">",R.call(P["len"],v2282),R.num("0")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2282,R.num("1"),R.num("1")),"#")) then
local v2283 = R.call(v1734,v2282,R.num("61"),R.num("1"))
if (R.bin(">",v2283,R.num("0")) and R.bin("==",R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2282,R.num("1"),R.bin("-",v2283,R.num("1")))),v2262)) then
v2280 = R.assign(v2280,v2281)
end
end
v2281 = R.assign(v2281,R.bin("+",v2281,R.num("1")))
end
local v2284 = R.list()
v2273 = R.assign(v2273,R.num("0"))
while R.bin("<",v2273,R.call(P["len"],v2269)) do
if (R.bin("<",v2280,R.num("0")) and R.bin("==",v2273,v2272)) then
R.call(P["push_back"],v2284,v2270)
end
if R.bin("==",v2273,v2280) then
R.call(P["push_back"],v2284,v2270)
else
R.call(P["push_back"],v2284,R.get(v2269,v2273))
end
v2273 = R.assign(v2273,R.bin("+",v2273,R.num("1")))
end
if (R.bin("<",v2280,R.num("0")) and R.bin("==",v2272,R.call(P["len"],v2269))) then
R.call(P["push_back"],v2284,v2270)
end
R.call(P["unwrap"],R.call(P["write_file"],v2267,R.bin("+",R.call(P["join"],v2284,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_add_dependency") end)
v1729["project_add_dependency"] = v1796
v1797 = R.fn("proj_collect_use_roots",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","used"},false,false) then
local v2285 = R.patternArg(A,K,0,"dir")
local v2286 = R.patternArg(A,K,1,"used")

do
for v2287 in R.iter(R.call(R["list_dir"],v2285)) do
if true then
local v2288 = v2287

local v2289 = R.bin("+",R.bin("+",v2285,"/"),v2288)
local v2290 = R.call(P["read_file"],v2289)
if R.call(P["is_err"],v2290) then
R.call(v1797,v2289,v2286)
elseif ((R.call(v1730,v2288,"") and R.bin(">=",R.call(P["len"],v2288),R.num("5"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2288,R.bin("-",R.call(P["len"],v2288),R.num("4")),R.call(P["len"],v2288)),".simp")) then
for v2291 in R.iter(R.call(v1733,R.call(P["unwrap"],v2290))) do
if true then
local v2292 = v2291

local v2293 = R.call(v1732,v2292)
if R.call(v1730,v2293,"use ") then
local v2294 = R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2293,R.num("5"),R.call(P["len"],v2293)))
local v2295 = R.num("1")
while (R.bin("<=",v2295,R.call(P["len"],v2294)) and ((((R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2294,v2295),R.num("48")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2294,v2295),R.num("57"))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2294,v2295),R.num("65")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2294,v2295),R.num("90")))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2294,v2295),R.num("97")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2294,v2295),R.num("122")))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2294,v2295),R.num("95")))) do
v2295 = R.assign(v2295,R.bin("+",v2295,R.num("1")))
end
local v2296 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2294,R.num("1"),R.bin("-",v2295,R.num("1")))
if (R.bin("!=",v2296,"") and (not R.call(v1731,v2286,v2296))) then
R.call(P["push_back"],v2286,v2296)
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
v1729["proj_collect_use_roots"] = v1797
v1798 = R.fn("project_tidy",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2297 = R.patternArg(A,K,0,"root")

do
local v2298 = R.call(v1742,v2297)
if R.bin("==",R.call(P["len"],v2298),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2297))
end
local v2299 = R.list()
R.call(v1797,R.bin("+",v2297,"/src"),v2299)
local v2300 = R.bin("+",v2297,"/simp.toml")
local v2301 = R.call(P["read_file"],v2300)
if R.call(P["is_err"],v2301) then
do return R["None"] end
end
local v2302 = R.call(v1733,R.call(P["unwrap"],v2301))
local v2303 = R.list()
local v2304 = false
for v2305 in R.iter(v2302) do
if true then
local v2306 = v2305

local v2307 = R.call(v1732,v2306)
if (R.bin(">",R.call(P["len"],v2307),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2307,R.num("1"),R.num("1")),"[")) then
local v2308 = R.call(v1734,v2307,R.num("93"),R.num("2"))
local v2309 = ""
if R.bin(">",v2308,R.num("0")) then
v2309 = R.assign(v2309,R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2307,R.num("2"),R.bin("-",v2308,R.num("1")))))
end
v2304 = R.assign(v2304,R.bin("==",v2309,"dependencies"))
R.call(P["push_back"],v2303,v2306)
elseif ((v2304 and R.bin(">",R.call(P["len"],v2307),R.num("0"))) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2307,R.num("1"),R.num("1")),"#")) then
local v2310 = R.call(v1734,v2307,R.num("61"),R.num("1"))
if R.bin(">",v2310,R.num("0")) then
local v2311 = R.call(v1732,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2307,R.num("1"),R.bin("-",v2310,R.num("1"))))
if R.call(v1731,v2299,v2311) then
R.call(P["push_back"],v2303,v2306)
end
else
do local unused = R["None"] end
end
else
R.call(P["push_back"],v2303,v2306)
end
end end
R.call(P["unwrap"],R.call(P["write_file"],v2300,R.bin("+",R.call(P["join"],v2303,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_tidy") end)
v1729["project_tidy"] = v1798
v1799 = R.fn("project_vendor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2312 = R.patternArg(A,K,0,"root")

do
R.call(v1793,v2312,true)
local v2313 = R.call(v1742,v2312)
local v2314 = R.call(v1750,v2312,v2313)
local v2315 = R.call(P["unwrap"],R.call(P["read_file"],R.bin("+",v2312,"/simp.lock")))
local v2316 = R.list()
local v2317 = R.list()
local v2318 = R.call(v1791,v2312,v2313,v2314,v2316,v2317,v2315,true)
v2316 = R.assign(v2316,R.get(v2318,R.num("0")))
local v2319 = R.get(v2318,R.num("2"))
local v2320 = R.bin("+",v2312,"/vendor")
if R.call(R["path_exists"],v2320) then
R.call(v295["fail"],R.bin("+","refusing to overwrite existing ",v2320))
end
R.call(R["make_dir"],v2320)
local v2321 = R.list("[packages]")
for v2322 in R.iter(v2316) do
if true then
local v2323 = v2322

local v2324 = R.get(v2323,R.num("0"))
local v2325 = R.get(v2323,R.num("1"))
local v2326 = R.call(v1774,v2319,v2324)
if R.bin("==",v2326,"") then
R.call(v295["fail"],R.bin("+","missing resolved directory for ",v2324))
end
local v2327 = R.call(R["sha256"],v2324)
R.call(v1773,v2326,R.bin("+",R.bin("+",v2320,"/"),v2327))
R.call(P["push_back"],v2321,R.bin("+",R.bin("+","[packages.\"",v2324),"\"]"))
R.call(P["push_back"],v2321,R.bin("+",R.bin("+","dir = \"",v2327),"\""))
R.call(P["push_back"],v2321,R.bin("+",R.bin("+","version = \"",v2325),"\""))
local v2328 = R.list()
R.call(v1772,v2326,"",v2328)
R.call(P["push_back"],v2321,R.bin("+",R.bin("+","[packages.\"",v2324),"\".files]"))
for v2329 in R.iter(v2328) do
if true then
local v2330 = v2329

R.call(P["push_back"],v2321,R.bin("+",R.bin("+",R.bin("+",R.bin("+","\"",R.get(v2330,R.num("0"))),"\" = '"),R.get(v2330,R.num("1"))),"'"))
end end
end end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2320,"/index.toml"),R.bin("+",R.call(P["join"],v2321,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_vendor") end)
v1729["project_vendor"] = v1799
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
local v2331 = R.patternArg(A,K,0,"src")
local v2332 = R.patternArg(A,K,1,"ctx")

do
local v2333 = R.list(v2331)
for v2334 in R.iter(R.get(v2332,R.num("3"))) do
if true then
local v2335 = v2334

if R.bin(">",R.call(P["len"],v2335),R.num("2")) then
R.call(P["push_back"],v2333,R.get(v2335,R.num("2")))
end
end end
if R.bin(">",R.call(P["len"],v2332),R.num("15")) then
for v2336 in R.iter(R.get(v2332,R.num("15"))) do
if true then
local v2337 = v2336

R.call(P["push_back"],v2333,v2337)
end end
end
do return R.call(v1729["proj_hash_text"],R.call(P["join"],v2333,"\n")) end

end
return R.None
end end
error("no matching clause for ctx_digest") end)
v3 = R.fn("json_escape",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2338 = R.patternArg(A,K,0,"s")

do
local v2339 = R.list()
local v2340 = R.num("1")
local v2341 = R.call(P["len"],v2338)
while R.bin("<=",v2340,v2341) do
local v2342 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2338,v2340)
if R.bin("==",v2342,R.num("34")) then
R.call(P["push_back"],v2339,"\\\"")
elseif R.bin("==",v2342,R.num("92")) then
R.call(P["push_back"],v2339,"\\\\")
elseif R.bin("==",v2342,R.num("10")) then
R.call(P["push_back"],v2339,"\\n")
elseif R.bin("==",v2342,R.num("13")) then
R.call(P["push_back"],v2339,"\\r")
elseif R.bin("==",v2342,R.num("9")) then
R.call(P["push_back"],v2339,"\\t")
else
R.call(P["push_back"],v2339,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2338,v2340,v2340))
end
v2340 = R.assign(v2340,R.bin("+",v2340,R.num("1")))
end
do return R.call(P["join"],v2339,"") end

end
return R.None
end end
error("no matching clause for json_escape") end)
v4 = R.fn("build_cache_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"digest","output"},false,false) then
local v2343 = R.patternArg(A,K,0,"digest")
local v2344 = R.patternArg(A,K,1,"output")

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","{\"digest\": \"",R.call(v3,v2343)),"\", \"output\": \""),R.call(v3,v2344)),"\"}"),"\n") end

end
return R.None
end end
error("no matching clause for build_cache_content") end)
v5 = R.fn("build_cache_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2345 = R.patternArg(A,K,0,"root")
local v2346 = R.patternArg(A,K,1,"output")
local v2347 = R.patternArg(A,K,2,"digest")

do
local v2348 = R.call(P["read_file"],R.bin("+",v2345,"/.simp/cache/build.json"))
if R.call(P["is_err"],v2348) then
do return false end
end
local v2349 = R.call(v4,v2347,v2346)
do return (R.bin("==",R.call(P["unwrap"],v2348),v2349) and R.call(R["path_exists"],v2346)) end

end
return R.None
end end
error("no matching clause for build_cache_read") end)
v6 = R.fn("build_cache_write",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2350 = R.patternArg(A,K,0,"root")
local v2351 = R.patternArg(A,K,1,"output")
local v2352 = R.patternArg(A,K,2,"digest")

do
R.call(R["make_dir"],R.bin("+",v2350,"/.simp/cache"))
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2350,"/.simp/cache/build.json"),R.call(v4,v2352,v2351)))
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
local v2353 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">=",R.call(P["len"],v2353),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2353,R.bin("-",R.call(P["len"],v2353),R.num("4")),R.call(P["len"],v2353)),".simp")) end

end
return R.None
end end
error("no matching clause for is_simp_file") end)
v9 = R.fn("collect_simp_files",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","out"},false,false) then
local v2354 = R.patternArg(A,K,0,"dir")
local v2355 = R.patternArg(A,K,1,"out")

do
for v2356 in R.iter(R.call(R["list_dir"],v2354)) do
if true then
local v2357 = v2356

if (((((R.bin("!=",v2357,"packages") and R.bin("!=",v2357,"vendor")) and R.bin("!=",v2357,"target")) and R.bin("!=",v2357,"node_modules")) and R.bin("!=",v2357,".git")) and R.bin("!=",v2357,".simp")) then
local v2358 = R.bin("+",R.bin("+",v2354,"/"),v2357)
local v2359 = R.call(P["read_file"],v2358)
if R.call(P["is_err"],v2359) then
R.call(v9,v2358,v2355)
elseif R.call(v8,v2357) then
if (not R.call(v10,v2355,v2358)) then
R.call(P["push_back"],v2355,v2358)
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
local v2360 = R.patternArg(A,K,0,"items")
local v2361 = R.patternArg(A,K,1,"want")

do
for v2362 in R.iter(v2360) do
if true then
local v2363 = v2362

if R.bin("==",v2363,v2361) then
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
local v2364 = R.patternArg(A,K,0,"files")

do
for v2365 in R.iter(v2364) do
if true then
local v2366 = v2365

local v2367 = R.call(P["read_file"],v2366)
if R.call(P["is_err"],v2367) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2366),": "),R.call(R["str"],R.call(P["unwrap_err"],v2367))))
end
R.call(v676["set_lex_file"],v2366)
R.call(v295["set_source_file"],v2366)
local v2368 = R.call(v676["lex"],R.call(P["unwrap"],v2367))
local v2369 = R.list(v2368,R.num("0"),false,R.list())
R.call(v295["parse_program"],v2369)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_all_sources") end)
v12 = R.fn("compile_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2370 = R.patternArg(A,K,0,"input")
local v2371 = R.patternArg(A,K,1,"output")

do
R.call(v295["parser_clear"])
local v2372 = R.call(P["read_file"],v2370)
if R.call(P["is_err"],v2372) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2370),": "),R.call(R["str"],R.call(P["unwrap_err"],v2372))))
end
local v2373 = R.call(P["unwrap"],v2372)
R.call(v676["set_lex_file"],v2370)
R.call(v295["set_source_file"],v2370)
local v2374 = R.call(v676["lex"],v2373)
local v2375 = R.list(v2374,R.num("0"),false,R.list())
local v2376 = R.call(v295["parse_program"],v2375)
R.call(v7)
local v2377 = R.call(v1)
R.call(v758["resolve_uses"],v2376,R.call(P["path_dirname"],v2370),v2377)
R.call(v7)
local v2378 = R.call(v1713["runtime_bundle"],R.call(P["path_dirname"],v2370))
local v2379 = R.call(v946["gen_program"],v2376,v2377)
R.call(P["unwrap"],R.call(P["write_file"],v2371,R.bin("+",R.bin("+",R.bin("+",v2378,"\n"),v2379),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_file") end)
v13 = R.fn("compile_project",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output"},false,false) then
local v2380 = R.patternArg(A,K,0,"root")
local v2381 = R.patternArg(A,K,1,"output")

do
R.call(v295["parser_clear"])
local v2382 = R.call(v1729["project_manifest"],v2380)
if R.bin("==",R.call(P["len"],v2382),R.num("0")) then
R.call(v295["fail"],R.bin("+","not a Simp project: ",v2380))
end
local v2383 = R.call(v1729["project_entry_source"],v2380)
local v2384 = R.bin("+",v2380,"/src/main.simp")
if (not R.call(R["path_exists"],v2384)) then
v2384 = R.assign(v2384,R.bin("+",v2380,"/src/lib.simp"))
end
R.call(v676["set_lex_file"],v2384)
R.call(v295["set_source_file"],v2384)
local v2385 = R.call(v676["lex"],v2383)
local v2386 = R.list(v2385,R.num("0"),false,R.list())
local v2387 = R.call(v295["parse_program"],v2386)
local v2388 = R.call(v1)
R.call(v1729["project_load_packages"],v2380,v2382,v2388)
R.call(v758["resolve_uses"],v2387,R.bin("+",v2380,"/src"),v2388)
R.call(v7)
local v2389 = R.call(v1713["runtime_bundle"],v2380)
local v2390 = R.call(v1729["proj_hash_text"],R.call(P["join"],R.list(R.call(v2,v2383,v2388),v2389),"\n"))
if R.call(v5,v2380,v2381,v2390) then
do return R["None"] end
end
local v2391 = R.call(v946["gen_program"],v2387,v2388)
R.call(P["unwrap"],R.call(P["write_file"],v2381,R.bin("+",R.bin("+",R.bin("+",v2389,"\n"),v2391),"\n")))
R.call(v6,v2380,v2381,v2390)
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_project") end)
v14 = R.fn("compile_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2392 = R.patternArg(A,K,0,"input")
local v2393 = R.patternArg(A,K,1,"output")

do
if R.call(v1729["project_is_dir"],v2392) then
R.call(v13,v2392,v2393)
else
R.call(v12,v2392,v2393)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_input") end)
v15 = R.fn("output_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2394 = R.patternArg(A,K,0,"input")

do
if (R.bin(">=",R.call(P["len"],v2394),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2394,R.bin("-",R.call(P["len"],v2394),R.num("4")),R.call(P["len"],v2394)),".simp")) then
do return R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2394,R.num("1"),R.bin("-",R.call(P["len"],v2394),R.num("5"))),".lua") end
end
if R.call(v1729["project_is_dir"],v2394) then
do return R.bin("+",v2394,"/main.lua") end
end
do return R.bin("+",v2394,".lua") end

end
return R.None
end end
error("no matching clause for output_name") end)
v16 = R.fn("check_project_syntax",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2395 = R.patternArg(A,K,0,"root")
local v2396 = R.patternArg(A,K,1,"manifest")

do
local v2397 = R.list()
if R.call(R["path_exists"],R.bin("+",v2395,"/src")) then
R.call(v9,R.bin("+",v2395,"/src"),v2397)
end
if R.call(R["path_exists"],R.bin("+",v2395,"/lib.simp")) then
if (not R.call(v10,v2397,R.bin("+",v2395,"/lib.simp"))) then
R.call(P["push_back"],v2397,R.bin("+",v2395,"/lib.simp"))
end
end
for v2398 in R.iter(R.get(v2396,R.num("3"))) do
if true then
local v2399 = v2398

local v2400 = R.bin("+",R.bin("+",v2395,"/"),v2399)
if R.call(R["path_exists"],R.bin("+",v2400,"/src")) then
R.call(v9,R.bin("+",v2400,"/src"),v2397)
end
end end
for v2401 in R.iter(R.get(v2396,R.num("2"))) do
if true then
local v2402 = v2401

local v2403 = R.bin("+",R.bin("+",v2395,"/"),R.get(v2402,R.num("1")))
if R.call(R["path_exists"],R.bin("+",v2403,"/src")) then
R.call(v9,R.bin("+",v2403,"/src"),v2397)
end
end end
R.call(v11,v2397)
R.call(v7)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_syntax") end)
v17 = R.fn("check_project_semantics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2404 = R.patternArg(A,K,0,"root")
local v2405 = R.patternArg(A,K,1,"manifest")

do
R.call(v295["parser_clear"])
local v2406 = R.call(v1729["project_entry_source"],v2404)
local v2407 = R.bin("+",v2404,"/src/main.simp")
if (not R.call(R["path_exists"],v2407)) then
v2407 = R.assign(v2407,R.bin("+",v2404,"/src/lib.simp"))
end
R.call(v676["set_lex_file"],v2407)
R.call(v295["set_source_file"],v2407)
local v2408 = R.call(v676["lex"],v2406)
local v2409 = R.list(v2408,R.num("0"),false,R.list())
local v2410 = R.call(v295["parse_program"],v2409)
local v2411 = R.call(v1)
R.call(v1729["project_load_packages"],v2404,v2405,v2411)
R.call(v758["resolve_uses"],v2410,R.bin("+",v2404,"/src"),v2411)
R.call(v7)
R.call(v946["gen_program"],v2410,v2411)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_semantics") end)
v18 = R.fn("check_single_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2412 = R.patternArg(A,K,0,"input")

do
R.call(v295["parser_clear"])
R.call(v11,R.list(v2412))
R.call(v7)
R.call(v295["parser_clear"])
local v2413 = R.call(P["read_file"],v2412)
if R.call(P["is_err"],v2413) then
R.call(v295["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2412),": "),R.call(R["str"],R.call(P["unwrap_err"],v2413))))
end
R.call(v676["set_lex_file"],v2412)
R.call(v295["set_source_file"],v2412)
local v2414 = R.call(v676["lex"],R.call(P["unwrap"],v2413))
local v2415 = R.list(v2414,R.num("0"),false,R.list())
local v2416 = R.call(v295["parse_program"],v2415)
local v2417 = R.call(v1)
R.call(v758["resolve_uses"],v2416,R.call(P["path_dirname"],v2412),v2417)
R.call(v7)
R.call(v946["gen_program"],v2416,v2417)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_single_file") end)
v19 = R.fn("check_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2418 = R.patternArg(A,K,0,"input")

do
if R.call(v1729["project_is_dir"],v2418) then
local v2419 = R.call(v1729["project_manifest"],v2418)
R.call(v295["parser_clear"])
R.call(v16,v2418,v2419)
R.call(v17,v2418,v2419)
else
local v2420 = R.call(P["path_dirname"],v2418)
if R.bin("==",R.call(P["path_basename"],v2420),"src") then
local v2421 = R.call(P["path_dirname"],v2420)
if R.call(v1729["project_is_dir"],v2421) then
local v2422 = R.call(v1729["project_manifest"],v2421)
R.call(v295["parser_clear"])
R.call(v16,v2421,v2422)
R.call(v17,v2421,v2422)
do return R["None"] end
end
end
R.call(v18,v2418)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_input") end)
v20 = R.fn("run_build_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2423 = R.patternArg(A,K,0,"args")

do
local v2424 = ""
local v2425 = R.list()
local v2426 = R.num("0")
while R.bin("<",v2426,R.call(P["len"],v2423)) do
local v2427 = R.get(v2423,v2426)
if (R.bin("==",v2427,"-o") or R.bin("==",v2427,"--output")) then
if R.bin(">=",R.bin("+",v2426,R.num("1")),R.call(P["len"],v2423)) then
R.call(v295["fail"],R.bin("+","missing output path after ",v2427))
end
v2424 = R.assign(v2424,R.get(v2423,R.bin("+",v2426,R.num("1"))))
v2426 = R.assign(v2426,R.bin("+",v2426,R.num("2")))
elseif (R.bin("==",v2427,"--bundle") or R.bin("==",v2427,"--locked")) then
v2426 = R.assign(v2426,R.bin("+",v2426,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v2427),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2427,R.num("1"),R.num("2")),"--")) then
v2426 = R.assign(v2426,R.bin("+",v2426,R.num("1")))
else
R.call(P["push_back"],v2425,v2427)
v2426 = R.assign(v2426,R.bin("+",v2426,R.num("1")))
end
end
local v2428 = "."
if R.bin(">",R.call(P["len"],v2425),R.num("1")) then
R.call(v295["fail"],"usage: simpc build [--bundle] [-o OUTPUT] [INPUT]")
end
if R.bin("==",R.call(P["len"],v2425),R.num("1")) then
v2428 = R.assign(v2428,R.get(v2425,R.num("0")))
end
if R.bin("==",v2424,"") then
v2424 = R.assign(v2424,R.call(v15,v2428))
end
R.call(v14,v2428,v2424)
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_build_cli") end)
v21 = R.fn("split_at_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"spec"},false,false) then
local v2429 = R.patternArg(A,K,0,"spec")

do
local v2430 = R.call(P["len"],v2429)
while (R.bin(">=",v2430,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2429,v2430),R.num("64"))) do
v2430 = R.assign(v2430,R.bin("-",v2430,R.num("1")))
end
if (R.bin("<=",v2430,R.num("1")) or R.bin("==",v2430,R.call(P["len"],v2429))) then
R.call(v295["fail"],"expected REPO@v1.2.3")
end
do return R.list(R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2429,R.num("1"),R.bin("-",v2430,R.num("1"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2429,R.bin("+",v2430,R.num("1")),R.call(P["len"],v2429))) end

end
return R.None
end end
error("no matching clause for split_at_version") end)
v22 = R.fn("repo_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v2431 = R.patternArg(A,K,0,"repo")

do
local v2432 = R.call(P["len"],v2431)
while (R.bin(">=",v2432,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2431,v2432),R.num("47"))) do
v2432 = R.assign(v2432,R.bin("-",v2432,R.num("1")))
end
local v2433 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2431,R.bin("+",v2432,R.num("1")),R.call(P["len"],v2431))
if (R.bin(">=",R.call(P["len"],v2433),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2433,R.bin("-",R.call(P["len"],v2433),R.num("3")),R.call(P["len"],v2433)),".git")) then
v2433 = R.assign(v2433,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2433,R.num("1"),R.bin("-",R.call(P["len"],v2433),R.num("4"))))
end
if R.bin("==",R.call(P["len"],v2433),R.num("0")) then
R.call(v295["fail"],"cannot derive dependency alias")
end
local v2434 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2433,R.num("1"))
if (R.bin(">=",v2434,R.num("97")) and R.bin("<=",v2434,R.num("122"))) then
v2433 = R.assign(v2433,R.bin("+",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.bin("-",v2434,R.num("32"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2433,R.num("2"),R.call(P["len"],v2433))))
end
do return v2433 end

end
return R.None
end end
error("no matching clause for repo_alias") end)
v23 = R.fn("run_add_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2435 = R.patternArg(A,K,0,"args")

do
local v2436 = ""
local v2437 = ""
local v2438 = ""
local v2439 = R.list()
local v2440 = R.num("0")
while R.bin("<",v2440,R.call(P["len"],v2435)) do
local v2441 = R.get(v2435,v2440)
if (R.bin("==",v2441,"--kind") or R.bin("==",v2441,"--entry")) then
if R.bin(">=",R.bin("+",v2440,R.num("1")),R.call(P["len"],v2435)) then
R.call(v295["fail"],R.bin("+","missing value after ",v2441))
end
if R.bin("==",v2441,"--kind") then
v2437 = R.assign(v2437,R.get(v2435,R.bin("+",v2440,R.num("1"))))
else
v2438 = R.assign(v2438,R.get(v2435,R.bin("+",v2440,R.num("1"))))
end
v2440 = R.assign(v2440,R.bin("+",v2440,R.num("2")))
elseif (R.bin(">",R.call(P["len"],v2441),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2441,R.num("1"),R.num("2")),"--")) then
v2440 = R.assign(v2440,R.bin("+",v2440,R.num("1")))
else
R.call(P["push_back"],v2439,v2441)
v2440 = R.assign(v2440,R.bin("+",v2440,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v2439),R.num("1")) then
local v2442 = R.call(v21,R.get(v2439,R.num("0")))
v2436 = R.assign(v2436,R.call(v22,R.get(v2442,R.num("0"))))
R.call(v1729["project_add_dependency"],".",v2436,R.get(v2442,R.num("0")),R.get(v2442,R.num("1")),v2437,v2438)
elseif R.bin("==",R.call(P["len"],v2439),R.num("2")) then
local v2443 = R.call(v21,R.get(v2439,R.num("1")))
R.call(v1729["project_add_dependency"],".",R.get(v2439,R.num("0")),R.get(v2443,R.num("0")),R.get(v2443,R.num("1")),v2437,v2438)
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
local v2444 = R.call(P["cli_args"])
if R.bin("==",R.call(P["len"],v2444),R.num("0")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua | simpc build [-o OUTPUT] [INPUT] | simpc check [INPUT] | simpc init/sync/tidy/add/vendor")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
if R.bin("==",R.get(v2444,R.num("0")),"build") then
R.call(v20,R.dot(v2444,"slice",P["slice"],R.num("1"),R.call(P["len"],v2444)))
do return R["None"] end
end
if R.bin("==",R.get(v2444,R.num("0")),"check") then
local v2445 = "."
if R.bin(">",R.call(P["len"],v2444),R.num("1")) then
v2445 = R.assign(v2445,R.get(v2444,R.num("1")))
end
R.call(v19,v2445)
do return R["None"] end
end
if R.bin("==",R.get(v2444,R.num("0")),"init") then
if R.bin("!=",R.call(P["len"],v2444),R.num("2")) then
R.call(v295["fail"],"usage: simpc init MODULE")
end
R.call(v1729["project_init"],".",R.get(v2444,R.num("1")))
do return R["None"] end
end
if R.bin("==",R.get(v2444,R.num("0")),"sync") then
local v2446 = false
if (R.bin(">",R.call(P["len"],v2444),R.num("1")) and R.bin("==",R.get(v2444,R.num("1")),"--locked")) then
v2446 = R.assign(v2446,true)
end
R.call(v1729["project_sync"],".",v2446)
do return R["None"] end
end
if R.bin("==",R.get(v2444,R.num("0")),"tidy") then
R.call(v1729["project_tidy"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2444,R.num("0")),"add") then
R.call(v23,R.dot(v2444,"slice",P["slice"],R.num("1"),R.call(P["len"],v2444)))
do return R["None"] end
end
if R.bin("==",R.get(v2444,R.num("0")),"vendor") then
R.call(v1729["project_vendor"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2444,R.num("0")),"-o") then
if R.bin("<",R.call(P["len"],v2444),R.num("3")) then
R.call(v295["fail"],"usage: simpc -o OUTPUT INPUT")
end
R.call(v14,R.get(v2444,R.num("2")),R.get(v2444,R.num("1")))
do return R["None"] end
end
if R.bin("<",R.call(P["len"],v2444),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
R.call(v14,R.get(v2444,R.num("0")),R.get(v2444,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v24)

end
