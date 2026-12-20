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
local v43 = R.list("Lua","print","str","len","read_file","write_file","unwrap","push_back","push","join","remove","cli_args","exit","env","slice","is_some","contains","range")
local v44 = R.list()
v1 = R.fn("is_letter",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v45 = R.patternArg(A,K,0,"c")

do
do return (((R.bin(">=",v45,R.num("65")) and R.bin("<=",v45,R.num("90"))) or (R.bin(">=",v45,R.num("97")) and R.bin("<=",v45,R.num("122")))) or R.bin("==",v45,R.num("95"))) end

end
return R.None
end end
error("no matching clause for is_letter") end)
v2 = R.fn("is_digit",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v46 = R.patternArg(A,K,0,"c")

do
do return (R.bin(">=",v46,R.num("48")) and R.bin("<=",v46,R.num("57"))) end

end
return R.None
end end
error("no matching clause for is_digit") end)
v3 = R.fn("is_space",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v47 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v47,R.num("32")) or R.bin("==",v47,R.num("9"))) end

end
return R.None
end end
error("no matching clause for is_space") end)
v4 = R.fn("is_newline",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"c"},false,false) then
local v48 = R.patternArg(A,K,0,"c")

do
do return (R.bin("==",v48,R.num("10")) or R.bin("==",v48,R.num("13"))) end

end
return R.None
end end
error("no matching clause for is_newline") end)
v5 = R.fn("newline_len",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src","i","n"},false,false) then
local v49 = R.patternArg(A,K,0,"src")
local v50 = R.patternArg(A,K,1,"i")
local v51 = R.patternArg(A,K,2,"n")

do
if (((R.bin("<=",v50,v51) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v49,v50),R.num("13"))) and R.bin("<=",R.bin("+",v50,R.num("1")),v51)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v49,R.bin("+",v50,R.num("1"))),R.num("10"))) then
do return R.num("2") end
end
do return R.num("1") end

end
return R.None
end end
error("no matching clause for newline_len") end)
v6 = R.fn("lex_at_line_start",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v52 = R.patternArg(A,K,0,"st")

do
if ((not R.get(v52,R.num("3"))) or R.bin("!=",R.get(v52,R.num("4")),R.num("0"))) then
do return true end
end
local v53 = R.get(v52,R.num("0"))
local v54 = R.get(v52,R.num("2"))
local v55 = R.get(v52,R.num("1"))
local v56 = R.num("0")
while (R.bin("<=",v55,v54) and R.call(v3,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v53,v55))) do
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v53,v55),R.num("9")) then
v56 = R.assign(v56,R.bin("+",v56,R.num("4")))
else
v56 = R.assign(v56,R.bin("+",v56,R.num("1")))
end
v55 = R.assign(v55,R.bin("+",v55,R.num("1")))
end
if R.bin(">",v55,v54) then
R.set(v52,R.num("1"),v55)
do return false end
end
local v57 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v53,v55)
if R.call(v4,v57) then
v55 = R.assign(v55,R.bin("+",v55,R.call(v5,v53,v55,v54)))
R.set(v52,R.num("1"),v55)
do return false end
end
if ((R.bin("==",v57,R.num("47")) and R.bin("<=",R.bin("+",v55,R.num("1")),v54)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v53,R.bin("+",v55,R.num("1"))),R.num("47"))) then
while (R.bin("<=",v55,v54) and (not R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v53,v55)))) do
v55 = R.assign(v55,R.bin("+",v55,R.num("1")))
end
R.set(v52,R.num("1"),v55)
do return false end
end
local v58 = R.get(v52,R.num("6"))
local v59 = R.get(v58,R.bin("-",R.call(P["len"],v58),R.num("1")))
if R.bin(">",v56,v59) then
R.call(P["push_back"],v58,v56)
R.call(P["push_back"],R.get(v52,R.num("5")),R.list("indent",""))
elseif R.bin("<",v56,v59) then
while (R.bin(">",R.call(P["len"],v58),R.num("1")) and R.bin("<",v56,R.get(v58,R.bin("-",R.call(P["len"],v58),R.num("1"))))) do
R.call(P["remove"],v58,R.bin("-",R.call(P["len"],v58),R.num("1")))
R.call(P["push_back"],R.get(v52,R.num("5")),R.list("dedent",""))
end
end
R.set(v52,R.num("1"),v55)
R.set(v52,R.num("3"),false)
do return true end

end
return R.None
end end
error("no matching clause for lex_at_line_start") end)
v7 = R.fn("scan_one",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"st"},false,false) then
local v60 = R.patternArg(A,K,0,"st")

do
local v61 = R.get(v60,R.num("0"))
local v62 = R.get(v60,R.num("2"))
local v63 = R.get(v60,R.num("1"))
local v64 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,v63)
if R.call(v3,v64) then
R.set(v60,R.num("1"),R.bin("+",v63,R.num("1")))
do return R["None"] end
end
if R.call(v4,v64) then
if R.bin("==",R.get(v60,R.num("4")),R.num("0")) then
R.call(P["push_back"],R.get(v60,R.num("5")),R.list("nl","\n"))
R.set(v60,R.num("3"),true)
end
R.set(v60,R.num("1"),R.bin("+",v63,R.call(v5,v61,v63,v62)))
do return R["None"] end
end
if ((R.bin("==",v64,R.num("47")) and R.bin("<=",R.bin("+",v63,R.num("1")),v62)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,R.bin("+",v63,R.num("1"))),R.num("47"))) then
local v65 = v63
while (R.bin("<=",v65,v62) and (not R.call(v4,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,v65)))) do
v65 = R.assign(v65,R.bin("+",v65,R.num("1")))
end
R.set(v60,R.num("1"),v65)
do return R["None"] end
end
if ((R.bin("==",v64,R.num("47")) and R.bin("<=",R.bin("+",v63,R.num("1")),v62)) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,R.bin("+",v63,R.num("1"))),R.num("42"))) then
local v66 = R.bin("+",v63,R.num("2"))
while (R.bin("<=",R.bin("+",v66,R.num("1")),v62) and (not (R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,v66),R.num("42")) and R.bin("==",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,R.bin("+",v66,R.num("1"))),R.num("47"))))) do
v66 = R.assign(v66,R.bin("+",v66,R.num("1")))
end
R.set(v60,R.num("1"),R.bin("+",v66,R.num("2")))
do return R["None"] end
end
if R.bin("==",v64,R.num("34")) then
local v67 = R.bin("+",v63,R.num("1"))
while R.bin("<=",v67,v62) do
local v68 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,v67)
if R.bin("==",v68,R.num("92")) then
v67 = R.assign(v67,R.bin("+",v67,R.num("2")))
elseif R.bin("==",v68,R.num("34")) then
v67 = R.assign(v67,R.bin("+",v67,R.num("1")))
break
else
v67 = R.assign(v67,R.bin("+",v67,R.num("1")))
end
end
R.call(P["push_back"],R.get(v60,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v61,v63,R.bin("-",v67,R.num("1")))))
R.set(v60,R.num("1"),v67)
do return R["None"] end
end
if R.bin("==",v64,R.num("96")) then
local v69 = R.bin("+",v63,R.num("1"))
while (R.bin("<=",v69,v62) and R.bin("!=",R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,v69),R.num("96"))) do
v69 = R.assign(v69,R.bin("+",v69,R.num("1")))
end
v69 = R.assign(v69,R.bin("+",v69,R.num("1")))
R.call(P["push_back"],R.get(v60,R.num("5")),R.list("str",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v61,v63,R.bin("-",v69,R.num("1")))))
R.set(v60,R.num("1"),v69)
do return R["None"] end
end
if R.call(v2,v64) then
local v70 = v63
while (R.bin("<=",v70,v62) and R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,v70))) do
v70 = R.assign(v70,R.bin("+",v70,R.num("1")))
end
R.call(P["push_back"],R.get(v60,R.num("5")),R.list("num",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v61,v63,R.bin("-",v70,R.num("1")))))
R.set(v60,R.num("1"),v70)
do return R["None"] end
end
if R.call(v1,v64) then
local v71 = v63
while (R.bin("<=",v71,v62) and (R.call(v1,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,v71)) or R.call(v2,R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v61,v71)))) do
v71 = R.assign(v71,R.bin("+",v71,R.num("1")))
end
R.call(P["push_back"],R.get(v60,R.num("5")),R.list("name",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v61,v63,R.bin("-",v71,R.num("1")))))
R.set(v60,R.num("1"),v71)
do return R["None"] end
end
local v72 = ""
if R.bin("<=",R.bin("+",v63,R.num("1")),v62) then
v72 = R.assign(v72,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v61,v63,R.bin("+",v63,R.num("1"))))
end
if (((((((R.bin("==",v72,":=") or R.bin("==",v72,"==")) or R.bin("==",v72,"!=")) or R.bin("==",v72,">=")) or R.bin("==",v72,"<=")) or R.bin("==",v72,"&&")) or R.bin("==",v72,"||")) or R.bin("==",v72,"->")) then
R.call(P["push_back"],R.get(v60,R.num("5")),R.list("op",v72))
R.set(v60,R.num("1"),R.bin("+",v63,R.num("2")))
do return R["None"] end
end
local v73 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v61,v63,v63)
if (R.bin("==",v73,"(") or R.bin("==",v73,"[")) then
R.set(v60,R.num("4"),R.bin("+",R.get(v60,R.num("4")),R.num("1")))
elseif (R.bin("==",v73,")") or R.bin("==",v73,"]")) then
R.set(v60,R.num("4"),R.bin("-",R.get(v60,R.num("4")),R.num("1")))
end
R.call(P["push_back"],R.get(v60,R.num("5")),R.list("op",v73))
R.set(v60,R.num("1"),R.bin("+",v63,R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for scan_one") end)
v8 = R.fn("lex",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"src"},false,false) then
local v74 = R.patternArg(A,K,0,"src")

do
local v75 = R.list(v74,R.num("1"),R.call(P["len"],v74),true,R.num("0"),R.list(),R.list(R.num("0")))
while R.bin("<=",R.get(v75,R.num("1")),R.get(v75,R.num("2"))) do
local v76 = R.call(v6,v75)
if (v76 and R.bin("<=",R.get(v75,R.num("1")),R.get(v75,R.num("2")))) then
R.call(v7,v75)
end
end
local v77 = R.get(v75,R.num("5"))
if (R.bin("==",R.call(P["len"],v77),R.num("0")) or R.bin("!=",R.get(R.get(v77,R.bin("-",R.call(P["len"],v77),R.num("1"))),R.num("0")),"nl")) then
R.call(P["push_back"],v77,R.list("nl","\n"))
end
local v78 = R.get(v75,R.num("6"))
while R.bin(">",R.call(P["len"],v78),R.num("1")) do
R.call(P["remove"],v78,R.bin("-",R.call(P["len"],v78),R.num("1")))
R.call(P["push_back"],v77,R.list("dedent",""))
end
R.call(P["push_back"],v77,R.list("eof",""))
do return v77 end

end
return R.None
end end
error("no matching clause for lex") end)
v9 = R.fn("fail",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"msg"},false,false) then
local v79 = R.patternArg(A,K,0,"msg")

do
R.call(R["print"],R.bin("+","simpc: ",v79))
R.call(P["exit"],R.num("1"))
do return R["None"] end

end
return R.None
end end
error("no matching clause for fail") end)
v10 = R.fn("tk",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v80 = R.patternArg(A,K,0,"ps")

do
local v81 = R.get(v80,R.num("0"))
local v82 = R.get(v80,R.num("1"))
if R.bin("<",v82,R.call(P["len"],v81)) then
do return R.get(v81,v82) end
end
do return R.list("eof","") end

end
return R.None
end end
error("no matching clause for tk") end)
v11 = R.fn("tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v83 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v10,v83),R.num("1")) end

end
return R.None
end end
error("no matching clause for tt") end)
v12 = R.fn("tk_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v84 = R.patternArg(A,K,0,"ps")

do
do return R.get(R.call(v10,v84),R.num("0")) end

end
return R.None
end end
error("no matching clause for tk_kind") end)
v13 = R.fn("next_tt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v85 = R.patternArg(A,K,0,"ps")

do
local v86 = R.get(v85,R.num("0"))
local v87 = R.bin("+",R.get(v85,R.num("1")),R.num("1"))
if R.bin("<",v87,R.call(P["len"],v86)) then
do return R.get(R.get(v86,v87),R.num("1")) end
end
do return "" end

end
return R.None
end end
error("no matching clause for next_tt") end)
v14 = R.fn("adv",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v88 = R.patternArg(A,K,0,"ps")

do
R.set(v88,R.num("1"),R.bin("+",R.get(v88,R.num("1")),R.num("1")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for adv") end)
v15 = R.fn("eat",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v89 = R.patternArg(A,K,0,"ps")
local v90 = R.patternArg(A,K,1,"text")

do
if R.bin("==",R.call(v11,v89),v90) then
R.call(v14,v89)
do return true end
end
do return false end

end
return R.None
end end
error("no matching clause for eat") end)
v16 = R.fn("need",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","text"},false,false) then
local v91 = R.patternArg(A,K,0,"ps")
local v92 = R.patternArg(A,K,1,"text")

do
if (not R.call(v15,v91,v92)) then
R.call(v9,R.bin("+",R.bin("+",R.bin("+","expected ",v92)," got "),R.call(v11,v91)))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for need") end)
v17 = R.fn("need_kind",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","kind"},false,false) then
local v93 = R.patternArg(A,K,0,"ps")
local v94 = R.patternArg(A,K,1,"kind")

do
if R.bin("!=",R.call(v12,v93),v94) then
R.call(v9,R.bin("+",R.bin("+",R.bin("+","expected ",v94)," token got "),R.call(v12,v93)))
end
R.call(v14,v93)
do return R["None"] end

end
return R.None
end end
error("no matching clause for need_kind") end)
v18 = R.fn("prec",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"oper"},false,false) then
local v95 = R.patternArg(A,K,0,"oper")

do
if (R.bin("==",v95,"or") or R.bin("==",v95,"||")) then
do return R.num("1") end
end
if (R.bin("==",v95,"and") or R.bin("==",v95,"&&")) then
do return R.num("2") end
end
if (((((R.bin("==",v95,"==") or R.bin("==",v95,"!=")) or R.bin("==",v95,"<")) or R.bin("==",v95,"<=")) or R.bin("==",v95,">")) or R.bin("==",v95,">=")) then
do return R.num("3") end
end
if (R.bin("==",v95,"+") or R.bin("==",v95,"-")) then
do return R.num("4") end
end
if ((R.bin("==",v95,"*") or R.bin("==",v95,"/")) or R.bin("==",v95,"%")) then
do return R.num("5") end
end
do return R.num("0") end

end
return R.None
end end
error("no matching clause for prec") end)
v19 = R.fn("parse_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v96 = R.patternArg(A,K,0,"ps")

do
local v97 = R.list()
while R.bin("!=",R.call(v12,v96),"eof") do
if R.bin("==",R.call(v12,v96),"nl") then
R.call(v14,v96)
else
R.call(P["push_back"],v97,R.call(v25,v96))
end
end
do return v97 end

end
return R.None
end end
error("no matching clause for parse_program") end)
v20 = R.fn("parse_block",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v98 = R.patternArg(A,K,0,"ps")

do
R.call(v17,v98,"nl")
R.call(v17,v98,"indent")
local v99 = R.list()
while (R.bin("!=",R.call(v12,v98),"dedent") and R.bin("!=",R.call(v12,v98),"eof")) do
if R.bin("==",R.call(v12,v98),"nl") then
R.call(v14,v98)
else
R.call(P["push_back"],v99,R.call(v25,v98))
end
end
R.call(v17,v98,"dedent")
do return v99 end

end
return R.None
end end
error("no matching clause for parse_block") end)
v21 = R.fn("parse_if",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v100 = R.patternArg(A,K,0,"ps")

do
R.call(v14,v100)
local v101 = R.list()
local v102 = R.call(v26,v100)
R.call(v16,v100,":")
local v103 = R.call(v20,v100)
R.call(P["push_back"],v101,R.list(v102,v103))
while R.bin("==",R.call(v11,v100),"elif") do
R.call(v14,v100)
local v104 = R.call(v26,v100)
R.call(v16,v100,":")
local v105 = R.call(v20,v100)
R.call(P["push_back"],v101,R.list(v104,v105))
end
local v106 = R.list()
if R.bin("==",R.call(v11,v100),"else") then
R.call(v14,v100)
R.call(v16,v100,":")
v106 = R.assign(v106,R.call(v20,v100))
end
do return R.list("if",v101,v106) end

end
return R.None
end end
error("no matching clause for parse_if") end)
v22 = R.fn("parse_while",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v107 = R.patternArg(A,K,0,"ps")

do
R.call(v14,v107)
local v108 = R.call(v26,v107)
R.call(v16,v107,":")
local v109 = R.call(v20,v107)
do return R.list("while",v108,v109) end

end
return R.None
end end
error("no matching clause for parse_while") end)
v23 = R.fn("parse_for",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v110 = R.patternArg(A,K,0,"ps")

do
R.call(v14,v110)
local v111 = R.call(v11,v110)
R.call(v14,v110)
R.call(v16,v110,"in")
local v112 = R.call(v26,v110)
R.call(v16,v110,":")
local v113 = R.call(v20,v110)
do return R.list("for",v111,v112,v113) end

end
return R.None
end end
error("no matching clause for parse_for") end)
v24 = R.fn("parse_function",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v114 = R.patternArg(A,K,0,"ps")

do
R.call(v14,v114)
local v115 = R.call(v11,v114)
R.call(v14,v114)
R.call(v16,v114,"(")
local v116 = R.list()
if (not R.call(v15,v114,")")) then
while true do
local v117 = R.call(v11,v114)
R.call(P["push_back"],v116,v117)
R.call(v14,v114)
if R.call(v15,v114,":") then
while ((R.bin("!=",R.call(v11,v114),",") and R.bin("!=",R.call(v11,v114),")")) and R.bin("!=",R.call(v11,v114),"")) do
R.call(v14,v114)
end
end
if (not R.call(v15,v114,",")) then
R.call(v16,v114,")")
break
end
end
end
if R.call(v15,v114,":") then
while (R.bin("!=",R.call(v11,v114),"=") and R.bin("!=",R.call(v11,v114),"")) do
R.call(v14,v114)
end
end
R.call(v16,v114,"=")
local v118 = R.call(v20,v114)
do return R.list("fun",v115,v116,v118) end

end
return R.None
end end
error("no matching clause for parse_function") end)
v25 = R.fn("parse_statement",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v119 = R.patternArg(A,K,0,"ps")

do
local v120 = R.call(v10,v119)
local v121 = R.get(v120,R.num("1"))
if R.bin("==",v121,"fun") then
do return R.call(v24,v119) end
end
if R.bin("==",v121,"if") then
do return R.call(v21,v119) end
end
if R.bin("==",v121,"while") then
do return R.call(v22,v119) end
end
if R.bin("==",v121,"for") then
do return R.call(v23,v119) end
end
if R.bin("==",v121,"return") then
R.call(v14,v119)
if R.bin("==",R.call(v12,v119),"nl") then
R.call(v17,v119,"nl")
do return R.list("return",R.list("none")) end
end
local v122 = R.call(v26,v119)
R.call(v17,v119,"nl")
do return R.list("return",v122) end
end
if R.bin("==",v121,"break") then
R.call(v14,v119)
R.call(v17,v119,"nl")
do return R.list("break") end
end
if (R.bin("==",R.get(v120,R.num("0")),"name") and R.bin("==",R.call(v13,v119),":=")) then
R.call(v14,v119)
R.call(v14,v119)
local v123 = R.call(v26,v119)
R.call(v17,v119,"nl")
do return R.list("decl",v121,v123) end
end
local v124 = R.call(v26,v119)
if R.bin("==",R.call(v11,v119),"=") then
R.call(v14,v119)
local v125 = R.call(v26,v119)
R.call(v17,v119,"nl")
do return R.list("assign",v124,v125) end
end
R.call(v17,v119,"nl")
do return R.list("expr",v124) end

end
return R.None
end end
error("no matching clause for parse_statement") end)
v26 = R.fn("parse_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v126 = R.patternArg(A,K,0,"ps")

do
do return R.call(v27,v126,R.num("1")) end

end
return R.None
end end
error("no matching clause for parse_expr") end)
v27 = R.fn("parse_binary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps","minp"},false,false) then
local v127 = R.patternArg(A,K,0,"ps")
local v128 = R.patternArg(A,K,1,"minp")

do
local v129 = R.call(v28,v127)
while true do
local v130 = R.call(v11,v127)
local v131 = R.call(v18,v130)
if (R.bin("==",v131,R.num("0")) or R.bin("<",v131,v128)) then
break
end
R.call(v14,v127)
local v132 = R.call(v27,v127,R.bin("+",v131,R.num("1")))
v129 = R.assign(v129,R.list("binary",v130,v129,v132))
end
do return v129 end

end
return R.None
end end
error("no matching clause for parse_binary") end)
v28 = R.fn("parse_unary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v133 = R.patternArg(A,K,0,"ps")

do
local v134 = R.call(v11,v133)
if ((R.bin("==",v134,"-") or R.bin("==",v134,"not")) or R.bin("==",v134,"!")) then
R.call(v14,v133)
do return R.list("unary",v134,R.call(v28,v133)) end
end
do return R.call(v29,v133) end

end
return R.None
end end
error("no matching clause for parse_unary") end)
v29 = R.fn("parse_postfix",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v135 = R.patternArg(A,K,0,"ps")

do
local v136 = R.call(v30,v135)
while true do
if R.bin("==",R.call(v11,v135),"(") then
R.call(v14,v135)
local v137 = R.list()
if (not R.call(v15,v135,")")) then
while true do
R.call(P["push_back"],v137,R.call(v26,v135))
if (not R.call(v15,v135,",")) then
R.call(v16,v135,")")
break
end
end
end
v136 = R.assign(v136,R.list("call",v136,v137))
elseif R.bin("==",R.call(v11,v135),".") then
R.call(v14,v135)
local v138 = R.call(v11,v135)
R.call(v14,v135)
v136 = R.assign(v136,R.list("field",v136,v138))
elseif R.bin("==",R.call(v11,v135),"[") then
R.call(v14,v135)
local v139 = R.call(v26,v135)
R.call(v16,v135,"]")
v136 = R.assign(v136,R.list("index",v136,v139))
else
break
end
end
do return v136 end

end
return R.None
end end
error("no matching clause for parse_postfix") end)
v30 = R.fn("parse_primary",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"ps"},false,false) then
local v140 = R.patternArg(A,K,0,"ps")

do
local v141 = R.call(v10,v140)
local v142 = R.get(v141,R.num("0"))
local v143 = R.get(v141,R.num("1"))
if R.bin("==",v143,"(") then
R.call(v14,v140)
local v144 = R.call(v26,v140)
R.call(v16,v140,")")
do return v144 end
end
if R.bin("==",v143,"[") then
R.call(v14,v140)
local v145 = R.list()
if (not R.call(v15,v140,"]")) then
while true do
R.call(P["push_back"],v145,R.call(v26,v140))
if (not R.call(v15,v140,",")) then
R.call(v16,v140,"]")
break
end
end
end
do return R.list("list",v145) end
end
R.call(v14,v140)
if R.bin("==",v142,"num") then
do return R.list("num",v143) end
end
if R.bin("==",v142,"str") then
do return R.list("str",v143) end
end
if (R.bin("==",v143,"true") or R.bin("==",v143,"false")) then
do return R.list("bool",v143) end
end
if R.bin("==",v143,"None") then
do return R.list("none") end
end
if R.bin("==",v142,"name") then
do return R.list("var",v143) end
end
R.call(v9,R.bin("+","unexpected token ",v143))
do return R.list("none") end

end
return R.None
end end
error("no matching clause for parse_primary") end)
v31 = R.fn("in_list",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"items","want"},false,false) then
local v146 = R.patternArg(A,K,0,"items")
local v147 = R.patternArg(A,K,1,"want")

do
for v148 in R.iter(v146) do
if true then
local v149 = v148

if R.bin("==",v149,v147) then
do return true end
end
end end
do return false end

end
return R.None
end end
error("no matching clause for in_list") end)
v32 = R.fn("is_builtin",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v150 = R.patternArg(A,K,0,"name")

do
do return R.call(v31,v43,v150) end

end
return R.None
end end
error("no matching clause for is_builtin") end)
v33 = R.fn("is_user_fn",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"name"},false,false) then
local v151 = R.patternArg(A,K,0,"name")

do
do return R.call(v31,v44,v151) end

end
return R.None
end end
error("no matching clause for is_user_fn") end)
v34 = R.fn("lua_quote",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"s"},false,false) then
local v152 = R.patternArg(A,K,0,"s")

do
local v153 = R.list()
R.call(P["push_back"],v153,"\"")
local v154 = R.num("1")
local v155 = R.call(P["len"],v152)
while R.bin("<=",v154,v155) do
local v156 = R.dot(R.field(R["Lua"],"string"),"byte",R["byte"],v152,v154)
if R.bin("==",v156,R.num("34")) then
R.call(P["push_back"],v153,"\\\"")
elseif R.bin("==",v156,R.num("92")) then
R.call(P["push_back"],v153,"\\\\")
elseif R.bin("==",v156,R.num("10")) then
R.call(P["push_back"],v153,"\\n")
elseif R.bin("==",v156,R.num("13")) then
R.call(P["push_back"],v153,"\\r")
elseif R.bin("==",v156,R.num("9")) then
R.call(P["push_back"],v153,"\\t")
else
R.call(P["push_back"],v153,R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v152,v154,v154))
end
v154 = R.assign(v154,R.bin("+",v154,R.num("1")))
end
R.call(P["push_back"],v153,"\"")
do return R.call(P["join"],v153,"") end

end
return R.None
end end
error("no matching clause for lua_quote") end)
v35 = R.fn("spaces",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"level"},false,false) then
local v157 = R.patternArg(A,K,0,"level")

do
local v158 = R.list()
local v159 = R.num("0")
while R.bin("<",v159,v157) do
R.call(P["push_back"],v158,"    ")
v159 = R.assign(v159,R.bin("+",v159,R.num("1")))
end
do return R.call(P["join"],v158,"") end

end
return R.None
end end
error("no matching clause for spaces") end)
v36 = R.fn("cg_args",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"args"},false,false) then
local v160 = R.patternArg(A,K,0,"args")

do
if R.bin("==",R.call(P["len"],v160),R.num("0")) then
do return "" end
end
local v161 = R.list()
for v162 in R.iter(v160) do
if true then
local v163 = v162

R.call(P["push_back"],v161,R.call(v37,v163))
end end
do return R.bin("+",", ",R.call(P["join"],v161,", ")) end

end
return R.None
end end
error("no matching clause for cg_args") end)
v37 = R.fn("cg_expr",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"node"},false,false) then
local v164 = R.patternArg(A,K,0,"node")

do
local v165 = R.get(v164,R.num("0"))
if R.bin("==",v165,"num") then
do return R.bin("+",R.bin("+","R.num(",R.call(v34,R.get(v164,R.num("1")))),")") end
end
if R.bin("==",v165,"str") then
local v166 = R.get(v164,R.num("1"))
if R.bin("==",R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("1"),R.num("1")),"`") then
local v167 = R.dot(R.field(R["Lua"],"string"),"sub",R["sub"],v166,R.num("2"),R.bin("-",R.call(P["len"],v166),R.num("1")))
do return R.call(v34,v167) end
end
do return v166 end
end
if R.bin("==",v165,"bool") then
do return R.get(v164,R.num("1")) end
end
if R.bin("==",v165,"none") then
do return "R.None" end
end
if R.bin("==",v165,"var") then
local v168 = R.get(v164,R.num("1"))
if R.call(v33,v168) then
do return R.bin("+","simp_",v168) end
end
if R.call(v32,v168) then
do return R.bin("+",R.bin("+","R[",R.call(v34,v168)),"]") end
end
do return R.bin("+","v_",v168) end
end
if R.bin("==",v165,"list") then
local v169 = R.get(v164,R.num("1"))
local v170 = R.list()
for v171 in R.iter(v169) do
if true then
local v172 = v171

R.call(P["push_back"],v170,R.call(v37,v172))
end end
do return R.bin("+",R.bin("+","R.list(",R.call(P["join"],v170,", ")),")") end
end
if R.bin("==",v165,"field") then
do return R.bin("+",R.bin("+",R.bin("+",R.call(v37,R.get(v164,R.num("1"))),"["),R.call(v34,R.get(v164,R.num("2")))),"]") end
end
if R.bin("==",v165,"index") then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.get(",R.call(v37,R.get(v164,R.num("1")))),", "),R.call(v37,R.get(v164,R.num("2")))),")") end
end
if R.bin("==",v165,"call") then
do return R.bin("+",R.bin("+",R.bin("+","R.call(",R.call(v37,R.get(v164,R.num("1")))),R.call(v36,R.get(v164,R.num("2")))),")") end
end
if R.bin("==",v165,"unary") then
local v173 = R.get(v164,R.num("1"))
local v174 = R.call(v37,R.get(v164,R.num("2")))
if (R.bin("==",v173,"not") or R.bin("==",v173,"!")) then
do return R.bin("+",R.bin("+","(not ",v174),")") end
end
if R.bin("==",v173,"-") then
do return R.bin("+",R.bin("+","R.neg(",v174),")") end
end
do return v174 end
end
if R.bin("==",v165,"binary") then
local v175 = R.get(v164,R.num("1"))
local v176 = R.call(v37,R.get(v164,R.num("2")))
local v177 = R.call(v37,R.get(v164,R.num("3")))
if (R.bin("==",v175,"and") or R.bin("==",v175,"&&")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v176)," and "),v177),")") end
end
if (R.bin("==",v175,"or") or R.bin("==",v175,"||")) then
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+","(",v176)," or "),v177),")") end
end
do return R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+","R.bin(",R.call(v34,v175)),", "),v176),", "),v177),")") end
end
do return "R.None" end

end
return R.None
end end
error("no matching clause for cg_expr") end)
v38 = R.fn("cg_body",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","stmts","level"},false,false) then
local v178 = R.patternArg(A,K,0,"lines")
local v179 = R.patternArg(A,K,1,"stmts")
local v180 = R.patternArg(A,K,2,"level")

do
for v181 in R.iter(v179) do
if true then
local v182 = v181

R.call(v39,v178,v182,v180)
end end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_body") end)
v39 = R.fn("cg_stmt",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node","level"},false,false) then
local v183 = R.patternArg(A,K,0,"lines")
local v184 = R.patternArg(A,K,1,"node")
local v185 = R.patternArg(A,K,2,"level")

do
local v186 = R.call(v35,v185)
local v187 = R.get(v184,R.num("0"))
if R.bin("==",v187,"decl") then
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v186,"local v_"),R.get(v184,R.num("1")))," = "),R.call(v37,R.get(v184,R.num("2")))))
elseif R.bin("==",v187,"assign") then
local v188 = R.get(v184,R.num("1"))
if R.bin("==",R.get(v188,R.num("0")),"var") then
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",R.bin("+",v186,"v_"),R.get(v188,R.num("1")))," = "),R.call(v37,R.get(v184,R.num("2")))))
elseif R.bin("==",R.get(v188,R.num("0")),"index") then
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",R.bin("+",v186,"R.set("),R.call(v37,R.get(v188,R.num("1")))),", "),R.call(v37,R.get(v188,R.num("2")))),", "),R.call(v37,R.get(v184,R.num("2")))),")"))
else
R.call(v9,"unsupported assignment target")
end
elseif R.bin("==",v187,"expr") then
R.call(P["push_back"],v183,R.bin("+",v186,R.call(v37,R.get(v184,R.num("1")))))
elseif R.bin("==",v187,"return") then
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",v186,"do return "),R.call(v37,R.get(v184,R.num("1"))))," end"))
elseif R.bin("==",v187,"break") then
R.call(P["push_back"],v183,R.bin("+",v186,"do break end"))
elseif R.bin("==",v187,"if") then
local v189 = R.get(v184,R.num("1"))
local v190 = R.get(v184,R.num("2"))
local v191 = true
for v192 in R.iter(v189) do
if true then
local v193 = v192

if v191 then
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",v186,"if "),R.call(v37,R.get(v193,R.num("0"))))," then"))
v191 = R.assign(v191,false)
else
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",v186,"elseif "),R.call(v37,R.get(v193,R.num("0"))))," then"))
end
R.call(v38,v183,R.get(v193,R.num("1")),R.bin("+",v185,R.num("1")))
end end
if R.bin(">",R.call(P["len"],v190),R.num("0")) then
R.call(P["push_back"],v183,R.bin("+",v186,"else"))
R.call(v38,v183,v190,R.bin("+",v185,R.num("1")))
end
R.call(P["push_back"],v183,R.bin("+",v186,"end"))
elseif R.bin("==",v187,"while") then
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",v186,"while "),R.call(v37,R.get(v184,R.num("1"))))," do"))
R.call(v38,v183,R.get(v184,R.num("2")),R.bin("+",v185,R.num("1")))
R.call(P["push_back"],v183,R.bin("+",v186,"end"))
elseif R.bin("==",v187,"for") then
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",v186,"for _item in R.iter("),R.call(v37,R.get(v184,R.num("2")))),") do"))
R.call(P["push_back"],v183,R.bin("+",R.bin("+",R.bin("+",v186,"    local v_"),R.get(v184,R.num("1")))," = _item"))
R.call(v38,v183,R.get(v184,R.num("3")),R.bin("+",v185,R.num("1")))
R.call(P["push_back"],v183,R.bin("+",v186,"end"))
elseif R.bin("==",v187,"fun") then
do return R["None"] end
else
R.call(v9,R.bin("+","unsupported statement ",v187))
end
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_stmt") end)
v40 = R.fn("cg_fun",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"lines","node"},false,false) then
local v194 = R.patternArg(A,K,0,"lines")
local v195 = R.patternArg(A,K,1,"node")

do
local v196 = R.get(v195,R.num("1"))
local v197 = R.get(v195,R.num("2"))
local v198 = R.list()
for v199 in R.iter(v197) do
if true then
local v200 = v199

R.call(P["push_back"],v198,R.bin("+","v_",v200))
end end
R.call(P["push_back"],v194,R.bin("+",R.bin("+",R.bin("+",R.bin("+","function simp_",v196),"("),R.call(P["join"],v198,", ")),")"))
R.call(v38,v194,R.get(v195,R.num("3")),R.num("1"))
R.call(P["push_back"],v194,"end")
do return R["None"] end

end
return R.None
end end
error("no matching clause for cg_fun") end)
v41 = R.fn("gen_program",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{"stmts"},false,false) then
local v201 = R.patternArg(A,K,0,"stmts")

do
v44 = R.assign(v44,R.list())
for v202 in R.iter(v201) do
if true then
local v203 = v202

if R.bin("==",R.get(v203,R.num("0")),"fun") then
R.call(P["push_back"],v44,R.get(v203,R.num("1")))
end
end end
local v204 = R.list()
for v205 in R.iter(v201) do
if true then
local v206 = v205

if R.bin("==",R.get(v206,R.num("0")),"fun") then
R.call(v40,v204,v206)
else
R.call(v39,v204,v206,R.num("0"))
end
end end
do return R.call(P["join"],v204,"\n") end

end
return R.None
end end
error("no matching clause for gen_program") end)
v42 = R.fn("main",function(...) local A,K=R.args(...)
do local G={}
if R.patternArgs(A,K,{},false,false) then

do
local v207 = R.call(P["cli_args"])
if R.bin("<",R.call(P["len"],v207),R.num("2")) then
R.call(R["print"],"usage: simpc INPUT.simp OUTPUT.lua")
R.call(P["exit"],R.num("1"))
do return R["None"] end
end
local v208 = R.call(P["unwrap"],R.call(P["read_file"],R.get(v207,R.num("0"))))
local v209 = R.call(P["unwrap"],R.call(P["read_file"],"selfhost/runtime.lua"))
local v210 = R.call(v8,v208)
local v211 = R.list(v210,R.num("0"))
local v212 = R.call(v19,v211)
local v213 = R.call(v41,v212)
R.call(P["unwrap"],R.call(P["write_file"],R.get(v207,R.num("1")),R.bin("+",R.bin("+",R.bin("+",v209,"\n"),v213),"\n")))
do return R["None"] end

end
return R.None
end end
error("no matching clause for main") end)
R.call(v42)
