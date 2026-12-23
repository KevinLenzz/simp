local R = {}
do
local unpack = table.unpack or unpack
local function pack(...)
    local n = select('#', ...)
    local t = {n = n}
    for i = 1, n do t[i] = select(i, ...) end
    return t
end
local atoms = {}
function R.atom(name)
    if not atoms[name] then atoms[name] = {kind='Atom', name=name} end
    return atoms[name]
end
function R.list(...)
    local t = {kind='List'}
    local n = select('#', ...)
    for i = 1, n do t[i] = select(i, ...) end
    return t
end
function R.tuple(...)
    local t = {kind='Tuple'}
    local n = select('#', ...)
    for i = 1, n do t[i] = select(i, ...) end
    return t
end
R.None = {kind='None', tag=true}
function R.tag(name, ...)
    local n = select('#', ...)
    if name == 'None' and n == 0 then return R.None end
    local t = {kind=name, tag=true}
    for i = 1, n do t[i] = select(i, ...) end
    return t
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
    if type(o)=='table' and rawget(o,'__crdt') then
        if o.kind=='CodeDoc' and R.crdt_code_get then return R.crdt_code_get(o,k) end
        if o.kind=='SharedMap' and R.crdt_map_get then return R.crdt_map_get(o,k) end
    end
    if type(o)=='string' then
        local i = R.offset(k)
        if i < 1 or i > #o then error('string index out of bounds: '..tostring(k)..' (length '..#o..')') end
        return o:sub(i,i)
    end
    if type(o)=='table' and rawget(o,'entries') then
        local e = o.entries[key(k)]
        if e then return e.value end
        return nil
    end
    if numeric(k) then
        local i = R.offset(k)
        if type(o)=='table' and (rawget(o,'kind')=='List' or rawget(o,'kind')=='Tuple') then
            if i < 1 or i > #o then error('list index out of bounds: '..tostring(k)..' (length '..#o..')') end
        end
        return o[i]
    end
    if type(o)=='table' and type(k)=='table' and k.kind=='Atom' then
        local v=rawget(o,k)
        if v~=nil then return v end
        return o[k.name]
    end
    return o[k]
end
function R.set(o, k, v)
    assert(v ~= nil, 'use None instead of nil')
    if type(o)=='table' and rawget(o,'__crdt') then
        if o.kind=='CodeDoc' and R.crdt_code_put then return R.crdt_code_put(o,k,v) end
        if o.kind=='SharedMap' and R.crdt_map_set then return R.crdt_map_set(o,k,v) end
    end
    if type(o)=='table' and rawget(o,'entries') then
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
    if a == b then return true end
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
    if type(v)=='table' and rawget(v,'__crdt') then
        if v.kind=='CodeDoc' then return '<CodeDoc:'..tostring(v.name)..'>' end
        if v.kind=='StateCell' then return '<StateCell:'..tostring(v.name)..':v'..tostring(v.version)..'>' end
        if v.kind=='SharedMap' then return '<SharedMap:'..tostring(v.name)..'>' end
        if v.kind=='Subscription' then return '<Subscription>' end
        if v.kind=='CodeDocUpdate' or v.kind=='SharedMapUpdate' then return '<'..v.kind..'>' end
    end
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
    if R.serving then io.stderr:write(table.concat(out,' '),'\n')
    else print(table.concat(out,' ')) end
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
    local state = {target = o, index = 0}
    return function()
        state.index = state.index + 1
        local target = state.target
        if target.entries then
            local e = target.order[state.index]
            if e then return R.tuple(e.key, e.value) end
            return nil
        end
        return target[state.index]
    end
end
function R.enumerate(o,start)
    return R.generator(function(emit)
        local i=start or 0
        for x in R.iter(o) do emit(R.tuple(i,x)); i=i+1 end
    end)
end
local function range_int(v, label)
    if not R.numeric(v) then error(label .. ' must be an integer', 0) end
    if string.find(R.numberKey(v), '.', 1, true) then error(label .. ' must be an integer', 0) end
    return v
end
local function range_build(first, last, step)
    first = range_int(first, 'range start')
    last = range_int(last, 'range stop')
    step = range_int(step, 'range step')
    if R.compare(step, 0) <= 0 then error('range step must be a positive integer', 0) end
    local out = R.list()
    local cmp = R.compare(first, last)
    if cmp == 0 then return out end
    local up = cmp < 0
    local signed = step
    if not up then signed = R.neg(step) end
    local cur = first
    while (up and R.compare(cur, last) < 0) or ((not up) and R.compare(cur, last) > 0) do
        out[#out+1] = cur
        cur = R.arith('+', cur, signed)
    end
    return out
end
function R.range(first,last,step)
    if last == nil then first, last = 0, first end
    if step == nil then step = 1 end
    return range_build(first, last, step)
end
local function range_expr_build(start, stop, dir, start_open, end_open)
    start = range_int(start, 'range start')
    stop = range_int(stop, 'range stop')
    if dir ~= 0 and dir ~= 1 and dir ~= 2 then error('invalid range direction', 0) end
    local up = true
    if dir == 2 then
        up = false
    elseif dir == 0 then
        up = R.compare(start, stop) <= 0
    end
    local cur = start
    if start_open then
        if up then cur = R.arith('+', cur, 1) else cur = R.arith('-', cur, 1) end
    end
    local out = R.list()
    local step = 1
    if not up then step = -1 end
    while true do
        local c = R.compare(cur, stop)
        if up then
            if end_open then
                if c >= 0 then break end
            else
                if c > 0 then break end
            end
        else
            if end_open then
                if c <= 0 then break end
            else
                if c < 0 then break end
            end
        end
        out[#out+1] = cur
        cur = R.arith('+', cur, step)
    end
    return out
end
function R.range_expr(start, stop, dir, start_open, end_open)
    return range_expr_build(start, stop, dir, start_open, end_open)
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
    return R.erase_slice(a,i,j)
end
function R.erase_slice(a,i,j)
    local first=bound(a,i)
    local last=j
    if last==nil then last=first+1 end
    last=bound(a,last)
    assert(last>=first,'reversed erase range')
    R.reserve(a,#a)
    for p=first+1,#a do a[p]=a[p+last-first] end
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
local function slice_is_seq(v)
    return type(v)=='string' or (type(v)=='table' and rawget(v,'kind')=='List')
end
local function slice_number(v, label)
    if v == nil or v == R.None then return nil end
    if not R.numeric(v) then error('slice '..label..' must be an integer', 0) end
    local n = tonumber(R.numberKey(v))
    if not n or n ~= n or n == math.huge or n == -math.huge or n % 1 ~= 0 then
        error('slice '..label..' must be an integer', 0)
    end
    return n
end
local function slice_element(v, idx)
    if type(v)=='string' then return string.sub(v, idx + 1, idx + 1) end
    return v[idx + 1]
end
function R.slice_get(base, ...)
    local argc = select('#', ...)
    if argc < 4 or argc % 4 ~= 0 then error('slice expects at least one dimension', 0) end
    local args = {}
    for i = 1, argc do args[i] = select(i, ...) end
    local dims = {}
    local d = 1
    while d <= argc do
        dims[#dims+1] = {scalar = args[d], a = args[d+1], b = args[d+2], c = args[d+3]}
        d = d + 4
    end
    local function apply(value, di)
        local dim = dims[di]
        if not slice_is_seq(value) then
            error('cannot index value of type '..type(value), 0)
        end
        if dim.scalar then
            local idx = slice_number(dim.a, 'index')
            if idx == nil then error('slice index cannot be None', 0) end
            local n = #value
            if idx < 0 then idx = idx + n end
            if idx < 0 or idx >= n then error('index out of bounds: '..tostring(idx)..' (length '..tostring(n)..')', 0) end
            local picked = slice_element(value, idx)
            if di == #dims then return picked end
            return apply(picked, di + 1)
        end
        local start = slice_number(dim.a, 'start')
        local stop = slice_number(dim.b, 'stop')
        local step = slice_number(dim.c, 'step')
        if step == nil then step = 1 end
        if step == 0 then error('slice step cannot be zero', 0) end
        local n = #value
        local first = start
        local last = stop
        if step > 0 then
            if first == nil then first = 0
            else
                if first < 0 then first = first + n end
                if first < 0 then first = 0 elseif first > n then first = n end
            end
            if last == nil then last = n
            else
                if last < 0 then last = last + n end
                if last < 0 then last = 0 elseif last > n then last = n end
            end
        else
            if first == nil then first = n - 1
            else
                if first < 0 then first = first + n end
                if first < 0 then first = -1 elseif first >= n then first = n - 1 end
            end
            if last == nil then last = -1
            else
                if last < 0 then last = last + n end
                if last < 0 then last = -1 elseif last >= n then last = n - 1 end
            end
        end
        local out = nil
        if type(value)=='string' then out = '' else out = R.list() end
        local i = first
        while (step > 0 and i < last) or (step < 0 and i > last) do
            local picked = slice_element(value, i)
            if di < #dims then picked = apply(picked, di + 1) end
            if type(out)=='string' then out = out .. picked else out[#out+1] = picked end
            i = i + step
        end
        return out
    end
    return apply(base, 1)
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
local vm_node_id = 'local'
local vm_root = nil
local vm_actor_defs = {}
local vm_send_envelope = nil
local vm_poll_once = nil
local vm_pending = {}
local vm_seq = 0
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
    if kind=='Atom' or kind=='None' or kind=='Pid' or kind=='RemotePid' then return v end
    if kind=='CodeDoc' or kind=='SharedMap' or kind=='Subscription' or kind=='CodeDocUpdate' or kind=='SharedMapUpdate' or kind=='StateCell' then return v end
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
        if pid.node ~= nil and pid.node ~= vm_node_id then return nil end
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
        if env.remote_reply and vm_send_envelope then
            pcall(vm_send_envelope, env.remote_reply.node, R.map('', {
                'kind','reply','request_id',env.remote_reply.request_id,
                'ok',false,'error',reason
            }))
        end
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
            local copied_ok, copied=pcall(actor_copy,value)
            if reply then
                if copied_ok then actor_reply(reply,R.Ok(copied))
                else actor_reply(reply,R.Err(actor_error_text(copied))) end
            end
            if env.remote_reply and vm_send_envelope then
                local sent_ok = true
                local sent_err = nil
                if copied_ok then
                    sent_ok = pcall(vm_send_envelope, env.remote_reply.node, R.map('', {
                        'kind','reply','request_id',env.remote_reply.request_id,
                        'ok',true,'value',copied
                    }))
                    if not sent_ok then sent_err = 'remote reply failed' end
                else
                    sent_ok = pcall(vm_send_envelope, env.remote_reply.node, R.map('', {
                        'kind','reply','request_id',env.remote_reply.request_id,
                        'ok',false,'error',actor_error_text(copied)
                    }))
                end
            end
        else
            local reason=actor_error_text(value)
            if reply then actor_reply(reply,R.Err(reason)) end
            if env.remote_reply and vm_send_envelope then
                pcall(vm_send_envelope, env.remote_reply.node, R.map('', {
                    'kind','reply','request_id',env.remote_reply.request_id,
                    'ok',false,'error',reason
                }))
            end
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
    local pid={kind='Pid',id=next_actor_id,node=vm_node_id}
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
    if type(pid)=='table' and pid.kind=='RemotePid' then
        vm_send_envelope(pid.node, R.map('', {
            'kind','send','actor',pid.id,'msg',actor_copy(v)
        }))
        return R.None
    end
    local a=resolve_actor(pid)
    assert(a,'actor is not running')
    actor_deliver(a,{__request=false,msg=actor_copy(v)})
    return R.None
end
function R.ask(pid, msg)
    assert(type(pid)=='table' and (pid.kind=='Pid' or pid.kind=='RemotePid'),'ask expects an actor Pid')
    if pid.kind=='RemotePid' then
        vm_seq = vm_seq + 1
        local request_id = vm_node_id .. ':' .. tostring(vm_seq)
        local pending = {ready=false}
        vm_pending[request_id] = pending
        vm_send_envelope(pid.node, R.map('', {
            'kind','ask','from',vm_node_id,'request_id',request_id,'actor',pid.id,'msg',actor_copy(msg)
        }))
        while not pending.ready do
            vm_poll_once()
            if current then
                coroutine.yield()
            elseif tasks.first then
                tick()
            else
                R.vm_sleep(0.01)
            end
        end
        vm_pending[request_id] = nil
        if pending.ok then return R.Ok(pending.value) end
        return R.Err(pending.error or R.atom('stopped'))
    end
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
    return type(v)=='table' and (v.kind=='Pid' or v.kind=='RemotePid')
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
-- ---- Distributed VM: file-backed location-transparent actors ----
local vm_out_seq = 0
local function vm_valid_node(name)
    return type(name) == 'string' and name:match('^[%w_%-]+$') ~= nil
end
local function vm_sleep(seconds)
    local ok, ffi = pcall(require, 'ffi')
    if ok then
        pcall(ffi.cdef, 'int usleep(unsigned int);')
        if ffi.C and ffi.C.usleep then
            pcall(ffi.C.usleep, math.floor(seconds * 1000000))
            return
        end
    end
    if type(os) == 'table' and os.execute then
        if pcall(os.execute, 'sleep ' .. tostring(seconds)) then return end
    end
    local t = os.clock()
    while os.clock() - t < seconds do end
end
R.vm_sleep = vm_sleep

local function vm_q(s)
    return string.format('%q', s)
end
local function vm_encode(v, seen)
    local t = type(v)
    if t == 'nil' then return 'R.None' end
    if t == 'boolean' then return tostring(v) end
    if t == 'number' then return tostring(v) end
    if t == 'string' then return vm_q(v) end
    if t ~= 'table' then error('cannot serialize ' .. t .. ' to distributed VM', 0) end
    if v == R.None then return 'R.None' end
    if R.numeric and R.numeric(v) then return 'R.num(' .. vm_q(R.numberKey(v)) .. ')' end
    local kind = rawget(v, 'kind')
    if kind == 'Atom' then return 'R.atom(' .. vm_q(v.name) .. ')' end
    if kind == 'Pid' then
        return 'R.vm_local_pid(' .. vm_q(tostring(v.node or vm_node_id)) .. ',' .. tostring(v.id) .. ')'
    end
    if kind == 'RemotePid' then
        return 'R.vm_remote_pid(' .. vm_q(v.node) .. ',' .. tostring(v.id) .. ')'
    end
    if rawget(v, '__crdt') then error('cannot serialize shared CRDT handle to distributed VM', 0) end
    if kind == 'Fn' or type(v) == 'function' then error('cannot serialize function to distributed VM', 0) end
    seen = seen or {}
    if seen[v] then error('cannot serialize cyclic value to distributed VM', 0) end
    seen[v] = true
    local out
    if kind == 'List' then
        local parts = {}
        for i = 1, #v do parts[i] = vm_encode(v[i], seen) end
        out = 'R.list(' .. table.concat(parts, ',') .. ')'
    elseif kind == 'Tuple' then
        local parts = {}
        for i = 1, #v do parts[i] = vm_encode(v[i], seen) end
        out = 'R.tuple(' .. table.concat(parts, ',') .. ')'
    elseif v.entries then
        local parts = {}
        for _, e in ipairs(v.order) do
            parts[#parts + 1] = vm_encode(e.key, seen)
            parts[#parts + 1] = vm_encode(e.value, seen)
        end
        out = 'R.map(' .. vm_q(kind == 'Map' and '' or tostring(kind)) .. ',{' .. table.concat(parts, ',') .. '})'
    elseif kind and v.tag == true then
        local parts = {}
        for i = 1, #v do parts[i] = vm_encode(v[i], seen) end
        out = 'R.tag(' .. vm_q(tostring(kind)) .. (parts and #parts > 0 and (',' .. table.concat(parts, ',')) or '') .. ')'
    else
        error('cannot serialize value of kind ' .. tostring(kind) .. ' to distributed VM', 0)
    end
    seen[v] = nil
    return out
end
local function vm_decode(text)
    local loader = loadstring or load
    local chunk
    if setfenv then
        chunk = assert(loader('return ' .. text))
        setfenv(chunk, {R = R})
        return chunk()
    else
        chunk = assert(loader('return ' .. text, '=simp-vm', 't', {R = R}))
        return chunk()
    end
end
R.vm_local_pid = function(node, id)
    return {kind = 'Pid', id = id, node = node}
end
R.vm_remote_pid = function(node, id)
    return {kind = 'RemotePid', id = id, node = node}
end

local function vm_inbox(node)
    return vm_root .. '/' .. node .. '/inbox'
end

vm_send_envelope = function(target, env)
    assert(vm_root, 'distributed VM is not configured; call VM.configure(node_id, root_dir)')
    target = tostring(target)
    assert(vm_valid_node(vm_node_id), 'invalid local VM node id: ' .. tostring(vm_node_id))
    assert(vm_valid_node(target), 'invalid target VM node id: ' .. tostring(target))
    local dir = vm_inbox(target)
    R.make_dir(dir)
    vm_out_seq = vm_out_seq + 1
    local text = vm_encode(env)
    local base = string.format('msg_%012d_%s_%d', vm_out_seq, vm_node_id, os.time())
    local tmp = dir .. '/.' .. base .. '.tmp'
    local final = dir .. '/' .. base .. '.msg'
    local f, err = io.open(tmp, 'wb')
    if not f then error('cannot write VM message: ' .. tostring(err), 0) end
    f:write(text)
    f:close()
    local ok, rename_err = os.rename(tmp, final)
    if not ok then
        os.remove(tmp)
        error('cannot deliver VM message: ' .. tostring(rename_err), 0)
    end
    return R.None
end

local function vm_wait_pending(pending)
    while not pending.ready do
        if vm_poll_once then vm_poll_once() end
        if current then
            coroutine.yield()
        elseif tasks.first then
            tick()
        else
            vm_sleep(0.01)
        end
    end
end

local function vm_dispatch(env)
    local kind = R.get(env, 'kind')
    if kind == 'send' then
        local actor = actors[R.get(env, 'actor')]
        if actor then
            actor_deliver(actor, {__request = false, msg = R.get(env, 'msg')})
        end
        return
    end
    if kind == 'ask' then
        local actor = actors[R.get(env, 'actor')]
        local from_node = R.get(env, 'from')
        local request_id = R.get(env, 'request_id')
        if not actor then
            pcall(vm_send_envelope, from_node, R.map('', {
                'kind','reply','request_id',request_id,'ok',false,'error',R.atom('stopped')
            }))
            return
        end
        actor_deliver(actor, {
            __request = true,
            msg = R.get(env, 'msg'),
            remote_reply = {node = from_node, request_id = request_id}
        })
        return
    end
    if kind == 'reply' then
        local pending = vm_pending[R.get(env, 'request_id')]
        if pending then
            pending.ready = true
            pending.ok = R.get(env, 'ok') == true
            if pending.ok then
                pending.value = R.get(env, 'value')
            else
                pending.error = R.get(env, 'error')
            end
        end
        return
    end
    if kind == 'spawn' then
        local from_node = R.get(env, 'from')
        local request_id = R.get(env, 'request_id')
        local actor_name = tostring(R.get(env, 'actor'))
        local def = vm_actor_defs[actor_name]
        if not def then
            pcall(vm_send_envelope, from_node, R.map('', {
                'kind','reply','request_id',request_id,'ok',false,
                'error',R.atom('unknown_actor')
            }))
            return
        end
        local args_list = R.get(env, 'args')
        local vals = {}
        for i = 1, #args_list do vals[i] = args_list[i] end
        local ok, result = pcall(spawn_actor, def, nil, pack(unpack(vals, 1, #vals)))
        if ok then
            pcall(vm_send_envelope, from_node, R.map('', {
                'kind','reply','request_id',request_id,'ok',true,'value',result.id
            }))
        else
            pcall(vm_send_envelope, from_node, R.map('', {
                'kind','reply','request_id',request_id,'ok',false,
                'error',tostring(result)
            }))
        end
        return
    end
end

vm_poll_once = function()
    if not vm_root then return 0 end
    local dir = vm_inbox(vm_node_id)
    local names = R.list_dir(dir)
    local count = 0
    for i = 1, #names do
        local name = names[i]
        if name:sub(-4) == '.msg' then
            local path = dir .. '/' .. name
            local f = io.open(path, 'rb')
            if f then
                local text = f:read('*a')
                f:close()
                os.remove(path)
                local ok, env = pcall(vm_decode, text)
                if ok then
                    local dispatched = pcall(vm_dispatch, env)
                    if not dispatched then
                        io.stderr:write('simp vm: failed to dispatch message ' .. name .. '\n')
                    end
                else
                    io.stderr:write('simp vm: invalid message ' .. name .. ': ' .. tostring(env) .. '\n')
                end
                count = count + 1
            end
        end
    end
    return count
end

R.vm_configure = function(node, root)
    if type(node) == 'table' and node.kind == 'Atom' then node = node.name end
    assert(vm_valid_node(node), 'invalid VM node id: ' .. tostring(node))
    assert(type(root) == 'string' and root ~= '', 'VM.configure expects a root directory')
    vm_node_id = node
    vm_root = root
    R.make_dir(vm_inbox(node))
    return node
end
R.vm_current = function() return vm_node_id end
R.vm_register_actor = function(name, def)
    if type(name) == 'table' and name.kind == 'Atom' then name = name.name end
    assert(type(name) == 'string' and name ~= '', 'actor registration name must be a string or atom')
    vm_actor_defs[name] = def
    return R.None
end
R.vm_spawn = function(node, actor_name, ...)
    if type(node) == 'table' and node.kind == 'Atom' then node = node.name end
    if type(actor_name) == 'table' and actor_name.kind == 'Atom' then actor_name = actor_name.name end
    node = tostring(node)
    actor_name = tostring(actor_name)
    if node == vm_node_id then
        local def = vm_actor_defs[actor_name]
        assert(def, 'unknown actor definition: ' .. actor_name)
        return spawn_actor(def, nil, pack(...))
    end
    local n = select('#', ...)
    local args_list = R.list()
    for i = 1, n do args_list[i] = actor_copy((select(i, ...))) end
    vm_seq = vm_seq + 1
    local request_id = vm_node_id .. ':' .. tostring(vm_seq)
    local pending = {ready = false}
    vm_pending[request_id] = pending
    vm_send_envelope(node, R.map('', {
        'kind','spawn','from',vm_node_id,'request_id',request_id,
        'actor',actor_name,'args',args_list
    }))
    vm_wait_pending(pending)
    vm_pending[request_id] = nil
    if not pending.ok then error('remote spawn failed: ' .. R.str(pending.error or R.atom('failed')), 0) end
    return {kind = 'RemotePid', node = node, id = pending.value}
end
R.vm_poll = function() return vm_poll_once() end
R.vm_serve = function(stop_path)
    assert(vm_root, 'distributed VM is not configured; call VM.configure(node_id, root_dir)')
    local stop = nil
    if stop_path == nil or stop_path == R.None then
        stop = vm_root .. '/STOP_' .. vm_node_id
    elseif type(stop_path) == 'string' then
        stop = stop_path
    end
    while not (stop and R.path_exists(stop)) do
        vm_poll_once()
        while tasks.first do tick() end
        vm_sleep(0.02)
    end
    vm_poll_once()
    while tasks.first do tick() end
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
    local num_mt = {}
    local function num_trim(s)
        local i = s:find('[^0]')
        return i and s:sub(i) or '0'
    end

    local function num_pad(s, n)
        if s == '0' or n == 0 then return s end
        return s .. string.rep('0', n)
    end

    local function num_make(sign, digits, scale)
        digits = num_trim(digits)
        if digits == '0' then return 0 end
        if scale < 0 then
            digits, scale = num_pad(digits, -scale), 0
        elseif scale > 0 then
            local last = #digits
            while scale > 0 and digits:byte(last) == 48 do
                last, scale = last - 1, scale - 1
            end
            digits = digits:sub(1, last)
        end
        if scale == 0 and #digits <= 14 then return sign * tonumber(digits) end
        return setmetatable({sign = sign, digits = digits, scale = scale}, num_mt)
    end

    function R.num(s)
        if type(s) ~= 'string' then error('expected numeric string') end
        if #s<=14 and s:match('^%d+$') then return tonumber(s) end
        local body, exp = s:match('^([+-]?[%d.]+)[eE]([+-]?%d+)$')
        local prefix, whole, frac = (body or s):match('^([+-]?)(%d*)%.?(%d*)$')
        if not prefix or whole .. frac == '' then error('invalid number: ' .. s) end
        exp = tonumber(exp or '0')
        if exp < -1000000 or exp > 1000000 then error('decimal exponent out of range') end
        return num_make(prefix == '-' and -1 or 1, whole .. frac, #frac - exp)
    end

    function R.numeric(v)
        if type(v) == 'number' then return v > -math.huge and v < math.huge end
        return type(v) == 'table' and getmetatable(v) == num_mt
    end

    -- LuaJIT's tostring uses 14 significant digits and truncates doubles.
    -- Pick the shortest 14..17 digit representation that round-trips exactly.
    local function num_double_string(v)
        for p = 14, 17 do
            local s = string.format('%.' .. p .. 'g', v)
            if tonumber(s) == v then return s end
        end
        return string.format('%.17g', v)
    end

    local function num_parts(v)
        if not R.numeric(v) then error('expected finite number') end
        if type(v) == 'table' then return v.sign, v.digits, v.scale end
        if v == 0 then return 1, '0', 0 end
        if v % 1 ~= 0 then return num_parts(R.num(num_double_string(v))) end
        local s = math.type and math.type(v) == 'integer' and tostring(v) or string.format('%.0f', v)
        if v < 0 then return -1, s:sub(2), 0 end
        return 1, s, 0
    end

    function R.numberKey(v)
        local sign, d, k = num_parts(v)
        if k >= #d then
            d = '0.' .. string.rep('0', k - #d) .. d
        elseif k > 0 then
            d = d:sub(1, #d-k) .. '.' .. d:sub(#d-k+1)
        end
        return (sign < 0 and '-' or '') .. d
    end

    local function num_cmp(a, b)
        if #a ~= #b then return #a < #b and -1 or 1 end
        if a == b then return 0 end
        return a < b and -1 or 1
    end

    local function num_align(a, i, b, j)
        local k = math.max(i, j)
        return num_pad(a, k-i), num_pad(b, k-j), k
    end

    function R.compare(x, y)
        if type(x)=='number' and type(y)=='number' and x%1==0 and y%1==0 then
            return x==y and 0 or x<y and -1 or 1
        end
        local s, a, i = num_parts(x)
        local t, b, j = num_parts(y)
        if s ~= t then return s end
        return s * num_cmp(num_align(a, i, b, j))
    end

    function R.neg(x)
        local s, a, i = num_parts(x)
        return num_make(-s, a, i)
    end

    -- Compute a + direction*b, with a >= b for subtraction.
    local function num_combine(a, b, direction)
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
        return num_trim(table.concat(out))
    end

    -- Base 10^6 keeps each multiply-accumulate below 2^53 on LuaJIT.
    local function num_chunks(d)
        local v = {}
        for i = #d, 1, -6 do v[#v+1] = tonumber(d:sub(math.max(1, i-5), i)) end
        return v
    end

    local function num_mul(a, b)
        if a == '0' or b == '0' then return '0' end
        local x, y, out = num_chunks(a), num_chunks(b), {}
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
        return num_trim(table.concat(text))
    end

    local function num_div_small(s, d)
        local out, rem = {}, 0
        for i = 1, #s do
            local cur = rem * 10 + (s:byte(i) - 48)
            local q = math.floor(cur / d)
            rem = cur - q * d
            if #out > 0 or q > 0 then out[#out+1] = string.char(48 + q) end
        end
        if #out == 0 then return '0', rem end
        return table.concat(out), rem
    end

    -- Return the exact number of fractional digits when b has only factors
    -- 2 and 5, or nil when the quotient is a repeating decimal.
    local function num_terminating_places(b)
        local twos, fives = 0, 0
        while true do
            local last = b:byte(#b)
            if last % 2 == 0 then
                b = num_div_small(b, 2)
                twos = twos + 1
            else
                break
            end
        end
        while true do
            local last = b:byte(#b)
            if last == 48 or last == 53 then
                b = num_div_small(b, 5)
                fives = fives + 1
            else
                break
            end
        end
        if b == '1' then return math.max(twos, fives) end
        return nil
    end

    local function num_divide(a, b, fractional)
        if b == '0' then error('division by zero') end
        local multiples = {[0] = '0', b}
        for n = 2, 9 do multiples[n] = num_combine(multiples[n-1], b, 1) end
        local rem, out = '0', {}
        local function step(d)
            rem = num_trim(rem .. d)
            local n = 9
            while num_cmp(rem, multiples[n]) < 0 do n = n-1 end
            if n > 0 then rem = num_combine(rem, multiples[n], -1) end
            out[#out+1] = string.char(48+n)
        end
        for p = 1, #a do step(a:sub(p,p)) end
        local q = num_trim(table.concat(out))
        if not fractional or rem == '0' then return q, rem, 0 end

        -- Terminating decimal results are generated until the exact remainder
        -- becomes zero; they never pass through the repeating-decimal guard.
        local exact_places = num_terminating_places(b)
        if exact_places then
            out = {}
            while rem ~= '0' and #out < exact_places do step('0') end
            if rem ~= '0' then error('internal terminating division error') end
            local frac = table.concat(out)
            return q .. frac, rem, #frac
        end

        -- Non-terminating quotients cannot be represented by a finite decimal.
        -- Generate enough digits to truncate to 34 significant digits.
        local limit = math.max(4*#b, #b+34)
        out = {}
        while rem ~= '0' and #out < limit do step('0') end
        local frac = table.concat(out)
        if #q > 34 then return num_pad(q:sub(1,34), #q-34), rem, 0 end
        local places = q == '0' and frac:find('[^0]')+33 or 34-#q
        frac = frac:sub(1, places)
        return q .. frac, rem, #frac
    end

    local function num_power(x, sign, exponent, scale)
        if scale ~= 0 then error('expected integer exponent') end
        if exponent == '0' then return 1 end
        if R.compare(x, 0) == 0 then
            if sign < 0 then error('division by zero') end
            return 0
        end
        if R.compare(x, 1) == 0 then return 1 end
        if R.compare(x, -1) == 0 then return exponent:byte(-1)%2 == 0 and 1 or -1 end
        local n = tonumber(exponent)
        if n > 9007199254740991 then error('num_power exponent out of range') end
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
        -- Source offsets stay within num_make's exact small integer representation.
        if type(x)=='number' and type(y)=='number' and x>-1e12 and x<1e12 and y>-1e12 and y<1e12
            and x%1==0 and y%1==0 then
            if op=='+' then return x+y end
            if op=='-' then return x-y end
        end
        local s, a, i = num_parts(x)
        local t, b, j = num_parts(y)
        if op == '*' then return num_make(s*t, num_mul(a,b), i+j) end
        if op == '^' or op == '**' then return num_power(x, t, b, j) end
        local k
        a, b, k = num_align(a, i, b, j)
        if op == '+' or op == '-' then
            if op == '-' then t = -t end
            if s == t then return num_make(s, num_combine(a,b,1), k) end
            if num_cmp(a,b) < 0 then return num_make(t, num_combine(b,a,-1), k) end
            return num_make(s, num_combine(a,b,-1), k)
        end
        if op == '/' or op == '//' or op == '%' then
            local q, r, places = num_divide(a, b, op == '/')
            if op == '/' then return num_make(s*t, q, places) end
            if s ~= t and r ~= '0' then
                q, r = num_combine(q,'1',1), num_combine(b,r,-1)
            end
            if op == '%' then return num_make(t, r, k) end
            return num_make(s*t, q, 0)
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
        local s,a,k = num_parts(x)
        if k == 0 then return num_make(s,a,0) end
        if #a <= k then return s < 0 and -1 or 0 end
        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)
        local v = num_make(s,whole,0)
        if s < 0 and frac:find('[^0]') then return R.arith('-',v,1) end
        return v
    end
    function R.ceil(x)
        local s,a,k = num_parts(x)
        if k == 0 then return num_make(s,a,0) end
        if #a <= k then return s > 0 and 1 or 0 end
        local whole, frac = a:sub(1,#a-k), a:sub(#a-k+1)
        local v = num_make(s,whole,0)
        if s > 0 and frac:find('[^0]') then return R.arith('+',v,1) end
        return v
    end
    function R.round(x)
        local s,a,k = num_parts(x)
        if k == 0 then return num_make(s,a,0) end
        local whole = #a > k and a:sub(1,#a-k) or '0'
        local frac = #a > k and a:sub(#a-k+1) or string.rep('0',k-#a)..a
        local v = num_make(1,whole,0)
        if frac:byte(1) >= 53 then v = R.arith('+',v,1) end
        if s < 0 then return R.neg(v) end
        return v
    end
    function R.gcd(a,b)
        local _,_,ka = num_parts(a); local _,_,kb = num_parts(b)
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
    -- Exact integer floor square root for unsigned decimal digit strings.
    local function num_isqrt_floor(n)
        if n == '0' then return '0' end
        local x = '1' .. string.rep('0', math.ceil(#n / 2))
        while true do
            local q = num_divide(n, x, false)
            local y = num_div_small(num_combine(x, q, 1), 2)
            if num_cmp(y, x) >= 0 then return x end
            x = y
        end
    end

    function R.sqrt(x)
        local cmp0 = R.compare(x, 0)
        if cmp0 < 0 then error('sqrt of negative number') end
        if cmp0 == 0 then return 0 end
        local _, digits, scale = num_parts(x)
        if scale % 2 == 1 then
            digits = digits .. '0'
            scale = scale + 1
        end
        local root_scale = math.floor(scale / 2)
        local root = num_isqrt_floor(digits)
        if num_mul(root, root) == digits then
            return num_make(1, root, root_scale)
        end
        -- Non-square roots are irrational; return 34 significant digits,
        -- matching the default precision used for repeating divisions.
        local exponent = #digits - 1 - scale
        local root_exponent = math.floor(exponent / 2)
        local out_scale = 33 - root_exponent
        if out_scale >= 0 then
            local extra = out_scale - root_scale
            if extra >= 0 then
                local scaled = digits
                if extra > 0 then scaled = digits .. string.rep('0', 2 * extra) end
                local approx = num_isqrt_floor(scaled)
                return num_make(1, approx, out_scale)
            end
            local drop = -extra
            local approx = '0'
            if #root > drop then approx = root:sub(1, #root - drop) end
            return num_make(1, approx, out_scale)
        end
        local drop = root_scale - out_scale
        local approx = '0'
        if #root > drop then approx = root:sub(1, #root - drop) end
        return num_make(1, approx, out_scale)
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
    function R.random()
        return R.num(num_double_string(math.random()))
    end
    function R.random_int(lo,hi)
        local _, _, kl = num_parts(lo)
        local _, _, kh = num_parts(hi)
        assert(kl == 0 and kh == 0, 'random_int expects integer bounds')
        local diff = R.arith('-', hi, lo)
        if R.compare(diff, 0) < 0 then error('invalid random range') end
        local count = R.arith('+', diff, 1)
        if R.compare(count, 1) == 0 then return lo end
        local max_value = R.arith('-', count, 1)
        local _, max_digits, max_scale = num_parts(max_value)
        assert(max_scale == 0, 'invalid random range')
        local width = #max_digits
        local candidate = '0'
        while true do
            local chunks = {}
            local remaining = width
            while remaining > 0 do
                local take = math.min(6, remaining)
                local limit = 10 ^ take - 1
                local part = tostring(math.random(0, limit))
                if #part < take then part = string.rep('0', take - #part) .. part end
                chunks[#chunks + 1] = part
                remaining = remaining - take
            end
            candidate = table.concat(chunks)
            if num_cmp(candidate, max_digits) <= 0 then break end
        end
        return R.arith('+', lo, R.num(candidate))
    end
    function R.random_seed(seed)
        local sign, digits, scale = num_parts(seed)
        assert(scale == 0, 'random_seed expects an integer')
        local modulus = 2147483647
        local v = 0
        for i = 1, #digits do
            v = (v * 10 + (digits:byte(i) - 48)) % modulus
        end
        if sign < 0 and v ~= 0 then v = modulus - v end
        math.randomseed(v)
        return R.None
    end

    num_mt.__tostring, num_mt.__unm = R.numberKey, R.neg
    num_mt.__eq = function(a,b) return R.compare(a,b) == 0 end
    num_mt.__lt = function(a,b) return R.compare(a,b) < 0 end
    num_mt.__le = function(a,b) return R.compare(a,b) <= 0 end
    for name, op in pairs({__add='+', __sub='-', __mul='*', __div='/', __idiv='//', __mod='%', __pow='^'}) do
        num_mt[name] = function(a,b) return R.arith(op,a,b) end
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
    local wrapped=setmetatable({kind='Fn',fn=R.catch(fn),[nameKey]=name,[docKey]=doc or R.None,[wrappedKey]=R.None}, callable)
    rawset(wrapped,'__impl',fn)
    return wrapped
end
R.FunTools = {__module=true}
function R.FunTools.wraps(original)
    return function(wrapper)
        if type(wrapper)=='function' then wrapper=R.fn(original[nameKey],wrapper) end
        wrapper[nameKey],wrapper[docKey],wrapper[wrappedKey] = original[nameKey],original[docKey],original
        return wrapper
    end
end
-- Adapt values crossing from Simp into embedded Lua/native libraries. Simp's
-- exact numeric tables and wrapped collections become plain Lua values.
local function lua_argument(v, depth)
    if type(v)=='table' and R.numeric(v) then return tonumber(R.numberKey(v)) end
    if type(v)=='table' and v.kind=='Fn' then
        return function(...) return R.call(v,...) end
    end
    if depth >= 12 then return v end
    if type(v)=='table' and (v.kind=='List' or v.kind=='Tuple') then
        local out={}
        for i=1,#v do out[i]=lua_argument(v[i],depth+1) end
        return out
    end
    if type(v)=='table' and v.entries then
        local out={}
        for _,e in ipairs(v.order) do
            local k=e.key
            if type(k)=='table' and k.kind=='Atom' then k=k.name end
            if type(k)=='string' or type(k)=='number' or type(k)=='boolean' then
                out[k]=lua_argument(e.value,depth+1)
            end
        end
        return out
    end
    return v
end

local function lua_arguments(...)
    local n=select('#',...)
    if n==0 then return end
    local a={}
    for i=1,n do a[i]=lua_argument(select(i,...),0) end
    return unpack(a,1,n)
end

local lua_functions=setmetatable({},{__mode='k'})
function R.lua_function(fn)
    if type(fn)=='function' then
        local cached=lua_functions[fn]
        if cached then return cached end
        local wrapped=function(...) return fn(lua_arguments(...)) end
        lua_functions[fn]=wrapped
        return wrapped
    end
    return function(...) return fn(lua_arguments(...)) end
end

-- Preserve Lua metatables (including __index constants) without exposing raw
-- module tables to Simp's scalar-table model.
function R.lua_module(value)
    if type(value)=='function' then value={default=value} end
    if value==nil or value==true then value={} end
    if type(value)=='table' and rawget(value,'__module') then return value end
    assert(type(value)=='table', 'Lua module must return a table or function')
    local proxy={__module=true}
    local fields={}
    setmetatable(proxy,{__index=function(_,k)
        if k=='__module' then return true end
        local field=value[k]
        if field==nil then return nil end
        local kind=type(field)
        if kind=='function' or (kind=='cdata' and tostring(field):find('(*)',1,true)~=nil) then
            local cached=fields[k]
            if cached and cached.raw==field then return cached.fn end
            local wrapped=R.lua_function(field)
            fields[k]={raw=field,fn=wrapped}
            return wrapped
        end
        return field
    end})
    return proxy
end

function R.field(v,name)
    if type(v)=='table' then
        if rawget(v,'__module') then
            assert(v[name]~=nil,'unknown field: '..name)
            return v[name]
        end
        return R.get(v,R.atom(name))
    end
    if type(v)=='cdata' or type(v)=='userdata' then
        return v[name]
    end
    return R.get(v,R.atom(name))
end
function R.dot(receiver,name,fallback,...)
    if receiver==R.C then return R.call(R.C[name],...) end
    if type(receiver)=='table' and rawget(receiver,'__crdt') then
        local methods = R.crdt_methods and R.crdt_methods[receiver.kind]
        local fn = methods and methods[name]
        if fn then return R.call(fn,receiver,...) end
        error('unknown '..tostring(receiver.kind)..' method: '..tostring(name),0)
    end
    if type(receiver)=='table' and rawget(receiver,'__module') then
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
        if op=='+' then return a..b end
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
R.editor_buffers = {}
function R.read_file(path)
    if R.editor_buffers[path] then return R.Ok(R.editor_buffers[path]) end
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
    if R.serving then error('compiler stopped while checking document') end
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
        local args = {}
        local n = select('#', ...)
        for i = 1, n do args[i] = select(i, ...) end
        for i=1,n do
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
R.Lua.embedded_runtime=function()
    local value=rawget(_G,'SIMP_EMBEDDED_RUNTIME')
    if type(value)=='string' then return value end
    return ''
end
-- Buffered stdio and JSON conversion for Simp programs speaking JSON-RPC.
R.Lua.rpc={__module=true}
local rpc=R.Lua.rpc
function rpc.buffer(path,text)
    R.editor_buffers[path]=text~=R.None and text or nil
end
function rpc.path(uri)
    return (uri:gsub('^file://',''):gsub('%%(%x%x)',function(h) return string.char(tonumber(h,16)) end))
end
function rpc.uri(path)
    return 'file://'..path:gsub('[^%w/._~-]',function(c) return ('%%%02X'):format(c:byte()) end)
end
function rpc.units(s)
    local n=0
    for i=1,#s do
        local b=s:byte(i)
        if b<128 or b>=192 then n=n+(b>=240 and 2 or 1) end
    end
    return n
end
local function quote(s)
    return '"'..s:gsub('[%z\1-\31"\\]',function(c) return ('\\u%04x'):format(c:byte()) end)..'"'
end
local function encode(v)
    if v==R.None then return 'null' end
    if type(v)=='string' then return quote(v) end
    if type(v)=='boolean' then return tostring(v) end
    if R.numeric(v) then return R.numberKey(v) end
    local a={}
    if v.entries then
        for i,e in ipairs(v.order) do a[i]=quote(type(e.key)=='table' and e.key.name or e.key)..':'..encode(e.value) end
        return '{'..table.concat(a,',')..'}'
    end
    for i,x in ipairs(v) do a[i]=encode(x) end
    return '['..table.concat(a,',')..']'
end
local function utf(c)
    if c<128 then return string.char(c) end
    local t={}
    local count=c<2048 and 1 or c<65536 and 2 or 3
    for i=count,1,-1 do t[i]=string.char(128+c%64); c=math.floor(c/64) end
    return string.char(({192,224,240})[count]+c)..table.concat(t)
end
local escapes={n='\n',t='\t',b='\b',f='\f',r='\r',['"']='"',['/']='/', ['\\']='\\'}
local function decode(s)
    local i=1
    local function peek()
        i=assert(s:find('%S',i))
        return s:sub(i,i)
    end
    local function value(depth)
        assert(depth<128)
        local c=peek()
        i=i+1
        if c=='"' then
            local out={}
            while true do
                local j=assert(s:find('["\\]',i))
                out[#out+1]=s:sub(i,j-1)
                i=j+1
                if s:sub(j,j)=='"' then return table.concat(out) end
                local e=s:sub(i,i)
                i=i+1
                if e=='u' then
                    local n=assert(tonumber(s:sub(i,i+3),16))
                    i=i+4
                    if n>=55296 and n<56320 then
                        assert(s:sub(i,i+1)=='\\u')
                        local low=tonumber(s:sub(i+2,i+5),16)
                        assert(low>=56320 and low<57344)
                        n=65536+(n-55296)*1024+low-56320
                        i=i+6
                    end
                    assert(n<55296 or n>=57344)
                    out[#out+1]=utf(n)
                else out[#out+1]=assert(escapes[e]) end
            end
        elseif c=='{' or c=='[' then
            local obj=c=='{'
            local result=obj and R.map('',{}) or R.list()
            local stop=obj and '}' or ']'
            while peek()~=stop do
                if obj then
                    assert(peek()=='"')
                    local k=value(depth+1)
                    assert(peek()==':')
                    i=i+1
                    R.set(result,k,value(depth+1))
                else result[#result+1]=value(depth+1) end
                if peek()==stop then break end
                assert(peek()==',')
                i=i+1
            end
            i=i+1
            return result
        end
        local j=s:find('[,%s%]}]',i) or #s+1
        local word=s:sub(i-1,j-1)
        i=j
        if word=='true' then return true end
        if word=='false' then return false end
        if word=='null' then return R.None end
        return assert(tonumber(word))
    end
    local result=value(0)
    assert(not s:find('%S',i))
    return result
end
function rpc.send(v)
    local text=encode(v)
    io.write('Content-Length: ',#text,'\r\n\r\n',text)
    io.flush()
end
function rpc.listen(handler)
    R.serving=true
    while true do
        local size
        while true do
            local line=io.read('*l')
            if not line then return R.None end
            if line=='' or line=='\r' then break end
            size=tonumber(line:lower():match('^content%-length:%s*(%d+)')) or size
        end
        if not size or size>32*1024*1024 then return R.None end
        local ok,msg=pcall(decode,io.read(size))
        if not ok or type(msg)~='table' or not msg.entries then
            rpc.send(R.map('',{'jsonrpc','2.0','id',R.None,'error',R.map('',{'code',-32700,'message','Parse error'})}))
        else
            local success,done=pcall(R.call,handler,msg)
            if not success then
                io.stderr:write(tostring(done),'\n')
                local id=R.get(msg,'id')
                if id then rpc.send(R.map('',{'jsonrpc','2.0','id',id,'error',R.map('',{'code',-32603,'message','Internal error'})})) end
            elseif done==true then return R.None end
        end
    end
end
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
R.Lua.os.system=function(command)
    assert(type(command)=='string','system expects a command string')
    local a,b,c=os.execute(command)
    if type(a)=='number' then
        if a>255 then return math.floor(a/256) end
        return a
    end
    if a==true then return 0 end
    if type(c)=='number' then return c end
    return 1
end
R.Lua.hash_text=function(s)
    assert(type(s)=='string','hash_text expects a string')
    local h=5381
    for i=1,#s do
        h=(h*33+string.byte(s,i))%2147483648
    end
    return h
end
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
-- ---- AgentArea / CodeDoc / SharedMap: lock-free collaborative primitives ----
do
    R.crdt_methods = {}
    local methods = R.crdt_methods
    local next_rid = 0
    local function fresh_rid(prefix)
        next_rid = next_rid + 1
        return (prefix or 'r') .. tostring(next_rid)
    end

    local function crdt_copy(v, seen)
        if type(v) ~= 'table' then
            local t = type(v)
            if t == 'function' or t == 'thread' or t == 'userdata' then
                error('shared value cannot contain ' .. t, 0)
            end
            return v
        end
        if R.numeric and R.numeric(v) then return v end
        if rawget(v, '__crdt') then return v end
        local kind = rawget(v, 'kind')
        if kind == 'Atom' or kind == 'None' or kind == 'Pid' then return v end
        seen = seen or {}
        if seen[v] then return seen[v] end
        if kind == 'List' then
            local out = R.list()
            seen[v] = out
            for i = 1, #v do out[i] = crdt_copy(v[i], seen) end
            return out
        end
        if kind == 'Tuple' then
            local out = R.tuple()
            seen[v] = out
            for i = 1, #v do out[i] = crdt_copy(v[i], seen) end
            return out
        end
        if v.entries then
            local out = {kind = kind or 'Map', entries = {}, order = {}}
            seen[v] = out
            for _, e in ipairs(v.order) do
                R.set(out, crdt_copy(e.key, seen), crdt_copy(e.value, seen))
            end
            return out
        end
        if kind and v.tag == true then
            local out = {kind = kind, tag = true}
            seen[v] = out
            for i = 1, #v do out[i] = crdt_copy(v[i], seen) end
            return out
        end
        return v
    end

    local function crdt_event(target_kind, cause, key, value, conflict, deleted)
        return R.map('CrdtChange', {
            R.atom('kind'), target_kind,
            R.atom('cause'), cause,
            R.atom('id'), key ~= nil and key or R.None,
            R.atom('key'), key ~= nil and key or R.None,
            R.atom('source'), value ~= nil and value or R.None,
            R.atom('value'), value ~= nil and value or R.None,
            R.atom('conflict'), conflict == true,
            R.atom('deleted'), deleted == true
        })
    end

    local function crdt_subscribe(target, callback)
        assert(type(target) == 'table' and rawget(target, '__crdt') and target.observers,
            'observe expects a CodeDoc or SharedMap handle')
        assert(type(callback) == 'function' or (type(callback) == 'table' and callback.kind == 'Fn'),
            'observe expects a function')
        local sub = {kind = 'Subscription', __crdt = true, target = target, callback = callback, active = true}
        target.observers[#target.observers + 1] = sub
        return sub
    end

    local function crdt_notify(target, event)
        if #target.observers == 0 then return end
        local snapshot = {}
        for i = 1, #target.observers do snapshot[i] = target.observers[i] end
        for i = 1, #snapshot do
            local sub = snapshot[i]
            if sub.active then R.call(sub.callback, event) end
        end
    end

    methods.Subscription = {
        cancel = function(self)
            self.active = false
            return R.None
        end
    }

    local function op_key(r, s) return tostring(r) .. ':' .. tostring(s) end
    local function op_compare(a, b)
        if a.l ~= b.l then return a.l < b.l end
        if a.r ~= b.r then return a.r < b.r end
        return a.s < b.s
    end
    local function op_depends(later, earlier)
        if later.r == earlier.r then return later.s > earlier.s end
        local d = later.deps[earlier.r]
        return d ~= nil and d >= earlier.s
    end

    -- ---- CodeDoc: entity-level code CRDT with explicit concurrent conflicts ----
    local function code_new(name, replica)
        if name == nil or name == R.None then name = 'code' end
        if replica == nil or replica == R.None then replica = fresh_rid('code-') end
        return {
            kind = 'CodeDoc', __crdt = true,
            name = tostring(name), replica = tostring(replica),
            seq = 0, lamport = 0,
            version = {}, ops = {}, entities = {}, observers = {}
        }
    end

    local function code_local_op(doc, kind, id, source)
        doc.seq = doc.seq + 1
        doc.lamport = doc.lamport + 1
        local deps = {}
        for r, s in pairs(doc.version) do deps[r] = s end
        local op = {
            r = doc.replica, s = doc.seq, l = doc.lamport,
            deps = deps, kind = kind, id = id, source = source
        }
        doc.version[doc.replica] = doc.seq
        doc.ops[op_key(op.r, op.s)] = op
        return op
    end

    local function code_rebuild_entity(doc, id)
        local ops = {}
        for _, op in pairs(doc.ops) do
            if op.id == id then ops[#ops + 1] = op end
        end
        if #ops == 0 then
            doc.entities[id] = nil
            return
        end
        local maxima = {}
        for i = 1, #ops do
            local dominated = false
            for j = 1, #ops do
                if i ~= j and op_depends(ops[j], ops[i]) then
                    dominated = true
                    break
                end
            end
            if not dominated then maxima[#maxima + 1] = ops[i] end
        end
        table.sort(maxima, op_compare)
        local first = maxima[1]
        local same = true
        for i = 2, #maxima do
            if maxima[i].kind ~= first.kind then
                same = false
            elseif first.kind == 'set' and maxima[i].source ~= first.source then
                same = false
            end
        end
        local winner = maxima[#maxima]
        if same then
            if winner.kind == 'delete' then
                doc.entities[id] = nil
            else
                doc.entities[id] = {
                    id = id, source = winner.source, conflict = false,
                    variants = {}, replica = winner.r, seq = winner.s, lamport = winner.l
                }
            end
            return
        end
        local best_set = nil
        for i = 1, #maxima do
            local op = maxima[i]
            if op.kind == 'set' and (best_set == nil or op_compare(best_set, op)) then
                best_set = op
            end
        end
        doc.entities[id] = {
            id = id,
            source = best_set and best_set.source or R.None,
            conflict = true,
            variants = maxima,
            replica = winner.r,
            seq = winner.s,
            lamport = winner.l
        }
    end

    local function code_rebuild_all(doc)
        doc.entities = {}
        local seen = {}
        for _, op in pairs(doc.ops) do
            if not seen[op.id] then
                seen[op.id] = true
                code_rebuild_entity(doc, op.id)
            end
        end
    end

    local function code_ops_list(doc)
        local list = {}
        for _, op in pairs(doc.ops) do list[#list + 1] = op end
        table.sort(list, op_compare)
        return list
    end

    local function code_add_ops(doc, ops, cause)
        local changed = {}
        local seen = {}
        for _, op in ipairs(ops) do
            if type(op) == 'table' and op.r ~= nil and op.s ~= nil then
                local k = op_key(op.r, op.s)
                if not doc.ops[k] then
                    doc.ops[k] = op
                    local cur = doc.version[op.r] or 0
                    if op.s > cur then doc.version[op.r] = op.s end
                    if op.l and op.l > doc.lamport then doc.lamport = op.l end
                    if op.id ~= nil and not seen[op.id] then
                        seen[op.id] = true
                        changed[#changed + 1] = op.id
                    end
                end
            end
        end
        if doc.version[doc.replica] and doc.version[doc.replica] > doc.seq then
            doc.seq = doc.version[doc.replica]
        end
        for _, id in ipairs(changed) do
            code_rebuild_entity(doc, id)
            local ent = doc.entities[id]
            if ent then
                crdt_notify(doc, crdt_event('CodeDoc', cause, id, ent.source, ent.conflict, false))
            else
                crdt_notify(doc, crdt_event('CodeDoc', cause, id, nil, false, true))
            end
        end
        return changed
    end

    local function code_put(doc, id, source)
        assert(type(id) == 'string' and id ~= '', 'CodeDoc put expects a non-empty entity id')
        assert(type(source) == 'string', 'CodeDoc put expects source text')
        code_local_op(doc, 'set', id, source)
        code_rebuild_entity(doc, id)
        local ent = doc.entities[id]
        crdt_notify(doc, crdt_event('CodeDoc', 'put', id, source, ent and ent.conflict or false, false))
        return source
    end

    local function code_delete(doc, id)
        assert(type(id) == 'string' and id ~= '', 'CodeDoc delete expects an entity id')
        code_local_op(doc, 'delete', id, nil)
        code_rebuild_entity(doc, id)
        crdt_notify(doc, crdt_event('CodeDoc', 'delete', id, nil, false, true))
        return R.None
    end

    local function code_get(doc, id)
        local ent = doc.entities[id]
        if not ent then return R.None end
        return ent.source
    end

    local function code_entity_record(ent)
        local variants = R.list()
        for _, op in ipairs(ent.variants or {}) do
            variants[#variants + 1] = R.map('CodeVariant', {
                R.atom('kind'), op.kind,
                R.atom('source'), op.source == nil and R.None or op.source,
                R.atom('replica'), op.r,
                R.atom('seq'), op.s
            })
        end
        return R.map('CodeEntity', {
            R.atom('id'), ent.id,
            R.atom('source'), ent.source == nil and R.None or ent.source,
            R.atom('conflict'), ent.conflict == true,
            R.atom('variants'), variants,
            R.atom('replica'), ent.replica,
            R.atom('seq'), ent.seq
        })
    end

    local function code_snapshot(doc)
        local out = R.map('CodeSnapshot', {})
        local ids = {}
        for id in pairs(doc.entities) do ids[#ids + 1] = id end
        table.sort(ids)
        for _, id in ipairs(ids) do
            local ent = doc.entities[id]
            R.set(out, id, ent.source)
        end
        return out
    end

    local function code_conflicts(doc)
        local out = R.list()
        local ids = {}
        for id, ent in pairs(doc.entities) do
            if ent.conflict then ids[#ids + 1] = id end
        end
        table.sort(ids)
        for _, id in ipairs(ids) do out[#out + 1] = code_entity_record(doc.entities[id]) end
        return out
    end

    local function code_replica(doc, replica)
        if replica == nil or replica == R.None then replica = fresh_rid('code-') end
        local copy = {
            kind = 'CodeDoc', __crdt = true,
            name = doc.name, replica = tostring(replica),
            seq = 0, lamport = doc.lamport,
            version = {}, ops = {}, entities = {}, observers = {}
        }
        for r, s in pairs(doc.version) do copy.version[r] = s end
        for k, op in pairs(doc.ops) do copy.ops[k] = op end
        copy.seq = copy.version[copy.replica] or 0
        code_rebuild_all(copy)
        return copy
    end

    local function code_merge(doc, other, cause)
        assert(type(other) == 'table' and other.kind == 'CodeDoc', 'CodeDoc merge expects another CodeDoc')
        return code_add_ops(doc, code_ops_list(other), cause or 'merge')
    end

    local function code_sync(a, b)
        code_merge(a, b, 'merge')
        code_merge(b, a, 'merge')
        return a
    end

    local function code_export(doc)
        return {kind = 'CodeDocUpdate', ops = code_ops_list(doc), source = doc.replica}
    end

    local function code_import(doc, update)
        assert(type(update) == 'table' and update.kind == 'CodeDocUpdate', 'CodeDoc import expects a CodeDocUpdate')
        code_add_ops(doc, update.ops or {}, 'import')
        return doc
    end

    local function code_version(doc)
        local out = R.map('CodeDocVersion', {})
        for r, s in pairs(doc.version) do R.set(out, r, s) end
        return out
    end

    methods.CodeDoc = {
        put = function(self, id, source) return code_put(self, id, source) end,
        patch = function(self, id, source) return code_put(self, id, source) end,
        set = function(self, id, source) return code_put(self, id, source) end,
        delete = function(self, id) return code_delete(self, id) end,
        remove = function(self, id) return code_delete(self, id) end,
        get = function(self, id) return code_get(self, id) end,
        source = function(self, id) return code_get(self, id) end,
        entity = function(self, id)
            local ent = self.entities[id]
            if not ent then return R.None end
            return code_entity_record(ent)
        end,
        snapshot = function(self) return code_snapshot(self) end,
        entities = function(self) return code_snapshot(self) end,
        conflicts = function(self) return code_conflicts(self) end,
        replica = function(self, rid) return code_replica(self, rid) end,
        fork = function(self, rid) return code_replica(self, rid) end,
        merge = function(self, other) code_merge(self, other, 'merge'); return self end,
        sync = function(self, other) return code_sync(self, other) end,
        export = function(self) return code_export(self) end,
        import = function(self, update) return code_import(self, update) end,
        observe = function(self, callback) return crdt_subscribe(self, callback) end,
        version = function(self) return code_version(self) end
    }
    R.crdt_code_get = code_get
    R.crdt_code_put = code_put

    -- ---- SharedMap: lock-free LWW map with observable deltas ----
    local function smap_new(name, replica)
        if name == nil or name == R.None then name = 'map' end
        if replica == nil or replica == R.None then replica = fresh_rid('map-') end
        return {
            kind = 'SharedMap', __crdt = true,
            name = tostring(name), replica = tostring(replica),
            seq = 0, lamport = 0,
            version = {}, ops = {}, data = R.map('SharedMapData', {}), observers = {}
        }
    end

    local function smap_local_op(map, kind, k, v)
        map.seq = map.seq + 1
        map.lamport = map.lamport + 1
        local deps = {}
        for r, s in pairs(map.version) do deps[r] = s end
        local op = {
            r = map.replica, s = map.seq, l = map.lamport,
            deps = deps, kind = kind, key = crdt_copy(k), value = v and crdt_copy(v) or nil
        }
        map.version[map.replica] = map.seq
        map.ops[op_key(op.r, op.s)] = op
        return op
    end

    local function smap_rebuild(map)
        local data = R.map('SharedMapData', {})
        local list = {}
        for _, op in pairs(map.ops) do list[#list + 1] = op end
        table.sort(list, op_compare)
        for _, op in ipairs(list) do
            if op.kind == 'set' then
                R.set(data, op.key, crdt_copy(op.value))
            else
                R.erase(data, op.key)
            end
        end
        map.data = data
    end

    local function smap_ops_list(map)
        local list = {}
        for _, op in pairs(map.ops) do list[#list + 1] = op end
        table.sort(list, op_compare)
        return list
    end

    local function smap_set(map, k, v)
        assert(k ~= nil and k ~= R.None, 'SharedMap key cannot be nil')
        local copied = crdt_copy(v)
        smap_local_op(map, 'set', k, copied)
        R.set(map.data, k, copied)
        crdt_notify(map, crdt_event('SharedMap', 'set', crdt_copy(k), crdt_copy(copied), false, false))
        return v
    end

    local function smap_delete(map, k)
        smap_local_op(map, 'delete', k, nil)
        R.erase(map.data, k)
        crdt_notify(map, crdt_event('SharedMap', 'delete', crdt_copy(k), nil, false, true))
        return R.None
    end

    local function smap_get(map, k)
        local v = R.get(map.data, k)
        if v == nil then return R.None end
        return crdt_copy(v)
    end

    local function smap_add_ops(map, ops, cause)
        local touched = {}
        local seen_keys = R.map('SharedMapTouched', {})
        local any = false
        for _, op in ipairs(ops) do
            if type(op) == 'table' and op.r ~= nil and op.s ~= nil then
                local k = op_key(op.r, op.s)
                if not map.ops[k] then
                    map.ops[k] = op
                    any = true
                    local cur = map.version[op.r] or 0
                    if op.s > cur then map.version[op.r] = op.s end
                    if op.l and op.l > map.lamport then map.lamport = op.l end
                    if op.key ~= nil and R.get(seen_keys, op.key) == nil then
                        R.set(seen_keys, op.key, true)
                        touched[#touched + 1] = op.key
                    end
                end
            end
        end
        if map.version[map.replica] and map.version[map.replica] > map.seq then
            map.seq = map.version[map.replica]
        end
        if any then
            smap_rebuild(map)
            for _, key in ipairs(touched) do
                local current = R.get(map.data, key)
                if current == nil then
                    crdt_notify(map, crdt_event('SharedMap', cause, crdt_copy(key), nil, false, true))
                else
                    crdt_notify(map, crdt_event('SharedMap', cause, crdt_copy(key), crdt_copy(current), false, false))
                end
            end
        end
        return any
    end

    local function smap_replica(map, replica)
        if replica == nil or replica == R.None then replica = fresh_rid('map-') end
        local copy = {
            kind = 'SharedMap', __crdt = true,
            name = map.name, replica = tostring(replica),
            seq = 0, lamport = map.lamport,
            version = {}, ops = {}, data = R.map('SharedMapData', {}), observers = {}
        }
        for r, s in pairs(map.version) do copy.version[r] = s end
        for k, op in pairs(map.ops) do copy.ops[k] = op end
        copy.seq = copy.version[copy.replica] or 0
        smap_rebuild(copy)
        return copy
    end

    local function smap_merge(map, other, cause)
        assert(type(other) == 'table' and other.kind == 'SharedMap', 'SharedMap merge expects another SharedMap')
        smap_add_ops(map, smap_ops_list(other), cause or 'merge')
        return map
    end

    local function smap_sync(a, b)
        smap_merge(a, b, 'merge')
        smap_merge(b, a, 'merge')
        return a
    end

    local function smap_export(map)
        return {kind = 'SharedMapUpdate', ops = smap_ops_list(map), source = map.replica}
    end

    local function smap_import(map, update)
        assert(type(update) == 'table' and update.kind == 'SharedMapUpdate', 'SharedMap import expects a SharedMapUpdate')
        smap_add_ops(map, update.ops or {}, 'import')
        return map
    end

    local function smap_keys(map)
        local out = R.list()
        for _, e in ipairs(map.data.order) do out[#out + 1] = crdt_copy(e.key) end
        return out
    end

    local function smap_values(map)
        local out = R.list()
        for _, e in ipairs(map.data.order) do out[#out + 1] = crdt_copy(e.value) end
        return out
    end

    local function smap_entries(map)
        local out = R.list()
        for _, e in ipairs(map.data.order) do
            out[#out + 1] = R.tuple(crdt_copy(e.key), crdt_copy(e.value))
        end
        return out
    end

    local function smap_to_map(map)
        local out = R.map('', {})
        for _, e in ipairs(map.data.order) do R.set(out, crdt_copy(e.key), crdt_copy(e.value)) end
        return out
    end

    local function smap_size(map) return #map.data.order end

    methods.SharedMap = {
        set = function(self, k, v) return smap_set(self, k, v) end,
        put = function(self, k, v) return smap_set(self, k, v) end,
        get = function(self, k) return smap_get(self, k) end,
        delete = function(self, k) return smap_delete(self, k) end,
        remove = function(self, k) return smap_delete(self, k) end,
        has = function(self, k) return R.get(self.data, k) ~= nil end,
        has_key = function(self, k) return R.get(self.data, k) ~= nil end,
        keys = function(self) return smap_keys(self) end,
        values = function(self) return smap_values(self) end,
        entries = function(self) return smap_entries(self) end,
        to_map = function(self) return smap_to_map(self) end,
        size = function(self) return smap_size(self) end,
        len = function(self) return smap_size(self) end,
        replica = function(self, rid) return smap_replica(self, rid) end,
        fork = function(self, rid) return smap_replica(self, rid) end,
        merge = function(self, other) return smap_merge(self, other, 'merge') end,
        sync = function(self, other) return smap_sync(self, other) end,
        export = function(self) return smap_export(self) end,
        import = function(self, update) return smap_import(self, update) end,
        observe = function(self, callback) return crdt_subscribe(self, callback) end
    }
    R.crdt_map_get = smap_get
    R.crdt_map_set = smap_set

    -- ---- AgentArea block runtime ----
    local function agent_area(label, thunk)
        if type(label) ~= 'string' then label = R.str(label) end
        local area = R.map('AgentArea', {R.atom('label'), label})
        R.call(thunk, area)
        return area
    end
    local function agent_share(area, name, value)
        assert(type(area) == 'table' and area.kind == 'AgentArea', 'shared declaration must be inside AgentArea')
        assert(type(name) == 'string', 'shared name must be a string')
        R.set(area, R.atom(name), value)
        return value
    end
    local function agent_observe(area, target, callback)
        assert(type(area) == 'table' and area.kind == 'AgentArea', 'observe must be inside AgentArea')
        assert(type(target) == 'table' and rawget(target, '__crdt') and target.observers,
            'AgentArea observe expects a CodeDoc or SharedMap handle')
        return crdt_subscribe(target, callback)
    end

    P["CodeDoc"] = {__module = true, new = function(name, replica) return code_new(name, replica) end}
    P["SharedMap"] = {__module = true, new = function(name, replica) return smap_new(name, replica) end}
    P["__agent_area"] = agent_area
    P["__agent_share"] = agent_share
    P["__agent_observe"] = agent_observe
end
-- ---- Content-addressed semantic graph, capabilities, contracts, verify ----
do
    local nodes = {}
    local aliases = {}
    local verify_fns = {}
    local verify_state = {}
    local function hash_text(text)
        return '#' .. R.sha256(text):sub(1, 16)
    end
    local function fn_digest(fn)
        local inner = type(fn) == 'table' and (rawget(fn, '__impl') or rawget(fn, 'fn')) or fn
        if type(inner) == 'function' then
            local ok, dumped = pcall(string.dump, inner)
            if ok and type(dumped) == 'string' then return dumped end
        end
        return tostring(fn)
    end
    local function resolve(target)
        if type(target) ~= 'string' then return nil, nil end
        if aliases[target] then return aliases[target], nodes[aliases[target]] end
        if nodes[target] then return target, nodes[target] end
        return nil, nil
    end
    local function ensure_verify(hash)
        local thunk = verify_fns[hash]
        if thunk and not verify_state[hash] then
            local ok, err = pcall(R.call, thunk)
            if not ok then
                return false, 'verify failed: ' .. R.str(err)
            end
            verify_state[hash] = true
        end
        if R.veri_ensure_hash then
            local vok, verr = R.veri_ensure_hash(hash)
            if not vok then return false, verr end
        end
        return true
    end
    local function semantic_define(alias, fn)
        assert(type(alias) == 'string' and alias ~= '', 'semantic alias must be a string')
        local digest = rawget(fn, '__semantic_digest') or fn_digest(fn)
        local hash = hash_text(digest)
        if not nodes[hash] then
            nodes[hash] = {hash = hash, name = alias, fn = fn}
        end
        if aliases[alias] == nil then aliases[alias] = hash end
        return hash
    end
    local function semantic_hash(target)
        local hash = resolve(target)
        if not hash then return R.None end
        return hash
    end
    local function semantic_register_verify(alias, fn, thunk)
        local hash = semantic_define(alias, fn)
        verify_fns[hash] = thunk
        verify_state[hash] = nil
        return hash
    end
    local function semantic_rebind(alias, fn)
        local hash = semantic_define(alias, fn)
        aliases[alias] = hash
        return hash
    end
    local function semantic_hash_for_fn(fn)
        for hash, node in pairs(nodes) do
            if node.fn == fn then return hash end
        end
        return nil
    end
    local function semantic_function(target)
        local _, node = resolve(target)
        if node then return node.fn end
        return nil
    end
    local function semantic_verify(target)
        local hash, node = resolve(target)
        if not hash then return false, 'unknown semantic node: ' .. tostring(target) end
        local ok, err = ensure_verify(hash)
        if not ok then return false, err end
        if R.veri_ensure_alias and aliases[target] ~= nil then
            local vok, verr = R.veri_ensure_alias(target, node.fn)
            if not vok then return false, verr end
        end
        return true, hash
    end
    local function semantic_bind(alias, target)
        local hash, node = resolve(target)
        if not hash then return false, 'unknown semantic node: ' .. tostring(target) end
        local ok, err = ensure_verify(hash)
        if not ok then return false, err end
        if R.veri_ensure_alias then
            local vok, verr = R.veri_ensure_alias(alias, node.fn)
            if not vok then return false, verr end
        end
        aliases[alias] = hash
        return true, hash
    end
    local function load_lua_function(source, verify_source)
        assert(type(source) == 'string', 'Semantic.publish expects Lua source text')
        local loader = loadstring or load
        local env = setmetatable({R = R, P = P}, {__index = _G})
        local chunk
        if setfenv then
            chunk = assert(loader(source, '=semantic'))
            setfenv(chunk, env)
        else
            chunk = assert(loader(source, '=semantic', 't', env))
        end
        local fn = chunk()
        assert(type(fn) == 'function' or (type(fn) == 'table' and fn.kind == 'Fn'),
            'Semantic.publish source must return a function')
        if type(fn) == 'function' then fn = R.fn('semantic', fn) end
        local verify_thunk = nil
        if verify_source ~= nil and verify_source ~= R.None then
            assert(type(verify_source) == 'string', 'verify source must be a string')
            local vchunk
            if setfenv then
                vchunk = assert(loader(verify_source, '=semantic-verify'))
                setfenv(vchunk, env)
            else
                vchunk = assert(loader(verify_source, '=semantic-verify', 't', env))
            end
            verify_thunk = vchunk()
            assert(type(verify_thunk) == 'function' or (type(verify_thunk) == 'table' and verify_thunk.kind == 'Fn'),
                'verify source must return a function')
        end
        return fn, verify_thunk
    end
    local function semantic_publish(alias, source, verify_source)
        local ok, fn, verify_thunk = pcall(load_lua_function, source, verify_source)
        if not ok then return false, tostring(fn) end
        local hash = hash_text(source)
        if verify_thunk then
            local vok, verr = pcall(R.call, verify_thunk)
            if not vok then return false, 'verify failed: ' .. R.str(verr) end
        end
        if not nodes[hash] then nodes[hash] = {hash = hash, name = alias, fn = fn, source = source} end
        if verify_thunk then
            verify_fns[hash] = verify_thunk
            verify_state[hash] = true
        end
        aliases[alias] = hash
        return true, hash
    end
    local function semantic_call(target, ...)
        local hash, node = resolve(target)
        assert(node, 'unknown semantic node: ' .. tostring(target))
        return R.call(node.fn, ...)
    end
    local function semantic_nodes()
        local out = R.list()
        local hashes = {}
        for hash in pairs(nodes) do hashes[#hashes + 1] = hash end
        table.sort(hashes)
        for _, hash in ipairs(hashes) do
            local n = nodes[hash]
            out[#out + 1] = R.map('SemanticNode', {
                R.atom('hash'), hash,
                R.atom('name'), n.name,
                R.atom('verified'), verify_fns[hash] ~= nil and verify_state[hash] == true
            })
        end
        return out
    end
    R.semantic_define = semantic_define
    R.semantic_rebind = semantic_rebind
    R.semantic_register_verify = semantic_register_verify
    R.semantic_hash_for_fn = semantic_hash_for_fn
    R.semantic_function = semantic_function
    R.semantic_publish = semantic_publish
    R.semantic_bind = semantic_bind
    R.semantic_hash = semantic_hash
    R.semantic_verify = semantic_verify
    P["Semantic"] = {
        __module = true,
        hash = R.fn('Semantic.hash', function(target) return semantic_hash(target) end),
        define = R.fn('Semantic.define', function(alias, fn) return semantic_define(alias, fn) end),
        bind = R.fn('Semantic.bind', function(alias, target)
            local ok, result = semantic_bind(alias, target)
            if ok then return R.Ok(result) end
            return R.Err(result)
        end),
        call = R.fn('Semantic.call', function(target, ...) return semantic_call(target, ...) end),
        publish = R.fn('Semantic.publish', function(alias, source, verify_source)
            local ok, result = semantic_publish(alias, source, verify_source)
            if ok then return R.Ok(result) end
            return R.Err(result)
        end),
        load = R.fn('Semantic.load', function(source, name, verify_source)
            local ok, result = semantic_publish(name or 'semantic', source, verify_source)
            if ok then return R.Ok(result) end
            return R.Err(result)
        end),
        hot_swap = R.fn('Semantic.hot_swap', function(alias, source, verify_source)
            local ok, result = semantic_publish(alias, source, verify_source)
            if ok then return R.Ok(result) end
            return R.Err(result)
        end),
        verify = R.fn('Semantic.verify', function(target)
            local ok, result = semantic_verify(target)
            if ok then return R.Ok(result) end
            return R.Err(result)
        end),
        nodes = R.fn('Semantic.nodes', function() return semantic_nodes() end),
        resolve = R.fn('Semantic.resolve', function(target)
            local hash = resolve(target)
            if not hash then return R.None end
            return hash
        end)
    }

    -- Capability tokens are callable, unforgeable runtime objects minted by Cap.
    local capability_marker = {}
    local function make_capability(name, handler)
        if type(name) == 'table' and name.kind == 'Atom' then name = name.name end
        assert(type(name) == 'string' and name ~= '', 'capability name must be a string')
        assert(type(handler) == 'function' or (type(handler) == 'table' and handler.kind == 'Fn'),
            'capability handler must be a function')
        local cap = R.fn('cap:' .. name, function(...) return R.call(handler, ...) end)
        rawset(cap, '__cap_name', name)
        rawset(cap, '__cap_marker', capability_marker)
        return cap
    end
    local function cap_name(cap)
        if type(cap) == 'table' and rawget(cap, '__cap_marker') == capability_marker then
            return rawget(cap, '__cap_name')
        end
        return nil
    end
    R.capability_name = cap_name
    P["Cap"] = {
        __module = true,
        issue = R.fn('Cap.issue', function(name, handler) return make_capability(name, handler) end),
        mint = R.fn('Cap.mint', function(name, handler) return make_capability(name, handler) end),
        name = R.fn('Cap.name', function(cap)
            local n = cap_name(cap)
            if not n then return R.None end
            return n
        end),
        check = R.fn('Cap.check', function(cap, name)
            if type(name) == 'table' and name.kind == 'Atom' then name = name.name end
            return cap_name(cap) == name
        end),
        call = R.fn('Cap.call', function(cap, ...)
            assert(cap_name(cap) ~= nil, 'value is not a capability')
            return R.call(cap, ...)
        end),
        file_read = R.fn('Cap.file_read', function(path)
            assert(type(path) == 'string', 'Cap.file_read expects a path')
            return make_capability('fs_read', function()
                local f = io.open(path, 'rb')
                if not f then error('capability read failed: ' .. path, 0) end
                local text = f:read('*a')
                f:close()
                return text
            end)
        end),
        file_write = R.fn('Cap.file_write', function(path)
            assert(type(path) == 'string', 'Cap.file_write expects a path')
            return make_capability('fs_write', function(text)
                assert(type(text) == 'string', 'file_write capability expects a string')
                local f, err = io.open(path, 'wb')
                if not f then error('capability write failed: ' .. tostring(err), 0) end
                f:write(text)
                f:close()
                return R.None
            end)
        end)
    }

    local contract_registry = {}
    function R.contract_wrap(fn, caps, pres, posts)
        local name = R.get(fn, R.atom('name'))
        local wrapper = R.fn('contract', function(...)
            local n = select('#', ...)
            local args = {}
            for i = 1, n do args[i] = select(i, ...) end
            for _, need in ipairs(caps) do
                local found = false
                for i = 1, n do
                    if cap_name(args[i]) == need then found = true; break end
                end
                if not found then error('contract requires capability: ' .. need, 0) end
            end
            for _, cond in ipairs(pres) do
                if not R.call(cond, unpack(args, 1, n)) then
                    error('contract precondition failed', 0)
                end
            end
            local result = R.call(fn, unpack(args, 1, n))
            for _, cond in ipairs(posts) do
                if not R.call(cond, result, unpack(args, 1, n)) then
                    error('contract postcondition failed', 0)
                end
            end
            return result
        end)
        if name ~= nil then rawset(wrapper, R.atom('name'), name) end
        local sig = fn_digest(fn)
        for _, cap in ipairs(caps) do sig = sig .. '|' .. tostring(cap) end
        for _, cond in ipairs(pres) do sig = sig .. '|pre:' .. fn_digest(cond) end
        for _, cond in ipairs(posts) do sig = sig .. '|post:' .. fn_digest(cond) end
        rawset(wrapper, '__semantic_digest', sig)
        return wrapper
    end

    function R.contract_apply(alias, fn, caps, pres, posts)
        local wrapped = R.contract_wrap(fn, caps, pres, posts)
        local list = contract_registry[alias]
        if not list then
            list = {}
            contract_registry[alias] = list
        end
        list[#list + 1] = {caps = caps, pres = pres, posts = posts}
        R.semantic_rebind(alias, wrapped)
        return wrapped
    end
    function R.contract_wrap_for(alias, fn)
        local list = contract_registry[alias]
        if not list then return fn end
        local out = fn
        for _, entry in ipairs(list) do
            out = R.contract_wrap(out, entry.caps, entry.pres, entry.posts)
        end
        return out
    end
    function R.contract_specs()
        local out = R.list()
        local names = {}
        for name in pairs(contract_registry) do names[#names + 1] = name end
        table.sort(names)
        for _, name in ipairs(names) do
            local entries = R.list()
            for _, entry in ipairs(contract_registry[name]) do
                entries[#entries + 1] = R.map('ContractSpec', {
                    R.atom('caps'), R.list(unpack(entry.caps)),
                    R.atom('requires'), R.list(unpack(entry.pres)),
                    R.atom('ensures'), R.list(unpack(entry.posts))
                })
            end
            out[#out + 1] = R.map('ContractEntry', {R.atom('name'), name, R.atom('contracts'), entries})
        end
        return out
    end
    function R.assert_value(cond, msg)
        if not cond then
            if msg == nil or msg == R.None then error('assertion failed', 0) end
            error(R.str(msg), 0)
        end
        return R.None
    end
    P["assert"] = R.fn('assert', function(cond, msg) return R.assert_value(cond, msg) end)

    P["Gen"] = {
        __module = true,
        int = R.fn('Gen.int', function(lo, hi)
            return R.fn('gen.int', function() return R.random_int(lo, hi) end)
        end),
        bool = R.fn('Gen.bool', function()
            return R.fn('gen.bool', function() return math.random(0, 1) == 1 end)
        end),
        str = R.fn('Gen.str', function(lo, hi)
            local minlen = tonumber(R.numberKey(lo)) or 0
            local maxlen = tonumber(R.numberKey(hi)) or minlen
            return R.fn('gen.str', function()
                local n = math.random(minlen, maxlen)
                local out = {}
                for i = 1, n do out[i] = string.char(math.random(97, 122)) end
                return table.concat(out)
            end)
        end),
        list = R.fn('Gen.list', function(gen, lo, hi)
            local minlen = tonumber(R.numberKey(lo)) or 0
            local maxlen = tonumber(R.numberKey(hi)) or minlen
            return R.fn('gen.list', function()
                local n = math.random(minlen, maxlen)
                local out = R.list()
                for i = 1, n do out[i] = R.call(gen) end
                return out
            end)
        end)
    }
    P["property"] = R.fn('property', function(predicate, ...)
        local gens = {...}
        local trials = 100
        for trial = 1, trials do
            local args = {}
            for i = 1, #gens do args[i] = R.call(gens[i]) end
            if not R.call(predicate, unpack(args, 1, #args)) then
                local shown = R.list()
                for i = 1, #args do shown[i] = args[i] end
                error('property failed on ' .. R.str(shown) .. ' (trial ' .. trial .. ')', 0)
            end
        end
        return R.None
    end)

    P["VM"] = {
        __module = true,
        configure = R.fn('VM.configure', function(node, root) return R.vm_configure(node, root) end),
        current = R.fn('VM.current', function() return R.vm_current() end),
        poll = R.fn('VM.poll', function() return R.vm_poll() end),
        serve = R.fn('VM.serve', function(stop_path) return R.vm_serve(stop_path) end),
        spawn = R.fn('VM.spawn', function(node, actor_name, ...) return R.vm_spawn(node, actor_name, ...) end),
        register_actor = R.fn('VM.register_actor', function(name, def) return R.vm_register_actor(name, def) end)
    }
    P["Node"] = P["VM"]
    P["remote_spawn"] = R.fn('remote_spawn', function(node, actor_name, ...) return R.vm_spawn(node, actor_name, ...) end)
end
-- ---- Veri: dynamic-type crosshair-style contract formal verifier ----
do
    local specs_by_name = {}
    local spec_order = {}
    local specs_by_hash = {}
    local veri_cache = {}

    local function veri_desc_str(ast)
        if type(ast) ~= 'table' then return tostring(ast) end
        local op = ast.op or ''
        if op == 'const' then
            return 'c:' .. tostring(ast.kind) .. ':' .. R.str(ast.value)
        elseif op == 'var' then
            return 'v:' .. tostring(ast.name)
        elseif op == 'bin' then
            return '(' .. veri_desc_str(ast.left) .. tostring(ast.oper) .. veri_desc_str(ast.right) .. ')'
        elseif op == 'unary' then
            return tostring(ast.oper) .. veri_desc_str(ast.value)
        elseif op == 'list' then
            local parts = {}
            for _, item in ipairs(ast.items or {}) do parts[#parts + 1] = veri_desc_str(item) end
            return '[' .. table.concat(parts, ',') .. ']'
        elseif op == 'call' then
            local parts = {}
            for _, item in ipairs(ast.args or {}) do parts[#parts + 1] = veri_desc_str(item) end
            return tostring(ast.name) .. '(' .. table.concat(parts, ',') .. ')'
        end
        return '?'
    end
    local function veri_ast_const(ast)
        if type(ast) ~= 'table' then return false, nil end
        local op = ast.op
        if op == 'const' then return true, ast.value end
        if op == 'list' then
            local out = R.list()
            for _, item in ipairs(ast.items or {}) do
                local ok, v = veri_ast_const(item)
                if not ok then return false, nil end
                out[#out + 1] = v
            end
            return true, out
        end
        if op == 'unary' and ast.oper == '-' then
            local ok, v = veri_ast_const(ast.value)
            if ok and R.numeric(v) then return true, R.neg(v) end
            return false, nil
        end
        if op == 'bin' then
            local lok, l = veri_ast_const(ast.left)
            local rok, r = veri_ast_const(ast.right)
            if lok and rok and R.numeric(l) and R.numeric(r) then
                local oper = ast.oper
                if oper == '+' or oper == '-' or oper == '*' or oper == '/' or oper == '%' then
                    local ok, v = pcall(R.arith, oper, l, r)
                    if ok then return true, v end
                end
            end
        end
        return false, nil
    end
    local function veri_list_has(list, value)
        for i = 1, #list do
            if R.eq(list[i], value) then return true end
        end
        return false
    end
    local function veri_add_unique(out, value)
        if not veri_list_has(out, value) then out[#out + 1] = value end
    end
    local function veri_union(a, b)
        local out = {}
        for _, v in ipairs(a or {}) do veri_add_unique(out, v) end
        for _, v in ipairs(b or {}) do veri_add_unique(out, v) end
        return out
    end
    local function veri_extract_finite(ast, var)
        if type(ast) ~= 'table' then return nil end
        local op = ast.op
        if op == 'bin' then
            local oper = ast.oper
            if oper == '||' or oper == 'or' then
                local a = veri_extract_finite(ast.left, var)
                local b = veri_extract_finite(ast.right, var)
                if a and b then return veri_union(a, b) end
                return nil
            end
            if oper == '&&' or oper == 'and' then
                local a = veri_extract_finite(ast.left, var)
                local b = veri_extract_finite(ast.right, var)
                if a and b then return veri_union(a, b) end
                if a then return a end
                return b
            end
            if oper == '==' then
                local left, right = ast.left, ast.right
                if left and left.op == 'var' and left.name == var then
                    local ok, v = veri_ast_const(right)
                    if ok then return {v} end
                elseif right and right.op == 'var' and right.name == var then
                    local ok, v = veri_ast_const(left)
                    if ok then return {v} end
                end
            end
        end
        if op == 'call' and ast.name == 'one_of' then
            local args = ast.args or {}
            if #args >= 2 and args[1].op == 'var' and args[1].name == var then
                local ok, list = veri_ast_const(args[2])
                if ok and R.is(list, 'List') then
                    local out = {}
                    for i = 1, #list do out[#out + 1] = list[i] end
                    return out
                end
            end
        end
        return nil
    end
    local function veri_flip_operator(oper)
        if oper == '<' then return '>' end
        if oper == '<=' then return '>=' end
        if oper == '>' then return '<' end
        if oper == '>=' then return '<=' end
        return oper
    end
    local function veri_extract_domain(ast, var, dom)
        if type(ast) ~= 'table' then return end
        local op = ast.op
        if op == 'bin' then
            local oper = ast.oper
            if oper == '&&' or oper == 'and' then
                veri_extract_domain(ast.left, var, dom)
                veri_extract_domain(ast.right, var, dom)
                return
            end
            if oper == '||' or oper == 'or' then
                return
            end
            if oper == '<' or oper == '<=' or oper == '>' or oper == '>=' or oper == '==' or oper == '!=' then
                local left, right = ast.left, ast.right
                local value_ast = nil
                local cmp = oper
                if left and left.op == 'var' and left.name == var then
                    value_ast = right
                elseif right and right.op == 'var' and right.name == var then
                    value_ast = left
                    cmp = veri_flip_operator(oper)
                end
                if value_ast then
                    local ok, value = veri_ast_const(value_ast)
                    if ok then
                        if oper == '==' or oper == '!=' or value_ast ~= nil then
                            dom.constraints[#dom.constraints + 1] = {oper = cmp, value = value}
                        end
                    end
                end
                return
            end
        end
        if op == 'call' then
            local name = ast.name or ''
            local args = ast.args or {}
            if #args >= 1 and args[1].op == 'var' and args[1].name == var then
                if name == 'is_int' then dom.is_int = true end
                if name == 'is_bool' then dom.is_bool = true end
                if name == 'is_str' then dom.is_str = true end
            end
        end
    end
    local function veri_make_rng(seed_text)
        local state = 5381
        for i = 1, #seed_text do
            state = (state * 33 + seed_text:byte(i)) % 2147483647
        end
        if state == 0 then state = 1 end
        local function next_val()
            state = (state * 1103515245 + 12345) % 2147483648
            return state
        end
        return {
            int = function(lo, hi)
                if hi <= lo then return lo end
                return lo + (next_val() % (hi - lo + 1))
            end,
            float = function() return next_val() / 2147483648 end,
            pick = function(list)
                if #list == 0 then return nil end
                return list[(next_val() % #list) + 1]
            end
        }
    end
    local function veri_int_text(v)
        if not R.numeric(v) then return nil end
        local key = R.numberKey(v)
        if key:find('.', 1, true) then return nil end
        return key
    end
    local function veri_domain_prepare(spec)
        local domains = {}
        for _, name in ipairs(spec.arg_names) do
            domains[name] = {is_int = false, is_bool = false, is_str = false, constraints = {}, finite = nil}
        end
        for _, pair in ipairs(spec.wheres) do
            local ast = pair.ast
            for _, name in ipairs(spec.arg_names) do
                local dom = domains[name]
                local finite = veri_extract_finite(ast, name)
                if finite then
                    if dom.finite == nil then dom.finite = {} end
                    dom.finite = veri_union(dom.finite, finite)
                end
                veri_extract_domain(ast, name, dom)
            end
        end
        for _, name in ipairs(spec.arg_names) do
            local dom = domains[name]
            if dom.finite == nil and dom.is_bool then
                dom.finite = {false, true}
            end
            if dom.finite == nil and dom.is_int then
                local lower, upper = nil, nil
                local valid = true
                for _, c in ipairs(dom.constraints) do
                    local key = veri_int_text(c.value)
                    if key then
                        local v = c.value
                        if c.oper == '>=' then
                            if lower == nil or R.compare(v, lower) > 0 then lower = v end
                        elseif c.oper == '>' then
                            local vv = R.arith('+', v, 1)
                            if lower == nil or R.compare(vv, lower) > 0 then lower = vv end
                        elseif c.oper == '<=' then
                            if upper == nil or R.compare(v, upper) < 0 then upper = v end
                        elseif c.oper == '<' then
                            local vv = R.arith('-', v, 1)
                            if upper == nil or R.compare(vv, upper) < 0 then upper = vv end
                        elseif c.oper == '==' then
                            lower = v; upper = v
                        end
                    elseif c.oper == '==' or c.oper == '!=' or c.oper == '>' or c.oper == '>=' or c.oper == '<' or c.oper == '<=' then
                        if type(c.value) ~= 'number' and not R.numeric(c.value) then valid = false end
                    end
                end
                if valid and lower ~= nil and upper ~= nil then
                    local lo = tonumber(R.numberKey(lower))
                    local hi = tonumber(R.numberKey(upper))
                    if lo and hi and lo <= hi and hi - lo + 1 <= 200000 then
                        local vals = {}
                        local cur = lower
                        local count = math.floor(hi - lo + 1)
                        for i = 0, count - 1 do
                            vals[#vals + 1] = cur
                            cur = R.arith('+', cur, 1)
                        end
                        dom.finite = vals
                    end
                end
                dom.lower = lower
                dom.upper = upper
            end
        end
        return domains
    end
    local function veri_sample_values(dom, rng)
        if dom.finite then return dom.finite end
        local vals = {}
        local function add(v) veri_add_unique(vals, v) end
        if dom.is_bool then
            add(false); add(true)
        elseif dom.is_int then
            if dom.lower ~= nil then add(dom.lower) end
            if dom.upper ~= nil then add(dom.upper) end
            if dom.lower ~= nil then add(R.arith('+', dom.lower, 1)) end
            if dom.upper ~= nil then add(R.arith('-', dom.upper, 1)) end
            add(0); add(1); add(-1); add(2); add(3); add(-2); add(10); add(-10)
            if dom.lower ~= nil and dom.upper ~= nil then
                local lo = tonumber(R.numberKey(dom.lower))
                local hi = tonumber(R.numberKey(dom.upper))
                if lo and hi and lo <= hi then
                    add(R.arith('+', dom.lower, math.floor((hi - lo) / 2)))
                end
            end
        elseif dom.is_str then
            add(""); add("a"); add("ab"); add("abc"); add("0"); add("A")
            for _ = 1, 6 do
                local n = rng.int(0, 4)
                local out = {}
                for j = 1, n do out[j] = string.char(rng.int(97, 122)) end
                add(table.concat(out))
            end
        else
            add(false); add(true); add(0); add(1); add(-1); add(2); add(-2); add(3)
            add(""); add("a"); add("ab"); add(R.None)
            add(R.list()); local l1 = R.list(1); add(l1); local l2 = R.list(1, 2); add(l2)
            add(R.map('', {}))
            for _ = 1, 4 do add(rng.int(-5, 5)) end
        end
        if #vals == 0 then add(R.None) end
        return vals
    end
    local function veri_random_value(dom, rng, pool)
        if dom.finite then return rng.pick(dom.finite) end
        if dom.is_bool then return rng.int(0, 1) == 1 end
        if dom.is_int then
            if dom.lower ~= nil and dom.upper ~= nil then
                local lo = tonumber(R.numberKey(dom.lower))
                local hi = tonumber(R.numberKey(dom.upper))
                if lo and hi and lo <= hi and hi - lo <= 1000000 then
                    return R.arith('+', dom.lower, rng.int(0, math.floor(hi - lo)))
                end
                return rng.pick({dom.lower, dom.upper})
            end
            if dom.lower ~= nil then
                local lo = tonumber(R.numberKey(dom.lower))
                if lo and lo < 1e9 then return R.arith('+', dom.lower, rng.int(0, 20)) end
                return dom.lower
            end
            if dom.upper ~= nil then
                local hi = tonumber(R.numberKey(dom.upper))
                if hi and hi > -1e9 then return R.arith('-', dom.upper, rng.int(0, 20)) end
                return dom.upper
            end
            return rng.int(-20, 20)
        end
        if dom.is_str then
            local n = rng.int(0, 5)
            local out = {}
            for j = 1, n do out[j] = string.char(rng.int(97, 122)) end
            return table.concat(out)
        end
        local choice = rng.int(1, 5)
        if choice == 1 then return rng.int(-10, 10) end
        if choice == 2 then return rng.int(0, 1) == 1 end
        if choice == 3 then return rng.pick({"", "a", "ab", "xyz"}) end
        if choice == 4 then return R.None end
        return rng.pick(pool)
    end
    local function veri_clone_table(args)
        local out = {}
        for i = 1, #args do out[i] = args[i] end
        return out
    end
    local function veri_where_ok(spec, args)
        for _, pair in ipairs(spec.wheres) do
            local ok, result = pcall(R.call, pair.fn, unpack(args, 1, #args))
            if not ok then return false end
            if not result then return false end
        end
        return true
    end
    local function veri_eval_post(pair, args, result)
        local all = veri_clone_table(args)
        all[#all + 1] = result
        local ok, value = pcall(R.call, pair.fn, unpack(all, 1, #all))
        if not ok then return false, 'postcondition raised: ' .. R.str(value) end
        if not value then return false, 'postcondition failed' end
        return true
    end
    local function veri_counterexample(spec, args, reason, result, expected)
        return R.map('VeriCounterexample', {
            R.atom('name'), spec.name,
            R.atom('reason'), reason,
            R.atom('args'), R.list(unpack(args, 1, #args)),
            R.atom('result'), result == nil and R.None or result,
            R.atom('expected'), expected == nil and R.None or expected,
            R.atom('spec_hash'), spec.hash
        })
    end
    local function veri_run_case(spec, fn, args, cover_hits)
        if spec.expect_raise then
            local ok, err = pcall(R.call, fn, unpack(args, 1, #args))
            if ok then
                return false, veri_counterexample(spec, args, 'expected an error but returned normally', err, nil)
            end
            return true
        end
        local ok, result = pcall(R.call, fn, unpack(args, 1, #args))
        if not ok then
            return false, veri_counterexample(spec, args, 'raised error: ' .. R.str(result), nil, nil)
        end
        if spec.same_as then
            local other_ok, other = pcall(R.call, spec.same_as, unpack(args, 1, #args))
            if ok ~= other_ok then
                return false, veri_counterexample(spec, args, 'same_as mismatch: success status differs', result, other)
            end
            if ok and not R.eq(result, other) then
                return false, veri_counterexample(spec, args, 'same_as mismatch', result, other)
            end
            if not ok and R.str(result) ~= R.str(other) then
                return false, veri_counterexample(spec, args, 'same_as error mismatch', result, other)
            end
        end
        for _, pair in ipairs(spec.ensures) do
            local good, why = veri_eval_post(pair, args, result)
            if not good then
                return false, veri_counterexample(spec, args, why, result, nil)
            end
        end
        for i, pair in ipairs(spec.covers) do
            if not cover_hits[i] then
                local all = veri_clone_table(args)
                all[#all + 1] = result
                local cok, cval = pcall(R.call, pair.fn, unpack(all, 1, #all))
                if cok and cval then cover_hits[i] = true end
            end
        end
        return true
    end
    local function veri_run_spec(spec, fn)
        local key = spec.hash .. ':' .. tostring(R.semantic_hash_for_fn and R.semantic_hash_for_fn(fn) or fn)
        local cached = veri_cache[key]
        if cached then return cached.ok, cached.report end
        local rng = veri_make_rng(spec.hash)
        local domains = veri_domain_prepare(spec)
        local arg_count = #spec.arg_names
        local cover_hits = {}
        for i = 1, #spec.covers do cover_hits[i] = false end
        local cases = 0
        local exhaustive = true
        local product = 1
        local finite_lists = {}
        for i, name in ipairs(spec.arg_names) do
            local dom = domains[name]
            if dom.finite then
                finite_lists[i] = dom.finite
                product = product * #dom.finite
            else
                exhaustive = false
                finite_lists[i] = nil
            end
        end
        if product > 200000 then exhaustive = false end
        local function try_args(args)
            if #args ~= arg_count then return true end
            if not veri_where_ok(spec, args) then return true end
            cases = cases + 1
            local ok, counter = veri_run_case(spec, fn, args, cover_hits)
            if not ok then return false, counter end
            return true
        end
        -- explicit examples are always tested first
        for _, ex in ipairs(spec.examples) do
            local args = {}
            for i = 1, #ex do args[i] = ex[i] end
            if #args == arg_count then
                local ok, counter = try_args(args)
                if not ok then
                    veri_cache[key] = {ok = false, report = counter}
                    return false, counter
                end
            end
        end
        if exhaustive then
            local current = {}
            local function enumerate(depth)
                if depth > arg_count then
                    local ok, counter = try_args(current)
                    if not ok then return false, counter end
                    return true
                end
                for _, value in ipairs(finite_lists[depth]) do
                    current[depth] = value
                    local ok, counter = enumerate(depth + 1)
                    if not ok then return false, counter end
                end
                return true
            end
            local ok, counter = enumerate(1)
            if not ok then
                veri_cache[key] = {ok = false, report = counter}
                return false, counter
            end
        else
            local pools = {}
            for i, name in ipairs(spec.arg_names) do
                pools[i] = veri_sample_values(domains[name], rng)
            end
            if arg_count > 0 then
                local current = {}
                local combos = 0
                local function sample(depth)
                    if depth > arg_count then
                        combos = combos + 1
                        if combos > 800 then return true end
                        local ok, counter = try_args(current)
                        if not ok then return false, counter end
                        return true
                    end
                    for _, value in ipairs(pools[depth]) do
                        current[depth] = value
                        local ok, counter = sample(depth + 1)
                        if not ok then return false, counter end
                    end
                    return true
                end
                local ok, counter = sample(1)
                if not ok then
                    veri_cache[key] = {ok = false, report = counter}
                    return false, counter
                end
            end
            local trials = spec.fuzz or 200
            if trials < 20 then trials = 20 end
            for _ = 1, trials do
                local args = {}
                for i, name in ipairs(spec.arg_names) do
                    args[i] = veri_random_value(domains[name], rng, pools[i] or {})
                end
                local ok, counter = try_args(args)
                if not ok then
                    veri_cache[key] = {ok = false, report = counter}
                    return false, counter
                end
            end
        end
        for i = 1, #spec.covers do
            if not cover_hits[i] then
                local ce = veri_counterexample(spec, {}, 'cover condition was not reached', nil, nil)
                veri_cache[key] = {ok = false, report = ce}
                return false, ce
            end
        end
        local report = R.map('VeriReport', {
            R.atom('name'), spec.name,
            R.atom('status'), exhaustive and 'proved' or 'tested',
            R.atom('exhaustive'), exhaustive,
            R.atom('cases'), cases,
            R.atom('spec_hash'), spec.hash,
            R.atom('semantic_hash'), spec.semantic_hash == nil and R.None or spec.semantic_hash
        })
        veri_cache[key] = {ok = true, report = report}
        return true, report
    end

    local function veri_register(name, target_fn, arg_names, where_pairs, ensure_pairs, cover_pairs, same_as, examples, fuzz, expect_raise)
        local function pairs_to_list(pairs)
            local out = {}
            for i = 1, #pairs do
                local pair = pairs[i]
                out[i] = {fn = pair[1], ast = pair[2]}
            end
            return out
        end
        local args = {}
        for i = 1, #arg_names do args[i] = arg_names[i] end
        local exs = {}
        for i = 1, #examples do
            local ex = examples[i]
            local vals = {}
            for j = 1, #ex do vals[j] = ex[j] end
            exs[i] = vals
        end
        local wh = pairs_to_list(where_pairs)
        local en = pairs_to_list(ensure_pairs)
        local cov = pairs_to_list(cover_pairs)
        local desc = name .. ':' .. #wh .. ':' .. #en .. ':' .. #cov
        for _, p in ipairs(wh) do desc = desc .. '|w' .. veri_desc_str(p.ast) end
        for _, p in ipairs(en) do desc = desc .. '|e' .. veri_desc_str(p.ast) end
        for _, p in ipairs(cov) do desc = desc .. '|c' .. veri_desc_str(p.ast) end
        local seed = R.sha256(desc)
        local same_fn = same_as
        if same_as == R.None then same_fn = nil end
        local spec = {
            name = name, fn = target_fn,
            arg_names = args, wheres = wh, ensures = en, covers = cov,
            same_as = same_fn,
            examples = exs,
            fuzz = tonumber(R.numberKey(fuzz)) or 200,
            expect_raise = expect_raise == true,
            hash = '#' .. seed:sub(1, 16),
            semantic_hash = R.semantic_hash_for_fn and R.semantic_hash_for_fn(target_fn) or nil
        }
        if not specs_by_name[name] then specs_by_name[name] = {} end
        table.insert(specs_by_name[name], spec)
        spec_order[#spec_order + 1] = spec
        if spec.semantic_hash then
            if not specs_by_hash[spec.semantic_hash] then specs_by_hash[spec.semantic_hash] = {} end
            table.insert(specs_by_hash[spec.semantic_hash], spec)
        end
        return R.None
    end

    local function veri_current_fn(name, fallback)
        local fn = R.semantic_function and R.semantic_function(name)
        if fn ~= nil then return fn end
        return fallback
    end
    local function veri_verify_name(name)
        local specs = specs_by_name[name]
        if not specs or #specs == 0 then
            return false, R.map('VeriCounterexample', {
                R.atom('name'), name,
                R.atom('reason'), 'no Veri check registered for ' .. tostring(name)
            })
        end
        local reports = R.list()
        local total_cases = 0
        local all_exhaustive = true
        for _, spec in ipairs(specs) do
            local fn = veri_current_fn(name, spec.fn)
            local ok, report = veri_run_spec(spec, fn)
            if not ok then return false, report end
            reports[#reports + 1] = report
            total_cases = total_cases + (R.get(report, R.atom('cases')) or 0)
            if not R.get(report, R.atom('exhaustive')) then all_exhaustive = false end
        end
        local combined = R.map('VeriReport', {
            R.atom('name'), name,
            R.atom('status'), all_exhaustive and 'proved' or 'tested',
            R.atom('exhaustive'), all_exhaustive,
            R.atom('cases'), total_cases,
            R.atom('checks'), reports
        })
        return true, combined
    end
    local function veri_specs_report()
        local out = R.list()
        for _, spec in ipairs(spec_order) do
            local args = R.list()
            for i = 1, #spec.arg_names do args[i] = spec.arg_names[i] end
            out[#out + 1] = R.map('VeriSpec', {
                R.atom('name'), spec.name,
                R.atom('args'), args,
                R.atom('hash'), spec.hash,
                R.atom('semantic_hash'), spec.semantic_hash == nil and R.None or spec.semantic_hash
            })
        end
        return out
    end
    R.veri_ensure_alias = function(alias, fn)
        local specs = specs_by_name[alias]
        if not specs then return true end
        for _, spec in ipairs(specs) do
            local ok, report = veri_run_spec(spec, fn)
            if not ok then
                return false, 'Veri failed for ' .. tostring(alias) .. ': ' .. R.str(report)
            end
        end
        return true
    end
    R.veri_ensure_hash = function(hash)
        local specs = specs_by_hash[hash]
        if not specs then return true end
        for _, spec in ipairs(specs) do
            local ok, report = veri_run_spec(spec, spec.fn)
            if not ok then
                return false, 'Veri failed: ' .. R.str(report)
            end
        end
        return true
    end
    P["__veri_register"] = R.fn('__veri_register', function(...) return veri_register(...) end)
    P["Veri"] = {
        __module = true,
        verify = R.fn('Veri.verify', function(name)
            local ok, report = veri_verify_name(name)
            if ok then return R.Ok(report) end
            return R.Err(report)
        end),
        check = R.fn('Veri.check', function(name)
            local ok, report = veri_verify_name(name)
            if ok then return R.Ok(report) end
            return R.Err(report)
        end),
        run = R.fn('Veri.run', function()
            local out = R.list()
            for name, _ in pairs(specs_by_name) do
                local ok, report = veri_verify_name(name)
                out[#out + 1] = ok and R.Ok(report) or R.Err(report)
            end
            return out
        end),
        specs = R.fn('Veri.specs', function() return veri_specs_report() end)
    }
    P["is_int"] = R.fn('is_int', function(v)
        return R.numeric(v) and not R.numberKey(v):find('.', 1, true)
    end)
    P["is_bool"] = R.fn('is_bool', function(v) return type(v) == 'boolean' end)
    P["is_str"] = R.fn('is_str', function(v) return type(v) == 'string' end)
    P["is_list"] = R.fn('is_list', function(v) return type(v) == 'table' and rawget(v, 'kind') == 'List' end)
    P["is_map"] = R.fn('is_map', function(v) return type(v) == 'table' and rawget(v, 'entries') ~= nil end)
    P["one_of"] = R.fn('one_of', function(value, options)
        if not R.is(options, 'List') then return false end
        for i = 1, #options do
            if R.eq(value, options[i]) then return true end
        end
        return false
    end)
end
-- ---- Live programming: versioned State cells, explicit migrations, safe policy hot-swap ----
do
    local schemas = {}
    local kernel_locked = {}
    local migrations = {}
    local all_cells = {}
    local function fn_hash(fn)
        local inner = type(fn) == 'table' and (rawget(fn, '__impl') or rawget(fn, 'fn')) or fn
        if type(inner) == 'function' then
            local ok, dumped = pcall(string.dump, inner)
            if ok and type(dumped) == 'string' then return R.sha256(dumped) end
        end
        return R.sha256(tostring(fn))
    end
    local function deep_copy(v, seen)
        if type(v) ~= 'table' then return v end
        if R.numeric and R.numeric(v) then return v end
        if rawget(v, '__crdt') then return v end
        local kind = rawget(v, 'kind')
        if kind == 'Atom' or kind == 'None' or kind == 'Pid' or kind == 'RemotePid' then return v end
        seen = seen or {}
        if seen[v] then return seen[v] end
        if kind == 'List' then
            local out = R.list(); seen[v] = out
            for i = 1, #v do out[i] = deep_copy(v[i], seen) end
            return out
        end
        if kind == 'Tuple' then
            local out = R.tuple(); seen[v] = out
            for i = 1, #v do out[i] = deep_copy(v[i], seen) end
            return out
        end
        if v.entries then
            local out = {kind = kind or 'Map', entries = {}, order = {}}
            seen[v] = out
            for _, e in ipairs(v.order) do R.set(out, deep_copy(e.key, seen), deep_copy(e.value, seen)) end
            return out
        end
        if kind and v.tag == true then
            local out = {kind = kind, tag = true}; seen[v] = out
            for i = 1, #v do out[i] = deep_copy(v[i], seen) end
            return out
        end
        return v
    end
    local function validate_value(schema, version, value)
        local versions = schemas[schema]
        assert(versions and versions[version], 'unknown schema ' .. tostring(schema) .. ' version ' .. tostring(version))
        local validator = versions[version].validator
        local ok, result = pcall(R.call, validator, value)
        if not ok then error('schema validation error: ' .. R.str(result), 0) end
        if not result then error('schema validation failed for ' .. tostring(schema) .. ' v' .. tostring(version), 0) end
        return true
    end
    local function define_schema(name, version, validator, is_kernel)
        assert(type(name) == 'string' and name ~= '', 'schema name must be a string')
        assert(R.numeric(version), 'schema version must be an integer')
        local key = R.numberKey(version)
        if key:find('.', 1, true) then error('schema version must be an integer', 0) end
        local vnum = tonumber(key)
        assert(vnum and vnum > 0 and vnum % 1 == 0, 'schema version must be a positive integer')
        assert(type(validator) == 'function' or (type(validator) == 'table' and validator.kind == 'Fn'), 'schema validator must be a function')
        local hash = '#' .. fn_hash(validator):sub(1, 16)
        if is_kernel then kernel_locked[name] = true end
        if kernel_locked[name] and not is_kernel then
            error('kernel schema "' .. name .. '" requires State.evolve_kernel for explicit audited changes', 0)
        end
        if not schemas[name] then schemas[name] = {} end
        local existing = schemas[name][vnum]
        if existing then
            if existing.hash ~= hash then
                error('schema ' .. name .. ' v' .. tostring(vnum) .. ' is immutable', 0)
            end
            return hash
        end
        schemas[name][vnum] = {validator = validator, hash = hash, kernel = is_kernel == true}
        return hash
    end
    local function make_cell(name, schema, version, initial)
        assert(type(name) == 'string' and name ~= '', 'State.cell name must be a string')
        local version_num = tonumber(R.numberKey(version))
        assert(version_num and version_num % 1 == 0, 'State.cell version must be an integer')
        local versions = schemas[schema]
        if not (versions and versions[version_num]) then
            error('State.cell: unknown schema ' .. tostring(schema) .. ' version ' .. tostring(version), 0)
        end
        local value = deep_copy(initial)
        validate_value(schema, version_num, value)
        local cell = {
            kind = 'StateCell', __crdt = true,
            name = name, schema = schema, version = version_num,
            value = value, history = {}
        }
        all_cells[#all_cells + 1] = cell
        return cell
    end
    local function cell_get(cell) return deep_copy(cell.value) end
    local function cell_set(cell, value)
        local copied = deep_copy(value)
        validate_value(cell.schema, cell.version, copied)
        cell.history[#cell.history + 1] = {version = cell.version, value = deep_copy(cell.value)}
        cell.value = copied
        return deep_copy(cell.value)
    end
    local function cell_update(cell, fn)
        local current = deep_copy(cell.value)
        local next_value = R.call(fn, current)
        return cell_set(cell, next_value)
    end
    local function cell_snapshot(cell)
        return R.map('StateSnapshot', {
            R.atom('name'), cell.name,
            R.atom('schema'), cell.schema,
            R.atom('version'), cell.version,
            R.atom('value'), deep_copy(cell.value)
        })
    end
    local function state_migrate(cell, target_version, migrator)
        assert(type(cell) == 'table' and cell.kind == 'StateCell', 'State.migrate expects a StateCell')
        local target = tonumber(R.numberKey(target_version))
        if not target or target % 1 ~= 0 or target <= 0 then
            return R.Err('migration target must be a positive integer')
        end
        local versions = schemas[cell.schema]
        if not (versions and versions[target]) then
            return R.Err('unknown schema migration target: ' .. tostring(cell.schema) .. ' v' .. tostring(target))
        end
        if target == cell.version then
            local ok, err = pcall(validate_value, cell.schema, target, cell.value)
            if ok then return R.Ok(target) end
            return R.Err(R.str(err))
        end
        local backup_value = deep_copy(cell.value)
        local backup_version = cell.version
        local ok, err = pcall(function()
            local current = deep_copy(cell.value)
            if migrator ~= nil and migrator ~= R.None then
                current = R.call(migrator, current)
                validate_value(cell.schema, target, current)
            else
                if target < cell.version then
                    error('no registered downward migration from v' .. tostring(cell.version) .. ' to v' .. tostring(target), 0)
                end
                local v = cell.version
                while v < target do
                    local step = migrations[cell.schema .. ':' .. tostring(v) .. '->' .. tostring(v + 1)]
                    if not step then
                        error('missing state migration ' .. cell.schema .. ' v' .. tostring(v) .. ' -> v' .. tostring(v + 1), 0)
                    end
                    current = R.call(step.fn, current)
                    validate_value(cell.schema, v + 1, current)
                    v = v + 1
                end
            end
            cell.history[#cell.history + 1] = {version = backup_version, value = deep_copy(backup_value)}
            cell.value = deep_copy(current)
            cell.version = target
        end)
        if not ok then
            cell.value = backup_value
            cell.version = backup_version
            return R.Err(R.str(err))
        end
        return R.Ok(target)
    end
    R.crdt_methods.StateCell = {
        get = function(self) return cell_get(self) end,
        set = function(self, value) return cell_set(self, value) end,
        update = function(self, fn) return cell_update(self, fn) end,
        migrate = function(self, target, migrator) return state_migrate(self, target, migrator) end,
        version = function(self) return self.version end,
        schema = function(self) return self.schema end,
        snapshot = function(self) return cell_snapshot(self) end
    }
    R.state_checkpoint = function()
        local out = {}
        for i, cell in ipairs(all_cells) do
            out[i] = {cell = cell, value = deep_copy(cell.value), version = cell.version}
        end
        return out
    end
    R.state_restore_checkpoint = function(cp)
        for _, item in ipairs(cp) do
            item.cell.value = deep_copy(item.value)
            item.cell.version = item.version
        end
    end
    P["State"] = {
        __module = true,
        define = R.fn('State.define', function(name, version, validator)
            return define_schema(name, version, validator, false)
        end),
        kernel = R.fn('State.kernel', function(name, version, validator)
            return define_schema(name, version, validator, true)
        end),
        evolve_kernel = R.fn('State.evolve_kernel', function(name, version, validator)
            return define_schema(name, version, validator, true)
        end),
        migration = R.fn('State.migration', function(schema, from, to, fn)
            local a = tonumber(R.numberKey(from))
            local b = tonumber(R.numberKey(to))
            assert(a and b and a % 1 == 0 and b % 1 == 0, 'migration versions must be integers')
            local key = schema .. ':' .. tostring(a) .. '->' .. tostring(b)
            local h = fn_hash(fn)
            if migrations[key] then
                if migrations[key].hash ~= h then error('migration is immutable: ' .. key, 0) end
                return R.None
            end
            migrations[key] = {fn = fn, hash = h}
            return R.None
        end),
        cell = R.fn('State.cell', function(name, schema, version, initial)
            return make_cell(name, schema, version, initial)
        end),
        migrate = R.fn('State.migrate', function(cell, target, migrator)
            return state_migrate(cell, target, migrator)
        end),
        validate = R.fn('State.validate', function(schema, version, value)
            local ok, err = pcall(validate_value, schema, tonumber(R.numberKey(version)), value)
            if ok then return R.Ok(true) end
            return R.Err(R.str(err))
        end),
        snapshot = R.fn('State.snapshot', function(cell) return cell_snapshot(cell) end),
        checkpoint = R.fn('State.checkpoint', function() return R.state_checkpoint() end)
    }

    -- ---- Live policy deployment pipeline: verify -> shadow -> migrate -> atomic bind -> rollback ----
    local live_history = {}
    local live_stack = {}
    local live_config = {}
    local live_seq = 0
    local function opt(options, key, default)
        if options == nil or options == R.None then return default end
        local v = R.get(options, R.atom(key))
        if v == nil then v = R.get(options, key) end
        if v == nil then return default end
        return v
    end
    local function live_fail(reason, extra)
        local fields = {R.atom('status'), 'rejected', R.atom('reason'), reason}
        if extra then
            for k, v in pairs(extra) do
                fields[#fields + 1] = R.atom(k)
                fields[#fields + 1] = v
            end
        end
        return R.Err(R.map('LiveReport', fields))
    end
    local function live_deploy(alias, target, options)
        live_seq = live_seq + 1
        local prev_hash = R.semantic_hash(alias)
        if prev_hash == R.None then prev_hash = nil end
        local candidate_hash = nil
        local candidate_fn = nil
        if type(target) == 'string' then
            local existing = R.semantic_function(target)
            if existing ~= nil then
                candidate_hash = R.semantic_hash(target)
                if candidate_hash == R.None then candidate_hash = nil end
                candidate_fn = existing
            else
                local temp_alias = '__live_stage_' .. tostring(live_seq)
                local verify_source = opt(options, 'verify_source', nil)
                local ok, result = R.semantic_publish(temp_alias, target, verify_source)
                if not ok then return live_fail('publish failed: ' .. tostring(result)) end
                candidate_hash = result
                candidate_fn = R.semantic_function(candidate_hash)
            end
        else
            return live_fail('Live.deploy expects a semantic hash/alias or Lua source string')
        end
        if candidate_fn == nil then return live_fail('candidate function not found') end
        local wrapped = R.contract_wrap_for(alias, candidate_fn)
        if wrapped ~= candidate_fn then
            local wrap_alias = '__live_wrapped_' .. tostring(live_seq)
            candidate_hash = R.semantic_rebind(wrap_alias, wrapped)
            candidate_fn = wrapped
        end
        local vok, verr = R.veri_ensure_alias(alias, candidate_fn)
        if not vok then return live_fail('formal verification failed: ' .. tostring(verr), {hash = candidate_hash}) end
        local sok, serr = R.semantic_verify(candidate_hash)
        if not sok then return live_fail('semantic verification failed: ' .. tostring(serr), {hash = candidate_hash}) end
        local shadow_report = R.list()
        local shadow_diffs = 0
        local shadow_samples = opt(options, 'shadow', nil)
        local strict_shadow = opt(options, 'strict_shadow', false) == true
        local old_fn = prev_hash ~= nil and R.semantic_function(prev_hash) or nil
        if shadow_samples ~= nil and shadow_samples ~= R.None and R.is(shadow_samples, 'List') then
            for _, sample in ipairs(shadow_samples) do
                local args = {}
                if R.is(sample, 'List') then
                    for i = 1, #sample do args[i] = sample[i] end
                else
                    args[1] = sample
                end
                local nok, nres = pcall(R.call, candidate_fn, unpack(args, 1, #args))
                if not nok then
                    return live_fail('shadow traffic candidate error: ' .. R.str(nres), {hash = candidate_hash})
                end
                local same = true
                local old_res = R.None
                if old_fn then
                    local ook, ores = pcall(R.call, old_fn, unpack(args, 1, #args))
                    if not ook then
                        same = false
                        old_res = R.Err(R.str(ores))
                    else
                        old_res = ores
                        if not R.eq(nres, ores) then same = false end
                    end
                end
                if not same then
                    shadow_diffs = shadow_diffs + 1
                    shadow_report[#shadow_report + 1] = R.map('ShadowDiff', {
                        R.atom('args'), R.list(unpack(args, 1, #args)),
                        R.atom('old'), old_res,
                        R.atom('new'), nres
                    })
                end
            end
            if strict_shadow and shadow_diffs > 0 then
                return live_fail('shadow traffic detected behavior differences', {
                    hash = candidate_hash, shadow_diffs = shadow_diffs, shadow = shadow_report
                })
            end
        end
        local checkpoint = R.state_checkpoint()
        local migrated = false
        local migrate_fn = opt(options, 'migrate', nil)
        if migrate_fn ~= nil and migrate_fn ~= R.None then
            local mok, mres = pcall(R.call, migrate_fn)
            if not mok or mres == false or (type(mres) == 'table' and rawget(mres, 'kind') == 'Err') then
                R.state_restore_checkpoint(checkpoint)
                return live_fail('state migration failed: ' .. R.str(mres), {hash = candidate_hash})
            end
            migrated = true
        end
        local bok, bound = R.semantic_bind(alias, candidate_hash)
        if not bok then
            R.state_restore_checkpoint(checkpoint)
            return live_fail('activation failed: ' .. tostring(bound), {hash = candidate_hash})
        end
        local record = {
            hash = bound, previous = prev_hash,
            shadow_checked = shadow_samples ~= nil and shadow_samples ~= R.None,
            shadow_diffs = shadow_diffs, migrated = migrated,
            auto_rollback = opt(options, 'auto_rollback', false) == true
        }
        if not live_history[alias] then live_history[alias] = {} end
        if not live_stack[alias] then live_stack[alias] = {} end
        table.insert(live_history[alias], record)
        table.insert(live_stack[alias], bound)
        live_config[alias] = {auto_rollback = record.auto_rollback}
        return R.Ok(R.map('LiveReport', {
            R.atom('status'), 'active',
            R.atom('alias'), alias,
            R.atom('hash'), bound,
            R.atom('previous'), prev_hash == nil and R.None or prev_hash,
            R.atom('shadow_checked'), record.shadow_checked,
            R.atom('shadow_diffs'), shadow_diffs,
            R.atom('shadow'), shadow_report,
            R.atom('migrated'), migrated
        }))
    end
    local function live_rollback(alias)
        local stack = live_stack[alias]
        if not stack or #stack < 2 then return R.Err('no previous version to roll back to') end
        local current = stack[#stack]
        local target = stack[#stack - 1]
        local ok, result = R.semantic_bind(alias, target)
        if not ok then return R.Err('rollback failed: ' .. tostring(result)) end
        table.remove(stack)
        local hist = live_history[alias]
        if not hist then hist = {}; live_history[alias] = hist end
        table.insert(hist, {
            hash = target, previous = current,
            shadow_checked = false, shadow_diffs = 0, migrated = false,
            auto_rollback = live_config[alias] and live_config[alias].auto_rollback or false,
            rollback = true
        })
        return R.Ok(target)
    end
    local function live_call(alias, ...)
        local fn = R.semantic_function(alias)
        if fn == nil then error('no active Live policy for ' .. tostring(alias), 0) end
        local ok, result = pcall(R.call, fn, ...)
        if ok then return result end
        local cfg = live_config[alias]
        local hist = live_history[alias]
        if cfg and cfg.auto_rollback and hist and #hist > 0 then
            local last = hist[#hist]
            if last.previous then
                local rok = live_rollback(alias)
                if R.is(rok, 'Ok') then
                    local old_fn = R.semantic_function(alias)
                    if old_fn then return R.call(old_fn, ...) end
                end
            end
        end
        error(result, 0)
    end
    local function live_history_report(alias)
        local out = R.list()
        for _, rec in ipairs(live_history[alias] or {}) do
            out[#out + 1] = R.map('LiveVersion', {
                R.atom('hash'), rec.hash,
                R.atom('previous'), rec.previous == nil and R.None or rec.previous,
                R.atom('shadow_checked'), rec.shadow_checked == true,
                R.atom('shadow_diffs'), rec.shadow_diffs or 0,
                R.atom('migrated'), rec.migrated == true,
                R.atom('rollback'), rec.rollback == true
            })
        end
        return out
    end
    P["Live"] = {
        __module = true,
        deploy = R.fn('Live.deploy', function(alias, target, options) return live_deploy(alias, target, options) end),
        call = R.fn('Live.call', function(alias, ...) return live_call(alias, ...) end),
        rollback = R.fn('Live.rollback', function(alias) return live_rollback(alias) end),
        active = R.fn('Live.active', function(alias)
            local h = R.semantic_hash(alias)
            if h == R.None then return R.None end
            return h
        end),
        history = R.fn('Live.history', function(alias) return live_history_report(alias) end)
    }
end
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
P["range"] = R.fn("range",assert(R["range"]),"Build a list of integers from start toward stop (stop excluded). Direction follows start/stop; step must be a positive integer and defaults to one.")
P["__range"] = R.fn("__range",assert(R["range_expr"]),"Internal range operator with explicit open bounds.")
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
P["__slice"] = R.fn("__slice",assert(R["slice_get"]),"Slice or index one or more dimensions with runtime bounds checks.")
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


