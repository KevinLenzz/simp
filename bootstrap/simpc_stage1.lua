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
function R.write_stdout(s)
    assert(type(s)=='string','write_stdout expects a string')
    io.write(s)
    return R.None
end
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
local common_cdefs_ready=false
local function ensure_common_cdefs()
    if common_cdefs_ready then return end
    native().cdef[[
int abs(int);
int labs(long);
long long llabs(long long);
double fabs(double);
double sqrt(double);
double pow(double, double);
double floor(double);
double ceil(double);
double round(double);
double exp(double);
double log(double);
double log2(double);
double log10(double);
double sin(double);
double cos(double);
double tan(double);
double asin(double);
double acos(double);
double atan(double);
double atan2(double, double);
double fmod(double, double);
double fmin(double, double);
double fmax(double, double);
size_t strlen(const char *);
int strcmp(const char *, const char *);
int strncmp(const char *, const char *, size_t);
int strcpy(char *, const char *);
int strcat(char *, const char *);
char *strchr(const char *, int);
char *strstr(const char *, const char *);
int atoi(const char *);
long atol(const char *);
int toupper(int);
int tolower(int);
int isalpha(int);
int isdigit(int);
int isspace(int);
int isalnum(int);
int isupper(int);
int islower(int);
]]
    common_cdefs_ready=true
end
R.C=setmetatable({}, {
    __index=function(_,name) return function(...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end end,
    __call=function(_,name,...) ensure_common_cdefs(); return R.cvalue(native().C[name](R.cargs(...))) end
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



local _mod0
local _mod1
local _mod2
local _mod3
local _mod4
local _mod5
local _mod6
local _mod7
local _mod8
local _mod9
do
    _mod0 = {__module=true}
    local _fn10
    local _fn11
    local _fn12
    local _fn13
    local _fn14
    local _fn15
    local _fn16
    local _fn17
    local _fn18
    local _fn19
    local _fn20
    local _fn21
    local _fn22
    local _fn23
    local _fn24
    local _fn25
    local _fn26
    local _fn27
    local _fn28
    local _fn29
    local _fn30
    local _fn31
    local _fn32
    local _fn33
    local _fn34
    local _fn35
    local _fn36
    local _fn37
    local _fn38
    local _fn39
    local _fn40
    local _fn41
    local _fn42
    local _fn43
    local _fn44
_fn10 = R.fn("macro_fail", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"msg"},false,false) then
            local v_msg = R.patternArg(A,K,0, "msg")
            do local unused = R.call(R["print"], R.bin("+", "simpc: ", v_msg)) end
            do local unused = R.call(P["exit"], R.num("1")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for macro_fail")
end)
    _mod0["macro_fail"] = _fn10
_fn11 = R.fn("m_startswith", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "prefix"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_prefix = R.patternArg(A,K,1, "prefix")
            do return (R.bin(">=", R.call(P["len"], v_s), R.call(P["len"], v_prefix)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.call(P["len"], v_prefix)), v_prefix)) end
            do return R.None end
        end
    end
    error("no matching clause for m_startswith")
end)
    _mod0["m_startswith"] = _fn11
_fn12 = R.fn("m_endswith", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "suffix"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_suffix = R.patternArg(A,K,1, "suffix")
            do return (R.bin(">=", R.call(P["len"], v_s), R.call(P["len"], v_suffix)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", R.bin("-", R.call(P["len"], v_s), R.call(P["len"], v_suffix)), R.num("1")), R.call(P["len"], v_s)), v_suffix)) end
            do return R.None end
        end
    end
    error("no matching clause for m_endswith")
end)
    _mod0["m_endswith"] = _fn12
_fn13 = R.fn("m_trim", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_a = R.num("1")
            local v_b = R.call(P["len"], v_s)
            while (R.bin("<=", v_a, v_b) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("13"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("10")))) do
                v_a = R.bin("+", v_a, R.num("1"))
            end
            while (R.bin(">=", v_b, v_a) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("13"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("10")))) do
                v_b = R.bin("-", v_b, R.num("1"))
            end
            if R.bin("<", v_b, v_a) then
                do return "" end
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_a, v_b) end
            do return R.None end
        end
    end
    error("no matching clause for m_trim")
end)
    _mod0["m_trim"] = _fn13
_fn14 = R.fn("m_indent", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while (R.bin("<=", v_i, v_n) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i), R.num("9")))) do
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin("==", v_i, R.num("1")) then
                do return "" end
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.bin("-", v_i, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for m_indent")
end)
    _mod0["m_indent"] = _fn14
_fn15 = R.fn("m_find_char", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "target", "from"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_target = R.patternArg(A,K,1, "target")
            local v_from = R.patternArg(A,K,2, "from")
            local v_i = v_from
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i), v_target) then
                    do return v_i end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.neg(R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for m_find_char")
end)
    _mod0["m_find_char"] = _fn15
_fn16 = R.fn("m_find_sub", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "needle", "from"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_needle = R.patternArg(A,K,1, "needle")
            local v_from = R.patternArg(A,K,2, "from")
            local v_n = R.call(P["len"], v_s)
            local v_m = R.call(P["len"], v_needle)
            if R.bin("==", v_m, R.num("0")) then
                do return v_from end
            end
            local v_i = v_from
            while R.bin("<=", R.bin("-", R.bin("+", v_i, v_m), R.num("1")), v_n) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, R.bin("-", R.bin("+", v_i, v_m), R.num("1"))), v_needle) then
                    do return v_i end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.neg(R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for m_find_sub")
end)
    _mod0["m_find_sub"] = _fn16
_fn17 = R.fn("m_split_lines", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_lines = R.list()
            local v_start = R.num("1")
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_src)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
                if (R.bin("==", v_c, R.num("10")) or R.bin("==", v_c, R.num("13"))) then
                    do local unused = R.call(P["push_back"], v_lines, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_start, R.bin("-", v_i, R.num("1")))) end
                    if ((R.bin("==", v_c, R.num("13")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("10"))) then
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                    v_start = R.bin("+", v_i, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if (R.bin("<=", v_start, v_n) or R.bin("==", v_n, R.num("0"))) then
                do local unused = R.call(P["push_back"], v_lines, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_start, v_n)) end
            end
            do return v_lines end
            do return R.None end
        end
    end
    error("no matching clause for m_split_lines")
end)
    _mod0["m_split_lines"] = _fn17
_fn18 = R.fn("m_is_word_start", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return ((((R.bin(">=", v_c, R.num("65")) and R.bin("<=", v_c, R.num("90"))) or (R.bin(">=", v_c, R.num("97")) and R.bin("<=", v_c, R.num("122")))) or R.bin("==", v_c, R.num("95"))) or R.bin(">=", v_c, R.num("128"))) end
            do return R.None end
        end
    end
    error("no matching clause for m_is_word_start")
end)
    _mod0["m_is_word_start"] = _fn18
_fn19 = R.fn("m_is_word_char", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (R.call(_fn18, v_c) or (R.bin(">=", v_c, R.num("48")) and R.bin("<=", v_c, R.num("57")))) end
            do return R.None end
        end
    end
    error("no matching clause for m_is_word_char")
end)
    _mod0["m_is_word_char"] = _fn19
_fn20 = R.fn("m_word_at", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "i"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_i = R.patternArg(A,K,1, "i")
            local v_out = R.list()
            while (R.bin("<=", v_i, R.call(P["len"], v_s)) and R.call(_fn19, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i))) do
                do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, v_i)) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.call(P["join"], v_out, "") end
            do return R.None end
        end
    end
    error("no matching clause for m_word_at")
end)
    _mod0["m_word_at"] = _fn20
_fn21 = R.fn("m_parse_header", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"line"},false,false) then
            local v_line = R.patternArg(A,K,0, "line")
            local v_s = R.call(_fn13, v_line)
            if ((not R.call(_fn11, v_s, "macro ")) and (not R.call(_fn11, v_s, "macro\\t"))) then
                do return R.list() end
            end
            local v_rest = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("6"), R.call(P["len"], v_s)))
            if R.bin("==", R.call(P["len"], v_rest), R.num("0")) then
                do return R.list() end
            end
            local v_i = R.num("1")
            while (R.bin("<=", v_i, R.call(P["len"], v_rest)) and R.call(_fn19, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_i))) do
                v_i = R.bin("+", v_i, R.num("1"))
            end
            local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.num("1"), R.bin("-", v_i, R.num("1")))
            if R.bin("==", R.call(P["len"], v_name), R.num("0")) then
                do return R.list() end
            end
            while (R.bin("<=", v_i, R.call(P["len"], v_rest)) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_i), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_i), R.num("9")))) do
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if (R.bin(">", v_i, R.call(P["len"], v_rest)) or R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_i), R.num("40"))) then
                do return R.list() end
            end
            local v_close_at = R.call(_fn15, v_rest, R.num("41"), R.bin("+", v_i, R.num("1")))
            if R.bin("<", v_close_at, R.num("0")) then
                do return R.list() end
            end
            local v_after = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.bin("+", v_close_at, R.num("1")), R.call(P["len"], v_rest)))
            if R.bin("!=", v_after, "=") then
                do return R.list() end
            end
            local v_param_text = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.bin("+", v_i, R.num("1")), R.bin("-", v_close_at, R.num("1")))
            local v_params = R.list()
            local v_rest_param = ""
            if R.bin("!=", R.call(_fn13, v_param_text), "") then
                local v_start = R.num("1")
                local v_n = R.call(P["len"], v_param_text)
                local v_p = R.num("1")
                while R.bin("<=", v_p, v_n) do
                    if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_param_text, v_p), R.num("44")) then
                        local v_part = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_param_text, v_start, R.bin("-", v_p, R.num("1"))))
                        if R.call(_fn11, v_part, "*") then
                            v_rest_param = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_part, R.num("2"), R.call(P["len"], v_part)))
                        else
                            do local unused = R.call(P["push_back"], v_params, v_part) end
                        end
                        v_start = R.bin("+", v_p, R.num("1"))
                    end
                    v_p = R.bin("+", v_p, R.num("1"))
                end
                local v_part = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_param_text, v_start, v_n))
                if R.bin("!=", v_part, "") then
                    if R.call(_fn11, v_part, "*") then
                        v_rest_param = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_part, R.num("2"), R.call(P["len"], v_part)))
                    else
                        do local unused = R.call(P["push_back"], v_params, v_part) end
                    end
                end
            end
            do return R.list(v_name, v_params, v_rest_param) end
            do return R.None end
        end
    end
    error("no matching clause for m_parse_header")
end)
    _mod0["m_parse_header"] = _fn21
_fn22 = R.fn("m_find_macro", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"defs", "name"},false,false) then
            local v_defs = R.patternArg(A,K,0, "defs")
            local v_name = R.patternArg(A,K,1, "name")
            for _item in R.iter(v_defs) do
                local v_mac = _item
                if R.bin("==", R.get(v_mac, R.num("0")), v_name) then
                    do return v_mac end
                end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for m_find_macro")
end)
    _mod0["m_find_macro"] = _fn22
_fn23 = R.fn("m_collect", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_lines = R.call(_fn17, v_src)
            local v_defs = R.list()
            local v_cleaned = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_lines)) do
                local v_header = R.list()
                if (R.call(_fn11, R.call(_fn13, R.get(v_lines, v_i)), "macro ") or R.call(_fn11, R.call(_fn13, R.get(v_lines, v_i)), "macro\\t")) then
                    v_header = R.call(_fn21, R.get(v_lines, v_i))
                    if R.bin("==", R.call(P["len"], v_header), R.num("0")) then
                        do local unused = R.call(_fn10, "invalid mac definition") end
                    end
                end
                if R.bin("==", R.call(P["len"], v_header), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_cleaned, R.get(v_lines, v_i)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                else
                    local v_base = R.call(_fn14, R.get(v_lines, v_i))
                    local v_prefix = ""
                    local v_body = R.list()
                    v_i = R.bin("+", v_i, R.num("1"))
                    while R.bin("<", v_i, R.call(P["len"], v_lines)) do
                        local v_line = R.get(v_lines, v_i)
                        local v_trimmed = R.call(_fn13, v_line)
                        if R.bin("==", v_trimmed, "") then
                            do local unused = R.call(P["push_back"], v_body, "") end
                            v_i = R.bin("+", v_i, R.num("1"))
                        else
                            local v_ind = R.call(_fn14, v_line)
                            if R.bin("<=", R.call(P["len"], v_ind), R.call(P["len"], v_base)) then
                                do break end
                            end
                            if R.bin("==", v_prefix, "") then
                                v_prefix = v_ind
                            end
                            if (not R.call(_fn11, v_ind, v_prefix)) then
                                do local unused = R.call(_fn10, "inconsistent mac indentation") end
                            end
                            do local unused = R.call(P["push_back"], v_body, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", R.call(P["len"], v_prefix), R.num("1")), R.call(P["len"], v_line))) end
                            v_i = R.bin("+", v_i, R.num("1"))
                        end
                    end
                    do local unused = R.call(_fn24, v_body) end
                    if R.bin("==", R.call(P["len"], v_body), R.num("0")) then
                        do local unused = R.call(_fn10, "expected indented mac body") end
                    end
                    do local unused = R.call(P["push_back"], v_defs, R.list(R.get(v_header, R.num("0")), R.get(v_header, R.num("1")), R.get(v_header, R.num("2")), v_body)) end
                    do local unused = R.call(P["push_back"], v_cleaned, "") end
                end
            end
            do return R.list(v_defs, R.call(P["join"], v_cleaned, "\n")) end
            do return R.None end
        end
    end
    error("no matching clause for m_collect")
end)
    _mod0["m_collect"] = _fn23
_fn24 = R.fn("remove_trailing_empty", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            while (R.bin(">", R.call(P["len"], v_items), R.num("0")) and R.bin("==", R.call(_fn13, R.get(v_items, R.bin("-", R.call(P["len"], v_items), R.num("1")))), "")) do
                do local unused = R.call(P["remove"], v_items, R.bin("-", R.call(P["len"], v_items), R.num("1"))) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for remove_trailing_empty")
end)
    _mod0["remove_trailing_empty"] = _fn24
_fn25 = R.fn("m_env_get", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"env", "name"},false,false) then
            local v_env = R.patternArg(A,K,0, "env")
            local v_name = R.patternArg(A,K,1, "name")
            local v_i = R.bin("-", R.call(P["len"], v_env), R.num("1"))
            while R.bin(">=", v_i, R.num("0")) do
                if R.bin("==", R.get(R.get(v_env, v_i), R.num("0")), v_name) then
                    do return R.get(R.get(v_env, v_i), R.num("1")) end
                end
                v_i = R.bin("-", v_i, R.num("1"))
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for m_env_get")
end)
    _mod0["m_env_get"] = _fn25
_fn26 = R.fn("m_env_set", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"env", "name", "value"},false,false) then
            local v_env = R.patternArg(A,K,0, "env")
            local v_name = R.patternArg(A,K,1, "name")
            local v_value = R.patternArg(A,K,2, "value")
            local v_out = R.list()
            for _item in R.iter(v_env) do
                local v_pair = _item
                do local unused = R.call(P["push_back"], v_out, v_pair) end
            end
            do local unused = R.call(P["push_back"], v_out, R.list(v_name, v_value)) end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for m_env_set")
end)
    _mod0["m_env_set"] = _fn26
_fn27 = R.fn("m_bool", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"b"},false,false) then
            local v_b = R.patternArg(A,K,0, "b")
            if v_b then
                do return R.list("str", "true") end
            end
            do return R.list("str", "false") end
            do return R.None end
        end
    end
    error("no matching clause for m_bool")
end)
    _mod0["m_bool"] = _fn27
_fn28 = R.fn("m_truth", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"v"},false,false) then
            local v_v = R.patternArg(A,K,0, "v")
            if R.bin("==", R.call(P["len"], v_v), R.num("0")) then
                do return false end
            end
            if R.bin("==", R.get(v_v, R.num("0")), "list") then
                do return R.bin(">", R.call(P["len"], R.get(v_v, R.num("1"))), R.num("0")) end
            end
            local v_s = R.get(v_v, R.num("1"))
            do return (((R.bin("!=", v_s, "") and R.bin("!=", v_s, "false")) and R.bin("!=", v_s, "nil")) and R.bin("!=", v_s, "0")) end
            do return R.None end
        end
    end
    error("no matching clause for m_truth")
end)
    _mod0["m_truth"] = _fn28
_fn29 = R.fn("m_repr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"v"},false,false) then
            local v_v = R.patternArg(A,K,0, "v")
            if R.bin("==", R.call(P["len"], v_v), R.num("0")) then
                do return "" end
            end
            if R.bin("==", R.get(v_v, R.num("0")), "list") then
                do return R.call(P["join"], R.get(v_v, R.num("1")), ",") end
            end
            do return R.get(v_v, R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for m_repr")
end)
    _mod0["m_repr"] = _fn29
_fn30 = R.fn("m_skip_string", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "i", "quote"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_i = R.patternArg(A,K,1, "i")
            local v_quote = R.patternArg(A,K,2, "quote")
            local v_n = R.call(P["len"], v_s)
            local v_j = R.bin("+", v_i, R.num("1"))
            while R.bin("<=", v_j, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_j)
                if (R.bin("==", v_c, R.num("92")) and R.bin("!=", v_quote, R.num("96"))) then
                    v_j = R.bin("+", v_j, R.num("2"))
                elseif R.bin("==", v_c, v_quote) then
                    do return R.bin("+", v_j, R.num("1")) end
                else
                    v_j = R.bin("+", v_j, R.num("1"))
                end
            end
            do return R.bin("+", v_n, R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for m_skip_string")
end)
    _mod0["m_skip_string"] = _fn30
_fn31 = R.fn("m_find_op", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "op", "word"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_op = R.patternArg(A,K,1, "op")
            local v_word = R.patternArg(A,K,2, "word")
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            local v_depth = R.num("0")
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if ((R.bin("==", v_c, R.num("34")) or R.bin("==", v_c, R.num("39"))) or R.bin("==", v_c, R.num("96"))) then
                    v_i = R.call(_fn30, v_s, v_i, v_c)
                elseif ((R.bin("==", v_c, R.num("40")) or R.bin("==", v_c, R.num("91"))) or R.bin("==", v_c, R.num("123"))) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif ((R.bin("==", v_c, R.num("41")) or R.bin("==", v_c, R.num("93"))) or R.bin("==", v_c, R.num("125"))) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_depth, R.num("0")) and R.call(_fn11, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, v_n), v_op)) then
                    local v_ok = true
                    if v_word then
                        local v_before_ok = (R.bin("==", v_i, R.num("1")) or (not R.call(_fn19, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, R.bin("-", v_i, R.num("1"))))))
                        local v_after_pos = R.bin("+", v_i, R.call(P["len"], v_op))
                        local v_after_ok = (R.bin(">", v_after_pos, v_n) or (not R.call(_fn19, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_after_pos))))
                        v_ok = (v_before_ok and v_after_ok)
                    end
                    if v_ok then
                        do return v_i end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return R.neg(R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for m_find_op")
end)
    _mod0["m_find_op"] = _fn31
_fn32 = R.fn("m_split_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_out = R.list()
            local v_start = R.num("1")
            local v_depth = R.num("0")
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if ((R.bin("==", v_c, R.num("34")) or R.bin("==", v_c, R.num("39"))) or R.bin("==", v_c, R.num("96"))) then
                    v_i = R.call(_fn30, v_s, v_i, v_c)
                elseif ((R.bin("==", v_c, R.num("40")) or R.bin("==", v_c, R.num("91"))) or R.bin("==", v_c, R.num("123"))) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif ((R.bin("==", v_c, R.num("41")) or R.bin("==", v_c, R.num("93"))) or R.bin("==", v_c, R.num("125"))) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_c, R.num("44")) and R.bin("==", v_depth, R.num("0"))) then
                    do local unused = R.call(P["push_back"], v_out, R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_start, R.bin("-", v_i, R.num("1"))))) end
                    v_start = R.bin("+", v_i, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            local v_tail = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_start, v_n))
            if R.bin("!=", v_tail, "") then
                do local unused = R.call(P["push_back"], v_out, v_tail) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for m_split_list")
end)
    _mod0["m_split_list"] = _fn32
_fn33 = R.fn("m_unquote", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            if R.bin(">=", R.call(P["len"], v_s), R.num("2")) then
                local v_q = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, R.num("1"))
                if ((R.bin("==", v_q, R.num("34")) or R.bin("==", v_q, R.num("39"))) or R.bin("==", v_q, R.num("96"))) then
                    do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("2"), R.bin("-", R.call(P["len"], v_s), R.num("1"))) end
                end
            end
            do return v_s end
            do return R.None end
        end
    end
    error("no matching clause for m_unquote")
end)
    _mod0["m_unquote"] = _fn33
_fn34 = R.fn("m_eval", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"expr", "env"},false,false) then
            local v_expr = R.patternArg(A,K,0, "expr")
            local v_env = R.patternArg(A,K,1, "env")
            local v_s = R.call(_fn13, v_expr)
            local v_pos = R.call(_fn31, v_s, "||", false)
            if R.bin("<", v_pos, R.num("0")) then
                v_pos = R.call(_fn31, v_s, " or ", true)
            end
            if R.bin(">", v_pos, R.num("0")) then
                local v_left = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.bin("-", v_pos, R.num("1"))), v_env)
                if R.call(_fn28, v_left) then
                    do return R.call(_fn27, true) end
                end
                local v_right = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_pos, R.num("2")), R.call(P["len"], v_s)), v_env)
                do return R.call(_fn27, R.call(_fn28, v_right)) end
            end
            v_pos = R.call(_fn31, v_s, "&&", false)
            if R.bin("<", v_pos, R.num("0")) then
                v_pos = R.call(_fn31, v_s, " and ", true)
            end
            if R.bin(">", v_pos, R.num("0")) then
                local v_left = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.bin("-", v_pos, R.num("1"))), v_env)
                if (not R.call(_fn28, v_left)) then
                    do return R.call(_fn27, false) end
                end
                local v_right = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_pos, R.num("2")), R.call(P["len"], v_s)), v_env)
                do return R.call(_fn27, R.call(_fn28, v_right)) end
            end
            v_pos = R.call(_fn31, v_s, "==", false)
            if R.bin(">", v_pos, R.num("0")) then
                local v_left = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.bin("-", v_pos, R.num("1"))), v_env)
                local v_right = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_pos, R.num("2")), R.call(P["len"], v_s)), v_env)
                do return R.call(_fn27, R.bin("==", R.call(_fn29, v_left), R.call(_fn29, v_right))) end
            end
            v_pos = R.call(_fn31, v_s, "!=", false)
            if R.bin(">", v_pos, R.num("0")) then
                local v_left = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.bin("-", v_pos, R.num("1"))), v_env)
                local v_right = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_pos, R.num("2")), R.call(P["len"], v_s)), v_env)
                do return R.call(_fn27, R.bin("!=", R.call(_fn29, v_left), R.call(_fn29, v_right))) end
            end
            if R.call(_fn11, v_s, "not ") then
                do return R.call(_fn27, (not R.call(_fn28, R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("5"), R.call(P["len"], v_s)), v_env)))) end
            end
            if R.call(_fn11, v_s, "!") then
                do return R.call(_fn27, (not R.call(_fn28, R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("2"), R.call(P["len"], v_s)), v_env)))) end
            end
            if (R.bin(">=", R.call(P["len"], v_s), R.num("2")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, R.num("1")), R.num("34"))) then
                do return R.list("str", R.call(_fn33, v_s)) end
            end
            if (R.bin(">=", R.call(P["len"], v_s), R.num("2")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, R.num("1")), R.num("39"))) then
                do return R.list("str", R.call(_fn33, v_s)) end
            end
            if (R.bin(">=", R.call(P["len"], v_s), R.num("2")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, R.num("1")), R.num("96"))) then
                do return R.list("str", R.call(_fn33, v_s)) end
            end
            if (R.call(_fn11, v_s, "[") and R.call(_fn12, v_s, "]")) then
                local v_items = R.call(_fn32, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("2"), R.bin("-", R.call(P["len"], v_s), R.num("1"))))
                local v_vals = R.list()
                for _item in R.iter(v_items) do
                    local v_item = _item
                    do local unused = R.call(P["push_back"], v_vals, R.call(_fn29, R.call(_fn34, v_item, v_env))) end
                end
                do return R.list("list", v_vals) end
            end
            if R.bin("==", v_s, "true") then
                do return R.call(_fn27, true) end
            end
            if ((R.bin("==", v_s, "false") or R.bin("==", v_s, "nil")) or R.bin("==", v_s, "None")) then
                do return R.call(_fn27, false) end
            end
            local v_found = R.call(_fn25, v_env, v_s)
            if R.bin("==", R.call(P["len"], v_found), R.num("0")) then
                do local unused = R.call(_fn10, R.bin("+", "unknown template name ", v_s)) end
            end
            do return v_found end
            do return R.None end
        end
    end
    error("no matching clause for m_eval")
end)
    _mod0["m_eval"] = _fn34
_fn35 = R.fn("m_strip_block", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "start", "stop", "base"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_start = R.patternArg(A,K,1, "start")
            local v_stop = R.patternArg(A,K,2, "stop")
            local v_base = R.patternArg(A,K,3, "base")
            local v_out = R.list()
            local v_prefix = ""
            for _item in R.iter(R.call(P["range"], v_start, v_stop)) do
                local v_k = _item
                local v_line = R.get(v_lines, v_k)
                if (R.bin("!=", R.call(_fn13, v_line), "") and R.bin("==", v_prefix, "")) then
                    v_prefix = R.call(_fn14, v_line)
                end
            end
            local v_k = v_start
            while R.bin("<", v_k, v_stop) do
                local v_line = R.get(v_lines, v_k)
                if R.bin("==", R.call(_fn13, v_line), "") then
                    do local unused = R.call(P["push_back"], v_out, "") end
                else
                    do local unused = R.call(P["push_back"], v_out, R.bin("+", v_base, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", R.call(P["len"], v_prefix), R.num("1")), R.call(P["len"], v_line)))) end
                end
                v_k = R.bin("+", v_k, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for m_strip_block")
end)
    _mod0["m_strip_block"] = _fn35
_fn36 = R.fn("m_subst_line", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"line", "env"},false,false) then
            local v_line = R.patternArg(A,K,0, "line")
            local v_env = R.patternArg(A,K,1, "env")
            local v_out = R.list()
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_line)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_line, v_i)
                if ((R.bin("==", v_c, R.num("34")) or R.bin("==", v_c, R.num("39"))) or R.bin("==", v_c, R.num("96"))) then
                    local v_end_at = R.call(_fn30, v_line, v_i, v_c)
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, v_i, R.bin("-", v_end_at, R.num("1")))) end
                    v_i = v_end_at
                elseif (R.bin("==", v_c, R.num("35")) or ((R.bin("==", v_c, R.num("47")) and R.bin("<", v_i, v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_line, R.bin("+", v_i, R.num("1"))), R.num("47")))) then
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, v_i, v_n)) end
                    v_i = R.bin("+", v_n, R.num("1"))
                elseif ((R.bin("==", v_c, R.num("123")) and R.bin("<", v_i, v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_line, R.bin("+", v_i, R.num("1"))), R.num("123"))) then
                    local v_close_at = R.call(_fn16, v_line, "}}", R.bin("+", v_i, R.num("2")))
                    if R.bin("<", v_close_at, R.num("0")) then
                        do local unused = R.call(_fn10, "unterminated template placeholder") end
                    end
                    local v_inner = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", v_i, R.num("2")), R.bin("-", v_close_at, R.num("1"))))
                    local v_val = R.call(_fn34, v_inner, v_env)
                    do local unused = R.call(P["push_back"], v_out, R.call(_fn29, v_val)) end
                    v_i = R.bin("+", v_close_at, R.num("2"))
                else
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, v_i, v_i)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return R.call(P["join"], v_out, "") end
            do return R.None end
        end
    end
    error("no matching clause for m_subst_line")
end)
    _mod0["m_subst_line"] = _fn36
_fn37 = R.fn("m_block_end", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "start", "base"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_start = R.patternArg(A,K,1, "start")
            local v_base = R.patternArg(A,K,2, "base")
            local v_j = v_start
            while R.bin("<", v_j, R.call(P["len"], v_lines)) do
                local v_line = R.get(v_lines, v_j)
                if R.bin("==", R.call(_fn13, v_line), "") then
                    v_j = R.bin("+", v_j, R.num("1"))
                elseif R.bin(">", R.call(P["len"], R.call(_fn14, v_line)), R.call(P["len"], v_base)) then
                    v_j = R.bin("+", v_j, R.num("1"))
                else
                    do break end
                end
            end
            do return v_j end
            do return R.None end
        end
    end
    error("no matching clause for m_block_end")
end)
    _mod0["m_block_end"] = _fn37
_fn38 = R.fn("m_render", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "env", "depth"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_env = R.patternArg(A,K,1, "env")
            local v_depth = R.patternArg(A,K,2, "depth")
            if R.bin(">", v_depth, R.num("64")) then
                do local unused = R.call(_fn10, "template nesting limit exceeded") end
            end
            local v_out = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_lines)) do
                local v_line = R.get(v_lines, v_i)
                local v_trimmed = R.call(_fn13, v_line)
                local v_base = R.call(_fn14, v_line)
                if (R.call(_fn11, v_trimmed, "{%") and R.call(_fn12, v_trimmed, "%}")) then
                    local v_tag = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("3"), R.bin("-", R.call(P["len"], v_trimmed), R.num("2"))))
                    if R.call(_fn11, v_tag, "if ") then
                        local v_j = R.call(_fn37, v_lines, R.bin("+", v_i, R.num("1")), v_base)
                        local v_then_body = R.call(_fn35, v_lines, R.bin("+", v_i, R.num("1")), v_j, v_base)
                        local v_else_body = R.list()
                        if (R.bin("<", v_j, R.call(P["len"], v_lines)) and R.call(_fn11, R.call(_fn13, R.get(v_lines, v_j)), "{% else")) then
                            local v_k = R.call(_fn37, v_lines, R.bin("+", v_j, R.num("1")), v_base)
                            v_else_body = R.call(_fn35, v_lines, R.bin("+", v_j, R.num("1")), v_k, v_base)
                            v_j = v_k
                        end
                        local v_cond = R.call(_fn34, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tag, R.num("4"), R.call(P["len"], v_tag)), v_env)
                        local v_chosen = R.list()
                        if R.call(_fn28, v_cond) then
                            v_chosen = v_then_body
                        else
                            v_chosen = v_else_body
                        end
                        for _item in R.iter(R.call(_fn38, v_chosen, v_env, R.bin("+", v_depth, R.num("1")))) do
                            local v_rendered = _item
                            do local unused = R.call(P["push_back"], v_out, v_rendered) end
                        end
                        v_i = v_j
                    elseif R.call(_fn11, v_tag, "for ") then
                        local v_rest = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tag, R.num("5"), R.call(P["len"], v_tag))
                        local v_in_pos = R.call(_fn16, v_rest, " in ", R.num("1"))
                        if R.bin("<", v_in_pos, R.num("1")) then
                            do local unused = R.call(_fn10, "invalid for directive") end
                        end
                        local v_key = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.num("1"), R.bin("-", v_in_pos, R.num("1"))))
                        local v_expr = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.bin("+", v_in_pos, R.num("4")), R.call(P["len"], v_rest)))
                        local v_j = R.call(_fn37, v_lines, R.bin("+", v_i, R.num("1")), v_base)
                        local v_body = R.call(_fn35, v_lines, R.bin("+", v_i, R.num("1")), v_j, v_base)
                        local v_val = R.call(_fn34, v_expr, v_env)
                        if R.bin("!=", R.get(v_val, R.num("0")), "list") then
                            do local unused = R.call(_fn10, "for directive expects a list") end
                        end
                        for _item in R.iter(R.get(v_val, R.num("1"))) do
                            local v_item = _item
                            local v_env2 = R.call(_fn26, v_env, v_key, R.list("str", v_item))
                            for _item in R.iter(R.call(_fn38, v_body, v_env2, R.bin("+", v_depth, R.num("1")))) do
                                local v_rendered = _item
                                do local unused = R.call(P["push_back"], v_out, v_rendered) end
                            end
                        end
                        v_i = v_j
                    elseif R.call(_fn11, v_tag, "else") then
                        do local unused = R.call(_fn10, "unexpected else directive") end
                    else
                        do local unused = R.call(_fn10, "invalid template directive") end
                    end
                else
                    do local unused = R.call(P["push_back"], v_out, R.call(_fn36, v_line, v_env)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for m_render")
end)
    _mod0["m_render"] = _fn38
_fn39 = R.fn("m_parse_call_args", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "open_at"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_open_at = R.patternArg(A,K,1, "open_at")
            local v_n = R.call(P["len"], v_src)
            local v_args = R.list()
            local v_start = R.bin("+", v_open_at, R.num("1"))
            local v_i = v_start
            local v_depth = R.num("0")
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
                if ((R.bin("==", v_c, R.num("34")) or R.bin("==", v_c, R.num("39"))) or R.bin("==", v_c, R.num("96"))) then
                    v_i = R.call(_fn30, v_src, v_i, v_c)
                elseif ((R.bin("==", v_c, R.num("47")) and R.bin("<", v_i, v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("47"))) then
                    while (R.bin("<=", v_i, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("10"))) do
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                elseif R.bin("==", v_c, R.num("35")) then
                    while (R.bin("<=", v_i, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("10"))) do
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                elseif ((R.bin("==", v_c, R.num("40")) or R.bin("==", v_c, R.num("91"))) or R.bin("==", v_c, R.num("123"))) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif ((R.bin("==", v_c, R.num("41")) or R.bin("==", v_c, R.num("93"))) or R.bin("==", v_c, R.num("125"))) then
                    if R.bin("==", v_depth, R.num("0")) then
                        if R.bin("!=", v_c, R.num("41")) then
                            do local unused = R.call(_fn10, "mismatched mac argument delimiter") end
                        end
                        local v_arg = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_start, R.bin("-", v_i, R.num("1"))))
                        if R.bin("!=", v_arg, "") then
                            do local unused = R.call(P["push_back"], v_args, v_arg) end
                        end
                        do return R.list(v_args, R.bin("+", v_i, R.num("1"))) end
                    end
                    v_depth = R.bin("-", v_depth, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_c, R.num("44")) and R.bin("==", v_depth, R.num("0"))) then
                    local v_arg = R.call(_fn13, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_start, R.bin("-", v_i, R.num("1"))))
                    if R.bin("==", v_arg, "") then
                        do local unused = R.call(_fn10, "empty mac argument") end
                    end
                    do local unused = R.call(P["push_back"], v_args, v_arg) end
                    v_start = R.bin("+", v_i, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do local unused = R.call(_fn10, "unterminated mac call") end
            do return R.list(v_args, R.bin("+", v_n, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for m_parse_call_args")
end)
    _mod0["m_parse_call_args"] = _fn39
_fn40 = R.fn("m_line_indent_at", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "start"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_start = R.patternArg(A,K,1, "start")
            local v_line_start = v_start
            while (R.bin(">", v_line_start, R.num("1")) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("-", v_line_start, R.num("1"))), R.num("10"))) do
                v_line_start = R.bin("-", v_line_start, R.num("1"))
            end
            local v_i = v_line_start
            while (R.bin("<", v_i, v_start) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("9")))) do
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_line_start, R.bin("-", v_i, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for m_line_indent_at")
end)
    _mod0["m_line_indent_at"] = _fn40
_fn41 = R.fn("m_render_call", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"mac", "args"},false,false) then
            local v_mac = R.patternArg(A,K,0, "mac")
            local v_args = R.patternArg(A,K,1, "args")
            local v_params = R.get(v_mac, R.num("1"))
            local v_rest_name = R.get(v_mac, R.num("2"))
            if (R.bin("<", R.call(P["len"], v_args), R.call(P["len"], v_params)) or (R.bin("==", v_rest_name, "") and R.bin("!=", R.call(P["len"], v_args), R.call(P["len"], v_params)))) then
                do local unused = R.call(_fn10, R.bin("+", "wrong argument count for mac ", R.get(v_mac, R.num("0")))) end
            end
            local v_env = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_params)) do
                v_env = R.call(_fn26, v_env, R.get(v_params, v_i), R.list("str", R.get(v_args, v_i)))
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin("!=", v_rest_name, "") then
                local v_rest = R.list()
                local v_j = R.call(P["len"], v_params)
                while R.bin("<", v_j, R.call(P["len"], v_args)) do
                    do local unused = R.call(P["push_back"], v_rest, R.get(v_args, v_j)) end
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                v_env = R.call(_fn26, v_env, v_rest_name, R.list("list", v_rest))
            end
            local v_rendered = R.call(_fn38, R.get(v_mac, R.num("3")), v_env, R.num("0"))
            do return R.call(P["join"], v_rendered, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for m_render_call")
end)
    _mod0["m_render_call"] = _fn41
_fn42 = R.fn("m_expand_calls", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "defs", "depth"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_defs = R.patternArg(A,K,1, "defs")
            local v_depth = R.patternArg(A,K,2, "depth")
            if R.bin(">", v_depth, R.num("64")) then
                do local unused = R.call(_fn10, "mac recursion limit exceeded") end
            end
            local v_out = R.list()
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_src)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
                if R.bin("==", v_c, R.num("34")) then
                    if ((R.bin("<=", R.bin("+", v_i, R.num("2")), v_n) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("34"))) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("34"))) then
                        local v_j = R.bin("+", v_i, R.num("3"))
                        while (R.bin("<=", R.bin("+", v_j, R.num("2")), v_n) and (not ((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("34")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))), R.num("34"))) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("2"))), R.num("34"))))) do
                            if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("92")) then
                                v_j = R.bin("+", v_j, R.num("2"))
                            else
                                v_j = R.bin("+", v_j, R.num("1"))
                            end
                        end
                        if R.bin("<=", R.bin("+", v_j, R.num("2")), v_n) then
                            v_j = R.bin("+", v_j, R.num("3"))
                        end
                        do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1")))) end
                        v_i = v_j
                    else
                        local v_end_at = R.call(_fn30, v_src, v_i, R.num("34"))
                        do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_end_at, R.num("1")))) end
                        v_i = v_end_at
                    end
                elseif R.bin("==", v_c, R.num("96")) then
                    local v_end_at = R.call(_fn30, v_src, v_i, R.num("96"))
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_end_at, R.num("1")))) end
                    v_i = v_end_at
                elseif ((R.bin("==", v_c, R.num("47")) and R.bin("<", v_i, v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("47"))) then
                    local v_j = v_i
                    while (R.bin("<=", v_j, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("10"))) do
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1")))) end
                    v_i = v_j
                elseif R.bin("==", v_c, R.num("35")) then
                    local v_j = v_i
                    while (R.bin("<=", v_j, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("10"))) do
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1")))) end
                    v_i = v_j
                elseif ((R.bin("==", v_c, R.num("47")) and R.bin("<", v_i, v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("42"))) then
                    local v_j = R.bin("+", v_i, R.num("2"))
                    while (R.bin("<=", R.bin("+", v_j, R.num("1")), v_n) and (not (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("42")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))), R.num("47"))))) do
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("+", v_j, R.num("1")))) end
                    v_i = R.bin("+", v_j, R.num("2"))
                elseif (((R.bin("==", v_c, R.num("40")) and R.bin("<=", R.bin("+", v_i, R.num("2")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("42"))) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("13")))) then
                    local v_j = R.bin("+", v_i, R.num("2"))
                    while (R.bin("<=", R.bin("+", v_j, R.num("1")), v_n) and (not (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("42")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))), R.num("41"))))) do
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("+", v_j, R.num("1")))) end
                    v_i = R.bin("+", v_j, R.num("2"))
                elseif R.call(_fn18, v_c) then
                    local v_start = v_i
                    local v_word = R.call(_fn20, v_src, v_i)
                    v_i = R.bin("+", v_i, R.call(P["len"], v_word))
                    local v_mac = R.call(_fn22, v_defs, v_word)
                    local v_prev_dot = (R.bin(">", v_start, R.num("1")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("-", v_start, R.num("1"))), R.num("46")))
                    if (R.bin(">", R.call(P["len"], v_mac), R.num("0")) and (not v_prev_dot)) then
                        local v_k = v_i
                        while (R.bin("<=", v_k, v_n) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k), R.num("9")))) do
                            v_k = R.bin("+", v_k, R.num("1"))
                        end
                        if (R.bin("<=", v_k, v_n) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k), R.num("40"))) then
                            local v_parsed = R.call(_fn39, v_src, v_k)
                            local v_args = R.get(v_parsed, R.num("0"))
                            local v_end_at = R.get(v_parsed, R.num("1"))
                            local v_repl = R.call(_fn42, R.call(_fn41, v_mac, v_args), v_defs, R.bin("+", v_depth, R.num("1")))
                            local v_indent = R.call(_fn40, v_src, v_start)
                            if R.bin("!=", v_indent, "") then
                                v_repl = R.call(_fn43, v_repl, v_indent)
                            end
                            do local unused = R.call(P["push_back"], v_out, v_repl) end
                            v_i = v_end_at
                        else
                            do local unused = R.call(P["push_back"], v_out, v_word) end
                        end
                    else
                        do local unused = R.call(P["push_back"], v_out, v_word) end
                    end
                else
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, v_i)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return R.call(P["join"], v_out, "") end
            do return R.None end
        end
    end
    error("no matching clause for m_expand_calls")
end)
    _mod0["m_expand_calls"] = _fn42
_fn43 = R.fn("m_replace_newline", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"text", "indent"},false,false) then
            local v_text = R.patternArg(A,K,0, "text")
            local v_indent = R.patternArg(A,K,1, "indent")
            local v_out = R.list()
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_text)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_text, v_i)
                if R.bin("==", v_c, R.num("10")) then
                    do local unused = R.call(P["push_back"], v_out, R.bin("+", "\n", v_indent)) end
                else
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, v_i, v_i)) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.call(P["join"], v_out, "") end
            do return R.None end
        end
    end
    error("no matching clause for m_replace_newline")
end)
    _mod0["m_replace_newline"] = _fn43
_fn44 = R.fn("expand_macros", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_collected = R.call(_fn23, v_src)
            local v_defs = R.get(v_collected, R.num("0"))
            if R.bin("==", R.call(P["len"], v_defs), R.num("0")) then
                do return v_src end
            end
            local v_cleaned = R.get(v_collected, R.num("1"))
            if R.call(_fn12, v_src, "\n") then
                v_cleaned = R.bin("+", v_cleaned, "\n")
            end
            do return R.call(_fn42, v_cleaned, v_defs, R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for expand_macros")
end)
    _mod0["expand_macros"] = _fn44
end
do
    _mod1 = {__module=true}
    local _fn45
    local _fn46
    local _fn47
    local _fn48
    local _fn49
    local _fn50
    local _fn51
    local _fn52
    local _fn53
    local _fn54
    local _fn55
    local _fn56
    local _fn57
    local _fn58
    local _fn59
    local _fn60
    local _fn61
    local _fn62
    local _fn63
    local _fn64
    local _fn65
    local _fn66
    local _fn67
    local _fn68
    local _fn69
    local _fn70
    local _fn71
    local _fn72
    local _fn73
    local _fn74
    local _fn75
    local _fn76
    local _fn77
    local _fn78
    local _fn79
    local _fn80
    local _fn81
    local _fn82
    local _fn83
    local _fn84
    local _fn85
    local _fn86
    local _fn87
    local _fn88
    local _fn89
    local _fn90
    local _fn91
    local _fn92
    local _fn93
    local _fn94
    local _fn95
    local _fn96
    local _fn97
    local _fn98
    local _fn99
    local _fn100
    local _fn101
    local _fn102
    local _fn103
    local _fn104
    local _fn105
    local _fn106
    local _fn107
    local _fn108
    local _fn109
    local _fn110
    local _fn111
    local _fn112
    local _fn113
    local _fn114
    local _fn115
    local _fn116
    local _fn117
    local _fn118
    local _fn119
    local _fn120
    local _fn121
    local _fn122
    local _fn123
    local _fn124
    local _fn125
    local _fn126
    local _fn127
    local _fn128
    local _fn129
    local _fn130
    local _fn131
    local v_priv_diag_tok = R.list("", "", R.num("1"), R.num("1"))
    local v_priv_diag_file = ""
    local v_priv_diags = R.list()
    local v_priv_failed = false
    local v_priv_node_pos = R.map("",{})
    local v_priv_node_errors = R.map("",{})
    local v_priv_last_error_msg = ""
    local v_priv_last_error_code = "syntax"
    local v_priv_typedefs = R.list()
_fn45 = R.fn("set_source_file", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            v_priv_diag_file = v_name
            v_priv_typedefs = R.list()
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for set_source_file")
end)
    _mod1["set_source_file"] = _fn45
_fn46 = R.fn("parser_clear", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            v_priv_diag_tok = R.list("", "", R.num("1"), R.num("1"))
            v_priv_diag_file = ""
            v_priv_diags = R.list()
            v_priv_failed = false
            v_priv_node_pos = R.map("",{})
            v_priv_node_errors = R.map("",{})
            v_priv_last_error_msg = ""
            v_priv_last_error_code = "syntax"
            v_priv_typedefs = R.list()
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for parser_clear")
end)
    _mod1["parser_clear"] = _fn46
_fn47 = R.fn("record_node", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "tok"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_tok = R.patternArg(A,K,1, "tok")
            if R.bin("==", R.call(P["len"], v_node), R.num("0")) then
                do return R.None end
            end
            local v_line = R.num("1")
            local v_col = R.num("1")
            if (R.bin(">", R.call(P["len"], v_tok), R.num("3")) and R.bin(">", R.get(v_tok, R.num("2")), R.num("0"))) then
                v_line = R.get(v_tok, R.num("2"))
                v_col = R.get(v_tok, R.num("3"))
            end
            R.set(v_priv_node_pos, v_node, R.list(v_line, v_col, v_priv_diag_file))
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for record_node")
end)
    _mod1["record_node"] = _fn47
_fn48 = R.fn("node_has_pos", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            do return R.call(P["has_key"], v_priv_node_pos, v_node) end
            do return R.None end
        end
    end
    error("no matching clause for node_has_pos")
end)
    _mod1["node_has_pos"] = _fn48
_fn49 = R.fn("node_line", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            if (not R.call(P["has_key"], v_priv_node_pos, v_node)) then
                do return R.num("1") end
            end
            do return R.get(R.get(v_priv_node_pos, v_node), R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for node_line")
end)
    _mod1["node_line"] = _fn49
_fn50 = R.fn("node_col", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            if (not R.call(P["has_key"], v_priv_node_pos, v_node)) then
                do return R.num("1") end
            end
            do return R.get(R.get(v_priv_node_pos, v_node), R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for node_col")
end)
    _mod1["node_col"] = _fn50
_fn51 = R.fn("node_file", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "fallback"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_fallback = R.patternArg(A,K,1, "fallback")
            if (not R.call(P["has_key"], v_priv_node_pos, v_node)) then
                do return v_fallback end
            end
            do return R.get(R.get(v_priv_node_pos, v_node), R.num("2")) end
            do return R.None end
        end
    end
    error("no matching clause for node_file")
end)
    _mod1["node_file"] = _fn51
_fn52 = R.fn("diag_entry_same", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"a", "b"},false,false) then
            local v_a = R.patternArg(A,K,0, "a")
            local v_b = R.patternArg(A,K,1, "b")
            if (R.bin("<", R.call(P["len"], v_a), R.num("4")) or R.bin("<", R.call(P["len"], v_b), R.num("4"))) then
                do return false end
            end
            if (((R.bin("!=", R.get(v_a, R.num("0")), R.get(v_b, R.num("0"))) or R.bin("!=", R.get(v_a, R.num("1")), R.get(v_b, R.num("1")))) or R.bin("!=", R.get(v_a, R.num("2")), R.get(v_b, R.num("2")))) or R.bin("!=", R.get(v_a, R.num("3")), R.get(v_b, R.num("3")))) then
                do return false end
            end
            if ((R.bin(">", R.call(P["len"], v_a), R.num("4")) and R.bin(">", R.call(P["len"], v_b), R.num("4"))) and R.bin("!=", R.get(v_a, R.num("4")), R.get(v_b, R.num("4")))) then
                do return false end
            end
            if ((R.bin(">", R.call(P["len"], v_a), R.num("5")) and R.bin(">", R.call(P["len"], v_b), R.num("5"))) and R.bin("!=", R.get(v_a, R.num("5")), R.get(v_b, R.num("5")))) then
                do return false end
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for diag_entry_same")
end)
    _mod1["diag_entry_same"] = _fn52
_fn53 = R.fn("add_error", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"file", "line", "col", "msg", "code"},false,false) then
            local v_file = R.patternArg(A,K,0, "file")
            local v_line = R.patternArg(A,K,1, "line")
            local v_col = R.patternArg(A,K,2, "col")
            local v_msg = R.patternArg(A,K,3, "msg")
            local v_code = R.patternArg(A,K,4, "code")
            local v_entry = R.list(v_file, v_line, v_col, v_msg, "error", v_code)
            for _item in R.iter(v_priv_diags) do
                local v_prev = _item
                if R.call(_fn52, v_prev, v_entry) then
                    do return R.None end
                end
            end
            do local unused = R.call(P["push_back"], v_priv_diags, v_entry) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for add_error")
end)
    _mod1["add_error"] = _fn53
_fn54 = R.fn("add_warning", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"file", "line", "col", "msg", "code"},false,false) then
            local v_file = R.patternArg(A,K,0, "file")
            local v_line = R.patternArg(A,K,1, "line")
            local v_col = R.patternArg(A,K,2, "col")
            local v_msg = R.patternArg(A,K,3, "msg")
            local v_code = R.patternArg(A,K,4, "code")
            local v_entry = R.list(v_file, v_line, v_col, v_msg, "warning", v_code)
            for _item in R.iter(v_priv_diags) do
                local v_prev = _item
                if R.call(_fn52, v_prev, v_entry) then
                    do return R.None end
                end
            end
            do local unused = R.call(P["push_back"], v_priv_diags, v_entry) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for add_warning")
end)
    _mod1["add_warning"] = _fn54
_fn55 = R.fn("add_diagnostic", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"file", "line", "col", "msg"},false,false) then
            local v_file = R.patternArg(A,K,0, "file")
            local v_line = R.patternArg(A,K,1, "line")
            local v_col = R.patternArg(A,K,2, "col")
            local v_msg = R.patternArg(A,K,3, "msg")
            do local unused = R.call(_fn53, v_file, v_line, v_col, v_msg, "syntax") end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for add_diagnostic")
end)
    _mod1["add_diagnostic"] = _fn55
_fn56 = R.fn("parser_error_count", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_count = R.num("0")
            for _item in R.iter(v_priv_diags) do
                local v_d = _item
                if (R.bin("<", R.call(P["len"], v_d), R.num("5")) or R.bin("!=", R.get(v_d, R.num("4")), "warning")) then
                    v_count = R.bin("+", v_count, R.num("1"))
                end
            end
            do return v_count end
            do return R.None end
        end
    end
    error("no matching clause for parser_error_count")
end)
    _mod1["parser_error_count"] = _fn56
_fn57 = R.fn("parser_warning_count", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_count = R.num("0")
            for _item in R.iter(v_priv_diags) do
                local v_d = _item
                if (R.bin(">", R.call(P["len"], v_d), R.num("4")) and R.bin("==", R.get(v_d, R.num("4")), "warning")) then
                    v_count = R.bin("+", v_count, R.num("1"))
                end
            end
            do return v_count end
            do return R.None end
        end
    end
    error("no matching clause for parser_warning_count")
end)
    _mod1["parser_warning_count"] = _fn57
_fn58 = R.fn("parser_errors", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do return v_priv_diags end
            do return R.None end
        end
    end
    error("no matching clause for parser_errors")
end)
    _mod1["parser_errors"] = _fn58
_fn59 = R.fn("parser_diagnostics_snapshot", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_out = R.list()
            for _item in R.iter(v_priv_diags) do
                local v_d = _item
                do local unused = R.call(P["push_back"], v_out, R.call(_fn60, v_d)) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for parser_diagnostics_snapshot")
end)
    _mod1["parser_diagnostics_snapshot"] = _fn59
_fn60 = R.fn("copy_list_p", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_out = R.list()
            for _item in R.iter(v_items) do
                local v_item = _item
                do local unused = R.call(P["push_back"], v_out, v_item) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for copy_list_p")
end)
    _mod1["copy_list_p"] = _fn60
_fn61 = R.fn("parser_clear_diagnostics", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            v_priv_diags = R.list()
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for parser_clear_diagnostics")
end)
    _mod1["parser_clear_diagnostics"] = _fn61
_fn62 = R.fn("diagnostics_have_errors", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"list"},false,false) then
            local v_list = R.patternArg(A,K,0, "list")
            for _item in R.iter(v_list) do
                local v_d = _item
                if (R.bin("<", R.call(P["len"], v_d), R.num("5")) or R.bin("!=", R.get(v_d, R.num("4")), "warning")) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for diagnostics_have_errors")
end)
    _mod1["diagnostics_have_errors"] = _fn62
_fn63 = R.fn("print_parser_diagnostic_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"list"},false,false) then
            local v_list = R.patternArg(A,K,0, "list")
            for _item in R.iter(v_list) do
                local v_d = _item
                local v_sev = ""
                if (R.bin(">", R.call(P["len"], v_d), R.num("4")) and R.bin("==", R.get(v_d, R.num("4")), "warning")) then
                    v_sev = "warning: "
                end
                if R.bin("!=", R.get(v_d, R.num("0")), "") then
                    do local unused = R.call(R["print"], R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "simpc: ", R.get(v_d, R.num("0"))), ":"), R.call(R["str"], R.get(v_d, R.num("1")))), ":"), R.call(R["str"], R.get(v_d, R.num("2")))), ": "), v_sev), R.get(v_d, R.num("3")))) end
                else
                    do local unused = R.call(R["print"], R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "simpc: ", R.call(R["str"], R.get(v_d, R.num("1")))), ":"), R.call(R["str"], R.get(v_d, R.num("2")))), ": "), v_sev), R.get(v_d, R.num("3")))) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for print_parser_diagnostic_list")
end)
    _mod1["print_parser_diagnostic_list"] = _fn63
_fn64 = R.fn("print_parser_diagnostics", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do local unused = R.call(_fn63, v_priv_diags) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for print_parser_diagnostics")
end)
    _mod1["print_parser_diagnostics"] = _fn64
_fn65 = R.fn("record_node_error", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "code", "msg"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_code = R.patternArg(A,K,1, "code")
            local v_msg = R.patternArg(A,K,2, "msg")
            if R.bin("==", R.call(P["len"], v_node), R.num("0")) then
                do return R.None end
            end
            if (not R.call(P["has_key"], v_priv_node_errors, v_node)) then
                R.set(v_priv_node_errors, v_node, R.list(v_code, v_msg))
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for record_node_error")
end)
    _mod1["record_node_error"] = _fn65
_fn66 = R.fn("node_error", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            if (not R.call(P["has_key"], v_priv_node_errors, v_node)) then
                do return R.list() end
            end
            do return R.get(v_priv_node_errors, v_node) end
            do return R.None end
        end
    end
    error("no matching clause for node_error")
end)
    _mod1["node_error"] = _fn66
_fn67 = R.fn("pfail_code", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"msg", "code"},false,false) then
            local v_msg = R.patternArg(A,K,0, "msg")
            local v_code = R.patternArg(A,K,1, "code")
            v_priv_last_error_msg = v_msg
            v_priv_last_error_code = v_code
            local v_tok = v_priv_diag_tok
            local v_line = R.num("1")
            local v_col = R.num("1")
            if (R.bin(">", R.call(P["len"], v_tok), R.num("3")) and R.bin(">", R.get(v_tok, R.num("2")), R.num("0"))) then
                v_line = R.get(v_tok, R.num("2"))
                v_col = R.get(v_tok, R.num("3"))
            end
            do local unused = R.call(_fn53, v_priv_diag_file, v_line, v_col, v_msg, v_code) end
            v_priv_failed = true
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for pfail_code")
end)
    _mod1["pfail_code"] = _fn67
_fn68 = R.fn("pfail", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"msg"},false,false) then
            local v_msg = R.patternArg(A,K,0, "msg")
            do local unused = R.call(_fn67, v_msg, "syntax") end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for pfail")
end)
    _mod1["pfail"] = _fn68
_fn69 = R.fn("fail", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"msg"},false,false) then
            local v_msg = R.patternArg(A,K,0, "msg")
            do local unused = R.call(_fn68, v_msg) end
            do local unused = R.call(_fn64) end
            do local unused = R.call(P["exit"], R.num("1")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for fail")
end)
    _mod1["fail"] = _fn69
_fn70 = R.fn("tk", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("eof", "", R.num("0"), R.num("0")) end
            end
            local v_toks = R.get(v_ps, R.num("0"))
            local v_p = R.get(v_ps, R.num("1"))
            if R.bin("<", v_p, R.call(P["len"], v_toks)) then
                local v_tok = R.get(v_toks, v_p)
                v_priv_diag_tok = v_tok
                do return v_tok end
            end
            v_priv_diag_tok = R.list("eof", "", R.num("0"), R.num("0"))
            do return R.list("eof", "", R.num("0"), R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for tk")
end)
    _mod1["tk"] = _fn70
_fn71 = R.fn("tt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do return R.get(R.call(_fn70, v_ps), R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for tt")
end)
    _mod1["tt"] = _fn71
_fn72 = R.fn("tk_kind", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do return R.get(R.call(_fn70, v_ps), R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for tk_kind")
end)
    _mod1["tk_kind"] = _fn72
_fn73 = R.fn("next_tt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_p = R.bin("+", R.get(v_ps, R.num("1")), R.num("1"))
            if R.bin("<", v_p, R.call(P["len"], v_toks)) then
                do return R.get(R.get(v_toks, v_p), R.num("1")) end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for next_tt")
end)
    _mod1["next_tt"] = _fn73
_fn74 = R.fn("tok_at", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "offset"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_offset = R.patternArg(A,K,1, "offset")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_p = R.bin("+", R.get(v_ps, R.num("1")), v_offset)
            if R.bin("<", v_p, R.call(P["len"], v_toks)) then
                do return R.get(v_toks, v_p) end
            end
            do return R.list("eof", "", R.num("0"), R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for tok_at")
end)
    _mod1["tok_at"] = _fn74
_fn75 = R.fn("adv", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if (not v_priv_failed) then
                R.set(v_ps, R.num("1"), R.bin("+", R.get(v_ps, R.num("1")), R.num("1")))
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for adv")
end)
    _mod1["adv"] = _fn75
_fn76 = R.fn("eat", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "text"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_text = R.patternArg(A,K,1, "text")
            if v_priv_failed then
                do return false end
            end
            if R.bin("==", R.call(_fn71, v_ps), v_text) then
                do local unused = R.call(_fn75, v_ps) end
                do return true end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for eat")
end)
    _mod1["eat"] = _fn76
_fn77 = R.fn("token_label", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(_fn70, v_ps)
            if R.bin("==", R.get(v_t, R.num("0")), "nl") then
                do return "newline" end
            end
            if R.bin("==", R.get(v_t, R.num("0")), "eof") then
                do return "end of file" end
            end
            if R.bin("==", R.get(v_t, R.num("1")), "") then
                do return R.get(v_t, R.num("0")) end
            end
            do return R.get(v_t, R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for token_label")
end)
    _mod1["token_label"] = _fn77
_fn78 = R.fn("need", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "text"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_text = R.patternArg(A,K,1, "text")
            if v_priv_failed then
                do return R.None end
            end
            if (not R.call(_fn76, v_ps, v_text)) then
                do local unused = R.call(_fn68, R.bin("+", R.bin("+", R.bin("+", "expected ", v_text), " got "), R.call(_fn77, v_ps))) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for need")
end)
    _mod1["need"] = _fn78
_fn79 = R.fn("need_kind", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "kind"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_kind = R.patternArg(A,K,1, "kind")
            if v_priv_failed then
                do return R.None end
            end
            if R.bin("!=", R.call(_fn72, v_ps), v_kind) then
                do local unused = R.call(_fn68, R.bin("+", R.bin("+", R.bin("+", "expected ", v_kind), " token got "), R.call(_fn77, v_ps))) end
            end
            do local unused = R.call(_fn75, v_ps) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for need_kind")
end)
    _mod1["need_kind"] = _fn79
_fn80 = R.fn("end_statement", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if R.bin("==", R.call(_fn72, v_ps), "nl") then
                do local unused = R.call(_fn75, v_ps) end
            elseif (R.bin(">", R.call(P["len"], v_ps), R.num("2")) and R.get(v_ps, R.num("2"))) then
                R.set(v_ps, R.num("2"), false)
            else
                do local unused = R.call(_fn79, v_ps, "nl") end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for end_statement")
end)
    _mod1["end_statement"] = _fn80
_fn81 = R.fn("trim_doc", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_a = R.num("1")
            local v_b = R.call(P["len"], v_s)
            while (R.bin("<=", v_a, v_b) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("13")))) do
                v_a = R.bin("+", v_a, R.num("1"))
            end
            while (R.bin(">=", v_b, v_a) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("13")))) do
                v_b = R.bin("-", v_b, R.num("1"))
            end
            if R.bin("<", v_b, v_a) then
                do return "" end
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_a, v_b) end
            do return R.None end
        end
    end
    error("no matching clause for trim_doc")
end)
    _mod1["trim_doc"] = _fn81
_fn82 = R.fn("pending_doc", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if R.bin(">", R.call(P["len"], v_ps), R.num("4")) then
                do return R.get(v_ps, R.num("4")) end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for pending_doc")
end)
    _mod1["pending_doc"] = _fn82
_fn83 = R.fn("set_pending_doc", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "text"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_text = R.patternArg(A,K,1, "text")
            while R.bin("<=", R.call(P["len"], v_ps), R.num("4")) do
                do local unused = R.call(P["push_back"], v_ps, "") end
            end
            R.set(v_ps, R.num("4"), v_text)
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for set_pending_doc")
end)
    _mod1["set_pending_doc"] = _fn83
_fn84 = R.fn("clear_pending_doc", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            while R.bin("<=", R.call(P["len"], v_ps), R.num("4")) do
                do local unused = R.call(P["push_back"], v_ps, "") end
            end
            R.set(v_ps, R.num("4"), "")
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for clear_pending_doc")
end)
    _mod1["clear_pending_doc"] = _fn84
_fn85 = R.fn("prec", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"oper"},false,false) then
            local v_oper = R.patternArg(A,K,0, "oper")
            if (R.bin("==", v_oper, "or") or R.bin("==", v_oper, "||")) then
                do return R.num("1") end
            end
            if (R.bin("==", v_oper, "and") or R.bin("==", v_oper, "&&")) then
                do return R.num("2") end
            end
            if (((((R.bin("==", v_oper, "==") or R.bin("==", v_oper, "!=")) or R.bin("==", v_oper, "<")) or R.bin("==", v_oper, "<=")) or R.bin("==", v_oper, ">")) or R.bin("==", v_oper, ">=")) then
                do return R.num("3") end
            end
            if (R.bin("==", v_oper, "+") or R.bin("==", v_oper, "-")) then
                do return R.num("4") end
            end
            if ((R.bin("==", v_oper, "*") or R.bin("==", v_oper, "/")) or R.bin("==", v_oper, "%")) then
                do return R.num("5") end
            end
            do return R.num("0") end
            do return R.None end
        end
    end
    error("no matching clause for prec")
end)
    _mod1["prec"] = _fn85
_fn86 = R.fn("recover_statement", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "start_pos"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_start_pos = R.patternArg(A,K,1, "start_pos")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_i = v_start_pos
            local v_depth = R.num("0")
            local v_n = R.call(P["len"], v_toks)
            while R.bin("<", v_i, v_n) do
                local v_kind = R.get(R.get(v_toks, v_i), R.num("0"))
                if R.bin("==", v_kind, "eof") then
                    do break end
                end
                if R.bin("==", v_kind, "nl") then
                    if R.bin("==", v_depth, R.num("0")) then
                        v_i = R.bin("+", v_i, R.num("1"))
                        if (R.bin("<", v_i, v_n) and R.bin("==", R.get(R.get(v_toks, v_i), R.num("0")), "indent")) then
                            v_depth = R.num("1")
                            v_i = R.bin("+", v_i, R.num("1"))
                        else
                            do break end
                        end
                    else
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                elseif R.bin("==", v_kind, "indent") then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif R.bin("==", v_kind, "dedent") then
                    if R.bin("==", v_depth, R.num("0")) then
                        do break end
                    end
                    v_depth = R.bin("-", v_depth, R.num("1"))
                    v_i = R.bin("+", v_i, R.num("1"))
                    if R.bin("==", v_depth, R.num("0")) then
                        do break end
                    end
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            R.set(v_ps, R.num("1"), v_i)
            v_priv_failed = false
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for recover_statement")
end)
    _mod1["recover_statement"] = _fn86
_fn87 = R.fn("parse_program", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_stmts = R.list()
            while R.bin("!=", R.call(_fn72, v_ps), "eof") do
                if R.bin("==", R.call(_fn72, v_ps), "nl") then
                    do local unused = R.call(_fn75, v_ps) end
                elseif R.bin("==", R.call(_fn72, v_ps), "doc") then
                    do local unused = R.call(_fn83, v_ps, R.call(_fn81, R.get(R.call(_fn70, v_ps), R.num("1")))) end
                    do local unused = R.call(_fn75, v_ps) end
                else
                    local v_start = R.get(v_ps, R.num("1"))
                    local v_start_tok = R.call(_fn70, v_ps)
                    local v_stmt = R.call(_fn116, v_ps)
                    if v_priv_failed then
                        local v_err_node = R.list("error_stmt", v_priv_last_error_msg, v_priv_last_error_code)
                        do local unused = R.call(_fn47, v_err_node, v_start_tok) end
                        do local unused = R.call(_fn65, v_err_node, v_priv_last_error_code, v_priv_last_error_msg) end
                        do local unused = R.call(P["push_back"], v_stmts, v_err_node) end
                        do local unused = R.call(_fn84, v_ps) end
                        do local unused = R.call(_fn86, v_ps, v_start) end
                    else
                        do local unused = R.call(P["push_back"], v_stmts, v_stmt) end
                        do local unused = R.call(_fn84, v_ps) end
                    end
                end
            end
            do return v_stmts end
            do return R.None end
        end
    end
    error("no matching clause for parse_program")
end)
    _mod1["parse_program"] = _fn87
_fn88 = R.fn("parse_block", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(_fn79, v_ps, "nl") end
            do local unused = R.call(_fn79, v_ps, "indent") end
            local v_stmts = R.list()
            while (R.bin("!=", R.call(_fn72, v_ps), "dedent") and R.bin("!=", R.call(_fn72, v_ps), "eof")) do
                if R.bin("==", R.call(_fn72, v_ps), "nl") then
                    do local unused = R.call(_fn75, v_ps) end
                elseif R.bin("==", R.call(_fn72, v_ps), "doc") then
                    do local unused = R.call(_fn83, v_ps, R.call(_fn81, R.get(R.call(_fn70, v_ps), R.num("1")))) end
                    do local unused = R.call(_fn75, v_ps) end
                else
                    local v_start = R.get(v_ps, R.num("1"))
                    local v_start_tok = R.call(_fn70, v_ps)
                    local v_stmt = R.call(_fn116, v_ps)
                    if v_priv_failed then
                        local v_err_node = R.list("error_stmt", v_priv_last_error_msg, v_priv_last_error_code)
                        do local unused = R.call(_fn47, v_err_node, v_start_tok) end
                        do local unused = R.call(_fn65, v_err_node, v_priv_last_error_code, v_priv_last_error_msg) end
                        do local unused = R.call(P["push_back"], v_stmts, v_err_node) end
                        do local unused = R.call(_fn84, v_ps) end
                        do local unused = R.call(_fn86, v_ps, v_start) end
                    else
                        do local unused = R.call(P["push_back"], v_stmts, v_stmt) end
                        do local unused = R.call(_fn84, v_ps) end
                    end
                end
            end
            do local unused = R.call(_fn79, v_ps, "dedent") end
            do return v_stmts end
            do return R.None end
        end
    end
    error("no matching clause for parse_block")
end)
    _mod1["parse_block"] = _fn88
_fn89 = R.fn("parse_if", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            local v_branches = R.list()
            local v_cond = R.call(_fn117, v_ps)
            do local unused = R.call(_fn78, v_ps, ":") end
            local v_body = R.call(_fn88, v_ps)
            do local unused = R.call(P["push_back"], v_branches, R.list(v_cond, v_body)) end
            while R.bin("==", R.call(_fn71, v_ps), "elif") do
                do local unused = R.call(_fn75, v_ps) end
                local v_c = R.call(_fn117, v_ps)
                do local unused = R.call(_fn78, v_ps, ":") end
                local v_b = R.call(_fn88, v_ps)
                do local unused = R.call(P["push_back"], v_branches, R.list(v_c, v_b)) end
            end
            local v_else_body = R.list()
            if R.bin("==", R.call(_fn71, v_ps), "else") then
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn78, v_ps, ":") end
                v_else_body = R.call(_fn88, v_ps)
            end
            do return R.list("if", v_branches, v_else_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_if")
end)
    _mod1["parse_if"] = _fn89
_fn90 = R.fn("parse_while", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            local v_cond = R.call(_fn117, v_ps)
            do local unused = R.call(_fn78, v_ps, ":") end
            local v_body = R.call(_fn88, v_ps)
            do return R.list("while", v_cond, v_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_while")
end)
    _mod1["parse_while"] = _fn90
_fn91 = R.fn("parse_loop_stmt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            do local unused = R.call(_fn78, v_ps, ":") end
            local v_body = R.call(_fn88, v_ps)
            do return R.list("loop", v_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_loop_stmt")
end)
    _mod1["parse_loop_stmt"] = _fn91
_fn92 = R.fn("parse_pattern_multi", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("pwild") end
            end
            local v_first = R.call(_fn119, v_ps)
            if (not R.call(_fn76, v_ps, ",")) then
                do return v_first end
            end
            local v_items = R.list(v_first)
            while true do
                if v_priv_failed then
                    do break end
                end
                do local unused = R.call(P["push_back"], v_items, R.call(_fn119, v_ps)) end
                if (not R.call(_fn76, v_ps, ",")) then
                    do break end
                end
            end
            do return R.list("ptuple", v_items) end
            do return R.None end
        end
    end
    error("no matching clause for parse_pattern_multi")
end)
    _mod1["parse_pattern_multi"] = _fn92
_fn93 = R.fn("parse_for", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "kind"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_kind = R.patternArg(A,K,1, "kind")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            local v_pat = R.call(_fn92, v_ps)
            do local unused = R.call(_fn78, v_ps, "in") end
            local v_iter = R.call(_fn117, v_ps)
            do local unused = R.call(_fn78, v_ps, ":") end
            local v_body = R.call(_fn88, v_ps)
            if R.bin("==", v_kind, "efor") then
                do return R.list("for", v_pat, v_iter, v_body, true) end
            end
            do return R.list("for", v_pat, v_iter, v_body, false) end
            do return R.None end
        end
    end
    error("no matching clause for parse_for")
end)
    _mod1["parse_for"] = _fn93
_fn94 = R.fn("parse_map_pattern", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "typ"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_typ = R.patternArg(A,K,1, "typ")
            local v_map_keys = R.list()
            local v_pats = R.list()
            if (not R.call(_fn76, v_ps, "}")) then
                while true do
                    if v_priv_failed then
                        do break end
                    end
                    local v_t = R.call(_fn70, v_ps)
                    local v_kind = R.get(v_t, R.num("0"))
                    local v_text = R.get(v_t, R.num("1"))
                    if R.bin("==", v_kind, "atom") then
                        do local unused = R.call(_fn75, v_ps) end
                        local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text))
                        do local unused = R.call(P["push_back"], v_map_keys, R.list("atom", v_name)) end
                        if R.call(_fn76, v_ps, ":") then
                            do local unused = R.call(P["push_back"], v_pats, R.call(_fn119, v_ps)) end
                        else
                            do local unused = R.call(P["push_back"], v_pats, R.list("pvar", v_name)) end
                        end
                    elseif R.bin("==", v_kind, "str") then
                        do local unused = R.call(_fn75, v_ps) end
                        do local unused = R.call(P["push_back"], v_map_keys, R.list("str", v_text)) end
                        do local unused = R.call(_fn78, v_ps, ":") end
                        do local unused = R.call(P["push_back"], v_pats, R.call(_fn119, v_ps)) end
                    elseif R.bin("==", v_text, "[") then
                        do local unused = R.call(_fn75, v_ps) end
                        local v_k = R.call(_fn117, v_ps)
                        do local unused = R.call(_fn78, v_ps, "]") end
                        do local unused = R.call(_fn78, v_ps, ":") end
                        do local unused = R.call(P["push_back"], v_map_keys, v_k) end
                        do local unused = R.call(P["push_back"], v_pats, R.call(_fn119, v_ps)) end
                    elseif R.bin("==", v_kind, "name") then
                        do local unused = R.call(_fn75, v_ps) end
                        do local unused = R.call(P["push_back"], v_map_keys, R.list("atom", v_text)) end
                        if R.call(_fn76, v_ps, ":") then
                            do local unused = R.call(P["push_back"], v_pats, R.call(_fn119, v_ps)) end
                        else
                            do local unused = R.call(P["push_back"], v_pats, R.list("pvar", v_text)) end
                        end
                    else
                        do local unused = R.call(_fn68, R.bin("+", "bad map pattern key ", v_text)) end
                        do break end
                    end
                    if (not R.call(_fn76, v_ps, ",")) then
                        do local unused = R.call(_fn78, v_ps, "}") end
                        do break end
                    end
                end
            end
            do return R.list("pmap", v_typ, v_map_keys, v_pats) end
            do return R.None end
        end
    end
    error("no matching clause for parse_map_pattern")
end)
    _mod1["parse_map_pattern"] = _fn94
_fn95 = R.fn("in_list_p", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for in_list_p")
end)
    _mod1["in_list_p"] = _fn95
_fn96 = R.fn("pat_plain_string", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"raw"},false,false) then
            local v_raw = R.patternArg(A,K,0, "raw")
            if R.bin("<", R.call(P["len"], v_raw), R.num("2")) then
                do return false end
            end
            if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, R.num("1")), R.num("96")) then
                do return true end
            end
            local v_i = R.num("2")
            local v_last = R.bin("-", R.call(P["len"], v_raw), R.num("1"))
            while R.bin("<=", v_i, v_last) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, v_i)
                if R.bin("==", v_c, R.num("92")) then
                    v_i = R.bin("+", v_i, R.num("2"))
                elseif R.bin("==", v_c, R.num("123")) then
                    do return false end
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for pat_plain_string")
end)
    _mod1["pat_plain_string"] = _fn96
_fn97 = R.fn("parse_pattern_inner", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("pwild") end
            end
            local v_t = R.call(_fn70, v_ps)
            local v_kind = R.get(v_t, R.num("0"))
            local v_text = R.get(v_t, R.num("1"))
            if R.bin("==", v_text, "{") then
                do local unused = R.call(_fn75, v_ps) end
                do return R.call(_fn94, v_ps, "") end
            end
            if ((R.bin("==", v_kind, "name") and R.bin("==", R.call(_fn73, v_ps), "%")) and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("2")), R.num("1")), "{")) then
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                do return R.call(_fn94, v_ps, v_text) end
            end
            if R.bin("==", v_text, "_") then
                do local unused = R.call(_fn75, v_ps) end
                do return R.list("pwild") end
            end
            if R.bin("==", v_kind, "num") then
                do local unused = R.call(_fn75, v_ps) end
                if ((R.bin("==", R.call(_fn71, v_ps), "<>") or R.bin("==", R.call(_fn71, v_ps), "+")) or R.bin("==", R.call(_fn71, v_ps), "..")) then
                    do local unused = R.call(_fn68, R.bin("+", "string prefix pattern requires a string literal before ", R.call(_fn71, v_ps))) end
                    do return R.list("plit", R.list("num", v_text)) end
                end
                do return R.list("plit", R.list("num", v_text)) end
            end
            if R.bin("==", v_text, "^") then
                do local unused = R.call(_fn75, v_ps) end
                local v_name = R.call(_fn71, v_ps)
                do local unused = R.call(_fn75, v_ps) end
                do return R.list("plit", R.list("var", v_name)) end
            end
            if R.bin("==", v_text, "$") then
                do local unused = R.call(_fn75, v_ps) end
                local v_name = R.call(_fn71, v_ps)
                do local unused = R.call(_fn75, v_ps) end
                do return R.list("plit", R.list("var", v_name)) end
            end
            if ((R.bin("==", v_kind, "name") and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("1"), R.num("1")), "$")) and R.bin(">", R.call(P["len"], v_text), R.num("1"))) then
                do local unused = R.call(_fn75, v_ps) end
                do return R.list("plit", R.list("var", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text)))) end
            end
            if R.bin("==", v_kind, "str") then
                do local unused = R.call(_fn75, v_ps) end
                if ((R.bin("==", R.call(_fn71, v_ps), "<>") or R.bin("==", R.call(_fn71, v_ps), "+")) or R.bin("==", R.call(_fn71, v_ps), "..")) then
                    local v_opname = R.call(_fn71, v_ps)
                    if (not R.call(_fn96, v_text)) then
                        do local unused = R.call(_fn68, R.bin("+", "string prefix pattern requires a string literal without interpolation before ", v_opname)) end
                        do return R.list("plit", R.list("str", v_text)) end
                    end
                    do local unused = R.call(_fn75, v_ps) end
                    do return R.list("pprefix", R.list("str", v_text), R.call(_fn119, v_ps)) end
                end
                do return R.list("plit", R.list("str", v_text)) end
            end
            if R.bin("==", v_kind, "atom") then
                do local unused = R.call(_fn75, v_ps) end
                local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text))
                if R.bin("==", R.call(_fn71, v_ps), "(") then
                    do local unused = R.call(_fn75, v_ps) end
                    local v_items = R.list()
                    if (not R.call(_fn76, v_ps, ")")) then
                        while true do
                            if v_priv_failed then
                                do break end
                            end
                            do local unused = R.call(P["push_back"], v_items, R.call(_fn119, v_ps)) end
                            if (not R.call(_fn76, v_ps, ",")) then
                                do local unused = R.call(_fn78, v_ps, ")") end
                                do break end
                            end
                        end
                    end
                    do return R.list("ptag", v_name, v_items) end
                end
                do return R.list("plit", R.list("atom", v_name)) end
            end
            if (R.bin("==", v_text, "true") or R.bin("==", v_text, "false")) then
                do local unused = R.call(_fn75, v_ps) end
                do return R.list("plit", R.list("bool", v_text)) end
            end
            if R.bin("==", v_text, "None") then
                do local unused = R.call(_fn75, v_ps) end
                do return R.list("plit", R.list("none")) end
            end
            if R.bin("==", v_text, "[") then
                do local unused = R.call(_fn75, v_ps) end
                local v_items = R.list()
                local v_rest = R.list()
                if (not R.call(_fn76, v_ps, "]")) then
                    while true do
                        if v_priv_failed then
                            do break end
                        end
                        if R.bin("==", R.call(_fn71, v_ps), "|") then
                            do local unused = R.call(_fn68, "list tail needs an element before |") end
                            do break end
                        end
                        do local unused = R.call(P["push_back"], v_items, R.call(_fn119, v_ps)) end
                        if R.bin("==", R.call(_fn71, v_ps), "|") then
                            do local unused = R.call(_fn75, v_ps) end
                            v_rest = R.list(R.call(_fn119, v_ps))
                            do local unused = R.call(_fn78, v_ps, "]") end
                            do break end
                        end
                        if (not R.call(_fn76, v_ps, ",")) then
                            do local unused = R.call(_fn78, v_ps, "]") end
                            do break end
                        end
                    end
                end
                do return R.list("plist", v_items, v_rest) end
            end
            if R.bin("==", v_text, "(") then
                do local unused = R.call(_fn75, v_ps) end
                local v_items = R.list()
                if (not R.call(_fn76, v_ps, ")")) then
                    while true do
                        if v_priv_failed then
                            do break end
                        end
                        if R.bin("==", R.call(_fn71, v_ps), "|") then
                            do local unused = R.call(_fn68, "list tail needs an element before |") end
                            do break end
                        end
                        do local unused = R.call(P["push_back"], v_items, R.call(_fn119, v_ps)) end
                        if R.bin("==", R.call(_fn71, v_ps), "|") then
                            do local unused = R.call(_fn68, "tuple pattern cannot have a | tail") end
                            do break end
                        end
                        if (not R.call(_fn76, v_ps, ",")) then
                            do local unused = R.call(_fn78, v_ps, ")") end
                            do break end
                        end
                    end
                end
                do return R.list("ptuple", v_items) end
            end
            if R.bin("==", v_kind, "name") then
                do local unused = R.call(_fn75, v_ps) end
                if R.bin("==", R.call(_fn71, v_ps), "(") then
                    do local unused = R.call(_fn75, v_ps) end
                    local v_items = R.list()
                    if (not R.call(_fn76, v_ps, ")")) then
                        while true do
                            if v_priv_failed then
                                do break end
                            end
                            do local unused = R.call(P["push_back"], v_items, R.call(_fn119, v_ps)) end
                            if (not R.call(_fn76, v_ps, ",")) then
                                do local unused = R.call(_fn78, v_ps, ")") end
                                do break end
                            end
                        end
                    end
                    do return R.list("ptag", v_text, v_items) end
                end
                do return R.list("pvar", v_text) end
            end
            do local unused = R.call(_fn68, R.bin("+", "bad pattern token ", v_text)) end
            do return R.list("pwild") end
            do return R.None end
        end
    end
    error("no matching clause for parse_pattern_inner")
end)
    _mod1["parse_pattern_inner"] = _fn97
_fn98 = R.fn("read_annotation", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "mode"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_mode = R.patternArg(A,K,1, "mode")
            if v_priv_failed then
                do return R.list() end
            end
            local v_toks = R.list()
            local v_depth = R.num("0")
            while true do
                if v_priv_failed then
                    do break end
                end
                local v_t = R.call(_fn70, v_ps)
                local v_kind = R.get(v_t, R.num("0"))
                local v_text = R.get(v_t, R.num("1"))
                if (((R.bin("==", v_kind, "eof") or R.bin("==", v_kind, "nl")) or R.bin("==", v_kind, "indent")) or R.bin("==", v_kind, "dedent")) then
                    do break end
                end
                if R.bin("==", v_depth, R.num("0")) then
                    if (R.bin("==", v_mode, "param") and ((R.bin("==", v_text, ",") or R.bin("==", v_text, ")")) or R.bin("==", v_text, "\\\\"))) then
                        do break end
                    end
                    if (R.bin("==", v_mode, "closure_param") and ((R.bin("==", v_text, ",") or R.bin("==", v_text, "|")) or R.bin("==", v_text, ")"))) then
                        do break end
                    end
                    if (R.bin("==", v_mode, "return") and (R.bin("==", v_text, "=") or R.bin("==", v_text, "when"))) then
                        do break end
                    end
                    if (R.bin("==", v_mode, "decl") and (R.bin("==", v_text, "=") or R.bin("==", v_text, ":="))) then
                        do break end
                    end
                end
                if ((R.bin("==", v_text, "(") or R.bin("==", v_text, "[")) or R.bin("==", v_text, "{")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif ((R.bin("==", v_text, ")") or R.bin("==", v_text, "]")) or R.bin("==", v_text, "}")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                end
                do local unused = R.call(P["push_back"], v_toks, v_text) end
                do local unused = R.call(_fn75, v_ps) end
            end
            do return v_toks end
            do return R.None end
        end
    end
    error("no matching clause for read_annotation")
end)
    _mod1["read_annotation"] = _fn98
_fn99 = R.fn("parse_params", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "closing"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_closing = R.patternArg(A,K,1, "closing")
            do local unused = R.call(_fn78, v_ps, "(") end
            local v_params = R.list()
            local v_defaults = R.list()
            local v_rest = R.list()
            local v_kw = R.list()
            local v_shared = R.num("0")
            local v_default_seen = false
            if (not R.call(_fn76, v_ps, ")")) then
                while true do
                    if v_priv_failed then
                        do break end
                    end
                    if R.bin(">", R.call(P["len"], v_kw), R.num("0")) then
                        do local unused = R.call(_fn68, "** parameter must be last") end
                        do break end
                    end
                    if (R.bin("==", R.call(_fn71, v_ps), "*") or R.bin("==", R.call(_fn71, v_ps), "**")) then
                        if v_default_seen then
                            do local unused = R.call(_fn68, "default parameters cannot be followed by * or **") end
                            do break end
                        end
                        local v_star = R.call(_fn71, v_ps)
                        do local unused = R.call(_fn75, v_ps) end
                        local v_pat = R.call(_fn119, v_ps)
                        if R.call(_fn76, v_ps, ":") then
                            v_pat = R.list("pann", v_pat, R.call(_fn98, v_ps, "param"))
                        end
                        if R.bin("==", v_star, "**") then
                            v_kw = v_pat
                        elseif R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                            do local unused = R.call(_fn68, "duplicate * parameter") end
                            do break end
                        else
                            v_rest = v_pat
                        end
                    else
                        if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                            do local unused = R.call(_fn68, "expected ** parameter after * parameter") end
                            do break end
                        end
                        local v_pat = R.call(_fn119, v_ps)
                        do local unused = R.call(P["push_back"], v_params, v_pat) end
                        do local unused = R.call(P["push_back"], v_defaults, R.list()) end
                        if R.call(_fn76, v_ps, ":") then
                            local v_toks = R.call(_fn98, v_ps, "param")
                            local v_j = v_shared
                            while R.bin("<", v_j, R.call(P["len"], v_params)) do
                                R.set(v_params, v_j, R.list("pann", R.get(v_params, v_j), v_toks))
                                v_j = R.bin("+", v_j, R.num("1"))
                            end
                            v_shared = R.call(P["len"], v_params)
                        end
                        if R.call(_fn76, v_ps, "\\\\") then
                            if R.bin("==", v_closing, "|") then
                                do local unused = R.call(_fn68, "default parameters are only supported on named functions") end
                                do break end
                            end
                            if R.bin("!=", R.get(v_pat, R.num("0")), "pvar") then
                                do local unused = R.call(_fn68, "default parameter must be a simple name") end
                                do break end
                            end
                            R.set(v_defaults, R.bin("-", R.call(P["len"], v_defaults), R.num("1")), R.list(R.call(_fn117, v_ps)))
                            v_default_seen = true
                        elseif v_default_seen then
                            do local unused = R.call(_fn68, "required parameter cannot follow a default parameter") end
                            do break end
                        end
                    end
                    if (not R.call(_fn76, v_ps, ",")) then
                        do local unused = R.call(_fn78, v_ps, v_closing) end
                        do break end
                    end
                end
            end
            do return R.list(v_params, v_defaults, v_rest, v_kw) end
            do return R.None end
        end
    end
    error("no matching clause for parse_params")
end)
    _mod1["parse_params"] = _fn99
_fn100 = R.fn("parse_closure_params", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_params = R.list()
            local v_rest = R.list()
            local v_kw = R.list()
            if R.bin("==", R.call(_fn71, v_ps), "|") then
                do local unused = R.call(_fn75, v_ps) end
                do return R.list(v_params, v_rest, v_kw) end
            end
            while true do
                if v_priv_failed then
                    do break end
                end
                if R.bin(">", R.call(P["len"], v_kw), R.num("0")) then
                    do local unused = R.call(_fn68, "** parameter must be last") end
                    do break end
                end
                if (R.bin("==", R.call(_fn71, v_ps), "*") or R.bin("==", R.call(_fn71, v_ps), "**")) then
                    local v_star = R.call(_fn71, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    local v_pat = R.call(_fn119, v_ps)
                    if R.bin("==", v_star, "**") then
                        v_kw = v_pat
                    elseif R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                        do local unused = R.call(_fn68, "duplicate * parameter") end
                        do break end
                    else
                        v_rest = v_pat
                    end
                else
                    if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                        do local unused = R.call(_fn68, "expected ** parameter after * parameter") end
                        do break end
                    end
                    local v_pat = R.call(_fn119, v_ps)
                    if R.bin("==", R.call(_fn71, v_ps), "\\\\") then
                        do local unused = R.call(_fn68, "default parameters are only supported on named functions") end
                        do break end
                    end
                    if R.call(_fn76, v_ps, ":") then
                        v_pat = R.list("pann", v_pat, R.call(_fn98, v_ps, "closure_param"))
                    end
                    do local unused = R.call(P["push_back"], v_params, v_pat) end
                end
                if (not R.call(_fn76, v_ps, ",")) then
                    do local unused = R.call(_fn78, v_ps, "|") end
                    do break end
                end
            end
            do return R.list(v_params, v_rest, v_kw) end
            do return R.None end
        end
    end
    error("no matching clause for parse_closure_params")
end)
    _mod1["parse_closure_params"] = _fn100
_fn101 = R.fn("parse_clause_generics", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_gens = R.list()
            while R.bin("==", R.call(_fn71, v_ps), "'") do
                do local unused = R.call(_fn75, v_ps) end
                local v_name = R.call(_fn71, v_ps)
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(P["push_back"], v_gens, R.bin("+", "'", v_name)) end
            end
            do return v_gens end
            do return R.None end
        end
    end
    error("no matching clause for parse_clause_generics")
end)
    _mod1["parse_clause_generics"] = _fn101
_fn102 = R.fn("parse_function", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "decorators", "doc"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_decorators = R.patternArg(A,K,1, "decorators")
            local v_doc = R.patternArg(A,K,2, "doc")
            local v_kind = R.call(_fn71, v_ps)
            do local unused = R.call(_fn75, v_ps) end
            local v_name = R.call(_fn71, v_ps)
            do local unused = R.call(_fn75, v_ps) end
            local v_clauses = R.list()
            while true do
                if v_priv_failed then
                    do break end
                end
                local v_clause_tok = R.call(_fn70, v_ps)
                local v_gens = R.call(_fn101, v_ps)
                if R.bin("!=", R.call(_fn71, v_ps), "(") then
                    do local unused = R.call(_fn68, "expected function parameters") end
                    do break end
                end
                local v_parsed = R.call(_fn99, v_ps, ")")
                local v_params = R.get(v_parsed, R.num("0"))
                local v_defaults = R.get(v_parsed, R.num("1"))
                local v_rest = R.get(v_parsed, R.num("2"))
                local v_kw = R.get(v_parsed, R.num("3"))
                local v_result_tokens = R.list()
                local v_effects = R.list()
                if R.call(_fn76, v_ps, ":") then
                    if R.bin("==", R.call(_fn71, v_ps), "<") then
                        v_effects = R.call(_fn111, v_ps)
                        if (R.bin("!=", R.call(_fn71, v_ps), "=") and R.bin("!=", R.call(_fn71, v_ps), "when")) then
                            v_result_tokens = R.call(_fn98, v_ps, "return")
                        end
                    else
                        v_result_tokens = R.call(_fn98, v_ps, "return")
                    end
                end
                local v_guard = R.list()
                if R.call(_fn76, v_ps, "when") then
                    v_guard = R.list(R.call(_fn117, v_ps))
                end
                do local unused = R.call(_fn78, v_ps, "=") end
                local v_body = R.call(_fn88, v_ps)
                local v_clause_node = R.list(v_params, v_defaults, v_guard, v_body, v_result_tokens, v_gens, v_rest, v_kw, v_effects)
                do local unused = R.call(_fn47, v_clause_node, v_clause_tok) end
                do local unused = R.call(P["push_back"], v_clauses, v_clause_node) end
                if (((R.bin("==", R.call(_fn71, v_ps), "fun") or R.bin("==", R.call(_fn71, v_ps), "op")) and R.bin("==", R.call(_fn71, v_ps), v_kind)) and R.bin("==", R.call(_fn73, v_ps), v_name)) then
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(_fn75, v_ps) end
                else
                    do break end
                end
            end
            do return R.list(v_kind, v_name, v_clauses, v_decorators, v_doc) end
            do return R.None end
        end
    end
    error("no matching clause for parse_function")
end)
    _mod1["parse_function"] = _fn102
_fn103 = R.fn("parse_typedef", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            local v_name = R.call(_fn71, v_ps)
            if ((R.bin("==", R.call(P["len"], v_name), R.num("0")) or R.bin("<", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("65"))) or R.bin(">", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("90"))) then
                do local unused = R.call(_fn68, R.bin("+", R.bin("+", "expected uppercase type alias name, got \"", v_name), "\"")) end
            end
            if R.call(_fn95, v_priv_typedefs, v_name) then
                do local unused = R.call(_fn68, R.bin("+", R.bin("+", "duplicate type alias \"", v_name), "\"")) end
            else
                do local unused = R.call(P["push_back"], v_priv_typedefs, v_name) end
            end
            do local unused = R.call(_fn75, v_ps) end
            local v_params = R.list()
            while R.bin("==", R.call(_fn71, v_ps), "'") do
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(P["push_back"], v_params, R.bin("+", "'", R.call(_fn71, v_ps))) end
                do local unused = R.call(_fn75, v_ps) end
            end
            do local unused = R.call(_fn78, v_ps, "=") end
            local v_toks = R.call(_fn98, v_ps, "typedef")
            do local unused = R.call(_fn80, v_ps) end
            do return R.list("typedef", v_name, v_params, v_toks) end
            do return R.None end
        end
    end
    error("no matching clause for parse_typedef")
end)
    _mod1["parse_typedef"] = _fn103
_fn104 = R.fn("parse_use", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            local v_segs = R.list(R.list("name", R.call(_fn71, v_ps)))
            do local unused = R.call(_fn75, v_ps) end
            while true do
                if v_priv_failed then
                    do break end
                end
                if R.bin("==", R.call(_fn71, v_ps), "...") then
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(P["push_back"], v_segs, R.list("all")) end
                    do break end
                end
                if (not R.call(_fn76, v_ps, ".")) then
                    do break end
                end
                if R.bin("==", R.call(_fn71, v_ps), "...") then
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(P["push_back"], v_segs, R.list("all")) end
                    do break end
                end
                if R.call(_fn76, v_ps, "{") then
                    local v_parts = R.list()
                    if (not R.call(_fn76, v_ps, "}")) then
                        while true do
                            if v_priv_failed then
                                do break end
                            end
                            do local unused = R.call(P["push_back"], v_parts, R.call(_fn71, v_ps)) end
                            do local unused = R.call(_fn75, v_ps) end
                            if (not R.call(_fn76, v_ps, ",")) then
                                do local unused = R.call(_fn78, v_ps, "}") end
                                do break end
                            end
                        end
                    end
                    do local unused = R.call(P["push_back"], v_segs, R.list("group", v_parts)) end
                    do break end
                end
                do local unused = R.call(P["push_back"], v_segs, R.list("name", R.call(_fn71, v_ps))) end
                do local unused = R.call(_fn75, v_ps) end
            end
            do local unused = R.call(_fn80, v_ps) end
            do return R.list("use", v_segs) end
            do return R.None end
        end
    end
    error("no matching clause for parse_use")
end)
    _mod1["parse_use"] = _fn104
_fn105 = R.fn("parse_mod", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            local v_name = R.call(_fn71, v_ps)
            do local unused = R.call(_fn75, v_ps) end
            do local unused = R.call(_fn78, v_ps, ":") end
            local v_body = R.call(_fn88, v_ps)
            do return R.list("mod", v_name, v_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_mod")
end)
    _mod1["parse_mod"] = _fn105
_fn106 = R.fn("label_active", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "name"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_name = R.patternArg(A,K,1, "name")
            if R.bin("<", R.call(P["len"], v_ps), R.num("4")) then
                do return false end
            end
            for _item in R.iter(R.get(v_ps, R.num("3"))) do
                local v_label = _item
                if R.bin("==", v_label, v_name) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for label_active")
end)
    _mod1["label_active"] = _fn106
_fn107 = R.fn("scan_top_assign", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "want"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_want = R.patternArg(A,K,1, "want")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_i = R.get(v_ps, R.num("1"))
            local v_depth = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_toks)) do
                local v_t = R.get(v_toks, v_i)
                local v_kind = R.get(v_t, R.num("0"))
                local v_text = R.get(v_t, R.num("1"))
                if (((R.bin("==", v_kind, "nl") or R.bin("==", v_kind, "eof")) or R.bin("==", v_kind, "indent")) or R.bin("==", v_kind, "dedent")) then
                    do return false end
                end
                if (R.bin("==", v_depth, R.num("0")) and R.bin("==", v_text, v_want)) then
                    do return true end
                end
                if ((R.bin("==", v_text, "(") or R.bin("==", v_text, "[")) or R.bin("==", v_text, "{")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif ((R.bin("==", v_text, ")") or R.bin("==", v_text, "]")) or R.bin("==", v_text, "}")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for scan_top_assign")
end)
    _mod1["scan_top_assign"] = _fn107
_fn108 = R.fn("parse_arg_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_args = R.list()
            if v_priv_failed then
                do return v_args end
            end
            if R.call(_fn76, v_ps, ")") then
                do return v_args end
            end
            while true do
                if v_priv_failed then
                    do break end
                end
                if R.call(_fn76, v_ps, "*") then
                    do local unused = R.call(P["push_back"], v_args, R.list("spread", R.call(_fn117, v_ps))) end
                elseif R.call(_fn76, v_ps, "**") then
                    do local unused = R.call(P["push_back"], v_args, R.list("kwspread", R.call(_fn117, v_ps))) end
                elseif (R.bin("==", R.call(_fn72, v_ps), "name") and R.bin("==", R.call(_fn73, v_ps), "=")) then
                    local v_arg_name = R.call(_fn71, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(P["push_back"], v_args, R.list("named", v_arg_name, R.call(_fn117, v_ps))) end
                else
                    do local unused = R.call(P["push_back"], v_args, R.call(_fn117, v_ps)) end
                end
                if R.call(_fn76, v_ps, ",") then
                    if R.call(_fn76, v_ps, ")") then
                        do break end
                    end
                else
                    do local unused = R.call(_fn78, v_ps, ")") end
                    do break end
                end
            end
            do return v_args end
            do return R.None end
        end
    end
    error("no matching clause for parse_arg_list")
end)
    _mod1["parse_arg_list"] = _fn108
_fn109 = R.fn("parse_decorator_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(_fn70, v_ps)
            do local unused = R.call(_fn75, v_ps) end
            local v_node = R.list("var", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, R.get(v_t, R.num("1")), R.num("2"), R.call(P["len"], R.get(v_t, R.num("1")))))
            if R.bin("==", R.call(_fn71, v_ps), "(") then
                do local unused = R.call(_fn75, v_ps) end
                v_node = R.list("call", v_node, R.call(_fn108, v_ps))
            end
            do return v_node end
            do return R.None end
        end
    end
    error("no matching clause for parse_decorator_expr")
end)
    _mod1["parse_decorator_expr"] = _fn109
_fn110 = R.fn("scan_send", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_toks = R.get(v_ps, R.num("0"))
            local v_i = R.get(v_ps, R.num("1"))
            local v_depth = R.num("0")
            local v_first = true
            while R.bin("<", v_i, R.call(P["len"], v_toks)) do
                local v_t = R.get(v_toks, v_i)
                local v_kind = R.get(v_t, R.num("0"))
                local v_text = R.get(v_t, R.num("1"))
                if (((R.bin("==", v_kind, "nl") or R.bin("==", v_kind, "eof")) or R.bin("==", v_kind, "indent")) or R.bin("==", v_kind, "dedent")) then
                    do return false end
                end
                if R.bin("==", v_depth, R.num("0")) then
                    if (R.bin("==", v_text, ":=") or R.bin("==", v_text, "=")) then
                        do return false end
                    end
                    if R.bin("==", v_text, "<-") then
                        if v_first then
                            do return false end
                        end
                        local v_prev = R.get(R.get(v_toks, R.bin("-", v_i, R.num("1"))), R.num("1"))
                        if ((R.bin("!=", R.call(_fn85, v_prev), R.num("0")) or R.bin("==", v_prev, "not")) or R.bin("==", v_prev, "!")) then
                            do local unused = R.None end
                        else
                            do return true end
                        end
                    end
                end
                if ((R.bin("==", v_text, "(") or R.bin("==", v_text, "[")) or R.bin("==", v_text, "{")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif ((R.bin("==", v_text, ")") or R.bin("==", v_text, "]")) or R.bin("==", v_text, "}")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                end
                v_first = false
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for scan_send")
end)
    _mod1["scan_send"] = _fn110
_fn111 = R.fn("read_effect_row", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_toks = R.list()
            if (not R.call(_fn76, v_ps, "<")) then
                do local unused = R.call(_fn68, "expected < to start effect annotation") end
                do return v_toks end
            end
            while (not v_priv_failed) do
                local v_t = R.call(_fn70, v_ps)
                if (((R.bin("==", R.get(v_t, R.num("0")), "eof") or R.bin("==", R.get(v_t, R.num("0")), "nl")) or R.bin("==", R.get(v_t, R.num("0")), "indent")) or R.bin("==", R.get(v_t, R.num("0")), "dedent")) then
                    do local unused = R.call(_fn68, "unterminated effect annotation") end
                    do break end
                end
                if R.call(_fn76, v_ps, ">") then
                    do break end
                end
                if ((((R.bin("!=", R.call(_fn71, v_ps), ",") and R.bin("!=", R.call(_fn71, v_ps), "|")) and R.bin("!=", R.get(v_t, R.num("0")), "name")) and R.bin("!=", R.get(v_t, R.num("0")), "type_var")) and (not (R.bin(">", R.call(P["len"], R.get(v_t, R.num("1"))), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, R.get(v_t, R.num("1")), R.num("1"), R.num("1")), "'")))) then
                    do local unused = R.call(_fn68, R.bin("+", "unexpected token in effect annotation: ", R.get(v_t, R.num("1")))) end
                    do break end
                end
                do local unused = R.call(P["push_back"], v_toks, R.call(_fn71, v_ps)) end
                do local unused = R.call(_fn75, v_ps) end
            end
            do return v_toks end
            do return R.None end
        end
    end
    error("no matching clause for read_effect_row")
end)
    _mod1["read_effect_row"] = _fn111
_fn112 = R.fn("parse_effect", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            if R.bin("!=", R.call(_fn72, v_ps), "name") then
                do local unused = R.call(_fn68, "expected effect name") end
                do return R.list("error") end
            end
            local v_name = R.call(_fn71, v_ps)
            if ((R.bin("==", R.call(P["len"], v_name), R.num("0")) or R.bin("<", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("65"))) or R.bin(">", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("90"))) then
                do local unused = R.call(_fn68, R.bin("+", "expected uppercase effect name, got ", v_name)) end
            end
            do local unused = R.call(_fn75, v_ps) end
            do local unused = R.call(_fn78, v_ps, ":") end
            do local unused = R.call(_fn79, v_ps, "nl") end
            do local unused = R.call(_fn79, v_ps, "indent") end
            local v_ops = R.list()
            local v_seen_ops = R.list()
            while (((not v_priv_failed) and R.bin("!=", R.call(_fn72, v_ps), "dedent")) and R.bin("!=", R.call(_fn72, v_ps), "eof")) do
                if (R.bin("==", R.call(_fn72, v_ps), "nl") or R.bin("==", R.call(_fn72, v_ps), "doc")) then
                    do local unused = R.call(_fn75, v_ps) end
                else
                    if R.bin("!=", R.call(_fn72, v_ps), "name") then
                        do local unused = R.call(_fn68, "expected operation name") end
                        do break end
                    end
                    local v_op_tok = R.call(_fn70, v_ps)
                    local v_op_name = R.call(_fn71, v_ps)
                    if R.call(_fn95, v_seen_ops, v_op_name) then
                        do local unused = R.call(_fn68, R.bin("+", R.bin("+", R.bin("+", "duplicate operation \"", v_op_name), "\" in effect "), v_name)) end
                    else
                        do local unused = R.call(P["push_back"], v_seen_ops, v_op_name) end
                    end
                    do local unused = R.call(_fn75, v_ps) end
                    if R.bin("!=", R.call(_fn71, v_ps), "(") then
                        do local unused = R.call(_fn68, "expected ( after operation name") end
                        do break end
                    end
                    local v_parsed = R.call(_fn99, v_ps, ")")
                    for _item in R.iter(R.get(v_parsed, R.num("1"))) do
                        local v_d = _item
                        if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                            do local unused = R.call(_fn68, "effect operations do not support default arguments") end
                        end
                    end
                    if (R.bin(">", R.call(P["len"], R.get(v_parsed, R.num("2"))), R.num("0")) or R.bin(">", R.call(P["len"], R.get(v_parsed, R.num("3"))), R.num("0"))) then
                        do local unused = R.call(_fn68, "effect operations do not support *args or **kwargs") end
                    end
                    local v_result = R.list()
                    if R.call(_fn76, v_ps, ":") then
                        v_result = R.call(_fn98, v_ps, "return")
                    end
                    do local unused = R.call(_fn80, v_ps) end
                    local v_op_node = R.list(v_op_name, R.get(v_parsed, R.num("0")), v_result)
                    do local unused = R.call(_fn47, v_op_node, v_op_tok) end
                    do local unused = R.call(P["push_back"], v_ops, v_op_node) end
                end
            end
            do local unused = R.call(_fn79, v_ps, "dedent") end
            do return R.list("effect", v_name, v_ops) end
            do return R.None end
        end
    end
    error("no matching clause for parse_effect")
end)
    _mod1["parse_effect"] = _fn112
_fn113 = R.fn("parse_handle", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            if R.bin("!=", R.call(_fn72, v_ps), "name") then
                do local unused = R.call(_fn68, "expected effect name after handle") end
                do return R.list("error") end
            end
            local v_first_name = R.call(_fn71, v_ps)
            do local unused = R.call(_fn75, v_ps) end
            if R.bin("==", R.call(_fn71, v_ps), "do") then
                do local unused = R.call(_fn78, v_ps, "do") end
                do local unused = R.call(_fn78, v_ps, ":") end
                local v_body = R.list()
                if R.bin("==", R.call(_fn72, v_ps), "nl") then
                    v_body = R.call(_fn88, v_ps)
                    R.set(v_ps, R.num("2"), true)
                else
                    local v_e = R.call(_fn117, v_ps)
                    v_body = R.list(R.list("expr", v_e))
                end
                do return R.list("handle_named", v_first_name, v_body) end
            end
            local v_effects = R.list(v_first_name)
            while R.call(_fn76, v_ps, ",") do
                if R.bin("!=", R.call(_fn72, v_ps), "name") then
                    do local unused = R.call(_fn68, "expected effect name after handle") end
                    do break end
                end
                local v_eff = R.call(_fn71, v_ps)
                if R.call(_fn95, v_effects, v_eff) then
                    do local unused = R.call(_fn68, R.bin("+", R.bin("+", "duplicate effect \"", v_eff), "\" in handle")) end
                else
                    do local unused = R.call(P["push_back"], v_effects, v_eff) end
                end
                do local unused = R.call(_fn75, v_ps) end
            end
            do local unused = R.call(_fn78, v_ps, ":") end
            do local unused = R.call(_fn79, v_ps, "nl") end
            do local unused = R.call(_fn79, v_ps, "indent") end
            local v_clauses = R.list()
            while (((not v_priv_failed) and R.bin("!=", R.call(_fn72, v_ps), "dedent")) and R.bin("!=", R.call(_fn72, v_ps), "eof")) do
                if (R.bin("==", R.call(_fn72, v_ps), "nl") or R.bin("==", R.call(_fn72, v_ps), "doc")) then
                    do local unused = R.call(_fn75, v_ps) end
                else
                    if R.bin("!=", R.call(_fn72, v_ps), "name") then
                        do local unused = R.call(_fn68, "expected operation name in handler") end
                        do break end
                    end
                    local v_op_tok = R.call(_fn70, v_ps)
                    local v_first_name = R.call(_fn71, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    local v_op_effect = ""
                    local v_op_name = v_first_name
                    if R.call(_fn76, v_ps, ".") then
                        v_op_effect = v_first_name
                        if R.bin("!=", R.call(_fn72, v_ps), "name") then
                            do local unused = R.call(_fn68, "expected operation name after effect prefix") end
                            do break end
                        end
                        v_op_name = R.call(_fn71, v_ps)
                        do local unused = R.call(_fn75, v_ps) end
                    end
                    if (R.bin(">", R.call(P["len"], v_effects), R.num("1")) and R.bin("==", v_op_effect, "")) then
                        do local unused = R.call(_fn68, "multi-effect handler clauses must name their effect, e.g. Effect.op(...)") end
                        do break end
                    end
                    if ((R.bin("==", R.call(P["len"], v_effects), R.num("1")) and R.bin("!=", v_op_effect, "")) and R.bin("!=", v_op_effect, R.get(v_effects, R.num("0")))) then
                        do local unused = R.call(_fn68, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "handler clause effect \"", v_op_effect), "\" does not match handled effect \""), R.get(v_effects, R.num("0"))), "\"")) end
                        do break end
                    end
                    if R.bin("!=", R.call(_fn71, v_ps), "(") then
                        do local unused = R.call(_fn68, "expected ( after handler operation") end
                        do break end
                    end
                    local v_parsed = R.call(_fn99, v_ps, ")")
                    for _item in R.iter(R.get(v_parsed, R.num("1"))) do
                        local v_d = _item
                        if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                            do local unused = R.call(_fn68, "handler clauses do not support default arguments") end
                        end
                    end
                    if (R.bin(">", R.call(P["len"], R.get(v_parsed, R.num("2"))), R.num("0")) or R.bin(">", R.call(P["len"], R.get(v_parsed, R.num("3"))), R.num("0"))) then
                        do local unused = R.call(_fn68, "handler clauses do not support *args or **kwargs") end
                    end
                    local v_params = R.get(v_parsed, R.num("0"))
                    local v_guard = R.list()
                    if R.call(_fn76, v_ps, "when") then
                        v_guard = R.list(R.call(_fn117, v_ps))
                    end
                    do local unused = R.call(_fn78, v_ps, "=>") end
                    local v_body = R.list()
                    if R.bin("==", R.call(_fn72, v_ps), "nl") then
                        v_body = R.call(_fn88, v_ps)
                    else
                        local v_e = R.call(_fn117, v_ps)
                        do local unused = R.call(_fn80, v_ps) end
                        v_body = R.list(R.list("expr", v_e))
                    end
                    local v_clause_node = R.list(v_op_name, v_params, v_guard, v_body, v_op_effect)
                    do local unused = R.call(_fn47, v_clause_node, v_op_tok) end
                    do local unused = R.call(P["push_back"], v_clauses, v_clause_node) end
                end
            end
            do local unused = R.call(_fn79, v_ps, "dedent") end
            if R.bin("==", R.call(P["len"], v_clauses), R.num("0")) then
                do local unused = R.call(_fn68, "effect handler needs at least one operation clause") end
            end
            do local unused = R.call(_fn78, v_ps, "do") end
            do local unused = R.call(_fn78, v_ps, ":") end
            local v_body = R.list()
            if R.bin("==", R.call(_fn72, v_ps), "nl") then
                v_body = R.call(_fn88, v_ps)
                R.set(v_ps, R.num("2"), true)
            else
                local v_e = R.call(_fn117, v_ps)
                v_body = R.list(R.list("expr", v_e))
            end
            if R.bin(">", R.call(P["len"], v_effects), R.num("1")) then
                do return R.list("handle_multi", v_effects, v_clauses, v_body) end
            end
            do return R.list("handle", R.get(v_effects, R.num("0")), v_clauses, v_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_handle")
end)
    _mod1["parse_handle"] = _fn113
_fn114 = R.fn("parse_handler_decl", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            if R.bin("!=", R.call(_fn72, v_ps), "name") then
                do local unused = R.call(_fn68, "expected handler name") end
                do return R.list("error") end
            end
            local v_name = R.call(_fn71, v_ps)
            if ((R.bin("==", R.call(P["len"], v_name), R.num("0")) or R.bin("<", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("65"))) or R.bin(">", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("90"))) then
                if (not (R.bin(">", R.call(P["len"], v_name), R.num("1")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("36")))) then
                    do local unused = R.call(_fn68, R.bin("+", R.bin("+", "expected uppercase handler name, got \"", v_name), "\"")) end
                end
            end
            do local unused = R.call(_fn75, v_ps) end
            do local unused = R.call(_fn78, v_ps, ":") end
            do local unused = R.call(_fn79, v_ps, "nl") end
            do local unused = R.call(_fn79, v_ps, "indent") end
            local v_clauses = R.list()
            while (((not v_priv_failed) and R.bin("!=", R.call(_fn72, v_ps), "dedent")) and R.bin("!=", R.call(_fn72, v_ps), "eof")) do
                if (R.bin("==", R.call(_fn72, v_ps), "nl") or R.bin("==", R.call(_fn72, v_ps), "doc")) then
                    do local unused = R.call(_fn75, v_ps) end
                else
                    if R.bin("!=", R.call(_fn72, v_ps), "name") then
                        do local unused = R.call(_fn68, "expected operation name in handler") end
                        do break end
                    end
                    local v_op_tok = R.call(_fn70, v_ps)
                    local v_eff_name = R.call(_fn71, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    if (not R.call(_fn76, v_ps, ".")) then
                        do local unused = R.call(_fn68, "handler clauses must name their effect, e.g. Effect.op(...)") end
                        do break end
                    end
                    if R.bin("!=", R.call(_fn72, v_ps), "name") then
                        do local unused = R.call(_fn68, "expected operation name after effect prefix") end
                        do break end
                    end
                    local v_op_name = R.call(_fn71, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    if R.bin("!=", R.call(_fn71, v_ps), "(") then
                        do local unused = R.call(_fn68, "expected ( after handler operation") end
                        do break end
                    end
                    local v_parsed = R.call(_fn99, v_ps, ")")
                    for _item in R.iter(R.get(v_parsed, R.num("1"))) do
                        local v_d = _item
                        if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                            do local unused = R.call(_fn68, "handler clauses do not support default arguments") end
                        end
                    end
                    if (R.bin(">", R.call(P["len"], R.get(v_parsed, R.num("2"))), R.num("0")) or R.bin(">", R.call(P["len"], R.get(v_parsed, R.num("3"))), R.num("0"))) then
                        do local unused = R.call(_fn68, "handler clauses do not support *args or **kwargs") end
                    end
                    local v_params = R.get(v_parsed, R.num("0"))
                    local v_guard = R.list()
                    if R.call(_fn76, v_ps, "when") then
                        v_guard = R.list(R.call(_fn117, v_ps))
                    end
                    do local unused = R.call(_fn78, v_ps, "=>") end
                    local v_body = R.list()
                    if R.bin("==", R.call(_fn72, v_ps), "nl") then
                        v_body = R.call(_fn88, v_ps)
                    else
                        local v_e = R.call(_fn117, v_ps)
                        do local unused = R.call(_fn80, v_ps) end
                        v_body = R.list(R.list("expr", v_e))
                    end
                    local v_clause_node = R.list(v_op_name, v_params, v_guard, v_body, v_eff_name)
                    do local unused = R.call(_fn47, v_clause_node, v_op_tok) end
                    do local unused = R.call(P["push_back"], v_clauses, v_clause_node) end
                end
            end
            do local unused = R.call(_fn79, v_ps, "dedent") end
            if R.bin("==", R.call(P["len"], v_clauses), R.num("0")) then
                do local unused = R.call(_fn68, "handler needs at least one operation clause") end
            end
            do return R.list("handler", v_name, v_clauses) end
            do return R.None end
        end
    end
    error("no matching clause for parse_handler_decl")
end)
    _mod1["parse_handler_decl"] = _fn114
_fn115 = R.fn("parse_actor", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            do local unused = R.call(_fn75, v_ps) end
            if R.bin("!=", R.call(_fn72, v_ps), "name") then
                do local unused = R.call(_fn68, "expected actor name") end
                do return R.list("error") end
            end
            local v_name = R.call(_fn71, v_ps)
            if ((R.bin("==", R.call(P["len"], v_name), R.num("0")) or R.bin("<", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("65"))) or R.bin(">", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1")), R.num("90"))) then
                do local unused = R.call(_fn68, R.bin("+", "expected uppercase actor name, got ", v_name)) end
            end
            do local unused = R.call(_fn75, v_ps) end
            local v_params = R.list()
            if R.bin("==", R.call(_fn71, v_ps), "(") then
                local v_parsed = R.call(_fn99, v_ps, ")")
                v_params = R.get(v_parsed, R.num("0"))
                for _item in R.iter(R.get(v_parsed, R.num("1"))) do
                    local v_d = _item
                    if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                        do local unused = R.call(_fn68, "actor parameters do not support default values") end
                    end
                end
                if (R.bin(">", R.call(P["len"], R.get(v_parsed, R.num("2"))), R.num("0")) or R.bin(">", R.call(P["len"], R.get(v_parsed, R.num("3"))), R.num("0"))) then
                    do local unused = R.call(_fn68, "actor parameters do not support *args or **kwargs") end
                end
            end
            do local unused = R.call(_fn78, v_ps, ":") end
            do local unused = R.call(_fn79, v_ps, "nl") end
            do local unused = R.call(_fn79, v_ps, "indent") end
            local v_states = R.list()
            local v_handlers = R.list()
            local v_seen_handler = false
            local v_seen_states = R.list()
            while (((not v_priv_failed) and R.bin("!=", R.call(_fn72, v_ps), "dedent")) and R.bin("!=", R.call(_fn72, v_ps), "eof")) do
                if (R.bin("==", R.call(_fn72, v_ps), "nl") or R.bin("==", R.call(_fn72, v_ps), "doc")) then
                    do local unused = R.call(_fn75, v_ps) end
                elseif R.bin("==", R.call(_fn71, v_ps), "state") then
                    if v_seen_handler then
                        do local unused = R.call(_fn68, "actor state fields must be declared before on handlers") end
                        do break end
                    end
                    local v_state_tok = R.call(_fn70, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    if R.bin("!=", R.call(_fn72, v_ps), "name") then
                        do local unused = R.call(_fn68, "expected state name") end
                        do break end
                    end
                    local v_sname = R.call(_fn71, v_ps)
                    if R.call(_fn95, v_seen_states, v_sname) then
                        do local unused = R.call(_fn68, R.bin("+", R.bin("+", "duplicate actor state \"", v_sname), "\"")) end
                    else
                        do local unused = R.call(P["push_back"], v_seen_states, v_sname) end
                    end
                    do local unused = R.call(_fn75, v_ps) end
                    local v_typ = R.list()
                    if R.call(_fn76, v_ps, ":") then
                        v_typ = R.call(_fn98, v_ps, "decl")
                    end
                    if ((not R.call(_fn76, v_ps, "=")) and (not R.call(_fn76, v_ps, ":="))) then
                        do local unused = R.call(_fn78, v_ps, "=") end
                    end
                    local v_val = R.call(_fn117, v_ps)
                    do local unused = R.call(_fn80, v_ps) end
                    local v_state_node = R.list(v_sname, v_typ, v_val)
                    do local unused = R.call(_fn47, v_state_node, v_state_tok) end
                    do local unused = R.call(P["push_back"], v_states, v_state_node) end
                elseif R.bin("==", R.call(_fn71, v_ps), "on") then
                    v_seen_handler = true
                    local v_on_tok = R.call(_fn70, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    local v_pat = R.call(_fn92, v_ps)
                    local v_guard = R.list()
                    if R.call(_fn76, v_ps, "when") then
                        v_guard = R.list(R.call(_fn117, v_ps))
                    end
                    do local unused = R.call(_fn78, v_ps, ":") end
                    local v_body = R.call(_fn88, v_ps)
                    local v_handler_node = R.list(v_pat, v_guard, v_body)
                    do local unused = R.call(_fn47, v_handler_node, v_on_tok) end
                    do local unused = R.call(P["push_back"], v_handlers, v_handler_node) end
                else
                    do local unused = R.call(_fn68, R.bin("+", "expected state or on in actor body, got ", R.call(_fn77, v_ps))) end
                    do break end
                end
            end
            do local unused = R.call(_fn79, v_ps, "dedent") end
            do return R.list("actor", v_name, v_params, v_states, v_handlers) end
            do return R.None end
        end
    end
    error("no matching clause for parse_actor")
end)
    _mod1["parse_actor"] = _fn115
_fn116 = R.fn("parse_statement", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(_fn70, v_ps)
            local v_node = R.call(_fn120, v_ps)
            do local unused = R.call(_fn47, v_node, v_t) end
            do return v_node end
            do return R.None end
        end
    end
    error("no matching clause for parse_statement")
end)
    _mod1["parse_statement"] = _fn116
_fn117 = R.fn("parse_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(_fn70, v_ps)
            local v_node = R.call(_fn121, v_ps)
            do local unused = R.call(_fn47, v_node, v_t) end
            do return v_node end
            do return R.None end
        end
    end
    error("no matching clause for parse_expr")
end)
    _mod1["parse_expr"] = _fn117
_fn118 = R.fn("parse_primary", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(_fn70, v_ps)
            local v_node = R.call(_fn131, v_ps)
            do local unused = R.call(_fn47, v_node, v_t) end
            do return v_node end
            do return R.None end
        end
    end
    error("no matching clause for parse_primary")
end)
    _mod1["parse_primary"] = _fn118
_fn119 = R.fn("parse_pattern", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(_fn70, v_ps)
            local v_node = R.call(_fn97, v_ps)
            do local unused = R.call(_fn47, v_node, v_t) end
            do return v_node end
            do return R.None end
        end
    end
    error("no matching clause for parse_pattern")
end)
    _mod1["parse_pattern"] = _fn119
_fn120 = R.fn("parse_statement_inner", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("error") end
            end
            local v_t = R.call(_fn70, v_ps)
            local v_text = R.get(v_t, R.num("1"))
            local v_doc = R.call(_fn82, v_ps)
            local v_decorators = R.list()
            if ((R.bin("==", R.get(v_t, R.num("0")), "atom") and R.bin(">", R.call(P["len"], v_text), R.num("1"))) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("1"), R.num("1")), "@")) then
                while ((R.bin("==", R.call(_fn72, v_ps), "atom") and R.bin(">", R.call(P["len"], R.call(_fn71, v_ps)), R.num("1"))) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, R.call(_fn71, v_ps), R.num("1"), R.num("1")), "@")) do
                    do local unused = R.call(P["push_back"], v_decorators, R.call(_fn109, v_ps)) end
                    if R.call(_fn76, v_ps, ";") then
                        do local unused = R.None end
                    end
                    while R.bin("==", R.call(_fn72, v_ps), "nl") do
                        do local unused = R.call(_fn75, v_ps) end
                    end
                end
                if (R.bin("==", R.call(_fn71, v_ps), "fun") or R.bin("==", R.call(_fn71, v_ps), "op")) then
                    do return R.call(_fn102, v_ps, v_decorators, v_doc) end
                end
                if (R.bin("==", R.call(_fn72, v_ps), "name") and R.bin("==", R.call(_fn73, v_ps), ":=")) then
                    local v_name = R.call(_fn71, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(_fn75, v_ps) end
                    local v_val = R.call(_fn117, v_ps)
                    do local unused = R.call(_fn80, v_ps) end
                    do return R.list("decl", v_name, R.list("decorate", v_decorators, v_val)) end
                end
                do local unused = R.call(_fn68, "expected function or declaration after decorator") end
            end
            if ((R.bin("==", v_text, "end") or R.bin("==", v_text, "try")) or R.bin("==", v_text, "catch")) then
                do local unused = R.call(_fn67, R.bin("+", R.bin("+", "unsupported keyword \"", v_text), "\""), "unsupported-keyword") end
                do return R.list("error") end
            end
            if R.bin("==", v_text, "use") then
                do return R.call(_fn104, v_ps) end
            end
            if R.bin("==", v_text, "typedef") then
                do return R.call(_fn103, v_ps) end
            end
            if (R.bin("==", v_text, "actor") and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("1")), R.num("0")), "name")) then
                do return R.call(_fn115, v_ps) end
            end
            if (R.bin("==", v_text, "effect") and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("1")), R.num("0")), "name")) then
                do return R.call(_fn112, v_ps) end
            end
            if (R.bin("==", v_text, "handler") and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("1")), R.num("0")), "name")) then
                do return R.call(_fn114, v_ps) end
            end
            if (R.bin("==", v_text, "select") and R.bin("==", R.call(_fn73, v_ps), ":")) then
                do local unused = R.call(_fn68, "`select` channel syntax was removed; use actors and message patterns") end
                do return R.list("error") end
            end
            if R.bin("==", v_text, "mod") then
                do return R.call(_fn105, v_ps) end
            end
            if (R.bin("==", v_text, "fun") or R.bin("==", v_text, "op")) then
                do return R.call(_fn102, v_ps, v_decorators, v_doc) end
            end
            if R.bin("==", v_text, "yield") then
                do local unused = R.call(_fn75, v_ps) end
                if R.bin("==", R.call(_fn72, v_ps), "nl") then
                    do local unused = R.call(_fn79, v_ps, "nl") end
                    do return R.list("yield", R.list("none")) end
                end
                local v_e = R.call(_fn117, v_ps)
                do local unused = R.call(_fn80, v_ps) end
                do return R.list("yield", v_e) end
            end
            if (((R.bin("==", v_text, "go") and R.bin("!=", R.call(_fn73, v_ps), ":=")) and R.bin("!=", R.call(_fn73, v_ps), "=")) and R.bin("!=", R.call(_fn73, v_ps), ":")) then
                do local unused = R.call(_fn68, "`go` goroutine syntax was removed; use actors and spawn") end
                do return R.list("error") end
            end
            if ((R.bin("==", v_text, "loop") and R.bin("==", R.call(_fn73, v_ps), ":")) and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("2")), R.num("0")), "nl")) then
                do return R.call(_fn91, v_ps) end
            end
            if (((R.bin("==", v_text, "block") and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("1")), R.num("0")), "name")) and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("2")), R.num("1")), ":")) and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("3")), R.num("0")), "nl")) then
                local v_label = R.get(R.call(_fn74, v_ps, R.num("1")), R.num("1"))
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                if R.bin("<", R.call(P["len"], v_ps), R.num("4")) then
                    do local unused = R.call(P["push_back"], v_ps, R.list()) end
                end
                do local unused = R.call(P["push_back"], R.get(v_ps, R.num("3")), v_label) end
                local v_body = R.call(_fn88, v_ps)
                do local unused = R.call(P["remove"], R.get(v_ps, R.num("3")), R.bin("-", R.call(P["len"], R.get(v_ps, R.num("3"))), R.num("1"))) end
                do return R.list("labeled", v_label, v_body) end
            end
            if ((R.bin("==", R.get(v_t, R.num("0")), "name") and R.bin("==", R.call(_fn73, v_ps), ":")) and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("2")), R.num("0")), "nl")) then
                local v_label = v_text
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                if R.bin("<", R.call(P["len"], v_ps), R.num("4")) then
                    do local unused = R.call(P["push_back"], v_ps, R.list()) end
                end
                do local unused = R.call(P["push_back"], R.get(v_ps, R.num("3")), v_label) end
                local v_body = R.call(_fn88, v_ps)
                do local unused = R.call(P["remove"], R.get(v_ps, R.num("3")), R.bin("-", R.call(P["len"], R.get(v_ps, R.num("3"))), R.num("1"))) end
                do return R.list("labeled", v_label, v_body) end
            end
            if R.bin("==", v_text, "if") then
                do return R.call(_fn89, v_ps) end
            end
            if R.bin("==", v_text, "while") then
                do return R.call(_fn90, v_ps) end
            end
            if (R.bin("==", v_text, "for") or R.bin("==", v_text, "efor")) then
                do return R.call(_fn93, v_ps, v_text) end
            end
            if R.bin("==", v_text, "return") then
                do local unused = R.call(_fn75, v_ps) end
                if R.bin("==", R.call(_fn72, v_ps), "nl") then
                    do local unused = R.call(_fn79, v_ps, "nl") end
                    do return R.list("return", R.list("none")) end
                end
                local v_e = R.call(_fn117, v_ps)
                do local unused = R.call(_fn80, v_ps) end
                do return R.list("return", v_e) end
            end
            if R.bin("==", v_text, "break") then
                do local unused = R.call(_fn75, v_ps) end
                if R.bin("==", R.call(_fn72, v_ps), "nl") then
                    do local unused = R.call(_fn79, v_ps, "nl") end
                    do return R.list("break") end
                end
                local v_nxt = R.call(_fn70, v_ps)
                if ((R.bin("==", R.get(v_nxt, R.num("0")), "name") and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("1")), R.num("0")), "nl")) and R.call(_fn106, v_ps, R.get(v_nxt, R.num("1")))) then
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(_fn80, v_ps) end
                    do return R.list("break_label", R.get(v_nxt, R.num("1"))) end
                end
                local v_e = R.call(_fn117, v_ps)
                do local unused = R.call(_fn80, v_ps) end
                do return R.list("break_value", v_e) end
            end
            if (R.bin("==", R.get(v_t, R.num("0")), "name") and R.bin("==", R.call(_fn73, v_ps), ":=")) then
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                local v_e = R.call(_fn117, v_ps)
                do local unused = R.call(_fn80, v_ps) end
                do return R.list("decl", v_text, v_e) end
            end
            if R.call(_fn110, v_ps) then
                local v_ch = R.call(_fn117, v_ps)
                do local unused = R.call(_fn78, v_ps, "<-") end
                local v_val = R.call(_fn117, v_ps)
                do local unused = R.call(_fn80, v_ps) end
                do return R.list("send", v_ch, v_val) end
            end
            if (R.bin("==", R.get(v_t, R.num("0")), "name") and R.bin("==", R.call(_fn73, v_ps), ":")) then
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                local v_toks = R.call(_fn98, v_ps, "decl")
                if R.bin("==", R.call(P["len"], v_toks), R.num("0")) then
                    do local unused = R.call(_fn68, "empty type annotation") end
                end
                if ((not R.call(_fn76, v_ps, "=")) and (not R.call(_fn76, v_ps, ":="))) then
                    do local unused = R.call(_fn68, "expected = after type annotation") end
                end
                local v_e = R.call(_fn117, v_ps)
                if ((R.bin(">", R.call(P["len"], v_toks), R.num("0")) and R.bin("==", R.get(v_e, R.num("0")), "maplit")) and R.bin("==", R.get(v_e, R.num("1")), "")) then
                    R.set(v_e, R.num("1"), R.get(v_toks, R.num("0")))
                end
                do local unused = R.call(_fn80, v_ps) end
                do return R.list("decl_typed", v_text, v_toks, v_e) end
            end
            if R.call(_fn107, v_ps, ":=") then
                local v_pat = R.call(_fn92, v_ps)
                do local unused = R.call(_fn78, v_ps, ":=") end
                local v_e = R.call(_fn117, v_ps)
                do local unused = R.call(_fn80, v_ps) end
                do return R.list("destructure", v_pat, v_e) end
            end
            local v_e = R.call(_fn117, v_ps)
            if R.bin("==", R.call(_fn71, v_ps), "=") then
                do local unused = R.call(_fn75, v_ps) end
                local v_val = R.call(_fn117, v_ps)
                do local unused = R.call(_fn80, v_ps) end
                do return R.list("assign", v_e, v_val) end
            end
            do local unused = R.call(_fn80, v_ps) end
            do return R.list("expr", v_e) end
            do return R.None end
        end
    end
    error("no matching clause for parse_statement_inner")
end)
    _mod1["parse_statement_inner"] = _fn120
_fn121 = R.fn("parse_expr_inner", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("none") end
            end
            do return R.call(_fn122, v_ps, R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for parse_expr_inner")
end)
    _mod1["parse_expr_inner"] = _fn121
_fn122 = R.fn("parse_binary", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "minp"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_minp = R.patternArg(A,K,1, "minp")
            local v_left = R.call(_fn123, v_ps)
            while true do
                if v_priv_failed then
                    do break end
                end
                local v_oper = R.call(_fn71, v_ps)
                local v_p = R.call(_fn85, v_oper)
                if (R.bin("==", v_p, R.num("0")) or R.bin("<", v_p, v_minp)) then
                    do break end
                end
                do local unused = R.call(_fn75, v_ps) end
                local v_right = R.call(_fn122, v_ps, R.bin("+", v_p, R.num("1")))
                v_left = R.list("binary", v_oper, v_left, v_right)
            end
            do return v_left end
            do return R.None end
        end
    end
    error("no matching clause for parse_binary")
end)
    _mod1["parse_binary"] = _fn122
_fn123 = R.fn("parse_unary", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_t = R.call(_fn71, v_ps)
            if ((R.bin("==", v_t, "-") or R.bin("==", v_t, "not")) or R.bin("==", v_t, "!")) then
                do local unused = R.call(_fn75, v_ps) end
                do return R.list("unary", v_t, R.call(_fn123, v_ps)) end
            end
            if R.bin("==", v_t, "<-") then
                do local unused = R.call(_fn68, "channel receive syntax `<-ch` was removed; use actor ask or message handlers") end
                do return R.list("none") end
            end
            do return R.call(_fn124, v_ps) end
            do return R.None end
        end
    end
    error("no matching clause for parse_unary")
end)
    _mod1["parse_unary"] = _fn123
_fn124 = R.fn("parse_postfix", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_e = R.call(_fn118, v_ps)
            while true do
                if v_priv_failed then
                    do break end
                end
                if R.bin("==", R.call(_fn71, v_ps), "(") then
                    do local unused = R.call(_fn75, v_ps) end
                    local v_args = R.call(_fn108, v_ps)
                    v_e = R.list("call", v_e, v_args)
                elseif R.bin("==", R.call(_fn71, v_ps), ".") then
                    do local unused = R.call(_fn75, v_ps) end
                    local v_name = R.call(_fn71, v_ps)
                    do local unused = R.call(_fn75, v_ps) end
                    v_e = R.list("field", v_e, v_name)
                elseif R.bin("==", R.call(_fn71, v_ps), "[") then
                    do local unused = R.call(_fn75, v_ps) end
                    local v_key = R.call(_fn117, v_ps)
                    do local unused = R.call(_fn78, v_ps, "]") end
                    v_e = R.list("index", v_e, v_key)
                elseif R.bin("==", R.call(_fn71, v_ps), "?") then
                    do local unused = R.call(_fn75, v_ps) end
                    v_e = R.list("propagate", v_e)
                else
                    do break end
                end
            end
            do return v_e end
            do return R.None end
        end
    end
    error("no matching clause for parse_postfix")
end)
    _mod1["parse_postfix"] = _fn124
_fn125 = R.fn("parse_map_entries", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "map_keys", "vals"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_map_keys = R.patternArg(A,K,1, "map_keys")
            local v_vals = R.patternArg(A,K,2, "vals")
            while ((not v_priv_failed) and (not R.call(_fn76, v_ps, "}"))) do
                local v_t = R.call(_fn70, v_ps)
                local v_kind = R.get(v_t, R.num("0"))
                local v_text = R.get(v_t, R.num("1"))
                if R.bin("==", v_kind, "atom") then
                    do local unused = R.call(_fn75, v_ps) end
                    local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text))
                    do local unused = R.call(P["push_back"], v_map_keys, R.list("atom", v_name)) end
                    if R.call(_fn76, v_ps, ":") then
                        do local unused = R.call(P["push_back"], v_vals, R.call(_fn117, v_ps)) end
                    else
                        do local unused = R.call(P["push_back"], v_vals, R.list("var", v_name)) end
                    end
                elseif R.bin("==", v_kind, "str") then
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(P["push_back"], v_map_keys, R.list("str", v_text)) end
                    do local unused = R.call(_fn78, v_ps, ":") end
                    do local unused = R.call(P["push_back"], v_vals, R.call(_fn117, v_ps)) end
                elseif R.bin("==", v_text, "[") then
                    do local unused = R.call(_fn75, v_ps) end
                    local v_k = R.call(_fn117, v_ps)
                    do local unused = R.call(_fn78, v_ps, "]") end
                    do local unused = R.call(_fn78, v_ps, ":") end
                    do local unused = R.call(P["push_back"], v_map_keys, v_k) end
                    do local unused = R.call(P["push_back"], v_vals, R.call(_fn117, v_ps)) end
                elseif R.bin("==", v_kind, "name") then
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(P["push_back"], v_map_keys, R.list("atom", v_text)) end
                    do local unused = R.call(_fn78, v_ps, ":") end
                    do local unused = R.call(P["push_back"], v_vals, R.call(_fn117, v_ps)) end
                else
                    do local unused = R.call(_fn68, R.bin("+", "bad map key ", v_text)) end
                    do break end
                end
                if (not R.call(_fn76, v_ps, ",")) then
                    do local unused = R.call(_fn78, v_ps, "}") end
                    do break end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for parse_map_entries")
end)
    _mod1["parse_map_entries"] = _fn125
_fn126 = R.fn("parse_branch_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if R.bin("==", R.call(_fn72, v_ps), "nl") then
                do return R.list(R.call(_fn88, v_ps), true) end
            end
            local v_e = R.call(_fn117, v_ps)
            do return R.list(R.list(R.list("expr", v_e)), false) end
            do return R.None end
        end
    end
    error("no matching clause for parse_branch_body")
end)
    _mod1["parse_branch_body"] = _fn126
_fn127 = R.fn("parse_if_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(_fn75, v_ps) end
            local v_branches = R.list()
            local v_cond = R.call(_fn117, v_ps)
            do local unused = R.call(_fn78, v_ps, ":") end
            local v_br = R.call(_fn126, v_ps)
            do local unused = R.call(P["push_back"], v_branches, R.list(v_cond, R.get(v_br, R.num("0")))) end
            local v_last_block = R.get(v_br, R.num("1"))
            while R.bin("==", R.call(_fn71, v_ps), "elif") do
                do local unused = R.call(_fn75, v_ps) end
                local v_c = R.call(_fn117, v_ps)
                do local unused = R.call(_fn78, v_ps, ":") end
                local v_b = R.call(_fn126, v_ps)
                do local unused = R.call(P["push_back"], v_branches, R.list(v_c, R.get(v_b, R.num("0")))) end
                v_last_block = R.get(v_b, R.num("1"))
            end
            local v_else_body = R.list()
            if R.bin("==", R.call(_fn71, v_ps), "else") then
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn78, v_ps, ":") end
                local v_b = R.call(_fn126, v_ps)
                v_else_body = R.get(v_b, R.num("0"))
                v_last_block = R.get(v_b, R.num("1"))
            end
            if v_last_block then
                R.set(v_ps, R.num("2"), true)
            end
            do return R.list("ifexpr", v_branches, v_else_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_if_expr")
end)
    _mod1["parse_if_expr"] = _fn127
_fn128 = R.fn("parse_match_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            do local unused = R.call(_fn75, v_ps) end
            local v_subjects = R.list(R.call(_fn117, v_ps))
            while R.call(_fn76, v_ps, ",") do
                do local unused = R.call(P["push_back"], v_subjects, R.call(_fn117, v_ps)) end
            end
            do local unused = R.call(_fn78, v_ps, ":") end
            do local unused = R.call(_fn79, v_ps, "nl") end
            do local unused = R.call(_fn79, v_ps, "indent") end
            local v_arms = R.list()
            while (((not v_priv_failed) and R.bin("!=", R.call(_fn72, v_ps), "dedent")) and R.bin("!=", R.call(_fn72, v_ps), "eof")) do
                if R.bin("==", R.call(_fn72, v_ps), "nl") then
                    do local unused = R.call(_fn75, v_ps) end
                else
                    local v_arm_tok = R.call(_fn70, v_ps)
                    local v_pat = R.call(_fn92, v_ps)
                    local v_guard = R.list()
                    if R.call(_fn76, v_ps, "when") then
                        v_guard = R.list(R.call(_fn117, v_ps))
                    end
                    do local unused = R.call(_fn78, v_ps, "=>") end
                    local v_body = R.list()
                    if R.bin("==", R.call(_fn72, v_ps), "nl") then
                        v_body = R.call(_fn88, v_ps)
                    elseif (R.bin("==", R.call(_fn71, v_ps), "_") and (R.bin("==", R.call(_fn73, v_ps), "") or R.bin("==", R.call(_fn73, v_ps), "\n"))) then
                        do local unused = R.call(_fn75, v_ps) end
                        do local unused = R.call(_fn79, v_ps, "nl") end
                    else
                        local v_e = R.call(_fn117, v_ps)
                        v_body = R.list(R.list("expr", v_e))
                        do local unused = R.call(_fn80, v_ps) end
                    end
                    local v_arm = R.list(v_pat, v_guard, v_body)
                    do local unused = R.call(_fn47, v_arm, v_arm_tok) end
                    do local unused = R.call(P["push_back"], v_arms, v_arm) end
                end
            end
            do local unused = R.call(_fn79, v_ps, "dedent") end
            R.set(v_ps, R.num("2"), true)
            do return R.list("matchexpr", v_subjects, v_arms) end
            do return R.None end
        end
    end
    error("no matching clause for parse_match_expr")
end)
    _mod1["parse_match_expr"] = _fn128
_fn129 = R.fn("parse_loop_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps", "kind"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_kind = R.patternArg(A,K,1, "kind")
            do local unused = R.call(_fn75, v_ps) end
            if R.bin("==", v_kind, "while") then
                local v_cond = R.call(_fn117, v_ps)
                do local unused = R.call(_fn78, v_ps, ":") end
                local v_body = R.call(_fn88, v_ps)
                R.set(v_ps, R.num("2"), true)
                do return R.list("loopexpr", "while", v_cond, R.list(), R.list(), v_body) end
            end
            if (R.bin("==", v_kind, "for") or R.bin("==", v_kind, "efor")) then
                local v_pat = R.call(_fn92, v_ps)
                do local unused = R.call(_fn78, v_ps, "in") end
                local v_iter = R.call(_fn117, v_ps)
                do local unused = R.call(_fn78, v_ps, ":") end
                local v_body = R.call(_fn88, v_ps)
                R.set(v_ps, R.num("2"), true)
                do return R.list("loopexpr", v_kind, R.list("none"), v_pat, v_iter, v_body) end
            end
            do local unused = R.call(_fn78, v_ps, ":") end
            local v_body = R.call(_fn88, v_ps)
            R.set(v_ps, R.num("2"), true)
            do return R.list("loopexpr", "loop", R.list("none"), R.list(), R.list(), v_body) end
            do return R.None end
        end
    end
    error("no matching clause for parse_loop_expr")
end)
    _mod1["parse_loop_expr"] = _fn129
_fn130 = R.fn("parse_closure_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            local v_body = R.list()
            if v_priv_failed then
                do return v_body end
            end
            if R.call(_fn76, v_ps, "}") then
                do return v_body end
            end
            while true do
                if v_priv_failed then
                    do break end
                end
                local v_t = R.call(_fn70, v_ps)
                local v_text = R.get(v_t, R.num("1"))
                local v_decorators = R.list()
                while ((R.bin("==", R.get(v_t, R.num("0")), "atom") and R.bin(">", R.call(P["len"], v_text), R.num("1"))) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("1"), R.num("1")), "@")) do
                    do local unused = R.call(P["push_back"], v_decorators, R.call(_fn109, v_ps)) end
                    if R.call(_fn76, v_ps, ";") then
                        do local unused = R.None end
                    end
                    v_t = R.call(_fn70, v_ps)
                    v_text = R.get(v_t, R.num("1"))
                end
                if R.bin(">", R.call(P["len"], v_decorators), R.num("0")) then
                    if (R.bin("==", R.get(v_t, R.num("0")), "name") and R.bin("==", R.call(_fn73, v_ps), ":=")) then
                        do local unused = R.call(_fn75, v_ps) end
                        do local unused = R.call(_fn75, v_ps) end
                        do local unused = R.call(P["push_back"], v_body, R.list("decl", v_text, R.list("decorate", v_decorators, R.call(_fn117, v_ps)))) end
                    else
                        do local unused = R.call(_fn68, "expected decorated declaration in closure") end
                    end
                elseif R.bin("==", R.get(v_t, R.num("0")), "doc") then
                    do local unused = R.call(_fn75, v_ps) end
                elseif R.bin("==", v_text, "return") then
                    do local unused = R.call(_fn75, v_ps) end
                    if (R.bin("==", R.call(_fn71, v_ps), "}") or R.bin("==", R.call(_fn71, v_ps), ";")) then
                        do local unused = R.call(P["push_back"], v_body, R.list("return", R.list("none"))) end
                    else
                        do local unused = R.call(P["push_back"], v_body, R.list("return", R.call(_fn117, v_ps))) end
                    end
                elseif R.bin("==", v_text, "break") then
                    do local unused = R.call(_fn75, v_ps) end
                    if (R.bin("==", R.call(_fn71, v_ps), "}") or R.bin("==", R.call(_fn71, v_ps), ";")) then
                        do local unused = R.call(P["push_back"], v_body, R.list("break")) end
                    else
                        do local unused = R.call(P["push_back"], v_body, R.list("break_value", R.call(_fn117, v_ps))) end
                    end
                elseif (R.bin("==", R.get(v_t, R.num("0")), "name") and R.bin("==", R.call(_fn73, v_ps), ":=")) then
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(_fn75, v_ps) end
                    do local unused = R.call(P["push_back"], v_body, R.list("decl", v_text, R.call(_fn117, v_ps))) end
                elseif R.call(_fn110, v_ps) then
                    local v_ch = R.call(_fn117, v_ps)
                    do local unused = R.call(_fn78, v_ps, "<-") end
                    local v_val = R.call(_fn117, v_ps)
                    do local unused = R.call(P["push_back"], v_body, R.list("send", v_ch, v_val)) end
                else
                    local v_e = R.call(_fn117, v_ps)
                    if R.bin("==", R.call(_fn71, v_ps), "=") then
                        do local unused = R.call(_fn75, v_ps) end
                        do local unused = R.call(P["push_back"], v_body, R.list("assign", v_e, R.call(_fn117, v_ps))) end
                    else
                        do local unused = R.call(P["push_back"], v_body, R.list("expr", v_e)) end
                    end
                end
                if R.call(_fn76, v_ps, "}") then
                    do break end
                end
                do local unused = R.call(_fn78, v_ps, ";") end
                if R.bin("==", R.call(_fn71, v_ps), "}") then
                    do local unused = R.call(_fn68, "trailing semicolon in closure") end
                    do break end
                end
                if R.call(_fn76, v_ps, "}") then
                    do break end
                end
            end
            do return v_body end
            do return R.None end
        end
    end
    error("no matching clause for parse_closure_body")
end)
    _mod1["parse_closure_body"] = _fn130
_fn131 = R.fn("parse_primary_inner", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ps"},false,false) then
            local v_ps = R.patternArg(A,K,0, "ps")
            if v_priv_failed then
                do return R.list("none") end
            end
            local v_t = R.call(_fn70, v_ps)
            local v_kind = R.get(v_t, R.num("0"))
            local v_text = R.get(v_t, R.num("1"))
            if (((R.bin("==", v_kind, "nl") or R.bin("==", v_kind, "eof")) or R.bin("==", v_kind, "indent")) or R.bin("==", v_kind, "dedent")) then
                do local unused = R.call(_fn68, R.bin("+", "unexpected token ", R.call(_fn77, v_ps))) end
                do return R.list("none") end
            end
            if ((R.bin("==", v_kind, "name") and R.bin("==", v_text, "spawn")) and R.bin("==", R.call(_fn73, v_ps), "(")) then
                do local unused = R.call(_fn68, "`spawn(fn)` task syntax was removed; use spawn Actor(...) for actors") end
                do return R.list("none") end
            end
            if (((R.bin("==", v_kind, "name") and R.bin("==", v_text, "spawn")) and R.bin("!=", R.call(_fn73, v_ps), "(")) and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("1")), R.num("0")), "name")) then
                do local unused = R.call(_fn75, v_ps) end
                local v_target = R.call(_fn124, v_ps)
                local v_reg = ""
                if R.call(_fn76, v_ps, "as") then
                    local v_tok = R.call(_fn70, v_ps)
                    if R.bin("!=", R.get(v_tok, R.num("0")), "atom") then
                        do local unused = R.call(_fn68, "expected @name after actor as") end
                    else
                        v_reg = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, R.get(v_tok, R.num("1")), R.num("2"), R.call(P["len"], R.get(v_tok, R.num("1"))))
                        do local unused = R.call(_fn75, v_ps) end
                    end
                end
                do return R.list("spawn", v_target, v_reg) end
            end
            if (R.bin("==", v_text, "handle") and R.bin("!=", R.call(_fn73, v_ps), "(")) then
                do return R.call(_fn113, v_ps) end
            end
            if R.bin("==", v_text, "if") then
                do return R.call(_fn127, v_ps) end
            end
            if R.bin("==", v_text, "match") then
                do return R.call(_fn128, v_ps) end
            end
            if (((R.bin("==", v_text, "loop") or R.bin("==", v_text, "while")) or R.bin("==", v_text, "for")) or R.bin("==", v_text, "efor")) then
                do return R.call(_fn129, v_ps, v_text) end
            end
            if R.bin("==", v_text, "{") then
                do local unused = R.call(_fn75, v_ps) end
                local v_map_keys = R.list()
                local v_vals = R.list()
                do local unused = R.call(_fn125, v_ps, v_map_keys, v_vals) end
                do return R.list("maplit", "", v_map_keys, v_vals) end
            end
            if ((R.bin("==", v_kind, "name") and R.bin("==", R.call(_fn73, v_ps), "%")) and R.bin("==", R.get(R.call(_fn74, v_ps, R.num("2")), R.num("1")), "{")) then
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                do local unused = R.call(_fn75, v_ps) end
                local v_map_keys = R.list()
                local v_vals = R.list()
                do local unused = R.call(_fn125, v_ps, v_map_keys, v_vals) end
                do return R.list("maplit", v_text, v_map_keys, v_vals) end
            end
            if R.bin("==", v_text, "(") then
                do local unused = R.call(_fn75, v_ps) end
                if R.call(_fn76, v_ps, ")") then
                    do return R.list("tuple", R.list()) end
                end
                local v_first = R.call(_fn117, v_ps)
                if R.call(_fn76, v_ps, ")") then
                    do return v_first end
                end
                do local unused = R.call(_fn78, v_ps, ",") end
                local v_items = R.list(v_first)
                while true do
                    if R.call(_fn76, v_ps, ")") then
                        do break end
                    end
                    do local unused = R.call(P["push_back"], v_items, R.call(_fn117, v_ps)) end
                    if R.call(_fn76, v_ps, ",") then
                        if R.call(_fn76, v_ps, ")") then
                            do break end
                        end
                    else
                        do local unused = R.call(_fn78, v_ps, ")") end
                        do break end
                    end
                end
                do return R.list("tuple", v_items) end
            end
            if R.bin("==", v_text, "[") then
                do local unused = R.call(_fn75, v_ps) end
                local v_items = R.list()
                if (not R.call(_fn76, v_ps, "]")) then
                    while true do
                        do local unused = R.call(P["push_back"], v_items, R.call(_fn117, v_ps)) end
                        if R.call(_fn76, v_ps, ",") then
                            if R.call(_fn76, v_ps, "]") then
                                do break end
                            end
                        else
                            do local unused = R.call(_fn78, v_ps, "]") end
                            do break end
                        end
                    end
                end
                do return R.list("list", v_items) end
            end
            if (R.bin("==", v_text, "|") or R.bin("==", v_text, "||")) then
                do local unused = R.call(_fn75, v_ps) end
                local v_params = R.list()
                local v_rest = R.list()
                local v_kw = R.list()
                if R.bin("==", v_text, "|") then
                    local v_parsed = R.call(_fn100, v_ps)
                    v_params = R.get(v_parsed, R.num("0"))
                    v_rest = R.get(v_parsed, R.num("1"))
                    v_kw = R.get(v_parsed, R.num("2"))
                end
                while R.bin("==", R.call(_fn72, v_ps), "nl") do
                    do local unused = R.call(_fn75, v_ps) end
                end
                do local unused = R.call(_fn78, v_ps, "{") end
                local v_body = R.call(_fn130, v_ps)
                do return R.list("closure", v_params, v_body, v_rest, v_kw) end
            end
            do local unused = R.call(_fn75, v_ps) end
            if R.bin("==", v_kind, "num") then
                do return R.list("num", v_text) end
            end
            if R.bin("==", v_kind, "str") then
                do return R.list("str", v_text) end
            end
            if (R.bin("==", v_text, "true") or R.bin("==", v_text, "false")) then
                do return R.list("bool", v_text) end
            end
            if R.bin("==", v_text, "None") then
                do return R.list("none") end
            end
            if R.bin("==", v_kind, "atom") then
                local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_text, R.num("2"), R.call(P["len"], v_text))
                if R.bin("==", R.call(_fn71, v_ps), "(") then
                    do local unused = R.call(_fn75, v_ps) end
                    local v_args = R.call(_fn108, v_ps)
                    do return R.list("tag", v_name, v_args) end
                end
                do return R.list("atom", v_name) end
            end
            if R.bin("==", v_kind, "name") then
                if R.bin("==", v_text, "nil") then
                    do local unused = R.call(_fn68, "use None instead of nil") end
                    do return R.list("none") end
                end
                do return R.list("var", v_text) end
            end
            do local unused = R.call(_fn68, R.bin("+", "unexpected token ", R.call(_fn77, v_ps))) end
            do return R.list("none") end
            do return R.None end
        end
    end
    error("no matching clause for parse_primary_inner")
end)
    _mod1["parse_primary_inner"] = _fn131
end
do
    _mod2 = {__module=true}
    local _fn132
    local _fn133
    local _fn134
    local _fn135
    local _fn136
    local _fn137
    local _fn138
    local _fn139
    local _fn140
    local _fn141
    local _fn142
    local _fn143
    local _fn144
    local v_priv_lex_file = ""
    local v_priv_lex_failed = false
_fn132 = R.fn("set_lex_file", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            v_priv_lex_file = v_name
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for set_lex_file")
end)
    _mod2["set_lex_file"] = _fn132
_fn133 = R.fn("is_letter", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (((R.bin(">=", v_c, R.num("65")) and R.bin("<=", v_c, R.num("90"))) or (R.bin(">=", v_c, R.num("97")) and R.bin("<=", v_c, R.num("122")))) or R.bin("==", v_c, R.num("95"))) end
            do return R.None end
        end
    end
    error("no matching clause for is_letter")
end)
    _mod2["is_letter"] = _fn133
_fn134 = R.fn("is_digit", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (R.bin(">=", v_c, R.num("48")) and R.bin("<=", v_c, R.num("57"))) end
            do return R.None end
        end
    end
    error("no matching clause for is_digit")
end)
    _mod2["is_digit"] = _fn134
_fn135 = R.fn("is_space", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (R.bin("==", v_c, R.num("32")) or R.bin("==", v_c, R.num("9"))) end
            do return R.None end
        end
    end
    error("no matching clause for is_space")
end)
    _mod2["is_space"] = _fn135
_fn136 = R.fn("is_newline", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (R.bin("==", v_c, R.num("10")) or R.bin("==", v_c, R.num("13"))) end
            do return R.None end
        end
    end
    error("no matching clause for is_newline")
end)
    _mod2["is_newline"] = _fn136
_fn137 = R.fn("newline_len", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "i", "n"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_i = R.patternArg(A,K,1, "i")
            local v_n = R.patternArg(A,K,2, "n")
            if (((R.bin("<=", v_i, v_n) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("13"))) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("10"))) then
                do return R.num("2") end
            end
            do return R.num("1") end
            do return R.None end
        end
    end
    error("no matching clause for newline_len")
end)
    _mod2["newline_len"] = _fn137
_fn138 = R.fn("lex_line_starts", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_starts = R.list(R.num("1"))
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_src)
            while R.bin("<=", v_i, v_n) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("10")) then
                    do local unused = R.call(P["push_back"], v_starts, R.bin("+", v_i, R.num("1"))) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_starts end
            do return R.None end
        end
    end
    error("no matching clause for lex_line_starts")
end)
    _mod2["lex_line_starts"] = _fn138
_fn139 = R.fn("lex_line_col", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st", "pos"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            local v_pos = R.patternArg(A,K,1, "pos")
            local v_starts = R.get(v_st, R.num("7"))
            local v_lo = R.num("0")
            local v_hi = R.bin("-", R.call(P["len"], v_starts), R.num("1"))
            while R.bin("<", v_lo, v_hi) do
                local v_mid = R.bin("/", R.bin("+", R.bin("+", v_lo, v_hi), R.num("1")), R.num("2"))
                v_mid = R.bin("-", v_mid, R.bin("%", v_mid, R.num("1")))
                if R.bin("<=", R.get(v_starts, v_mid), v_pos) then
                    v_lo = v_mid
                else
                    v_hi = R.bin("-", v_mid, R.num("1"))
                end
            end
            do return R.list(R.bin("+", v_lo, R.num("1")), R.bin("+", R.bin("-", v_pos, R.get(v_starts, v_lo)), R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for lex_line_col")
end)
    _mod2["lex_line_col"] = _fn139
_fn140 = R.fn("push_token", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st", "kind", "text", "pos"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            local v_kind = R.patternArg(A,K,1, "kind")
            local v_text = R.patternArg(A,K,2, "text")
            local v_pos = R.patternArg(A,K,3, "pos")
            local v_lc = R.call(_fn139, v_st, v_pos)
            do local unused = R.call(P["push_back"], R.get(v_st, R.num("5")), R.list(v_kind, v_text, R.get(v_lc, R.num("0")), R.get(v_lc, R.num("1")))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for push_token")
end)
    _mod2["push_token"] = _fn140
_fn141 = R.fn("lex_fail", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "pos", "msg"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_pos = R.patternArg(A,K,1, "pos")
            local v_msg = R.patternArg(A,K,2, "msg")
            local v_line = R.num("1")
            local v_col = R.num("1")
            local v_i = R.num("1")
            while (R.bin("<", v_i, v_pos) and R.bin("<=", v_i, R.call(P["len"], v_src))) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("10")) then
                    v_line = R.bin("+", v_line, R.num("1"))
                    v_col = R.num("1")
                else
                    v_col = R.bin("+", v_col, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do local unused = R.call(R.field(_mod1, "add_diagnostic"), v_priv_lex_file, v_line, v_col, v_msg) end
            v_priv_lex_failed = true
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for lex_fail")
end)
    _mod2["lex_fail"] = _fn141
_fn142 = R.fn("lex_at_line_start", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            if ((not R.get(v_st, R.num("3"))) or R.bin("!=", R.get(v_st, R.num("4")), R.num("0"))) then
                do return true end
            end
            local v_src = R.get(v_st, R.num("0"))
            local v_n = R.get(v_st, R.num("2"))
            local v_i = R.get(v_st, R.num("1"))
            local v_width = R.num("0")
            while (R.bin("<=", v_i, v_n) and R.call(_fn135, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i))) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("9")) then
                    v_width = R.bin("+", v_width, R.num("4"))
                else
                    v_width = R.bin("+", v_width, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin(">", v_i, v_n) then
                R.set(v_st, R.num("1"), v_i)
                do return false end
            end
            local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
            if R.call(_fn136, v_c) then
                v_i = R.bin("+", v_i, R.call(_fn137, v_src, v_i, v_n))
                R.set(v_st, R.num("1"), v_i)
                do return false end
            end
            if ((R.bin("==", v_c, R.num("47")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("47"))) then
                while (R.bin("<=", v_i, v_n) and (not R.call(_fn136, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)))) do
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                R.set(v_st, R.num("1"), v_i)
                do return false end
            end
            local v_indents = R.get(v_st, R.num("6"))
            local v_top = R.get(v_indents, R.bin("-", R.call(P["len"], v_indents), R.num("1")))
            if R.bin(">", v_width, v_top) then
                local v_toks = R.get(v_st, R.num("5"))
                local v_idx = R.bin("-", R.call(P["len"], v_toks), R.num("1"))
                while (R.bin(">=", v_idx, R.num("0")) and R.bin("==", R.get(R.get(v_toks, v_idx), R.num("0")), "nl")) do
                    v_idx = R.bin("-", v_idx, R.num("1"))
                end
                if (R.bin(">=", v_idx, R.num("0")) and (R.bin("==", R.get(R.get(v_toks, v_idx), R.num("1")), "|") or R.bin("==", R.get(R.get(v_toks, v_idx), R.num("1")), "||"))) then
                    R.set(v_st, R.num("1"), v_i)
                    R.set(v_st, R.num("3"), false)
                    do return true end
                end
                do local unused = R.call(P["push_back"], v_indents, v_width) end
                do local unused = R.call(_fn140, v_st, "indent", "", v_i) end
            elseif R.bin("<", v_width, v_top) then
                while (R.bin(">", R.call(P["len"], v_indents), R.num("1")) and R.bin("<", v_width, R.get(v_indents, R.bin("-", R.call(P["len"], v_indents), R.num("1"))))) do
                    do local unused = R.call(P["remove"], v_indents, R.bin("-", R.call(P["len"], v_indents), R.num("1"))) end
                    do local unused = R.call(_fn140, v_st, "dedent", "", v_i) end
                end
            end
            R.set(v_st, R.num("1"), v_i)
            R.set(v_st, R.num("3"), false)
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for lex_at_line_start")
end)
    _mod2["lex_at_line_start"] = _fn142
_fn143 = R.fn("scan_one", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            local v_src = R.get(v_st, R.num("0"))
            local v_n = R.get(v_st, R.num("2"))
            local v_i = R.get(v_st, R.num("1"))
            local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
            if R.call(_fn135, v_c) then
                R.set(v_st, R.num("1"), R.bin("+", v_i, R.num("1")))
                do return R.None end
            end
            if R.call(_fn136, v_c) then
                if R.bin("==", R.get(v_st, R.num("4")), R.num("0")) then
                    do local unused = R.call(_fn140, v_st, "nl", "\n", v_i) end
                    R.set(v_st, R.num("3"), true)
                end
                R.set(v_st, R.num("1"), R.bin("+", v_i, R.call(_fn137, v_src, v_i, v_n)))
                do return R.None end
            end
            if ((R.bin("==", v_c, R.num("47")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("47"))) then
                local v_j = v_i
                while (R.bin("<=", v_j, v_n) and (not R.call(_fn136, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if ((R.bin("==", v_c, R.num("47")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("42"))) then
                local v_j = R.bin("+", v_i, R.num("2"))
                while (R.bin("<=", R.bin("+", v_j, R.num("1")), v_n) and (not (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("42")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))), R.num("47"))))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                if R.bin(">", R.bin("+", v_j, R.num("1")), v_n) then
                    do local unused = R.call(_fn141, v_src, v_i, "unterminated block comment") end
                    do return R.None end
                end
                R.set(v_st, R.num("1"), R.bin("+", v_j, R.num("2")))
                do return R.None end
            end
            if (((R.bin("==", v_c, R.num("40")) and R.bin("<=", R.bin("+", v_i, R.num("2")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("42"))) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("13")))) then
                local v_j = R.bin("+", v_i, R.num("2"))
                while (R.bin("<=", R.bin("+", v_j, R.num("1")), v_n) and (not (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("42")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))), R.num("41"))))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                if R.bin(">", R.bin("+", v_j, R.num("1")), v_n) then
                    do local unused = R.call(_fn141, v_src, v_i, "unterminated doc comment") end
                    do return R.None end
                end
                do local unused = R.call(_fn140, v_st, "doc", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, R.bin("+", v_i, R.num("2")), R.bin("-", v_j, R.num("1"))), v_i) end
                R.set(v_st, R.num("1"), R.bin("+", v_j, R.num("2")))
                do return R.None end
            end
            if (((R.bin("==", v_c, R.num("34")) and R.bin("<=", R.bin("+", v_i, R.num("2")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("34"))) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("34"))) then
                local v_j = R.bin("+", v_i, R.num("3"))
                local v_closed = false
                while R.bin("<=", R.bin("+", v_j, R.num("2")), v_n) do
                    if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("92")) then
                        v_j = R.bin("+", v_j, R.num("2"))
                    elseif ((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("34")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))), R.num("34"))) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("2"))), R.num("34"))) then
                        v_j = R.bin("+", v_j, R.num("3"))
                        v_closed = true
                        do break end
                    else
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                end
                if (not v_closed) then
                    do local unused = R.call(_fn141, v_src, v_i, "unterminated multiline string") end
                    do return R.None end
                end
                do local unused = R.call(_fn140, v_st, "str", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))), v_i) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if R.bin("==", v_c, R.num("34")) then
                local v_j = R.bin("+", v_i, R.num("1"))
                local v_closed = false
                while R.bin("<=", v_j, v_n) do
                    local v_b = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)
                    if R.bin("==", v_b, R.num("92")) then
                        v_j = R.bin("+", v_j, R.num("2"))
                    elseif R.bin("==", v_b, R.num("34")) then
                        v_j = R.bin("+", v_j, R.num("1"))
                        v_closed = true
                        do break end
                    else
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                end
                if (not v_closed) then
                    do local unused = R.call(_fn141, v_src, v_i, "unterminated string") end
                    do return R.None end
                end
                do local unused = R.call(_fn140, v_st, "str", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))), v_i) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if R.bin("==", v_c, R.num("96")) then
                local v_j = R.bin("+", v_i, R.num("1"))
                while (R.bin("<=", v_j, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("96"))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                if R.bin(">", v_j, v_n) then
                    do local unused = R.call(_fn141, v_src, v_i, "unterminated raw string") end
                    do return R.None end
                end
                v_j = R.bin("+", v_j, R.num("1"))
                do local unused = R.call(_fn140, v_st, "str", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))), v_i) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if R.call(_fn134, v_c) then
                local v_j = v_i
                while (R.bin("<=", v_j, v_n) and R.call(_fn134, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                if ((R.bin("<=", R.bin("+", v_j, R.num("1")), v_n) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("46"))) and R.call(_fn134, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))))) then
                    v_j = R.bin("+", v_j, R.num("1"))
                    while (R.bin("<=", v_j, v_n) and R.call(_fn134, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j))) do
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                end
                if (R.bin("<=", v_j, v_n) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("101")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("69")))) then
                    local v_k = R.bin("+", v_j, R.num("1"))
                    if (R.bin("<=", v_k, v_n) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k), R.num("43")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k), R.num("45")))) then
                        v_k = R.bin("+", v_k, R.num("1"))
                    end
                    if (R.bin("<=", v_k, v_n) and R.call(_fn134, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_k))) then
                        v_j = v_k
                        while (R.bin("<=", v_j, v_n) and R.call(_fn134, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j))) do
                            v_j = R.bin("+", v_j, R.num("1"))
                        end
                    end
                end
                do local unused = R.call(_fn140, v_st, "num", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))), v_i) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if ((R.bin("==", v_c, R.num("64")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.call(_fn133, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))))) then
                local v_j = R.bin("+", v_i, R.num("1"))
                while (R.bin("<=", v_j, v_n) and (R.call(_fn133, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)) or R.call(_fn134, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                do local unused = R.call(_fn140, v_st, "atom", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))), v_i) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if ((R.bin("==", v_c, R.num("36")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.call(_fn133, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))))) then
                local v_j = R.bin("+", v_i, R.num("1"))
                while (R.bin("<=", v_j, v_n) and (R.call(_fn133, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)) or R.call(_fn134, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                do local unused = R.call(_fn140, v_st, "name", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))), v_i) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            if R.call(_fn133, v_c) then
                local v_j = v_i
                while (R.bin("<=", v_j, v_n) and (R.call(_fn133, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)) or R.call(_fn134, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                do local unused = R.call(_fn140, v_st, "name", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("-", v_j, R.num("1"))), v_i) end
                R.set(v_st, R.num("1"), v_j)
                do return R.None end
            end
            local v_three = ""
            if R.bin("<=", R.bin("+", v_i, R.num("2")), v_n) then
                v_three = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("+", v_i, R.num("2")))
            end
            if R.bin("==", v_three, "...") then
                do local unused = R.call(_fn140, v_st, "op", v_three, v_i) end
                R.set(v_st, R.num("1"), R.bin("+", v_i, R.num("3")))
                do return R.None end
            end
            local v_two = ""
            if R.bin("<=", R.bin("+", v_i, R.num("1")), v_n) then
                v_two = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("+", v_i, R.num("1")))
            end
            if ((((((((((((((R.bin("==", v_two, ":=") or R.bin("==", v_two, "=>")) or R.bin("==", v_two, "==")) or R.bin("==", v_two, "!=")) or R.bin("==", v_two, ">=")) or R.bin("==", v_two, "<=")) or R.bin("==", v_two, "&&")) or R.bin("==", v_two, "||")) or R.bin("==", v_two, "->")) or R.bin("==", v_two, "<-")) or R.bin("==", v_two, "..")) or R.bin("==", v_two, "**")) or R.bin("==", v_two, "<>")) or R.bin("==", v_two, "::")) or R.bin("==", v_two, "\\\\")) then
                do local unused = R.call(_fn140, v_st, "op", v_two, v_i) end
                R.set(v_st, R.num("1"), R.bin("+", v_i, R.num("2")))
                do return R.None end
            end
            local v_one = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, v_i)
            if ((R.bin("==", v_one, "(") or R.bin("==", v_one, "[")) or R.bin("==", v_one, "{")) then
                R.set(v_st, R.num("4"), R.bin("+", R.get(v_st, R.num("4")), R.num("1")))
            elseif ((R.bin("==", v_one, ")") or R.bin("==", v_one, "]")) or R.bin("==", v_one, "}")) then
                R.set(v_st, R.num("4"), R.bin("-", R.get(v_st, R.num("4")), R.num("1")))
            end
            do local unused = R.call(_fn140, v_st, "op", v_one, v_i) end
            R.set(v_st, R.num("1"), R.bin("+", v_i, R.num("1")))
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for scan_one")
end)
    _mod2["scan_one"] = _fn143
_fn144 = R.fn("lex", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            v_priv_lex_failed = false
            v_src = R.call(R.field(_mod0, "expand_macros"), v_src)
            local v_st = R.list(v_src, R.num("1"), R.call(P["len"], v_src), true, R.num("0"), R.list(), R.list(R.num("0")), R.call(_fn138, v_src))
            while (R.bin("<=", R.get(v_st, R.num("1")), R.get(v_st, R.num("2"))) and (not v_priv_lex_failed)) do
                local v_ready = R.call(_fn142, v_st)
                if ((v_ready and R.bin("<=", R.get(v_st, R.num("1")), R.get(v_st, R.num("2")))) and (not v_priv_lex_failed)) then
                    do local unused = R.call(_fn143, v_st) end
                end
            end
            if v_priv_lex_failed then
                do return R.list(R.list("eof", "", R.num("1"), R.num("1"))) end
            end
            local v_toks = R.get(v_st, R.num("5"))
            if (R.bin("==", R.call(P["len"], v_toks), R.num("0")) or R.bin("!=", R.get(R.get(v_toks, R.bin("-", R.call(P["len"], v_toks), R.num("1"))), R.num("0")), "nl")) then
                do local unused = R.call(_fn140, v_st, "nl", "\n", R.bin("+", R.get(v_st, R.num("2")), R.num("1"))) end
            end
            local v_indents = R.get(v_st, R.num("6"))
            while R.bin(">", R.call(P["len"], v_indents), R.num("1")) do
                do local unused = R.call(P["remove"], v_indents, R.bin("-", R.call(P["len"], v_indents), R.num("1"))) end
                do local unused = R.call(_fn140, v_st, "dedent", "", R.bin("+", R.get(v_st, R.num("2")), R.num("1"))) end
            end
            do local unused = R.call(_fn140, v_st, "eof", "", R.bin("+", R.get(v_st, R.num("2")), R.num("1"))) end
            do return v_toks end
            do return R.None end
        end
    end
    error("no matching clause for lex")
end)
    _mod2["lex"] = _fn144
end
do
    _mod3 = {__module=true}
    local _fn145
    local _fn146
    local _fn147
    local _fn148
    local _fn149
    local _fn150
    local _fn151
    local _fn152
    local _fn153
    local _fn154
_fn145 = R.fn("module_loaded", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            for _item in R.iter(R.get(v_ctx, R.num("3"))) do
                local v_unit = _item
                if R.bin("==", R.get(v_unit, R.num("0")), v_root) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for module_loaded")
end)
    _mod3["module_loaded"] = _fn145
_fn146 = R.fn("module_loading", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            for _item in R.iter(R.get(v_ctx, R.num("13"))) do
                local v_name = _item
                if R.bin("==", v_name, v_root) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for module_loading")
end)
    _mod3["module_loading"] = _fn146
_fn147 = R.fn("read_module_source", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "dir"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_path = R.bin("+", R.bin("+", R.bin("+", v_dir, "/"), v_root), ".simp")
            local v_res = R.call(P["read_file"], v_path)
            if (not R.call(P["is_err"], v_res)) then
                do return R.list(R.call(P["unwrap"], v_res), v_path) end
            end
            local v_alt_path = R.bin("+", R.bin("+", R.bin("+", v_dir, "/"), v_root), "/mod.simp")
            local v_alt = R.call(P["read_file"], v_alt_path)
            if R.call(P["is_err"], v_alt) then
                do return R.list() end
            end
            do return R.list(R.call(P["unwrap"], v_alt), v_alt_path) end
            do return R.None end
        end
    end
    error("no matching clause for read_module_source")
end)
    _mod3["read_module_source"] = _fn147
_fn148 = R.fn("collect_inline_mods", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "out"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_out = R.patternArg(A,K,1, "out")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "mod") then
                    do local unused = R.call(P["push_back"], v_out, R.get(v_st, R.num("1"))) end
                    do local unused = R.call(_fn148, R.get(v_st, R.num("2")), v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_inline_mods")
end)
    _mod3["collect_inline_mods"] = _fn148
_fn149 = R.fn("name_in_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for name_in_list")
end)
    _mod3["name_in_list"] = _fn149
_fn150 = R.fn("use_diag", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "msg"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_msg = R.patternArg(A,K,1, "msg")
            local v_file = R.call(R.field(_mod1, "node_file"), v_node, "")
            do local unused = R.call(R.field(_mod1, "add_error"), v_file, R.call(R.field(_mod1, "node_line"), v_node), R.call(R.field(_mod1, "node_col"), v_node), v_msg, "unknown-module") end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for use_diag")
end)
    _mod3["use_diag"] = _fn150
_fn151 = R.fn("load_module", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "dir", "ctx", "use_node"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            local v_use_node = R.patternArg(A,K,3, "use_node")
            if R.call(_fn145, v_root, v_ctx) then
                do return R.None end
            end
            if R.call(_fn146, v_root, v_ctx) then
                do local unused = R.call(_fn150, v_use_node, R.bin("+", "import cycle at module ", v_root)) end
                do return R.None end
            end
            local v_loaded = R.call(_fn147, v_root, v_dir)
            if R.bin("==", R.call(P["len"], v_loaded), R.num("0")) then
                do local unused = R.call(_fn150, v_use_node, R.bin("+", R.bin("+", "unknown module \"", v_root), "\"")) end
                do return R.None end
            end
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("13")), v_root) end
            local v_src = R.get(v_loaded, R.num("0"))
            do local unused = R.call(R.field(_mod2, "set_lex_file"), R.get(v_loaded, R.num("1"))) end
            do local unused = R.call(R.field(_mod1, "set_source_file"), R.get(v_loaded, R.num("1"))) end
            local v_toks = R.call(R.field(_mod2, "lex"), v_src)
            local v_ps = R.list(v_toks, R.num("0"), false, R.list())
            local v_mstmts = R.call(R.field(_mod1, "parse_program"), v_ps)
            do local unused = R.call(_fn154, v_mstmts, v_dir, v_ctx) end
            do local unused = R.call(P["remove"], R.get(v_ctx, R.num("13")), R.bin("-", R.call(P["len"], R.get(v_ctx, R.num("13"))), R.num("1"))) end
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("3")), R.list(v_root, v_mstmts, v_src)) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for load_module")
end)
    _mod3["load_module"] = _fn151
_fn152 = R.fn("package_root", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            if R.bin("<=", R.call(P["len"], v_ctx), R.num("14")) then
                do return false end
            end
            do return R.call(_fn149, R.get(v_ctx, R.num("14")), v_root) end
            do return R.None end
        end
    end
    error("no matching clause for package_root")
end)
    _mod3["package_root"] = _fn152
_fn153 = R.fn("resolve_uses_with", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "dir", "ctx", "inline_names"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            local v_inline_names = R.patternArg(A,K,3, "inline_names")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "use") then
                    local v_segs = R.get(v_st, R.num("1"))
                    if R.bin(">", R.call(P["len"], v_segs), R.num("0")) then
                        local v_root = R.get(R.get(v_segs, R.num("0")), R.num("1"))
                        if ((R.bin("!=", v_root, "FunTools") and (not R.call(_fn149, v_inline_names, v_root))) and (not R.call(_fn152, v_root, v_ctx))) then
                            do local unused = R.call(_fn151, v_root, v_dir, v_ctx, v_st) end
                        end
                    end
                elseif R.bin("==", R.get(v_st, R.num("0")), "mod") then
                    do local unused = R.call(_fn153, R.get(v_st, R.num("2")), v_dir, v_ctx, v_inline_names) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for resolve_uses_with")
end)
    _mod3["resolve_uses_with"] = _fn153
_fn154 = R.fn("resolve_uses", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "dir", "ctx"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            local v_inline_names = R.list()
            do local unused = R.call(_fn148, v_stmts, v_inline_names) end
            do local unused = R.call(_fn153, v_stmts, v_dir, v_ctx, v_inline_names) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for resolve_uses")
end)
    _mod3["resolve_uses"] = _fn154
end
do
    _mod4 = {__module=true}
    local _fn155
    local _fn156
    local _fn157
    local _fn158
    local _fn159
    local _fn160
    local _fn161
    local _fn162
    local _fn163
    local _fn164
    local _fn165
    local _fn166
    local _fn167
    local _fn168
    local _fn169
    local _fn170
    local _fn171
    local _fn172
    local _fn173
_fn155 = R.fn("in_type_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for in_type_list")
end)
    _mod4["in_type_list"] = _fn155
_fn156 = R.fn("type_starts_quote", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            do return (R.bin(">", R.call(P["len"], v_s), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.num("1")), "'")) end
            do return R.None end
        end
    end
    error("no matching clause for type_starts_quote")
end)
    _mod4["type_starts_quote"] = _fn156
_fn157 = R.fn("type_text_slice", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "start", "stop"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_start = R.patternArg(A,K,1, "start")
            local v_stop = R.patternArg(A,K,2, "stop")
            local v_out = R.list()
            local v_i = v_start
            while (R.bin("<", v_i, v_stop) and R.bin("<", v_i, R.call(P["len"], v_items))) do
                do local unused = R.call(P["push_back"], v_out, R.get(v_items, v_i)) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for type_text_slice")
end)
    _mod4["type_text_slice"] = _fn157
_fn158 = R.fn("normalize_type_tokens", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_out = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_tokens)) do
                local v_tok = R.get(v_tokens, v_i)
                if ((R.bin("==", v_tok, "'") and R.bin("<", R.bin("+", v_i, R.num("1")), R.call(P["len"], v_tokens))) and R.bin("!=", R.get(v_tokens, R.bin("+", v_i, R.num("1"))), "(")) then
                    do local unused = R.call(P["push_back"], v_out, R.bin("+", "'", R.get(v_tokens, R.bin("+", v_i, R.num("1"))))) end
                    v_i = R.bin("+", v_i, R.num("2"))
                else
                    do local unused = R.call(P["push_back"], v_out, v_tok) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for normalize_type_tokens")
end)
    _mod4["normalize_type_tokens"] = _fn158
_fn159 = R.fn("find_type_alias", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"aliases", "name"},false,false) then
            local v_aliases = R.patternArg(A,K,0, "aliases")
            local v_name = R.patternArg(A,K,1, "name")
            for _item in R.iter(v_aliases) do
                local v_alias = _item
                if R.bin("==", R.get(v_alias, R.num("0")), v_name) then
                    do return v_alias end
                end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for find_type_alias")
end)
    _mod4["find_type_alias"] = _fn159
_fn160 = R.fn("alias_param_index", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"params", "tok"},false,false) then
            local v_params = R.patternArg(A,K,0, "params")
            local v_tok = R.patternArg(A,K,1, "tok")
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_params)) do
                if R.bin("==", R.get(v_params, v_i), v_tok) then
                    do return v_i end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.neg(R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for alias_param_index")
end)
    _mod4["alias_param_index"] = _fn160
_fn161 = R.fn("type_quote_arg", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"body"},false,false) then
            local v_body = R.patternArg(A,K,0, "body")
            if R.bin("==", R.call(P["len"], v_body), R.num("0")) then
                do return R.list() end
            end
            local v_compound = false
            local v_depth = R.num("0")
            for _item in R.iter(v_body) do
                local v_tok = _item
                if (R.bin("==", v_tok, "(") or R.bin("==", v_tok, "[")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif (R.bin("==", v_tok, ")") or R.bin("==", v_tok, "]")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                elseif (R.bin("==", v_tok, "|") and R.bin("==", v_depth, R.num("0"))) then
                    v_compound = true
                end
            end
            if (v_compound or R.bin("==", R.get(v_body, R.num("0")), "(")) then
                local v_out = R.list("'", "(")
                for _item in R.iter(v_body) do
                    local v_tok = _item
                    do local unused = R.call(P["push_back"], v_out, v_tok) end
                end
                do local unused = R.call(P["push_back"], v_out, ")") end
                do return v_out end
            end
            if R.call(_fn156, R.get(v_body, R.num("0"))) then
                do return v_body end
            end
            local v_out = R.list(R.bin("+", "'", R.get(v_body, R.num("0"))))
            local v_i = R.num("1")
            while R.bin("<", v_i, R.call(P["len"], v_body)) do
                do local unused = R.call(P["push_back"], v_out, R.get(v_body, v_i)) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for type_quote_arg")
end)
    _mod4["type_quote_arg"] = _fn161
_fn162 = R.fn("type_group_end", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "open_at"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_open_at = R.patternArg(A,K,1, "open_at")
            local v_depth = R.num("0")
            local v_i = v_open_at
            while R.bin("<", v_i, R.call(P["len"], v_tokens)) do
                if R.bin("==", R.get(v_tokens, v_i), "(") then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                elseif R.bin("==", R.get(v_tokens, v_i), ")") then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                    if R.bin("==", v_depth, R.num("0")) then
                        do return v_i end
                    end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.bin("-", R.call(P["len"], v_tokens), R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for type_group_end")
end)
    _mod4["type_group_end"] = _fn162
_fn163 = R.fn("expand_type_tokens", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "aliases", "vars", "depth"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_aliases = R.patternArg(A,K,1, "aliases")
            local v_vars = R.patternArg(A,K,2, "vars")
            local v_depth = R.patternArg(A,K,3, "depth")
            if (R.bin(">", v_depth, R.num("32")) or R.bin("==", R.call(P["len"], v_aliases), R.num("0"))) then
                do return v_tokens end
            end
            local v_out = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_tokens)) do
                local v_tok = R.get(v_tokens, v_i)
                if ((R.bin("==", v_tok, "'") and R.bin("<", R.bin("+", v_i, R.num("1")), R.call(P["len"], v_tokens))) and R.bin("==", R.get(v_tokens, R.bin("+", v_i, R.num("1"))), "(")) then
                    local v_end_at = R.call(_fn162, v_tokens, R.bin("+", v_i, R.num("1")))
                    local v_inner = R.call(_fn157, v_tokens, R.bin("+", v_i, R.num("2")), v_end_at)
                    do local unused = R.call(P["push_back"], v_out, "'") end
                    do local unused = R.call(P["push_back"], v_out, "(") end
                    for _item in R.iter(R.call(_fn163, v_inner, v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))) do
                        local v_x = _item
                        do local unused = R.call(P["push_back"], v_out, v_x) end
                    end
                    do local unused = R.call(P["push_back"], v_out, ")") end
                    v_i = R.bin("+", v_end_at, R.num("1"))
                elseif (R.call(_fn156, v_tok) and R.bin(">", R.call(P["len"], v_tok), R.num("1"))) then
                    local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tok, R.num("2"), R.call(P["len"], v_tok))
                    local v_alias = R.list()
                    if (not R.call(_fn155, v_vars, v_name)) then
                        v_alias = R.call(_fn159, v_aliases, v_name)
                    end
                    if (R.bin(">", R.call(P["len"], v_alias), R.num("0")) and R.bin("==", R.call(P["len"], R.get(v_alias, R.num("1"))), R.num("0"))) then
                        local v_body = R.call(_fn163, R.get(v_alias, R.num("2")), v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))
                        for _item in R.iter(R.call(_fn161, v_body)) do
                            local v_x = _item
                            do local unused = R.call(P["push_back"], v_out, v_x) end
                        end
                        v_i = R.bin("+", v_i, R.num("1"))
                    else
                        do local unused = R.call(P["push_back"], v_out, v_tok) end
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                else
                    local v_alias = R.call(_fn159, v_aliases, v_tok)
                    if R.bin("==", R.call(P["len"], v_alias), R.num("0")) then
                        do local unused = R.call(P["push_back"], v_out, v_tok) end
                        v_i = R.bin("+", v_i, R.num("1"))
                    elseif R.bin("==", R.call(P["len"], R.get(v_alias, R.num("1"))), R.num("0")) then
                        for _item in R.iter(R.call(_fn163, R.get(v_alias, R.num("2")), v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))) do
                            local v_x = _item
                            do local unused = R.call(P["push_back"], v_out, v_x) end
                        end
                        v_i = R.bin("+", v_i, R.num("1"))
                    else
                        local v_need_args = R.call(P["len"], R.get(v_alias, R.num("1")))
                        local v_args = R.list()
                        local v_j = R.bin("+", v_i, R.num("1"))
                        while (R.bin("<", R.call(P["len"], v_args), v_need_args) and R.bin("<", v_j, R.call(P["len"], v_tokens))) do
                            if ((R.bin("==", R.get(v_tokens, v_j), "'") and R.bin("<", R.bin("+", v_j, R.num("1")), R.call(P["len"], v_tokens))) and R.bin("==", R.get(v_tokens, R.bin("+", v_j, R.num("1"))), "(")) then
                                local v_close_at = R.call(_fn162, v_tokens, R.bin("+", v_j, R.num("1")))
                                do local unused = R.call(P["push_back"], v_args, R.call(_fn157, v_tokens, v_j, R.bin("+", v_close_at, R.num("1")))) end
                                v_j = R.bin("+", v_close_at, R.num("1"))
                            else
                                do local unused = R.call(P["push_back"], v_args, R.list(R.get(v_tokens, v_j))) end
                                v_j = R.bin("+", v_j, R.num("1"))
                            end
                        end
                        if R.bin("==", R.call(P["len"], v_args), v_need_args) then
                            local v_body = R.list()
                            for _item in R.iter(R.get(v_alias, R.num("2"))) do
                                local v_b = _item
                                local v_idx = R.call(_fn160, R.get(v_alias, R.num("1")), v_b)
                                if R.bin(">=", v_idx, R.num("0")) then
                                    for _item in R.iter(R.call(_fn163, R.get(v_args, v_idx), v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))) do
                                        local v_x = _item
                                        do local unused = R.call(P["push_back"], v_body, v_x) end
                                    end
                                else
                                    do local unused = R.call(P["push_back"], v_body, v_b) end
                                end
                            end
                            for _item in R.iter(R.call(_fn163, v_body, v_aliases, v_vars, R.bin("+", v_depth, R.num("1")))) do
                                local v_x = _item
                                do local unused = R.call(P["push_back"], v_out, v_x) end
                            end
                            v_i = v_j
                        else
                            do local unused = R.call(P["push_back"], v_out, v_tok) end
                            v_i = R.bin("+", v_i, R.num("1"))
                        end
                    end
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for expand_type_tokens")
end)
    _mod4["expand_type_tokens"] = _fn163
_fn164 = R.fn("ts_peek", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ts"},false,false) then
            local v_ts = R.patternArg(A,K,0, "ts")
            local v_toks = R.get(v_ts, R.num("0"))
            local v_p = R.get(v_ts, R.num("1"))
            if R.bin("<", v_p, R.call(P["len"], v_toks)) then
                do return R.get(v_toks, v_p) end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for ts_peek")
end)
    _mod4["ts_peek"] = _fn164
_fn165 = R.fn("ts_next", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ts"},false,false) then
            local v_ts = R.patternArg(A,K,0, "ts")
            local v_tok = R.call(_fn164, v_ts)
            R.set(v_ts, R.num("1"), R.bin("+", R.get(v_ts, R.num("1")), R.num("1")))
            do return v_tok end
            do return R.None end
        end
    end
    error("no matching clause for ts_next")
end)
    _mod4["ts_next"] = _fn165
_fn166 = R.fn("parse_type_union", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ts"},false,false) then
            local v_ts = R.patternArg(A,K,0, "ts")
            local v_parts = R.list(R.call(_fn167, v_ts, R.call(_fn165, v_ts)))
            while R.bin("==", R.call(_fn164, v_ts), "|") do
                do local unused = R.call(_fn165, v_ts) end
                do local unused = R.call(P["push_back"], v_parts, R.call(_fn167, v_ts, R.call(_fn165, v_ts))) end
            end
            if R.bin("==", R.call(P["len"], v_parts), R.num("1")) then
                do return R.get(v_parts, R.num("0")) end
            end
            do return R.list("type", "|", v_parts, R.list()) end
            do return R.None end
        end
    end
    error("no matching clause for parse_type_union")
end)
    _mod4["parse_type_union"] = _fn166
_fn167 = R.fn("parse_type_from", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ts", "first"},false,false) then
            local v_ts = R.patternArg(A,K,0, "ts")
            local v_first = R.patternArg(A,K,1, "first")
            local v_args = R.list()
            local v_map_keys = R.list()
            local v_unary = (((R.bin("==", v_first, "List") or R.bin("==", v_first, "Option")) or R.bin("==", v_first, "Iterable")) or R.bin("==", v_first, "Iterator"))
            while R.call(_fn156, R.call(_fn164, v_ts)) do
                local v_a = R.call(_fn165, v_ts)
                local v_child = R.list()
                if (R.bin("==", v_a, "'") and R.bin("==", R.call(_fn164, v_ts), "(")) then
                    do local unused = R.call(_fn165, v_ts) end
                    v_child = R.call(_fn166, v_ts)
                    if R.bin("==", R.call(_fn164, v_ts), ")") then
                        do local unused = R.call(_fn165, v_ts) end
                    end
                elseif v_unary then
                    v_child = R.call(_fn167, v_ts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_a, R.num("2"), R.call(P["len"], v_a)))
                else
                    v_child = R.list("type", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_a, R.num("2"), R.call(P["len"], v_a)), R.list(), R.list())
                end
                do local unused = R.call(P["push_back"], v_args, v_child) end
                if v_unary then
                    do break end
                end
            end
            if R.bin("==", R.call(_fn164, v_ts), "%") then
                do local unused = R.call(_fn165, v_ts) end
                if R.bin("==", R.call(_fn164, v_ts), "{") then
                    do local unused = R.call(_fn165, v_ts) end
                end
                while (R.bin("!=", R.call(_fn164, v_ts), "}") and R.bin("!=", R.call(_fn164, v_ts), "")) do
                    do local unused = R.call(P["push_back"], v_map_keys, R.call(_fn165, v_ts)) end
                    if R.bin("==", R.call(_fn164, v_ts), ",") then
                        do local unused = R.call(_fn165, v_ts) end
                    end
                end
                if R.bin("==", R.call(_fn164, v_ts), "}") then
                    do local unused = R.call(_fn165, v_ts) end
                end
            end
            if R.bin("==", R.call(_fn164, v_ts), "?") then
                do local unused = R.call(_fn165, v_ts) end
                v_first = R.bin("+", v_first, "?")
            end
            do return R.list("type", v_first, v_args, v_map_keys) end
            do return R.None end
        end
    end
    error("no matching clause for parse_type_from")
end)
    _mod4["parse_type_from"] = _fn167
_fn168 = R.fn("hex_digit", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"n"},false,false) then
            local v_n = R.patternArg(A,K,0, "n")
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, "0123456789abcdef", R.bin("+", v_n, R.num("1")), R.bin("+", v_n, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for hex_digit")
end)
    _mod4["hex_digit"] = _fn168
_fn169 = R.fn("encode_map_key", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"k"},false,false) then
            local v_k = R.patternArg(A,K,0, "k")
            if R.bin("!=", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_k, R.num("1"), R.num("1")), "\"") then
                do return v_k end
            end
            local v_out = "s"
            local v_i = R.num("2")
            local v_last = R.bin("-", R.call(P["len"], v_k), R.num("1"))
            while R.bin("<=", v_i, v_last) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_k, v_i)
                if (R.bin("==", v_c, R.num("92")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_last)) then
                    v_i = R.bin("+", v_i, R.num("1"))
                    v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_k, v_i)
                    if R.bin("==", v_c, R.num("110")) then
                        v_c = R.num("10")
                    elseif R.bin("==", v_c, R.num("116")) then
                        v_c = R.num("9")
                    elseif R.bin("==", v_c, R.num("114")) then
                        v_c = R.num("13")
                    end
                end
                local v_hi = R.num("0")
                local v_lo = v_c
                while R.bin(">=", v_lo, R.num("16")) do
                    v_lo = R.bin("-", v_lo, R.num("16"))
                    v_hi = R.bin("+", v_hi, R.num("1"))
                end
                v_out = R.bin("+", R.bin("+", v_out, R.call(_fn168, v_hi)), R.call(_fn168, v_lo))
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for encode_map_key")
end)
    _mod4["encode_map_key"] = _fn169
_fn170 = R.fn("encode_type_node", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "vars", "is_arg"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_vars = R.patternArg(A,K,1, "vars")
            local v_is_arg = R.patternArg(A,K,2, "is_arg")
            local v_name = R.get(v_node, R.num("1"))
            if (v_is_arg and R.call(_fn155, v_vars, R.bin("+", "'", v_name))) then
                do return R.bin("+", "'", v_name) end
            end
            local v_args = R.get(v_node, R.num("2"))
            local v_map_keys = R.get(v_node, R.num("3"))
            if R.bin(">", R.call(P["len"], v_map_keys), R.num("0")) then
                local v_parts = R.list()
                for _item in R.iter(v_map_keys) do
                    local v_k = _item
                    do local unused = R.call(P["push_back"], v_parts, R.call(_fn169, v_k)) end
                end
                do return R.bin("+", R.bin("+", R.bin("+", v_name, "%{"), R.call(P["join"], v_parts, ",")), "}") end
            end
            if R.bin("==", R.call(P["len"], v_args), R.num("0")) then
                do return v_name end
            end
            local v_parts = R.list()
            for _item in R.iter(v_args) do
                local v_child = _item
                do local unused = R.call(P["push_back"], v_parts, R.call(_fn170, v_child, v_vars, true)) end
            end
            if R.bin("==", v_name, "|") then
                do return R.call(P["join"], v_parts, "|") end
            end
            do return R.bin("+", R.bin("+", R.bin("+", v_name, "["), R.call(P["join"], v_parts, ",")), "]") end
            do return R.None end
        end
    end
    error("no matching clause for encode_type_node")
end)
    _mod4["encode_type_node"] = _fn170
_fn171 = R.fn("type_tokens", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "aliases", "vars"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_aliases = R.patternArg(A,K,1, "aliases")
            local v_vars = R.patternArg(A,K,2, "vars")
            local v_norm = R.call(_fn158, v_tokens)
            do return R.call(_fn163, v_norm, v_aliases, v_vars, R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for type_tokens")
end)
    _mod4["type_tokens"] = _fn171
_fn172 = R.fn("type_encode", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "aliases", "vars"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_aliases = R.patternArg(A,K,1, "aliases")
            local v_vars = R.patternArg(A,K,2, "vars")
            local v_expanded = R.call(_fn171, v_tokens, v_aliases, v_vars)
            if R.bin("==", R.call(P["len"], v_expanded), R.num("0")) then
                do return "" end
            end
            local v_ts = R.list(v_expanded, R.num("0"))
            local v_node = R.call(_fn166, v_ts)
            do return R.call(_fn170, v_node, v_vars, false) end
            do return R.None end
        end
    end
    error("no matching clause for type_encode")
end)
    _mod4["type_encode"] = _fn172
_fn173 = R.fn("type_display", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "aliases", "vars"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_aliases = R.patternArg(A,K,1, "aliases")
            local v_vars = R.patternArg(A,K,2, "vars")
            local v_expanded = R.call(_fn171, v_tokens, v_aliases, v_vars)
            do return R.call(P["join"], v_expanded, "") end
            do return R.None end
        end
    end
    error("no matching clause for type_display")
end)
    _mod4["type_display"] = _fn173
end
do
    _mod5 = {__module=true}
    local _fn174
    local _fn175
    local _fn176
    local _fn177
    local _fn178
    local _fn179
    local _fn180
    local _fn181
    local _fn182
    local _fn183
    local _fn184
    local _fn185
    local _fn186
    local _fn187
    local _fn188
    local _fn189
    local _fn190
    local _fn191
    local _fn192
    local _fn193
    local _fn194
    local _fn195
    local _fn196
    local _fn197
    local _fn198
    local _fn199
    local _fn200
    local _fn201
    local _fn202
    local _fn203
    local _fn204
    local _fn205
    local _fn206
    local _fn207
    local _fn208
    local _fn209
    local _fn210
    local _fn211
    local _fn212
    local _fn213
    local _fn214
    local _fn215
    local _fn216
    local _fn217
    local _fn218
    local _fn219
    local _fn220
    local _fn221
    local _fn222
    local _fn223
    local _fn224
    local _fn225
    local _fn226
    local _fn227
    local _fn228
    local _fn229
    local _fn230
    local _fn231
    local _fn232
    local _fn233
    local _fn234
    local _fn235
    local _fn236
    local _fn237
    local _fn238
    local _fn239
    local _fn240
    local _fn241
    local _fn242
    local _fn243
    local _fn244
    local _fn245
    local _fn246
    local _fn247
    local _fn248
    local _fn249
    local v_priv_stub_nodes = R.map("",{})
    local v_priv_defer_errors = false
    local v_priv_write_stdout_builtin = false
_fn174 = R.fn("set_codegen_options", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stubs", "defer_errors"},false,false) then
            local v_stubs = R.patternArg(A,K,0, "stubs")
            local v_defer_errors = R.patternArg(A,K,1, "defer_errors")
            v_priv_stub_nodes = v_stubs
            v_priv_defer_errors = v_defer_errors
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for set_codegen_options")
end)
    _mod5["set_codegen_options"] = _fn174
_fn175 = R.fn("cg_error_lua", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"code", "msg"},false,false) then
            local v_code = R.patternArg(A,K,0, "code")
            local v_msg = R.patternArg(A,K,1, "msg")
            do return R.bin("+", R.bin("+", "error(", R.call(_fn204, R.bin("+", R.bin("+", R.bin("+", "simp: ", v_code), ": "), v_msg))), ")") end
            do return R.None end
        end
    end
    error("no matching clause for cg_error_lua")
end)
    _mod5["cg_error_lua"] = _fn175
_fn176 = R.fn("builtin_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do return R.list("Lua", "print", "str", "Some", "Ok", "Err", "join", "ask", "is_pid", "whereis", "monitor", "demonitor", "upgrade", "stop", "crash", "abort", "fail", "Fail", "C", "cdef", "loadlib", "cstr", "cwd", "path_exists", "make_dir", "remove_tree", "list_dir", "copy_file", "sha256", "shell_quote", "run_command", "script_path", "filter", "map", "transform", "size", "len", "empty", "all", "any", "for_each", "sum", "reduce", "fold", "collect", "enumerate", "range", "zip", "keys", "values", "at", "front", "back", "capacity", "reserve", "shrink_to_fit", "insert", "push_back", "push_front", "push", "append", "emplace_back", "remove", "pop_back", "pop_front", "pop", "erase", "clear", "resize", "extend", "assign", "slice", "swap", "reverse", "sort", "sorted", "find_if", "find", "contains", "count", "split", "join", "lower", "upper", "trim", "trim_start", "trim_end", "starts_with", "ends_with", "replace", "utf8_len", "utf8_chars", "utf8_slice", "is_some", "is_none", "is_ok", "is_err", "ok", "err", "unwrap", "unwrap_err", "expect", "expect_err", "unwrap_or", "unwrap_or_else", "map_err", "and_then", "or_else", "or", "ok_or", "ok_or_else", "is_some_and", "is_ok_and", "inspect", "map_or", "map_or_else", "flatten", "flat_map", "filter_map", "partition", "group_by", "unique", "take", "skip", "take_while", "skip_while", "min_by", "max_by", "sort_by", "index_of", "sum_by", "entries", "has_key", "get_or", "merge", "map_values", "put", "update", "abs", "min", "max", "clamp", "floor", "ceil", "round", "gcd", "divmod", "parse_int", "parse_decimal", "sqrt", "pow", "random", "random_int", "random_seed", "cli_args", "env", "read_file", "write_file", "read_stdin", "exit", "path_join", "path_dirname", "path_basename", "path_ext", "write_stdout") end
            do return R.None end
        end
    end
    error("no matching clause for builtin_list")
end)
    _mod5["builtin_list"] = _fn176
_fn177 = R.fn("in_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for in_list")
end)
    _mod5["in_list"] = _fn177
_fn178 = R.fn("is_builtin", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return R.call(_fn177, R.call(_fn176), v_name) end
            do return R.None end
        end
    end
    error("no matching clause for is_builtin")
end)
    _mod5["is_builtin"] = _fn178
_fn179 = R.fn("builtin_ref", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            if (((((((((((((((((((((((((((((((R.bin("==", v_name, "Lua") or R.bin("==", v_name, "print")) or R.bin("==", v_name, "str")) or R.bin("==", v_name, "Some")) or R.bin("==", v_name, "Ok")) or R.bin("==", v_name, "Err")) or R.bin("==", v_name, "ask")) or R.bin("==", v_name, "is_pid")) or R.bin("==", v_name, "whereis")) or R.bin("==", v_name, "monitor")) or R.bin("==", v_name, "demonitor")) or R.bin("==", v_name, "upgrade")) or R.bin("==", v_name, "stop")) or R.bin("==", v_name, "crash")) or R.bin("==", v_name, "abort")) or R.bin("==", v_name, "fail")) or R.bin("==", v_name, "Fail")) or R.bin("==", v_name, "C")) or R.bin("==", v_name, "cdef")) or R.bin("==", v_name, "loadlib")) or R.bin("==", v_name, "cstr")) or R.bin("==", v_name, "cwd")) or R.bin("==", v_name, "path_exists")) or R.bin("==", v_name, "make_dir")) or R.bin("==", v_name, "remove_tree")) or R.bin("==", v_name, "list_dir")) or R.bin("==", v_name, "copy_file")) or R.bin("==", v_name, "sha256")) or R.bin("==", v_name, "shell_quote")) or R.bin("==", v_name, "run_command")) or R.bin("==", v_name, "script_path")) or R.bin("==", v_name, "write_stdout")) then
                do return R.bin("+", R.bin("+", "R[", R.call(_fn204, v_name)), "]") end
            end
            do return R.bin("+", R.bin("+", "P[", R.call(_fn204, v_name)), "]") end
            do return R.None end
        end
    end
    error("no matching clause for builtin_ref")
end)
    _mod5["builtin_ref"] = _fn179
_fn180 = R.fn("is_user_fn", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name", "ctx"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            do return R.call(_fn177, R.get(v_ctx, R.num("0")), v_name) end
            do return R.None end
        end
    end
    error("no matching clause for is_user_fn")
end)
    _mod5["is_user_fn"] = _fn180
_fn181 = R.fn("add_local_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"out", "name"},false,false) then
            local v_out = R.patternArg(A,K,0, "out")
            local v_name = R.patternArg(A,K,1, "name")
            if (not R.call(_fn177, v_out, v_name)) then
                do local unused = R.call(P["push_back"], v_out, v_name) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for add_local_name")
end)
    _mod5["add_local_name"] = _fn181
_fn182 = R.fn("collect_pat_locals", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat", "out"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_out = R.patternArg(A,K,1, "out")
            local v_tag = R.get(v_pat, R.num("0"))
            if R.bin("==", v_tag, "pann") then
                do local unused = R.call(_fn182, R.get(v_pat, R.num("1")), v_out) end
            elseif R.bin("==", v_tag, "pvar") then
                do local unused = R.call(_fn181, v_out, R.get(v_pat, R.num("1"))) end
            elseif R.bin("==", v_tag, "plist") then
                for _item in R.iter(R.get(v_pat, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(_fn182, v_item, v_out) end
                end
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_rest = _item
                    do local unused = R.call(_fn182, v_rest, v_out) end
                end
            elseif R.bin("==", v_tag, "ptag") then
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_item = _item
                    do local unused = R.call(_fn182, v_item, v_out) end
                end
            elseif R.bin("==", v_tag, "ptuple") then
                for _item in R.iter(R.get(v_pat, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(_fn182, v_item, v_out) end
                end
            elseif R.bin("==", v_tag, "pmap") then
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_key = _item
                    do local unused = R.call(_fn183, v_key, v_out) end
                end
                for _item in R.iter(R.get(v_pat, R.num("3"))) do
                    local v_child = _item
                    do local unused = R.call(_fn182, v_child, v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_pat_locals")
end)
    _mod5["collect_pat_locals"] = _fn182
_fn183 = R.fn("collect_expr_locals", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "out"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_out = R.patternArg(A,K,1, "out")
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "closure") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_p = _item
                    do local unused = R.call(_fn182, v_p, v_out) end
                end
                if (R.bin(">", R.call(P["len"], v_node), R.num("3")) and R.bin(">", R.call(P["len"], R.get(v_node, R.num("3"))), R.num("0"))) then
                    do local unused = R.call(_fn182, R.get(v_node, R.num("3")), v_out) end
                end
                if (R.bin(">", R.call(P["len"], v_node), R.num("4")) and R.bin(">", R.call(P["len"], R.get(v_node, R.num("4"))), R.num("0"))) then
                    do local unused = R.call(_fn182, R.get(v_node, R.num("4")), v_out) end
                end
                do local unused = R.call(_fn184, R.get(v_node, R.num("2")), v_out) end
            elseif R.bin("==", v_tag, "decorate") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_d = _item
                    do local unused = R.call(_fn183, v_d, v_out) end
                end
                do local unused = R.call(_fn183, R.get(v_node, R.num("2")), v_out) end
            elseif R.bin("==", v_tag, "ifexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_br = _item
                    do local unused = R.call(_fn183, R.get(v_br, R.num("0")), v_out) end
                    do local unused = R.call(_fn184, R.get(v_br, R.num("1")), v_out) end
                end
                do local unused = R.call(_fn184, R.get(v_node, R.num("2")), v_out) end
            elseif R.bin("==", v_tag, "matchexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_sub = _item
                    do local unused = R.call(_fn183, v_sub, v_out) end
                end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_arm = _item
                    do local unused = R.call(_fn182, R.get(v_arm, R.num("0")), v_out) end
                    for _item in R.iter(R.get(v_arm, R.num("1"))) do
                        local v_g = _item
                        do local unused = R.call(_fn183, v_g, v_out) end
                    end
                    do local unused = R.call(_fn184, R.get(v_arm, R.num("2")), v_out) end
                end
            elseif R.bin("==", v_tag, "loopexpr") then
                do local unused = R.call(_fn183, R.get(v_node, R.num("2")), v_out) end
                if R.bin(">", R.call(P["len"], R.get(v_node, R.num("3"))), R.num("0")) then
                    do local unused = R.call(_fn182, R.get(v_node, R.num("3")), v_out) end
                end
                if R.bin(">", R.call(P["len"], R.get(v_node, R.num("4"))), R.num("0")) then
                    do local unused = R.call(_fn183, R.get(v_node, R.num("4")), v_out) end
                end
                do local unused = R.call(_fn184, R.get(v_node, R.num("5")), v_out) end
            elseif R.bin("==", v_tag, "call") then
                do local unused = R.call(_fn183, R.get(v_node, R.num("1")), v_out) end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    do local unused = R.call(_fn183, v_a, v_out) end
                end
            elseif R.bin("==", v_tag, "field") then
                do local unused = R.call(_fn183, R.get(v_node, R.num("1")), v_out) end
            elseif R.bin("==", v_tag, "index") then
                do local unused = R.call(_fn183, R.get(v_node, R.num("1")), v_out) end
                do local unused = R.call(_fn183, R.get(v_node, R.num("2")), v_out) end
            elseif (R.bin("==", v_tag, "list") or R.bin("==", v_tag, "tuple")) then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_x = _item
                    do local unused = R.call(_fn183, v_x, v_out) end
                end
            elseif R.bin("==", v_tag, "maplit") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_k = _item
                    do local unused = R.call(_fn183, v_k, v_out) end
                end
                for _item in R.iter(R.get(v_node, R.num("3"))) do
                    local v_v = _item
                    do local unused = R.call(_fn183, v_v, v_out) end
                end
            elseif R.bin("==", v_tag, "unary") then
                do local unused = R.call(_fn183, R.get(v_node, R.num("2")), v_out) end
            elseif R.bin("==", v_tag, "binary") then
                do local unused = R.call(_fn183, R.get(v_node, R.num("2")), v_out) end
                do local unused = R.call(_fn183, R.get(v_node, R.num("3")), v_out) end
            elseif R.bin("==", v_tag, "propagate") then
                do local unused = R.call(_fn183, R.get(v_node, R.num("1")), v_out) end
            elseif R.bin("==", v_tag, "tag") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    do local unused = R.call(_fn183, v_a, v_out) end
                end
            elseif R.bin("==", v_tag, "spawn") then
                do local unused = R.call(_fn183, R.get(v_node, R.num("1")), v_out) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_expr_locals")
end)
    _mod5["collect_expr_locals"] = _fn183
_fn184 = R.fn("collect_stmt_locals", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "out"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_out = R.patternArg(A,K,1, "out")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                local v_tag = R.get(v_st, R.num("0"))
                if R.bin("==", v_tag, "decl") then
                    do local unused = R.call(_fn181, v_out, R.get(v_st, R.num("1"))) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "decl_typed") then
                    do local unused = R.call(_fn181, v_out, R.get(v_st, R.num("1"))) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("3")), v_out) end
                elseif R.bin("==", v_tag, "destructure") then
                    do local unused = R.call(_fn182, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "labeled") then
                    do local unused = R.call(_fn184, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "assign") then
                    if R.bin("==", R.get(R.get(v_st, R.num("1")), R.num("0")), "var") then
                        do local unused = R.call(_fn181, v_out, R.get(R.get(v_st, R.num("1")), R.num("1"))) end
                    end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "expr") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "return") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "break_value") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "send") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "yield") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "if") then
                    for _item in R.iter(R.get(v_st, R.num("1"))) do
                        local v_br = _item
                        do local unused = R.call(_fn183, R.get(v_br, R.num("0")), v_out) end
                        do local unused = R.call(_fn184, R.get(v_br, R.num("1")), v_out) end
                    end
                    do local unused = R.call(_fn184, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "while") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(_fn184, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "for") then
                    do local unused = R.call(_fn182, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                    do local unused = R.call(_fn184, R.get(v_st, R.num("3")), v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_stmt_locals")
end)
    _mod5["collect_stmt_locals"] = _fn184
_fn185 = R.fn("collect_actor_stmt_locals", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "states", "out"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_states = R.patternArg(A,K,1, "states")
            local v_out = R.patternArg(A,K,2, "out")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                local v_tag = R.get(v_st, R.num("0"))
                if R.bin("==", v_tag, "decl") then
                    do local unused = R.call(_fn181, v_out, R.get(v_st, R.num("1"))) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "decl_typed") then
                    do local unused = R.call(_fn181, v_out, R.get(v_st, R.num("1"))) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("3")), v_out) end
                elseif R.bin("==", v_tag, "destructure") then
                    do local unused = R.call(_fn182, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "labeled") then
                    do local unused = R.call(_fn185, R.get(v_st, R.num("2")), v_states, v_out) end
                elseif R.bin("==", v_tag, "assign") then
                    if (R.bin("==", R.get(R.get(v_st, R.num("1")), R.num("0")), "var") and (not R.call(_fn177, v_states, R.get(R.get(v_st, R.num("1")), R.num("1"))))) then
                        do local unused = R.call(_fn181, v_out, R.get(R.get(v_st, R.num("1")), R.num("1"))) end
                    end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "expr") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "return") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "break_value") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "send") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                elseif R.bin("==", v_tag, "yield") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                elseif R.bin("==", v_tag, "if") then
                    for _item in R.iter(R.get(v_st, R.num("1"))) do
                        local v_br = _item
                        do local unused = R.call(_fn183, R.get(v_br, R.num("0")), v_out) end
                        do local unused = R.call(_fn185, R.get(v_br, R.num("1")), v_states, v_out) end
                    end
                    do local unused = R.call(_fn185, R.get(v_st, R.num("2")), v_states, v_out) end
                elseif R.bin("==", v_tag, "while") then
                    do local unused = R.call(_fn183, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(_fn185, R.get(v_st, R.num("2")), v_states, v_out) end
                elseif R.bin("==", v_tag, "for") then
                    do local unused = R.call(_fn182, R.get(v_st, R.num("1")), v_out) end
                    do local unused = R.call(_fn183, R.get(v_st, R.num("2")), v_out) end
                    do local unused = R.call(_fn185, R.get(v_st, R.num("3")), v_states, v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_actor_stmt_locals")
end)
    _mod5["collect_actor_stmt_locals"] = _fn185
_fn186 = R.fn("copy_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_out = R.list()
            for _item in R.iter(v_items) do
                local v_item = _item
                do local unused = R.call(P["push_back"], v_out, v_item) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for copy_list")
end)
    _mod5["copy_list"] = _fn186
_fn187 = R.fn("ctx_extra", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "idx"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_idx = R.patternArg(A,K,1, "idx")
            if R.bin(">", R.call(P["len"], v_ctx), v_idx) then
                do return R.get(v_ctx, v_idx) end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ctx_extra")
end)
    _mod5["ctx_extra"] = _fn187
_fn188 = R.fn("var_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            if (R.bin(">", R.call(P["len"], v_name), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.num("1"), R.num("1")), "$")) then
                do return R.bin("+", "priv_", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.num("2"), R.call(P["len"], v_name))) end
            end
            do return v_name end
            do return R.None end
        end
    end
    error("no matching clause for var_name")
end)
    _mod5["var_name"] = _fn188
_fn189 = R.fn("is_private_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return (R.bin(">", R.call(P["len"], v_name), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.num("1"), R.num("1")), "$")) end
            do return R.None end
        end
    end
    error("no matching clause for is_private_name")
end)
    _mod5["is_private_name"] = _fn189
_fn190 = R.fn("lookup_binding", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "name"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_name = R.patternArg(A,K,1, "name")
            if R.bin("<=", R.call(P["len"], v_ctx), R.num("10")) then
                do return "" end
            end
            local v_items = R.get(v_ctx, R.num("10"))
            local v_i = R.bin("-", R.call(P["len"], v_items), R.num("1"))
            while R.bin(">=", v_i, R.num("0")) do
                if R.bin("==", R.get(R.get(v_items, v_i), R.num("0")), v_name) then
                    do return R.get(R.get(v_items, v_i), R.num("1")) end
                end
                v_i = R.bin("-", v_i, R.num("1"))
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for lookup_binding")
end)
    _mod5["lookup_binding"] = _fn190
_fn191 = R.fn("add_binding", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "name", "expr"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_name = R.patternArg(A,K,1, "name")
            local v_expr = R.patternArg(A,K,2, "expr")
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("10")), R.list(v_name, v_expr)) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for add_binding")
end)
    _mod5["add_binding"] = _fn191
_fn192 = R.fn("prealloc_get", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "name"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_name = R.patternArg(A,K,1, "name")
            if R.bin("<=", R.call(P["len"], v_ctx), R.num("12")) then
                do return "" end
            end
            for _item in R.iter(R.get(v_ctx, R.num("12"))) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_name) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for prealloc_get")
end)
    _mod5["prealloc_get"] = _fn192
_fn193 = R.fn("prealloc_add", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "name", "expr"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_name = R.patternArg(A,K,1, "name")
            local v_expr = R.patternArg(A,K,2, "expr")
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("12")), R.list(v_name, v_expr)) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for prealloc_add")
end)
    _mod5["prealloc_add"] = _fn193
_fn194 = R.fn("fresh_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "prefix"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_prefix = R.patternArg(A,K,1, "prefix")
            local v_counter = R.get(v_ctx, R.num("11"))
            local v_id = R.get(v_counter, R.num("0"))
            R.set(v_counter, R.num("0"), R.bin("+", v_id, R.num("1")))
            do return R.bin("+", R.bin("+", "_", v_prefix), R.call(R["str"], v_id)) end
            do return R.None end
        end
    end
    error("no matching clause for fresh_name")
end)
    _mod5["fresh_name"] = _fn194
_fn195 = R.fn("ctx_exports", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            if R.bin(">", R.call(P["len"], v_ctx), R.num("17")) then
                do return R.get(v_ctx, R.num("17")) end
            end
            do return R.map("",{}) end
            do return R.None end
        end
    end
    error("no matching clause for ctx_exports")
end)
    _mod5["ctx_exports"] = _fn195
_fn196 = R.fn("child_ctx", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "extra"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_extra = R.patternArg(A,K,1, "extra")
            local v_names = R.call(_fn186, R.call(_fn187, v_ctx, R.num("5")))
            for _item in R.iter(v_extra) do
                local v_n = _item
                do local unused = R.call(_fn181, v_names, v_n) end
            end
            local v_labels = R.call(_fn186, R.call(_fn187, v_ctx, R.num("6")))
            local v_states = R.list()
            if R.bin(">", R.call(P["len"], R.call(_fn187, v_ctx, R.num("16"))), R.num("0")) then
                v_states = R.call(_fn186, R.call(_fn187, v_ctx, R.num("16")))
            end
            do return R.list(R.get(v_ctx, R.num("0")), R.get(v_ctx, R.num("1")), R.get(v_ctx, R.num("2")), R.get(v_ctx, R.num("3")), R.get(v_ctx, R.num("4")), v_names, v_labels, R.call(_fn186, R.call(_fn187, v_ctx, R.num("7"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("8"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("9"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("10"))), R.call(_fn187, v_ctx, R.num("11")), R.call(_fn186, R.call(_fn187, v_ctx, R.num("12"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("13"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("14"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("15"))), v_states, R.call(_fn195, v_ctx)) end
            do return R.None end
        end
    end
    error("no matching clause for child_ctx")
end)
    _mod5["child_ctx"] = _fn196
_fn197 = R.fn("child_label_ctx", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "label"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_label = R.patternArg(A,K,1, "label")
            local v_labels = R.call(_fn186, R.call(_fn187, v_ctx, R.num("6")))
            do local unused = R.call(P["push_back"], v_labels, v_label) end
            local v_names = R.call(_fn186, R.call(_fn187, v_ctx, R.num("5")))
            local v_states = R.list()
            if R.bin(">", R.call(P["len"], R.call(_fn187, v_ctx, R.num("16"))), R.num("0")) then
                v_states = R.call(_fn186, R.call(_fn187, v_ctx, R.num("16")))
            end
            do return R.list(R.get(v_ctx, R.num("0")), R.get(v_ctx, R.num("1")), R.get(v_ctx, R.num("2")), R.get(v_ctx, R.num("3")), R.get(v_ctx, R.num("4")), v_names, v_labels, R.call(_fn186, R.call(_fn187, v_ctx, R.num("7"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("8"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("9"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("10"))), R.call(_fn187, v_ctx, R.num("11")), R.call(_fn186, R.call(_fn187, v_ctx, R.num("12"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("13"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("14"))), R.call(_fn186, R.call(_fn187, v_ctx, R.num("15"))), v_states, R.call(_fn195, v_ctx)) end
            do return R.None end
        end
    end
    error("no matching clause for child_label_ctx")
end)
    _mod5["child_label_ctx"] = _fn197
_fn198 = R.fn("actor_state_read", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return R.bin("+", R.bin("+", "R.get(_state, R.atom(", R.call(_fn204, v_name)), "))") end
            do return R.None end
        end
    end
    error("no matching clause for actor_state_read")
end)
    _mod5["actor_state_read"] = _fn198
_fn199 = R.fn("actor_state_present", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "name"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_name = R.patternArg(A,K,1, "name")
            if (R.bin(">", R.call(P["len"], v_ctx), R.num("16")) and R.call(_fn177, R.get(v_ctx, R.num("16")), v_name)) then
                do return true end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for actor_state_present")
end)
    _mod5["actor_state_present"] = _fn199
_fn200 = R.fn("actor_state_names", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"states"},false,false) then
            local v_states = R.patternArg(A,K,0, "states")
            local v_out = R.list()
            for _item in R.iter(v_states) do
                local v_st = _item
                do local unused = R.call(P["push_back"], v_out, R.get(v_st, R.num("0"))) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for actor_state_names")
end)
    _mod5["actor_state_names"] = _fn200
_fn201 = R.fn("label_present", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "label"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_label = R.patternArg(A,K,1, "label")
            if R.bin("<=", R.call(P["len"], v_ctx), R.num("6")) then
                do return false end
            end
            for _item in R.iter(R.get(v_ctx, R.num("6"))) do
                local v_item = _item
                if R.bin("==", v_item, v_label) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for label_present")
end)
    _mod5["label_present"] = _fn201
_fn202 = R.fn("alias_target", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name", "ctx"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            for _item in R.iter(R.get(v_ctx, R.num("4"))) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_name) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            for _item in R.iter(R.get(v_ctx, R.num("1"))) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_name) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for alias_target")
end)
    _mod5["alias_target"] = _fn202
_fn203 = R.fn("module_field_target", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "field", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_field = R.patternArg(A,K,1, "field")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            for _item in R.iter(R.get(v_ctx, R.num("2"))) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_root) then
                    if R.call(_fn177, R.get(v_pair, R.num("1")), v_field) then
                        do return R.bin("+", R.bin("+", R.bin("+", "simp_", v_root), "__"), v_field) end
                    end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for module_field_target")
end)
    _mod5["module_field_target"] = _fn203
_fn204 = R.fn("lua_quote", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_parts = R.list()
            do local unused = R.call(P["push_back"], v_parts, "\"") end
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if R.bin("==", v_c, R.num("34")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\\"") end
                elseif R.bin("==", v_c, R.num("92")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\\\") end
                elseif R.bin("==", v_c, R.num("10")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\n") end
                elseif R.bin("==", v_c, R.num("13")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\r") end
                elseif R.bin("==", v_c, R.num("9")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\t") end
                else
                    do local unused = R.call(P["push_back"], v_parts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, v_i)) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do local unused = R.call(P["push_back"], v_parts, "\"") end
            do return R.call(P["join"], v_parts, "") end
            do return R.None end
        end
    end
    error("no matching clause for lua_quote")
end)
    _mod5["lua_quote"] = _fn204
_fn205 = R.fn("trim_text", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_a = R.num("1")
            local v_b = R.call(P["len"], v_s)
            while (R.bin("<=", v_a, v_b) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("13")))) do
                v_a = R.bin("+", v_a, R.num("1"))
            end
            while (R.bin(">=", v_b, v_a) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("13")))) do
                v_b = R.bin("-", v_b, R.num("1"))
            end
            if R.bin("<", v_b, v_a) then
                do return "" end
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_a, v_b) end
            do return R.None end
        end
    end
    error("no matching clause for trim_text")
end)
    _mod5["trim_text"] = _fn205
_fn206 = R.fn("interpolation_end", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"raw", "open_at", "last"},false,false) then
            local v_raw = R.patternArg(A,K,0, "raw")
            local v_open_at = R.patternArg(A,K,1, "open_at")
            local v_last = R.patternArg(A,K,2, "last")
            local v_depth = R.num("1")
            local v_j = R.bin("+", v_open_at, R.num("1"))
            local v_quote = R.num("0")
            while R.bin("<=", v_j, v_last) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, v_j)
                if R.bin("!=", v_quote, R.num("0")) then
                    if R.bin("==", v_c, R.num("92")) then
                        v_j = R.bin("+", v_j, R.num("2"))
                    elseif R.bin("==", v_c, v_quote) then
                        v_quote = R.num("0")
                        v_j = R.bin("+", v_j, R.num("1"))
                    else
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                elseif (R.bin("==", v_c, R.num("34")) or R.bin("==", v_c, R.num("96"))) then
                    v_quote = v_c
                    v_j = R.bin("+", v_j, R.num("1"))
                elseif R.bin("==", v_c, R.num("123")) then
                    v_depth = R.bin("+", v_depth, R.num("1"))
                    v_j = R.bin("+", v_j, R.num("1"))
                elseif R.bin("==", v_c, R.num("125")) then
                    v_depth = R.bin("-", v_depth, R.num("1"))
                    if R.bin("==", v_depth, R.num("0")) then
                        do return v_j end
                    end
                    v_j = R.bin("+", v_j, R.num("1"))
                else
                    v_j = R.bin("+", v_j, R.num("1"))
                end
            end
            do local unused = R.call(R.field(_mod1, "fail"), "unterminated string interpolation") end
            do return v_last end
            do return R.None end
        end
    end
    error("no matching clause for interpolation_end")
end)
    _mod5["interpolation_end"] = _fn206
_fn207 = R.fn("normalize_triple_content", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"body"},false,false) then
            local v_body = R.patternArg(A,K,0, "body")
            local v_has_nl = false
            local v_k = R.num("1")
            local v_n = R.call(P["len"], v_body)
            while R.bin("<=", v_k, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_body, v_k)
                if (R.bin("==", v_c, R.num("10")) or R.bin("==", v_c, R.num("13"))) then
                    v_has_nl = true
                end
                v_k = R.bin("+", v_k, R.num("1"))
            end
            local v_parts = R.list()
            local v_start = R.num("1")
            local v_i = R.num("1")
            while true do
                local v_j = v_start
                while (R.bin("<=", v_j, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_body, v_j), R.num("10"))) do
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                local v_line_end = R.bin("-", v_j, R.num("1"))
                if (R.bin(">=", v_line_end, v_start) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_body, v_line_end), R.num("13"))) then
                    v_line_end = R.bin("-", v_line_end, R.num("1"))
                end
                local v_from = v_start
                if v_has_nl then
                    local v_t = v_start
                    while (R.bin("<=", v_t, v_line_end) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_body, v_t), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_body, v_t), R.num("9")))) do
                        v_t = R.bin("+", v_t, R.num("1"))
                    end
                    if (R.bin("<=", v_t, v_line_end) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_body, v_t), R.num("124"))) then
                        v_from = R.bin("+", v_t, R.num("1"))
                    end
                end
                do local unused = R.call(P["push_back"], v_parts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_body, v_from, v_line_end)) end
                if R.bin(">", v_j, v_n) then
                    do break end
                end
                do local unused = R.call(P["push_back"], v_parts, "\n") end
                v_start = R.bin("+", v_j, R.num("1"))
            end
            do return R.call(P["join"], v_parts, "") end
            do return R.None end
        end
    end
    error("no matching clause for normalize_triple_content")
end)
    _mod5["normalize_triple_content"] = _fn207
_fn208 = R.fn("cg_string_content", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"content", "ctx"},false,false) then
            local v_content = R.patternArg(A,K,0, "content")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_last = R.call(P["len"], v_content)
            local v_parts = R.list()
            local v_buf = R.list()
            local v_i = R.num("1")
            while R.bin("<=", v_i, v_last) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_content, v_i)
                if R.bin("==", v_c, R.num("92")) then
                    if R.bin(">", R.bin("+", v_i, R.num("1")), v_last) then
                        do local unused = R.call(R.field(_mod1, "fail"), "unterminated string escape") end
                    end
                    local v_n = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_content, R.bin("+", v_i, R.num("1")))
                    if R.bin("==", v_n, R.num("110")) then
                        do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("10"))) end
                    elseif R.bin("==", v_n, R.num("116")) then
                        do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("9"))) end
                    elseif R.bin("==", v_n, R.num("114")) then
                        do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("13"))) end
                    elseif ((((((R.bin("==", v_n, R.num("92")) or R.bin("==", v_n, R.num("34"))) or R.bin("==", v_n, R.num("39"))) or R.bin("==", v_n, R.num("123"))) or R.bin("==", v_n, R.num("125"))) or R.bin("==", v_n, R.num("36"))) or R.bin("==", v_n, R.num("35"))) then
                        do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "char", v_char, v_n)) end
                    else
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "invalid string escape near ", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_content, v_i, R.bin("+", v_i, R.num("1"))))) end
                    end
                    v_i = R.bin("+", v_i, R.num("2"))
                elseif (R.bin("==", v_c, R.num("123")) or (((R.bin("==", v_c, R.num("36")) or R.bin("==", v_c, R.num("35"))) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_last)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_content, R.bin("+", v_i, R.num("1"))), R.num("123")))) then
                    local v_open_at = v_i
                    if (R.bin("==", v_c, R.num("36")) or R.bin("==", v_c, R.num("35"))) then
                        v_open_at = R.bin("+", v_i, R.num("1"))
                    end
                    if R.bin(">", R.call(P["len"], v_buf), R.num("0")) then
                        do local unused = R.call(P["push_back"], v_parts, R.call(_fn204, R.call(P["join"], v_buf, ""))) end
                        v_buf = R.list()
                    end
                    local v_close_at = R.call(_fn206, v_content, v_open_at, v_last)
                    local v_frag = R.call(_fn205, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_content, R.bin("+", v_open_at, R.num("1")), R.bin("-", v_close_at, R.num("1"))))
                    if R.bin("==", v_frag, "") then
                        do local unused = R.call(R.field(_mod1, "fail"), "empty string interpolation") end
                    end
                    local v_toks = R.call(R.field(_mod2, "lex"), v_frag)
                    local v_frag_ps = R.list(v_toks, R.num("0"), false, R.list())
                    local v_expr_node = R.call(R.field(_mod1, "parse_expr"), v_frag_ps)
                    do local unused = R.call(P["push_back"], v_parts, R.bin("+", R.bin("+", "R.str(", R.call(_fn214, v_expr_node, v_ctx)), ")")) end
                    v_i = R.bin("+", v_close_at, R.num("1"))
                else
                    do local unused = R.call(P["push_back"], v_buf, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_content, v_i, v_i)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            if R.bin(">", R.call(P["len"], v_buf), R.num("0")) then
                do local unused = R.call(P["push_back"], v_parts, R.call(_fn204, R.call(P["join"], v_buf, ""))) end
            end
            if R.bin("==", R.call(P["len"], v_parts), R.num("0")) then
                do return "\"\"" end
            end
            if R.bin("==", R.call(P["len"], v_parts), R.num("1")) then
                do return R.get(v_parts, R.num("0")) end
            end
            do return R.bin("+", R.bin("+", "(", R.call(P["join"], v_parts, " .. ")), ")") end
            do return R.None end
        end
    end
    error("no matching clause for cg_string_content")
end)
    _mod5["cg_string_content"] = _fn208
_fn209 = R.fn("cg_string", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"raw", "ctx"},false,false) then
            local v_raw = R.patternArg(A,K,0, "raw")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            if (R.bin(">=", R.call(P["len"], v_raw), R.num("6")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, R.num("1"), R.num("3")), "\"\"\"")) then
                local v_body = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, R.num("4"), R.bin("-", R.call(P["len"], v_raw), R.num("3")))
                do return R.call(_fn208, R.call(_fn207, v_body), v_ctx) end
            end
            do return R.call(_fn208, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, R.num("2"), R.bin("-", R.call(P["len"], v_raw), R.num("1"))), v_ctx) end
            do return R.None end
        end
    end
    error("no matching clause for cg_string")
end)
    _mod5["cg_string"] = _fn209
_fn210 = R.fn("spaces", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"level"},false,false) then
            local v_level = R.patternArg(A,K,0, "level")
            local v_parts = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, v_level) do
                do local unused = R.call(P["push_back"], v_parts, "    ") end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.call(P["join"], v_parts, "") end
            do return R.None end
        end
    end
    error("no matching clause for spaces")
end)
    _mod5["spaces"] = _fn210
_fn211 = R.fn("cg_closure_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "body", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_body = R.patternArg(A,K,1, "body")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_body)) do
                local v_st = R.get(v_body, v_i)
                if (R.bin("==", v_i, R.bin("-", R.call(P["len"], v_body), R.num("1"))) and R.bin("==", R.get(v_st, R.num("0")), "expr")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.call(_fn210, v_level), "do return "), R.call(_fn214, R.get(v_st, R.num("1")), v_ctx)), " end")) end
                else
                    do local unused = R.call(_fn228, v_lines, v_st, v_level, v_ctx) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.call(_fn210, v_level), "do return R.None end")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_closure_body")
end)
    _mod5["cg_closure_body"] = _fn211
_fn212 = R.fn("cg_closure", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_params = R.get(v_node, R.num("1"))
            local v_body = R.get(v_node, R.num("2"))
            local v_rest = R.list()
            local v_kw = R.list()
            if R.bin(">", R.call(P["len"], v_node), R.num("3")) then
                v_rest = R.get(v_node, R.num("3"))
            end
            if R.bin(">", R.call(P["len"], v_node), R.num("4")) then
                v_kw = R.get(v_node, R.num("4"))
            end
            local v_extra = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(_fn182, v_p, v_extra) end
            end
            if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                do local unused = R.call(_fn182, v_rest, v_extra) end
            end
            if R.bin(">", R.call(P["len"], v_kw), R.num("0")) then
                do local unused = R.call(_fn182, v_kw, v_extra) end
            end
            do local unused = R.call(_fn184, v_body, v_extra) end
            local v_cctx = R.call(_fn196, v_ctx, v_extra)
            R.set(v_cctx, R.num("7"), R.list())
            R.set(v_cctx, R.num("8"), R.list())
            local v_names = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(P["push_back"], v_names, R.call(_fn235, v_p)) end
            end
            local v_spec = R.bin("+", R.bin("+", "{", R.call(P["join"], v_names, ", ")), "}")
            local v_conds = R.list()
            local v_binds = R.list()
            local v_seen = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_params)) do
                local v_pname = R.call(_fn235, R.get(v_params, v_i))
                local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_i)), ", "), v_pname), ")")
                local v_res = R.call(_fn236, R.get(v_params, v_i), v_val, v_seen, v_cctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            local v_has_rest = "false"
            if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                v_has_rest = "true"
            end
            local v_has_kw = "false"
            if R.bin(">", R.call(P["len"], v_kw), R.num("0")) then
                v_has_kw = "true"
            end
            if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                local v_res = R.call(_fn236, v_rest, R.bin("+", R.bin("+", "R.patternRest(A,", R.call(R["str"], R.call(P["len"], v_params))), ")"), v_seen, v_cctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
            end
            if R.bin(">", R.call(P["len"], v_kw), R.num("0")) then
                local v_res = R.call(_fn236, v_kw, R.bin("+", R.bin("+", "R.patternKeys(K,", v_spec), ")"), v_seen, v_cctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
            end
            local v_cond = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArgs(A,K,", v_spec), ","), v_has_rest), ","), v_has_kw), ")")
            if R.bin(">", R.call(P["len"], v_conds), R.num("0")) then
                v_cond = R.bin("+", R.bin("+", v_cond, " and "), R.call(P["join"], v_conds, " and "))
            end
            local v_lines = R.list(R.bin("+", R.bin("+", "R.fn(", R.call(_fn204, "<closure>")), ",function(...) local A,K=R.args(...)"))
            do local unused = R.call(P["push_back"], v_lines, "    local G={}") end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    if ", v_cond), " then")) end
            for _item in R.iter(v_binds) do
                local v_b = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", "        ", v_b)) end
            end
            do local unused = R.call(_fn211, v_lines, v_body, R.num("3"), v_cctx) end
            do local unused = R.call(P["push_back"], v_lines, "    end") end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    error(", R.call(_fn204, "no matching clause for <closure>")), ")")) end
            do local unused = R.call(P["push_back"], v_lines, "end)") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_closure")
end)
    _mod5["cg_closure"] = _fn212
_fn213 = R.fn("cg_args", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"args", "ctx"},false,false) then
            local v_args = R.patternArg(A,K,0, "args")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            if R.bin("==", R.call(P["len"], v_args), R.num("0")) then
                do return "" end
            end
            local v_parts = R.list()
            for _item in R.iter(v_args) do
                local v_a = _item
                local v_tag = R.get(v_a, R.num("0"))
                if R.bin("==", v_tag, "spread") then
                    do local unused = R.call(P["push_back"], v_parts, R.bin("+", R.bin("+", "R.spread(", R.call(_fn214, R.get(v_a, R.num("1")), v_ctx)), ")")) end
                elseif R.bin("==", v_tag, "kwspread") then
                    do local unused = R.call(P["push_back"], v_parts, R.bin("+", R.bin("+", "R.kw(", R.call(_fn214, R.get(v_a, R.num("1")), v_ctx)), ")")) end
                elseif R.bin("==", v_tag, "named") then
                    do local unused = R.call(P["push_back"], v_parts, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.named(", R.call(_fn204, R.get(v_a, R.num("1")))), ", "), R.call(_fn214, R.get(v_a, R.num("2")), v_ctx)), ")")) end
                else
                    do local unused = R.call(P["push_back"], v_parts, R.call(_fn214, v_a, v_ctx)) end
                end
            end
            do return R.bin("+", ", ", R.call(P["join"], v_parts, ", ")) end
            do return R.None end
        end
    end
    error("no matching clause for cg_args")
end)
    _mod5["cg_args"] = _fn213
_fn214 = R.fn("cg_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_info = R.call(R.field(_mod1, "node_error"), v_node)
            if R.bin(">", R.call(P["len"], v_info), R.num("0")) then
                do return R.call(_fn175, R.get(v_info, R.num("0")), R.get(v_info, R.num("1"))) end
            end
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "num") then
                do return R.bin("+", R.bin("+", "R.num(", R.call(_fn204, R.get(v_node, R.num("1")))), ")") end
            end
            if R.bin("==", v_tag, "str") then
                local v_raw = R.get(v_node, R.num("1"))
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, R.num("1"), R.num("1")), "`") then
                    local v_inner = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_raw, R.num("2"), R.bin("-", R.call(P["len"], v_raw), R.num("1")))
                    do return R.call(_fn204, v_inner) end
                end
                do return R.call(_fn209, v_raw, v_ctx) end
            end
            if R.bin("==", v_tag, "bool") then
                do return R.get(v_node, R.num("1")) end
            end
            if R.bin("==", v_tag, "none") then
                do return "R.None" end
            end
            if R.bin("==", v_tag, "atom") then
                do return R.bin("+", R.bin("+", "R.atom(", R.call(_fn204, R.get(v_node, R.num("1")))), ")") end
            end
            if R.bin("==", v_tag, "var") then
                local v_name = R.get(v_node, R.num("1"))
                if (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(_fn177, R.get(v_ctx, R.num("5")), v_name)) then
                    do return R.bin("+", "v_", R.call(_fn188, v_name)) end
                end
                local v_bound = R.call(_fn190, v_ctx, v_name)
                if R.bin("!=", v_bound, "") then
                    do return v_bound end
                end
                local v_alias = R.call(_fn202, v_name, v_ctx)
                if R.bin("!=", v_alias, "") then
                    do return v_alias end
                end
                if R.call(_fn180, v_name, v_ctx) then
                    do return R.bin("+", "simp_", v_name) end
                end
                if R.call(_fn178, v_name) then
                    do return R.call(_fn179, v_name) end
                end
                if R.call(_fn177, R.list("chan", "channel", "send", "recv", "receive", "close", "select", "go"), v_name) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "old goroutine builtin removed: ", v_name)) end
                end
                do return R.bin("+", "v_", R.call(_fn188, v_name)) end
            end
            if R.bin("==", v_tag, "list") then
                local v_items = R.get(v_node, R.num("1"))
                local v_parts = R.list()
                for _item in R.iter(v_items) do
                    local v_x = _item
                    do local unused = R.call(P["push_back"], v_parts, R.call(_fn214, v_x, v_ctx)) end
                end
                do return R.bin("+", R.bin("+", "R.list(", R.call(P["join"], v_parts, ", ")), ")") end
            end
            if R.bin("==", v_tag, "tuple") then
                local v_items = R.get(v_node, R.num("1"))
                local v_parts = R.list()
                for _item in R.iter(v_items) do
                    local v_x = _item
                    do local unused = R.call(P["push_back"], v_parts, R.call(_fn214, v_x, v_ctx)) end
                end
                do return R.bin("+", R.bin("+", "R.tuple(", R.call(P["join"], v_parts, ", ")), ")") end
            end
            if R.bin("==", v_tag, "propagate") then
                do return R.bin("+", R.bin("+", "R.propagate(", R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)), ")") end
            end
            if R.bin("==", v_tag, "tag") then
                do return R.bin("+", R.bin("+", R.bin("+", "R.tag(", R.call(_fn204, R.get(v_node, R.num("1")))), R.call(_fn213, R.get(v_node, R.num("2")), v_ctx)), ")") end
            end
            if R.bin("==", v_tag, "handle") then
                do return R.call(_fn221, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "handle_multi") then
                do return R.call(_fn224, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "handle_named") then
                do return R.call(_fn225, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "spawn") then
                local v_target = R.get(v_node, R.num("1"))
                local v_reg = R.get(v_node, R.num("2"))
                local v_def = ""
                local v_args = ""
                if R.bin("==", R.get(v_target, R.num("0")), "call") then
                    v_def = R.call(_fn214, R.get(v_target, R.num("1")), v_ctx)
                    v_args = R.call(_fn213, R.get(v_target, R.num("2")), v_ctx)
                else
                    v_def = R.call(_fn214, v_target, v_ctx)
                end
                if R.bin("!=", v_reg, "") then
                    do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.actor_spawn_named(", v_def), ", "), R.call(_fn204, v_reg)), v_args), ")") end
                end
                do return R.bin("+", R.bin("+", R.bin("+", "R.actor_spawn(", v_def), v_args), ")") end
            end
            if R.bin("==", v_tag, "decorate") then
                local v_expr = R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)
                local v_decorators = R.get(v_node, R.num("1"))
                local v_i = R.bin("-", R.call(P["len"], v_decorators), R.num("1"))
                while R.bin(">=", v_i, R.num("0")) do
                    v_expr = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.call(", R.call(_fn214, R.get(v_decorators, v_i), v_ctx)), ", "), v_expr), ")")
                    v_i = R.bin("-", v_i, R.num("1"))
                end
                do return v_expr end
            end
            if R.bin("==", v_tag, "field") then
                local v_base = R.get(v_node, R.num("1"))
                if (R.bin("==", R.get(v_base, R.num("0")), "var") and (not (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(_fn177, R.get(v_ctx, R.num("5")), R.get(v_base, R.num("1")))))) then
                    local v_target = R.call(_fn203, R.get(v_base, R.num("1")), R.get(v_node, R.num("2")), v_ctx)
                    if R.bin("!=", v_target, "") then
                        do return v_target end
                    end
                end
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.field(", R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)), ", "), R.call(_fn204, R.get(v_node, R.num("2")))), ")") end
            end
            if R.bin("==", v_tag, "index") then
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)), ", "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)), ")") end
            end
            if R.bin("==", v_tag, "call") then
                local v_fn = R.get(v_node, R.num("1"))
                if R.bin("==", R.get(v_fn, R.num("0")), "field") then
                    local v_base = R.get(v_fn, R.num("1"))
                    local v_fname = R.get(v_fn, R.num("2"))
                    if (R.bin("==", R.get(v_base, R.num("0")), "var") and (not (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(_fn177, R.get(v_ctx, R.num("5")), R.get(v_base, R.num("1")))))) then
                        local v_target = R.call(_fn203, R.get(v_base, R.num("1")), v_fname, v_ctx)
                        if R.bin("!=", v_target, "") then
                            do return R.bin("+", R.bin("+", R.bin("+", "R.call(", v_target), R.call(_fn213, R.get(v_node, R.num("2")), v_ctx)), ")") end
                        end
                    end
                    local v_fallback = R.bin("+", "v_", R.call(_fn188, v_fname))
                    if (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(_fn177, R.get(v_ctx, R.num("5")), v_fname)) then
                        v_fallback = R.bin("+", "v_", R.call(_fn188, v_fname))
                    else
                        local v_bound = R.call(_fn190, v_ctx, v_fname)
                        if R.bin("!=", v_bound, "") then
                            v_fallback = v_bound
                        else
                            local v_alias = R.call(_fn202, v_fname, v_ctx)
                            if R.bin("!=", v_alias, "") then
                                v_fallback = v_alias
                            elseif R.call(_fn180, v_fname, v_ctx) then
                                v_fallback = R.bin("+", "simp_", v_fname)
                            elseif R.call(_fn178, v_fname) then
                                v_fallback = R.call(_fn179, v_fname)
                            end
                        end
                    end
                    do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.dot(", R.call(_fn214, v_base, v_ctx)), ", "), R.call(_fn204, v_fname)), ", "), v_fallback), R.call(_fn213, R.get(v_node, R.num("2")), v_ctx)), ")") end
                end
                do return R.bin("+", R.bin("+", R.bin("+", "R.call(", R.call(_fn214, v_fn, v_ctx)), R.call(_fn213, R.get(v_node, R.num("2")), v_ctx)), ")") end
            end
            if R.bin("==", v_tag, "closure") then
                do return R.call(_fn212, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "maplit") then
                local v_typ = R.get(v_node, R.num("1"))
                local v_map_keys = R.get(v_node, R.num("2"))
                local v_vals = R.get(v_node, R.num("3"))
                local v_flat = R.list()
                local v_i = R.num("0")
                while R.bin("<", v_i, R.call(P["len"], v_map_keys)) do
                    do local unused = R.call(P["push_back"], v_flat, R.call(_fn214, R.get(v_map_keys, v_i), v_ctx)) end
                    do local unused = R.call(P["push_back"], v_flat, R.call(_fn214, R.get(v_vals, v_i), v_ctx)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.map(", R.call(_fn204, v_typ)), ",{"), R.call(P["join"], v_flat, ",")), "})") end
            end
            if R.bin("==", v_tag, "ifexpr") then
                do return R.call(_fn230, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "matchexpr") then
                do return R.call(_fn231, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "loopexpr") then
                do return R.call(_fn232, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "unary") then
                local v_oper = R.get(v_node, R.num("1"))
                local v_x = R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)
                if (R.bin("==", v_oper, "not") or R.bin("==", v_oper, "!")) then
                    do return R.bin("+", R.bin("+", "(not ", v_x), ")") end
                end
                if R.bin("==", v_oper, "-") then
                    do return R.bin("+", R.bin("+", "R.neg(", v_x), ")") end
                end
                do return v_x end
            end
            if R.bin("==", v_tag, "binary") then
                local v_oper = R.get(v_node, R.num("1"))
                local v_l = R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)
                local v_r = R.call(_fn214, R.get(v_node, R.num("3")), v_ctx)
                if (R.bin("==", v_oper, "and") or R.bin("==", v_oper, "&&")) then
                    do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "(", v_l), " and "), v_r), ")") end
                end
                if (R.bin("==", v_oper, "or") or R.bin("==", v_oper, "||")) then
                    do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "(", v_l), " or "), v_r), ")") end
                end
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.bin(", R.call(_fn204, v_oper)), ", "), v_l), ", "), v_r), ")") end
            end
            do return "R.None" end
            do return R.None end
        end
    end
    error("no matching clause for cg_expr")
end)
    _mod5["cg_expr"] = _fn214
_fn215 = R.fn("cg_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "stmts", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_stmts = R.patternArg(A,K,1, "stmts")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                do local unused = R.call(_fn228, v_lines, v_st, v_level, v_ctx) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_body")
end)
    _mod5["cg_body"] = _fn215
_fn216 = R.fn("cg_target_get", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "var") then
                do return R.call(_fn214, v_node, v_ctx) end
            end
            if R.bin("==", v_tag, "field") then
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", R.call(_fn216, R.get(v_node, R.num("1")), v_ctx)), ", R.atom("), R.call(_fn204, R.get(v_node, R.num("2")))), "))") end
            end
            if R.bin("==", v_tag, "index") then
                do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", R.call(_fn216, R.get(v_node, R.num("1")), v_ctx)), ", "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)), ")") end
            end
            do local unused = R.call(R.field(_mod1, "fail"), "unsupported assignment target") end
            do return "nil" end
            do return R.None end
        end
    end
    error("no matching clause for cg_target_get")
end)
    _mod5["cg_target_get"] = _fn216
_fn217 = R.fn("actor_param_code", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"params", "ctx"},false,false) then
            local v_params = R.patternArg(A,K,0, "params")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_extra = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(_fn182, v_p, v_extra) end
            end
            local v_pctx = R.call(_fn196, v_ctx, v_extra)
            local v_names = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(P["push_back"], v_names, R.call(_fn235, v_p)) end
            end
            local v_spec = R.bin("+", R.bin("+", "{", R.call(P["join"], v_names, ", ")), "}")
            local v_conds = R.list(R.bin("+", R.bin("+", "R.patternArgs(A,K,", v_spec), ",false,false)"))
            local v_binds = R.list()
            local v_seen = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_params)) do
                local v_pname = R.call(_fn235, R.get(v_params, v_i))
                local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_i)), ", "), v_pname), ")")
                local v_res = R.call(_fn236, R.get(v_params, v_i), v_val, v_seen, v_pctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.list(R.call(P["join"], v_conds, " and "), v_binds, v_pctx) end
            do return R.None end
        end
    end
    error("no matching clause for actor_param_code")
end)
    _mod5["actor_param_code"] = _fn217
_fn218 = R.fn("cg_actor", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "node", "level", "ctx", "target"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_node = R.patternArg(A,K,1, "node")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_target = R.patternArg(A,K,4, "target")
            local v_name = R.get(v_node, R.num("1"))
            local v_params = R.get(v_node, R.num("2"))
            local v_states = R.get(v_node, R.num("3"))
            local v_handlers = R.get(v_node, R.num("4"))
            local v_p0 = R.call(_fn210, v_level)
            local v_p1 = R.call(_fn210, R.bin("+", v_level, R.num("1")))
            local v_p2 = R.call(_fn210, R.bin("+", v_level, R.num("2")))
            local v_p3 = R.call(_fn210, R.bin("+", v_level, R.num("3")))
            local v_parsed = R.call(_fn217, v_params, v_ctx)
            local v_cond = R.get(v_parsed, R.num("0"))
            local v_binds = R.get(v_parsed, R.num("1"))
            local v_pctx = R.get(v_parsed, R.num("2"))
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_p0, v_target), " = R.actor_def("), R.call(_fn204, v_name)), ", R.fn("), R.call(_fn204, R.bin("+", v_name, ".init"))), ", function(...)")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "local A,K=R.args(...)")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "do local G={}")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p1, "if "), v_cond), " then")) end
            for _item in R.iter(v_binds) do
                local v_b = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, v_b)) end
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "local _state = R.map(\"\",{})")) end
            for _item in R.iter(v_states) do
                local v_st = _item
                local v_sname = R.get(v_st, R.num("0"))
                local v_typ = R.get(v_st, R.num("1"))
                local v_val = R.call(_fn214, R.get(v_st, R.num("2")), v_pctx)
                if R.bin(">", R.call(P["len"], v_typ), R.num("0")) then
                    local v_enc = R.call(R.field(_mod4, "type_encode"), v_typ, R.call(_fn187, v_pctx, R.num("9")), R.call(_fn187, v_pctx, R.num("7")))
                    local v_disp = R.call(R.field(_mod4, "type_display"), v_typ, R.call(_fn187, v_pctx, R.num("9")), R.call(_fn187, v_pctx, R.num("7")))
                    v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.typed(", v_val), ", "), R.call(_fn204, v_enc)), ", nil, "), R.call(_fn204, v_disp)), ")")
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_p2, "R.set(_state, R.atom("), R.call(_fn204, v_sname)), "), "), v_val), ")")) end
                do local unused = R.call(_fn191, v_pctx, v_sname, R.call(_fn198, v_sname)) end
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "return _state")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "end")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "end")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p1, "error("), R.call(_fn204, R.bin("+", "no matching actor constructor for ", v_name))), ")")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p0, "end), R.fn("), R.call(_fn204, R.bin("+", v_name, ".handler"))), ", function(_state, _msg)")) end
            local v_snames = R.call(_fn200, v_states)
            local v_extra = R.list()
            for _item in R.iter(v_handlers) do
                local v_h = _item
                do local unused = R.call(_fn182, R.get(v_h, R.num("0")), v_extra) end
                if R.bin(">", R.call(P["len"], R.get(v_h, R.num("1"))), R.num("0")) then
                    do local unused = R.call(_fn183, R.get(R.get(v_h, R.num("1")), R.num("0")), v_extra) end
                end
                do local unused = R.call(_fn185, R.get(v_h, R.num("2")), v_snames, v_extra) end
            end
            local v_hctx = R.call(_fn196, v_ctx, v_extra)
            R.set(v_hctx, R.num("16"), v_snames)
            for _item in R.iter(v_snames) do
                local v_sname = _item
                do local unused = R.call(_fn191, v_hctx, v_sname, R.call(_fn198, v_sname)) end
            end
            for _item in R.iter(v_handlers) do
                local v_h = _item
                local v_pat = R.get(v_h, R.num("0"))
                local v_guard = R.get(v_h, R.num("1"))
                local v_body = R.get(v_h, R.num("2"))
                local v_seen = R.list()
                local v_pres = R.call(_fn236, v_pat, "_msg", v_seen, v_hctx)
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "do local G={}")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p1, "if "), R.get(v_pres, R.num("0"))), " then")) end
                for _item in R.iter(R.get(v_pres, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, v_b)) end
                end
                if R.bin(">", R.call(P["len"], v_guard), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p2, "if "), R.call(_fn214, R.get(v_guard, R.num("0")), v_hctx)), " then")) end
                    do local unused = R.call(_fn215, v_lines, v_body, R.bin("+", v_level, R.num("3")), v_hctx) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "do return R.None end")) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "end")) end
                else
                    do local unused = R.call(_fn215, v_lines, v_body, R.bin("+", v_level, R.num("2")), v_hctx) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "do return R.None end")) end
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "end")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "end")) end
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p1, "error("), R.call(_fn204, R.bin("+", R.bin("+", "unhandled actor message for ", v_name), ": "))), " .. R.str(_msg))")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p0, "end))")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_actor")
end)
    _mod5["cg_actor"] = _fn218
_fn219 = R.fn("cg_clause_params", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"params", "ctx"},false,false) then
            local v_params = R.patternArg(A,K,0, "params")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_names = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(P["push_back"], v_names, R.call(_fn235, v_p)) end
            end
            local v_spec = R.bin("+", R.bin("+", "{", R.call(P["join"], v_names, ", ")), "}")
            local v_conds = R.list(R.bin("+", R.bin("+", "R.patternArgs(A,K,", v_spec), ",false,false)"))
            local v_binds = R.list()
            local v_seen = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_params)) do
                local v_pname = R.call(_fn235, R.get(v_params, v_i))
                local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_i)), ", "), v_pname), ")")
                local v_res = R.call(_fn236, R.get(v_params, v_i), v_val, v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.list(R.call(P["join"], v_conds, " and "), v_binds) end
            do return R.None end
        end
    end
    error("no matching clause for cg_clause_params")
end)
    _mod5["cg_clause_params"] = _fn219
_fn220 = R.fn("cg_handler_clause", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"effect", "clause", "ctx"},false,false) then
            local v_effect = R.patternArg(A,K,0, "effect")
            local v_clause = R.patternArg(A,K,1, "clause")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            local v_op_name = R.get(v_clause, R.num("0"))
            local v_params = R.get(v_clause, R.num("1"))
            local v_guard = R.get(v_clause, R.num("2"))
            local v_body = R.get(v_clause, R.num("3"))
            local v_states = R.call(_fn187, v_ctx, R.num("16"))
            local v_extra = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(_fn182, v_p, v_extra) end
            end
            if R.bin(">", R.call(P["len"], v_guard), R.num("0")) then
                do local unused = R.call(_fn183, R.get(v_guard, R.num("0")), v_extra) end
            end
            do local unused = R.call(_fn185, v_body, v_states, v_extra) end
            local v_cctx = R.call(_fn196, v_ctx, v_extra)
            local v_parsed = R.call(_fn219, v_params, v_cctx)
            local v_cond = R.get(v_parsed, R.num("0"))
            local v_binds = R.get(v_parsed, R.num("1"))
            local v_lines = R.list(R.bin("+", R.bin("+", "R.fn(", R.call(_fn204, R.bin("+", R.bin("+", v_effect, "."), v_op_name))), ",function(_args,_k) local A,K=_args,_k"))
            do local unused = R.call(P["push_back"], v_lines, "    do local G={}") end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    if ", v_cond), " then")) end
            for _item in R.iter(v_binds) do
                local v_b = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", "        ", v_b)) end
            end
            if R.bin(">", R.call(P["len"], v_guard), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "        if ", R.call(_fn214, R.get(v_guard, R.num("0")), v_cctx)), " then")) end
                do local unused = R.call(_fn229, v_lines, v_body, R.num("3"), v_cctx) end
                do local unused = R.call(P["push_back"], v_lines, "        end") end
            else
                do local unused = R.call(_fn229, v_lines, v_body, R.num("2"), v_cctx) end
            end
            do local unused = R.call(P["push_back"], v_lines, "    end") end
            do local unused = R.call(P["push_back"], v_lines, "    end") end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    error(", R.call(_fn204, R.bin("+", R.bin("+", R.bin("+", "no matching handler clause for ", v_effect), "."), v_op_name))), ")")) end
            do local unused = R.call(P["push_back"], v_lines, "end)") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_handler_clause")
end)
    _mod5["cg_handler_clause"] = _fn220
_fn221 = R.fn("cg_handle_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_effect = R.get(v_node, R.num("1"))
            local v_clauses = R.get(v_node, R.num("2"))
            local v_body = R.get(v_node, R.num("3"))
            local v_parts = R.list()
            for _item in R.iter(v_clauses) do
                local v_cl = _item
                do local unused = R.call(P["push_back"], v_parts, R.bin("+", R.bin("+", R.bin("+", "[", R.call(_fn204, R.get(v_cl, R.num("0")))), "]="), R.call(_fn220, v_effect, v_cl, v_ctx))) end
            end
            local v_table_code = R.bin("+", R.bin("+", "{", R.call(P["join"], v_parts, ",")), "}")
            local v_states = R.call(_fn187, v_ctx, R.num("16"))
            local v_extra = R.list()
            do local unused = R.call(_fn185, v_body, v_states, v_extra) end
            local v_bctx = R.call(_fn196, v_ctx, v_extra)
            local v_lines = R.list()
            do local unused = R.call(_fn229, v_lines, v_body, R.num("1"), v_bctx) end
            local v_fn = R.bin("+", R.bin("+", "function()\n", R.call(P["join"], v_lines, "\n")), "\nend")
            do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.handle(", R.call(_fn204, v_effect)), ", "), v_table_code), ", "), v_fn), ")") end
            do return R.None end
        end
    end
    error("no matching clause for cg_handle_expr")
end)
    _mod5["cg_handle_expr"] = _fn221
_fn222 = R.fn("cg_handle_table", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"effect", "clauses", "ctx"},false,false) then
            local v_effect = R.patternArg(A,K,0, "effect")
            local v_clauses = R.patternArg(A,K,1, "clauses")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            local v_parts = R.list()
            for _item in R.iter(v_clauses) do
                local v_cl = _item
                local v_cl_eff = v_effect
                if (R.bin(">", R.call(P["len"], v_cl), R.num("4")) and R.bin("!=", R.get(v_cl, R.num("4")), "")) then
                    v_cl_eff = R.get(v_cl, R.num("4"))
                end
                if R.bin("==", v_cl_eff, v_effect) then
                    do local unused = R.call(P["push_back"], v_parts, R.bin("+", R.bin("+", R.bin("+", "[", R.call(_fn204, R.get(v_cl, R.num("0")))), "]="), R.call(_fn220, v_effect, v_cl, v_ctx))) end
                end
            end
            do return R.bin("+", R.bin("+", "{", R.call(P["join"], v_parts, ",")), "}") end
            do return R.None end
        end
    end
    error("no matching clause for cg_handle_table")
end)
    _mod5["cg_handle_table"] = _fn222
_fn223 = R.fn("cg_handler_chain", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"effects", "clauses", "ctx", "body_var"},false,false) then
            local v_effects = R.patternArg(A,K,0, "effects")
            local v_clauses = R.patternArg(A,K,1, "clauses")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            local v_body_var = R.patternArg(A,K,3, "body_var")
            if R.bin("==", R.call(P["len"], v_effects), R.num("0")) then
                do return v_body_var end
            end
            local v_expr = ""
            local v_i = R.bin("-", R.call(P["len"], v_effects), R.num("1"))
            while R.bin(">=", v_i, R.num("0")) do
                local v_eff = R.get(v_effects, v_i)
                local v_table_code = R.call(_fn222, v_eff, v_clauses, v_ctx)
                if R.bin("==", v_expr, "") then
                    v_expr = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.handle(", R.call(_fn204, v_eff)), ", "), v_table_code), ", "), v_body_var), ")")
                else
                    v_expr = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.handle(", R.call(_fn204, v_eff)), ", "), v_table_code), ", function() return "), v_expr), " end)")
                end
                v_i = R.bin("-", v_i, R.num("1"))
            end
            do return v_expr end
            do return R.None end
        end
    end
    error("no matching clause for cg_handler_chain")
end)
    _mod5["cg_handler_chain"] = _fn223
_fn224 = R.fn("cg_handle_multi_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_effects = R.get(v_node, R.num("1"))
            local v_clauses = R.get(v_node, R.num("2"))
            local v_body = R.get(v_node, R.num("3"))
            local v_states = R.call(_fn187, v_ctx, R.num("16"))
            local v_extra = R.list()
            do local unused = R.call(_fn185, v_body, v_states, v_extra) end
            local v_bctx = R.call(_fn196, v_ctx, v_extra)
            local v_lines = R.list()
            do local unused = R.call(_fn229, v_lines, v_body, R.num("1"), v_bctx) end
            local v_body_fn = R.bin("+", R.bin("+", "function()\n", R.call(P["join"], v_lines, "\n")), "\nend")
            do return R.call(_fn223, v_effects, v_clauses, v_ctx, v_body_fn) end
            do return R.None end
        end
    end
    error("no matching clause for cg_handle_multi_expr")
end)
    _mod5["cg_handle_multi_expr"] = _fn224
_fn225 = R.fn("cg_handle_named_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_name = R.get(v_node, R.num("1"))
            local v_body = R.get(v_node, R.num("2"))
            local v_target = R.call(_fn190, v_ctx, v_name)
            if (R.bin("==", v_target, "") and R.call(_fn180, v_name, v_ctx)) then
                v_target = R.bin("+", "simp_", R.call(_fn188, v_name))
            end
            if R.bin("==", v_target, "") then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "unknown handler ", v_name)) end
            end
            local v_states = R.call(_fn187, v_ctx, R.num("16"))
            local v_extra = R.list()
            do local unused = R.call(_fn185, v_body, v_states, v_extra) end
            local v_bctx = R.call(_fn196, v_ctx, v_extra)
            local v_lines = R.list()
            do local unused = R.call(_fn229, v_lines, v_body, R.num("1"), v_bctx) end
            local v_body_fn = R.bin("+", R.bin("+", "function()\n", R.call(P["join"], v_lines, "\n")), "\nend")
            do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.call(", v_target), ", "), v_body_fn), ")") end
            do return R.None end
        end
    end
    error("no matching clause for cg_handle_named_expr")
end)
    _mod5["cg_handle_named_expr"] = _fn225
_fn226 = R.fn("cg_handler_decl", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "node", "target", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_node = R.patternArg(A,K,1, "node")
            local v_target = R.patternArg(A,K,2, "target")
            local v_level = R.patternArg(A,K,3, "level")
            local v_ctx = R.patternArg(A,K,4, "ctx")
            local v_name = R.get(v_node, R.num("1"))
            local v_clauses = R.get(v_node, R.num("2"))
            local v_effects = R.list()
            for _item in R.iter(v_clauses) do
                local v_cl = _item
                local v_eff = ""
                if R.bin(">", R.call(P["len"], v_cl), R.num("4")) then
                    v_eff = R.get(v_cl, R.num("4"))
                end
                if (R.bin("!=", v_eff, "") and (not R.call(_fn177, v_effects, v_eff))) then
                    do local unused = R.call(P["push_back"], v_effects, v_eff) end
                end
            end
            local v_chain = R.call(_fn223, v_effects, v_clauses, v_ctx, "_body")
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.call(_fn210, v_level), v_target), " = R.fn("), R.call(_fn204, v_name)), ", function(_body) return "), v_chain), " end)")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_handler_decl")
end)
    _mod5["cg_handler_decl"] = _fn226
_fn227 = R.fn("cg_effect_decl", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "node", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_node = R.patternArg(A,K,1, "node")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_name = R.get(v_node, R.num("1"))
            local v_ops = R.get(v_node, R.num("2"))
            local v_target = R.call(_fn194, v_ctx, "effect")
            do local unused = R.call(_fn191, v_ctx, v_name, v_target) end
            local v_names = R.list()
            for _item in R.iter(v_ops) do
                local v_oper = _item
                local v_oname = R.get(v_oper, R.num("0"))
                do local unused = R.call(_fn191, v_ctx, v_oname, R.bin("+", R.bin("+", R.bin("+", v_target, "["), R.call(_fn204, v_oname)), "]")) end
                do local unused = R.call(P["push_back"], v_names, R.call(_fn204, v_oname)) end
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.call(_fn210, v_level), "local "), v_target), " = R.effect_group("), R.call(_fn204, v_name)), ",{"), R.call(P["join"], v_names, ",")), "})")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_effect_decl")
end)
    _mod5["cg_effect_decl"] = _fn227
_fn228 = R.fn("cg_stmt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "node", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_node = R.patternArg(A,K,1, "node")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_pad = R.call(_fn210, v_level)
            local v_info = R.call(R.field(_mod1, "node_error"), v_node)
            if R.bin(">", R.call(P["len"], v_info), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, R.call(_fn175, R.get(v_info, R.num("0")), R.get(v_info, R.num("1"))))) end
                do return R.None end
            end
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "decl") then
                if R.bin("==", v_level, R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "v_"), R.call(_fn188, R.get(v_node, R.num("1")))), " = "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx))) end
                else
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "local v_"), R.call(_fn188, R.get(v_node, R.num("1")))), " = "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx))) end
                end
            elseif R.bin("==", v_tag, "decl_typed") then
                local v_enc = R.call(R.field(_mod4, "type_encode"), R.get(v_node, R.num("2")), R.call(_fn187, v_ctx, R.num("9")), R.call(_fn187, v_ctx, R.num("7")))
                local v_disp = R.call(R.field(_mod4, "type_display"), R.get(v_node, R.num("2")), R.call(_fn187, v_ctx, R.num("9")), R.call(_fn187, v_ctx, R.num("7")))
                local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.typed(", R.call(_fn214, R.get(v_node, R.num("3")), v_ctx)), ","), R.call(_fn204, v_enc)), ",nil,"), R.call(_fn204, v_disp)), ")")
                if R.bin("==", v_level, R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "v_"), R.call(_fn188, R.get(v_node, R.num("1")))), " = "), v_val)) end
                else
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "local v_"), R.call(_fn188, R.get(v_node, R.num("1")))), " = "), v_val)) end
                end
            elseif R.bin("==", v_tag, "destructure") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "local _destructure = "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx))) end
                local v_seen = R.list()
                local v_res = R.call(_fn236, R.get(v_node, R.num("1")), "_destructure", v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "if not ("), R.get(v_res, R.num("0"))), ") then error("), R.call(_fn204, "pattern match failed")), ") end")) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, v_b)) end
                end
            elseif R.bin("==", v_tag, "labeled") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "do")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "    local unused = (function()")) end
                local v_lctx = R.call(_fn197, v_ctx, R.get(v_node, R.num("1")))
                do local unused = R.call(_fn215, v_lines, R.get(v_node, R.num("2")), R.bin("+", v_level, R.num("2")), v_lctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "    end)()")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "break_label") then
                if R.call(_fn201, v_ctx, R.get(v_node, R.num("1"))) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "do return end")) end
                else
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "unknown break label ", R.get(v_node, R.num("1")))) end
                end
            elseif R.bin("==", v_tag, "assign") then
                local v_target = R.get(v_node, R.num("1"))
                local v_tinfo = R.call(R.field(_mod1, "node_error"), v_target)
                if R.bin(">", R.call(P["len"], v_tinfo), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, R.call(_fn175, R.get(v_tinfo, R.num("0")), R.get(v_tinfo, R.num("1"))))) end
                    do return R.None end
                end
                if R.bin("==", R.get(v_target, R.num("0")), "var") then
                    local v_name = R.get(v_target, R.num("1"))
                    if ((not (R.bin(">", R.call(P["len"], v_ctx), R.num("5")) and R.call(_fn177, R.get(v_ctx, R.num("5")), v_name))) and R.call(_fn199, v_ctx, v_name)) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "R.set(_state, R.atom("), R.call(_fn204, v_name)), "), "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)), ")")) end
                    else
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "v_"), R.call(_fn188, v_name)), " = "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx))) end
                    end
                elseif R.bin("==", R.get(v_target, R.num("0")), "index") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "R.set("), R.call(_fn216, R.get(v_target, R.num("1")), v_ctx)), ", "), R.call(_fn214, R.get(v_target, R.num("2")), v_ctx)), ", "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)), ")")) end
                elseif R.bin("==", R.get(v_target, R.num("0")), "field") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "R.set("), R.call(_fn216, R.get(v_target, R.num("1")), v_ctx)), ", R.atom("), R.call(_fn204, R.get(v_target, R.num("2")))), "), "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)), ")")) end
                else
                    do local unused = R.call(R.field(_mod1, "fail"), "unsupported assignment target") end
                end
            elseif R.bin("==", v_tag, "expr") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "do local unused = "), R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)), " end")) end
            elseif R.bin("==", v_tag, "return") then
                local v_val = R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)
                if R.bin(">", R.call(P["len"], R.call(_fn187, v_ctx, R.num("8"))), R.num("0")) then
                    local v_enc = R.call(R.field(_mod4, "type_encode"), R.get(v_ctx, R.num("8")), R.call(_fn187, v_ctx, R.num("9")), R.call(_fn187, v_ctx, R.num("7")))
                    local v_disp = R.call(R.field(_mod4, "type_display"), R.get(v_ctx, R.num("8")), R.call(_fn187, v_ctx, R.num("9")), R.call(_fn187, v_ctx, R.num("7")))
                    v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.typed(", v_val), ","), R.call(_fn204, v_enc)), ",G,"), R.call(_fn204, v_disp)), ")")
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "do return "), v_val), " end")) end
            elseif R.bin("==", v_tag, "break") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "do break end")) end
            elseif R.bin("==", v_tag, "break_value") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "do _result = "), R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)), "; break end")) end
            elseif R.bin("==", v_tag, "send") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, "R.actor_send("), R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)), ", "), R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)), ")")) end
            elseif R.bin("==", v_tag, "yield") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "emitValue("), R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)), ")")) end
            elseif R.bin("==", v_tag, "handler") then
                local v_name = R.get(v_node, R.num("1"))
                local v_target = R.call(_fn190, v_ctx, v_name)
                if R.bin("==", v_target, "") then
                    if R.bin("==", v_level, R.num("0")) then
                        v_target = R.bin("+", "simp_", R.call(_fn188, v_name))
                    else
                        v_target = R.call(_fn194, v_ctx, "handler")
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "local "), v_target)) end
                    end
                    do local unused = R.call(_fn191, v_ctx, v_name, v_target) end
                end
                do local unused = R.call(_fn226, v_lines, v_node, v_target, v_level, v_ctx) end
            elseif R.bin("==", v_tag, "effect") then
                do local unused = R.call(_fn227, v_lines, v_node, v_level, v_ctx) end
            elseif R.bin("==", v_tag, "if") then
                local v_branches = R.get(v_node, R.num("1"))
                local v_else_body = R.get(v_node, R.num("2"))
                local v_first = true
                for _item in R.iter(v_branches) do
                    local v_br = _item
                    if v_first then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "if "), R.call(_fn214, R.get(v_br, R.num("0")), v_ctx)), " then")) end
                        v_first = false
                    else
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "elseif "), R.call(_fn214, R.get(v_br, R.num("0")), v_ctx)), " then")) end
                    end
                    do local unused = R.call(_fn215, v_lines, R.get(v_br, R.num("1")), R.bin("+", v_level, R.num("1")), v_ctx) end
                end
                if R.bin(">", R.call(P["len"], v_else_body), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "else")) end
                    do local unused = R.call(_fn215, v_lines, v_else_body, R.bin("+", v_level, R.num("1")), v_ctx) end
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "while") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "while "), R.call(_fn214, R.get(v_node, R.num("1")), v_ctx)), " do")) end
                do local unused = R.call(_fn215, v_lines, R.get(v_node, R.num("2")), R.bin("+", v_level, R.num("1")), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "loop") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "while true do")) end
                do local unused = R.call(_fn215, v_lines, R.get(v_node, R.num("1")), R.bin("+", v_level, R.num("1")), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "for") then
                local v_iter_code = R.call(_fn214, R.get(v_node, R.num("2")), v_ctx)
                if (R.bin(">", R.call(P["len"], v_node), R.num("4")) and R.get(v_node, R.num("4"))) then
                    v_iter_code = R.bin("+", R.bin("+", "R.call(P[\"enumerate\"],", v_iter_code), ")")
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "for _item in R.iter("), v_iter_code), ") do")) end
                local v_seen = R.list()
                local v_res = R.call(_fn236, R.get(v_node, R.num("1")), "_item", v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "    if "), R.get(v_res, R.num("0"))), " then")) end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "        "), v_b)) end
                    end
                    do local unused = R.call(_fn215, v_lines, R.get(v_node, R.num("3")), R.bin("+", v_level, R.num("2")), v_ctx) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "    end")) end
                else
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "    "), v_b)) end
                    end
                    do local unused = R.call(_fn215, v_lines, R.get(v_node, R.num("3")), R.bin("+", v_level, R.num("1")), v_ctx) end
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif (R.bin("==", v_tag, "fun") or R.bin("==", v_tag, "op")) then
                if R.bin("==", R.get(v_node, R.num("0")), "fun") then
                    local v_target = R.bin("+", "v_", R.call(_fn188, R.get(v_node, R.num("1"))))
                    do local unused = R.call(_fn181, R.get(v_ctx, R.num("5")), R.get(v_node, R.num("1"))) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "local "), v_target)) end
                    do local unused = R.call(_fn247, v_lines, v_node, v_target, v_ctx) end
                end
            elseif R.bin("==", v_tag, "mod") then
                local v_table_var = R.call(_fn192, v_ctx, R.get(v_node, R.num("1")))
                if R.bin("==", v_table_var, "") then
                    v_table_var = R.call(_fn194, v_ctx, "mod")
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "local "), v_table_var)) end
                end
                do local unused = R.call(_fn191, v_ctx, R.get(v_node, R.num("1")), v_table_var) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "do")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_pad, "    "), v_table_var), " = {__module=true}")) end
                local v_extra = R.list()
                do local unused = R.call(_fn184, R.get(v_node, R.num("2")), v_extra) end
                local v_mctx = R.call(_fn196, v_ctx, v_extra)
                R.set(v_mctx, R.num("12"), R.list())
                do local unused = R.call(_fn246, v_lines, v_table_var, R.get(v_node, R.num("2")), R.bin("+", v_level, R.num("1")), v_mctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, "end")) end
            elseif R.bin("==", v_tag, "actor") then
                local v_target = R.bin("+", "v_", R.call(_fn188, R.get(v_node, R.num("1"))))
                do local unused = R.call(_fn181, R.get(v_ctx, R.num("5")), R.get(v_node, R.num("1"))) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_pad, "local "), v_target)) end
                do local unused = R.call(_fn218, v_lines, v_node, v_level, v_ctx, v_target) end
            elseif R.bin("==", v_tag, "use") then
                do local unused = R.call(_fn245, R.get(v_node, R.num("1")), v_ctx) end
            elseif R.bin("==", v_tag, "use_legacy") then
                do return R.None end
            elseif R.bin("==", v_tag, "typedef") then
                do return R.None end
            elseif R.bin("==", v_tag, "error_stmt") then
                local v_code = "syntax"
                if R.bin(">", R.call(P["len"], v_node), R.num("2")) then
                    v_code = R.get(v_node, R.num("2"))
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, R.call(_fn175, v_code, R.get(v_node, R.num("1"))))) end
            else
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "unsupported statement ", v_tag)) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_stmt")
end)
    _mod5["cg_stmt"] = _fn228
_fn229 = R.fn("cg_branch_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "stmts", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_stmts = R.patternArg(A,K,1, "stmts")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_stmts)) do
                if (R.bin("==", v_i, R.bin("-", R.call(P["len"], v_stmts), R.num("1"))) and R.bin("==", R.get(R.get(v_stmts, v_i), R.num("0")), "expr")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.call(_fn210, v_level), "do return "), R.call(_fn214, R.get(R.get(v_stmts, v_i), R.num("1")), v_ctx)), " end")) end
                else
                    do local unused = R.call(_fn228, v_lines, R.get(v_stmts, v_i), v_level, v_ctx) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.call(_fn210, v_level), "do return R.None end")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_branch_body")
end)
    _mod5["cg_branch_body"] = _fn229
_fn230 = R.fn("cg_if_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_lines = R.list("(function()")
            local v_branches = R.get(v_node, R.num("1"))
            local v_else_body = R.get(v_node, R.num("2"))
            local v_first = true
            for _item in R.iter(v_branches) do
                local v_br = _item
                if v_first then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    if ", R.call(_fn214, R.get(v_br, R.num("0")), v_ctx)), " then")) end
                    v_first = false
                else
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    elseif ", R.call(_fn214, R.get(v_br, R.num("0")), v_ctx)), " then")) end
                end
                do local unused = R.call(_fn229, v_lines, R.get(v_br, R.num("1")), R.num("2"), v_ctx) end
            end
            if R.bin(">", R.call(P["len"], v_else_body), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, "    else") end
                do local unused = R.call(_fn229, v_lines, v_else_body, R.num("2"), v_ctx) end
            end
            do local unused = R.call(P["push_back"], v_lines, "    end") end
            do local unused = R.call(P["push_back"], v_lines, "    do return R.None end") end
            do local unused = R.call(P["push_back"], v_lines, "end)()") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_if_expr")
end)
    _mod5["cg_if_expr"] = _fn230
_fn231 = R.fn("cg_match_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_lines = R.list("(function()")
            local v_subjects = R.get(v_node, R.num("1"))
            local v_subj = R.call(_fn214, R.get(v_subjects, R.num("0")), v_ctx)
            if R.bin(">", R.call(P["len"], v_subjects), R.num("1")) then
                local v_parts = R.list()
                for _item in R.iter(v_subjects) do
                    local v_sub = _item
                    do local unused = R.call(P["push_back"], v_parts, R.call(_fn214, v_sub, v_ctx)) end
                end
                v_subj = R.bin("+", R.bin("+", "R.tuple(", R.call(P["join"], v_parts, ", ")), ")")
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", "    local _match_val = ", v_subj)) end
            for _item in R.iter(R.get(v_node, R.num("2"))) do
                local v_arm = _item
                local v_pat = R.get(v_arm, R.num("0"))
                local v_guard = R.get(v_arm, R.num("1"))
                local v_body = R.get(v_arm, R.num("2"))
                local v_seen = R.list()
                local v_res = R.call(_fn236, v_pat, "_match_val", v_seen, v_ctx)
                local v_cond = R.get(v_res, R.num("0"))
                local v_binds = R.get(v_res, R.num("1"))
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    if ", v_cond), " then")) end
                for _item in R.iter(v_binds) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", "        ", v_b)) end
                end
                if R.bin(">", R.call(P["len"], v_guard), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "        if ", R.call(_fn214, R.get(v_guard, R.num("0")), v_ctx)), " then")) end
                    do local unused = R.call(_fn229, v_lines, v_body, R.num("3"), v_ctx) end
                    do local unused = R.call(P["push_back"], v_lines, "        end") end
                else
                    do local unused = R.call(_fn229, v_lines, v_body, R.num("2"), v_ctx) end
                end
                do local unused = R.call(P["push_back"], v_lines, "    end") end
            end
            do local unused = R.call(P["push_back"], v_lines, "    do return R.None end") end
            do local unused = R.call(P["push_back"], v_lines, "end)()") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_match_expr")
end)
    _mod5["cg_match_expr"] = _fn231
_fn232 = R.fn("cg_loop_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "ctx"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_lines = R.list("(function()", "    local _result = R.None")
            local v_kind = R.get(v_node, R.num("1"))
            local v_cond = R.get(v_node, R.num("2"))
            local v_pat = R.get(v_node, R.num("3"))
            local v_iter = R.get(v_node, R.num("4"))
            local v_body = R.get(v_node, R.num("5"))
            if R.bin("==", v_kind, "while") then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    while ", R.call(_fn214, v_cond, v_ctx)), " do")) end
                do local unused = R.call(_fn215, v_lines, v_body, R.num("2"), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, "    end") end
            elseif R.bin("==", v_kind, "loop") then
                do local unused = R.call(P["push_back"], v_lines, "    while true do") end
                do local unused = R.call(_fn215, v_lines, v_body, R.num("2"), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, "    end") end
            else
                local v_iter_code = R.call(_fn214, v_iter, v_ctx)
                if R.bin("==", v_kind, "efor") then
                    v_iter_code = R.bin("+", R.bin("+", "R.call(P[\"enumerate\"],", v_iter_code), ")")
                end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    for _item in R.iter(", v_iter_code), ") do")) end
                local v_seen = R.list()
                local v_res = R.call(_fn236, v_pat, "_item", v_seen, v_ctx)
                local v_pcond = R.get(v_res, R.num("0"))
                local v_binds = R.get(v_res, R.num("1"))
                if R.bin("!=", v_pcond, "true") then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "        if ", v_pcond), " then")) end
                    for _item in R.iter(v_binds) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", "            ", v_b)) end
                    end
                    do local unused = R.call(_fn215, v_lines, v_body, R.num("3"), v_ctx) end
                    do local unused = R.call(P["push_back"], v_lines, "        end") end
                else
                    for _item in R.iter(v_binds) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", "        ", v_b)) end
                    end
                    do local unused = R.call(_fn215, v_lines, v_body, R.num("2"), v_ctx) end
                end
                do local unused = R.call(P["push_back"], v_lines, "    end") end
            end
            do local unused = R.call(P["push_back"], v_lines, "    do return _result end") end
            do local unused = R.call(P["push_back"], v_lines, "end)()") end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for cg_loop_expr")
end)
    _mod5["cg_loop_expr"] = _fn232
_fn233 = R.fn("seen_find", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"seen", "name"},false,false) then
            local v_seen = R.patternArg(A,K,0, "seen")
            local v_name = R.patternArg(A,K,1, "name")
            for _item in R.iter(v_seen) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_name) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for seen_find")
end)
    _mod5["seen_find"] = _fn233
_fn234 = R.fn("unwrap_pattern", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            if R.bin("==", R.get(v_pat, R.num("0")), "pann") then
                do return R.call(_fn234, R.get(v_pat, R.num("1"))) end
            end
            do return v_pat end
            do return R.None end
        end
    end
    error("no matching clause for unwrap_pattern")
end)
    _mod5["unwrap_pattern"] = _fn234
_fn235 = R.fn("pat_arg_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_p = R.call(_fn234, v_pat)
            if R.bin("==", R.get(v_p, R.num("0")), "pvar") then
                do return R.call(_fn204, R.get(v_p, R.num("1"))) end
            end
            do return "false" end
            do return R.None end
        end
    end
    error("no matching clause for pat_arg_name")
end)
    _mod5["pat_arg_name"] = _fn235
_fn236 = R.fn("pat_code", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat", "val", "seen", "ctx"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_val = R.patternArg(A,K,1, "val")
            local v_seen = R.patternArg(A,K,2, "seen")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_tag = R.get(v_pat, R.num("0"))
            if R.bin("==", v_tag, "pann") then
                local v_enc = R.call(R.field(_mod4, "type_encode"), R.get(v_pat, R.num("2")), R.call(_fn187, v_ctx, R.num("9")), R.call(_fn187, v_ctx, R.num("7")))
                local v_res = R.call(_fn236, R.get(v_pat, R.num("1")), v_val, v_seen, v_ctx)
                local v_cond = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternTyped(", v_val), ", "), R.call(_fn204, v_enc)), ", G)")
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    v_cond = R.bin("+", R.bin("+", v_cond, " and "), R.get(v_res, R.num("0")))
                end
                do return R.list(v_cond, R.get(v_res, R.num("1"))) end
            end
            if R.bin("==", v_tag, "pwild") then
                do return R.list("true", R.list()) end
            end
            if R.bin("==", v_tag, "pvar") then
                local v_name = R.get(v_pat, R.num("1"))
                local v_prev = R.call(_fn233, v_seen, v_name)
                if R.bin("!=", v_prev, "") then
                    do return R.list(R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.eq(", v_val), ", "), v_prev), ")"), R.list()) end
                end
                do local unused = R.call(P["push_back"], v_seen, R.list(v_name, v_val)) end
                do return R.list("true", R.list(R.bin("+", R.bin("+", R.bin("+", "local v_", R.call(_fn188, v_name)), " = "), v_val))) end
            end
            if R.bin("==", v_tag, "plit") then
                do return R.list(R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.eq(", v_val), ", "), R.call(_fn214, R.get(v_pat, R.num("1")), v_ctx)), ")"), R.list()) end
            end
            if R.bin("==", v_tag, "pprefix") then
                local v_prefix = R.call(_fn214, R.get(v_pat, R.num("1")), v_ctx)
                local v_res = R.call(_fn236, R.get(v_pat, R.num("2")), R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternAfter(", v_val), ", "), v_prefix), ")"), v_seen, v_ctx)
                local v_cond = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternPrefix(", v_val), ", "), v_prefix), ")")
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    v_cond = R.bin("+", R.bin("+", v_cond, " and "), R.get(v_res, R.num("0")))
                end
                do return R.list(v_cond, R.get(v_res, R.num("1"))) end
            end
            if R.bin("==", v_tag, "plist") then
                local v_items = R.get(v_pat, R.num("1"))
                local v_rest = R.get(v_pat, R.num("2"))
                local v_conds = R.list()
                local v_binds = R.list()
                if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternList(", v_val), ", "), R.call(R["str"], R.call(P["len"], v_items))), ")")) end
                else
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.is(", v_val), ", "), R.call(_fn204, "List")), ", "), R.call(R["str"], R.call(P["len"], v_items))), ")")) end
                end
                do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternShape(", v_val), ", false)")) end
                local v_i = R.num("0")
                for _item in R.iter(v_items) do
                    local v_item = _item
                    local v_child = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", v_val), ", "), R.call(R["str"], v_i)), ")")
                    local v_res = R.call(_fn236, v_item, v_child, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                    local v_child = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternRest(", v_val), ", "), R.call(R["str"], R.call(P["len"], v_items))), ")")
                    local v_res = R.call(_fn236, R.get(v_rest, R.num("0")), v_child, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                end
                do return R.list(R.call(P["join"], v_conds, " and "), v_binds) end
            end
            if (R.bin("==", v_tag, "ptag") or R.bin("==", v_tag, "ptuple")) then
                local v_kind = "Tuple"
                local v_is_tag = false
                if R.bin("==", v_tag, "ptag") then
                    v_kind = R.get(v_pat, R.num("1"))
                    v_is_tag = true
                end
                local v_items = R.list()
                if R.bin("==", v_tag, "ptag") then
                    v_items = R.get(v_pat, R.num("2"))
                else
                    v_items = R.get(v_pat, R.num("1"))
                end
                local v_conds = R.list()
                local v_binds = R.list()
                do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.is(", v_val), ", "), R.call(_fn204, v_kind)), ", "), R.call(R["str"], R.call(P["len"], v_items))), ")")) end
                if v_is_tag then
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternShape(", v_val), ", true)")) end
                else
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternShape(", v_val), ", false)")) end
                end
                local v_i = R.num("0")
                for _item in R.iter(v_items) do
                    local v_item = _item
                    local v_child = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", v_val), ", "), R.call(R["str"], v_i)), ")")
                    local v_res = R.call(_fn236, v_item, v_child, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do return R.list(R.call(P["join"], v_conds, " and "), v_binds) end
            end
            if R.bin("==", v_tag, "pmap") then
                local v_typ = R.get(v_pat, R.num("1"))
                local v_map_keys = R.get(v_pat, R.num("2"))
                local v_pats = R.get(v_pat, R.num("3"))
                local v_conds = R.list()
                local v_binds = R.list()
                do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternMap(", v_val), ", "), R.call(_fn204, v_typ)), ")")) end
                local v_i = R.num("0")
                while R.bin("<", v_i, R.call(P["len"], v_map_keys)) do
                    local v_field = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.get(", v_val), ", "), R.call(_fn214, R.get(v_map_keys, v_i), v_ctx)), ")")
                    do local unused = R.call(P["push_back"], v_conds, R.bin("+", v_field, " ~= nil")) end
                    local v_res = R.call(_fn236, R.get(v_pats, v_i), v_field, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do return R.list(R.call(P["join"], v_conds, " and "), v_binds) end
            end
            do return R.list("true", R.list()) end
            do return R.None end
        end
    end
    error("no matching clause for pat_code")
end)
    _mod5["pat_code"] = _fn236
_fn237 = R.fn("stmts_have_yield", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                local v_tag = R.get(v_st, R.num("0"))
                if R.bin("==", v_tag, "yield") then
                    do return true end
                end
                if R.bin("==", v_tag, "if") then
                    for _item in R.iter(R.get(v_st, R.num("1"))) do
                        local v_br = _item
                        if R.call(_fn237, R.get(v_br, R.num("1"))) then
                            do return true end
                        end
                    end
                    if R.call(_fn237, R.get(v_st, R.num("2"))) then
                        do return true end
                    end
                elseif R.bin("==", v_tag, "while") then
                    if R.call(_fn237, R.get(v_st, R.num("2"))) then
                        do return true end
                    end
                elseif R.bin("==", v_tag, "for") then
                    if R.call(_fn237, R.get(v_st, R.num("3"))) then
                        do return true end
                    end
                elseif R.bin("==", v_tag, "labeled") then
                    if R.call(_fn237, R.get(v_st, R.num("2"))) then
                        do return true end
                    end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for stmts_have_yield")
end)
    _mod5["stmts_have_yield"] = _fn237
_fn238 = R.fn("cg_clause", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "clause", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_clause = R.patternArg(A,K,1, "clause")
            local v_level = R.patternArg(A,K,2, "level")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_params = R.get(v_clause, R.num("0"))
            local v_guard = R.get(v_clause, R.num("2"))
            local v_body = R.get(v_clause, R.num("3"))
            local v_rest = R.list()
            local v_kw = R.list()
            if R.bin(">", R.call(P["len"], v_clause), R.num("6")) then
                v_rest = R.get(v_clause, R.num("6"))
            end
            if R.bin(">", R.call(P["len"], v_clause), R.num("7")) then
                v_kw = R.get(v_clause, R.num("7"))
            end
            local v_names = R.list()
            for _item in R.iter(v_params) do
                local v_p = _item
                do local unused = R.call(P["push_back"], v_names, R.call(_fn235, v_p)) end
            end
            local v_spec = R.bin("+", R.bin("+", "{", R.call(P["join"], v_names, ", ")), "}")
            local v_conds = R.list()
            local v_binds = R.list()
            local v_seen = R.list()
            local v_has_rest = "false"
            if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                v_has_rest = "true"
            end
            local v_has_kw = "false"
            if R.bin(">", R.call(P["len"], v_kw), R.num("0")) then
                v_has_kw = "true"
            end
            do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArgs(A,K,", v_spec), ","), v_has_rest), ","), v_has_kw), ")")) end
            local v_i = R.num("0")
            for _item in R.iter(v_params) do
                local v_p = _item
                local v_pname = R.call(_fn235, v_p)
                local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_i)), ", "), v_pname), ")")
                local v_res = R.call(_fn236, v_p, v_val, v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                local v_res = R.call(_fn236, v_rest, R.bin("+", R.bin("+", "R.patternRest(A,", R.call(R["str"], R.call(P["len"], v_params))), ")"), v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
            end
            if R.bin(">", R.call(P["len"], v_kw), R.num("0")) then
                local v_res = R.call(_fn236, v_kw, R.bin("+", R.bin("+", "R.patternKeys(K,", v_spec), ")"), v_seen, v_ctx)
                if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                    do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                end
                for _item in R.iter(R.get(v_res, R.num("1"))) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_binds, v_b) end
                end
            end
            local v_p1 = R.call(_fn210, v_level)
            local v_p2 = R.call(_fn210, R.bin("+", v_level, R.num("1")))
            local v_p3 = R.call(_fn210, R.bin("+", v_level, R.num("2")))
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "do")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "local G={}")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p2, "if "), R.call(P["join"], v_conds, " and ")), " then")) end
            for _item in R.iter(v_binds) do
                local v_b = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, v_b)) end
            end
            if R.call(_fn237, v_body) then
                if R.bin(">", R.call(P["len"], v_guard), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p3, "if "), R.call(_fn214, R.get(v_guard, R.num("0")), v_ctx)), " then")) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.call(_fn210, R.bin("+", v_level, R.num("3"))), "return R.generator(function(emitValue)")) end
                    do local unused = R.call(_fn215, v_lines, v_body, R.bin("+", v_level, R.num("4")), v_ctx) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.call(_fn210, R.bin("+", v_level, R.num("3"))), "end)")) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "end")) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "do return R.None end")) end
                else
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "return R.generator(function(emitValue)")) end
                    do local unused = R.call(_fn215, v_lines, v_body, R.bin("+", v_level, R.num("3")), v_ctx) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "end)")) end
                end
            elseif R.bin(">", R.call(P["len"], v_guard), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p3, "if "), R.call(_fn214, R.get(v_guard, R.num("0")), v_ctx)), " then")) end
                do local unused = R.call(_fn215, v_lines, v_body, R.bin("+", v_level, R.num("3")), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.call(_fn210, R.bin("+", v_level, R.num("3"))), "do return R.None end")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "end")) end
            else
                do local unused = R.call(_fn215, v_lines, v_body, R.bin("+", v_level, R.num("2")), v_ctx) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, "do return R.None end")) end
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "end")) end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "end")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_clause")
end)
    _mod5["cg_clause"] = _fn238
_fn239 = R.fn("cg_wrappers", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "name", "clause", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_name = R.patternArg(A,K,1, "name")
            local v_clause = R.patternArg(A,K,2, "clause")
            local v_level = R.patternArg(A,K,3, "level")
            local v_ctx = R.patternArg(A,K,4, "ctx")
            local v_params = R.get(v_clause, R.num("0"))
            local v_defaults = R.get(v_clause, R.num("1"))
            local v_n = R.call(P["len"], v_params)
            local v_first = R.neg(R.num("1"))
            local v_i = R.num("0")
            while R.bin("<", v_i, v_n) do
                if (R.bin(">", R.call(P["len"], R.get(v_defaults, v_i)), R.num("0")) and R.bin("<", v_first, R.num("0"))) then
                    v_first = v_i
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin("<", v_first, R.num("0")) then
                do return R.None end
            end
            local v_k = v_first
            while R.bin("<", v_k, v_n) do
                local v_names = R.list()
                local v_idx = R.num("0")
                while R.bin("<", v_idx, v_k) do
                    do local unused = R.call(P["push_back"], v_names, R.call(_fn235, R.get(v_params, v_idx))) end
                    v_idx = R.bin("+", v_idx, R.num("1"))
                end
                local v_spec = R.bin("+", R.bin("+", "{", R.call(P["join"], v_names, ", ")), "}")
                local v_conds = R.list()
                local v_binds = R.list()
                local v_seen = R.list()
                do local unused = R.call(P["push_back"], v_conds, R.bin("+", R.bin("+", "R.patternArgs(A,K,", v_spec), ",false,false)")) end
                v_idx = R.num("0")
                while R.bin("<", v_idx, v_k) do
                    local v_pname = R.call(_fn235, R.get(v_params, v_idx))
                    local v_val = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_idx)), ", "), v_pname), ")")
                    local v_res = R.call(_fn236, R.get(v_params, v_idx), v_val, v_seen, v_ctx)
                    if R.bin("!=", R.get(v_res, R.num("0")), "true") then
                        do local unused = R.call(P["push_back"], v_conds, R.get(v_res, R.num("0"))) end
                    end
                    for _item in R.iter(R.get(v_res, R.num("1"))) do
                        local v_b = _item
                        do local unused = R.call(P["push_back"], v_binds, v_b) end
                    end
                    v_idx = R.bin("+", v_idx, R.num("1"))
                end
                local v_p1 = R.call(_fn210, v_level)
                local v_p2 = R.call(_fn210, R.bin("+", v_level, R.num("1")))
                local v_p3 = R.call(_fn210, R.bin("+", v_level, R.num("2")))
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "do")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "local G={}")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p2, "if "), R.call(P["join"], v_conds, " and ")), " then")) end
                for _item in R.iter(v_binds) do
                    local v_b = _item
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p3, v_b)) end
                end
                local v_args = R.list()
                v_idx = R.num("0")
                while R.bin("<", v_idx, v_k) do
                    local v_pname = R.call(_fn235, R.get(v_params, v_idx))
                    do local unused = R.call(P["push_back"], v_args, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.patternArg(A,K,", R.call(R["str"], v_idx)), ", "), v_pname), ")")) end
                    v_idx = R.bin("+", v_idx, R.num("1"))
                end
                local v_j = v_k
                while R.bin("<", v_j, v_n) do
                    local v_pat = R.call(_fn234, R.get(v_params, v_j))
                    if R.bin("!=", R.get(v_pat, R.num("0")), "pvar") then
                        do local unused = R.call(R.field(_mod1, "fail"), "default parameter must be a simple name") end
                    end
                    local v_pname2 = R.get(v_pat, R.num("1"))
                    local v_val2 = R.call(_fn214, R.get(R.get(v_defaults, v_j), R.num("0")), v_ctx)
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_p3, "local v_"), R.call(_fn188, v_pname2)), " = "), v_val2)) end
                    do local unused = R.call(P["push_back"], v_args, R.bin("+", "v_", R.call(_fn188, v_pname2))) end
                    v_j = R.bin("+", v_j, R.num("1"))
                end
                local v_call = R.bin("+", "R.call(", v_name)
                if R.bin(">", R.call(P["len"], v_args), R.num("0")) then
                    v_call = R.bin("+", R.bin("+", v_call, ", "), R.call(P["join"], v_args, ", "))
                end
                v_call = R.bin("+", v_call, ")")
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_p3, "do return "), v_call), " end")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p2, "end")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_p1, "end")) end
                v_k = R.bin("+", v_k, R.num("1"))
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_wrappers")
end)
    _mod5["cg_wrappers"] = _fn239
_fn240 = R.fn("collect_aliases", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_aliases = R.list()
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "typedef") then
                    do local unused = R.call(P["push_back"], v_aliases, R.list(R.get(v_st, R.num("1")), R.get(v_st, R.num("2")), R.call(R.field(_mod4, "normalize_type_tokens"), R.get(v_st, R.num("3"))))) end
                end
            end
            do return v_aliases end
            do return R.None end
        end
    end
    error("no matching clause for collect_aliases")
end)
    _mod5["collect_aliases"] = _fn240
_fn241 = R.fn("clause_ctx", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "clause"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_clause = R.patternArg(A,K,1, "clause")
            local v_extra = R.list()
            for _item in R.iter(R.get(v_clause, R.num("0"))) do
                local v_p = _item
                do local unused = R.call(_fn182, v_p, v_extra) end
            end
            for _item in R.iter(R.get(v_clause, R.num("1"))) do
                local v_d = _item
                if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                    do local unused = R.call(_fn183, R.get(v_d, R.num("0")), v_extra) end
                end
            end
            do local unused = R.call(_fn184, R.get(v_clause, R.num("3")), v_extra) end
            local v_cctx = R.call(_fn196, v_ctx, v_extra)
            if R.bin(">", R.call(P["len"], v_clause), R.num("5")) then
                R.set(v_cctx, R.num("7"), R.get(v_clause, R.num("5")))
            else
                R.set(v_cctx, R.num("7"), R.list())
            end
            if R.bin(">", R.call(P["len"], v_clause), R.num("4")) then
                R.set(v_cctx, R.num("8"), R.get(v_clause, R.num("4")))
            else
                R.set(v_cctx, R.num("8"), R.list())
            end
            do return v_cctx end
            do return R.None end
        end
    end
    error("no matching clause for clause_ctx")
end)
    _mod5["clause_ctx"] = _fn241
_fn242 = R.fn("collect_export_pattern", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat", "out"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_out = R.patternArg(A,K,1, "out")
            local v_tag = R.get(v_pat, R.num("0"))
            if R.bin("==", v_tag, "pann") then
                do local unused = R.call(_fn242, R.get(v_pat, R.num("1")), v_out) end
            elseif R.bin("==", v_tag, "pvar") then
                if ((R.bin("!=", R.get(v_pat, R.num("1")), "_") and (not R.call(_fn189, R.get(v_pat, R.num("1"))))) and (not R.call(_fn177, v_out, R.get(v_pat, R.num("1"))))) then
                    do local unused = R.call(P["push_back"], v_out, R.get(v_pat, R.num("1"))) end
                end
            elseif ((R.bin("==", v_tag, "plist") or R.bin("==", v_tag, "ptuple")) or R.bin("==", v_tag, "ptag")) then
                local v_items = R.get(v_pat, R.num("1"))
                if R.bin("==", v_tag, "ptag") then
                    v_items = R.get(v_pat, R.num("2"))
                end
                for _item in R.iter(v_items) do
                    local v_item = _item
                    do local unused = R.call(_fn242, v_item, v_out) end
                end
                if (R.bin("==", v_tag, "plist") and R.bin(">", R.call(P["len"], v_pat), R.num("2"))) then
                    for _item in R.iter(R.get(v_pat, R.num("2"))) do
                        local v_rest = _item
                        do local unused = R.call(_fn242, v_rest, v_out) end
                    end
                end
            elseif R.bin("==", v_tag, "pmap") then
                for _item in R.iter(R.get(v_pat, R.num("3"))) do
                    local v_child = _item
                    do local unused = R.call(_fn242, v_child, v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_export_pattern")
end)
    _mod5["collect_export_pattern"] = _fn242
_fn243 = R.fn("collect_export_names", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_out = R.list()
            for _item in R.iter(v_stmts) do
                local v_st = _item
                local v_tag = R.get(v_st, R.num("0"))
                if ((((((R.bin("==", v_tag, "fun") or R.bin("==", v_tag, "actor")) or R.bin("==", v_tag, "handler")) or R.bin("==", v_tag, "effect")) or R.bin("==", v_tag, "mod")) or R.bin("==", v_tag, "decl")) or R.bin("==", v_tag, "decl_typed")) then
                    if ((not R.call(_fn189, R.get(v_st, R.num("1")))) and (not R.call(_fn177, v_out, R.get(v_st, R.num("1"))))) then
                        do local unused = R.call(P["push_back"], v_out, R.get(v_st, R.num("1"))) end
                    end
                elseif R.bin("==", v_tag, "destructure") then
                    local v_names = R.list()
                    do local unused = R.call(_fn242, R.get(v_st, R.num("1")), v_names) end
                    for _item in R.iter(v_names) do
                        local v_name = _item
                        if (not R.call(_fn177, v_out, v_name)) then
                            do local unused = R.call(P["push_back"], v_out, v_name) end
                        end
                    end
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for collect_export_names")
end)
    _mod5["collect_export_names"] = _fn243
_fn244 = R.fn("collect_module_exports", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "path", "out"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_path = R.patternArg(A,K,1, "path")
            local v_out = R.patternArg(A,K,2, "out")
            R.set(v_out, v_path, R.call(_fn243, v_stmts))
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "mod") then
                    do local unused = R.call(_fn244, R.get(v_st, R.num("2")), R.bin("+", R.bin("+", v_path, "."), R.get(v_st, R.num("1"))), v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_module_exports")
end)
    _mod5["collect_module_exports"] = _fn244
_fn245 = R.fn("resolve_use_segments", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"segments", "ctx"},false,false) then
            local v_segments = R.patternArg(A,K,0, "segments")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            if R.bin("==", R.call(P["len"], v_segments), R.num("0")) then
                do return R.None end
            end
            local v_root = R.get(R.get(v_segments, R.num("0")), R.num("1"))
            local v_base = ""
            if R.bin("==", v_root, "FunTools") then
                v_base = "R[\"FunTools\"]"
            else
                v_base = R.call(_fn190, v_ctx, v_root)
                if R.bin("==", v_base, "") then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "unknown module ", v_root)) end
                end
            end
            if (R.bin("==", R.call(P["len"], v_segments), R.num("1")) and R.bin("!=", v_root, "FunTools")) then
                do return R.None end
            end
            local v_path = v_root
            local v_exports = R.call(_fn195, v_ctx)
            local v_i = R.num("1")
            while R.bin("<", v_i, R.call(P["len"], v_segments)) do
                local v_seg = R.get(v_segments, v_i)
                local v_kind = R.get(v_seg, R.num("0"))
                if R.bin("==", v_kind, "name") then
                    v_path = R.bin("+", R.bin("+", v_path, "."), R.get(v_seg, R.num("1")))
                    if R.bin("==", v_i, R.bin("-", R.call(P["len"], v_segments), R.num("1"))) then
                        do local unused = R.call(_fn191, v_ctx, R.get(v_seg, R.num("1")), R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.field(", v_base), ", "), R.call(_fn204, R.get(v_seg, R.num("1")))), ")")) end
                    else
                        v_base = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.field(", v_base), ", "), R.call(_fn204, R.get(v_seg, R.num("1")))), ")")
                    end
                elseif R.bin("==", v_kind, "group") then
                    for _item in R.iter(R.get(v_seg, R.num("1"))) do
                        local v_member = _item
                        do local unused = R.call(_fn191, v_ctx, v_member, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.field(", v_base), ", "), R.call(_fn204, v_member)), ")")) end
                    end
                elseif R.bin("==", v_kind, "all") then
                    if (not R.call(P["has_key"], v_exports, v_path)) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "use ... is not supported for module ", v_path)) end
                    end
                    for _item in R.iter(R.get(v_exports, v_path)) do
                        local v_member = _item
                        do local unused = R.call(_fn191, v_ctx, v_member, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "R.field(", v_base), ", "), R.call(_fn204, v_member)), ")")) end
                    end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for resolve_use_segments")
end)
    _mod5["resolve_use_segments"] = _fn245
_fn246 = R.fn("cg_module_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "table_var", "body", "level", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_table_var = R.patternArg(A,K,1, "table_var")
            local v_body = R.patternArg(A,K,2, "body")
            local v_level = R.patternArg(A,K,3, "level")
            local v_ctx = R.patternArg(A,K,4, "ctx")
            local v_pad = R.call(_fn210, v_level)
            local v_pre_lines = R.list()
            for _item in R.iter(v_body) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "fun") then
                    local v_target = R.call(_fn194, v_ctx, "fn")
                    do local unused = R.call(_fn191, v_ctx, R.get(v_st, R.num("1")), v_target) end
                    do local unused = R.call(P["push_back"], v_pre_lines, R.bin("+", "local ", v_target)) end
                elseif R.bin("==", R.get(v_st, R.num("0")), "actor") then
                    local v_target = R.call(_fn194, v_ctx, "fn")
                    do local unused = R.call(_fn191, v_ctx, R.get(v_st, R.num("1")), v_target) end
                    do local unused = R.call(P["push_back"], v_pre_lines, R.bin("+", "local ", v_target)) end
                elseif R.bin("==", R.get(v_st, R.num("0")), "mod") then
                    local v_mvar = R.call(_fn194, v_ctx, "mod")
                    do local unused = R.call(_fn191, v_ctx, R.get(v_st, R.num("1")), v_mvar) end
                    do local unused = R.call(_fn193, v_ctx, R.get(v_st, R.num("1")), v_mvar) end
                    do local unused = R.call(P["push_back"], v_pre_lines, R.bin("+", "local ", v_mvar)) end
                elseif R.bin("==", R.get(v_st, R.num("0")), "handler") then
                    local v_hvar = R.call(_fn194, v_ctx, "handler")
                    do local unused = R.call(_fn191, v_ctx, R.get(v_st, R.num("1")), v_hvar) end
                    do local unused = R.call(_fn193, v_ctx, R.get(v_st, R.num("1")), v_hvar) end
                    do local unused = R.call(P["push_back"], v_pre_lines, R.bin("+", "local ", v_hvar)) end
                end
            end
            local v_aliases = R.call(_fn186, R.call(_fn187, v_ctx, R.num("9")))
            for _item in R.iter(R.call(_fn240, v_body)) do
                local v_alias = _item
                do local unused = R.call(P["push_back"], v_aliases, v_alias) end
            end
            R.set(v_ctx, R.num("9"), v_aliases)
            for _item in R.iter(v_body) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "use") then
                    do local unused = R.call(_fn245, R.get(v_st, R.num("1")), v_ctx) end
                end
            end
            for _item in R.iter(v_pre_lines) do
                local v_line = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", v_pad, v_line)) end
            end
            for _item in R.iter(v_body) do
                local v_st = _item
                local v_tag = R.get(v_st, R.num("0"))
                if R.bin("==", v_tag, "fun") then
                    local v_target = R.call(_fn190, v_ctx, R.get(v_st, R.num("1")))
                    do local unused = R.call(_fn247, v_lines, v_st, v_target, v_ctx) end
                    if (not R.call(_fn189, R.get(v_st, R.num("1")))) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, v_table_var), "["), R.call(_fn204, R.get(v_st, R.num("1")))), "] = "), v_target)) end
                    end
                elseif R.bin("==", v_tag, "actor") then
                    local v_target = R.call(_fn190, v_ctx, R.get(v_st, R.num("1")))
                    do local unused = R.call(_fn218, v_lines, v_st, v_level, v_ctx, v_target) end
                    if (not R.call(_fn189, R.get(v_st, R.num("1")))) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, v_table_var), "["), R.call(_fn204, R.get(v_st, R.num("1")))), "] = "), v_target)) end
                    end
                elseif R.bin("==", v_tag, "handler") then
                    local v_target = R.call(_fn190, v_ctx, R.get(v_st, R.num("1")))
                    do local unused = R.call(_fn226, v_lines, v_st, v_target, v_level, v_ctx) end
                    if (not R.call(_fn189, R.get(v_st, R.num("1")))) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, v_table_var), "["), R.call(_fn204, R.get(v_st, R.num("1")))), "] = "), v_target)) end
                    end
                elseif R.bin("==", v_tag, "effect") then
                    do local unused = R.call(_fn227, v_lines, v_st, v_level, v_ctx) end
                    local v_target = R.call(_fn190, v_ctx, R.get(v_st, R.num("1")))
                    if (not R.call(_fn189, R.get(v_st, R.num("1")))) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, v_table_var), "["), R.call(_fn204, R.get(v_st, R.num("1")))), "] = "), v_target)) end
                    end
                elseif R.bin("==", v_tag, "mod") then
                    do local unused = R.call(_fn228, v_lines, v_st, v_level, v_ctx) end
                    local v_child_var = R.call(_fn190, v_ctx, R.get(v_st, R.num("1")))
                    if (not R.call(_fn189, R.get(v_st, R.num("1")))) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, v_table_var), "["), R.call(_fn204, R.get(v_st, R.num("1")))), "] = "), v_child_var)) end
                    end
                elseif (R.bin("==", v_tag, "use") or R.bin("==", v_tag, "typedef")) then
                    do local unused = R.None end
                elseif (R.bin("==", v_tag, "decl") or R.bin("==", v_tag, "decl_typed")) then
                    do local unused = R.call(_fn228, v_lines, v_st, v_level, v_ctx) end
                    if (not R.call(_fn189, R.get(v_st, R.num("1")))) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, v_table_var), "["), R.call(_fn204, R.get(v_st, R.num("1")))), "] = v_"), R.call(_fn188, R.get(v_st, R.num("1"))))) end
                    end
                elseif R.bin("==", v_tag, "assign") then
                    do local unused = R.call(_fn228, v_lines, v_st, v_level, v_ctx) end
                    if (R.bin("==", R.get(R.get(v_st, R.num("1")), R.num("0")), "var") and (not R.call(_fn189, R.get(R.get(v_st, R.num("1")), R.num("1"))))) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_pad, v_table_var), "["), R.call(_fn204, R.get(R.get(v_st, R.num("1")), R.num("1")))), "] = v_"), R.call(_fn188, R.get(R.get(v_st, R.num("1")), R.num("1"))))) end
                    end
                else
                    do local unused = R.call(_fn228, v_lines, v_st, v_level, v_ctx) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_module_body")
end)
    _mod5["cg_module_body"] = _fn246
_fn247 = R.fn("cg_fun_target", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "node", "target", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_node = R.patternArg(A,K,1, "node")
            local v_target = R.patternArg(A,K,2, "target")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            local v_name = R.get(v_node, R.num("1"))
            if R.call(P["has_key"], v_priv_stub_nodes, v_node) then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_target, " = R.fn("), R.call(_fn204, v_name)), ", function(...) error("), R.call(_fn204, R.bin("+", "simp: unreachable function ", v_name))), ") end)")) end
                do return R.None end
            end
            local v_clauses = R.get(v_node, R.num("2"))
            local v_full = v_target
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_full, " = R.fn("), R.call(_fn204, v_name)), ", function(...) local A,K=R.args(...)")) end
            for _item in R.iter(v_clauses) do
                local v_cl = _item
                local v_cctx = R.call(_fn241, v_ctx, v_cl)
                do local unused = R.call(_fn238, v_lines, v_cl, R.num("1"), v_cctx) end
            end
            for _item in R.iter(v_clauses) do
                local v_cl = _item
                local v_cctx = R.call(_fn241, v_ctx, v_cl)
                do local unused = R.call(_fn239, v_lines, v_full, v_cl, R.num("1"), v_cctx) end
            end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    error(", R.call(_fn204, R.bin("+", "no matching clause for ", v_name))), ")")) end
            do local unused = R.call(P["push_back"], v_lines, "end)") end
            if (R.bin(">", R.call(P["len"], v_node), R.num("4")) and R.bin("!=", R.get(v_node, R.num("4")), "")) then
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", v_target, "[R.atom(\"doc\")] = "), R.call(_fn204, R.get(v_node, R.num("4"))))) end
            end
            if R.bin(">", R.call(P["len"], v_node), R.num("3")) then
                local v_ds = R.get(v_node, R.num("3"))
                local v_i = R.bin("-", R.call(P["len"], v_ds), R.num("1"))
                while R.bin(">=", v_i, R.num("0")) do
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_target, " = R.call("), R.call(_fn214, R.get(v_ds, v_i), v_ctx)), ", "), v_target), ")")) end
                    v_i = R.bin("-", v_i, R.num("1"))
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_fun_target")
end)
    _mod5["cg_fun_target"] = _fn247
_fn248 = R.fn("cg_fun", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lines", "node", "prefix", "ctx"},false,false) then
            local v_lines = R.patternArg(A,K,0, "lines")
            local v_node = R.patternArg(A,K,1, "node")
            local v_prefix = R.patternArg(A,K,2, "prefix")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            do local unused = R.call(_fn247, v_lines, v_node, R.bin("+", v_prefix, R.get(v_node, R.num("1"))), v_ctx) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for cg_fun")
end)
    _mod5["cg_fun"] = _fn248
_fn249 = R.fn("gen_program", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "ctx"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            R.set(v_ctx, R.num("0"), R.list())
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if ((R.bin("==", R.get(v_st, R.num("0")), "fun") or R.bin("==", R.get(v_st, R.num("0")), "actor")) or R.bin("==", R.get(v_st, R.num("0")), "handler")) then
                    do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("0")), R.get(v_st, R.num("1"))) end
                end
            end
            while R.bin("<=", R.call(P["len"], v_ctx), R.num("17")) do
                do local unused = R.call(P["push_back"], v_ctx, R.map("",{})) end
            end
            local v_exports = R.map("",{})
            for _item in R.iter(R.get(v_ctx, R.num("3"))) do
                local v_unit = _item
                do local unused = R.call(_fn244, R.get(v_unit, R.num("1")), R.get(v_unit, R.num("0")), v_exports) end
            end
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "mod") then
                    do local unused = R.call(_fn244, R.get(v_st, R.num("2")), R.get(v_st, R.num("1")), v_exports) end
                end
            end
            R.set(v_ctx, R.num("17"), v_exports)
            R.set(v_ctx, R.num("4"), R.list())
            R.set(v_ctx, R.num("5"), R.list())
            R.set(v_ctx, R.num("7"), R.list())
            R.set(v_ctx, R.num("8"), R.list())
            R.set(v_ctx, R.num("9"), R.list())
            local v_lines = R.list()
            for _item in R.iter(R.call(_fn187, v_ctx, R.num("15"))) do
                local v_raw = _item
                do local unused = R.call(P["push_back"], v_lines, v_raw) end
            end
            local v_file_mods = R.list()
            for _item in R.iter(R.get(v_ctx, R.num("3"))) do
                local v_unit = _item
                do local unused = R.call(P["push_back"], v_file_mods, R.list("mod", R.get(v_unit, R.num("0")), R.get(v_unit, R.num("1")))) end
                local v_var = R.call(_fn194, v_ctx, "mod")
                do local unused = R.call(_fn193, v_ctx, R.get(v_unit, R.num("0")), v_var) end
                do local unused = R.call(_fn191, v_ctx, R.get(v_unit, R.num("0")), v_var) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", "local ", v_var)) end
            end
            for _item in R.iter(v_file_mods) do
                local v_fm = _item
                do local unused = R.call(_fn228, v_lines, v_fm, R.num("0"), v_ctx) end
            end
            local v_predecl = R.list()
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if (R.bin("==", R.get(v_st, R.num("0")), "decl") or R.bin("==", R.get(v_st, R.num("0")), "decl_typed")) then
                    do local unused = R.call(_fn181, v_predecl, R.get(v_st, R.num("1"))) end
                elseif R.bin("==", R.get(v_st, R.num("0")), "destructure") then
                    do local unused = R.call(_fn182, R.get(v_st, R.num("1")), v_predecl) end
                end
            end
            for _item in R.iter(v_predecl) do
                local v_name = _item
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", "local v_", R.call(_fn188, v_name))) end
            end
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if (R.bin("==", R.get(v_st, R.num("0")), "mod") and R.bin("==", R.call(_fn192, v_ctx, R.get(v_st, R.num("1"))), "")) then
                    local v_var2 = R.call(_fn194, v_ctx, "mod")
                    do local unused = R.call(_fn193, v_ctx, R.get(v_st, R.num("1")), v_var2) end
                    do local unused = R.call(_fn191, v_ctx, R.get(v_st, R.num("1")), v_var2) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", "local ", v_var2)) end
                end
            end
            R.set(v_ctx, R.num("9"), R.call(_fn240, v_stmts))
            R.set(v_ctx, R.num("5"), R.list())
            do local unused = R.call(_fn184, v_stmts, R.get(v_ctx, R.num("5"))) end
            for _item in R.iter(v_predecl) do
                local v_name = _item
                do local unused = R.call(_fn181, R.get(v_ctx, R.num("5")), v_name) end
            end
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "use") then
                    do local unused = R.call(_fn245, R.get(v_st, R.num("1")), v_ctx) end
                end
            end
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.get(v_st, R.num("0")), "fun") then
                    do local unused = R.call(_fn248, v_lines, v_st, "simp_", v_ctx) end
                elseif R.bin("==", R.get(v_st, R.num("0")), "op") then
                    do local unused = R.call(_fn247, v_lines, v_st, R.bin("+", R.bin("+", "R.ops[", R.call(_fn204, R.get(v_st, R.num("1")))), "]"), v_ctx) end
                elseif R.bin("==", R.get(v_st, R.num("0")), "actor") then
                    do local unused = R.call(_fn218, v_lines, v_st, R.num("0"), v_ctx, R.bin("+", "simp_", R.get(v_st, R.num("1")))) end
                else
                    do local unused = R.call(_fn228, v_lines, v_st, R.num("0"), v_ctx) end
                end
            end
            do return R.call(P["join"], v_lines, "\n") end
            do return R.None end
        end
    end
    error("no matching clause for gen_program")
end)
    _mod5["gen_program"] = _fn249
end
do
    _mod6 = {__module=true}
    local _fn250
    local _fn251
    local _fn252
    local _fn253
    local _fn254
    local _fn255
    local _fn256
    local _fn257
    local _fn258
    local _fn259
    local _fn260
    local _fn261
    local _fn262
    local _fn263
    local _fn264
    local _fn265
    local _fn266
    local _fn267
    local _fn268
    local _fn269
    local _fn270
    local _fn271
    local _fn272
    local _fn273
    local _fn274
    local _fn275
    local _fn276
    local _fn277
    local _fn278
    local _fn279
    local _fn280
    local _fn281
    local _fn282
    local _fn283
    local _fn284
    local _fn285
    local _fn286
    local _fn287
    local _fn288
    local _fn289
    local _fn290
    local _fn291
    local _fn292
    local _fn293
    local _fn294
    local _fn295
    local _fn296
    local _fn297
    local _fn298
    local _fn299
    local _fn300
    local _fn301
    local _fn302
    local _fn303
    local _fn304
    local _fn305
    local _fn306
    local _fn307
    local _fn308
    local _fn309
    local _fn310
    local _fn311
    local _fn312
    local _fn313
    local _fn314
    local _fn315
    local _fn316
    local _fn317
    local _fn318
    local _fn319
    local _fn320
    local _fn321
    local _fn322
    local _fn323
    local _fn324
    local _fn325
    local _fn326
    local _fn327
    local v_priv_ck_scopes = R.list()
    local v_priv_ck_builtins = R.map("",{})
    local v_priv_ck_builtin_modules = R.map("",{})
    local v_priv_ck_module = R.list()
    local v_priv_ck_loops = R.num("0")
    local v_priv_ck_labels = R.list()
    local v_priv_ck_depth = R.num("0")
    local v_priv_ck_generics = R.list()
    local v_priv_ck_handler = false
    local v_priv_ck_file = ""
_fn250 = R.fn("ck_symbol", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"kind", "private", "members", "opaque"},false,false) then
            local v_kind = R.patternArg(A,K,0, "kind")
            local v_private = R.patternArg(A,K,1, "private")
            local v_members = R.patternArg(A,K,2, "members")
            local v_opaque = R.patternArg(A,K,3, "opaque")
            do return R.list(v_kind, v_private, v_members, v_opaque) end
            do return R.None end
        end
    end
    error("no matching clause for ck_symbol")
end)
    _mod6["ck_symbol"] = _fn250
_fn251 = R.fn("ck_is_private", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return (R.bin(">", R.call(P["len"], v_name), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.num("1"), R.num("1")), "$")) end
            do return R.None end
        end
    end
    error("no matching clause for ck_is_private")
end)
    _mod6["ck_is_private"] = _fn251
_fn252 = R.fn("ck_private", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return R.call(_fn251, v_name) end
            do return R.None end
        end
    end
    error("no matching clause for ck_private")
end)
    _mod6["ck_private"] = _fn252
_fn253 = R.fn("ck_value_symbol", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return R.call(_fn250, "value", R.call(_fn252, v_name), R.map("",{}), false) end
            do return R.None end
        end
    end
    error("no matching clause for ck_value_symbol")
end)
    _mod6["ck_value_symbol"] = _fn253
_fn254 = R.fn("ck_func_symbol", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return R.call(_fn250, "func", R.call(_fn252, v_name), R.map("",{}), false) end
            do return R.None end
        end
    end
    error("no matching clause for ck_func_symbol")
end)
    _mod6["ck_func_symbol"] = _fn254
_fn255 = R.fn("ck_module_symbol", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name", "opaque"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_opaque = R.patternArg(A,K,1, "opaque")
            do return R.call(_fn250, "module", R.call(_fn252, v_name), R.map("",{}), v_opaque) end
            do return R.None end
        end
    end
    error("no matching clause for ck_module_symbol")
end)
    _mod6["ck_module_symbol"] = _fn255
_fn256 = R.fn("ck_builtin_symbol", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return R.call(_fn250, "builtin", R.call(_fn252, v_name), R.map("",{}), false) end
            do return R.None end
        end
    end
    error("no matching clause for ck_builtin_symbol")
end)
    _mod6["ck_builtin_symbol"] = _fn256
_fn257 = R.fn("ck_item_in_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for ck_item_in_list")
end)
    _mod6["ck_item_in_list"] = _fn257
_fn258 = R.fn("ck_map_has", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"m", "key"},false,false) then
            local v_m = R.patternArg(A,K,0, "m")
            local v_key = R.patternArg(A,K,1, "key")
            do return R.call(P["has_key"], v_m, v_key) end
            do return R.None end
        end
    end
    error("no matching clause for ck_map_has")
end)
    _mod6["ck_map_has"] = _fn258
_fn259 = R.fn("ck_starts_with", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "prefix"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_prefix = R.patternArg(A,K,1, "prefix")
            do return (R.bin(">=", R.call(P["len"], v_s), R.call(P["len"], v_prefix)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.call(P["len"], v_prefix)), v_prefix)) end
            do return R.None end
        end
    end
    error("no matching clause for ck_starts_with")
end)
    _mod6["ck_starts_with"] = _fn259
_fn260 = R.fn("ck_upper_first", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            if R.bin("==", R.call(P["len"], v_name), R.num("0")) then
                do return false end
            end
            local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1"))
            if (R.bin(">=", v_c, R.num("65")) and R.bin("<=", v_c, R.num("90"))) then
                do return true end
            end
            if (R.bin("==", v_c, R.num("36")) and R.bin(">", R.call(P["len"], v_name), R.num("1"))) then
                local v_c2 = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("2"))
                do return ((R.bin(">=", v_c2, R.num("65")) and R.bin("<=", v_c2, R.num("90"))) or (R.bin(">=", v_c2, R.num("97")) and R.bin("<=", v_c2, R.num("122")))) end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for ck_upper_first")
end)
    _mod6["ck_upper_first"] = _fn260
_fn261 = R.fn("ck_lower_first", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            if R.bin("==", R.call(P["len"], v_name), R.num("0")) then
                do return false end
            end
            local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("1"))
            if (R.bin(">=", v_c, R.num("97")) and R.bin("<=", v_c, R.num("122"))) then
                do return true end
            end
            if (R.bin("==", v_c, R.num("36")) and R.bin(">", R.call(P["len"], v_name), R.num("1"))) then
                local v_c2 = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, R.num("2"))
                do return (R.bin(">=", v_c2, R.num("97")) and R.bin("<=", v_c2, R.num("122"))) end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for ck_lower_first")
end)
    _mod6["ck_lower_first"] = _fn261
_fn262 = R.fn("ck_reset", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"file"},false,false) then
            local v_file = R.patternArg(A,K,0, "file")
            v_priv_ck_scopes = R.list(R.map("",{}))
            v_priv_ck_module = R.list()
            v_priv_ck_loops = R.num("0")
            v_priv_ck_labels = R.list()
            v_priv_ck_depth = R.num("0")
            v_priv_ck_generics = R.list()
            v_priv_ck_handler = false
            v_priv_ck_file = v_file
            v_priv_ck_builtins = R.map("",{})
            for _item in R.iter(R.call(R.field(_mod5, "builtin_list"))) do
                local v_name = _item
                R.set(v_priv_ck_builtins, v_name, R.call(_fn256, v_name))
            end
            v_priv_ck_builtin_modules = R.map("",{})
            local v_fun_tools = R.call(_fn255, "FunTools", false)
            R.set(R.get(v_fun_tools, R.num("2")), "wraps", R.call(_fn254, "wraps"))
            R.set(v_priv_ck_builtin_modules, "FunTools", v_fun_tools)
            local v_fail_mod = R.call(_fn255, "Fail", false)
            R.set(R.get(v_fail_mod, R.num("2")), "fail", R.call(_fn254, "fail"))
            R.set(v_priv_ck_builtin_modules, "Fail", v_fail_mod)
            R.set(v_priv_ck_builtin_modules, "C", R.call(_fn255, "C", true))
            R.set(v_priv_ck_builtin_modules, "Lua", R.call(_fn255, "Lua", true))
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_reset")
end)
    _mod6["ck_reset"] = _fn262
_fn263 = R.fn("ck_push", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do local unused = R.call(P["push_back"], v_priv_ck_scopes, R.map("",{})) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_push")
end)
    _mod6["ck_push"] = _fn263
_fn264 = R.fn("ck_pop", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do local unused = R.call(P["remove"], v_priv_ck_scopes, R.bin("-", R.call(P["len"], v_priv_ck_scopes), R.num("1"))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_pop")
end)
    _mod6["ck_pop"] = _fn264
_fn265 = R.fn("ck_scope_lookup", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_i = R.bin("-", R.call(P["len"], v_priv_ck_scopes), R.num("1"))
            while R.bin(">=", v_i, R.num("0")) do
                local v_scope = R.get(v_priv_ck_scopes, v_i)
                if R.call(_fn258, v_scope, v_name) then
                    do return R.get(v_scope, v_name) end
                end
                v_i = R.bin("-", v_i, R.num("1"))
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ck_scope_lookup")
end)
    _mod6["ck_scope_lookup"] = _fn265
_fn266 = R.fn("ck_lookup", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_sym = R.call(_fn265, v_name)
            if R.bin(">", R.call(P["len"], v_sym), R.num("0")) then
                do return v_sym end
            end
            if R.call(_fn258, v_priv_ck_builtin_modules, v_name) then
                do return R.get(v_priv_ck_builtin_modules, v_name) end
            end
            if R.call(_fn258, v_priv_ck_builtins, v_name) then
                do return R.get(v_priv_ck_builtins, v_name) end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ck_lookup")
end)
    _mod6["ck_lookup"] = _fn266
_fn267 = R.fn("ck_shadowed", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return R.bin(">", R.call(P["len"], R.call(_fn265, v_name)), R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for ck_shadowed")
end)
    _mod6["ck_shadowed"] = _fn267
_fn268 = R.fn("ck_declare_member", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name", "sym"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_sym = R.patternArg(A,K,1, "sym")
            if R.bin(">", R.call(P["len"], v_priv_ck_module), R.num("0")) then
                R.set(R.get(v_priv_ck_module, R.num("2")), v_name, v_sym)
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_declare_member")
end)
    _mod6["ck_declare_member"] = _fn268
_fn269 = R.fn("ck_declare", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name", "sym"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_sym = R.patternArg(A,K,1, "sym")
            local v_scope = R.get(v_priv_ck_scopes, R.bin("-", R.call(P["len"], v_priv_ck_scopes), R.num("1")))
            R.set(v_scope, v_name, v_sym)
            do local unused = R.call(_fn268, v_name, v_sym) end
            do return v_sym end
            do return R.None end
        end
    end
    error("no matching clause for ck_declare")
end)
    _mod6["ck_declare"] = _fn269
_fn270 = R.fn("ck_declare_local", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name", "sym"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_sym = R.patternArg(A,K,1, "sym")
            local v_scope = R.get(v_priv_ck_scopes, R.bin("-", R.call(P["len"], v_priv_ck_scopes), R.num("1")))
            R.set(v_scope, v_name, v_sym)
            do return v_sym end
            do return R.None end
        end
    end
    error("no matching clause for ck_declare_local")
end)
    _mod6["ck_declare_local"] = _fn270
_fn271 = R.fn("ck_error_code", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "code", "msg"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_code = R.patternArg(A,K,1, "code")
            local v_msg = R.patternArg(A,K,2, "msg")
            local v_file = R.call(R.field(_mod1, "node_file"), v_node, v_priv_ck_file)
            local v_line = R.call(R.field(_mod1, "node_line"), v_node)
            local v_col = R.call(R.field(_mod1, "node_col"), v_node)
            do local unused = R.call(R.field(_mod1, "add_error"), v_file, v_line, v_col, v_msg, v_code) end
            do local unused = R.call(R.field(_mod1, "record_node_error"), v_node, v_code, v_msg) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_error_code")
end)
    _mod6["ck_error_code"] = _fn271
_fn272 = R.fn("ck_error", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "msg"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_msg = R.patternArg(A,K,1, "msg")
            do local unused = R.call(_fn271, v_node, "syntax", v_msg) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_error")
end)
    _mod6["ck_error"] = _fn272
_fn273 = R.fn("ck_warn", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "code", "msg"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_code = R.patternArg(A,K,1, "code")
            local v_msg = R.patternArg(A,K,2, "msg")
            local v_file = R.call(R.field(_mod1, "node_file"), v_node, v_priv_ck_file)
            local v_line = R.call(R.field(_mod1, "node_line"), v_node)
            local v_col = R.call(R.field(_mod1, "node_col"), v_node)
            do local unused = R.call(R.field(_mod1, "add_warning"), v_file, v_line, v_col, v_msg, v_code) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_warn")
end)
    _mod6["ck_warn"] = _fn273
_fn274 = R.fn("ck_error_msg", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "msg"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_msg = R.patternArg(A,K,1, "msg")
            do local unused = R.call(_fn272, v_node, v_msg) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_error_msg")
end)
    _mod6["ck_error_msg"] = _fn274
_fn275 = R.fn("ck_enter_function", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_saved = R.list(v_priv_ck_module, v_priv_ck_loops, v_priv_ck_labels, v_priv_ck_depth)
            v_priv_ck_module = R.list()
            v_priv_ck_loops = R.num("0")
            v_priv_ck_labels = R.list()
            v_priv_ck_depth = R.bin("+", v_priv_ck_depth, R.num("1"))
            do return v_saved end
            do return R.None end
        end
    end
    error("no matching clause for ck_enter_function")
end)
    _mod6["ck_enter_function"] = _fn275
_fn276 = R.fn("ck_leave_function", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"saved"},false,false) then
            local v_saved = R.patternArg(A,K,0, "saved")
            v_priv_ck_module = R.get(v_saved, R.num("0"))
            v_priv_ck_loops = R.get(v_saved, R.num("1"))
            v_priv_ck_labels = R.get(v_saved, R.num("2"))
            v_priv_ck_depth = R.get(v_saved, R.num("3"))
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_leave_function")
end)
    _mod6["ck_leave_function"] = _fn276
_fn277 = R.fn("ck_enter_control", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_saved = v_priv_ck_module
            v_priv_ck_module = R.list()
            do return v_saved end
            do return R.None end
        end
    end
    error("no matching clause for ck_enter_control")
end)
    _mod6["ck_enter_control"] = _fn277
_fn278 = R.fn("ck_leave_control", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"saved"},false,false) then
            local v_saved = R.patternArg(A,K,0, "saved")
            v_priv_ck_module = v_saved
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_leave_control")
end)
    _mod6["ck_leave_control"] = _fn278
_fn279 = R.fn("ck_check_type_vars", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "node"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_node = R.patternArg(A,K,1, "node")
            local v_i = R.num("0")
            local v_n = R.call(P["len"], v_tokens)
            while R.bin("<", v_i, v_n) do
                local v_tok = R.get(v_tokens, v_i)
                if R.bin("==", v_tok, "'") then
                    if R.bin("<", R.bin("+", v_i, R.num("1")), v_n) then
                        local v_nxt = R.get(v_tokens, R.bin("+", v_i, R.num("1")))
                        if (R.bin("!=", v_nxt, "(") and R.bin(">", R.call(P["len"], v_nxt), R.num("0"))) then
                            local v_b = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_nxt, R.num("1"))
                            if (R.bin(">=", v_b, R.num("97")) and R.bin("<=", v_b, R.num("122"))) then
                                local v_gen_name = R.bin("+", "'", v_nxt)
                                if (not R.call(_fn257, v_priv_ck_generics, v_gen_name)) then
                                    do local unused = R.call(_fn271, v_node, "undeclared-type-parameter", R.bin("+", R.bin("+", "undeclared type parameter \"", v_gen_name), "\"")) end
                                end
                            end
                            v_i = R.bin("+", v_i, R.num("1"))
                        end
                    end
                elseif (R.bin(">", R.call(P["len"], v_tok), R.num("1")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_tok, R.num("1")), R.num("39"))) then
                    local v_b = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_tok, R.num("2"))
                    if (R.bin(">=", v_b, R.num("97")) and R.bin("<=", v_b, R.num("122"))) then
                        local v_gen_name = v_tok
                        if (not R.call(_fn257, v_priv_ck_generics, v_gen_name)) then
                            do local unused = R.call(_fn271, v_node, "undeclared-type-parameter", R.bin("+", R.bin("+", "undeclared type parameter \"", v_gen_name), "\"")) end
                        end
                    end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_type_vars")
end)
    _mod6["ck_check_type_vars"] = _fn279
_fn280 = R.fn("ck_check_annotation", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"tokens", "node"},false,false) then
            local v_tokens = R.patternArg(A,K,0, "tokens")
            local v_node = R.patternArg(A,K,1, "node")
            do local unused = R.call(_fn279, v_tokens, v_node) end
            local v_i = R.num("0")
            local v_n = R.call(P["len"], v_tokens)
            while R.bin("<", v_i, v_n) do
                local v_tok = R.get(v_tokens, v_i)
                if R.bin("==", v_tok, "[") then
                    do local unused = R.call(_fn272, v_node, "use apostrophes for type arguments, e.g. List'Book") end
                    do return R.None end
                end
                if R.bin("==", v_tok, "%") then
                    if (R.bin(">=", R.bin("+", v_i, R.num("1")), v_n) or R.bin("!=", R.get(v_tokens, R.bin("+", v_i, R.num("1"))), "{")) then
                        do local unused = R.call(_fn272, v_node, "expected { after % in map type") end
                        do return R.None end
                    end
                    v_i = R.bin("+", v_i, R.num("2"))
                    local v_seen = R.map("",{})
                    while (R.bin("<", v_i, v_n) and R.bin("!=", R.get(v_tokens, v_i), "}")) do
                        local v_key = R.get(v_tokens, v_i)
                        if (R.bin(">", R.call(P["len"], v_key), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_key, R.num("1")), R.num("64"))) then
                            v_i = R.bin("+", v_i, R.num("1"))
                        elseif (R.bin(">", R.call(P["len"], v_key), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_key, R.num("1")), R.num("34"))) then
                            v_i = R.bin("+", v_i, R.num("1"))
                        elseif ((R.bin("==", v_key, "'") and R.bin("<", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("!=", R.get(v_tokens, R.bin("+", v_i, R.num("1"))), "(")) then
                            v_key = R.bin("+", "'", R.get(v_tokens, R.bin("+", v_i, R.num("1"))))
                            v_i = R.bin("+", v_i, R.num("2"))
                        else
                            do local unused = R.call(_fn272, v_node, R.bin("+", R.bin("+", "expected atom, string or generic map key, got \"", v_key), "\"")) end
                            do return R.None end
                        end
                        if R.call(_fn258, v_seen, v_key) then
                            do local unused = R.call(_fn272, v_node, R.bin("+", "duplicate map key ", v_key)) end
                        else
                            R.set(v_seen, v_key, true)
                        end
                        if (R.bin("<", v_i, v_n) and R.bin("==", R.get(v_tokens, v_i), ",")) then
                            v_i = R.bin("+", v_i, R.num("1"))
                        elseif (R.bin(">=", v_i, v_n) or R.bin("!=", R.get(v_tokens, v_i), "}")) then
                            do local unused = R.call(_fn272, v_node, "expected , or } in map type") end
                            do return R.None end
                        end
                    end
                    if R.bin(">=", v_i, v_n) then
                        do local unused = R.call(_fn272, v_node, "expected } after required map keys") end
                        do return R.None end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_annotation")
end)
    _mod6["ck_check_annotation"] = _fn280
_fn281 = R.fn("ck_check_optional_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"parts"},false,false) then
            local v_parts = R.patternArg(A,K,0, "parts")
            if R.bin(">", R.call(P["len"], v_parts), R.num("0")) then
                do local unused = R.call(_fn294, R.get(v_parts, R.num("0"))) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_optional_expr")
end)
    _mod6["ck_check_optional_expr"] = _fn281
_fn282 = R.fn("ck_check_args", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"args"},false,false) then
            local v_args = R.patternArg(A,K,0, "args")
            for _item in R.iter(v_args) do
                local v_a = _item
                if (R.bin(">", R.call(P["len"], v_a), R.num("0")) and R.bin("==", R.get(v_a, R.num("0")), "spread")) then
                    do local unused = R.call(_fn294, R.get(v_a, R.num("1"))) end
                elseif (R.bin(">", R.call(P["len"], v_a), R.num("0")) and R.bin("==", R.get(v_a, R.num("0")), "kwspread")) then
                    do local unused = R.call(_fn294, R.get(v_a, R.num("1"))) end
                elseif (R.bin(">", R.call(P["len"], v_a), R.num("0")) and R.bin("==", R.get(v_a, R.num("0")), "named")) then
                    do local unused = R.call(_fn294, R.get(v_a, R.num("2"))) end
                else
                    do local unused = R.call(_fn294, v_a) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_args")
end)
    _mod6["ck_check_args"] = _fn282
_fn283 = R.fn("ck_bind_pattern", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat", "seen"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_seen = R.patternArg(A,K,1, "seen")
            if R.bin("==", R.call(P["len"], v_pat), R.num("0")) then
                do return R.None end
            end
            local v_tag = R.get(v_pat, R.num("0"))
            if R.bin("==", v_tag, "pwild") then
                do return R.None end
            end
            if R.bin("==", v_tag, "pvar") then
                local v_name = R.get(v_pat, R.num("1"))
                if R.bin("==", v_name, "_") then
                    do return R.None end
                end
                if R.call(_fn258, v_seen, v_name) then
                    do return R.None end
                end
                R.set(v_seen, v_name, true)
                do local unused = R.call(_fn269, v_name, R.call(_fn253, v_name)) end
                do return R.None end
            end
            if R.bin("==", v_tag, "pann") then
                do local unused = R.call(_fn280, R.get(v_pat, R.num("2")), R.get(v_pat, R.num("1"))) end
                do local unused = R.call(_fn283, R.get(v_pat, R.num("1")), v_seen) end
                do return R.None end
            end
            if R.bin("==", v_tag, "plit") then
                local v_value = R.get(v_pat, R.num("1"))
                if (R.bin(">", R.call(P["len"], v_value), R.num("0")) and R.bin("==", R.get(v_value, R.num("0")), "var")) then
                    local v_name = R.get(v_value, R.num("1"))
                    if (R.call(_fn258, v_seen, v_name) and (not R.call(_fn251, v_name))) then
                        do local unused = R.call(_fn272, v_value, R.bin("+", R.bin("+", "cannot pin \"", v_name), "\" bound earlier in the same pattern; repeat the bare name to require equality")) end
                    else
                        do local unused = R.call(_fn294, v_value) end
                    end
                else
                    do local unused = R.call(_fn294, v_value) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "pprefix") then
                do local unused = R.call(_fn294, R.get(v_pat, R.num("1"))) end
                do local unused = R.call(_fn283, R.get(v_pat, R.num("2")), v_seen) end
                do return R.None end
            end
            if R.bin("==", v_tag, "plist") then
                for _item in R.iter(R.get(v_pat, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(_fn283, v_item, v_seen) end
                end
                if R.bin(">", R.call(P["len"], v_pat), R.num("2")) then
                    for _item in R.iter(R.get(v_pat, R.num("2"))) do
                        local v_rest = _item
                        do local unused = R.call(_fn283, v_rest, v_seen) end
                    end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "ptuple") then
                for _item in R.iter(R.get(v_pat, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(_fn283, v_item, v_seen) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "ptag") then
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_item = _item
                    do local unused = R.call(_fn283, v_item, v_seen) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "pmap") then
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_key = _item
                    do local unused = R.call(_fn294, v_key) end
                end
                for _item in R.iter(R.get(v_pat, R.num("3"))) do
                    local v_child = _item
                    do local unused = R.call(_fn283, v_child, v_seen) end
                end
                do return R.None end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_bind_pattern")
end)
    _mod6["ck_bind_pattern"] = _fn283
_fn284 = R.fn("ck_bind_params", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"params", "defaults", "rest", "kw"},false,false) then
            local v_params = R.patternArg(A,K,0, "params")
            local v_defaults = R.patternArg(A,K,1, "defaults")
            local v_rest = R.patternArg(A,K,2, "rest")
            local v_kw = R.patternArg(A,K,3, "kw")
            local v_seen = R.map("",{})
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_params)) do
                if (R.bin("<", v_i, R.call(P["len"], v_defaults)) and R.bin(">", R.call(P["len"], R.get(v_defaults, v_i)), R.num("0"))) then
                    do local unused = R.call(_fn294, R.get(R.get(v_defaults, v_i), R.num("0"))) end
                end
                do local unused = R.call(_fn283, R.get(v_params, v_i), v_seen) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin(">", R.call(P["len"], v_rest), R.num("0")) then
                do local unused = R.call(_fn283, v_rest, v_seen) end
            end
            if R.bin(">", R.call(P["len"], v_kw), R.num("0")) then
                do local unused = R.call(_fn283, v_kw, v_seen) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_bind_params")
end)
    _mod6["ck_bind_params"] = _fn284
_fn285 = R.fn("ck_literal_string", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            if (R.bin("<", R.call(P["len"], v_node), R.num("2")) or R.bin("!=", R.get(v_node, R.num("0")), "str")) then
                do return false end
            end
            local v_raw = R.get(v_node, R.num("1"))
            if R.bin("<", R.call(P["len"], v_raw), R.num("2")) then
                do return false end
            end
            if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, R.num("1")), R.num("96")) then
                do return true end
            end
            local v_i = R.num("2")
            local v_last = R.bin("-", R.call(P["len"], v_raw), R.num("1"))
            while R.bin("<=", v_i, v_last) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_raw, v_i)
                if R.bin("==", v_c, R.num("92")) then
                    v_i = R.bin("+", v_i, R.num("2"))
                elseif R.bin("==", v_c, R.num("123")) then
                    do return false end
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for ck_literal_string")
end)
    _mod6["ck_literal_string"] = _fn285
_fn286 = R.fn("ck_blocking_arg", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"a"},false,false) then
            local v_a = R.patternArg(A,K,0, "a")
            if R.bin("==", R.call(P["len"], v_a), R.num("0")) then
                do return R.list() end
            end
            if (R.bin("==", R.get(v_a, R.num("0")), "spread") or R.bin("==", R.get(v_a, R.num("0")), "kwspread")) then
                do return R.call(_fn287, R.get(v_a, R.num("1"))) end
            end
            if R.bin("==", R.get(v_a, R.num("0")), "named") then
                do return R.call(_fn287, R.get(v_a, R.num("2"))) end
            end
            do return R.call(_fn287, v_a) end
            do return R.None end
        end
    end
    error("no matching clause for ck_blocking_arg")
end)
    _mod6["ck_blocking_arg"] = _fn286
_fn287 = R.fn("ck_blocking_scan", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            if R.bin("==", R.call(P["len"], v_node), R.num("0")) then
                do return R.list() end
            end
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "call") then
                local v_fn = R.get(v_node, R.num("1"))
                if ((R.bin(">", R.call(P["len"], v_fn), R.num("0")) and R.bin("==", R.get(v_fn, R.num("0")), "var")) and R.bin("==", R.get(v_fn, R.num("1")), "ask")) then
                    do return v_node end
                end
                if ((R.bin(">", R.call(P["len"], v_fn), R.num("0")) and R.bin("==", R.get(v_fn, R.num("0")), "field")) and R.bin("==", R.get(v_fn, R.num("2")), "ask")) then
                    do return v_node end
                end
                local v_found = R.call(_fn287, v_fn)
                if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                    do return v_found end
                end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    v_found = R.call(_fn286, v_a)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.list() end
            end
            if ((R.bin("==", v_tag, "field") or R.bin("==", v_tag, "index")) or R.bin("==", v_tag, "propagate")) then
                local v_found = R.call(_fn287, R.get(v_node, R.num("1")))
                if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                    do return v_found end
                end
                if R.bin("==", v_tag, "index") then
                    do return R.call(_fn287, R.get(v_node, R.num("2"))) end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "unary") then
                do return R.call(_fn287, R.get(v_node, R.num("2"))) end
            end
            if R.bin("==", v_tag, "binary") then
                local v_found = R.call(_fn287, R.get(v_node, R.num("2")))
                if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                    do return v_found end
                end
                do return R.call(_fn287, R.get(v_node, R.num("3"))) end
            end
            if (R.bin("==", v_tag, "list") or R.bin("==", v_tag, "tuple")) then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_item = _item
                    local v_found = R.call(_fn287, v_item)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "maplit") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_k = _item
                    local v_found = R.call(_fn287, v_k)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                for _item in R.iter(R.get(v_node, R.num("3"))) do
                    local v_v = _item
                    local v_found = R.call(_fn287, v_v)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "tag") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    local v_found = R.call(_fn286, v_a)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "spawn") then
                do return R.call(_fn287, R.get(v_node, R.num("1"))) end
            end
            if R.bin("==", v_tag, "decorate") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_d = _item
                    local v_found = R.call(_fn287, v_d)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.call(_fn287, R.get(v_node, R.num("2"))) end
            end
            if R.bin("==", v_tag, "closure") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_st = _item
                    local v_found = R.call(_fn289, v_st)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "ifexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_br = _item
                    local v_found = R.call(_fn287, R.get(v_br, R.num("0")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                    v_found = R.call(_fn288, R.get(v_br, R.num("1")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.call(_fn288, R.get(v_node, R.num("2"))) end
            end
            if R.bin("==", v_tag, "matchexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_sub = _item
                    local v_found = R.call(_fn287, v_sub)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_arm = _item
                    if R.bin(">", R.call(P["len"], R.get(v_arm, R.num("1"))), R.num("0")) then
                        local v_found = R.call(_fn287, R.get(R.get(v_arm, R.num("1")), R.num("0")))
                        if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                            do return v_found end
                        end
                    end
                    local v_found = R.call(_fn288, R.get(v_arm, R.num("2")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "loopexpr") then
                if R.bin("==", R.get(v_node, R.num("1")), "while") then
                    local v_found = R.call(_fn287, R.get(v_node, R.num("2")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                elseif (R.bin("==", R.get(v_node, R.num("1")), "for") or R.bin("==", R.get(v_node, R.num("1")), "efor")) then
                    local v_found = R.call(_fn287, R.get(v_node, R.num("4")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.call(_fn288, R.get(v_node, R.num("5"))) end
            end
            if (R.bin("==", v_tag, "handle") or R.bin("==", v_tag, "handle_multi")) then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_cl = _item
                    if R.bin(">", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                        local v_found = R.call(_fn287, R.get(R.get(v_cl, R.num("2")), R.num("0")))
                        if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                            do return v_found end
                        end
                    end
                    local v_found = R.call(_fn288, R.get(v_cl, R.num("3")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.call(_fn288, R.get(v_node, R.num("3"))) end
            end
            if R.bin("==", v_tag, "handle_named") then
                do return R.call(_fn288, R.get(v_node, R.num("2"))) end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ck_blocking_scan")
end)
    _mod6["ck_blocking_scan"] = _fn287
_fn288 = R.fn("ck_blocking_stmts", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                local v_found = R.call(_fn289, v_st)
                if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                    do return v_found end
                end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ck_blocking_stmts")
end)
    _mod6["ck_blocking_stmts"] = _fn288
_fn289 = R.fn("ck_blocking_stmt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            if R.bin("==", R.call(P["len"], v_st), R.num("0")) then
                do return R.list() end
            end
            local v_tag = R.get(v_st, R.num("0"))
            if R.bin("==", v_tag, "decl") then
                do return R.call(_fn287, R.get(v_st, R.num("2"))) end
            end
            if R.bin("==", v_tag, "decl_typed") then
                do return R.call(_fn287, R.get(v_st, R.num("3"))) end
            end
            if (R.bin("==", v_tag, "destructure") or R.bin("==", v_tag, "assign")) then
                do return R.call(_fn287, R.get(v_st, R.num("2"))) end
            end
            if (((R.bin("==", v_tag, "expr") or R.bin("==", v_tag, "return")) or R.bin("==", v_tag, "yield")) or R.bin("==", v_tag, "break_value")) then
                do return R.call(_fn287, R.get(v_st, R.num("1"))) end
            end
            if R.bin("==", v_tag, "send") then
                local v_found = R.call(_fn287, R.get(v_st, R.num("1")))
                if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                    do return v_found end
                end
                do return R.call(_fn287, R.get(v_st, R.num("2"))) end
            end
            if R.bin("==", v_tag, "if") then
                for _item in R.iter(R.get(v_st, R.num("1"))) do
                    local v_br = _item
                    local v_found = R.call(_fn287, R.get(v_br, R.num("0")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                    v_found = R.call(_fn288, R.get(v_br, R.num("1")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.call(_fn288, R.get(v_st, R.num("2"))) end
            end
            if R.bin("==", v_tag, "while") then
                local v_found = R.call(_fn287, R.get(v_st, R.num("1")))
                if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                    do return v_found end
                end
                do return R.call(_fn288, R.get(v_st, R.num("2"))) end
            end
            if R.bin("==", v_tag, "loop") then
                do return R.call(_fn288, R.get(v_st, R.num("1"))) end
            end
            if R.bin("==", v_tag, "for") then
                local v_found = R.call(_fn287, R.get(v_st, R.num("2")))
                if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                    do return v_found end
                end
                do return R.call(_fn288, R.get(v_st, R.num("3"))) end
            end
            if (R.bin("==", v_tag, "labeled") or R.bin("==", v_tag, "mod")) then
                do return R.call(_fn288, R.get(v_st, R.num("2"))) end
            end
            if (R.bin("==", v_tag, "fun") or R.bin("==", v_tag, "op")) then
                for _item in R.iter(R.get(v_st, R.num("2"))) do
                    local v_cl = _item
                    for _item in R.iter(R.get(v_cl, R.num("1"))) do
                        local v_d = _item
                        if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                            local v_found = R.call(_fn287, R.get(v_d, R.num("0")))
                            if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                                do return v_found end
                            end
                        end
                    end
                    if R.bin(">", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                        local v_found = R.call(_fn287, R.get(R.get(v_cl, R.num("2")), R.num("0")))
                        if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                            do return v_found end
                        end
                    end
                    local v_found = R.call(_fn288, R.get(v_cl, R.num("3")))
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do return v_found end
                    end
                end
                do return R.list() end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ck_blocking_stmt")
end)
    _mod6["ck_blocking_stmt"] = _fn289
_fn290 = R.fn("ck_sort_call", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "name"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_name = R.patternArg(A,K,1, "name")
            for _item in R.iter(R.get(v_node, R.num("2"))) do
                local v_a = _item
                local v_val = v_a
                if (R.bin(">", R.call(P["len"], v_a), R.num("0")) and R.bin("==", R.get(v_a, R.num("0")), "named")) then
                    v_val = R.get(v_a, R.num("2"))
                end
                if (R.bin(">", R.call(P["len"], v_val), R.num("0")) and R.bin("==", R.get(v_val, R.num("0")), "closure")) then
                    local v_found = R.call(_fn287, v_val)
                    if R.bin(">", R.call(P["len"], v_found), R.num("0")) then
                        do local unused = R.call(_fn271, v_found, "blocking-callback", "blocking operation in sort callback") end
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_sort_call")
end)
    _mod6["ck_sort_call"] = _fn290
_fn291 = R.fn("ck_call", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"expr"},false,false) then
            local v_expr = R.patternArg(A,K,0, "expr")
            local v_fn = R.get(v_expr, R.num("1"))
            do local unused = R.call(_fn294, v_fn) end
            do local unused = R.call(_fn282, R.get(v_expr, R.num("2"))) end
            if ((R.bin(">", R.call(P["len"], v_fn), R.num("0")) and R.bin("==", R.get(v_fn, R.num("0")), "var")) and (not R.call(_fn267, R.get(v_fn, R.num("1"))))) then
                local v_name = R.get(v_fn, R.num("1"))
                if (R.bin("==", v_name, "sort") or R.bin("==", v_name, "sorted")) then
                    if R.call(_fn258, v_priv_ck_builtins, v_name) then
                        do local unused = R.call(_fn290, v_expr, v_name) end
                    end
                elseif R.bin("==", v_name, "C") then
                    if R.bin("==", R.call(P["len"], R.get(v_expr, R.num("2"))), R.num("0")) then
                        do local unused = R.call(_fn272, v_expr, "C expects a literal function name") end
                    elseif (not R.call(_fn285, R.get(R.get(v_expr, R.num("2")), R.num("0")))) then
                        do local unused = R.call(_fn272, R.get(R.get(v_expr, R.num("2")), R.num("0")), "C expects a literal function name") end
                    end
                end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ck_call")
end)
    _mod6["ck_call"] = _fn291
_fn292 = R.fn("ck_path_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            if R.bin("==", R.call(P["len"], v_node), R.num("0")) then
                do return "" end
            end
            if R.bin("==", R.get(v_node, R.num("0")), "var") then
                do return R.get(v_node, R.num("1")) end
            end
            if R.bin("==", R.get(v_node, R.num("0")), "field") then
                local v_base = R.call(_fn292, R.get(v_node, R.num("1")))
                if R.bin("!=", v_base, "") then
                    do return R.bin("+", R.bin("+", v_base, "."), R.get(v_node, R.num("2"))) end
                end
                do return R.get(v_node, R.num("2")) end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for ck_path_name")
end)
    _mod6["ck_path_name"] = _fn292
_fn293 = R.fn("ck_member", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"mod_sym", "mod_name", "member_name", "node"},false,false) then
            local v_mod_sym = R.patternArg(A,K,0, "mod_sym")
            local v_mod_name = R.patternArg(A,K,1, "mod_name")
            local v_member_name = R.patternArg(A,K,2, "member_name")
            local v_node = R.patternArg(A,K,3, "node")
            if (R.bin("==", R.call(P["len"], v_mod_sym), R.num("0")) or R.bin("!=", R.get(v_mod_sym, R.num("0")), "module")) then
                do return R.list() end
            end
            if R.get(v_mod_sym, R.num("3")) then
                do return R.call(_fn253, v_member_name) end
            end
            local v_members = R.get(v_mod_sym, R.num("2"))
            if (not R.call(_fn258, v_members, v_member_name)) then
                do local unused = R.call(_fn271, v_node, "unknown-member", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "module \"", v_mod_name), "\" has no public member \""), v_member_name), "\"")) end
                do return R.list() end
            end
            local v_sym = R.get(v_members, v_member_name)
            if R.get(v_sym, R.num("1")) then
                do local unused = R.call(_fn271, v_node, "private-access", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "module \"", v_mod_name), "\" member \""), v_member_name), "\" is private")) end
                do return R.list() end
            end
            do return v_sym end
            do return R.None end
        end
    end
    error("no matching clause for ck_member")
end)
    _mod6["ck_member"] = _fn293
_fn294 = R.fn("ck_check_expr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"expr"},false,false) then
            local v_expr = R.patternArg(A,K,0, "expr")
            if R.bin("==", R.call(P["len"], v_expr), R.num("0")) then
                do return R.list() end
            end
            local v_tag = R.get(v_expr, R.num("0"))
            if R.bin("==", v_tag, "var") then
                local v_name = R.get(v_expr, R.num("1"))
                local v_sym = R.call(_fn266, v_name)
                if R.bin("==", R.call(P["len"], v_sym), R.num("0")) then
                    do local unused = R.call(_fn271, v_expr, "undefined-variable", R.bin("+", R.bin("+", "undefined variable \"", v_name), "\"")) end
                end
                do return v_sym end
            end
            if ((((R.bin("==", v_tag, "atom") or R.bin("==", v_tag, "num")) or R.bin("==", v_tag, "str")) or R.bin("==", v_tag, "bool")) or R.bin("==", v_tag, "none")) then
                do return R.list() end
            end
            if (R.bin("==", v_tag, "list") or R.bin("==", v_tag, "tuple")) then
                for _item in R.iter(R.get(v_expr, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(_fn294, v_item) end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "maplit") then
                for _item in R.iter(R.get(v_expr, R.num("2"))) do
                    local v_key = _item
                    do local unused = R.call(_fn294, v_key) end
                end
                for _item in R.iter(R.get(v_expr, R.num("3"))) do
                    local v_val = _item
                    do local unused = R.call(_fn294, v_val) end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "unary") then
                do local unused = R.call(_fn294, R.get(v_expr, R.num("2"))) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "binary") then
                do local unused = R.call(_fn294, R.get(v_expr, R.num("2"))) end
                do local unused = R.call(_fn294, R.get(v_expr, R.num("3"))) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "call") then
                do return R.call(_fn291, v_expr) end
            end
            if R.bin("==", v_tag, "field") then
                local v_base = R.get(v_expr, R.num("1"))
                local v_recv = R.call(_fn294, v_base)
                if (R.bin(">", R.call(P["len"], v_recv), R.num("0")) and R.bin("==", R.get(v_recv, R.num("0")), "module")) then
                    local v_mod_name = R.call(_fn292, v_base)
                    if R.bin("==", v_mod_name, "") then
                        v_mod_name = "?"
                    end
                    do return R.call(_fn293, v_recv, v_mod_name, R.get(v_expr, R.num("2")), v_expr) end
                end
                do return R.list() end
            end
            if R.bin("==", v_tag, "index") then
                do local unused = R.call(_fn294, R.get(v_expr, R.num("1"))) end
                do local unused = R.call(_fn294, R.get(v_expr, R.num("2"))) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "propagate") then
                if R.bin("==", v_priv_ck_depth, R.num("0")) then
                    do local unused = R.call(_fn271, v_expr, "outside-function", "? outside function") end
                end
                do local unused = R.call(_fn294, R.get(v_expr, R.num("1"))) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "tag") then
                do local unused = R.call(_fn282, R.get(v_expr, R.num("2"))) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "spawn") then
                do local unused = R.call(_fn294, R.get(v_expr, R.num("1"))) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "decorate") then
                for _item in R.iter(R.get(v_expr, R.num("1"))) do
                    local v_d = _item
                    do local unused = R.call(_fn294, v_d) end
                end
                do local unused = R.call(_fn294, R.get(v_expr, R.num("2"))) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "ifexpr") then
                local v_saved = R.call(_fn277)
                for _item in R.iter(R.get(v_expr, R.num("1"))) do
                    local v_br = _item
                    do local unused = R.call(_fn294, R.get(v_br, R.num("0"))) end
                    do local unused = R.call(_fn263) end
                    do local unused = R.call(_fn305, R.get(v_br, R.num("1"))) end
                    do local unused = R.call(_fn264) end
                end
                do local unused = R.call(_fn263) end
                do local unused = R.call(_fn305, R.get(v_expr, R.num("2"))) end
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn278, v_saved) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "matchexpr") then
                local v_saved = R.call(_fn277)
                for _item in R.iter(R.get(v_expr, R.num("1"))) do
                    local v_sub = _item
                    do local unused = R.call(_fn294, v_sub) end
                end
                for _item in R.iter(R.get(v_expr, R.num("2"))) do
                    local v_arm = _item
                    do local unused = R.call(_fn263) end
                    local v_seen = R.map("",{})
                    do local unused = R.call(_fn283, R.get(v_arm, R.num("0")), v_seen) end
                    do local unused = R.call(_fn281, R.get(v_arm, R.num("1"))) end
                    do local unused = R.call(_fn305, R.get(v_arm, R.num("2"))) end
                    do local unused = R.call(_fn264) end
                end
                do local unused = R.call(_fn278, v_saved) end
                do local unused = R.call(_fn321, R.get(v_expr, R.num("2")), v_expr) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "loopexpr") then
                local v_saved = R.call(_fn277)
                local v_kind = R.get(v_expr, R.num("1"))
                if R.bin("==", v_kind, "while") then
                    do local unused = R.call(_fn294, R.get(v_expr, R.num("2"))) end
                    do local unused = R.call(_fn263) end
                    v_priv_ck_loops = R.bin("+", v_priv_ck_loops, R.num("1"))
                    do local unused = R.call(_fn305, R.get(v_expr, R.num("5"))) end
                    v_priv_ck_loops = R.bin("-", v_priv_ck_loops, R.num("1"))
                    do local unused = R.call(_fn264) end
                elseif (R.bin("==", v_kind, "for") or R.bin("==", v_kind, "efor")) then
                    do local unused = R.call(_fn294, R.get(v_expr, R.num("4"))) end
                    do local unused = R.call(_fn263) end
                    local v_seen = R.map("",{})
                    do local unused = R.call(_fn283, R.get(v_expr, R.num("3")), v_seen) end
                    v_priv_ck_loops = R.bin("+", v_priv_ck_loops, R.num("1"))
                    do local unused = R.call(_fn305, R.get(v_expr, R.num("5"))) end
                    v_priv_ck_loops = R.bin("-", v_priv_ck_loops, R.num("1"))
                    do local unused = R.call(_fn264) end
                else
                    do local unused = R.call(_fn263) end
                    v_priv_ck_loops = R.bin("+", v_priv_ck_loops, R.num("1"))
                    do local unused = R.call(_fn305, R.get(v_expr, R.num("5"))) end
                    v_priv_ck_loops = R.bin("-", v_priv_ck_loops, R.num("1"))
                    do local unused = R.call(_fn264) end
                end
                do local unused = R.call(_fn278, v_saved) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "closure") then
                local v_saved = R.call(_fn275)
                do local unused = R.call(_fn263) end
                do local unused = R.call(_fn284, R.get(v_expr, R.num("1")), R.list(), R.get(v_expr, R.num("3")), R.get(v_expr, R.num("4"))) end
                do local unused = R.call(_fn305, R.get(v_expr, R.num("2"))) end
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn276, v_saved) end
                do return R.list() end
            end
            if R.bin("==", v_tag, "handle_named") then
                local v_name = R.get(v_expr, R.num("1"))
                local v_sym = R.call(_fn266, v_name)
                if R.bin("==", R.call(P["len"], v_sym), R.num("0")) then
                    do local unused = R.call(_fn271, v_expr, "undefined-variable", R.bin("+", R.bin("+", "unknown handler \"", v_name), "\"")) end
                elseif R.bin("==", R.get(v_sym, R.num("0")), "module") then
                    do local unused = R.call(_fn271, v_expr, "syntax", R.bin("+", R.bin("+", "\"", v_name), "\" is not a handler")) end
                end
                local v_saved = R.call(_fn275)
                do local unused = R.call(_fn263) end
                do local unused = R.call(_fn305, R.get(v_expr, R.num("2"))) end
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn276, v_saved) end
                do return R.list() end
            end
            if (R.bin("==", v_tag, "handle") or R.bin("==", v_tag, "handle_multi")) then
                local v_effects = R.list()
                if R.bin("==", v_tag, "handle_multi") then
                    v_effects = R.get(v_expr, R.num("1"))
                else
                    v_effects = R.list(R.get(v_expr, R.num("1")))
                end
                local v_effect_syms = R.map("",{})
                for _item in R.iter(v_effects) do
                    local v_eff_name = _item
                    local v_sym = R.list()
                    if R.bin("==", v_eff_name, "Fail") then
                        v_sym = R.get(v_priv_ck_builtin_modules, "Fail")
                    else
                        v_sym = R.call(_fn266, v_eff_name)
                    end
                    if (R.bin("==", R.call(P["len"], v_sym), R.num("0")) or R.bin("!=", R.get(v_sym, R.num("0")), "module")) then
                        do local unused = R.call(_fn271, v_expr, "undefined-variable", R.bin("+", R.bin("+", "unknown effect \"", v_eff_name), "\"")) end
                        v_sym = R.list()
                    end
                    R.set(v_effect_syms, v_eff_name, v_sym)
                end
                for _item in R.iter(R.get(v_expr, R.num("2"))) do
                    local v_cl = _item
                    local v_op_name = R.get(v_cl, R.num("0"))
                    local v_cl_eff = ""
                    if R.bin(">", R.call(P["len"], v_cl), R.num("4")) then
                        v_cl_eff = R.get(v_cl, R.num("4"))
                    end
                    if R.bin("==", v_cl_eff, "") then
                        v_cl_eff = R.get(v_effects, R.num("0"))
                    end
                    if (not R.call(_fn257, v_effects, v_cl_eff)) then
                        do local unused = R.call(_fn271, v_cl, "unknown-member", R.bin("+", R.bin("+", "effect \"", v_cl_eff), "\" is not handled here")) end
                    else
                        local v_sym = R.get(v_effect_syms, v_cl_eff)
                        if (R.bin(">", R.call(P["len"], v_sym), R.num("0")) and (not R.get(v_sym, R.num("3")))) then
                            if (not R.call(_fn258, R.get(v_sym, R.num("2")), v_op_name)) then
                                do local unused = R.call(_fn271, v_cl, "unknown-member", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "effect \"", v_cl_eff), "\" has no operation \""), v_op_name), "\"")) end
                            end
                        end
                    end
                    local v_saved = R.call(_fn275)
                    local v_old_handler = v_priv_ck_handler
                    v_priv_ck_handler = true
                    do local unused = R.call(_fn263) end
                    local v_seen = R.map("",{})
                    for _item in R.iter(R.get(v_cl, R.num("1"))) do
                        local v_pat = _item
                        do local unused = R.call(_fn283, v_pat, v_seen) end
                    end
                    do local unused = R.call(_fn281, R.get(v_cl, R.num("2"))) end
                    do local unused = R.call(_fn305, R.get(v_cl, R.num("3"))) end
                    do local unused = R.call(_fn264) end
                    v_priv_ck_handler = v_old_handler
                    do local unused = R.call(_fn276, v_saved) end
                end
                local v_saved = R.call(_fn275)
                do local unused = R.call(_fn263) end
                do local unused = R.call(_fn305, R.get(v_expr, R.num("3"))) end
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn276, v_saved) end
                do return R.list() end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_expr")
end)
    _mod6["ck_check_expr"] = _fn294
_fn295 = R.fn("ck_check_target", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"target"},false,false) then
            local v_target = R.patternArg(A,K,0, "target")
            if R.bin("==", R.call(P["len"], v_target), R.num("0")) then
                do return R.None end
            end
            local v_tag = R.get(v_target, R.num("0"))
            if R.bin("==", v_tag, "var") then
                local v_name = R.get(v_target, R.num("1"))
                if R.bin("==", R.call(P["len"], R.call(_fn266, v_name)), R.num("0")) then
                    do local unused = R.call(_fn271, v_target, "undeclared-assignment", R.bin("+", R.bin("+", "undeclared variable \"", v_name), "\"; declare with :=")) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "field") then
                do local unused = R.call(_fn295, R.get(v_target, R.num("1"))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "index") then
                do local unused = R.call(_fn295, R.get(v_target, R.num("1"))) end
                do local unused = R.call(_fn294, R.get(v_target, R.num("2"))) end
                do return R.None end
            end
            do local unused = R.call(_fn294, v_target) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_target")
end)
    _mod6["ck_check_target"] = _fn295
_fn296 = R.fn("ck_check_use", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"use_node"},false,false) then
            local v_use_node = R.patternArg(A,K,0, "use_node")
            local v_segs = R.get(v_use_node, R.num("1"))
            if R.bin("==", R.call(P["len"], v_segs), R.num("0")) then
                do return R.None end
            end
            local v_root = R.get(R.get(v_segs, R.num("0")), R.num("1"))
            local v_sym = R.call(_fn266, v_root)
            if R.bin("==", R.call(P["len"], v_sym), R.num("0")) then
                do local unused = R.call(_fn271, v_use_node, "unknown-module", R.bin("+", R.bin("+", "unknown module \"", v_root), "\"")) end
                do return R.None end
            end
            if R.bin("!=", R.get(v_sym, R.num("0")), "module") then
                do local unused = R.call(_fn271, v_use_node, "unknown-module", R.bin("+", R.bin("+", "unknown module \"", v_root), "\"")) end
                do return R.None end
            end
            if R.bin("==", R.call(P["len"], v_segs), R.num("1")) then
                do return R.None end
            end
            local v_mod_sym = v_sym
            local v_mod_name = v_root
            local v_i = R.num("1")
            while R.bin("<", v_i, R.call(P["len"], v_segs)) do
                local v_seg = R.get(v_segs, v_i)
                local v_kind = R.get(v_seg, R.num("0"))
                if R.bin("==", v_kind, "name") then
                    local v_member_name = R.get(v_seg, R.num("1"))
                    local v_member = R.call(_fn293, v_mod_sym, v_mod_name, v_member_name, v_use_node)
                    if R.bin("==", v_i, R.bin("-", R.call(P["len"], v_segs), R.num("1"))) then
                        if R.bin(">", R.call(P["len"], v_member), R.num("0")) then
                            do local unused = R.call(_fn270, v_member_name, v_member) end
                        end
                        do return R.None end
                    end
                    if (R.bin("==", R.call(P["len"], v_member), R.num("0")) or R.bin("!=", R.get(v_member, R.num("0")), "module")) then
                        do local unused = R.call(_fn271, v_use_node, "unknown-module", R.bin("+", R.bin("+", "\"", v_member_name), "\" is not a module")) end
                        do return R.None end
                    end
                    v_mod_sym = v_member
                    v_mod_name = v_member_name
                elseif R.bin("==", v_kind, "group") then
                    for _item in R.iter(R.get(v_seg, R.num("1"))) do
                        local v_name = _item
                        local v_member = R.call(_fn293, v_mod_sym, v_mod_name, v_name, v_use_node)
                        if R.bin(">", R.call(P["len"], v_member), R.num("0")) then
                            do local unused = R.call(_fn270, v_name, v_member) end
                        end
                    end
                    do return R.None end
                elseif R.bin("==", v_kind, "all") then
                    if R.get(v_mod_sym, R.num("3")) then
                        do local unused = R.call(_fn271, v_use_node, "unknown-member", R.bin("+", R.bin("+", "foreign module \"", v_mod_name), "\" needs explicit import names")) end
                        do return R.None end
                    end
                    for _item in R.iter(R.call(P["keys"], R.get(v_mod_sym, R.num("2")))) do
                        local v_name = _item
                        local v_member = R.get(R.get(v_mod_sym, R.num("2")), v_name)
                        if (not R.get(v_member, R.num("1"))) then
                            do local unused = R.call(_fn270, v_name, v_member) end
                        end
                    end
                    do return R.None end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_use")
end)
    _mod6["ck_check_use"] = _fn296
_fn297 = R.fn("ck_predeclare_body", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "include_mods"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_include_mods = R.patternArg(A,K,1, "include_mods")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.call(P["len"], v_st), R.num("0")) then
                    do local unused = R.None end
                elseif (R.bin("==", R.get(v_st, R.num("0")), "fun") and R.bin("!=", R.get(v_st, R.num("1")), "")) then
                    do local unused = R.call(_fn269, R.get(v_st, R.num("1")), R.call(_fn254, R.get(v_st, R.num("1")))) end
                elseif (R.bin("==", R.get(v_st, R.num("0")), "actor") or R.bin("==", R.get(v_st, R.num("0")), "handler")) then
                    do local unused = R.call(_fn269, R.get(v_st, R.num("1")), R.call(_fn253, R.get(v_st, R.num("1")))) end
                elseif (R.bin("==", R.get(v_st, R.num("0")), "mod") and v_include_mods) then
                    do local unused = R.call(_fn269, R.get(v_st, R.num("1")), R.call(_fn255, R.get(v_st, R.num("1")), false)) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_predeclare_body")
end)
    _mod6["ck_predeclare_body"] = _fn297
_fn298 = R.fn("ck_check_clause", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"clause"},false,false) then
            local v_clause = R.patternArg(A,K,0, "clause")
            local v_saved_gen = v_priv_ck_generics
            if R.bin(">", R.call(P["len"], v_clause), R.num("5")) then
                v_priv_ck_generics = R.get(v_clause, R.num("5"))
            else
                v_priv_ck_generics = R.list()
            end
            local v_saved = R.call(_fn275)
            do local unused = R.call(_fn263) end
            do local unused = R.call(_fn284, R.get(v_clause, R.num("0")), R.get(v_clause, R.num("1")), R.get(v_clause, R.num("6")), R.get(v_clause, R.num("7"))) end
            if (R.bin(">", R.call(P["len"], v_clause), R.num("4")) and R.bin(">", R.call(P["len"], R.get(v_clause, R.num("4"))), R.num("0"))) then
                do local unused = R.call(_fn280, R.get(v_clause, R.num("4")), v_clause) end
            end
            do local unused = R.call(_fn281, R.get(v_clause, R.num("2"))) end
            do local unused = R.call(_fn305, R.get(v_clause, R.num("3"))) end
            do local unused = R.call(_fn264) end
            do local unused = R.call(_fn276, v_saved) end
            v_priv_ck_generics = v_saved_gen
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_clause")
end)
    _mod6["ck_check_clause"] = _fn298
_fn299 = R.fn("ck_check_fun", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_kind = R.get(v_node, R.num("0"))
            local v_name = R.get(v_node, R.num("1"))
            if R.bin("==", v_kind, "fun") then
                if (not R.call(_fn261, v_name)) then
                    do local unused = R.call(_fn271, v_node, "name-case", R.bin("+", R.bin("+", "expected lowercase function name, got \"", v_name), "\"")) end
                end
                do local unused = R.call(_fn269, v_name, R.call(_fn254, v_name)) end
            end
            if R.bin(">", R.call(P["len"], v_node), R.num("3")) then
                for _item in R.iter(R.get(v_node, R.num("3"))) do
                    local v_d = _item
                    do local unused = R.call(_fn294, v_d) end
                end
            end
            for _item in R.iter(R.get(v_node, R.num("2"))) do
                local v_clause = _item
                do local unused = R.call(_fn298, v_clause) end
            end
            do local unused = R.call(_fn322, v_node) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_fun")
end)
    _mod6["ck_check_fun"] = _fn299
_fn300 = R.fn("ck_check_actor", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_name = R.get(v_node, R.num("1"))
            local v_params = R.get(v_node, R.num("2"))
            local v_states = R.get(v_node, R.num("3"))
            local v_handlers = R.get(v_node, R.num("4"))
            if (not R.call(_fn260, v_name)) then
                do local unused = R.call(_fn271, v_node, "name-case", R.bin("+", R.bin("+", "expected uppercase actor name, got \"", v_name), "\"")) end
            end
            if R.bin("!=", R.get(v_name, R.num("0")), R.num("36")) then
                do local unused = R.call(_fn269, v_name, R.call(_fn253, v_name)) end
            else
                do local unused = R.call(_fn269, v_name, R.call(_fn253, v_name)) end
            end
            local v_saved = R.call(_fn277)
            do local unused = R.call(_fn263) end
            local v_seen_params = R.map("",{})
            for _item in R.iter(v_params) do
                local v_pat = _item
                do local unused = R.call(_fn283, v_pat, v_seen_params) end
            end
            do local unused = R.call(_fn263) end
            local v_seen_states = R.map("",{})
            local v_param_names = R.map("",{})
            for _item in R.iter(R.call(P["keys"], R.get(v_priv_ck_scopes, R.bin("-", R.call(P["len"], v_priv_ck_scopes), R.num("2"))))) do
                local v_pn = _item
                R.set(v_param_names, v_pn, true)
            end
            for _item in R.iter(v_states) do
                local v_st = _item
                local v_sname = R.get(v_st, R.num("0"))
                local v_duplicate_state = false
                if R.call(_fn258, v_seen_states, v_sname) then
                    do local unused = R.call(_fn271, v_st, "syntax", R.bin("+", R.bin("+", "duplicate actor state \"", v_sname), "\"")) end
                    v_duplicate_state = true
                elseif R.call(_fn258, v_param_names, v_sname) then
                    do local unused = R.call(_fn271, v_st, "syntax", R.bin("+", R.bin("+", "actor state \"", v_sname), "\" conflicts with a parameter")) end
                    R.set(v_seen_states, v_sname, true)
                else
                    R.set(v_seen_states, v_sname, true)
                end
                if (not v_duplicate_state) then
                    do local unused = R.call(_fn280, R.get(v_st, R.num("1")), v_st) end
                    do local unused = R.call(_fn294, R.get(v_st, R.num("2"))) end
                    do local unused = R.call(_fn270, v_sname, R.call(_fn253, v_sname)) end
                end
            end
            do local unused = R.call(_fn264) end
            do local unused = R.call(_fn264) end
            do local unused = R.call(_fn263) end
            for _item in R.iter(R.call(P["keys"], v_seen_states)) do
                local v_sname = _item
                do local unused = R.call(_fn270, v_sname, R.call(_fn253, v_sname)) end
            end
            for _item in R.iter(v_handlers) do
                local v_h = _item
                local v_saved_fn = R.call(_fn275)
                local v_old_handler = v_priv_ck_handler
                v_priv_ck_handler = true
                do local unused = R.call(_fn263) end
                local v_seen = R.map("",{})
                do local unused = R.call(_fn283, R.get(v_h, R.num("0")), v_seen) end
                do local unused = R.call(_fn281, R.get(v_h, R.num("1"))) end
                do local unused = R.call(_fn305, R.get(v_h, R.num("2"))) end
                do local unused = R.call(_fn264) end
                v_priv_ck_handler = v_old_handler
                do local unused = R.call(_fn276, v_saved_fn) end
            end
            do local unused = R.call(_fn264) end
            do local unused = R.call(_fn278, v_saved) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_actor")
end)
    _mod6["ck_check_actor"] = _fn300
_fn301 = R.fn("ck_check_handler_decl", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_name = R.get(v_node, R.num("1"))
            if (not R.call(_fn260, v_name)) then
                do local unused = R.call(_fn271, v_node, "name-case", R.bin("+", R.bin("+", "expected uppercase handler name, got \"", v_name), "\"")) end
            end
            do local unused = R.call(_fn269, v_name, R.call(_fn253, v_name)) end
            for _item in R.iter(R.get(v_node, R.num("2"))) do
                local v_cl = _item
                local v_op_name = R.get(v_cl, R.num("0"))
                local v_cl_eff = ""
                if R.bin(">", R.call(P["len"], v_cl), R.num("4")) then
                    v_cl_eff = R.get(v_cl, R.num("4"))
                end
                if R.bin("==", v_cl_eff, "") then
                    do local unused = R.call(_fn271, v_cl, "syntax", "handler clauses must name their effect, e.g. Effect.op(...)") end
                else
                    local v_sym = R.list()
                    if R.bin("==", v_cl_eff, "Fail") then
                        v_sym = R.get(v_priv_ck_builtin_modules, "Fail")
                    else
                        v_sym = R.call(_fn266, v_cl_eff)
                    end
                    if (R.bin("==", R.call(P["len"], v_sym), R.num("0")) or R.bin("!=", R.get(v_sym, R.num("0")), "module")) then
                        do local unused = R.call(_fn271, v_cl, "undefined-variable", R.bin("+", R.bin("+", "unknown effect \"", v_cl_eff), "\"")) end
                    elseif ((not R.get(v_sym, R.num("3"))) and (not R.call(_fn258, R.get(v_sym, R.num("2")), v_op_name))) then
                        do local unused = R.call(_fn271, v_cl, "unknown-member", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "effect \"", v_cl_eff), "\" has no operation \""), v_op_name), "\"")) end
                    end
                end
                local v_saved = R.call(_fn275)
                local v_old_handler = v_priv_ck_handler
                v_priv_ck_handler = true
                do local unused = R.call(_fn263) end
                local v_seen = R.map("",{})
                for _item in R.iter(R.get(v_cl, R.num("1"))) do
                    local v_pat = _item
                    do local unused = R.call(_fn283, v_pat, v_seen) end
                end
                do local unused = R.call(_fn281, R.get(v_cl, R.num("2"))) end
                do local unused = R.call(_fn305, R.get(v_cl, R.num("3"))) end
                do local unused = R.call(_fn264) end
                v_priv_ck_handler = v_old_handler
                do local unused = R.call(_fn276, v_saved) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_handler_decl")
end)
    _mod6["ck_check_handler_decl"] = _fn301
_fn302 = R.fn("ck_check_effect", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_name = R.get(v_node, R.num("1"))
            if (not R.call(_fn260, v_name)) then
                do local unused = R.call(_fn271, v_node, "name-case", R.bin("+", R.bin("+", "expected uppercase effect name, got \"", v_name), "\"")) end
            end
            local v_sym = R.call(_fn255, v_name, false)
            do local unused = R.call(_fn269, v_name, v_sym) end
            local v_declared = R.map("",{})
            for _item in R.iter(R.get(v_node, R.num("2"))) do
                local v_op_item = _item
                local v_op_name = R.get(v_op_item, R.num("0"))
                if R.call(_fn258, v_declared, v_op_name) then
                    do local unused = R.call(_fn271, v_op_item, "duplicate-definition", R.bin("+", R.bin("+", R.bin("+", "duplicate operation \"", v_op_name), "\" in effect "), v_name)) end
                else
                    R.set(v_declared, v_op_name, true)
                end
                local v_op_sym = R.call(_fn254, v_op_name)
                R.set(R.get(v_sym, R.num("2")), v_op_name, v_op_sym)
                do local unused = R.call(_fn270, v_op_name, v_op_sym) end
                local v_saved = R.call(_fn277)
                do local unused = R.call(_fn263) end
                do local unused = R.call(_fn284, R.get(v_op_item, R.num("1")), R.list(), R.list(), R.list()) end
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn278, v_saved) end
                if R.bin(">", R.call(P["len"], v_op_item), R.num("2")) then
                    do local unused = R.call(_fn280, R.get(v_op_item, R.num("2")), v_op_item) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_effect")
end)
    _mod6["ck_check_effect"] = _fn302
_fn303 = R.fn("ck_check_mod", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_name = R.get(v_node, R.num("1"))
            if (not R.call(_fn260, v_name)) then
                do local unused = R.call(_fn271, v_node, "name-case", R.bin("+", R.bin("+", "expected uppercase or private module name, got \"", v_name), "\"")) end
            end
            local v_sym = R.call(_fn255, v_name, false)
            do local unused = R.call(_fn269, v_name, v_sym) end
            local v_outer_module = v_priv_ck_module
            v_priv_ck_module = v_sym
            do local unused = R.call(_fn263) end
            do local unused = R.call(_fn297, R.get(v_node, R.num("2")), true) end
            do local unused = R.call(_fn305, R.get(v_node, R.num("2"))) end
            do local unused = R.call(_fn264) end
            v_priv_ck_module = v_outer_module
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_mod")
end)
    _mod6["ck_check_mod"] = _fn303
_fn304 = R.fn("ck_check_stmt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            if R.bin("==", R.call(P["len"], v_st), R.num("0")) then
                do return R.None end
            end
            local v_tag = R.get(v_st, R.num("0"))
            if (R.bin("==", v_tag, "error") or R.bin("==", v_tag, "error_stmt")) then
                do return R.None end
            end
            if R.bin("==", v_tag, "decl") then
                do local unused = R.call(_fn294, R.get(v_st, R.num("2"))) end
                do local unused = R.call(_fn269, R.get(v_st, R.num("1")), R.call(_fn253, R.get(v_st, R.num("1")))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "decl_typed") then
                do local unused = R.call(_fn280, R.get(v_st, R.num("2")), v_st) end
                do local unused = R.call(_fn294, R.get(v_st, R.num("3"))) end
                do local unused = R.call(_fn269, R.get(v_st, R.num("1")), R.call(_fn253, R.get(v_st, R.num("1")))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "destructure") then
                do local unused = R.call(_fn294, R.get(v_st, R.num("2"))) end
                local v_seen = R.map("",{})
                do local unused = R.call(_fn283, R.get(v_st, R.num("1")), v_seen) end
                do return R.None end
            end
            if R.bin("==", v_tag, "assign") then
                do local unused = R.call(_fn295, R.get(v_st, R.num("1"))) end
                do local unused = R.call(_fn294, R.get(v_st, R.num("2"))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "expr") then
                do local unused = R.call(_fn294, R.get(v_st, R.num("1"))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "return") then
                if R.bin("==", v_priv_ck_depth, R.num("0")) then
                    do local unused = R.call(_fn271, v_st, "outside-function", "return outside function") end
                end
                do local unused = R.call(_fn294, R.get(v_st, R.num("1"))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "yield") then
                if R.bin("==", v_priv_ck_depth, R.num("0")) then
                    do local unused = R.call(_fn271, v_st, "outside-function", "yield outside function") end
                end
                if v_priv_ck_handler then
                    do local unused = R.call(_fn271, v_st, "syntax", "yield is not allowed inside an actor or effect handler") end
                end
                do local unused = R.call(_fn294, R.get(v_st, R.num("1"))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "send") then
                do local unused = R.call(_fn294, R.get(v_st, R.num("1"))) end
                do local unused = R.call(_fn294, R.get(v_st, R.num("2"))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "if") then
                local v_saved = R.call(_fn277)
                for _item in R.iter(R.get(v_st, R.num("1"))) do
                    local v_br = _item
                    do local unused = R.call(_fn294, R.get(v_br, R.num("0"))) end
                    do local unused = R.call(_fn263) end
                    do local unused = R.call(_fn305, R.get(v_br, R.num("1"))) end
                    do local unused = R.call(_fn264) end
                end
                do local unused = R.call(_fn263) end
                do local unused = R.call(_fn305, R.get(v_st, R.num("2"))) end
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn278, v_saved) end
                do return R.None end
            end
            if R.bin("==", v_tag, "while") then
                local v_saved = R.call(_fn277)
                do local unused = R.call(_fn294, R.get(v_st, R.num("1"))) end
                do local unused = R.call(_fn263) end
                v_priv_ck_loops = R.bin("+", v_priv_ck_loops, R.num("1"))
                do local unused = R.call(_fn305, R.get(v_st, R.num("2"))) end
                v_priv_ck_loops = R.bin("-", v_priv_ck_loops, R.num("1"))
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn278, v_saved) end
                do return R.None end
            end
            if R.bin("==", v_tag, "for") then
                local v_saved = R.call(_fn277)
                do local unused = R.call(_fn294, R.get(v_st, R.num("2"))) end
                do local unused = R.call(_fn263) end
                local v_seen = R.map("",{})
                do local unused = R.call(_fn283, R.get(v_st, R.num("1")), v_seen) end
                v_priv_ck_loops = R.bin("+", v_priv_ck_loops, R.num("1"))
                do local unused = R.call(_fn305, R.get(v_st, R.num("3"))) end
                v_priv_ck_loops = R.bin("-", v_priv_ck_loops, R.num("1"))
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn278, v_saved) end
                do return R.None end
            end
            if R.bin("==", v_tag, "labeled") then
                local v_saved = R.call(_fn277)
                do local unused = R.call(_fn263) end
                do local unused = R.call(P["push_back"], v_priv_ck_labels, R.get(v_st, R.num("1"))) end
                do local unused = R.call(_fn305, R.get(v_st, R.num("2"))) end
                do local unused = R.call(P["remove"], v_priv_ck_labels, R.bin("-", R.call(P["len"], v_priv_ck_labels), R.num("1"))) end
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn278, v_saved) end
                do return R.None end
            end
            if R.bin("==", v_tag, "loop") then
                local v_saved = R.call(_fn277)
                do local unused = R.call(_fn263) end
                v_priv_ck_loops = R.bin("+", v_priv_ck_loops, R.num("1"))
                do local unused = R.call(_fn305, R.get(v_st, R.num("1"))) end
                v_priv_ck_loops = R.bin("-", v_priv_ck_loops, R.num("1"))
                do local unused = R.call(_fn264) end
                do local unused = R.call(_fn278, v_saved) end
                do return R.None end
            end
            if R.bin("==", v_tag, "break") then
                if R.bin("==", v_priv_ck_loops, R.num("0")) then
                    do local unused = R.call(_fn271, v_st, "break-outside-loop", "break outside loop") end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "break_label") then
                if (not R.call(_fn257, v_priv_ck_labels, R.get(v_st, R.num("1")))) then
                    do local unused = R.call(_fn271, v_st, "unknown-label", R.bin("+", R.bin("+", "unknown break label \"", R.get(v_st, R.num("1"))), "\"")) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "break_value") then
                do local unused = R.call(_fn294, R.get(v_st, R.num("1"))) end
                do return R.None end
            end
            if (R.bin("==", v_tag, "fun") or R.bin("==", v_tag, "op")) then
                do local unused = R.call(_fn299, v_st) end
                do return R.None end
            end
            if R.bin("==", v_tag, "actor") then
                do local unused = R.call(_fn300, v_st) end
                do return R.None end
            end
            if R.bin("==", v_tag, "effect") then
                do local unused = R.call(_fn302, v_st) end
                do return R.None end
            end
            if R.bin("==", v_tag, "mod") then
                do local unused = R.call(_fn303, v_st) end
                do return R.None end
            end
            if R.bin("==", v_tag, "handler") then
                do local unused = R.call(_fn301, v_st) end
                do return R.None end
            end
            if R.bin("==", v_tag, "use") then
                do local unused = R.call(_fn296, v_st) end
                do return R.None end
            end
            if R.bin("==", v_tag, "typedef") then
                local v_saved_gen = v_priv_ck_generics
                v_priv_ck_generics = R.get(v_st, R.num("2"))
                do local unused = R.call(_fn280, R.get(v_st, R.num("3")), v_st) end
                v_priv_ck_generics = v_saved_gen
                do return R.None end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_stmt")
end)
    _mod6["ck_check_stmt"] = _fn304
_fn305 = R.fn("ck_check_stmts", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                do local unused = R.call(_fn304, v_st) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_stmts")
end)
    _mod6["ck_check_stmts"] = _fn305
_fn306 = R.fn("ck_hp_wild", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do return R.list(true, "", "", R.num("0"), R.list()) end
            do return R.None end
        end
    end
    error("no matching clause for ck_hp_wild")
end)
    _mod6["ck_hp_wild"] = _fn306
_fn307 = R.fn("ck_hp_ctor", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctor", "family", "args"},false,false) then
            local v_ctor = R.patternArg(A,K,0, "ctor")
            local v_family = R.patternArg(A,K,1, "family")
            local v_args = R.patternArg(A,K,2, "args")
            do return R.list(false, v_ctor, v_family, R.call(P["len"], v_args), v_args) end
            do return R.None end
        end
    end
    error("no matching clause for ck_hp_ctor")
end)
    _mod6["ck_hp_ctor"] = _fn307
_fn308 = R.fn("ck_hp_add_arg", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"args", "item"},false,false) then
            local v_args = R.patternArg(A,K,0, "args")
            local v_item = R.patternArg(A,K,1, "item")
            local v_out = R.list()
            for _item in R.iter(v_args) do
                local v_a = _item
                do local unused = R.call(P["push_back"], v_out, v_a) end
            end
            do local unused = R.call(P["push_back"], v_out, v_item) end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for ck_hp_add_arg")
end)
    _mod6["ck_hp_add_arg"] = _fn308
_fn309 = R.fn("ck_pat_convert", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat", "seen"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_seen = R.patternArg(A,K,1, "seen")
            if R.bin("==", R.call(P["len"], v_pat), R.num("0")) then
                do return R.call(_fn306) end
            end
            local v_tag = R.get(v_pat, R.num("0"))
            if R.bin("==", v_tag, "pwild") then
                do return R.call(_fn306) end
            end
            if R.bin("==", v_tag, "pann") then
                do return R.call(_fn309, R.get(v_pat, R.num("1")), v_seen) end
            end
            if R.bin("==", v_tag, "pvar") then
                local v_name = R.get(v_pat, R.num("1"))
                if (R.bin("==", v_name, "_") or R.bin("==", v_name, "")) then
                    do return R.call(_fn306) end
                end
                if R.call(_fn258, v_seen, v_name) then
                    do return R.call(_fn307, R.bin("+", "eq:", v_name), "open", R.list()) end
                end
                R.set(v_seen, v_name, true)
                do return R.call(_fn306) end
            end
            if R.bin("==", v_tag, "plit") then
                local v_v = R.get(v_pat, R.num("1"))
                if R.bin("==", R.get(v_v, R.num("0")), "var") then
                    if R.bin("==", R.get(v_v, R.num("1")), "None") then
                        do return R.call(_fn307, "option:None", "option", R.list()) end
                    end
                    do return R.call(_fn307, R.bin("+", "pin:", R.get(v_v, R.num("1"))), "open", R.list()) end
                end
                if R.bin("==", R.get(v_v, R.num("0")), "none") then
                    do return R.call(_fn307, "option:None", "option", R.list()) end
                end
                if R.bin("==", R.get(v_v, R.num("0")), "bool") then
                    do return R.call(_fn307, R.bin("+", "bool:", R.get(v_v, R.num("1"))), "bool", R.list()) end
                end
                do return R.call(_fn307, R.bin("+", R.bin("+", R.bin("+", "lit:", R.get(v_v, R.num("0"))), ":"), R.get(v_v, R.num("1"))), "open", R.list()) end
            end
            if R.bin("==", v_tag, "plist") then
                local v_tail = R.call(_fn307, "list:Nil", "list", R.list())
                if (R.bin(">", R.call(P["len"], v_pat), R.num("2")) and R.bin(">", R.call(P["len"], R.get(v_pat, R.num("2"))), R.num("0"))) then
                    v_tail = R.call(_fn309, R.get(R.get(v_pat, R.num("2")), R.num("0")), v_seen)
                end
                local v_i = R.bin("-", R.call(P["len"], R.get(v_pat, R.num("1"))), R.num("1"))
                while R.bin(">=", v_i, R.num("0")) do
                    local v_args = R.list(R.call(_fn309, R.get(R.get(v_pat, R.num("1")), v_i), v_seen), v_tail)
                    v_tail = R.call(_fn307, "list:Cons", "list", v_args)
                    v_i = R.bin("-", v_i, R.num("1"))
                end
                do return v_tail end
            end
            if R.bin("==", v_tag, "ptuple") then
                local v_args = R.list()
                for _item in R.iter(R.get(v_pat, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(P["push_back"], v_args, R.call(_fn309, v_item, v_seen)) end
                end
                local v_fam = R.bin("+", "tuple:", R.call(R["str"], R.call(P["len"], v_args)))
                do return R.call(_fn307, v_fam, v_fam, v_args) end
            end
            if R.bin("==", v_tag, "ptag") then
                local v_args = R.list()
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_item = _item
                    do local unused = R.call(P["push_back"], v_args, R.call(_fn309, v_item, v_seen)) end
                end
                local v_name = R.get(v_pat, R.num("1"))
                if R.bin("==", v_name, "Some") then
                    do return R.call(_fn307, "option:Some", "option", v_args) end
                end
                if R.bin("==", v_name, "Ok") then
                    do return R.call(_fn307, "result:Ok", "result", v_args) end
                end
                if R.bin("==", v_name, "Err") then
                    do return R.call(_fn307, "result:Err", "result", v_args) end
                end
                do return R.call(_fn307, R.bin("+", "tag:", v_name), R.bin("+", "tag:", v_name), v_args) end
            end
            if R.bin("==", v_tag, "pprefix") then
                do return R.call(_fn307, "prefix", "open", R.list(R.call(_fn309, R.get(v_pat, R.num("2")), v_seen))) end
            end
            if R.bin("==", v_tag, "pmap") then
                local v_args = R.list()
                for _item in R.iter(R.get(v_pat, R.num("3"))) do
                    local v_item = _item
                    do local unused = R.call(P["push_back"], v_args, R.call(_fn309, v_item, v_seen)) end
                end
                do return R.call(_fn307, "map", "open", v_args) end
            end
            do return R.call(_fn307, "unknown", "open", R.list()) end
            do return R.None end
        end
    end
    error("no matching clause for ck_pat_convert")
end)
    _mod6["ck_pat_convert"] = _fn309
_fn310 = R.fn("ck_row_of_patterns", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pats"},false,false) then
            local v_pats = R.patternArg(A,K,0, "pats")
            local v_seen = R.map("",{})
            local v_row = R.list()
            for _item in R.iter(v_pats) do
                local v_p = _item
                do local unused = R.call(P["push_back"], v_row, R.call(_fn309, v_p, v_seen)) end
            end
            do return v_row end
            do return R.None end
        end
    end
    error("no matching clause for ck_row_of_patterns")
end)
    _mod6["ck_row_of_patterns"] = _fn310
_fn311 = R.fn("ck_wild_row", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"n"},false,false) then
            local v_n = R.patternArg(A,K,0, "n")
            local v_row = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, v_n) do
                do local unused = R.call(P["push_back"], v_row, R.call(_fn306)) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_row end
            do return R.None end
        end
    end
    error("no matching clause for ck_wild_row")
end)
    _mod6["ck_wild_row"] = _fn311
_fn312 = R.fn("ck_row_concat", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"a", "b"},false,false) then
            local v_a = R.patternArg(A,K,0, "a")
            local v_b = R.patternArg(A,K,1, "b")
            local v_out = R.list()
            for _item in R.iter(v_a) do
                local v_x = _item
                do local unused = R.call(P["push_back"], v_out, v_x) end
            end
            for _item in R.iter(v_b) do
                local v_x = _item
                do local unused = R.call(P["push_back"], v_out, v_x) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for ck_row_concat")
end)
    _mod6["ck_row_concat"] = _fn312
_fn313 = R.fn("ck_specialize", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"rows", "c"},false,false) then
            local v_rows = R.patternArg(A,K,0, "rows")
            local v_c = R.patternArg(A,K,1, "c")
            local v_out = R.list()
            for _item in R.iter(v_rows) do
                local v_r = _item
                local v_r0 = R.get(v_r, R.num("0"))
                if R.get(v_r0, R.num("0")) then
                    local v_nr = R.list()
                    local v_i = R.num("0")
                    while R.bin("<", v_i, R.get(v_c, R.num("3"))) do
                        do local unused = R.call(P["push_back"], v_nr, R.call(_fn306)) end
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                    for _item in R.iter(R.call(P["range"], R.num("1"), R.call(P["len"], v_r))) do
                        local v_i = _item
                        do local unused = R.call(P["push_back"], v_nr, R.get(v_r, v_i)) end
                    end
                    do local unused = R.call(P["push_back"], v_out, v_nr) end
                elseif R.bin("==", R.get(v_r0, R.num("1")), R.get(v_c, R.num("1"))) then
                    local v_nr = R.list()
                    for _item in R.iter(R.get(v_r0, R.num("4"))) do
                        local v_x = _item
                        do local unused = R.call(P["push_back"], v_nr, v_x) end
                    end
                    for _item in R.iter(R.call(P["range"], R.num("1"), R.call(P["len"], v_r))) do
                        local v_i = _item
                        do local unused = R.call(P["push_back"], v_nr, R.get(v_r, v_i)) end
                    end
                    do local unused = R.call(P["push_back"], v_out, v_nr) end
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for ck_specialize")
end)
    _mod6["ck_specialize"] = _fn313
_fn314 = R.fn("ck_default_rows", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"rows"},false,false) then
            local v_rows = R.patternArg(A,K,0, "rows")
            local v_out = R.list()
            for _item in R.iter(v_rows) do
                local v_r = _item
                if R.get(R.get(v_r, R.num("0")), R.num("0")) then
                    local v_nr = R.list()
                    for _item in R.iter(R.call(P["range"], R.num("1"), R.call(P["len"], v_r))) do
                        local v_i = _item
                        do local unused = R.call(P["push_back"], v_nr, R.get(v_r, v_i)) end
                    end
                    do local unused = R.call(P["push_back"], v_out, v_nr) end
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for ck_default_rows")
end)
    _mod6["ck_default_rows"] = _fn314
_fn315 = R.fn("ck_column_universe", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"rows"},false,false) then
            local v_rows = R.patternArg(A,K,0, "rows")
            local v_family = ""
            local v_arity = R.neg(R.num("1"))
            local v_seen = R.map("",{})
            local v_explicit = false
            for _item in R.iter(v_rows) do
                local v_r = _item
                local v_c = R.get(v_r, R.num("0"))
                if R.get(v_c, R.num("0")) then
                    do local unused = R.None end
                else
                    v_explicit = true
                    if (not R.call(_fn258, v_seen, R.get(v_c, R.num("1")))) then
                        R.set(v_seen, R.get(v_c, R.num("1")), true)
                        if R.bin("==", v_family, "") then
                            v_family = R.get(v_c, R.num("2"))
                        elseif R.bin("!=", v_family, R.get(v_c, R.num("2"))) then
                            do return R.list(false, R.list()) end
                        end
                        if R.call(_fn259, v_family, "tuple:") then
                            if R.bin("<", v_arity, R.num("0")) then
                                v_arity = R.get(v_c, R.num("3"))
                            elseif R.bin("!=", v_arity, R.get(v_c, R.num("3"))) then
                                do return R.list(false, R.list()) end
                            end
                        end
                    end
                end
            end
            if (not v_explicit) then
                do return R.list(false, R.list()) end
            end
            if R.bin("==", v_family, "bool") then
                do return R.list(true, R.list(R.call(_fn307, "bool:false", "bool", R.list()), R.call(_fn307, "bool:true", "bool", R.list()))) end
            end
            if R.bin("==", v_family, "option") then
                do return R.list(true, R.list(R.call(_fn307, "option:None", "option", R.list()), R.call(_fn307, "option:Some", "option", R.list(R.call(_fn306))))) end
            end
            if R.bin("==", v_family, "result") then
                do return R.list(true, R.list(R.call(_fn307, "result:Ok", "result", R.list(R.call(_fn306))), R.call(_fn307, "result:Err", "result", R.list(R.call(_fn306))))) end
            end
            if R.bin("==", v_family, "list") then
                do return R.list(true, R.list(R.call(_fn307, "list:Nil", "list", R.list()), R.call(_fn307, "list:Cons", "list", R.list(R.call(_fn306), R.call(_fn306))))) end
            end
            if (R.call(_fn259, v_family, "tuple:") and R.bin(">=", v_arity, R.num("0"))) then
                do return R.list(true, R.list(R.call(_fn307, v_family, v_family, R.list()))) end
            end
            do return R.list(false, R.list()) end
            do return R.None end
        end
    end
    error("no matching clause for ck_column_universe")
end)
    _mod6["ck_column_universe"] = _fn315
_fn316 = R.fn("ck_useful", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"rows", "q", "depth"},false,false) then
            local v_rows = R.patternArg(A,K,0, "rows")
            local v_q = R.patternArg(A,K,1, "q")
            local v_depth = R.patternArg(A,K,2, "depth")
            if R.bin(">", v_depth, R.num("48")) then
                do return true end
            end
            if R.bin("==", R.call(P["len"], v_q), R.num("0")) then
                do return R.bin("==", R.call(P["len"], v_rows), R.num("0")) end
            end
            if (not R.get(R.get(v_q, R.num("0")), R.num("0"))) then
                local v_args = R.list()
                for _item in R.iter(R.get(R.get(v_q, R.num("0")), R.num("4"))) do
                    local v_x = _item
                    do local unused = R.call(P["push_back"], v_args, v_x) end
                end
                for _item in R.iter(R.call(P["range"], R.num("1"), R.call(P["len"], v_q))) do
                    local v_i = _item
                    do local unused = R.call(P["push_back"], v_args, R.get(v_q, v_i)) end
                end
                do return R.call(_fn316, R.call(_fn313, v_rows, R.get(v_q, R.num("0"))), v_args, R.bin("+", v_depth, R.num("1"))) end
            end
            local v_univ = R.call(_fn315, v_rows)
            if R.get(v_univ, R.num("0")) then
                for _item in R.iter(R.get(v_univ, R.num("1"))) do
                    local v_c = _item
                    local v_sub = R.list()
                    local v_i = R.num("0")
                    while R.bin("<", v_i, R.get(v_c, R.num("3"))) do
                        do local unused = R.call(P["push_back"], v_sub, R.call(_fn306)) end
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                    for _item in R.iter(R.call(P["range"], R.num("1"), R.call(P["len"], v_q))) do
                        local v_i = _item
                        do local unused = R.call(P["push_back"], v_sub, R.get(v_q, v_i)) end
                    end
                    if R.call(_fn316, R.call(_fn313, v_rows, v_c), v_sub, R.bin("+", v_depth, R.num("1"))) then
                        do return true end
                    end
                end
                do return false end
            end
            do return R.call(_fn316, R.call(_fn314, v_rows), R.call(_fn317, v_q), R.bin("+", v_depth, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for ck_useful")
end)
    _mod6["ck_useful"] = _fn316
_fn317 = R.fn("ck_row_tail", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"q"},false,false) then
            local v_q = R.patternArg(A,K,0, "q")
            local v_out = R.list()
            for _item in R.iter(R.call(P["range"], R.num("1"), R.call(P["len"], v_q))) do
                local v_i = _item
                do local unused = R.call(P["push_back"], v_out, R.get(v_q, v_i)) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for ck_row_tail")
end)
    _mod6["ck_row_tail"] = _fn317
_fn318 = R.fn("ck_sort_strings_small", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_rest = R.call(_fn319, v_items)
            local v_out = R.list()
            while R.bin(">", R.call(P["len"], v_rest), R.num("0")) do
                local v_min_i = R.num("0")
                local v_i = R.num("1")
                while R.bin("<", v_i, R.call(P["len"], v_rest)) do
                    if R.bin("<", R.get(v_rest, v_i), R.get(v_rest, v_min_i)) then
                        v_min_i = v_i
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do local unused = R.call(P["push_back"], v_out, R.get(v_rest, v_min_i)) end
                do local unused = R.call(P["remove"], v_rest, v_min_i) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for ck_sort_strings_small")
end)
    _mod6["ck_sort_strings_small"] = _fn318
_fn319 = R.fn("ck_copy_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_out = R.list()
            for _item in R.iter(v_items) do
                local v_item = _item
                do local unused = R.call(P["push_back"], v_out, v_item) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for ck_copy_list")
end)
    _mod6["ck_copy_list"] = _fn319
_fn320 = R.fn("ck_missing_hint", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"rows"},false,false) then
            local v_rows = R.patternArg(A,K,0, "rows")
            if R.bin("==", R.call(P["len"], v_rows), R.num("0")) then
                do return "" end
            end
            local v_univ = R.call(_fn315, v_rows)
            if (not R.get(v_univ, R.num("0"))) then
                do return "" end
            end
            local v_present = R.map("",{})
            for _item in R.iter(v_rows) do
                local v_r = _item
                if R.get(R.get(v_r, R.num("0")), R.num("0")) then
                    do return "" end
                end
                R.set(v_present, R.get(R.get(v_r, R.num("0")), R.num("1")), true)
            end
            local v_missing = R.list()
            for _item in R.iter(R.get(v_univ, R.num("1"))) do
                local v_c = _item
                if R.call(_fn258, v_present, R.get(v_c, R.num("1"))) then
                    do local unused = R.None end
                else
                    local v_ctor = R.get(v_c, R.num("1"))
                    local v_name = "_"
                    if R.bin("==", v_ctor, "bool:false") then
                        v_name = "false"
                    elseif R.bin("==", v_ctor, "bool:true") then
                        v_name = "true"
                    elseif R.bin("==", v_ctor, "option:None") then
                        v_name = "None"
                    elseif R.bin("==", v_ctor, "option:Some") then
                        v_name = "Some(_)"
                    elseif R.bin("==", v_ctor, "result:Ok") then
                        v_name = "Ok(_)"
                    elseif R.bin("==", v_ctor, "result:Err") then
                        v_name = "Err(_)"
                    elseif R.bin("==", v_ctor, "list:Nil") then
                        v_name = "[]"
                    elseif R.bin("==", v_ctor, "list:Cons") then
                        v_name = "[_ | _]"
                    end
                    do local unused = R.call(P["push_back"], v_missing, v_name) end
                end
            end
            v_missing = R.call(_fn318, v_missing)
            do return R.call(P["join"], v_missing, ", ") end
            do return R.None end
        end
    end
    error("no matching clause for ck_missing_hint")
end)
    _mod6["ck_missing_hint"] = _fn320
_fn321 = R.fn("ck_check_match_warnings", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"arms", "node"},false,false) then
            local v_arms = R.patternArg(A,K,0, "arms")
            local v_node = R.patternArg(A,K,1, "node")
            local v_rows = R.list()
            for _item in R.iter(v_arms) do
                local v_arm = _item
                local v_q = R.call(_fn310, R.list(R.get(v_arm, R.num("0"))))
                if (not R.call(_fn316, v_rows, v_q, R.num("0"))) then
                    do local unused = R.call(_fn273, v_arm, "unreachable-pattern", "unreachable match arm: an earlier arm always matches") end
                end
                if R.bin("==", R.call(P["len"], R.get(v_arm, R.num("1"))), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_rows, v_q) end
                end
            end
            if R.call(_fn316, v_rows, R.call(_fn311, R.num("1")), R.num("0")) then
                local v_hint = R.call(_fn320, v_rows)
                if R.bin("!=", v_hint, "") then
                    do local unused = R.call(_fn273, v_node, "non-exhaustive-match", R.bin("+", R.bin("+", "non-exhaustive match: missing ", v_hint), "; add a wildcard arm (_)")) end
                else
                    do local unused = R.call(_fn273, v_node, "non-exhaustive-match", "non-exhaustive match: add a wildcard arm (_)") end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_match_warnings")
end)
    _mod6["ck_check_match_warnings"] = _fn321
_fn322 = R.fn("ck_check_fun_warnings", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_clauses = R.get(v_node, R.num("2"))
            if R.bin("==", R.call(P["len"], v_clauses), R.num("0")) then
                do return R.None end
            end
            local v_arity = R.call(P["len"], R.get(R.get(v_clauses, R.num("0")), R.num("0")))
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_clauses)) do
                local v_cl = R.get(v_clauses, v_i)
                if R.bin("!=", R.call(P["len"], R.get(v_cl, R.num("0"))), v_arity) then
                    do return R.None end
                end
                for _item in R.iter(R.get(v_cl, R.num("1"))) do
                    local v_d = _item
                    if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                        do return R.None end
                    end
                end
                if (R.bin(">", R.call(P["len"], v_cl), R.num("6")) and R.bin(">", R.call(P["len"], R.get(v_cl, R.num("6"))), R.num("0"))) then
                    do return R.None end
                end
                if (R.bin(">", R.call(P["len"], v_cl), R.num("7")) and R.bin(">", R.call(P["len"], R.get(v_cl, R.num("7"))), R.num("0"))) then
                    do return R.None end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            local v_rows = R.list()
            for _item in R.iter(v_clauses) do
                local v_cl = _item
                local v_q = R.call(_fn310, R.get(v_cl, R.num("0")))
                if (not R.call(_fn316, v_rows, v_q, R.num("0"))) then
                    do local unused = R.call(_fn273, v_cl, "unreachable-pattern", "unreachable function clause: an earlier clause always matches") end
                end
                if R.bin("==", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_rows, v_q) end
                end
            end
            if R.call(_fn316, v_rows, R.call(_fn311, v_arity), R.num("0")) then
                local v_hint = R.call(_fn320, v_rows)
                if R.bin("!=", v_hint, "") then
                    do local unused = R.call(_fn273, v_node, "non-exhaustive-match", R.bin("+", R.bin("+", "non-exhaustive function clauses: missing ", v_hint), "; add a catch-all clause")) end
                else
                    do local unused = R.call(_fn273, v_node, "non-exhaustive-match", "non-exhaustive function clauses: add a catch-all clause") end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_check_fun_warnings")
end)
    _mod6["ck_check_fun_warnings"] = _fn322
_fn323 = R.fn("check_unit", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "file", "modules", "opaque_aliases"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_file = R.patternArg(A,K,1, "file")
            local v_modules = R.patternArg(A,K,2, "modules")
            local v_opaque_aliases = R.patternArg(A,K,3, "opaque_aliases")
            do local unused = R.call(_fn262, v_file) end
            do local unused = R.call(_fn297, v_stmts, false) end
            if R.bin(">", R.call(P["len"], v_modules), R.num("0")) then
                for _item in R.iter(v_modules) do
                    local v_unit = _item
                    local v_msym = R.call(_fn255, R.get(v_unit, R.num("0")), false)
                    do local unused = R.call(_fn270, R.get(v_unit, R.num("0")), v_msym) end
                    do local unused = R.call(_fn325, R.get(v_unit, R.num("1")), v_msym) end
                end
            end
            for _item in R.iter(v_opaque_aliases) do
                local v_alias = _item
                do local unused = R.call(_fn270, v_alias, R.call(_fn255, v_alias, true)) end
            end
            do local unused = R.call(_fn305, v_stmts) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for check_unit")
end)
    _mod6["check_unit"] = _fn323
_fn324 = R.fn("ck_collect_pat_names", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pat", "out"},false,false) then
            local v_pat = R.patternArg(A,K,0, "pat")
            local v_out = R.patternArg(A,K,1, "out")
            if R.bin("==", R.call(P["len"], v_pat), R.num("0")) then
                do return R.None end
            end
            local v_tag = R.get(v_pat, R.num("0"))
            if R.bin("==", v_tag, "pann") then
                do local unused = R.call(_fn324, R.get(v_pat, R.num("1")), v_out) end
            elseif R.bin("==", v_tag, "pvar") then
                if (R.bin("!=", R.get(v_pat, R.num("1")), "_") and (not R.call(_fn257, v_out, R.get(v_pat, R.num("1"))))) then
                    do local unused = R.call(P["push_back"], v_out, R.get(v_pat, R.num("1"))) end
                end
            elseif (R.bin("==", v_tag, "plist") or R.bin("==", v_tag, "ptuple")) then
                for _item in R.iter(R.get(v_pat, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(_fn324, v_item, v_out) end
                end
                if (R.bin("==", v_tag, "plist") and R.bin(">", R.call(P["len"], v_pat), R.num("2"))) then
                    for _item in R.iter(R.get(v_pat, R.num("2"))) do
                        local v_rest = _item
                        do local unused = R.call(_fn324, v_rest, v_out) end
                    end
                end
            elseif R.bin("==", v_tag, "ptag") then
                for _item in R.iter(R.get(v_pat, R.num("2"))) do
                    local v_item = _item
                    do local unused = R.call(_fn324, v_item, v_out) end
                end
            elseif R.bin("==", v_tag, "pmap") then
                for _item in R.iter(R.get(v_pat, R.num("3"))) do
                    local v_child = _item
                    do local unused = R.call(_fn324, v_child, v_out) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_collect_pat_names")
end)
    _mod6["ck_collect_pat_names"] = _fn324
_fn325 = R.fn("ck_collect_module_members", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "msym"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_msym = R.patternArg(A,K,1, "msym")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                if R.bin("==", R.call(P["len"], v_st), R.num("0")) then
                    do local unused = R.None end
                elseif R.bin("==", R.get(v_st, R.num("0")), "fun") then
                    if R.bin("!=", R.get(v_st, R.num("1")), "") then
                        R.set(R.get(v_msym, R.num("2")), R.get(v_st, R.num("1")), R.call(_fn254, R.get(v_st, R.num("1"))))
                    end
                elseif (R.bin("==", R.get(v_st, R.num("0")), "actor") or R.bin("==", R.get(v_st, R.num("0")), "handler")) then
                    R.set(R.get(v_msym, R.num("2")), R.get(v_st, R.num("1")), R.call(_fn253, R.get(v_st, R.num("1"))))
                elseif R.bin("==", R.get(v_st, R.num("0")), "destructure") then
                    local v_names = R.list()
                    do local unused = R.call(_fn324, R.get(v_st, R.num("1")), v_names) end
                    for _item in R.iter(v_names) do
                        local v_name = _item
                        R.set(R.get(v_msym, R.num("2")), v_name, R.call(_fn253, v_name))
                    end
                elseif R.bin("==", R.get(v_st, R.num("0")), "effect") then
                    local v_esym = R.call(_fn255, R.get(v_st, R.num("1")), false)
                    for _item in R.iter(R.get(v_st, R.num("2"))) do
                        local v_op_item = _item
                        R.set(R.get(v_esym, R.num("2")), R.get(v_op_item, R.num("0")), R.call(_fn254, R.get(v_op_item, R.num("0"))))
                    end
                    R.set(R.get(v_msym, R.num("2")), R.get(v_st, R.num("1")), v_esym)
                elseif R.bin("==", R.get(v_st, R.num("0")), "mod") then
                    local v_child = R.call(_fn255, R.get(v_st, R.num("1")), false)
                    do local unused = R.call(_fn325, R.get(v_st, R.num("2")), v_child) end
                    R.set(R.get(v_msym, R.num("2")), R.get(v_st, R.num("1")), v_child)
                elseif (R.bin("==", R.get(v_st, R.num("0")), "decl") or R.bin("==", R.get(v_st, R.num("0")), "decl_typed")) then
                    R.set(R.get(v_msym, R.num("2")), R.get(v_st, R.num("1")), R.call(_fn253, R.get(v_st, R.num("1"))))
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for ck_collect_module_members")
end)
    _mod6["ck_collect_module_members"] = _fn325
_fn326 = R.fn("check_loaded_program", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "modules", "opaque_aliases", "file"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_modules = R.patternArg(A,K,1, "modules")
            local v_opaque_aliases = R.patternArg(A,K,2, "opaque_aliases")
            local v_file = R.patternArg(A,K,3, "file")
            do local unused = R.call(_fn262, v_file) end
            do local unused = R.call(_fn297, v_stmts, false) end
            for _item in R.iter(v_modules) do
                local v_unit = _item
                local v_msym = R.call(_fn255, R.get(v_unit, R.num("0")), false)
                do local unused = R.call(_fn270, R.get(v_unit, R.num("0")), v_msym) end
                do local unused = R.call(_fn325, R.get(v_unit, R.num("1")), v_msym) end
            end
            for _item in R.iter(v_opaque_aliases) do
                local v_alias = _item
                do local unused = R.call(_fn270, v_alias, R.call(_fn255, v_alias, true)) end
            end
            do local unused = R.call(_fn305, v_stmts) end
            for _item in R.iter(v_modules) do
                local v_unit = _item
                local v_saved_gen = v_priv_ck_generics
                local v_saved_labels = v_priv_ck_labels
                local v_saved_loops = v_priv_ck_loops
                local v_saved_depth = v_priv_ck_depth
                local v_saved_handler = v_priv_ck_handler
                local v_outer_module = v_priv_ck_module
                local v_msym = R.call(_fn255, R.get(v_unit, R.num("0")), false)
                do local unused = R.call(_fn325, R.get(v_unit, R.num("1")), v_msym) end
                v_priv_ck_module = v_msym
                do local unused = R.call(_fn263) end
                do local unused = R.call(_fn297, R.get(v_unit, R.num("1")), true) end
                do local unused = R.call(_fn305, R.get(v_unit, R.num("1"))) end
                do local unused = R.call(_fn264) end
                v_priv_ck_module = v_outer_module
                v_priv_ck_generics = v_saved_gen
                v_priv_ck_labels = v_saved_labels
                v_priv_ck_loops = v_saved_loops
                v_priv_ck_depth = v_saved_depth
                v_priv_ck_handler = v_saved_handler
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for check_loaded_program")
end)
    _mod6["check_loaded_program"] = _fn326
_fn327 = R.fn("check_source", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "file"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_file = R.patternArg(A,K,1, "file")
            do local unused = R.call(_fn326, v_stmts, R.list(), R.list(), v_file) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for check_source")
end)
    _mod6["check_source"] = _fn327
end
do
    _mod7 = {__module=true}
    local _fn328
    local _fn329
    local _fn330
    local _fn331
    local _fn332
    local _fn333
    local _fn334
    local _fn335
    local _fn336
    local _fn337
    local _fn338
_fn328 = R.fn("reach_add_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "name"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_name = R.patternArg(A,K,1, "name")
            if R.bin("==", v_name, "") then
                do return R.None end
            end
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_name) then
                    do return R.None end
                end
            end
            do local unused = R.call(P["push_back"], v_items, v_name) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for reach_add_name")
end)
    _mod7["reach_add_name"] = _fn328
_fn329 = R.fn("reach_collect_node", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "in_func", "state"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_in_func = R.patternArg(A,K,1, "in_func")
            local v_state = R.patternArg(A,K,2, "state")
            if R.bin("==", R.call(P["len"], v_node), R.num("0")) then
                do return R.None end
            end
            local v_tag = R.get(v_node, R.num("0"))
            if (R.bin("==", v_tag, "fun") or R.bin("==", v_tag, "op")) then
                do local unused = R.call(P["push_back"], R.get(v_state, R.num("0")), v_node) end
                local v_name = R.get(v_node, R.num("1"))
                if (not R.call(P["has_key"], R.get(v_state, R.num("1")), v_name)) then
                    R.set(R.get(v_state, R.num("1")), v_name, R.list())
                end
                do local unused = R.call(P["push_back"], R.get(R.get(v_state, R.num("1")), v_name), v_node) end
                if v_in_func then
                    R.set(R.get(v_state, R.num("2")), v_node, true)
                end
                if R.bin(">", R.call(P["len"], v_node), R.num("3")) then
                    for _item in R.iter(R.get(v_node, R.num("3"))) do
                        local v_d = _item
                        do local unused = R.call(_fn329, v_d, v_in_func, v_state) end
                    end
                end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_cl = _item
                    for _item in R.iter(R.get(v_cl, R.num("1"))) do
                        local v_d = _item
                        if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                            do local unused = R.call(_fn329, R.get(v_d, R.num("0")), true, v_state) end
                        end
                    end
                    if R.bin(">", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                        do local unused = R.call(_fn329, R.get(R.get(v_cl, R.num("2")), R.num("0")), true, v_state) end
                    end
                    do local unused = R.call(_fn331, R.get(v_cl, R.num("3")), true, v_state) end
                end
                do return R.None end
            end
            if (R.bin("==", v_tag, "list") or R.bin("==", v_tag, "tuple")) then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(_fn329, v_item, v_in_func, v_state) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "maplit") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_k = _item
                    do local unused = R.call(_fn329, v_k, v_in_func, v_state) end
                end
                for _item in R.iter(R.get(v_node, R.num("3"))) do
                    local v_v = _item
                    do local unused = R.call(_fn329, v_v, v_in_func, v_state) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "unary") then
                do local unused = R.call(_fn329, R.get(v_node, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "binary") then
                do local unused = R.call(_fn329, R.get(v_node, R.num("2")), v_in_func, v_state) end
                do local unused = R.call(_fn329, R.get(v_node, R.num("3")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "call") then
                do local unused = R.call(_fn329, R.get(v_node, R.num("1")), v_in_func, v_state) end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    if (R.bin(">", R.call(P["len"], v_a), R.num("0")) and (R.bin("==", R.get(v_a, R.num("0")), "spread") or R.bin("==", R.get(v_a, R.num("0")), "kwspread"))) then
                        do local unused = R.call(_fn329, R.get(v_a, R.num("1")), v_in_func, v_state) end
                    elseif (R.bin(">", R.call(P["len"], v_a), R.num("0")) and R.bin("==", R.get(v_a, R.num("0")), "named")) then
                        do local unused = R.call(_fn329, R.get(v_a, R.num("2")), v_in_func, v_state) end
                    else
                        do local unused = R.call(_fn329, v_a, v_in_func, v_state) end
                    end
                end
                do return R.None end
            end
            if ((R.bin("==", v_tag, "field") or R.bin("==", v_tag, "propagate")) or R.bin("==", v_tag, "spawn")) then
                do local unused = R.call(_fn329, R.get(v_node, R.num("1")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "index") then
                do local unused = R.call(_fn329, R.get(v_node, R.num("1")), v_in_func, v_state) end
                do local unused = R.call(_fn329, R.get(v_node, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "tag") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    if (R.bin(">", R.call(P["len"], v_a), R.num("0")) and (R.bin("==", R.get(v_a, R.num("0")), "spread") or R.bin("==", R.get(v_a, R.num("0")), "kwspread"))) then
                        do local unused = R.call(_fn329, R.get(v_a, R.num("1")), v_in_func, v_state) end
                    elseif (R.bin(">", R.call(P["len"], v_a), R.num("0")) and R.bin("==", R.get(v_a, R.num("0")), "named")) then
                        do local unused = R.call(_fn329, R.get(v_a, R.num("2")), v_in_func, v_state) end
                    else
                        do local unused = R.call(_fn329, v_a, v_in_func, v_state) end
                    end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "decorate") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_d = _item
                    do local unused = R.call(_fn329, v_d, v_in_func, v_state) end
                end
                do local unused = R.call(_fn329, R.get(v_node, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "closure") then
                do local unused = R.call(_fn331, R.get(v_node, R.num("2")), true, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "ifexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_br = _item
                    do local unused = R.call(_fn329, R.get(v_br, R.num("0")), v_in_func, v_state) end
                    do local unused = R.call(_fn331, R.get(v_br, R.num("1")), v_in_func, v_state) end
                end
                do local unused = R.call(_fn331, R.get(v_node, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "matchexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_sub = _item
                    do local unused = R.call(_fn329, v_sub, v_in_func, v_state) end
                end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_arm = _item
                    if R.bin(">", R.call(P["len"], R.get(v_arm, R.num("1"))), R.num("0")) then
                        do local unused = R.call(_fn329, R.get(R.get(v_arm, R.num("1")), R.num("0")), v_in_func, v_state) end
                    end
                    do local unused = R.call(_fn331, R.get(v_arm, R.num("2")), v_in_func, v_state) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "loopexpr") then
                if R.bin(">", R.call(P["len"], R.get(v_node, R.num("2"))), R.num("0")) then
                    do local unused = R.call(_fn329, R.get(v_node, R.num("2")), v_in_func, v_state) end
                end
                if R.bin(">", R.call(P["len"], R.get(v_node, R.num("4"))), R.num("0")) then
                    do local unused = R.call(_fn329, R.get(v_node, R.num("4")), v_in_func, v_state) end
                end
                do local unused = R.call(_fn331, R.get(v_node, R.num("5")), v_in_func, v_state) end
                do return R.None end
            end
            if (R.bin("==", v_tag, "handle") or R.bin("==", v_tag, "handle_multi")) then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_cl = _item
                    if R.bin(">", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                        do local unused = R.call(_fn329, R.get(R.get(v_cl, R.num("2")), R.num("0")), v_in_func, v_state) end
                    end
                    do local unused = R.call(_fn331, R.get(v_cl, R.num("3")), v_in_func, v_state) end
                end
                do local unused = R.call(_fn331, R.get(v_node, R.num("3")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "handle_named") then
                do local unused = R.call(_fn331, R.get(v_node, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for reach_collect_node")
end)
    _mod7["reach_collect_node"] = _fn329
_fn330 = R.fn("reach_collect_stmt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st", "in_func", "state"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            local v_in_func = R.patternArg(A,K,1, "in_func")
            local v_state = R.patternArg(A,K,2, "state")
            if R.bin("==", R.call(P["len"], v_st), R.num("0")) then
                do return R.None end
            end
            local v_tag = R.get(v_st, R.num("0"))
            if (R.bin("==", v_tag, "fun") or R.bin("==", v_tag, "op")) then
                do local unused = R.call(_fn329, v_st, v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "decl") then
                do local unused = R.call(_fn329, R.get(v_st, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "decl_typed") then
                do local unused = R.call(_fn329, R.get(v_st, R.num("3")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "destructure") then
                do local unused = R.call(_fn329, R.get(v_st, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "assign") then
                do local unused = R.call(_fn329, R.get(v_st, R.num("1")), v_in_func, v_state) end
                do local unused = R.call(_fn329, R.get(v_st, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if (((R.bin("==", v_tag, "expr") or R.bin("==", v_tag, "return")) or R.bin("==", v_tag, "yield")) or R.bin("==", v_tag, "break_value")) then
                do local unused = R.call(_fn329, R.get(v_st, R.num("1")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "send") then
                do local unused = R.call(_fn329, R.get(v_st, R.num("1")), v_in_func, v_state) end
                do local unused = R.call(_fn329, R.get(v_st, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "if") then
                for _item in R.iter(R.get(v_st, R.num("1"))) do
                    local v_br = _item
                    do local unused = R.call(_fn329, R.get(v_br, R.num("0")), v_in_func, v_state) end
                    do local unused = R.call(_fn331, R.get(v_br, R.num("1")), v_in_func, v_state) end
                end
                do local unused = R.call(_fn331, R.get(v_st, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "while") then
                do local unused = R.call(_fn329, R.get(v_st, R.num("1")), v_in_func, v_state) end
                do local unused = R.call(_fn331, R.get(v_st, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "loop") then
                do local unused = R.call(_fn331, R.get(v_st, R.num("1")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "for") then
                do local unused = R.call(_fn329, R.get(v_st, R.num("2")), v_in_func, v_state) end
                do local unused = R.call(_fn331, R.get(v_st, R.num("3")), v_in_func, v_state) end
                do return R.None end
            end
            if (R.bin("==", v_tag, "labeled") or R.bin("==", v_tag, "mod")) then
                do local unused = R.call(_fn331, R.get(v_st, R.num("2")), v_in_func, v_state) end
                do return R.None end
            end
            if R.bin("==", v_tag, "actor") then
                for _item in R.iter(R.get(v_st, R.num("4"))) do
                    local v_h = _item
                    if R.bin(">", R.call(P["len"], R.get(v_h, R.num("1"))), R.num("0")) then
                        do local unused = R.call(_fn329, R.get(R.get(v_h, R.num("1")), R.num("0")), v_in_func, v_state) end
                    end
                    do local unused = R.call(_fn331, R.get(v_h, R.num("2")), v_in_func, v_state) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "handler") then
                for _item in R.iter(R.get(v_st, R.num("2"))) do
                    local v_cl = _item
                    if R.bin(">", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                        do local unused = R.call(_fn329, R.get(R.get(v_cl, R.num("2")), R.num("0")), true, v_state) end
                    end
                    do local unused = R.call(_fn331, R.get(v_cl, R.num("3")), true, v_state) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "effect") then
                do return R.None end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for reach_collect_stmt")
end)
    _mod7["reach_collect_stmt"] = _fn330
_fn331 = R.fn("reach_collect_stmts", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "in_func", "state"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_in_func = R.patternArg(A,K,1, "in_func")
            local v_state = R.patternArg(A,K,2, "state")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                do local unused = R.call(_fn330, v_st, v_in_func, v_state) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for reach_collect_stmts")
end)
    _mod7["reach_collect_stmts"] = _fn331
_fn332 = R.fn("reach_refs_node", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"node", "out"},false,false) then
            local v_node = R.patternArg(A,K,0, "node")
            local v_out = R.patternArg(A,K,1, "out")
            if R.bin("==", R.call(P["len"], v_node), R.num("0")) then
                do return R.None end
            end
            local v_tag = R.get(v_node, R.num("0"))
            if R.bin("==", v_tag, "var") then
                do local unused = R.call(_fn328, v_out, R.get(v_node, R.num("1"))) end
                do return R.None end
            end
            if R.bin("==", v_tag, "field") then
                do local unused = R.call(_fn332, R.get(v_node, R.num("1")), v_out) end
                do local unused = R.call(_fn328, v_out, R.get(v_node, R.num("2"))) end
                do return R.None end
            end
            if (R.bin("==", v_tag, "fun") or R.bin("==", v_tag, "op")) then
                if R.bin(">", R.call(P["len"], v_node), R.num("3")) then
                    for _item in R.iter(R.get(v_node, R.num("3"))) do
                        local v_d = _item
                        do local unused = R.call(_fn332, v_d, v_out) end
                    end
                end
                do return R.None end
            end
            if (R.bin("==", v_tag, "list") or R.bin("==", v_tag, "tuple")) then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_item = _item
                    do local unused = R.call(_fn332, v_item, v_out) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "maplit") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_k = _item
                    do local unused = R.call(_fn332, v_k, v_out) end
                end
                for _item in R.iter(R.get(v_node, R.num("3"))) do
                    local v_v = _item
                    do local unused = R.call(_fn332, v_v, v_out) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "unary") then
                do local unused = R.call(_fn332, R.get(v_node, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "binary") then
                do local unused = R.call(_fn332, R.get(v_node, R.num("2")), v_out) end
                do local unused = R.call(_fn332, R.get(v_node, R.num("3")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "call") then
                do local unused = R.call(_fn332, R.get(v_node, R.num("1")), v_out) end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    if (R.bin(">", R.call(P["len"], v_a), R.num("0")) and (R.bin("==", R.get(v_a, R.num("0")), "spread") or R.bin("==", R.get(v_a, R.num("0")), "kwspread"))) then
                        do local unused = R.call(_fn332, R.get(v_a, R.num("1")), v_out) end
                    elseif (R.bin(">", R.call(P["len"], v_a), R.num("0")) and R.bin("==", R.get(v_a, R.num("0")), "named")) then
                        do local unused = R.call(_fn332, R.get(v_a, R.num("2")), v_out) end
                    else
                        do local unused = R.call(_fn332, v_a, v_out) end
                    end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "index") then
                do local unused = R.call(_fn332, R.get(v_node, R.num("1")), v_out) end
                do local unused = R.call(_fn332, R.get(v_node, R.num("2")), v_out) end
                do return R.None end
            end
            if (R.bin("==", v_tag, "propagate") or R.bin("==", v_tag, "spawn")) then
                do local unused = R.call(_fn332, R.get(v_node, R.num("1")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "tag") then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_a = _item
                    if (R.bin(">", R.call(P["len"], v_a), R.num("0")) and (R.bin("==", R.get(v_a, R.num("0")), "spread") or R.bin("==", R.get(v_a, R.num("0")), "kwspread"))) then
                        do local unused = R.call(_fn332, R.get(v_a, R.num("1")), v_out) end
                    elseif (R.bin(">", R.call(P["len"], v_a), R.num("0")) and R.bin("==", R.get(v_a, R.num("0")), "named")) then
                        do local unused = R.call(_fn332, R.get(v_a, R.num("2")), v_out) end
                    else
                        do local unused = R.call(_fn332, v_a, v_out) end
                    end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "decorate") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_d = _item
                    do local unused = R.call(_fn332, v_d, v_out) end
                end
                do local unused = R.call(_fn332, R.get(v_node, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "closure") then
                do local unused = R.call(_fn334, R.get(v_node, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "ifexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_br = _item
                    do local unused = R.call(_fn332, R.get(v_br, R.num("0")), v_out) end
                    do local unused = R.call(_fn334, R.get(v_br, R.num("1")), v_out) end
                end
                do local unused = R.call(_fn334, R.get(v_node, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "matchexpr") then
                for _item in R.iter(R.get(v_node, R.num("1"))) do
                    local v_sub = _item
                    do local unused = R.call(_fn332, v_sub, v_out) end
                end
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_arm = _item
                    if R.bin(">", R.call(P["len"], R.get(v_arm, R.num("1"))), R.num("0")) then
                        do local unused = R.call(_fn332, R.get(R.get(v_arm, R.num("1")), R.num("0")), v_out) end
                    end
                    do local unused = R.call(_fn334, R.get(v_arm, R.num("2")), v_out) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "loopexpr") then
                if R.bin(">", R.call(P["len"], R.get(v_node, R.num("2"))), R.num("0")) then
                    do local unused = R.call(_fn332, R.get(v_node, R.num("2")), v_out) end
                end
                if R.bin(">", R.call(P["len"], R.get(v_node, R.num("4"))), R.num("0")) then
                    do local unused = R.call(_fn332, R.get(v_node, R.num("4")), v_out) end
                end
                do local unused = R.call(_fn334, R.get(v_node, R.num("5")), v_out) end
                do return R.None end
            end
            if (R.bin("==", v_tag, "handle") or R.bin("==", v_tag, "handle_multi")) then
                for _item in R.iter(R.get(v_node, R.num("2"))) do
                    local v_cl = _item
                    if R.bin(">", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                        do local unused = R.call(_fn332, R.get(R.get(v_cl, R.num("2")), R.num("0")), v_out) end
                    end
                    do local unused = R.call(_fn334, R.get(v_cl, R.num("3")), v_out) end
                end
                do local unused = R.call(_fn334, R.get(v_node, R.num("3")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "handle_named") then
                do local unused = R.call(_fn334, R.get(v_node, R.num("2")), v_out) end
                do return R.None end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for reach_refs_node")
end)
    _mod7["reach_refs_node"] = _fn332
_fn333 = R.fn("reach_refs_stmt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"st", "out"},false,false) then
            local v_st = R.patternArg(A,K,0, "st")
            local v_out = R.patternArg(A,K,1, "out")
            if R.bin("==", R.call(P["len"], v_st), R.num("0")) then
                do return R.None end
            end
            local v_tag = R.get(v_st, R.num("0"))
            if (R.bin("==", v_tag, "fun") or R.bin("==", v_tag, "op")) then
                if R.bin(">", R.call(P["len"], v_st), R.num("3")) then
                    for _item in R.iter(R.get(v_st, R.num("3"))) do
                        local v_d = _item
                        do local unused = R.call(_fn332, v_d, v_out) end
                    end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "decl") then
                do local unused = R.call(_fn332, R.get(v_st, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "decl_typed") then
                do local unused = R.call(_fn332, R.get(v_st, R.num("3")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "destructure") then
                do local unused = R.call(_fn332, R.get(v_st, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "assign") then
                do local unused = R.call(_fn332, R.get(v_st, R.num("1")), v_out) end
                do local unused = R.call(_fn332, R.get(v_st, R.num("2")), v_out) end
                do return R.None end
            end
            if (((R.bin("==", v_tag, "expr") or R.bin("==", v_tag, "return")) or R.bin("==", v_tag, "yield")) or R.bin("==", v_tag, "break_value")) then
                do local unused = R.call(_fn332, R.get(v_st, R.num("1")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "send") then
                do local unused = R.call(_fn332, R.get(v_st, R.num("1")), v_out) end
                do local unused = R.call(_fn332, R.get(v_st, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "if") then
                for _item in R.iter(R.get(v_st, R.num("1"))) do
                    local v_br = _item
                    do local unused = R.call(_fn332, R.get(v_br, R.num("0")), v_out) end
                    do local unused = R.call(_fn334, R.get(v_br, R.num("1")), v_out) end
                end
                do local unused = R.call(_fn334, R.get(v_st, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "while") then
                do local unused = R.call(_fn332, R.get(v_st, R.num("1")), v_out) end
                do local unused = R.call(_fn334, R.get(v_st, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "loop") then
                do local unused = R.call(_fn334, R.get(v_st, R.num("1")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "for") then
                do local unused = R.call(_fn332, R.get(v_st, R.num("2")), v_out) end
                do local unused = R.call(_fn334, R.get(v_st, R.num("3")), v_out) end
                do return R.None end
            end
            if (R.bin("==", v_tag, "labeled") or R.bin("==", v_tag, "mod")) then
                do local unused = R.call(_fn334, R.get(v_st, R.num("2")), v_out) end
                do return R.None end
            end
            if R.bin("==", v_tag, "actor") then
                for _item in R.iter(R.get(v_st, R.num("4"))) do
                    local v_h = _item
                    if R.bin(">", R.call(P["len"], R.get(v_h, R.num("1"))), R.num("0")) then
                        do local unused = R.call(_fn332, R.get(R.get(v_h, R.num("1")), R.num("0")), v_out) end
                    end
                    do local unused = R.call(_fn334, R.get(v_h, R.num("2")), v_out) end
                end
                do return R.None end
            end
            if R.bin("==", v_tag, "handler") then
                for _item in R.iter(R.get(v_st, R.num("2"))) do
                    local v_cl = _item
                    if R.bin(">", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                        do local unused = R.call(_fn332, R.get(R.get(v_cl, R.num("2")), R.num("0")), v_out) end
                    end
                    do local unused = R.call(_fn334, R.get(v_cl, R.num("3")), v_out) end
                end
                do return R.None end
            end
            if ((R.bin("==", v_tag, "use") or R.bin("==", v_tag, "typedef")) or R.bin("==", v_tag, "effect")) then
                do return R.None end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for reach_refs_stmt")
end)
    _mod7["reach_refs_stmt"] = _fn333
_fn334 = R.fn("reach_refs_stmts", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "out"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_out = R.patternArg(A,K,1, "out")
            for _item in R.iter(v_stmts) do
                local v_st = _item
                do local unused = R.call(_fn333, v_st, v_out) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for reach_refs_stmts")
end)
    _mod7["reach_refs_stmts"] = _fn334
_fn335 = R.fn("reach_private", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return (R.bin(">", R.call(P["len"], v_name), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.num("1"), R.num("1")), "$")) end
            do return R.None end
        end
    end
    error("no matching clause for reach_private")
end)
    _mod7["reach_private"] = _fn335
_fn336 = R.fn("reach_walk", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"nodes", "by_name", "reach", "queue"},false,false) then
            local v_nodes = R.patternArg(A,K,0, "nodes")
            local v_by_name = R.patternArg(A,K,1, "by_name")
            local v_reach = R.patternArg(A,K,2, "reach")
            local v_queue = R.patternArg(A,K,3, "queue")
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_nodes)) do
                local v_name = R.get(v_nodes, v_i)
                if R.call(P["has_key"], v_by_name, v_name) then
                    for _item in R.iter(R.get(v_by_name, v_name)) do
                        local v_f = _item
                        if (not R.call(P["has_key"], v_reach, v_f)) then
                            R.set(v_reach, v_f, true)
                            do local unused = R.call(P["push_back"], v_queue, v_f) end
                        end
                    end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for reach_walk")
end)
    _mod7["reach_walk"] = _fn336
_fn337 = R.fn("reach_collect_refs", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"f"},false,false) then
            local v_f = R.patternArg(A,K,0, "f")
            local v_refs = R.list()
            if R.bin(">", R.call(P["len"], v_f), R.num("3")) then
                for _item in R.iter(R.get(v_f, R.num("3"))) do
                    local v_d = _item
                    do local unused = R.call(_fn332, v_d, v_refs) end
                end
            end
            for _item in R.iter(R.get(v_f, R.num("2"))) do
                local v_cl = _item
                for _item in R.iter(R.get(v_cl, R.num("1"))) do
                    local v_d = _item
                    if R.bin(">", R.call(P["len"], v_d), R.num("0")) then
                        do local unused = R.call(_fn332, R.get(v_d, R.num("0")), v_refs) end
                    end
                end
                if R.bin(">", R.call(P["len"], R.get(v_cl, R.num("2"))), R.num("0")) then
                    do local unused = R.call(_fn332, R.get(R.get(v_cl, R.num("2")), R.num("0")), v_refs) end
                end
                do local unused = R.call(_fn334, R.get(v_cl, R.num("3")), v_refs) end
            end
            do return v_refs end
            do return R.None end
        end
    end
    error("no matching clause for reach_collect_refs")
end)
    _mod7["reach_collect_refs"] = _fn337
_fn338 = R.fn("unreachable_functions", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "modules"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_modules = R.patternArg(A,K,1, "modules")
            local v_state = R.list(R.list(), R.map("",{}), R.map("",{}))
            do local unused = R.call(_fn331, v_stmts, false, v_state) end
            for _item in R.iter(v_modules) do
                local v_unit = _item
                do local unused = R.call(_fn331, R.get(v_unit, R.num("1")), false, v_state) end
            end
            local v_all = R.get(v_state, R.num("0"))
            local v_by_name = R.get(v_state, R.num("1"))
            local v_nested = R.get(v_state, R.num("2"))
            local v_reach = R.map("",{})
            local v_queue = R.list()
            for _item in R.iter(v_all) do
                local v_f = _item
                if (R.bin("==", R.get(v_f, R.num("0")), "op") or ((not R.call(P["has_key"], v_nested, v_f)) and (not R.call(_fn335, R.get(v_f, R.num("1")))))) then
                    if (not R.call(P["has_key"], v_reach, v_f)) then
                        R.set(v_reach, v_f, true)
                        do local unused = R.call(P["push_back"], v_queue, v_f) end
                    end
                end
            end
            local v_top_refs = R.list()
            do local unused = R.call(_fn334, v_stmts, v_top_refs) end
            for _item in R.iter(v_modules) do
                local v_unit = _item
                do local unused = R.call(_fn334, R.get(v_unit, R.num("1")), v_top_refs) end
            end
            do local unused = R.call(_fn336, v_top_refs, v_by_name, v_reach, v_queue) end
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_queue)) do
                local v_f = R.get(v_queue, v_i)
                local v_refs = R.call(_fn337, v_f)
                do local unused = R.call(_fn336, v_refs, v_by_name, v_reach, v_queue) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            local v_unused = R.map("",{})
            for _item in R.iter(v_all) do
                local v_f = _item
                if (not R.call(P["has_key"], v_reach, v_f)) then
                    R.set(v_unused, v_f, true)
                end
            end
            do return v_unused end
            do return R.None end
        end
    end
    error("no matching clause for unreachable_functions")
end)
    _mod7["unreachable_functions"] = _fn338
end
do
    _mod8 = {__module=true}
    local _fn339
    local _fn340
    local _fn341
_fn339 = R.fn("read_runtime_file", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"path"},false,false) then
            local v_path = R.patternArg(A,K,0, "path")
            local v_res = R.call(P["read_file"], v_path)
            if R.call(P["is_err"], v_res) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "cannot read runtime ", v_path), ": "), R.call(R["str"], R.call(P["unwrap_err"], v_res)))) end
            end
            do return R.call(P["unwrap"], v_res) end
            do return R.None end
        end
    end
    error("no matching clause for read_runtime_file")
end)
    _mod8["read_runtime_file"] = _fn339
_fn340 = R.fn("find_runtime_from", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"start_dir"},false,false) then
            local v_start_dir = R.patternArg(A,K,0, "start_dir")
            local v_dir = v_start_dir
            if R.bin("==", v_dir, "") then
                v_dir = "."
            end
            local v_i = R.num("0")
            while R.bin("<", v_i, R.num("8")) do
                for _item in R.iter(R.list(R.bin("+", v_dir, "/runtime.lua"), R.bin("+", v_dir, "/selfhost/runtime.lua"))) do
                    local v_cand = _item
                    if R.call(R["path_exists"], v_cand) then
                        do return v_cand end
                    end
                end
                local v_parent = R.call(P["path_dirname"], v_dir)
                if R.bin("==", v_parent, v_dir) then
                    do break end
                end
                v_dir = v_parent
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for find_runtime_from")
end)
    _mod8["find_runtime_from"] = _fn340
_fn341 = R.fn("runtime_bundle", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"start_dir"},false,false) then
            local v_start_dir = R.patternArg(A,K,0, "start_dir")
            local v_override = R.call(P["env"], "SIMP_RUNTIME")
            if R.call(P["is_some"], v_override) then
                do return R.call(_fn339, R.call(P["unwrap"], v_override)) end
            end
            local v_found = R.call(_fn340, v_start_dir)
            if R.bin("!=", v_found, "") then
                do return R.call(_fn339, v_found) end
            end
            local v_script = R.call(R["script_path"])
            if R.bin("!=", v_script, "") then
                v_found = R.call(_fn340, R.call(P["path_dirname"], v_script))
                if R.bin("!=", v_found, "") then
                    do return R.call(_fn339, v_found) end
                end
            end
            v_found = R.call(_fn340, R.call(R["cwd"]))
            if R.bin("!=", v_found, "") then
                do return R.call(_fn339, v_found) end
            end
            do local unused = R.call(R.field(_mod1, "fail"), "cannot find runtime.lua; set SIMP_RUNTIME or place runtime.lua next to the input/project/compiler") end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for runtime_bundle")
end)
    _mod8["runtime_bundle"] = _fn341
end
do
    _mod9 = {__module=true}
    local _fn342
    local _fn343
    local _fn344
    local _fn345
    local _fn346
    local _fn347
    local _fn348
    local _fn349
    local _fn350
    local _fn351
    local _fn352
    local _fn353
    local _fn354
    local _fn355
    local _fn356
    local _fn357
    local _fn358
    local _fn359
    local _fn360
    local _fn361
    local _fn362
    local _fn363
    local _fn364
    local _fn365
    local _fn366
    local _fn367
    local _fn368
    local _fn369
    local _fn370
    local _fn371
    local _fn372
    local _fn373
    local _fn374
    local _fn375
    local _fn376
    local _fn377
    local _fn378
    local _fn379
    local _fn380
    local _fn381
    local _fn382
    local _fn383
    local _fn384
    local _fn385
    local _fn386
    local _fn387
    local _fn388
    local _fn389
    local _fn390
    local _fn391
    local _fn392
    local _fn393
    local _fn394
    local _fn395
    local _fn396
    local _fn397
    local _fn398
    local _fn399
    local _fn400
    local _fn401
    local _fn402
    local _fn403
    local _fn404
    local _fn405
    local _fn406
    local _fn407
    local _fn408
    local _fn409
    local _fn410
    local _fn411
    local _fn412
    local _fn413
    local _fn414
    local _fn415
    local _fn416
    local _fn417
    local _fn418
    local _fn419
    local _fn420
    local _fn421
    local _fn422
    local _fn423
    local _fn424
    local _fn425
    local _fn426
    local _fn427
    local _fn428
    local _fn429
_fn342 = R.fn("proj_starts_with", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "prefix"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_prefix = R.patternArg(A,K,1, "prefix")
            do return (R.bin(">=", R.call(P["len"], v_s), R.call(P["len"], v_prefix)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.call(P["len"], v_prefix)), v_prefix)) end
            do return R.None end
        end
    end
    error("no matching clause for proj_starts_with")
end)
    _mod9["proj_starts_with"] = _fn342
_fn343 = R.fn("proj_name_in_list", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for proj_name_in_list")
end)
    _mod9["proj_name_in_list"] = _fn343
_fn344 = R.fn("proj_trim", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_a = R.num("1")
            local v_b = R.call(P["len"], v_s)
            while (R.bin("<=", v_a, v_b) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("13"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_a), R.num("10")))) do
                v_a = R.bin("+", v_a, R.num("1"))
            end
            while (R.bin(">=", v_b, v_a) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("13"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_b), R.num("10")))) do
                v_b = R.bin("-", v_b, R.num("1"))
            end
            if R.bin("<", v_b, v_a) then
                do return "" end
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_a, v_b) end
            do return R.None end
        end
    end
    error("no matching clause for proj_trim")
end)
    _mod9["proj_trim"] = _fn344
_fn345 = R.fn("proj_split_lines", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_lines = R.list()
            local v_start = R.num("1")
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_src)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
                if (R.bin("==", v_c, R.num("10")) or R.bin("==", v_c, R.num("13"))) then
                    do local unused = R.call(P["push_back"], v_lines, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_start, R.bin("-", v_i, R.num("1")))) end
                    if ((R.bin("==", v_c, R.num("13")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("10"))) then
                        v_i = R.bin("+", v_i, R.num("1"))
                    end
                    v_start = R.bin("+", v_i, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin("<=", v_start, v_n) then
                do local unused = R.call(P["push_back"], v_lines, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_start, v_n)) end
            end
            do return v_lines end
            do return R.None end
        end
    end
    error("no matching clause for proj_split_lines")
end)
    _mod9["proj_split_lines"] = _fn345
_fn346 = R.fn("proj_find_byte", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "target", "from"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_target = R.patternArg(A,K,1, "target")
            local v_from = R.patternArg(A,K,2, "from")
            local v_i = v_from
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i), v_target) then
                    do return v_i end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.neg(R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_find_byte")
end)
    _mod9["proj_find_byte"] = _fn346
_fn347 = R.fn("proj_find_sub", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "needle"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_needle = R.patternArg(A,K,1, "needle")
            local v_n = R.call(P["len"], v_s)
            local v_m = R.call(P["len"], v_needle)
            if R.bin("==", v_m, R.num("0")) then
                do return R.num("1") end
            end
            local v_i = R.num("1")
            while R.bin("<=", R.bin("-", R.bin("+", v_i, v_m), R.num("1")), v_n) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, R.bin("-", R.bin("+", v_i, v_m), R.num("1"))), v_needle) then
                    do return v_i end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.neg(R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_find_sub")
end)
    _mod9["proj_find_sub"] = _fn347
_fn348 = R.fn("proj_quoted", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_open_at = R.call(_fn346, v_s, R.num("34"), R.num("1"))
            if R.bin("<", v_open_at, R.num("0")) then
                do return "" end
            end
            local v_close_at = R.call(_fn346, v_s, R.num("34"), R.bin("+", v_open_at, R.num("1")))
            if R.bin("<", v_close_at, R.num("0")) then
                do return "" end
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_open_at, R.num("1")), R.bin("-", v_close_at, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for proj_quoted")
end)
    _mod9["proj_quoted"] = _fn348
_fn349 = R.fn("proj_all_quoted", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_out = R.list()
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i), R.num("34")) then
                    local v_close_at = R.call(_fn346, v_s, R.num("34"), R.bin("+", v_i, R.num("1")))
                    if R.bin("<", v_close_at, R.num("0")) then
                        do return v_out end
                    end
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_i, R.num("1")), R.bin("-", v_close_at, R.num("1")))) end
                    v_i = R.bin("+", v_close_at, R.num("1"))
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for proj_all_quoted")
end)
    _mod9["proj_all_quoted"] = _fn349
_fn350 = R.fn("proj_attr", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"rest", "key"},false,false) then
            local v_rest = R.patternArg(A,K,0, "rest")
            local v_key = R.patternArg(A,K,1, "key")
            local v_pos = R.call(_fn347, v_rest, v_key)
            if R.bin("<", v_pos, R.num("0")) then
                do return "" end
            end
            local v_tail = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.bin("+", v_pos, R.call(P["len"], v_key)), R.call(P["len"], v_rest))
            local v_eq = R.call(_fn346, v_tail, R.num("61"), R.num("1"))
            if R.bin("<", v_eq, R.num("0")) then
                do return "" end
            end
            do return R.call(_fn348, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tail, R.bin("+", v_eq, R.num("1")), R.call(P["len"], v_tail))) end
            do return R.None end
        end
    end
    error("no matching clause for proj_attr")
end)
    _mod9["proj_attr"] = _fn350
_fn351 = R.fn("proj_lower", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_out = R.list()
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if (R.bin(">=", v_c, R.num("65")) and R.bin("<=", v_c, R.num("90"))) then
                    v_c = R.bin("+", v_c, R.num("32"))
                end
                do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "char", v_char, v_c)) end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.call(P["join"], v_out, "") end
            do return R.None end
        end
    end
    error("no matching clause for proj_lower")
end)
    _mod9["proj_lower"] = _fn351
_fn352 = R.fn("proj_repo_normalize", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_r = R.call(_fn344, v_s)
            while (R.bin(">", R.call(P["len"], v_r), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_r, R.call(P["len"], v_r)), R.num("47"))) do
                v_r = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_r, R.num("1"), R.bin("-", R.call(P["len"], v_r), R.num("1")))
            end
            if (R.bin(">=", R.call(P["len"], v_r), R.num("4")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_r, R.bin("-", R.call(P["len"], v_r), R.num("3")), R.call(P["len"], v_r)), ".git")) then
                v_r = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_r, R.num("1"), R.bin("-", R.call(P["len"], v_r), R.num("4")))
            end
            while (R.bin(">", R.call(P["len"], v_r), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_r, R.call(P["len"], v_r)), R.num("47"))) do
                v_r = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_r, R.num("1"), R.bin("-", R.call(P["len"], v_r), R.num("1")))
            end
            if R.call(_fn342, v_r, "https://") then
                v_r = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_r, R.num("9"), R.call(P["len"], v_r))
            end
            if R.call(_fn342, v_r, "github.com/") then
                do return R.call(_fn351, v_r) end
            end
            do return v_r end
            do return R.None end
        end
    end
    error("no matching clause for proj_repo_normalize")
end)
    _mod9["proj_repo_normalize"] = _fn352
_fn353 = R.fn("proj_has_byte", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "target"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_target = R.patternArg(A,K,1, "target")
            do return R.bin(">=", R.call(_fn346, v_s, v_target, R.num("1")), R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_has_byte")
end)
    _mod9["proj_has_byte"] = _fn353
_fn354 = R.fn("proj_is_alpha", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return ((R.bin(">=", v_c, R.num("65")) and R.bin("<=", v_c, R.num("90"))) or (R.bin(">=", v_c, R.num("97")) and R.bin("<=", v_c, R.num("122")))) end
            do return R.None end
        end
    end
    error("no matching clause for proj_is_alpha")
end)
    _mod9["proj_is_alpha"] = _fn354
_fn355 = R.fn("proj_is_digit", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return (R.bin(">=", v_c, R.num("48")) and R.bin("<=", v_c, R.num("57"))) end
            do return R.None end
        end
    end
    error("no matching clause for proj_is_digit")
end)
    _mod9["proj_is_digit"] = _fn355
_fn356 = R.fn("proj_chars_ok", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "allow_dash", "allow_dot", "allow_uscore"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_allow_dash = R.patternArg(A,K,1, "allow_dash")
            local v_allow_dot = R.patternArg(A,K,2, "allow_dot")
            local v_allow_uscore = R.patternArg(A,K,3, "allow_uscore")
            if R.bin("==", R.call(P["len"], v_s), R.num("0")) then
                do return false end
            end
            local v_i = R.num("1")
            while R.bin("<=", v_i, R.call(P["len"], v_s)) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                local v_ok = (R.call(_fn354, v_c) or R.call(_fn355, v_c))
                if (v_allow_dash and R.bin("==", v_c, R.num("45"))) then
                    v_ok = true
                end
                if (v_allow_dot and R.bin("==", v_c, R.num("46"))) then
                    v_ok = true
                end
                if (v_allow_uscore and R.bin("==", v_c, R.num("95"))) then
                    v_ok = true
                end
                if (not v_ok) then
                    do return false end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for proj_chars_ok")
end)
    _mod9["proj_chars_ok"] = _fn356
_fn357 = R.fn("proj_repo_valid", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"repo"},false,false) then
            local v_repo = R.patternArg(A,K,0, "repo")
            if R.call(_fn342, v_repo, "file:///") then
                local v_rest = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_repo, R.num("9"), R.call(P["len"], v_repo))
                if R.bin("<", R.call(P["len"], v_rest), R.num("1")) then
                    do return false end
                end
                if ((R.call(_fn353, v_rest, R.num("0")) or R.call(_fn353, v_rest, R.num("10"))) or R.call(_fn353, v_rest, R.num("13"))) then
                    do return false end
                end
                do return true end
            end
            if R.call(_fn342, v_repo, "https://") then
                local v_tail = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_repo, R.num("9"), R.call(P["len"], v_repo))
                if (((((R.bin("<", R.call(P["len"], v_tail), R.num("3")) or R.call(_fn353, v_tail, R.num("63"))) or R.call(_fn353, v_tail, R.num("35"))) or R.call(_fn353, v_tail, R.num("92"))) or R.call(_fn353, v_tail, R.num("37"))) or R.call(_fn353, v_tail, R.num("32"))) then
                    do return false end
                end
                local v_slash1 = R.call(_fn346, v_tail, R.num("47"), R.num("1"))
                if R.bin("<=", v_slash1, R.num("1")) then
                    do return false end
                end
                local v_host = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tail, R.num("1"), R.bin("-", v_slash1, R.num("1")))
                if R.bin(">=", R.call(_fn346, v_host, R.num("64"), R.num("1")), R.num("0")) then
                    do return false end
                end
                local v_path = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tail, R.bin("+", v_slash1, R.num("1")), R.call(P["len"], v_tail))
                if R.bin("<=", R.call(_fn346, v_path, R.num("47"), R.num("1")), R.num("0")) then
                    do return false end
                end
                if (R.call(_fn342, v_path, "/") or R.bin(">=", R.call(_fn347, v_path, "//"), R.num("0"))) then
                    do return false end
                end
                do return R.call(_fn356, v_host, true, true, false) end
            end
            if R.call(_fn342, v_repo, "github.com/") then
                local v_tail = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_repo, R.num("12"), R.call(P["len"], v_repo))
                local v_slash = R.call(_fn346, v_tail, R.num("47"), R.num("1"))
                if (R.bin("<=", v_slash, R.num("1")) or R.bin("==", v_slash, R.call(P["len"], v_tail))) then
                    do return false end
                end
                local v_owner = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tail, R.num("1"), R.bin("-", v_slash, R.num("1")))
                local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tail, R.bin("+", v_slash, R.num("1")), R.call(P["len"], v_tail))
                if R.bin(">=", R.call(_fn346, v_name, R.num("47"), R.num("1")), R.num("0")) then
                    do return false end
                end
                do return (R.call(_fn356, v_owner, true, false, false) and R.call(_fn356, v_name, true, true, true)) end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for proj_repo_valid")
end)
    _mod9["proj_repo_valid"] = _fn357
_fn358 = R.fn("proj_valid_alias", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"alias"},false,false) then
            local v_alias = R.patternArg(A,K,0, "alias")
            if R.bin("==", R.call(P["len"], v_alias), R.num("0")) then
                do return false end
            end
            local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_alias, R.num("1"))
            if (R.bin("<", v_c, R.num("65")) or R.bin(">", v_c, R.num("90"))) then
                do return false end
            end
            do return (R.call(_fn356, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_alias, R.num("2"), R.call(P["len"], v_alias)), false, false, true) or R.bin("==", R.call(P["len"], v_alias), R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for proj_valid_alias")
end)
    _mod9["proj_valid_alias"] = _fn358
_fn359 = R.fn("proj_valid_target", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"t"},false,false) then
            local v_t = R.patternArg(A,K,0, "t")
            do return ((R.bin("==", v_t, "luajit") or R.bin("==", v_t, "lua5.4")) or R.bin("==", v_t, "lua5.5")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_valid_target")
end)
    _mod9["proj_valid_target"] = _fn359
_fn360 = R.fn("proj_valid_entry", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"entry"},false,false) then
            local v_entry = R.patternArg(A,K,0, "entry")
            if ((((((R.bin("==", v_entry, "") or R.call(_fn342, v_entry, "/")) or R.call(_fn353, v_entry, R.num("92"))) or R.call(_fn353, v_entry, R.num("58"))) or R.call(_fn353, v_entry, R.num("0"))) or R.call(_fn353, v_entry, R.num("10"))) or R.call(_fn353, v_entry, R.num("13"))) then
                do return false end
            end
            if R.bin(">=", R.call(_fn347, v_entry, ".."), R.num("0")) then
                do return false end
            end
            local v_start = R.num("1")
            local v_i = R.num("1")
            while R.bin("<=", v_i, R.bin("+", R.call(P["len"], v_entry), R.num("1"))) do
                local v_at_end = R.bin(">", v_i, R.call(P["len"], v_entry))
                if (v_at_end or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_entry, v_i), R.num("47"))) then
                    local v_seg = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_entry, v_start, R.bin("-", v_i, R.num("1")))
                    if (((((((R.bin("==", v_seg, "") or R.bin("==", v_seg, ".")) or R.bin("==", v_seg, "..")) or R.bin("==", v_seg, ".git")) or R.bin("==", v_seg, "simp.lock")) or R.bin("==", v_seg, "vendor")) or R.bin("==", v_seg, "dist")) or R.bin("==", v_seg, "target")) then
                        do return false end
                    end
                    v_start = R.bin("+", v_i, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for proj_valid_entry")
end)
    _mod9["proj_valid_entry"] = _fn360
_fn361 = R.fn("proj_validate_dependency", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"alias", "dep", "where"},false,false) then
            local v_alias = R.patternArg(A,K,0, "alias")
            local v_dep = R.patternArg(A,K,1, "dep")
            local v_where = R.patternArg(A,K,2, "where")
            if (not R.call(_fn358, v_alias)) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": expected uppercase dependency alias, got \""), v_alias), "\"")) end
            end
            local v_repo = R.get(v_dep, R.num("1"))
            local v_version = R.get(v_dep, R.num("2"))
            local v_kind = R.get(v_dep, R.num("3"))
            local v_entry = R.get(v_dep, R.num("4"))
            local v_cdecl = ""
            if R.bin(">", R.call(P["len"], v_dep), R.num("5")) then
                v_cdecl = R.get(v_dep, R.num("5"))
            end
            if (not R.call(_fn357, v_repo)) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_where, ": "), v_alias), ": invalid module repository \""), v_repo), "\"")) end
            end
            if (not R.call(_fn409, v_version)) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_where, ": "), v_alias), ": invalid version \""), v_version), "\"")) end
            end
            if (R.bin("==", v_kind, "") or R.bin("==", v_kind, "simp")) then
                if (R.bin("!=", v_entry, "") or R.bin("!=", v_cdecl, "")) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": "), v_alias), ": simp dependencies cannot specify entry or cdef")) end
                end
                do return R.None end
            end
            if R.bin("==", v_kind, "lua") then
                if R.bin("!=", v_cdecl, "") then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": "), v_alias), ": lua dependencies cannot specify cdef")) end
                end
                if ((not R.call(_fn362, v_entry, ".lua")) or (not R.call(_fn360, v_entry))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_where, ": "), v_alias), ": expected safe relative .lua entry, got \""), v_entry), "\"")) end
                end
                do return R.None end
            end
            if R.bin("==", v_kind, "c") then
                if ((not R.call(_fn362, v_entry, ".c")) or (not R.call(_fn360, v_entry))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_where, ": "), v_alias), ": expected safe relative .c entry, got \""), v_entry), "\"")) end
                end
                if R.bin("!=", v_cdecl, "") then
                    if (not R.call(_fn362, v_cdecl, ";")) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": "), v_alias), ": c dependency cdef must end with a semicolon")) end
                    end
                end
                do return R.None end
            end
            do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_where, ": "), v_alias), ": unknown dependency kind \""), v_kind), "\"")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_validate_dependency")
end)
    _mod9["proj_validate_dependency"] = _fn361
_fn362 = R.fn("cli_ends_with_p", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "suffix"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_suffix = R.patternArg(A,K,1, "suffix")
            do return (R.bin(">=", R.call(P["len"], v_s), R.call(P["len"], v_suffix)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", R.bin("-", R.call(P["len"], v_s), R.call(P["len"], v_suffix)), R.num("1")), R.call(P["len"], v_s)), v_suffix)) end
            do return R.None end
        end
    end
    error("no matching clause for cli_ends_with_p")
end)
    _mod9["cli_ends_with_p"] = _fn362
_fn363 = R.fn("proj_validate_relative_dir", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"p", "where"},false,false) then
            local v_p = R.patternArg(A,K,0, "p")
            local v_where = R.patternArg(A,K,1, "where")
            if ((R.bin("==", v_p, "") or R.call(_fn342, v_p, "/")) or R.bin(">=", R.call(_fn347, v_p, ".."), R.num("0"))) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": expected relative directory, got \""), v_p), "\"")) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_validate_relative_dir")
end)
    _mod9["proj_validate_relative_dir"] = _fn363
_fn364 = R.fn("proj_validate_manifest", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"m", "where"},false,false) then
            local v_m = R.patternArg(A,K,0, "m")
            local v_where = R.patternArg(A,K,1, "where")
            if (R.bin("==", R.call(P["len"], v_m), R.num("0")) or R.bin("==", R.get(v_m, R.num("0")), "")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", v_where, ": missing module")) end
            end
            if (not R.call(_fn357, R.get(v_m, R.num("0")))) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": invalid module repository \""), R.get(v_m, R.num("0"))), "\"")) end
            end
            local v_target = R.get(v_m, R.num("4"))
            if (R.bin("!=", v_target, "") and (not R.call(_fn359, v_target))) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": invalid Lua target \""), v_target), "\"")) end
            end
            for _item in R.iter(R.get(v_m, R.num("5"))) do
                local v_t = _item
                if (not R.call(_fn359, v_t)) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": invalid Lua target \""), v_t), "\"")) end
                end
            end
            local v_seen_aliases = R.list()
            for _item in R.iter(R.get(v_m, R.num("1"))) do
                local v_dep = _item
                if R.call(_fn343, v_seen_aliases, R.get(v_dep, R.num("0"))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": duplicate dependency alias \""), R.get(v_dep, R.num("0"))), "\"")) end
                end
                do local unused = R.call(P["push_back"], v_seen_aliases, R.get(v_dep, R.num("0"))) end
                do local unused = R.call(_fn361, R.get(v_dep, R.num("0")), v_dep, v_where) end
            end
            local v_seen_repos = R.list()
            for _item in R.iter(R.get(v_m, R.num("2"))) do
                local v_pair = _item
                if (not R.call(_fn357, R.get(v_pair, R.num("0")))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": invalid replacement repository \""), R.get(v_pair, R.num("0"))), "\"")) end
                end
                do local unused = R.call(_fn363, R.get(v_pair, R.num("1")), v_where) end
                if R.call(_fn343, v_seen_repos, R.get(v_pair, R.num("0"))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", v_where, ": duplicate replacement for "), R.get(v_pair, R.num("0")))) end
                end
                do local unused = R.call(P["push_back"], v_seen_repos, R.get(v_pair, R.num("0"))) end
            end
            for _item in R.iter(R.get(v_m, R.num("3"))) do
                local v_member = _item
                do local unused = R.call(_fn363, v_member, v_where) end
            end
            for _item in R.iter(R.get(v_m, R.num("6"))) do
                local v_ext = _item
                if (not R.call(_fn358, R.get(v_ext, R.num("0")))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": invalid external alias \""), R.get(v_ext, R.num("0"))), "\"")) end
                end
                if R.bin("==", R.get(v_ext, R.num("1")), "") then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", v_where, ": invalid external \""), R.get(v_ext, R.num("0"))), "\"")) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_validate_manifest")
end)
    _mod9["proj_validate_manifest"] = _fn364
_fn365 = R.fn("parse_manifest", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_module_name = ""
            local v_deps = R.list()
            local v_replaces = R.list()
            local v_members = R.list()
            local v_target = ""
            local v_targets = R.list()
            local v_external = R.list()
            local v_section = ""
            for _item in R.iter(R.call(_fn345, v_src)) do
                local v_raw = _item
                local v_line = R.call(_fn344, v_raw)
                if R.bin("==", R.call(P["len"], v_line), R.num("0")) then
                    do local unused = R.None end
                elseif R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.num("1"), R.num("1")), "#") then
                    do local unused = R.None end
                elseif R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.num("1"), R.num("1")), "[") then
                    local v_close_at = R.call(_fn346, v_line, R.num("93"), R.num("2"))
                    if R.bin(">", v_close_at, R.num("0")) then
                        v_section = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.num("2"), R.bin("-", v_close_at, R.num("1"))))
                    end
                elseif (R.bin("==", v_section, "") and R.call(_fn342, v_line, "module")) then
                    local v_eq = R.call(_fn346, v_line, R.num("61"), R.num("1"))
                    if R.bin(">", v_eq, R.num("0")) then
                        v_module_name = R.call(_fn352, R.call(_fn348, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", v_eq, R.num("1")), R.call(P["len"], v_line))))
                    end
                elseif (R.bin("==", v_section, "") and R.call(_fn342, v_line, "targets")) then
                    local v_eq = R.call(_fn346, v_line, R.num("61"), R.num("1"))
                    if R.bin(">", v_eq, R.num("0")) then
                        for _item in R.iter(R.call(_fn349, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", v_eq, R.num("1")), R.call(P["len"], v_line)))) do
                            local v_item = _item
                            do local unused = R.call(P["push_back"], v_targets, v_item) end
                        end
                    end
                elseif (R.bin("==", v_section, "") and R.call(_fn342, v_line, "target")) then
                    local v_eq = R.call(_fn346, v_line, R.num("61"), R.num("1"))
                    if R.bin(">", v_eq, R.num("0")) then
                        v_target = R.call(_fn348, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", v_eq, R.num("1")), R.call(P["len"], v_line)))
                    end
                elseif R.bin("==", v_section, "dependencies") then
                    local v_eq = R.call(_fn346, v_line, R.num("61"), R.num("1"))
                    if R.bin(">", v_eq, R.num("0")) then
                        local v_alias = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.num("1"), R.bin("-", v_eq, R.num("1"))))
                        local v_rest = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", v_eq, R.num("1")), R.call(P["len"], v_line))
                        do local unused = R.call(P["push_back"], v_deps, R.list(v_alias, R.call(_fn352, R.call(_fn350, v_rest, "git")), R.call(_fn350, v_rest, "version"), R.call(_fn350, v_rest, "kind"), R.call(_fn350, v_rest, "entry"), R.call(_fn350, v_rest, "cdef"))) end
                    end
                elseif R.bin("==", v_section, "replace") then
                    local v_eq = R.call(_fn346, v_line, R.num("61"), R.num("1"))
                    if R.bin(">", v_eq, R.num("0")) then
                        local v_repo = R.call(_fn352, R.call(_fn348, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.num("1"), R.bin("-", v_eq, R.num("1")))))
                        local v_local_path = R.call(_fn348, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", v_eq, R.num("1")), R.call(P["len"], v_line)))
                        do local unused = R.call(P["push_back"], v_replaces, R.list(v_repo, v_local_path)) end
                    end
                elseif R.bin("==", v_section, "workspace") then
                    if R.call(_fn342, v_line, "members") then
                        local v_eq = R.call(_fn346, v_line, R.num("61"), R.num("1"))
                        if R.bin(">", v_eq, R.num("0")) then
                            for _item in R.iter(R.call(_fn349, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", v_eq, R.num("1")), R.call(P["len"], v_line)))) do
                                local v_member = _item
                                do local unused = R.call(P["push_back"], v_members, v_member) end
                            end
                        end
                    end
                elseif R.bin("==", v_section, "external") then
                    local v_eq = R.call(_fn346, v_line, R.num("61"), R.num("1"))
                    if R.bin(">", v_eq, R.num("0")) then
                        local v_alias = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.num("1"), R.bin("-", v_eq, R.num("1"))))
                        local v_host = R.call(_fn348, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.bin("+", v_eq, R.num("1")), R.call(P["len"], v_line)))
                        do local unused = R.call(P["push_back"], v_external, R.list(v_alias, v_host)) end
                    end
                end
            end
            do return R.list(v_module_name, v_deps, v_replaces, v_members, v_target, v_targets, v_external) end
            do return R.None end
        end
    end
    error("no matching clause for parse_manifest")
end)
    _mod9["parse_manifest"] = _fn365
_fn366 = R.fn("project_manifest", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_res = R.call(P["read_file"], R.bin("+", v_root, "/simp.toml"))
            if R.call(P["is_err"], v_res) then
                do return R.list() end
            end
            local v_m = R.call(_fn365, R.call(P["unwrap"], v_res))
            do local unused = R.call(_fn364, v_m, R.bin("+", v_root, "/simp.toml")) end
            do return v_m end
            do return R.None end
        end
    end
    error("no matching clause for project_manifest")
end)
    _mod9["project_manifest"] = _fn366
_fn367 = R.fn("proj_toml_array", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            if R.bin("==", R.call(P["len"], v_items), R.num("0")) then
                do return "[]" end
            end
            local v_parts = R.list()
            for _item in R.iter(v_items) do
                local v_item = _item
                do local unused = R.call(P["push_back"], v_parts, R.bin("+", R.bin("+", "'", v_item), "'")) end
            end
            do return R.bin("+", R.bin("+", "[", R.call(P["join"], v_parts, ", ")), "]") end
            do return R.None end
        end
    end
    error("no matching clause for proj_toml_array")
end)
    _mod9["proj_toml_array"] = _fn367
_fn368 = R.fn("proj_find_pair", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "key"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_key = R.patternArg(A,K,1, "key")
            for _item in R.iter(v_items) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_key) then
                    do return v_pair end
                end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for proj_find_pair")
end)
    _mod9["proj_find_pair"] = _fn368
_fn369 = R.fn("project_normalized_manifest", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_m = R.call(_fn366, v_root)
            if R.bin("==", R.call(P["len"], v_m), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "not a Simp project: ", v_root)) end
            end
            local v_module_name = R.get(v_m, R.num("0"))
            local v_deps = R.get(v_m, R.num("1"))
            local v_replaces = R.get(v_m, R.num("2"))
            local v_members = R.get(v_m, R.num("3"))
            local v_target = R.get(v_m, R.num("4"))
            if R.bin("==", v_target, "") then
                v_target = "luajit"
            end
            local v_targets = R.get(v_m, R.num("5"))
            local v_external = R.get(v_m, R.num("6"))
            local v_lines = R.list(R.bin("+", R.bin("+", "module = '", v_module_name), "'"), R.bin("+", R.bin("+", "target = '", v_target), "'"), R.bin("+", "targets = ", R.call(_fn367, v_targets)), "")
            if R.bin(">", R.call(P["len"], v_deps), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, "[dependencies]") end
                local v_aliases = R.list()
                for _item in R.iter(v_deps) do
                    local v_dep = _item
                    do local unused = R.call(P["push_back"], v_aliases, R.get(v_dep, R.num("0"))) end
                end
                v_aliases = R.call(_fn394, v_aliases)
                for _item in R.iter(v_aliases) do
                    local v_alias = _item
                    local v_dep = R.call(_fn368, v_deps, v_alias)
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "[dependencies.", v_alias), "]")) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "git = '", R.get(v_dep, R.num("1"))), "'")) end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "version = '", R.get(v_dep, R.num("2"))), "'")) end
                    if R.bin("!=", R.get(v_dep, R.num("3")), "") then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "kind = '", R.get(v_dep, R.num("3"))), "'")) end
                    end
                    if R.bin("!=", R.get(v_dep, R.num("4")), "") then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "entry = '", R.get(v_dep, R.num("4"))), "'")) end
                    end
                    if (R.bin(">", R.call(P["len"], v_dep), R.num("5")) and R.bin("!=", R.get(v_dep, R.num("5")), "")) then
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "cdef = '", R.get(v_dep, R.num("5"))), "'")) end
                    end
                    do local unused = R.call(P["push_back"], v_lines, "") end
                end
            end
            do local unused = R.call(P["push_back"], v_lines, "[replace]") end
            local v_rep_keys = R.list()
            for _item in R.iter(v_replaces) do
                local v_pair = _item
                do local unused = R.call(P["push_back"], v_rep_keys, R.get(v_pair, R.num("0"))) end
            end
            v_rep_keys = R.call(_fn394, v_rep_keys)
            for _item in R.iter(v_rep_keys) do
                local v_key = _item
                local v_pair = R.call(_fn368, v_replaces, v_key)
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "'", v_key), "' = '"), R.get(v_pair, R.num("1"))), "'")) end
            end
            if R.bin(">", R.call(P["len"], v_rep_keys), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, "") end
            end
            do local unused = R.call(P["push_back"], v_lines, "[workspace]") end
            do local unused = R.call(P["push_back"], v_lines, R.bin("+", "members = ", R.call(_fn367, v_members))) end
            if R.bin(">", R.call(P["len"], v_external), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, "") end
                do local unused = R.call(P["push_back"], v_lines, "[external]") end
                local v_ext_keys = R.list()
                for _item in R.iter(v_external) do
                    local v_pair = _item
                    do local unused = R.call(P["push_back"], v_ext_keys, R.get(v_pair, R.num("0"))) end
                end
                v_ext_keys = R.call(_fn394, v_ext_keys)
                for _item in R.iter(v_ext_keys) do
                    local v_key = _item
                    local v_pair = R.call(_fn368, v_external, v_key)
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", v_key, " = '"), R.get(v_pair, R.num("1"))), "'")) end
                end
            end
            do return R.bin("+", R.call(P["join"], v_lines, "\n"), "\n") end
            do return R.None end
        end
    end
    error("no matching clause for project_normalized_manifest")
end)
    _mod9["project_normalized_manifest"] = _fn369
_fn370 = R.fn("project_is_dir", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"path"},false,false) then
            local v_path = R.patternArg(A,K,0, "path")
            do return (not R.call(P["is_err"], R.call(P["read_file"], R.bin("+", v_path, "/simp.toml")))) end
            do return R.None end
        end
    end
    error("no matching clause for project_is_dir")
end)
    _mod9["project_is_dir"] = _fn370
_fn371 = R.fn("project_entry_source", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_main_res = R.call(P["read_file"], R.bin("+", v_root, "/src/main.simp"))
            local v_lib_res = R.call(P["read_file"], R.bin("+", v_root, "/src/lib.simp"))
            if (not R.call(P["is_err"], v_main_res)) then
                if (not R.call(P["is_err"], v_lib_res)) then
                    do return R.bin("+", R.bin("+", R.call(P["unwrap"], v_lib_res), "\n"), R.call(P["unwrap"], v_main_res)) end
                end
                do return R.call(P["unwrap"], v_main_res) end
            end
            if (not R.call(P["is_err"], v_lib_res)) then
                do return R.call(P["unwrap"], v_lib_res) end
            end
            do local unused = R.call(R.field(_mod1, "fail"), "project has neither src/main.simp nor src/lib.simp") end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for project_entry_source")
end)
    _mod9["project_entry_source"] = _fn371
_fn372 = R.fn("project_lookup_local", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"local_dirs", "repo"},false,false) then
            local v_local_dirs = R.patternArg(A,K,0, "local_dirs")
            local v_repo = R.patternArg(A,K,1, "repo")
            local v_i = R.bin("-", R.call(P["len"], v_local_dirs), R.num("1"))
            while R.bin(">=", v_i, R.num("0")) do
                if R.bin("==", R.get(R.get(v_local_dirs, v_i), R.num("0")), v_repo) then
                    do return R.get(R.get(v_local_dirs, v_i), R.num("1")) end
                end
                v_i = R.bin("-", v_i, R.num("1"))
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for project_lookup_local")
end)
    _mod9["project_lookup_local"] = _fn372
_fn373 = R.fn("project_parse_units", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "dir", "ctx"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            do local unused = R.call(R.field(_mod2, "set_lex_file"), R.bin("+", v_dir, "/lib.simp")) end
            do local unused = R.call(R.field(_mod1, "set_source_file"), R.bin("+", v_dir, "/lib.simp")) end
            local v_toks = R.call(R.field(_mod2, "lex"), v_src)
            local v_ps = R.list(v_toks, R.num("0"), false, R.list())
            local v_stmts = R.call(R.field(_mod1, "parse_program"), v_ps)
            do local unused = R.call(R.field(_mod3, "resolve_uses"), v_stmts, v_dir, v_ctx) end
            do return v_stmts end
            do return R.None end
        end
    end
    error("no matching clause for project_parse_units")
end)
    _mod9["project_parse_units"] = _fn373
_fn374 = R.fn("project_local_dirs", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "manifest"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_manifest = R.patternArg(A,K,1, "manifest")
            local v_local_dirs = R.list()
            for _item in R.iter(R.get(v_manifest, R.num("3"))) do
                local v_member = _item
                local v_mdir = R.bin("+", R.bin("+", v_root, "/"), v_member)
                local v_mm = R.call(_fn366, v_mdir)
                if (R.bin(">", R.call(P["len"], v_mm), R.num("0")) and R.bin("!=", R.get(v_mm, R.num("0")), "")) then
                    do local unused = R.call(P["push_back"], v_local_dirs, R.list(R.get(v_mm, R.num("0")), v_mdir)) end
                end
            end
            for _item in R.iter(R.get(v_manifest, R.num("2"))) do
                local v_pair = _item
                do local unused = R.call(P["push_back"], v_local_dirs, R.list(R.get(v_pair, R.num("0")), R.bin("+", R.bin("+", v_root, "/"), R.get(v_pair, R.num("1"))))) end
            end
            do return v_local_dirs end
            do return R.None end
        end
    end
    error("no matching clause for project_local_dirs")
end)
    _mod9["project_local_dirs"] = _fn374
_fn375 = R.fn("proj_alloc_var", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "prefix"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_prefix = R.patternArg(A,K,1, "prefix")
            local v_counter = R.get(v_ctx, R.num("11"))
            local v_id = R.get(v_counter, R.num("0"))
            R.set(v_counter, R.num("0"), R.bin("+", v_id, R.num("1")))
            do return R.bin("+", R.bin("+", "_", v_prefix), R.call(R["str"], v_id)) end
            do return R.None end
        end
    end
    error("no matching clause for proj_alloc_var")
end)
    _mod9["proj_alloc_var"] = _fn375
_fn376 = R.fn("proj_add_prelude_line", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "line"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_line = R.patternArg(A,K,1, "line")
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("15")), v_line) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_add_prelude_line")
end)
    _mod9["proj_add_prelude_line"] = _fn376
_fn377 = R.fn("proj_add_external_binding", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx", "alias", "var"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_alias = R.patternArg(A,K,1, "alias")
            local v_var = R.patternArg(A,K,2, "var")
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("10")), R.list(v_alias, v_var)) end
            do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("14")), v_alias) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_add_external_binding")
end)
    _mod9["proj_add_external_binding"] = _fn377
_fn378 = R.fn("proj_lua_quote", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_parts = R.list()
            do local unused = R.call(P["push_back"], v_parts, "\"") end
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if R.bin("==", v_c, R.num("34")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\\"") end
                elseif R.bin("==", v_c, R.num("92")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\\\") end
                elseif R.bin("==", v_c, R.num("10")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\n") end
                elseif R.bin("==", v_c, R.num("13")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\r") end
                elseif R.bin("==", v_c, R.num("9")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\t") end
                else
                    do local unused = R.call(P["push_back"], v_parts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, v_i)) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do local unused = R.call(P["push_back"], v_parts, "\"") end
            do return R.call(P["join"], v_parts, "") end
            do return R.None end
        end
    end
    error("no matching clause for proj_lua_quote")
end)
    _mod9["proj_lua_quote"] = _fn378
_fn379 = R.fn("proj_lua_word", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"c"},false,false) then
            local v_c = R.patternArg(A,K,0, "c")
            do return ((R.call(_fn354, v_c) or R.call(_fn355, v_c)) or R.bin("==", v_c, R.num("95"))) end
            do return R.None end
        end
    end
    error("no matching clause for proj_lua_word")
end)
    _mod9["proj_lua_word"] = _fn379
_fn380 = R.fn("proj_lua_requires", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_out = R.list()
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_src)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i)
                if ((R.bin("==", v_c, R.num("45")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("1"))), R.num("45"))) then
                    if ((R.bin("<=", R.bin("+", v_i, R.num("3")), v_n) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("2"))), R.num("91"))) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_i, R.num("3"))), R.num("91"))) then
                        local v_j = R.bin("+", v_i, R.num("4"))
                        while (R.bin("<=", R.bin("+", v_j, R.num("1")), v_n) and (not (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("93")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("+", v_j, R.num("1"))), R.num("93"))))) do
                            v_j = R.bin("+", v_j, R.num("1"))
                        end
                        v_i = R.bin("+", v_j, R.num("2"))
                    else
                        while (R.bin("<=", v_i, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("10"))) do
                            v_i = R.bin("+", v_i, R.num("1"))
                        end
                    end
                elseif ((R.bin("==", v_c, R.num("34")) or R.bin("==", v_c, R.num("39"))) or R.bin("==", v_c, R.num("96"))) then
                    local v_q = v_c
                    v_i = R.bin("+", v_i, R.num("1"))
                    while (R.bin("<=", v_i, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), v_q)) do
                        if (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_i), R.num("92")) and R.bin("<=", R.bin("+", v_i, R.num("1")), v_n)) then
                            v_i = R.bin("+", v_i, R.num("2"))
                        else
                            v_i = R.bin("+", v_i, R.num("1"))
                        end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif ((R.call(_fn379, v_c) and R.bin("<=", R.bin("+", v_i, R.num("6")), v_n)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_i, R.bin("+", v_i, R.num("6"))), "require")) then
                    local v_after = R.bin("+", v_i, R.num("7"))
                    if (R.bin("<=", v_after, v_n) and R.call(_fn379, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_after))) then
                        v_i = v_after
                    elseif (R.bin(">", v_i, R.num("1")) and R.call(_fn379, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, R.bin("-", v_i, R.num("1"))))) then
                        v_i = R.bin("+", v_i, R.num("1"))
                    else
                        local v_j = v_after
                        while (R.bin("<=", v_j, v_n) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("13")))) do
                            v_j = R.bin("+", v_j, R.num("1"))
                        end
                        if (R.bin("<=", v_j, v_n) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("40"))) then
                            v_j = R.bin("+", v_j, R.num("1"))
                            while (R.bin("<=", v_j, v_n) and (((R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("9"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("10"))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("13")))) do
                                v_j = R.bin("+", v_j, R.num("1"))
                            end
                        end
                        local v_q = R.num("0")
                        if R.bin("<=", v_j, v_n) then
                            v_q = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j)
                        end
                        if (R.bin("==", v_q, R.num("34")) or R.bin("==", v_q, R.num("39"))) then
                            v_j = R.bin("+", v_j, R.num("1"))
                            local v_a = v_j
                            while (R.bin("<=", v_j, v_n) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), v_q)) do
                                if (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_src, v_j), R.num("92")) and R.bin("<=", R.bin("+", v_j, R.num("1")), v_n)) then
                                    v_j = R.bin("+", v_j, R.num("2"))
                                else
                                    v_j = R.bin("+", v_j, R.num("1"))
                                end
                            end
                            local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_src, v_a, R.bin("-", v_j, R.num("1")))
                            if (R.bin("!=", v_name, "") and (not R.call(_fn343, v_out, v_name))) then
                                do local unused = R.call(P["push_back"], v_out, v_name) end
                            end
                            v_i = R.bin("+", v_j, R.num("1"))
                        else
                            v_i = v_after
                        end
                    end
                else
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for proj_lua_requires")
end)
    _mod9["proj_lua_requires"] = _fn380
_fn381 = R.fn("proj_lua_module_file", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"dir", "name"},false,false) then
            local v_dir = R.patternArg(A,K,0, "dir")
            local v_name = R.patternArg(A,K,1, "name")
            local v_base = ""
            local v_i = R.num("1")
            while R.bin("<=", v_i, R.call(P["len"], v_name)) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, v_i)
                if R.bin("==", v_c, R.num("46")) then
                    v_base = R.bin("+", v_base, "/")
                else
                    v_base = R.bin("+", v_base, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, v_i, v_i))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            for _item in R.iter(R.list(R.bin("+", v_base, ".lua"), R.bin("+", v_base, "/init.lua"))) do
                local v_cand = _item
                if ((R.call(_fn360, v_cand) and R.call(R["path_exists"], R.bin("+", R.bin("+", v_dir, "/"), v_cand))) and (not R.call(P["is_err"], R.call(P["read_file"], R.bin("+", R.bin("+", v_dir, "/"), v_cand))))) then
                    do return v_cand end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for proj_lua_module_file")
end)
    _mod9["proj_lua_module_file"] = _fn381
_fn382 = R.fn("proj_install_lua_dep", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"alias", "dir", "entry", "ctx"},false,false) then
            local v_alias = R.patternArg(A,K,0, "alias")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_entry = R.patternArg(A,K,2, "entry")
            local v_ctx = R.patternArg(A,K,3, "ctx")
            if ((not R.call(_fn360, v_entry)) or (not R.call(_fn362, v_entry, ".lua"))) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "invalid Lua entry ", v_entry)) end
            end
            if R.call(P["is_err"], R.call(P["read_file"], R.bin("+", R.bin("+", v_dir, "/"), v_entry))) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "missing Lua dependency entry ", v_dir), "/"), v_entry)) end
            end
            local v_queue = R.list(v_entry)
            local v_seen = R.list(v_entry)
            local v_sources = R.map("",{})
            local v_names = R.map("",{})
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_queue)) do
                local v_file = R.get(v_queue, v_i)
                local v_res = R.call(P["read_file"], R.bin("+", R.bin("+", v_dir, "/"), v_file))
                if R.call(P["is_err"], v_res) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "missing Lua dependency file ", v_dir), "/"), v_file)) end
                end
                local v_src = R.call(P["unwrap"], v_res)
                if R.call(_fn342, v_src, "#!") then
                    v_src = R.bin("+", "--", v_src)
                end
                R.set(v_sources, v_file, v_src)
                for _item in R.iter(R.call(_fn380, v_src)) do
                    local v_req = _item
                    if (not R.call(P["has_key"], v_names, v_req)) then
                        local v_target = R.call(_fn381, v_dir, v_req)
                        if R.bin("==", v_target, "") then
                            do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_dir, "/"), v_file), ": require \""), v_req), "\": module not found")) end
                        end
                        R.set(v_names, v_req, v_target)
                        if (not R.call(_fn343, v_seen, v_target)) then
                            do local unused = R.call(P["push_back"], v_seen, v_target) end
                            do local unused = R.call(P["push_back"], v_queue, v_target) end
                        end
                    end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            local v_var = R.call(_fn375, v_ctx, "dep")
            do local unused = R.call(_fn377, v_ctx, v_alias, v_var) end
            do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "local ", v_var), " = {__module=true}")) end
            do local unused = R.call(_fn376, v_ctx, "do") end
            do local unused = R.call(_fn376, v_ctx, "    local sources = {}") end
            for _item in R.iter(v_seen) do
                local v_file = _item
                do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", R.bin("+", "    sources[", R.call(_fn378, v_file)), "] = "), R.call(_fn378, R.get(v_sources, v_file)))) end
            end
            do local unused = R.call(_fn376, v_ctx, "    local names = {}") end
            for _item in R.iter(R.call(P["keys"], v_names)) do
                local v_name = _item
                do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", R.bin("+", "    names[", R.call(_fn378, v_name)), "] = "), R.call(_fn378, R.get(v_names, v_name)))) end
            end
            do local unused = R.call(_fn376, v_ctx, "    local cache, loaded = {}, {}") end
            do local unused = R.call(_fn376, v_ctx, "    local function compile(source, name, env)") end
            do local unused = R.call(_fn376, v_ctx, "        local loader = loadstring or load") end
            do local unused = R.call(_fn376, v_ctx, "        if setfenv then") end
            do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "            local fn = assert(loader(source, '@", v_alias), "/' .. name))")) end
            do local unused = R.call(_fn376, v_ctx, "            setfenv(fn, env)") end
            do local unused = R.call(_fn376, v_ctx, "            return fn") end
            do local unused = R.call(_fn376, v_ctx, "        end") end
            do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "        return assert(loader(source, '@", v_alias), "/' .. name, 't', env))")) end
            do local unused = R.call(_fn376, v_ctx, "    end") end
            do local unused = R.call(_fn376, v_ctx, "    local env = setmetatable({}, {__index = _G})") end
            do local unused = R.call(_fn376, v_ctx, "    local function load_file(file)") end
            do local unused = R.call(_fn376, v_ctx, "        if loaded[file] then return cache[file] end") end
            do local unused = R.call(_fn376, v_ctx, "        local fn = compile(sources[file], file, env)") end
            do local unused = R.call(_fn376, v_ctx, "        local value = fn()") end
            do local unused = R.call(_fn376, v_ctx, "        loaded[file] = true") end
            do local unused = R.call(_fn376, v_ctx, "        cache[file] = value") end
            do local unused = R.call(_fn376, v_ctx, "        return value") end
            do local unused = R.call(_fn376, v_ctx, "    end") end
            do local unused = R.call(_fn376, v_ctx, "    env.require = function(name)") end
            do local unused = R.call(_fn376, v_ctx, "        local resolved = names[tostring(name)]") end
            do local unused = R.call(_fn376, v_ctx, "        assert(resolved, \"module '\" .. tostring(name) .. \"' not found\")") end
            do local unused = R.call(_fn376, v_ctx, "        return load_file(resolved)") end
            do local unused = R.call(_fn376, v_ctx, "    end") end
            do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "    local value = load_file(", R.call(_fn378, v_entry)), ")")) end
            do local unused = R.call(_fn376, v_ctx, "    assert(type(value) == 'table' or type(value) == 'function', 'Lua entry must return a table or function')") end
            do local unused = R.call(_fn376, v_ctx, "    if type(value) == 'function' then value = {default = value} end") end
            do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "    for k, v in pairs(value) do ", v_var), "[tostring(k)] = v end")) end
            do local unused = R.call(_fn376, v_ctx, "end") end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_install_lua_dep")
end)
    _mod9["proj_install_lua_dep"] = _fn382
_fn383 = R.fn("proj_c_has", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "sub"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_sub = R.patternArg(A,K,1, "sub")
            do return R.bin(">=", R.call(_fn347, v_s, v_sub), R.num("0")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_c_has")
end)
    _mod9["proj_c_has"] = _fn383
_fn384 = R.fn("proj_c_first_word", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_i = R.num("1")
            local v_out = R.list()
            while R.bin("<=", v_i, R.call(P["len"], v_s)) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if (((R.bin(">=", v_c, R.num("65")) and R.bin("<=", v_c, R.num("90"))) or (R.bin(">=", v_c, R.num("97")) and R.bin("<=", v_c, R.num("122")))) or R.bin("==", v_c, R.num("95"))) then
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, v_i)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                else
                    do break end
                end
            end
            do return R.call(P["join"], v_out, "") end
            do return R.None end
        end
    end
    error("no matching clause for proj_c_first_word")
end)
    _mod9["proj_c_first_word"] = _fn384
_fn385 = R.fn("proj_c_skip_line", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_w = R.call(_fn384, v_s)
            do return (((((((((((((((R.bin("==", v_w, "if") or R.bin("==", v_w, "for")) or R.bin("==", v_w, "while")) or R.bin("==", v_w, "switch")) or R.bin("==", v_w, "return")) or R.bin("==", v_w, "else")) or R.bin("==", v_w, "sizeof")) or R.bin("==", v_w, "typedef")) or R.bin("==", v_w, "struct")) or R.bin("==", v_w, "enum")) or R.bin("==", v_w, "union")) or R.bin("==", v_w, "static")) or R.call(_fn342, v_s, "#")) or R.call(_fn342, v_s, "//")) or R.call(_fn342, v_s, "/*")) or R.call(_fn342, v_s, "*")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_c_skip_line")
end)
    _mod9["proj_c_skip_line"] = _fn385
_fn386 = R.fn("proj_c_type", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"words"},false,false) then
            local v_words = R.patternArg(A,K,0, "words")
            local v_w = R.bin("+", R.bin("+", " ", v_words), " ")
            if (R.call(_fn383, v_w, " char ") and R.call(_fn383, v_w, "*")) then
                do return R.list("const char *", "string") end
            end
            if R.call(_fn383, v_w, " void ") then
                do return R.list("void", "void") end
            end
            if R.call(_fn383, v_w, " double ") then
                do return R.list("double", "number") end
            end
            if R.call(_fn383, v_w, " float ") then
                do return R.list("float", "number") end
            end
            if R.call(_fn383, v_w, " long long ") then
                do return R.list("long long", "integer") end
            end
            if R.call(_fn383, v_w, " unsigned long ") then
                do return R.list("unsigned long", "integer") end
            end
            if R.call(_fn383, v_w, " unsigned int ") then
                do return R.list("unsigned int", "integer") end
            end
            if R.call(_fn383, v_w, " unsigned ") then
                do return R.list("unsigned int", "integer") end
            end
            if R.call(_fn383, v_w, " long ") then
                do return R.list("long", "integer") end
            end
            if R.call(_fn383, v_w, " short ") then
                do return R.list("short", "integer") end
            end
            if R.call(_fn383, v_w, " size_t ") then
                do return R.list("size_t", "integer") end
            end
            if R.call(_fn383, v_w, " int ") then
                do return R.list("int", "integer") end
            end
            do return R.list() end
            do return R.None end
        end
    end
    error("no matching clause for proj_c_type")
end)
    _mod9["proj_c_type"] = _fn386
_fn387 = R.fn("proj_c_parse_param", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"param"},false,false) then
            local v_param = R.patternArg(A,K,0, "param")
            local v_p = R.call(_fn344, v_param)
            if (R.bin("==", v_p, "") or R.bin("==", v_p, "void")) then
                do return R.list() end
            end
            local v_t = R.call(_fn386, v_p)
            if R.bin("==", R.call(P["len"], v_t), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "unsupported C parameter type ", v_p)) end
            end
            do return v_t end
            do return R.None end
        end
    end
    error("no matching clause for proj_c_parse_param")
end)
    _mod9["proj_c_parse_param"] = _fn387
_fn388 = R.fn("proj_c_parse_line", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"line"},false,false) then
            local v_line = R.patternArg(A,K,0, "line")
            local v_s = R.call(_fn344, v_line)
            if (R.bin("==", R.call(P["len"], v_s), R.num("0")) or R.call(_fn385, v_s)) then
                do return R.list() end
            end
            local v_open_at = R.call(_fn346, v_s, R.num("40"), R.num("1"))
            if R.bin("<=", v_open_at, R.num("1")) then
                do return R.list() end
            end
            local v_e = R.bin("-", v_open_at, R.num("1"))
            while (R.bin(">=", v_e, R.num("1")) and (R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_e), R.num("32")) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_e), R.num("9")))) do
                v_e = R.bin("-", v_e, R.num("1"))
            end
            local v_start = v_e
            while R.bin(">=", v_start, R.num("1")) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_start)
                if ((((R.bin(">=", v_c, R.num("65")) and R.bin("<=", v_c, R.num("90"))) or (R.bin(">=", v_c, R.num("97")) and R.bin("<=", v_c, R.num("122")))) or (R.bin(">=", v_c, R.num("48")) and R.bin("<=", v_c, R.num("57")))) or R.bin("==", v_c, R.num("95"))) then
                    v_start = R.bin("-", v_start, R.num("1"))
                else
                    do break end
                end
            end
            local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_start, R.num("1")), v_e)
            if R.bin("==", v_name, "") then
                do return R.list() end
            end
            local v_close_at = R.call(_fn346, v_s, R.num("41"), R.bin("+", v_open_at, R.num("1")))
            if R.bin("<", v_close_at, R.num("0")) then
                do return R.list() end
            end
            local v_after = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_close_at, R.num("1")), R.call(P["len"], v_s)))
            if ((R.bin("!=", v_after, "") and (not R.call(_fn342, v_after, "{"))) and (not R.call(_fn342, v_after, ";"))) then
                do return R.list() end
            end
            local v_ret = R.call(_fn386, R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), v_start)))
            if R.bin("==", R.call(P["len"], v_ret), R.num("0")) then
                do return R.list() end
            end
            local v_params = R.list()
            local v_ptext = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", v_open_at, R.num("1")), R.bin("-", v_close_at, R.num("1"))))
            if (R.bin("!=", v_ptext, "") and R.bin("!=", v_ptext, "void")) then
                local v_pstart = R.num("1")
                local v_i = R.num("1")
                while R.bin("<=", v_i, R.call(P["len"], v_ptext)) do
                    if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_ptext, v_i), R.num("44")) then
                        local v_part = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_ptext, v_pstart, R.bin("-", v_i, R.num("1"))))
                        if R.bin("!=", v_part, "") then
                            do local unused = R.call(P["push_back"], v_params, R.call(_fn387, v_part)) end
                        end
                        v_pstart = R.bin("+", v_i, R.num("1"))
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                local v_part = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_ptext, v_pstart, R.call(P["len"], v_ptext)))
                if R.bin("!=", v_part, "") then
                    do local unused = R.call(P["push_back"], v_params, R.call(_fn387, v_part)) end
                end
            end
            do return R.list(v_name, R.get(v_ret, R.num("0")), R.get(v_ret, R.num("1")), v_params) end
            do return R.None end
        end
    end
    error("no matching clause for proj_c_parse_line")
end)
    _mod9["proj_c_parse_line"] = _fn388
_fn389 = R.fn("proj_c_functions", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_functions = R.list()
            local v_seen = R.list()
            for _item in R.iter(R.call(_fn345, v_src)) do
                local v_line = _item
                local v_parsed = R.call(_fn388, v_line)
                if (R.bin(">", R.call(P["len"], v_parsed), R.num("0")) and (not R.call(_fn343, v_seen, R.get(v_parsed, R.num("0"))))) then
                    do local unused = R.call(P["push_back"], v_seen, R.get(v_parsed, R.num("0"))) end
                    do local unused = R.call(P["push_back"], v_functions, v_parsed) end
                end
            end
            do return v_functions end
            do return R.None end
        end
    end
    error("no matching clause for proj_c_functions")
end)
    _mod9["proj_c_functions"] = _fn389
_fn390 = R.fn("proj_install_c_dep", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"alias", "dir", "entry", "cdef_extra", "ctx"},false,false) then
            local v_alias = R.patternArg(A,K,0, "alias")
            local v_dir = R.patternArg(A,K,1, "dir")
            local v_entry = R.patternArg(A,K,2, "entry")
            local v_cdef_extra = R.patternArg(A,K,3, "cdef_extra")
            local v_ctx = R.patternArg(A,K,4, "ctx")
            if ((((R.bin("==", v_entry, "") or R.bin("<", R.call(P["len"], v_entry), R.num("3"))) or R.bin("!=", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_entry, R.bin("-", R.call(P["len"], v_entry), R.num("1")), R.call(P["len"], v_entry)), ".c")) or R.bin(">=", R.call(_fn347, v_entry, ".."), R.num("0"))) or R.call(_fn342, v_entry, "/")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "invalid C entry ", v_entry)) end
            end
            local v_path = R.bin("+", R.bin("+", v_dir, "/"), v_entry)
            local v_res = R.call(P["read_file"], v_path)
            if R.call(P["is_err"], v_res) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "missing C dependency entry ", v_path)) end
            end
            local v_src = R.call(P["unwrap"], v_res)
            local v_functions = R.call(_fn389, v_src)
            if R.bin("==", R.call(P["len"], v_functions), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "no C functions found in ", v_path)) end
            end
            local v_cache_dir = R.bin("+", R.bin("+", R.call(_fn404), "/c/"), R.call(R["sha256"], v_src))
            do local unused = R.call(R["make_dir"], v_cache_dir) end
            local v_libpath = R.bin("+", v_cache_dir, "/lib.so")
            if (not R.call(R["path_exists"], v_libpath)) then
                local v_cc = R.call(_fn403, "CC")
                if R.bin("==", v_cc, "") then
                    v_cc = "cc"
                end
                local v_cmd = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_cc, " -shared -fPIC -O2 -o "), R.call(R["shell_quote"], v_libpath)), " "), R.call(R["shell_quote"], v_path)), " -lm")
                local v_cc_res = R.call(R["run_command"], v_cmd)
                if R.bin("!=", R.get(v_cc_res, R.num("0")), R.num("0")) then
                    do local unused = R.call(R["remove_tree"], v_cache_dir) end
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "compile C dependency ", v_alias), ": "), R.call(_fn344, R.get(v_cc_res, R.num("1"))))) end
                end
            end
            local v_cdef_lines = R.list()
            for _item in R.iter(v_functions) do
                local v_fn = _item
                local v_ptypes = R.list()
                for _item in R.iter(R.get(v_fn, R.num("3"))) do
                    local v_p = _item
                    do local unused = R.call(P["push_back"], v_ptypes, R.get(v_p, R.num("0"))) end
                end
                if R.bin("==", R.call(P["len"], v_ptypes), R.num("0")) then
                    do local unused = R.call(P["push_back"], v_ptypes, "void") end
                end
                do local unused = R.call(P["push_back"], v_cdef_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.get(v_fn, R.num("1")), " "), R.get(v_fn, R.num("0"))), "("), R.call(P["join"], v_ptypes, ", ")), ");")) end
            end
            if R.bin("!=", v_cdef_extra, "") then
                v_cdef_lines = R.list(v_cdef_extra)
            end
            local v_cdef_text = R.call(P["join"], v_cdef_lines, "\n")
            local v_var = R.call(_fn375, v_ctx, "dep")
            do local unused = R.call(_fn377, v_ctx, v_alias, v_var) end
            do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "local ", v_var), " = {__module=true}")) end
            do local unused = R.call(_fn376, v_ctx, "do") end
            do local unused = R.call(_fn376, v_ctx, "    local ok, ffi = pcall(require, 'ffi')") end
            do local unused = R.call(_fn376, v_ctx, "    assert(ok, 'C dependency requires LuaJIT FFI')") end
            do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "    ffi.cdef(", R.call(_fn378, v_cdef_text)), ")")) end
            do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "    local lib = ffi.load(", R.call(_fn378, v_libpath)), ")")) end
            do local unused = R.call(_fn376, v_ctx, "    local function wrap(name)") end
            do local unused = R.call(_fn376, v_ctx, "        return function(...) return R.cvalue(lib[name](R.cargs(...))) end") end
            do local unused = R.call(_fn376, v_ctx, "    end") end
            for _item in R.iter(v_functions) do
                local v_fn = _item
                do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "    ", v_var), "[\""), R.get(v_fn, R.num("0"))), "\"] = wrap(\""), R.get(v_fn, R.num("0"))), "\")")) end
            end
            do local unused = R.call(_fn376, v_ctx, "end") end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_install_c_dep")
end)
    _mod9["proj_install_c_dep"] = _fn390
_fn391 = R.fn("project_load_packages", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "manifest", "ctx"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_manifest = R.patternArg(A,K,1, "manifest")
            local v_ctx = R.patternArg(A,K,2, "ctx")
            local v_local_dirs = R.call(_fn374, v_root, v_manifest)
            local v_lock_res = R.call(P["read_file"], R.bin("+", v_root, "/simp.lock"))
            local v_lock_text = ""
            if (not R.call(P["is_err"], v_lock_res)) then
                v_lock_text = R.call(P["unwrap"], v_lock_res)
            end
            local v_pkg_units = R.list()
            for _item in R.iter(R.get(v_manifest, R.num("1"))) do
                local v_dep = _item
                local v_alias = R.get(v_dep, R.num("0"))
                local v_repo = R.get(v_dep, R.num("1"))
                local v_version = R.get(v_dep, R.num("2"))
                local v_kind = R.get(v_dep, R.num("3"))
                local v_entry = R.get(v_dep, R.num("4"))
                local v_cdef_decl = ""
                if R.bin(">", R.call(P["len"], v_dep), R.num("5")) then
                    v_cdef_decl = R.get(v_dep, R.num("5"))
                end
                local v_dir = R.call(_fn372, v_local_dirs, v_repo)
                if R.bin("==", v_dir, "") then
                    local v_expected = R.call(_fn414, v_lock_text, v_repo, v_version)
                    local v_fetched = R.call(_fn413, v_repo, v_version, v_expected)
                    v_dir = R.get(v_fetched, R.num("0"))
                end
                if R.bin("==", v_kind, "lua") then
                    do local unused = R.call(_fn382, v_alias, v_dir, v_entry, v_ctx) end
                elseif R.bin("==", v_kind, "c") then
                    do local unused = R.call(_fn390, v_alias, v_dir, v_entry, v_cdef_decl, v_ctx) end
                else
                    local v_lib_res = R.call(P["read_file"], R.bin("+", v_dir, "/src/lib.simp"))
                    if R.call(P["is_err"], v_lib_res) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "missing package source ", v_dir), "/src/lib.simp")) end
                    end
                    do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("14")), v_alias) end
                    do local unused = R.call(P["push_back"], v_pkg_units, R.list(v_alias, R.bin("+", v_dir, "/src"), R.call(P["unwrap"], v_lib_res))) end
                end
            end
            for _item in R.iter(R.get(v_manifest, R.num("6"))) do
                local v_ext = _item
                local v_alias = R.get(v_ext, R.num("0"))
                local v_host = R.get(v_ext, R.num("1"))
                local v_var = R.call(_fn375, v_ctx, "dep")
                do local unused = R.call(_fn377, v_ctx, v_alias, v_var) end
                do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "local ", v_var), " = {__module=true}")) end
                do local unused = R.call(_fn376, v_ctx, "do") end
                do local unused = R.call(_fn376, v_ctx, "    local x = _G") end
                local v_parts = R.list()
                local v_start = R.num("1")
                local v_i = R.num("1")
                while R.bin("<=", v_i, R.call(P["len"], v_host)) do
                    if R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_host, v_i), R.num("46")) then
                        do local unused = R.call(P["push_back"], v_parts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_host, v_start, R.bin("-", v_i, R.num("1")))) end
                        v_start = R.bin("+", v_i, R.num("1"))
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do local unused = R.call(P["push_back"], v_parts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_host, v_start, R.call(P["len"], v_host))) end
                for _item in R.iter(v_parts) do
                    local v_part = _item
                    do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "    x = x[", R.call(_fn378, v_part)), "]")) end
                end
                do local unused = R.call(_fn376, v_ctx, R.bin("+", R.bin("+", "    for k, v in pairs(x) do ", v_var), "[tostring(k)] = v end")) end
                do local unused = R.call(_fn376, v_ctx, "end") end
            end
            for _item in R.iter(v_pkg_units) do
                local v_pkg = _item
                local v_stmts = R.call(_fn373, R.get(v_pkg, R.num("2")), R.get(v_pkg, R.num("1")), v_ctx)
                do local unused = R.call(P["push_back"], R.get(v_ctx, R.num("3")), R.list(R.get(v_pkg, R.num("0")), v_stmts, R.get(v_pkg, R.num("2")))) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for project_load_packages")
end)
    _mod9["project_load_packages"] = _fn391
_fn392 = R.fn("proj_hex32", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"n"},false,false) then
            local v_n = R.patternArg(A,K,0, "n")
            local v_out = ""
            local v_i = R.num("0")
            while R.bin("<", v_i, R.num("8")) do
                local v_d = R.bin("%", v_n, R.num("16"))
                v_out = R.bin("+", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, "0123456789abcdef", R.bin("+", v_d, R.num("1")), R.bin("+", v_d, R.num("1"))), v_out)
                v_n = R.bin("/", R.bin("-", v_n, v_d), R.num("16"))
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for proj_hex32")
end)
    _mod9["proj_hex32"] = _fn392
_fn393 = R.fn("proj_hash_text", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_h = R.num("5381")
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                v_h = R.bin("%", R.bin("+", R.bin("*", v_h, R.num("33")), R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)), R.num("2147483648"))
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.call(_fn392, v_h) end
            do return R.None end
        end
    end
    error("no matching clause for proj_hash_text")
end)
    _mod9["proj_hash_text"] = _fn393
_fn394 = R.fn("proj_sorted_strings", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_rest = R.list()
            for _item in R.iter(v_items) do
                local v_item = _item
                do local unused = R.call(P["push_back"], v_rest, v_item) end
            end
            local v_out = R.list()
            while R.bin(">", R.call(P["len"], v_rest), R.num("0")) do
                local v_min_i = R.num("0")
                local v_i = R.num("1")
                while R.bin("<", v_i, R.call(P["len"], v_rest)) do
                    if R.bin("<", R.get(v_rest, v_i), R.get(v_rest, v_min_i)) then
                        v_min_i = v_i
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do local unused = R.call(P["push_back"], v_out, R.get(v_rest, v_min_i)) end
                do local unused = R.call(P["remove"], v_rest, v_min_i) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for proj_sorted_strings")
end)
    _mod9["proj_sorted_strings"] = _fn394
_fn395 = R.fn("proj_hash_ignored", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return ((((R.bin("==", v_name, ".git") or R.bin("==", v_name, "simp.lock")) or R.bin("==", v_name, "vendor")) or R.bin("==", v_name, "dist")) or R.bin("==", v_name, "target")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_hash_ignored")
end)
    _mod9["proj_hash_ignored"] = _fn395
_fn396 = R.fn("proj_is_ignored", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return ((R.call(_fn395, v_name) or R.bin("==", v_name, ".simp")) or R.call(_fn342, v_name, ".simp-")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_is_ignored")
end)
    _mod9["proj_is_ignored"] = _fn396
_fn397 = R.fn("proj_tree_hash", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"dir"},false,false) then
            local v_dir = R.patternArg(A,K,0, "dir")
            local v_parts = R.list()
            do local unused = R.call(_fn398, v_dir, "", v_parts) end
            do return R.call(R["sha256"], R.call(P["join"], v_parts, "")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_tree_hash")
end)
    _mod9["proj_tree_hash"] = _fn397
_fn398 = R.fn("proj_tree_hash_walk", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"dir", "base", "out"},false,false) then
            local v_dir = R.patternArg(A,K,0, "dir")
            local v_base = R.patternArg(A,K,1, "base")
            local v_out = R.patternArg(A,K,2, "out")
            for _item in R.iter(R.call(_fn394, R.call(R["list_dir"], v_dir))) do
                local v_name = _item
                if (not R.call(_fn395, v_name)) then
                    local v_path = R.bin("+", R.bin("+", v_dir, "/"), v_name)
                    local v_rel = v_name
                    if R.bin("!=", v_base, "") then
                        v_rel = R.bin("+", R.bin("+", v_base, "/"), v_name)
                    end
                    local v_res = R.call(P["read_file"], v_path)
                    if R.call(P["is_err"], v_res) then
                        do local unused = R.call(_fn398, v_path, v_rel, v_out) end
                    else
                        do local unused = R.call(P["push_back"], v_out, R.bin("+", R.bin("+", v_rel, R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("0"))), R.call(R["sha256"], R.call(P["unwrap"], v_res), true))) end
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_tree_hash_walk")
end)
    _mod9["proj_tree_hash_walk"] = _fn398
_fn399 = R.fn("proj_collect_file_hashes", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"dir", "base", "out"},false,false) then
            local v_dir = R.patternArg(A,K,0, "dir")
            local v_base = R.patternArg(A,K,1, "base")
            local v_out = R.patternArg(A,K,2, "out")
            for _item in R.iter(R.call(_fn394, R.call(R["list_dir"], v_dir))) do
                local v_name = _item
                if (not R.call(_fn396, v_name)) then
                    local v_path = R.bin("+", R.bin("+", v_dir, "/"), v_name)
                    local v_rel = v_name
                    if R.bin("!=", v_base, "") then
                        v_rel = R.bin("+", R.bin("+", v_base, "/"), v_name)
                    end
                    local v_res = R.call(P["read_file"], v_path)
                    if R.call(P["is_err"], v_res) then
                        do local unused = R.call(_fn399, v_path, v_rel, v_out) end
                    else
                        do local unused = R.call(P["push_back"], v_out, R.list(v_rel, R.call(R["sha256"], R.call(P["unwrap"], v_res)))) end
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_collect_file_hashes")
end)
    _mod9["proj_collect_file_hashes"] = _fn399
_fn400 = R.fn("proj_copy_tree", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "dst"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_dst = R.patternArg(A,K,1, "dst")
            do local unused = R.call(R["make_dir"], v_dst) end
            for _item in R.iter(R.call(R["list_dir"], v_src)) do
                local v_name = _item
                if (not R.call(_fn396, v_name)) then
                    local v_sp = R.bin("+", R.bin("+", v_src, "/"), v_name)
                    local v_dp = R.bin("+", R.bin("+", v_dst, "/"), v_name)
                    local v_res = R.call(P["read_file"], v_sp)
                    if R.call(P["is_err"], v_res) then
                        do local unused = R.call(_fn400, v_sp, v_dp) end
                    else
                        do local unused = R.call(P["unwrap"], R.call(P["write_file"], v_dp, R.call(P["unwrap"], v_res))) end
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_copy_tree")
end)
    _mod9["proj_copy_tree"] = _fn400
_fn401 = R.fn("proj_pair_find", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"pairs", "key"},false,false) then
            local v_pairs = R.patternArg(A,K,0, "pairs")
            local v_key = R.patternArg(A,K,1, "key")
            for _item in R.iter(v_pairs) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_key) then
                    do return R.get(v_pair, R.num("1")) end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for proj_pair_find")
end)
    _mod9["proj_pair_find"] = _fn401
_fn402 = R.fn("proj_hash_find", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"hashes", "repo", "version"},false,false) then
            local v_hashes = R.patternArg(A,K,0, "hashes")
            local v_repo = R.patternArg(A,K,1, "repo")
            local v_version = R.patternArg(A,K,2, "version")
            for _item in R.iter(v_hashes) do
                local v_entry = _item
                if R.bin("==", R.get(v_entry, R.num("0")), v_repo) then
                    for _item in R.iter(R.get(v_entry, R.num("1"))) do
                        local v_pair = _item
                        if R.bin("==", R.get(v_pair, R.num("0")), v_version) then
                            do return R.get(v_pair, R.num("1")) end
                        end
                    end
                end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for proj_hash_find")
end)
    _mod9["proj_hash_find"] = _fn402
_fn403 = R.fn("proj_env_value", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            local v_res = R.call(P["env"], v_name)
            if R.call(P["is_some"], v_res) then
                do return R.call(P["unwrap"], v_res) end
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for proj_env_value")
end)
    _mod9["proj_env_value"] = _fn403
_fn404 = R.fn("proj_cache_root", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_c = R.call(_fn403, "SIMP_CACHE")
            if R.bin("==", v_c, "") then
                local v_home = R.call(_fn403, "HOME")
                if R.bin("!=", v_home, "") then
                    v_c = R.bin("+", v_home, "/.cache/simp/mod")
                else
                    v_c = ".simp-cache/mod"
                end
            end
            if (not R.call(_fn342, v_c, "/")) then
                v_c = R.bin("+", R.bin("+", R.call(R["cwd"]), "/"), v_c)
            end
            do return v_c end
            do return R.None end
        end
    end
    error("no matching clause for proj_cache_root")
end)
    _mod9["proj_cache_root"] = _fn404
_fn405 = R.fn("proj_repo_url", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"repo"},false,false) then
            local v_repo = R.patternArg(A,K,0, "repo")
            if R.call(_fn342, v_repo, "github.com/") then
                do return R.bin("+", "https://", v_repo) end
            end
            if (R.call(_fn342, v_repo, "https://") or R.call(_fn342, v_repo, "file:///")) then
                do return v_repo end
            end
            do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "unsupported module URL ", v_repo)) end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for proj_repo_url")
end)
    _mod9["proj_repo_url"] = _fn405
_fn406 = R.fn("proj_ver_ident_ok", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            if R.bin("==", R.call(P["len"], v_s), R.num("0")) then
                do return false end
            end
            for _item in R.iter(R.call(_fn407, v_s)) do
                local v_part = _item
                if R.bin("==", R.call(P["len"], v_part), R.num("0")) then
                    do return false end
                end
                local v_i = R.num("1")
                while R.bin("<=", v_i, R.call(P["len"], v_part)) do
                    local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_part, v_i)
                    if (not ((R.call(_fn354, v_c) or R.call(_fn355, v_c)) or R.bin("==", v_c, R.num("45")))) then
                        do return false end
                    end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for proj_ver_ident_ok")
end)
    _mod9["proj_ver_ident_ok"] = _fn406
_fn407 = R.fn("proj_split_by_dot", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_out = R.list()
            local v_start = R.num("1")
            local v_i = R.num("1")
            while R.bin("<=", v_i, R.bin("+", R.call(P["len"], v_s), R.num("1"))) do
                if (R.bin(">", v_i, R.call(P["len"], v_s)) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i), R.num("46"))) then
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_start, R.bin("-", v_i, R.num("1")))) end
                    v_start = R.bin("+", v_i, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for proj_split_by_dot")
end)
    _mod9["proj_split_by_dot"] = _fn407
_fn408 = R.fn("proj_ver_num_ok", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"part"},false,false) then
            local v_part = R.patternArg(A,K,0, "part")
            if R.bin("==", R.call(P["len"], v_part), R.num("0")) then
                do return false end
            end
            if (R.bin(">", R.call(P["len"], v_part), R.num("1")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_part, R.num("1")), R.num("48"))) then
                do return false end
            end
            local v_i = R.num("1")
            while R.bin("<=", v_i, R.call(P["len"], v_part)) do
                if (not R.call(_fn355, R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_part, v_i))) then
                    do return false end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for proj_ver_num_ok")
end)
    _mod9["proj_ver_num_ok"] = _fn408
_fn409 = R.fn("proj_valid_version", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"version"},false,false) then
            local v_version = R.patternArg(A,K,0, "version")
            if (R.bin("<", R.call(P["len"], v_version), R.num("6")) or R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_version, R.num("1")), R.num("118"))) then
                do return false end
            end
            local v_rest = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_version, R.num("2"), R.call(P["len"], v_version))
            local v_build = ""
            local v_plus = R.call(_fn346, v_rest, R.num("43"), R.num("1"))
            if R.bin(">", v_plus, R.num("0")) then
                v_build = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.bin("+", v_plus, R.num("1")), R.call(P["len"], v_rest))
                v_rest = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.num("1"), R.bin("-", v_plus, R.num("1")))
                if (not R.call(_fn406, v_build)) then
                    do return false end
                end
            end
            local v_pre = ""
            local v_dash = R.call(_fn346, v_rest, R.num("45"), R.num("1"))
            if R.bin(">", v_dash, R.num("0")) then
                v_pre = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.bin("+", v_dash, R.num("1")), R.call(P["len"], v_rest))
                v_rest = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.num("1"), R.bin("-", v_dash, R.num("1")))
                if (not R.call(_fn406, v_pre)) then
                    do return false end
                end
            end
            local v_parts = R.call(_fn407, v_rest)
            if R.bin("!=", R.call(P["len"], v_parts), R.num("3")) then
                do return false end
            end
            for _item in R.iter(v_parts) do
                local v_part = _item
                if (not R.call(_fn408, v_part)) then
                    do return false end
                end
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for proj_valid_version")
end)
    _mod9["proj_valid_version"] = _fn409
_fn410 = R.fn("proj_clean_ignored", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"dir"},false,false) then
            local v_dir = R.patternArg(A,K,0, "dir")
            for _item in R.iter(R.call(R["list_dir"], v_dir)) do
                local v_name = _item
                local v_path = R.bin("+", R.bin("+", v_dir, "/"), v_name)
                if R.call(_fn395, v_name) then
                    do local unused = R.call(R["remove_tree"], v_path) end
                else
                    local v_res = R.call(P["read_file"], v_path)
                    if R.call(P["is_err"], v_res) then
                        do local unused = R.call(_fn410, v_path) end
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_clean_ignored")
end)
    _mod9["proj_clean_ignored"] = _fn410
_fn411 = R.fn("proj_run", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"cmd", "what"},false,false) then
            local v_cmd = R.patternArg(A,K,0, "cmd")
            local v_what = R.patternArg(A,K,1, "what")
            local v_res = R.call(R["run_command"], v_cmd)
            if R.bin("!=", R.get(v_res, R.num("0")), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", v_what, ": "), R.call(_fn344, R.get(v_res, R.num("1"))))) end
            end
            do return R.call(_fn344, R.get(v_res, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for proj_run")
end)
    _mod9["proj_run"] = _fn411
_fn412 = R.fn("proj_check_cached_module", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"entry", "src", "expected"},false,false) then
            local v_entry = R.patternArg(A,K,0, "entry")
            local v_src = R.patternArg(A,K,1, "src")
            local v_expected = R.patternArg(A,K,2, "expected")
            local v_stamp_res = R.call(P["read_file"], R.bin("+", v_entry, "/sha256"))
            if R.call(P["is_err"], v_stamp_res) then
                do local unused = R.call(R.field(_mod1, "fail"), "corrupt module cache: missing hash") end
            end
            local v_stored = R.call(_fn344, R.call(P["unwrap"], v_stamp_res))
            local v_actual = R.call(_fn397, v_src)
            if R.bin("!=", v_stored, v_actual) then
                do local unused = R.call(R.field(_mod1, "fail"), "corrupt module cache: hash mismatch") end
            end
            if (R.bin("!=", v_expected, "") and R.bin("!=", v_expected, v_actual)) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "module hash mismatch: expected ", v_expected), ", got "), v_actual)) end
            end
            do return R.list(v_src, v_actual) end
            do return R.None end
        end
    end
    error("no matching clause for proj_check_cached_module")
end)
    _mod9["proj_check_cached_module"] = _fn412
_fn413 = R.fn("proj_fetch_module", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"repo", "version", "expected"},false,false) then
            local v_repo = R.patternArg(A,K,0, "repo")
            local v_version = R.patternArg(A,K,1, "version")
            local v_expected = R.patternArg(A,K,2, "expected")
            if (not R.call(_fn409, v_version)) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "invalid module version ", v_version)) end
            end
            local v_url = R.call(_fn405, v_repo)
            local v_key = R.call(R["sha256"], R.bin("+", R.bin("+", v_url, R.dot(R.field(R["Lua"], "string"), "char", v_char, R.num("0"))), v_version))
            local v_cache = R.call(_fn404)
            do local unused = R.call(R["make_dir"], v_cache) end
            local v_entry = R.bin("+", R.bin("+", v_cache, "/"), v_key)
            local v_src = R.bin("+", v_entry, "/src")
            if R.call(R["path_exists"], v_entry) then
                do return R.call(_fn412, v_entry, v_src, v_expected) end
            end
            local v_tmp = R.bin("+", R.bin("+", v_cache, "/.fetch-"), v_key)
            if R.call(R["path_exists"], v_tmp) then
                do local unused = R.call(R["remove_tree"], v_tmp) end
            end
            do local unused = R.call(R["make_dir"], v_tmp) end
            local v_dst = R.bin("+", v_tmp, "/src")
            local v_cmd = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "git -c core.hooksPath=/dev/null clone --quiet --depth 1 --branch ", R.call(R["shell_quote"], v_version)), " --single-branch "), R.call(R["shell_quote"], v_url)), " "), R.call(R["shell_quote"], v_dst))
            local v_res = R.call(R["run_command"], v_cmd)
            if R.bin("!=", R.get(v_res, R.num("0")), R.num("0")) then
                do local unused = R.call(R["remove_tree"], v_tmp) end
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "fetch ", v_repo), "@"), v_version), ": "), R.call(_fn344, R.get(v_res, R.num("1"))))) end
            end
            do local unused = R.call(_fn410, v_dst) end
            if R.call(R["path_exists"], R.bin("+", v_dst, "/.git")) then
                do local unused = R.call(R["remove_tree"], R.bin("+", v_dst, "/.git")) end
            end
            local v_h = R.call(_fn397, v_dst)
            if (R.bin("!=", v_expected, "") and R.bin("!=", v_expected, v_h)) then
                do local unused = R.call(R["remove_tree"], v_tmp) end
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "module hash mismatch: expected ", v_expected), ", got "), v_h)) end
            end
            do local unused = R.call(P["unwrap"], R.call(P["write_file"], R.bin("+", v_tmp, "/sha256"), v_h)) end
            local v_mv = R.call(R["run_command"], R.bin("+", R.bin("+", R.bin("+", "mv ", R.call(R["shell_quote"], v_tmp)), " "), R.call(R["shell_quote"], v_entry)))
            if R.bin("!=", R.get(v_mv, R.num("0")), R.num("0")) then
                do local unused = R.call(R["remove_tree"], v_tmp) end
                if R.call(R["path_exists"], v_entry) then
                    do return R.call(_fn412, v_entry, v_src, v_expected) end
                end
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "cannot install module cache ", v_repo), "@"), v_version), ": "), R.call(_fn344, R.get(v_mv, R.num("1"))))) end
            end
            do return R.list(v_src, v_h) end
            do return R.None end
        end
    end
    error("no matching clause for proj_fetch_module")
end)
    _mod9["proj_fetch_module"] = _fn413
_fn414 = R.fn("proj_lock_get_hash", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"lock", "repo", "version"},false,false) then
            local v_lock = R.patternArg(A,K,0, "lock")
            local v_repo = R.patternArg(A,K,1, "repo")
            local v_version = R.patternArg(A,K,2, "version")
            if R.bin("==", v_lock, "") then
                do return "" end
            end
            local v_needle = R.bin("+", R.bin("+", "\"", v_repo), "\": {")
            local v_p = R.call(_fn347, v_lock, v_needle)
            if R.bin("<", v_p, R.num("0")) then
                do return "" end
            end
            local v_tail = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_lock, R.bin("+", v_p, R.call(P["len"], v_needle)), R.call(P["len"], v_lock))
            local v_vneedle = R.bin("+", R.bin("+", "\"", v_version), "\": \"")
            local v_q = R.call(_fn347, v_tail, v_vneedle)
            if R.bin("<", v_q, R.num("0")) then
                do return "" end
            end
            local v_start = R.bin("+", v_q, R.call(P["len"], v_vneedle))
            local v_end_at = R.call(_fn346, v_tail, R.num("34"), v_start)
            if R.bin("<", v_end_at, R.num("0")) then
                do return "" end
            end
            do return R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_tail, v_start, R.bin("-", v_end_at, R.num("1"))) end
            do return R.None end
        end
    end
    error("no matching clause for proj_lock_get_hash")
end)
    _mod9["proj_lock_get_hash"] = _fn414
_fn415 = R.fn("proj_cmp_num_text", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"a", "b"},false,false) then
            local v_a = R.patternArg(A,K,0, "a")
            local v_b = R.patternArg(A,K,1, "b")
            local v_i = R.num("1")
            while (R.bin("<", v_i, R.call(P["len"], v_a)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_a, v_i), R.num("48"))) do
                v_i = R.bin("+", v_i, R.num("1"))
            end
            local v_aa = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_a, v_i, R.call(P["len"], v_a))
            local v_j = R.num("1")
            while (R.bin("<", v_j, R.call(P["len"], v_b)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_b, v_j), R.num("48"))) do
                v_j = R.bin("+", v_j, R.num("1"))
            end
            local v_bb = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_b, v_j, R.call(P["len"], v_b))
            if R.bin("!=", R.call(P["len"], v_aa), R.call(P["len"], v_bb)) then
                if R.bin(">", R.call(P["len"], v_aa), R.call(P["len"], v_bb)) then
                    do return R.num("1") end
                end
                do return R.neg(R.num("1")) end
            end
            if R.bin("==", v_aa, v_bb) then
                do return R.num("0") end
            end
            if R.bin(">", v_aa, v_bb) then
                do return R.num("1") end
            end
            do return R.neg(R.num("1")) end
            do return R.None end
        end
    end
    error("no matching clause for proj_cmp_num_text")
end)
    _mod9["proj_cmp_num_text"] = _fn415
_fn416 = R.fn("proj_version_gt", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"a", "b"},false,false) then
            local v_a = R.patternArg(A,K,0, "a")
            local v_b = R.patternArg(A,K,1, "b")
            if R.bin("==", v_b, "") then
                do return true end
            end
            if R.bin("==", v_a, v_b) then
                do return false end
            end
            local v_sa = v_a
            if (R.bin(">", R.call(P["len"], v_sa), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_sa, R.num("1")), R.num("118"))) then
                v_sa = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_sa, R.num("2"), R.call(P["len"], v_sa))
            end
            local v_sb = v_b
            if (R.bin(">", R.call(P["len"], v_sb), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_sb, R.num("1")), R.num("118"))) then
                v_sb = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_sb, R.num("2"), R.call(P["len"], v_sb))
            end
            local v_pa = R.call(_fn417, v_sa)
            local v_pb = R.call(_fn417, v_sb)
            local v_i = R.num("0")
            while (R.bin("<", v_i, R.call(P["len"], v_pa)) or R.bin("<", v_i, R.call(P["len"], v_pb))) do
                local v_xa = "0"
                local v_xb = "0"
                if R.bin("<", v_i, R.call(P["len"], v_pa)) then
                    v_xa = R.get(v_pa, v_i)
                end
                if R.bin("<", v_i, R.call(P["len"], v_pb)) then
                    v_xb = R.get(v_pb, v_i)
                end
                local v_c = R.call(_fn415, v_xa, v_xb)
                if R.bin("!=", v_c, R.num("0")) then
                    do return R.bin(">", v_c, R.num("0")) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.bin(">", v_a, v_b) end
            do return R.None end
        end
    end
    error("no matching clause for proj_version_gt")
end)
    _mod9["proj_version_gt"] = _fn416
_fn417 = R.fn("pro_split_ver", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_out = R.list()
            local v_start = R.num("1")
            local v_i = R.num("1")
            while R.bin("<=", v_i, R.call(P["len"], v_s)) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if (R.bin("==", v_c, R.num("46")) or R.bin("==", v_c, R.num("45"))) then
                    do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_start, R.bin("-", v_i, R.num("1")))) end
                    v_start = R.bin("+", v_i, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin("<=", v_start, R.call(P["len"], v_s)) then
                do local unused = R.call(P["push_back"], v_out, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_start, R.call(P["len"], v_s))) end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for pro_split_ver")
end)
    _mod9["pro_split_ver"] = _fn417
_fn418 = R.fn("proj_record_hash", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"hashes", "repo", "version", "h"},false,false) then
            local v_hashes = R.patternArg(A,K,0, "hashes")
            local v_repo = R.patternArg(A,K,1, "repo")
            local v_version = R.patternArg(A,K,2, "version")
            local v_h = R.patternArg(A,K,3, "h")
            for _item in R.iter(v_hashes) do
                local v_entry = _item
                if R.bin("==", R.get(v_entry, R.num("0")), v_repo) then
                    for _item in R.iter(R.get(v_entry, R.num("1"))) do
                        local v_pair = _item
                        if R.bin("==", R.get(v_pair, R.num("0")), v_version) then
                            do return R.None end
                        end
                    end
                    do local unused = R.call(P["push_back"], R.get(v_entry, R.num("1")), R.list(v_version, v_h)) end
                    do return R.None end
                end
            end
            do local unused = R.call(P["push_back"], v_hashes, R.list(v_repo, R.list(R.list(v_version, v_h)))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_record_hash")
end)
    _mod9["proj_record_hash"] = _fn418
_fn419 = R.fn("proj_record_selected", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"selected", "repo", "version"},false,false) then
            local v_selected = R.patternArg(A,K,0, "selected")
            local v_repo = R.patternArg(A,K,1, "repo")
            local v_version = R.patternArg(A,K,2, "version")
            local v_old = R.call(_fn401, v_selected, v_repo)
            if R.bin("==", v_old, "") then
                do local unused = R.call(P["push_back"], v_selected, R.list(v_repo, v_version)) end
            elseif R.call(_fn416, v_version, v_old) then
                for _item in R.iter(v_selected) do
                    local v_pair = _item
                    if R.bin("==", R.get(v_pair, R.num("0")), v_repo) then
                        R.set(v_pair, R.num("1"), v_version)
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_record_selected")
end)
    _mod9["proj_record_selected"] = _fn419
_fn420 = R.fn("proj_record_dir", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"dirs", "repo", "dir"},false,false) then
            local v_dirs = R.patternArg(A,K,0, "dirs")
            local v_repo = R.patternArg(A,K,1, "repo")
            local v_dir = R.patternArg(A,K,2, "dir")
            for _item in R.iter(v_dirs) do
                local v_pair = _item
                if R.bin("==", R.get(v_pair, R.num("0")), v_repo) then
                    do return R.None end
                end
            end
            do local unused = R.call(P["push_back"], v_dirs, R.list(v_repo, v_dir)) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_record_dir")
end)
    _mod9["proj_record_dir"] = _fn420
_fn421 = R.fn("proj_collect_deps", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "manifest", "local_dirs", "selected", "hashes", "lock_text", "locked"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_manifest = R.patternArg(A,K,1, "manifest")
            local v_local_dirs = R.patternArg(A,K,2, "local_dirs")
            local v_selected = R.patternArg(A,K,3, "selected")
            local v_hashes = R.patternArg(A,K,4, "hashes")
            local v_lock_text = R.patternArg(A,K,5, "lock_text")
            local v_locked = R.patternArg(A,K,6, "locked")
            local v_pending = R.list()
            for _item in R.iter(R.get(v_manifest, R.num("1"))) do
                local v_dep = _item
                do local unused = R.call(P["push_back"], v_pending, v_dep) end
            end
            local v_seen = R.list()
            local v_dirs = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_pending)) do
                local v_dep = R.get(v_pending, v_i)
                local v_alias = R.get(v_dep, R.num("0"))
                local v_repo = R.get(v_dep, R.num("1"))
                local v_version = R.get(v_dep, R.num("2"))
                local v_kind = R.get(v_dep, R.num("3"))
                if R.bin("==", v_repo, "") then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "dependency ", v_alias), " has no git repository")) end
                end
                if R.bin("==", v_version, "") then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "dependency ", v_alias), " has no version")) end
                end
                local v_key = R.bin("+", R.bin("+", v_repo, "@"), v_version)
                if R.bin("==", R.call(_fn401, v_seen, v_key), "") then
                    do local unused = R.call(P["push_back"], v_seen, R.list(v_key, "1")) end
                    local v_expected = ""
                    if v_locked then
                        v_expected = R.call(_fn414, v_lock_text, v_repo, v_version)
                        if R.bin("==", v_expected, "") then
                            do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "simp.lock missing ", v_repo), "@"), v_version)) end
                        end
                    end
                    local v_dir = R.call(_fn372, v_local_dirs, v_repo)
                    local v_h = ""
                    if R.bin("!=", v_dir, "") then
                        v_h = R.call(_fn397, v_dir)
                        if (R.bin("!=", v_expected, "") and R.bin("!=", v_expected, v_h)) then
                            do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "module hash mismatch: expected ", v_expected), ", got "), v_h)) end
                        end
                    else
                        local v_fetched = R.call(_fn413, v_repo, v_version, v_expected)
                        v_dir = R.get(v_fetched, R.num("0"))
                        v_h = R.get(v_fetched, R.num("1"))
                    end
                    do local unused = R.call(_fn420, v_dirs, v_repo, v_dir) end
                    do local unused = R.call(_fn419, v_selected, v_repo, v_version) end
                    do local unused = R.call(_fn418, v_hashes, v_repo, v_version, v_h) end
                    local v_child_manifest = R.call(_fn366, v_dir)
                    if R.bin(">", R.call(P["len"], v_child_manifest), R.num("0")) then
                        for _item in R.iter(R.get(v_child_manifest, R.num("1"))) do
                            local v_child = _item
                            do local unused = R.call(P["push_back"], v_pending, v_child) end
                        end
                    end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.list(v_selected, v_hashes, v_dirs) end
            do return R.None end
        end
    end
    error("no matching clause for proj_collect_deps")
end)
    _mod9["proj_collect_deps"] = _fn421
_fn422 = R.fn("proj_build_lock", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "manifest", "selected", "hashes"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_manifest = R.patternArg(A,K,1, "manifest")
            local v_selected = R.patternArg(A,K,2, "selected")
            local v_hashes = R.patternArg(A,K,3, "hashes")
            local v_root_hash = R.call(R["sha256"], R.call(_fn369, v_root))
            local v_repos = R.list()
            for _item in R.iter(v_selected) do
                local v_pair = _item
                do local unused = R.call(P["push_back"], v_repos, R.get(v_pair, R.num("0"))) end
            end
            v_repos = R.call(_fn394, v_repos)
            local v_lines = R.list("{", "  \"format\": 1,", R.bin("+", R.bin("+", "  \"root\": \"", v_root_hash), "\","))
            if R.bin("==", R.call(P["len"], v_repos), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, "  \"selected\": {},") end
            else
                do local unused = R.call(P["push_back"], v_lines, "  \"selected\": {") end
                local v_i = R.num("0")
                while R.bin("<", v_i, R.call(P["len"], v_repos)) do
                    local v_repo = R.get(v_repos, v_i)
                    local v_comma = ","
                    if R.bin("==", v_i, R.bin("-", R.call(P["len"], v_repos), R.num("1"))) then
                        v_comma = ""
                    end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "    \"", v_repo), "\": \""), R.call(_fn401, v_selected, v_repo)), "\""), v_comma)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do local unused = R.call(P["push_back"], v_lines, "  },") end
            end
            local v_hash_repos = R.list()
            for _item in R.iter(v_hashes) do
                local v_entry = _item
                do local unused = R.call(P["push_back"], v_hash_repos, R.get(v_entry, R.num("0"))) end
            end
            v_hash_repos = R.call(_fn394, v_hash_repos)
            if R.bin("==", R.call(P["len"], v_hash_repos), R.num("0")) then
                do local unused = R.call(P["push_back"], v_lines, "  \"hashes\": {}") end
            else
                do local unused = R.call(P["push_back"], v_lines, "  \"hashes\": {") end
                local v_i = R.num("0")
                while R.bin("<", v_i, R.call(P["len"], v_hash_repos)) do
                    local v_repo = R.get(v_hash_repos, v_i)
                    local v_repo_comma = ","
                    if R.bin("==", v_i, R.bin("-", R.call(P["len"], v_hash_repos), R.num("1"))) then
                        v_repo_comma = ""
                    end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "    \"", v_repo), "\": {")) end
                    local v_versions = R.list()
                    for _item in R.iter(v_hashes) do
                        local v_entry = _item
                        if R.bin("==", R.get(v_entry, R.num("0")), v_repo) then
                            for _item in R.iter(R.get(v_entry, R.num("1"))) do
                                local v_pair = _item
                                do local unused = R.call(P["push_back"], v_versions, R.get(v_pair, R.num("0"))) end
                            end
                        end
                    end
                    v_versions = R.call(_fn394, v_versions)
                    local v_j = R.num("0")
                    while R.bin("<", v_j, R.call(P["len"], v_versions)) do
                        local v_version = R.get(v_versions, v_j)
                        local v_vcomma = ","
                        if R.bin("==", v_j, R.bin("-", R.call(P["len"], v_versions), R.num("1"))) then
                            v_vcomma = ""
                        end
                        local v_h = R.call(_fn402, v_hashes, v_repo, v_version)
                        do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "      \"", v_version), "\": \""), v_h), "\""), v_vcomma)) end
                        v_j = R.bin("+", v_j, R.num("1"))
                    end
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", "    }", v_repo_comma)) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
                do local unused = R.call(P["push_back"], v_lines, "  }") end
            end
            do local unused = R.call(P["push_back"], v_lines, "}") end
            do return R.bin("+", R.call(P["join"], v_lines, "\n"), "\n") end
            do return R.None end
        end
    end
    error("no matching clause for proj_build_lock")
end)
    _mod9["proj_build_lock"] = _fn422
_fn423 = R.fn("project_sync", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "locked"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_locked = R.patternArg(A,K,1, "locked")
            local v_manifest = R.call(_fn366, v_root)
            if R.bin("==", R.call(P["len"], v_manifest), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "not a Simp project: ", v_root)) end
            end
            local v_local_dirs = R.call(_fn374, v_root, v_manifest)
            local v_lock_path = R.bin("+", v_root, "/simp.lock")
            local v_lock_res = R.call(P["read_file"], v_lock_path)
            local v_existing = ""
            if (not R.call(P["is_err"], v_lock_res)) then
                v_existing = R.call(P["unwrap"], v_lock_res)
            end
            local v_selected = R.list()
            local v_hashes = R.list()
            local v_collected = R.call(_fn421, v_root, v_manifest, v_local_dirs, v_selected, v_hashes, v_existing, v_locked)
            v_selected = R.get(v_collected, R.num("0"))
            v_hashes = R.get(v_collected, R.num("1"))
            local v_expected = R.call(_fn422, v_root, v_manifest, v_selected, v_hashes)
            if v_locked then
                if R.bin("==", v_existing, "") then
                    do local unused = R.call(R.field(_mod1, "fail"), "simp.lock is missing") end
                end
                if R.bin("!=", v_existing, v_expected) then
                    do local unused = R.call(R.field(_mod1, "fail"), "simp.lock differs from resolved graph") end
                end
                do return R.None end
            end
            if R.bin("!=", v_existing, v_expected) then
                do local unused = R.call(P["unwrap"], R.call(P["write_file"], v_lock_path, v_expected)) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for project_sync")
end)
    _mod9["project_sync"] = _fn423
_fn424 = R.fn("project_init", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "module"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_module = R.patternArg(A,K,1, "module")
            if R.call(R["path_exists"], R.bin("+", v_root, "/simp.toml")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "simp.toml already exists in ", v_root)) end
            end
            if R.bin("==", v_module, "") then
                do local unused = R.call(R.field(_mod1, "fail"), "module path must not be empty") end
            end
            local v_normalized = R.call(_fn352, v_module)
            if (not R.call(_fn357, v_normalized)) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "invalid module repository \"", v_module), "\"")) end
            end
            do local unused = R.call(R["make_dir"], v_root) end
            do local unused = R.call(P["unwrap"], R.call(P["write_file"], R.bin("+", v_root, "/simp.toml"), R.bin("+", R.bin("+", "module = \"", v_normalized), "\"\ntarget = \"luajit\"\n"))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for project_init")
end)
    _mod9["project_init"] = _fn424
_fn425 = R.fn("proj_dep_line", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"alias", "repo", "version", "kind", "entry", "cdecl"},false,false) then
            local v_alias = R.patternArg(A,K,0, "alias")
            local v_repo = R.patternArg(A,K,1, "repo")
            local v_version = R.patternArg(A,K,2, "version")
            local v_kind = R.patternArg(A,K,3, "kind")
            local v_entry = R.patternArg(A,K,4, "entry")
            local v_cdecl = R.patternArg(A,K,5, "cdecl")
            local v_line = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_alias, " = { git = \""), v_repo), "\", version = \""), v_version), "\"")
            if R.bin("!=", v_kind, "") then
                v_line = R.bin("+", R.bin("+", R.bin("+", v_line, ", kind = \""), v_kind), "\"")
            end
            if R.bin("!=", v_entry, "") then
                v_line = R.bin("+", R.bin("+", R.bin("+", v_line, ", entry = \""), v_entry), "\"")
            end
            if R.bin("!=", v_cdecl, "") then
                v_line = R.bin("+", R.bin("+", R.bin("+", v_line, ", cdef = \""), v_cdecl), "\"")
            end
            do return R.bin("+", v_line, " }") end
            do return R.None end
        end
    end
    error("no matching clause for proj_dep_line")
end)
    _mod9["proj_dep_line"] = _fn425
_fn426 = R.fn("project_add_dependency", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "alias", "repo", "version", "kind", "entry", "cdecl"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_alias = R.patternArg(A,K,1, "alias")
            local v_repo = R.patternArg(A,K,2, "repo")
            local v_version = R.patternArg(A,K,3, "version")
            local v_kind = R.patternArg(A,K,4, "kind")
            local v_entry = R.patternArg(A,K,5, "entry")
            local v_cdecl = R.patternArg(A,K,6, "cdecl")
            local v_path = R.bin("+", v_root, "/simp.toml")
            local v_res = R.call(P["read_file"], v_path)
            if R.call(P["is_err"], v_res) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "not a Simp project: ", v_root)) end
            end
            local v_repo_n = R.call(_fn352, v_repo)
            local v_dep = R.list(v_alias, v_repo_n, v_version, v_kind, v_entry, v_cdecl)
            do local unused = R.call(_fn361, v_alias, v_dep, v_path) end
            local v_existing = R.call(_fn366, v_root)
            if R.bin(">", R.call(P["len"], v_existing), R.num("0")) then
                local v_old_dep = R.call(_fn368, R.get(v_existing, R.num("1")), v_alias)
                if (R.bin(">", R.call(P["len"], v_old_dep), R.num("0")) and R.bin("!=", R.get(v_old_dep, R.num("1")), v_repo_n)) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "alias ", v_alias), " already refers to "), R.get(v_old_dep, R.num("1")))) end
                end
            end
            local v_lines = R.call(_fn345, R.call(P["unwrap"], v_res))
            local v_new_line = R.call(_fn425, v_alias, v_repo_n, v_version, v_kind, v_entry, v_cdecl)
            local v_dep_start = R.neg(R.num("1"))
            local v_dep_end = R.call(P["len"], v_lines)
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_lines)) do
                local v_trimmed = R.call(_fn344, R.get(v_lines, v_i))
                if (R.bin(">", R.call(P["len"], v_trimmed), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("1"), R.num("1")), "[")) then
                    local v_close_at = R.call(_fn346, v_trimmed, R.num("93"), R.num("2"))
                    local v_section = ""
                    if R.bin(">", v_close_at, R.num("0")) then
                        v_section = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("2"), R.bin("-", v_close_at, R.num("1"))))
                    end
                    if (R.bin(">=", v_dep_start, R.num("0")) and R.bin("==", v_dep_end, R.call(P["len"], v_lines))) then
                        v_dep_end = v_i
                    end
                    if R.bin("==", v_section, "dependencies") then
                        v_dep_start = v_i
                    end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if R.bin("<", v_dep_start, R.num("0")) then
                local v_out = R.list()
                for _item in R.iter(v_lines) do
                    local v_line = _item
                    do local unused = R.call(P["push_back"], v_out, v_line) end
                end
                if (R.bin(">", R.call(P["len"], v_out), R.num("0")) and R.bin("!=", R.call(_fn344, R.get(v_out, R.bin("-", R.call(P["len"], v_out), R.num("1")))), "")) then
                    do local unused = R.call(P["push_back"], v_out, "") end
                end
                do local unused = R.call(P["push_back"], v_out, "[dependencies]") end
                do local unused = R.call(P["push_back"], v_out, v_new_line) end
                do local unused = R.call(P["unwrap"], R.call(P["write_file"], v_path, R.bin("+", R.call(P["join"], v_out, "\n"), "\n"))) end
                do return R.None end
            end
            local v_existing = R.neg(R.num("1"))
            local v_j = R.bin("+", v_dep_start, R.num("1"))
            while (R.bin("<", v_j, v_dep_end) and R.bin("<", v_existing, R.num("0"))) do
                local v_trimmed = R.call(_fn344, R.get(v_lines, v_j))
                if (R.bin(">", R.call(P["len"], v_trimmed), R.num("0")) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("1"), R.num("1")), "#")) then
                    local v_eq = R.call(_fn346, v_trimmed, R.num("61"), R.num("1"))
                    if (R.bin(">", v_eq, R.num("0")) and R.bin("==", R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("1"), R.bin("-", v_eq, R.num("1")))), v_alias)) then
                        v_existing = v_j
                    end
                end
                v_j = R.bin("+", v_j, R.num("1"))
            end
            local v_out = R.list()
            v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_lines)) do
                if (R.bin("<", v_existing, R.num("0")) and R.bin("==", v_i, v_dep_end)) then
                    do local unused = R.call(P["push_back"], v_out, v_new_line) end
                end
                if R.bin("==", v_i, v_existing) then
                    do local unused = R.call(P["push_back"], v_out, v_new_line) end
                else
                    do local unused = R.call(P["push_back"], v_out, R.get(v_lines, v_i)) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if (R.bin("<", v_existing, R.num("0")) and R.bin("==", v_dep_end, R.call(P["len"], v_lines))) then
                do local unused = R.call(P["push_back"], v_out, v_new_line) end
            end
            do local unused = R.call(P["unwrap"], R.call(P["write_file"], v_path, R.bin("+", R.call(P["join"], v_out, "\n"), "\n"))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for project_add_dependency")
end)
    _mod9["project_add_dependency"] = _fn426
_fn427 = R.fn("proj_collect_use_roots", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"dir", "used"},false,false) then
            local v_dir = R.patternArg(A,K,0, "dir")
            local v_used = R.patternArg(A,K,1, "used")
            for _item in R.iter(R.call(R["list_dir"], v_dir)) do
                local v_name = _item
                local v_path = R.bin("+", R.bin("+", v_dir, "/"), v_name)
                if (R.call(_fn396, v_name) or R.bin("==", v_name, "node_modules")) then
                    do local unused = R.None end
                else
                    local v_res = R.call(P["read_file"], v_path)
                    if R.call(P["is_err"], v_res) then
                        if (not R.call(R["path_exists"], R.bin("+", v_path, "/simp.toml"))) then
                            do local unused = R.call(_fn427, v_path, v_used) end
                        end
                    elseif (R.bin(">=", R.call(P["len"], v_name), R.num("5")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.bin("-", R.call(P["len"], v_name), R.num("4")), R.call(P["len"], v_name)), ".simp")) then
                        for _item in R.iter(R.call(_fn345, R.call(P["unwrap"], v_res))) do
                            local v_raw = _item
                            local v_line = R.call(_fn344, v_raw)
                            if R.call(_fn342, v_line, "use ") then
                                local v_rest = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_line, R.num("5"), R.call(P["len"], v_line)))
                                local v_j = R.num("1")
                                while (R.bin("<=", v_j, R.call(P["len"], v_rest)) and ((((R.bin(">=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_j), R.num("48")) and R.bin("<=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_j), R.num("57"))) or (R.bin(">=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_j), R.num("65")) and R.bin("<=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_j), R.num("90")))) or (R.bin(">=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_j), R.num("97")) and R.bin("<=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_j), R.num("122")))) or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_rest, v_j), R.num("95")))) do
                                    v_j = R.bin("+", v_j, R.num("1"))
                                end
                                local v_root = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rest, R.num("1"), R.bin("-", v_j, R.num("1")))
                                if (R.bin("!=", v_root, "") and (not R.call(_fn343, v_used, v_root))) then
                                    do local unused = R.call(P["push_back"], v_used, v_root) end
                                end
                            end
                        end
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for proj_collect_use_roots")
end)
    _mod9["proj_collect_use_roots"] = _fn427
_fn428 = R.fn("project_tidy", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_manifest = R.call(_fn366, v_root)
            if R.bin("==", R.call(P["len"], v_manifest), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "not a Simp project: ", v_root)) end
            end
            local v_used = R.list()
            do local unused = R.call(_fn427, v_root, v_used) end
            local v_manifest_path = R.bin("+", v_root, "/simp.toml")
            local v_res = R.call(P["read_file"], v_manifest_path)
            if R.call(P["is_err"], v_res) then
                do return R.None end
            end
            local v_lines = R.call(_fn345, R.call(P["unwrap"], v_res))
            local v_out = R.list()
            local v_in_deps = false
            for _item in R.iter(v_lines) do
                local v_line = _item
                local v_trimmed = R.call(_fn344, v_line)
                if (R.bin(">", R.call(P["len"], v_trimmed), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("1"), R.num("1")), "[")) then
                    local v_close_at = R.call(_fn346, v_trimmed, R.num("93"), R.num("2"))
                    local v_next_section = ""
                    if R.bin(">", v_close_at, R.num("0")) then
                        v_next_section = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("2"), R.bin("-", v_close_at, R.num("1"))))
                    end
                    v_in_deps = R.bin("==", v_next_section, "dependencies")
                    do local unused = R.call(P["push_back"], v_out, v_line) end
                elseif ((v_in_deps and R.bin(">", R.call(P["len"], v_trimmed), R.num("0"))) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("1"), R.num("1")), "#")) then
                    local v_eq = R.call(_fn346, v_trimmed, R.num("61"), R.num("1"))
                    if R.bin(">", v_eq, R.num("0")) then
                        local v_alias = R.call(_fn344, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_trimmed, R.num("1"), R.bin("-", v_eq, R.num("1"))))
                        if R.call(_fn343, v_used, v_alias) then
                            do local unused = R.call(P["push_back"], v_out, v_line) end
                        end
                    else
                        do local unused = R.None end
                    end
                else
                    do local unused = R.call(P["push_back"], v_out, v_line) end
                end
            end
            do local unused = R.call(P["unwrap"], R.call(P["write_file"], v_manifest_path, R.bin("+", R.call(P["join"], v_out, "\n"), "\n"))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for project_tidy")
end)
    _mod9["project_tidy"] = _fn428
_fn429 = R.fn("project_vendor", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            do local unused = R.call(_fn423, v_root, true) end
            local v_manifest = R.call(_fn366, v_root)
            local v_local_dirs = R.call(_fn374, v_root, v_manifest)
            local v_lock_text = R.call(P["unwrap"], R.call(P["read_file"], R.bin("+", v_root, "/simp.lock")))
            local v_selected = R.list()
            local v_hashes = R.list()
            local v_collected = R.call(_fn421, v_root, v_manifest, v_local_dirs, v_selected, v_hashes, v_lock_text, true)
            v_selected = R.get(v_collected, R.num("0"))
            local v_dirs = R.get(v_collected, R.num("2"))
            local v_vendor_dir = R.bin("+", v_root, "/vendor")
            if R.call(R["path_exists"], v_vendor_dir) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "refusing to overwrite existing ", v_vendor_dir)) end
            end
            do local unused = R.call(R["make_dir"], v_vendor_dir) end
            local v_lines = R.list("[packages]")
            for _item in R.iter(v_selected) do
                local v_pair = _item
                local v_repo = R.get(v_pair, R.num("0"))
                local v_version = R.get(v_pair, R.num("1"))
                local v_dir = R.call(_fn401, v_dirs, v_repo)
                if R.bin("==", v_dir, "") then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "missing resolved directory for ", v_repo)) end
                end
                local v_name = R.call(R["sha256"], v_repo)
                do local unused = R.call(_fn400, v_dir, R.bin("+", R.bin("+", v_vendor_dir, "/"), v_name)) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "[packages.\"", v_repo), "\"]")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "dir = \"", v_name), "\"")) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "version = \"", v_version), "\"")) end
                local v_file_hashes = R.list()
                do local unused = R.call(_fn399, v_dir, "", v_file_hashes) end
                do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", "[packages.\"", v_repo), "\".files]")) end
                for _item in R.iter(v_file_hashes) do
                    local v_pair = _item
                    do local unused = R.call(P["push_back"], v_lines, R.bin("+", R.bin("+", R.bin("+", R.bin("+", "\"", R.get(v_pair, R.num("0"))), "\" = '"), R.get(v_pair, R.num("1"))), "'")) end
                end
            end
            do local unused = R.call(P["unwrap"], R.call(P["write_file"], R.bin("+", v_vendor_dir, "/index.toml"), R.bin("+", R.call(P["join"], v_lines, "\n"), "\n"))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for project_vendor")
end)
    _mod9["project_vendor"] = _fn429
end
simp_new_ctx = R.fn("new_ctx", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do return R.list(R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(), R.list(R.num("0")), R.list(), R.list(), R.list(), R.list(), R.list(), R.map("",{})) end
            do return R.None end
        end
    end
    error("no matching clause for new_ctx")
end)
simp_ctx_digest = R.fn("ctx_digest", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"src", "ctx", "opts"},false,false) then
            local v_src = R.patternArg(A,K,0, "src")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_opts = R.patternArg(A,K,2, "opts")
            local v_parts = R.list(v_src, R.call(R["str"], R.get(v_opts, R.num("0"))), R.call(R["str"], R.get(v_opts, R.num("1"))), R.call(R["str"], R.get(v_opts, R.num("3"))), R.call(R["str"], R.get(v_opts, R.num("4"))))
            for _item in R.iter(R.get(v_ctx, R.num("3"))) do
                local v_unit = _item
                if R.bin(">", R.call(P["len"], v_unit), R.num("2")) then
                    do local unused = R.call(P["push_back"], v_parts, R.get(v_unit, R.num("2"))) end
                end
            end
            if R.bin(">", R.call(P["len"], v_ctx), R.num("15")) then
                for _item in R.iter(R.get(v_ctx, R.num("15"))) do
                    local v_line = _item
                    do local unused = R.call(P["push_back"], v_parts, v_line) end
                end
            end
            do return R.call(R.field(_mod9, "proj_hash_text"), R.call(P["join"], v_parts, "\n")) end
            do return R.None end
        end
    end
    error("no matching clause for ctx_digest")
end)
simp_json_escape = R.fn("json_escape", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_parts = R.list()
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_s)
            while R.bin("<=", v_i, v_n) do
                local v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_s, v_i)
                if R.bin("==", v_c, R.num("34")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\\"") end
                elseif R.bin("==", v_c, R.num("92")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\\\") end
                elseif R.bin("==", v_c, R.num("10")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\n") end
                elseif R.bin("==", v_c, R.num("13")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\r") end
                elseif R.bin("==", v_c, R.num("9")) then
                    do local unused = R.call(P["push_back"], v_parts, "\\t") end
                else
                    do local unused = R.call(P["push_back"], v_parts, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, v_i, v_i)) end
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return R.call(P["join"], v_parts, "") end
            do return R.None end
        end
    end
    error("no matching clause for json_escape")
end)
simp_build_cache_content = R.fn("build_cache_content", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"digest", "output"},false,false) then
            local v_digest = R.patternArg(A,K,0, "digest")
            local v_output = R.patternArg(A,K,1, "output")
            do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "{\"digest\": \"", R.call(simp_json_escape, v_digest)), "\", \"output\": \""), R.call(simp_json_escape, v_output)), "\"}"), "\n") end
            do return R.None end
        end
    end
    error("no matching clause for build_cache_content")
end)
simp_build_cache_read = R.fn("build_cache_read", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "output", "digest"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_output = R.patternArg(A,K,1, "output")
            local v_digest = R.patternArg(A,K,2, "digest")
            local v_res = R.call(P["read_file"], R.bin("+", v_root, "/.simp/cache/build.json"))
            if R.call(P["is_err"], v_res) then
                do return false end
            end
            local v_expected = R.call(simp_build_cache_content, v_digest, v_output)
            do return (R.bin("==", R.call(P["unwrap"], v_res), v_expected) and R.call(R["path_exists"], v_output)) end
            do return R.None end
        end
    end
    error("no matching clause for build_cache_read")
end)
simp_build_cache_write = R.fn("build_cache_write", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "output", "digest"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_output = R.patternArg(A,K,1, "output")
            local v_digest = R.patternArg(A,K,2, "digest")
            do local unused = R.call(R["make_dir"], R.bin("+", v_root, "/.simp/cache")) end
            do local unused = R.call(P["unwrap"], R.call(P["write_file"], R.bin("+", v_root, "/.simp/cache/build.json"), R.call(simp_build_cache_content, v_digest, v_output))) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for build_cache_write")
end)
simp_abort_parse_errors = R.fn("abort_parse_errors", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            if R.bin(">", R.call(R.field(_mod1, "parser_error_count")), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "print_parser_diagnostics")) end
                do local unused = R.call(P["exit"], R.num("1")) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for abort_parse_errors")
end)
simp_print_diag_if_errors = R.fn("print_diag_if_errors", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_list = R.call(R.field(_mod1, "parser_diagnostics_snapshot"))
            if R.call(R.field(_mod1, "diagnostics_have_errors"), v_list) then
                do local unused = R.call(R.field(_mod1, "print_parser_diagnostic_list"), v_list) end
                do local unused = R.call(P["exit"], R.num("1")) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for print_diag_if_errors")
end)
simp_opaque_aliases = R.fn("opaque_aliases", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"ctx"},false,false) then
            local v_ctx = R.patternArg(A,K,0, "ctx")
            local v_out = R.list()
            if R.bin(">", R.call(P["len"], v_ctx), R.num("14")) then
                for _item in R.iter(R.get(v_ctx, R.num("14"))) do
                    local v_alias = _item
                    local v_known = false
                    for _item in R.iter(R.get(v_ctx, R.num("3"))) do
                        local v_unit = _item
                        if R.bin("==", R.get(v_unit, R.num("0")), v_alias) then
                            v_known = true
                        end
                    end
                    if ((not v_known) and (not R.call(simp_proj_name_in_list_main, v_out, v_alias))) then
                        do local unused = R.call(P["push_back"], v_out, v_alias) end
                    end
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for opaque_aliases")
end)
simp_check_program = R.fn("check_program", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "ctx", "file"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_file = R.patternArg(A,K,2, "file")
            do local unused = R.call(R.field(_mod6, "check_loaded_program"), v_stmts, R.get(v_ctx, R.num("3")), R.call(simp_opaque_aliases, v_ctx), v_file) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for check_program")
end)
simp_write_output = R.fn("write_output", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"output", "text"},false,false) then
            local v_output = R.patternArg(A,K,0, "output")
            local v_text = R.patternArg(A,K,1, "text")
            if R.bin("==", v_output, "-") then
                do local unused = R.call(R["write_stdout"], v_text) end
                do return R.None end
            end
            local v_dir = R.call(P["path_dirname"], v_output)
            if (R.bin("!=", v_dir, "") and R.bin("!=", v_dir, ".")) then
                do local unused = R.call(R["make_dir"], v_dir) end
            end
            local v_res = R.call(P["write_file"], v_output, v_text)
            if R.call(P["is_err"], v_res) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "cannot write ", v_output), ": "), R.call(R["str"], R.call(P["unwrap_err"], v_res)))) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for write_output")
end)
simp_codegen_for = R.fn("codegen_for", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"stmts", "ctx", "opts"},false,false) then
            local v_stmts = R.patternArg(A,K,0, "stmts")
            local v_ctx = R.patternArg(A,K,1, "ctx")
            local v_opts = R.patternArg(A,K,2, "opts")
            local v_stubs = R.map("",{})
            if R.get(v_opts, R.num("4")) then
                v_stubs = R.call(R.field(_mod7, "unreachable_functions"), v_stmts, R.get(v_ctx, R.num("3")))
            end
            do local unused = R.call(R.field(_mod5, "set_codegen_options"), v_stubs, R.get(v_opts, R.num("3"))) end
            do return R.call(R.field(_mod5, "gen_program"), v_stmts, v_ctx) end
            do return R.None end
        end
    end
    error("no matching clause for codegen_for")
end)
simp_ok_despite_errors = R.fn("ok_despite_errors", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"opts"},false,false) then
            local v_opts = R.patternArg(A,K,0, "opts")
            do return R.get(v_opts, R.num("3")) end
            do return R.None end
        end
    end
    error("no matching clause for ok_despite_errors")
end)
simp_compile_file = R.fn("compile_file", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"input", "output", "opts"},false,false) then
            local v_input = R.patternArg(A,K,0, "input")
            local v_output = R.patternArg(A,K,1, "output")
            local v_opts = R.patternArg(A,K,2, "opts")
            do local unused = R.call(R.field(_mod1, "parser_clear")) end
            local v_res = R.call(P["read_file"], v_input)
            if R.call(P["is_err"], v_res) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "cannot read ", v_input), ": "), R.call(R["str"], R.call(P["unwrap_err"], v_res)))) end
            end
            local v_src = R.call(P["unwrap"], v_res)
            do local unused = R.call(R.field(_mod2, "set_lex_file"), v_input) end
            do local unused = R.call(R.field(_mod1, "set_source_file"), v_input) end
            local v_toks = R.call(R.field(_mod2, "lex"), v_src)
            local v_ps = R.list(v_toks, R.num("0"), false, R.list())
            local v_stmts = R.call(R.field(_mod1, "parse_program"), v_ps)
            if (not R.call(simp_ok_despite_errors, v_opts)) then
                do local unused = R.call(simp_abort_parse_errors) end
            end
            local v_ctx = R.call(simp_new_ctx)
            do local unused = R.call(R.field(_mod3, "resolve_uses"), v_stmts, R.call(P["path_dirname"], v_input), v_ctx) end
            if (not R.call(simp_ok_despite_errors, v_opts)) then
                do local unused = R.call(simp_abort_parse_errors) end
            end
            do local unused = R.call(simp_check_program, v_stmts, v_ctx, v_input) end
            if (not R.call(simp_ok_despite_errors, v_opts)) then
                do local unused = R.call(simp_print_diag_if_errors) end
            end
            local v_runtime_src = R.call(R.field(_mod8, "runtime_bundle"), R.call(P["path_dirname"], v_input))
            local v_code = R.call(simp_codegen_for, v_stmts, v_ctx, v_opts)
            do local unused = R.call(simp_write_output, v_output, R.bin("+", R.bin("+", R.bin("+", v_runtime_src, "\n"), v_code), "\n")) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for compile_file")
end)
simp_compile_project = R.fn("compile_project", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "output", "opts"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_output = R.patternArg(A,K,1, "output")
            local v_opts = R.patternArg(A,K,2, "opts")
            do local unused = R.call(R.field(_mod1, "parser_clear")) end
            local v_manifest = R.call(R.field(_mod9, "project_manifest"), v_root)
            if R.bin("==", R.call(P["len"], v_manifest), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "not a Simp project: ", v_root)) end
            end
            local v_src = R.call(R.field(_mod9, "project_entry_source"), v_root)
            local v_entry_file = R.bin("+", v_root, "/src/main.simp")
            if (not R.call(R["path_exists"], v_entry_file)) then
                v_entry_file = R.bin("+", v_root, "/src/lib.simp")
            end
            do local unused = R.call(R.field(_mod2, "set_lex_file"), v_entry_file) end
            do local unused = R.call(R.field(_mod1, "set_source_file"), v_entry_file) end
            local v_toks = R.call(R.field(_mod2, "lex"), v_src)
            local v_ps = R.list(v_toks, R.num("0"), false, R.list())
            local v_stmts = R.call(R.field(_mod1, "parse_program"), v_ps)
            if (not R.call(simp_ok_despite_errors, v_opts)) then
                do local unused = R.call(simp_abort_parse_errors) end
            end
            local v_ctx = R.call(simp_new_ctx)
            do local unused = R.call(R.field(_mod9, "project_load_packages"), v_root, v_manifest, v_ctx) end
            do local unused = R.call(R.field(_mod3, "resolve_uses"), v_stmts, R.bin("+", v_root, "/src"), v_ctx) end
            if (not R.call(simp_ok_despite_errors, v_opts)) then
                do local unused = R.call(simp_abort_parse_errors) end
            end
            do local unused = R.call(simp_check_program, v_stmts, v_ctx, v_entry_file) end
            if (not R.call(simp_ok_despite_errors, v_opts)) then
                do local unused = R.call(simp_print_diag_if_errors) end
            end
            local v_runtime_src = R.call(R.field(_mod8, "runtime_bundle"), v_root)
            local v_digest = R.call(R.field(_mod9, "proj_hash_text"), R.call(P["join"], R.list(R.call(simp_ctx_digest, v_src, v_ctx, v_opts), v_runtime_src), "\n"))
            if (R.bin("!=", v_output, "-") and R.call(simp_build_cache_read, v_root, v_output, v_digest)) then
                do return R.None end
            end
            local v_code = R.call(simp_codegen_for, v_stmts, v_ctx, v_opts)
            local v_text = R.bin("+", R.bin("+", R.bin("+", v_runtime_src, "\n"), v_code), "\n")
            do local unused = R.call(simp_write_output, v_output, v_text) end
            if R.bin("!=", v_output, "-") then
                do local unused = R.call(simp_build_cache_write, v_root, v_output, v_digest) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for compile_project")
end)
simp_compile_input = R.fn("compile_input", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"input", "output", "opts"},false,false) then
            local v_input = R.patternArg(A,K,0, "input")
            local v_output = R.patternArg(A,K,1, "output")
            local v_opts = R.patternArg(A,K,2, "opts")
            if R.call(R.field(_mod9, "project_is_dir"), v_input) then
                do local unused = R.call(simp_compile_project, v_input, v_output, v_opts) end
            else
                do local unused = R.call(simp_compile_file, v_input, v_output, v_opts) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for compile_input")
end)
simp_cli_starts_with = R.fn("cli_starts_with", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "prefix"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_prefix = R.patternArg(A,K,1, "prefix")
            do return (R.bin(">=", R.call(P["len"], v_s), R.call(P["len"], v_prefix)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.num("1"), R.call(P["len"], v_prefix)), v_prefix)) end
            do return R.None end
        end
    end
    error("no matching clause for cli_starts_with")
end)
simp_cli_ends_with = R.fn("cli_ends_with", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"s", "suffix"},false,false) then
            local v_s = R.patternArg(A,K,0, "s")
            local v_suffix = R.patternArg(A,K,1, "suffix")
            do return (R.bin(">=", R.call(P["len"], v_s), R.call(P["len"], v_suffix)) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_s, R.bin("+", R.bin("-", R.call(P["len"], v_s), R.call(P["len"], v_suffix)), R.num("1")), R.call(P["len"], v_s)), v_suffix)) end
            do return R.None end
        end
    end
    error("no matching clause for cli_ends_with")
end)
simp_cli_is_abs = R.fn("cli_is_abs", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"p"},false,false) then
            local v_p = R.patternArg(A,K,0, "p")
            do return (R.bin(">", R.call(P["len"], v_p), R.num("0")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_p, R.num("1")), R.num("47"))) end
            do return R.None end
        end
    end
    error("no matching clause for cli_is_abs")
end)
simp_cli_normalize_path = R.fn("cli_normalize_path", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"p"},false,false) then
            local v_p = R.patternArg(A,K,0, "p")
            local v_abs = R.call(simp_cli_is_abs, v_p)
            local v_parts = R.list()
            local v_start = R.num("1")
            local v_i = R.num("1")
            local v_n = R.call(P["len"], v_p)
            while R.bin("<=", v_i, R.bin("+", v_n, R.num("1"))) do
                local v_at_end = R.bin(">", v_i, v_n)
                local v_is_sep = (v_at_end or R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_p, v_i), R.num("47")))
                if v_is_sep then
                    local v_seg = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_p, v_start, R.bin("-", v_i, R.num("1")))
                    if (R.bin("==", v_seg, "") or R.bin("==", v_seg, ".")) then
                        do local unused = R.None end
                    elseif R.bin("==", v_seg, "..") then
                        if (R.bin(">", R.call(P["len"], v_parts), R.num("0")) and R.bin("!=", R.get(v_parts, R.bin("-", R.call(P["len"], v_parts), R.num("1"))), "..")) then
                            do local unused = R.call(P["remove"], v_parts, R.bin("-", R.call(P["len"], v_parts), R.num("1"))) end
                        elseif (not v_abs) then
                            do local unused = R.call(P["push_back"], v_parts, v_seg) end
                        end
                    else
                        do local unused = R.call(P["push_back"], v_parts, v_seg) end
                    end
                    v_start = R.bin("+", v_i, R.num("1"))
                end
                v_i = R.bin("+", v_i, R.num("1"))
            end
            if v_abs then
                if R.bin("==", R.call(P["len"], v_parts), R.num("0")) then
                    do return "/" end
                end
                do return R.bin("+", "/", R.call(P["join"], v_parts, "/")) end
            end
            if R.bin("==", R.call(P["len"], v_parts), R.num("0")) then
                do return "." end
            end
            do return R.call(P["join"], v_parts, "/") end
            do return R.None end
        end
    end
    error("no matching clause for cli_normalize_path")
end)
simp_cli_abs_path = R.fn("cli_abs_path", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"p"},false,false) then
            local v_p = R.patternArg(A,K,0, "p")
            if R.call(simp_cli_is_abs, v_p) then
                do return R.call(simp_cli_normalize_path, v_p) end
            end
            do return R.call(simp_cli_normalize_path, R.bin("+", R.bin("+", R.call(R["cwd"]), "/"), v_p)) end
            do return R.None end
        end
    end
    error("no matching clause for cli_abs_path")
end)
simp_cli_find_project_root = R.fn("cli_find_project_root", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"start_dir"},false,false) then
            local v_start_dir = R.patternArg(A,K,0, "start_dir")
            local v_dir = R.call(simp_cli_normalize_path, v_start_dir)
            local v_i = R.num("0")
            while R.bin("<", v_i, R.num("64")) do
                if R.call(R["path_exists"], R.bin("+", v_dir, "/simp.toml")) then
                    do return v_dir end
                end
                local v_parent = R.call(P["path_dirname"], v_dir)
                if R.bin("==", v_parent, v_dir) then
                    do break end
                end
                v_dir = v_parent
                v_i = R.bin("+", v_i, R.num("1"))
            end
            do return "" end
            do return R.None end
        end
    end
    error("no matching clause for cli_find_project_root")
end)
simp_cli_valid_profile = R.fn("cli_valid_profile", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"p"},false,false) then
            local v_p = R.patternArg(A,K,0, "p")
            do return (R.bin("==", v_p, "debug") or R.bin("==", v_p, "release")) end
            do return R.None end
        end
    end
    error("no matching clause for cli_valid_profile")
end)
simp_cli_valid_target = R.fn("cli_valid_target", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"t"},false,false) then
            local v_t = R.patternArg(A,K,0, "t")
            do return ((R.bin("==", v_t, "luajit") or R.bin("==", v_t, "lua5.4")) or R.bin("==", v_t, "lua5.5")) end
            do return R.None end
        end
    end
    error("no matching clause for cli_valid_target")
end)
simp_single_output_path = R.fn("single_output_path", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"input", "opts"},false,false) then
            local v_input = R.patternArg(A,K,0, "input")
            local v_opts = R.patternArg(A,K,1, "opts")
            local v_absfile = R.call(simp_cli_abs_path, v_input)
            local v_file_dir = R.call(P["path_dirname"], v_absfile)
            local v_found = R.call(simp_cli_find_project_root, v_file_dir)
            local v_root = ""
            if R.bin("!=", v_found, "") then
                v_root = v_found
            else
                local v_cwd_abs = R.call(simp_cli_abs_path, R.call(R["cwd"]))
                if R.call(simp_cli_starts_with, v_absfile, R.bin("+", v_cwd_abs, "/")) then
                    v_root = v_cwd_abs
                else
                    v_root = v_file_dir
                end
            end
            local v_rel = R.call(P["path_basename"], v_absfile)
            if R.call(simp_cli_starts_with, v_absfile, R.bin("+", v_root, "/")) then
                v_rel = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_absfile, R.bin("+", R.call(P["len"], v_root), R.num("2")), R.call(P["len"], v_absfile))
            end
            local v_stem = v_rel
            if R.call(simp_cli_ends_with, v_rel, ".simp") then
                v_stem = R.bin("+", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_rel, R.num("1"), R.bin("-", R.call(P["len"], v_rel), R.num("5"))), ".lua")
            end
            local v_target = R.get(v_opts, R.num("1"))
            if (R.bin("==", v_target, "") and R.bin("!=", v_found, "")) then
                local v_m = R.call(R.field(_mod9, "project_manifest"), v_found)
                if (R.bin(">", R.call(P["len"], v_m), R.num("0")) and R.bin("!=", R.get(v_m, R.num("4")), "")) then
                    v_target = R.get(v_m, R.num("4"))
                end
            end
            if R.bin("==", v_target, "") then
                v_target = "luajit"
            end
            do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_root, "/target/"), v_target), "/"), R.get(v_opts, R.num("0"))), "/single/"), v_stem) end
            do return R.None end
        end
    end
    error("no matching clause for single_output_path")
end)
simp_project_output_path = R.fn("project_output_path", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "opts"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_opts = R.patternArg(A,K,1, "opts")
            local v_manifest = R.call(R.field(_mod9, "project_manifest"), v_root)
            local v_target = R.get(v_opts, R.num("1"))
            if ((R.bin("==", v_target, "") and R.bin(">", R.call(P["len"], v_manifest), R.num("0"))) and R.bin("!=", R.get(v_manifest, R.num("4")), "")) then
                v_target = R.get(v_manifest, R.num("4"))
            end
            if R.bin("==", v_target, "") then
                v_target = "luajit"
            end
            local v_kind = "split"
            if R.get(v_opts, R.num("2")) then
                v_kind = "bundle"
            end
            do return R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", v_root, "/target/"), v_target), "/"), R.get(v_opts, R.num("0"))), "/"), v_kind), "/main.lua") end
            do return R.None end
        end
    end
    error("no matching clause for project_output_path")
end)
simp_output_name = R.fn("output_name", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"input", "opts"},false,false) then
            local v_input = R.patternArg(A,K,0, "input")
            local v_opts = R.patternArg(A,K,1, "opts")
            if R.call(R.field(_mod9, "project_is_dir"), v_input) then
                do return R.call(simp_project_output_path, v_input, v_opts) end
            end
            do return R.call(simp_single_output_path, v_input, v_opts) end
            do return R.None end
        end
    end
    error("no matching clause for output_name")
end)
simp_parse_compile_args = R.fn("parse_compile_args", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"args", "allow_project"},false,false) then
            local v_args = R.patternArg(A,K,0, "args")
            local v_allow_project = R.patternArg(A,K,1, "allow_project")
            local v_profile = ""
            local v_release = false
            local v_target = ""
            local v_output = ""
            local v_bundle = false
            local v_strict = false
            local v_defer_errors = false
            local v_stub_unused = false
            local v_locked = false
            local v_positional = R.list()
            local v_i = R.num("0")
            local v_stop = false
            while R.bin("<", v_i, R.call(P["len"], v_args)) do
                local v_arg = R.get(v_args, v_i)
                if v_stop then
                    do local unused = R.call(P["push_back"], v_positional, v_arg) end
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif R.bin("==", v_arg, "--") then
                    v_stop = true
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-h") or R.bin("==", v_arg, "--help")) then
                    do local unused = R.call(R["print"], "usage: simpc [options] INPUT [OUTPUT] | simpc build [options] [INPUT]") end
                    do local unused = R.call(P["exit"], R.num("0")) end
                elseif (R.bin("==", v_arg, "-o") or R.bin("==", v_arg, "--output")) then
                    if R.bin(">=", R.bin("+", v_i, R.num("1")), R.call(P["len"], v_args)) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "missing value after ", v_arg)) end
                    end
                    v_output = R.get(v_args, R.bin("+", v_i, R.num("1")))
                    v_i = R.bin("+", v_i, R.num("2"))
                elseif R.call(simp_cli_starts_with, v_arg, "--output=") then
                    v_output = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_arg, R.num("10"), R.call(P["len"], v_arg))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-b") or R.bin("==", v_arg, "--bundle")) then
                    if (not v_allow_project) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "unknown option \"", v_arg), "\"")) end
                    end
                    v_bundle = true
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-r") or R.bin("==", v_arg, "--release")) then
                    v_release = true
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-p") or R.bin("==", v_arg, "--profile")) then
                    if R.bin(">=", R.bin("+", v_i, R.num("1")), R.call(P["len"], v_args)) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "missing value after ", v_arg)) end
                    end
                    v_profile = R.get(v_args, R.bin("+", v_i, R.num("1")))
                    v_i = R.bin("+", v_i, R.num("2"))
                elseif R.call(simp_cli_starts_with, v_arg, "--profile=") then
                    v_profile = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_arg, R.num("11"), R.call(P["len"], v_arg))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-t") or R.bin("==", v_arg, "--target")) then
                    if R.bin(">=", R.bin("+", v_i, R.num("1")), R.call(P["len"], v_args)) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "missing value after ", v_arg)) end
                    end
                    v_target = R.get(v_args, R.bin("+", v_i, R.num("1")))
                    v_i = R.bin("+", v_i, R.num("2"))
                elseif R.call(simp_cli_starts_with, v_arg, "--target=") then
                    v_target = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_arg, R.num("10"), R.call(P["len"], v_arg))
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-s") or R.bin("==", v_arg, "--strict")) then
                    v_strict = true
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-d") or R.bin("==", v_arg, "--defer-errors")) then
                    v_defer_errors = true
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-u") or R.bin("==", v_arg, "--stub-unused")) then
                    v_stub_unused = true
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-n") or R.bin("==", v_arg, "--native")) then
                    do local unused = R.call(R.field(_mod1, "fail"), "native builds are no longer supported; Simp compiles to pure Lua") end
                elseif (R.bin("==", v_arg, "-l") or R.bin("==", v_arg, "--locked")) then
                    if (not v_allow_project) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "unknown option \"", v_arg), "\"")) end
                    end
                    v_locked = true
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin(">", R.call(P["len"], v_arg), R.num("1")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_arg, R.num("1")), R.num("45"))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "unknown option \"", v_arg), "\"")) end
                else
                    do local unused = R.call(P["push_back"], v_positional, v_arg) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            if v_release then
                if (R.bin("!=", v_profile, "") and R.bin("!=", v_profile, "release")) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "--release conflicts with --profile ", v_profile)) end
                end
                v_profile = "release"
            end
            if R.bin("==", v_profile, "") then
                v_profile = "debug"
            end
            if (not R.call(simp_cli_valid_profile, v_profile)) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "invalid profile \"", v_profile), "\": use debug or release")) end
            end
            if (R.bin("!=", v_target, "") and (not R.call(simp_cli_valid_target, v_target))) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "invalid Lua target \"", v_target), "\"")) end
            end
            if (v_strict and v_defer_errors) then
                do local unused = R.call(R.field(_mod1, "fail"), "--strict conflicts with --defer-errors") end
            end
            do return R.list(R.list(v_profile, v_target, v_bundle, v_defer_errors, v_stub_unused, v_locked), v_positional, v_output) end
            do return R.None end
        end
    end
    error("no matching clause for parse_compile_args")
end)
simp_run_build_cli = R.fn("run_build_cli", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"args"},false,false) then
            local v_args = R.patternArg(A,K,0, "args")
            local v_parsed = R.call(simp_parse_compile_args, v_args, true)
            local v_opts = R.get(v_parsed, R.num("0"))
            local v_positional = R.get(v_parsed, R.num("1"))
            local v_output = R.get(v_parsed, R.num("2"))
            if R.bin(">", R.call(P["len"], v_positional), R.num("1")) then
                do local unused = R.call(R.field(_mod1, "fail"), "usage: simpc build [options] [INPUT]") end
            end
            local v_input = "."
            if R.bin("==", R.call(P["len"], v_positional), R.num("1")) then
                v_input = R.get(v_positional, R.num("0"))
            end
            if (R.get(v_opts, R.num("5")) and R.call(R.field(_mod9, "project_is_dir"), v_input)) then
                do local unused = R.call(R.field(_mod9, "project_sync"), v_input, true) end
            end
            if R.bin("==", v_output, "") then
                v_output = R.call(simp_output_name, v_input, v_opts)
            elseif ((R.call(R.field(_mod9, "project_is_dir"), v_input) and (not R.get(v_opts, R.num("2")))) and R.bin("!=", v_output, "-")) then
                v_output = R.bin("+", v_output, "/main.lua")
            end
            do local unused = R.call(simp_compile_input, v_input, v_output, v_opts) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for run_build_cli")
end)
simp_is_simp_file = R.fn("is_simp_file", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"name"},false,false) then
            local v_name = R.patternArg(A,K,0, "name")
            do return (R.bin(">=", R.call(P["len"], v_name), R.num("5")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.bin("-", R.call(P["len"], v_name), R.num("4")), R.call(P["len"], v_name)), ".simp")) end
            do return R.None end
        end
    end
    error("no matching clause for is_simp_file")
end)
simp_collect_simp_files = R.fn("collect_simp_files", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"dir", "out"},false,false) then
            local v_dir = R.patternArg(A,K,0, "dir")
            local v_out = R.patternArg(A,K,1, "out")
            for _item in R.iter(R.call(R["list_dir"], v_dir)) do
                local v_name = _item
                if ((((((R.bin("!=", v_name, "packages") and R.bin("!=", v_name, "vendor")) and R.bin("!=", v_name, "target")) and R.bin("!=", v_name, "node_modules")) and R.bin("!=", v_name, ".git")) and R.bin("!=", v_name, ".simp")) and (not R.call(simp_cli_starts_with, v_name, ".simp-"))) then
                    local v_path = R.bin("+", R.bin("+", v_dir, "/"), v_name)
                    local v_res = R.call(P["read_file"], v_path)
                    if R.call(P["is_err"], v_res) then
                        do local unused = R.call(simp_collect_simp_files, v_path, v_out) end
                    elseif R.call(simp_is_simp_file, v_name) then
                        if (not R.call(simp_proj_name_in_list_main, v_out, v_path)) then
                            do local unused = R.call(P["push_back"], v_out, v_path) end
                        end
                    end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for collect_simp_files")
end)
simp_proj_name_in_list_main = R.fn("proj_name_in_list_main", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"items", "want"},false,false) then
            local v_items = R.patternArg(A,K,0, "items")
            local v_want = R.patternArg(A,K,1, "want")
            for _item in R.iter(v_items) do
                local v_item = _item
                if R.bin("==", v_item, v_want) then
                    do return true end
                end
            end
            do return false end
            do return R.None end
        end
    end
    error("no matching clause for proj_name_in_list_main")
end)
simp_project_check_files = R.fn("project_check_files", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"root", "manifest"},false,false) then
            local v_root = R.patternArg(A,K,0, "root")
            local v_manifest = R.patternArg(A,K,1, "manifest")
            local v_files = R.list()
            if R.call(R["path_exists"], R.bin("+", v_root, "/src")) then
                do local unused = R.call(simp_collect_simp_files, R.bin("+", v_root, "/src"), v_files) end
            end
            if R.call(R["path_exists"], R.bin("+", v_root, "/lib.simp")) then
                if (not R.call(simp_proj_name_in_list_main, v_files, R.bin("+", v_root, "/lib.simp"))) then
                    do local unused = R.call(P["push_back"], v_files, R.bin("+", v_root, "/lib.simp")) end
                end
            end
            if R.bin(">", R.call(P["len"], v_manifest), R.num("3")) then
                for _item in R.iter(R.get(v_manifest, R.num("3"))) do
                    local v_member = _item
                    local v_mdir = R.bin("+", R.bin("+", v_root, "/"), v_member)
                    if R.call(R["path_exists"], R.bin("+", v_mdir, "/src")) then
                        do local unused = R.call(simp_collect_simp_files, R.bin("+", v_mdir, "/src"), v_files) end
                    end
                end
            end
            if R.bin(">", R.call(P["len"], v_manifest), R.num("2")) then
                for _item in R.iter(R.get(v_manifest, R.num("2"))) do
                    local v_pair = _item
                    local v_pdir = R.bin("+", R.bin("+", v_root, "/"), R.get(v_pair, R.num("1")))
                    if R.call(R["path_exists"], R.bin("+", v_pdir, "/src")) then
                        do local unused = R.call(simp_collect_simp_files, R.bin("+", v_pdir, "/src"), v_files) end
                    end
                end
            end
            do return v_files end
            do return R.None end
        end
    end
    error("no matching clause for project_check_files")
end)
simp_diag_same = R.fn("diag_same", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"a", "b"},false,false) then
            local v_a = R.patternArg(A,K,0, "a")
            local v_b = R.patternArg(A,K,1, "b")
            if (R.bin("<", R.call(P["len"], v_a), R.num("4")) or R.bin("<", R.call(P["len"], v_b), R.num("4"))) then
                do return false end
            end
            if (((R.bin("!=", R.get(v_a, R.num("0")), R.get(v_b, R.num("0"))) or R.bin("!=", R.get(v_a, R.num("1")), R.get(v_b, R.num("1")))) or R.bin("!=", R.get(v_a, R.num("2")), R.get(v_b, R.num("2")))) or R.bin("!=", R.get(v_a, R.num("3")), R.get(v_b, R.num("3")))) then
                do return false end
            end
            if ((R.bin(">", R.call(P["len"], v_a), R.num("4")) and R.bin(">", R.call(P["len"], v_b), R.num("4"))) and R.bin("!=", R.get(v_a, R.num("4")), R.get(v_b, R.num("4")))) then
                do return false end
            end
            if ((R.bin(">", R.call(P["len"], v_a), R.num("5")) and R.bin(">", R.call(P["len"], v_b), R.num("5"))) and R.bin("!=", R.get(v_a, R.num("5")), R.get(v_b, R.num("5")))) then
                do return false end
            end
            do return true end
            do return R.None end
        end
    end
    error("no matching clause for diag_same")
end)
simp_diag_append_unique = R.fn("diag_append_unique", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"all", "more"},false,false) then
            local v_all = R.patternArg(A,K,0, "all")
            local v_more = R.patternArg(A,K,1, "more")
            for _item in R.iter(v_more) do
                local v_d = _item
                local v_seen = false
                for _item in R.iter(v_all) do
                    local v_prev = _item
                    if R.call(simp_diag_same, v_prev, v_d) then
                        v_seen = true
                    end
                end
                if (not v_seen) then
                    do local unused = R.call(P["push_back"], v_all, v_d) end
                end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for diag_append_unique")
end)
simp_check_one_source = R.fn("check_one_source", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"file", "root", "manifest", "all_diags"},false,false) then
            local v_file = R.patternArg(A,K,0, "file")
            local v_root = R.patternArg(A,K,1, "root")
            local v_manifest = R.patternArg(A,K,2, "manifest")
            local v_all_diags = R.patternArg(A,K,3, "all_diags")
            do local unused = R.call(R.field(_mod1, "parser_clear")) end
            local v_res = R.call(P["read_file"], v_file)
            if R.call(P["is_err"], v_res) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", R.bin("+", "cannot read ", v_file), ": "), R.call(R["str"], R.call(P["unwrap_err"], v_res)))) end
            end
            do local unused = R.call(R.field(_mod2, "set_lex_file"), v_file) end
            do local unused = R.call(R.field(_mod1, "set_source_file"), v_file) end
            local v_toks = R.call(R.field(_mod2, "lex"), R.call(P["unwrap"], v_res))
            local v_ps = R.list(v_toks, R.num("0"), false, R.list())
            local v_stmts = R.call(R.field(_mod1, "parse_program"), v_ps)
            local v_ctx = R.call(simp_new_ctx)
            if (R.bin("!=", v_root, "") and R.bin(">", R.call(P["len"], v_manifest), R.num("0"))) then
                do local unused = R.call(R.field(_mod9, "project_load_packages"), v_root, v_manifest, v_ctx) end
            end
            do local unused = R.call(R.field(_mod3, "resolve_uses"), v_stmts, R.call(P["path_dirname"], v_file), v_ctx) end
            do local unused = R.call(simp_check_program, v_stmts, v_ctx, v_file) end
            local v_snap = R.call(R.field(_mod1, "parser_diagnostics_snapshot"))
            do local unused = R.call(simp_diag_append_unique, v_all_diags, v_snap) end
            if (not R.call(R.field(_mod1, "diagnostics_have_errors"), v_snap)) then
                do local unused = R.call(R.field(_mod5, "gen_program"), v_stmts, v_ctx) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for check_one_source")
end)
simp_diag_file_collect = R.fn("diag_file_collect", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"files", "all_diags"},false,false) then
            local v_files = R.patternArg(A,K,0, "files")
            local v_all_diags = R.patternArg(A,K,1, "all_diags")
            local v_out = R.list()
            for _item in R.iter(v_files) do
                local v_f = _item
                if (not R.call(simp_proj_name_in_list_main, v_out, v_f)) then
                    do local unused = R.call(P["push_back"], v_out, v_f) end
                end
            end
            for _item in R.iter(v_all_diags) do
                local v_d = _item
                if (R.bin("!=", R.get(v_d, R.num("0")), "") and (not R.call(simp_proj_name_in_list_main, v_out, R.get(v_d, R.num("0"))))) then
                    do local unused = R.call(P["push_back"], v_out, R.get(v_d, R.num("0"))) end
                end
            end
            do return v_out end
            do return R.None end
        end
    end
    error("no matching clause for diag_file_collect")
end)
simp_check_json_report = R.fn("check_json_report", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"files", "all_diags"},false,false) then
            local v_files = R.patternArg(A,K,0, "files")
            local v_all_diags = R.patternArg(A,K,1, "all_diags")
            local v_display = R.call(simp_diag_file_collect, v_files, v_all_diags)
            local v_entries = R.list()
            for _item in R.iter(v_display) do
                local v_f = _item
                local v_dparts = R.list()
                for _item in R.iter(v_all_diags) do
                    local v_d = _item
                    if R.bin("==", R.get(v_d, R.num("0")), v_f) then
                        local v_sev = R.num("1")
                        if (R.bin(">", R.call(P["len"], v_d), R.num("4")) and R.bin("==", R.get(v_d, R.num("4")), "warning")) then
                            v_sev = R.num("2")
                        end
                        local v_code = "syntax"
                        if R.bin(">", R.call(P["len"], v_d), R.num("5")) then
                            v_code = R.get(v_d, R.num("5"))
                        end
                        local v_line = R.call(R["str"], R.bin("-", R.get(v_d, R.num("1")), R.num("1")))
                        local v_col = R.call(R["str"], R.bin("-", R.get(v_d, R.num("2")), R.num("1")))
                        local v_obj = R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", R.bin("+", "{\"range\":{\"start\":{\"line\":", v_line), ",\"character\":"), v_col), "},\"end\":{\"line\":"), v_line), ",\"character\":"), v_col), "}},\"severity\":"), R.call(R["str"], v_sev)), ",\"code\":\""), R.call(simp_json_escape, v_code)), "\",\"source\":\"simp\",\"message\":\""), R.call(simp_json_escape, R.get(v_d, R.num("3")))), "\"}")
                        do local unused = R.call(P["push_back"], v_dparts, v_obj) end
                    end
                end
                local v_entry = R.bin("+", R.bin("+", R.bin("+", R.bin("+", "{\"file\":\"", R.call(simp_json_escape, v_f)), "\",\"diagnostics\":["), R.call(P["join"], v_dparts, ",")), "]}")
                do local unused = R.call(P["push_back"], v_entries, v_entry) end
            end
            do return R.bin("+", R.bin("+", "[", R.call(P["join"], v_entries, ",")), "]") end
            do return R.None end
        end
    end
    error("no matching clause for check_json_report")
end)
simp_run_check_cli = R.fn("run_check_cli", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"args"},false,false) then
            local v_args = R.patternArg(A,K,0, "args")
            local v_json_mode = false
            local v_positional = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_args)) do
                local v_arg = R.get(v_args, v_i)
                if (R.bin("==", v_arg, "--json") or R.bin("==", v_arg, "-j")) then
                    v_json_mode = true
                    v_i = R.bin("+", v_i, R.num("1"))
                elseif (R.bin("==", v_arg, "-h") or R.bin("==", v_arg, "--help")) then
                    do local unused = R.call(R["print"], "usage: simpc check [--json] [file|project]") end
                    do local unused = R.call(P["exit"], R.num("0")) end
                elseif (R.bin(">", R.call(P["len"], v_arg), R.num("1")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_arg, R.num("1")), R.num("45"))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "unknown option \"", v_arg), "\"")) end
                else
                    do local unused = R.call(P["push_back"], v_positional, v_arg) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            if R.bin(">", R.call(P["len"], v_positional), R.num("1")) then
                do local unused = R.call(R.field(_mod1, "fail"), "usage: simpc check [--json] [file|project]") end
            end
            local v_input = "."
            if R.bin("==", R.call(P["len"], v_positional), R.num("1")) then
                v_input = R.get(v_positional, R.num("0"))
            end
            local v_files = R.list()
            local v_root = ""
            local v_manifest = R.list()
            if R.call(R.field(_mod9, "project_is_dir"), v_input) then
                v_root = v_input
                v_manifest = R.call(R.field(_mod9, "project_manifest"), v_root)
                v_files = R.call(simp_project_check_files, v_root, v_manifest)
            elseif R.bin("==", R.call(P["path_basename"], R.call(P["path_dirname"], v_input)), "src") then
                local v_cand = R.call(P["path_dirname"], R.call(P["path_dirname"], v_input))
                if R.call(R.field(_mod9, "project_is_dir"), v_cand) then
                    v_root = v_cand
                    v_manifest = R.call(R.field(_mod9, "project_manifest"), v_root)
                    v_files = R.list(v_input)
                else
                    v_files = R.list(v_input)
                end
            else
                v_files = R.list(v_input)
            end
            if R.bin("==", R.call(P["len"], v_files), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "no .simp sources found in ", v_input)) end
            end
            local v_all_diags = R.list()
            for _item in R.iter(v_files) do
                local v_f = _item
                do local unused = R.call(simp_check_one_source, v_f, v_root, v_manifest, v_all_diags) end
            end
            if v_json_mode then
                do local unused = R.call(R["print"], R.call(simp_check_json_report, v_files, v_all_diags)) end
            elseif R.bin(">", R.call(P["len"], v_all_diags), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "print_parser_diagnostic_list"), v_all_diags) end
            end
            if R.call(R.field(_mod1, "diagnostics_have_errors"), v_all_diags) then
                do local unused = R.call(P["exit"], R.num("1")) end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for run_check_cli")
end)
simp_split_at_version = R.fn("split_at_version", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"spec"},false,false) then
            local v_spec = R.patternArg(A,K,0, "spec")
            local v_i = R.call(P["len"], v_spec)
            while (R.bin(">=", v_i, R.num("1")) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_spec, v_i), R.num("64"))) do
                v_i = R.bin("-", v_i, R.num("1"))
            end
            if (R.bin("<=", v_i, R.num("1")) or R.bin("==", v_i, R.call(P["len"], v_spec))) then
                do local unused = R.call(R.field(_mod1, "fail"), "expected REPO@v1.2.3") end
            end
            do return R.list(R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_spec, R.num("1"), R.bin("-", v_i, R.num("1"))), R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_spec, R.bin("+", v_i, R.num("1")), R.call(P["len"], v_spec))) end
            do return R.None end
        end
    end
    error("no matching clause for split_at_version")
end)
simp_repo_alias = R.fn("repo_alias", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"repo"},false,false) then
            local v_repo = R.patternArg(A,K,0, "repo")
            local v_i = R.call(P["len"], v_repo)
            while (R.bin(">=", v_i, R.num("1")) and R.bin("!=", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_repo, v_i), R.num("47"))) do
                v_i = R.bin("-", v_i, R.num("1"))
            end
            local v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_repo, R.bin("+", v_i, R.num("1")), R.call(P["len"], v_repo))
            if (R.bin(">=", R.call(P["len"], v_name), R.num("4")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.bin("-", R.call(P["len"], v_name), R.num("3")), R.call(P["len"], v_name)), ".git")) then
                v_name = R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, R.num("1"), R.bin("-", R.call(P["len"], v_name), R.num("4")))
            end
            if R.bin("==", R.call(P["len"], v_name), R.num("0")) then
                do local unused = R.call(R.field(_mod1, "fail"), "cannot derive dependency alias") end
            end
            local v_out = R.list()
            local v_cur = R.list()
            local v_j = R.num("1")
            while R.bin("<=", v_j, R.bin("+", R.call(P["len"], v_name), R.num("1"))) do
                local v_at_end = R.bin(">", v_j, R.call(P["len"], v_name))
                local v_c = R.num("0")
                if (not v_at_end) then
                    v_c = R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_name, v_j)
                end
                if (((v_at_end or R.bin("==", v_c, R.num("45"))) or R.bin("==", v_c, R.num("46"))) or R.bin("==", v_c, R.num("95"))) then
                    if R.bin(">", R.call(P["len"], v_cur), R.num("0")) then
                        local v_first = R.get(v_cur, R.num("0"))
                        if (R.bin(">=", v_first, R.num("97")) and R.bin("<=", v_first, R.num("122"))) then
                            v_first = R.bin("-", v_first, R.num("32"))
                        end
                        do local unused = R.call(P["push_back"], v_cur, R.num("0")) end
                        do local unused = R.call(P["remove"], v_cur, R.bin("-", R.call(P["len"], v_cur), R.num("1"))) end
                        do local unused = R.call(P["push_back"], v_out, R.bin("+", R.dot(R.field(R["Lua"], "string"), "char", v_char, v_first), R.call(P["join"], v_cur, ""))) end
                        v_cur = R.list()
                    end
                else
                    do local unused = R.call(P["push_back"], v_cur, R.dot(R.field(R["Lua"], "string"), "sub", v_sub, v_name, v_j, v_j)) end
                end
                v_j = R.bin("+", v_j, R.num("1"))
            end
            do return R.call(P["join"], v_out, "") end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for repo_alias")
end)
simp_run_add_cli = R.fn("run_add_cli", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{"args"},false,false) then
            local v_args = R.patternArg(A,K,0, "args")
            local v_alias = ""
            local v_kind = ""
            local v_entry = ""
            local v_cdecl = ""
            local v_positional = R.list()
            local v_i = R.num("0")
            while R.bin("<", v_i, R.call(P["len"], v_args)) do
                local v_a = R.get(v_args, v_i)
                if (((((R.bin("==", v_a, "--kind") or R.bin("==", v_a, "-k")) or R.bin("==", v_a, "--entry")) or R.bin("==", v_a, "-e")) or R.bin("==", v_a, "--cdef")) or R.bin("==", v_a, "-c")) then
                    if R.bin(">=", R.bin("+", v_i, R.num("1")), R.call(P["len"], v_args)) then
                        do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", "missing value after ", v_a)) end
                    end
                    local v_val = R.get(v_args, R.bin("+", v_i, R.num("1")))
                    if (R.bin("==", v_a, "--kind") or R.bin("==", v_a, "-k")) then
                        v_kind = v_val
                    elseif (R.bin("==", v_a, "--entry") or R.bin("==", v_a, "-e")) then
                        v_entry = v_val
                    else
                        v_cdecl = v_val
                    end
                    v_i = R.bin("+", v_i, R.num("2"))
                elseif (R.bin("==", v_a, "-h") or R.bin("==", v_a, "--help")) then
                    do local unused = R.call(R["print"], "usage: simpc add [--kind KIND] [--entry FILE] [--cdef DECL] [Alias] REPO@v1.2.3") end
                    do local unused = R.call(P["exit"], R.num("0")) end
                elseif (R.bin(">", R.call(P["len"], v_a), R.num("1")) and R.bin("==", R.dot(R.field(R["Lua"], "string"), "byte", v_byte, v_a, R.num("1")), R.num("45"))) then
                    do local unused = R.call(R.field(_mod1, "fail"), R.bin("+", R.bin("+", "unknown option \"", v_a), "\"")) end
                else
                    do local unused = R.call(P["push_back"], v_positional, v_a) end
                    v_i = R.bin("+", v_i, R.num("1"))
                end
            end
            if R.bin("==", R.call(P["len"], v_positional), R.num("1")) then
                local v_spec = R.call(simp_split_at_version, R.get(v_positional, R.num("0")))
                v_alias = R.call(simp_repo_alias, R.get(v_spec, R.num("0")))
                do local unused = R.call(R.field(_mod9, "project_add_dependency"), ".", v_alias, R.get(v_spec, R.num("0")), R.get(v_spec, R.num("1")), v_kind, v_entry, v_cdecl) end
            elseif R.bin("==", R.call(P["len"], v_positional), R.num("2")) then
                local v_spec = R.call(simp_split_at_version, R.get(v_positional, R.num("1")))
                do local unused = R.call(R.field(_mod9, "project_add_dependency"), ".", R.get(v_positional, R.num("0")), R.get(v_spec, R.num("0")), R.get(v_spec, R.num("1")), v_kind, v_entry, v_cdecl) end
            else
                do local unused = R.call(R.field(_mod1, "fail"), "usage: simpc add [--kind KIND] [--entry FILE] [--cdef DECL] [Alias] REPO@v1.2.3") end
            end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for run_add_cli")
end)
simp_print_help = R.fn("print_help", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            do local unused = R.call(R["print"], "usage: simpc <command> [options]") end
            do local unused = R.call(R["print"], "  simpc [options] INPUT [OUTPUT]   compile a file or project to Lua") end
            do local unused = R.call(R["print"], "  simpc build [options] [INPUT]    build a project or file") end
            do local unused = R.call(R["print"], "  simpc check [--json] [INPUT]     check sources without generating Lua") end
            do local unused = R.call(R["print"], "  simpc init MODULE                create simp.toml") end
            do local unused = R.call(R["print"], "  simpc add [options] [Alias] REPO@v1.2.3") end
            do local unused = R.call(R["print"], "  simpc sync [--locked]            resolve dependencies and write simp.lock") end
            do local unused = R.call(R["print"], "  simpc tidy                       remove unused dependencies") end
            do local unused = R.call(R["print"], "  simpc vendor                     copy locked dependencies into vendor/") end
            do local unused = R.call(R["print"], "  options: -o/--output PATH|-  -b/--bundle  -r/--release  -p/--profile NAME") end
            do local unused = R.call(R["print"], "           -t/--target luajit|lua5.4|lua5.5  -s/--strict  -d/--defer-errors") end
            do local unused = R.call(R["print"], "           -u/--stub-unused  -l/--locked") end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for print_help")
end)
simp_main = R.fn("main", function(...) local A,K=R.args(...)
    do
        local G={}
        if R.patternArgs(A,K,{},false,false) then
            local v_args = R.call(P["cli_args"])
            if R.bin("==", R.call(P["len"], v_args), R.num("0")) then
                do local unused = R.call(simp_print_help) end
                do return R.None end
            end
            local v_cmd = R.get(v_args, R.num("0"))
            if ((R.bin("==", v_cmd, "help") or R.bin("==", v_cmd, "--help")) or R.bin("==", v_cmd, "-h")) then
                do local unused = R.call(simp_print_help) end
                do return R.None end
            end
            if R.bin("==", v_cmd, "build") then
                do local unused = R.call(simp_run_build_cli, R.dot(v_args, "slice", P["slice"], R.num("1"), R.call(P["len"], v_args))) end
                do return R.None end
            end
            if R.bin("==", v_cmd, "check") then
                do local unused = R.call(simp_run_check_cli, R.dot(v_args, "slice", P["slice"], R.num("1"), R.call(P["len"], v_args))) end
                do return R.None end
            end
            if R.bin("==", v_cmd, "serve") then
                do local unused = R.call(R.field(_mod1, "fail"), "serve is not provided by the self-hosted pure Lua compiler") end
                do return R.None end
            end
            if R.bin("==", v_cmd, "init") then
                if R.bin("!=", R.call(P["len"], v_args), R.num("2")) then
                    do local unused = R.call(R.field(_mod1, "fail"), "usage: simpc init MODULE") end
                end
                do local unused = R.call(R.field(_mod9, "project_init"), ".", R.get(v_args, R.num("1"))) end
                do return R.None end
            end
            if R.bin("==", v_cmd, "sync") then
                local v_locked = false
                if R.bin(">", R.call(P["len"], v_args), R.num("2")) then
                    do local unused = R.call(R.field(_mod1, "fail"), "usage: simpc sync [--locked]") end
                end
                if R.bin("==", R.call(P["len"], v_args), R.num("2")) then
                    if (R.bin("!=", R.get(v_args, R.num("1")), "--locked") and R.bin("!=", R.get(v_args, R.num("1")), "-l")) then
                        do local unused = R.call(R.field(_mod1, "fail"), "usage: simpc sync [--locked]") end
                    end
                    v_locked = true
                end
                do local unused = R.call(R.field(_mod9, "project_sync"), ".", v_locked) end
                do return R.None end
            end
            if R.bin("==", v_cmd, "tidy") then
                if R.bin("!=", R.call(P["len"], v_args), R.num("1")) then
                    do local unused = R.call(R.field(_mod1, "fail"), "usage: simpc tidy") end
                end
                do local unused = R.call(R.field(_mod9, "project_tidy"), ".") end
                do return R.None end
            end
            if R.bin("==", v_cmd, "add") then
                do local unused = R.call(simp_run_add_cli, R.dot(v_args, "slice", P["slice"], R.num("1"), R.call(P["len"], v_args))) end
                do return R.None end
            end
            if R.bin("==", v_cmd, "vendor") then
                if R.bin("!=", R.call(P["len"], v_args), R.num("1")) then
                    do local unused = R.call(R.field(_mod1, "fail"), "usage: simpc vendor") end
                end
                do local unused = R.call(R.field(_mod9, "project_vendor"), ".") end
                do return R.None end
            end
            local v_parsed = R.call(simp_parse_compile_args, v_args, false)
            local v_opts = R.get(v_parsed, R.num("0"))
            local v_positional = R.get(v_parsed, R.num("1"))
            local v_output = R.get(v_parsed, R.num("2"))
            if (R.bin("==", R.call(P["len"], v_positional), R.num("2")) and R.bin("==", v_output, "")) then
                do local unused = R.call(simp_compile_input, R.get(v_positional, R.num("0")), R.get(v_positional, R.num("1")), v_opts) end
                do return R.None end
            end
            if R.bin("!=", R.call(P["len"], v_positional), R.num("1")) then
                do local unused = R.call(simp_print_help) end
                do local unused = R.call(P["exit"], R.num("2")) end
                do return R.None end
            end
            local v_input = R.get(v_positional, R.num("0"))
            if R.bin("==", v_output, "") then
                v_output = R.call(simp_output_name, v_input, v_opts)
            elseif ((R.call(R.field(_mod9, "project_is_dir"), v_input) and (not R.get(v_opts, R.num("2")))) and R.bin("!=", v_output, "-")) then
                v_output = R.bin("+", v_output, "/main.lua")
            end
            do local unused = R.call(simp_compile_input, v_input, v_output, v_opts) end
            do return R.None end
            do return R.None end
        end
    end
    error("no matching clause for main")
end)
do local unused = R.call(simp_main) end
