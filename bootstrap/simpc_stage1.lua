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
local v25
local v26
local v27 = {__module=true}
do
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
local v61
local v62
v28 = R.fn("macro_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v63 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v63))
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for macro_fail") end)
v27["macro_fail"] = v28
v29 = R.fn("m_startswith",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v64 = R.patternArg(A,K,0,"s")
local v65 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v64),R.call(P["len"],v65)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v64,R.num("1"),R.call(P["len"],v65)),v65)) end

end
return R.None
end end
error("no matching clause for m_startswith") end)
v27["m_startswith"] = v29
v30 = R.fn("m_endswith",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","suffix"},false,false) then
local v66 = R.patternArg(A,K,0,"s")
local v67 = R.patternArg(A,K,1,"suffix")

do
do return (R.bin(">=",R.call(P["len"],v66),R.call(P["len"],v67)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v66,R.bin("+",R.bin("-",R.call(P["len"],v66),R.call(P["len"],v67)),R.num("1")),R.call(P["len"],v66)),v67)) end

end
return R.None
end end
error("no matching clause for m_endswith") end)
v27["m_endswith"] = v30
v31 = R.fn("m_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v68 = R.patternArg(A,K,0,"s")

do
local v69 = R.num("1")
local v70 = R.call(P["len"],v68)
while (R.bin("<=",v69,v70) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v68,v69),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v68,v69),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v68,v69),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v68,v69),R.num("10")))) do
v69 = R.assign(v69,R.bin("+",v69,R.num("1")))
end
while (R.bin(">=",v70,v69) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v68,v70),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v68,v70),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v68,v70),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v68,v70),R.num("10")))) do
v70 = R.assign(v70,R.bin("-",v70,R.num("1")))
end
if R.bin("<",v70,v69) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v68,v69,v70) end

end
return R.None
end end
error("no matching clause for m_trim") end)
v27["m_trim"] = v31
v32 = R.fn("m_indent",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v71 = R.patternArg(A,K,0,"s")

do
local v72 = R.num("1")
local v73 = R.call(P["len"],v71)
while (R.bin("<=",v72,v73) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v71,v72),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v71,v72),R.num("9")))) do
v72 = R.assign(v72,R.bin("+",v72,R.num("1")))
end
if R.bin("==",v72,R.num("1")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v71,R.num("1"),R.bin("-",v72,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_indent") end)
v27["m_indent"] = v32
v33 = R.fn("m_find_char",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v74 = R.patternArg(A,K,0,"s")
local v75 = R.patternArg(A,K,1,"target")
local v76 = R.patternArg(A,K,2,"from")

do
local v77 = v76
local v78 = R.call(P["len"],v74)
while R.bin("<=",v77,v78) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v74,v77),v75) then
do return v77 end
end
v77 = R.assign(v77,R.bin("+",v77,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_char") end)
v27["m_find_char"] = v33
v34 = R.fn("m_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle","from"},false,false) then
local v79 = R.patternArg(A,K,0,"s")
local v80 = R.patternArg(A,K,1,"needle")
local v81 = R.patternArg(A,K,2,"from")

do
local v82 = R.call(P["len"],v79)
local v83 = R.call(P["len"],v80)
if R.bin("==",v83,R.num("0")) then
do return v81 end
end
local v84 = v81
while R.bin("<=",R.bin("-",R.bin("+",v84,v83),R.num("1")),v82) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v79,v84,R.bin("-",R.bin("+",v84,v83),R.num("1"))),v80) then
do return v84 end
end
v84 = R.assign(v84,R.bin("+",v84,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_sub") end)
v27["m_find_sub"] = v34
v35 = R.fn("m_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v85 = R.patternArg(A,K,0,"src")

do
local v86 = R.list()
local v87 = R.num("1")
local v88 = R.num("1")
local v89 = R.call(P["len"],v85)
while R.bin("<=",v88,v89) do
local v90 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v85,v88)
if (R.bin("==",v90,R.num("10")) or R.bin("==",v90,R.num("13"))) then
R.call(P["push_back"],v86,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v85,v87,R.bin("-",v88,R.num("1"))))
if ((R.bin("==",v90,R.num("13")) and R.bin("<=",R.bin("+",v88,R.num("1")),v89)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v85,R.bin("+",v88,R.num("1"))),R.num("10"))) then
v88 = R.assign(v88,R.bin("+",v88,R.num("1")))
end
v87 = R.assign(v87,R.bin("+",v88,R.num("1")))
end
v88 = R.assign(v88,R.bin("+",v88,R.num("1")))
end
if (R.bin("<=",v87,v89) or R.bin("==",v89,R.num("0"))) then
R.call(P["push_back"],v86,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v85,v87,v89))
end
do return v86 end

end
return R.None
end end
error("no matching clause for m_split_lines") end)
v27["m_split_lines"] = v35
v36 = R.fn("m_is_word_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v91 = R.patternArg(A,K,0,"c")

do
do return ((((R.bin(">=",v91,R.num("65")) and R.bin("<=",v91,R.num("90"))) or (R.bin(">=",v91,R.num("97")) and R.bin("<=",v91,R.num("122")))) or R.bin("==",v91,R.num("95"))) or R.bin(">=",v91,R.num("128"))) end

end
return R.None
end end
error("no matching clause for m_is_word_start") end)
v27["m_is_word_start"] = v36
v37 = R.fn("m_is_word_char",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v92 = R.patternArg(A,K,0,"c")

do
do return (R.call(v36,v92) or (R.bin(">=",v92,R.num("48")) and R.bin("<=",v92,R.num("57")))) end

end
return R.None
end end
error("no matching clause for m_is_word_char") end)
v27["m_is_word_char"] = v37
v38 = R.fn("m_word_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","i"},false,false) then
local v93 = R.patternArg(A,K,0,"s")
local v94 = R.patternArg(A,K,1,"i")

do
local v95 = R.list()
while (R.bin("<=",v94,R.call(P["len"],v93)) and R.call(v37,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v93,v94))) do
R.call(P["push_back"],v95,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v93,v94,v94))
v94 = R.assign(v94,R.bin("+",v94,R.num("1")))
end
do return R.call(P["join"],v95,"") end

end
return R.None
end end
error("no matching clause for m_word_at") end)
v27["m_word_at"] = v38
v39 = R.fn("m_parse_header",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v96 = R.patternArg(A,K,0,"line")

do
local v97 = R.call(v31,v96)
if ((not R.call(v29,v97,"macro ")) and (not R.call(v29,v97,"macro\\t"))) then
do return R.list() end
end
local v98 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v97,R.num("6"),R.call(P["len"],v97)))
if R.bin("==",R.call(P["len"],v98),R.num("0")) then
do return R.list() end
end
local v99 = R.num("1")
while (R.bin("<=",v99,R.call(P["len"],v98)) and R.call(v37,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v98,v99))) do
v99 = R.assign(v99,R.bin("+",v99,R.num("1")))
end
local v100 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v98,R.num("1"),R.bin("-",v99,R.num("1")))
if R.bin("==",R.call(P["len"],v100),R.num("0")) then
do return R.list() end
end
while (R.bin("<=",v99,R.call(P["len"],v98)) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v98,v99),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v98,v99),R.num("9")))) do
v99 = R.assign(v99,R.bin("+",v99,R.num("1")))
end
if (R.bin(">",v99,R.call(P["len"],v98)) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v98,v99),R.num("40"))) then
do return R.list() end
end
local v101 = R.call(v33,v98,R.num("41"),R.bin("+",v99,R.num("1")))
if R.bin("<",v101,R.num("0")) then
do return R.list() end
end
local v102 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v98,R.bin("+",v101,R.num("1")),R.call(P["len"],v98)))
if R.bin("!=",v102,"=") then
do return R.list() end
end
local v103 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v98,R.bin("+",v99,R.num("1")),R.bin("-",v101,R.num("1")))
local v104 = R.list()
local v105 = ""
if R.bin("!=",R.call(v31,v103),"") then
local v106 = R.num("1")
local v107 = R.call(P["len"],v103)
local v108 = R.num("1")
while R.bin("<=",v108,v107) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v103,v108),R.num("44")) then
local v109 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v103,v106,R.bin("-",v108,R.num("1"))))
if R.call(v29,v109,"*") then
v105 = R.assign(v105,R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v109,R.num("2"),R.call(P["len"],v109))))
else
R.call(P["push_back"],v104,v109)
end
v106 = R.assign(v106,R.bin("+",v108,R.num("1")))
end
v108 = R.assign(v108,R.bin("+",v108,R.num("1")))
end
local v110 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v103,v106,v107))
if R.bin("!=",v110,"") then
if R.call(v29,v110,"*") then
v105 = R.assign(v105,R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v110,R.num("2"),R.call(P["len"],v110))))
else
R.call(P["push_back"],v104,v110)
end
end
end
do return R.list(v100,v104,v105) end

end
return R.None
end end
error("no matching clause for m_parse_header") end)
v27["m_parse_header"] = v39
v40 = R.fn("m_find_macro",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"defs","name"},false,false) then
local v111 = R.patternArg(A,K,0,"defs")
local v112 = R.patternArg(A,K,1,"name")

do
for v113 in R.iter(v111) do
if true then
local v114 = v113

if R.bin("==",R.get(v114,R.num("0")),v112) then
do return v114 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for m_find_macro") end)
v27["m_find_macro"] = v40
v41 = R.fn("m_collect",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v115 = R.patternArg(A,K,0,"src")

do
local v116 = R.call(v35,v115)
local v117 = R.list()
local v118 = R.list()
local v119 = R.num("0")
while R.bin("<",v119,R.call(P["len"],v116)) do
local v120 = R.list()
if (R.call(v29,R.call(v31,R.get(v116,v119)),"macro ") or R.call(v29,R.call(v31,R.get(v116,v119)),"macro\\t")) then
v120 = R.assign(v120,R.call(v39,R.get(v116,v119)))
if R.bin("==",R.call(P["len"],v120),R.num("0")) then
R.call(v28,"invalid mac definition")
end
end
if R.bin("==",R.call(P["len"],v120),R.num("0")) then
R.call(P["push_back"],v118,R.get(v116,v119))
v119 = R.assign(v119,R.bin("+",v119,R.num("1")))
else
local v121 = R.call(v32,R.get(v116,v119))
local v122 = ""
local v123 = R.list()
v119 = R.assign(v119,R.bin("+",v119,R.num("1")))
while R.bin("<",v119,R.call(P["len"],v116)) do
local v124 = R.get(v116,v119)
local v125 = R.call(v31,v124)
if R.bin("==",v125,"") then
R.call(P["push_back"],v123,"")
v119 = R.assign(v119,R.bin("+",v119,R.num("1")))
else
local v126 = R.call(v32,v124)
if R.bin("<=",R.call(P["len"],v126),R.call(P["len"],v121)) then
break
end
if R.bin("==",v122,"") then
v122 = R.assign(v122,v126)
end
if (not R.call(v29,v126,v122)) then
R.call(v28,"inconsistent mac indentation")
end
R.call(P["push_back"],v123,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v124,R.bin("+",R.call(P["len"],v122),R.num("1")),R.call(P["len"],v124)))
v119 = R.assign(v119,R.bin("+",v119,R.num("1")))
end
end
R.call(v42,v123)
if R.bin("==",R.call(P["len"],v123),R.num("0")) then
R.call(v28,"expected indented mac body")
end
R.call(P["push_back"],v117,R.list(R.get(v120,R.num("0")),R.get(v120,R.num("1")),R.get(v120,R.num("2")),v123))
R.call(P["push_back"],v118,"")
end
end
do return R.list(v117,R.call(P["join"],v118,"\n")) end

end
return R.None
end end
error("no matching clause for m_collect") end)
v27["m_collect"] = v41
v42 = R.fn("remove_trailing_empty",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v127 = R.patternArg(A,K,0,"items")

do
while (R.bin(">",R.call(P["len"],v127),R.num("0")) and R.bin("==",R.call(v31,R.get(v127,R.bin("-",R.call(P["len"],v127),R.num("1")))),"")) do
R.call(P["remove"],v127,R.bin("-",R.call(P["len"],v127),R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for remove_trailing_empty") end)
v27["remove_trailing_empty"] = v42
v43 = R.fn("m_env_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"env","name"},false,false) then
local v128 = R.patternArg(A,K,0,"env")
local v129 = R.patternArg(A,K,1,"name")

do
local v130 = R.bin("-",R.call(P["len"],v128),R.num("1"))
while R.bin(">=",v130,R.num("0")) do
if R.bin("==",R.get(R.get(v128,v130),R.num("0")),v129) then
do return R.get(R.get(v128,v130),R.num("1")) end
end
v130 = R.assign(v130,R.bin("-",v130,R.num("1")))
end
do return R.list() end

end
return R.None
end end
error("no matching clause for m_env_get") end)
v27["m_env_get"] = v43
v44 = R.fn("m_env_set",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"env","name","value"},false,false) then
local v131 = R.patternArg(A,K,0,"env")
local v132 = R.patternArg(A,K,1,"name")
local v133 = R.patternArg(A,K,2,"value")

do
local v134 = R.list()
for v135 in R.iter(v131) do
if true then
local v136 = v135

R.call(P["push_back"],v134,v136)
end end
R.call(P["push_back"],v134,R.list(v132,v133))
do return v134 end

end
return R.None
end end
error("no matching clause for m_env_set") end)
v27["m_env_set"] = v44
v45 = R.fn("m_bool",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"b"},false,false) then
local v137 = R.patternArg(A,K,0,"b")

do
if v137 then
do return R.list("str","true") end
end
do return R.list("str","false") end

end
return R.None
end end
error("no matching clause for m_bool") end)
v27["m_bool"] = v45
v46 = R.fn("m_truth",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"v"},false,false) then
local v138 = R.patternArg(A,K,0,"v")

do
if R.bin("==",R.call(P["len"],v138),R.num("0")) then
do return false end
end
if R.bin("==",R.get(v138,R.num("0")),"list") then
do return R.bin(">",R.call(P["len"],R.get(v138,R.num("1"))),R.num("0")) end
end
local v139 = R.get(v138,R.num("1"))
do return (((R.bin("!=",v139,"") and R.bin("!=",v139,"false")) and R.bin("!=",v139,"nil")) and R.bin("!=",v139,"0")) end

end
return R.None
end end
error("no matching clause for m_truth") end)
v27["m_truth"] = v46
v47 = R.fn("m_repr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"v"},false,false) then
local v140 = R.patternArg(A,K,0,"v")

do
if R.bin("==",R.call(P["len"],v140),R.num("0")) then
do return "" end
end
if R.bin("==",R.get(v140,R.num("0")),"list") then
do return R.call(P["join"],R.get(v140,R.num("1")),",") end
end
do return R.get(v140,R.num("1")) end

end
return R.None
end end
error("no matching clause for m_repr") end)
v27["m_repr"] = v47
v48 = R.fn("m_skip_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","i","quote"},false,false) then
local v141 = R.patternArg(A,K,0,"s")
local v142 = R.patternArg(A,K,1,"i")
local v143 = R.patternArg(A,K,2,"quote")

do
local v144 = R.call(P["len"],v141)
local v145 = R.bin("+",v142,R.num("1"))
while R.bin("<=",v145,v144) do
local v146 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v141,v145)
if (R.bin("==",v146,R.num("92")) and R.bin("!=",v143,R.num("96"))) then
v145 = R.assign(v145,R.bin("+",v145,R.num("2")))
elseif R.bin("==",v146,v143) then
do return R.bin("+",v145,R.num("1")) end
else
v145 = R.assign(v145,R.bin("+",v145,R.num("1")))
end
end
do return R.bin("+",v144,R.num("1")) end

end
return R.None
end end
error("no matching clause for m_skip_string") end)
v27["m_skip_string"] = v48
v49 = R.fn("m_find_op",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","op","word"},false,false) then
local v147 = R.patternArg(A,K,0,"s")
local v148 = R.patternArg(A,K,1,"op")
local v149 = R.patternArg(A,K,2,"word")

do
local v150 = R.num("1")
local v151 = R.call(P["len"],v147)
local v152 = R.num("0")
while R.bin("<=",v150,v151) do
local v153 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v147,v150)
if ((R.bin("==",v153,R.num("34")) or R.bin("==",v153,R.num("39"))) or R.bin("==",v153,R.num("96"))) then
v150 = R.assign(v150,R.call(v48,v147,v150,v153))
elseif ((R.bin("==",v153,R.num("40")) or R.bin("==",v153,R.num("91"))) or R.bin("==",v153,R.num("123"))) then
v152 = R.assign(v152,R.bin("+",v152,R.num("1")))
v150 = R.assign(v150,R.bin("+",v150,R.num("1")))
elseif ((R.bin("==",v153,R.num("41")) or R.bin("==",v153,R.num("93"))) or R.bin("==",v153,R.num("125"))) then
v152 = R.assign(v152,R.bin("-",v152,R.num("1")))
v150 = R.assign(v150,R.bin("+",v150,R.num("1")))
elseif (R.bin("==",v152,R.num("0")) and R.call(v29,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v147,v150,v151),v148)) then
local v154 = true
if v149 then
local v155 = (R.bin("==",v150,R.num("1")) or (not R.call(v37,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v147,R.bin("-",v150,R.num("1"))))))
local v156 = R.bin("+",v150,R.call(P["len"],v148))
local v157 = (R.bin(">",v156,v151) or (not R.call(v37,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v147,v156))))
v154 = R.assign(v154,(v155 and v157))
end
if v154 then
do return v150 end
end
v150 = R.assign(v150,R.bin("+",v150,R.num("1")))
else
v150 = R.assign(v150,R.bin("+",v150,R.num("1")))
end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for m_find_op") end)
v27["m_find_op"] = v49
v50 = R.fn("m_split_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v158 = R.patternArg(A,K,0,"s")

do
local v159 = R.list()
local v160 = R.num("1")
local v161 = R.num("0")
local v162 = R.num("1")
local v163 = R.call(P["len"],v158)
while R.bin("<=",v162,v163) do
local v164 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v158,v162)
if ((R.bin("==",v164,R.num("34")) or R.bin("==",v164,R.num("39"))) or R.bin("==",v164,R.num("96"))) then
v162 = R.assign(v162,R.call(v48,v158,v162,v164))
elseif ((R.bin("==",v164,R.num("40")) or R.bin("==",v164,R.num("91"))) or R.bin("==",v164,R.num("123"))) then
v161 = R.assign(v161,R.bin("+",v161,R.num("1")))
v162 = R.assign(v162,R.bin("+",v162,R.num("1")))
elseif ((R.bin("==",v164,R.num("41")) or R.bin("==",v164,R.num("93"))) or R.bin("==",v164,R.num("125"))) then
v161 = R.assign(v161,R.bin("-",v161,R.num("1")))
v162 = R.assign(v162,R.bin("+",v162,R.num("1")))
elseif (R.bin("==",v164,R.num("44")) and R.bin("==",v161,R.num("0"))) then
R.call(P["push_back"],v159,R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v158,v160,R.bin("-",v162,R.num("1")))))
v160 = R.assign(v160,R.bin("+",v162,R.num("1")))
v162 = R.assign(v162,R.bin("+",v162,R.num("1")))
else
v162 = R.assign(v162,R.bin("+",v162,R.num("1")))
end
end
local v165 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v158,v160,v163))
if R.bin("!=",v165,"") then
R.call(P["push_back"],v159,v165)
end
do return v159 end

end
return R.None
end end
error("no matching clause for m_split_list") end)
v27["m_split_list"] = v50
v51 = R.fn("m_unquote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v166 = R.patternArg(A,K,0,"s")

do
if R.bin(">=",R.call(P["len"],v166),R.num("2")) then
local v167 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v166,R.num("1"))
if ((R.bin("==",v167,R.num("34")) or R.bin("==",v167,R.num("39"))) or R.bin("==",v167,R.num("96"))) then
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("2"),R.bin("-",R.call(P["len"],v166),R.num("1"))) end
end
end
do return v166 end

end
return R.None
end end
error("no matching clause for m_unquote") end)
v27["m_unquote"] = v51
v52 = R.fn("m_eval",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"expr","env"},false,false) then
local v168 = R.patternArg(A,K,0,"expr")
local v169 = R.patternArg(A,K,1,"env")

do
local v170 = R.call(v31,v168)
local v171 = R.call(v49,v170,"||",false)
if R.bin("<",v171,R.num("0")) then
v171 = R.assign(v171,R.call(v49,v170," or ",true))
end
if R.bin(">",v171,R.num("0")) then
local v172 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.num("1"),R.bin("-",v171,R.num("1"))),v169)
if R.call(v46,v172) then
do return R.call(v45,true) end
end
local v173 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.bin("+",v171,R.num("2")),R.call(P["len"],v170)),v169)
do return R.call(v45,R.call(v46,v173)) end
end
v171 = R.assign(v171,R.call(v49,v170,"&&",false))
if R.bin("<",v171,R.num("0")) then
v171 = R.assign(v171,R.call(v49,v170," and ",true))
end
if R.bin(">",v171,R.num("0")) then
local v174 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.num("1"),R.bin("-",v171,R.num("1"))),v169)
if (not R.call(v46,v174)) then
do return R.call(v45,false) end
end
local v175 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.bin("+",v171,R.num("2")),R.call(P["len"],v170)),v169)
do return R.call(v45,R.call(v46,v175)) end
end
v171 = R.assign(v171,R.call(v49,v170,"==",false))
if R.bin(">",v171,R.num("0")) then
local v176 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.num("1"),R.bin("-",v171,R.num("1"))),v169)
local v177 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.bin("+",v171,R.num("2")),R.call(P["len"],v170)),v169)
do return R.call(v45,R.bin("==",R.call(v47,v176),R.call(v47,v177))) end
end
v171 = R.assign(v171,R.call(v49,v170,"!=",false))
if R.bin(">",v171,R.num("0")) then
local v178 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.num("1"),R.bin("-",v171,R.num("1"))),v169)
local v179 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.bin("+",v171,R.num("2")),R.call(P["len"],v170)),v169)
do return R.call(v45,R.bin("!=",R.call(v47,v178),R.call(v47,v179))) end
end
if R.call(v29,v170,"not ") then
do return R.call(v45,(not R.call(v46,R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.num("5"),R.call(P["len"],v170)),v169)))) end
end
if R.call(v29,v170,"!") then
do return R.call(v45,(not R.call(v46,R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.num("2"),R.call(P["len"],v170)),v169)))) end
end
if (R.bin(">=",R.call(P["len"],v170),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v170,R.num("1")),R.num("34"))) then
do return R.list("str",R.call(v51,v170)) end
end
if (R.bin(">=",R.call(P["len"],v170),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v170,R.num("1")),R.num("39"))) then
do return R.list("str",R.call(v51,v170)) end
end
if (R.bin(">=",R.call(P["len"],v170),R.num("2")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v170,R.num("1")),R.num("96"))) then
do return R.list("str",R.call(v51,v170)) end
end
if (R.call(v29,v170,"[") and R.call(v30,v170,"]")) then
local v180 = R.call(v50,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v170,R.num("2"),R.bin("-",R.call(P["len"],v170),R.num("1"))))
local v181 = R.list()
for v182 in R.iter(v180) do
if true then
local v183 = v182

R.call(P["push_back"],v181,R.call(v47,R.call(v52,v183,v169)))
end end
do return R.list("list",v181) end
end
if R.bin("==",v170,"true") then
do return R.call(v45,true) end
end
if ((R.bin("==",v170,"false") or R.bin("==",v170,"nil")) or R.bin("==",v170,"None")) then
do return R.call(v45,false) end
end
local v184 = R.call(v43,v169,v170)
if R.bin("==",R.call(P["len"],v184),R.num("0")) then
R.call(v28,R.bin("+","unknown template name ",v170))
end
do return v184 end

end
return R.None
end end
error("no matching clause for m_eval") end)
v27["m_eval"] = v52
v53 = R.fn("m_strip_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","start","stop","base"},false,false) then
local v185 = R.patternArg(A,K,0,"lines")
local v186 = R.patternArg(A,K,1,"start")
local v187 = R.patternArg(A,K,2,"stop")
local v188 = R.patternArg(A,K,3,"base")

do
local v189 = R.list()
local v190 = ""
for v191 in R.iter(R.call(P["range"],v186,v187)) do
if true then
local v192 = v191

local v193 = R.get(v185,v192)
if (R.bin("!=",R.call(v31,v193),"") and R.bin("==",v190,"")) then
v190 = R.assign(v190,R.call(v32,v193))
end
end end
local v194 = v186
while R.bin("<",v194,v187) do
local v195 = R.get(v185,v194)
if R.bin("==",R.call(v31,v195),"") then
R.call(P["push_back"],v189,"")
else
R.call(P["push_back"],v189,R.bin("+",v188,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v195,R.bin("+",R.call(P["len"],v190),R.num("1")),R.call(P["len"],v195))))
end
v194 = R.assign(v194,R.bin("+",v194,R.num("1")))
end
do return v189 end

end
return R.None
end end
error("no matching clause for m_strip_block") end)
v27["m_strip_block"] = v53
v54 = R.fn("m_subst_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line","env"},false,false) then
local v196 = R.patternArg(A,K,0,"line")
local v197 = R.patternArg(A,K,1,"env")

do
local v198 = R.list()
local v199 = R.num("1")
local v200 = R.call(P["len"],v196)
while R.bin("<=",v199,v200) do
local v201 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v196,v199)
if ((R.bin("==",v201,R.num("34")) or R.bin("==",v201,R.num("39"))) or R.bin("==",v201,R.num("96"))) then
local v202 = R.call(v48,v196,v199,v201)
R.call(P["push_back"],v198,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v196,v199,R.bin("-",v202,R.num("1"))))
v199 = R.assign(v199,v202)
elseif (R.bin("==",v201,R.num("35")) or ((R.bin("==",v201,R.num("47")) and R.bin("<",v199,v200)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v196,R.bin("+",v199,R.num("1"))),R.num("47")))) then
R.call(P["push_back"],v198,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v196,v199,v200))
v199 = R.assign(v199,R.bin("+",v200,R.num("1")))
elseif ((R.bin("==",v201,R.num("123")) and R.bin("<",v199,v200)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v196,R.bin("+",v199,R.num("1"))),R.num("123"))) then
local v203 = R.call(v34,v196,"}}",R.bin("+",v199,R.num("2")))
if R.bin("<",v203,R.num("0")) then
R.call(v28,"unterminated template placeholder")
end
local v204 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v196,R.bin("+",v199,R.num("2")),R.bin("-",v203,R.num("1"))))
local v205 = R.call(v52,v204,v197)
R.call(P["push_back"],v198,R.call(v47,v205))
v199 = R.assign(v199,R.bin("+",v203,R.num("2")))
else
R.call(P["push_back"],v198,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v196,v199,v199))
v199 = R.assign(v199,R.bin("+",v199,R.num("1")))
end
end
do return R.call(P["join"],v198,"") end

end
return R.None
end end
error("no matching clause for m_subst_line") end)
v27["m_subst_line"] = v54
v55 = R.fn("m_block_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","start","base"},false,false) then
local v206 = R.patternArg(A,K,0,"lines")
local v207 = R.patternArg(A,K,1,"start")
local v208 = R.patternArg(A,K,2,"base")

do
local v209 = v207
while R.bin("<",v209,R.call(P["len"],v206)) do
local v210 = R.get(v206,v209)
if R.bin("==",R.call(v31,v210),"") then
v209 = R.assign(v209,R.bin("+",v209,R.num("1")))
elseif R.bin(">",R.call(P["len"],R.call(v32,v210)),R.call(P["len"],v208)) then
v209 = R.assign(v209,R.bin("+",v209,R.num("1")))
else
break
end
end
do return v209 end

end
return R.None
end end
error("no matching clause for m_block_end") end)
v27["m_block_end"] = v55
v56 = R.fn("m_render",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","env","depth"},false,false) then
local v211 = R.patternArg(A,K,0,"lines")
local v212 = R.patternArg(A,K,1,"env")
local v213 = R.patternArg(A,K,2,"depth")

do
if R.bin(">",v213,R.num("64")) then
R.call(v28,"template nesting limit exceeded")
end
local v214 = R.list()
local v215 = R.num("0")
while R.bin("<",v215,R.call(P["len"],v211)) do
local v216 = R.get(v211,v215)
local v217 = R.call(v31,v216)
local v218 = R.call(v32,v216)
if (R.call(v29,v217,"{%") and R.call(v30,v217,"%}")) then
local v219 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v217,R.num("3"),R.bin("-",R.call(P["len"],v217),R.num("2"))))
if R.call(v29,v219,"if ") then
local v220 = R.call(v55,v211,R.bin("+",v215,R.num("1")),v218)
local v221 = R.call(v53,v211,R.bin("+",v215,R.num("1")),v220,v218)
local v222 = R.list()
if (R.bin("<",v220,R.call(P["len"],v211)) and R.call(v29,R.call(v31,R.get(v211,v220)),"{% else")) then
local v223 = R.call(v55,v211,R.bin("+",v220,R.num("1")),v218)
v222 = R.assign(v222,R.call(v53,v211,R.bin("+",v220,R.num("1")),v223,v218))
v220 = R.assign(v220,v223)
end
local v224 = R.call(v52,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v219,R.num("4"),R.call(P["len"],v219)),v212)
local v225 = R.list()
if R.call(v46,v224) then
v225 = R.assign(v225,v221)
else
v225 = R.assign(v225,v222)
end
for v226 in R.iter(R.call(v56,v225,v212,R.bin("+",v213,R.num("1")))) do
if true then
local v227 = v226

R.call(P["push_back"],v214,v227)
end end
v215 = R.assign(v215,v220)
elseif R.call(v29,v219,"for ") then
local v228 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v219,R.num("5"),R.call(P["len"],v219))
local v229 = R.call(v34,v228," in ",R.num("1"))
if R.bin("<",v229,R.num("1")) then
R.call(v28,"invalid for directive")
end
local v230 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v228,R.num("1"),R.bin("-",v229,R.num("1"))))
local v231 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v228,R.bin("+",v229,R.num("4")),R.call(P["len"],v228)))
local v232 = R.call(v55,v211,R.bin("+",v215,R.num("1")),v218)
local v233 = R.call(v53,v211,R.bin("+",v215,R.num("1")),v232,v218)
local v234 = R.call(v52,v231,v212)
if R.bin("!=",R.get(v234,R.num("0")),"list") then
R.call(v28,"for directive expects a list")
end
for v235 in R.iter(R.get(v234,R.num("1"))) do
if true then
local v236 = v235

local v237 = R.call(v44,v212,v230,R.list("str",v236))
for v238 in R.iter(R.call(v56,v233,v237,R.bin("+",v213,R.num("1")))) do
if true then
local v239 = v238

R.call(P["push_back"],v214,v239)
end end
end end
v215 = R.assign(v215,v232)
elseif R.call(v29,v219,"else") then
R.call(v28,"unexpected else directive")
else
R.call(v28,"invalid template directive")
end
else
R.call(P["push_back"],v214,R.call(v54,v216,v212))
v215 = R.assign(v215,R.bin("+",v215,R.num("1")))
end
end
do return v214 end

end
return R.None
end end
error("no matching clause for m_render") end)
v27["m_render"] = v56
v57 = R.fn("m_parse_call_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","open_at"},false,false) then
local v240 = R.patternArg(A,K,0,"src")
local v241 = R.patternArg(A,K,1,"open_at")

do
local v242 = R.call(P["len"],v240)
local v243 = R.list()
local v244 = R.bin("+",v241,R.num("1"))
local v245 = v244
local v246 = R.num("0")
while R.bin("<=",v245,v242) do
local v247 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v240,v245)
if ((R.bin("==",v247,R.num("34")) or R.bin("==",v247,R.num("39"))) or R.bin("==",v247,R.num("96"))) then
v245 = R.assign(v245,R.call(v48,v240,v245,v247))
elseif ((R.bin("==",v247,R.num("47")) and R.bin("<",v245,v242)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v240,R.bin("+",v245,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v245,v242) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v240,v245),R.num("10"))) do
v245 = R.assign(v245,R.bin("+",v245,R.num("1")))
end
elseif R.bin("==",v247,R.num("35")) then
while (R.bin("<=",v245,v242) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v240,v245),R.num("10"))) do
v245 = R.assign(v245,R.bin("+",v245,R.num("1")))
end
elseif ((R.bin("==",v247,R.num("40")) or R.bin("==",v247,R.num("91"))) or R.bin("==",v247,R.num("123"))) then
v246 = R.assign(v246,R.bin("+",v246,R.num("1")))
v245 = R.assign(v245,R.bin("+",v245,R.num("1")))
elseif ((R.bin("==",v247,R.num("41")) or R.bin("==",v247,R.num("93"))) or R.bin("==",v247,R.num("125"))) then
if R.bin("==",v246,R.num("0")) then
if R.bin("!=",v247,R.num("41")) then
R.call(v28,"mismatched mac argument delimiter")
end
local v248 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v240,v244,R.bin("-",v245,R.num("1"))))
if R.bin("!=",v248,"") then
R.call(P["push_back"],v243,v248)
end
do return R.list(v243,R.bin("+",v245,R.num("1"))) end
end
v246 = R.assign(v246,R.bin("-",v246,R.num("1")))
v245 = R.assign(v245,R.bin("+",v245,R.num("1")))
elseif (R.bin("==",v247,R.num("44")) and R.bin("==",v246,R.num("0"))) then
local v249 = R.call(v31,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v240,v244,R.bin("-",v245,R.num("1"))))
if R.bin("==",v249,"") then
R.call(v28,"empty mac argument")
end
R.call(P["push_back"],v243,v249)
v244 = R.assign(v244,R.bin("+",v245,R.num("1")))
v245 = R.assign(v245,R.bin("+",v245,R.num("1")))
else
v245 = R.assign(v245,R.bin("+",v245,R.num("1")))
end
end
R.call(v28,"unterminated mac call")
do return R.list(v243,R.bin("+",v242,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_parse_call_args") end)
v27["m_parse_call_args"] = v57
v58 = R.fn("m_line_indent_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","start"},false,false) then
local v250 = R.patternArg(A,K,0,"src")
local v251 = R.patternArg(A,K,1,"start")

do
local v252 = v251
while (R.bin(">",v252,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v250,R.bin("-",v252,R.num("1"))),R.num("10"))) do
v252 = R.assign(v252,R.bin("-",v252,R.num("1")))
end
local v253 = v252
while (R.bin("<",v253,v251) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v250,v253),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v250,v253),R.num("9")))) do
v253 = R.assign(v253,R.bin("+",v253,R.num("1")))
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v250,v252,R.bin("-",v253,R.num("1"))) end

end
return R.None
end end
error("no matching clause for m_line_indent_at") end)
v27["m_line_indent_at"] = v58
v59 = R.fn("m_render_call",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"mac","args"},false,false) then
local v254 = R.patternArg(A,K,0,"mac")
local v255 = R.patternArg(A,K,1,"args")

do
local v256 = R.get(v254,R.num("1"))
local v257 = R.get(v254,R.num("2"))
if (R.bin("<",R.call(P["len"],v255),R.call(P["len"],v256)) or (R.bin("==",v257,"") and R.bin("!=",R.call(P["len"],v255),R.call(P["len"],v256)))) then
R.call(v28,R.bin("+","wrong argument count for mac ",R.get(v254,R.num("0"))))
end
local v258 = R.list()
local v259 = R.num("0")
while R.bin("<",v259,R.call(P["len"],v256)) do
v258 = R.assign(v258,R.call(v44,v258,R.get(v256,v259),R.list("str",R.get(v255,v259))))
v259 = R.assign(v259,R.bin("+",v259,R.num("1")))
end
if R.bin("!=",v257,"") then
local v260 = R.list()
local v261 = R.call(P["len"],v256)
while R.bin("<",v261,R.call(P["len"],v255)) do
R.call(P["push_back"],v260,R.get(v255,v261))
v261 = R.assign(v261,R.bin("+",v261,R.num("1")))
end
v258 = R.assign(v258,R.call(v44,v258,v257,R.list("list",v260)))
end
local v262 = R.call(v56,R.get(v254,R.num("3")),v258,R.num("0"))
do return R.call(P["join"],v262,"\n") end

end
return R.None
end end
error("no matching clause for m_render_call") end)
v27["m_render_call"] = v59
v60 = R.fn("m_expand_calls",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","defs","depth"},false,false) then
local v263 = R.patternArg(A,K,0,"src")
local v264 = R.patternArg(A,K,1,"defs")
local v265 = R.patternArg(A,K,2,"depth")

do
if R.bin(">",v265,R.num("64")) then
R.call(v28,"mac recursion limit exceeded")
end
local v266 = R.list()
local v267 = R.num("1")
local v268 = R.call(P["len"],v263)
while R.bin("<=",v267,v268) do
local v269 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v267)
if R.bin("==",v269,R.num("34")) then
if ((R.bin("<=",R.bin("+",v267,R.num("2")),v268) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("2"))),R.num("34"))) then
local v270 = R.bin("+",v267,R.num("3"))
while (R.bin("<=",R.bin("+",v270,R.num("2")),v268) and (not ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v270),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v270,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v270,R.num("2"))),R.num("34"))))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v270),R.num("92")) then
v270 = R.assign(v270,R.bin("+",v270,R.num("2")))
else
v270 = R.assign(v270,R.bin("+",v270,R.num("1")))
end
end
if R.bin("<=",R.bin("+",v270,R.num("2")),v268) then
v270 = R.assign(v270,R.bin("+",v270,R.num("3")))
end
R.call(P["push_back"],v266,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v263,v267,R.bin("-",v270,R.num("1"))))
v267 = R.assign(v267,v270)
else
local v271 = R.call(v48,v263,v267,R.num("34"))
R.call(P["push_back"],v266,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v263,v267,R.bin("-",v271,R.num("1"))))
v267 = R.assign(v267,v271)
end
elseif R.bin("==",v269,R.num("96")) then
local v272 = R.call(v48,v263,v267,R.num("96"))
R.call(P["push_back"],v266,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v263,v267,R.bin("-",v272,R.num("1"))))
v267 = R.assign(v267,v272)
elseif ((R.bin("==",v269,R.num("47")) and R.bin("<",v267,v268)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("1"))),R.num("47"))) then
local v273 = v267
while (R.bin("<=",v273,v268) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v273),R.num("10"))) do
v273 = R.assign(v273,R.bin("+",v273,R.num("1")))
end
R.call(P["push_back"],v266,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v263,v267,R.bin("-",v273,R.num("1"))))
v267 = R.assign(v267,v273)
elseif R.bin("==",v269,R.num("35")) then
local v274 = v267
while (R.bin("<=",v274,v268) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v274),R.num("10"))) do
v274 = R.assign(v274,R.bin("+",v274,R.num("1")))
end
R.call(P["push_back"],v266,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v263,v267,R.bin("-",v274,R.num("1"))))
v267 = R.assign(v267,v274)
elseif ((R.bin("==",v269,R.num("47")) and R.bin("<",v267,v268)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("1"))),R.num("42"))) then
local v275 = R.bin("+",v267,R.num("2"))
while (R.bin("<=",R.bin("+",v275,R.num("1")),v268) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v275),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v275,R.num("1"))),R.num("47"))))) do
v275 = R.assign(v275,R.bin("+",v275,R.num("1")))
end
R.call(P["push_back"],v266,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v263,v267,R.bin("+",v275,R.num("1"))))
v267 = R.assign(v267,R.bin("+",v275,R.num("2")))
elseif (((R.bin("==",v269,R.num("40")) and R.bin("<=",R.bin("+",v267,R.num("2")),v268)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v267,R.num("2"))),R.num("13")))) then
local v276 = R.bin("+",v267,R.num("2"))
while (R.bin("<=",R.bin("+",v276,R.num("1")),v268) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v276),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("+",v276,R.num("1"))),R.num("41"))))) do
v276 = R.assign(v276,R.bin("+",v276,R.num("1")))
end
R.call(P["push_back"],v266,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v263,v267,R.bin("+",v276,R.num("1"))))
v267 = R.assign(v267,R.bin("+",v276,R.num("2")))
elseif R.call(v36,v269) then
local v277 = v267
local v278 = R.call(v38,v263,v267)
v267 = R.assign(v267,R.bin("+",v267,R.call(P["len"],v278)))
local v279 = R.call(v40,v264,v278)
local v280 = (R.bin(">",v277,R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,R.bin("-",v277,R.num("1"))),R.num("46")))
if (R.bin(">",R.call(P["len"],v279),R.num("0")) and (not v280)) then
local v281 = v267
while (R.bin("<=",v281,v268) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v281),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v281),R.num("9")))) do
v281 = R.assign(v281,R.bin("+",v281,R.num("1")))
end
if (R.bin("<=",v281,v268) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v263,v281),R.num("40"))) then
local v282 = R.call(v57,v263,v281)
local v283 = R.get(v282,R.num("0"))
local v284 = R.get(v282,R.num("1"))
local v285 = R.call(v60,R.call(v59,v279,v283),v264,R.bin("+",v265,R.num("1")))
local v286 = R.call(v58,v263,v277)
if R.bin("!=",v286,"") then
v285 = R.assign(v285,R.call(v61,v285,v286))
end
R.call(P["push_back"],v266,v285)
v267 = R.assign(v267,v284)
else
R.call(P["push_back"],v266,v278)
end
else
R.call(P["push_back"],v266,v278)
end
else
R.call(P["push_back"],v266,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v263,v267,v267))
v267 = R.assign(v267,R.bin("+",v267,R.num("1")))
end
end
do return R.call(P["join"],v266,"") end

end
return R.None
end end
error("no matching clause for m_expand_calls") end)
v27["m_expand_calls"] = v60
v61 = R.fn("m_replace_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"text","indent"},false,false) then
local v287 = R.patternArg(A,K,0,"text")
local v288 = R.patternArg(A,K,1,"indent")

do
local v289 = R.list()
local v290 = R.num("1")
local v291 = R.call(P["len"],v287)
while R.bin("<=",v290,v291) do
local v292 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v287,v290)
if R.bin("==",v292,R.num("10")) then
R.call(P["push_back"],v289,R.bin("+","\n",v288))
else
R.call(P["push_back"],v289,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v287,v290,v290))
end
v290 = R.assign(v290,R.bin("+",v290,R.num("1")))
end
do return R.call(P["join"],v289,"") end

end
return R.None
end end
error("no matching clause for m_replace_newline") end)
v27["m_replace_newline"] = v61
v62 = R.fn("expand_macros",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v293 = R.patternArg(A,K,0,"src")

do
local v294 = R.call(v41,v293)
local v295 = R.get(v294,R.num("0"))
if R.bin("==",R.call(P["len"],v295),R.num("0")) then
do return v293 end
end
local v296 = R.get(v294,R.num("1"))
if R.call(v30,v293,"\n") then
v296 = R.assign(v296,R.bin("+",v296,"\n"))
end
do return R.call(v60,v296,v295,R.num("0")) end

end
return R.None
end end
error("no matching clause for expand_macros") end)
v27["expand_macros"] = v62
end
local v297 = {__module=true}
do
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
local v358
local v359
local v360
local v361
local v362
local v363
local v364
local v365
local v366
local v367
local v368
local v369 = R.list("","",R.num("1"),R.num("1"))
local v370 = ""
local v371 = R.list()
local v372 = false
local v373 = R.map("",{})
local v374 = ""
v298 = R.fn("set_source_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v375 = R.patternArg(A,K,0,"name")

do
v370 = R.assign(v370,v375)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_source_file") end)
v297["set_source_file"] = v298
v299 = R.fn("parser_clear",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
v369 = R.assign(v369,R.list("","",R.num("1"),R.num("1")))
v370 = R.assign(v370,"")
v371 = R.assign(v371,R.list())
v372 = R.assign(v372,false)
v373 = R.assign(v373,R.map("",{}))
v374 = R.assign(v374,"")
do return R["None"] end

end
return R.None
end end
error("no matching clause for parser_clear") end)
v297["parser_clear"] = v299
v300 = R.fn("record_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","tok"},false,false) then
local v376 = R.patternArg(A,K,0,"node")
local v377 = R.patternArg(A,K,1,"tok")

do
if R.bin("==",R.call(P["len"],v376),R.num("0")) then
do return R["None"] end
end
local v378 = R.num("1")
local v379 = R.num("1")
if (R.bin(">",R.call(P["len"],v377),R.num("3")) and R.bin(">",R.get(v377,R.num("2")),R.num("0"))) then
v378 = R.assign(v378,R.get(v377,R.num("2")))
v379 = R.assign(v379,R.get(v377,R.num("3")))
end
R.set(v373,v376,R.list(v378,v379,v370))
do return R["None"] end

end
return R.None
end end
error("no matching clause for record_node") end)
v297["record_node"] = v300
v301 = R.fn("node_has_pos",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v380 = R.patternArg(A,K,0,"node")

do
do return R.call(P["has_key"],v373,v380) end

end
return R.None
end end
error("no matching clause for node_has_pos") end)
v297["node_has_pos"] = v301
v302 = R.fn("node_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v381 = R.patternArg(A,K,0,"node")

do
if (not R.call(P["has_key"],v373,v381)) then
do return R.num("1") end
end
do return R.get(R.get(v373,v381),R.num("0")) end

end
return R.None
end end
error("no matching clause for node_line") end)
v297["node_line"] = v302
v303 = R.fn("node_col",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v382 = R.patternArg(A,K,0,"node")

do
if (not R.call(P["has_key"],v373,v382)) then
do return R.num("1") end
end
do return R.get(R.get(v373,v382),R.num("1")) end

end
return R.None
end end
error("no matching clause for node_col") end)
v297["node_col"] = v303
v304 = R.fn("node_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","fallback"},false,false) then
local v383 = R.patternArg(A,K,0,"node")
local v384 = R.patternArg(A,K,1,"fallback")

do
if (not R.call(P["has_key"],v373,v383)) then
do return v384 end
end
do return R.get(R.get(v373,v383),R.num("2")) end

end
return R.None
end end
error("no matching clause for node_file") end)
v297["node_file"] = v304
v305 = R.fn("add_diagnostic",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"file","line","col","msg"},false,false) then
local v385 = R.patternArg(A,K,0,"file")
local v386 = R.patternArg(A,K,1,"line")
local v387 = R.patternArg(A,K,2,"col")
local v388 = R.patternArg(A,K,3,"msg")

do
local v389 = R.list(v385,v386,v387,v388)
for v390 in R.iter(v371) do
if true then
local v391 = v390

if (((R.bin("==",R.get(v391,R.num("0")),v385) and R.bin("==",R.get(v391,R.num("1")),v386)) and R.bin("==",R.get(v391,R.num("2")),v387)) and R.bin("==",R.get(v391,R.num("3")),v388)) then
do return R["None"] end
end
end end
R.call(P["push_back"],v371,v389)
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_diagnostic") end)
v297["add_diagnostic"] = v305
v306 = R.fn("parser_error_count",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.call(P["len"],v371) end

end
return R.None
end end
error("no matching clause for parser_error_count") end)
v297["parser_error_count"] = v306
v307 = R.fn("parser_errors",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return v371 end

end
return R.None
end end
error("no matching clause for parser_errors") end)
v297["parser_errors"] = v307
v308 = R.fn("print_parser_diagnostics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
for v392 in R.iter(v371) do
if true then
local v393 = v392

if R.bin("!=",R.get(v393,R.num("0")),"") then
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.get(v393,R.num("0"))),":"),R.call(R["str"],R.get(v393,R.num("1")))),":"),R.call(R["str"],R.get(v393,R.num("2")))),": "),R.get(v393,R.num("3"))))
else
R.call(R["print"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","simpc: ",R.call(R["str"],R.get(v393,R.num("1")))),":"),R.call(R["str"],R.get(v393,R.num("2")))),": "),R.get(v393,R.num("3"))))
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for print_parser_diagnostics") end)
v297["print_parser_diagnostics"] = v308
v309 = R.fn("pfail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v394 = R.patternArg(A,K,0,"msg")

do
v374 = R.assign(v374,v394)
local v395 = v369
local v396 = R.num("1")
local v397 = R.num("1")
if (R.bin(">",R.call(P["len"],v395),R.num("3")) and R.bin(">",R.get(v395,R.num("2")),R.num("0"))) then
v396 = R.assign(v396,R.get(v395,R.num("2")))
v397 = R.assign(v397,R.get(v395,R.num("3")))
end
R.call(v305,v370,v396,v397,v394)
v372 = R.assign(v372,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for pfail") end)
v297["pfail"] = v309
v310 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v398 = R.patternArg(A,K,0,"msg")

do
R.call(v309,v398)
R.call(v308)
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for fail") end)
v297["fail"] = v310
v311 = R.fn("tk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v399 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("eof","",R.num("0"),R.num("0")) end
end
local v400 = R.get(v399,R.num("0"))
local v401 = R.get(v399,R.num("1"))
if R.bin("<",v401,R.call(P["len"],v400)) then
local v402 = R.get(v400,v401)
v369 = R.assign(v369,v402)
do return v402 end
end
v369 = R.assign(v369,R.list("eof","",R.num("0"),R.num("0")))
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk") end)
v297["tk"] = v311
v312 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v403 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v311,v403),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v297["tt"] = v312
v313 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v404 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v311,v404),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v297["tk_kind"] = v313
v314 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v405 = R.patternArg(A,K,0,"ps")

do
local v406 = R.get(v405,R.num("0"))
local v407 = R.bin("+",R.get(v405,R.num("1")),R.num("1"))
if R.bin("<",v407,R.call(P["len"],v406)) then
do return R.get(R.get(v406,v407),R.num("1")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for next_tt") end)
v297["next_tt"] = v314
v315 = R.fn("tok_at",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","offset"},false,false) then
local v408 = R.patternArg(A,K,0,"ps")
local v409 = R.patternArg(A,K,1,"offset")

do
local v410 = R.get(v408,R.num("0"))
local v411 = R.bin("+",R.get(v408,R.num("1")),v409)
if R.bin("<",v411,R.call(P["len"],v410)) then
do return R.get(v410,v411) end
end
do return R.list("eof","",R.num("0"),R.num("0")) end

end
return R.None
end end
error("no matching clause for tok_at") end)
v297["tok_at"] = v315
v316 = R.fn("adv",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v412 = R.patternArg(A,K,0,"ps")

do
if (not v372) then
R.set(v412,R.num("1"),R.bin("+",R.get(v412,R.num("1")),R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v297["adv"] = v316
v317 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v413 = R.patternArg(A,K,0,"ps")
local v414 = R.patternArg(A,K,1,"text")

do
if v372 then
do return false end
end
if R.bin("==",R.call(v312,v413),v414) then
R.call(v316,v413)
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for eat") end)
v297["eat"] = v317
v318 = R.fn("token_label",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v415 = R.patternArg(A,K,0,"ps")

do
local v416 = R.call(v311,v415)
if R.bin("==",R.get(v416,R.num("0")),"nl") then
do return "newline" end
end
if R.bin("==",R.get(v416,R.num("0")),"eof") then
do return "end of file" end
end
if R.bin("==",R.get(v416,R.num("1")),"") then
do return R.get(v416,R.num("0")) end
end
do return R.get(v416,R.num("1")) end

end
return R.None
end end
error("no matching clause for token_label") end)
v297["token_label"] = v318
v319 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v417 = R.patternArg(A,K,0,"ps")
local v418 = R.patternArg(A,K,1,"text")

do
if v372 then
do return R["None"] end
end
if (not R.call(v317,v417,v418)) then
R.call(v309,R.bin("+",R.bin("+",R.bin("+","expected ",v418)," got "),R.call(v318,v417)))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for need") end)
v297["need"] = v319
v320 = R.fn("need_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v419 = R.patternArg(A,K,0,"ps")
local v420 = R.patternArg(A,K,1,"kind")

do
if v372 then
do return R["None"] end
end
if R.bin("!=",R.call(v313,v419),v420) then
R.call(v309,R.bin("+",R.bin("+",R.bin("+","expected ",v420)," token got "),R.call(v318,v419)))
end
R.call(v316,v419)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v297["need_kind"] = v320
v321 = R.fn("end_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v421 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v313,v421),"nl") then
R.call(v316,v421)
elseif (R.bin(">",R.call(P["len"],v421),R.num("2")) and R.get(v421,R.num("2"))) then
R.set(v421,R.num("2"),false)
else
R.call(v320,v421,"nl")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for end_statement") end)
v297["end_statement"] = v321
v322 = R.fn("trim_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v422 = R.patternArg(A,K,0,"s")

do
local v423 = R.num("1")
local v424 = R.call(P["len"],v422)
while (R.bin("<=",v423,v424) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v422,v423),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v422,v423),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v422,v423),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v422,v423),R.num("13")))) do
v423 = R.assign(v423,R.bin("+",v423,R.num("1")))
end
while (R.bin(">=",v424,v423) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v422,v424),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v422,v424),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v422,v424),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v422,v424),R.num("13")))) do
v424 = R.assign(v424,R.bin("-",v424,R.num("1")))
end
if R.bin("<",v424,v423) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v422,v423,v424) end

end
return R.None
end end
error("no matching clause for trim_doc") end)
v297["trim_doc"] = v322
v323 = R.fn("pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v425 = R.patternArg(A,K,0,"ps")

do
if R.bin(">",R.call(P["len"],v425),R.num("4")) then
do return R.get(v425,R.num("4")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for pending_doc") end)
v297["pending_doc"] = v323
v324 = R.fn("set_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v426 = R.patternArg(A,K,0,"ps")
local v427 = R.patternArg(A,K,1,"text")

do
while R.bin("<=",R.call(P["len"],v426),R.num("4")) do
R.call(P["push_back"],v426,"")
end
R.set(v426,R.num("4"),v427)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_pending_doc") end)
v297["set_pending_doc"] = v324
v325 = R.fn("clear_pending_doc",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v428 = R.patternArg(A,K,0,"ps")

do
while R.bin("<=",R.call(P["len"],v428),R.num("4")) do
R.call(P["push_back"],v428,"")
end
R.set(v428,R.num("4"),"")
do return R["None"] end

end
return R.None
end end
error("no matching clause for clear_pending_doc") end)
v297["clear_pending_doc"] = v325
v326 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v429 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v429,"or") or R.bin("==",v429,"||")) then
do return R.num("1") end
end
if (R.bin("==",v429,"and") or R.bin("==",v429,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v429,"==") or R.bin("==",v429,"!=")) or R.bin("==",v429,"<")) or R.bin("==",v429,"<=")) or R.bin("==",v429,">")) or R.bin("==",v429,">=")) then
do return R.num("3") end
end
if (R.bin("==",v429,"+") or R.bin("==",v429,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v429,"*") or R.bin("==",v429,"/")) or R.bin("==",v429,"%")) then
do return R.num("5") end
end
do return R.num("0") end

end
return R.None
end end
error("no matching clause for prec") end)
v297["prec"] = v326
v327 = R.fn("recover_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","start_pos"},false,false) then
local v430 = R.patternArg(A,K,0,"ps")
local v431 = R.patternArg(A,K,1,"start_pos")

do
local v432 = R.get(v430,R.num("0"))
local v433 = v431
local v434 = R.num("0")
local v435 = R.call(P["len"],v432)
while R.bin("<",v433,v435) do
local v436 = R.get(R.get(v432,v433),R.num("0"))
if R.bin("==",v436,"eof") then
break
end
if R.bin("==",v436,"nl") then
if R.bin("==",v434,R.num("0")) then
v433 = R.assign(v433,R.bin("+",v433,R.num("1")))
if (R.bin("<",v433,v435) and R.bin("==",R.get(R.get(v432,v433),R.num("0")),"indent")) then
v434 = R.assign(v434,R.num("1"))
v433 = R.assign(v433,R.bin("+",v433,R.num("1")))
else
break
end
else
v433 = R.assign(v433,R.bin("+",v433,R.num("1")))
end
elseif R.bin("==",v436,"indent") then
v434 = R.assign(v434,R.bin("+",v434,R.num("1")))
v433 = R.assign(v433,R.bin("+",v433,R.num("1")))
elseif R.bin("==",v436,"dedent") then
if R.bin("==",v434,R.num("0")) then
break
end
v434 = R.assign(v434,R.bin("-",v434,R.num("1")))
v433 = R.assign(v433,R.bin("+",v433,R.num("1")))
if R.bin("==",v434,R.num("0")) then
break
end
else
v433 = R.assign(v433,R.bin("+",v433,R.num("1")))
end
end
R.set(v430,R.num("1"),v433)
v372 = R.assign(v372,false)
do return R["None"] end

end
return R.None
end end
error("no matching clause for recover_statement") end)
v297["recover_statement"] = v327
v328 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v437 = R.patternArg(A,K,0,"ps")

do
local v438 = R.list()
while R.bin("!=",R.call(v313,v437),"eof") do
if R.bin("==",R.call(v313,v437),"nl") then
R.call(v316,v437)
elseif R.bin("==",R.call(v313,v437),"doc") then
R.call(v324,v437,R.call(v322,R.get(R.call(v311,v437),R.num("1"))))
R.call(v316,v437)
else
local v439 = R.get(v437,R.num("1"))
local v440 = R.call(v311,v437)
local v441 = R.call(v353,v437)
if v372 then
local v442 = R.list("error_stmt",v374)
R.call(v300,v442,v440)
R.call(P["push_back"],v438,v442)
R.call(v325,v437)
R.call(v327,v437,v439)
else
R.call(P["push_back"],v438,v441)
R.call(v325,v437)
end
end
end
do return v438 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v297["parse_program"] = v328
v329 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v443 = R.patternArg(A,K,0,"ps")

do
R.call(v320,v443,"nl")
R.call(v320,v443,"indent")
local v444 = R.list()
while (R.bin("!=",R.call(v313,v443),"dedent") and R.bin("!=",R.call(v313,v443),"eof")) do
if R.bin("==",R.call(v313,v443),"nl") then
R.call(v316,v443)
elseif R.bin("==",R.call(v313,v443),"doc") then
R.call(v324,v443,R.call(v322,R.get(R.call(v311,v443),R.num("1"))))
R.call(v316,v443)
else
local v445 = R.get(v443,R.num("1"))
local v446 = R.call(v311,v443)
local v447 = R.call(v353,v443)
if v372 then
local v448 = R.list("error_stmt",v374)
R.call(v300,v448,v446)
R.call(P["push_back"],v444,v448)
R.call(v325,v443)
R.call(v327,v443,v445)
else
R.call(P["push_back"],v444,v447)
R.call(v325,v443)
end
end
end
R.call(v320,v443,"dedent")
do return v444 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v297["parse_block"] = v329
v330 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v449 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v449)
local v450 = R.list()
local v451 = R.call(v354,v449)
R.call(v319,v449,":")
local v452 = R.call(v329,v449)
R.call(P["push_back"],v450,R.list(v451,v452))
while R.bin("==",R.call(v312,v449),"elif") do
R.call(v316,v449)
local v453 = R.call(v354,v449)
R.call(v319,v449,":")
local v454 = R.call(v329,v449)
R.call(P["push_back"],v450,R.list(v453,v454))
end
local v455 = R.list()
if R.bin("==",R.call(v312,v449),"else") then
R.call(v316,v449)
R.call(v319,v449,":")
v455 = R.assign(v455,R.call(v329,v449))
end
do return R.list("if",v450,v455) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v297["parse_if"] = v330
v331 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v456 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v456)
local v457 = R.call(v354,v456)
R.call(v319,v456,":")
local v458 = R.call(v329,v456)
do return R.list("while",v457,v458) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v297["parse_while"] = v331
v332 = R.fn("parse_pattern_multi",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v459 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("pwild") end
end
local v460 = R.call(v356,v459)
if (not R.call(v317,v459,",")) then
do return v460 end
end
local v461 = R.list(v460)
while true do
if v372 then
break
end
R.call(P["push_back"],v461,R.call(v356,v459))
if (not R.call(v317,v459,",")) then
break
end
end
do return R.list("ptuple",v461) end

end
return R.None
end end
error("no matching clause for parse_pattern_multi") end)
v297["parse_pattern_multi"] = v332
v333 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v462 = R.patternArg(A,K,0,"ps")
local v463 = R.patternArg(A,K,1,"kind")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v462)
local v464 = R.call(v332,v462)
R.call(v319,v462,"in")
local v465 = R.call(v354,v462)
R.call(v319,v462,":")
local v466 = R.call(v329,v462)
if R.bin("==",v463,"efor") then
do return R.list("for",v464,v465,v466,true) end
end
do return R.list("for",v464,v465,v466,false) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v297["parse_for"] = v333
v334 = R.fn("parse_map_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","typ"},false,false) then
local v467 = R.patternArg(A,K,0,"ps")
local v468 = R.patternArg(A,K,1,"typ")

do
local v469 = R.list()
local v470 = R.list()
if (not R.call(v317,v467,"}")) then
while true do
if v372 then
break
end
local v471 = R.call(v311,v467)
local v472 = R.get(v471,R.num("0"))
local v473 = R.get(v471,R.num("1"))
if R.bin("==",v472,"atom") then
R.call(v316,v467)
local v474 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v473,R.num("2"),R.call(P["len"],v473))
R.call(P["push_back"],v469,R.list("atom",v474))
if R.call(v317,v467,":") then
R.call(P["push_back"],v470,R.call(v356,v467))
else
R.call(P["push_back"],v470,R.list("pvar",v474))
end
elseif R.bin("==",v472,"str") then
R.call(v316,v467)
R.call(P["push_back"],v469,R.list("str",v473))
R.call(v319,v467,":")
R.call(P["push_back"],v470,R.call(v356,v467))
elseif R.bin("==",v473,"[") then
R.call(v316,v467)
local v475 = R.call(v354,v467)
R.call(v319,v467,"]")
R.call(v319,v467,":")
R.call(P["push_back"],v469,v475)
R.call(P["push_back"],v470,R.call(v356,v467))
elseif R.bin("==",v472,"name") then
R.call(v316,v467)
R.call(P["push_back"],v469,R.list("atom",v473))
if R.call(v317,v467,":") then
R.call(P["push_back"],v470,R.call(v356,v467))
else
R.call(P["push_back"],v470,R.list("pvar",v473))
end
else
R.call(v309,R.bin("+","bad map pattern key ",v473))
break
end
if (not R.call(v317,v467,",")) then
R.call(v319,v467,"}")
break
end
end
end
do return R.list("pmap",v468,v469,v470) end

end
return R.None
end end
error("no matching clause for parse_map_pattern") end)
v297["parse_map_pattern"] = v334
v335 = R.fn("parse_pattern_inner",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v476 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("pwild") end
end
local v477 = R.call(v311,v476)
local v478 = R.get(v477,R.num("0"))
local v479 = R.get(v477,R.num("1"))
if R.bin("==",v479,"{") then
R.call(v316,v476)
do return R.call(v334,v476,"") end
end
if ((R.bin("==",v478,"name") and R.bin("==",R.call(v314,v476),"%")) and R.bin("==",R.get(R.call(v315,v476,R.num("2")),R.num("1")),"{")) then
R.call(v316,v476)
R.call(v316,v476)
R.call(v316,v476)
do return R.call(v334,v476,v479) end
end
if R.bin("==",v479,"_") then
R.call(v316,v476)
do return R.list("pwild") end
end
if R.bin("==",v478,"num") then
R.call(v316,v476)
do return R.list("plit",R.list("num",v479)) end
end
if R.bin("==",v479,"^") then
R.call(v316,v476)
local v480 = R.call(v312,v476)
R.call(v316,v476)
do return R.list("plit",R.list("var",v480)) end
end
if R.bin("==",v479,"$") then
R.call(v316,v476)
local v481 = R.call(v312,v476)
R.call(v316,v476)
do return R.list("plit",R.list("var",v481)) end
end
if ((R.bin("==",v478,"name") and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v479,R.num("1"),R.num("1")),"$")) and R.bin(">",R.call(P["len"],v479),R.num("1"))) then
R.call(v316,v476)
do return R.list("plit",R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v479,R.num("2"),R.call(P["len"],v479)))) end
end
if R.bin("==",v478,"str") then
R.call(v316,v476)
if ((R.bin("==",R.call(v312,v476),"<>") or R.bin("==",R.call(v312,v476),"+")) or R.bin("==",R.call(v312,v476),"..")) then
R.call(v316,v476)
do return R.list("pprefix",R.list("str",v479),R.call(v356,v476)) end
end
do return R.list("plit",R.list("str",v479)) end
end
if R.bin("==",v478,"atom") then
R.call(v316,v476)
local v482 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v479,R.num("2"),R.call(P["len"],v479))
if R.bin("==",R.call(v312,v476),"(") then
R.call(v316,v476)
local v483 = R.list()
if (not R.call(v317,v476,")")) then
while true do
if v372 then
break
end
R.call(P["push_back"],v483,R.call(v356,v476))
if (not R.call(v317,v476,",")) then
R.call(v319,v476,")")
break
end
end
end
do return R.list("ptag",v482,v483) end
end
do return R.list("plit",R.list("atom",v482)) end
end
if (R.bin("==",v479,"true") or R.bin("==",v479,"false")) then
R.call(v316,v476)
do return R.list("plit",R.list("bool",v479)) end
end
if R.bin("==",v479,"None") then
R.call(v316,v476)
do return R.list("plit",R.list("none")) end
end
if R.bin("==",v479,"[") then
R.call(v316,v476)
local v484 = R.list()
local v485 = R.list()
if (not R.call(v317,v476,"]")) then
while true do
if v372 then
break
end
R.call(P["push_back"],v484,R.call(v356,v476))
if R.call(v317,v476,"|") then
v485 = R.assign(v485,R.list(R.call(v356,v476)))
R.call(v319,v476,"]")
break
end
if (not R.call(v317,v476,",")) then
R.call(v319,v476,"]")
break
end
end
end
do return R.list("plist",v484,v485) end
end
if R.bin("==",v479,"(") then
R.call(v316,v476)
local v486 = R.list()
if (not R.call(v317,v476,")")) then
while true do
if v372 then
break
end
R.call(P["push_back"],v486,R.call(v356,v476))
if (not R.call(v317,v476,",")) then
R.call(v319,v476,")")
break
end
end
end
do return R.list("ptuple",v486) end
end
if R.bin("==",v478,"name") then
R.call(v316,v476)
if R.bin("==",R.call(v312,v476),"(") then
R.call(v316,v476)
local v487 = R.list()
if (not R.call(v317,v476,")")) then
while true do
if v372 then
break
end
R.call(P["push_back"],v487,R.call(v356,v476))
if (not R.call(v317,v476,",")) then
R.call(v319,v476,")")
break
end
end
end
do return R.list("ptag",v479,v487) end
end
do return R.list("pvar",v479) end
end
R.call(v309,R.bin("+","bad pattern token ",v479))
do return R.list("pwild") end

end
return R.None
end end
error("no matching clause for parse_pattern_inner") end)
v297["parse_pattern_inner"] = v335
v336 = R.fn("read_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","mode"},false,false) then
local v488 = R.patternArg(A,K,0,"ps")
local v489 = R.patternArg(A,K,1,"mode")

do
if v372 then
do return R.list() end
end
local v490 = R.list()
local v491 = R.num("0")
while true do
if v372 then
break
end
local v492 = R.call(v311,v488)
local v493 = R.get(v492,R.num("0"))
local v494 = R.get(v492,R.num("1"))
if (((R.bin("==",v493,"eof") or R.bin("==",v493,"nl")) or R.bin("==",v493,"indent")) or R.bin("==",v493,"dedent")) then
break
end
if R.bin("==",v491,R.num("0")) then
if (R.bin("==",v489,"param") and ((R.bin("==",v494,",") or R.bin("==",v494,")")) or R.bin("==",v494,"\\\\"))) then
break
end
if (R.bin("==",v489,"closure_param") and ((R.bin("==",v494,",") or R.bin("==",v494,"|")) or R.bin("==",v494,")"))) then
break
end
if (R.bin("==",v489,"return") and (R.bin("==",v494,"=") or R.bin("==",v494,"when"))) then
break
end
if (R.bin("==",v489,"decl") and (R.bin("==",v494,"=") or R.bin("==",v494,":="))) then
break
end
end
if ((R.bin("==",v494,"(") or R.bin("==",v494,"[")) or R.bin("==",v494,"{")) then
v491 = R.assign(v491,R.bin("+",v491,R.num("1")))
elseif ((R.bin("==",v494,")") or R.bin("==",v494,"]")) or R.bin("==",v494,"}")) then
v491 = R.assign(v491,R.bin("-",v491,R.num("1")))
end
R.call(P["push_back"],v490,v494)
R.call(v316,v488)
end
do return v490 end

end
return R.None
end end
error("no matching clause for read_annotation") end)
v297["read_annotation"] = v336
v337 = R.fn("parse_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","closing"},false,false) then
local v495 = R.patternArg(A,K,0,"ps")
local v496 = R.patternArg(A,K,1,"closing")

do
R.call(v319,v495,"(")
local v497 = R.list()
local v498 = R.list()
local v499 = R.list()
local v500 = R.list()
local v501 = R.num("0")
if (not R.call(v317,v495,")")) then
while true do
if v372 then
break
end
if (R.bin("==",R.call(v312,v495),"*") or R.bin("==",R.call(v312,v495),"**")) then
local v502 = R.call(v312,v495)
R.call(v316,v495)
local v503 = R.call(v356,v495)
if R.call(v317,v495,":") then
v503 = R.assign(v503,R.list("pann",v503,R.call(v336,v495,"param")))
end
if R.bin("==",v502,"**") then
v500 = R.assign(v500,v503)
else
v499 = R.assign(v499,v503)
end
else
R.call(P["push_back"],v497,R.call(v356,v495))
R.call(P["push_back"],v498,R.list())
if R.call(v317,v495,":") then
local v504 = R.call(v336,v495,"param")
local v505 = v501
while R.bin("<",v505,R.call(P["len"],v497)) do
R.set(v497,v505,R.list("pann",R.get(v497,v505),v504))
v505 = R.assign(v505,R.bin("+",v505,R.num("1")))
end
v501 = R.assign(v501,R.call(P["len"],v497))
end
if R.call(v317,v495,"\\\\") then
R.set(v498,R.bin("-",R.call(P["len"],v498),R.num("1")),R.list(R.call(v354,v495)))
end
end
if (not R.call(v317,v495,",")) then
R.call(v319,v495,v496)
break
end
end
end
do return R.list(v497,v498,v499,v500) end

end
return R.None
end end
error("no matching clause for parse_params") end)
v297["parse_params"] = v337
v338 = R.fn("parse_closure_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v506 = R.patternArg(A,K,0,"ps")

do
local v507 = R.list()
local v508 = R.list()
local v509 = R.list()
if R.bin("==",R.call(v312,v506),"|") then
R.call(v316,v506)
do return R.list(v507,v508,v509) end
end
while true do
if v372 then
break
end
if (R.bin("==",R.call(v312,v506),"*") or R.bin("==",R.call(v312,v506),"**")) then
local v510 = R.call(v312,v506)
R.call(v316,v506)
local v511 = R.call(v356,v506)
if R.bin("==",v510,"**") then
v509 = R.assign(v509,v511)
else
v508 = R.assign(v508,v511)
end
else
local v512 = R.call(v356,v506)
if R.call(v317,v506,":") then
v512 = R.assign(v512,R.list("pann",v512,R.call(v336,v506,"closure_param")))
end
R.call(P["push_back"],v507,v512)
end
if (not R.call(v317,v506,",")) then
R.call(v319,v506,"|")
break
end
end
do return R.list(v507,v508,v509) end

end
return R.None
end end
error("no matching clause for parse_closure_params") end)
v297["parse_closure_params"] = v338
v339 = R.fn("parse_clause_generics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v513 = R.patternArg(A,K,0,"ps")

do
local v514 = R.list()
while R.bin("==",R.call(v312,v513),"'") do
R.call(v316,v513)
local v515 = R.call(v312,v513)
R.call(v316,v513)
R.call(P["push_back"],v514,R.bin("+","'",v515))
end
do return v514 end

end
return R.None
end end
error("no matching clause for parse_clause_generics") end)
v297["parse_clause_generics"] = v339
v340 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","decorators","doc"},false,false) then
local v516 = R.patternArg(A,K,0,"ps")
local v517 = R.patternArg(A,K,1,"decorators")
local v518 = R.patternArg(A,K,2,"doc")

do
local v519 = R.call(v312,v516)
R.call(v316,v516)
local v520 = R.call(v312,v516)
R.call(v316,v516)
local v521 = R.list()
while true do
if v372 then
break
end
local v522 = R.call(v311,v516)
local v523 = R.call(v339,v516)
if R.bin("!=",R.call(v312,v516),"(") then
R.call(v309,"expected function parameters")
break
end
local v524 = R.call(v337,v516,")")
local v525 = R.get(v524,R.num("0"))
local v526 = R.get(v524,R.num("1"))
local v527 = R.get(v524,R.num("2"))
local v528 = R.get(v524,R.num("3"))
local v529 = R.list()
local v530 = R.list()
if R.call(v317,v516,":") then
if R.bin("==",R.call(v312,v516),"<") then
v530 = R.assign(v530,R.call(v349,v516))
if (R.bin("!=",R.call(v312,v516),"=") and R.bin("!=",R.call(v312,v516),"when")) then
v529 = R.assign(v529,R.call(v336,v516,"return"))
end
else
v529 = R.assign(v529,R.call(v336,v516,"return"))
end
end
local v531 = R.list()
if R.call(v317,v516,"when") then
v531 = R.assign(v531,R.list(R.call(v354,v516)))
end
R.call(v319,v516,"=")
local v532 = R.call(v329,v516)
local v533 = R.list(v525,v526,v531,v532,v529,v523,v527,v528,v530)
R.call(v300,v533,v522)
R.call(P["push_back"],v521,v533)
if (((R.bin("==",R.call(v312,v516),"fun") or R.bin("==",R.call(v312,v516),"op")) and R.bin("==",R.call(v312,v516),v519)) and R.bin("==",R.call(v314,v516),v520)) then
R.call(v316,v516)
R.call(v316,v516)
else
break
end
end
do return R.list(v519,v520,v521,v517,v518) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v297["parse_function"] = v340
v341 = R.fn("parse_typedef",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v534 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v534)
local v535 = R.call(v312,v534)
R.call(v316,v534)
local v536 = R.list()
while R.bin("==",R.call(v312,v534),"'") do
R.call(v316,v534)
R.call(P["push_back"],v536,R.bin("+","'",R.call(v312,v534)))
R.call(v316,v534)
end
R.call(v319,v534,"=")
local v537 = R.call(v336,v534,"typedef")
R.call(v321,v534)
do return R.list("typedef",v535,v536,v537) end

end
return R.None
end end
error("no matching clause for parse_typedef") end)
v297["parse_typedef"] = v341
v342 = R.fn("parse_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v538 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v538)
local v539 = R.list(R.list("name",R.call(v312,v538)))
R.call(v316,v538)
while true do
if v372 then
break
end
if R.bin("==",R.call(v312,v538),"...") then
R.call(v316,v538)
R.call(P["push_back"],v539,R.list("all"))
break
end
if (not R.call(v317,v538,".")) then
break
end
if R.bin("==",R.call(v312,v538),"...") then
R.call(v316,v538)
R.call(P["push_back"],v539,R.list("all"))
break
end
if R.call(v317,v538,"{") then
local v540 = R.list()
if (not R.call(v317,v538,"}")) then
while true do
if v372 then
break
end
R.call(P["push_back"],v540,R.call(v312,v538))
R.call(v316,v538)
if (not R.call(v317,v538,",")) then
R.call(v319,v538,"}")
break
end
end
end
R.call(P["push_back"],v539,R.list("group",v540))
break
end
R.call(P["push_back"],v539,R.list("name",R.call(v312,v538)))
R.call(v316,v538)
end
R.call(v321,v538)
do return R.list("use",v539) end

end
return R.None
end end
error("no matching clause for parse_use") end)
v297["parse_use"] = v342
v343 = R.fn("parse_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v541 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v541)
local v542 = R.call(v312,v541)
R.call(v316,v541)
R.call(v319,v541,":")
local v543 = R.call(v329,v541)
do return R.list("mod",v542,v543) end

end
return R.None
end end
error("no matching clause for parse_mod") end)
v297["parse_mod"] = v343
v344 = R.fn("label_active",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","name"},false,false) then
local v544 = R.patternArg(A,K,0,"ps")
local v545 = R.patternArg(A,K,1,"name")

do
if R.bin("<",R.call(P["len"],v544),R.num("4")) then
do return false end
end
for v546 in R.iter(R.get(v544,R.num("3"))) do
if true then
local v547 = v546

if R.bin("==",v547,v545) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_active") end)
v297["label_active"] = v344
v345 = R.fn("scan_top_assign",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","want"},false,false) then
local v548 = R.patternArg(A,K,0,"ps")
local v549 = R.patternArg(A,K,1,"want")

do
local v550 = R.get(v548,R.num("0"))
local v551 = R.get(v548,R.num("1"))
local v552 = R.num("0")
while R.bin("<",v551,R.call(P["len"],v550)) do
local v553 = R.get(v550,v551)
local v554 = R.get(v553,R.num("0"))
local v555 = R.get(v553,R.num("1"))
if (((R.bin("==",v554,"nl") or R.bin("==",v554,"eof")) or R.bin("==",v554,"indent")) or R.bin("==",v554,"dedent")) then
do return false end
end
if (R.bin("==",v552,R.num("0")) and R.bin("==",v555,v549)) then
do return true end
end
if ((R.bin("==",v555,"(") or R.bin("==",v555,"[")) or R.bin("==",v555,"{")) then
v552 = R.assign(v552,R.bin("+",v552,R.num("1")))
elseif ((R.bin("==",v555,")") or R.bin("==",v555,"]")) or R.bin("==",v555,"}")) then
v552 = R.assign(v552,R.bin("-",v552,R.num("1")))
end
v551 = R.assign(v551,R.bin("+",v551,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_top_assign") end)
v297["scan_top_assign"] = v345
v346 = R.fn("parse_arg_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v556 = R.patternArg(A,K,0,"ps")

do
local v557 = R.list()
if v372 then
do return v557 end
end
if R.call(v317,v556,")") then
do return v557 end
end
while true do
if v372 then
break
end
if R.call(v317,v556,"*") then
R.call(P["push_back"],v557,R.list("spread",R.call(v354,v556)))
elseif R.call(v317,v556,"**") then
R.call(P["push_back"],v557,R.list("kwspread",R.call(v354,v556)))
elseif (R.bin("==",R.call(v313,v556),"name") and R.bin("==",R.call(v314,v556),"=")) then
local v558 = R.call(v312,v556)
R.call(v316,v556)
R.call(v316,v556)
R.call(P["push_back"],v557,R.list("named",v558,R.call(v354,v556)))
else
R.call(P["push_back"],v557,R.call(v354,v556))
end
if R.call(v317,v556,",") then
if R.call(v317,v556,")") then
break
end
else
R.call(v319,v556,")")
break
end
end
do return v557 end

end
return R.None
end end
error("no matching clause for parse_arg_list") end)
v297["parse_arg_list"] = v346
v347 = R.fn("parse_decorator_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v559 = R.patternArg(A,K,0,"ps")

do
local v560 = R.call(v311,v559)
R.call(v316,v559)
local v561 = R.list("var",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v560,R.num("1")),R.num("2"),R.call(P["len"],R.get(v560,R.num("1")))))
if R.bin("==",R.call(v312,v559),"(") then
R.call(v316,v559)
v561 = R.assign(v561,R.list("call",v561,R.call(v346,v559)))
end
do return v561 end

end
return R.None
end end
error("no matching clause for parse_decorator_expr") end)
v297["parse_decorator_expr"] = v347
v348 = R.fn("scan_send",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v562 = R.patternArg(A,K,0,"ps")

do
local v563 = R.get(v562,R.num("0"))
local v564 = R.get(v562,R.num("1"))
local v565 = R.num("0")
local v566 = true
while R.bin("<",v564,R.call(P["len"],v563)) do
local v567 = R.get(v563,v564)
local v568 = R.get(v567,R.num("0"))
local v569 = R.get(v567,R.num("1"))
if (((R.bin("==",v568,"nl") or R.bin("==",v568,"eof")) or R.bin("==",v568,"indent")) or R.bin("==",v568,"dedent")) then
do return false end
end
if R.bin("==",v565,R.num("0")) then
if (R.bin("==",v569,":=") or R.bin("==",v569,"=")) then
do return false end
end
if R.bin("==",v569,"<-") then
if v566 then
do return false end
end
local v570 = R.get(R.get(v563,R.bin("-",v564,R.num("1"))),R.num("1"))
if ((R.bin("!=",R.call(v326,v570),R.num("0")) or R.bin("==",v570,"not")) or R.bin("==",v570,"!")) then
do local unused = R["None"] end
else
do return true end
end
end
end
if ((R.bin("==",v569,"(") or R.bin("==",v569,"[")) or R.bin("==",v569,"{")) then
v565 = R.assign(v565,R.bin("+",v565,R.num("1")))
elseif ((R.bin("==",v569,")") or R.bin("==",v569,"]")) or R.bin("==",v569,"}")) then
v565 = R.assign(v565,R.bin("-",v565,R.num("1")))
end
v566 = R.assign(v566,false)
v564 = R.assign(v564,R.bin("+",v564,R.num("1")))
end
do return false end

end
return R.None
end end
error("no matching clause for scan_send") end)
v297["scan_send"] = v348
v349 = R.fn("read_effect_row",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v571 = R.patternArg(A,K,0,"ps")

do
local v572 = R.list()
if (not R.call(v317,v571,"<")) then
R.call(v309,"expected < to start effect annotation")
do return v572 end
end
while (not v372) do
local v573 = R.call(v311,v571)
if (((R.bin("==",R.get(v573,R.num("0")),"eof") or R.bin("==",R.get(v573,R.num("0")),"nl")) or R.bin("==",R.get(v573,R.num("0")),"indent")) or R.bin("==",R.get(v573,R.num("0")),"dedent")) then
R.call(v309,"unterminated effect annotation")
break
end
if R.call(v317,v571,">") then
break
end
if ((((R.bin("!=",R.call(v312,v571),",") and R.bin("!=",R.call(v312,v571),"|")) and R.bin("!=",R.get(v573,R.num("0")),"name")) and R.bin("!=",R.get(v573,R.num("0")),"type_var")) and (not (R.bin(">",R.call(P["len"],R.get(v573,R.num("1"))),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v573,R.num("1")),R.num("1"),R.num("1")),"'")))) then
R.call(v309,R.bin("+","unexpected token in effect annotation: ",R.get(v573,R.num("1"))))
break
end
R.call(P["push_back"],v572,R.call(v312,v571))
R.call(v316,v571)
end
do return v572 end

end
return R.None
end end
error("no matching clause for read_effect_row") end)
v297["read_effect_row"] = v349
v350 = R.fn("parse_effect",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v574 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v574)
if R.bin("!=",R.call(v313,v574),"name") then
R.call(v309,"expected effect name")
do return R.list("error") end
end
local v575 = R.call(v312,v574)
if ((R.bin("==",R.call(P["len"],v575),R.num("0")) or R.bin("<",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v575,R.num("1")),R.num("65"))) or R.bin(">",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v575,R.num("1")),R.num("90"))) then
R.call(v309,R.bin("+","expected uppercase effect name, got ",v575))
end
R.call(v316,v574)
R.call(v319,v574,":")
R.call(v320,v574,"nl")
R.call(v320,v574,"indent")
local v576 = R.list()
while (((not v372) and R.bin("!=",R.call(v313,v574),"dedent")) and R.bin("!=",R.call(v313,v574),"eof")) do
if (R.bin("==",R.call(v313,v574),"nl") or R.bin("==",R.call(v313,v574),"doc")) then
R.call(v316,v574)
else
if R.bin("!=",R.call(v313,v574),"name") then
R.call(v309,"expected operation name")
break
end
local v577 = R.call(v311,v574)
local v578 = R.call(v312,v574)
R.call(v316,v574)
if R.bin("!=",R.call(v312,v574),"(") then
R.call(v309,"expected ( after operation name")
break
end
local v579 = R.call(v337,v574,")")
for v580 in R.iter(R.get(v579,R.num("1"))) do
if true then
local v581 = v580

if R.bin(">",R.call(P["len"],v581),R.num("0")) then
R.call(v309,"effect operations do not support default arguments")
end
end end
if (R.bin(">",R.call(P["len"],R.get(v579,R.num("2"))),R.num("0")) or R.bin(">",R.call(P["len"],R.get(v579,R.num("3"))),R.num("0"))) then
R.call(v309,"effect operations do not support *args or **kwargs")
end
local v582 = R.list()
if R.call(v317,v574,":") then
v582 = R.assign(v582,R.call(v336,v574,"return"))
end
R.call(v321,v574)
local v583 = R.list(v578,R.get(v579,R.num("0")),v582)
R.call(v300,v583,v577)
R.call(P["push_back"],v576,v583)
end
end
R.call(v320,v574,"dedent")
do return R.list("effect",v575,v576) end

end
return R.None
end end
error("no matching clause for parse_effect") end)
v297["parse_effect"] = v350
v351 = R.fn("parse_handle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v584 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v584)
if R.bin("!=",R.call(v313,v584),"name") then
R.call(v309,"expected effect name after handle")
do return R.list("error") end
end
local v585 = R.call(v312,v584)
R.call(v316,v584)
R.call(v319,v584,":")
R.call(v320,v584,"nl")
R.call(v320,v584,"indent")
local v586 = R.list()
while (((not v372) and R.bin("!=",R.call(v313,v584),"dedent")) and R.bin("!=",R.call(v313,v584),"eof")) do
if (R.bin("==",R.call(v313,v584),"nl") or R.bin("==",R.call(v313,v584),"doc")) then
R.call(v316,v584)
else
if R.bin("!=",R.call(v313,v584),"name") then
R.call(v309,"expected operation name in handler")
break
end
local v587 = R.call(v311,v584)
local v588 = R.call(v312,v584)
R.call(v316,v584)
if R.bin("!=",R.call(v312,v584),"(") then
R.call(v309,"expected ( after handler operation")
break
end
local v589 = R.call(v337,v584,")")
for v590 in R.iter(R.get(v589,R.num("1"))) do
if true then
local v591 = v590

if R.bin(">",R.call(P["len"],v591),R.num("0")) then
R.call(v309,"handler clauses do not support default arguments")
end
end end
if (R.bin(">",R.call(P["len"],R.get(v589,R.num("2"))),R.num("0")) or R.bin(">",R.call(P["len"],R.get(v589,R.num("3"))),R.num("0"))) then
R.call(v309,"handler clauses do not support *args or **kwargs")
end
local v592 = R.get(v589,R.num("0"))
local v593 = R.list()
if R.call(v317,v584,"when") then
v593 = R.assign(v593,R.list(R.call(v354,v584)))
end
R.call(v319,v584,"=>")
local v594 = R.list()
if R.bin("==",R.call(v313,v584),"nl") then
v594 = R.assign(v594,R.call(v329,v584))
else
local v595 = R.call(v354,v584)
R.call(v321,v584)
v594 = R.assign(v594,R.list(R.list("expr",v595)))
end
local v596 = R.list(v588,v592,v593,v594)
R.call(v300,v596,v587)
R.call(P["push_back"],v586,v596)
end
end
R.call(v320,v584,"dedent")
if R.bin("==",R.call(P["len"],v586),R.num("0")) then
R.call(v309,"effect handler needs at least one operation clause")
end
R.call(v319,v584,"do")
R.call(v319,v584,":")
local v597 = R.list()
if R.bin("==",R.call(v313,v584),"nl") then
v597 = R.assign(v597,R.call(v329,v584))
R.set(v584,R.num("2"),true)
else
local v598 = R.call(v354,v584)
v597 = R.assign(v597,R.list(R.list("expr",v598)))
end
do return R.list("handle",v585,v586,v597) end

end
return R.None
end end
error("no matching clause for parse_handle") end)
v297["parse_handle"] = v351
v352 = R.fn("parse_actor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v599 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
R.call(v316,v599)
if R.bin("!=",R.call(v313,v599),"name") then
R.call(v309,"expected actor name")
do return R.list("error") end
end
local v600 = R.call(v312,v599)
if ((R.bin("==",R.call(P["len"],v600),R.num("0")) or R.bin("<",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v600,R.num("1")),R.num("65"))) or R.bin(">",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v600,R.num("1")),R.num("90"))) then
R.call(v309,R.bin("+","expected uppercase actor name, got ",v600))
end
R.call(v316,v599)
local v601 = R.list()
if R.bin("==",R.call(v312,v599),"(") then
local v602 = R.call(v337,v599,")")
v601 = R.assign(v601,R.get(v602,R.num("0")))
for v603 in R.iter(R.get(v602,R.num("1"))) do
if true then
local v604 = v603

if R.bin(">",R.call(P["len"],v604),R.num("0")) then
R.call(v309,"actor parameters do not support default values")
end
end end
if (R.bin(">",R.call(P["len"],R.get(v602,R.num("2"))),R.num("0")) or R.bin(">",R.call(P["len"],R.get(v602,R.num("3"))),R.num("0"))) then
R.call(v309,"actor parameters do not support *args or **kwargs")
end
end
R.call(v319,v599,":")
R.call(v320,v599,"nl")
R.call(v320,v599,"indent")
local v605 = R.list()
local v606 = R.list()
local v607 = false
while (((not v372) and R.bin("!=",R.call(v313,v599),"dedent")) and R.bin("!=",R.call(v313,v599),"eof")) do
if (R.bin("==",R.call(v313,v599),"nl") or R.bin("==",R.call(v313,v599),"doc")) then
R.call(v316,v599)
elseif R.bin("==",R.call(v312,v599),"state") then
if v607 then
R.call(v309,"actor state fields must be declared before on handlers")
break
end
local v608 = R.call(v311,v599)
R.call(v316,v599)
if R.bin("!=",R.call(v313,v599),"name") then
R.call(v309,"expected state name")
break
end
local v609 = R.call(v312,v599)
R.call(v316,v599)
local v610 = R.list()
if R.call(v317,v599,":") then
v610 = R.assign(v610,R.call(v336,v599,"decl"))
end
if ((not R.call(v317,v599,"=")) and (not R.call(v317,v599,":="))) then
R.call(v319,v599,"=")
end
local v611 = R.call(v354,v599)
R.call(v321,v599)
local v612 = R.list(v609,v610,v611)
R.call(v300,v612,v608)
R.call(P["push_back"],v605,v612)
elseif R.bin("==",R.call(v312,v599),"on") then
v607 = R.assign(v607,true)
local v613 = R.call(v311,v599)
R.call(v316,v599)
local v614 = R.call(v332,v599)
local v615 = R.list()
if R.call(v317,v599,"when") then
v615 = R.assign(v615,R.list(R.call(v354,v599)))
end
R.call(v319,v599,":")
local v616 = R.call(v329,v599)
local v617 = R.list(v614,v615,v616)
R.call(v300,v617,v613)
R.call(P["push_back"],v606,v617)
else
R.call(v309,R.bin("+","expected state or on in actor body, got ",R.call(v318,v599)))
break
end
end
R.call(v320,v599,"dedent")
do return R.list("actor",v600,v601,v605,v606) end

end
return R.None
end end
error("no matching clause for parse_actor") end)
v297["parse_actor"] = v352
v353 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v618 = R.patternArg(A,K,0,"ps")

do
local v619 = R.call(v311,v618)
local v620 = R.call(v357,v618)
R.call(v300,v620,v619)
do return v620 end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v297["parse_statement"] = v353
v354 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v621 = R.patternArg(A,K,0,"ps")

do
local v622 = R.call(v311,v621)
local v623 = R.call(v358,v621)
R.call(v300,v623,v622)
do return v623 end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v297["parse_expr"] = v354
v355 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v624 = R.patternArg(A,K,0,"ps")

do
local v625 = R.call(v311,v624)
local v626 = R.call(v368,v624)
R.call(v300,v626,v625)
do return v626 end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v297["parse_primary"] = v355
v356 = R.fn("parse_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v627 = R.patternArg(A,K,0,"ps")

do
local v628 = R.call(v311,v627)
local v629 = R.call(v335,v627)
R.call(v300,v629,v628)
do return v629 end

end
return R.None
end end
error("no matching clause for parse_pattern") end)
v297["parse_pattern"] = v356
v357 = R.fn("parse_statement_inner",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v630 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("error") end
end
local v631 = R.call(v311,v630)
local v632 = R.get(v631,R.num("1"))
local v633 = R.call(v323,v630)
local v634 = R.list()
if ((R.bin("==",R.get(v631,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v632),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v632,R.num("1"),R.num("1")),"@")) then
while ((R.bin("==",R.call(v313,v630),"atom") and R.bin(">",R.call(P["len"],R.call(v312,v630)),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.call(v312,v630),R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v634,R.call(v347,v630))
if R.call(v317,v630,";") then
do local unused = R["None"] end
end
while R.bin("==",R.call(v313,v630),"nl") do
R.call(v316,v630)
end
end
if (R.bin("==",R.call(v312,v630),"fun") or R.bin("==",R.call(v312,v630),"op")) then
do return R.call(v340,v630,v634,v633) end
end
if (R.bin("==",R.call(v313,v630),"name") and R.bin("==",R.call(v314,v630),":=")) then
local v635 = R.call(v312,v630)
R.call(v316,v630)
R.call(v316,v630)
local v636 = R.call(v354,v630)
R.call(v321,v630)
do return R.list("decl",v635,R.list("decorate",v634,v636)) end
end
R.call(v309,"expected function or declaration after decorator")
end
if R.bin("==",v632,"use") then
do return R.call(v342,v630) end
end
if R.bin("==",v632,"typedef") then
do return R.call(v341,v630) end
end
if (R.bin("==",v632,"actor") and R.bin("==",R.get(R.call(v315,v630,R.num("1")),R.num("0")),"name")) then
do return R.call(v352,v630) end
end
if (R.bin("==",v632,"effect") and R.bin("==",R.get(R.call(v315,v630,R.num("1")),R.num("0")),"name")) then
do return R.call(v350,v630) end
end
if (R.bin("==",v632,"select") and R.bin("==",R.call(v314,v630),":")) then
R.call(v309,"`select` channel syntax was removed; use actors and message patterns")
do return R.list("error") end
end
if R.bin("==",v632,"mod") then
do return R.call(v343,v630) end
end
if (R.bin("==",v632,"fun") or R.bin("==",v632,"op")) then
do return R.call(v340,v630,v634,v633) end
end
if R.bin("==",v632,"yield") then
R.call(v316,v630)
if R.bin("==",R.call(v313,v630),"nl") then
R.call(v320,v630,"nl")
do return R.list("yield",R.list("none")) end
end
local v637 = R.call(v354,v630)
R.call(v321,v630)
do return R.list("yield",v637) end
end
if (((R.bin("==",v632,"go") and R.bin("!=",R.call(v314,v630),":=")) and R.bin("!=",R.call(v314,v630),"=")) and R.bin("!=",R.call(v314,v630),":")) then
R.call(v309,"`go` goroutine syntax was removed; use actors and spawn")
do return R.list("error") end
end
if (((R.bin("==",R.get(v631,R.num("0")),"name") or R.bin("==",v632,"block")) and R.bin("==",R.call(v314,v630),":")) and R.bin("==",R.get(R.call(v315,v630,R.num("2")),R.num("0")),"nl")) then
local v638 = v632
R.call(v316,v630)
R.call(v316,v630)
if R.bin("<",R.call(P["len"],v630),R.num("4")) then
R.call(P["push_back"],v630,R.list())
end
R.call(P["push_back"],R.get(v630,R.num("3")),v638)
local v639 = R.call(v329,v630)
R.call(P["remove"],R.get(v630,R.num("3")),R.bin("-",R.call(P["len"],R.get(v630,R.num("3"))),R.num("1")))
do return R.list("labeled",v638,v639) end
end
if R.bin("==",v632,"if") then
do return R.call(v330,v630) end
end
if R.bin("==",v632,"while") then
do return R.call(v331,v630) end
end
if (R.bin("==",v632,"for") or R.bin("==",v632,"efor")) then
do return R.call(v333,v630,v632) end
end
if R.bin("==",v632,"return") then
R.call(v316,v630)
if R.bin("==",R.call(v313,v630),"nl") then
R.call(v320,v630,"nl")
do return R.list("return",R.list("none")) end
end
local v640 = R.call(v354,v630)
R.call(v321,v630)
do return R.list("return",v640) end
end
if R.bin("==",v632,"break") then
R.call(v316,v630)
if R.bin("==",R.call(v313,v630),"nl") then
R.call(v320,v630,"nl")
do return R.list("break") end
end
local v641 = R.call(v311,v630)
if ((R.bin("==",R.get(v641,R.num("0")),"name") and R.bin("==",R.get(R.call(v315,v630,R.num("1")),R.num("0")),"nl")) and R.call(v344,v630,R.get(v641,R.num("1")))) then
R.call(v316,v630)
R.call(v321,v630)
do return R.list("break_label",R.get(v641,R.num("1"))) end
end
local v642 = R.call(v354,v630)
R.call(v321,v630)
do return R.list("break_value",v642) end
end
if (R.bin("==",R.get(v631,R.num("0")),"name") and R.bin("==",R.call(v314,v630),":=")) then
R.call(v316,v630)
R.call(v316,v630)
local v643 = R.call(v354,v630)
R.call(v321,v630)
do return R.list("decl",v632,v643) end
end
if R.call(v348,v630) then
local v644 = R.call(v354,v630)
R.call(v319,v630,"<-")
local v645 = R.call(v354,v630)
R.call(v321,v630)
do return R.list("send",v644,v645) end
end
if (R.bin("==",R.get(v631,R.num("0")),"name") and R.bin("==",R.call(v314,v630),":")) then
R.call(v316,v630)
R.call(v316,v630)
local v646 = R.call(v336,v630,"decl")
if R.bin("==",R.call(P["len"],v646),R.num("0")) then
R.call(v309,"empty type annotation")
end
if ((not R.call(v317,v630,"=")) and (not R.call(v317,v630,":="))) then
R.call(v309,"expected = after type annotation")
end
local v647 = R.call(v354,v630)
if ((R.bin(">",R.call(P["len"],v646),R.num("0")) and R.bin("==",R.get(v647,R.num("0")),"maplit")) and R.bin("==",R.get(v647,R.num("1")),"")) then
R.set(v647,R.num("1"),R.get(v646,R.num("0")))
end
R.call(v321,v630)
do return R.list("decl_typed",v632,v646,v647) end
end
if R.call(v345,v630,":=") then
local v648 = R.call(v332,v630)
R.call(v319,v630,":=")
local v649 = R.call(v354,v630)
R.call(v321,v630)
do return R.list("destructure",v648,v649) end
end
local v650 = R.call(v354,v630)
if R.bin("==",R.call(v312,v630),"=") then
R.call(v316,v630)
local v651 = R.call(v354,v630)
R.call(v321,v630)
do return R.list("assign",v650,v651) end
end
R.call(v321,v630)
do return R.list("expr",v650) end

end
return R.None
end end
error("no matching clause for parse_statement_inner") end)
v297["parse_statement_inner"] = v357
v358 = R.fn("parse_expr_inner",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v652 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("none") end
end
do return R.call(v359,v652,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr_inner") end)
v297["parse_expr_inner"] = v358
v359 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v653 = R.patternArg(A,K,0,"ps")
local v654 = R.patternArg(A,K,1,"minp")

do
local v655 = R.call(v360,v653)
while true do
if v372 then
break
end
local v656 = R.call(v312,v653)
local v657 = R.call(v326,v656)
if (R.bin("==",v657,R.num("0")) or R.bin("<",v657,v654)) then
break
end
R.call(v316,v653)
local v658 = R.call(v359,v653,R.bin("+",v657,R.num("1")))
v655 = R.assign(v655,R.list("binary",v656,v655,v658))
end
do return v655 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v297["parse_binary"] = v359
v360 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v659 = R.patternArg(A,K,0,"ps")

do
local v660 = R.call(v312,v659)
if ((R.bin("==",v660,"-") or R.bin("==",v660,"not")) or R.bin("==",v660,"!")) then
R.call(v316,v659)
do return R.list("unary",v660,R.call(v360,v659)) end
end
if R.bin("==",v660,"<-") then
R.call(v309,"channel receive syntax `<-ch` was removed; use actor ask or message handlers")
do return R.list("none") end
end
do return R.call(v361,v659) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v297["parse_unary"] = v360
v361 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v661 = R.patternArg(A,K,0,"ps")

do
local v662 = R.call(v355,v661)
while true do
if v372 then
break
end
if R.bin("==",R.call(v312,v661),"(") then
R.call(v316,v661)
local v663 = R.call(v346,v661)
v662 = R.assign(v662,R.list("call",v662,v663))
elseif R.bin("==",R.call(v312,v661),".") then
R.call(v316,v661)
local v664 = R.call(v312,v661)
R.call(v316,v661)
v662 = R.assign(v662,R.list("field",v662,v664))
elseif R.bin("==",R.call(v312,v661),"[") then
R.call(v316,v661)
local v665 = R.call(v354,v661)
R.call(v319,v661,"]")
v662 = R.assign(v662,R.list("index",v662,v665))
elseif R.bin("==",R.call(v312,v661),"?") then
R.call(v316,v661)
v662 = R.assign(v662,R.list("propagate",v662))
else
break
end
end
do return v662 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v297["parse_postfix"] = v361
v362 = R.fn("parse_map_entries",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","map_keys","vals"},false,false) then
local v666 = R.patternArg(A,K,0,"ps")
local v667 = R.patternArg(A,K,1,"map_keys")
local v668 = R.patternArg(A,K,2,"vals")

do
while ((not v372) and (not R.call(v317,v666,"}"))) do
local v669 = R.call(v311,v666)
local v670 = R.get(v669,R.num("0"))
local v671 = R.get(v669,R.num("1"))
if R.bin("==",v670,"atom") then
R.call(v316,v666)
local v672 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v671,R.num("2"),R.call(P["len"],v671))
R.call(P["push_back"],v667,R.list("atom",v672))
if R.call(v317,v666,":") then
R.call(P["push_back"],v668,R.call(v354,v666))
else
R.call(P["push_back"],v668,R.list("var",v672))
end
elseif R.bin("==",v670,"str") then
R.call(v316,v666)
R.call(P["push_back"],v667,R.list("str",v671))
R.call(v319,v666,":")
R.call(P["push_back"],v668,R.call(v354,v666))
elseif R.bin("==",v671,"[") then
R.call(v316,v666)
local v673 = R.call(v354,v666)
R.call(v319,v666,"]")
R.call(v319,v666,":")
R.call(P["push_back"],v667,v673)
R.call(P["push_back"],v668,R.call(v354,v666))
elseif R.bin("==",v670,"name") then
R.call(v316,v666)
R.call(P["push_back"],v667,R.list("atom",v671))
R.call(v319,v666,":")
R.call(P["push_back"],v668,R.call(v354,v666))
else
R.call(v309,R.bin("+","bad map key ",v671))
break
end
if (not R.call(v317,v666,",")) then
R.call(v319,v666,"}")
break
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_map_entries") end)
v297["parse_map_entries"] = v362
v363 = R.fn("parse_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v674 = R.patternArg(A,K,0,"ps")

do
if R.bin("==",R.call(v313,v674),"nl") then
do return R.list(R.call(v329,v674),true) end
end
local v675 = R.call(v354,v674)
do return R.list(R.list(R.list("expr",v675)),false) end

end
return R.None
end end
error("no matching clause for parse_branch_body") end)
v297["parse_branch_body"] = v363
v364 = R.fn("parse_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v676 = R.patternArg(A,K,0,"ps")

do
R.call(v316,v676)
local v677 = R.list()
local v678 = R.call(v354,v676)
R.call(v319,v676,":")
local v679 = R.call(v363,v676)
R.call(P["push_back"],v677,R.list(v678,R.get(v679,R.num("0"))))
local v680 = R.get(v679,R.num("1"))
while R.bin("==",R.call(v312,v676),"elif") do
R.call(v316,v676)
local v681 = R.call(v354,v676)
R.call(v319,v676,":")
local v682 = R.call(v363,v676)
R.call(P["push_back"],v677,R.list(v681,R.get(v682,R.num("0"))))
v680 = R.assign(v680,R.get(v682,R.num("1")))
end
local v683 = R.list()
if R.bin("==",R.call(v312,v676),"else") then
R.call(v316,v676)
R.call(v319,v676,":")
local v684 = R.call(v363,v676)
v683 = R.assign(v683,R.get(v684,R.num("0")))
v680 = R.assign(v680,R.get(v684,R.num("1")))
end
if v680 then
R.set(v676,R.num("2"),true)
end
do return R.list("ifexpr",v677,v683) end

end
return R.None
end end
error("no matching clause for parse_if_expr") end)
v297["parse_if_expr"] = v364
v365 = R.fn("parse_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v685 = R.patternArg(A,K,0,"ps")

do
R.call(v316,v685)
local v686 = R.list(R.call(v354,v685))
while R.call(v317,v685,",") do
R.call(P["push_back"],v686,R.call(v354,v685))
end
R.call(v319,v685,":")
R.call(v320,v685,"nl")
R.call(v320,v685,"indent")
local v687 = R.list()
while (((not v372) and R.bin("!=",R.call(v313,v685),"dedent")) and R.bin("!=",R.call(v313,v685),"eof")) do
if R.bin("==",R.call(v313,v685),"nl") then
R.call(v316,v685)
else
local v688 = R.call(v332,v685)
local v689 = R.list()
if R.call(v317,v685,"when") then
v689 = R.assign(v689,R.list(R.call(v354,v685)))
end
R.call(v319,v685,"=>")
local v690 = R.list()
if R.bin("==",R.call(v313,v685),"nl") then
v690 = R.assign(v690,R.call(v329,v685))
elseif (R.bin("==",R.call(v312,v685),"_") and (R.bin("==",R.call(v314,v685),"") or R.bin("==",R.call(v314,v685),"\n"))) then
R.call(v316,v685)
R.call(v320,v685,"nl")
else
local v691 = R.call(v354,v685)
v690 = R.assign(v690,R.list(R.list("expr",v691)))
R.call(v321,v685)
end
R.call(P["push_back"],v687,R.list(v688,v689,v690))
end
end
R.call(v320,v685,"dedent")
R.set(v685,R.num("2"),true)
do return R.list("matchexpr",v686,v687) end

end
return R.None
end end
error("no matching clause for parse_match_expr") end)
v297["parse_match_expr"] = v365
v366 = R.fn("parse_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v692 = R.patternArg(A,K,0,"ps")
local v693 = R.patternArg(A,K,1,"kind")

do
R.call(v316,v692)
if R.bin("==",v693,"while") then
local v694 = R.call(v354,v692)
R.call(v319,v692,":")
local v695 = R.call(v329,v692)
R.set(v692,R.num("2"),true)
do return R.list("loopexpr","while",v694,R.list(),R.list(),v695) end
end
if (R.bin("==",v693,"for") or R.bin("==",v693,"efor")) then
local v696 = R.call(v332,v692)
R.call(v319,v692,"in")
local v697 = R.call(v354,v692)
R.call(v319,v692,":")
local v698 = R.call(v329,v692)
R.set(v692,R.num("2"),true)
do return R.list("loopexpr",v693,R.list("none"),v696,v697,v698) end
end
R.call(v319,v692,":")
local v699 = R.call(v329,v692)
R.set(v692,R.num("2"),true)
do return R.list("loopexpr","loop",R.list("none"),R.list(),R.list(),v699) end

end
return R.None
end end
error("no matching clause for parse_loop_expr") end)
v297["parse_loop_expr"] = v366
v367 = R.fn("parse_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v700 = R.patternArg(A,K,0,"ps")

do
local v701 = R.list()
if v372 then
do return v701 end
end
if R.call(v317,v700,"}") then
do return v701 end
end
while true do
if v372 then
break
end
local v702 = R.call(v311,v700)
local v703 = R.get(v702,R.num("1"))
local v704 = R.list()
while ((R.bin("==",R.get(v702,R.num("0")),"atom") and R.bin(">",R.call(P["len"],v703),R.num("1"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v703,R.num("1"),R.num("1")),"@")) do
R.call(P["push_back"],v704,R.call(v347,v700))
if R.call(v317,v700,";") then
do local unused = R["None"] end
end
v702 = R.assign(v702,R.call(v311,v700))
v703 = R.assign(v703,R.get(v702,R.num("1")))
end
if R.bin(">",R.call(P["len"],v704),R.num("0")) then
if (R.bin("==",R.get(v702,R.num("0")),"name") and R.bin("==",R.call(v314,v700),":=")) then
R.call(v316,v700)
R.call(v316,v700)
R.call(P["push_back"],v701,R.list("decl",v703,R.list("decorate",v704,R.call(v354,v700))))
else
R.call(v309,"expected decorated declaration in closure")
end
elseif R.bin("==",R.get(v702,R.num("0")),"doc") then
R.call(v316,v700)
elseif R.bin("==",v703,"return") then
R.call(v316,v700)
if (R.bin("==",R.call(v312,v700),"}") or R.bin("==",R.call(v312,v700),";")) then
R.call(P["push_back"],v701,R.list("return",R.list("none")))
else
R.call(P["push_back"],v701,R.list("return",R.call(v354,v700)))
end
elseif R.bin("==",v703,"break") then
R.call(v316,v700)
if (R.bin("==",R.call(v312,v700),"}") or R.bin("==",R.call(v312,v700),";")) then
R.call(P["push_back"],v701,R.list("break"))
else
R.call(P["push_back"],v701,R.list("break_value",R.call(v354,v700)))
end
elseif (R.bin("==",R.get(v702,R.num("0")),"name") and R.bin("==",R.call(v314,v700),":=")) then
R.call(v316,v700)
R.call(v316,v700)
R.call(P["push_back"],v701,R.list("decl",v703,R.call(v354,v700)))
elseif R.call(v348,v700) then
local v705 = R.call(v354,v700)
R.call(v319,v700,"<-")
local v706 = R.call(v354,v700)
R.call(P["push_back"],v701,R.list("send",v705,v706))
else
local v707 = R.call(v354,v700)
if R.bin("==",R.call(v312,v700),"=") then
R.call(v316,v700)
R.call(P["push_back"],v701,R.list("assign",v707,R.call(v354,v700)))
else
R.call(P["push_back"],v701,R.list("expr",v707))
end
end
if R.call(v317,v700,"}") then
break
end
R.call(v319,v700,";")
if R.call(v317,v700,"}") then
break
end
end
do return v701 end

end
return R.None
end end
error("no matching clause for parse_closure_body") end)
v297["parse_closure_body"] = v367
v368 = R.fn("parse_primary_inner",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v708 = R.patternArg(A,K,0,"ps")

do
if v372 then
do return R.list("none") end
end
local v709 = R.call(v311,v708)
local v710 = R.get(v709,R.num("0"))
local v711 = R.get(v709,R.num("1"))
if (((R.bin("==",v710,"nl") or R.bin("==",v710,"eof")) or R.bin("==",v710,"indent")) or R.bin("==",v710,"dedent")) then
R.call(v309,R.bin("+","unexpected token ",R.call(v318,v708)))
do return R.list("none") end
end
if ((R.bin("==",v710,"name") and R.bin("==",v711,"spawn")) and R.bin("==",R.call(v314,v708),"(")) then
R.call(v309,"`spawn(fn)` task syntax was removed; use spawn Actor(...) for actors")
do return R.list("none") end
end
if (((R.bin("==",v710,"name") and R.bin("==",v711,"spawn")) and R.bin("!=",R.call(v314,v708),"(")) and R.bin("==",R.get(R.call(v315,v708,R.num("1")),R.num("0")),"name")) then
R.call(v316,v708)
local v712 = R.call(v361,v708)
local v713 = ""
if R.call(v317,v708,"as") then
local v714 = R.call(v311,v708)
if R.bin("!=",R.get(v714,R.num("0")),"atom") then
R.call(v309,"expected @name after actor as")
else
v713 = R.assign(v713,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],R.get(v714,R.num("1")),R.num("2"),R.call(P["len"],R.get(v714,R.num("1")))))
R.call(v316,v708)
end
end
do return R.list("spawn",v712,v713) end
end
if (R.bin("==",v711,"handle") and R.bin("!=",R.call(v314,v708),"(")) then
do return R.call(v351,v708) end
end
if R.bin("==",v711,"if") then
do return R.call(v364,v708) end
end
if R.bin("==",v711,"match") then
do return R.call(v365,v708) end
end
if (((R.bin("==",v711,"loop") or R.bin("==",v711,"while")) or R.bin("==",v711,"for")) or R.bin("==",v711,"efor")) then
do return R.call(v366,v708,v711) end
end
if R.bin("==",v711,"{") then
R.call(v316,v708)
local v715 = R.list()
local v716 = R.list()
R.call(v362,v708,v715,v716)
do return R.list("maplit","",v715,v716) end
end
if ((R.bin("==",v710,"name") and R.bin("==",R.call(v314,v708),"%")) and R.bin("==",R.get(R.call(v315,v708,R.num("2")),R.num("1")),"{")) then
R.call(v316,v708)
R.call(v316,v708)
R.call(v316,v708)
local v717 = R.list()
local v718 = R.list()
R.call(v362,v708,v717,v718)
do return R.list("maplit",v711,v717,v718) end
end
if R.bin("==",v711,"(") then
R.call(v316,v708)
if R.call(v317,v708,")") then
do return R.list("tuple",R.list()) end
end
local v719 = R.call(v354,v708)
if R.call(v317,v708,")") then
do return v719 end
end
R.call(v319,v708,",")
local v720 = R.list(v719)
while true do
if R.call(v317,v708,")") then
break
end
R.call(P["push_back"],v720,R.call(v354,v708))
if R.call(v317,v708,",") then
if R.call(v317,v708,")") then
break
end
else
R.call(v319,v708,")")
break
end
end
do return R.list("tuple",v720) end
end
if R.bin("==",v711,"[") then
R.call(v316,v708)
local v721 = R.list()
if (not R.call(v317,v708,"]")) then
while true do
R.call(P["push_back"],v721,R.call(v354,v708))
if R.call(v317,v708,",") then
if R.call(v317,v708,"]") then
break
end
else
R.call(v319,v708,"]")
break
end
end
end
do return R.list("list",v721) end
end
if (R.bin("==",v711,"|") or R.bin("==",v711,"||")) then
R.call(v316,v708)
local v722 = R.list()
local v723 = R.list()
local v724 = R.list()
if R.bin("==",v711,"|") then
local v725 = R.call(v338,v708)
v722 = R.assign(v722,R.get(v725,R.num("0")))
v723 = R.assign(v723,R.get(v725,R.num("1")))
v724 = R.assign(v724,R.get(v725,R.num("2")))
end
while R.bin("==",R.call(v313,v708),"nl") do
R.call(v316,v708)
end
R.call(v319,v708,"{")
local v726 = R.call(v367,v708)
do return R.list("closure",v722,v726,v723,v724) end
end
R.call(v316,v708)
if R.bin("==",v710,"num") then
do return R.list("num",v711) end
end
if R.bin("==",v710,"str") then
do return R.list("str",v711) end
end
if (R.bin("==",v711,"true") or R.bin("==",v711,"false")) then
do return R.list("bool",v711) end
end
if R.bin("==",v711,"None") then
do return R.list("none") end
end
if R.bin("==",v710,"atom") then
local v727 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v711,R.num("2"),R.call(P["len"],v711))
if R.bin("==",R.call(v312,v708),"(") then
R.call(v316,v708)
local v728 = R.call(v346,v708)
do return R.list("tag",v727,v728) end
end
do return R.list("atom",v727) end
end
if R.bin("==",v710,"name") then
do return R.list("var",v711) end
end
R.call(v309,R.bin("+","unexpected token ",R.call(v318,v708)))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary_inner") end)
v297["parse_primary_inner"] = v368
end
local v729 = {__module=true}
do
local v730 = ""
local v731 = false
local v732
v732 = R.fn("set_lex_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v733 = R.patternArg(A,K,0,"name")

do
v730 = R.assign(v730,v733)
do return R["None"] end

end
return R.None
end end
error("no matching clause for set_lex_file") end)
v729["set_lex_file"] = v732
local v734
v734 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v735 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v735,R.num("65")) and R.bin("<=",v735,R.num("90"))) or (R.bin(">=",v735,R.num("97")) and R.bin("<=",v735,R.num("122")))) or R.bin("==",v735,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v729["is_letter"] = v734
local v736
v736 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v737 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v737,R.num("48")) and R.bin("<=",v737,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v729["is_digit"] = v736
local v738
v738 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v739 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v739,R.num("32")) or R.bin("==",v739,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v729["is_space"] = v738
local v740
v740 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v741 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v741,R.num("10")) or R.bin("==",v741,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v729["is_newline"] = v740
local v742
v742 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v743 = R.patternArg(A,K,0,"src")
local v744 = R.patternArg(A,K,1,"i")
local v745 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v744,v745) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v743,v744),R.num("13"))) and R.bin("<=",R.bin("+",v744,R.num("1")),v745)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v743,R.bin("+",v744,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v729["newline_len"] = v742
local v746
v746 = R.fn("lex_line_starts",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v747 = R.patternArg(A,K,0,"src")

do
local v748 = R.list(R.num("1"))
local v749 = R.num("1")
local v750 = R.call(P["len"],v747)
while R.bin("<=",v749,v750) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v747,v749),R.num("10")) then
R.call(P["push_back"],v748,R.bin("+",v749,R.num("1")))
end
v749 = R.assign(v749,R.bin("+",v749,R.num("1")))
end
do return v748 end

end
return R.None
end end
error("no matching clause for lex_line_starts") end)
v729["lex_line_starts"] = v746
local v751
v751 = R.fn("lex_line_col",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","pos"},false,false) then
local v752 = R.patternArg(A,K,0,"st")
local v753 = R.patternArg(A,K,1,"pos")

do
local v754 = R.get(v752,R.num("7"))
local v755 = R.num("0")
local v756 = R.bin("-",R.call(P["len"],v754),R.num("1"))
while R.bin("<",v755,v756) do
local v757 = R.bin("/",R.bin("+",R.bin("+",v755,v756),R.num("1")),R.num("2"))
v757 = R.assign(v757,R.bin("-",v757,R.bin("%",v757,R.num("1"))))
if R.bin("<=",R.get(v754,v757),v753) then
v755 = R.assign(v755,v757)
else
v756 = R.assign(v756,R.bin("-",v757,R.num("1")))
end
end
do return R.list(R.bin("+",v755,R.num("1")),R.bin("+",R.bin("-",v753,R.get(v754,v755)),R.num("1"))) end

end
return R.None
end end
error("no matching clause for lex_line_col") end)
v729["lex_line_col"] = v751
local v758
v758 = R.fn("push_token",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st","kind","text","pos"},false,false) then
local v759 = R.patternArg(A,K,0,"st")
local v760 = R.patternArg(A,K,1,"kind")
local v761 = R.patternArg(A,K,2,"text")
local v762 = R.patternArg(A,K,3,"pos")

do
local v763 = R.call(v751,v759,v762)
R.call(P["push_back"],R.get(v759,R.num("5")),R.list(v760,v761,R.get(v763,R.num("0")),R.get(v763,R.num("1"))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for push_token") end)
v729["push_token"] = v758
local v764
v764 = R.fn("lex_fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","pos","msg"},false,false) then
local v765 = R.patternArg(A,K,0,"src")
local v766 = R.patternArg(A,K,1,"pos")
local v767 = R.patternArg(A,K,2,"msg")

do
local v768 = R.num("1")
local v769 = R.num("1")
local v770 = R.num("1")
while (R.bin("<",v770,v766) and R.bin("<=",v770,R.call(P["len"],v765))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v765,v770),R.num("10")) then
v768 = R.assign(v768,R.bin("+",v768,R.num("1")))
v769 = R.assign(v769,R.num("1"))
else
v769 = R.assign(v769,R.bin("+",v769,R.num("1")))
end
v770 = R.assign(v770,R.bin("+",v770,R.num("1")))
end
R.call(v297["add_diagnostic"],v730,v768,v769,v767)
v731 = R.assign(v731,true)
do return R["None"] end

end
return R.None
end end
error("no matching clause for lex_fail") end)
v729["lex_fail"] = v764
local v771
v771 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v772 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v772,R.num("3"))) or R.bin("!=",R.get(v772,R.num("4")),R.num("0"))) then
do return true end
end
local v773 = R.get(v772,R.num("0"))
local v774 = R.get(v772,R.num("2"))
local v775 = R.get(v772,R.num("1"))
local v776 = R.num("0")
while (R.bin("<=",v775,v774) and R.call(v738,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v773,v775))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v773,v775),R.num("9")) then
v776 = R.assign(v776,R.bin("+",v776,R.num("4")))
else
v776 = R.assign(v776,R.bin("+",v776,R.num("1")))
end
v775 = R.assign(v775,R.bin("+",v775,R.num("1")))
end
if R.bin(">",v775,v774) then
R.set(v772,R.num("1"),v775)
do return false end
end
local v777 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v773,v775)
if R.call(v740,v777) then
v775 = R.assign(v775,R.bin("+",v775,R.call(v742,v773,v775,v774)))
R.set(v772,R.num("1"),v775)
do return false end
end
if ((R.bin("==",v777,R.num("47")) and R.bin("<=",R.bin("+",v775,R.num("1")),v774)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v773,R.bin("+",v775,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v775,v774) and (not R.call(v740,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v773,v775)))) do
v775 = R.assign(v775,R.bin("+",v775,R.num("1")))
end
R.set(v772,R.num("1"),v775)
do return false end
end
local v778 = R.get(v772,R.num("6"))
local v779 = R.get(v778,R.bin("-",R.call(P["len"],v778),R.num("1")))
if R.bin(">",v776,v779) then
local v780 = R.get(v772,R.num("5"))
local v781 = R.bin("-",R.call(P["len"],v780),R.num("1"))
while (R.bin(">=",v781,R.num("0")) and R.bin("==",R.get(R.get(v780,v781),R.num("0")),"nl")) do
v781 = R.assign(v781,R.bin("-",v781,R.num("1")))
end
if (R.bin(">=",v781,R.num("0")) and (R.bin("==",R.get(R.get(v780,v781),R.num("1")),"|") or R.bin("==",R.get(R.get(v780,v781),R.num("1")),"||"))) then
R.set(v772,R.num("1"),v775)
R.set(v772,R.num("3"),false)
do return true end
end
R.call(P["push_back"],v778,v776)
R.call(v758,v772,"indent","",v775)
elseif R.bin("<",v776,v779) then
while (R.bin(">",R.call(P["len"],v778),R.num("1")) and R.bin("<",v776,R.get(v778,R.bin("-",R.call(P["len"],v778),R.num("1"))))) do
R.call(P["remove"],v778,R.bin("-",R.call(P["len"],v778),R.num("1")))
R.call(v758,v772,"dedent","",v775)
end
end
R.set(v772,R.num("1"),v775)
R.set(v772,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v729["lex_at_line_start"] = v771
local v782
v782 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v783 = R.patternArg(A,K,0,"st")

do
local v784 = R.get(v783,R.num("0"))
local v785 = R.get(v783,R.num("2"))
local v786 = R.get(v783,R.num("1"))
local v787 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v786)
if R.call(v738,v787) then
R.set(v783,R.num("1"),R.bin("+",v786,R.num("1")))
do return R["None"] end
end
if R.call(v740,v787) then
if R.bin("==",R.get(v783,R.num("4")),R.num("0")) then
R.call(v758,v783,"nl","\n",v786)
R.set(v783,R.num("3"),true)
end
R.set(v783,R.num("1"),R.bin("+",v786,R.call(v742,v784,v786,v785)))
do return R["None"] end
end
if ((R.bin("==",v787,R.num("47")) and R.bin("<=",R.bin("+",v786,R.num("1")),v785)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("1"))),R.num("47"))) then
local v788 = v786
while (R.bin("<=",v788,v785) and (not R.call(v740,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v788)))) do
v788 = R.assign(v788,R.bin("+",v788,R.num("1")))
end
R.set(v783,R.num("1"),v788)
do return R["None"] end
end
if ((R.bin("==",v787,R.num("47")) and R.bin("<=",R.bin("+",v786,R.num("1")),v785)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("1"))),R.num("42"))) then
local v789 = R.bin("+",v786,R.num("2"))
while (R.bin("<=",R.bin("+",v789,R.num("1")),v785) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v789),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v789,R.num("1"))),R.num("47"))))) do
v789 = R.assign(v789,R.bin("+",v789,R.num("1")))
end
if R.bin(">",R.bin("+",v789,R.num("1")),v785) then
R.call(v764,v784,v786,"unterminated block comment")
do return R["None"] end
end
R.set(v783,R.num("1"),R.bin("+",v789,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v787,R.num("40")) and R.bin("<=",R.bin("+",v786,R.num("2")),v785)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("1"))),R.num("42"))) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("2"))),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("2"))),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("2"))),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("2"))),R.num("13")))) then
local v790 = R.bin("+",v786,R.num("2"))
while (R.bin("<=",R.bin("+",v790,R.num("1")),v785) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v790),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v790,R.num("1"))),R.num("41"))))) do
v790 = R.assign(v790,R.bin("+",v790,R.num("1")))
end
if R.bin(">",R.bin("+",v790,R.num("1")),v785) then
R.call(v764,v784,v786,"unterminated doc comment")
do return R["None"] end
end
R.call(v758,v783,"doc",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,R.bin("+",v786,R.num("2")),R.bin("-",v790,R.num("1"))),v786)
R.set(v783,R.num("1"),R.bin("+",v790,R.num("2")))
do return R["None"] end
end
if (((R.bin("==",v787,R.num("34")) and R.bin("<=",R.bin("+",v786,R.num("2")),v785)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("2"))),R.num("34"))) then
local v791 = R.bin("+",v786,R.num("3"))
local v792 = false
while R.bin("<=",R.bin("+",v791,R.num("2")),v785) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v791),R.num("92")) then
v791 = R.assign(v791,R.bin("+",v791,R.num("2")))
elseif ((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v791),R.num("34")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v791,R.num("1"))),R.num("34"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v791,R.num("2"))),R.num("34"))) then
v791 = R.assign(v791,R.bin("+",v791,R.num("3")))
v792 = R.assign(v792,true)
break
else
v791 = R.assign(v791,R.bin("+",v791,R.num("1")))
end
end
if (not v792) then
R.call(v764,v784,v786,"unterminated multiline string")
do return R["None"] end
end
R.call(v758,v783,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("-",v791,R.num("1"))),v786)
R.set(v783,R.num("1"),v791)
do return R["None"] end
end
if R.bin("==",v787,R.num("34")) then
local v793 = R.bin("+",v786,R.num("1"))
local v794 = false
while R.bin("<=",v793,v785) do
local v795 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v793)
if R.bin("==",v795,R.num("92")) then
v793 = R.assign(v793,R.bin("+",v793,R.num("2")))
elseif R.bin("==",v795,R.num("34")) then
v793 = R.assign(v793,R.bin("+",v793,R.num("1")))
v794 = R.assign(v794,true)
break
else
v793 = R.assign(v793,R.bin("+",v793,R.num("1")))
end
end
if (not v794) then
R.call(v764,v784,v786,"unterminated string")
do return R["None"] end
end
R.call(v758,v783,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("-",v793,R.num("1"))),v786)
R.set(v783,R.num("1"),v793)
do return R["None"] end
end
if R.bin("==",v787,R.num("96")) then
local v796 = R.bin("+",v786,R.num("1"))
while (R.bin("<=",v796,v785) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v796),R.num("96"))) do
v796 = R.assign(v796,R.bin("+",v796,R.num("1")))
end
if R.bin(">",v796,v785) then
R.call(v764,v784,v786,"unterminated raw string")
do return R["None"] end
end
v796 = R.assign(v796,R.bin("+",v796,R.num("1")))
R.call(v758,v783,"str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("-",v796,R.num("1"))),v786)
R.set(v783,R.num("1"),v796)
do return R["None"] end
end
if R.call(v736,v787) then
local v797 = v786
while (R.bin("<=",v797,v785) and R.call(v736,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v797))) do
v797 = R.assign(v797,R.bin("+",v797,R.num("1")))
end
if ((R.bin("<=",R.bin("+",v797,R.num("1")),v785) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v797),R.num("46"))) and R.call(v736,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v797,R.num("1"))))) then
v797 = R.assign(v797,R.bin("+",v797,R.num("1")))
while (R.bin("<=",v797,v785) and R.call(v736,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v797))) do
v797 = R.assign(v797,R.bin("+",v797,R.num("1")))
end
end
if (R.bin("<=",v797,v785) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v797),R.num("101")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v797),R.num("69")))) then
local v798 = R.bin("+",v797,R.num("1"))
if (R.bin("<=",v798,v785) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v798),R.num("43")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v798),R.num("45")))) then
v798 = R.assign(v798,R.bin("+",v798,R.num("1")))
end
if (R.bin("<=",v798,v785) and R.call(v736,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v798))) then
v797 = R.assign(v797,v798)
while (R.bin("<=",v797,v785) and R.call(v736,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v797))) do
v797 = R.assign(v797,R.bin("+",v797,R.num("1")))
end
end
end
R.call(v758,v783,"num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("-",v797,R.num("1"))),v786)
R.set(v783,R.num("1"),v797)
do return R["None"] end
end
if ((R.bin("==",v787,R.num("64")) and R.bin("<=",R.bin("+",v786,R.num("1")),v785)) and R.call(v734,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("1"))))) then
local v799 = R.bin("+",v786,R.num("1"))
while (R.bin("<=",v799,v785) and (R.call(v734,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v799)) or R.call(v736,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v799)))) do
v799 = R.assign(v799,R.bin("+",v799,R.num("1")))
end
R.call(v758,v783,"atom",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("-",v799,R.num("1"))),v786)
R.set(v783,R.num("1"),v799)
do return R["None"] end
end
if ((R.bin("==",v787,R.num("36")) and R.bin("<=",R.bin("+",v786,R.num("1")),v785)) and R.call(v734,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,R.bin("+",v786,R.num("1"))))) then
local v800 = R.bin("+",v786,R.num("1"))
while (R.bin("<=",v800,v785) and (R.call(v734,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v800)) or R.call(v736,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v800)))) do
v800 = R.assign(v800,R.bin("+",v800,R.num("1")))
end
R.call(v758,v783,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("-",v800,R.num("1"))),v786)
R.set(v783,R.num("1"),v800)
do return R["None"] end
end
if R.call(v734,v787) then
local v801 = v786
while (R.bin("<=",v801,v785) and (R.call(v734,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v801)) or R.call(v736,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v784,v801)))) do
v801 = R.assign(v801,R.bin("+",v801,R.num("1")))
end
R.call(v758,v783,"name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("-",v801,R.num("1"))),v786)
R.set(v783,R.num("1"),v801)
do return R["None"] end
end
local v802 = ""
if R.bin("<=",R.bin("+",v786,R.num("2")),v785) then
v802 = R.assign(v802,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("+",v786,R.num("2"))))
end
if R.bin("==",v802,"...") then
R.call(v758,v783,"op",v802,v786)
R.set(v783,R.num("1"),R.bin("+",v786,R.num("3")))
do return R["None"] end
end
local v803 = ""
if R.bin("<=",R.bin("+",v786,R.num("1")),v785) then
v803 = R.assign(v803,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,R.bin("+",v786,R.num("1"))))
end
if ((((((((((((((R.bin("==",v803,":=") or R.bin("==",v803,"=>")) or R.bin("==",v803,"==")) or R.bin("==",v803,"!=")) or R.bin("==",v803,">=")) or R.bin("==",v803,"<=")) or R.bin("==",v803,"&&")) or R.bin("==",v803,"||")) or R.bin("==",v803,"->")) or R.bin("==",v803,"<-")) or R.bin("==",v803,"..")) or R.bin("==",v803,"**")) or R.bin("==",v803,"<>")) or R.bin("==",v803,"::")) or R.bin("==",v803,"\\\\")) then
R.call(v758,v783,"op",v803,v786)
R.set(v783,R.num("1"),R.bin("+",v786,R.num("2")))
do return R["None"] end
end
local v804 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v784,v786,v786)
if ((R.bin("==",v804,"(") or R.bin("==",v804,"[")) or R.bin("==",v804,"{")) then
R.set(v783,R.num("4"),R.bin("+",R.get(v783,R.num("4")),R.num("1")))
elseif ((R.bin("==",v804,")") or R.bin("==",v804,"]")) or R.bin("==",v804,"}")) then
R.set(v783,R.num("4"),R.bin("-",R.get(v783,R.num("4")),R.num("1")))
end
R.call(v758,v783,"op",v804,v786)
R.set(v783,R.num("1"),R.bin("+",v786,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v729["scan_one"] = v782
local v805
v805 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v806 = R.patternArg(A,K,0,"src")

do
v731 = R.assign(v731,false)
v806 = R.assign(v806,R.call(v27["expand_macros"],v806))
local v807 = R.list(v806,R.num("1"),R.call(P["len"],v806),true,R.num("0"),R.list(),R.list(R.num("0")),R.call(v746,v806))
while (R.bin("<=",R.get(v807,R.num("1")),R.get(v807,R.num("2"))) and (not v731)) do
local v808 = R.call(v771,v807)
if ((v808 and R.bin("<=",R.get(v807,R.num("1")),R.get(v807,R.num("2")))) and (not v731)) then
R.call(v782,v807)
end
end
if v731 then
do return R.list(R.list("eof","",R.num("1"),R.num("1"))) end
end
local v809 = R.get(v807,R.num("5"))
if (R.bin("==",R.call(P["len"],v809),R.num("0")) or R.bin("!=",R.get(R.get(v809,R.bin("-",R.call(P["len"],v809),R.num("1"))),R.num("0")),"nl")) then
R.call(v758,v807,"nl","\n",R.bin("+",R.get(v807,R.num("2")),R.num("1")))
end
local v810 = R.get(v807,R.num("6"))
while R.bin(">",R.call(P["len"],v810),R.num("1")) do
R.call(P["remove"],v810,R.bin("-",R.call(P["len"],v810),R.num("1")))
R.call(v758,v807,"dedent","",R.bin("+",R.get(v807,R.num("2")),R.num("1")))
end
R.call(v758,v807,"eof","",R.bin("+",R.get(v807,R.num("2")),R.num("1")))
do return v809 end

end
return R.None
end end
error("no matching clause for lex") end)
v729["lex"] = v805
end
local v811 = {__module=true}
do
local v812
local v813
local v814
local v815
local v816
local v817
local v818
local v819
local v820
local v821
v812 = R.fn("module_loaded",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v822 = R.patternArg(A,K,0,"root")
local v823 = R.patternArg(A,K,1,"ctx")

do
for v824 in R.iter(R.get(v823,R.num("3"))) do
if true then
local v825 = v824

if R.bin("==",R.get(v825,R.num("0")),v822) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loaded") end)
v811["module_loaded"] = v812
v813 = R.fn("module_loading",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v826 = R.patternArg(A,K,0,"root")
local v827 = R.patternArg(A,K,1,"ctx")

do
for v828 in R.iter(R.get(v827,R.num("13"))) do
if true then
local v829 = v828

if R.bin("==",v829,v826) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for module_loading") end)
v811["module_loading"] = v813
v814 = R.fn("read_module_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir"},false,false) then
local v830 = R.patternArg(A,K,0,"root")
local v831 = R.patternArg(A,K,1,"dir")

do
local v832 = R.bin("+",R.bin("+",R.bin("+",v831,"/"),v830),".simp")
local v833 = R.call(P["read_file"],v832)
if (not R.call(P["is_err"],v833)) then
do return R.list(R.call(P["unwrap"],v833),v832) end
end
local v834 = R.bin("+",R.bin("+",R.bin("+",v831,"/"),v830),"/mod.simp")
local v835 = R.call(P["read_file"],v834)
if R.call(P["is_err"],v835) then
do return R.list() end
end
do return R.list(R.call(P["unwrap"],v835),v834) end

end
return R.None
end end
error("no matching clause for read_module_source") end)
v811["read_module_source"] = v814
v815 = R.fn("collect_inline_mods",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v836 = R.patternArg(A,K,0,"stmts")
local v837 = R.patternArg(A,K,1,"out")

do
for v838 in R.iter(v836) do
if true then
local v839 = v838

if R.bin("==",R.get(v839,R.num("0")),"mod") then
R.call(P["push_back"],v837,R.get(v839,R.num("1")))
R.call(v815,R.get(v839,R.num("2")),v837)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_inline_mods") end)
v811["collect_inline_mods"] = v815
v816 = R.fn("name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v840 = R.patternArg(A,K,0,"items")
local v841 = R.patternArg(A,K,1,"want")

do
for v842 in R.iter(v840) do
if true then
local v843 = v842

if R.bin("==",v843,v841) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for name_in_list") end)
v811["name_in_list"] = v816
v817 = R.fn("use_diag",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","msg"},false,false) then
local v844 = R.patternArg(A,K,0,"node")
local v845 = R.patternArg(A,K,1,"msg")

do
local v846 = R.call(v297["node_file"],v844,"")
R.call(v297["add_diagnostic"],v846,R.call(v297["node_line"],v844),R.call(v297["node_col"],v844),v845)
do return R["None"] end

end
return R.None
end end
error("no matching clause for use_diag") end)
v811["use_diag"] = v817
v818 = R.fn("load_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","dir","ctx","use_node"},false,false) then
local v847 = R.patternArg(A,K,0,"root")
local v848 = R.patternArg(A,K,1,"dir")
local v849 = R.patternArg(A,K,2,"ctx")
local v850 = R.patternArg(A,K,3,"use_node")

do
if R.call(v812,v847,v849) then
do return R["None"] end
end
if R.call(v813,v847,v849) then
R.call(v817,v850,R.bin("+","import cycle at module ",v847))
do return R["None"] end
end
local v851 = R.call(v814,v847,v848)
if R.bin("==",R.call(P["len"],v851),R.num("0")) then
R.call(v817,v850,R.bin("+",R.bin("+","unknown module \"",v847),"\""))
do return R["None"] end
end
R.call(P["push_back"],R.get(v849,R.num("13")),v847)
local v852 = R.get(v851,R.num("0"))
R.call(v729["set_lex_file"],R.get(v851,R.num("1")))
R.call(v297["set_source_file"],R.get(v851,R.num("1")))
local v853 = R.call(v729["lex"],v852)
local v854 = R.list(v853,R.num("0"),false,R.list())
local v855 = R.call(v297["parse_program"],v854)
R.call(v821,v855,v848,v849)
R.call(P["remove"],R.get(v849,R.num("13")),R.bin("-",R.call(P["len"],R.get(v849,R.num("13"))),R.num("1")))
R.call(P["push_back"],R.get(v849,R.num("3")),R.list(v847,v855,v852))
do return R["None"] end

end
return R.None
end end
error("no matching clause for load_module") end)
v811["load_module"] = v818
v819 = R.fn("package_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","ctx"},false,false) then
local v856 = R.patternArg(A,K,0,"root")
local v857 = R.patternArg(A,K,1,"ctx")

do
if R.bin("<=",R.call(P["len"],v857),R.num("14")) then
do return false end
end
do return R.call(v816,R.get(v857,R.num("14")),v856) end

end
return R.None
end end
error("no matching clause for package_root") end)
v811["package_root"] = v819
v820 = R.fn("resolve_uses_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx","inline_names"},false,false) then
local v858 = R.patternArg(A,K,0,"stmts")
local v859 = R.patternArg(A,K,1,"dir")
local v860 = R.patternArg(A,K,2,"ctx")
local v861 = R.patternArg(A,K,3,"inline_names")

do
for v862 in R.iter(v858) do
if true then
local v863 = v862

if R.bin("==",R.get(v863,R.num("0")),"use") then
local v864 = R.get(v863,R.num("1"))
if R.bin(">",R.call(P["len"],v864),R.num("0")) then
local v865 = R.get(R.get(v864,R.num("0")),R.num("1"))
if ((R.bin("!=",v865,"FunTools") and (not R.call(v816,v861,v865))) and (not R.call(v819,v865,v860))) then
R.call(v818,v865,v859,v860,v863)
end
end
elseif R.bin("==",R.get(v863,R.num("0")),"mod") then
R.call(v820,R.get(v863,R.num("2")),v859,v860,v861)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses_with") end)
v811["resolve_uses_with"] = v820
v821 = R.fn("resolve_uses",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","dir","ctx"},false,false) then
local v866 = R.patternArg(A,K,0,"stmts")
local v867 = R.patternArg(A,K,1,"dir")
local v868 = R.patternArg(A,K,2,"ctx")

do
local v869 = R.list()
R.call(v815,v866,v869)
R.call(v820,v866,v867,v868,v869)
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_uses") end)
v811["resolve_uses"] = v821
end
local v870 = {__module=true}
do
local v871
local v872
local v873
local v874
local v875
local v876
local v877
local v878
local v879
local v880
local v881
local v882
local v883
local v884
local v885
local v886
local v887
local v888
local v889
v871 = R.fn("in_type_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v890 = R.patternArg(A,K,0,"items")
local v891 = R.patternArg(A,K,1,"want")

do
for v892 in R.iter(v890) do
if true then
local v893 = v892

if R.bin("==",v893,v891) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_type_list") end)
v870["in_type_list"] = v871
v872 = R.fn("type_starts_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v894 = R.patternArg(A,K,0,"s")

do
do return (R.bin(">",R.call(P["len"],v894),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v894,R.num("1"),R.num("1")),"'")) end

end
return R.None
end end
error("no matching clause for type_starts_quote") end)
v870["type_starts_quote"] = v872
v873 = R.fn("type_text_slice",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","start","stop"},false,false) then
local v895 = R.patternArg(A,K,0,"items")
local v896 = R.patternArg(A,K,1,"start")
local v897 = R.patternArg(A,K,2,"stop")

do
local v898 = R.list()
local v899 = v896
while (R.bin("<",v899,v897) and R.bin("<",v899,R.call(P["len"],v895))) do
R.call(P["push_back"],v898,R.get(v895,v899))
v899 = R.assign(v899,R.bin("+",v899,R.num("1")))
end
do return v898 end

end
return R.None
end end
error("no matching clause for type_text_slice") end)
v870["type_text_slice"] = v873
v874 = R.fn("normalize_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens"},false,false) then
local v900 = R.patternArg(A,K,0,"tokens")

do
local v901 = R.list()
local v902 = R.num("0")
while R.bin("<",v902,R.call(P["len"],v900)) do
local v903 = R.get(v900,v902)
if ((R.bin("==",v903,"'") and R.bin("<",R.bin("+",v902,R.num("1")),R.call(P["len"],v900))) and R.bin("!=",R.get(v900,R.bin("+",v902,R.num("1"))),"(")) then
R.call(P["push_back"],v901,R.bin("+","'",R.get(v900,R.bin("+",v902,R.num("1")))))
v902 = R.assign(v902,R.bin("+",v902,R.num("2")))
else
R.call(P["push_back"],v901,v903)
v902 = R.assign(v902,R.bin("+",v902,R.num("1")))
end
end
do return v901 end

end
return R.None
end end
error("no matching clause for normalize_type_tokens") end)
v870["normalize_type_tokens"] = v874
v875 = R.fn("find_type_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"aliases","name"},false,false) then
local v904 = R.patternArg(A,K,0,"aliases")
local v905 = R.patternArg(A,K,1,"name")

do
for v906 in R.iter(v904) do
if true then
local v907 = v906

if R.bin("==",R.get(v907,R.num("0")),v905) then
do return v907 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for find_type_alias") end)
v870["find_type_alias"] = v875
v876 = R.fn("alias_param_index",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","tok"},false,false) then
local v908 = R.patternArg(A,K,0,"params")
local v909 = R.patternArg(A,K,1,"tok")

do
local v910 = R.num("0")
while R.bin("<",v910,R.call(P["len"],v908)) do
if R.bin("==",R.get(v908,v910),v909) then
do return v910 end
end
v910 = R.assign(v910,R.bin("+",v910,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for alias_param_index") end)
v870["alias_param_index"] = v876
v877 = R.fn("type_quote_arg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v911 = R.patternArg(A,K,0,"body")

do
if R.bin("==",R.call(P["len"],v911),R.num("0")) then
do return R.list() end
end
local v912 = false
local v913 = R.num("0")
for v914 in R.iter(v911) do
if true then
local v915 = v914

if (R.bin("==",v915,"(") or R.bin("==",v915,"[")) then
v913 = R.assign(v913,R.bin("+",v913,R.num("1")))
elseif (R.bin("==",v915,")") or R.bin("==",v915,"]")) then
v913 = R.assign(v913,R.bin("-",v913,R.num("1")))
elseif (R.bin("==",v915,"|") and R.bin("==",v913,R.num("0"))) then
v912 = R.assign(v912,true)
end
end end
if (v912 or R.bin("==",R.get(v911,R.num("0")),"(")) then
local v916 = R.list("'","(")
for v917 in R.iter(v911) do
if true then
local v918 = v917

R.call(P["push_back"],v916,v918)
end end
R.call(P["push_back"],v916,")")
do return v916 end
end
if R.call(v872,R.get(v911,R.num("0"))) then
do return v911 end
end
local v919 = R.list(R.bin("+","'",R.get(v911,R.num("0"))))
local v920 = R.num("1")
while R.bin("<",v920,R.call(P["len"],v911)) do
R.call(P["push_back"],v919,R.get(v911,v920))
v920 = R.assign(v920,R.bin("+",v920,R.num("1")))
end
do return v919 end

end
return R.None
end end
error("no matching clause for type_quote_arg") end)
v870["type_quote_arg"] = v877
v878 = R.fn("type_group_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","open_at"},false,false) then
local v921 = R.patternArg(A,K,0,"tokens")
local v922 = R.patternArg(A,K,1,"open_at")

do
local v923 = R.num("0")
local v924 = v922
while R.bin("<",v924,R.call(P["len"],v921)) do
if R.bin("==",R.get(v921,v924),"(") then
v923 = R.assign(v923,R.bin("+",v923,R.num("1")))
elseif R.bin("==",R.get(v921,v924),")") then
v923 = R.assign(v923,R.bin("-",v923,R.num("1")))
if R.bin("==",v923,R.num("0")) then
do return v924 end
end
end
v924 = R.assign(v924,R.bin("+",v924,R.num("1")))
end
do return R.bin("-",R.call(P["len"],v921),R.num("1")) end

end
return R.None
end end
error("no matching clause for type_group_end") end)
v870["type_group_end"] = v878
v879 = R.fn("expand_type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars","depth"},false,false) then
local v925 = R.patternArg(A,K,0,"tokens")
local v926 = R.patternArg(A,K,1,"aliases")
local v927 = R.patternArg(A,K,2,"vars")
local v928 = R.patternArg(A,K,3,"depth")

do
if (R.bin(">",v928,R.num("32")) or R.bin("==",R.call(P["len"],v926),R.num("0"))) then
do return v925 end
end
local v929 = R.list()
local v930 = R.num("0")
while R.bin("<",v930,R.call(P["len"],v925)) do
local v931 = R.get(v925,v930)
if ((R.bin("==",v931,"'") and R.bin("<",R.bin("+",v930,R.num("1")),R.call(P["len"],v925))) and R.bin("==",R.get(v925,R.bin("+",v930,R.num("1"))),"(")) then
local v932 = R.call(v878,v925,R.bin("+",v930,R.num("1")))
local v933 = R.call(v873,v925,R.bin("+",v930,R.num("2")),v932)
R.call(P["push_back"],v929,"'")
R.call(P["push_back"],v929,"(")
for v934 in R.iter(R.call(v879,v933,v926,v927,R.bin("+",v928,R.num("1")))) do
if true then
local v935 = v934

R.call(P["push_back"],v929,v935)
end end
R.call(P["push_back"],v929,")")
v930 = R.assign(v930,R.bin("+",v932,R.num("1")))
elseif (R.call(v872,v931) and R.bin(">",R.call(P["len"],v931),R.num("1"))) then
local v936 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v931,R.num("2"),R.call(P["len"],v931))
local v937 = R.list()
if (not R.call(v871,v927,v936)) then
v937 = R.assign(v937,R.call(v875,v926,v936))
end
if (R.bin(">",R.call(P["len"],v937),R.num("0")) and R.bin("==",R.call(P["len"],R.get(v937,R.num("1"))),R.num("0"))) then
local v938 = R.call(v879,R.get(v937,R.num("2")),v926,v927,R.bin("+",v928,R.num("1")))
for v939 in R.iter(R.call(v877,v938)) do
if true then
local v940 = v939

R.call(P["push_back"],v929,v940)
end end
v930 = R.assign(v930,R.bin("+",v930,R.num("1")))
else
R.call(P["push_back"],v929,v931)
v930 = R.assign(v930,R.bin("+",v930,R.num("1")))
end
else
local v941 = R.call(v875,v926,v931)
if R.bin("==",R.call(P["len"],v941),R.num("0")) then
R.call(P["push_back"],v929,v931)
v930 = R.assign(v930,R.bin("+",v930,R.num("1")))
elseif R.bin("==",R.call(P["len"],R.get(v941,R.num("1"))),R.num("0")) then
for v942 in R.iter(R.call(v879,R.get(v941,R.num("2")),v926,v927,R.bin("+",v928,R.num("1")))) do
if true then
local v943 = v942

R.call(P["push_back"],v929,v943)
end end
v930 = R.assign(v930,R.bin("+",v930,R.num("1")))
else
local v944 = R.call(P["len"],R.get(v941,R.num("1")))
local v945 = R.list()
local v946 = R.bin("+",v930,R.num("1"))
while (R.bin("<",R.call(P["len"],v945),v944) and R.bin("<",v946,R.call(P["len"],v925))) do
if ((R.bin("==",R.get(v925,v946),"'") and R.bin("<",R.bin("+",v946,R.num("1")),R.call(P["len"],v925))) and R.bin("==",R.get(v925,R.bin("+",v946,R.num("1"))),"(")) then
local v947 = R.call(v878,v925,R.bin("+",v946,R.num("1")))
R.call(P["push_back"],v945,R.call(v873,v925,v946,R.bin("+",v947,R.num("1"))))
v946 = R.assign(v946,R.bin("+",v947,R.num("1")))
else
R.call(P["push_back"],v945,R.list(R.get(v925,v946)))
v946 = R.assign(v946,R.bin("+",v946,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v945),v944) then
local v948 = R.list()
for v949 in R.iter(R.get(v941,R.num("2"))) do
if true then
local v950 = v949

local v951 = R.call(v876,R.get(v941,R.num("1")),v950)
if R.bin(">=",v951,R.num("0")) then
for v952 in R.iter(R.call(v879,R.get(v945,v951),v926,v927,R.bin("+",v928,R.num("1")))) do
if true then
local v953 = v952

R.call(P["push_back"],v948,v953)
end end
else
R.call(P["push_back"],v948,v950)
end
end end
for v954 in R.iter(R.call(v879,v948,v926,v927,R.bin("+",v928,R.num("1")))) do
if true then
local v955 = v954

R.call(P["push_back"],v929,v955)
end end
v930 = R.assign(v930,v946)
else
R.call(P["push_back"],v929,v931)
v930 = R.assign(v930,R.bin("+",v930,R.num("1")))
end
end
end
end
do return v929 end

end
return R.None
end end
error("no matching clause for expand_type_tokens") end)
v870["expand_type_tokens"] = v879
v880 = R.fn("ts_peek",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v956 = R.patternArg(A,K,0,"ts")

do
local v957 = R.get(v956,R.num("0"))
local v958 = R.get(v956,R.num("1"))
if R.bin("<",v958,R.call(P["len"],v957)) then
do return R.get(v957,v958) end
end
do return "" end

end
return R.None
end end
error("no matching clause for ts_peek") end)
v870["ts_peek"] = v880
v881 = R.fn("ts_next",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v959 = R.patternArg(A,K,0,"ts")

do
local v960 = R.call(v880,v959)
R.set(v959,R.num("1"),R.bin("+",R.get(v959,R.num("1")),R.num("1")))
do return v960 end

end
return R.None
end end
error("no matching clause for ts_next") end)
v870["ts_next"] = v881
v882 = R.fn("parse_type_union",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts"},false,false) then
local v961 = R.patternArg(A,K,0,"ts")

do
local v962 = R.list(R.call(v883,v961,R.call(v881,v961)))
while R.bin("==",R.call(v880,v961),"|") do
R.call(v881,v961)
R.call(P["push_back"],v962,R.call(v883,v961,R.call(v881,v961)))
end
if R.bin("==",R.call(P["len"],v962),R.num("1")) then
do return R.get(v962,R.num("0")) end
end
do return R.list("type","|",v962,R.list()) end

end
return R.None
end end
error("no matching clause for parse_type_union") end)
v870["parse_type_union"] = v882
v883 = R.fn("parse_type_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ts","first"},false,false) then
local v963 = R.patternArg(A,K,0,"ts")
local v964 = R.patternArg(A,K,1,"first")

do
local v965 = R.list()
local v966 = R.list()
local v967 = (((R.bin("==",v964,"List") or R.bin("==",v964,"Option")) or R.bin("==",v964,"Iterable")) or R.bin("==",v964,"Iterator"))
while R.call(v872,R.call(v880,v963)) do
local v968 = R.call(v881,v963)
local v969 = R.list()
if (R.bin("==",v968,"'") and R.bin("==",R.call(v880,v963),"(")) then
R.call(v881,v963)
v969 = R.assign(v969,R.call(v882,v963))
if R.bin("==",R.call(v880,v963),")") then
R.call(v881,v963)
end
elseif v967 then
v969 = R.assign(v969,R.call(v883,v963,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v968,R.num("2"),R.call(P["len"],v968))))
else
v969 = R.assign(v969,R.list("type",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v968,R.num("2"),R.call(P["len"],v968)),R.list(),R.list()))
end
R.call(P["push_back"],v965,v969)
if v967 then
break
end
end
if R.bin("==",R.call(v880,v963),"%") then
R.call(v881,v963)
if R.bin("==",R.call(v880,v963),"{") then
R.call(v881,v963)
end
while (R.bin("!=",R.call(v880,v963),"}") and R.bin("!=",R.call(v880,v963),"")) do
R.call(P["push_back"],v966,R.call(v881,v963))
if R.bin("==",R.call(v880,v963),",") then
R.call(v881,v963)
end
end
if R.bin("==",R.call(v880,v963),"}") then
R.call(v881,v963)
end
end
if R.bin("==",R.call(v880,v963),"?") then
R.call(v881,v963)
v964 = R.assign(v964,R.bin("+",v964,"?"))
end
do return R.list("type",v964,v965,v966) end

end
return R.None
end end
error("no matching clause for parse_type_from") end)
v870["parse_type_from"] = v883
v884 = R.fn("hex_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v970 = R.patternArg(A,K,0,"n")

do
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v970,R.num("1")),R.bin("+",v970,R.num("1"))) end

end
return R.None
end end
error("no matching clause for hex_digit") end)
v870["hex_digit"] = v884
v885 = R.fn("encode_map_key",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"k"},false,false) then
local v971 = R.patternArg(A,K,0,"k")

do
if R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v971,R.num("1"),R.num("1")),"\"") then
do return v971 end
end
local v972 = "s"
local v973 = R.num("2")
local v974 = R.bin("-",R.call(P["len"],v971),R.num("1"))
while R.bin("<=",v973,v974) do
local v975 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v971,v973)
if (R.bin("==",v975,R.num("92")) and R.bin("<=",R.bin("+",v973,R.num("1")),v974)) then
v973 = R.assign(v973,R.bin("+",v973,R.num("1")))
v975 = R.assign(v975,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v971,v973))
if R.bin("==",v975,R.num("110")) then
v975 = R.assign(v975,R.num("10"))
elseif R.bin("==",v975,R.num("116")) then
v975 = R.assign(v975,R.num("9"))
elseif R.bin("==",v975,R.num("114")) then
v975 = R.assign(v975,R.num("13"))
end
end
local v976 = R.num("0")
local v977 = v975
while R.bin(">=",v977,R.num("16")) do
v977 = R.assign(v977,R.bin("-",v977,R.num("16")))
v976 = R.assign(v976,R.bin("+",v976,R.num("1")))
end
v972 = R.assign(v972,R.bin("+",R.bin("+",v972,R.call(v884,v976)),R.call(v884,v977)))
v973 = R.assign(v973,R.bin("+",v973,R.num("1")))
end
do return v972 end

end
return R.None
end end
error("no matching clause for encode_map_key") end)
v870["encode_map_key"] = v885
v886 = R.fn("encode_type_node",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","vars","is_arg"},false,false) then
local v978 = R.patternArg(A,K,0,"node")
local v979 = R.patternArg(A,K,1,"vars")
local v980 = R.patternArg(A,K,2,"is_arg")

do
local v981 = R.get(v978,R.num("1"))
if (v980 and R.call(v871,v979,R.bin("+","'",v981))) then
do return R.bin("+","'",v981) end
end
local v982 = R.get(v978,R.num("2"))
local v983 = R.get(v978,R.num("3"))
if R.bin(">",R.call(P["len"],v983),R.num("0")) then
local v984 = R.list()
for v985 in R.iter(v983) do
if true then
local v986 = v985

R.call(P["push_back"],v984,R.call(v885,v986))
end end
do return R.bin("+",R.bin("+",R.bin("+",v981,"%{"),R.call(P["join"],v984,",")),"}") end
end
if R.bin("==",R.call(P["len"],v982),R.num("0")) then
do return v981 end
end
local v987 = R.list()
for v988 in R.iter(v982) do
if true then
local v989 = v988

R.call(P["push_back"],v987,R.call(v886,v989,v979,true))
end end
if R.bin("==",v981,"|") then
do return R.call(P["join"],v987,"|") end
end
do return R.bin("+",R.bin("+",R.bin("+",v981,"["),R.call(P["join"],v987,",")),"]") end

end
return R.None
end end
error("no matching clause for encode_type_node") end)
v870["encode_type_node"] = v886
v887 = R.fn("type_tokens",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v990 = R.patternArg(A,K,0,"tokens")
local v991 = R.patternArg(A,K,1,"aliases")
local v992 = R.patternArg(A,K,2,"vars")

do
local v993 = R.call(v874,v990)
do return R.call(v879,v993,v991,v992,R.num("0")) end

end
return R.None
end end
error("no matching clause for type_tokens") end)
v870["type_tokens"] = v887
v888 = R.fn("type_encode",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v994 = R.patternArg(A,K,0,"tokens")
local v995 = R.patternArg(A,K,1,"aliases")
local v996 = R.patternArg(A,K,2,"vars")

do
local v997 = R.call(v887,v994,v995,v996)
if R.bin("==",R.call(P["len"],v997),R.num("0")) then
do return "" end
end
local v998 = R.list(v997,R.num("0"))
local v999 = R.call(v882,v998)
do return R.call(v886,v999,v996,false) end

end
return R.None
end end
error("no matching clause for type_encode") end)
v870["type_encode"] = v888
v889 = R.fn("type_display",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","aliases","vars"},false,false) then
local v1000 = R.patternArg(A,K,0,"tokens")
local v1001 = R.patternArg(A,K,1,"aliases")
local v1002 = R.patternArg(A,K,2,"vars")

do
local v1003 = R.call(v887,v1000,v1001,v1002)
do return R.call(P["join"],v1003,"") end

end
return R.None
end end
error("no matching clause for type_display") end)
v870["type_display"] = v889
end
local v1004 = {__module=true}
do
local v1005
local v1006
local v1007
local v1008
local v1009
local v1010
local v1011
local v1012
local v1013
local v1014
local v1015
local v1016
local v1017
local v1018
local v1019
local v1020
local v1021
local v1022
local v1023
local v1024
local v1025
local v1026
local v1027
local v1028
local v1029
local v1030
local v1031
local v1032
local v1033
local v1034
local v1035
local v1036
local v1037
local v1038
local v1039
local v1040
local v1041
local v1042
local v1043
local v1044
local v1045
local v1046
local v1047
local v1048
local v1049
local v1050
local v1051
local v1052
local v1053
local v1054
local v1055
local v1056
local v1057
local v1058
local v1059
local v1060
local v1061
local v1062
local v1063
local v1064
local v1065
local v1066
local v1067
local v1068
local v1069
local v1070
local v1071
local v1072
local v1073
v1005 = R.fn("builtin_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list("Lua","print","str","Some","Ok","Err","join","ask","is_pid","whereis","monitor","demonitor","upgrade","stop","crash","abort","fail","Fail","C","cdef","loadlib","cstr","cwd","path_exists","make_dir","remove_tree","list_dir","copy_file","sha256","shell_quote","run_command","script_path","filter","map","transform","size","len","empty","all","any","for_each","sum","reduce","fold","collect","enumerate","range","zip","keys","values","at","front","back","capacity","reserve","shrink_to_fit","insert","push_back","push_front","push","append","emplace_back","remove","pop_back","pop_front","pop","erase","clear","resize","extend","assign","slice","swap","reverse","sort","sorted","find_if","find","contains","count","split","join","lower","upper","trim","trim_start","trim_end","starts_with","ends_with","replace","utf8_len","utf8_chars","utf8_slice","is_some","is_none","is_ok","is_err","ok","err","unwrap","unwrap_err","expect","expect_err","unwrap_or","unwrap_or_else","map_err","and_then","or_else","or","ok_or","ok_or_else","is_some_and","is_ok_and","inspect","map_or","map_or_else","flatten","flat_map","filter_map","partition","group_by","unique","take","skip","take_while","skip_while","min_by","max_by","sort_by","index_of","sum_by","entries","has_key","get_or","merge","map_values","put","update","abs","min","max","clamp","floor","ceil","round","gcd","divmod","parse_int","parse_decimal","sqrt","pow","random","random_int","random_seed","cli_args","env","read_file","write_file","read_stdin","exit","path_join","path_dirname","path_basename","path_ext") end

end
return R.None
end end
error("no matching clause for builtin_list") end)
v1004["builtin_list"] = v1005
v1006 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v1074 = R.patternArg(A,K,0,"items")
local v1075 = R.patternArg(A,K,1,"want")

do
for v1076 in R.iter(v1074) do
if true then
local v1077 = v1076

if R.bin("==",v1077,v1075) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v1004["in_list"] = v1006
v1007 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1078 = R.patternArg(A,K,0,"name")

do
do return R.call(v1006,R.call(v1005),v1078) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v1004["is_builtin"] = v1007
v1008 = R.fn("builtin_ref",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1079 = R.patternArg(A,K,0,"name")

do
if ((((((((((((((((((((((((((((((R.bin("==",v1079,"Lua") or R.bin("==",v1079,"print")) or R.bin("==",v1079,"str")) or R.bin("==",v1079,"Some")) or R.bin("==",v1079,"Ok")) or R.bin("==",v1079,"Err")) or R.bin("==",v1079,"ask")) or R.bin("==",v1079,"is_pid")) or R.bin("==",v1079,"whereis")) or R.bin("==",v1079,"monitor")) or R.bin("==",v1079,"demonitor")) or R.bin("==",v1079,"upgrade")) or R.bin("==",v1079,"stop")) or R.bin("==",v1079,"crash")) or R.bin("==",v1079,"abort")) or R.bin("==",v1079,"fail")) or R.bin("==",v1079,"Fail")) or R.bin("==",v1079,"C")) or R.bin("==",v1079,"cdef")) or R.bin("==",v1079,"loadlib")) or R.bin("==",v1079,"cstr")) or R.bin("==",v1079,"cwd")) or R.bin("==",v1079,"path_exists")) or R.bin("==",v1079,"make_dir")) or R.bin("==",v1079,"remove_tree")) or R.bin("==",v1079,"list_dir")) or R.bin("==",v1079,"copy_file")) or R.bin("==",v1079,"sha256")) or R.bin("==",v1079,"shell_quote")) or R.bin("==",v1079,"run_command")) or R.bin("==",v1079,"script_path")) then
do return R.bin("+",R.bin("+","R[",R.call(v1033,v1079)),"]") end
end
do return R.bin("+",R.bin("+","P[",R.call(v1033,v1079)),"]") end

end
return R.None
end end
error("no matching clause for builtin_ref") end)
v1004["builtin_ref"] = v1008
v1009 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1080 = R.patternArg(A,K,0,"name")
local v1081 = R.patternArg(A,K,1,"ctx")

do
do return R.call(v1006,R.get(v1081,R.num("0")),v1080) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v1004["is_user_fn"] = v1009
v1010 = R.fn("add_local_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"out","name"},false,false) then
local v1082 = R.patternArg(A,K,0,"out")
local v1083 = R.patternArg(A,K,1,"name")

do
if (not R.call(v1006,v1082,v1083)) then
R.call(P["push_back"],v1082,v1083)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_local_name") end)
v1004["add_local_name"] = v1010
v1011 = R.fn("collect_pat_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v1084 = R.patternArg(A,K,0,"pat")
local v1085 = R.patternArg(A,K,1,"out")

do
local v1086 = R.get(v1084,R.num("0"))
if R.bin("==",v1086,"pann") then
R.call(v1011,R.get(v1084,R.num("1")),v1085)
elseif R.bin("==",v1086,"pvar") then
R.call(v1010,v1085,R.get(v1084,R.num("1")))
elseif R.bin("==",v1086,"plist") then
for v1087 in R.iter(R.get(v1084,R.num("1"))) do
if true then
local v1088 = v1087

R.call(v1011,v1088,v1085)
end end
for v1089 in R.iter(R.get(v1084,R.num("2"))) do
if true then
local v1090 = v1089

R.call(v1011,v1090,v1085)
end end
elseif R.bin("==",v1086,"ptag") then
for v1091 in R.iter(R.get(v1084,R.num("2"))) do
if true then
local v1092 = v1091

R.call(v1011,v1092,v1085)
end end
elseif R.bin("==",v1086,"ptuple") then
for v1093 in R.iter(R.get(v1084,R.num("1"))) do
if true then
local v1094 = v1093

R.call(v1011,v1094,v1085)
end end
elseif R.bin("==",v1086,"pmap") then
for v1095 in R.iter(R.get(v1084,R.num("2"))) do
if true then
local v1096 = v1095

R.call(v1012,v1096,v1085)
end end
for v1097 in R.iter(R.get(v1084,R.num("3"))) do
if true then
local v1098 = v1097

R.call(v1011,v1098,v1085)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_pat_locals") end)
v1004["collect_pat_locals"] = v1011
v1012 = R.fn("collect_expr_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","out"},false,false) then
local v1099 = R.patternArg(A,K,0,"node")
local v1100 = R.patternArg(A,K,1,"out")

do
local v1101 = R.get(v1099,R.num("0"))
if R.bin("==",v1101,"closure") then
for v1102 in R.iter(R.get(v1099,R.num("1"))) do
if true then
local v1103 = v1102

R.call(v1011,v1103,v1100)
end end
if (R.bin(">",R.call(P["len"],v1099),R.num("3")) and R.bin(">",R.call(P["len"],R.get(v1099,R.num("3"))),R.num("0"))) then
R.call(v1011,R.get(v1099,R.num("3")),v1100)
end
if (R.bin(">",R.call(P["len"],v1099),R.num("4")) and R.bin(">",R.call(P["len"],R.get(v1099,R.num("4"))),R.num("0"))) then
R.call(v1011,R.get(v1099,R.num("4")),v1100)
end
R.call(v1013,R.get(v1099,R.num("2")),v1100)
elseif R.bin("==",v1101,"decorate") then
for v1104 in R.iter(R.get(v1099,R.num("1"))) do
if true then
local v1105 = v1104

R.call(v1012,v1105,v1100)
end end
R.call(v1012,R.get(v1099,R.num("2")),v1100)
elseif R.bin("==",v1101,"ifexpr") then
for v1106 in R.iter(R.get(v1099,R.num("1"))) do
if true then
local v1107 = v1106

R.call(v1012,R.get(v1107,R.num("0")),v1100)
R.call(v1013,R.get(v1107,R.num("1")),v1100)
end end
R.call(v1013,R.get(v1099,R.num("2")),v1100)
elseif R.bin("==",v1101,"matchexpr") then
for v1108 in R.iter(R.get(v1099,R.num("1"))) do
if true then
local v1109 = v1108

R.call(v1012,v1109,v1100)
end end
for v1110 in R.iter(R.get(v1099,R.num("2"))) do
if true then
local v1111 = v1110

R.call(v1011,R.get(v1111,R.num("0")),v1100)
for v1112 in R.iter(R.get(v1111,R.num("1"))) do
if true then
local v1113 = v1112

R.call(v1012,v1113,v1100)
end end
R.call(v1013,R.get(v1111,R.num("2")),v1100)
end end
elseif R.bin("==",v1101,"loopexpr") then
R.call(v1012,R.get(v1099,R.num("2")),v1100)
if R.bin(">",R.call(P["len"],R.get(v1099,R.num("3"))),R.num("0")) then
R.call(v1011,R.get(v1099,R.num("3")),v1100)
end
if R.bin(">",R.call(P["len"],R.get(v1099,R.num("4"))),R.num("0")) then
R.call(v1012,R.get(v1099,R.num("4")),v1100)
end
R.call(v1013,R.get(v1099,R.num("5")),v1100)
elseif R.bin("==",v1101,"call") then
R.call(v1012,R.get(v1099,R.num("1")),v1100)
for v1114 in R.iter(R.get(v1099,R.num("2"))) do
if true then
local v1115 = v1114

R.call(v1012,v1115,v1100)
end end
elseif R.bin("==",v1101,"field") then
R.call(v1012,R.get(v1099,R.num("1")),v1100)
elseif R.bin("==",v1101,"index") then
R.call(v1012,R.get(v1099,R.num("1")),v1100)
R.call(v1012,R.get(v1099,R.num("2")),v1100)
elseif (R.bin("==",v1101,"list") or R.bin("==",v1101,"tuple")) then
for v1116 in R.iter(R.get(v1099,R.num("1"))) do
if true then
local v1117 = v1116

R.call(v1012,v1117,v1100)
end end
elseif R.bin("==",v1101,"maplit") then
for v1118 in R.iter(R.get(v1099,R.num("2"))) do
if true then
local v1119 = v1118

R.call(v1012,v1119,v1100)
end end
for v1120 in R.iter(R.get(v1099,R.num("3"))) do
if true then
local v1121 = v1120

R.call(v1012,v1121,v1100)
end end
elseif R.bin("==",v1101,"unary") then
R.call(v1012,R.get(v1099,R.num("2")),v1100)
elseif R.bin("==",v1101,"binary") then
R.call(v1012,R.get(v1099,R.num("2")),v1100)
R.call(v1012,R.get(v1099,R.num("3")),v1100)
elseif R.bin("==",v1101,"propagate") then
R.call(v1012,R.get(v1099,R.num("1")),v1100)
elseif R.bin("==",v1101,"tag") then
for v1122 in R.iter(R.get(v1099,R.num("2"))) do
if true then
local v1123 = v1122

R.call(v1012,v1123,v1100)
end end
elseif R.bin("==",v1101,"spawn") then
R.call(v1012,R.get(v1099,R.num("1")),v1100)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_expr_locals") end)
v1004["collect_expr_locals"] = v1012
v1013 = R.fn("collect_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","out"},false,false) then
local v1124 = R.patternArg(A,K,0,"stmts")
local v1125 = R.patternArg(A,K,1,"out")

do
for v1126 in R.iter(v1124) do
if true then
local v1127 = v1126

local v1128 = R.get(v1127,R.num("0"))
if R.bin("==",v1128,"decl") then
R.call(v1010,v1125,R.get(v1127,R.num("1")))
R.call(v1012,R.get(v1127,R.num("2")),v1125)
elseif R.bin("==",v1128,"decl_typed") then
R.call(v1010,v1125,R.get(v1127,R.num("1")))
R.call(v1012,R.get(v1127,R.num("3")),v1125)
elseif R.bin("==",v1128,"destructure") then
R.call(v1011,R.get(v1127,R.num("1")),v1125)
R.call(v1012,R.get(v1127,R.num("2")),v1125)
elseif R.bin("==",v1128,"labeled") then
R.call(v1013,R.get(v1127,R.num("2")),v1125)
elseif R.bin("==",v1128,"assign") then
if R.bin("==",R.get(R.get(v1127,R.num("1")),R.num("0")),"var") then
R.call(v1010,v1125,R.get(R.get(v1127,R.num("1")),R.num("1")))
end
R.call(v1012,R.get(v1127,R.num("2")),v1125)
elseif R.bin("==",v1128,"expr") then
R.call(v1012,R.get(v1127,R.num("1")),v1125)
elseif R.bin("==",v1128,"return") then
R.call(v1012,R.get(v1127,R.num("1")),v1125)
elseif R.bin("==",v1128,"break_value") then
R.call(v1012,R.get(v1127,R.num("1")),v1125)
elseif R.bin("==",v1128,"send") then
R.call(v1012,R.get(v1127,R.num("1")),v1125)
R.call(v1012,R.get(v1127,R.num("2")),v1125)
elseif R.bin("==",v1128,"yield") then
R.call(v1012,R.get(v1127,R.num("1")),v1125)
elseif R.bin("==",v1128,"if") then
for v1129 in R.iter(R.get(v1127,R.num("1"))) do
if true then
local v1130 = v1129

R.call(v1012,R.get(v1130,R.num("0")),v1125)
R.call(v1013,R.get(v1130,R.num("1")),v1125)
end end
R.call(v1013,R.get(v1127,R.num("2")),v1125)
elseif R.bin("==",v1128,"while") then
R.call(v1012,R.get(v1127,R.num("1")),v1125)
R.call(v1013,R.get(v1127,R.num("2")),v1125)
elseif R.bin("==",v1128,"for") then
R.call(v1011,R.get(v1127,R.num("1")),v1125)
R.call(v1012,R.get(v1127,R.num("2")),v1125)
R.call(v1013,R.get(v1127,R.num("3")),v1125)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_stmt_locals") end)
v1004["collect_stmt_locals"] = v1013
v1014 = R.fn("collect_actor_stmt_locals",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","states","out"},false,false) then
local v1131 = R.patternArg(A,K,0,"stmts")
local v1132 = R.patternArg(A,K,1,"states")
local v1133 = R.patternArg(A,K,2,"out")

do
for v1134 in R.iter(v1131) do
if true then
local v1135 = v1134

local v1136 = R.get(v1135,R.num("0"))
if R.bin("==",v1136,"decl") then
R.call(v1010,v1133,R.get(v1135,R.num("1")))
R.call(v1012,R.get(v1135,R.num("2")),v1133)
elseif R.bin("==",v1136,"decl_typed") then
R.call(v1010,v1133,R.get(v1135,R.num("1")))
R.call(v1012,R.get(v1135,R.num("3")),v1133)
elseif R.bin("==",v1136,"destructure") then
R.call(v1011,R.get(v1135,R.num("1")),v1133)
R.call(v1012,R.get(v1135,R.num("2")),v1133)
elseif R.bin("==",v1136,"labeled") then
R.call(v1014,R.get(v1135,R.num("2")),v1132,v1133)
elseif R.bin("==",v1136,"assign") then
if (R.bin("==",R.get(R.get(v1135,R.num("1")),R.num("0")),"var") and (not R.call(v1006,v1132,R.get(R.get(v1135,R.num("1")),R.num("1"))))) then
R.call(v1010,v1133,R.get(R.get(v1135,R.num("1")),R.num("1")))
end
R.call(v1012,R.get(v1135,R.num("2")),v1133)
elseif R.bin("==",v1136,"expr") then
R.call(v1012,R.get(v1135,R.num("1")),v1133)
elseif R.bin("==",v1136,"return") then
R.call(v1012,R.get(v1135,R.num("1")),v1133)
elseif R.bin("==",v1136,"break_value") then
R.call(v1012,R.get(v1135,R.num("1")),v1133)
elseif R.bin("==",v1136,"send") then
R.call(v1012,R.get(v1135,R.num("1")),v1133)
R.call(v1012,R.get(v1135,R.num("2")),v1133)
elseif R.bin("==",v1136,"yield") then
R.call(v1012,R.get(v1135,R.num("1")),v1133)
elseif R.bin("==",v1136,"if") then
for v1137 in R.iter(R.get(v1135,R.num("1"))) do
if true then
local v1138 = v1137

R.call(v1012,R.get(v1138,R.num("0")),v1133)
R.call(v1014,R.get(v1138,R.num("1")),v1132,v1133)
end end
R.call(v1014,R.get(v1135,R.num("2")),v1132,v1133)
elseif R.bin("==",v1136,"while") then
R.call(v1012,R.get(v1135,R.num("1")),v1133)
R.call(v1014,R.get(v1135,R.num("2")),v1132,v1133)
elseif R.bin("==",v1136,"for") then
R.call(v1011,R.get(v1135,R.num("1")),v1133)
R.call(v1012,R.get(v1135,R.num("2")),v1133)
R.call(v1014,R.get(v1135,R.num("3")),v1132,v1133)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_actor_stmt_locals") end)
v1004["collect_actor_stmt_locals"] = v1014
v1015 = R.fn("copy_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v1139 = R.patternArg(A,K,0,"items")

do
local v1140 = R.list()
for v1141 in R.iter(v1139) do
if true then
local v1142 = v1141

R.call(P["push_back"],v1140,v1142)
end end
do return v1140 end

end
return R.None
end end
error("no matching clause for copy_list") end)
v1004["copy_list"] = v1015
v1016 = R.fn("ctx_extra",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","idx"},false,false) then
local v1143 = R.patternArg(A,K,0,"ctx")
local v1144 = R.patternArg(A,K,1,"idx")

do
if R.bin(">",R.call(P["len"],v1143),v1144) then
do return R.get(v1143,v1144) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ctx_extra") end)
v1004["ctx_extra"] = v1016
v1017 = R.fn("var_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1145 = R.patternArg(A,K,0,"name")

do
if (R.bin(">",R.call(P["len"],v1145),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1145,R.num("1"),R.num("1")),"$")) then
do return R.bin("+","priv_",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1145,R.num("2"),R.call(P["len"],v1145))) end
end
do return v1145 end

end
return R.None
end end
error("no matching clause for var_name") end)
v1004["var_name"] = v1017
v1018 = R.fn("is_private_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1146 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v1146),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1146,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for is_private_name") end)
v1004["is_private_name"] = v1018
v1019 = R.fn("lookup_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1147 = R.patternArg(A,K,0,"ctx")
local v1148 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1147),R.num("10")) then
do return "" end
end
local v1149 = R.get(v1147,R.num("10"))
local v1150 = R.bin("-",R.call(P["len"],v1149),R.num("1"))
while R.bin(">=",v1150,R.num("0")) do
if R.bin("==",R.get(R.get(v1149,v1150),R.num("0")),v1148) then
do return R.get(R.get(v1149,v1150),R.num("1")) end
end
v1150 = R.assign(v1150,R.bin("-",v1150,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for lookup_binding") end)
v1004["lookup_binding"] = v1019
v1020 = R.fn("add_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1151 = R.patternArg(A,K,0,"ctx")
local v1152 = R.patternArg(A,K,1,"name")
local v1153 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1151,R.num("10")),R.list(v1152,v1153))
do return R["None"] end

end
return R.None
end end
error("no matching clause for add_binding") end)
v1004["add_binding"] = v1020
v1021 = R.fn("prealloc_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1154 = R.patternArg(A,K,0,"ctx")
local v1155 = R.patternArg(A,K,1,"name")

do
if R.bin("<=",R.call(P["len"],v1154),R.num("12")) then
do return "" end
end
for v1156 in R.iter(R.get(v1154,R.num("12"))) do
if true then
local v1157 = v1156

if R.bin("==",R.get(v1157,R.num("0")),v1155) then
do return R.get(v1157,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for prealloc_get") end)
v1004["prealloc_get"] = v1021
v1022 = R.fn("prealloc_add",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name","expr"},false,false) then
local v1158 = R.patternArg(A,K,0,"ctx")
local v1159 = R.patternArg(A,K,1,"name")
local v1160 = R.patternArg(A,K,2,"expr")

do
R.call(P["push_back"],R.get(v1158,R.num("12")),R.list(v1159,v1160))
do return R["None"] end

end
return R.None
end end
error("no matching clause for prealloc_add") end)
v1004["prealloc_add"] = v1022
v1023 = R.fn("fresh_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v1161 = R.patternArg(A,K,0,"ctx")
local v1162 = R.patternArg(A,K,1,"prefix")

do
local v1163 = R.get(v1161,R.num("11"))
local v1164 = R.get(v1163,R.num("0"))
R.set(v1163,R.num("0"),R.bin("+",v1164,R.num("1")))
do return R.bin("+",R.bin("+","_",v1162),R.call(R["str"],v1164)) end

end
return R.None
end end
error("no matching clause for fresh_name") end)
v1004["fresh_name"] = v1023
v1024 = R.fn("ctx_exports",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx"},false,false) then
local v1165 = R.patternArg(A,K,0,"ctx")

do
if R.bin(">",R.call(P["len"],v1165),R.num("17")) then
do return R.get(v1165,R.num("17")) end
end
do return R.map("",{}) end

end
return R.None
end end
error("no matching clause for ctx_exports") end)
v1004["ctx_exports"] = v1024
v1025 = R.fn("child_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","extra"},false,false) then
local v1166 = R.patternArg(A,K,0,"ctx")
local v1167 = R.patternArg(A,K,1,"extra")

do
local v1168 = R.call(v1015,R.call(v1016,v1166,R.num("5")))
for v1169 in R.iter(v1167) do
if true then
local v1170 = v1169

R.call(v1010,v1168,v1170)
end end
local v1171 = R.call(v1015,R.call(v1016,v1166,R.num("6")))
local v1172 = R.list()
if R.bin(">",R.call(P["len"],R.call(v1016,v1166,R.num("16"))),R.num("0")) then
v1172 = R.assign(v1172,R.call(v1015,R.call(v1016,v1166,R.num("16"))))
end
do return R.list(R.get(v1166,R.num("0")),R.get(v1166,R.num("1")),R.get(v1166,R.num("2")),R.get(v1166,R.num("3")),R.get(v1166,R.num("4")),v1168,v1171,R.call(v1015,R.call(v1016,v1166,R.num("7"))),R.call(v1015,R.call(v1016,v1166,R.num("8"))),R.call(v1015,R.call(v1016,v1166,R.num("9"))),R.call(v1015,R.call(v1016,v1166,R.num("10"))),R.call(v1016,v1166,R.num("11")),R.call(v1015,R.call(v1016,v1166,R.num("12"))),R.call(v1015,R.call(v1016,v1166,R.num("13"))),R.call(v1015,R.call(v1016,v1166,R.num("14"))),R.call(v1015,R.call(v1016,v1166,R.num("15"))),v1172,R.call(v1024,v1166)) end

end
return R.None
end end
error("no matching clause for child_ctx") end)
v1004["child_ctx"] = v1025
v1026 = R.fn("child_label_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1173 = R.patternArg(A,K,0,"ctx")
local v1174 = R.patternArg(A,K,1,"label")

do
local v1175 = R.call(v1015,R.call(v1016,v1173,R.num("6")))
R.call(P["push_back"],v1175,v1174)
local v1176 = R.call(v1015,R.call(v1016,v1173,R.num("5")))
local v1177 = R.list()
if R.bin(">",R.call(P["len"],R.call(v1016,v1173,R.num("16"))),R.num("0")) then
v1177 = R.assign(v1177,R.call(v1015,R.call(v1016,v1173,R.num("16"))))
end
do return R.list(R.get(v1173,R.num("0")),R.get(v1173,R.num("1")),R.get(v1173,R.num("2")),R.get(v1173,R.num("3")),R.get(v1173,R.num("4")),v1176,v1175,R.call(v1015,R.call(v1016,v1173,R.num("7"))),R.call(v1015,R.call(v1016,v1173,R.num("8"))),R.call(v1015,R.call(v1016,v1173,R.num("9"))),R.call(v1015,R.call(v1016,v1173,R.num("10"))),R.call(v1016,v1173,R.num("11")),R.call(v1015,R.call(v1016,v1173,R.num("12"))),R.call(v1015,R.call(v1016,v1173,R.num("13"))),R.call(v1015,R.call(v1016,v1173,R.num("14"))),R.call(v1015,R.call(v1016,v1173,R.num("15"))),v1177,R.call(v1024,v1173)) end

end
return R.None
end end
error("no matching clause for child_label_ctx") end)
v1004["child_label_ctx"] = v1026
v1027 = R.fn("actor_state_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1178 = R.patternArg(A,K,0,"name")

do
do return R.bin("+",R.bin("+","R.get(_state, R.atom(",R.call(v1033,v1178)),"))") end

end
return R.None
end end
error("no matching clause for actor_state_read") end)
v1004["actor_state_read"] = v1027
v1028 = R.fn("actor_state_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","name"},false,false) then
local v1179 = R.patternArg(A,K,0,"ctx")
local v1180 = R.patternArg(A,K,1,"name")

do
if (R.bin(">",R.call(P["len"],v1179),R.num("16")) and R.call(v1006,R.get(v1179,R.num("16")),v1180)) then
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for actor_state_present") end)
v1004["actor_state_present"] = v1028
v1029 = R.fn("actor_state_names",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"states"},false,false) then
local v1181 = R.patternArg(A,K,0,"states")

do
local v1182 = R.list()
for v1183 in R.iter(v1181) do
if true then
local v1184 = v1183

R.call(P["push_back"],v1182,R.get(v1184,R.num("0")))
end end
do return v1182 end

end
return R.None
end end
error("no matching clause for actor_state_names") end)
v1004["actor_state_names"] = v1029
v1030 = R.fn("label_present",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","label"},false,false) then
local v1185 = R.patternArg(A,K,0,"ctx")
local v1186 = R.patternArg(A,K,1,"label")

do
if R.bin("<=",R.call(P["len"],v1185),R.num("6")) then
do return false end
end
for v1187 in R.iter(R.get(v1185,R.num("6"))) do
if true then
local v1188 = v1187

if R.bin("==",v1188,v1186) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for label_present") end)
v1004["label_present"] = v1030
v1031 = R.fn("alias_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","ctx"},false,false) then
local v1189 = R.patternArg(A,K,0,"name")
local v1190 = R.patternArg(A,K,1,"ctx")

do
for v1191 in R.iter(R.get(v1190,R.num("4"))) do
if true then
local v1192 = v1191

if R.bin("==",R.get(v1192,R.num("0")),v1189) then
do return R.get(v1192,R.num("1")) end
end
end end
for v1193 in R.iter(R.get(v1190,R.num("1"))) do
if true then
local v1194 = v1193

if R.bin("==",R.get(v1194,R.num("0")),v1189) then
do return R.get(v1194,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for alias_target") end)
v1004["alias_target"] = v1031
v1032 = R.fn("module_field_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","field","ctx"},false,false) then
local v1195 = R.patternArg(A,K,0,"root")
local v1196 = R.patternArg(A,K,1,"field")
local v1197 = R.patternArg(A,K,2,"ctx")

do
for v1198 in R.iter(R.get(v1197,R.num("2"))) do
if true then
local v1199 = v1198

if R.bin("==",R.get(v1199,R.num("0")),v1195) then
if R.call(v1006,R.get(v1199,R.num("1")),v1196) then
do return R.bin("+",R.bin("+",R.bin("+","simp_",v1195),"__"),v1196) end
end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for module_field_target") end)
v1004["module_field_target"] = v1032
v1033 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1200 = R.patternArg(A,K,0,"s")

do
local v1201 = R.list()
R.call(P["push_back"],v1201,"\"")
local v1202 = R.num("1")
local v1203 = R.call(P["len"],v1200)
while R.bin("<=",v1202,v1203) do
local v1204 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1200,v1202)
if R.bin("==",v1204,R.num("34")) then
R.call(P["push_back"],v1201,"\\\"")
elseif R.bin("==",v1204,R.num("92")) then
R.call(P["push_back"],v1201,"\\\\")
elseif R.bin("==",v1204,R.num("10")) then
R.call(P["push_back"],v1201,"\\n")
elseif R.bin("==",v1204,R.num("13")) then
R.call(P["push_back"],v1201,"\\r")
elseif R.bin("==",v1204,R.num("9")) then
R.call(P["push_back"],v1201,"\\t")
else
R.call(P["push_back"],v1201,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1200,v1202,v1202))
end
v1202 = R.assign(v1202,R.bin("+",v1202,R.num("1")))
end
R.call(P["push_back"],v1201,"\"")
do return R.call(P["join"],v1201,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v1004["lua_quote"] = v1033
v1034 = R.fn("trim_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v1205 = R.patternArg(A,K,0,"s")

do
local v1206 = R.num("1")
local v1207 = R.call(P["len"],v1205)
while (R.bin("<=",v1206,v1207) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1205,v1206),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1205,v1206),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1205,v1206),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1205,v1206),R.num("13")))) do
v1206 = R.assign(v1206,R.bin("+",v1206,R.num("1")))
end
while (R.bin(">=",v1207,v1206) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1205,v1207),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1205,v1207),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1205,v1207),R.num("10"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1205,v1207),R.num("13")))) do
v1207 = R.assign(v1207,R.bin("-",v1207,R.num("1")))
end
if R.bin("<",v1207,v1206) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1205,v1206,v1207) end

end
return R.None
end end
error("no matching clause for trim_text") end)
v1004["trim_text"] = v1034
v1035 = R.fn("interpolation_end",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","open_at","last"},false,false) then
local v1208 = R.patternArg(A,K,0,"raw")
local v1209 = R.patternArg(A,K,1,"open_at")
local v1210 = R.patternArg(A,K,2,"last")

do
local v1211 = R.num("1")
local v1212 = R.bin("+",v1209,R.num("1"))
local v1213 = R.num("0")
while R.bin("<=",v1212,v1210) do
local v1214 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1208,v1212)
if R.bin("!=",v1213,R.num("0")) then
if R.bin("==",v1214,R.num("92")) then
v1212 = R.assign(v1212,R.bin("+",v1212,R.num("2")))
elseif R.bin("==",v1214,v1213) then
v1213 = R.assign(v1213,R.num("0"))
v1212 = R.assign(v1212,R.bin("+",v1212,R.num("1")))
else
v1212 = R.assign(v1212,R.bin("+",v1212,R.num("1")))
end
elseif (R.bin("==",v1214,R.num("34")) or R.bin("==",v1214,R.num("96"))) then
v1213 = R.assign(v1213,v1214)
v1212 = R.assign(v1212,R.bin("+",v1212,R.num("1")))
elseif R.bin("==",v1214,R.num("123")) then
v1211 = R.assign(v1211,R.bin("+",v1211,R.num("1")))
v1212 = R.assign(v1212,R.bin("+",v1212,R.num("1")))
elseif R.bin("==",v1214,R.num("125")) then
v1211 = R.assign(v1211,R.bin("-",v1211,R.num("1")))
if R.bin("==",v1211,R.num("0")) then
do return v1212 end
end
v1212 = R.assign(v1212,R.bin("+",v1212,R.num("1")))
else
v1212 = R.assign(v1212,R.bin("+",v1212,R.num("1")))
end
end
R.call(v297["fail"],"unterminated string interpolation")
do return v1210 end

end
return R.None
end end
error("no matching clause for interpolation_end") end)
v1004["interpolation_end"] = v1035
v1036 = R.fn("normalize_triple_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"body"},false,false) then
local v1215 = R.patternArg(A,K,0,"body")

do
local v1216 = false
local v1217 = R.num("1")
local v1218 = R.call(P["len"],v1215)
while R.bin("<=",v1217,v1218) do
local v1219 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1215,v1217)
if (R.bin("==",v1219,R.num("10")) or R.bin("==",v1219,R.num("13"))) then
v1216 = R.assign(v1216,true)
end
v1217 = R.assign(v1217,R.bin("+",v1217,R.num("1")))
end
local v1220 = R.list()
local v1221 = R.num("1")
local v1222 = R.num("1")
while true do
local v1223 = v1221
while (R.bin("<=",v1223,v1218) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1215,v1223),R.num("10"))) do
v1223 = R.assign(v1223,R.bin("+",v1223,R.num("1")))
end
local v1224 = R.bin("-",v1223,R.num("1"))
if (R.bin(">=",v1224,v1221) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1215,v1224),R.num("13"))) then
v1224 = R.assign(v1224,R.bin("-",v1224,R.num("1")))
end
local v1225 = v1221
if v1216 then
local v1226 = v1221
while (R.bin("<=",v1226,v1224) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1215,v1226),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1215,v1226),R.num("9")))) do
v1226 = R.assign(v1226,R.bin("+",v1226,R.num("1")))
end
if (R.bin("<=",v1226,v1224) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1215,v1226),R.num("124"))) then
v1225 = R.assign(v1225,R.bin("+",v1226,R.num("1")))
end
end
R.call(P["push_back"],v1220,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1215,v1225,v1224))
if R.bin(">",v1223,v1218) then
break
end
R.call(P["push_back"],v1220,"\n")
v1221 = R.assign(v1221,R.bin("+",v1223,R.num("1")))
end
do return R.call(P["join"],v1220,"") end

end
return R.None
end end
error("no matching clause for normalize_triple_content") end)
v1004["normalize_triple_content"] = v1036
v1037 = R.fn("cg_string_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"content","ctx"},false,false) then
local v1227 = R.patternArg(A,K,0,"content")
local v1228 = R.patternArg(A,K,1,"ctx")

do
local v1229 = R.call(P["len"],v1227)
local v1230 = R.list()
local v1231 = R.list()
local v1232 = R.num("1")
while R.bin("<=",v1232,v1229) do
local v1233 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1227,v1232)
if R.bin("==",v1233,R.num("92")) then
if R.bin(">",R.bin("+",v1232,R.num("1")),v1229) then
R.call(v297["fail"],"unterminated string escape")
end
local v1234 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1227,R.bin("+",v1232,R.num("1")))
if R.bin("==",v1234,R.num("110")) then
R.call(P["push_back"],v1231,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("10")))
elseif R.bin("==",v1234,R.num("116")) then
R.call(P["push_back"],v1231,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("9")))
elseif R.bin("==",v1234,R.num("114")) then
R.call(P["push_back"],v1231,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("13")))
elseif ((((((R.bin("==",v1234,R.num("92")) or R.bin("==",v1234,R.num("34"))) or R.bin("==",v1234,R.num("39"))) or R.bin("==",v1234,R.num("123"))) or R.bin("==",v1234,R.num("125"))) or R.bin("==",v1234,R.num("36"))) or R.bin("==",v1234,R.num("35"))) then
R.call(P["push_back"],v1231,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v1234))
else
R.call(v297["fail"],R.bin("+","invalid string escape near ",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1227,v1232,R.bin("+",v1232,R.num("1")))))
end
v1232 = R.assign(v1232,R.bin("+",v1232,R.num("2")))
elseif (R.bin("==",v1233,R.num("123")) or (((R.bin("==",v1233,R.num("36")) or R.bin("==",v1233,R.num("35"))) and R.bin("<=",R.bin("+",v1232,R.num("1")),v1229)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1227,R.bin("+",v1232,R.num("1"))),R.num("123")))) then
local v1235 = v1232
if (R.bin("==",v1233,R.num("36")) or R.bin("==",v1233,R.num("35"))) then
v1235 = R.assign(v1235,R.bin("+",v1232,R.num("1")))
end
if R.bin(">",R.call(P["len"],v1231),R.num("0")) then
R.call(P["push_back"],v1230,R.call(v1033,R.call(P["join"],v1231,"")))
v1231 = R.assign(v1231,R.list())
end
local v1236 = R.call(v1035,v1227,v1235,v1229)
local v1237 = R.call(v1034,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1227,R.bin("+",v1235,R.num("1")),R.bin("-",v1236,R.num("1"))))
if R.bin("==",v1237,"") then
R.call(v297["fail"],"empty string interpolation")
end
local v1238 = R.call(v729["lex"],v1237)
local v1239 = R.list(v1238,R.num("0"),false,R.list())
local v1240 = R.call(v297["parse_expr"],v1239)
R.call(P["push_back"],v1230,R.bin("+",R.bin("+","R.str(",R.call(v1043,v1240,v1228)),")"))
v1232 = R.assign(v1232,R.bin("+",v1236,R.num("1")))
else
R.call(P["push_back"],v1231,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1227,v1232,v1232))
v1232 = R.assign(v1232,R.bin("+",v1232,R.num("1")))
end
end
if R.bin(">",R.call(P["len"],v1231),R.num("0")) then
R.call(P["push_back"],v1230,R.call(v1033,R.call(P["join"],v1231,"")))
end
if R.bin("==",R.call(P["len"],v1230),R.num("0")) then
do return "\"\"" end
end
if R.bin("==",R.call(P["len"],v1230),R.num("1")) then
do return R.get(v1230,R.num("0")) end
end
do return R.bin("+",R.bin("+","(",R.call(P["join"],v1230," .. ")),")") end

end
return R.None
end end
error("no matching clause for cg_string_content") end)
v1004["cg_string_content"] = v1037
v1038 = R.fn("cg_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"raw","ctx"},false,false) then
local v1241 = R.patternArg(A,K,0,"raw")
local v1242 = R.patternArg(A,K,1,"ctx")

do
if (R.bin(">=",R.call(P["len"],v1241),R.num("6")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1241,R.num("1"),R.num("3")),"\"\"\"")) then
local v1243 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1241,R.num("4"),R.bin("-",R.call(P["len"],v1241),R.num("3")))
do return R.call(v1037,R.call(v1036,v1243),v1242) end
end
do return R.call(v1037,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1241,R.num("2"),R.bin("-",R.call(P["len"],v1241),R.num("1"))),v1242) end

end
return R.None
end end
error("no matching clause for cg_string") end)
v1004["cg_string"] = v1038
v1039 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v1244 = R.patternArg(A,K,0,"level")

do
local v1245 = R.list()
local v1246 = R.num("0")
while R.bin("<",v1246,v1244) do
R.call(P["push_back"],v1245,"    ")
v1246 = R.assign(v1246,R.bin("+",v1246,R.num("1")))
end
do return R.call(P["join"],v1245,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v1004["spaces"] = v1039
v1040 = R.fn("cg_closure_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","body","level","ctx"},false,false) then
local v1247 = R.patternArg(A,K,0,"lines")
local v1248 = R.patternArg(A,K,1,"body")
local v1249 = R.patternArg(A,K,2,"level")
local v1250 = R.patternArg(A,K,3,"ctx")

do
local v1251 = R.num("0")
while R.bin("<",v1251,R.call(P["len"],v1248)) do
local v1252 = R.get(v1248,v1251)
if (R.bin("==",v1251,R.bin("-",R.call(P["len"],v1248),R.num("1"))) and R.bin("==",R.get(v1252,R.num("0")),"expr")) then
R.call(P["push_back"],v1247,R.bin("+",R.bin("+",R.bin("+",R.call(v1039,v1249),"do return "),R.call(v1043,R.get(v1252,R.num("1")),v1250))," end"))
else
R.call(v1052,v1247,v1252,v1249,v1250)
end
v1251 = R.assign(v1251,R.bin("+",v1251,R.num("1")))
end
R.call(P["push_back"],v1247,R.bin("+",R.call(v1039,v1249),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_closure_body") end)
v1004["cg_closure_body"] = v1040
v1041 = R.fn("cg_closure",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1253 = R.patternArg(A,K,0,"node")
local v1254 = R.patternArg(A,K,1,"ctx")

do
local v1255 = R.get(v1253,R.num("1"))
local v1256 = R.get(v1253,R.num("2"))
local v1257 = R.list()
local v1258 = R.list()
if R.bin(">",R.call(P["len"],v1253),R.num("3")) then
v1257 = R.assign(v1257,R.get(v1253,R.num("3")))
end
if R.bin(">",R.call(P["len"],v1253),R.num("4")) then
v1258 = R.assign(v1258,R.get(v1253,R.num("4")))
end
local v1259 = R.list()
for v1260 in R.iter(v1255) do
if true then
local v1261 = v1260

R.call(v1011,v1261,v1259)
end end
if R.bin(">",R.call(P["len"],v1257),R.num("0")) then
R.call(v1011,v1257,v1259)
end
if R.bin(">",R.call(P["len"],v1258),R.num("0")) then
R.call(v1011,v1258,v1259)
end
R.call(v1013,v1256,v1259)
local v1262 = R.call(v1025,v1254,v1259)
R.set(v1262,R.num("7"),R.list())
R.set(v1262,R.num("8"),R.list())
local v1263 = R.list()
for v1264 in R.iter(v1255) do
if true then
local v1265 = v1264

R.call(P["push_back"],v1263,R.call(v1059,v1265))
end end
local v1266 = R.bin("+",R.bin("+","{",R.call(P["join"],v1263,", ")),"}")
local v1267 = R.list()
local v1268 = R.list()
local v1269 = R.list()
local v1270 = R.num("0")
while R.bin("<",v1270,R.call(P["len"],v1255)) do
local v1271 = R.call(v1059,R.get(v1255,v1270))
local v1272 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1270)),", "),v1271),")")
local v1273 = R.call(v1060,R.get(v1255,v1270),v1272,v1269,v1262)
if R.bin("!=",R.get(v1273,R.num("0")),"true") then
R.call(P["push_back"],v1267,R.get(v1273,R.num("0")))
end
for v1274 in R.iter(R.get(v1273,R.num("1"))) do
if true then
local v1275 = v1274

R.call(P["push_back"],v1268,v1275)
end end
v1270 = R.assign(v1270,R.bin("+",v1270,R.num("1")))
end
local v1276 = "false"
if R.bin(">",R.call(P["len"],v1257),R.num("0")) then
v1276 = R.assign(v1276,"true")
end
local v1277 = "false"
if R.bin(">",R.call(P["len"],v1258),R.num("0")) then
v1277 = R.assign(v1277,"true")
end
if R.bin(">",R.call(P["len"],v1257),R.num("0")) then
local v1278 = R.call(v1060,v1257,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1255))),")"),v1269,v1262)
if R.bin("!=",R.get(v1278,R.num("0")),"true") then
R.call(P["push_back"],v1267,R.get(v1278,R.num("0")))
end
for v1279 in R.iter(R.get(v1278,R.num("1"))) do
if true then
local v1280 = v1279

R.call(P["push_back"],v1268,v1280)
end end
end
if R.bin(">",R.call(P["len"],v1258),R.num("0")) then
local v1281 = R.call(v1060,v1258,R.bin("+",R.bin("+","R.patternKeys(K,",v1266),")"),v1269,v1262)
if R.bin("!=",R.get(v1281,R.num("0")),"true") then
R.call(P["push_back"],v1267,R.get(v1281,R.num("0")))
end
for v1282 in R.iter(R.get(v1281,R.num("1"))) do
if true then
local v1283 = v1282

R.call(P["push_back"],v1268,v1283)
end end
end
local v1284 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1266),","),v1276),","),v1277),")")
if R.bin(">",R.call(P["len"],v1267),R.num("0")) then
v1284 = R.assign(v1284,R.bin("+",R.bin("+",v1284," and "),R.call(P["join"],v1267," and ")))
end
local v1285 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v1033,"<closure>")),",function(...) local A,K=R.args(...)"))
R.call(P["push_back"],v1285,"    local G={}")
R.call(P["push_back"],v1285,R.bin("+",R.bin("+","    if ",v1284)," then"))
for v1286 in R.iter(v1268) do
if true then
local v1287 = v1286

R.call(P["push_back"],v1285,R.bin("+","        ",v1287))
end end
R.call(v1040,v1285,v1256,R.num("3"),v1262)
R.call(P["push_back"],v1285,"    end")
R.call(P["push_back"],v1285,R.bin("+",R.bin("+","    error(",R.call(v1033,"no matching clause for <closure>")),")"))
R.call(P["push_back"],v1285,"end)")
do return R.call(P["join"],v1285,"\n") end

end
return R.None
end end
error("no matching clause for cg_closure") end)
v1004["cg_closure"] = v1041
v1042 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args","ctx"},false,false) then
local v1288 = R.patternArg(A,K,0,"args")
local v1289 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1288),R.num("0")) then
do return "" end
end
local v1290 = R.list()
for v1291 in R.iter(v1288) do
if true then
local v1292 = v1291

local v1293 = R.get(v1292,R.num("0"))
if R.bin("==",v1293,"spread") then
R.call(P["push_back"],v1290,R.bin("+",R.bin("+","R.spread(",R.call(v1043,R.get(v1292,R.num("1")),v1289)),")"))
elseif R.bin("==",v1293,"kwspread") then
R.call(P["push_back"],v1290,R.bin("+",R.bin("+","R.kw(",R.call(v1043,R.get(v1292,R.num("1")),v1289)),")"))
elseif R.bin("==",v1293,"named") then
R.call(P["push_back"],v1290,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.named(",R.call(v1033,R.get(v1292,R.num("1")))),", "),R.call(v1043,R.get(v1292,R.num("2")),v1289)),")"))
else
R.call(P["push_back"],v1290,R.call(v1043,v1292,v1289))
end
end end
do return R.bin("+",", ",R.call(P["join"],v1290,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v1004["cg_args"] = v1042
v1043 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1294 = R.patternArg(A,K,0,"node")
local v1295 = R.patternArg(A,K,1,"ctx")

do
local v1296 = R.get(v1294,R.num("0"))
if R.bin("==",v1296,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v1033,R.get(v1294,R.num("1")))),")") end
end
if R.bin("==",v1296,"str") then
local v1297 = R.get(v1294,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1297,R.num("1"),R.num("1")),"`") then
local v1298 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1297,R.num("2"),R.bin("-",R.call(P["len"],v1297),R.num("1")))
do return R.call(v1033,v1298) end
end
do return R.call(v1038,v1297,v1295) end
end
if R.bin("==",v1296,"bool") then
do return R.get(v1294,R.num("1")) end
end
if R.bin("==",v1296,"none") then
do return "R.None" end
end
if R.bin("==",v1296,"atom") then
do return R.bin("+",R.bin("+","R.atom(",R.call(v1033,R.get(v1294,R.num("1")))),")") end
end
if R.bin("==",v1296,"var") then
local v1299 = R.get(v1294,R.num("1"))
if (R.bin(">",R.call(P["len"],v1295),R.num("5")) and R.call(v1006,R.get(v1295,R.num("5")),v1299)) then
do return R.bin("+","v_",R.call(v1017,v1299)) end
end
local v1300 = R.call(v1019,v1295,v1299)
if R.bin("!=",v1300,"") then
do return v1300 end
end
local v1301 = R.call(v1031,v1299,v1295)
if R.bin("!=",v1301,"") then
do return v1301 end
end
if R.call(v1009,v1299,v1295) then
do return R.bin("+","simp_",v1299) end
end
if R.call(v1007,v1299) then
do return R.call(v1008,v1299) end
end
if R.call(v1006,R.list("chan","channel","send","recv","receive","close","select","go"),v1299) then
R.call(v297["fail"],R.bin("+","old goroutine builtin removed: ",v1299))
end
do return R.bin("+","v_",R.call(v1017,v1299)) end
end
if R.bin("==",v1296,"list") then
local v1302 = R.get(v1294,R.num("1"))
local v1303 = R.list()
for v1304 in R.iter(v1302) do
if true then
local v1305 = v1304

R.call(P["push_back"],v1303,R.call(v1043,v1305,v1295))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v1303,", ")),")") end
end
if R.bin("==",v1296,"tuple") then
local v1306 = R.get(v1294,R.num("1"))
local v1307 = R.list()
for v1308 in R.iter(v1306) do
if true then
local v1309 = v1308

R.call(P["push_back"],v1307,R.call(v1043,v1309,v1295))
end end
do return R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1307,", ")),")") end
end
if R.bin("==",v1296,"propagate") then
do return R.bin("+",R.bin("+","R.propagate(",R.call(v1043,R.get(v1294,R.num("1")),v1295)),")") end
end
if R.bin("==",v1296,"tag") then
do return R.bin("+",R.bin("+",R.bin("+","R.tag(",R.call(v1033,R.get(v1294,R.num("1")))),R.call(v1042,R.get(v1294,R.num("2")),v1295)),")") end
end
if R.bin("==",v1296,"handle") then
do return R.call(v1050,v1294,v1295) end
end
if R.bin("==",v1296,"spawn") then
local v1310 = R.get(v1294,R.num("1"))
local v1311 = R.get(v1294,R.num("2"))
local v1312 = ""
local v1313 = ""
if R.bin("==",R.get(v1310,R.num("0")),"call") then
v1312 = R.assign(v1312,R.call(v1043,R.get(v1310,R.num("1")),v1295))
v1313 = R.assign(v1313,R.call(v1042,R.get(v1310,R.num("2")),v1295))
else
v1312 = R.assign(v1312,R.call(v1043,v1310,v1295))
end
if R.bin("!=",v1311,"") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.actor_spawn_named(",v1312),", "),R.call(v1033,v1311)),v1313),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.actor_spawn(",v1312),v1313),")") end
end
if R.bin("==",v1296,"decorate") then
local v1314 = R.call(v1043,R.get(v1294,R.num("2")),v1295)
local v1315 = R.get(v1294,R.num("1"))
local v1316 = R.bin("-",R.call(P["len"],v1315),R.num("1"))
while R.bin(">=",v1316,R.num("0")) do
v1314 = R.assign(v1314,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v1043,R.get(v1315,v1316),v1295)),", "),v1314),")"))
v1316 = R.assign(v1316,R.bin("-",v1316,R.num("1")))
end
do return v1314 end
end
if R.bin("==",v1296,"field") then
local v1317 = R.get(v1294,R.num("1"))
if (R.bin("==",R.get(v1317,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1295),R.num("5")) and R.call(v1006,R.get(v1295,R.num("5")),R.get(v1317,R.num("1")))))) then
local v1318 = R.call(v1032,R.get(v1317,R.num("1")),R.get(v1294,R.num("2")),v1295)
if R.bin("!=",v1318,"") then
do return v1318 end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",R.call(v1043,R.get(v1294,R.num("1")),v1295)),", "),R.call(v1033,R.get(v1294,R.num("2")))),")") end
end
if R.bin("==",v1296,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v1043,R.get(v1294,R.num("1")),v1295)),", "),R.call(v1043,R.get(v1294,R.num("2")),v1295)),")") end
end
if R.bin("==",v1296,"call") then
local v1319 = R.get(v1294,R.num("1"))
if R.bin("==",R.get(v1319,R.num("0")),"field") then
local v1320 = R.get(v1319,R.num("1"))
local v1321 = R.get(v1319,R.num("2"))
if (R.bin("==",R.get(v1320,R.num("0")),"var") and (not (R.bin(">",R.call(P["len"],v1295),R.num("5")) and R.call(v1006,R.get(v1295,R.num("5")),R.get(v1320,R.num("1")))))) then
local v1322 = R.call(v1032,R.get(v1320,R.num("1")),v1321,v1295)
if R.bin("!=",v1322,"") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",v1322),R.call(v1042,R.get(v1294,R.num("2")),v1295)),")") end
end
end
local v1323 = R.bin("+","v_",R.call(v1017,v1321))
if (R.bin(">",R.call(P["len"],v1295),R.num("5")) and R.call(v1006,R.get(v1295,R.num("5")),v1321)) then
v1323 = R.assign(v1323,R.bin("+","v_",R.call(v1017,v1321)))
else
local v1324 = R.call(v1019,v1295,v1321)
if R.bin("!=",v1324,"") then
v1323 = R.assign(v1323,v1324)
else
local v1325 = R.call(v1031,v1321,v1295)
if R.bin("!=",v1325,"") then
v1323 = R.assign(v1323,v1325)
elseif R.call(v1009,v1321,v1295) then
v1323 = R.assign(v1323,R.bin("+","simp_",v1321))
elseif R.call(v1007,v1321) then
v1323 = R.assign(v1323,R.call(v1008,v1321))
end
end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.dot(",R.call(v1043,v1320,v1295)),", "),R.call(v1033,v1321)),", "),v1323),R.call(v1042,R.get(v1294,R.num("2")),v1295)),")") end
end
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v1043,v1319,v1295)),R.call(v1042,R.get(v1294,R.num("2")),v1295)),")") end
end
if R.bin("==",v1296,"closure") then
do return R.call(v1041,v1294,v1295) end
end
if R.bin("==",v1296,"maplit") then
local v1326 = R.get(v1294,R.num("1"))
local v1327 = R.get(v1294,R.num("2"))
local v1328 = R.get(v1294,R.num("3"))
local v1329 = R.list()
local v1330 = R.num("0")
while R.bin("<",v1330,R.call(P["len"],v1327)) do
R.call(P["push_back"],v1329,R.call(v1043,R.get(v1327,v1330),v1295))
R.call(P["push_back"],v1329,R.call(v1043,R.get(v1328,v1330),v1295))
v1330 = R.assign(v1330,R.bin("+",v1330,R.num("1")))
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.map(",R.call(v1033,v1326)),",{"),R.call(P["join"],v1329,",")),"})") end
end
if R.bin("==",v1296,"ifexpr") then
do return R.call(v1054,v1294,v1295) end
end
if R.bin("==",v1296,"matchexpr") then
do return R.call(v1055,v1294,v1295) end
end
if R.bin("==",v1296,"loopexpr") then
do return R.call(v1056,v1294,v1295) end
end
if R.bin("==",v1296,"unary") then
local v1331 = R.get(v1294,R.num("1"))
local v1332 = R.call(v1043,R.get(v1294,R.num("2")),v1295)
if (R.bin("==",v1331,"not") or R.bin("==",v1331,"!")) then
do return R.bin("+",R.bin("+","(not ",v1332),")") end
end
if R.bin("==",v1331,"-") then
do return R.bin("+",R.bin("+","R.neg(",v1332),")") end
end
do return v1332 end
end
if R.bin("==",v1296,"binary") then
local v1333 = R.get(v1294,R.num("1"))
local v1334 = R.call(v1043,R.get(v1294,R.num("2")),v1295)
local v1335 = R.call(v1043,R.get(v1294,R.num("3")),v1295)
if (R.bin("==",v1333,"and") or R.bin("==",v1333,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1334)," and "),v1335),")") end
end
if (R.bin("==",v1333,"or") or R.bin("==",v1333,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v1334)," or "),v1335),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v1033,v1333)),", "),v1334),", "),v1335),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v1004["cg_expr"] = v1043
v1044 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1336 = R.patternArg(A,K,0,"lines")
local v1337 = R.patternArg(A,K,1,"stmts")
local v1338 = R.patternArg(A,K,2,"level")
local v1339 = R.patternArg(A,K,3,"ctx")

do
for v1340 in R.iter(v1337) do
if true then
local v1341 = v1340

R.call(v1052,v1336,v1341,v1338,v1339)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v1004["cg_body"] = v1044
v1045 = R.fn("cg_target_get",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1342 = R.patternArg(A,K,0,"node")
local v1343 = R.patternArg(A,K,1,"ctx")

do
local v1344 = R.get(v1342,R.num("0"))
if R.bin("==",v1344,"var") then
do return R.call(v1043,v1342,v1343) end
end
if R.bin("==",v1344,"field") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v1045,R.get(v1342,R.num("1")),v1343)),", R.atom("),R.call(v1033,R.get(v1342,R.num("2")))),"))") end
end
if R.bin("==",v1344,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v1045,R.get(v1342,R.num("1")),v1343)),", "),R.call(v1043,R.get(v1342,R.num("2")),v1343)),")") end
end
R.call(v297["fail"],"unsupported assignment target")
do return "nil" end

end
return R.None
end end
error("no matching clause for cg_target_get") end)
v1004["cg_target_get"] = v1045
v1046 = R.fn("actor_param_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","ctx"},false,false) then
local v1345 = R.patternArg(A,K,0,"params")
local v1346 = R.patternArg(A,K,1,"ctx")

do
local v1347 = R.list()
for v1348 in R.iter(v1345) do
if true then
local v1349 = v1348

R.call(v1011,v1349,v1347)
end end
local v1350 = R.call(v1025,v1346,v1347)
local v1351 = R.list()
for v1352 in R.iter(v1345) do
if true then
local v1353 = v1352

R.call(P["push_back"],v1351,R.call(v1059,v1353))
end end
local v1354 = R.bin("+",R.bin("+","{",R.call(P["join"],v1351,", ")),"}")
local v1355 = R.list(R.bin("+",R.bin("+","R.patternArgs(A,K,",v1354),",false,false)"))
local v1356 = R.list()
local v1357 = R.list()
local v1358 = R.num("0")
while R.bin("<",v1358,R.call(P["len"],v1345)) do
local v1359 = R.call(v1059,R.get(v1345,v1358))
local v1360 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1358)),", "),v1359),")")
local v1361 = R.call(v1060,R.get(v1345,v1358),v1360,v1357,v1350)
if R.bin("!=",R.get(v1361,R.num("0")),"true") then
R.call(P["push_back"],v1355,R.get(v1361,R.num("0")))
end
for v1362 in R.iter(R.get(v1361,R.num("1"))) do
if true then
local v1363 = v1362

R.call(P["push_back"],v1356,v1363)
end end
v1358 = R.assign(v1358,R.bin("+",v1358,R.num("1")))
end
do return R.list(R.call(P["join"],v1355," and "),v1356,v1350) end

end
return R.None
end end
error("no matching clause for actor_param_code") end)
v1004["actor_param_code"] = v1046
v1047 = R.fn("cg_actor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx","target"},false,false) then
local v1364 = R.patternArg(A,K,0,"lines")
local v1365 = R.patternArg(A,K,1,"node")
local v1366 = R.patternArg(A,K,2,"level")
local v1367 = R.patternArg(A,K,3,"ctx")
local v1368 = R.patternArg(A,K,4,"target")

do
local v1369 = R.get(v1365,R.num("1"))
local v1370 = R.get(v1365,R.num("2"))
local v1371 = R.get(v1365,R.num("3"))
local v1372 = R.get(v1365,R.num("4"))
local v1373 = R.call(v1039,v1366)
local v1374 = R.call(v1039,R.bin("+",v1366,R.num("1")))
local v1375 = R.call(v1039,R.bin("+",v1366,R.num("2")))
local v1376 = R.call(v1039,R.bin("+",v1366,R.num("3")))
local v1377 = R.call(v1046,v1370,v1367)
local v1378 = R.get(v1377,R.num("0"))
local v1379 = R.get(v1377,R.num("1"))
local v1380 = R.get(v1377,R.num("2"))
R.call(P["push_back"],v1364,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1373,v1368)," = R.actor_def("),R.call(v1033,v1369)),", R.fn("),R.call(v1033,R.bin("+",v1369,".init"))),", function(...)"))
R.call(P["push_back"],v1364,R.bin("+",v1374,"local A,K=R.args(...)"))
R.call(P["push_back"],v1364,R.bin("+",v1374,"do local G={}"))
R.call(P["push_back"],v1364,R.bin("+",R.bin("+",R.bin("+",v1374,"if "),v1378)," then"))
for v1381 in R.iter(v1379) do
if true then
local v1382 = v1381

R.call(P["push_back"],v1364,R.bin("+",v1375,v1382))
end end
R.call(P["push_back"],v1364,R.bin("+",v1375,"local _state = R.map(\"\",{})"))
for v1383 in R.iter(v1371) do
if true then
local v1384 = v1383

local v1385 = R.get(v1384,R.num("0"))
local v1386 = R.get(v1384,R.num("1"))
local v1387 = R.call(v1043,R.get(v1384,R.num("2")),v1380)
if R.bin(">",R.call(P["len"],v1386),R.num("0")) then
local v1388 = R.call(v870["type_encode"],v1386,R.call(v1016,v1380,R.num("9")),R.call(v1016,v1380,R.num("7")))
local v1389 = R.call(v870["type_display"],v1386,R.call(v1016,v1380,R.num("9")),R.call(v1016,v1380,R.num("7")))
v1387 = R.assign(v1387,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1387),", "),R.call(v1033,v1388)),", nil, "),R.call(v1033,v1389)),")"))
end
R.call(P["push_back"],v1364,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1375,"R.set(_state, R.atom("),R.call(v1033,v1385)),"), "),v1387),")"))
R.call(v1020,v1380,v1385,R.call(v1027,v1385))
end end
R.call(P["push_back"],v1364,R.bin("+",v1375,"return _state"))
R.call(P["push_back"],v1364,R.bin("+",v1374,"end"))
R.call(P["push_back"],v1364,R.bin("+",v1374,"end"))
R.call(P["push_back"],v1364,R.bin("+",R.bin("+",R.bin("+",v1374,"error("),R.call(v1033,R.bin("+","no matching actor constructor for ",v1369))),")"))
R.call(P["push_back"],v1364,R.bin("+",R.bin("+",R.bin("+",v1373,"end), R.fn("),R.call(v1033,R.bin("+",v1369,".handler"))),", function(_state, _msg)"))
local v1390 = R.call(v1029,v1371)
local v1391 = R.list()
for v1392 in R.iter(v1372) do
if true then
local v1393 = v1392

R.call(v1011,R.get(v1393,R.num("0")),v1391)
if R.bin(">",R.call(P["len"],R.get(v1393,R.num("1"))),R.num("0")) then
R.call(v1012,R.get(R.get(v1393,R.num("1")),R.num("0")),v1391)
end
R.call(v1014,R.get(v1393,R.num("2")),v1390,v1391)
end end
local v1394 = R.call(v1025,v1367,v1391)
R.set(v1394,R.num("16"),v1390)
for v1395 in R.iter(v1390) do
if true then
local v1396 = v1395

R.call(v1020,v1394,v1396,R.call(v1027,v1396))
end end
for v1397 in R.iter(v1372) do
if true then
local v1398 = v1397

local v1399 = R.get(v1398,R.num("0"))
local v1400 = R.get(v1398,R.num("1"))
local v1401 = R.get(v1398,R.num("2"))
local v1402 = R.list()
local v1403 = R.call(v1060,v1399,"_msg",v1402,v1394)
R.call(P["push_back"],v1364,R.bin("+",v1374,"do local G={}"))
R.call(P["push_back"],v1364,R.bin("+",R.bin("+",R.bin("+",v1374,"if "),R.get(v1403,R.num("0")))," then"))
for v1404 in R.iter(R.get(v1403,R.num("1"))) do
if true then
local v1405 = v1404

R.call(P["push_back"],v1364,R.bin("+",v1375,v1405))
end end
if R.bin(">",R.call(P["len"],v1400),R.num("0")) then
R.call(P["push_back"],v1364,R.bin("+",R.bin("+",R.bin("+",v1375,"if "),R.call(v1043,R.get(v1400,R.num("0")),v1394))," then"))
R.call(v1044,v1364,v1401,R.bin("+",v1366,R.num("3")),v1394)
R.call(P["push_back"],v1364,R.bin("+",v1376,"do return R.None end"))
R.call(P["push_back"],v1364,R.bin("+",v1375,"end"))
else
R.call(v1044,v1364,v1401,R.bin("+",v1366,R.num("2")),v1394)
R.call(P["push_back"],v1364,R.bin("+",v1375,"do return R.None end"))
end
R.call(P["push_back"],v1364,R.bin("+",v1374,"end"))
R.call(P["push_back"],v1364,R.bin("+",v1374,"end"))
end end
R.call(P["push_back"],v1364,R.bin("+",R.bin("+",R.bin("+",v1374,"error("),R.call(v1033,R.bin("+",R.bin("+","unhandled actor message for ",v1369),": ")))," .. R.str(_msg))"))
R.call(P["push_back"],v1364,R.bin("+",v1373,"end))"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_actor") end)
v1004["cg_actor"] = v1047
v1048 = R.fn("cg_clause_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","ctx"},false,false) then
local v1406 = R.patternArg(A,K,0,"params")
local v1407 = R.patternArg(A,K,1,"ctx")

do
local v1408 = R.list()
for v1409 in R.iter(v1406) do
if true then
local v1410 = v1409

R.call(P["push_back"],v1408,R.call(v1059,v1410))
end end
local v1411 = R.bin("+",R.bin("+","{",R.call(P["join"],v1408,", ")),"}")
local v1412 = R.list(R.bin("+",R.bin("+","R.patternArgs(A,K,",v1411),",false,false)"))
local v1413 = R.list()
local v1414 = R.list()
local v1415 = R.num("0")
while R.bin("<",v1415,R.call(P["len"],v1406)) do
local v1416 = R.call(v1059,R.get(v1406,v1415))
local v1417 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1415)),", "),v1416),")")
local v1418 = R.call(v1060,R.get(v1406,v1415),v1417,v1414,v1407)
if R.bin("!=",R.get(v1418,R.num("0")),"true") then
R.call(P["push_back"],v1412,R.get(v1418,R.num("0")))
end
for v1419 in R.iter(R.get(v1418,R.num("1"))) do
if true then
local v1420 = v1419

R.call(P["push_back"],v1413,v1420)
end end
v1415 = R.assign(v1415,R.bin("+",v1415,R.num("1")))
end
do return R.list(R.call(P["join"],v1412," and "),v1413) end

end
return R.None
end end
error("no matching clause for cg_clause_params") end)
v1004["cg_clause_params"] = v1048
v1049 = R.fn("cg_handler_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"effect","clause","ctx"},false,false) then
local v1421 = R.patternArg(A,K,0,"effect")
local v1422 = R.patternArg(A,K,1,"clause")
local v1423 = R.patternArg(A,K,2,"ctx")

do
local v1424 = R.get(v1422,R.num("0"))
local v1425 = R.get(v1422,R.num("1"))
local v1426 = R.get(v1422,R.num("2"))
local v1427 = R.get(v1422,R.num("3"))
local v1428 = R.call(v1016,v1423,R.num("16"))
local v1429 = R.list()
for v1430 in R.iter(v1425) do
if true then
local v1431 = v1430

R.call(v1011,v1431,v1429)
end end
if R.bin(">",R.call(P["len"],v1426),R.num("0")) then
R.call(v1012,R.get(v1426,R.num("0")),v1429)
end
R.call(v1014,v1427,v1428,v1429)
local v1432 = R.call(v1025,v1423,v1429)
local v1433 = R.call(v1048,v1425,v1432)
local v1434 = R.get(v1433,R.num("0"))
local v1435 = R.get(v1433,R.num("1"))
local v1436 = R.list(R.bin("+",R.bin("+","R.fn(",R.call(v1033,R.bin("+",R.bin("+",v1421,"."),v1424))),",function(_args,_k) local A,K=_args,_k"))
R.call(P["push_back"],v1436,"    do local G={}")
R.call(P["push_back"],v1436,R.bin("+",R.bin("+","    if ",v1434)," then"))
for v1437 in R.iter(v1435) do
if true then
local v1438 = v1437

R.call(P["push_back"],v1436,R.bin("+","        ",v1438))
end end
if R.bin(">",R.call(P["len"],v1426),R.num("0")) then
R.call(P["push_back"],v1436,R.bin("+",R.bin("+","        if ",R.call(v1043,R.get(v1426,R.num("0")),v1432))," then"))
R.call(v1053,v1436,v1427,R.num("3"),v1432)
R.call(P["push_back"],v1436,"        end")
else
R.call(v1053,v1436,v1427,R.num("2"),v1432)
end
R.call(P["push_back"],v1436,"    end")
R.call(P["push_back"],v1436,"    end")
R.call(P["push_back"],v1436,R.bin("+",R.bin("+","    error(",R.call(v1033,R.bin("+",R.bin("+",R.bin("+","no matching handler clause for ",v1421),"."),v1424))),")"))
R.call(P["push_back"],v1436,"end)")
do return R.call(P["join"],v1436,"\n") end

end
return R.None
end end
error("no matching clause for cg_handler_clause") end)
v1004["cg_handler_clause"] = v1049
v1050 = R.fn("cg_handle_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1439 = R.patternArg(A,K,0,"node")
local v1440 = R.patternArg(A,K,1,"ctx")

do
local v1441 = R.get(v1439,R.num("1"))
local v1442 = R.get(v1439,R.num("2"))
local v1443 = R.get(v1439,R.num("3"))
local v1444 = R.list()
for v1445 in R.iter(v1442) do
if true then
local v1446 = v1445

R.call(P["push_back"],v1444,R.bin("+",R.bin("+",R.bin("+","[",R.call(v1033,R.get(v1446,R.num("0")))),"]="),R.call(v1049,v1441,v1446,v1440)))
end end
local v1447 = R.bin("+",R.bin("+","{",R.call(P["join"],v1444,",")),"}")
local v1448 = R.call(v1016,v1440,R.num("16"))
local v1449 = R.list()
R.call(v1014,v1443,v1448,v1449)
local v1450 = R.call(v1025,v1440,v1449)
local v1451 = R.list()
R.call(v1053,v1451,v1443,R.num("1"),v1450)
local v1452 = R.bin("+",R.bin("+","function()\n",R.call(P["join"],v1451,"\n")),"\nend")
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.handle(",R.call(v1033,v1441)),", "),v1447),", "),v1452),")") end

end
return R.None
end end
error("no matching clause for cg_handle_expr") end)
v1004["cg_handle_expr"] = v1050
v1051 = R.fn("cg_effect_decl",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1453 = R.patternArg(A,K,0,"lines")
local v1454 = R.patternArg(A,K,1,"node")
local v1455 = R.patternArg(A,K,2,"level")
local v1456 = R.patternArg(A,K,3,"ctx")

do
local v1457 = R.get(v1454,R.num("1"))
local v1458 = R.get(v1454,R.num("2"))
local v1459 = R.call(v1023,v1456,"effect")
R.call(v1020,v1456,v1457,v1459)
local v1460 = R.list()
for v1461 in R.iter(v1458) do
if true then
local v1462 = v1461

local v1463 = R.get(v1462,R.num("0"))
R.call(v1020,v1456,v1463,R.bin("+",R.bin("+",R.bin("+",v1459,"["),R.call(v1033,v1463)),"]"))
R.call(P["push_back"],v1460,R.call(v1033,v1463))
end end
R.call(P["push_back"],v1453,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.call(v1039,v1455),"local "),v1459)," = R.effect_group("),R.call(v1033,v1457)),",{"),R.call(P["join"],v1460,",")),"})"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_effect_decl") end)
v1004["cg_effect_decl"] = v1051
v1052 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level","ctx"},false,false) then
local v1464 = R.patternArg(A,K,0,"lines")
local v1465 = R.patternArg(A,K,1,"node")
local v1466 = R.patternArg(A,K,2,"level")
local v1467 = R.patternArg(A,K,3,"ctx")

do
local v1468 = R.call(v1039,v1466)
local v1469 = R.get(v1465,R.num("0"))
if R.bin("==",v1469,"decl") then
if R.bin("==",v1466,R.num("0")) then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"v_"),R.call(v1017,R.get(v1465,R.num("1"))))," = "),R.call(v1043,R.get(v1465,R.num("2")),v1467)))
else
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"local v_"),R.call(v1017,R.get(v1465,R.num("1"))))," = "),R.call(v1043,R.get(v1465,R.num("2")),v1467)))
end
elseif R.bin("==",v1469,"decl_typed") then
local v1470 = R.call(v870["type_encode"],R.get(v1465,R.num("2")),R.call(v1016,v1467,R.num("9")),R.call(v1016,v1467,R.num("7")))
local v1471 = R.call(v870["type_display"],R.get(v1465,R.num("2")),R.call(v1016,v1467,R.num("9")),R.call(v1016,v1467,R.num("7")))
local v1472 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",R.call(v1043,R.get(v1465,R.num("3")),v1467)),","),R.call(v1033,v1470)),",nil,"),R.call(v1033,v1471)),")")
if R.bin("==",v1466,R.num("0")) then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"v_"),R.call(v1017,R.get(v1465,R.num("1"))))," = "),v1472))
else
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"local v_"),R.call(v1017,R.get(v1465,R.num("1"))))," = "),v1472))
end
elseif R.bin("==",v1469,"destructure") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",v1468,"local _destructure = "),R.call(v1043,R.get(v1465,R.num("2")),v1467)))
local v1473 = R.list()
local v1474 = R.call(v1060,R.get(v1465,R.num("1")),"_destructure",v1473,v1467)
if R.bin("!=",R.get(v1474,R.num("0")),"true") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"if not ("),R.get(v1474,R.num("0"))),") then error("),R.call(v1033,"pattern match failed")),") end"))
end
for v1475 in R.iter(R.get(v1474,R.num("1"))) do
if true then
local v1476 = v1475

R.call(P["push_back"],v1464,R.bin("+",v1468,v1476))
end end
elseif R.bin("==",v1469,"labeled") then
R.call(P["push_back"],v1464,R.bin("+",v1468,"do"))
R.call(P["push_back"],v1464,R.bin("+",v1468,"    local unused = (function()"))
local v1477 = R.call(v1026,v1467,R.get(v1465,R.num("1")))
R.call(v1044,v1464,R.get(v1465,R.num("2")),R.bin("+",v1466,R.num("2")),v1477)
R.call(P["push_back"],v1464,R.bin("+",v1468,"    end)()"))
R.call(P["push_back"],v1464,R.bin("+",v1468,"end"))
elseif R.bin("==",v1469,"break_label") then
if R.call(v1030,v1467,R.get(v1465,R.num("1"))) then
R.call(P["push_back"],v1464,R.bin("+",v1468,"do return end"))
else
R.call(v297["fail"],R.bin("+","unknown break label ",R.get(v1465,R.num("1"))))
end
elseif R.bin("==",v1469,"assign") then
local v1478 = R.get(v1465,R.num("1"))
if R.bin("==",R.get(v1478,R.num("0")),"var") then
local v1479 = R.get(v1478,R.num("1"))
if ((not (R.bin(">",R.call(P["len"],v1467),R.num("5")) and R.call(v1006,R.get(v1467,R.num("5")),v1479))) and R.call(v1028,v1467,v1479)) then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"R.set(_state, R.atom("),R.call(v1033,v1479)),"), "),R.call(v1043,R.get(v1465,R.num("2")),v1467)),")"))
else
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"v_"),R.call(v1017,v1479))," = "),R.call(v1043,R.get(v1465,R.num("2")),v1467)))
end
elseif R.bin("==",R.get(v1478,R.num("0")),"index") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"R.set("),R.call(v1045,R.get(v1478,R.num("1")),v1467)),", "),R.call(v1043,R.get(v1478,R.num("2")),v1467)),", "),R.call(v1043,R.get(v1465,R.num("2")),v1467)),")"))
elseif R.bin("==",R.get(v1478,R.num("0")),"field") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"R.set("),R.call(v1045,R.get(v1478,R.num("1")),v1467)),", R.atom("),R.call(v1033,R.get(v1478,R.num("2")))),"), "),R.call(v1043,R.get(v1465,R.num("2")),v1467)),")"))
else
R.call(v297["fail"],"unsupported assignment target")
end
elseif R.bin("==",v1469,"expr") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"do local unused = "),R.call(v1043,R.get(v1465,R.num("1")),v1467))," end"))
elseif R.bin("==",v1469,"return") then
local v1480 = R.call(v1043,R.get(v1465,R.num("1")),v1467)
if R.bin(">",R.call(P["len"],R.call(v1016,v1467,R.num("8"))),R.num("0")) then
local v1481 = R.call(v870["type_encode"],R.get(v1467,R.num("8")),R.call(v1016,v1467,R.num("9")),R.call(v1016,v1467,R.num("7")))
local v1482 = R.call(v870["type_display"],R.get(v1467,R.num("8")),R.call(v1016,v1467,R.num("9")),R.call(v1016,v1467,R.num("7")))
v1480 = R.assign(v1480,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.typed(",v1480),","),R.call(v1033,v1481)),",G,"),R.call(v1033,v1482)),")"))
end
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"do return "),v1480)," end"))
elseif R.bin("==",v1469,"break") then
R.call(P["push_back"],v1464,R.bin("+",v1468,"do break end"))
elseif R.bin("==",v1469,"break_value") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"do _result = "),R.call(v1043,R.get(v1465,R.num("1")),v1467)),"; break end"))
elseif R.bin("==",v1469,"send") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1468,"R.actor_send("),R.call(v1043,R.get(v1465,R.num("1")),v1467)),", "),R.call(v1043,R.get(v1465,R.num("2")),v1467)),")"))
elseif R.bin("==",v1469,"yield") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"emitValue("),R.call(v1043,R.get(v1465,R.num("1")),v1467)),")"))
elseif R.bin("==",v1469,"effect") then
R.call(v1051,v1464,v1465,v1466,v1467)
elseif R.bin("==",v1469,"if") then
local v1483 = R.get(v1465,R.num("1"))
local v1484 = R.get(v1465,R.num("2"))
local v1485 = true
for v1486 in R.iter(v1483) do
if true then
local v1487 = v1486

if v1485 then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"if "),R.call(v1043,R.get(v1487,R.num("0")),v1467))," then"))
v1485 = R.assign(v1485,false)
else
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"elseif "),R.call(v1043,R.get(v1487,R.num("0")),v1467))," then"))
end
R.call(v1044,v1464,R.get(v1487,R.num("1")),R.bin("+",v1466,R.num("1")),v1467)
end end
if R.bin(">",R.call(P["len"],v1484),R.num("0")) then
R.call(P["push_back"],v1464,R.bin("+",v1468,"else"))
R.call(v1044,v1464,v1484,R.bin("+",v1466,R.num("1")),v1467)
end
R.call(P["push_back"],v1464,R.bin("+",v1468,"end"))
elseif R.bin("==",v1469,"while") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"while "),R.call(v1043,R.get(v1465,R.num("1")),v1467))," do"))
R.call(v1044,v1464,R.get(v1465,R.num("2")),R.bin("+",v1466,R.num("1")),v1467)
R.call(P["push_back"],v1464,R.bin("+",v1468,"end"))
elseif R.bin("==",v1469,"for") then
local v1488 = R.call(v1043,R.get(v1465,R.num("2")),v1467)
if (R.bin(">",R.call(P["len"],v1465),R.num("4")) and R.get(v1465,R.num("4"))) then
v1488 = R.assign(v1488,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1488),")"))
end
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"for _item in R.iter("),v1488),") do"))
local v1489 = R.list()
local v1490 = R.call(v1060,R.get(v1465,R.num("1")),"_item",v1489,v1467)
if R.bin("!=",R.get(v1490,R.num("0")),"true") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"    if "),R.get(v1490,R.num("0")))," then"))
for v1491 in R.iter(R.get(v1490,R.num("1"))) do
if true then
local v1492 = v1491

R.call(P["push_back"],v1464,R.bin("+",R.bin("+",v1468,"        "),v1492))
end end
R.call(v1044,v1464,R.get(v1465,R.num("3")),R.bin("+",v1466,R.num("2")),v1467)
R.call(P["push_back"],v1464,R.bin("+",v1468,"    end"))
else
for v1493 in R.iter(R.get(v1490,R.num("1"))) do
if true then
local v1494 = v1493

R.call(P["push_back"],v1464,R.bin("+",R.bin("+",v1468,"    "),v1494))
end end
R.call(v1044,v1464,R.get(v1465,R.num("3")),R.bin("+",v1466,R.num("1")),v1467)
end
R.call(P["push_back"],v1464,R.bin("+",v1468,"end"))
elseif (R.bin("==",v1469,"fun") or R.bin("==",v1469,"op")) then
if R.bin("==",R.get(v1465,R.num("0")),"fun") then
local v1495 = R.bin("+","v_",R.call(v1017,R.get(v1465,R.num("1"))))
R.call(v1010,R.get(v1467,R.num("5")),R.get(v1465,R.num("1")))
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",v1468,"local "),v1495))
R.call(v1071,v1464,v1465,v1495,v1467)
end
elseif R.bin("==",v1469,"mod") then
local v1496 = R.call(v1021,v1467,R.get(v1465,R.num("1")))
if R.bin("==",v1496,"") then
v1496 = R.assign(v1496,R.call(v1023,v1467,"mod"))
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",v1468,"local "),v1496))
end
R.call(v1020,v1467,R.get(v1465,R.num("1")),v1496)
R.call(P["push_back"],v1464,R.bin("+",v1468,"do"))
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"    "),v1496)," = {__module=true}"))
local v1497 = R.list()
R.call(v1013,R.get(v1465,R.num("2")),v1497)
local v1498 = R.call(v1025,v1467,v1497)
R.set(v1498,R.num("12"),R.list())
R.call(v1070,v1464,v1496,R.get(v1465,R.num("2")),R.bin("+",v1466,R.num("1")),v1498)
R.call(P["push_back"],v1464,R.bin("+",v1468,"end"))
elseif R.bin("==",v1469,"actor") then
local v1499 = R.bin("+","v_",R.call(v1017,R.get(v1465,R.num("1"))))
R.call(v1010,R.get(v1467,R.num("5")),R.get(v1465,R.num("1")))
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",v1468,"local "),v1499))
R.call(v1047,v1464,v1465,v1466,v1467,v1499)
elseif R.bin("==",v1469,"use") then
R.call(v1069,R.get(v1465,R.num("1")),v1467)
elseif R.bin("==",v1469,"use_legacy") then
do return R["None"] end
elseif R.bin("==",v1469,"typedef") then
do return R["None"] end
elseif R.bin("==",v1469,"error_stmt") then
R.call(P["push_back"],v1464,R.bin("+",R.bin("+",R.bin("+",v1468,"error("),R.call(v1033,R.bin("+","simp: ",R.get(v1465,R.num("1"))))),")"))
else
R.call(v297["fail"],R.bin("+","unsupported statement ",v1469))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v1004["cg_stmt"] = v1052
v1053 = R.fn("cg_branch_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level","ctx"},false,false) then
local v1500 = R.patternArg(A,K,0,"lines")
local v1501 = R.patternArg(A,K,1,"stmts")
local v1502 = R.patternArg(A,K,2,"level")
local v1503 = R.patternArg(A,K,3,"ctx")

do
local v1504 = R.num("0")
while R.bin("<",v1504,R.call(P["len"],v1501)) do
if (R.bin("==",v1504,R.bin("-",R.call(P["len"],v1501),R.num("1"))) and R.bin("==",R.get(R.get(v1501,v1504),R.num("0")),"expr")) then
R.call(P["push_back"],v1500,R.bin("+",R.bin("+",R.bin("+",R.call(v1039,v1502),"do return "),R.call(v1043,R.get(R.get(v1501,v1504),R.num("1")),v1503))," end"))
else
R.call(v1052,v1500,R.get(v1501,v1504),v1502,v1503)
end
v1504 = R.assign(v1504,R.bin("+",v1504,R.num("1")))
end
R.call(P["push_back"],v1500,R.bin("+",R.call(v1039,v1502),"do return R.None end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_branch_body") end)
v1004["cg_branch_body"] = v1053
v1054 = R.fn("cg_if_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1505 = R.patternArg(A,K,0,"node")
local v1506 = R.patternArg(A,K,1,"ctx")

do
local v1507 = R.list("(function()")
local v1508 = R.get(v1505,R.num("1"))
local v1509 = R.get(v1505,R.num("2"))
local v1510 = true
for v1511 in R.iter(v1508) do
if true then
local v1512 = v1511

if v1510 then
R.call(P["push_back"],v1507,R.bin("+",R.bin("+","    if ",R.call(v1043,R.get(v1512,R.num("0")),v1506))," then"))
v1510 = R.assign(v1510,false)
else
R.call(P["push_back"],v1507,R.bin("+",R.bin("+","    elseif ",R.call(v1043,R.get(v1512,R.num("0")),v1506))," then"))
end
R.call(v1053,v1507,R.get(v1512,R.num("1")),R.num("2"),v1506)
end end
if R.bin(">",R.call(P["len"],v1509),R.num("0")) then
R.call(P["push_back"],v1507,"    else")
R.call(v1053,v1507,v1509,R.num("2"),v1506)
end
R.call(P["push_back"],v1507,"    end")
R.call(P["push_back"],v1507,"    do return R.None end")
R.call(P["push_back"],v1507,"end)()")
do return R.call(P["join"],v1507,"\n") end

end
return R.None
end end
error("no matching clause for cg_if_expr") end)
v1004["cg_if_expr"] = v1054
v1055 = R.fn("cg_match_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1513 = R.patternArg(A,K,0,"node")
local v1514 = R.patternArg(A,K,1,"ctx")

do
local v1515 = R.list("(function()")
local v1516 = R.get(v1513,R.num("1"))
local v1517 = R.call(v1043,R.get(v1516,R.num("0")),v1514)
if R.bin(">",R.call(P["len"],v1516),R.num("1")) then
local v1518 = R.list()
for v1519 in R.iter(v1516) do
if true then
local v1520 = v1519

R.call(P["push_back"],v1518,R.call(v1043,v1520,v1514))
end end
v1517 = R.assign(v1517,R.bin("+",R.bin("+","R.tuple(",R.call(P["join"],v1518,", ")),")"))
end
R.call(P["push_back"],v1515,R.bin("+","    local _match_val = ",v1517))
for v1521 in R.iter(R.get(v1513,R.num("2"))) do
if true then
local v1522 = v1521

local v1523 = R.get(v1522,R.num("0"))
local v1524 = R.get(v1522,R.num("1"))
local v1525 = R.get(v1522,R.num("2"))
local v1526 = R.list()
local v1527 = R.call(v1060,v1523,"_match_val",v1526,v1514)
local v1528 = R.get(v1527,R.num("0"))
local v1529 = R.get(v1527,R.num("1"))
R.call(P["push_back"],v1515,R.bin("+",R.bin("+","    if ",v1528)," then"))
for v1530 in R.iter(v1529) do
if true then
local v1531 = v1530

R.call(P["push_back"],v1515,R.bin("+","        ",v1531))
end end
if R.bin(">",R.call(P["len"],v1524),R.num("0")) then
R.call(P["push_back"],v1515,R.bin("+",R.bin("+","        if ",R.call(v1043,R.get(v1524,R.num("0")),v1514))," then"))
R.call(v1053,v1515,v1525,R.num("3"),v1514)
R.call(P["push_back"],v1515,"        end")
else
R.call(v1053,v1515,v1525,R.num("2"),v1514)
end
R.call(P["push_back"],v1515,"    end")
end end
R.call(P["push_back"],v1515,"    do return R.None end")
R.call(P["push_back"],v1515,"end)()")
do return R.call(P["join"],v1515,"\n") end

end
return R.None
end end
error("no matching clause for cg_match_expr") end)
v1004["cg_match_expr"] = v1055
v1056 = R.fn("cg_loop_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","ctx"},false,false) then
local v1532 = R.patternArg(A,K,0,"node")
local v1533 = R.patternArg(A,K,1,"ctx")

do
local v1534 = R.list("(function()","    local _result = R.None")
local v1535 = R.get(v1532,R.num("1"))
local v1536 = R.get(v1532,R.num("2"))
local v1537 = R.get(v1532,R.num("3"))
local v1538 = R.get(v1532,R.num("4"))
local v1539 = R.get(v1532,R.num("5"))
if R.bin("==",v1535,"while") then
R.call(P["push_back"],v1534,R.bin("+",R.bin("+","    while ",R.call(v1043,v1536,v1533))," do"))
R.call(v1044,v1534,v1539,R.num("2"),v1533)
R.call(P["push_back"],v1534,"    end")
elseif R.bin("==",v1535,"loop") then
R.call(P["push_back"],v1534,"    while true do")
R.call(v1044,v1534,v1539,R.num("2"),v1533)
R.call(P["push_back"],v1534,"    end")
else
local v1540 = R.call(v1043,v1538,v1533)
if R.bin("==",v1535,"efor") then
v1540 = R.assign(v1540,R.bin("+",R.bin("+","R.call(P[\"enumerate\"],",v1540),")"))
end
R.call(P["push_back"],v1534,R.bin("+",R.bin("+","    for _item in R.iter(",v1540),") do"))
local v1541 = R.list()
local v1542 = R.call(v1060,v1537,"_item",v1541,v1533)
local v1543 = R.get(v1542,R.num("0"))
local v1544 = R.get(v1542,R.num("1"))
if R.bin("!=",v1543,"true") then
R.call(P["push_back"],v1534,R.bin("+",R.bin("+","        if ",v1543)," then"))
for v1545 in R.iter(v1544) do
if true then
local v1546 = v1545

R.call(P["push_back"],v1534,R.bin("+","            ",v1546))
end end
R.call(v1044,v1534,v1539,R.num("3"),v1533)
R.call(P["push_back"],v1534,"        end")
else
for v1547 in R.iter(v1544) do
if true then
local v1548 = v1547

R.call(P["push_back"],v1534,R.bin("+","        ",v1548))
end end
R.call(v1044,v1534,v1539,R.num("2"),v1533)
end
R.call(P["push_back"],v1534,"    end")
end
R.call(P["push_back"],v1534,"    do return _result end")
R.call(P["push_back"],v1534,"end)()")
do return R.call(P["join"],v1534,"\n") end

end
return R.None
end end
error("no matching clause for cg_loop_expr") end)
v1004["cg_loop_expr"] = v1056
v1057 = R.fn("seen_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"seen","name"},false,false) then
local v1549 = R.patternArg(A,K,0,"seen")
local v1550 = R.patternArg(A,K,1,"name")

do
for v1551 in R.iter(v1549) do
if true then
local v1552 = v1551

if R.bin("==",R.get(v1552,R.num("0")),v1550) then
do return R.get(v1552,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for seen_find") end)
v1004["seen_find"] = v1057
v1058 = R.fn("unwrap_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1553 = R.patternArg(A,K,0,"pat")

do
if R.bin("==",R.get(v1553,R.num("0")),"pann") then
do return R.call(v1058,R.get(v1553,R.num("1"))) end
end
do return v1553 end

end
return R.None
end end
error("no matching clause for unwrap_pattern") end)
v1004["unwrap_pattern"] = v1058
v1059 = R.fn("pat_arg_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat"},false,false) then
local v1554 = R.patternArg(A,K,0,"pat")

do
local v1555 = R.call(v1058,v1554)
if R.bin("==",R.get(v1555,R.num("0")),"pvar") then
do return R.call(v1033,R.get(v1555,R.num("1"))) end
end
do return "false" end

end
return R.None
end end
error("no matching clause for pat_arg_name") end)
v1004["pat_arg_name"] = v1059
v1060 = R.fn("pat_code",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","val","seen","ctx"},false,false) then
local v1556 = R.patternArg(A,K,0,"pat")
local v1557 = R.patternArg(A,K,1,"val")
local v1558 = R.patternArg(A,K,2,"seen")
local v1559 = R.patternArg(A,K,3,"ctx")

do
local v1560 = R.get(v1556,R.num("0"))
if R.bin("==",v1560,"pann") then
local v1561 = R.call(v870["type_encode"],R.get(v1556,R.num("2")),R.call(v1016,v1559,R.num("9")),R.call(v1016,v1559,R.num("7")))
local v1562 = R.call(v1060,R.get(v1556,R.num("1")),v1557,v1558,v1559)
local v1563 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternTyped(",v1557),", "),R.call(v1033,v1561)),", G)")
if R.bin("!=",R.get(v1562,R.num("0")),"true") then
v1563 = R.assign(v1563,R.bin("+",R.bin("+",v1563," and "),R.get(v1562,R.num("0"))))
end
do return R.list(v1563,R.get(v1562,R.num("1"))) end
end
if R.bin("==",v1560,"pwild") then
do return R.list("true",R.list()) end
end
if R.bin("==",v1560,"pvar") then
local v1564 = R.get(v1556,R.num("1"))
local v1565 = R.call(v1057,v1558,v1564)
if R.bin("!=",v1565,"") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1557),", "),v1565),")"),R.list()) end
end
R.call(P["push_back"],v1558,R.list(v1564,v1557))
do return R.list("true",R.list(R.bin("+",R.bin("+",R.bin("+","local v_",R.call(v1017,v1564))," = "),v1557))) end
end
if R.bin("==",v1560,"plit") then
do return R.list(R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.eq(",v1557),", "),R.call(v1043,R.get(v1556,R.num("1")),v1559)),")"),R.list()) end
end
if R.bin("==",v1560,"pprefix") then
local v1566 = R.call(v1043,R.get(v1556,R.num("1")),v1559)
local v1567 = R.call(v1060,R.get(v1556,R.num("2")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternAfter(",v1557),", "),v1566),")"),v1558,v1559)
local v1568 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternPrefix(",v1557),", "),v1566),")")
if R.bin("!=",R.get(v1567,R.num("0")),"true") then
v1568 = R.assign(v1568,R.bin("+",R.bin("+",v1568," and "),R.get(v1567,R.num("0"))))
end
do return R.list(v1568,R.get(v1567,R.num("1"))) end
end
if R.bin("==",v1560,"plist") then
local v1569 = R.get(v1556,R.num("1"))
local v1570 = R.get(v1556,R.num("2"))
local v1571 = R.list()
local v1572 = R.list()
if R.bin(">",R.call(P["len"],v1570),R.num("0")) then
R.call(P["push_back"],v1571,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternList(",v1557),", "),R.call(R["str"],R.call(P["len"],v1569))),")"))
else
R.call(P["push_back"],v1571,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1557),", "),R.call(v1033,"List")),", "),R.call(R["str"],R.call(P["len"],v1569))),")"))
end
R.call(P["push_back"],v1571,R.bin("+",R.bin("+","R.patternShape(",v1557),", false)"))
local v1573 = R.num("0")
for v1574 in R.iter(v1569) do
if true then
local v1575 = v1574

local v1576 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1557),", "),R.call(R["str"],v1573)),")")
local v1577 = R.call(v1060,v1575,v1576,v1558,v1559)
if R.bin("!=",R.get(v1577,R.num("0")),"true") then
R.call(P["push_back"],v1571,R.get(v1577,R.num("0")))
end
for v1578 in R.iter(R.get(v1577,R.num("1"))) do
if true then
local v1579 = v1578

R.call(P["push_back"],v1572,v1579)
end end
v1573 = R.assign(v1573,R.bin("+",v1573,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1570),R.num("0")) then
local v1580 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternRest(",v1557),", "),R.call(R["str"],R.call(P["len"],v1569))),")")
local v1581 = R.call(v1060,R.get(v1570,R.num("0")),v1580,v1558,v1559)
if R.bin("!=",R.get(v1581,R.num("0")),"true") then
R.call(P["push_back"],v1571,R.get(v1581,R.num("0")))
end
for v1582 in R.iter(R.get(v1581,R.num("1"))) do
if true then
local v1583 = v1582

R.call(P["push_back"],v1572,v1583)
end end
end
do return R.list(R.call(P["join"],v1571," and "),v1572) end
end
if (R.bin("==",v1560,"ptag") or R.bin("==",v1560,"ptuple")) then
local v1584 = "Tuple"
local v1585 = false
if R.bin("==",v1560,"ptag") then
v1584 = R.assign(v1584,R.get(v1556,R.num("1")))
v1585 = R.assign(v1585,true)
end
local v1586 = R.list()
if R.bin("==",v1560,"ptag") then
v1586 = R.assign(v1586,R.get(v1556,R.num("2")))
else
v1586 = R.assign(v1586,R.get(v1556,R.num("1")))
end
local v1587 = R.list()
local v1588 = R.list()
R.call(P["push_back"],v1587,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.is(",v1557),", "),R.call(v1033,v1584)),", "),R.call(R["str"],R.call(P["len"],v1586))),")"))
if v1585 then
R.call(P["push_back"],v1587,R.bin("+",R.bin("+","R.patternShape(",v1557),", true)"))
else
R.call(P["push_back"],v1587,R.bin("+",R.bin("+","R.patternShape(",v1557),", false)"))
end
local v1589 = R.num("0")
for v1590 in R.iter(v1586) do
if true then
local v1591 = v1590

local v1592 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1557),", "),R.call(R["str"],v1589)),")")
local v1593 = R.call(v1060,v1591,v1592,v1558,v1559)
if R.bin("!=",R.get(v1593,R.num("0")),"true") then
R.call(P["push_back"],v1587,R.get(v1593,R.num("0")))
end
for v1594 in R.iter(R.get(v1593,R.num("1"))) do
if true then
local v1595 = v1594

R.call(P["push_back"],v1588,v1595)
end end
v1589 = R.assign(v1589,R.bin("+",v1589,R.num("1")))
end end
do return R.list(R.call(P["join"],v1587," and "),v1588) end
end
if R.bin("==",v1560,"pmap") then
local v1596 = R.get(v1556,R.num("1"))
local v1597 = R.get(v1556,R.num("2"))
local v1598 = R.get(v1556,R.num("3"))
local v1599 = R.list()
local v1600 = R.list()
R.call(P["push_back"],v1599,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternMap(",v1557),", "),R.call(v1033,v1596)),")"))
local v1601 = R.num("0")
while R.bin("<",v1601,R.call(P["len"],v1597)) do
local v1602 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",v1557),", "),R.call(v1043,R.get(v1597,v1601),v1559)),")")
R.call(P["push_back"],v1599,R.bin("+",v1602," ~= nil"))
local v1603 = R.call(v1060,R.get(v1598,v1601),v1602,v1558,v1559)
if R.bin("!=",R.get(v1603,R.num("0")),"true") then
R.call(P["push_back"],v1599,R.get(v1603,R.num("0")))
end
for v1604 in R.iter(R.get(v1603,R.num("1"))) do
if true then
local v1605 = v1604

R.call(P["push_back"],v1600,v1605)
end end
v1601 = R.assign(v1601,R.bin("+",v1601,R.num("1")))
end
do return R.list(R.call(P["join"],v1599," and "),v1600) end
end
do return R.list("true",R.list()) end

end
return R.None
end end
error("no matching clause for pat_code") end)
v1004["pat_code"] = v1060
v1061 = R.fn("stmts_have_yield",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1606 = R.patternArg(A,K,0,"stmts")

do
for v1607 in R.iter(v1606) do
if true then
local v1608 = v1607

local v1609 = R.get(v1608,R.num("0"))
if R.bin("==",v1609,"yield") then
do return true end
end
if R.bin("==",v1609,"if") then
for v1610 in R.iter(R.get(v1608,R.num("1"))) do
if true then
local v1611 = v1610

if R.call(v1061,R.get(v1611,R.num("1"))) then
do return true end
end
end end
if R.call(v1061,R.get(v1608,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1609,"while") then
if R.call(v1061,R.get(v1608,R.num("2"))) then
do return true end
end
elseif R.bin("==",v1609,"for") then
if R.call(v1061,R.get(v1608,R.num("3"))) then
do return true end
end
elseif R.bin("==",v1609,"labeled") then
if R.call(v1061,R.get(v1608,R.num("2"))) then
do return true end
end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for stmts_have_yield") end)
v1004["stmts_have_yield"] = v1061
v1062 = R.fn("cg_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","clause","level","ctx"},false,false) then
local v1612 = R.patternArg(A,K,0,"lines")
local v1613 = R.patternArg(A,K,1,"clause")
local v1614 = R.patternArg(A,K,2,"level")
local v1615 = R.patternArg(A,K,3,"ctx")

do
local v1616 = R.get(v1613,R.num("0"))
local v1617 = R.get(v1613,R.num("2"))
local v1618 = R.get(v1613,R.num("3"))
local v1619 = R.list()
local v1620 = R.list()
if R.bin(">",R.call(P["len"],v1613),R.num("6")) then
v1619 = R.assign(v1619,R.get(v1613,R.num("6")))
end
if R.bin(">",R.call(P["len"],v1613),R.num("7")) then
v1620 = R.assign(v1620,R.get(v1613,R.num("7")))
end
local v1621 = R.list()
for v1622 in R.iter(v1616) do
if true then
local v1623 = v1622

R.call(P["push_back"],v1621,R.call(v1059,v1623))
end end
local v1624 = R.bin("+",R.bin("+","{",R.call(P["join"],v1621,", ")),"}")
local v1625 = R.list()
local v1626 = R.list()
local v1627 = R.list()
local v1628 = "false"
if R.bin(">",R.call(P["len"],v1619),R.num("0")) then
v1628 = R.assign(v1628,"true")
end
local v1629 = "false"
if R.bin(">",R.call(P["len"],v1620),R.num("0")) then
v1629 = R.assign(v1629,"true")
end
R.call(P["push_back"],v1625,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArgs(A,K,",v1624),","),v1628),","),v1629),")"))
local v1630 = R.num("0")
for v1631 in R.iter(v1616) do
if true then
local v1632 = v1631

local v1633 = R.call(v1059,v1632)
local v1634 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1630)),", "),v1633),")")
local v1635 = R.call(v1060,v1632,v1634,v1627,v1615)
if R.bin("!=",R.get(v1635,R.num("0")),"true") then
R.call(P["push_back"],v1625,R.get(v1635,R.num("0")))
end
for v1636 in R.iter(R.get(v1635,R.num("1"))) do
if true then
local v1637 = v1636

R.call(P["push_back"],v1626,v1637)
end end
v1630 = R.assign(v1630,R.bin("+",v1630,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v1619),R.num("0")) then
local v1638 = R.call(v1060,v1619,R.bin("+",R.bin("+","R.patternRest(A,",R.call(R["str"],R.call(P["len"],v1616))),")"),v1627,v1615)
if R.bin("!=",R.get(v1638,R.num("0")),"true") then
R.call(P["push_back"],v1625,R.get(v1638,R.num("0")))
end
for v1639 in R.iter(R.get(v1638,R.num("1"))) do
if true then
local v1640 = v1639

R.call(P["push_back"],v1626,v1640)
end end
end
if R.bin(">",R.call(P["len"],v1620),R.num("0")) then
local v1641 = R.call(v1060,v1620,R.bin("+",R.bin("+","R.patternKeys(K,",v1624),")"),v1627,v1615)
if R.bin("!=",R.get(v1641,R.num("0")),"true") then
R.call(P["push_back"],v1625,R.get(v1641,R.num("0")))
end
for v1642 in R.iter(R.get(v1641,R.num("1"))) do
if true then
local v1643 = v1642

R.call(P["push_back"],v1626,v1643)
end end
end
local v1644 = R.call(v1039,v1614)
local v1645 = R.call(v1039,R.bin("+",v1614,R.num("1")))
local v1646 = R.call(v1039,R.bin("+",v1614,R.num("2")))
R.call(P["push_back"],v1612,R.bin("+",v1644,"do"))
R.call(P["push_back"],v1612,R.bin("+",v1645,"local G={}"))
R.call(P["push_back"],v1612,R.bin("+",R.bin("+",R.bin("+",v1645,"if "),R.call(P["join"],v1625," and "))," then"))
for v1647 in R.iter(v1626) do
if true then
local v1648 = v1647

R.call(P["push_back"],v1612,R.bin("+",v1646,v1648))
end end
if R.call(v1061,v1618) then
if R.bin(">",R.call(P["len"],v1617),R.num("0")) then
R.call(P["push_back"],v1612,R.bin("+",R.bin("+",R.bin("+",v1646,"if "),R.call(v1043,R.get(v1617,R.num("0")),v1615))," then"))
R.call(P["push_back"],v1612,R.bin("+",R.call(v1039,R.bin("+",v1614,R.num("3"))),"return R.generator(function(emitValue)"))
R.call(v1044,v1612,v1618,R.bin("+",v1614,R.num("4")),v1615)
R.call(P["push_back"],v1612,R.bin("+",R.call(v1039,R.bin("+",v1614,R.num("3"))),"end)"))
R.call(P["push_back"],v1612,R.bin("+",v1646,"end"))
R.call(P["push_back"],v1612,R.bin("+",v1646,"do return R.None end"))
else
R.call(P["push_back"],v1612,R.bin("+",v1646,"return R.generator(function(emitValue)"))
R.call(v1044,v1612,v1618,R.bin("+",v1614,R.num("3")),v1615)
R.call(P["push_back"],v1612,R.bin("+",v1646,"end)"))
end
elseif R.bin(">",R.call(P["len"],v1617),R.num("0")) then
R.call(P["push_back"],v1612,R.bin("+",R.bin("+",R.bin("+",v1646,"if "),R.call(v1043,R.get(v1617,R.num("0")),v1615))," then"))
R.call(v1044,v1612,v1618,R.bin("+",v1614,R.num("3")),v1615)
R.call(P["push_back"],v1612,R.bin("+",R.call(v1039,R.bin("+",v1614,R.num("3"))),"do return R.None end"))
R.call(P["push_back"],v1612,R.bin("+",v1646,"end"))
else
R.call(v1044,v1612,v1618,R.bin("+",v1614,R.num("2")),v1615)
R.call(P["push_back"],v1612,R.bin("+",v1646,"do return R.None end"))
end
R.call(P["push_back"],v1612,R.bin("+",v1645,"end"))
R.call(P["push_back"],v1612,R.bin("+",v1644,"end"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_clause") end)
v1004["cg_clause"] = v1062
v1063 = R.fn("cg_wrappers",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","name","clause","level","ctx"},false,false) then
local v1649 = R.patternArg(A,K,0,"lines")
local v1650 = R.patternArg(A,K,1,"name")
local v1651 = R.patternArg(A,K,2,"clause")
local v1652 = R.patternArg(A,K,3,"level")
local v1653 = R.patternArg(A,K,4,"ctx")

do
local v1654 = R.get(v1651,R.num("0"))
local v1655 = R.get(v1651,R.num("1"))
local v1656 = R.call(P["len"],v1654)
local v1657 = R.neg(R.num("1"))
local v1658 = R.num("0")
while R.bin("<",v1658,v1656) do
if (R.bin(">",R.call(P["len"],R.get(v1655,v1658)),R.num("0")) and R.bin("<",v1657,R.num("0"))) then
v1657 = R.assign(v1657,v1658)
end
v1658 = R.assign(v1658,R.bin("+",v1658,R.num("1")))
end
if R.bin("<",v1657,R.num("0")) then
do return R["None"] end
end
local v1659 = v1657
while R.bin("<",v1659,v1656) do
local v1660 = R.list()
local v1661 = R.num("0")
while R.bin("<",v1661,v1659) do
R.call(P["push_back"],v1660,R.call(v1059,R.get(v1654,v1661)))
v1661 = R.assign(v1661,R.bin("+",v1661,R.num("1")))
end
local v1662 = R.bin("+",R.bin("+","{",R.call(P["join"],v1660,", ")),"}")
local v1663 = R.list()
local v1664 = R.list()
local v1665 = R.list()
R.call(P["push_back"],v1663,R.bin("+",R.bin("+","R.patternArgs(A,K,",v1662),",false,false)"))
v1661 = R.assign(v1661,R.num("0"))
while R.bin("<",v1661,v1659) do
local v1666 = R.call(v1059,R.get(v1654,v1661))
local v1667 = R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1661)),", "),v1666),")")
local v1668 = R.call(v1060,R.get(v1654,v1661),v1667,v1665,v1653)
if R.bin("!=",R.get(v1668,R.num("0")),"true") then
R.call(P["push_back"],v1663,R.get(v1668,R.num("0")))
end
for v1669 in R.iter(R.get(v1668,R.num("1"))) do
if true then
local v1670 = v1669

R.call(P["push_back"],v1664,v1670)
end end
v1661 = R.assign(v1661,R.bin("+",v1661,R.num("1")))
end
local v1671 = R.call(v1039,v1652)
local v1672 = R.call(v1039,R.bin("+",v1652,R.num("1")))
local v1673 = R.call(v1039,R.bin("+",v1652,R.num("2")))
R.call(P["push_back"],v1649,R.bin("+",v1671,"do"))
R.call(P["push_back"],v1649,R.bin("+",v1672,"local G={}"))
R.call(P["push_back"],v1649,R.bin("+",R.bin("+",R.bin("+",v1672,"if "),R.call(P["join"],v1663," and "))," then"))
for v1674 in R.iter(v1664) do
if true then
local v1675 = v1674

R.call(P["push_back"],v1649,R.bin("+",v1673,v1675))
end end
local v1676 = R.list()
v1661 = R.assign(v1661,R.num("0"))
while R.bin("<",v1661,v1659) do
local v1677 = R.call(v1059,R.get(v1654,v1661))
R.call(P["push_back"],v1676,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.patternArg(A,K,",R.call(R["str"],v1661)),", "),v1677),")"))
v1661 = R.assign(v1661,R.bin("+",v1661,R.num("1")))
end
local v1678 = v1659
while R.bin("<",v1678,v1656) do
local v1679 = R.call(v1058,R.get(v1654,v1678))
if R.bin("!=",R.get(v1679,R.num("0")),"pvar") then
R.call(v297["fail"],"default parameter must be a simple name")
end
local v1680 = R.get(v1679,R.num("1"))
local v1681 = R.call(v1043,R.get(R.get(v1655,v1678),R.num("0")),v1653)
R.call(P["push_back"],v1649,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1673,"local v_"),R.call(v1017,v1680))," = "),v1681))
R.call(P["push_back"],v1676,R.bin("+","v_",R.call(v1017,v1680)))
v1678 = R.assign(v1678,R.bin("+",v1678,R.num("1")))
end
local v1682 = R.bin("+","R.call(",v1650)
if R.bin(">",R.call(P["len"],v1676),R.num("0")) then
v1682 = R.assign(v1682,R.bin("+",R.bin("+",v1682,", "),R.call(P["join"],v1676,", ")))
end
v1682 = R.assign(v1682,R.bin("+",v1682,")"))
R.call(P["push_back"],v1649,R.bin("+",R.bin("+",R.bin("+",v1673,"do return "),v1682)," end"))
R.call(P["push_back"],v1649,R.bin("+",v1672,"end"))
R.call(P["push_back"],v1649,R.bin("+",v1671,"end"))
v1659 = R.assign(v1659,R.bin("+",v1659,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_wrappers") end)
v1004["cg_wrappers"] = v1063
v1064 = R.fn("collect_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1683 = R.patternArg(A,K,0,"stmts")

do
local v1684 = R.list()
for v1685 in R.iter(v1683) do
if true then
local v1686 = v1685

if R.bin("==",R.get(v1686,R.num("0")),"typedef") then
R.call(P["push_back"],v1684,R.list(R.get(v1686,R.num("1")),R.get(v1686,R.num("2")),R.call(v870["normalize_type_tokens"],R.get(v1686,R.num("3")))))
end
end end
do return v1684 end

end
return R.None
end end
error("no matching clause for collect_aliases") end)
v1004["collect_aliases"] = v1064
v1065 = R.fn("clause_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","clause"},false,false) then
local v1687 = R.patternArg(A,K,0,"ctx")
local v1688 = R.patternArg(A,K,1,"clause")

do
local v1689 = R.list()
for v1690 in R.iter(R.get(v1688,R.num("0"))) do
if true then
local v1691 = v1690

R.call(v1011,v1691,v1689)
end end
for v1692 in R.iter(R.get(v1688,R.num("1"))) do
if true then
local v1693 = v1692

if R.bin(">",R.call(P["len"],v1693),R.num("0")) then
R.call(v1012,R.get(v1693,R.num("0")),v1689)
end
end end
R.call(v1013,R.get(v1688,R.num("3")),v1689)
local v1694 = R.call(v1025,v1687,v1689)
if R.bin(">",R.call(P["len"],v1688),R.num("5")) then
R.set(v1694,R.num("7"),R.get(v1688,R.num("5")))
else
R.set(v1694,R.num("7"),R.list())
end
if R.bin(">",R.call(P["len"],v1688),R.num("4")) then
R.set(v1694,R.num("8"),R.get(v1688,R.num("4")))
else
R.set(v1694,R.num("8"),R.list())
end
do return v1694 end

end
return R.None
end end
error("no matching clause for clause_ctx") end)
v1004["clause_ctx"] = v1065
v1066 = R.fn("collect_export_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","out"},false,false) then
local v1695 = R.patternArg(A,K,0,"pat")
local v1696 = R.patternArg(A,K,1,"out")

do
local v1697 = R.get(v1695,R.num("0"))
if R.bin("==",v1697,"pann") then
R.call(v1066,R.get(v1695,R.num("1")),v1696)
elseif R.bin("==",v1697,"pvar") then
if ((R.bin("!=",R.get(v1695,R.num("1")),"_") and (not R.call(v1018,R.get(v1695,R.num("1"))))) and (not R.call(v1006,v1696,R.get(v1695,R.num("1"))))) then
R.call(P["push_back"],v1696,R.get(v1695,R.num("1")))
end
elseif ((R.bin("==",v1697,"plist") or R.bin("==",v1697,"ptuple")) or R.bin("==",v1697,"ptag")) then
local v1698 = R.get(v1695,R.num("1"))
if R.bin("==",v1697,"ptag") then
v1698 = R.assign(v1698,R.get(v1695,R.num("2")))
end
for v1699 in R.iter(v1698) do
if true then
local v1700 = v1699

R.call(v1066,v1700,v1696)
end end
if (R.bin("==",v1697,"plist") and R.bin(">",R.call(P["len"],v1695),R.num("2"))) then
for v1701 in R.iter(R.get(v1695,R.num("2"))) do
if true then
local v1702 = v1701

R.call(v1066,v1702,v1696)
end end
end
elseif R.bin("==",v1697,"pmap") then
for v1703 in R.iter(R.get(v1695,R.num("3"))) do
if true then
local v1704 = v1703

R.call(v1066,v1704,v1696)
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_export_pattern") end)
v1004["collect_export_pattern"] = v1066
v1067 = R.fn("collect_export_names",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v1705 = R.patternArg(A,K,0,"stmts")

do
local v1706 = R.list()
for v1707 in R.iter(v1705) do
if true then
local v1708 = v1707

local v1709 = R.get(v1708,R.num("0"))
if (((((R.bin("==",v1709,"fun") or R.bin("==",v1709,"actor")) or R.bin("==",v1709,"effect")) or R.bin("==",v1709,"mod")) or R.bin("==",v1709,"decl")) or R.bin("==",v1709,"decl_typed")) then
if ((not R.call(v1018,R.get(v1708,R.num("1")))) and (not R.call(v1006,v1706,R.get(v1708,R.num("1"))))) then
R.call(P["push_back"],v1706,R.get(v1708,R.num("1")))
end
elseif R.bin("==",v1709,"destructure") then
local v1710 = R.list()
R.call(v1066,R.get(v1708,R.num("1")),v1710)
for v1711 in R.iter(v1710) do
if true then
local v1712 = v1711

if (not R.call(v1006,v1706,v1712)) then
R.call(P["push_back"],v1706,v1712)
end
end end
end
end end
do return v1706 end

end
return R.None
end end
error("no matching clause for collect_export_names") end)
v1004["collect_export_names"] = v1067
v1068 = R.fn("collect_module_exports",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","path","out"},false,false) then
local v1713 = R.patternArg(A,K,0,"stmts")
local v1714 = R.patternArg(A,K,1,"path")
local v1715 = R.patternArg(A,K,2,"out")

do
R.set(v1715,v1714,R.call(v1067,v1713))
for v1716 in R.iter(v1713) do
if true then
local v1717 = v1716

if R.bin("==",R.get(v1717,R.num("0")),"mod") then
R.call(v1068,R.get(v1717,R.num("2")),R.bin("+",R.bin("+",v1714,"."),R.get(v1717,R.num("1"))),v1715)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_module_exports") end)
v1004["collect_module_exports"] = v1068
v1069 = R.fn("resolve_use_segments",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"segments","ctx"},false,false) then
local v1718 = R.patternArg(A,K,0,"segments")
local v1719 = R.patternArg(A,K,1,"ctx")

do
if R.bin("==",R.call(P["len"],v1718),R.num("0")) then
do return R["None"] end
end
local v1720 = R.get(R.get(v1718,R.num("0")),R.num("1"))
local v1721 = ""
if R.bin("==",v1720,"FunTools") then
v1721 = R.assign(v1721,"R[\"FunTools\"]")
else
v1721 = R.assign(v1721,R.call(v1019,v1719,v1720))
if R.bin("==",v1721,"") then
R.call(v297["fail"],R.bin("+","unknown module ",v1720))
end
end
if (R.bin("==",R.call(P["len"],v1718),R.num("1")) and R.bin("!=",v1720,"FunTools")) then
do return R["None"] end
end
local v1722 = v1720
local v1723 = R.call(v1024,v1719)
local v1724 = R.num("1")
while R.bin("<",v1724,R.call(P["len"],v1718)) do
local v1725 = R.get(v1718,v1724)
local v1726 = R.get(v1725,R.num("0"))
if R.bin("==",v1726,"name") then
v1722 = R.assign(v1722,R.bin("+",R.bin("+",v1722,"."),R.get(v1725,R.num("1"))))
if R.bin("==",v1724,R.bin("-",R.call(P["len"],v1718),R.num("1"))) then
R.call(v1020,v1719,R.get(v1725,R.num("1")),R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1721),", "),R.call(v1033,R.get(v1725,R.num("1")))),")"))
else
v1721 = R.assign(v1721,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1721),", "),R.call(v1033,R.get(v1725,R.num("1")))),")"))
end
elseif R.bin("==",v1726,"group") then
for v1727 in R.iter(R.get(v1725,R.num("1"))) do
if true then
local v1728 = v1727

R.call(v1020,v1719,v1728,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1721),", "),R.call(v1033,v1728)),")"))
end end
elseif R.bin("==",v1726,"all") then
if (not R.call(P["has_key"],v1723,v1722)) then
R.call(v297["fail"],R.bin("+","use ... is not supported for module ",v1722))
end
for v1729 in R.iter(R.get(v1723,v1722)) do
if true then
local v1730 = v1729

R.call(v1020,v1719,v1730,R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.field(",v1721),", "),R.call(v1033,v1730)),")"))
end end
end
v1724 = R.assign(v1724,R.bin("+",v1724,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for resolve_use_segments") end)
v1004["resolve_use_segments"] = v1069
v1070 = R.fn("cg_module_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","table_var","body","level","ctx"},false,false) then
local v1731 = R.patternArg(A,K,0,"lines")
local v1732 = R.patternArg(A,K,1,"table_var")
local v1733 = R.patternArg(A,K,2,"body")
local v1734 = R.patternArg(A,K,3,"level")
local v1735 = R.patternArg(A,K,4,"ctx")

do
local v1736 = R.call(v1039,v1734)
local v1737 = R.list()
for v1738 in R.iter(v1733) do
if true then
local v1739 = v1738

if R.bin("==",R.get(v1739,R.num("0")),"fun") then
local v1740 = R.call(v1023,v1735,"fn")
R.call(v1020,v1735,R.get(v1739,R.num("1")),v1740)
R.call(P["push_back"],v1737,R.bin("+","local ",v1740))
elseif R.bin("==",R.get(v1739,R.num("0")),"actor") then
local v1741 = R.call(v1023,v1735,"fn")
R.call(v1020,v1735,R.get(v1739,R.num("1")),v1741)
R.call(P["push_back"],v1737,R.bin("+","local ",v1741))
elseif R.bin("==",R.get(v1739,R.num("0")),"mod") then
local v1742 = R.call(v1023,v1735,"mod")
R.call(v1020,v1735,R.get(v1739,R.num("1")),v1742)
R.call(v1022,v1735,R.get(v1739,R.num("1")),v1742)
R.call(P["push_back"],v1737,R.bin("+","local ",v1742))
end
end end
local v1743 = R.call(v1015,R.call(v1016,v1735,R.num("9")))
for v1744 in R.iter(R.call(v1064,v1733)) do
if true then
local v1745 = v1744

R.call(P["push_back"],v1743,v1745)
end end
R.set(v1735,R.num("9"),v1743)
for v1746 in R.iter(v1733) do
if true then
local v1747 = v1746

if R.bin("==",R.get(v1747,R.num("0")),"use") then
R.call(v1069,R.get(v1747,R.num("1")),v1735)
end
end end
for v1748 in R.iter(v1737) do
if true then
local v1749 = v1748

R.call(P["push_back"],v1731,R.bin("+",v1736,v1749))
end end
for v1750 in R.iter(v1733) do
if true then
local v1751 = v1750

local v1752 = R.get(v1751,R.num("0"))
if R.bin("==",v1752,"fun") then
local v1753 = R.call(v1019,v1735,R.get(v1751,R.num("1")))
R.call(v1071,v1731,v1751,v1753,v1735)
if (not R.call(v1018,R.get(v1751,R.num("1")))) then
R.call(P["push_back"],v1731,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1736,v1732),"["),R.call(v1033,R.get(v1751,R.num("1")))),"] = "),v1753))
end
elseif R.bin("==",v1752,"actor") then
local v1754 = R.call(v1019,v1735,R.get(v1751,R.num("1")))
R.call(v1047,v1731,v1751,v1734,v1735,v1754)
if (not R.call(v1018,R.get(v1751,R.num("1")))) then
R.call(P["push_back"],v1731,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1736,v1732),"["),R.call(v1033,R.get(v1751,R.num("1")))),"] = "),v1754))
end
elseif R.bin("==",v1752,"effect") then
R.call(v1051,v1731,v1751,v1734,v1735)
local v1755 = R.call(v1019,v1735,R.get(v1751,R.num("1")))
if (not R.call(v1018,R.get(v1751,R.num("1")))) then
R.call(P["push_back"],v1731,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1736,v1732),"["),R.call(v1033,R.get(v1751,R.num("1")))),"] = "),v1755))
end
elseif R.bin("==",v1752,"mod") then
R.call(v1052,v1731,v1751,v1734,v1735)
local v1756 = R.call(v1019,v1735,R.get(v1751,R.num("1")))
if (not R.call(v1018,R.get(v1751,R.num("1")))) then
R.call(P["push_back"],v1731,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1736,v1732),"["),R.call(v1033,R.get(v1751,R.num("1")))),"] = "),v1756))
end
elseif (R.bin("==",v1752,"use") or R.bin("==",v1752,"typedef")) then
do local unused = R["None"] end
elseif (R.bin("==",v1752,"decl") or R.bin("==",v1752,"decl_typed")) then
R.call(v1052,v1731,v1751,v1734,v1735)
if (not R.call(v1018,R.get(v1751,R.num("1")))) then
R.call(P["push_back"],v1731,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1736,v1732),"["),R.call(v1033,R.get(v1751,R.num("1")))),"] = v_"),R.call(v1017,R.get(v1751,R.num("1")))))
end
elseif R.bin("==",v1752,"assign") then
R.call(v1052,v1731,v1751,v1734,v1735)
if (R.bin("==",R.get(R.get(v1751,R.num("1")),R.num("0")),"var") and (not R.call(v1018,R.get(R.get(v1751,R.num("1")),R.num("1"))))) then
R.call(P["push_back"],v1731,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1736,v1732),"["),R.call(v1033,R.get(R.get(v1751,R.num("1")),R.num("1")))),"] = v_"),R.call(v1017,R.get(R.get(v1751,R.num("1")),R.num("1")))))
end
else
R.call(v1052,v1731,v1751,v1734,v1735)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_module_body") end)
v1004["cg_module_body"] = v1070
v1071 = R.fn("cg_fun_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","target","ctx"},false,false) then
local v1757 = R.patternArg(A,K,0,"lines")
local v1758 = R.patternArg(A,K,1,"node")
local v1759 = R.patternArg(A,K,2,"target")
local v1760 = R.patternArg(A,K,3,"ctx")

do
local v1761 = R.get(v1758,R.num("1"))
local v1762 = R.get(v1758,R.num("2"))
local v1763 = v1759
R.call(P["push_back"],v1757,R.bin("+",R.bin("+",R.bin("+",v1763," = R.fn("),R.call(v1033,v1761)),", function(...) local A,K=R.args(...)"))
for v1764 in R.iter(v1762) do
if true then
local v1765 = v1764

local v1766 = R.call(v1065,v1760,v1765)
R.call(v1062,v1757,v1765,R.num("1"),v1766)
end end
for v1767 in R.iter(v1762) do
if true then
local v1768 = v1767

local v1769 = R.call(v1065,v1760,v1768)
R.call(v1063,v1757,v1763,v1768,R.num("1"),v1769)
end end
R.call(P["push_back"],v1757,R.bin("+",R.bin("+","    error(",R.call(v1033,R.bin("+","no matching clause for ",v1761))),")"))
R.call(P["push_back"],v1757,"end)")
if (R.bin(">",R.call(P["len"],v1758),R.num("4")) and R.bin("!=",R.get(v1758,R.num("4")),"")) then
R.call(P["push_back"],v1757,R.bin("+",R.bin("+",v1759,"[R.atom(\"doc\")] = "),R.call(v1033,R.get(v1758,R.num("4")))))
end
if R.bin(">",R.call(P["len"],v1758),R.num("3")) then
local v1770 = R.get(v1758,R.num("3"))
local v1771 = R.bin("-",R.call(P["len"],v1770),R.num("1"))
while R.bin(">=",v1771,R.num("0")) do
R.call(P["push_back"],v1757,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v1759," = R.call("),R.call(v1043,R.get(v1770,v1771),v1760)),", "),v1759),")"))
v1771 = R.assign(v1771,R.bin("-",v1771,R.num("1")))
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun_target") end)
v1004["cg_fun_target"] = v1071
v1072 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","prefix","ctx"},false,false) then
local v1772 = R.patternArg(A,K,0,"lines")
local v1773 = R.patternArg(A,K,1,"node")
local v1774 = R.patternArg(A,K,2,"prefix")
local v1775 = R.patternArg(A,K,3,"ctx")

do
R.call(v1071,v1772,v1773,R.bin("+",v1774,R.get(v1773,R.num("1"))),v1775)
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v1004["cg_fun"] = v1072
v1073 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx"},false,false) then
local v1776 = R.patternArg(A,K,0,"stmts")
local v1777 = R.patternArg(A,K,1,"ctx")

do
R.set(v1777,R.num("0"),R.list())
for v1778 in R.iter(v1776) do
if true then
local v1779 = v1778

if (R.bin("==",R.get(v1779,R.num("0")),"fun") or R.bin("==",R.get(v1779,R.num("0")),"actor")) then
R.call(P["push_back"],R.get(v1777,R.num("0")),R.get(v1779,R.num("1")))
end
end end
while R.bin("<=",R.call(P["len"],v1777),R.num("17")) do
R.call(P["push_back"],v1777,R.map("",{}))
end
local v1780 = R.map("",{})
for v1781 in R.iter(R.get(v1777,R.num("3"))) do
if true then
local v1782 = v1781

R.call(v1068,R.get(v1782,R.num("1")),R.get(v1782,R.num("0")),v1780)
end end
for v1783 in R.iter(v1776) do
if true then
local v1784 = v1783

if R.bin("==",R.get(v1784,R.num("0")),"mod") then
R.call(v1068,R.get(v1784,R.num("2")),R.get(v1784,R.num("1")),v1780)
end
end end
R.set(v1777,R.num("17"),v1780)
R.set(v1777,R.num("4"),R.list())
R.set(v1777,R.num("5"),R.list())
R.set(v1777,R.num("7"),R.list())
R.set(v1777,R.num("8"),R.list())
R.set(v1777,R.num("9"),R.list())
local v1785 = R.list()
for v1786 in R.iter(R.call(v1016,v1777,R.num("15"))) do
if true then
local v1787 = v1786

R.call(P["push_back"],v1785,v1787)
end end
local v1788 = R.list()
for v1789 in R.iter(R.get(v1777,R.num("3"))) do
if true then
local v1790 = v1789

R.call(P["push_back"],v1788,R.list("mod",R.get(v1790,R.num("0")),R.get(v1790,R.num("1"))))
local v1791 = R.call(v1023,v1777,"mod")
R.call(v1022,v1777,R.get(v1790,R.num("0")),v1791)
R.call(v1020,v1777,R.get(v1790,R.num("0")),v1791)
R.call(P["push_back"],v1785,R.bin("+","local ",v1791))
end end
for v1792 in R.iter(v1788) do
if true then
local v1793 = v1792

R.call(v1052,v1785,v1793,R.num("0"),v1777)
end end
local v1794 = R.list()
for v1795 in R.iter(v1776) do
if true then
local v1796 = v1795

if (R.bin("==",R.get(v1796,R.num("0")),"decl") or R.bin("==",R.get(v1796,R.num("0")),"decl_typed")) then
R.call(v1010,v1794,R.get(v1796,R.num("1")))
elseif R.bin("==",R.get(v1796,R.num("0")),"destructure") then
R.call(v1011,R.get(v1796,R.num("1")),v1794)
end
end end
for v1797 in R.iter(v1794) do
if true then
local v1798 = v1797

R.call(P["push_back"],v1785,R.bin("+","local v_",R.call(v1017,v1798)))
end end
for v1799 in R.iter(v1776) do
if true then
local v1800 = v1799

if (R.bin("==",R.get(v1800,R.num("0")),"mod") and R.bin("==",R.call(v1021,v1777,R.get(v1800,R.num("1"))),"")) then
local v1801 = R.call(v1023,v1777,"mod")
R.call(v1022,v1777,R.get(v1800,R.num("1")),v1801)
R.call(v1020,v1777,R.get(v1800,R.num("1")),v1801)
R.call(P["push_back"],v1785,R.bin("+","local ",v1801))
end
end end
R.set(v1777,R.num("9"),R.call(v1064,v1776))
R.set(v1777,R.num("5"),R.list())
R.call(v1013,v1776,R.get(v1777,R.num("5")))
for v1802 in R.iter(v1794) do
if true then
local v1803 = v1802

R.call(v1010,R.get(v1777,R.num("5")),v1803)
end end
for v1804 in R.iter(v1776) do
if true then
local v1805 = v1804

if R.bin("==",R.get(v1805,R.num("0")),"use") then
R.call(v1069,R.get(v1805,R.num("1")),v1777)
end
end end
for v1806 in R.iter(v1776) do
if true then
local v1807 = v1806

if R.bin("==",R.get(v1807,R.num("0")),"fun") then
R.call(v1072,v1785,v1807,"simp_",v1777)
elseif R.bin("==",R.get(v1807,R.num("0")),"op") then
R.call(v1071,v1785,v1807,R.bin("+",R.bin("+","R.ops[",R.call(v1033,R.get(v1807,R.num("1")))),"]"),v1777)
elseif R.bin("==",R.get(v1807,R.num("0")),"actor") then
R.call(v1047,v1785,v1807,R.num("0"),v1777,R.bin("+","simp_",R.get(v1807,R.num("1"))))
else
R.call(v1052,v1785,v1807,R.num("0"),v1777)
end
end end
do return R.call(P["join"],v1785,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v1004["gen_program"] = v1073
end
local v1808 = {__module=true}
do
local v1809
local v1810
local v1811
local v1812
local v1813
local v1814
local v1815
local v1816
local v1817
local v1818
local v1819
local v1820
local v1821
local v1822
local v1823
local v1824
local v1825
local v1826
local v1827
local v1828
local v1829
local v1830
local v1831
local v1832
local v1833
local v1834
local v1835
local v1836
local v1837
local v1838
local v1839
local v1840
local v1841
local v1842
local v1843
local v1844
local v1845
local v1846
local v1847
local v1848
local v1849
local v1850
local v1851
local v1852
local v1853
local v1854
local v1855
local v1856
local v1857
local v1858
local v1859
local v1860
local v1861
local v1862
local v1863 = R.list()
local v1864 = R.map("",{})
local v1865 = R.map("",{})
local v1866 = R.list()
local v1867 = R.num("0")
local v1868 = R.list()
local v1869 = R.num("0")
local v1870 = R.list()
local v1871 = false
local v1872 = ""
v1809 = R.fn("ck_symbol",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"kind","private","members","opaque"},false,false) then
local v1873 = R.patternArg(A,K,0,"kind")
local v1874 = R.patternArg(A,K,1,"private")
local v1875 = R.patternArg(A,K,2,"members")
local v1876 = R.patternArg(A,K,3,"opaque")

do
do return R.list(v1873,v1874,v1875,v1876) end

end
return R.None
end end
error("no matching clause for ck_symbol") end)
v1808["ck_symbol"] = v1809
v1810 = R.fn("ck_is_private",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1877 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">",R.call(P["len"],v1877),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1877,R.num("1"),R.num("1")),"$")) end

end
return R.None
end end
error("no matching clause for ck_is_private") end)
v1808["ck_is_private"] = v1810
v1811 = R.fn("ck_private",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1878 = R.patternArg(A,K,0,"name")

do
do return R.call(v1810,v1878) end

end
return R.None
end end
error("no matching clause for ck_private") end)
v1808["ck_private"] = v1811
v1812 = R.fn("ck_value_symbol",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1879 = R.patternArg(A,K,0,"name")

do
do return R.call(v1809,"value",R.call(v1811,v1879),R.map("",{}),false) end

end
return R.None
end end
error("no matching clause for ck_value_symbol") end)
v1808["ck_value_symbol"] = v1812
v1813 = R.fn("ck_func_symbol",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1880 = R.patternArg(A,K,0,"name")

do
do return R.call(v1809,"func",R.call(v1811,v1880),R.map("",{}),false) end

end
return R.None
end end
error("no matching clause for ck_func_symbol") end)
v1808["ck_func_symbol"] = v1813
v1814 = R.fn("ck_module_symbol",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","opaque"},false,false) then
local v1881 = R.patternArg(A,K,0,"name")
local v1882 = R.patternArg(A,K,1,"opaque")

do
do return R.call(v1809,"module",R.call(v1811,v1881),R.map("",{}),v1882) end

end
return R.None
end end
error("no matching clause for ck_module_symbol") end)
v1808["ck_module_symbol"] = v1814
v1815 = R.fn("ck_builtin_symbol",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1883 = R.patternArg(A,K,0,"name")

do
do return R.call(v1809,"builtin",R.call(v1811,v1883),R.map("",{}),false) end

end
return R.None
end end
error("no matching clause for ck_builtin_symbol") end)
v1808["ck_builtin_symbol"] = v1815
v1816 = R.fn("ck_item_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v1884 = R.patternArg(A,K,0,"items")
local v1885 = R.patternArg(A,K,1,"want")

do
for v1886 in R.iter(v1884) do
if true then
local v1887 = v1886

if R.bin("==",v1887,v1885) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for ck_item_in_list") end)
v1808["ck_item_in_list"] = v1816
v1817 = R.fn("ck_map_has",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"m","key"},false,false) then
local v1888 = R.patternArg(A,K,0,"m")
local v1889 = R.patternArg(A,K,1,"key")

do
do return R.call(P["has_key"],v1888,v1889) end

end
return R.None
end end
error("no matching clause for ck_map_has") end)
v1808["ck_map_has"] = v1817
v1818 = R.fn("ck_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v1890 = R.patternArg(A,K,0,"s")
local v1891 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v1890),R.call(P["len"],v1891)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v1890,R.num("1"),R.call(P["len"],v1891)),v1891)) end

end
return R.None
end end
error("no matching clause for ck_starts_with") end)
v1808["ck_starts_with"] = v1818
v1819 = R.fn("ck_upper_first",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1892 = R.patternArg(A,K,0,"name")

do
if R.bin("==",R.call(P["len"],v1892),R.num("0")) then
do return false end
end
local v1893 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1892,R.num("1"))
if (R.bin(">=",v1893,R.num("65")) and R.bin("<=",v1893,R.num("90"))) then
do return true end
end
if (R.bin("==",v1893,R.num("36")) and R.bin(">",R.call(P["len"],v1892),R.num("1"))) then
local v1894 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1892,R.num("2"))
do return ((R.bin(">=",v1894,R.num("65")) and R.bin("<=",v1894,R.num("90"))) or (R.bin(">=",v1894,R.num("97")) and R.bin("<=",v1894,R.num("122")))) end
end
do return false end

end
return R.None
end end
error("no matching clause for ck_upper_first") end)
v1808["ck_upper_first"] = v1819
v1820 = R.fn("ck_lower_first",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1895 = R.patternArg(A,K,0,"name")

do
if R.bin("==",R.call(P["len"],v1895),R.num("0")) then
do return false end
end
local v1896 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1895,R.num("1"))
if (R.bin(">=",v1896,R.num("97")) and R.bin("<=",v1896,R.num("122"))) then
do return true end
end
if (R.bin("==",v1896,R.num("36")) and R.bin(">",R.call(P["len"],v1895),R.num("1"))) then
local v1897 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1895,R.num("2"))
do return (R.bin(">=",v1897,R.num("97")) and R.bin("<=",v1897,R.num("122"))) end
end
do return false end

end
return R.None
end end
error("no matching clause for ck_lower_first") end)
v1808["ck_lower_first"] = v1820
v1821 = R.fn("ck_reset",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"file"},false,false) then
local v1898 = R.patternArg(A,K,0,"file")

do
v1863 = R.assign(v1863,R.list(R.map("",{})))
v1866 = R.assign(v1866,R.list())
v1867 = R.assign(v1867,R.num("0"))
v1868 = R.assign(v1868,R.list())
v1869 = R.assign(v1869,R.num("0"))
v1870 = R.assign(v1870,R.list())
v1871 = R.assign(v1871,false)
v1872 = R.assign(v1872,v1898)
v1864 = R.assign(v1864,R.map("",{}))
for v1899 in R.iter(R.call(v1004["builtin_list"])) do
if true then
local v1900 = v1899

R.set(v1864,v1900,R.call(v1815,v1900))
end end
v1865 = R.assign(v1865,R.map("",{}))
local v1901 = R.call(v1814,"FunTools",false)
R.set(R.get(v1901,R.num("2")),"wraps",R.call(v1813,"wraps"))
R.set(v1865,"FunTools",v1901)
local v1902 = R.call(v1814,"Fail",false)
R.set(R.get(v1902,R.num("2")),"fail",R.call(v1813,"fail"))
R.set(v1865,"Fail",v1902)
R.set(v1865,"C",R.call(v1814,"C",true))
R.set(v1865,"Lua",R.call(v1814,"Lua",true))
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_reset") end)
v1808["ck_reset"] = v1821
v1822 = R.fn("ck_push",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
R.call(P["push_back"],v1863,R.map("",{}))
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_push") end)
v1808["ck_push"] = v1822
v1823 = R.fn("ck_pop",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
R.call(P["remove"],v1863,R.bin("-",R.call(P["len"],v1863),R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_pop") end)
v1808["ck_pop"] = v1823
v1824 = R.fn("ck_scope_lookup",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1903 = R.patternArg(A,K,0,"name")

do
local v1904 = R.bin("-",R.call(P["len"],v1863),R.num("1"))
while R.bin(">=",v1904,R.num("0")) do
local v1905 = R.get(v1863,v1904)
if R.call(v1817,v1905,v1903) then
do return R.get(v1905,v1903) end
end
v1904 = R.assign(v1904,R.bin("-",v1904,R.num("1")))
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ck_scope_lookup") end)
v1808["ck_scope_lookup"] = v1824
v1825 = R.fn("ck_lookup",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1906 = R.patternArg(A,K,0,"name")

do
local v1907 = R.call(v1824,v1906)
if R.bin(">",R.call(P["len"],v1907),R.num("0")) then
do return v1907 end
end
if R.call(v1817,v1865,v1906) then
do return R.get(v1865,v1906) end
end
if R.call(v1817,v1864,v1906) then
do return R.get(v1864,v1906) end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ck_lookup") end)
v1808["ck_lookup"] = v1825
v1826 = R.fn("ck_shadowed",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v1908 = R.patternArg(A,K,0,"name")

do
do return R.bin(">",R.call(P["len"],R.call(v1824,v1908)),R.num("0")) end

end
return R.None
end end
error("no matching clause for ck_shadowed") end)
v1808["ck_shadowed"] = v1826
v1827 = R.fn("ck_declare_member",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","sym"},false,false) then
local v1909 = R.patternArg(A,K,0,"name")
local v1910 = R.patternArg(A,K,1,"sym")

do
if R.bin(">",R.call(P["len"],v1866),R.num("0")) then
R.set(R.get(v1866,R.num("2")),v1909,v1910)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_declare_member") end)
v1808["ck_declare_member"] = v1827
v1828 = R.fn("ck_declare",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","sym"},false,false) then
local v1911 = R.patternArg(A,K,0,"name")
local v1912 = R.patternArg(A,K,1,"sym")

do
local v1913 = R.get(v1863,R.bin("-",R.call(P["len"],v1863),R.num("1")))
R.set(v1913,v1911,v1912)
R.call(v1827,v1911,v1912)
do return v1912 end

end
return R.None
end end
error("no matching clause for ck_declare") end)
v1808["ck_declare"] = v1828
v1829 = R.fn("ck_declare_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name","sym"},false,false) then
local v1914 = R.patternArg(A,K,0,"name")
local v1915 = R.patternArg(A,K,1,"sym")

do
local v1916 = R.get(v1863,R.bin("-",R.call(P["len"],v1863),R.num("1")))
R.set(v1916,v1914,v1915)
do return v1915 end

end
return R.None
end end
error("no matching clause for ck_declare_local") end)
v1808["ck_declare_local"] = v1829
v1830 = R.fn("ck_error",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","msg"},false,false) then
local v1917 = R.patternArg(A,K,0,"node")
local v1918 = R.patternArg(A,K,1,"msg")

do
local v1919 = R.call(v297["node_file"],v1917,v1872)
local v1920 = R.call(v297["node_line"],v1917)
local v1921 = R.call(v297["node_col"],v1917)
R.call(v297["add_diagnostic"],v1919,v1920,v1921,v1918)
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_error") end)
v1808["ck_error"] = v1830
v1831 = R.fn("ck_error_msg",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","msg"},false,false) then
local v1922 = R.patternArg(A,K,0,"node")
local v1923 = R.patternArg(A,K,1,"msg")

do
R.call(v1830,v1922,v1923)
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_error_msg") end)
v1808["ck_error_msg"] = v1831
v1832 = R.fn("ck_enter_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v1924 = R.list(v1866,v1867,v1868,v1869,v1871)
v1866 = R.assign(v1866,R.list())
v1867 = R.assign(v1867,R.num("0"))
v1868 = R.assign(v1868,R.list())
v1869 = R.assign(v1869,R.bin("+",v1869,R.num("1")))
v1871 = R.assign(v1871,false)
do return v1924 end

end
return R.None
end end
error("no matching clause for ck_enter_function") end)
v1808["ck_enter_function"] = v1832
v1833 = R.fn("ck_leave_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"saved"},false,false) then
local v1925 = R.patternArg(A,K,0,"saved")

do
v1866 = R.assign(v1866,R.get(v1925,R.num("0")))
v1867 = R.assign(v1867,R.get(v1925,R.num("1")))
v1868 = R.assign(v1868,R.get(v1925,R.num("2")))
v1869 = R.assign(v1869,R.get(v1925,R.num("3")))
v1871 = R.assign(v1871,R.get(v1925,R.num("4")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_leave_function") end)
v1808["ck_leave_function"] = v1833
v1834 = R.fn("ck_enter_control",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v1926 = v1866
v1866 = R.assign(v1866,R.list())
do return v1926 end

end
return R.None
end end
error("no matching clause for ck_enter_control") end)
v1808["ck_enter_control"] = v1834
v1835 = R.fn("ck_leave_control",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"saved"},false,false) then
local v1927 = R.patternArg(A,K,0,"saved")

do
v1866 = R.assign(v1866,v1927)
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_leave_control") end)
v1808["ck_leave_control"] = v1835
v1836 = R.fn("ck_check_type_vars",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","node"},false,false) then
local v1928 = R.patternArg(A,K,0,"tokens")
local v1929 = R.patternArg(A,K,1,"node")

do
local v1930 = R.num("0")
local v1931 = R.call(P["len"],v1928)
while R.bin("<",v1930,v1931) do
local v1932 = R.get(v1928,v1930)
if R.bin("==",v1932,"'") then
if R.bin("<",R.bin("+",v1930,R.num("1")),v1931) then
local v1933 = R.get(v1928,R.bin("+",v1930,R.num("1")))
if (R.bin("!=",v1933,"(") and R.bin(">",R.call(P["len"],v1933),R.num("0"))) then
local v1934 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1933,R.num("1"))
if (R.bin(">=",v1934,R.num("97")) and R.bin("<=",v1934,R.num("122"))) then
local v1935 = R.bin("+","'",v1933)
if (not R.call(v1816,v1870,v1935)) then
R.call(v1830,v1929,R.bin("+",R.bin("+","undeclared type parameter \"",v1935),"\""))
end
end
v1930 = R.assign(v1930,R.bin("+",v1930,R.num("1")))
end
end
elseif (R.bin(">",R.call(P["len"],v1932),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1932,R.num("1")),R.num("39"))) then
local v1936 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1932,R.num("2"))
if (R.bin(">=",v1936,R.num("97")) and R.bin("<=",v1936,R.num("122"))) then
local v1937 = v1932
if (not R.call(v1816,v1870,v1937)) then
R.call(v1830,v1929,R.bin("+",R.bin("+","undeclared type parameter \"",v1937),"\""))
end
end
end
v1930 = R.assign(v1930,R.bin("+",v1930,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_type_vars") end)
v1808["ck_check_type_vars"] = v1836
v1837 = R.fn("ck_check_annotation",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"tokens","node"},false,false) then
local v1938 = R.patternArg(A,K,0,"tokens")
local v1939 = R.patternArg(A,K,1,"node")

do
R.call(v1836,v1938,v1939)
local v1940 = R.num("0")
local v1941 = R.call(P["len"],v1938)
while R.bin("<",v1940,v1941) do
local v1942 = R.get(v1938,v1940)
if R.bin("==",v1942,"[") then
R.call(v1830,v1939,"use apostrophes for type arguments, e.g. List'Book")
do return R["None"] end
end
if R.bin("==",v1942,"%") then
if (R.bin(">=",R.bin("+",v1940,R.num("1")),v1941) or R.bin("!=",R.get(v1938,R.bin("+",v1940,R.num("1"))),"{")) then
R.call(v1830,v1939,"expected { after % in map type")
do return R["None"] end
end
v1940 = R.assign(v1940,R.bin("+",v1940,R.num("2")))
local v1943 = R.map("",{})
while (R.bin("<",v1940,v1941) and R.bin("!=",R.get(v1938,v1940),"}")) do
local v1944 = R.get(v1938,v1940)
if (R.bin(">",R.call(P["len"],v1944),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1944,R.num("1")),R.num("64"))) then
v1940 = R.assign(v1940,R.bin("+",v1940,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v1944),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1944,R.num("1")),R.num("34"))) then
v1940 = R.assign(v1940,R.bin("+",v1940,R.num("1")))
elseif ((R.bin("==",v1944,"'") and R.bin("<",R.bin("+",v1940,R.num("1")),v1941)) and R.bin("!=",R.get(v1938,R.bin("+",v1940,R.num("1"))),"(")) then
v1944 = R.assign(v1944,R.bin("+","'",R.get(v1938,R.bin("+",v1940,R.num("1")))))
v1940 = R.assign(v1940,R.bin("+",v1940,R.num("2")))
else
R.call(v1830,v1939,R.bin("+",R.bin("+","expected atom, string or generic map key, got \"",v1944),"\""))
do return R["None"] end
end
if R.call(v1817,v1943,v1944) then
R.call(v1830,v1939,R.bin("+","duplicate map key ",v1944))
else
R.set(v1943,v1944,true)
end
if (R.bin("<",v1940,v1941) and R.bin("==",R.get(v1938,v1940),",")) then
v1940 = R.assign(v1940,R.bin("+",v1940,R.num("1")))
elseif (R.bin(">=",v1940,v1941) or R.bin("!=",R.get(v1938,v1940),"}")) then
R.call(v1830,v1939,"expected , or } in map type")
do return R["None"] end
end
end
if R.bin(">=",v1940,v1941) then
R.call(v1830,v1939,"expected } after required map keys")
do return R["None"] end
end
v1940 = R.assign(v1940,R.bin("+",v1940,R.num("1")))
else
v1940 = R.assign(v1940,R.bin("+",v1940,R.num("1")))
end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_annotation") end)
v1808["ck_check_annotation"] = v1837
v1838 = R.fn("ck_check_optional_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"parts"},false,false) then
local v1945 = R.patternArg(A,K,0,"parts")

do
if R.bin(">",R.call(P["len"],v1945),R.num("0")) then
R.call(v1848,R.get(v1945,R.num("0")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_optional_expr") end)
v1808["ck_check_optional_expr"] = v1838
v1839 = R.fn("ck_check_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v1946 = R.patternArg(A,K,0,"args")

do
for v1947 in R.iter(v1946) do
if true then
local v1948 = v1947

if (R.bin(">",R.call(P["len"],v1948),R.num("0")) and R.bin("==",R.get(v1948,R.num("0")),"spread")) then
R.call(v1848,R.get(v1948,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v1948),R.num("0")) and R.bin("==",R.get(v1948,R.num("0")),"kwspread")) then
R.call(v1848,R.get(v1948,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v1948),R.num("0")) and R.bin("==",R.get(v1948,R.num("0")),"named")) then
R.call(v1848,R.get(v1948,R.num("2")))
else
R.call(v1848,v1948)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_args") end)
v1808["ck_check_args"] = v1839
v1840 = R.fn("ck_bind_pattern",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pat","seen"},false,false) then
local v1949 = R.patternArg(A,K,0,"pat")
local v1950 = R.patternArg(A,K,1,"seen")

do
if R.bin("==",R.call(P["len"],v1949),R.num("0")) then
do return R["None"] end
end
local v1951 = R.get(v1949,R.num("0"))
if R.bin("==",v1951,"pwild") then
do return R["None"] end
end
if R.bin("==",v1951,"pvar") then
local v1952 = R.get(v1949,R.num("1"))
if R.bin("==",v1952,"_") then
do return R["None"] end
end
if R.call(v1817,v1950,v1952) then
do return R["None"] end
end
R.set(v1950,v1952,true)
R.call(v1828,v1952,R.call(v1812,v1952))
do return R["None"] end
end
if R.bin("==",v1951,"pann") then
R.call(v1837,R.get(v1949,R.num("2")),R.get(v1949,R.num("1")))
R.call(v1840,R.get(v1949,R.num("1")),v1950)
do return R["None"] end
end
if R.bin("==",v1951,"plit") then
local v1953 = R.get(v1949,R.num("1"))
if (R.bin(">",R.call(P["len"],v1953),R.num("0")) and R.bin("==",R.get(v1953,R.num("0")),"var")) then
local v1954 = R.get(v1953,R.num("1"))
if (R.call(v1817,v1950,v1954) and (not R.call(v1810,v1954))) then
R.call(v1830,v1953,R.bin("+",R.bin("+","cannot pin \"",v1954),"\" bound earlier in the same pattern; repeat the bare name to require equality"))
else
R.call(v1848,v1953)
end
else
R.call(v1848,v1953)
end
do return R["None"] end
end
if R.bin("==",v1951,"pprefix") then
R.call(v1848,R.get(v1949,R.num("1")))
R.call(v1840,R.get(v1949,R.num("2")),v1950)
do return R["None"] end
end
if R.bin("==",v1951,"plist") then
for v1955 in R.iter(R.get(v1949,R.num("1"))) do
if true then
local v1956 = v1955

R.call(v1840,v1956,v1950)
end end
if R.bin(">",R.call(P["len"],v1949),R.num("2")) then
for v1957 in R.iter(R.get(v1949,R.num("2"))) do
if true then
local v1958 = v1957

R.call(v1840,v1958,v1950)
end end
end
do return R["None"] end
end
if R.bin("==",v1951,"ptuple") then
for v1959 in R.iter(R.get(v1949,R.num("1"))) do
if true then
local v1960 = v1959

R.call(v1840,v1960,v1950)
end end
do return R["None"] end
end
if R.bin("==",v1951,"ptag") then
for v1961 in R.iter(R.get(v1949,R.num("2"))) do
if true then
local v1962 = v1961

R.call(v1840,v1962,v1950)
end end
do return R["None"] end
end
if R.bin("==",v1951,"pmap") then
for v1963 in R.iter(R.get(v1949,R.num("2"))) do
if true then
local v1964 = v1963

R.call(v1848,v1964)
end end
for v1965 in R.iter(R.get(v1949,R.num("3"))) do
if true then
local v1966 = v1965

R.call(v1840,v1966,v1950)
end end
do return R["None"] end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_bind_pattern") end)
v1808["ck_bind_pattern"] = v1840
v1841 = R.fn("ck_bind_params",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"params","defaults","rest","kw"},false,false) then
local v1967 = R.patternArg(A,K,0,"params")
local v1968 = R.patternArg(A,K,1,"defaults")
local v1969 = R.patternArg(A,K,2,"rest")
local v1970 = R.patternArg(A,K,3,"kw")

do
local v1971 = R.map("",{})
local v1972 = R.num("0")
while R.bin("<",v1972,R.call(P["len"],v1967)) do
if (R.bin("<",v1972,R.call(P["len"],v1968)) and R.bin(">",R.call(P["len"],R.get(v1968,v1972)),R.num("0"))) then
R.call(v1848,R.get(R.get(v1968,v1972),R.num("0")))
end
R.call(v1840,R.get(v1967,v1972),v1971)
v1972 = R.assign(v1972,R.bin("+",v1972,R.num("1")))
end
if R.bin(">",R.call(P["len"],v1969),R.num("0")) then
R.call(v1840,v1969,v1971)
end
if R.bin(">",R.call(P["len"],v1970),R.num("0")) then
R.call(v1840,v1970,v1971)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_bind_params") end)
v1808["ck_bind_params"] = v1841
v1842 = R.fn("ck_literal_string",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v1973 = R.patternArg(A,K,0,"node")

do
if (R.bin("<",R.call(P["len"],v1973),R.num("2")) or R.bin("!=",R.get(v1973,R.num("0")),"str")) then
do return false end
end
local v1974 = R.get(v1973,R.num("1"))
if R.bin("<",R.call(P["len"],v1974),R.num("2")) then
do return false end
end
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1974,R.num("1")),R.num("96")) then
do return true end
end
local v1975 = R.num("2")
local v1976 = R.bin("-",R.call(P["len"],v1974),R.num("1"))
while R.bin("<=",v1975,v1976) do
local v1977 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v1974,v1975)
if R.bin("==",v1977,R.num("92")) then
v1975 = R.assign(v1975,R.bin("+",v1975,R.num("2")))
elseif R.bin("==",v1977,R.num("123")) then
do return false end
else
v1975 = R.assign(v1975,R.bin("+",v1975,R.num("1")))
end
end
do return true end

end
return R.None
end end
error("no matching clause for ck_literal_string") end)
v1808["ck_literal_string"] = v1842
v1843 = R.fn("ck_blocking_scan",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v1978 = R.patternArg(A,K,0,"node")

do
if R.bin("==",R.call(P["len"],v1978),R.num("0")) then
do return R.list() end
end
local v1979 = R.get(v1978,R.num("0"))
if R.bin("==",v1979,"call") then
local v1980 = R.get(v1978,R.num("1"))
if ((R.bin(">",R.call(P["len"],v1980),R.num("0")) and R.bin("==",R.get(v1980,R.num("0")),"var")) and R.bin("==",R.get(v1980,R.num("1")),"ask")) then
do return v1978 end
end
if ((R.bin(">",R.call(P["len"],v1980),R.num("0")) and R.bin("==",R.get(v1980,R.num("0")),"field")) and R.bin("==",R.get(v1980,R.num("2")),"ask")) then
do return v1978 end
end
local v1981 = R.call(v1843,v1980)
if R.bin(">",R.call(P["len"],v1981),R.num("0")) then
do return v1981 end
end
for v1982 in R.iter(R.get(v1978,R.num("2"))) do
if true then
local v1983 = v1982

v1981 = R.assign(v1981,R.call(v1843,v1983))
if R.bin(">",R.call(P["len"],v1981),R.num("0")) then
do return v1981 end
end
end end
do return R.list() end
end
if (((R.bin("==",v1979,"field") or R.bin("==",v1979,"index")) or R.bin("==",v1979,"propagate")) or R.bin("==",v1979,"unary")) then
do return R.call(v1843,R.get(v1978,R.num("1"))) end
end
if R.bin("==",v1979,"binary") then
local v1984 = R.call(v1843,R.get(v1978,R.num("2")))
if R.bin(">",R.call(P["len"],v1984),R.num("0")) then
do return v1984 end
end
do return R.call(v1843,R.get(v1978,R.num("3"))) end
end
if (R.bin("==",v1979,"list") or R.bin("==",v1979,"tuple")) then
for v1985 in R.iter(R.get(v1978,R.num("1"))) do
if true then
local v1986 = v1985

local v1987 = R.call(v1843,v1986)
if R.bin(">",R.call(P["len"],v1987),R.num("0")) then
do return v1987 end
end
end end
do return R.list() end
end
if R.bin("==",v1979,"maplit") then
for v1988 in R.iter(R.get(v1978,R.num("2"))) do
if true then
local v1989 = v1988

local v1990 = R.call(v1843,v1989)
if R.bin(">",R.call(P["len"],v1990),R.num("0")) then
do return v1990 end
end
end end
for v1991 in R.iter(R.get(v1978,R.num("3"))) do
if true then
local v1992 = v1991

local v1993 = R.call(v1843,v1992)
if R.bin(">",R.call(P["len"],v1993),R.num("0")) then
do return v1993 end
end
end end
do return R.list() end
end
if R.bin("==",v1979,"closure") then
for v1994 in R.iter(R.get(v1978,R.num("2"))) do
if true then
local v1995 = v1994

local v1996 = R.call(v1844,v1995)
if R.bin(">",R.call(P["len"],v1996),R.num("0")) then
do return v1996 end
end
end end
do return R.list() end
end
if R.bin("==",v1979,"handle") then
for v1997 in R.iter(R.get(v1978,R.num("2"))) do
if true then
local v1998 = v1997

for v1999 in R.iter(R.get(v1998,R.num("3"))) do
if true then
local v2000 = v1999

local v2001 = R.call(v1844,v2000)
if R.bin(">",R.call(P["len"],v2001),R.num("0")) then
do return v2001 end
end
end end
end end
for v2002 in R.iter(R.get(v1978,R.num("3"))) do
if true then
local v2003 = v2002

local v2004 = R.call(v1844,v2003)
if R.bin(">",R.call(P["len"],v2004),R.num("0")) then
do return v2004 end
end
end end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ck_blocking_scan") end)
v1808["ck_blocking_scan"] = v1843
v1844 = R.fn("ck_blocking_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v2005 = R.patternArg(A,K,0,"st")

do
if R.bin("==",R.call(P["len"],v2005),R.num("0")) then
do return R.list() end
end
local v2006 = R.get(v2005,R.num("0"))
if (((((R.bin("==",v2006,"expr") or R.bin("==",v2006,"return")) or R.bin("==",v2006,"yield")) or R.bin("==",v2006,"break_value")) or R.bin("==",v2006,"decl")) or R.bin("==",v2006,"decl_typed")) then
if (R.bin("==",v2006,"decl") or R.bin("==",v2006,"decl_typed")) then
if R.bin("==",v2006,"decl") then
do return R.call(v1843,R.get(v2005,R.num("2"))) end
end
do return R.call(v1843,R.get(v2005,R.num("3"))) end
end
do return R.call(v1843,R.get(v2005,R.num("1"))) end
end
if ((R.bin("==",v2006,"destructure") or R.bin("==",v2006,"assign")) or R.bin("==",v2006,"send")) then
do return R.call(v1843,R.get(v2005,R.num("2"))) end
end
if R.bin("==",v2006,"if") then
for v2007 in R.iter(R.get(v2005,R.num("1"))) do
if true then
local v2008 = v2007

local v2009 = R.call(v1843,R.get(v2008,R.num("0")))
if R.bin(">",R.call(P["len"],v2009),R.num("0")) then
do return v2009 end
end
for v2010 in R.iter(R.get(v2008,R.num("1"))) do
if true then
local v2011 = v2010

v2009 = R.assign(v2009,R.call(v1844,v2011))
if R.bin(">",R.call(P["len"],v2009),R.num("0")) then
do return v2009 end
end
end end
end end
for v2012 in R.iter(R.get(v2005,R.num("2"))) do
if true then
local v2013 = v2012

local v2014 = R.call(v1844,v2013)
if R.bin(">",R.call(P["len"],v2014),R.num("0")) then
do return v2014 end
end
end end
elseif R.bin("==",v2006,"while") then
local v2015 = R.call(v1843,R.get(v2005,R.num("1")))
if R.bin(">",R.call(P["len"],v2015),R.num("0")) then
do return v2015 end
end
for v2016 in R.iter(R.get(v2005,R.num("2"))) do
if true then
local v2017 = v2016

v2015 = R.assign(v2015,R.call(v1844,v2017))
if R.bin(">",R.call(P["len"],v2015),R.num("0")) then
do return v2015 end
end
end end
elseif R.bin("==",v2006,"for") then
local v2018 = R.call(v1843,R.get(v2005,R.num("2")))
if R.bin(">",R.call(P["len"],v2018),R.num("0")) then
do return v2018 end
end
for v2019 in R.iter(R.get(v2005,R.num("3"))) do
if true then
local v2020 = v2019

v2018 = R.assign(v2018,R.call(v1844,v2020))
if R.bin(">",R.call(P["len"],v2018),R.num("0")) then
do return v2018 end
end
end end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ck_blocking_stmt") end)
v1808["ck_blocking_stmt"] = v1844
v1845 = R.fn("ck_sort_call",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node","name"},false,false) then
local v2021 = R.patternArg(A,K,0,"node")
local v2022 = R.patternArg(A,K,1,"name")

do
for v2023 in R.iter(R.get(v2021,R.num("2"))) do
if true then
local v2024 = v2023

local v2025 = v2024
if (R.bin(">",R.call(P["len"],v2024),R.num("0")) and R.bin("==",R.get(v2024,R.num("0")),"named")) then
v2025 = R.assign(v2025,R.get(v2024,R.num("2")))
end
if (R.bin(">",R.call(P["len"],v2025),R.num("0")) and R.bin("==",R.get(v2025,R.num("0")),"closure")) then
local v2026 = R.call(v1843,v2025)
if R.bin(">",R.call(P["len"],v2026),R.num("0")) then
R.call(v1830,v2026,"blocking operation in sort callback")
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_sort_call") end)
v1808["ck_sort_call"] = v1845
v1846 = R.fn("ck_call",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"expr"},false,false) then
local v2027 = R.patternArg(A,K,0,"expr")

do
local v2028 = R.get(v2027,R.num("1"))
R.call(v1848,v2028)
R.call(v1839,R.get(v2027,R.num("2")))
if ((R.bin(">",R.call(P["len"],v2028),R.num("0")) and R.bin("==",R.get(v2028,R.num("0")),"var")) and (not R.call(v1826,R.get(v2028,R.num("1"))))) then
local v2029 = R.get(v2028,R.num("1"))
if (R.bin("==",v2029,"sort") or R.bin("==",v2029,"sorted")) then
if R.call(v1817,v1864,v2029) then
R.call(v1845,v2027,v2029)
end
elseif R.bin("==",v2029,"C") then
if R.bin("==",R.call(P["len"],R.get(v2027,R.num("2"))),R.num("0")) then
R.call(v1830,v2027,"C expects a literal function name")
elseif (not R.call(v1842,R.get(R.get(v2027,R.num("2")),R.num("0")))) then
R.call(v1830,R.get(R.get(v2027,R.num("2")),R.num("0")),"C expects a literal function name")
end
end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ck_call") end)
v1808["ck_call"] = v1846
v1847 = R.fn("ck_member",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"mod_sym","mod_name","member_name","node"},false,false) then
local v2030 = R.patternArg(A,K,0,"mod_sym")
local v2031 = R.patternArg(A,K,1,"mod_name")
local v2032 = R.patternArg(A,K,2,"member_name")
local v2033 = R.patternArg(A,K,3,"node")

do
if (R.bin("==",R.call(P["len"],v2030),R.num("0")) or R.bin("!=",R.get(v2030,R.num("0")),"module")) then
do return R.list() end
end
if R.get(v2030,R.num("3")) then
do return R.call(v1812,v2032) end
end
local v2034 = R.get(v2030,R.num("2"))
if (not R.call(v1817,v2034,v2032)) then
R.call(v1830,v2033,R.bin("+",R.bin("+",R.bin("+",R.bin("+","module \"",v2031),"\" has no public member \""),v2032),"\""))
do return R.list() end
end
local v2035 = R.get(v2034,v2032)
if R.get(v2035,R.num("1")) then
R.call(v1830,v2033,R.bin("+",R.bin("+",R.bin("+",R.bin("+","module \"",v2031),"\" member \""),v2032),"\" is private"))
do return R.list() end
end
do return v2035 end

end
return R.None
end end
error("no matching clause for ck_member") end)
v1808["ck_member"] = v1847
v1848 = R.fn("ck_check_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"expr"},false,false) then
local v2036 = R.patternArg(A,K,0,"expr")

do
if R.bin("==",R.call(P["len"],v2036),R.num("0")) then
do return R.list() end
end
local v2037 = R.get(v2036,R.num("0"))
if R.bin("==",v2037,"var") then
local v2038 = R.get(v2036,R.num("1"))
local v2039 = R.call(v1825,v2038)
if R.bin("==",R.call(P["len"],v2039),R.num("0")) then
R.call(v1830,v2036,R.bin("+",R.bin("+","undefined variable \"",v2038),"\""))
end
do return v2039 end
end
if ((((R.bin("==",v2037,"atom") or R.bin("==",v2037,"num")) or R.bin("==",v2037,"str")) or R.bin("==",v2037,"bool")) or R.bin("==",v2037,"none")) then
do return R.list() end
end
if (R.bin("==",v2037,"list") or R.bin("==",v2037,"tuple")) then
for v2040 in R.iter(R.get(v2036,R.num("1"))) do
if true then
local v2041 = v2040

R.call(v1848,v2041)
end end
do return R.list() end
end
if R.bin("==",v2037,"maplit") then
for v2042 in R.iter(R.get(v2036,R.num("2"))) do
if true then
local v2043 = v2042

R.call(v1848,v2043)
end end
for v2044 in R.iter(R.get(v2036,R.num("3"))) do
if true then
local v2045 = v2044

R.call(v1848,v2045)
end end
do return R.list() end
end
if R.bin("==",v2037,"unary") then
R.call(v1848,R.get(v2036,R.num("2")))
do return R.list() end
end
if R.bin("==",v2037,"binary") then
R.call(v1848,R.get(v2036,R.num("2")))
R.call(v1848,R.get(v2036,R.num("3")))
do return R.list() end
end
if R.bin("==",v2037,"call") then
do return R.call(v1846,v2036) end
end
if R.bin("==",v2037,"field") then
local v2046 = R.get(v2036,R.num("1"))
local v2047 = R.call(v1848,v2046)
if (R.bin(">",R.call(P["len"],v2047),R.num("0")) and R.bin("==",R.get(v2047,R.num("0")),"module")) then
local v2048 = R.get(v2046,R.num("1"))
do return R.call(v1847,v2047,v2048,R.get(v2036,R.num("2")),v2036) end
end
do return R.list() end
end
if R.bin("==",v2037,"index") then
R.call(v1848,R.get(v2036,R.num("1")))
R.call(v1848,R.get(v2036,R.num("2")))
do return R.list() end
end
if R.bin("==",v2037,"propagate") then
if R.bin("==",v1869,R.num("0")) then
R.call(v1830,v2036,"? outside function")
end
R.call(v1848,R.get(v2036,R.num("1")))
do return R.list() end
end
if R.bin("==",v2037,"tag") then
R.call(v1839,R.get(v2036,R.num("2")))
do return R.list() end
end
if R.bin("==",v2037,"spawn") then
R.call(v1848,R.get(v2036,R.num("1")))
do return R.list() end
end
if R.bin("==",v2037,"decorate") then
for v2049 in R.iter(R.get(v2036,R.num("1"))) do
if true then
local v2050 = v2049

R.call(v1848,v2050)
end end
R.call(v1848,R.get(v2036,R.num("2")))
do return R.list() end
end
if R.bin("==",v2037,"ifexpr") then
local v2051 = R.call(v1834)
for v2052 in R.iter(R.get(v2036,R.num("1"))) do
if true then
local v2053 = v2052

R.call(v1848,R.get(v2053,R.num("0")))
R.call(v1822)
R.call(v1858,R.get(v2053,R.num("1")))
R.call(v1823)
end end
R.call(v1822)
R.call(v1858,R.get(v2036,R.num("2")))
R.call(v1823)
R.call(v1835,v2051)
do return R.list() end
end
if R.bin("==",v2037,"matchexpr") then
local v2054 = R.call(v1834)
for v2055 in R.iter(R.get(v2036,R.num("1"))) do
if true then
local v2056 = v2055

R.call(v1848,v2056)
end end
for v2057 in R.iter(R.get(v2036,R.num("2"))) do
if true then
local v2058 = v2057

R.call(v1822)
local v2059 = R.map("",{})
R.call(v1840,R.get(v2058,R.num("0")),v2059)
R.call(v1838,R.get(v2058,R.num("1")))
R.call(v1858,R.get(v2058,R.num("2")))
R.call(v1823)
end end
R.call(v1835,v2054)
do return R.list() end
end
if R.bin("==",v2037,"loopexpr") then
local v2060 = R.call(v1834)
local v2061 = R.get(v2036,R.num("1"))
if R.bin("==",v2061,"while") then
R.call(v1848,R.get(v2036,R.num("2")))
R.call(v1822)
v1867 = R.assign(v1867,R.bin("+",v1867,R.num("1")))
R.call(v1858,R.get(v2036,R.num("5")))
v1867 = R.assign(v1867,R.bin("-",v1867,R.num("1")))
R.call(v1823)
elseif (R.bin("==",v2061,"for") or R.bin("==",v2061,"efor")) then
R.call(v1848,R.get(v2036,R.num("4")))
R.call(v1822)
local v2062 = R.map("",{})
R.call(v1840,R.get(v2036,R.num("3")),v2062)
v1867 = R.assign(v1867,R.bin("+",v1867,R.num("1")))
R.call(v1858,R.get(v2036,R.num("5")))
v1867 = R.assign(v1867,R.bin("-",v1867,R.num("1")))
R.call(v1823)
else
R.call(v1822)
v1867 = R.assign(v1867,R.bin("+",v1867,R.num("1")))
R.call(v1858,R.get(v2036,R.num("5")))
v1867 = R.assign(v1867,R.bin("-",v1867,R.num("1")))
R.call(v1823)
end
R.call(v1835,v2060)
do return R.list() end
end
if R.bin("==",v2037,"closure") then
local v2063 = R.call(v1832)
R.call(v1822)
R.call(v1841,R.get(v2036,R.num("1")),R.list(),R.get(v2036,R.num("3")),R.get(v2036,R.num("4")))
R.call(v1858,R.get(v2036,R.num("2")))
R.call(v1823)
R.call(v1833,v2063)
do return R.list() end
end
if R.bin("==",v2037,"handle") then
local v2064 = R.get(v2036,R.num("1"))
local v2065 = R.list()
if R.bin("==",v2064,"Fail") then
v2065 = R.assign(v2065,R.get(v1865,"Fail"))
else
v2065 = R.assign(v2065,R.call(v1825,v2064))
if (R.bin("==",R.call(P["len"],v2065),R.num("0")) or R.bin("!=",R.get(v2065,R.num("0")),"module")) then
R.call(v1830,v2036,R.bin("+",R.bin("+","unknown effect \"",v2064),"\""))
v2065 = R.assign(v2065,R.list())
end
end
for v2066 in R.iter(R.get(v2036,R.num("2"))) do
if true then
local v2067 = v2066

local v2068 = R.get(v2067,R.num("0"))
if (R.bin(">",R.call(P["len"],v2065),R.num("0")) and (not R.get(v2065,R.num("3")))) then
if (not R.call(v1817,R.get(v2065,R.num("2")),v2068)) then
R.call(v1830,v2067,R.bin("+",R.bin("+",R.bin("+",R.bin("+","effect \"",v2064),"\" has no operation \""),v2068),"\""))
end
end
local v2069 = R.call(v1832)
v1871 = R.assign(v1871,true)
R.call(v1822)
local v2070 = R.map("",{})
for v2071 in R.iter(R.get(v2067,R.num("1"))) do
if true then
local v2072 = v2071

R.call(v1840,v2072,v2070)
end end
R.call(v1838,R.get(v2067,R.num("2")))
R.call(v1858,R.get(v2067,R.num("3")))
R.call(v1823)
R.call(v1833,v2069)
end end
local v2073 = R.call(v1832)
R.call(v1822)
R.call(v1858,R.get(v2036,R.num("3")))
R.call(v1823)
R.call(v1833,v2073)
do return R.list() end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for ck_check_expr") end)
v1808["ck_check_expr"] = v1848
v1849 = R.fn("ck_check_target",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"target"},false,false) then
local v2074 = R.patternArg(A,K,0,"target")

do
if R.bin("==",R.call(P["len"],v2074),R.num("0")) then
do return R["None"] end
end
local v2075 = R.get(v2074,R.num("0"))
if R.bin("==",v2075,"var") then
local v2076 = R.get(v2074,R.num("1"))
if R.bin("==",R.call(P["len"],R.call(v1825,v2076)),R.num("0")) then
R.call(v1830,v2074,R.bin("+",R.bin("+","undeclared variable \"",v2076),"\"; declare with :="))
end
do return R["None"] end
end
if R.bin("==",v2075,"field") then
R.call(v1849,R.get(v2074,R.num("1")))
do return R["None"] end
end
if R.bin("==",v2075,"index") then
R.call(v1849,R.get(v2074,R.num("1")))
R.call(v1848,R.get(v2074,R.num("2")))
do return R["None"] end
end
R.call(v1848,v2074)
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_target") end)
v1808["ck_check_target"] = v1849
v1850 = R.fn("ck_check_use",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"use_node"},false,false) then
local v2077 = R.patternArg(A,K,0,"use_node")

do
local v2078 = R.get(v2077,R.num("1"))
if R.bin("==",R.call(P["len"],v2078),R.num("0")) then
do return R["None"] end
end
local v2079 = R.get(R.get(v2078,R.num("0")),R.num("1"))
local v2080 = R.call(v1825,v2079)
if R.bin("==",R.call(P["len"],v2080),R.num("0")) then
R.call(v1830,v2077,R.bin("+",R.bin("+","unknown module \"",v2079),"\""))
do return R["None"] end
end
if R.bin("!=",R.get(v2080,R.num("0")),"module") then
R.call(v1830,v2077,R.bin("+",R.bin("+","unknown module \"",v2079),"\""))
do return R["None"] end
end
if R.bin("==",R.call(P["len"],v2078),R.num("1")) then
do return R["None"] end
end
local v2081 = v2080
local v2082 = v2079
local v2083 = R.num("1")
while R.bin("<",v2083,R.call(P["len"],v2078)) do
local v2084 = R.get(v2078,v2083)
local v2085 = R.get(v2084,R.num("0"))
if R.bin("==",v2085,"name") then
local v2086 = R.get(v2084,R.num("1"))
local v2087 = R.call(v1847,v2081,v2082,v2086,v2077)
if R.bin("==",v2083,R.bin("-",R.call(P["len"],v2078),R.num("1"))) then
if R.bin(">",R.call(P["len"],v2087),R.num("0")) then
R.call(v1829,v2086,v2087)
end
do return R["None"] end
end
if (R.bin("==",R.call(P["len"],v2087),R.num("0")) or R.bin("!=",R.get(v2087,R.num("0")),"module")) then
R.call(v1830,v2077,R.bin("+",R.bin("+","unknown module \"",v2086),"\""))
do return R["None"] end
end
v2081 = R.assign(v2081,v2087)
v2082 = R.assign(v2082,v2086)
elseif R.bin("==",v2085,"group") then
for v2088 in R.iter(R.get(v2084,R.num("1"))) do
if true then
local v2089 = v2088

local v2090 = R.call(v1847,v2081,v2082,v2089,v2077)
if R.bin(">",R.call(P["len"],v2090),R.num("0")) then
R.call(v1829,v2089,v2090)
end
end end
do return R["None"] end
elseif R.bin("==",v2085,"all") then
if R.get(v2081,R.num("3")) then
R.call(v1830,v2077,R.bin("+",R.bin("+","foreign module \"",v2082),"\" needs explicit import names"))
do return R["None"] end
end
for v2091 in R.iter(R.call(P["keys"],R.get(v2081,R.num("2")))) do
if true then
local v2092 = v2091

local v2093 = R.get(R.get(v2081,R.num("2")),v2092)
if (not R.get(v2093,R.num("1"))) then
R.call(v1829,v2092,v2093)
end
end end
do return R["None"] end
end
v2083 = R.assign(v2083,R.bin("+",v2083,R.num("1")))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_use") end)
v1808["ck_check_use"] = v1850
v1851 = R.fn("ck_predeclare_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","include_mods"},false,false) then
local v2094 = R.patternArg(A,K,0,"stmts")
local v2095 = R.patternArg(A,K,1,"include_mods")

do
for v2096 in R.iter(v2094) do
if true then
local v2097 = v2096

if R.bin("==",R.call(P["len"],v2097),R.num("0")) then
do local unused = R["None"] end
elseif (R.bin("==",R.get(v2097,R.num("0")),"fun") and R.bin("!=",R.get(v2097,R.num("1")),"")) then
R.call(v1828,R.get(v2097,R.num("1")),R.call(v1813,R.get(v2097,R.num("1"))))
elseif R.bin("==",R.get(v2097,R.num("0")),"actor") then
R.call(v1828,R.get(v2097,R.num("1")),R.call(v1812,R.get(v2097,R.num("1"))))
elseif (R.bin("==",R.get(v2097,R.num("0")),"mod") and v2095) then
R.call(v1828,R.get(v2097,R.num("1")),R.call(v1814,R.get(v2097,R.num("1")),false))
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_predeclare_body") end)
v1808["ck_predeclare_body"] = v1851
v1852 = R.fn("ck_check_clause",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"clause"},false,false) then
local v2098 = R.patternArg(A,K,0,"clause")

do
local v2099 = v1870
if R.bin(">",R.call(P["len"],v2098),R.num("5")) then
v1870 = R.assign(v1870,R.get(v2098,R.num("5")))
else
v1870 = R.assign(v1870,R.list())
end
local v2100 = R.call(v1832)
R.call(v1822)
R.call(v1841,R.get(v2098,R.num("0")),R.get(v2098,R.num("1")),R.get(v2098,R.num("6")),R.get(v2098,R.num("7")))
if (R.bin(">",R.call(P["len"],v2098),R.num("4")) and R.bin(">",R.call(P["len"],R.get(v2098,R.num("4"))),R.num("0"))) then
R.call(v1837,R.get(v2098,R.num("4")),v2098)
end
R.call(v1838,R.get(v2098,R.num("2")))
R.call(v1858,R.get(v2098,R.num("3")))
R.call(v1823)
R.call(v1833,v2100)
v1870 = R.assign(v1870,v2099)
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_clause") end)
v1808["ck_check_clause"] = v1852
v1853 = R.fn("ck_check_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v2101 = R.patternArg(A,K,0,"node")

do
local v2102 = R.get(v2101,R.num("0"))
local v2103 = R.get(v2101,R.num("1"))
if R.bin("==",v2102,"fun") then
if (not R.call(v1820,v2103)) then
R.call(v1830,v2101,R.bin("+",R.bin("+","expected lowercase function name, got \"",v2103),"\""))
end
R.call(v1828,v2103,R.call(v1813,v2103))
end
if R.bin(">",R.call(P["len"],v2101),R.num("3")) then
for v2104 in R.iter(R.get(v2101,R.num("3"))) do
if true then
local v2105 = v2104

R.call(v1848,v2105)
end end
end
for v2106 in R.iter(R.get(v2101,R.num("2"))) do
if true then
local v2107 = v2106

R.call(v1852,v2107)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_fun") end)
v1808["ck_check_fun"] = v1853
v1854 = R.fn("ck_check_actor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v2108 = R.patternArg(A,K,0,"node")

do
local v2109 = R.get(v2108,R.num("1"))
local v2110 = R.get(v2108,R.num("2"))
local v2111 = R.get(v2108,R.num("3"))
local v2112 = R.get(v2108,R.num("4"))
if (not R.call(v1819,v2109)) then
R.call(v1830,v2108,R.bin("+",R.bin("+","expected uppercase actor name, got \"",v2109),"\""))
end
if R.bin("!=",R.get(v2109,R.num("0")),R.num("36")) then
R.call(v1828,v2109,R.call(v1812,v2109))
else
R.call(v1828,v2109,R.call(v1812,v2109))
end
local v2113 = R.call(v1834)
R.call(v1822)
local v2114 = R.map("",{})
for v2115 in R.iter(v2110) do
if true then
local v2116 = v2115

R.call(v1840,v2116,v2114)
end end
R.call(v1822)
local v2117 = R.map("",{})
local v2118 = R.map("",{})
for v2119 in R.iter(R.call(P["keys"],R.get(v1863,R.bin("-",R.call(P["len"],v1863),R.num("2"))))) do
if true then
local v2120 = v2119

R.set(v2118,v2120,true)
end end
for v2121 in R.iter(v2111) do
if true then
local v2122 = v2121

local v2123 = R.get(v2122,R.num("0"))
if R.call(v1817,v2117,v2123) then
R.call(v1830,v2122,R.bin("+",R.bin("+","duplicate actor state \"",v2123),"\""))
elseif R.call(v1817,v2118,v2123) then
R.call(v1830,v2122,R.bin("+",R.bin("+","actor state \"",v2123),"\" conflicts with a parameter"))
else
R.set(v2117,v2123,true)
end
R.call(v1837,R.get(v2122,R.num("1")),v2122)
R.call(v1848,R.get(v2122,R.num("2")))
R.call(v1829,v2123,R.call(v1812,v2123))
end end
R.call(v1823)
R.call(v1823)
R.call(v1822)
for v2124 in R.iter(R.call(P["keys"],v2117)) do
if true then
local v2125 = v2124

R.call(v1829,v2125,R.call(v1812,v2125))
end end
for v2126 in R.iter(v2112) do
if true then
local v2127 = v2126

local v2128 = R.call(v1832)
v1871 = R.assign(v1871,true)
R.call(v1822)
local v2129 = R.map("",{})
R.call(v1840,R.get(v2127,R.num("0")),v2129)
R.call(v1838,R.get(v2127,R.num("1")))
R.call(v1858,R.get(v2127,R.num("2")))
R.call(v1823)
R.call(v1833,v2128)
end end
R.call(v1823)
R.call(v1835,v2113)
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_actor") end)
v1808["ck_check_actor"] = v1854
v1855 = R.fn("ck_check_effect",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v2130 = R.patternArg(A,K,0,"node")

do
local v2131 = R.get(v2130,R.num("1"))
if (not R.call(v1819,v2131)) then
R.call(v1830,v2130,R.bin("+",R.bin("+","expected uppercase effect name, got \"",v2131),"\""))
end
local v2132 = R.call(v1814,v2131,false)
R.call(v1828,v2131,v2132)
local v2133 = R.map("",{})
for v2134 in R.iter(R.get(v2130,R.num("2"))) do
if true then
local v2135 = v2134

local v2136 = R.get(v2135,R.num("0"))
if R.call(v1817,v2133,v2136) then
R.call(v1830,v2135,R.bin("+",R.bin("+",R.bin("+","duplicate operation \"",v2136),"\" in effect "),v2131))
else
R.set(v2133,v2136,true)
end
local v2137 = R.call(v1813,v2136)
R.set(R.get(v2132,R.num("2")),v2136,v2137)
R.call(v1829,v2136,v2137)
local v2138 = R.call(v1834)
R.call(v1822)
R.call(v1841,R.get(v2135,R.num("1")),R.list(),R.list(),R.list())
R.call(v1823)
R.call(v1835,v2138)
if R.bin(">",R.call(P["len"],v2135),R.num("2")) then
R.call(v1837,R.get(v2135,R.num("2")),v2135)
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_effect") end)
v1808["ck_check_effect"] = v1855
v1856 = R.fn("ck_check_mod",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v2139 = R.patternArg(A,K,0,"node")

do
local v2140 = R.get(v2139,R.num("1"))
if (not R.call(v1819,v2140)) then
R.call(v1830,v2139,R.bin("+",R.bin("+","expected uppercase or private module name, got \"",v2140),"\""))
end
local v2141 = R.call(v1814,v2140,false)
R.call(v1828,v2140,v2141)
local v2142 = v1866
v1866 = R.assign(v1866,v2141)
R.call(v1822)
R.call(v1851,R.get(v2139,R.num("2")),true)
R.call(v1858,R.get(v2139,R.num("2")))
R.call(v1823)
v1866 = R.assign(v1866,v2142)
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_mod") end)
v1808["ck_check_mod"] = v1856
v1857 = R.fn("ck_check_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v2143 = R.patternArg(A,K,0,"st")

do
if R.bin("==",R.call(P["len"],v2143),R.num("0")) then
do return R["None"] end
end
local v2144 = R.get(v2143,R.num("0"))
if (R.bin("==",v2144,"error") or R.bin("==",v2144,"error_stmt")) then
do return R["None"] end
end
if R.bin("==",v2144,"decl") then
R.call(v1848,R.get(v2143,R.num("2")))
R.call(v1828,R.get(v2143,R.num("1")),R.call(v1812,R.get(v2143,R.num("1"))))
do return R["None"] end
end
if R.bin("==",v2144,"decl_typed") then
R.call(v1837,R.get(v2143,R.num("2")),v2143)
R.call(v1848,R.get(v2143,R.num("3")))
R.call(v1828,R.get(v2143,R.num("1")),R.call(v1812,R.get(v2143,R.num("1"))))
do return R["None"] end
end
if R.bin("==",v2144,"destructure") then
R.call(v1848,R.get(v2143,R.num("2")))
local v2145 = R.map("",{})
R.call(v1840,R.get(v2143,R.num("1")),v2145)
do return R["None"] end
end
if R.bin("==",v2144,"assign") then
R.call(v1849,R.get(v2143,R.num("1")))
R.call(v1848,R.get(v2143,R.num("2")))
do return R["None"] end
end
if R.bin("==",v2144,"expr") then
R.call(v1848,R.get(v2143,R.num("1")))
do return R["None"] end
end
if R.bin("==",v2144,"return") then
if R.bin("==",v1869,R.num("0")) then
R.call(v1830,v2143,"return outside function")
end
R.call(v1848,R.get(v2143,R.num("1")))
do return R["None"] end
end
if R.bin("==",v2144,"yield") then
if R.bin("==",v1869,R.num("0")) then
R.call(v1830,v2143,"yield outside function")
end
if v1871 then
R.call(v1830,v2143,"yield is not allowed inside an actor or effect handler")
end
R.call(v1848,R.get(v2143,R.num("1")))
do return R["None"] end
end
if R.bin("==",v2144,"send") then
R.call(v1848,R.get(v2143,R.num("1")))
R.call(v1848,R.get(v2143,R.num("2")))
do return R["None"] end
end
if R.bin("==",v2144,"if") then
local v2146 = R.call(v1834)
for v2147 in R.iter(R.get(v2143,R.num("1"))) do
if true then
local v2148 = v2147

R.call(v1848,R.get(v2148,R.num("0")))
R.call(v1822)
R.call(v1858,R.get(v2148,R.num("1")))
R.call(v1823)
end end
R.call(v1822)
R.call(v1858,R.get(v2143,R.num("2")))
R.call(v1823)
R.call(v1835,v2146)
do return R["None"] end
end
if R.bin("==",v2144,"while") then
local v2149 = R.call(v1834)
R.call(v1848,R.get(v2143,R.num("1")))
R.call(v1822)
v1867 = R.assign(v1867,R.bin("+",v1867,R.num("1")))
R.call(v1858,R.get(v2143,R.num("2")))
v1867 = R.assign(v1867,R.bin("-",v1867,R.num("1")))
R.call(v1823)
R.call(v1835,v2149)
do return R["None"] end
end
if R.bin("==",v2144,"for") then
local v2150 = R.call(v1834)
R.call(v1848,R.get(v2143,R.num("2")))
R.call(v1822)
local v2151 = R.map("",{})
R.call(v1840,R.get(v2143,R.num("1")),v2151)
v1867 = R.assign(v1867,R.bin("+",v1867,R.num("1")))
R.call(v1858,R.get(v2143,R.num("3")))
v1867 = R.assign(v1867,R.bin("-",v1867,R.num("1")))
R.call(v1823)
R.call(v1835,v2150)
do return R["None"] end
end
if R.bin("==",v2144,"labeled") then
local v2152 = R.call(v1834)
R.call(v1822)
R.call(P["push_back"],v1868,R.get(v2143,R.num("1")))
R.call(v1858,R.get(v2143,R.num("2")))
R.call(P["remove"],v1868,R.bin("-",R.call(P["len"],v1868),R.num("1")))
R.call(v1823)
R.call(v1835,v2152)
do return R["None"] end
end
if R.bin("==",v2144,"break") then
if R.bin("==",v1867,R.num("0")) then
R.call(v1830,v2143,"break outside loop")
end
do return R["None"] end
end
if R.bin("==",v2144,"break_label") then
if (not R.call(v1816,v1868,R.get(v2143,R.num("1")))) then
R.call(v1830,v2143,R.bin("+",R.bin("+","unknown break label \"",R.get(v2143,R.num("1"))),"\""))
end
do return R["None"] end
end
if R.bin("==",v2144,"break_value") then
R.call(v1848,R.get(v2143,R.num("1")))
do return R["None"] end
end
if (R.bin("==",v2144,"fun") or R.bin("==",v2144,"op")) then
R.call(v1853,v2143)
do return R["None"] end
end
if R.bin("==",v2144,"actor") then
R.call(v1854,v2143)
do return R["None"] end
end
if R.bin("==",v2144,"effect") then
R.call(v1855,v2143)
do return R["None"] end
end
if R.bin("==",v2144,"mod") then
R.call(v1856,v2143)
do return R["None"] end
end
if R.bin("==",v2144,"use") then
R.call(v1850,v2143)
do return R["None"] end
end
if R.bin("==",v2144,"typedef") then
local v2153 = v1870
v1870 = R.assign(v1870,R.get(v2143,R.num("2")))
R.call(v1837,R.get(v2143,R.num("3")),v2143)
v1870 = R.assign(v1870,v2153)
do return R["None"] end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_stmt") end)
v1808["ck_check_stmt"] = v1857
v1858 = R.fn("ck_check_stmts",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v2154 = R.patternArg(A,K,0,"stmts")

do
for v2155 in R.iter(v2154) do
if true then
local v2156 = v2155

R.call(v1857,v2156)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_check_stmts") end)
v1808["ck_check_stmts"] = v1858
v1859 = R.fn("check_unit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","file","modules","opaque_aliases"},false,false) then
local v2157 = R.patternArg(A,K,0,"stmts")
local v2158 = R.patternArg(A,K,1,"file")
local v2159 = R.patternArg(A,K,2,"modules")
local v2160 = R.patternArg(A,K,3,"opaque_aliases")

do
R.call(v1821,v2158)
R.call(v1851,v2157,false)
if R.bin(">",R.call(P["len"],v2159),R.num("0")) then
for v2161 in R.iter(v2159) do
if true then
local v2162 = v2161

local v2163 = R.call(v1814,R.get(v2162,R.num("0")),false)
R.call(v1829,R.get(v2162,R.num("0")),v2163)
R.call(v1860,R.get(v2162,R.num("1")),v2163)
end end
end
for v2164 in R.iter(v2160) do
if true then
local v2165 = v2164

R.call(v1829,v2165,R.call(v1814,v2165,true))
end end
R.call(v1858,v2157)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_unit") end)
v1808["check_unit"] = v1859
v1860 = R.fn("ck_collect_module_members",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","msym"},false,false) then
local v2166 = R.patternArg(A,K,0,"stmts")
local v2167 = R.patternArg(A,K,1,"msym")

do
for v2168 in R.iter(v2166) do
if true then
local v2169 = v2168

if R.bin("==",R.call(P["len"],v2169),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.get(v2169,R.num("0")),"fun") then
if R.bin("!=",R.get(v2169,R.num("1")),"") then
R.set(R.get(v2167,R.num("2")),R.get(v2169,R.num("1")),R.call(v1813,R.get(v2169,R.num("1"))))
end
elseif R.bin("==",R.get(v2169,R.num("0")),"actor") then
R.set(R.get(v2167,R.num("2")),R.get(v2169,R.num("1")),R.call(v1812,R.get(v2169,R.num("1"))))
elseif R.bin("==",R.get(v2169,R.num("0")),"effect") then
local v2170 = R.call(v1814,R.get(v2169,R.num("1")),false)
for v2171 in R.iter(R.get(v2169,R.num("2"))) do
if true then
local v2172 = v2171

R.set(R.get(v2170,R.num("2")),R.get(v2172,R.num("0")),R.call(v1813,R.get(v2172,R.num("0"))))
end end
R.set(R.get(v2167,R.num("2")),R.get(v2169,R.num("1")),v2170)
elseif R.bin("==",R.get(v2169,R.num("0")),"mod") then
local v2173 = R.call(v1814,R.get(v2169,R.num("1")),false)
R.call(v1860,R.get(v2169,R.num("2")),v2173)
R.set(R.get(v2167,R.num("2")),R.get(v2169,R.num("1")),v2173)
elseif (R.bin("==",R.get(v2169,R.num("0")),"decl") or R.bin("==",R.get(v2169,R.num("0")),"decl_typed")) then
R.set(R.get(v2167,R.num("2")),R.get(v2169,R.num("1")),R.call(v1812,R.get(v2169,R.num("1"))))
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for ck_collect_module_members") end)
v1808["ck_collect_module_members"] = v1860
v1861 = R.fn("check_loaded_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","modules","opaque_aliases","file"},false,false) then
local v2174 = R.patternArg(A,K,0,"stmts")
local v2175 = R.patternArg(A,K,1,"modules")
local v2176 = R.patternArg(A,K,2,"opaque_aliases")
local v2177 = R.patternArg(A,K,3,"file")

do
R.call(v1821,v2177)
R.call(v1851,v2174,false)
for v2178 in R.iter(v2175) do
if true then
local v2179 = v2178

local v2180 = R.call(v1814,R.get(v2179,R.num("0")),false)
R.call(v1829,R.get(v2179,R.num("0")),v2180)
R.call(v1860,R.get(v2179,R.num("1")),v2180)
end end
for v2181 in R.iter(v2176) do
if true then
local v2182 = v2181

R.call(v1829,v2182,R.call(v1814,v2182,true))
end end
R.call(v1858,v2174)
for v2183 in R.iter(v2175) do
if true then
local v2184 = v2183

local v2185 = v1870
local v2186 = v1868
local v2187 = v1867
local v2188 = v1869
local v2189 = v1871
local v2190 = v1866
local v2191 = R.call(v1814,R.get(v2184,R.num("0")),false)
R.call(v1860,R.get(v2184,R.num("1")),v2191)
v1866 = R.assign(v1866,v2191)
R.call(v1822)
R.call(v1851,R.get(v2184,R.num("1")),true)
R.call(v1858,R.get(v2184,R.num("1")))
R.call(v1823)
v1866 = R.assign(v1866,v2190)
v1870 = R.assign(v1870,v2185)
v1868 = R.assign(v1868,v2186)
v1867 = R.assign(v1867,v2187)
v1869 = R.assign(v1869,v2188)
v1871 = R.assign(v1871,v2189)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_loaded_program") end)
v1808["check_loaded_program"] = v1861
v1862 = R.fn("check_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","file"},false,false) then
local v2192 = R.patternArg(A,K,0,"stmts")
local v2193 = R.patternArg(A,K,1,"file")

do
R.call(v1861,v2192,R.list(),R.list(),v2193)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_source") end)
v1808["check_source"] = v1862
end
local v2194 = {__module=true}
do
local v2195
v2195 = R.fn("read_runtime_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v2196 = R.patternArg(A,K,0,"path")

do
local v2197 = R.call(P["read_file"],v2196)
if R.call(P["is_err"],v2197) then
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read runtime ",v2196),": "),R.call(R["str"],R.call(P["unwrap_err"],v2197))))
end
do return R.call(P["unwrap"],v2197) end

end
return R.None
end end
error("no matching clause for read_runtime_file") end)
v2194["read_runtime_file"] = v2195
local v2198
v2198 = R.fn("find_runtime_from",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"start_dir"},false,false) then
local v2199 = R.patternArg(A,K,0,"start_dir")

do
local v2200 = v2199
if R.bin("==",v2200,"") then
v2200 = R.assign(v2200,".")
end
local v2201 = R.num("0")
while R.bin("<",v2201,R.num("8")) do
for v2202 in R.iter(R.list(R.bin("+",v2200,"/runtime.lua"),R.bin("+",v2200,"/selfhost/runtime.lua"))) do
if true then
local v2203 = v2202

if R.call(R["path_exists"],v2203) then
do return v2203 end
end
end end
local v2204 = R.call(P["path_dirname"],v2200)
if R.bin("==",v2204,v2200) then
break
end
v2200 = R.assign(v2200,v2204)
v2201 = R.assign(v2201,R.bin("+",v2201,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for find_runtime_from") end)
v2194["find_runtime_from"] = v2198
local v2205
v2205 = R.fn("runtime_bundle",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"start_dir"},false,false) then
local v2206 = R.patternArg(A,K,0,"start_dir")

do
local v2207 = R.call(P["env"],"SIMP_RUNTIME")
if R.call(P["is_some"],v2207) then
do return R.call(v2195,R.call(P["unwrap"],v2207)) end
end
local v2208 = R.call(v2198,v2206)
if R.bin("!=",v2208,"") then
do return R.call(v2195,v2208) end
end
local v2209 = R.call(R["script_path"])
if R.bin("!=",v2209,"") then
v2208 = R.assign(v2208,R.call(v2198,R.call(P["path_dirname"],v2209)))
if R.bin("!=",v2208,"") then
do return R.call(v2195,v2208) end
end
end
v2208 = R.assign(v2208,R.call(v2198,R.call(R["cwd"])))
if R.bin("!=",v2208,"") then
do return R.call(v2195,v2208) end
end
R.call(v297["fail"],"cannot find runtime.lua; set SIMP_RUNTIME or place runtime.lua next to the input/project/compiler")
do return "" end

end
return R.None
end end
error("no matching clause for runtime_bundle") end)
v2194["runtime_bundle"] = v2205
end
local v2210 = {__module=true}
do
local v2211
local v2212
local v2213
local v2214
local v2215
local v2216
local v2217
local v2218
local v2219
local v2220
local v2221
local v2222
local v2223
local v2224
local v2225
local v2226
local v2227
local v2228
local v2229
local v2230
local v2231
local v2232
local v2233
local v2234
local v2235
local v2236
local v2237
local v2238
local v2239
local v2240
local v2241
local v2242
local v2243
local v2244
local v2245
local v2246
local v2247
local v2248
local v2249
local v2250
local v2251
local v2252
local v2253
local v2254
local v2255
local v2256
local v2257
local v2258
local v2259
local v2260
local v2261
local v2262
local v2263
local v2264
local v2265
local v2266
local v2267
local v2268
local v2269
local v2270
local v2271
local v2272
local v2273
local v2274
local v2275
local v2276
local v2277
local v2278
local v2279
local v2280
v2211 = R.fn("proj_starts_with",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","prefix"},false,false) then
local v2281 = R.patternArg(A,K,0,"s")
local v2282 = R.patternArg(A,K,1,"prefix")

do
do return (R.bin(">=",R.call(P["len"],v2281),R.call(P["len"],v2282)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2281,R.num("1"),R.call(P["len"],v2282)),v2282)) end

end
return R.None
end end
error("no matching clause for proj_starts_with") end)
v2210["proj_starts_with"] = v2211
v2212 = R.fn("proj_name_in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v2283 = R.patternArg(A,K,0,"items")
local v2284 = R.patternArg(A,K,1,"want")

do
for v2285 in R.iter(v2283) do
if true then
local v2286 = v2285

if R.bin("==",v2286,v2284) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list") end)
v2210["proj_name_in_list"] = v2212
v2213 = R.fn("proj_trim",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2287 = R.patternArg(A,K,0,"s")

do
local v2288 = R.num("1")
local v2289 = R.call(P["len"],v2287)
while (R.bin("<=",v2288,v2289) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2287,v2288),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2287,v2288),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2287,v2288),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2287,v2288),R.num("10")))) do
v2288 = R.assign(v2288,R.bin("+",v2288,R.num("1")))
end
while (R.bin(">=",v2289,v2288) and (((R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2287,v2289),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2287,v2289),R.num("9"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2287,v2289),R.num("13"))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2287,v2289),R.num("10")))) do
v2289 = R.assign(v2289,R.bin("-",v2289,R.num("1")))
end
if R.bin("<",v2289,v2288) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2287,v2288,v2289) end

end
return R.None
end end
error("no matching clause for proj_trim") end)
v2210["proj_trim"] = v2213
v2214 = R.fn("proj_split_lines",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v2290 = R.patternArg(A,K,0,"src")

do
local v2291 = R.list()
local v2292 = R.num("1")
local v2293 = R.num("1")
local v2294 = R.call(P["len"],v2290)
while R.bin("<=",v2293,v2294) do
local v2295 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2290,v2293)
if (R.bin("==",v2295,R.num("10")) or R.bin("==",v2295,R.num("13"))) then
R.call(P["push_back"],v2291,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2290,v2292,R.bin("-",v2293,R.num("1"))))
if ((R.bin("==",v2295,R.num("13")) and R.bin("<=",R.bin("+",v2293,R.num("1")),v2294)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2290,R.bin("+",v2293,R.num("1"))),R.num("10"))) then
v2293 = R.assign(v2293,R.bin("+",v2293,R.num("1")))
end
v2292 = R.assign(v2292,R.bin("+",v2293,R.num("1")))
end
v2293 = R.assign(v2293,R.bin("+",v2293,R.num("1")))
end
if R.bin("<=",v2292,v2294) then
R.call(P["push_back"],v2291,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2290,v2292,v2294))
end
do return v2291 end

end
return R.None
end end
error("no matching clause for proj_split_lines") end)
v2210["proj_split_lines"] = v2214
v2215 = R.fn("proj_find_byte",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","target","from"},false,false) then
local v2296 = R.patternArg(A,K,0,"s")
local v2297 = R.patternArg(A,K,1,"target")
local v2298 = R.patternArg(A,K,2,"from")

do
local v2299 = v2298
local v2300 = R.call(P["len"],v2296)
while R.bin("<=",v2299,v2300) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2296,v2299),v2297) then
do return v2299 end
end
v2299 = R.assign(v2299,R.bin("+",v2299,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_byte") end)
v2210["proj_find_byte"] = v2215
v2216 = R.fn("proj_find_sub",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","needle"},false,false) then
local v2301 = R.patternArg(A,K,0,"s")
local v2302 = R.patternArg(A,K,1,"needle")

do
local v2303 = R.call(P["len"],v2301)
local v2304 = R.call(P["len"],v2302)
if R.bin("==",v2304,R.num("0")) then
do return R.num("1") end
end
local v2305 = R.num("1")
while R.bin("<=",R.bin("-",R.bin("+",v2305,v2304),R.num("1")),v2303) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2301,v2305,R.bin("-",R.bin("+",v2305,v2304),R.num("1"))),v2302) then
do return v2305 end
end
v2305 = R.assign(v2305,R.bin("+",v2305,R.num("1")))
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_find_sub") end)
v2210["proj_find_sub"] = v2216
v2217 = R.fn("proj_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2306 = R.patternArg(A,K,0,"s")

do
local v2307 = R.call(v2215,v2306,R.num("34"),R.num("1"))
if R.bin("<",v2307,R.num("0")) then
do return "" end
end
local v2308 = R.call(v2215,v2306,R.num("34"),R.bin("+",v2307,R.num("1")))
if R.bin("<",v2308,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2306,R.bin("+",v2307,R.num("1")),R.bin("-",v2308,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_quoted") end)
v2210["proj_quoted"] = v2217
v2218 = R.fn("proj_all_quoted",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2309 = R.patternArg(A,K,0,"s")

do
local v2310 = R.list()
local v2311 = R.num("1")
local v2312 = R.call(P["len"],v2309)
while R.bin("<=",v2311,v2312) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2309,v2311),R.num("34")) then
local v2313 = R.call(v2215,v2309,R.num("34"),R.bin("+",v2311,R.num("1")))
if R.bin("<",v2313,R.num("0")) then
do return v2310 end
end
R.call(P["push_back"],v2310,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2309,R.bin("+",v2311,R.num("1")),R.bin("-",v2313,R.num("1"))))
v2311 = R.assign(v2311,R.bin("+",v2313,R.num("1")))
else
v2311 = R.assign(v2311,R.bin("+",v2311,R.num("1")))
end
end
do return v2310 end

end
return R.None
end end
error("no matching clause for proj_all_quoted") end)
v2210["proj_all_quoted"] = v2218
v2219 = R.fn("proj_attr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"rest","key"},false,false) then
local v2314 = R.patternArg(A,K,0,"rest")
local v2315 = R.patternArg(A,K,1,"key")

do
local v2316 = R.call(v2216,v2314,v2315)
if R.bin("<",v2316,R.num("0")) then
do return "" end
end
local v2317 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2314,R.bin("+",v2316,R.call(P["len"],v2315)),R.call(P["len"],v2314))
local v2318 = R.call(v2215,v2317,R.num("61"),R.num("1"))
if R.bin("<",v2318,R.num("0")) then
do return "" end
end
do return R.call(v2217,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2317,R.bin("+",v2318,R.num("1")),R.call(P["len"],v2317))) end

end
return R.None
end end
error("no matching clause for proj_attr") end)
v2210["proj_attr"] = v2219
v2220 = R.fn("proj_lower",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2319 = R.patternArg(A,K,0,"s")

do
local v2320 = R.list()
local v2321 = R.num("1")
local v2322 = R.call(P["len"],v2319)
while R.bin("<=",v2321,v2322) do
local v2323 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2319,v2321)
if (R.bin(">=",v2323,R.num("65")) and R.bin("<=",v2323,R.num("90"))) then
v2323 = R.assign(v2323,R.bin("+",v2323,R.num("32")))
end
R.call(P["push_back"],v2320,R.dot(R.field(R["Lua"],"string"),"char",R["char"],v2323))
v2321 = R.assign(v2321,R.bin("+",v2321,R.num("1")))
end
do return R.call(P["join"],v2320,"") end

end
return R.None
end end
error("no matching clause for proj_lower") end)
v2210["proj_lower"] = v2220
v2221 = R.fn("proj_repo_normalize",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2324 = R.patternArg(A,K,0,"s")

do
local v2325 = R.call(v2213,v2324)
while (R.bin(">",R.call(P["len"],v2325),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2325,R.call(P["len"],v2325)),R.num("47"))) do
v2325 = R.assign(v2325,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2325,R.num("1"),R.bin("-",R.call(P["len"],v2325),R.num("1"))))
end
if (R.bin(">=",R.call(P["len"],v2325),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2325,R.bin("-",R.call(P["len"],v2325),R.num("3")),R.call(P["len"],v2325)),".git")) then
v2325 = R.assign(v2325,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2325,R.num("1"),R.bin("-",R.call(P["len"],v2325),R.num("4"))))
end
while (R.bin(">",R.call(P["len"],v2325),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2325,R.call(P["len"],v2325)),R.num("47"))) do
v2325 = R.assign(v2325,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2325,R.num("1"),R.bin("-",R.call(P["len"],v2325),R.num("1"))))
end
if R.call(v2211,v2325,"https://") then
v2325 = R.assign(v2325,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2325,R.num("9"),R.call(P["len"],v2325)))
end
if R.call(v2211,v2325,"github.com/") then
do return R.call(v2220,v2325) end
end
do return v2325 end

end
return R.None
end end
error("no matching clause for proj_repo_normalize") end)
v2210["proj_repo_normalize"] = v2221
v2222 = R.fn("parse_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v2326 = R.patternArg(A,K,0,"src")

do
local v2327 = ""
local v2328 = R.list()
local v2329 = R.list()
local v2330 = R.list()
local v2331 = ""
local v2332 = R.list()
local v2333 = R.list()
local v2334 = ""
for v2335 in R.iter(R.call(v2214,v2326)) do
if true then
local v2336 = v2335

local v2337 = R.call(v2213,v2336)
if R.bin("==",R.call(P["len"],v2337),R.num("0")) then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.num("1"),R.num("1")),"#") then
do local unused = R["None"] end
elseif R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.num("1"),R.num("1")),"[") then
local v2338 = R.call(v2215,v2337,R.num("93"),R.num("2"))
if R.bin(">",v2338,R.num("0")) then
v2334 = R.assign(v2334,R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.num("2"),R.bin("-",v2338,R.num("1")))))
end
elseif (R.bin("==",v2334,"") and R.call(v2211,v2337,"module")) then
local v2339 = R.call(v2215,v2337,R.num("61"),R.num("1"))
if R.bin(">",v2339,R.num("0")) then
v2327 = R.assign(v2327,R.call(v2221,R.call(v2217,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.bin("+",v2339,R.num("1")),R.call(P["len"],v2337)))))
end
elseif (R.bin("==",v2334,"") and R.call(v2211,v2337,"targets")) then
local v2340 = R.call(v2215,v2337,R.num("61"),R.num("1"))
if R.bin(">",v2340,R.num("0")) then
for v2341 in R.iter(R.call(v2218,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.bin("+",v2340,R.num("1")),R.call(P["len"],v2337)))) do
if true then
local v2342 = v2341

R.call(P["push_back"],v2332,v2342)
end end
end
elseif (R.bin("==",v2334,"") and R.call(v2211,v2337,"target")) then
local v2343 = R.call(v2215,v2337,R.num("61"),R.num("1"))
if R.bin(">",v2343,R.num("0")) then
v2331 = R.assign(v2331,R.call(v2217,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.bin("+",v2343,R.num("1")),R.call(P["len"],v2337))))
end
elseif R.bin("==",v2334,"dependencies") then
local v2344 = R.call(v2215,v2337,R.num("61"),R.num("1"))
if R.bin(">",v2344,R.num("0")) then
local v2345 = R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.num("1"),R.bin("-",v2344,R.num("1"))))
local v2346 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.bin("+",v2344,R.num("1")),R.call(P["len"],v2337))
R.call(P["push_back"],v2328,R.list(v2345,R.call(v2221,R.call(v2219,v2346,"git")),R.call(v2219,v2346,"version"),R.call(v2219,v2346,"kind"),R.call(v2219,v2346,"entry"),R.call(v2219,v2346,"cdef")))
end
elseif R.bin("==",v2334,"replace") then
local v2347 = R.call(v2215,v2337,R.num("61"),R.num("1"))
if R.bin(">",v2347,R.num("0")) then
local v2348 = R.call(v2221,R.call(v2217,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.num("1"),R.bin("-",v2347,R.num("1")))))
local v2349 = R.call(v2217,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.bin("+",v2347,R.num("1")),R.call(P["len"],v2337)))
R.call(P["push_back"],v2329,R.list(v2348,v2349))
end
elseif R.bin("==",v2334,"workspace") then
if R.call(v2211,v2337,"members") then
local v2350 = R.call(v2215,v2337,R.num("61"),R.num("1"))
if R.bin(">",v2350,R.num("0")) then
for v2351 in R.iter(R.call(v2218,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.bin("+",v2350,R.num("1")),R.call(P["len"],v2337)))) do
if true then
local v2352 = v2351

R.call(P["push_back"],v2330,v2352)
end end
end
end
elseif R.bin("==",v2334,"external") then
local v2353 = R.call(v2215,v2337,R.num("61"),R.num("1"))
if R.bin(">",v2353,R.num("0")) then
local v2354 = R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.num("1"),R.bin("-",v2353,R.num("1"))))
local v2355 = R.call(v2217,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2337,R.bin("+",v2353,R.num("1")),R.call(P["len"],v2337)))
R.call(P["push_back"],v2333,R.list(v2354,v2355))
end
end
end end
do return R.list(v2327,v2328,v2329,v2330,v2331,v2332,v2333) end

end
return R.None
end end
error("no matching clause for parse_manifest") end)
v2210["parse_manifest"] = v2222
v2223 = R.fn("project_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2356 = R.patternArg(A,K,0,"root")

do
local v2357 = R.call(P["read_file"],R.bin("+",v2356,"/simp.toml"))
if R.call(P["is_err"],v2357) then
do return R.list() end
end
do return R.call(v2222,R.call(P["unwrap"],v2357)) end

end
return R.None
end end
error("no matching clause for project_manifest") end)
v2210["project_manifest"] = v2223
v2224 = R.fn("proj_toml_array",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v2358 = R.patternArg(A,K,0,"items")

do
if R.bin("==",R.call(P["len"],v2358),R.num("0")) then
do return "[]" end
end
local v2359 = R.list()
for v2360 in R.iter(v2358) do
if true then
local v2361 = v2360

R.call(P["push_back"],v2359,R.bin("+",R.bin("+","'",v2361),"'"))
end end
do return R.bin("+",R.bin("+","[",R.call(P["join"],v2359,", ")),"]") end

end
return R.None
end end
error("no matching clause for proj_toml_array") end)
v2210["proj_toml_array"] = v2224
v2225 = R.fn("proj_find_pair",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","key"},false,false) then
local v2362 = R.patternArg(A,K,0,"items")
local v2363 = R.patternArg(A,K,1,"key")

do
for v2364 in R.iter(v2362) do
if true then
local v2365 = v2364

if R.bin("==",R.get(v2365,R.num("0")),v2363) then
do return v2365 end
end
end end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_find_pair") end)
v2210["proj_find_pair"] = v2225
v2226 = R.fn("project_normalized_manifest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2366 = R.patternArg(A,K,0,"root")

do
local v2367 = R.call(P["read_file"],R.bin("+",v2366,"/simp.toml"))
if R.call(P["is_err"],v2367) then
R.call(v297["fail"],R.bin("+","not a Simp project: ",v2366))
end
local v2368 = R.call(v2222,R.call(P["unwrap"],v2367))
local v2369 = R.get(v2368,R.num("0"))
local v2370 = R.get(v2368,R.num("1"))
local v2371 = R.get(v2368,R.num("2"))
local v2372 = R.get(v2368,R.num("3"))
local v2373 = R.get(v2368,R.num("4"))
if R.bin("==",v2373,"") then
v2373 = R.assign(v2373,"luajit")
end
local v2374 = R.get(v2368,R.num("5"))
local v2375 = R.get(v2368,R.num("6"))
local v2376 = R.list(R.bin("+",R.bin("+","module = '",v2369),"'"),R.bin("+",R.bin("+","target = '",v2373),"'"),R.bin("+","targets = ",R.call(v2224,v2374)),"")
if R.bin(">",R.call(P["len"],v2370),R.num("0")) then
R.call(P["push_back"],v2376,"[dependencies]")
local v2377 = R.list()
for v2378 in R.iter(v2370) do
if true then
local v2379 = v2378

R.call(P["push_back"],v2377,R.get(v2379,R.num("0")))
end end
v2377 = R.assign(v2377,R.call(v2248,v2377))
for v2380 in R.iter(v2377) do
if true then
local v2381 = v2380

local v2382 = R.call(v2225,v2370,v2381)
R.call(P["push_back"],v2376,R.bin("+",R.bin("+","[dependencies.",v2381),"]"))
R.call(P["push_back"],v2376,R.bin("+",R.bin("+","git = '",R.get(v2382,R.num("1"))),"'"))
R.call(P["push_back"],v2376,R.bin("+",R.bin("+","version = '",R.get(v2382,R.num("2"))),"'"))
if R.bin("!=",R.get(v2382,R.num("3")),"") then
R.call(P["push_back"],v2376,R.bin("+",R.bin("+","kind = '",R.get(v2382,R.num("3"))),"'"))
end
if R.bin("!=",R.get(v2382,R.num("4")),"") then
R.call(P["push_back"],v2376,R.bin("+",R.bin("+","entry = '",R.get(v2382,R.num("4"))),"'"))
end
if (R.bin(">",R.call(P["len"],v2382),R.num("5")) and R.bin("!=",R.get(v2382,R.num("5")),"")) then
R.call(P["push_back"],v2376,R.bin("+",R.bin("+","cdef = '",R.get(v2382,R.num("5"))),"'"))
end
R.call(P["push_back"],v2376,"")
end end
end
R.call(P["push_back"],v2376,"[replace]")
local v2383 = R.list()
for v2384 in R.iter(v2371) do
if true then
local v2385 = v2384

R.call(P["push_back"],v2383,R.get(v2385,R.num("0")))
end end
v2383 = R.assign(v2383,R.call(v2248,v2383))
for v2386 in R.iter(v2383) do
if true then
local v2387 = v2386

local v2388 = R.call(v2225,v2371,v2387)
R.call(P["push_back"],v2376,R.bin("+",R.bin("+",R.bin("+",R.bin("+","'",v2387),"' = '"),R.get(v2388,R.num("1"))),"'"))
end end
if R.bin(">",R.call(P["len"],v2383),R.num("0")) then
R.call(P["push_back"],v2376,"")
end
R.call(P["push_back"],v2376,"[workspace]")
R.call(P["push_back"],v2376,R.bin("+","members = ",R.call(v2224,v2372)))
if R.bin(">",R.call(P["len"],v2375),R.num("0")) then
R.call(P["push_back"],v2376,"")
R.call(P["push_back"],v2376,"[external]")
local v2389 = R.list()
for v2390 in R.iter(v2375) do
if true then
local v2391 = v2390

R.call(P["push_back"],v2389,R.get(v2391,R.num("0")))
end end
v2389 = R.assign(v2389,R.call(v2248,v2389))
for v2392 in R.iter(v2389) do
if true then
local v2393 = v2392

local v2394 = R.call(v2225,v2375,v2393)
R.call(P["push_back"],v2376,R.bin("+",R.bin("+",R.bin("+",v2393," = '"),R.get(v2394,R.num("1"))),"'"))
end end
end
do return R.bin("+",R.call(P["join"],v2376,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for project_normalized_manifest") end)
v2210["project_normalized_manifest"] = v2226
v2227 = R.fn("project_is_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"path"},false,false) then
local v2395 = R.patternArg(A,K,0,"path")

do
do return (not R.call(P["is_err"],R.call(P["read_file"],R.bin("+",v2395,"/simp.toml")))) end

end
return R.None
end end
error("no matching clause for project_is_dir") end)
v2210["project_is_dir"] = v2227
v2228 = R.fn("project_entry_source",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2396 = R.patternArg(A,K,0,"root")

do
local v2397 = R.call(P["read_file"],R.bin("+",v2396,"/src/main.simp"))
local v2398 = R.call(P["read_file"],R.bin("+",v2396,"/src/lib.simp"))
if (not R.call(P["is_err"],v2397)) then
if (not R.call(P["is_err"],v2398)) then
do return R.bin("+",R.bin("+",R.call(P["unwrap"],v2398),"\n"),R.call(P["unwrap"],v2397)) end
end
do return R.call(P["unwrap"],v2397) end
end
if (not R.call(P["is_err"],v2398)) then
do return R.call(P["unwrap"],v2398) end
end
R.call(v297["fail"],"project has neither src/main.simp nor src/lib.simp")
do return "" end

end
return R.None
end end
error("no matching clause for project_entry_source") end)
v2210["project_entry_source"] = v2228
v2229 = R.fn("project_lookup_local",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"local_dirs","repo"},false,false) then
local v2399 = R.patternArg(A,K,0,"local_dirs")
local v2400 = R.patternArg(A,K,1,"repo")

do
local v2401 = R.bin("-",R.call(P["len"],v2399),R.num("1"))
while R.bin(">=",v2401,R.num("0")) do
if R.bin("==",R.get(R.get(v2399,v2401),R.num("0")),v2400) then
do return R.get(R.get(v2399,v2401),R.num("1")) end
end
v2401 = R.assign(v2401,R.bin("-",v2401,R.num("1")))
end
do return "" end

end
return R.None
end end
error("no matching clause for project_lookup_local") end)
v2210["project_lookup_local"] = v2229
v2230 = R.fn("project_parse_units",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dir","ctx"},false,false) then
local v2402 = R.patternArg(A,K,0,"src")
local v2403 = R.patternArg(A,K,1,"dir")
local v2404 = R.patternArg(A,K,2,"ctx")

do
R.call(v729["set_lex_file"],R.bin("+",v2403,"/lib.simp"))
R.call(v297["set_source_file"],R.bin("+",v2403,"/lib.simp"))
local v2405 = R.call(v729["lex"],v2402)
local v2406 = R.list(v2405,R.num("0"),false,R.list())
local v2407 = R.call(v297["parse_program"],v2406)
R.call(v811["resolve_uses"],v2407,v2403,v2404)
do return v2407 end

end
return R.None
end end
error("no matching clause for project_parse_units") end)
v2210["project_parse_units"] = v2230
v2231 = R.fn("project_local_dirs",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2408 = R.patternArg(A,K,0,"root")
local v2409 = R.patternArg(A,K,1,"manifest")

do
local v2410 = R.list()
for v2411 in R.iter(R.get(v2409,R.num("3"))) do
if true then
local v2412 = v2411

local v2413 = R.bin("+",R.bin("+",v2408,"/"),v2412)
local v2414 = R.call(v2223,v2413)
if (R.bin(">",R.call(P["len"],v2414),R.num("0")) and R.bin("!=",R.get(v2414,R.num("0")),"")) then
R.call(P["push_back"],v2410,R.list(R.get(v2414,R.num("0")),v2413))
end
end end
for v2415 in R.iter(R.get(v2409,R.num("2"))) do
if true then
local v2416 = v2415

R.call(P["push_back"],v2410,R.list(R.get(v2416,R.num("0")),R.bin("+",R.bin("+",v2408,"/"),R.get(v2416,R.num("1")))))
end end
do return v2410 end

end
return R.None
end end
error("no matching clause for project_local_dirs") end)
v2210["project_local_dirs"] = v2231
v2232 = R.fn("proj_alloc_var",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","prefix"},false,false) then
local v2417 = R.patternArg(A,K,0,"ctx")
local v2418 = R.patternArg(A,K,1,"prefix")

do
local v2419 = R.get(v2417,R.num("11"))
local v2420 = R.get(v2419,R.num("0"))
R.set(v2419,R.num("0"),R.bin("+",v2420,R.num("1")))
do return R.bin("+",R.bin("+","_",v2418),R.call(R["str"],v2420)) end

end
return R.None
end end
error("no matching clause for proj_alloc_var") end)
v2210["proj_alloc_var"] = v2232
v2233 = R.fn("proj_add_prelude_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","line"},false,false) then
local v2421 = R.patternArg(A,K,0,"ctx")
local v2422 = R.patternArg(A,K,1,"line")

do
R.call(P["push_back"],R.get(v2421,R.num("15")),v2422)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_prelude_line") end)
v2210["proj_add_prelude_line"] = v2233
v2234 = R.fn("proj_add_external_binding",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx","alias","var"},false,false) then
local v2423 = R.patternArg(A,K,0,"ctx")
local v2424 = R.patternArg(A,K,1,"alias")
local v2425 = R.patternArg(A,K,2,"var")

do
R.call(P["push_back"],R.get(v2423,R.num("10")),R.list(v2424,v2425))
R.call(P["push_back"],R.get(v2423,R.num("14")),v2424)
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_add_external_binding") end)
v2210["proj_add_external_binding"] = v2234
v2235 = R.fn("proj_lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2426 = R.patternArg(A,K,0,"s")

do
local v2427 = R.list()
R.call(P["push_back"],v2427,"\"")
local v2428 = R.num("1")
local v2429 = R.call(P["len"],v2426)
while R.bin("<=",v2428,v2429) do
local v2430 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2426,v2428)
if R.bin("==",v2430,R.num("34")) then
R.call(P["push_back"],v2427,"\\\"")
elseif R.bin("==",v2430,R.num("92")) then
R.call(P["push_back"],v2427,"\\\\")
elseif R.bin("==",v2430,R.num("10")) then
R.call(P["push_back"],v2427,"\\n")
elseif R.bin("==",v2430,R.num("13")) then
R.call(P["push_back"],v2427,"\\r")
elseif R.bin("==",v2430,R.num("9")) then
R.call(P["push_back"],v2427,"\\t")
else
R.call(P["push_back"],v2427,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2426,v2428,v2428))
end
v2428 = R.assign(v2428,R.bin("+",v2428,R.num("1")))
end
R.call(P["push_back"],v2427,"\"")
do return R.call(P["join"],v2427,"") end

end
return R.None
end end
error("no matching clause for proj_lua_quote") end)
v2210["proj_lua_quote"] = v2235
v2236 = R.fn("proj_install_lua_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","ctx"},false,false) then
local v2431 = R.patternArg(A,K,0,"alias")
local v2432 = R.patternArg(A,K,1,"dir")
local v2433 = R.patternArg(A,K,2,"entry")
local v2434 = R.patternArg(A,K,3,"ctx")

do
if ((((R.bin("==",v2433,"") or R.bin("<",R.call(P["len"],v2433),R.num("4"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2433,R.bin("-",R.call(P["len"],v2433),R.num("3")),R.call(P["len"],v2433)),".lua")) or R.bin(">=",R.call(v2216,v2433,".."),R.num("0"))) or R.call(v2211,v2433,"/")) then
R.call(v297["fail"],R.bin("+","invalid Lua entry ",v2433))
end
local v2435 = R.bin("+",R.bin("+",v2432,"/"),v2433)
local v2436 = R.call(P["read_file"],v2435)
if R.call(P["is_err"],v2436) then
R.call(v297["fail"],R.bin("+","missing Lua dependency entry ",v2435))
end
local v2437 = R.call(P["unwrap"],v2436)
if R.call(v2211,v2437,"#!") then
v2437 = R.assign(v2437,R.bin("+","--",v2437))
end
local v2438 = R.call(v2232,v2434,"dep")
R.call(v2234,v2434,v2431,v2438)
R.call(v2233,v2434,R.bin("+",R.bin("+","local ",v2438)," = {__module=true}"))
R.call(v2233,v2434,"do")
R.call(v2233,v2434,"    local loader = loadstring or load")
R.call(v2233,v2434,R.bin("+",R.bin("+",R.bin("+",R.bin("+","    local chunk = assert(loader(",R.call(v2235,v2437)),", "),R.call(v2235,R.bin("+",R.bin("+",R.bin("+","@",v2431),"/"),v2433))),"))"))
R.call(v2233,v2434,"    local value = chunk()")
R.call(v2233,v2434,"    assert(type(value) == 'table' or type(value) == 'function', 'Lua entry must return a table or function')")
R.call(v2233,v2434,"    if type(value) == 'function' then value = {default = value} end")
R.call(v2233,v2434,R.bin("+",R.bin("+","    for k, v in pairs(value) do ",v2438),"[tostring(k)] = v end"))
R.call(v2233,v2434,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_lua_dep") end)
v2210["proj_install_lua_dep"] = v2236
v2237 = R.fn("proj_c_has",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s","sub"},false,false) then
local v2439 = R.patternArg(A,K,0,"s")
local v2440 = R.patternArg(A,K,1,"sub")

do
do return R.bin(">=",R.call(v2216,v2439,v2440),R.num("0")) end

end
return R.None
end end
error("no matching clause for proj_c_has") end)
v2210["proj_c_has"] = v2237
v2238 = R.fn("proj_c_first_word",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2441 = R.patternArg(A,K,0,"s")

do
local v2442 = R.num("1")
local v2443 = R.list()
while R.bin("<=",v2442,R.call(P["len"],v2441)) do
local v2444 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2441,v2442)
if (((R.bin(">=",v2444,R.num("65")) and R.bin("<=",v2444,R.num("90"))) or (R.bin(">=",v2444,R.num("97")) and R.bin("<=",v2444,R.num("122")))) or R.bin("==",v2444,R.num("95"))) then
R.call(P["push_back"],v2443,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2441,v2442,v2442))
v2442 = R.assign(v2442,R.bin("+",v2442,R.num("1")))
else
break
end
end
do return R.call(P["join"],v2443,"") end

end
return R.None
end end
error("no matching clause for proj_c_first_word") end)
v2210["proj_c_first_word"] = v2238
v2239 = R.fn("proj_c_skip_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2445 = R.patternArg(A,K,0,"s")

do
local v2446 = R.call(v2238,v2445)
do return (((((((((((((((R.bin("==",v2446,"if") or R.bin("==",v2446,"for")) or R.bin("==",v2446,"while")) or R.bin("==",v2446,"switch")) or R.bin("==",v2446,"return")) or R.bin("==",v2446,"else")) or R.bin("==",v2446,"sizeof")) or R.bin("==",v2446,"typedef")) or R.bin("==",v2446,"struct")) or R.bin("==",v2446,"enum")) or R.bin("==",v2446,"union")) or R.bin("==",v2446,"static")) or R.call(v2211,v2445,"#")) or R.call(v2211,v2445,"//")) or R.call(v2211,v2445,"/*")) or R.call(v2211,v2445,"*")) end

end
return R.None
end end
error("no matching clause for proj_c_skip_line") end)
v2210["proj_c_skip_line"] = v2239
v2240 = R.fn("proj_c_type",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"words"},false,false) then
local v2447 = R.patternArg(A,K,0,"words")

do
local v2448 = R.bin("+",R.bin("+"," ",v2447)," ")
if (R.call(v2237,v2448," char ") and R.call(v2237,v2448,"*")) then
do return R.list("const char *","string") end
end
if R.call(v2237,v2448," void ") then
do return R.list("void","void") end
end
if R.call(v2237,v2448," double ") then
do return R.list("double","number") end
end
if R.call(v2237,v2448," float ") then
do return R.list("float","number") end
end
if R.call(v2237,v2448," long long ") then
do return R.list("long long","integer") end
end
if R.call(v2237,v2448," unsigned long ") then
do return R.list("unsigned long","integer") end
end
if R.call(v2237,v2448," unsigned int ") then
do return R.list("unsigned int","integer") end
end
if R.call(v2237,v2448," unsigned ") then
do return R.list("unsigned int","integer") end
end
if R.call(v2237,v2448," long ") then
do return R.list("long","integer") end
end
if R.call(v2237,v2448," short ") then
do return R.list("short","integer") end
end
if R.call(v2237,v2448," size_t ") then
do return R.list("size_t","integer") end
end
if R.call(v2237,v2448," int ") then
do return R.list("int","integer") end
end
do return R.list() end

end
return R.None
end end
error("no matching clause for proj_c_type") end)
v2210["proj_c_type"] = v2240
v2241 = R.fn("proj_c_parse_param",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"param"},false,false) then
local v2449 = R.patternArg(A,K,0,"param")

do
local v2450 = R.call(v2213,v2449)
if (R.bin("==",v2450,"") or R.bin("==",v2450,"void")) then
do return R.list() end
end
local v2451 = R.call(v2240,v2450)
if R.bin("==",R.call(P["len"],v2451),R.num("0")) then
R.call(v297["fail"],R.bin("+","unsupported C parameter type ",v2450))
end
do return v2451 end

end
return R.None
end end
error("no matching clause for proj_c_parse_param") end)
v2210["proj_c_parse_param"] = v2241
v2242 = R.fn("proj_c_parse_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"line"},false,false) then
local v2452 = R.patternArg(A,K,0,"line")

do
local v2453 = R.call(v2213,v2452)
if (R.bin("==",R.call(P["len"],v2453),R.num("0")) or R.call(v2239,v2453)) then
do return R.list() end
end
local v2454 = R.call(v2215,v2453,R.num("40"),R.num("1"))
if R.bin("<=",v2454,R.num("1")) then
do return R.list() end
end
local v2455 = R.bin("-",v2454,R.num("1"))
while (R.bin(">=",v2455,R.num("1")) and (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2453,v2455),R.num("32")) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2453,v2455),R.num("9")))) do
v2455 = R.assign(v2455,R.bin("-",v2455,R.num("1")))
end
local v2456 = v2455
while R.bin(">=",v2456,R.num("1")) do
local v2457 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2453,v2456)
if ((((R.bin(">=",v2457,R.num("65")) and R.bin("<=",v2457,R.num("90"))) or (R.bin(">=",v2457,R.num("97")) and R.bin("<=",v2457,R.num("122")))) or (R.bin(">=",v2457,R.num("48")) and R.bin("<=",v2457,R.num("57")))) or R.bin("==",v2457,R.num("95"))) then
v2456 = R.assign(v2456,R.bin("-",v2456,R.num("1")))
else
break
end
end
local v2458 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2453,R.bin("+",v2456,R.num("1")),v2455)
if R.bin("==",v2458,"") then
do return R.list() end
end
local v2459 = R.call(v2215,v2453,R.num("41"),R.bin("+",v2454,R.num("1")))
if R.bin("<",v2459,R.num("0")) then
do return R.list() end
end
local v2460 = R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2453,R.bin("+",v2459,R.num("1")),R.call(P["len"],v2453)))
if ((R.bin("!=",v2460,"") and (not R.call(v2211,v2460,"{"))) and (not R.call(v2211,v2460,";"))) then
do return R.list() end
end
local v2461 = R.call(v2240,R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2453,R.num("1"),v2456)))
if R.bin("==",R.call(P["len"],v2461),R.num("0")) then
do return R.list() end
end
local v2462 = R.list()
local v2463 = R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2453,R.bin("+",v2454,R.num("1")),R.bin("-",v2459,R.num("1"))))
if (R.bin("!=",v2463,"") and R.bin("!=",v2463,"void")) then
local v2464 = R.num("1")
local v2465 = R.num("1")
while R.bin("<=",v2465,R.call(P["len"],v2463)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2463,v2465),R.num("44")) then
local v2466 = R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2463,v2464,R.bin("-",v2465,R.num("1"))))
if R.bin("!=",v2466,"") then
R.call(P["push_back"],v2462,R.call(v2241,v2466))
end
v2464 = R.assign(v2464,R.bin("+",v2465,R.num("1")))
end
v2465 = R.assign(v2465,R.bin("+",v2465,R.num("1")))
end
local v2467 = R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2463,v2464,R.call(P["len"],v2463)))
if R.bin("!=",v2467,"") then
R.call(P["push_back"],v2462,R.call(v2241,v2467))
end
end
do return R.list(v2458,R.get(v2461,R.num("0")),R.get(v2461,R.num("1")),v2462) end

end
return R.None
end end
error("no matching clause for proj_c_parse_line") end)
v2210["proj_c_parse_line"] = v2242
v2243 = R.fn("proj_c_functions",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v2468 = R.patternArg(A,K,0,"src")

do
local v2469 = R.list()
local v2470 = R.list()
for v2471 in R.iter(R.call(v2214,v2468)) do
if true then
local v2472 = v2471

local v2473 = R.call(v2242,v2472)
if (R.bin(">",R.call(P["len"],v2473),R.num("0")) and (not R.call(v2212,v2470,R.get(v2473,R.num("0"))))) then
R.call(P["push_back"],v2470,R.get(v2473,R.num("0")))
R.call(P["push_back"],v2469,v2473)
end
end end
do return v2469 end

end
return R.None
end end
error("no matching clause for proj_c_functions") end)
v2210["proj_c_functions"] = v2243
v2244 = R.fn("proj_install_c_dep",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","dir","entry","cdef_extra","ctx"},false,false) then
local v2474 = R.patternArg(A,K,0,"alias")
local v2475 = R.patternArg(A,K,1,"dir")
local v2476 = R.patternArg(A,K,2,"entry")
local v2477 = R.patternArg(A,K,3,"cdef_extra")
local v2478 = R.patternArg(A,K,4,"ctx")

do
if ((((R.bin("==",v2476,"") or R.bin("<",R.call(P["len"],v2476),R.num("3"))) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2476,R.bin("-",R.call(P["len"],v2476),R.num("1")),R.call(P["len"],v2476)),".c")) or R.bin(">=",R.call(v2216,v2476,".."),R.num("0"))) or R.call(v2211,v2476,"/")) then
R.call(v297["fail"],R.bin("+","invalid C entry ",v2476))
end
local v2479 = R.bin("+",R.bin("+",v2475,"/"),v2476)
local v2480 = R.call(P["read_file"],v2479)
if R.call(P["is_err"],v2480) then
R.call(v297["fail"],R.bin("+","missing C dependency entry ",v2479))
end
local v2481 = R.call(P["unwrap"],v2480)
local v2482 = R.call(v2243,v2481)
if R.bin("==",R.call(P["len"],v2482),R.num("0")) then
R.call(v297["fail"],R.bin("+","no C functions found in ",v2479))
end
local v2483 = R.bin("+",R.bin("+",R.call(v2258),"/c/"),R.call(R["sha256"],v2481))
R.call(R["make_dir"],v2483)
local v2484 = R.bin("+",v2483,"/lib.so")
if (not R.call(R["path_exists"],v2484)) then
local v2485 = R.call(v2257,"CC")
if R.bin("==",v2485,"") then
v2485 = R.assign(v2485,"cc")
end
local v2486 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v2485," -shared -fPIC -O2 -o "),R.call(R["shell_quote"],v2484))," "),R.call(R["shell_quote"],v2479))," -lm")
local v2487 = R.call(R["run_command"],v2486)
if R.bin("!=",R.get(v2487,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v2483)
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","compile C dependency ",v2474),": "),R.call(v2213,R.get(v2487,R.num("1")))))
end
end
local v2488 = R.list()
for v2489 in R.iter(v2482) do
if true then
local v2490 = v2489

local v2491 = R.list()
for v2492 in R.iter(R.get(v2490,R.num("3"))) do
if true then
local v2493 = v2492

R.call(P["push_back"],v2491,R.get(v2493,R.num("0")))
end end
if R.bin("==",R.call(P["len"],v2491),R.num("0")) then
R.call(P["push_back"],v2491,"void")
end
R.call(P["push_back"],v2488,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.get(v2490,R.num("1"))," "),R.get(v2490,R.num("0"))),"("),R.call(P["join"],v2491,", ")),");"))
end end
if R.bin("!=",v2477,"") then
v2488 = R.assign(v2488,R.list(v2477))
end
local v2494 = R.call(P["join"],v2488,"\n")
local v2495 = R.call(v2232,v2478,"dep")
R.call(v2234,v2478,v2474,v2495)
R.call(v2233,v2478,R.bin("+",R.bin("+","local ",v2495)," = {__module=true}"))
R.call(v2233,v2478,"do")
R.call(v2233,v2478,"    local ok, ffi = pcall(require, 'ffi')")
R.call(v2233,v2478,"    assert(ok, 'C dependency requires LuaJIT FFI')")
R.call(v2233,v2478,R.bin("+",R.bin("+","    ffi.cdef(",R.call(v2235,v2494)),")"))
R.call(v2233,v2478,R.bin("+",R.bin("+","    local lib = ffi.load(",R.call(v2235,v2484)),")"))
R.call(v2233,v2478,"    local function wrap(name)")
R.call(v2233,v2478,"        return function(...) return R.cvalue(lib[name](R.cargs(...))) end")
R.call(v2233,v2478,"    end")
for v2496 in R.iter(v2482) do
if true then
local v2497 = v2496

R.call(v2233,v2478,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    ",v2495),"[\""),R.get(v2497,R.num("0"))),"\"] = wrap(\""),R.get(v2497,R.num("0"))),"\")"))
end end
R.call(v2233,v2478,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_install_c_dep") end)
v2210["proj_install_c_dep"] = v2244
v2245 = R.fn("project_load_packages",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","ctx"},false,false) then
local v2498 = R.patternArg(A,K,0,"root")
local v2499 = R.patternArg(A,K,1,"manifest")
local v2500 = R.patternArg(A,K,2,"ctx")

do
local v2501 = R.call(v2231,v2498,v2499)
local v2502 = R.call(P["read_file"],R.bin("+",v2498,"/simp.lock"))
local v2503 = ""
if (not R.call(P["is_err"],v2502)) then
v2503 = R.assign(v2503,R.call(P["unwrap"],v2502))
end
local v2504 = R.list()
for v2505 in R.iter(R.get(v2499,R.num("1"))) do
if true then
local v2506 = v2505

local v2507 = R.get(v2506,R.num("0"))
local v2508 = R.get(v2506,R.num("1"))
local v2509 = R.get(v2506,R.num("2"))
local v2510 = R.get(v2506,R.num("3"))
local v2511 = R.get(v2506,R.num("4"))
local v2512 = ""
if R.bin(">",R.call(P["len"],v2506),R.num("5")) then
v2512 = R.assign(v2512,R.get(v2506,R.num("5")))
end
local v2513 = R.call(v2229,v2501,v2508)
if R.bin("==",v2513,"") then
local v2514 = R.call(v2265,v2503,v2508,v2509)
local v2515 = R.call(v2264,v2508,v2509,v2514)
v2513 = R.assign(v2513,R.get(v2515,R.num("0")))
end
if R.bin("==",v2510,"lua") then
R.call(v2236,v2507,v2513,v2511,v2500)
elseif R.bin("==",v2510,"c") then
R.call(v2244,v2507,v2513,v2511,v2512,v2500)
else
local v2516 = R.call(P["read_file"],R.bin("+",v2513,"/src/lib.simp"))
if R.call(P["is_err"],v2516) then
R.call(v297["fail"],R.bin("+",R.bin("+","missing package source ",v2513),"/src/lib.simp"))
end
R.call(P["push_back"],R.get(v2500,R.num("14")),v2507)
R.call(P["push_back"],v2504,R.list(v2507,R.bin("+",v2513,"/src"),R.call(P["unwrap"],v2516)))
end
end end
for v2517 in R.iter(R.get(v2499,R.num("6"))) do
if true then
local v2518 = v2517

local v2519 = R.get(v2518,R.num("0"))
local v2520 = R.get(v2518,R.num("1"))
local v2521 = R.call(v2232,v2500,"dep")
R.call(v2234,v2500,v2519,v2521)
R.call(v2233,v2500,R.bin("+",R.bin("+","local ",v2521)," = {__module=true}"))
R.call(v2233,v2500,"do")
R.call(v2233,v2500,"    local x = _G")
local v2522 = R.list()
local v2523 = R.num("1")
local v2524 = R.num("1")
while R.bin("<=",v2524,R.call(P["len"],v2520)) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2520,v2524),R.num("46")) then
R.call(P["push_back"],v2522,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2520,v2523,R.bin("-",v2524,R.num("1"))))
v2523 = R.assign(v2523,R.bin("+",v2524,R.num("1")))
end
v2524 = R.assign(v2524,R.bin("+",v2524,R.num("1")))
end
R.call(P["push_back"],v2522,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2520,v2523,R.call(P["len"],v2520)))
for v2525 in R.iter(v2522) do
if true then
local v2526 = v2525

R.call(v2233,v2500,R.bin("+",R.bin("+","    x = x[",R.call(v2235,v2526)),"]"))
end end
R.call(v2233,v2500,R.bin("+",R.bin("+","    for k, v in pairs(x) do ",v2521),"[tostring(k)] = v end"))
R.call(v2233,v2500,"end")
end end
for v2527 in R.iter(v2504) do
if true then
local v2528 = v2527

local v2529 = R.call(v2230,R.get(v2528,R.num("2")),R.get(v2528,R.num("1")),v2500)
R.call(P["push_back"],R.get(v2500,R.num("3")),R.list(R.get(v2528,R.num("0")),v2529,R.get(v2528,R.num("2"))))
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_load_packages") end)
v2210["project_load_packages"] = v2245
v2246 = R.fn("proj_hex32",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"n"},false,false) then
local v2530 = R.patternArg(A,K,0,"n")

do
local v2531 = ""
local v2532 = R.num("0")
while R.bin("<",v2532,R.num("8")) do
local v2533 = R.bin("%",v2530,R.num("16"))
v2531 = R.assign(v2531,R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],"0123456789abcdef",R.bin("+",v2533,R.num("1")),R.bin("+",v2533,R.num("1"))),v2531))
v2530 = R.assign(v2530,R.bin("/",R.bin("-",v2530,v2533),R.num("16")))
v2532 = R.assign(v2532,R.bin("+",v2532,R.num("1")))
end
do return v2531 end

end
return R.None
end end
error("no matching clause for proj_hex32") end)
v2210["proj_hex32"] = v2246
v2247 = R.fn("proj_hash_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2534 = R.patternArg(A,K,0,"s")

do
local v2535 = R.num("5381")
local v2536 = R.num("1")
local v2537 = R.call(P["len"],v2534)
while R.bin("<=",v2536,v2537) do
v2535 = R.assign(v2535,R.bin("%",R.bin("+",R.bin("*",v2535,R.num("33")),R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2534,v2536)),R.num("2147483648")))
v2536 = R.assign(v2536,R.bin("+",v2536,R.num("1")))
end
do return R.call(v2246,v2535) end

end
return R.None
end end
error("no matching clause for proj_hash_text") end)
v2210["proj_hash_text"] = v2247
v2248 = R.fn("proj_sorted_strings",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items"},false,false) then
local v2538 = R.patternArg(A,K,0,"items")

do
local v2539 = R.list()
for v2540 in R.iter(v2538) do
if true then
local v2541 = v2540

R.call(P["push_back"],v2539,v2541)
end end
local v2542 = R.list()
while R.bin(">",R.call(P["len"],v2539),R.num("0")) do
local v2543 = R.num("0")
local v2544 = R.num("1")
while R.bin("<",v2544,R.call(P["len"],v2539)) do
if R.bin("<",R.get(v2539,v2544),R.get(v2539,v2543)) then
v2543 = R.assign(v2543,v2544)
end
v2544 = R.assign(v2544,R.bin("+",v2544,R.num("1")))
end
R.call(P["push_back"],v2542,R.get(v2539,v2543))
R.call(P["remove"],v2539,v2543)
end
do return v2542 end

end
return R.None
end end
error("no matching clause for proj_sorted_strings") end)
v2210["proj_sorted_strings"] = v2248
v2249 = R.fn("proj_hash_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2545 = R.patternArg(A,K,0,"name")

do
do return ((((R.bin("==",v2545,".git") or R.bin("==",v2545,"simp.lock")) or R.bin("==",v2545,"vendor")) or R.bin("==",v2545,"dist")) or R.bin("==",v2545,"target")) end

end
return R.None
end end
error("no matching clause for proj_hash_ignored") end)
v2210["proj_hash_ignored"] = v2249
v2250 = R.fn("proj_is_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2546 = R.patternArg(A,K,0,"name")

do
do return ((R.call(v2249,v2546) or R.bin("==",v2546,".simp")) or R.call(v2211,v2546,".simp-")) end

end
return R.None
end end
error("no matching clause for proj_is_ignored") end)
v2210["proj_is_ignored"] = v2250
v2251 = R.fn("proj_tree_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v2547 = R.patternArg(A,K,0,"dir")

do
local v2548 = R.list()
R.call(v2252,v2547,"",v2548)
do return R.call(R["sha256"],R.call(P["join"],v2548,"")) end

end
return R.None
end end
error("no matching clause for proj_tree_hash") end)
v2210["proj_tree_hash"] = v2251
v2252 = R.fn("proj_tree_hash_walk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v2549 = R.patternArg(A,K,0,"dir")
local v2550 = R.patternArg(A,K,1,"base")
local v2551 = R.patternArg(A,K,2,"out")

do
for v2552 in R.iter(R.call(v2248,R.call(R["list_dir"],v2549))) do
if true then
local v2553 = v2552

if (not R.call(v2249,v2553)) then
local v2554 = R.bin("+",R.bin("+",v2549,"/"),v2553)
local v2555 = v2553
if R.bin("!=",v2550,"") then
v2555 = R.assign(v2555,R.bin("+",R.bin("+",v2550,"/"),v2553))
end
local v2556 = R.call(P["read_file"],v2554)
if R.call(P["is_err"],v2556) then
R.call(v2252,v2554,v2555,v2551)
else
R.call(P["push_back"],v2551,R.bin("+",R.bin("+",v2555,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),R.call(R["sha256"],R.call(P["unwrap"],v2556),true)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_tree_hash_walk") end)
v2210["proj_tree_hash_walk"] = v2252
v2253 = R.fn("proj_collect_file_hashes",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","base","out"},false,false) then
local v2557 = R.patternArg(A,K,0,"dir")
local v2558 = R.patternArg(A,K,1,"base")
local v2559 = R.patternArg(A,K,2,"out")

do
for v2560 in R.iter(R.call(v2248,R.call(R["list_dir"],v2557))) do
if true then
local v2561 = v2560

if (not R.call(v2250,v2561)) then
local v2562 = R.bin("+",R.bin("+",v2557,"/"),v2561)
local v2563 = v2561
if R.bin("!=",v2558,"") then
v2563 = R.assign(v2563,R.bin("+",R.bin("+",v2558,"/"),v2561))
end
local v2564 = R.call(P["read_file"],v2562)
if R.call(P["is_err"],v2564) then
R.call(v2253,v2562,v2563,v2559)
else
R.call(P["push_back"],v2559,R.list(v2563,R.call(R["sha256"],R.call(P["unwrap"],v2564))))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_collect_file_hashes") end)
v2210["proj_collect_file_hashes"] = v2253
v2254 = R.fn("proj_copy_tree",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","dst"},false,false) then
local v2565 = R.patternArg(A,K,0,"src")
local v2566 = R.patternArg(A,K,1,"dst")

do
R.call(R["make_dir"],v2566)
for v2567 in R.iter(R.call(R["list_dir"],v2565)) do
if true then
local v2568 = v2567

if (not R.call(v2250,v2568)) then
local v2569 = R.bin("+",R.bin("+",v2565,"/"),v2568)
local v2570 = R.bin("+",R.bin("+",v2566,"/"),v2568)
local v2571 = R.call(P["read_file"],v2569)
if R.call(P["is_err"],v2571) then
R.call(v2254,v2569,v2570)
else
R.call(P["unwrap"],R.call(P["write_file"],v2570,R.call(P["unwrap"],v2571)))
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_copy_tree") end)
v2210["proj_copy_tree"] = v2254
v2255 = R.fn("proj_pair_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"pairs","key"},false,false) then
local v2572 = R.patternArg(A,K,0,"pairs")
local v2573 = R.patternArg(A,K,1,"key")

do
for v2574 in R.iter(v2572) do
if true then
local v2575 = v2574

if R.bin("==",R.get(v2575,R.num("0")),v2573) then
do return R.get(v2575,R.num("1")) end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_pair_find") end)
v2210["proj_pair_find"] = v2255
v2256 = R.fn("proj_hash_find",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version"},false,false) then
local v2576 = R.patternArg(A,K,0,"hashes")
local v2577 = R.patternArg(A,K,1,"repo")
local v2578 = R.patternArg(A,K,2,"version")

do
for v2579 in R.iter(v2576) do
if true then
local v2580 = v2579

if R.bin("==",R.get(v2580,R.num("0")),v2577) then
for v2581 in R.iter(R.get(v2580,R.num("1"))) do
if true then
local v2582 = v2581

if R.bin("==",R.get(v2582,R.num("0")),v2578) then
do return R.get(v2582,R.num("1")) end
end
end end
end
end end
do return "" end

end
return R.None
end end
error("no matching clause for proj_hash_find") end)
v2210["proj_hash_find"] = v2256
v2257 = R.fn("proj_env_value",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2583 = R.patternArg(A,K,0,"name")

do
local v2584 = R.call(P["env"],v2583)
if R.call(P["is_some"],v2584) then
do return R.call(P["unwrap"],v2584) end
end
do return "" end

end
return R.None
end end
error("no matching clause for proj_env_value") end)
v2210["proj_env_value"] = v2257
v2258 = R.fn("proj_cache_root",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v2585 = R.call(v2257,"SIMP_CACHE")
if R.bin("==",v2585,"") then
local v2586 = R.call(v2257,"HOME")
if R.bin("!=",v2586,"") then
v2585 = R.assign(v2585,R.bin("+",v2586,"/.cache/simp/mod"))
else
v2585 = R.assign(v2585,".simp-cache/mod")
end
end
if (not R.call(v2211,v2585,"/")) then
v2585 = R.assign(v2585,R.bin("+",R.bin("+",R.call(R["cwd"]),"/"),v2585))
end
do return v2585 end

end
return R.None
end end
error("no matching clause for proj_cache_root") end)
v2210["proj_cache_root"] = v2258
v2259 = R.fn("proj_repo_url",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v2587 = R.patternArg(A,K,0,"repo")

do
if R.call(v2211,v2587,"github.com/") then
do return R.bin("+","https://",v2587) end
end
if (R.call(v2211,v2587,"https://") or R.call(v2211,v2587,"file:///")) then
do return v2587 end
end
R.call(v297["fail"],R.bin("+","unsupported module URL ",v2587))
do return "" end

end
return R.None
end end
error("no matching clause for proj_repo_url") end)
v2210["proj_repo_url"] = v2259
v2260 = R.fn("proj_valid_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"version"},false,false) then
local v2588 = R.patternArg(A,K,0,"version")

do
if (R.bin("<",R.call(P["len"],v2588),R.num("2")) or R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2588,R.num("1")),R.num("118"))) then
do return false end
end
local v2589 = R.num("2")
local v2590 = false
while R.bin("<=",v2589,R.call(P["len"],v2588)) do
local v2591 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2588,v2589)
if (R.bin(">=",v2591,R.num("48")) and R.bin("<=",v2591,R.num("57"))) then
v2590 = R.assign(v2590,true)
elseif (not (((((R.bin(">=",v2591,R.num("65")) and R.bin("<=",v2591,R.num("90"))) or (R.bin(">=",v2591,R.num("97")) and R.bin("<=",v2591,R.num("122")))) or R.bin("==",v2591,R.num("46"))) or R.bin("==",v2591,R.num("45"))) or R.bin("==",v2591,R.num("43")))) then
do return false end
end
v2589 = R.assign(v2589,R.bin("+",v2589,R.num("1")))
end
do return v2590 end

end
return R.None
end end
error("no matching clause for proj_valid_version") end)
v2210["proj_valid_version"] = v2260
v2261 = R.fn("proj_clean_ignored",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir"},false,false) then
local v2592 = R.patternArg(A,K,0,"dir")

do
for v2593 in R.iter(R.call(R["list_dir"],v2592)) do
if true then
local v2594 = v2593

local v2595 = R.bin("+",R.bin("+",v2592,"/"),v2594)
if R.call(v2249,v2594) then
R.call(R["remove_tree"],v2595)
else
local v2596 = R.call(P["read_file"],v2595)
if R.call(P["is_err"],v2596) then
R.call(v2261,v2595)
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_clean_ignored") end)
v2210["proj_clean_ignored"] = v2261
v2262 = R.fn("proj_run",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"cmd","what"},false,false) then
local v2597 = R.patternArg(A,K,0,"cmd")
local v2598 = R.patternArg(A,K,1,"what")

do
local v2599 = R.call(R["run_command"],v2597)
if R.bin("!=",R.get(v2599,R.num("0")),R.num("0")) then
R.call(v297["fail"],R.bin("+",R.bin("+",v2598,": "),R.call(v2213,R.get(v2599,R.num("1")))))
end
do return R.call(v2213,R.get(v2599,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_run") end)
v2210["proj_run"] = v2262
v2263 = R.fn("proj_check_cached_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"entry","src","expected"},false,false) then
local v2600 = R.patternArg(A,K,0,"entry")
local v2601 = R.patternArg(A,K,1,"src")
local v2602 = R.patternArg(A,K,2,"expected")

do
local v2603 = R.call(P["read_file"],R.bin("+",v2600,"/sha256"))
if R.call(P["is_err"],v2603) then
R.call(v297["fail"],"corrupt module cache: missing hash")
end
local v2604 = R.call(v2213,R.call(P["unwrap"],v2603))
local v2605 = R.call(v2251,v2601)
if R.bin("!=",v2604,v2605) then
R.call(v297["fail"],"corrupt module cache: hash mismatch")
end
if (R.bin("!=",v2602,"") and R.bin("!=",v2602,v2605)) then
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2602),", got "),v2605))
end
do return R.list(v2601,v2605) end

end
return R.None
end end
error("no matching clause for proj_check_cached_module") end)
v2210["proj_check_cached_module"] = v2263
v2264 = R.fn("proj_fetch_module",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo","version","expected"},false,false) then
local v2606 = R.patternArg(A,K,0,"repo")
local v2607 = R.patternArg(A,K,1,"version")
local v2608 = R.patternArg(A,K,2,"expected")

do
if (not R.call(v2260,v2607)) then
R.call(v297["fail"],R.bin("+","invalid module version ",v2607))
end
local v2609 = R.call(v2259,v2606)
local v2610 = R.call(R["sha256"],R.bin("+",R.bin("+",v2609,R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.num("0"))),v2607))
local v2611 = R.call(v2258)
R.call(R["make_dir"],v2611)
local v2612 = R.bin("+",R.bin("+",v2611,"/"),v2610)
local v2613 = R.bin("+",v2612,"/src")
if R.call(R["path_exists"],v2612) then
do return R.call(v2263,v2612,v2613,v2608) end
end
local v2614 = R.bin("+",R.bin("+",v2611,"/.fetch-"),v2610)
if R.call(R["path_exists"],v2614) then
R.call(R["remove_tree"],v2614)
end
R.call(R["make_dir"],v2614)
local v2615 = R.bin("+",v2614,"/src")
local v2616 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","git -c core.hooksPath=/dev/null clone --quiet --depth 1 --branch ",R.call(R["shell_quote"],v2607))," --single-branch "),R.call(R["shell_quote"],v2609))," "),R.call(R["shell_quote"],v2615))
local v2617 = R.call(R["run_command"],v2616)
if R.bin("!=",R.get(v2617,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v2614)
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","fetch ",v2606),"@"),v2607),": "),R.call(v2213,R.get(v2617,R.num("1")))))
end
R.call(v2261,v2615)
if R.call(R["path_exists"],R.bin("+",v2615,"/.git")) then
R.call(R["remove_tree"],R.bin("+",v2615,"/.git"))
end
local v2618 = R.call(v2251,v2615)
if (R.bin("!=",v2608,"") and R.bin("!=",v2608,v2618)) then
R.call(R["remove_tree"],v2614)
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2608),", got "),v2618))
end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2614,"/sha256"),v2618))
local v2619 = R.call(R["run_command"],R.bin("+",R.bin("+",R.bin("+","mv ",R.call(R["shell_quote"],v2614))," "),R.call(R["shell_quote"],v2612)))
if R.bin("!=",R.get(v2619,R.num("0")),R.num("0")) then
R.call(R["remove_tree"],v2614)
if R.call(R["path_exists"],v2612) then
do return R.call(v2263,v2612,v2613,v2608) end
end
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","cannot install module cache ",v2606),"@"),v2607),": "),R.call(v2213,R.get(v2619,R.num("1")))))
end
do return R.list(v2613,v2618) end

end
return R.None
end end
error("no matching clause for proj_fetch_module") end)
v2210["proj_fetch_module"] = v2264
v2265 = R.fn("proj_lock_get_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lock","repo","version"},false,false) then
local v2620 = R.patternArg(A,K,0,"lock")
local v2621 = R.patternArg(A,K,1,"repo")
local v2622 = R.patternArg(A,K,2,"version")

do
if R.bin("==",v2620,"") then
do return "" end
end
local v2623 = R.bin("+",R.bin("+","\"",v2621),"\": {")
local v2624 = R.call(v2216,v2620,v2623)
if R.bin("<",v2624,R.num("0")) then
do return "" end
end
local v2625 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2620,R.bin("+",v2624,R.call(P["len"],v2623)),R.call(P["len"],v2620))
local v2626 = R.bin("+",R.bin("+","\"",v2622),"\": \"")
local v2627 = R.call(v2216,v2625,v2626)
if R.bin("<",v2627,R.num("0")) then
do return "" end
end
local v2628 = R.bin("+",v2627,R.call(P["len"],v2626))
local v2629 = R.call(v2215,v2625,R.num("34"),v2628)
if R.bin("<",v2629,R.num("0")) then
do return "" end
end
do return R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2625,v2628,R.bin("-",v2629,R.num("1"))) end

end
return R.None
end end
error("no matching clause for proj_lock_get_hash") end)
v2210["proj_lock_get_hash"] = v2265
v2266 = R.fn("proj_cmp_num_text",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v2630 = R.patternArg(A,K,0,"a")
local v2631 = R.patternArg(A,K,1,"b")

do
local v2632 = R.num("1")
while (R.bin("<",v2632,R.call(P["len"],v2630)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2630,v2632),R.num("48"))) do
v2632 = R.assign(v2632,R.bin("+",v2632,R.num("1")))
end
local v2633 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2630,v2632,R.call(P["len"],v2630))
local v2634 = R.num("1")
while (R.bin("<",v2634,R.call(P["len"],v2631)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2631,v2634),R.num("48"))) do
v2634 = R.assign(v2634,R.bin("+",v2634,R.num("1")))
end
local v2635 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2631,v2634,R.call(P["len"],v2631))
if R.bin("!=",R.call(P["len"],v2633),R.call(P["len"],v2635)) then
if R.bin(">",R.call(P["len"],v2633),R.call(P["len"],v2635)) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end
end
if R.bin("==",v2633,v2635) then
do return R.num("0") end
end
if R.bin(">",v2633,v2635) then
do return R.num("1") end
end
do return R.neg(R.num("1")) end

end
return R.None
end end
error("no matching clause for proj_cmp_num_text") end)
v2210["proj_cmp_num_text"] = v2266
v2267 = R.fn("proj_version_gt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"a","b"},false,false) then
local v2636 = R.patternArg(A,K,0,"a")
local v2637 = R.patternArg(A,K,1,"b")

do
if R.bin("==",v2637,"") then
do return true end
end
if R.bin("==",v2636,v2637) then
do return false end
end
local v2638 = v2636
if (R.bin(">",R.call(P["len"],v2638),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2638,R.num("1")),R.num("118"))) then
v2638 = R.assign(v2638,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2638,R.num("2"),R.call(P["len"],v2638)))
end
local v2639 = v2637
if (R.bin(">",R.call(P["len"],v2639),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2639,R.num("1")),R.num("118"))) then
v2639 = R.assign(v2639,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2639,R.num("2"),R.call(P["len"],v2639)))
end
local v2640 = R.call(v2268,v2638)
local v2641 = R.call(v2268,v2639)
local v2642 = R.num("0")
while (R.bin("<",v2642,R.call(P["len"],v2640)) or R.bin("<",v2642,R.call(P["len"],v2641))) do
local v2643 = "0"
local v2644 = "0"
if R.bin("<",v2642,R.call(P["len"],v2640)) then
v2643 = R.assign(v2643,R.get(v2640,v2642))
end
if R.bin("<",v2642,R.call(P["len"],v2641)) then
v2644 = R.assign(v2644,R.get(v2641,v2642))
end
local v2645 = R.call(v2266,v2643,v2644)
if R.bin("!=",v2645,R.num("0")) then
do return R.bin(">",v2645,R.num("0")) end
end
v2642 = R.assign(v2642,R.bin("+",v2642,R.num("1")))
end
do return R.bin(">",v2636,v2637) end

end
return R.None
end end
error("no matching clause for proj_version_gt") end)
v2210["proj_version_gt"] = v2267
v2268 = R.fn("pro_split_ver",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2646 = R.patternArg(A,K,0,"s")

do
local v2647 = R.list()
local v2648 = R.num("1")
local v2649 = R.num("1")
while R.bin("<=",v2649,R.call(P["len"],v2646)) do
local v2650 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2646,v2649)
if (R.bin("==",v2650,R.num("46")) or R.bin("==",v2650,R.num("45"))) then
R.call(P["push_back"],v2647,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2646,v2648,R.bin("-",v2649,R.num("1"))))
v2648 = R.assign(v2648,R.bin("+",v2649,R.num("1")))
end
v2649 = R.assign(v2649,R.bin("+",v2649,R.num("1")))
end
if R.bin("<=",v2648,R.call(P["len"],v2646)) then
R.call(P["push_back"],v2647,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2646,v2648,R.call(P["len"],v2646)))
end
do return v2647 end

end
return R.None
end end
error("no matching clause for pro_split_ver") end)
v2210["pro_split_ver"] = v2268
v2269 = R.fn("proj_record_hash",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"hashes","repo","version","h"},false,false) then
local v2651 = R.patternArg(A,K,0,"hashes")
local v2652 = R.patternArg(A,K,1,"repo")
local v2653 = R.patternArg(A,K,2,"version")
local v2654 = R.patternArg(A,K,3,"h")

do
for v2655 in R.iter(v2651) do
if true then
local v2656 = v2655

if R.bin("==",R.get(v2656,R.num("0")),v2652) then
for v2657 in R.iter(R.get(v2656,R.num("1"))) do
if true then
local v2658 = v2657

if R.bin("==",R.get(v2658,R.num("0")),v2653) then
do return R["None"] end
end
end end
R.call(P["push_back"],R.get(v2656,R.num("1")),R.list(v2653,v2654))
do return R["None"] end
end
end end
R.call(P["push_back"],v2651,R.list(v2652,R.list(R.list(v2653,v2654))))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_hash") end)
v2210["proj_record_hash"] = v2269
v2270 = R.fn("proj_record_selected",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"selected","repo","version"},false,false) then
local v2659 = R.patternArg(A,K,0,"selected")
local v2660 = R.patternArg(A,K,1,"repo")
local v2661 = R.patternArg(A,K,2,"version")

do
local v2662 = R.call(v2255,v2659,v2660)
if R.bin("==",v2662,"") then
R.call(P["push_back"],v2659,R.list(v2660,v2661))
elseif R.call(v2267,v2661,v2662) then
for v2663 in R.iter(v2659) do
if true then
local v2664 = v2663

if R.bin("==",R.get(v2664,R.num("0")),v2660) then
R.set(v2664,R.num("1"),v2661)
end
end end
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_selected") end)
v2210["proj_record_selected"] = v2270
v2271 = R.fn("proj_record_dir",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dirs","repo","dir"},false,false) then
local v2665 = R.patternArg(A,K,0,"dirs")
local v2666 = R.patternArg(A,K,1,"repo")
local v2667 = R.patternArg(A,K,2,"dir")

do
for v2668 in R.iter(v2665) do
if true then
local v2669 = v2668

if R.bin("==",R.get(v2669,R.num("0")),v2666) then
do return R["None"] end
end
end end
R.call(P["push_back"],v2665,R.list(v2666,v2667))
do return R["None"] end

end
return R.None
end end
error("no matching clause for proj_record_dir") end)
v2210["proj_record_dir"] = v2271
v2272 = R.fn("proj_collect_deps",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","local_dirs","selected","hashes","lock_text","locked"},false,false) then
local v2670 = R.patternArg(A,K,0,"root")
local v2671 = R.patternArg(A,K,1,"manifest")
local v2672 = R.patternArg(A,K,2,"local_dirs")
local v2673 = R.patternArg(A,K,3,"selected")
local v2674 = R.patternArg(A,K,4,"hashes")
local v2675 = R.patternArg(A,K,5,"lock_text")
local v2676 = R.patternArg(A,K,6,"locked")

do
local v2677 = R.list()
for v2678 in R.iter(R.get(v2671,R.num("1"))) do
if true then
local v2679 = v2678

R.call(P["push_back"],v2677,v2679)
end end
local v2680 = R.list()
local v2681 = R.list()
local v2682 = R.num("0")
while R.bin("<",v2682,R.call(P["len"],v2677)) do
local v2683 = R.get(v2677,v2682)
local v2684 = R.get(v2683,R.num("0"))
local v2685 = R.get(v2683,R.num("1"))
local v2686 = R.get(v2683,R.num("2"))
local v2687 = R.get(v2683,R.num("3"))
if R.bin("==",v2685,"") then
R.call(v297["fail"],R.bin("+",R.bin("+","dependency ",v2684)," has no git repository"))
end
if R.bin("==",v2686,"") then
R.call(v297["fail"],R.bin("+",R.bin("+","dependency ",v2684)," has no version"))
end
local v2688 = R.bin("+",R.bin("+",v2685,"@"),v2686)
if R.bin("==",R.call(v2255,v2680,v2688),"") then
R.call(P["push_back"],v2680,R.list(v2688,"1"))
local v2689 = ""
if v2676 then
v2689 = R.assign(v2689,R.call(v2265,v2675,v2685,v2686))
if R.bin("==",v2689,"") then
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","simp.lock missing ",v2685),"@"),v2686))
end
end
local v2690 = R.call(v2229,v2672,v2685)
local v2691 = ""
if R.bin("!=",v2690,"") then
v2691 = R.assign(v2691,R.call(v2251,v2690))
if (R.bin("!=",v2689,"") and R.bin("!=",v2689,v2691)) then
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","module hash mismatch: expected ",v2689),", got "),v2691))
end
else
local v2692 = R.call(v2264,v2685,v2686,v2689)
v2690 = R.assign(v2690,R.get(v2692,R.num("0")))
v2691 = R.assign(v2691,R.get(v2692,R.num("1")))
end
R.call(v2271,v2681,v2685,v2690)
R.call(v2270,v2673,v2685,v2686)
R.call(v2269,v2674,v2685,v2686,v2691)
local v2693 = R.call(v2223,v2690)
if R.bin(">",R.call(P["len"],v2693),R.num("0")) then
for v2694 in R.iter(R.get(v2693,R.num("1"))) do
if true then
local v2695 = v2694

R.call(P["push_back"],v2677,v2695)
end end
end
end
v2682 = R.assign(v2682,R.bin("+",v2682,R.num("1")))
end
do return R.list(v2673,v2674,v2681) end

end
return R.None
end end
error("no matching clause for proj_collect_deps") end)
v2210["proj_collect_deps"] = v2272
v2273 = R.fn("proj_build_lock",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest","selected","hashes"},false,false) then
local v2696 = R.patternArg(A,K,0,"root")
local v2697 = R.patternArg(A,K,1,"manifest")
local v2698 = R.patternArg(A,K,2,"selected")
local v2699 = R.patternArg(A,K,3,"hashes")

do
local v2700 = R.call(R["sha256"],R.call(v2226,v2696))
local v2701 = R.list()
for v2702 in R.iter(v2698) do
if true then
local v2703 = v2702

R.call(P["push_back"],v2701,R.get(v2703,R.num("0")))
end end
v2701 = R.assign(v2701,R.call(v2248,v2701))
local v2704 = R.list("{","  \"format\": 1,",R.bin("+",R.bin("+","  \"root\": \"",v2700),"\","))
if R.bin("==",R.call(P["len"],v2701),R.num("0")) then
R.call(P["push_back"],v2704,"  \"selected\": {},")
else
R.call(P["push_back"],v2704,"  \"selected\": {")
local v2705 = R.num("0")
while R.bin("<",v2705,R.call(P["len"],v2701)) do
local v2706 = R.get(v2701,v2705)
local v2707 = ","
if R.bin("==",v2705,R.bin("-",R.call(P["len"],v2701),R.num("1"))) then
v2707 = R.assign(v2707,"")
end
R.call(P["push_back"],v2704,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","    \"",v2706),"\": \""),R.call(v2255,v2698,v2706)),"\""),v2707))
v2705 = R.assign(v2705,R.bin("+",v2705,R.num("1")))
end
R.call(P["push_back"],v2704,"  },")
end
local v2708 = R.list()
for v2709 in R.iter(v2699) do
if true then
local v2710 = v2709

R.call(P["push_back"],v2708,R.get(v2710,R.num("0")))
end end
v2708 = R.assign(v2708,R.call(v2248,v2708))
if R.bin("==",R.call(P["len"],v2708),R.num("0")) then
R.call(P["push_back"],v2704,"  \"hashes\": {}")
else
R.call(P["push_back"],v2704,"  \"hashes\": {")
local v2711 = R.num("0")
while R.bin("<",v2711,R.call(P["len"],v2708)) do
local v2712 = R.get(v2708,v2711)
local v2713 = ","
if R.bin("==",v2711,R.bin("-",R.call(P["len"],v2708),R.num("1"))) then
v2713 = R.assign(v2713,"")
end
R.call(P["push_back"],v2704,R.bin("+",R.bin("+","    \"",v2712),"\": {"))
local v2714 = R.list()
for v2715 in R.iter(v2699) do
if true then
local v2716 = v2715

if R.bin("==",R.get(v2716,R.num("0")),v2712) then
for v2717 in R.iter(R.get(v2716,R.num("1"))) do
if true then
local v2718 = v2717

R.call(P["push_back"],v2714,R.get(v2718,R.num("0")))
end end
end
end end
v2714 = R.assign(v2714,R.call(v2248,v2714))
local v2719 = R.num("0")
while R.bin("<",v2719,R.call(P["len"],v2714)) do
local v2720 = R.get(v2714,v2719)
local v2721 = ","
if R.bin("==",v2719,R.bin("-",R.call(P["len"],v2714),R.num("1"))) then
v2721 = R.assign(v2721,"")
end
local v2722 = R.call(v2256,v2699,v2712,v2720)
R.call(P["push_back"],v2704,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","      \"",v2720),"\": \""),v2722),"\""),v2721))
v2719 = R.assign(v2719,R.bin("+",v2719,R.num("1")))
end
R.call(P["push_back"],v2704,R.bin("+","    }",v2713))
v2711 = R.assign(v2711,R.bin("+",v2711,R.num("1")))
end
R.call(P["push_back"],v2704,"  }")
end
R.call(P["push_back"],v2704,"}")
do return R.bin("+",R.call(P["join"],v2704,"\n"),"\n") end

end
return R.None
end end
error("no matching clause for proj_build_lock") end)
v2210["proj_build_lock"] = v2273
v2274 = R.fn("project_sync",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","locked"},false,false) then
local v2723 = R.patternArg(A,K,0,"root")
local v2724 = R.patternArg(A,K,1,"locked")

do
local v2725 = R.call(v2223,v2723)
if R.bin("==",R.call(P["len"],v2725),R.num("0")) then
R.call(v297["fail"],R.bin("+","not a Simp project: ",v2723))
end
local v2726 = R.call(v2231,v2723,v2725)
local v2727 = R.bin("+",v2723,"/simp.lock")
local v2728 = R.call(P["read_file"],v2727)
local v2729 = ""
if (not R.call(P["is_err"],v2728)) then
v2729 = R.assign(v2729,R.call(P["unwrap"],v2728))
end
local v2730 = R.list()
local v2731 = R.list()
local v2732 = R.call(v2272,v2723,v2725,v2726,v2730,v2731,v2729,v2724)
v2730 = R.assign(v2730,R.get(v2732,R.num("0")))
v2731 = R.assign(v2731,R.get(v2732,R.num("1")))
local v2733 = R.call(v2273,v2723,v2725,v2730,v2731)
if v2724 then
if R.bin("==",v2729,"") then
R.call(v297["fail"],"simp.lock is missing")
end
if R.bin("!=",v2729,v2733) then
R.call(v297["fail"],"simp.lock differs from resolved graph")
end
do return R["None"] end
end
if R.bin("!=",v2729,v2733) then
R.call(P["unwrap"],R.call(P["write_file"],v2727,v2733))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_sync") end)
v2210["project_sync"] = v2274
v2275 = R.fn("project_init",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","module"},false,false) then
local v2734 = R.patternArg(A,K,0,"root")
local v2735 = R.patternArg(A,K,1,"module")

do
if R.call(R["path_exists"],R.bin("+",v2734,"/simp.toml")) then
R.call(v297["fail"],R.bin("+","simp.toml already exists in ",v2734))
end
if R.bin("==",v2735,"") then
R.call(v297["fail"],"module path must not be empty")
end
R.call(R["make_dir"],v2734)
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2734,"/simp.toml"),R.bin("+",R.bin("+","module = \"",v2735),"\"\ntarget = \"luajit\"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_init") end)
v2210["project_init"] = v2275
v2276 = R.fn("proj_dep_line",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"alias","repo","version","kind","entry"},false,false) then
local v2736 = R.patternArg(A,K,0,"alias")
local v2737 = R.patternArg(A,K,1,"repo")
local v2738 = R.patternArg(A,K,2,"version")
local v2739 = R.patternArg(A,K,3,"kind")
local v2740 = R.patternArg(A,K,4,"entry")

do
local v2741 = R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v2736," = { git = \""),v2737),"\", version = \""),v2738),"\"")
if R.bin("!=",v2739,"") then
v2741 = R.assign(v2741,R.bin("+",R.bin("+",R.bin("+",v2741,", kind = \""),v2739),"\""))
end
if R.bin("!=",v2740,"") then
v2741 = R.assign(v2741,R.bin("+",R.bin("+",R.bin("+",v2741,", entry = \""),v2740),"\""))
end
do return R.bin("+",v2741," }") end

end
return R.None
end end
error("no matching clause for proj_dep_line") end)
v2210["proj_dep_line"] = v2276
v2277 = R.fn("project_add_dependency",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","alias","repo","version","kind","entry"},false,false) then
local v2742 = R.patternArg(A,K,0,"root")
local v2743 = R.patternArg(A,K,1,"alias")
local v2744 = R.patternArg(A,K,2,"repo")
local v2745 = R.patternArg(A,K,3,"version")
local v2746 = R.patternArg(A,K,4,"kind")
local v2747 = R.patternArg(A,K,5,"entry")

do
local v2748 = R.bin("+",v2742,"/simp.toml")
local v2749 = R.call(P["read_file"],v2748)
if R.call(P["is_err"],v2749) then
R.call(v297["fail"],R.bin("+","not a Simp project: ",v2742))
end
local v2750 = R.call(v2214,R.call(P["unwrap"],v2749))
local v2751 = R.call(v2276,v2743,v2744,v2745,v2746,v2747)
local v2752 = R.neg(R.num("1"))
local v2753 = R.call(P["len"],v2750)
local v2754 = R.num("0")
while R.bin("<",v2754,R.call(P["len"],v2750)) do
local v2755 = R.call(v2213,R.get(v2750,v2754))
if (R.bin(">",R.call(P["len"],v2755),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2755,R.num("1"),R.num("1")),"[")) then
local v2756 = R.call(v2215,v2755,R.num("93"),R.num("2"))
local v2757 = ""
if R.bin(">",v2756,R.num("0")) then
v2757 = R.assign(v2757,R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2755,R.num("2"),R.bin("-",v2756,R.num("1")))))
end
if (R.bin(">=",v2752,R.num("0")) and R.bin("==",v2753,R.call(P["len"],v2750))) then
v2753 = R.assign(v2753,v2754)
end
if R.bin("==",v2757,"dependencies") then
v2752 = R.assign(v2752,v2754)
end
end
v2754 = R.assign(v2754,R.bin("+",v2754,R.num("1")))
end
if R.bin("<",v2752,R.num("0")) then
local v2758 = R.list()
for v2759 in R.iter(v2750) do
if true then
local v2760 = v2759

R.call(P["push_back"],v2758,v2760)
end end
if (R.bin(">",R.call(P["len"],v2758),R.num("0")) and R.bin("!=",R.call(v2213,R.get(v2758,R.bin("-",R.call(P["len"],v2758),R.num("1")))),"")) then
R.call(P["push_back"],v2758,"")
end
R.call(P["push_back"],v2758,"[dependencies]")
R.call(P["push_back"],v2758,v2751)
R.call(P["unwrap"],R.call(P["write_file"],v2748,R.bin("+",R.call(P["join"],v2758,"\n"),"\n")))
do return R["None"] end
end
local v2761 = R.neg(R.num("1"))
local v2762 = R.bin("+",v2752,R.num("1"))
while (R.bin("<",v2762,v2753) and R.bin("<",v2761,R.num("0"))) do
local v2763 = R.call(v2213,R.get(v2750,v2762))
if (R.bin(">",R.call(P["len"],v2763),R.num("0")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2763,R.num("1"),R.num("1")),"#")) then
local v2764 = R.call(v2215,v2763,R.num("61"),R.num("1"))
if (R.bin(">",v2764,R.num("0")) and R.bin("==",R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2763,R.num("1"),R.bin("-",v2764,R.num("1")))),v2743)) then
v2761 = R.assign(v2761,v2762)
end
end
v2762 = R.assign(v2762,R.bin("+",v2762,R.num("1")))
end
local v2765 = R.list()
v2754 = R.assign(v2754,R.num("0"))
while R.bin("<",v2754,R.call(P["len"],v2750)) do
if (R.bin("<",v2761,R.num("0")) and R.bin("==",v2754,v2753)) then
R.call(P["push_back"],v2765,v2751)
end
if R.bin("==",v2754,v2761) then
R.call(P["push_back"],v2765,v2751)
else
R.call(P["push_back"],v2765,R.get(v2750,v2754))
end
v2754 = R.assign(v2754,R.bin("+",v2754,R.num("1")))
end
if (R.bin("<",v2761,R.num("0")) and R.bin("==",v2753,R.call(P["len"],v2750))) then
R.call(P["push_back"],v2765,v2751)
end
R.call(P["unwrap"],R.call(P["write_file"],v2748,R.bin("+",R.call(P["join"],v2765,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_add_dependency") end)
v2210["project_add_dependency"] = v2277
v2278 = R.fn("proj_collect_use_roots",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","used"},false,false) then
local v2766 = R.patternArg(A,K,0,"dir")
local v2767 = R.patternArg(A,K,1,"used")

do
for v2768 in R.iter(R.call(R["list_dir"],v2766)) do
if true then
local v2769 = v2768

local v2770 = R.bin("+",R.bin("+",v2766,"/"),v2769)
local v2771 = R.call(P["read_file"],v2770)
if R.call(P["is_err"],v2771) then
R.call(v2278,v2770,v2767)
elseif ((R.call(v2211,v2769,"") and R.bin(">=",R.call(P["len"],v2769),R.num("5"))) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2769,R.bin("-",R.call(P["len"],v2769),R.num("4")),R.call(P["len"],v2769)),".simp")) then
for v2772 in R.iter(R.call(v2214,R.call(P["unwrap"],v2771))) do
if true then
local v2773 = v2772

local v2774 = R.call(v2213,v2773)
if R.call(v2211,v2774,"use ") then
local v2775 = R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2774,R.num("5"),R.call(P["len"],v2774)))
local v2776 = R.num("1")
while (R.bin("<=",v2776,R.call(P["len"],v2775)) and ((((R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2775,v2776),R.num("48")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2775,v2776),R.num("57"))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2775,v2776),R.num("65")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2775,v2776),R.num("90")))) or (R.bin(">=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2775,v2776),R.num("97")) and R.bin("<=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2775,v2776),R.num("122")))) or R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2775,v2776),R.num("95")))) do
v2776 = R.assign(v2776,R.bin("+",v2776,R.num("1")))
end
local v2777 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2775,R.num("1"),R.bin("-",v2776,R.num("1")))
if (R.bin("!=",v2777,"") and (not R.call(v2212,v2767,v2777))) then
R.call(P["push_back"],v2767,v2777)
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
v2210["proj_collect_use_roots"] = v2278
v2279 = R.fn("project_tidy",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2778 = R.patternArg(A,K,0,"root")

do
local v2779 = R.call(v2223,v2778)
if R.bin("==",R.call(P["len"],v2779),R.num("0")) then
R.call(v297["fail"],R.bin("+","not a Simp project: ",v2778))
end
local v2780 = R.list()
R.call(v2278,R.bin("+",v2778,"/src"),v2780)
local v2781 = R.bin("+",v2778,"/simp.toml")
local v2782 = R.call(P["read_file"],v2781)
if R.call(P["is_err"],v2782) then
do return R["None"] end
end
local v2783 = R.call(v2214,R.call(P["unwrap"],v2782))
local v2784 = R.list()
local v2785 = false
for v2786 in R.iter(v2783) do
if true then
local v2787 = v2786

local v2788 = R.call(v2213,v2787)
if (R.bin(">",R.call(P["len"],v2788),R.num("0")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2788,R.num("1"),R.num("1")),"[")) then
local v2789 = R.call(v2215,v2788,R.num("93"),R.num("2"))
local v2790 = ""
if R.bin(">",v2789,R.num("0")) then
v2790 = R.assign(v2790,R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2788,R.num("2"),R.bin("-",v2789,R.num("1")))))
end
v2785 = R.assign(v2785,R.bin("==",v2790,"dependencies"))
R.call(P["push_back"],v2784,v2787)
elseif ((v2785 and R.bin(">",R.call(P["len"],v2788),R.num("0"))) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2788,R.num("1"),R.num("1")),"#")) then
local v2791 = R.call(v2215,v2788,R.num("61"),R.num("1"))
if R.bin(">",v2791,R.num("0")) then
local v2792 = R.call(v2213,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2788,R.num("1"),R.bin("-",v2791,R.num("1"))))
if R.call(v2212,v2780,v2792) then
R.call(P["push_back"],v2784,v2787)
end
else
do local unused = R["None"] end
end
else
R.call(P["push_back"],v2784,v2787)
end
end end
R.call(P["unwrap"],R.call(P["write_file"],v2781,R.bin("+",R.call(P["join"],v2784,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_tidy") end)
v2210["project_tidy"] = v2279
v2280 = R.fn("project_vendor",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root"},false,false) then
local v2793 = R.patternArg(A,K,0,"root")

do
R.call(v2274,v2793,true)
local v2794 = R.call(v2223,v2793)
local v2795 = R.call(v2231,v2793,v2794)
local v2796 = R.call(P["unwrap"],R.call(P["read_file"],R.bin("+",v2793,"/simp.lock")))
local v2797 = R.list()
local v2798 = R.list()
local v2799 = R.call(v2272,v2793,v2794,v2795,v2797,v2798,v2796,true)
v2797 = R.assign(v2797,R.get(v2799,R.num("0")))
local v2800 = R.get(v2799,R.num("2"))
local v2801 = R.bin("+",v2793,"/vendor")
if R.call(R["path_exists"],v2801) then
R.call(v297["fail"],R.bin("+","refusing to overwrite existing ",v2801))
end
R.call(R["make_dir"],v2801)
local v2802 = R.list("[packages]")
for v2803 in R.iter(v2797) do
if true then
local v2804 = v2803

local v2805 = R.get(v2804,R.num("0"))
local v2806 = R.get(v2804,R.num("1"))
local v2807 = R.call(v2255,v2800,v2805)
if R.bin("==",v2807,"") then
R.call(v297["fail"],R.bin("+","missing resolved directory for ",v2805))
end
local v2808 = R.call(R["sha256"],v2805)
R.call(v2254,v2807,R.bin("+",R.bin("+",v2801,"/"),v2808))
R.call(P["push_back"],v2802,R.bin("+",R.bin("+","[packages.\"",v2805),"\"]"))
R.call(P["push_back"],v2802,R.bin("+",R.bin("+","dir = \"",v2808),"\""))
R.call(P["push_back"],v2802,R.bin("+",R.bin("+","version = \"",v2806),"\""))
local v2809 = R.list()
R.call(v2253,v2807,"",v2809)
R.call(P["push_back"],v2802,R.bin("+",R.bin("+","[packages.\"",v2805),"\".files]"))
for v2810 in R.iter(v2809) do
if true then
local v2811 = v2810

R.call(P["push_back"],v2802,R.bin("+",R.bin("+",R.bin("+",R.bin("+","\"",R.get(v2811,R.num("0"))),"\" = '"),R.get(v2811,R.num("1"))),"'"))
end end
end end
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2801,"/index.toml"),R.bin("+",R.call(P["join"],v2802,"\n"),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for project_vendor") end)
v2210["project_vendor"] = v2280
end
v1 = R.fn("new_ctx",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
do return R.list(R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(),R.list(R.num("0")),R.list(),R.list(),R.list(),R.list(),R.list(),R.map("",{})) end

end
return R.None
end end
error("no matching clause for new_ctx") end)
v2 = R.fn("ctx_digest",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","ctx"},false,false) then
local v2812 = R.patternArg(A,K,0,"src")
local v2813 = R.patternArg(A,K,1,"ctx")

do
local v2814 = R.list(v2812)
for v2815 in R.iter(R.get(v2813,R.num("3"))) do
if true then
local v2816 = v2815

if R.bin(">",R.call(P["len"],v2816),R.num("2")) then
R.call(P["push_back"],v2814,R.get(v2816,R.num("2")))
end
end end
if R.bin(">",R.call(P["len"],v2813),R.num("15")) then
for v2817 in R.iter(R.get(v2813,R.num("15"))) do
if true then
local v2818 = v2817

R.call(P["push_back"],v2814,v2818)
end end
end
do return R.call(v2210["proj_hash_text"],R.call(P["join"],v2814,"\n")) end

end
return R.None
end end
error("no matching clause for ctx_digest") end)
v3 = R.fn("json_escape",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v2819 = R.patternArg(A,K,0,"s")

do
local v2820 = R.list()
local v2821 = R.num("1")
local v2822 = R.call(P["len"],v2819)
while R.bin("<=",v2821,v2822) do
local v2823 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2819,v2821)
if R.bin("==",v2823,R.num("34")) then
R.call(P["push_back"],v2820,"\\\"")
elseif R.bin("==",v2823,R.num("92")) then
R.call(P["push_back"],v2820,"\\\\")
elseif R.bin("==",v2823,R.num("10")) then
R.call(P["push_back"],v2820,"\\n")
elseif R.bin("==",v2823,R.num("13")) then
R.call(P["push_back"],v2820,"\\r")
elseif R.bin("==",v2823,R.num("9")) then
R.call(P["push_back"],v2820,"\\t")
else
R.call(P["push_back"],v2820,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2819,v2821,v2821))
end
v2821 = R.assign(v2821,R.bin("+",v2821,R.num("1")))
end
do return R.call(P["join"],v2820,"") end

end
return R.None
end end
error("no matching clause for json_escape") end)
v4 = R.fn("build_cache_content",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"digest","output"},false,false) then
local v2824 = R.patternArg(A,K,0,"digest")
local v2825 = R.patternArg(A,K,1,"output")

do
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","{\"digest\": \"",R.call(v3,v2824)),"\", \"output\": \""),R.call(v3,v2825)),"\"}"),"\n") end

end
return R.None
end end
error("no matching clause for build_cache_content") end)
v5 = R.fn("build_cache_read",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2826 = R.patternArg(A,K,0,"root")
local v2827 = R.patternArg(A,K,1,"output")
local v2828 = R.patternArg(A,K,2,"digest")

do
local v2829 = R.call(P["read_file"],R.bin("+",v2826,"/.simp/cache/build.json"))
if R.call(P["is_err"],v2829) then
do return false end
end
local v2830 = R.call(v4,v2828,v2827)
do return (R.bin("==",R.call(P["unwrap"],v2829),v2830) and R.call(R["path_exists"],v2827)) end

end
return R.None
end end
error("no matching clause for build_cache_read") end)
v6 = R.fn("build_cache_write",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output","digest"},false,false) then
local v2831 = R.patternArg(A,K,0,"root")
local v2832 = R.patternArg(A,K,1,"output")
local v2833 = R.patternArg(A,K,2,"digest")

do
R.call(R["make_dir"],R.bin("+",v2831,"/.simp/cache"))
R.call(P["unwrap"],R.call(P["write_file"],R.bin("+",v2831,"/.simp/cache/build.json"),R.call(v4,v2833,v2832)))
do return R["None"] end

end
return R.None
end end
error("no matching clause for build_cache_write") end)
v7 = R.fn("abort_parse_errors",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
if R.bin(">",R.call(v297["parser_error_count"]),R.num("0")) then
R.call(v297["print_parser_diagnostics"])
R.call(P["exit"],R.num("1"))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for abort_parse_errors") end)
v8 = R.fn("opaque_aliases",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ctx"},false,false) then
local v2834 = R.patternArg(A,K,0,"ctx")

do
local v2835 = R.list()
if R.bin(">",R.call(P["len"],v2834),R.num("14")) then
for v2836 in R.iter(R.get(v2834,R.num("14"))) do
if true then
local v2837 = v2836

local v2838 = false
for v2839 in R.iter(R.get(v2834,R.num("3"))) do
if true then
local v2840 = v2839

if R.bin("==",R.get(v2840,R.num("0")),v2837) then
v2838 = R.assign(v2838,true)
end
end end
if ((not v2838) and (not R.call(v12,v2835,v2837))) then
R.call(P["push_back"],v2835,v2837)
end
end end
end
do return v2835 end

end
return R.None
end end
error("no matching clause for opaque_aliases") end)
v9 = R.fn("check_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts","ctx","file"},false,false) then
local v2841 = R.patternArg(A,K,0,"stmts")
local v2842 = R.patternArg(A,K,1,"ctx")
local v2843 = R.patternArg(A,K,2,"file")

do
R.call(v1808["check_loaded_program"],v2841,R.get(v2842,R.num("3")),R.call(v8,v2842),v2843)
R.call(v7)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_program") end)
v10 = R.fn("is_simp_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v2844 = R.patternArg(A,K,0,"name")

do
do return (R.bin(">=",R.call(P["len"],v2844),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2844,R.bin("-",R.call(P["len"],v2844),R.num("4")),R.call(P["len"],v2844)),".simp")) end

end
return R.None
end end
error("no matching clause for is_simp_file") end)
v11 = R.fn("collect_simp_files",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"dir","out"},false,false) then
local v2845 = R.patternArg(A,K,0,"dir")
local v2846 = R.patternArg(A,K,1,"out")

do
for v2847 in R.iter(R.call(R["list_dir"],v2845)) do
if true then
local v2848 = v2847

if (((((R.bin("!=",v2848,"packages") and R.bin("!=",v2848,"vendor")) and R.bin("!=",v2848,"target")) and R.bin("!=",v2848,"node_modules")) and R.bin("!=",v2848,".git")) and R.bin("!=",v2848,".simp")) then
local v2849 = R.bin("+",R.bin("+",v2845,"/"),v2848)
local v2850 = R.call(P["read_file"],v2849)
if R.call(P["is_err"],v2850) then
R.call(v11,v2849,v2846)
elseif R.call(v10,v2848) then
if (not R.call(v12,v2846,v2849)) then
R.call(P["push_back"],v2846,v2849)
end
end
end
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for collect_simp_files") end)
v12 = R.fn("proj_name_in_list_main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v2851 = R.patternArg(A,K,0,"items")
local v2852 = R.patternArg(A,K,1,"want")

do
for v2853 in R.iter(v2851) do
if true then
local v2854 = v2853

if R.bin("==",v2854,v2852) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for proj_name_in_list_main") end)
v13 = R.fn("parse_all_sources",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"files"},false,false) then
local v2855 = R.patternArg(A,K,0,"files")

do
for v2856 in R.iter(v2855) do
if true then
local v2857 = v2856

local v2858 = R.call(P["read_file"],v2857)
if R.call(P["is_err"],v2858) then
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2857),": "),R.call(R["str"],R.call(P["unwrap_err"],v2858))))
end
R.call(v729["set_lex_file"],v2857)
R.call(v297["set_source_file"],v2857)
local v2859 = R.call(v729["lex"],R.call(P["unwrap"],v2858))
local v2860 = R.list(v2859,R.num("0"),false,R.list())
R.call(v297["parse_program"],v2860)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for parse_all_sources") end)
v14 = R.fn("compile_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2861 = R.patternArg(A,K,0,"input")
local v2862 = R.patternArg(A,K,1,"output")

do
R.call(v297["parser_clear"])
local v2863 = R.call(P["read_file"],v2861)
if R.call(P["is_err"],v2863) then
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2861),": "),R.call(R["str"],R.call(P["unwrap_err"],v2863))))
end
local v2864 = R.call(P["unwrap"],v2863)
R.call(v729["set_lex_file"],v2861)
R.call(v297["set_source_file"],v2861)
local v2865 = R.call(v729["lex"],v2864)
local v2866 = R.list(v2865,R.num("0"),false,R.list())
local v2867 = R.call(v297["parse_program"],v2866)
R.call(v7)
local v2868 = R.call(v1)
R.call(v811["resolve_uses"],v2867,R.call(P["path_dirname"],v2861),v2868)
R.call(v7)
R.call(v9,v2867,v2868,v2861)
local v2869 = R.call(v2194["runtime_bundle"],R.call(P["path_dirname"],v2861))
local v2870 = R.call(v1004["gen_program"],v2867,v2868)
R.call(P["unwrap"],R.call(P["write_file"],v2862,R.bin("+",R.bin("+",R.bin("+",v2869,"\n"),v2870),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_file") end)
v15 = R.fn("compile_project",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","output"},false,false) then
local v2871 = R.patternArg(A,K,0,"root")
local v2872 = R.patternArg(A,K,1,"output")

do
R.call(v297["parser_clear"])
local v2873 = R.call(v2210["project_manifest"],v2871)
if R.bin("==",R.call(P["len"],v2873),R.num("0")) then
R.call(v297["fail"],R.bin("+","not a Simp project: ",v2871))
end
local v2874 = R.call(v2210["project_entry_source"],v2871)
local v2875 = R.bin("+",v2871,"/src/main.simp")
if (not R.call(R["path_exists"],v2875)) then
v2875 = R.assign(v2875,R.bin("+",v2871,"/src/lib.simp"))
end
R.call(v729["set_lex_file"],v2875)
R.call(v297["set_source_file"],v2875)
local v2876 = R.call(v729["lex"],v2874)
local v2877 = R.list(v2876,R.num("0"),false,R.list())
local v2878 = R.call(v297["parse_program"],v2877)
local v2879 = R.call(v1)
R.call(v2210["project_load_packages"],v2871,v2873,v2879)
R.call(v811["resolve_uses"],v2878,R.bin("+",v2871,"/src"),v2879)
R.call(v7)
R.call(v9,v2878,v2879,v2875)
local v2880 = R.call(v2194["runtime_bundle"],v2871)
local v2881 = R.call(v2210["proj_hash_text"],R.call(P["join"],R.list(R.call(v2,v2874,v2879),v2880),"\n"))
if R.call(v5,v2871,v2872,v2881) then
do return R["None"] end
end
local v2882 = R.call(v1004["gen_program"],v2878,v2879)
R.call(P["unwrap"],R.call(P["write_file"],v2872,R.bin("+",R.bin("+",R.bin("+",v2880,"\n"),v2882),"\n")))
R.call(v6,v2871,v2872,v2881)
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_project") end)
v16 = R.fn("compile_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input","output"},false,false) then
local v2883 = R.patternArg(A,K,0,"input")
local v2884 = R.patternArg(A,K,1,"output")

do
if R.call(v2210["project_is_dir"],v2883) then
R.call(v15,v2883,v2884)
else
R.call(v14,v2883,v2884)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for compile_input") end)
v17 = R.fn("output_name",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2885 = R.patternArg(A,K,0,"input")

do
if (R.bin(">=",R.call(P["len"],v2885),R.num("5")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2885,R.bin("-",R.call(P["len"],v2885),R.num("4")),R.call(P["len"],v2885)),".simp")) then
do return R.bin("+",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2885,R.num("1"),R.bin("-",R.call(P["len"],v2885),R.num("5"))),".lua") end
end
if R.call(v2210["project_is_dir"],v2885) then
do return R.bin("+",v2885,"/main.lua") end
end
do return R.bin("+",v2885,".lua") end

end
return R.None
end end
error("no matching clause for output_name") end)
v18 = R.fn("check_project_syntax",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2886 = R.patternArg(A,K,0,"root")
local v2887 = R.patternArg(A,K,1,"manifest")

do
local v2888 = R.list()
if R.call(R["path_exists"],R.bin("+",v2886,"/src")) then
R.call(v11,R.bin("+",v2886,"/src"),v2888)
end
if R.call(R["path_exists"],R.bin("+",v2886,"/lib.simp")) then
if (not R.call(v12,v2888,R.bin("+",v2886,"/lib.simp"))) then
R.call(P["push_back"],v2888,R.bin("+",v2886,"/lib.simp"))
end
end
for v2889 in R.iter(R.get(v2887,R.num("3"))) do
if true then
local v2890 = v2889

local v2891 = R.bin("+",R.bin("+",v2886,"/"),v2890)
if R.call(R["path_exists"],R.bin("+",v2891,"/src")) then
R.call(v11,R.bin("+",v2891,"/src"),v2888)
end
end end
for v2892 in R.iter(R.get(v2887,R.num("2"))) do
if true then
local v2893 = v2892

local v2894 = R.bin("+",R.bin("+",v2886,"/"),R.get(v2893,R.num("1")))
if R.call(R["path_exists"],R.bin("+",v2894,"/src")) then
R.call(v11,R.bin("+",v2894,"/src"),v2888)
end
end end
R.call(v13,v2888)
R.call(v7)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_syntax") end)
v19 = R.fn("check_project_semantics",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"root","manifest"},false,false) then
local v2895 = R.patternArg(A,K,0,"root")
local v2896 = R.patternArg(A,K,1,"manifest")

do
R.call(v297["parser_clear"])
local v2897 = R.call(v2210["project_entry_source"],v2895)
local v2898 = R.bin("+",v2895,"/src/main.simp")
if (not R.call(R["path_exists"],v2898)) then
v2898 = R.assign(v2898,R.bin("+",v2895,"/src/lib.simp"))
end
R.call(v729["set_lex_file"],v2898)
R.call(v297["set_source_file"],v2898)
local v2899 = R.call(v729["lex"],v2897)
local v2900 = R.list(v2899,R.num("0"),false,R.list())
local v2901 = R.call(v297["parse_program"],v2900)
local v2902 = R.call(v1)
R.call(v2210["project_load_packages"],v2895,v2896,v2902)
R.call(v811["resolve_uses"],v2901,R.bin("+",v2895,"/src"),v2902)
R.call(v9,v2901,v2902,v2898)
R.call(v1004["gen_program"],v2901,v2902)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_project_semantics") end)
v20 = R.fn("check_single_file",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2903 = R.patternArg(A,K,0,"input")

do
R.call(v297["parser_clear"])
R.call(v13,R.list(v2903))
R.call(v7)
R.call(v297["parser_clear"])
local v2904 = R.call(P["read_file"],v2903)
if R.call(P["is_err"],v2904) then
R.call(v297["fail"],R.bin("+",R.bin("+",R.bin("+","cannot read ",v2903),": "),R.call(R["str"],R.call(P["unwrap_err"],v2904))))
end
R.call(v729["set_lex_file"],v2903)
R.call(v297["set_source_file"],v2903)
local v2905 = R.call(v729["lex"],R.call(P["unwrap"],v2904))
local v2906 = R.list(v2905,R.num("0"),false,R.list())
local v2907 = R.call(v297["parse_program"],v2906)
local v2908 = R.call(v1)
R.call(v811["resolve_uses"],v2907,R.call(P["path_dirname"],v2903),v2908)
R.call(v9,v2907,v2908,v2903)
R.call(v1004["gen_program"],v2907,v2908)
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_single_file") end)
v21 = R.fn("check_input",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"input"},false,false) then
local v2909 = R.patternArg(A,K,0,"input")

do
if R.call(v2210["project_is_dir"],v2909) then
local v2910 = R.call(v2210["project_manifest"],v2909)
R.call(v297["parser_clear"])
R.call(v18,v2909,v2910)
R.call(v19,v2909,v2910)
else
local v2911 = R.call(P["path_dirname"],v2909)
if R.bin("==",R.call(P["path_basename"],v2911),"src") then
local v2912 = R.call(P["path_dirname"],v2911)
if R.call(v2210["project_is_dir"],v2912) then
local v2913 = R.call(v2210["project_manifest"],v2912)
R.call(v297["parser_clear"])
R.call(v18,v2912,v2913)
R.call(v19,v2912,v2913)
do return R["None"] end
end
end
R.call(v20,v2909)
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for check_input") end)
v22 = R.fn("run_build_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2914 = R.patternArg(A,K,0,"args")

do
local v2915 = ""
local v2916 = R.list()
local v2917 = R.num("0")
while R.bin("<",v2917,R.call(P["len"],v2914)) do
local v2918 = R.get(v2914,v2917)
if (R.bin("==",v2918,"-o") or R.bin("==",v2918,"--output")) then
if R.bin(">=",R.bin("+",v2917,R.num("1")),R.call(P["len"],v2914)) then
R.call(v297["fail"],R.bin("+","missing output path after ",v2918))
end
v2915 = R.assign(v2915,R.get(v2914,R.bin("+",v2917,R.num("1"))))
v2917 = R.assign(v2917,R.bin("+",v2917,R.num("2")))
elseif (R.bin("==",v2918,"--bundle") or R.bin("==",v2918,"--locked")) then
v2917 = R.assign(v2917,R.bin("+",v2917,R.num("1")))
elseif (R.bin(">",R.call(P["len"],v2918),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2918,R.num("1"),R.num("2")),"--")) then
v2917 = R.assign(v2917,R.bin("+",v2917,R.num("1")))
else
R.call(P["push_back"],v2916,v2918)
v2917 = R.assign(v2917,R.bin("+",v2917,R.num("1")))
end
end
local v2919 = "."
if R.bin(">",R.call(P["len"],v2916),R.num("1")) then
R.call(v297["fail"],"usage: simpc build [--bundle] [-o OUTPUT] [INPUT]")
end
if R.bin("==",R.call(P["len"],v2916),R.num("1")) then
v2919 = R.assign(v2919,R.get(v2916,R.num("0")))
end
if R.bin("==",v2915,"") then
v2915 = R.assign(v2915,R.call(v17,v2919))
end
R.call(v16,v2919,v2915)
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_build_cli") end)
v23 = R.fn("split_at_version",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"spec"},false,false) then
local v2920 = R.patternArg(A,K,0,"spec")

do
local v2921 = R.call(P["len"],v2920)
while (R.bin(">=",v2921,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2920,v2921),R.num("64"))) do
v2921 = R.assign(v2921,R.bin("-",v2921,R.num("1")))
end
if (R.bin("<=",v2921,R.num("1")) or R.bin("==",v2921,R.call(P["len"],v2920))) then
R.call(v297["fail"],"expected REPO@v1.2.3")
end
do return R.list(R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2920,R.num("1"),R.bin("-",v2921,R.num("1"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2920,R.bin("+",v2921,R.num("1")),R.call(P["len"],v2920))) end

end
return R.None
end end
error("no matching clause for split_at_version") end)
v24 = R.fn("repo_alias",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"repo"},false,false) then
local v2922 = R.patternArg(A,K,0,"repo")

do
local v2923 = R.call(P["len"],v2922)
while (R.bin(">=",v2923,R.num("1")) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2922,v2923),R.num("47"))) do
v2923 = R.assign(v2923,R.bin("-",v2923,R.num("1")))
end
local v2924 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2922,R.bin("+",v2923,R.num("1")),R.call(P["len"],v2922))
if (R.bin(">=",R.call(P["len"],v2924),R.num("4")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2924,R.bin("-",R.call(P["len"],v2924),R.num("3")),R.call(P["len"],v2924)),".git")) then
v2924 = R.assign(v2924,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2924,R.num("1"),R.bin("-",R.call(P["len"],v2924),R.num("4"))))
end
if R.bin("==",R.call(P["len"],v2924),R.num("0")) then
R.call(v297["fail"],"cannot derive dependency alias")
end
local v2925 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v2924,R.num("1"))
if (R.bin(">=",v2925,R.num("97")) and R.bin("<=",v2925,R.num("122"))) then
v2924 = R.assign(v2924,R.bin("+",R.dot(R.field(R["Lua"],"string"),"char",R["char"],R.bin("-",v2925,R.num("32"))),R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2924,R.num("2"),R.call(P["len"],v2924))))
end
do return v2924 end

end
return R.None
end end
error("no matching clause for repo_alias") end)
v25 = R.fn("run_add_cli",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v2926 = R.patternArg(A,K,0,"args")

do
local v2927 = ""
local v2928 = ""
local v2929 = ""
local v2930 = R.list()
local v2931 = R.num("0")
while R.bin("<",v2931,R.call(P["len"],v2926)) do
local v2932 = R.get(v2926,v2931)
if (R.bin("==",v2932,"--kind") or R.bin("==",v2932,"--entry")) then
if R.bin(">=",R.bin("+",v2931,R.num("1")),R.call(P["len"],v2926)) then
R.call(v297["fail"],R.bin("+","missing value after ",v2932))
end
if R.bin("==",v2932,"--kind") then
v2928 = R.assign(v2928,R.get(v2926,R.bin("+",v2931,R.num("1"))))
else
v2929 = R.assign(v2929,R.get(v2926,R.bin("+",v2931,R.num("1"))))
end
v2931 = R.assign(v2931,R.bin("+",v2931,R.num("2")))
elseif (R.bin(">",R.call(P["len"],v2932),R.num("1")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v2932,R.num("1"),R.num("2")),"--")) then
v2931 = R.assign(v2931,R.bin("+",v2931,R.num("1")))
else
R.call(P["push_back"],v2930,v2932)
v2931 = R.assign(v2931,R.bin("+",v2931,R.num("1")))
end
end
if R.bin("==",R.call(P["len"],v2930),R.num("1")) then
local v2933 = R.call(v23,R.get(v2930,R.num("0")))
v2927 = R.assign(v2927,R.call(v24,R.get(v2933,R.num("0"))))
R.call(v2210["project_add_dependency"],".",v2927,R.get(v2933,R.num("0")),R.get(v2933,R.num("1")),v2928,v2929)
elseif R.bin("==",R.call(P["len"],v2930),R.num("2")) then
local v2934 = R.call(v23,R.get(v2930,R.num("1")))
R.call(v2210["project_add_dependency"],".",R.get(v2930,R.num("0")),R.get(v2934,R.num("0")),R.get(v2934,R.num("1")),v2928,v2929)
else
R.call(v297["fail"],"usage: simpc add [--kind KIND] [--entry FILE] [Alias] REPO@v1.2.3")
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for run_add_cli") end)
v26 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v2935 = R.call(P["cli_args"])
if R.bin("==",R.call(P["len"],v2935),R.num("0")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua | simpc build [-o OUTPUT] [INPUT] | simpc check [INPUT] | simpc init/sync/tidy/add/vendor")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
if R.bin("==",R.get(v2935,R.num("0")),"build") then
R.call(v22,R.dot(v2935,"slice",P["slice"],R.num("1"),R.call(P["len"],v2935)))
do return R["None"] end
end
if R.bin("==",R.get(v2935,R.num("0")),"check") then
local v2936 = "."
if R.bin(">",R.call(P["len"],v2935),R.num("1")) then
v2936 = R.assign(v2936,R.get(v2935,R.num("1")))
end
R.call(v21,v2936)
do return R["None"] end
end
if R.bin("==",R.get(v2935,R.num("0")),"init") then
if R.bin("!=",R.call(P["len"],v2935),R.num("2")) then
R.call(v297["fail"],"usage: simpc init MODULE")
end
R.call(v2210["project_init"],".",R.get(v2935,R.num("1")))
do return R["None"] end
end
if R.bin("==",R.get(v2935,R.num("0")),"sync") then
local v2937 = false
if (R.bin(">",R.call(P["len"],v2935),R.num("1")) and R.bin("==",R.get(v2935,R.num("1")),"--locked")) then
v2937 = R.assign(v2937,true)
end
R.call(v2210["project_sync"],".",v2937)
do return R["None"] end
end
if R.bin("==",R.get(v2935,R.num("0")),"tidy") then
R.call(v2210["project_tidy"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2935,R.num("0")),"add") then
R.call(v25,R.dot(v2935,"slice",P["slice"],R.num("1"),R.call(P["len"],v2935)))
do return R["None"] end
end
if R.bin("==",R.get(v2935,R.num("0")),"vendor") then
R.call(v2210["project_vendor"],".")
do return R["None"] end
end
if R.bin("==",R.get(v2935,R.num("0")),"-o") then
if R.bin("<",R.call(P["len"],v2935),R.num("3")) then
R.call(v297["fail"],"usage: simpc -o OUTPUT INPUT")
end
R.call(v16,R.get(v2935,R.num("2")),R.get(v2935,R.num("1")))
do return R["None"] end
end
if R.bin("<",R.call(P["len"],v2935),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
R.call(v16,R.get(v2935,R.num("0")),R.get(v2935,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v26)

end
