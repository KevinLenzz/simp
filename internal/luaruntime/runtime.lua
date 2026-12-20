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
